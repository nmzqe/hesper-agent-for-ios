// 附件：内容放在哪、附件本身、从附件里取文字（PDF、Word、压缩包）（第 207 条第二轮从 ChatMessage.swift 原样搬来）。

import CryptoKit
import CoreFoundation
import Foundation
import NaturalLanguage
import PDFKit
import UniformTypeIdentifiers
import zlib

/// 附件的内容放在哪（第 46 条，2026-10-27 用户："照片 我觉得可以算到150mb的三段式体系里面 超了删"）：
/// 长对话里 46 张照片的 base64 一直挂在消息上，占了 125 MB。刚加进来、还没存盘的放在内存里；存盘写好并核对过以后
/// 放掉内存里那份，只记文件，显示（缩略图做不出来时）、发送、核对时再读，读完不留。
///
/// 同一个附件的各份拷贝（界面上的消息、交给数据库存的那份）共用一个，存盘后一起改成从文件读。内容本身不会变：
/// 换内容就换一个新的（`ChatAttachment.base64Data` 的 set）。同一份内容万一存进了几个对话的文件夹（现在没有这种路子，
/// 防着），都记着，读的时候哪个读得到用哪个，删了一个对话不影响别处那份。
final class ChatAttachmentContent: @unchecked Sendable {
    private let lock = NSLock()
    private var inline: String?
    private var files: [URL] = []
    /// 核对过内容和这个摘要对得上（`ChatAttachment.isAvailable`），内容不会变，记一次就够。
    private var verifiedDigest: String?
    /// 开头像不像 PDF（`ChatAttachment.isPDFAttachment`，每次拼请求都要问），看一次就记住。
    private var pdfHeaderFound: Bool?

    init(base64: String) { inline = base64 }
    init(file: URL) { files = [file] }

    #if DEBUG
    /// 回归用：从文件读过几次整份内容（看存盘、读库、显示是不是真的不读）。
    nonisolated(unsafe) static var regressionFileReads = 0
    #endif

    private var snapshot: (inline: String?, files: [URL]) {
        lock.lock(); defer { lock.unlock() }
        return (inline, files)
    }

    /// 没有内容（放进对话文件夹的、丢了的）。不读文件。
    var isEmpty: Bool {
        let (inline, files) = snapshot
        return inline?.isEmpty ?? files.isEmpty
    }

    var isInMemory: Bool { snapshot.inline != nil }

    /// 原始字节：在文件里的直接读，读不到返回 nil（当丢了处理）。
    var data: Data? {
        let (inline, files) = snapshot
        if let inline { return Data(base64Encoded: inline) }
        #if DEBUG
        Self.regressionFileReads += 1
        #endif
        for file in files.reversed() {
            if let data = try? Data(contentsOf: file) { return data }
        }
        return nil
    }

    var base64: String {
        if let inline = snapshot.inline { return inline }
        return data?.base64EncodedString() ?? ""
    }

    func looksLikePDF() -> Bool {
        lock.lock()
        if let pdfHeaderFound { lock.unlock(); return pdfHeaderFound }
        lock.unlock()
        let found = prefix(ChatAttachment.pdfHeaderScanByteCount).map(ChatAttachment.dataLooksLikePDF) ?? false
        lock.lock(); pdfHeaderFound = found; lock.unlock()
        return found
    }

    /// 开头几个字节（认 PDF 用），在文件里的只读这么多。
    private func prefix(_ count: Int) -> Data? {
        let (inline, files) = snapshot
        if let inline {
            // 每 3 个字节 4 个字符，按 4 个一组截。
            let characters = min(inline.utf8.count, (count + 2) / 3 * 4) / 4 * 4
            return Data(base64Encoded: String(inline.prefix(characters)), options: [.ignoreUnknownCharacters])
        }
        for file in files.reversed() {
            guard let handle = try? FileHandle(forReadingFrom: file) else { continue }
            defer { try? handle.close() }
            if let data = try? handle.read(upToCount: count) { return data }
        }
        return nil
    }

    /// 内容和摘要对得上。对上一次就记住；在文件里的要读一遍。
    func matches(digest: String) -> Bool {
        lock.lock()
        if verifiedDigest == digest { lock.unlock(); return true }
        lock.unlock()
        let text = base64
        guard let data = Data(base64Encoded: text), !data.isEmpty, ChatAttachment.digest(text) == digest else { return false }
        lock.lock(); verifiedDigest = digest; lock.unlock()
        return true
    }

