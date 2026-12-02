import Foundation
import SQLite3
import CryptoKit

extension ConversationDatabase {
    // MARK: SQLite helpers

    func transaction(
        database: OpaquePointer,
        body: () -> Bool
    ) -> Bool {
        lastSQLiteTransactionFailure = nil
        let beginResult = executeResult("BEGIN IMMEDIATE;", database: database)
        guard beginResult == SQLITE_OK else {
            lastSQLiteTransactionFailure = SQLiteTransactionFailure(
                extendedCode: sqlite3_extended_errcode(database),
                phase: .begin,
                transactionClosed: sqlite3_get_autocommit(database) != 0
            )
            return false
        }
        if body() {
            let commitResult = executeResult("COMMIT;", database: database)
            guard commitResult == SQLITE_OK else {
                let commitCode = sqlite3_extended_errcode(database)
                _ = executeResult("ROLLBACK;", database: database)
                lastSQLiteTransactionFailure = SQLiteTransactionFailure(
                    extendedCode: commitCode,
                    phase: .commit,
                    transactionClosed: sqlite3_get_autocommit(database) != 0
                )
                return false
            }
            return true
        }
        let bodyCode = sqlite3_extended_errcode(database)
        let rollbackResult = executeResult("ROLLBACK;", database: database)
        let rollbackCode = sqlite3_extended_errcode(database)
        let actualFailureCode: Int32?
        if bodyCode != SQLITE_OK {
            actualFailureCode = bodyCode
        } else if rollbackResult != SQLITE_OK {
            actualFailureCode = rollbackCode
        } else {
            // A transaction body can deliberately return false for a revision,
            // lease or snapshot mismatch. That is a state rejection, not the
            // connection's previous SQLite error and must never trigger retry.
            actualFailureCode = nil
        }
        lastSQLiteTransactionFailure = actualFailureCode.map {
            SQLiteTransactionFailure(
                extendedCode: $0,
                phase: .body,
                transactionClosed: sqlite3_get_autocommit(database) != 0
            )
        }
        return false
    }

    @discardableResult
    func execute(_ sql: String, database: OpaquePointer) -> Bool {
        executeResult(sql, database: database) == SQLITE_OK
    }

    @discardableResult
    private func executeResult(_ sql: String, database: OpaquePointer) -> Int32 {
        var errorMessage: UnsafeMutablePointer<CChar>?
        let result = sqlite3_exec(database, sql, nil, nil, &errorMessage)
        if let errorMessage {
            sqlite3_free(errorMessage)
        }
        return result
    }

    func prepare(_ sql: String, database: OpaquePointer) -> OpaquePointer? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else {
            if let statement { sqlite3_finalize(statement) }
            return nil
        }
        return statement
    }

    func queryInt32(
        _ sql: String,
        database: OpaquePointer,
        value: inout Int32
    ) -> Bool {
        guard let statement = prepare(sql, database: database) else { return false }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { return false }
        value = sqlite3_column_int(statement, 0)
        return true
    }

    func bindText(_ statement: OpaquePointer, index: Int32, value: String) -> Bool {
        value.withCString { pointer in
            sqlite3_bind_text(statement, index, pointer, -1, sqliteTransient)
        } == SQLITE_OK
    }

    func bindOptionalText(_ statement: OpaquePointer, index: Int32, value: String?) -> Bool {
        guard let value else { return sqlite3_bind_null(statement, index) == SQLITE_OK }
        return bindText(statement, index: index, value: value)
    }

    func bindOptionalDouble(
        _ statement: OpaquePointer,
        index: Int32,
        value: Double?
    ) -> Bool {
        guard let value else { return sqlite3_bind_null(statement, index) == SQLITE_OK }
        return bindDouble(statement, index: index, value: value)
    }

    func bindInt64(_ statement: OpaquePointer, index: Int32, value: Int64) -> Bool {
        sqlite3_bind_int64(statement, index, value) == SQLITE_OK
    }

    func bindDouble(_ statement: OpaquePointer, index: Int32, value: Double) -> Bool {
        sqlite3_bind_double(statement, index, value) == SQLITE_OK
    }

    func bindBlob(_ statement: OpaquePointer, index: Int32, value: Data) -> Bool {
        value.withUnsafeBytes { bytes in
            sqlite3_bind_blob(
                statement,
                index,
                bytes.baseAddress,
                Int32(value.count),
                sqliteTransient
            )
        } == SQLITE_OK
    }

    func text(from statement: OpaquePointer, column: Int32) -> String? {
        guard let pointer = sqlite3_column_text(statement, column) else { return nil }
        return String(cString: pointer)
    }

    func blob(from statement: OpaquePointer, column: Int32) -> Data? {
        let length = sqlite3_column_bytes(statement, column)
        guard length >= 0 else { return nil }
        guard let pointer = sqlite3_column_blob(statement, column) else {
            return length == 0 ? Data() : nil
        }
        return Data(bytes: pointer, count: Int(length))
    }

    func tryEncodeSession(_ session: ChatSession) -> Data? {
        try? encoder.encode(session)
    }

    func tryDecodeSessionMetadata(_ data: Data) -> ChatSession? {
        try? decoder.decode(ChatSession.self, from: data)
    }

    func tryDecodeSession(_ data: Data) -> ChatSession? {
        try? decoder.decode(ChatSession.self, from: data)
    }

    func tryEncodeMessage(_ message: ChatMessage) -> Data? {
        try? encoder.encode(message)
    }

    func tryDecodeMessage(_ data: Data) -> ChatMessage? {
        try? decoder.decode(ChatMessage.self, from: data)
    }

    func tryEncodeToolInteraction(_ record: ToolInteractionRecord) -> Data? {
        try? encoder.encode(record)
    }

    func tryDecodeToolInteraction(_ data: Data) -> ToolInteractionRecord? {
        try? decoder.decode(ToolInteractionRecord.self, from: data)
    }

    func compact(_ value: String, limit: Int) -> String {
        if value.count <= limit { return value }
        return String(value.prefix(limit)) + "…"
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).lowercaseHex
    }
}

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
