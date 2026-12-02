import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// A visual item extracted locally from a PDF. `pageNumber` and `sequence` are
/// one-based and stable within one extraction, so callers can keep page order
/// when sending multimodal content and when applying the existing
/// image-history policy. The source PDF itself never enters a model request.
struct PDFExtractedVisual: Equatable, Sendable {
    let data: Data
    let mimeType: String
    let pageNumber: Int
    let sequence: Int
    let isFullPage: Bool
}

/// Markdown representation of one PDF page. Every readable page receives one
/// entry, including scan-only pages, so callers can place derived visuals next
/// to the correct page instead of appending every image after one large text
/// blob.
struct PDFExtractedPage: Equatable, Sendable {
    let pageNumber: Int
    let markdown: String
    let hasExtractedText: Bool
}

struct PDFDocumentExtractionResult: Equatable, Sendable {
    let text: String?
    let pages: [PDFExtractedPage]
    let visuals: [PDFExtractedVisual]
    let pageCount: Int
    let hasTextLayer: Bool
    let warnings: [String]
}

/// Local PDF inspection used for every chat request. PDF bytes remain only in
/// the durable local message; model requests receive extracted text plus these
/// ordered visuals when ordinary image input is available. The extractor has
/// a conservative contract: text is read from PDFKit, ordinary image XObjects
/// are decoded when possible. A scan's directly decodable page image is kept
/// as-is; a rendered page is used when no such visual is available, or for
/// unsupported image filters/forms and clearly filled vector graphics. It
/// never mutates or replaces the source PDF.
enum PDFDocumentExtractor {
    static let maxVisualCount = 24
    static let maxVisualBytes = 8 * 1024 * 1024
    /// Match the existing attachment prompt budget. Page headings and honest
    /// truncation notes remain available after this body-text budget is used.
    /// 第 79 条起不截（用户："不要截断了"）；太长交给发之前按模型能读的量算。
    static let maxMarkdownBodyCharacters = Int.max
    /// `CGPDFStreamCopyData` returns decoded bytes. Keep a separate per-page
    /// budget for those bytes so a compressed image (or a page that references
    /// many unique images) cannot grow the scan phase without bound. Repeated
    /// references to one stream share the cached `Data` and do not consume the
    /// budget again.
    static let maxRawImageBytesPerPage = 32 * 1024 * 1024
    static let maxImageOccurrencesPerPage = 128
    static let maxEmbeddedPixelDimension = 2_400
    static let maxRenderedPixelDimension = 1_800
    static let jpegQuality: CGFloat = 0.82
    private static let thinRuleThickness: CGFloat = 2
    private static let thinRuleMinimumLength: CGFloat = 8

    static func extract(data: Data) -> PDFDocumentExtractionResult? {
        guard let document = PDFDocument(data: data), document.pageCount > 0 else {
            return nil
        }
        return extract(document: document, pageIndices: 0..<document.pageCount)
    }

