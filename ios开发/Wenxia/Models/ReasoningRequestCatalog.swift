import Foundation

enum ReasoningRequestStrategy: String, Codable, CaseIterable, Sendable {
    case openAIResponsesEffort
    case openAIChatEffort
    case openRouterChatReasoning
    case reasoningObjectEnabledToggle
    case qwenEnableThinking
    case thinkingTypeToggle
    case thinkingTypeWithEffort
    case thinkingBudgetTokens
    case adaptiveThinking
    case anthropicOutputConfigEffort
    case anthropicAdaptiveEffort
    case anthropicThinkingWithEffort
    case geminiThinkingLevel
    case geminiThinkingBudget
    case dashScopeEnableThinking
    case alwaysOnNoField

    var applicableProtocolModes: Set<APIProtocolMode> {
        switch self {
        case .openAIResponsesEffort:
            return [.responses]
        case .openAIChatEffort, .openRouterChatReasoning, .reasoningObjectEnabledToggle, .qwenEnableThinking,
             .thinkingTypeWithEffort, .thinkingBudgetTokens, .adaptiveThinking:
            return [.chatCompletions]
        case .thinkingTypeToggle:
            return [.chatCompletions, .anthropicMessages]
        case .anthropicOutputConfigEffort, .anthropicAdaptiveEffort, .anthropicThinkingWithEffort:
            return [.anthropicMessages]
        case .geminiThinkingLevel, .geminiThinkingBudget:
            return [.geminiGenerateContent]
        case .dashScopeEnableThinking:
            return [.dashScopeChat, .dashScopeMultimodalChat]
        case .alwaysOnNoField:
            return [.responses, .chatCompletions, .anthropicMessages, .geminiGenerateContent,
                    .dashScopeChat, .dashScopeMultimodalChat]
        }
    }

    var defaultProbeEfforts: [ReasoningEffort] {
        switch self {
        case .openAIResponsesEffort, .openAIChatEffort, .openRouterChatReasoning,
             .anthropicOutputConfigEffort, .anthropicAdaptiveEffort, .anthropicThinkingWithEffort:
            return [.none, .minimal, .low, .medium, .high, .xhigh, .max, .ultra, .extra]
        case .qwenEnableThinking, .thinkingTypeToggle, .thinkingBudgetTokens, .dashScopeEnableThinking:
            return [.none, .on]
        case .reasoningObjectEnabledToggle:
            return [.none, .on]
        case .thinkingTypeWithEffort:
            return [.none, .low, .medium, .high, .xhigh, .max, .extra]
        case .adaptiveThinking:
            return [.none, .auto]
        case .geminiThinkingLevel:
            return [.minimal, .low, .medium, .high, .extra]
        case .geminiThinkingBudget:
            return [.none, .auto]
        case .alwaysOnNoField:
            return []
        }
    }
}

/// 一次正式请求或探测请求要发送的思考字段。各 Client 只消费这个解析结果，不再自行猜服务商。
struct ResolvedReasoningRequest: Equatable, Sendable {
    let strategy: ReasoningRequestStrategy
    var rootReasoningEffort: String?
    var reasoningObjectEffort: String?
    var reasoningObjectEnabled: Bool?
    var enableThinking: Bool?
    var thinkingType: String?
    var thinkingBudgetTokens: Int?
    var outputConfigEffort: String?
    var geminiThinkingLevel: String?
    var geminiThinkingBudget: Int?
    var dashScopeEnableThinking: Bool?

    var sendsField: Bool {
        rootReasoningEffort != nil
            || reasoningObjectEffort != nil
            || reasoningObjectEnabled != nil
            || enableThinking != nil
            || thinkingType != nil
            || thinkingBudgetTokens != nil
            || outputConfigEffort != nil
            || geminiThinkingLevel != nil
            || geminiThinkingBudget != nil
            || dashScopeEnableThinking != nil
    }

    func applying(to body: inout [String: Any], protocolMode: APIProtocolMode) {
        guard strategy.applicableProtocolModes.contains(protocolMode) else {
            return
        }
        if let rootReasoningEffort {
            body["reasoning_effort"] = rootReasoningEffort
        }
        if reasoningObjectEffort != nil || reasoningObjectEnabled != nil {
            var reasoning: [String: Any] = [:]
            if let reasoningObjectEffort {
                reasoning["effort"] = reasoningObjectEffort
            }
            if let reasoningObjectEnabled {
                reasoning["enabled"] = reasoningObjectEnabled
            }
            body["reasoning"] = reasoning
        }
        if let enableThinking {
            body["enable_thinking"] = enableThinking
        }
        if thinkingType != nil || thinkingBudgetTokens != nil {
            var thinking: [String: Any] = [:]
            if let thinkingType {
                thinking["type"] = thinkingType
            }
            if let thinkingBudgetTokens {
                thinking["budget_tokens"] = thinkingBudgetTokens
            }
            body["thinking"] = thinking
        }
        if let outputConfigEffort {
            body["output_config"] = ["effort": outputConfigEffort]
        }
        if geminiThinkingLevel != nil || geminiThinkingBudget != nil {
            var generationConfig = body["generationConfig"] as? [String: Any] ?? [:]
            var thinkingConfig: [String: Any] = [:]
            if let geminiThinkingLevel {
                thinkingConfig["thinkingLevel"] = geminiThinkingLevel
            }
            if let geminiThinkingBudget {
                thinkingConfig["thinkingBudget"] = geminiThinkingBudget
            }
            generationConfig["thinkingConfig"] = thinkingConfig
            body["generationConfig"] = generationConfig
        }
        if let dashScopeEnableThinking {
            var parameters = body["parameters"] as? [String: Any] ?? [:]
            parameters["enable_thinking"] = dashScopeEnableThinking
            body["parameters"] = parameters
        }
    }
}

