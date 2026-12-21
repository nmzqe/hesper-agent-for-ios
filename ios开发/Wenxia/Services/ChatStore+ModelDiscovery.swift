import Foundation

extension ChatStore {
    // MARK: - Model discovery

    func fetchModelsForActiveConfiguration() async throws -> [DiscoveredModel] {
        saveSettings()
        let configuration = activeConfiguration.providerCompatibleConfiguration
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        return try await probeModels(for: configuration, apiKey: key)
    }

    /// 仅探测服务商返回的模型列表，不写入配置、不持久化。
    /// 由调用方（详情页多选弹窗）决定最终添加哪些模型。
    func probeModels(for configuration: APIConfiguration, apiKey: String) async throws -> [DiscoveredModel] {
        guard configuration.hasSelectedRequestFormat else {
            throw APIError.unsupportedFeature("请先选择请求格式。")
        }
        // A new configuration is still a memory-only draft. It may use the
        // network to fetch a model list, but probing must never create a
        // Keychain item or persist the settings manifest before commit.
        if isConfigurationDraft(configuration.id) {
            // Intentionally no persistence side effect.
        } else if configuration.id == activeConfiguration.id {
            saveSettings()
        } else {
            keychain.saveAPIKey(apiKey, for: configuration.id)
            persistAppSettings()   // 第 342 条：只存设置，不碰对话（发送前查窗口大小也走这里）
        }

        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let request = try makeModelListRequest(configuration: configuration, apiKey: key)
        let (data, response) = try await ProviderNetwork.data(for: request)
        try HTTPTransport().validate(response, data: data)

        let models = try decodeDiscoveredModels(from: data)
        guard !models.isEmpty else {
            throw APIError.emptyResponse
        }

        return models
    }

    func refreshExistingModelMetadata(
        for configuration: APIConfiguration
    ) async throws -> (fetchedCount: Int, matchedCount: Int, metadataCount: Int, feedbackCount: Int) {
        let normalized = configuration.providerCompatibleConfiguration.normalizedContextWindowConfiguration()
        let key = apiKey(for: normalized).trimmingCharacters(in: .whitespacesAndNewlines)
        let discoveredModels = try await probeModels(for: normalized, apiKey: key)

        // The request may have taken long enough for the user to edit the
        // detail form, commit it, or discard the draft.  Do not merge a model
        // list obtained for that obsolete snapshot into the latest config.
        guard !Task.isCancelled,
              isConfigurationSnapshotCurrent(normalized, apiKey: key) else {
            throw APIError.cancelled
        }

        if isConfigurationDraft(configuration.id) {
            guard var refreshed = configurationDraft(for: configuration.id) else {
                return (discoveredModels.count, 0, 0, 0)
            }

            var existingModels = ModelCatalog.models(for: refreshed).map(\.value)
            let currentModel = normalized.model.trimmingCharacters(in: .whitespacesAndNewlines)
            if !currentModel.isEmpty,
               !existingModels.contains(where: { isSameContextModel($0, currentModel) }) {
                existingModels.insert(currentModel, at: 0)
            }
            guard !existingModels.isEmpty else {
                return (discoveredModels.count, 0, 0, 0)
            }

            var matchedCount = 0
            var metadataCount = 0
            var knownModels = refreshed.discoveredModels
            for model in existingModels {
                if !knownModels.contains(where: { isSameContextModel($0, model) }) {
                    knownModels.append(model)
                }
                if let discovered = discoveredModels.first(where: {
                    isSameContextModel($0.model, model)
                }) {
                    matchedCount += 1
                    let metadata = discovered.metadata.sanitized()
                    if !metadata.isEmpty {
                        let existingMetadata = refreshed.discoveredMetadata(for: model)
                        let mergedMetadata = existingMetadata?.merging(metadata) ?? metadata
                        refreshed.setDiscoveredMetadata(mergedMetadata, for: model)
                        metadataCount += 1
                    }
                }
            }
            refreshed.discoveredModels = knownModels
            _ = updateConfigurationDraft(refreshed)
            return (discoveredModels.count, matchedCount, metadataCount, 0)
        }

        guard let index = settings.configurations.firstIndex(where: { $0.id == configuration.id }) else {
            return (discoveredModels.count, 0, 0, 0)
        }

        var existingModels = ModelCatalog.models(for: settings.configurations[index]).map(\.value)
        let currentModel = configuration.model.trimmingCharacters(in: .whitespacesAndNewlines)
        if !currentModel.isEmpty,
           !existingModels.contains(where: { isSameContextModel($0, currentModel) }) {
            existingModels.insert(currentModel, at: 0)
        }
        guard !existingModels.isEmpty else {
            return (discoveredModels.count, 0, 0, 0)
        }

        var refreshed = settings.configurations[index]
        var matchedCount = 0
        var metadataCount = 0
        let feedbackCount = 0
        var knownModels = refreshed.discoveredModels

        for model in existingModels {
            if !knownModels.contains(where: { isSameContextModel($0, model) }) {
                knownModels.append(model)
            }

            if let discovered = discoveredModels.first(where: {
                isSameContextModel($0.model, model)
            }) {
                matchedCount += 1
                let metadata = discovered.metadata.sanitized()
                if !metadata.isEmpty {
                    let existingMetadata = refreshed.discoveredMetadata(for: model)
                    let mergedMetadata = existingMetadata?.merging(metadata) ?? metadata
                    refreshed.setDiscoveredMetadata(mergedMetadata, for: model)
                    metadataCount += 1
                }
            }

        }
        refreshed.discoveredModels = knownModels

        guard let latestIndex = settings.configurations.firstIndex(where: { $0.id == configuration.id }) else {
            return (discoveredModels.count, matchedCount, metadataCount, feedbackCount)
        }

        if refreshed != settings.configurations[latestIndex] {
            settings.configurations[latestIndex] = refreshed.normalizedContextWindowConfiguration()
            persistAppSettings()
        }

        return (discoveredModels.count, matchedCount, metadataCount, feedbackCount)
    }