    /// 只解析其中几页（第 83 条：对话文件夹里的 PDF 由 read_file 按页读，同一套规则）。`pageCount` 仍是全文的页数。
    static func extract(document: PDFDocument, pageIndices: Range<Int>) -> PDFDocumentExtractionResult? {
        let pageIndices = pageIndices.clamped(to: 0..<document.pageCount)
        guard !pageIndices.isEmpty else {
            return nil
        }

        var markdownPages: [PDFExtractedPage] = []
        var remainingMarkdownBodyCharacters = maxMarkdownBodyCharacters
        var visuals: [PDFExtractedVisual] = []
        var warnings: [String] = []
        var sequence = 0
        var hasTextLayer = false
        var readablePageCount = 0

        for pageIndex in pageIndices {
            guard let page = document.page(at: pageIndex) else {
                warnings.append("第 \(pageIndex + 1) 页无法读取")
                markdownPages.append(
                    PDFExtractedPage(
                        pageNumber: pageIndex + 1,
                        markdown: "## 第 \(pageIndex + 1) 页\n\n> 本页无法由本地 PDF 解析器读取。",
                        hasExtractedText: false
                    )
                )
                continue
            }
            readablePageCount += 1

            let pageText = page.string?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let boundedPageText: String
            if !pageText.isEmpty {
                hasTextLayer = true
                if remainingMarkdownBodyCharacters > 0 {
                    let prefix = String(pageText.prefix(remainingMarkdownBodyCharacters))
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    remainingMarkdownBodyCharacters = max(
                        0,
                        remainingMarkdownBodyCharacters - prefix.count
                    )
                    if prefix.count < pageText.count {
                        boundedPageText = prefix
                            + "\n\n> 本页及后续 PDF 文字内容过长，已按本地 240000 字符预算截断。"
                    } else {
                        boundedPageText = prefix
                    }
                } else {
                    boundedPageText = "> PDF 文字内容已超过本地 240000 字符预算，本页文字未继续保留。"
                }
            } else {
                boundedPageText = "> 本页没有可提取的文字层；如有视觉内容，将以真实图片块紧随本页。"
            }
            markdownPages.append(
                PDFExtractedPage(
                    pageNumber: pageIndex + 1,
                    markdown: "## 第 \(pageIndex + 1) 页\n\n\(boundedPageText)",
                    hasExtractedText: !pageText.isEmpty
                )
            )

            let scan = scan(page: page)
            if !scan.succeeded {
                warnings.append("第 \(pageIndex + 1) 页内容流无法完整扫描")
            }

            let pageVisualStartIndex = visuals.count
            var pageVisualCount = 0
            var pageHadUndecodableImage = scan.hasUnsupportedImage
            var encodedImageCache: [CGPDFStreamRef: (data: Data, mimeType: String)] = [:]
            var failedEncodedImageStreams = Set<CGPDFStreamRef>()
            for rawImage in scan.images {
                guard visuals.count < maxVisualCount else {
                    pageHadUndecodableImage = true
                    break
                }
                let encoded: (data: Data, mimeType: String)?
                if let cached = encodedImageCache[rawImage.stream] {
                    encoded = cached
                } else if failedEncodedImageStreams.contains(rawImage.stream) {
                    encoded = nil
                } else if let image = decode(rawImage: rawImage),
                          let newlyEncoded = encode(
                            image: image,
                            maxPixelDimension: maxEmbeddedPixelDimension
                          ) {
                    encodedImageCache[rawImage.stream] = newlyEncoded
                    encoded = newlyEncoded
                } else {
                    failedEncodedImageStreams.insert(rawImage.stream)
                    encoded = nil
                }
                guard let encoded else {
                    pageHadUndecodableImage = true
                    continue
                }
                let nextTotal = visuals.reduce(0) { $0 + $1.data.count } + encoded.data.count
                guard nextTotal <= maxVisualBytes else {
                    pageHadUndecodableImage = true
                    continue
                }
                sequence += 1
                visuals.append(
                    PDFExtractedVisual(
                        data: encoded.data,
                        mimeType: encoded.mimeType,
                        pageNumber: pageIndex + 1,
                        sequence: sequence,
                        isFullPage: false
                    )
                )
                pageVisualCount += 1
            }

            // A page with no text is usually a scan. Filled vector paths and
            // non-axis-aligned/curved stroked paths are useful signals for
            // charts/diagrams. Straight rule tables intentionally remain
            // text-only. Inline images are detected from the decoded content
            // stream as well as the scanner callback because CGPDFScanner does
            // not consistently invoke the BI callback on all iOS releases.
            let needsPageRender = pageHadUndecodableImage
                || !scan.succeeded
                || (pageText.isEmpty && pageVisualCount == 0)
                || scan.complexFillOperatorCount >= 2
                || scan.complexStrokeOperatorCount > 0
                || scan.inlineImageEncountered

            // A full-page fallback contains every already extracted visual on
            // that page. Replace those page-local crops instead of sending
            // both representations and charging the user twice for the same
            // pixels. Earlier pages keep their stable sequence numbers.
            if needsPageRender, pageVisualCount > 0 {
                visuals.removeSubrange(pageVisualStartIndex..<visuals.endIndex)
                sequence = visuals.count
                pageVisualCount = 0
            }
            var didAppendFullPageVisual = false
            if needsPageRender,
               visuals.count < maxVisualCount,
               let rendered = render(page: page),
               let encoded = encode(image: rendered, maxPixelDimension: maxRenderedPixelDimension) {
                let nextTotal = visuals.reduce(0) { $0 + $1.data.count } + encoded.data.count
                if nextTotal <= maxVisualBytes {
                    sequence += 1
                    visuals.append(
                        PDFExtractedVisual(
                            data: encoded.data,
                            mimeType: encoded.mimeType,
                            pageNumber: pageIndex + 1,
                            sequence: sequence,
                            isFullPage: true
                        )
                    )
                    didAppendFullPageVisual = true
                } else {
                    warnings.append("第 \(pageIndex + 1) 页视觉内容超过本地预算，未全部保留")
                }
            } else if needsPageRender {
                warnings.append("第 \(pageIndex + 1) 页视觉内容无法转换为图片")
            }

            if scan.inlineImageEncountered {
                if didAppendFullPageVisual {
                    warnings.append("第 \(pageIndex + 1) 页包含内联图片，已使用整页视觉兜底")
                } else {
                    warnings.append("第 \(pageIndex + 1) 页检测到内联图片，但未能生成整页视觉图")
                }
            }

            if scan.images.count > 0 && pageVisualCount == 0 && !needsPageRender {
                warnings.append("第 \(pageIndex + 1) 页嵌入图片无法解码")
            }
        }

        let text = markdownPages
            .filter(\.hasExtractedText)
            .map(\.markdown)
            .joined(separator: "\n\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard readablePageCount > 0 else {
            return nil
        }
        return PDFDocumentExtractionResult(
            text: text.isEmpty ? nil : text,
            pages: markdownPages,
            visuals: visuals,
            pageCount: document.pageCount,
            hasTextLayer: hasTextLayer,
            warnings: warnings
        )
    }

