import Foundation

struct AnthropicAPIClient: Sendable {
    private let transport = HTTPTransport()

    func send(
        request chatRequest: ChatRequest,
        session: ChatSession,
        configuration: APIConfiguration,
        apiKey: String,
        modelContext: ModelContext? = nil,
        tools: [ToolDefinition] = []
    ) async throws -> ClientResult {
        var request = try makeRequest(configuration: configuration, apiKey: apiKey)
        request.httpBody = try JSONEncoder.modelRequest().encode(
            makeBody(
                request: chatRequest,
                session: session,
                configuration: configuration,
                stream: false,
                modelContext: modelContext,
                tools: tools
            )
        )

        let (data, response) = try await ProviderNetwork.data(for: request)
        try transport.validate(response, data: data)

        let decoded = try JSONDecoder().decode(AnthropicResponse.self, from: data)
        let text = decoded.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let reasoning = decoded.reasoning.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !reasoning.isEmpty || !decoded.toolCalls.isEmpty else {
            throw APIError.emptyResponse
        }
        return ClientResult(
            text: text,
            reasoningText: reasoning,
            responseID: decoded.id,
            usage: decoded.usage.map {
                ClientTokenUsage(
                    inputTokenCount: $0.totalInputTokens,
                    outputTokenCount: $0.outputTokens,
                    reasoningTokenCount: $0.outputTokensDetails?.thinkingTokens,
                    cachedInputTokenCount: $0.cacheReadInputTokens
                )
            },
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
        var request = try makeRequest(configuration: configuration, apiKey: apiKey)
        request.httpBody = try JSONEncoder.modelRequest().encode(
            makeBody(
                request: chatRequest,
                session: session,
                configuration: configuration,
                stream: true,
                modelContext: modelContext,
                tools: tools
            )
        )

        let deltaBuffer = StreamingDeltaBuffer(continuation: continuation)
        let toolAccumulator = StreamedToolCallAccumulator()
        let usageAccumulator = AnthropicUsageAccumulator()
        defer {
            deltaBuffer.flush()
            for toolCall in toolAccumulator.completedCalls() {
                continuation.yield(.toolCall(toolCall))
            }
            if let usage = usageAccumulator.usage {
                continuation.yield(.tokenUsage(usage))
            }
        }

        try await transport.readServerSentEvents(request: request) { eventName, data in
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return
            }
            let type = (object["type"] as? String) ?? eventName

            switch type {
            case "message_start":
                if let message = object["message"] as? [String: Any] {
                    if let id = message["id"] as? String, !id.isEmpty {
                        deltaBuffer.yieldEvent(.responseID(id))
                    }
                    if let usage = message["usage"] as? [String: Any] {
                        // input_tokens 不含缓存读写那两部分，加起来才是这次真正的输入（第 56 条）。
                        let cacheRead = Self.intValue(usage["cache_read_input_tokens"])
                        let parts = [usage["input_tokens"], usage["cache_creation_input_tokens"], usage["cache_read_input_tokens"]]
                            .compactMap { Self.intValue($0) }
                        let input = parts.isEmpty ? nil : parts.reduce(0, +)
                        usageAccumulator.setInput(input, cached: cacheRead)
                        // 第 306 条：这次真发出去的有多少，开头就报（只有输入、没有输出）；右上角拿它当准数，不等写完。
                        if let input {
                            deltaBuffer.yieldEvent(.tokenUsage(ClientTokenUsage(inputTokenCount: input, cachedInputTokenCount: cacheRead)))
                        }
                    }
                }

            case "content_block_start":
                let index = Self.intValue(object["index"]) ?? 0
                if let block = object["content_block"] as? [String: Any],
                   block["type"] as? String == "tool_use" {
                    toolAccumulator.append(
                        index: index,
                        id: block["id"] as? String,
                        name: block["name"] as? String
                    )
                }

            case "content_block_delta":
                let index = Self.intValue(object["index"]) ?? 0
                guard let delta = object["delta"] as? [String: Any],
                      let deltaType = delta["type"] as? String else {
                    return
                }
                switch deltaType {
                case "text_delta":
                    if let text = delta["text"] as? String {
                        deltaBuffer.yieldText(text)
                    }
                case "thinking_delta":
                    if let thinking = delta["thinking"] as? String {
                        deltaBuffer.yieldReasoning(thinking)
                    }
                case "input_json_delta":
                    if let partialJSON = delta["partial_json"] as? String {
                        toolAccumulator.append(index: index, arguments: partialJSON)
                    }
                default:
                    break
                }

            case "message_delta":
                if let usage = object["usage"] as? [String: Any] {
                    usageAccumulator.setOutput(Self.intValue(usage["output_tokens"]),
                                               thinking: Self.thinkingTokens(usage["output_tokens_details"]))
                }

            case "error":
                throw APIError.httpStatus(500, String(data: data, encoding: .utf8) ?? "")

            default:
                break
            }
        }
    }