    /// 这份内容写进了这个文件并核对过（数据库存盘时调）：放掉内存里那份。
    func stored(at file: URL) {
        lock.lock(); defer { lock.unlock() }
        inline = nil
        if !files.contains(file) { files.append(file) }
    }
}

struct ChatAttachment: Identifiable, Codable, Equatable, Sendable {
    /// 原文件上限（单个 10MB、一次合计 25MB）是管手机解析的，第 79 条没动（用户："大小不变"）。图片原图也按 10MB 收，再压到下面的上限。
    static let maxAttachmentByteCount = 10 * 1024 * 1024
    /// 发出去的单张图上限（百炼 dashscope 地址更小，见 AttachmentLimits）。PDF 里取出的图、浏览器截图也按它压。
    static let maxImageByteCount = AttachmentLimits.defaultImageBytes
    /// 第 79 条以前单张图收到 4MB。已经在对话里的图按这个数：照旧带原图、能重发、view_earlier_image 能取，不因为新上限变成占位或报错。
    static let maxHistoryImageByteCount = 4 * 1024 * 1024
    static let maxPendingByteCount = 25 * 1024 * 1024
    /// 第 79 条（2026-10-24 用户："不要截断了"，第一次发和以后成了旧消息一样）：附件文字不再截（原来这次 24 万、历史 6 万）。
    /// 太长交给发之前按模型能读的量算（AttachmentLimitReport），下面两个上限留着只是为了不改各处的调用。
    static let maxPromptTextFallbackCharacterCount = Int.max
    static let maxTranscriptTextFallbackCharacterCount = Int.max
    private static let pdfHeader = Data("%PDF-".utf8)
    static let pdfHeaderScanByteCount = 2_048
    private static let commonTextFileExtensions: Set<String> = [
        "txt", "md", "markdown", "csv", "tsv", "json", "jsonl", "xml",
        "yaml", "yml", "toml", "ini", "conf", "cfg", "log", "sql",
        "swift", "kt", "java", "c", "h", "m", "mm", "cpp", "hpp",
        "py", "js", "ts", "tsx", "jsx", "html", "css", "sh", "zsh",
        "bash", "fish", "rb", "rs", "go", "php", "r", "tex"
    ]

    var id: UUID
    var kind: ChatAttachmentKind
    var filename: String
    var mimeType: String
    var byteCount: Int
    var isMissing: Bool
    var textEncoding: TextFileEncoding?
    /// 存过盘的附件每次取都从文件读，热的地方（界面、每次发送都要过一遍的检查）用 `hasContent`、`rawData`、`isAvailable`。
    var base64Data: String {
        get { content.base64 }
        set {
            content = ChatAttachmentContent(base64: newValue)
            contentDigest = Self.digest(newValue)
        }
    }
    private(set) var content: ChatAttachmentContent
    private(set) var contentDigest: String
    /// Non-nil only for a local visual extracted from a source PDF. The
    /// source PDF itself remains a separate attachment and is never replaced
    /// in the persisted message.
    var derivedFromAttachmentID: UUID?
    var sourcePDFPageNumber: Int?
    var sourcePDFSequence: Int?
    /// Explanations produced by the local parser (for example, an inline
    /// image fallback or a missing PDF text layer). Keeping this on the source
    /// attachment makes first-send and retry requests use the same honest
    /// representation even after the composer has been cleared.
    var representationNotes: String?
    /// Per-page Markdown produced by the local PDF parser. Images remain
    /// separate attachments; this array stores text only and lets first send,
    /// retry and history rebuild the same page/image order without rereading
    /// the source PDF. Legacy messages leave it nil and use a local fallback.
    var localPDFMarkdownPages: [String]?
    /// 第 83 条（10-26 用户："开启agent模式就不要解析了 直接丢到文件夹让ai读"、"agent模式下不对文档大小做限制"）：
    /// 不为 nil 时原文件在这个对话的文件夹里，叫这个名字；消息里不带内容（base64Data 为空、不算丢失），
    /// 发给模型的只有一句"已放进对话文件夹"（`folderNote`），AI 要看内容用文件工具读。
    var folderFileName: String?

