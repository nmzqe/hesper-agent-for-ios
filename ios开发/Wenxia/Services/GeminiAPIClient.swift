import Foundation
import OSLog

enum GeminiEndpointURLPolicy {
    static func versionedBaseURL(for configuration: APIConfiguration) -> String? {
        let base = configuration.baseURL
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !base.isEmpty else {
            return nil
        }

        if base.hasSuffix("/v1") || base.hasSuffix("/v1beta") {
            return base
        }
        return base + (configuration.protocolMode == .geminiImageGeneration ? "/v1" : "/v1beta")
    }
}

struct GeminiAPIClient: Sendable {
    private let transport = HTTPTransport()
    private static let streamLogger = Logger(
        subsystem: "local.wenxia.app",
        category: "GeminiStreaming"
    )

    func send(
        request chatRequest: ChatRequest,
        session: ChatSession,
        configuration: APIConfiguration,
        apiKey: String,
        modelContext: ModelContext? = nil,
        tools: [ToolDefinition] = []
    ) async throws -> ClientResult {
        var request = try makeRequest(configuration: configuration, apiKey: apiKey, stream: false)
        request.httpBody = try JSONEncoder.modelRequest().encode(
            makeBody(
                request: chatRequest,
                session: session,
                configuration: configuration,
                modelContext: modelContext,
                tools: tools
            )
        )

        let (data, response) = try await ProviderNetwork.data(for: request)
        try transport.validate(response, data: data)

        let decoded = try JSONDecoder().decode(GeminiResponse.self, from: data)
        let text = decoded.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let reasoning = decoded.reasoning.trimmingCharacters(in: .whitespacesAndNewlines)
        let imageDataURL = decoded.imageDataURL
        let toolCalls = decoded.toolCalls
        guard !text.isEmpty || !reasoning.isEmpty || imageDataURL != nil || !toolCalls.isEmpty else {
            throw APIError.emptyResponse
        }
        let usage = decoded.usageMetadata?.clientUsage
        var result = ClientResult(
            text: text.isEmpty && imageDataURL != nil ? "图片已生成" : text,
            reasoningText: reasoning,
            responseID: nil,
            usage: usage,
            hasReasoningContent: !reasoning.isEmpty || (decoded.usageMetadata?.thoughtsTokenCount ?? 0) > 0,
            toolCalls: toolCalls
        )
        result.imageDataURL = imageDataURL
        return result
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
        var request = try makeRequest(configuration: configuration, apiKey: apiKey, stream: true)
        request.httpBody = try JSONEncoder.modelRequest().encode(
            makeBody(
                request: chatRequest,
                session: session,
                configuration: configuration,
                modelContext: modelContext,
                tools: tools
            )
        )

        let decoder = JSONDecoder()
        let deltaBuffer = StreamingDeltaBuffer(continuation: continuation)
        let diagnostics = GeminiStreamDiagnostics()
        defer {
            deltaBuffer.flush()
            if DevelopmentDiagnostics.enabled(.network) {
                let snapshot = diagnostics.snapshot
                Self.streamLogger.debug(
                    "stream_summary frames=\(snapshot.totalFrames, privacy: .public) decoded=\(snapshot.decodedFrames, privacy: .public) failed=\(snapshot.failedFrames, privacy: .public) events=\(snapshot.eventNames, privacy: .public) keys=\(snapshot.topLevelKeys, privacy: .public) parts=\(snapshot.partTypes, privacy: .public) finish=\(snapshot.finishReasons, privacy: .public)"
                )
            }
        }
        try await transport.readServerSentEvents(request: request) { eventName, data in
            if String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) == "[DONE]" {
                return
            }

            diagnostics.recordFrame(eventName: eventName, data: data)
            do {
                let chunk = try decoder.decode(GeminiResponse.self, from: data)
                diagnostics.recordDecoded(chunk)
                if let usage = chunk.usageMetadata {
                    deltaBuffer.yieldEvent(.tokenUsage(usage.clientUsage))
                }
                for candidate in chunk.candidates {
                    for part in candidate.content.parts {
                        if let text = part.text, !text.isEmpty {
                            if part.thought == true {
                                deltaBuffer.yieldReasoning(text)
                            } else {
                                deltaBuffer.yieldText(text)
                            }
                        }
                        if let toolCall = part.toolCall {
                            continuation.yield(.toolCall(toolCall))
                        }
                    }
                }
            } catch {
                diagnostics.recordDecodeFailure()
            }
        }
    }

    private func makeRequest(configuration: APIConfiguration, apiKey: String, stream: Bool) throws -> URLRequest {
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw APIError.missingAPIKey
        }

        guard let url = endpointURL(configuration: configuration, stream: stream) else {
            throw APIError.invalidBaseURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return request
    }

    private func makeBody(
        request: ChatRequest,
        session: ChatSession,
        configuration: APIConfiguration,
        modelContext: ModelContext? = nil,
        tools: [ToolDefinition] = []
    ) -> GeminiRequest {
        let plan = request.parameterPlan
        let isImageGeneration = configuration.protocolMode == .geminiImageGeneration
        let context = modelContext ?? ModelContext(
            systemInstruction: configuration.instructions,
            recentMessages: session.messages,
            currentRequest: request,
            shouldUsePreviousResponseID: false,
            previousResponseID: nil,
            referenceLedger: session.referenceLedger
        )
        var requestTools: [GeminiTool] = []
        if !tools.isEmpty {
            requestTools.append(GeminiTool(functionDefinitions: tools))
        }
        if configuration.nativeWebSearchEnabled,
           let strategy = configuration.nativeWebSearchStrategy,
           let webSearchTool = GeminiTool(strategy: strategy) {
            requestTools.insert(webSearchTool, at: 0)
        }

        return GeminiRequest(
            systemInstruction: GeminiContent(role: nil, parts: [.init(text: context.systemInstruction)]),
            contents: buildContents(context: context),
            tools: requestTools.isEmpty ? nil : requestTools,
            generationConfig: GeminiGenerationConfig(
                temperature: plan.temperature,
                topP: plan.topP,
                topK: plan.topK,
                maxOutputTokens: plan.maxTokens,
                thinkingConfig: GeminiThinkingConfig(
                    thinkingLevel: plan.reasoningRequest?.geminiThinkingLevel,
                    thinkingBudget: plan.reasoningRequest?.geminiThinkingBudget
                ).nilIfEmpty,
                responseModalities: isImageGeneration ? ["TEXT", "IMAGE"] : nil,
                imageConfig: isImageGeneration ? imageConfig(for: configuration) : nil
            )
        )
    }

    private func endpointURL(configuration: APIConfiguration, stream: Bool) -> URL? {
        guard let prefix = GeminiEndpointURLPolicy.versionedBaseURL(for: configuration) else {
            return nil
        }

        let modelID = normalizedGeminiModelID(configuration.model)
        let model = modelID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? modelID
        let method = stream ? "streamGenerateContent" : "generateContent"
        let suffix = "/models/\(model):\(method)"
        return URL(string: prefix + suffix + (stream ? "?alt=sse" : ""))
    }

    private func imageConfig(for configuration: APIConfiguration) -> GeminiImageConfig {
        let size = configuration.imageSettings.size.lowercased().replacingOccurrences(of: "*", with: "x")
        let aspectRatio: String
        switch size {
        case "1536x1024", "1792x1024", "3840x2160":
            aspectRatio = size == "3840x2160" ? "16:9" : "3:2"
        case "1024x1536", "1024x1792", "2160x3840":
            aspectRatio = size == "2160x3840" ? "9:16" : "2:3"
        default:
            aspectRatio = "1:1"
        }

        let model = configuration.model.lowercased()
        let imageSize: String?
        if model.contains("gemini-2.5") || model.contains("flash-lite-image") {
            imageSize = nil
        } else if size.contains("3840") {
            imageSize = "4K"
        } else if size.contains("2048") {
            imageSize = "2K"
        } else {
            imageSize = "1K"
        }
        return GeminiImageConfig(aspectRatio: aspectRatio, imageSize: imageSize)
    }

    private func normalizedGeminiModelID(_ model: String) -> String {
        var trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.lowercased().hasPrefix("models/") {
            trimmed = String(trimmed.dropFirst("models/".count))
        }
        return trimmed
    }

    private func buildContents(context: ModelContext) -> [GeminiContent] {
        let formatter = ModelContextTextFormatter(referenceLedger: context.referenceLedger)
        var contents: [GeminiContent] = []
        let contextBlock = formatter.contextBlock(context)
        if !contextBlock.isEmpty {
            contents.append(GeminiContent(role: "user", parts: [.init(text: contextBlock)]))
        }

        // 一批工具：模型那一轮的话 + 调用，再一条带全部结果的；这一轮里的前几批和以前回答里的各批（第 104 条）都这样编。
        func roundContents(_ round: ToolRound) -> [GeminiContent] {
            var out: [GeminiContent] = []
            var modelParts: [GeminiPart] = []
            if !round.assistantText.isEmpty {
                modelParts.append(.init(text: round.assistantText))
            }
            modelParts += round.toolCalls.map(GeminiPart.functionCall)
            if !modelParts.isEmpty {
                out.append(GeminiContent(role: "model", parts: modelParts))
            }

            let callsByID = Dictionary(
                round.toolCalls.map { ($0.id, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            var responseParts = round.toolResults.map { result in
                GeminiPart.functionResponse(result, call: callsByID[result.toolCallID])
            }
            for result in round.toolResults {
                guard let media = result.media else {
                    continue
                }
                guard !media.attachment.isPDFAttachment else {
                    continue
                }
                responseParts.append(
                    .init(text: media.modelLabel)
                )
                responseParts.append(
                    .init(inlineData: GeminiInlineData(mimeType: media.mimeType, data: media.base64Data))
                )
            }
            out.append(GeminiContent(role: "user", parts: responseParts))
            return out
        }

        for message in context.recentMessages where context.includesInHistory(message) {
            for round in context.historicalToolRounds[message.id] ?? [] {
                contents += roundContents(round)
            }
            guard !message.text.isEmpty || !message.attachments.isEmpty else { continue }
            let text = formatter.multimodalText(for: message)
            let parts = geminiParts(
                text: text,
                attachments: message.attachments,
                orderedBlocks: context.historicalModelInputBlocks[message.id]
            )
            contents.append(GeminiContent(
                role: message.role == .assistant ? "model" : "user",
                parts: parts
            ))
        }

        let currentParts = geminiParts(
            text: context.currentRequest.prompt,
            attachments: context.currentRequest.attachments,
            orderedBlocks: context.currentRequest.modelInputBlocks
        )

        contents.append(GeminiContent(role: "user", parts: currentParts))

        for round in context.currentRequest.modelVisibleToolRounds {
            contents += roundContents(round)
        }
        // 接在最后那条用户内容（函数结果）后面，不另起一条。
        if let note = context.trailingNote {
            if let last = contents.last, last.role == "user" {
                contents[contents.count - 1] = GeminiContent(role: "user", parts: last.parts + [.init(text: note)])
            } else {
                contents.append(GeminiContent(role: "user", parts: [.init(text: note)]))
            }
        }
        return contents
    }

    private func geminiParts(
        text: String,
        attachments: [ChatAttachment],
        orderedBlocks: [ModelInputContentBlock]?
    ) -> [GeminiPart] {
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
        if orderedBlocks != nil {
            blocks += attachments
                .filter { !$0.isPDFAttachment && !$0.isPDFDerivedImage }
                .map(ModelInputContentBlock.attachment)
        }
        return blocks.compactMap { block in
            switch block {
            case let .text(value):
                return value.isEmpty ? nil : GeminiPart(text: value)
            case let .attachment(attachment):
                guard !attachment.isPDFAttachment else { return nil }
                return GeminiPart(
                    inlineData: GeminiInlineData(
                        mimeType: attachment.mimeType,
                        data: attachment.base64Data
                    )
                )
            }
        }
    }
}

private struct GeminiRequest: Encodable {
    let systemInstruction: GeminiContent?
    let contents: [GeminiContent]
    let tools: [GeminiTool]?
    let generationConfig: GeminiGenerationConfig

    enum CodingKeys: String, CodingKey {
        case systemInstruction = "system_instruction"
        case contents
        case tools
        case generationConfig
    }
}

private struct GeminiGenerationConfig: Encodable {
    let temperature: Double?
    let topP: Double?
    let topK: Int?
    let maxOutputTokens: Int?
    let thinkingConfig: GeminiThinkingConfig?
    let responseModalities: [String]?
    let imageConfig: GeminiImageConfig?

    enum CodingKeys: String, CodingKey {
        case temperature
        case topP
        case topK
        case maxOutputTokens
        case thinkingConfig
        case responseModalities
        case imageConfig
    }
}

private struct GeminiThinkingConfig: Encodable {
    let thinkingLevel: String?
    let thinkingBudget: Int?

    var nilIfEmpty: GeminiThinkingConfig? {
        thinkingLevel == nil && thinkingBudget == nil ? nil : self
    }
}

private struct GeminiImageConfig: Encodable {
    let aspectRatio: String
    let imageSize: String?
}

private struct GeminiContent: Codable {
    let role: String?
    let parts: [GeminiPart]
}

private struct GeminiPart: Codable {
    let text: String?
    let inlineData: GeminiInlineData?
    let functionCall: GeminiFunctionCall?
    let functionResponse: GeminiFunctionResponse?
    let thought: Bool?
    let thoughtSignature: String?

    init(text: String) {
        self.text = text
        inlineData = nil
        functionCall = nil
        functionResponse = nil
        thought = nil
        thoughtSignature = nil
    }

    init(inlineData: GeminiInlineData) {
        text = nil
        self.inlineData = inlineData
        functionCall = nil
        functionResponse = nil
        thought = nil
        thoughtSignature = nil
    }

    private init(functionCall: GeminiFunctionCall, thoughtSignature: String?) {
        text = nil
        inlineData = nil
        self.functionCall = functionCall
        functionResponse = nil
        thought = nil
        self.thoughtSignature = thoughtSignature
    }

    private init(functionResponse: GeminiFunctionResponse) {
        text = nil
        inlineData = nil
        functionCall = nil
        self.functionResponse = functionResponse
        thought = nil
        thoughtSignature = nil
    }

    static func functionCall(_ call: ToolCall) -> GeminiPart {
        GeminiPart(
            functionCall: GeminiFunctionCall(
                id: call.providerCallID,
                name: call.name,
                args: Self.argumentsObject(from: call.argumentsJSON)
            ),
            thoughtSignature: call.providerOpaqueSignature
        )
    }

    static func functionResponse(_ result: ToolResult, call: ToolCall?) -> GeminiPart {
        GeminiPart(
            functionResponse: GeminiFunctionResponse(
                id: call?.providerCallID,
                name: result.name,
                response: Self.responseObject(from: result.content)
            )
        )
    }

    var toolCall: ToolCall? {
        guard let functionCall, !functionCall.name.isEmpty else {
            return nil
        }
        let providerID = functionCall.id?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedProviderID = providerID?.isEmpty == false ? providerID : nil
        return ToolCall(
            id: normalizedProviderID ?? "gemini_call_\(UUID().uuidString)",
            name: functionCall.name,
            argumentsJSON: Self.jsonString(.object(functionCall.args ?? [:])),
            providerCallID: normalizedProviderID,
            providerOpaqueSignature: thoughtSignature
        )
    }

    private static func argumentsObject(from json: String) -> [String: JSONValue] {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)),
              case let .object(object) = value else {
            return [:]
        }
        return object
    }

    private static func responseObject(from json: String) -> [String: JSONValue] {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)) else {
            return ["output": .string(json)]
        }
        if case let .object(object) = value {
            return object
        }
        return ["output": value]
    }

    private static func jsonString(_ value: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value),
              let string = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return string
    }

    enum CodingKeys: String, CodingKey {
        case text
        case inlineData = "inline_data"
        case functionCall
        case functionResponse
        case thought
        case thoughtSignature
    }
}

