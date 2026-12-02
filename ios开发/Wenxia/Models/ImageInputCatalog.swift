import Foundation

enum ImageInputRequestStrategy: String, Codable, Sendable {
    case openAIResponsesInputImage
    case openAIChatImageURL
    case anthropicImageSource
    case geminiInlineData
    case dashScopeNativeImage

    static func strategy(for protocolMode: APIProtocolMode) -> ImageInputRequestStrategy? {
        switch protocolMode {
        case .responses: return .openAIResponsesInputImage
        case .chatCompletions: return .openAIChatImageURL
        case .anthropicMessages: return .anthropicImageSource
        case .geminiGenerateContent: return .geminiInlineData
        case .dashScopeMultimodalChat: return .dashScopeNativeImage
        case .dashScopeChat: return nil
        case .imageGenerations, .geminiImageGeneration, .dashScopeQwenImage, .dashScopeImage:
            return nil
        }
    }
}

struct ImageInputCatalogEntry: Sendable {
    let providerName: String
    let state: CatalogCapabilityState
    let requestStrategy: ImageInputRequestStrategy
}

private struct ImageInputProfile: Sendable {
    let providerName: String
    let baseURLs: Set<String>
    let protocolMode: APIProtocolMode
    let modelRules: [CapabilityModelRule]
    let state: CatalogCapabilityState
    let requestStrategy: ImageInputRequestStrategy

    init(
        providerName: String,
        baseURLs: [String],
        protocolMode: APIProtocolMode,
        modelRules: [CapabilityModelRule],
        state: CatalogCapabilityState = .supported,
        requestStrategy: ImageInputRequestStrategy
    ) {
        self.providerName = providerName
        self.baseURLs = ProviderCapabilityCatalogMatcher.normalizedURLs(baseURLs)
        self.protocolMode = protocolMode
        self.modelRules = modelRules
        self.state = state
        self.requestStrategy = requestStrategy
    }

    func entry(for identity: ProviderEndpointIdentity) -> ImageInputCatalogEntry? {
        guard ProviderCapabilityCatalogMatcher.matches(
            identity,
            baseURLs: baseURLs,
            protocolMode: protocolMode,
            modelRules: modelRules
        ) else {
            return nil
        }
        return ImageInputCatalogEntry(
            providerName: providerName,
            state: state,
            requestStrategy: requestStrategy
        )
    }
}

