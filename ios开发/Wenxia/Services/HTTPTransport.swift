import Foundation

/// 第 146 条（11-02 用户撤回同意"可以全都停下"）：发给服务商的请求都从这里出去（流式的在 `HTTPTransport.readServerSentEvents` 里同样先查）。
/// 没同意或撤回了同意就不发，当取消处理；撤回那一刻正在跑的由 `ChatStore.stopAllRequestsForPrivacyWithdrawal` 取消。
enum ProviderNetwork {
    static func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try ensureConsent()
        return try await URLSession.shared.data(for: request)
    }

    static func ensureConsent() throws {
        guard PrivacyConsent.isGranted else { throw APIError.cancelled }
    }
}

struct HTTPTransport: Sendable {
    /// 第 179 条（11-12 用户选"再放宽到 3 分钟"）：流式请求多久收不到任何东西算超时。系统默认 60 秒，
    /// 想得久、又不往回发思考过程的模型会被当成超时；放宽到 3 分钟。
    static let streamIdleTimeout: TimeInterval = 180
    /// 超时那句话说清楚是服务商没回，别让人以为是网不好或切了后台。
    static let streamIdleTimeoutMessage = "服务商 3 分钟没发来任何内容，超时了。"

    func makeOpenAIRequest(configuration: APIConfiguration, apiKey: String, path: String) throws -> URLRequest {
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw APIError.missingAPIKey
        }

        guard let url = endpointURL(baseURL: configuration.baseURL, path: path) else {
            throw APIError.invalidBaseURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return request
    }

    func validate(_ response: URLResponse, data: Data) throws {
        guard let httpResponse = response as? HTTPURLResponse else {
            throw APIError.invalidResponse
        }

        guard (200..<300).contains(httpResponse.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw APIError.httpStatus(httpResponse.statusCode, body)
        }
    }

    func readServerSentEvents(
        request: URLRequest,
        handler: @escaping @Sendable (_ eventName: String, _ data: Data) throws -> Void
    ) async throws {
        try ProviderNetwork.ensureConsent()
        var request = request
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        request.timeoutInterval = Self.streamIdleTimeout

        let delegate = ServerSentEventsDelegate(handler: handler)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = Self.streamIdleTimeout
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        let task = session.dataTask(with: request)

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.start(continuation: continuation, task: task, session: session)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    private static func serverSentEventFieldValue(_ value: String) -> String {
        if value.first == " " {
            return String(value.dropFirst())
        }
        return value
    }

    private func endpointURL(baseURL: String, path: String) -> URL? {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }

        let base = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if base.hasSuffix(path) {
            return URL(string: base)
        }

        if path == APIProtocolMode.chatCompletions.path,
           let suffix = NativeWebSearchCatalog
            .entry(baseURL: base, protocolMode: .chatCompletions)?
            .endpointPathSuffix {
            if base.hasSuffix(suffix) {
                return URL(string: base)
            }
            return URL(string: base + suffix)
        }

        if base.hasSuffix("/v1") {
            switch path {
            case APIProtocolMode.responses.path:
                return URL(string: base + "/responses")
            case APIProtocolMode.chatCompletions.path:
                return URL(string: base + "/chat/completions")
            case APIProtocolMode.imageGenerations.path:
                return URL(string: base + "/images/generations")
            default:
                return URL(string: base + path)
            }
        }

        return URL(string: base + path)
    }
}

