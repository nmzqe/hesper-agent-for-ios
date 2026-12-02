import Foundation

/// Native mhchem `\ce{}` and `\pu{}`, written from the syntax described in the mhchem manual (no mhchem code).
/// `\ce` covers species with counts, charges (`Ag+`, `SO4^2-`, `Fe^{3+}`, `[Cu(NH3)4]^2+`, `e^-`), oxidation
/// states (`Fe^{III}`), prescripts (`^{14}_{6}C`, `{}^{235}U`), states (`(aq)`), hydrate dots (`.`, `*`, `·`),
/// bonds (`-`, `=`, `#`, `\bond{}`), coefficients (`2`, `0.5`, `1/2`, a lone variable), `+`, a spaced `=`,
/// gas `^` / precipitate `v`, and every mhchem reaction arrow with optional `[above][below]` labels.
/// Labels are chemistry again; `\commands`, `$…$` and CJK runs go to the math / text path.
/// Anything outside this grammar throws: an unrecognized expression is never reinterpreted.
enum FormulaChemistry {
    typealias MathParser = (String) throws -> FormulaNode

    static func parse(_ source: String, range: FormulaSourceRange, math: @escaping MathParser) throws -> FormulaNode {
        guard source.utf16.count <= 8_000 else { throw FormulaError.budgetExceeded("Chemical expression budget exceeded", range) }
        var parser = ChemistryParser(input: Array(source), range: range, math: math, depth: 0)
        return try parser.parseExpression()
    }

    /// `\pu{}`: an optional number (with `e` exponent) followed by units; `.` / `*` join units with a centred dot,
    /// spaces with a space, `/` or `//` with a slash; digits or `^…` after a unit are its exponent (`mol-1`, `m^2`).
    static func parseUnits(_ source: String, range: FormulaSourceRange, math: MathParser) throws -> FormulaNode {
        guard source.utf16.count <= 2_000 else { throw FormulaError.budgetExceeded("Unit expression budget exceeded", range) }
        let input = Array(source.trimmingCharacters(in: .whitespacesAndNewlines))
        var index = 0, nodes: [FormulaNode] = []
        func reject() -> FormulaError { .diagnostics([.init(.error, "Unsupported unit expression", range: range)]) }
        func glyph(_ value: String, _ cls: FormulaMathClass = .ordinary) -> FormulaNode { .glyph(value, cls, .roman, range) }
        func digits() -> String {
            let start = index
            while index < input.count, input[index].isASCII, input[index].isNumber { index += 1 }
            return String(input[start..<index])
        }
        func signed(_ sign: Character?, _ value: String) -> FormulaNode {
            sign.map { .row([glyph($0 == "+" ? "+" : "−"), .number(value, range)], range) } ?? .number(value, range)
        }
        // Number: [sign] digits [. digits] [e [sign] digits]
        if index < input.count, input[index].isNumber || ((input[index] == "-" || input[index] == "+" || input[index] == "−")
            && index + 1 < input.count && input[index + 1].isNumber) {
            var sign: Character?
            if !input[index].isNumber { sign = input[index]; index += 1 }
            var value = digits()
            if index + 1 < input.count, input[index] == ".", input[index + 1].isNumber { index += 1; value += "." + digits() }
            nodes.append(sign.map { $0 == "+" ? signed("+", value) : signed("-", value) } ?? .number(value, range))
            if index + 1 < input.count, input[index] == "e" || input[index] == "E" {
                let save = index; index += 1
                var expSign: Character?
                if index < input.count, input[index] == "-" || input[index] == "+" || input[index] == "−" { expSign = input[index]; index += 1 }
                let exponent = digits()
                if exponent.isEmpty { index = save } else {
                    nodes.append(glyph("×", .binary))
                    nodes.append(.scripts(base: .number("10", range), subscript: nil,
                                          superscript: signed(expSign == "+" ? nil : expSign, exponent), range))
                }
            }
        }
        enum Previous { case none, number, unit, other }
        var previous: Previous = nodes.isEmpty ? .none : .number, pendingSeparator: String?, degree = ""
        while index < input.count {
            let ch = input[index]
            if ch.isWhitespace || ch == "." || ch == "*" || ch == "·" {
                index += 1
                if ch == "." || ch == "*" || ch == "·" { pendingSeparator = "·" }
                else if pendingSeparator == nil { pendingSeparator = " " }
                continue
            }
            if ch == "/" {
                index += 1; if index < input.count, input[index] == "/" { index += 1 }
                nodes.append(glyph("/")); previous = .other; pendingSeparator = nil; continue
            }
            if ch == "(" || ch == ")" { nodes.append(glyph(String(ch), ch == "(" ? .open : .close)); index += 1; previous = .other; continue }
            if ch == "^", input[index...].starts(with: Array("^\\circ")) {
                // `25 ^\circ C`: the degree sign joins the unit that follows.
                index += 6; degree = "°"
                while index < input.count, input[index].isWhitespace { index += 1 }
                if index == input.count { nodes.append(glyph("°")); previous = .unit; degree = "" }
                continue
            }
            var unit: FormulaNode?
            if ch == "\\" {
                let start = index; index += 1
                while index < input.count, input[index].isASCII, input[index].isLetter { index += 1 }
                guard index > start + 1 else { throw reject() }
                unit = try math(String(input[start..<index]))
            } else if ch.isLetter || "°µμΩÅ%‰'\"℃".contains(ch) {
                let start = index
                while index < input.count, input[index].isLetter || "°µμΩÅ%‰'\"℃".contains(input[index]) { index += 1 }
                unit = glyph(degree + String(input[start..<index])); degree = ""
            }
            guard var unitNode = unit else { throw reject() }
            // Exponent: `^2`, `^{-1}`, or digits written straight after the unit (`mol-1`, `m2`).
            var exponent: FormulaNode?
            if index < input.count, input[index] == "^" {
                index += 1
                if index < input.count, input[index] == "{" {
                    let start = index + 1
                    guard let close = input[start...].firstIndex(of: "}") else { throw reject() }
                    exponent = try math(String(input[start..<close])); index = close + 1
                } else {
                    var sign: Character?
                    if index < input.count, input[index] == "-" || input[index] == "+" { sign = input[index]; index += 1 }
                    let value = digits(); guard !value.isEmpty else { throw reject() }
                    exponent = signed(sign == "+" ? nil : sign, value)
                }
            } else if index < input.count, input[index].isNumber || (input[index] == "-" && index + 1 < input.count && input[index + 1].isNumber) {
                var sign: Character?
                if input[index] == "-" { sign = "-"; index += 1 }
                exponent = signed(sign, digits())
            }
            if let exponent { unitNode = .scripts(base: unitNode, subscript: nil, superscript: exponent, range) }
            switch previous {
            case .number: nodes.append(.space(0.17, range))
            case .unit: nodes.append(pendingSeparator == "·" ? glyph("·") : .space(0.17, range))
            case .none, .other: break
            }
            nodes.append(unitNode); previous = .unit; pendingSeparator = nil
        }
        guard !nodes.isEmpty else { throw reject() }
        return .row(nodes, range)
    }
}

