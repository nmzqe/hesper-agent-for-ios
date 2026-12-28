import Foundation

struct ResponsesAPIClient: Sendable {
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
            path: APIProtocolMode.responses.path
        )
        request.httpBody = try JSONEncoder.modelRequest().encode(
            makeBody(
                request: chatRequest,
                session: session,
                configuration: configuration,
                apiKey: apiKey,
                stream: false,
                modelContext: modelContext,
                tools: tools
            )
        )

        let (data, response) = try await ProviderNetwork.data(for: request)
        try transport.validate(response, data: data)

        let decoded = try JSONDecoder().decode(ResponsesResponse.self, from: data)
        let text = decoded.outputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !decoded.toolCalls.isEmpty else {
            throw APIError.emptyResponse
        }
        return ClientResult(
            text: text,
            responseID: decoded.id,
            usage: decoded.usage?.clientUsage,
            hasReasoningContent: false,
            toolCalls: decoded.toolCalls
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
            path: APIProtocolMode.responses.path
        )
        request.httpBody = try JSONEncoder.modelRequest().encode(
            makeBody(
                request: chatRequest,
                session: session,
                configuration: configuration,
                apiKey: apiKey,
                stream: true,
                modelContext: modelContext,
                tools: tools
            )
        )

        let decoder = JSONDecoder()
        let deltaBuffer = StreamingDeltaBuffer(continuation: continuation)
        let toolCallAccumulator = StreamedToolCallAccumulator()
        defer {
            deltaBuffer.flush()
            for toolCall in toolCallAccumulator.completedCalls() {
                continuation.yield(.toolCall(toolCall))
            }
        }
        try await transport.readServerSentEvents(request: request) { eventName, data in
            if String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) == "[DONE]" {
                return
            }

            if let streamError = Self.streamError(from: data) {
                throw streamError
            }

            let resolvedEventName = responseEventName(eventName, data: data)
            let eventResponseID = responseID(from: data, eventName: resolvedEventName)
            if let eventResponseID {
                deltaBuffer.yieldEvent(.responseID(eventResponseID))
            }

            switch resolvedEventName {
            case "response.output_text.delta":
                if let delta = try? decoder.decode(ResponsesTextDeltaEvent.self, from: data) {
                    deltaBuffer.yieldText(delta.delta)
                }
            case "response.reasoning_text.delta",
                 "response.reasoning_summary_text.delta",
                 "response.reasoning.delta":
                if let delta = decodeGenericDelta(from: data, eventName: resolvedEventName), !delta.isEmpty {
                    deltaBuffer.yieldReasoning(delta)
                }
            case "response.output_item.added", "response.output_item.done":
                if let event = try? decoder.decode(ResponsesOutputItemEvent.self, from: data),
                   event.item.type == "function_call" {
                    toolCallAccumulator.append(
                        index: event.outputIndex,
                        id: event.item.callID ?? event.item.id,
                        name: event.item.name,
                        arguments: event.item.arguments,
                        argumentsAreSnapshot: true
                    )
                }
            case "response.function_call_arguments.delta", "response.function_call_arguments.done":
                if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let arguments = (object["delta"] as? String) ?? (object["arguments"] as? String) {
                    let index = (object["output_index"] as? NSNumber)?.intValue ?? 0
                    toolCallAccumulator.append(
                        index: index,
                        id: object["call_id"] as? String,
                        name: object["name"] as? String,
                        arguments: arguments,
                        argumentsAreSnapshot: resolvedEventName.hasSuffix(".done")
                    )
                }
            case "response.completed":
                if let completed = try? decoder.decode(ResponsesCompletedEvent.self, from: data) {
                    if eventResponseID == nil {
                        deltaBuffer.yieldEvent(.responseID(completed.response.id))
                    }
                    if let usage = completed.response.usage {
                        deltaBuffer.yieldEvent(.tokenUsage(usage.clientUsage))
                    }
                    for (index, item) in (completed.response.output ?? []).enumerated()
                        where item.type == "function_call" {
                        toolCallAccumulator.append(
                            index: index,
                            id: item.callID ?? item.id,
                            name: item.name,
                            arguments: item.arguments,
                            argumentsAreSnapshot: true
                        )
                    }
                }
            case "error":
                let body = String(data: data, encoding: .utf8) ?? ""
                throw APIError.httpStatus(500, body)
            default:
                if let delta = decodeGenericDelta(from: data, eventName: resolvedEventName), !delta.isEmpty {
                    deltaBuffer.yieldText(delta)
                }
            }
        }
    }

    private func responseEventName(_ eventName: String, data: Data) -> String {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let type = object["type"] as? String,
           type.hasPrefix("response.") {
            return type
        }
        return eventName
    }

    private static func streamError(from data: Data) -> APIError? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let errorObject: [String: Any]?
        if let nested = object["error"] as? [String: Any] {
            errorObject = nested
        } else if let response = object["response"] as? [String: Any],
                  let nested = response["error"] as? [String: Any] {
            errorObject = nested
        } else if object["type"] as? String == "error" {
            errorObject = object
        } else {
            errorObject = nil
        }

        guard let errorObject else {
            return nil
        }

        let code = httpStatusCode(in: errorObject)
            ?? httpStatusCode(in: object)
            ?? 500
        let body = String(data: data, encoding: .utf8) ?? ""
        return APIError.httpStatus(code, body)
    }

    private static func httpStatusCode(in object: [String: Any]) -> Int? {
        for key in ["status_code", "status", "http_status", "code"] {
            if let value = object[key] as? NSNumber {
                return value.intValue
            }
            if let value = object[key] as? String,
               let code = Int(value.trimmingCharacters(in: .whitespacesAndNewlines)) {
                return code
            }
        }
        return nil
    }

    private func responseID(from data: Data, eventName: String) -> String? {
        guard eventName.hasPrefix("response."),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        if let response = object["response"] as? [String: Any],
           let id = response["id"] as? String,
           !id.isEmpty {
            return id
        }
        if let id = object["response_id"] as? String, !id.isEmpty {
            return id
        }
        if ["response.created", "response.in_progress", "response.completed"].contains(eventName),
           let id = object["id"] as? String,
           !id.isEmpty {
            return id
        }
        return nil
    }

    private func decodeGenericDelta(from data: Data, eventName: String) -> String? {
        if let delta = try? JSONDecoder().decode(ResponsesTextDeltaEvent.self, from: data) {
            return delta.delta
        }

        guard let object = try? JSONSerialization.jsonObject(with: data),
              let dictionary = object as? [String: Any] else {
            return nil
        }

        for key in ["delta", "text_delta", "output_text_delta", "content_delta"] {
            if let text = dictionary[key] as? String {
                return text
            }
        }

        if let summary = dictionary["summary"] as? [String: Any] {
            for key in ["delta", "text", "content"] {
                if let text = summary[key] as? String {
                    return text
                }
            }
        }

        if let type = dictionary["type"] as? String,
           type.localizedCaseInsensitiveContains("delta") {
            for key in ["text", "output_text", "reasoning", "reasoning_text", "summary_text"] {
                if let text = dictionary[key] as? String {
                    return text
                }
            }
        }

        if eventName.localizedCaseInsensitiveContains("delta") {
            for key in ["text", "output_text"] {
                if let text = dictionary[key] as? String {
                    return text
                }
            }
        }

        return nil
    }

    private func makeBody(
        request: ChatRequest,
        session: ChatSession,
        configuration: APIConfiguration,
        apiKey: String,
        stream: Bool,
        modelContext: ModelContext? = nil,
        tools: [ToolDefinition] = []
    ) -> ResponsesRequest {
        let plan = request.parameterPlan
        let reasoning = plan.reasoningRequest?.reasoningObjectEffort.map { ResponsesReasoning(effort: $0) }
        let persistedChain = session.validatedResponsesContextChain(
            configuration: configuration,
            apiKey: apiKey
        )
        var context = modelContext ?? ModelContext(
            systemInstruction: configuration.instructions,
            recentMessages: session.messages,
            currentRequest: request,
            conversationMemoryMode: configuration.memoryMode,
            shouldUsePreviousResponseID: persistedChain != nil,
            previousResponseID: persistedChain?.responseID,
            responsesContextChain: persistedChain,
            referenceLedger: session.referenceLedger
        )
        let candidateChain = context.shouldUsePreviousResponseID
            && context.previousResponseID == context.responsesContextChain?.responseID
            ? context.responsesContextChain
            : nil
        let validatedChain = session.validatedResponsesContextChain(
            candidateChain,
            configuration: configuration,
            apiKey: apiKey
        )
        context.useResponsesContextChain(validatedChain)

        let validatedPreviousResponseID: String?
        if let validatedChain,
           let source = ResponsesContextSource.make(
            configuration: configuration,
            apiKey: apiKey
           ),
           let binding = session.responsesContextBinding() {
            validatedPreviousResponseID = validatedChain.validatedResponseID(
                enabled: context.shouldUsePreviousResponseID,
                requestedResponseID: context.previousResponseID,
                source: source,
                sessionID: session.id,
                branchFingerprint: binding.branchFingerprint,
                compactStateFingerprint: binding.compactStateFingerprint
            )
        } else {
            validatedPreviousResponseID = nil
        }
        return ResponsesRequest(
            model: configuration.model,
            instructions: context.systemInstruction,
            input: buildInput(context: context),
            previousResponseID: validatedPreviousResponseID,
            stream: stream,
            store: shouldStoreResponse(configuration: configuration),
            tools: buildTools(configuration: configuration, tools: tools),
            toolChoice: webSearchToolChoice(configuration: configuration),
            temperature: plan.temperature,
            topP: plan.topP,
            topK: plan.topK,
            minP: plan.minP,
            maxOutputTokens: plan.maxTokens,
            frequencyPenalty: plan.frequencyPenalty,
            presencePenalty: plan.presencePenalty,
            reasoning: reasoning
        )
    }

    private func buildInput(context: ModelContext) -> ResponsesInput {
        let request = context.currentRequest
        let toolResults = request.modelVisibleToolResults
        if !toolResults.isEmpty {
            if context.shouldUsePreviousResponseID {
                var items = toolResults.map(ResponsesMixedInputItem.functionOutput)
                items += toolMediaMessages(toolResults)
                    .map(ResponsesMixedInputItem.message)
                return .mixed(items + trailingNoteItems(context))
            }

            var items = historyItems(context: context)
            items.append(
                .message(
                    ResponsesInputMessage(
                        role: "user",
                        content: buildInputContent(
                            text: request.prompt,
                            attachments: request.attachments,
                            orderedBlocks: request.modelInputBlocks
                        )
                    )
                )
            )
            // 服务端链之外：同一个回答里的每一批都按先后带上（第 54 条）。链上的前几批服务端已经有了，上面只发这一批的结果。
            for round in request.modelVisibleToolRounds {
                items += roundItems(round)
            }
            return .mixed(items + trailingNoteItems(context))
        }

        if context.shouldUsePreviousResponseID {
            guard !request.attachments.isEmpty else {
                return .text(request.prompt)
            }
            return .messages([
                ResponsesInputMessage(
                    role: "user",
                    content: buildInputContent(
                        text: request.prompt,
                        attachments: request.attachments,
                        orderedBlocks: request.modelInputBlocks
                    )
                )
            ])
        }

        // 第 104 条：历史里有做过工具的回答时是混合列表；消息在两种写法里编出来一样。
        var items = historyItems(context: context)
        items.append(
            .message(ResponsesInputMessage(
                role: "user",
                content: buildInputContent(
                    text: request.prompt,
                    attachments: request.attachments,
                    orderedBlocks: request.modelInputBlocks
                )
            ))
        )
        return .mixed(items)
    }

    private func buildInputContent(
        text: String,
        attachments: [ChatAttachment],
        orderedBlocks: [ModelInputContentBlock]? = nil
    ) -> [ResponsesInputContent] {
        var blocks = orderedBlocks ?? {
            var fallback: [ModelInputContentBlock] = []
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                fallback.append(.text(text))
            }
            fallback += attachments
                .filter { !$0.isPDFAttachment }
                .map(ModelInputContentBlock.attachment)
            return fallback
        }()
        if orderedBlocks != nil {
            blocks += attachments
                .filter { !$0.isPDFAttachment && !$0.isPDFDerivedImage }
                .map(ModelInputContentBlock.attachment)
        }
        return blocks.compactMap { block in
            switch block {
            case let .text(value):
                guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    return nil
                }
                return ResponsesInputContent(type: "input_text", text: value)
            case let .attachment(attachment):
                guard !attachment.isPDFAttachment else { return nil }
                switch attachment.kind {
                case .image:
                    return ResponsesInputContent(type: "input_image", imageURL: attachment.dataURL)
                case .file:
                    return ResponsesInputContent(
                        type: "input_file",
                        filename: attachment.displayName,
                        fileData: attachment.dataURL
                    )
                }
            }
        }
    }

    private func buildInputText(context: ModelContext) -> String {
        if context.shouldUsePreviousResponseID {
            return context.currentRequest.prompt
        }

        let formatter = ModelContextTextFormatter(referenceLedger: context.referenceLedger)
        var sections: [String] = []
        let contextBlock = formatter.contextBlock(context)
        if !contextBlock.isEmpty {
            sections.append(contextBlock)
        }

        let history = formatter.transcriptLines(for: context.recentMessages)
        if !history.isEmpty {
            sections.append(history)
        }

        if !context.currentRequest.prompt.isEmpty {
            sections.append("user: \(context.currentRequest.prompt)")
        }
        return sections.joined(separator: "\n\n")
    }

    /// 只这一次请求要说的话（第 104 条），放在最后。只在工具续轮里有。
    private func trailingNoteItems(_ context: ModelContext) -> [ResponsesMixedInputItem] {
        guard let note = context.trailingNote else { return [] }
        return [.message(ResponsesInputMessage(role: "user", content: buildInputContent(text: note, attachments: [])))]
    }

    /// 一批工具：调用、结果（这家的格式不带模型那一轮的话）；这一轮里的前几批和以前回答里的各批（第 104 条）都这样编。
    private func roundItems(_ round: ToolRound) -> [ResponsesMixedInputItem] {
        round.toolCalls.map(ResponsesMixedInputItem.functionCall)
            + round.toolResults.map(ResponsesMixedInputItem.functionOutput)
            + toolMediaMessages(round.toolResults).map(ResponsesMixedInputItem.message)
    }

    private func historyItems(context: ModelContext) -> [ResponsesMixedInputItem] {
        let formatter = ModelContextTextFormatter(referenceLedger: context.referenceLedger)
        var items: [ResponsesMixedInputItem] = []
        let contextBlock = formatter.contextBlock(context)
        if !contextBlock.isEmpty {
            items.append(.message(ResponsesInputMessage(role: "user", content: buildInputContent(text: contextBlock, attachments: []))))
        }
        for message in context.recentMessages where context.includesInHistory(message) {
            for round in context.historicalToolRounds[message.id] ?? [] {
                items += roundItems(round)
            }
            guard !message.text.isEmpty || !message.attachments.isEmpty else { continue }
            if let item = historyMessage(message, context: context, formatter: formatter) {
                items.append(.message(item))
            }
        }
        return items
    }

    private func historyMessage(
        _ message: ChatMessage,
        context: ModelContext,
        formatter: ModelContextTextFormatter
    ) -> ResponsesInputMessage? {
        switch message.role {
        case .user:
            let content = buildInputContent(
                text: formatter.multimodalText(for: message),
                attachments: message.attachments,
                orderedBlocks: context.historicalModelInputBlocks[message.id]
            )
            guard !content.isEmpty else {
                return nil
            }
            return ResponsesInputMessage(role: message.role.rawValue, content: content)
        case .assistant:
            let text = formatter.transcriptText(for: message)
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
            return ResponsesInputMessage(role: message.role.rawValue, text: text)
        case .system:
            return nil
        }
    }

    private func toolMediaMessages(_ results: [ToolResult]) -> [ResponsesInputMessage] {
        return results.compactMap { result in
            guard let media = result.media else {
                return nil
            }
            return ResponsesInputMessage(
                role: "user",
                content: buildInputContent(
                    text: media.modelLabel,
                    attachments: [media.attachment]
                )
            )
        }
    }

    private func buildTools(configuration: APIConfiguration, tools: [ToolDefinition]) -> [ResponsesTool]? {
        var responseTools: [ResponsesTool] = []
        if configuration.nativeWebSearchEnabled {
            switch configuration.nativeWebSearchStrategy {
            case .responsesWebSearch:
                responseTools.append(
                    ResponsesTool(
                        webSearchType: "web_search",
                        options: configuration.nativeWebSearchOptions,
                        supportsLiveAccessControl: true
                    )
                )
            case .responsesWebSearchPreview:
                responseTools.append(
                    ResponsesTool(
                        webSearchType: "web_search_preview",
                        options: configuration.nativeWebSearchOptions,
                        supportsLiveAccessControl: false
                    )
                )
            case .responsesWebSearchPreview20250311:
                responseTools.append(
                    ResponsesTool(
                        webSearchType: "web_search_preview_2025_03_11",
                        options: configuration.nativeWebSearchOptions,
                        supportsLiveAccessControl: false
                    )
                )
            default:
                break
            }
        }
        responseTools += tools.map(ResponsesTool.init(definition:))
        return responseTools.isEmpty ? nil : responseTools
    }

    private func webSearchToolChoice(configuration: APIConfiguration) -> JSONValue? {
        guard configuration.nativeWebSearchEnabled else {
            return nil
        }
        guard configuration.nativeWebSearchOptions.toolChoice == "required" else {
            return .string("auto")
        }
        switch configuration.nativeWebSearchStrategy {
        case .responsesWebSearch:
            return .object(["type": .string("web_search")])
        case .responsesWebSearchPreview:
            return .object(["type": .string("web_search_preview")])
        case .responsesWebSearchPreview20250311:
            return .object(["type": .string("web_search_preview_2025_03_11")])
        default:
            return nil
        }
    }

    private func shouldStoreResponse(configuration: APIConfiguration) -> Bool {
        configuration.usesServerSideResponsesContext
    }
}

