import Foundation

// MARK: - Capability probes

extension ChatStore {

    /// 把某参数记为指定 (配置 + 请求格式 + 模型) 不支持，并持久化。
    func recordRejectedParameter(
        configID: UUID,
        baseURL: String,
        protocolMode: APIProtocolMode,
        model: String,
        parameter: ModelParameter,
        snippet: String?
    ) {
        guard !isConfigurationDraft(configID) else {
            return
        }
        let key = ModelKey(configID: configID, baseURL: baseURL, protocolMode: protocolMode, model: model)
        parameterSupport.recordProbe(.unsupported, key, parameter, snippet: snippet)
        persistence.saveParameterSupport(parameterSupport)
    }

    func scheduleParameterProbeIfNeeded(for configuration: APIConfiguration, model: String) {
        guard isConversationDatabaseReady,
              !isConfigurationDraft(configuration.id) else { return }
        var probeConfiguration = configuration.providerCompatibleConfiguration
        probeConfiguration.model = model.trimmingCharacters(in: .whitespacesAndNewlines)

        guard probeConfiguration.hasSelectedRequestFormat,
              !probeConfiguration.model.isEmpty,
              !probeConfiguration.protocolMode.isImageGeneration,
              !probeConfiguration.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }

        let apiKey = apiKey(for: probeConfiguration).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apiKey.isEmpty else {
            return
        }

        let key = ModelKey(configID: probeConfiguration.id, baseURL: probeConfiguration.baseURL, protocolMode: probeConfiguration.protocolMode, model: probeConfiguration.model)
        let hasCompletedProbeAttempt = parameterSupport.hasCompletedProbeAttempt(key)
        let storedFeatureCapability = parameterSupport.featureCapability(key)
        let hasSuccessfulProbeEvidence = parameterSupport.hasProbed(key)
            || storedFeatureCapability.reasoningRequestStrategy != nil
            || storedFeatureCapability.reasoningDisabledRequestStrategy != nil
            || !storedFeatureCapability.reasoningEffortLevels.isEmpty
            || !storedFeatureCapability.reasoningStrategyProbeStates.isEmpty
        // 精确内置表已经确认完整思考能力时，不再为同一模型重复发整套思考探测；
        // verifiedEfforts 为空也表示“没有可调字段”的确定结论（例如始终开启模型）。
        // 没有完整内置结论的自定义端点仍按实际响应探测。
        let needsFeatureProbe = probeConfiguration.reasoningRequestCatalogEntry?.verifiedEfforts == nil
            && parameterSupport.needsFeatureProbe(key)
        let parameters = ModelParameter.allCases.filter { parameter in
            guard parameter.isApplicable(to: probeConfiguration.protocolMode) else {
                return false
            }
            guard !hasCompletedProbeAttempt else {
                return false
            }
            // 推理探测可能得到 accepted/failed 等明确快照，但不会被记成参数支持或不支持。
            // 已有快照时只允许用户手动重置后重测，避免每次启动都自动重复请求。
            if parameter == .reasoningEffort && !needsFeatureProbe {
                return false
            }
            // 第 111 条：温度这类参数只在高级设置"参数"是"自动探测"时探测；思考强度照旧探测。
            if parameter != .reasoningEffort && settings.parameterProbeMode != .automatic {
                return false
            }
            let capability = parameterSupport.capability(key, parameter)
            return capability.probe == .unknown && capability.override != .off
        }

        // 参数与思考强度已经有结果时，才启动依赖它们的图片和联网探测。
        if parameters.isEmpty && !needsFeatureProbe {
            guard !hasCompletedProbeAttempt || hasSuccessfulProbeEvidence else {
                return
            }
            scheduleImageInputProbeIfNeeded(
                for: probeConfiguration,
                apiKey: apiKey
            )
            scheduleNativeWebSearchProbeIfNeeded(
                for: probeConfiguration,
                apiKey: apiKey
            )
            return
        }

        guard (!parameters.isEmpty || needsFeatureProbe),
              !queuedParameterProbeKeys.contains(key.storageKey),
              !runningParameterProbeKeys.contains(key.storageKey) else {
            return
        }