private struct ChemistryParser {
    /// What the previous item was: decides whether digits are counts or coefficients, whether `+` / `-`
    /// attach as a charge, and whether an operator or arrow has a left-hand side.
    enum Item { case none, species, coefficient, mark, joiner, prefix, groupOpen }

    let input: [Character]
    let range: FormulaSourceRange
    let math: FormulaChemistry.MathParser
    let depth: Int
    var index = 0
    var nodes: [FormulaNode] = []
    var last: Item = .none
    /// Inside a species: digits are counts (`H2`, `(NH4)2`). Off at a space, operator, arrow or dot.
    var inSpecies = false
    /// Whitespace came before the current character.
    var spaced = false
    var groups: [Character] = []

    static let arrows: [(token: String, kind: FormulaArrowKind, glyph: String?)] = [
        ("<=>>", .equilibriumRight, nil), ("<<=>", .equilibriumLeft, nil), ("<-->", .rightOverLeft, "⇄"),
        ("<=>", .equilibrium, "⇌"), ("<->", .leftRight, "↔"), ("->", .right, "→"), ("<-", .left, "←"), ("=>", .doubleRight, "⇒"),
        ("→", .right, "→"), ("⟶", .right, "→"), ("←", .left, "←"), ("↔", .leftRight, "↔"), ("⇌", .equilibrium, "⇌"), ("⇄", .rightOverLeft, "⇄")
    ]