private struct GeminiFunctionCall: Codable {
    let id: String?
    let name: String
    let args: [String: JSONValue]?
}

private struct GeminiFunctionResponse: Codable {
    let id: String?
    let name: String
    let response: [String: JSONValue]
}

private struct GeminiInlineData: Codable {
    let mimeType: String
    let data: String

    enum CodingKeys: String, CodingKey {
        case mimeType = "mime_type"
        case data
    }
}

private struct GeminiTool: Encodable {
    let googleSearch: GeminiEmptyObject?
    let googleSearchCamelCase: GeminiEmptyObject?
    let googleSearchRetrieval: GeminiEmptyObject?
    let googleSearchRetrievalCamelCase: GeminiEmptyObject?
    let functionDeclarations: [GeminiFunctionDeclaration]?

    init?(strategy: NativeWebSearchStrategy) {
        googleSearch = strategy == .geminiGoogleSearch ? GeminiEmptyObject() : nil
        googleSearchCamelCase = strategy == .geminiGoogleSearchCamelCase ? GeminiEmptyObject() : nil
        googleSearchRetrieval = strategy == .geminiGoogleSearchRetrieval ? GeminiEmptyObject() : nil
        googleSearchRetrievalCamelCase = strategy == .geminiGoogleSearchRetrievalCamelCase
            ? GeminiEmptyObject()
            : nil
        functionDeclarations = nil

        guard googleSearch != nil
                || googleSearchCamelCase != nil
                || googleSearchRetrieval != nil
                || googleSearchRetrievalCamelCase != nil else {
            return nil
        }
    }

