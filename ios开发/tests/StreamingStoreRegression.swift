// Appended to ChatStore.swift only in the isolated regression app.
extension ChatStore {
    /// `baseURL` 默认走进程内回放；2026-10-10 第 41 条的探针传本机 SSE 服务（走真实网络），
    /// 并且像正式发送那样先登记好这次生成（`registeredSendID`，见 `regressionStartPlainSend`）。
    func regressionStream(assistantID: UUID, usesToolPath: Bool = true,
                          baseURL: String = "https://replay.invalid/v1",
                          registeredSendID: UUID? = nil) async throws -> ClientResult {
        guard let location = messageLocation(id: assistantID) else { throw APIError.invalidResponse }
        let session = sessions[location.sessionIndex]
        guard let sendID = registeredSendID ?? registerSendOperation(sessionID: session.id, assistantID: assistantID) else {
            throw APIError.invalidResponse
        }
        defer {
            if activeSendIDs[session.id] == sendID { stopStreamingPersistence(for: session.id) }
            finishSendOperation(sessionID: session.id, sendID: sendID)
        }
        guard await beginGenerationPersistence(session: session, assistantID: assistantID) == nil else {
            throw APIError.invalidResponse
        }
        scheduleStreamingPersistence(for: session.id)
        let request = ChatRequest(prompt: "Offline replay")
        let configuration = APIConfiguration(name: "offline", baseURL: baseURL,
            model: "offline", instructions: "", protocolMode: .chatCompletions,
            memoryMode: .manualTranscript, streamResponses: true, temperature: 1)
        let context = ModelContext(systemInstruction: "", recentMessages: [], currentRequest: request,
            shouldUsePreviousResponseID: false, previousResponseID: nil, referenceLedger: .init())
        if !usesToolPath {
            // Ordinary startSend enters client.stream from the waiting placeholder;
            // unlike streamToolResponse it does not first publish isStreaming globally.
            let accumulated = StreamingPersistenceSnapshot()
            streamingPersistenceSnapshots[assistantID] = accumulated
            for try await event in client.stream(request: request, session: session,
                configuration: configuration, apiKey: "offline-unused", modelContext: context) {
                switch event {
                case .textDelta(let delta): accumulated.appendText(delta)
                case .reasoningDelta(let delta): accumulated.appendReasoning(delta)
                default: continue
                }
                updateAssistantMessageIfNeeded(id: assistantID, snapshot: accumulated)
            }
            let result = ClientResult(text: accumulated.text, reasoningText: accumulated.reasoningText, responseID: nil)
            updateAssistantResult(id: assistantID, result: result)
            _ = await finishGenerationPersistenceIfNeededAsync(assistantID: assistantID,
                sessionID: session.id, status: ConversationDatabase.GenerationStatus.finished)
            return result
        }
        let response = try await streamToolResponse(request: request, sessionSnapshot: session,
            configurationSnapshot: configuration, apiKeySnapshot: "offline-unused",
            modelContext: context, tools: [], existingReasoningText: "", assistantID: assistantID, sendID: sendID)
        updateAssistantResult(id: assistantID, result: response.result)
        guard await finishGenerationPersistenceIfNeededAsync(assistantID: assistantID,
            sessionID: session.id, status: ConversationDatabase.GenerationStatus.finished) else {
            throw APIError.invalidResponse
        }
        return response.result
    }

