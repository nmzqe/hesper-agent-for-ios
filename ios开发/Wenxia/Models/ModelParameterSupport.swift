import Foundation

/// 单个参数在某 (配置 + 请求格式 + 模型) 上的探测结果。
enum ParameterProbeState: String, Codable, Sendable {
    case unknown        // 尚未探测
    case supported      // 探测确认支持
    case unsupported    // 探测确认不支持
}

/// 模型级能力的探测状态。`accepted` 表示接口接受了能力字段，但响应中没有足够证据确认实际使用。
enum ModelCapabilityProbeState: String, Codable, Sendable {
    case unknown
    case supported
    case unsupported
    case accepted
    case failed
}

/// 思考设置在界面上的交互分类。分类只由已确认的能力决定，未确认时不猜测。
enum ReasoningControlKind: String, Sendable {
    case toggle
    case toggleWithEffort
    case thinkingOnly
    case nonThinking
    case unconfirmed

    /// 第 269 条：思考强度页能选"强制"的两种：只能思考的（自动 / 手动 / 强制）、没探测出来的（自动 / 强制）。
    /// 开关类（关闭 / 开启）和确认不思考的不给，选过也不按强制发。
    var offersForced: Bool {
        self == .thinkingOnly || self == .unconfirmed
    }
}

/// 图片输入和推理档位等模型级能力。
struct ModelFeatureCapability: Codable, Equatable, Sendable {
    var imageInput: ModelCapabilityProbeState
    var reasoningRequestStrategy: ReasoningRequestStrategy?
    var reasoningDisabledRequestStrategy: ReasoningRequestStrategy?
    var reasoningStrategyProbeStates: [String: [String: ModelCapabilityProbeState]]
    var reasoningEffortLevels: [String: ModelCapabilityProbeState]
    var reasoningProbeCompleted: Bool?
    var lastProbedAt: Date?
    /// 第 111 条：高级设置"图片"是"手动指定"时，用户在对话设置里选的（nil = 还没选）。重新探测不清它。
    /// 第 173 条：高级设置是"自动探测"时也认它——对话设置里选"强制发送"（true）、"不发"（false）就不探测、按选的发。
    var manualImageInput: Bool?
    /// 第 285 条：思考强度"强制"时 Anthropic Messages 格式选的开关写法（"开" / "自适应"）；nil = 没选过，按探测结果，再不然自适应。
    /// 用户自己选的，重新探测不清它。
    var forcedReasoningSwitch: ReasoningRequestStrategy?

    init(
        imageInput: ModelCapabilityProbeState = .unknown,
        reasoningRequestStrategy: ReasoningRequestStrategy? = nil,
        reasoningDisabledRequestStrategy: ReasoningRequestStrategy? = nil,
        reasoningStrategyProbeStates: [String: [String: ModelCapabilityProbeState]] = [:],
        reasoningEffortLevels: [String: ModelCapabilityProbeState] = [:],
        reasoningProbeCompleted: Bool? = nil,
        lastProbedAt: Date? = nil
    ) {
        self.imageInput = imageInput
        self.reasoningRequestStrategy = reasoningRequestStrategy
        self.reasoningDisabledRequestStrategy = reasoningDisabledRequestStrategy
        self.reasoningStrategyProbeStates = reasoningStrategyProbeStates
        self.reasoningEffortLevels = reasoningEffortLevels
        self.reasoningProbeCompleted = reasoningProbeCompleted
        self.lastProbedAt = lastProbedAt
    }

    /// 返回某个档位在聚合快照中的状态。
    ///
    /// 新版本会把当前选中的策略复制到 `reasoningEffortLevels`，但旧缓存可能只有
    /// `reasoningStrategyProbeStates`。这里做一次只读兼容合并，避免旧记录让 UI 或
    /// 正式请求误以为“没有结果”。
    func reasoningEffortState(_ effort: ReasoningEffort) -> ModelCapabilityProbeState {
        if let direct = reasoningEffortLevels[effort.rawValue], direct != .unknown {
            return direct
        }

        var best: ModelCapabilityProbeState?
        for states in reasoningStrategyProbeStates.values {
            guard let state = states[effort.rawValue] else {
                continue
            }
            best = Self.preferredProbeState(best, state)
        }
        return best ?? reasoningEffortLevels[effort.rawValue] ?? .unknown
    }

    /// 第 285 条：某种思考写法有没有确认能用（探测或内置表确认过一档不是"关闭"的）。"强制"的开关那行按它打勾。
    func isReasoningStrategyConfirmed(_ strategy: ReasoningRequestStrategy) -> Bool {
        if effectiveReasoningRequestStrategy == strategy, hasConfirmedReasoning {
            return true
        }
        let states = reasoningStrategyProbeStates[strategy.rawValue] ?? [:]
        return states.contains { effort, state in
            effort != ReasoningEffort.none.rawValue && state == .supported
        }
    }

