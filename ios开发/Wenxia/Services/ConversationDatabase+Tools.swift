import Foundation
import SQLite3

extension ConversationDatabase {
    enum ToolCallStatus {
        static let planned = "planned"
        static let running = "running"
        static let finished = "finished"
        static let failed = "failed"
        static let notExecuted = "not_executed"

        static let active = [planned, running]
        static let terminal = [finished, failed, notExecuted]
    }

    enum ToolStartDecision: Sendable {
        case execute
        case alreadyRunning
        case alreadyFinished(status: String, result: String?)
        case rejected
    }

    enum InterruptedToolRecoveryMode: Sendable {
        case retry
        case continueConversation
    }

    enum InterruptedToolRecoveriesLoadResult: Sendable {
        case success([DurableToolBatchCheckpoint])
        case failure(ConversationLoadFailure)
    }

    /// Complete local envelope required to continue one serialized tool batch
    /// after the app was terminated. Memory mutation plans are intentionally
    /// excluded and are committed through the normal memory transaction.
    struct DurableToolBatchCheckpoint: Codable, Sendable, Equatable {
        var generationID: UUID
        var sessionID: UUID
        var assistantID: UUID
        var assistantVariantID: UUID?
        var branchFingerprint: String?
        var assistantText: String
        var assistantReasoningText: String
        var toolCalls: [ToolCall]
        var completedResults: [ToolResult]
        /// Legacy payload field. It is decoded for archive compatibility but
        /// never trusted or populated by new writes.
        var responseID: String?
        var responsesContextChain: ResponsesContextChain? = nil
        var nextIndex: Int
        var version: Int = 1
        var createdAt: Date = Date()
        var updatedAt: Date = Date()
    }

    enum ToolBatchCheckpointStatus {
        static let available = "available"
        static let claimed = "claimed"
        static let skipped = "skipped"
        static let completed = "completed"
    }

    // MARK: Tool calls

    @discardableResult
    func registerToolBatchCheckpoint(_ checkpoint: DurableToolBatchCheckpoint) -> Bool {
        syncOnQueue {
            guard ready, let database,
                  checkpoint.version == 1,
                  checkpoint.nextIndex >= 0,
                  checkpoint.nextIndex <= checkpoint.toolCalls.count,
                  checkpoint.completedResults.count == checkpoint.nextIndex,
                  Set(checkpoint.toolCalls.map(\.id)).count == checkpoint.toolCalls.count,
                  zip(checkpoint.completedResults, checkpoint.toolCalls.prefix(checkpoint.nextIndex))
                    .allSatisfy({ $0.toolCallID == $1.id && $0.name == $1.name }),
                  let lease = generationLeaseLocked(checkpoint.generationID, database: database),
                  lease.sessionID == checkpoint.sessionID,
                  lease.assistantID == checkpoint.assistantID,
                  lease.variantID == checkpoint.assistantVariantID,
                  lease.branchFingerprint == checkpoint.branchFingerprint,
                  generationExistsAndWritableLocked(checkpoint.generationID, database: database) else {
                return false
            }
            let now = Date().timeIntervalSince1970
            guard let payload = try? encoder.encode(checkpoint) else { return false }
            return transaction(database: database) {
                for call in checkpoint.toolCalls {
                    guard upsertPlannedToolCallLocked(
                        generationID: checkpoint.generationID,
                        toolCall: call,
                        now: now,
                        database: database
                    ) else { return false }
                }
                return upsertToolBatchCheckpointLocked(
                    generationID: checkpoint.generationID,
                    payload: payload,
                    digest: Self.sha256(payload),
                    status: ToolBatchCheckpointStatus.available,
                    createdAt: checkpoint.createdAt.timeIntervalSince1970,
                    updatedAt: now,
                    database: database
                )
            }
        }
    }

    func loadInterruptedToolRecoveries() -> InterruptedToolRecoveriesLoadResult {
        syncOnQueue {
            guard ready, let database else {
                return .failure(readinessFailure ?? .unavailable)
            }
            let sql = """
                SELECT c.generation_id, c.payload, c.digest,
                       g.session_id, g.assistant_message_id,
                       g.branch_fingerprint, g.variant_id
                FROM tool_batch_checkpoints c
                JOIN generations g ON g.id = c.generation_id
                WHERE c.status IN (?, ?, ?) AND g.status = ?
                ORDER BY c.updated_at ASC, c.generation_id ASC;
                """
            guard let statement = prepare(sql, database: database) else {
                return .failure(
                    conversationLoadFailure(
                        fromExtendedCode: sqlite3_extended_errcode(database),
                        fallback: .scanFailed
                    )
                )
            }
            defer { sqlite3_finalize(statement) }
            guard bindText(statement, index: 1, value: ToolBatchCheckpointStatus.available),
                  bindText(statement, index: 2, value: ToolBatchCheckpointStatus.claimed),
                  bindText(statement, index: 3, value: ToolBatchCheckpointStatus.completed),
                  bindText(statement, index: 4, value: GenerationStatus.interrupted) else {
                return .failure(
                    conversationLoadFailure(
                        fromExtendedCode: sqlite3_extended_errcode(database),
                        fallback: .scanFailed
                    )
                )
            }
            var values: [DurableToolBatchCheckpoint] = []
            var result = sqlite3_step(statement)
            while result == SQLITE_ROW {
                let storedVariantValue = text(from: statement, column: 6)
                let storedVariantID = storedVariantValue.flatMap(UUID.init(uuidString:))
                if let generationValue = text(from: statement, column: 0),
                   let generationID = UUID(uuidString: generationValue),
                   let payload = blob(from: statement, column: 1),
                   let digest = text(from: statement, column: 2),
                   Self.sha256(payload) == digest,
                   let value = try? decoder.decode(DurableToolBatchCheckpoint.self, from: payload),
                   let sessionValue = text(from: statement, column: 3),
                   let sessionID = UUID(uuidString: sessionValue),
                   let assistantValue = text(from: statement, column: 4),
                   let assistantID = UUID(uuidString: assistantValue),
                   (storedVariantValue == nil || storedVariantID != nil),
                   value.generationID == generationID,
                   value.sessionID == sessionID,
                   value.assistantID == assistantID,
                   value.branchFingerprint == text(from: statement, column: 5),
                   value.assistantVariantID == storedVariantID,
                   toolBatchCheckpointShapeIsValid(value) {
                    values.append(value)
                }
                result = sqlite3_step(statement)
            }
            guard result == SQLITE_DONE else {
                return .failure(
                    conversationLoadFailure(
                        fromExtendedCode: result,
                        fallback: .scanFailed
                    )
                )
            }
            return .success(values)
        }
    }