        parameterProbeQueue.append(
            ParameterProbeJob(
                configuration: probeConfiguration,
                apiKey: apiKey,
                parameters: parameters,
                generation: parameterProbeGenerations[key.storageKey, default: 0]
            )
        )
        queuedParameterProbeKeys.insert(key.storageKey)
        activeParameterProbeKeys.insert(key.storageKey)
        runNextParameterProbes()
    }

    func scheduleImageInputProbeIfNeeded(
        for configuration: APIConfiguration,
        apiKey: String
    ) {
        // 第 111 条：高级设置"图片"不是"自动探测"时不探测。
        guard isConversationDatabaseReady,
              settings.imageInputProbeMode == .automatic,
              !isConfigurationDraft(configuration.id) else { return }
        let normalized = configuration.providerCompatibleConfiguration
        let key = ModelKey(
            configID: normalized.id,
            baseURL: normalized.baseURL,
            protocolMode: normalized.protocolMode,
            model: normalized.model
        )
        guard normalized.hasSelectedRequestFormat,
              normalized.protocolMode.supportsChatAttachments,
              featureCapability(for: normalized).imageInput == .unknown,
              !normalized.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !normalized.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !activeImageInputProbeKeys.contains(key.storageKey) else {
            return
        }

        activeImageInputProbeKeys.insert(key.storageKey)
        Task { [weak self, normalized] in
            guard let self else {
                return
            }
            _ = await self.detectImageInput(for: normalized)
        }
    }

    private func scheduleNativeWebSearchProbeIfNeeded(
        for configuration: APIConfiguration,
        apiKey: String
    ) {
        // 第 111 条：高级设置"联网"不是"自动探测"时不探测。
        guard isConversationDatabaseReady,
              settings.webSearchProbeMode == .automatic,
              !isConfigurationDraft(configuration.id) else { return }
        let normalized = configuration.providerCompatibleConfiguration
        guard normalized.hasSelectedRequestFormat,
              normalized.protocolMode.supportsNativeWebSearch,
              !normalized.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !normalized.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }

        let record = parameterSupport.nativeWebSearchRecord(
            configID: normalized.id,
            baseURL: normalized.baseURL,
            model: normalized.model,
            protocolMode: normalized.protocolMode
        )
        let key = ModelKey(
            configID: normalized.id,
            baseURL: normalized.baseURL,
            protocolMode: normalized.protocolMode,
            model: normalized.model
        ).storageKey
        guard record.selectionMode == .automatic,
              record.lastProbedAt == nil,
              !activeNativeWebSearchProbeKeys.contains(key) else {
            return
        }

        activeNativeWebSearchProbeKeys.insert(key)
        Task { [weak self, normalized] in
            guard let self else {
                return
            }
            _ = await self.detectNativeWebSearch(
                for: normalized,
                scope: .quick,
                automaticTrigger: true
            )
        }
    }

    private func runNextParameterProbes() {
        guard isConversationDatabaseReady else { return }
        while runningParameterProbeKeys.count < maxConcurrentParameterProbes,
              !parameterProbeQueue.isEmpty {
            let job = parameterProbeQueue.removeFirst()
            queuedParameterProbeKeys.remove(job.key.storageKey)
            runningParameterProbeKeys.insert(job.key.storageKey)
            runningParameterProbeGenerations[job.key.storageKey] = job.generation

            Task { [weak self, job] in
                guard let self else {
                    return
                }

                let result = await parameterProbeEngine.probe(
                    configuration: job.configuration,
                    apiKey: job.apiKey,
                    parameters: job.parameters
                )

                await MainActor.run {
                    self.finishParameterProbe(job: job, result: result)
                }
            }
        }
    }

    private func finishParameterProbe(job: ParameterProbeJob, result: ParameterProbeResult) {
        if runningParameterProbeGenerations[job.key.storageKey] == job.generation {
            runningParameterProbeKeys.remove(job.key.storageKey)
            runningParameterProbeGenerations[job.key.storageKey] = nil
            activeParameterProbeKeys.remove(job.key.storageKey)
        }

        let probeCompleted = result.baselineSucceeded && result.parameterProbeCompleted
        parameterSupport.recordProbeHistory(
            ParameterProbeHistoryEntry(
                configurationID: job.configuration.id,
                providerName: job.configuration.name,
                baseURL: job.configuration.baseURL,
                protocolMode: job.configuration.protocolMode,
                model: job.configuration.model,
                outcome: probeCompleted ? .succeeded : .failed,
                stage: result.baselineSucceeded ? "生成参数探测" : "基础请求",
                httpStatusCode: result.baselineSucceeded
                    ? result.parameterStatusCode
                    : result.baselineStatusCode,
                detail: parameterProbeHistoryDetail(for: result)
            )
        )

        // 已经完成的网络请求始终保留在历史里；过期任务只禁止覆盖当前能力结果。
        guard isCurrentParameterProbe(job) else {
            persistence.saveParameterSupport(parameterSupport)
            runNextParameterProbes()
            return
        }

        for parameter in result.supported {
            parameterSupport.recordProbe(.supported, result.key, parameter)
        }
        for (parameter, snippet) in result.unsupported {
            parameterSupport.recordProbe(.unsupported, result.key, parameter, snippet: snippet)
        }
        if result.parameterProbeCompleted {
            parameterSupport.recordProbeAttempt(result.key)
        }
        if result.imageInput != nil
            || result.reasoningRequestStrategy != nil
            || result.reasoningDisabledRequestStrategy != nil
            || !result.reasoningStrategyProbeStates.isEmpty
            || !result.reasoningEffortLevels.isEmpty
            || result.reasoningProbeCompleted != nil {
            parameterSupport.recordFeatureProbe(
                imageInput: result.imageInput,
                reasoningRequestStrategy: result.reasoningRequestStrategy,
                reasoningDisabledRequestStrategy: result.reasoningDisabledRequestStrategy,
                reasoningStrategyProbeStates: result.reasoningStrategyProbeStates,
                reasoningEffortLevels: result.reasoningEffortLevels,
                reasoningProbeCompleted: result.reasoningProbeCompleted,
                markAttemptComplete: result.reasoningProbeCompleted == true,
                result.key
            )
        }

        persistence.saveParameterSupport(parameterSupport)

        if let endpointKind = result.successfulDashScopeEndpointKind,
           endpointKind != .unknown {
            var didUpdateMetadata = false
            updateDiscoveredModelMetadata(
                DiscoveredModelMetadata(
                    confirmedDashScopeEndpointKind: endpointKind
                ),
                for: job.configuration.id,
                model: job.configuration.model,
                didUpdate: &didUpdateMetadata
            )
            if didUpdateMetadata {
                persistAppSettings()   // 第 342 条：只改了设置里这个模型的资料
            }
        }

        if probeCompleted {
            // 思考强度已先保存；后续能力探测会读取并使用最低支持档位。
            scheduleImageInputProbeIfNeeded(
                for: job.configuration,
                apiKey: job.apiKey
            )
            scheduleNativeWebSearchProbeIfNeeded(
                for: job.configuration,
                apiKey: job.apiKey
            )
        }

        runNextParameterProbes()
    }

    private func parameterProbeHistoryDetail(for result: ParameterProbeResult) -> String {
        guard result.baselineSucceeded else {
            let snippet = result.lastErrorSnippet?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return snippet.isEmpty
                ? "请求失败，但服务商没有返回可读取的错误正文。"
                : snippet
        }

        let supportedParameters = result.supported
            .map(\.title)
            .sorted()
            .joined(separator: "、")
        let supportedEfforts = ReasoningEffort.allCases
            .filter { $0 != .none && result.reasoningEffortLevels[$0] == .supported }
            .map(\.title)
            .joined(separator: "、")
        let confirmedDisabled = result.reasoningEffortLevels[.none] == .supported
            || result.reasoningDisabledRequestStrategy != nil
        let unsupportedParameters = result.unsupported.keys
            .map(\.title)
            .sorted()
            .joined(separator: "、")
        var parts = result.parameterProbeCompleted
            ? ["基础请求成功，生成参数探测完成。"]
            : ["基础请求成功，但生成参数探测未完成；本次不会记为完整探测。"]
        if !supportedParameters.isEmpty {
            parts.append("已确认参数：\(supportedParameters)。")
        }
        if !unsupportedParameters.isEmpty {
            parts.append("已确认不支持：\(unsupportedParameters)。")
        }
        if !supportedEfforts.isEmpty {
            parts.append("已确认推理选项：\(supportedEfforts)。")
        }
        if confirmedDisabled {
            parts.append("已确认可以关闭思考。")
        }
        if result.supported.isEmpty,
           result.unsupported.isEmpty,
           supportedEfforts.isEmpty {
            parts.append(confirmedDisabled
                ? "本次只确认了关闭思考能力，没有确认可调的思考等级。"
                : "本次没有获得明确支持的生成参数。")
        }
        if !result.parameterProbeCompleted {
            let snippet = result.lastErrorSnippet?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !snippet.isEmpty {
                parts.append("中断原因：\(snippet)")
            }
        }
        return parts.joined(separator: " ")
    }

    private func isCurrentParameterProbe(_ job: ParameterProbeJob) -> Bool {
        let key = job.key.storageKey
        // 第 146 条：没同意时探测请求根本发不出去（`ProviderNetwork`），回来的"失败"不能覆盖能力结果。
        return PrivacyConsent.isGranted
            && settings.configurations.contains(where: { $0.id == job.configuration.id })
            && parameterProbeGenerations[key, default: 0] == job.generation
    }

    private func parameterProbeKeys(
        configID: UUID,
        model: String,
        including seedKeys: [String]
    ) -> Set<String> {
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let scopedPrefix = configID.uuidString + "::"

        func matches(_ storageKey: String) -> Bool {
            storageKey.hasPrefix(scopedPrefix) && storageKey.hasSuffix("::" + trimmedModel)
        }

        var keys = Set(seedKeys)
        keys.formUnion(queuedParameterProbeKeys.filter(matches))
        keys.formUnion(runningParameterProbeKeys.filter(matches))
        keys.formUnion(runningParameterProbeGenerations.keys.filter(matches))
        return keys
    }

    func invalidateParameterProbeKeys(_ keys: Set<String>) {
        guard !keys.isEmpty else {
            return
        }

        for key in keys {
            parameterProbeGenerations[key, default: 0] += 1
        }

        parameterProbeQueue.removeAll { keys.contains($0.key.storageKey) }
        queuedParameterProbeKeys.subtract(keys)
        runningParameterProbeKeys.subtract(keys)
        activeParameterProbeKeys.subtract(keys)

        for key in keys {
            runningParameterProbeGenerations[key] = nil
        }
    }

