import Foundation
import SQLite3
import OSLog

private final class SQLiteBusyWaitBudget {
    private static let maximumWaitNanoseconds: UInt64 = 1_000_000_000
    private static let pollingNanoseconds: UInt64 = 5_000_000
    private var startedAtNanoseconds: UInt64?

    func handleBusy(attempt: Int32) -> Int32 {
        let now = DispatchTime.now().uptimeNanoseconds
        if attempt == 0 || startedAtNanoseconds == nil {
            startedAtNanoseconds = now
        }
        guard let startedAtNanoseconds else { return 0 }
        let elapsed = now >= startedAtNanoseconds
            ? now - startedAtNanoseconds
            : Self.maximumWaitNanoseconds
        guard elapsed < Self.maximumWaitNanoseconds else {
            self.startedAtNanoseconds = nil
            return 0
        }
        let remaining = Self.maximumWaitNanoseconds - elapsed
        Thread.sleep(
            forTimeInterval: Double(min(Self.pollingNanoseconds, remaining))
                / 1_000_000_000
        )
        return 1
    }
}

private let conversationDatabaseBusyHandler:
    @convention(c) (UnsafeMutableRawPointer?, Int32) -> Int32 = { context, attempt in
        guard let context else { return 0 }
        return Unmanaged<SQLiteBusyWaitBudget>
            .fromOpaque(context)
            .takeUnretainedValue()
            .handleBusy(attempt: attempt)
    }

/// The new, self-contained conversation database.
///
/// This type intentionally knows nothing about the retired JSON repositories.  A
/// failed open or schema check leaves the database untouched and makes all
/// mutating operations return `false`.
final class ConversationDatabase: @unchecked Sendable {
    static let shared = ConversationDatabase()

    enum ConversationLoadFailure: Sendable, Equatable {
        case unavailable
        case busy
        case locked
        case storageFull
        case corrupt
        case incompatibleSchema
        case scanFailed
    }

    enum ConversationSessionsLoadResult: Sendable {
        case success([ChatSession])
        case failure(ConversationLoadFailure)

        var sessions: [ChatSession]? {
            guard case let .success(sessions) = self else { return nil }
            return sessions
        }

        var failure: ConversationLoadFailure? {
            guard case let .failure(failure) = self else { return nil }
            return failure
        }
    }

    struct ConversationRecoveryResult: Sendable, Equatable {
        let changedCount: Int
        let failure: ConversationLoadFailure?

        var succeeded: Bool {
            failure == nil
        }

        static func completed(changedCount: Int) -> Self {
            Self(changedCount: changedCount, failure: nil)
        }

        static func failed(_ failure: ConversationLoadFailure) -> Self {
            Self(changedCount: 0, failure: failure)
        }
    }


    enum GenerationStatus {
        static let pending = "pending"
        static let generating = "generating"
        static let streaming = "streaming"
        static let finished = "finished"
        static let interrupted = "interrupted"
        static let recoveryConflict = "recovery_conflict"
        static let recoveryIncomplete = "recovery_incomplete"
        static let failed = "failed"
        static let cancelled = "cancelled"
        static let unknown = "unknown"
    }

    struct GenerationState: Sendable {
        let sessionID: UUID
        let status: String
    }

    enum GenerationStartFailure: Sendable, Equatable {
        case locked
        case storageFull
        case corrupt
        case rejected
        case unavailable
    }

    struct GenerationStartResult: Sendable, Equatable {
        let generationID: UUID?
        let failure: GenerationStartFailure?

        static func committed(_ generationID: UUID) -> Self {
            Self(generationID: generationID, failure: nil)
        }

        static func failed(_ failure: GenerationStartFailure) -> Self {
            Self(generationID: nil, failure: failure)
        }
    }

    struct StreamDeltaResult: Sendable, Equatable {
        let succeeded: Bool
        let failure: GenerationStartFailure?

        static var committed: Self {
            Self(succeeded: true, failure: nil)
        }

        static func failed(_ failure: GenerationStartFailure) -> Self {
            Self(succeeded: false, failure: failure)
        }
    }

    struct SQLiteTransactionFailure {
        enum Phase {
            case begin
            case body
            case commit
        }

        let extendedCode: Int32
        let phase: Phase
        let transactionClosed: Bool

        var primaryCode: Int32 {
            extendedCode & 0xFF
        }
    }

    struct MemorySnapshot: Sendable {
        let version: Int64
        let entries: [PersistentMemoryItem]
    }

    private static let schemaVersion = 11
    private static let databaseDirectoryName = "Conversations-v4"
    private static let databaseFileName = "conversations.sqlite"
    private static let queueLabel = "local.wenxia.conversation-database"
    static let terminalGenerationRetentionInterval: TimeInterval = 30 * 24 * 60 * 60
    static let orphanAttachmentGraceInterval: TimeInterval = 24 * 60 * 60
    static let sessionTimestampStep: TimeInterval = 0.000001
    static let operationRetryDelays: [UInt64] = [
        0,
        500_000_000,
        1_500_000_000,
        3_000_000_000
    ]
    static let logger = Logger(
        subsystem: "local.wenxia.app",
        category: "ConversationDatabase"
    )

    let fileManager: FileManager
    private let applicationSupportDirectoryOverride: URL?
    private let sqliteBusyWaitBudget = SQLiteBusyWaitBudget()
    let queue = DispatchQueue(label: ConversationDatabase.queueLabel)
    let queueKey = DispatchSpecificKey<Void>()
    let encoder: JSONEncoder
    let decoder: JSONDecoder
    var database: OpaquePointer?
    var ready = false
    var readinessFailure: ConversationLoadFailure?
    private var hasObservedConversationDatabase = false
    private var isInitializingFreshConversationDatabase = false
    var lastSQLiteTransactionFailure: SQLiteTransactionFailure?
    var didRunMaintenance = false
    #if DEBUG
    /// 第 90 条回归用：整读对话、整库检查各跑了几次（开 App 应各是 1 和 0）。
    var debugSessionScanCount = 0
    var debugIntegrityCheckCount = 0
    /// 第 336 条回归用：开 App 收尾时有几条生成收不了尾、被单独标成恢复冲突。
    var regressionRecoveryConflictCount = 0
    #endif
    /// 第 249 条①（11-24 用户定）：每个生成上次完整核对通过时的租约和对话版本（库的队列上读写）。
    var verifiedGenerationLeases: [UUID: VerifiedGenerationLease] = [:]
    /// 第 249 条③（11-24 用户定）：最近存过的几个对话（最多 `encodedRowsLimit` 个）里，每条消息、工具记录上次存的样子
    /// （附件外置之后）和编码指纹；`encodedRowsOrder` 最近用过的排最后。库的队列上读写。
    var encodedRows: [UUID: EncodedRows] = [:]
    var encodedRowsOrder: [UUID] = []
    static let encodedRowsLimit = 3
    /// 第 249 条②（11-24 定）：最近写进库的几个对话（最多 `encodedRowsLimit` 个），各留一份"整段读库会读出来的样子"
    /// （附件还没挂上）和写完时库里的版本。存完读回先用它，库里版本对不上就照旧整段读。库的队列上读写。
    var committedSessions: [UUID: CommittedSession] = [:]
    var committedSessionsOrder: [UUID] = []
    private var reportedAttachmentLossKeys = Set<String>()
    private var pendingAttachmentWarnings: [String] = []

