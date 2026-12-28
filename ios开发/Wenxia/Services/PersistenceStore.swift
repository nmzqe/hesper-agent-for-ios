import Foundation

struct ConversationRepositorySaveResult {
    var succeeded: Bool
    var warningMessage: String?
    var failedSessionIDs: Set<UUID>
    var persistedSession: ChatSession?

    init(
        succeeded: Bool,
        warningMessage: String? = nil,
        failedSessionIDs: Set<UUID> = [],
        persistedSession: ChatSession? = nil
    ) {
        self.succeeded = succeeded
        self.warningMessage = warningMessage
        self.failedSessionIDs = failedSessionIDs
        self.persistedSession = persistedSession
    }
}

struct ConversationLaunchSnapshot: Sendable {
    let sessions: [ChatSession]
    let interruptedToolRecoveries: [ConversationDatabase.DurableToolBatchCheckpoint]
}

enum ConversationLaunchLoadResult: Sendable {
    case success(ConversationLaunchSnapshot)
    case failure(ConversationDatabase.ConversationLoadFailure)
}

@MainActor
final class PersistenceStore {
    static let shared = PersistenceStore()

    private let selectedSessionIDKey = "wenxia.selectedSessionID.v6.conversationsV4"
    private let lastRequestConversationSettingsKey = "wenxia.lastRequestConversationSettings.v1"
    private let composerDraftsKey = "wenxia.composerDrafts.v1"
    /// 第 225 条：没填完的模型配置草稿（API Key 不在这里，在 Keychain）。
    private let configurationDraftsKey = "wenxia.configurationDrafts.v1"
    private let conversationDatabase = ConversationDatabase.shared
    private let providerSettingsRepository = ProviderSettingsFileRepository()
    private let keychain = KeychainStore.shared
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private var didPrepareProviderSettings = false
    private var providerSettingsRepositoryIsReady = false
    private var providerSettingsPreparationFailureMessage: String?
    private var cachedSettings = AppSettings.defaults
    private var cachedFavoriteFolders = [FavoriteFolder(name: "默认收藏夹")]
    private var cachedParameterSupport = ModelParameterSupport()
    private var pendingConversationStorageWarnings: [String] = []
    private var pendingProviderStorageWarnings: [String] = []
    private var didRecoverConversationDatabase = false
    #if DEBUG
    /// 第 90 条回归用：收藏、设置、参数表一共写了几次（开 App 不该写）。
    private(set) var debugAppSettingsWriteCount = 0
    #endif
    var onConversationStorageWarning: ((String) -> Void)?
    var onProviderStorageWarning: ((String) -> Void)?

    private init() {
        encoder.dateEncodingStrategy = .iso8601
        decoder.dateDecodingStrategy = .iso8601
    }

    /// 开 App 读对话：读一遍、修复中断的回答（第 90 条，步骤见 `ConversationDatabase.loadLaunch`）。
    func loadConversationLaunch() -> ConversationLaunchLoadResult {
        finishConversationLaunchLoad(
            conversationDatabase.loadLaunch(recoverInterrupted: !didRecoverConversationDatabase)
        )
    }

    func loadConversationLaunchAsync() async -> ConversationLaunchLoadResult {
        finishConversationLaunchLoad(
            await conversationDatabase.loadLaunchAsync(recoverInterrupted: !didRecoverConversationDatabase)
        )
    }

    private func finishConversationLaunchLoad(
        _ load: (result: ConversationLaunchLoadResult, recovered: Bool)
    ) -> ConversationLaunchLoadResult {
        if load.recovered {
            didRecoverConversationDatabase = true
        }
        if case .success = load.result {
            captureConversationStorageWarning()
        }
        return load.result
    }

    /// 孤儿附件文件的清理：界面出来以后再做（第 90 条）。等 2 秒是为了让开 App 那几帧要用数据库时不排在清理后面。
    func runDeferredConversationMaintenance() {
        Task {
            try? await Task.sleep(for: .seconds(2))
            await conversationDatabase.runDeferredMaintenanceAsync()
        }
    }

    func retryConversationDatabaseAndLoadAsync() async
        -> ConversationLaunchLoadResult {
        if let failure = await conversationDatabase.retryOpenAndPrepareAsync() {
            return .failure(failure)
        }
        return await loadConversationLaunchAsync()
    }

