import Foundation

struct ImageGenerationSettings: Codable, Equatable, Sendable {
    var size: String
    var quality: String
    var background: String
    var outputFormat: String
    var count: Int

    static let defaults = ImageGenerationSettings(
        size: "1024x1024",
        quality: "auto",
        background: "auto",
        outputFormat: "png",
        count: 1
    )

    enum CodingKeys: String, CodingKey {
        case size
        case quality
        case background
        case outputFormat
        case count
    }

    init(
        size: String,
        quality: String,
        background: String,
        outputFormat: String,
        count: Int
    ) {
        self.size = size
        self.quality = quality
        self.background = background
        self.outputFormat = outputFormat
        self.count = count
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        size = try container.decodeIfPresent(String.self, forKey: .size) ?? Self.defaults.size
        quality = try container.decodeIfPresent(String.self, forKey: .quality) ?? Self.defaults.quality
        background = try container.decodeIfPresent(String.self, forKey: .background) ?? Self.defaults.background
        outputFormat = try container.decodeIfPresent(String.self, forKey: .outputFormat) ?? Self.defaults.outputFormat
        count = try container.decodeIfPresent(Int.self, forKey: .count) ?? Self.defaults.count
    }
}

enum ContextWindowMetadataSource: String, Codable, Hashable, Sendable {
    case requestFeedback
    case endpointCatalog
    case catalog
    case thirdPartyCatalog
    case familyEstimate
}

enum DashScopeGenerationEndpointKind: String, Codable, Hashable, Sendable {
    case text
    case multimodal
    case unknown

    var usesMultimodalEndpoint: Bool {
        self == .multimodal
    }
}

struct DashScopeEndpointTokenLimits: Codable, Equatable, Hashable, Sendable {
    var contextWindowTokens: Int?
    var outputTokenLimit: Int?

    init(contextWindowTokens: Int? = nil, outputTokenLimit: Int? = nil) {
        self.contextWindowTokens = contextWindowTokens
        self.outputTokenLimit = outputTokenLimit
    }

    var isEmpty: Bool {
        contextWindowTokens == nil && outputTokenLimit == nil
    }

    func sanitized() -> DashScopeEndpointTokenLimits {
        DashScopeEndpointTokenLimits(
            contextWindowTokens: contextWindowTokens.flatMap { $0 > 0 ? $0 : nil },
            outputTokenLimit: outputTokenLimit.flatMap { $0 > 0 ? $0 : nil }
        )
    }
}

struct DiscoveredModelMetadata: Codable, Equatable, Hashable, Sendable {
    var contextWindowTokens: Int?
    var outputTokenLimit: Int?
    var contextWindowSource: ContextWindowMetadataSource?
    var requestModalities: [String]
    var features: [String]
    var dashScopeEndpointFeedback: [DashScopeGenerationEndpointKind: DashScopeEndpointTokenLimits]
    var confirmedDashScopeEndpointKind: DashScopeGenerationEndpointKind?

    enum CodingKeys: String, CodingKey {
        case contextWindowTokens
        case outputTokenLimit
        case contextWindowSource
        case requestModalities
        case features
        case dashScopeEndpointFeedback
        case confirmedDashScopeEndpointKind
    }

    init(
        contextWindowTokens: Int? = nil,
        outputTokenLimit: Int? = nil,
        contextWindowSource: ContextWindowMetadataSource? = nil,
        requestModalities: [String] = [],
        features: [String] = [],
        dashScopeEndpointFeedback: [DashScopeGenerationEndpointKind: DashScopeEndpointTokenLimits] = [:],
        confirmedDashScopeEndpointKind: DashScopeGenerationEndpointKind? = nil
    ) {
        self.contextWindowTokens = contextWindowTokens
        self.outputTokenLimit = outputTokenLimit
        self.contextWindowSource = contextWindowSource
        self.requestModalities = requestModalities
        self.features = features
        self.dashScopeEndpointFeedback = dashScopeEndpointFeedback
        self.confirmedDashScopeEndpointKind = confirmedDashScopeEndpointKind
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        contextWindowTokens = try container.decodeIfPresent(Int.self, forKey: .contextWindowTokens)
        outputTokenLimit = try container.decodeIfPresent(Int.self, forKey: .outputTokenLimit)
        if let source = try container.decodeIfPresent(String.self, forKey: .contextWindowSource) {
            contextWindowSource = ContextWindowMetadataSource(rawValue: source)
        } else {
            contextWindowSource = nil
        }
        requestModalities = try container.decodeIfPresent([String].self, forKey: .requestModalities) ?? []
        features = try container.decodeIfPresent([String].self, forKey: .features) ?? []
        dashScopeEndpointFeedback = try container.decodeIfPresent(
            [DashScopeGenerationEndpointKind: DashScopeEndpointTokenLimits].self,
            forKey: .dashScopeEndpointFeedback
        ) ?? [:]
        confirmedDashScopeEndpointKind = try container.decodeIfPresent(
            DashScopeGenerationEndpointKind.self,
            forKey: .confirmedDashScopeEndpointKind
        )
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(contextWindowTokens, forKey: .contextWindowTokens)
        try container.encodeIfPresent(outputTokenLimit, forKey: .outputTokenLimit)
        try container.encodeIfPresent(contextWindowSource?.rawValue, forKey: .contextWindowSource)
        if !requestModalities.isEmpty {
            try container.encode(requestModalities, forKey: .requestModalities)
        }
        if !features.isEmpty {
            try container.encode(features, forKey: .features)
        }
        if !dashScopeEndpointFeedback.isEmpty {
            try container.encode(dashScopeEndpointFeedback, forKey: .dashScopeEndpointFeedback)
        }
        try container.encodeIfPresent(confirmedDashScopeEndpointKind, forKey: .confirmedDashScopeEndpointKind)
    }

    var isEmpty: Bool {
        contextWindowTokens == nil
            && outputTokenLimit == nil
            && requestModalities.isEmpty
            && features.isEmpty
            && dashScopeEndpointFeedback.isEmpty
            && confirmedDashScopeEndpointKind == nil
    }

    func sanitized() -> DiscoveredModelMetadata {
        let contextWindowTokens = Self.positiveTokenLimit(contextWindowTokens)
        let endpointFeedback = dashScopeEndpointFeedback.reduce(
            into: [DashScopeGenerationEndpointKind: DashScopeEndpointTokenLimits]()
        ) { result, item in
            guard item.key != .unknown else {
                return
            }
            let limits = item.value.sanitized()
            if !limits.isEmpty {
                result[item.key] = limits
            }
        }
        return DiscoveredModelMetadata(
            contextWindowTokens: contextWindowTokens,
            outputTokenLimit: Self.positiveTokenLimit(outputTokenLimit),
            contextWindowSource: contextWindowTokens == nil ? nil : contextWindowSource,
            requestModalities: Self.sanitizedStrings(requestModalities),
            features: Self.sanitizedStrings(features),
            dashScopeEndpointFeedback: endpointFeedback,
            confirmedDashScopeEndpointKind: confirmedDashScopeEndpointKind == .unknown
                ? nil
                : confirmedDashScopeEndpointKind
        )
    }

    func merging(_ newer: DiscoveredModelMetadata) -> DiscoveredModelMetadata {
        let older = sanitized()
        let newer = newer.sanitized()
        let requestModalitiesChanged = !newer.requestModalities.isEmpty
            && Set(newer.requestModalities) != Set(older.requestModalities)
        var endpointFeedback = older.dashScopeEndpointFeedback
        for (endpoint, limits) in newer.dashScopeEndpointFeedback {
            let existing = endpointFeedback[endpoint]
            endpointFeedback[endpoint] = DashScopeEndpointTokenLimits(
                contextWindowTokens: limits.contextWindowTokens ?? existing?.contextWindowTokens,
                outputTokenLimit: limits.outputTokenLimit ?? existing?.outputTokenLimit
            )
        }
        return DiscoveredModelMetadata(
            contextWindowTokens: newer.contextWindowTokens ?? older.contextWindowTokens,
            outputTokenLimit: newer.outputTokenLimit ?? older.outputTokenLimit,
            contextWindowSource: newer.contextWindowTokens == nil
                ? older.contextWindowSource
                : newer.contextWindowSource,
            requestModalities: newer.requestModalities.isEmpty
                ? older.requestModalities
                : newer.requestModalities,
            features: newer.features.isEmpty ? older.features : newer.features,
            dashScopeEndpointFeedback: endpointFeedback,
            confirmedDashScopeEndpointKind: newer.confirmedDashScopeEndpointKind
                ?? (requestModalitiesChanged ? nil : older.confirmedDashScopeEndpointKind)
        ).sanitized()
    }

    private static func positiveTokenLimit(_ value: Int?) -> Int? {
        guard let value, value > 0 else {
            return nil
        }
        return value
    }

    private static func sanitizedStrings(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.compactMap { value in
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                return nil
            }
            let normalized = trimmed.lowercased()
            guard seen.insert(normalized).inserted else {
                return nil
            }
            return normalized
        }
    }
}

struct DiscoveredModel: Identifiable, Equatable, Hashable, Sendable {
    var id: String { model }
    let model: String
    let metadata: DiscoveredModelMetadata

    init(model: String, metadata: DiscoveredModelMetadata = DiscoveredModelMetadata()) {
        self.model = model
        self.metadata = metadata.sanitized()
    }
}

struct NativeWebSearchOptions: Codable, Equatable, Sendable {
    var searchContextSize: String
    var toolChoice: String
    var externalWebAccess: Bool

    init(
        searchContextSize: String = "medium",
        toolChoice: String = "auto",
        externalWebAccess: Bool = true
    ) {
        self.searchContextSize = searchContextSize
        self.toolChoice = toolChoice
        self.externalWebAccess = externalWebAccess
    }

    static let defaults = NativeWebSearchOptions()
}

enum ConfigurationLocalStorageState: Equatable, Sendable {
    case available
    case missing
}