    init(
        id: UUID = UUID(),
        kind: ChatAttachmentKind,
        filename: String,
        mimeType: String,
        byteCount: Int,
        base64Data: String,
        isMissing: Bool = false,
        textEncoding: TextFileEncoding? = nil,
        contentDigest: String? = nil,
        derivedFromAttachmentID: UUID? = nil,
        sourcePDFPageNumber: Int? = nil,
        sourcePDFSequence: Int? = nil,
        representationNotes: String? = nil,
        localPDFMarkdownPages: [String]? = nil,
        folderFileName: String? = nil,
        storedContent: ChatAttachmentContent? = nil
    ) {
        self.id = id
        self.kind = kind
        self.filename = filename
        self.mimeType = mimeType
        self.byteCount = byteCount
        self.isMissing = isMissing
        self.textEncoding = textEncoding
        // 数据库读出来的附件给 `storedContent`（只记文件），`base64Data` 传空、摘要用存着的。
        self.content = storedContent ?? ChatAttachmentContent(base64: base64Data)
        self.contentDigest = contentDigest ?? Self.digest(base64Data)
        self.derivedFromAttachmentID = derivedFromAttachmentID
        self.sourcePDFPageNumber = sourcePDFPageNumber
        self.sourcePDFSequence = sourcePDFSequence
        self.representationNotes = representationNotes
        self.localPDFMarkdownPages = localPDFMarkdownPages
        self.folderFileName = folderFileName
    }

    enum CodingKeys: String, CodingKey {
        case id
        case kind
        case filename
        case mimeType
        case byteCount
        case isMissing
        case textEncoding
        case base64Data
        case contentDigest
        case derivedFromAttachmentID
        case sourcePDFPageNumber
        case sourcePDFSequence
        case representationNotes
        case localPDFMarkdownPages
        case folderFileName
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        kind = try container.decode(ChatAttachmentKind.self, forKey: .kind)
        filename = try container.decode(String.self, forKey: .filename)
        mimeType = try container.decode(String.self, forKey: .mimeType)
        byteCount = try container.decode(Int.self, forKey: .byteCount)
        isMissing = try container.decodeIfPresent(Bool.self, forKey: .isMissing) ?? false
        textEncoding = try container.decodeIfPresent(TextFileEncoding.self, forKey: .textEncoding)
        let base64Data = try container.decode(String.self, forKey: .base64Data)
        content = ChatAttachmentContent(base64: base64Data)
        contentDigest = try container.decodeIfPresent(String.self, forKey: .contentDigest)
            ?? Self.digest(base64Data)
        derivedFromAttachmentID = try container.decodeIfPresent(UUID.self, forKey: .derivedFromAttachmentID)
        sourcePDFPageNumber = try container.decodeIfPresent(Int.self, forKey: .sourcePDFPageNumber)
        sourcePDFSequence = try container.decodeIfPresent(Int.self, forKey: .sourcePDFSequence)
        representationNotes = try container.decodeIfPresent(String.self, forKey: .representationNotes)
        localPDFMarkdownPages = try container.decodeIfPresent(
            [String].self,
            forKey: .localPDFMarkdownPages
        )
        folderFileName = try container.decodeIfPresent(String.self, forKey: .folderFileName)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(kind, forKey: .kind)
        try container.encode(filename, forKey: .filename)
        try container.encode(mimeType, forKey: .mimeType)
        try container.encode(byteCount, forKey: .byteCount)
        try container.encode(isMissing, forKey: .isMissing)
        try container.encodeIfPresent(textEncoding, forKey: .textEncoding)
        try container.encode(base64Data, forKey: .base64Data)
        try container.encode(contentDigest, forKey: .contentDigest)
        try container.encodeIfPresent(derivedFromAttachmentID, forKey: .derivedFromAttachmentID)
        try container.encodeIfPresent(sourcePDFPageNumber, forKey: .sourcePDFPageNumber)
        try container.encodeIfPresent(sourcePDFSequence, forKey: .sourcePDFSequence)
        try container.encodeIfPresent(representationNotes, forKey: .representationNotes)
        try container.encodeIfPresent(localPDFMarkdownPages, forKey: .localPDFMarkdownPages)
        try container.encodeIfPresent(folderFileName, forKey: .folderFileName)
    }

