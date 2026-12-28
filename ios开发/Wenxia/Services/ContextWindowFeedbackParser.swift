import Foundation

// MARK: - Context window feedback parser

enum ContextWindowFeedbackParser {
    private static let contextKeys: Set<String> = [
        "contextlength",
        "contextlen",
        "maxcontextlength",
        "maxcontextlen",
        "maxcontexttokens",
        "maxcontextwindow",
        "modelcontextlength",
        "modelcontextwindow",
        "contextwindowtokens",
        "contextwindow",
        "contextsize",
        "contextlimit",
        "maxcontextlimit",
        "tokenlimit",
        "maxtokenlimit",
        "inputtokenlimit",
        "inputtokens",
        "inputlimit",
        "maxinputtokens",
        "maxinputtokenlimit",
        "maxinputlimit",
        "maxinputcontext",
        "inputcontextlength",
        "prompttokenlimit",
        "prompttokens",
        "promptlimit",
        "maxprompttokens",
        "maxprompttokenlimit",
        "modelmaxlength",
        "maxmodellen",
        "maxsequencelength",
        "maxseqlen",
        "maxpositionembeddings"
    ]

    static func contextWindowTokens(from error: Error) -> Int? {
        guard let apiError = error as? APIError else {
            return nil
        }

        switch apiError {
        case let .httpStatus(_, body):
            return contextWindowTokens(from: body)
        case let .providerError(error):
            return contextWindowTokens(from: error.details)
        case .missingAPIKey, .invalidBaseURL, .invalidResponse, .emptyResponse, .cancelled, .unsupportedFeature:
            return nil
        }
    }

    private static func contextWindowTokens(from body: String) -> Int? {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }

        if let data = trimmed.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data),
           let structured = structuredContextWindowTokens(in: object) {
            return structured
        }

        return textContextWindowTokens(in: trimmed)
    }

    private static func structuredContextWindowTokens(in object: Any) -> Int? {
        if let dictionary = object as? [String: Any] {
            for (key, value) in dictionary {
                if contextKeys.contains(normalizedKey(key)),
                   let tokens = tokenLimitValue(from: value) {
                    return tokens
                }
            }

            for value in dictionary.values {
                if let tokens = structuredContextWindowTokens(in: value) {
                    return tokens
                }
            }
        } else if let array = object as? [Any] {
            for value in array {
                if let tokens = structuredContextWindowTokens(in: value) {
                    return tokens
                }
            }
        }

        return nil
    }

    private static func textContextWindowTokens(in text: String) -> Int? {
        let patterns = [
            #"(?i)\bmaximum\s+context\s+(?:length|window|tokens?)\s*(?:is|of|:)?\s*(\d[\d,_]*(?:\.\d+)?)\s*(k|m|million)?\s*tokens?\b"#,
            #"(?i)\bmodel(?:'s)?\s+context\s+(?:length|window)\s*(?:is|of|:)?\s*(\d[\d,_]*(?:\.\d+)?)\s*(k|m|million)?\s*tokens?\b"#,
            #"(?i)\b(?:context|ctx)\s+(?:length|window|limit)\s*(?:is|of|:)?\s*(\d[\d,_]*(?:\.\d+)?)\s*(k|m|million)?\s*tokens?\b"#,
            #"(?i)\b(?:input|prompt)\s+token\s+limit\s*(?:is|of|:)?\s*(\d[\d,_]*(?:\.\d+)?)\s*(k|m|million)?\b"#,
            #"(?i)\bmax(?:imum)?\s+(?:input|prompt)\s+tokens?\s*(?:is|of|:)?\s*(\d[\d,_]*(?:\.\d+)?)\s*(k|m|million)?\b"#,
            #"(?i)\brange\s+of\s+(?:input|prompt|context|token|tokens)\s+(?:length|tokens?|count)\s+should\s+be\s+\[\s*\d[\d,_]*(?:\.\d+)?\s*,\s*(\d[\d,_]*(?:\.\d+)?)\s*(k|m|million)?\s*\]"#,
            #"(?i)\b(?:input|prompt|context|token|tokens)\s+(?:length|tokens?|count)\s+(?:range|should\s+be)\s+\[\s*\d[\d,_]*(?:\.\d+)?\s*,\s*(\d[\d,_]*(?:\.\d+)?)\s*(k|m|million)?\s*\]"#,
            #"(?i)\b\d[\d,_]*(?:\.\d+)?\s*(?:tokens?|input|prompt|context)?\s*(?:>|greater\s+than|larger\s+than|exceeds?)\s*(\d[\d,_]*(?:\.\d+)?)\s*(k|m|million)?\s*(?:maximum|max|limit|allowed|supported)\b"#,
            #"(?i)\b(?:token|tokens|prompt|input|context)\s+(?:count\s+)?(?:exceeds?|exceeded|larger\s+than|greater\s+than)\s+(?:the\s+)?(?:maximum|max|limit|allowed|supported)(?:\s+(?:of|is|:))?\s*(\d[\d,_]*(?:\.\d+)?)\s*(k|m|million)?\b"#,
            #"(?i)\b(?:maximum|max|limit|allowed|supported)\s+(?:token|tokens|prompt|input|context)(?:\s+(?:count|length|window|limit))?\s*(?:is|of|:)?\s*(\d[\d,_]*(?:\.\d+)?)\s*(k|m|million)?\b"#,
            #"(?i)\b(?:context_length|context_len|context-window|context_size|context_limit|max_context_length|max_context_len|max_context_tokens|max-context-tokens|max_context_window|input_token_limit|max_input_tokens|max_prompt_tokens|prompt_token_limit|model_max_length|max_model_len)\D{0,30}(\d[\d,_]*(?:\.\d+)?)\s*(k|m|million)?\b"#
        ]

        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else {
                continue
            }

            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            guard let match = regex.firstMatch(in: text, range: range),
                  match.numberOfRanges > 1,
                  let valueRange = Range(match.range(at: 1), in: text) else {
                continue
            }

            let unit: String?
            if match.numberOfRanges > 2,
               let unitRange = Range(match.range(at: 2), in: text) {
                unit = String(text[unitRange])
            } else {
                unit = nil
            }

            if let tokens = tokenLimitValue(from: String(text[valueRange]), unit: unit) {
                return tokens
            }
        }

        return nil
    }

    private static func tokenLimitValue(from value: Any?) -> Int? {
        switch value {
        case let value as Int:
            return validTokenLimit(value)
        case let value as Double:
            return validTokenLimit(Int(value))
        case let value as NSNumber:
            return validTokenLimit(value.intValue)
        case let value as String:
            return tokenLimitValue(from: value, unit: nil)
        default:
            return nil
        }
    }

    private static func tokenLimitValue(from rawValue: String, unit rawUnit: String?) -> Int? {
        let valueText = rawValue
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "_", with: "")
        guard let value = Double(valueText) else {
            return nil
        }

        var multiplier = 1.0
        switch rawUnit?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "k":
            multiplier = 1_000
        case "m", "million":
            multiplier = 1_000_000
        default:
            break
        }

        return validTokenLimit(Int(value * multiplier))
    }

    private static func validTokenLimit(_ tokens: Int) -> Int? {
        guard tokens >= APIConfiguration.minimumManualContextWindowTokens,
              tokens <= APIConfiguration.maximumManualContextWindowTokens else {
            return nil
        }
        return tokens
    }

    private static func normalizedKey(_ key: String) -> String {
        key
            .lowercased()
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: " ", with: "")
    }
}

// MARK: - Output token limit feedback

/// 第 112 条：服务商嫌"最大输出长度"太大时，报错里给的数。
enum OutputTokenLimitFeedback: Equatable, Sendable {
    /// 这个模型最多能输出这么多：记进模型信息，以后按它发。
    case modelLimit(Int)
    /// 这次输入加输出超了上下文，还剩这么多能输出：只这一次用，不记。
    case remaining(Int)