    /// 第 285 条：某种写法下某一档有没有确认能用。"强制"的强度那行按它打勾。
    func isReasoningEffortConfirmed(_ effort: ReasoningEffort, strategy: ReasoningRequestStrategy) -> Bool {
        if reasoningStrategyProbeStates[strategy.rawValue]?[effort.rawValue] == .supported {
            return true
        }
        return effectiveReasoningRequestStrategy == strategy && reasoningEffortLevels[effort.rawValue] == .supported
    }

    /// 已确认支持的思考值，不包含 `.none`（关闭标记）。
    /// `.on` / `.auto` 仍保留在结果中，供开关和自动模式使用；UI 的等级菜单会再
    /// 通过 `supportedReasoningLevels` 排除它们。
    var supportedReasoningEfforts: [ReasoningEffort] {
        ReasoningEffort.allCases.filter {
            $0 != .none && reasoningEffortState($0) == .supported
        }
    }

    /// 已确认支持、可以放进“手动选择”菜单的命名等级。
    var supportedReasoningLevels: [ReasoningEffort] {
        supportedReasoningEfforts.filter(\.isNamedReasoningLevel)
    }

    /// “开启并使用默认等级”在底层应采用的值。纯开关接口通常确认 `.on`；
    /// 部分自适应接口只确认 `.auto`，这时必须沿用已经确认的 `.auto`，而不是
    /// 把界面的“开启”变成一个不会发送任何字段的伪 `.on`。
    var preferredReasoningEnableEffort: ReasoningEffort {
        if reasoningEffortState(.on) == .supported {
            return .on
        }
        if reasoningEffortState(.auto) == .supported {
            return .auto
        }
        // 有命名等级但没有独立 enable/auto 值的接口，以省略等级字段表示使用
        // 服务商默认等级；`.on` 只作为 App 内部标记，不会被伪造成 wire value。
        return .on
    }

    /// 当前缓存/探测确认存在可用的关闭策略。
    var hasConfirmedReasoningDisable: Bool {
        guard effectiveReasoningDisabledStrategy != nil else {
            return false
        }
        return reasoningEffortState(.none) == .supported
    }

    /// 当前缓存/探测确认模型会进行思考。始终开启且没有字段的模型也属于这一类，
    /// 只是没有可发送的思考字段。
    var hasConfirmedReasoning: Bool {
        if effectiveReasoningRequestStrategy == .alwaysOnNoField {
            return true
        }
        return supportedReasoningEfforts.contains { $0 != .none }
    }

    /// 供请求组装使用的最终开启策略。优先使用探测选中的策略，旧缓存没有该字段时
    /// 再从每个候选策略的已确认状态中恢复。
    var effectiveReasoningRequestStrategy: ReasoningRequestStrategy? {
        if let reasoningRequestStrategy {
            return reasoningRequestStrategy
        }
        for strategy in ReasoningRequestStrategy.allCases {
            if strategy == .alwaysOnNoField {
                continue
            }
            let states = reasoningStrategyProbeStates[strategy.rawValue] ?? [:]
            if states.contains(where: { effort, state in
                effort != ReasoningEffort.none.rawValue && state == .supported
            }) {
                return strategy
            }
        }
        return nil
    }

    /// 供关闭思考请求组装使用的最终策略。
    var effectiveReasoningDisabledStrategy: ReasoningRequestStrategy? {
        if let reasoningDisabledRequestStrategy {
            return reasoningDisabledRequestStrategy
        }
        for strategy in ReasoningRequestStrategy.allCases {
            let states = reasoningStrategyProbeStates[strategy.rawValue] ?? [:]
            if states[ReasoningEffort.none.rawValue] == .supported {
                return strategy
            }
        }
        return nil
    }

    /// 思考探测已经给出“没有任何可用思考能力”的确定结论时返回 true。
    /// `accepted`、`failed` 或未完成都不能当成非思考模型，避免把中转站问题误判成
    /// 模型能力问题。
    var hasDefinitiveNoReasoning: Bool {
        guard !hasConfirmedReasoning,
              effectiveReasoningRequestStrategy != .alwaysOnNoField else {
            return false
        }

        let states = allReasoningProbeStates
        guard !states.contains(where: { state in
            state == .unknown || state == .accepted || state == .failed
        }) else {
            return false
        }

        if reasoningProbeCompleted == false {
            return false
        }
        if reasoningProbeCompleted == true {
            return true
        }
        // 内置表的 verifiedEfforts 会直接填入 supported/unsupported 状态，虽然
        // 不需要网络探测，也可以据此做确定分类。
        return !states.isEmpty
    }

