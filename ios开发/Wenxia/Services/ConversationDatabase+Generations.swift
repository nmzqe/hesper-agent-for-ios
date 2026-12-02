import Foundation
import SQLite3

// MARK: Streaming generations

extension ConversationDatabase {

    private struct PreparedGenerationStart {
        let generationID: UUID
        let session: PreparedSession
        let assistantID: UUID
        let branchFingerprint: String?
        let variantID: UUID?
        let skeletonPayload: Data
        let lightweightContext: String
        let timestamp: Double
    }

    func beginGeneration(
        sessionID: UUID,
        assistantID: UUID,
        branchFingerprint: String? = nil,
        variantID: UUID? = nil,
        session: ChatSession? = nil
    ) -> UUID? {
        let generationID = UUID()
        return syncOnQueue {
            beginGenerationResultLocked(
                generationID: generationID,
                sessionID: sessionID,
                assistantID: assistantID,
                branchFingerprint: branchFingerprint,
                variantID: variantID,
                session: session
            ).generationID
        }
    }

    func beginGenerationResultLocked(
        generationID: UUID,
        sessionID: UUID,
        assistantID: UUID,
        branchFingerprint: String?,
        variantID: UUID?,
        session: ChatSession?
    ) -> GenerationStartResult {
        guard ready, let database else {
            return .failed(.unavailable)
        }
        // Clear any connection error left by an earlier, unrelated operation.
        // Preparation has both ordinary state-rejection exits and SQLite
        // failure exits; only a new error from this preparation may classify
        // the send as locked/full/corrupt.
        _ = execute("SELECT 1;", database: database)
        var prepared = prepareGenerationStartLocked(
            generationID: generationID,
            sessionID: sessionID,
            assistantID: assistantID,
            branchFingerprint: branchFingerprint,
            variantID: variantID,
            session: session,
            database: database
        )
        if prepared == nil,
           sqlite3_extended_errcode(database) & 0xFF == SQLITE_LOCKED,
           sqlite3_get_autocommit(database) != 0 {
            // Preparation owns no long-lived statement. Once its local
            // statements have been finalized, retry this connection-local
            // lock exactly once, using the same generation identity.
            prepared = prepareGenerationStartLocked(
                generationID: generationID,
                sessionID: sessionID,
                assistantID: assistantID,
                branchFingerprint: branchFingerprint,
                variantID: variantID,
                session: session,
                database: database
            )
        }
        guard let prepared else {
            return .failed(
                generationStartFailure(
                    fromExtendedCode: sqlite3_extended_errcode(database),
                    fallback: .rejected
                )
            )
        }

        var attempt = commitGenerationStartLocked(prepared, database: database)
        if attempt.committed
            || generationStartIsDurableLocked(prepared, database: database) {
            return .committed(generationID)
        }

        // SQLITE_BUSY already receives the configured one-second busy wait.
        // SQLITE_LOCKED does not use that handler; after every statement has
        // been finalized and the failed transaction is known to be closed,
        // allow exactly one immediate retry with the same generation ID.
        if attempt.failure?.primaryCode == SQLITE_LOCKED,
           attempt.failure?.transactionClosed == true {
            attempt = commitGenerationStartLocked(prepared, database: database)
            if attempt.committed
                || generationStartIsDurableLocked(prepared, database: database) {
                return .committed(generationID)
            }
        }

        return .failed(generationStartFailure(from: attempt.failure))
    }

