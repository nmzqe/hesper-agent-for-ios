import Foundation

enum DashScopeEmbeddedErrorParser {
    static func error(from data: Data) -> APIError? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        if let code = normalizedValue(root["code"]), !isSuccessCode(code) {
            let message = normalizedValue(root["message"])
                ?? normalizedValue(root["msg"])
                ?? ""
            return makeError(code: code, message: message, data: data)
        }

        // 异步生图的失败码通常位于 output 内，而 HTTP 状态仍是 200。
        // 只有任务已进入明确失败终态时才读取这里，避免把成功响应中的普通字段当成错误。
        if let output = root["output"] as? [String: Any],
           let taskStatus = normalizedValue(output["task_status"] ?? output["taskStatus"]),
           isFailedTaskStatus(taskStatus) {
            let code = normalizedValue(output["code"])
                ?? normalizedValue(output["error_code"])
                ?? "Task.\(taskStatus.uppercased())"
            let message = normalizedValue(output["message"])
                ?? normalizedValue(output["msg"])
                ?? normalizedValue(output["error_message"])
                ?? ""
            return makeError(code: code, message: message, data: data)
        }

        return nil
    }

    private static func makeError(
        code: String,
        message: String,
        data: Data
    ) -> APIError {
        let details = String(data: data, encoding: .utf8)
            ?? [code, message].filter { !$0.isEmpty }.joined(separator: ": ")
        return APIError.providerError(
            ProviderAPIError(
                provider: "DashScope",
                code: code,
                category: category(code: code),
                details: details
            )
        )
    }

    private static func normalizedValue(_ value: Any?) -> String? {
        guard let value = stringValue(value)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else {
            return nil
        }
        return value
    }

    private static func stringValue(_ value: Any?) -> String? {
        if let value = value as? String {
            return value
        }
        if let value = value as? NSNumber {
            return value.stringValue
        }
        return nil
    }

    private static func isSuccessCode(_ code: String) -> Bool {
        ["ok", "success", "succeeded", "200", "20000000"].contains(code.lowercased())
    }

    private static func isFailedTaskStatus(_ status: String) -> Bool {
        ["FAILED", "CANCELED", "CANCELLED", "UNKNOWN"].contains(status.uppercased())
    }

    private static func category(code: String) -> ProviderAPIErrorCategory {
        // 只按服务商给出的业务错误码分类。message 仅保留在详情中，
        // 避免一段含糊的自然语言把未知错误误判成参数错误并触发重试。
        let compact = code
            .lowercased()
            .replacingOccurrences(
                of: #"[^a-z0-9\u4e00-\u9fff]+"#,
                with: "",
                options: .regularExpression
            )

        switch compact {
        case "400": return .invalidRequest
        case "401": return .authentication
        case "402": return .quotaOrBilling
        case "403": return .permissionDenied
        case "404": return .notFound
        case "408": return .requestTimeout
        case "429": return .rateLimited
        case "500", "502", "503", "504": return .serviceUnavailable
        default: break
        }

        if containsAny(
            compact,
            ["throttl", "ratelimit", "toomanyrequests", "qpslimit", "concurrencylimit", "限流", "请求过多"]
        ) {
            return .rateLimited
        }
        if containsAny(
            compact,
            ["arrearage", "insufficientbalance", "quotaexhausted", "quotaexceeded", "billing", "paymentrequired", "billoverdue", "余额不足", "欠费", "额度不足"]
        ) {
            return .quotaOrBilling
        }
        if containsAny(
            compact,
            ["invalidapikey", "missingapikey", "invalidsignature", "signaturedoesnotmatch", "invalidsecuritytoken", "invalidaccesskey", "unauthorized", "authentication", "认证失败", "密钥无效"]
        ) {
            return .authentication
        }
        if containsAny(
            compact,
            ["accessdenied", "forbidden", "permissiondenied", "没有权限", "无权访问"]
        ) {
            return .permissionDenied
        }
        if containsAny(
            compact,
            ["notfound", "notexist", "modelnotfound", "modelnotexist", "不存在", "未找到"]
        ) {
            return .notFound
        }
        if containsAny(
            compact,
            ["timeout", "timedout", "requestexpired", "requesttimetooskewed", "超时", "已过期"]
        ) {
            return .requestTimeout
        }
        if containsAny(
            compact,
            ["datainspection", "contentfilter", "contentblocked", "inappropriate", "safety", "内容审核", "内容安全"]
        ) {
            return .contentRejected
        }
        if containsAny(
            compact,
            ["serviceunavailable", "internalerror", "systemerror", "servererror", "upstreamerror", "overloaded", "服务不可用", "内部错误", "系统错误"]
        ) {
            return .serviceUnavailable
        }
        if containsAny(
            compact,
            ["invalidparameter", "missingparameter", "illegalparameter", "badrequest", "invalidrequest", "invalidinput", "unsupported", "invalidmodel", "参数错误", "参数无效", "不支持"]
        ) {
            return .invalidRequest
        }
        return .unknown
    }

    private static func containsAny(_ text: String, _ fragments: [String]) -> Bool {
        fragments.contains { text.contains($0) }
    }
}