    /// 按已确认能力选择旧版 UI 应显示的交互类别。
    var reasoningControlKind: ReasoningControlKind {
        if hasConfirmedReasoning {
            if hasConfirmedReasoningDisable {
                return supportedReasoningLevels.isEmpty ? .toggle : .toggleWithEffort
            }
            return .thinkingOnly
        }
        if hasDefinitiveNoReasoning {
            return .nonThinking
        }
        return .unconfirmed
    }

    /// 按枚举顺序返回已经确认支持的最低思考值，供图片与联网探测复用。
    /// `.none` 永远不会成为最低思考值，避免下游把“关闭”当成开启思考。
    var lowestSupportedReasoningEffort: ReasoningEffort? {
        supportedReasoningEfforts.first
    }

    private var allReasoningProbeStates: [ModelCapabilityProbeState] {
        reasoningEffortLevels.values
            + reasoningStrategyProbeStates.values.flatMap(\.values)
    }

    private static func preferredProbeState(
        _ current: ModelCapabilityProbeState?,
        _ candidate: ModelCapabilityProbeState
    ) -> ModelCapabilityProbeState {
        guard let current else {
            return candidate
        }
        let rank: [ModelCapabilityProbeState: Int] = [
            .unknown: 0,
            .failed: 1,
            .accepted: 2,
            .unsupported: 3,
            .supported: 4
        ]
        return (rank[candidate] ?? 0) > (rank[current] ?? 0) ? candidate : current
    }

}

extension ModelFeatureCapability {
    /// 把精确内置表的结论叠加到运行时快照。已存在的实际探测结论优先，避免一次
    /// 旧缓存或中转站行为把官方已确认的其它档位覆盖掉。
    mutating func applyReasoningCatalog(_ catalog: ReasoningRequestCatalogEntry) {
        if reasoningRequestStrategy == nil {
            reasoningRequestStrategy = catalog.strategy
        }
        if reasoningDisabledRequestStrategy == nil,
           catalog.verifiedEfforts?.contains(.none) == true {
            reasoningDisabledRequestStrategy = catalog.strategy
        }
        guard let verifiedEfforts = catalog.verifiedEfforts else {
            return
        }
        for effort in verifiedEfforts where reasoningEffortState(effort) == .unknown {
            reasoningEffortLevels[effort.rawValue] = .supported
        }
    }
}

/// 用户对某参数的发送模式。
enum ParameterOverride: String, Codable, CaseIterable, Identifiable, Sendable {
    case auto
    case manual
    case off
    /// 第 269 条（11-27 用户："自动 手动 强制 没有探测出来就强制"）：只给思考强度用。不看探测结果，
    /// 用户选哪档就按这种请求格式的传法发哪档；模型不支持时请求会报错。别的参数的菜单里不出现。
    case forced

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return "自动"
        case .manual: return "手动"
        case .off: return "关闭"
        case .forced: return "强制"
        }
    }

}

/// 某参数的能力记录：探测态 + 发送模式 + 元信息。
struct ParameterCapability: Codable, Equatable, Sendable {
    var probe: ParameterProbeState
    var override: ParameterOverride
    var lastProbedAt: Date?
    var lastErrorSnippet: String?

    init(
        probe: ParameterProbeState = .unknown,
        override: ParameterOverride = .auto,
        lastProbedAt: Date? = nil,
        lastErrorSnippet: String? = nil
    ) {
        self.probe = probe
        self.override = override
        self.lastProbedAt = lastProbedAt
        self.lastErrorSnippet = lastErrorSnippet
    }

    /// 发请求时带不带这个参数。自动模式不发送，让服务商使用默认值；探测仍会单独验证支持情况。
    var shouldSend: Bool {
        if probe == .unsupported {
            return false
        }

        switch override {
        case .manual, .forced: return true
        case .auto, .off: return false
        }
    }

    /// 该参数控件是否在 UI 上呈现。不支持时一律隐藏，避免用户调整后请求报错。
    var isVisibleInUI: Bool {
        return probe != .unsupported
    }
}

/// (配置 + 请求格式 + 模型) 复合键。JSON 顶层 key 必须是 String，故用拼接串。
struct ModelKey: Hashable, Sendable {
    let configID: UUID
    let baseURL: String
    let protocolMode: APIProtocolMode
    let model: String

