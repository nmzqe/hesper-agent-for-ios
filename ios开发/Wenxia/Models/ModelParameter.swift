import Foundation

/// 可探测/可配置的请求参数。作为参数体系的单一事实源。
enum ModelParameter: String, Codable, CaseIterable, Identifiable, Sendable {
    case temperature
    case topP
    case topK
    case minP
    case maxTokens
    case frequencyPenalty
    case presencePenalty
    case reasoningEffort

    var id: String { rawValue }

    /// UI 显示名
    var title: String {
        switch self {
        case .temperature: return "Temperature"
        case .topP: return "Top P"
        case .topK: return "Top K"
        case .minP: return "Min P"
        case .maxTokens: return "最大输出长度"
        case .frequencyPenalty: return "Frequency Penalty"
        case .presencePenalty: return "Presence Penalty"
        case .reasoningEffort: return "思考强度"
        }
    }

    /// 连续数值参数的取值范围；非连续（reasoningEffort）或无固定范围（maxTokens）返回 nil。
    var range: ClosedRange<Double>? {
        switch self {
        case .temperature: return 0...2
        case .topP, .minP: return 0...1
        case .frequencyPenalty, .presencePenalty: return -2...2
        case .topK, .maxTokens, .reasoningEffort: return nil
        }
    }

    /// 是否用 0.01 粒度滑块呈现（false 的用 TextField 或 Picker）。
    var isContinuous: Bool {
        switch self {
        case .temperature, .topP, .minP, .frequencyPenalty, .presencePenalty:
            return true
        case .topK, .maxTokens, .reasoningEffort:
            return false
        }
    }

    /// 该参数在指定协议下是否适用（决定要不要探测/展示）。
    func isApplicable(to protocolMode: APIProtocolMode) -> Bool {
        switch protocolMode {
        case .responses, .chatCompletions:
            return true
        case .anthropicMessages:
            return self == .temperature || self == .topP || self == .topK
                || self == .maxTokens || self == .reasoningEffort
        case .dashScopeChat, .dashScopeMultimodalChat:
            return self == .temperature || self == .topP || self == .topK
                || self == .maxTokens || self == .reasoningEffort
        case .geminiGenerateContent:
            return self == .temperature || self == .topP || self == .topK
                || self == .maxTokens || self == .reasoningEffort
        case .imageGenerations, .geminiImageGeneration, .dashScopeQwenImage, .dashScopeImage:
            return false
        }
    }
}

/// reasoning_effort 取值。
enum ReasoningEffort: String, Codable, CaseIterable, Identifiable, Sendable {
    case none
    case on
    case auto
    case minimal
    case low
    case medium
    case high
    case xhigh
    case max
    case ultra
    /// 第 285 条（11-28 用户："加一个强度 叫extra"）：原样发 "extra"。
    case extra

    var id: String { rawValue }

    /// 第 269 条（11-27 用户："还有思考改成英文"）：档位用接口里的英文名；关闭 / 开启 / 自动是开关，照旧中文。
    var title: String {
        switch self {
        case .none: return "不思考"  // 第 293 条：关掉思考那一项统一叫"不思考"（原来"关闭"）
        case .on: return "开启"
        case .auto: return "自动"
        case .minimal: return "minimal"
        case .low: return "low"
        case .medium: return "medium"
        case .high: return "high"
        case .xhigh: return "xhigh"
        case .max: return "max"
        case .ultra: return "ultra"
        case .extra: return "extra"
        }
    }

    /// 可以让用户手动选择的“命名档位”。`none` 是关闭标记，`on` 是开启/默认标记，
    /// `auto` 是自动模式；它们都不应混进等级列表。
    var isNamedReasoningLevel: Bool {
        switch self {
        case .minimal, .low, .medium, .high, .xhigh, .max, .ultra, .extra:
            return true
        case .none, .on, .auto:
            return false
        }
    }
}
