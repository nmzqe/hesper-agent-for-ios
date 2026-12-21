import Foundation

/// 尚未提交到供应商设置仓库的新配置。
///
/// 草稿故意把 API Key 与 APIConfiguration 放在同一个容器里，避免
/// 编辑新配置时复用正式配置的即时保存路径。
///
/// 第 225 条（2026-11-18 用户："如果没有编辑完就变成保存草稿"）：用户动过的草稿
/// （`isKept`）存在本机，重开 App 还在：配置本身存 UserDefaults，API Key 存
/// Keychain（和正式配置同一个 ID，提交时不用搬）。刚点开、什么都没填的草稿不存，
/// 离开就丢掉。
struct ConfigurationDraft: Sendable {
    var configuration: APIConfiguration
    var apiKey: String
    var isKept = false
    /// 草稿组里的先后（只在本机排顺序用）。
    var createdAt = Date()
}

enum ConfigurationDraftCommitResult: Equatable, Sendable {
    case saved
    case incomplete([String])
    case failed(String)
}

/// 第 276 条（2026-11-28 用户："也是吧保存 取消放到最顶上"，取消"退回"）：模型配置页进来时记下的原样，
/// 点顶上"取消"时照这个写回（配置 + API Key）。进来时是草稿就记整份草稿（新建、没存过的 `isKept` 是 false）。
struct ConfigurationEditSnapshot: Sendable {
    let configuration: APIConfiguration
    let apiKey: String
    let draft: ConfigurationDraft?
}

// MARK: - Configuration state

extension ChatStore {

    var selectedSession: ChatSession? {
        guard let selectedSessionID else {
            return sessions.first
        }
        return sessions.first { $0.id == selectedSessionID }
    }

    var selectedSessionBindingIndex: Int? {
        guard let selectedSessionID else {
            return sessions.indices.first
        }
        return sessions.firstIndex { $0.id == selectedSessionID }
    }

    var activeConfiguration: APIConfiguration {
        settings.activeConfiguration
    }

    var currentConversationConfiguration: APIConfiguration {
        effectiveConfiguration(for: selectedSession)
    }

    var activeConfigurationIndex: Int? {
        settings.configurations.firstIndex { $0.id == settings.activeConfiguration.id }
    }

    func effectiveConfiguration(for session: ChatSession?) -> APIConfiguration {
        guard let conversationSettings = session?.conversationSettings,
              let configurationID = conversationSettings.configurationID,
              let providerConfiguration = settings.configurations.first(where: { $0.id == configurationID }) else {
            var unconfigured = APIConfiguration.blankProvider
            // 保留已删除的绑定 ID，避免界面把另一个空白供应商误标成当前供应商。
            if let configurationID = session?.conversationSettings?.configurationID {
                unconfigured.id = configurationID
            }
            return unconfigured.providerCompatibleConfiguration.normalizedContextWindowConfiguration()
        }

        let requestedModel = conversationSettings.configurationModel
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var modelConfiguration = persistence.configuration(
            providerID: configurationID,
            model: requestedModel.isEmpty ? providerConfiguration.model : requestedModel
        ) ?? providerConfiguration
        modelConfiguration.id = providerConfiguration.id
        modelConfiguration.name = providerConfiguration.name
        modelConfiguration.baseURL = providerConfiguration.baseURL

        // 会话只覆盖模型和生成参数；请求格式由绑定模型的独立配置文件决定。
        let merged = conversationSettings.applying(to: modelConfiguration)
        return applyingNativeWebSearchSelection(to: merged)
            .providerCompatibleConfiguration
            .normalizedContextWindowConfiguration()
    }

    private func applyingNativeWebSearchSelection(to configuration: APIConfiguration) -> APIConfiguration {
        var copy = configuration
        let record = parameterSupport.nativeWebSearchRecord(
            configID: copy.id,
            baseURL: copy.baseURL,
            model: copy.model,
            protocolMode: copy.protocolMode
        )
        // 第 111 条：不传入就不联网；手动指定用对话设置里选的格式（没选过按内置表）；自动探测照旧。
        switch settings.webSearchProbeMode {
        case .omitted:
            copy.nativeWebSearchStrategyOverride = .unavailable
        case .manual, .forced:   // "强制发送"只给图片用，联网这里当手动指定
            copy.nativeWebSearchStrategyOverride = record.forcedStrategy
        case .automatic:
            if record.selectionMode == .automatic,
               record.lastProbedAt != nil,
               record.detectedStrategy == nil {
                copy.nativeWebSearchStrategyOverride = .unavailable
            } else {
                copy.nativeWebSearchStrategyOverride = record.selectedStrategy
            }
        }
        return copy
    }

