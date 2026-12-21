import Foundation

/// 第 329 条（2.0 子代理，第 254 条第五稿，12-13 用户定）：主 AI 用 `delegate_tasks` 派出去的子代理。
/// 每个子代理是一段藏起来的对话（`ChatSession.subagent` 不为 nil），复用普通对话的出字、工具、存档和聊天页；
/// 侧边栏、搜旧对话、跨对话文件夹都不列它，文件夹和主对话共用一个（`ConversationFiles.folderAlias`）。
enum SubagentStatus: String, Codable, Hashable, Sendable {
    /// 派了，前面 5 个还没干完，排着。
    case queued
    case running
    /// 干完交回了。
    case done
    /// 出错停了（错误原文在 `SubagentInfo.errorText`）。
    case failed
    /// 用户停的（单独停这一个，或主对话点了停止）。
    case stopped

    var isFinished: Bool { self == .done || self == .failed || self == .stopped }

    var title: String {
        switch self {
        case .queued: return "排队中"
        case .running: return "干活中"
        case .done: return "已完成"
        case .failed: return "出错了"
        case .stopped: return "已停止"
        }
    }
}

/// 子代理按需给的工具（派活时主 AI 填 `tools`，不填就都给）。文件、查记录、读长期记忆、代码执行、问主 AI 一直给。
enum SubagentToolTier: String, Codable, CaseIterable, Hashable, Sendable {
    case browser
    case conversationSearch = "conversation_search"
    case reminders
    case ssh
}

/// 设置 → Agent 模式 → 子代理：子代理能用哪些模型（12-13 用户："默认只能和当前调用的模型一致 可以选择 同分组（同供应商）也可以选择不限制"）。
enum SubagentModelPolicy: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case mainModelOnly
    case sameConfiguration
    case unrestricted

    var id: String { rawValue }

    var title: String {
        switch self {
        case .mainModelOnly: return "只用主 AI 的模型"
        case .sameConfiguration: return "同一个配置里的模型"
        case .unrestricted: return "不限"
        }
    }

    var note: String {
        switch self {
        case .mainModelOnly: return "子代理和主 AI 用同一个配置、同一个模型。"
        case .sameConfiguration: return "主 AI 可以在主对话这个配置的模型里给子代理挑一个。"
        case .unrestricted: return "主 AI 可以在你所有的配置、模型里给子代理挑。"
        }
    }
}

struct SubagentInfo: Codable, Hashable, Sendable {
    var parentSessionID: UUID
    /// 派它的那次 `delegate_tasks` 调用；同一次调用重试时按它认出已经派过的子代理，接着做没做完的（第 329 条"继续"）。
    var delegateCallID: String
    /// 主对话里第几个子代理（从 1 数，不归零），给模型看的编号是 `sa_<index>`。
    var index: Int
    var title: String
    var brief: String
    /// 按需给的那几样；空 = 全给。
    var toolTiers: [SubagentToolTier]
    /// true：第一条消息前带上主对话的全部上下文；false（默认）：只有任务说明。
    var fullContext: Bool
    var status: SubagentStatus
    /// 最后交回的回答（结束时记一份，主 AI 拿的轻量结果从这里截）。
    var resultText: String?
    var errorText: String?
    /// 交回以后主 AI 关掉了，或者 5 分钟没用 App 自动关了；关了就不能再发消息。
    var closed: Bool
    /// 自动关是不是 App 关的（告诉模型"自动关掉了，要的话重新派"）。
    var autoClosed: Bool
    var lastActivityAt: Date
    /// 子代理第一次用 SSH 时要主 AI 审核，一个对话只审一次（12-13 用户："一个对话审核一次就行"）。
    var sshReviewed: Bool
    /// 第 337 条（12-14 用户："子代理可以这样 可以做完一个汇报一个 也可以完成了一起汇报 叫主代理决定就行"）：派活时主 AI 选的。
    /// true：这个做完就交回；false（默认）：同一次派的全部结束再一起交回。
    var reportEach: Bool
    /// 第 337 条：要交回给主 AI 的第几次结果（每结束一次、要交回就 +1）；`reportDeliveredSeq` 是已经交到第几次。
    /// 旧数据（第 337 条以前，结果当场随工具结果交回）两个都是 0：没有要交的。
    var reportSeq: Int
    var reportDeliveredSeq: Int
    /// 这次结束不单独开一轮交回（用户停的、App 关掉时停的）：跟着下一次汇报或用户下一句话一起给主 AI。
    var reportQuiet: Bool
    /// 这次是派活时那一轮、主 AI 选了"一起报"：同一次派的都结束了才交。
    var reportWaitsForBatch: Bool