    func claimInterruptedToolRecovery(
        generationID: UUID,
        sessionID: UUID,
        assistantID: UUID,
        assistantVariantID: UUID?,
        branchFingerprint: String?,
        mode: InterruptedToolRecoveryMode
    ) -> DurableToolBatchCheckpoint? {
        syncOnQueue {
            guard ready, let database,
                  let checkpoint = loadToolBatchCheckpointLocked(
                      generationID: generationID,
                      allowedStatuses: [
                          ToolBatchCheckpointStatus.available,
                          ToolBatchCheckpointStatus.claimed,
                          ToolBatchCheckpointStatus.completed
                      ],
                      database: database),
                  checkpoint.sessionID == sessionID,
                  checkpoint.assistantID == assistantID,
                  checkpoint.assistantVariantID == assistantVariantID,
                  checkpoint.branchFingerprint == branchFingerprint,
                  toolBatchLeaseIsValidLocked(checkpoint, database: database),
                  generationLeaseLocked(generationID, database: database)?.status
                    == GenerationStatus.interrupted else { return nil }
            let committed = transaction(database: database) {
                let now = Date().timeIntervalSince1970
                let didPrepare: Bool
                switch mode {
                case .retry:
                    didPrepare = prepareInterruptedToolBatchForRetryLocked(
                        checkpoint,
                        now: now,
                        database: database
                    )
                case .continueConversation:
                    didPrepare = prepareInterruptedToolBatchForContinuationLocked(
                        checkpoint,
                        now: now,
                        database: database
                    )
                }
                guard didPrepare, updateGenerationStatusLocked(
                    generationID: generationID.uuidString,
                    status: GenerationStatus.generating,
                    now: now,
                    database: database
                ) else {
                    return false
                }
                return updateToolBatchCheckpointStatusLocked(
                    generationID: generationID,
                    allowedStatuses: [
                        ToolBatchCheckpointStatus.available,
                        ToolBatchCheckpointStatus.claimed,
                        ToolBatchCheckpointStatus.completed
                    ],
                    to: ToolBatchCheckpointStatus.claimed,
                    now: now,
                    database: database
                )
            }
            return committed ? checkpoint : nil
        }
    }

    @discardableResult
    func releaseInterruptedToolRecovery(generationID: UUID) -> Bool {
        syncOnQueue {
            guard ready, let database,
                  let checkpoint = loadToolBatchCheckpointLocked(
                      generationID: generationID,
                      allowedStatuses: [
                          ToolBatchCheckpointStatus.claimed,
                          ToolBatchCheckpointStatus.completed
                      ],
                      database: database
                  ), generationLeaseLocked(generationID, database: database)?.status
                    == GenerationStatus.generating else { return false }
            return transaction(database: database) {
                let now = Date().timeIntervalSince1970
                guard restoreInterruptedToolBatchLocked(
                    checkpoint,
                    now: now,
                    database: database
                ), updateGenerationStatusLocked(
                    generationID: generationID.uuidString,
                    status: GenerationStatus.interrupted,
                    now: now,
                    database: database
                ) else {
                    return false
                }
                return updateToolBatchCheckpointStatusLocked(
                    generationID: generationID,
                    allowedStatuses: [
                        ToolBatchCheckpointStatus.claimed,
                        ToolBatchCheckpointStatus.completed
                    ],
                    to: ToolBatchCheckpointStatus.available,
                    now: now,
                    database: database
                )
            }
        }
    }

    @discardableResult
    func skipInterruptedToolRecovery(
        generationID: UUID,
        sessionID: UUID,
        assistantID: UUID,
        assistantVariantID: UUID?,
        branchFingerprint: String?
    ) -> Bool {
        syncOnQueue {
            guard ready, let database,
                  let checkpoint = loadToolBatchCheckpointLocked(
                      generationID: generationID,
                      allowedStatuses: [ToolBatchCheckpointStatus.available, ToolBatchCheckpointStatus.claimed],
                      database: database),
                  checkpoint.sessionID == sessionID,
                  checkpoint.assistantID == assistantID,
                  checkpoint.assistantVariantID == assistantVariantID,
                  checkpoint.branchFingerprint == branchFingerprint,
                  toolBatchLeaseIsValidLocked(checkpoint, database: database) else { return false }
            return transaction(database: database) {
                let now = Date().timeIntervalSince1970
                // Only calls that are still queued may be converted here.
                // A claimed recovery can contain a completed prefix; those
                // rows must remain terminal and must never be rewritten.
                guard markPlannedToolsNotExecutedLocked(
                    generationID: generationID,
                    afterIndex: checkpoint.nextIndex,
                    expectedCalls: checkpoint.toolCalls,
                    now: now,
                    database: database
                ) else {
                    return false
                }
                return updateToolBatchCheckpointStatusLocked(
                    generationID: generationID,
                    allowedStatuses: [ToolBatchCheckpointStatus.available, ToolBatchCheckpointStatus.claimed],
                    to: ToolBatchCheckpointStatus.skipped,
                    now: now,
                    database: database
                )
            }
        }
    }

