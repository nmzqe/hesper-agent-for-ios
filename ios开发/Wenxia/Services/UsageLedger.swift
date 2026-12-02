import Foundation

/// 哪种请求花的用量（问题清单第 56 条）。
enum UsageRequestKind: String, CaseIterable, Sendable {
    case answer
    case tool
    case compaction
    case title
    case memory
    case other

    var title: String {
        switch self {
        case .answer: return "回答"
        case .tool: return "调工具"
        case .compaction: return "压缩上下文"
        case .title: return "起标题"
        case .memory: return "整理记忆"
        case .other: return "其他"
        }
    }
}

/// 用量账本的一行：一次请求模型，接口返回的数。
struct UsageRecord: Sendable, Equatable {
    var createdAt: Date
    var sessionID: UUID?
    var providerName: String
    var model: String
    var kind: UsageRequestKind
    var inputTokens: Int?
    var outputTokens: Int?
    var reasoningTokens: Int?
    var cachedInputTokens: Int?
}

/// 账本加起来的一组数：输入、输出、其中的思考。
protocol UsageTokenCounts {
    var inputTokens: Int { get }
    var outputTokens: Int { get }
    var reasoningTokens: Int { get }
}

extension UsageTokenCounts {
    /// 输出：各家的输出一般已经含思考，不算思考时从里面减掉，算上时不重复加。
    func output(includingReasoning: Bool) -> Int {
        includingReasoning ? outputTokens : max(0, outputTokens - reasoningTokens)
    }

    /// 总数：输入 + 输出。
    func total(includingReasoning: Bool) -> Int {
        inputTokens + output(includingReasoning: includingReasoning)
    }
}

/// 账本按 服务商 + 模型 + 种类 + 对话 加起来的一组。
struct UsageGroup: UsageTokenCounts, Sendable, Equatable {
    var providerName: String
    var model: String
    var kind: UsageRequestKind
    var sessionID: UUID?
    var requestCount: Int
    var inputTokens: Int
    var outputTokens: Int
    var reasoningTokens: Int
    var cachedInputTokens: Int
}

/// 一个对话的缓存命中（第 216 条，11-26 用户："放到对话框的上下文里面吧 显示缓存命中率 然后没有对应的字段显示 “-”"）。
/// 只算回答和调工具的请求（带着整段对话的那些；起标题、压缩、整理记忆不算）。命中率 = 命中缓存的输入 ÷ 输入。
/// 11-27 用户："缓存命中只显示这个累积的 而且不要说累积 就说 缓存命中率"：去掉"最近一次"，只留这个对话合计的。
struct UsageCacheHits: Sendable, Equatable {
    /// 这个对话合计：给了缓存数的那些请求加起来算；一次都没给就是 nil。
    var total: Double?

    /// 上下文弹出框里写的：没有就是"-"。
    static func text(_ rate: Double?) -> String {
        guard let rate else { return "-" }
        return "\(Int((min(1, max(0, rate)) * 100).rounded()))%"
    }
}

/// 明细里的一行对应账本里的哪些记录（第 132 条：左滑只删它在这段时间的记录）。
enum UsageMatch: Sendable, Equatable {
    case model(provider: String, model: String)
    /// nil = 不属于对话的请求。
    case session(UUID?)
    case kind(UsageRequestKind)
}

/// 账本按本地时间的"哪天几点"加起来的一格（第 65 条：用量统计页的图都从这里算）。
struct UsageHourBucket: UsageTokenCounts, Sendable, Equatable {
    /// 这一钟点在本地时间的开头。
    var start: Date
    var requestCount: Int
    var inputTokens: Int
    var outputTokens: Int
    var reasoningTokens: Int
}

/// 用量账本（问题清单第 56 条，2026-10-22 用户定）：每次请求模型记一行，只记接口真给了的数，
/// 没给的不记（"统计不到的不用管了"）；删对话不删这里；压缩判断不读这里。
enum UsageLedger {
    /// 发请求的地方说明这次是哪个对话、哪种请求；不说的按结果算（有工具调用 = 调工具，没有 = 回答）。
    struct Context: Sendable {
        var sessionID: UUID?
        var kind: UsageRequestKind?
    }