struct DashScopeAPIClient: Sendable {
    private let transport = HTTPTransport()

    func send(
        request chatRequest: ChatRequest,
        session: ChatSession,
        configuration: APIConfiguration,
        apiKey: String,
        modelContext: ModelContext? = nil,
        tools: [ToolDefinition] = []
    ) async throws -> ClientResult {
        try validateAttachments(chatRequest, modelContext: modelContext, protocolMode: configuration.protocolMode)
        let usesMultimodalEndpoint = configuration.protocolMode == .dashScopeMultimodalChat
        var request = try makeRequest(
            configuration: configuration,
            apiKey: apiKey,
            stream: false,
            multimodal: usesMultimodalEndpoint
        )
        request.httpBody = try JSONEncoder.modelRequest().encode(
            makeBody(
                request: chatRequest,
                session: session,
                configuration: configuration,
                stream: false,
                multimodal: usesMultimodalEndpoint,
                modelContext: modelContext,
                tools: tools
            )
        )

        let (data, response) = try await ProviderNetwork.data(for: request)
        try transport.validate(response, data: data)
        try throwEmbeddedErrorIfNeeded(data)

        let chunk = try decodeChunk(data)
        let text = chunk.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let reasoning = chunk.reasoning.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !reasoning.isEmpty || !chunk.toolCalls.isEmpty else {
            throw APIError.emptyResponse
        }
        return ClientResult(
            text: text,
            reasoningText: reasoning,
            responseID: chunk.requestID,
            usage: chunk.tokenUsage,
            hasReasoningContent: !reasoning.isEmpty,
            toolCalls: chunk.toolCalls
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
        try validateAttachments(chatRequest, modelContext: modelContext, protocolMode: configuration.protocolMode)
        let usesMultimodalEndpoint = configuration.protocolMode == .dashScopeMultimodalChat
        var request = try makeRequest(
            configuration: configuration,
            apiKey: apiKey,
            stream: true,
            multimodal: usesMultimodalEndpoint
        )
        request.httpBody = try JSONEncoder.modelRequest().encode(
            makeBody(
                request: chatRequest,
                session: session,
                configuration: configuration,
                stream: true,
                multimodal: usesMultimodalEndpoint,
                modelContext: modelContext,
                tools: tools
            )
        )

        let deltaBuffer = StreamingDeltaBuffer(continuation: continuation)
        let toolAccumulator = StreamedToolCallAccumulator()
        let usageAccumulator = DashScopeUsageAccumulator()
        defer {
            deltaBuffer.flush()
            for toolCall in toolAccumulator.completedCalls() {
                continuation.yield(.toolCall(toolCall))
            }
            if let usage = usageAccumulator.usage {
                continuation.yield(.tokenUsage(usage))
            }
        }

        try await transport.readServerSentEvents(request: request) { _, data in
            if String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) == "[DONE]" {
                return
            }
            try throwEmbeddedErrorIfNeeded(data)
            let chunk = try decodeChunk(data)
            if let requestID = chunk.requestID, !requestID.isEmpty {
                deltaBuffer.yieldEvent(.responseID(requestID))
            }
            if !chunk.reasoning.isEmpty {
                deltaBuffer.yieldReasoning(chunk.reasoning)
            }
            if !chunk.text.isEmpty {
                deltaBuffer.yieldText(chunk.text)
            }
            if let usage = chunk.tokenUsage {
                usageAccumulator.set(usage)
            }
            for call in chunk.toolCallDeltas {
                toolAccumulator.append(
                    index: call.index,
                    id: call.id,
                    name: call.name,
                    arguments: call.arguments
                )
            }
        }
    }

    private func makeRequest(
        configuration: APIConfiguration,
        apiKey: String,
        stream: Bool,
        multimodal: Bool
    ) throws -> URLRequest {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            throw APIError.missingAPIKey
        }
        guard let url = endpointURL(configuration.baseURL, multimodal: multimodal) else {
            throw APIError.invalidBaseURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if stream {
            request.setValue("enable", forHTTPHeaderField: "X-DashScope-SSE")
        }
        return request
    }

