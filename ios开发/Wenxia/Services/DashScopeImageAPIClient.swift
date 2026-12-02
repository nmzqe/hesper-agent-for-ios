import Foundation

struct DashScopeImageAPIClient: Sendable {
    private let transport = HTTPTransport()

    func send(
        prompt: String,
        configuration: APIConfiguration,
        apiKey: String
    ) async throws -> ClientResult {
        switch configuration.protocolMode {
        case .dashScopeQwenImage:
            return try await sendQwenSynchronously(
                prompt: prompt,
                configuration: configuration,
                apiKey: apiKey
            )
        case .dashScopeImage:
            return try await sendWanAsynchronously(
                prompt: prompt,
                configuration: configuration,
                apiKey: apiKey
            )
        default:
            throw APIError.unsupportedFeature("当前请求格式不是 DashScope 图片生成兼容格式。")
        }
    }

    private func sendQwenSynchronously(
        prompt: String,
        configuration: APIConfiguration,
        apiKey: String
    ) async throws -> ClientResult {
        let key = try validatedKey(apiKey)
        guard let url = serviceEndpointURL(
            baseURL: configuration.baseURL,
            path: APIProtocolMode.dashScopeQwenImage.path
        ) else {
            throw APIError.invalidBaseURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(qwenBody(prompt: prompt, configuration: configuration))

        try Task.checkCancellation()
        let (data, response) = try await ProviderNetwork.data(for: request)
        try transport.validate(response, data: data)
        try throwEmbeddedErrorIfNeeded(data)

        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let output = root["output"] as? [String: Any],
              let imageURL = imageURLs(from: output).first,
              !imageURL.isEmpty else {
            throw APIError.emptyResponse
        }
        return ClientResult(
            text: "图片已生成",
            responseID: (root["request_id"] as? String) ?? (root["requestId"] as? String),
            imageURL: imageURL
        )
    }

    private func sendWanAsynchronously(
        prompt: String,
        configuration: APIConfiguration,
        apiKey: String
    ) async throws -> ClientResult {
        let key = try validatedKey(apiKey)
        guard let submitURL = serviceEndpointURL(
            baseURL: configuration.baseURL,
            path: APIProtocolMode.dashScopeImage.path
        ) else {
            throw APIError.invalidBaseURL
        }

        var request = URLRequest(url: submitURL)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("enable", forHTTPHeaderField: "X-DashScope-Async")
        request.httpBody = try JSONEncoder().encode(wanBody(prompt: prompt, configuration: configuration))

        try Task.checkCancellation()
        let (data, response) = try await ProviderNetwork.data(for: request)
        try transport.validate(response, data: data)
        try throwEmbeddedErrorIfNeeded(data)

        guard let taskID = taskID(from: data), !taskID.isEmpty,
              let taskURL = taskEndpointURL(
                baseURL: configuration.baseURL,
                taskID: taskID
              ) else {
            throw APIError.invalidResponse
        }

        for _ in 0..<180 {
            try Task.checkCancellation()
            var pollRequest = URLRequest(url: taskURL)
            pollRequest.httpMethod = "GET"
            pollRequest.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            pollRequest.setValue("application/json", forHTTPHeaderField: "Accept")

            let (pollData, pollResponse) = try await ProviderNetwork.data(for: pollRequest)
            try transport.validate(pollResponse, data: pollData)
            try throwEmbeddedErrorIfNeeded(pollData)

            let result = try taskResult(from: pollData)
            switch result.status.uppercased() {
            case "SUCCEEDED":
                guard let imageURL = result.imageURLs.first, !imageURL.isEmpty else {
                    throw APIError.emptyResponse
                }
                return ClientResult(
                    text: "图片已生成",
                    responseID: taskID,
                    imageURL: imageURL
                )
            case "FAILED", "CANCELED", "CANCELLED", "UNKNOWN":
                let details = String(data: pollData, encoding: .utf8)
                    ?? "DashScope 万相图片生成失败。"
                throw APIError.providerError(
                    ProviderAPIError(
                        provider: "DashScope",
                        code: "Task.\(result.status.uppercased())",
                        category: .unknown,
                        details: details
                    )
                )
            default:
                try await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }

        throw APIError.unsupportedFeature("DashScope 万相图片生成等待超时，请稍后查询或重试。")
    }

    private func validatedKey(_ apiKey: String) throws -> String {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            throw APIError.missingAPIKey
        }
        return key
    }

    private func serviceEndpointURL(baseURL: String, path: String) -> URL? {
        var base = baseURL
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !base.isEmpty else {
            return nil
        }
        if let range = base.range(of: "/compatible-mode/v1", options: [.caseInsensitive, .backwards]) {
            base = String(base[..<range.lowerBound])
        }
        if let range = base.range(of: "/api/v1/services/aigc/", options: [.caseInsensitive, .backwards]) {
            base = String(base[..<range.lowerBound])
        }
        return URL(string: base + path)
    }

    private func taskEndpointURL(baseURL: String, taskID: String) -> URL? {
        guard let taskCollectionURL = serviceEndpointURL(
            baseURL: baseURL,
            path: "/api/v1/tasks"
        ), var components = URLComponents(
            url: taskCollectionURL,
            resolvingAgainstBaseURL: false
        ) else {
            return nil
        }
        components.path += "/\(taskID)"
        components.query = nil
        components.fragment = nil
        return components.url
    }

    private func qwenBody(prompt: String, configuration: APIConfiguration) -> JSONValue {
        let model = configuration.model.lowercased()
        var parameters: [String: JSONValue] = [
            "size": .string(configuration.imageSettings.size.replacingOccurrences(of: "x", with: "*"))
        ]
        if model.contains("qwen-image-2.0") {
            parameters["n"] = .number(Double(max(1, min(configuration.imageSettings.count, 6))))
        }

        return .object([
            "model": .string(configuration.model),
            "input": .object([
                "messages": .array([
                    .object([
                        "role": .string("user"),
                        "content": .array([.object(["text": .string(prompt)])])
                    ])
                ])
            ]),
            "parameters": .object(parameters)
        ])
    }

    private func wanBody(prompt: String, configuration: APIConfiguration) -> JSONValue {
        .object([
            "model": .string(configuration.model),
            "input": .object([
                "messages": .array([
                    .object([
                        "role": .string("user"),
                        "content": .array([.object(["text": .string(prompt)])])
                    ])
                ])
            ]),
            "parameters": .object([
                "size": .string(normalizedWanSize(configuration.imageSettings.size, model: configuration.model)),
                "n": .number(Double(max(1, configuration.imageSettings.count)))
            ])
        ])
    }

    private func normalizedWanSize(_ size: String, model: String) -> String {
        let normalized = size.lowercased().replacingOccurrences(of: "*", with: "x")
        let model = model.lowercased()
        guard model.contains("wan2.5-t2i") || model.contains("wan2.6-t2i") else {
            return normalized.replacingOccurrences(of: "x", with: "*")
        }
        switch normalized {
        case "1024x1024":
            return "1280*1280"
        case "1536x1024", "1792x1024", "3840x2160":
            return "1440*960"
        case "1024x1536", "1024x1792", "2160x3840":
            return "960*1440"
        default:
            return normalized.replacingOccurrences(of: "x", with: "*")
        }
    }

    private func taskID(from data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let output = root["output"] as? [String: Any] else {
            return nil
        }
        return output["task_id"] as? String
    }

    private func taskResult(from data: Data) throws -> DashScopeImageTaskResult {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let output = root["output"] as? [String: Any] else {
            throw APIError.invalidResponse
        }
        return DashScopeImageTaskResult(
            status: output["task_status"] as? String ?? "UNKNOWN",
            imageURLs: imageURLs(from: output)
        )
    }

    private func imageURLs(from output: [String: Any]) -> [String] {
        var urls: [String] = []
        if let results = output["results"] as? [[String: Any]] {
            urls += results.compactMap { ($0["url"] as? String) ?? ($0["image"] as? String) }
        }
        if let choices = output["choices"] as? [[String: Any]] {
            for choice in choices {
                guard let message = choice["message"] as? [String: Any],
                      let content = message["content"] as? [[String: Any]] else {
                    continue
                }
                urls += content.compactMap { ($0["image"] as? String) ?? ($0["url"] as? String) }
            }
        }
        return urls
    }

    private func throwEmbeddedErrorIfNeeded(_ data: Data) throws {
        if let error = DashScopeEmbeddedErrorParser.error(from: data) {
            throw error
        }
    }
}

private struct DashScopeImageTaskResult {
    let status: String
    let imageURLs: [String]
}
