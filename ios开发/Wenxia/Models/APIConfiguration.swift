import Foundation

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
    /// 自动压缩默认线 60%（10-22 用户定"保守一点"，原来默认 75%、最高 95%）。
    /// 第 304 条（11-30 用户："下限是10%"、最多"上下文上限的 90%"）：手动能填的范围 10%–90%（原来 50%–80%）；
    /// 旧配置存的都在 50%–80% 里，读进来照样在新范围内，不用改。
    static let defaultAutomaticCompactionUsagePercentage = 60
    static let minimumAutomaticCompactionUsagePercentage = 10
    static let maximumAutomaticCompactionUsagePercentage = 90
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
        // 第 261 条：比表里这一系列最新的还新，按最新那代推测。
        if Self.newerGenerationMetadata(for: trimmed).contextWindowTokens != nil {
            return "新一代推测"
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
            ?? Self.newerGenerationMetadata(for: model).contextWindowTokens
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
        let newerGeneration = Self.newerGenerationMetadata(for: model)
        if newerGeneration.contextWindowTokens != nil {
            return newerGeneration.outputTokenLimit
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

}