    @TaskLocal static var context: Context?

    static func record(
        _ usage: ClientTokenUsage?,
        configuration: APIConfiguration,
        sessionID: UUID?,
        kind: UsageRequestKind,
        at date: Date = Date(),
        database: ConversationDatabase = .shared
    ) {
        guard let record = makeRecord(usage, configuration: configuration, sessionID: sessionID, kind: kind, at: date) else {
            return
        }
        database.appendUsage(record)
    }

    static func makeRecord(
        _ usage: ClientTokenUsage?,
        configuration: APIConfiguration,
        sessionID: UUID?,
        kind: UsageRequestKind,
        at date: Date = Date()
    ) -> UsageRecord? {
        guard let usage, usage.hasCounts else { return nil }
        return UsageRecord(
            createdAt: date,
            sessionID: sessionID,
            providerName: configuration.name,
            model: configuration.model,
            kind: kind,
            inputTokens: usage.inputTokenCount,
            outputTokens: usage.outputTokenCount,
            reasoningTokens: usage.reasoningTokenCount,
            cachedInputTokens: usage.cachedInputTokenCount
        )
    }

    /// 请求结束时（`send` 拿到结果、流式读完）记一行，顺手拿真实输入校准这个模型的粗算。
    static func finishRequest(
        usage: ClientTokenUsage?,
        hadToolCalls: Bool,
        configuration: APIConfiguration,
        sessionID: UUID?,
        estimatedInputTokens: Double?
    ) {
        let context = Self.context
        record(
            usage,
            configuration: configuration,
            sessionID: context?.sessionID ?? sessionID,
            kind: context?.kind ?? (hadToolCalls ? .tool : .answer)
        )
        if let estimatedInputTokens, let real = usage?.inputTokenCount {
            ContextTokenEstimator.calibrate(configuration: configuration, rawEstimate: estimatedInputTokens, realInput: real)
        }
    }
}

extension UsageLedger {
    /// 流式读完以后记账：粗算整个请求要扫一遍全文，放到后台做，不在主线程上卡收尾那一下。
    static func finishStreamInBackground(
        usage: ClientTokenUsage?,
        hadToolCalls: Bool,
        configuration: APIConfiguration,
        sessionID: UUID?,
        request: ChatRequest,
        modelContext: ModelContext?,
        tools: [ToolDefinition]
    ) {
        guard usage?.hasCounts == true else { return }
        let context = Self.context
        Task.detached(priority: .utility) {
            let estimate = ContextTokenEstimator.rawRequestEstimate(request: request, modelContext: modelContext, tools: tools)
            Self.$context.withValue(context) {
                finishRequest(
                    usage: usage,
                    hadToolCalls: hadToolCalls,
                    configuration: configuration,
                    sessionID: sessionID,
                    estimatedInputTokens: estimate
                )
            }
        }
    }
}

/// 粗算 token（第 55 条，10-22 用户定换算：1 token ≈ 1.3 个汉字 ≈ 3 个英文字符；其他文字按 2 个字符）。
/// 每个模型再拿接口返回的真实输入校准：真实数 ÷ 同一份内容的粗算，慢慢跟上，以后粗算都乘它。
enum ContextTokenEstimator {
    static let cjkTokensPerCharacter = 1 / 1.3
    static let asciiTokensPerCharacter = 1.0 / 3
    static let otherTokensPerCharacter = 1.0 / 2
    private static let calibrationKey = "contextTokenCalibration.v1"
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cachedRatios: [String: Double]?

