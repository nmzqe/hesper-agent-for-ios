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
    /// 第 320 条：AI 写在回答里的画图引用 `![标题](widget:编号)`，显示成那张图的卡片（`WidgetReference`）。
    case widget(callID: String, title: String)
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