    fileprivate struct RawImage {
        let stream: CGPDFStreamRef
        let data: Data
        let format: CGPDFDataFormat
        let width: Int
        let height: Int
        let bitsPerComponent: Int
        let colorSpaceName: String?
        let hasSoftMask: Bool
    }

    fileprivate struct PageScan {
        var images: [RawImage] = []
        var hasUnsupportedImage = false
        var inlineImageEncountered = false
        var fillOperatorCount = 0
        var complexFillOperatorCount = 0
        var strokeOperatorCount = 0
        var complexStrokeOperatorCount = 0
        var rawImageBytes = 0
        var succeeded = true
    }

    fileprivate struct PathState {
        var currentPoint: CGPoint?
        var subpathStart: CGPoint?
        var bounds: CGRect?
        var hasGeometry = false
        var allSegmentsAxisAligned = true
        var hasCurve = false
        var onlyThinRectangles = true

        var isThinRulePath: Bool {
            guard hasGeometry else { return false }
            if onlyThinRectangles {
                return true
            }
            guard allSegmentsAxisAligned,
                  let bounds else {
                return false
            }
            let shortestSide = min(bounds.width, bounds.height)
            let longestSide = max(bounds.width, bounds.height)
            return shortestSide <= PDFDocumentExtractor.thinRuleThickness
                && longestSide >= PDFDocumentExtractor.thinRuleMinimumLength
        }

        mutating func reset() {
            currentPoint = nil
            subpathStart = nil
            bounds = nil
            hasGeometry = false
            allSegmentsAxisAligned = true
            hasCurve = false
            onlyThinRectangles = true
        }

        mutating func move(to point: CGPoint) {
            hasGeometry = true
            onlyThinRectangles = false
            currentPoint = point
            subpathStart = point
            include(point)
        }

        mutating func line(to point: CGPoint) {
            hasGeometry = true
            onlyThinRectangles = false
            if let currentPoint {
                let deltaX = abs(point.x - currentPoint.x)
                let deltaY = abs(point.y - currentPoint.y)
                if deltaX > 0.01 && deltaY > 0.01 {
                    allSegmentsAxisAligned = false
                }
            }
            currentPoint = point
            include(point)
        }

        mutating func curve(to point: CGPoint) {
            hasGeometry = true
            onlyThinRectangles = false
            hasCurve = true
            allSegmentsAxisAligned = false
            currentPoint = point
            include(point)
        }

        mutating func rectangle(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) {
            hasGeometry = true
            let normalizedWidth = abs(width)
            let normalizedHeight = abs(height)
            let shortestSide = min(normalizedWidth, normalizedHeight)
            let longestSide = max(normalizedWidth, normalizedHeight)
            let isLongThinRule = shortestSide <= PDFDocumentExtractor.thinRuleThickness
                && longestSide >= PDFDocumentExtractor.thinRuleMinimumLength
            onlyThinRectangles = onlyThinRectangles
                && isLongThinRule
            let minX = min(x, x + width)
            let minY = min(y, y + height)
            let maxX = max(x, x + width)
            let maxY = max(y, y + height)
            include(CGPoint(x: minX, y: minY))
            include(CGPoint(x: maxX, y: maxY))
            currentPoint = CGPoint(x: x, y: y)
            subpathStart = currentPoint
        }

        mutating func close() {
            guard let subpathStart else { return }
            line(to: subpathStart)
        }

        private mutating func include(_ point: CGPoint) {
            let pointRect = CGRect(origin: point, size: .zero)
            bounds = bounds.map { $0.union(pointRect) } ?? pointRect
        }
    }

