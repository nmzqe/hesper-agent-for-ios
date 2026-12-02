import Foundation

/// 一次请求实际要发送的参数集合（已按支持情况、发送模式和协议适用性解析过）。
/// nil 表示该参数不发送。瞬态结构，不持久化。
struct ResolvedParameterPlan: Equatable, Sendable {
    var temperature: Double?
    var topP: Double?
    var topK: Int?
    var minP: Double?
    var maxTokens: Int?
    var frequencyPenalty: Double?
    var presencePenalty: Double?
    var reasoningEffort: String?
    var reasoningRequest: ResolvedReasoningRequest?
    /// 显式缓存（第 104 条④，高级设置）：Anthropic 格式、百炼的请求带 `cache_control`。不是模型参数，不参与被拒重试。
    var explicitCache = false

    init(
        temperature: Double? = nil,
        topP: Double? = nil,
        topK: Int? = nil,
        minP: Double? = nil,
        maxTokens: Int? = nil,
        frequencyPenalty: Double? = nil,
        presencePenalty: Double? = nil,
        reasoningEffort: String? = nil,
        reasoningRequest: ResolvedReasoningRequest? = nil
    ) {
        self.temperature = temperature
        self.topP = topP
        self.topK = topK
        self.minP = minP
        self.maxTokens = maxTokens
        self.frequencyPenalty = frequencyPenalty
        self.presencePenalty = presencePenalty
        self.reasoningEffort = reasoningEffort
        self.reasoningRequest = reasoningRequest
    }

    /// 本次是否正在发送该参数（用于失败重试时判断该不该剔除）。
    func isSending(_ parameter: ModelParameter) -> Bool {
        switch parameter {
        case .temperature: return temperature != nil
        case .topP: return topP != nil
        case .topK: return topK != nil
        case .minP: return minP != nil
        case .maxTokens: return maxTokens != nil
        case .frequencyPenalty: return frequencyPenalty != nil
        case .presencePenalty: return presencePenalty != nil
        case .reasoningEffort: return reasoningRequest != nil
        }
    }

    /// 剔除某参数（重试时调用）。
    mutating func clear(_ parameter: ModelParameter) {
        switch parameter {
        case .temperature: temperature = nil
        case .topP: topP = nil
        case .topK: topK = nil
        case .minP: minP = nil
        case .maxTokens: maxTokens = nil
        case .frequencyPenalty: frequencyPenalty = nil
        case .presencePenalty: presencePenalty = nil
        case .reasoningEffort:
            reasoningEffort = nil
            reasoningRequest = nil
        }
    }
}

enum ClientStreamEvent: Sendable {
    case textDelta(String)
    case reasoningDelta(String)
    case toolCall(ToolCall)
    case responseID(String)
    case tokenUsage(ClientTokenUsage)
}

struct ClientTokenUsage: Sendable {
    var inputTokenCount: Int?
    var outputTokenCount: Int?
    var reasoningTokenCount: Int?
    var totalTokenCount: Int?
    /// 输入里命中服务商缓存的部分（已经算在输入里，第 56 条用量统计单独列出来）。
    var cachedInputTokenCount: Int?

    init(
        inputTokenCount: Int? = nil,
        outputTokenCount: Int? = nil,
        reasoningTokenCount: Int? = nil,
        totalTokenCount: Int? = nil,
        cachedInputTokenCount: Int? = nil
    ) {
        self.inputTokenCount = inputTokenCount
        self.outputTokenCount = outputTokenCount
        self.reasoningTokenCount = reasoningTokenCount
        self.totalTokenCount = totalTokenCount
            ?? Self.sumIfAvailable(inputTokenCount, outputTokenCount)
        self.cachedInputTokenCount = cachedInputTokenCount
    }

    /// 接口真的给了输入或输出才算一次可记的用量。
    var hasCounts: Bool { inputTokenCount != nil || outputTokenCount != nil }

    private static func sumIfAvailable(_ input: Int?, _ output: Int?) -> Int? {
        guard input != nil || output != nil else {
            return nil
        }
        return (input ?? 0) + (output ?? 0)
    }