    func regressionStreamingLifecycle(assistantID: UUID) async -> [String: Bool] {
        var checks: [String: Bool] = [:]
        func publish(_ suffix: String) {
            updateAssistantMessage(id: assistantID, text: "", reasoningText: "", isStreaming: true)
            let snapshot = StreamingPersistenceSnapshot(text: "Start")
            streamingPersistenceSnapshots[assistantID] = snapshot
            updateAssistantMessageIfNeeded(id: assistantID, snapshot: snapshot)
            snapshot.appendText(suffix)
            updateAssistantMessageIfNeeded(id: assistantID, snapshot: snapshot)
        }
        publish("x")
        try? await Task.sleep(for: .milliseconds(180))
        checks["small trailing snapshot is not stranded"] = message(id: assistantID)?.text == "Startx"
        publish("old")
        updateAssistantMessage(id: assistantID, text: "Final", reasoningText: "", isStreaming: false)
        try? await Task.sleep(for: .milliseconds(180))
        checks["late publication cannot revive terminal content"] = message(id: assistantID)?.text == "Final"
            && message(id: assistantID)?.isStreaming == false
        publish("old")
        updateAssistantMessage(id: assistantID, text: "Replacement", reasoningText: "", isStreaming: true)
        try? await Task.sleep(for: .milliseconds(180))
        checks["new attempt owns its own content"] = message(id: assistantID)?.text == "Replacement"
        publish("deleted")
        if let p = messageLocation(id: assistantID) { sessions[p.sessionIndex].messages.remove(at: p.messageIndex) }
        try? await Task.sleep(for: .milliseconds(180))
        checks["deleted message cannot be resurrected"] = message(id: assistantID) == nil
        return checks
    }

    /// 第 197 条（2026-11-15）：库里这份对话被存成了更新的版本（回答收尾改了工具状态时库里会自己 +1），
    /// 同时内存这份也改过（版本号同样 +1）。合并时不能再整个跳过，不然之后每次存都被版本检查拒掉，
    /// 发送报"本地会话状态已变化，本次未发送"。
    func regressionRevisionRace(sessionID: UUID) async -> [String: Bool] {
        guard await persistSessionAsync(id: sessionID),
              let index = sessions.firstIndex(where: { $0.id == sessionID }) else {
            return ["revision race: baseline save succeeds": false]
        }
        let requested = sessions[index]
        var newer = requested
        newer.title = requested.title + " durable"
        touchSession(&newer)
        let saved = await persistence.saveSessionAsync(newer)
        guard saved.succeeded, let durable = saved.persistedSession,
              durable.persistenceRevision > requested.persistenceRevision else {
            return ["revision race: a newer durable version is written": false]
        }
        var current = sessions[index]
        current.title = requested.title + " memory"
        touchSession(&current)
        sessions[index] = current
        var checks: [String: Bool] = [:]
        checks["revision race: memory and durable collide before reconcile"] =
            current.persistenceRevision <= durable.persistenceRevision
        reconcilePersistedSessionIfNeeded(requested: requested, durable: durable)
        let adopted = sessions.first(where: { $0.id == sessionID })
        checks["revision race: memory moves past the durable revision and keeps its edit"] =
            (adopted?.persistenceRevision ?? 0) > durable.persistenceRevision
                && adopted?.title == requested.title + " memory"
        let accepted = await persistSessionAsync(id: sessionID)
        let reloaded = await persistence.loadSessionAsync(id: sessionID)
        checks["revision race: the next save is accepted with the in-memory edit"] =
            accepted && reloaded?.title == requested.title + " memory"
        if let restoreIndex = sessions.firstIndex(where: { $0.id == sessionID }) {
            var restored = sessions[restoreIndex]
            restored.title = requested.title
            touchSession(&restored)
            sessions[restoreIndex] = restored
            _ = await persistSessionAsync(id: sessionID)
        }
        return checks
    }

    func regressionPersistedSession(_ id: UUID) async -> ChatSession? {
        await persistence.loadSessionAsync(id: id)
    }

    func regressionUnobservedStream() -> Bool {
        let assistant = ChatMessage(role: .assistant, text: "", isStreaming: true)
        let unobserved = ChatStore(regressionSessions: [ChatSession(messages: [assistant])])
        let snapshot = StreamingPersistenceSnapshot(text: "Already received")
        unobserved.updateAssistantMessageIfNeeded(id: assistant.id, snapshot: snapshot)
        let observer = unobserved.streamingMessagePresentation(for: assistant.id)
        return observer.message?.text == "Already received"
    }