    private func validateAttachments(_ request: ChatRequest, modelContext: ModelContext?, protocolMode: APIProtocolMode) throws {
        let containsRealImages = modelContext?.containsRealImages
            ?? (request.attachments.contains(where: { $0.kind == .image }) || request.modelVisibleToolResults.contains { $0.media != nil })
        guard protocolMode != .dashScopeChat || !containsRealImages else {
            throw APIError.unsupportedFeature("DashScope 文本生成兼容格式不支持图片附件，请改用 DashScope 多模态生成兼容格式。")
        }
    }

    private func endpointURL(_ baseURL: String, multimodal: Bool) -> URL? {
        var base = baseURL
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !base.isEmpty else {
            return nil
        }

        if let range = base.range(of: "/compatible-mode/v1", options: [.caseInsensitive, .backwards]) {
            base = String(base[..<range.lowerBound])
        }

        if base.lowercased().hasSuffix("/api/v1") {
            base.removeLast("/api/v1".count)
        }

        let desiredPath = multimodal
            ? "/api/v1/services/aigc/multimodal-generation/generation"
            : "/api/v1/services/aigc/text-generation/generation"

        if let range = base.range(of: "/api/v1/services/aigc/", options: [.caseInsensitive, .backwards]) {
            let origin = String(base[..<range.lowerBound])
            return URL(string: origin + desiredPath)
        }
        return URL(string: base + desiredPath)
    }

    private func makeBody(
        request: ChatRequest,
        session: ChatSession,
        configuration: APIConfiguration,
        stream: Bool,
        multimodal: Bool,
        modelContext: ModelContext?,
        tools: [ToolDefinition]
    ) -> JSONValue {
        let context = modelContext ?? ModelContext(
            systemInstruction: configuration.instructions,
            recentMessages: session.messages,
            currentRequest: request,
            shouldUsePreviousResponseID: false,
            previousResponseID: nil,
            referenceLedger: session.referenceLedger
        )
        let plan = request.parameterPlan
        var parameters: [String: JSONValue] = [
            "result_format": .string("message")
        ]
        if stream {
            parameters["incremental_output"] = .bool(true)
        }
        if configuration.nativeWebSearchEnabled,
           configuration.nativeWebSearchStrategy == .dashScopeEnableSearch {
            parameters["enable_search"] = .bool(true)
        }
        if let enableThinking = plan.reasoningRequest?.dashScopeEnableThinking {
            parameters["enable_thinking"] = .bool(enableThinking)
        }
        if let value = plan.temperature { parameters["temperature"] = .number(value) }
        if let value = plan.topP { parameters["top_p"] = .number(value) }
        if let value = plan.topK { parameters["top_k"] = .number(Double(value)) }
        if let value = plan.maxTokens { parameters["max_tokens"] = .number(Double(value)) }
        if !tools.isEmpty {
            parameters["tools"] = .array(tools.map(toolJSON))
        }

        return .object([
            "model": .string(configuration.model),
            "input": .object([
                "messages": .array(buildMessages(context: context, multimodal: multimodal))
            ]),
            "parameters": .object(parameters)
        ])
    }

