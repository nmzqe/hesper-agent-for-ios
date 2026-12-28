import Foundation

struct ChatCompletionsAPIClient: Sendable {
    private let transport = HTTPTransport()

    func send(
        request chatRequest: ChatRequest,
        session: ChatSession,
        configuration: APIConfiguration,
        apiKey: String,
        modelContext: ModelContext? = nil,
        tools: [ToolDefinition] = []
    ) async throws -> ClientResult {
        var request = try transport.makeOpenAIRequest(
            configuration: configuration,
            apiKey: apiKey,
            path: APIProtocolMode.chatCompletions.path
        )
        var reasoningOptions = Self.reasoningOptions(
            for: chatRequest,
            configuration: configuration,
            hasTools: !tools.isEmpty
        )
        var hasRetriedWithoutReasoningOptions = false
        var responseData: Data?

        while true {
            request.httpBody = try JSONEncoder.modelRequest().encode(
                makeBody(
                    request: chatRequest,
                    session: session,
                    configuration: configuration,
                    stream: false,
                    modelContext: modelContext,
                    tools: tools,
                    reasoningOptions: reasoningOptions
                )
            )

            do {
                let (data, response) = try await ProviderNetwork.data(for: request)
                try transport.validate(response, data: data)
                responseData = data
                break
            } catch {
                guard reasoningOptions != nil,
                      !hasRetriedWithoutReasoningOptions,
                      Self.shouldRetryWithoutReasoningOptions(error) else {
                    throw error
                }
                reasoningOptions = nil
                hasRetriedWithoutReasoningOptions = true
            }
        }

        guard let data = responseData else {
            throw APIError.invalidResponse
        }

        let decoded = try JSONDecoder().decode(ChatCompletionsResponse.self, from: data)
        guard let message = decoded.choices.first?.message else {
            throw APIError.emptyResponse
        }

        let text = message.displayText.trimmingCharacters(in: .whitespacesAndNewlines)
        let reasoningText = message.reasoningText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !reasoningText.isEmpty || !message.toolCalls.isEmpty else {
            throw APIError.emptyResponse
        }
        return ClientResult(
            text: text,
            reasoningText: reasoningText,
            responseID: nil,
            usage: decoded.usage?.clientUsage,
            hasReasoningContent: !reasoningText.isEmpty,
            toolCalls: message.toolCalls.map(\.toolCall)
        )
    }

