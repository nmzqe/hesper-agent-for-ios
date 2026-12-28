import Foundation
import CoreGraphics
import CoreText

// MARK: - Public model

public enum FormulaMode: String, Sendable, Hashable, Codable {
    case inline
    case display
}

public struct FormulaColor: Sendable, Hashable, Codable {
    public var red: CGFloat
    public var green: CGFloat
    public var blue: CGFloat
    public var alpha: CGFloat
    public init(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat = 1) {
        self.red = min(max(red, 0), 1); self.green = min(max(green, 0), 1)
        self.blue = min(max(blue, 0), 1); self.alpha = min(max(alpha, 0), 1)
    }
    public static let black = FormulaColor(red: 0, green: 0, blue: 0)
}

public struct FormulaStyle: Sendable, Hashable, Codable {
    public var fontSize: CGFloat
    public var availableWidth: CGFloat?
    public var mode: FormulaMode
    public var mathFontName: String?
    public var textFontName: String?
    public init(fontSize: CGFloat = 20, availableWidth: CGFloat? = nil, mode: FormulaMode = .inline,
                mathFontName: String? = nil, textFontName: String? = nil) {
        self.fontSize = fontSize; self.availableWidth = availableWidth; self.mode = mode
        self.mathFontName = mathFontName; self.textFontName = textFontName
    }
}

public struct FormulaSourceRange: Sendable, Hashable, Codable {
    public let lowerBound: Int
    public let upperBound: Int
    public init(_ lowerBound: Int, _ upperBound: Int) { self.lowerBound = lowerBound; self.upperBound = upperBound }
    public var length: Int { max(0, upperBound - lowerBound) }
}

public enum FormulaDiagnosticSeverity: String, Sendable, Codable { case warning, error }
public struct FormulaDiagnostic: Sendable, Hashable, Codable {
    public let severity: FormulaDiagnosticSeverity
    public let message: String
    public let range: FormulaSourceRange
    public init(_ severity: FormulaDiagnosticSeverity, _ message: String, range: FormulaSourceRange) {
        self.severity = severity; self.message = message; self.range = range
    }
}

public enum FormulaMathClass: String, Sendable, Hashable, Codable { case ordinary, operatorClass, binary, relation, open, close, punctuation, largeOperator, accent }
public enum FormulaFontStyle: String, Sendable, Hashable, Codable { case math, roman, italic, bold, boldItalic, calligraphic, fraktur, blackboard, sans, monospace, text }
public enum FormulaFractionStyle: String, Sendable, Hashable, Codable { case normal, display, text, continued, binomial, atop }
public enum FormulaLimitsPolicy: String, Sendable, Hashable, Codable { case auto, limits, noLimits }
public enum FormulaAccentKind: String, Sendable, Hashable, Codable { case overline, underline, hat, widehat, tilde, widetilde, vec, overrightarrow, overleftarrow, overleftrightarrow, dot, ddot, breve, check, acute, grave, bar, overbrace, underbrace }
public enum FormulaCancelKind: String, Sendable, Hashable, Codable { case forward, backward, cross, horizontal }
public enum FormulaMathStyle: String, Sendable, Hashable, Codable {
    case display, text, script, scriptscript
    /// `\tiny` … `\Huge`, as multiples of the normal size.
    case tiny, scriptSize, footnoteSize, small, normalSize, large, larger, largest, huge, huger

    var sizeFactor: CGFloat {
        switch self {
        case .display, .text, .normalSize: return 1
        case .script: return 0.7
        case .scriptscript, .tiny: return 0.5
        case .scriptSize: return 0.7
        case .footnoteSize: return 0.8
        case .small: return 0.9
        case .large: return 1.2
        case .larger: return 1.44
        case .largest: return 1.728
        case .huge: return 2.074
        case .huger: return 2.488
        }
    }
}
/// Stretchy arrows (`\xrightarrow`-style commands and mhchem reaction arrows).
/// Two-shaft kinds stack one arrow over the other (⇄, ⇌ and the mhchem `<=>>` / `<<=>` variants).
public enum FormulaArrowKind: String, Sendable, Hashable, Codable {
    case right, left, leftRight, doubleRight, doubleLeft, doubleLeftRight, equals
    case rightOverLeft, leftOverRight, equilibrium, reverseEquilibrium, equilibriumRight, equilibriumLeft
    case mapsTo, hookRight, hookLeft, twoHeadRight, twoHeadLeft
    case harpoonRightUp, harpoonRightDown, harpoonLeftUp, harpoonLeftDown

    var isStacked: Bool {
        switch self {
        case .rightOverLeft, .leftOverRight, .equilibrium, .reverseEquilibrium, .equilibriumRight, .equilibriumLeft: return true
        default: return false
        }
    }
}