    @discardableResult
    func recordToolBatchResult(generationID: UUID, result: ToolResult, status: String) -> Bool {
        syncOnQueue {
            guard ready, let database,
                  let checkpoint = loadToolBatchCheckpointLocked(
                      generationID: generationID,
                      allowedStatuses: [ToolBatchCheckpointStatus.available, ToolBatchCheckpointStatus.claimed],
                  database: database),
                  checkpoint.nextIndex < checkpoint.toolCalls.count,
                  checkpoint.toolCalls[checkpoint.nextIndex].id == result.toolCallID else { return false }
            return transaction(database: database) {
                let now = Date().timeIntervalSince1970
                guard recordToolTerminalLocked(
                    generationID: generationID,
                    callID: result.toolCallID,
                    status: status,
                    result: result.content,
                    now: now,
                    database: database
                ) else { return false }
                var updated = checkpoint
                updated.completedResults.append(result)
                updated.nextIndex += 1
                updated.updatedAt = Date(timeIntervalSince1970: now)
                guard let payload = try? encoder.encode(updated) else { return false }
                return upsertToolBatchCheckpointLocked(
                    generationID: generationID,
                    payload: payload,
                    digest: Self.sha256(payload),
                    status: updated.nextIndex == updated.toolCalls.count
                        ? ToolBatchCheckpointStatus.completed
                        : ToolBatchCheckpointStatus.claimed,
                    createdAt: updated.createdAt.timeIntervalSince1970,
                    updatedAt: now,
                    database: database
                )
            }
        }
    }

    @discardableResult
    func recordToolStarted(
        generationID: UUID,
        callID: String,
        name: String,
        arguments: String = ""
    ) -> ToolStartDecision {
        syncOnQueue {
            guard ready, let database else { return .rejected }
            let now = Date().timeIntervalSince1970
            var decision: ToolStartDecision = .rejected
            let committed = transaction(database: database) {
                guard generationExistsAndWritableLocked(generationID, database: database) else {
                    return false
                }
                let existingSQL = """
                    SELECT name, arguments, status, result FROM tool_calls
                    WHERE generation_id = ? AND call_id = ?;
                    """
                if let existing = prepare(existingSQL, database: database) {
                    defer { sqlite3_finalize(existing) }
                    _ = bindText(existing, index: 1, value: generationID.uuidString)
                    _ = bindText(existing, index: 2, value: callID)
                    if sqlite3_step(existing) == SQLITE_ROW {
                        let oldName = text(from: existing, column: 0) ?? ""
                        let oldArguments = text(from: existing, column: 1) ?? ""
                        guard oldName == name && oldArguments == arguments else {
                            return false
                        }
                        let oldStatus = text(from: existing, column: 2) ?? ""
                        let oldResult = text(from: existing, column: 3)
                        switch oldStatus {
                        case ToolCallStatus.planned:
                            let updateSQL = """
                                UPDATE tool_calls SET status = ?, updated_at = ?
                                WHERE generation_id = ? AND call_id = ?;
                                """
                            guard let update = prepare(updateSQL, database: database) else {
                                return false
                            }
                            defer { sqlite3_finalize(update) }
                            guard bindText(update, index: 1, value: ToolCallStatus.running),
                                  bindDouble(update, index: 2, value: now),
                                  bindText(update, index: 3, value: generationID.uuidString),
                                  bindText(update, index: 4, value: callID),
                                  sqlite3_step(update) == SQLITE_DONE else {
                                return false
                            }
                            decision = .execute
                            return true
                        case ToolCallStatus.running:
                            decision = .alreadyRunning
                            return true
                        case ToolCallStatus.finished,
                             ToolCallStatus.failed,
                             ToolCallStatus.notExecuted:
                            decision = .alreadyFinished(status: oldStatus, result: oldResult)
                            return true
                        default:
                            return false
                        }
                    }
                } else {
                    return false
                }

                // A call must first be written as `planned`. If that intent
                // record is absent, executing here would make a side effect
                // possible without a durable lease.
                return false
            }
            return committed ? decision : .rejected
        }
    }

    @discardableResult
    func recordToolPlanned(
        generationID: UUID,
        callID: String,
        name: String,
        arguments: String = ""
    ) -> Bool {
        syncOnQueue {
            guard ready, let database else { return false }
            let now = Date().timeIntervalSince1970
            return transaction(database: database) {
                guard generationExistsAndWritableLocked(generationID, database: database) else {
                    return false
                }
                let existingSQL = """
                    SELECT name, arguments, status FROM tool_calls
                    WHERE generation_id = ? AND call_id = ? LIMIT 1;
                    """
                guard let existing = prepare(existingSQL, database: database) else {
                    return false
                }
                defer { sqlite3_finalize(existing) }
                guard bindText(existing, index: 1, value: generationID.uuidString),
                      bindText(existing, index: 2, value: callID) else {
                    return false
                }
                if sqlite3_step(existing) == SQLITE_ROW {
                    guard text(from: existing, column: 0) == name,
                          text(from: existing, column: 1) == arguments else {
                        return false
                    }
                    let existingStatus = text(from: existing, column: 2) ?? ""
                    return existingStatus == ToolCallStatus.planned
                        || existingStatus == ToolCallStatus.running
                        || existingStatus == ToolCallStatus.finished
                        || existingStatus == ToolCallStatus.failed
                        || existingStatus == ToolCallStatus.notExecuted
                }
                let sql = """
                    INSERT INTO tool_calls(
                        id, generation_id, call_id, name, arguments, status,
                        result, created_at, updated_at
                    ) VALUES (?, ?, ?, ?, ?, ?, NULL, ?, ?);
                    """
                guard let statement = prepare(sql, database: database) else { return false }
                defer { sqlite3_finalize(statement) }
                return bindText(statement, index: 1, value: UUID().uuidString)
                    && bindText(statement, index: 2, value: generationID.uuidString)
                    && bindText(statement, index: 3, value: callID)
                    && bindText(statement, index: 4, value: name)
                    && bindText(statement, index: 5, value: arguments)
                    && bindText(statement, index: 6, value: ToolCallStatus.planned)
                    && bindDouble(statement, index: 7, value: now)
                    && bindDouble(statement, index: 8, value: now)
                    && sqlite3_step(statement) == SQLITE_DONE
            }
        }
    }