    func saveSessions(_ sessions: [ChatSession]) -> ConversationRepositorySaveResult {
        let succeeded = conversationDatabase.saveSessions(sessions)
        return ConversationRepositorySaveResult(
            succeeded: succeeded,
            warningMessage: captureConversationStorageWarning()
        )
    }

    @discardableResult
    func saveSession(_ session: ChatSession) -> ConversationRepositorySaveResult {
        let succeeded = conversationDatabase.saveSession(session)
        let warning = captureConversationStorageWarning()
        return ConversationRepositorySaveResult(
            succeeded: succeeded,
            warningMessage: warning,
            failedSessionIDs: succeeded ? [] : [session.id],
            persistedSession: succeeded
                ? conversationDatabase.committedSession(id: session.id, shadowLabel: "readBackSave")
                : nil
        )
    }

    @discardableResult
    func restoreSessionSnapshot(_ session: ChatSession) -> ChatSession? {
        conversationDatabase.restoreSessionSnapshot(session)
    }

    func saveSessionAsync(_ session: ChatSession) async -> ConversationRepositorySaveResult {
        let succeeded = await conversationDatabase.saveSessionAsync(session)
        let warning = captureConversationStorageWarning()
        return ConversationRepositorySaveResult(
            succeeded: succeeded,
            warningMessage: warning,
            failedSessionIDs: succeeded ? [] : [session.id],
            persistedSession: succeeded
                ? await conversationDatabase.committedSessionAsync(id: session.id, shadowLabel: "readBackSave")
                : nil
        )
    }

    func loadSession(id: UUID) -> ChatSession? {
        let session = conversationDatabase.loadSession(id: id)
        captureConversationStorageWarning()
        return session
    }

    func loadSessionAsync(id: UUID) async -> ChatSession? {
        let session = await conversationDatabase.loadSessionAsync(id: id)
        captureConversationStorageWarning()
        return session
    }

    /// 第 249 条②：存完读回，库里没再变过就用刚写进库的那份（见 `ConversationDatabase.committedSessionLocked`）。
    /// `shadowLabel` 只给开发版影子实验记录用。
    func committedSessionAsync(id: UUID, shadowLabel: String) async -> ChatSession? {
        let session = await conversationDatabase.committedSessionAsync(id: id, shadowLabel: shadowLabel)
        captureConversationStorageWarning()
        return session
    }

    @discardableResult
    func saveSessionOrder(
        orderedSessionIDs: [UUID],
        deletedSessionIDs: Set<UUID>
    ) -> ConversationRepositorySaveResult {
        let succeeded = conversationDatabase.saveSessionOrder(
            orderedSessionIDs: orderedSessionIDs,
            deletedSessionIDs: deletedSessionIDs
        )
        return ConversationRepositorySaveResult(succeeded: succeeded)
    }

    func saveSessionOrderAsync(
        orderedSessionIDs: [UUID],
        deletedSessionIDs: Set<UUID>
    ) async -> ConversationRepositorySaveResult {
        let succeeded = await conversationDatabase.saveSessionOrderAsync(
            orderedSessionIDs: orderedSessionIDs,
            deletedSessionIDs: deletedSessionIDs
        )
        return ConversationRepositorySaveResult(succeeded: succeeded)
    }

    func consumeConversationRecoveryWarningMessage() -> String? {
        guard !pendingConversationStorageWarnings.isEmpty else { return nil }
        defer { pendingConversationStorageWarnings.removeAll() }
        return pendingConversationStorageWarnings.joined(separator: "\n\n")
    }

    func beginGeneration(
        sessionID: UUID,
        assistantID: UUID,
        branchFingerprint: String? = nil,
        variantID: UUID? = nil,
        session: ChatSession? = nil
    ) -> UUID? {
        let generationID = conversationDatabase.beginGeneration(
            sessionID: sessionID,
            assistantID: assistantID,
            branchFingerprint: branchFingerprint,
            variantID: variantID,
            session: session
        )
        captureConversationStorageWarning()
        return generationID
    }

