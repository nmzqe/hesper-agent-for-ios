import Foundation
import Markdown

// MARK: - Shared rich-text document model

/// The block tree used by both assistant answers and completed reasoning.
///
/// Parsing lives in this file so the two surfaces cannot quietly drift into
/// different Markdown dialects.  The UI layer in `MessageBubble.swift` only
/// decides how these blocks look and how aggressively a very large document
/// should be materialized.
indirect enum RichMarkdownBlock: Hashable, Sendable, Codable {
    case heading(level: Int, content: [RichMarkdownInline])
    case paragraph([RichMarkdownInline])
    /// One pathological, indivisible source block that is intentionally kept
    /// out of cmark/Swift AST construction. The UI renders it with lazy
    /// TextKit so a multi-megabyte first packet remains readable and copyable
    /// instead of exhausting memory before any render budget can run.
    case plainText(String)
    case codeBlock(language: String?, code: String)
    case mathBlock(RichMarkdownMath)
    case unorderedList([RichMarkdownListItem])
    case orderedList(start: Int, items: [RichMarkdownListItem])
    case blockquote([RichMarkdownBlock])
    case table(RichMarkdownTable)
    case htmlBlock(String)
    case thematicBreak
}

struct RichMarkdownListItem: Hashable, Sendable, Codable {
    let checkbox: Bool?
    let blocks: [RichMarkdownBlock]
}

struct RichMarkdownTable: Hashable, Sendable, Codable {
    let alignments: [RichMarkdownTableAlignment]
    let headers: [[RichMarkdownInline]]
    let rows: [[[RichMarkdownInline]]]
}

enum RichMarkdownTableAlignment: Hashable, Sendable, Codable {
    case leading
    case center
    case trailing
}

indirect enum RichMarkdownInline: Hashable, Sendable, Codable {
    case text(String)
    case softBreak
    case lineBreak
    case code(String)
    case emphasis([RichMarkdownInline])
    case strong([RichMarkdownInline])
    case underline([RichMarkdownInline])
    case strikethrough([RichMarkdownInline])
    case highlight([RichMarkdownInline])
    case link(destination: String?, title: String?, children: [RichMarkdownInline])
    case image(source: String?, title: String?, alt: [RichMarkdownInline])
    case html(String)
    case math(RichMarkdownMath)
    /// `<sup>` `<sub>` `<small>` `<big>`：同一行里的上标、下标、小字、大字（2026-10-07）。
    case scaled(RichMarkdownTextScale, [RichMarkdownInline])
    /// `<ruby>汉<rt>hàn</rt></ruby>`：字的上方标注音（拼音、注音），一段字配一段注音（第 145 条，2026-11-01）。
    /// `base` 为空的是没配上字的 `<rt>`，显示成"(注音)"。
    case ruby(base: [RichMarkdownInline], reading: String)
}

enum RichMarkdownTextScale: String, Hashable, Sendable, Codable {
    case superscript
    case `subscript`
    case smaller
    case larger
}

struct RichMarkdownMath: Hashable, Sendable, Codable {
    /// Delimiters removed; the native formula compiler receives this unchanged.
    let latex: String
    /// Exact formula source, including delimiters but excluding surrounding
    /// Markdown quote/list prefixes, used for copy and failure fallback.
    let source: String
    let isDisplay: Bool
}

// MARK: - CommonMark/GFM parsing

/// Shared by streaming commits and the bounded whole-document parser.
/// Delimiter kinds cannot nest; paired backslashes and inline code are literal.
struct MarkdownDisplayMathBoundary {
    private enum Delimiter { case dollar, bracket }
    private var delimiter: Delimiter?
    var isOpen: Bool { delimiter != nil }

    mutating func scanLine(_ line: String) -> Bool {
        var cursor = line.startIndex
        var closed = false
        while cursor < line.endIndex {
            let character = line[cursor]
            if character == "\\" {
                var count = 0
                while cursor < line.endIndex, line[cursor] == "\\" {
                    count += 1
                    cursor = line.index(after: cursor)
                }
                guard cursor < line.endIndex else { break }
                if count % 2 == 1 {
                    if line[cursor] == "[", delimiter == nil {
                        delimiter = .bracket
                    } else if line[cursor] == "]", delimiter == .bracket {
                        delimiter = nil
                        closed = true
                    }
                    cursor = line.index(after: cursor)
                }
                continue
            }
            if character == "`", delimiter == nil {
                var openingEnd = cursor
                while openingEnd < line.endIndex, line[openingEnd] == "`" {
                    openingEnd = line.index(after: openingEnd)
                }
                let width = line.distance(from: cursor, to: openingEnd)
                var search = openingEnd
                var closingEnd: String.Index?
                while search < line.endIndex {
                    if line[search] != "`" { search = line.index(after: search); continue }
                    let start = search
                    while search < line.endIndex, line[search] == "`" { search = line.index(after: search) }
                    if line.distance(from: start, to: search) == width { closingEnd = search; break }
                }
                cursor = closingEnd ?? openingEnd
                continue
            }
            let next = line.index(after: cursor)
            if character == "$", next < line.endIndex, line[next] == "$" {
                if delimiter == nil {
                    delimiter = .dollar
                } else if delimiter == .dollar {
                    delimiter = nil
                    closed = true
                }
                cursor = line.index(after: next)
            } else {
                cursor = next
            }
        }
        return closed && !isOpen
    }
}

enum RichMarkdownParser {
    private static let maximumWholeParseUTF16 = 320_000
    private static let maximumWholeParseLines = 20_000
    private static let maximumWholeParseMarkers = 24_000
    private static let maximumWholeParseLineUTF16 = 64_000

    /// `unwrapsHTMLBlocks` is turned off only for the one nested parse of an
    /// unwrapped HTML block, so that parse can never recurse again.
    static func parse(_ source: String, unwrapsHTMLBlocks: Bool = true) -> [RichMarkdownBlock] {
        guard !source.isEmpty else {
            return []
        }
        let source = FootnotePreprocessor.process(source)

        var preprocessor = MathPlaceholderPreprocessor(source: source)
        let protectedSource = preprocessor.process()
        let document = Markdown.Document(
            parsing: protectedSource,
            options: [.disableSmartOpts]
        )
        let converter = ASTConverter(
            placeholders: preprocessor.placeholders,
            tokenNamespace: preprocessor.tokenNamespace,
            cjkSeparatorToken: preprocessor.cjkSeparatorToken,
            tildeSource: TildeSource(protectedSource),
            unwrapsHTMLBlocks: unwrapsHTMLBlocks
        )
        return converter.blocks(from: document.children)
    }

    /// Applies a budget *before* constructing swift-markdown's AST. Normal
    /// documents still receive one authoritative CommonMark/GFM parse. Very
    /// large or marker-dense input is split only at closed block boundaries;
    /// an indivisible pathological leaf becomes `.plainText` and is handled by
    /// lazy TextKit in the UI.
    static func parseSafely(_ source: String) -> [RichMarkdownBlock] {
        guard requiresBoundedParsing(source) else {
            return parse(source)
        }
        return BoundedRichMarkdownParser.parse(source)
    }

    private static func requiresBoundedParsing(_ source: String) -> Bool {
        var utf16Count = 0
        var lineCount = 1
        var markerCount = 0
        var lineUTF16Count = 0

        for scalar in source.unicodeScalars {
            let width = scalar.value > 0xFFFF ? 2 : 1
            utf16Count += width
            lineUTF16Count += width
            if scalar == "\n" {
                lineCount += 1
                lineUTF16Count = 0
            }
            switch scalar {
            case "*", "_", "[", "]", "(", ")", "<", ">",
                 "$", "|", "#", "`", "~", "\\":
                markerCount += 1
            default:
                break
            }
            if utf16Count > maximumWholeParseUTF16
                || lineCount > maximumWholeParseLines
                || markerCount > maximumWholeParseMarkers
                || lineUTF16Count > maximumWholeParseLineUTF16 {
                return true
            }
        }
        return false
    }
}

/// 脚注（2026-10-03）。swift-markdown 不支持 GFM 脚注：`[^1]: 说明` 被当成链接定义整行吃掉，正文里的
/// `[^1]` 变成指向"说明"的链接。解析前先把脚注挑出来：定义行从正文移走；正文里有定义的 `[^标签]` 换成
/// 上标数字（按第一次出现的顺序编号）；末尾加一条分隔线和编号列表。代码块、行内代码里的不动，没有定义的
/// 引用原样保留。流式期间引用和定义往往不在同一次解析里，引用先原样显示，完成时整篇解析再换成上标。
enum FootnotePreprocessor {
    private static let superscripts: [Character: Character] = [
        "0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴", "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹",
    ]

    static func process(_ source: String) -> String {
        guard source.contains("[^") else { return source }
        let lines = source.components(separatedBy: "\n")
        var definitions: [String: String] = [:]
        var definitionOrder: [String] = []
        var body: [(text: String, isCode: Bool)] = []
        var fence: (marker: Character, count: Int)?
        for line in lines {
            let trimmed = line.drop(while: { $0 == " " })
            let indent = line.count - trimmed.count
            if indent <= 3, let marker = trimmed.first, marker == "`" || marker == "~" {
                let count = trimmed.prefix(while: { $0 == marker }).count
                if count >= 3 {
                    if let open = fence {
                        if marker == open.marker, count >= open.count,
                           trimmed.dropFirst(count).allSatisfy({ $0 == " " || $0 == "\t" || $0 == "\r" }) {
                            fence = nil
                        }
                    } else {
                        fence = (marker, count)
                    }
                    body.append((line, true))
                    continue
                }
            }
            if fence != nil { body.append((line, true)); continue }
            if indent <= 3, let definition = definition(in: trimmed) {
                if definitions[definition.label] == nil {
                    definitions[definition.label] = definition.text
                    definitionOrder.append(definition.label)
                }
                continue
            }
            body.append((line, false))
        }
        guard !definitions.isEmpty else { return source }
        var numbers: [String: Int] = [:]
        var order: [String] = []
        let rewritten = body.map { line -> String in
            line.isCode ? line.text : replacingReferences(in: line.text, definitions: definitions) { label in
                if let number = numbers[label] { return number }
                order.append(label)
                numbers[label] = order.count
                return order.count
            }
        }
        for label in definitionOrder where numbers[label] == nil {
            order.append(label)
            numbers[label] = order.count
        }
        var output = rewritten.joined(separator: "\n")
        while output.hasSuffix("\n") { output.removeLast() }
        output += "\n\n---\n\n"
        output += order.enumerated().map { "\($0.offset + 1). \(definitions[$0.element] ?? "")" }.joined(separator: "\n")
        return output
    }

    private static func definition(in line: Substring) -> (label: String, text: String)? {
        guard line.hasPrefix("[^"), let close = line.range(of: "]:") else { return nil }
        let label = line[line.index(line.startIndex, offsetBy: 2)..<close.lowerBound]
        guard !label.isEmpty, label.count <= 64, !label.contains(where: { $0.isWhitespace || $0 == "]" || $0 == "[" }) else {
            return nil
        }
        let text = line[close.upperBound...].drop(while: { $0 == " " || $0 == "\t" })
        return (String(label), String(text).trimmingCharacters(in: CharacterSet(charactersIn: "\r")))
    }

    private static func superscript(_ number: Int) -> String {
        String(String(number).compactMap { superscripts[$0] })
    }

    /// 行内代码（成对的反引号串）里不替换。
    private static func replacingReferences(in line: String, definitions: [String: String],
                                            number: (String) -> Int) -> String {
        guard line.contains("[^") else { return line }
        var output = ""
        var index = line.startIndex
        while index < line.endIndex {
            let character = line[index]
            if character == "`" {
                let run = line[index...].prefix(while: { $0 == "`" })
                let after = line.index(index, offsetBy: run.count)
                if let closing = line[after...].range(of: String(run)) {
                    output += line[index..<closing.upperBound]
                    index = closing.upperBound
                } else {
                    output += run
                    index = after
                }
                continue
            }
            if character == "[", line[index...].hasPrefix("[^"),
               let close = line[index...].firstIndex(of: "]") {
                let label = String(line[line.index(index, offsetBy: 2)..<close])
                let next = line.index(after: close)
                if definitions[label] != nil, next == line.endIndex || line[next] != ":" {
                    output += superscript(number(label))
                    index = next
                    continue
                }
            }
            output.append(character)
            index = line.index(after: index)
        }
        return output
    }
}

private enum BoundedRichMarkdownParser {
    private static let maximumPieceUTF16 = 80_000
    private static let maximumPieceMarkers = 8_000
    private static let maximumPieceLines = 8_000
    private static let maximumPieceLineUTF16 = 48_000

    static func parse(_ source: String) -> [RichMarkdownBlock] {
        guard !source.isEmpty else { return [] }

        let boundaries = safeBoundaries(in: source)
        var output: [RichMarkdownBlock] = []
        var pieceStart = source.startIndex
        var lastSafeBoundary: String.Index?

        for boundary in boundaries where boundary > pieceStart {
            if source[pieceStart..<boundary].utf16.count <= maximumPieceUTF16 {
                lastSafeBoundary = boundary
                continue
            }

            if let lastSafeBoundary, lastSafeBoundary > pieceStart {
                appendPiece(
                    String(source[pieceStart..<lastSafeBoundary]),
                    to: &output
                )
                pieceStart = lastSafeBoundary
            }
            lastSafeBoundary = nil

            if boundary > pieceStart {
                let remainder = String(source[pieceStart..<boundary])
                if remainder.utf16.count > maximumPieceUTF16 {
                    // No closed boundary exists inside this oversized block.
                    output.append(.plainText(remainder))
                    pieceStart = boundary
                } else {
                    lastSafeBoundary = boundary
                }
            }
        }

        if pieceStart < source.endIndex {
            appendPiece(String(source[pieceStart...]), to: &output)
        }
        return output
    }