private enum ResponsesInput: Encodable {
    case text(String)
    case messages([ResponsesInputMessage])
    case mixed([ResponsesMixedInputItem])

    func encode(to encoder: Encoder) throws {
        switch self {
        case let .text(text):
            var container = encoder.singleValueContainer()
            try container.encode(text)
        case let .messages(messages):
            var container = encoder.singleValueContainer()
            try container.encode(messages)
        case let .mixed(items):
            var container = encoder.singleValueContainer()
            try container.encode(items)
        }
    }
}

private enum ResponsesMixedInputItem: Encodable {
    case message(ResponsesInputMessage)
    case functionCall(ToolCall)
    case functionOutput(ToolResult)

    func encode(to encoder: Encoder) throws {
        switch self {
        case .message(let message):
            try message.encode(to: encoder)
        case .functionCall(let toolCall):
            try ResponsesFunctionCallInput(
                type: "function_call",
                callID: toolCall.id,
                name: toolCall.name,
                arguments: toolCall.argumentsJSON
            ).encode(to: encoder)
        case .functionOutput(let toolResult):
            try ResponsesFunctionCallOutputInput(
                type: "function_call_output",
                callID: toolResult.toolCallID,
                output: toolResult.content
            ).encode(to: encoder)
        }
    }
}

private struct ResponsesFunctionCallInput: Encodable {
    let type: String
    let callID: String
    let name: String
    let arguments: String

