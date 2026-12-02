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
    private static let terminalGenerationRetentionInterval: TimeInterval = 30 * 24 * 60 * 60
    private static let orphanAttachmentGraceInterval: TimeInterval = 24 * 60 * 60
    static let sessionTimestampStep: TimeInterval = 0.000001
    private static let operationRetryDelays: [UInt64] = [
        0,
        500_000_000,
        1_500_000_000,
        3_000_000_000
    ]
    private static let logger = Logger(
        subsystem: "local.wenxia.app",
        category: "ConversationDatabase"
    )

    private let fileManager: FileManager
    private let applicationSupportDirectoryOverride: URL?
    private let sqliteBusyWaitBudget = SQLiteBusyWaitBudget()
    private let queue = DispatchQueue(label: ConversationDatabase.queueLabel)
    private let queueKey = DispatchSpecificKey<Void>()
    let encoder: JSONEncoder
    let decoder: JSONDecoder
    var database: OpaquePointer?
    var ready = false
    var readinessFailure: ConversationLoadFailure?
    private var hasObservedConversationDatabase = false
    private var isInitializingFreshConversationDatabase = false
    var lastSQLiteTransactionFailure: SQLiteTransactionFailure?
    private var didRunMaintenance = false
    #if DEBUG
    /// 第 90 条回归用：整读对话、整库检查各跑了几次（开 App 应各是 1 和 0）。
    var debugSessionScanCount = 0
    var debugIntegrityCheckCount = 0
    #endif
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

    private func terminalGenerationMatchesSessionLocked(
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

    // MARK: Recovery and diagnostics

    @discardableResult
    func recoverInterrupted() -> ConversationRecoveryResult {
        syncOnQueue {
            guard ready, let database else {
                return .failed(readinessFailure ?? .unavailable)
            }
            return recoverInterruptedLocked(database: database)
        }
    }

    /// 开 App 时读对话（第 90 条，10-26 用户："损坏……可以忽略这一步"、"先读一下目录就行"）。
    /// 原来是先整读一遍不写、修复中断的回答、再整读一遍，清理前后各读一遍工具检查点，清理里还要再做一遍整库检查。
    /// 现在：整读一遍 → 修复中断的回答，真改了东西才再读一遍 → 删过期的生成记录 → 读一遍检查点。
    /// 孤儿附件文件的清理挪到界面出来以后（`runDeferredMaintenanceAsync`）。
    /// `recovered`：这次修复跑过且成功，调用方据此不再重复修复。
    func loadLaunch(recoverInterrupted shouldRecover: Bool) -> (result: ConversationLaunchLoadResult, recovered: Bool) {
        syncOnQueue {
            var loaded = loadSessions(recordAttachmentWarnings: true, preserveCorruptRows: true)
            guard case .success = loaded else {
                return (.failure(loaded.failure ?? .scanFailed), false)
            }
            var recovered = false
            if shouldRecover {
                let recovery = recoverInterrupted()
                guard recovery.succeeded else {
                    return (.failure(recovery.failure ?? .scanFailed), false)
                }
                recovered = true
                if recovery.changedCount > 0 {
                    loaded = loadSessions(recordAttachmentWarnings: true, preserveCorruptRows: true)
                }
            }
            guard case let .success(sessions) = loaded else {
                return (.failure(loaded.failure ?? .scanFailed), recovered)
            }
            // 过期记录先删再读检查点：删掉的生成记录会连带删掉它的检查点，读出来的要和磁盘一致。
            if let database, !deleteExpiredTerminalGenerationsLocked(database: database) {
                Self.logger.error("清理过期 generation 失败，本轮不清理孤儿附件")
                didRunMaintenance = true
            }
            switch loadInterruptedToolRecoveries() {
            case let .success(recoveries):
                return (.success(ConversationLaunchSnapshot(
                    sessions: sessions,
                    interruptedToolRecoveries: recoveries
                )), recovered)
            case let .failure(failure):
                return (.failure(failure), recovered)
            }
        }
    }

    func loadLaunchAsync(recoverInterrupted shouldRecover: Bool) async -> (result: ConversationLaunchLoadResult, recovered: Bool) {
        await asyncOnQueue { self.loadLaunch(recoverInterrupted: shouldRecover) }
    }

    /// 界面出来以后在后台删孤儿附件文件（第 90 条，原来在第一帧前做）。每次开库只做一次。
    func runDeferredMaintenanceAsync() async {
        await asyncOnQueue {
            guard self.ready, !self.didRunMaintenance, let database = self.database else { return }
            self.didRunMaintenance = true
            if !self.removeOrphanAttachmentFilesLocked(database: database) {
                Self.logger.error("孤儿附件检查不完整，本轮不再继续清理")
            }
        }
    }

    func integrityCheck() -> Bool {
        syncOnQueue {
            guard ready, let database else {
                return false
            }
            return integrityCheckLocked(database)
        }
    }

    // Async entry points keep JSON encoding, attachment I/O and SQLite work
    // off @MainActor callers. The synchronous methods remain for launch and
    // diagnostic code, while request/stream/tool paths use these variants.
    func loadSessionsAsync(
        recordAttachmentWarnings: Bool = true,
        preserveCorruptRows: Bool = true
    ) async -> ConversationSessionsLoadResult {
        await asyncOnQueue {
            self.loadSessions(
                recordAttachmentWarnings: recordAttachmentWarnings,
                preserveCorruptRows: preserveCorruptRows
            )
        }
    }

    func retryOpenAndPrepareAsync() async -> ConversationLoadFailure? {
        await asyncOnQueue {
            self.retryOpenAndPrepareLocked()
        }
    }

    func loadSessionAsync(id: UUID) async -> ChatSession? {
        await asyncOnQueue { self.loadSession(id: id) }
    }

    func saveSessionAsync(_ session: ChatSession) async -> Bool {
        await asyncOnQueue { self.saveSession(session) }
    }

    func saveSessionOrderAsync(
        orderedSessionIDs: [UUID],
        deletedSessionIDs: Set<UUID> = []
    ) async -> Bool {
        await asyncOnQueue {
            self.saveSessionOrder(
                orderedSessionIDs: orderedSessionIDs,
                deletedSessionIDs: deletedSessionIDs
            )
        }
    }

    func beginGenerationAsync(
        sessionID: UUID,
        assistantID: UUID,
        branchFingerprint: String? = nil,
        variantID: UUID? = nil,
        session: ChatSession? = nil
    ) async -> GenerationStartResult {
        let generationID = UUID()
        return await asyncOnQueue {
            self.beginGenerationResultLocked(
                generationID: generationID,
                sessionID: sessionID,
                assistantID: assistantID,
                branchFingerprint: branchFingerprint,
                variantID: variantID,
                session: session
            )
        }
    }

    func appendStreamDeltaAsync(
        generationID: UUID,
        kind: String,
        payload: String,
        sequence: Int64,
        conflictSnapshotPayload: String? = nil
    ) async -> StreamDeltaResult {
        await asyncOnQueue {
            self.appendStreamDeltaResult(
                generationID: generationID,
                kind: kind,
                payload: payload,
                sequence: sequence,
                conflictSnapshotPayload: conflictSnapshotPayload
            )
        }
    }

    func finishGenerationAsync(
        _ generationID: UUID,
        session: ChatSession,
        status: String = GenerationStatus.finished
    ) async -> Bool {
        await asyncOnQueue {
            func terminalStateIsDurable() -> Bool {
                guard let database = self.database,
                      let lease = self.generationLeaseLocked(
                          generationID,
                          database: database
                      ) else {
                    return false
                }
                return self.terminalGenerationMatchesSessionLocked(
                    generationID: generationID,
                    sessionID: session.id,
                    assistantID: lease.assistantID,
                    status: status,
                    session: session,
                    database: database
                )
            }

            self.lastSQLiteTransactionFailure = nil
            if let database = self.database {
                _ = self.execute("SELECT 1;", database: database)
            }
            let committed = self.finishGeneration(
                generationID: generationID,
                session: session,
                status: status
            )
            let transactionFailure = self.lastSQLiteTransactionFailure
            let directFailureCode = self.database.map(sqlite3_extended_errcode)
            let directFailureTransactionClosed = self.database.map {
                sqlite3_get_autocommit($0) != 0
            } ?? false
            if committed {
                return true
            }
            if terminalStateIsDurable() {
                return true
            }
            let transactionWasClosedAfterLock = transactionFailure?.primaryCode == SQLITE_LOCKED
                && transactionFailure?.transactionClosed == true
            let preparationWasClosedAfterLock = transactionFailure == nil
                && directFailureCode.map({ $0 & 0xFF == SQLITE_LOCKED }) == true
                && directFailureTransactionClosed
            guard transactionWasClosedAfterLock || preparationWasClosedAfterLock else {
                return false
            }
            self.lastSQLiteTransactionFailure = nil
            let retried = self.finishGeneration(
                generationID: generationID,
                session: session,
                status: status
            )
            return retried || terminalStateIsDurable()
        }
    }

    func recordToolStartedAsync(
        generationID: UUID,
        callID: String,
        name: String,
        arguments: String
    ) async -> ToolStartDecision {
        await retryAsync(delays: Self.operationRetryDelays, failure: { decision in
            if case .rejected = decision { return true }
            return false
        }) {
            await self.asyncOnQueue {
                self.recordToolStarted(
                    generationID: generationID,
                    callID: callID,
                    name: name,
                    arguments: arguments
                )
            }
        }
    }

    func recordToolFinishedAsync(
        generationID: UUID,
        callID: String,
        status: String,
        result: String?
    ) async -> Bool {
        await retryAsync(delays: Self.operationRetryDelays, failure: { !$0 }) {
            await self.asyncOnQueue {
                self.recordToolFinished(
                    generationID: generationID,
                    callID: callID,
                    status: status,
                    result: result
                )
            }
        }
    }

    func finishToolAndSessionAsync(
        generationID: UUID,
        callID: String,
        status: String,
        result: String?,
        session: ChatSession,
        memoryMutation: MemoryMutationPlan? = nil,
        checkpointResult: ToolResult? = nil,
        allowExistingTerminal: Bool = false
    ) async -> Bool {
        await retryAsync(delays: Self.operationRetryDelays, failure: { !$0 }) {
            await self.asyncOnQueue {
                self.finishToolAndSession(
                    generationID: generationID,
                    callID: callID,
                    status: status,
                    result: result,
                    session: session,
                    memoryMutation: memoryMutation,
                    checkpointResult: checkpointResult,
                    allowExistingTerminal: allowExistingTerminal
                )
            }
        }
    }

    func terminalGenerationMatchesSessionAsync(
        generationID: UUID,
        sessionID: UUID,
        assistantID: UUID,
        status: String,
        session: ChatSession
    ) async -> Bool {
        await asyncOnQueue {
            self.terminalGenerationMatchesSession(
                generationID: generationID,
                sessionID: sessionID,
                assistantID: assistantID,
                status: status,
                session: session
            )
        }
    }

    func recordToolPlannedAsync(
        generationID: UUID,
        callID: String,
        name: String,
        arguments: String
    ) async -> Bool {
        await retryAsync(delays: Self.operationRetryDelays, failure: { !$0 }) {
            await self.asyncOnQueue {
                self.recordToolPlanned(
                    generationID: generationID,
                    callID: callID,
                    name: name,
                    arguments: arguments
                )
            }
        }
    }

    func asyncRegisterToolBatchCheckpoint(_ checkpoint: DurableToolBatchCheckpoint) async -> Bool {
        await retryAsync(delays: Self.operationRetryDelays, failure: { !$0 }) {
            await self.asyncOnQueue {
                self.registerToolBatchCheckpoint(checkpoint)
            }
        }
    }

    func asyncLoadInterruptedToolRecoveries() async -> InterruptedToolRecoveriesLoadResult {
        await asyncOnQueue { self.loadInterruptedToolRecoveries() }
    }

    func asyncClaimInterruptedToolRecovery(
        generationID: UUID,
        sessionID: UUID,
        assistantID: UUID,
        assistantVariantID: UUID?,
        branchFingerprint: String?,
        mode: InterruptedToolRecoveryMode
    ) async -> DurableToolBatchCheckpoint? {
        await asyncOnQueue {
            self.claimInterruptedToolRecovery(
                generationID: generationID,
                sessionID: sessionID,
                assistantID: assistantID,
                assistantVariantID: assistantVariantID,
                branchFingerprint: branchFingerprint,
                mode: mode
            )
        }
    }

    func asyncReleaseInterruptedToolRecovery(generationID: UUID) async -> Bool {
        await retryAsync(delays: Self.operationRetryDelays, failure: { !$0 }) {
            await self.asyncOnQueue {
                self.releaseInterruptedToolRecovery(generationID: generationID)
            }
        }
    }

    func asyncSkipInterruptedToolRecovery(
        generationID: UUID,
        sessionID: UUID,
        assistantID: UUID,
        assistantVariantID: UUID?,
        branchFingerprint: String?
    ) async -> Bool {
        await asyncOnQueue {
            self.skipInterruptedToolRecovery(
                generationID: generationID,
                sessionID: sessionID,
                assistantID: assistantID,
                assistantVariantID: assistantVariantID,
                branchFingerprint: branchFingerprint
            )
        }
    }

    func asyncRecordToolBatchResult(
        generationID: UUID,
        result: ToolResult,
        status: String
    ) async -> Bool {
        await asyncOnQueue {
            self.recordToolBatchResult(generationID: generationID, result: result, status: status)
        }
    }

    func recordToolNotExecutedAsync(
        generationID: UUID,
        callID: String,
        result: String? = nil
    ) async -> Bool {
        await retryAsync(delays: Self.operationRetryDelays, failure: { !$0 }) {
            await self.asyncOnQueue {
                self.recordToolNotExecuted(
                    generationID: generationID,
                    callID: callID,
                    result: result
                )
            }
        }
    }

    func recoverInterruptedAsync() async -> ConversationRecoveryResult {
        await asyncOnQueue { self.recoverInterrupted() }
    }

    func syncOnQueue<T>(_ body: () -> T) -> T {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            return body()
        }
        return queue.sync(execute: body)
    }

    func asyncOnQueue<T>(_ body: @escaping () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: body())
            }
        }
    }

    private func retryAsync<T>(
        delays: [UInt64],
        failure: (T) -> Bool,
        operation: () async -> T
    ) async -> T {
        precondition(!delays.isEmpty)
        var result = await operation()
        for delay in delays.dropFirst() where failure(result) {
            do {
                try await Task.sleep(nanoseconds: delay)
            } catch {
                return result
            }
            guard !Task.isCancelled else { return result }
            result = await operation()
        }
        return result
    }

    #if DEBUG
    /// A small, read-only smoke check useful from a debug console or unit test.
    func debugSmokeTest() -> Bool {
        integrityCheck()
    }
    #endif

    // MARK: Initialization

    private func openAndPrepareDatabase() {
        ready = false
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

    private func retryOpenAndPrepareLocked() -> ConversationLoadFailure? {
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

    private func integrityCheckLocked(_ database: OpaquePointer) -> Bool {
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

    struct PreparedMessage {
        let id: UUID
        let sortOrder: Int
        let payload: Data
        let digest: String
    }

    struct PreparedToolInteraction {
        let id: UUID
        let sortOrder: Int
        let payload: Data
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

    private func updateSessionLocked(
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
        var attachments: [PreparedAttachment] = []
        var messages: [PreparedMessage] = []
        var persistedMessages: [ChatMessage] = []
        let messageSortOrders = healthySortOrders(
            count: sourceSession.messages.count,
            preserving: sourceSession.corruptionRecords.filter {
                $0.table == .messages
            }
        )
        for (index, originalMessage) in sourceSession.messages.enumerated() {
            var message = originalMessage
            guard externalizeAttachments(
                    in: &message,
                    sessionID: sourceSession.id,
                    storedAttachments: storedAttachments,
                    unavailableAttachmentKeys: unavailableAttachmentKeys,
                    attachments: &attachments
                  ),
                  let payload = tryEncodeMessage(message),
                  let decoded = tryDecodeMessage(payload),
                  decoded.id == originalMessage.id else {
                return nil
            }
            messages.append(
                PreparedMessage(
                    id: originalMessage.id,
                    sortOrder: messageSortOrders[index],
                    payload: payload,
                    digest: Self.sha256(payload)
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
            guard let payload = tryEncodeToolInteraction(record),
                  let decoded = tryDecodeToolInteraction(payload),
                  decoded.id == record.id else {
                return nil
            }
            persistedToolInteractions.append(record)
            toolInteractions.append(
                PreparedToolInteraction(
                    id: record.id,
                    sortOrder: toolSortOrders[index],
                    payload: payload,
                    digest: Self.sha256(payload)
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
            }) ? Array(storedAttachments.keys) : []
        )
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
        for message in prepared.messages {
            sqlite3_reset(messageStatement)
            sqlite3_clear_bindings(messageStatement)
            guard bindText(messageStatement, index: 1, value: prepared.session.id.uuidString),
                  bindText(messageStatement, index: 2, value: message.id.uuidString),
                  bindInt64(messageStatement, index: 3, value: Int64(message.sortOrder)),
                  bindBlob(messageStatement, index: 4, value: message.payload),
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
            sqlite3_reset(toolStatement)
            sqlite3_clear_bindings(toolStatement)
            guard bindText(toolStatement, index: 1, value: prepared.session.id.uuidString),
                  bindText(toolStatement, index: 2, value: record.id.uuidString),
                  bindInt64(toolStatement, index: 3, value: Int64(record.sortOrder)),
                  bindBlob(toolStatement, index: 4, value: record.payload),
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
        return deleteRowsNotInLocked(
            table: "attachments",
            keyColumn: "asset_key",
            sessionID: prepared.session.id,
            retainedIDs: prepared.attachments.map(\.key),
            protectedIDs: prepared.protectedAttachmentKeys,
            database: database
        )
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

    private func attachmentRootURL() -> URL? {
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

    struct StoredSessionVersion {
        let revision: Int64
        let snapshotDigest: String
    }

    func storedSessionVersionLocked(
        _ id: UUID,
        database: OpaquePointer
    ) -> StoredSessionVersion? {
        let sql = "SELECT revision, snapshot_digest FROM sessions WHERE id = ? LIMIT 1;"
        guard let statement = prepare(sql, database: database) else { return nil }
        defer { sqlite3_finalize(statement) }
        guard bindText(statement, index: 1, value: id.uuidString),
              sqlite3_step(statement) == SQLITE_ROW else {
            return nil
        }
        return StoredSessionVersion(
            revision: max(0, sqlite3_column_int64(statement, 0)),
            snapshotDigest: text(from: statement, column: 1) ?? ""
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

    private func clearGenerationSkeletonLocked(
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

    // MARK: Recovery

    private enum MaterializationOutcome {
        case materialized
        case conflict
        case incomplete
        case noChunks(preserveSkeleton: Bool)
        case failed
    }

    private func deleteExpiredTerminalGenerationsLocked(
        database: OpaquePointer
    ) -> Bool {
        let sql = """
            DELETE FROM generations
            WHERE status IN ('finished', 'failed', 'cancelled', 'interrupted')
              AND updated_at < ?
              AND skeleton_payload IS NULL
              AND NOT EXISTS (
                  SELECT 1 FROM stream_chunks
                  WHERE stream_chunks.generation_id = generations.id
              );
            """
        let cutoff = Date().timeIntervalSince1970
            - Self.terminalGenerationRetentionInterval
        return transaction(database: database) {
            guard let statement = prepare(sql, database: database) else { return false }
            defer { sqlite3_finalize(statement) }
            return bindDouble(statement, index: 1, value: cutoff)
                && sqlite3_step(statement) == SQLITE_DONE
        }
    }

    private func removeOrphanAttachmentFilesLocked(
        database: OpaquePointer
    ) -> Bool {
        guard let root = attachmentRootURL()?.standardizedFileURL else { return false }

        let query = "SELECT relative_path FROM attachments;"
        guard let statement = prepare(query, database: database) else { return false }
        var referencedPaths = Set<String>()
        var stepResult = sqlite3_step(statement)
        while stepResult == SQLITE_ROW {
            guard let storedPath = text(from: statement, column: 0),
                  let normalizedPath = normalizedAttachmentRelativePath(
                    storedPath,
                    root: root
                  ) else {
                sqlite3_finalize(statement)
                return false
            }
            referencedPaths.insert(normalizedPath)
            stepResult = sqlite3_step(statement)
        }
        sqlite3_finalize(statement)
        guard stepResult == SQLITE_DONE else { return false }

        var rootIsDirectory = ObjCBool(false)
        guard fileManager.fileExists(atPath: root.path, isDirectory: &rootIsDirectory) else {
            return true
        }
        guard rootIsDirectory.boolValue,
              let rootValues = try? root.resourceValues(forKeys: [
                .isDirectoryKey,
                .isSymbolicLinkKey
              ]),
              rootValues.isDirectory == true,
              rootValues.isSymbolicLink != true else {
            return false
        }

        let resourceKeys: [URLResourceKey] = [
            .isDirectoryKey,
            .isRegularFileKey,
            .isSymbolicLinkKey,
            .contentModificationDateKey
        ]
        var enumerationFailed = false
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: resourceKeys,
            options: [.skipsPackageDescendants],
            errorHandler: { _, _ in
                enumerationFailed = true
                return false
            }
        ) else {
            return false
        }

        let cutoff = Date().addingTimeInterval(-Self.orphanAttachmentGraceInterval)
        var orphanURLs: [URL] = []
        for case let candidate as URL in enumerator {
            guard let relativePath = normalizedAttachmentRelativePath(
                candidate.standardizedFileURL,
                root: root
            ),
            let values = try? candidate.resourceValues(forKeys: Set(resourceKeys)) else {
                return false
            }
            if values.isSymbolicLink == true {
                if values.isDirectory == true {
                    enumerator.skipDescendants()
                }
                continue
            }
            guard values.isRegularFile == true else { continue }
            guard let modificationDate = values.contentModificationDate else {
                return false
            }
            if !referencedPaths.contains(relativePath), modificationDate < cutoff {
                orphanURLs.append(candidate)
            }
        }
        guard !enumerationFailed else { return false }

        for orphanURL in orphanURLs {
            do {
                try fileManager.removeItem(at: orphanURL)
            } catch {
                Self.logger.error(
                    "删除孤儿附件失败：\(error.localizedDescription, privacy: .public)"
                )
                return false
            }
        }
        return true
    }

    private func normalizedAttachmentRelativePath(
        _ relativePath: String,
        root: URL
    ) -> String? {
        guard !relativePath.isEmpty,
              !relativePath.hasPrefix("/"),
              !relativePath.contains("\0") else {
            return nil
        }
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        guard components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            return nil
        }
        return normalizedAttachmentRelativePath(
            root.appendingPathComponent(relativePath, isDirectory: false).standardizedFileURL,
            root: root
        )
    }

    private func normalizedAttachmentRelativePath(
        _ candidate: URL,
        root: URL
    ) -> String? {
        let rootPath = root.standardizedFileURL.path
        let candidatePath = candidate.standardizedFileURL.path
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        guard candidatePath.hasPrefix(prefix) else { return nil }
        let relativePath = String(candidatePath.dropFirst(prefix.count))
        guard !relativePath.isEmpty else { return nil }
        return relativePath
    }

    private func recoverInterruptedLocked(
        database: OpaquePointer
    ) -> ConversationRecoveryResult {
        var changedCount = 0
        let succeeded = transaction(database: database) {
            let generationQuery = """
                SELECT id, session_id, assistant_message_id, branch_fingerprint, variant_id, skeleton_payload
                FROM generations
                WHERE status IN ('pending', 'generating', 'streaming')
                ORDER BY created_at ASC, id ASC;
                """
            var pendingGenerations: [(
                id: String,
                sessionID: UUID,
                assistantID: UUID,
                branchFingerprint: String?,
                variantID: UUID?,
                skeletonPayload: Data?
            )] = []
            guard let generation = prepare(generationQuery, database: database) else {
                return false
            }
            var stepResult = sqlite3_step(generation)
            while stepResult == SQLITE_ROW {
                guard let generationID = text(from: generation, column: 0),
                      UUID(uuidString: generationID) != nil,
                      let sessionID = text(from: generation, column: 1),
                      let assistantID = text(from: generation, column: 2),
                      let sessionUUID = UUID(uuidString: sessionID),
                      let assistantUUID = UUID(uuidString: assistantID) else {
                    // A row that cannot be identified precisely is not safe to
                    // recover. Roll back the whole recovery transaction rather
                    // than falling through to a broader status update.
                    sqlite3_finalize(generation)
                    return false
                }
                let variantValue = text(from: generation, column: 4)
                if let variantValue, UUID(uuidString: variantValue) == nil {
                    sqlite3_finalize(generation)
                    return false
                }
                pendingGenerations.append(
                    (
                        id: generationID,
                        sessionID: sessionUUID,
                        assistantID: assistantUUID,
                        branchFingerprint: text(from: generation, column: 3),
                        variantID: variantValue.flatMap(UUID.init(uuidString:)),
                        skeletonPayload: blob(from: generation, column: 5)
                    )
                )
                stepResult = sqlite3_step(generation)
            }
            sqlite3_finalize(generation)
            guard stepResult == SQLITE_DONE else {
                // SQLITE_BUSY/SQLITE_ERROR (or any other non-terminal scan
                // result) means the set of generation IDs is incomplete.
                return false
            }

            let now = Date().timeIntervalSince1970
            for pendingGeneration in pendingGenerations {
                let notExecutedSQL = """
                    UPDATE tool_calls SET status = ?, updated_at = ?
                    WHERE generation_id = ? AND status = '\(ToolCallStatus.planned)';
                    """
                guard let notExecuted = prepare(notExecutedSQL, database: database) else {
                    return false
                }
                guard bindText(notExecuted, index: 1, value: ToolCallStatus.notExecuted),
                      bindDouble(notExecuted, index: 2, value: now),
                      bindText(notExecuted, index: 3, value: pendingGeneration.id),
                      sqlite3_step(notExecuted) == SQLITE_DONE else {
                    sqlite3_finalize(notExecuted)
                    return false
                }
                changedCount += Int(sqlite3_changes(database))
                sqlite3_finalize(notExecuted)

                let interruptedSQL = """
                    UPDATE tool_calls SET status = ?, updated_at = ?
                    WHERE generation_id = ? AND status = '\(ToolCallStatus.running)';
                    """
                guard let interrupted = prepare(interruptedSQL, database: database) else {
                    return false
                }
                guard bindText(interrupted, index: 1, value: ToolCallStatus.failed),
                      bindDouble(interrupted, index: 2, value: now),
                      bindText(interrupted, index: 3, value: pendingGeneration.id),
                      sqlite3_step(interrupted) == SQLITE_DONE else {
                    sqlite3_finalize(interrupted)
                    return false
                }
                changedCount += Int(sqlite3_changes(database))
                sqlite3_finalize(interrupted)

                let materialization = materializeStreamChunksLocked(
                    generationID: pendingGeneration.id,
                    sessionID: pendingGeneration.sessionID,
                    assistantID: pendingGeneration.assistantID,
                    branchFingerprint: pendingGeneration.branchFingerprint,
                    variantID: pendingGeneration.variantID,
                    skeletonPayload: pendingGeneration.skeletonPayload,
                    now: now,
                    database: database
                )
                switch materialization {
                case .materialized:
                    guard updateGenerationStatusLocked(
                        generationID: pendingGeneration.id,
                        status: GenerationStatus.interrupted,
                        now: now,
                        database: database
                    ) else { return false }
                    changedCount += 1
                case .conflict, .incomplete:
                    changedCount += 1
                case .failed:
                    return false
                case let .noChunks(preserveSkeleton):
                    guard markEmptyInterruptedLocked(
                        generationID: pendingGeneration.id,
                        sessionID: pendingGeneration.sessionID,
                        assistantID: pendingGeneration.assistantID,
                        skeletonPayload: pendingGeneration.skeletonPayload,
                        clearSkeleton: !preserveSkeleton,
                        now: now,
                        database: database
                    ) else { return false }
                    changedCount += 1
                }
            }
            return true
        }
        guard succeeded else {
            let failureCode = lastSQLiteTransactionFailure?.extendedCode
                ?? sqlite3_extended_errcode(database)
            return .failed(
                conversationLoadFailure(
                    fromExtendedCode: failureCode,
                    fallback: .scanFailed
                )
            )
        }
        return .completed(changedCount: changedCount)
    }

    private func materializeStreamChunksLocked(
        generationID: String,
        sessionID: UUID,
        assistantID: UUID,
        branchFingerprint: String?,
        variantID: UUID?,
        skeletonPayload: Data?,
        now: Double,
        database: OpaquePointer
    ) -> MaterializationOutcome {
        var session: ChatSession?
        switch loadSessionResultLocked(
            id: sessionID,
            database: database,
            recordAttachmentWarnings: false,
            preserveCorruptRows: false
        ) {
        case let .found(loaded):
            session = loaded
        case .notFound:
            if let skeletonPayload,
               let skeleton = tryDecodeSession(skeletonPayload),
               skeleton.id == sessionID {
                session = skeleton
            }
        case .failure:
            return .failed
        }
        guard let session else { return .failed }
        guard let messageIndex = session.messages.firstIndex(where: { $0.id == assistantID }),
              session.messages[messageIndex].role == .assistant,
              session.messages[messageIndex].activeAssistantVariantID == variantID,
              stableGenerationBranchFingerprint(session: session, assistantID: assistantID)
                  == branchFingerprint else {
            guard updateGenerationStatusLocked(
                generationID: generationID,
                status: GenerationStatus.recoveryConflict,
                now: now,
                database: database
            ) else { return .failed }
            return .conflict
        }

        let chunkSQL = """
            SELECT sequence, kind, payload, digest
            FROM stream_chunks
            WHERE generation_id = ?
            ORDER BY sequence ASC, kind ASC;
            """
        guard let statement = prepare(chunkSQL, database: database) else { return .failed }
        guard bindText(statement, index: 1, value: generationID) else {
            sqlite3_finalize(statement)
            return .failed
        }

        var rawTextChunks: [RecoveredStreamChunk] = []
        var rawReasoningChunks: [RecoveredStreamChunk] = []
        var hadInvalidChunk = false
        var stepResult = sqlite3_step(statement)
        while stepResult == SQLITE_ROW {
            let sequence = sqlite3_column_int64(statement, 0)
            guard let kind = text(from: statement, column: 1),
                  let data = blob(from: statement, column: 2),
                  let storedDigest = text(from: statement, column: 3),
                  let payload = String(data: data, encoding: .utf8),
                  Self.sha256(data) == storedDigest else {
                hadInvalidChunk = true
                stepResult = sqlite3_step(statement)
                continue
            }
            let chunk = RecoveredStreamChunk(
                sequence: sequence,
                kind: kind,
                payload: payload
            )
            if kind == "text" || kind == "text_snapshot" {
                rawTextChunks.append(chunk)
            } else if kind == "reasoning" || kind == "reasoning_snapshot" {
                rawReasoningChunks.append(chunk)
            } else {
                hadInvalidChunk = true
            }
            stepResult = sqlite3_step(statement)
        }
        sqlite3_finalize(statement)
        guard stepResult == SQLITE_DONE else { return .failed }

        let textChunks = contiguousChunks(rawTextChunks)
        let reasoningChunks = contiguousChunks(rawReasoningChunks)
        hadInvalidChunk = hadInvalidChunk
            || textChunks.count != rawTextChunks.count
            || reasoningChunks.count != rawReasoningChunks.count

        guard !textChunks.isEmpty || !reasoningChunks.isEmpty else {
            guard updateGenerationStatusLocked(
                generationID: generationID,
                status: hadInvalidChunk
                    ? GenerationStatus.recoveryIncomplete
                    : GenerationStatus.interrupted,
                now: now,
                database: database
            ) else { return .failed }
            return .noChunks(preserveSkeleton: hadInvalidChunk)
        }

        var recoveredSession = session
        var message = recoveredSession.messages[messageIndex]
        let recoveredText = materializedStreamText(textChunks)
        let recoveredReasoning = materializedStreamText(reasoningChunks)
        var hasConflict = false
        if !recoveredText.isEmpty {
            let merged = mergeRecoveredStream(
                existing: message.text,
                recovered: recoveredText,
                containsSnapshot: textChunks.contains { $0.kind == "text_snapshot" }
            )
            message.text = merged.value
            hasConflict = hasConflict || merged.hasConflict
        }
        if !recoveredReasoning.isEmpty {
            let merged = mergeRecoveredStream(
                existing: message.reasoningText,
                recovered: recoveredReasoning,
                containsSnapshot: reasoningChunks.contains { $0.kind == "reasoning_snapshot" }
            )
            message.reasoningText = merged.value
            hasConflict = hasConflict || merged.hasConflict
        }

        message.isStreaming = false
        message.statusText = ""
        message.completedAt = Date(timeIntervalSince1970: now)
        if hasConflict {
            message.errorDescription = "恢复时发现两份互相冲突的流式内容，已保留当前会话内容；原始增量仍保留在本地数据库中。"
        } else if hadInvalidChunk {
            message.errorDescription = "恢复时发现部分流式片段无效，已保留能够验证的内容；其余原始增量仍保留在本地数据库中。"
        } else if message.errorDescription == nil {
            message.errorDescription = "App 上次退出时，本次请求已中断；已保留已生成内容。"
        }
        message.markContentChanged()
        message.saveCurrentAssistantVariant()
        recoveredSession.messages[messageIndex] = message
        guard applyTerminalToolCallStatesLocked(
            generationID: generationID,
            assistantID: assistantID,
            session: &recoveredSession,
            now: now,
            database: database
        ) != nil else {
            return .failed
        }
        let sessionUpdatedAt = max(
            now,
            recoveredSession.updatedAt.timeIntervalSince1970 + Self.sessionTimestampStep
        )
        recoveredSession.updatedAt = Date(timeIntervalSince1970: sessionUpdatedAt)
        recoveredSession.persistenceRevision += 1

        guard updateSessionLocked(
            recoveredSession,
            payload: Data(),
            lightweight: lightweightContext(session: recoveredSession),
            database: database,
            now: sessionUpdatedAt
        ) else {
            return .failed
        }

        if let generationUUID = UUID(uuidString: generationID),
           let branchFingerprint = generationBranchFingerprintLocked(
               generationUUID,
               database: database
           ), !branchFingerprint.isEmpty,
           !upsertLightweightContextLocked(
               sessionID: recoveredSession.id,
               branchFingerprint: branchFingerprint,
               context: lightweightContext(session: recoveredSession),
               now: sessionUpdatedAt,
               database: database
           ) {
            return .failed
        }

        if hasConflict {
            guard updateGenerationStatusLocked(
                generationID: generationID,
                status: GenerationStatus.recoveryConflict,
                now: now,
                database: database
            ) else { return .failed }
            return .conflict
        }
        if hadInvalidChunk {
            guard updateGenerationStatusLocked(
                generationID: generationID,
                status: GenerationStatus.recoveryIncomplete,
                now: now,
                database: database
            ) else { return .failed }
            return .incomplete
        }

        let deleteSQL = "DELETE FROM stream_chunks WHERE generation_id = ?;"
        guard let delete = prepare(deleteSQL, database: database) else { return .failed }
        defer { sqlite3_finalize(delete) }
        guard bindText(delete, index: 1, value: generationID),
              sqlite3_step(delete) == SQLITE_DONE else {
            return .failed
        }
        guard clearGenerationSkeletonLocked(generationID: generationID, database: database) else {
            return .failed
        }
        return .materialized
    }

    private func markEmptyInterruptedLocked(
        generationID: String,
        sessionID: UUID,
        assistantID: UUID,
        skeletonPayload: Data?,
        clearSkeleton: Bool,
        now: Double,
        database: OpaquePointer
    ) -> Bool {
        var session: ChatSession?
        switch loadSessionResultLocked(
            id: sessionID,
            database: database,
            recordAttachmentWarnings: false,
            preserveCorruptRows: false
        ) {
        case let .found(loaded):
            session = loaded
        case .notFound:
            if let skeletonPayload,
               let skeleton = tryDecodeSession(skeletonPayload),
               skeleton.id == sessionID {
                session = skeleton
            }
        case .failure:
            return false
        }
        guard var session,
              let messageIndex = session.messages.firstIndex(where: { $0.id == assistantID }) else {
            return false
        }
        var message = session.messages[messageIndex]
        guard message.isStreaming || (message.text.isEmpty && message.reasoningText.isEmpty) else {
            return false
        }
        message.isStreaming = false
        message.statusText = ""
        message.completedAt = Date(timeIntervalSince1970: now)
        if message.text.isEmpty && message.reasoningText.isEmpty {
            message.errorDescription = "请求已中断，尚未收到可恢复的输出。"
        }
        message.markContentChanged()
        message.saveCurrentAssistantVariant()
        session.messages[messageIndex] = message
        guard applyTerminalToolCallStatesLocked(
            generationID: generationID,
            assistantID: assistantID,
            session: &session,
            now: now,
            database: database
        ) != nil else {
            return false
        }
        let sessionUpdatedAt = max(
            now,
            session.updatedAt.timeIntervalSince1970 + Self.sessionTimestampStep
        )
        session.updatedAt = Date(timeIntervalSince1970: sessionUpdatedAt)
        session.persistenceRevision += 1
        guard updateSessionLocked(
            session,
            payload: Data(),
            lightweight: lightweightContext(session: session),
            database: database,
            now: sessionUpdatedAt
        ) else {
            return false
        }
        if clearSkeleton,
           !clearGenerationSkeletonLocked(generationID: generationID, database: database) {
            return false
        }
        guard updateGenerationStatusLocked(
            generationID: generationID,
            status: GenerationStatus.interrupted,
            now: now,
            database: database
        ) else {
            return false
        }
        return true
    }

    private struct TerminalToolCallState {
        let callID: String
        let name: String
        let status: String
    }

    /// Mirrors the database's terminal tool decision into the conversation
    /// timeline. `planned` means the tool definitely did not enter its
    /// execution window; `running` means an external side effect may have
    /// happened and therefore must never be presented as a confirmed result.
    func applyTerminalToolCallStatesLocked(
        generationID: String,
        assistantID: UUID,
        session: inout ChatSession,
        now: Double,
        database: OpaquePointer
    ) -> Bool? {
        let sql = """
            SELECT call_id, name, status
            FROM tool_calls
            WHERE generation_id = ?
            ORDER BY created_at ASC, id ASC;
            """
        guard let statement = prepare(sql, database: database) else { return nil }
        defer { sqlite3_finalize(statement) }
        guard bindText(statement, index: 1, value: generationID) else { return nil }

        var states: [TerminalToolCallState] = []
        var stepResult = sqlite3_step(statement)
        while stepResult == SQLITE_ROW {
            guard let callID = text(from: statement, column: 0),
                  let name = text(from: statement, column: 1),
                  let storedStatus = text(from: statement, column: 2) else {
                return nil
            }
            let terminalStatus: String?
            switch storedStatus {
            case ToolCallStatus.planned, ToolCallStatus.notExecuted:
                terminalStatus = ToolCallStatus.notExecuted
            case ToolCallStatus.running:
                terminalStatus = ToolCallStatus.failed
            default:
                terminalStatus = nil
            }
            if let terminalStatus {
                states.append(
                    TerminalToolCallState(
                        callID: callID,
                        name: name,
                        status: terminalStatus
                    )
                )
            }
            stepResult = sqlite3_step(statement)
        }
        guard stepResult == SQLITE_DONE else { return nil }
        guard !states.isEmpty else { return false }
        guard let messageIndex = session.messages.firstIndex(where: {
            $0.id == assistantID && $0.role == .assistant
        }) else {
            return nil
        }

        var changed = false
        var message = session.messages[messageIndex]
        let completedAt = Date(timeIntervalSince1970: now)
        for state in states {
            let processStatus: AssistantProcessStatus = state.status == ToolCallStatus.notExecuted
                ? .notExecuted
                : .failed
            let processText = state.status == ToolCallStatus.notExecuted
                ? "\(state.name)未执行"
                : "\(state.name)失败"
            if let segmentIndex = message.processSegments.lastIndex(where: {
                $0.kind == .toolActivity && $0.toolCallID == state.callID
            }) {
                if message.processSegments[segmentIndex].status != processStatus
                    || message.processSegments[segmentIndex].text != processText
                    || message.processSegments[segmentIndex].completedAt == nil {
                    message.processSegments[segmentIndex].status = processStatus
                    message.processSegments[segmentIndex].text = processText
                    message.processSegments[segmentIndex].completedAt = completedAt
                    changed = true
                }
            } else {
                message.processSegments.append(
                    AssistantProcessSegment(
                        kind: .toolActivity,
                        text: processText,
                        toolCallID: state.callID,
                        toolName: state.name,
                        status: processStatus,
                        createdAt: completedAt,
                        completedAt: completedAt,
                        // 第 66 条：算在这条回答最后记的那一轮里（被打断的就是那一轮）。
                        batchIndex: message.processSegments.compactMap(\.batchIndex).max()
                    )
                )
                changed = true
            }

            let interactionStatus: ToolInteractionStatus = state.status == ToolCallStatus.notExecuted
                ? .notExecuted
                : .failed
            let summary = state.status == ToolCallStatus.notExecuted
                ? "工具未执行。"
                : "工具执行失败。"
            for interactionIndex in session.toolInteractions.indices
                where session.toolInteractions[interactionIndex].callID == state.callID
                    && session.toolInteractions[interactionIndex].assistantMessageID == assistantID {
                if session.toolInteractions[interactionIndex].status != interactionStatus
                    || session.toolInteractions[interactionIndex].appSummary != summary
                    || session.toolInteractions[interactionIndex].completedAt == nil {
                    session.toolInteractions[interactionIndex].status = interactionStatus
                    session.toolInteractions[interactionIndex].appSummary = summary
                    session.toolInteractions[interactionIndex].completedAt = completedAt
                    changed = true
                }
            }
        }

        if changed {
            message.markContentChanged()
            message.saveCurrentAssistantVariant()
            session.messages[messageIndex] = message
        }
        return changed
    }

    private func contiguousChunks(_ chunks: [RecoveredStreamChunk]) -> [RecoveredStreamChunk] {
        let ordered = chunks.sorted {
            if $0.sequence != $1.sequence { return $0.sequence < $1.sequence }
            let lhsSnapshot = $0.kind.hasSuffix("_snapshot")
            let rhsSnapshot = $1.kind.hasSuffix("_snapshot")
            return lhsSnapshot && !rhsSnapshot
        }
        var expected: Int64 = 0
        var lastAcceptedSequence: Int64?
        var result: [RecoveredStreamChunk] = []
        for chunk in ordered {
            if chunk.sequence == expected {
                result.append(chunk)
                lastAcceptedSequence = chunk.sequence
                expected += 1
            } else if chunk.sequence == lastAcceptedSequence {
                // A digest-conflict recovery snapshot can share its sequence
                // with the next normal delta. Snapshots sort first, so the
                // materializer replaces the prefix and then appends that delta.
                result.append(chunk)
            } else {
                break
            }
        }
        return result
    }

    private func materializedStreamText(_ chunks: [RecoveredStreamChunk]) -> String {
        chunks
            .sorted {
                if $0.sequence != $1.sequence {
                    return $0.sequence < $1.sequence
                }
                let lhsIsSnapshot = $0.kind.hasSuffix("_snapshot")
                let rhsIsSnapshot = $1.kind.hasSuffix("_snapshot")
                return lhsIsSnapshot && !rhsIsSnapshot
            }
            .reduce(into: "") { text, chunk in
                if chunk.kind.hasSuffix("_snapshot") {
                    text = chunk.payload
                } else {
                    text += chunk.payload
                }
            }
    }

    private func mergeRecoveredStream(
        existing: String,
        recovered: String,
        containsSnapshot: Bool
    ) -> RecoveredMerge {
        guard !existing.isEmpty else {
            return RecoveredMerge(value: recovered, hasConflict: false)
        }
        guard !recovered.isEmpty else {
            return RecoveredMerge(value: existing, hasConflict: false)
        }
        if existing == recovered {
            return RecoveredMerge(value: existing, hasConflict: false)
        }
        if recovered.hasPrefix(existing) {
            return RecoveredMerge(value: recovered, hasConflict: false)
        }
        if existing.hasPrefix(recovered) {
            return RecoveredMerge(value: existing, hasConflict: false)
        }
        // A snapshot is authoritative only when it is compatible with the
        // existing prefix.  For unrelated text keep the existing visible
        // content and retain all chunks; the generation is marked as a
        // recovery conflict instead of silently choosing one side.
        _ = containsSnapshot
        return RecoveredMerge(value: existing, hasConflict: true)
    }

}

private struct RecoveredStreamChunk {
    let sequence: Int64
    let kind: String
    let payload: String
}

private struct RecoveredMerge {
    let value: String
    let hasConflict: Bool
}