    init(
        parentSessionID: UUID,
        delegateCallID: String,
        index: Int,
        title: String,
        brief: String,
        toolTiers: [SubagentToolTier] = [],
        fullContext: Bool = false,
        status: SubagentStatus = .queued,
        resultText: String? = nil,
        errorText: String? = nil,
        closed: Bool = false,
        autoClosed: Bool = false,
        lastActivityAt: Date = Date(),
        sshReviewed: Bool = false,
        reportEach: Bool = false
    ) {
        self.parentSessionID = parentSessionID
        self.delegateCallID = delegateCallID
        self.index = index
        self.title = title
        self.brief = brief
        self.toolTiers = toolTiers
        self.fullContext = fullContext
        self.status = status
        self.resultText = resultText
        self.errorText = errorText
        self.closed = closed
        self.autoClosed = autoClosed
        self.lastActivityAt = lastActivityAt
        self.sshReviewed = sshReviewed
        self.reportEach = reportEach
        self.reportSeq = 0
        self.reportDeliveredSeq = 0
        self.reportQuiet = false
        self.reportWaitsForBatch = false
    }

    var shortID: String { "sa_\(index)" }

    /// 第 337 条：有一次结束还没交给主 AI。
    var hasPendingReport: Bool { reportSeq > reportDeliveredSeq }

    /// 空 = 全给。
    func allows(_ tier: SubagentToolTier) -> Bool {
        toolTiers.isEmpty || toolTiers.contains(tier)
    }

    enum CodingKeys: String, CodingKey {
        case parentSessionID, delegateCallID, index, title, brief, toolTiers, fullContext, status
        case resultText, errorText, closed, autoClosed, lastActivityAt, sshReviewed
        case reportEach, reportSeq, reportDeliveredSeq, reportQuiet, reportWaitsForBatch
    }

    // 以后加字段照旧 decodeIfPresent，旧版本存的照样读得进来。
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        parentSessionID = try container.decode(UUID.self, forKey: .parentSessionID)
        delegateCallID = try container.decodeIfPresent(String.self, forKey: .delegateCallID) ?? ""
        index = try container.decodeIfPresent(Int.self, forKey: .index) ?? 0
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        brief = try container.decodeIfPresent(String.self, forKey: .brief) ?? ""
        toolTiers = (try? container.decodeIfPresent([SubagentToolTier].self, forKey: .toolTiers)) ?? []
        fullContext = try container.decodeIfPresent(Bool.self, forKey: .fullContext) ?? false
        status = (try? container.decodeIfPresent(SubagentStatus.self, forKey: .status)) ?? .stopped
        resultText = try container.decodeIfPresent(String.self, forKey: .resultText)
        errorText = try container.decodeIfPresent(String.self, forKey: .errorText)
        closed = try container.decodeIfPresent(Bool.self, forKey: .closed) ?? false
        autoClosed = try container.decodeIfPresent(Bool.self, forKey: .autoClosed) ?? false
        lastActivityAt = try container.decodeIfPresent(Date.self, forKey: .lastActivityAt) ?? Date.distantPast
        sshReviewed = try container.decodeIfPresent(Bool.self, forKey: .sshReviewed) ?? false
        reportEach = try container.decodeIfPresent(Bool.self, forKey: .reportEach) ?? false
        reportSeq = try container.decodeIfPresent(Int.self, forKey: .reportSeq) ?? 0
        reportDeliveredSeq = try container.decodeIfPresent(Int.self, forKey: .reportDeliveredSeq) ?? 0
        reportQuiet = try container.decodeIfPresent(Bool.self, forKey: .reportQuiet) ?? false
        reportWaitsForBatch = try container.decodeIfPresent(Bool.self, forKey: .reportWaitsForBatch) ?? false
    }
}

/// 第 337 条（12-14 用户："这个最终汇报应该出现在主代理的轻量和全量上下文里 但是不用给用户显示"）：交给主 AI 的子代理汇报，
/// 挂在主对话的一条用户消息上。两种：
/// - 单独一条（`appendix == nil`）：主 AI 闲着时 App 自动发的，消息正文就是给主 AI 看的汇报；聊天里只显示一行小字（12-14 用户定）。
/// - 跟着用户的话（`appendix` 有字）：用户停的、App 关掉时停的这些不单独开一轮，等用户下一句话一起交；正文还是用户的话，
///   给模型时在前面加上 `appendix`（`ModelHistoryMessagePolicy`），界面不显示。
struct SubagentReportNote: Codable, Hashable, Sendable {
    struct Item: Codable, Hashable, Sendable {
        var subagentSessionID: UUID
        var shortID: String
        var title: String
        var status: SubagentStatus
        /// 交的是这个子代理的第几次结果（`SubagentInfo.reportSeq`）：被杀以后重开，看这里认出交过了。
        var seq: Int
    }

    var items: [Item]
    var appendix: String?

    var isReportOnly: Bool { appendix == nil }

    /// 聊天里那一行小字。
    var lineText: String {
        let names = items.map(\.title).filter { !$0.isEmpty }
        let joined = names.prefix(3).joined(separator: "、") + (names.count > 3 ? " 等 \(names.count) 个" : "")
        return joined.isEmpty ? "子代理交回了结果" : "子代理交回了结果：\(joined)"
    }
}