    func stream(
        request chatRequest: ChatRequest,
        session: ChatSession,
        configuration: APIConfiguration,
        apiKey: String,
        modelContext: ModelContext? = nil,
        tools: [ToolDefinition] = [],
        continuation: AsyncThrowingStream<ClientStreamEvent, Error>.Continuation
    ) async throws {
        var request = try transport.makeOpenAIRequest(
            configuration: configuration,
            apiKey: apiKey,
            path: APIProtocolMode.chatCompletions.path
        )
        let decoder = JSONDecoder()
        let deltaBuffer = StreamingDeltaBuffer(continuation: continuation)
        let toolCallAccumulator = StreamedToolCallAccumulator()
        let inlineReasoningParser = InlineReasoningTagParser()
        defer {
            let pending = inlineReasoningParser.finish()
            if !pending.reasoning.isEmpty {
                deltaBuffer.yieldReasoning(pending.reasoning)
            }
            if !pending.text.isEmpty {
                deltaBuffer.yieldText(pending.text)
            }
            deltaBuffer.flush()
            for toolCall in toolCallAccumulator.completedCalls() {
                continuation.yield(.toolCall(toolCall))
            }
        }
        var reasoningOptions = Self.reasoningOptions(
            for: chatRequest,
            configuration: configuration,
            hasTools: !tools.isEmpty
        )
        var hasRetriedWithoutReasoningOptions = false

        while true {
            let didYieldFromAttempt = LockedBoolean()
            request.httpBody = try JSONEncoder.modelRequest().encode(
                makeBody(
                    request: chatRequest,
                    session: session,
                    configuration: configuration,
                    stream: true,
                    modelContext: modelContext,
                    tools: tools,
                    reasoningOptions: reasoningOptions
                )
            )

            do {
                try await transport.readServerSentEvents(request: request) { eventName, data in
                    if eventName == "error" {
                        let body = String(data: data, encoding: .utf8) ?? ""
                        throw APIError.httpStatus(500, body)
                    }

                    guard eventName.isEmpty || eventName == "message" else {
                        return
                    }

                    if String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) == "[DONE]" {
                        return
                    }

                    if let streamError = Self.streamError(from: data) {
                        throw streamError
                    }

                    guard let chunk = try? decoder.decode(ChatCompletionsChunk.self, from: data) else {
                        return
                    }
                    // 用量可能单独一块、choices 为空（OpenAI、百炼兼容模式带 include_usage 时），不能跟着 delta 走。
                    if let usage = chunk.usage, usage.clientUsage.hasCounts {
                        didYieldFromAttempt.setTrue()
                        deltaBuffer.yieldEvent(.tokenUsage(usage.clientUsage))
                    }
                    if let delta = chunk.choices.first?.delta {
                        if let reasoningText = delta.reasoningText, !reasoningText.isEmpty {
                            didYieldFromAttempt.setTrue()
                            deltaBuffer.yieldReasoning(reasoningText)
                        }
                        if let outputText = delta.outputText, !outputText.isEmpty {
                            let parsed = inlineReasoningParser.consume(outputText)
                            if !parsed.reasoning.isEmpty {
                                didYieldFromAttempt.setTrue()
                                deltaBuffer.yieldReasoning(parsed.reasoning)
                            }
                            if !parsed.text.isEmpty {
                                didYieldFromAttempt.setTrue()
                                deltaBuffer.yieldText(parsed.text)
                            }
                        }
                        for toolCallDelta in delta.toolCalls {
                            didYieldFromAttempt.setTrue()
                            toolCallAccumulator.append(
                                index: toolCallDelta.index,
                                id: toolCallDelta.id,
                                name: toolCallDelta.function?.name,
                                arguments: toolCallDelta.function?.arguments
                            )
                        }
                    }
                }
                break
            } catch {
                guard reasoningOptions != nil,
                      !hasRetriedWithoutReasoningOptions,
                      !didYieldFromAttempt.value,
                      Self.shouldRetryWithoutReasoningOptions(error) else {
                    throw error
                }
                reasoningOptions = nil
                hasRetriedWithoutReasoningOptions = true
            }
        }
    }

    private func makeBody(
        request: ChatRequest,
        session: ChatSession,
        configuration: APIConfiguration,
        stream: Bool,
        modelContext: ModelContext? = nil,
        tools: [ToolDefinition] = [],
        reasoningOptions: ChatReasoningRequestOptions? = nil
    ) -> ChatCompletionsRequest {
        let plan = request.parameterPlan
        let webSearchStrategy = configuration.nativeWebSearchEnabled
            ? configuration.nativeWebSearchStrategy
            : nil
        var requestTools = tools.map(ChatTool.init(definition:))
        if webSearchStrategy == .chatCompletionsGLMWebSearchTool {
            requestTools.insert(.glmWebSearch, at: 0)
        } else if webSearchStrategy == .chatCompletionsBaichuanWebSearchTool {
            requestTools.insert(.baichuanWebSearch, at: 0)
        } else if webSearchStrategy == .chatCompletionsWebSearchTool {
            requestTools.insert(.genericWebSearch, at: 0)
        } else if webSearchStrategy == .chatCompletionsOpenRouterWebSearchTool {
            requestTools.insert(.openRouterWebSearch, at: 0)
        }
        let maxTokens: Int?
        let maxCompletionTokens: Int?
        switch configuration.chatCompletionsOutputTokenField {
        case .maxTokens:
            maxTokens = plan.maxTokens
            maxCompletionTokens = nil
        case .maxCompletionTokens:
            maxTokens = nil
            maxCompletionTokens = plan.maxTokens
        }
        return ChatCompletionsRequest(
            model: configuration.model,
            messages: buildMessages(
                request: request,
                session: session,
                configuration: configuration,
                modelContext: modelContext
            ),
            stream: stream,
            streamOptions: stream && StreamUsageOptionCatalog.matches(configuration)
                ? ChatStreamOptions(includeUsage: true)
                : nil,
            webSearchOptions: Self.webSearchOptions(for: webSearchStrategy),
            enableSearch: webSearchStrategy == .chatCompletionsEnableSearch ? true : nil,
            enableWebSearch: webSearchStrategy == .chatCompletionsEnableWebSearch ? true : nil,
            webSearch: Self.webSearchField(for: webSearchStrategy),
            enableEnhancement: webSearchStrategy == .chatCompletionsHunyuanEnhancement ? true : nil,
            plugins: webSearchStrategy == .chatCompletionsOpenRouterWebPlugin ? [ChatPlugin(id: "web")] : nil,
            tools: requestTools.isEmpty ? nil : requestTools,
            toolChoice: requestTools.isEmpty ? nil : "auto",
            temperature: plan.temperature,
            topP: plan.topP,
            topK: plan.topK,
            minP: plan.minP,
            maxTokens: maxTokens,
            maxCompletionTokens: maxCompletionTokens,
            frequencyPenalty: plan.frequencyPenalty,
            presencePenalty: plan.presencePenalty,
            reasoningEffort: reasoningOptions?.rootReasoningEffort,
            enableThinking: reasoningOptions?.enableThinking,
            includeReasoning: reasoningOptions?.includeReasoning,
            reasoning: reasoningOptions?.reasoning,
            thinking: reasoningOptions?.thinking,
            reasoningSplit: reasoningOptions?.reasoningSplit
        )
    }

    /// `web_search_options`：OpenAI 是空对象 `{}`，腾讯 TokenHub 是 `{"enable": true}`（第 113 条）。
    private static func webSearchOptions(for strategy: NativeWebSearchStrategy?) -> ChatWebSearchSwitch? {
        switch strategy {
        case .chatCompletionsWebSearchOptions: return ChatWebSearchSwitch(enable: nil)
        case .chatCompletionsWebSearchOptionsEnable: return ChatWebSearchSwitch(enable: true)
        default: return nil
        }
    }

    /// `web_search`：有的接口是布尔 `true`，百度千帆是对象 `{"enable": true}`（第 113 条）。
    private static func webSearchField(for strategy: NativeWebSearchStrategy?) -> ChatWebSearchField? {
        switch strategy {
        case .chatCompletionsWebSearchBoolean: return .flag
        case .chatCompletionsWebSearchObject: return .enabledObject
        default: return nil
        }
    }

    private func buildMessages(
        request: ChatRequest,
        session: ChatSession,
        configuration: APIConfiguration,
        modelContext: ModelContext?
    ) -> [ChatCompletionMessage] {
        let context = modelContext ?? ModelContext(
            systemInstruction: configuration.instructions,
            recentMessages: session.messages,
            currentRequest: request,
            shouldUsePreviousResponseID: false,
            previousResponseID: nil,
            referenceLedger: session.referenceLedger
        )
        let formatter = ModelContextTextFormatter(referenceLedger: context.referenceLedger)
        let shouldEchoHistoricalReasoning = configuration.isOfficialMoonshotK3
        var messages = [ChatCompletionMessage(role: "system", text: context.systemInstruction)]
        let contextBlock = formatter.contextBlock(context)
        if !contextBlock.isEmpty {
            messages.append(ChatCompletionMessage(role: "user", text: contextBlock))
        }

        let shouldEchoReasoning = Self.shouldEchoToolReasoning(configuration: configuration)
        // 一批工具：模型那一轮的话 + 调用，再逐个结果；这一轮里的前几批和以前回答里的各批（第 104 条）都这样编。
        func roundMessages(_ round: ToolRound) -> [ChatCompletionMessage] {
            var out = [
                ChatCompletionMessage(
                    role: "assistant",
                    text: round.assistantText,
                    reasoningText: shouldEchoReasoning ? round.assistantReasoningText : "",
                    toolCalls: round.toolCalls.map(ChatCompletionToolCall.init(toolCall:))
                )
            ]
            out += round.toolResults.map {
                ChatCompletionMessage(role: "tool", text: $0.content, toolCallID: $0.toolCallID, name: $0.name)
            }
            out += round.toolResults.compactMap { result in
                guard let media = result.media else {
                    return nil
                }
                guard !media.attachment.isPDFAttachment else {
                    return nil
                }
                return ChatCompletionMessage(
                    role: "user",
                    parts: [
                        .text(media.modelLabel),
                        .imageURL(media.attachment.dataURL)
                    ]
                )
            }
            return out
        }

        for message in context.recentMessages where context.includesInHistory(message) {
            for round in context.historicalToolRounds[message.id] ?? [] {
                messages += roundMessages(round)
            }
            guard !message.text.isEmpty || !message.attachments.isEmpty else { continue }
            messages.append({
                let text = formatter.multimodalText(for: message)
                let orderedBlocks = context.historicalModelInputBlocks[message.id]
                if orderedBlocks != nil
                    || message.attachments.contains(where: { $0.kind == .image }) {
                    let parts = contentParts(
                        text: text,
                        attachments: message.attachments,
                        orderedBlocks: orderedBlocks,
                        includeTrailingAttachments: message.attachments.contains {
                            $0.kind == .image
                        }
                    )
                    return ChatCompletionMessage(role: message.role.rawValue, parts: parts)
                }
                let transcriptText = formatter.transcriptText(for: message)
                if shouldEchoHistoricalReasoning, message.role == .assistant {
                    // 各批的思考已经跟着那几批带过了，这里只带最后一批之后的。
                    let roundsReasoning = (context.historicalToolRounds[message.id] ?? []).map(\.assistantReasoningText).joined()
                    return ChatCompletionMessage(
                        role: message.role.rawValue,
                        text: transcriptText,
                        reasoningText: message.reasoningText.hasPrefix(roundsReasoning)
                            ? String(message.reasoningText.dropFirst(roundsReasoning.count))
                            : message.reasoningText,
                        toolCalls: []
                    )
                }
                return ChatCompletionMessage(
                    role: message.role.rawValue,
                    text: transcriptText
                )
            }())
        }

        if request.attachments.isEmpty {
            messages.append(ChatCompletionMessage(role: "user", text: request.prompt))
        } else {
            messages.append(ChatCompletionMessage(role: "user", parts: contentParts(for: request)))
        }

        for round in request.modelVisibleToolRounds {
            messages += roundMessages(round)
        }
        // 第 104 条④：百炼的显式缓存标在最后一条用户消息上（文档只写了 system、user 能带；内容要写成数组）。
        // 只这一次的说明在它后面，不标。
        if request.parameterPlan.explicitCache, Self.isDashScope(configuration),
           let index = messages.lastIndex(where: { $0.role == "user" }) {
            messages[index].markCacheBreakpoint()
        }
        if let note = context.trailingNote {
            messages.append(ChatCompletionMessage(role: "user", text: note))
        }

        return messages
    }

    /// 阿里百炼的地址（第 104 条④）：这个格式里只有它要带 `cache_control` 才建显式缓存，别家本来自动缓存，不带。
    static func isDashScope(_ configuration: APIConfiguration) -> Bool {
        let host = URL(string: configuration.baseURL)?.host?.lowercased() ?? ""
        return host.contains("dashscope") && host.hasSuffix(".aliyuncs.com")
    }

    /// 调工具时的思考要不要原样发回去。压缩后粗算用量也按它（第 206 条，`CompactionEngine.sentText`）。
    static func shouldEchoToolReasoning(configuration: APIConfiguration) -> Bool {
        let provider = configuration.name.lowercased()
        let baseURL = configuration.baseURL.lowercased()
        let model = configuration.model.lowercased()
        return provider.contains("deepseek")
            || baseURL.contains("deepseek")
            || model.contains("deepseek")
            || configuration.isOfficialMoonshotK3
    }

    private static func reasoningOptions(
        for request: ChatRequest,
        configuration: APIConfiguration,
        hasTools: Bool
    ) -> ChatReasoningRequestOptions? {
        if hasTools,
           configuration.isOfficialOpenAIEndpoint,
           configuration.model.lowercased().hasPrefix("gpt-5.6"),
           request.parameterPlan.reasoningRequest?.rootReasoningEffort != "none" {
            return ChatReasoningRequestOptions.make(
                from: ReasoningRequestResolver.resolve(
                    strategy: .openAIChatEffort,
                    effort: .none
                )
            )
        }
        return ChatReasoningRequestOptions.make(from: request.parameterPlan.reasoningRequest)
    }

    private func contentParts(for request: ChatRequest) -> [ChatContentPart] {
        contentParts(
            text: request.prompt,
            attachments: request.attachments,
            orderedBlocks: request.modelInputBlocks,
            includeTrailingAttachments: true
        )
    }

    private func contentParts(
        text: String,
        attachments: [ChatAttachment],
        orderedBlocks: [ModelInputContentBlock]?,
        includeTrailingAttachments: Bool
    ) -> [ChatContentPart] {
        var blocks = orderedBlocks ?? {
            var fallback: [ModelInputContentBlock] = []
            if !text.isEmpty {
                fallback.append(.text(text))
            }
            fallback += attachments
                .filter { !$0.isPDFAttachment }
                .map(ModelInputContentBlock.attachment)
            return fallback
        }()
        if orderedBlocks != nil, includeTrailingAttachments {
            blocks += attachments
                .filter { !$0.isPDFAttachment && !$0.isPDFDerivedImage }
                .map(ModelInputContentBlock.attachment)
        }
        return blocks.compactMap { block in
            switch block {
            case let .text(value):
                guard !value.isEmpty else { return nil }
                return .text(value)
            case let .attachment(attachment):
                guard !attachment.isPDFAttachment else { return nil }
                switch attachment.kind {
                case .image:
                    return .imageURL(attachment.dataURL)
                case .file:
                    return .file(filename: attachment.displayName, fileData: attachment.dataURL)
                }
            }
        }
    }

    private static func streamError(from data: Data) -> APIError? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let error = object["error"] as? [String: Any] else {
            return nil
        }

        let code = (error["code"] as? Int)
            ?? (error["code"] as? NSNumber)?.intValue
            ?? 500
        let body = String(data: data, encoding: .utf8) ?? ""
        return APIError.httpStatus(code, body)
    }

    private static func shouldRetryWithoutReasoningOptions(_ error: Error) -> Bool {
        guard case let APIError.httpStatus(code, body) = error, code == 400 || code == 500 else {
            return false
        }

        let lower = body.lowercased()
        guard lower.contains("enable_thinking")
                || lower.contains("include_reasoning")
                || lower.contains("\"reasoning\"")
                || lower.contains("'reasoning'")
                || lower.contains("reasoning object")
                || lower.contains("thinking")
                || lower.contains("reasoning_split")
                || lower.contains("reasoning_details")
                || lower.contains("reasoning_content")
                || lower.contains("reasoning tokens") else {
            return false
        }

        return lower.contains("unsupported")
            || lower.contains("unknown")
            || lower.contains("unrecognized")
            || lower.contains("unexpected")
            || lower.contains("invalid")
            || lower.contains("not support")
            || lower.contains("not_supported")
    }
}