    init(functionDefinitions: [ToolDefinition]) {
        googleSearch = nil
        googleSearchCamelCase = nil
        googleSearchRetrieval = nil
        googleSearchRetrievalCamelCase = nil
        functionDeclarations = functionDefinitions.map(GeminiFunctionDeclaration.init)
    }

    enum CodingKeys: String, CodingKey {
        case googleSearch = "google_search"
        case googleSearchCamelCase = "googleSearch"
        case googleSearchRetrieval = "google_search_retrieval"
        case googleSearchRetrievalCamelCase = "googleSearchRetrieval"
        case functionDeclarations = "function_declarations"
    }
}

private struct GeminiFunctionDeclaration: Encodable {
    let name: String
    let description: String
    let parameters: [String: JSONValue]?

    init(_ definition: ToolDefinition) {
        name = definition.name
        description = definition.description
        // Gemini 不收空的 properties（OBJECT 类型要求非空）：没有参数的工具（load_browser_skill，第 75 条）不写 parameters。
        if case let .object(properties)? = definition.parameters["properties"], properties.isEmpty {
            parameters = nil
        } else {
            parameters = Self.sanitizedObject(definition.parameters)
        }
    }

    private static func sanitizedObject(_ object: [String: JSONValue]) -> [String: JSONValue] {
        object.reduce(into: [:]) { result, element in
            let (key, value) = element
            guard key != "additionalProperties" else {
                return
            }
            result[key] = sanitized(value)
        }
    }

