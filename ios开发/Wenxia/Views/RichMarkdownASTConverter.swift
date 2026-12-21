// Markdown 语法树转成显示用的块和行内节点、网址自动识别、转义标点、中文旁的加粗斜体兼容（第 207 条第二轮从 RichMarkdownRenderer.swift 原样搬来）。

import Foundation
import Markdown

struct ASTConverter {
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
            } else if case let .image(source?, _, alt) = inline, let callID = WidgetReference.callID(fromSource: source) {
                // 第 320 条：画图引用自成一块（和上面的公式块一样把段落切开）。
                flushPending()
                result.append(.widget(callID: callID, title: alt.plainTextFallback))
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
enum LiteralAutolinkLexer {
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

enum CJKInlineEmphasisCompatibility {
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