    init(configID: UUID, baseURL: String = "", protocolMode: APIProtocolMode, model: String) {
        self.configID = configID
        self.baseURL = NativeWebSearchCatalog.normalizedBaseURL(baseURL)
        self.protocolMode = protocolMode
        self.model = model.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var storageKey: String {
        "\(configID.uuidString)::\(baseURL)::\(protocolMode.rawValue)::\(model)"
    }
}

/// 联网字段的选择方式与请求格式分开保存。
enum NativeWebSearchSelectionMode: String, Codable, Sendable {
    case automatic
    case manual
}

struct NativeWebSearchFormatRecord: Codable, Equatable, Sendable {
    var selectionMode: NativeWebSearchSelectionMode
    var detectedStrategy: NativeWebSearchStrategy?
    var manualStrategy: NativeWebSearchStrategy?
    var probeStates: [String: ModelCapabilityProbeState]
    var lastProbedAt: Date?
    /// 第 111 条：高级设置"联网"是"手动指定"时，用户在对话设置里直接选的格式（不探测；nil = 按内置表）。
    var forcedStrategy: NativeWebSearchStrategy?

    init(
        selectionMode: NativeWebSearchSelectionMode = .automatic,
        detectedStrategy: NativeWebSearchStrategy? = nil,
        manualStrategy: NativeWebSearchStrategy? = nil,
        probeStates: [String: ModelCapabilityProbeState] = [:],
        lastProbedAt: Date? = nil,
        forcedStrategy: NativeWebSearchStrategy? = nil
    ) {
        self.selectionMode = selectionMode
        self.detectedStrategy = detectedStrategy
        self.manualStrategy = manualStrategy
        self.probeStates = probeStates
        self.lastProbedAt = lastProbedAt
        self.forcedStrategy = forcedStrategy
    }

    var selectedStrategy: NativeWebSearchStrategy? {
        selectionMode == .manual ? manualStrategy : detectedStrategy
    }

    var selectedState: ModelCapabilityProbeState {
        guard let selectedStrategy else {
            return .unknown
        }
        return probeStates[selectedStrategy.rawValue]
            ?? (selectionMode == .manual ? .accepted : .unknown)
    }

    func state(_ strategy: NativeWebSearchStrategy) -> ModelCapabilityProbeState {
        probeStates[strategy.rawValue] ?? .unknown
    }
}

struct NativeWebSearchModelRecord: Codable, Equatable, Sendable {
    var formats: [String: NativeWebSearchFormatRecord]

    init(formats: [String: NativeWebSearchFormatRecord] = [:]) {
        self.formats = formats
    }
}

struct NativeWebSearchKey: Hashable, Sendable {
    let configID: UUID
    let baseURL: String
    let model: String

    var storageKey: String {
        "\(configID.uuidString)::\(NativeWebSearchCatalog.normalizedBaseURL(baseURL))::\(model.trimmingCharacters(in: .whitespacesAndNewlines))"
    }
}

enum ParameterProbeHistoryOutcome: String, Codable, Sendable {
    case succeeded
    case failed
}

struct ParameterProbeHistoryEntry: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let timestamp: Date
    let configurationID: UUID
    let providerName: String
    let baseURL: String
    let protocolMode: APIProtocolMode
    let model: String
    let outcome: ParameterProbeHistoryOutcome
    let stage: String
    let httpStatusCode: Int?
    let detail: String

    init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        configurationID: UUID,
        providerName: String,
        baseURL: String,
        protocolMode: APIProtocolMode,
        model: String,
        outcome: ParameterProbeHistoryOutcome,
        stage: String,
        httpStatusCode: Int? = nil,
        detail: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.configurationID = configurationID
        self.providerName = providerName
        self.baseURL = baseURL
        self.protocolMode = protocolMode
        self.model = model
        self.outcome = outcome
        self.stage = stage
        self.httpStatusCode = httpStatusCode
        self.detail = detail
    }
}

/// 单个供应商模型的能力切片。文件仓库按模型独立保存，加载时再合并为运行时能力表。
struct ModelParameterSupportSlice: Codable, Equatable, Sendable {
    var parameterTable: [String: [String: ParameterCapability]]
    var featureTable: [String: ModelFeatureCapability]
    var nativeWebSearchTable: [String: NativeWebSearchModelRecord]
    var probeHistory: [ParameterProbeHistoryEntry]

    init(
        parameterTable: [String: [String: ParameterCapability]] = [:],
        featureTable: [String: ModelFeatureCapability] = [:],
        nativeWebSearchTable: [String: NativeWebSearchModelRecord] = [:],
        probeHistory: [ParameterProbeHistoryEntry] = []
    ) {
        self.parameterTable = parameterTable
        self.featureTable = featureTable
        self.nativeWebSearchTable = nativeWebSearchTable
        self.probeHistory = probeHistory
    }

    var isEmpty: Bool {
        parameterTable.isEmpty
            && featureTable.isEmpty
            && nativeWebSearchTable.isEmpty
            && probeHistory.isEmpty
    }
}