/// `{}` 或 `{"enable": true}`。
private struct ChatWebSearchSwitch: Encodable {
    let enable: Bool?
}

private enum ChatWebSearchField: Encodable {
    case flag
    case enabledObject

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .flag:
            try container.encode(true)
        case .enabledObject:
            try container.encode(ChatWebSearchSwitch(enable: true))
        }
    }
}

private struct ChatPlugin: Encodable {
    let id: String
}

private final class LockedBoolean: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = false

    var value: Bool {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func setTrue() {
        lock.lock()
        storage = true
        lock.unlock()
    }
}

private struct ChatReasoningRequestOptions: Encodable {
    let rootReasoningEffort: String?
    let enableThinking: Bool?
    let includeReasoning: Bool?
    let reasoning: ReasoningRequestOption?
    let thinking: ThinkingRequestOption?
    let reasoningSplit: Bool?

    static func make(from request: ResolvedReasoningRequest?) -> ChatReasoningRequestOptions? {
        guard let request else {
            return nil
        }
        return ChatReasoningRequestOptions(
            rootReasoningEffort: request.rootReasoningEffort,
            enableThinking: request.enableThinking,
            includeReasoning: nil,
            reasoning: request.reasoningObjectEffort != nil || request.reasoningObjectEnabled != nil
                ? ReasoningRequestOption(
                    enabled: request.reasoningObjectEnabled,
                    effort: request.reasoningObjectEffort
                )
                : nil,
            thinking: request.thinkingType != nil || request.thinkingBudgetTokens != nil
                ? ThinkingRequestOption(
                    type: request.thinkingType,
                    budgetTokens: request.thinkingBudgetTokens
                )
                : nil,
            reasoningSplit: nil
        )
    }
}