struct APIConfiguration: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var name: String
    var baseURL: String
    var model: String
    var instructions: String
    var protocolMode: APIProtocolMode
    /// 新建空白配置可以先只确定“对话 / 图片生成”用途，稍后再选择具体请求格式。
    /// 旧配置没有该字段时按已选择处理，避免升级后把现有配置误标为空。
    var hasSelectedRequestFormat: Bool
    var memoryMode: ConversationMemoryMode
    var streamResponses: Bool
    var nativeWebSearchEnabled: Bool
    /// 运行时根据当前“配置 + 请求格式 + 模型”的探测结果注入，不写入 AppSettings。
    var nativeWebSearchStrategyOverride: NativeWebSearchStrategy? = nil
    var nativeWebSearchOptions: NativeWebSearchOptions
    var temperature: Double
    var topP: Double
    var topK: Int
    var minP: Double
    var maxTokens: Int
    /// 第 159 条（11-03 用户："模型可以手动设置最大输出 放在图片的位置"）：这个模型手动填的最大输出，0 = 自动识别。
    /// 填了就每次都按这个数发（各种请求格式都发）；对话设置里"最大输出长度"填了非 0 还是它优先。
    var manualMaxOutputTokens: Int
    var contextWindowTokens: Int
    var automaticCompactionUsagePercentage: Int
    var automaticCompactionTokenLimit: Int
    /// 第 148 条：右上角上下文用量和自动压缩按服务商返回的数算，还是本机估算。跟着模型走，对话设置不另存。
    var contextTokenSource: ContextTokenSource
    var frequencyPenalty: Double
    var presencePenalty: Double
    var reasoningEffort: String
    var imageSettings: ImageGenerationSettings
    var discoveredModels: [String]
    var discoveredModelMetadata: [String: DiscoveredModelMetadata]
    /// 只描述本次运行中的本地文件状态，不写入任何设置文件。
    /// `.missing` 保留 settings.json 中的原 ID，直到用户重新填写或主动移除。
    var localStorageState: ConfigurationLocalStorageState = .available

    init(
        id: UUID = UUID(),
        name: String,
        baseURL: String,
        model: String,
        instructions: String,
        protocolMode: APIProtocolMode,
        hasSelectedRequestFormat: Bool = true,
        memoryMode: ConversationMemoryMode,
        streamResponses: Bool,
        nativeWebSearchEnabled: Bool = false,
        nativeWebSearchOptions: NativeWebSearchOptions = .defaults,
        temperature: Double,
        topP: Double = 1.0,
        topK: Int = 0,
        minP: Double = 0,
        maxTokens: Int = 0,
        manualMaxOutputTokens: Int = 0,
        contextWindowTokens: Int = 0,
        automaticCompactionUsagePercentage: Int = Self.defaultAutomaticCompactionUsagePercentage,
        automaticCompactionTokenLimit: Int = 0,
        contextTokenSource: ContextTokenSource = .server,
        frequencyPenalty: Double = 0,
        presencePenalty: Double = 0,
        reasoningEffort: String = "",
        imageSettings: ImageGenerationSettings = .defaults,
        discoveredModels: [String] = [],
        discoveredModelMetadata: [String: DiscoveredModelMetadata] = [:]
    ) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.model = model
        self.instructions = instructions
        self.protocolMode = protocolMode
        self.hasSelectedRequestFormat = hasSelectedRequestFormat
        self.memoryMode = memoryMode
        self.streamResponses = streamResponses
        self.nativeWebSearchEnabled = nativeWebSearchEnabled
        self.nativeWebSearchOptions = nativeWebSearchOptions
        self.temperature = temperature
        self.topP = topP
        self.topK = topK
        self.minP = minP
        self.maxTokens = maxTokens
        self.manualMaxOutputTokens = max(0, manualMaxOutputTokens)
        self.contextWindowTokens = contextWindowTokens
        self.automaticCompactionUsagePercentage = Self.clampedAutomaticCompactionUsagePercentage(
            automaticCompactionUsagePercentage
        )
        self.automaticCompactionTokenLimit = max(0, automaticCompactionTokenLimit)
        self.contextTokenSource = contextTokenSource
        self.frequencyPenalty = frequencyPenalty
        self.presencePenalty = presencePenalty
        self.reasoningEffort = reasoningEffort
        self.imageSettings = imageSettings
        self.discoveredModels = discoveredModels
        self.discoveredModelMetadata = discoveredModelMetadata
    }

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case baseURL
        case model
        case instructions
        case protocolMode
        case hasSelectedRequestFormat
        case memoryMode
        case streamResponses
        case nativeWebSearchEnabled
        case nativeWebSearchOptions
        case temperature
        case topP
        case topK
        case minP
        case maxTokens
        case manualMaxOutputTokens
        case contextWindowTokens
        case automaticCompactionUsagePercentage
        case automaticCompactionTokenLimit
        case contextTokenSource
        case frequencyPenalty
        case presencePenalty
        case reasoningEffort
        case imageSettings
        case discoveredModels
        case discoveredModelMetadata
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        baseURL = try container.decode(String.self, forKey: .baseURL)
        model = try container.decode(String.self, forKey: .model)
        instructions = try container.decode(String.self, forKey: .instructions)
        protocolMode = try container.decode(APIProtocolMode.self, forKey: .protocolMode)
        hasSelectedRequestFormat = try container.decodeIfPresent(
            Bool.self,
            forKey: .hasSelectedRequestFormat
        ) ?? true
        memoryMode = try container.decode(ConversationMemoryMode.self, forKey: .memoryMode)
        streamResponses = try container.decode(Bool.self, forKey: .streamResponses)
        nativeWebSearchEnabled = try container.decodeIfPresent(Bool.self, forKey: .nativeWebSearchEnabled) ?? false
        nativeWebSearchOptions = try container.decodeIfPresent(
            NativeWebSearchOptions.self,
            forKey: .nativeWebSearchOptions
        ) ?? .defaults
        temperature = try container.decode(Double.self, forKey: .temperature)
        topP = try container.decodeIfPresent(Double.self, forKey: .topP) ?? 1.0
        topK = try container.decodeIfPresent(Int.self, forKey: .topK) ?? 0
        minP = try container.decodeIfPresent(Double.self, forKey: .minP) ?? 0
        maxTokens = try container.decodeIfPresent(Int.self, forKey: .maxTokens) ?? 0
        manualMaxOutputTokens = max(0, try container.decodeIfPresent(Int.self, forKey: .manualMaxOutputTokens) ?? 0)
        contextWindowTokens = try container.decodeIfPresent(Int.self, forKey: .contextWindowTokens) ?? 0
        automaticCompactionUsagePercentage = Self.clampedAutomaticCompactionUsagePercentage(
            try container.decodeIfPresent(Int.self, forKey: .automaticCompactionUsagePercentage)
                ?? Self.defaultAutomaticCompactionUsagePercentage
        )
        automaticCompactionTokenLimit = max(
            0,
            try container.decodeIfPresent(Int.self, forKey: .automaticCompactionTokenLimit) ?? 0
        )
        // 旧配置没有这一项、或以后多出认不得的值，都按服务商返回算。
        contextTokenSource = (try? container.decodeIfPresent(ContextTokenSource.self, forKey: .contextTokenSource)) ?? .server
        frequencyPenalty = try container.decodeIfPresent(Double.self, forKey: .frequencyPenalty) ?? 0
        presencePenalty = try container.decodeIfPresent(Double.self, forKey: .presencePenalty) ?? 0
        reasoningEffort = try container.decodeIfPresent(String.self, forKey: .reasoningEffort) ?? ""
        imageSettings = try container.decodeIfPresent(ImageGenerationSettings.self, forKey: .imageSettings) ?? .defaults
        discoveredModels = try container.decodeIfPresent([String].self, forKey: .discoveredModels) ?? []
        discoveredModelMetadata = try container.decodeIfPresent(
            [String: DiscoveredModelMetadata].self,
            forKey: .discoveredModelMetadata
        ) ?? [:]

        if automaticCompactionTokenLimit == 0,
           Self.isCustomAutomaticCompactionUsagePercentage(automaticCompactionUsagePercentage) {
            automaticCompactionTokenLimit = clampedAutomaticCompactionTokenLimit(
                Int(
                    Double(effectiveContextWindowTokens)
                        * Double(automaticCompactionUsagePercentage)
                        / 100
                )
            )
        }
    }

    static let openAIResponses = APIConfiguration(
        name: "OpenAI Responses",
        baseURL: "https://api.openai.com",
        model: "gpt-4.1",
        instructions: "",
        protocolMode: .responses,
        memoryMode: .automatic,
        streamResponses: true,
        temperature: 0.7
    )

    static let blankProvider = APIConfiguration(
        name: "",
        baseURL: "",
        model: "",
        instructions: "",
        protocolMode: .responses,
        memoryMode: .automatic,
        streamResponses: true,
        temperature: 0.7
    )

    static let blankImageProvider = APIConfiguration(
        name: "",
        baseURL: "",
        model: "",
        instructions: "",
        protocolMode: .imageGenerations,
        memoryMode: .manualTranscript,
        streamResponses: false,
        temperature: 0.7,
        imageSettings: .defaults
    )

    static let suncodeCodex = APIConfiguration(
        name: "Suncode Codex",
        baseURL: "https://ai.suncode.space/v1",
        model: "gpt-5.6-sol",
        instructions: "",
        protocolMode: .responses,
        memoryMode: .automatic,
        streamResponses: true,
        temperature: 0.7,
        discoveredModels: ["gpt-5.6-sol", "gpt-5.5", "gpt-5.4"]
    )

    static let qwenCode = APIConfiguration(
        name: "Qwen Code",
        baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1",
        model: "qwen3.7-max",
        instructions: "",
        protocolMode: .chatCompletions,
        memoryMode: .manualTranscript,
        streamResponses: true,
        temperature: 0.7,
        discoveredModels: ["qwen3.7-max", "qwen3.7-plus", "qwen3.6-flash"]
    )

    static let claudeCode = APIConfiguration(
        name: "Claude Code",
        baseURL: "https://www.packyapi.com",
        model: "claude-opus-4-6",
        instructions: "",
        protocolMode: .chatCompletions,
        memoryMode: .manualTranscript,
        streamResponses: true,
        temperature: 0.7,
        discoveredModels: ["claude-opus-4-6", "claude-sonnet-4-6", "claude-haiku-4-5-20251001"]
    )

    static let geminiCLI = APIConfiguration(
        name: "Gemini CLI",
        baseURL: "https://www.packyapi.com",
        model: "gemini-3.1-pro-preview",
        instructions: "",
        protocolMode: .chatCompletions,
        memoryMode: .manualTranscript,
        streamResponses: true,
        temperature: 0.7
    )

    static let googleGemini = APIConfiguration(
        name: "Google Gemini",
        baseURL: "https://generativelanguage.googleapis.com",
        model: "gemini-3.1-pro-preview",
        instructions: "",
        protocolMode: .geminiGenerateContent,
        memoryMode: .manualTranscript,
        streamResponses: true,
        nativeWebSearchEnabled: false,
        temperature: 0.7,
        discoveredModels: [
            "gemini-3.1-pro-preview",
            "gemini-2.5-pro",
            "gemini-2.5-flash"
        ]
    )

    static let openAIChatCompletions = APIConfiguration(
        name: "OpenAI Chat Completions",
        baseURL: "https://api.openai.com",
        model: "gpt-4.1",
        instructions: "",
        protocolMode: .chatCompletions,
        memoryMode: .manualTranscript,
        streamResponses: true,
        temperature: 0.7
    )

    static let anthropicMessages = APIConfiguration(
        name: "Anthropic Claude",
        baseURL: "https://api.anthropic.com",
        model: "claude-sonnet-4-6",
        instructions: "",
        protocolMode: .anthropicMessages,
        memoryMode: .manualTranscript,
        streamResponses: true,
        temperature: 0.7,
        discoveredModels: ["claude-opus-4-6", "claude-sonnet-4-6", "claude-haiku-4-5-20251001"]
    )

    static let dashScopeNativeChat = APIConfiguration(
        name: "阿里云百炼 Qwen 文本",
        baseURL: "https://dashscope.aliyuncs.com",
        model: "qwen-plus",
        instructions: "",
        protocolMode: .dashScopeChat,
        memoryMode: .manualTranscript,
        streamResponses: true,
        nativeWebSearchEnabled: false,
        temperature: 0.7,
        discoveredModels: ["qwen-plus", "qwen-turbo", "qwen-max", "qwen3.7-plus"]
    )

    static let dashScopeNativeMultimodalChat = APIConfiguration(
        name: "阿里云百炼 Qwen 多模态",
        baseURL: "https://dashscope.aliyuncs.com",
        model: "qwen3-vl-plus",
        instructions: "",
        protocolMode: .dashScopeMultimodalChat,
        memoryMode: .manualTranscript,
        streamResponses: true,
        nativeWebSearchEnabled: false,
        temperature: 0.7,
        discoveredModels: ["qwen3-vl-plus", "qwen3-omni-flash", "qwen2.5-vl-72b-instruct"]
    )

    static let openAICompatibleResponses = APIConfiguration(
        name: "OpenAI 兼容 Responses",
        baseURL: "https://api.openai.com",
        model: "gpt-4.1",
        instructions: "",
        protocolMode: .responses,
        memoryMode: .automatic,
        streamResponses: true,
        temperature: 0.7
    )

    static let openAICompatibleChat = APIConfiguration(
        name: "OpenAI 兼容 Chat",
        baseURL: "https://api.openai.com",
        model: "gpt-4.1",
        instructions: "",
        protocolMode: .chatCompletions,
        memoryMode: .manualTranscript,
        streamResponses: true,
        temperature: 0.7
    )

    static let qwenDashScopeChina = APIConfiguration(
        name: "Qwen 百炼 中国",
        baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1",
        model: "qwen3.7-plus",
        instructions: "",
        protocolMode: .chatCompletions,
        memoryMode: .manualTranscript,
        streamResponses: true,
        temperature: 0.7
    )

    static let qwenDashScopeSingapore = APIConfiguration(
        name: "Qwen 百炼 国际",
        baseURL: "https://dashscope-intl.aliyuncs.com/compatible-mode/v1",
        model: "qwen3.7-plus",
        instructions: "",
        protocolMode: .chatCompletions,
        memoryMode: .manualTranscript,
        streamResponses: true,
        temperature: 0.7
    )

    static let deepSeek = APIConfiguration(
        name: "DeepSeek",
        baseURL: "https://api.deepseek.com",
        model: "deepseek-v4-pro",
        instructions: "",
        protocolMode: .chatCompletions,
        memoryMode: .manualTranscript,
        streamResponses: true,
        temperature: 0.7
    )

    static let openRouter = APIConfiguration(
        name: "OpenRouter",
        baseURL: "https://openrouter.ai/api/v1",
        model: "openrouter/auto",
        instructions: "",
        protocolMode: .chatCompletions,
        memoryMode: .manualTranscript,
        streamResponses: true,
        temperature: 0.7
    )

    static let siliconFlow = APIConfiguration(
        name: "硅基流动",
        baseURL: "https://api.siliconflow.cn/v1",
        model: "deepseek-ai/DeepSeek-V3",
        instructions: "",
        protocolMode: .chatCompletions,
        memoryMode: .manualTranscript,
        streamResponses: true,
        temperature: 0.7
    )

    static let kimi = APIConfiguration(
        name: "Kimi",
        baseURL: "https://api.moonshot.ai/v1",
        model: "moonshot-v1-8k",
        instructions: "",
        protocolMode: .chatCompletions,
        memoryMode: .manualTranscript,
        streamResponses: true,
        temperature: 0.7
    )

    static let localCompatible = APIConfiguration(
        name: "本地 OpenAI 兼容",
        baseURL: "http://127.0.0.1:1234/v1",
        model: "local-model",
        instructions: "",
        protocolMode: .chatCompletions,
        memoryMode: .manualTranscript,
        streamResponses: true,
        temperature: 0.7
    )

    static let openAIImages = APIConfiguration(
        name: "OpenAI GPT Image",
        baseURL: "https://api.openai.com",
        model: "gpt-image-2",
        instructions: "",
        protocolMode: .imageGenerations,
        memoryMode: .manualTranscript,
        streamResponses: false,
        temperature: 0.7,
        imageSettings: .defaults
    )

    static let geminiImages = APIConfiguration(
        name: "Google Gemini Image",
        baseURL: "https://generativelanguage.googleapis.com",
        model: "gemini-3.1-flash-image",
        instructions: "",
        protocolMode: .geminiImageGeneration,
        memoryMode: .manualTranscript,
        streamResponses: false,
        temperature: 0.7,
        imageSettings: .defaults,
        discoveredModels: [
            "gemini-3.1-flash-image",
            "gemini-3.1-flash-lite-image",
            "gemini-3-pro-image",
            "gemini-2.5-flash-image"
        ]
    )

    static let customGPTImage = APIConfiguration(
        name: "自定义 GPT Image 2",
        baseURL: "",
        model: "gpt-image-2",
        instructions: "",
        protocolMode: .imageGenerations,
        memoryMode: .manualTranscript,
        streamResponses: false,
        temperature: 0.7,
        imageSettings: .defaults
    )

    static let grokImage = APIConfiguration(
        name: "Grok Imagine",
        baseURL: "https://api.x.ai",
        model: "grok-imagine-image-quality",
        instructions: "",
        protocolMode: .imageGenerations,
        memoryMode: .manualTranscript,
        streamResponses: false,
        temperature: 0.7,
        imageSettings: .defaults
    )

    static let dashScopeQwenImage = APIConfiguration(
        name: "阿里云百炼 Qwen-Image",
        baseURL: "https://dashscope.aliyuncs.com",
        model: "qwen-image-2.0-pro",
        instructions: "",
        protocolMode: .dashScopeQwenImage,
        memoryMode: .manualTranscript,
        streamResponses: false,
        temperature: 0.7,
        imageSettings: ImageGenerationSettings(
            size: "2048x2048",
            quality: "auto",
            background: "auto",
            outputFormat: "png",
            count: 1
        ),
        discoveredModels: [
            "qwen-image-2.0-pro",
            "qwen-image-2.0",
            "qwen-image-max",
            "qwen-image-plus",
            "qwen-image"
        ]
    )

    static let dashScopeNativeImage = APIConfiguration(
        name: "阿里云百炼 Wan / 万相",
        baseURL: "https://dashscope.aliyuncs.com",
        model: "wan2.6-t2i",
        instructions: "",
        protocolMode: .dashScopeImage,
        memoryMode: .manualTranscript,
        streamResponses: false,
        temperature: 0.7,
        imageSettings: ImageGenerationSettings(
            size: "1280x1280",
            quality: "auto",
            background: "auto",
            outputFormat: "png",
            count: 1
        ),
        discoveredModels: [
            "wan2.7-image-pro",
            "wan2.7-image",
            "wan2.6-image",
            "wan2.6-t2i",
            "wan2.5-t2i-preview",
            "wan2.2-t2i-flash"
        ]
    )

    // 以用户在详情页选择的协议 / 上下文 / 流式为准，不再按服务商名字静默改写配置。
    // 只保留协议本身的客观约束，不根据是否失效或服务商类型替用户切换上下文模式：
    //   1. 图片接口不支持流式，强制关流式。
    //   2. 非 Responses 协议没有 previous_response_id 字段，退回附带历史。
    var providerCompatibleConfiguration: APIConfiguration {
        var copy = self

        if copy.protocolMode.isImageGeneration {
            copy.streamResponses = false
            copy.memoryMode = .manualTranscript
            copy.nativeWebSearchEnabled = false
        }

        if copy.protocolMode != .responses,
           copy.memoryMode != .manualTranscript {
            copy.memoryMode = .manualTranscript
        }

        if !copy.supportsNativeWebSearch {
            copy.nativeWebSearchEnabled = false
        }

        return copy
    }

    var usesServerSideResponsesContext: Bool {
        protocolMode == .responses && memoryMode == .previousResponseID
    }

    static let fallbackContextWindowTokens = 200_000
    /// 自动压缩默认线 60%、最高 80%（10-22 用户定"保守一点"，原来默认 75%、最高 95%）。
    static let defaultAutomaticCompactionUsagePercentage = 60
    static let minimumAutomaticCompactionUsagePercentage = 50
    static let maximumAutomaticCompactionUsagePercentage = 80
    /// 这个百分比算不算用户手动设过。
    static func isCustomAutomaticCompactionUsagePercentage(_ value: Int) -> Bool {
        value != defaultAutomaticCompactionUsagePercentage
    }
    static let minimumManualContextWindowTokens = 4_000
    static let maximumManualContextWindowTokens = 2_000_000

    var detectedMaxContextWindowTokens: Int {
        max(1, detectedContextWindowTokens(for: model)
            ?? Self.fallbackContextWindowTokens)
    }

    var contextWindowDetectionSourceTitle: String {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return "自动兜底"
        }
        if dashScopeEndpointFeedbackMetadata(for: trimmed).contextWindowTokens != nil {
            return "端点请求反馈"
        }
        if dashScopeEndpointCatalogMetadata(for: trimmed).contextWindowTokens != nil {
            return "官方端点表"
        }
        if let metadata = requestFeedbackMetadata(for: trimmed),
           metadata.contextWindowTokens != nil {
            if metadata.contextWindowSource == .requestFeedback {
                return "请求反馈"
            }
        }
        if let metadata = providerReturnedMetadata(for: trimmed),
           metadata.contextWindowTokens != nil {
            return "模型接口"
        }
        let catalogMetadata = Self.catalogMetadata(for: trimmed)
        if catalogMetadata.contextWindowTokens != nil {
            if catalogMetadata.contextWindowSource == .catalog {
                return "官方模型表"
            }
            if catalogMetadata.contextWindowSource == .thirdPartyCatalog {
                return "第三方估算"
            }
        }
        if Self.explicitContextWindow(from: Self.normalizedModelIdentifier(trimmed)) != nil {
            return "模型名"
        }
        if Self.familyEstimateMetadata(for: trimmed).contextWindowTokens != nil {
            return "家族估算"
        }
        return "自动兜底"
    }

    var usesFallbackContextWindowDetection: Bool {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return true
        }
        return detectedContextWindowTokens(for: trimmed) == nil
    }

    func detectedContextWindowTokens(for model: String) -> Int? {
        return dashScopeEndpointFeedbackMetadata(for: model).contextWindowTokens
            ?? dashScopeEndpointCatalogMetadata(for: model).contextWindowTokens
            ?? requestFeedbackMetadata(for: model)?.contextWindowTokens
            ?? providerReturnedMetadata(for: model)?.contextWindowTokens
            ?? Self.catalogMetadata(for: model).contextWindowTokens
            ?? Self.explicitContextWindow(from: Self.normalizedModelIdentifier(model))
            ?? Self.familyEstimateMetadata(for: model).contextWindowTokens
    }

    func detectedOutputTokenLimit(for model: String) -> Int? {
        let endpointFeedback = dashScopeEndpointFeedbackMetadata(for: model)
        if let output = endpointFeedback.outputTokenLimit {
            return output
        }
        let endpointCatalog = dashScopeEndpointCatalogMetadata(for: model)
        if endpointCatalog.contextWindowTokens != nil || endpointCatalog.outputTokenLimit != nil {
            return endpointCatalog.outputTokenLimit
        }
        if let output = requestFeedbackMetadata(for: model)?.outputTokenLimit
            ?? providerReturnedMetadata(for: model)?.outputTokenLimit {
            return output
        }
        let catalogMetadata = Self.catalogMetadata(for: model)
        if catalogMetadata.contextWindowTokens != nil || catalogMetadata.outputTokenLimit != nil {
            return catalogMetadata.outputTokenLimit
        }
        return Self.familyEstimateMetadata(for: model).outputTokenLimit
    }

    /// 第 112 条：表里和模型信息里都查不到输出上限时，Claude 格式默认发多少（用户："anth的默认64k或者根据实际的表来"）。
    static let anthropicFallbackMaxTokens = 64_000

    /// 第 112 条：Claude 格式协议必须带 `max_tokens`。用户没在对话设置里开"最大输出长度"时，按这个模型的输出上限发
    /// （服务商报过的、模型列表给的、内置表里的），都没有就发 64k。
    /// 输出上限和上下文一样大的（如 Kimi K3 1M / 1M，输出和输入共用），最多发上下文的一半，免得输入一长就超。
    var anthropicDefaultMaxTokens: Int {
        // 第 159 条：模型页手动填了最大输出就按它发。
        if manualMaxOutputTokens > 0 {
            return manualMaxOutputTokens
        }
        guard let output = detectedOutputTokenLimit(for: model), output > 0 else {
            return Self.anthropicFallbackMaxTokens
        }
        if let context = detectedContextWindowTokens(for: model), context > 0 {
            return min(output, max(context / 2, 1))
        }
        return output
    }

    /// 计划里没写最大输出长度时，这个请求格式实际会发多少：只有 Claude 格式会自己补，别的不发。
    var implicitMaxTokens: Int? {
        protocolMode == .anthropicMessages ? anthropicDefaultMaxTokens : nil
    }

    /// 第 159 条：模型页"最大输出"的范围。上限给大一点，不替用户猜服务商允许多少（超了服务商会报，报了按它说的改小重发）。
    static let manualMaxOutputTokensRange = 1...10_000_000

    /// 模型页"最大输出"自动识别时显示的那句：识别到就写数字和来源，Claude 格式没识别到写默认发的 64K，别的格式写服务商默认。
    var detectedOutputTokenSummary: String {
        if let output = detectedOutputTokenLimit(for: model), output > 0 {
            return Self.formattedTokenLimit(output)
        }
        return protocolMode == .anthropicMessages
            ? "未识别 · 按 \(Self.formattedTokenLimit(Self.anthropicFallbackMaxTokens)) 发"
            : "未识别 · 不发，用服务商默认"
    }

    func discoveredMetadata(for model: String) -> DiscoveredModelMetadata? {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }

        if let metadata = discoveredModelMetadata[trimmed]?.sanitized(), !metadata.isEmpty {
            return metadata
        }

        let normalized = Self.normalizedModelIdentifier(trimmed)
        guard let metadata = discoveredModelMetadata.first(where: {
            Self.normalizedModelIdentifier($0.key) == normalized
        })?.value.sanitized(), !metadata.isEmpty else {
            return nil
        }

        return metadata
    }

    private func requestFeedbackMetadata(for model: String) -> DiscoveredModelMetadata? {
        guard let metadata = discoveredMetadata(for: model),
              metadata.contextWindowSource == .requestFeedback else {
            return nil
        }
        return metadata
    }

    private func providerReturnedMetadata(for model: String) -> DiscoveredModelMetadata? {
        guard let metadata = discoveredMetadata(for: model),
              metadata.contextWindowSource != .requestFeedback else {
            return nil
        }
        return metadata
    }

    func resolvedDashScopeEndpointKind() -> DashScopeGenerationEndpointKind {
        switch protocolMode {
        case .dashScopeChat:
            return .text
        case .dashScopeMultimodalChat:
            return .multimodal
        default:
            return .unknown
        }
    }

    private func dashScopeEndpointCatalogMetadata(for model: String) -> DiscoveredModelMetadata {
        guard protocolMode.isDashScopeNativeChat else {
            return DiscoveredModelMetadata()
        }
        return Self.dashScopeEndpointCatalogMetadata(
            for: model,
            endpointKind: resolvedDashScopeEndpointKind()
        )
    }

    private func dashScopeEndpointFeedbackMetadata(for model: String) -> DiscoveredModelMetadata {
        guard protocolMode.isDashScopeNativeChat,
              let limits = discoveredMetadata(for: model)?
                .dashScopeEndpointFeedback[resolvedDashScopeEndpointKind()] else {
            return DiscoveredModelMetadata()
        }
        return DiscoveredModelMetadata(
            contextWindowTokens: limits.contextWindowTokens,
            outputTokenLimit: limits.outputTokenLimit,
            contextWindowSource: limits.contextWindowTokens == nil ? nil : .requestFeedback
        )
    }

    mutating func setDiscoveredMetadata(_ metadata: DiscoveredModelMetadata?, for model: String) {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return
        }

        let normalized = Self.normalizedModelIdentifier(trimmed)
        let existing = discoveredMetadata(for: trimmed)
        discoveredModelMetadata = discoveredModelMetadata.filter {
            Self.normalizedModelIdentifier($0.key) != normalized
        }

        guard let metadata = metadata?.sanitized(), !metadata.isEmpty else {
            return
        }

        discoveredModelMetadata[trimmed] = existing?.merging(metadata) ?? metadata
    }

    mutating func keepDiscoveredMetadata(for models: [String]) {
        let normalizedModels = Set(models.map(Self.normalizedModelIdentifier))
        discoveredModelMetadata = discoveredModelMetadata.filter {
            normalizedModels.contains(Self.normalizedModelIdentifier($0.key))
        }
    }

    var effectiveContextWindowTokens: Int {
        if contextWindowTokens > 0 {
            return clampedManualContextWindow(contextWindowTokens)
        }
        return detectedMaxContextWindowTokens
    }

    var manualContextWindowUpperBound: Int {
        max(detectedMaxContextWindowTokens, Self.maximumManualContextWindowTokens)
    }

    var automaticCompactionTokenThreshold: Int {
        if automaticCompactionTokenLimit > 0 {
            return clampedAutomaticCompactionTokenLimit(automaticCompactionTokenLimit)
        }

        return max(
            1,
            Int(
                Double(effectiveContextWindowTokens)
                    * Double(Self.defaultAutomaticCompactionUsagePercentage)
                    / 100
            )
        )
    }

    var automaticCompactionTriggerPercentage: Int {
        guard effectiveContextWindowTokens > 0 else {
            return 0
        }
        return min(
            100,
            max(
                0,
                Int(
                    (Double(automaticCompactionTokenThreshold)
                        / Double(effectiveContextWindowTokens)
                        * 100).rounded()
                )
            )
        )
    }

    var automaticCompactionThresholdSummary: String {
        let tokens = Self.formattedTokenLimit(automaticCompactionTokenThreshold)
        if automaticCompactionTokenLimit > 0 {
            return "\(tokens) · 约 \(automaticCompactionTriggerPercentage)%"
        }
        return "\(Self.defaultAutomaticCompactionUsagePercentage)% · 约 \(tokens)"
    }

    static func clampedAutomaticCompactionUsagePercentage(_ value: Int) -> Int {
        min(
            max(value, minimumAutomaticCompactionUsagePercentage),
            maximumAutomaticCompactionUsagePercentage
        )
    }

    func clampedAutomaticCompactionTokenLimit(_ value: Int) -> Int {
        let contextWindow = max(1, effectiveContextWindowTokens)
        let lowerBound = max(
            1,
            Int(
                Double(contextWindow)
                    * Double(Self.minimumAutomaticCompactionUsagePercentage)
                    / 100
            )
        )
        let upperBound = max(
            lowerBound,
            Int(
                Double(contextWindow)
                    * Double(Self.maximumAutomaticCompactionUsagePercentage)
                    / 100
            )
        )
        return min(max(value, lowerBound), upperBound)
    }

    var contextWindowModeTitle: String {
        contextWindowTokens > 0 ? "手动" : "自动"
    }

    var contextWindowLimitSummary: String {
        let value = Self.formattedTokenLimit(effectiveContextWindowTokens)
        if contextWindowTokens > 0 {
            return "手动 \(value)"
        }
        return usesFallbackContextWindowDetection ? "自动兜底 \(value)" : "自动 \(value)"
    }

    var detectedContextWindowSummary: String {
        if let tokens = detectedContextWindowTokens(for: model) {
            return "\(Self.formattedTokenLimit(tokens)) · \(contextWindowDetectionSourceTitle)"
        }
        return "未探测 · 自动兜底 \(Self.formattedTokenLimit(Self.fallbackContextWindowTokens))"
    }

    func clampedManualContextWindow(_ value: Int) -> Int {
        min(max(value, Self.minimumManualContextWindowTokens), manualContextWindowUpperBound)
    }

    func normalizedContextWindowConfiguration() -> APIConfiguration {
        var copy = self
        copy.automaticCompactionUsagePercentage = Self.clampedAutomaticCompactionUsagePercentage(
            copy.automaticCompactionUsagePercentage
        )
        if copy.contextWindowTokens > 0 {
            copy.contextWindowTokens = copy.clampedManualContextWindow(copy.contextWindowTokens)
        }
        if copy.automaticCompactionTokenLimit > 0 {
            copy.automaticCompactionTokenLimit = copy.clampedAutomaticCompactionTokenLimit(
                copy.automaticCompactionTokenLimit
            )
            copy.automaticCompactionUsagePercentage = copy.automaticCompactionTriggerPercentage
        } else {
            copy.automaticCompactionUsagePercentage = Self.defaultAutomaticCompactionUsagePercentage
        }
        return copy
    }

    func withModel(_ model: String) -> APIConfiguration {
        var copy = self
        copy.model = model
        return copy.normalizedContextWindowConfiguration()
    }

    static func formattedTokenLimit(_ tokens: Int) -> String {
        if tokens >= 1_000_000 {
            let value = Double(tokens) / 1_000_000
            if value.truncatingRemainder(dividingBy: 1) == 0 {
                return "\(Int(value))M"
            }
            let formatted = String(format: "%.3f", value)
                .replacingOccurrences(of: "0+$", with: "", options: .regularExpression)
                .replacingOccurrences(of: "\\.$", with: "", options: .regularExpression)
            return "\(formatted)M"
        }
        if tokens >= 1_000 {
            let value = Double(tokens) / 1_000
            return value.truncatingRemainder(dividingBy: 1) == 0
                ? "\(Int(value))K"
                : String(format: "%.1fK", value)
        }
        return "\(tokens)"
    }

    private static func dashScopeEndpointCatalogMetadata(
        for model: String,
        endpointKind: DashScopeGenerationEndpointKind
    ) -> DiscoveredModelMetadata {
        let catalog: [String: ContextCatalogEntry]
        switch endpointKind {
        case .text:
            catalog = dashScopeTextEndpointContextCatalog
        case .multimodal:
            catalog = dashScopeMultimodalEndpointContextCatalog
        case .unknown:
            return DiscoveredModelMetadata()
        }

        let key = normalizedCatalogModelID(model)
        if let entry = catalog[key] {
            return entry.metadata(source: .endpointCatalog)
        }
        return DiscoveredModelMetadata()
    }

    private static let dashScopeTextEndpointContextCatalog: [String: ContextCatalogEntry] = {
        var catalog: [String: ContextCatalogEntry] = [:]
        func add(_ keys: [String], context: Int, output: Int? = nil) {
            let entry = ContextCatalogEntry(
                contextWindowTokens: context,
                outputTokenLimit: output
            )
            for key in keys {
                catalog[normalizedCatalogModelID(key)] = entry
            }
        }

        add(
            [
                "qwen3.8-max", "qwen3.8-max-preview",
                "qwen3.7-max", "qwen3.7-max-preview",
                "qwen3.7-max-2026-06-08", "qwen3.7-max-2026-05-20",
                "qwen3.7-max-2026-05-17",
                "qwen3.7-plus", "qwen3.7-plus-2026-05-26",
                "qwen3.7-flash", "qwen3.7-flash-2026-07-15",
                "qwen3.6-plus", "qwen3.6-plus-2026-04-02",
                "qwen3.6-flash", "qwen3.6-flash-2026-04-16",
                "qwen3.5-plus", "qwen3.5-plus-2026-02-15",
                "qwen3.5-flash", "qwen3.5-flash-2026-02-23",
                "qwen3-coder-plus", "qwen3-coder-plus-2025-09-23",
                "qwen3-coder-plus-2025-07-22",
                "qwen3-coder-flash", "qwen3-coder-flash-2025-07-28",
                "qwen-plus", "qwen-flash"
            ],
            context: 1_000_000
        )
        add(
            ["qwen3.7-flash", "qwen3.7-flash-2026-07-15"],
            context: 1_000_000,
            output: 131_072
        )
        add(
            ["qwen3.8-max"],
            context: 1_000_000,
            output: 131_072
        )
        add(
            [
                "qwen3.6-max-preview",
                "qwen3.5-397b-a17b", "qwen3.5-122b-a10b",
                "qwen3.5-35b-a3b", "qwen3.5-27b",
                "qwen3-max", "qwen3-max-preview",
                "qwen3-max-2026-01-23", "qwen3-max-2025-09-23",
                "qwen3-coder-next", "qwen3-coder-480b-a35b-instruct",
                "qwen3-coder-30b-a3b-instruct"
            ],
            context: 262_144
        )
        add(
            [
                "qwen3-235b-a22b", "qwen3-235b-a22b-thinking-2507",
                "qwen3-235b-a22b-instruct-2507",
                "qwen3-next-80b-a3b-thinking", "qwen3-next-80b-a3b-instruct",
                "qwen3-32b", "qwen3-30b-a3b", "qwen3-30b-a3b-instruct-2507",
                "qwen3-14b", "qwen3-8b", "qwen-turbo"
            ],
            context: 131_072
        )
        add(["qwen3-30b-a3b-thinking-2507"], context: 81_920)
        add(["qwen-max"], context: 32_768)
        add(
            ["qwen-long", "qwen-long-2025-01-25", "qwen-long-latest"],
            context: 10_000_000
        )
        return catalog
    }()

    private static let dashScopeMultimodalEndpointContextCatalog: [String: ContextCatalogEntry] = {
        var catalog: [String: ContextCatalogEntry] = [:]
        func add(_ keys: [String], context: Int, output: Int? = nil) {
            let entry = ContextCatalogEntry(
                contextWindowTokens: context,
                outputTokenLimit: output
            )
            for key in keys {
                catalog[normalizedCatalogModelID(key)] = entry
            }
        }

        add(
            ["qwen3.8-max"],
            context: 1_000_000,
            output: 131_072
        )
        add(["qwen3.8-max-preview"], context: 1_000_000)
        add(
            [
                "qwen3.7-max-2026-06-08",
                "qwen3.7-plus", "qwen3.7-plus-2026-05-26",
                "qwen3.7-flash", "qwen3.7-flash-2026-07-15",
                "qwen3.6-plus", "qwen3.6-plus-2026-04-02",
                "qwen3.6-flash", "qwen3.6-flash-2026-04-16",
                "qwen3.5-plus", "qwen3.5-plus-2026-02-15",
                "qwen3.5-flash", "qwen3.5-flash-2026-02-23"
            ],
            context: 1_000_000,
            output: 131_072
        )
        add(
            ["qwen3.6-35b-a3b"],
            context: 262_144,
            output: 65_536
        )
        add(
            [
                "qwen3.5-397b-a17b", "qwen3.5-122b-a10b",
                "qwen3.5-35b-a3b", "qwen3.5-27b"
            ],
            context: 32_768,
            output: 8_192
        )
        add(["qwen-omni-turbo"], context: 32_768)
        return catalog
    }()

    private static func contextCatalog(
        keys: [String],
        context: Int,
        output: Int?
    ) -> [String: ContextCatalogEntry] {
        let entry = ContextCatalogEntry(
            contextWindowTokens: context,
            outputTokenLimit: output
        )
        var catalog: [String: ContextCatalogEntry] = [:]
        for key in keys {
            catalog[normalizedCatalogModelID(key)] = entry
        }
        return catalog
    }

    private static func catalogMetadata(for model: String) -> DiscoveredModelMetadata {
        let keys = catalogLookupKeys(for: model)

        if let key = keys.first,
           let entry = officialContextCatalog[key] {
            return entry.metadata(source: .catalog)
        }

        for key in keys {
            if let entry = thirdPartyContextCatalog[key] {
                return entry.metadata(source: .thirdPartyCatalog)
            }
        }

        for key in keys.dropFirst() {
            if let entry = officialContextCatalog[key] {
                return entry.metadata(source: .thirdPartyCatalog)
            }
        }

        return DiscoveredModelMetadata()
    }

    private static func familyEstimateMetadata(for model: String) -> DiscoveredModelMetadata {
        for key in catalogLookupKeys(for: model) {
            if let entry = familyEstimateContextCatalog.first(where: { $0.matches(key) }) {
                return entry.metadata
            }
        }
        return DiscoveredModelMetadata()
    }

    private static let officialContextCatalog: [String: ContextCatalogEntry] = {
        var catalog: [String: ContextCatalogEntry] = [:]

        func add(
            _ keys: [String],
            context: Int,
            output: Int? = nil
        ) {
            let entry = ContextCatalogEntry(contextWindowTokens: context, outputTokenLimit: output)
            for key in keys {
                catalog[normalizedCatalogModelID(key)] = entry
            }
        }

        // 第 113 条（10-30 按 OpenAI 官方模型页）：GPT-6 这几个上下文 1,050,000、输出 128,000。
        add(
            ["gpt-6-astra", "gpt-6.1-sol", "gpt-6.1-terra", "gpt-6-luna"],
            context: 1_050_000,
            output: 128_000
        )
        add(
            ["gpt-5.6", "gpt-5.6-sol", "gpt-5.6-terra", "gpt-5.6-luna"],
            context: 1_050_000,
            output: 128_000
        )
        add(
            ["gpt-5.5", "gpt-5.5-2026-04-23", "gpt-5.5-pro", "gpt-5.5-pro-2026-04-23"],
            context: 1_050_000,
            output: 128_000
        )
        add(
            ["gpt-5.4", "gpt-5.4-2026-03-05", "gpt-5.4-pro", "gpt-5.4-pro-2026-03-05"],
            context: 1_050_000,
            output: 128_000
        )
        add(
            [
                "gpt-5.4-mini", "gpt-5.4-mini-2026-03-17",
                "gpt-5.4-nano", "gpt-5.4-nano-2026-03-17",
                "gpt-5.3-codex"
            ],
            context: 400_000,
            output: 128_000
        )
        add(["gpt-5"], context: 400_000, output: 128_000)
        add(["gpt-5-mini", "gpt-5-nano", "gpt-5-1", "gpt-5-2"], context: 400_000, output: 128_000)
        add(["gpt-5-chat-latest", "gpt-5.1-chat-latest"], context: 128_000, output: 16_384)
        add(["gpt-4-1", "gpt-4.1", "gpt-4-1-mini", "gpt-4.1-mini", "gpt-4-1-nano", "gpt-4.1-nano"], context: 1_047_576, output: 32_768)
        add(["gpt-4o", "gpt-4o-mini"], context: 128_000, output: 16_384)
        add(["o1", "o1-mini", "o1-preview"], context: 128_000, output: 65_536)
        add(["o3", "o3-mini", "o4-mini"], context: 200_000, output: 100_000)

        // 第 113 条（10-30 按 Anthropic 官方模型表）：5.x 和 Haiku 5.5 都是 1M / 128K。
        add(
            [
                "claude-fable-5-1", "claude-mythos-5-1",
                "claude-fable-5", "claude-mythos-5", "claude-mythos-preview",
                "claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5",
                "claude-opus-5", "claude-sonnet-5"
            ],
            context: 1_000_000,
            output: 128_000
        )
        add(["claude-opus-4-6", "claude-opus-4-7", "claude-opus-4-8"], context: 1_000_000, output: 128_000)
        add(["claude-sonnet-4-6"], context: 1_000_000, output: 128_000)
        add(["claude-opus-4", "claude-opus-4-1"], context: 200_000, output: 32_000)
        add(["claude-opus-4-5"], context: 200_000, output: 64_000)
        add(["claude-sonnet-4", "claude-sonnet-4-5"], context: 200_000, output: 64_000)
        add(["claude-haiku-3-5"], context: 200_000, output: 8_192)
        add(["claude-haiku-4-5", "claude-haiku-4-5-20251001"], context: 200_000, output: 64_000)
        add(["claude-3-7-sonnet", "claude-3-5-sonnet", "claude-3-5-haiku", "claude-3-opus"], context: 200_000, output: 8_192)
        add(["claude-3-haiku", "claude-3-haiku-20240307", "claude-3-sonnet", "claude-3-sonnet-20240229"], context: 200_000, output: 4_096)
        add(["claude-3-opus-20240229", "claude-3-5-sonnet-20240620", "claude-3-5-sonnet-20241022"], context: 200_000, output: 8_192)
        add(["claude-3-5-haiku-20241022", "claude-3-7-sonnet-20250219"], context: 200_000, output: 64_000)
        add(["claude-sonnet-4-20250514", "claude-sonnet-4-5-20250929"], context: 200_000, output: 64_000)
        add(["claude-opus-4-20250514", "claude-opus-4-1-20250805"], context: 200_000, output: 32_000)
        add(["claude-opus-4-5-20251101"], context: 200_000, output: 64_000)

        add(
            [
                "gemini-4-argon", "gemini-3.8-flash",
                "gemini-3.7-flash", "gemini-3.6-flash",
                "gemini-3.5-flash", "gemini-3.5-flash-lite",
                "gemini-3.1-flash-lite",
                "gemini-3.1-pro-preview", "gemini-3.1-pro-preview-customtools",
                "gemini-3-flash-preview"
            ],
            context: 1_048_576,
            output: 65_536
        )
        add(["gemini-2-5-pro", "gemini-2.5-pro", "gemini-2-5-flash", "gemini-2.5-flash"], context: 1_048_576, output: 65_536)
        add(["gemini-2-5-flash-lite", "gemini-2.5-flash-lite"], context: 1_048_576, output: 65_536)
        add(["gemini-2-0-flash", "gemini-2.0-flash", "gemini-1-5-pro", "gemini-1.5-pro"], context: 1_048_576, output: 8_192)
        add(["gemini-1-5-flash", "gemini-1.5-flash"], context: 1_048_576, output: 8_192)

        // 第 113 条（10-30 按 DeepSeek 官方）：deepseek-flash（别名 deepseek-v4-flash 等）、deepseek-v4-pro 1,048,576 / 393,216。
        add(
            ["deepseek-flash", "deepseek-v4-pro", "deepseek-v4-flash", "deepseek-v4-flash-vision-exp"],
            context: 1_048_576,
            output: 393_216
        )

        add(["qwen-plus", "qwen-flash"], context: 1_000_000)
        add(["qwen-turbo"], context: 131_072)
        add(["qwen-max"], context: 32_768)
        add(["qwen3-max"], context: 262_144)
        add(["qwen3.8-max", "qwen3.8-max-0902"], context: 1_000_000, output: 131_072)
        add(["qwen3.8-flash"], context: 1_000_000)
        add(["qwen3.8-max-preview"], context: 1_000_000)
        add(["qwen3.7-max", "qwen3.7-max-preview", "qwen3.7-max-2026-06-08", "qwen3.7-max-2026-05-20", "qwen3.7-max-2026-05-17"], context: 1_000_000)
        add(["qwen3.6-max-preview"], context: 262_144)
        add(["qwen-long", "qwen-long-2025-01-25", "qwen-long-latest"], context: 10_000_000)
        add(["qwen3.7-plus", "qwen3.7-plus-2026-05-26", "qwen3.6-plus", "qwen3.6-plus-2026-04-02", "qwen3.5-plus", "qwen3.5-plus-2026-02-15"], context: 1_000_000)
        add(
            ["qwen3.7-flash", "qwen3.7-flash-2026-07-15"],
            context: 1_000_000,
            output: 131_072
        )
        add(
            [
                "qwen3.6-flash", "qwen3.6-flash-2026-04-16",
                "qwen3.5-flash", "qwen3.5-flash-2026-02-23"
            ],
            context: 1_000_000
        )
        add(["qwen3.6-35b-a3b"], context: 262_144)
        add(["qwen3.5-397b-a17b", "qwen3.5-122b-a10b", "qwen3.5-35b-a3b", "qwen3.5-27b"], context: 262_144)
        add(["qwen3.5-omni-plus"], context: 65_536)
        add(["qwen3-coder-plus", "qwen3-coder-flash"], context: 1_048_576, output: 65_536)
        add(["qwen3-coder-next"], context: 262_144)
        add(["qwen3-coder-480b-a35b-instruct", "qwen3-coder-30b-a3b-instruct"], context: 262_144, output: 65_536)
        add(["qwen3-next-80b-a3b-thinking", "qwen3-next-80b-a3b-instruct"], context: 131_072, output: 32_768)
        add(["qwen3-235b-a22b", "qwen3-32b", "qwen3-30b-a3b", "qwen3-14b", "qwen3-8b", "qwen3-4b", "qwen3-1-7b", "qwen3-0-6b"], context: 131_072, output: 16_384)
        add(["qvq-max", "qwq-plus"], context: 131_072, output: 8_192)

        add(["kimi-k3", "kimi-k3.1-pro", "kimi-k3.1-pro-highspeed"], context: 1_048_576, output: 1_048_576)
        add(
            [
                "kimi-k2.5", "kimi-k2.6",
                "kimi-k2.7-code", "kimi-k2.7-code-highspeed"
            ],
            context: 262_144
        )
        add(["moonshot-v1-8k", "moonshot-v1-8k-vision-preview"], context: 8_192)
        add(["moonshot-v1-32k", "moonshot-v1-32k-vision-preview"], context: 32_768)
        add(["moonshot-v1-128k", "moonshot-v1-128k-vision-preview"], context: 131_072)

        add(["minimax-m3"], context: 1_000_000)
        add(
            [
                "minimax-m2", "minimax-m2-1", "minimax-m2-1-highspeed",
                "minimax-m2-5", "minimax-m2-5-highspeed",
                "minimax-m2-7", "minimax-m2-7-highspeed"
            ],
            context: 204_800
        )
        add(["glm-5-3", "glm-5.3", "glm-5.3[1m]", "glm-5.3-flash", "glm-5.3-flashx", "glm-5.3-flashx-legal"], context: 1_000_000, output: 128_000)
        add(["glm-5-2", "glm-5.2"], context: 1_000_000, output: 128_000)
        add(["glm-5", "glm-5-turbo", "glm-5.1", "glm-4.7", "glm-4.7-flashx", "glm-4.7-flash", "glm-4.6"], context: 200_000, output: 128_000)
        add(["glm-4.5", "glm-4.5-air", "glm-4.5-airx", "glm-4.5-flash"], context: 128_000, output: 96_000)
        add(["glm-4-flashx-250414", "glm-4-flash-250414"], context: 128_000, output: 16_000)
        add(["glm-4-long"], context: 1_000_000, output: 4_096)
        add(["glm-5v-turbo"], context: 200_000, output: 128_000)
        add(["glm-4.6v", "glm-4.6v-flash"], context: 128_000, output: 32_000)
        add(["glm-4.1v-thinking-flashx", "glm-4.1v-thinking-flash"], context: 64_000, output: 16_000)
        add(["glm-4v-flash"], context: 16_000, output: 1_000)
        add(
            [
                "mimo-v2-5", "mimo-v2.5",
                "mimo-v2-5-pro", "mimo-v2.5-pro",
                "mimo-v2-5-pro-ultraspeed", "mimo-v2.5-pro-ultraspeed"
            ],
            context: 1_000_000,
            output: 131_072
        )

        add(
            [
                "grok-4-6", "grok-4.6",
                "grok-4-5", "grok-4.5", "grok-4-5-latest", "grok-4.5-latest",
                "grok-build-latest"
            ],
            context: 500_000
        )
        add(
            [
                "grok-4.20-0309-reasoning", "grok-4.20", "grok-4.20-reasoning",
                "grok-4.20-reasoning-latest", "grok-4.20-0309",
                "grok-4.20-0309-non-reasoning", "grok-4.20-non-reasoning",
                "grok-4.20-non-reasoning-latest",
                "grok-4.20-multi-agent-0309", "grok-4.20-multi-agent",
                "grok-4.20-multi-agent-latest"
            ],
            context: 1_000_000
        )
        add(["grok-4.3", "grok-4.3-latest", "grok-latest"], context: 1_000_000)
        add(["grok-build-0.1", "grok-code-fast-1", "grok-code-fast", "grok-code-fast-1-0825"], context: 256_000)
        add(["grok-4", "grok-4-1", "grok-4.1", "grok-3", "grok-3-mini"], context: 256_000, output: 64_000)

        add(
            [
                "amazon-nova-premier", "amazon-nova-premier-v1",
                "amazon.nova-premier-v1:0", "us.amazon.nova-premier-v1:0"
            ],
            context: 1_000_000,
            output: 25_000
        )
        add(
            [
                "amazon-nova-2-lite-v1", "amazon.nova-2-lite-v1:0",
                "us.amazon.nova-2-lite-v1:0", "eu.amazon.nova-2-lite-v1:0",
                "jp.amazon.nova-2-lite-v1:0", "global.amazon.nova-2-lite-v1:0"
            ],
            context: 1_000_000,
            output: 65_000
        )
        add(
            [
                "amazon-nova-pro", "amazon-nova-pro-v1", "amazon.nova-pro-v1:0",
                "us.amazon.nova-pro-v1:0", "eu.amazon.nova-pro-v1:0",
                "amazon-nova-lite", "amazon-nova-lite-v1", "amazon.nova-lite-v1:0",
                "us.amazon.nova-lite-v1:0", "eu.amazon.nova-lite-v1:0"
            ],
            context: 300_000,
            output: 5_000
        )
        add(
            [
                "amazon-nova-micro", "amazon-nova-micro-v1", "amazon.nova-micro-v1:0",
                "us.amazon.nova-micro-v1:0", "eu.amazon.nova-micro-v1:0"
            ],
            context: 128_000,
            output: 5_000
        )

        add(["doubao-seed-evolving"], context: 1_024_000, output: 256_000)
        add(["doubao-seed-2-1-pro-260628", "doubao-seed-2-1-turbo-260628"], context: 256_000, output: 256_000)
        add(
            [
                "doubao-seed-2-0-pro-260215", "doubao-seed-2-0-code-preview-260215",
                "doubao-seed-2-0-lite-260215", "doubao-seed-2-0-lite-260428",
                "doubao-seed-2-0-mini-260215", "doubao-seed-2-0-mini-260428"
            ],
            context: 256_000,
            output: 128_000
        )
        add(["doubao-seed-character-260628"], context: 128_000, output: 32_000)
        add(["doubao-seed-1-8-251228", "doubao-seed-1.6", "doubao-seed-1.6-flash"], context: 256_000, output: 32_000)

        add(["ernie-5.1", "ernie-5.0", "ernie-5.0-thinking-preview", "ernie-5.0-thinking-latest", "ernie-5.0-thinking-exp"], context: 128_000, output: 65_536)
        add(["ernie-4.5-turbo-128k", "ernie-4.5-turbo-20260402"], context: 128_000, output: 12_288)
        add(["ernie-4.5-turbo-32k"], context: 32_000, output: 12_288)
        add(["ernie-4.5-turbo-vl"], context: 128_000, output: 16_384)
        add(["ernie-4.5-turbo-vl-32k"], context: 32_000, output: 12_288)
        add(["ernie-x1.1-preview", "ernie-x1.1"], context: 64_000, output: 65_536)
        add(
            ["baichuan-m3-plus", "baichuan-m3", "baichuan-m2-plus", "baichuan-m2"],
            context: 32_000,
            output: 32_000
        )
        add(
            [
                "baichuan4-turbo", "baichuan-4-turbo",
                "baichuan4-air", "baichuan-4-air",
                "baichuan4", "baichuan-4"
            ],
            context: 32_000,
            output: 2_048
        )

        add(["hunyuan-turbos", "hunyuan-turbos-latest", "hunyuan-large", "hunyuan-standard"], context: 128_000, output: 8_192)

        return catalog
    }()

    private static let thirdPartyContextCatalog: [String: ContextCatalogEntry] = {
        var catalog: [String: ContextCatalogEntry] = [:]

        func add(
            _ keys: [String],
            context: Int,
            output: Int? = nil
        ) {
            let entry = ContextCatalogEntry(contextWindowTokens: context, outputTokenLimit: output)
            for key in keys {
                catalog[normalizedCatalogModelID(key)] = entry
            }
        }

        add(["claude-4-8", "claude4-8", "claude4.8", "claude-4-8-thinking"], context: 1_000_000, output: 128_000)
        add(["claude-4-6", "claude4-6", "claude4.6", "claude-4-7", "claude4-7", "claude4.7"], context: 1_000_000, output: 128_000)
        add(["claude-4-5", "claude4-5", "claude4.5", "claude-4-5-thinking"], context: 200_000, output: 64_000)
        add(["anthropic/claude-opus-4-8"], context: 1_000_000, output: 128_000)
        add(["anthropic/claude-sonnet-4-5", "anthropic/claude-haiku-4-5"], context: 200_000, output: 64_000)
        add(
            ["openai/gpt-5.6", "openai/gpt-5.6-sol", "openai/gpt-5.6-terra", "openai/gpt-5.6-luna"],
            context: 1_050_000,
            output: 128_000
        )
        add(["x-ai/grok-4.5", "x-ai/grok-4.5-latest"], context: 500_000)
        add(
            [
                "x-ai/grok-4.20", "x-ai/grok-4.20-reasoning",
                "x-ai/grok-4.20-non-reasoning", "x-ai/grok-4.20-multi-agent"
            ],
            context: 1_000_000
        )
        add(["openai/gpt-5", "openai/gpt-5-mini"], context: 400_000, output: 128_000)
        add(["openai/gpt-4.1"], context: 1_047_576, output: 32_768)
        add(["openai/gpt-4o"], context: 128_000, output: 16_384)
        add(["gemini-3-pro", "gemini-3.1-pro"], context: 1_048_576, output: 65_536)
        add(["google/gemini-3.5-flash", "google/gemini-3.5-flash-lite", "google/gemini-3.1-pro-preview", "google/gemini-2.5-pro", "google/gemini-2.5-flash"], context: 1_048_576, output: 65_536)
        add(["qwen/qwen3.7-max", "qwen/qwen3.7-plus", "qwen/qwen3.6-flash"], context: 1_000_000, output: 65_536)
        add(["qwen/qwen2.5-72b-instruct", "qwen/qwen2.5-32b-instruct", "qwen2-5-72b-instruct", "qwen2.5-72b-instruct", "qwen2-5-32b-instruct", "qwen2.5-32b-instruct"], context: 131_072, output: 8_192)
        add(["qwen/qwen2.5-14b-instruct", "qwen/qwen2.5-7b-instruct", "qwen2-5-14b-instruct", "qwen2.5-14b-instruct", "qwen2-5-7b-instruct", "qwen2.5-7b-instruct"], context: 131_072, output: 8_192)
        add(["qwen/qwen2.5-coder-32b-instruct", "qwen/qwen2.5-coder-14b-instruct", "qwen2-5-coder-32b-instruct", "qwen2.5-coder-32b-instruct", "qwen2-5-coder-14b-instruct", "qwen2.5-coder-14b-instruct"], context: 131_072, output: 8_192)
        add(["qwen/qwen2.5-vl-72b-instruct", "qwen/qwen2.5-vl-32b-instruct", "qwen/qwen2.5-vl-7b-instruct", "qwen2-5-vl-72b-instruct", "qwen2.5-vl-72b-instruct", "qwen2-5-vl-32b-instruct", "qwen2.5-vl-32b-instruct", "qwen2-5-vl-7b-instruct", "qwen2.5-vl-7b-instruct"], context: 131_072, output: 8_192)
        add(["deepseek-ai/deepseek-v4-pro", "deepseek-ai/deepseek-v4-flash"], context: 1_000_000, output: 384_000)
        add(["deepseek-v3", "deepseek-v3.1", "deepseek-v3.2", "deepseek-r1", "deepseek-ai/deepseek-v3", "deepseek-ai/deepseek-v3.1", "deepseek-ai/deepseek-r1"], context: 128_000, output: 65_536)

        add(["minimax-m1"], context: 1_000_000, output: 131_072)
        add(["glm-4", "glm-4-plus", "glm-4-air", "glm-4-flash", "glm-4v", "glm-4v-plus"], context: 128_000, output: 4_096)
        add(["glm-z1-air", "glm-z1-airx"], context: 32_000, output: 16_384)
        add(["doubao-seed-2.1-pro", "doubao-seed-2.1-turbo"], context: 256_000, output: 256_000)
        add(["doubao-seed-2.0-pro", "doubao-seed-2.0-code", "doubao-seed-2.0-lite", "doubao-seed-2.0-mini"], context: 256_000, output: 128_000)
        add(["doubao-seed-1.6-thinking"], context: 256_000, output: 32_000)
        add(["doubao-1.5-pro-256k", "doubao-1.5-thinking-pro"], context: 256_000, output: 16_384)
        add(["ernie-x1-32k", "ernie-x1-turbo-32k", "ernie-4.5-8k-preview"], context: 32_000, output: 16_384)

        add(["llama-4-scout", "meta-llama-4-scout", "meta-llama/llama-4-scout"], context: 10_000_000, output: 32_768)
        add(["llama-4-maverick", "meta-llama-4-maverick", "meta-llama/llama-4-maverick"], context: 1_000_000, output: 32_768)
        add(["llama-3-3-70b-instruct", "llama-3.3-70b-instruct", "meta-llama-3-3-70b-instruct"], context: 131_072, output: 32_768)
        add(["llama-3-2-90b-vision-instruct", "llama-3.2-90b-vision-instruct", "llama-3-2-11b-vision-instruct", "llama-3.2-11b-vision-instruct"], context: 131_072, output: 16_384)
        add(["llama-3-1-405b-instruct", "llama-3.1-405b-instruct", "llama-3-1-70b-instruct", "llama-3.1-70b-instruct", "llama-3-1-8b-instruct", "llama-3.1-8b-instruct"], context: 131_072, output: 16_384)
        add(["llama-3-70b-instruct", "llama-3-8b-instruct", "llama-2-70b-chat", "llama-2-13b-chat", "llama-2-7b-chat"], context: 8_192, output: 4_096)

        add(["mistral-large", "mistral-large-latest", "mistral-large-2407", "mistral-large-2411"], context: 128_000, output: 16_384)
        add(["mistral-medium", "mistral-medium-latest", "mistral-small", "mistral-small-latest", "mistral-small-2503"], context: 128_000, output: 16_384)
        add(["magistral-medium", "magistral-small", "ministral-8b", "ministral-3b"], context: 128_000, output: 16_384)
        add(["codestral", "codestral-latest", "codestral-2501"], context: 256_000, output: 16_384)
        add(["devstral-small", "devstral-small-latest", "mixtral-8x7b-instruct", "mixtral-8x22b-instruct"], context: 32_768, output: 8_192)

        add(["gemma-4", "gemma-4-31b", "gemma-4-31b-it", "gemma-4-26b-a4b-it"], context: 262_144, output: 131_072)
        add(["gemma-3-27b-it", "gemma-3-12b-it", "gemma-3-4b-it", "gemma-3-1b-it"], context: 131_072, output: 32_768)
        add(["gemma-3n-e4b-it", "gemma-3n-e2b-it"], context: 128_000, output: 16_384)
        add(["gemma-2-27b-it", "gemma-2-9b-it", "gemma-2-2b-it"], context: 8_192, output: 4_096)

        add(["phi-4", "phi-4-mini", "phi-4-multimodal", "phi-4-reasoning", "phi-4-mini-reasoning"], context: 128_000, output: 16_384)
        add(["phi-3-5-mini", "phi-3.5-mini", "phi-3-mini", "phi-3-medium"], context: 128_000, output: 4_096)
        add(["command-a", "cohere-command-a"], context: 256_000, output: 8_192)
        add(["command-r", "command-r-plus", "command-r7b", "cohere-command-r", "cohere-command-r-plus"], context: 128_000, output: 4_096)
        add(["jamba-large", "jamba-large-1-6", "jamba-large-1-7", "jamba-mini", "jamba-mini-1-6", "jamba-mini-1-7"], context: 256_000, output: 4_096)
        add(["granite-4", "granite-4-1", "granite-4.1", "granite-3-3", "granite-3.3"], context: 131_072, output: 32_768)
        add(["nemotron-4", "nemotron-70b", "nemotron-nano", "nemotron-super"], context: 128_000, output: 16_384)
        add(["internlm3", "internlm3-8b-instruct", "internlm2-5", "internlm2.5"], context: 32_768, output: 8_192)
        add(["yi-large", "yi-large-preview", "yi-lightning", "yi-medium", "yi-34b-chat"], context: 32_768, output: 8_192)

        return catalog
    }()

    private static let familyEstimateContextCatalog: [ContextCatalogPattern] = [
        ContextCatalogPattern(prefix: "gpt-6-", contextWindowTokens: 1_050_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "gpt-5-6", contextWindowTokens: 1_050_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "gpt-5-5", contextWindowTokens: 1_050_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "gpt-5-4-pro", contextWindowTokens: 1_050_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "gpt-5-4-mini", contextWindowTokens: 400_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "gpt-5-4-nano", contextWindowTokens: 400_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "gpt-5-4", contextWindowTokens: 1_050_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "gpt-5-3-codex", contextWindowTokens: 400_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "gpt-5-", contextWindowTokens: 400_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "claude-fable-5", contextWindowTokens: 1_000_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "claude-mythos-5", contextWindowTokens: 1_000_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "claude-mythos-preview", contextWindowTokens: 1_000_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "claude-opus-5", contextWindowTokens: 1_000_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "claude-sonnet-5", contextWindowTokens: 1_000_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "claude-haiku-5", contextWindowTokens: 1_000_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "claude-opus-4-8", contextWindowTokens: 1_000_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "claude-opus-4-7", contextWindowTokens: 1_000_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "claude-opus-4-6", contextWindowTokens: 1_000_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "claude-sonnet-4-6", contextWindowTokens: 1_000_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "claude-4-8", contextWindowTokens: 1_000_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "claude-4-7", contextWindowTokens: 1_000_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "claude-4-6", contextWindowTokens: 1_000_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "claude-4-5", contextWindowTokens: 200_000, outputTokenLimit: 64_000),
        ContextCatalogPattern(prefix: "claude-", contextWindowTokens: 200_000, outputTokenLimit: nil),
        ContextCatalogPattern(prefix: "gemini-4-", contextWindowTokens: 1_048_576, outputTokenLimit: 65_536),
        ContextCatalogPattern(prefix: "gemini-3-", contextWindowTokens: 1_048_576, outputTokenLimit: 65_536),
        ContextCatalogPattern(prefix: "gemini-2-5-", contextWindowTokens: 1_048_576, outputTokenLimit: 65_536),
        ContextCatalogPattern(prefix: "qwen-long", contextWindowTokens: 10_000_000, outputTokenLimit: 32_768),
        ContextCatalogPattern(prefix: "qwen-3-8-", contextWindowTokens: 1_000_000, outputTokenLimit: nil),
        ContextCatalogPattern(prefix: "qwen-3-7-", contextWindowTokens: 1_000_000, outputTokenLimit: 65_536),
        ContextCatalogPattern(prefix: "qwen-3-6-", contextWindowTokens: 1_000_000, outputTokenLimit: 65_536),
        ContextCatalogPattern(prefix: "qwen-3-5-plus", contextWindowTokens: 1_000_000, outputTokenLimit: 65_536),
        ContextCatalogPattern(prefix: "qwen-3-5-flash", contextWindowTokens: 1_000_000, outputTokenLimit: 65_536),
        ContextCatalogPattern(prefix: "qwen-3-coder-", contextWindowTokens: 262_144, outputTokenLimit: 65_536),
        ContextCatalogPattern(prefix: "qwen-3-vl-", contextWindowTokens: 262_144, outputTokenLimit: 32_768),
        ContextCatalogPattern(prefix: "qwen-2-5-", contextWindowTokens: 131_072, outputTokenLimit: 8_192),
        ContextCatalogPattern(prefix: "kimi-k-3", contextWindowTokens: 1_048_576, outputTokenLimit: 1_048_576),
        ContextCatalogPattern(prefix: "kimi-k-2-7-code", contextWindowTokens: 262_144, outputTokenLimit: nil),
        ContextCatalogPattern(prefix: "kimi-k-2-6", contextWindowTokens: 262_144, outputTokenLimit: nil),
        ContextCatalogPattern(prefix: "kimi-k-2-5", contextWindowTokens: 262_144, outputTokenLimit: nil),
        ContextCatalogPattern(prefix: "minimax-m-3", contextWindowTokens: 1_000_000, outputTokenLimit: nil),
        ContextCatalogPattern(prefix: "minimax-m", contextWindowTokens: 204_800, outputTokenLimit: nil),
        ContextCatalogPattern(prefix: "glm-5-3", contextWindowTokens: 1_000_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "glm-5-2", contextWindowTokens: 1_000_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "glm-5v-", contextWindowTokens: 200_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "glm-5-", contextWindowTokens: 200_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "glm-4-7", contextWindowTokens: 200_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "glm-4-6v", contextWindowTokens: 128_000, outputTokenLimit: 32_000),
        ContextCatalogPattern(prefix: "glm-4-6", contextWindowTokens: 200_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "glm-4-5", contextWindowTokens: 128_000, outputTokenLimit: 96_000),
        ContextCatalogPattern(prefix: "glm-4-1v", contextWindowTokens: 64_000, outputTokenLimit: 16_000),
        ContextCatalogPattern(prefix: "mimo-v-2-5", contextWindowTokens: 1_000_000, outputTokenLimit: 131_072),
        ContextCatalogPattern(prefix: "grok-4-6", contextWindowTokens: 500_000, outputTokenLimit: nil),
        ContextCatalogPattern(prefix: "grok-4-5", contextWindowTokens: 500_000, outputTokenLimit: nil),
        ContextCatalogPattern(prefix: "grok-4-20", contextWindowTokens: 1_000_000, outputTokenLimit: nil),
        ContextCatalogPattern(prefix: "grok-4-3", contextWindowTokens: 1_000_000, outputTokenLimit: nil),
        ContextCatalogPattern(prefix: "grok-build-0-1", contextWindowTokens: 256_000, outputTokenLimit: nil),
        ContextCatalogPattern(prefix: "grok-code-fast", contextWindowTokens: 256_000, outputTokenLimit: nil),
        ContextCatalogPattern(prefix: "deepseek-v-4-", contextWindowTokens: 1_048_576, outputTokenLimit: 393_216),
        ContextCatalogPattern(prefix: "deepseek-flash", contextWindowTokens: 1_048_576, outputTokenLimit: 393_216),
        ContextCatalogPattern(prefix: "deepseek-v-3-", contextWindowTokens: 128_000, outputTokenLimit: 65_536),
        ContextCatalogPattern(prefix: "deepseek-r-1-", contextWindowTokens: 128_000, outputTokenLimit: 65_536),
        ContextCatalogPattern(prefix: "llama-4-scout", contextWindowTokens: 10_000_000, outputTokenLimit: 32_768),
        ContextCatalogPattern(prefix: "llama-4-maverick", contextWindowTokens: 1_000_000, outputTokenLimit: 32_768),
        ContextCatalogPattern(prefix: "llama-3-3-", contextWindowTokens: 131_072, outputTokenLimit: 32_768),
        ContextCatalogPattern(prefix: "llama-3-2-", contextWindowTokens: 131_072, outputTokenLimit: 16_384),
        ContextCatalogPattern(prefix: "llama-3-1-", contextWindowTokens: 131_072, outputTokenLimit: 16_384),
        ContextCatalogPattern(prefix: "meta-llama-", contextWindowTokens: 131_072, outputTokenLimit: 16_384),
        ContextCatalogPattern(prefix: "mistral-large", contextWindowTokens: 128_000, outputTokenLimit: 16_384),
        ContextCatalogPattern(prefix: "mistral-medium", contextWindowTokens: 128_000, outputTokenLimit: 16_384),
        ContextCatalogPattern(prefix: "mistral-small", contextWindowTokens: 128_000, outputTokenLimit: 16_384),
        ContextCatalogPattern(prefix: "codestral", contextWindowTokens: 256_000, outputTokenLimit: 16_384),
        ContextCatalogPattern(prefix: "magistral", contextWindowTokens: 128_000, outputTokenLimit: 16_384),
        ContextCatalogPattern(prefix: "mixtral-", contextWindowTokens: 32_768, outputTokenLimit: 8_192),
        ContextCatalogPattern(prefix: "gemma-4-", contextWindowTokens: 262_144, outputTokenLimit: 131_072),
        ContextCatalogPattern(prefix: "gemma-3-", contextWindowTokens: 131_072, outputTokenLimit: 32_768),
        ContextCatalogPattern(prefix: "gemma-2-", contextWindowTokens: 8_192, outputTokenLimit: 4_096),
        ContextCatalogPattern(prefix: "phi-4", contextWindowTokens: 128_000, outputTokenLimit: 16_384),
        ContextCatalogPattern(prefix: "phi-3", contextWindowTokens: 128_000, outputTokenLimit: 4_096),
        ContextCatalogPattern(prefix: "command-", contextWindowTokens: 128_000, outputTokenLimit: 8_192),
        ContextCatalogPattern(prefix: "jamba-", contextWindowTokens: 256_000, outputTokenLimit: 4_096),
        ContextCatalogPattern(prefix: "doubao-seed-evolving", contextWindowTokens: 1_024_000, outputTokenLimit: 256_000),
        ContextCatalogPattern(prefix: "doubao-seed-2-1-", contextWindowTokens: 256_000, outputTokenLimit: 256_000),
        ContextCatalogPattern(prefix: "doubao-seed-2-0-", contextWindowTokens: 256_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "doubao-seed-character", contextWindowTokens: 128_000, outputTokenLimit: 32_000),
        ContextCatalogPattern(prefix: "doubao-seed-translation", contextWindowTokens: 4_000, outputTokenLimit: 3_000),
        ContextCatalogPattern(prefix: "doubao-seed-", contextWindowTokens: 256_000, outputTokenLimit: 32_000),
        ContextCatalogPattern(prefix: "ernie-5-", contextWindowTokens: 128_000, outputTokenLimit: 65_536),
        ContextCatalogPattern(prefix: "ernie-4-5-turbo-vl", contextWindowTokens: 128_000, outputTokenLimit: 16_384),
        ContextCatalogPattern(prefix: "ernie-4-5-turbo", contextWindowTokens: 128_000, outputTokenLimit: 12_288),
        ContextCatalogPattern(prefix: "ernie-4-5-", contextWindowTokens: 128_000, outputTokenLimit: 16_384),
        ContextCatalogPattern(prefix: "ernie-x-1-1", contextWindowTokens: 64_000, outputTokenLimit: 65_536),
        ContextCatalogPattern(prefix: "baichuan-m-3", contextWindowTokens: 32_000, outputTokenLimit: 32_000),
        ContextCatalogPattern(prefix: "baichuan-m-2", contextWindowTokens: 32_000, outputTokenLimit: 32_000),
        ContextCatalogPattern(prefix: "baichuan-4", contextWindowTokens: 32_000, outputTokenLimit: 2_048),
        ContextCatalogPattern(prefix: "granite-", contextWindowTokens: 131_072, outputTokenLimit: 32_768),
        ContextCatalogPattern(prefix: "nemotron-", contextWindowTokens: 128_000, outputTokenLimit: 16_384),
        ContextCatalogPattern(prefix: "internlm", contextWindowTokens: 32_768, outputTokenLimit: 8_192),
        ContextCatalogPattern(prefix: "hunyuan-", contextWindowTokens: 128_000, outputTokenLimit: 8_192)
    ]

    private static func explicitContextWindow(from model: String) -> Int? {
        let unitPatterns: [(pattern: String, multiplier: Double)] = [
            (#"(?i)\b(\d+(?:\.\d+)?)\s*m(?:illion)?(?:[-_ ]?(?:tokens?|context|ctx|window))?\b"#, 1_000_000),
            (#"(?i)\b(\d+(?:\.\d+)?)\s*k(?:[-_ ]?(?:tokens?|context|ctx|window))?\b"#, 1_000),
            (#"(?i)\b(\d+(?:\.\d+)?)[-_ ]?m(?:illion)?(?:[-_ ]?(?:tokens?|context|ctx|window))?\b"#, 1_000_000),
            (#"(?i)\b(\d+(?:\.\d+)?)[-_ ]?k(?:[-_ ]?(?:tokens?|context|ctx|window))?\b"#, 1_000)
        ]

        for entry in unitPatterns {
            guard let value = firstNumberMatching(entry.pattern, in: model) else {
                continue
            }
            return Int(value * entry.multiplier)
        }

        let integerPatterns = [
            #"(?i)\b(?:context|ctx|window|tokens?)[-_ ]*(\d{4,7})\b"#,
            #"(?i)\b(\d{4,7})[-_ ]*(?:context|ctx|window|tokens?)\b"#
        ]

        for pattern in integerPatterns {
            guard let value = firstNumberMatching(pattern, in: model) else {
                continue
            }
            let integer = Int(value)
            if integer >= minimumManualContextWindowTokens {
                return integer
            }
        }

        return nil
    }

    private static func firstNumberMatching(_ pattern: String, in text: String) -> Double? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return nil
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              match.numberOfRanges > 1,
              let valueRange = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return Double(text[valueRange])
    }

    private static func normalizedModelIdentifier(_ value: String) -> String {
        normalizedCatalogModelID(value)
    }

    private static func catalogLookupKeys(for model: String) -> [String] {
        let normalized = normalizedCatalogModelID(model)
        guard !normalized.isEmpty else {
            return []
        }

        var keys: [String] = []
        func append(_ key: String) {
            let normalizedKey = normalizedCatalogModelID(key)
            guard !normalizedKey.isEmpty, !keys.contains(normalizedKey) else {
                return
            }
            keys.append(normalizedKey)
        }

        append(normalized)

        let slashParts = normalized.split(separator: "/").map(String.init)
        if let last = slashParts.last, last != normalized {
            append(last)
        }

        for key in Array(keys) {
            append(strippingVariantSuffixes(from: key))
            append(strippingDateSuffix(from: key))
            append(strippingVariantSuffixes(from: strippingDateSuffix(from: key)))
        }

        return keys
    }

    private static func normalizedCatalogModelID(_ value: String) -> String {
        var text = value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        while text.hasPrefix("models/") {
            text = String(text.dropFirst("models/".count))
        }

        text = text.replacingOccurrences(of: #"([a-z])(\d)"#, with: "$1-$2", options: .regularExpression)
        text = text.replacingOccurrences(of: #"[\s_.,]+"#, with: "-", options: .regularExpression)
        text = text.replacingOccurrences(of: #"-+"#, with: "-", options: .regularExpression)
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return text
    }

    private static func strippingVariantSuffixes(from model: String) -> String {
        var result = model
        let colonSuffixes = [
            ":thinking",
            ":think",
            ":reasoning",
            ":free",
            ":beta",
            ":preview",
            ":latest"
        ]
        let hyphenSuffixes = [
            "-thinking",
            "-think",
            "-reasoning",
            "-no-think",
            "-nothink",
            "-search",
            "-online",
            "-free"
        ]
        let parenSuffixes = [
            "(thinking)",
            "(think)",
            "(reasoning)",
            "(free)",
            "(beta)",
            "(preview)"
        ]

        var changed = true
        while changed {
            changed = false
            for suffix in colonSuffixes where result.hasSuffix(suffix) {
                result = String(result.dropLast(suffix.count))
                changed = true
            }
            for suffix in hyphenSuffixes where result.hasSuffix(suffix) {
                result = String(result.dropLast(suffix.count))
                changed = true
            }
            for suffix in parenSuffixes where result.hasSuffix(suffix) {
                result = String(result.dropLast(suffix.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                changed = true
            }
        }

        return normalizedCatalogModelID(result)
    }

    private static func strippingDateSuffix(from model: String) -> String {
        model.replacingOccurrences(
            of: #"-(?:\d{6}|\d{8}|\d{4}-\d{2}-\d{2})$"#,
            with: "",
            options: .regularExpression
        )
    }

}

private struct ContextCatalogEntry: Sendable {
    let contextWindowTokens: Int
    let outputTokenLimit: Int?

    var metadata: DiscoveredModelMetadata {
        metadata(source: .catalog)
    }

    func metadata(source: ContextWindowMetadataSource) -> DiscoveredModelMetadata {
        DiscoveredModelMetadata(
            contextWindowTokens: contextWindowTokens,
            outputTokenLimit: outputTokenLimit,
            contextWindowSource: source
        )
    }
}

private struct ContextCatalogPattern: Sendable {
    let prefix: String
    let contextWindowTokens: Int
    let outputTokenLimit: Int?

    var metadata: DiscoveredModelMetadata {
        DiscoveredModelMetadata(
            contextWindowTokens: contextWindowTokens,
            outputTokenLimit: outputTokenLimit,
            contextWindowSource: .familyEstimate
        )
    }

    func matches(_ key: String) -> Bool {
        key.hasPrefix(prefix)
    }
}

struct ConfigurationTemplate: Identifiable, Sendable {
    var id: String { title }
    let title: String
    let systemImage: String
    let configuration: APIConfiguration

    static let chatTemplates: [ConfigurationTemplate] = [
        // 海外官方服务
        chatPreset(title: "OpenAI", systemImage: "circle.hexagongrid", baseURL: "https://api.openai.com", protocolMode: .responses),
        chatPreset(title: "Claude", systemImage: "text.bubble", baseURL: "https://api.anthropic.com", protocolMode: .anthropicMessages),
        chatPreset(title: "Gemini", systemImage: "diamond", baseURL: "https://generativelanguage.googleapis.com", protocolMode: .geminiGenerateContent),
        chatPreset(title: "Grok", systemImage: "bolt", baseURL: "https://api.x.ai", protocolMode: .responses),
        chatPreset(title: "OpenRouter", systemImage: "point.3.connected.trianglepath.dotted", baseURL: "https://openrouter.ai/api/v1", protocolMode: .chatCompletions),

        // 国内常用服务
        chatPreset(title: "DeepSeek", systemImage: "brain", baseURL: "https://api.deepseek.com", protocolMode: .chatCompletions),
        chatPreset(title: "千问原生文本", systemImage: "cloud", baseURL: "https://dashscope.aliyuncs.com", protocolMode: .dashScopeChat),
        chatPreset(title: "千问原生多模态", systemImage: "photo.on.rectangle", baseURL: "https://dashscope.aliyuncs.com", protocolMode: .dashScopeMultimodalChat),
        chatPreset(title: "Kimi", systemImage: "moon.stars", baseURL: "https://api.moonshot.cn/v1", protocolMode: .chatCompletions),
        chatPreset(title: "GLM", systemImage: "bolt.horizontal.circle", baseURL: "https://open.bigmodel.cn/api/paas/v4", protocolMode: .chatCompletions),
        chatPreset(title: "MiniMax", systemImage: "m.square", baseURL: "https://api.minimaxi.com/v1", protocolMode: .chatCompletions),
        chatPreset(title: "硅基流动", systemImage: "cpu", baseURL: "https://api.siliconflow.cn/v1", protocolMode: .chatCompletions),

        // 本地服务
        chatPreset(title: "LM Studio", systemImage: "desktopcomputer", baseURL: "http://127.0.0.1:1234/v1", protocolMode: .chatCompletions),
        chatPreset(title: "Ollama", systemImage: "server.rack", baseURL: "http://127.0.0.1:11434/v1", protocolMode: .chatCompletions)
    ]

    static let imageTemplates: [ConfigurationTemplate] = [
        imagePreset(title: "OpenAI 生图", systemImage: "photo", configuration: .openAIImages),
        imagePreset(title: "Gemini 生图", systemImage: "photo.stack", configuration: .geminiImages),
        imagePreset(title: "Grok 生图", systemImage: "photo.artframe", configuration: .grokImage),
        imagePreset(title: "千问生图", systemImage: "character.book.closed", configuration: .dashScopeQwenImage),
        imagePreset(title: "万相生图", systemImage: "paintbrush.pointed", configuration: .dashScopeNativeImage)
    ]

    static let defaults = chatTemplates + imageTemplates

    static func templates(for category: APIProtocolCategory) -> [ConfigurationTemplate] {
        category == .chat ? chatTemplates : imageTemplates
    }

    static func blankTemplate(for category: APIProtocolCategory) -> ConfigurationTemplate {
        var configuration: APIConfiguration
        let title: String
        switch category {
        case .chat:
            configuration = .blankProvider
            title = "空白对话配置"
        case .imageGeneration:
            configuration = .blankImageProvider
            title = "空白图片配置"
        }
        configuration.hasSelectedRequestFormat = false
        configuration = configuration.providerCompatibleConfiguration
            .normalizedContextWindowConfiguration()
        return ConfigurationTemplate(
            title: title,
            systemImage: "plus",
            configuration: configuration
        )
    }

    private static func chatPreset(
        title: String,
        systemImage: String,
        baseURL: String,
        protocolMode: APIProtocolMode
    ) -> ConfigurationTemplate {
        ConfigurationTemplate(
            title: title,
            systemImage: systemImage,
            configuration: APIConfiguration(
                name: title,
                baseURL: baseURL,
                model: "",
                instructions: "",
                protocolMode: protocolMode,
                memoryMode: protocolMode == .responses ? .automatic : .manualTranscript,
                streamResponses: true,
                temperature: 0.7,
                discoveredModels: [],
                discoveredModelMetadata: [:]
            )
        )
    }

    private static func imagePreset(
        title: String,
        systemImage: String,
        configuration: APIConfiguration
    ) -> ConfigurationTemplate {
        var copy = configuration
        copy.name = title
        copy.model = ""
        copy.discoveredModels = []
        copy.discoveredModelMetadata = [:]
        return ConfigurationTemplate(title: title, systemImage: systemImage, configuration: copy)
    }
}

struct TextOption: Identifiable, Sendable {
    var id: String { value }
    let title: String
    let value: String
}

struct ProviderModelOption: Identifiable, Hashable, Sendable {
    var id: String { value }
    let title: String
    let value: String
    let contextLimit: String?
    let outputLimit: String?
    let supportsReasoning: Bool
    let supportsTools: Bool
    let supportsVision: Bool
    let supportsWebSearch: Bool

    init(
        title: String,
        value: String,
        contextLimit: String? = nil,
        outputLimit: String? = nil,
        supportsReasoning: Bool = false,
        supportsTools: Bool = true,
        supportsVision: Bool = false,
        supportsWebSearch: Bool = false
    ) {
        self.title = title
        self.value = value
        self.contextLimit = contextLimit
        self.outputLimit = outputLimit
        self.supportsReasoning = supportsReasoning
        self.supportsTools = supportsTools
        self.supportsVision = supportsVision
        self.supportsWebSearch = supportsWebSearch
    }
}

struct ProviderModelGroup: Identifiable, Sendable {
    var id: UUID { configurationID }
    let configurationID: UUID
    let providerName: String
    let systemImage: String
    let configurations: [APIConfiguration]
    let models: [ProviderModelOption]
}

enum ModelCatalog {
    static func providerName(for configuration: APIConfiguration) -> String {
        let name = configuration.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty {
            return "未命名"
        }
        return name
    }

    static func providerIcon(for providerName: String, configuration: APIConfiguration? = nil) -> String {
        let name = providerName.lowercased()
        if name.contains("deepseek") {
            return "whale"
        }
        if name.contains("qwen") {
            return "cloud"
        }
        if name.contains("claude") {
            return "text.bubble"
        }
        if name.contains("suncode") {
            return "terminal"
        }
        if name.contains("xai") || name.contains("grok") {
            return "bolt"
        }
        if name.contains("lm studio") {
            return "server.rack"
        }
        if name.contains("gemini") {
            return "diamond"
        }
        if name.contains("openai") {
            return "circle.hexagongrid"
        }
        if name.contains("openrouter") {
            return "point.3.connected.trianglepath.dotted"
        }
        return configuration?.protocolMode.systemImage ?? "server.rack"
    }

    static func models(for configuration: APIConfiguration) -> [ProviderModelOption] {
        var seen = Set<String>()
        var modelIDs = configuration.discoveredModels.filter {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && seen.insert($0).inserted
        }

        if !configuration.model.isEmpty, !seen.contains(configuration.model) {
            modelIDs.insert(configuration.model, at: 0)
        }

        return modelIDs.map {
            ProviderModelOption(
                title: displayName(for: $0),
                value: $0,
                contextLimit: contextLimit(for: $0, configuration: configuration),
                outputLimit: configuration.detectedOutputTokenLimit(for: $0).map {
                    APIConfiguration.formattedTokenLimit($0)
                },
                supportsReasoning: $0.localizedCaseInsensitiveContains("reason")
                    || $0.localizedCaseInsensitiveContains("pro"),
                supportsTools: configuration.protocolMode.supportsLocalTools,
                supportsVision: configuration.protocolMode.isImageGeneration
                    || $0.localizedCaseInsensitiveContains("image")
                    || $0.localizedCaseInsensitiveContains("vision"),
                supportsWebSearch: configuration.supportsNativeWebSearch
            )
        }
    }

    private static func displayName(for model: String) -> String {
        model
            .split(separator: "/")
            .last
            .map(String.init) ?? model
    }

    private static func contextLimit(for model: String, configuration: APIConfiguration) -> String? {
        guard !configuration.protocolMode.isImageGeneration else {
            return nil
        }
        let tokens = configuration.detectedContextWindowTokens(for: model)
            ?? APIConfiguration.fallbackContextWindowTokens
        return APIConfiguration.formattedTokenLimit(tokens)
    }

    static func displayTitle(for model: String, configuration: APIConfiguration) -> String {
        models(for: configuration).first { $0.value == model }?.title ?? model
    }

    static func groupedConfigurations(_ configurations: [APIConfiguration]) -> [ProviderModelGroup] {
        configurations.map { configuration in
            let providerName = providerName(for: configuration)
            return ProviderModelGroup(
                configurationID: configuration.id,
                providerName: providerName,
                systemImage: providerIcon(for: providerName, configuration: configuration),
                configurations: [configuration],
                models: models(for: configuration)
            )
        }
    }
}

enum ConfigurationOptions {
    static let baseURLs: [TextOption] = [
        TextOption(title: "OpenAI", value: "https://api.openai.com"),
        TextOption(title: "OpenAI /v1", value: "https://api.openai.com/v1"),
        TextOption(title: "Suncode", value: "https://ai.suncode.space/v1"),
        TextOption(title: "Gemini CLI", value: "https://www.packyapi.com"),
        TextOption(title: "Google Gemini", value: "https://generativelanguage.googleapis.com"),
        TextOption(title: "Anthropic", value: "https://api.anthropic.com"),
        TextOption(title: "百炼原生 北京", value: "https://dashscope.aliyuncs.com"),
        TextOption(title: "百炼原生 新加坡", value: "https://dashscope-intl.aliyuncs.com"),
        TextOption(title: "百炼原生 美国（弗吉尼亚）", value: "https://dashscope-us.aliyuncs.com"),
        TextOption(title: "Qwen 百炼 北京", value: "https://dashscope.aliyuncs.com/compatible-mode/v1"),
        TextOption(title: "Qwen 百炼 新加坡", value: "https://dashscope-intl.aliyuncs.com/compatible-mode/v1"),
        TextOption(title: "Qwen 百炼 美国（弗吉尼亚）", value: "https://dashscope-us.aliyuncs.com/compatible-mode/v1"),
        TextOption(title: "DeepSeek", value: "https://api.deepseek.com"),
        TextOption(title: "智谱 GLM", value: "https://open.bigmodel.cn/api/paas/v4"),
        TextOption(title: "Z.AI GLM", value: "https://api.z.ai/api/paas/v4"),
        TextOption(title: "OpenRouter", value: "https://openrouter.ai/api/v1"),
        TextOption(title: "硅基流动", value: "https://api.siliconflow.cn/v1"),
        TextOption(title: "Kimi 中国", value: "https://api.moonshot.cn/v1"),
        TextOption(title: "Kimi 国际", value: "https://api.moonshot.ai/v1"),
        TextOption(title: "MiniMax 中国", value: "https://api.minimaxi.com/v1"),
        TextOption(title: "MiniMax 国际", value: "https://api.minimax.io/v1"),
        TextOption(title: "xAI", value: "https://api.x.ai"),
        TextOption(title: "xAI /v1", value: "https://api.x.ai/v1"),
        TextOption(title: "本地 LM Studio", value: "http://127.0.0.1:1234/v1"),
        TextOption(title: "本地 Ollama", value: "http://127.0.0.1:11434/v1")
    ]

    static func models(for mode: APIProtocolMode) -> [TextOption] {
        switch mode {
        case .responses:
            return [
                TextOption(title: "GPT-4.1", value: "gpt-4.1"),
                TextOption(title: "GPT-4.1 mini", value: "gpt-4.1-mini"),
                TextOption(title: "GPT-4.1 nano", value: "gpt-4.1-nano"),
                TextOption(title: "GPT-4o", value: "gpt-4o"),
                TextOption(title: "GPT-4o mini", value: "gpt-4o-mini"),
                TextOption(title: "Suncode Codex", value: "gpt-5.6-sol")
            ]
        case .chatCompletions:
            return [
                TextOption(title: "GPT-4.1", value: "gpt-4.1"),
                TextOption(title: "GPT-4.1 mini", value: "gpt-4.1-mini"),
                TextOption(title: "GPT-4o", value: "gpt-4o"),
                TextOption(title: "GPT-4o mini", value: "gpt-4o-mini"),
                TextOption(title: "Gemini 3.1 Pro Preview", value: "gemini-3.1-pro-preview"),
                TextOption(title: "Qwen 3.7 Max", value: "qwen3.7-max"),
                TextOption(title: "Qwen 3.7 Plus", value: "qwen3.7-plus"),
                TextOption(title: "Qwen 3.6 Flash", value: "qwen3.6-flash"),
                TextOption(title: "Qwen Plus", value: "qwen-plus"),
                TextOption(title: "DeepSeek V4 Pro", value: "deepseek-v4-pro"),
                TextOption(title: "DeepSeek V4 Flash", value: "deepseek-v4-flash"),
                TextOption(title: "OpenRouter Auto", value: "openrouter/auto"),
                TextOption(title: "Kimi 8K", value: "moonshot-v1-8k"),
                TextOption(title: "Kimi 32K", value: "moonshot-v1-32k"),
                TextOption(title: "Kimi 128K", value: "moonshot-v1-128k"),
                TextOption(title: "硅基 DeepSeek V3", value: "deepseek-ai/DeepSeek-V3"),
                TextOption(title: "硅基 Qwen2.5 Coder", value: "Qwen/Qwen2.5-Coder-32B-Instruct")
            ]
        case .anthropicMessages:
            return [
                TextOption(title: "Claude Opus 4.6", value: "claude-opus-4-6"),
                TextOption(title: "Claude Sonnet 4.6", value: "claude-sonnet-4-6"),
                TextOption(title: "Claude Haiku 4.5", value: "claude-haiku-4-5-20251001")
            ]
        case .geminiGenerateContent:
            return [
                TextOption(title: "Gemini CLI", value: "gemini-3.1-pro-preview"),
                TextOption(title: "Gemini 2.5 Pro", value: "gemini-2.5-pro"),
                TextOption(title: "Gemini 2.5 Flash", value: "gemini-2.5-flash"),
                TextOption(title: "Gemini 1.5 Pro", value: "gemini-1.5-pro"),
                TextOption(title: "Gemini 1.5 Flash", value: "gemini-1.5-flash")
            ]
        case .geminiImageGeneration:
            return [
                TextOption(title: "Gemini 3.1 Flash Image", value: "gemini-3.1-flash-image"),
                TextOption(title: "Gemini 3.1 Flash Lite Image", value: "gemini-3.1-flash-lite-image"),
                TextOption(title: "Gemini 3 Pro Image", value: "gemini-3-pro-image"),
                TextOption(title: "Gemini 2.5 Flash Image", value: "gemini-2.5-flash-image")
            ]
        case .dashScopeChat:
            return [
                TextOption(title: "Qwen Plus", value: "qwen-plus"),
                TextOption(title: "Qwen Turbo", value: "qwen-turbo"),
                TextOption(title: "Qwen Max", value: "qwen-max"),
                TextOption(title: "Qwen 3.7 Plus", value: "qwen3.7-plus")
            ]
        case .dashScopeMultimodalChat:
            return [
                TextOption(title: "Qwen3 VL Plus", value: "qwen3-vl-plus"),
                TextOption(title: "Qwen3 Omni Flash", value: "qwen3-omni-flash"),
                TextOption(title: "Qwen2.5 VL 72B Instruct", value: "qwen2.5-vl-72b-instruct")
            ]
        case .imageGenerations:
            return [
                TextOption(title: "GPT Image 1", value: "gpt-image-1"),
                TextOption(title: "GPT Image 2", value: "gpt-image-2"),
                TextOption(title: "Grok Imagine Quality", value: "grok-imagine-image-quality"),
                TextOption(title: "Grok Imagine", value: "grok-imagine-image"),
                TextOption(title: "DALL-E 3", value: "dall-e-3"),
                TextOption(title: "DALL-E 2", value: "dall-e-2")
            ]
        case .dashScopeQwenImage:
            return [
                TextOption(title: "Qwen Image 2.0 Pro", value: "qwen-image-2.0-pro"),
                TextOption(title: "Qwen Image 2.0", value: "qwen-image-2.0"),
                TextOption(title: "Qwen Image Max", value: "qwen-image-max"),
                TextOption(title: "Qwen Image Plus", value: "qwen-image-plus"),
                TextOption(title: "Qwen Image", value: "qwen-image")
            ]
        case .dashScopeImage:
            return [
                TextOption(title: "Wan 2.7 Image Pro", value: "wan2.7-image-pro"),
                TextOption(title: "Wan 2.7 Image", value: "wan2.7-image"),
                TextOption(title: "Wan 2.6 Image", value: "wan2.6-image"),
                TextOption(title: "Wan 2.6 文生图", value: "wan2.6-t2i"),
                TextOption(title: "Wan 2.5 文生图预览", value: "wan2.5-t2i-preview"),
                TextOption(title: "Wan 2.2 文生图 Flash", value: "wan2.2-t2i-flash")
            ]
        }
    }

    static let imageSizes: [TextOption] = [
        TextOption(title: "方图 1024", value: "1024x1024"),
        TextOption(title: "竖图 1024x1536", value: "1024x1536"),
        TextOption(title: "横图 1536x1024", value: "1536x1024"),
        TextOption(title: "方图 2048", value: "2048x2048"),
        TextOption(title: "横图 4K", value: "3840x2160"),
        TextOption(title: "竖图 4K", value: "2160x3840"),
        TextOption(title: "旧接口 1792x1024", value: "1792x1024"),
        TextOption(title: "旧接口 1024x1792", value: "1024x1792")
    ]

    static let imageQualities: [TextOption] = [
        TextOption(title: "自动", value: "auto"),
        TextOption(title: "低", value: "low"),
        TextOption(title: "中", value: "medium"),
        TextOption(title: "高", value: "high"),
        TextOption(title: "标准", value: "standard"),
        TextOption(title: "HD", value: "hd")
    ]

    static let imageBackgrounds: [TextOption] = [
        TextOption(title: "自动", value: "auto"),
        TextOption(title: "透明", value: "transparent"),
        TextOption(title: "不透明", value: "opaque")
    ]

    static let imageOutputFormats: [TextOption] = [
        TextOption(title: "PNG", value: "png"),
        TextOption(title: "JPEG", value: "jpeg"),
        TextOption(title: "WebP", value: "webp")
    ]
}

/// 外观：跟随系统 / 浅色 / 深色（2026-10-23 第 62 条起只管这个，颜色由 `AppPalette` 管）。
/// 原来还有一个只有浅色的"暖白"（`claudePaper`），存着它的读成浅色 + 默认配色。
enum AppTheme: String, Codable, CaseIterable, Identifiable, Sendable {
    case system
    case light
    case dark

    var id: String { rawValue }

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = AppTheme(rawValue: raw) ?? (raw == "claudePaper" ? .light : .system)
    }

    var title: String {
        switch self {
        case .system:
            return "跟随系统"
        case .light:
            return "浅色"
        case .dark:
            return "深色"
        }
    }
}

/// 配色（第 62 条，10-22 用户："可以模仿claude app的一个黄色做主题 还有主题选择可以多样一些"）：每种都有浅色、深色两套，
/// 跟着外观（`AppTheme`）切换。颜色值在 Views/AppThemeStyle.swift。名字里不出现别家 App 的名字（用户 10-23）。
enum AppPalette: String, Codable, CaseIterable, Identifiable, Sendable {
    case warm
    case standard
    case slate
    case green
    case mono

    var id: String { rawValue }

    /// 新装、旧设置里没有这一项、认不出的值都用它（10-23 第二轮：用户嫌默认的纯黑配系统蓝"廉价"，改成米黄）。
    static let defaultPalette = AppPalette.warm

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = AppPalette(rawValue: raw) ?? .defaultPalette
    }

    var title: String {
        switch self {
        case .standard:
            return "系统"
        case .warm:
            return "米黄"
        case .slate:
            return "石板"
        case .green:
            return "松绿"
        case .mono:
            return "黑白"
        }
    }
}

/// 强调色。`automatic` = 跟着配色走（第 62 条起新装默认；换配色时也换回它）。
enum AppAccentColor: String, Codable, CaseIterable, Identifiable, Sendable {
    case automatic
    case blue
    case teal
    case green
    case orange
    case pink

    var id: String { rawValue }

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = AppAccentColor(rawValue: raw) ?? .automatic
    }

    var title: String {
        switch self {
        case .automatic:
            return "跟随配色"
        case .blue:
            return "蓝色"
        case .teal:
            return "青色"
        case .green:
            return "绿色"
        case .orange:
            return "橙色"
        case .pink:
            return "粉色"
        }
    }
}

enum AppFontSize: String, Codable, CaseIterable, Identifiable, Sendable {
    case compact
    case standard
    case large
    case extraLarge

    var id: String { rawValue }

    var title: String {
        switch self {
        case .compact:
            return "小"
        case .standard:
            return "标准"
        case .large:
            return "大"
        case .extraLarge:
            return "特大"
        }
    }
}

enum MessageStatItem: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case completionTime
    case responseDuration
    case tokenUsage
    case inputTokenUsage
    case outputTokenUsage
    case conversationTokenUsage
    case outputSpeed
    case replyCharacterCount
    case reasoningCharacterCount
    case toolCallCount

    var id: String { rawValue }

    static let defaultSelection: Set<MessageStatItem> = [
        .completionTime,
        .responseDuration,
        .tokenUsage
    ]

    var title: String {
        switch self {
        case .completionTime:
            return "完成时间"
        case .responseDuration:
            return "响应耗时"
        case .tokenUsage:
            return "上下文总 Token"
        case .inputTokenUsage:
            return "输入 Token（上传）"
        case .outputTokenUsage:
            return "输出 Token（下载）"
        case .conversationTokenUsage:
            return "会话累计 Token"
        case .outputSpeed:
            return "平均输出速度"
        case .replyCharacterCount:
            return "回复字数"
        case .reasoningCharacterCount:
            return "思考字数"
        case .toolCallCount:
            return "工具调用"
        }
    }

    var subtitle: String {
        switch self {
        case .completionTime:
            return "回复完成时的本地时间"
        case .responseDuration:
            return "从开始请求到回复完成"
        case .tokenUsage:
            return "最终输入上下文 + 可见回复输出，不包含思考 Token"
        case .inputTokenUsage:
            return "提示词、历史消息和工具结果占用"
        case .outputTokenUsage:
            return "模型生成正文与思考内容占用"
        case .conversationTokenUsage:
            return "当前会话中接口已返回的 Token 合计"
        case .outputSpeed:
            return "按输出 Token 和总响应时间计算"
        case .replyCharacterCount:
            return "回复正文包含的字符数量"
        case .reasoningCharacterCount:
            return "思考内容包含的字符数量"
        case .toolCallCount:
            return "本次回复调用工具的次数"
        }
    }

    var systemImage: String {
        switch self {
        case .completionTime:
            return "clock"
        case .responseDuration:
            return "stopwatch"
        case .tokenUsage:
            return "number.circle"
        case .inputTokenUsage:
            return "arrow.up.circle"
        case .outputTokenUsage:
            return "arrow.down.circle"
        case .conversationTokenUsage:
            return "sum"
        case .outputSpeed:
            return "speedometer"
        case .replyCharacterCount:
            return "textformat.123"
        case .reasoningCharacterCount:
            return "brain.head.profile"
        case .toolCallCount:
            return "wrench.and.screwdriver"
        }
    }
}

/// 第 148 条（11-02 用户："我们做个开关 1.按照服务器返回的token进行上下文估算 2.按照本机规则进行估算 然后q&a说明为啥有这两个选项"）：
/// 起因是一个中转站命中缓存时只报没命中的那部分输入，右上角掉到 1%、自动压缩不再触发；别的服务商都正常，所以不做专门适配，交给用户按模型选。
enum ContextTokenSource: String, Codable, CaseIterable, Identifiable, Sendable {
    /// 按服务商每次报回来的 token 数（原来的算法，默认）。
    case server
    /// 本机估算：不看服务商报的数，也不拿它校准，按字数粗算。
    case local

    var id: String { rawValue }

    var title: String {
        switch self {
        case .server:
            return "按服务商返回"
        case .local:
            return "本机估算"
        }
    }

    /// 选项旁边的问号点开看到的说明（Q&A 里也有一问，说法一致）。
    static let helpText = """
    按服务商返回：用服务商每次报回来的 token 数算，通常最准。

    本机估算：不看服务商报的数，按字数在本机粗算，只是个大概；系统提示和工具说明不算在内，会比实际少一些。

    为什么有两种：有的中转站报回来的数不对（比如把命中缓存的部分减掉了），右上角的用量会突然变得很小，自动压缩也不会触发。遇到这种情况，给这个模型选“本机估算”。

    只影响右上角的用量和自动压缩；回答下面的“输入”“输出”仍是服务商报的数。
    """
}

enum ContextCompactionMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case off
    case manual
    case automatic

    var id: String { rawValue }

    static let selectionOrder: [ContextCompactionMode] = [.automatic, .manual, .off]

    var title: String {
        switch self {
        case .off:
            return "关闭"
        case .manual:
            return "手动"
        case .automatic:
            return "自动"
        }
    }
}

enum PersistentMemoryMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case off
    case manual
    case automatic

    var id: String { rawValue }

    /// 第 69 条起设置里只剩"开 / 关"：原来"手动""自动"实际一样（每次回答都给 AI 记忆工具），"手动"只多一个"立即整理"按钮。
    /// 旧设置里存的 manual 照样读得出来，算开着。
    var isOn: Bool { self != .off }

    var title: String {
        switch self {
        case .off:
            return "关闭"
        case .manual:
            return "手动"
        case .automatic:
            return "自动"
        }
    }
}

struct PromptTemplate: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var title: String
    var content: String
    var createdAt: Date

    init(
        id: UUID = UUID(),
        title: String,
        content: String,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.content = content
        self.createdAt = createdAt
    }

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case content
        case createdAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try container.decode(String.self, forKey: .title)
        content = try container.decode(String.self, forKey: .content)
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
    }

    /// 第 121 条（10-31 用户："删"）：去掉"默认"那条（"你是一个简洁、准确、有帮助的中文助手。"）；已经存下的模板不动。
    static let systemDefaults: [PromptTemplate] = [
        PromptTemplate(
            id: UUID(uuidString: "70D93FA6-611D-4A9F-8C34-B1B7C4B07180")!,
            title: "空",
            content: ""
        )
    ]
}