    private func makeRequest(configuration: APIConfiguration, apiKey: String) throws -> URLRequest {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw APIError.missingAPIKey
        }
        guard let url = endpointURL(configuration.baseURL) else {
            throw APIError.invalidBaseURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(trimmedKey, forHTTPHeaderField: "x-api-key")
        if url.host?.lowercased().hasSuffix("anthropic.com") != true {
            request.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        }
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        if configuration.nativeWebSearchEnabled,
           configuration.nativeWebSearchStrategy == .anthropicWebSearchTool {
            request.setValue("web-search-2025-03-05", forHTTPHeaderField: "anthropic-beta")
        }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return request
    }

    private func endpointURL(_ baseURL: String) -> URL? {
        let base = baseURL
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !base.isEmpty else {
            return nil
        }
        if base.hasSuffix("/v1/messages") || base.hasSuffix("/messages") {
            return URL(string: base)
        }
        if base.hasSuffix("/v1") {
            return URL(string: base + "/messages")
        }
        return URL(string: base + "/v1/messages")
    }

    private func makeBody(
        request: ChatRequest,
        session: ChatSession,
        configuration: APIConfiguration,
        stream: Bool,
        modelContext: ModelContext?,
        tools: [ToolDefinition]
    ) -> AnthropicRequest {
        let context = modelContext ?? ModelContext(
            systemInstruction: configuration.instructions,
            recentMessages: session.messages,
            currentRequest: request,
            shouldUsePreviousResponseID: false,
            previousResponseID: nil,
            referenceLedger: session.referenceLedger
        )
        let plan = request.parameterPlan
        var requestTools = tools.map(AnthropicTool.init)
        if configuration.nativeWebSearchEnabled {
            switch configuration.nativeWebSearchStrategy {
            case .anthropicWebSearchTool:
                requestTools.insert(.webSearch, at: 0)
            case .anthropicWebSearchTool20260209:
                requestTools.insert(.webSearch20260209, at: 0)
            case .anthropicCompatibleWebSearchTool:
                requestTools.insert(.compatibleWebSearch, at: 0)
            default:
                break
            }
        }
        return AnthropicRequest(
            model: configuration.model,
            // 第 112 条：原来固定 4096，长回答、想得多的会被截断。
            maxTokens: plan.maxTokens ?? configuration.anthropicDefaultMaxTokens,
            system: context.systemInstruction.isEmpty ? nil : context.systemInstruction,
            messages: buildMessages(context: context),
            stream: stream,
            tools: requestTools.isEmpty ? nil : requestTools,
            temperature: plan.temperature,
            topP: plan.topP,
            topK: plan.topK,
            outputConfig: plan.reasoningRequest?.outputConfigEffort.map(AnthropicOutputConfig.init),
            thinking: plan.reasoningRequest?.thinkingType.map(AnthropicThinkingConfig.init)
        )
    }

