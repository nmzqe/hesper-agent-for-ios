// 工具调用过程那几行的状态、工具结果的流式请求（第 207 条第二轮从 ChatStore.swift 原样搬来）。

import Foundation
import ImageIO
import OSLog
import UIKit
import UniformTypeIdentifiers

extension ChatStore {
    // MARK: - Tool process state

    /// `round`：这批工具是第几轮请求调的（第 66 条）。不知道时（被打断后重试那一批）接着这条回答最后记的那一轮。
    func appendToolProcessSegments(
        id: UUID,
        toolCalls: [ToolCall],
        reasoningBoundary: Int? = nil,
        round: Int? = nil
    ) {
        guard !toolCalls.isEmpty,
              let location = messageLocation(id: id) else {
            return
        }

        var session = sessions[location.sessionIndex]
        var message = session.messages[location.messageIndex]
        var didChange = false
        // 这批工具之前的思考到此为止；显示时据此把思考按轮放回各自工具上面。
        let boundary = reasoningBoundary ?? message.reasoningText.utf16.count
        let batch = round ?? message.processSegments.compactMap(\.batchIndex).max()

        for toolCall in toolCalls {
            let alreadyExists = message.processSegments.contains {
                $0.kind == .toolActivity
                    && $0.toolCallID == toolCall.id
                    && $0.status == .running
            }
            guard !alreadyExists else {
                continue
            }
            if let interruptedIndex = message.processSegments.lastIndex(where: {
                $0.kind == .toolActivity
                    && $0.toolCallID == toolCall.id
                    && ($0.status == .failed || $0.status == .notExecuted)
            }) {
                message.processSegments[interruptedIndex].status = .running
                message.processSegments[interruptedIndex].text = runningToolProcessText(toolCall: toolCall)
                message.processSegments[interruptedIndex].completedAt = nil
                didChange = true
                continue
            }

            let now = Date()
            if let userMessage = toolCall.normalizedStringArgument(named: "user_message", limit: 120) {
                let text = ToolHistoryTextPolicy.preview(userMessage, maxCharacters: 120)
                if !text.isEmpty {
                    message.processSegments.append(
                        AssistantProcessSegment(
                            kind: .explanation,
                            text: text,
                            toolCallID: toolCall.id,
                            toolName: toolCall.name,
                            createdAt: now,
                            reasoningBoundary: boundary,
                            batchIndex: batch
                        )
                    )
                }
            }

            message.processSegments.append(
                AssistantProcessSegment(
                    kind: .toolActivity,
                    text: runningToolProcessText(toolCall: toolCall),
                    toolCallID: toolCall.id,
                    toolName: toolCall.name,
                    status: .running,
                    createdAt: now,
                    reasoningBoundary: boundary,
                    batchIndex: batch
                )
            )
            didChange = true
        }

        guard didChange else {
            return
        }

        message.markContentChanged()
        message.saveCurrentAssistantVariant()
        session.messages[location.messageIndex] = message
        touchSession(&session)
        sessions[location.sessionIndex] = session
        scheduleOrdinarySessionSave(id: session.id)
    }

    /// 这一轮以调用工具结束：模型在工具之前说的话单独存成一段，放在这批工具上面；
    /// 正文那块清空，留给下一轮从头写（实时快照一起清，免得定时保存又把它写回正文）。
    func appendRoundTextSegment(id: UUID, text: String, reasoningBoundary: Int, round: Int) {
        guard let location = messageLocation(id: id) else { return }
        var session = sessions[location.sessionIndex]
        var message = session.messages[location.messageIndex]
        let now = Date()
        message.processSegments.append(
            AssistantProcessSegment(
                kind: .roundText,
                text: text,
                createdAt: now,
                completedAt: now,
                reasoningBoundary: reasoningBoundary,
                batchIndex: round
            )
        )
        message.text = ""
        if let snapshot = streamingPersistenceSnapshots[id] {
            streamingPersistenceSnapshots[id] = StreamingPersistenceSnapshot(
                text: "",
                reasoningText: snapshot.reasoningText
            )
        }
        streamingUpdateState.removeValue(forKey: id)
        message.markContentChanged()
        message.saveCurrentAssistantVariant()
        session.messages[location.messageIndex] = message
        touchSession(&session)
        sessions[location.sessionIndex] = session
        scheduleOrdinarySessionSave(id: session.id)
    }