    enum CodingKeys: String, CodingKey {
        case type
        case callID = "call_id"
        case name
        case arguments
    }
}

private struct ResponsesFunctionCallOutputInput: Encodable {
    let type: String
    let callID: String
    let output: String

    enum CodingKeys: String, CodingKey {
        case type
        case callID = "call_id"
        case output
    }
}

private struct ResponsesInputMessage: Encodable {
    let role: String
    let content: ResponsesInputMessageContent

    init(role: String, content: [ResponsesInputContent]) {
        self.role = role
        self.content = .parts(content)
    }

    init(role: String, text: String) {
        self.role = role
        self.content = .text(text)
    }
}

private enum ResponsesInputMessageContent: Encodable {
    case text(String)
    case parts([ResponsesInputContent])

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .text(let text):
            try container.encode(text)
        case .parts(let parts):
            try container.encode(parts)
        }
    }
}

private struct ResponsesInputContent: Encodable {
    let type: String
    let text: String?
    let imageURL: String?
    let filename: String?
    let fileData: String?

    init(
        type: String,
        text: String? = nil,
        imageURL: String? = nil,
        filename: String? = nil,
        fileData: String? = nil
    ) {
        self.type = type
        self.text = text
        self.imageURL = imageURL
        self.filename = filename
        self.fileData = fileData
    }

