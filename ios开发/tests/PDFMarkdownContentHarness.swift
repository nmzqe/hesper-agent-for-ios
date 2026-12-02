import Foundation

// Minimal mirrors required to compile the production ChatMessage.swift in
// isolation. The app build uses the authoritative definitions in
// AppSettings.swift; this harness intentionally exercises no encoding logic.
// 2026-11-18 第 207 条第二轮：附件代码已从 ChatMessage.swift 搬到 ChatAttachment.swift、
// TextAttachmentDecoder.swift，编码定义从 AppSettings.swift 搬到 TextEncodingSettings.swift。
// 这个测试拆之前就单独编译不过（缺 PDFDocumentExtractor 等），平时不跑，只改了这几行注释。
enum TextEncodingParsingMode: String, Codable, Sendable { case automatic, manual }
enum TextEncodingAutomaticScope: String, Codable, Sendable { case common, wide, broad, custom }

enum TextFileEncodingCategory: String, CaseIterable, Sendable {
    case unicode, simplifiedChinese, traditionalChinese, japanese, korean
    case westernEuropean, centralEuropean, cyrillic, greekAndTurkish
    case middleEastern, southeastAsian
}

enum TextFileEncoding: String, Codable, CaseIterable, Hashable, Sendable {
    case utf8, utf16LittleEndian, utf16BigEndian, utf32LittleEndian, utf32BigEndian
    case gb18030, gbk, gb2312, big5, big5HKSCS, shiftJIS, eucJP, iso2022JP
    case eucKR, cp949, windows1252, iso8859_1, macRoman, windows1250, iso8859_2
    case windows1257, windows1251, iso8859_5, koi8R, windows1253, iso8859_7
    case windows1254, iso8859_9, windows1255, iso8859_8, windows1256, iso8859_6
    case windows1258, iso8859_11

    var category: TextFileEncodingCategory {
        switch self {
        case .utf8, .utf16LittleEndian, .utf16BigEndian, .utf32LittleEndian, .utf32BigEndian:
            return .unicode
        case .gb18030, .gbk, .gb2312: return .simplifiedChinese
        case .big5, .big5HKSCS: return .traditionalChinese
        case .shiftJIS, .eucJP, .iso2022JP: return .japanese
        case .eucKR, .cp949: return .korean
        case .windows1252, .iso8859_1, .macRoman: return .westernEuropean
        case .windows1250, .iso8859_2, .windows1257: return .centralEuropean
        case .windows1251, .iso8859_5, .koi8R: return .cyrillic
        case .windows1253, .iso8859_7, .windows1254, .iso8859_9: return .greekAndTurkish
        case .windows1255, .iso8859_8, .windows1256, .iso8859_6: return .middleEastern
        case .windows1258, .iso8859_11: return .southeastAsian
        }
    }

    var isUnicode: Bool { category == .unicode }
    static let legacyEncodings = Set(allCases.filter { !$0.isUnicode })
    static let commonLegacyEncodings = legacyEncodings
    static let wideLegacyEncodings = legacyEncodings
}

struct TextEncodingSettings: Codable, Equatable, Sendable {
    var mode: TextEncodingParsingMode = .automatic
    var automaticScope: TextEncodingAutomaticScope = .broad
    var customLegacyEncodings = TextFileEncoding.legacyEncodings
    var manualEncoding: TextFileEncoding = .utf8

    var automaticCandidateEncodings: [TextFileEncoding] { TextFileEncoding.allCases }
    static let defaults = TextEncodingSettings()
}

