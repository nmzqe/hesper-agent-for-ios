import Foundation

enum ProviderAPIErrorCategory: String, Sendable {
    case invalidRequest
    case authentication
    case permissionDenied
    case notFound
    case requestTimeout
    case rateLimited
    case quotaOrBilling
    case contentRejected
    case serviceUnavailable
    case unknown
}

struct ProviderAPIError: Sendable {
    var provider: String
    var code: String
    var category: ProviderAPIErrorCategory
    var details: String
}

enum APIError: LocalizedError, Sendable {
    case missingAPIKey
    case invalidBaseURL
    case invalidResponse
    case httpStatus(Int, String)
    case providerError(ProviderAPIError)
    case emptyResponse
    case cancelled
    case unsupportedFeature(String)

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "请先在设置里填写 API Key。"
        case .invalidBaseURL:
            return "Base URL 无效。"
        case .invalidResponse:
            return "服务返回了无法识别的响应。"
        case let .httpStatus(code, _):
            return Self.userFacingHTTPMessage(for: code)
        case let .providerError(error):
            return Self.userFacingProviderMessage(for: error)
        case .emptyResponse:
            return "服务没有返回可显示的文本。"
        case .cancelled:
            return "请求已取消。"
        case let .unsupportedFeature(message):
            return message
        }
    }

    var errorDetails: String? {
        switch self {
        case let .httpStatus(code, body):
            let responseBody = body.isEmpty ? "服务端未返回错误正文。" : body
            return "HTTP \(code)\n\n\(responseBody)"
        case let .providerError(error):
            let provider = Self.singleLine(error.provider, fallback: "服务商")
            let code = Self.singleLine(error.code, fallback: "未知")
            let details = error.details.trimmingCharacters(in: .whitespacesAndNewlines)
            let responseBody = details.isEmpty ? "服务商未返回可读取的错误正文。" : details
            return "\(provider) 错误码：\(code)\n\n\(responseBody)"
        case .missingAPIKey, .invalidBaseURL, .invalidResponse, .emptyResponse, .cancelled, .unsupportedFeature:
            return nil
        }
    }

    var parameterRejectionBody: String? {
        switch self {
        case let .httpStatus(code, body) where code == 400 || code == 500:
            return body
        case let .providerError(error) where error.category == .invalidRequest:
            return error.details
        case .missingAPIKey, .invalidBaseURL, .invalidResponse, .httpStatus,
             .providerError, .emptyResponse, .cancelled, .unsupportedFeature:
            return nil
        }
    }

    static func sanitizedUserFacingDescription(_ description: String) -> String {
        if let markerRange = description.range(of: "HTTP ", options: .caseInsensitive) {
            let suffix = description[markerRange.upperBound...]
            let digits = suffix.prefix(3)
            if digits.count == 3, digits.allSatisfy(\.isNumber), let code = Int(digits) {
                return userFacingHTTPMessage(for: code)
            }
        }

        let lowercased = description.lowercased()
        if lowercased.contains("<!doctype html") || lowercased.contains("<html") {
            return "服务端返回了异常网页，请稍后重试。"
        }

        return description
    }

    private static func userFacingHTTPMessage(for code: Int) -> String {
        let explanation: String
        switch code {
        case 300..<400:
            explanation = "服务端返回了未完成的重定向，请检查 Base URL 或中转站配置。"
        case 400:
            explanation = "服务商认为请求格式或参数有误，请检查模型、协议设置，或在详情中查看原始原因。"
        case 401:
            explanation = "API Key 无效、已过期，或没有通过服务商认证。"
        case 402:
            explanation = "服务商要求付费或账号余额、调用额度不足，请检查账户计费状态。"
        case 403:
            explanation = "当前 API Key 没有访问这个模型或接口的权限。"
        case 404:
            explanation = "没有找到对应的接口或模型，请检查服务地址和模型名称。"
        case 405:
            explanation = "接口不接受当前请求方法，通常是 Base URL 或请求格式不匹配。"
        case 406:
            explanation = "服务商无法按当前要求返回响应，可能是请求格式或流式设置不兼容。"
        case 407:
            explanation = "代理服务器要求认证，请检查中转站或网络代理配置。"
        case 408:
            explanation = "服务器等待请求超时，请稍后重试。"
        case 409:
            explanation = "请求状态发生冲突，稍后重试通常可以恢复。"
        case 410:
            explanation = "这个接口或模型已被服务商移除，请更新服务地址或模型名称。"
        case 412:
            explanation = "请求的前置条件不满足，请检查接口版本和相关配置。"
        case 413:
            explanation = "请求内容过大，可能是上下文或附件超过服务限制。"
        case 414:
            explanation = "请求地址过长，请检查 Base URL 是否包含了不应放入地址的参数。"
        case 415:
            explanation = "服务商不支持当前请求内容类型，通常是协议或附件格式不匹配。"
        case 421:
            explanation = "请求被发送到了不匹配的服务器，请检查域名、中转站或路由配置。"
        case 422:
            explanation = "服务商理解了请求格式，但无法处理其中的内容或参数；请查看详情。"
        case 423:
            explanation = "目标资源暂时被锁定，请稍后重试。"
        case 424:
            explanation = "服务商依赖的上游步骤失败，通常不是当前消息内容造成的。"
        case 425:
            explanation = "服务商认为请求发送得过早，请稍后重试。"
        case 426:
            explanation = "接口要求升级协议或版本，请检查 Base URL 和请求格式。"
        case 428:
            explanation = "接口要求额外的前置条件，请检查服务商文档或中转站配置。"
        case 429:
            explanation = "服务商正在限流，通常不是你这条消息写错了；请稍后重试。若持续出现，可能达到账号的并发或调用额度。"
        case 431:
            explanation = "请求头过大，请检查代理配置或过长的认证信息。"
        case 451:
            explanation = "服务商因地区、合规或法律限制拒绝提供该资源。"
        case 499:
            explanation = "请求在服务端完成前被客户端或中转站关闭；网络中断或取消操作都可能导致此状态。"
        case 500:
            explanation = "服务商内部发生错误，通常不是你的操作造成的。"
        case 501:
            explanation = "服务商尚未实现当前接口或功能，请检查请求格式是否匹配。"
        case 502:
            explanation = "中转站或官方上游网关异常，请稍后重试。"
        case 503:
            explanation = "模型服务暂时不可用，可能正在维护或负载过高。"
        case 504:
            explanation = "中转站等待官方上游响应超时，请稍后重试。"
        case 505:
            explanation = "服务端不支持当前 HTTP 版本，通常是网关或代理配置问题。"
        case 507:
            explanation = "服务端存储空间不足，通常不是你的操作造成的。"
        case 508:
            explanation = "服务端检测到循环调用，通常是网关或代理路由配置问题。"
        case 509:
            explanation = "服务端带宽或流量额度已用尽，请稍后重试或检查服务商额度。"
        case 520...528:
            explanation = "中转站或上游服务返回了异常状态，通常不是你的操作造成的；请稍后重试。"
        case 529:
            explanation = "模型服务当前过载，通常不是你的操作造成的；请稍后重试。"
        case 530:
            explanation = "上游服务或网关配置异常，请稍后重试或联系服务商。"
        case 400..<500:
            explanation = "服务商拒绝了当前请求；具体原因请查看错误详情。"
        case 500..<600:
            explanation = "服务商或上游网关发生错误，通常不是你的操作造成的；请稍后重试。"
        default:
            explanation = "服务端返回了错误，请稍后重试。"
        }

        return "HTTP \(code)\n\(explanation)"
    }

    private static func userFacingProviderMessage(for error: ProviderAPIError) -> String {
        let explanation: String
        switch error.category {
        case .invalidRequest:
            explanation = "服务商认为请求格式或参数有误，请检查模型、协议设置，或查看错误详情。"
        case .authentication:
            explanation = "API Key、签名或认证信息没有通过服务商校验。"
        case .permissionDenied:
            explanation = "当前账号或 API Key 没有访问这个模型或接口的权限。"
        case .notFound:
            explanation = "服务商没有找到对应的接口、模型或任务。"
        case .requestTimeout:
            explanation = "服务商处理请求超时，请稍后重试。"
        case .rateLimited:
            explanation = "服务商正在限流，通常不是你这条消息写错了；请稍后重试。若持续出现，可能达到账号的并发或调用额度。"
        case .quotaOrBilling:
            explanation = "服务商提示账号余额或调用额度不足，请检查账户计费状态。"
        case .contentRejected:
            explanation = "请求被服务商的内容安全规则拒绝；这不是 App 伪造的参数错误，具体原因请查看详情。"
        case .serviceUnavailable:
            explanation = "服务商内部异常、过载或暂时不可用，通常不是你的操作造成的；请稍后重试。"
        case .unknown:
            explanation = "服务商返回了未识别的业务错误；App 没有把它冒充成 HTTP 或参数错误，请查看详情。"
        }

        let provider = singleLine(error.provider, fallback: "服务商")
        let code = singleLine(error.code, fallback: "未知")
        return "\(provider) 错误码 \(code)\n\(explanation)"
    }

    private static func singleLine(
        _ value: String,
        fallback: String,
        limit: Int = 120
    ) -> String {
        let normalized = value
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else {
            return fallback
        }
        guard normalized.count > limit else {
            return normalized
        }
        return String(normalized.prefix(limit)) + "…"
    }
}