    private func prepareGenerationStartLocked(
        generationID: UUID,
        sessionID: UUID,
        assistantID: UUID,
        branchFingerprint: String?,
        variantID: UUID?,
        session: ChatSession?,
        database: OpaquePointer
    ) -> PreparedGenerationStart? {
        // Prefer the newest in-memory snapshot when it contains this
        // assistant placeholder. The durable row may still be one turn
        // behind because the request starts immediately after the UI edit.
        let suppliedSession = session.flatMap { supplied in
            supplied.id == sessionID
                && supplied.messages.contains(where: {
                    $0.id == assistantID && $0.role == .assistant
                })
                ? supplied
                : nil
        }
        let effectiveSession = suppliedSession
            ?? loadSessionLocked(id: sessionID, database: database)
            ?? session
        guard let effectiveSession,
              effectiveSession.id == sessionID,
              effectiveSession.messages.contains(where: {
                  $0.id == assistantID && $0.role == .assistant
              }) else {
            return nil
        }
        guard let prepared = prepareSessionAndAttachments(
            effectiveSession,
            database: database
        ),
        let skeletonPayload = tryEncodeSession(prepared.session),
        let verified = tryDecodeSession(skeletonPayload),
        verified.id == sessionID else {
            return nil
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
        // The branch lease must not include the assistant text itself: that
        // text changes during streaming. Anchor it to the message before the
        // assistant placeholder, or to the stable root for the first message.
        let stableBranchFingerprint = stableGenerationBranchFingerprint(
            session: prepared.session,
            assistantID: assistantID
        ) ?? branchFingerprint
        let storedVariantID = prepared.session.activeAssistantVariantID(for: assistantID)
        guard variantID == nil || variantID == storedVariantID else {
            return nil
        }
        return PreparedGenerationStart(
            generationID: generationID,
            session: prepared,
            assistantID: assistantID,
            branchFingerprint: stableBranchFingerprint,
            variantID: storedVariantID,
            skeletonPayload: skeletonPayload,
            lightweightContext: context,
            timestamp: now
        )
    }

    private func commitGenerationStartLocked(
        _ start: PreparedGenerationStart,
        database: OpaquePointer
    ) -> (committed: Bool, failure: SQLiteTransactionFailure?) {
        let sql = """
            INSERT INTO generations(
                id, session_id, assistant_message_id, status, next_sequence,
                persisted_text_bytes, persisted_reasoning_bytes,
                branch_fingerprint, variant_id, skeleton_payload, created_at, updated_at
            ) VALUES (?, ?, ?, ?, 0, 0, 0, ?, ?, ?, ?, ?);
            """
        let committed = transaction(database: database, body: {
            // Commit the current turn and its generation skeleton together. If
            // the app is killed at this boundary, recovery still has a complete
            // session snapshot and never has to guess whether the user message
            // or assistant placeholder existed.
            guard upsertPreparedSessionLocked(
                start.session,
                lightweight: start.lightweightContext,
                database: database,
                now: start.timestamp
            ),
            upsertLightweightContextLocked(
                sessionID: start.session.session.id,
                branchFingerprint: "",
                context: start.lightweightContext,
                now: start.timestamp,
                database: database
            ) else {
                return false
            }
            if let branchFingerprint = start.branchFingerprint,
               !branchFingerprint.isEmpty,
               !upsertLightweightContextLocked(
                   sessionID: start.session.session.id,
                   branchFingerprint: branchFingerprint,
                   context: start.lightweightContext,
                   now: start.timestamp,
                   database: database
               ) {
                return false
            }
            guard let statement = prepare(sql, database: database) else { return false }
            defer { sqlite3_finalize(statement) }
            return bindText(statement, index: 1, value: start.generationID.uuidString)
                && bindText(statement, index: 2, value: start.session.session.id.uuidString)
                && bindText(statement, index: 3, value: start.assistantID.uuidString)
                && bindText(statement, index: 4, value: GenerationStatus.generating)
                && bindOptionalText(statement, index: 5, value: start.branchFingerprint)
                && bindOptionalText(statement, index: 6, value: start.variantID?.uuidString)
                && bindBlob(statement, index: 7, value: start.skeletonPayload)
                && bindDouble(statement, index: 8, value: start.timestamp)
                && bindDouble(statement, index: 9, value: start.timestamp)
                && sqlite3_step(statement) == SQLITE_DONE
        })
        return (committed, committed ? nil : lastSQLiteTransactionFailure)
    }

    private func generationStartIsDurableLocked(
        _ start: PreparedGenerationStart,
        database: OpaquePointer
    ) -> Bool {
        let sql = """
            SELECT session_id, assistant_message_id, status,
                   branch_fingerprint, variant_id, skeleton_payload
            FROM generations WHERE id = ? LIMIT 1;
            """
        guard let statement = prepare(sql, database: database) else { return false }
        defer { sqlite3_finalize(statement) }
        guard bindText(statement, index: 1, value: start.generationID.uuidString),
              sqlite3_step(statement) == SQLITE_ROW,
              text(from: statement, column: 0) == start.session.session.id.uuidString,
              text(from: statement, column: 1) == start.assistantID.uuidString,
              text(from: statement, column: 2) == GenerationStatus.generating,
              text(from: statement, column: 3) == start.branchFingerprint,
              text(from: statement, column: 4) == start.variantID?.uuidString,
              blob(from: statement, column: 5) == start.skeletonPayload else {
            return false
        }
        return true
    }

    private func generationStartFailure(
        from failure: SQLiteTransactionFailure?
    ) -> GenerationStartFailure {
        guard let failure else { return .rejected }
        return generationStartFailure(
            fromExtendedCode: failure.extendedCode,
            fallback: .unavailable
        )
    }

    private func generationStartFailure(
        fromExtendedCode extendedCode: Int32,
        fallback: GenerationStartFailure
    ) -> GenerationStartFailure {
        switch extendedCode & 0xFF {
        case SQLITE_OK:
            return fallback
        case SQLITE_BUSY, SQLITE_LOCKED:
            return .locked
        case SQLITE_FULL:
            return .storageFull
        case SQLITE_CORRUPT, SQLITE_NOTADB:
            return .corrupt
        case SQLITE_CONSTRAINT, SQLITE_SCHEMA, SQLITE_MISMATCH, SQLITE_MISUSE:
            return .rejected
        default:
            return fallback
        }
    }

    @discardableResult
    func appendStreamDelta(
        generationID: UUID,
        kind: String,
        payload: String,
        sequence: Int64,
        conflictSnapshotPayload: String? = nil
    ) -> Bool {
        appendStreamDeltaResult(
            generationID: generationID,
            kind: kind,
            payload: payload,
            sequence: sequence,
            conflictSnapshotPayload: conflictSnapshotPayload
        ).succeeded
    }

    func appendStreamDeltaResult(
        generationID: UUID,
        kind: String,
        payload: String,
        sequence: Int64,
        conflictSnapshotPayload: String? = nil
    ) -> StreamDeltaResult {
        syncOnQueue {
            guard ready, let database else {
                return .failed(.unavailable)
            }
            guard sequence >= 0 else {
                return .failed(.rejected)
            }
            // Clear a stale connection error so a logical lease rejection is
            // never classified from an unrelated earlier SQLite failure.
            _ = execute("SELECT 1;", database: database)
            let data = Data(payload.utf8)
            let digest = Self.sha256(data)
            let now = Date().timeIntervalSince1970
            var committed = appendStreamDeltaAttemptLocked(
                generationID: generationID,
                kind: kind,
                data: data,
                digest: digest,
                sequence: sequence,
                conflictSnapshotPayload: conflictSnapshotPayload,
                now: now,
                database: database
            )
            var failure = lastSQLiteTransactionFailure
            if committed || streamDeltaIsDurableLocked(
                generationID: generationID,
                kind: kind,
                dataDigest: digest,
                sequence: sequence,
                conflictSnapshotPayload: conflictSnapshotPayload,
                database: database
            ) {
                return .committed
            }

            // SQLITE_BUSY has already consumed the shared one-second wall
            // budget. SQLITE_LOCKED bypasses the busy handler, so retry it
            // exactly once after every statement is finalized and the failed
            // transaction is confirmed closed.
            if failure?.primaryCode == SQLITE_LOCKED,
               failure?.transactionClosed == true {
                committed = appendStreamDeltaAttemptLocked(
                    generationID: generationID,
                    kind: kind,
                    data: data,
                    digest: digest,
                    sequence: sequence,
                    conflictSnapshotPayload: conflictSnapshotPayload,
                    now: now,
                    database: database
                )
                failure = lastSQLiteTransactionFailure
                if committed || streamDeltaIsDurableLocked(
                    generationID: generationID,
                    kind: kind,
                    dataDigest: digest,
                    sequence: sequence,
                    conflictSnapshotPayload: conflictSnapshotPayload,
                    database: database
                ) {
                    return .committed
                }
            }

            return .failed(generationStartFailure(from: failure))
        }
    }

    private func appendStreamDeltaAttemptLocked(
        generationID: UUID,
        kind: String,
        data: Data,
        digest: String,
        sequence: Int64,
        conflictSnapshotPayload: String?,
        now: Double,
        database: OpaquePointer
    ) -> Bool {
        transaction(database: database) {
            guard generationExistsAndWritableLocked(generationID, database: database),
                  generationLeaseMatchesStoredSessionLocked(
                      generationID,
                      database: database
                  ) else {
                return false
            }

            let lookupSQL = """
                SELECT payload, digest FROM stream_chunks
                WHERE generation_id = ? AND sequence = ? AND kind = ?;
                """
            if let lookup = prepare(lookupSQL, database: database) {
                defer { sqlite3_finalize(lookup) }
                _ = bindText(lookup, index: 1, value: generationID.uuidString)
                _ = bindInt64(lookup, index: 2, value: sequence)
                _ = bindText(lookup, index: 3, value: kind)
                let lookupResult = sqlite3_step(lookup)
                if lookupResult == SQLITE_ROW {
                    let oldDigest = text(from: lookup, column: 1) ?? ""
                    guard oldDigest != digest else { return true }
                    // A commit can succeed while the caller observes an
                    // error. Retrying the same (sequence, kind) must not
                    // permanently block this generation; retain the already
                    // stored chunk and add a deterministic full snapshot.
                    let snapshotData: Data
                    if let conflictSnapshotPayload {
                        snapshotData = Data(conflictSnapshotPayload.utf8)
                    } else if kind.hasSuffix("_snapshot") {
                        snapshotData = data
                    } else {
                        return false
                    }
                    return appendConflictSnapshotLocked(
                        generationID: generationID,
                        kind: kind,
                        data: snapshotData,
                        digest: Self.sha256(snapshotData),
                        now: now,
                        database: database
                    )
                }
                guard lookupResult == SQLITE_DONE else { return false }
            } else {
                return false
            }

            let insertSQL = """
                INSERT INTO stream_chunks(
                    generation_id, sequence, kind, payload, digest, created_at
                ) VALUES (?, ?, ?, ?, ?, ?);
                """
            guard let insert = prepare(insertSQL, database: database) else { return false }
            defer { sqlite3_finalize(insert) }
            guard bindText(insert, index: 1, value: generationID.uuidString),
                  bindInt64(insert, index: 2, value: sequence),
                  bindText(insert, index: 3, value: kind),
                  bindBlob(insert, index: 4, value: data),
                  bindText(insert, index: 5, value: digest),
                  bindDouble(insert, index: 6, value: now),
                  sqlite3_step(insert) == SQLITE_DONE else {
                return false
            }

            let generationSQL = """
                UPDATE generations SET
                    next_sequence = CASE WHEN next_sequence < ? THEN ? ELSE next_sequence END,
                    persisted_text_bytes = persisted_text_bytes + ?,
                    persisted_reasoning_bytes = persisted_reasoning_bytes + ?,
                    updated_at = ?
                WHERE id = ?;
                """
            guard let generation = prepare(generationSQL, database: database) else { return false }
            defer { sqlite3_finalize(generation) }
            let isReasoning = kind.lowercased().contains("reason")
            let textBytes: Int64 = isReasoning ? 0 : Int64(data.count)
            let reasoningBytes: Int64 = isReasoning ? Int64(data.count) : 0
            return bindInt64(generation, index: 1, value: sequence + 1)
                && bindInt64(generation, index: 2, value: sequence + 1)
                && bindInt64(generation, index: 3, value: textBytes)
                && bindInt64(generation, index: 4, value: reasoningBytes)
                && bindDouble(generation, index: 5, value: now)
                && bindText(generation, index: 6, value: generationID.uuidString)
                && sqlite3_step(generation) == SQLITE_DONE
        }
    }

    private func streamDeltaIsDurableLocked(
        generationID: UUID,
        kind: String,
        dataDigest: String,
        sequence: Int64,
        conflictSnapshotPayload: String?,
        database: OpaquePointer
    ) -> Bool {
        let exactSQL = """
            SELECT 1 FROM stream_chunks
            WHERE generation_id = ? AND sequence = ? AND kind = ? AND digest = ?
            LIMIT 1;
            """
        if let exact = prepare(exactSQL, database: database) {
            defer { sqlite3_finalize(exact) }
            if bindText(exact, index: 1, value: generationID.uuidString),
               bindInt64(exact, index: 2, value: sequence),
               bindText(exact, index: 3, value: kind),
               bindText(exact, index: 4, value: dataDigest),
               sqlite3_step(exact) == SQLITE_ROW {
                return true
            }
        }

        let snapshotDigest: String
        if let conflictSnapshotPayload {
            snapshotDigest = Self.sha256(Data(conflictSnapshotPayload.utf8))
        } else if kind.hasSuffix("_snapshot") {
            // A snapshot retry may be assigned a later sequence when the same
            // sequence already contains a different, previously committed
            // payload. Match that exact full snapshot by digest.
            snapshotDigest = dataDigest
        } else {
            return false
        }
        let snapshotKind = kind.hasSuffix("_snapshot") ? kind : "\(kind)_snapshot"
        let snapshotSQL = """
            SELECT 1 FROM stream_chunks
            WHERE generation_id = ? AND kind = ? AND digest = ? LIMIT 1;
            """
        guard let snapshot = prepare(snapshotSQL, database: database) else { return false }
        defer { sqlite3_finalize(snapshot) }
        return bindText(snapshot, index: 1, value: generationID.uuidString)
            && bindText(snapshot, index: 2, value: snapshotKind)
            && bindText(snapshot, index: 3, value: snapshotDigest)
            && sqlite3_step(snapshot) == SQLITE_ROW
    }

    private func appendConflictSnapshotLocked(
        generationID: UUID,
        kind: String,
        data: Data,
        digest: String,
        now: Double,
        database: OpaquePointer
    ) -> Bool {
        let snapshotKind = kind.hasSuffix("_snapshot") ? kind : "\(kind)_snapshot"
        let duplicateSQL = """
            SELECT 1 FROM stream_chunks
            WHERE generation_id = ? AND kind = ? AND digest = ? LIMIT 1;
            """
        guard let duplicate = prepare(duplicateSQL, database: database) else { return false }
        defer { sqlite3_finalize(duplicate) }
        guard bindText(duplicate, index: 1, value: generationID.uuidString),
              bindText(duplicate, index: 2, value: snapshotKind),
              bindText(duplicate, index: 3, value: digest) else {
            return false
        }
        let duplicateResult = sqlite3_step(duplicate)
        if duplicateResult == SQLITE_ROW {
            return true
        }
        guard duplicateResult == SQLITE_DONE else { return false }

        let familyKinds: String
        if kind.lowercased().contains("reason") {
            familyKinds = "'reasoning', 'reasoning_snapshot'"
        } else {
            familyKinds = "'text', 'text_snapshot'"
        }
        let nextSQL = "SELECT COALESCE(MAX(sequence), -1) + 1 FROM stream_chunks "
            + "WHERE generation_id = ? AND kind IN ("
            + familyKinds
            + ");"
        guard let next = prepare(nextSQL, database: database) else { return false }
        defer { sqlite3_finalize(next) }
        guard bindText(next, index: 1, value: generationID.uuidString),
              sqlite3_step(next) == SQLITE_ROW else {
            return false
        }
        let sequence = sqlite3_column_int64(next, 0)

        let insertSQL = """
            INSERT INTO stream_chunks(
                generation_id, sequence, kind, payload, digest, created_at
            ) VALUES (?, ?, ?, ?, ?, ?);
            """
        guard let insert = prepare(insertSQL, database: database) else { return false }
        defer { sqlite3_finalize(insert) }
        guard bindText(insert, index: 1, value: generationID.uuidString),
              bindInt64(insert, index: 2, value: sequence),
              bindText(insert, index: 3, value: snapshotKind),
              bindBlob(insert, index: 4, value: data),
              bindText(insert, index: 5, value: digest),
              bindDouble(insert, index: 6, value: now),
              sqlite3_step(insert) == SQLITE_DONE else {
            return false
        }

        let updateSQL = """
            UPDATE generations SET
                next_sequence = CASE WHEN next_sequence < ? THEN ? ELSE next_sequence END,
                persisted_text_bytes = persisted_text_bytes + ?,
                persisted_reasoning_bytes = persisted_reasoning_bytes + ?,
                updated_at = ?
            WHERE id = ?;
            """
        guard let update = prepare(updateSQL, database: database) else { return false }
        defer { sqlite3_finalize(update) }
        let isReasoning = kind.lowercased().contains("reason")
        let textBytes: Int64 = isReasoning ? 0 : Int64(data.count)
        let reasoningBytes: Int64 = isReasoning ? Int64(data.count) : 0
        return bindInt64(update, index: 1, value: sequence + 1)
            && bindInt64(update, index: 2, value: sequence + 1)
            && bindInt64(update, index: 3, value: textBytes)
            && bindInt64(update, index: 4, value: reasoningBytes)
            && bindDouble(update, index: 5, value: now)
            && bindText(update, index: 6, value: generationID.uuidString)
            && sqlite3_step(update) == SQLITE_DONE
    }

    @discardableResult
    func finishGeneration(
        generationID: UUID,
        session: ChatSession,
        status: String = GenerationStatus.finished
    ) -> Bool {
        syncOnQueue {
            guard ready, let database,
                  let lease = generationLeaseLocked(generationID, database: database),
                  lease.sessionID == session.id else {
                return false
            }
            let alreadyAtRequestedStatus = lease.status == status
            var terminalSession = session
            guard let terminalToolStateChanged = applyTerminalToolCallStatesLocked(
                generationID: generationID.uuidString,
                assistantID: lease.assistantID,
                session: &terminalSession,
                now: Date().timeIntervalSince1970,
                database: database
            ) else {
                return false
            }
            let hasUnfinishedToolCalls = hasUnfinishedToolCallsLocked(
                generationID: generationID,
                database: database
            )
            if alreadyAtRequestedStatus && !terminalToolStateChanged && !hasUnfinishedToolCalls {
                return true
            }
            if terminalToolStateChanged {
                terminalSession.persistenceRevision += 1
                terminalSession.updatedAt = Date(
                    timeIntervalSince1970: max(
                        Date().timeIntervalSince1970,
                        terminalSession.updatedAt.timeIntervalSince1970
                            + Self.sessionTimestampStep
                    )
                )
            }
            guard let prepared = prepareSessionAndAttachments(
                terminalSession,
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
                let canReconcileAlreadyTerminal = alreadyAtRequestedStatus
                    && generationLeaseLocked(generationID, database: database)?.status == status
                guard (
                          generationExistsAndWritableLocked(generationID, database: database)
                              || canReconcileAlreadyTerminal
                      ),
                      generationLeaseMatchesSessionLocked(
                          generationID,
                          session: prepared.session,
                          database: database
                      ) else {
                    return false
                }
                guard upsertPreparedSessionLocked(
                    prepared,
                    lightweight: context,
                    database: database,
                    now: now
                ) else { return false }

                let updateGenerationSQL = """
                    UPDATE generations
                    SET status = ?, skeleton_payload = NULL, updated_at = ?
                    WHERE id = ?;
                    """
                guard let updateGeneration = prepare(updateGenerationSQL, database: database) else {
                    return false
                }
                defer { sqlite3_finalize(updateGeneration) }
                guard bindText(updateGeneration, index: 1, value: status),
                      bindDouble(updateGeneration, index: 2, value: now),
                      bindText(updateGeneration, index: 3, value: generationID.uuidString),
                      sqlite3_step(updateGeneration) == SQLITE_DONE else {
                    return false
                }

                // A terminal generation must not leave an unfinished tool
                // lease behind. This is especially important when the
                // external tool completed but the final status write failed.
                let notExecutedToolsSQL = """
                    UPDATE tool_calls SET status = ?, updated_at = ?
                    WHERE generation_id = ? AND status = '\(ToolCallStatus.planned)';
                    """
                guard let notExecutedTools = prepare(notExecutedToolsSQL, database: database) else {
                    return false
                }
                defer { sqlite3_finalize(notExecutedTools) }
                guard bindText(notExecutedTools, index: 1, value: ToolCallStatus.notExecuted),
                      bindDouble(notExecutedTools, index: 2, value: now),
                      bindText(notExecutedTools, index: 3, value: generationID.uuidString),
                      sqlite3_step(notExecutedTools) == SQLITE_DONE else {
                    return false
                }
                let interruptedToolsSQL = """
                    UPDATE tool_calls SET status = ?, updated_at = ?
                    WHERE generation_id = ? AND status = '\(ToolCallStatus.running)';
                    """
                guard let interruptedTools = prepare(interruptedToolsSQL, database: database) else {
                    return false
                }
                defer { sqlite3_finalize(interruptedTools) }
                guard bindText(interruptedTools, index: 1, value: ToolCallStatus.failed),
                      bindDouble(interruptedTools, index: 2, value: now),
                      bindText(interruptedTools, index: 3, value: generationID.uuidString),
                      sqlite3_step(interruptedTools) == SQLITE_DONE else {
                    return false
                }

                if let branchFingerprint = generationBranchFingerprintLocked(
                    generationID,
                    database: database
                ), !branchFingerprint.isEmpty {
                    guard upsertLightweightContextLocked(
                        sessionID: session.id,
                        branchFingerprint: branchFingerprint,
                        context: context,
                        now: now,
                        database: database
                    ) else {
                        return false
                    }
                }

                // Canonical payload was verified before chunks are removed. If a
                // crash occurs, SQLite rolls back both operations atomically.
                let deleteSQL = "DELETE FROM stream_chunks WHERE generation_id = ?;"
                guard let delete = prepare(deleteSQL, database: database) else { return false }
                defer { sqlite3_finalize(delete) }
                return bindText(delete, index: 1, value: generationID.uuidString)
                    && sqlite3_step(delete) == SQLITE_DONE
            }
        }
    }

    @discardableResult
    func finishGeneration(
        _ generationID: UUID,
        session: ChatSession,
        status: String = GenerationStatus.finished
    ) -> Bool {
        finishGeneration(generationID: generationID, session: session, status: status)
    }

}
