import Foundation
import CoreGraphics

// A single source preserving scan. Ranges are UTF-16 offsets, as required by Cocoa APIs.
public enum FormulaTokenKind: Sendable, Hashable, Codable {
    case command(String), character(String), number(String)
    case groupStart, groupEnd, superscript, subscriptToken
    case alignment, rowBreak, whitespace(String), comment(String), end
}

public struct FormulaToken: Sendable, Hashable, Codable {
    public let kind: FormulaTokenKind
    public let range: FormulaSourceRange
    public init(kind: FormulaTokenKind, range: FormulaSourceRange) {
        self.kind = kind; self.range = range
    }
}

public struct FormulaTokenizer: Sendable {
    public init() {}

    public func tokenize(_ source: String) -> [FormulaToken] {
        let scalars = Array(source)
        var offsets = Array(repeating: 0, count: scalars.count + 1)
        for i in scalars.indices { offsets[i + 1] = offsets[i] + String(scalars[i]).utf16.count }
        func range(_ start: Int, _ end: Int) -> FormulaSourceRange { .init(offsets[start], offsets[end]) }
        var result: [FormulaToken] = []; result.reserveCapacity(scalars.count / 2)
        var i = 0
        while i < scalars.count {
            let start = i; let scalar = scalars[i]
            if scalar == "\\" {
                i += 1
                if i >= scalars.count {
                    result.append(.init(kind: .character("\\"), range: range(start, i))); continue
                }
                if scalars[i] == "\\" { i += 1; result.append(.init(kind: .rowBreak, range: range(start, i))); continue }
                if scalars[i].isASCII && scalars[i].isLetter {
                    let nameStart = i
                    while i < scalars.count && scalars[i].isASCII && scalars[i].isLetter { i += 1 }
                    let name = String(scalars[nameStart..<i])
                    result.append(.init(kind: name == "newline" || name == "cr" ? .rowBreak : .command(name), range: range(start, i)))
                } else {
                    i += 1
                    result.append(.init(kind: .command(String(scalars[start + 1..<i])), range: range(start, i)))
                }
            } else if scalar == "{" { i += 1; result.append(.init(kind: .groupStart, range: range(start, i)))
            } else if scalar == "}" { i += 1; result.append(.init(kind: .groupEnd, range: range(start, i)))
            } else if scalar == "^" { i += 1; result.append(.init(kind: .superscript, range: range(start, i)))
            } else if scalar == "_" { i += 1; result.append(.init(kind: .subscriptToken, range: range(start, i)))
            } else if scalar == "&" { i += 1; result.append(.init(kind: .alignment, range: range(start, i)))
            } else if scalar == "%" {
                i += 1; let commentStart = i
                while i < scalars.count && scalars[i] != "\n" { i += 1 }
                result.append(.init(kind: .comment(String(scalars[commentStart..<i])), range: range(start, i)))
            } else if scalar.isWhitespace {
                i += 1; while i < scalars.count && scalars[i].isWhitespace { i += 1 }
                result.append(.init(kind: .whitespace(String(scalars[start..<i])), range: range(start, i)))
            } else if scalar.isNumber {
                i += 1
                while i < scalars.count && (scalars[i].isNumber || scalars[i] == ".") { i += 1 }
                result.append(.init(kind: .number(String(scalars[start..<i])), range: range(start, i)))
            } else { i += 1; result.append(.init(kind: .character(String(scalar)), range: range(start, i))) }
        }
        result.append(.init(kind: .end, range: .init(offsets[scalars.count], offsets[scalars.count])))
        return result
    }
}

public struct FormulaCompiler: Sendable {
    public init() {}
    public static func compile(source: String, mode: FormulaMode) throws -> FormulaDocument {
        try Self().compile(source: source, mode: mode)
    }

    public func compile(source: String, mode: FormulaMode) throws -> FormulaDocument {
        let utf16Count = source.utf16.count
        guard utf16Count <= FormulaParserLimits.maxUTF16 else {
            throw FormulaError.budgetExceeded("Formula source exceeds character budget", .init(0, utf16Count))
        }
        let tokens = FormulaTokenizer().tokenize(source)
        var parser = FormulaParser(source: source, tokens: tokens, mode: mode)
        var children = parser.parseRow(stops: ["row"])
        // 第 143 条：环境外的 `\\`（模型常这样分行）按 KaTeX 的做法排成几行居中。
        if case .rowBreak = parser.peek.kind {
            var lines = [[FormulaNode.row(children, parser.cellRange(children) ?? .init(0, 0))]]
            var spacing: [FormulaLength?] = []
            while case .rowBreak = parser.peek.kind {
                let marker = parser.take()
                spacing.append(parser.parseRowSpacing(marker.range))
                let line = parser.parseRow(stops: ["row"])
                lines.append([.row(line, parser.cellRange(line) ?? marker.range)])
            }
            children = [.aligned(rows: lines, environment: "gathered", rowSpacing: spacing, .init(0, utf16Count))]
        }
        parser.skipTrivia()
        if case .groupEnd = parser.peek.kind {
            parser.error("Unmatched closing brace", parser.peek.range); parser.advance()
        }
        if case .alignment = parser.peek.kind {
            parser.error("Alignment marker is only valid inside a row environment", parser.peek.range); parser.advance()
        }
        let document = FormulaDocument(source: source, mode: mode, children: children, diagnostics: parser.diagnostics)
        if parser.hasError || parser.diagnostics.contains(where: { $0.severity == .error }) { throw FormulaError.diagnostics(parser.diagnostics) }
        return document
    }
}

private enum FormulaParserLimits {
    static let maxUTF16 = 200_000
    static let maxNodes = 20_000
    static let maxDepth = 128
    static let maxRows = 512
    static let maxColumns = 128
}

private struct FormulaParser {
    let source: String
    var tokens: [FormulaToken]
    let mode: FormulaMode
    var index = 0
    var depth = 0
    var nodeCount = 0
    var diagnostics: [FormulaDiagnostic] = []
    var hasError = false
    /// Row boundaries that `\hline` marked in the environment just parsed (0 = above the first row).
    var horizontalRules: [Int] = []
    /// Carried in the environment string after `#h` so the AST shape stays the same.
    var ruleSuffix: String { horizontalRules.isEmpty ? "" : "#h" + horizontalRules.map(String.init).joined(separator: ",") }

    var peek: FormulaToken { tokens[min(index, tokens.count - 1)] }
    mutating func advance() { if index < tokens.count { index += 1 } }
    @discardableResult mutating func take() -> FormulaToken { let token = peek; advance(); return token }
    mutating func error(_ message: String, _ range: FormulaSourceRange) {
        hasError = true
        if diagnostics.count >= 64 { diagnostics.removeLast() }
        diagnostics.append(.init(.error, message, range: range))
    }
    mutating func warning(_ message: String, _ range: FormulaSourceRange) { if diagnostics.count < 32 { diagnostics.append(.init(.warning, message, range: range)) } }
    mutating func countNode(_ range: FormulaSourceRange) {
        nodeCount += 1
        if nodeCount > FormulaParserLimits.maxNodes { error("Formula node budget exceeded", range); index = tokens.count - 1 }
    }
    mutating func skipTrivia() {
        while true {
            switch peek.kind {
            case .whitespace, .comment: advance()
            default: return
            }
        }
    }

