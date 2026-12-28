// 第 319 条：PDF 转 Word 的"认版面"那一半。原料（PDFWordReader 读出的字、线、底色、图片、图形）→ Word 文档（DocxDocument）。
// 一页里先拿掉页眉页脚，再认表格（有线的按线、只有横线的三线表按字的对齐分列）、图表和公式（截成图），
// 剩下的字拼成行，按空白分栏，栏里按行距、缩进、字号拼成段落，认标题、列表、对齐、上下标、下划线、底色、链接；
// 图片放在原来的高度，旁边有字的按页面位置浮动。每页一节（纸张、页边距照原文），分栏的那段是同一页里的连续节。

import Foundation
import CoreGraphics
import PDFKit

struct PDFWordOptions {
    /// 认字（扫描页）：传入整页画面，返回一行一行的字和位置（左上角原点、磅）。nil 就不认。
    var recognizeText: ((CGImage, CGSize) -> [(text: String, rect: CGRect)])?
}

struct PDFWordReport {
    var pageCount = 0
    var tableCount = 0
    var imageCount = 0
    var formulaImageCount = 0
    var figureImageCount = 0
    var scannedPages: [Int] = []
    var columnPages: [Int] = []
    var notes: [String] = []
}

/// 一行（其实是一段连着的字：中间隔得太远的会拆开）。
struct PDFWordLine {
    var glyphs: [PDFWordGlyph]
    var rect: CGRect
    var size: CGFloat
    var baseline: CGFloat
    var text: String { PDFWordLayout.text(of: glyphs) }
    var minX: CGFloat { rect.minX }
    var maxX: CGFloat { rect.maxX }
}

enum PDFWordLayout {
    // MARK: - 入口

    static func convert(document: PDFDocument, options: PDFWordOptions, title: String?, report: inout PDFWordReport,
                        cancelled: () -> Bool = { false }) -> DocxDocument? {
        var pages: [PDFWordPage] = []
        for index in 0..<document.pageCount {
            if cancelled() { return nil }
            guard let page = document.page(at: index) else { continue }
            var read = PDFWordReader.read(page: page, index: index)
            if isScanned(read), let recognize = options.recognizeText {
                ocr(&read, page: page, recognize: recognize)
                report.scannedPages.append(index + 1)
            }
            pages.append(read)
        }
        report.pageCount = document.pageCount
        guard !pages.isEmpty else { return nil }
        let stats = DocumentStats(pages: pages)
        let furniture = detectFurniture(pages: pages)
        var docx = DocxDocument()
        docx.title = title
        docx.defaultFont = stats.latinFont
        docx.defaultEastAsiaFont = stats.eastAsiaFont
        docx.defaultSize = stats.bodySize
        docx.header = furniture.header
        docx.footer = furniture.footer
        var builders: [PDFWordPageBuilder] = []
        for page in pages {
            if cancelled() { return nil }
            var builder = PDFWordPageBuilder(page: page, pdfPage: document.page(at: page.index), stats: stats, removed: furniture.removed[page.index] ?? [])
            builder.prepare(report: &report)
            builders.append(builder)
        }
        // 连着的、纸张一样大、不分栏的几页用同一个版心（各页版心的并集），中间用分页，不用分节。
        var frames: [CGRect?] = Array(repeating: nil, count: builders.count)
        var start = 0
        while start < builders.count {
            guard builders[start].sharesFrame else { start += 1; continue }
            var end = start
            while end + 1 < builders.count, builders[end + 1].sharesFrame, builders[end + 1].page.size == builders[start].page.size { end += 1 }
            let frame = builders[start...end].reduce(CGRect.null) { $0.union($1.content) }
            for index in start...end { frames[index] = frame }
            start = end + 1
        }
        let headerDistance = builders.compactMap(\.headerTop).min()
        let footerDistance = builders.compactMap(\.footerBottom).min()
        var sections: [(blocks: [DocxBlock], section: DocxSection)] = []
        for index in builders.indices {
            if cancelled() { return nil }
            builders[index].finish(frame: frames[index], headerDistance: headerDistance, footerDistance: footerDistance, report: &report)
            for (number, part) in builders[index].sections.enumerated() {
                // 和上一页最后一节设置一样：接着写，这页第一段"段前分页"。
                if number == 0, var last = sections.last {
                    var previous = last.section, current = part.section
                    previous.startsNewPage = true; current.startsNewPage = true
                    if previous == current {
                        var blocks = part.blocks
                        if case .paragraph(var first) = blocks.first {
                            first.pageBreakBefore = true
                            blocks[0] = .paragraph(first)
                        } else {
                            var breaker = DocxParagraph(exactLineHeight: 1)
                            breaker.pageBreakBefore = true
                            blocks.insert(.paragraph(breaker), at: 0)
                        }
                        last.blocks += blocks
                        sections[sections.count - 1] = last
                        continue
                    }
                }
                sections.append(part)
            }
        }
        if let last = sections.popLast() {
            for (blocks, section) in sections {
                docx.blocks += blocks
                docx.blocks.append(.sectionEnd(section))
            }
            docx.blocks += last.blocks
            docx.finalSection = last.section
        }
        if !furniture.headerText.isEmpty || !furniture.footerText.isEmpty {
            report.notes.append("每页重复的页眉页脚放进了 Word 的页眉页脚\(furniture.hasPageNumber ? "，页码换成了会自动编号的页码" : "")。")
        }
        return docx
    }