    func reject() -> FormulaError { .diagnostics([.init(.error, "Unsupported chemical expression", range: range)]) }
    func glyph(_ value: String, _ cls: FormulaMathClass = .ordinary, _ font: FormulaFontStyle = .roman) -> FormulaNode { .glyph(value, cls, font, range) }
    var current: Character? { index < input.count ? input[index] : nil }
    func peek(_ offset: Int) -> Character? { index + offset < input.count ? input[index + offset] : nil }
    func matches(_ token: String) -> Bool { input[index...].starts(with: Array(token)) }
    /// End of input or whitespace at `offset`.
    func boundary(_ offset: Int = 0) -> Bool { peek(offset).map(\.isWhitespace) ?? true }
    var hasLeftSide: Bool { last == .species || last == .mark || last == .coefficient }
    static func isCJK(_ ch: Character) -> Bool {
        guard let value = ch.unicodeScalars.first?.value else { return false }
        return (0x2E80...0x9FFF).contains(value) || (0xF900...0xFAFF).contains(value)
            || (0xFF00...0xFFEF).contains(value) || (0x3000...0x303F).contains(value)
    }

    mutating func parseExpression() throws -> FormulaNode {
        guard depth <= 6 else { throw reject() }
        while let ch = current {
            if ch.isWhitespace { index += 1; spaced = true; inSpecies = false; continue }
            if let arrow = Self.arrows.first(where: { matches($0.token) }) {
                try parseArrow(arrow); spaced = false; continue
            }
            try parseItem(ch)
            spaced = false
        }
        guard groups.isEmpty, !nodes.isEmpty, hasLeftSide else { throw reject() }
        return .row(nodes, range)
    }

    mutating func parseItem(_ ch: Character) throws {
        switch ch {
        case _ where ch.isASCII && ch.isNumber:
            try parseNumber()
        case _ where ch.isASCII && ch.isUppercase:
            let start = index; index += 1
            while let next = current, next.isASCII, next.isLowercase { index += 1 }
            appendWord(glyph(String(input[start..<index])))
            inSpecies = true
        case _ where ch.isASCII && ch.isLowercase:
            let start = index
            while let next = current, next.isASCII, next.isLowercase { index += 1 }
            let word = String(input[start..<index])
            if word == "v", spaced, boundary(), hasLeftSide {
                nodes.append(.space(0.1, range)); nodes.append(glyph("↓")); last = .mark
            } else if word.count == 1, isSpeciesStart, last != .prefix, current?.isWhitespace == true {
                // `x NH3`, `n H2O`: a lone letter before a space is a variable coefficient.
                nodes.append(glyph(word, .ordinary, .italic)); last = .coefficient
            } else {
                appendWord(glyph(word)); inSpecies = true
            }
        case "+", "-", "−":
            try parseSign(ch)
        case "=":
            index += 1
            if !spaced, last == .species, !boundary() {
                nodes.append(glyph("=")); last = .joiner; inSpecies = false
            } else if spaced, boundary(), hasLeftSide {
                nodes.append(glyph("=", .relation)); last = .joiner; inSpecies = false
            } else { throw reject() }
        case "#":
            index += 1
            guard !spaced, last == .species, !boundary() else { throw reject() }
            nodes.append(glyph("≡")); last = .joiner; inSpecies = false
        case "^":
            index += 1
            if spaced, boundary(), hasLeftSide {
                nodes.append(.space(0.1, range)); nodes.append(glyph("↑")); last = .mark
            } else if isSpeciesStart || last == .coefficient {
                // `^{14}C`, and after a coefficient `3^{1}_{0}n`.
                try parsePrescript(firstIsSuperscript: true)
            } else {
                guard last == .species || last == .coefficient else { throw reject() }
                try attach(superscript: try scriptContent(superscript: true))
            }
        case "_":
            index += 1
            if isSpeciesStart || last == .coefficient { try parsePrescript(firstIsSuperscript: false) }
            else {
                guard last == .species else { throw reject() }
                try attach(subscript: try scriptContent(superscript: false))
            }
        case "(":
            if let state = stateToken(at: index), last == .species || last == .mark {
                nodes.append(glyph(state)); index += state.count; last = .species; inSpecies = false
            } else { openGroup("(") }
        case "[":
            openGroup("[")
        case ")", "]":
            guard groups.popLast() == (ch == ")" ? "(" : "["), last == .species || last == .mark else { throw reject() }
            nodes.append(glyph(String(ch), .close)); index += 1; last = .species; inSpecies = true
        case "{":
            let content = try bracedContent()
            if content.trimmingCharacters(in: .whitespaces).isEmpty {
                // `{}^{14}C`: an empty group only anchors the prescripts that follow.
                guard current == "^" || current == "_" else { throw reject() }
                last = .prefix
            } else {
                var inner = ChemistryParser(input: Array(content), range: range, math: math, depth: depth + 1)
                appendWord(try inner.parseExpression()); inSpecies = true
            }
        case ".", "*", "·", "•":
            guard last == .species else { throw reject() }
            index += 1; nodes.append(glyph("·")); last = .joiner; inSpecies = false
        case ",", ";", ":":
            guard hasLeftSide else { throw reject() }
            index += 1; nodes.append(glyph(String(ch), .punctuation)); last = .joiner; inSpecies = false
        case "/":
            guard last == .species else { throw reject() }
            index += 1; nodes.append(glyph("/")); last = .joiner; inSpecies = false
        case "'":
            guard last == .species else { throw reject() }
            index += 1; try attach(superscript: glyph("′"))
        case "$":
            index += 1
            guard let close = input[index...].firstIndex(of: "$"), close > index else { throw reject() }
            appendWord(try math(String(input[index..<close]))); index = close + 1; inSpecies = false
        case "\\":
            try parseCommand()
        case "↑", "↓":
            guard hasLeftSide else { throw reject() }
            index += 1; nodes.append(.space(0.1, range)); nodes.append(glyph(String(ch))); last = .mark
        case _ where Self.isCJK(ch):
            let start = index
            while let next = current, Self.isCJK(next) { index += 1 }
            appendWord(.text(String(input[start..<index]), .text, range)); inSpecies = false
        case _ where ch.isLetter || "°µΔ₀₁₂₃₄₅₆₇₈₉⁰¹²³⁴⁵⁶⁷⁸⁹⁺⁻".contains(ch):
            // Greek letters, the degree / micro signs and precomposed sub- and superscripts stand as written.
            index += 1; appendWord(glyph(String(ch))); inSpecies = true
        default:
            throw reject()
        }
    }