    /// 把用户在弹窗里勾选的模型写进配置（去重、保持勾选顺序）。
    func applySelectedModels(_ selected: [DiscoveredModel], for configuration: APIConfiguration) {
        let isDraft = isConfigurationDraft(configuration.id)
        // The sheet can finish at the same moment the detail page is
        // dismissed.  Resolve the latest target by ID and refuse to fall back
        // to the active provider; otherwise a late selection could mutate an
        // unrelated configuration after an abandoned draft was removed.
        let targetConfiguration: APIConfiguration
        if let draftConfiguration = configurationDraft(for: configuration.id) {
            targetConfiguration = draftConfiguration
        } else if let persistedConfiguration = settings.configurations.first(where: {
            $0.id == configuration.id
        }) {
            targetConfiguration = persistedConfiguration
        } else {
            return
        }
        var seen = Set<String>()
        let unique = selected.compactMap { discovered -> DiscoveredModel? in
            let trimmed = discovered.model.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                return nil
            }
            let normalized = trimmed.lowercased()
            guard seen.insert(normalized).inserted else {
                return nil
            }
            return DiscoveredModel(model: trimmed, metadata: discovered.metadata)
        }
        let modelIDs = unique.map(\.model)
        let removedModels = Set(targetConfiguration.discoveredModels).subtracting(modelIDs)

        var updated = targetConfiguration
        updated.discoveredModels = modelIDs
        for discovered in unique {
            let mergedMetadata = updated.discoveredMetadata(for: discovered.model)?
                .merging(discovered.metadata) ?? discovered.metadata
            updated.setDiscoveredMetadata(mergedMetadata, for: discovered.model)
        }
        updated.keepDiscoveredMetadata(for: modelIDs)
        if !modelIDs.isEmpty, !modelIDs.contains(updated.model) {
            updated = configurationSelectingModel(modelIDs[0], in: updated)
        }

        if !isDraft {
            for model in removedModels {
                parameterSupport.removeModel(configID: configuration.id, model: model)
            }
        }

        guard updateConfiguration(updated) else {
            return
        }
        guard !isDraft else {
            return
        }
        persistAppSettings()