    private static func appendPiece(
        _ source: String,
        to output: inout [RichMarkdownBlock]
    ) {
        guard !source.isEmpty else { return }
        if pieceIsSafeToParse(source) {
            output.append(contentsOf: RichMarkdownParser.parse(source))
        } else {
            output.append(.plainText(source))
        }
    }

    private static func pieceIsSafeToParse(_ source: String) -> Bool {
        var utf16Count = 0
        var lineCount = 1
        var markerCount = 0
        var lineUTF16Count = 0

        for scalar in source.unicodeScalars {
            let width = scalar.value > 0xFFFF ? 2 : 1
            utf16Count += width
            lineUTF16Count += width
            if scalar == "\n" {
                lineCount += 1
                lineUTF16Count = 0
            }
            switch scalar {
            case "*", "_", "[", "]", "(", ")", "<", ">",
                 "$", "|", "#", "`", "~", "\\":
                markerCount += 1
            default:
                break
            }
            if utf16Count > maximumPieceUTF16
                || lineCount > maximumPieceLines
                || markerCount > maximumPieceMarkers
                || lineUTF16Count > maximumPieceLineUTF16 {
                return false
            }
        }
        return true
    }

    /// Returns monotonically increasing closed-block ends. This is deliberately
    /// conservative for the emergency parser path: fences and display math are
    /// never split, and the exact original text is retained in every piece.
    private static func safeBoundaries(in source: String) -> [String.Index] {
        var output: [String.Index] = []
        var cursor = source.startIndex
        var fenceMarker: Character?
        var fenceLength = 0
        var displayMath = MarkdownDisplayMathBoundary()

        while cursor < source.endIndex {
            let newline = source[cursor...].firstIndex(of: "\n")
            let lineEnd = newline ?? source.endIndex
            let nextLine = newline.map { source.index(after: $0) }
                ?? source.endIndex
            let line = source[cursor..<lineEnd]
            let trimmed = line.trimmingCharacters(
                in: .whitespacesAndNewlines
            )

            if let marker = fenceMarker {
                if trimmed.first == marker {
                    let count = trimmed.prefix { $0 == marker }.count
                    if count >= fenceLength,
                       trimmed.dropFirst(count).allSatisfy(\.isWhitespace) {
                        fenceMarker = nil
                        fenceLength = 0
                        output.append(nextLine)
                    }
                }
                cursor = nextLine
                continue
            }

            if !displayMath.isOpen, let first = trimmed.first, first == "`" || first == "~" {
                let count = trimmed.prefix { $0 == first }.count
                if count >= 3 {
                    fenceMarker = first
                    fenceLength = count
                    cursor = nextLine
                    continue
                }
            }

            if displayMath.scanLine(trimmed) { output.append(nextLine) }

            if !displayMath.isOpen {
                if trimmed.isEmpty || isSelfContainedLineBlock(trimmed) {
                    output.append(nextLine)
                }
            }
            cursor = nextLine
        }

        if output.last != source.endIndex {
            output.append(source.endIndex)
        }
        return output
    }

    private static func isSelfContainedLineBlock(_ line: String) -> Bool {
        if line.hasPrefix("#") {
            let hashes = line.prefix { $0 == "#" }.count
            if (1...6).contains(hashes),
               line.dropFirst(hashes).first?.isWhitespace == true {
                return true
            }
        }
        let compact = line.filter { !$0.isWhitespace }
        if compact.count >= 3,
           let marker = compact.first,
           marker == "-" || marker == "*" || marker == "_",
           compact.allSatisfy({ $0 == marker }) {
            return true
        }
        return false
    }

}

private struct ASTConverter {
    let placeholders: [String: MathPlaceholder]
    let tokenNamespace: String
    let cjkSeparatorToken: String
    let tildeSource: TildeSource?
    let unwrapsHTMLBlocks: Bool

    func blocks<S: Sequence>(from elements: S) -> [RichMarkdownBlock]
    where S.Element == any Markup {
        elements.flatMap(convertBlock)
    }

    private func convertBlock(_ element: any Markup) -> [RichMarkdownBlock] {
        if let heading = element as? Markdown.Heading {
            return [
                .heading(
                    level: min(6, max(1, heading.level)),
                    content: inlineChildren(of: heading)
                )
            ]
        }

        if let paragraph = element as? Markdown.Paragraph {
            let content = inlineChildren(of: paragraph)
            return definitionListBlocks(from: content) ?? paragraphBlocks(from: content)
        }

        if let code = element as? Markdown.CodeBlock {
            if isMathLanguage(code.language) {
                return [
                    .mathBlock(
                        RichMarkdownMath(
                            latex: code.code,
                            source: fencedMathSource(language: code.language, code: code.code),
                            isDisplay: true
                        )
                    )
                ]
            }
            return [.codeBlock(language: normalizedLanguage(code.language), code: code.code)]
        }

        if let quote = element as? Markdown.BlockQuote {
            return [.blockquote(blocks(from: quote.children))]
        }

        if let list = element as? Markdown.UnorderedList {
            return [
                .unorderedList(
                    list.listItems.map(convertListItem)
                )
            ]
        }

        if let list = element as? Markdown.OrderedList {
            return [
                .orderedList(
                    start: Int(list.startIndex),
                    items: list.listItems.map(convertListItem)
                )
            ]
        }

        if let table = element as? Markdown.Table {
            return [.table(convertTable(table))]
        }

        if element is Markdown.ThematicBreak {
            return [.thematicBreak]
        }

        if let html = element as? Markdown.HTMLBlock {
            // Math delimiters are protected before CommonMark parsing. HTML
            // is intentionally rendered as safe source rather than executed,
            // so every private placeholder must be restored here as well.
            // Otherwise CommonMark HTML blocks such as `<div>`, comments or
            // CDATA can permanently expose WENXIAPRIVATEMATHTOKEN... to users.
            let restored = restoringPlaceholders(in: html.rawHTML)
            if unwrapsHTMLBlocks, let inner = SafeHTMLBlock.unwrappedSource(restored) {
                return RichMarkdownParser.parse(inner, unwrapsHTMLBlocks: false)
            }
            return [.htmlBlock(restored)]
        }

        // Unknown/custom nodes retain all renderable descendants. This makes
        // parser upgrades fail soft instead of deleting an unfamiliar block.
        let descendants = blocks(from: element.children)
        if !descendants.isEmpty {
            return descendants
        }
        return []
    }

    /// 定义列表（2026-10-07）：段落里以 `: ` 开头的行是解释，缩进显示（借用引用块的样式）；紧挨在它上面
    /// 那一行是术语，加粗单独一行。只在同一段里认，空行隔开的术语照普通段落显示，这样流式中途和写完后
    /// 解析结果一致。段落里没有这种行就返回 nil，照普通段落处理。
    private func definitionListBlocks(
        from content: [RichMarkdownInline]
    ) -> [RichMarkdownBlock]? {
        // 按换行切成行；每行记住它前面的换行（第一行没有），普通行拼回去时原样用上。
        typealias Line = (lineBreak: RichMarkdownInline?, inlines: [RichMarkdownInline])
        var lines: [Line] = [(nil, [])]
        for inline in content {
            if inline.isBreak {
                lines.append((inline, []))
            } else {
                lines[lines.count - 1].inlines.append(inline)
            }
        }
        func definition(_ line: [RichMarkdownInline]) -> [RichMarkdownInline]? {
            guard case let .text(first)? = line.first, first.hasPrefix(": ") else {
                return nil
            }
            let rest = String(first.dropFirst(2))
            return (rest.isEmpty ? [] : [.text(rest)]) + line.dropFirst()
        }
        guard lines.contains(where: { definition($0.inlines) != nil }) else {
            return nil
        }
        var result: [RichMarkdownBlock] = []
        var plain: [Line] = []
        var explanations: [RichMarkdownBlock] = []
        func flushExplanations() {
            if !explanations.isEmpty {
                result.append(.blockquote(explanations))
            }
            explanations.removeAll()
        }
        func flushPlain() {
            var joined: [RichMarkdownInline] = []
            for (offset, line) in plain.enumerated() {
                if offset > 0, let lineBreak = line.lineBreak {
                    joined.append(lineBreak)
                }
                joined += line.inlines
            }
            result += paragraphBlocks(from: joined)
            plain.removeAll()
        }
        for line in lines {
            if let explanation = definition(line.inlines) {
                if let term = plain.popLast() {
                    flushExplanations()
                    flushPlain()
                    if !term.inlines.isEmpty {
                        result.append(.paragraph([.strong(term.inlines)]))
                    }
                }
                explanations += paragraphBlocks(from: explanation)
            } else {
                flushExplanations()
                plain.append(line)
            }
        }
        flushExplanations()
        flushPlain()
        return result
    }

    private func paragraphBlocks(
        from content: [RichMarkdownInline]
    ) -> [RichMarkdownBlock] {
        var result: [RichMarkdownBlock] = []
        var pending: [RichMarkdownInline] = []

        func flushPending() {
            let trimmed = trimmingBoundaryBreaks(pending)
            if !trimmed.isEmpty {
                result.append(.paragraph(trimmed))
            }
            pending.removeAll(keepingCapacity: true)
        }

        for inline in content {
            if case let .math(math) = inline, math.isDisplay {
                flushPending()
                result.append(.mathBlock(math))
            } else {
                pending.append(inline)
            }
        }
        flushPending()
        return result
    }

    private func trimmingBoundaryBreaks(
        _ input: [RichMarkdownInline]
    ) -> [RichMarkdownInline] {
        var lower = input.startIndex
        var upper = input.endIndex
        while lower < upper, input[lower].isBreak {
            lower += 1
        }
        while upper > lower, input[input.index(before: upper)].isBreak {
            upper -= 1
        }
        return Array(input[lower..<upper])
    }

    private func convertListItem(_ item: Markdown.ListItem) -> RichMarkdownListItem {
        let checkbox: Bool?
        switch item.checkbox {
        case .checked?:
            checkbox = true
        case .unchecked?:
            checkbox = false
        case nil:
            checkbox = nil
        }
        return RichMarkdownListItem(
            checkbox: checkbox,
            blocks: blocks(from: item.children)
        )
    }

    private func convertTable(_ table: Markdown.Table) -> RichMarkdownTable {
        let alignments = table.columnAlignments.map { alignment in
            switch alignment {
            case .center?:
                return RichMarkdownTableAlignment.center
            case .right?:
                return RichMarkdownTableAlignment.trailing
            case .left?, nil:
                return RichMarkdownTableAlignment.leading
            }
        }

        let headers = table.head.cells.map(inlineChildren)
        let rows = table.body.rows.map { row in
            Array(row.cells.map(inlineChildren))
        }
        return RichMarkdownTable(
            alignments: alignments,
            headers: Array(headers),
            rows: Array(rows)
        )
    }

    private func inlineChildren(of element: any Markup) -> [RichMarkdownInline] {
        inlineChildren(of: element, allowsLiteralAutolinks: true)
    }

    private func inlineChildren(
        of element: any Markup,
        allowsLiteralAutolinks: Bool
    ) -> [RichMarkdownInline] {
        let converted = element.children.flatMap {
            convertInline(
                $0,
                allowsLiteralAutolinks: allowsLiteralAutolinks
            )
        }
        return foldingSafeInlineHTML(in: converted)
    }

    private func convertInline(
        _ element: any Markup,
        allowsLiteralAutolinks: Bool = true
    ) -> [RichMarkdownInline] {
        if let text = element as? Markdown.Text {
            return splitPlaceholders(
                in: EscapedPunctuation.decoded(CJKInlineEmphasisCompatibility.removingSeparators(
                    from: text.string,
                    separatorToken: cjkSeparatorToken
                )),
                allowsLiteralAutolinks: allowsLiteralAutolinks
            )
        }
        if element is Markdown.SoftBreak {
            return [.softBreak]
        }
        if element is Markdown.LineBreak {
            return [.lineBreak]
        }
        if let code = element as? Markdown.InlineCode {
            return [.code(code.code)]
        }
        if let emphasis = element as? Markdown.Emphasis {
            return [
                .emphasis(
                    inlineChildren(
                        of: emphasis,
                        allowsLiteralAutolinks: allowsLiteralAutolinks
                    )
                )
            ]
        }
        if let strong = element as? Markdown.Strong {
            return [
                .strong(
                    inlineChildren(
                        of: strong,
                        allowsLiteralAutolinks: allowsLiteralAutolinks
                    )
                )
            ]
        }
        if let strike = element as? Markdown.Strikethrough {
            let children = inlineChildren(
                of: strike,
                allowsLiteralAutolinks: allowsLiteralAutolinks
            )
            // GFM 把单个波浪线也当删除线；模型写 `H~2~O` 几乎都是下标（2026-10-07 用户定）。
            // 单个波浪线、里面只有不含空白的文字时显示成下标，两个波浪线照旧是删除线。
            if tildeSource?.isSingleTilde(at: strike.range?.lowerBound) == true,
               !children.isEmpty,
               children.allSatisfy({
                   if case let .text(value) = $0 { return !value.contains(where: \.isWhitespace) }
                   return false
               }) {
                return [.scaled(.subscript, children)]
            }
            return [.strikethrough(children)]
        }
        if let link = element as? Markdown.Link {
            return [
                .link(
                    destination: link.destination,
                    title: link.title,
                    children: inlineChildren(
                        of: link,
                        allowsLiteralAutolinks: false
                    )
                )
            ]
        }
        if let image = element as? Markdown.Image {
            return [
                .image(
                    source: image.source,
                    title: image.title,
                    alt: inlineChildren(
                        of: image,
                        allowsLiteralAutolinks: false
                    )
                )
            ]
        }
        if let html = element as? Markdown.InlineHTML {
            let restoredHTML = restoringPlaceholders(in: html.rawHTML)
            let compact = restoredHTML
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            if compact == "<br>" || compact == "<br/>" || compact == "<br />" {
                return [.lineBreak]
            }
            return [.html(restoredHTML)]
        }

        let descendants = element.children.flatMap {
            convertInline(
                $0,
                allowsLiteralAutolinks: allowsLiteralAutolinks
            )
        }
        return foldingSafeInlineHTML(in: descendants)
    }