    func finishToolProcessSegment(
        id: UUID,
        toolCall: ToolCall,
        result: ToolResult,
        persist: Bool = true,
        statusOverride: AssistantProcessStatus? = nil,
        round: Int? = nil
    ) {
        guard let location = messageLocation(id: id) else { return }
        var session = sessions[location.sessionIndex]
        guard finishToolProcessSegment(
            in: &session,
            assistantID: id,
            toolCall: toolCall,
            result: result,
            statusOverride: statusOverride,
            round: round
        ) else { return }
        sessions[location.sessionIndex] = session
        if persist {
            scheduleOrdinarySessionSave(id: session.id)
        }
    }

    @discardableResult
    func finishToolProcessSegment(
        in session: inout ChatSession,
        assistantID: UUID,
        toolCall: ToolCall,
        result: ToolResult,
        statusOverride: AssistantProcessStatus? = nil,
        round: Int? = nil
    ) -> Bool {
        guard let messageIndex = session.messages.firstIndex(where: { $0.id == assistantID }) else {
            return false
        }
        var message = session.messages[messageIndex]
        var segmentIndex = message.processSegments.lastIndex(where: {
            $0.kind == .toolActivity
                && $0.toolCallID == toolCall.id
                && $0.status == .running
        })
        if segmentIndex == nil, statusOverride != nil {
            segmentIndex = message.processSegments.lastIndex(where: {
                $0.kind == .toolActivity && $0.toolCallID == toolCall.id
            })
        }
        if segmentIndex == nil,
           statusOverride == .notExecuted || statusOverride == .failed {
            let now = Date()
            let boundary = message.reasoningText.utf16.count
            let batch = round ?? message.processSegments.compactMap(\.batchIndex).max()
            if let userMessage = toolCall.normalizedStringArgument(named: "user_message", limit: 120) {
                let text = ToolHistoryTextPolicy.preview(userMessage, maxCharacters: 120)
                if !text.isEmpty {
                    message.processSegments.append(
                        AssistantProcessSegment(
                            kind: .explanation,
                            text: text,
                            toolCallID: toolCall.id,
                            toolName: toolCall.name,
                            createdAt: now,
                            reasoningBoundary: boundary,
                            batchIndex: batch
                        )
                    )
                }
            }
            message.processSegments.append(
                AssistantProcessSegment(
                    kind: .toolActivity,
                    text: statusOverride == .failed
                        ? "执行已中断"
                        : "工具调用未执行",
                    toolCallID: toolCall.id,
                    toolName: toolCall.name,
                    status: statusOverride,
                    createdAt: now,
                    completedAt: now,
                    reasoningBoundary: boundary,
                    batchIndex: batch
                )
            )
            segmentIndex = message.processSegments.indices.last
        }
        guard let segmentIndex else { return false }

        let outcome = completedToolProcessOutcome(toolName: toolCall.name, result: result)
        message.processSegments[segmentIndex].status = statusOverride ?? outcome.status
        message.processSegments[segmentIndex].text = statusOverride == .notExecuted
            ? "工具调用未执行"
            : statusOverride == .failed
                ? "执行已中断"
                : outcome.text
        // 第 63 条：问你问题的那一段存下题目和回答，聊天里显示成折叠卡片。
        if toolCall.name == ToolDefinition.askUser.name, statusOverride == nil, outcome.status == .completed,
           let object = decodedToolResult(result.content) {
            message.processSegments[segmentIndex].askedQuestions = UserQuestionTool.askedQuestions(toolCall, result: object)
        }
        // 第 81 条：写了文件的那一段存下写了哪些，聊天里挂文件卡片（第 184 条：网页下载存进来的也挂）。
        // 第 317 条：浏览器别的调用里网页点出来、存进来的下载也挂；这一步本身没成也挂（文件已经存了）。
        let writesFiles = toolCall.name == ToolDefinition.writeFile.name || toolCall.name == ToolDefinition.processFiles.name
            || toolCall.name == ToolDefinition.webPageDownload.name || toolCall.name == ToolDefinition.recordWidgetVideo.name
            || toolCall.name == ToolDefinition.convertFile.name
        if writesFiles && outcome.status == .completed || ToolDefinition.webBrowserToolNames.contains(toolCall.name),
           statusOverride == nil,
           let object = decodedToolResult(result.content) {
            let paths = ConversationFileTool.writtenPaths(object)
            message.processSegments[segmentIndex].writtenFiles = paths.isEmpty ? nil : paths
        }
        message.processSegments[segmentIndex].completedAt = Date()
        message.markContentChanged()
        message.saveCurrentAssistantVariant()
        session.messages[messageIndex] = message
        touchSession(&session)
        return true
    }