    func adding(_ other: ClientTokenUsage) -> ClientTokenUsage {
        ClientTokenUsage(
            inputTokenCount: Self.sumBoth(inputTokenCount, other.inputTokenCount),
            outputTokenCount: Self.sumBoth(outputTokenCount, other.outputTokenCount),
            reasoningTokenCount: Self.sumBoth(reasoningTokenCount, other.reasoningTokenCount),
            totalTokenCount: Self.sumBoth(totalTokenCount, other.totalTokenCount),
            cachedInputTokenCount: Self.sumBoth(cachedInputTokenCount, other.cachedInputTokenCount)
        )
    }

    private static func sumBoth(_ lhs: Int?, _ rhs: Int?) -> Int? {
        guard let lhs, let rhs else {
            return nil
        }
        return lhs + rhs
    }

    func contextTokenCount(hasReasoningContent: Bool) -> Int? {
        guard let inputTokenCount, let outputTokenCount else {
            return nil
        }
        if let reasoningTokenCount {
            return inputTokenCount + max(0, outputTokenCount - reasoningTokenCount)
        }
        guard !hasReasoningContent else {
            return nil
        }
        return inputTokenCount + outputTokenCount
    }
}

final class StreamedToolCallAccumulator: @unchecked Sendable {
    private struct PartialCall {
        var id = ""
        var name = ""
        var arguments = ""
    }

    private let lock = NSLock()
    private var calls: [Int: PartialCall] = [:]

    func append(
        index: Int,
        id: String? = nil,
        name: String? = nil,
        arguments: String? = nil,
        argumentsAreSnapshot: Bool = false
    ) {
        lock.lock()
        defer { lock.unlock() }

        var call = calls[index] ?? PartialCall()
        if let id, !id.isEmpty {
            call.id = id
        }
        if let name, !name.isEmpty {
            if call.name.isEmpty || name.hasPrefix(call.name) {
                call.name = name
            } else if !call.name.hasSuffix(name) {
                call.name += name
            }
        }
        if let arguments, !arguments.isEmpty {
            if argumentsAreSnapshot {
                call.arguments = arguments
            } else {
                call.arguments += arguments
            }
        }
        calls[index] = call
    }

    func completedCalls() -> [ToolCall] {
        lock.lock()
        defer { lock.unlock() }

        return calls.keys.sorted().compactMap { index in
            guard let call = calls[index], !call.name.isEmpty else {
                return nil
            }
            let id = call.id.isEmpty ? "stream_call_\(index)_\(UUID().uuidString)" : call.id
            return ToolCall(
                id: id,
                name: call.name,
                argumentsJSON: call.arguments.isEmpty ? "{}" : call.arguments
            )
        }
    }
}

final class StreamingDeltaBuffer: @unchecked Sendable {
    private let continuation: AsyncThrowingStream<ClientStreamEvent, Error>.Continuation
    private let lock = NSLock()
    private enum PendingKind { case text, reasoning }
    private struct PendingEvent {
        var kind: PendingKind
        var text: String = ""
    }
    private var pending: [PendingEvent] = []
    private var flushWorkItem: DispatchWorkItem?
    private var flushGeneration: UInt64 = 0
    private var pendingResponseID: String?
    private var pendingUsage: ClientTokenUsage?
    private var hasDeliveredText = false
    private var hasDeliveredReasoning = false

    // Short, ordered batches reduce MainActor wakeups and have a deadline
    // even when the provider pauses after sending a single character.
    init(continuation: AsyncThrowingStream<ClientStreamEvent, Error>.Continuation) {
        self.continuation = continuation
    }

    func yieldText(_ delta: String) {
        append(delta, to: .text)
    }

    func yieldReasoning(_ delta: String) {
        append(delta, to: .reasoning)
    }