public struct FormulaLength: Sendable, Hashable, Codable {
    public let value: CGFloat
    public let unit: String
    func points(fontSize: CGFloat) -> CGFloat {
        let factors: [String: CGFloat] = ["pt": 1, "bp": 72.27 / 72, "mm": 72.27 / 25.4,
            "cm": 72.27 / 2.54, "in": 72.27, "pc": 12, "sp": 1 / 65536,
            "em": fontSize, "ex": fontSize * 0.43, "mu": fontSize / 18]
        return value * (factors[unit] ?? 0)
    }
}

public indirect enum FormulaNode: Sendable, Hashable, Codable {
    case row([FormulaNode], FormulaSourceRange)
    case glyph(String, FormulaMathClass, FormulaFontStyle, FormulaSourceRange)
    case number(String, FormulaSourceRange)
    case relation(String, FormulaSourceRange)
    case punctuation(String, FormulaSourceRange)
    case space(CGFloat, FormulaSourceRange)
    case scripts(base: FormulaNode, subscript: FormulaNode?, superscript: FormulaNode?, FormulaSourceRange)
    case fraction(numerator: FormulaNode, denominator: FormulaNode, style: FormulaFractionStyle, rule: Bool, FormulaSourceRange)
    case radical(radicand: FormulaNode, index: FormulaNode?, FormulaSourceRange)
    case delimiterPair(left: String, body: FormulaNode, right: String, sizing: CGFloat?, FormulaSourceRange)
    case largeOperator(String, FormulaLimitsPolicy, subscript: FormulaNode?, superscript: FormulaNode?, FormulaSourceRange)
    case accent(FormulaAccentKind, FormulaNode, Bool, FormulaSourceRange)
    case overUnder(above: FormulaNode, base: FormulaNode, below: FormulaNode?, FormulaSourceRange)
    case labeledArrow(FormulaArrowKind, above: FormulaNode, below: FormulaNode?, FormulaSourceRange)
    case matrix(rows: [[FormulaNode]], environment: String, left: String?, right: String?, rowSpacing: [FormulaLength?] = [], FormulaSourceRange)
    case aligned(rows: [[FormulaNode]], environment: String, rowSpacing: [FormulaLength?] = [], FormulaSourceRange)
    case text(String, FormulaFontStyle, FormulaSourceRange)
    case fontScope(FormulaFontStyle, FormulaNode, FormulaSourceRange)
    case mathStyle(FormulaMathStyle, FormulaNode, FormulaSourceRange)
    case colorScope(FormulaColor, FormulaNode, FormulaSourceRange)
    case box(FormulaNode, border: Bool, backgroundRequested: Bool, FormulaSourceRange)
    case phantom(FormulaNode, horizontal: Bool, vertical: Bool, FormulaSourceRange)
    case cancel(FormulaNode, FormulaCancelKind, FormulaSourceRange)
    case unknownCommand(String, [FormulaNode], FormulaSourceRange)
    case unknownText(String, FormulaSourceRange)
}

public struct FormulaDocument: Sendable, Hashable, Codable {
    public let source: String
    public let mode: FormulaMode
    public let children: [FormulaNode]
    public let diagnostics: [FormulaDiagnostic]
    public init(source: String, mode: FormulaMode, children: [FormulaNode], diagnostics: [FormulaDiagnostic] = []) {
        self.source = source; self.mode = mode; self.children = children; self.diagnostics = diagnostics
    }
}

public enum FormulaError: Error, Sendable, CustomStringConvertible {
    case diagnostics([FormulaDiagnostic])
    case budgetExceeded(String, FormulaSourceRange)
    case invalidSize
    public var description: String {
        switch self { case .diagnostics(let d): return d.map { "\($0.message) [\($0.range.lowerBound)..<\($0.range.upperBound)]" }.joined(separator: "\n"); case .budgetExceeded(let m, _): return m; case .invalidSize: return "Formula has no finite drawable size" }
    }
}

func nodeRange(_ n: FormulaNode) -> FormulaSourceRange { switch n { case .row(_,let r),.glyph(_,_,_,let r),.number(_,let r),.relation(_,let r),.punctuation(_,let r),.space(_,let r),.scripts(_,_,_,let r),.fraction(_,_,_,_,let r),.radical(_,_,let r),.delimiterPair(_,_,_,_,let r),.largeOperator(_,_,_,_,let r),.accent(_,_,_,let r),.overUnder(_,_,_,let r),.labeledArrow(_,_,_,let r),.matrix(_,_,_,_,_,let r),.aligned(_,_,_,let r),.text(_,_,let r),.fontScope(_,_,let r),.mathStyle(_,_,let r),.colorScope(_,_,let r),.box(_,_,_,let r),.phantom(_,_,_,let r),.cancel(_,_,let r),.unknownCommand(_,_,let r),.unknownText(_,let r): return r } }
extension FormulaSourceRange { func union(_ other: FormulaSourceRange)->FormulaSourceRange { .init(min(lowerBound,other.lowerBound),max(upperBound,other.upperBound)) } }