/// 全量参数能力表：storageKey -> (参数 rawValue -> 能力)。独立持久化，不进 AppSettings。
struct ModelParameterSupport: Equatable, Sendable {
    private var table: [String: [String: ParameterCapability]]
    private var featureTable: [String: ModelFeatureCapability]
    private var nativeWebSearchTable: [String: NativeWebSearchModelRecord]
    private var parameterProbeHistory: [ParameterProbeHistoryEntry]

    init() {
        table = [:]
        featureTable = [:]
        nativeWebSearchTable = [:]
        parameterProbeHistory = []
    }

    var probeHistory: [ParameterProbeHistoryEntry] {
        parameterProbeHistory
    }

    mutating func recordProbeHistory(_ entry: ParameterProbeHistoryEntry) {
        // 第 171 条：发布版不存探测历史。第 260 条（11-24）起两版都没有"探测历史"页；开发版照存，探测没成功时生成参数页那行提示用它。
        guard !AppEdition.isRelease else { return }
        parameterProbeHistory.insert(entry, at: 0)
        if parameterProbeHistory.count > 100 {
            parameterProbeHistory.removeLast(parameterProbeHistory.count - 100)
        }
    }

    func storageSlice(configID: UUID, model: String) -> ModelParameterSupportSlice {
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = configID.uuidString + "::"
        let suffix = "::" + trimmedModel
        let belongsToModel: (String) -> Bool = { storageKey in
            storageKey.hasPrefix(prefix) && storageKey.hasSuffix(suffix)
        }

        return ModelParameterSupportSlice(
            parameterTable: table.filter { belongsToModel($0.key) },
            featureTable: featureTable.filter { belongsToModel($0.key) },
            nativeWebSearchTable: nativeWebSearchTable.filter { belongsToModel($0.key) },
            probeHistory: parameterProbeHistory.filter {
                $0.configurationID == configID
                    && $0.model.trimmingCharacters(in: .whitespacesAndNewlines) == trimmedModel
            }
        )
    }

    mutating func mergeStorageSlice(
        _ slice: ModelParameterSupportSlice,
        configID: UUID,
        model: String
    ) {
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = configID.uuidString + "::"
        let suffix = "::" + trimmedModel
        let belongsToModel: (String) -> Bool = { storageKey in
            storageKey.hasPrefix(prefix) && storageKey.hasSuffix(suffix)
        }

        for (storageKey, value) in slice.parameterTable where belongsToModel(storageKey) {
            table[storageKey] = value
        }
        for (storageKey, value) in slice.featureTable where belongsToModel(storageKey) {
            featureTable[storageKey] = value
        }
        for (storageKey, value) in slice.nativeWebSearchTable where belongsToModel(storageKey) {
            nativeWebSearchTable[storageKey] = value
        }

        var knownHistoryIDs = Set(parameterProbeHistory.map(\.id))
        parameterProbeHistory.append(contentsOf: slice.probeHistory.filter {
            $0.configurationID == configID
                && $0.model.trimmingCharacters(in: .whitespacesAndNewlines) == trimmedModel
                && knownHistoryIDs.insert($0.id).inserted
        })
        parameterProbeHistory.sort { $0.timestamp > $1.timestamp }
        if parameterProbeHistory.count > 100 {
            parameterProbeHistory.removeLast(parameterProbeHistory.count - 100)
        }
    }

    func capability(_ key: ModelKey, _ parameter: ModelParameter) -> ParameterCapability {
        table[key.storageKey]?[parameter.rawValue] ?? ParameterCapability()
    }

    func featureCapability(_ key: ModelKey) -> ModelFeatureCapability {
        featureTable[key.storageKey] ?? ModelFeatureCapability()
    }

    func nativeWebSearchRecord(
        configID: UUID,
        baseURL: String,
        model: String,
        protocolMode: APIProtocolMode
    ) -> NativeWebSearchFormatRecord {
        let key = NativeWebSearchKey(configID: configID, baseURL: baseURL, model: model)
        return nativeWebSearchTable[key.storageKey]?.formats[protocolMode.rawValue]
            ?? NativeWebSearchFormatRecord()
    }

    func needsFeatureProbe(_ key: ModelKey) -> Bool {
        let feature = featureCapability(key)
        guard key.protocolMode == .responses
                || key.protocolMode == .chatCompletions
                || key.protocolMode == .anthropicMessages
                || key.protocolMode == .geminiGenerateContent
                || key.protocolMode.isDashScopeNativeChat else {
            return false
        }
        guard capability(key, .reasoningEffort).override != .off else {
            return false
        }
        if let reasoningProbeCompleted = feature.reasoningProbeCompleted {
            return !reasoningProbeCompleted
        }
        return feature.reasoningRequestStrategy == nil
            && feature.reasoningDisabledRequestStrategy == nil
            && feature.reasoningEffortLevels.isEmpty
            && feature.reasoningStrategyProbeStates.isEmpty
    }

