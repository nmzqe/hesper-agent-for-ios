import Foundation
import CoreGraphics
import CoreText

public struct FormulaLayout: @unchecked Sendable {
    public let source: String
    public let mode: FormulaMode
    public let size: CGSize
    public let ascent: CGFloat
    public let descent: CGFloat
    public let baseline: CGFloat
    public let diagnostics: [FormulaDiagnostic]
    public let lineBreakOffsets: [CGFloat]
    let root: LayoutNode

    init(source: String, mode: FormulaMode, size: CGSize, ascent: CGFloat, descent: CGFloat,
         root: LayoutNode, diagnostics: [FormulaDiagnostic], lineBreakOffsets: [CGFloat] = []) {
        self.source = source
        self.mode = mode
        self.size = size
        self.ascent = ascent
        self.descent = descent
        self.baseline = ascent
        self.root = root
        self.diagnostics = diagnostics
        self.lineBreakOffsets = lineBreakOffsets
    }
}

struct LayoutNode: @unchecked Sendable {
    var kind: LayoutKind
    // Frames use a top-left origin in a logical, downward-growing coordinate system.
    var frame: CGRect
    var ascent: CGFloat
    var descent: CGFloat
    var children: [LayoutNode]
    var color: FormulaColor?
}

enum LayoutKind: @unchecked Sendable {
    // CTLine is immutable; Core Text shaping is performed once during measurement.
    case glyph(CTLine, CGFloat)
    case line(CGFloat)
    case border(CGFloat)
    case path(CGPath, CGFloat)
    case transform(CGFloat, CGFloat)
    case none
}

private struct Measured {
    var width: CGFloat
    var ascent: CGFloat
    var descent: CGFloat
    var leading: CGFloat
    var mathClass: FormulaMathClass
    var node: LayoutNode
    var firstClass: FormulaMathClass? = nil
    var lastClass: FormulaMathClass? = nil
    var height: CGFloat { ascent + descent }
}

public struct FormulaTypesetter: Sendable {
    public init() {}

    public static func layout(document: FormulaDocument, style: FormulaStyle) throws -> FormulaLayout {
        try Self().layout(document: document, style: style)
    }

    public func layout(document: FormulaDocument, style: FormulaStyle) throws -> FormulaLayout {
        guard style.fontSize.isFinite, style.fontSize > 0, style.fontSize <= 512 else {
            throw FormulaError.invalidSize
        }
        try validate(document)

        let context = LayoutContext(style: style)
        let content = context.measureRow(document.children, size: style.fontSize)
        if context.missingGlyph {
            throw FormulaError.diagnostics([.init(.error, "System fonts cannot draw a formula character", range: .init(0, document.source.utf16.count))])
        }
        let margin = max(1, style.fontSize * 0.08)
        let width = content.width + margin * 2
        let ascent = content.ascent + margin
        let descent = content.descent + margin
        let height = ascent + descent

        guard width.isFinite, height.isFinite, width > 0, height > 0 else {
            throw FormulaError.invalidSize
        }
        if let available = style.availableWidth, available > 0, width > available * 8 {
            throw FormulaError.budgetExceeded(
                "Formula exceeds available width budget",
                FormulaSourceRange(0, document.source.utf16.count)
            )
        }
        let pixels = width * height * max(style.fontSize / 20, 1)
        guard pixels.isFinite, pixels <= 40_000_000 else {
            throw FormulaError.budgetExceeded(
                "Formula exceeds pixel budget",
                FormulaSourceRange(0, document.source.utf16.count)
            )
        }

        var child = content.node
        child.frame.origin = CGPoint(x: margin, y: margin)
        let root = LayoutNode(
            kind: .none,
            frame: CGRect(x: 0, y: 0, width: width, height: height),
            ascent: ascent,
            descent: descent,
            children: [child],
            color: nil
        )
        var lineBreakOffsets: [CGFloat] = []
        // Only top-level comma-separated items may wrap independently. A comma
        // inside f(x,y), a group, fraction or matrix never becomes a break.
        let atoms = document.children.filter { if case .space = $0 { return false }; return true }
        if document.mode == .inline, atoms.count == content.node.children.count {
            var nesting = 0
            for (index, atom) in atoms.enumerated() {
                if case .glyph(_, .open, _, _) = atom { nesting += 1 }
                if case .glyph(_, .close, _, _) = atom { nesting = max(0, nesting - 1) }
                let comma: Bool
                switch atom {
                case .glyph(",", .punctuation, _, _), .punctuation(",", _): comma = true
                default: comma = false
                }
                if comma, nesting == 0, index + 1 < atoms.count {
                    let current = content.node.children[index].frame
                    let next = content.node.children[index + 1].frame
                    if next.minX >= current.maxX { lineBreakOffsets.append(margin + (current.maxX + next.minX) / 2) }
                }
            }
        }
        return FormulaLayout(
            source: document.source,
            mode: document.mode,
            size: CGSize(width: width, height: height),
            ascent: ascent,
            descent: descent,
            root: root,
            diagnostics: document.diagnostics,
            lineBreakOffsets: lineBreakOffsets
        )
    }
    // Callers may construct an AST without the parser. Check it iteratively
    // before entering recursive measurement.
    private func validate(_ document: FormulaDocument) throws {
        if document.diagnostics.contains(where: { $0.severity == .error }) {
            throw FormulaError.diagnostics(document.diagnostics)
        }
        var pending = document.children.map { ($0, 0) }
        var count = 0
        while let (node, depth) = pending.popLast() {
            count += 1
            guard count <= 20_000, depth <= 128 else {
                throw FormulaError.budgetExceeded("Formula layout tree budget exceeded", nodeRange(node))
            }
            let children: [FormulaNode]
            switch node {
            case .row(let items, _): children = items
            case .scripts(let base, let sub, let sup, _): children = [base] + [sub, sup].compactMap { $0 }
            case .fraction(let top, let bottom, _, _, _): children = [top, bottom]
            case .radical(let body, let degree, _): children = [body] + [degree].compactMap { $0 }
            case .delimiterPair(_, let body, _, _, _), .accent(_, let body, _, _),
                 .fontScope(_, let body, _), .mathStyle(_, let body, _), .colorScope(_, let body, _),
                 .box(let body, _, _, _), .phantom(let body, _, _, _), .cancel(let body, _, _): children = [body]
            case .largeOperator(_, _, let sub, let sup, _): children = [sub, sup].compactMap { $0 }
            case .overUnder(let above, let base, let below, _): children = [above, base] + [below].compactMap { $0 }
            case .labeledArrow(_, let above, let below, _): children = [above] + [below].compactMap { $0 }
            case .matrix(let rows, _, _, _, _, _), .aligned(let rows, _, _, _):
                guard rows.count <= 512, rows.allSatisfy({ $0.count <= 128 }) else {
                    throw FormulaError.budgetExceeded("Formula grid budget exceeded", nodeRange(node))
                }
                children = rows.flatMap { $0 }
            case .unknownCommand, .unknownText:
                throw FormulaError.diagnostics([.init(.error, "Unresolved formula node", range: nodeRange(node))])
            default: children = []
            }
            pending.append(contentsOf: children.map { ($0, depth + 1) })
        }
    }
}