    enum CodingKeys: String, CodingKey {
        case type
        case text
        case imageURL = "image_url"
        case filename
        case fileData = "file_data"
    }
}

private struct ResponsesTool: Encodable {
    let type: String
    let name: String?
    let description: String?
    let parameters: [String: JSONValue]?
    let searchContextSize: String?
    let externalWebAccess: Bool?

    init(type: String) {
        self.type = type
        name = nil
        description = nil
        parameters = nil
        searchContextSize = nil
        externalWebAccess = nil
    }

    init(
        webSearchType: String,
        options: NativeWebSearchOptions,
        supportsLiveAccessControl: Bool
    ) {
        type = webSearchType
        name = nil
        description = nil
        parameters = nil
        searchContextSize = options.searchContextSize
        externalWebAccess = supportsLiveAccessControl ? options.externalWebAccess : nil
    }

    init(definition: ToolDefinition) {
        type = "function"
        name = definition.name
        description = definition.description
        parameters = definition.parameters
        searchContextSize = nil
        externalWebAccess = nil
    }

    enum CodingKeys: String, CodingKey {
        case type
        case name
        case description
        case parameters
        case searchContextSize = "search_context_size"
        case externalWebAccess = "external_web_access"
    }
}

private struct ResponsesRequest: Encodable {
    let model: String
    let instructions: String
    let input: ResponsesInput
    let previousResponseID: String?
    let stream: Bool
    let store: Bool
    let tools: [ResponsesTool]?
    let toolChoice: JSONValue?
    let temperature: Double?
    let topP: Double?
    let topK: Int?
    let minP: Double?
    let maxOutputTokens: Int?
    let frequencyPenalty: Double?
    let presencePenalty: Double?
    let reasoning: ResponsesReasoning?

