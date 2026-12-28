import Foundation

struct ImageGenerationAPIClient: Sendable {
    private let transport = HTTPTransport()

    func send(
        prompt: String,
        configuration: APIConfiguration,
        apiKey: String
    ) async throws -> ClientResult {
        var request = try transport.makeOpenAIRequest(
            configuration: configuration,
            apiKey: apiKey,
            path: APIProtocolMode.imageGenerations.path
        )
        request.httpBody = try JSONEncoder().encode(makeBody(prompt: prompt, configuration: configuration))

        let (data, response) = try await ProviderNetwork.data(for: request)
        try transport.validate(response, data: data)

        let decoded = try JSONDecoder().decode(ImageGenerationResponse.self, from: data)
        guard let image = decoded.data.first else {
            throw APIError.emptyResponse
        }

        if let base64 = image.b64JSON, !base64.isEmpty {
            let format = configuration.imageSettings.outputFormat
            return ClientResult(
                text: image.revisedPrompt ?? "图片已生成",
                responseID: nil,
                imageURL: nil,
                imageDataURL: "data:image/\(format);base64,\(base64)"
            )
        }

        if let url = image.url, !url.isEmpty {
            return ClientResult(
                text: image.revisedPrompt ?? "图片已生成",
                responseID: nil,
                imageURL: url,
                imageDataURL: nil
            )
        }

        throw APIError.emptyResponse
    }

    private func makeBody(prompt: String, configuration: APIConfiguration) -> ImageGenerationRequest {
        let model = configuration.model.trimmingCharacters(in: .whitespacesAndNewlines)
        let isGPTImage = model.localizedCaseInsensitiveContains("gpt-image")
        let isGPTImage2 = model.localizedCaseInsensitiveContains("gpt-image-2")
        let isXAIImage = configuration.baseURL.localizedCaseInsensitiveContains("api.x.ai")
            || model.localizedCaseInsensitiveContains("grok-imagine")
        let settings = configuration.imageSettings
        let count = max(1, min(settings.count, isXAIImage ? 10 : 4))
        let gptImageQuality = ["low", "medium", "high", "auto"].contains(settings.quality.lowercased())
            ? settings.quality
            : "auto"
        let gptImageBackground = isGPTImage2 && settings.background.lowercased() == "transparent"
            ? "auto"
            : settings.background

        if isXAIImage {
            return ImageGenerationRequest(
                model: model,
                prompt: prompt,
                n: count,
                size: nil,
                quality: nil,
                background: nil,
                outputFormat: nil,
                aspectRatio: aspectRatio(from: settings.size)
            )
        }

        return ImageGenerationRequest(
            model: model,
            prompt: prompt,
            n: count,
            size: settings.size,
            quality: isGPTImage ? gptImageQuality : settings.quality,
            background: isGPTImage ? gptImageBackground : nil,
            outputFormat: isGPTImage ? settings.outputFormat : nil,
            aspectRatio: nil
        )
    }

    private func aspectRatio(from size: String) -> String? {
        switch size {
        case "1024x1024":
            return "1:1"
        case "1536x1024", "1792x1024":
            return "3:2"
        case "1024x1536", "1024x1792":
            return "2:3"
        default:
            return nil
        }
    }
}

private struct ImageGenerationRequest: Encodable {
    let model: String
    let prompt: String
    let n: Int
    let size: String?
    let quality: String?
    let background: String?
    let outputFormat: String?
    let aspectRatio: String?

    enum CodingKeys: String, CodingKey {
        case model
        case prompt
        case n
        case size
        case quality
        case background
        case outputFormat = "output_format"
        case aspectRatio = "aspect_ratio"
    }
}

private struct ImageGenerationResponse: Decodable {
    let data: [GeneratedImage]
}

private struct GeneratedImage: Decodable {
    let url: String?
    let b64JSON: String?
    let revisedPrompt: String?

    enum CodingKeys: String, CodingKey {
        case url
        case b64JSON = "b64_json"
        case revisedPrompt = "revised_prompt"
    }
}