struct ReasoningRequestCatalogEntry: Sendable {
    let providerName: String
    let strategy: ReasoningRequestStrategy
    /// 非 nil 表示官方资料已确认这些可选项，可直接作为内置结论；nil 表示只确认字段结构，档位仍需探测。
    let verifiedEfforts: [ReasoningEffort]?
    let effortWireValues: [ReasoningEffort: String]

    func resolvedRequest(for effort: ReasoningEffort) -> ResolvedReasoningRequest? {
        let wireValue = effortWireValues[effort] ?? effort.rawValue
        return ReasoningRequestResolver.resolve(strategy: strategy, effort: effort, wireValue: wireValue)
    }
}

private struct ReasoningRequestProfile: Sendable {
    let providerName: String
    let baseURLs: Set<String>
    let protocolMode: APIProtocolMode
    let modelRules: [CapabilityModelRule]
    let strategy: ReasoningRequestStrategy
    let verifiedEfforts: [ReasoningEffort]?
    let effortWireValues: [ReasoningEffort: String]

    init(
        providerName: String,
        baseURLs: [String],
        protocolMode: APIProtocolMode,
        modelRules: [CapabilityModelRule],
        strategy: ReasoningRequestStrategy,
        verifiedEfforts: [ReasoningEffort]? = nil,
        effortWireValues: [ReasoningEffort: String] = [:]
    ) {
        self.providerName = providerName
        self.baseURLs = ProviderCapabilityCatalogMatcher.normalizedURLs(baseURLs)
        self.protocolMode = protocolMode
        self.modelRules = modelRules
        self.strategy = strategy
        self.verifiedEfforts = verifiedEfforts
        self.effortWireValues = effortWireValues
    }

    func entry(for identity: ProviderEndpointIdentity) -> ReasoningRequestCatalogEntry? {
        guard ProviderCapabilityCatalogMatcher.matches(
            identity,
            baseURLs: baseURLs,
            protocolMode: protocolMode,
            modelRules: modelRules
        ) else {
            return nil
        }
        return ReasoningRequestCatalogEntry(
            providerName: providerName,
            strategy: strategy,
            verifiedEfforts: verifiedEfforts,
            effortWireValues: effortWireValues
        )
    }
}

enum ReasoningRequestResolver {
    static func resolve(
        strategy: ReasoningRequestStrategy,
        effort: ReasoningEffort,
        wireValue: String? = nil
    ) -> ResolvedReasoningRequest? {
        let value = wireValue ?? effort.rawValue
        var request = ResolvedReasoningRequest(strategy: strategy)
        switch strategy {
        case .openAIResponsesEffort:
            // `.on` 是 UI 中“开启但使用模型默认等级”的标记。该策略没有
            // 独立的 enable 字段，默认等级应省略 reasoning 字段，而不是发送
            // 一个服务商通常不认识的 `reasoning_effort: on`。
            guard effort != .on else { return nil }
            request.reasoningObjectEffort = value
        case .openAIChatEffort:
            guard effort != .on else { return nil }
            request.rootReasoningEffort = value
        case .openRouterChatReasoning:
            guard effort != .on else { return nil }
            request.reasoningObjectEffort = value
        case .reasoningObjectEnabledToggle:
            request.reasoningObjectEnabled = effort != .none
        case .qwenEnableThinking:
            request.enableThinking = effort != .none
        case .thinkingTypeToggle:
            request.thinkingType = effort == .none ? "disabled" : "enabled"
        case .thinkingTypeWithEffort:
            if effort == .none {
                request.thinkingType = "disabled"
            } else {
                request.thinkingType = "enabled"
                if effort != .on {
                    request.rootReasoningEffort = value
                }
            }
        case .thinkingBudgetTokens:
            if effort != .none {
                request.thinkingBudgetTokens = 2_000
            }
        case .adaptiveThinking:
            request.thinkingType = effort == .none ? "disabled" : "adaptive"
        case .anthropicOutputConfigEffort:
            guard effort != .on else { return nil }
            request.outputConfigEffort = value
        case .anthropicAdaptiveEffort:
            request.thinkingType = effort == .none ? "disabled" : "adaptive"
            if effort != .none && effort != .auto && effort != .on {
                request.outputConfigEffort = value
            }
        case .anthropicThinkingWithEffort:
            request.thinkingType = effort == .none ? "disabled" : "enabled"
            if effort != .none && effort != .on {
                request.outputConfigEffort = value
            }
        case .geminiThinkingLevel:
            guard effort != .on && effort != .auto else { return nil }
            request.geminiThinkingLevel = value.uppercased()
        case .geminiThinkingBudget:
            request.geminiThinkingBudget = effort == .none ? 0 : -1
        case .dashScopeEnableThinking:
            request.dashScopeEnableThinking = effort != .none
        case .alwaysOnNoField:
            return nil
        }
        return request.sendsField ? request : nil
    }

    /// 第 269 条：思考强度选"强制"时用哪种传法。探测确认过的优先；没探测出来就用这种请求格式探测时排第一的那种
    /// （Responses 是 reasoning.effort；Chat Completions 按模型名，比如 deepseek- 开头是 thinking + reasoning_effort）。
    /// 第 285 条：Anthropic Messages 格式另有"开关"一行，按 `forcedSwitch` 定。
    static func forcedStrategy(for configuration: APIConfiguration, feature: ModelFeatureCapability) -> ReasoningRequestStrategy? {
        if offersForcedSwitch(configuration) {
            return forcedSwitch(feature: feature)
        }
        if let confirmed = feature.effectiveReasoningRequestStrategy, confirmed != .alwaysOnNoField {
            return confirmed
        }
        return probeCandidates(for: configuration).first
    }