        if !updated.model.isEmpty {
            scheduleParameterProbeIfNeeded(for: updated, model: updated.model)
        }
    }

    func deleteModel(_ model: String, for configuration: APIConfiguration) {
        if isConfigurationDraft(configuration.id) {
            guard let draftConfiguration = configurationDraft(for: configuration.id) else {
                return
            }
            let remainingModels = ModelCatalog.models(for: draftConfiguration)
                .map(\.value)
                .filter { $0 != model }

            var updated = draftConfiguration
            updated.discoveredModels.removeAll { $0 == model }
            updated.setDiscoveredMetadata(nil, for: model)
            if updated.model == model {
                updated = configurationSelectingModel(remainingModels.first ?? "", in: updated)
            }
            _ = updateConfigurationDraft(updated)
            return
        }

        guard let index = settings.configurations.firstIndex(where: { $0.id == configuration.id }) else {
            return
        }

        let remainingModels = ModelCatalog.models(for: configuration)
            .map(\.value)
            .filter { $0 != model }

        var updated = configuration
        updated.discoveredModels.removeAll { $0 == model }
        updated.setDiscoveredMetadata(nil, for: model)
        if updated.model == model {
            updated = configurationSelectingModel(remainingModels.first ?? "", in: updated)
        }

        settings.configurations[index] = updated
        parameterSupport.removeModel(configID: configuration.id, model: model)
        persistAppSettings()

        if !updated.model.isEmpty {
            scheduleParameterProbeIfNeeded(for: updated, model: updated.model)
        }
    }

    private func makeModelListRequest(configuration: APIConfiguration, apiKey: String) throws -> URLRequest {
        guard let url = modelListURL(configuration: configuration, apiKey: apiKey) else {
            throw APIError.invalidBaseURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        if !apiKey.isEmpty {
            switch configuration.protocolMode {
            case .geminiGenerateContent, .geminiImageGeneration:
                break
            case .anthropicMessages:
                request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
                if url.host?.lowercased().hasSuffix("anthropic.com") != true {
                    request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
                }
                request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            case .responses, .chatCompletions, .dashScopeChat, .dashScopeMultimodalChat, .imageGenerations,
                 .dashScopeQwenImage, .dashScopeImage:
                request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            }
        }

        return request
    }

    private func modelListURL(configuration: APIConfiguration, apiKey: String) -> URL? {
        let trimmed = configuration.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }

        let base = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        if configuration.protocolMode == .geminiGenerateContent
            || configuration.protocolMode == .geminiImageGeneration {
            let modelListBase: String
            if base.hasSuffix("/v1") || base.hasSuffix("/v1beta") {
                modelListBase = base + "/models"
            } else {
                let version = configuration.protocolMode == .geminiImageGeneration ? "/v1" : "/v1beta"
                modelListBase = base + version + "/models"
            }
            var components = URLComponents(string: modelListBase)
            if !apiKey.isEmpty {
                components?.queryItems = [URLQueryItem(name: "key", value: apiKey)]
            }
            return components?.url
        }

        if configuration.protocolMode == .anthropicMessages {
            var anthropicBase = base
            if let range = anthropicBase.range(of: "/v1/messages", options: [.caseInsensitive, .backwards]) {
                anthropicBase = String(anthropicBase[..<range.lowerBound])
            } else if anthropicBase.hasSuffix("/messages") {
                anthropicBase = String(anthropicBase.dropLast("/messages".count))
            }
            if anthropicBase.hasSuffix("/v1/models") || anthropicBase.hasSuffix("/models") {
                return URL(string: anthropicBase)
            }
            if anthropicBase.hasSuffix("/v1") {
                return URL(string: anthropicBase + "/models")
            }
            return URL(string: anthropicBase + "/v1/models")
        }

        if configuration.protocolMode.isDashScopeNativeChat
            || configuration.protocolMode == .dashScopeQwenImage
            || configuration.protocolMode == .dashScopeImage {
            var origin: String
            if let range = base.range(of: "/compatible-mode/v1", options: [.caseInsensitive, .backwards]) {
                origin = String(base[..<range.lowerBound])
            } else if let range = base.range(of: "/api/v1/services/aigc/", options: [.caseInsensitive, .backwards]) {
                origin = String(base[..<range.lowerBound])
            } else {
                origin = base
            }
            if origin.lowercased().hasSuffix("/api/v1") {
                origin.removeLast("/api/v1".count)
            }
            return URL(string: origin + "/api/v1/models")
        }

        if configuration.protocolMode == .imageGenerations,
           base.localizedCaseInsensitiveContains("api.x.ai") {
            if base.hasSuffix("/v1") {
                return URL(string: base + "/image-generation-models")
            }
            return URL(string: base + "/v1/image-generation-models")
        }

        if base.hasSuffix("/models") {
            return URL(string: base)
        }

        if base.hasSuffix("/v1") {
            return URL(string: base + "/models")
        }

        return URL(string: base + "/v1/models")
    }

    private func decodeDiscoveredModels(from data: Data) throws -> [DiscoveredModel] {
        let generic = try decodeGenericDiscoveredModels(from: data)
        if !generic.isEmpty {
            return generic.sorted {
                $0.model.localizedCaseInsensitiveCompare($1.model) == .orderedAscending
            }
        }

        throw APIError.invalidResponse
    }

    private func decodeGenericDiscoveredModels(from data: Data) throws -> [DiscoveredModel] {
        let object = try JSONSerialization.jsonObject(with: data)
        let arrays: [[Any]]

        if let dictionary = object as? [String: Any] {
            var discoveredArrays = ["models", "data", "image_generation_models", "items"].compactMap {
                dictionary[$0] as? [Any]
            }
            if let output = dictionary["output"] as? [String: Any],
               let models = output["models"] as? [Any] {
                discoveredArrays.append(models)
            }
            arrays = discoveredArrays
        } else if let array = object as? [Any] {
            arrays = [array]
        } else {
            arrays = []
        }

        var seen = Set<String>()
        var models: [DiscoveredModel] = []

        for array in arrays {
            for item in array {
                guard let discovered = discoveredModel(from: item) else {
                    continue
                }
                let normalized = discovered.model.lowercased()
                guard seen.insert(normalized).inserted else {
                    continue
                }
                models.append(discovered)
            }
        }

        return models
    }

    private func discoveredModel(from item: Any) -> DiscoveredModel? {
        if let id = item as? String {
            return DiscoveredModel(model: normalizedModelListID(id))
        }

        guard let object = item as? [String: Any],
              let id = firstStringValue(in: object, keys: ["id", "model", "model_id", "name"]) else {
            return nil
        }

        let model = normalizedModelListID(id)
        guard !model.isEmpty else {
            return nil
        }

        return DiscoveredModel(model: model, metadata: metadata(from: object))
    }

    private func metadata(from object: [String: Any]) -> DiscoveredModelMetadata {
        let contextKeys = normalizedMetadataKeys([
            "context_length",
            "contextLength",
            "context_len",
            "contextLen",
            "max_context_length",
            "maxContextLength",
            "max_context_len",
            "maxContextLen",
            "max_context_tokens",
            "maxContextTokens",
            "max_context_window",
            "maxContextWindow",
            "model_context_length",
            "modelContextLength",
            "model_context_window",
            "modelContextWindow",
            "context_window_tokens",
            "contextWindowTokens",
            "context_window",
            "contextWindow",
            "context_size",
            "contextSize",
            "context_limit",
            "contextLimit",
            "max_context_limit",
            "maxContextLimit",
            "token_limit",
            "tokenLimit",
            "max_token_limit",
            "maxTokenLimit",
            "input_token_limit",
            "inputTokenLimit",
            "input_tokens",
            "inputTokens",
            "input_limit",
            "inputLimit",
            "max_input_tokens",
            "maxInputTokens",
            "max_input_token_limit",
            "maxInputTokenLimit",
            "max_input_limit",
            "maxInputLimit",
            "max_input_context",
            "maxInputContext",
            "input_context_length",
            "inputContextLength",
            "prompt_token_limit",
            "promptTokenLimit",
            "prompt_tokens",
            "promptTokens",
            "prompt_limit",
            "promptLimit",
            "max_prompt_tokens",
            "maxPromptTokens",
            "max_prompt_token_limit",
            "maxPromptTokenLimit",
            "model_max_length",
            "modelMaxLength",
            "max_model_len",
            "maxModelLen",
            "max_sequence_length",
            "maxSequenceLength",
            "max_seq_len",
            "maxSeqLen",
            "max_position_embeddings",
            "maxPositionEmbeddings"
        ])
        let outputKeys = normalizedMetadataKeys([
            "output_token_limit",
            "outputTokenLimit",
            "output_tokens",
            "outputTokens",
            "max_output_tokens",
            "maxOutputTokens",
            "max_output_token",
            "maxOutputToken",
            "max_completion_tokens",
            "maxCompletionTokens",
            "max_response_tokens",
            "maxResponseTokens",
            "max_tokens",
            "maxTokens"
        ])

        let inferenceMetadata = object["inference_metadata"] as? [String: Any]
        let requestModalities = stringList(
            in: inferenceMetadata,
            keys: ["request_modality", "request_modalities"]
        )
        let features = stringList(in: object, keys: ["features"])

        return DiscoveredModelMetadata(
            contextWindowTokens: firstTokenLimit(in: object, keys: contextKeys),
            outputTokenLimit: firstTokenLimit(in: object, keys: outputKeys),
            requestModalities: requestModalities,
            features: features
        )
        .sanitized()
    }

    private func stringList(in object: [String: Any]?, keys: [String]) -> [String] {
        guard let object else {
            return []
        }
        for key in keys {
            if let values = object[key] as? [String] {
                return values
            }
            if let values = object[key] as? [Any] {
                return values.compactMap { $0 as? String }
            }
        }
        return []
    }

    private func firstStringValue(in object: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let value = object[key] as? String {
                return value
            }
        }
        return nil
    }

    private func firstTokenLimit(in object: [String: Any], keys: Set<String>) -> Int? {
        for (key, value) in object {
            if keys.contains(normalizedMetadataKey(key)),
               let value = tokenLimitValue(from: value) {
                return value
            }
        }

        for value in object.values {
            if let nested = value as? [String: Any],
               let limit = firstTokenLimit(in: nested, keys: keys) {
                return limit
            }

            if let nestedArray = value as? [[String: Any]] {
                for nested in nestedArray {
                    if let limit = firstTokenLimit(in: nested, keys: keys) {
                        return limit
                    }
                }
            }
        }

        return nil
    }

    private func tokenLimitValue(from value: Any?) -> Int? {
        switch value {
        case let value as Int:
            return value > 0 ? value : nil
        case let value as Double:
            let integer = Int(value)
            return integer > 0 ? integer : nil
        case let value as NSNumber:
            let integer = value.intValue
            return integer > 0 ? integer : nil
        case let value as String:
            return tokenLimitValue(from: value)
        default:
            return nil
        }
    }

    private func tokenLimitValue(from text: String) -> Int? {
        let normalized = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "_", with: "")
            .lowercased()
        guard !normalized.isEmpty else {
            return nil
        }

        guard let regex = try? NSRegularExpression(pattern: #"^(\d+(?:\.\d+)?)\s*(k|m|million)?(?:\s*(?:tokens?|context|ctx|window))*$"#) else {
            return nil
        }

        let range = NSRange(normalized.startIndex..<normalized.endIndex, in: normalized)
        guard let match = regex.firstMatch(in: normalized, range: range),
              let valueRange = Range(match.range(at: 1), in: normalized),
              let value = Double(normalized[valueRange]) else {
            return nil
        }

        var multiplier = 1.0
        if match.numberOfRanges > 2,
           let unitRange = Range(match.range(at: 2), in: normalized) {
            let unit = normalized[unitRange]
            if unit == "k" {
                multiplier = 1_000
            } else if unit == "m" || unit == "million" {
                multiplier = 1_000_000
            }
        }

        let integer = Int(value * multiplier)
        return integer > 0 ? integer : nil
    }

    private func normalizedMetadataKeys(_ keys: [String]) -> Set<String> {
        Set(keys.map(normalizedMetadataKey))
    }

    private func normalizedMetadataKey(_ key: String) -> String {
        key
            .lowercased()
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: " ", with: "")
    }

    private func normalizedModelListID(_ id: String) -> String {
        var trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.lowercased().hasPrefix("models/") {
            trimmed = String(trimmed.dropFirst("models/".count))
        }
        return trimmed
    }

    func isSameContextModel(_ lhs: String, _ rhs: String) -> Bool {
        normalizedContextModelID(lhs) == normalizedContextModelID(rhs)
    }

    private func normalizedContextModelID(_ value: String) -> String {
        normalizedModelListID(value)
            .lowercased()
            .replacingOccurrences(of: "_", with: "-")
    }
}