/// 高级工具的权限（2026-10-21 第 52 条，用户定两档）："询问"＝模型要用这个工具时先弹框问一声，点"允许"才执行；"始终"＝直接执行。
/// 浏览器默认"询问"（会联网、会在网页上点按填表），不联网的代码执行、搜旧对话默认"始终"。
enum ToolPermissionLevel: String, Codable, CaseIterable, Identifiable, Sendable {
    case ask
    case always

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ask:
            return "询问"
        case .always:
            return "始终"
        }
    }
}

enum TextEncodingParsingMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case automatic
    case manual

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic:
            return "自动识别"
        case .manual:
            return "指定编码"
        }
    }
}

enum TextEncodingAutomaticScope: String, Codable, CaseIterable, Identifiable, Sendable {
    case common
    case wide
    case broad
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .common:
            return "标准"
        case .wide:
            return "广泛"
        case .broad:
            return "全部"
        case .custom:
            return "自定义"
        }
    }
}

enum TextFileEncodingCategory: String, CaseIterable, Identifiable, Sendable {
    case unicode
    case simplifiedChinese
    case traditionalChinese
    case japanese
    case korean
    case westernEuropean
    case centralEuropean
    case cyrillic
    case greekAndTurkish
    case middleEastern
    case southeastAsian