    /// 第 285 条（11-28 用户："开关应该改成两个 开/自适应"）：Anthropic Messages 格式"强制"时的两种开关写法，按界面上的顺序。
    /// "开"发 thinking.type = enabled，"自适应"发 thinking.type = adaptive；两种都再加 output_config.effort。
    static let forcedSwitches: [ReasoningRequestStrategy] = [.anthropicThinkingWithEffort, .anthropicAdaptiveEffort]

    /// 只有 Anthropic Messages 格式同一个模型可能用到两种开关写法，别的格式只有"强度"一行。
    static func offersForcedSwitch(_ configuration: APIConfiguration) -> Bool {
        configuration.protocolMode == .anthropicMessages
    }

    /// 11-29 用户（"这个思考的两个字段 改成enable和ad啥的"）：选项直接写接口里 thinking.type 的原词。
    static func forcedSwitchTitle(_ strategy: ReasoningRequestStrategy) -> String {
        strategy == .anthropicAdaptiveEffort ? "adaptive" : "enabled"
    }

    /// "强制"时用哪种开关写法：自己选过的；没选过就按探测（内置表）确认能用的，两种都能用时自适应优先；
    /// 没探测过、都没确认就自适应（新模型只认自适应，11-28 那次 400 就是发了"开"）。
    static func forcedSwitch(feature: ModelFeatureCapability) -> ReasoningRequestStrategy {
        if let chosen = feature.forcedReasoningSwitch, forcedSwitches.contains(chosen) {
            return chosen
        }
        if let confirmed = feature.effectiveReasoningRequestStrategy, forcedSwitches.contains(confirmed) {
            return confirmed
        }
        let preferred: [ReasoningRequestStrategy] = [.anthropicAdaptiveEffort, .anthropicThinkingWithEffort]
        return preferred.first { feature.isReasoningStrategyConfirmed($0) } ?? .anthropicAdaptiveEffort
    }

    /// "强制"时能选的档：这种传法的全部标准档（就是探测时会试的那些），不管探没探到。
    static func forcedLevels(for configuration: APIConfiguration, feature: ModelFeatureCapability) -> [ReasoningEffort] {
        forcedStrategy(for: configuration, feature: feature)?.defaultProbeEfforts ?? []
    }

    /// "强制"时是哪一档：存着的在列表里就用它（"关闭"也算）；没有（比如刚从"自动"切过来）就 medium，再不然"开启"，再不然第一个不是"关闭"的。
    static func forcedLevel(current: String, levels: [ReasoningEffort]) -> ReasoningEffort? {
        if let stored = ReasoningEffort(rawValue: current), levels.contains(stored) {
            return stored
        }
        for preferred in [ReasoningEffort.medium, .on] where levels.contains(preferred) {
            return preferred
        }
        return levels.first { $0 != .none } ?? levels.first
    }

    /// "强制"时这一档实际发什么：内置表里有同一种传法就用表里的写法，不然按标准写法。
    static func forcedRequest(for configuration: APIConfiguration, feature: ModelFeatureCapability, effort: ReasoningEffort) -> ResolvedReasoningRequest? {
        guard let strategy = forcedStrategy(for: configuration, feature: feature) else {
            return nil
        }
        if let catalog = configuration.reasoningRequestCatalogEntry, catalog.strategy == strategy {
            return catalog.resolvedRequest(for: effort)
        }
        return resolve(strategy: strategy, effort: effort)
    }

    static func probeCandidates(for configuration: APIConfiguration) -> [ReasoningRequestStrategy] {
        let model = configuration.model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch configuration.protocolMode {
        case .responses:
            return [.openAIResponsesEffort]
        case .chatCompletions:
            var preferred: [ReasoningRequestStrategy] = []
            if model.hasPrefix("qwen") || model.hasPrefix("qwq") || model.hasPrefix("qvq") {
                preferred.append(.qwenEnableThinking)
            }
            if model == "baichuan-m2" || model == "baichuan-m3" {
                preferred.append(.thinkingBudgetTokens)
            }
            if model.hasPrefix("kimi-k2") {
                preferred.append(.thinkingTypeToggle)
            }
            if model.hasPrefix("glm-") || model.hasPrefix("deepseek-") {
                preferred.append(.thinkingTypeWithEffort)
                preferred.append(.thinkingTypeToggle)
            }
            if model.hasPrefix("minimax-") {
                preferred.append(.adaptiveThinking)
            }
            preferred.append(contentsOf: [
                .openAIChatEffort,
                .openRouterChatReasoning,
                .reasoningObjectEnabledToggle,
                .qwenEnableThinking,
                .thinkingTypeWithEffort,
                .thinkingTypeToggle,
                .thinkingBudgetTokens,
                .adaptiveThinking
            ])
            var seen = Set<ReasoningRequestStrategy>()
            return preferred.filter { seen.insert($0).inserted }
        case .anthropicMessages:
            // 第 285 条：先试"自适应"再试"开"（新模型只认自适应）。探测时这两种先各发一个请求看哪种能用，见 ParameterProbeEngine。
            return [
                .anthropicAdaptiveEffort,
                .anthropicThinkingWithEffort,
                .anthropicOutputConfigEffort,
                .thinkingTypeToggle
            ]
        case .geminiGenerateContent:
            return model.hasPrefix("gemini-2.5")
                ? [.geminiThinkingBudget, .geminiThinkingLevel]
                : [.geminiThinkingLevel, .geminiThinkingBudget]
        case .dashScopeChat, .dashScopeMultimodalChat:
            return [.dashScopeEnableThinking]
        case .imageGenerations, .geminiImageGeneration, .dashScopeQwenImage, .dashScopeImage:
            return []
        }
    }
}