private final class LayoutContext {
    private struct FontKey: Hashable { let size: CGFloat; let style: FormulaFontStyle }
    let style: FormulaStyle
    let inheritedFont: FormulaFontStyle?
    var missingGlyph = false
    private var fonts: [FontKey: CTFont] = [:]

    init(style: FormulaStyle, inheritedFont: FormulaFontStyle? = nil) {
        self.style = style
        self.inheritedFont = inheritedFont
    }

    func child(_ node: FormulaNode, size: CGFloat, mode: FormulaMode) -> Measured {
        var adjusted = style
        adjusted.mode = mode
        let context = LayoutContext(style: adjusted, inheritedFont: inheritedFont)
        let measured = context.measure(node, size: size)
        missingGlyph = missingGlyph || context.missingGlyph
        return measured
    }

    func font(size: CGFloat, style: FormulaFontStyle) -> CTFont {
        let key = FontKey(size: size, style: style)
        if let cached = fonts[key] { return cached }
        let requested: String
        switch style {
        case .text: requested = self.style.textFontName ?? "PingFangSC-Regular"
        case .sans: requested = "Helvetica"
        case .monospace: requested = "Courier"
        default: requested = self.style.mathFontName ?? "TimesNewRomanPSMT"
        }
        let base = CTFontCreateWithName(requested as CFString, max(1, size), nil)
        let result: CTFont
        switch style {
        case .bold, .boldItalic:
            let traits: CTFontSymbolicTraits = style == .boldItalic
                ? [.boldTrait, .italicTrait] : [.boldTrait]
            result = CTFontCreateCopyWithSymbolicTraits(base, max(1, size), nil, traits, traits) ?? base
        case .italic:
            result = CTFontCreateCopyWithSymbolicTraits(base, max(1, size), nil, .italicTrait, .italicTrait) ?? base
        default:
            result = base
        }
        fonts[key] = result
        return result
    }