    /// A new species may start here: digits are a coefficient, `^` / `_` are prescripts.
    var isSpeciesStart: Bool { last == .none || last == .joiner || last == .groupOpen || last == .prefix || (spaced && last != .coefficient) }

    mutating func appendWord(_ node: FormulaNode) {
        // Two words separated by a space keep a space (`->[high temp]`); everything else is set tight.
        if spaced, last == .species { nodes.append(.space(0.25, range)) }
        nodes.append(node); last = .species
    }

    mutating func openGroup(_ ch: Character) {
        if spaced, last == .species { nodes.append(.space(0.25, range)) }
        groups.append(ch); nodes.append(glyph(String(ch), .open)); index += 1
        last = .groupOpen; inSpecies = false
    }

    mutating func parseNumber() throws {
        let start = index
        while let next = current, next.isASCII, next.isNumber { index += 1 }
        let value = String(input[start..<index])
        if inSpecies, last == .species, !spaced {
            try attach(subscript: .number(value, range)); return
        }
        guard isSpeciesStart else { throw reject() }
        if current == ".", let digit = peek(1), digit.isASCII, digit.isNumber {
            index += 1
            let fractionStart = index
            while let next = current, next.isASCII, next.isNumber { index += 1 }
            nodes.append(.number(value + "." + String(input[fractionStart..<index]), range))
        } else if current == "/", let digit = peek(1), digit.isASCII, digit.isNumber {
            index += 1
            let denominatorStart = index
            while let next = current, next.isASCII, next.isNumber { index += 1 }
            nodes.append(.fraction(numerator: .number(value, range), denominator: .number(String(input[denominatorStart..<index]), range),
                                   style: .text, rule: true, range))
        } else {
            nodes.append(.number(value, range))
        }
        last = .coefficient; inSpecies = false
    }