    /// CommonMark has no underline, superscript or keyboard syntax, so models
    /// reach for a few inert inline HTML tags instead. Only the tags listed in
    /// `safeInlineTag(from:)` become App-owned semantic nodes; their
    /// attributes are ignored (a gauge only reads its numbers). Every other
    /// HTML token, and any tag left unpaired, remains `.html` and is displayed
    /// as source. No HTML is executed.
    private func foldingSafeInlineHTML(
        in original: [RichMarkdownInline]
    ) -> [RichMarkdownInline] {
        let (input, markedEquals) = markingEqualsHighlights(
            in: TextShortcuts.applying(to: original)
        )
        // Resolve valid pairs once. Re-scanning from every unmatched opener
        // would become quadratic for a model response containing thousands of
        // incomplete tags, exactly the large-output case this renderer must
        // keep bounded.
        var tags: [Int: SafeInlineTag] = [:]
        var openingStack: [Int] = []
        var matchingCloses: [Int: Int] = [:]
        for index in input.indices {
            guard case let .html(source) = input[index],
                  let tag = safeInlineTag(from: source) else {
                continue
            }
            tags[index] = tag
            switch tag.role {
            case .standalone:
                continue
            case .opening:
                openingStack.append(index)
            case .closing:
                guard let opening = openingStack.last else {
                    continue
                }
                guard tags[opening]?.name == tag.name else {
                    // A crossed pair invalidates the still-open region. The
                    // tokens remain literal and later independent pairs can
                    // begin from a clean stack.
                    openingStack.removeAll(keepingCapacity: true)
                    continue
                }
                openingStack.removeLast()
                matchingCloses[opening] = index
            }
        }

        // Stack matching makes pairs nest properly, so every pair folds its
        // own range and nested tags keep their styles. Past the nesting cap
        // only the tag tokens are dropped and the text is kept, which bounds
        // the recursion for pathological input.
        let matchingCloseIndices = Set(matchingCloses.values)
        func fold(_ range: Range<Int>, depth: Int) -> [RichMarkdownInline] {
            var output: [RichMarkdownInline] = []
            var index = range.lowerBound
            while index < range.upperBound {
                if let close = matchingCloses[index],
                   depth < Self.maximumInlineHTMLNesting,
                   let tag = tags[index] {
                    output.append(contentsOf: tag.style.wrapping(
                        fold(index + 1 ..< close, depth: depth + 1)
                    ))
                    index = close + 1
                    continue
                }
                if matchingCloses[index] == nil,
                   !matchingCloseIndices.contains(index) {
                    if let tag = tags[index], tag.role == .standalone,
                       case let .gauge(percent?) = tag.style {
                        output.append(.text(percent))
                    } else {
                        output.append(input[index])
                    }
                }
                index += 1
            }
            return output
        }

        let output = fold(input.indices, depth: 0)
        return markedEquals ? restoringUnpairedEquals(output) : output
    }

    // MARK: `==高亮==`（2026-10-03）

    /// CommonMark/GFM 没有 `==高亮==`，模型却常用。成对的 `==` 换成与 `<mark>` 同义的内部标记，交给上面的
    /// 配对折叠；配不成对（或被交叉的 `<u>` 等打断）的标记再还原成文字 `==`。两边贴着英文字母或数字的
    ///（如 `a==b`）、以及三个及以上的 `=`，都不算。中文没有空格，汉字和标点都可以紧挨着。
    static let equalsOpenToken = "\u{E000}wenxia-eq-open"
    static let equalsCloseToken = "\u{E000}wenxia-eq-close"

    private func markingEqualsHighlights(in input: [RichMarkdownInline]) -> ([RichMarkdownInline], Bool) {
        guard input.contains(where: { if case let .text(value) = $0 { return value.contains("==") }; return false }) else {
            return (input, false)
        }
        func neighbor(_ inline: RichMarkdownInline, last: Bool) -> Character {
            switch inline {
            case let .text(value): return (last ? value.last : value.first) ?? " "
            case .softBreak, .lineBreak: return "\n"
            default: return "字"
            }
        }
        func wordLike(_ character: Character?) -> Bool {
            guard let character else { return false }
            return character.isASCII && (character.isLetter || character.isNumber)
        }
        struct Delimiter { let node: Int; let range: Range<String.Index>; let canOpen: Bool; let canClose: Bool }
        var delimiters: [Delimiter] = []
        for (node, inline) in input.enumerated() {
            guard case let .text(text) = inline, text.contains("==") else { continue }
            var index = text.startIndex
            while index < text.endIndex {
                guard text[index] == "=" else { index = text.index(after: index); continue }
                var end = index
                while end < text.endIndex, text[end] == "=" { end = text.index(after: end) }
                if text.distance(from: index, to: end) == 2 {
                    let before: Character? = index > text.startIndex ? text[text.index(before: index)]
                        : (node > 0 ? neighbor(input[node - 1], last: true) : nil)
                    let after: Character? = end < text.endIndex ? text[end]
                        : (node + 1 < input.count ? neighbor(input[node + 1], last: false) : nil)
                    let canOpen = after.map { !$0.isWhitespace } == true && !wordLike(before)
                    let canClose = before.map { !$0.isWhitespace } == true && !wordLike(after)
                    if canOpen || canClose {
                        delimiters.append(Delimiter(node: node, range: index..<end, canOpen: canOpen, canClose: canClose))
                    }
                }
                index = end
            }
        }
        var open: [Int] = []
        var paired: [Int: [(range: Range<String.Index>, isOpen: Bool)]] = [:]
        for (position, delimiter) in delimiters.enumerated() {
            if delimiter.canClose, let opener = open.popLast() {
                paired[delimiters[opener].node, default: []].append((delimiters[opener].range, true))
                paired[delimiter.node, default: []].append((delimiter.range, false))
            } else if delimiter.canOpen {
                open.append(position)
            }
        }
        guard !paired.isEmpty else { return (input, false) }
        var output: [RichMarkdownInline] = []
        for (node, inline) in input.enumerated() {
            guard case let .text(text) = inline, let marks = paired[node] else { output.append(inline); continue }
            var cursor = text.startIndex
            for mark in marks.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
                if cursor < mark.range.lowerBound { output.append(.text(String(text[cursor..<mark.range.lowerBound]))) }
                output.append(.html(mark.isOpen ? Self.equalsOpenToken : Self.equalsCloseToken))
                cursor = mark.range.upperBound
            }
            if cursor < text.endIndex { output.append(.text(String(text[cursor...]))) }
        }
        return (output, true)
    }

    private func restoringUnpairedEquals(_ input: [RichMarkdownInline]) -> [RichMarkdownInline] {
        input.map { inline in
            switch inline {
            case let .html(value) where value == Self.equalsOpenToken || value == Self.equalsCloseToken:
                return .text("==")
            case let .highlight(children): return .highlight(restoringUnpairedEquals(children))
            case let .underline(children): return .underline(restoringUnpairedEquals(children))
            case let .strong(children): return .strong(restoringUnpairedEquals(children))
            case let .emphasis(children): return .emphasis(restoringUnpairedEquals(children))
            case let .strikethrough(children): return .strikethrough(restoringUnpairedEquals(children))
            case let .scaled(scale, children): return .scaled(scale, restoringUnpairedEquals(children))
            case let .ruby(base, reading): return .ruby(base: restoringUnpairedEquals(base), reading: reading)
            default: return inline
            }
        }
    }

    // MARK: 行内 HTML 标签（2026-10-07 扩充）

    /// 最多叠几层标签；更深的只去掉标签、保留文字。
    private static let maximumInlineHTMLNesting = 8

    private struct SafeInlineTag {
        enum Role: Equatable {
            case opening
            case closing
            /// 自己闭合的 `<progress …/>`、`<meter …/>`。
            case standalone
        }

        enum Style: Equatable {
            case underline
            case highlight
            case strong
            case emphasis
            case strikethrough
            case keyboard
            case scaled(RichMarkdownTextScale)
            /// 只去掉标签，文字照常显示（`<abbr>`，以及只带颜色、样式的 `<span>` `<font>`，颜色先不上）。
            case plain
            /// `<progress>`/`<meter>`：按 value/min/max 算出的百分比，读不出时为 nil。
            case gauge(String?)
            /// 第 145 条：`<ruby>` 里按 `<rt>` 切成一对对"字 + 注音"；`<rt>` 先当成没有字的 `.ruby`，外面的 `<ruby>` 把前面的字配上去；
            /// `<rp>` 是不支持注音时显示的括号，我们支持，丢掉；`<rb>` 只去掉标签。
            case ruby
            case rubyReading
            case rubyParenthesis

            /// 注音只要字（里面的加粗之类去掉）。
            static func plainText(_ content: [RichMarkdownInline]) -> String {
                content.map { inline -> String in
                    switch inline {
                    case let .text(value), let .code(value): return value
                    case let .emphasis(children), let .strong(children), let .underline(children), let .strikethrough(children),
                         let .highlight(children), let .scaled(_, children), let .ruby(children, _): return plainText(children)
                    default: return ""
                    }
                }.joined()
            }

            func wrapping(_ nestedContent: [RichMarkdownInline]) -> [RichMarkdownInline] {
                switch self {
                case .underline:
                    return [.underline(nestedContent)]
                case .highlight:
                    return [.highlight(nestedContent)]
                case .strong:
                    return [.strong(nestedContent)]
                case .emphasis:
                    return [.emphasis(nestedContent)]
                case .strikethrough:
                    return [.strikethrough(nestedContent)]
                case let .scaled(scale):
                    return [.scaled(scale, nestedContent)]
                case .keyboard:
                    // `<kbd>Ctrl</kbd>`、`<code>x</code>` 显示成行内代码；里面还夹着别的样式时只去掉标签。
                    var key = ""
                    for inline in nestedContent {
                        guard case let .text(value) = inline else {
                            return nestedContent
                        }
                        key += value
                    }
                    return key.isEmpty ? nestedContent : [.code(key)]
                case .plain:
                    return nestedContent
                case .rubyReading:
                    let reading = Self.plainText(nestedContent).trimmingCharacters(in: .whitespacesAndNewlines)
                    return reading.isEmpty ? [] : [.ruby(base: [], reading: reading)]
                case .rubyParenthesis:
                    return []
                case .ruby:
                    var output: [RichMarkdownInline] = []
                    var base: [RichMarkdownInline] = []
                    for inline in nestedContent {
                        if case let .ruby(pending, reading) = inline, pending.isEmpty {
                            output.append(.ruby(base: base, reading: reading))
                            base.removeAll()
                        } else {
                            base.append(inline)
                        }
                    }
                    return output + base
                case let .gauge(percent):
                    // 标签里写了说明文字就显示说明文字，没写就显示百分比。
                    let isBlank = nestedContent.allSatisfy {
                        if case let .text(value) = $0 {
                            return value.allSatisfy(\.isWhitespace)
                        }
                        return false
                    }
                    guard isBlank, let percent else {
                        return nestedContent
                    }
                    return [.text(percent)]
                }
            }
        }

        let name: String
        let role: Role
        let style: Style
    }

    /// 只认下面列出的标签名，属性一律不看（`<progress>`/`<meter>` 只读数值）。
    /// 别的标签、以及除 progress/meter 以外的自闭合写法都返回 nil，照原样显示。
    private func safeInlineTag(from source: String) -> SafeInlineTag? {
        if source == Self.equalsOpenToken {
            return SafeInlineTag(name: "mark", role: .opening, style: .highlight)
        }
        if source == Self.equalsCloseToken {
            return SafeInlineTag(name: "mark", role: .closing, style: .highlight)
        }
        var body = source.trimmingCharacters(in: .whitespacesAndNewlines)[...]
        guard body.hasPrefix("<"), body.hasSuffix(">") else {
            return nil
        }
        body = body.dropFirst().dropLast()
        let isClosing = body.hasPrefix("/")
        if isClosing {
            body = body.dropFirst()
        }
        let isSelfClosing = !isClosing && body.hasSuffix("/")
        if isSelfClosing {
            body = body.dropLast()
        }
        let nameEnd = body.firstIndex {
            !($0.isASCII && ($0.isLetter || $0.isNumber))
        } ?? body.endIndex
        let name = body[..<nameEnd].lowercased()
        let attributes = body[nameEnd...]
        guard attributes.first.map(\.isWhitespace) ?? true,
              !isClosing || attributes.allSatisfy(\.isWhitespace) else {
            return nil
        }
        let style: SafeInlineTag.Style
        switch name {
        case "u", "ins": style = .underline
        case "mark": style = .highlight
        case "b", "strong": style = .strong
        case "i", "em": style = .emphasis
        case "s", "del", "strike": style = .strikethrough
        case "kbd", "code": style = .keyboard
        case "sup": style = .scaled(.superscript)
        case "sub": style = .scaled(.subscript)
        case "small": style = .scaled(.smaller)
        case "big": style = .scaled(.larger)
        case "abbr", "span", "font", "rb": style = .plain
        case "ruby": style = .ruby
        case "rt": style = .rubyReading
        case "rp": style = .rubyParenthesis
        case "progress", "meter": style = .gauge(Self.gaugePercent(attributes))
        default: return nil
        }
        if isSelfClosing {
            guard case .gauge = style else {
                return nil
            }
            return SafeInlineTag(name: name, role: .standalone, style: style)
        }
        return SafeInlineTag(name: name, role: isClosing ? .closing : .opening, style: style)
    }

    /// `value="70" max="100"` → "70%"；min 默认 0，max 默认 1，超出范围按两端算。
    private static func gaugePercent(_ attributes: Substring) -> String? {
        var numbers: [String: Double] = [:]
        var rest = attributes
        while let start = rest.firstIndex(where: { !$0.isWhitespace }) {
            rest = rest[start...]
            let nameEnd = rest.firstIndex { $0.isWhitespace || $0 == "=" } ?? rest.endIndex
            let name = rest[..<nameEnd].lowercased()
            rest = rest[nameEnd...].drop(while: \.isWhitespace)
            guard rest.first == "=" else {
                continue
            }
            rest = rest.dropFirst().drop(while: \.isWhitespace)
            let value: Substring
            if let quote = rest.first, quote == "\"" || quote == "'" {
                let quoted = rest.dropFirst()
                let end = quoted.firstIndex(of: quote) ?? quoted.endIndex
                value = quoted[..<end]
                rest = quoted[end...].dropFirst()
            } else {
                let end = rest.firstIndex(where: \.isWhitespace) ?? rest.endIndex
                value = rest[..<end]
                rest = rest[end...]
            }
            if let number = Double(value.trimmingCharacters(in: .whitespaces)), number.isFinite {
                numbers[name] = number
            }
        }
        guard let value = numbers["value"] else {
            return nil
        }
        let minimum = numbers["min"] ?? 0
        let maximum = numbers["max"] ?? 1
        guard maximum > minimum else {
            return nil
        }
        let fraction = min(max((value - minimum) / (maximum - minimum), 0), 1)
        return "\(Int((fraction * 100).rounded()))%"
    }

    private func splitPlaceholders(
        in text: String,
        allowsLiteralAutolinks: Bool
    ) -> [RichMarkdownInline] {
        guard !placeholders.isEmpty else {
            return textInlines(
                from: text,
                allowsLiteralAutolinks: allowsLiteralAutolinks
            )
        }

        var output: [RichMarkdownInline] = []
        var cursor = text.startIndex
        let tokenLength = tokenNamespace.count + 8 + 3
        while cursor < text.endIndex,
              let tokenStart = text.range(
                of: tokenNamespace,
                range: cursor..<text.endIndex
              )?.lowerBound {
            guard let tokenEnd = text.index(
                tokenStart,
                offsetBy: tokenLength,
                limitedBy: text.endIndex
            ) else {
                break
            }
            let token = String(text[tokenStart..<tokenEnd])
            guard let value = placeholders[token] else {
                let literalEnd = text.index(after: tokenStart)
                if literalEnd > cursor {
                    output.append(
                        contentsOf: textInlines(
                            from: String(text[cursor..<literalEnd]),
                            allowsLiteralAutolinks: allowsLiteralAutolinks
                        )
                    )
                }
                cursor = literalEnd
                continue
            }
            if tokenStart > cursor {
                output.append(
                    contentsOf: textInlines(
                        from: String(text[cursor..<tokenStart]),
                        allowsLiteralAutolinks: allowsLiteralAutolinks
                    )
                )
            }
            output.append(
                .math(
                    RichMarkdownMath(
                        latex: value.latex,
                        source: value.source,
                        isDisplay: value.isDisplay
                    )
                )
            )
            cursor = tokenEnd
        }
        if cursor < text.endIndex {
            output.append(
                contentsOf: textInlines(
                    from: String(text[cursor...]),
                    allowsLiteralAutolinks: allowsLiteralAutolinks
                )
            )
        }
        return output
    }

    /// swift-markdown 0.8 exposes the GFM table/task-list/strikethrough
    /// extensions but not cmark-gfm's autolink-literal extension. Detect the
    /// same user-facing forms only in ordinary Text nodes. Explicit Markdown
    /// links and image labels opt out above, so this can never create a nested
    /// link or reinterpret a destination as visible rich text.
    private func textInlines(
        from text: String,
        allowsLiteralAutolinks: Bool
    ) -> [RichMarkdownInline] {
        guard !text.isEmpty else {
            return []
        }
        guard allowsLiteralAutolinks,
              mightContainLiteralAutolink(text) else {
            return [.text(text)]
        }

        let ranges = LiteralAutolinkLexer.ranges(in: text)
        guard !ranges.isEmpty else {
            return [.text(text)]
        }

        var output: [RichMarkdownInline] = []
        var cursor = text.startIndex
        for range in ranges where range.lowerBound >= cursor {
            let candidate = String(text[range])
            guard let destination = literalAutolinkDestination(candidate) else {
                continue
            }

            if range.lowerBound > cursor {
                output.append(.text(String(text[cursor..<range.lowerBound])))
            }
            output.append(
                .link(
                    destination: destination,
                    title: nil,
                    children: [.text(candidate)]
                )
            )
            cursor = range.upperBound
        }

        guard cursor > text.startIndex else {
            return [.text(text)]
        }
        if cursor < text.endIndex {
            output.append(.text(String(text[cursor...])))
        }
        return output
    }

    private func mightContainLiteralAutolink(_ text: String) -> Bool {
        text.contains("@")
            || text.range(of: "http://", options: .caseInsensitive) != nil
            || text.range(of: "https://", options: .caseInsensitive) != nil
            || text.range(of: "www.", options: .caseInsensitive) != nil
    }

    private func literalAutolinkDestination(_ candidate: String) -> String? {
        let lowercased = candidate.lowercased()
        if lowercased.hasPrefix("http://")
            || lowercased.hasPrefix("https://") {
            guard let components = URLComponents(string: candidate),
                  let scheme = components.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else {
                return nil
            }
            return candidate
        }

        if lowercased.hasPrefix("www.") {
            let destination = "https://" + candidate
            guard URLComponents(string: destination)?.host?.isEmpty == false else {
                return nil
            }
            return destination
        }

        if candidate.contains("@") {
            return "mailto:" + candidate
        }
        return nil
    }

    /// Restores exact user/model source inside raw HTML without interpreting
    /// it as math. The namespace is guaranteed not to occur in the original
    /// document, so a single forward scan is both lossless and linear.
    private func restoringPlaceholders(in text: String) -> String {
        guard !placeholders.isEmpty,
              text.contains(tokenNamespace) else {
            return text
        }

        var output = ""
        output.reserveCapacity(text.count)
        var cursor = text.startIndex
        let tokenLength = tokenNamespace.count + 8 + 3

        while cursor < text.endIndex,
              let tokenStart = text.range(
                of: tokenNamespace,
                range: cursor..<text.endIndex
              )?.lowerBound {
            output += text[cursor..<tokenStart]
            guard let tokenEnd = text.index(
                tokenStart,
                offsetBy: tokenLength,
                limitedBy: text.endIndex
            ) else {
                output += text[tokenStart...]
                return output
            }

            let token = String(text[tokenStart..<tokenEnd])
            if let placeholder = placeholders[token] {
                output += placeholder.source
                cursor = tokenEnd
            } else {
                // A namespace-like substring that is not one of this parse's
                // tokens stays literal; advance one Character to keep moving.
                let literalEnd = text.index(after: tokenStart)
                output += text[cursor..<literalEnd]
                cursor = literalEnd
            }
        }

        output += text[cursor...]
        return output
    }

    private func isMathLanguage(_ language: String?) -> Bool {
        guard let normalized = normalizedLanguage(language)?.lowercased() else {
            return false
        }
        // `latex` and `tex` normally mean source-code examples. Only the
        // explicit GitHub-style `math` fence opts into display rendering.
        return normalized == "math"
    }

    private func normalizedLanguage(_ language: String?) -> String? {
        guard let value = language?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else {
            return nil
        }
        return value
    }

    private func fencedMathSource(language: String?, code: String) -> String {
        let info = normalizedLanguage(language) ?? "math"
        return "```\(info)\n\(code)\n```"
    }
}