/// 自动重试时"正在重试 x/n"下面那行小字和点 ⓘ 看的原始报错（第 164 条）。
struct RetryErrorNote: Equatable, Sendable {
    /// 一行：`error code: 502 Bad Gateway · 返回里的那句话`。
    var line: String
    /// 原始报错：响应正文、服务商的原文或系统给的说明。
    var details: String
}

extension APIError {
    /// 第 164 条（11-03 用户："就直接一行 error code：xxx 然后后面跟一句返回的报错 比如error code502 badgateway啥的"，
    /// 原来 10-22 定的只给代码）：HTTP 给状态码和标准英文名，网络错误给系统错误码（如 -1001 超时），服务商错误给它自己的代码；
    /// 后面跟返回里的那句话——JSON 取 message，网页取标题，别的压成一行，和前面一样就不写。
    static func retryNote(for error: Error) -> RetryErrorNote {
        let code: String
        let raw: String
        var reason = ""
        if let apiError = error as? APIError {
            switch apiError {
            case let .httpStatus(status, body):
                reason = httpReasonPhrases[status] ?? ""
                code = reason.isEmpty ? "\(status)" : "\(status) \(reason)"
                raw = body
            case let .providerError(providerError):
                let own = providerError.code.trimmingCharacters(in: .whitespacesAndNewlines)
                code = own.isEmpty ? providerError.category.rawValue : own
                raw = providerError.details
            case .missingAPIKey: code = "missingAPIKey"; raw = apiError.errorDescription ?? ""
            case .invalidBaseURL: code = "invalidBaseURL"; raw = apiError.errorDescription ?? ""
            case .invalidResponse: code = "invalidResponse"; raw = apiError.errorDescription ?? ""
            case .emptyResponse: code = "emptyResponse"; raw = apiError.errorDescription ?? ""
            case .cancelled: code = "cancelled"; raw = apiError.errorDescription ?? ""
            case .unsupportedFeature: code = "unsupportedFeature"; raw = apiError.errorDescription ?? ""
            }
        } else if let urlError = error as? URLError {
            code = "\(urlError.code.rawValue)"
            raw = urlError.localizedDescription
        } else {
            code = "\((error as NSError).code)"
            raw = error.localizedDescription
        }

        var line = "error code: \(code)"
        let sentence = responseSentence(raw)
        if !sentence.isEmpty, ![code, reason].contains(where: { sentence.caseInsensitiveCompare($0) == .orderedSame }) {
            line += " · " + sentence
        }
        let trimmedRaw = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // 正文可能是一整张网页，界面只要看得清，留前 2 万字。
        let details = trimmedRaw.isEmpty ? "服务端未返回错误正文。" : String(trimmedRaw.prefix(20_000))
        return RetryErrorNote(line: line, details: "error code: \(code)\n\n\(details)")
    }

