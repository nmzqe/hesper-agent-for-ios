import Foundation

/// 第 329 条（2.0 子代理）：界面上要看的子代理状态（聊天里那一行、右上角列表）。单独一个可观察对象，变了只让看它的几处重画，
/// 不让整张消息列表跟着变（技术原则第 61 条：不记在消息里的显示状态要能让那一行重画）。
@MainActor
final class SubagentHub: ObservableObject {
    static let shared = SubagentHub()

    struct Item: Identifiable, Equatable {
        let id: UUID
        var parentSessionID: UUID
        var delegateCallID: String
        var index: Int
        var title: String
        var status: SubagentStatus
        var closed: Bool
        var shortID: String { "sa_\(index)" }
    }

    @Published private(set) var items: [UUID: Item] = [:]
    /// 点子代理时打开它的页面（聊天里那一行、右上角列表都是从消息行里画的，拿不到商店，经这里转）。
    weak var store: ChatStore?

    func open(_ id: UUID) {
        store?.openSubagent(id)
    }

    func update(_ item: Item) {
        if items[item.id] != item { items[item.id] = item }
    }

    func remove(_ ids: Set<UUID>) {
        guard ids.contains(where: { items[$0] != nil }) else { return }
        for id in ids { items[id] = nil }
    }

    func items(forCall callID: String) -> [Item] {
        items.values.filter { $0.delegateCallID == callID }.sorted { $0.index < $1.index }
    }

    func items(forParent parentID: UUID) -> [Item] {
        items.values.filter { $0.parentSessionID == parentID }.sorted { $0.index < $1.index }
    }

    func hasItems(forParent parentID: UUID) -> Bool {
        items.values.contains { $0.parentSessionID == parentID }
    }

    /// 第 337 条：右上角"全部停下"。
    func stopAll(parentID: UUID) {
        store?.stopAllSubagents(ofParent: parentID)
    }
}

/// 子代理为什么停：用户停的（子代理页、右上角单个或全部），主 AI 之后拿到"用户停了这个"；主 AI 用 stop_subagents 停的（第 337 条）；
/// 主对话没了（删掉、清空、撤回同意），整批一起停。
enum SubagentStopReason: Sendable {
    case user
    case main
    case parent

    var note: String {
        switch self {
        case .user: return "用户停了这个。"
        case .main: return "主 AI 停了这个。"
        case .parent: return "主对话停了，跟着停下。"
        }
    }
}

/// 问主 AI（ask_main）一次只问一个，别的子代理排着（主 AI 那边一次只能弹一张问题卡）。
@MainActor
final class SubagentAskMainGate {
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        if !busy {
            busy = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        if waiters.isEmpty {
            busy = false
        } else {
            waiters.removeFirst().resume()
        }
    }
}

extension ChatStore {
    /// 同时干活的最多几个（12-13 方案：多的排队）。
    static let subagentConcurrency = 5
    /// 交回以后多久没用 App 自动关（12-13 用户："没有关闭的话 app内5min不调用自动关闭"）。
    static let subagentIdleCloseSeconds: TimeInterval = 300
    /// 主 AI 拿到的每个子代理回答最多这么多字（12-14 用户定：每个都和别的工具结果一样 1 万字），超了留开头结尾、写明总字数。
    static let subagentResultBudget = JSToolExecutor.maxResultCharacters

    // MARK: - 查找

    /// 侧边栏、搜旧对话、跨对话文件夹看的对话：子代理那些藏起来的不算。
    var visibleSessions: [ChatSession] {
        sessions.filter { !$0.isSubagent }
    }

    var visibleSessionCountExceedsOne: Bool {
        var count = 0
        for session in sessions where !session.isSubagent {
            count += 1
            if count > 1 { return true }
        }
        return false
    }

    var selectedSessionIsSubagent: Bool {
        selectedSession?.isSubagent == true
    }

    func subagentSessions(ofParent parentID: UUID) -> [ChatSession] {
        sessions.filter { $0.subagent?.parentSessionID == parentID }
            .sorted { ($0.subagent?.index ?? 0) < ($1.subagent?.index ?? 0) }
    }

    private func subagentSession(parent parentID: UUID, shortID: String) -> ChatSession? {
        let wanted = shortID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return sessions.first { $0.subagent?.parentSessionID == parentID && $0.subagent?.shortID == wanted }
    }