private extension RichMarkdownInline {
    var isBreak: Bool {
        switch self {
        case .softBreak, .lineBreak:
            return true
        default:
            return false
        }
    }
}

/// A deliberately conservative autolink-literal lexer. Foundation's data
/// detector may treat Chinese prose immediately following an ASCII host as an
/// IDN continuation (for example `example.com获取资料`). This lexer owns the
/// visible boundary; URLComponents only validates the bounded candidate.
private enum LiteralAutolinkLexer {
    private static let urlPrefixes = ["https://", "http://", "www."]

    static func ranges(in text: String) -> [Range<String.Index>] {
        guard text.contains("@")
                || text.range(of: "http://", options: .caseInsensitive) != nil
                || text.range(of: "https://", options: .caseInsensitive) != nil
                || text.range(of: "www.", options: .caseInsensitive) != nil else {
            return []
        }

        var output: [Range<String.Index>] = []
        var index = text.startIndex
        while index < text.endIndex {
            if let range = urlRange(startingAt: index, in: text) {
                output.append(range)
                index = range.upperBound
                continue
            }
            if text[index] == "@",
               let range = emailRange(containing: index, in: text),
               (output.last?.upperBound ?? text.startIndex) <= range.lowerBound {
                output.append(range)
                index = range.upperBound
                continue
            }
            index = text.index(after: index)
        }
        return output
    }

    private static func urlRange(
        startingAt index: String.Index,
        in text: String
    ) -> Range<String.Index>? {
        guard let prefix = urlPrefixes.first(where: {
            hasCaseInsensitivePrefix($0, at: index, in: text)
        }),
        let prefixEnd = text.index(
            index,
            offsetBy: prefix.count,
            limitedBy: text.endIndex
        ) else {
            return nil
        }

        var cursor = prefixEnd
        var parenthesisDepth = 0
        while cursor < text.endIndex {
            let character = text[cursor]
            guard isASCIIURLCharacter(character) else { break }
            if character == "(" {
                parenthesisDepth += 1
            } else if character == ")" {
                guard parenthesisDepth > 0 else { break }
                parenthesisDepth -= 1
            }
            cursor = text.index(after: cursor)
        }

        // 结尾的标点不算网址（GFM 的规定）；第 103 条加了 `*` `_` `~`：`网址是**https://a.com/x**。` 原来把后面的 `**`
        // 吞进网址，加粗配不成对、星号露在外面。
        while cursor > prefixEnd {
            let previous = text.index(before: cursor)
            guard ".,:;!?*_~".contains(text[previous]) else { break }
            cursor = previous
        }
        guard cursor > prefixEnd else { return nil }

        let candidate = String(text[index..<cursor])
        let validationSource = prefix.caseInsensitiveCompare("www.")
            == .orderedSame
            ? "https://" + candidate
            : candidate
        guard let components = URLComponents(string: validationSource),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host,
              !host.isEmpty else {
            return nil
        }
        return index..<cursor
    }

    private static func isASCIIURLCharacter(_ character: Character) -> Bool {
        guard !character.isWhitespace,
              !"<>\"'[]{}".contains(character) else {
            return false
        }
        return character.unicodeScalars.allSatisfy { $0.value < 0x80 }
    }

    private static func emailRange(
        containing at: String.Index,
        in text: String
    ) -> Range<String.Index>? {
        var lower = at
        while lower > text.startIndex {
            let previous = text.index(before: lower)
            guard isEmailLocalCharacter(text[previous]) else { break }
            lower = previous
        }
        guard lower < at else { return nil }

        var upper = text.index(after: at)
        while upper < text.endIndex,
              isEmailDomainCharacter(text[upper]) {
            upper = text.index(after: upper)
        }
        while upper > text.index(after: at), text[text.index(before: upper)] == "." {
            upper = text.index(before: upper)
        }
        let domainStart = text.index(after: at)
        guard upper > domainStart else { return nil }
        let domain = text[domainStart..<upper]
        guard domain.contains("."),
              domain.first != ".",
              domain.last != "." else {
            return nil
        }
        return lower..<upper
    }

    private static func isEmailLocalCharacter(_ character: Character) -> Bool {
        guard character.unicodeScalars.allSatisfy({ $0.value < 0x80 }) else {
            return false
        }
        return character.isLetter
            || character.isNumber
            || ".!#$%&'*+/=?^_`{|}~-".contains(character)
    }

    private static func isEmailDomainCharacter(_ character: Character) -> Bool {
        guard character.unicodeScalars.allSatisfy({ $0.value < 0x80 }) else {
            return false
        }
        return character.isLetter
            || character.isNumber
            || character == "."
            || character == "-"
    }

    private static func hasCaseInsensitivePrefix(
        _ prefix: String,
        at index: String.Index,
        in text: String
    ) -> Bool {
        guard let end = text.index(
            index,
            offsetBy: prefix.count,
            limitedBy: text.endIndex
        ) else {
            return false
        }
        return String(text[index..<end]).caseInsensitiveCompare(prefix)
            == .orderedSame
    }
}

/// CommonMark deliberately does not treat intraword underscores as emphasis,
/// and its delimiter-flanking rules can also reject a closing marker directly
/// between two CJK characters. Models nevertheless emit both forms often.
/// Normalize only ordinary inline source, with code, destinations and raw
/// autolinks protected, then remove the invisible parsing separator from the
/// AST text. This is shared by reasoning and answers in every lifecycle state.
/// 模型偶尔把引号、破折号这类标点写成转义的样子（`“`），原样显示出来是 6 个字母（2026-10-21 用户手机截图：
/// 标题"上半张：“iso” 家族"，DeepSeek。App 收 SSE 用系统 JSON 解码，真正的转义已经换回字符，
/// 推测是模型把这几个字母写进了正文，没从手机原文核实）。用户："顺手补全即可"、"你看着换吧"。
/// - 显示时换回字符，只换看得见的标点：U+2010～U+2027（连字符、破折号、弯引号、间隔号、省略号等）和
///   U+2030～U+205E（千分号、撇号、※、‼ 等）。行、段分隔符，左右方向控制符，不可见的格式符不换。
/// - 只换普通文字：代码块、行内代码不是 `Markdown.Text`，原样留着（模型在讲编码时不改它的原文）。
/// - 存的原文、"复制"出来的都不变；没写完的尾巴按原文显示，写完那段变成富文本时才换（和 `**` 一样）。
enum EscapedPunctuation {
    static func decoded(_ text: String) -> String {
        guard text.contains("\\u") else { return text }
        let scalars = Array(text.unicodeScalars)
        var output = String.UnicodeScalarView()
        var index = 0
        while index < scalars.count {
            if scalars[index] == "\\", index + 5 < scalars.count, scalars[index + 1] == "u",
               scalars[(index + 2)...(index + 5)].allSatisfy({ $0.properties.isASCIIHexDigit }),
               let value = UInt32(String(String.UnicodeScalarView(scalars[(index + 2)...(index + 5)])), radix: 16),
               (0x2010...0x2027).contains(value) || (0x2030...0x205E).contains(value),
               let scalar = Unicode.Scalar(value) {
                output.append(scalar)
                index += 6
                continue
            }
            output.append(scalars[index])
            index += 1
        }
        return String(output)
    }
}