    private static func sanitized(_ value: JSONValue) -> JSONValue {
        switch value {
        case let .object(object):
            return .object(sanitizedObject(object))
        case let .array(values):
            return .array(values.map(sanitized))
        default:
            return value
        }
    }
}

private struct GeminiEmptyObject: Codable {}

private struct GeminiResponse: Decodable {
    let candidates: [GeminiCandidate]
    let usageMetadata: GeminiUsageMetadata?

    var text: String {
        candidates
            .flatMap { $0.content.parts }
            .filter { $0.thought != true }
            .compactMap(\.text)
            .joined()
    }

    var reasoning: String {
        candidates
            .flatMap { $0.content.parts }
            .filter { $0.thought == true }
            .compactMap(\.text)
            .joined()
    }

    var toolCalls: [ToolCall] {
        candidates
            .flatMap { $0.content.parts }
            .compactMap(\.toolCall)
    }

    var imageDataURL: String? {
        candidates
            .flatMap { $0.content.parts }
            .compactMap(\.inlineData)
            .first { $0.mimeType.lowercased().hasPrefix("image/") && !$0.data.isEmpty }
            .map { "data:\($0.mimeType);base64,\($0.data)" }
    }
}

private struct GeminiCandidate: Decodable {
    let content: GeminiContent
    let finishReason: String?
}

