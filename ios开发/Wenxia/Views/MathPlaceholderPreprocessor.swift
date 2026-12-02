// 解析前先把公式换成占位符、保护代码块和 HTML 块（第 207 条第二轮从 RichMarkdownRenderer.swift 原样搬来）。

import Foundation
import Markdown

// MARK: - LaTeX placeholder extension

struct MathPlaceholder {
    let latex: String
    let source: String
    let isDisplay: Bool
}

/// Protects TeX delimiters before CommonMark parsing. CommonMark correctly
/// treats `\(` and `\[` as Markdown escapes; without this pass those slashes
/// disappear before the math renderer ever sees them. Code spans, fenced code,
/// link destinations, autolinks and URLs remain opaque.
struct MathPlaceholderPreprocessor {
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
