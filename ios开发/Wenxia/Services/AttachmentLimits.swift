import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 一次发送的附件上限（第 79 条，2026-10-25 用户定）。
/// 按"发出去的大小"算：文件算解析出来的文字和图，图算压缩、转成 base64 以后的大小；不是原文件大小。
enum AttachmentLimits {
    /// 用户："除了百炼的 默认16mb 图片3mb 百炼12mb 图片2mb"；"这个12是说文件图片总的计算后的"。
    /// 百炼 dashscope 地址一次只收 16MiB，其他家最小的约 20MB（Gemini 图片页），见 调研/接口请求上限调研-20261024.md。
    /// 按 1000 算，和附件卡片、文件 App 显示的大小一个算法（按 1024 算时同一个文件详情页写 6.3 MB、卡片写 6.7 MB）。
    static let defaultTotalBytes = 16_000_000
    static let dashScopeTotalBytes = 12_000_000
    static let defaultImageBytes = 3_000_000
    static let dashScopeImageBytes = 2_000_000
    /// 各家对单边像素也有上限，最严的是智谱 6000。
    static let maxImagePixelDimension = 6_000
    /// 一张图大概占多少 token（粗算；各家算法不同，Claude 一张百万像素左右的图约 1,500）。
    static let estimatedTokensPerImage = 1_500

    struct Limits: Equatable, Sendable {
        var totalBytes: Int
        var imageBytes: Int
        /// 百炼 dashscope 地址：没有"执意发送"（用户："阿里的百炼d什么什么s什么什么就不要搞这个执意了 毕竟真的不大"）。
        var isDashScope: Bool
    }

    static func limits(for configuration: APIConfiguration) -> Limits {
        isDashScope(configuration)
            ? Limits(totalBytes: dashScopeTotalBytes, imageBytes: dashScopeImageBytes, isDashScope: true)
            : Limits(totalBytes: defaultTotalBytes, imageBytes: defaultImageBytes, isDashScope: false)
    }

    /// 只认地址里带 dashscope 的；百炼另一种地址（`…maas.aliyuncs.com`）上限 64MB，按其他家算。
    static func isDashScope(_ configuration: APIConfiguration) -> Bool {
        let trimmed = configuration.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let host = URL(string: trimmed)?.host ?? trimmed
        return host.contains("dashscope")
    }

    static func base64Length(ofByteCount byteCount: Int) -> Int {
        (max(0, byteCount) + 2) / 3 * 4
    }
}

extension APIConfiguration {
    /// 这个模型一次最多能读多少 token：只认手填的和查到的；查不到（用的兜底值）返回 nil，不拿兜底值去拦人。
    var knownContextWindowTokens: Int? {
        if contextWindowTokens > 0 {
            return effectiveContextWindowTokens
        }
        return detectedContextWindowTokens(for: model)
    }

    /// 普通文件（不是图、没在手机上取出文字的）会不会整份发出去：Responses、Chat、Gemini 发原文件，Anthropic、百炼只发文件名。
    var sendsRawFileAttachments: Bool {
        switch protocolMode {
        case .responses, .chatCompletions, .geminiGenerateContent:
            return true
        case .anthropicMessages, .dashScopeChat, .dashScopeMultimodalChat,
             .imageGenerations, .geminiImageGeneration, .dashScopeQwenImage, .dashScopeImage:
            return false
        }
    }
}

/// 输入框上方附件卡片的叹号是哪一种。
enum AttachmentLimitIssue: Equatable, Sendable {
    /// 附件加起来超过 16MB（百炼 12MB）。
    case overBudget
    /// 这条消息连附件超过模型一次能读的量，压缩也没用。
    case tooLong
}

/// 现在这些附件发出去有多大、哪些超了。按添加顺序加，让总数超出的那个和它后面的都标（用户："哪怕只是部分超过都要报错"）。
struct AttachmentLimitReport: Equatable {
    struct Item: Equatable, Identifiable {
        var id: UUID
        var name: String
        var isImage: Bool
        var sentBytes: Int
        /// 取出来的文字有多少字（图、没取文字的文件是 nil）。
        var characters: Int?
        var issue: AttachmentLimitIssue?
    }

    var limits: AttachmentLimits.Limits
    var reminderOff: Bool
    var items: [Item] = []
    var totalBytes = 0
    var messageTokens = 0
    var windowTokens: Int?
    /// 输入框里的字自己就超了模型一次能读的量（没有附件可标）。
    var draftAloneTooLong = false

