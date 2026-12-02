import XCTest
import CoreGraphics
@testable import WenxiaFormula

final class FormulaSeptember12Tests: XCTestCase {
    private func document(_ source: String) throws -> FormulaDocument {
        try FormulaCompiler.compile(source: source, mode: .display)
    }
    private func layout(_ source: String) throws -> FormulaLayout {
        try FormulaTypesetter.layout(document: document(source), style: .init(fontSize: 20, mode: .display))
    }

    func testCompleteGreekAlphabetAndScriptFont() throws {
        let greek = #"\alpha\beta\gamma\delta\epsilon\zeta\eta\theta\iota\kappa\lambda\mu\nu\xi\pi\rho\sigma\tau\upsilon\phi\chi\psi\omega"#
        XCTAssertEqual(try document(greek).children.count, 23)
        guard case .glyph("ι", .ordinary, _, _) = try document(#"\iota"#).children.first else { return XCTFail("iota missing") }
        guard case .fontScope(.calligraphic, _, _) = try document(#"\mathscr{H}"#).children.first else { return XCTFail("script font missing") }
        _ = try FormulaPainter.render(layout: layout(greek + #"\mathscr{H}"#), scale: 3)
    }

    func testArrayRulesPreserveColumnsAndInk() throws {
        let plain = try layout(#"\begin{array}{cc}1&2\\3&4\end{array}"#)
        let source = #"\begin{array}{|c||c|}1&2\\3&4\end{array}"#
        guard case .matrix(let rows, "array:|c||c|", _, _, _, _) = try document(source).children.first else { return XCTFail("array spec lost") }
        XCTAssertEqual(rows.map(\.count), [2, 2])
        let ruled = try layout(source)
        XCTAssertGreaterThan(ruled.size.width, plain.size.width)
        var paths = 0
        func visit(_ node: LayoutNode) {
            if case .path = node.kind { paths += 1 }
            node.children.forEach(visit)
        }
        visit(ruled.root)
        XCTAssertEqual(paths, 4)
        _ = try FormulaPainter.render(layout: ruled, scale: 3)
    }

    func testLabeledArrowsKeepBothLabelsAndStretch() throws {
        let source = #"\xleftarrow[n\to\infty]{\text{long label}}"#
        guard case .labeledArrow(.left, _, .some, let range) = try document(source).children.first else { return XCTFail("arrow labels lost") }
        XCTAssertEqual(range, .init(0, source.utf16.count))
        let short = try layout(#"\xrightarrow{f}"#)
        let long = try layout(source)
        XCTAssertGreaterThan(long.size.width, short.size.width)
        XCTAssertGreaterThan(long.size.height, short.size.height)
        let image = try FormulaPainter.render(layout: long, scale: 3)
        XCTAssertGreaterThan(image.width, 50)
        XCTAssertThrowsError(try document(#"\xrightarrow[bad{f}"#))
        XCTAssertThrowsError(try document(#"\xrightarrow"#))
    }

    func testMixedColorsAreActualRGBAndRejectInvalidMix() throws {
        guard case .colorScope(let color, _, _) = try document(#"\textcolor{green!60!black}{E}"#).children.first else { return XCTFail("color missing") }
        XCTAssertEqual(color.red, 0, accuracy: 0.001)
        XCTAssertEqual(color.green, 0.6, accuracy: 0.001)
        XCTAssertEqual(color.blue, 0, accuracy: 0.001)
        for value in ["green!101!black", "green!-1", "green!nan", "red!!blue", "red!20!missing", "red!20!"] {
            XCTAssertThrowsError(try document("\\textcolor{\(value)}{x}"), value)
        }
        _ = try layout(#"\color{blue}x+\textcolor{red!50}{y}"#)
    }

    func testChemistryCountsCoefficientsAndArrow() throws {
        guard case .row(let nodes, _) = try document(#"\ce{2H2 + O2 -> 2H2O}"#).children.first else { return XCTFail("chemistry missing") }
        let counts = nodes.filter { if case .scripts(_, .some, nil, _) = $0 { return true }; return false }
        XCTAssertEqual(counts.count, 3)
        XCTAssertEqual(nodes.filter { if case .number("2", _) = $0 { return true }; return false }.count, 2)
        XCTAssertTrue(nodes.contains { if case .glyph("→", .relation, .roman, _) = $0 { return true }; return false })
        for source in [#"\ce{2H2 + O2 -> 2H2O}"#, #"\ce{Ca(OH)2 + 2HCl -> CaCl2 + 2H2O}"#,
                       #"\ce{Na+ + Cl- -> NaCl(aq)}"#] { _ = try FormulaPainter.render(layout: layout(source), scale: 3) }
        for source in [#"\ce{H2 ->}"#, #"\ce{H(OH}"#, #"\ce{H2 @ O2}"#, #"\ce{-> H2}"#] {
            XCTAssertThrowsError(try document(source), source)
        }
    }

    func testLeadingChargeAndIsotopeHaveEmptyBase() throws {
        for source in [#"^{14}_{6}\mathrm{C}"#, #"\mathrm{Fe}^{3+}"#, #"{^-}\!\mathrm{Cl}"#] {
            _ = try FormulaPainter.render(layout: layout(source), scale: 3)
        }
        guard case .scripts(.row(let empty, _), .some, .some, _) = try document(#"^{14}_{6}C"#).children.first else { return XCTFail("leading scripts lost") }
        XCTAssertTrue(empty.isEmpty)
    }

    func testInlineBreaksOnlyAtTopLevelCommas() throws {
        func inline(_ source: String) throws -> FormulaLayout {
            try FormulaTypesetter.layout(document: FormulaCompiler.compile(source: source, mode: .inline), style: .init())
        }
        XCTAssertEqual(try inline(#"\alpha,\beta,\gamma"#).lineBreakOffsets.count, 2)
        for source in [#"f(x,y)"#, #"\frac{x,y}{z}"#, #"\left(x,y\right)"#, #"{x,y}"#] {
            XCTAssertTrue(try inline(source).lineBreakOffsets.isEmpty, source)
        }
        XCTAssertTrue(try layout(#"a,b,c"#).lineBreakOffsets.isEmpty)
    }

    func testHookArrowUsesMonochromeGlyphs() throws {
        let image = try FormulaPainter.render(layout: layout(#"\hookrightarrow"#), color: .init(red: 1, green: 1, blue: 1), scale: 3)
        let bytes = [UInt8](image.dataProvider!.data! as Data)
        var ink = 0
        for i in stride(from: 0, to: bytes.count, by: 4) where bytes[i+3] > 32 {
            ink += 1
            XCTAssertLessThanOrEqual(abs(Int(bytes[i]) - Int(bytes[i+1])), 1)
            XCTAssertLessThanOrEqual(abs(Int(bytes[i]) - Int(bytes[i+2])), 1)
        }
        XCTAssertGreaterThan(ink, 20)
    }
}