    var tokens: Int {
        switch self {
        case let .modelLimit(tokens), let .remaining(tokens):
            return tokens
        }
    }
}

enum OutputTokenLimitFeedbackParser {
    /// 剩下的不到这么多就不重发，交给"请求太大"那条路（第 79 条，压缩一次）。
    static let minimumUsefulRemainingTokens = 1_024

    private static let field = #"(?:max_tokens|max_completion_tokens|max_output_tokens|maxoutputtokens|max_new_tokens)"#
    private static let number = #"(\d[\d,]*)"#

    /// 只认能明确读出数的说法：Anthropic "max_tokens: 64000 > 32000, which is the maximum allowed"、
    /// OpenAI "supports at most 128000 completion tokens"、DeepSeek / 百炼 "range of max_tokens is [1, 8192]" 这类。
    private static let modelLimitPatterns = [
        #"(?i)\bmax_tokens\W{0,3}\s*:?\s*\d[\d,]*\s*>\s*"# + number + #"\s*,?\s*which\s+is\s+the\s+maximum"#,
        #"(?i)supports\s+at\s+most\s+"# + number + #"\s+completion\s+tokens"#,
        #"(?i)"# + field + #"[^\[\n]{0,80}?\[\s*\d[\d,]*\s*,\s*"# + number + #"\s*\]"#,
        #"(?i)"# + field + #"[^\n]{0,80}?(?:less\s+than\s+or\s+equal\s+to|<=|at\s+most|must\s+not\s+exceed|cannot\s+exceed|no\s+(?:more|greater|larger)\s+than|maximum\s+(?:value\s+)?(?:is|of))\s*:?\s*"# + number,
        #"(?i)"# + field + #"[^\n]{0,40}?(?:不能超过|不超过|不得超过|最大为|最大值为|最大值是|上限为|上限是|应小于等于|需小于等于)\s*"# + number
    ]

    /// Anthropic 老模型、部分兼容接口："input length and `max_tokens` exceed context limit: 150000 + 64000 > 200000"。
    private static let remainingPattern =
        #"(?i)input\s+length\s+and\s+\W{0,3}max_tokens\W{0,3}\s+exceed\s+context\s+limit\s*:\s*"# + number
        + #"\s*\+\s*\d[\d,]*\s*>\s*"# + number

    static func feedback(from error: Error) -> OutputTokenLimitFeedback? {
        guard let body = (error as? APIError)?.parameterRejectionBody else {
            return nil
        }
        return feedback(in: body)
    }

    static func feedback(in body: String) -> OutputTokenLimitFeedback? {
        if let values = captures(remainingPattern, in: body, groups: 2),
           let input = values.first, let context = values.last {
            let remaining = context - input
            return remaining >= minimumUsefulRemainingTokens ? .remaining(remaining) : nil
        }
        for pattern in modelLimitPatterns {
            if let value = captures(pattern, in: body, groups: 1)?.first, value > 0 {
                return .modelLimit(value)
            }
        }
        return nil
    }

    /// 要不要按报错里的数重发：这次实际发出去的比它大才算（没发、或者已经不大于它，就不是这个问题）。
    static func retryFeedback(for error: Error, sent: Int?) -> OutputTokenLimitFeedback? {
        guard let sent,
              let feedback = feedback(from: error),
              feedback.tokens < sent else {
            return nil
        }
        return feedback
    }

    private static func captures(_ pattern: String, in text: String, groups: Int) -> [Int]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)),
              match.numberOfRanges > groups else {
            return nil
        }
        var values: [Int] = []
        for index in 1...groups {
            guard let range = Range(match.range(at: index), in: text),
                  let value = Int(text[range].replacingOccurrences(of: ",", with: "")),
                  value <= 100_000_000 else {
                return nil
            }
            values.append(value)
        }
        return values
    }
}