    private func buildMessages(context: ModelContext, multimodal: Bool) -> [JSONValue] {
        let formatter = ModelContextTextFormatter(referenceLedger: context.referenceLedger)
        var messages: [JSONValue] = []
        if !context.systemInstruction.isEmpty {
            messages.append(messageJSON(role: "system", text: context.systemInstruction, multimodal: multimodal))
        }
        let contextBlock = formatter.contextBlock(context)
        if !contextBlock.isEmpty {
            messages.append(messageJSON(role: "user", text: contextBlock, multimodal: multimodal))
        }
        // 一批工具：模型那一轮的话 + 调用，再逐个结果；这一轮里的前几批和以前回答里的各批（第 104 条）都这样编。
        func roundMessages(_ round: ToolRound) -> [JSONValue] {
            var out: [JSONValue] = []
            var assistant: [String: JSONValue] = [
                "role": .string("assistant"),
                "content": .string(round.assistantText)
            ]
            assistant["tool_calls"] = .array(round.toolCalls.map(toolCallJSON))
            out.append(.object(assistant))
            out += round.toolResults.map { result in
                .object([
                    "role": .string("tool"),
                    "content": .string(result.content),
                    "tool_call_id": .string(result.toolCallID),
                    "name": .string(result.name)
                ])
            }
            if multimodal {
                out += round.toolResults.compactMap { result in
                    guard let media = result.media else {
                        return nil
                    }
                    guard !media.attachment.isPDFAttachment else {
                        return nil
                    }
                    return .object([
                        "role": .string("user"),
                        "content": .array([
                            .object(["image": .string(media.attachment.dataURL)]),
                            .object(["text": .string(media.modelLabel)])
                        ])
                    ])
                }
            }
            return out
        }

        for message in context.recentMessages where context.includesInHistory(message) {
            for round in context.historicalToolRounds[message.id] ?? [] {
                messages += roundMessages(round)
            }
            guard !message.text.isEmpty || !message.attachments.isEmpty else { continue }
            messages.append({ () -> JSONValue in
                if multimodal {
                    let text = formatter.multimodalText(for: message)
                    let content = dashScopeMultimodalContent(
                        text: text,
                        attachments: message.attachments,
                        orderedBlocks: context.historicalModelInputBlocks[message.id]
                    )
                    return .object([
                        "role": .string(message.role == .assistant ? "assistant" : "user"),
                        "content": .array(content)
                    ])
                }
                return messageJSON(
                    role: message.role == .assistant ? "assistant" : "user",
                    text: formatter.transcriptText(for: message),
                    multimodal: false
                )
            }())
        }

        if multimodal {
            let content = dashScopeMultimodalContent(
                text: context.currentRequest.prompt,
                attachments: context.currentRequest.attachments,
                orderedBlocks: context.currentRequest.modelInputBlocks
            )
            messages.append(.object(["role": .string("user"), "content": .array(content)]))
        } else {
            messages.append(messageJSON(role: "user", text: context.currentRequest.prompt, multimodal: false))
        }

        for round in context.currentRequest.modelVisibleToolRounds {
            messages += roundMessages(round)
        }
        if let note = context.trailingNote {
            messages.append(messageJSON(role: "user", text: note, multimodal: multimodal))
        }
        return messages
    }

    private func dashScopeMultimodalContent(
        text: String,
        attachments: [ChatAttachment],
        orderedBlocks: [ModelInputContentBlock]?
    ) -> [JSONValue] {
        guard let orderedBlocks else {
            var content: [JSONValue] = attachments
                .filter { !$0.isPDFAttachment }
                .map(multimodalJSON)
            if !text.isEmpty {
                content.append(.object(["text": .string(text)]))
            }
            return content
        }

        var blocks = orderedBlocks
        blocks += attachments
            .filter { !$0.isPDFAttachment && !$0.isPDFDerivedImage }
            .map(ModelInputContentBlock.attachment)
        return blocks.compactMap { block in
            switch block {
            case let .text(value):
                return value.isEmpty ? nil : .object(["text": .string(value)])
            case let .attachment(attachment):
                guard !attachment.isPDFAttachment else { return nil }
                return multimodalJSON(attachment)
            }
        }
    }

    private func multimodalJSON(_ attachment: ChatAttachment) -> JSONValue {
        attachment.kind == .image
            ? .object(["image": .string(attachment.dataURL)])
            : .object(["text": .string("[附件：\(attachment.displayName)]")])
    }

    private func messageJSON(role: String, text: String, multimodal: Bool) -> JSONValue {
        .object([
            "role": .string(role),
            "content": multimodal ? .array([.object(["text": .string(text)])]) : .string(text)
        ])
    }

    private func toolJSON(_ definition: ToolDefinition) -> JSONValue {
        .object([
            "type": .string("function"),
            "function": .object([
                "name": .string(definition.name),
                "description": .string(definition.description),
                "parameters": .object(definition.parameters)
            ])
        ])
    }

    private func toolCallJSON(_ call: ToolCall) -> JSONValue {
        .object([
            "id": .string(call.id),
            "type": .string("function"),
            "function": .object([
                "name": .string(call.name),
                "arguments": .string(call.argumentsJSON)
            ])
        ])
    }

