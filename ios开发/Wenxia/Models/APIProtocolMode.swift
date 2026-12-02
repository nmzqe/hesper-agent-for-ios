import Foundation

enum APIProtocolMode: String, Codable, CaseIterable, Hashable, Identifiable, Sendable {
    case responses
    case chatCompletions
    case anthropicMessages
    case geminiGenerateContent
    case dashScopeChat
    case dashScopeMultimodalChat
    case imageGenerations
    case geminiImageGeneration
    case dashScopeQwenImage
    case dashScopeImage

    var id: String { rawValue }

    var title: String {
        switch self {
        case .responses:
            return "OpenAI Responses / OpenAI 响应"
        case .chatCompletions:
            return "OpenAI Chat Completions / OpenAI 对话补全"
        case .anthropicMessages:
            return "Anthropic Messages / Anthropic 消息"
        case .geminiGenerateContent:
            return "Gemini GenerateContent / Gemini 内容生成"
        case .dashScopeChat:
            return "DashScope Text Chat / 百炼原生文本"
        case .dashScopeMultimodalChat:
            return "DashScope Multimodal Chat / 百炼原生多模态"
        case .imageGenerations:
            return "OpenAI Images / OpenAI 图片生成"
        case .geminiImageGeneration:
            return "Gemini Image / Gemini 图片生成"
        case .dashScopeQwenImage:
            return "DashScope Qwen Image / 百炼千问生图"
        case .dashScopeImage:
            return "DashScope Wan Image / 百炼万相生图"
        }
    }

    var compactTitle: String {
        switch self {
        case .responses:
            return "OpenAI Responses 兼容格式"
        case .chatCompletions:
            return "OpenAI Chat Completions 兼容格式"
        case .anthropicMessages:
            return "Anthropic Messages 兼容格式"
        case .geminiGenerateContent:
            return "Gemini generateContent 兼容格式"
        case .dashScopeChat:
            return "DashScope 文本生成兼容格式"
        case .dashScopeMultimodalChat:
            return "DashScope 多模态生成兼容格式"
        case .imageGenerations:
            return "OpenAI Images 兼容格式"
        case .geminiImageGeneration:
            return "Gemini 图片生成兼容格式"
        case .dashScopeQwenImage:
            return "DashScope 千问图片生成兼容格式"
        case .dashScopeImage:
            return "DashScope 万相图片生成兼容格式"
        }
    }

    var officialTitle: String {
        switch self {
        case .responses:
            return "OpenAI Responses 兼容格式"
        case .chatCompletions:
            return "OpenAI Chat Completions 兼容格式"
        case .anthropicMessages:
            return "Anthropic Messages 兼容格式"
        case .geminiGenerateContent:
            return "Gemini generateContent 兼容格式"
        case .dashScopeChat:
            return "DashScope 文本生成兼容格式"
        case .dashScopeMultimodalChat:
            return "DashScope 多模态生成兼容格式"
        case .imageGenerations:
            return "OpenAI Images 兼容格式"
        case .geminiImageGeneration:
            return "Gemini 图片生成兼容格式"
        case .dashScopeQwenImage:
            return "DashScope 千问图片生成兼容格式"
        case .dashScopeImage:
            return "DashScope 万相图片生成兼容格式"
        }
    }

    var formatDescription: String {
        switch self {
        case .responses:
            return "兼容 Responses 请求结构，支持上下文、流式输出和工具调用"
        case .chatCompletions:
            return "兼容 Chat Completions 请求结构，适用于按该格式提供服务的接口"
        case .anthropicMessages:
            return "兼容 Messages 请求结构，支持思考、多模态和工具调用"
        case .geminiGenerateContent:
            return "兼容 generateContent 请求结构，支持文本、图片、多模态和工具调用"
        case .dashScopeChat:
            return "兼容 DashScope 文本生成请求结构，固定使用文本生成端点，不接受图片附件"
        case .dashScopeMultimodalChat:
            return "兼容 DashScope 多模态生成请求结构，固定使用多模态生成端点，支持图片附件"
        case .imageGenerations:
            return "兼容 Images 请求结构，适用于按该格式提供图片生成服务的接口"
        case .geminiImageGeneration:
            return "兼容 Gemini 图片生成与编辑请求结构"
        case .dashScopeQwenImage:
            return "兼容 DashScope 千问同步图片生成请求结构"
        case .dashScopeImage:
            return "兼容 DashScope 万相异步图片生成请求结构"
        }
    }