    func regressionStartManagedStream(assistantID: UUID) async -> Task<Void, Never> {
        let task = Task { @MainActor in
            do { _ = try await regressionStream(assistantID: assistantID) } catch { }
        }
        for _ in 0..<100 {
            if let location = messageLocation(id: assistantID) {
                let sessionID = sessions[location.sessionIndex].id
                if let sendID = activeSendIDs[sessionID] {
                    setSendTask(task, sessionID: sessionID, sendID: sendID)
                    return task
                }
            }
            await Task.yield()
        }
        return task
    }

    /// 2026-10-10 第 41 条：照普通发送（`send` → `startSend`）的顺序——同一步里挂上"正在生成回复..."的等待占位、
    /// 登记这次生成，再走不用工具的出字（出字只进这一行的直播通道，不通知列表）。
    func regressionStartPlainSend(appending assistant: ChatMessage, sessionID: UUID, baseURL: String) -> Task<Void, Never>? {
        guard let index = sessions.firstIndex(where: { $0.id == sessionID }) else { return nil }
        var session = sessions[index]
        session.messages.append(assistant)
        touchSession(&session)
        sessions[index] = session
        guard let sendID = registerSendOperation(sessionID: sessionID, assistantID: assistant.id) else { return nil }
        let task = Task { @MainActor in
            do {
                _ = try await regressionStream(assistantID: assistant.id, usesToolPath: false, baseURL: baseURL,
                                               registeredSendID: sendID)
            } catch { }
        }
        setSendTask(task, sessionID: sessionID, sendID: sendID)
        return task
    }

    func regressionReplacementVariant(assistantID: UUID) {
        guard let location = messageLocation(id: assistantID) else { return }
        var session = sessions[location.sessionIndex]
        session.messages[location.messageIndex].startNewAssistantVariant()
        session.messages[location.messageIndex].text = "Replacement"
        session.messages[location.messageIndex].markContentChanged()
        touchSession(&session)
        sessions[location.sessionIndex] = session
    }

    /// 2026-10-03 工具卡：把一批工具的中断记录直接放进内存（不经数据库），返回卡片看到的恢复状态。
    func regressionInterruptedToolRecovery(
        assistantID: UUID,
        toolCalls: [ToolCall],
        completedResults: [ToolResult]
    ) -> InterruptedToolRecovery? {
        guard let location = messageLocation(id: assistantID) else { return nil }
        let session = sessions[location.sessionIndex]
        let message = session.messages[location.messageIndex]
        interruptedToolCheckpoints[assistantID] = ConversationDatabase.DurableToolBatchCheckpoint(
            generationID: UUID(),
            sessionID: session.id,
            assistantID: assistantID,
            assistantVariantID: message.activeAssistantVariantID,
            branchFingerprint: generationBranchFingerprint(in: session, assistantID: assistantID),
            assistantText: "",
            assistantReasoningText: "",
            toolCalls: toolCalls,
            completedResults: completedResults,
            responseID: nil,
            nextIndex: completedResults.count
        )
        interruptedToolAssistantIDs.insert(assistantID)
        return interruptedToolRecovery(for: message)
    }