    @discardableResult
    func saveSettings() -> Bool {
        let result = persistence.saveSettings(settings)
        keychain.saveAPIKey(apiKey, for: activeConfiguration.id)
        return result.succeeded
    }

    func configurationSelectingModel(
        _ model: String,
        in configuration: APIConfiguration
    ) -> APIConfiguration {
        // A draft has no model file to restore. Avoid even touching the
        // provider repository while the user is still filling the form.
        let stored = isConfigurationDraft(configuration.id)
            ? nil
            : persistence.configuration(providerID: configuration.id, model: model)
        var selected = stored ?? configuration
        if stored == nil {
            // 普通生成参数可以沿用当前配置作为新模型的起点，但推理值是按
            // “配置 + 请求格式 + 模型”探测的。新模型没有独立保存项时清空旧值，
            // 避免设置页看起来选中了旧等级、正式请求却因新模型能力不同而忽略它。
            selected.reasoningEffort = ""
        }
        selected.id = configuration.id
        selected.name = configuration.name
        selected.baseURL = configuration.baseURL
        selected.model = model
        selected.discoveredModels = configuration.discoveredModels
        selected.discoveredModelMetadata = configuration.discoveredModelMetadata
        selected.nativeWebSearchStrategyOverride = nil
        return selected.normalizedContextWindowConfiguration()
    }

    @discardableResult
    func selectConfiguration(_ configuration: APIConfiguration) -> Bool {
        guard !isConfigurationDraft(configuration.id) else {
            return false
        }
        guard canUseConfigurationInSelectedConversation(configuration) else {
            return false
        }

        var candidateSettings = settings
        if let index = candidateSettings.configurations.firstIndex(where: { $0.id == configuration.id }) {
            let updated = configurationClearingBackendMetadataIfNeeded(
                configuration,
                replacing: candidateSettings.configurations[index]
            )
            candidateSettings.configurations[index] = updated.normalizedContextWindowConfiguration()
        }
        candidateSettings.activeConfigurationID = configuration.id

        var candidateSessions = sessions
        var changedSessionID: UUID?
        if let index = selectedSessionBindingIndex {
            var session = candidateSessions[index]
            var conversationSettings = session.conversationSettings
                ?? ConversationSettings(configuration: configuration.normalizedContextWindowConfiguration())
            conversationSettings.reanchor(to: configuration)
            session.conversationSettings = conversationSettings
            session.previousResponseID = nil
            touchSession(&session)
            candidateSessions[index] = session
            changedSessionID = session.id
        }

        let settingsResult = persistence.saveSettings(candidateSettings)
        guard settingsResult.succeeded else {
            return false
        }
        settings = candidateSettings
        sessions = candidateSessions
        if let changedSessionID {
            persistChangedSession(id: changedSessionID)   // 第 297 条：只动了选中这一个对话
        }
        apiKey = keychain.readAPIKey(for: configuration.id)
        ensureParameterProbe(for: settings.activeConfiguration)
        return true
    }

    func apiKey(for configuration: APIConfiguration) -> String {
        if let draft = configurationDrafts[configuration.id] {
            return draft.apiKey
        }
        return configuration.id == activeConfiguration.id ? apiKey : keychain.readAPIKey(for: configuration.id)
    }

    func updateAPIKey(_ newValue: String, for configuration: APIConfiguration) {
        if configurationDrafts[configuration.id] != nil {
            updateConfigurationDraftAPIKey(newValue, for: configuration.id)
            return
        }
        let previousValue = apiKey(for: configuration)
        // 第 310 条：API Key 输入框获得焦点时也会把同样的值写回来，没变就不写钥匙串、不刷新。
        guard previousValue != newValue else {
            return
        }
        if configuration.id == activeConfiguration.id {
            apiKey = newValue
        }
        keychain.saveAPIKey(newValue, for: configuration.id)
        if previousValue.trimmingCharacters(in: .whitespacesAndNewlines)
            != newValue.trimmingCharacters(in: .whitespacesAndNewlines) {
            invalidateResponsesContextChains(boundTo: configuration.id)
        }
    }

    @discardableResult
    func updateConfiguration(_ configuration: APIConfiguration) -> Bool {
        if isConfigurationDraft(configuration.id) {
            return updateConfigurationDraft(configuration)
        }
        guard let index = settings.configurations.firstIndex(where: { $0.id == configuration.id }) else {
            return false
        }

        let previous = settings.configurations[index]
        var requested = configuration
        // 对丢失占位项的首次真实编辑就是“重新设置”。只有这一刻才允许仓库
        // 为原 ID 创建新文件；普通后台 persist 会继续保留占位状态。
        requested.localStorageState = .available
        if previous.localStorageState != .missing,
           previous.model.caseInsensitiveCompare(requested.model) == .orderedSame,
           previous.protocolMode != requested.protocolMode {
            return updateModelProtocolMode(requested.protocolMode, for: previous)
        }

        let updated = configurationClearingBackendMetadataIfNeeded(
            requested,
            replacing: previous
        )
        var candidate = settings
        candidate.configurations[index] = updated.normalizedContextWindowConfiguration()
        let result = persistence.saveSettings(candidate)
        guard result.succeeded else {
            return false
        }
        settings = candidate
        if responsesContextSourceFieldsChanged(previous, updated) {
            invalidateResponsesContextChains(boundTo: updated.id)
        }
        return true
    }