    func issue(for id: UUID) -> AttachmentLimitIssue? {
        items.first { $0.id == id }?.issue
    }

    var firstIssue: AttachmentLimitIssue? {
        if items.contains(where: { $0.issue == .tooLong }) || draftAloneTooLong {
            return .tooLong
        }
        return items.contains { $0.issue == .overBudget } ? .overBudget : nil
    }
}

/// 点叹号（或者带着叹号按发送）弹出来的详情页要的东西：点开那一刻的快照。
struct AttachmentLimitSheetContent: Identifiable, Equatable {
    let id = UUID()
    var issue: AttachmentLimitIssue
    var report: AttachmentLimitReport
    var providerName: String
    var modelName: String
    /// 这个对话没开 Agent、当前模型能用工具（第 83 条）：超了的里有文件时，说一句开 Agent 就不受这个限制。
    var agentAvailable = false

    var flaggedItems: [AttachmentLimitReport.Item] {
        report.items.filter { $0.issue == issue }
    }

    var showsAgentHint: Bool {
        agentAvailable && flaggedItems.contains { !$0.isImage }
    }

    /// 百炼 dashscope 地址和"这条太长"都不给执意发送。
    var canSendAnyway: Bool {
        issue == .overBudget && !report.limits.isDashScope
    }
}

/// 图片发出去之前的处理（第 79 条）：没超、格式各家都收（JPEG、PNG）、尺寸不过大就原样不动；
/// 否则转成 JPEG，先原尺寸降质量，再缩尺寸，直到不超过上限。HEIC 这类不是各家都收的一律转 JPEG。
enum ChatImageFitter {
    struct Fitted: Sendable {
        var data: Data
        var mimeType: String
        var fileExtension: String
    }

    /// 只看文件头，判断要不要处理（主线程上用，不解码整张图）。
    static func needsFitting(_ data: Data, limit: Int) -> Bool {
        guard let info = imageInfo(data) else { return true }
        return !info.isUniversalFormat || data.count > limit || info.longEdge > AttachmentLimits.maxImagePixelDimension
    }

    /// 读不出来的图返回 nil。耗时，放后台跑。
    static func fit(_ data: Data, limit: Int) -> Fitted? {
        guard let info = imageInfo(data), info.longEdge > 0 else { return nil }
        if info.isUniversalFormat, data.count <= limit, info.longEdge <= AttachmentLimits.maxImagePixelDimension {
            return Fitted(data: data, mimeType: info.mimeType, fileExtension: info.fileExtension)
        }
        let originalEdge = min(info.longEdge, AttachmentLimits.maxImagePixelDimension)
        // 先原尺寸降质量，再一档档缩小；相机拍的原图 12MP 一般在第一、二档就够了。
        let ladder: [(edge: Int, quality: CGFloat)] = [
            (originalEdge, 0.92), (originalEdge, 0.85), (originalEdge, 0.75),
            (4_096, 0.82), (3_072, 0.8), (2_560, 0.8), (2_048, 0.75),
            (1_600, 0.72), (1_280, 0.7), (1_024, 0.6)
        ]
        var rendered: (edge: Int, image: CGImage)?
        for step in ladder where step.edge <= originalEdge {
            if rendered?.edge != step.edge {
                guard let image = flattenedImage(info.source, maxEdge: step.edge) else { return nil }
                rendered = (step.edge, image)
            }
            guard let image = rendered?.image,
                  let jpeg = jpegData(image, quality: step.quality) else { return nil }
            if jpeg.count <= limit {
                return Fitted(data: jpeg, mimeType: "image/jpeg", fileExtension: "jpg")
            }
        }
        return nil
    }

    private struct ImageInfo {
        var source: CGImageSource
        var longEdge: Int
        var isUniversalFormat: Bool
        var mimeType: String
        var fileExtension: String
    }