    mutating func parseSign(_ ch: Character) throws {
        if spaced || last != .species {
            // ` + ` / ` - ` between terms; a leading `-` before an atom is a bond (`-CH3`).
            index += 1
            if boundary(), hasLeftSide {
                nodes.append(glyph(ch == "+" ? "+" : "−", .binary)); last = .joiner; inSpecies = false
            } else if ch != "+", !boundary(), isSpeciesStart || last == .groupOpen {
                nodes.append(glyph("−")); last = .joiner; inSpecies = false
            } else { throw reject() }
            return
        }
        // Attached to a species: a bond when an atom follows (`CH3-CH3`), otherwise a charge (`Cl-`, `NH4+`).
        if ch != "+", let next = peek(1), next.isLetter || next == "[" || next == "{" || next == "\\" || (next == "(" && stateToken(at: index + 1) == nil) {
            index += 1; nodes.append(glyph("−")); last = .joiner; inSpecies = false; return
        }
        let start = index
        while let next = current, next == "+" || next == "-" || next == "−" { index += 1 }
        try attach(superscript: charge(digits: "", signs: String(input[start..<index])))
    }

    func charge(digits: String, signs: String) -> FormulaNode {
        let sign = glyph(signs.map { $0 == "+" ? "+" : "−" }.joined())
        return digits.isEmpty ? sign : .row([.number(digits, range), sign], range)
    }

    /// The text after `^` or `_`: a braced group, a charge (`2-`, `+`), a command (`\circ`), or one character.
    mutating func scriptContent(superscript: Bool) throws -> FormulaNode {
        guard let first = current, !first.isWhitespace else { throw reject() }
        let raw: String
        if first == "{" {
            raw = try bracedContent()
        } else if first == "\\" {
            let start = index; index += 1
            while let next = current, next.isASCII, next.isLetter { index += 1 }
            if index == start + 1 { index += 1 }
            raw = String(input[start..<index])
        } else if superscript, first.isNumber || first == "+" || first == "-" {
            let start = index
            while let next = current, next.isASCII, next.isNumber { index += 1 }
            while let next = current, next == "+" || next == "-" { index += 1 }
            if index == start { index += 1 }
            raw = String(input[start..<index])
        } else if first.isASCII, first.isNumber {
            let start = index
            while let next = current, next.isASCII, next.isNumber { index += 1 }
            raw = String(input[start..<index])
        } else {
            index += 1; raw = String(first)
        }
        return try interpretScript(raw.trimmingCharacters(in: .whitespaces), superscript: superscript)
    }