    /// 2026-10-03 工具卡：走真实的工具循环（模型调"更新记忆"会真的写库），之后的回答可以被停止。
    /// `baseURL` 默认走进程内回放；2026-10-05 本机压测传 `http://127.0.0.1:端口/v1`，走真实网络到 Mac 上的 SSE 服务。
    /// `advancedTools`：2026-10-21 第 52 条，开着就给模型 run_javascript（和输入栏那个开关一样的意思）。
    func regressionToolLoop(assistantID: UUID, baseURL: String = "https://replay.invalid/v1", advancedTools: Bool = false,
                            contextWindowTokens: Int = 0) async throws -> ClientResult {
        guard let location = messageLocation(id: assistantID) else { throw APIError.invalidResponse }
        let session = sessions[location.sessionIndex]
        guard let userMessage = session.messages[..<location.messageIndex].last(where: { $0.role == .user }),
              let sendID = registerSendOperation(sessionID: session.id, assistantID: assistantID) else {
            throw APIError.invalidResponse
        }
        defer {
            if activeSendIDs[session.id] == sendID { stopStreamingPersistence(for: session.id) }
            // 和正式发送收尾一样（第 139 条：没清的话，后面恢复再调工具会被当成"点过停止"）。
            if activeSendIDs[session.id] == nil || activeSendIDs[session.id] == sendID {
                pendingInterruptedToolCancellationIDs.remove(assistantID)
                activeToolBatchCheckpoints.removeValue(forKey: assistantID)
            }
            finishSendOperation(sessionID: session.id, sendID: sendID)
        }
        // 正式启动时会先准备好记忆存储；回归用的 store 跳过了启动流程，这里补上。
        try memoryStore.prepareStorage()
        guard await beginGenerationPersistence(session: session, assistantID: assistantID) == nil else {
            throw APIError.invalidResponse
        }
        scheduleStreamingPersistence(for: session.id)
        let request = ChatRequest(prompt: userMessage.text)
        var configuration = APIConfiguration(name: "offline", baseURL: baseURL,
            model: "offline", instructions: "", protocolMode: .chatCompletions,
            memoryMode: .manualTranscript, streamResponses: true, temperature: 1)
        // 第 55 条：中途压缩的测试要定窗口大小（0 = 照旧用自动兜底）。
        configuration.contextWindowTokens = contextWindowTokens
        let context = ModelContext(systemInstruction: "", recentMessages: [], currentRequest: request,
            shouldUsePreviousResponseID: false, previousResponseID: nil, referenceLedger: .init())
        let result = try await sendWithMemoryTools(request: request, sessionSnapshot: session,
            configurationSnapshot: configuration, apiKeySnapshot: "offline-unused",
            // 第 312 条起一次回答里不再每批重看长期记忆开没开，这里和正式发送一样按发送时这个对话开没开给（原来固定 true，靠每批重看把关掉的对话去掉）。
            modelContext: context, fallbackModelContext: context, memoryToolsEnabled: longTermMemoryEnabled(in: session),
            // 和正式发送一样算（第 76 条：开着别的工具就一直给查工具记录）。
            advancedToolsEnabled: advancedTools,
            toolHistoryEnabled: shouldOfferToolHistoryLookup(session: session, isToolCompatibleProtocol: true, otherToolsOffered: true),
            userMessageID: userMessage.id,
            assistantID: assistantID, finalStreamConfiguration: configuration, sendID: sendID)
        updateAssistantResult(id: assistantID, result: result)
        // 和正式收尾（finishAssistantMessage）一样记下这次的用量和真实上下文数（第 55 条）。
        if let location = messageLocation(id: assistantID) {
            sessions[location.sessionIndex].messages[location.messageIndex].inputTokenCount = result.inputTokenCount
            sessions[location.sessionIndex].messages[location.messageIndex].outputTokenCount = result.outputTokenCount
            sessions[location.sessionIndex].messages[location.messageIndex].contextTokenCount = result.contextTokenCount
        }
        _ = await finishGenerationPersistenceIfNeededAsync(assistantID: assistantID,
            sessionID: session.id, status: ConversationDatabase.GenerationStatus.finished)
        return result
    }

    func regressionStartManagedToolLoop(assistantID: UUID, baseURL: String = "https://replay.invalid/v1", advancedTools: Bool = false,
                                        contextWindowTokens: Int = 0) async -> Task<Void, Never> {
        let task = Task { @MainActor in
            do {
                _ = try await regressionToolLoop(assistantID: assistantID, baseURL: baseURL, advancedTools: advancedTools,
                                                 contextWindowTokens: contextWindowTokens)
            } catch {
                RegressionToolLoopProbe.lastError = String(describing: error)
            }
        }
        for _ in 0..<100 {
            if let location = messageLocation(id: assistantID) {
                let sessionID = sessions[location.sessionIndex].id
                if let sendID = activeSendIDs[sessionID] {
                    setSendTask(task, sessionID: sessionID, sendID: sendID)
                    return task
                }
            }
            await Task.yield()
        }
        return task
    }