private enum CJKInlineEmphasisCompatibility {
    private static let maximumLineUTF16 = 64_000
    private static let maximumMarkerCount = 2_048

    static func normalize(
        _ text: String,
        separatorToken: String
    ) -> String {
        guard text.contains("*") || text.contains("_") else {
            return text
        }
        guard text.utf16.count <= maximumLineUTF16 else {
            return text
        }
        let markerCount = text.reduce(into: 0) { count, character in
            if character == "*" || character == "_" {
                count += 1
            }
        }
        guard markerCount <= maximumMarkerCount else {
            return text
        }

        // 链接、网址、代码这些原样不动，但记号可以隔着它们配对（第 103 条：`请看**[链接](网址)**这里` 原来按它们切成几段
        // 各自配，链接两边的 `**` 配不上，星号露在外面、链接也不加粗）。
        var output = text
        for (marker, replacement) in [("___", "***"), ("__", "**"), ("_", "*"), ("***", "***"), ("**", "**"), ("*", "*")] {
            output = rewriteDelimitedEmphasis(
                in: output,
                marker: marker,
                replacement: replacement,
                separatorToken: separatorToken,
                protected: protectedRanges(in: output)
            )
        }
        return output
    }

    static func removingSeparators(
        from text: String,
        separatorToken: String
    ) -> String {
        guard text.contains(separatorToken) else {
            return text
        }
        return text
            .replacingOccurrences(of: " " + separatorToken, with: "")
            .replacingOccurrences(of: separatorToken + " ", with: "")
    }

    private static func protectedRanges(
        in text: String
    ) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        let literalRanges = LiteralAutolinkLexer.ranges(in: text)
        var literalIndex = 0
        var index = text.startIndex

        while index < text.endIndex {
            while literalIndex < literalRanges.count,
                  literalRanges[literalIndex].upperBound <= index {
                literalIndex += 1
            }
            if literalIndex < literalRanges.count,
               literalRanges[literalIndex].lowerBound == index {
                let range = literalRanges[literalIndex]
                ranges.append(range)
                index = range.upperBound
                literalIndex += 1
                continue
            }

            if text[index] == "`" {
                let markerStart = index
                var markerEnd = index
                while markerEnd < text.endIndex, text[markerEnd] == "`" {
                    markerEnd = text.index(after: markerEnd)
                }
                let marker = String(text[markerStart..<markerEnd])
                if let closing = text.range(
                    of: marker,
                    range: markerEnd..<text.endIndex
                ) {
                    ranges.append(markerStart..<closing.upperBound)
                    index = closing.upperBound
                } else {
                    index = markerEnd
                }
                continue
            }

            if text[index] == "["
                || (text[index] == "!"
                    && text.index(after: index) < text.endIndex
                    && text[text.index(after: index)] == "[") {
                let labelStart = text[index] == "["
                    ? index
                    : text.index(after: index)
                if let destination = linkDestinationRange(
                    from: labelStart,
                    in: text
                ) {
                    // Protect only destination/title. The visible label and
                    // image alt text remain eligible for CJK emphasis fixes.
                    ranges.append(destination)
                }
            }

            if text[index] == "<",
               let close = text[index...].firstIndex(of: ">") {
                let openingTag = String(text[index...close]).lowercased()
                if let tag = ["code", "pre", "script", "style", "textarea"]
                    .first(where: { openingTag.hasPrefix("<\($0)") }),
                   let closing = text.range(
                    of: "</\(tag)>",
                    options: [.caseInsensitive],
                    range: text.index(after: close)..<text.endIndex
                   ) {
                    ranges.append(index..<closing.upperBound)
                    index = closing.upperBound
                    continue
                }

                ranges.append(index..<text.index(after: close))
                index = text.index(after: close)
                continue
            }

            index = text.index(after: index)
        }
        return mergedRanges(ranges)
    }

    private static func linkDestinationRange(
        from start: String.Index,
        in text: String
    ) -> Range<String.Index>? {
        guard start < text.endIndex, text[start] == "[" else {
            return nil
        }

        var labelEnd = text.index(after: start)
        while labelEnd < text.endIndex {
            if text[labelEnd] == "]", !isEscaped(labelEnd, in: text) {
                break
            }
            labelEnd = text.index(after: labelEnd)
        }
        guard labelEnd < text.endIndex else {
            return nil
        }

        var destinationStart = text.index(after: labelEnd)
        while destinationStart < text.endIndex,
              text[destinationStart].isWhitespace {
            destinationStart = text.index(after: destinationStart)
        }
        guard destinationStart < text.endIndex,
              text[destinationStart] == "(" else {
            return nil
        }

        var depth = 1
        var cursor = text.index(after: destinationStart)
        while cursor < text.endIndex {
            if !isEscaped(cursor, in: text) {
                if text[cursor] == "(" {
                    depth += 1
                } else if text[cursor] == ")" {
                    depth -= 1
                    if depth == 0 {
                        return destinationStart..<text.index(after: cursor)
                    }
                }
            }
            cursor = text.index(after: cursor)
        }
        return nil
    }

    private static func mergedRanges(
        _ ranges: [Range<String.Index>]
    ) -> [Range<String.Index>] {
        let sorted = ranges.sorted { lhs, rhs in
            lhs.lowerBound < rhs.lowerBound
                || (lhs.lowerBound == rhs.lowerBound
                    && lhs.upperBound < rhs.upperBound)
        }
        var output: [Range<String.Index>] = []
        for range in sorted {
            guard let last = output.last else {
                output.append(range)
                continue
            }
            if range.lowerBound <= last.upperBound {
                output[output.count - 1] = (
                    last.lowerBound..<max(last.upperBound, range.upperBound)
                )
            } else {
                output.append(range)
            }
        }
        return output
    }

    private static func rewriteDelimitedEmphasis(
        in text: String,
        marker: String,
        replacement: String,
        separatorToken: String,
        protected: [Range<String.Index>]
    ) -> String {
        var output = ""
        var index = text.startIndex
        var nextProtected = 0

        while index < text.endIndex {
            while nextProtected < protected.count, protected[nextProtected].upperBound <= index {
                nextProtected += 1
            }
            if nextProtected < protected.count, protected[nextProtected].lowerBound == index {
                let range = protected[nextProtected]
                output += text[range]
                index = range.upperBound
                continue
            }
            guard text[index...].hasPrefix(marker),
                  isExactMarkerRun(marker, at: index, in: text),
                  !isEscaped(index, in: text),
                  let contentStart = text.index(
                    index,
                    offsetBy: marker.count,
                    limitedBy: text.endIndex
                  ),
                  let closing = closingMarkerRange(
                    after: contentStart,
                    in: text,
                    marker: marker,
                    protected: protected
                  ) else {
                output.append(text[index])
                index = text.index(after: index)
                continue
            }

            let content = String(text[contentStart..<closing.lowerBound])
            // 里面没有中文的一对（`**Vero**`）整对照抄、从收尾记号后面接着找（第 150 条）：原来只跳过一个字符，
            // 收尾那个 `**` 又被当成新的开头，和下一对的开头配上，`**Vero**（真）、**Ansa**` 整行配错、星号露出来。
            guard content.containsCJKForMarkdown else {
                output += text[index..<closing.upperBound]
                index = closing.upperBound
                continue
            }

            // 开头那侧（2026-10-13，问题清单第 49 条）：`这张**“示例”**` 里
            // 开头记号前面是字、后面紧跟标点，CommonMark 不认它是开头。
            // 只在这种会被卡住的时候在前面垫一个空格加分隔，解析完一起删掉。
            if index > text.startIndex,
               let first = content.first,
               first.isMarkdownPunctuation,
               case let previous = text[text.index(before: index)],
               !previous.isWhitespace,
               !previous.isMarkdownPunctuation {
                output += separatorToken + " "
            }
            output += replacement
            output += content
            output += replacement
            if closing.upperBound < text.endIndex,
               String(text[closing.upperBound]).containsCJKForMarkdown {
                output += " " + separatorToken
            }
            index = closing.upperBound
        }
        return output
    }

    private static func closingMarkerRange(
        after start: String.Index,
        in text: String,
        marker: String,
        protected: [Range<String.Index>]
    ) -> Range<String.Index>? {
        var searchStart = start
        while let range = text.range(
            of: marker,
            range: searchStart..<text.endIndex
        ) {
            if let inside = protected.first(where: { $0.contains(range.lowerBound) }) {
                searchStart = inside.upperBound
                continue
            }
            if isExactMarkerRun(marker, at: range.lowerBound, in: text),
               !isEscaped(range.lowerBound, in: text) {
                return range
            }
            searchStart = range.upperBound
        }
        return nil
    }

    private static func isExactMarkerRun(
        _ marker: String,
        at index: String.Index,
        in text: String
    ) -> Bool {
        guard let markerCharacter = marker.first,
              marker.allSatisfy({ $0 == markerCharacter }),
              text[index...].hasPrefix(marker),
              let markerEnd = text.index(
                index,
                offsetBy: marker.count,
                limitedBy: text.endIndex
              ) else {
            return false
        }
        if index > text.startIndex,
           text[text.index(before: index)] == markerCharacter {
            return false
        }
        if markerEnd < text.endIndex,
           text[markerEnd] == markerCharacter {
            return false
        }
        return true
    }

    private static func isEscaped(
        _ index: String.Index,
        in text: String
    ) -> Bool {
        var slashCount = 0
        var cursor = index
        while cursor > text.startIndex {
            let previous = text.index(before: cursor)
            guard text[previous] == "\\" else {
                break
            }
            slashCount += 1
            cursor = previous
        }
        return !slashCount.isMultiple(of: 2)
    }
}

private extension Character {
    /// CommonMark 判断记号能不能开头、结尾时说的"标点"：Unicode 的 P 类和 S 类。
    var isMarkdownPunctuation: Bool {
        isPunctuation || isSymbol
    }
}

private extension String {
    var containsCJKForMarkdown: Bool {
        unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x3400...0x4DBF,
                 0x4E00...0x9FFF,
                 0xF900...0xFAFF,
                 0x20000...0x2A6DF,
                 0x2A700...0x2B73F,
                 0x2B740...0x2B81F,
                 0x2B820...0x2CEAF,
                 0x3040...0x30FF,
                 0xAC00...0xD7AF:
                return true
            default:
                return false
            }
        }
    }
}

// MARK: - LaTeX placeholder extension

private struct MathPlaceholder {
    let latex: String
    let source: String
    let isDisplay: Bool
}

/// Protects TeX delimiters before CommonMark parsing. CommonMark correctly
/// treats `\(` and `\[` as Markdown escapes; without this pass those slashes
/// disappear before the math renderer ever sees them. Code spans, fenced code,
/// link destinations, autolinks and URLs remain opaque.
private struct MathPlaceholderPreprocessor {
    private let originalSource: String
    private let namespace: String
    private let cjkSeparator: String
    private var nextIdentifier = 0
    private(set) var placeholders: [String: MathPlaceholder] = [:]

    var tokenNamespace: String {
        namespace
    }

    var cjkSeparatorToken: String {
        cjkSeparator
    }

    init(source: String) {
        originalSource = source
        var candidate = "WENXIAPRIVATEMATHTOKEN"
        while source.contains(candidate) {
            candidate.append("Q")
        }
        namespace = candidate

        var separatorCandidate = "\u{2060}WENXIACJKSEPARATOR\u{2060}"
        while source.contains(separatorCandidate) {
            separatorCandidate.insert("Q", at: separatorCandidate.index(before: separatorCandidate.endIndex))
        }
        cjkSeparator = separatorCandidate
    }

    mutating func process() -> String {
        let normalized = originalSource
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let blockProtected = protectDisplayMathBlocks(in: normalized)
        return protectInlineMath(in: blockProtected)
    }

    private mutating func makePlaceholder(
        latex: String,
        source: String,
        isDisplay: Bool
    ) -> String {
        let token = "\(namespace)\(String(format: "%08X", nextIdentifier))END"
        nextIdentifier += 1
        placeholders[token] = MathPlaceholder(
            latex: latex.trimmingCharacters(in: .whitespacesAndNewlines),
            source: source,
            isDisplay: isDisplay
        )
        return token
    }