    var category: APIProtocolCategory {
        switch self {
        case .responses, .chatCompletions, .anthropicMessages, .geminiGenerateContent,
             .dashScopeChat, .dashScopeMultimodalChat:
            return .chat
        case .imageGenerations, .geminiImageGeneration, .dashScopeQwenImage, .dashScopeImage:
            return .imageGeneration
        }
    }

    var systemImage: String {
        switch self {
        case .responses:
            return "arrow.left.arrow.right"
        case .chatCompletions:
            return "bubble.left.and.bubble.right"
        case .anthropicMessages:
            return "text.bubble"
        case .geminiGenerateContent:
            return "diamond"
        case .dashScopeChat:
            return "cloud"
        case .dashScopeMultimodalChat:
            return "photo.on.rectangle"
        case .imageGenerations:
            return "photo"
        case .geminiImageGeneration:
            return "photo.stack"
        case .dashScopeQwenImage:
            return "character.book.closed"
        case .dashScopeImage:
            return "paintbrush.pointed"
        }
    }

    var path: String {
        switch self {
        case .responses:
            return "/v1/responses"
        case .chatCompletions:
            return "/v1/chat/completions"
        case .anthropicMessages:
            return "/v1/messages"
        case .geminiGenerateContent:
            return "/v1beta/models"
        case .dashScopeChat:
            return "/api/v1/services/aigc/text-generation/generation"
        case .dashScopeMultimodalChat:
            return "/api/v1/services/aigc/multimodal-generation/generation"
        case .imageGenerations:
            return "/v1/images/generations"
        case .geminiImageGeneration:
            return "/v1/models"
        case .dashScopeQwenImage:
            return "/api/v1/services/aigc/multimodal-generation/generation"
        case .dashScopeImage:
            return "/api/v1/services/aigc/image-generation/generation"
        }
    }

    var supportsStreaming: Bool {
        switch self {
        case .responses, .chatCompletions, .anthropicMessages, .geminiGenerateContent,
             .dashScopeChat, .dashScopeMultimodalChat:
            return true
        case .imageGenerations, .geminiImageGeneration, .dashScopeQwenImage, .dashScopeImage:
            return false
        }
    }

    var supportsChatAttachments: Bool {
        switch self {
        case .responses, .chatCompletions, .anthropicMessages, .geminiGenerateContent,
             .geminiImageGeneration, .dashScopeMultimodalChat:
            return true
        case .dashScopeChat, .imageGenerations, .dashScopeQwenImage, .dashScopeImage:
            return false
        }
    }

    var supportsNativeWebSearch: Bool {
        switch self {
        case .responses, .chatCompletions, .anthropicMessages, .geminiGenerateContent,
             .dashScopeChat, .dashScopeMultimodalChat:
            return true
        case .imageGenerations, .geminiImageGeneration, .dashScopeQwenImage, .dashScopeImage:
            return false
        }
    }

    var isImageGeneration: Bool {
        category == .imageGeneration
    }

    var supportsLocalTools: Bool {
        switch self {
        case .responses, .chatCompletions, .anthropicMessages, .geminiGenerateContent,
             .dashScopeChat, .dashScopeMultimodalChat:
            return true
        case .imageGenerations, .geminiImageGeneration, .dashScopeQwenImage, .dashScopeImage:
            return false
        }
    }

    var canCarryReadImageMedia: Bool {
        switch self {
        case .responses, .chatCompletions, .anthropicMessages, .geminiGenerateContent,
             .dashScopeMultimodalChat:
            return true
        case .dashScopeChat, .imageGenerations, .geminiImageGeneration,
             .dashScopeQwenImage, .dashScopeImage:
            return false
        }
    }

    static func cases(in category: APIProtocolCategory) -> [APIProtocolMode] {
        allCases.filter { $0.category == category }
    }