    enum CodingKeys: String, CodingKey {
        case model
        case instructions
        case input
        case previousResponseID = "previous_response_id"
        case stream
        case store
        case tools
        case toolChoice = "tool_choice"
        case temperature
        case topP = "top_p"
        case topK = "top_k"
        case minP = "min_p"
        case maxOutputTokens = "max_output_tokens"
        case frequencyPenalty = "frequency_penalty"
        case presencePenalty = "presence_penalty"
        case reasoning
    }
}

private struct ResponsesReasoning: Encodable {
    let effort: String
}

private struct ResponsesResponse: Decodable {
    let id: String
    let output: [ResponsesOutputItem]
    let usage: APIUsage?

    var outputText: String {
        output
            .flatMap(\.content)
            .filter { $0.type == "output_text" }
            .map(\.text)
            .joined()
    }

    var toolCalls: [ToolCall] {
        output.compactMap(\.toolCall)
    }
}

private struct APIUsage: Decodable {
    let totalTokens: Int?
    let inputTokens: Int?
    let outputTokens: Int?
    let reasoningTokens: Int?
    let cachedTokens: Int?

    var clientUsage: ClientTokenUsage {
        ClientTokenUsage(
            inputTokenCount: inputTokens,
            outputTokenCount: outputTokens,
            reasoningTokenCount: reasoningTokens,
            totalTokenCount: totalTokens,
            cachedInputTokenCount: cachedTokens
        )
    }

