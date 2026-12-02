import Foundation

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