enum ImageInputCatalog {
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
        "https://dashscope.aliyuncs.com",
        "https://dashscope.aliyuncs.com/api/v1",
        "https://dashscope-intl.aliyuncs.com",
        "https://dashscope-intl.aliyuncs.com/api/v1",
        "https://dashscope-us.aliyuncs.com",
        "https://dashscope-us.aliyuncs.com/api/v1"
    ]

    private static let qwenVisionRules: [CapabilityModelRule] = [
        .prefix("qwen4-max"), .prefix("qwen3.8-"), .prefix("qwen3.7-"), .prefix("qwen3.6-"), .prefix("qwen3.5-"),
        .prefix("qwen3-vl-"), .prefix("qwen2.5-vl-"), .prefix("qwen-vl-"),
        .prefix("qvq-"), .prefix("qwen3-omni-"), .prefix("qwen2.5-omni-")
    ]

    private static let mimoOpenAIBaseURLs = [
        "https://api.xiaomimimo.com/v1",
        "https://token-plan-cn.xiaomimimo.com/v1",
        "https://token-plan-sgp.xiaomimimo.com/v1",
        "https://token-plan-ams.xiaomimimo.com/v1"
    ]

    private static let mimoOpenAIChatURLs = ProviderCapabilityCatalogMatcher.endpointVariants(
        mimoOpenAIBaseURLs,
        suffix: "/chat/completions"
    )

    private static let mimoResponsesURLs = ProviderCapabilityCatalogMatcher.endpointVariants(
        mimoOpenAIBaseURLs,
        suffix: "/responses"
    )

    private static let mimoAnthropicBaseURLs = [
        "https://api.xiaomimimo.com/anthropic",
        "https://token-plan-cn.xiaomimimo.com/anthropic",
        "https://token-plan-sgp.xiaomimimo.com/anthropic",
        "https://token-plan-ams.xiaomimimo.com/anthropic"
    ]

    private static let mimoAnthropicURLs = ProviderCapabilityCatalogMatcher.endpointVariants(
        mimoAnthropicBaseURLs,
        suffix: "/v1/messages"
    )

    private static let profiles: [ImageInputProfile] = [
        .init(
            providerName: "OpenAI",
            baseURLs: openAIResponsesURLs,
            protocolMode: .responses,
            modelRules: [
                .exact("gpt-6.2-astra"), .exact("gpt-6.2-sol"),
                .exact("gpt-6-astra"), .exact("gpt-6.1-sol"), .exact("gpt-6.1-terra"), .exact("gpt-6-luna"),
                .exact("gpt-5.6"), .prefix("gpt-5.6-")
            ],
            requestStrategy: .openAIResponsesInputImage
        ),
        .init(
            providerName: "OpenAI",
            baseURLs: openAIChatURLs,
            protocolMode: .chatCompletions,
            modelRules: [
                .exact("gpt-6.2-astra"), .exact("gpt-6.2-sol"),
                .exact("gpt-6-astra"), .exact("gpt-6.1-sol"), .exact("gpt-6.1-terra"), .exact("gpt-6-luna"),
                .exact("gpt-5.6"), .prefix("gpt-5.6-")
            ],
            requestStrategy: .openAIChatImageURL
        ),
        .init(
            providerName: "Anthropic Claude 4/5",
            baseURLs: ["https://api.anthropic.com", "https://api.anthropic.com/v1", "https://api.anthropic.com/v1/messages"],
            protocolMode: .anthropicMessages,
            modelRules: [
                .exact("claude-fable-5"), .exact("claude-mythos-5"), .exact("claude-mythos-preview"),
                .exact("claude-opus-5"), .exact("claude-sonnet-5"),
                // 第 113 条（10-30 按 Anthropic 官方模型说明）
                .exact("claude-fable-5-1"), .exact("claude-mythos-5-1"),
                // 第 261 条（11-24 按 Anthropic 官方模型页）
                .exact("claude-fable-5-2"), .exact("claude-mythos-5-2"),
                .exact("claude-opus-5-5"), .exact("claude-sonnet-5-5"), .exact("claude-haiku-5-5"),
                .prefix("claude-opus-4"), .prefix("claude-sonnet-4"), .prefix("claude-haiku-4")
            ],
            requestStrategy: .anthropicImageSource
        ),
        .init(
            providerName: "Google Gemini",
            baseURLs: ["https://generativelanguage.googleapis.com", "https://generativelanguage.googleapis.com/v1beta", "https://generativelanguage.googleapis.com/v1"],
            protocolMode: .geminiGenerateContent,
            modelRules: [
                .exact("gemini-4-argon"),
                // 第 261 条（11-24 按 Gemini 官方模型页：文字、图片、视频、音频、PDF）
                .exact("gemini-4-carbon"), .exact("gemini-4-neon"), .exact("gemini-4-hydrogen"),
                .exact("gemini-3.7-flash"), .exact("gemini-3.6-flash"),
                .prefix("gemini-2.5-pro"), .prefix("gemini-2.5-flash")
            ],
            requestStrategy: .geminiInlineData
        ),
        .init(
            providerName: "Google Gemini OpenAI 兼容",
            baseURLs: [
                "https://generativelanguage.googleapis.com/v1beta/openai",
                "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions"
            ],
            protocolMode: .chatCompletions,
            modelRules: [
                .exact("gemini-3.7-flash"), .exact("gemini-3.6-flash"),
                .prefix("gemini-2.5-pro"), .prefix("gemini-2.5-flash")
            ],
            requestStrategy: .openAIChatImageURL
        ),
        .init(
            providerName: "xAI Grok",
            baseURLs: ["https://api.x.ai", "https://api.x.ai/v1", "https://api.x.ai/v1/responses"],
            protocolMode: .responses,
            modelRules: [.exact("grok-4.7"), .exact("grok-4.6")],
            requestStrategy: .openAIResponsesInputImage
        ),
        .init(
            providerName: "xAI Grok",
            baseURLs: ["https://api.x.ai", "https://api.x.ai/v1", "https://api.x.ai/v1/chat/completions"],
            protocolMode: .chatCompletions,
            modelRules: [
                .exact("grok-4.7"), .exact("grok-4.6"),
                .exact("grok-4.20-non-reasoning"), .exact("grok-4.20-non-reasoning-latest"),
                .prefix("grok-2-vision")
            ],
            requestStrategy: .openAIChatImageURL
        ),
        .init(
            providerName: "DeepSeek V4 Vision",
            baseURLs: ["https://api.deepseek.com", "https://api.deepseek.com/v1", "https://api.deepseek.com/v1/responses"],
            protocolMode: .responses,
            // 第 113 条（10-30 DeepSeek 官方）：deepseek-flash 能看图；deepseek-v4-flash 现在也转到它。
            modelRules: [.exact("deepseek-flash"), .exact("deepseek-v4-flash"), .exact("deepseek-v4-flash-vision-exp")],
            requestStrategy: .openAIResponsesInputImage
        ),
        .init(
            providerName: "DeepSeek V4 Vision",
            baseURLs: ["https://api.deepseek.com", "https://api.deepseek.com/v1", "https://api.deepseek.com/v1/chat/completions"],
            protocolMode: .chatCompletions,
            modelRules: [.exact("deepseek-flash"), .exact("deepseek-v4-flash"), .exact("deepseek-v4-flash-vision-exp")],
            requestStrategy: .openAIChatImageURL
        ),
        .init(
            providerName: "DeepSeek V4 Vision Anthropic",
            baseURLs: ["https://api.deepseek.com/anthropic", "https://api.deepseek.com/anthropic/v1/messages"],
            protocolMode: .anthropicMessages,
            modelRules: [.exact("deepseek-flash"), .exact("deepseek-v4-flash"), .exact("deepseek-v4-flash-vision-exp")],
            requestStrategy: .anthropicImageSource
        ),
        .init(
            providerName: "阿里云百炼兼容接口",
            baseURLs: ProviderCapabilityCatalogMatcher.endpointVariants(dashScopeCompatibleURLs, suffix: "/chat/completions"),
            protocolMode: .chatCompletions,
            modelRules: qwenVisionRules,
            requestStrategy: .openAIChatImageURL
        ),
        .init(
            providerName: "阿里云百炼原生接口",
            baseURLs: dashScopeNativeURLs + dashScopeNativeURLs.map { $0 + "/api/v1/services/aigc/multimodal-generation/generation" },
            protocolMode: .dashScopeMultimodalChat,
            modelRules: qwenVisionRules,
            requestStrategy: .dashScopeNativeImage
        ),
        .init(
            providerName: "智谱 GLM",
            baseURLs: ["https://open.bigmodel.cn/api/paas/v4", "https://open.bigmodel.cn/api/paas/v4/chat/completions", "https://api.z.ai/api/paas/v4", "https://api.z.ai/api/paas/v4/chat/completions"],
            protocolMode: .chatCompletions,
            modelRules: [.exact("glm-5.4"), .prefix("glm-5v-turbo"), .prefix("glm-4.6v"), .prefix("glm-4.5v"), .prefix("glm-4.1v-thinking"), .exact("glm-4v-flash")],
            requestStrategy: .openAIChatImageURL
        ),
        .init(
            providerName: "Kimi",
            baseURLs: ["https://api.moonshot.cn/v1", "https://api.moonshot.cn/v1/chat/completions", "https://api.moonshot.ai/v1", "https://api.moonshot.ai/v1/chat/completions"],
            protocolMode: .chatCompletions,
            modelRules: [.exact("kimi-k3"), .exact("kimi-k3.1-pro"), .prefix("kimi-k2.7-code"), .prefix("kimi-k2.6"), .exact("kimi-k2.5"), .prefix("moonshot-v1-8k-vision-preview"), .prefix("moonshot-v1-32k-vision-preview"), .prefix("moonshot-v1-128k-vision-preview")],
            requestStrategy: .openAIChatImageURL
        ),
        .init(
            providerName: "MiniMax",
            baseURLs: ["https://api.minimaxi.com/v1", "https://api.minimaxi.com/v1/responses", "https://api.minimax.io/v1", "https://api.minimax.io/v1/responses"],
            protocolMode: .responses,
            modelRules: [.exact("minimax-m3")],
            requestStrategy: .openAIResponsesInputImage
        ),
        .init(
            providerName: "MiniMax",
            baseURLs: ["https://api.minimaxi.com/v1", "https://api.minimaxi.com/v1/chat/completions", "https://api.minimax.io/v1", "https://api.minimax.io/v1/chat/completions"],
            protocolMode: .chatCompletions,
            modelRules: [.exact("minimax-m3")],
            requestStrategy: .openAIChatImageURL
        ),
        .init(
            providerName: "MiniMax Anthropic",
            baseURLs: ["https://api.minimaxi.com/anthropic", "https://api.minimaxi.com/anthropic/v1/messages", "https://api.minimax.io/anthropic", "https://api.minimax.io/anthropic/v1/messages"],
            protocolMode: .anthropicMessages,
            modelRules: [.exact("minimax-m3"), .exact("minimax-m3.1-flash")],
            requestStrategy: .anthropicImageSource
        ),
        .init(
            providerName: "Xiaomi MiMo Responses",
            baseURLs: mimoResponsesURLs,
            protocolMode: .responses,
            modelRules: [.exact("mimo-v2.5")],
            requestStrategy: .openAIResponsesInputImage
        ),
        .init(
            providerName: "Xiaomi MiMo",
            baseURLs: mimoOpenAIChatURLs,
            protocolMode: .chatCompletions,
            modelRules: [.exact("mimo-v2.5")],
            requestStrategy: .openAIChatImageURL
        ),
        .init(
            providerName: "Xiaomi MiMo Anthropic",
            baseURLs: mimoAnthropicURLs,
            protocolMode: .anthropicMessages,
            modelRules: [.exact("mimo-v2.5")],
            requestStrategy: .anthropicImageSource
        )
    ]

    static func entry(for configuration: APIConfiguration) -> ImageInputCatalogEntry? {
        let identity = ProviderCapabilityCatalogMatcher.identity(for: configuration)
        for profile in profiles {
            if let entry = profile.entry(for: identity) {
                return entry
            }
        }
        return dashScopeWorkspaceEntry(identity)
    }

    private static func dashScopeWorkspaceEntry(_ identity: ProviderEndpointIdentity) -> ImageInputCatalogEntry? {
        guard qwenVisionRules.contains(where: { $0.matches(identity.model) }) else {
            return nil
        }
        switch identity.protocolMode {
        case .chatCompletions where ProviderCapabilityCatalogMatcher.isDashScopeWorkspaceURL(
            identity.baseURL,
            allowedPaths: ["/compatible-mode/v1", "/compatible-mode/v1/chat/completions"]
        ):
            return ImageInputCatalogEntry(providerName: "阿里云百炼业务空间", state: .supported, requestStrategy: .openAIChatImageURL)
        case .dashScopeMultimodalChat where ProviderCapabilityCatalogMatcher.isDashScopeWorkspaceURL(
            identity.baseURL,
            allowedPaths: ["/api/v1", "/api/v1/services/aigc/multimodal-generation/generation"]
        ):
            return ImageInputCatalogEntry(providerName: "阿里云百炼业务空间", state: .supported, requestStrategy: .dashScopeNativeImage)
        default:
            return nil
        }
    }
}

extension APIConfiguration {
    var imageInputCatalogEntry: ImageInputCatalogEntry? {
        ImageInputCatalog.entry(for: self)
    }
}