    private mutating func protectDisplayMathBlocks(in source: String) -> String {
        let lines = source.components(separatedBy: "\n")
        let codeLines = indentedCodeLines(in: source, lines: lines)
        var output: [String] = []
        output.reserveCapacity(lines.count)
        var index = 0
        var fence: Fence?
        var htmlBlock: HTMLBlockFence?

        while index < lines.count {
            let line = lines[index]
            let context = LineContext(line)

            if let activeHTMLBlock = htmlBlock {
                output.append(line)
                if activeHTMLBlock.closes(context.trimmedContent) {
                    htmlBlock = nil
                }
                index += 1
                continue
            }

            if let openingHTMLBlock = HTMLBlockFence.opening(
                context.trimmedContent
            ) {
                output.append(line)
                if !openingHTMLBlock.closes(context.trimmedContent) {
                    htmlBlock = openingHTMLBlock
                }
                index += 1
                continue
            }

            if let activeFence = fence {
                output.append(line)
                if activeFence.closes(context.trimmedContent) {
                    fence = nil
                }
                index += 1
                continue
            }

            if let openingFence = Fence.opening(context.trimmedContent) {
                output.append(line)
                fence = openingFence
                index += 1
                continue
            }

            if context.isIndentedCode && codeLines.contains(index + 1) {
                output.append(line)
                index += 1
                continue
            }

            if let protected = delimitedBlock(
                lines: lines,
                startingAt: index,
                opening: "$$",
                closing: "$$"
            ) ?? delimitedBlock(
                lines: lines,
                startingAt: index,
                opening: "\\[",
                closing: "\\]"
            ) {
                let token = makePlaceholder(
                    latex: protected.latex,
                    source: protected.source,
                    isDisplay: true
                )
                output.append(context.prefix + token)
                index = protected.nextIndex
                continue
            }

            if let protected = environmentBlock(
                lines: lines,
                startingAt: index
            ) {
                let token = makePlaceholder(
                    latex: protected.latex,
                    source: protected.source,
                    isDisplay: true
                )
                output.append(context.prefix + token)
                index = protected.nextIndex
                continue
            }

            if let protected = bracketCompatibilityBlock(
                lines: lines,
                startingAt: index
            ) {
                let token = makePlaceholder(
                    latex: protected.latex,
                    source: protected.source,
                    isDisplay: true
                )
                output.append(context.prefix + token)
                index = protected.nextIndex
                continue
            }

            output.append(line)
            index += 1
        }

        return output.joined(separator: "\n")
    }

    private func delimitedBlock(
        lines: [String],
        startingAt index: Int,
        opening: String,
        closing: String
    ) -> ProtectedBlock? {
        guard lines.indices.contains(index) else {
            return nil
        }
        let first = LineContext(lines[index]).trimmedContent
        guard first.hasPrefix(opening) else {
            return nil
        }

        let afterOpening = String(first.dropFirst(opening.count))
        if let closeRange = afterOpening.range(of: closing),
           afterOpening[closeRange.upperBound...]
            .trimmingCharacters(in: .whitespaces).isEmpty {
            let latex = String(afterOpening[..<closeRange.lowerBound])
            return ProtectedBlock(
                latex: latex,
                source: first,
                nextIndex: index + 1
            )
        }

        var mathLines: [String] = []
        var sourceLines: [String] = [first]
        let firstContent = afterOpening.trimmingCharacters(in: .whitespaces)
        if !firstContent.isEmpty {
            mathLines.append(firstContent)
        }

        var cursor = index + 1
        while cursor < lines.count {
            let content = LineContext(lines[cursor]).content
            sourceLines.append(content)
            if let closeRange = content.range(of: closing),
               content[closeRange.upperBound...]
                .trimmingCharacters(in: .whitespaces).isEmpty {
                let beforeClose = String(content[..<closeRange.lowerBound])
                    .trimmingCharacters(in: .whitespaces)
                if !beforeClose.isEmpty {
                    mathLines.append(beforeClose)
                }
                return ProtectedBlock(
                    latex: mathLines.joined(separator: "\n"),
                    source: sourceLines.joined(separator: "\n"),
                    nextIndex: cursor + 1
                )
            }
            mathLines.append(content)
            cursor += 1
        }

        // An unclosed delimiter is malformed Markdown/TeX. Preserve it as
        // literal source; never consume the rest of a model answer.
        return nil
    }

    private func environmentBlock(
        lines: [String],
        startingAt index: Int
    ) -> ProtectedBlock? {
        guard lines.indices.contains(index) else {
            return nil
        }
        let content = LineContext(lines[index]).trimmedContent
        guard let environment = environmentName(in: content) else {
            return nil
        }
        let closing = "\\end{\(environment)}"
        var cursor = index
        var collected: [String] = []
        while cursor < lines.count {
            let candidate = LineContext(lines[cursor]).content
            collected.append(candidate)
            if candidate.contains(closing) {
                return ProtectedBlock(
                    latex: collected.joined(separator: "\n"),
                    source: collected.joined(separator: "\n"),
                    nextIndex: cursor + 1
                )
            }
            cursor += 1
        }
        return nil
    }

    private func bracketCompatibilityBlock(
        lines: [String],
        startingAt index: Int
    ) -> ProtectedBlock? {
        guard lines.indices.contains(index),
              LineContext(lines[index]).trimmedContent == "[" else {
            return nil
        }
        var cursor = index + 1
        var collected: [String] = []
        while cursor < lines.count {
            let content = LineContext(lines[cursor]).content
            if content.trimmingCharacters(in: .whitespaces) == "]" {
                let latex = collected.joined(separator: "\n")
                guard looksLikeDisplayMath(latex) else {
                    return nil
                }
                return ProtectedBlock(
                    latex: latex,
                    source: (["["] + collected + ["]"])
                        .joined(separator: "\n"),
                    nextIndex: cursor + 1
                )
            }
            collected.append(content)
            cursor += 1
        }
        return nil
    }

    private mutating func protectInlineMath(in source: String) -> String {
        let lines = source.components(separatedBy: "\n")
        let codeLines = indentedCodeLines(in: source, lines: lines)
        var output: [String] = []
        output.reserveCapacity(lines.count)
        var fence: Fence?
        var openCodeSpanMarker: String?
        var htmlBlock: HTMLBlockFence?

        for (lineIndex, line) in lines.enumerated() {
            let lineContext = LineContext(line)
            let content = lineContext.trimmedContent
            if let activeHTMLBlock = htmlBlock {
                output.append(line)
                if activeHTMLBlock.closes(content) {
                    htmlBlock = nil
                }
                continue
            }
            if let openingHTMLBlock = HTMLBlockFence.opening(content) {
                output.append(line)
                if !openingHTMLBlock.closes(content) {
                    htmlBlock = openingHTMLBlock
                }
                continue
            }
            if let activeFence = fence {
                output.append(line)
                if activeFence.closes(content) {
                    fence = nil
                }
                continue
            }
            if let openingFence = Fence.opening(content) {
                output.append(line)
                fence = openingFence
                continue
            }
            if lineContext.isIndentedCode && codeLines.contains(lineIndex + 1) {
                output.append(line)
                continue
            }
            let startedInsideCodeSpan = openCodeSpanMarker != nil
            let protectedLine = protectInlineMath(
                inLine: line,
                openCodeSpanMarker: &openCodeSpanMarker,
                literalAutolinkRanges: literalAutolinkRanges(in: line)
            )
            // A CommonMark code span may cross a newline. If this line starts
            // or ends inside one, leave the whole line byte-for-byte alone;
            // otherwise the CJK compatibility pass is free to work outside
            // the code/link/HTML ranges it recognizes locally.
            if startedInsideCodeSpan || openCodeSpanMarker != nil {
                output.append(protectedLine)
            } else {
                output.append(
                    CJKInlineEmphasisCompatibility.normalize(
                        protectedLine,
                        separatorToken: cjkSeparator
                    )
                )
            }
        }
        return output.joined(separator: "\n")
    }

    /// Four spaces can be a nested list or a continuation paragraph. Ask
    /// CommonMark for code ranges only when the input has ambiguous indentation;
    /// top-level and list-local code stays opaque, including its dollar signs.
    private func indentedCodeLines(in source: String, lines: [String]) -> Set<Int> {
        guard lines.contains(where: { LineContext($0).isIndentedCode }) else { return [] }
        let document = Markdown.Document(parsing: source, options: [.disableSmartOpts])
        var pending: [any Markdown.Markup] = [document]
        var result: Set<Int> = []
        while let node = pending.popLast() {
            if node is Markdown.CodeBlock, let range = node.range {
                result.formUnion(range.lowerBound.line...range.upperBound.line)
            } else { pending.append(contentsOf: node.children) }
        }
        return result
    }

    private mutating func protectInlineMath(
        inLine line: String,
        openCodeSpanMarker: inout String?,
        literalAutolinkRanges: [Range<String.Index>]
    ) -> String {
        if isLinkReferenceDefinition(line) {
            return line
        }
        var output = ""
        output.reserveCapacity(line.count)
        var index = line.startIndex
        var autolinkIndex = 0

        while index < line.endIndex {
            if let marker = openCodeSpanMarker {
                guard let closing = line.range(
                    of: marker,
                    range: index..<line.endIndex
                ) else {
                    output += line[index...]
                    return output
                }
                output += line[index..<closing.upperBound]
                index = closing.upperBound
                openCodeSpanMarker = nil
                continue
            }

            if line[index] == "`" {
                var markerEnd = index
                while markerEnd < line.endIndex, line[markerEnd] == "`" {
                    markerEnd = line.index(after: markerEnd)
                }
                let marker = String(line[index..<markerEnd])
                if let closing = line.range(
                    of: marker,
                    range: markerEnd..<line.endIndex
                ) {
                    output += line[index..<closing.upperBound]
                    index = closing.upperBound
                } else {
                    openCodeSpanMarker = marker
                    output += line[index...]
                    return output
                }
                continue
            }

            while autolinkIndex < literalAutolinkRanges.count,
                  literalAutolinkRanges[autolinkIndex].upperBound <= index {
                autolinkIndex += 1
            }
            if autolinkIndex < literalAutolinkRanges.count,
               literalAutolinkRanges[autolinkIndex].lowerBound == index {
                let range = literalAutolinkRanges[autolinkIndex]
                output += markdownOpaqueLiteral(String(line[range]))
                index = range.upperBound
                autolinkIndex += 1
                continue
            }

            if line[index] == "]",
               let next = line.index(index, offsetBy: 1, limitedBy: line.endIndex),
               next < line.endIndex,
               line[next] == "(" {
                let end = endOfLinkDestination(startingAt: index, in: line)
                output += line[index..<end]
                index = end
                continue
            }

            if line[index] == "<",
               let close = line[index...].firstIndex(of: ">") {
                let openingTag = String(line[index...close]).lowercased()
                if let tag = ["code", "pre", "script", "style", "textarea"]
                    .first(where: { openingTag.hasPrefix("<\($0)") }),
                   let closing = line.range(
                    of: "</\(tag)>",
                    options: [.caseInsensitive],
                    range: line.index(after: close)..<line.endIndex
                   ) {
                    output += line[index..<closing.upperBound]
                    index = closing.upperBound
                    continue
                }
                let end = line.index(after: close)
                output += line[index..<end]
                index = end
                continue
            }

            if line[index...].hasPrefix("\\("),
               !isEscaped(index, in: line),
               let close = closingRange(
                for: "\\)",
                after: line.index(index, offsetBy: 2),
                in: line
               ) {
                let contentStart = line.index(index, offsetBy: 2)
                let latex = String(line[contentStart..<close.lowerBound])
                if !latex.trimmingCharacters(in: .whitespaces).isEmpty {
                    let raw = String(line[index..<close.upperBound])
                    let token = makePlaceholder(
                        latex: latex,
                        source: raw,
                        isDisplay: false
                    )
                    output += token
                    index = close.upperBound
                    continue
                }
            }

            if line[index] == "$", !isEscaped(index, in: line) {
                let isDouble = line[index...].hasPrefix("$$")
                let delimiter = isDouble ? "$$" : "$"
                let contentStart = line.index(index, offsetBy: delimiter.count)
                if let close = closingRange(
                    for: delimiter,
                    after: contentStart,
                    in: line
                ) {
                    let latex = String(line[contentStart..<close.lowerBound])
                    if (isDouble && !latex.trimmingCharacters(in: .whitespaces).isEmpty)
                        || (!isDouble && isValidDollarMath(latex, closingAt: close.lowerBound, in: line)) {
                        let raw = String(line[index..<close.upperBound])
                        let token = makePlaceholder(
                            latex: latex,
                            source: raw,
                            isDisplay: isDouble
                        )
                        output += token
                        index = close.upperBound
                        continue
                    }
                }
            }

            output.append(line[index])
            index = line.index(after: index)
        }
        return output
    }

    private func literalAutolinkRanges(
        in line: String
    ) -> [Range<String.Index>] {
        LiteralAutolinkLexer.ranges(in: line)
    }

    private func markdownOpaqueLiteral(_ source: String) -> String {
        var output = ""
        output.reserveCapacity(source.count)
        for character in source {
            switch character {
            case "\\", "`", "*", "_", "{", "}", "[", "]", "<", ">", "~":
                output.append("\\")
                output.append(character)
            default:
                output.append(character)
            }
        }
        return output
    }

    private func closingRange(
        for delimiter: String,
        after start: String.Index,
        in text: String
    ) -> Range<String.Index>? {
        var searchStart = start
        while let range = text.range(
            of: delimiter,
            range: searchStart..<text.endIndex
        ) {
            if !isEscaped(range.lowerBound, in: text) {
                return range
            }
            searchStart = range.upperBound
        }
        return nil
    }

    private func endOfLinkDestination(
        startingAt labelEnd: String.Index,
        in text: String
    ) -> String.Index {
        let opening = text.index(after: labelEnd)
        var cursor = text.index(after: opening)
        var depth = 1
        while cursor < text.endIndex {
            if !isEscaped(cursor, in: text) {
                if text[cursor] == "(" {
                    depth += 1
                } else if text[cursor] == ")" {
                    depth -= 1
                    if depth == 0 {
                        return text.index(after: cursor)
                    }
                }
            }
            cursor = text.index(after: cursor)
        }
        return text.index(after: opening)
    }