    var isDashScopeNativeChat: Bool {
        self == .dashScopeChat || self == .dashScopeMultimodalChat
    }
}

enum APIProtocolCategory: String, CaseIterable, Identifiable, Hashable, Sendable {
    case chat
    case imageGeneration

    var id: String { rawValue }

    var title: String {
        switch self {
        case .chat:
            return "对话 / Chat"
        case .imageGeneration:
            return "图片生成 / Image Generation"
        }
    }

    var compactTitle: String {
        switch self {
        case .chat:
            return "对话请求"
        case .imageGeneration:
            return "图片生成"
        }
    }

    var subtitle: String {
        switch self {
        case .chat:
            return "聊天、流式输出、多轮上下文与工具调用"
        case .imageGeneration:
            return "文生图、图片编辑与异步生图任务"
        }
    }

    var systemImage: String {
        switch self {
        case .chat:
            return "bubble.left.and.bubble.right.fill"
        case .imageGeneration:
            return "photo.on.rectangle.angled"
        }
    }
}

/// 官方接口在请求体中启用原生联网搜索时使用的字段格式。
///
/// 这里故意按“精确 Base URL + 请求格式”匹配，不根据服务商名称或模型名猜测。
/// 同一个模型托管在不同平台时，应遵循平台 Base URL 对应的请求格式。
enum NativeWebSearchStrategy: String, Codable, CaseIterable, Hashable, Identifiable, Sendable {
    case responsesWebSearch
    case responsesWebSearchPreview
    case responsesWebSearchPreview20250311
    case chatCompletionsWebSearchOptions
    case chatCompletionsEnableSearch
    case chatCompletionsEnableWebSearch
    case chatCompletionsWebSearchBoolean
    case chatCompletionsWebSearchTool
    case chatCompletionsBaichuanWebSearchTool
    case chatCompletionsGLMWebSearchTool
    /// 第 113 条（10-30 查官方文档补的）：混元 `enable_enhancement`、腾讯 TokenHub `web_search_options.enable`、
    /// 百度千帆 `web_search` 对象、OpenRouter 服务端工具和旧版 web 插件、Claude 新版联网工具。
    case chatCompletionsHunyuanEnhancement
    case chatCompletionsWebSearchOptionsEnable
    case chatCompletionsWebSearchObject
    case chatCompletionsOpenRouterWebSearchTool
    case chatCompletionsOpenRouterWebPlugin
    case anthropicWebSearchTool
    case anthropicWebSearchTool20260209
    case anthropicCompatibleWebSearchTool
    case geminiGoogleSearch
    case geminiGoogleSearchCamelCase
    case geminiGoogleSearchRetrieval
    case geminiGoogleSearchRetrievalCamelCase
    case dashScopeEnableSearch
    case unavailable

    var id: String { rawValue }

    var isAvailable: Bool {
        self != .unavailable
    }

    var title: String {
        switch self {
        case .responsesWebSearch:
            return "Responses 联网工具"
        case .responsesWebSearchPreview:
            return "Responses 旧版联网工具"
        case .responsesWebSearchPreview20250311:
            return "Responses 2025-03-11 联网工具"
        case .chatCompletionsWebSearchOptions:
            return "Chat Completions 联网选项"
        case .chatCompletionsEnableSearch:
            return "enable_search"
        case .chatCompletionsEnableWebSearch:
            return "enable_web_search"
        case .chatCompletionsWebSearchBoolean:
            return "web_search 布尔字段"
        case .chatCompletionsWebSearchTool:
            return "通用 web_search 工具"
        case .chatCompletionsBaichuanWebSearchTool:
            return "百川联网工具"
        case .chatCompletionsGLMWebSearchTool:
            return "GLM 联网工具"
        case .chatCompletionsHunyuanEnhancement:
            return "混元 enable_enhancement"
        case .chatCompletionsWebSearchOptionsEnable:
            return "web_search_options.enable（腾讯 TokenHub）"
        case .chatCompletionsWebSearchObject:
            return "web_search 对象（百度千帆）"
        case .chatCompletionsOpenRouterWebSearchTool:
            return "OpenRouter 联网工具"
        case .chatCompletionsOpenRouterWebPlugin:
            return "OpenRouter web 插件（旧）"
        case .anthropicWebSearchTool:
            return "Claude 联网工具"
        case .anthropicWebSearchTool20260209:
            return "Claude 联网工具（2026-02-09 新版）"
        case .anthropicCompatibleWebSearchTool:
            return "Anthropic 兼容联网工具"
        case .geminiGoogleSearch:
            return "Gemini google_search"
        case .geminiGoogleSearchCamelCase:
            return "Gemini googleSearch"
        case .geminiGoogleSearchRetrieval:
            return "Gemini google_search_retrieval"
        case .geminiGoogleSearchRetrievalCamelCase:
            return "Gemini googleSearchRetrieval"
        case .dashScopeEnableSearch:
            return "DashScope 联网字段"
        case .unavailable:
            return "不支持服务端联网"
        }
    }

