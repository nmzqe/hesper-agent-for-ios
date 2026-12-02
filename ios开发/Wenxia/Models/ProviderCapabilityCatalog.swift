import Foundation

/// 内置能力表共同使用的精确端点身份。路径属于身份的一部分，不能被 URL 规范化抹掉。
struct ProviderEndpointIdentity: Hashable, Sendable {
    let baseURL: String
    let protocolMode: APIProtocolMode
    let model: String

    init(baseURL: String, protocolMode: APIProtocolMode, model: String) {
        self.baseURL = NativeWebSearchCatalog.normalizedBaseURL(baseURL)
        self.protocolMode = protocolMode
        self.model = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

enum CapabilityModelRule: Sendable {
    case exact(String)
    case prefix(String)

    func matches(_ normalizedModel: String) -> Bool {
        switch self {
        case .exact(let value):
            return normalizedModel == value.lowercased()
        case .prefix(let value):
            return normalizedModel.hasPrefix(value.lowercased())
        }
    }
}

enum CatalogCapabilityState: String, Codable, Sendable {
    case supported
    case unsupported
    case unknown

    var probeState: ModelCapabilityProbeState {
        switch self {
        case .supported: return .supported
        case .unsupported: return .unsupported
        case .unknown: return .unknown
        }
    }
}

enum ProviderCapabilityCatalogMatcher {
    static func identity(for configuration: APIConfiguration) -> ProviderEndpointIdentity {
        ProviderEndpointIdentity(
            baseURL: configuration.baseURL,
            protocolMode: configuration.protocolMode,
            model: configuration.model
        )
    }

    static func matches(
        _ identity: ProviderEndpointIdentity,
        baseURLs: Set<String>,
        protocolMode: APIProtocolMode,
        modelRules: [CapabilityModelRule]
    ) -> Bool {
        guard identity.protocolMode == protocolMode,
              baseURLs.contains(identity.baseURL) else {
            return false
        }
        return modelRules.contains { $0.matches(identity.model) }
    }

    static func normalizedURLs(_ values: [String]) -> Set<String> {
        Set(values.map(NativeWebSearchCatalog.normalizedBaseURL))
    }

    static func endpointVariants(_ baseURLs: [String], suffix: String) -> [String] {
        baseURLs.flatMap { baseURL in
            let base = NativeWebSearchCatalog.normalizedBaseURL(baseURL)
            if base.lowercased().hasSuffix(suffix.lowercased()) {
                return [base]
            }
            return [base, base + suffix]
        }
    }

    /// 百炼业务空间地址只能受控匹配官方地域域名和精确路径。
    static func isDashScopeWorkspaceURL(_ baseURL: String, allowedPaths: Set<String>) -> Bool {
        guard let components = URLComponents(string: baseURL),
              components.scheme?.lowercased() == "https",
              components.query == nil,
              components.fragment == nil,
              components.user == nil,
              components.password == nil,
              components.port == nil,
              let host = components.host?.lowercased() else {
            return false
        }

        let suffixes = [
            ".cn-beijing.maas.aliyuncs.com",
            ".ap-southeast-1.maas.aliyuncs.com",
            ".ap-northeast-1.maas.aliyuncs.com",
            ".eu-central-1.maas.aliyuncs.com"
        ]
        guard let suffix = suffixes.first(where: host.hasSuffix),
              host.count > suffix.count else {
            return false
        }

        let workspace = String(host.dropLast(suffix.count))
        guard !workspace.isEmpty,
              workspace.range(of: #"^[a-z0-9-]+$"#, options: .regularExpression) != nil else {
            return false
        }
        return allowedPaths.contains(components.path.lowercased())
    }
}

enum OfficialMoonshotK3Catalog {
    private static let chatURLs = ProviderCapabilityCatalogMatcher.normalizedURLs([
        "https://api.moonshot.cn/v1",
        "https://api.moonshot.cn/v1/chat/completions",
        "https://api.moonshot.ai/v1",
        "https://api.moonshot.ai/v1/chat/completions"
    ])

    static func matches(_ configuration: APIConfiguration) -> Bool {
        ProviderCapabilityCatalogMatcher.matches(
            ProviderCapabilityCatalogMatcher.identity(for: configuration),
            baseURLs: chatURLs,
            protocolMode: .chatCompletions,
            // 第 113 条（10-30 Kimi 官方 K3.1 Pro 快速开始）：同样用 `max_completion_tokens`、一直思考。
            modelRules: [.exact("kimi-k3"), .exact("kimi-k3.1-pro")]
        )
    }
}

/// Chat Completions 中“最大输出长度”的实际 JSON 字段。
///
/// 大多数兼容接口仍使用 `max_tokens`；只有官网明确确认的供应商、端点和模型
/// 才切换到 `max_completion_tokens`，避免把同名中转模型误判为官方协议行为。
enum ChatCompletionsOutputTokenField: String, Sendable {
    case maxTokens = "max_tokens"
    case maxCompletionTokens = "max_completion_tokens"
}

enum ChatCompletionsOutputTokenFieldCatalog {
    static func field(for configuration: APIConfiguration) -> ChatCompletionsOutputTokenField {
        guard OfficialMoonshotK3Catalog.matches(configuration) else {
            return .maxTokens
        }
        return .maxCompletionTokens
    }
}

extension APIConfiguration {
    var isOfficialMoonshotK3: Bool {
        OfficialMoonshotK3Catalog.matches(self)
    }

    var chatCompletionsOutputTokenField: ChatCompletionsOutputTokenField {
        ChatCompletionsOutputTokenFieldCatalog.field(for: self)
    }
}

/// 流式时要专门要用量的官方端点（第 56 条，10-22 查官方文档）：OpenAI 和百炼兼容模式默认流式不给用量，
/// 要带 `stream_options.include_usage`；DeepSeek 不带也在最后一块给。别的端点不加，免得不认这个参数报 400。
enum StreamUsageOptionCatalog {
    private static let chatURLs = ProviderCapabilityCatalogMatcher.normalizedURLs(
        ProviderCapabilityCatalogMatcher.endpointVariants([
            "https://api.openai.com/v1",
            "https://dashscope.aliyuncs.com/compatible-mode/v1",
            "https://dashscope-intl.aliyuncs.com/compatible-mode/v1"
        ], suffix: "/chat/completions")
    )

    static func matches(_ configuration: APIConfiguration) -> Bool {
        configuration.protocolMode == .chatCompletions
            && chatURLs.contains(ProviderCapabilityCatalogMatcher.identity(for: configuration).baseURL)
    }
}