    fileprivate final class ScanContext {
        let contentStream: CGPDFContentStreamRef
        var result = PageScan()
        var path = PathState()
        struct CachedImageData {
            let data: Data
            let format: CGPDFDataFormat
        }
        var imageDataCache: [CGPDFStreamRef: CachedImageData] = [:]
        var rejectedImageStreams = Set<CGPDFStreamRef>()

        init(contentStream: CGPDFContentStreamRef) {
            self.contentStream = contentStream
        }
    }

    private static func scan(page: PDFPage) -> PageScan {
        guard let pageRef = page.pageRef else {
            return PageScan(succeeded: false)
        }

        let contentStream = CGPDFContentStreamCreateWithPage(pageRef)
        let context = ScanContext(contentStream: contentStream)
        guard let operatorTable = CGPDFOperatorTableCreate() else {
            return PageScan(succeeded: false)
        }
        defer {
            CGPDFOperatorTableRelease(operatorTable)
            CGPDFContentStreamRelease(contentStream)
        }

        // Core Graphics' scanner has historically skipped BI/ID/EI on some
        // valid content streams. Inspect the decoded stream bytes as a small
        // lexical fallback before scanning the regular operators.
        context.result.inlineImageEncountered = containsInlineImage(
            in: contentStream
        )

        CGPDFOperatorTableSetCallback(operatorTable, "Do", pdfDoOperatorCallback)
        CGPDFOperatorTableSetCallback(operatorTable, "BI", pdfInlineImageOperatorCallback)
        for name in ["f", "f*"] {
            CGPDFOperatorTableSetCallback(operatorTable, name, pdfFillOperatorCallback)
        }
        CGPDFOperatorTableSetCallback(operatorTable, "sh", pdfShadingOperatorCallback)
        for name in ["B", "B*", "b", "b*"] {
            CGPDFOperatorTableSetCallback(operatorTable, name, pdfFillStrokeOperatorCallback)
        }
        for name in ["S", "s"] {
            CGPDFOperatorTableSetCallback(operatorTable, name, pdfStrokeOperatorCallback)
        }
        CGPDFOperatorTableSetCallback(operatorTable, "m", pdfMoveToOperatorCallback)
        CGPDFOperatorTableSetCallback(operatorTable, "l", pdfLineToOperatorCallback)
        for name in ["c", "v", "y"] {
            CGPDFOperatorTableSetCallback(operatorTable, name, pdfCurveOperatorCallback)
        }
        CGPDFOperatorTableSetCallback(operatorTable, "re", pdfRectangleOperatorCallback)
        CGPDFOperatorTableSetCallback(operatorTable, "h", pdfClosePathOperatorCallback)
        CGPDFOperatorTableSetCallback(operatorTable, "n", pdfEndPathOperatorCallback)

        let scanner = CGPDFScannerCreate(
            contentStream,
            operatorTable,
            Unmanaged.passUnretained(context).toOpaque()
        )
        let succeeded = CGPDFScannerScan(scanner)
        CGPDFScannerRelease(scanner)
        context.result.succeeded = succeeded
        return context.result
    }

    private static func containsInlineImage(
        in contentStream: CGPDFContentStreamRef
    ) -> Bool {
        guard let streams = CGPDFContentStreamGetStreams(contentStream) else {
            return false
        }
        let count = CFArrayGetCount(streams)
        guard count > 0 else { return false }
        for index in 0..<count {
            guard let value = CFArrayGetValueAtIndex(streams, index) else {
                continue
            }
            // CGPDFContentStreamGetStreams returns a CFArray of
            // CGPDFStreamRefs. The C API does not expose a typed Swift cast,
            // so recover the opaque reference without copying the stream.
            let stream = unsafeBitCast(value, to: CGPDFStreamRef.self)
            var format = CGPDFDataFormat.raw
            guard let cfData = CGPDFStreamCopyData(stream, &format) else {
                continue
            }
            if containsInlineImage(in: cfData as Data) {
                return true
            }
        }
        return false
    }