    var id: String { rawValue }

    var title: String {
        switch self {
        case .unicode:
            return "Unicode"
        case .simplifiedChinese:
            return "简体中文"
        case .traditionalChinese:
            return "繁体中文"
        case .japanese:
            return "日文"
        case .korean:
            return "韩文"
        case .westernEuropean:
            return "西欧"
        case .centralEuropean:
            return "中欧与波罗的海"
        case .cyrillic:
            return "西里尔"
        case .greekAndTurkish:
            return "希腊文与土耳其文"
        case .middleEastern:
            return "阿拉伯文与希伯来文"
        case .southeastAsian:
            return "泰文与越南文"
        }
    }

    var encodings: [TextFileEncoding] {
        TextFileEncoding.allCases.filter { $0.category == self }
    }
}

enum TextFileEncoding: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case utf8
    case utf16LittleEndian
    case utf16BigEndian
    case utf32LittleEndian
    case utf32BigEndian
    case gb18030
    case gbk
    case gb2312
    case big5
    case big5HKSCS
    case shiftJIS
    case eucJP
    case iso2022JP
    case eucKR
    case cp949
    case windows1252
    case iso8859_1
    case macRoman
    case windows1250
    case iso8859_2
    case windows1257
    case windows1251
    case iso8859_5
    case koi8R
    case windows1253
    case iso8859_7
    case windows1254
    case iso8859_9
    case windows1255
    case iso8859_8
    case windows1256
    case iso8859_6
    case windows1258
    case iso8859_11

    var id: String { rawValue }

    var title: String {
        switch self {
        case .utf8:
            return "UTF-8"
        case .utf16LittleEndian:
            return "UTF-16 LE"
        case .utf16BigEndian:
            return "UTF-16 BE"
        case .utf32LittleEndian:
            return "UTF-32 LE"
        case .utf32BigEndian:
            return "UTF-32 BE"
        case .gb18030:
            return "GB18030"
        case .gbk:
            return "GBK"
        case .gb2312:
            return "GB2312"
        case .big5:
            return "Big5"
        case .big5HKSCS:
            return "Big5-HKSCS"
        case .shiftJIS:
            return "Shift-JIS"
        case .eucJP:
            return "EUC-JP"
        case .iso2022JP:
            return "ISO-2022-JP"
        case .eucKR:
            return "EUC-KR"
        case .cp949:
            return "CP949"
        case .windows1252:
            return "Windows-1252"
        case .iso8859_1:
            return "ISO-8859-1"
        case .macRoman:
            return "MacRoman"
        case .windows1250:
            return "Windows-1250"
        case .iso8859_2:
            return "ISO-8859-2"
        case .windows1257:
            return "Windows-1257"
        case .windows1251:
            return "Windows-1251"
        case .iso8859_5:
            return "ISO-8859-5"
        case .koi8R:
            return "KOI8-R"
        case .windows1253:
            return "Windows-1253"
        case .iso8859_7:
            return "ISO-8859-7"
        case .windows1254:
            return "Windows-1254"
        case .iso8859_9:
            return "ISO-8859-9"
        case .windows1255:
            return "Windows-1255"
        case .iso8859_8:
            return "ISO-8859-8"
        case .windows1256:
            return "Windows-1256"
        case .iso8859_6:
            return "ISO-8859-6"
        case .windows1258:
            return "Windows-1258"
        case .iso8859_11:
            return "ISO-8859-11"
        }
    }

    var category: TextFileEncodingCategory {
        switch self {
        case .utf8, .utf16LittleEndian, .utf16BigEndian, .utf32LittleEndian, .utf32BigEndian:
            return .unicode
        case .gb18030, .gbk, .gb2312:
            return .simplifiedChinese
        case .big5, .big5HKSCS:
            return .traditionalChinese
        case .shiftJIS, .eucJP, .iso2022JP:
            return .japanese
        case .eucKR, .cp949:
            return .korean
        case .windows1252, .iso8859_1, .macRoman:
            return .westernEuropean
        case .windows1250, .iso8859_2, .windows1257:
            return .centralEuropean
        case .windows1251, .iso8859_5, .koi8R:
            return .cyrillic
        case .windows1253, .iso8859_7, .windows1254, .iso8859_9:
            return .greekAndTurkish
        case .windows1255, .iso8859_8, .windows1256, .iso8859_6:
            return .middleEastern
        case .windows1258, .iso8859_11:
            return .southeastAsian
        }
    }

    var isUnicode: Bool {
        category == .unicode
    }

    static let unicodeEncodings = Set(allCases.filter(\.isUnicode))
    static let legacyEncodings = Set(allCases.filter { !$0.isUnicode })
    static let commonLegacyEncodings = Set(
        allCases.filter {
            switch $0.category {
            case .simplifiedChinese, .traditionalChinese, .japanese, .korean, .westernEuropean:
                return true
            default:
                return false
            }
        }
    )
    static let wideLegacyEncodings = commonLegacyEncodings.union(
        [
            .windows1250,
            .windows1257,
            .windows1251,
            .windows1253,
            .windows1254,
            .windows1255,
            .windows1256,
            .windows1258,
            .iso8859_11
        ]
    )
}