    private func buildMessages(context: ModelContext) -> [AnthropicMessage] {
        let formatter = ModelContextTextFormatter(referenceLedger: context.referenceLedger)
        var messages: [AnthropicMessage] = []
        let contextBlock = formatter.contextBlock(context)
        if !contextBlock.isEmpty {
            messages.append(AnthropicMessage(role: "user", content: [.text(contextBlock)]))
        }

        // 一批工具：模型那一轮的话 + 调用，再一条带全部结果的；这一轮里的前几批和以前回答里的各批（第 104 条）都这样编。
        func roundMessages(_ round: ToolRound) -> [AnthropicMessage] {
            var assistantContent: [AnthropicContent] = []
            if !round.assistantText.isEmpty {
                assistantContent.append(.text(round.assistantText))
            }
            assistantContent += round.toolCalls.map(AnthropicContent.toolUse)
            var toolResultContent = round.toolResults.map(AnthropicContent.toolResult)
            for result in round.toolResults {
                guard let media = result.media else {
                    continue
                }
                guard !media.attachment.isPDFAttachment else {
                    continue
                }
                toolResultContent.append(
                    .text(media.modelLabel)
                )
                toolResultContent.append(.image(mediaType: media.mimeType, data: media.base64Data))
            }
            return [
                AnthropicMessage(role: "assistant", content: assistantContent),
                AnthropicMessage(role: "user", content: toolResultContent)
            ]
        }

        for message in context.recentMessages where context.includesInHistory(message) {
            for round in context.historicalToolRounds[message.id] ?? [] {
                messages += roundMessages(round)
            }
            guard !message.text.isEmpty || !message.attachments.isEmpty else { continue }
            let text = formatter.multimodalText(for: message)
            let content = anthropicContent(
                text: text,
                attachments: message.attachments,
                orderedBlocks: context.historicalModelInputBlocks[message.id]
            )
            messages.append(AnthropicMessage(
                role: message.role == .assistant ? "assistant" : "user",
                content: content
            ))
        }

        let currentContent = anthropicContent(
            text: context.currentRequest.prompt,
            attachments: context.currentRequest.attachments,
            orderedBlocks: context.currentRequest.modelInputBlocks
        )
        messages.append(AnthropicMessage(role: "user", content: currentContent))

        for round in context.currentRequest.modelVisibleToolRounds {
            messages += roundMessages(round)
        }
        // 第 104 条④：显式缓存标在最后一块上（到这里为止都缓存，下次往后接着读）；只这一次的说明在它后面，不标。
        if context.currentRequest.parameterPlan.explicitCache, let last = messages.indices.last, !messages[last].content.isEmpty {
            messages[last].cacheBreakpointIndex = messages[last].content.count - 1
        }
        // 接在最后那条用户消息（工具结果）后面：tool_result 在前、文字在后。
        if let note = context.trailingNote {
            if let last = messages.indices.last, messages[last].role == "user" {
                messages[last].content.append(.text(note))
            } else {
                messages.append(AnthropicMessage(role: "user", content: [.text(note)]))
            }
        }
        return messages
    }

    private func anthropicContent(
        text: String,
        attachments: [ChatAttachment],
        orderedBlocks: [ModelInputContentBlock]?
    ) -> [AnthropicContent] {
        var blocks = orderedBlocks ?? {
            var fallback: [ModelInputContentBlock] = []
            if !text.isEmpty {
                fallback.append(.text(text))
            }
            fallback += attachments.map(ModelInputContentBlock.attachment)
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
                return value.isEmpty ? nil : .text(value)
            case let .attachment(attachment):
                guard !attachment.isPDFAttachment else { return nil }
                return .attachment(attachment)
            }
        }
    }

    private static func intValue(_ value: Any?) -> Int? {
        (value as? Int) ?? (value as? NSNumber)?.intValue
    }

    /// 第 306 条：`output_tokens_details.thinking_tokens`（思考占了输出多少）；没给就是 nil。
    private static func thinkingTokens(_ details: Any?) -> Int? {
        intValue((details as? [String: Any])?["thinking_tokens"])
    }

}

private struct AnthropicRequest: Encodable {
    let model: String
    let maxTokens: Int
    let system: String?
    let messages: [AnthropicMessage]
    let stream: Bool
    let tools: [AnthropicTool]?
    let temperature: Double?
    let topP: Double?
    let topK: Int?
    let outputConfig: AnthropicOutputConfig?
    let thinking: AnthropicThinkingConfig?