private final class ServerSentEventsDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    typealias EventHandler = @Sendable (_ eventName: String, _ data: Data) throws -> Void

    private let handler: EventHandler
    private var continuation: CheckedContinuation<Void, Error>?
    private var task: URLSessionDataTask?
    private var session: URLSession?
    private var statusCode: Int?
    private var errorData = Data()
    private var pendingLineData = Data()
    private var lastByteWasCarriageReturn = false
    private var eventName = ""
    private var dataLines: [String] = []
    private var isCompleted = false

    init(handler: @escaping EventHandler) {
        self.handler = handler
    }

    func start(
        continuation: CheckedContinuation<Void, Error>,
        task: URLSessionDataTask,
        session: URLSession
    ) {
        self.continuation = continuation
        self.task = task
        self.session = session
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let httpResponse = response as? HTTPURLResponse else {
            complete(with: APIError.invalidResponse)
            completionHandler(.cancel)
            return
        }

        statusCode = httpResponse.statusCode
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        if let statusCode, !(200..<300).contains(statusCode) {
            errorData.append(data)
            return
        }

        do {
            try parse(data)
        } catch {
            complete(with: error)
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard !isCompleted else {
            return
        }

        if let error {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain, nsError.code == URLError.cancelled.rawValue {
                complete(with: APIError.cancelled)
            } else if nsError.domain == NSURLErrorDomain, nsError.code == URLError.timedOut.rawValue {
                // 第 179 条：仍是 URLError.timedOut（重试、后台判断照旧），只把那句话换成说清楚的。
                complete(with: URLError(.timedOut, userInfo: [
                    NSLocalizedDescriptionKey: HTTPTransport.streamIdleTimeoutMessage,
                    NSUnderlyingErrorKey: error
                ]))
            } else {
                complete(with: error)
            }
            return
        }

        if let statusCode, !(200..<300).contains(statusCode) {
            let body = String(data: errorData, encoding: .utf8) ?? ""
            complete(with: APIError.httpStatus(statusCode, body))
            return
        }

        do {
            try flushPendingLine()
            try emitEvent()
            completeSuccessfully()
        } catch {
            complete(with: error)
        }
    }

    private func parse(_ data: Data) throws {
        for byte in data {
            if lastByteWasCarriageReturn {
                lastByteWasCarriageReturn = false
                if byte == 0x0A {
                    continue
                }
            }

            switch byte {
            case 0x0A:
                try flushPendingLine()
            case 0x0D:
                try flushPendingLine()
                lastByteWasCarriageReturn = true
            default:
                pendingLineData.append(byte)
            }
        }
    }

    private func flushPendingLine() throws {
        let lineData = pendingLineData
        pendingLineData.removeAll(keepingCapacity: true)
        try handleLine(decodeLine(lineData))
    }

    private func handleLine(_ rawLine: String) throws {
        let line = rawLine.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}"))
        if line.isEmpty {
            try emitEvent()
            return
        }

        if line.hasPrefix(":") {
            return
        }

        if line.hasPrefix("event:") {
            eventName = Self.serverSentEventFieldValue(String(line.dropFirst(6))).trimmingCharacters(in: .whitespaces)
        } else if line.hasPrefix("data:") {
            dataLines.append(Self.serverSentEventFieldValue(String(line.dropFirst(5))))
        } else if line.hasPrefix("{") || line.hasPrefix("[") {
            if let data = line.data(using: .utf8) {
                try handler(eventName, data)
            }
        }
    }

    private func emitEvent() throws {
        let payload = dataLines.joined(separator: "\n")
        if !payload.isEmpty, let data = payload.data(using: .utf8) {
            try handler(eventName, data)
        }
        eventName = ""
        dataLines = []
    }

    private func decodeLine(_ lineData: Data) -> String {
        String(decoding: lineData, as: UTF8.self)
    }

    private func completeSuccessfully() {
        guard !isCompleted else {
            return
        }

        isCompleted = true
        let continuation = continuation
        self.continuation = nil
        cleanup()
        continuation?.resume(returning: ())
    }

    private func complete(with error: Error) {
        guard !isCompleted else {
            return
        }

        isCompleted = true
        let continuation = continuation
        self.continuation = nil
        cleanup()
        continuation?.resume(throwing: error)
    }

    private func cleanup() {
        task = nil
        session?.finishTasksAndInvalidate()
        session = nil
    }

    private static func serverSentEventFieldValue(_ value: String) -> String {
        if value.first == " " {
            return String(value.dropFirst())
        }
        return value
    }
}