struct TextEncodingSettings: Codable, Equatable, Sendable {
    var mode: TextEncodingParsingMode
    var automaticScope: TextEncodingAutomaticScope
    var customLegacyEncodings: Set<TextFileEncoding>
    var manualEncoding: TextFileEncoding

    init(
        mode: TextEncodingParsingMode = .automatic,
        automaticScope: TextEncodingAutomaticScope = .broad,
        customLegacyEncodings: Set<TextFileEncoding> = TextFileEncoding.legacyEncodings,
        manualEncoding: TextFileEncoding = .utf8
    ) {
        self.mode = mode
        self.automaticScope = automaticScope
        self.customLegacyEncodings = customLegacyEncodings.filter { !$0.isUnicode }
        self.manualEncoding = manualEncoding
    }

    var automaticCandidateEncodings: [TextFileEncoding] {
        let legacy: Set<TextFileEncoding>
        switch automaticScope {
        case .common:
            legacy = TextFileEncoding.commonLegacyEncodings
        case .wide:
            legacy = TextFileEncoding.wideLegacyEncodings
        case .broad:
            legacy = TextFileEncoding.legacyEncodings
        case .custom:
            legacy = customLegacyEncodings
        }
        return TextFileEncoding.allCases.filter {
            $0.isUnicode || legacy.contains($0)
        }
    }