    func attributedLine(_ value: String, font: CTFont) -> CTLine {
        CTLineCreateWithAttributedString(NSAttributedString(
            string: value,
            attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font,
                         NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true]
        ))
    }

    func glyph(_ value: String, _ mathClass: FormulaMathClass, _ fontStyle: FormulaFontStyle,
               _ size: CGFloat, leading: CGFloat = 0) -> Measured {
        if value.isEmpty { return emptyMeasure(size: 0) }
        var effectiveStyle = fontStyle == .math ? (inheritedFont ?? .math) : fontStyle
        if effectiveStyle == .math {
            // Capital Greek stays upright, as in TeX (第 143 条：化学式里的 Δ 原来是斜的).
            effectiveStyle = value.unicodeScalars.allSatisfy {
                CharacterSet.letters.contains($0) && $0.value < 0x400 && !(0x391...0x3A9).contains($0.value)
            } ? .italic : .roman
        }
        let actualFont = font(size: size, style: effectiveStyle)
        let alphabet = mathAlphabet(value, style: effectiveStyle)
        // Mathematical arrows/suits must use text glyphs, even when the system
        // cascade would otherwise select Apple Color Emoji for that scalar.
        let textGlyphs = alphabet.unicodeScalars.map { scalar in
            String(scalar) + (scalar.value > 127 && scalar.properties.isEmoji && fontStyle != .text ? "\u{FE0E}" : "")
        }.joined()
        let line = attributedLine(textGlyphs, font: actualFont)
        var lineAscent: CGFloat = 0
        var lineDescent: CGFloat = 0
        var lineLeading: CGFloat = 0
        let typographicWidth = CGFloat(CTLineGetTypographicBounds(
            line, &lineAscent, &lineDescent, &lineLeading
        ))
        let bounds = CTLineGetBoundsWithOptions(line, [.useGlyphPathBounds])
        let leftInset = bounds.isNull ? 0 : max(0, -bounds.minX)
        let width = max(0, typographicWidth, bounds.isNull ? 0 : bounds.maxX) + leftInset
        let ascent = max(lineAscent, bounds.isNull ? 0 : bounds.maxY)
        let descent = max(lineDescent, bounds.isNull ? 0 : -bounds.minY)
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            var glyphs = [CGGlyph](repeating: 0, count: CTRunGetGlyphCount(run))
            CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
            if glyphs.contains(0) { missingGlyph = true }
        }
        let node = LayoutNode(
            kind: .glyph(line, leftInset),
            frame: CGRect(x: 0, y: 0, width: width, height: ascent + descent),
            ascent: ascent,
            descent: descent,
            children: [],
            color: nil
        )
        return Measured(width: width, ascent: ascent, descent: descent, leading: leading,
                        mathClass: mathClass, node: node)
    }

    func measure(_ node: FormulaNode, size: CGFloat,
                 previous: FormulaMathClass? = nil) -> Measured {
        switch node {
        case .row(let nodes, _): return measureRow(nodes, size: size)
        case .glyph(let value, let cls, let fs, _):
            return glyph(value, cls, fs, size, leading: spacing(cls, previous, size))
        case .number(let value, _):
            return glyph(value, .ordinary, .math, size, leading: spacing(.ordinary, previous, size))
        case .relation(let value, _):
            return glyph(value, .relation, .math, size, leading: spacing(.relation, previous, size))
        case .punctuation(let value, _):
            return glyph(value, .punctuation, .math, size, leading: spacing(.punctuation, previous, size))
        case .space(let em, _):
            let width = em * size
            let a: CGFloat = 0
            let d: CGFloat = 0
            return Measured(width: width, ascent: a, descent: d, leading: 0, mathClass: .ordinary,
                            node: LayoutNode(kind: .none, frame: CGRect(x: 0, y: 0, width: width, height: a + d),
                                             ascent: a, descent: d, children: [], color: nil))
        case .scripts(let base, let sub, let sup, _):
            return measureScripts(base: base, sub: sub, sup: sup, size: size)
        case .fraction(let numerator, let denominator, let fractionStyle, let rule, _):
            return measureFraction(numerator, denominator, fractionStyle, rule, size)
        case .radical(let radicand, let index, _):
            return measureRadical(radicand, index, size)
        case .delimiterPair(let left, let body, let right, let sizing, _):
            return measureDelimiter(left, body, right, sizing, size)
        case .largeOperator(let operation, let policy, let sub, let sup, _):
            return measureLargeOperator(operation, policy, sub: sub, sup: sup, size: size)
        case .accent(let kind, let body, let wide, _):
            return measureAccent(kind, body, wide: wide, size: size)
        case .overUnder(let above, let base, let below, _):
            return measureOverUnder(above, base, below, size)
        case .labeledArrow(let kind, let above, let below, let range):
            let labelWidth = max(child(above, size: size * 0.65, mode: .inline).width,
                                 below.map { child($0, size: size * 0.65, mode: .inline).width } ?? 0)
            let width = max(size * 1.6, labelWidth + size * 0.6)
            let stroke = max(0.7, size * 0.045)
            // Centred on the math axis (a quarter em above the baseline); stacked kinds hang a little below it.
            let height = size * (kind.isStacked ? 0.66 : 0.5), axis = size * 0.25
            let ascent = axis + height / 2, descent = max(0, height / 2 - axis)
            let path = FormulaArrowPath.make(kind, width: width, height: ascent + descent, size: size, inset: stroke)
            let arrow = Measured(width: width, ascent: ascent, descent: descent, leading: 0, mathClass: .relation,
                node: LayoutNode(kind: .path(path, stroke), frame: CGRect(x: 0, y: 0, width: width, height: ascent + descent),
                                 ascent: ascent, descent: descent, children: [], color: nil))
            return measureOverUnder(above, .row([], range), below, size, measuredBase: arrow)
        case .matrix(let rows, let environment, let left, let right, let spacing, _):
            return measureMatrix(rows, environment, left, right, size, spacing)
        case .aligned(let rows, let environment, let spacing, _):
            return measureMatrix(rows, environment, nil, nil, size, spacing)
        case .text(let value, let fs, _):
            return glyph(value, .ordinary, fs, size)
        case .fontScope(let fs, let body, _):
            return measureScoped(body, fs, size)
        case .mathStyle(let mathStyle, let body, _):
            let mode: FormulaMode = mathStyle == .display ? .display : [.text, .script, .scriptscript].contains(mathStyle) ? .inline : style.mode
            return child(body, size: size * mathStyle.sizeFactor, mode: mode)
        case .colorScope(let color, let body, _):
            var result = measure(body, size: size)
            result.node.color = color
            return result
        case .box(let body, let border, _, _):
            let content = measure(body, size: size)
            let padding = max(1, size * 0.18)
            var contentNode = content.node
            contentNode.frame.origin = CGPoint(x: padding, y: padding)
            var children = [contentNode]
            if border {
                children.append(LayoutNode(
                    kind: .border(max(1, size * 0.06)),
                    frame: CGRect(x: 0, y: 0, width: content.width + padding * 2,
                                  height: content.height + padding * 2),
                    ascent: content.ascent + padding,
                    descent: content.descent + padding,
                    children: [], color: nil
                ))
            }
            let width = content.width + padding * 2
            let ascent = content.ascent + padding
            let descent = content.descent + padding
            return Measured(width: width, ascent: ascent, descent: descent, leading: 0,
                            mathClass: .ordinary,
                            node: LayoutNode(kind: .none, frame: CGRect(x: 0, y: 0, width: width, height: ascent + descent),
                                             ascent: ascent, descent: descent, children: children, color: nil))
        case .phantom(let body, let horizontal, let vertical, _):
            var result = measure(body, size: size)
            if !horizontal { result.width = 0 }
            if !vertical {
                result.ascent = 0
                result.descent = 0
            }
            result.node.kind = .none
            result.node.children = []
            result.node.frame = CGRect(x: 0, y: 0, width: result.width, height: result.height)
            return result
        case .cancel(let body, let direction, _):
            var result = measure(body, size: size)
            let path = CGMutablePath()
            if direction == .forward || direction == .cross {
                path.move(to: CGPoint(x: 0, y: result.height))
                path.addLine(to: CGPoint(x: result.width, y: 0))
            }
            if direction == .backward || direction == .cross {
                path.move(to: .zero)
                path.addLine(to: CGPoint(x: result.width, y: result.height))
            }
            if direction == .horizontal {
                // `\sout`: one stroke through the math axis.
                path.move(to: CGPoint(x: 0, y: result.ascent - size * 0.25))
                path.addLine(to: CGPoint(x: result.width, y: result.ascent - size * 0.25))
            }
            result.node.children.append(LayoutNode(
                kind: .path(path, max(0.6, size * 0.045)),
                frame: .zero,
                ascent: 0, descent: 0, children: [], color: nil
            ))
            return result
        case .unknownCommand(let command, _, _):
            return glyph("\\" + command, .ordinary, .text, size)
        case .unknownText(let value, _):
            return glyph(value, .ordinary, .text, size)
        }
    }

    func spacing(_ cls: FormulaMathClass, _ previous: FormulaMathClass?, _ size: CGFloat) -> CGFloat {
        guard let previous else { return 0 }
        if previous == .open || cls == .close { return 0 }
        if cls == .relation || previous == .relation { return size * 0.25 }
        if cls == .binary || previous == .binary { return size * 0.18 }
        if previous == .punctuation { return size / 6 }
        if cls == .operatorClass || cls == .largeOperator || previous == .operatorClass || previous == .largeOperator {
            return size / 6
        }
        return 0
    }

    func measureRow(_ nodes: [FormulaNode], size: CGFloat) -> Measured {
        var children: [LayoutNode] = []
        var x: CGFloat = 0
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        let items = nodes.map { measure($0, size: size) }
        let visibleIndices = nodes.indices.filter { if case .space = nodes[$0] { return false }; return true }
        var classes = items.map { $0.mathClass }
        for (position, index) in visibleIndices.enumerated() where classes[index] == .binary {
            let previous = position > 0 ? classes[visibleIndices[position - 1]] : nil
            let next = position + 1 < visibleIndices.count ? classes[visibleIndices[position + 1]] : nil
            if previous == nil || [.binary, .relation, .open, .punctuation, .operatorClass, .largeOperator].contains(previous!)
                || next == nil || [.relation, .close, .punctuation].contains(next!) {
                classes[index] = .ordinary
            }
        }
        var previous: FormulaMathClass?
        var minX: CGFloat = 0, maxX: CGFloat = 0
        var measuredItems: [(Measured, CGFloat)] = []
        measuredItems.reserveCapacity(nodes.count)
        for (index, item) in items.enumerated() {
            if case .space = nodes[index] { x += item.width; continue }
            let leading = spacing(item.firstClass ?? classes[index], previous, size)
            let origin = x + leading
            measuredItems.append((item, origin))
            minX = min(minX, origin)
            maxX = max(maxX, origin + item.width)
            x = origin + item.width
            ascent = max(ascent, item.ascent)
            descent = max(descent, item.descent)
            previous = item.lastClass ?? classes[index]
        }
        for (item, proposedX) in measuredItems {
            var child = item.node
            child.frame.origin = CGPoint(x: proposedX - minX, y: ascent - item.ascent)
            children.append(child)
        }
        let width = max(0, max(x, maxX) - minX)
        let mathClass = visibleIndices.count == 1 ? classes[visibleIndices[0]] : .ordinary
        var result = Measured(width: width, ascent: ascent, descent: descent, leading: 0,
                        mathClass: mathClass,
                        node: LayoutNode(kind: .none, frame: CGRect(x: 0, y: 0, width: width, height: ascent + descent),
                                         ascent: ascent, descent: descent, children: children, color: nil))
        if let first = visibleIndices.first, let last = visibleIndices.last {
            result.firstClass = items[first].firstClass ?? classes[first]
            result.lastClass = items[last].lastClass ?? classes[last]
        }
        return result
    }

    func measureScripts(base: FormulaNode, sub: FormulaNode?, sup: FormulaNode?, size: CGFloat) -> Measured {
        if case .accent(let kind, _, _, let range) = base, kind == .overbrace || kind == .underbrace {
            return measureOverUnder(sup ?? .row([], range), base, sub, size)
        }
        return measureScriptsIfNeeded(base: measure(base, size: size), sub: sub, sup: sup, size: size)
    }

    func measureFraction(_ numerator: FormulaNode, _ denominator: FormulaNode,
                         _ fractionStyle: FormulaFractionStyle, _ hasRule: Bool,
                         _ size: CGFloat) -> Measured {
        let fullSize = fractionStyle == .display || fractionStyle == .continued
            || (style.mode == .display && fractionStyle != .text)
        let childSize = size * (fullSize ? 1 : 0.72)
        let top = child(numerator, size: childSize, mode: .inline)
        let bottom = child(denominator, size: childSize, mode: .inline)
        let gap = max(1, size * 0.14)
        let rule = hasRule ? max(0.6, size * 0.045) : 0
        let axis = size * 0.25
        let width = max(top.width, bottom.width) + size * 0.30
        let ascent = top.height + gap + rule / 2 + axis
        let descent = max(0, bottom.height + gap + rule / 2 - axis)
        var topNode = top.node
        topNode.frame.origin = CGPoint(x: (width - top.width) / 2, y: 0)
        var bottomNode = bottom.node
        bottomNode.frame.origin = CGPoint(x: (width - bottom.width) / 2, y: top.height + 2 * gap + rule)
        var children = [topNode, bottomNode]
        if hasRule {
            children.append(LayoutNode(kind: .line(rule),
                frame: CGRect(x: 0, y: ascent - axis, width: width, height: 0),
                ascent: 0, descent: 0, children: [], color: nil))
        }
        let fraction = group(width: width, ascent: ascent, descent: descent, children: children)
        return fractionStyle == .binomial ? surround(fraction, left: "(", right: ")", size: size) : fraction
    }

    func measureRadical(_ radicand: FormulaNode, _ index: FormulaNode?, _ size: CGFloat) -> Measured {
        let body = measure(radicand, size: size)
        let degree = index.map { child($0, size: size * 0.5, mode: .inline) }
        let rule = max(0.6, size * 0.045)
        let clearance = max(1, size * 0.14)
        let degreeInset = max(0, (degree?.width ?? 0) - size * 0.2)
        let rootWidth = size * 0.6
        let top = max(rule, (degree?.height ?? 0) - body.height * 0.45)
        let ascent = body.ascent + clearance + top
        let descent = body.descent
        let bodyX = degreeInset + rootWidth
        let width = bodyX + body.width + size * 0.1
        let path = CGMutablePath()
        let bottom = ascent + descent - rule
        path.move(to: CGPoint(x: degreeInset, y: top + body.height * 0.55))
        path.addLine(to: CGPoint(x: degreeInset + rootWidth * 0.2, y: top + body.height * 0.48))
        path.addLine(to: CGPoint(x: degreeInset + rootWidth * 0.4, y: bottom))
        path.addLine(to: CGPoint(x: degreeInset + rootWidth * 0.85, y: top))
        path.addLine(to: CGPoint(x: width, y: top))
        var bodyNode = body.node
        bodyNode.frame.origin = CGPoint(x: bodyX, y: top + clearance)
        var children = [bodyNode, LayoutNode(kind: .path(path, rule), frame: .zero,
                                            ascent: 0, descent: 0, children: [], color: nil)]
        if let degree {
            var node = degree.node
            node.frame.origin = CGPoint(x: 0, y: max(0, top + body.height * 0.45 - degree.height))
            children.append(node)
        }
        return group(width: width, ascent: ascent, descent: descent, children: children)
    }

    func measureDelimiter(_ left: String, _ body: FormulaNode, _ right: String,
                          _ sizing: CGFloat?, _ size: CGFloat) -> Measured {
        let content = measure(body, size: size)
        return surround(content, left: left, right: right, size: size, sizing: sizing)
    }

    func group(width: CGFloat, ascent: CGFloat, descent: CGFloat,
               children: [LayoutNode], mathClass: FormulaMathClass = .ordinary) -> Measured {
        Measured(width: width, ascent: ascent, descent: descent, leading: 0, mathClass: mathClass,
                 node: LayoutNode(kind: .none, frame: CGRect(x: 0, y: 0, width: width, height: ascent + descent),
                                  ascent: ascent, descent: descent, children: children, color: nil))
    }

    func scaled(_ content: Measured, x: CGFloat, y: CGFloat) -> Measured {
        let w = content.width * x, a = content.ascent * y, d = content.descent * y
        return Measured(width: w, ascent: a, descent: d, leading: 0, mathClass: content.mathClass,
            node: LayoutNode(kind: .transform(x, y), frame: CGRect(x: 0, y: 0, width: w, height: a + d),
                             ascent: a, descent: d, children: [content.node], color: nil))
    }

    func surround(_ content: Measured, left: String, right: String, size: CGFloat,
                  sizing: CGFloat? = nil) -> Measured {
        let axis = size * 0.25
        let h = sizing.map { size * $0 } ?? max(size, 2 * max(content.ascent - axis, content.descent + axis) + size * 0.1)
        func delimiter(_ text: String, _ cls: FormulaMathClass) -> Measured {
            guard text != ".", !text.isEmpty else { return emptyMeasure(size: 0) }
            var original = glyph(text, cls, .roman, size)
            // Stretch the visible outline, not the font's unused line leading.
            // Otherwise tall fraction/matrix bodies extend beyond parentheses.
            if case .glyph(let line, _) = original.node.kind {
                let ink = CTLineGetBoundsWithOptions(line, [.useGlyphPathBounds])
                if !ink.isNull, ink.height > 0 {
                    original.ascent = ink.height
                    original.descent = 0
                    original.node.ascent = ink.maxY
                    original.node.descent = -ink.minY
                    original.node.frame.size.height = ink.height
                }
            }
            return scaled(original, x: min(1.5, max(1, h / max(original.height, 1))), y: h / max(original.height, 1))
        }
        let l = delimiter(left, .open), r = delimiter(right, .close)
        let a = max(content.ascent, h / 2 + axis)
        let d = max(content.descent, h / 2 - axis)
        var ln = l.node, cn = content.node, rn = r.node
        ln.frame.origin = CGPoint(x: 0, y: a - axis - l.height / 2)
        cn.frame.origin = CGPoint(x: l.width, y: a - content.ascent)
        rn.frame.origin = CGPoint(x: l.width + content.width, y: a - axis - r.height / 2)
        return group(width: l.width + content.width + r.width, ascent: a, descent: d, children: [ln, cn, rn])
    }

    func emptyMeasure(size: CGFloat) -> Measured {
        group(width: 0, ascent: 0, descent: 0, children: [])
    }

    func measureLargeOperator(_ operation: String, _ policy: FormulaLimitsPolicy,
                              sub: FormulaNode?, sup: FormulaNode?, size: CGFloat) -> Measured {
        let symbols: [String: String] = [
            "sum": "∑", "prod": "∏", "coprod": "∐", "int": "∫", "iint": "∬", "iiint": "∭",
            "iiiint": "⨌", "oint": "∮", "oiint": "∯", "oiiint": "∰", "bigcup": "⋃", "bigcap": "⋂", "bigvee": "⋁", "bigwedge": "⋀",
            "bigoplus": "⨁", "bigotimes": "⨂", "bigodot": "⨀", "biguplus": "⨄", "bigsqcup": "⨆"
        ]
        let operatorSize = size * ((style.mode == .display && symbols[operation] != nil) ? 1.4 : 1)
        let base = glyph(symbols[operation] ?? operation, .largeOperator, .roman, operatorSize)
        let integral = ["int", "iint", "iiint", "iiiint", "oint", "oiint", "oiiint"].contains(operation)
        let limits = policy == .limits || (policy == .auto && style.mode == .display && !integral)
        guard limits, sub != nil || sup != nil else {
            return measureScriptsIfNeeded(base: base, sub: sub, sup: sup, size: size)
        }
        let top = sup.map { child($0, size: size * 0.7, mode: .inline) }
        let bottom = sub.map { child($0, size: size * 0.7, mode: .inline) }
        let gap = size * 0.12
        let topH = top.map { $0.height + gap } ?? 0
        let bottomH = bottom.map { $0.height + gap } ?? 0
        let a = base.ascent + topH, d = base.descent + bottomH
        let w = max(base.width, top?.width ?? 0, bottom?.width ?? 0)
        var bn = base.node
        bn.frame.origin = CGPoint(x: (w - base.width) / 2, y: topH)
        var children = [bn]
        if let top {
            var node = top.node
            node.frame.origin = CGPoint(x: (w - top.width) / 2, y: 0)
            children.append(node)
        }
        if let bottom {
            var node = bottom.node
            node.frame.origin = CGPoint(x: (w - bottom.width) / 2, y: topH + base.height + gap)
            children.append(node)
        }
        return group(width: w, ascent: a, descent: d, children: children, mathClass: .largeOperator)
    }

    func measureScriptsIfNeeded(base: Measured, sub: FormulaNode?, sup: FormulaNode?, size: CGFloat) -> Measured {
        guard sub != nil || sup != nil else { return base }
        let lower = sub.map { child($0, size: size * 0.7, mode: .inline) }
        let upper = sup.map { child($0, size: size * 0.7, mode: .inline) }
        var up = max(size * 0.42, base.ascent - size * 0.35)
        var down = max(size * 0.25, base.descent + size * 0.10)
        if let upper, let lower {
            let missingGap = max(0, size * 0.14 - (up + down - upper.descent - lower.ascent))
            up += missingGap / 2
            down += missingGap / 2
        }
        let a = max(base.ascent, upper.map { up + $0.ascent } ?? 0)
        let d = max(base.descent, lower.map { down + $0.descent } ?? 0)
        let scriptX = base.width + size * 0.04
        let width = scriptX + max(lower?.width ?? 0, upper?.width ?? 0)
        var bn = base.node
        bn.frame.origin = CGPoint(x: 0, y: a - base.ascent)
        var children = [bn]
        if let upper {
            var node = upper.node
            node.frame.origin = CGPoint(x: scriptX, y: a - up - upper.ascent)
            children.append(node)
        }
        if let lower {
            var node = lower.node
            node.frame.origin = CGPoint(x: scriptX, y: a + down - lower.ascent)
            children.append(node)
        }
        return group(width: width, ascent: a, descent: d, children: children, mathClass: base.mathClass)
    }

    func measureAccent(_ kind: FormulaAccentKind, _ body: FormulaNode, wide: Bool, size: CGFloat) -> Measured {
        let content = measure(body, size: size)
        let gap = size * 0.06
        let thickness = max(0.6, size * 0.045)
        let below = kind == .underline || kind == .underbrace
        let rule = [.overline, .underline, .bar].contains(kind)
        let arrows: [FormulaAccentKind: String] = [.vec: "→", .overrightarrow: "→", .overleftarrow: "←", .overleftrightarrow: "↔"]
        let marks: [FormulaAccentKind: String] = [.hat: "ˆ", .widehat: "ˆ", .tilde: "˜", .widetilde: "˜", .dot: "˙", .ddot: "¨", .breve: "˘", .check: "ˇ", .acute: "´", .grave: "ˋ", .overbrace: "⏞", .underbrace: "⏟"]
        var decoration: Measured
        if rule {
            decoration = group(width: content.width, ascent: thickness, descent: 0, children: [
                LayoutNode(kind: .line(thickness), frame: CGRect(x: 0, y: thickness / 2, width: content.width, height: 0),
                           ascent: 0, descent: 0, children: [], color: nil)
            ])
        } else {
            let raw = glyph(arrows[kind] ?? marks[kind] ?? "ˆ", .accent, .roman, size * 0.8)
            if case .glyph(let line, let inset) = raw.node.kind {
                let ink = CTLineGetBoundsWithOptions(line, [.useGlyphPathBounds])
                let inkH = max(thickness, ink.height)
                var node = raw.node
                node.ascent = ink.maxY
                node.descent = -ink.minY
                node.frame = CGRect(x: 0, y: 0, width: raw.width, height: inkH)
                node.kind = .glyph(line, inset)
                decoration = Measured(width: raw.width, ascent: inkH, descent: 0, leading: 0, mathClass: .accent, node: node)
            } else { decoration = raw }
            if wide || arrows[kind] != nil || kind == .overbrace || kind == .underbrace {
                decoration = scaled(decoration, x: max(1, content.width / max(1, decoration.width)), y: 1)
            }
        }
        let w = max(content.width, decoration.width)
        let extra = decoration.height + gap
        let a = content.ascent + (below ? 0 : extra)
        let d = content.descent + (below ? extra : 0)
        var cn = content.node, mark = decoration.node
        cn.frame.origin = CGPoint(x: (w - content.width) / 2, y: below ? 0 : extra)
        mark.frame.origin = CGPoint(x: (w - decoration.width) / 2, y: below ? content.height + gap : 0)
        return group(width: w, ascent: a, descent: d, children: [cn, mark])
    }

    func measureOverUnder(_ above: FormulaNode, _ base: FormulaNode, _ below: FormulaNode?,
                          _ size: CGFloat, measuredBase: Measured? = nil) -> Measured {
        let baseResult = measuredBase ?? measure(base, size: size)
        let aboveResult = child(above, size: size * 0.65, mode: .inline)
        let belowResult = below.map { child($0, size: size * 0.65, mode: .inline) }
        let gap = size * 0.12
        let hasAbove = aboveResult.width > 0 && aboveResult.height > 0
        let topHeight = hasAbove ? aboveResult.height + gap : 0
        let bottomHeight = belowResult.map { $0.height + gap } ?? 0
        let width = max(baseResult.width, max(hasAbove ? aboveResult.width : 0, belowResult?.width ?? 0))
        let ascent = topHeight + baseResult.ascent
        let descent = baseResult.descent + bottomHeight
        var baseNode = baseResult.node
        baseNode.frame.origin = CGPoint(x: (width - baseResult.width) * 0.5, y: topHeight)
        var children = [baseNode]
        if hasAbove {
            var node = aboveResult.node
            node.frame.origin = CGPoint(x: (width - aboveResult.width) * 0.5, y: 0)
            children.append(node)
        }
        if let belowResult {
            var node = belowResult.node
            node.frame.origin = CGPoint(x: (width - belowResult.width) * 0.5,
                                        y: topHeight + baseResult.height + gap)
            children.append(node)
        }
        return Measured(width: width, ascent: ascent, descent: descent, leading: 0, mathClass: baseResult.mathClass,
                        node: LayoutNode(kind: .none, frame: CGRect(x: 0, y: 0, width: width, height: ascent + descent),
                                         ascent: ascent, descent: descent, children: children, color: nil))
    }

    func measureMatrix(_ rows: [[FormulaNode]], _ environment: String, _ left: String?, _ right: String?,
                       _ size: CGFloat, _ spacing: [FormulaLength?] = []) -> Measured {
        // `#h0,2`: `\hline` row boundaries the parser carried in the environment string.
        let ruleParts = environment.components(separatedBy: "#h")
        let horizontalRules = Set((ruleParts.count > 1 ? ruleParts[1] : "").split(separator: ",").compactMap { Int($0) })
        let env = ruleParts[0].split(separator: ":", maxSplits: 1).map(String.init)
        let name = env[0]
        let columnSpec = env.count > 1 ? Array(env[1]) : []
        let spec = columnSpec.filter { $0 != "|" }
        var rules: [Int: Int] = [:], column = 0
        for token in columnSpec {
            if token == "|" { rules[column, default: 0] += 1 } else { column += 1 }
        }
        let isSmall = name == "smallmatrix" || name == "subarray" || name == "substack"
        let factor: CGFloat = isSmall ? 0.7 : 1
        let grid = rows.map { row in row.map { child($0, size: size * factor, mode: .inline) } }
        let cols = grid.map(\.count).max() ?? 0
        var widths = [CGFloat](repeating: 0, count: cols)
        for row in grid { for (i, cell) in row.enumerated() { widths[i] = max(widths[i], cell.width) } }
        let align = ["aligned", "align", "align*", "alignedat", "eqalign", "eqaligned", "split"].contains(name)
        func gap(after i: Int) -> CGFloat {
            (align && i % 2 == 0 ? size * 0.12 : size * (isSmall ? 0.3 : 0.6)) + CGFloat(rules[i + 1] ?? 0) * size * 0.12
        }
        let leftPadding = rules[0] == nil ? 0 : size * 0.3 + CGFloat(rules[0]!) * size * 0.12
        let rightPadding = rules[cols] == nil ? 0 : size * 0.3 + CGFloat(rules[cols]!) * size * 0.12
        let rowGap = size * (isSmall ? 0.15 : 0.25)
        let metrics = grid.map { row in (row.map(\.ascent).max() ?? 0, row.map(\.descent).max() ?? 0) }
        let bodyW = leftPadding + rightPadding + widths.reduce(0, +) + (0..<max(0, cols - 1)).reduce(CGFloat(0)) { $0 + gap(after: $1) }
        let gaps: [CGFloat] = (0..<max(0, rows.count - 1)).map { index in
            let extra = index < spacing.count ? spacing[index]?.points(fontSize: size * factor) ?? 0 : 0
            // Negative skips may reduce the baseline distance without reversing rows.
            return max(-min(metrics[index].1, metrics[index + 1].0), rowGap + extra + (horizontalRules.contains(index + 1) ? size * 0.15 : 0))
        }
        let topPad = horizontalRules.contains(0) ? size * 0.2 : 0
        let bottomPad = horizontalRules.contains(rows.count) ? size * 0.2 : 0
        let h = metrics.reduce(CGFloat(0)) { $0 + $1.0 + $1.1 } + gaps.reduce(0, +) + topPad + bottomPad
        let a = h / 2 + size * 0.25, d = max(0, h / 2 - size * 0.25)
        var children: [LayoutNode] = []
        var y: CGFloat = topPad
        let ruleWidth = max(0.6, size * 0.04)
        var ruleLines: [CGFloat] = horizontalRules.contains(0) ? [ruleWidth / 2] : []
        for (r, row) in grid.enumerated() {
            var x: CGFloat = leftPadding
            for (c, item) in row.enumerated() {
                let alignment: Character = c < spec.count ? spec[c] : name == "cases" ? "l" : align ? (c % 2 == 0 ? "r" : "l") : "c"
                let offset = alignment == "l" ? 0 : alignment == "r" ? widths[c] - item.width : (widths[c] - item.width) / 2
                var node = item.node
                node.frame.origin = CGPoint(x: x + offset, y: y + metrics[r].0 - item.ascent)
                children.append(node)
                x += widths[c] + gap(after: c)
            }
            let bottom = y + metrics[r].0 + metrics[r].1
            if horizontalRules.contains(r + 1) { ruleLines.append(r + 1 == grid.count ? h - ruleWidth / 2 : bottom + (r < gaps.count ? gaps[r] / 2 : 0)) }
            y = bottom + (r < gaps.count ? gaps[r] : 0)
        }
        for lineY in ruleLines {
            let path = CGMutablePath()
            path.move(to: CGPoint(x: 0, y: lineY)); path.addLine(to: CGPoint(x: bodyW, y: lineY))
            children.append(LayoutNode(kind: .path(path, ruleWidth),
                frame: CGRect(x: 0, y: 0, width: bodyW, height: h), ascent: a, descent: d, children: [], color: nil))
        }
        for (boundary, count) in rules where boundary <= cols {
            let center: CGFloat
            if boundary == 0 { center = leftPadding / 2 }
            else if boundary == cols { center = bodyW - rightPadding / 2 }
            else {
                center = leftPadding + widths.prefix(boundary).reduce(0, +)
                    + (0..<max(0, boundary - 1)).reduce(CGFloat(0)) { $0 + gap(after: $1) } + gap(after: boundary - 1) / 2
            }
            for rule in 0..<count {
                let x = center + (CGFloat(rule) - CGFloat(count - 1) / 2) * size * 0.12
                let path = CGMutablePath()
                path.move(to: CGPoint(x: x, y: 0)); path.addLine(to: CGPoint(x: x, y: h))
                children.append(LayoutNode(kind: .path(path, max(0.6, size * 0.04)),
                    frame: CGRect(x: 0, y: 0, width: bodyW, height: h), ascent: a, descent: d, children: [], color: nil))
            }
        }
        let body = group(width: bodyW, ascent: a, descent: d, children: children)
        return left != nil || right != nil ? surround(body, left: left ?? ".", right: right ?? ".", size: size) : body
    }

    func measureAligned(_ rows: [[FormulaNode]], _ environment: String, _ size: CGFloat) -> Measured {
        measureMatrix(rows, environment, nil, nil, size)
    }

    func measureScoped(_ node: FormulaNode, _ fontStyle: FormulaFontStyle, _ size: CGFloat) -> Measured {
        let context = LayoutContext(style: style, inheritedFont: fontStyle)
        let result = context.measure(node, size: size)
        missingGlyph = missingGlyph || context.missingGlyph
        return result
    }

}