    func failRunningToolProcessSegments(
        in message: inout ChatMessage
    ) {
        let now = Date()
        var didChange = false

        for index in message.processSegments.indices
            where message.processSegments[index].kind == .toolActivity
                && message.processSegments[index].status == .running {
            message.processSegments[index].status = .failed
            message.processSegments[index].text = "执行已中断"
            message.processSegments[index].completedAt = now
            didChange = true
        }
        // 第 109 条：压缩那一行也不能一直转圈。
        for index in message.processSegments.indices
            where message.processSegments[index].kind == .compaction
                && message.processSegments[index].status == .running {
            message.processSegments[index].status = .failed
            message.processSegments[index].text = Self.compactionStoppedText
            message.processSegments[index].completedAt = now
            didChange = true
        }

        if didChange {
            message.markContentChanged()
            message.saveCurrentAssistantVariant()
        }
    }

    func markPendingToolProcessSegmentsAsNotExecuted(
        in message: inout ChatMessage
    ) {
        let now = Date()
        var didChange = false
        for index in message.processSegments.indices
            where message.processSegments[index].kind == .toolActivity
                && message.processSegments[index].status == .running {
            message.processSegments[index].status = .notExecuted
            message.processSegments[index].text = "工具调用未执行"
            message.processSegments[index].completedAt = now
            didChange = true
        }
        if didChange {
            message.markContentChanged()
            message.saveCurrentAssistantVariant()
        }
    }

    /// 浏览器的"正在……"带上要开的网址（用户要求打开的网址在聊天里能看到，第 52 条④）；其余按工具名。
    func runningToolProcessText(toolCall: ToolCall) -> String {
        if ToolDefinition.webBrowserToolNames.contains(toolCall.name) {
            return WebBrowserTool.runningText(for: toolCall)
        }
        if ToolDefinition.fileToolNames.contains(toolCall.name) {
            return ConversationFileTool.runningText(for: toolCall)
        }
        if PhoneTools.toolNames.contains(toolCall.name) {
            return PhoneTools.runningText(for: toolCall)
        }
        // 第 329 条：SSH 写上在哪台服务器上跑什么。
        if toolCall.name == ToolDefinition.sshExec.name {
            let server = toolCall.normalizedStringArgument(named: "server", limit: 40) ?? ""
            let name = toolCall.normalizedStringArgument(named: "name", limit: 30) ?? ""
            return "正在“\(server)”上运行：\(name.isEmpty ? "命令" : name)……"
        }
        return runningToolProcessText(toolName: toolCall.name)
    }

    func runningToolProcessText(toolName: String) -> String {
        switch toolName {
        case ToolDefinition.updateMemory.name:
            return "正在新增长期记忆……"
        case ToolDefinition.replaceMemory.name:
            return "正在修改长期记忆……"
        case ToolDefinition.deleteMemory.name:
            return "正在删除长期记忆……"
        case ToolDefinition.retrieveContext.name:
            return "正在查询历史对话……"
        case ToolDefinition.retrieveToolHistory.name:
            return "正在查询历史工具记录……"
        case ToolDefinition.runJavaScript.name:
            return "正在运行代码……"
        case ToolDefinition.loadBrowserSkill.name:
            return "正在读取浏览器技能……"
        case ToolDefinition.loadFileSkill.name:
            return "正在读取文件技能……"
        case ToolDefinition.loadHistorySkill.name:
            return "正在读取查记录技能……"
        case ToolDefinition.loadPhoneSkill.name:
            return "正在读取提醒和闹钟技能……"
        // 第 329 条 SSH。
        case ToolDefinition.loadSSHSkill.name:
            return "正在读取 SSH 技能……"
        case ToolDefinition.sshJobs.name:
            return "正在查服务器上的后台任务……"
        case ToolDefinition.readMemory.name:
            return "正在查看长期记忆……"
        case ToolDefinition.getCurrentTime.name:
            return "正在查时间……"
        case ToolDefinition.viewEarlierImage.name:
            return "正在查看压缩前的图片……"
        case ToolDefinition.searchConversations.name:
            return "正在搜索旧对话……"
        case ToolDefinition.readConversation.name:
            return "正在读取旧对话……"
        case ToolDefinition.askUser.name:
            return "等你回答问题……"
        // 第 329 条子代理。
        case ToolDefinition.loadSubagentSkill.name:
            return "正在读取子代理技能……"
        case ToolDefinition.delegateTasks.name:
            return "正在派子代理……"
        case ToolDefinition.messageSubagent.name:
            return "正在给子代理发话……"
        case ToolDefinition.closeSubagents.name:
            return "正在关闭子代理……"
        case ToolDefinition.stopSubagents.name:
            return "正在停下子代理……"
        case ToolDefinition.askMain.name:
            return "正在问主 AI……"
        default:
            return "正在调用工具……"
        }
    }