private final class GeminiStreamDiagnostics: @unchecked Sendable {
    struct Snapshot {
        let totalFrames: Int
        let decodedFrames: Int
        let failedFrames: Int
        let eventNames: String
        let topLevelKeys: String
        let partTypes: String
        let finishReasons: String
    }

    private let lock = NSLock()
    private var totalFrames = 0
    private var decodedFrames = 0
    private var failedFrames = 0
    private var eventNames = Set<String>()
    private var topLevelKeys = Set<String>()
    private var partTypes = Set<String>()
    private var finishReasons = Set<String>()

    func recordFrame(eventName: String, data: Data) {
        guard DevelopmentDiagnostics.enabled(.network) else { return }
        let keys = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?.keys ?? Dictionary<String, Any>().keys
        lock.lock()
        totalFrames += 1
        if !eventName.isEmpty, eventNames.count < 64 {
            eventNames.insert(String(eventName.prefix(128)))
        }
        topLevelKeys.formUnion(keys.prefix(max(0, 64 - topLevelKeys.count)).map { String($0.prefix(128)) })
        lock.unlock()
    }

    func recordDecoded(_ response: GeminiResponse) {
        guard DevelopmentDiagnostics.enabled(.network) else { return }
        let types = response.candidates.flatMap { candidate in
            candidate.content.parts.map { part -> String in
                if part.functionCall != nil { return "functionCall" }
                if part.functionResponse != nil { return "functionResponse" }
                if part.inlineData != nil { return "inlineData" }
                if part.thought == true { return "thought" }
                if part.text != nil { return "text" }
                return "unknown"
            }
        }
        let reasons = response.candidates.compactMap(\.finishReason)
        lock.lock()
        decodedFrames += 1
        partTypes.formUnion(types.prefix(max(0, 64 - partTypes.count)))
        finishReasons.formUnion(reasons.prefix(max(0, 64 - finishReasons.count)).map { String($0.prefix(128)) })
        lock.unlock()
    }