    func regressionMemoryText() -> String {
        (try? memoryStore.load()) ?? ""
    }

    /// 2026-10-22 第 54 条：在会话末尾接上新的一问和一条等着写的回答，下一轮请求就能看到上一轮的工具记录。
    func regressionAppendTurn(sessionID: UUID, user: ChatMessage, assistant: ChatMessage) {
        guard let index = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        var session = sessions[index]
        session.messages.append(user)
        session.messages.append(assistant)
        // 和正式发送一样更新时间，数据库才认这是新的一版。
        touchSession(&session)
        sessions[index] = session
    }

    /// 10-23 第三轮：直接改一条消息（工具这一步做完了），像正式流程一样标记内容变了，列表会重画那一行。
    func regressionUpdateMessage(id: UUID, _ change: (inout ChatMessage) -> Void) {
        guard let location = messageLocation(id: id) else { return }
        var session = sessions[location.sessionIndex]
        change(&session.messages[location.messageIndex])
        session.messages[location.messageIndex].markContentChanged()
        touchSession(&session)
        sessions[location.sessionIndex] = session
    }

    func regressionSession(_ id: UUID) -> ChatSession? {
        sessions.first(where: { $0.id == id })
    }

    /// 第 183 条（11-13）：自动标题生成好了（不等回答）、开 App 时补上存着没用上的。
    func regressionFinishAutomaticTitle(sessionID: UUID, title: String?) {
        finishAutomaticTitleGeneration(sessionID: sessionID, title: title)
    }

    func regressionCommitPendingTitle(sessionID: UUID) -> Bool {
        commitPendingAutomaticTitleIfReady(for: sessionID)
    }

    /// 第 73 条：按开 App 的办法准备对话（只有最上面的空对话、输入框没字才接着用；新对话用最后一次请求的设置）。
    func regressionPrepareLaunch(storedSelectedSessionID: UUID?) -> Bool {
        prepareLaunchSession(storedSelectedSessionID: storedSelectedSessionID, fallbackConfiguration: settings.activeConfiguration)
    }

    func regressionStoredComposerDrafts() -> [UUID: String] {
        persistence.loadComposerDrafts()
    }

    func regressionLastRequestSettings() -> ConversationSettings? {
        persistence.loadLastRequestConversationSettings()
    }

    /// 给 nil 就删掉（测试用完放回原样）。
    func regressionSetLastRequestSettings(_ value: ConversationSettings?) {
        if let value {
            persistence.saveLastRequestConversationSettings(value)
        } else {
            UserDefaults.standard.removeObject(forKey: "wenxia.lastRequestConversationSettings.v1")
        }
    }

    /// 第 76 条：工具清单、给不给查工具记录（都是私有的，测试从这里看）。
    func regressionToolNames(for context: ModelContext, advanced: Bool = false, toolHistory: Bool = false) -> [String] {
        memoryTools(for: context, configuration: regressionOfflineConfiguration(), memoryToolsEnabled: false,
                    advancedToolsEnabled: advanced, toolHistoryEnabled: toolHistory).map(\.name)
    }

    /// 第 104 条③：压缩请求照平时发送建（私有的，测试从这里拿）。
    func regressionCompactionRequest(_ session: ChatSession, configuration: APIConfiguration) -> CompactionRequest {
        compactionRequest(session: session, configuration: configuration, apiKey: "offline-unused")
    }

    func regressionOffersToolHistory(_ session: ChatSession, otherTools: Bool) -> Bool {
        shouldOfferToolHistoryLookup(session: session, isToolCompatibleProtocol: true, otherToolsOffered: otherTools)
    }