    @discardableResult
    func recordToolNotExecuted(
        generationID: UUID,
        callID: String,
        result: String? = nil
    ) -> Bool {
        syncOnQueue {
            guard ready, let database else { return false }
            let now = Date().timeIntervalSince1970
            return transaction(database: database) {
                guard generationExistsAndWritableLocked(generationID, database: database) else {
                    return false
                }
                let existingSQL = """
                    SELECT status, result FROM tool_calls
                    WHERE generation_id = ? AND call_id = ? LIMIT 1;
                    """
                guard let existing = prepare(existingSQL, database: database) else {
                    return false
                }
                defer { sqlite3_finalize(existing) }
                guard bindText(existing, index: 1, value: generationID.uuidString),
                      bindText(existing, index: 2, value: callID),
                      sqlite3_step(existing) == SQLITE_ROW else {
                    return false
                }
                let storedStatus = text(from: existing, column: 0) ?? ""
                let storedResult = text(from: existing, column: 1)
                if storedStatus == ToolCallStatus.notExecuted {
                    return storedResult == result
                }
                guard storedStatus == ToolCallStatus.planned else {
                    return false
                }
                let sql = """
                    UPDATE tool_calls SET status = ?, result = ?, updated_at = ?
                    WHERE generation_id = ? AND call_id = ? AND status = ?;
                    """
                guard let statement = prepare(sql, database: database) else { return false }
                defer { sqlite3_finalize(statement) }
                guard bindText(statement, index: 1, value: ToolCallStatus.notExecuted),
                      bindOptionalText(statement, index: 2, value: result),
                      bindDouble(statement, index: 3, value: now),
                      bindText(statement, index: 4, value: generationID.uuidString),
                      bindText(statement, index: 5, value: callID),
                      bindText(statement, index: 6, value: ToolCallStatus.planned),
                      sqlite3_step(statement) == SQLITE_DONE else {
                    return false
                }
                return sqlite3_changes(database) > 0
            }
        }
    }

    @discardableResult
    func recordToolStarted(
        generationID: UUID,
        callID: String,
        name: String,
        argumentsJSON: String
    ) -> ToolStartDecision {
        recordToolStarted(
            generationID: generationID,
            callID: callID,
            name: name,
            arguments: argumentsJSON
        )
    }

    @discardableResult
    func recordToolFinished(
        generationID: UUID,
        callID: String,
        status: String,
        result: String? = nil
    ) -> Bool {
        syncOnQueue {
            guard ready, let database else { return false }
            guard status == ToolCallStatus.finished || status == ToolCallStatus.failed else {
                return false
            }
            let now = Date().timeIntervalSince1970
            return transaction(database: database) {
                guard generationExistsAndWritableLocked(generationID, database: database) else {
                    return false
                }
                let sql = """
                    UPDATE tool_calls SET status = ?, result = ?, updated_at = ?
                    WHERE generation_id = ? AND call_id = ?;
                    """
                guard let statement = prepare(sql, database: database) else { return false }
                defer { sqlite3_finalize(statement) }
                guard bindText(statement, index: 1, value: status),
                      bindOptionalText(statement, index: 2, value: result),
                      bindDouble(statement, index: 3, value: now),
                      bindText(statement, index: 4, value: generationID.uuidString),
                      bindText(statement, index: 5, value: callID),
                      sqlite3_step(statement) == SQLITE_DONE else {
                    return false
                }
                return sqlite3_changes(database) > 0
            }
        }
    }