private struct ChatCompletionsRequest: Encodable {
    let model: String
    let messages: [ChatCompletionMessage]
    let stream: Bool
    let streamOptions: ChatStreamOptions?
    let webSearchOptions: ChatWebSearchSwitch?
    let enableSearch: Bool?
    let enableWebSearch: Bool?
    let webSearch: ChatWebSearchField?
    let enableEnhancement: Bool?
    let plugins: [ChatPlugin]?
    let tools: [ChatTool]?
    let toolChoice: String?
    let temperature: Double?
    let topP: Double?
    let topK: Int?
    let minP: Double?
    let maxTokens: Int?
    let maxCompletionTokens: Int?
    let frequencyPenalty: Double?
    let presencePenalty: Double?
    let reasoningEffort: String?
    let enableThinking: Bool?
    let includeReasoning: Bool?
    let reasoning: ReasoningRequestOption?
    let thinking: ThinkingRequestOption?
    let reasoningSplit: Bool?

    enum CodingKeys: String, CodingKey {
        case model
        case messages
        case stream
        case streamOptions = "stream_options"
        case webSearchOptions = "web_search_options"
        case enableSearch = "enable_search"
        case enableWebSearch = "enable_web_search"
        case webSearch = "web_search"
        case enableEnhancement = "enable_enhancement"
        case plugins
        case tools
        case toolChoice = "tool_choice"
        case temperature
        case topP = "top_p"
        case topK = "top_k"
        case minP = "min_p"
        case maxTokens = "max_tokens"
        case maxCompletionTokens = "max_completion_tokens"
        case frequencyPenalty = "frequency_penalty"
        case presencePenalty = "presence_penalty"
        case reasoningEffort = "reasoning_effort"
        case enableThinking = "enable_thinking"
        case includeReasoning = "include_reasoning"
        case reasoning
        case thinking
        case reasoningSplit = "reasoning_split"
    }
}