    func beginGenerationAsync(
        sessionID: UUID,
        assistantID: UUID,
        branchFingerprint: String? = nil,
        variantID: UUID? = nil,
        session: ChatSession? = nil
    ) async -> ConversationDatabase.GenerationStartResult {
        let result = await conversationDatabase.beginGenerationAsync(
            sessionID: sessionID,
            assistantID: assistantID,
            branchFingerprint: branchFingerprint,
            variantID: variantID,
            session: session
        )
        captureConversationStorageWarning()
        return result
    }

    func appendStreamDelta(
        generationID: UUID,
        kind: String,
        payload: String,
        sequence: Int64,
        conflictSnapshotPayload: String? = nil
    ) -> Bool {
        conversationDatabase.appendStreamDelta(
            generationID: generationID,
            kind: kind,
            payload: payload,
            sequence: sequence,
            conflictSnapshotPayload: conflictSnapshotPayload
        )
    }

    func appendStreamDeltaAsync(
        generationID: UUID,
        kind: String,
        payload: String,
        sequence: Int64,
        conflictSnapshotPayload: String? = nil
    ) async -> ConversationDatabase.StreamDeltaResult {
        await conversationDatabase.appendStreamDeltaAsync(
            generationID: generationID,
            kind: kind,
            payload: payload,
            sequence: sequence,
            conflictSnapshotPayload: conflictSnapshotPayload
        )
    }

    func finishGeneration(
        _ generationID: UUID,
        session: ChatSession,
        status: String = ConversationDatabase.GenerationStatus.finished
    ) -> Bool {
        let succeeded = conversationDatabase.finishGeneration(
            generationID,
            session: session,
            status: status
        )
        captureConversationStorageWarning()
        return succeeded
    }

    func finishGenerationAsync(
        _ generationID: UUID,
        session: ChatSession,
        status: String = ConversationDatabase.GenerationStatus.finished
    ) async -> Bool {
        let succeeded = await conversationDatabase.finishGenerationAsync(
            generationID,
            session: session,
            status: status
        )
        captureConversationStorageWarning()
        return succeeded
    }

    func recordToolStarted(
        generationID: UUID,
        callID: String,
        name: String,
        arguments: String
    ) -> ConversationDatabase.ToolStartDecision {
        conversationDatabase.recordToolStarted(
            generationID: generationID,
            callID: callID,
            name: name,
            arguments: arguments
        )
    }

    func recordToolStartedAsync(
        generationID: UUID,
        callID: String,
        name: String,
        arguments: String
    ) async -> ConversationDatabase.ToolStartDecision {
        await conversationDatabase.recordToolStartedAsync(
            generationID: generationID,
            callID: callID,
            name: name,
            arguments: arguments
        )
    }

    func recordToolPlannedAsync(
        generationID: UUID,
        callID: String,
        name: String,
        arguments: String
    ) async -> Bool {
        await conversationDatabase.recordToolPlannedAsync(
            generationID: generationID,
            callID: callID,
            name: name,
            arguments: arguments
        )
    }

    func recordToolNotExecutedAsync(
        generationID: UUID,
        callID: String,
        result: String? = nil
    ) async -> Bool {
        await conversationDatabase.recordToolNotExecutedAsync(
            generationID: generationID,
            callID: callID,
            result: result
        )
    }

    func recordToolFinished(
        generationID: UUID,
        callID: String,
        status: String,
        result: String?
    ) -> Bool {
        conversationDatabase.recordToolFinished(
            generationID: generationID,
            callID: callID,
            status: status,
            result: result
        )
    }

    func recordToolFinishedAsync(
        generationID: UUID,
        callID: String,
        status: String,
        result: String?
    ) async -> Bool {
        await conversationDatabase.recordToolFinishedAsync(
            generationID: generationID,
            callID: callID,
            status: status,
            result: result
        )
    }

    func registerToolBatchCheckpoint(
        _ checkpoint: ConversationDatabase.DurableToolBatchCheckpoint
    ) -> Bool {
        conversationDatabase.registerToolBatchCheckpoint(checkpoint)
    }

    func loadInterruptedToolRecoveries()
        -> ConversationDatabase.InterruptedToolRecoveriesLoadResult {
        conversationDatabase.loadInterruptedToolRecoveries()
    }