    // MARK: - 扫描页

    static func isScanned(_ page: PDFWordPage) -> Bool {
        let area = page.size.width * page.size.height
        guard area > 0 else { return false }
        let pictureArea = page.pictures.reduce(CGFloat(0)) { $0 + $1.rect.intersection(CGRect(origin: .zero, size: page.size)).pdfWordArea }
        let visibleText = page.glyphs.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }.count
        return visibleText < 8 && pictureArea > area * 0.5
    }

    private static func ocr(_ page: inout PDFWordPage, page pdfPage: PDFPage,
                            recognize: (CGImage, CGSize) -> [(text: String, rect: CGRect)]) {
        let scale = min(3.0, 3_000 / max(page.size.width, page.size.height))
        guard let image = PDFWordRender.render(page: pdfPage, scale: scale) else { return }
        let lines = recognize(image, page.size)
        var glyphs: [PDFWordGlyph] = []
        var index = 0
        for line in lines {
            let characters = Array(line.text)
            guard !characters.isEmpty, line.rect.width > 0 else { continue }
            // 每个字平分这一行的宽（中文一个字占满格，英文窄一些：按宽度权重分）。
            let weights = characters.map { isWide($0) ? 1.0 : 0.55 }
            let total = weights.reduce(0, +)
            var x = line.rect.minX
            let size = max(6, (line.rect.height * 0.82).rounded())
            for (offset, character) in characters.enumerated() {
                let width = line.rect.width * CGFloat(weights[offset] / total)
                defer { x += width; index += 1 }
                if character == " " { continue }
                glyphs.append(PDFWordGlyph(text: String(character), rect: CGRect(x: x, y: line.rect.minY, width: width, height: line.rect.height),
                                           fontName: isWide(character) ? "SimSun" : "Times New Roman", size: size, bold: false, italic: false,
                                           color: nil, index: index, spaceBefore: offset > 0 && characters[offset - 1] == " ", isMath: false))
            }
            index += 1
        }
        page.glyphs = glyphs
        // 原来的扫描图留着（放在这页字的后面），文字是认出来的。
        page.scanImages = page.pictures
        page.pictures = []
    }

    static func isWide(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        let value = scalar.value
        return (0x2E80...0x9FFF).contains(value) || (0xAC00...0xD7AF).contains(value) || (0xF900...0xFAFF).contains(value)
            || (0xFF00...0xFFEF).contains(value) || (0x3000...0x303F).contains(value) || (0x20000...0x2FFFF).contains(value)
    }

    // MARK: - 页眉页脚

    struct Furniture {
        var header: [DocxParagraph]?
        var footer: [DocxParagraph]?
        var headerText = ""
        var footerText = ""
        var hasPageNumber = false
        /// 每页要拿掉的行（按字的位置）。
        var removed: [Int: [CGRect]] = [:]
    }

    /// 页面最上面、最下面那一两行：多数页都有（数字换成 # 以后一样）的算页眉页脚；只有页码的也算页脚。
    static func detectFurniture(pages: [PDFWordPage]) -> Furniture {
        var furniture = Furniture()
        guard pages.count >= 2 else { return furniture }
        struct Candidate { var page: Int; var line: PDFWordLine; var key: String }
        var tops: [Candidate] = [], bottoms: [Candidate] = []
        for page in pages {
            let lines = buildLines(page.glyphs)
            guard !lines.isEmpty else { continue }
            let sorted = lines.sorted { $0.rect.minY < $1.rect.minY }
            let band = page.size.height * 0.1
            if let first = sorted.first, first.rect.maxY < band, sorted.count > 1 {
                for line in sorted where abs(line.rect.minY - first.rect.minY) < 2 {
                    tops.append(Candidate(page: page.index, line: line, key: furnitureKey(line.text)))
                }
            }
            if let last = sorted.last, last.rect.minY > page.size.height - band, sorted.count > 1 {
                for line in sorted where abs(line.rect.maxY - last.rect.maxY) < 2 {
                    bottoms.append(Candidate(page: page.index, line: line, key: furnitureKey(line.text)))
                }
            }
        }
        func pick(_ candidates: [Candidate]) -> (paragraphs: [DocxParagraph], text: String, number: Bool, removed: [Int: [CGRect]])? {
            var byKey: [String: [Candidate]] = [:]
            for candidate in candidates { byKey[candidate.key, default: []].append(candidate) }
            let threshold = max(2, Int((Double(pages.count) * 0.5).rounded(.up)))
            let chosen = byKey.filter { Set($0.value.map(\.page)).count >= threshold }
            guard !chosen.isEmpty else { return nil }
            var removed: [Int: [CGRect]] = [:]
            var paragraphs: [DocxParagraph] = []
            var number = false
            var texts: [String] = []
            for (key, list) in chosen.sorted(by: { ($0.value.first?.line.minX ?? 0) < ($1.value.first?.line.minX ?? 0) }) {
                for candidate in list { removed[candidate.page, default: []].append(candidate.line.rect) }
                guard let sample = list.first else { continue }
                let pageWidth = pages.first { $0.index == sample.page }?.size.width ?? 595
                var paragraph = DocxParagraph()
                let center = sample.line.rect.midX
                paragraph.alignment = abs(center - pageWidth / 2) < pageWidth * 0.08 ? .center : (center > pageWidth * 0.6 ? .right : .left)
                let style = runStyle(for: sample.line.glyphs.first!)
                if key.contains("#") {
                    // 有页码：数字换成 PAGE 域，别的字照抄（"第 # 页"）。
                    number = true
                    let pieces = key.components(separatedBy: "#")
                    for (offset, piece) in pieces.enumerated() {
                        if !piece.isEmpty { paragraph.inlines.append(.text(piece, style)) }
                        if offset < pieces.count - 1 {
                            paragraph.inlines.append(offset == 0 ? .pageNumber(style) : .text("", style))
                        }
                    }
                } else {
                    paragraph.inlines.append(.text(sample.line.text, style))
                }
                texts.append(sample.line.text)
                paragraphs.append(paragraph)
            }
            return (paragraphs, texts.joined(separator: " "), number, removed)
        }
        if let header = pick(tops) {
            furniture.header = header.paragraphs
            furniture.headerText = header.text
            furniture.hasPageNumber = furniture.hasPageNumber || header.number
            for (page, rects) in header.removed { furniture.removed[page, default: []] += rects }
        }
        if let footer = pick(bottoms) {
            furniture.footer = footer.paragraphs
            furniture.footerText = footer.text
            furniture.hasPageNumber = furniture.hasPageNumber || footer.number
            for (page, rects) in footer.removed { furniture.removed[page, default: []] += rects }
        }
        // 页眉下面、页脚上面每页都有的横线：放成 Word 页眉的下框线、页脚的上框线。
        var ruleHits: [String: (pages: Set<Int>, rule: PDFWordRule, top: Bool, rects: [Int: CGRect])] = [:]
        for page in pages {
            let band = page.size.height * 0.1
            for rule in page.rules where rule.isHorizontal && rule.rect.height <= 2.5 && rule.rect.width >= page.size.width * 0.2 {
                let top = rule.rect.midY < band, bottom = rule.rect.midY > page.size.height - band
                guard top || bottom else { continue }
                let key = "\(Int((rule.rect.minX / 3).rounded()))-\(Int((rule.rect.maxX / 3).rounded()))-\(Int((rule.rect.midY / 3).rounded()))"
                var entry = ruleHits[key] ?? ([], rule, top, [:])
                entry.pages.insert(page.index)
                entry.rects[page.index] = rule.rect
                ruleHits[key] = entry
            }
        }
        let ruleThreshold = max(2, Int((Double(pages.count) * 0.5).rounded(.up)))
        for entry in ruleHits.values where entry.pages.count >= ruleThreshold {
            let border = DocxBorder(width: max(0.25, entry.rule.rect.height), color: entry.rule.color)
            if entry.top {
                if furniture.header == nil { furniture.header = [DocxParagraph()] }
                furniture.header![furniture.header!.count - 1].borderBottom = border
            } else {
                if furniture.footer == nil { furniture.footer = [DocxParagraph()] }
                furniture.footer![0].borderTop = border
            }
            for (page, rect) in entry.rects { furniture.removed[page, default: []].append(rect) }
        }
        return furniture
    }

    /// 页眉页脚比较用：页码那串数字换成 #（只换一处：第一串数字；"x / y" 的总页数保留原样）。
    static func furnitureKey(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard let range = trimmed.range(of: "[0-9]+", options: .regularExpression) else { return trimmed }
        // 只有页码样子的才换：整行就是数字、或"第 n 页"、"- n -"、"n / m"、"Page n"。
        let replaced = trimmed.replacingCharacters(in: range, with: "#")
        let pagePatterns = ["^#$", "^第\\s*#\\s*页", "^-\\s*#\\s*-$", "^#\\s*/\\s*[0-9]+$", "^(?i)page\\s*#", "^#\\s*页$", "^—\\s*#\\s*—$"]
        if pagePatterns.contains(where: { replaced.range(of: $0, options: .regularExpression) != nil }) { return replaced }
        return trimmed
    }

    // MARK: - 统计（正文字号、常用字体）

    struct DocumentStats {
        var bodySize: CGFloat = 10.5
        var latinFont = "Times New Roman"
        var eastAsiaFont = "SimSun"
        var headingSizes: [CGFloat] = []

        init(pages: [PDFWordPage]) {
            var sizeCount: [CGFloat: Int] = [:]
            var latin: [String: Int] = [:], eastAsia: [String: Int] = [:]
            for page in pages {
                for glyph in page.glyphs {
                    let size = (glyph.size * 2).rounded() / 2
                    sizeCount[size, default: 0] += 1
                    if let first = glyph.text.first, PDFWordLayout.isWide(first) {
                        eastAsia[glyph.fontName, default: 0] += 1
                    } else {
                        latin[glyph.fontName, default: 0] += 1
                    }
                }
            }
            if let body = sizeCount.max(by: { $0.value < $1.value })?.key, body > 0 { bodySize = body }
            if let font = latin.max(by: { $0.value < $1.value })?.key, !font.isEmpty { latinFont = font }
            if let font = eastAsia.max(by: { $0.value < $1.value })?.key, !font.isEmpty { eastAsiaFont = font }
            let total = sizeCount.values.reduce(0, +)
            // 比正文大 1.5 磅以上、又不是满篇都是的字号，从大到小是标题 1、2、3。
            headingSizes = sizeCount.filter { $0.key >= bodySize + 1.5 && Double($0.value) < Double(total) * 0.3 }
                .keys.sorted(by: >)
        }

        func headingLevel(size: CGFloat, bold: Bool) -> Int? {
            // 不加粗、只比正文大一点的（副标题、说明）不当标题。
            guard bold || size >= bodySize * 1.4 else { return nil }
            let rounded = (size * 2).rounded() / 2
            if let index = headingSizes.firstIndex(where: { abs($0 - rounded) < 0.6 }) { return min(3, index + 1) }
            return nil
        }
    }

    // MARK: - 拼行

    /// 字 → 行（段）：先只按上下位置归行（跟这一行开头那个字的上下范围比，不跟越并越高的整行比，免得两栏错开的行串在一起），
    /// 再按横向空隙拆开：隔开 1.5 个字以上的算两段（分栏的栏缝、表格的列、制表位隔开的字）。
    static let splitGap: CGFloat = 1.5

    static func buildLines(_ glyphs: [PDFWordGlyph]) -> [PDFWordLine] {
        guard !glyphs.isEmpty else { return [] }
        let sorted = glyphs.sorted { a, b in
            let ya = (a.rect.midY * 2).rounded(), yb = (b.rect.midY * 2).rounded()
            return ya == yb ? a.rect.minX < b.rect.minX : ya < yb
        }
        var lines: [[PDFWordGlyph]] = []
        var references: [(minY: CGFloat, maxY: CGFloat, size: CGFloat)] = []
        var open: [Int] = []
        for glyph in sorted {
            let size = max(glyph.size, 1)
            open.removeAll { references[$0].maxY < glyph.rect.minY - size * 2 }
            var best: Int?
            var bestScore: CGFloat = 0
            for candidate in open {
                let reference = references[candidate]
                let overlap = min(reference.maxY, glyph.rect.maxY) - max(reference.minY, glyph.rect.minY)
                let smaller = min(reference.maxY - reference.minY, glyph.rect.height)
                guard smaller > 0 else { continue }
                let small = glyph.size < reference.size * 0.8 || reference.size < glyph.size * 0.8
                guard overlap >= smaller * (small ? 0.3 : 0.5) else { continue }
                let score = overlap / smaller
                if score > bestScore { bestScore = score; best = candidate }
            }
            if let best {
                lines[best].append(glyph)
                if glyph.size > references[best].size + 0.5 {
                    references[best] = (glyph.rect.minY, glyph.rect.maxY, glyph.size)
                }
            } else {
                lines.append([glyph])
                references.append((glyph.rect.minY, glyph.rect.maxY, glyph.size))
                open.append(lines.count - 1)
            }
        }
        var result: [PDFWordLine] = []
        for glyphs in lines {
            let ordered = glyphs.sorted { $0.rect.minX < $1.rect.minX }
            var piece: [PDFWordGlyph] = []
            for glyph in ordered {
                if let last = piece.last {
                    let size = max(last.size, glyph.size, 1)
                    if glyph.rect.minX - last.rect.maxX > size * splitGap {
                        result.append(makeLine(piece))
                        piece = []
                    }
                }
                piece.append(glyph)
            }
            if !piece.isEmpty { result.append(makeLine(piece)) }
        }
        return result.sorted { $0.rect.minY == $1.rect.minY ? $0.rect.minX < $1.rect.minX : $0.rect.minY < $1.rect.minY }
    }

    static func makeLine(_ glyphs: [PDFWordGlyph]) -> PDFWordLine {
        let rect = glyphs.dropFirst().reduce(glyphs[0].rect) { $0.union($1.rect) }
        // 主字号：字数最多的那个字号；基线：主字号那些字的底边中位数。
        var count: [CGFloat: Int] = [:]
        for glyph in glyphs { count[(glyph.size * 2).rounded() / 2, default: 0] += glyph.text.count }
        let size = count.max { $0.value < $1.value }?.key ?? glyphs[0].size
        let bottoms = glyphs.filter { abs($0.size - size) < 0.6 }.map(\.rect.maxY).sorted()
        let baseline = bottoms.isEmpty ? rect.maxY : bottoms[bottoms.count / 2]
        return PDFWordLine(glyphs: glyphs, rect: rect, size: size, baseline: baseline)
    }

    /// 一串字拼成文字：原来有空格的、隔得比较开的西文之间补空格；中文之间不补。
    static func text(of glyphs: [PDFWordGlyph]) -> String {
        var out = ""
        for (offset, glyph) in glyphs.enumerated() {
            if offset > 0, needsSpace(glyphs[offset - 1], glyph) { out += " " }
            out += glyph.text
        }
        return out
    }

    static func needsSpace(_ a: PDFWordGlyph, _ b: PDFWordGlyph) -> Bool {
        let gap = b.rect.minX - a.rect.maxX
        let size = max(min(a.size, b.size), 1)
        let wideA = a.text.first.map(isWide) ?? false, wideB = b.text.first.map(isWide) ?? false
        // PDFKit 的字符串里两字之间原来就隔着空格（而且是挨着的两个字）。
        if b.spaceBefore, b.index > a.index, b.index - a.index <= a.text.utf16.count + 2, gap > -size * 0.1 {
            return true
        }
        if wideA || wideB { return gap > size * 0.9 }
        return gap > size * 0.28
    }

    // MARK: - 样式

    static func runStyle(for glyph: PDFWordGlyph) -> DocxRunStyle {
        var style = DocxRunStyle()
        // 中西文都写同一个字体：同一种字体的中文和数字、字母连成一段，不来回拆。
        style.font = glyph.fontName
        style.eastAsiaFont = glyph.fontName
        style.size = (glyph.size * 2).rounded() / 2
        style.bold = glyph.bold
        style.italic = glyph.italic
        style.color = glyph.color
        return style
    }
}

extension CGRect {
    var pdfWordArea: CGFloat { isNull || isEmpty ? 0 : width * height }
}