    mutating func parseRow(stops: Set<String>, allowInfix: Bool = true) -> [FormulaNode] {
        guard enter(peek.range) else { return [] }
        defer { leave() }
        var nodes: [FormulaNode] = []
        while index < tokens.count {
            skipTrivia()
            let token = peek
            switch token.kind {
            case .end, .groupEnd: return nodes
            case .character("]") where stops.contains("]"): return nodes
            case .rowBreak:
                if stops.contains("row") { return nodes }
                error("Row break is only valid inside an environment", token.range); advance()
            case .alignment:
                if stops.contains("cell") { return nodes }
                error("Alignment marker is only valid inside a row environment", token.range); advance()
            case .command(let command) where stops.contains(command): return nodes
            case .command(let command) where ["choose", "atop", "over", "brace", "brack"].contains(command):
                advance()
                if !allowInfix { error("Only one infix fraction is permitted in a group", token.range) }
                if nodes.isEmpty { error("Missing infix fraction numerator", token.range) }
                let numerator = make(.row(nodes, cellRange(nodes) ?? token.range))
                let rest = parseRow(stops: stops, allowInfix: false)
                let denominator = make(.row(rest, cellRange(rest) ?? token.range))
                let fullRange = nodeRange(numerator).union(nodeRange(denominator))
                let fraction = make(FormulaNode.fraction(
                    numerator: numerator, denominator: denominator,
                    style: command == "choose" ? .binomial : command == "over" ? .normal : .atop,
                    rule: command == "over", fullRange
                ))
                if command == "brace" || command == "brack" {
                    return [make(.delimiterPair(left: command == "brace" ? "{" : "[", body: fraction,
                                                right: command == "brace" ? "}" : "]", sizing: nil, fullRange))]
                }
                return [fraction]
            case .command(let command) where FormulaSymbolRegistry.declaredStyles[command] != nil:
                advance()
                let styles = FormulaSymbolRegistry.declaredStyles
                let remainder = parseRow(stops: stops)
                nodes.append(make(.mathStyle(styles[command]!, make(.row(remainder, cellRange(remainder) ?? token.range)), token.range)))
                return nodes
            case .command("color"):
                advance()
                let color = parseColorArgument(token.range)
                let remainder = parseRow(stops: stops)
                let body = make(.row(remainder, cellRange(remainder) ?? token.range))
                if let color {
                    nodes.append(make(.colorScope(color, body, token.range.union(nodeRange(body)))))
                } else { nodes.append(body) } // Invalid colors already emitted an error.
                return nodes
            case .command(let command) where ["rm", "bf", "it", "cal", "tt", "sf"].contains(command):
                advance()
                let styles: [String: FormulaFontStyle] = ["rm": .roman, "bf": .bold, "it": .italic, "cal": .calligraphic, "tt": .monospace, "sf": .sans]
                let remainder = parseRow(stops: stops)
                nodes.append(make(.fontScope(styles[command]!, make(.row(remainder, cellRange(remainder) ?? token.range)), token.range)))
                return nodes
            default:
                let before = index
                let leadingScript: Bool
                switch peek.kind { case .superscript, .subscriptToken: leadingScript = true; default: leadingScript = false }
                guard let atom = leadingScript ? make(.row([], token.range)) : parseAtom() else {
                    if index == before { error("Parser made no progress", peek.range); advance() }
                    continue
                }
                var base = atom
                var sub: FormulaNode?
                var sup: FormulaNode?
                var superscriptIsPrimes = false
                while true {
                    skipTrivia()
                    if case .subscriptToken = peek.kind {
                        let marker = take()
                        if sub != nil { error("Duplicate subscript", marker.range) }
                        sub = scriptArgument(marker.range)
                    } else if case .superscript = peek.kind {
                        let marker = take()
                        let argument = scriptArgument(marker.range)
                        if superscriptIsPrimes, let primes = sup, let argument {
                            sup = make(.row([primes, argument], nodeRange(primes).union(nodeRange(argument))))
                        } else {
                            if sup != nil { error("Duplicate superscript", marker.range) }
                            sup = argument
                        }
                        superscriptIsPrimes = false
                    } else if case .character("'") = peek.kind {
                        var primes: [FormulaNode] = []
                        while case .character("'") = peek.kind {
                            let prime = take(); primes.append(makeGlyph("′", prime.range))
                        }
                        if sup != nil { error("Duplicate superscript", token.range) }
                        sup = make(.row(primes, cellRange(primes) ?? token.range))
                        superscriptIsPrimes = true
                    } else if case .command(let command) = peek.kind, command == "limits" || command == "nolimits" {
                        let marker = take()
                        base = applyLimit(base, policy: command == "limits" ? .limits : .noLimits, range: marker.range)
                    } else { break }
                }
                if sub != nil || sup != nil {
                    var fullRange = nodeRange(base)
                    if let sub { fullRange = fullRange.union(nodeRange(sub)) }
                    if let sup { fullRange = fullRange.union(nodeRange(sup)) }
                    if case .largeOperator(let name, let policy, _, _, _) = base {
                        base = make(.largeOperator(name, policy, subscript: sub, superscript: sup, fullRange))
                    } else {
                        base = make(.scripts(base: base, subscript: sub, superscript: sup, fullRange))
                    }
                }
                nodes.append(base)
            }
        }
        return nodes
    }

    mutating func parseAtom() -> FormulaNode? {
        skipTrivia()
        let token = take()
        guard enter(token.range) else { return nil }
        defer { leave() }
        switch token.kind {
        case .end: return nil
        case .groupStart:
            return parseGroup(start: token.range)
        case .groupEnd:
            index = max(0, index - 1); return nil
        case .number(let value): return make(.number(value, token.range))
        case .character(let value): return makeGlyph(value, token.range)
        case .command(let command): return parseCommand(command, token.range)
        case .alignment, .rowBreak:
            index = max(0, index - 1); return nil
        case .superscript, .subscriptToken:
            error("Script marker has no base", token.range)
            return make(.unknownText(tokenText(token), token.range))
        case .whitespace(let value): return make(.unknownText(value, token.range))
        case .comment: return nil
        }
    }

    mutating func parseGroup(start: FormulaSourceRange) -> FormulaNode {
        let children = parseRow(stops: [])
        var end = start
        if case .groupEnd = peek.kind { end = take().range }
        else { error("Missing closing brace", start) }
        return make(.row(children, start.union(end)))
    }

    mutating func scriptArgument(_ range: FormulaSourceRange) -> FormulaNode? {
        skipTrivia()
        switch peek.kind {
        case .end, .groupEnd, .alignment, .rowBreak:
            error("Missing script argument", range); return nil
        default: return requiredArgument("script", range)
        }
    }

    mutating func requiredArgument(_ command: String, _ range: FormulaSourceRange) -> FormulaNode {
        skipTrivia()
        if case .end = peek.kind { error("Missing argument for \\\(command)", range); return make(.row([], range)) }
        if case .groupEnd = peek.kind { error("Missing argument for \\\(command)", range); return make(.row([], range)) }
        switch peek.kind {
        case .alignment, .rowBreak, .superscript, .subscriptToken, .command("right"), .command("end"):
            error("Missing argument for " + command, range)
            return make(.row([], range))
        default: break
        }
        if case .groupStart = peek.kind { return parseAtom() ?? make(.row([], range)) }
        // TeX's unbraced argument is exactly one atom. Split a multi-digit number
        // for \frac12 while retaining the source ranges of both digits.
        if case .number(let value) = peek.kind, value.count > 1 {
            let token = take(); let first = String(value.prefix(1)); let rest = String(value.dropFirst())
            let firstEnd = token.range.lowerBound + first.utf16.count
            tokens.insert(.init(kind: .number(rest), range: .init(firstEnd, token.range.upperBound)), at: index)
            return make(.number(first, .init(token.range.lowerBound, firstEnd)))
        }
        return parseAtom() ?? make(.row([], range))
    }

    mutating func parseTextArgument(_ command: String, _ range: FormulaSourceRange, font: FormulaFontStyle = .text) -> FormulaNode {
        skipTrivia()
        guard case .groupStart = peek.kind else { return requiredArgument(command, range) }
        let open = take()
        var nesting = 1
        var text = ""
        while index < tokens.count {
            let token = take()
            switch token.kind {
            case .groupStart: nesting += 1
            case .groupEnd:
                nesting -= 1
                if nesting == 0 { return make(.text(text, font, range.union(token.range))) }
            case .command(let name):
                if ["{", "}", "%", "$", "#", "&", "_", " "].contains(name) { text += name }
                else if name == "textbackslash" { text += "\\" }
                else if let em = FormulaSymbolRegistry.spacing[name] { text += em < 0 ? "" : " " }
                else if [",", ":", ";"].contains(name) { text += " " }
                else if name == "!" { break }
                else if let symbol = FormulaSymbolRegistry.symbols[name] { text += symbol.value }
                else { error("Unsupported text command " + name, token.range) }
            case .comment: break
            case .end:
                error("Missing closing brace for " + command, open.range)
                return make(.text(text, font, range.union(token.range)))
            default: text += tokenText(token)
            }
        }
        error("Missing closing brace for " + command, open.range)
        return make(.text(text, font, range))
    }

