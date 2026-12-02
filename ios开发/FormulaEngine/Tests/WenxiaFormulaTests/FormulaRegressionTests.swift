import XCTest
import CoreGraphics
import CoreText
@testable import WenxiaFormula

final class FormulaRegressionTests: XCTestCase {
    func document(_ source: String, mode: FormulaMode = .display) throws -> FormulaDocument {
        try FormulaCompiler.compile(source: source, mode: mode)
    }
    func layout(_ source: String, mode: FormulaMode = .display, size: CGFloat = 24) throws -> FormulaLayout {
        try FormulaTypesetter.layout(document: document(source, mode: mode), style: .init(fontSize: size, mode: mode))
    }
    func pixels(_ source: String, color: FormulaColor = .black) throws -> (CGImage, [UInt8]) {
        let image = try FormulaPainter.render(layout: layout(source), color: color, scale: 2)
        return (image, Array(try XCTUnwrap(image.dataProvider?.data) as Data))
    }
    func texts(_ node: FormulaNode) -> String {
        switch node {
        case .row(let nodes, _): return nodes.map(texts).joined()
        case .glyph(let s, _, _, _), .number(let s, _), .text(let s, _, _): return s
        default: return ""
        }
    }

    func testDarkThemeUsesWhiteTextAndNoBackground() throws {
        let (image, bytes) = try pixels(#"\boxed{W_{\text{电}}=-\frac{3kq^2}{a}}"#, color: .init(red: 1, green: 1, blue: 1))
        var ink = 0, transparent = 0
        for i in stride(from: 0, to: bytes.count, by: 4) {
            if bytes[i+3] == 0 { transparent += 1 }
            if bytes[i+3] > 200 {
                ink += 1
                XCTAssertGreaterThan(bytes[i], 195)
                XCTAssertGreaterThan(bytes[i+1], 195)
                XCTAssertGreaterThan(bytes[i+2], 195)
            }
        }
        XCTAssertGreaterThan(ink, 100)
        XCTAssertGreaterThan(transparent, image.width * image.height / 2)
    }
    func testNestedColorScopeReachesGlyphs() throws {
        let (_, bytes) = try pixels(#"\color{red}{\boxed{\frac{x}{y}}}"#)
        var ink = 0
        for i in stride(from: 0, to: bytes.count, by: 4) where bytes[i+3] > 240 {
            ink += 1
            XCTAssertGreaterThan(bytes[i], 230)
            XCTAssertLessThan(bytes[i+1], 5)
            XCTAssertLessThan(bytes[i+2], 5)
        }
        XCTAssertGreaterThan(ink, 50)
    }
    func testBinomialDelimitersAndLimitsAffectLayout() throws {
        let binomial = try layout(#"\binom{n}{k}"#)
        let atop = try layout(#"{n\atop k}"#)
        XCTAssertGreaterThan(binomial.size.width, atop.size.width + 5)
        let inlineSum = try layout(#"\sum_0^n"#, mode: .inline)
        let displaySum = try layout(#"\sum_0^n"#)
        let noLimits = try layout(#"\sum\nolimits_0^n"#)
        XCTAssertGreaterThan(displaySum.size.height, inlineSum.size.height)
        XCTAssertGreaterThan(displaySum.size.height, noLimits.size.height)
        XCTAssertGreaterThan(try layout(#"\int\limits_0^1"#, mode: .inline).size.height,
                             try layout(#"\int\nolimits_0^1"#, mode: .inline).size.height)
    }
    func testRenderedInkDoesNotTouchImageEdges() throws {
        for source in [#"x^{longlonglong}_{\frac{a}{b}}"#, #"\int\limits_0^1"#,
                       #"\binom{n}{k}"#, #"\sqrt[3]{\frac{a}{b}}"#,
                       #"\begin{pmatrix}a&b\\c&\frac{d}{e}\end{pmatrix}"#,
                       #"\underline{x}+\widehat{ABC}+\overleftarrow{CD}"#] {
            let (image, data) = try pixels(source)
            for x in 0..<image.width {
                XCTAssertEqual(data[x*4+3], 0, source)
                XCTAssertEqual(data[(image.height-1)*image.bytesPerRow+x*4+3], 0, source)
            }
            for y in 0..<image.height {
                XCTAssertEqual(data[y*image.bytesPerRow+3], 0, source)
                XCTAssertEqual(data[y*image.bytesPerRow+(image.width-1)*4+3], 0, source)
            }
        }
    }
    func testPhantomProducesNoInkButPreservesSize() throws {
        let (image, data) = try pixels(#"\phantom{\frac{x}{y}}"#)
        XCTAssertGreaterThan(image.width, 8)
        XCTAssertGreaterThan(image.height, 8)
        XCTAssertFalse(stride(from: 3, to: data.count, by: 4).contains { data[$0] > 0 })
    }
    func testEscapedTextAndUnicodeArePreserved() throws {
        let doc = try document(#"\text{中文  50\% \{电\} é}"#)
        XCTAssertEqual(doc.children.map(texts).joined(), "中文  50% {电} é")
        let tokens = FormulaTokenizer().tokenize(#"\alpha中文"#)
        XCTAssertEqual(tokens.first?.kind, .command("alpha"))
        XCTAssertEqual(tokens.first?.range, .init(0, 6))
        _ = try document(#"\{x\}+50\%+\eta+\zeta+\kappa+\varrho"#)
    }
    func testInvalidMandatoryArgumentsAndBudgetsFail() throws {
        for source in [#"\begin{matrix}\frac&x\end{matrix}"#, #"\frac{x}\right)"#,
                       #"\left\unsupported x\right)"#, #"x_"#, #"x^2^3"#,
                       #"\text{\unsupported}"#, String(repeating: #"\rm "#, count: 1000) + "x",
                       String(repeating: "{", count: 200) + "x" + String(repeating: "}", count: 200)] {
            XCTAssertThrowsError(try document(source), source.prefix(100).description)
        }
    }
    func testCommonCommandsAndFontAlphabets() throws {
        XCTAssertEqual(mathAlphabet("RZCN", style: .blackboard), "ℝℤℂℕ")
        XCTAssertNotEqual(mathAlphabet("ABCg", style: .fraktur), "ABCg")
        for source in [#"\mathbb{R}+\mathcal{ABC}+\mathfrak{g}"#,
                       #"\mathbf{\frac{x}{y}}+\mathtt{abc}+\mathsf{abc}"#,
                       #"\begin{subarray}{l}a\\b\end{subarray}"#,
                       #"\begin{eqalign}a&=b\\c&=d\end{eqalign}"#,
                       #"\bigcup_{i=1}^n A_i+\hbar+\ell+\nabla"#] { _ = try layout(source) }
    }
    func testSubstackRowsAndArrayAlignmentStayDistinct() throws {
        let d = try document(#"\substack{abc\\de}"#)
        guard case .aligned(let rows, _, _, _) = d.children.first else { return XCTFail() }
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows.map(\.count), [1, 1])
        let array = try document(#"\begin{array}{rl}a&b\\c&d\end{array}"#)
        guard case .matrix(_, let env, _, _, _, _) = array.children.first else { return XCTFail() }
        XCTAssertEqual(env, "array:rl")
    }
    func testRasterBudgetAccountsForScaleBeforeAllocation() throws {
        let l = try layout(String(repeating: "W", count: 100), size: 100)
        XCTAssertThrowsError(try FormulaPainter.render(layout: l, scale: 8))
    }

    func testStructuredRelationsAndUnarySignsHaveCorrectSpacing() throws {
        let normal = try layout("a=b")
        XCTAssertEqual(try layout(#"a{=}b"#).size.width, normal.size.width, accuracy: 0.01)
        XCTAssertEqual(try layout(#"a\color{black}{=}b"#).size.width, normal.size.width, accuracy: 0.01)
        let negative = try layout("-x")
        let separate = try layout("-").size.width + layout("x").size.width - 2 * 24 * 0.08
        XCTAssertEqual(negative.size.width, separate, accuracy: 0.01)
        let function = try layout(#"\sin x"#)
        let plain = try layout(#"\mathrm{sin}x"#)
        XCTAssertGreaterThan(function.size.width, plain.size.width + 2)
        let relation = try layout(#"a\overset{!}{=}b"#)
        XCTAssertGreaterThanOrEqual(relation.size.width, normal.size.width - 0.01)
    }

    func testNegativeSpacingDoesNotClipLeadingInk() throws {
        let (image, data) = try pixels(#"\!\!x\!"#)
        XCTAssertTrue(stride(from: 3, to: data.count, by: 4).contains { data[$0] > 0 })
        for y in 0..<image.height {
            XCTAssertEqual(data[y * image.bytesPerRow + 3], 0)
            XCTAssertEqual(data[y * image.bytesPerRow + (image.width - 1) * 4 + 3], 0)
        }
    }

    func testDirectASTCannotBypassDepthAndDiagnosticChecks() throws {
        let range = FormulaSourceRange(0, 1)
        var nested = FormulaNode.number("1", range)
        for _ in 0..<160 { nested = .row([nested], range) }
        let doc = FormulaDocument(source: "1", mode: .display, children: [nested])
        XCTAssertThrowsError(try FormulaTypesetter.layout(document: doc, style: .init()))
        let unknown = FormulaDocument(source: "?", mode: .display, children: [.unknownCommand("bad", [], range)])
        XCTAssertThrowsError(try FormulaTypesetter.layout(document: unknown, style: .init()))
    }

    func testStretchyParenthesesEncloseFractionInk() throws {
        let (_, data) = try pixels(#"\left(\frac{a}{b}\right)"#)
        XCTAssertTrue(data.contains { $0 > 0 })
        let l = try layout(#"\left(\frac{a}{b}\right)"#)
        let pair = l.root.children[0].children[0]
        XCTAssertEqual(pair.children.count, 3)
        let left = pair.children[0], body = pair.children[1], right = pair.children[2]
        XCTAssertLessThanOrEqual(left.frame.minY, body.frame.minY)
        XCTAssertGreaterThanOrEqual(left.frame.maxY, body.frame.maxY)
        XCTAssertEqual(left.frame.height, right.frame.height, accuracy: 0.01)
    }

    func testBracesKeepAnnotationsAboveAndBelow() throws {
        let body = try layout(#"\overbrace{a+b+c}"#)
        let above = try layout(#"\overbrace{a+b+c}^{n\text{ terms}}"#)
        let under = try layout(#"\underbrace{a+b+c}_{n\text{ terms}}"#)
        XCTAssertGreaterThan(above.ascent, body.ascent + 5)
        XCTAssertGreaterThan(under.descent, body.descent + 5)
        XCTAssertLessThan(above.size.width, body.size.width * 1.6)
    }
}