private struct ReasoningRequestOption: Encodable {
    let enabled: Bool?
    let effort: String?
}

private struct ThinkingRequestOption: Encodable {
    let type: String?
    let budgetTokens: Int?

    enum CodingKeys: String, CodingKey {
        case type
        case budgetTokens = "budget_tokens"
    }
}

private struct ChatCompletionMessage: Codable {
    let role: String
    var content: ChatCompletionContent
    let reasoningText: String
    let toolCalls: [ChatCompletionToolCall]
    let toolCallID: String?
    let name: String?

    var displayText: String {
        ChatReasoningTagExtractor.split(content.displayText).text
    }

    /// 显式缓存（第 104 条④）：最后一段文字带 `cache_control`；没有文字就不标。
    mutating func markCacheBreakpoint() {
        var parts: [ChatContentPart]
        switch content {
        case let .text(text):
            guard !text.isEmpty else { return }
            parts = [.text(text)]
        case let .parts(existing):
            parts = existing
        }
        guard let index = parts.lastIndex(where: { $0.type == "text" }) else { return }
        parts[index].cacheControl = ChatCacheControl()
        content = .parts(parts)
    }

    init(role: String, text: String) {
        self.role = role
        content = .text(text)
        reasoningText = ""
        toolCalls = []
        toolCallID = nil
        name = nil
    }

    init(role: String, parts: [ChatContentPart]) {
        self.role = role
        content = .parts(parts)
        reasoningText = ""
        toolCalls = []
        toolCallID = nil
        name = nil
    }

    init(
        role: String,
        text: String,
        reasoningText: String = "",
        toolCalls: [ChatCompletionToolCall]
    ) {
        self.role = role
        content = .text(text)
        self.reasoningText = reasoningText
        self.toolCalls = toolCalls
        toolCallID = nil
        name = nil
    }

    init(role: String, text: String, toolCallID: String, name: String) {
        self.role = role
        content = .text(text)
        reasoningText = ""
        toolCalls = []
        self.toolCallID = toolCallID
        self.name = name
    }

    enum CodingKeys: String, CodingKey {
        case role
        case content
        case reasoningContent = "reasoning_content"
        case reasoning
        case reasoningTextValue = "reasoning_text"
        case reasoningDelta = "reasoning_delta"
        case reasoningDetails = "reasoning_details"
        case thinking
        case thinkingContent = "thinking_content"
        case thinkingDelta = "thinking_delta"
        case thoughts
        case thought
        case analysis
        case toolCalls = "tool_calls"
        case toolCallID = "tool_call_id"
        case name
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        role = try container.decode(String.self, forKey: .role)
        content = try container.decode(ChatCompletionContent.self, forKey: .content)
        let fieldReasoning = ChatReasoningTextExtractor.reasoningText(from: [
            container.decodeJSONValueIfPresent(forKey: .reasoningContent),
            container.decodeJSONValueIfPresent(forKey: .reasoning),
            container.decodeJSONValueIfPresent(forKey: .reasoningTextValue),
            container.decodeJSONValueIfPresent(forKey: .reasoningDelta),
            container.decodeJSONValueIfPresent(forKey: .reasoningDetails),
            container.decodeJSONValueIfPresent(forKey: .thinking),
            container.decodeJSONValueIfPresent(forKey: .thinkingContent),
            container.decodeJSONValueIfPresent(forKey: .thinkingDelta),
            container.decodeJSONValueIfPresent(forKey: .thoughts),
            container.decodeJSONValueIfPresent(forKey: .thought),
            container.decodeJSONValueIfPresent(forKey: .analysis)
        ])
        let inlineReasoning = ChatReasoningTagExtractor.split(content.displayText).reasoning
        reasoningText = fieldReasoning + inlineReasoning
        toolCalls = try container.decodeIfPresent([ChatCompletionToolCall].self, forKey: .toolCalls) ?? []
        toolCallID = try container.decodeIfPresent(String.self, forKey: .toolCallID)
        name = try container.decodeIfPresent(String.self, forKey: .name)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(role, forKey: .role)
        try container.encode(content, forKey: .content)
        if !reasoningText.isEmpty {
            try container.encode(reasoningText, forKey: .reasoningContent)
        }
        if !toolCalls.isEmpty {
            try container.encode(toolCalls, forKey: .toolCalls)
        }
        try container.encodeIfPresent(toolCallID, forKey: .toolCallID)
        try container.encodeIfPresent(name, forKey: .name)
    }
}

private struct ChatTool: Encodable {
    let type: String
    let function: ChatToolFunction?
    let webSearch: ChatWebSearchOptions?

    init(definition: ToolDefinition) {
        type = "function"
        function = ChatToolFunction(
            name: definition.name,
            description: definition.description,
            parameters: definition.parameters
        )
        webSearch = nil
    }

    private init(type: String, function: ChatToolFunction?, webSearch: ChatWebSearchOptions?) {
        self.type = type
        self.function = function
        self.webSearch = webSearch
    }

    static let glmWebSearch = ChatTool(
        type: "web_search",
        function: nil,
        webSearch: ChatWebSearchOptions(
            enable: true,
            searchEngine: "search_pro",
            searchResult: true,
            searchMode: nil
        )
    )