    static let defaults = TextEncodingSettings()
}

/// 首页（空对话）上的小组件（第 64 条，10-23 用户："设置里面加一个首页显示 可以编辑小组件 比如接着聊 用量统计"）。
enum HomeWidget: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    /// 最近几个对话，点了回到那个对话。
    case recentChats
    /// 今天、本月用了多少 token，点了看用量统计。
    case usage

    var id: String { rawValue }

    var title: String {
        switch self {
        case .recentChats: return "接着聊"
        case .usage: return "用量统计"
        }
    }
}

/// 首页显示什么：小组件的先后顺序、开着哪几个；都没有时显示一句按时间的问候，问候也关了就完全空白。
struct HomeScreenSettings: Codable, Equatable, Sendable {
    /// 全部小组件的先后顺序（关着的也在里面，打开时回到原来的位置）。
    var order: [HomeWidget]
    var enabled: Set<HomeWidget>
    var showsGreeting: Bool

    init(order: [HomeWidget] = HomeWidget.allCases, enabled: Set<HomeWidget> = Set(HomeWidget.allCases), showsGreeting: Bool = true) {
        self.order = order
        self.enabled = enabled
        self.showsGreeting = showsGreeting
        normalize()
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        order = try container.decodeIfPresent([HomeWidget].self, forKey: .order) ?? HomeWidget.allCases
        enabled = try container.decodeIfPresent(Set<HomeWidget>.self, forKey: .enabled) ?? Set(HomeWidget.allCases)
        showsGreeting = try container.decodeIfPresent(Bool.self, forKey: .showsGreeting) ?? true
        normalize()
    }