public struct FormulaPainter: Sendable {
    public init() {}

    public static func render(layout: FormulaLayout, color: FormulaColor = .black,
                              scale: CGFloat = 1) throws -> CGImage {
        try Self().render(layout: layout, color: color, scale: scale)
    }

    public func render(layout: FormulaLayout, color: FormulaColor, scale: CGFloat = 1) throws -> CGImage {
        guard scale.isFinite, scale > 0, scale <= 8,
              layout.size.width.isFinite, layout.size.height.isFinite,
              layout.size.width > 0, layout.size.height > 0 else {
            throw FormulaError.invalidSize
        }
        let pixelWidth = ceil(layout.size.width * scale)
        let pixelHeight = ceil(layout.size.height * scale)
        guard pixelWidth <= 32768, pixelHeight <= 32768,
              pixelWidth * pixelHeight <= 40_000_000 else {
            throw FormulaError.budgetExceeded("Formula exceeds raster pixel budget", .init(0, layout.source.utf16.count))
        }
        let width = max(1, Int(pixelWidth))
        let height = max(1, Int(ceil(layout.size.height * scale)))
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { throw FormulaError.invalidSize }
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        draw(layout.root, in: context, canvasHeight: layout.size.height,
             color: color, offset: .zero)
        guard let image = context.makeImage() else { throw FormulaError.invalidSize }
        return image
    }