    static func applicableStrategies(for protocolMode: APIProtocolMode) -> [NativeWebSearchStrategy] {
        switch protocolMode {
        case .responses:
            return [
                .responsesWebSearch,
                .responsesWebSearchPreview,
                .responsesWebSearchPreview20250311
            ]
        case .chatCompletions:
            return [
                .chatCompletionsEnableSearch,
                .chatCompletionsWebSearchOptions,
                .chatCompletionsEnableWebSearch,
                .chatCompletionsWebSearchBoolean,
                .chatCompletionsWebSearchTool,
                .chatCompletionsBaichuanWebSearchTool,
                .chatCompletionsGLMWebSearchTool,
                .chatCompletionsHunyuanEnhancement,
                .chatCompletionsWebSearchOptionsEnable,
                .chatCompletionsWebSearchObject,
                .chatCompletionsOpenRouterWebSearchTool,
                .chatCompletionsOpenRouterWebPlugin
            ]
        case .anthropicMessages:
            return [.anthropicWebSearchTool20260209, .anthropicWebSearchTool, .anthropicCompatibleWebSearchTool]
        case .geminiGenerateContent:
            return [
                .geminiGoogleSearch,
                .geminiGoogleSearchCamelCase,
                .geminiGoogleSearchRetrieval,
                .geminiGoogleSearchRetrievalCamelCase
            ]
        case .dashScopeChat, .dashScopeMultimodalChat:
            return [.dashScopeEnableSearch]
        case .imageGenerations, .geminiImageGeneration, .dashScopeQwenImage, .dashScopeImage:
            return []
        }
    }
}

struct NativeWebSearchCatalogEntry: Sendable {
    let providerName: String
    let baseURL: String
    let protocolMode: APIProtocolMode
    let strategy: NativeWebSearchStrategy
    let endpointPathSuffix: String?

    init(
        providerName: String,
        baseURL: String,
        protocolMode: APIProtocolMode,
        strategy: NativeWebSearchStrategy,
        endpointPathSuffix: String? = nil
    ) {
        self.providerName = providerName
        self.baseURL = NativeWebSearchCatalog.normalizedBaseURL(baseURL)
        self.protocolMode = protocolMode
        self.strategy = strategy
        self.endpointPathSuffix = endpointPathSuffix
    }
}

/// 服务商身份、请求格式和联网字段分层保存；同一个地址可以为多种请求格式提供不同字段。
struct NativeWebSearchProviderProfile: Sendable {
    let providerName: String
    let baseURLsByProtocol: [APIProtocolMode: Set<String>]
    let strategies: [APIProtocolMode: NativeWebSearchStrategy]
    let endpointPathSuffixes: [APIProtocolMode: String]

    init(
        providerName: String,
        baseURLs: [String],
        strategies: [APIProtocolMode: NativeWebSearchStrategy],
        protocolBaseURLs: [APIProtocolMode: [String]]? = nil,
        endpointPathSuffixes: [APIProtocolMode: String] = [:]
    ) {
        self.providerName = providerName
        self.strategies = strategies
        if let protocolBaseURLs {
            self.baseURLsByProtocol = protocolBaseURLs.mapValues { values in
                Set(values.map(NativeWebSearchCatalog.normalizedBaseURL))
            }
        } else {
            let normalized = Set(baseURLs.map(NativeWebSearchCatalog.normalizedBaseURL))
            self.baseURLsByProtocol = Dictionary(
                uniqueKeysWithValues: strategies.keys.map { ($0, normalized) }
            )
        }
        self.endpointPathSuffixes = endpointPathSuffixes
    }