    /// 内容按摘要比（摘要跟着内容走），不为了比较去读文件。
    static func == (lhs: ChatAttachment, rhs: ChatAttachment) -> Bool {
        lhs.id == rhs.id && lhs.kind == rhs.kind && lhs.filename == rhs.filename && lhs.mimeType == rhs.mimeType
            && lhs.byteCount == rhs.byteCount && lhs.isMissing == rhs.isMissing && lhs.textEncoding == rhs.textEncoding
            && lhs.contentDigest == rhs.contentDigest && lhs.content.isEmpty == rhs.content.isEmpty
            && lhs.derivedFromAttachmentID == rhs.derivedFromAttachmentID
            && lhs.sourcePDFPageNumber == rhs.sourcePDFPageNumber && lhs.sourcePDFSequence == rhs.sourcePDFSequence
            && lhs.representationNotes == rhs.representationNotes && lhs.localPDFMarkdownPages == rhs.localPDFMarkdownPages
            && lhs.folderFileName == rhs.folderFileName
    }

    static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).lowercaseHex
    }

    var dataURL: String {
        "data:\(mimeType);base64,\(base64Data)"
    }

    var isAvailable: Bool {
        !isMissing && content.matches(digest: contentDigest)
    }

    /// 有没有内容，不读文件。
    var hasContent: Bool { !content.isEmpty }

    /// 原始字节，在文件里的直接读（不经过 base64）。
    var rawData: Data? { content.data }

    var displayName: String {
        filename.isEmpty ? "附件" : filename
    }

    /// 原文件放在对话文件夹里（第 83 条）：不解析、不带内容、不按附件上限算。
    var isInConversationFolder: Bool { folderFileName != nil }

    /// 发给模型的那一句（这次发、以后作为历史都一样）。
    var folderNote: String? {
        guard let folderFileName else { return nil }
        return "[附件“\(folderFileName)”（\(formattedByteCount)）已放进这个对话的文件夹，没有放进消息。要看内容先读文件技能（load_file_skill），再用 read_file / process_files 读。]"
    }

    var isPDFAttachment: Bool {
        // 放进文件夹的不走 PDF 那条路（不解析、不取图）；它的 base64Data 本来就是空的。
        guard folderFileName == nil else { return false }
        let normalizedMIMEType = mimeType
            .split(separator: ";", maxSplits: 1)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
        let metadataMatches = normalizedMIMEType == "application/pdf"
            || URL(fileURLWithPath: displayName).pathExtension.lowercased() == "pdf"
        if kind == .file, metadataMatches {
            return true
        }
        // Do not trust a caller-provided kind/MIME/extension. A renamed PDF
        // must still stay on the local-only route, including legacy messages
        // created before this content check existed. Scan only a small prefix
        // of the payload so ordinary image/history checks remain cheap
        // (a stored attachment reads only that prefix from its file).
        return content.looksLikePDF()
    }

    var isPDFDerivedImage: Bool {
        kind == .image && derivedFromAttachmentID != nil
    }

    var formattedByteCount: String {
        ByteCountFormatter.string(fromByteCount: Int64(byteCount), countStyle: .file)
    }

    var isPlainTextAttachment: Bool {
        guard kind == .file else { return false }
        let fileExtension = URL(fileURLWithPath: displayName).pathExtension.lowercased()
        if Self.commonTextFileExtensions.contains(fileExtension) {
            return true
        }
        if UTType(filenameExtension: fileExtension)?.conforms(to: .text) == true {
            return true
        }
        let normalizedMIMEType = mimeType
            .split(separator: ";", maxSplits: 1)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
        return normalizedMIMEType.hasPrefix("text/")
    }

    var supportsLocalDocumentTextExtraction: Bool {
        guard folderFileName == nil else { return false }
        if isPDFAttachment { return true }
        guard kind == .file else { return false }
        if isPlainTextAttachment { return true }
        switch URL(fileURLWithPath: displayName).pathExtension.lowercased() {
        case "docx", "rtf":
            return true
        default:
            return false
        }
    }

    /// Content-based PDF detection used as a defense-in-depth backstop for
    /// renamed or incorrectly typed files. PDF headers are required near the
    /// beginning of the file (the spec allows a small binary prefix), so a
    /// bounded prefix is sufficient and avoids decoding a whole attachment.
    static func dataLooksLikePDF(_ data: Data) -> Bool {
        data.prefix(pdfHeaderScanByteCount).range(of: pdfHeader) != nil
    }
}