    /// Find a BI operator outside PDF strings, comments, and names. Returning
    /// as soon as the operator is found is intentional: the page renderer is
    /// the faithful fallback, so there is no need to parse the binary payload
    /// after ID here.
    private static func containsInlineImage(in data: Data) -> Bool {
        let bytes = Array(data)
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            if isPDFWhitespace(byte) {
                index += 1
                continue
            }
            if byte == 0x25 { // % comment
                index += 1
                while index < bytes.count,
                      bytes[index] != 0x0A,
                      bytes[index] != 0x0D {
                    index += 1
                }
                continue
            }
            if byte == 0x28 { // literal string
                skipPDFLiteralString(bytes, index: &index)
                continue
            }
            if byte == 0x3C { // hex string or dictionary opener
                if index + 1 < bytes.count, bytes[index + 1] == 0x3C {
                    index += 2
                } else {
                    skipPDFHexString(bytes, index: &index)
                }
                continue
            }
            if byte == 0x2F { // name object, including /BI
                index += 1
                while index < bytes.count,
                      !isPDFWhitespace(bytes[index]),
                      !isPDFDelimiter(bytes[index]) {
                    index += 1
                }
                continue
            }
            if isPDFDelimiter(byte) {
                index += 1
                continue
            }

            let start = index
            while index < bytes.count,
                  !isPDFWhitespace(bytes[index]),
                  !isPDFDelimiter(bytes[index]) {
                index += 1
            }
            if index - start == 2,
               bytes[start] == 0x42,
               bytes[start + 1] == 0x49 { // BI
                return true
            }
        }
        return false
    }

    private static func isPDFWhitespace(_ byte: UInt8) -> Bool {
        byte == 0 || byte == 9 || byte == 10 || byte == 12 || byte == 13 || byte == 32
    }

    private static func isPDFDelimiter(_ byte: UInt8) -> Bool {
        byte == 0x28 || byte == 0x29 || byte == 0x3C || byte == 0x3E
            || byte == 0x5B || byte == 0x5D || byte == 0x7B || byte == 0x7D
            || byte == 0x2F || byte == 0x25
    }

    private static func skipPDFLiteralString(
        _ bytes: [UInt8],
        index: inout Int
    ) {
        index += 1
        var depth = 1
        while index < bytes.count, depth > 0 {
            switch bytes[index] {
            case 0x5C: // escaped character
                index += min(2, bytes.count - index)
            case 0x28:
                depth += 1
                index += 1
            case 0x29:
                depth -= 1
                index += 1
            default:
                index += 1
            }
        }
    }

    private static func skipPDFHexString(
        _ bytes: [UInt8],
        index: inout Int
    ) {
        index += 1
        while index < bytes.count {
            let byte = bytes[index]
            index += 1
            if byte == 0x3E { // >
                break
            }
        }
    }

    fileprivate static func appendImage(
        scanner: CGPDFScannerRef,
        context: ScanContext
    ) {
        guard context.result.images.count < maxImageOccurrencesPerPage else {
            context.result.hasUnsupportedImage = true
            return
        }
        var namePointer: UnsafePointer<CChar>?
        guard CGPDFScannerPopName(scanner, &namePointer),
              let namePointer else {
            context.result.hasUnsupportedImage = true
            return
        }
        let name = String(cString: namePointer)
        guard let object = CGPDFContentStreamGetResource(
            context.contentStream,
            "XObject",
            name
        ) else {
            context.result.hasUnsupportedImage = true
            return
        }
        guard CGPDFObjectGetType(object) == .stream else {
            return
        }

        var stream: CGPDFStreamRef?
        guard CGPDFObjectGetValue(object, .stream, &stream),
              let stream,
              let dictionary = CGPDFStreamGetDictionary(stream) else {
            context.result.hasUnsupportedImage = true
            return
        }

        var subtype: UnsafePointer<CChar>?
        guard CGPDFDictionaryGetName(dictionary, "Subtype", &subtype),
              let subtype else {
            context.result.hasUnsupportedImage = true
            return
        }
        let subtypeName = String(cString: subtype)
        if subtypeName == "Form" {
            // Form XObjects can contain nested images, masks, and arbitrary
            // vector graphics. Core Graphics does not expose a cheap, safe
            // recursive walk here, so preserve the composed page visually.
            context.result.hasUnsupportedImage = true
            return
        }
        guard subtypeName == "Image" else {
            return
        }

        let cachedImageData: ScanContext.CachedImageData
        if let cached = context.imageDataCache[stream] {
            cachedImageData = cached
        } else {
            if context.rejectedImageStreams.contains(stream) {
                context.result.hasUnsupportedImage = true
                return
            }

            // Reject obviously oversized encoded streams before asking Core
            // Graphics to inflate them. The decoded-size check below still
            // applies because a small Flate stream can expand substantially.
            var encodedLength: CGPDFInteger = 0
            if CGPDFDictionaryGetInteger(dictionary, "Length", &encodedLength),
               encodedLength > CGPDFInteger(maxRawImageBytesPerPage) {
                context.rejectedImageStreams.insert(stream)
                context.result.hasUnsupportedImage = true
                return
            }

            var format = CGPDFDataFormat.raw
            guard let cfData = CGPDFStreamCopyData(stream, &format) else {
                context.rejectedImageStreams.insert(stream)
                context.result.hasUnsupportedImage = true
                return
            }
            let data = cfData as Data
            let (nextRawBytes, overflow) = context.result.rawImageBytes
                .addingReportingOverflow(data.count)
            guard !overflow, nextRawBytes <= maxRawImageBytesPerPage else {
                context.rejectedImageStreams.insert(stream)
                context.result.hasUnsupportedImage = true
                return
            }
            context.result.rawImageBytes = nextRawBytes
            let cached = ScanContext.CachedImageData(data: data, format: format)
            context.imageDataCache[stream] = cached
            cachedImageData = cached
        }

        var width: CGPDFInteger = 0
        var height: CGPDFInteger = 0
        var bits: CGPDFInteger = 8
        guard CGPDFDictionaryGetInteger(dictionary, "Width", &width),
              CGPDFDictionaryGetInteger(dictionary, "Height", &height),
              width > 0,
              height > 0 else {
            context.result.hasUnsupportedImage = true
            return
        }
        _ = CGPDFDictionaryGetInteger(dictionary, "BitsPerComponent", &bits)

        var colorSpacePointer: UnsafePointer<CChar>?
        let colorSpaceName: String?
        if CGPDFDictionaryGetName(dictionary, "ColorSpace", &colorSpacePointer),
           let colorSpacePointer {
            colorSpaceName = String(cString: colorSpacePointer)
        } else {
            colorSpaceName = nil
        }

        var softMask: CGPDFObjectRef?
        let hasSoftMask = CGPDFDictionaryGetObject(dictionary, "SMask", &softMask)

        context.result.images.append(
            RawImage(
                stream: stream,
                data: cachedImageData.data,
                format: cachedImageData.format,
                width: Int(width),
                height: Int(height),
                bitsPerComponent: Int(bits),
                colorSpaceName: colorSpaceName,
                hasSoftMask: hasSoftMask
            )
        )
    }

    private static func decode(rawImage: RawImage) -> CGImage? {
        // Decoding only the base image would silently discard transparency or
        // a soft mask. Rendering the page is a more faithful fallback.
        guard !rawImage.hasSoftMask else {
            return nil
        }
        if rawImage.format == .jpegEncoded {
            guard let source = CGImageSourceCreateWithData(rawImage.data as CFData, nil) else {
                return nil
            }
            return CGImageSourceCreateImageAtIndex(source, 0, nil)
        }

        guard rawImage.bitsPerComponent == 8,
              rawImage.width > 0,
              rawImage.height > 0 else {
            return nil
        }

        let components: Int
        let colorSpace: CGColorSpace
        switch rawImage.colorSpaceName?.lowercased() {
        case "devicegray", "calgray":
            components = 1
            colorSpace = CGColorSpaceCreateDeviceGray()
        case "devicergb", "calrgb":
            components = 3
            colorSpace = CGColorSpaceCreateDeviceRGB()
        default:
            return nil
        }

        let rowByteResult = rawImage.width.multipliedReportingOverflow(by: components)
        let pixelByteResult = rawImage.width.multipliedReportingOverflow(by: rawImage.height)
        guard !rowByteResult.overflow, !pixelByteResult.overflow else {
            return nil
        }
        let expectedByteResult = pixelByteResult.partialValue
            .multipliedReportingOverflow(by: components)
        guard !expectedByteResult.overflow,
              rawImage.data.count >= expectedByteResult.partialValue else {
            return nil
        }

        let bitsPerPixel = components * rawImage.bitsPerComponent
        guard let provider = CGDataProvider(data: rawImage.data as CFData) else {
            return nil
        }
        return CGImage(
            width: rawImage.width,
            height: rawImage.height,
            bitsPerComponent: rawImage.bitsPerComponent,
            bitsPerPixel: bitsPerPixel,
            bytesPerRow: rowByteResult.partialValue,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    static func encode(
        image: CGImage,
        maxPixelDimension: Int
    ) -> (data: Data, mimeType: String)? {
        let resized = resizedImage(image, maxPixelDimension: maxPixelDimension)
        let flattened = flatten(image: resized)
        var quality = jpegQuality
        var encoded = jpegData(image: flattened, quality: quality)
        while let data = encoded,
              data.count > ChatAttachment.maxImageByteCount,
              quality > 0.55 {
            quality -= 0.08
            encoded = jpegData(image: flattened, quality: quality)
        }
        guard let encoded,
              !encoded.isEmpty,
              encoded.count <= ChatAttachment.maxImageByteCount else {
            return nil
        }
        return (encoded, "image/jpeg")
    }

    private static func resizedImage(_ image: CGImage, maxPixelDimension: Int) -> CGImage {
        let largest = max(image.width, image.height)
        guard largest > maxPixelDimension, maxPixelDimension > 0 else {
            return image
        }
        let scale = CGFloat(maxPixelDimension) / CGFloat(largest)
        let width = max(1, Int((CGFloat(image.width) * scale).rounded()))
        let height = max(1, Int((CGFloat(image.height) * scale).rounded()))
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return image
        }
        context.interpolationQuality = .high
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }

    private static func flatten(image: CGImage) -> CGImage {
        guard image.alphaInfo != .none,
              image.alphaInfo != .noneSkipFirst,
              image.alphaInfo != .noneSkipLast else {
            return image
        }
        let width = image.width
        let height = image.height
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return image
        }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }

    private static func jpegData(image: CGImage, quality: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data as CFMutableData,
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
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        return data as Data
    }

    static func render(page: PDFPage) -> CGImage? {
        guard let pageRef = page.pageRef else {
            return nil
        }
        let bounds = page.bounds(for: .mediaBox)
        guard bounds.width > 0, bounds.height > 0 else {
            return nil
        }
        let scale = min(
            CGFloat(maxRenderedPixelDimension) / max(bounds.width, bounds.height),
            2.0
        )
        let width = max(1, Int((bounds.width * scale).rounded()))
        let height = max(1, Int((bounds.height * scale).rounded()))
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        let targetRect = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(targetRect)
        context.concatenate(
            pageRef.getDrawingTransform(
                .mediaBox,
                rect: targetRect,
                rotate: 0,
                preserveAspectRatio: true
            )
        )
        context.drawPDFPage(pageRef)
        return context.makeImage()
    }
}