    enum CodingKeys: String, CodingKey {
        case totalTokens
        case totalTokensSnake = "total_tokens"
        case inputTokens
        case inputTokensSnake = "input_tokens"
        case outputTokens
        case outputTokensSnake = "output_tokens"
        case outputTokensDetails
        case outputTokensDetailsSnake = "output_tokens_details"
        case inputTokensDetailsSnake = "input_tokens_details"
    }

    private struct InputTokenDetails: Decodable {
        let cachedTokens: Int?

        enum CodingKeys: String, CodingKey {
            case cachedTokens = "cached_tokens"
        }
    }

    private struct OutputTokenDetails: Decodable {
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
        inputTokens = try container.decodeIfPresent(Int.self, forKey: .inputTokensSnake)
            ?? container.decodeIfPresent(Int.self, forKey: .inputTokens)
        outputTokens = try container.decodeIfPresent(Int.self, forKey: .outputTokensSnake)
            ?? container.decodeIfPresent(Int.self, forKey: .outputTokens)
        let outputDetails = try container.decodeIfPresent(OutputTokenDetails.self, forKey: .outputTokensDetailsSnake)
            ?? container.decodeIfPresent(OutputTokenDetails.self, forKey: .outputTokensDetails)
        reasoningTokens = outputDetails?.reasoningTokens
        cachedTokens = try container.decodeIfPresent(InputTokenDetails.self, forKey: .inputTokensDetailsSnake)?.cachedTokens
    }
}