    func claimInterruptedToolRecovery(
        generationID: UUID,
        sessionID: UUID,
        assistantID: UUID,
        assistantVariantID: UUID?,
        branchFingerprint: String?,
        mode: ConversationDatabase.InterruptedToolRecoveryMode = .retry
    ) -> ConversationDatabase.DurableToolBatchCheckpoint? {
        conversationDatabase.claimInterruptedToolRecovery(
            generationID: generationID,
            sessionID: sessionID,
            assistantID: assistantID,
            assistantVariantID: assistantVariantID,
            branchFingerprint: branchFingerprint,
            mode: mode
        )
    }

    @discardableResult
    func releaseInterruptedToolRecovery(generationID: UUID) -> Bool {
        conversationDatabase.releaseInterruptedToolRecovery(generationID: generationID)
    }

    @discardableResult
    func skipInterruptedToolRecovery(
        generationID: UUID,
        sessionID: UUID,
        assistantID: UUID,
        assistantVariantID: UUID?,
        branchFingerprint: String?
    ) -> Bool {
        conversationDatabase.skipInterruptedToolRecovery(
            generationID: generationID,
            sessionID: sessionID,
            assistantID: assistantID,
            assistantVariantID: assistantVariantID,
            branchFingerprint: branchFingerprint
        )
    }

    @discardableResult
    func recordToolBatchResult(
        generationID: UUID,
        result: ToolResult,
        status: String
    ) -> Bool {
        conversationDatabase.recordToolBatchResult(
            generationID: generationID,
            result: result,
            status: status
        )
    }

    func registerToolBatchCheckpointAsync(
        _ checkpoint: ConversationDatabase.DurableToolBatchCheckpoint
    ) async -> Bool {
        await conversationDatabase.asyncRegisterToolBatchCheckpoint(checkpoint)
    }

    func loadInterruptedToolRecoveriesAsync() async
        -> ConversationDatabase.InterruptedToolRecoveriesLoadResult {
        await conversationDatabase.asyncLoadInterruptedToolRecoveries()
    }

    func claimInterruptedToolRecoveryAsync(
        generationID: UUID,
        sessionID: UUID,
        assistantID: UUID,
        assistantVariantID: UUID?,
        branchFingerprint: String?,
        mode: ConversationDatabase.InterruptedToolRecoveryMode
    ) async -> ConversationDatabase.DurableToolBatchCheckpoint? {
        await conversationDatabase.asyncClaimInterruptedToolRecovery(
            generationID: generationID,
            sessionID: sessionID,
            assistantID: assistantID,
            assistantVariantID: assistantVariantID,
            branchFingerprint: branchFingerprint,
            mode: mode
        )
    }

    func releaseInterruptedToolRecoveryAsync(generationID: UUID) async -> Bool {
        await conversationDatabase.asyncReleaseInterruptedToolRecovery(
            generationID: generationID
        )
    }

    func skipInterruptedToolRecoveryAsync(
        generationID: UUID,
        sessionID: UUID,
        assistantID: UUID,
        assistantVariantID: UUID?,
        branchFingerprint: String?
    ) async -> Bool {
        await conversationDatabase.asyncSkipInterruptedToolRecovery(
            generationID: generationID,
            sessionID: sessionID,
            assistantID: assistantID,
            assistantVariantID: assistantVariantID,
            branchFingerprint: branchFingerprint
        )
    }

    func recordToolBatchResultAsync(
        generationID: UUID,
        result: ToolResult,
        status: String
    ) async -> Bool {
        await conversationDatabase.asyncRecordToolBatchResult(
            generationID: generationID,
            result: result,
            status: status
        )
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
    ) async -> ConversationRepositorySaveResult {
        let succeeded = await conversationDatabase.finishToolAndSessionAsync(
            generationID: generationID,
            callID: callID,
            status: status,
            result: result,
            session: session,
            memoryMutation: memoryMutation,
            checkpointResult: checkpointResult,
            allowExistingTerminal: allowExistingTerminal
        )
        let warning = captureConversationStorageWarning()
        return ConversationRepositorySaveResult(
            succeeded: succeeded,
            warningMessage: warning,
            failedSessionIDs: succeeded ? [] : [session.id],
            persistedSession: succeeded
                ? await conversationDatabase.committedSessionAsync(id: session.id, shadowLabel: "readBackTool")
                : nil
        )
    }