    func hasCompletedProbeAttempt(_ key: ModelKey) -> Bool {
        let feature = featureCapability(key)
        guard feature.lastProbedAt != nil else {
            return false
        }

        let reasoningCapability = capability(key, .reasoningEffort)
        if ModelParameter.reasoningEffort.isApplicable(to: key.protocolMode),
           reasoningCapability.override != .off {
            if feature.reasoningProbeCompleted == false {
                return false
            }
            if feature.reasoningProbeCompleted == nil,
               feature.reasoningRequestStrategy == nil,
               feature.reasoningDisabledRequestStrategy == nil,
               feature.reasoningEffortLevels.isEmpty,
               feature.reasoningStrategyProbeStates.isEmpty {
                return false
            }
        }

        // 旧版本只要请求结束就写入 lastProbedAt，即使 415/422 或网络错误
        // 令部分参数仍为 unknown。完成态必须同时确认所有仍启用的普通参数已有结论；
        // 这样旧版被冻结的部分结果也会在下次调度时自动补测。
        return !ModelParameter.allCases.contains { parameter in
            guard parameter != .reasoningEffort,
                  parameter.isApplicable(to: key.protocolMode) else {
                return false
            }
            let capability = capability(key, parameter)
            return capability.override != .off && capability.probe == .unknown
        }
    }

    mutating func recordProbeAttempt(_ key: ModelKey, at date: Date = Date()) {
        var feature = featureTable[key.storageKey] ?? ModelFeatureCapability()
        feature.lastProbedAt = date
        featureTable[key.storageKey] = feature
    }

    func needsImageInputProbe(_ key: ModelKey) -> Bool {
        featureCapability(key).imageInput == .unknown
    }

    /// 该 (配置 + 请求格式 + 模型) 是否已经探测过（任一参数有结论）。
    func hasProbed(_ key: ModelKey) -> Bool {
        guard let entry = table[key.storageKey] else { return false }
        return entry.values.contains { $0.probe != .unknown }
    }

    mutating func recordProbe(
        _ state: ParameterProbeState,
        _ key: ModelKey,
        _ parameter: ModelParameter,
        snippet: String? = nil,
        at date: Date = Date()
    ) {
        var entry = table[key.storageKey] ?? [:]
        var cap = entry[parameter.rawValue] ?? ParameterCapability()
        cap.probe = state
        cap.lastProbedAt = date
        if let snippet { cap.lastErrorSnippet = snippet }
        entry[parameter.rawValue] = cap
        table[key.storageKey] = entry
    }

    mutating func setOverride(_ override: ParameterOverride, _ key: ModelKey, _ parameter: ModelParameter) {
        var entry = table[key.storageKey] ?? [:]
        var cap = entry[parameter.rawValue] ?? ParameterCapability()
        cap.override = override
        entry[parameter.rawValue] = cap
        table[key.storageKey] = entry
    }

    mutating func recordFeatureProbe(
        imageInput: ModelCapabilityProbeState? = nil,
        reasoningRequestStrategy: ReasoningRequestStrategy? = nil,
        reasoningDisabledRequestStrategy: ReasoningRequestStrategy? = nil,
        reasoningStrategyProbeStates: [ReasoningRequestStrategy: [ReasoningEffort: ModelCapabilityProbeState]] = [:],
        reasoningEffortLevels: [ReasoningEffort: ModelCapabilityProbeState] = [:],
        reasoningProbeCompleted: Bool? = nil,
        markAttemptComplete: Bool = true,
        _ key: ModelKey,
        at date: Date = Date()
    ) {
        var feature = featureTable[key.storageKey] ?? ModelFeatureCapability()
        if let imageInput {
            feature.imageInput = imageInput
        }
        let hasReasoningProbeSnapshot = !reasoningStrategyProbeStates.isEmpty
            || !reasoningEffortLevels.isEmpty
        if hasReasoningProbeSnapshot {
            feature.reasoningRequestStrategy = reasoningRequestStrategy
            feature.reasoningDisabledRequestStrategy = reasoningDisabledRequestStrategy
            feature.reasoningStrategyProbeStates = reasoningStrategyProbeStates.reduce(into: [:]) { result, item in
                result[item.key.rawValue] = item.value.reduce(into: [:]) { states, state in
                    states[state.key.rawValue] = state.value
                }
            }
            feature.reasoningEffortLevels = reasoningEffortLevels.reduce(into: [:]) { result, item in
                result[item.key.rawValue] = item.value
            }
        } else if let reasoningRequestStrategy {
            feature.reasoningRequestStrategy = reasoningRequestStrategy
        }
        if !hasReasoningProbeSnapshot, let reasoningDisabledRequestStrategy {
            feature.reasoningDisabledRequestStrategy = reasoningDisabledRequestStrategy
        }
        if let reasoningProbeCompleted {
            feature.reasoningProbeCompleted = reasoningProbeCompleted
        }
        if markAttemptComplete {
            feature.lastProbedAt = date
        }
        featureTable[key.storageKey] = feature
    }