    func entry(baseURL: String, protocolMode: APIProtocolMode) -> NativeWebSearchCatalogEntry? {
        guard baseURLsByProtocol[protocolMode]?.contains(baseURL) == true,
              let strategy = strategies[protocolMode] else {
            return nil
        }
        return NativeWebSearchCatalogEntry(
            providerName: providerName,
            baseURL: baseURL,
            protocolMode: protocolMode,
            strategy: strategy,
            endpointPathSuffix: endpointPathSuffixes[protocolMode]
        )
    }
}

enum NativeWebSearchCatalog {
    /// 主流官方接口表。`unavailable` 表示地址已识别，但普通聊天请求没有简单的内联联网字段。
    /// Kimi 当前推荐 Formula 工具流；MiniMax 和 DeepSeek 仅在各自明确公布的协议中写入联网能力。
    static let profiles: [NativeWebSearchProviderProfile] = [
        .init(
            providerName: "OpenAI",
            baseURLs: [],
            strategies: [.responses: .responsesWebSearch, .chatCompletions: .chatCompletionsWebSearchOptions],
            protocolBaseURLs: [
                .responses: [
                    "https://api.openai.com",
                    "https://api.openai.com/v1",
                    "https://api.openai.com/v1/responses"
                ],
                .chatCompletions: [
                    "https://api.openai.com",
                    "https://api.openai.com/v1",
                    "https://api.openai.com/v1/chat/completions"
                ]
            ]
        ),
        .init(
            providerName: "xAI Grok",
            baseURLs: [],
            strategies: [.responses: .responsesWebSearch, .chatCompletions: .unavailable],
            protocolBaseURLs: [
                .responses: [
                    "https://api.x.ai",
                    "https://api.x.ai/v1",
                    "https://api.x.ai/v1/responses"
                ],
                .chatCompletions: [
                    "https://api.x.ai",
                    "https://api.x.ai/v1",
                    "https://api.x.ai/v1/chat/completions"
                ]
            ]
        ),
        .init(
            providerName: "FindCG OpenAI 兼容",
            baseURLs: [],
            strategies: [.responses: .responsesWebSearch],
            protocolBaseURLs: [
                .responses: [
                    "https://www.findcg.com/v1",
                    "https://www.findcg.com/v1/responses"
                ]
            ]
        ),
        .init(
            providerName: "Anthropic Claude",
            baseURLs: [
                "https://api.anthropic.com",
                "https://api.anthropic.com/v1",
                "https://api.anthropic.com/v1/messages"
            ],
            strategies: [.anthropicMessages: .anthropicWebSearchTool]
        ),
        .init(
            providerName: "Google Gemini",
            baseURLs: [
                "https://generativelanguage.googleapis.com",
                "https://generativelanguage.googleapis.com/v1beta",
                "https://generativelanguage.googleapis.com/v1"
            ],
            strategies: [.geminiGenerateContent: .geminiGoogleSearch]
        ),
        compatibleDashScopeProfile("阿里云百炼 北京", host: "https://dashscope.aliyuncs.com"),
        compatibleDashScopeProfile("阿里云百炼 新加坡", host: "https://dashscope-intl.aliyuncs.com"),
        compatibleDashScopeProfile("阿里云百炼 美国（弗吉尼亚）", host: "https://dashscope-us.aliyuncs.com"),
        nativeDashScopeProfile("阿里云百炼 北京", host: "https://dashscope.aliyuncs.com"),
        nativeDashScopeProfile("阿里云百炼 新加坡", host: "https://dashscope-intl.aliyuncs.com"),
        nativeDashScopeProfile("阿里云百炼 美国（弗吉尼亚）", host: "https://dashscope-us.aliyuncs.com"),
        .init(
            providerName: "智谱 GLM",
            baseURLs: [
                "https://open.bigmodel.cn/api/paas/v4",
                "https://open.bigmodel.cn/api/paas/v4/chat/completions"
            ],
            strategies: [.chatCompletions: .chatCompletionsGLMWebSearchTool],
            endpointPathSuffixes: [.chatCompletions: "/chat/completions"]
        ),
        .init(
            providerName: "Z.AI GLM",
            baseURLs: [
                "https://api.z.ai/api/paas/v4",
                "https://api.z.ai/api/paas/v4/chat/completions"
            ],
            strategies: [.chatCompletions: .chatCompletionsGLMWebSearchTool],
            endpointPathSuffixes: [.chatCompletions: "/chat/completions"]
        ),
        .init(
            providerName: "百川",
            baseURLs: [
                "https://api.baichuan-ai.com/v1",
                "https://api.baichuan-ai.com/v1/chat/completions"
            ],
            strategies: [.chatCompletions: .chatCompletionsBaichuanWebSearchTool],
            endpointPathSuffixes: [.chatCompletions: "/chat/completions"]
        ),
        .init(
            providerName: "Xiaomi MiMo",
            baseURLs: [
                "https://api.xiaomimimo.com/v1",
                "https://api.xiaomimimo.com/v1/chat/completions"
            ],
            strategies: [.chatCompletions: .chatCompletionsWebSearchTool],
            endpointPathSuffixes: [.chatCompletions: "/chat/completions"]
        ),
        // 第 113 条（10-30 查官方文档）：千帆、TokenHub 按模型有的支持有的不支持，表里只当头一个试的，照样探测别的。
        .init(
            providerName: "腾讯混元",
            baseURLs: [
                "https://api.hunyuan.cloud.tencent.com/v1",
                "https://api.hunyuan.cloud.tencent.com/v1/chat/completions"
            ],
            strategies: [.chatCompletions: .chatCompletionsHunyuanEnhancement],
            endpointPathSuffixes: [.chatCompletions: "/chat/completions"]
        ),
        .init(
            providerName: "腾讯 TokenHub",
            baseURLs: [
                "https://tokenhub.tencentmaas.com/v1",
                "https://tokenhub.tencentmaas.com/v1/chat/completions"
            ],
            strategies: [.chatCompletions: .chatCompletionsWebSearchOptionsEnable],
            endpointPathSuffixes: [.chatCompletions: "/chat/completions"]
        ),
        .init(
            providerName: "百度千帆",
            baseURLs: [
                "https://qianfan.baidubce.com/v2",
                "https://qianfan.baidubce.com/v2/chat/completions"
            ],
            strategies: [.chatCompletions: .chatCompletionsWebSearchObject],
            endpointPathSuffixes: [.chatCompletions: "/chat/completions"]
        ),
        .init(
            providerName: "OpenRouter",
            baseURLs: [
                "https://openrouter.ai/api/v1",
                "https://openrouter.ai/api/v1/chat/completions"
            ],
            strategies: [.chatCompletions: .chatCompletionsOpenRouterWebSearchTool],
            endpointPathSuffixes: [.chatCompletions: "/chat/completions"]
        ),
        .init(
            providerName: "DeepSeek",
            baseURLs: [],
            strategies: [.responses: .responsesWebSearch, .chatCompletions: .unavailable],
            protocolBaseURLs: [
                .responses: [
                    "https://api.deepseek.com",
                    "https://api.deepseek.com/v1",
                    "https://api.deepseek.com/v1/responses"
                ],
                .chatCompletions: [
                    "https://api.deepseek.com",
                    "https://api.deepseek.com/v1",
                    "https://api.deepseek.com/beta",
                    "https://api.deepseek.com/v1/chat/completions",
                    "https://api.deepseek.com/beta/chat/completions"
                ]
            ]
        ),
        unavailableChatProfile(
            "Kimi",
            baseURLs: [
                "https://api.moonshot.cn/v1",
                "https://api.moonshot.cn/v1/chat/completions",
                "https://api.moonshot.ai/v1",
                "https://api.moonshot.ai/v1/chat/completions"
            ]
        ),
        unavailableChatProfile(
            "MiniMax",
            baseURLs: [
                "https://api.minimaxi.com/v1",
                "https://api.minimaxi.com/v1/chat/completions",
                "https://api.minimax.io/v1",
                "https://api.minimax.io/v1/chat/completions"
            ]
        ),
        .init(
            providerName: "MiniMax Anthropic",
            baseURLs: [
                "https://api.minimaxi.com/anthropic",
                "https://api.minimaxi.com/anthropic/v1/messages",
                "https://api.minimax.io/anthropic",
                "https://api.minimax.io/anthropic/v1/messages"
            ],
            strategies: [.anthropicMessages: .anthropicCompatibleWebSearchTool]
        )
    ]