    private func decodeChunk(_ data: Data) throws -> DashScopeChunk {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw APIError.invalidResponse
        }
        let output = root["output"] as? [String: Any]
        let choices = output?["choices"] as? [[String: Any]] ?? []
        let message = choices.first?["message"] as? [String: Any] ?? [:]
        let usage = root["usage"] as? [String: Any]
        let inputTokenCount = Self.intValue(
            usage?["input_tokens"]
                ?? usage?["inputTokens"]
                ?? usage?["prompt_tokens"]
                ?? usage?["promptTokens"]
        )
        let outputTokenCount = Self.intValue(
            usage?["output_tokens"]
                ?? usage?["outputTokens"]
                ?? usage?["completion_tokens"]
                ?? usage?["completionTokens"]
        )
        let outputTokenDetails = (usage?["output_tokens_details"] as? [String: Any])
            ?? (usage?["outputTokensDetails"] as? [String: Any])
            ?? (usage?["completion_tokens_details"] as? [String: Any])
            ?? (usage?["completionTokensDetails"] as? [String: Any])
        let reasoningTokenCount = Self.intValue(
            usage?["reasoning_tokens"]
                ?? usage?["reasoningTokens"]
                ?? usage?["thinking_tokens"]
                ?? usage?["thinkingTokens"]
                ?? outputTokenDetails?["reasoning_tokens"]
                ?? outputTokenDetails?["reasoningTokens"]
                ?? outputTokenDetails?["thinking_tokens"]
                ?? outputTokenDetails?["thinkingTokens"]
        )
        let totalTokenCount = Self.intValue(usage?["total_tokens"] ?? usage?["totalTokens"])
        let inputTokenDetails = (usage?["prompt_tokens_details"] as? [String: Any])
            ?? (usage?["input_tokens_details"] as? [String: Any])
        let cachedTokenCount = Self.intValue(inputTokenDetails?["cached_tokens"] ?? usage?["cached_tokens"])
        let toolCallDeltas = Self.toolCallDeltas(message["tool_calls"])
        return DashScopeChunk(
            requestID: (root["request_id"] as? String) ?? (root["requestId"] as? String),
            text: Self.textValue(message["content"]),
            reasoning: Self.reasoningValue(message),
            toolCalls: toolCallDeltas.compactMap(\.toolCall),
            toolCallDeltas: toolCallDeltas,
            tokenUsage: usage == nil
                ? nil
                : ClientTokenUsage(
                    inputTokenCount: inputTokenCount,
                    outputTokenCount: outputTokenCount,
                    reasoningTokenCount: reasoningTokenCount,
                    totalTokenCount: totalTokenCount,
                    cachedInputTokenCount: cachedTokenCount
                )
        )
    }

    private func throwEmbeddedErrorIfNeeded(_ data: Data) throws {
        if let error = DashScopeEmbeddedErrorParser.error(from: data) {
            throw error
        }
    }

    private static func textValue(_ value: Any?) -> String {
        if let text = value as? String {
            return text
        }
        if let parts = value as? [[String: Any]] {
            return parts.compactMap { ($0["text"] as? String) ?? ($0["content"] as? String) }.joined()
        }
        return ""
    }

    private static func reasoningValue(_ message: [String: Any]) -> String {
        for key in ["reasoning_content", "reasoning", "thinking", "thinking_content"] {
            if let text = message[key] as? String {
                return text
            }
        }
        return ""
    }

    private static func toolCallDeltas(_ value: Any?) -> [DashScopeToolCallDelta] {
        guard let calls = value as? [[String: Any]] else {
            return []
        }
        return calls.enumerated().map { fallbackIndex, call in
            let function = call["function"] as? [String: Any] ?? [:]
            let arguments: String?
            if let string = function["arguments"] as? String {
                arguments = string
            } else if let object = function["arguments"], JSONSerialization.isValidJSONObject(object),
                      let data = try? JSONSerialization.data(withJSONObject: object),
                      let string = String(data: data, encoding: .utf8) {
                arguments = string
            } else {
                arguments = nil
            }
            return DashScopeToolCallDelta(
                index: intValue(call["index"]) ?? fallbackIndex,
                id: call["id"] as? String,
                name: function["name"] as? String,
                arguments: arguments
            )
        }
    }

    private static func intValue(_ value: Any?) -> Int? {
        (value as? Int) ?? (value as? NSNumber)?.intValue
    }
}

private struct DashScopeChunk {
    let requestID: String?
    let text: String
    let reasoning: String
    let toolCalls: [ToolCall]
    let toolCallDeltas: [DashScopeToolCallDelta]
    let tokenUsage: ClientTokenUsage?
}

private struct DashScopeToolCallDelta {
    let index: Int
    let id: String?
    let name: String?
    let arguments: String?

    var toolCall: ToolCall? {
        guard let name, !name.isEmpty else {
            return nil
        }
        return ToolCall(
            id: id ?? UUID().uuidString,
            name: name,
            argumentsJSON: arguments ?? "{}"
        )
    }
}

private final class DashScopeUsageAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private var value: ClientTokenUsage?

    var usage: ClientTokenUsage? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ newValue: ClientTokenUsage) {
        lock.lock()
        value = newValue
        lock.unlock()
    }
}