    /// 开着的小组件，按顺序。
    var visibleWidgets: [HomeWidget] { order.filter(enabled.contains) }

    /// 顺序里去掉重复的，以后新加的小组件补在最后。
    private mutating func normalize() {
        var seen = Set<HomeWidget>()
        order = order.filter { seen.insert($0).inserted } + HomeWidget.allCases.filter { !seen.contains($0) }
    }

    static let defaults = HomeScreenSettings()
}

/// 点回答里的链接用什么打开（第 103 条，10-29 用户："103 这个可以设置里面选择 默认safari"）。
enum LinkOpenMode: String, Codable, CaseIterable, Sendable {
    /// 跳到 Safari。
    case safari
    /// 在 App 里弹出网页（SFSafariViewController），看完点完成回到对话。
    case inApp

    var title: String {
        switch self {
        case .safari: return "Safari"
        case .inApp: return "App 内"
        }
    }
}

/// 第 111 条（10-30 用户："这三个探测放到高级设置 每个都有三个开关 自动探测 手动强制指定 … 不传入"）：
/// 参数、图片、联网三类各怎么定。思考强度不归"参数"这一类，照旧自动处理。
enum CapabilityProbeMode: String, Codable, CaseIterable, Sendable {
    /// 选了模型就自动探测，按探测结果发。
    case automatic
    /// 不探测；具体发什么在对话设置里自己选，服务不支持时请求会报错。
    case manual
    /// 第 173 条（11-11 用户："图片其实加入一个 强制就行"）：只给"图片"用——不探测，图片一律发给模型，模型看不了图时请求会报错。
    case forced
    /// 不探测、不发；对话设置里不出现这一组。
    case omitted