    private func cancelledToolProcessText(toolName: String?) -> String {
        switch toolName {
        case ToolDefinition.updateMemory.name:
            return "已取消新增长期记忆"
        case ToolDefinition.replaceMemory.name:
            return "已取消修改长期记忆"
        case ToolDefinition.deleteMemory.name:
            return "已取消删除长期记忆"
        case ToolDefinition.retrieveContext.name:
            return "已取消查询历史对话"
        case ToolDefinition.retrieveToolHistory.name:
            return "已取消查询历史工具记录"
        case .some(ToolDefinition.runJavaScript.name):
            return "已取消运行代码"
        default:
            if let action = toolName.flatMap(AdvancedTools.actionName(forTool:)) {
                return "已取消" + action
            }
            return "已取消工具调用"
        }
    }

    private func completedToolProcessOutcome(
        toolName: String,
        result: ToolResult
    ) -> (status: AssistantProcessStatus, text: String) {
        guard let object = decodedToolResult(result.content) else {
            return (.failed, failedToolProcessText(toolName: toolName, reason: "返回结果无法解析"))
        }

        if object["ok"] as? Bool == false {
            return (.failed, failedToolProcessText(toolName: toolName, reason: ToolFailureText.reason(object)))
        }

        switch toolName {
        case ToolDefinition.updateMemory.name,
             ToolDefinition.replaceMemory.name,
             ToolDefinition.deleteMemory.name:
            switch object["status"] as? String {
            case MemoryWriteStatus.updated.rawValue:
                return (.completed, "已更新长期记忆")
            case MemoryWriteStatus.alreadyExists.rawValue:
                return (.completed, "长期记忆已存在")
            case MemoryWriteStatus.replaced.rawValue:
                return (.completed, "已修改长期记忆")
            case MemoryWriteStatus.deleted.rawValue:
                return (.completed, "已删除长期记忆")
            case MemoryWriteStatus.notFound.rawValue:
                return (.completed, "未找到对应长期记忆")
            default:
                return (.completed, "已完成长期记忆操作")
            }
        case ToolDefinition.retrieveContext.name:
            if object["mode"] as? String == "tool_context_window" {
                let messages = object["messages"] as? [Any] ?? []
                return messages.isEmpty
                    ? (.completed, "未找到相关历史对话")
                    : (.completed, "已查询 \(messages.count) 条相关原始消息")
            }
            let snippets = object["snippets"] as? [Any] ?? []
            return snippets.isEmpty
                ? (.completed, "未找到相关历史对话")
                : (.completed, "已查询 \(snippets.count) 条历史对话")
        case ToolDefinition.retrieveToolHistory.name:
            let records = object["records"] as? [Any] ?? []
            return records.isEmpty
                ? (.completed, "未找到相关工具记录")
                : (.completed, "已查询 \(records.count) 条工具记录")
        case ToolDefinition.runJavaScript.name:
            return (.completed, JSToolExecutor.completedText(object))
        case ToolDefinition.loadBrowserSkill.name:
            return (.completed, "已读取浏览器技能")
        case ToolDefinition.loadHistorySkill.name:
            return (.completed, "已读取查记录技能")
        case ToolDefinition.loadPhoneSkill.name:
            return (.completed, "已读取提醒和闹钟技能")
        case ToolDefinition.loadSSHSkill.name:
            return (.completed, "已读取 SSH 技能")
        case ToolDefinition.sshExec.name:
            let name = (object["name"] as? String) ?? ""
            let server = (object["server"] as? String) ?? ""
            if (object["mode"] as? String) == "background" { return (.completed, "已在“\(server)”上放后台：\(name)") }
            if let code = object["exit_code"] as? Int, code != 0 { return (.completed, "在“\(server)”上跑完：\(name)（退出码 \(code)）") }
            return (.completed, "在“\(server)”上跑完：\(name)")
        case ToolDefinition.sshJobs.name:
            return (.completed, "已查服务器上的后台任务")
        case ToolDefinition.readMemory.name:
            return (.completed, "已查看长期记忆")
        case ToolDefinition.getCurrentTime.name:
            let stamp = [object["date"] as? String, object["time"] as? String, object["weekday"] as? String].compactMap { $0 }.joined(separator: " ")
            return (.completed, stamp.isEmpty ? "已查时间" : "已查时间：\(stamp)")
        case let name where name == ToolDefinition.loadFileSkill.name || ToolDefinition.fileToolNames.contains(name):
            return (.completed, ConversationFileTool.completedText(object, toolName: name))
        case ToolDefinition.viewEarlierImage.name:
            return (.completed, "已查看压缩前的图片 \((object["image_ref"] as? String) ?? "")")
        case let name where ToolDefinition.webBrowserToolNames.contains(name):
            return (.completed, WebBrowserTool.completedText(object))
        case ToolDefinition.askUser.name:
            return (.completed, UserQuestionTool.completedText(object))
        case let name where PhoneTools.toolNames.contains(name):
            return (.completed, PhoneTools.completedText(object, toolName: name))
        case ToolDefinition.searchConversations.name:
            let hits = object["hits"] as? [Any] ?? []
            return hits.isEmpty
                ? (.completed, "没有找到相关的旧对话")
                : (.completed, "已在旧对话里找到 \(hits.count) 条")
        case ToolDefinition.readConversation.name:
            let title = toolSummaryLine((object["conversation_title"] as? String) ?? "", limit: 30)
            let count = (object["messages"] as? [Any])?.count ?? 0
            return (.completed, "已读取旧对话\(title.isEmpty ? "" : "《\(title)》")的 \(count) 条消息")
        case ToolDefinition.loadSubagentSkill.name:
            return (.completed, "已读取子代理技能")
        case ToolDefinition.delegateTasks.name, ToolDefinition.messageSubagent.name:
            let items = object["subagents"] as? [[String: Any]] ?? []
            // 第 337 条：派完马上返回（dispatched），子代理在后台做；以前的记录（等做完才返回）照原来的写。
            if object["dispatched"] as? Bool == true {
                return (.completed, toolName == ToolDefinition.messageSubagent.name
                    ? "已发给子代理，做完会交回" : "已派出 \(items.count) 个子代理")
            }
            let done = items.filter { ($0["status"] as? String) == "done" }.count
            return (.completed, items.count == done ? "\(items.count) 个子代理已完成" : "子代理已交回（完成 \(done)/\(items.count)）")
        case ToolDefinition.closeSubagents.name:
            let closed = (object["closed"] as? [Any])?.count ?? 0
            return (.completed, "已关闭 \(closed) 个子代理")
        case ToolDefinition.stopSubagents.name:
            let stopped = (object["stopped"] as? [Any])?.count ?? 0
            return (.completed, stopped == 0 ? "没有在干活的子代理" : "已停下 \(stopped) 个子代理")
        case ToolDefinition.askMain.name:
            return (.completed, "主 AI 回答了")
        default:
            return (.completed, "工具调用已完成")
        }
    }