private struct ResponsesOutputItem: Decodable {
    let id: String?
    let type: String
    let callID: String?
    let name: String?
    let arguments: String?
    let content: [ResponsesOutputContent]

    enum CodingKeys: String, CodingKey {
        case id
        case type
        case callID = "call_id"
        case name
        case arguments
        case content
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id)
        type = try container.decodeIfPresent(String.self, forKey: .type) ?? ""
        callID = try container.decodeIfPresent(String.self, forKey: .callID)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        arguments = try container.decodeIfPresent(String.self, forKey: .arguments)
        content = try container.decodeIfPresent([ResponsesOutputContent].self, forKey: .content) ?? []
    }

    var toolCall: ToolCall? {
        guard type == "function_call",
              let name,
              let arguments else {
            return nil
        }
        return ToolCall(id: callID ?? id ?? UUID().uuidString, name: name, argumentsJSON: arguments)
    }
}

private struct ResponsesOutputContent: Decodable {
    let type: String
    let text: String

    enum CodingKeys: String, CodingKey {
        case type
        case text
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try container.decode(String.self, forKey: .type)
        text = try container.decodeIfPresent(String.self, forKey: .text) ?? ""
    }
}

private struct ResponsesTextDeltaEvent: Decodable {
    let delta: String
}

private struct ResponsesCompletedEvent: Decodable {
    let response: ResponsesCompletedResponse
}

private struct ResponsesCompletedResponse: Decodable {
    let id: String
    let usage: APIUsage?
    let output: [ResponsesOutputItem]?
}

private struct ResponsesOutputItemEvent: Decodable {
    let outputIndex: Int
    let item: ResponsesOutputItem

    enum CodingKeys: String, CodingKey {
        case outputIndex = "output_index"
        case item
    }
}