private func pdfDoOperatorCallback(
    _ scanner: CGPDFScannerRef,
    _ info: UnsafeMutableRawPointer?
) {
    guard let info else { return }
    let context = Unmanaged<PDFDocumentExtractor.ScanContext>
        .fromOpaque(info)
        .takeUnretainedValue()
    PDFDocumentExtractor.appendImage(scanner: scanner, context: context)
}

private func pdfInlineImageOperatorCallback(
    _ scanner: CGPDFScannerRef,
    _ info: UnsafeMutableRawPointer?
) {
    guard let info else { return }
    let context = Unmanaged<PDFDocumentExtractor.ScanContext>
        .fromOpaque(info)
        .takeUnretainedValue()
    context.result.inlineImageEncountered = true
}

private func pdfFillOperatorCallback(
    _ scanner: CGPDFScannerRef,
    _ info: UnsafeMutableRawPointer?
) {
    guard let info else { return }
    let context = Unmanaged<PDFDocumentExtractor.ScanContext>
        .fromOpaque(info)
        .takeUnretainedValue()
    context.result.fillOperatorCount += 1
    if context.path.isThinRulePath {
        // Thin filled rectangles are how many LaTeX/table generators draw
        // rules. They should not turn an otherwise textual table into a full
        // page image merely because there are several rows or columns.
    } else {
        context.result.complexFillOperatorCount += 1
    }
    context.path.reset()
}

