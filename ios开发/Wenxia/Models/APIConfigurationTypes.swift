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