    func terminalGenerationMatchesSessionAsync(
        generationID: UUID,
        sessionID: UUID,
        assistantID: UUID,
        status: String,
        session: ChatSession
    ) async -> Bool {
        await conversationDatabase.terminalGenerationMatchesSessionAsync(
            generationID: generationID,
            sessionID: sessionID,
            assistantID: assistantID,
            status: status,
            session: session
        )
    }

    func loadFavoriteFolders() -> [FavoriteFolder] {
        prepareProviderSettingsIfNeeded()
        return FavoriteFolder.withDefaultFavorite(cachedFavoriteFolders)
    }

    @discardableResult
    func saveFavoriteFolders(_ folders: [FavoriteFolder]) -> String? {
        #if DEBUG
        debugAppSettingsWriteCount += 1
        #endif
        prepareProviderSettingsIfNeeded()
        guard providerSettingsRepositoryIsReady else {
            return reportProviderStorageWarning(
                providerSettingsPreparationFailureMessage
                    ?? "本地收藏夹仓库尚未准备完成，本次修改只保留在当前运行中。"
            )
        }
        cachedFavoriteFolders = folders
        let result = providerSettingsRepository.saveFavoriteFolders(folders)
        return reportProviderStorageWarning(result.warningMessage)
    }

    func loadSettings() -> AppSettings {
        prepareProviderSettingsIfNeeded()
        return cachedSettings
    }

    @discardableResult
    func saveSettings(_ settings: AppSettings) -> ProviderSettingsRepositorySaveResult {
        #if DEBUG
        debugAppSettingsWriteCount += 1
        #endif
        prepareProviderSettingsIfNeeded()
        guard providerSettingsRepositoryIsReady else {
            let warning = providerSettingsPreparationFailureMessage
                ?? "本地供应商设置仓库尚未准备完成，本次修改未生效。"
            reportProviderStorageWarning(warning)
            return ProviderSettingsRepositorySaveResult(
                succeeded: false,
                warningMessage: warning
            )
        }
        let result = providerSettingsRepository.saveSettings(settings)
        if result.succeeded {
            cachedSettings = settings
        }
        reportProviderStorageWarning(result.warningMessage)
        return result
    }

    @discardableResult
    func saveModelConfiguration(
        _ configuration: APIConfiguration
    ) -> ProviderSettingsRepositorySaveResult {
        prepareProviderSettingsIfNeeded()
        guard providerSettingsRepositoryIsReady else {
            let warning = providerSettingsPreparationFailureMessage
                ?? "本地供应商设置仓库尚未准备完成，当前模型配置修改未生效。"
            reportProviderStorageWarning(warning)
            return ProviderSettingsRepositorySaveResult(
                succeeded: false,
                warningMessage: warning
            )
        }

        let result = providerSettingsRepository.saveModelConfiguration(configuration)
        if result.succeeded,
           let index = cachedSettings.configurations.firstIndex(where: { $0.id == configuration.id }),
           let stored = providerSettingsRepository.configuration(
               providerID: configuration.id,
               model: cachedSettings.configurations[index].model
           ) {
            cachedSettings.configurations[index] = stored
        }
        reportProviderStorageWarning(result.warningMessage)
        return result
    }

    func configuration(providerID: UUID, model: String) -> APIConfiguration? {
        prepareProviderSettingsIfNeeded()
        return providerSettingsRepository.configuration(providerID: providerID, model: model)
    }

    func loadSelectedSessionID() -> UUID? {
        guard let rawValue = UserDefaults.standard.string(forKey: selectedSessionIDKey) else {
            return nil
        }
        return UUID(uuidString: rawValue)
    }

    @discardableResult
    func saveSelectedSessionID(_ id: UUID?) -> Bool {
        if let id {
            UserDefaults.standard.set(id.uuidString, forKey: selectedSessionIDKey)
        } else {
            UserDefaults.standard.removeObject(forKey: selectedSessionIDKey)
        }
        return loadSelectedSessionID() == id
    }

    func loadLastRequestConversationSettings() -> ConversationSettings? {
        guard let data = UserDefaults.standard.data(forKey: lastRequestConversationSettingsKey) else {
            return nil
        }
        return try? decoder.decode(ConversationSettings.self, from: data)
    }

    func saveLastRequestConversationSettings(_ settings: ConversationSettings) {
        guard let data = try? encoder.encode(settings) else {
            return
        }
        UserDefaults.standard.set(data, forKey: lastRequestConversationSettingsKey)
    }