    private static func compatibleDashScopeProfile(
        _ providerName: String,
        host: String
    ) -> NativeWebSearchProviderProfile {
        NativeWebSearchProviderProfile(
            providerName: providerName,
            baseURLs: [],
            strategies: [.responses: .responsesWebSearch, .chatCompletions: .chatCompletionsEnableSearch],
            protocolBaseURLs: [
                .responses: [
                    host + "/compatible-mode/v1",
                    host + "/compatible-mode/v1/responses"
                ],
                .chatCompletions: [
                    host + "/compatible-mode/v1",
                    host + "/compatible-mode/v1/chat/completions"
                ]
            ]
        )
    }

    private static func nativeDashScopeProfile(
        _ providerName: String,
        host: String
    ) -> NativeWebSearchProviderProfile {
        NativeWebSearchProviderProfile(
            providerName: providerName,
            baseURLs: [
                host,
                host + "/api/v1",
                host + "/api/v1/services/aigc/text-generation/generation",
                host + "/api/v1/services/aigc/multimodal-generation/generation"
            ],
            strategies: [
                .dashScopeChat: .dashScopeEnableSearch,
                .dashScopeMultimodalChat: .dashScopeEnableSearch
            ]
        )
    }

    private static func unavailableChatProfile(
        _ providerName: String,
        baseURLs: [String]
    ) -> NativeWebSearchProviderProfile {
        NativeWebSearchProviderProfile(
            providerName: providerName,
            baseURLs: baseURLs,
            strategies: [.chatCompletions: .unavailable]
        )
    }