    func updateActiveConfiguration(_ configuration: APIConfiguration) {
        guard let index = activeConfigurationIndex else {
            settings.configurations = [configuration.normalizedContextWindowConfiguration()]
            settings.activeConfigurationID = configuration.id
            return
        }
        let previous = settings.configurations[index]
        let updated = configurationClearingBackendMetadataIfNeeded(
            configuration,
            replacing: previous
        )
        settings.configurations[index] = updated.normalizedContextWindowConfiguration()
        settings.activeConfigurationID = configuration.id
        if responsesContextSourceFieldsChanged(previous, updated) {
            invalidateResponsesContextChains(boundTo: updated.id)
        }
    }

    private func configurationClearingBackendMetadataIfNeeded(
        _ configuration: APIConfiguration,
        replacing previous: APIConfiguration
    ) -> APIConfiguration {
        let baseURLChanged = NativeWebSearchCatalog.normalizedBaseURL(configuration.baseURL)
            != NativeWebSearchCatalog.normalizedBaseURL(previous.baseURL)
        let protocolModeChanged = configuration.model
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .caseInsensitiveCompare(
                previous.model.trimmingCharacters(in: .whitespacesAndNewlines)
            ) == .orderedSame
            && configuration.protocolMode != previous.protocolMode
        guard baseURLChanged || protocolModeChanged else {
            return configuration
        }

        var updated = configuration
        if baseURLChanged {
            updated.discoveredModelMetadata = [:]
        } else if protocolModeChanged {
            updated.setDiscoveredMetadata(nil, for: updated.model)
        }
        updated.nativeWebSearchStrategyOverride = nil
        return updated
    }

    @discardableResult
    func updateModelProtocolMode(
        _ protocolMode: APIProtocolMode,
        for configuration: APIConfiguration
    ) -> Bool {
        if isConfigurationDraft(configuration.id) {
            let previous = configurationSelectingModel(configuration.model, in: configuration)
            guard !previous.hasSelectedRequestFormat || previous.protocolMode != protocolMode else {
                return true
            }
            guard previous.protocolMode.category == protocolMode.category else {
                attachmentErrorMessage = "请求格式用途不一致，不能直接切换。请新建对应用途的模型配置。"
                return false
            }

            var updated = previous
            updated.protocolMode = protocolMode
            updated.hasSelectedRequestFormat = true
            updated = configurationClearingBackendMetadataIfNeeded(updated, replacing: previous)
                .providerCompatibleConfiguration
                .normalizedContextWindowConfiguration()
            return updateConfigurationDraft(updated)
        }

        let previous = configurationSelectingModel(configuration.model, in: configuration)
        guard !previous.hasSelectedRequestFormat || previous.protocolMode != protocolMode else {
            return true
        }
        guard previous.protocolMode.category == protocolMode.category else {
            attachmentErrorMessage = "请求格式用途不一致，不能直接切换。请新建对应用途的模型配置。"
            return false
        }

        var updated = previous
        updated.protocolMode = protocolMode
        updated.hasSelectedRequestFormat = true
        updated = configurationClearingBackendMetadataIfNeeded(updated, replacing: previous)
            .providerCompatibleConfiguration
            .normalizedContextWindowConfiguration()

        let affectedIndices = sessions.indices.filter {
            session($0, isBoundToProvider: updated.id, model: updated.model)
        }
        for index in affectedIndices where !canUseConfiguration(updated, in: sessions[index]) {
            return false
        }

        var candidateSessions = sessions
        for index in affectedIndices {
            var session = candidateSessions[index]
            var conversationSettings = session.conversationSettings
                ?? ConversationSettings(configuration: updated)
            if protocolMode != .responses {
                conversationSettings.memoryMode = .manualTranscript
            }
            if !protocolMode.supportsStreaming {
                conversationSettings.streamResponses = false
            }
            if !updated.supportsNativeWebSearch {
                conversationSettings.nativeWebSearchEnabled = false
            }
            session.conversationSettings = conversationSettings
            session.previousResponseID = nil
            touchSession(&session)
            candidateSessions[index] = session
        }

        let modelResult = persistence.saveModelConfiguration(updated)
        guard modelResult.succeeded else {
            return false
        }

        if let index = settings.configurations.firstIndex(where: { $0.id == updated.id }) {
            settings.configurations[index] = persistence.configuration(
                providerID: updated.id,
                model: settings.configurations[index].model
            ) ?? settings.configurations[index]
        }
        if !affectedIndices.isEmpty {
            sessions = candidateSessions
            _ = persistConversations()
        }
        return true
    }