    static let baichuanWebSearch = ChatTool(
        type: "web_search",
        function: nil,
        webSearch: ChatWebSearchOptions(
            enable: true,
            searchEngine: nil,
            searchResult: nil,
            searchMode: "performance_first"
        )
    )

    static let genericWebSearch = ChatTool(
        type: "web_search",
        function: nil,
        webSearch: nil
    )

    /// OpenRouter 服务端联网工具（第 113 条）。
    static let openRouterWebSearch = ChatTool(
        type: "openrouter:web_search",
        function: nil,
        webSearch: nil
    )

    enum CodingKeys: String, CodingKey {
        case type
        case function
        case webSearch = "web_search"
    }
}

private struct ChatToolFunction: Encodable {
    let name: String
    let description: String?
    let parameters: [String: JSONValue]?
}

private struct ChatWebSearchOptions: Encodable {
    let enable: Bool
    let searchEngine: String?
    let searchResult: Bool?
    let searchMode: String?

    enum CodingKeys: String, CodingKey {
        case enable
        case searchEngine = "search_engine"
        case searchResult = "search_result"
        case searchMode = "search_mode"
    }
}

private struct ChatCompletionToolCall: Codable {
    let id: String
    let type: String
    let function: ChatCompletionToolFunction

    var toolCall: ToolCall {
        ToolCall(id: id, name: function.name, argumentsJSON: function.arguments)
    }

    init(id: String, type: String, function: ChatCompletionToolFunction) {
        self.id = id
        self.type = type
        self.function = function
    }

    init(toolResult: ToolResult) {
        id = toolResult.toolCallID
        type = "function"
        function = ChatCompletionToolFunction(name: toolResult.name, arguments: "{}")
    }

    init(toolCall: ToolCall) {
        id = toolCall.id
        type = "function"
        function = ChatCompletionToolFunction(name: toolCall.name, arguments: toolCall.argumentsJSON)
    }
}

private struct ChatCompletionToolFunction: Codable {
    let name: String
    let arguments: String
}

private enum ChatCompletionContent: Codable {
    case text(String)
    case parts([ChatContentPart])

    var displayText: String {
        switch self {
        case let .text(text):
            return text
        case let .parts(parts):
            return parts.compactMap(\.text).joined()
        }
    }

    func encode(to encoder: Encoder) throws {
        switch self {
        case let .text(text):
            var container = encoder.singleValueContainer()
            try container.encode(text)
        case let .parts(parts):
            var container = encoder.singleValueContainer()
            try container.encode(parts)
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let text = try? container.decode(String.self) {
            self = .text(text)
        } else if let parts = try? container.decode([ChatContentPart].self) {
            self = .parts(parts)
        } else {
            self = .text("")
        }
    }
}

private struct ChatCompletionsResponse: Decodable {
    let choices: [ChatCompletionChoice]
    let usage: APIUsage?
}

private struct ChatStreamOptions: Encodable {
    let includeUsage: Bool

    enum CodingKeys: String, CodingKey {
        case includeUsage = "include_usage"
    }
}

private struct APIUsage: Decodable {
    let totalTokens: Int?
    let promptTokens: Int?
    let completionTokens: Int?
    let reasoningTokens: Int?
    /// 命中缓存的输入：OpenAI / 百炼 `prompt_tokens_details.cached_tokens`，DeepSeek 还有 `prompt_cache_hit_tokens`。
    let cachedTokens: Int?

    var clientUsage: ClientTokenUsage {
        ClientTokenUsage(
            inputTokenCount: promptTokens,
            outputTokenCount: completionTokens,
            reasoningTokenCount: reasoningTokens,
            totalTokenCount: totalTokens,
            cachedInputTokenCount: cachedTokens
        )
    }

    enum CodingKeys: String, CodingKey {
        case totalTokens
        case totalTokensSnake = "total_tokens"
        case promptTokens
        case promptTokensSnake = "prompt_tokens"
        case completionTokens
        case completionTokensSnake = "completion_tokens"
        case completionTokensDetails
        case completionTokensDetailsSnake = "completion_tokens_details"
        case promptTokensDetailsSnake = "prompt_tokens_details"
        case promptCacheHitTokens = "prompt_cache_hit_tokens"
    }

    private struct PromptTokenDetails: Decodable {
        let cachedTokens: Int?

        enum CodingKeys: String, CodingKey {
            case cachedTokens = "cached_tokens"
        }
    }

    private struct CompletionTokenDetails: Decodable {
        let reasoningTokens: Int?

        enum CodingKeys: String, CodingKey {
            case reasoningTokens
            case reasoningTokensSnake = "reasoning_tokens"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            reasoningTokens = try container.decodeIfPresent(Int.self, forKey: .reasoningTokensSnake)
                ?? container.decodeIfPresent(Int.self, forKey: .reasoningTokens)
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        totalTokens = try container.decodeIfPresent(Int.self, forKey: .totalTokensSnake)
            ?? container.decodeIfPresent(Int.self, forKey: .totalTokens)
        promptTokens = try container.decodeIfPresent(Int.self, forKey: .promptTokensSnake)
            ?? container.decodeIfPresent(Int.self, forKey: .promptTokens)
        completionTokens = try container.decodeIfPresent(Int.self, forKey: .completionTokensSnake)
            ?? container.decodeIfPresent(Int.self, forKey: .completionTokens)
        let completionDetails = try container.decodeIfPresent(
            CompletionTokenDetails.self,
            forKey: .completionTokensDetailsSnake
        ) ?? container.decodeIfPresent(CompletionTokenDetails.self, forKey: .completionTokensDetails)
        reasoningTokens = completionDetails?.reasoningTokens
        cachedTokens = try (container.decodeIfPresent(PromptTokenDetails.self, forKey: .promptTokensDetailsSnake))?.cachedTokens
            ?? container.decodeIfPresent(Int.self, forKey: .promptCacheHitTokens)
    }
}

private struct ChatCompletionChoice: Decodable {
    let message: ChatCompletionMessage
}

private struct ChatCompletionsChunk: Decodable {
    let choices: [ChatCompletionChunkChoice]
    let usage: APIUsage?