    private func failedToolProcessText(toolName: String, reason: String) -> String {
        let action: String
        switch toolName {
        case ToolDefinition.updateMemory.name:
            action = "新增长期记忆"
        case ToolDefinition.replaceMemory.name:
            action = "修改长期记忆"
        case ToolDefinition.deleteMemory.name:
            action = "删除长期记忆"
        case ToolDefinition.retrieveContext.name:
            action = "查询历史对话"
        case ToolDefinition.retrieveToolHistory.name:
            action = "查询历史工具记录"
        case ToolDefinition.runJavaScript.name:
            action = "运行代码"
        default:
            action = AdvancedTools.actionName(forTool: toolName) ?? "工具调用"
        }
        return "\(action)失败：\(reason)"
    }

    func updateAssistantStatusIfNeeded(id: UUID, phase: AssistantStatusPhase?) {
        guard let phase else {
            clearAssistantStatus(id: id)
            return
        }
        updateAssistantStatus(id: id, phase: phase)
    }

    /// 第 334 条：一批工具开跑 / 跑完（中途出错、被停也收）。只改内存里这条回答的标记，和 `clearAssistantStatus` 一样发出去。
    func setToolBatchRunning(_ running: Bool, id: UUID?) {
        guard let id, let location = messageLocation(id: id) else { return }
        var session = sessions[location.sessionIndex]
        guard session.messages[location.messageIndex].isToolBatchRunning != running else { return }
        session.messages[location.messageIndex].isToolBatchRunning = running
        session.messages[location.messageIndex].markContentChanged()
        touchSession(&session)
        sessions[location.sessionIndex] = session
    }