    private static func imageInfo(_ data: Data) -> ImageInfo? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let typeIdentifier = CGImageSourceGetType(source) as String?,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return nil
        }
        let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        let type = UTType(typeIdentifier)
        // 智谱、xAI 只收 JPEG、PNG；只有这两种原样发。
        let isUniversal = type == .jpeg || type == .png
        return ImageInfo(
            source: source,
            longEdge: max(width, height),
            isUniversalFormat: isUniversal,
            mimeType: type?.preferredMIMEType ?? "image/jpeg",
            fileExtension: type?.preferredFilenameExtension ?? "jpg"
        )
    }

    /// 按拍摄方向摆正、缩到长边不超过 maxEdge，透明的地方铺白（JPEG 没有透明）。
    private static func flattenedImage(_ source: CGImageSource, maxEdge: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxEdge,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        let width = image.width
        let height = image.height
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            return nil
        }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    private static func jpegData(_ image: CGImage, quality: CGFloat) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(
            destination,
            image,
            [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}

/// 服务商说"太大"（请求体超了，或者上下文超了）。第 79 条：发出去以后收到这种错，先不给用户看，压缩一次前面的聊天再发。
/// 只认明确的说法；"单张图太大"、每分钟 token 限流这类压缩帮不上忙的不算。
enum RequestSizeErrorClassifier {
    private static let phrases = [
        "request entity too large",
        "payload too large",
        "request_too_large",
        "request too large",
        "context_length_exceeded",
        "maximum context length",
        "context length exceeded",
        "context window exceeds",
        "exceeds the context window",
        "prompt is too long",
        "input is too long",
        "exceeds the maximum number of tokens",
        "exceeded model token limit",
        "exceed max message tokens",
        "prompt exceeds max length",
        "range of input length",
        // 第 112 条：输入加最大输出长度超了上下文，剩下能输出的太少（剩得多时按剩下的数重发，到不了这里）。
        "exceed context limit",
        "超过最大长度",
        "超出最大长度",
        "超过模型最大",
        "上下文长度超",
        "输入长度超",
        "请求体过大"
    ]

    static func isTooLarge(_ error: Error) -> Bool {
        guard let apiError = error as? APIError else { return false }
        let body: String
        switch apiError {
        case let .httpStatus(code, text):
            if code == 413 { return true }
            body = text
        case let .providerError(info):
            body = info.code + " " + info.details
        case .missingAPIKey, .invalidBaseURL, .invalidResponse, .emptyResponse, .cancelled, .unsupportedFeature:
            return false
        }
        let lowercased = body.lowercased()
        return phrases.contains { lowercased.contains($0) }
    }
}

/// 收到"太大"以后没能发出去：为什么停下、能怎么办（第 79 条：压过一次还大就停，不反复重试）。
struct RequestTooLargeError: LocalizedError {
    enum Outcome: Equatable {
        /// 压缩了一次前面的聊天，再发还是太大。
        case stillTooLarge
        /// 这个对话关了自动压缩。
        case compactionOff
        /// 前面没有能压的聊天了。
        case nothingToCompact
        /// 这条消息自己就超过模型一次能读的量，压缩帮不上忙，没压。
        case messageTooLong
        /// 压缩本身没成功。
        case compactionFailed
    }

    var underlying: Error
    var outcome: Outcome

    var errorDescription: String? {
        switch outcome {
        case .stillTooLarge:
            return "请求太大，没发出去。已经自动压缩过一次前面的聊天，还是太大，就停下了。"
        case .compactionOff:
            return "请求太大，没发出去。这个对话关了自动压缩，所以没有压缩重发。"
        case .nothingToCompact:
            return "请求太大，没发出去。前面没有能压缩的聊天了，大的是这条消息本身。"
        case .messageTooLong:
            return "请求太大，没发出去。这条消息自己就超过了模型一次能读的量，压缩帮不上忙，所以没压缩。"
        case .compactionFailed:
            return "请求太大，没发出去。自动压缩前面的聊天没有成功。"
        }
    }

    var errorDetails: String {
        let advice: String
        switch outcome {
        case .stillTooLarge, .nothingToCompact:
            advice = "多半是这条消息的附件太大。可以删掉一些附件，或者分几次发。"
        case .compactionOff:
            advice = "可以在对话设置里打开自动压缩，或者删掉一些附件再发。"
        case .messageTooLong:
            advice = "可以换一个一次能读更多的模型，或者删掉一些附件、分几次发。"
        case .compactionFailed:
            advice = "可以稍后再试，或者删掉一些附件再发。"
        }
        let original = (underlying as? APIError)?.errorDetails
            ?? (underlying as? LocalizedError)?.errorDescription
            ?? underlying.localizedDescription
        return """
        \(errorDescription ?? "")
        \(advice)

        服务商的原话：
        \(original)
        """
    }
}