enum ReasoningRequestCatalog {
    private static let openAIResponsesURLs = [
        "https://api.openai.com", "https://api.openai.com/v1", "https://api.openai.com/v1/responses"
    ]
    private static let openAIChatURLs = [
        "https://api.openai.com", "https://api.openai.com/v1", "https://api.openai.com/v1/chat/completions"
    ]
    private static let dashScopeCompatibleURLs = [
        "https://dashscope.aliyuncs.com/compatible-mode/v1",
        "https://dashscope-intl.aliyuncs.com/compatible-mode/v1",
        "https://dashscope-us.aliyuncs.com/compatible-mode/v1"
    ]
    private static let dashScopeNativeURLs = [
        "https://dashscope.aliyuncs.com", "https://dashscope.aliyuncs.com/api/v1",
        "https://dashscope-intl.aliyuncs.com", "https://dashscope-intl.aliyuncs.com/api/v1",
        "https://dashscope-us.aliyuncs.com", "https://dashscope-us.aliyuncs.com/api/v1"
    ]
    private static let mimoOpenAIBaseURLs = [
        "https://api.xiaomimimo.com/v1",
        "https://token-plan-cn.xiaomimimo.com/v1",
        "https://token-plan-sgp.xiaomimimo.com/v1",
        "https://token-plan-ams.xiaomimimo.com/v1"
    ]
    private static let mimoAnthropicBaseURLs = [
        "https://api.xiaomimimo.com/anthropic",
        "https://token-plan-cn.xiaomimimo.com/anthropic",
        "https://token-plan-sgp.xiaomimimo.com/anthropic",
        "https://token-plan-ams.xiaomimimo.com/anthropic"
    ]
    private static let anthropicURLs = [
        "https://api.anthropic.com", "https://api.anthropic.com/v1", "https://api.anthropic.com/v1/messages"
    ]
    private static let geminiURLs = [
        "https://generativelanguage.googleapis.com",
        "https://generativelanguage.googleapis.com/v1beta",
        "https://generativelanguage.googleapis.com/v1"
    ]
    private static let profiles: [ReasoningRequestProfile] = [
        // 第 113 条（10-30 按 OpenAI 官方模型页）：Astra、Sol 没有 none；Terra、Luna 有。
        // 第 261 条（11-24 同一处）：gpt-6.2-astra、gpt-6.2-sol 也是 low～max、不收 none。
        .init(
            providerName: "OpenAI GPT-6 Astra / Sol Responses",
            baseURLs: openAIResponsesURLs,
            protocolMode: .responses,
            modelRules: [.exact("gpt-6.2-astra"), .exact("gpt-6.2-sol"), .exact("gpt-6-astra"), .exact("gpt-6.1-sol")],
            strategy: .openAIResponsesEffort,
            verifiedEfforts: [.low, .medium, .high, .xhigh, .max]
        ),
        .init(
            providerName: "OpenAI GPT-6 Astra / Sol Chat",
            baseURLs: openAIChatURLs,
            protocolMode: .chatCompletions,
            modelRules: [.exact("gpt-6.2-astra"), .exact("gpt-6.2-sol"), .exact("gpt-6-astra"), .exact("gpt-6.1-sol")],
            strategy: .openAIChatEffort,
            verifiedEfforts: [.low, .medium, .high, .xhigh, .max]
        ),
        .init(
            providerName: "OpenAI GPT-6 Terra / Luna Responses",
            baseURLs: openAIResponsesURLs,
            protocolMode: .responses,
            modelRules: [.exact("gpt-6.1-terra"), .exact("gpt-6-luna")],
            strategy: .openAIResponsesEffort,
            verifiedEfforts: [.none, .low, .medium, .high, .xhigh, .max]
        ),
        .init(
            providerName: "OpenAI GPT-6 Terra / Luna Chat",
            baseURLs: openAIChatURLs,
            protocolMode: .chatCompletions,
            modelRules: [.exact("gpt-6.1-terra"), .exact("gpt-6-luna")],
            strategy: .openAIChatEffort,
            verifiedEfforts: [.none, .low, .medium, .high, .xhigh, .max]
        ),
        .init(
            providerName: "OpenAI GPT-5.6 Responses",
            baseURLs: openAIResponsesURLs,
            protocolMode: .responses,
            modelRules: [.exact("gpt-5.6"), .prefix("gpt-5.6-")],
            strategy: .openAIResponsesEffort,
            verifiedEfforts: [.none, .low, .medium, .high, .xhigh, .max]
        ),
        .init(
            providerName: "OpenAI GPT-5.6 Chat",
            baseURLs: openAIChatURLs,
            protocolMode: .chatCompletions,
            modelRules: [.exact("gpt-5.6"), .prefix("gpt-5.6-")],
            strategy: .openAIChatEffort,
            verifiedEfforts: [.none, .low, .medium, .high, .xhigh, .max]
        ),
        .init(
            providerName: "OpenRouter Chat",
            baseURLs: ["https://openrouter.ai/api/v1", "https://openrouter.ai/api/v1/chat/completions"],
            protocolMode: .chatCompletions,
            modelRules: [.prefix("")],
            strategy: .openRouterChatReasoning
        ),
        .init(
            providerName: "阿里云百炼 Qwen Responses",
            baseURLs: ProviderCapabilityCatalogMatcher.endpointVariants(dashScopeCompatibleURLs, suffix: "/responses"),
            protocolMode: .responses,
            modelRules: [.prefix("qwen"), .prefix("qwq"), .prefix("qvq")],
            strategy: .openAIResponsesEffort,
            verifiedEfforts: [.none, .minimal, .low, .medium, .high]
        ),
        .init(
            providerName: "阿里云百炼 Qwen Chat",
            baseURLs: ProviderCapabilityCatalogMatcher.endpointVariants(dashScopeCompatibleURLs, suffix: "/chat/completions"),
            protocolMode: .chatCompletions,
            modelRules: [.prefix("qwen"), .prefix("qwq"), .prefix("qvq")],
            strategy: .qwenEnableThinking,
            verifiedEfforts: [.none, .on]
        ),
        .init(
            providerName: "阿里云百炼 Qwen 原生",
            baseURLs: dashScopeNativeURLs,
            protocolMode: .dashScopeChat,
            modelRules: [.prefix("qwen"), .prefix("qwq"), .prefix("qvq")],
            strategy: .dashScopeEnableThinking,
            verifiedEfforts: [.none, .on]
        ),
        .init(
            providerName: "阿里云百炼 Qwen 原生多模态",
            baseURLs: dashScopeNativeURLs,
            protocolMode: .dashScopeMultimodalChat,
            modelRules: [.prefix("qwen"), .prefix("qwq"), .prefix("qvq")],
            strategy: .dashScopeEnableThinking,
            verifiedEfforts: [.none, .on]
        ),
        .init(
            providerName: "Anthropic Claude Fable 5",
            baseURLs: ["https://api.anthropic.com", "https://api.anthropic.com/v1", "https://api.anthropic.com/v1/messages"],
            protocolMode: .anthropicMessages,
            modelRules: [.exact("claude-fable-5"), .exact("claude-fable-5-1"), .exact("claude-fable-5-2")],
            strategy: .anthropicAdaptiveEffort,
            verifiedEfforts: [.low, .medium, .high, .xhigh, .max]
        ),
        .init(
            providerName: "Anthropic Claude Mythos 5",
            baseURLs: ["https://api.anthropic.com", "https://api.anthropic.com/v1", "https://api.anthropic.com/v1/messages"],
            protocolMode: .anthropicMessages,
            modelRules: [.exact("claude-mythos-5"), .exact("claude-mythos-5-1"), .exact("claude-mythos-5-2")],
            strategy: .anthropicAdaptiveEffort,
            verifiedEfforts: [.low, .medium, .high, .xhigh, .max]
        ),
        .init(
            providerName: "Anthropic Claude Mythos Preview",
            baseURLs: ["https://api.anthropic.com", "https://api.anthropic.com/v1", "https://api.anthropic.com/v1/messages"],
            protocolMode: .anthropicMessages,
            modelRules: [.exact("claude-mythos-preview")],
            strategy: .anthropicAdaptiveEffort,
            verifiedEfforts: [.low, .medium, .high, .xhigh, .max]
        ),
        // 第 113 条（10-30 按 Anthropic 官方模型说明）：Opus 5.5 关不掉思考；Sonnet 5.5 发 disabled 会 400；
        // Haiku 5.5 能关（强度 high 及以下），强度 low～max（官方没写有没有 xhigh，先不列）。
        .init(
            providerName: "Anthropic Claude Opus 5.5",
            baseURLs: anthropicURLs,
            protocolMode: .anthropicMessages,
            modelRules: [.exact("claude-opus-5-5")],
            strategy: .anthropicAdaptiveEffort,
            verifiedEfforts: [.low, .medium, .high, .xhigh, .max]
        ),
        .init(
            providerName: "Anthropic Claude Sonnet 5.5",
            baseURLs: anthropicURLs,
            protocolMode: .anthropicMessages,
            modelRules: [.exact("claude-sonnet-5-5")],
            strategy: .anthropicAdaptiveEffort,
            verifiedEfforts: [.low, .medium, .high, .xhigh, .max]
        ),
        .init(
            providerName: "Anthropic Claude Haiku 5.5",
            baseURLs: anthropicURLs,
            protocolMode: .anthropicMessages,
            modelRules: [.exact("claude-haiku-5-5")],
            strategy: .anthropicAdaptiveEffort,
            verifiedEfforts: [.none, .low, .medium, .high, .max]
        ),
        .init(
            providerName: "Anthropic Claude Opus 5",
            baseURLs: ["https://api.anthropic.com", "https://api.anthropic.com/v1", "https://api.anthropic.com/v1/messages"],
            protocolMode: .anthropicMessages,
            modelRules: [.exact("claude-opus-5")],
            strategy: .anthropicAdaptiveEffort,
            verifiedEfforts: [.none, .low, .medium, .high, .xhigh, .max]
        ),
        .init(
            providerName: "Anthropic Claude Sonnet 5",
            baseURLs: ["https://api.anthropic.com", "https://api.anthropic.com/v1", "https://api.anthropic.com/v1/messages"],
            protocolMode: .anthropicMessages,
            modelRules: [.exact("claude-sonnet-5")],
            strategy: .anthropicAdaptiveEffort,
            verifiedEfforts: [.none, .low, .medium, .high, .xhigh, .max]
        ),
        .init(
            providerName: "DeepSeek V4 Responses",
            baseURLs: ["https://api.deepseek.com", "https://api.deepseek.com/v1", "https://api.deepseek.com/v1/responses"],
            protocolMode: .responses,
            modelRules: [.prefix("deepseek-v4-"), .exact("deepseek-flash")],
            strategy: .openAIResponsesEffort,
            verifiedEfforts: [.none, .low, .high, .max]
        ),
        .init(
            providerName: "DeepSeek V4",
            baseURLs: ["https://api.deepseek.com", "https://api.deepseek.com/v1", "https://api.deepseek.com/v1/chat/completions"],
            protocolMode: .chatCompletions,
            modelRules: [.prefix("deepseek-v4-"), .exact("deepseek-flash")],
            strategy: .thinkingTypeWithEffort,
            verifiedEfforts: [.none, .low, .high, .max]
        ),
        .init(
            providerName: "DeepSeek V4 Anthropic",
            baseURLs: ["https://api.deepseek.com/anthropic", "https://api.deepseek.com/anthropic/v1/messages"],
            protocolMode: .anthropicMessages,
            modelRules: [.prefix("deepseek-v4-"), .exact("deepseek-flash")],
            strategy: .anthropicThinkingWithEffort,
            verifiedEfforts: [.none, .low, .high, .max]
        ),
        .init(
            providerName: "GLM-5.3",
            baseURLs: [
                "https://open.bigmodel.cn/api/paas/v4",
                "https://open.bigmodel.cn/api/paas/v4/chat/completions",
                "https://api.z.ai/api/paas/v4",
                "https://api.z.ai/api/paas/v4/chat/completions",
                "https://open.bigmodel.cn/api/coding/paas/v4",
                "https://open.bigmodel.cn/api/coding/paas/v4/chat/completions",
                "https://api.z.ai/api/coding/paas/v4",
                "https://api.z.ai/api/coding/paas/v4/chat/completions"
            ],
            protocolMode: .chatCompletions,
            modelRules: [.exact("glm-5.3"), .exact("glm-5.3[1m]")],
            strategy: .thinkingTypeWithEffort,
            verifiedEfforts: [.low, .high, .max]
        ),
        .init(
            providerName: "GLM-5.2",
            baseURLs: ["https://open.bigmodel.cn/api/paas/v4", "https://open.bigmodel.cn/api/paas/v4/chat/completions", "https://api.z.ai/api/paas/v4", "https://api.z.ai/api/paas/v4/chat/completions"],
            protocolMode: .chatCompletions,
            modelRules: [.prefix("glm-5.2")],
            strategy: .thinkingTypeWithEffort,
            verifiedEfforts: [.none, .high, .max]
        ),
        .init(
            providerName: "GLM 思考开关",
            baseURLs: ["https://open.bigmodel.cn/api/paas/v4", "https://open.bigmodel.cn/api/paas/v4/chat/completions", "https://api.z.ai/api/paas/v4", "https://api.z.ai/api/paas/v4/chat/completions"],
            protocolMode: .chatCompletions,
            modelRules: [.prefix("glm-5"), .prefix("glm-4.7"), .prefix("glm-4.6"), .prefix("glm-4.5")],
            strategy: .thinkingTypeToggle,
            verifiedEfforts: [.none, .on]
        ),
        .init(
            providerName: "Kimi K3",
            baseURLs: ["https://api.moonshot.cn/v1", "https://api.moonshot.cn/v1/chat/completions", "https://api.moonshot.ai/v1", "https://api.moonshot.ai/v1/chat/completions"],
            protocolMode: .chatCompletions,
            modelRules: [.exact("kimi-k3"), .exact("kimi-k3.1-pro")],
            strategy: .openAIChatEffort,
            verifiedEfforts: [.low, .high, .max]
        ),
        .init(
            providerName: "Kimi K2 Thinking",
            baseURLs: ["https://api.moonshot.cn/v1", "https://api.moonshot.cn/v1/chat/completions", "https://api.moonshot.ai/v1", "https://api.moonshot.ai/v1/chat/completions"],
            protocolMode: .chatCompletions,
            modelRules: [.prefix("kimi-k2.6"), .exact("kimi-k2.5")],
            strategy: .thinkingTypeToggle,
            verifiedEfforts: [.none, .on]
        ),
        .init(
            providerName: "Kimi K2.7 Code",
            baseURLs: ["https://api.moonshot.cn/v1", "https://api.moonshot.cn/v1/chat/completions", "https://api.moonshot.ai/v1", "https://api.moonshot.ai/v1/chat/completions"],
            protocolMode: .chatCompletions,
            modelRules: [.prefix("kimi-k2.7-code")],
            strategy: .alwaysOnNoField,
            verifiedEfforts: []
        ),
        .init(
            providerName: "Xiaomi MiMo V2.5",
            baseURLs: ProviderCapabilityCatalogMatcher.endpointVariants(
                mimoOpenAIBaseURLs,
                suffix: "/chat/completions"
            ),
            protocolMode: .chatCompletions,
            modelRules: [.exact("mimo-v2.5"), .exact("mimo-v2.5-pro")],
            strategy: .thinkingTypeToggle,
            verifiedEfforts: [.none, .on]
        ),
        .init(
            providerName: "Xiaomi MiMo V2.5 Responses",
            baseURLs: ProviderCapabilityCatalogMatcher.endpointVariants(
                mimoOpenAIBaseURLs,
                suffix: "/responses"
            ),
            protocolMode: .responses,
            modelRules: [.exact("mimo-v2.5"), .exact("mimo-v2.5-pro")],
            strategy: .openAIResponsesEffort,
            verifiedEfforts: [.none, .low, .medium, .high]
        ),
        .init(
            providerName: "Xiaomi MiMo V2.5 Anthropic",
            baseURLs: ProviderCapabilityCatalogMatcher.endpointVariants(
                mimoAnthropicBaseURLs,
                suffix: "/v1/messages"
            ),
            protocolMode: .anthropicMessages,
            modelRules: [.exact("mimo-v2.5"), .exact("mimo-v2.5-pro")],
            strategy: .thinkingTypeToggle,
            verifiedEfforts: [.none, .on]
        ),
        .init(
            providerName: "百川 M2/M3",
            baseURLs: ["https://api.baichuan-ai.com/v1", "https://api.baichuan-ai.com/v1/chat/completions"],
            protocolMode: .chatCompletions,
            modelRules: [.exact("Baichuan-M2"), .exact("Baichuan-M3")],
            strategy: .thinkingBudgetTokens,
            verifiedEfforts: [.none, .on]
        ),
        .init(
            providerName: "MiniMax M3 Chat",
            baseURLs: ["https://api.minimaxi.com/v1", "https://api.minimaxi.com/v1/chat/completions", "https://api.minimax.io/v1", "https://api.minimax.io/v1/chat/completions"],
            protocolMode: .chatCompletions,
            modelRules: [.exact("minimax-m3")],
            strategy: .adaptiveThinking,
            verifiedEfforts: [.none, .auto]
        ),
        .init(
            providerName: "MiniMax M3 Responses",
            baseURLs: ["https://api.minimaxi.com/v1", "https://api.minimaxi.com/v1/responses", "https://api.minimax.io/v1", "https://api.minimax.io/v1/responses"],
            protocolMode: .responses,
            modelRules: [.exact("minimax-m3")],
            strategy: .openAIResponsesEffort,
            verifiedEfforts: [.none, .auto],
            effortWireValues: [.auto: "minimal"]
        ),
        // 第 261 条（11-24 按 MiniMax 官方 Anthropic 接口页）：M3.1-Flash 思考强制开（disabled 会 400），
        // `output_config.effort` low / medium / high / xhigh / max，不填是 max。别的格式没查，先只写这一个。
        .init(
            providerName: "MiniMax M3.1 Flash Anthropic",
            baseURLs: ["https://api.minimaxi.com/anthropic", "https://api.minimaxi.com/anthropic/v1/messages", "https://api.minimax.io/anthropic", "https://api.minimax.io/anthropic/v1/messages"],
            protocolMode: .anthropicMessages,
            modelRules: [.exact("minimax-m3.1-flash")],
            strategy: .anthropicAdaptiveEffort,
            verifiedEfforts: [.low, .medium, .high, .xhigh, .max]
        ),
        .init(
            providerName: "MiniMax M3 Anthropic",
            baseURLs: ["https://api.minimaxi.com/anthropic", "https://api.minimaxi.com/anthropic/v1/messages", "https://api.minimax.io/anthropic", "https://api.minimax.io/anthropic/v1/messages"],
            protocolMode: .anthropicMessages,
            modelRules: [.exact("minimax-m3")],
            strategy: .anthropicAdaptiveEffort,
            verifiedEfforts: [.none, .auto]
        ),
        // 第 113 条（10-30 按 Gemini 官方 Thinking 页）：这几个思考都关不掉，档位按官方表。
        // 第 261 条（11-24 同一页）：Gemini 4 Carbon 是 low / medium / high；Neon、Hydrogen 多一档 xhigh（接口值 XHIGH）；Gemini 4 都没有 minimal。
        .init(
            providerName: "Gemini 4 Argon / Carbon / 3.8 Flash / 3.1 Pro",
            baseURLs: geminiURLs,
            protocolMode: .geminiGenerateContent,
            modelRules: [.exact("gemini-4-argon"), .exact("gemini-4-carbon"), .exact("gemini-3.8-flash"), .exact("gemini-3.1-pro-preview")],
            strategy: .geminiThinkingLevel,
            verifiedEfforts: [.low, .medium, .high]
        ),
        .init(
            providerName: "Gemini 4 Neon / Hydrogen",
            baseURLs: geminiURLs,
            protocolMode: .geminiGenerateContent,
            modelRules: [.exact("gemini-4-neon"), .exact("gemini-4-hydrogen")],
            strategy: .geminiThinkingLevel,
            verifiedEfforts: [.low, .medium, .high, .xhigh]
        ),
        .init(
            providerName: "Gemini 3.5 Flash-Lite / 3 Flash",
            baseURLs: geminiURLs,
            protocolMode: .geminiGenerateContent,
            modelRules: [.exact("gemini-3.5-flash-lite"), .exact("gemini-3-flash-preview")],
            strategy: .geminiThinkingLevel,
            verifiedEfforts: [.minimal, .low, .medium, .high]
        ),
        .init(
            providerName: "Gemini 3.7 Flash",
            baseURLs: ["https://generativelanguage.googleapis.com", "https://generativelanguage.googleapis.com/v1beta", "https://generativelanguage.googleapis.com/v1"],
            protocolMode: .geminiGenerateContent,
            modelRules: [.exact("gemini-3.7-flash")],
            strategy: .geminiThinkingLevel,
            verifiedEfforts: [.low, .medium, .high]
        ),
        .init(
            providerName: "Gemini 3.6 Flash",
            baseURLs: ["https://generativelanguage.googleapis.com", "https://generativelanguage.googleapis.com/v1beta", "https://generativelanguage.googleapis.com/v1"],
            protocolMode: .geminiGenerateContent,
            modelRules: [.exact("gemini-3.6-flash")],
            strategy: .geminiThinkingLevel,
            verifiedEfforts: [.minimal, .low, .medium, .high]
        ),
        .init(
            providerName: "Gemini 2.5",
            baseURLs: ["https://generativelanguage.googleapis.com", "https://generativelanguage.googleapis.com/v1beta", "https://generativelanguage.googleapis.com/v1"],
            protocolMode: .geminiGenerateContent,
            modelRules: [.prefix("gemini-2.5")],
            strategy: .geminiThinkingBudget,
            verifiedEfforts: [.none, .auto]
        ),
        // 第 261 条（11-24 按 xAI 官方推理页）：grok-4.7 和 4.6 一样 `reasoning_effort` low / medium / high / xhigh，默认 high，关不掉。
        .init(
            providerName: "xAI Grok 4.6 Responses",
            baseURLs: ["https://api.x.ai", "https://api.x.ai/v1", "https://api.x.ai/v1/responses"],
            protocolMode: .responses,
            modelRules: [.exact("grok-4.7"), .exact("grok-4.6")],
            strategy: .openAIResponsesEffort,
            verifiedEfforts: [.low, .medium, .high, .xhigh]
        ),
        .init(
            providerName: "xAI Grok 4.6 Chat",
            baseURLs: ["https://api.x.ai", "https://api.x.ai/v1", "https://api.x.ai/v1/chat/completions"],
            protocolMode: .chatCompletions,
            modelRules: [.exact("grok-4.7"), .exact("grok-4.6")],
            strategy: .openAIChatEffort,
            verifiedEfforts: [.low, .medium, .high, .xhigh]
        ),
        .init(
            providerName: "xAI Grok 3 Mini",
            baseURLs: ["https://api.x.ai", "https://api.x.ai/v1", "https://api.x.ai/v1/chat/completions"],
            protocolMode: .chatCompletions,
            modelRules: [.prefix("grok-3-mini")],
            strategy: .openAIChatEffort,
            verifiedEfforts: [.low, .medium, .high]
        )
    ]