    func interpretScript(_ raw: String, superscript: Bool) throws -> FormulaNode {
        guard !raw.isEmpty else { throw reject() }
        if superscript {
            if let match = raw.wholeMatch(of: #/([0-9]*)([+\-−]+)/#) { return charge(digits: String(match.1), signs: String(match.2)) }
            if let match = raw.wholeMatch(of: #/([+\-−])([0-9]+)/#) { return .row([glyph(match.1 == "+" ? "+" : "−"), .number(String(match.2), range)], range) }
            if raw == "." || raw == "·" || raw == "•" { return glyph("•") }
            if raw == "*" { return glyph("*") }
            if raw.wholeMatch(of: #/[+\-−]?[IVX]+|0/#) != nil { return glyph(raw.replacingOccurrences(of: "-", with: "−")) }
        }
        if raw.allSatisfy({ $0.isASCII && $0.isNumber }) { return .number(raw, range) }
        if raw.hasPrefix("$"), raw.hasSuffix("$"), raw.count > 2 { return try math(String(raw.dropFirst().dropLast())) }
        return try math(raw)
    }

    mutating func attach(subscript sub: FormulaNode? = nil, superscript sup: FormulaNode? = nil) throws {
        guard let previous = nodes.popLast() else { throw reject() }
        if case .scripts(let base, let oldSub, let oldSup, let r) = previous {
            if (sub != nil && oldSub != nil) || (sup != nil && oldSup != nil) { throw reject() }
            nodes.append(.scripts(base: base, subscript: oldSub ?? sub, superscript: oldSup ?? sup, r))
        } else {
            nodes.append(.scripts(base: previous, subscript: sub, superscript: sup, range))
        }
    }

    /// `^{14}_{6}C`, `_{6}^{14}C`: scripts on an empty base, followed by the atom they belong to.
    mutating func parsePrescript(firstIsSuperscript: Bool) throws {
        if spaced, last == .species { nodes.append(.space(0.25, range)) }
        var sup: FormulaNode?, sub: FormulaNode?
        if firstIsSuperscript { sup = try scriptContent(superscript: true) } else { sub = try scriptContent(superscript: false) }
        if current == (firstIsSuperscript ? "_" : "^") {
            index += 1
            if firstIsSuperscript { sub = try scriptContent(superscript: false) } else { sup = try scriptContent(superscript: true) }
        }
        guard let next = current, next.isLetter || next == "[" || next == "(" || next == "\\" || next == "{" else { throw reject() }
        nodes.append(.scripts(base: .row([], range), subscript: sub, superscript: sup, range))
        last = .prefix; inSpecies = false
    }

    /// `(aq)`, `(s)`, `(l)`, `(g)`, `(sol)`, `(cr)`, `(conc)`…: up to five lowercase letters in parentheses.
    func stateToken(at start: Int) -> String? {
        guard start < input.count, input[start] == "(" else { return nil }
        var end = start + 1
        while end < input.count, input[end].isASCII, input[end].isLowercase, end - start <= 5 { end += 1 }
        guard end > start + 1, end < input.count, input[end] == ")" else { return nil }
        return String(input[start...end])
    }

    mutating func parseArrow(_ arrow: (token: String, kind: FormulaArrowKind, glyph: String?)) throws {
        guard hasLeftSide else { throw reject() }
        index += arrow.token.count
        var above: FormulaNode?, below: FormulaNode?
        if current == "[" {
            above = try label(try bracketContent())
            if current == "[" { below = try label(try bracketContent()) }
        }
        if above == nil, below == nil, let symbol = arrow.glyph {
            nodes.append(glyph(symbol, .relation))
        } else {
            nodes.append(.labeledArrow(arrow.kind, above: above ?? .row([], range), below: below, range))
        }
        last = .joiner; inSpecies = false
    }

    /// Arrow labels are chemistry (`->[H2O]`), falling back to math (`->[n\to\infty]`).
    func label(_ content: String) throws -> FormulaNode? {
        var text = content.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("{"), text.hasSuffix("}"), text.count >= 2 { text = String(text.dropFirst().dropLast()) }
        guard !text.isEmpty else { return nil }
        var inner = ChemistryParser(input: Array(text), range: range, math: math, depth: depth + 1)
        if let node = try? inner.parseExpression() { return node }
        return try math(text)
    }

    /// `\bond{=}`, spacing commands, and any other command with its braced arguments, handed to the math parser.
    mutating func parseCommand() throws {
        let start = index; index += 1
        guard let first = current else { throw reject() }
        if first.isASCII, first.isLetter {
            while let next = current, next.isASCII, next.isLetter { index += 1 }
        } else { index += 1 }
        let name = String(input[(start + 1)..<index])
        let spaces: [String: CGFloat] = [",": 0.166, ":": 0.222, ";": 0.278, " ": 0.33, "quad": 1, "qquad": 2, "!": -0.166]
        if let width = spaces[name] { nodes.append(.space(width, range)); return }
        if name == "bond" {
            let bonds = ["-": "−", "1": "−", "=": "=", "2": "=", "#": "≡", "3": "≡", "~": "∼", "~-": "≃", "~=": "≅", "...": "⋯", "....": "⋯"]
            guard let bond = bonds[try bracedContent().trimmingCharacters(in: .whitespaces)] else { throw reject() }
            nodes.append(glyph(bond)); last = .joiner; inSpecies = false; return
        }
        while current == "{" { _ = try bracedContent() }
        appendWord(try math(String(input[start..<index]))); inSpecies = false
    }

    /// Reads `{…}` with nesting and returns the inside.
    mutating func bracedContent() throws -> String {
        guard current == "{" else { throw reject() }
        var nesting = 0
        let start = index
        while let ch = current {
            index += 1
            if ch == "{" { nesting += 1 }
            if ch == "}" { nesting -= 1; if nesting == 0 { return String(input[(start + 1)..<(index - 1)]) } }
        }
        throw reject()
    }

    /// Reads `[…]` (nested brackets and braces allowed) and returns the inside.
    mutating func bracketContent() throws -> String {
        guard current == "[" else { throw reject() }
        var brackets = 0, braces = 0
        let start = index
        while let ch = current {
            index += 1
            switch ch {
            case "{": braces += 1
            case "}": braces -= 1
            case "[" where braces == 0: brackets += 1
            case "]" where braces == 0:
                brackets -= 1
                if brackets == 0 { return String(input[(start + 1)..<(index - 1)]) }
            default: break
            }
        }
        throw reject()
    }
}