    /// 每个对话输入框里没发出去的字（第 73 条）：对话 id → 文字。
    func loadComposerDrafts() -> [UUID: String] {
        guard let stored = UserDefaults.standard.dictionary(forKey: composerDraftsKey) as? [String: String] else {
            return [:]
        }
        var drafts: [UUID: String] = [:]
        for (key, text) in stored {
            if let id = UUID(uuidString: key), !text.isEmpty {
                drafts[id] = text
            }
        }
        return drafts
    }

    func saveComposerDrafts(_ drafts: [UUID: String]) {
        if drafts.isEmpty {
            UserDefaults.standard.removeObject(forKey: composerDraftsKey)
        } else {
            UserDefaults.standard.set(
                Dictionary(uniqueKeysWithValues: drafts.map { ($0.key.uuidString, $0.value) }),
                forKey: composerDraftsKey
            )
        }
    }

    func loadConfigurationDrafts() -> [APIConfiguration] {
        guard let data = UserDefaults.standard.data(forKey: configurationDraftsKey),
              let drafts = try? decoder.decode([APIConfiguration].self, from: data) else {
            return []
        }
        return drafts
    }

    func saveConfigurationDrafts(_ drafts: [APIConfiguration]) {
        if drafts.isEmpty {
            UserDefaults.standard.removeObject(forKey: configurationDraftsKey)
        } else if let data = try? encoder.encode(drafts) {
            UserDefaults.standard.set(data, forKey: configurationDraftsKey)
        }
    }

    func loadParameterSupport() -> ModelParameterSupport {
        prepareProviderSettingsIfNeeded()
        return cachedParameterSupport
    }

    /// `onlyModel`：第 284 条，只改了一个模型时只存它的能力文件（见 `ProviderSettingsFileRepository.saveParameterSupport`）。
    @discardableResult
    func saveParameterSupport(_ support: ModelParameterSupport, onlyModel: ModelKey? = nil) -> String? {
        #if DEBUG
        debugAppSettingsWriteCount += 1
        #endif
        prepareProviderSettingsIfNeeded()
        guard providerSettingsRepositoryIsReady else {
            cachedParameterSupport = support
            return reportProviderStorageWarning(
                providerSettingsPreparationFailureMessage
                    ?? "模型能力仓库尚未准备完成，本次结果没有写入磁盘。"
            )
        }
        cachedParameterSupport = support
        let result = providerSettingsRepository.saveParameterSupport(support, onlyModel: onlyModel)
        return reportProviderStorageWarning(result.warningMessage)
    }

    func consumeProviderStorageWarningMessage() -> String? {
        guard !pendingProviderStorageWarnings.isEmpty else {
            return nil
        }
        defer { pendingProviderStorageWarnings.removeAll() }
        return pendingProviderStorageWarnings.joined(separator: "\n\n")
    }

    private func prepareProviderSettingsIfNeeded() {
        guard !didPrepareProviderSettings else {
            return
        }
        didPrepareProviderSettings = true

        switch probeProviderSettingsRepository() {
        case .containsData:
            providerSettingsRepository.markRepositoryEstablished()
            switch providerSettingsRepository.loadSnapshot() {
            case let .success(snapshot):
                apply(snapshot)
                providerSettingsRepositoryIsReady = true
                providerSettingsPreparationFailureMessage = nil
                reportProviderStorageWarning(snapshot.warningMessage)
            case .temporarilyUnavailable:
                markProviderSettingsTemporarilyUnavailable()
            }
        case .empty:
            let canClearLegacyAPIKeys = providerSettingsRepository
                .emptyRepositoryCanClearLegacyAPIKeys()
            if initializeProviderSettingsRepository(),
               providerSettingsRepository.markRepositoryEstablished(),
               canClearLegacyAPIKeys {
                keychain.deleteAllAPIKeys()
            }
        case .temporarilyUnavailable:
            markProviderSettingsTemporarilyUnavailable()
        case .structurallyDamaged:
            guard providerSettingsRepository.archiveStructurallyDamagedRepository() else {
                providerSettingsRepositoryIsReady = false
                let warning = "本地设置文件结构已损坏，原配置无法恢复。请重新安装 App 后重新配置。"
                providerSettingsPreparationFailureMessage = warning
                reportProviderStorageWarning(warning)
                return
            }
            initializeProviderSettingsRepository(
                warning: "本地设置文件结构已损坏，原配置无法恢复，请重新配置。"
            )
        }
    }