    enum CodingKeys: String, CodingKey {
        case choices
        case usage
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // 只带用量的最后一块可能没有 choices。
        choices = (try? container.decodeIfPresent([ChatCompletionChunkChoice].self, forKey: .choices)) ?? []
        usage = try? container.decodeIfPresent(APIUsage.self, forKey: .usage)
    }
}

private struct ChatCompletionChunkChoice: Decodable {
    let delta: ChatCompletionDelta
}

private struct ChatCompletionDelta: Decodable {
    let outputText: String?
    let reasoningText: String?
    let toolCalls: [ChatCompletionToolCallDelta]

    enum CodingKeys: String, CodingKey {
        case content
        case outputText = "output_text"
        case reasoningContent = "reasoning_content"
        case reasoning
        case reasoningTextValue = "reasoning_text"
        case reasoningDelta = "reasoning_delta"
        case reasoningDetails = "reasoning_details"
        case thinking
        case thinkingContent = "thinking_content"
        case thinkingDelta = "thinking_delta"
        case thoughts
        case thought
        case analysis
        case text
        case toolCalls = "tool_calls"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawOutputText = container.decodeFlexibleStringIfPresent(forKey: .content)
            ?? container.decodeFlexibleStringIfPresent(forKey: .outputText)
            ?? container.decodeFlexibleStringIfPresent(forKey: .text)
        let reasoning = ChatReasoningTextExtractor.reasoningText(from: [
            container.decodeJSONValueIfPresent(forKey: .reasoningContent),
            container.decodeJSONValueIfPresent(forKey: .reasoning),
            container.decodeJSONValueIfPresent(forKey: .reasoningTextValue),
            container.decodeJSONValueIfPresent(forKey: .reasoningDelta),
            container.decodeJSONValueIfPresent(forKey: .reasoningDetails),
            container.decodeJSONValueIfPresent(forKey: .thinking),
            container.decodeJSONValueIfPresent(forKey: .thinkingContent),
            container.decodeJSONValueIfPresent(forKey: .thinkingDelta),
            container.decodeJSONValueIfPresent(forKey: .thoughts),
            container.decodeJSONValueIfPresent(forKey: .thought),
            container.decodeJSONValueIfPresent(forKey: .analysis)
        ])
        reasoningText = reasoning.isEmpty ? nil : reasoning
        outputText = rawOutputText
        toolCalls = try container.decodeIfPresent([ChatCompletionToolCallDelta].self, forKey: .toolCalls) ?? []
    }
}

private struct ChatCompletionToolCallDelta: Decodable {
    let index: Int
    let id: String?
    let function: ChatCompletionToolFunctionDelta?
}

private struct ChatCompletionToolFunctionDelta: Decodable {
    let name: String?
    let arguments: String?
}

private final class InlineReasoningTagParser: @unchecked Sendable {
    private var scanner = ChatReasoningTagScanner()

    func consume(_ delta: String) -> (text: String, reasoning: String) {
        scanner.consume(delta)
    }

    func finish() -> (text: String, reasoning: String) {
        scanner.finish()
    }
}

private enum ChatReasoningTagExtractor {
    static func split(_ text: String) -> (text: String, reasoning: String) {
        var scanner = ChatReasoningTagScanner()
        let parsed = scanner.consume(text)
        let pending = scanner.finish()
        return (parsed.text + pending.text, parsed.reasoning + pending.reasoning)
    }
}

private struct ChatReasoningTagScanner {
    private enum State {
        case text
        case reasoning
    }

    private static let openTags = [
        "<REASONING_SCRATCHPAD>",
        "<think>",
        "<reasoning>",
        "<THINKING>",
        "<thinking>",
        "<thought>"
    ]
    private static let closeTags = [
        "</REASONING_SCRATCHPAD>",
        "</think>",
        "</reasoning>",
        "</THINKING>",
        "</thinking>",
        "</thought>"
    ]
    private static let maxTagLength = max(
        openTags.map(\.count).max() ?? 0,
        closeTags.map(\.count).max() ?? 0
    )

    private var state: State = .text
    private var buffer = ""
    private var visibleText = ""

    mutating func consume(_ delta: String) -> (text: String, reasoning: String) {
        guard !delta.isEmpty else {
            return ("", "")
        }

        buffer += delta
        var text = ""
        var reasoning = ""

        while !buffer.isEmpty {
            switch state {
            case .text:
                if let match = earliestTag(in: buffer, tags: Self.openTags, boundaryRequired: true) {
                    let prefix = String(buffer[..<match.range.lowerBound])
                    text += prefix
                    visibleText += prefix
                    buffer.removeSubrange(..<match.range.upperBound)
                    state = .reasoning
                    continue
                }

                if visibleText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   let closeMatch = earliestTag(in: buffer, tags: Self.closeTags, boundaryRequired: false) {
                    reasoning += String(buffer[..<closeMatch.range.lowerBound])
                    buffer.removeSubrange(..<closeMatch.range.upperBound)
                    continue
                }

                let safeLength = safePrefixLength(for: buffer, tags: Self.openTags)
                if safeLength > 0 {
                    let safe = String(buffer.prefix(safeLength))
                    text += safe
                    visibleText += safe
                    buffer.removeFirst(safeLength)
                    continue
                }
                return (text, reasoning)
            case .reasoning:
                if let match = earliestTag(in: buffer, tags: Self.closeTags, boundaryRequired: false) {
                    reasoning += String(buffer[..<match.range.lowerBound])
                    buffer.removeSubrange(..<match.range.upperBound)
                    state = .text
                    continue
                }

                let safeLength = safePrefixLength(for: buffer, tags: Self.closeTags)
                if safeLength > 0 {
                    reasoning += String(buffer.prefix(safeLength))
                    buffer.removeFirst(safeLength)
                    continue
                }
                return (text, reasoning)
            }
        }

        return (text, reasoning)
    }