    mutating func recordDetectedNativeWebSearch(
        strategy: NativeWebSearchStrategy?,
        probeStates: [NativeWebSearchStrategy: ModelCapabilityProbeState],
        markAttemptComplete: Bool = true,
        configID: UUID,
        baseURL: String,
        model: String,
        protocolMode: APIProtocolMode,
        at date: Date = Date()
    ) {
        let key = NativeWebSearchKey(configID: configID, baseURL: baseURL, model: model)
        var modelRecord = nativeWebSearchTable[key.storageKey] ?? NativeWebSearchModelRecord()
        var formatRecord = modelRecord.formats[protocolMode.rawValue] ?? NativeWebSearchFormatRecord()
        formatRecord.selectionMode = .automatic
        if let strategy {
            formatRecord.detectedStrategy = strategy
        } else if markAttemptComplete {
            formatRecord.detectedStrategy = nil
        }
        let encodedStates = probeStates.reduce(into: [:]) { result, item in
            result[item.key.rawValue] = item.value
        }
        if markAttemptComplete {
            formatRecord.probeStates = encodedStates
            formatRecord.lastProbedAt = date
        } else {
            formatRecord.probeStates.merge(encodedStates) { _, latest in latest }
        }
        modelRecord.formats[protocolMode.rawValue] = formatRecord
        nativeWebSearchTable[key.storageKey] = modelRecord
    }

    mutating func selectManualNativeWebSearch(
        strategy: NativeWebSearchStrategy,
        configID: UUID,
        baseURL: String,
        model: String,
        protocolMode: APIProtocolMode
    ) {
        let key = NativeWebSearchKey(configID: configID, baseURL: baseURL, model: model)
        var modelRecord = nativeWebSearchTable[key.storageKey] ?? NativeWebSearchModelRecord()
        var formatRecord = modelRecord.formats[protocolMode.rawValue] ?? NativeWebSearchFormatRecord()
        formatRecord.selectionMode = .manual
        formatRecord.manualStrategy = strategy
        modelRecord.formats[protocolMode.rawValue] = formatRecord
        nativeWebSearchTable[key.storageKey] = modelRecord
    }

    mutating func useAutomaticNativeWebSearch(
        configID: UUID,
        baseURL: String,
        model: String,
        protocolMode: APIProtocolMode
    ) {
        let key = NativeWebSearchKey(configID: configID, baseURL: baseURL, model: model)
        var modelRecord = nativeWebSearchTable[key.storageKey] ?? NativeWebSearchModelRecord()
        var formatRecord = modelRecord.formats[protocolMode.rawValue] ?? NativeWebSearchFormatRecord()
        formatRecord.selectionMode = .automatic
        modelRecord.formats[protocolMode.rawValue] = formatRecord
        nativeWebSearchTable[key.storageKey] = modelRecord
    }

    mutating func setForcedNativeWebSearch(
        strategy: NativeWebSearchStrategy?,
        configID: UUID,
        baseURL: String,
        model: String,
        protocolMode: APIProtocolMode
    ) {
        let key = NativeWebSearchKey(configID: configID, baseURL: baseURL, model: model)
        var modelRecord = nativeWebSearchTable[key.storageKey] ?? NativeWebSearchModelRecord()
        var formatRecord = modelRecord.formats[protocolMode.rawValue] ?? NativeWebSearchFormatRecord()
        formatRecord.forcedStrategy = strategy
        modelRecord.formats[protocolMode.rawValue] = formatRecord
        nativeWebSearchTable[key.storageKey] = modelRecord
    }

    /// 清掉探测结果；"手动指定"里用户自己选的格式留着（第 111 条）。
    mutating func resetNativeWebSearch(configID: UUID, baseURL: String, model: String) {
        let key = NativeWebSearchKey(configID: configID, baseURL: baseURL, model: model)
        guard let record = nativeWebSearchTable[key.storageKey] else {
            return
        }
        let kept = record.formats.compactMapValues { format -> NativeWebSearchFormatRecord? in
            format.forcedStrategy.map { NativeWebSearchFormatRecord(forcedStrategy: $0) }
        }
        nativeWebSearchTable[key.storageKey] = kept.isEmpty ? nil : NativeWebSearchModelRecord(formats: kept)
    }

    mutating func setManualImageInput(_ supported: Bool?, _ key: ModelKey) {
        var feature = featureTable[key.storageKey] ?? ModelFeatureCapability()
        feature.manualImageInput = supported
        featureTable[key.storageKey] = feature
    }

