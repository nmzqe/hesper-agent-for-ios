import Foundation

/// 解析 API 返回的错误体，判断是哪些请求参数不被支持。
///
/// 原则：**只有能明确归因到具体参数名时才返回非空集合**。
/// key 错、URL 错、模型名错、额度/限流等错误一律返回空集（= 不判定），
/// 避免把「Key 填错」误判成「该模型不支持某参数」而永久禁用一个正常参数。
enum ParameterErrorParser {
    /// 返回错误体中可归因到的、不被支持的参数集合。空集表示无法归因（不判定）。
    static func rejectedParameters(in body: String, protocolMode: APIProtocolMode) -> Set<ModelParameter> {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        // 先做排除：命中 key/url/model/额度类错误 → 直接不判定。
        if matchesExclusion(trimmed) {
            return []
        }

        switch protocolMode {
        case .geminiGenerateContent, .geminiImageGeneration:
            return geminiRejected(in: trimmed)
        case .responses, .chatCompletions, .anthropicMessages, .dashScopeChat,
             .dashScopeMultimodalChat,
             .imageGenerations, .dashScopeQwenImage, .dashScopeImage:
            return openAIRejected(in: trimmed)
        }
    }

    // MARK: - 排除（非参数问题）

    private static let exclusionKeywords: [String] = [
        "api key", "api_key", "apikey", "invalid_api_key", "api_key_invalid",
        "authentication", "unauthorized", "permission", "permission_denied",
        "model_not_found", "does not exist", "no such model", "not_found",
        "insufficient_quota", "exceeded your current quota", "billing",
        "rate limit", "rate_limit", "too many requests",
        "invalid url", "invalid base url"
    ]

    private static func matchesExclusion(_ body: String) -> Bool {
        let lower = body.lowercased()
        // "unsupported parameter" / "unknown name" 这类是参数线索，不能因为含 not_found 等词被误排除；
        // 但若错误明显是 key/model/额度类，应优先排除。这里只在没有明确参数线索时才排除。
        let hasParameterSignal = lower.contains("unsupported parameter")
            || lower.contains("unsupported_parameter")
            || lower.contains("unknown name")
            || lower.contains("does not support")
            || lower.contains("is not supported")
            || lower.contains("unexpected keyword")
            || lower.contains("unrecognized request argument")
        if hasParameterSignal {
            return false
        }
        return exclusionKeywords.contains { lower.contains($0) }
    }

    // MARK: - OpenAI 系（Responses / Chat Completions）

    private static func openAIRejected(in body: String) -> Set<ModelParameter> {
        var result = Set<ModelParameter>()

        if let data = body.data(using: .utf8),
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let error = root["error"] as? [String: Any] {

            let code = (error["code"] as? String)?.lowercased()
            let message = (error["message"] as? String) ?? ""

            // unsupported_value 表示「参数支持，但值非法」→ 不视为不支持，换合法值即可。
            if code == "unsupported_value" {
                return []
            }

            // ① 最可靠：error.param
            if let param = error["param"] as? String,
               let mapped = mapName(param) {
                result.insert(mapped)
            }

            // ② code == unsupported_parameter，再从 message 提取参数名
            if code == "unsupported_parameter" || code == "unknown_parameter" {
                result.formUnion(namesFromMessage(message))
            }

            // ③ message 正则兜底
            if result.isEmpty {
                result.formUnion(namesFromMessage(message))
            }
        } else {
            // 非 JSON：直接对整个 body 做正则兜底
            result.formUnion(namesFromMessage(body))
        }

        return result
    }

    // MARK: - Gemini 系

    private static func geminiRejected(in body: String) -> Set<ModelParameter> {
        var result = Set<ModelParameter>()

        if let data = body.data(using: .utf8),
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let error = root["error"] as? [String: Any] {

            // details[].fieldViolations[].description
            if let details = error["details"] as? [[String: Any]] {
                for detail in details {
                    if let violations = detail["fieldViolations"] as? [[String: Any]] {
                        for violation in violations {
                            let description = (violation["description"] as? String) ?? ""
                            let field = (violation["field"] as? String) ?? ""
                            result.formUnion(namesFromGemini(description))
                            result.formUnion(namesFromGemini(field))
                        }
                    }
                }
            }

            // 兜底：error.message
            if result.isEmpty {
                let message = (error["message"] as? String) ?? ""
                result.formUnion(namesFromGemini(message))
            }
        } else {
            result.formUnion(namesFromGemini(body))
        }

        return result
    }