    private func isValidDollarMath(
        _ raw: String,
        closingAt closing: String.Index,
        in source: String
    ) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let rawFirst = raw.first,
              let rawLast = raw.last,
              !rawFirst.isWhitespace,
              !rawLast.isWhitespace,
              let first = trimmed.first,
              let last = trimmed.last,
              !first.isWhitespace,
              !last.isWhitespace else {
            return false
        }
        let afterClosing = source.index(after: closing)
        if first.isNumber,
           afterClosing < source.endIndex,
           source[afterClosing].isNumber {
            return false
        }
        if first.isNumber,
           (trimmed.contains("<") || trimmed.contains(">")),
           !trimmed.contains("\\") {
            return false
        }
        return true
    }

    private func isLinkReferenceDefinition(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("["),
              let closingLabel = trimmed.firstIndex(of: "]") else {
            return false
        }
        let afterLabel = trimmed.index(after: closingLabel)
        return afterLabel < trimmed.endIndex && trimmed[afterLabel] == ":"
    }

    private func looksLikeInlineMath(_ text: String) -> Bool {
        if text.contains("\\") {
            return true
        }
        let mathCharacters = CharacterSet(
            charactersIn: "^_=+*/<>(){}[]|≤≥≠√∑∫πθλμναβγ"
        )
        if text.unicodeScalars.contains(where: mathCharacters.contains) {
            return true
        }
        if text.count == 1 {
            return text.unicodeScalars.allSatisfy {
                CharacterSet.letters.contains($0)
                    || CharacterSet.decimalDigits.contains($0)
            }
        }
        if text.count == 2 {
            let scalars = Array(text.unicodeScalars)
            return scalars.allSatisfy {
                CharacterSet.letters.contains($0)
                    || CharacterSet.decimalDigits.contains($0)
            } && scalars.contains(where: CharacterSet.decimalDigits.contains)
        }
        return false
    }

    private func isEscaped(_ index: String.Index, in text: String) -> Bool {
        var slashCount = 0
        var cursor = index
        while cursor > text.startIndex {
            let previous = text.index(before: cursor)
            guard text[previous] == "\\" else {
                break
            }
            slashCount += 1
            cursor = previous
        }
        return !slashCount.isMultiple(of: 2)
    }

    private func environmentName(in line: String) -> String? {
        guard line.hasPrefix("\\begin{") else {
            return nil
        }
        let start = line.index(line.startIndex, offsetBy: 7)
        guard let end = line[start...].firstIndex(of: "}") else {
            return nil
        }
        let name = String(line[start..<end])
        let supported: Set<String> = [
            "equation", "equation*", "align", "align*", "aligned",
            "gather", "gather*", "gathered", "multline", "multline*",
            "cases", "matrix", "pmatrix", "bmatrix", "Bmatrix",
            "vmatrix", "Vmatrix", "smallmatrix", "array", "split",
            "eqnarray"
        ]
        return supported.contains(name) ? name : nil
    }

    private func looksLikeDisplayMath(_ text: String) -> Bool {
        text.contains("\\")
            || text.contains("^")
            || text.contains("_")
            || text.contains("=")
            || text.contains("frac")
            || text.contains("int")
    }
}

private struct ProtectedBlock {
    let latex: String
    let source: String
    let nextIndex: Int
}

private struct LineContext {
    let prefix: String
    let content: String
    let isIndentedCode: Bool

    var trimmedContent: String {
        content.trimmingCharacters(in: .whitespaces)
    }

    init(_ line: String) {
        var cursor = line.startIndex
        var maximumIndentWidth = 0

        func whitespaceWidth(
            from start: String.Index,
            to end: String.Index
        ) -> Int {
            line[start..<end].reduce(into: 0) { width, character in
                width += character == "\t" ? 4 : 1
            }
        }

        let initialWhitespaceStart = cursor
        while cursor < line.endIndex,
              line[cursor] == " " || line[cursor] == "\t" {
            cursor = line.index(after: cursor)
        }
        maximumIndentWidth = max(
            maximumIndentWidth,
            whitespaceWidth(from: initialWhitespaceStart, to: cursor)
        )

        while cursor < line.endIndex, line[cursor] == ">" {
            cursor = line.index(after: cursor)
            if cursor < line.endIndex, line[cursor] == " " {
                cursor = line.index(after: cursor)
            }
            let quoteWhitespaceStart = cursor
            while cursor < line.endIndex, line[cursor] == " " {
                cursor = line.index(after: cursor)
            }
            maximumIndentWidth = max(
                maximumIndentWidth,
                whitespaceWidth(from: quoteWhitespaceStart, to: cursor)
            )
        }

        let possibleMarkerStart = cursor
        var consumedListMarker = false
        if cursor < line.endIndex,
           (line[cursor] == "-" || line[cursor] == "+" || line[cursor] == "*"),
           let afterMarker = line.index(cursor, offsetBy: 1, limitedBy: line.endIndex),
           afterMarker < line.endIndex,
           line[afterMarker] == " " || line[afterMarker] == "\t" {
            cursor = line.index(after: afterMarker)
            consumedListMarker = true
        } else {
            var digitEnd = cursor
            while digitEnd < line.endIndex, line[digitEnd].isNumber {
                digitEnd = line.index(after: digitEnd)
            }
            if digitEnd > cursor,
               digitEnd < line.endIndex,
               line[digitEnd] == "." || line[digitEnd] == ")" {
                let separator = line.index(after: digitEnd)
                if separator < line.endIndex,
                   line[separator] == " " || line[separator] == "\t" {
                    cursor = line.index(after: separator)
                    consumedListMarker = true
                } else {
                    cursor = possibleMarkerStart
                }
            }
        }

        if consumedListMarker {
            // A list marker consumes its first separator above. Four further
            // columns introduce indented code inside the item; math scanning
            // must leave that code opaque just like a top-level indented block.
            var contentCursor = cursor
            while contentCursor < line.endIndex,
                  line[contentCursor] == " " || line[contentCursor] == "\t" {
                contentCursor = line.index(after: contentCursor)
            }
            maximumIndentWidth = max(
                maximumIndentWidth,
                whitespaceWidth(from: cursor, to: contentCursor)
            )
        }

        prefix = String(line[..<cursor])
        content = String(line[cursor...])
        isIndentedCode = maximumIndentWidth >= 4
    }
}

private struct Fence {
    let marker: Character
    let length: Int

    static func opening(_ line: String) -> Fence? {
        guard let first = line.first, first == "`" || first == "~" else {
            return nil
        }
        let count = line.prefix { $0 == first }.count
        guard count >= 3 else {
            return nil
        }
        return Fence(marker: first, length: count)
    }

    func closes(_ line: String) -> Bool {
        guard line.first == marker else {
            return false
        }
        let count = line.prefix { $0 == marker }.count
        guard count >= length else {
            return false
        }
        return line.dropFirst(count).allSatisfy(\.isWhitespace)
    }
}

private struct HTMLBlockFence {
    let tag: String

    static func opening(_ line: String) -> HTMLBlockFence? {
        let lowercased = line.lowercased()
        for tag in ["pre", "code", "script", "style", "textarea"] {
            if lowercased.hasPrefix("<\(tag)") {
                return HTMLBlockFence(tag: tag)
            }
        }
        return nil
    }

    func closes(_ line: String) -> Bool {
        line.range(
            of: "</\(tag)>",
            options: [.caseInsensitive]
        ) != nil
    }
}

// MARK: - 富文本写法补充（2026-10-07）

/// 单个波浪线还是两个：GFM 的删除线节点不记得用了几个波浪线，按节点在源文里的起点（行号、UTF-8 列号，
/// 都从 1 开始，指向开头那串波浪线的第一个）回头看。源文里没有 `~` 时不建。
struct TildeSource {
    private let bytes: [UInt8]
    private let lineStarts: [Int]

    init?(_ source: String) {
        guard source.contains("~") else { return nil }
        bytes = Array(source.utf8)
        var starts = [0]
        for (index, byte) in bytes.enumerated() where byte == UInt8(ascii: "\n") {
            starts.append(index + 1)
        }
        lineStarts = starts
    }

    func isSingleTilde(at location: SourceLocation?) -> Bool {
        guard let location, location.line >= 1, location.line <= lineStarts.count, location.column >= 1 else {
            return false
        }
        let offset = lineStarts[location.line - 1] + location.column - 1
        guard offset < bytes.count, bytes[offset] == UInt8(ascii: "~") else { return false }
        return offset + 1 >= bytes.count || bytes[offset + 1] != UInt8(ascii: "~")
    }
}

/// HTML 块：只由外壳标签（div、p、center 等）、折叠块（details/summary）、注释和行内白名单标签组成的块，
/// 去掉外壳和注释，summary 变成加粗的一行，剩下的文字交给 Markdown 再解析一遍（每行去掉行首空白，免得
/// 缩进被当成代码块）。不做真的折叠，内容一直展开（用户 10-07："不用真的给出折叠"）。块里有别的标签
/// （表格、图片、链接、脚本等）、注释没写完，或者什么都没去掉，返回 nil，整块照原样显示。不执行任何 HTML。
enum SafeHTMLBlock {
    private static let shells: Set<String> = [
        "div", "p", "center", "section", "article", "header", "footer", "main", "aside", "figure", "figcaption",
        "details",
    ]
    private static let inlineTags: Set<String> = [
        "u", "ins", "mark", "b", "strong", "i", "em", "s", "del", "strike", "kbd", "code", "sup", "sub", "small",
        "big", "abbr", "span", "font", "progress", "meter", "br",
    ]
    private static let knownNames = Array(shells.union(inlineTags)) + ["summary"]

    static func unwrappedSource(_ html: String) -> String? {
        var output = ""
        var changed = false
        var boldSummary = false
        var nextSummaryClose: String.Index?
        var noSummaryCloseLeft = false
        var index = html.startIndex
        scanning: while index < html.endIndex {
            let character = html[index]
            let next = html.index(after: index)
            guard character == "<" else {
                output.append(character)
                index = next
                continue
            }
            if html[index...].hasPrefix("<!--") {
                guard let end = html.range(of: "-->", range: index..<html.endIndex) else { return nil }
                output += "\n\n"
                changed = true
                index = end.upperBound
                continue
            }
            let isClosing = next < html.endIndex && html[next] == "/"
            let nameStart = isClosing ? html.index(after: next) : next
            let nameEnd = html[nameStart...].firstIndex { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
                ?? html.endIndex
            let name = html[nameStart..<nameEnd].lowercased()
            let scan: TagScan = name.first?.isLetter == true ? scanTag(in: html, from: nameEnd) : .notTag
            let close: String.Index
            switch scan {
            case let .closed(at):
                close = at
            case .unfinished where knownNames.contains(where: { $0.hasPrefix(name) }),
                 .notTag where name.isEmpty && html[nameStart...].allSatisfy(\.isWhitespace):
                // 流式输出写到一半的标签（`<`、`</`、`<summ`、`<div align="cen`），先不显示。
                // 解析器会给最后一行补上换行，所以只看有没有 `>`，不看后面有没有空白。
                changed = true
                break scanning
            case .notTag, .unfinished:
                // 不是标签（如 `x<y 时`），`<` 照原样。
                output.append(character)
                index = next
                continue scanning
            }
            var resume = html.index(after: close)
            if name == "summary" {
                // 标题加粗单独一行（前后的空白去掉，免得 `<b>` 单独占一行被当成 HTML 块）。
                if isClosing {
                    if boldSummary {
                        while output.last?.isWhitespace == true { output.removeLast() }
                    }
                    output += boldSummary ? "</b>\n\n" : "\n\n"
                    boldSummary = false
                } else {
                    // 后面有 `</summary>` 才加粗（流式输出时还没写到就先不加粗）；找到的位置记着，不重复找。
                    if !noSummaryCloseLeft, nextSummaryClose.map({ $0 < resume }) ?? true {
                        nextSummaryClose = html.range(
                            of: "</summary>", options: .caseInsensitive, range: resume..<html.endIndex
                        )?.lowerBound
                        noSummaryCloseLeft = nextSummaryClose == nil
                    }
                    boldSummary = !noSummaryCloseLeft
                    output += boldSummary ? "\n\n<b>" : "\n\n"
                    if boldSummary {
                        resume = html[resume...].firstIndex { !$0.isWhitespace } ?? html.endIndex
                    }
                }
                changed = true
            } else if shells.contains(name) {
                output += "\n\n"
                changed = true
            } else if inlineTags.contains(name) {
                output += html[index...close]
            } else {
                return nil
            }
            index = resume
        }
        guard changed else { return nil }
        return output.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.drop(while: { $0 == " " || $0 == "\t" }) }
            .joined(separator: "\n")
    }

    private enum TagScan {
        case closed(at: String.Index)
        /// 先碰到了别的 `<`。
        case notTag
        /// 到结尾都没有 `>`。
        case unfinished
    }

    /// 从标签名后面找结尾的 `>`，引号里的不算。每个 `<` 最多扫到下一个 `<`，到结尾就整块停下，所以是线性的。
    private static func scanTag(in html: String, from start: String.Index) -> TagScan {
        var quote: Character?
        var index = start
        while index < html.endIndex {
            let character = html[index]
            if let open = quote {
                if character == open { quote = nil }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character == ">" {
                return .closed(at: index)
            } else if character == "<" {
                return .notTag
            }
            index = html.index(after: index)
        }
        return .unfinished
    }
}

/// 两种模型常用、CommonMark 不认的写法：`x^2^` 显示成上标；`:smile:` 这类常用表情代码换成表情。
/// 只看 `.text`（相邻的先拼起来：解析器会在 `_` 等符号处把文字拆成几段），行内代码、公式、链接地址
/// 都不碰；认不出的照原样。
enum TextShortcuts {
    static func applying(to input: [RichMarkdownInline]) -> [RichMarkdownInline] {
        guard input.contains(where: {
            if case let .text(value) = $0 { return value.contains(":") || value.contains("^") }
            return false
        }) else {
            return input
        }
        var output: [RichMarkdownInline] = []
        var run = ""
        for inline in input {
            if case let .text(value) = inline {
                run += value
                continue
            }
            if !run.isEmpty {
                output += transformed(run)
                run = ""
            }
            output.append(inline)
        }
        if !run.isEmpty {
            output += transformed(run)
        }
        return output
    }