    enum CodingKeys: String, CodingKey {
        case model
        case maxTokens = "max_tokens"
        case system
        case messages
        case stream
        case tools
        case temperature
        case topP = "top_p"
        case topK = "top_k"
        case outputConfig = "output_config"
        case thinking
    }
}

private struct AnthropicOutputConfig: Encodable {
    let effort: String
}

private struct AnthropicThinkingConfig: Encodable {
    let type: String
}

private struct AnthropicMessage: Encodable {
    let role: String
    var content: [AnthropicContent]
    /// 显式缓存（第 104 条④）：这一块带 `cache_control`。
    var cacheBreakpointIndex: Int? = nil

    init(role: String, content: [AnthropicContent]) {
        self.role = role
        self.content = content
    }

    enum CodingKeys: String, CodingKey {
        case role
        case content
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(role, forKey: .role)
        var blocks = container.nestedUnkeyedContainer(forKey: .content)
        for (index, block) in content.enumerated() {
            try blocks.encode(AnthropicBlock(content: block, cached: index == cacheBreakpointIndex))
        }
    }
}

/// 一块内容，要缓存的再带上 `"cache_control": {"type": "ephemeral"}`（写进同一个对象）。
private struct AnthropicBlock: Encodable {
    let content: AnthropicContent
    let cached: Bool

    enum CacheKeys: String, CodingKey {
        case cacheControl = "cache_control"
    }

    func encode(to encoder: Encoder) throws {
        try content.encode(to: encoder)
        guard cached else { return }
        var container = encoder.container(keyedBy: CacheKeys.self)
        try container.encode(["type": "ephemeral"], forKey: .cacheControl)
    }
}

private enum AnthropicContent: Encodable {
    case text(String)
    case image(mediaType: String, data: String)
    case toolUse(ToolCall)
    case toolResult(ToolResult)

    static func attachment(_ attachment: ChatAttachment) -> AnthropicContent {
        if attachment.isPDFAttachment {
            return .text("[PDF 原文件仅保存在本地，本次请求只使用本地解析结果：\(attachment.displayName)]")
        }
        if attachment.kind == .image {
            return .image(mediaType: attachment.mimeType, data: attachment.base64Data)
        }
        return .text("[当前 Anthropic 请求不直接发送此附件：\(attachment.displayName)]")
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .text(text):
            try container.encode("text", forKey: .type)
            try container.encode(text, forKey: .text)
        case let .image(mediaType, data):
            try container.encode("image", forKey: .type)
            try container.encode(AnthropicSource(type: "base64", mediaType: mediaType, data: data), forKey: .source)
        case let .toolUse(call):
            try container.encode("tool_use", forKey: .type)
            try container.encode(call.id, forKey: .id)
            try container.encode(call.name, forKey: .name)
            let input = (try? JSONDecoder().decode(JSONValue.self, from: Data(call.argumentsJSON.utf8))) ?? .object([:])
            try container.encode(input, forKey: .input)
        case let .toolResult(result):
            try container.encode("tool_result", forKey: .type)
            try container.encode(result.toolCallID, forKey: .toolUseID)
            try container.encode(result.content, forKey: .content)
        }
    }

    enum CodingKeys: String, CodingKey {
        case type
        case text
        case source
        case id
        case name
        case input
        case toolUseID = "tool_use_id"
        case content
    }
}

private struct AnthropicSource: Encodable {
    let type: String
    let mediaType: String
    let data: String

    enum CodingKeys: String, CodingKey {
        case type
        case mediaType = "media_type"
        case data
    }
}

private struct AnthropicTool: Encodable {
    let type: String?
    let name: String
    let description: String?
    let inputSchema: [String: JSONValue]?
    let maxUses: Int?

    init(_ definition: ToolDefinition) {
        type = nil
        name = definition.name
        description = definition.description
        inputSchema = definition.parameters
        maxUses = nil
    }