    mutating func finish() -> (text: String, reasoning: String) {
        defer {
            state = .text
            buffer = ""
            visibleText = ""
        }

        switch state {
        case .text:
            return (buffer, "")
        case .reasoning:
            // If a stream ends while still inside a tag block, treat the buffered
            // fragment as reasoning. Providers that emit inline thinking usually
            // put it before the final answer; surfacing it as reasoning is less
            // confusing than leaking raw tags into the answer.
            return ("", buffer)
        }
    }

    private func earliestTag(
        in text: String,
        tags: [String],
        boundaryRequired: Bool
    ) -> (range: Range<String.Index>, tag: String)? {
        var best: (range: Range<String.Index>, tag: String)?
        for tag in tags {
            var searchRange = text.startIndex..<text.endIndex
            while let range = text.range(of: tag, range: searchRange) {
                if !boundaryRequired || isTagBoundary(text: text, at: range.lowerBound) {
                    if best == nil || range.lowerBound < best!.range.lowerBound {
                        best = (range, tag)
                    }
                    break
                }
                searchRange = range.upperBound..<text.endIndex
            }
        }
        return best
    }

    private func isTagBoundary(text: String, at index: String.Index) -> Bool {
        guard index != text.startIndex else {
            return visibleText.isEmpty || visibleText.hasSuffix("\n")
        }

        let prefix = text[..<index]
        if let newline = prefix.lastIndex(of: "\n") {
            return prefix[prefix.index(after: newline)...].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return (visibleText.isEmpty || visibleText.hasSuffix("\n"))
            && prefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func safePrefixLength(for text: String, tags: [String]) -> Int {
        let holdLength = tags.reduce(0) { partial, tag in
            max(partial, partialSuffixLength(text: text, tag: tag))
        }
        return max(0, text.count - holdLength)
    }

    private func partialSuffixLength(text: String, tag: String) -> Int {
        let maxLength = min(text.count, tag.count - 1)
        guard maxLength > 0 else {
            return 0
        }

        for length in stride(from: maxLength, through: 1, by: -1) {
            let suffix = String(text.suffix(length))
            if tag.hasPrefix(suffix) {
                return length
            }
        }
        return 0
    }
}

private enum ChatReasoningTextExtractor {
    private static let preferredObjectKeys = [
        "reasoning_content",
        "reasoning_text",
        "reasoning_delta",
        "thinking_content",
        "thinking_delta",
        "thinking",
        "thoughts",
        "thought",
        "analysis",
        "reasoning_details",
        "details",
        "message",
        "token",
        "delta",
        "text",
        "content",
        "summary"
    ]

    static func reasoningText(from values: [JSONValue?]) -> String {
        values.compactMap { $0 }
            .flatMap(fragments(from:))
            .filter { !$0.isEmpty }
            .joined()
    }

    private static func fragments(from value: JSONValue) -> [String] {
        switch value {
        case let .string(text):
            return text.isEmpty ? [] : [text]
        case let .array(values):
            return values.flatMap(fragments(from:))
        case let .object(object):
            var fragments: [String] = []
            for key in preferredObjectKeys {
                if let value = object[key] {
                    fragments += self.fragments(from: value)
                }
            }
            if fragments.isEmpty, let value = object["items"] ?? object["children"] {
                fragments += self.fragments(from: value)
            }
            return fragments
        case .number, .bool, .null:
            return []
        }
    }
}

private extension KeyedDecodingContainer {
    func decodeFlexibleStringIfPresent(forKey key: Key) -> String? {
        if let value = try? decodeIfPresent(String.self, forKey: key) {
            return value
        }
        guard let value = decodeJSONValueIfPresent(forKey: key) else {
            return nil
        }
        if case let .string(text) = value {
            return text
        }
        return nil
    }

    func decodeJSONValueIfPresent(forKey key: Key) -> JSONValue? {
        try? decodeIfPresent(JSONValue.self, forKey: key)
    }
}

private struct ChatContentPart: Codable {
    let type: String
    let text: String?
    let imageURL: ChatImageURL?
    let file: ChatFilePart?
    var cacheControl: ChatCacheControl? = nil

    static func text(_ text: String) -> ChatContentPart {
        ChatContentPart(type: "text", text: text, imageURL: nil, file: nil)
    }

    static func imageURL(_ url: String) -> ChatContentPart {
        ChatContentPart(type: "image_url", text: nil, imageURL: ChatImageURL(url: url), file: nil)
    }

    static func file(filename: String, fileData: String) -> ChatContentPart {
        ChatContentPart(type: "file", text: nil, imageURL: nil, file: ChatFilePart(filename: filename, fileData: fileData))
    }

    enum CodingKeys: String, CodingKey {
        case type
        case text
        case imageURL = "image_url"
        case file
        case cacheControl = "cache_control"
    }
}

private struct ChatCacheControl: Codable {
    var type = "ephemeral"
}

private struct ChatImageURL: Codable {
    let url: String
}

private struct ChatFilePart: Codable {
    let filename: String
    let fileData: String

    enum CodingKeys: String, CodingKey {
        case filename
        case fileData = "file_data"
    }
}