    func clearAssistantStatus(id: UUID) {
        guard let location = messageLocation(id: id) else {
            return
        }
        var session = sessions[location.sessionIndex]
        guard !session.messages[location.messageIndex].statusText.isEmpty else {
            return
        }
        session.messages[location.messageIndex].statusText = ""
        session.messages[location.messageIndex].markContentChanged()
        touchSession(&session)
        sessions[location.sessionIndex] = session
    }

    func shouldStreamToolResponse(configuration: APIConfiguration) -> Bool {
        configuration.protocolMode.supportsStreaming && configuration.streamResponses
    }

    // MARK: - Tool streaming

    func streamToolResponse(
        request: ChatRequest,
        sessionSnapshot: ChatSession,
        configurationSnapshot: APIConfiguration,
        apiKeySnapshot: String,
        modelContext: ModelContext,
        tools: [ToolDefinition],
        existingReasoningText: String,
        assistantID: UUID,
        sendID: UUID?
    ) async throws -> ToolStreamResponse {
        clearAssistantStatus(id: assistantID)
        updateAssistantMessage(
            id: assistantID,
            text: "",
            reasoningText: existingReasoningText,
            isStreaming: true
        )

        let accumulated = StreamingPersistenceSnapshot(
            text: "",
            reasoningText: existingReasoningText
        )
        streamingPersistenceSnapshots[assistantID] = accumulated
        let accumulatedReasoning = StreamingTextAccumulator()
        var toolCalls: [ToolCall] = []
        var responseID: String?
        var tokenUsage: ClientTokenUsage?
        var streamedDeltaCount = 0

        do {
            for try await event in client.stream(
                request: request,
                session: sessionSnapshot,
                configuration: configurationSnapshot,
                apiKey: apiKeySnapshot,
                modelContext: modelContext,
                tools: tools
            ) {
                if let sendID {
                    try checkSendCancellation(sendID)
                }
                switch event {
                case let .textDelta(delta):
                    accumulated.appendText(delta)
                case let .reasoningDelta(delta):
                    accumulated.appendReasoning(delta)
                    accumulatedReasoning.append(delta)
                case let .responseID(id):
                    responseID = id
                    continue
                case let .tokenUsage(usage):
                    tokenUsage = usage
                    noteRequestInput(usage, assistantID: assistantID, configuration: configurationSnapshot)
                    continue
                case let .toolCall(toolCall):
                    toolCalls.append(toolCall)
                    continue
                }
                updateAssistantMessageIfNeeded(
                    id: assistantID,
                    snapshot: accumulated
                )
                streamedDeltaCount += 1
                if streamedDeltaCount.isMultiple(of: 8) {
                    await Task.yield()
                    if let sendID {
                        try checkSendCancellation(sendID)
                    }
                }
            }

            if let sendID {
                try checkSendCancellation(sendID)
            }
            guard !accumulated.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || !accumulatedReasoning.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || !toolCalls.isEmpty else {
                throw APIError.emptyResponse
            }
        } catch {
            // Stop and retry can replace this message while the transport is
            // unwinding. Only the current send may publish a partial result.
            if let sendID, activeSendIDs[sessionSnapshot.id] != sendID {
                throw APIError.cancelled
            }
            if isCancellation(error) || isLikelyBackgroundInterruption(error) {
                if isStorageInterruptedGeneration(assistantID: assistantID) {
                    throw error
                }
                if !accumulated.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || !accumulatedReasoning.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    updateAssistantMessage(
                        id: assistantID,
                        text: accumulated.text,
                        reasoningText: accumulated.reasoningText,
                        isStreaming: true
                    )
                }
                throw error
            }

            let completeToolCalls = completeToolCalls(in: toolCalls)
            let failure = ToolStreamFailure(
                underlyingError: error,
                partialText: accumulated.text,
                partialReasoningText: accumulatedReasoning.value,
                existingReasoningText: existingReasoningText,
                completeToolCalls: completeToolCalls
            )

            // 第 112 条：最大输出长度超了服务商的上限，按它说的数再流一次（每次都比上次小，不会一直重发）。
            if !failure.hasReplaySensitiveOutput,
               let capped = requestCappedAfterOutputTokenLimit(
                error,
                request: request,
                configuration: configurationSnapshot
               ) {
                if let sendID {
                    try checkSendCancellation(sendID)
                }
                return try await streamToolResponse(
                    request: capped,
                    sessionSnapshot: sessionSnapshot,
                    configurationSnapshot: configurationSnapshot,
                    apiKeySnapshot: apiKeySnapshot,
                    modelContext: modelContext,
                    tools: tools,
                    existingReasoningText: existingReasoningText,
                    assistantID: assistantID,
                    sendID: sendID
                )
            }

            if !failure.hasReplaySensitiveOutput,
               shouldRetryWithoutStreaming(after: error) {
                if let sendID {
                    try checkSendCancellation(sendID)
                }
                updateAssistantStatus(id: assistantID, phase: .retryingWithoutStreaming)
                if DevelopmentDiagnostics.enabled(.network) {
                    Self.toolStreamLogger.notice(
                        "retry_without_streaming protocol=\(configurationSnapshot.protocolMode.rawValue, privacy: .public) reason=\(self.toolStreamFallbackReason(error), privacy: .public) tools=\(tools.count, privacy: .public)"
                    )
                }

                var fallbackConfiguration = configurationSnapshot
                fallbackConfiguration.streamResponses = false
                do {
                    let result = try await client.send(
                        request: request,
                        session: sessionSnapshot,
                        configuration: fallbackConfiguration,
                        apiKey: apiKeySnapshot,
                        modelContext: modelContext,
                        tools: tools
                    )
                    if let sendID {
                        try checkSendCancellation(sendID)
                    }
                    return ToolStreamResponse(result: result, usedNonStreamingFallback: true)
                } catch {
                    Self.toolStreamLogger.error(
                        "retry_without_streaming_failed protocol=\(configurationSnapshot.protocolMode.rawValue, privacy: .public) reason=\(self.toolStreamFallbackReason(error), privacy: .public)"
                    )
                    throw error
                }
            }

            guard failure.hasReplaySensitiveOutput else {
                throw error
            }
            updateAssistantMessage(
                id: assistantID,
                text: failure.partialText,
                reasoningText: failure.displayedReasoningText,
                isStreaming: true
            )
            throw failure
        }

        updateAssistantMessage(
            id: assistantID,
            text: accumulated.text,
            reasoningText: accumulated.reasoningText,
            isStreaming: true
        )
        UsageLedger.finishStreamInBackground(
            usage: tokenUsage,
            hadToolCalls: !toolCalls.isEmpty,
            configuration: configurationSnapshot,
            sessionID: sessionSnapshot.id,
            request: request,
            modelContext: modelContext,
            tools: tools
        )
        return ToolStreamResponse(
            result: ClientResult(
                text: accumulated.text,
                reasoningText: accumulatedReasoning.value,
                responseID: responseID,
                usage: tokenUsage,
                toolCalls: toolCalls
            ),
            usedNonStreamingFallback: false
        )
    }

    private func completeToolCalls(in toolCalls: [ToolCall]) -> [ToolCall] {
        toolCalls.filter { toolCall in
            guard !toolCall.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let data = toolCall.argumentsJSON.data(using: .utf8),
                  (try? JSONSerialization.jsonObject(with: data)) is [String: Any] else {
                return false
            }
            return true
        }
    }

}