    /// Commits the durable tool result and the updated conversation together.
    /// The external tool has already run before this method is called; if the
    /// transaction fails, recovery marks the unfinished row `failed` so it is
    /// never replayed automatically without an explicit user retry.
    @discardableResult
    func finishToolAndSession(
        generationID: UUID,
        callID: String,
        status: String,
        result: String?,
        session: ChatSession,
        memoryMutation: MemoryMutationPlan? = nil,
        checkpointResult: ToolResult? = nil,
        allowExistingTerminal: Bool = false
    ) -> Bool {
        syncOnQueue {
            guard ready, let database,
                  status == ToolCallStatus.finished
                    || status == ToolCallStatus.failed
                    || status == ToolCallStatus.notExecuted,
                  let prepared = prepareSessionAndAttachments(
                      session,
                      database: database
                  ) else {
                return false
            }
            let context = lightweightContext(session: prepared.session)
            let now = monotonicSessionTimestampLocked(
                sessionID: prepared.session.id,
                requested: max(
                    Date().timeIntervalSince1970,
                    prepared.session.updatedAt.timeIntervalSince1970
                ),
                database: database
            )
            return transaction(database: database) {
                guard generationExistsAndWritableLocked(generationID, database: database),
                      generationLeaseMatchesSessionLocked(
                          generationID,
                          session: prepared.session,
                          database: database
                      ) else {
                    return false
                }

                // A caller may observe a failure after SQLite already
                // committed. The generation ID + call ID + identical terminal
                // status/result is the idempotency boundary; memory mutations
                // add their expected-version guard.
                let existingSQL = """
                    SELECT status, result FROM tool_calls
                    WHERE generation_id = ? AND call_id = ? LIMIT 1;
                    """
                guard let existing = prepare(existingSQL, database: database) else {
                    return false
                }
                defer { sqlite3_finalize(existing) }
                guard bindText(existing, index: 1, value: generationID.uuidString),
                      bindText(existing, index: 2, value: callID) else {
                    return false
                }
                var existingTerminal = false
                var storedStatus = ""
                var storedResult: String?
                if sqlite3_step(existing) == SQLITE_ROW {
                    storedStatus = text(from: existing, column: 0) ?? ""
                    storedResult = text(from: existing, column: 1)
                    if storedStatus == status && storedResult == result && !allowExistingTerminal {
                        return advanceToolBatchCheckpointResultLocked(
                            generationID: generationID,
                            callID: callID,
                            result: result,
                            checkpointResult: checkpointResult,
                            now: now,
                            database: database
                        )
                    }
                    if allowExistingTerminal,
                       storedStatus == status,
                       (storedResult == nil || storedResult == result),
                       ToolCallStatus.terminal.contains(storedStatus) {
                        existingTerminal = true
                    } else {
                        guard storedStatus == ToolCallStatus.planned
                                || storedStatus == ToolCallStatus.running else {
                            return false
                        }
                    }
                } else {
                    return false
                }

                guard upsertPreparedSessionLocked(
                    prepared,
                    lightweight: context,
                    database: database,
                    now: now
                ) else {
                    return false
                }

                if !existingTerminal, let memoryMutation {
                    // 记下这次改动属于哪条回答、哪一代、哪次调用；整轮重来前据此撤销。
                    guard let owner = generationOwnerLocked(generationID, database: database),
                          applyMemoryMutationLocked(
                              memoryMutation,
                              origin: .tool(assistantID: owner.assistantID, variantID: owner.variantID, callID: callID),
                              database: database
                          ) else {
                        return false
                    }
                }

                if let branchFingerprint = generationBranchFingerprintLocked(
                    generationID,
                    database: database
                ), !branchFingerprint.isEmpty,
                   !upsertLightweightContextLocked(
                       sessionID: prepared.session.id,
                       branchFingerprint: branchFingerprint,
                       context: context,
                       now: now,
                       database: database
                   ) {
                    return false
                }

                let writableToolStatuses: String
                if existingTerminal {
                    writableToolStatuses = "'\(storedStatus)'"
                } else if status == ToolCallStatus.notExecuted {
                    writableToolStatuses = "'\(ToolCallStatus.planned)'"
                } else {
                    writableToolStatuses = "'\(ToolCallStatus.planned)', '\(ToolCallStatus.running)'"
                }
                let updateSQL = """
                    UPDATE tool_calls
                    SET status = ?, result = ?, updated_at = ?
                    WHERE generation_id = ? AND call_id = ?
                      AND status IN (\(writableToolStatuses));
                    """
                guard let update = prepare(updateSQL, database: database) else {
                    return false
                }
                defer { sqlite3_finalize(update) }
                guard bindText(update, index: 1, value: status),
                      bindOptionalText(update, index: 2, value: result),
                      bindDouble(update, index: 3, value: now),
                      bindText(update, index: 4, value: generationID.uuidString),
                      bindText(update, index: 5, value: callID),
                      sqlite3_step(update) == SQLITE_DONE else {
                    return false
                }
                if sqlite3_changes(database) > 0 {
                    return advanceToolBatchCheckpointResultLocked(
                        generationID: generationID,
                        callID: callID,
                        result: result,
                        checkpointResult: checkpointResult,
                        now: now,
                        database: database
                    )
                }

                // A commit may have succeeded even when the caller observed a
                // transient SQLite error. Treat an identical terminal row as
                // success so a retry is idempotent.
                let lookupSQL = """
                    SELECT status, result FROM tool_calls
                    WHERE generation_id = ? AND call_id = ? LIMIT 1;
                    """
                guard let lookup = prepare(lookupSQL, database: database) else {
                    return false
                }
                defer { sqlite3_finalize(lookup) }
                guard bindText(lookup, index: 1, value: generationID.uuidString),
                      bindText(lookup, index: 2, value: callID),
                      sqlite3_step(lookup) == SQLITE_ROW else {
                    return false
                }
                let committedStatus = text(from: lookup, column: 0) ?? ""
                let committedResult = text(from: lookup, column: 1)
                let toolWasCommitted = committedStatus == status && committedResult == result
                guard toolWasCommitted else { return false }
                return advanceToolBatchCheckpointResultLocked(
                    generationID: generationID,
                    callID: callID,
                    result: result,
                    checkpointResult: checkpointResult,
                    now: now,
                    database: database
                )
            }
        }
    }

    private func upsertPlannedToolCallLocked(
        generationID: UUID,
        toolCall: ToolCall,
        now: Double,
        database: OpaquePointer
    ) -> Bool {
        let sql = """
            INSERT INTO tool_calls(id, generation_id, call_id, name, arguments, status, result, created_at, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, NULL, ?, ?)
            ON CONFLICT(generation_id, call_id) DO UPDATE SET
                name = excluded.name, arguments = excluded.arguments, updated_at = excluded.updated_at
            WHERE tool_calls.status = 'planned';
            """
        guard let statement = prepare(sql, database: database) else { return false }
        defer { sqlite3_finalize(statement) }
        return bindText(statement, index: 1, value: UUID().uuidString)
            && bindText(statement, index: 2, value: generationID.uuidString)
            && bindText(statement, index: 3, value: toolCall.id)
            && bindText(statement, index: 4, value: toolCall.name)
            && bindText(statement, index: 5, value: toolCall.storedArgumentsJSON)
            && bindText(statement, index: 6, value: ToolCallStatus.planned)
            && bindDouble(statement, index: 7, value: now)
            && bindDouble(statement, index: 8, value: now)
            && sqlite3_step(statement) == SQLITE_DONE
    }

    private func upsertToolBatchCheckpointLocked(
        generationID: UUID,
        payload: Data,
        digest: String,
        status: String,
        createdAt: Double,
        updatedAt: Double,
        database: OpaquePointer
    ) -> Bool {
        let sql = """
            INSERT INTO tool_batch_checkpoints(generation_id, payload, digest, status, created_at, updated_at)
            VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(generation_id) DO UPDATE SET
                payload = excluded.payload, digest = excluded.digest, status = excluded.status,
                updated_at = excluded.updated_at;
            """
        guard let statement = prepare(sql, database: database) else { return false }
        defer { sqlite3_finalize(statement) }
        return bindText(statement, index: 1, value: generationID.uuidString)
            && bindBlob(statement, index: 2, value: payload)
            && bindText(statement, index: 3, value: digest)
            && bindText(statement, index: 4, value: status)
            && bindDouble(statement, index: 5, value: createdAt)
            && bindDouble(statement, index: 6, value: updatedAt)
            && sqlite3_step(statement) == SQLITE_DONE
    }