    func yieldEvent(_ event: ClientStreamEvent) {
        switch event {
        case .toolCall:
            lock.lock()
            flushLocked()
            continuation.yield(event)
            lock.unlock()
        case let .responseID(id):
            lock.lock()
            pendingResponseID = id
            scheduleFlushLocked()
            lock.unlock()
        case let .tokenUsage(usage):
            lock.lock()
            pendingUsage = usage
            scheduleFlushLocked()
            lock.unlock()
        case .textDelta(let text): yieldText(text)
        case .reasoningDelta(let text): yieldReasoning(text)
        }
    }

    func flush() {
        lock.lock()
        defer { lock.unlock() }
        flushLocked()
    }

    private func flushLocked() {
        flushWorkItem?.cancel()
        flushWorkItem = nil
        flushGeneration &+= 1
        // Keep emission under the lock. The provider's final flush must wait
        // for any timer emission before it finishes the AsyncThrowingStream.
        for event in pending {
            switch event.kind {
            case .text: continuation.yield(.textDelta(event.text))
            case .reasoning: continuation.yield(.reasoningDelta(event.text))
            }
        }
        pending.removeAll(keepingCapacity: true)
        if let pendingResponseID { continuation.yield(.responseID(pendingResponseID)) }
        if let pendingUsage { continuation.yield(.tokenUsage(pendingUsage)) }
        pendingResponseID = nil
        pendingUsage = nil
    }

    private enum BufferKind {
        case text
        case reasoning
    }

    private func append(_ delta: String, to kind: BufferKind) {
        guard !delta.isEmpty else {
            return
        }

        lock.lock()
        let isFirst: Bool
        switch kind {
        case .text:
            isFirst = !hasDeliveredText
            hasDeliveredText = true
        case .reasoning:
            isFirst = !hasDeliveredReasoning
            hasDeliveredReasoning = true
        }
        appendLocked(kind == .text ? .textDelta(delta) : .reasoningDelta(delta))
        if isFirst { flushLocked() }
        else { scheduleFlushLocked() }
        lock.unlock()
    }

    private func appendLocked(_ event: ClientStreamEvent) {
        let kind: PendingKind
        let value: String
        switch event {
        case let .textDelta(delta): kind = .text; value = delta
        case let .reasoningDelta(delta): kind = .reasoning; value = delta
        default: return
        }
        if let last = pending.last, last.kind == kind {
            pending[pending.count - 1].text += value
        } else {
            pending.append(PendingEvent(kind: kind, text: value))
        }
    }

    private func scheduleFlushLocked() {
        guard flushWorkItem == nil else { return }
        flushGeneration &+= 1
        let generation = flushGeneration
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            lock.lock()
            defer { lock.unlock() }
            guard generation == flushGeneration else { return }
            flushLocked()
        }
        flushWorkItem = work
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + .milliseconds(100), execute: work)
    }
}

struct ChatRequest: Sendable {
    var prompt: String
    var attachments: [ChatAttachment]
    /// Non-nil only when local PDF routing needs page-level text/image order.
    /// Ordinary requests keep the legacy prompt + attachments representation.
    var modelInputBlocks: [ModelInputContentBlock]?
    var extractedAttachmentText: [UUID: String]
    /// Local parser notes (for example, a scanned PDF with no text layer).
    /// These are consumed by the request router and are never sent as a
    /// separate protocol field.
    var attachmentRepresentationNotes: [UUID: String]
    var parameterPlan: ResolvedParameterPlan
    var toolAssistantText: String
    var toolAssistantReasoningText: String
    var toolCalls: [ToolCall]
    var toolResults: [ToolResult]
    /// 同一个回答里已经做完的前几批工具（第 54 条）：每批按先后照原样带给模型，不再只带最后一批。
    /// 最后一批仍放在上面几个字段里。
    var previousToolRounds: [ToolRound] = []

