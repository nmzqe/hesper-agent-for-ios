// 数据库恢复：启动时的检查和诊断、从流式草稿和快照恢复没存完的回答（第 207 条第二轮从 ConversationDatabase.swift 原样搬来）。

import Foundation
import SQLite3
import OSLog

extension ConversationDatabase {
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

    func committedSessionAsync(id: UUID, shadowLabel: String) async -> ChatSession? {
        await asyncOnQueue { self.committedSession(id: id, shadowLabel: shadowLabel) }
    }

    /// 第 249 条②：存完读回（见 `committedSessionLocked`）。`shadowLabel` 只给开发版影子实验记录用。
    func committedSession(id: UUID, shadowLabel: String) -> ChatSession? {
        syncOnQueue {
            guard ready, let database else { return nil }
            #if DEBUG
            let started = DispatchTime.now().uptimeNanoseconds
            #endif
            let result = self.committedSessionLocked(id: id, database: database)
            #if DEBUG
            // 影子：在同一个队列块里再整段读一遍比，中间插不进别的写。旧 = 整段读一次；新 = 上面这次（含挂附件）。
            if PersistenceShadow.isEnabled {
                let newNanos = DispatchTime.now().uptimeNanoseconds - started
                let readStarted = DispatchTime.now().uptimeNanoseconds
                let full = self.loadSessionLocked(id: id, database: database)
                let readNanos = DispatchTime.now().uptimeNanoseconds - readStarted
                PersistenceShadow.record(shadowLabel, fastHit: result.cached, mismatch: result.session != full,
                                         oldNanos: readNanos, newNanos: newNanos,
                                         detail: result.session.flatMap { fast in full.map { PersistenceShadow.difference(fast, $0) } }
                                            ?? "一边为空：新 \(result.session == nil ? "空" : "有")，整段读 \(full == nil ? "空" : "有")")
            }
            #endif
            return result.session
        }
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

}

extension ConversationDatabase {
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

    func normalizedAttachmentRelativePath(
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

    func normalizedAttachmentRelativePath(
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

                // 第 336 条：每条生成的收尾单独一个保存点。某一条收不了尾（回复和生成记录对不上之类），只撤回这一条自己的改动、
                // 把它标成恢复冲突，别的照常收尾、App 照常打开，什么都不删；连这个标记都写不进去（库本身有问题）才照旧整个失败。
                // 回复还挂着"正在生成"、工具还挂着"在跑"的，开 App 时 `recoverInterruptedMessagesOnLaunch` 照样收掉。
                guard execute("SAVEPOINT recover_generation;", database: database) else { return false }
                if recoverPendingGenerationLocked(
                    generationID: pendingGeneration.id,
                    sessionID: pendingGeneration.sessionID,
                    assistantID: pendingGeneration.assistantID,
                    branchFingerprint: pendingGeneration.branchFingerprint,
                    variantID: pendingGeneration.variantID,
                    skeletonPayload: pendingGeneration.skeletonPayload,
                    now: now,
                    database: database
                ) {
                    guard execute("RELEASE SAVEPOINT recover_generation;", database: database) else { return false }
                } else {
                    guard execute("ROLLBACK TO SAVEPOINT recover_generation;", database: database),
                          execute("RELEASE SAVEPOINT recover_generation;", database: database),
                          updateGenerationStatusLocked(
                              generationID: pendingGeneration.id,
                              status: GenerationStatus.recoveryConflict,
                              now: now,
                              database: database
                          ) else { return false }
                    Self.logger.error("开 App 收尾：有一条生成收不了尾，只把它标成恢复冲突，别的照常")
                    #if DEBUG
                    regressionRecoveryConflictCount += 1
                    #endif
                }
                changedCount += 1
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

    /// 第 336 条：一条没收尾的生成的收尾（原来写在 `recoverInterruptedLocked` 的循环里，原样搬出来好单独放进保存点）。
    /// 返回 false：这一条收不了尾（调用方撤回它自己的改动、只标它）。
    private func recoverPendingGenerationLocked(
        generationID: String,
        sessionID: UUID,
        assistantID: UUID,
        branchFingerprint: String?,
        variantID: UUID?,
        skeletonPayload: Data?,
        now: Double,
        database: OpaquePointer
    ) -> Bool {
        switch materializeStreamChunksLocked(
            generationID: generationID,
            sessionID: sessionID,
            assistantID: assistantID,
            branchFingerprint: branchFingerprint,
            variantID: variantID,
            skeletonPayload: skeletonPayload,
            now: now,
            database: database
        ) {
        case .materialized:
            return updateGenerationStatusLocked(
                generationID: generationID,
                status: GenerationStatus.interrupted,
                now: now,
                database: database
            )
        case .conflict, .incomplete:
            return true
        case .failed:
            return false
        case let .noChunks(preserveSkeleton):
            return markEmptyInterruptedLocked(
                generationID: generationID,
                sessionID: sessionID,
                assistantID: assistantID,
                skeletonPayload: skeletonPayload,
                clearSkeleton: !preserveSkeleton,
                now: now,
                database: database
            )
        }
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
            #if DEBUG
            // 第 249 条⑤：恢复时对话那行读不到、要靠生成记录里的底稿——记一次，看这份底稿到底有没有被用上。
            PersistenceShadow.record("skeletonUsed", fastHit: skeletonPayload != nil, mismatch: false)
            #endif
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
            #if DEBUG
            // 第 249 条⑤：恢复时对话那行读不到、要靠生成记录里的底稿——记一次，看这份底稿到底有没有被用上。
            PersistenceShadow.record("skeletonUsed", fastHit: skeletonPayload != nil, mismatch: false)
            #endif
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
        // 第 336 条（12-14 真机：开 App 卡在"本地会话暂时无法读取"）：原来这里要求回复"正在生成或还是空的"，否则返回失败、
        // 整个收尾回滚、开 App 判读库失败。点过中断卡片上的重试/继续，库里把这次生成改回了正在生成，回复本身没再标成正在生成
        // （已经结束、带着上次收尾的说明和内容）——跑的中途又被关掉就走到这里。照常收尾：内容和原来的说明留着，
        // 正在跑的工具标失败（下面），生成记录标中断。
        let wasStreaming = message.isStreaming
        message.isStreaming = false
        message.statusText = ""
        if wasStreaming || message.completedAt == nil {
            message.completedAt = Date(timeIntervalSince1970: now)
        }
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