    private func loadToolBatchCheckpointLocked(
        generationID: UUID,
        allowedStatuses: [String],
        database: OpaquePointer
    ) -> DurableToolBatchCheckpoint? {
        guard !allowedStatuses.isEmpty else { return nil }
        let placeholders = Array(repeating: "?", count: allowedStatuses.count).joined(separator: ",")
        let sql = "SELECT payload, digest FROM tool_batch_checkpoints WHERE generation_id = ? AND status IN (\(placeholders)) LIMIT 1;"
        guard let statement = prepare(sql, database: database) else { return nil }
        defer { sqlite3_finalize(statement) }
        guard bindText(statement, index: 1, value: generationID.uuidString) else { return nil }
        for (index, status) in allowedStatuses.enumerated() {
            guard bindText(statement, index: Int32(index + 2), value: status) else { return nil }
        }
        guard sqlite3_step(statement) == SQLITE_ROW,
              let payload = blob(from: statement, column: 0),
              let digest = text(from: statement, column: 1),
              Self.sha256(payload) == digest else { return nil }
        return try? decoder.decode(DurableToolBatchCheckpoint.self, from: payload)
    }

    private func updateToolBatchCheckpointStatusLocked(
        generationID: UUID,
        allowedStatuses: [String],
        to status: String,
        now: Double,
        database: OpaquePointer
    ) -> Bool {
        let placeholders = Array(repeating: "?", count: allowedStatuses.count).joined(separator: ",")
        let sql = "UPDATE tool_batch_checkpoints SET status = ?, updated_at = ? WHERE generation_id = ? AND status IN (\(placeholders));"
        guard let statement = prepare(sql, database: database) else { return false }
        defer { sqlite3_finalize(statement) }
        guard bindText(statement, index: 1, value: status),
              bindDouble(statement, index: 2, value: now),
              bindText(statement, index: 3, value: generationID.uuidString) else { return false }
        for (index, oldStatus) in allowedStatuses.enumerated() {
            guard bindText(statement, index: Int32(index + 4), value: oldStatus) else { return false }
        }
        guard sqlite3_step(statement) == SQLITE_DONE else { return false }
        return sqlite3_changes(database) == 1
    }

    private func recordToolTerminalLocked(
        generationID: UUID,
        callID: String,
        status: String,
        result: String,
        now: Double,
        database: OpaquePointer
    ) -> Bool {
        guard status == ToolCallStatus.finished || status == ToolCallStatus.failed else { return false }
        let sql = "UPDATE tool_calls SET status = ?, result = ?, updated_at = ? WHERE generation_id = ? AND call_id = ? AND status IN ('planned','running');"
        guard let statement = prepare(sql, database: database) else { return false }
        defer { sqlite3_finalize(statement) }
        guard bindText(statement, index: 1, value: status), bindText(statement, index: 2, value: result),
              bindDouble(statement, index: 3, value: now), bindText(statement, index: 4, value: generationID.uuidString),
              bindText(statement, index: 5, value: callID), sqlite3_step(statement) == SQLITE_DONE else { return false }
        return sqlite3_changes(database) == 1
    }

    private func advanceToolBatchCheckpointResultLocked(
        generationID: UUID,
        callID: String,
        result: String?,
        checkpointResult: ToolResult?,
        now: Double,
        database: OpaquePointer
    ) -> Bool {
        guard let checkpointResult else { return true }
        guard checkpointResult.toolCallID == callID,
              checkpointResult.content == result,
              let checkpoint = loadToolBatchCheckpointLocked(
                  generationID: generationID,
                  allowedStatuses: [
                      ToolBatchCheckpointStatus.available,
                      ToolBatchCheckpointStatus.claimed,
                      ToolBatchCheckpointStatus.completed
                  ],
                  database: database
              ), toolBatchCheckpointShapeIsValid(checkpoint),
              let toolIndex = checkpoint.toolCalls.firstIndex(where: { $0.id == callID }),
              checkpoint.toolCalls[toolIndex].name == checkpointResult.name else {
            return false
        }
        if toolIndex < checkpoint.nextIndex {
            return durableToolResultMatches(
                checkpoint.completedResults[toolIndex],
                checkpointResult
            )
        }
        guard toolIndex == checkpoint.nextIndex,
              checkpoint.nextIndex < checkpoint.toolCalls.count else {
            return false
        }
        var updated = checkpoint
        updated.completedResults.append(checkpointResult)
        updated.nextIndex += 1
        updated.updatedAt = Date(timeIntervalSince1970: now)
        guard let payload = try? encoder.encode(updated) else { return false }
        return upsertToolBatchCheckpointLocked(
            generationID: generationID,
            payload: payload,
            digest: Self.sha256(payload),
            status: updated.nextIndex == updated.toolCalls.count
                ? ToolBatchCheckpointStatus.completed
                : ToolBatchCheckpointStatus.claimed,
            createdAt: updated.createdAt.timeIntervalSince1970,
            updatedAt: now,
            database: database
        )
    }

    private func durableToolResultMatches(_ stored: ToolResult, _ candidate: ToolResult) -> Bool {
        // 存下的是落盘形态（邮箱内容换占位、浏览器的图去掉，第 52 条），比对也按落盘形态。
        let storable = candidate.storableForm
        return stored.toolCallID == storable.toolCallID
            && stored.name == storable.name
            && stored.content == storable.content
            && stored.media == storable.media
    }