    private func draw(_ node: LayoutNode, in context: CGContext, canvasHeight: CGFloat,
                      color: FormulaColor, offset: CGPoint) {
        let origin = CGPoint(x: offset.x + node.frame.origin.x, y: offset.y + node.frame.origin.y)
        let effectiveColor = node.color ?? color
        switch node.kind {
        case .glyph(let line, let inset):
            context.saveGState()
            context.setFillColor(effectiveColor.cgColor)
            context.textMatrix = .identity
            context.textPosition = CGPoint(x: origin.x + inset, y: canvasHeight - origin.y - node.ascent)
            CTLineDraw(line, context)
            context.restoreGState()
        case .transform(let xScale, let yScale):
            context.saveGState()
            context.translateBy(x: origin.x, y: canvasHeight - origin.y)
            context.scaleBy(x: xScale, y: yScale)
            for child in node.children { draw(child, in: context, canvasHeight: 0, color: effectiveColor, offset: .zero) }
            context.restoreGState()
            return
        case .path(let path, let lineWidth):
            context.saveGState()
            context.translateBy(x: origin.x, y: canvasHeight - origin.y)
            context.scaleBy(x: 1, y: -1)
            context.setStrokeColor(effectiveColor.cgColor)
            context.setLineWidth(lineWidth)
            context.setLineJoin(.round)
            context.addPath(path)
            context.strokePath()
            context.restoreGState()
        case .line(let lineWidth):
            context.saveGState()
            context.setStrokeColor(effectiveColor.cgColor)
            context.setLineWidth(lineWidth)
            let y = canvasHeight - origin.y
            context.move(to: CGPoint(x: origin.x, y: y))
            context.addLine(to: CGPoint(x: origin.x + node.frame.width, y: y))
            context.strokePath()
            context.restoreGState()
        case .border(let lineWidth):
            context.saveGState()
            context.setStrokeColor(effectiveColor.cgColor)
            context.setLineWidth(lineWidth)
            let rect = CGRect(
                x: origin.x + lineWidth * 0.5,
                y: canvasHeight - origin.y - node.frame.height + lineWidth * 0.5,
                width: max(0, node.frame.width - lineWidth),
                height: max(0, node.frame.height - lineWidth)
            )
            context.stroke(rect)
            context.restoreGState()
        case .none:
            break
        }
        for child in node.children {
            draw(child, in: context, canvasHeight: canvasHeight,
                 color: effectiveColor, offset: origin)
        }
    }
}