    init(
        prompt: String,
        attachments: [ChatAttachment] = [],
        modelInputBlocks: [ModelInputContentBlock]? = nil,
        extractedAttachmentText: [UUID: String] = [:],
        attachmentRepresentationNotes: [UUID: String] = [:],
        parameterPlan: ResolvedParameterPlan = ResolvedParameterPlan(),
        toolAssistantText: String = "",
        toolAssistantReasoningText: String = "",
        toolCalls: [ToolCall] = [],
        toolResults: [ToolResult] = []
    ) {
        self.prompt = prompt
        self.attachments = attachments
        self.modelInputBlocks = modelInputBlocks
        self.extractedAttachmentText = extractedAttachmentText
        self.attachmentRepresentationNotes = attachmentRepresentationNotes
        self.parameterPlan = parameterPlan
        self.toolAssistantText = toolAssistantText
        self.toolAssistantReasoningText = toolAssistantReasoningText
        self.toolCalls = toolCalls
        self.toolResults = toolResults
    }
}

extension ChatRequest {
    /// 发给模型的工具结果、调用参数原样发（第 154 条删掉了发送前清理旧图片标记那一步）；
    /// 这一批的过程文字去掉首尾空白（只有空白的不发，有的接口不收全是空白的文字段）。
    var modelVisibleToolResults: [ToolResult] { toolResults }

    var modelVisibleToolCalls: [ToolCall] { toolCalls }