    /// 2026-10-04 重试分开：离线配置（草稿形式，不触发参数探测；给了上下文窗口，不触发窗口探测）。
    func regressionOfflineConfiguration() -> APIConfiguration {
        var configuration = APIConfiguration(name: "offline", baseURL: "https://replay.invalid/v1",
            model: "offline", instructions: "", protocolMode: .chatCompletions,
            memoryMode: .manualTranscript, streamResponses: true, temperature: 1)
        configuration.contextWindowTokens = 128_000
        configurationDrafts[configuration.id] = ConfigurationDraft(configuration: configuration, apiKey: "offline-unused")
        return configuration
    }

    /// AI 气泡下的重试能不能只重写最后一批工具后面的回答（与 `retryMessage` 用同一个判断）。
    func regressionCanRetryAfterTools(assistantID: UUID) -> Bool {
        guard let location = messageLocation(id: assistantID) else { return false }
        let session = sessions[location.sessionIndex]
        return toolContinuationPlan(for: session.messages[location.messageIndex], in: session,
                                    configuration: regressionOfflineConfiguration()) != nil
    }

    /// 走真实的"只重写工具后面的回答"（新版本、复制工具记录、startSend 全程），只把配置换成离线的。
    func regressionRetryAfterTools(assistantID: UUID) -> Bool {
        guard let location = messageLocation(id: assistantID) else { return false }
        let session = sessions[location.sessionIndex]
        let configuration = regressionOfflineConfiguration()
        guard let plan = toolContinuationPlan(for: session.messages[location.messageIndex], in: session,
                                              configuration: configuration) else { return false }
        startRetryAfterToolBatch(id: assistantID, plan: plan, configuration: configuration,
                                     apiKeySnapshot: "offline-unused")
        return true
    }

    func regressionToolRecords(assistantID: UUID) -> [ToolInteractionRecord] {
        guard let location = messageLocation(id: assistantID) else { return [] }
        return sessions[location.sessionIndex].toolInteractions.filter { $0.assistantMessageID == assistantID }
    }

    func regressionActiveBranchToolRecords(assistantID: UUID) -> [ToolInteractionRecord] {
        guard let location = messageLocation(id: assistantID) else { return [] }
        return sessions[location.sessionIndex].activeBranchToolInteractions.filter { $0.assistantMessageID == assistantID }
    }

    /// 模拟修 Q 之前存下的旧记录：没有原样的调用。
    func regressionDropReplayCalls(assistantID: UUID) {
        guard let location = messageLocation(id: assistantID) else { return }
        for index in sessions[location.sessionIndex].toolInteractions.indices
            where sessions[location.sessionIndex].toolInteractions[index].assistantMessageID == assistantID {
            sessions[location.sessionIndex].toolInteractions[index].replayCall = nil
        }
    }

    func regressionToolRef(recordID: UUID) -> String? {
        guard let session = selectedSession else { return nil }
        return session.referenceLedger.entry(targetUUID: recordID, type: .tool)?.shortID
    }

    /// 2026-10-04 撤销记忆：这个会话改用离线配置，整轮重来走真实的 retryAssistantMessage → startSend。
    /// 第 336 条真杀进程测试：当前选中的对话换成离线配置、开 Agent 工具（正式发送那条路，配置也设成当前的）。
    func regressionPrepareKillSession(_ configuration: APIConfiguration) -> UUID? {
        guard let id = selectedSessionID, let index = sessions.firstIndex(where: { $0.id == id }) else { return nil }
        if !settings.configurations.contains(where: { $0.id == configuration.id }) {
            settings.configurations.append(configuration)
        }
        settings.activeConfigurationID = configuration.id
        if sessions[index].conversationSettings?.configurationID != configuration.id
            || sessions[index].conversationSettings?.advancedToolsEnabled != true {
            sessions[index].conversationSettings = ConversationSettings(configuration: configuration, advancedToolsEnabled: true)
        }
        return id
    }