    private func prepareInterruptedToolBatchForRetryLocked(
        _ checkpoint: DurableToolBatchCheckpoint,
        now: Double,
        database: OpaquePointer
    ) -> Bool {
        guard checkpoint.nextIndex >= 0,
              checkpoint.nextIndex <= checkpoint.toolCalls.count else {
            return false
        }
        let lookupSQL = """
            SELECT name, arguments, status FROM tool_calls
            WHERE generation_id = ? AND call_id = ? LIMIT 1;
            """
        let updateSQL = """
            UPDATE tool_calls
            SET status = ?, result = NULL, updated_at = ?
            WHERE generation_id = ? AND call_id = ?
              AND status IN (?, ?, ?, ?);
            """
        guard let lookup = prepare(lookupSQL, database: database) else { return false }
        defer { sqlite3_finalize(lookup) }
        guard let update = prepare(updateSQL, database: database) else { return false }
        defer { sqlite3_finalize(update) }

        for call in checkpoint.toolCalls.dropFirst(checkpoint.nextIndex) {
            sqlite3_reset(lookup)
            sqlite3_clear_bindings(lookup)
            guard bindText(lookup, index: 1, value: checkpoint.generationID.uuidString),
                  bindText(lookup, index: 2, value: call.id),
                  sqlite3_step(lookup) == SQLITE_ROW,
                  text(from: lookup, column: 0) == call.name,
                  text(from: lookup, column: 1) == call.storedArgumentsJSON,
                  let storedStatus = text(from: lookup, column: 2),
                  storedStatus == ToolCallStatus.planned
                    || storedStatus == ToolCallStatus.notExecuted
                    || storedStatus == ToolCallStatus.failed
                    || storedStatus == ToolCallStatus.running else {
                return false
            }

            sqlite3_reset(update)
            sqlite3_clear_bindings(update)
            guard bindText(update, index: 1, value: ToolCallStatus.planned),
                  bindDouble(update, index: 2, value: now),
                  bindText(update, index: 3, value: checkpoint.generationID.uuidString),
                  bindText(update, index: 4, value: call.id),
                  bindText(update, index: 5, value: ToolCallStatus.planned),
                  bindText(update, index: 6, value: ToolCallStatus.notExecuted),
                  bindText(update, index: 7, value: ToolCallStatus.running),
                  bindText(update, index: 8, value: ToolCallStatus.failed),
                  sqlite3_step(update) == SQLITE_DONE,
                  sqlite3_changes(database) == 1 else {
                return false
            }
        }
        return true
    }

    private func prepareInterruptedToolBatchForContinuationLocked(
        _ checkpoint: DurableToolBatchCheckpoint,
        now: Double,
        database: OpaquePointer
    ) -> Bool {
        guard checkpoint.nextIndex >= 0,
              checkpoint.nextIndex <= checkpoint.toolCalls.count else {
            return false
        }
        let lookupSQL = """
            SELECT name, arguments, status FROM tool_calls
            WHERE generation_id = ? AND call_id = ? LIMIT 1;
            """
        let updateSQL = """
            UPDATE tool_calls
            SET status = ?, result = NULL, updated_at = ?
            WHERE generation_id = ? AND call_id = ? AND status = ?;
            """
        guard let lookup = prepare(lookupSQL, database: database) else { return false }
        defer { sqlite3_finalize(lookup) }
        guard let update = prepare(updateSQL, database: database) else { return false }
        defer { sqlite3_finalize(update) }

        for call in checkpoint.toolCalls.dropFirst(checkpoint.nextIndex) {
            sqlite3_reset(lookup)
            sqlite3_clear_bindings(lookup)
            guard bindText(lookup, index: 1, value: checkpoint.generationID.uuidString),
                  bindText(lookup, index: 2, value: call.id),
                  sqlite3_step(lookup) == SQLITE_ROW,
                  text(from: lookup, column: 0) == call.name,
                  text(from: lookup, column: 1) == call.storedArgumentsJSON,
                  let storedStatus = text(from: lookup, column: 2),
                  storedStatus == ToolCallStatus.planned
                    || storedStatus == ToolCallStatus.notExecuted
                    || storedStatus == ToolCallStatus.failed
                    || storedStatus == ToolCallStatus.running else {
                return false
            }

            let terminalStatus: String
            switch storedStatus {
            case ToolCallStatus.planned:
                terminalStatus = ToolCallStatus.notExecuted
            case ToolCallStatus.running:
                terminalStatus = ToolCallStatus.failed
            case ToolCallStatus.failed, ToolCallStatus.notExecuted:
                continue
            default:
                return false
            }

            sqlite3_reset(update)
            sqlite3_clear_bindings(update)
            guard bindText(update, index: 1, value: terminalStatus),
                  bindDouble(update, index: 2, value: now),
                  bindText(update, index: 3, value: checkpoint.generationID.uuidString),
                  bindText(update, index: 4, value: call.id),
                  bindText(update, index: 5, value: storedStatus),
                  sqlite3_step(update) == SQLITE_DONE,
                  sqlite3_changes(database) == 1 else {
                return false
            }
        }
        return true
    }