    mutating func parseCommand(_ command: String, _ range: FormulaSourceRange) -> FormulaNode {
        if command == "begin" { return parseEnvironment(range) }
        if command == "end" { error("Unexpected \\end", range); return make(.unknownCommand(command, [], range)) }
        if command == "tag" {
            skipTrivia()
            var starred = false
            if case .character("*") = peek.kind { starred = true; advance() }
            let label = argumentText(parseTextArgument(command, range))
            return make(.row([make(.space(1, range)), make(.text(starred ? label : "(" + label + ")", .roman, range))], range))
        }
        if command == "limits" || command == "nolimits" { error("\\\(command) must follow an operator", range); return make(.unknownCommand(command, [], range)) }
        if ["{", "}", "%", "$", "#", "&", "_"].contains(command) { return makeGlyph(command, range) }
        if command == " " { return make(.space(0.33, range)) }
        if let symbol = FormulaSymbolRegistry.symbols[command] { return makeGlyph(symbol.value, range, mathClass: symbol.mathClass) }
        if let relation = FormulaSymbolRegistry.cancelledRelations[command] {
            return make(.cancel(makeGlyph(relation, range, mathClass: .relation), .forward, range))
        }
        if FormulaSymbolRegistry.spacing[command] != nil { return make(.space(FormulaSymbolRegistry.spacing[command]!, range)) }
        if let delimiter = FormulaSymbolRegistry.delimiters[command] { return makeGlyph(delimiter, range, mathClass: FormulaSymbolRegistry.mathClass(for: delimiter)) }
        switch command {
        case "frac", "dfrac", "tfrac", "cfrac", "binom", "dbinom", "tbinom":
            let numerator = requiredArgument(command, range); let denominator = requiredArgument(command, range)
            let style: FormulaFractionStyle = command == "dfrac" ? .display : command == "tfrac" ? .text : command == "cfrac" ? .continued : command.hasSuffix("binom") ? .binomial : .normal
            let fullRange = range.union(nodeRange(denominator))
            let fraction = make(FormulaNode.fraction(numerator: numerator, denominator: denominator, style: style, rule: !command.hasSuffix("binom"), fullRange))
            if command == "dbinom" || command == "tbinom" {
                return make(.mathStyle(command == "dbinom" ? .display : .text, fraction, fullRange))
            }
            return fraction
        case "not":
            let body = requiredArgument(command, range)
            let fullRange = range.union(nodeRange(body))
            if case .row(let nodes, _) = body, nodes.isEmpty { error("Missing relation for \\not", fullRange) }
            if case .glyph(let value, .relation, let font, _) = body,
               let negated = FormulaSymbolRegistry.negatedRelations[value] {
                return make(.glyph(negated, .relation, font, fullRange))
            }
            // Keep the operand intact when there is no precomposed relation.
            return make(.cancel(body, .forward, fullRange))
        case "sqrt":
            var indexNode: FormulaNode?
            skipTrivia()
            if case .character("[") = peek.kind { take(); indexNode = parseUntilClosingBracket(range) }
            let radicand = requiredArgument(command, range)
            return make(.radical(radicand: radicand, index: indexNode, range.union(nodeRange(radicand))))
        case "left":
            let left = delimiterArgument(range)
            let body = parseRow(stops: ["right"])
            var right = "."
            if case .command("right") = peek.kind { take(); right = delimiterArgument(range) }
            else { error("Missing \\right", range) }
            return make(.delimiterPair(left: left, body: make(.row(body, range)), right: right, sizing: nil, range))
        case "big", "Big", "bigg", "Bigg", "bigl", "Bigl", "biggl", "Biggl", "bigr", "Bigr", "biggr", "Biggr":
            let factors: [String: CGFloat] = ["big": 1.15, "Big": 1.35, "bigg": 1.6, "Bigg": 1.9, "bigl": 1.15, "Bigl": 1.35, "biggl": 1.6, "Biggl": 1.9, "bigr": 1.15, "Bigr": 1.35, "biggr": 1.6, "Biggr": 1.9]
            return make(.delimiterPair(left: delimiterArgument(range), body: make(.row([], range)), right: ".", sizing: factors[command] ?? 1.15, range))
        case "sum", "prod", "coprod", "int", "iint", "iiint", "iiiint", "oint", "oiint", "oiiint", "lim", "max", "min", "sup", "inf", "det", "gcd", "bigcup", "bigcap", "bigvee", "bigwedge", "bigoplus", "bigotimes", "bigodot", "biguplus", "bigsqcup":
            return make(.largeOperator(command, .auto, subscript: nil, superscript: nil, range))
        case "limsup", "liminf", "Pr":
            let label = command == "limsup" ? "lim sup" : command == "liminf" ? "lim inf" : command
            return make(.largeOperator(label, .auto, subscript: nil, superscript: nil, range))
        case "sin", "cos", "tan", "cot", "sec", "csc", "sinh", "cosh", "tanh", "coth", "sech", "csch", "arcsin", "arccos", "arctan", "arccot", "arcsec", "arccsc", "log", "ln", "lg", "exp", "arg", "ker", "dim", "hom", "deg":
            return make(.glyph(command, .operatorClass, .roman, range))
        case "overline", "underline", "hat", "widehat", "tilde", "widetilde", "vec", "overrightarrow", "overleftrightarrow", "overleftarrow", "dot", "ddot", "breve", "check", "acute", "grave", "bar", "overbrace", "underbrace":
            let kind: FormulaAccentKind = FormulaSymbolRegistry.accents[command] ?? .hat
            return make(.accent(kind, requiredArgument(command, range), command.hasPrefix("wide") || command.hasPrefix("over"), range))
        case "overset", "stackrel":
            let above = requiredArgument(command, range); let base = requiredArgument(command, range)
            return make(.overUnder(above: above, base: base, below: nil, range))
        case _ where FormulaSymbolRegistry.extensibleArrows[command] != nil:
            skipTrivia()
            var below: FormulaNode?
            if case .character("[") = peek.kind { take(); below = parseUntilClosingBracket(range) }
            let above = requiredArgument(command, range)
            return make(.labeledArrow(FormulaSymbolRegistry.extensibleArrows[command]!, above: above, below: below,
                                      range.union(nodeRange(above))))
        case "underset":
            let below = requiredArgument(command, range); let base = requiredArgument(command, range)
            return make(.overUnder(above: make(.row([], range)), base: base, below: below, range))
        case "text", "mbox", "textrm": return parseTextArgument(command, range)
        case "textbf": return parseTextArgument(command, range, font: .bold)
        case "textit": return parseTextArgument(command, range, font: .italic)
        case "mathrm": return make(.fontScope(.roman, requiredArgument(command, range), range))
        case "mathbf": return make(.fontScope(.bold, requiredArgument(command, range), range))
        case "boldsymbol": return make(.fontScope(.boldItalic, requiredArgument(command, range), range))
        case "mathit": return make(.fontScope(.italic, requiredArgument(command, range), range))
        case "mathcal", "mathscr": return make(.fontScope(.calligraphic, requiredArgument(command, range), range))
        case "mathfrak": return make(.fontScope(.fraktur, requiredArgument(command, range), range))
        case "mathbb": return make(.fontScope(.blackboard, requiredArgument(command, range), range))
        case "mathsf": return make(.fontScope(.sans, requiredArgument(command, range), range))
        case "mathtt": return make(.fontScope(.monospace, requiredArgument(command, range), range))
        case "bf": return make(.fontScope(.bold, requiredArgument(command, range), range))
        case "rm": return make(.fontScope(.roman, requiredArgument(command, range), range))
        case "operatorname":
            skipTrivia(); var starred = false
            if case .character("*") = peek.kind { starred = true; advance() }
            let text = parseTextArgument(command, range)
            return starred ? make(.largeOperator(argumentText(text), .limits, subscript: nil, superscript: nil, range)) : make(.glyph(argumentText(text), .operatorClass, .roman, range))
        case "mod": return make(.glyph("mod", .operatorClass, .roman, range))
        case "bmod": return make(.glyph("mod", .binary, .roman, range))
        case "pmod": return make(.row([make(.text("(mod", .roman, range)), requiredArgument(command, range), make(.text(")", .roman, range))], range))
        case "pcolor", "color", "textcolor":
            let color = parseColorArgument(range)
            let body = requiredArgument(command, range)
            guard let color else { return body }
            return make(.colorScope(color, body, range.union(nodeRange(body))))
        case "colorbox":
            _ = parseColorArgument(range); let body = requiredArgument(command, range)
            warning("colorbox background fill is disabled; content remains readable", range)
            return make(.box(body, border: true, backgroundRequested: true, range))
        case "fcolorbox":
            _ = parseColorArgument(range); _ = parseColorArgument(range); let body = requiredArgument(command, range)
            warning("colorbox background fill is disabled; content remains readable", range)
            return make(.box(body, border: true, backgroundRequested: true, range))
        case "boxed", "fbox": return make(.box(requiredArgument(command, range), border: true, backgroundRequested: false, range))
        case "phantom": return make(.phantom(requiredArgument(command, range), horizontal: true, vertical: true, range))
        case "vphantom": return make(.phantom(requiredArgument(command, range), horizontal: false, vertical: true, range))
        case "hphantom": return make(.phantom(requiredArgument(command, range), horizontal: true, vertical: false, range))
        case "cancel", "bcancel", "xcancel":
            return make(.cancel(requiredArgument(command, range), command == "bcancel" ? .backward : command == "xcancel" ? .cross : .forward, range))
        case "substack":
            let grid = parseRowsArgument(command, range)
            return make(.aligned(rows: grid.rows, environment: command, rowSpacing: grid.spacing, range))
        case "ce", "pu":
            guard let argument = rawArgument(command == "ce" ? "chemical expression" : "unit expression", range) else { return make(.row([], range)) }
            // Labels, `$…$` and commands inside go back through the full compiler.
            let math: FormulaChemistry.MathParser = { snippet in
                .row(try FormulaCompiler.compile(source: snippet, mode: .inline).children, argument.range)
            }
            do {
                return make(try command == "ce" ? FormulaChemistry.parse(argument.value, range: argument.range, math: math)
                                                : FormulaChemistry.parseUnits(argument.value, range: argument.range, math: math))
            } catch {
                self.error(command == "ce" ? "Unsupported chemical expression" : "Unsupported unit expression", argument.range)
                return make(.unknownCommand(command, [], range))
            }
        case "bra": return make(.delimiterPair(left: "⟨", body: requiredArgument(command, range), right: "|", sizing: nil, range))
        case "ket": return make(.delimiterPair(left: "|", body: requiredArgument(command, range), right: "⟩", sizing: nil, range))
        case "braket": return make(.row([makeGlyph("⟨", range, mathClass: .open), requiredArgument(command, range), makeGlyph("⟩", range, mathClass: .close)], range))
        case ",": return make(.space(0.166, range)); case ":": return make(.space(0.222, range)); case ";": return make(.space(0.278, range)); case "!": return make(.space(-0.166, range))
        // 第 143 条：对照 KaTeX 命令表补的命令。
        case "middle":
            return makeGlyph(delimiterArgument(range), range, mathClass: .ordinary)
        case "bigm", "Bigm", "biggm", "Biggm":
            let factors: [String: CGFloat] = ["bigm": 1.15, "Bigm": 1.35, "biggm": 1.6, "Biggm": 1.9]
            return make(.delimiterPair(left: delimiterArgument(range), body: make(.row([], range)), right: ".", sizing: factors[command], range))
        case "intop": return make(.largeOperator("int", .auto, subscript: nil, superscript: nil, range))
        case "smallint": return makeGlyph("∫", range, mathClass: .operatorClass)
        case "arctg", "arcctg", "ch", "cosec", "cotg", "ctg", "cth", "sh", "tg", "th":
            return make(.glyph(command, .operatorClass, .roman, range))
        case "injlim", "projlim", "varinjlim", "varprojlim", "varliminf", "varlimsup":
            let labels = ["injlim": "inj lim", "projlim": "proj lim", "varliminf": "lim inf", "varlimsup": "lim sup"]
            return make(.largeOperator(labels[command] ?? "lim", .auto, subscript: nil, superscript: nil, range))
        case "pod":
            return make(.row([make(.space(0.5, range)), make(.text("(", .roman, range)), requiredArgument(command, range), make(.text(")", .roman, range))], range))
        case "pmb", "bm": return make(.fontScope(.boldItalic, requiredArgument(command, range), range))
        case "bold": return make(.fontScope(.bold, requiredArgument(command, range), range))
        case "mathnormal": return make(.fontScope(.math, requiredArgument(command, range), range))
        case "Bbb": return make(.fontScope(.blackboard, requiredArgument(command, range), range))
        case "frak": return make(.fontScope(.fraktur, requiredArgument(command, range), range))
        case "textsf": return parseTextArgument(command, range, font: .sans)
        case "texttt": return parseTextArgument(command, range, font: .monospace)
        case "textnormal", "textup", "textmd": return parseTextArgument(command, range)
        case "emph": return parseTextArgument(command, range, font: .italic)
        // Class and overlap commands keep their content; spacing differences are not modelled.
        case "mathbin", "mathclose", "mathinner", "mathop", "mathopen", "mathord", "mathpunct", "mathrel",
             "vcenter", "smash", "mathllap", "mathrlap", "mathclap", "llap", "rlap", "clap":
            skipTrivia()
            if command == "smash", case .character("[") = peek.kind { _ = parseUntilClosingBracket(range) }
            return requiredArgument(command, range)
        case "hspace", "kern", "mkern", "mskip", "hskip":
            skipTrivia()
            if command == "hspace", case .character("*") = peek.kind { advance() }
            guard let length = dimensionArgument(range) else { return make(.row([], range)) }
            return make(.space(length.points(fontSize: 10) / 10, range))
        case "mathstrut": return make(.phantom(makeGlyph("(", range), horizontal: false, vertical: true, range))
        case "raisebox":
            _ = dimensionArgument(range)
            return parseTextArgument(command, range)
        case "rule":
            skipTrivia()
            if case .character("[") = peek.kind { _ = parseUntilClosingBracket(range) }
            let width = dimensionArgument(range); _ = dimensionArgument(range)
            return make(.space((width?.points(fontSize: 10) ?? 0) / 10, range))
        case "notag", "nonumber": return make(.row([], range))
        case "href":
            _ = literalArgument("link", range)
            return requiredArgument(command, range)
        case "url":
            guard let argument = literalArgument("link", range) else { return make(.row([], range)) }
            return make(.text(argument.value, .monospace, range))
        case "genfrac":
            let parts = (0..<4).map { _ in literalArgument("genfrac setting", range)?.value.trimmingCharacters(in: .whitespaces) ?? "" }
            let numerator = requiredArgument(command, range), denominator = requiredArgument(command, range)
            let ruled = parts[2].range(of: #"^0*(\.0*)?\s*[a-z]*$"#, options: .regularExpression) == nil || parts[2].isEmpty
            let style: FormulaFractionStyle = parts[3] == "0" ? .display : parts[3] == "1" ? .text : .normal
            let fraction = make(.fraction(numerator: numerator, denominator: denominator, style: style, rule: ruled, range))
            guard !parts[0].isEmpty || !parts[1].isEmpty else { return fraction }
            return make(.delimiterPair(left: parts[0].isEmpty ? "." : parts[0], body: fraction, right: parts[1].isEmpty ? "." : parts[1], sizing: nil, range))
        case "operatornamewithlimits":
            let text = parseTextArgument(command, range)
            return make(.largeOperator(argumentText(text), .limits, subscript: nil, superscript: nil, range))
        case "sout": return make(.cancel(requiredArgument(command, range), .horizontal, range))
        case "textcircled":
            guard let argument = literalArgument("circled text", range) else { return make(.row([], range)) }
            let text = argument.value.trimmingCharacters(in: .whitespaces)
            var circled = text + "\u{20DD}"
            if let number = Int(text), (0...20).contains(number) {
                circled = String(UnicodeScalar(number == 0 ? 0x24EA : 0x2460 + number - 1)!)
            } else if text.count == 1, let scalar = text.unicodeScalars.first, scalar.isASCII, scalar.properties.isAlphabetic {
                circled = String(UnicodeScalar((scalar.properties.isUppercase ? 0x24B6 : 0x24D0) + Int(scalar.value) - Int((scalar.properties.isUppercase ? "A" : "a" as Unicode.Scalar).value))!)
            }
            return make(.text(circled, .roman, range))
        case "underbar": return make(.accent(.underline, requiredArgument(command, range), false, range))
        case "widecheck": return make(.accent(.check, requiredArgument(command, range), true, range))
        case "Overrightarrow", "overrightharpoon": return make(.accent(.overrightarrow, requiredArgument(command, range), true, range))
        case "overleftharpoon": return make(.accent(.overleftarrow, requiredArgument(command, range), true, range))
        case "overgroup", "overlinesegment": return make(.accent(.overline, requiredArgument(command, range), true, range))
        case "undergroup", "underlinesegment": return make(.accent(.underline, requiredArgument(command, range), true, range))
        case "mathring": return make(.overUnder(above: makeGlyph("˚", range, mathClass: .ordinary), base: requiredArgument(command, range), below: nil, range))
        case "utilde", "underleftarrow", "underrightarrow", "underleftrightarrow":
            let marks = ["utilde": "~", "underleftarrow": "←", "underrightarrow": "→", "underleftrightarrow": "↔"]
            return make(.overUnder(above: make(.row([], range)), base: requiredArgument(command, range),
                                   below: makeGlyph(marks[command]!, range, mathClass: .ordinary), range))
        default:
            error("Unknown command \\\(command)", range)
            return make(.unknownCommand(command, [], range))
        }
    }

    mutating func parseEnvironment(_ range: FormulaSourceRange) -> FormulaNode {
        skipTrivia()
        guard case .groupStart = peek.kind else { error("Missing environment name", range); return make(.unknownCommand("begin", [], range)) }
        let open = take(); var name = ""; var closed = false
        while index < tokens.count {
            let token = take()
            switch token.kind {
            case .character(let value): name += value
            case .number(let value): name += value
            case .groupEnd: closed = true
            default: break
            }
            if closed { break }
        }
        guard closed else { error("Missing closing brace for environment name", open.range); return make(.unknownCommand("begin", [], range)) }
        // 第 143 条：KaTeX 另外认的几个环境套用已有排法；`\end{…}` 仍按原名对。
        let sourceName = name
        name = ["alignat": "alignedat", "alignat*": "alignedat", "darray": "array", "gather*": "gathered",
                "multline": "gathered", "multline*": "gathered"][name] ?? name
        if let node = parseCasesOrStarredMatrix(sourceName, range) { return node }
        let knownMatrices = ["matrix", "pmatrix", "bmatrix", "Bmatrix", "vmatrix", "Vmatrix", "smallmatrix", "array", "subarray"]
        if knownMatrices.contains(name) {
            var environment = name
            var columns: Int?
            if name == "array" || name == "subarray" {
                guard let argument = literalArgument("column specification for " + name, range) else {
                    return make(.unknownCommand(name, [], range))
                }
                let spec = argument.value.filter { !$0.isWhitespace }
                let alignments = spec.filter { "lcr".contains($0) }
                guard !alignments.isEmpty, spec.allSatisfy({ "lcr|".contains($0) }),
                      alignments.count <= FormulaParserLimits.maxColumns, spec.count <= 512 else {
                    error("Unsupported array column specification (expected 1...128 l/c/r columns)", argument.range)
                    return make(.unknownCommand(name, [], range))
                }
                guard name != "subarray" || spec == "l" || spec == "c" else {
                    error("subarray requires exactly one l or c column", argument.range)
                    return make(.unknownCommand(name, [], range))
                }
                columns = alignments.count
                environment += ":" + spec
            }
            let grid = parseEnvironmentRows(sourceName, range)
            var rows = grid.rows
            if let columns { rows = checkedRows(rows, columns: columns, environment: name, range) }
            let bounds: [String: (String?, String?)] = ["pmatrix": ("(", ")"), "bmatrix": ("[", "]"), "Bmatrix": ("{", "}"), "vmatrix": ("|", "|"), "Vmatrix": ("‖", "‖"), "cases": ("{", nil)]
            return make(.matrix(rows: rows, environment: environment + ruleSuffix, left: bounds[name]?.0, right: bounds[name]?.1, rowSpacing: grid.spacing, range))
        }
        if name == "cases" {
            let grid = parseEnvironmentRows(sourceName, range)
            return make(.matrix(rows: grid.rows, environment: name + ruleSuffix, left: "{", right: nil, rowSpacing: grid.spacing, range))
        }
        if ["aligned", "alignedat", "eqalign", "eqaligned", "split", "gathered", "gather", "equation", "equation*", "align", "align*"].contains(name) {
            if name == "alignedat" {
                guard let argument = literalArgument("column pair count for alignedat", range) else {
                    return make(.unknownCommand(name, [], range))
                }
                let value = argument.value.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !value.isEmpty, value.allSatisfy({ $0.isASCII && $0.isNumber }),
                      let pairs = Int(value), pairs > 0, pairs <= FormulaParserLimits.maxColumns / 2 else {
                    error("alignedat requires an integer column pair count in 1...64", argument.range)
                    return make(.unknownCommand(name, [], range))
                }
                let grid = parseEnvironmentRows(sourceName, range)
                let rows = checkedRows(grid.rows, columns: pairs * 2, environment: name, range)
                // Use the existing column-spec convention so the AST retains the
                // declared pairs and the current layout reads their r/l alignment.
                let environment = name + ":" + String(repeating: "rl", count: pairs)
                return make(.aligned(rows: rows, environment: environment + ruleSuffix, rowSpacing: grid.spacing, range))
            }
            let grid = parseEnvironmentRows(sourceName, range)
            return make(.aligned(rows: grid.rows, environment: name + ruleSuffix, rowSpacing: grid.spacing, range))
        }
        error("Unknown environment \\\(name)", range)
        return make(.unknownCommand("begin{\(name)}", [], range))
    }

    /// `dcases`, `rcases`, `drcases` and the starred matrices with an optional `[l|c|r]` column alignment.
    mutating func parseCasesOrStarredMatrix(_ name: String, _ range: FormulaSourceRange) -> FormulaNode? {
        switch name {
        case "dcases", "rcases", "drcases":
            let grid = parseEnvironmentRows(name, range)
            let onRight = name != "dcases"
            return make(.matrix(rows: grid.rows, environment: "cases" + ruleSuffix, left: onRight ? nil : "{", right: onRight ? "}" : nil,
                                rowSpacing: grid.spacing, range))
        case "matrix*", "pmatrix*", "bmatrix*", "Bmatrix*", "vmatrix*", "Vmatrix*":
            var alignment = "c"
            skipTrivia()
            if case .character("[") = peek.kind {
                let open = take(); var literal = ""
                while index < tokens.count {
                    if case .character("]") = peek.kind { advance(); break }
                    if case .end = peek.kind { break }
                    literal += tokenText(take())
                }
                alignment = literal.trimmingCharacters(in: .whitespaces)
                guard ["l", "c", "r"].contains(alignment) else {
                    error("Starred matrix alignment must be l, c or r", open.range)
                    return make(.unknownCommand(name, [], range))
                }
            }
            let grid = parseEnvironmentRows(name, range)
            let base = String(name.dropLast())
            let bounds: [String: (String?, String?)] = ["pmatrix": ("(", ")"), "bmatrix": ("[", "]"), "Bmatrix": ("{", "}"), "vmatrix": ("|", "|"), "Vmatrix": ("‖", "‖")]
            let columns = max(1, grid.rows.map(\.count).max() ?? 1)
            return make(.matrix(rows: grid.rows, environment: base + ":" + String(repeating: alignment, count: columns) + ruleSuffix,
                                left: bounds[base]?.0, right: bounds[base]?.1, rowSpacing: grid.spacing, range))
        default:
            return nil
        }
    }

    mutating func checkedRows(_ rows: [[FormulaNode]], columns: Int, environment: String,
                              _ range: FormulaSourceRange) -> [[FormulaNode]] {
        var result = rows
        for i in result.indices {
            if result[i].count > columns {
                error("Too many columns in \(environment): expected at most \(columns), found \(result[i].count)",
                      nodeRange(result[i][columns]))
            } else {
                // TeX permits omitted trailing cells. Keep the declared width in
                // the AST even when every row omits the same trailing columns.
                let end = result[i].last.map { nodeRange($0).upperBound } ?? range.upperBound
                while result[i].count < columns {
                    result[i].append(make(.row([], .init(end, end))))
                    if nodeCount > FormulaParserLimits.maxNodes { return result }
                }
            }
        }
        return result
    }

    mutating func parseEnvironmentRows(_ environment: String, _ range: FormulaSourceRange) -> (rows: [[FormulaNode]], spacing: [FormulaLength?]) {
        var rows: [[FormulaNode]] = []
        var spacing: [FormulaLength?] = []
        var current: [FormulaNode] = []
        var pendingCell: FormulaSourceRange?
        // Local, because cells may hold nested environments; published for the caller on return.
        var rules: [Int] = []
        defer { horizontalRules = rules }
        while index < tokens.count {
            skipTrivia()
            // `\hline` / `\hdashline` before a row: a rule above it (after the last row: below the table).
            while case .command(let command) = peek.kind, command == "hline" || command == "hdashline" {
                if pendingCell == nil, current.isEmpty { rules.append(rows.count) }
                advance(); skipTrivia()
            }
            if case .command("end") = peek.kind {
                if let pendingCell { current.append(make(.row([], pendingCell))) }
                if current.count > FormulaParserLimits.maxColumns { error("Formula column budget exceeded", range) }
                let endToken = take(); var closing = ""
                if case .groupStart = peek.kind { _ = take() } else { error("Missing environment end name", endToken.range) }
                while index < tokens.count {
                    let token = take()
                    if case .groupEnd = token.kind { break }
                    if case .end = token.kind { error("Missing closing brace for environment end", endToken.range); break }
                    closing += tokenText(token)
                }
                if closing != environment { error("Mismatched environment: expected \(environment), found \(closing)", endToken.range) }
                if !current.isEmpty { rows.append(current) }
                else if rows.isEmpty { rows.append([]) }
                if rows.count > FormulaParserLimits.maxRows { error("Formula row budget exceeded", range) }
                return (rows, spacing)
            }
            if case .end = peek.kind { error("Missing \\end{\(environment)}", range); break }

            // Parse a complete cell so scripts and nested groups bind normally.
            let cellStart = peek.range
            let cellNodes = parseRow(stops: ["cell", "row", "end"])
            current.append(make(.row(cellNodes, cellRange(cellNodes) ?? .init(cellStart.lowerBound, cellStart.lowerBound))))
            pendingCell = nil
            if current.count > FormulaParserLimits.maxColumns { error("Formula column budget exceeded", range); break }
            if case .alignment = peek.kind {
                pendingCell = take().range
            } else if case .rowBreak = peek.kind {
                let marker = take()
                spacing.append(parseRowSpacing(marker.range))
                rows.append(current)
                current.removeAll(keepingCapacity: true)
            } else if case .command("end") = peek.kind {
                // The next loop consumes and validates the terminator.
            } else if case .end = peek.kind {
                error("Missing \\end{\(environment)}", range)
                break
            } else {
                error("Unexpected token in environment", peek.range)
                advance()
            }
            if rows.count > FormulaParserLimits.maxRows { error("Formula row budget exceeded", range); break }
        }
        error("Missing \\end{\(environment)}", range)
        return (rows, spacing)
    }

    mutating func parseRowsArgument(_ command: String, _ range: FormulaSourceRange) -> (rows: [[FormulaNode]], spacing: [FormulaLength?]) {
        skipTrivia()
        guard case .groupStart = peek.kind else { return ([[requiredArgument(command, range)]], []) }
        let open = take()
        var rows: [[FormulaNode]] = []
        var spacing: [FormulaLength?] = []
        while index < tokens.count {
            let items = parseRow(stops: ["row"])
            rows.append([make(.row(items, cellRange(items) ?? open.range))])
            if rows.count > FormulaParserLimits.maxRows { error("Formula row budget exceeded", range); index = tokens.count - 1; return (rows, spacing) }
            if case .rowBreak = peek.kind { let marker = take(); spacing.append(parseRowSpacing(marker.range)); continue }
            if case .groupEnd = peek.kind { _ = take(); return (rows, spacing) }
            if case .end = peek.kind { error("Missing closing brace for \(command)", open.range); return (rows, spacing) }
            error("Unexpected token in \(command)", peek.range)
            advance()
        }
        error("Missing closing brace for \(command)", open.range)
        return (rows, spacing)
    }

    mutating func parseRowSpacing(_ range: FormulaSourceRange) -> FormulaLength? {
        skipTrivia()
        guard case .character("[") = peek.kind else { return nil }
        let open = take()
        var literal = ""
        while index < tokens.count {
            if case .character("]") = peek.kind {
                let end = take()
                let value = literal.trimmingCharacters(in: .whitespacesAndNewlines)
                let pattern = #"^([+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+))\s*(pt|bp|mm|cm|in|pc|sp|em|ex|mu)$"#
                let expression = try! NSRegularExpression(pattern: pattern)
                let ns = value as NSString
                guard let match = expression.firstMatch(in: value, range: NSRange(location: 0, length: ns.length)),
                      let number = Double(ns.substring(with: match.range(at: 1))), number.isFinite, abs(number) <= 10_000 else {
                    error("Invalid or unsupported row spacing dimension", open.range.union(end.range)); return nil
                }
                return FormulaLength(value: CGFloat(number), unit: ns.substring(with: match.range(at: 2)))
            }
            switch peek.kind {
            case .end, .groupEnd, .rowBreak, .alignment, .command("end"):
                error("Missing closing bracket for row spacing", range.union(open.range)); return nil
            default: literal += tokenText(take())
            }
        }
        error("Missing closing bracket for row spacing", open.range)
        return nil
    }

    mutating func parseUntilClosingBracket(_ range: FormulaSourceRange) -> FormulaNode {
        let items = parseRow(stops: ["]"])
        if case .character("]") = peek.kind { take() }
        else { error("Missing closing bracket", range) }
        return make(.row(items, cellRange(items) ?? range))
    }

    mutating func delimiterArgument(_ range: FormulaSourceRange) -> String {
        skipTrivia()
        let token = take()
        let value: String?
        switch token.kind {
        case .character(let string): value = ["<": "⟨", ">": "⟩"][string] ?? string
        case .command(let name): value = FormulaSymbolRegistry.delimiters[name] ?? ["lt": "⟨", "gt": "⟩", "lang": "⟨", "rang": "⟩"][name]
        default: value = nil
        }
        let valid = Set([".", "(", ")", "[", "]", "{", "}", "⟨", "⟩", "|", "‖", "/", "\\", "⌊", "⌋", "⌈", "⌉", "↑", "↓", "↕", "⇑", "⇓", "⇕",
                         "⟮", "⟯", "⎰", "⎱", "┌", "┐", "└", "┘", "⟦", "⟧", "⦃", "⦄"])
        guard let value, valid.contains(value) else { error("Expected valid delimiter", token.range); return "." }
        return value
    }

    /// `{2em}`, `2pt`, `-3mu`: a length for spacing commands.
    mutating func dimensionArgument(_ range: FormulaSourceRange) -> FormulaLength? {
        skipTrivia()
        var literal = ""
        if case .groupStart = peek.kind {
            guard let argument = literalArgument("dimension", range) else { return nil }
            literal = argument.value
        } else {
            if case .character(let sign) = peek.kind, sign == "-" || sign == "+" { literal += sign; advance() }
            guard case .number(let value) = peek.kind else { error("Expected a dimension", range); return nil }
            literal += value; advance()
            for _ in 0..<2 {
                if case .character(let letter) = peek.kind, letter.count == 1, letter.first!.isLetter { literal += letter; advance() }
            }
        }
        let value = literal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = value.wholeMatch(of: #/([+\-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+))\s*(pt|bp|mm|cm|in|pc|sp|em|ex|mu)/#),
              let number = Double(match.1), number.isFinite, abs(number) <= 1_000 else {
            error("Invalid or unsupported dimension", range); return nil
        }
        return FormulaLength(value: CGFloat(number), unit: String(match.2))
    }

    /// The exact source between a braced argument's braces (nested groups and commands kept), for `\ce` / `\pu`.
    mutating func rawArgument(_ label: String, _ range: FormulaSourceRange) -> (value: String, range: FormulaSourceRange)? {
        skipTrivia()
        guard case .groupStart = peek.kind else {
            error("Expected braced " + label, range.union(peek.range))
            return nil
        }
        let open = take()
        var nesting = 1
        while index < tokens.count {
            let token = take()
            switch token.kind {
            case .groupStart: nesting += 1
            case .groupEnd:
                nesting -= 1
                if nesting == 0 {
                    let utf16 = Array(source.utf16)[open.range.upperBound..<token.range.lowerBound]
                    return (String(decoding: utf16, as: UTF16.self), open.range.union(token.range))
                }
            case .end:
                error("Missing closing brace for " + label, open.range)
                return nil
            default: break
            }
        }
        error("Missing closing brace for " + label, open.range)
        return nil
    }

    // Configuration arguments are literals, not math: flattening an AST here
    // would silently discard scripts, font scopes, nested groups and commands.
    mutating func literalArgument(_ label: String, _ range: FormulaSourceRange) -> (value: String, range: FormulaSourceRange)? {
        skipTrivia()
        guard case .groupStart = peek.kind else {
            error("Expected braced literal " + label, range.union(peek.range))
            return nil
        }
        let open = take()
        var nesting = 1
        var value = ""
        var valid = true
        while index < tokens.count {
            let token = take()
            switch token.kind {
            case .groupStart: nesting += 1; valid = false
            case .groupEnd:
                nesting -= 1
                if nesting == 0 {
                    let fullRange = open.range.union(token.range)
                    guard valid else {
                        error("Expected literal " + label + " without commands, scripts or nested groups", fullRange)
                        return nil
                    }
                    return (value, fullRange)
                }
            case .character(let text), .number(let text), .whitespace(let text): value += text
            case .comment: break
            case .end:
                error("Missing closing brace for " + label, open.range)
                return nil
            default: valid = false
            }
        }
        error("Missing closing brace for " + label, open.range)
        return nil
    }

    mutating func parseColorArgument(_ range: FormulaSourceRange) -> FormulaColor? {
        guard let argument = literalArgument("color", range) else { return nil }
        let value = argument.value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let color = FormulaSymbolRegistry.namedColors[value] { return color }
        // xcolor's common chained percentage mix; keep the scope in the AST.
        let parts = value.split(separator: "!", omittingEmptySubsequences: false).map(String.init)
        if parts.count > 1, var color = FormulaSymbolRegistry.namedColors[parts[0]] {
            var cursor = 1
            var valid = true
            while cursor < parts.count {
                guard let percent = Double(parts[cursor]), percent.isFinite, (0...100).contains(percent),
                      let other = FormulaSymbolRegistry.namedColors[cursor + 1 < parts.count ? parts[cursor + 1] : "white"] else {
                    valid = false; break
                }
                let weight = CGFloat(percent / 100)
                color = .init(red: color.red * weight + other.red * (1 - weight),
                              green: color.green * weight + other.green * (1 - weight),
                              blue: color.blue * weight + other.blue * (1 - weight))
                cursor += 2
            }
            if valid { return color }
        }
        if value.hasPrefix("#"), value.count == 7 {
            let digits = value.dropFirst()
            if digits.allSatisfy({ $0.isASCII && $0.isHexDigit }), let number = UInt32(digits, radix: 16) {
                return .init(red: CGFloat((number >> 16) & 255) / 255,
                             green: CGFloat((number >> 8) & 255) / 255, blue: CGFloat(number & 255) / 255)
            }
        }
        error("Invalid color: expected #RRGGBB or a supported named color", argument.range)
        return nil
    }

    func argumentText(_ node: FormulaNode) -> String {
        switch node {
        case .row(let nodes, _): return nodes.map(argumentText).joined()
        case .glyph(let value, _, _, _), .number(let value, _), .relation(let value, _), .punctuation(let value, _), .text(let value, _, _): return value
        default: return ""
        }
    }

    func tokenText(_ token: FormulaToken) -> String {
        substring(utf16Range: token.range)
    }

    func substring(utf16Range: FormulaSourceRange) -> String {
        let start = source.utf16.index(source.utf16.startIndex, offsetBy: min(max(utf16Range.lowerBound, 0), source.utf16.count))
        let end = source.utf16.index(source.utf16.startIndex, offsetBy: min(max(utf16Range.upperBound, utf16Range.lowerBound), source.utf16.count))
        return String(decoding: source.utf16[start..<end], as: UTF16.self)
    }

    func cellRange(_ cell: [FormulaNode]) -> FormulaSourceRange? { guard let first = cell.first, let last = cell.last else { return nil }; return nodeRange(first).union(nodeRange(last)) }
    mutating func make(_ node: FormulaNode) -> FormulaNode { countNode(nodeRange(node)); return node }
    mutating func makeGlyph(_ value: String, _ range: FormulaSourceRange, mathClass: FormulaMathClass? = nil) -> FormulaNode {
        let cls = mathClass ?? FormulaSymbolRegistry.mathClass(for: value)
        return make(.glyph(value, cls, .math, range))
    }
    mutating func enter(_ range: FormulaSourceRange) -> Bool {
        guard depth < FormulaParserLimits.maxDepth else {
            error("Formula nesting budget exceeded", range)
            index = tokens.count - 1
            return false
        }
        depth += 1
        return true
    }
    mutating func leave() { depth = max(0, depth - 1) }
    mutating func applyLimit(_ node: FormulaNode, policy: FormulaLimitsPolicy, range: FormulaSourceRange) -> FormulaNode {
        switch node {
        case .largeOperator(let name, _, let sub, let sup, let nodeRange): return make(.largeOperator(name, policy, subscript: sub, superscript: sup, nodeRange))
        case .glyph(let name, .operatorClass, _, let nodeRange):
            return make(.largeOperator(name, policy, subscript: nil, superscript: nil, nodeRange.union(range)))
        default: warning("\\limits/\\nolimits applies only to an operator", range); return node
        }
    }
}

private struct FormulaSymbolInfo { let value: String; let mathClass: FormulaMathClass }
private enum FormulaSymbolRegistry {
    static let namedColors: [String: FormulaColor] = [
        "red": .init(red: 1, green: 0, blue: 0), "green": .init(red: 0, green: 1, blue: 0),
        "blue": .init(red: 0, green: 0, blue: 1), "yellow": .init(red: 1, green: 1, blue: 0),
        "white": .init(red: 1, green: 1, blue: 1), "orange": .init(red: 1, green: 0.5, blue: 0),
        "purple": .init(red: 0.5, green: 0, blue: 0.5), "black": .black,
        "gray": .init(red: 0.5, green: 0.5, blue: 0.5)
    ]
    static let negatedRelations: [String: String] = [
        "=": "≠", "<": "≮", ">": "≯", "≤": "≰", "≥": "≱",
        "∈": "∉", "∋": "∌", "⊂": "⊄", "⊃": "⊅", "⊆": "⊈", "⊇": "⊉",
        "≡": "≢", "∼": "≁", "≃": "≄", "≈": "≉", "≅": "≇",
        "∣": "∤", "∥": "∦", "≺": "⊀", "≻": "⊁", "≼": "⋠", "≽": "⋡",
        "⊑": "⋢", "⊒": "⋣", "⊲": "⋪", "⊳": "⋫", "⊴": "⋬", "⊵": "⋭",
        "⊢": "⊬", "⊨": "⊭", "⊩": "⊮", "⊫": "⊯",
        "←": "↚", "→": "↛", "↔": "↮", "⇐": "⇍", "⇒": "⇏", "⇔": "⇎"
    ]
    // These negations have no single precomposed Unicode scalar.
    static let cancelledRelations: [String: String] = [
        "nleqq": "≦", "ngeqq": "≧", "nleqslant": "⩽", "ngeqslant": "⩾",
        "nsubseteqq": "⫅", "nsupseteqq": "⫆"
    ]
    static let symbols: [String: FormulaSymbolInfo] = {
        var map: [String: FormulaSymbolInfo] = [:]
        func add(_ names: [String], _ value: String, _ cls: FormulaMathClass = .ordinary) { for name in names { map[name] = .init(value: value, mathClass: cls) } }
        add(["alpha"], "α"); add(["beta"], "β"); add(["gamma"], "γ"); add(["delta"], "δ"); add(["epsilon"], "ϵ"); add(["varepsilon"], "ε"); add(["theta"], "θ"); add(["vartheta"], "ϑ"); add(["lambda"], "λ"); add(["mu"], "μ"); add(["nu"], "ν"); add(["xi"], "ξ"); add(["pi"], "π"); add(["varpi"], "ϖ"); add(["rho"], "ρ"); add(["sigma"], "σ"); add(["varsigma"], "ς"); add(["tau"], "τ"); add(["upsilon"], "υ"); add(["phi"], "ϕ"); add(["varphi"], "φ"); add(["chi"], "χ"); add(["psi"], "ψ"); add(["omega"], "ω")
        add(["Gamma"], "Γ"); add(["Delta"], "Δ"); add(["Theta"], "Θ"); add(["Lambda"], "Λ"); add(["Xi"], "Ξ"); add(["Pi"], "Π"); add(["Sigma"], "Σ"); add(["Upsilon"], "Υ"); add(["Phi"], "Φ"); add(["Psi"], "Ψ"); add(["Omega"], "Ω")
        add(["infty"], "∞"); add(["partial"], "∂"); add(["nabla"], "∇"); add(["pm"], "±", .binary); add(["mp"], "∓", .binary); add(["times"], "×", .binary); add(["cdot"], "·", .binary); add(["div"], "÷", .binary); add(["ast"], "∗", .binary); add(["circ"], "∘", .binary); add(["oplus"], "⊕", .binary); add(["otimes"], "⊗", .binary)
        add(["le", "leq"], "≤", .relation); add(["ge", "geq"], "≥", .relation); add(["neq", "ne"], "≠", .relation); add(["approx"], "≈", .relation); add(["sim"], "∼", .relation); add(["equiv"], "≡", .relation); add(["propto"], "∝", .relation); add(["to", "rightarrow", "longrightarrow"], "→", .relation); add(["leftarrow", "longleftarrow"], "←", .relation); add(["leftrightarrow"], "↔", .relation); add(["Rightarrow"], "⇒", .relation); add(["Leftarrow"], "⇐", .relation); add(["Leftrightarrow"], "⇔", .relation); add(["mapsto"], "↦", .relation); add(["implies"], "⟹", .relation); add(["iff"], "⟺", .relation)
        add(["in"], "∈", .relation); add(["notin"], "∉", .relation); add(["subset"], "⊂", .relation); add(["subseteq"], "⊆", .relation); add(["supset"], "⊃", .relation); add(["supseteq"], "⊇", .relation); add(["cup"], "∪", .binary); add(["cap"], "∩", .binary); add(["setminus"], "∖", .binary); add(["emptyset", "varnothing"], "∅"); add(["forall"], "∀"); add(["exists"], "∃"); add(["neg", "lnot"], "¬"); add(["mathbbR"], "ℝ"); add(["ldots"], "…"); add(["cdots"], "⋯"); add(["prime"], "′");
        add(["eta"], "η"); add(["zeta"], "ζ"); add(["kappa"], "κ"); add(["varrho"], "ϱ"); add(["varkappa"], "ϰ"); add(["digamma"], "ϝ")
        add(["iota"], "ι")
        // Ordinary symbols (including logical constants and quantifiers).
        let ordinary = ["ell":"ℓ", "hbar":"ℏ", "hslash":"ℏ", "imath":"ı", "jmath":"ȷ", "aleph":"ℵ", "beth":"ℶ", "gimel":"ℷ", "daleth":"ℸ", "Re":"ℜ", "Im":"ℑ", "wp":"℘", "angle":"∠", "measuredangle":"∡", "sphericalangle":"∢", "triangle":"△", "triangledown":"▽", "square":"□", "Box":"□", "Diamond":"◇", "blacksquare":"■", "blacktriangle":"▴", "blacktriangledown":"▾", "lozenge":"◊", "blacklozenge":"⧫", "top":"⊤", "bot":"⊥", "surd":"√", "vdots":"⋮", "ddots":"⋱", "dots":"…", "nexists":"∄", "complement":"∁", "mho":"℧", "Finv":"Ⅎ", "Game":"⅁", "eth":"ð", "Bbbk":"𝕜", "degree":"°", "S":"§", "P":"¶", "clubsuit":"♣", "diamondsuit":"♢", "heartsuit":"♡", "spadesuit":"♠"]
        for (name, value) in ordinary { add([name], value) }
        // Relations and AMS comparisons.
        let relations = [
            "ll":"≪", "gg":"≫", "lll":"⋘", "llless":"⋘", "ggg":"⋙", "gggtr":"⋙",
            "prec":"≺", "succ":"≻", "preceq":"≼", "succeq":"≽", "precsim":"≾", "succsim":"≿",
            "precapprox":"⪷", "succapprox":"⪸", "simeq":"≃", "cong":"≅", "asymp":"≍",
            "approxeq":"≊", "backsim":"∽", "backsimeq":"⋍", "thicksim":"∼", "thickapprox":"≈",
            "leqq":"≦", "geqq":"≧", "leqslant":"⩽", "geqslant":"⩾", "lesssim":"≲", "gtrsim":"≳",
            "lessapprox":"⪅", "gtrapprox":"⪆", "lessgtr":"≶", "gtrless":"≷", "lesseqgtr":"⋚", "gtreqless":"⋛",
            "lesseqqgtr":"⪋", "gtreqqless":"⪌", "eqslantless":"⪕", "eqslantgtr":"⪖", "eqsim":"≂",
            "doteq":"≐", "doteqdot":"≑", "Doteq":"≑", "fallingdotseq":"≒", "risingdotseq":"≓",
            "triangleq":"≜", "circeq":"≗", "eqcirc":"≖", "bumpeq":"≏", "Bumpeq":"≎",
            "parallel":"∥", "shortparallel":"∥", "perp":"⊥", "mid":"∣", "shortmid":"∣",
            "models":"⊨", "vDash":"⊨", "vdash":"⊢", "dashv":"⊣", "Vdash":"⊩", "Vvdash":"⊪", "VDash":"⊫",
            "ni":"∋", "owns":"∋", "sqsubset":"⊏", "sqsupset":"⊐", "sqsubseteq":"⊑", "sqsupseteq":"⊒",
            "Subset":"⋐", "Supset":"⋑", "subseteqq":"⫅", "supseteqq":"⫆",
            "vartriangleleft":"⊲", "vartriangleright":"⊳", "trianglelefteq":"⊴", "trianglerighteq":"⊵",
            "unlhd":"⊴", "unrhd":"⊵", "vartriangle":"▵", "blacktriangleleft":"◂", "blacktriangleright":"▸",
            "bowtie":"⋈", "Join":"⋈", "smile":"⌣", "frown":"⌢", "smallsmile":"⌣", "smallfrown":"⌢",
            "therefore":"∴", "because":"∵", "between":"≬", "pitchfork":"⋔", "varpropto":"∝"
        ]
        for (name, value) in relations { add([name], value, .relation) }
        let negations = [
            "nleq":"≰", "ngeq":"≱", "nless":"≮", "ngtr":"≯", "nsubset":"⊄", "nsupset":"⊅",
            "nsubseteq":"⊈", "nsupseteq":"⊉", "notni":"∌", "nparallel":"∦", "nshortparallel":"∦", "nmid":"∤", "nshortmid":"∤",
            "nsim":"≁", "nsimeq":"≄", "ncong":"≇", "napprox":"≉", "nequiv":"≢",
            "nprec":"⊀", "nsucc":"⊁", "npreceq":"⋠", "nsucceq":"⋡", "nsqsubseteq":"⋢", "nsqsupseteq":"⋣",
            "lneq":"⪇", "gneq":"⪈", "lneqq":"≨", "gneqq":"≩", "lnsim":"⋦", "gnsim":"⋧",
            "lnapprox":"⪉", "gnapprox":"⪊", "precneqq":"⪵", "succneqq":"⪶",
            "precnsim":"⋨", "succnsim":"⋩", "precnapprox":"⪹", "succnapprox":"⪺",
            "subsetneq":"⊊", "supsetneq":"⊋", "subsetneqq":"⫋", "supsetneqq":"⫌",
            "ntriangleleft":"⋪", "ntriangleright":"⋫", "ntrianglelefteq":"⋬", "ntrianglerighteq":"⋭",
            "nvdash":"⊬", "nvDash":"⊭", "nVdash":"⊮", "nVDash":"⊯",
            "nleftarrow":"↚", "nrightarrow":"↛", "nleftrightarrow":"↮", "nLeftarrow":"⇍", "nRightarrow":"⇏", "nLeftrightarrow":"⇎"
        ]
        for (name, value) in negations { add([name], value, .relation) }
        // Binary operations, including conjunction/disjunction and triangle operators.
        let binary = [
            "land":"∧", "wedge":"∧", "lor":"∨", "vee":"∨", "odot":"⊙", "ominus":"⊖", "oslash":"⊘",
            "uplus":"⊎", "sqcap":"⊓", "sqcup":"⊔", "bullet":"∙", "star":"⋆", "wr":"≀", "amalg":"⨿",
            "dagger":"†", "ddagger":"‡", "bigtriangleup":"△", "bigtriangledown":"▽", "diamond":"⋄",
            "triangleleft":"◁", "triangleright":"▷", "lhd":"⊲", "rhd":"⊳",
            "dotplus":"∔", "smallsetminus":"∖", "Cap":"⋒", "doublecap":"⋒", "Cup":"⋓", "doublecup":"⋓",
            "barwedge":"⊼", "veebar":"⊻", "doublebarwedge":"⩞", "curlywedge":"⋏", "curlyvee":"⋎",
            "boxplus":"⊞", "boxminus":"⊟", "boxtimes":"⊠", "boxdot":"⊡", "circledcirc":"⊚", "circledast":"⊛", "circleddash":"⊝",
            "ltimes":"⋉", "rtimes":"⋊", "leftthreetimes":"⋋", "rightthreetimes":"⋌", "intercal":"⊺", "divideontimes":"⋇", "centerdot":"⋅"
        ]
        for (name, value) in binary { add([name], value, .binary) }
        // All arrows are relations, including the double vertical delimiters in math.
        let arrows = ["gets":"←", "longleftarrow":"⟵", "longrightarrow":"⟶", "longleftrightarrow":"⟷", "Longleftarrow":"⟸", "Longrightarrow":"⟹", "Longleftrightarrow":"⟺", "longmapsto":"⟼", "hookleftarrow":"↩", "hookrightarrow":"↪", "leftharpoonup":"↼", "leftharpoondown":"↽", "rightharpoonup":"⇀", "rightharpoondown":"⇁", "rightleftharpoons":"⇌", "leftrightharpoons":"⇋", "nearrow":"↗", "searrow":"↘", "swarrow":"↙", "nwarrow":"↖", "uparrow":"↑", "downarrow":"↓", "updownarrow":"↕"]
        for (name, value) in arrows { add([name], value, .relation) }
        let amsArrows = [
            "Uparrow":"⇑", "Downarrow":"⇓", "Updownarrow":"⇕", "impliedby":"⟸",
            "dashleftarrow":"⇠", "dashrightarrow":"⇢", "leftleftarrows":"⇇", "rightrightarrows":"⇉",
            "leftrightarrows":"⇆", "rightleftarrows":"⇄", "upuparrows":"⇈", "downdownarrows":"⇊",
            "twoheadleftarrow":"↞", "twoheadrightarrow":"↠", "leftarrowtail":"↢", "rightarrowtail":"↣",
            "looparrowleft":"↫", "looparrowright":"↬", "leftrightsquigarrow":"↭", "rightsquigarrow":"⇝", "leadsto":"⇝",
            "curvearrowleft":"↶", "curvearrowright":"↷", "circlearrowleft":"↺", "circlearrowright":"↻",
            "Lleftarrow":"⇚", "Rrightarrow":"⇛", "upharpoonleft":"↿", "upharpoonright":"↾",
            "downharpoonleft":"⇃", "downharpoonright":"⇂", "restriction":"↾", "multimap":"⊸"
        ]
        for (name, value) in amsArrows { add([name], value, .relation) }
        add(["ldotp"], ".", .punctuation); add(["cdotp"], "·", .punctuation); add(["colon"], ":", .punctuation)
        // 第 143 条：对照 KaTeX 命令表补的符号。
        let extraOrdinary = [
            "Alpha":"Α", "Beta":"Β", "Epsilon":"Ε", "Zeta":"Ζ", "Eta":"Η", "Iota":"Ι", "Kappa":"Κ", "Mu":"Μ", "Nu":"Ν",
            "Omicron":"Ο", "Rho":"Ρ", "Tau":"Τ", "Chi":"Χ", "omicron":"ο", "thetasym":"ϑ",
            "varGamma":"Γ", "varDelta":"Δ", "varTheta":"Θ", "varLambda":"Λ", "varXi":"Ξ", "varPi":"Π", "varSigma":"Σ",
            "varUpsilon":"Υ", "varPhi":"Φ", "varPsi":"Ψ", "varOmega":"Ω",
            "R":"ℝ", "Reals":"ℝ", "reals":"ℝ", "N":"ℕ", "natnums":"ℕ", "Z":"ℤ", "Complex":"ℂ", "cnums":"ℂ",
            "image":"ℑ", "real":"ℜ", "weierp":"℘", "alef":"ℵ", "alefsym":"ℵ", "empty":"∅", "exist":"∃",
            "copyright":"©", "circledR":"®", "textregistered":"®", "pounds":"£", "yen":"¥", "euro":"€",
            "checkmark":"✓", "maltese":"✠", "flat":"♭", "natural":"♮", "sharp":"♯", "diagdown":"╲", "diagup":"╱",
            "textdegree":"°", "infin":"∞", "bigstar":"★", "diamonds":"♢", "hearts":"♡", "spades":"♠", "clubs":"♣",
            "dotsc":"…", "dotso":"…", "mathellipsis":"…", "textellipsis":"…", "dotsb":"⋯", "dotsi":"⋯", "dotsm":"⋯",
            "backprime":"‵", "circledS":"Ⓢ", "And":"&"
        ]
        for (name, value) in extraOrdinary { add([name], value) }
        let extraRelations = [
            "isin":"∈", "lt":"<", "gt":">", "gtrdot":"⋗", "lessdot":"⋖",
            "coloneqq":"≔", "Coloneqq":"::=", "coloneq":":−", "Coloneq":"::−", "eqqcolon":"≕", "Eqqcolon":"=::",
            "eqcolon":"−:", "Eqcolon":"−::", "approxcolon":"≈:", "colonapprox":":≈", "dblcolon":"∷", "vcentcolon":":",
            "ratio":"∶", "simcolon":"∼:", "colonsim":":∼",
            "curlyeqprec":"⋞", "curlyeqsucc":"⋟", "preccurlyeq":"≼", "succcurlyeq":"≽", "gvertneqq":"≩", "lvertneqq":"≨",
            "varsubsetneq":"⊊", "varsubsetneqq":"⫋", "varsupsetneq":"⊋", "varsupsetneqq":"⫌",
            "larr":"←", "rarr":"→", "lrarr":"↔", "Larr":"⇐", "Rarr":"⇒", "Lrarr":"⇔", "uarr":"↑", "darr":"↓",
            "harr":"↔", "Harr":"⇔", "lArr":"⇐", "rArr":"⇒", "lrArr":"⇔", "uArr":"⇑", "dArr":"⇓", "hArr":"⇔",
            "Lsh":"↰", "Rsh":"↱"
        ]
        for (name, value) in extraRelations { add([name], value, .relation) }
        add(["plusmn"], "±", .binary); add(["sdot"], "⋅", .binary)
        add(["lang"], "⟨", .open); add(["rang"], "⟩", .close)
        add(["lvert"], "|", .open); add(["rvert"], "|", .close)
        add(["lVert"], "‖", .open); add(["rVert"], "‖", .close)
        return map
    }()
    static let delimiters: [String: String] = ["lgroup": "⟮", "rgroup": "⟯", "lmoustache": "⎰", "rmoustache": "⎱", "ulcorner": "┌", "urcorner": "┐",
                                               "llcorner": "└", "lrcorner": "┘", "llbracket": "⟦", "rrbracket": "⟧", "lBrace": "⦃", "rBrace": "⦄",
                                               "{": "{", "}": "}", "lVert": "‖", "rVert": "‖", "|": "‖", "lfloor": "⌊", "rfloor": "⌋", "lceil": "⌈", "rceil": "⌉", "uparrow": "↑", "downarrow": "↓", "updownarrow": "↕", "Uparrow": "⇑", "Downarrow": "⇓", "Updownarrow": "⇕", "langle": "⟨", "rangle": "⟩", "lbrace": "{", "rbrace": "}", "lbrack": "[", "rbrack": "]", "vert": "|", "Vert": "‖", "lvert": "|", "rvert": "|", "backslash": "\\"]
    static let spacing: [String: CGFloat] = ["quad": 1, "qquad": 2, "enspace": 0.5, "enskip": 0.5, "thinspace": 1.0/6, "medspace": 2.0/9, "thickspace": 5.0/18, "negthinspace": -1.0/6,
                                             "negmedspace": -2.0/9, "negthickspace": -5.0/18, "nobreakspace": 0.33, "space": 0.33]
    /// `\xrightarrow{…}`-style arrows that stretch under / over their labels.
    static let extensibleArrows: [String: FormulaArrowKind] = [
        "xrightarrow": .right, "xleftarrow": .left, "xleftrightarrow": .leftRight, "xRightarrow": .doubleRight,
        "xLeftarrow": .doubleLeft, "xLeftrightarrow": .doubleLeftRight, "xlongequal": .equals,
        "xrightleftharpoons": .equilibrium, "xleftrightharpoons": .reverseEquilibrium, "xrightleftarrows": .rightOverLeft,
        "xtofrom": .rightOverLeft, "xmapsto": .mapsTo, "xhookrightarrow": .hookRight, "xhookleftarrow": .hookLeft,
        "xtwoheadrightarrow": .twoHeadRight, "xtwoheadleftarrow": .twoHeadLeft,
        "xrightharpoonup": .harpoonRightUp, "xrightharpoondown": .harpoonRightDown,
        "xleftharpoonup": .harpoonLeftUp, "xleftharpoondown": .harpoonLeftDown
    ]
    /// Declarations that restyle the rest of the group: math styles and the `\tiny` … `\Huge` sizes.
    static let declaredStyles: [String: FormulaMathStyle] = [
        "displaystyle": .display, "textstyle": .text, "scriptstyle": .script, "scriptscriptstyle": .scriptscript,
        "tiny": .tiny, "scriptsize": .scriptSize, "footnotesize": .footnoteSize, "small": .small, "normalsize": .normalSize,
        "large": .large, "Large": .larger, "LARGE": .largest, "huge": .huge, "Huge": .huger
    ]
    static let accents: [String: FormulaAccentKind] = ["overline": .overline, "underline": .underline, "hat": .hat, "widehat": .widehat, "tilde": .tilde, "widetilde": .widetilde, "vec": .vec, "overrightarrow": .overrightarrow, "overleftrightarrow": .overleftrightarrow, "overleftarrow": .overleftarrow, "dot": .dot, "ddot": .ddot, "breve": .breve, "check": .check, "acute": .acute, "grave": .grave, "bar": .bar, "overbrace": .overbrace, "underbrace": .underbrace]
    static let relationValues = Set(symbols.values.filter { $0.mathClass == .relation }.map(\.value))
    static let binaryValues = Set(symbols.values.filter { $0.mathClass == .binary }.map(\.value))
    static func mathClass(for value: String) -> FormulaMathClass {
        if ["=", "<", ">"].contains(value) || relationValues.contains(value) { return .relation }
        if [",", ";", ":", "."].contains(value) { return .punctuation }
        if ["(", "[", "⟨", "{", "⌊", "⌈", "⟮", "⎰", "┌", "└", "⟦", "⦃"].contains(value) { return .open }
        if [")", "]", "⟩", "}", "⌋", "⌉", "⟯", "⎱", "┐", "┘", "⟧", "⦄"].contains(value) { return .close }
        if ["△", "▽"].contains(value) { return .ordinary }
        if ["+", "−", "-", "*", "/"].contains(value) || binaryValues.contains(value) { return .binary }
        return .ordinary
    }
}