    mutating func setForcedReasoningSwitch(_ strategy: ReasoningRequestStrategy?, _ key: ModelKey) {
        var feature = featureTable[key.storageKey] ?? ModelFeatureCapability()
        feature.forcedReasoningSwitch = strategy
        featureTable[key.storageKey] = feature
    }

    mutating func removeModel(_ key: ModelKey) {
        table[key.storageKey] = nil
        featureTable[key.storageKey] = nil
        let webKey = NativeWebSearchKey(configID: key.configID, baseURL: key.baseURL, model: key.model)
        nativeWebSearchTable[webKey.storageKey] = nil
    }

    mutating func resetProbe(_ key: ModelKey) -> [String] {
        resetProbe(storageKey: key.storageKey)
        return [key.storageKey]
    }

    mutating func resetParameterProbe(_ key: ModelKey) -> [String] {
        resetParameterProbe(storageKey: key.storageKey)
        return [key.storageKey]
    }

    mutating func resetProbe(configID: UUID, model: String) -> [String] {
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let scopedPrefix = configID.uuidString + "::"
        let matchedKeys = Set(table.keys).union(featureTable.keys).filter { storageKey in
            storageKey.hasPrefix(scopedPrefix) && storageKey.hasSuffix("::" + trimmedModel)
        }

        for storageKey in matchedKeys {
            resetProbe(storageKey: storageKey)
        }

        return Array(matchedKeys)
    }

    mutating func resetParameterProbe(configID: UUID, model: String) -> [String] {
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let scopedPrefix = configID.uuidString + "::"
        let matchedKeys = Set(table.keys).union(featureTable.keys).filter { storageKey in
            storageKey.hasPrefix(scopedPrefix) && storageKey.hasSuffix("::" + trimmedModel)
        }

        for storageKey in matchedKeys {
            resetParameterProbe(storageKey: storageKey)
        }
        return Array(matchedKeys)
    }

    mutating func resetImageInputProbe(_ key: ModelKey) {
        var feature = featureTable[key.storageKey] ?? ModelFeatureCapability()
        feature.imageInput = .unknown
        feature.lastProbedAt = nil
        featureTable[key.storageKey] = feature
    }

    mutating func removeModel(configID: UUID, model: String) {
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let scopedPrefix = configID.uuidString + "::"
        table = table.filter { storageKey, _ in
            !(storageKey.hasPrefix(scopedPrefix) && storageKey.hasSuffix("::" + trimmedModel))
        }
        featureTable = featureTable.filter { storageKey, _ in
            !(storageKey.hasPrefix(scopedPrefix) && storageKey.hasSuffix("::" + trimmedModel))
        }
        let prefix = configID.uuidString + "::"
        nativeWebSearchTable = nativeWebSearchTable.filter { storageKey, _ in
            !(storageKey.hasPrefix(prefix) && storageKey.hasSuffix("::" + trimmedModel))
        }
        parameterProbeHistory.removeAll {
            $0.configurationID == configID
                && $0.model.trimmingCharacters(in: .whitespacesAndNewlines) == trimmedModel
        }
    }

    mutating func removeConfig(_ configID: UUID) {
        let prefix = configID.uuidString + "::"
        table = table.filter { !$0.key.hasPrefix(prefix) }
        featureTable = featureTable.filter { !$0.key.hasPrefix(prefix) }
        nativeWebSearchTable = nativeWebSearchTable.filter { !$0.key.hasPrefix(prefix) }
        parameterProbeHistory.removeAll { $0.configurationID == configID }
    }

    private mutating func resetProbe(storageKey: String) {
        resetParameterProbe(storageKey: storageKey)

        if let existing = featureTable[storageKey] {
            var fresh = ModelFeatureCapability()
            fresh.manualImageInput = existing.manualImageInput
            fresh.forcedReasoningSwitch = existing.forcedReasoningSwitch
            featureTable[storageKey] = fresh
        }
    }

    private mutating func resetParameterProbe(storageKey: String) {
        if var entry = table[storageKey] {
            for rawParameter in entry.keys {
                guard var capability = entry[rawParameter] else {
                    continue
                }
                capability.probe = .unknown
                capability.lastProbedAt = nil
                capability.lastErrorSnippet = nil
                entry[rawParameter] = capability
            }

            table[storageKey] = entry
        }

        if var feature = featureTable[storageKey] {
            feature.reasoningRequestStrategy = nil
            feature.reasoningDisabledRequestStrategy = nil
            feature.reasoningStrategyProbeStates = [:]
            feature.reasoningEffortLevels = [:]
            feature.reasoningProbeCompleted = nil
            feature.lastProbedAt = nil
            featureTable[storageKey] = feature
        }
    }

}