private func pdfShadingOperatorCallback(
    _ scanner: CGPDFScannerRef,
    _ info: UnsafeMutableRawPointer?
) {
    guard let info else { return }
    let context = Unmanaged<PDFDocumentExtractor.ScanContext>
        .fromOpaque(info)
        .takeUnretainedValue()
    // A shading pattern is a visual paint operation even when no path was
    // built immediately before it.
    context.result.fillOperatorCount += 1
    context.result.complexFillOperatorCount += 1
}

private func pdfFillStrokeOperatorCallback(
    _ scanner: CGPDFScannerRef,
    _ info: UnsafeMutableRawPointer?
) {
    guard let info else { return }
    let context = Unmanaged<PDFDocumentExtractor.ScanContext>
        .fromOpaque(info)
        .takeUnretainedValue()
    context.result.fillOperatorCount += 1
    if context.path.isThinRulePath {
        // See the comment in pdfFillOperatorCallback.
    } else {
        context.result.complexFillOperatorCount += 1
    }
    context.result.strokeOperatorCount += 1
    if context.path.hasGeometry
        && (context.path.hasCurve
            || !context.path.allSegmentsAxisAligned
            || !context.path.isThinRulePath) {
        context.result.complexStrokeOperatorCount += 1
    }
    context.path.reset()
}