    static func entry(baseURL: String, protocolMode: APIProtocolMode) -> NativeWebSearchCatalogEntry? {
        let normalized = normalizedBaseURL(baseURL)
        for profile in profiles {
            if let entry = profile.entry(baseURL: normalized, protocolMode: protocolMode) {
                return entry
            }
        }
        return dashScopeWorkspaceEntry(baseURL: normalized, protocolMode: protocolMode)
    }

    /// 百炼业务空间地址包含用户自己的 WorkspaceId，无法逐个写成固定字符串。
    /// 这里只接受官方地域域名，并要求路径精确匹配官方 Base URL 或完整请求端点。
    private static func dashScopeWorkspaceEntry(
        baseURL: String,
        protocolMode: APIProtocolMode
    ) -> NativeWebSearchCatalogEntry? {
        guard let components = URLComponents(string: baseURL),
              components.scheme == "https",
              components.query == nil,
              components.fragment == nil,
              components.user == nil,
              components.password == nil,
              components.port == nil,
              let host = components.host?.lowercased() else {
            return nil
        }

        let regionName: String
        let supportsCompatibleMode: Bool
        if host.hasSuffix(".cn-beijing.maas.aliyuncs.com") {
            regionName = "阿里云百炼业务空间 北京"
            supportsCompatibleMode = true
        } else if host.hasSuffix(".ap-southeast-1.maas.aliyuncs.com") {
            regionName = "阿里云百炼业务空间 新加坡"
            supportsCompatibleMode = true
        } else if host.hasSuffix(".ap-northeast-1.maas.aliyuncs.com") {
            regionName = "阿里云百炼业务空间 日本（东京）"
            supportsCompatibleMode = true
        } else if host.hasSuffix(".eu-central-1.maas.aliyuncs.com") {
            regionName = "阿里云百炼业务空间 德国（法兰克福）"
            supportsCompatibleMode = true
        } else {
            return nil
        }

        let path = components.path.lowercased()
        let strategy: NativeWebSearchStrategy
        switch protocolMode {
        case .responses where supportsCompatibleMode
            && (path == "/compatible-mode/v1" || path == "/compatible-mode/v1/responses"):
            strategy = .responsesWebSearch
        case .chatCompletions where supportsCompatibleMode
            && (path == "/compatible-mode/v1" || path == "/compatible-mode/v1/chat/completions"):
            strategy = .chatCompletionsEnableSearch
        case .dashScopeChat where path == "/api/v1"
            || path == "/api/v1/services/aigc/text-generation/generation":
            strategy = .dashScopeEnableSearch
        case .dashScopeMultimodalChat where path == "/api/v1"
            || path == "/api/v1/services/aigc/multimodal-generation/generation":
            strategy = .dashScopeEnableSearch
        default:
            return nil
        }

        return NativeWebSearchCatalogEntry(
            providerName: regionName,
            baseURL: baseURL,
            protocolMode: protocolMode,
            strategy: strategy
        )
    }

