import Foundation

/// Protocol-neutral model input. API clients translate these blocks into
/// their native text/image structures; image bytes are never embedded into a
/// Markdown string or exposed through a local file URL.
enum ModelInputContentBlock: Equatable, Sendable {
    case text(String)
    case attachment(ChatAttachment)
}

struct PDFMarkdownContentAssembly: Sendable {
    /// Includes the caller-provided base text followed by page-level PDF
    /// Markdown and any real derived images that are allowed on this request.
    let blocks: [ModelInputContentBlock]
    /// PDF-only text representation, without the caller's original message.
    /// This is used by transcript fallbacks and text-only protocols.
    let documentText: String
}

/// Builds a stable page-level representation from a local source PDF and its
/// separately persisted derived visuals. The source PDF itself is deliberately
/// absent from the returned blocks.
enum PDFMarkdownContentAssembler {
    static func assemble(
        baseText: String,
        sourcePDFs: [ChatAttachment],
        archivedAttachments: [ChatAttachment],
        allowedPDFDerivedImageIDs: Set<UUID>,
        representationNotes: [UUID: String] = [:],
        maxMarkdownCharacters: Int
    ) -> PDFMarkdownContentAssembly? {
        guard !sourcePDFs.isEmpty else { return nil }

        var blocks: [ModelInputContentBlock] = []
        var documentTextParts: [String] = []
        var remainingMarkdownCharacters = max(0, maxMarkdownCharacters)

        let trimmedBaseText = baseText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedBaseText.isEmpty {
            blocks.append(.text(trimmedBaseText))
        }

        func appendStructuralText(_ rawText: String) {
            let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            blocks.append(.text(text))
            documentTextParts.append(text)
        }

        func appendBudgetedMarkdown(_ rawText: String) {
            let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, remainingMarkdownCharacters > 0 else { return }
            if text.count <= remainingMarkdownCharacters {
                blocks.append(.text(text))
                documentTextParts.append(text)
                remainingMarkdownCharacters -= text.count
                return
            }
            let prefix = String(text.prefix(remainingMarkdownCharacters))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let bounded = prefix + "\n\n> PDF Markdown 已达到本地字符预算，后续文字未继续加入。"
            blocks.append(.text(bounded))
            documentTextParts.append(bounded)
            remainingMarkdownCharacters = 0
        }

        for source in sourcePDFs {
            appendStructuralText(
                """
                # PDF：\(escapedMarkdownText(source.displayName))

                > 原 PDF 仅保存在本地；以下内容由本地解析为 Markdown 文字和按页视觉块。
                """
            )

            let allDerived = archivedAttachments
                .filter { $0.isPDFDerivedImage && $0.derivedFromAttachmentID == source.id }
                .sorted(by: visualOrder)
            let derivedByPage = Dictionary(grouping: allDerived) {
                max(0, $0.sourcePDFPageNumber ?? 0)
            }
            let pages = source.resolvedLocalPDFMarkdownPages(
                maxCharacters: maxMarkdownCharacters
            )
            var pageNumberSet = Set(derivedByPage.keys.filter { $0 > 0 })
            if !pages.isEmpty {
                pageNumberSet.formUnion(1...pages.count)
            }
            let pageNumbers = pageNumberSet.sorted()

            if pageNumbers.isEmpty {
                appendStructuralText(
                    "## PDF 内容不可用\n\n> 没有可读取的页级 Markdown 或视觉内容。"
                )
            }

            for pageNumber in pageNumbers {
                if pages.indices.contains(pageNumber - 1) {
                    appendBudgetedMarkdown(pages[pageNumber - 1])
                } else {
                    appendStructuralText(
                        "## 第 \(pageNumber) 页\n\n> 本页没有可用的本地文字表示。"
                    )
                }
                appendVisuals(
                    derivedByPage[pageNumber] ?? [],
                    pageDescription: "第 \(pageNumber) 页",
                    allowedIDs: allowedPDFDerivedImageIDs,
                    blocks: &blocks,
                    documentTextParts: &documentTextParts
                )
            }

            if let unpositioned = derivedByPage[0], !unpositioned.isEmpty {
                appendStructuralText("## 页码未知的视觉内容")
                appendVisuals(
                    unpositioned,
                    pageDescription: "页码未知",
                    allowedIDs: allowedPDFDerivedImageIDs,
                    blocks: &blocks,
                    documentTextParts: &documentTextParts
                )
            }

            let note = representationNotes[source.id] ?? source.representationNotes
            if let note = note?.trimmingCharacters(in: .whitespacesAndNewlines),
               !note.isEmpty {
                let boundedNote = note.count > 4_000
                    ? String(note.prefix(4_000)) + "…"
                    : note
                appendStructuralText("> PDF 本地解析说明：\(boundedNote)")
            }
        }

        return PDFMarkdownContentAssembly(
            blocks: blocks,
            documentText: documentTextParts.joined(separator: "\n\n")
        )
    }

    private static func appendVisuals(
        _ visuals: [ChatAttachment],
        pageDescription: String,
        allowedIDs: Set<UUID>,
        blocks: inout [ModelInputContentBlock],
        documentTextParts: inout [String]
    ) {
        var omittedCount = 0
        for (index, visual) in visuals.enumerated() {
            guard allowedIDs.contains(visual.id), visual.isAvailable else {
                omittedCount += 1
                continue
            }
            let sequence = visual.sourcePDFSequence ?? index + 1
            let label = "**\(pageDescription)视觉 \(sequence)：真实图片紧随其后。**"
            blocks.append(.text(label))
            documentTextParts.append(label)
            blocks.append(.attachment(visual))
        }
        if omittedCount > 0 {
            let note = "> \(pageDescription)有 \(omittedCount) 个视觉项未发送：当前请求格式、模型图片能力、三轮历史窗口或本地图片可用性不允许发送。"
            blocks.append(.text(note))
            documentTextParts.append(note)
        }
    }

    private static func visualOrder(_ lhs: ChatAttachment, _ rhs: ChatAttachment) -> Bool {
        let lhsPage = lhs.sourcePDFPageNumber ?? Int.max
        let rhsPage = rhs.sourcePDFPageNumber ?? Int.max
        if lhsPage != rhsPage { return lhsPage < rhsPage }
        let lhsSequence = lhs.sourcePDFSequence ?? Int.max
        let rhsSequence = rhs.sourcePDFSequence ?? Int.max
        if lhsSequence != rhsSequence { return lhsSequence < rhsSequence }
        return lhs.id.uuidString < rhs.id.uuidString
    }

    private static func escapedMarkdownText(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "[", with: "\\[")
            .replacingOccurrences(of: "]", with: "\\]")
            .replacingOccurrences(of: "*", with: "\\*")
            .replacingOccurrences(of: "_", with: "\\_")
            .replacingOccurrences(of: "#", with: "\\#")
    }
}