private extension FormulaColor {
    var cgColor: CGColor {
        CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                components: [red, green, blue, alpha])!
    }
}

/// Stroked arrow shapes in a box whose y axis points down (the painter flips it). Heads are open chevrons,
/// harpoons keep one barb; "up" is towards the top of the box.
enum FormulaArrowPath {
    static func make(_ kind: FormulaArrowKind, width: CGFloat, height: CGFloat, size: CGFloat, inset: CGFloat) -> CGPath {
        let path = CGMutablePath()
        let start = inset, end = width - inset, center = height / 2
        let head = size * 0.25, barb = size * 0.16
        enum Barbs { case both, up, down }
        func shaft(_ from: CGFloat, _ to: CGFloat, _ y: CGFloat) {
            path.move(to: CGPoint(x: from, y: y)); path.addLine(to: CGPoint(x: to, y: y))
        }
        /// `pointsRight` decides which way the chevron opens; `spread` widens it for double shafts.
        func tip(_ x: CGFloat, _ y: CGFloat, pointsRight: Bool, _ barbs: Barbs = .both, spread: CGFloat = 1) {
            let back = pointsRight ? x - head * spread : x + head * spread
            if barbs != .down { path.move(to: CGPoint(x: back, y: y - barb * spread)); path.addLine(to: CGPoint(x: x, y: y)) }
            else { path.move(to: CGPoint(x: x, y: y)) }
            if barbs != .up { path.addLine(to: CGPoint(x: back, y: y + barb * spread)) }
        }
        func double(_ y: CGFloat, left: Bool, right: Bool) {
            let gap = size * 0.075, cut = size * 0.12
            for offset in [-gap, gap] {
                shaft(left ? start + cut : start, right ? end - cut : end, y + offset)
            }
            if right { tip(end, y, pointsRight: true, spread: 1.25) }
            if left { tip(start, y, pointsRight: false, spread: 1.25) }
        }
        // Stacked arrows: the upper one points right with its barb up, the lower one left with its barb down (⇌).
        let upper = center - size * 0.12, lower = center + size * 0.12
        let shortStart = start + (end - start) * 0.22, shortEnd = end - (end - start) * 0.22
        switch kind {
        case .right: shaft(start, end, center); tip(end, center, pointsRight: true)
        case .left: shaft(start, end, center); tip(start, center, pointsRight: false)
        case .leftRight: shaft(start, end, center); tip(end, center, pointsRight: true); tip(start, center, pointsRight: false)
        case .doubleRight: double(center, left: false, right: true)
        case .doubleLeft: double(center, left: true, right: false)
        case .doubleLeftRight: double(center, left: true, right: true)
        case .equals: double(center, left: false, right: false)
        case .rightOverLeft:
            shaft(start, end, upper); tip(end, upper, pointsRight: true)
            shaft(start, end, lower); tip(start, lower, pointsRight: false)
        case .leftOverRight:
            shaft(start, end, upper); tip(start, upper, pointsRight: false)
            shaft(start, end, lower); tip(end, lower, pointsRight: true)
        case .equilibrium, .equilibriumRight, .equilibriumLeft:
            let topFrom = kind == .equilibriumLeft ? shortStart : start, topTo = kind == .equilibriumLeft ? shortEnd : end
            let bottomFrom = kind == .equilibriumRight ? shortStart : start, bottomTo = kind == .equilibriumRight ? shortEnd : end
            shaft(topFrom, topTo, upper); tip(topTo, upper, pointsRight: true, .up)
            shaft(bottomFrom, bottomTo, lower); tip(bottomFrom, lower, pointsRight: false, .down)
        case .reverseEquilibrium:
            shaft(start, end, upper); tip(start, upper, pointsRight: false, .up)
            shaft(start, end, lower); tip(end, lower, pointsRight: true, .down)
        case .mapsTo:
            shaft(start, end, center); tip(end, center, pointsRight: true)
            path.move(to: CGPoint(x: start, y: center - barb)); path.addLine(to: CGPoint(x: start, y: center + barb))
        case .hookRight, .hookLeft:
            let radius = size * 0.11, right = kind == .hookRight
            let tail = right ? start + radius : end - radius
            shaft(tail, right ? end : start, center); tip(right ? end : start, center, pointsRight: right)
            path.move(to: CGPoint(x: tail, y: center))
            path.addArc(center: CGPoint(x: tail, y: center - radius), radius: radius,
                        startAngle: .pi / 2, endAngle: right ? .pi * 1.5 : -.pi / 2, clockwise: !right)
        case .twoHeadRight:
            shaft(start, end, center); tip(end, center, pointsRight: true); tip(end - head * 0.6, center, pointsRight: true)
        case .twoHeadLeft:
            shaft(start, end, center); tip(start, center, pointsRight: false); tip(start + head * 0.6, center, pointsRight: false)
        case .harpoonRightUp: shaft(start, end, center); tip(end, center, pointsRight: true, .up)
        case .harpoonRightDown: shaft(start, end, center); tip(end, center, pointsRight: true, .down)
        case .harpoonLeftUp: shaft(start, end, center); tip(start, center, pointsRight: false, .up)
        case .harpoonLeftDown: shaft(start, end, center); tip(start, center, pointsRight: false, .down)
        }
        return path
    }
}