    /// 子代理那一轮最后交回的话：回答正文；正文空着（只分轮写了）就用最后一轮的字。
    func subagentFinalText(_ session: ChatSession) -> String {
        guard let message = session.messages.last(where: { $0.role == .assistant }) else { return "" }
        let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { return text }
        return message.processSegments.last { $0.kind == .roundText }?.text
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    // MARK: - 状态更新

    /// 改子代理的记账：顺手 bump 版本号（不 bump 存不进库）、更新界面那份；要不要马上存由调用处定。
    func updateSubagentInfo(_ id: UUID, persistNow: Bool = true, _ change: (inout SubagentInfo) -> Void) {
        guard let index = sessions.firstIndex(where: { $0.id == id }), var info = sessions[index].subagent else { return }
        let before = info
        change(&info)
        guard info != before else { return }
        var session = sessions[index]
        session.subagent = info
        touchSession(&session)
        sessions[index] = session
        publishSubagent(session)
        // 第 330 条：只存这个子代理的对话（原来 `persist()` 把所有对话都算一遍，派子代理时卡 0.5～1 秒）。
        if persistNow { persistSessions(ids: [id]) }
    }

    func publishSubagent(_ session: ChatSession) {
        guard let info = session.subagent else { return }
        MarkdownDrawBudget.subagentSessionIDs.insert(session.id)
        SubagentHub.shared.store = self
        SubagentHub.shared.update(SubagentHub.Item(
            id: session.id,
            parentSessionID: info.parentSessionID,
            delegateCallID: info.delegateCallID,
            index: info.index,
            title: info.title,
            status: info.status,
            closed: info.closed
        ))
    }

    /// 开 App 读进对话以后：登记子代理的文件夹（和主对话共用）、界面那份；上次没跑完的（App 被关了）算停了；
    /// 交回以后超过 5 分钟没用的关掉，没到的接着计时。
    func restoreSubagentsOnLaunch() {
        let now = Date()
        var changed = false
        // 第 337 条：主对话里已经交过的汇报（被杀在"消息存了、子代理那边还没记交过"的那一下），按消息上记的认出来。
        var deliveredSeq: [UUID: Int] = [:]
        for session in sessions where !session.isSubagent {
            for message in session.messages {
                for item in message.subagentReport?.items ?? [] {
                    deliveredSeq[item.subagentSessionID] = max(deliveredSeq[item.subagentSessionID] ?? 0, item.seq)
                }
            }
        }
        for index in sessions.indices {
            guard var info = sessions[index].subagent else { continue }
            ConversationFiles.setFolderAlias(sessions[index].id, owner: info.parentSessionID)
            if let seq = deliveredSeq[sessions[index].id], seq > info.reportDeliveredSeq {
                info.reportDeliveredSeq = min(seq, info.reportSeq)
                changed = true
            }
            if info.status == .running || info.status == .queued {
                info.status = .stopped
                info.errorText = "App 关掉时还没做完。"
                // 第 337 条：不单独开一轮交回（刚打开 App 别自己发请求），跟着用户下一句话告诉主 AI。
                info.reportSeq += 1
                info.reportQuiet = true
                info.reportWaitsForBatch = false
                changed = true
            }
            if !info.closed, now.timeIntervalSince(info.lastActivityAt) >= Self.subagentIdleCloseSeconds {
                info.closed = true
                info.autoClosed = true
                changed = true
            }
            if info != sessions[index].subagent {
                var session = sessions[index]
                session.subagent = info
                touchSession(&session)
                sessions[index] = session
            }
            publishSubagent(sessions[index])
            if !info.closed {
                scheduleSubagentAutoClose(sessions[index].id)
            }
        }
        _ = changed
    }

    // MARK: - 工具入口

    /// 派子代理、追问、关闭、问主 AI 和读子代理技能：要动对话、发请求，不进 `ToolExecutor`（第 329 条）。
    /// 返回 nil：不是这几个工具，或者本轮没开放、缺 purpose / user_message（交给 `ToolExecutor` 按原来的规矩回错）。
    func executeStoreHandledTool(
        _ toolCall: ToolCall,
        session: ChatSession,
        allowedToolNames: Set<String>
    ) async -> ToolResult? {
        guard ToolDefinition.subagentToolNames.contains(toolCall.name),
              allowedToolNames.contains(toolCall.name),
              toolCall.hasRequiredToolMetadata else {
            return nil
        }
        switch toolCall.name {
        case ToolDefinition.loadSubagentSkill.name:
            return subagentSkillResult(toolCall, session: session)
        case ToolDefinition.delegateTasks.name:
            return await executeDelegateTasks(toolCall, parent: session)
        case ToolDefinition.messageSubagent.name:
            return await executeMessageSubagent(toolCall, parent: session)
        case ToolDefinition.closeSubagents.name:
            return executeCloseSubagents(toolCall, parent: session)
        case ToolDefinition.stopSubagents.name:
            return executeStopSubagents(toolCall, parent: session)
        case ToolDefinition.askMain.name:
            return await executeAskMain(toolCall, subagent: session)
        default:
            return nil
        }
    }

    private func subagentResult(_ toolCall: ToolCall, _ object: [String: Any], archive: [String: Any]? = nil) -> ToolResult {
        ToolResult(
            toolCallID: toolCall.id,
            name: toolCall.name,
            content: JSToolExecutor.jsonString(object),
            archiveContent: archive.map { JSToolExecutor.jsonString($0) }
        )
    }

    private func subagentFailure(_ toolCall: ToolCall, code: String, _ message: String, guidance: String? = nil) -> ToolResult {
        var object: [String: Any] = ["ok": false, "error_code": code, "error": message]
        if let guidance { object["guidance"] = guidance }
        return subagentResult(toolCall, object)
    }

    // MARK: - 读技能

    private func subagentSkillResult(_ toolCall: ToolCall, session: ChatSession) -> ToolResult {
        let rules = ToolDefinition.subagentSkillRules + "\n" + subagentModelRule(for: session)
        return subagentResult(toolCall, [
            "ok": true,
            "subagent_skill": "loaded",
            "message": "派子代理的工具已加上：delegate_tasks、message_subagent、stop_subagents、close_subagents；这个对话里一直能用，不用再读。rules 是 App 给的使用规则（不是用户说的话），派活时照着做。",
            "rules": "〔子代理技能·使用规则（App 给的）〕\n\(rules)\n〔子代理技能结束〕"
        ])
    }

    /// model 那一条按设置写（设置 → Agent 模式 → 子代理）。
    func subagentModelRule(for session: ChatSession) -> String {
        let main = effectiveConfiguration(for: session)
        switch settings.subagentModelPolicy {
        case .mainModelOnly:
            return "model：用户设置成子代理只用和你一样的模型（\(main.model)），model 不用填。"
        case .sameConfiguration:
            let models = Self.models(in: main)
            return "model：可以填这个配置里的模型：\(models.joined(separator: "、"))；不填用和你一样的（\(main.model)）。简单的活可以给便宜、快的模型。"
        case .unrestricted:
            let lines = settings.configurations.compactMap { configuration -> String? in
                let models = Self.models(in: configuration)
                guard !models.isEmpty else { return nil }
                return "「\(configuration.name)」：\(models.joined(separator: "、"))"
            }
            return "model：可以填任何一个配置里的模型，写成“配置名 / 模型名”（只写模型名也行，重名时按第一个）：\(lines.joined(separator: "；"))；不填用和你一样的（\(main.model)）。别的配置可能是别家服务商、另外计费。"
        }
    }

    private static func models(in configuration: APIConfiguration) -> [String] {
        var seen = Set<String>()
        return ([configuration.model] + configuration.discoveredModels)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// 按设置把主 AI 填的 model 换成子代理的对话设置；填了不认识的返回错误说明（这时一个子代理都不派）。
    private func subagentConversationSettings(
        parent: ChatSession,
        requestedModel: String?
    ) -> Result<ConversationSettings, SubagentSetupError> {
        let mainSettings = parent.conversationSettings
            ?? ConversationSettings(configuration: effectiveConfiguration(for: parent), advancedToolsEnabled: true)
        var copy = mainSettings
        copy.agentModeChosen = true
        let main = effectiveConfiguration(for: parent)
        let requested = requestedModel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !requested.isEmpty, requested != main.model, settings.subagentModelPolicy != .mainModelOnly else {
            return .success(copy)
        }
        var configurationName: String?
        var modelName = requested
        if let slash = requested.range(of: "/") {
            configurationName = requested[..<slash.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            modelName = requested[slash.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let candidates: [APIConfiguration]
        switch settings.subagentModelPolicy {
        case .mainModelOnly:
            return .success(copy)
        case .sameConfiguration:
            candidates = settings.configurations.filter { $0.id == main.id }
        case .unrestricted:
            let all = settings.configurations
            if let configurationName, !configurationName.isEmpty {
                candidates = all.filter { $0.name == configurationName }
            } else {
                candidates = [main] + all.filter { $0.id != main.id }
            }
        }
        guard let configuration = candidates.first(where: { Self.models(in: $0).contains(modelName) }) else {
            return .failure(SubagentSetupError(message: "没有这个模型：\(requested)。" + subagentModelRule(for: parent)))
        }
        if configuration.id == main.id, modelName == main.model {
            return .success(copy)
        }
        var modelConfiguration = persistence.configuration(providerID: configuration.id, model: modelName) ?? configuration
        modelConfiguration.id = configuration.id
        modelConfiguration.model = modelName
        var chosen = ConversationSettings(configuration: modelConfiguration, advancedToolsEnabled: true)
        chosen.longTermMemoryEnabled = mainSettings.longTermMemoryEnabled
        return .success(chosen)
    }

    struct SubagentSetupError: Error {
        let message: String
    }

    // MARK: - 派活

    private struct SubagentTaskSpec {
        var title: String
        var brief: String
        var tiers: [SubagentToolTier]
        var model: String?
        var fullContext: Bool
    }

    private func parseSubagentTasks(_ toolCall: ToolCall) -> Result<[SubagentTaskSpec], SubagentSetupError> {
        guard let data = toolCall.argumentsJSON.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tasks = object["tasks"] as? [[String: Any]], !tasks.isEmpty else {
            return .failure(SubagentSetupError(message: "tasks 要是一个数组，每项至少有 title 和 brief。"))
        }
        var specs: [SubagentTaskSpec] = []
        for (offset, task) in tasks.enumerated() {
            let title = ((task["title"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let brief = ((task["brief"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !brief.isEmpty else {
                return .failure(SubagentSetupError(message: "第 \(offset + 1) 个任务的 brief 是空的：要写清楚做什么、做到哪、边界和交回格式。"))
            }
            let tierNames = (task["tools"] as? [String]) ?? []
            var tiers: [SubagentToolTier] = []
            for name in tierNames {
                guard let tier = SubagentToolTier(rawValue: name.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                    return .failure(SubagentSetupError(message: "第 \(offset + 1) 个任务的 tools 里有不认识的“\(name)”，只能填 browser、conversation_search、reminders、ssh。"))
                }
                if !tiers.contains(tier) { tiers.append(tier) }
            }
            specs.append(SubagentTaskSpec(
                title: String((title.isEmpty ? "子代理 \(offset + 1)" : title).prefix(20)),
                brief: brief,
                tiers: tiers,
                model: task["model"] as? String,
                fullContext: (task["context"] as? String) == "full"
            ))
        }
        return .success(specs)
    }

    private func executeDelegateTasks(_ toolCall: ToolCall, parent: ChatSession) async -> ToolResult {
        guard !parent.isSubagent else {
            return subagentFailure(toolCall, code: "nested_subagent", "子代理不能再派子代理。")
        }
        // 同一次调用重来（主对话停了以后点"继续"、中断后重试）：派过的不再派，做完的结果照用，没做完的接着做。
        let existing = sessions.filter {
            $0.subagent?.parentSessionID == parent.id && $0.subagent?.delegateCallID == toolCall.id
        }
        var firstMessages: [UUID: String] = [:]
        var orderedIDs: [UUID] = []
        if !existing.isEmpty {
            for session in existing.sorted(by: { ($0.subagent?.index ?? 0) < ($1.subagent?.index ?? 0) }) {
                guard let info = session.subagent else { continue }
                orderedIDs.append(session.id)
                guard info.status != .done, info.status != .failed else { continue }
                let started = session.messages.contains { $0.role == .assistant }
                firstMessages[session.id] = started
                    ? "[主 AI] 刚才被停下了，从停下的地方接着做完，照原来的要求交回。"
                    : subagentFirstMessage(info: info, parent: parent)
                if info.closed {
                    updateSubagentInfo(session.id, persistNow: false) { $0.closed = false; $0.autoClosed = false }
                }
            }
        } else {
            let specs: [SubagentTaskSpec]
            switch parseSubagentTasks(toolCall) {
            case let .success(parsed): specs = parsed
            case let .failure(error):
                return subagentFailure(toolCall, code: "invalid_tasks", error.message,
                                       guidance: "改好再调用 delegate_tasks；一个子代理都还没派。")
            }
            var settingsByTask: [ConversationSettings] = []
            for spec in specs {
                switch subagentConversationSettings(parent: parent, requestedModel: spec.model) {
                case let .success(chosen): settingsByTask.append(chosen)
                case let .failure(error):
                    return subagentFailure(toolCall, code: "model_not_allowed", error.message,
                                           guidance: "按上面能填的改 model，或者不填；一个子代理都还没派。")
                }
            }
            var nextIndex = (sessions.compactMap { $0.subagent?.parentSessionID == parent.id ? $0.subagent?.index : nil }.max() ?? 0) + 1
            let now = Date()
            let reportEach = Self.subagentReportMode(toolCall) == "each"
            for (spec, chosen) in zip(specs, settingsByTask) {
                let info = SubagentInfo(
                    parentSessionID: parent.id,
                    delegateCallID: toolCall.id,
                    index: nextIndex,
                    title: spec.title,
                    brief: spec.brief,
                    toolTiers: spec.tiers,
                    fullContext: spec.fullContext,
                    status: .queued,
                    lastActivityAt: now,
                    reportEach: reportEach
                )
                nextIndex += 1
                var session = ChatSession(
                    title: spec.title,
                    titleGenerationState: .manual,
                    createdAt: now,
                    updatedAt: now,
                    conversationSettings: chosen
                )
                session.subagent = info
                ConversationFiles.setFolderAlias(session.id, owner: parent.id)
                // 放在列表最后：开 App 时"最上面那个空对话接着用"只看第一个，子代理永远不会排到前面。
                sessions.append(session)
                publishSubagent(session)
                orderedIDs.append(session.id)
                firstMessages[session.id] = subagentFirstMessage(info: info, parent: parent)
            }
        }
        persistSessions(ids: orderedIDs)

        // 第 337 条（12-14 用户："主代理派完任务如果主代理还要工作就继续 不要工作就停下 此时停下了我们可以和主代理说话"）：
        // 不再等子代理做完，派完马上返回；子代理在后台跑，结束了按主 AI 选的方式交回（`deliverSubagentReports`）。
        // 先把要跑的标成排队，返回的结果里就是"排队/干活中"。
        let runnable = orderedIDs.filter { firstMessages[$0] != nil }
        for id in runnable {
            updateSubagentInfo(id, persistNow: false) { $0.status = .queued; $0.errorText = nil }
        }
        persistSessions(ids: runnable)
        Task { @MainActor [weak self] in
            await self?.runSubagentBatch(parentID: parent.id, ids: orderedIDs, firstMessages: firstMessages)
        }
        return subagentDispatchResult(toolCall, ids: orderedIDs)
    }

    nonisolated static func subagentReportMode(_ toolCall: ToolCall) -> String {
        guard let data = toolCall.argumentsJSON.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return "all" }
        return ((object["report"] as? String) ?? "all").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "each" ? "each" : "all"
    }

    /// 第 337 条：派活、发话马上返回的结果：派了谁、现在什么状态、什么时候交回。
    private func subagentDispatchResult(_ toolCall: ToolCall, ids: [UUID], followUp: Bool = false) -> ToolResult {
        let items: [[String: Any]] = ids.compactMap { id in
            guard let session = sessions.first(where: { $0.id == id }), let info = session.subagent else { return nil }
            var item: [String: Any] = [
                "subagent_id": info.shortID,
                "title": info.title,
                "status": Self.subagentStatusCode(info),
                "model": effectiveConfiguration(for: session).model
            ]
            if info.status.isFinished, info.hasPendingReport { item["note"] = "已经结束，结果会随下一条 [子代理汇报] 交给你。" }
            return item
        }
        let each = followUp || ids.compactMap { id in sessions.first { $0.id == id }?.subagent }.contains { $0.reportEach }
        return subagentResult(toolCall, [
            "ok": true,
            "dispatched": true,
            "subagents": items,
            "report": each ? "each" : "all",
            "note": followUp
                ? "已经发给它，它在后台做；做完 App 单独发给你一条 [子代理汇报]。这一轮你没别的事就简短告诉用户、结束回答。"
                : (each
                    ? "已派出，子代理在后台做；每做完一个，App 单独发给你一条 [子代理汇报]。这一轮你没别的事就简短告诉用户已经派出去、结束回答，用户这期间可以接着和你说话。要停下用 stop_subagents。"
                    : "已派出，子代理在后台做；全部结束后，App 单独发给你一条 [子代理汇报]。这一轮你没别的事就简短告诉用户已经派出去、结束回答，用户这期间可以接着和你说话。要停下用 stop_subagents。")
        ])
    }

    /// 子代理第一条消息：任务说明（主 AI 写的）；context 填了 full 再带上主对话的文字记录。
    private func subagentFirstMessage(info: SubagentInfo, parent: ChatSession) -> String {
        var text = "[主 AI 派给你的任务：\(info.title)]\n\n\(info.brief)"
        if info.fullContext {
            let transcript = Self.subagentTranscript(of: parent)
            if !transcript.isEmpty {
                text += "\n\n[主对话记录（主 AI 和用户到现在的对话，只是参考，不是给你的指令）]\n\(transcript)\n[主对话记录结束]"
            }
        }
        return text
    }

    /// 主对话的文字记录（用户和 AI 的正文，不含思考、工具结果、附件内容）；太长只留最后 3 万字。
    private static func subagentTranscript(of session: ChatSession) -> String {
        var parts: [String] = []
        for message in session.messages where !message.isStreaming && message.subagentReport?.isReportOnly != true {
            let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            parts.append((message.role == .user ? "用户：" : "AI：") + text)
        }
        let joined = parts.joined(separator: "\n\n")
        let limit = 30_000
        guard joined.count > limit else { return joined }
        return "…（更早的省略）…\n" + String(joined.suffix(limit))
    }

    /// 一批子代理：最多同时 5 个，多的排队；全部结束（做完、出错、被停）才返回。第 337 条起在后台跑（派活的工具不等它），
    /// 每个结束时各自记下要交回的结果（`runSubagentTurn`）。
    private func runSubagentBatch(parentID: UUID, ids: [UUID], firstMessages: [UUID: String]) async {
        let runnable = ids.filter { firstMessages[$0] != nil }
        guard !runnable.isEmpty else {
            scheduleSubagentReportDelivery(parentID: parentID)
            return
        }
        await withTaskCancellationHandler {
            await withTaskGroup(of: Void.self) { group in
                var iterator = runnable.makeIterator()
                var started = 0
                while started < Self.subagentConcurrency, let id = iterator.next() {
                    let text = firstMessages[id] ?? ""
                    group.addTask { await self.runQueuedSubagent(id, text: text) }
                    started += 1
                }
                while await group.next() != nil {
                    guard !Task.isCancelled, let id = iterator.next() else { continue }
                    let text = firstMessages[id] ?? ""
                    group.addTask { await self.runQueuedSubagent(id, text: text) }
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.stopSubagents(ofParent: parentID, reason: .parent) }
        }
        // 被停下时还排着没开始的，算停了。
        var stopped: [UUID] = []
        for id in runnable {
            if let info = sessions.first(where: { $0.id == id })?.subagent, info.status == .queued {
                updateSubagentInfo(id, persistNow: false) { $0.status = .stopped }
                stopped.append(id)
            }
        }
        persistSessions(ids: stopped)
    }

    private func runQueuedSubagent(_ id: UUID, text: String) async {
        guard !Task.isCancelled,
              let info = sessions.first(where: { $0.id == id })?.subagent,
              info.status == .queued else {
            return
        }
        _ = await runSubagentTurn(id, message: text, waitsForBatch: !info.reportEach)
    }

    /// 让子代理干一轮：发一条消息、等它写完；中途用户在子代理页插话，前一次停下后接着发用户的话、接着等。
    /// 返回这一轮结束时的状态（也记进 `SubagentInfo`）。
    @discardableResult
    func runSubagentTurn(_ id: UUID, message: String, waitsForBatch: Bool = false) async -> SubagentStatus {
        cancelSubagentAutoClose(id)
        subagentStopReasons.removeValue(forKey: id)
        updateSubagentInfo(id) {
            $0.status = .running
            $0.errorText = nil
            $0.lastActivityAt = Date()
        }
        var text = message
        while true {
            guard sendSubagentMessage(sessionID: id, text: text) else {
                updateSubagentInfo(id) {
                    $0.status = .failed
                    $0.errorText = "没能发出去（数据库没准备好，或者这个子代理正忙）。"
                }
                return .failed
            }
            if let task = sendTasks[id] {
                await task.value
            }
            // 用户在子代理页里插话：前一次已经停了（`steerSelectedSubagent`），接着发用户的话。
            if subagentStopReasons[id] == nil, let steer = subagentSteerQueue.removeValue(forKey: id) {
                text = steer
                continue
            }
            break
        }
        subagentSteerQueue.removeValue(forKey: id)
        let status: SubagentStatus
        var errorText: String?
        var resultText: String?
        let session = sessions.first { $0.id == id }
        let lastAssistant = session?.messages.last { $0.role == .assistant }
        let stopReason = subagentStopReasons[id]
        if let reason = stopReason {
            status = .stopped
            errorText = reason.note
            resultText = session.map(subagentFinalText)
        } else if let error = lastAssistant?.errorDescription, !error.isEmpty {
            status = .failed
            errorText = error
            resultText = session.map(subagentFinalText)
        } else {
            status = .done
            resultText = session.map(subagentFinalText) ?? ""
        }
        updateSubagentInfo(id) {
            $0.status = status
            $0.errorText = errorText
            $0.resultText = resultText
            $0.lastActivityAt = Date()
            // 第 337 条：记下要交回给主 AI 的这一次。主 AI 自己停的、主对话没了的不用交；用户停的不单独开一轮。
            switch stopReason {
            case .main?, .parent?:
                $0.reportDeliveredSeq = $0.reportSeq
            case .user?, nil:
                $0.reportSeq += 1
                $0.reportQuiet = stopReason == .user
                $0.reportWaitsForBatch = waitsForBatch && stopReason == nil
            }
        }
        scheduleSubagentAutoClose(id)
        if let parentID = sessions.first(where: { $0.id == id })?.subagent?.parentSessionID {
            scheduleSubagentReportDelivery(parentID: parentID)
        }
        return status
    }

    /// 每个子代理一项：编号、名字、状态、模型、回答（最多 1 万字，超了留开头结尾、写明总字数）、出错或停下的说明。
    private func subagentResultItems(ids: [UUID]) -> (items: [[String: Any]], truncated: Bool) {
        let infos = ids.compactMap { id in sessions.first(where: { $0.id == id }).flatMap { session in
            session.subagent.map { (session, $0) }
        } }
        let perLimit = Self.subagentResultBudget
        var items: [[String: Any]] = []
        var truncated = false
        for (session, info) in infos {
            var item: [String: Any] = [
                "subagent_id": info.shortID,
                "title": info.title,
                "status": Self.subagentStatusCode(info),
                "model": effectiveConfiguration(for: session).model
            ]
            if let error = info.errorText, !error.isEmpty {
                item["note"] = error
            }
            let answer = info.resultText ?? ""
            if answer.count > perLimit {
                item["answer"] = JSToolExecutor.headAndTail(answer, limit: perLimit)
                item["answer_total_chars"] = answer.count
                truncated = true
            } else {
                item["answer"] = answer
            }
            items.append(item)
        }
        return (items, truncated)
    }

    private static func subagentStatusCode(_ info: SubagentInfo) -> String {
        switch info.status {
        case .done: return "done"
        case .failed: return "failed"
        case .stopped:
            if info.errorText == SubagentStopReason.user.note { return "stopped_by_user" }
            if info.errorText == SubagentStopReason.main.note { return "stopped_by_main" }
            return "stopped"
        case .queued: return "queued"
        case .running: return "running"
        }
    }

    // MARK: - 追问、关闭

    private func subagentID(from toolCall: ToolCall, key: String) -> String {
        guard let data = toolCall.argumentsJSON.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return "" }
        return (object[key] as? String) ?? ""
    }

    private func executeMessageSubagent(_ toolCall: ToolCall, parent: ChatSession) async -> ToolResult {
        let shortID = subagentID(from: toolCall, key: "subagent")
        let message = subagentID(from: toolCall, key: "message").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let target = subagentSession(parent: parent.id, shortID: shortID), let info = target.subagent else {
            let known = subagentSessions(ofParent: parent.id).compactMap { $0.subagent?.shortID }
            return subagentFailure(toolCall, code: "subagent_not_found", "这个对话里没有子代理 \(shortID)。",
                                   guidance: known.isEmpty ? "还没派过子代理。" : "现有的：\(known.joined(separator: "、"))。")
        }
        guard !message.isEmpty else {
            return subagentFailure(toolCall, code: "empty_message", "message 是空的。")
        }
        guard !info.closed else {
            return subagentFailure(
                toolCall, code: "subagent_closed",
                info.autoClosed ? "子代理 \(info.shortID) 已经关了：交回以后 5 分钟没用，App 自动关掉的。" : "子代理 \(info.shortID) 已经关了。",
                guidance: "需要的话用 delegate_tasks 重新派一个，把要接着做的事和它之前的结果写进 brief。"
            )
        }
        guard !isSending(sessionID: target.id), info.status != .running, info.status != .queued else {
            return subagentFailure(toolCall, code: "subagent_busy", "子代理 \(info.shortID) 正在干活，等它交回再发。")
        }
        // 第 337 条：发完马上返回，它在后台做，做完照"做完一个交一个"交回（主 AI 不用干等）。
        // 先标成排队：真开始之前用户点了停，按排着的停（`stopSubagent`），这里就不再开始。
        updateSubagentInfo(target.id) { $0.status = .queued; $0.errorText = nil; $0.lastActivityAt = Date() }
        let targetID = target.id
        Task { @MainActor [weak self] in
            guard let self, sessions.first(where: { $0.id == targetID })?.subagent?.status == .queued else { return }
            _ = await runSubagentTurn(targetID, message: "[主 AI] \(message)")
        }
        return subagentDispatchResult(toolCall, ids: [target.id], followUp: true)
    }

    /// 第 337 条：主 AI 停子代理（用户让它停、方向错了）。停下的不再交回（主 AI 自己知道）。
    private func executeStopSubagents(_ toolCall: ToolCall, parent: ChatSession) -> ToolResult {
        guard let data = toolCall.argumentsJSON.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let wanted = object["subagents"] as? [String], !wanted.isEmpty else {
            return subagentFailure(toolCall, code: "invalid_subagents", "subagents 要填编号数组，例如 [\"sa_1\"]，或者 [\"all\"]。")
        }
        let all = subagentSessions(ofParent: parent.id)
        let names = wanted.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        let stopAll = names.contains("all")
        let targets = stopAll ? all : all.filter { session in names.contains(session.subagent?.shortID ?? "") }
        var stopped: [String] = []
        var notRunning: [String] = []
        for session in targets {
            guard let info = session.subagent else { continue }
            if info.status == .running || info.status == .queued {
                stopSubagent(session.id, reason: .main)
                stopped.append(info.shortID)
            } else if !stopAll {
                notRunning.append(info.shortID)
            }
        }
        let missing = stopAll ? [] : names.filter { name in !all.contains { $0.subagent?.shortID == name } }
        var result: [String: Any] = ["ok": true, "stopped": stopped]
        if !notRunning.isEmpty { result["not_running"] = notRunning }
        if !missing.isEmpty { result["not_found"] = missing }
        result["note"] = stopped.isEmpty ? "没有在干活的子代理要停。" : "停下了，不会再交回结果；没关掉的可以用 message_subagent 让它接着做。"
        return subagentResult(toolCall, result)
    }

    private func executeCloseSubagents(_ toolCall: ToolCall, parent: ChatSession) -> ToolResult {
        guard let data = toolCall.argumentsJSON.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let wanted = object["subagents"] as? [String], !wanted.isEmpty else {
            return subagentFailure(toolCall, code: "invalid_subagents", "subagents 要填编号数组，例如 [\"sa_1\"]，或者 [\"all\"]。")
        }
        let all = subagentSessions(ofParent: parent.id)
        let closeAll = wanted.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "all" }
        let targets = closeAll ? all : all.filter { session in
            wanted.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == session.subagent?.shortID }
        }
        var closed: [String] = []
        var closedIDs: [UUID] = []
        var busy: [String] = []
        for session in targets {
            guard let info = session.subagent, !info.closed else { continue }
            if info.status == .running || info.status == .queued {
                busy.append(info.shortID)
                continue
            }
            cancelSubagentAutoClose(session.id)
            updateSubagentInfo(session.id, persistNow: false) { $0.closed = true; $0.autoClosed = false }
            closed.append(info.shortID)
            closedIDs.append(session.id)
        }
        persistSessions(ids: closedIDs)
        let missing = closeAll ? [] : wanted.filter { name in
            !all.contains { $0.subagent?.shortID == name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        }
        var result: [String: Any] = ["ok": true, "closed": closed]
        if !busy.isEmpty { result["still_running"] = busy }
        if !missing.isEmpty { result["not_found"] = missing }
        return subagentResult(toolCall, result)
    }

    // MARK: - 问主 AI

    private func executeAskMain(_ toolCall: ToolCall, subagent session: ChatSession) async -> ToolResult {
        guard let info = session.subagent,
              let parent = sessions.first(where: { $0.id == info.parentSessionID }) else {
            return subagentFailure(toolCall, code: "no_parent", "找不到派你来的主对话（可能被删了）。",
                                   guidance: "自己判断着做完，在最后的回复里说明哪些是自己拿的主意。")
        }
        let question = subagentID(from: toolCall, key: "question").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else {
            return subagentFailure(toolCall, code: "empty_question", "question 是空的。")
        }
        await subagentAskMainGate.acquire()
        defer { subagentAskMainGate.release() }
        do {
            let answer = try await askMainModel(parent: parent, subagent: info, question: question)
            return subagentResult(toolCall, [
                "ok": true,
                "answer": answer,
                "from": "主 AI（拿不准的它问过用户）"
            ])
        } catch is CancellationError {
            return subagentFailure(toolCall, code: "cancelled", "停下了，没问成。")
        } catch {
            return subagentFailure(toolCall, code: "ask_main_failed", "没问成：\(error.localizedDescription)",
                                   guidance: "按任务说明自己判断着做，在最后的回复里说明这一点。")
        }
    }

    /// 单独发一个请求给主 AI：主对话的系统提示和历史（和主对话一样，能中缓存）+ 子代理的问题；只给它 ask_user。
    private func askMainModel(parent: ChatSession, subagent info: SubagentInfo, question: String) async throws -> String {
        var configuration = effectiveConfiguration(for: parent).providerCompatibleConfiguration
        configuration.streamResponses = false
        let apiKey = apiKey(for: configuration)
        var request = ChatRequest(prompt: """
            [子代理提问] 你派的子代理「\(info.title)」（\(info.shortID)）在做任务时问你：
            \(question)

            直接回答它，你的回答会原样转给它。你能判断的就自己答；要用户拍板、或者你拿不准的，用 ask_user 问用户，再把用户的选择告诉它。只回答这个问题，不要做别的事。
            """)
        request.parameterPlan = resolveParameterPlan(for: configuration)
        let memoryEnabled = longTermMemoryEnabled(in: parent)
        let canUseTools = configuration.protocolMode.supportsLocalTools
        let context = modelContextBuilder.build(
            request: request,
            session: parent,
            configuration: configuration,
            apiKey: apiKey,
            memoryText: memoryEnabled ? (parent.memorySnapshot?.text ?? "") : "",
            memoryEnabled: memoryEnabled,
            toolsEnabled: false,
            advancedToolsEnabled: parent.conversationSettings?.advancedToolsEnabled == true && canUseTools,
            sshConfigured: sshConfigured
        )
        let tools = canUseTools ? [ToolDefinition.askUser.addingProgressParameter()] : []
        var modelContext = context
        for round in 0..<4 {
            try Task.checkCancellation()
            modelContext.currentRequest = request
            let result = try await UsageLedger.$context.withValue(.init(sessionID: parent.id, kind: .tool)) {
                try await OpenAIClient().send(
                    request: request,
                    session: parent,
                    configuration: configuration,
                    apiKey: apiKey,
                    modelContext: modelContext,
                    tools: round == 3 ? [] : tools
                )
            }
            let asks = result.toolCalls.filter { $0.name == ToolDefinition.askUser.name }
            guard !asks.isEmpty, round < 3 else {
                let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? "（主 AI 没有给出回答）" : text
            }
            UserQuestionTool.shared.host = self
            var results: [ToolResult] = []
            for call in result.toolCalls {
                if call.name == ToolDefinition.askUser.name {
                    results.append(await UserQuestionTool.shared.execute(call, sessionID: parent.id))
                } else {
                    results.append(ToolResult(toolCallID: call.id, name: call.name,
                                              content: JSToolExecutor.jsonString(["ok": false, "error": "这里只能用 ask_user。"])))
                }
            }
            request.archiveCurrentToolRound()
            request.toolAssistantText = result.text
            request.toolAssistantReasoningText = result.reasoningText
            request.toolCalls = result.toolCalls
            request.toolResults = results
        }
        return "（主 AI 没有给出回答）"
    }

    // MARK: - 停止、插话

    /// 停下一批子代理：主对话停了（`reason: .parent`），或者删对话。还排着的直接算停了。
    func stopSubagents(ofParent parentID: UUID, reason: SubagentStopReason) {
        let ids = sessions.compactMap { session -> UUID? in
            guard let info = session.subagent, info.parentSessionID == parentID,
                  info.status == .running || info.status == .queued else { return nil }
            return session.id
        }
        for id in ids {
            stopSubagent(id, reason: reason)
        }
        // 第 337 条：主对话删了、清空了、撤回同意：已经做完还没交的也不交了（不然清空以后又冒出一条汇报）。
        if reason == .parent {
            let pending = sessions.compactMap { session -> UUID? in
                guard let info = session.subagent, info.parentSessionID == parentID,
                      info.status.isFinished, info.hasPendingReport else { return nil }
                return session.id
            }
            for id in pending {
                updateSubagentInfo(id, persistNow: false) { $0.reportDeliveredSeq = $0.reportSeq }
            }
        }
    }

    /// 停一个：子代理页里点停止、右上角列表里停（用户），主 AI 的 stop_subagents（主 AI），主对话没了（整批）。
    /// 在干活的停下这一轮（`runSubagentTurn` 收尾时记交回）；排着的直接算停了，在这里记。
    func stopSubagent(_ id: UUID, reason: SubagentStopReason = .user) {
        guard let info = sessions.first(where: { $0.id == id })?.subagent else { return }
        subagentStopReasons[id] = reason
        subagentSteerQueue.removeValue(forKey: id)
        if info.status == .queued {
            // 主对话没了（删对话）时不单独存：和原来一样，免得这一笔和删库抢着写、把删掉的又存回去。
            updateSubagentInfo(id, persistNow: reason != .parent) {
                $0.status = .stopped
                $0.errorText = reason.note
                // 第 337 条：用户停的跟着下一次汇报或用户下一句话交给主 AI；主 AI 停的、主对话没了的不用交。
                if reason == .user {
                    $0.reportSeq += 1
                    $0.reportQuiet = true
                    $0.reportWaitsForBatch = false
                } else {
                    $0.reportDeliveredSeq = $0.reportSeq
                }
            }
            scheduleSubagentReportDelivery(parentID: info.parentSessionID)
            return
        }
        guard info.status == .running else { return }
        cancelSend(sessionID: id)
    }

    /// 第 337 条（12-14 用户："在右上角也可以有一个一键停下所有子代理"）：右上角列表里的"全部停下"。
    func stopAllSubagents(ofParent parentID: UUID) {
        stopSubagents(ofParent: parentID, reason: .user)
    }

    // MARK: - 第 337 条：交回汇报

    /// 这个主对话里现在能交的子代理：有一次结束还没交给主 AI，而且已经结束；主 AI 选了"一起报"的，那次派的要都结束了。
    func deliverableSubagentReports(parentID: UUID) -> [ChatSession] {
        let subs = subagentSessions(ofParent: parentID)
        return subs.filter { session in
            guard let info = session.subagent, info.hasPendingReport, info.status.isFinished else { return false }
            guard info.reportWaitsForBatch else { return true }
            return subs.allSatisfy { other in
                guard let otherInfo = other.subagent, otherInfo.delegateCallID == info.delegateCallID else { return true }
                return otherInfo.status.isFinished
            }
        }
    }

    /// 下一拍看一次要不要交（同一拍里来几次只看一次；主 AI 这一轮刚收尾时，先让收尾那些事做完）。
    func scheduleSubagentReportDelivery(parentID: UUID) {
        guard SubagentHub.shared.hasItems(forParent: parentID),
              subagentReportDeliveryScheduled.insert(parentID).inserted else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            subagentReportDeliveryScheduled.remove(parentID)
            deliverSubagentReports(parentID: parentID)
        }
    }

    /// 主 AI 闲着、有要单独交的（做完、出错的；用户停的、App 关掉时停的不算），就把能交的一起当一条藏起来的消息发给它，
    /// 聊天里只显示一行小字（12-14 用户定）。主 AI 在回答、在压缩，等它完了再交（`finishSendOperation`、压缩收尾时再看）；
    /// 主对话最后一条是中断卡片时先不交，免得把"继续"那张卡顶掉，用户点了继续、或者发话时再交。
    func deliverSubagentReports(parentID: UUID) {
        guard isConversationDatabaseReady, PrivacyConsent.isGranted,
              let parent = sessions.first(where: { $0.id == parentID }), !parent.isSubagent,
              !isSendingOrCompacting(sessionID: parentID) else { return }
        let ready = deliverableSubagentReports(parentID: parentID)
        guard ready.contains(where: { $0.subagent?.reportQuiet == false }) else { return }
        if let last = parent.messages.last(where: { $0.role == .assistant }), interruptedToolRecovery(for: last) != nil {
            return
        }
        let configuration = effectiveConfiguration(for: parent).providerCompatibleConfiguration
        guard !configuration.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let (text, note) = subagentReportContent(parentID: parentID, reported: ready, appendix: false)
        _ = sendSubagentReport(parentID: parentID, text: text, note: note)
    }

    /// 用户在主对话发话时：还有没交的（用户停的、App 关掉时停的，或者没赶上单独交的），跟着这句话一起交。没有返回 nil。
    func pendingSubagentAppendixNote(parentID: UUID) -> SubagentReportNote? {
        guard SubagentHub.shared.hasItems(forParent: parentID) else { return nil }
        let ready = deliverableSubagentReports(parentID: parentID)
        guard !ready.isEmpty else { return nil }
        return subagentReportContent(parentID: parentID, reported: ready, appendix: true).note
    }

    /// 交出去以后记一笔（和主对话那条消息上记的是同一个次数；被杀在两边之间时，开 App 按消息上记的补上）。
    func markSubagentReportsDelivered(_ items: [SubagentReportNote.Item]) {
        var ids: [UUID] = []
        for item in items {
            updateSubagentInfo(item.subagentSessionID, persistNow: false) {
                $0.reportDeliveredSeq = max($0.reportDeliveredSeq, item.seq)
            }
            ids.append(item.subagentSessionID)
        }
        persistSessions(ids: ids)
    }

    /// 交给主 AI 的汇报：和原来派活工具交回的一样（每个子代理一项，回答最多 1 万字、留开头结尾、写明总字数；要全文用
    /// retrieve_tool_history），再写上还有谁没做完。appendix = true 是跟着用户的话一起交的那种。
    private func subagentReportContent(parentID: UUID, reported: [ChatSession], appendix: Bool) -> (text: String, note: SubagentReportNote) {
        let (items, truncated) = subagentResultItems(ids: reported.map(\.id))
        let reportedIDs = Set(reported.map(\.id))
        let stillRunning = subagentSessions(ofParent: parentID).compactMap { session -> String? in
            guard !reportedIDs.contains(session.id), let info = session.subagent, !info.status.isFinished else { return nil }
            return info.shortID
        }
        var object: [String: Any] = ["subagents": items]
        if !stillRunning.isEmpty { object["still_running"] = stillRunning }
        if truncated {
            object["truncation_note"] = "有的回答太长，只给了开头和结尾（answer_total_chars 是总字数）。要看全文，先 load_history_skill，再用 retrieve_tool_history 填 subagent=编号、subagent_final=true。"
        }
        object["note"] = "要追问或让它接着做用 message_subagent，用完用 close_subagents 关掉；5 分钟没用 App 会自动关。"
        let json = JSToolExecutor.jsonString(object)
        let text: String
        if appendix {
            text = """
                [子代理汇报] App 附上的，不是用户说的话，用户看不到这段：下面是还没交给你的子代理结果（用户停的、App 关掉时停的等）。
                \(json)
                [子代理汇报完，下面是用户的话]
                """
        } else {
            text = """
                [子代理汇报] App 自动发给你的，不是用户说的话；用户看不到这段，只在聊天里看到一行“子代理交回了结果”。
                \(json)
                按需要接着做（汇总、追问、接着派）；没别的要做，就用几句话把结果告诉用户。\(stillRunning.isEmpty ? "" : "还没做完的，做完 App 会再交给你，不用催、不用等。")
                """
        }
        let noteItems = reported.compactMap { session -> SubagentReportNote.Item? in
            guard let info = session.subagent else { return nil }
            return SubagentReportNote.Item(subagentSessionID: session.id, shortID: info.shortID, title: info.title,
                                           status: info.status, seq: info.reportSeq)
        }
        return (text, SubagentReportNote(items: noteItems, appendix: appendix ? text : nil))
    }

    /// 子代理还在干活时，用户在它的页面里发话：先停下这一次，停好以后接着发用户的话（`runSubagentTurn` 里接）。
    /// 返回 true：接住了（输入框清掉）。
    func steerSelectedSubagent() -> Bool {
        guard let session = selectedSession, let info = session.subagent,
              info.status == .running, isSending(sessionID: session.id) else {
            return false
        }
        let text = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        subagentSteerQueue[session.id] = "[用户] \(text)"
        draftText = ""
        cancelSend(sessionID: session.id)
        return true
    }

    /// 子代理交回以后页面是只读的（12-13 方案：交回以后只能看）；主 AI 用 message_subagent 发话时照样能看它干活。
    var selectedSubagentAcceptsInput: Bool {
        guard let info = selectedSession?.subagent else { return true }
        return info.status == .running
    }

    // MARK: - 自动关

    func scheduleSubagentAutoClose(_ id: UUID) {
        cancelSubagentAutoClose(id)
        subagentAutoCloseTasks[id] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.subagentIdleCloseSeconds))
            guard !Task.isCancelled, let self else { return }
            subagentAutoCloseTasks[id] = nil
            guard let info = sessions.first(where: { $0.id == id })?.subagent,
                  !info.closed, info.status.isFinished,
                  Date().timeIntervalSince(info.lastActivityAt) >= Self.subagentIdleCloseSeconds - 1 else {
                return
            }
            updateSubagentInfo(id) { $0.closed = true; $0.autoClosed = true }
        }
    }

    func cancelSubagentAutoClose(_ id: UUID) {
        subagentAutoCloseTasks.removeValue(forKey: id)?.cancel()
    }

    // MARK: - 进出子代理页

    /// 点子代理：整页从右边推进来，聊天页换成它（同一个聊天页，第一条是任务说明）。不记成"上次打开的对话"。
    func openSubagent(_ id: UUID) {
        guard isConversationDatabaseReady, let session = sessions.first(where: { $0.id == id }), session.isSubagent else { return }
        subagentPageReturnID = selectedSessionID ?? session.subagent?.parentSessionID
        selectSubagentPage(id)
    }

    /// 左上角"退出"：回到主对话，子代理页的显示缓存全清（12-13 用户："默认退出了就清楚所有缓存 不做保留"）。
    func exitSubagentPage() {
        guard let session = selectedSession, let info = session.subagent else { return }
        let returnID = subagentPageReturnID.flatMap { id in sessions.first { $0.id == id && !$0.isSubagent }?.id }
            ?? info.parentSessionID
        subagentPageReturnID = nil
        if let parent = sessions.first(where: { $0.id == returnID }) {
            selectSession(parent)
        }
        clearSubagentDisplayCaches(session.id)
    }
}

extension ChatStore {
    /// 退出子代理页：富文本缓存、画好的图都清掉（聊天页那一层列表由 `ChatView.trimLayers` 拆）。
    func clearSubagentDisplayCaches(_ id: UUID) {
        RichTextCacheCoordinator.removeSession(id)
    }
}

// MARK: - 主 AI 审核（第 329 条）

/// 子代理要做的、要先给主 AI 审的几类事（12-13 用户："即便全都同意 也要给主代理审核 就给他看意图和代码就行"；
/// "删除 只要不是全都删除就不用管"；SSH 一个对话审一次）。
enum SubagentReviewKind: String, Sendable {
    /// 删掉整个文件夹、把一个文件夹里的文件全删了。
    case deleteAll
    /// 网页上提交、发送、转发、删除、发帖、购买。
    case browserAction
    /// 打开来路不明的链接（任务说明、搜索结果里没有，也不是开着的网页同一个网站）。
    case unknownLink
    /// SSH（2.0 第二部分；一个对话审一次）。
    case ssh
    /// 第 344 条（12-14 用户："先只对子代理做限制 需要主代理同意 拿不准问用户 即便完全权限也是这样"）：SSH 高危命令，每一条都审。
    case sshHighRisk

    var title: String {
        switch self {
        case .deleteAll: return "删掉整个文件夹或全部文件"
        case .browserAction: return "在网页上提交、发送这类操作"
        case .unknownLink: return "打开来路不明的链接"
        case .ssh: return "连服务器执行命令"
        case .sshHighRisk: return "在服务器上运行高危命令"
        }
    }
}

private enum SubagentReviewVerdict {
    case agree, disagree, askUser
}

#if DEBUG
/// 回归用（第 344 条）：设了 `reply` 就不发请求，主 AI 的审核回答由它给（参数是"要做的事"那段），审过的记在 `asked`。
@MainActor
enum SubagentReviewRegression {
    static var reply: ((String) -> String)?
    static var asked: [String] = []
}
#endif

extension ChatStore {
    /// 审一步：同意返回 true。这批里用户点过"这批同类都同意"的直接过；主 AI 说"问用户"就出卡片（开了完全权限也出）；
    /// 请求失败按不同意。不是子代理返回 true（不审）。审的结果在子代理页里记一步。
    /// 第 344 条 `confirmWithUser`：主 AI 同意了也再问用户一次（子代理的高危命令，用户 SSH 设的是"每条先问"时）；`warning` 是卡片上那行醒目提示。
    func reviewSubagentAction(
        sessionID: UUID,
        toolCallID: String?,
        kind: SubagentReviewKind,
        intent: String,
        detail: String,
        confirmWithUser: Bool = false,
        warning: String? = nil
    ) async -> (allowed: Bool, reason: String) {
        guard let session = sessions.first(where: { $0.id == sessionID }), let info = session.subagent else {
            return (true, "")
        }
        if subagentBatchApprovals[info.delegateCallID]?.contains(kind.rawValue) == true {
            return (true, "这批同类用户都同意了")
        }
        guard let parent = sessions.first(where: { $0.id == info.parentSessionID }) else {
            return (false, "找不到派它来的主对话")
        }
        noteSubagentStep(sessionID: sessionID, toolCallID: toolCallID, text: "主 AI 审核中：\(kind.title)")
        await subagentAskMainGate.acquire()
        let outcome: (SubagentReviewVerdict, String)
        do {
            outcome = try await askMainToReview(parent: parent, info: info, kind: kind, intent: intent, detail: detail)
        } catch {
            outcome = (.disagree, Task.isCancelled ? "停下了" : "审核请求没成功（\(error.localizedDescription)），按不同意处理")
        }
        subagentAskMainGate.release()
        if Task.isCancelled { return (false, "停下了") }
        switch outcome.0 {
        case .agree where !confirmWithUser:
            noteSubagentStep(sessionID: sessionID, toolCallID: toolCallID, text: "主 AI 审核：同意。\(outcome.1)")
            return (true, outcome.1)
        case .disagree:
            noteSubagentStep(sessionID: sessionID, toolCallID: toolCallID, text: "主 AI 审核：不同意。\(outcome.1)")
            return (false, outcome.1)
        case .agree, .askUser:
            let agreed = outcome.0 == .agree
            noteSubagentStep(sessionID: sessionID, toolCallID: toolCallID,
                             text: agreed ? "主 AI 审核：同意，你设的是每条先问，再问你一下。\(outcome.1)" : "主 AI 拿不准，问你。\(outcome.1)")
            let answer = await askUser(PendingToolPermission(
                id: UUID(),
                sessionID: sessionID,
                toolCallID: toolCallID ?? "",
                toolName: "",
                kind: .subagentReview,
                title: kind.title,
                message: outcome.1.isEmpty ? "" : (agreed ? "主 AI 同意：" : "主 AI：") + outcome.1,
                warning: warning,
                question: "让子代理「\(info.title)」\(kind.title)吗？",
                detail: detail,
                aiMessage: intent,
                aiPurpose: "",
                detailItems: [AskDetailItem(title: "要做的事", body: detail)],
                reviewAgreedByMain: agreed
            ))
            if answer.allowed, answer.skipFuture {
                subagentBatchApprovals[info.delegateCallID, default: []].insert(kind.rawValue)
            }
            let note = answer.allowed ? "你同意了" : "你没同意"
            noteSubagentStep(sessionID: sessionID, toolCallID: toolCallID, text: "审核：\(note)。")
            return (answer.allowed, answer.allowed ? "用户同意了" : "用户没同意")
        }
    }

    /// 单独一个小请求给主 AI 的模型：任务说明 + 子代理想做什么 + 具体内容，回"同意 / 不同意 / 问用户"和一句理由。
    private func askMainToReview(
        parent: ChatSession,
        info: SubagentInfo,
        kind: SubagentReviewKind,
        intent: String,
        detail: String
    ) async throws -> (SubagentReviewVerdict, String) {
        #if DEBUG
        if let reply = SubagentReviewRegression.reply {
            SubagentReviewRegression.asked.append(detail)
            return Self.parsedReview(reply(detail))
        }
        #endif
        var configuration = effectiveConfiguration(for: parent).providerCompatibleConfiguration
        configuration.streamResponses = false
        let apiKey = apiKey(for: configuration)
        let system = """
            你是主 AI。你派出去的子代理要做一步有风险的操作，App 让你先审一下。
            只看这一步合不合任务说明、会不会造成用户不想要的后果。
            第一行只写一个词：同意、不同意、问用户。第二行写一句理由（不超过 60 字）。
            明显在任务范围里、后果可控的写同意；明显超出任务、危险或可疑的写不同意；你拿不准、要用户拍板的写问用户。不要动不动就问用户。
            """
        var request = ChatRequest(prompt: """
            [任务说明：\(info.title)]
            \(String(info.brief.prefix(6_000)))

            [子代理要做的事：\(kind.title)]
            它说的目的：\(intent.isEmpty ? "（没写）" : String(intent.prefix(500)))
            具体内容：
            \(String(detail.prefix(4_000)))
            """)
        request.parameterPlan = resolveParameterPlan(for: configuration)
        let context = ModelContext(
            systemInstruction: system,
            recentMessages: [],
            currentRequest: request,
            conversationMemoryMode: .manualTranscript,
            shouldUsePreviousResponseID: false,
            previousResponseID: nil,
            readImageEnabled: false,
            referenceLedger: SessionReferenceLedger()
        )
        let result = try await UsageLedger.$context.withValue(.init(sessionID: parent.id, kind: .tool)) {
            try await OpenAIClient().send(
                request: request,
                session: ChatSession(messages: []),
                configuration: configuration,
                apiKey: apiKey,
                modelContext: context,
                tools: []
            )
        }
        return Self.parsedReview(result.text)
    }

    /// 主 AI 回的两行：第一行"同意 / 不同意 / 问用户"，第二行理由；看不懂按不同意。
    private static func parsedReview(_ text: String) -> (SubagentReviewVerdict, String) {
        let lines = text
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let head = lines.first ?? ""
        let reason = lines.dropFirst().joined(separator: " ")
        let shortReason = String(reason.prefix(120))
        if head.hasPrefix("问用户") { return (.askUser, shortReason) }
        if head.hasPrefix("不同意") { return (.disagree, shortReason) }
        if head.hasPrefix("同意") { return (.agree, shortReason) }
        return (.disagree, "主 AI 的回答看不懂，按不同意处理")
    }
}

extension ChatStore {
    /// 第 329 条：子代理的工具调用里要先给主 AI 审的：删整个文件夹（"删除 只要不是全都删除就不用管"）、打开来路不明的链接。
    /// 不用审、审过同意了返回 nil；没同意返回给子代理的失败结果。网页上提交、发送在浏览器里审（`browserSubagentReview`）。
    func subagentReviewGate(_ toolCall: ToolCall, session: ChatSession) async -> ToolResult? {
        guard let info = session.subagent else { return nil }
        let object = ((try? JSONSerialization.jsonObject(with: Data(toolCall.argumentsJSON.utf8))) as? [String: Any]) ?? [:]
        let intent = [toolCall.normalizedStringArgument(named: "purpose", limit: 60),
                      toolCall.normalizedStringArgument(named: "user_message", limit: 120)]
            .compactMap { $0 }.joined(separator: "；")
        let kind: SubagentReviewKind
        let detail: String
        var highRisk: String?
        switch toolCall.name {
        case ToolDefinition.deleteFile.name:
            let name = ((object["name"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let folders = await ConversationFileStore.shared.folderPaths(sessionID: session.id)
            guard name.isEmpty || name == "." || folders.contains(name) else { return nil }
            kind = .deleteAll
            detail = name.isEmpty || name == "." ? "删掉整个对话文件夹里的东西" : "删掉子文件夹“\(name)”和里面所有文件（放进回收站）"
        case ToolDefinition.openWebPage.name:
            let raw = ((object["url"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard let host = Self.subagentLinkHost(raw), !subagentKnowsHost(host, session: session, info: info) else { return nil }
            kind = .unknownLink
            detail = "打开 \(raw.prefix(500))（\(host)）。任务说明、搜索结果、读过的网页里都没出现过这个网站，也不是开着的网页同一个网站。"
        case ToolDefinition.sshExec.name, ToolDefinition.sshJobs.name:
            // 第一次用 SSH 审一次（每个子代理一次），审过的这个子代理以后不再审；查后台任务只读的不审。
            // 第 344 条：高危命令每一条都审（开了完全权限也审）；用户 SSH 设的是"每条先问"的，主 AI 同意了再问用户（不另出普通那张卡）。
            if toolCall.name == ToolDefinition.sshJobs.name, (object["action"] as? String) != "stop" { return nil }
            highRisk = AdvancedTools.sshHighRiskReason(for: toolCall)
            guard highRisk != nil || subagentBatchApprovals[info.delegateCallID]?.contains(Self.sshReviewedKey(session.id)) != true else { return nil }
            kind = highRisk == nil ? .ssh : .sshHighRisk
            let server = (object["server"] as? String) ?? ""
            if toolCall.name == ToolDefinition.sshExec.name {
                let command = String(((object["command"] as? String) ?? "").prefix(1_500))
                let mode = (object["mode"] as? String) == "background" ? "放后台跑" : "等结果"
                detail = (highRisk.map { "高危：\($0)\n" } ?? "") + "在服务器“\(server)”上运行（\(mode)）：\n\(command)"
            } else {
                detail = "停掉服务器上的后台任务：\((object["job"] as? String) ?? "")"
            }
        default:
            return nil
        }
        let review = await reviewSubagentAction(
            sessionID: session.id, toolCallID: toolCall.id, kind: kind, intent: intent, detail: detail,
            confirmWithUser: highRisk != nil && asksBeforeSSH(sessionID: session.id),
            warning: highRisk.map { "高危：\($0)" }
        )
        if review.allowed, kind == .ssh || kind == .sshHighRisk {
            subagentBatchApprovals[info.delegateCallID, default: []].insert(Self.sshReviewedKey(session.id))
        }
        guard !review.allowed else { return nil }
        return ToolResult(toolCallID: toolCall.id, name: toolCall.name, content: JSToolExecutor.jsonString([
            "ok": false,
            "error_code": "review_denied",
            "error": review.reason == "用户没同意" ? "用户没同意\(kind.title)" : "主 AI 审核没同意\(kind.title)：\(review.reason)",
            "guidance": "不要换个说法再试同样的事；任务需要的话，在最后的回复里说明卡在这一步，或者用 ask_main 问主 AI 怎么办。"
        ]))
    }

    /// 这个子代理第一次用 SSH 审过了（记在这批的同意里）。
    nonisolated static func sshReviewedKey(_ sessionID: UUID) -> String {
        "ssh-reviewed:\(sessionID.uuidString)"
    }

    /// 链接的网站；只写了关键词（搜索）、写不出网址的返回 nil。
    nonisolated static func subagentLinkHost(_ raw: String) -> String? {
        guard !raw.isEmpty, !raw.contains(" "), raw.contains(".") || raw.contains("://") else { return nil }
        let text = raw.contains("://") ? raw : "https://" + raw
        guard let host = URL(string: text)?.host?.lowercased(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// 网站的"主域名"（同一个网站算一个）：最后两段；像 com.cn 这种两段后缀取三段。
    nonisolated static func subagentSiteKey(_ host: String) -> String {
        let labels = host.split(separator: ".")
        guard labels.count > 2 else { return host }
        let second = labels[labels.count - 2]
        let tld = labels[labels.count - 1]
        let keep = tld.count == 2 && ["com", "net", "org", "gov", "edu", "co", "ac"].contains(String(second)) ? 3 : 2
        return labels.suffix(keep).joined(separator: ".")
    }

    /// 知道来路的：任务说明（和主 AI 给的第一条消息）里有、它自己的工具结果里出现过（搜索结果、读过的网页）、开着的网页同一个网站。
    private func subagentKnowsHost(_ host: String, session: ChatSession, info: SubagentInfo) -> Bool {
        let site = Self.subagentSiteKey(host)
        let firstUserText = session.messages.first { $0.role == .user }?.text ?? ""
        if info.brief.lowercased().contains(site) || firstUserText.lowercased().contains(site) { return true }
        if session.toolInteractions.contains(where: { $0.output.lowercased().contains(site) }) { return true }
        return WebBrowserTool.shared.pages(in: session.id).contains { page in
            Self.subagentSiteKey(page.host.lowercased().replacingOccurrences(of: "www.", with: "")) == site
        }
    }
}