    static func entry(for configuration: APIConfiguration) -> ReasoningRequestCatalogEntry? {
        let identity = ProviderCapabilityCatalogMatcher.identity(for: configuration)
        for profile in profiles {
            if let entry = profile.entry(for: identity) {
                return entry
            }
        }
        return dashScopeWorkspaceEntry(identity)
    }

    private static func dashScopeWorkspaceEntry(_ identity: ProviderEndpointIdentity) -> ReasoningRequestCatalogEntry? {
        guard identity.model.hasPrefix("qwen") || identity.model.hasPrefix("qwq") || identity.model.hasPrefix("qvq") else {
            return nil
        }
        switch identity.protocolMode {
        case .responses where ProviderCapabilityCatalogMatcher.isDashScopeWorkspaceURL(
            identity.baseURL,
            allowedPaths: ["/compatible-mode/v1", "/compatible-mode/v1/responses"]
        ):
            return ReasoningRequestCatalogEntry(
                providerName: "阿里云百炼业务空间 Responses",
                strategy: .openAIResponsesEffort,
                verifiedEfforts: [.none, .minimal, .low, .medium, .high],
                effortWireValues: [:]
            )
        case .chatCompletions where ProviderCapabilityCatalogMatcher.isDashScopeWorkspaceURL(
            identity.baseURL,
            allowedPaths: ["/compatible-mode/v1", "/compatible-mode/v1/chat/completions"]
        ):
            return ReasoningRequestCatalogEntry(
                providerName: "阿里云百炼业务空间 Chat",
                strategy: .qwenEnableThinking,
                verifiedEfforts: [.none, .on],
                effortWireValues: [:]
            )
        case .dashScopeChat where ProviderCapabilityCatalogMatcher.isDashScopeWorkspaceURL(
            identity.baseURL,
            allowedPaths: ["/api/v1", "/api/v1/services/aigc/text-generation/generation"]
        ):
            return ReasoningRequestCatalogEntry(
                providerName: "阿里云百炼业务空间原生文本",
                strategy: .dashScopeEnableThinking,
                verifiedEfforts: [.none, .on],
                effortWireValues: [:]
            )
        case .dashScopeMultimodalChat where ProviderCapabilityCatalogMatcher.isDashScopeWorkspaceURL(
            identity.baseURL,
            allowedPaths: ["/api/v1", "/api/v1/services/aigc/multimodal-generation/generation"]
        ):
            return ReasoningRequestCatalogEntry(
                providerName: "阿里云百炼业务空间原生多模态",
                strategy: .dashScopeEnableThinking,
                verifiedEfforts: [.none, .on],
                effortWireValues: [:]
            )
        default:
            return nil
        }
    }
}

private extension ResolvedReasoningRequest {
    init(strategy: ReasoningRequestStrategy) {
        self.init(
            strategy: strategy,
            rootReasoningEffort: nil,
            reasoningObjectEffort: nil,
            reasoningObjectEnabled: nil,
            enableThinking: nil,
            thinkingType: nil,
            thinkingBudgetTokens: nil,
            outputConfigEffort: nil,
            geminiThinkingLevel: nil,
            geminiThinkingBudget: nil,
            dashScopeEnableThinking: nil
        )
    }
}

extension APIConfiguration {
    var reasoningRequestCatalogEntry: ReasoningRequestCatalogEntry? {
        ReasoningRequestCatalog.entry(for: self)
    }
}
