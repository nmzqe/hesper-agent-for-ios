import Foundation
import SQLite3

extension ConversationDatabase {
    // MARK: Sessions — full and lightweight contexts

    func loadSessions(
        recordAttachmentWarnings: Bool = true,
        preserveCorruptRows: Bool = true
    ) -> ConversationSessionsLoadResult {
        syncOnQueue {
            let firstAttempt = loadSessionsAttemptLocked(
                recordAttachmentWarnings: recordAttachmentWarnings,
                preserveCorruptRows: preserveCorruptRows
            )
            guard case .failure(.locked) = firstAttempt else {
                return firstAttempt
            }
            // SQLITE_LOCKED is connection-local. Every statement from the
            // first attempt has been finalized before this one immediate,
            // whole-scan retry; BUSY already used the shared one-second budget.
            return loadSessionsAttemptLocked(
                recordAttachmentWarnings: recordAttachmentWarnings,
                preserveCorruptRows: preserveCorruptRows
            )
        }
    }

    private func loadSessionsAttemptLocked(
        recordAttachmentWarnings: Bool,
        preserveCorruptRows: Bool
    ) -> ConversationSessionsLoadResult {
        guard ready, let database else {
            return .failure(readinessFailure ?? .unavailable)
        }
        #if DEBUG
        debugSessionScanCount += 1
        #endif

        let sql = """
                SELECT id, title, metadata_payload, '' AS lightweight_context, updated_at, revision
                FROM sessions
                ORDER BY sort_order ASC, updated_at DESC, id ASC;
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

            var result: [ChatSession] = []
            var stepResult = sqlite3_step(statement)
            while stepResult == SQLITE_ROW {
                guard let storedID = text(from: statement, column: 0),
                      let sessionID = UUID(uuidString: storedID),
                      let metadataPayload = blob(from: statement, column: 2),
                      var session = tryDecodeSessionMetadata(metadataPayload),
                      session.id == sessionID else {
                    // A malformed row is isolated; other sessions remain usable.
                    stepResult = sqlite3_step(statement)
                    continue
                }
                session.title = text(from: statement, column: 1) ?? session.title
                let storedUpdatedAt = sqlite3_column_double(statement, 4)
                if storedUpdatedAt.isFinite, storedUpdatedAt > 0 {
                    // The SQLite column is the canonical revision clock. The
                    // metadata payload can predate a monotonic bump made by a
                    // later retry, so never let an older embedded timestamp
                    // move the session backwards on reload.
                    session.updatedAt = Date(timeIntervalSince1970: storedUpdatedAt)
                }
                session.persistenceRevision = max(0, sqlite3_column_int64(statement, 5))
                let loadedMessages = loadMessagesLocked(
                    sessionID: sessionID,
                    database: database,
                    recordAttachmentWarnings: recordAttachmentWarnings,
                    preserveCorruptRows: preserveCorruptRows
                )
                let loadedToolInteractions = loadToolInteractionsLocked(
                    sessionID: sessionID,
                    database: database,
                    recordAttachmentWarnings: recordAttachmentWarnings,
                    preserveCorruptRows: preserveCorruptRows
                )
                guard loadedMessages.scanSucceeded,
                      loadedToolInteractions.scanSucceeded else {
                    return .failure(
                        loadedMessages.failure
                            ?? loadedToolInteractions.failure
                            ?? .scanFailed
                    )
                }
                session.messages = loadedMessages.values
                session.toolInteractions = loadedToolInteractions.values
                session.corruptionRecords = (
                    loadedMessages.corruptionRecords
                        + loadedToolInteractions.corruptionRecords
                ).sorted(by: corruptionRecordPrecedes)
                result.append(session)
                stepResult = sqlite3_step(statement)
            }
            guard stepResult == SQLITE_DONE else {
                return .failure(
                    conversationLoadFailure(
                        fromExtendedCode: stepResult,
                        fallback: .scanFailed
                    )
                )
            }
        return .success(result)
    }

    func loadSession(id: UUID) -> ChatSession? {
        syncOnQueue {
            guard ready, let database else { return nil }
            return loadSessionLocked(id: id, database: database)
        }
    }

    @discardableResult
    func saveSession(_ session: ChatSession) -> Bool {
        syncOnQueue {
            guard ready, database != nil else { return false }
            return saveSessionLocked(session)
        }
    }

    @discardableResult
    func restoreSessionSnapshot(_ session: ChatSession) -> ChatSession? {
        syncOnQueue {
            guard ready, let database else {
                return nil
            }
            let storedRevision = storedSessionVersionLocked(
                session.id,
                database: database
            )?.revision ?? session.persistenceRevision
            guard storedRevision < Int64.max else { return nil }
            var restored = session
            restored.persistenceRevision = max(
                storedRevision,
                session.persistenceRevision
            ) + 1
            restored.updatedAt = Date(
                timeIntervalSince1970: monotonicSessionTimestampLocked(
                    sessionID: session.id,
                    requested: Date().timeIntervalSince1970,
                    database: database
                )
            )
            guard saveSessionLocked(restored) else { return nil }
            return loadSessionLocked(id: session.id, database: database)
        }
    }

    @discardableResult
    func saveSessions(_ sessions: [ChatSession]) -> Bool {
        syncOnQueue {
            guard ready, database != nil else { return false }
            // Encode independently. One malformed session must not prevent the
            // other valid sessions from being saved.
            var allSucceeded = true
            for session in sessions {
                if !saveSessionLocked(session) {
                    allSucceeded = false
                }
            }
            return allSucceeded
        }
    }

    @discardableResult
    func saveSessionOrder(
        orderedSessionIDs: [UUID],
        deletedSessionIDs: Set<UUID> = []
    ) -> Bool {
        syncOnQueue {
            guard ready, let database else { return false }
            let committed = transaction(database: database) {
                let updateSQL = "UPDATE sessions SET sort_order = ? WHERE id = ?;"
                guard let update = prepare(updateSQL, database: database) else { return false }
                defer { sqlite3_finalize(update) }
                for (index, id) in orderedSessionIDs.enumerated() {
                    sqlite3_reset(update)
                    sqlite3_clear_bindings(update)
                    guard bindInt64(update, index: 1, value: Int64(index)),
                          bindText(update, index: 2, value: id.uuidString),
                          sqlite3_step(update) == SQLITE_DONE else {
                        return false
                    }
                }

                guard !deletedSessionIDs.isEmpty else { return true }
                let deleteSQL = "DELETE FROM sessions WHERE id = ?;"
                guard let delete = prepare(deleteSQL, database: database) else { return false }
                defer { sqlite3_finalize(delete) }
                for id in deletedSessionIDs {
                    sqlite3_reset(delete)
                    sqlite3_clear_bindings(delete)
                    guard bindText(delete, index: 1, value: id.uuidString),
                          sqlite3_step(delete) == SQLITE_DONE else {
                        return false
                    }
                }
                return true
            }
            guard committed else { return false }
            for sessionID in deletedSessionIDs {
                removeAttachmentDirectoryLocked(for: sessionID)
                // 第 249 条③：删掉的对话不再留着上次存的样子（同一个编号不会再用，这里只是不占内存）。
                encodedRows[sessionID] = nil
                encodedRowsOrder.removeAll { $0 == sessionID }
                committedSessions[sessionID] = nil
                committedSessionsOrder.removeAll { $0 == sessionID }
            }
            return true
        }
    }

    @discardableResult
    func deleteSessions(_ sessionIDs: Set<UUID>) -> Bool {
        saveSessionOrder(orderedSessionIDs: [], deletedSessionIDs: sessionIDs)
    }

    func loadLightweightContext(
        sessionID: UUID,
        branchFingerprint: String? = nil
    ) -> String? {
        syncOnQueue {
            guard ready, let database else { return nil }
            let branchKey = branchFingerprint ?? ""
            let branchSQL = """
                SELECT context FROM lightweight_contexts
                WHERE session_id = ? AND branch_fingerprint = ?;
                """
            if let statement = prepare(branchSQL, database: database) {
                defer { sqlite3_finalize(statement) }
                _ = bindText(statement, index: 1, value: sessionID.uuidString)
                _ = bindText(statement, index: 2, value: branchKey)
                if sqlite3_step(statement) == SQLITE_ROW {
                    return text(from: statement, column: 0)
                }
            }

            let fallbackSQL = "SELECT lightweight_context FROM sessions WHERE id = ?;"
            guard let fallback = prepare(fallbackSQL, database: database) else { return nil }
            defer { sqlite3_finalize(fallback) }
            _ = bindText(fallback, index: 1, value: sessionID.uuidString)
            guard sqlite3_step(fallback) == SQLITE_ROW else { return nil }
            return text(from: fallback, column: 0)
        }
    }

    @discardableResult
    func saveLightweightContext(
        _ context: String,
        sessionID: UUID,
        branchFingerprint: String? = nil
    ) -> Bool {
        syncOnQueue {
            guard ready, let database else { return false }
            let now = Date().timeIntervalSince1970
            let branchKey = branchFingerprint ?? ""
            return transaction(database: database) {
                let upsertSQL = """
                    INSERT INTO lightweight_contexts(session_id, branch_fingerprint, context, updated_at)
                    VALUES (?, ?, ?, ?)
                    ON CONFLICT(session_id, branch_fingerprint) DO UPDATE SET
                        context = excluded.context,
                        updated_at = excluded.updated_at;
                    """
                guard let statement = prepare(upsertSQL, database: database) else { return false }
                defer { sqlite3_finalize(statement) }
                guard bindText(statement, index: 1, value: sessionID.uuidString),
                      bindText(statement, index: 2, value: branchKey),
                      bindText(statement, index: 3, value: context),
                      bindDouble(statement, index: 4, value: now),
                      sqlite3_step(statement) == SQLITE_DONE else {
                    return false
                }

                // This table is a derived cache. Its refresh timestamp belongs
                // to lightweight_contexts; do not advance the canonical session
                // timestamp without a corresponding metadata payload update.
                let sessionSQL = """
                    UPDATE sessions SET lightweight_context = ? WHERE id = ?;
                    """
                guard let sessionStatement = prepare(sessionSQL, database: database) else { return false }
                defer { sqlite3_finalize(sessionStatement) }
                guard bindText(sessionStatement, index: 1, value: context),
                      bindText(sessionStatement, index: 2, value: sessionID.uuidString),
                      sqlite3_step(sessionStatement) == SQLITE_DONE else {
                    return false
                }
                return true
            }
        }
    }

    /// 第 249 条（11-22，长对话压力测试查出）：原来每次存对话都把每条消息全文、思考全文、工具结果全文用正则换空白，
    /// 再各留 500 / 240 / 320 字拼成一大段，写进 `sessions.lightweight_context` 和 `lightweight_contexts` 两三份；
    /// 对话越长越慢、每轮整份重写好几遍，但 App 里没有任何地方读它（`loadLightweightContext` 没人调用，会话列表没用这一列）。
    /// 发给模型的压缩摘要、压缩后的工具目录在 `ModelContext` 里现拼，和这个无关。现在不再生成：返回空串，
    /// `upsertLightweightContextLocked` 遇到空串不写；表和列留着，不改表结构，旧数据不动（下次存这个对话时 sessions 那一列会写成空串）。
    func lightweightContext(session: ChatSession) -> String {
        _ = session
        return ""
    }
}

extension ConversationDatabase {
    // MARK: 工具结果原文（第 108 条）

    // 第 108 条（10-30 用户："全量上下文 必须得全"）：给模型的工具结果截过时，截之前的完整原文存这里，查记录时才读。
    // 表在开库时补建（`createSupplementalSchema`），不改版本号，装回旧版也照常开库；删对话时跟着删（外键级联）。
    // 重新回答删掉的记录，原文留到删对话时一起删（只在这里多占点地方，不会被读到）。

    /// 存一条原文，写完才返回（紧接着的查记录要读得到）。对话还没进库这类写不进去时返回 false。
    @discardableResult
    func saveToolFullOutput(sessionID: UUID, outputID: UUID, content: String, createdAt: Date = Date()) async -> Bool {
        await asyncOnQueue {
            guard self.ready, let database = self.database else { return false }
            let sql = "INSERT OR REPLACE INTO tool_full_outputs(output_id, session_id, content, created_at) VALUES (?, ?, ?, ?);"
            guard let statement = self.prepare(sql, database: database) else { return false }
            defer { sqlite3_finalize(statement) }
            guard self.bindText(statement, index: 1, value: outputID.uuidString),
                  self.bindText(statement, index: 2, value: sessionID.uuidString),
                  self.bindText(statement, index: 3, value: content),
                  self.bindDouble(statement, index: 4, value: createdAt.timeIntervalSince1970) else {
                return false
            }
            return sqlite3_step(statement) == SQLITE_DONE
        }
    }

    /// 按编号读原文；没有就是 nil（写的时候没写进去、对话删了）。
    func toolFullOutput(outputID: UUID) async -> String? {
        await asyncOnQueue {
            guard self.ready, let database = self.database else { return nil }
            let sql = "SELECT content FROM tool_full_outputs WHERE output_id = ? LIMIT 1;"
            guard let statement = self.prepare(sql, database: database) else { return nil }
            defer { sqlite3_finalize(statement) }
            guard self.bindText(statement, index: 1, value: outputID.uuidString),
                  sqlite3_step(statement) == SQLITE_ROW else {
                return nil
            }
            return self.text(from: statement, column: 0)
        }
    }
}