extension ChatAttachment {
    var textFallback: String? {
        guard folderFileName == nil else { return nil }
        let trimmedFilename = filename.trimmingCharacters(in: .whitespacesAndNewlines)
        let fileExtension = URL(fileURLWithPath: trimmedFilename.isEmpty ? filename : trimmedFilename)
            .pathExtension
            .lowercased()

        guard let data = rawData else {
            return nil
        }

        // A legacy or incorrectly typed attachment can still contain a PDF.
        // Recognize it by bytes before applying the ordinary file-only
        // fallbacks, so callers never need to trust the imported kind.
        if isPDFAttachment {
            return pdfTextFallback(for: data)
        }

        guard kind == .file else {
            return nil
        }

        if let text = plainTextFallback(for: data) {
            return text
        }

        switch fileExtension {
        case "docx":
            return docxTextFallback(for: data)
        case "rtf":
            return attributedTextFallback(for: data, documentType: .rtf)
        default:
            return nil
        }
    }

    func extractedText(maxCharacters: Int) -> String? {
        guard let text = textFallback?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else {
            return nil
        }

        guard maxCharacters > 0, text.count > maxCharacters else {
            return text
        }

        let excerpt = String(text.prefix(maxCharacters))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return """
        \(excerpt)

        [附件内容过长，已截断至前 \(maxCharacters) 个字符。]
        """
    }

    func extractedTextSection(maxCharacters: Int) -> String? {
        guard let extractedText = extractedText(maxCharacters: maxCharacters) else {
            return nil
        }

        return """
        [附件: \(displayName), \(mimeType), \(formattedByteCount)]
        [附件正文开始]
        \(extractedText)
        [附件正文结束]
        """
    }

    private func plainTextFallback(for data: Data) -> String? {
        guard isPlainTextAttachment else {
            return nil
        }

        let decodedText: String?
        if let textEncoding {
            decodedText = TextAttachmentDecoder.decode(data: data, using: textEncoding)
        } else {
            switch TextAttachmentDecoder.decode(data: data, settings: .defaults) {
            case let .decoded(result):
                decodedText = result.text
            case .failed:
                decodedText = nil
            }
        }

        let text = decodedText?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? nil : text
    }