private func pdfStrokeOperatorCallback(
    _ scanner: CGPDFScannerRef,
    _ info: UnsafeMutableRawPointer?
) {
    guard let info else { return }
    let context = Unmanaged<PDFDocumentExtractor.ScanContext>
        .fromOpaque(info)
        .takeUnretainedValue()
    context.result.strokeOperatorCount += 1
    if context.path.hasGeometry
        && (context.path.hasCurve
            || !context.path.allSegmentsAxisAligned
            || !context.path.isThinRulePath) {
        context.result.complexStrokeOperatorCount += 1
    }
    context.path.reset()
}

private func popPDFNumber(_ scanner: CGPDFScannerRef) -> CGFloat? {
    var value: CGPDFReal = 0
    guard CGPDFScannerPopNumber(scanner, &value) else {
        return nil
    }
    return CGFloat(value)
}

private func pdfMoveToOperatorCallback(
    _ scanner: CGPDFScannerRef,
    _ info: UnsafeMutableRawPointer?
) {
    guard let info,
          let y = popPDFNumber(scanner),
          let x = popPDFNumber(scanner) else {
        return
    }
    let context = Unmanaged<PDFDocumentExtractor.ScanContext>
        .fromOpaque(info)
        .takeUnretainedValue()
    context.path.move(to: CGPoint(x: x, y: y))
}

private func pdfLineToOperatorCallback(
    _ scanner: CGPDFScannerRef,
    _ info: UnsafeMutableRawPointer?
) {
    guard let info,
          let y = popPDFNumber(scanner),
          let x = popPDFNumber(scanner) else {
        return
    }
    let context = Unmanaged<PDFDocumentExtractor.ScanContext>
        .fromOpaque(info)
        .takeUnretainedValue()
    context.path.line(to: CGPoint(x: x, y: y))
}

private func pdfCurveOperatorCallback(
    _ scanner: CGPDFScannerRef,
    _ info: UnsafeMutableRawPointer?
) {
    guard let info else { return }
    // c has six operands; v and y have four. The endpoint is the last pair,
    // but the path is classified as curved regardless of the exact endpoint.
    var values: [CGFloat] = []
    values.reserveCapacity(6)
    while let value = popPDFNumber(scanner) {
        values.append(value)
        if values.count == 6 { break }
    }
    let context = Unmanaged<PDFDocumentExtractor.ScanContext>
        .fromOpaque(info)
        .takeUnretainedValue()
    if values.count == 6 || values.count == 4 {
        context.path.curve(to: CGPoint(x: values[1], y: values[0]))
    } else {
        // Even a malformed/unsupported curve is safer treated as complex
        // vector content than silently omitted.
        context.path.hasGeometry = true
        context.path.hasCurve = true
        context.path.allSegmentsAxisAligned = false
        context.path.onlyThinRectangles = false
    }
}

private func pdfRectangleOperatorCallback(
    _ scanner: CGPDFScannerRef,
    _ info: UnsafeMutableRawPointer?
) {
    guard let info,
          let height = popPDFNumber(scanner),
          let width = popPDFNumber(scanner),
          let y = popPDFNumber(scanner),
          let x = popPDFNumber(scanner) else {
        return
    }
    let context = Unmanaged<PDFDocumentExtractor.ScanContext>
        .fromOpaque(info)
        .takeUnretainedValue()
    context.path.rectangle(x: x, y: y, width: width, height: height)
}

private func pdfClosePathOperatorCallback(
    _ scanner: CGPDFScannerRef,
    _ info: UnsafeMutableRawPointer?
) {
    guard let info else { return }
    let context = Unmanaged<PDFDocumentExtractor.ScanContext>
        .fromOpaque(info)
        .takeUnretainedValue()
    context.path.close()
}

private func pdfEndPathOperatorCallback(
    _ scanner: CGPDFScannerRef,
    _ info: UnsafeMutableRawPointer?
) {
    guard let info else { return }
    let context = Unmanaged<PDFDocumentExtractor.ScanContext>
        .fromOpaque(info)
        .takeUnretainedValue()
    context.path.reset()
}