    func recordDecodeFailure() {
        guard DevelopmentDiagnostics.enabled(.network) else { return }
        lock.lock()
        failedFrames += 1
        lock.unlock()
    }

    var snapshot: Snapshot {
        lock.lock()
        defer { lock.unlock() }
        return Snapshot(
            totalFrames: totalFrames,
            decodedFrames: decodedFrames,
            failedFrames: failedFrames,
            eventNames: eventNames.sorted().joined(separator: ","),
            topLevelKeys: topLevelKeys.sorted().joined(separator: ","),
            partTypes: partTypes.sorted().joined(separator: ","),
            finishReasons: finishReasons.sorted().joined(separator: ",")
        )
    }
}

private struct GeminiUsageMetadata: Decodable {
    let totalTokenCount: Int?
    let promptTokenCount: Int?
    let candidatesTokenCount: Int?
    let thoughtsTokenCount: Int?
    let cachedContentTokenCount: Int?

    var clientUsage: ClientTokenUsage {
        ClientTokenUsage(
            inputTokenCount: promptTokenCount,
            outputTokenCount: outputTokenCount,
            reasoningTokenCount: thoughtsTokenCount,
            totalTokenCount: totalTokenCount,
            cachedInputTokenCount: cachedContentTokenCount
        )
    }

    var outputTokenCount: Int? {
        guard candidatesTokenCount != nil || thoughtsTokenCount != nil else {
            return nil
        }
        return (candidatesTokenCount ?? 0) + (thoughtsTokenCount ?? 0)
    }
}