// MARK: - Probe controls and capability state

    func setParameterOverride(
        _ override: ParameterOverride,
        for configuration: APIConfiguration,
        parameter: ModelParameter
    ) {
        guard !isConfigurationDraft(configuration.id) else {
            return
        }
        let normalized = configuration.providerCompatibleConfiguration
        let key = ModelKey(configID: normalized.id, baseURL: normalized.baseURL, protocolMode: normalized.protocolMode, model: normalized.model)
        parameterSupport.setOverride(override, key, parameter)
        // 第 284 条：只改了这个模型的选择，只存它的能力文件。原来 `persist()` 把所有对话、收藏夹、设置、全部模型都存一遍，
        // 点"强制"、换一档时连着卡；对话自己的设置（选的哪档）由 `updateSelectedConversationConfiguration` 存。
        persistence.saveParameterSupport(parameterSupport, onlyModel: key)

        if override != .off,
           parameterSupport.capability(key, parameter).probe == .unknown {
            scheduleParameterProbeIfNeeded(for: normalized, model: normalized.model)
        }
    }

    /// 第 225 条：配置页的"测试模型"。草稿也能测（用草稿里的 Key），结果不写进探测记录。
    func testModel(_ configuration: APIConfiguration) async -> ModelTestOutcome {
        let normalized = configuration.providerCompatibleConfiguration
        return await parameterProbeEngine.testModel(
            configuration: normalized,
            apiKey: apiKey(for: normalized)
        )
    }

    func ensureParameterProbe(for configuration: APIConfiguration) {
        guard !isConfigurationDraft(configuration.id) else { return }
        scheduleParameterProbeIfNeeded(for: configuration, model: configuration.model)
    }

    func ensureNativeWebSearchProbe(for configuration: APIConfiguration) {
        guard !isConfigurationDraft(configuration.id) else { return }
        let normalized = configuration.providerCompatibleConfiguration
        scheduleNativeWebSearchProbeIfNeeded(
            for: normalized,
            apiKey: apiKey(for: normalized)
        )
    }

    func ensureImageInputProbe(for configuration: APIConfiguration) {
        guard !isConfigurationDraft(configuration.id) else { return }
        let normalized = configuration.providerCompatibleConfiguration
        scheduleImageInputProbeIfNeeded(
            for: normalized,
            apiKey: apiKey(for: normalized)
        )
    }

    func isParameterProbeActive(for configuration: APIConfiguration) -> Bool {
        let normalized = configuration.providerCompatibleConfiguration
        let key = ModelKey(
            configID: normalized.id,
            baseURL: normalized.baseURL,
            protocolMode: normalized.protocolMode,
            model: normalized.model
        )
        return activeParameterProbeKeys.contains(key.storageKey)
    }

    func hasParameterProbeResult(for configuration: APIConfiguration) -> Bool {
        let normalized = configuration.providerCompatibleConfiguration
        let key = ModelKey(
            configID: normalized.id,
            baseURL: normalized.baseURL,
            protocolMode: normalized.protocolMode,
            model: normalized.model
        )
        return parameterSupport.hasProbed(key)
            || !parameterSupport.featureCapability(key).reasoningEffortLevels.isEmpty
    }

    func hasCompletedParameterProbe(for configuration: APIConfiguration) -> Bool {
        let normalized = configuration.providerCompatibleConfiguration
        let key = ModelKey(
            configID: normalized.id,
            baseURL: normalized.baseURL,
            protocolMode: normalized.protocolMode,
            model: normalized.model
        )
        return parameterSupport.hasCompletedProbeAttempt(key)
    }

    func parameterProbeHistory(for configuration: APIConfiguration) -> [ParameterProbeHistoryEntry] {
        let normalized = configuration.providerCompatibleConfiguration
        let normalizedBaseURL = NativeWebSearchCatalog.normalizedBaseURL(normalized.baseURL)
        let model = normalized.model.trimmingCharacters(in: .whitespacesAndNewlines)
        return parameterSupport.probeHistory.filter {
            $0.configurationID == normalized.id
                && NativeWebSearchCatalog.normalizedBaseURL($0.baseURL) == normalizedBaseURL
                && $0.protocolMode == normalized.protocolMode
                && $0.model.trimmingCharacters(in: .whitespacesAndNewlines) == model
        }
    }

    func isNativeWebSearchProbeActive(for configuration: APIConfiguration) -> Bool {
        let normalized = configuration.providerCompatibleConfiguration
        let key = ModelKey(
            configID: normalized.id,
            baseURL: normalized.baseURL,
            protocolMode: normalized.protocolMode,
            model: normalized.model
        )
        return activeNativeWebSearchProbeKeys.contains(key.storageKey)
    }

    func isImageInputProbeActive(for configuration: APIConfiguration) -> Bool {
        let normalized = configuration.providerCompatibleConfiguration
        let key = ModelKey(
            configID: normalized.id,
            baseURL: normalized.baseURL,
            protocolMode: normalized.protocolMode,
            model: normalized.model
        )
        return activeImageInputProbeKeys.contains(key.storageKey)
    }

    /// 工具结果里的图（浏览器截图、小部件截图）能不能给这个模型：协议能带图，而且模型支持图片输入。
    func canSeeToolImages(_ configuration: APIConfiguration) -> Bool {
        configuration.protocolMode.canCarryReadImageMedia && featureCapability(for: configuration).imageInput == .supported
    }

    func featureCapability(for configuration: APIConfiguration) -> ModelFeatureCapability {
        let normalized = configuration.providerCompatibleConfiguration
        let key = ModelKey(
            configID: normalized.id,
            baseURL: normalized.baseURL,
            protocolMode: normalized.protocolMode,
            model: normalized.model
        )
        var feature = parameterSupport.featureCapability(key)
        if (feature.imageInput == .unknown || feature.imageInput == .failed),
           let catalog = normalized.imageInputCatalogEntry,
           catalog.state != .unknown {
            feature.imageInput = catalog.state.probeState
        }
        // 第 111 条：不传入就当不能看图；手动指定按对话设置里选的，没选过就沿用内置表或以前探到的，还不知道就当不能看图。
        // 第 173 条（11-11 用户："图片其实加入一个 强制就行"）：强制发送一律当能看图；自动探测时对话设置里给这个模型选了
        // "强制发送"或"不发"，按选的（不再探测），没选按探测结果。
        switch settings.imageInputProbeMode {
        case .automatic:
            if let manual = feature.manualImageInput {
                feature.imageInput = manual ? .supported : .unsupported
            }
        case .forced:
            feature.imageInput = .supported
        case .manual:
            if let manual = feature.manualImageInput {
                feature.imageInput = manual ? .supported : .unsupported
            } else if feature.imageInput != .supported {
                feature.imageInput = .unsupported
            }
        case .omitted:
            feature.imageInput = .unsupported
        }
        if let catalog = normalized.reasoningRequestCatalogEntry {
            feature.applyReasoningCatalog(catalog)
        }
        return feature
    }

    func detectImageInput(for configuration: APIConfiguration) async -> ModelCapabilityProbeState {
        let normalized = configuration.providerCompatibleConfiguration
        guard !isConfigurationDraft(normalized.id) else {
            return .unknown
        }
        guard normalized.hasSelectedRequestFormat else {
            return .unknown
        }
        let key = ModelKey(
            configID: normalized.id,
            baseURL: normalized.baseURL,
            protocolMode: normalized.protocolMode,
            model: normalized.model
        )
        // 第 173 条：对话设置里给这个模型选了"强制发送"或"不发"，就不探测。
        guard settings.imageInputProbeMode == .automatic,
              parameterSupport.featureCapability(key).manualImageInput == nil else {
            return featureCapability(for: normalized).imageInput
        }
        activeImageInputProbeKeys.insert(key.storageKey)
        defer {
            activeImageInputProbeKeys.remove(key.storageKey)
        }

        if let catalog = normalized.imageInputCatalogEntry,
           catalog.state != .unknown {
            return catalog.state.probeState
        }
        let probeAPIKey = apiKey(for: normalized).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !probeAPIKey.isEmpty else {
            return .unknown
        }
        let feature = featureCapability(for: normalized)
        let reasoningRequest = feature.lowestSupportedReasoningEffort.flatMap {
            resolvedReasoningRequest(for: normalized, effort: $0, featureCapability: feature)
        }
        let state = await parameterProbeEngine.detectImageInput(
            configuration: normalized,
            apiKey: probeAPIKey,
            reasoningRequest: reasoningRequest
        )
        // 第 146 条：撤回同意时正在跑的探测被取消，回来的"失败"不记，重新同意后照常再探。
        guard PrivacyConsent.isGranted,
              settings.configurations.contains(where: { $0.id == normalized.id }) else {
            return state
        }
        parameterSupport.recordFeatureProbe(imageInput: state, key)
        persistence.saveParameterSupport(parameterSupport)
        objectWillChange.send()
        return state
    }

    func resetImageInputProbeAndReprobe(for configuration: APIConfiguration) {
        let normalized = configuration.providerCompatibleConfiguration
        guard !isConfigurationDraft(normalized.id) else { return }
        let key = ModelKey(
            configID: normalized.id,
            baseURL: normalized.baseURL,
            protocolMode: normalized.protocolMode,
            model: normalized.model
        )
        parameterSupport.resetImageInputProbe(key)
        persistence.saveParameterSupport(parameterSupport)
        scheduleImageInputProbeIfNeeded(
            for: normalized,
            apiKey: apiKey(for: normalized)
        )
    }

    func nativeWebSearchRecord(for configuration: APIConfiguration) -> NativeWebSearchFormatRecord {
        let normalized = configuration.providerCompatibleConfiguration
        return parameterSupport.nativeWebSearchRecord(
            configID: normalized.id,
            baseURL: normalized.baseURL,
            model: normalized.model,
            protocolMode: normalized.protocolMode
        )
    }

    func detectNativeWebSearch(
        for configuration: APIConfiguration,
        scope: NativeWebSearchProbeScope,
        automaticTrigger: Bool = false
    ) async -> NativeWebSearchDetectionResult {
        var normalized = configuration.providerCompatibleConfiguration
        guard !isConfigurationDraft(normalized.id) else {
            return NativeWebSearchDetectionResult()
        }
        guard normalized.hasSelectedRequestFormat else {
            return NativeWebSearchDetectionResult()
        }
        normalized.nativeWebSearchStrategyOverride = nil
        let key = ModelKey(
            configID: normalized.id,
            baseURL: normalized.baseURL,
            protocolMode: normalized.protocolMode,
            model: normalized.model
        ).storageKey
        activeNativeWebSearchProbeKeys.insert(key)
        defer {
            activeNativeWebSearchProbeKeys.remove(key)
        }

        let probeAPIKey = apiKey(for: normalized).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !probeAPIKey.isEmpty else {
            return NativeWebSearchDetectionResult()
        }

        let feature = featureCapability(for: normalized)
        let reasoningRequest = feature.lowestSupportedReasoningEffort.flatMap {
            resolvedReasoningRequest(for: normalized, effort: $0, featureCapability: feature)
        }

        let result = await parameterProbeEngine.detectNativeWebSearch(
            configuration: normalized,
            apiKey: probeAPIKey,
            scope: scope,
            reasoningRequest: reasoningRequest
        )
        // 第 146 条：同上，撤回同意后回来的结果不记。
        guard PrivacyConsent.isGranted,
              settings.configurations.contains(where: { $0.id == normalized.id }) else {
            return result
        }
        let currentRecord = parameterSupport.nativeWebSearchRecord(
            configID: normalized.id,
            baseURL: normalized.baseURL,
            model: normalized.model,
            protocolMode: normalized.protocolMode
        )
        if !automaticTrigger || currentRecord.selectionMode == .automatic {
            parameterSupport.recordDetectedNativeWebSearch(
                strategy: result.selectedStrategy,
                probeStates: result.states,
                markAttemptComplete: result.probeCompleted,
                configID: normalized.id,
                baseURL: normalized.baseURL,
                model: normalized.model,
                protocolMode: normalized.protocolMode
            )
            persistence.saveParameterSupport(parameterSupport)
            objectWillChange.send()
        }
        return result
    }

    @discardableResult
    func selectNativeWebSearchStrategy(
        _ strategy: NativeWebSearchStrategy,
        for configuration: APIConfiguration
    ) -> Bool {
        let normalized = configuration.providerCompatibleConfiguration
        guard !isConfigurationDraft(normalized.id) else {
            return false
        }
        // 第 246 条（11-22 用户："联网应该不用强制 直接手动选择就行"）：原来只许选检测通过的格式，
        // 一个没通过就什么都选不了、联网磁贴点不动；现在没检测过的也能选，服务不支持时请求会报错。
        parameterSupport.selectManualNativeWebSearch(
            strategy: strategy,
            configID: normalized.id,
            baseURL: normalized.baseURL,
            model: normalized.model,
            protocolMode: normalized.protocolMode
        )
        persistence.saveParameterSupport(parameterSupport)
        objectWillChange.send()
        return true
    }

    func useAutomaticNativeWebSearch(for configuration: APIConfiguration) {
        let normalized = configuration.providerCompatibleConfiguration
        guard !isConfigurationDraft(normalized.id) else { return }
        parameterSupport.useAutomaticNativeWebSearch(
            configID: normalized.id,
            baseURL: normalized.baseURL,
            model: normalized.model,
            protocolMode: normalized.protocolMode
        )
        persistence.saveParameterSupport(parameterSupport)
        objectWillChange.send()
        scheduleNativeWebSearchProbeIfNeeded(
            for: normalized,
            apiKey: apiKey(for: normalized)
        )
    }

    /// 第 173 条：对话设置里给这个模型选的图片发送方式：true = 发（强制）、false = 不发、nil = 没选（自动探测时按探测结果）。
    func manualImageInput(for configuration: APIConfiguration) -> Bool? {
        let normalized = configuration.providerCompatibleConfiguration
        let key = ModelKey(
            configID: normalized.id,
            baseURL: normalized.baseURL,
            protocolMode: normalized.protocolMode,
            model: normalized.model
        )
        return parameterSupport.featureCapability(key).manualImageInput
    }

    /// 第 111 条：高级设置"图片"是"手动指定"时，对话设置里选这个模型能不能看图（不探测）。
    /// 第 173 条：自动探测时也能选；nil = 回到按探测结果。
    func setManualImageInput(_ supported: Bool?, for configuration: APIConfiguration) {
        let normalized = configuration.providerCompatibleConfiguration
        guard !isConfigurationDraft(normalized.id) else { return }
        let key = ModelKey(
            configID: normalized.id,
            baseURL: normalized.baseURL,
            protocolMode: normalized.protocolMode,
            model: normalized.model
        )
        parameterSupport.setManualImageInput(supported, key)
        persistence.saveParameterSupport(parameterSupport)
        objectWillChange.send()
    }

    /// 第 285 条：思考强度"强制"时 Anthropic Messages 格式选"开"还是"自适应"（跟着模型存，不跟对话）。
    func setForcedReasoningSwitch(_ strategy: ReasoningRequestStrategy, for configuration: APIConfiguration) {
        let normalized = configuration.providerCompatibleConfiguration
        guard !isConfigurationDraft(normalized.id) else { return }
        let key = ModelKey(
            configID: normalized.id,
            baseURL: normalized.baseURL,
            protocolMode: normalized.protocolMode,
            model: normalized.model
        )
        parameterSupport.setForcedReasoningSwitch(strategy, key)
        // 第 284 条（11-29 用户："claude格式的开/自适应 那个按钮动画有问题 还卡顿"）：原来每点一下在主线程上把所有模型的能力文件
        // 都过一遍，分段滑块的动画被顶住；现在只存这一个模型。`parameterSupport` 是 @Published，改了自己会通知，不再多喊一次。
        persistence.saveParameterSupport(parameterSupport, onlyModel: key)
    }

    /// 第 111 条：高级设置"联网"是"手动指定"时，对话设置里直接选一种联网格式（不探测，nil = 按内置表）。
    func setForcedNativeWebSearchStrategy(_ strategy: NativeWebSearchStrategy?, for configuration: APIConfiguration) {
        let normalized = configuration.providerCompatibleConfiguration
        guard !isConfigurationDraft(normalized.id) else { return }
        parameterSupport.setForcedNativeWebSearch(
            strategy: strategy,
            configID: normalized.id,
            baseURL: normalized.baseURL,
            model: normalized.model,
            protocolMode: normalized.protocolMode
        )
        persistence.saveParameterSupport(parameterSupport)
        objectWillChange.send()
    }

    func resetParameterProbeAndReprobe(
        for configuration: APIConfiguration,
        resetNativeWebSearch: Bool = false,
        resetImageInput: Bool = true
    ) {
        let normalized = configuration.providerCompatibleConfiguration
        guard !isConfigurationDraft(normalized.id) else { return }
        let currentKey = ModelKey(
            configID: normalized.id,
            baseURL: normalized.baseURL,
            protocolMode: normalized.protocolMode,
            model: normalized.model
        )
        if resetNativeWebSearch {
            parameterSupport.resetNativeWebSearch(
                configID: normalized.id,
                baseURL: normalized.baseURL,
                model: normalized.model
            )
        }
        let resetKeys = resetImageInput
            ? parameterSupport.resetProbe(currentKey)
            : parameterSupport.resetParameterProbe(currentKey)
        let invalidatedKeys = Set(resetKeys + [currentKey.storageKey])
        invalidateParameterProbeKeys(invalidatedKeys)
        persistence.saveParameterSupport(parameterSupport)
        scheduleParameterProbeIfNeeded(for: normalized, model: normalized.model)
    }
}

// MARK: - Probe support types

struct ParameterProbeJob: Sendable {
    let configuration: APIConfiguration
    let apiKey: String
    let parameters: [ModelParameter]
    let generation: Int

    var key: ModelKey {
        ModelKey(
            configID: configuration.id,
            baseURL: configuration.baseURL,
            protocolMode: configuration.providerCompatibleConfiguration.protocolMode,
            model: configuration.providerCompatibleConfiguration.model
        )
    }
}