    func regressionBindOfflineConfiguration(sessionID: UUID) {
        let configuration = regressionOfflineConfiguration()
        settings.configurations.append(configuration)
        guard let index = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        sessions[index].conversationSettings = ConversationSettings(configuration: configuration)
    }

    /// 第 79 条：附件上限测试。离线配置换地址（百炼 dashscope 地址上限小）、定窗口（0 = 查不到窗口），关掉长期记忆、自动压缩打开。
    func regressionTuneOfflineConfiguration(sessionID: UUID, baseURL: String, contextWindowTokens: Int) {
        guard let index = sessions.firstIndex(where: { $0.id == sessionID }),
              let id = sessions[index].conversationSettings?.configurationID,
              let configurationIndex = settings.configurations.firstIndex(where: { $0.id == id }) else { return }
        settings.configurations[configurationIndex].baseURL = baseURL
        settings.configurations[configurationIndex].contextWindowTokens = contextWindowTokens
        sessions[index].conversationSettings?.contextWindowTokens = contextWindowTokens
        sessions[index].conversationSettings?.longTermMemoryEnabled = false
        sessions[index].conversationSettings?.contextCompactionMode = .automatic
        if var draft = configurationDrafts[id] {
            draft.configuration = settings.configurations[configurationIndex]
            configurationDrafts[id] = draft
        }
    }

    /// 第 111 条：把一个正式（不是草稿）配置放进设置、绑到这个对话上，好测对话设置里的手动选择。
    func regressionBindConfiguration(_ configuration: APIConfiguration, sessionID: UUID) {
        settings.configurations.append(configuration)
        guard let index = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        sessions[index].conversationSettings = ConversationSettings(configuration: configuration)
    }

    /// 第 112 条：走工具流式那条路（`streamToolResponse`），请求格式、模型、计划里的最大输出长度可换；配置先放进设置，学到的上限记得下来。
    func regressionToolStream(assistantID: UUID, configuration: APIConfiguration, maxTokens: Int?) async throws -> ClientResult {
        guard let location = messageLocation(id: assistantID) else { throw APIError.invalidResponse }
        let session = sessions[location.sessionIndex]
        guard let sendID = registerSendOperation(sessionID: session.id, assistantID: assistantID) else {
            throw APIError.invalidResponse
        }
        defer {
            if activeSendIDs[session.id] == sendID { stopStreamingPersistence(for: session.id) }
            finishSendOperation(sessionID: session.id, sendID: sendID)
        }
        if !settings.configurations.contains(where: { $0.id == configuration.id }) {
            settings.configurations.append(configuration)
        }
        guard await beginGenerationPersistence(session: session, assistantID: assistantID) == nil else {
            throw APIError.invalidResponse
        }
        var request = ChatRequest(prompt: "Offline replay")
        request.parameterPlan.maxTokens = maxTokens
        let context = ModelContext(systemInstruction: "", recentMessages: [], currentRequest: request,
            shouldUsePreviousResponseID: false, previousResponseID: nil, referenceLedger: .init())
        let response = try await streamToolResponse(request: request, sessionSnapshot: session,
            configurationSnapshot: configuration, apiKeySnapshot: "offline-unused",
            modelContext: context, tools: [], existingReasoningText: "", assistantID: assistantID, sendID: sendID)
        updateAssistantResult(id: assistantID, result: response.result)
        _ = await finishGenerationPersistenceIfNeededAsync(assistantID: assistantID,
            sessionID: session.id, status: ConversationDatabase.GenerationStatus.finished)
        return response.result
    }

    /// 第 79、80 条：让离线模型"能看图"，好测加图、压图。
    func regressionAllowImages(sessionID: UUID) {
        guard let session = sessions.first(where: { $0.id == sessionID }) else { return }
        let configuration = effectiveConfiguration(for: session).providerCompatibleConfiguration
        let key = ModelKey(configID: configuration.id, baseURL: configuration.baseURL,
                           protocolMode: configuration.protocolMode, model: configuration.model)
        parameterSupport.recordFeatureProbe(imageInput: .supported, key)
    }