    private func restoreInterruptedToolBatchLocked(
        _ checkpoint: DurableToolBatchCheckpoint,
        now: Double,
        database: OpaquePointer
    ) -> Bool {
        let lookupSQL = """
            SELECT name, arguments FROM tool_calls
            WHERE generation_id = ? AND call_id = ? LIMIT 1;
            """
        let sql = """
            UPDATE tool_calls
                SET status = CASE
                    WHEN status = ? THEN ?
                    WHEN status IN (?, ?) THEN ?
                    ELSE status
                END,
                updated_at = ?
            WHERE generation_id = ? AND call_id = ?
              AND status IN (?, ?, ?, ?);
            """
        guard let lookup = prepare(lookupSQL, database: database) else { return false }
        defer { sqlite3_finalize(lookup) }
        guard let statement = prepare(sql, database: database) else { return false }
        defer { sqlite3_finalize(statement) }
        for call in checkpoint.toolCalls.dropFirst(checkpoint.nextIndex) {
            // A checkpoint is only recoverable when its durable tool row still
            // matches the recorded intent. Do not silently advance recovery if
            // a row was deleted or its arguments were changed.
            sqlite3_reset(lookup)
            sqlite3_clear_bindings(lookup)
            guard bindText(lookup, index: 1, value: checkpoint.generationID.uuidString),
                  bindText(lookup, index: 2, value: call.id),
                  sqlite3_step(lookup) == SQLITE_ROW,
                  text(from: lookup, column: 0) == call.name,
                  text(from: lookup, column: 1) == call.storedArgumentsJSON else {
                return false
            }
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
            guard bindText(statement, index: 1, value: ToolCallStatus.planned),
                  bindText(statement, index: 2, value: ToolCallStatus.notExecuted),
                  bindText(statement, index: 3, value: ToolCallStatus.running),
                  bindText(statement, index: 4, value: ToolCallStatus.failed),
                  bindText(statement, index: 5, value: ToolCallStatus.failed),
                  bindDouble(statement, index: 6, value: now),
                  bindText(statement, index: 7, value: checkpoint.generationID.uuidString),
                  bindText(statement, index: 8, value: call.id),
                  bindText(statement, index: 9, value: ToolCallStatus.planned),
                  bindText(statement, index: 10, value: ToolCallStatus.running),
                  bindText(statement, index: 11, value: ToolCallStatus.failed),
                  bindText(statement, index: 12, value: ToolCallStatus.notExecuted),
                  sqlite3_step(statement) == SQLITE_DONE,
                  sqlite3_changes(database) == 1 else {
                return false
            }
        }
        return true
    }

    private func markPlannedToolsNotExecutedLocked(
        generationID: UUID,
        afterIndex: Int = 0,
        expectedCalls: [ToolCall] = [],
        now: Double,
        database: OpaquePointer
    ) -> Bool {
        guard afterIndex >= 0, afterIndex <= expectedCalls.count else {
            return false
        }
        let calls = Array(expectedCalls.dropFirst(afterIndex))
        guard !calls.isEmpty else { return true }
        let lookupSQL = """
            SELECT name, arguments, status FROM tool_calls
            WHERE generation_id = ? AND call_id = ? LIMIT 1;
            """
        let updateSQL = """
            UPDATE tool_calls SET status = ?, updated_at = ?
            WHERE generation_id = ? AND call_id = ? AND status = ?;
            """
        guard let lookup = prepare(lookupSQL, database: database) else { return false }
        defer { sqlite3_finalize(lookup) }
        guard let update = prepare(updateSQL, database: database) else { return false }
        defer { sqlite3_finalize(update) }
        for call in calls {
            sqlite3_reset(lookup)
            sqlite3_clear_bindings(lookup)
            guard bindText(lookup, index: 1, value: generationID.uuidString),
                  bindText(lookup, index: 2, value: call.id),
                  sqlite3_step(lookup) == SQLITE_ROW,
                  text(from: lookup, column: 0) == call.name,
                  text(from: lookup, column: 1) == call.storedArgumentsJSON,
                  let storedStatus = text(from: lookup, column: 2),
                  storedStatus == ToolCallStatus.planned
                    || storedStatus == ToolCallStatus.failed
                    || storedStatus == ToolCallStatus.notExecuted else {
                return false
            }
            if storedStatus != ToolCallStatus.planned {
                continue
            }
            sqlite3_reset(update)
            sqlite3_clear_bindings(update)
            guard bindText(update, index: 1, value: ToolCallStatus.notExecuted),
                  bindDouble(update, index: 2, value: now),
                  bindText(update, index: 3, value: generationID.uuidString),
                  bindText(update, index: 4, value: call.id),
                  bindText(update, index: 5, value: ToolCallStatus.planned),
                  sqlite3_step(update) == SQLITE_DONE,
                  sqlite3_changes(database) == 1 else {
                return false
            }
        }
        return true
    }

    private func toolBatchLeaseIsValidLocked(
        _ checkpoint: DurableToolBatchCheckpoint,
        database: OpaquePointer
    ) -> Bool {
        guard let lease = generationLeaseLocked(checkpoint.generationID, database: database),
              lease.sessionID == checkpoint.sessionID,
              lease.assistantID == checkpoint.assistantID,
              lease.variantID == checkpoint.assistantVariantID,
              lease.branchFingerprint == checkpoint.branchFingerprint else { return false }
        return toolBatchCheckpointShapeIsValid(checkpoint)
    }

    private func toolBatchCheckpointShapeIsValid(
        _ checkpoint: DurableToolBatchCheckpoint
    ) -> Bool {
        guard checkpoint.version == 1,
              checkpoint.nextIndex >= 0,
              checkpoint.nextIndex <= checkpoint.toolCalls.count,
              checkpoint.completedResults.count == checkpoint.nextIndex,
              checkpoint.toolCalls.allSatisfy({ !$0.id.isEmpty && !$0.name.isEmpty }),
              Set(checkpoint.toolCalls.map(\.id)).count == checkpoint.toolCalls.count,
              zip(checkpoint.completedResults, checkpoint.toolCalls.prefix(checkpoint.nextIndex))
                .allSatisfy({ $0.toolCallID == $1.id && $0.name == $1.name }) else {
            return false
        }
        return true
    }

    /// 这一代生成属于哪条回答、哪个版本。
    private func generationOwnerLocked(
        _ generationID: UUID,
        database: OpaquePointer
    ) -> (assistantID: UUID, variantID: UUID?)? {
        let sql = "SELECT assistant_message_id, variant_id FROM generations WHERE id = ? LIMIT 1;"
        guard let statement = prepare(sql, database: database) else { return nil }
        defer { sqlite3_finalize(statement) }
        guard bindText(statement, index: 1, value: generationID.uuidString),
              sqlite3_step(statement) == SQLITE_ROW,
              let assistantID = text(from: statement, column: 0).flatMap(UUID.init(uuidString:)) else {
            return nil
        }
        return (assistantID, text(from: statement, column: 1).flatMap(UUID.init(uuidString:)))
    }
}