    private func probeProviderSettingsRepository() -> ProviderSettingsRepositoryProbeResult {
        var result = providerSettingsRepository.probeStoredData()
        for _ in 0..<2 where result == .temporarilyUnavailable {
            Thread.sleep(forTimeInterval: 0.05)
            result = providerSettingsRepository.probeStoredData()
        }
        return result
    }

    private func markProviderSettingsTemporarilyUnavailable() {
        providerSettingsRepositoryIsReady = false
        let warning = "本地设置暂时无法读取，请重新打开 App 后再试。"
        providerSettingsPreparationFailureMessage = warning
        reportProviderStorageWarning(warning)
    }

    @discardableResult
    private func initializeProviderSettingsRepository(warning: String? = nil) -> Bool {
        providerSettingsPreparationFailureMessage = nil
        let initialSettings = AppSettings.defaults
        let initialFavorites = [FavoriteFolder(name: "默认收藏夹")]
        let initialSupport = ModelParameterSupport()
        guard case .success = providerSettingsRepository.loadSnapshot() else {
            return markProviderSettingsInitializationFailed(afterDamageWarning: warning)
        }
        let settingsResult = providerSettingsRepository.saveSettings(initialSettings)
        let favoritesResult = providerSettingsRepository.saveFavoriteFolders(initialFavorites)
        let supportResult = providerSettingsRepository.saveParameterSupport(initialSupport)

        guard settingsResult.succeeded,
              favoritesResult.succeeded,
              supportResult.succeeded else {
            return markProviderSettingsInitializationFailed(afterDamageWarning: warning)
        }

        guard case let .success(snapshot) = providerSettingsRepository.loadSnapshot() else {
            return markProviderSettingsInitializationFailed(afterDamageWarning: warning)
        }
        apply(snapshot)
        providerSettingsRepositoryIsReady = true
        providerSettingsPreparationFailureMessage = nil
        reportProviderStorageWarning(settingsResult.warningMessage)
        reportProviderStorageWarning(favoritesResult.warningMessage)
        reportProviderStorageWarning(supportResult.warningMessage)
        reportProviderStorageWarning(snapshot.warningMessage)
        reportProviderStorageWarning(warning)
        return true
    }

    private func markProviderSettingsInitializationFailed(afterDamageWarning warning: String?) -> Bool {
        cachedSettings = .defaults
        cachedFavoriteFolders = [FavoriteFolder(name: "默认收藏夹")]
        cachedParameterSupport = ModelParameterSupport()
        providerSettingsRepositoryIsReady = false
        let failure = warning == nil
            ? "新的本地设置仓库创建失败，本次运行暂时使用默认设置。"
            : "本地设置文件结构已损坏，原配置无法恢复，且新的设置仓库创建失败。请重新安装 App 后重新配置。"
        providerSettingsPreparationFailureMessage = failure
        reportProviderStorageWarning(failure)
        return false
    }

    private func apply(_ snapshot: ProviderSettingsRepositorySnapshot) {
        cachedSettings = snapshot.settings
        cachedFavoriteFolders = snapshot.favoriteFolders
        cachedParameterSupport = snapshot.parameterSupport
    }

    @discardableResult
    private func captureConversationStorageWarning() -> String? {
        guard let warning = conversationDatabase.consumeAttachmentWarningMessage(),
              !warning.isEmpty else {
            return nil
        }
        if let onConversationStorageWarning {
            onConversationStorageWarning(warning)
        } else if !pendingConversationStorageWarnings.contains(warning) {
            pendingConversationStorageWarnings.append(warning)
        }
        return warning
    }

    @discardableResult
    private func reportProviderStorageWarning(_ warning: String?) -> String? {
        guard let warning, !warning.isEmpty else {
            return nil
        }
        if let onProviderStorageWarning {
            onProviderStorageWarning(warning)
        } else if !pendingProviderStorageWarnings.contains(warning) {
            pendingProviderStorageWarnings.append(warning)
        }
        return warning
    }
}