    init(
        fileManager: FileManager = .default,
        applicationSupportDirectory: URL? = nil
    ) {
        self.fileManager = fileManager
        self.applicationSupportDirectoryOverride = applicationSupportDirectory
        let jsonEncoder = JSONEncoder()
        jsonEncoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(date.timeIntervalSinceReferenceDate.bitPattern)
        }
        jsonEncoder.outputFormatting = [.sortedKeys]
        encoder = jsonEncoder
        let jsonDecoder = JSONDecoder()
        jsonDecoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let bitPattern = try container.decode(UInt64.self)
            return Date(timeIntervalSinceReferenceDate: Double(bitPattern: bitPattern))
        }
        decoder = jsonDecoder

        queue.setSpecific(key: queueKey, value: ())
        queue.sync {
            openAndPrepareDatabase()
        }
    }

    deinit {
        if let database {
            sqlite3_close(database)
        }
    }

    var databaseURL: URL? {
        syncOnQueue { resolvedDatabaseURL() }
    }

    var isReady: Bool {
        syncOnQueue { ready }
    }

    /// Confirms the terminal generation and the exact requested session
    /// snapshot. A timestamp-only check can accept an older payload when two
    /// writes happen inside the same revision tick.
    func terminalGenerationMatchesSession(
        generationID: UUID,
        sessionID: UUID,
        assistantID: UUID,
        status: String,
        session: ChatSession
    ) -> Bool {
        syncOnQueue {
            guard ready, let database else { return false }
            return terminalGenerationMatchesSessionLocked(
                generationID: generationID,
                sessionID: sessionID,
                assistantID: assistantID,
                status: status,
                session: session,
                database: database
            )
        }
    }

    func terminalGenerationMatchesSessionLocked(
        generationID: UUID,
        sessionID: UUID,
        assistantID: UUID,
        status: String,
        session: ChatSession,
        database: OpaquePointer
    ) -> Bool {
        guard session.id == sessionID,
              session.messages.contains(where: { $0.id == assistantID }),
              let state = generationStateLocked(generationID: generationID, database: database),
              state.sessionID == sessionID,
              state.status == status,
              !hasUnfinishedToolCallsLocked(
                  generationID: generationID,
                  database: database
              ),
              var stored = loadSessionLocked(id: sessionID, database: database) else {
            return false
        }
        stored.updatedAt = session.updatedAt
        guard let requestedPayload = tryEncodeSession(session),
              let storedPayload = tryEncodeSession(stored) else {
            return false
        }
        return requestedPayload == storedPayload
    }

    func consumeAttachmentWarningMessage() -> String? {
        syncOnQueue {
            guard !pendingAttachmentWarnings.isEmpty else { return nil }
            defer { pendingAttachmentWarnings.removeAll() }
            return pendingAttachmentWarnings.joined(separator: "\n\n")
        }
    }

    // MARK: Initialization

    private func openAndPrepareDatabase() {
        ready = false
        // 第 249 条②：重新打开库（可能修过、换过）后，不沿用之前记下的"刚写进库的那份"。
        committedSessions.removeAll()
        committedSessionsOrder.removeAll()
        readinessFailure = .unavailable
        guard let url = resolvedDatabaseURL() else {
            Self.logger.error("无法解析 Conversations-v4 数据库路径")
            return
        }
        let directory = url.deletingLastPathComponent()
        let directoryExisted = fileManager.fileExists(atPath: directory.path)
        let existed = fileManager.fileExists(atPath: url.path)
        if existed {
            hasObservedConversationDatabase = true
        }
        var mayCreateDatabase = false
        if !existed, !hasObservedConversationDatabase {
            if !directoryExisted {
                mayCreateDatabase = true
            } else {
                do {
                    let existingNames = try fileManager.contentsOfDirectory(
                        atPath: directory.path
                    ).filter { $0 != ".DS_Store" }
                    mayCreateDatabase = existingNames.isEmpty
                } catch {
                    Self.logger.error(
                        "无法确认 Conversations-v4 目录是否为空，未创建替代空库：\(error.localizedDescription, privacy: .public)"
                    )
                    return
                }
            }
        }
        guard existed || mayCreateDatabase else {
            Self.logger.error(
                "Conversations-v4 目录已存在但主数据库缺失，未创建替代空库"
            )
            return
        }
        if mayCreateDatabase {
            isInitializingFreshConversationDatabase = true
        }
        let shouldInitializeSchema = isInitializingFreshConversationDatabase
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            Self.logger.error(
                "无法创建 Conversations-v4 目录：\(error.localizedDescription, privacy: .public)"
            )
            return
        }

        let openFlags = SQLITE_OPEN_READWRITE
            | SQLITE_OPEN_FULLMUTEX
            | (mayCreateDatabase ? SQLITE_OPEN_CREATE : 0)
        var opened: OpaquePointer?
        let openResult = sqlite3_open_v2(
            url.path,
            &opened,
            openFlags,
            nil
        )
        guard openResult == SQLITE_OK, let opened else {
            let extendedCode = opened.map(sqlite3_extended_errcode) ?? openResult
            readinessFailure = conversationLoadFailure(
                fromExtendedCode: extendedCode,
                fallback: .unavailable
            )
            if let opened { sqlite3_close(opened) }
            Self.logger.error("无法打开 Conversations-v4 SQLite 数据库")
            return
        }
        hasObservedConversationDatabase = true
        database = opened

        guard configure(opened) else {
            readinessFailure = conversationLoadFailure(
                fromExtendedCode: sqlite3_extended_errcode(opened),
                fallback: .unavailable
            )
            sqlite3_close(opened)
            database = nil
            Self.logger.error("Conversations-v4 SQLite 配置失败")
            return
        }

        var storedSchemaVersion: Int32 = 0
        guard queryInt32(
            "PRAGMA user_version;",
            database: opened,
            value: &storedSchemaVersion
        ) else {
            readinessFailure = conversationLoadFailure(
                fromExtendedCode: sqlite3_extended_errcode(opened),
                fallback: .incompatibleSchema
            )
            sqlite3_close(opened)
            database = nil
            Self.logger.error("Conversations-v4 schema 版本读取失败，未使用该数据库")
            return
        }
        let shouldCreateSchema = shouldInitializeSchema && storedSchemaVersion == 0
        if !shouldCreateSchema {
            // 第 154 条：不再升级旧版本的库，版本不对直接不用。
            guard validateExistingSchema(opened) else {
                readinessFailure = conversationLoadFailure(
                    fromExtendedCode: sqlite3_extended_errcode(opened),
                    fallback: .incompatibleSchema
                )
                sqlite3_close(opened)
                database = nil
                Self.logger.error("Conversations-v4 schema 校验失败，未使用该数据库")
                return
            }
        } else {
            guard createSchema(opened) else {
                readinessFailure = conversationLoadFailure(
                    fromExtendedCode: sqlite3_extended_errcode(opened),
                    fallback: .unavailable
                )
                sqlite3_close(opened)
                database = nil
                Self.logger.error("Conversations-v4 schema 创建失败")
                return
            }
        }
        // 第 90 条：开库不再做整库检查（integrity_check 要把整个库从头读到尾）。用户 10-26："不容易出现对话损坏 sql很强大
        // 可以忽略这一步 不行的话等到打开对话再说"——读到坏的那几条照常隔离、在原位置放提示卡。
        guard createSupplementalSchema(opened) else {
            readinessFailure = conversationLoadFailure(
                fromExtendedCode: sqlite3_extended_errcode(opened),
                fallback: .unavailable
            )
            Self.logger.error("Conversations-v4 损坏记录保护表创建失败")
            sqlite3_close(opened)
            database = nil
            return
        }
        ready = true
        readinessFailure = nil
        isInitializingFreshConversationDatabase = false
    }

    func retryOpenAndPrepareLocked() -> ConversationLoadFailure? {
        if ready {
            return nil
        }
        if let database {
            guard sqlite3_get_autocommit(database) != 0 else {
                readinessFailure = .locked
                return readinessFailure
            }
            let closeResult = sqlite3_close(database)
            guard closeResult == SQLITE_OK else {
                readinessFailure = conversationLoadFailure(
                    fromExtendedCode: closeResult,
                    fallback: .unavailable
                )
                return readinessFailure
            }
            self.database = nil
        }
        didRunMaintenance = false
        openAndPrepareDatabase()
        return ready ? nil : (readinessFailure ?? .unavailable)
    }

    func conversationLoadFailure(
        fromExtendedCode extendedCode: Int32,
        fallback: ConversationLoadFailure
    ) -> ConversationLoadFailure {
        switch extendedCode & 0xFF {
        case SQLITE_BUSY:
            return .busy
        case SQLITE_LOCKED:
            return .locked
        case SQLITE_FULL:
            return .storageFull
        case SQLITE_CORRUPT, SQLITE_NOTADB:
            return .corrupt
        case SQLITE_SCHEMA:
            return .incompatibleSchema
        case SQLITE_OK, SQLITE_DONE, SQLITE_ROW:
            return fallback
        default:
            return fallback
        }
    }

    private func resolvedDatabaseURL() -> URL? {
        let base = applicationSupportDirectoryOverride
            ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        return base?
            .appendingPathComponent(Self.databaseDirectoryName, isDirectory: true)
            .appendingPathComponent(Self.databaseFileName, isDirectory: false)
    }

    private func configure(_ database: OpaquePointer) -> Bool {
        let busyContext = Unmanaged.passUnretained(sqliteBusyWaitBudget).toOpaque()
        guard sqlite3_extended_result_codes(database, 1) == SQLITE_OK,
              sqlite3_busy_handler(
                  database,
                  conversationDatabaseBusyHandler,
                  busyContext
              ) == SQLITE_OK,
              execute("PRAGMA foreign_keys = ON;", database: database),
              execute("PRAGMA journal_mode = WAL;", database: database),
              execute("PRAGMA synchronous = FULL;", database: database) else {
            Self.logger.error("数据库 PRAGMA 配置失败")
            return false
        }
        return true
    }

    func integrityCheckLocked(_ database: OpaquePointer) -> Bool {
        #if DEBUG
        debugIntegrityCheckCount += 1
        #endif
        guard let statement = prepare("PRAGMA integrity_check;", database: database) else {
            return false
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { return false }
        return text(from: statement, column: 0)?.lowercased() == "ok"
    }

    private func validateExistingSchema(_ database: OpaquePointer) -> Bool {
        var version: Int32 = 0
        guard queryInt32("PRAGMA user_version;", database: database, value: &version),
              version == Int32(Self.schemaVersion) else {
            return false
        }
            let required = [
                "sessions",
                "messages",
                "tool_interactions",
                "attachments",
                "generations",
                "stream_chunks",
                "tool_calls",
                "lightweight_contexts",
                "memory_metadata",
                "memory_entries",
                "tool_batch_checkpoints",
                "memory_changes",
                "model_usage"
            ]
        for table in required {
            let sql = "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ? LIMIT 1;"
            guard let statement = prepare(sql, database: database) else { return false }
            defer { sqlite3_finalize(statement) }
            guard bindText(statement, index: 1, value: table), sqlite3_step(statement) == SQLITE_ROW else {
                return false
            }
        }
        return tableHasColumnsLocked(
            "sessions",
            required: ["revision", "snapshot_digest"],
            database: database
        )
    }

    private func tableHasColumnsLocked(
        _ table: String,
        required: Set<String>,
        database: OpaquePointer
    ) -> Bool {
        guard table.range(of: "^[A-Za-z0-9_]+$", options: .regularExpression) != nil,
              let statement = prepare("PRAGMA table_info(\(table));", database: database) else {
            return false
        }
        defer { sqlite3_finalize(statement) }
        var columns = Set<String>()
        var stepResult = sqlite3_step(statement)
        while stepResult == SQLITE_ROW {
            guard let name = text(from: statement, column: 1) else { return false }
            columns.insert(name)
            stepResult = sqlite3_step(statement)
        }
        return stepResult == SQLITE_DONE && required.isSubset(of: columns)
    }

    private func createSupplementalSchema(_ database: OpaquePointer) -> Bool {
        execute(
            """
            CREATE TABLE IF NOT EXISTS corrupt_conversation_rows (
                session_id TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
                source_table TEXT NOT NULL,
                row_key TEXT NOT NULL,
                sort_order INTEGER NOT NULL,
                raw_payload BLOB NOT NULL,
                reason TEXT NOT NULL,
                first_detected_at REAL NOT NULL,
                last_detected_at REAL NOT NULL,
                PRIMARY KEY(session_id, source_table, row_key)
            );
            CREATE INDEX IF NOT EXISTS corrupt_rows_session_index
                ON corrupt_conversation_rows(session_id, source_table, sort_order, row_key);
            CREATE TABLE IF NOT EXISTS tool_full_outputs (
                output_id TEXT PRIMARY KEY NOT NULL,
                session_id TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
                content TEXT NOT NULL,
                created_at REAL NOT NULL
            );
            CREATE INDEX IF NOT EXISTS tool_full_outputs_session_index
                ON tool_full_outputs(session_id);
            """,
            database: database
        )
    }

    private func createSchema(_ database: OpaquePointer) -> Bool {
        let sql = """
            BEGIN IMMEDIATE;
            CREATE TABLE IF NOT EXISTS sessions (
                id TEXT PRIMARY KEY NOT NULL,
                sort_order INTEGER NOT NULL DEFAULT 0,
                title TEXT NOT NULL DEFAULT '',
                metadata_payload BLOB NOT NULL,
                metadata_digest TEXT NOT NULL DEFAULT '',
                lightweight_context TEXT NOT NULL DEFAULT '',
                updated_at REAL NOT NULL,
                revision INTEGER NOT NULL DEFAULT 0,
                snapshot_digest TEXT NOT NULL DEFAULT ''
            );
            CREATE INDEX IF NOT EXISTS sessions_order_index
                ON sessions(sort_order, updated_at, id);
            CREATE TABLE IF NOT EXISTS messages (
                session_id TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
                message_id TEXT NOT NULL,
                sort_order INTEGER NOT NULL,
                payload BLOB NOT NULL,
                digest TEXT NOT NULL,
                updated_at REAL NOT NULL,
                PRIMARY KEY(session_id, message_id)
            );
            CREATE INDEX IF NOT EXISTS messages_order_index
                ON messages(session_id, sort_order, message_id);
            CREATE TABLE IF NOT EXISTS tool_interactions (
                session_id TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
                interaction_id TEXT NOT NULL,
                sort_order INTEGER NOT NULL,
                payload BLOB NOT NULL,
                digest TEXT NOT NULL,
                updated_at REAL NOT NULL,
                PRIMARY KEY(session_id, interaction_id)
            );
            CREATE INDEX IF NOT EXISTS tool_interactions_order_index
                ON tool_interactions(session_id, sort_order, interaction_id);
            CREATE TABLE IF NOT EXISTS corrupt_conversation_rows (
                session_id TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
                source_table TEXT NOT NULL,
                row_key TEXT NOT NULL,
                sort_order INTEGER NOT NULL,
                raw_payload BLOB NOT NULL,
                reason TEXT NOT NULL,
                first_detected_at REAL NOT NULL,
                last_detected_at REAL NOT NULL,
                PRIMARY KEY(session_id, source_table, row_key)
            );
            CREATE INDEX IF NOT EXISTS corrupt_rows_session_index
                ON corrupt_conversation_rows(session_id, source_table, sort_order, row_key);
            CREATE TABLE IF NOT EXISTS attachments (
                session_id TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
                asset_key TEXT NOT NULL,
                relative_path TEXT NOT NULL,
                kind TEXT NOT NULL,
                filename TEXT NOT NULL,
                mime_type TEXT NOT NULL,
                byte_count INTEGER NOT NULL,
                content_digest TEXT NOT NULL,
                raw_digest TEXT NOT NULL,
                updated_at REAL NOT NULL,
                PRIMARY KEY(session_id, asset_key)
            );
            CREATE INDEX IF NOT EXISTS attachments_session_index
                ON attachments(session_id, updated_at, asset_key);
            CREATE TABLE IF NOT EXISTS generations (
                id TEXT PRIMARY KEY NOT NULL,
                session_id TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
                assistant_message_id TEXT NOT NULL,
                status TEXT NOT NULL,
                next_sequence INTEGER NOT NULL DEFAULT 0,
                persisted_text_bytes INTEGER NOT NULL DEFAULT 0,
                persisted_reasoning_bytes INTEGER NOT NULL DEFAULT 0,
                branch_fingerprint TEXT,
                variant_id TEXT,
                skeleton_payload BLOB,
                created_at REAL NOT NULL,
                updated_at REAL NOT NULL
            );
            CREATE INDEX IF NOT EXISTS generations_session_index
                ON generations(session_id, updated_at);
            CREATE TABLE IF NOT EXISTS stream_chunks (
                generation_id TEXT NOT NULL REFERENCES generations(id) ON DELETE CASCADE,
                sequence INTEGER NOT NULL,
                kind TEXT NOT NULL,
                payload BLOB NOT NULL,
                digest TEXT NOT NULL,
                created_at REAL NOT NULL,
                PRIMARY KEY(generation_id, sequence, kind)
            );
            CREATE TABLE IF NOT EXISTS tool_calls (
                id TEXT PRIMARY KEY NOT NULL,
                generation_id TEXT NOT NULL REFERENCES generations(id) ON DELETE CASCADE,
                call_id TEXT NOT NULL,
                name TEXT NOT NULL,
                arguments TEXT NOT NULL DEFAULT '',
                status TEXT NOT NULL,
                result TEXT,
                created_at REAL NOT NULL,
                updated_at REAL NOT NULL,
                UNIQUE(generation_id, call_id)
            );
            CREATE TABLE IF NOT EXISTS lightweight_contexts (
                session_id TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
                branch_fingerprint TEXT NOT NULL DEFAULT '',
                context TEXT NOT NULL,
                updated_at REAL NOT NULL,
                PRIMARY KEY(session_id, branch_fingerprint)
            );
            CREATE TABLE IF NOT EXISTS memory_metadata (
                singleton INTEGER PRIMARY KEY NOT NULL CHECK(singleton = 1),
                version INTEGER NOT NULL,
                updated_at REAL NOT NULL
            );
            CREATE TABLE IF NOT EXISTS memory_entries (
                id TEXT PRIMARY KEY NOT NULL,
                sort_order INTEGER NOT NULL,
                content TEXT NOT NULL UNIQUE,
                created_at REAL,
                updated_at REAL
            );
            CREATE INDEX IF NOT EXISTS memory_entries_order_index
                ON memory_entries(sort_order, id);
            CREATE TABLE IF NOT EXISTS memory_changes (
                sequence INTEGER PRIMARY KEY AUTOINCREMENT,
                entry_id TEXT NOT NULL,
                before_content TEXT,
                before_created_at REAL,
                before_updated_at REAL,
                before_sort_order INTEGER,
                after_content TEXT,
                after_created_at REAL,
                after_updated_at REAL,
                source TEXT NOT NULL,
                assistant_id TEXT,
                variant_id TEXT,
                call_id TEXT,
                created_at REAL NOT NULL,
                undone_at REAL
            );
            CREATE INDEX IF NOT EXISTS memory_changes_assistant_index
                ON memory_changes(assistant_id, call_id);
            CREATE TABLE IF NOT EXISTS tool_batch_checkpoints (
                generation_id TEXT PRIMARY KEY NOT NULL REFERENCES generations(id) ON DELETE CASCADE,
                payload BLOB NOT NULL,
                digest TEXT NOT NULL,
                status TEXT NOT NULL DEFAULT 'available',
                created_at REAL NOT NULL,
                updated_at REAL NOT NULL
            );
            CREATE INDEX IF NOT EXISTS tool_batch_checkpoint_status_index
                ON tool_batch_checkpoints(status, updated_at);
            CREATE TABLE IF NOT EXISTS model_usage (
                sequence INTEGER PRIMARY KEY AUTOINCREMENT,
                created_at REAL NOT NULL,
                session_id TEXT,
                provider TEXT NOT NULL,
                model TEXT NOT NULL,
                kind TEXT NOT NULL,
                input_tokens INTEGER,
                output_tokens INTEGER,
                reasoning_tokens INTEGER,
                cached_input_tokens INTEGER
            );
            CREATE INDEX IF NOT EXISTS model_usage_time_index
                ON model_usage(created_at);
            PRAGMA user_version = 11;
            COMMIT;
            """
        return execute(sql, database: database)
    }

    // MARK: Internal session operations

    /// `payload` 为 nil：第 249 条③，这条和上次存的完全一样、库里那行的指纹和位置也没变，不用写（以前照样写，库里判断没变不更新）。
    struct PreparedMessage {
        let id: UUID
        let sortOrder: Int
        let payload: Data?
        let digest: String
    }

    /// 第 249 条③：一个对话里每条消息、工具记录上次存的样子和指纹。
    /// `stable`（第 249 条②）：编码那次解码回来和这条（清掉状态字）逐字段相同，读库读出来就是它。
    struct EncodedRows {
        var messages: [UUID: (message: ChatMessage, digest: String, stable: Bool)] = [:]
        var tools: [UUID: (record: ToolInteractionRecord, digest: String, stable: Bool)] = [:]
    }

    /// 第 249 条②：写进库的那份（整段读库读出来的样子，附件还没挂上）和写完时库里 sessions 那一行的版本。
    struct CommittedSession {
        let session: ChatSession
        let version: StoredSessionVersion
    }

    struct PreparedToolInteraction {
        let id: UUID
        let sortOrder: Int
        let payload: Data?
        let digest: String
    }

    struct PreparedAttachment {
        let key: String
        let relativePath: String
        let kind: String
        let filename: String
        let mimeType: String
        let byteCount: Int
        let contentDigest: String
        let rawDigest: String
        let data: Data?
        /// 内存里的附件内容：文件写好并核对过以后叫它放掉内存里那份（第 46 条）。
        var content: ChatAttachmentContent? = nil
    }

    struct PreparedSession {
        let session: ChatSession
        let metadataPayload: Data
        let metadataDigest: String
        let snapshotDigest: String
        let messages: [PreparedMessage]
        let toolInteractions: [PreparedToolInteraction]
        let attachments: [PreparedAttachment]
        let protectedAttachmentKeys: [String]
        /// 第 249 条②：每行都读得回原样、也没有坏行时，读库会读出来的样子（库里那几列写完再填）；否则 nil。
        let committedBase: ChatSession?
    }

    struct LoadedRows<Value> {
        var values: [Value] = []
        var corruptionRecords: [ConversationCorruptionRecord] = []
        var scanSucceeded = true
        var failure: ConversationLoadFailure?
    }

    enum SessionLookupResult {
        case found(ChatSession)
        case notFound
        case failure(ConversationLoadFailure)
    }

    struct StoredAttachment {
        let key: String
        let relativePath: String
        let kind: String
        let filename: String
        let mimeType: String
        let byteCount: Int
        let contentDigest: String
        let rawDigest: String
        /// 附件文件（普通文件、不是链接）；没有就是丢了。第 46 条起读库、存盘都不再把文件整份读进来，用到再读。
        let url: URL?
        var data: Data? { url.flatMap { try? Data(contentsOf: $0) } }
    }

    struct LoadedAttachments {
        var values: [String: StoredAttachment] = [:]
        var scanSucceeded = true
        var failure: ConversationLoadFailure?
    }

    private static let attachmentSentinelPrefix = "wenxia-blob://"

    func saveSessionLocked(
        _ session: ChatSession
    ) -> Bool {
        guard let database else {
            Self.logger.error("保存会话失败：数据库不可用 \(session.id.uuidString, privacy: .public)")
            return false
        }
        guard let prepared = prepareSessionAndAttachments(
            session,
            database: database
        ) else {
            Self.logger.error("保存会话失败：无法编码会话 \(session.id.uuidString, privacy: .public)")
            return false
        }
        let context = lightweightContext(session: prepared.session)
        let now = monotonicSessionTimestampLocked(
            sessionID: session.id,
            requested: max(
                Date().timeIntervalSince1970,
                prepared.session.updatedAt.timeIntervalSince1970
            ),
            database: database
        )
        let committed = transaction(database: database) {
            guard upsertPreparedSessionLocked(
                prepared,
                lightweight: context,
                database: database,
                now: now
            ) else { return false }
            guard upsertLightweightContextLocked(
                sessionID: session.id,
                branchFingerprint: "",
                context: context,
                now: now,
                database: database
            ) else { return false }
            if let branchFingerprint = prepared.session.modelContextBranchFingerprint(through: nil),
               !branchFingerprint.isEmpty {
                return upsertLightweightContextLocked(
                    sessionID: session.id,
                    branchFingerprint: branchFingerprint,
                    context: context,
                    now: now,
                    database: database
                )
            }
            return true
        }
        return committed
    }

    func updateSessionLocked(
        _ session: ChatSession,
        payload: Data,
        lightweight: String,
        database: OpaquePointer,
        now: Double
    ) -> Bool {
        _ = payload
        _ = lightweight
        guard let prepared = prepareSessionAndAttachments(
            session,
            database: database
        ) else { return false }
        return upsertPreparedSessionLocked(
            prepared,
            lightweight: lightweightContext(session: prepared.session),
            database: database,
            now: now
        )
    }

    func prepareSessionAndAttachments(
        _ session: ChatSession,
        database: OpaquePointer
    ) -> PreparedSession? {
        guard let prepared = prepareSessionForPersistence(
            session,
            database: database
        ) else {
            return nil
        }
        guard preparedSessionVersionIsWritableLocked(
            prepared,
            database: database
        ) else { return nil }
        let failedKeys = writePreparedAttachments(
            prepared.attachments,
            sessionID: session.id
        )
        guard !failedKeys.isEmpty else {
            return prepared
        }

        recordAttachmentLossesLocked(
            failedKeys,
            attachments: prepared.attachments,
            sessionID: session.id
        )
        let fallbackTimestamp = Date(
            timeIntervalSinceReferenceDate: max(
                Date().timeIntervalSinceReferenceDate,
                session.updatedAt.timeIntervalSinceReferenceDate + Self.sessionTimestampStep
            )
        )
        guard let fallback = prepareSessionForPersistence(
            session,
            database: database,
            unavailableAttachmentKeys: failedKeys,
            updatedAtOverride: fallbackTimestamp
        ) else {
            return nil
        }
        let additionalFailedKeys = writePreparedAttachments(
            fallback.attachments,
            sessionID: session.id
        )
        guard !additionalFailedKeys.isEmpty else {
            return fallback
        }

        let allFailedKeys = failedKeys.union(additionalFailedKeys)
        recordAttachmentLossesLocked(
            additionalFailedKeys,
            attachments: fallback.attachments,
            sessionID: session.id
        )
        let finalTimestamp = Date(
            timeIntervalSinceReferenceDate: max(
                Date().timeIntervalSinceReferenceDate,
                fallback.session.updatedAt.timeIntervalSinceReferenceDate + Self.sessionTimestampStep
            )
        )
        return prepareSessionForPersistence(
            session,
            database: database,
            unavailableAttachmentKeys: allFailedKeys,
            updatedAtOverride: finalTimestamp
        )
    }

    private func prepareSessionForPersistence(
        _ session: ChatSession,
        database: OpaquePointer,
        unavailableAttachmentKeys: Set<String> = [],
        updatedAtOverride: Date? = nil
    ) -> PreparedSession? {
        var sourceSession = session
        if let updatedAtOverride {
            if sourceSession.persistenceRevision < Int64.max {
                sourceSession.persistenceRevision += 1
            }
            sourceSession.updatedAt = max(
                updatedAtOverride,
                Date(
                    timeIntervalSinceReferenceDate: session.updatedAt.timeIntervalSinceReferenceDate
                        + Self.sessionTimestampStep
                )
            )
        }
        var metadata = sourceSession
        metadata.messages = []
        metadata.toolInteractions = []

        guard let metadataPayload = tryEncodeSession(metadata),
              let decodedMetadata = tryDecodeSessionMetadata(metadataPayload),
              decodedMetadata.id == sourceSession.id else {
            return nil
        }

        let loadedAttachments = loadStoredAttachmentsResultLocked(
            sessionID: sourceSession.id,
            database: database
        )
        guard loadedAttachments.scanSucceeded else { return nil }
        let storedAttachments = loadedAttachments.values
        // 第 249 条③（11-24 用户定）：每次存都把每条消息、工具记录重新编码、解码核对、算指纹，长对话里 99.6% 是白算。
        // 现在和上次存的那份完全一样（逐字段 `==`），而且库里那行的指纹、位置还是上次那样（防别处改过那一行），
        // 就沿用上次的指纹、不编码也不写；读不到库里的指纹就全部照旧编码。
        let previousRows = encodedRows[sourceSession.id] ?? EncodedRows()
        let storedMessageRows = storedRowDigestsLocked(
            table: "messages", keyColumn: "message_id", sessionID: sourceSession.id, database: database)
        let storedToolRows = storedRowDigestsLocked(
            table: "tool_interactions", keyColumn: "interaction_id", sessionID: sourceSession.id, database: database)
        var currentRows = EncodedRows()
        var attachments: [PreparedAttachment] = []
        var messages: [PreparedMessage] = []
        var persistedMessages: [ChatMessage] = []
        let messageSortOrders = healthySortOrders(
            count: sourceSession.messages.count,
            preserving: sourceSession.corruptionRecords.filter {
                $0.table == .messages
            }
        )
        #if DEBUG
        let shadow = PersistenceShadow.isEnabled
        #endif
        // 第 249 条②：每行读回来都和存的这份一样（编码那次核对过），才拼"读库会读出来的样子"留着给存完读回用。
        var allRowsStable = sourceSession.corruptionRecords.isEmpty
        for (index, originalMessage) in sourceSession.messages.enumerated() {
            var message = originalMessage
            guard externalizeAttachments(
                    in: &message,
                    sessionID: sourceSession.id,
                    storedAttachments: storedAttachments,
                    unavailableAttachmentKeys: unavailableAttachmentKeys,
                    attachments: &attachments
                  ) else {
                return nil
            }
            if let previous = previousRows.messages[originalMessage.id],
               let stored = storedMessageRows?[originalMessage.id.uuidString],
               stored.digest == previous.digest, stored.sortOrder == Int64(messageSortOrders[index]),
               previous.message == message {
                #if DEBUG
                // 开发版测试里（影子实验打开时）照旧编码一遍对拍：指纹不一样就记一次不一致。
                if shadow {
                    let started = DispatchTime.now().uptimeNanoseconds
                    let check = tryEncodeMessage(message).map(Self.sha256)
                    PersistenceShadow.record("messageEncode", fastHit: true, mismatch: check != previous.digest,
                                             oldNanos: DispatchTime.now().uptimeNanoseconds - started,
                                             detail: "消息 \(originalMessage.role.rawValue) 和上次相同却编码出不同指纹")
                }
                #endif
                currentRows.messages[originalMessage.id] = previous
                allRowsStable = allRowsStable && previous.stable
                messages.append(PreparedMessage(
                    id: originalMessage.id, sortOrder: messageSortOrders[index], payload: nil, digest: previous.digest))
                persistedMessages.append(message)
                continue
            }
            #if DEBUG
            let oldStarted = DispatchTime.now().uptimeNanoseconds
            #endif
            guard let payload = tryEncodeMessage(message),
                  let decoded = tryDecodeMessage(payload),
                  decoded.id == originalMessage.id else {
                return nil
            }
            let digest = Self.sha256(payload)
            #if DEBUG
            if shadow {
                PersistenceShadow.record("messageEncode", fastHit: false, mismatch: false,
                                         oldNanos: DispatchTime.now().uptimeNanoseconds - oldStarted)
            }
            #endif
            // 第 249 条②：解码回来的和这条（状态字库里不存，清掉）逐字段相同，读库读出来的就是它。
            let stable = decoded == Self.statusTextCleared(message)
            allRowsStable = allRowsStable && stable
            currentRows.messages[originalMessage.id] = (message, digest, stable)
            messages.append(
                PreparedMessage(
                    id: originalMessage.id,
                    sortOrder: messageSortOrders[index],
                    payload: payload,
                    digest: digest
                )
            )
            persistedMessages.append(message)
        }

        var toolInteractions: [PreparedToolInteraction] = []
        let toolSortOrders = healthySortOrders(
            count: sourceSession.toolInteractions.count,
            preserving: sourceSession.corruptionRecords.filter {
                $0.table == .toolInteractions
            }
        )
        var persistedToolInteractions: [ToolInteractionRecord] = []
        for (index, original) in sourceSession.toolInteractions.enumerated() {
            var record = original
            // 第 125 条：结果后面那张图和上传的图一样存进附件文件，记录里只留它是哪个附件。
            if let image = record.resultImage?.image {
                record.resultImage?.image = externalizedAttachment(
                    image,
                    key: "attachment:\(image.id.uuidString)",
                    sessionID: sourceSession.id,
                    storedAttachments: storedAttachments,
                    unavailableAttachmentKeys: unavailableAttachmentKeys,
                    attachments: &attachments
                )
            }
            if let previous = previousRows.tools[record.id],
               let stored = storedToolRows?[record.id.uuidString],
               stored.digest == previous.digest, stored.sortOrder == Int64(toolSortOrders[index]),
               previous.record == record {
                #if DEBUG
                if shadow {
                    let started = DispatchTime.now().uptimeNanoseconds
                    let check = tryEncodeToolInteraction(record).map(Self.sha256)
                    PersistenceShadow.record("toolEncode", fastHit: true, mismatch: check != previous.digest,
                                             oldNanos: DispatchTime.now().uptimeNanoseconds - started,
                                             detail: "工具记录和上次相同却编码出不同指纹")
                }
                #endif
                currentRows.tools[record.id] = previous
                allRowsStable = allRowsStable && previous.stable
                persistedToolInteractions.append(record)
                toolInteractions.append(PreparedToolInteraction(
                    id: record.id, sortOrder: toolSortOrders[index], payload: nil, digest: previous.digest))
                continue
            }
            #if DEBUG
            let toolOldStarted = DispatchTime.now().uptimeNanoseconds
            #endif
            guard let payload = tryEncodeToolInteraction(record),
                  let decoded = tryDecodeToolInteraction(payload),
                  decoded.id == record.id else {
                return nil
            }
            let toolDigest = Self.sha256(payload)
            #if DEBUG
            if shadow {
                PersistenceShadow.record("toolEncode", fastHit: false, mismatch: false,
                                         oldNanos: DispatchTime.now().uptimeNanoseconds - toolOldStarted)
            }
            #endif
            let stable = decoded == record
            allRowsStable = allRowsStable && stable
            currentRows.tools[record.id] = (record, toolDigest, stable)
            persistedToolInteractions.append(record)
            toolInteractions.append(
                PreparedToolInteraction(
                    id: record.id,
                    sortOrder: toolSortOrders[index],
                    payload: payload,
                    digest: toolDigest
                )
            )
        }

        var persistedSession = sourceSession
        persistedSession.messages = persistedMessages
        persistedSession.toolInteractions = persistedToolInteractions
        var digestMetadata = metadata
        digestMetadata.updatedAt = Date(timeIntervalSinceReferenceDate: 0)
        digestMetadata.persistenceRevision = 0
        guard let digestMetadataPayload = tryEncodeSession(digestMetadata) else {
            return nil
        }
        let snapshotDigest = preparedSnapshotDigest(
            canonicalMetadataPayload: digestMetadataPayload,
            session: persistedSession,
            messages: messages,
            toolInteractions: toolInteractions,
            attachments: attachments
        )
        // 第 249 条②：拼出整段读库会读出来的那份（附件还没挂上）。对话本身那块用刚解出来的，消息清掉状态字；
        // 标题、时间、版本号写完再按库里那几列填。下面这些怪情况读库读出来会不一样，不拼，存完读回照旧整段读：
        // 有坏行、有行读不回原样、编号重复（库里同一编号只留一行）、标题里有空字符（库里那一列会截在空字符前）。
        var committedBase: ChatSession?
        if allRowsStable,
           currentRows.messages.count == sourceSession.messages.count,
           currentRows.tools.count == sourceSession.toolInteractions.count,
           !persistedSession.title.utf8.contains(0) {
            var base = decodedMetadata
            base.title = persistedSession.title
            base.messages = persistedMessages.map(Self.statusTextCleared)
            base.toolInteractions = persistedToolInteractions
            base.corruptionRecords = []
            committedBase = base
        }
        // 第 249 条③：记下这次的（删掉的消息、工具记录跟着去掉）。这次要是没写成，库里那行的指纹对不上，下次自然照旧编码。
        encodedRows[sourceSession.id] = currentRows
        encodedRowsOrder.removeAll { $0 == sourceSession.id }
        encodedRowsOrder.append(sourceSession.id)
        while encodedRowsOrder.count > Self.encodedRowsLimit {
            encodedRows[encodedRowsOrder.removeFirst()] = nil
        }
        return PreparedSession(
            session: persistedSession,
            metadataPayload: metadataPayload,
            metadataDigest: Self.sha256(metadataPayload),
            snapshotDigest: snapshotDigest,
            messages: messages,
            toolInteractions: toolInteractions,
            attachments: attachments,
            protectedAttachmentKeys: sourceSession.corruptionRecords.contains(where: {
                $0.table == .messages
            }) ? Array(storedAttachments.keys) : [],
            committedBase: committedBase
        )
    }

    /// 状态字（"正在思考…"这类临时提示）库里不存，读出来总是空（`ChatMessage` 解码时清空），版本里嵌着的消息也一样。
    /// 没有状态字就原样返回（不复制）。
    static func statusTextCleared(_ message: ChatMessage) -> ChatMessage {
        guard hasStatusText(message) else { return message }
        var cleared = message
        clearStatusText(&cleared)
        return cleared
    }

    private static func hasStatusText(_ message: ChatMessage) -> Bool {
        !message.statusText.isEmpty
            || message.assistantVariants.contains { $0.continuationMessages.contains(where: hasStatusText) }
            || message.userVariants.contains { $0.continuationMessages.contains(where: hasStatusText) }
    }

    private static func clearStatusText(_ message: inout ChatMessage) {
        message.statusText = ""
        for v in message.assistantVariants.indices {
            for c in message.assistantVariants[v].continuationMessages.indices {
                clearStatusText(&message.assistantVariants[v].continuationMessages[c])
            }
        }
        for v in message.userVariants.indices {
            for c in message.userVariants[v].continuationMessages.indices {
                clearStatusText(&message.userVariants[v].continuationMessages[c])
            }
        }
    }

    /// 第 249 条③：这个对话在库里每行的指纹和位置（只读这两列，不读内容）。读失败返回 nil，调用处就全部照旧编码。
    private func storedRowDigestsLocked(
        table: String,
        keyColumn: String,
        sessionID: UUID,
        database: OpaquePointer
    ) -> [String: (digest: String, sortOrder: Int64)]? {
        let sql = "SELECT \(keyColumn), digest, sort_order FROM \(table) WHERE session_id = ?;"
        guard let statement = prepare(sql, database: database) else { return nil }
        defer { sqlite3_finalize(statement) }
        guard bindText(statement, index: 1, value: sessionID.uuidString) else { return nil }
        var rows: [String: (digest: String, sortOrder: Int64)] = [:]
        var step = sqlite3_step(statement)
        while step == SQLITE_ROW {
            if let key = text(from: statement, column: 0), let digest = text(from: statement, column: 1) {
                rows[key] = (digest, sqlite3_column_int64(statement, 2))
            }
            step = sqlite3_step(statement)
        }
        return step == SQLITE_DONE ? rows : nil
    }

    private func preparedSnapshotDigest(
        canonicalMetadataPayload: Data,
        session: ChatSession,
        messages: [PreparedMessage],
        toolInteractions: [PreparedToolInteraction],
        attachments: [PreparedAttachment]
    ) -> String {
        var components = ["snapshot-v2", Self.sha256(canonicalMetadataPayload)]
        components.append(contentsOf: messages.map {
            "message\u{1f}\($0.id.uuidString)\u{1f}\($0.sortOrder)\u{1f}\($0.digest)"
        })
        components.append(contentsOf: session.corruptionRecords
            .filter { $0.table == .messages }
            .map { "message-corrupt\u{1f}\($0.rowKey)\u{1f}\($0.sortOrder)" })
        components.append(contentsOf: toolInteractions.map {
            "tool\u{1f}\($0.id.uuidString)\u{1f}\($0.sortOrder)\u{1f}\($0.digest)"
        })
        components.append(contentsOf: session.corruptionRecords
            .filter { $0.table == .toolInteractions }
            .map { "tool-corrupt\u{1f}\($0.rowKey)\u{1f}\($0.sortOrder)" })
        components.append(contentsOf: attachments
            .sorted { $0.key < $1.key }
            .map {
                "attachment\u{1f}\($0.key)\u{1f}\($0.kind)\u{1f}\($0.filename)"
                    + "\u{1f}\($0.mimeType)\u{1f}\($0.byteCount)"
                    + "\u{1f}\($0.contentDigest)\u{1f}\($0.rawDigest)"
                    + "\u{1f}\($0.relativePath)"
            })
        return Self.sha256(Data(components.joined(separator: "\u{1e}").utf8))
    }

    func upsertPreparedSessionLocked(
        _ prepared: PreparedSession,
        lightweight: String,
        database: OpaquePointer,
        now: Double
    ) -> Bool {
        // Decide idempotency from the row being written, before any child-row
        // work. sqlite3_changes() is not a reliable signal here because an
        // UPSERT may be a no-op while a prior statement in the transaction
        // has changed rows.
        if let stored = storedSessionVersionLocked(
            prepared.session.id,
            database: database
        ) {
            if prepared.session.persistenceRevision < stored.revision {
                return false
            }
            if prepared.session.persistenceRevision == stored.revision {
                return stored.snapshotDigest == prepared.snapshotDigest
            }
        }
        let sessionSQL = """
            INSERT INTO sessions(
                id, sort_order, title, metadata_payload, metadata_digest,
                lightweight_context, updated_at, revision, snapshot_digest
            ) VALUES (?, COALESCE((SELECT sort_order FROM sessions WHERE id = ?), 0), ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                title = excluded.title,
                metadata_payload = excluded.metadata_payload,
                metadata_digest = excluded.metadata_digest,
                lightweight_context = excluded.lightweight_context,
                updated_at = excluded.updated_at,
                revision = excluded.revision,
                snapshot_digest = excluded.snapshot_digest
            WHERE excluded.revision > sessions.revision;
            """
        guard let sessionStatement = prepare(sessionSQL, database: database) else { return false }
        defer { sqlite3_finalize(sessionStatement) }
        guard bindText(sessionStatement, index: 1, value: prepared.session.id.uuidString),
              bindText(sessionStatement, index: 2, value: prepared.session.id.uuidString),
              bindText(sessionStatement, index: 3, value: prepared.session.title),
              bindBlob(sessionStatement, index: 4, value: prepared.metadataPayload),
              bindText(sessionStatement, index: 5, value: prepared.metadataDigest),
              bindText(sessionStatement, index: 6, value: lightweight),
              bindDouble(sessionStatement, index: 7, value: now),
              bindInt64(sessionStatement, index: 8, value: prepared.session.persistenceRevision),
              bindText(sessionStatement, index: 9, value: prepared.snapshotDigest),
              sqlite3_step(sessionStatement) == SQLITE_DONE else {
            return false
        }
        guard let stored = storedSessionVersionLocked(
            prepared.session.id,
            database: database
        ), stored.revision == prepared.session.persistenceRevision,
           stored.snapshotDigest == prepared.snapshotDigest else {
            return false
        }

        let messageSQL = """
            INSERT INTO messages(session_id, message_id, sort_order, payload, digest, updated_at)
            VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(session_id, message_id) DO UPDATE SET
                sort_order = excluded.sort_order,
                payload = excluded.payload,
                digest = excluded.digest,
                updated_at = excluded.updated_at
            WHERE messages.digest != excluded.digest OR messages.sort_order != excluded.sort_order;
            """
        guard let messageStatement = prepare(messageSQL, database: database) else { return false }
        defer { sqlite3_finalize(messageStatement) }
        // 第 249 条③：payload 为 nil 的是准备时查过"和库里那行一样"的，不写（以前写了，库里 WHERE 判断没变也不更新）。
        for message in prepared.messages {
            guard let payload = message.payload else { continue }
            sqlite3_reset(messageStatement)
            sqlite3_clear_bindings(messageStatement)
            guard bindText(messageStatement, index: 1, value: prepared.session.id.uuidString),
                  bindText(messageStatement, index: 2, value: message.id.uuidString),
                  bindInt64(messageStatement, index: 3, value: Int64(message.sortOrder)),
                  bindBlob(messageStatement, index: 4, value: payload),
                  bindText(messageStatement, index: 5, value: message.digest),
                  bindDouble(messageStatement, index: 6, value: now),
                  sqlite3_step(messageStatement) == SQLITE_DONE else {
                return false
            }
        }
        guard deleteRowsNotInLocked(
            table: "messages",
            keyColumn: "message_id",
            sessionID: prepared.session.id,
            retainedIDs: prepared.messages.map(\.id.uuidString),
            protectedIDs: protectedCorruptRowKeys(
                for: .messages,
                in: prepared.session
            ),
            database: database
        ) else { return false }

        let toolSQL = """
            INSERT INTO tool_interactions(session_id, interaction_id, sort_order, payload, digest, updated_at)
            VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(session_id, interaction_id) DO UPDATE SET
                sort_order = excluded.sort_order,
                payload = excluded.payload,
                digest = excluded.digest,
                updated_at = excluded.updated_at
            WHERE tool_interactions.digest != excluded.digest
               OR tool_interactions.sort_order != excluded.sort_order;
            """
        guard let toolStatement = prepare(toolSQL, database: database) else { return false }
        defer { sqlite3_finalize(toolStatement) }
        for record in prepared.toolInteractions {
            guard let payload = record.payload else { continue }
            sqlite3_reset(toolStatement)
            sqlite3_clear_bindings(toolStatement)
            guard bindText(toolStatement, index: 1, value: prepared.session.id.uuidString),
                  bindText(toolStatement, index: 2, value: record.id.uuidString),
                  bindInt64(toolStatement, index: 3, value: Int64(record.sortOrder)),
                  bindBlob(toolStatement, index: 4, value: payload),
                  bindText(toolStatement, index: 5, value: record.digest),
                  bindDouble(toolStatement, index: 6, value: now),
                  sqlite3_step(toolStatement) == SQLITE_DONE else {
                return false
            }
        }
        guard deleteRowsNotInLocked(
            table: "tool_interactions",
            keyColumn: "interaction_id",
            sessionID: prepared.session.id,
            retainedIDs: prepared.toolInteractions.map(\.id.uuidString),
            protectedIDs: protectedCorruptRowKeys(
                for: .toolInteractions,
                in: prepared.session
            ),
            database: database
        ) else { return false }

        guard deleteArchivedCorruptionRowsNotInLocked(
            session: prepared.session,
            database: database
        ) else { return false }

        let attachmentSQL = """
            INSERT INTO attachments(
                session_id, asset_key, relative_path, kind, filename, mime_type,
                byte_count, content_digest, raw_digest, updated_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(session_id, asset_key) DO UPDATE SET
                relative_path = excluded.relative_path,
                kind = excluded.kind,
                filename = excluded.filename,
                mime_type = excluded.mime_type,
                byte_count = excluded.byte_count,
                content_digest = excluded.content_digest,
                raw_digest = excluded.raw_digest,
                updated_at = excluded.updated_at;
            """
        guard let attachmentStatement = prepare(attachmentSQL, database: database) else { return false }
        defer { sqlite3_finalize(attachmentStatement) }
        for attachment in prepared.attachments {
            sqlite3_reset(attachmentStatement)
            sqlite3_clear_bindings(attachmentStatement)
            guard bindText(attachmentStatement, index: 1, value: prepared.session.id.uuidString),
                  bindText(attachmentStatement, index: 2, value: attachment.key),
                  bindText(attachmentStatement, index: 3, value: attachment.relativePath),
                  bindText(attachmentStatement, index: 4, value: attachment.kind),
                  bindText(attachmentStatement, index: 5, value: attachment.filename),
                  bindText(attachmentStatement, index: 6, value: attachment.mimeType),
                  bindInt64(attachmentStatement, index: 7, value: Int64(attachment.byteCount)),
                  bindText(attachmentStatement, index: 8, value: attachment.contentDigest),
                  bindText(attachmentStatement, index: 9, value: attachment.rawDigest),
                  bindDouble(attachmentStatement, index: 10, value: now),
                  sqlite3_step(attachmentStatement) == SQLITE_DONE else {
                return false
            }
        }
        let written = deleteRowsNotInLocked(
            table: "attachments",
            keyColumn: "asset_key",
            sessionID: prepared.session.id,
            retainedIDs: prepared.attachments.map(\.key),
            protectedIDs: prepared.protectedAttachmentKeys,
            database: database
        )
        if written {
            rememberCommittedSessionLocked(prepared, version: stored)
        }
        return written
    }

    /// 第 249 条②：记下刚写进库的那份，标题、时间、版本号照读库的样子取库里那几列（`version` 是写完对话那一行后读的）。
    /// 拼不出（见 `committedBase`）就去掉这个对话旧的那份，存完读回照旧整段读。
    private func rememberCommittedSessionLocked(_ prepared: PreparedSession, version: StoredSessionVersion) {
        let id = prepared.session.id
        committedSessionsOrder.removeAll { $0 == id }
        guard var session = prepared.committedBase else {
            committedSessions[id] = nil
            return
        }
        if version.updatedAt.isFinite, version.updatedAt > 0 {
            session.updatedAt = Date(timeIntervalSince1970: version.updatedAt)
        }
        session.persistenceRevision = max(0, version.revision)
        committedSessions[id] = CommittedSession(session: session, version: version)
        committedSessionsOrder.append(id)
        while committedSessionsOrder.count > Self.encodedRowsLimit {
            committedSessions[committedSessionsOrder.removeFirst()] = nil
        }
    }

    /// 第 249 条②：存完读回。库里这个对话的版本（版本号、内容指纹、时间）和刚写进去时一样，就用记下的那份，
    /// 照读库的样子挂上附件（查附件小表、文件丢了标丢失）；不一样、没记、挂附件失败，照旧整段读库。
    /// 返回值第二项：用的是不是记下的那份（开发版影子实验记录用）。
    func committedSessionLocked(id: UUID, database: OpaquePointer) -> (session: ChatSession?, cached: Bool) {
        if let committed = committedSessions[id],
           storedSessionVersionLocked(id, database: database) == committed.version {
            var session = committed.session
            if hydrateAttachments(in: &session, sessionID: id, database: database) {
                return (session, true)
            }
        }
        return (loadSessionLocked(id: id, database: database), false)
    }

    private func deleteRowsNotInLocked(
        table: String,
        keyColumn: String,
        sessionID: UUID,
        retainedIDs: [String],
        protectedIDs: [String] = [],
        database: OpaquePointer
    ) -> Bool {
        let preservedIDs = Array(Set(retainedIDs + protectedIDs)).sorted()
        let placeholders = preservedIDs.map { _ in "?" }.joined(separator: ", ")
        let sql: String
        if preservedIDs.isEmpty {
            sql = "DELETE FROM \(table) WHERE session_id = ?;"
        } else {
            sql = "DELETE FROM \(table) WHERE session_id = ? AND \(keyColumn) NOT IN (\(placeholders));"
        }
        guard let statement = prepare(sql, database: database) else { return false }
        defer { sqlite3_finalize(statement) }
        guard bindText(statement, index: 1, value: sessionID.uuidString) else { return false }
        for (index, id) in preservedIDs.enumerated() {
            guard bindText(statement, index: Int32(index + 2), value: id) else { return false }
        }
        return sqlite3_step(statement) == SQLITE_DONE
    }

    private func protectedCorruptRowKeys(
        for table: ConversationCorruptionTable,
        in session: ChatSession
    ) -> [String] {
        session.corruptionRecords.compactMap { record in
            record.table == table ? record.rowKey : nil
        }
    }

    private func healthySortOrders(
        count: Int,
        preserving corruptionRecords: [ConversationCorruptionRecord]
    ) -> [Int] {
        guard count > 0 else { return [] }
        let protectedOrders = Set(corruptionRecords.map(\.sortOrder))
        var result: [Int] = []
        result.reserveCapacity(count)
        var candidate = 0
        while result.count < count {
            if !protectedOrders.contains(candidate) {
                result.append(candidate)
            }
            candidate += 1
        }
        return result
    }

    private func deleteArchivedCorruptionRowsNotInLocked(
        session: ChatSession,
        database: OpaquePointer
    ) -> Bool {
        let protectedKeys = Set(session.corruptionRecords.map {
            "\($0.table.rawValue)\u{1f}\($0.rowKey)"
        })
        let selectSQL = """
            SELECT source_table, row_key
            FROM corrupt_conversation_rows
            WHERE session_id = ?;
            """
        guard let select = prepare(selectSQL, database: database) else { return false }
        defer { sqlite3_finalize(select) }
        guard bindText(select, index: 1, value: session.id.uuidString) else {
            return false
        }

        var staleKeys: [(table: String, rowKey: String)] = []
        var stepResult = sqlite3_step(select)
        while stepResult == SQLITE_ROW {
            guard let table = text(from: select, column: 0),
                  let rowKey = text(from: select, column: 1) else {
                return false
            }
            if !protectedKeys.contains("\(table)\u{1f}\(rowKey)") {
                staleKeys.append((table, rowKey))
            }
            stepResult = sqlite3_step(select)
        }
        guard stepResult == SQLITE_DONE, !staleKeys.isEmpty else {
            return stepResult == SQLITE_DONE
        }

        let deleteSQL = """
            DELETE FROM corrupt_conversation_rows
            WHERE session_id = ? AND source_table = ? AND row_key = ?;
            """
        guard let delete = prepare(deleteSQL, database: database) else { return false }
        defer { sqlite3_finalize(delete) }
        for staleKey in staleKeys {
            sqlite3_reset(delete)
            sqlite3_clear_bindings(delete)
            guard bindText(delete, index: 1, value: session.id.uuidString),
                  bindText(delete, index: 2, value: staleKey.table),
                  bindText(delete, index: 3, value: staleKey.rowKey),
                  sqlite3_step(delete) == SQLITE_DONE else {
                return false
            }
        }
        return true
    }


    func upsertLightweightContextLocked(
        sessionID: UUID,
        branchFingerprint: String,
        context: String,
        now: Double,
        database: OpaquePointer
    ) -> Bool {
        // 第 249 条：轻量上下文不再生成（`lightweightContext(session:)` 返回空串），空串不写，省掉每次存的这两三行。
        guard !context.isEmpty else { return true }
        let sql = """
            INSERT INTO lightweight_contexts(session_id, branch_fingerprint, context, updated_at)
            VALUES (?, ?, ?, ?)
            ON CONFLICT(session_id, branch_fingerprint) DO UPDATE SET
                context = excluded.context,
                updated_at = excluded.updated_at;
            """
        guard let statement = prepare(sql, database: database) else { return false }
        defer { sqlite3_finalize(statement) }
        return bindText(statement, index: 1, value: sessionID.uuidString)
            && bindText(statement, index: 2, value: branchFingerprint)
            && bindText(statement, index: 3, value: context)
            && bindDouble(statement, index: 4, value: now)
            && sqlite3_step(statement) == SQLITE_DONE
    }

    func loadSessionResultLocked(
        id: UUID,
        database: OpaquePointer,
        recordAttachmentWarnings: Bool = true,
        preserveCorruptRows: Bool = true
    ) -> SessionLookupResult {
        let sql = "SELECT title, metadata_payload, updated_at, revision FROM sessions WHERE id = ?;"
        guard let statement = prepare(sql, database: database) else {
            return .failure(
                conversationLoadFailure(
                    fromExtendedCode: sqlite3_extended_errcode(database),
                    fallback: .scanFailed
                )
            )
        }
        defer { sqlite3_finalize(statement) }
        guard bindText(statement, index: 1, value: id.uuidString) else {
            return .failure(
                conversationLoadFailure(
                    fromExtendedCode: sqlite3_extended_errcode(database),
                    fallback: .scanFailed
                )
            )
        }
        let firstStep = sqlite3_step(statement)
        guard firstStep != SQLITE_DONE else { return .notFound }
        guard firstStep == SQLITE_ROW,
              let payload = blob(from: statement, column: 1),
              var session = tryDecodeSessionMetadata(payload),
              session.id == id else {
            return .failure(
                conversationLoadFailure(
                    fromExtendedCode: firstStep,
                    fallback: .corrupt
                )
            )
        }
        session.title = text(from: statement, column: 0) ?? session.title
        let storedUpdatedAt = sqlite3_column_double(statement, 2)
        if storedUpdatedAt.isFinite, storedUpdatedAt > 0 {
            // Keep the in-memory model aligned with the revision used for
            // ordering and durability checks in the sessions table.
            session.updatedAt = Date(timeIntervalSince1970: storedUpdatedAt)
        }
        session.persistenceRevision = max(0, sqlite3_column_int64(statement, 3))
        let finalStep = sqlite3_step(statement)
        guard finalStep == SQLITE_DONE else {
            return .failure(
                conversationLoadFailure(
                    fromExtendedCode: finalStep,
                    fallback: .scanFailed
                )
            )
        }
        let loadedMessages = loadMessagesLocked(
            sessionID: id,
            database: database,
            recordAttachmentWarnings: recordAttachmentWarnings,
            preserveCorruptRows: preserveCorruptRows
        )
        let loadedToolInteractions = loadToolInteractionsLocked(
            sessionID: id,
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
        return .found(session)
    }

    func loadSessionLocked(id: UUID, database: OpaquePointer) -> ChatSession? {
        guard case let .found(session) = loadSessionResultLocked(
            id: id,
            database: database
        ) else {
            return nil
        }
        return session
    }

    func loadMessagesLocked(
        sessionID: UUID,
        database: OpaquePointer,
        recordAttachmentWarnings: Bool = true,
        preserveCorruptRows: Bool = true
    ) -> LoadedRows<ChatMessage> {
        let sql = """
            SELECT message_id, sort_order, payload
            FROM messages WHERE session_id = ?
            ORDER BY sort_order ASC, message_id ASC;
            """
        guard let statement = prepare(sql, database: database) else {
            return LoadedRows(
                scanSucceeded: false,
                failure: conversationLoadFailure(
                    fromExtendedCode: sqlite3_extended_errcode(database),
                    fallback: .scanFailed
                )
            )
        }
        defer { sqlite3_finalize(statement) }
        guard bindText(statement, index: 1, value: sessionID.uuidString) else {
            return LoadedRows(
                scanSucceeded: false,
                failure: conversationLoadFailure(
                    fromExtendedCode: sqlite3_extended_errcode(database),
                    fallback: .scanFailed
                )
            )
        }
        let loadedAttachments = loadStoredAttachmentsResultLocked(
            sessionID: sessionID,
            database: database,
            recordWarnings: recordAttachmentWarnings
        )
        guard loadedAttachments.scanSucceeded else {
            return LoadedRows(
                scanSucceeded: false,
                failure: loadedAttachments.failure ?? .scanFailed
            )
        }
        let stored = loadedAttachments.values
        var result = LoadedRows<ChatMessage>()
        var stepResult = sqlite3_step(statement)
        while stepResult == SQLITE_ROW {
            let storedID = text(from: statement, column: 0) ?? "unknown-message"
            let sortOrder = Int(sqlite3_column_int64(statement, 1))
            guard let payload = blob(from: statement, column: 2) else {
                result.corruptionRecords.append(
                    corruptionRecord(
                        table: .messages,
                        rowKey: storedID,
                        sortOrder: sortOrder,
                        displayIndex: result.values.count,
                        reason: "本地消息记录不完整"
                    )
                )
                stepResult = sqlite3_step(statement)
                continue
            }
            guard let messageID = UUID(uuidString: storedID) else {
                let reason = "本地消息编号无法识别"
                if preserveCorruptRows {
                    preserveCorruptRowLocked(
                        sessionID: sessionID,
                        table: .messages,
                        rowKey: storedID,
                        sortOrder: sortOrder,
                        payload: payload,
                        reason: reason,
                        database: database
                    )
                }
                result.corruptionRecords.append(
                    corruptionRecord(
                        table: .messages,
                        rowKey: storedID,
                        sortOrder: sortOrder,
                        displayIndex: result.values.count,
                        reason: reason
                    )
                )
                stepResult = sqlite3_step(statement)
                continue
            }
            let message: ChatMessage
            do {
                message = try decoder.decode(ChatMessage.self, from: payload)
            } catch {
                if preserveCorruptRows {
                    preserveCorruptRowLocked(
                        sessionID: sessionID,
                        table: .messages,
                        rowKey: storedID,
                        sortOrder: sortOrder,
                        payload: payload,
                        reason: corruptionReason(for: error),
                        database: database
                    )
                }
                result.corruptionRecords.append(
                    corruptionRecord(
                        table: .messages,
                        rowKey: storedID,
                        sortOrder: sortOrder,
                        displayIndex: result.values.count,
                        reason: corruptionReason(for: error)
                    )
                )
                stepResult = sqlite3_step(statement)
                continue
            }
            guard message.id == messageID else {
                let reason = "本地消息编号不一致"
                if preserveCorruptRows {
                    preserveCorruptRowLocked(
                        sessionID: sessionID,
                        table: .messages,
                        rowKey: storedID,
                        sortOrder: sortOrder,
                        payload: payload,
                        reason: reason,
                        database: database
                    )
                }
                result.corruptionRecords.append(
                    corruptionRecord(
                        table: .messages,
                        rowKey: storedID,
                        sortOrder: sortOrder,
                        displayIndex: result.values.count,
                        reason: reason
                    )
                )
                stepResult = sqlite3_step(statement)
                continue
            }
            var hydrated = message
            hydrateAttachments(
                in: &hydrated,
                sessionID: sessionID,
                stored: stored,
                recordWarnings: recordAttachmentWarnings
            )
            result.values.append(hydrated)
            stepResult = sqlite3_step(statement)
        }
        result.scanSucceeded = stepResult == SQLITE_DONE
        if !result.scanSucceeded {
            result.failure = conversationLoadFailure(
                fromExtendedCode: stepResult,
                fallback: .scanFailed
            )
        }
        return result
    }

    func loadToolInteractionsLocked(
        sessionID: UUID,
        database: OpaquePointer,
        recordAttachmentWarnings: Bool = true,
        preserveCorruptRows: Bool = true
    ) -> LoadedRows<ToolInteractionRecord> {
        let sql = """
            SELECT interaction_id, sort_order, payload
            FROM tool_interactions WHERE session_id = ?
            ORDER BY sort_order ASC, interaction_id ASC;
            """
        guard let statement = prepare(sql, database: database) else {
            return LoadedRows(
                scanSucceeded: false,
                failure: conversationLoadFailure(
                    fromExtendedCode: sqlite3_extended_errcode(database),
                    fallback: .scanFailed
                )
            )
        }
        defer { sqlite3_finalize(statement) }
        guard bindText(statement, index: 1, value: sessionID.uuidString) else {
            return LoadedRows(
                scanSucceeded: false,
                failure: conversationLoadFailure(
                    fromExtendedCode: sqlite3_extended_errcode(database),
                    fallback: .scanFailed
                )
            )
        }
        var result = LoadedRows<ToolInteractionRecord>()
        var stepResult = sqlite3_step(statement)
        while stepResult == SQLITE_ROW {
            let storedID = text(from: statement, column: 0) ?? "unknown-tool-interaction"
            let sortOrder = Int(sqlite3_column_int64(statement, 1))
            guard let payload = blob(from: statement, column: 2) else {
                result.corruptionRecords.append(
                    corruptionRecord(
                        table: .toolInteractions,
                        rowKey: storedID,
                        sortOrder: sortOrder,
                        displayIndex: result.values.count,
                        reason: "本地工具记录不完整"
                    )
                )
                stepResult = sqlite3_step(statement)
                continue
            }
            guard let recordID = UUID(uuidString: storedID) else {
                let reason = "本地工具记录编号无法识别"
                if preserveCorruptRows {
                    preserveCorruptRowLocked(
                        sessionID: sessionID,
                        table: .toolInteractions,
                        rowKey: storedID,
                        sortOrder: sortOrder,
                        payload: payload,
                        reason: reason,
                        database: database
                    )
                }
                result.corruptionRecords.append(
                    corruptionRecord(
                        table: .toolInteractions,
                        rowKey: storedID,
                        sortOrder: sortOrder,
                        displayIndex: result.values.count,
                        reason: reason
                    )
                )
                stepResult = sqlite3_step(statement)
                continue
            }
            let record: ToolInteractionRecord
            do {
                record = try decoder.decode(ToolInteractionRecord.self, from: payload)
            } catch {
                let reason = corruptionReason(for: error)
                if preserveCorruptRows {
                    preserveCorruptRowLocked(
                        sessionID: sessionID,
                        table: .toolInteractions,
                        rowKey: storedID,
                        sortOrder: sortOrder,
                        payload: payload,
                        reason: reason,
                        database: database
                    )
                }
                result.corruptionRecords.append(
                    corruptionRecord(
                        table: .toolInteractions,
                        rowKey: storedID,
                        sortOrder: sortOrder,
                        displayIndex: result.values.count,
                        reason: reason
                    )
                )
                stepResult = sqlite3_step(statement)
                continue
            }
            guard record.id == recordID else {
                let reason = "本地工具记录编号不一致"
                if preserveCorruptRows {
                    preserveCorruptRowLocked(
                        sessionID: sessionID,
                        table: .toolInteractions,
                        rowKey: storedID,
                        sortOrder: sortOrder,
                        payload: payload,
                        reason: reason,
                        database: database
                    )
                }
                result.corruptionRecords.append(
                    corruptionRecord(
                        table: .toolInteractions,
                        rowKey: storedID,
                        sortOrder: sortOrder,
                        displayIndex: result.values.count,
                        reason: reason
                    )
                )
                stepResult = sqlite3_step(statement)
                continue
            }
            result.values.append(record)
            stepResult = sqlite3_step(statement)
        }
        result.scanSucceeded = stepResult == SQLITE_DONE
        if !result.scanSucceeded {
            result.failure = conversationLoadFailure(
                fromExtendedCode: stepResult,
                fallback: .scanFailed
            )
            return result
        }
        // 第 125 条：有记录带着结果后面的图，才去查一遍附件表（大多数对话没有，不多读）。
        if result.values.contains(where: { $0.resultImage != nil }) {
            let loadedAttachments = loadStoredAttachmentsResultLocked(
                sessionID: sessionID,
                database: database,
                recordWarnings: recordAttachmentWarnings
            )
            guard loadedAttachments.scanSucceeded else {
                return LoadedRows(scanSucceeded: false, failure: loadedAttachments.failure ?? .scanFailed)
            }
            for index in result.values.indices {
                hydrateResultImage(
                    in: &result.values[index],
                    sessionID: sessionID,
                    stored: loadedAttachments.values,
                    recordWarnings: recordAttachmentWarnings
                )
            }
        }
        return result
    }

    private func corruptionRecord(
        table: ConversationCorruptionTable,
        rowKey: String,
        sortOrder: Int,
        displayIndex: Int,
        reason: String
    ) -> ConversationCorruptionRecord {
        ConversationCorruptionRecord(
            table: table,
            rowKey: rowKey,
            sortOrder: max(0, sortOrder),
            displayIndex: max(0, displayIndex),
            reason: reason
        )
    }

    func corruptionRecordPrecedes(
        _ left: ConversationCorruptionRecord,
        _ right: ConversationCorruptionRecord
    ) -> Bool {
        if left.table != right.table {
            return left.table.rawValue < right.table.rawValue
        }
        if left.sortOrder != right.sortOrder {
            return left.sortOrder < right.sortOrder
        }
        return left.rowKey < right.rowKey
    }

    private func corruptionReason(for error: Error) -> String {
        guard let decodingError = error as? DecodingError else {
            return "本地数据无法读取"
        }
        switch decodingError {
        case .dataCorrupted:
            return "本地数据格式已损坏"
        case .keyNotFound:
            return "本地数据缺少必要内容"
        case .typeMismatch, .valueNotFound:
            return "本地数据格式不完整"
        @unknown default:
            return "本地数据无法读取"
        }
    }

    private func preserveCorruptRowLocked(
        sessionID: UUID,
        table: ConversationCorruptionTable,
        rowKey: String,
        sortOrder: Int,
        payload: Data,
        reason: String,
        database: OpaquePointer
    ) {
        let sql = """
            INSERT INTO corrupt_conversation_rows(
                session_id, source_table, row_key, sort_order, raw_payload,
                reason, first_detected_at, last_detected_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(session_id, source_table, row_key) DO UPDATE SET
                sort_order = excluded.sort_order,
                raw_payload = excluded.raw_payload,
                reason = excluded.reason,
                last_detected_at = excluded.last_detected_at;
            """
        guard let statement = prepare(sql, database: database) else { return }
        defer { sqlite3_finalize(statement) }
        let now = Date().timeIntervalSince1970
        guard bindText(statement, index: 1, value: sessionID.uuidString),
              bindText(statement, index: 2, value: table.rawValue),
              bindText(statement, index: 3, value: rowKey),
              bindInt64(statement, index: 4, value: Int64(max(0, sortOrder))),
              bindBlob(statement, index: 5, value: payload),
              bindText(statement, index: 6, value: reason),
              bindDouble(statement, index: 7, value: now),
              bindDouble(statement, index: 8, value: now),
              sqlite3_step(statement) == SQLITE_DONE else {
            Self.logger.error(
                "损坏会话记录保护失败：\(table.rawValue, privacy: .public)"
            )
            return
        }
    }

    private func externalizeAttachments(
        in message: inout ChatMessage,
        sessionID: UUID,
        storedAttachments: [String: StoredAttachment],
        unavailableAttachmentKeys: Set<String>,
        attachments: inout [PreparedAttachment]
    ) -> Bool {
        for index in message.attachments.indices {
            let attachment = message.attachments[index]
            let key = "attachment:\(attachment.id.uuidString)"
            message.attachments[index] = externalizedAttachment(
                attachment,
                key: key,
                sessionID: sessionID,
                storedAttachments: storedAttachments,
                unavailableAttachmentKeys: unavailableAttachmentKeys,
                attachments: &attachments
            )
        }

        var imageDataURL = message.imageDataURL
        var isImageDataMissing = message.isImageDataMissing
        externalizeImageDataURL(
            &imageDataURL,
            missing: &isImageDataMissing,
            key: "message-image:\(message.id.uuidString)",
            sessionID: sessionID,
            storedAttachments: storedAttachments,
            unavailableAttachmentKeys: unavailableAttachmentKeys,
            attachments: &attachments
        )
        message.imageDataURL = imageDataURL
        message.isImageDataMissing = isImageDataMissing

        for variantIndex in message.assistantVariants.indices {
            var variant = message.assistantVariants[variantIndex]
            var variantImageDataURL = variant.imageDataURL
            var variantImageDataMissing = variant.isImageDataMissing
            externalizeImageDataURL(
                &variantImageDataURL,
                missing: &variantImageDataMissing,
                key: "assistant-variant-image:\(variant.id.uuidString)",
                sessionID: sessionID,
                storedAttachments: storedAttachments,
                unavailableAttachmentKeys: unavailableAttachmentKeys,
                attachments: &attachments
            )
            variant.imageDataURL = variantImageDataURL
            variant.isImageDataMissing = variantImageDataMissing
            for continuationIndex in variant.continuationMessages.indices {
                guard externalizeAttachments(
                    in: &variant.continuationMessages[continuationIndex],
                    sessionID: sessionID,
                    storedAttachments: storedAttachments,
                    unavailableAttachmentKeys: unavailableAttachmentKeys,
                    attachments: &attachments
                ) else {
                    return false
                }
            }
            message.assistantVariants[variantIndex] = variant
        }

        for variantIndex in message.userVariants.indices {
            var variant = message.userVariants[variantIndex]
            for continuationIndex in variant.continuationMessages.indices {
                guard externalizeAttachments(
                    in: &variant.continuationMessages[continuationIndex],
                    sessionID: sessionID,
                    storedAttachments: storedAttachments,
                    unavailableAttachmentKeys: unavailableAttachmentKeys,
                    attachments: &attachments
                ) else {
                    return false
                }
            }
            for attachmentIndex in variant.attachments.indices {
                let attachment = variant.attachments[attachmentIndex]
                let key = "attachment:\(attachment.id.uuidString)"
                variant.attachments[attachmentIndex] = externalizedAttachment(
                    attachment,
                    key: key,
                    sessionID: sessionID,
                    storedAttachments: storedAttachments,
                    unavailableAttachmentKeys: unavailableAttachmentKeys,
                    attachments: &attachments
                )
            }
            message.userVariants[variantIndex] = variant
        }
        return true
    }

    private func externalizedAttachment(
        _ attachment: ChatAttachment,
        key: String,
        sessionID: UUID,
        storedAttachments: [String: StoredAttachment],
        unavailableAttachmentKeys: Set<String>,
        attachments: inout [PreparedAttachment]
    ) -> ChatAttachment {
        // 第 83 条：原文件在对话文件夹里，消息里本来就不带内容，不存附件文件、也不算丢失。
        if attachment.isInConversationFolder {
            return attachment
        }
        let usable = !attachment.isMissing && !unavailableAttachmentKeys.contains(key)
        // 第 46 条（10-27）：已经只在文件里、这个对话也存着同一份（摘要一样、文件还在）的，直接沿用，
        // 不再每次存盘都读出来算一遍、核对一遍。还在内存里的照旧写文件、核对，核对过才放掉内存里那份。
        var registered = false
        if usable, !attachment.content.isInMemory, let stored = storedAttachments[key], let url = stored.url,
           stored.contentDigest == attachment.contentDigest {
            preserveStoredAttachment(stored, attachments: &attachments)
            attachment.content.stored(at: url)
            registered = true
        } else if usable, let data = attachment.rawData, !data.isEmpty {
            registered = registerAttachment(
                key: key,
                kind: attachment.kind.rawValue,
                filename: attachment.filename,
                mimeType: attachment.mimeType,
                byteCount: attachment.byteCount,
                contentDigest: attachment.contentDigest,
                data: data,
                content: attachment.content,
                sessionID: sessionID,
                attachments: &attachments
            )
        }

        if !registered {
            if let stored = storedAttachments[key] {
                preserveStoredAttachment(stored, attachments: &attachments)
            }
            recordAttachmentLossLocked(
                sessionID: sessionID,
                key: key,
                kind: attachment.kind.rawValue
            )
        }

        return ChatAttachment(
            id: attachment.id,
            kind: attachment.kind,
            filename: attachment.filename,
            mimeType: attachment.mimeType,
            byteCount: attachment.byteCount,
            base64Data: "",
            isMissing: !registered,
            textEncoding: attachment.textEncoding,
            contentDigest: attachment.contentDigest,
            derivedFromAttachmentID: attachment.derivedFromAttachmentID,
            sourcePDFPageNumber: attachment.sourcePDFPageNumber,
            sourcePDFSequence: attachment.sourcePDFSequence,
            representationNotes: attachment.representationNotes,
            localPDFMarkdownPages: attachment.localPDFMarkdownPages,
            folderFileName: attachment.folderFileName
        )
    }

    private func externalizeImageDataURL(
        _ imageDataURL: inout String?,
        missing: inout Bool,
        key: String,
        sessionID: UUID,
        storedAttachments: [String: StoredAttachment],
        unavailableAttachmentKeys: Set<String>,
        attachments: inout [PreparedAttachment]
    ) {
        guard let value = imageDataURL else {
            if missing, let stored = storedAttachments[key] {
                preserveStoredAttachment(stored, attachments: &attachments)
            }
            return
        }

        if value.hasPrefix(Self.attachmentSentinelPrefix) {
            let storedKey = String(value.dropFirst(Self.attachmentSentinelPrefix.count))
            guard let stored = storedAttachments[storedKey], stored.url != nil else {
                if let stored = storedAttachments[storedKey] {
                    preserveStoredAttachment(stored, attachments: &attachments)
                }
                recordAttachmentLossLocked(
                    sessionID: sessionID,
                    key: storedKey,
                    kind: "image_data_url"
                )
                imageDataURL = nil
                missing = true
                return
            }
            preserveStoredAttachment(stored, attachments: &attachments)
            missing = false
            return
        }

        guard !unavailableAttachmentKeys.contains(key),
              let parsed = parseDataURL(value),
              registerAttachment(
                key: key,
                kind: "image_data_url",
                filename: "",
                mimeType: parsed.mimeType,
                byteCount: parsed.data.count,
                contentDigest: "",
                data: parsed.data,
                sessionID: sessionID,
                attachments: &attachments
              ) else {
            if let stored = storedAttachments[key] {
                preserveStoredAttachment(stored, attachments: &attachments)
            }
            recordAttachmentLossLocked(
                sessionID: sessionID,
                key: key,
                kind: "image_data_url"
            )
            imageDataURL = nil
            missing = true
            return
        }
        imageDataURL = Self.attachmentSentinelPrefix + key
        missing = false
    }

    private func registerAttachment(
        key: String,
        kind: String,
        filename: String,
        mimeType: String,
        byteCount: Int,
        contentDigest: String,
        data: Data,
        content: ChatAttachmentContent? = nil,
        sessionID: UUID,
        attachments: inout [PreparedAttachment]
    ) -> Bool {
        let rawDigest = Self.sha256(data)
        if let existing = attachments.first(where: { $0.key == key }) {
            return existing.rawDigest == rawDigest
        }
        let safeKey = key.replacingOccurrences(of: ":", with: "-")
        let relativePath = "\(sessionID.uuidString)/\(safeKey)-\(rawDigest).blob"
        attachments.append(
            PreparedAttachment(
                key: key,
                relativePath: relativePath,
                kind: kind,
                filename: filename,
                mimeType: mimeType,
                byteCount: byteCount,
                contentDigest: contentDigest,
                rawDigest: rawDigest,
                data: data,
                content: content
            )
        )
        return true
    }

    private func preserveStoredAttachment(
        _ stored: StoredAttachment,
        attachments: inout [PreparedAttachment]
    ) {
        guard !attachments.contains(where: { $0.key == stored.key }) else { return }
        attachments.append(
            PreparedAttachment(
                key: stored.key,
                relativePath: stored.relativePath,
                kind: stored.kind,
                filename: stored.filename,
                mimeType: stored.mimeType,
                byteCount: stored.byteCount,
                contentDigest: stored.contentDigest,
                rawDigest: stored.rawDigest,
                data: nil
            )
        )
    }

    private func writePreparedAttachments(
        _ attachments: [PreparedAttachment],
        sessionID: UUID
    ) -> Set<String> {
        let writableAttachments = attachments.filter { $0.data != nil }
        guard !writableAttachments.isEmpty else { return [] }
        guard let root = attachmentRootURL() else {
            return Set(writableAttachments.map(\.key))
        }
        do {
            try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
            let rootValues = try root.resourceValues(forKeys: [
                .isDirectoryKey,
                .isSymbolicLinkKey
            ])
            guard rootValues.isDirectory == true,
                  rootValues.isSymbolicLink != true else {
                return Set(writableAttachments.map(\.key))
            }
        } catch {
            Self.logger.error(
                "附件根目录准备失败：\(error.localizedDescription, privacy: .public)"
            )
            return Set(writableAttachments.map(\.key))
        }
        let directory = root.appendingPathComponent(sessionID.uuidString, isDirectory: true)
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            let directoryValues = try directory.resourceValues(forKeys: [
                .isDirectoryKey,
                .isSymbolicLinkKey
            ])
            guard directoryValues.isDirectory == true,
                  directoryValues.isSymbolicLink != true else {
                return Set(writableAttachments.map(\.key))
            }
        } catch {
            Self.logger.error(
                "附件目录创建失败 \(sessionID.uuidString, privacy: .public)：\(error.localizedDescription, privacy: .public)"
            )
            return Set(writableAttachments.map(\.key))
        }

        var failedKeys = Set<String>()
        for attachment in writableAttachments {
            guard let data = attachment.data else { continue }
            do {
                guard let relativePath = normalizedAttachmentRelativePath(
                    attachment.relativePath,
                    root: root.standardizedFileURL
                ) else {
                    failedKeys.insert(attachment.key)
                    continue
                }
                let url = root.appendingPathComponent(relativePath, isDirectory: false)
                try fileManager.createDirectory(
                    at: url.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                var isDirectory = ObjCBool(false)
                let fileExists = fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory)
                if fileExists,
                   let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey]),
                   values.isSymbolicLink == true {
                    failedKeys.insert(attachment.key)
                    continue
                }
                if fileExists,
                   !isDirectory.boolValue,
                   url.lastPathComponent.contains(attachment.rawDigest),
                   let attributes = try? fileManager.attributesOfItem(atPath: url.path),
                   let storedSize = attributes[.size] as? NSNumber,
                   storedSize.uint64Value == UInt64(data.count),
                   let storedData = try? Data(contentsOf: url),
                   Self.sha256(storedData) == attachment.rawDigest {
                    attachment.content?.stored(at: url)
                    continue
                }
                try data.write(to: url, options: .atomic)
                let verified = try Data(contentsOf: url)
                guard Self.sha256(verified) == attachment.rawDigest else {
                    Self.logger.error("附件写入校验失败 \(sessionID.uuidString, privacy: .public)")
                    failedKeys.insert(attachment.key)
                    continue
                }
                // 文件写好、核对过：消息上的这份内容改成从文件读，放掉内存里那份（第 46 条）。
                attachment.content?.stored(at: url)
            } catch {
                Self.logger.error(
                    "附件写入失败 \(sessionID.uuidString, privacy: .public)：\(error.localizedDescription, privacy: .public)"
                )
                failedKeys.insert(attachment.key)
            }
        }
        return failedKeys
    }

    private func recordAttachmentLossesLocked(
        _ keys: Set<String>,
        attachments: [PreparedAttachment],
        sessionID: UUID
    ) {
        for key in keys {
            let kind = attachments.first(where: { $0.key == key })?.kind
                ?? (key.contains("image") ? "image_data_url" : "file")
            recordAttachmentLossLocked(sessionID: sessionID, key: key, kind: kind)
        }
    }

    private func recordAttachmentLossLocked(
        sessionID: UUID,
        key: String,
        kind: String
    ) {
        let reportKey = "\(sessionID.uuidString):\(key)"
        guard reportedAttachmentLossKeys.insert(reportKey).inserted else { return }
        let isImage = kind == ChatAttachmentKind.image.rawValue || kind == "image_data_url"
        let warning = isImage
            ? "图片保存失败，上下文中的图片已丢失；文字对话仍然保留。"
            : "附件保存失败，上下文中的附件已丢失；文字对话仍然保留。"
        if !pendingAttachmentWarnings.contains(warning) {
            pendingAttachmentWarnings.append(warning)
        }
    }

    func attachmentRootURL() -> URL? {
        resolvedDatabaseURL()?
            .deletingLastPathComponent()
            .appendingPathComponent("attachments", isDirectory: true)
    }

    func removeAttachmentDirectoryLocked(for sessionID: UUID) {
        guard let root = attachmentRootURL() else { return }
        let directory = root.appendingPathComponent(sessionID.uuidString, isDirectory: true)
        guard fileManager.fileExists(atPath: directory.path) else { return }
        do {
            try fileManager.removeItem(at: directory)
        } catch {
            Self.logger.error(
                "删除会话附件目录失败 \(sessionID.uuidString, privacy: .public)：\(error.localizedDescription, privacy: .public)"
            )
        }
    }

    func loadStoredAttachmentsResultLocked(
        sessionID: UUID,
        database: OpaquePointer,
        recordWarnings: Bool = true
    ) -> LoadedAttachments {
        let sql = """
            SELECT asset_key, relative_path, kind, filename, mime_type,
                   byte_count, content_digest, raw_digest
            FROM attachments WHERE session_id = ?;
            """
        guard let statement = prepare(sql, database: database) else {
            return LoadedAttachments(
                scanSucceeded: false,
                failure: conversationLoadFailure(
                    fromExtendedCode: sqlite3_extended_errcode(database),
                    fallback: .scanFailed
                )
            )
        }
        defer { sqlite3_finalize(statement) }
        guard let root = attachmentRootURL()?.standardizedFileURL else {
            return LoadedAttachments(scanSucceeded: false, failure: .scanFailed)
        }
        guard bindText(statement, index: 1, value: sessionID.uuidString) else {
            return LoadedAttachments(
                scanSucceeded: false,
                failure: conversationLoadFailure(
                    fromExtendedCode: sqlite3_extended_errcode(database),
                    fallback: .scanFailed
                )
            )
        }
        var result = LoadedAttachments()
        var stepResult = sqlite3_step(statement)
        while stepResult == SQLITE_ROW {
            guard let key = text(from: statement, column: 0),
                  let relativePath = text(from: statement, column: 1),
                  let kind = text(from: statement, column: 2),
                  let filename = text(from: statement, column: 3),
                  let mimeType = text(from: statement, column: 4),
                  let contentDigest = text(from: statement, column: 6),
                  let rawDigest = text(from: statement, column: 7) else {
                stepResult = sqlite3_step(statement)
                continue
            }
            let url = normalizedAttachmentRelativePath(relativePath, root: root).map {
                root.appendingPathComponent($0, isDirectory: false)
            }
            let fileURL = url.flatMap { url -> URL? in
                guard let values = try? url.resourceValues(forKeys: [
                    .isRegularFileKey,
                    .isSymbolicLinkKey
                ]),
                values.isRegularFile == true,
                values.isSymbolicLink != true else {
                    return nil
                }
                return url
            }
            // 第 90 条：读出来不再整份算一遍校验码（开 App 时每个对话的每个附件都要算）。
            // 第 46 条（10-27）：连读也不读了，只认文件在不在，内容用到再读（消息里不再常驻照片数据）。
            // 发给模型前 `ChatAttachment.isAvailable` 还会核对内容，坏了的不发。
            if fileURL == nil, recordWarnings {
                recordAttachmentLossLocked(
                    sessionID: sessionID,
                    key: key,
                    kind: kind
                )
            }
            result.values[key] = StoredAttachment(
                key: key,
                relativePath: relativePath,
                kind: kind,
                filename: filename,
                mimeType: mimeType,
                byteCount: sqlite3_column_int64(statement, 5) > Int64(Int.max)
                    ? Int.max
                    : Int(sqlite3_column_int64(statement, 5)),
                contentDigest: contentDigest,
                rawDigest: rawDigest,
                url: fileURL
            )
            stepResult = sqlite3_step(statement)
        }
        result.scanSucceeded = stepResult == SQLITE_DONE
        if !result.scanSucceeded {
            result.failure = conversationLoadFailure(
                fromExtendedCode: stepResult,
                fallback: .scanFailed
            )
        }
        return result
    }

    @discardableResult
    func hydrateAttachments(
        in session: inout ChatSession,
        sessionID: UUID,
        database: OpaquePointer,
        recordWarnings: Bool = true
    ) -> Bool {
        let loaded = loadStoredAttachmentsResultLocked(
            sessionID: sessionID,
            database: database,
            recordWarnings: recordWarnings
        )
        guard loaded.scanSucceeded else { return false }
        for index in session.messages.indices {
            hydrateAttachments(
                in: &session.messages[index],
                sessionID: sessionID,
                stored: loaded.values,
                recordWarnings: recordWarnings
            )
        }
        for index in session.toolInteractions.indices {
            hydrateResultImage(
                in: &session.toolInteractions[index],
                sessionID: sessionID,
                stored: loaded.values,
                recordWarnings: recordWarnings
            )
        }
        return true
    }

    /// 第 125 条：工具记录里结果后面那张图，和消息里的附件一样只记文件、用的时候读；文件没了标成丢失（只发结果文字）。
    private func hydrateResultImage(
        in record: inout ToolInteractionRecord,
        sessionID: UUID,
        stored: [String: StoredAttachment],
        recordWarnings: Bool
    ) {
        guard let image = record.resultImage?.image, !image.hasContent else { return }
        let key = "attachment:\(image.id.uuidString)"
        let url = stored[key]?.url
        record.resultImage?.image = ChatAttachment(
            id: image.id,
            kind: image.kind,
            filename: image.filename,
            mimeType: image.mimeType,
            byteCount: image.byteCount,
            base64Data: "",
            isMissing: url == nil,
            contentDigest: image.contentDigest,
            storedContent: url.map { ChatAttachmentContent(file: $0) }
        )
        if url == nil, recordWarnings {
            recordAttachmentLossLocked(sessionID: sessionID, key: key, kind: image.kind.rawValue)
        }
    }

    func hydrateAttachments(
        in message: inout ChatMessage,
        sessionID: UUID,
        stored: [String: StoredAttachment],
        recordWarnings: Bool = true
    ) {
        for index in message.attachments.indices {
            let attachment = message.attachments[index]
            guard !attachment.hasContent, !attachment.isInConversationFolder else {
                continue
            }
            let key = "attachment:\(attachment.id.uuidString)"
            guard let asset = stored[key], let url = asset.url else {
                message.attachments[index] = ChatAttachment(
                    id: attachment.id,
                    kind: attachment.kind,
                    filename: attachment.filename,
                    mimeType: attachment.mimeType,
                    byteCount: attachment.byteCount,
                    base64Data: "",
                    isMissing: true,
                    textEncoding: attachment.textEncoding,
                    contentDigest: attachment.contentDigest,
                    derivedFromAttachmentID: attachment.derivedFromAttachmentID,
                    sourcePDFPageNumber: attachment.sourcePDFPageNumber,
                    sourcePDFSequence: attachment.sourcePDFSequence,
                    representationNotes: attachment.representationNotes,
                    localPDFMarkdownPages: attachment.localPDFMarkdownPages,
                    folderFileName: attachment.folderFileName
                )
                if recordWarnings {
                    recordAttachmentLossLocked(
                        sessionID: sessionID,
                        key: key,
                        kind: attachment.kind.rawValue
                    )
                }
                continue
            }
            message.attachments[index] = ChatAttachment(
                id: attachment.id,
                kind: attachment.kind,
                filename: attachment.filename,
                mimeType: attachment.mimeType,
                byteCount: attachment.byteCount,
                base64Data: "",
                isMissing: false,
                textEncoding: attachment.textEncoding,
                contentDigest: attachment.contentDigest,
                derivedFromAttachmentID: attachment.derivedFromAttachmentID,
                sourcePDFPageNumber: attachment.sourcePDFPageNumber,
                sourcePDFSequence: attachment.sourcePDFSequence,
                representationNotes: attachment.representationNotes,
                localPDFMarkdownPages: attachment.localPDFMarkdownPages,
                folderFileName: attachment.folderFileName,
                storedContent: ChatAttachmentContent(file: url)
            )
        }
        if let sentinel = message.imageDataURL,
           sentinel.hasPrefix(Self.attachmentSentinelPrefix) {
            let key = String(sentinel.dropFirst(Self.attachmentSentinelPrefix.count))
            if let asset = stored[key], let data = asset.data {
                message.imageDataURL = "data:\(asset.mimeType);base64,\(data.base64EncodedString())"
                message.isImageDataMissing = false
            } else {
                message.imageDataURL = nil
                message.isImageDataMissing = true
                if recordWarnings {
                    recordAttachmentLossLocked(
                        sessionID: sessionID,
                        key: key,
                        kind: "image_data_url"
                    )
                }
            }
        }
        for variantIndex in message.assistantVariants.indices {
            if let sentinel = message.assistantVariants[variantIndex].imageDataURL,
               sentinel.hasPrefix(Self.attachmentSentinelPrefix) {
                let key = String(sentinel.dropFirst(Self.attachmentSentinelPrefix.count))
                if let asset = stored[key], let data = asset.data {
                    message.assistantVariants[variantIndex].imageDataURL =
                        "data:\(asset.mimeType);base64,\(data.base64EncodedString())"
                    message.assistantVariants[variantIndex].isImageDataMissing = false
                } else {
                    message.assistantVariants[variantIndex].imageDataURL = nil
                    message.assistantVariants[variantIndex].isImageDataMissing = true
                    if recordWarnings {
                        recordAttachmentLossLocked(
                            sessionID: sessionID,
                            key: key,
                            kind: "image_data_url"
                        )
                    }
                }
            }
            for continuationIndex in message.assistantVariants[variantIndex].continuationMessages.indices {
                hydrateAttachments(
                    in: &message.assistantVariants[variantIndex].continuationMessages[continuationIndex],
                    sessionID: sessionID,
                    stored: stored,
                    recordWarnings: recordWarnings
                )
            }
        }
        for variantIndex in message.userVariants.indices {
            for attachmentIndex in message.userVariants[variantIndex].attachments.indices {
                let attachment = message.userVariants[variantIndex].attachments[attachmentIndex]
                guard !attachment.hasContent, !attachment.isInConversationFolder else {
                    continue
                }
                let key = "attachment:\(attachment.id.uuidString)"
                guard let asset = stored[key], let url = asset.url else {
                    message.userVariants[variantIndex].attachments[attachmentIndex] = ChatAttachment(
                        id: attachment.id,
                        kind: attachment.kind,
                        filename: attachment.filename,
                        mimeType: attachment.mimeType,
                        byteCount: attachment.byteCount,
                        base64Data: "",
                        isMissing: true,
                        textEncoding: attachment.textEncoding,
                        contentDigest: attachment.contentDigest,
                        derivedFromAttachmentID: attachment.derivedFromAttachmentID,
                        sourcePDFPageNumber: attachment.sourcePDFPageNumber,
                        sourcePDFSequence: attachment.sourcePDFSequence,
                        representationNotes: attachment.representationNotes,
                        localPDFMarkdownPages: attachment.localPDFMarkdownPages,
                        folderFileName: attachment.folderFileName
                    )
                    if recordWarnings {
                        recordAttachmentLossLocked(
                            sessionID: sessionID,
                            key: key,
                            kind: attachment.kind.rawValue
                        )
                    }
                    continue
                }
                message.userVariants[variantIndex].attachments[attachmentIndex] = ChatAttachment(
                    id: attachment.id,
                    kind: attachment.kind,
                    filename: attachment.filename,
                    mimeType: attachment.mimeType,
                    byteCount: attachment.byteCount,
                    base64Data: "",
                    isMissing: false,
                    textEncoding: attachment.textEncoding,
                    contentDigest: attachment.contentDigest,
                    derivedFromAttachmentID: attachment.derivedFromAttachmentID,
                    sourcePDFPageNumber: attachment.sourcePDFPageNumber,
                    sourcePDFSequence: attachment.sourcePDFSequence,
                    representationNotes: attachment.representationNotes,
                    localPDFMarkdownPages: attachment.localPDFMarkdownPages,
                    folderFileName: attachment.folderFileName,
                    storedContent: ChatAttachmentContent(file: url)
                )
            }
            for continuationIndex in message.userVariants[variantIndex].continuationMessages.indices {
                hydrateAttachments(
                    in: &message.userVariants[variantIndex].continuationMessages[continuationIndex],
                    sessionID: sessionID,
                    stored: stored,
                    recordWarnings: recordWarnings
                )
            }
        }
    }

    private func parseDataURL(_ value: String) -> (mimeType: String, data: Data)? {
        guard value.hasPrefix("data:"),
              let comma = value.firstIndex(of: ",") else {
            return nil
        }
        let header = String(value[value.index(value.startIndex, offsetBy: 5)..<comma])
        guard header.lowercased().hasSuffix(";base64") else { return nil }
        let mimeType = String(header.dropLast(";base64".count))
        let encoded = String(value[value.index(after: comma)...])
        guard let data = Data(base64Encoded: encoded), !data.isEmpty else { return nil }
        return (mimeType.isEmpty ? "application/octet-stream" : mimeType, data)
    }

    private func sessionExistsLocked(_ id: UUID, database: OpaquePointer) -> Bool {
        let sql = "SELECT 1 FROM sessions WHERE id = ? LIMIT 1;"
        guard let statement = prepare(sql, database: database) else { return false }
        defer { sqlite3_finalize(statement) }
        _ = bindText(statement, index: 1, value: id.uuidString)
        return sqlite3_step(statement) == SQLITE_ROW
    }

    struct StoredSessionVersion: Equatable {
        let revision: Int64
        let snapshotDigest: String
        /// 第 249 条②：sessions 那一行的 updated_at（读库时对话的时间取它）。
        let updatedAt: Double
    }

    func storedSessionVersionLocked(
        _ id: UUID,
        database: OpaquePointer
    ) -> StoredSessionVersion? {
        let sql = "SELECT revision, snapshot_digest, updated_at FROM sessions WHERE id = ? LIMIT 1;"
        guard let statement = prepare(sql, database: database) else { return nil }
        defer { sqlite3_finalize(statement) }
        guard bindText(statement, index: 1, value: id.uuidString),
              sqlite3_step(statement) == SQLITE_ROW else {
            return nil
        }
        return StoredSessionVersion(
            revision: max(0, sqlite3_column_int64(statement, 0)),
            snapshotDigest: text(from: statement, column: 1) ?? "",
            updatedAt: sqlite3_column_double(statement, 2)
        )
    }

    private func preparedSessionVersionIsWritableLocked(
        _ prepared: PreparedSession,
        database: OpaquePointer
    ) -> Bool {
        guard let stored = storedSessionVersionLocked(
            prepared.session.id,
            database: database
        ) else {
            return true
        }
        if prepared.session.persistenceRevision > stored.revision {
            return true
        }
        return prepared.session.persistenceRevision == stored.revision
            && !stored.snapshotDigest.isEmpty
            && prepared.snapshotDigest == stored.snapshotDigest
    }

    func monotonicSessionTimestampLocked(
        sessionID: UUID,
        requested: Double,
        database: OpaquePointer
    ) -> Double {
        let sql = "SELECT updated_at FROM sessions WHERE id = ? LIMIT 1;"
        guard let statement = prepare(sql, database: database) else {
            return requested
        }
        defer { sqlite3_finalize(statement) }
        guard bindText(statement, index: 1, value: sessionID.uuidString),
              sqlite3_step(statement) == SQLITE_ROW else {
            return requested
        }
        let existing = sqlite3_column_double(statement, 0)
        return max(requested, existing + Self.sessionTimestampStep)
    }

    func clearGenerationSkeletonLocked(
        generationID: String,
        database: OpaquePointer
    ) -> Bool {
        let sql = "UPDATE generations SET skeleton_payload = NULL WHERE id = ?;"
        guard let statement = prepare(sql, database: database) else { return false }
        defer { sqlite3_finalize(statement) }
        return bindText(statement, index: 1, value: generationID)
            && sqlite3_step(statement) == SQLITE_DONE
    }

    private func generationSessionIDLocked(_ id: UUID, database: OpaquePointer) -> UUID? {
        let sql = "SELECT session_id FROM generations WHERE id = ? LIMIT 1;"
        guard let statement = prepare(sql, database: database) else { return nil }
        defer { sqlite3_finalize(statement) }
        _ = bindText(statement, index: 1, value: id.uuidString)
        guard sqlite3_step(statement) == SQLITE_ROW,
              let value = text(from: statement, column: 0) else { return nil }
        return UUID(uuidString: value)
    }

}