@main
struct PDFMarkdownContentHarness {
    static func main() throws {
        var passed = 0
        let sourceID = UUID()
        let source = ChatAttachment(
            id: sourceID,
            kind: .file,
            filename: "report_[draft].pdf",
            mimeType: "application/pdf",
            byteCount: 128,
            base64Data: Data("%PDF-fixture".utf8).base64EncodedString(),
            representationNotes: "合成解析说明",
            localPDFMarkdownPages: [
                "## 第 1 页\n\n第一页正文",
                "## 第 2 页\n\n第二页正文"
            ]
        )
        let imagePayload = Data("synthetic-image".utf8).base64EncodedString()
        let pageTwo = ChatAttachment(
            kind: .image,
            filename: "page-2.jpg",
            mimeType: "image/jpeg",
            byteCount: 15,
            base64Data: imagePayload,
            derivedFromAttachmentID: sourceID,
            sourcePDFPageNumber: 2,
            sourcePDFSequence: 2
        )
        let pageOne = ChatAttachment(
            kind: .image,
            filename: "page-1.jpg",
            mimeType: "image/jpeg",
            byteCount: 15,
            base64Data: imagePayload,
            derivedFromAttachmentID: sourceID,
            sourcePDFPageNumber: 1,
            sourcePDFSequence: 1
        )

        let assembly = try requireValue(
            PDFMarkdownContentAssembler.assemble(
                baseText: "请总结这个文件",
                sourcePDFs: [source],
                archivedAttachments: [source, pageTwo, pageOne],
                allowedPDFDerivedImageIDs: [pageOne.id, pageTwo.id],
                maxMarkdownCharacters: 20_000
            ),
            "有 PDF 时应生成有序内容"
        )
        try check(assembly.blocks.first == .text("请总结这个文件"), "用户正文应保持在最前", &passed)
        try check(assembly.documentText.contains("# PDF：report\\_\\[draft\\].pdf"), "文件名应安全写入 Markdown", &passed)
        try check(assembly.documentText.contains("## 第 1 页"), "应生成第一页 Markdown 标题", &passed)
        try check(assembly.documentText.contains("## 第 2 页"), "应生成第二页 Markdown 标题", &passed)
        try check(!assembly.documentText.contains("synthetic-image"), "Markdown 不应内嵌图片字节", &passed)
        try check(!assembly.documentText.contains("file://"), "Markdown 不应包含本地图片路径", &passed)

        let attachmentOrder = assembly.blocks.compactMap { block -> UUID? in
            guard case let .attachment(attachment) = block else { return nil }
            return attachment.id
        }
        try check(attachmentOrder == [pageOne.id, pageTwo.id], "图片应按页码和 PDF 序号排列", &passed)
        let pageOneTextIndex = try indexContaining("第一页正文", in: assembly.blocks)
        let pageOneImageIndex = try indexOfAttachment(pageOne.id, in: assembly.blocks)
        let pageTwoTextIndex = try indexContaining("第二页正文", in: assembly.blocks)
        let pageTwoImageIndex = try indexOfAttachment(pageTwo.id, in: assembly.blocks)
        try check(
            pageOneTextIndex < pageOneImageIndex
                && pageOneImageIndex < pageTwoTextIndex
                && pageTwoTextIndex < pageTwoImageIndex,
            "应形成第一页文字→第一页图片→第二页文字→第二页图片",
            &passed
        )

        let textOnly = try requireValue(
            PDFMarkdownContentAssembler.assemble(
                baseText: "只发文字",
                sourcePDFs: [source],
                archivedAttachments: [source, pageOne, pageTwo],
                allowedPDFDerivedImageIDs: [],
                maxMarkdownCharacters: 20_000
            ),
            "文本协议也应得到 Markdown"
        )
        try check(
            textOnly.blocks.allSatisfy {
                if case .attachment = $0 { return false }
                return true
            },
            "图片能力未确认时不得产生图片块",
            &passed
        )
        try check(textOnly.documentText.contains("视觉项未发送"), "无图降级必须明确说明", &passed)

        let encoded = try JSONEncoder().encode(source)
        let decoded = try JSONDecoder().decode(ChatAttachment.self, from: encoded)
        try check(decoded.localPDFMarkdownPages == source.localPDFMarkdownPages, "页 Markdown 应随附件 Codable 往返", &passed)
        try check(
            PDFMarkdownContentAssembler.assemble(
                baseText: "普通文本",
                sourcePDFs: [],
                archivedAttachments: [],
                allowedPDFDerivedImageIDs: [],
                maxMarkdownCharacters: 20_000
            ).map { _ in false } ?? true,
            "没有 PDF 时组装器必须完全不介入",
            &passed
        )

        if CommandLine.arguments.count > 1 {
            let pdfData = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
            let legacy = ChatAttachment(
                kind: .file,
                filename: "legacy.pdf",
                mimeType: "application/pdf",
                byteCount: pdfData.count,
                base64Data: pdfData.base64EncodedString()
            )
            let rebuilt = legacy.resolvedLocalPDFMarkdownPages(maxCharacters: 60_000)
            try check(!rebuilt.isEmpty, "旧消息应能从本地 PDF 重建页 Markdown", &passed)
            try check(rebuilt[0].hasPrefix("## 第 1 页"), "旧消息重建也应使用 Markdown 页标题", &passed)

            let extraction = try requireValue(
                PDFDocumentExtractor.extract(data: pdfData),
                "正式 PDF 提取器应能读取三图夹具"
            )
            try check(
                extraction.pages.count == extraction.pageCount,
                "正式提取器应为每个 PDF 页面生成 Markdown",
                &passed
            )
            try check(extraction.visuals.count == 3, "三图夹具应提取三张真实图片", &passed)

            let extractedSource = ChatAttachment(
                kind: .file,
                filename: "real-three-images.pdf",
                mimeType: "application/pdf",
                byteCount: pdfData.count,
                base64Data: pdfData.base64EncodedString(),
                localPDFMarkdownPages: extraction.pages.map(\.markdown)
            )
            let extractedVisuals = extraction.visuals.map { visual in
                ChatAttachment(
                    kind: .image,
                    filename: "real-three-images-p\(visual.pageNumber)-v\(visual.sequence).jpg",
                    mimeType: visual.mimeType,
                    byteCount: visual.data.count,
                    base64Data: visual.data.base64EncodedString(),
                    derivedFromAttachmentID: extractedSource.id,
                    sourcePDFPageNumber: visual.pageNumber,
                    sourcePDFSequence: visual.sequence
                )
            }
            let extractedAssembly = try requireValue(
                PDFMarkdownContentAssembler.assemble(
                    baseText: "检查真实三图顺序",
                    sourcePDFs: [extractedSource],
                    archivedAttachments: [extractedSource] + Array(extractedVisuals.reversed()),
                    allowedPDFDerivedImageIDs: Set(extractedVisuals.map(\.id)),
                    maxMarkdownCharacters: 60_000
                ),
                "正式提取结果应能组装成模型输入块"
            )
            let actualVisualOrder = extractedAssembly.blocks.compactMap { block -> UUID? in
                guard case let .attachment(attachment) = block else { return nil }
                return attachment.id
            }
            let expectedVisualOrder = extractedVisuals
                .sorted {
                    ($0.sourcePDFSequence ?? .max) < ($1.sourcePDFSequence ?? .max)
                }
                .map(\.id)
            try check(
                actualVisualOrder == expectedVisualOrder,
                "正式提取的三张图片应按 PDF 序号发送",
                &passed
            )

            let firstPageTextIndex = try indexContaining("Page 1 order", in: extractedAssembly.blocks)
            let secondPageTextIndex = try indexContaining("Second page", in: extractedAssembly.blocks)
            let firstPageImageIndices = try extractedVisuals
                .filter { $0.sourcePDFPageNumber == 1 }
                .map { try indexOfAttachment($0.id, in: extractedAssembly.blocks) }
            let secondPageImageIndices = try extractedVisuals
                .filter { $0.sourcePDFPageNumber == 2 }
                .map { try indexOfAttachment($0.id, in: extractedAssembly.blocks) }
            try check(
                firstPageImageIndices.allSatisfy { firstPageTextIndex < $0 && $0 < secondPageTextIndex }
                    && secondPageImageIndices.allSatisfy { secondPageTextIndex < $0 },
                "正式三图夹具应保持第一页文字/图片→第二页文字/图片",
                &passed
            )
            try check(
                extractedAssembly.blocks.allSatisfy { block in
                    guard case let .attachment(attachment) = block else { return true }
                    return !attachment.isPDFAttachment
                },
                "模型输入块不得包含 PDF 原文件",
                &passed
            )
            try check(
                extractedAssembly.blocks.allSatisfy { block in
                    guard case let .text(text) = block else { return true }
                    return !text.contains("file://")
                        && !extractedVisuals.contains { text.contains($0.base64Data) }
                },
                "真实组装文字不得包含本地路径或图片 Base64",
                &passed
            )
        }

        let expected = CommandLine.arguments.count > 1 ? 20 : 12
        guard passed == expected else {
            throw HarnessError.failed("断言计数不一致：\(passed)/\(expected)")
        }
        print("PDFMarkdownContentHarness: \(passed)/\(expected) passed")
    }

    private static func indexContaining(
        _ text: String,
        in blocks: [ModelInputContentBlock]
    ) throws -> Int {
        try requireValue(
            blocks.firstIndex {
                guard case let .text(value) = $0 else { return false }
                return value.contains(text)
            },
            "缺少文字块：\(text)"
        )
    }

    private static func indexOfAttachment(
        _ id: UUID,
        in blocks: [ModelInputContentBlock]
    ) throws -> Int {
        try requireValue(
            blocks.firstIndex {
                guard case let .attachment(attachment) = $0 else { return false }
                return attachment.id == id
            },
            "缺少图片块：\(id)"
        )
    }

    private static func check(
        _ condition: @autoclosure () -> Bool,
        _ message: String,
        _ passed: inout Int
    ) throws {
        guard condition() else {
            throw HarnessError.failed(message)
        }
        passed += 1
        print("PASS: \(message)")
    }

    private static func requireValue<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw HarnessError.failed(message) }
        return value
    }
}

private enum HarnessError: Error, CustomStringConvertible {
    case failed(String)

    var description: String {
        switch self {
        case let .failed(message): return message
        }
    }
}