    var title: String {
        switch self {
        case .automatic: return "自动探测"
        case .manual: return "手动指定"
        case .forced: return "强制发送"
        case .omitted: return "不传入"
        }
    }

    /// 参数、联网的选项（没有"强制发送"）。
    static let standardCases: [CapabilityProbeMode] = [.automatic, .manual, .omitted]
    /// 图片的选项。
    static let imageCases: [CapabilityProbeMode] = [.automatic, .manual, .forced, .omitted]
}

struct AppSettings: Codable, Equatable, Sendable {
    var configurations: [APIConfiguration]
    var activeConfigurationID: UUID?
    var theme: AppTheme
    /// 配色（第 62 条）。
    var palette: AppPalette
    var accentColor: AppAccentColor
    var fontSize: AppFontSize
    var showMessageStats: Bool
    var messageStatItems: Set<MessageStatItem>
    /// 第 141 条：输入框下面那行"内容由 AI 生成，AI 也会犯错"（设置 → 外观能关，默认开）。
    var showsComposerNote: Bool
    /// 第 138 条：App 在后台时，每做完一步（一个工具调用）发一条带声音的通知；默认关。
    var stepDoneSound: Bool
    /// 第 138 条：App 在后台时，回答全部写完发一条带声音的通知（静音模式下是震动，跟系统设置走）；默认关。
    var finishAlert: Bool
    /// 第 173 条（11-11 用户"常量也选上 默认开着"）：回答在写、App 在前台时屏幕不自动锁，一段时间不碰盖一层黑屏；默认开。
    var keepScreenAwake: Bool
    var contextCompactionMode: ContextCompactionMode
    var persistentMemoryMode: PersistentMemoryMode
    var textEncodingSettings: TextEncodingSettings
    var systemPromptTemplates: [PromptTemplate]
    var promptTemplates: [PromptTemplate]
    /// 自动重试次数：生成失败后自动重新请求的次数，0 表示关闭。
    var autoRetryCount: Int
    /// 重试次数默认值的版本：1 = 默认已从 3 改成 5（2026-10-22），旧设置里的 3 只在升到 1 时改一次。
    var autoRetryDefaultsRevision = 1
    /// 重试前，要撤销被换掉那几轮改过的长期记忆时先弹框确认（2026-10-04）。弹框里勾"不再提示"会关掉它。
    var asksBeforeUndoingMemory: Bool
    /// 重试（整条重来、从某一轮重来）前撤销被换掉那几轮 AI 改过的长期记忆（第 67 条，高级设置）。关掉就原样留着、也不弹框。
    var undoesMemoryOnRetry: Bool
    /// 显式缓存（第 104 条④，高级设置，默认开）：Anthropic 格式和百炼的请求带 `cache_control`，别的格式本来自动缓存、不带。
    var explicitPromptCacheEnabled: Bool
    /// 点回答里的链接用什么打开（第 103 条，默认 Safari）。
    var linkOpenMode: LinkOpenMode
    /// 第 111 条：温度这类生成参数默认不传入；图片、联网默认自动探测。
    var parameterProbeMode: CapabilityProbeMode
    var imageInputProbeMode: CapabilityProbeMode
    var webSearchProbeMode: CapabilityProbeMode
    /// 高级工具的权限（第 52 条）：浏览器默认"询问"，代码执行、搜旧对话默认"始终"。
    var browserPermission: ToolPermissionLevel
    var javaScriptPermission: ToolPermissionLevel
    var conversationSearchPermission: ToolPermissionLevel
    /// 读用户放进对话文件夹的文件（第 83 条，10-26 用户："首次询问 然后让用户选 2.没选所有对话始终 就每次对话第一次问他一下"）：
    /// 默认"询问"，每个对话第一次读时问一次。
    var userFilesPermission: ToolPermissionLevel
    /// 对话文件夹的读、改（第 81 条），默认都是"询问"。
    var fileReadPermission: ToolPermissionLevel
    var fileWritePermission: ToolPermissionLevel
    /// 系统"提醒事项"、闹钟（第 116、117 条），默认都是"询问"。
    var remindersPermission: ToolPermissionLevel
    var alarmsPermission: ToolPermissionLevel
    /// 网页下载、网页上传（第 184 条），默认都是"询问"。
    var webDownloadPermission: ToolPermissionLevel
    var webUploadPermission: ToolPermissionLevel
    /// 高级设置"所有对话可读可编辑"（第 81 条⑦）：打开后 AI 能用别的对话的文件夹；默认关，只用自己这个对话的。
    var allConversationFilesAccessible: Bool
    /// 浏览器危险动作里用户选过"这一类以后不再问"的类别；设置里能改回。
    var browserSkippedAskCategories: Set<BrowserActionCategory>
    /// AI 搜索用哪家（第 186 条，设置 → 浏览器），默认必应。
    var browserSearchEngine: BrowserSearchEngine
    /// 确认过"始终"的工具组（第 68 条）：询问卡上点过"所有对话始终允许"，或在设置里自己选了"始终"。
    /// 权限是"始终"但不在这里的（默认的代码执行、搜旧对话），第一次要用时也先问一次。
    var confirmedAlwaysToolGroups: Set<AdvancedTools.PermissionGroup>
    /// 首页显示什么（第 64 条）。
    var homeScreen: HomeScreenSettings

    init(
        configurations: [APIConfiguration],
        activeConfigurationID: UUID?,
        theme: AppTheme = .system,
        palette: AppPalette = .defaultPalette,
        accentColor: AppAccentColor = .automatic,
        fontSize: AppFontSize = .standard,
        showMessageStats: Bool = true,
        messageStatItems: Set<MessageStatItem> = MessageStatItem.defaultSelection,
        showsComposerNote: Bool = true,
        stepDoneSound: Bool = false,
        finishAlert: Bool = false,
        keepScreenAwake: Bool = true,
        contextCompactionMode: ContextCompactionMode = .automatic,
        // 第 146 条（11-02 用户"长期记忆默认关掉吧"）：新装默认关。旧设置文件里没有这一项的照旧按开读（下面 decode），不改已经在用的人。
        persistentMemoryMode: PersistentMemoryMode = .off,
        textEncodingSettings: TextEncodingSettings = .defaults,
        systemPromptTemplates: [PromptTemplate] = PromptTemplate.systemDefaults,
        promptTemplates: [PromptTemplate] = [],
        autoRetryCount: Int = 5,
        asksBeforeUndoingMemory: Bool = true,
        undoesMemoryOnRetry: Bool = true,
        explicitPromptCacheEnabled: Bool = true,
        linkOpenMode: LinkOpenMode = .safari,
        parameterProbeMode: CapabilityProbeMode = .omitted,
        imageInputProbeMode: CapabilityProbeMode = .automatic,
        webSearchProbeMode: CapabilityProbeMode = .automatic,
        browserPermission: ToolPermissionLevel = .ask,
        browserSkippedAskCategories: Set<BrowserActionCategory> = [],
        browserSearchEngine: BrowserSearchEngine = .bing,
        javaScriptPermission: ToolPermissionLevel = .always,
        conversationSearchPermission: ToolPermissionLevel = .always,
        userFilesPermission: ToolPermissionLevel = .ask,
        fileReadPermission: ToolPermissionLevel = .ask,
        fileWritePermission: ToolPermissionLevel = .ask,
        remindersPermission: ToolPermissionLevel = .ask,
        alarmsPermission: ToolPermissionLevel = .ask,
        webDownloadPermission: ToolPermissionLevel = .ask,
        webUploadPermission: ToolPermissionLevel = .ask,
        allConversationFilesAccessible: Bool = false,
        confirmedAlwaysToolGroups: Set<AdvancedTools.PermissionGroup> = [],
        homeScreen: HomeScreenSettings = .defaults
    ) {
        self.configurations = configurations
        self.activeConfigurationID = activeConfigurationID
        self.theme = theme
        self.palette = palette
        self.accentColor = accentColor
        self.fontSize = fontSize
        self.showMessageStats = showMessageStats
        self.messageStatItems = messageStatItems
        self.showsComposerNote = showsComposerNote
        self.stepDoneSound = stepDoneSound
        self.finishAlert = finishAlert
        self.keepScreenAwake = keepScreenAwake
        self.contextCompactionMode = contextCompactionMode
        self.persistentMemoryMode = persistentMemoryMode
        self.textEncodingSettings = textEncodingSettings
        self.systemPromptTemplates = systemPromptTemplates
        self.promptTemplates = promptTemplates
        self.autoRetryCount = autoRetryCount
        self.asksBeforeUndoingMemory = asksBeforeUndoingMemory
        self.undoesMemoryOnRetry = undoesMemoryOnRetry
        self.explicitPromptCacheEnabled = explicitPromptCacheEnabled
        self.linkOpenMode = linkOpenMode
        self.parameterProbeMode = parameterProbeMode
        self.imageInputProbeMode = imageInputProbeMode
        self.webSearchProbeMode = webSearchProbeMode
        self.browserPermission = browserPermission
        self.browserSkippedAskCategories = browserSkippedAskCategories
        self.browserSearchEngine = browserSearchEngine
        self.javaScriptPermission = javaScriptPermission
        self.conversationSearchPermission = conversationSearchPermission
        self.userFilesPermission = userFilesPermission
        self.fileReadPermission = fileReadPermission
        self.fileWritePermission = fileWritePermission
        self.remindersPermission = remindersPermission
        self.alarmsPermission = alarmsPermission
        self.webDownloadPermission = webDownloadPermission
        self.webUploadPermission = webUploadPermission
        self.allConversationFilesAccessible = allConversationFilesAccessible
        self.confirmedAlwaysToolGroups = confirmedAlwaysToolGroups
        self.homeScreen = homeScreen
    }

    enum CodingKeys: String, CodingKey {
        case configurations
        case activeConfigurationID
        case theme
        case palette
        case accentColor
        case fontSize
        case showMessageStats
        case messageStatItems
        case showsComposerNote
        case stepDoneSound
        case finishAlert
        case keepScreenAwake
        case contextCompactionMode
        case persistentMemoryMode
        case textEncodingSettings
        case systemPromptTemplates
        case promptTemplates
        case autoRetryCount
        case autoRetryDefaultsRevision
        case asksBeforeUndoingMemory
        case undoesMemoryOnRetry
        case explicitPromptCacheEnabled
        case linkOpenMode
        case parameterProbeMode
        case imageInputProbeMode
        case webSearchProbeMode
        case browserPermission
        case javaScriptPermission
        case conversationSearchPermission
        case userFilesPermission
        case fileReadPermission
        case fileWritePermission
        case remindersPermission
        case alarmsPermission
        case webDownloadPermission
        case webUploadPermission
        case allConversationFilesAccessible
        case browserSkippedAskCategories
        case browserSearchEngine
        case confirmedAlwaysToolGroups
        case homeScreen
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        configurations = try container.decode([APIConfiguration].self, forKey: .configurations)
        activeConfigurationID = try container.decodeIfPresent(UUID.self, forKey: .activeConfigurationID)
        theme = try container.decodeIfPresent(AppTheme.self, forKey: .theme) ?? .system
        palette = try container.decodeIfPresent(AppPalette.self, forKey: .palette) ?? .defaultPalette
        accentColor = try container.decodeIfPresent(AppAccentColor.self, forKey: .accentColor) ?? .automatic
        fontSize = try container.decodeIfPresent(AppFontSize.self, forKey: .fontSize) ?? .standard
        showMessageStats = try container.decodeIfPresent(Bool.self, forKey: .showMessageStats) ?? true
        messageStatItems = try container.decodeIfPresent(Set<MessageStatItem>.self, forKey: .messageStatItems)
            ?? MessageStatItem.defaultSelection
        showsComposerNote = try container.decodeIfPresent(Bool.self, forKey: .showsComposerNote) ?? true
        stepDoneSound = try container.decodeIfPresent(Bool.self, forKey: .stepDoneSound) ?? false
        finishAlert = try container.decodeIfPresent(Bool.self, forKey: .finishAlert) ?? false
        keepScreenAwake = try container.decodeIfPresent(Bool.self, forKey: .keepScreenAwake) ?? true
        contextCompactionMode = try container.decodeIfPresent(ContextCompactionMode.self, forKey: .contextCompactionMode) ?? .automatic
        persistentMemoryMode = try container.decodeIfPresent(PersistentMemoryMode.self, forKey: .persistentMemoryMode) ?? .off
        textEncodingSettings = try container.decodeIfPresent(TextEncodingSettings.self, forKey: .textEncodingSettings) ?? .defaults
        systemPromptTemplates = try container.decodeIfPresent([PromptTemplate].self, forKey: .systemPromptTemplates)
            ?? PromptTemplate.systemDefaults
        promptTemplates = try container.decodeIfPresent([PromptTemplate].self, forKey: .promptTemplates) ?? []
        // 第 84 条去掉了常用提示词：旧的 settings.json 里的 promptOptions 读的时候不管，下次存就没了。
        // 2026-10-22 默认从 3 次改成 5 次。存着旧默认 3、又没换过版本的，一次性改成 5；以后用户再调成几次就是几次。
        let storedRetryCount = try container.decodeIfPresent(Int.self, forKey: .autoRetryCount)
        let retryDefaultsRevision = try container.decodeIfPresent(Int.self, forKey: .autoRetryDefaultsRevision) ?? 0
        if let storedRetryCount, !(storedRetryCount == 3 && retryDefaultsRevision < 1) {
            autoRetryCount = storedRetryCount
        } else {
            autoRetryCount = 5
        }
        asksBeforeUndoingMemory = try container.decodeIfPresent(Bool.self, forKey: .asksBeforeUndoingMemory) ?? true
        undoesMemoryOnRetry = try container.decodeIfPresent(Bool.self, forKey: .undoesMemoryOnRetry) ?? true
        explicitPromptCacheEnabled = try container.decodeIfPresent(Bool.self, forKey: .explicitPromptCacheEnabled) ?? true
        linkOpenMode = (try? container.decodeIfPresent(LinkOpenMode.self, forKey: .linkOpenMode)) ?? .safari
        parameterProbeMode = (try? container.decodeIfPresent(CapabilityProbeMode.self, forKey: .parameterProbeMode)) ?? .omitted
        imageInputProbeMode = (try? container.decodeIfPresent(CapabilityProbeMode.self, forKey: .imageInputProbeMode)) ?? .automatic
        webSearchProbeMode = (try? container.decodeIfPresent(CapabilityProbeMode.self, forKey: .webSearchProbeMode)) ?? .automatic
        browserPermission = try container.decodeIfPresent(ToolPermissionLevel.self, forKey: .browserPermission) ?? .ask
        javaScriptPermission = try container.decodeIfPresent(ToolPermissionLevel.self, forKey: .javaScriptPermission) ?? .always
        conversationSearchPermission = try container.decodeIfPresent(ToolPermissionLevel.self, forKey: .conversationSearchPermission) ?? .always
        userFilesPermission = try container.decodeIfPresent(ToolPermissionLevel.self, forKey: .userFilesPermission) ?? .ask
        fileReadPermission = try container.decodeIfPresent(ToolPermissionLevel.self, forKey: .fileReadPermission) ?? .ask
        fileWritePermission = try container.decodeIfPresent(ToolPermissionLevel.self, forKey: .fileWritePermission) ?? .ask
        remindersPermission = try container.decodeIfPresent(ToolPermissionLevel.self, forKey: .remindersPermission) ?? .ask
        alarmsPermission = try container.decodeIfPresent(ToolPermissionLevel.self, forKey: .alarmsPermission) ?? .ask
        webDownloadPermission = try container.decodeIfPresent(ToolPermissionLevel.self, forKey: .webDownloadPermission) ?? .ask
        webUploadPermission = try container.decodeIfPresent(ToolPermissionLevel.self, forKey: .webUploadPermission) ?? .ask
        allConversationFilesAccessible = try container.decodeIfPresent(Bool.self, forKey: .allConversationFilesAccessible) ?? false
        browserSkippedAskCategories = try container.decodeIfPresent(Set<BrowserActionCategory>.self, forKey: .browserSkippedAskCategories) ?? []
        // 认不出的（以后版本加的搜索引擎）退回必应，不让整份设置读不出来。
        browserSearchEngine = (try? container.decodeIfPresent(BrowserSearchEngine.self, forKey: .browserSearchEngine)) ?? .bing
        confirmedAlwaysToolGroups = try container.decodeIfPresent(Set<AdvancedTools.PermissionGroup>.self, forKey: .confirmedAlwaysToolGroups) ?? []
        homeScreen = try container.decodeIfPresent(HomeScreenSettings.self, forKey: .homeScreen) ?? .defaults
    }

    /// 新装的 App 没有模型配置，用户自己在"设置 → 模型配置"里加（11-02 用户："空白的app 会有一个默认的空的模型配置 不要 删掉"）。
    /// 没有配置时 `activeConfiguration` 给一份不存盘的空白配置兜底。
    static let defaults = AppSettings(
        configurations: [],
        activeConfigurationID: nil
    )

    var activeConfiguration: APIConfiguration {
        configurations.first { $0.id == activeConfigurationID } ?? configurations.first ?? .blankProvider
    }
}