    private func attributedTextFallback(for data: Data, documentType: NSAttributedString.DocumentType) -> String? {
        let options: [NSAttributedString.DocumentReadingOptionKey: Any] = [
            .documentType: documentType
        ]

        guard let attributedString = try? NSAttributedString(
            data: data,
            options: options,
            documentAttributes: nil
        ) else {
            return nil
        }

        let text = attributedString.string.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    private func pdfTextFallback(for data: Data) -> String? {
        let text = resolvedLocalPDFMarkdownPages(
            sourceData: data,
            maxCharacters: Self.maxPromptTextFallbackCharacterCount
        )
            .joined(separator: "\n\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// Return the parser-persisted page Markdown when available. Older
    /// messages are rebuilt from their local PDF bytes using the same heading
    /// and scan-page wording. The result never contains image bytes or local
    /// file URLs.
    func resolvedLocalPDFMarkdownPages(maxCharacters: Int) -> [String] {
        let sourceData = rawData
        return resolvedLocalPDFMarkdownPages(
            sourceData: sourceData,
            maxCharacters: maxCharacters
        )
    }

    private func resolvedLocalPDFMarkdownPages(
        sourceData: Data?,
        maxCharacters: Int
    ) -> [String] {
        if let stored = localPDFMarkdownPages, !stored.isEmpty {
            return boundedPDFMarkdownPages(stored, maxCharacters: maxCharacters)
        }
        guard let sourceData,
              let document = PDFDocument(data: sourceData),
              document.pageCount > 0 else {
            return []
        }
        return boundedPDFMarkdownPages(Self.localPDFMarkdownPages(document: document), maxCharacters: maxCharacters)
    }

    /// 每页一段"## 第 N 页"加这页的文字；对话文件夹里的 PDF 用 read_file 读文字时也用它（第 83 条，没文字的页换一句话）。
    static func localPDFMarkdownPages(
        document: PDFDocument,
        emptyPageNote: String = "> 本页没有可提取的文字层；如有视觉内容，将以真实图片块紧随本页。"
    ) -> [String] {
        var pages: [String] = []
        pages.reserveCapacity(document.pageCount)
        for pageIndex in 0..<document.pageCount {
            let pageText = document.page(at: pageIndex)?.string?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let body = pageText.isEmpty ? emptyPageNote : pageText
            pages.append("## 第 \(pageIndex + 1) 页\n\n\(body)")
        }
        return pages
    }

    private func boundedPDFMarkdownPages(
        _ pages: [String],
        maxCharacters: Int
    ) -> [String] {
        guard maxCharacters > 0 else { return [] }
        var remaining = maxCharacters
        var result: [String] = []
        result.reserveCapacity(pages.count)

        for (index, rawPage) in pages.enumerated() {
            let page = rawPage.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !page.isEmpty else {
                result.append("## 第 \(index + 1) 页\n\n> 本页没有可用的本地文字表示。")
                continue
            }
            guard remaining > 0 else {
                result.append(
                    "## 第 \(index + 1) 页\n\n> PDF 文字内容已达到本地字符预算，本页文字未继续加入模型上下文。"
                )
                continue
            }
            if page.count <= remaining {
                result.append(page)
                remaining -= page.count
            } else {
                let prefix = String(page.prefix(remaining))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                result.append(
                    prefix
                        + "\n\n> PDF 文字内容过长，已按本地字符预算截断。"
                )
                remaining = 0
            }
        }
        return result
    }

    private func docxTextFallback(for data: Data) -> String? {
        guard let documentData = Self.zipEntryData(named: "word/document.xml", in: data) else {
            return nil
        }

        let parser = WordDocumentTextParser()
        let xmlParser = XMLParser(data: documentData)
        xmlParser.delegate = parser
        guard xmlParser.parse() else {
            return nil
        }

        let text = parser.text
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// 压缩包里某一项解开后的内容（docx、pptx、xlsx 都是 zip）；第 97 条 AI 写出的 Office 文件也用它检查能不能打开。
    static func zipEntry(named name: String, in zipData: Data) -> Data? { zipEntryData(named: name, in: zipData) }

    private static func zipEntryData(named targetName: String, in zipData: Data) -> Data? {
        guard let centralDirectory = centralDirectory(in: zipData) else {
            return nil
        }

        var offset = centralDirectory.offset
        let endOffset = centralDirectory.offset + centralDirectory.size

        while offset + 46 <= endOffset, offset + 46 <= zipData.count {
            guard readUInt32LE(from: zipData, at: offset) == 0x0201_4B50,
                  let compressionMethod = readUInt16LE(from: zipData, at: offset + 10),
                  let compressedSize = readUInt32LE(from: zipData, at: offset + 20),
                  let uncompressedSize = readUInt32LE(from: zipData, at: offset + 24),
                  let filenameLength = readUInt16LE(from: zipData, at: offset + 28),
                  let extraLength = readUInt16LE(from: zipData, at: offset + 30),
                  let commentLength = readUInt16LE(from: zipData, at: offset + 32),
                  let localHeaderOffset = readUInt32LE(from: zipData, at: offset + 42) else {
                return nil
            }

            let filenameStart = offset + 46
            let filenameEnd = filenameStart + Int(filenameLength)
            guard filenameEnd <= zipData.count,
                  let filename = String(data: zipData[filenameStart..<filenameEnd], encoding: .utf8) else {
                return nil
            }

            if filename == targetName {
                return localFileData(
                    in: zipData,
                    offset: Int(localHeaderOffset),
                    compressionMethod: compressionMethod,
                    compressedSize: Int(compressedSize),
                    uncompressedSize: Int(uncompressedSize)
                )
            }

            offset += 46 + Int(filenameLength) + Int(extraLength) + Int(commentLength)
        }

        return nil
    }

    private static func centralDirectory(in zipData: Data) -> (offset: Int, size: Int)? {
        let minimumEOCDSize = 22
        guard zipData.count >= minimumEOCDSize else {
            return nil
        }

        let maxCommentLength = 65_535
        let searchStart = max(0, zipData.count - minimumEOCDSize - maxCommentLength)

        for offset in stride(from: zipData.count - minimumEOCDSize, through: searchStart, by: -1) {
            guard readUInt32LE(from: zipData, at: offset) == 0x0605_4B50,
                  let size = readUInt32LE(from: zipData, at: offset + 12),
                  let directoryOffset = readUInt32LE(from: zipData, at: offset + 16) else {
                continue
            }

            let directoryOffsetInt = Int(directoryOffset)
            let sizeInt = Int(size)
            guard directoryOffsetInt >= 0,
                  sizeInt >= 0,
                  directoryOffsetInt + sizeInt <= zipData.count else {
                return nil
            }
            return (directoryOffsetInt, sizeInt)
        }

        return nil
    }

    private static func localFileData(
        in zipData: Data,
        offset: Int,
        compressionMethod: UInt16,
        compressedSize: Int,
        uncompressedSize: Int
    ) -> Data? {
        guard offset + 30 <= zipData.count,
              readUInt32LE(from: zipData, at: offset) == 0x0403_4B50,
              let filenameLength = readUInt16LE(from: zipData, at: offset + 26),
              let extraLength = readUInt16LE(from: zipData, at: offset + 28) else {
            return nil
        }

        let dataStart = offset + 30 + Int(filenameLength) + Int(extraLength)
        let dataEnd = dataStart + compressedSize
        guard dataStart >= 0, dataEnd <= zipData.count else {
            return nil
        }

        let compressedData = zipData[dataStart..<dataEnd]
        switch compressionMethod {
        case 0:
            return Data(compressedData)
        case 8:
            return inflateRawDeflate(Data(compressedData), uncompressedSize: uncompressedSize)
        default:
            return nil
        }
    }

    private static func inflateRawDeflate(_ data: Data, uncompressedSize: Int) -> Data? {
        guard !data.isEmpty else {
            return Data()
        }

        var stream = z_stream()
        let initStatus = inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard initStatus == Z_OK else {
            return nil
        }
        defer {
            inflateEnd(&stream)
        }

        let outputCapacity = max(uncompressedSize, 1)
        var output = Data(count: outputCapacity)
        let status = data.withUnsafeBytes { inputBuffer -> Int32 in
            guard let inputBase = inputBuffer.baseAddress else {
                return Z_DATA_ERROR
            }

            return output.withUnsafeMutableBytes { outputBuffer -> Int32 in
                guard let outputBase = outputBuffer.baseAddress else {
                    return Z_MEM_ERROR
                }

                stream.next_in = UnsafeMutablePointer<Bytef>(
                    mutating: inputBase.assumingMemoryBound(to: Bytef.self)
                )
                stream.avail_in = uInt(data.count)
                stream.next_out = outputBase.assumingMemoryBound(to: Bytef.self)
                stream.avail_out = uInt(outputCapacity)
                return inflate(&stream, Z_FINISH)
            }
        }

        guard status == Z_STREAM_END else {
            return nil
        }

        output.count = output.count - Int(stream.avail_out)
        return output
    }

    private static func readUInt16LE(from data: Data, at offset: Int) -> UInt16? {
        guard offset >= 0, offset + 2 <= data.count else {
            return nil
        }

        return UInt16(data[offset])
            | UInt16(data[offset + 1]) << 8
    }

    private static func readUInt32LE(from data: Data, at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else {
            return nil
        }

        return UInt32(data[offset])
            | UInt32(data[offset + 1]) << 8
            | UInt32(data[offset + 2]) << 16
            | UInt32(data[offset + 3]) << 24
    }
}

private final class WordDocumentTextParser: NSObject, XMLParserDelegate {
    private var chunks: [String] = []
    private var isReadingText = false

    var text: String {
        normalized(chunks.joined())
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let name = qName ?? elementName
        if isElement(name, named: "t") {
            isReadingText = true
        } else if isElement(name, named: "tab") {
            chunks.append(" ")
        } else if isElement(name, named: "br") || isElement(name, named: "cr") {
            chunks.append("\n")
        }
    }

    func parser(
        _ parser: XMLParser,
        foundCharacters string: String
    ) {
        if isReadingText {
            chunks.append(string)
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let name = qName ?? elementName
        if isElement(name, named: "t") {
            isReadingText = false
        } else if isElement(name, named: "p") {
            chunks.append("\n")
        }
    }

    private func isElement(_ elementName: String, named localName: String) -> Bool {
        elementName == localName || elementName.hasSuffix(":\(localName)")
    }

    private func normalized(_ text: String) -> String {
        text
            .components(separatedBy: .newlines)
            .map { line in
                line
                    .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            .joined(separator: "\n")
            .replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
    }
}