    private init(
        type: String,
        name: String,
        maxUses: Int?
    ) {
        self.type = type
        self.name = name
        description = nil
        inputSchema = nil
        self.maxUses = maxUses
    }

    static let webSearch = AnthropicTool(
        type: "web_search_20250305",
        name: "web_search",
        maxUses: 8
    )

    /// 新版（第 113 条，官方：Fable 5.1、Opus 5.5/5/4.8/4.7/4.6、Sonnet 5.5/5/4.6 用）：服务端会先写代码筛搜索结果，
    /// 不用另外声明代码执行工具、不用 beta 头。
    static let webSearch20260209 = AnthropicTool(
        type: "web_search_20260209",
        name: "web_search",
        maxUses: 8
    )

    static let compatibleWebSearch = AnthropicTool(
        type: "web_search_20250305",
        name: "web_search",
        maxUses: nil
    )

    enum CodingKeys: String, CodingKey {
        case type
        case name
        case description
        case inputSchema = "input_schema"
        case maxUses = "max_uses"
    }
}

private struct AnthropicResponse: Decodable {
    let id: String?
    let content: [AnthropicResponseContent]
    let usage: AnthropicUsage?

    var text: String {
        content.filter { $0.type == "text" }.compactMap(\.text).joined()
    }

    var reasoning: String {
        content.filter { $0.type == "thinking" }.compactMap(\.thinking).joined()
    }

    var toolCalls: [ToolCall] {
        content.compactMap(\.toolCall)
    }
}

private struct AnthropicResponseContent: Decodable {
    let type: String
    let text: String?
    let thinking: String?
    let id: String?
    let name: String?
    let input: JSONValue?

    var toolCall: ToolCall? {
        guard type == "tool_use", let name else {
            return nil
        }
        let arguments = input.flatMap { try? JSONEncoder().encode($0) }
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return ToolCall(id: id ?? UUID().uuidString, name: name, argumentsJSON: arguments)
    }
}

private struct AnthropicUsage: Decodable {
    let inputTokens: Int?
    let outputTokens: Int?
    let cacheCreationInputTokens: Int?
    let cacheReadInputTokens: Int?
    /// 第 306 条：输出里思考占多少（官方 `usage.output_tokens_details.thinking_tokens`），给了上下文就能减掉思考。
    let outputTokensDetails: AnthropicOutputTokensDetails?

    /// input_tokens 不含缓存读写那两部分。
    var totalInputTokens: Int? {
        let parts = [inputTokens, cacheCreationInputTokens, cacheReadInputTokens].compactMap { $0 }
        return parts.isEmpty ? nil : parts.reduce(0, +)
    }

    enum CodingKeys: String, CodingKey {
        case inputTokens = "input_tokens"
        case outputTokens = "output_tokens"
        case cacheCreationInputTokens = "cache_creation_input_tokens"
        case cacheReadInputTokens = "cache_read_input_tokens"
        case outputTokensDetails = "output_tokens_details"
    }
}

private struct AnthropicOutputTokensDetails: Decodable {
    let thinkingTokens: Int?

    enum CodingKeys: String, CodingKey {
        case thinkingTokens = "thinking_tokens"
    }
}

private final class AnthropicUsageAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private var inputTokens: Int?
    private var outputTokens: Int?
    private var thinkingTokens: Int?
    private var cachedInputTokens: Int?

    var usage: ClientTokenUsage? {
        lock.lock()
        defer { lock.unlock() }
        guard inputTokens != nil || outputTokens != nil else {
            return nil
        }
        return ClientTokenUsage(
            inputTokenCount: inputTokens,
            outputTokenCount: outputTokens,
            reasoningTokenCount: thinkingTokens,
            cachedInputTokenCount: cachedInputTokens
        )
    }

    func setInput(_ value: Int?, cached: Int?) {
        guard let value else { return }
        lock.lock()
        inputTokens = value
        cachedInputTokens = cached
        lock.unlock()
    }

    func setOutput(_ value: Int?, thinking: Int?) {
        guard let value else { return }
        lock.lock()
        outputTokens = value
        if let thinking { thinkingTokens = thinking }
        lock.unlock()
    }
}