    /// 不校准的粗算。
    static func rawTokens(_ text: String) -> Double {
        var cjk = 0
        var ascii = 0
        var other = 0
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0..<0x80:
                ascii += 1
            case 0x3000...0x303F, 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF,
                 0xAC00...0xD7AF, 0xF900...0xFAFF, 0xFF00...0xFFEF, 0x20000...0x2FA1F:
                cjk += 1
            default:
                other += 1
            }
        }
        return Double(cjk) * cjkTokensPerCharacter
            + Double(ascii) * asciiTokensPerCharacter
            + Double(other) * otherTokensPerCharacter
    }

    /// 校准过的粗算（这个模型还没校准过就用默认换算）。
    static func tokens(_ text: String, configuration: APIConfiguration?) -> Int {
        let ratio = configuration.map(ratio(for:)) ?? 1
        return Int((rawTokens(text) * ratio).rounded(.up))
    }

    /// 第 148 条：选了本机估算的模型不用校准比例——比例是拿服务商报的数算出来的，报得不对的中转站会把它带歪。
    static func ratio(for configuration: APIConfiguration) -> Double {
        guard configuration.contextTokenSource == .server else { return 1 }
        lock.lock()
        defer { lock.unlock() }
        return loadRatiosLocked()[key(configuration)] ?? 1
    }

    /// 一次真实输入来了：和这次请求内容的粗算比一比，记下这个模型的比例（新的占三成，慢慢跟上）。
    /// 内容太少的不算（误差大）。
    static func calibrate(configuration: APIConfiguration, rawEstimate: Double, realInput: Int) {
        guard configuration.contextTokenSource == .server, rawEstimate >= 500, realInput > 0 else { return }
        let observed = min(3, max(0.3, Double(realInput) / rawEstimate))
        lock.lock()
        defer { lock.unlock() }
        var ratios = loadRatiosLocked()
        let key = key(configuration)
        ratios[key] = ratios[key].map { $0 * 0.7 + observed * 0.3 } ?? observed
        cachedRatios = ratios
        UserDefaults.standard.set(ratios, forKey: calibrationKey)
    }

    /// 一次请求大概多少 token（粗算、不校准，给校准用）：系统提示、压缩摘要、历史、这一回答里的几批工具、
    /// 这次的话、工具说明。用服务端上下文链或带附件的不算——真实数里有粗算看不见的东西。
    static func rawRequestEstimate(request: ChatRequest, modelContext: ModelContext?, tools: [ToolDefinition]) -> Double? {
        guard request.attachments.isEmpty else { return nil }
        var parts: [String] = [request.prompt]
        if let context = modelContext {
            guard context.responsesContextChain == nil, !context.shouldUsePreviousResponseID,
                  !context.recentMessages.contains(where: { !$0.attachments.isEmpty }) else {
                return nil
            }
            parts.append(context.systemInstruction)
            parts.append(context.compactSummary ?? "")
            parts.append(context.compactReferenceDirectory ?? "")
            parts += context.recentMessages.map(\.text)
        }
        for round in request.previousToolRounds + [ToolRound(
            assistantText: request.toolAssistantText,
            assistantReasoningText: "",
            toolCalls: request.toolCalls,
            toolResults: request.toolResults
        )] {
            parts.append(round.assistantText)
            parts += round.toolCalls.map { $0.name + $0.argumentsJSON }
            parts += round.toolResults.map(\.content)
        }
        if let data = try? JSONEncoder().encode(tools.map { [$0.name, $0.description] }),
           let text = String(data: data, encoding: .utf8) {
            parts.append(text)
            parts += tools.compactMap { tool in
                (try? JSONEncoder().encode(tool.parameters)).flatMap { String(data: $0, encoding: .utf8) }
            }
        }
        return parts.reduce(0) { $0 + rawTokens($1) }
    }

    private static func key(_ configuration: APIConfiguration) -> String {
        NativeWebSearchCatalog.normalizedBaseURL(configuration.baseURL) + "|" + configuration.model.lowercased()
    }

    private static func loadRatiosLocked() -> [String: Double] {
        if let cachedRatios { return cachedRatios }
        let stored = UserDefaults.standard.dictionary(forKey: calibrationKey) as? [String: Double] ?? [:]
        cachedRatios = stored
        return stored
    }
}