    /// 只消除输入空白、URL scheme/host 大小写和末尾斜杠；不做域名包含、路径前缀等模糊匹配。
    static func normalizedBaseURL(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ""
        }

        guard var components = URLComponents(string: trimmed) else {
            return trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        while components.path.hasSuffix("/") {
            components.path.removeLast()
        }
        return components.string ?? trimmed
    }
}

extension APIConfiguration {
    var nativeWebSearchCatalogEntry: NativeWebSearchCatalogEntry? {
        NativeWebSearchCatalog.entry(baseURL: baseURL, protocolMode: protocolMode)
    }

    var nativeWebSearchStrategy: NativeWebSearchStrategy? {
        if let nativeWebSearchStrategyOverride {
            return nativeWebSearchStrategyOverride
        }
        if isOfficialOpenAIEndpoint,
           protocolMode == .chatCompletions,
           !isOpenAIChatSearchModel {
            return .unavailable
        }
        let catalogStrategy = nativeWebSearchCatalogEntry?.strategy
        if catalogStrategy == .anthropicWebSearchTool, supportsAnthropicWebSearch20260209 {
            return .anthropicWebSearchTool20260209
        }
        return catalogStrategy
    }

    /// 第 113 条：Claude 官方说新版联网工具（`web_search_20260209`）给这些模型用（Fable 只写了 5.1，Haiku、Mythos 没有），别的还用 `web_search_20250305`。
    var supportsAnthropicWebSearch20260209: Bool {
        let value = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let prefixes = [
            "claude-fable-5-1", "claude-opus-5", "claude-sonnet-5",
            "claude-opus-4-8", "claude-opus-4-7", "claude-opus-4-6", "claude-sonnet-4-6"
        ]
        return prefixes.contains { value.hasPrefix($0) }
    }

    var supportsNativeWebSearch: Bool {
        nativeWebSearchStrategy?.isAvailable == true
    }

    var isOfficialOpenAIEndpoint: Bool {
        guard let host = URLComponents(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines))?
            .host?
            .lowercased() else {
            return false
        }
        return host == "api.openai.com"
    }

    var isOpenAIModelFamily: Bool {
        let value = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return value.hasPrefix("gpt-")
            || value.hasPrefix("chatgpt-")
            || value.range(of: #"^o[1-9]($|[-.])"#, options: .regularExpression) != nil
    }

    var isOpenAIChatSearchModel: Bool {
        let value = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return value == "gpt-5-search-api"
            || value.hasSuffix("-search-preview")
    }

    var needsResponsesForOpenAIWebSearch: Bool {
        isOpenAIModelFamily
            && protocolMode == .chatCompletions
            && !isOpenAIChatSearchModel
    }
}

enum ConversationMemoryMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case automatic
    case manualTranscript
    case previousResponseID

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic:
            return "自动"
        case .manualTranscript:
            return "携带上下文"
        case .previousResponseID:
            return "previous_response_id"
        }
    }
}