    /// 返回里的那句话：JSON 里的 message（或 msg、detail…），网页的标题，别的整段压成一行。
    private static func responseSentence(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        var sentence = text
        if text.first == "{" || text.first == "[",
           let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) {
            sentence = jsonMessage(object) ?? text
        } else if text.range(of: "<html", options: .caseInsensitive) != nil
                    || text.range(of: "<!doctype", options: .caseInsensitive) != nil {
            sentence = text.range(of: #"(?is)<title[^>]*>(.*?)</title>"#, options: .regularExpression)
                .map { String(text[$0]).replacingOccurrences(of: #"(?is)</?title[^>]*>"#, with: "", options: .regularExpression) } ?? ""
        }
        return singleLine(sentence, fallback: "", limit: 300)
    }

    private static func jsonMessage(_ value: Any) -> String? {
        if let text = value as? String {
            return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
        }
        if let object = value as? [String: Any] {
            for key in ["message", "msg", "detail", "error_description", "error_msg", "error", "errors"] {
                if let found = object[key].flatMap(jsonMessage) { return found }
            }
        }
        if let array = value as? [Any] {
            return array.lazy.compactMap(jsonMessage).first
        }
        return nil
    }

    /// 标准状态码的英文名（RFC 9110 和常见扩展）；不在表里的只写数字。
    private static let httpReasonPhrases: [Int: String] = [
        400: "Bad Request", 401: "Unauthorized", 402: "Payment Required", 403: "Forbidden", 404: "Not Found",
        405: "Method Not Allowed", 406: "Not Acceptable", 407: "Proxy Authentication Required", 408: "Request Timeout",
        409: "Conflict", 410: "Gone", 411: "Length Required", 412: "Precondition Failed", 413: "Content Too Large",
        414: "URI Too Long", 415: "Unsupported Media Type", 416: "Range Not Satisfiable", 417: "Expectation Failed",
        421: "Misdirected Request", 422: "Unprocessable Content", 423: "Locked", 424: "Failed Dependency",
        425: "Too Early", 426: "Upgrade Required", 428: "Precondition Required", 429: "Too Many Requests",
        431: "Request Header Fields Too Large", 451: "Unavailable For Legal Reasons", 499: "Client Closed Request",
        500: "Internal Server Error", 501: "Not Implemented", 502: "Bad Gateway", 503: "Service Unavailable",
        504: "Gateway Timeout", 505: "HTTP Version Not Supported", 507: "Insufficient Storage", 508: "Loop Detected",
        511: "Network Authentication Required", 529: "Overloaded"
    ]
}

extension APIError {
    /// 流式失败后改成不流式再发一次的条件（原在 `ChatStore`，第 126 条压缩也流式后两边共用）：
    /// 空回复、回复看不懂，或者服务商明说不支持流式。别的错不重发。
    var allowsNonStreamingRetry: Bool {
        switch self {
        case .emptyResponse, .invalidResponse:
            return true
        case let .httpStatus(code, body):
            guard [400, 404, 405, 406, 415, 422, 500, 501].contains(code) else {
                return false
            }
            return Self.isExplicitStreamingIncompatibility(body)
        case let .providerError(error):
            guard error.category == .invalidRequest else {
                return false
            }
            return Self.isExplicitStreamingIncompatibility(error.details)
        case .missingAPIKey, .invalidBaseURL, .cancelled, .unsupportedFeature:
            return false
        }
    }

    private static func isExplicitStreamingIncompatibility(_ body: String) -> Bool {
        let patterns = [
            #"(?i)\b(?:stream|streaming|sse)\b.{0,64}\b(?:unsupported|not supported|does not support|not available|invalid|unknown|unrecognized|incompatible|disabled)\b"#,
            #"(?i)\b(?:unsupported|not supported|does not support|not available|invalid|unknown|unrecognized|incompatible|disabled)\b.{0,64}\b(?:stream|streaming|sse)\b"#,
            #"(?i)text/event-stream.{0,64}(?:unsupported|not supported|not available|invalid|incompatible)"#,
            #"(?i)(?:unsupported|not supported|not available|invalid|incompatible).{0,64}text/event-stream"#
        ]
        return patterns.contains { pattern in
            body.range(of: pattern, options: .regularExpression) != nil
        }
    }
}