    var modelVisibleToolAssistantText: String {
        toolAssistantText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var modelVisibleToolAssistantReasoningText: String {
        toolAssistantReasoningText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 把当前这一批收进前几批，腾出位置给下一批（工具循环每做完一批调用一次）。
    mutating func archiveCurrentToolRound() {
        guard !toolCalls.isEmpty || !toolResults.isEmpty else { return }
        previousToolRounds.append(
            ToolRound(
                assistantText: toolAssistantText,
                assistantReasoningText: toolAssistantReasoningText,
                toolCalls: toolCalls,
                toolResults: toolResults
            )
        )
    }

    /// 要发给模型的每一批工具，按先后：前几批 + 当前这一批。前几批按落盘的样子带（邮箱内容是占位），
    /// 结果后面的图（截图、读到的图片）第 125 条起也照样带着，和当时发的一样。各家接口照这个顺序逐批编码。
    var modelVisibleToolRounds: [ToolRound] {
        var rounds = previousToolRounds.map(\.modelVisible).filter { !$0.toolResults.isEmpty }
        let currentResults = modelVisibleToolResults
        if !currentResults.isEmpty {
            rounds.append(
                ToolRound(
                    assistantText: modelVisibleToolAssistantText,
                    assistantReasoningText: modelVisibleToolAssistantReasoningText,
                    toolCalls: modelVisibleToolCalls,
                    toolResults: currentResults
                )
            )
        }
        return rounds
    }
}

/// 一批工具：模型这一轮说的话、思考、发起的调用，和 App 返回的结果。
struct ToolRound: Sendable {
    var assistantText: String
    var assistantReasoningText: String
    var toolCalls: [ToolCall]
    var toolResults: [ToolResult]

    /// 换成看不了图的模型时（第 125 条）：结果文字照旧，图去掉。
    var withoutImages: ToolRound {
        var round = self
        for index in round.toolResults.indices {
            round.toolResults[index].media = nil
        }
        return round
    }

    /// 已经做完的一批发给模型的样子：参数、结果按落盘的样子（邮箱内容是占位）。
    /// 同一个回答里的前几批（第 54 条）和以前回答里的各批（第 104 条，历史原样再发）都走这里，两处一字不差。
    /// 结果后面的图（截图、读到的图片）存进了档案（第 125 条），这里照样带着；原来不带，下一次请求里少了图，缓存从那里断。
    var modelVisible: ToolRound {
        var visible = ChatRequest(prompt: "")
        visible.toolCalls = toolCalls.map { call in
            var stored = call
            stored.argumentsJSON = call.storedArgumentsJSON
            stored.persistedArgumentsJSON = nil
            return stored
        }
        visible.toolResults = toolResults.map { result in
            var stored = result.storableForm
            stored.media = result.media
            return stored
        }
        return ToolRound(
            assistantText: assistantText.trimmingCharacters(in: .whitespacesAndNewlines),
            assistantReasoningText: assistantReasoningText.trimmingCharacters(in: .whitespacesAndNewlines),
            toolCalls: visible.modelVisibleToolCalls,
            toolResults: visible.modelVisibleToolResults
        )
    }
}

struct ClientResult: Sendable {
    var text: String
    var reasoningText: String
    var responseID: String?
    var imageURL: String?
    var imageDataURL: String?
    var tokenCount: Int?
    var inputTokenCount: Int?
    var outputTokenCount: Int?
    var contextTokenCount: Int?
    var reasoningTokenCount: Int?
    var cachedInputTokenCount: Int?
    var toolCalls: [ToolCall]

    init(
        text: String,
        reasoningText: String = "",
        responseID: String?,
        imageURL: String? = nil,
        imageDataURL: String? = nil,
        tokenCount: Int? = nil,
        inputTokenCount: Int? = nil,
        outputTokenCount: Int? = nil,
        contextTokenCount: Int? = nil,
        reasoningTokenCount: Int? = nil,
        cachedInputTokenCount: Int? = nil,
        toolCalls: [ToolCall] = []
    ) {
        self.text = text
        self.reasoningText = reasoningText
        self.responseID = responseID
        self.imageURL = imageURL
        self.imageDataURL = imageDataURL
        self.tokenCount = tokenCount ?? ClientTokenUsage(
            inputTokenCount: inputTokenCount,
            outputTokenCount: outputTokenCount
        ).totalTokenCount
        self.inputTokenCount = inputTokenCount
        self.outputTokenCount = outputTokenCount
        self.contextTokenCount = contextTokenCount
        self.reasoningTokenCount = reasoningTokenCount
        self.cachedInputTokenCount = cachedInputTokenCount
        self.toolCalls = toolCalls
    }

    /// 各家接口用同一份用量建结果：总数、输入、输出、上下文、思考、缓存一起带上。
    init(
        text: String,
        reasoningText: String = "",
        responseID: String?,
        usage: ClientTokenUsage?,
        hasReasoningContent: Bool,
        toolCalls: [ToolCall] = []
    ) {
        self.init(
            text: text,
            reasoningText: reasoningText,
            responseID: responseID,
            tokenCount: usage?.totalTokenCount,
            inputTokenCount: usage?.inputTokenCount,
            outputTokenCount: usage?.outputTokenCount,
            contextTokenCount: usage?.contextTokenCount(hasReasoningContent: hasReasoningContent),
            reasoningTokenCount: usage?.reasoningTokenCount,
            cachedInputTokenCount: usage?.cachedInputTokenCount,
            toolCalls: toolCalls
        )
    }

    var tokenUsage: ClientTokenUsage? {
        guard tokenCount != nil || inputTokenCount != nil || outputTokenCount != nil else {
            return nil
        }
        return ClientTokenUsage(
            inputTokenCount: inputTokenCount,
            outputTokenCount: outputTokenCount,
            reasoningTokenCount: reasoningTokenCount,
            totalTokenCount: tokenCount,
            cachedInputTokenCount: cachedInputTokenCount
        )
    }
}

struct OpenAIClient: Sendable {
    private let responses = ResponsesAPIClient()
    private let chatCompletions = ChatCompletionsAPIClient()
    private let anthropic = AnthropicAPIClient()
    private let gemini = GeminiAPIClient()
    private let dashScope = DashScopeAPIClient()
    private let images = ImageGenerationAPIClient()
    private let dashScopeImages = DashScopeImageAPIClient()

    /// 某参数被服务端拒绝时回调（configID + model + 被拒参数 + 错误片段）。
    /// 由 ChatStore 注入，用于记录「该 (配置 + 请求格式 + 模型) 不支持该参数」。
    var onParameterRejected: (@Sendable (UUID, String, APIProtocolMode, String, ModelParameter, String) -> Void)?

    /// 第 112 条：服务商报了这个模型最多能输出多少时回调（configID + 请求格式 + 模型 + 上限），由 ChatStore 记进模型信息。
    var onOutputTokenLimitLearned: (@Sendable (UUID, APIProtocolMode, String, Int) -> Void)?

    func send(
        request: ChatRequest,
        session: ChatSession,
        configuration: APIConfiguration,
        apiKey: String,
        modelContext: ModelContext? = nil,
        tools: [ToolDefinition] = []
    ) async throws -> ClientResult {
        guard configuration.hasSelectedRequestFormat else {
            throw APIError.unsupportedFeature("请先选择请求格式。")
        }
        // 协议由用户在详情页显式选择，这里不再偷偷换协议重试，
        // 以免把第三方供应商（如 Codex 中转站只认 Responses）的真实错误盖掉。
        let candidate = configuration.providerCompatibleConfiguration

        // 失败重试：若某参数被 400/部分网关 500 拒绝，剔除该参数后重发（最多 2 次额外尝试）。
        var attemptRequest = request
        let modelVisibleTools = tools
        var lastError: Error?
        let estimatedInput = ContextTokenEstimator.rawRequestEstimate(
            request: request,
            modelContext: modelContext,
            tools: modelVisibleTools
        )
        for _ in 0...2 {
            do {
                let result = try await sendDirect(
                    request: attemptRequest,
                    session: session,
                    configuration: candidate,
                    apiKey: apiKey,
                    modelContext: modelContext,
                    tools: modelVisibleTools
                )
                // 用量账本（第 56 条）：所有不流式的请求都从这里过。
                UsageLedger.finishRequest(
                    usage: result.tokenUsage,
                    hadToolCalls: !result.toolCalls.isEmpty,
                    configuration: candidate,
                    sessionID: session.id,
                    estimatedInputTokens: estimatedInput
                )
                return result
            } catch let apiError as APIError {
                // 第 112 条：最大输出长度超了服务商的上限，按它说的数重发；不当成"不支持这个参数"。
                if let feedback = OutputTokenLimitFeedbackParser.retryFeedback(
                    for: apiError,
                    sent: attemptRequest.parameterPlan.maxTokens ?? candidate.implicitMaxTokens
                ) {
                    lastError = apiError
                    attemptRequest.parameterPlan.maxTokens = feedback.tokens
                    if case let .modelLimit(limit) = feedback {
                        onOutputTokenLimitLearned?(candidate.id, candidate.protocolMode, candidate.model, limit)
                    }
                    continue
                }
                guard let body = apiError.parameterRejectionBody else {
                    throw apiError
                }
                lastError = apiError
                let rejected = ParameterErrorParser
                    .rejectedParameters(in: body, protocolMode: candidate.protocolMode)
                    .filter { attemptRequest.parameterPlan.isSending($0) }
                guard !rejected.isEmpty else {
                    throw apiError   // 归因不到参数 → 原样抛出
                }
                for parameter in rejected {
                    attemptRequest.parameterPlan.clear(parameter)
                    onParameterRejected?(
                        candidate.id,
                        candidate.baseURL,
                        candidate.protocolMode,
                        candidate.model,
                        parameter,
                        body
                    )
                }
            }
        }
        throw lastError ?? APIError.invalidResponse
    }

    private func sendDirect(
        request: ChatRequest,
        session: ChatSession,
        configuration: APIConfiguration,
        apiKey: String,
        modelContext: ModelContext?,
        tools: [ToolDefinition]
    ) async throws -> ClientResult {
        switch configuration.protocolMode {
        case .responses:
            return try await responses.send(
                request: request,
                session: session,
                configuration: configuration,
                apiKey: apiKey,
                modelContext: modelContext,
                tools: tools
            )
        case .chatCompletions:
            return try await chatCompletions.send(
                request: request,
                session: session,
                configuration: configuration,
                apiKey: apiKey,
                modelContext: modelContext,
                tools: tools
            )
        case .anthropicMessages:
            return try await anthropic.send(
                request: request,
                session: session,
                configuration: configuration,
                apiKey: apiKey,
                modelContext: modelContext,
                tools: tools
            )
        case .geminiGenerateContent, .geminiImageGeneration:
            return try await gemini.send(
                request: request,
                session: session,
                configuration: configuration,
                apiKey: apiKey,
                modelContext: modelContext,
                tools: tools
            )
        case .dashScopeChat, .dashScopeMultimodalChat:
            return try await dashScope.send(
                request: request,
                session: session,
                configuration: configuration,
                apiKey: apiKey,
                modelContext: modelContext,
                tools: tools
            )
        case .imageGenerations:
            return try await images.send(prompt: request.prompt, configuration: configuration, apiKey: apiKey)
        case .dashScopeQwenImage, .dashScopeImage:
            return try await dashScopeImages.send(prompt: request.prompt, configuration: configuration, apiKey: apiKey)
        }
    }

    func stream(
        request: ChatRequest,
        session: ChatSession,
        configuration: APIConfiguration,
        apiKey: String,
        modelContext: ModelContext? = nil,
        tools: [ToolDefinition] = []
    ) -> AsyncThrowingStream<ClientStreamEvent, Error> {
        let responsesClient = responses
        let chatCompletionsClient = chatCompletions
        let anthropicClient = anthropic
        let geminiClient = gemini
        let dashScopeClient = dashScope
        let imagesClient = images
        let dashScopeImagesClient = dashScopeImages
        let modelVisibleTools = tools

        return AsyncThrowingStream { continuation in
            let task = Task.detached(priority: .userInitiated) {
                do {
                    guard configuration.hasSelectedRequestFormat else {
                        throw APIError.unsupportedFeature("请先选择请求格式。")
                    }
                    switch configuration.protocolMode {
                    case .responses:
                        try await responsesClient.stream(
                            request: request,
                            session: session,
                            configuration: configuration,
                            apiKey: apiKey,
                            modelContext: modelContext,
                            tools: modelVisibleTools,
                            continuation: continuation
                        )
                    case .chatCompletions:
                        try await chatCompletionsClient.stream(
                            request: request,
                            session: session,
                            configuration: configuration,
                            apiKey: apiKey,
                            modelContext: modelContext,
                            tools: modelVisibleTools,
                            continuation: continuation
                        )
                    case .anthropicMessages:
                        try await anthropicClient.stream(
                            request: request,
                            session: session,
                            configuration: configuration,
                            apiKey: apiKey,
                            modelContext: modelContext,
                            tools: modelVisibleTools,
                            continuation: continuation
                        )
                    case .geminiGenerateContent:
                        try await geminiClient.stream(
                            request: request,
                            session: session,
                            configuration: configuration,
                            apiKey: apiKey,
                            modelContext: modelContext,
                            tools: modelVisibleTools,
                            continuation: continuation
                        )
                    case .geminiImageGeneration:
                        let result = try await geminiClient.send(
                            request: request,
                            session: session,
                            configuration: configuration,
                            apiKey: apiKey,
                            modelContext: modelContext
                        )
                        continuation.yield(.textDelta(result.text))
                    case .dashScopeChat, .dashScopeMultimodalChat:
                        try await dashScopeClient.stream(
                            request: request,
                            session: session,
                            configuration: configuration,
                            apiKey: apiKey,
                            modelContext: modelContext,
                            tools: modelVisibleTools,
                            continuation: continuation
                        )
                    case .imageGenerations:
                        let result = try await imagesClient.send(prompt: request.prompt, configuration: configuration, apiKey: apiKey)
                        continuation.yield(.textDelta(result.text))
                    case .dashScopeQwenImage, .dashScopeImage:
                        let result = try await dashScopeImagesClient.send(prompt: request.prompt, configuration: configuration, apiKey: apiKey)
                        continuation.yield(.textDelta(result.text))
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: APIError.cancelled)
                } catch {
                    continuation.finish(throwing: error)
                }
            }

            continuation.onTermination = { @Sendable _ in
                task.cancel()
            }
        }
    }
}