    // MARK: - 名称提取

    /// 从 OpenAI 风格 message 中提取参数名。
    private static func namesFromMessage(_ message: String) -> Set<ModelParameter> {
        var result = Set<ModelParameter>()
        let patterns = [
            #"[Uu]nsupported parameter:?\s*['"]?([\w\.]+)['"]?"#,
            #"[Uu]nknown parameter:?\s*['"]?([\w\.]+)['"]?"#,
            #"does not support\s*['"]?([\w\.]+)['"]?"#,
            #"['"]?([\w\.]+)['"]?\s+is not supported"#,
            #"[Uu]nrecognized request argument:?\s*['"]?([\w\.]+)['"]?"#,
            #"[Uu]nexpected keyword argument\s*['"]?([\w\.]+)['"]?"#
        ]
        for pattern in patterns {
            for captured in captures(of: pattern, in: message) {
                if let mapped = mapName(captured) {
                    result.insert(mapped)
                }
            }
        }
        return result
    }

    /// 从 Gemini 风格描述中提取 camelCase 字段名。
    private static func namesFromGemini(_ text: String) -> Set<ModelParameter> {
        var result = Set<ModelParameter>()
        let patterns = [
            #"[Uu]nknown name\s*["']?([\w]+)["']?"#,
            #"[Ii]nvalid\s+(?:JSON\s+payload.*?)?["']?([\w]+)["']?\s+at"#,
            #"[Cc]annot find field:?\s*["']?([\w]+)["']?"#
        ]
        for pattern in patterns {
            for captured in captures(of: pattern, in: text) {
                if let mapped = mapName(captured) {
                    result.insert(mapped)
                }
            }
        }
        // 直接含字段关键字也算
        result.formUnion(directFieldMatches(in: text))
        return result
    }

    /// 直接扫描已知字段关键字（用于描述里直接点名但正则没框住的情况）。
    private static func directFieldMatches(in text: String) -> Set<ModelParameter> {
        let lower = text.lowercased()
        var result = Set<ModelParameter>()
        for (keyword, parameter) in nameTable {
            if lower.contains(keyword) {
                result.insert(parameter)
            }
        }
        return result
    }

    // MARK: - 名称映射表

    private static let nameTable: [(String, ModelParameter)] = [
        ("temperature", .temperature),
        ("top_p", .topP),
        ("topp", .topP),
        ("top_k", .topK),
        ("topk", .topK),
        ("min_p", .minP),
        ("minp", .minP),
        ("max_completion_tokens", .maxTokens),
        ("max_output_tokens", .maxTokens),
        ("maxoutputtokens", .maxTokens),
        ("max_tokens", .maxTokens),
        ("maxtokens", .maxTokens),
        ("frequency_penalty", .frequencyPenalty),
        ("frequencypenalty", .frequencyPenalty),
        ("presence_penalty", .presencePenalty),
        ("presencepenalty", .presencePenalty),
        ("reasoning_effort", .reasoningEffort),
        ("reasoning.effort", .reasoningEffort),
        ("output_config.effort", .reasoningEffort),
        ("outputconfig.effort", .reasoningEffort),
        ("reasoningeffort", .reasoningEffort),
        ("reasoning", .reasoningEffort)
    ]

    /// 把抓到的字段名映射到 ModelParameter（大小写/snake/camel 不敏感）。
    private static func mapName(_ raw: String) -> ModelParameter? {
        let normalized = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return nil }
        // 精确优先：先找完全相等，避免 "reasoning" 抢了 "reasoning_effort" 之外的歧义
        if let exact = nameTable.first(where: { $0.0 == normalized })?.1 {
            return exact
        }
        // 再找包含（用于 "reasoning.effort" 之类）
        return nameTable.first(where: { normalized.contains($0.0) })?.1
    }

    // MARK: - 正则工具

    private static func captures(of pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        return matches.compactMap { match in
            guard match.numberOfRanges > 1 else { return nil }
            let range = match.range(at: 1)
            guard range.location != NSNotFound else { return nil }
            return ns.substring(with: range)
        }
    }
}