    func regressionWaitForPendingAttachments() async {
        for _ in 0..<600 {
            if !pendingAttachmentParsingStates.values.contains(where: { $0 == .parsing || $0 == .compressing || $0 == .copying }),
               pendingImageFitTasks.isEmpty, pendingAttachmentParsingTasks.isEmpty, pendingFolderCopyTasks.isEmpty { return }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    func regressionClearPendingAttachments() {
        for attachment in pendingAttachments { removePendingAttachment(attachment) }
        attachmentErrorMessage = nil
        attachmentLimitSheet = nil
    }

    func regressionPrepareMemoryStore() {
        try? memoryStore.prepareStorage()
    }

    func regressionMemoryEntries() -> [PersistentMemoryItem] {
        (try? memoryStore.snapshot().entries) ?? []
    }

    func regressionMemoryChanges() -> [ConversationDatabase.MemoryChange] {
        memoryStore.changes()
    }

    func regressionMemoryUndoCount(assistantID: UUID) -> Int {
        memoryUndoPlan(for: assistantID)?.entryIDs.count ?? 0
    }

    /// 第 104 条起这些说明不进系统提示，只在查工具记录的结果里（memory_state）给，每条一行。
    func regressionMemoryNotesText() -> String {
        selectedSession.map { memoryChangeNotes(for: $0).values.sorted().joined(separator: "\n") } ?? ""
    }

    func regressionSetAsksBeforeUndoingMemory(_ asks: Bool) {
        settings.asksBeforeUndoingMemory = asks
    }

    func regressionSetUndoesMemoryOnRetry(_ undoes: Bool) {
        settings.undoesMemoryOnRetry = undoes
    }

    func regressionIsSending(assistantID: UUID) -> Bool {
        guard let location = messageLocation(id: assistantID) else { return false }
        return isSending(sessionID: sessions[location.sessionIndex].id)
    }

    /// 工具那一行已经开始、还没写进去就被打断：记录停在第 0 个，再走点停止时同一段收尾。
    func regressionInterruptBeforeToolCommit(assistantID: UUID, toolCall: ToolCall) -> InterruptedToolRecovery? {
        appendToolProcessSegments(id: assistantID, toolCalls: [toolCall])
        markRunningToolRecoveryPending(assistantID: assistantID)
        return regressionInterruptedToolRecovery(assistantID: assistantID, toolCalls: [toolCall], completedResults: [])
    }
}

/// 第 75 条：回归副本里浏览器技能默认当作读过（老测试直接调浏览器工具）；nil = 照聊天记录真算。
enum RegressionBrowserSkill { nonisolated(unsafe) static var forced: Bool? = true }

/// 回归工具循环最后一次抛出的错误（本机压测连不上服务时据此报原因）。
@MainActor enum RegressionToolLoopProbe { static var lastError: String? }

extension ChatStore {
    /// 第 90 条：跑一遍开 App 选对话那一步（真的提交），返回期间收藏、设置、参数表一共写了几次；
    /// 第 339 条起新建对话只存新的那一个（也不写这三样）；最后直接存一次设置做对照（写 3 次，证明计数是通的）。
    func regressionLaunchAppSettingsWrites() -> (committed: Bool, launchWrites: Int, createWrites: Int, controlWrites: Int) {
        let before = persistence.debugAppSettingsWriteCount
        let committed = prepareLaunchSession(
            storedSelectedSessionID: nil,
            fallbackConfiguration: settings.activeConfiguration
        )
        let afterLaunch = persistence.debugAppSettingsWriteCount
        _ = createSession()
        let afterCreate = persistence.debugAppSettingsWriteCount
        persistAppSettings()
        return (committed, afterLaunch - before, afterCreate - afterLaunch, persistence.debugAppSettingsWriteCount - afterCreate)
    }
}
