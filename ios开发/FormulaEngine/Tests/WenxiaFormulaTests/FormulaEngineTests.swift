import XCTest
import CoreGraphics
@testable import WenxiaFormula

final class FormulaEngineTests: XCTestCase {
    func testTokenizerPreservesUnicodeAndRanges() {
        let t = FormulaTokenizer().tokenize(#"W_{\text{电}}=\frac{α}{中文}"#)
        XCTAssertTrue(t.contains { if case .command("text") = $0.kind { return true }; return false })
        XCTAssertTrue(t.contains { $0.range.length > 0 })
    }
    func compile(_ s: String, _ mode: FormulaMode = .inline) throws -> FormulaDocument { try FormulaCompiler.compile(source: s, mode: mode) }
    func testCoreStructuresCompile() throws {
        for s in [#"x^2_0+\frac{a}{b}"#, #"\dfrac{1}{\sqrt[n]{x}}"#, #"\boxed{\overset{!}{x}}"#, #"\begin{pmatrix}a&b\\c&d\end{pmatrix}"#, #"\begin{cases}x&x>0\\-x&x≤0\end{cases}"#, #"\operatorname{arg\,min}_{x} f(x)"#, #"\color{red}{中文}+\bra{ψ}\ket{φ}"#] {
            print("COMPILING", s)
            let d = try compile(s, .display)
            XCTAssertFalse(d.children.isEmpty, s)
        }
    }
    func testUnknownCommandHasSourceRangeAndFails() {
        XCTAssertThrowsError(try compile(#"x+\doesnotexist{y}"#)) { error in
            guard case FormulaError.diagnostics(let d) = error else { return XCTFail("wrong error") }
            XCTAssertTrue(d.contains { $0.message.contains("Unknown command") && $0.range.length > 0 })
        }
    }
    func testBoxIsTransparentSemanticNode() throws {
        let d = try compile(#"\boxed{x}"#)
        guard case .box(_, let border, let background, _) = d.children.first else { return XCTFail() }
        XCTAssertTrue(border); XCTAssertFalse(background)
    }
    func testLayoutAndTransparentRender() throws {
        let d = try compile(#"\sqrt{x^2}+\sum_{i=0}^{n} i"#, .display)
        let l = try FormulaTypesetter.layout(document: d, style: .init(fontSize: 22, mode: .display))
        XCTAssertGreaterThan(l.size.width, 0); XCTAssertGreaterThan(l.ascent, 0); XCTAssertGreaterThan(l.descent, 0)
        let image = try FormulaPainter.render(layout: l, color: .init(red: 0.1, green: 0.2, blue: 0.3), scale: 1)
        XCTAssertEqual(image.width, Int(ceil(l.size.width))); XCTAssertEqual(image.height, Int(ceil(l.size.height)))
        XCTAssertEqual(image.alphaInfo, .premultipliedLast)
        let data = try XCTUnwrap(image.dataProvider?.data as Data?)
        let bytes = [UInt8](data)
        XCTAssertTrue(bytes.contains(0), "transparent renderer must leave untouched pixels transparent")
        XCTAssertTrue(bytes.enumerated().contains { index, value in index % 4 == 3 && value > 0 })
    }

    func testEnvironmentScriptsAndSubstackStayStructured() throws {
        let matrix = try compile(#"\begin{pmatrix}x_1^2&y\\a_b&c^d\end{pmatrix}"#)
        XCTAssertTrue(matrix.diagnostics.isEmpty)
        let substack = try compile(#"\sum_{\substack{i=1\\j=2}}^n x_{ij}"#)
        XCTAssertTrue(substack.diagnostics.isEmpty)
        func containsScripts(_ node: FormulaNode) -> Bool {
            switch node {
            case .scripts: return true
            case .row(let nodes, _): return nodes.contains(where: containsScripts)
            case .matrix(let rows, _, _, _, _, _): return rows.flatMap { $0 }.contains(where: containsScripts)
            case .aligned(let rows, _, _, _): return rows.flatMap { $0 }.contains(where: containsScripts)
            case .largeOperator(_, _, let sub, let sup, _): return sub.map(containsScripts) ?? false || sup.map(containsScripts) ?? false
            default: return false
            }
        }
        XCTAssertTrue(matrix.children.contains(where: containsScripts))
        XCTAssertTrue(substack.children.contains(where: containsScripts))
    }
    func testColorboxKeepsReadableContent() throws {
        let d = try compile(#"\colorbox{yellow}{x+1}"#)
        XCTAssertTrue(d.diagnostics.contains { $0.message.contains("background fill is disabled") })
        _ = try FormulaPainter.render(layout: try FormulaTypesetter.layout(document: d, style: .init(fontSize: 18)), color: .black)
    }
    func testBudgetRejectsHugeFormula() throws {
        let d = try compile(String(repeating: "x", count: 200))
        XCTAssertThrowsError(try FormulaTypesetter.layout(document: d, style: .init(fontSize: 20, availableWidth: 10)))
    }
}