    private static func transformed(_ text: String) -> [RichMarkdownInline] {
        var result: [RichMarkdownInline] = []
        var buffer = ""
        var previous: Character?
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            // 表情代码前后不能紧贴英文字母或数字（`1:100:2` 这种比例不换）。
            if character == ":", !isASCIIWordCharacter(previous),
               let match = emoji(in: text, after: index) {
                buffer += match.emoji
                previous = ":"
                index = match.end
                continue
            }
            // 上标要贴着前一个字（`x^2^`），单独的 `^o^` 之类不算。
            if character == "^", let before = previous, !before.isWhitespace,
               let match = superscript(in: text, after: index) {
                if !buffer.isEmpty {
                    result.append(.text(buffer))
                    buffer = ""
                }
                result.append(.scaled(.superscript, [.text(match.content)]))
                previous = "^"
                index = match.end
                continue
            }
            buffer.append(character)
            previous = character
            index = text.index(after: index)
        }
        if !buffer.isEmpty {
            result.append(.text(buffer))
        }
        return result
    }

    /// `^内容^`：1～32 个字符，不含空白、`^` 和方括号（`[^1]` 是脚注写法），至少有一个字母或数字
    /// （`^_^` 不算）；后面不能紧跟英文字母或数字（`x^2+y^2` 不算）。
    private static func superscript(
        in text: String,
        after caret: String.Index
    ) -> (content: String, end: String.Index)? {
        var index = text.index(after: caret)
        var content = ""
        while index < text.endIndex {
            let character = text[index]
            if character == "^" {
                let end = text.index(after: index)
                guard content.contains(where: { $0.isLetter || $0.isNumber }),
                      end == text.endIndex || !isASCIIWordCharacter(text[end]) else {
                    return nil
                }
                return (content, end)
            }
            guard content.count < 32, !character.isWhitespace, character != "[", character != "]" else {
                return nil
            }
            content.append(character)
            index = text.index(after: index)
        }
        return nil
    }

    /// `:名字:`：名字只含小写字母、数字和 `_` `+` `-`，在下面的常用表里才换。
    private static func emoji(
        in text: String,
        after colon: String.Index
    ) -> (emoji: String, end: String.Index)? {
        var index = text.index(after: colon)
        var name = ""
        while index < text.endIndex {
            let character = text[index]
            if character == ":" {
                let end = text.index(after: index)
                guard let emoji = table[name],
                      end == text.endIndex || !isASCIIWordCharacter(text[end]) else {
                    return nil
                }
                return (emoji, end)
            }
            guard name.count < 40, character.isASCII,
                  character.isLowercase || character.isNumber || "_+-".contains(character) else {
                return nil
            }
            name.append(character)
            index = text.index(after: index)
        }
        return nil
    }

    private static func isASCIIWordCharacter(_ character: Character?) -> Bool {
        guard let character, character.isASCII else { return false }
        return character.isLetter || character.isNumber
    }

    /// GitHub 表情代码里常用的一部分（名字照 GitHub）。
    private static let table: [String: String] = [
        // 表情
        "smile": "😄", "smiley": "😃", "grinning": "😀", "grin": "😁", "laughing": "😆", "satisfied": "😆",
        "joy": "😂", "rofl": "🤣", "sweat_smile": "😅", "wink": "😉", "blush": "😊", "innocent": "😇",
        "slightly_smiling_face": "🙂", "upside_down_face": "🙃", "relaxed": "☺️", "heart_eyes": "😍",
        "star_struck": "🤩", "kissing_heart": "😘", "yum": "😋", "stuck_out_tongue": "😛",
        "stuck_out_tongue_winking_eye": "😜", "zany_face": "🤪", "money_mouth_face": "🤑", "hugs": "🤗",
        "thinking": "🤔", "shushing_face": "🤫", "zipper_mouth_face": "🤐", "raised_eyebrow": "🤨",
        "neutral_face": "😐", "expressionless": "😑", "no_mouth": "😶", "smirk": "😏", "unamused": "😒",
        "roll_eyes": "🙄", "grimacing": "😬", "relieved": "😌", "pensive": "😔", "sleepy": "😪",
        "sleeping": "😴", "mask": "😷", "nerd_face": "🤓", "sunglasses": "😎", "partying_face": "🥳",
        "confused": "😕", "worried": "😟", "slightly_frowning_face": "🙁", "frowning_face": "☹️",
        "open_mouth": "😮", "astonished": "😲", "flushed": "😳", "pleading_face": "🥺", "fearful": "😨",
        "cold_sweat": "😰", "cry": "😢", "sob": "😭", "scream": "😱", "confounded": "😖", "persevere": "😣",
        "disappointed": "😞", "sweat": "😓", "weary": "😩", "tired_face": "😫", "yawning_face": "🥱",
        "triumph": "😤", "rage": "😡", "angry": "😠", "exploding_head": "🤯", "face_with_monocle": "🧐",
        "skull": "💀", "ghost": "👻", "alien": "👽", "robot": "🤖", "poop": "💩", "hankey": "💩",
        "clown_face": "🤡", "see_no_evil": "🙈", "hear_no_evil": "🙉", "speak_no_evil": "🙊",
        // 心和符号
        "heart": "❤️", "orange_heart": "🧡", "yellow_heart": "💛", "green_heart": "💚", "blue_heart": "💙",
        "purple_heart": "💜", "black_heart": "🖤", "white_heart": "🤍", "broken_heart": "💔",
        "two_hearts": "💕", "sparkling_heart": "💖", "heartpulse": "💗", "heartbeat": "💓",
        "revolving_hearts": "💞", "100": "💯", "anger": "💢", "boom": "💥", "collision": "💥", "dizzy": "💫",
        "sweat_drops": "💦", "zzz": "💤", "speech_balloon": "💬", "thought_balloon": "💭",
        // 手和人
        "wave": "👋", "raised_hand": "✋", "hand": "✋", "ok_hand": "👌", "v": "✌️", "crossed_fingers": "🤞",
        "love_you_gesture": "🤟", "metal": "🤘", "call_me_hand": "🤙", "point_left": "👈", "point_right": "👉",
        "point_up": "☝️", "point_up_2": "👆", "point_down": "👇", "+1": "👍", "thumbsup": "👍", "-1": "👎",
        "thumbsdown": "👎", "fist": "👊", "punch": "👊", "clap": "👏", "raised_hands": "🙌", "open_hands": "👐",
        "handshake": "🤝", "pray": "🙏", "writing_hand": "✍️", "muscle": "💪", "eyes": "👀", "eye": "👁️",
        "brain": "🧠", "baby": "👶", "boy": "👦", "girl": "👧", "man": "👨", "woman": "👩",
        "older_man": "👴", "older_woman": "👵", "technologist": "🧑‍💻", "man_technologist": "👨‍💻",
        "woman_technologist": "👩‍💻", "student": "🧑‍🎓", "teacher": "🧑‍🏫", "scientist": "🧑‍🔬",
        "bust_in_silhouette": "👤", "busts_in_silhouette": "👥", "speaking_head": "🗣️", "bow": "🙇",
        "raising_hand": "🙋", "ok_woman": "🙆", "no_good": "🙅", "facepalm": "🤦", "shrug": "🤷",
        "runner": "🏃", "running": "🏃", "walking": "🚶",
        // 自然和天气
        "fire": "🔥", "sparkles": "✨", "star": "⭐", "star2": "🌟", "zap": "⚡", "sunny": "☀️", "cloud": "☁️",
        "umbrella": "☔", "snowflake": "❄️", "rainbow": "🌈", "ocean": "🌊", "droplet": "💧", "moon": "🌙",
        "earth_asia": "🌏", "earth_americas": "🌎", "globe_with_meridians": "🌐", "mountain": "⛰️",
        "seedling": "🌱", "herb": "🌿", "four_leaf_clover": "🍀", "maple_leaf": "🍁", "fallen_leaf": "🍂",
        "cherry_blossom": "🌸", "rose": "🌹", "sunflower": "🌻", "tulip": "🌷", "cactus": "🌵",
        "evergreen_tree": "🌲", "deciduous_tree": "🌳", "palm_tree": "🌴",
        "dog": "🐶", "cat": "🐱", "panda_face": "🐼", "rabbit": "🐰", "fox_face": "🦊", "bear": "🐻",
        "unicorn": "🦄", "bee": "🐝", "honeybee": "🐝", "bug": "🐛", "butterfly": "🦋", "snail": "🐌",
        "turtle": "🐢", "snake": "🐍", "octopus": "🐙", "whale": "🐳", "dolphin": "🐬", "fish": "🐟",
        "tropical_fish": "🐠", "penguin": "🐧", "chicken": "🐔",
        // 庆祝和成绩
        "rocket": "🚀", "tada": "🎉", "confetti_ball": "🎊", "balloon": "🎈", "gift": "🎁", "trophy": "🏆",
        "medal_sports": "🏅", "1st_place_medal": "🥇", "2nd_place_medal": "🥈", "3rd_place_medal": "🥉",
        "crown": "👑", "gem": "💎", "moneybag": "💰", "dollar": "💵", "chart_with_upwards_trend": "📈",
        "chart_with_downwards_trend": "📉", "bar_chart": "📊", "dart": "🎯", "checkered_flag": "🏁",
        "triangular_flag_on_post": "🚩", "white_flag": "🏳️",
        // 办公和工具
        "memo": "📝", "pencil": "📝", "pencil2": "✏️", "book": "📖", "books": "📚", "notebook": "📓",
        "bookmark": "🔖", "label": "🏷️", "page_facing_up": "📄", "scroll": "📜", "newspaper": "📰",
        "clipboard": "📋", "pushpin": "📌", "paperclip": "📎", "link": "🔗", "mag": "🔍", "mag_right": "🔎",
        "bulb": "💡", "key": "🔑", "lock": "🔒", "unlock": "🔓", "bell": "🔔", "mega": "📣", "loudspeaker": "📢",
        "email": "📧", "envelope": "✉️", "inbox_tray": "📥", "outbox_tray": "📤", "package": "📦",
        "file_folder": "📁", "open_file_folder": "📂", "card_index": "📇", "calendar": "📆", "date": "📅",
        "alarm_clock": "⏰", "hourglass": "⌛", "hourglass_flowing_sand": "⏳", "stopwatch": "⏱️", "watch": "⌚",
        "computer": "💻", "desktop_computer": "🖥️", "keyboard": "⌨️", "iphone": "📱", "phone": "☎️",
        "telephone": "☎️", "battery": "🔋", "electric_plug": "🔌", "floppy_disk": "💾", "cd": "💿",
        "camera": "📷", "movie_camera": "🎥", "tv": "📺", "satellite": "📡", "wrench": "🔧", "hammer": "🔨",
        "hammer_and_wrench": "🛠️", "gear": "⚙️", "nut_and_bolt": "🔩", "toolbox": "🧰", "shield": "🛡️",
        "test_tube": "🧪", "microscope": "🔬", "telescope": "🔭", "dna": "🧬", "pill": "💊",
        "thermometer": "🌡️", "abacus": "🧮", "straight_ruler": "📏", "triangular_ruler": "📐",
        "construction": "🚧", "rotating_light": "🚨", "art": "🎨", "musical_note": "🎵", "notes": "🎶",
        "microphone": "🎤", "headphones": "🎧", "video_game": "🎮", "game_die": "🎲", "soccer": "⚽",
        "basketball": "🏀", "football": "🏈",
        // 提示和箭头
        "warning": "⚠️", "no_entry": "⛔", "no_entry_sign": "🚫", "x": "❌", "negative_squared_cross_mark": "❎",
        "heavy_check_mark": "✔️", "white_check_mark": "✅", "ballot_box_with_check": "☑️",
        "heavy_multiplication_x": "✖️", "question": "❓", "grey_question": "❔", "exclamation": "❗",
        "heavy_exclamation_mark": "❗", "grey_exclamation": "❕", "bangbang": "‼️", "interrobang": "⁉️",
        "heavy_plus_sign": "➕", "heavy_minus_sign": "➖", "heavy_division_sign": "➗", "arrow_right": "➡️",
        "arrow_left": "⬅️", "arrow_up": "⬆️", "arrow_down": "⬇️", "arrows_counterclockwise": "🔄",
        "repeat": "🔁", "recycle": "♻️", "information_source": "ℹ️", "new": "🆕", "ok": "🆗", "cool": "🆒",
        "free": "🆓", "up": "🆙", "sos": "🆘", "top": "🔝", "soon": "🔜", "red_circle": "🔴",
        "orange_circle": "🟠", "yellow_circle": "🟡", "green_circle": "🟢", "large_blue_circle": "🔵",
        "blue_circle": "🔵", "purple_circle": "🟣", "white_circle": "⚪", "black_circle": "⚫",
        "small_blue_diamond": "🔹", "small_orange_diamond": "🔸", "large_blue_diamond": "🔷",
        "large_orange_diamond": "🔶",
        // 吃喝和出行
        "coffee": "☕", "tea": "🍵", "beer": "🍺", "beers": "🍻", "wine_glass": "🍷", "cake": "🍰",
        "birthday": "🎂", "pizza": "🍕", "hamburger": "🍔", "apple": "🍎", "green_apple": "🍏",
        "banana": "🍌", "cherries": "🍒", "strawberry": "🍓", "watermelon": "🍉", "house": "🏠",
        "office": "🏢", "school": "🏫", "hospital": "🏥", "car": "🚗", "taxi": "🚕", "bus": "🚌",
        "train": "🚆", "airplane": "✈️", "ship": "🚢", "bike": "🚲",
    ]
}