    /// 第 148 条：上下文用量按服务商返回还是本机估算，存进这个模型自己的配置文件（每个模型各记各的）；
    /// 对话设置里改的也是对话正在用的那个模型，不另存进对话。
    @discardableResult
    func updateContextTokenSource(_ source: ContextTokenSource, for configuration: APIConfiguration) -> Bool {
        if isConfigurationDraft(configuration.id) {
            var updated = configuration
            updated.contextTokenSource = source
            return updateConfigurationDraft(updated)
        }
        var updated = configurationSelectingModel(configuration.model, in: configuration)
        guard updated.contextTokenSource != source else { return true }
        updated.contextTokenSource = source
        guard persistence.saveModelConfiguration(updated).succeeded else { return false }
        objectWillChange.send()
        if let index = settings.configurations.firstIndex(where: { $0.id == updated.id }) {
            settings.configurations[index] = persistence.configuration(
                providerID: updated.id,
                model: settings.configurations[index].model
            ) ?? settings.configurations[index]
        }
        return true
    }

    private func session(
        _ index: Int,
        isBoundToProvider providerID: UUID,
        model: String
    ) -> Bool {
        guard sessions.indices.contains(index),
              let conversationSettings = sessions[index].conversationSettings,
              conversationSettings.configurationID == providerID else {
            return false
        }
        return conversationSettings.configurationModel
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .caseInsensitiveCompare(model.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
    }

    @discardableResult
    func updateSelectedConversationConfiguration(_ configuration: APIConfiguration) -> Bool {
        guard let index = selectedSessionBindingIndex else {
            return false
        }
        guard canUseConfiguration(configuration, in: sessions[index]) else {
            return false
        }

        let current = effectiveConfiguration(for: sessions[index])
        if current.protocolMode != configuration.protocolMode {
            return updateModelProtocolMode(configuration.protocolMode, for: current)
        }

        var candidateSessions = sessions
        var session = candidateSessions[index]
        let normalized = configuration
            .providerCompatibleConfiguration
            .normalizedContextWindowConfiguration()
        let previousMemoryMode = session.conversationSettings?.memoryMode
            ?? effectiveConfiguration(for: session).memoryMode
        let previousAdvancedToolsEnabled = session.conversationSettings?.advancedToolsEnabled ?? false
        if previousMemoryMode != normalized.memoryMode
            || responsesContextSourceFieldsChanged(current, normalized) {
            session.previousResponseID = nil
        }
        session.conversationSettings = ConversationSettings(
            configuration: normalized,
            advancedToolsEnabled: previousAdvancedToolsEnabled
        )
        touchSession(&session)
        candidateSessions[index] = session
        sessions = candidateSessions
        persistChangedSession(id: session.id)   // 第 297 条：只动了选中这一个对话
        return true
    }

    @discardableResult
    func updateSelectedConversationAdvancedToolsEnabled(_ enabled: Bool) -> Bool {
        // 第 171 条：发布版没买时打不开（界面上点开关会先弹说明，见 `AgentUnlockSheet`）。
        guard let index = selectedSessionBindingIndex, !enabled || AgentPurchase.unlocked else {
            return false
        }
        var candidateSessions = sessions
        var session = candidateSessions[index]
        var conversationSettings = session.conversationSettings
            ?? ConversationSettings(configuration: effectiveConfiguration(for: session))
        guard conversationSettings.agentModeChosen != enabled else {
            return true
        }
        conversationSettings.agentModeChosen = enabled
        session.conversationSettings = conversationSettings
        touchSession(&session)
        candidateSessions[index] = session
        sessions = candidateSessions
        persistChangedSession(id: session.id)   // 第 297 条：只动了选中这一个对话
        return true
    }

    /// 对话设置里改这个对话的长期记忆开关（第 69 条）；nil = 改回跟着设置里的默认。
    func updateSelectedConversationLongTermMemory(_ enabled: Bool?) {
        updateSelectedConversationSettings { $0.longTermMemoryEnabled = enabled }
    }

    /// 对话设置里改这个对话的上下文压缩方式（第 69 条）；nil = 改回跟着设置里的默认。
    func updateSelectedConversationCompactionMode(_ mode: ContextCompactionMode?) {
        updateSelectedConversationSettings { $0.contextCompactionMode = mode }
    }

    /// 改当前对话自己的设置，没有就按现在的配置先建一份（和 `updateSelectedConversationAdvancedToolsEnabled` 一样）。
    private func updateSelectedConversationSettings(_ change: (inout ConversationSettings) -> Void) {
        guard let index = selectedSessionBindingIndex else {
            return
        }
        var session = sessions[index]
        var conversationSettings = session.conversationSettings
            ?? ConversationSettings(configuration: effectiveConfiguration(for: session))
        let before = conversationSettings
        change(&conversationSettings)
        guard conversationSettings != before else {
            return
        }
        session.conversationSettings = conversationSettings
        touchSession(&session)
        sessions[index] = session
        persistChangedSession(id: session.id)   // 第 297 条：只动了选中这一个对话
    }

    func refreshSelectedConversationMetadataFromProvider() {
        guard let index = selectedSessionBindingIndex else {
            return
        }
        var session = sessions[index]
        var updated = currentConversationConfiguration
        guard let provider = settings.configurations.first(where: { $0.id == updated.id }) else {
            return
        }
        updated.discoveredModels = provider.discoveredModels
        updated.discoveredModelMetadata = provider.discoveredModelMetadata
        session.conversationSettings = ConversationSettings(
            configuration: updated.normalizedContextWindowConfiguration(),
            advancedToolsEnabled: session.conversationSettings?.advancedToolsEnabled ?? false
        )
        touchSession(&session)
        sessions[index] = session
        persist()
    }

    func reanchorSelectedConversation(to configuration: APIConfiguration) {
        guard let index = selectedSessionBindingIndex else {
            return
        }

        var session = sessions[index]
        var conversationSettings = session.conversationSettings
            ?? ConversationSettings(configuration: configuration.normalizedContextWindowConfiguration())
        conversationSettings.reanchor(to: configuration)
        session.conversationSettings = conversationSettings
        session.previousResponseID = nil
        touchSession(&session)
        sessions[index] = session
        persist()
    }

    func applyTemplate(_ template: ConfigurationTemplate) {
        var configuration = template.configuration
        configuration.id = activeConfiguration.id
        updateActiveConfiguration(configuration)
        persist()
    }

    private func responsesContextSourceFieldsChanged(
        _ lhs: APIConfiguration,
        _ rhs: APIConfiguration
    ) -> Bool {
        let lhs = lhs.providerCompatibleConfiguration
        let rhs = rhs.providerCompatibleConfiguration
        return lhs.id != rhs.id
            || NativeWebSearchCatalog.normalizedBaseURL(lhs.baseURL)
                != NativeWebSearchCatalog.normalizedBaseURL(rhs.baseURL)
            || lhs.protocolMode != rhs.protocolMode
            || lhs.model.trimmingCharacters(in: .whitespacesAndNewlines)
                != rhs.model.trimmingCharacters(in: .whitespacesAndNewlines)
            || lhs.memoryMode != rhs.memoryMode
    }

    private func invalidateResponsesContextChains(boundTo configurationID: UUID) {
        var didChange = false
        for index in sessions.indices
            where sessions[index].conversationSettings?.configurationID == configurationID
                && sessions[index].responsesContextChain != nil {
            sessions[index].responsesContextChain = nil
            touchSession(&sessions[index])
            didChange = true
        }
        if didChange {
            _ = persistConversations()
        }
    }

    // MARK: - Configuration drafts

    /// Starts a new configuration without touching any persisted state.
    ///
    /// The returned ID is safe to use as a navigation identity. Until
    /// `commitConfigurationDraft` succeeds it is deliberately absent from
    /// `settings.configurations`, so opening a form and backing out cannot
    /// create an empty provider entry.
    @discardableResult
    func beginConfigurationDraft(from template: ConfigurationTemplate) -> UUID {
        var configuration = template.configuration
        configuration.id = UUID()
        configuration.localStorageState = .available
        configuration = configuration.providerCompatibleConfiguration
            .normalizedContextWindowConfiguration()
        configurationDrafts[configuration.id] = ConfigurationDraft(
            configuration: configuration,
            apiKey: ""
        )
        return configuration.id
    }

    func isConfigurationDraft(_ id: UUID) -> Bool {
        configurationDrafts[id] != nil
    }

    func configurationDraft(for id: UUID) -> APIConfiguration? {
        configurationDrafts[id]?.configuration
    }

    /// Drafts the user kept, oldest first (the list page's “草稿” group).
    var keptConfigurationDrafts: [ConfigurationDraft] {
        configurationDrafts.values
            .filter(\.isKept)
            .sorted { $0.createdAt < $1.createdAt }
    }

    /// Deletes a draft: memory, the stored draft list and its Keychain key.
    func discardConfigurationDraft(_ id: UUID) {
        guard let draft = configurationDrafts.removeValue(forKey: id) else {
            return
        }
        if draft.isKept {
            keychain.deleteAPIKey(for: id)
            persistConfigurationDrafts()
        }
    }

    /// Keeps a draft across launches even if nothing has been typed yet
    /// (the detail page's “保存草稿” button).
    func keepConfigurationDraft(_ id: UUID) {
        guard var draft = configurationDrafts[id], !draft.isKept else {
            return
        }
        draft.isKept = true
        configurationDrafts[id] = draft
        persistConfigurationDrafts()
    }

    /// Drops the drafts nobody touched (opened “添加模型配置”, then left).
    /// Kept drafts stay in memory and on disk for the list page.
    func discardUntouchedConfigurationDrafts() {
        for (id, draft) in configurationDrafts where !draft.isKept {
            configurationDrafts.removeValue(forKey: id)
        }
    }

    /// Loads the drafts kept by an earlier launch.  A draft whose ID is
    /// already a saved configuration (the app stopped between the two
    /// writes of a commit) is dropped instead of shown twice.
    func loadPersistedConfigurationDrafts() {
        let savedIDs = Set(settings.configurations.map(\.id))
        var dropped = false
        for (index, configuration) in persistence.loadConfigurationDrafts().enumerated() {
            guard !savedIDs.contains(configuration.id) else {
                dropped = true
                continue
            }
            configurationDrafts[configuration.id] = ConfigurationDraft(
                configuration: configuration,
                apiKey: keychain.readAPIKey(for: configuration.id),
                isKept: true,
                createdAt: Date(timeIntervalSinceReferenceDate: Double(index))
            )
        }
        if dropped {
            persistConfigurationDrafts()
        }
    }

    private func persistConfigurationDrafts() {
        persistence.saveConfigurationDrafts(keptConfigurationDrafts.map(\.configuration))
    }

    /// Finalizes drafts when the whole settings presentation is dismissed.
    /// A complete draft is committed using the same all-or-nothing path as
    /// the detail-page Save button; an incomplete one stays a draft if the
    /// user touched it, otherwise it is forgotten.
    /// This covers the parent navigation bar's “完成” action, which can
    /// dismiss the full-screen settings stack without giving the child page a
    /// chance to present its own save button first.
    @discardableResult
    func finalizeConfigurationDraftsBeforeSettingsDismissal() -> Bool {
        var succeeded = true
        let draftIDs = Array(configurationDrafts.keys)
        for id in draftIDs {
            switch commitConfigurationDraft(id) {
            case .saved:
                break
            case .incomplete:
                if configurationDrafts[id]?.isKept != true {
                    discardConfigurationDraft(id)
                }
            case .failed:
                // A complete draft that could not be written stays a draft
                // (kept on disk if the user touched it) so it can be retried.
                succeeded = false
            }
        }
        return succeeded
    }

    @discardableResult
    func updateConfigurationDraft(_ configuration: APIConfiguration) -> Bool {
        guard var draft = configurationDrafts[configuration.id] else {
            return false
        }

        var requested = configuration
        requested.id = draft.configuration.id
        requested.localStorageState = .available
        let updated = configurationClearingBackendMetadataIfNeeded(
            requested,
            replacing: draft.configuration
        )
            .providerCompatibleConfiguration
            .normalizedContextWindowConfiguration()
        let changed = updated != draft.configuration
        draft.configuration = updated
        if changed {
            draft.isKept = true
        }
        configurationDrafts[configuration.id] = draft
        if changed {
            persistConfigurationDrafts()
        }
        return true
    }

    func updateConfigurationDraftAPIKey(_ newValue: String, for id: UUID) {
        guard var draft = configurationDrafts[id], draft.apiKey != newValue else {
            return
        }
        draft.apiKey = newValue
        let wasKept = draft.isKept
        draft.isKept = true
        configurationDrafts[id] = draft
        keychain.saveAPIKey(newValue, for: id)
        if !wasKept {
            persistConfigurationDrafts()
        }
    }

    func configurationDraftAPIKey(for id: UUID) -> String {
        configurationDrafts[id]?.apiKey ?? ""
    }

    /// 第 276 条：模型配置页进来时记一份原样（见 `ConfigurationEditSnapshot`）。
    func configurationEditSnapshot(for id: UUID) -> ConfigurationEditSnapshot? {
        if let draft = configurationDrafts[id] {
            return ConfigurationEditSnapshot(configuration: draft.configuration, apiKey: draft.apiKey, draft: draft)
        }
        guard let configuration = settings.configurations.first(where: { $0.id == id }) else {
            return nil
        }
        return ConfigurationEditSnapshot(configuration: configuration, apiKey: apiKey(for: configuration), draft: nil)
    }

    /// 第 276 条：点"取消"，这次进来以后改的全部退回：新建、没存过的草稿丢掉；以前存过的草稿退回进来前的样子
    /// （API Key 也写回钥匙串）；正式配置把配置原样写回、API Key 改回原来的。
    /// 换请求格式时 `updateModelProtocolMode` 顺带改掉的对话设置不跟着退回。
    @discardableResult
    func revertConfigurationEdits(to snapshot: ConfigurationEditSnapshot) -> Bool {
        let id = snapshot.configuration.id
        if let original = snapshot.draft {
            guard original.isKept else {
                discardConfigurationDraft(id)
                return true
            }
            guard configurationDrafts[id] != nil else {
                return false
            }
            if configurationDraftAPIKey(for: id) != original.apiKey {
                keychain.saveAPIKey(original.apiKey, for: id)
            }
            configurationDrafts[id] = original
            persistConfigurationDrafts()
            return true
        }
        guard let index = settings.configurations.firstIndex(where: { $0.id == id }) else {
            return false
        }
        let previous = settings.configurations[index]
        if previous != snapshot.configuration {
            var candidate = settings
            candidate.configurations[index] = snapshot.configuration
            guard persistence.saveSettings(candidate).succeeded else {
                return false
            }
            settings = candidate
            if responsesContextSourceFieldsChanged(previous, snapshot.configuration) {
                invalidateResponsesContextChains(boundTo: id)
            }
        }
        if apiKey(for: snapshot.configuration) != snapshot.apiKey {
            updateAPIKey(snapshot.apiKey, for: snapshot.configuration)
        }
        return true
    }

    /// Returns whether a configuration snapshot still describes the same
    /// editable target.  Detail-page network tasks use this as a latest-wins
    /// fence: a response for an old Base URL, request format, model, or key
    /// must not be applied after the user edits the form, commits it, or
    /// abandons the draft.
    func isConfigurationSnapshotCurrent(
        _ snapshot: APIConfiguration,
        apiKey expectedAPIKey: String? = nil
    ) -> Bool {
        let current = configurationDraft(for: snapshot.id)
            ?? settings.configurations.first { $0.id == snapshot.id }
        guard let current else {
            return false
        }

        let expected = snapshot.providerCompatibleConfiguration
        let actual = current.providerCompatibleConfiguration
        guard expected.id == actual.id,
              expected.hasSelectedRequestFormat == actual.hasSelectedRequestFormat,
              expected.protocolMode == actual.protocolMode,
              expected.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
                  == actual.baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
              expected.model.trimmingCharacters(in: .whitespacesAndNewlines)
                  == actual.model.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return false
        }

        guard let expectedAPIKey else {
            return true
        }
        return apiKey(for: actual).trimmingCharacters(in: .whitespacesAndNewlines)
            == expectedAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Returns the user-facing fields that still prevent a new configuration
    /// from being committed. Every protocol client currently requires an API
    /// key, including OpenAI-compatible local endpoints (the transport rejects
    /// an empty key before issuing a request), so the key is part of the gate.
    func configurationDraftMissingFields(for id: UUID) -> [String] {
        guard let draft = configurationDrafts[id] else {
            return []
        }

        let configuration = draft.configuration
        let trimmedName = configuration.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBaseURL = configuration.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedModel = configuration.model.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAPIKey = draft.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        var missing: [String] = []

        // 第 225 条：和设计稿一样用短名字（"还差：名称、Base URL、请求格式、模型、API Key"）。
        if trimmedName.isEmpty {
            missing.append("名称")
        }
        if trimmedBaseURL.isEmpty {
            missing.append("Base URL")
        } else if !isValidConfigurationBaseURL(trimmedBaseURL) {
            missing.append("有效的 Base URL")
        }
        if !configuration.hasSelectedRequestFormat {
            missing.append("请求格式")
        }
        if trimmedModel.isEmpty {
            missing.append("模型")
        }
        if trimmedAPIKey.isEmpty {
            missing.append("API Key")
        }
        return missing
    }

    func isConfigurationDraftComplete(_ id: UUID) -> Bool {
        configurationDrafts[id] != nil
            && configurationDraftMissingFields(for: id).isEmpty
    }

    /// Commits a draft as one settings-repository operation. No in-memory
    /// settings, active ID, Keychain entry, or probe state is changed unless
    /// validation passes and the repository confirms the complete write.
    @discardableResult
    func commitConfigurationDraft(_ id: UUID) -> ConfigurationDraftCommitResult {
        guard let draft = configurationDrafts[id] else {
            return .failed("新配置草稿已不存在，请重新开始。")
        }

        let missing = configurationDraftMissingFields(for: id)
        guard missing.isEmpty else {
            return .incomplete(missing)
        }
        guard !settings.configurations.contains(where: { $0.id == id }) else {
            discardConfigurationDraft(id)
            return .failed("配置 ID 已存在，请重新开始。")
        }

        var configuration = draft.configuration
        configuration.id = id
        configuration.localStorageState = .available
        configuration.name = configuration.name.trimmingCharacters(in: .whitespacesAndNewlines)
        configuration.baseURL = configuration.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        configuration.model = configuration.model.trimmingCharacters(in: .whitespacesAndNewlines)
        configuration = configuration.providerCompatibleConfiguration
            .normalizedContextWindowConfiguration()

        var candidate = settings
        candidate.configurations.append(configuration)
        candidate.activeConfigurationID = id

        let result = persistence.saveSettings(candidate)
        guard result.succeeded else {
            return .failed(
                result.warningMessage
                    ?? "本地设置保存失败，未创建新的模型配置。"
            )
        }

        settings = candidate
        let normalizedAPIKey = draft.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        keychain.saveAPIKey(normalizedAPIKey, for: id)
        apiKey = normalizedAPIKey
        configurationDrafts.removeValue(forKey: id)
        if draft.isKept {
            persistConfigurationDrafts()
        }
        return .saved
    }

    private func isValidConfigurationBaseURL(_ value: String) -> Bool {
        guard let url = URL(string: value),
              let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              let host = url.host,
              !host.isEmpty else {
            return false
        }
        return true
    }

    func createConfiguration(from template: ConfigurationTemplate) {
        // Keep this legacy void API safe for any older caller: creating a
        // configuration now always starts a memory-only draft.  The caller
        // must navigate to the detail page and commit it after validation.
        _ = beginConfigurationDraft(from: template)
    }

    func createConfigurationAndReturnID(from template: ConfigurationTemplate) -> UUID {
        // Backward-compatible name; the returned ID identifies an in-memory
        // draft rather than a persisted (possibly empty) provider.
        beginConfigurationDraft(from: template)
    }

    func createConfiguration() {
        _ = beginConfigurationDraft(from: ConfigurationTemplate.blankTemplate(for: .chat))
    }

    func createConfigurationAndReturnID() -> UUID {
        beginConfigurationDraft(from: ConfigurationTemplate.blankTemplate(for: .chat))
    }

    func duplicateActiveConfiguration() {
        saveSettings()
        let copiedAPIKey = apiKey
        var configuration = activeConfiguration
        configuration.id = UUID()
        configuration.name += " 副本"
        settings.configurations.append(configuration)
        settings.activeConfigurationID = configuration.id
        apiKey = copiedAPIKey
        persist()
    }

    @discardableResult
    func deleteConfiguration(_ configuration: APIConfiguration) -> Bool {
        if isConfigurationDraft(configuration.id) {
            discardConfigurationDraft(configuration.id)
            return true
        }

        var candidate = settings
        candidate.configurations.removeAll { $0.id == configuration.id }
        if candidate.activeConfigurationID == configuration.id {
            candidate.activeConfigurationID = candidate.configurations.first?.id
        }

        // settings.json 先提交为权威清单。提交失败时，不改变当前界面，
        // 也不删除供应商目录、能力记录或 Keychain。
        let settingsResult = persistence.saveSettings(candidate)
        guard settingsResult.succeeded else {
            return false
        }

        if selectedSession?.conversationSettings?.configurationID == configuration.id,
           isSending {
            cancelSend()
        }

        let probeKeyPrefix = configuration.id.uuidString + "::"
        let invalidatedProbeKeys = Set(
            queuedParameterProbeKeys.filter { $0.hasPrefix(probeKeyPrefix) }
                + runningParameterProbeKeys.filter { $0.hasPrefix(probeKeyPrefix) }
                + activeParameterProbeKeys.filter { $0.hasPrefix(probeKeyPrefix) }
        )
        invalidateParameterProbeKeys(invalidatedProbeKeys)
        activeImageInputProbeKeys = activeImageInputProbeKeys.filter { !$0.hasPrefix(probeKeyPrefix) }
        activeNativeWebSearchProbeKeys = activeNativeWebSearchProbeKeys.filter { !$0.hasPrefix(probeKeyPrefix) }

        settings = candidate
        parameterSupport.removeConfig(configuration.id)
        keychain.deleteAPIKey(for: configuration.id)

        if let id = settings.activeConfigurationID {
            apiKey = keychain.readAPIKey(for: id)
        } else {
            apiKey = ""
        }

        persistence.saveParameterSupport(parameterSupport)
        return true
    }

}
