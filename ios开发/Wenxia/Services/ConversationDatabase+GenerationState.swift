import Foundation
import SQLite3

extension ConversationDatabase {
    private func generationExistsLocked(_ id: UUID, database: OpaquePointer) -> Bool {
        let sql = "SELECT 1 FROM generations WHERE id = ? LIMIT 1;"
        guard let statement = prepare(sql, database: database) else { return false }
        defer { sqlite3_finalize(statement) }
        _ = bindText(statement, index: 1, value: id.uuidString)
        return sqlite3_step(statement) == SQLITE_ROW
    }

    func generationStateLocked(
        generationID: UUID,
        database: OpaquePointer
    ) -> GenerationState? {
        let sql = "SELECT session_id, status FROM generations WHERE id = ? LIMIT 1;"
        guard let statement = prepare(sql, database: database) else { return nil }
        defer { sqlite3_finalize(statement) }
        guard bindText(statement, index: 1, value: generationID.uuidString),
              sqlite3_step(statement) == SQLITE_ROW,
              let sessionValue = text(from: statement, column: 0),
              let sessionID = UUID(uuidString: sessionValue),
              let status = text(from: statement, column: 1) else {
            return nil
        }
        return GenerationState(sessionID: sessionID, status: status)
    }

    func generationExistsAndWritableLocked(_ id: UUID, database: OpaquePointer) -> Bool {
        let sql = "SELECT status FROM generations WHERE id = ? LIMIT 1;"
        guard let statement = prepare(sql, database: database) else { return false }
        defer { sqlite3_finalize(statement) }
        _ = bindText(statement, index: 1, value: id.uuidString)
        guard sqlite3_step(statement) == SQLITE_ROW else { return false }
        let status = text(from: statement, column: 0) ?? ""
        return status == GenerationStatus.pending || status == GenerationStatus.generating
    }

    func hasUnfinishedToolCallsLocked(
        generationID: UUID,
        database: OpaquePointer
    ) -> Bool {
        let sql = """
            SELECT 1 FROM tool_calls
            WHERE generation_id = ? AND status IN (?, ?)
            LIMIT 1;
            """
        guard let statement = prepare(sql, database: database) else { return true }
        defer { sqlite3_finalize(statement) }
        guard bindText(statement, index: 1, value: generationID.uuidString),
              bindText(statement, index: 2, value: ToolCallStatus.planned),
              bindText(statement, index: 3, value: ToolCallStatus.running) else {
            return true
        }
        let result = sqlite3_step(statement)
        return result != SQLITE_DONE
    }

    func generationBranchFingerprintLocked(
        _ id: UUID,
        database: OpaquePointer
    ) -> String? {
        let sql = "SELECT branch_fingerprint FROM generations WHERE id = ? LIMIT 1;"
        guard let statement = prepare(sql, database: database) else { return nil }
        defer { sqlite3_finalize(statement) }
        _ = bindText(statement, index: 1, value: id.uuidString)
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return text(from: statement, column: 0)
    }

    @discardableResult
    func updateGenerationStatusLocked(
        generationID: String,
        status: String,
        now: Double,
        database: OpaquePointer
    ) -> Bool {
        let sql = "UPDATE generations SET status = ?, updated_at = ? WHERE id = ?;"
        guard let statement = prepare(sql, database: database) else { return false }
        defer { sqlite3_finalize(statement) }
        guard bindText(statement, index: 1, value: status),
              bindDouble(statement, index: 2, value: now),
              bindText(statement, index: 3, value: generationID),
              sqlite3_step(statement) == SQLITE_DONE else {
            return false
        }
        return sqlite3_changes(database) > 0
    }

    struct GenerationLease {
        let sessionID: UUID
        let assistantID: UUID
        let branchFingerprint: String?
        let variantID: UUID?
        let status: String
    }

    func generationLeaseLocked(
        _ id: UUID,
        database: OpaquePointer
    ) -> GenerationLease? {
        let sql = """
            SELECT session_id, assistant_message_id, branch_fingerprint, variant_id, status
            FROM generations WHERE id = ? LIMIT 1;
            """
        guard let statement = prepare(sql, database: database) else { return nil }
        defer { sqlite3_finalize(statement) }
        guard bindText(statement, index: 1, value: id.uuidString),
              sqlite3_step(statement) == SQLITE_ROW,
              let sessionValue = text(from: statement, column: 0),
              let assistantValue = text(from: statement, column: 1),
              let sessionID = UUID(uuidString: sessionValue),
              let assistantID = UUID(uuidString: assistantValue) else {
            return nil
        }
        return GenerationLease(
            sessionID: sessionID,
            assistantID: assistantID,
            branchFingerprint: text(from: statement, column: 2),
            variantID: text(from: statement, column: 3).flatMap(UUID.init(uuidString:)),
            status: text(from: statement, column: 4) ?? ""
        )
    }

    func generationLeaseMatchesSessionLocked(
        _ id: UUID,
        session: ChatSession,
        database: OpaquePointer
    ) -> Bool {
        guard let lease = generationLeaseLocked(id, database: database),
              lease.sessionID == session.id,
              let message = session.messages.first(where: { $0.id == lease.assistantID }),
              message.role == .assistant,
              lease.variantID == message.activeAssistantVariantID else {
            return false
        }
        return lease.branchFingerprint
            == stableGenerationBranchFingerprint(session: session, assistantID: lease.assistantID)
    }

    func generationLeaseMatchesStoredSessionLocked(
        _ id: UUID,
        database: OpaquePointer
    ) -> Bool {
        guard let lease = generationLeaseLocked(id, database: database),
              let session = loadSessionLocked(id: lease.sessionID, database: database) else {
            return false
        }
        return generationLeaseMatchesSessionLocked(
            id,
            session: session,
            database: database
        )
    }

    func stableGenerationBranchFingerprint(
        session: ChatSession,
        assistantID: UUID
    ) -> String? {
        guard let index = session.messages.firstIndex(where: { $0.id == assistantID }) else {
            return nil
        }
        guard index > 0 else {
            return "v1:root"
        }
        return session.toolInteractionBranchFingerprint(
            through: session.messages[index - 1].id
        )
    }
}
