import XCTest
import CoreText
@testable import WenxiaFormula

final class FormulaScreenshotTests: XCTestCase {
    private func document(_ source: String) throws -> FormulaDocument {
        try FormulaCompiler.compile(source: source, mode: .display)
    }
    private func layout(_ source: String, size: CGFloat = 19) throws -> FormulaLayout {
        try FormulaTypesetter.layout(document: document(source), style: .init(fontSize: size, mode: .display))
    }

    func testPrimeFollowedByPowerRetainsBothScripts() throws {
        for source in [#"y'^2"#, #"y''_x^{n+1}"#] {
            let doc = try document(source)
            guard case .scripts(_, _, .some(.row(let upper, _)), _) = doc.children.first else { return XCTFail("Expected combined superscript") }
            XCTAssertEqual(upper.count, 2)
            XCTAssertTrue(String(describing: upper[0]).contains("′"))
        }
        let actual = try layout(#"y'^2"#), expected = try layout(#"y^{\prime 2}"#)
        XCTAssertEqual(actual.size.width, expected.size.width, accuracy: 0.01)
        XCTAssertEqual(actual.size.height, expected.size.height, accuracy: 0.01)
        for invalid in [#"x^2^3"#, #"x'^2^3"#, #"x_1_2"#] { XCTAssertThrowsError(try document(invalid)) }
    }

    func testMatrixRowSpacingHasNoLiteralCellsAndChangesHeightOnly() throws {
        let plain = #"\begin{matrix}a&b\\c&d\\e&f\end{matrix}"#
        let spaced = #"\begin{matrix}a&b\\[1mm]c&d\\[2mm]e&f\end{matrix}"#
        guard case .matrix(let rows, _, _, _, let spacing, _) = try document(spaced).children.first else { return XCTFail() }
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows.map(\.count), [2, 2, 2])
        XCTAssertEqual(spacing.count, 2)
        XCTAssertEqual(spacing[0]?.unit, "mm")
        XCTAssertEqual(spacing[1]?.value, 2)
        XCTAssertFalse(String(describing: rows).contains("mm"))
        let base = try layout(plain), expanded = try layout(spaced)
        XCTAssertEqual(base.size.width, expanded.size.width, accuracy: 0.01)
        XCTAssertEqual(expanded.size.height - base.size.height, 3 * 72.27 / 25.4, accuracy: 0.01)
        let encoded = try JSONEncoder().encode(document(spaced))
        XCTAssertEqual(try JSONDecoder().decode(FormulaDocument.self, from: encoded), try document(spaced))
    }

    func testRowSpacingNestedAndRelativeUnits() throws {
        let source = #"\begin{aligned}a&=\begin{matrix}x\\[1mm]y\end{matrix}\\[.5em]b&=c\end{aligned}"#
        guard case .aligned(_, _, let spacing, _) = try document(source).children.first else { return XCTFail() }
        XCTAssertEqual(spacing.count, 1)
        XCTAssertEqual(spacing[0]?.value, 0.5)
        XCTAssertEqual(spacing[0]?.points(fontSize: 20), 10)
        _ = try layout(source)
        for env in ["cases", "array", "subarray", "alignedat"] {
            let argument = env == "array" || env == "subarray" ? "{c}" : env == "alignedat" ? "{1}" : ""
            _ = try layout("\\begin{\(env)}\(argument)a\\\\[2pt]b\\end{\(env)}")
        }
        _ = try layout(#"\sum_{\substack{a\\[1pt]b}}x"#)
        for invalid in ["oops", "1zz", "1mm", "999999999mm"] {
            let close = invalid == "1mm" ? "" : "]"
            XCTAssertThrowsError(try document("\\begin{matrix}a\\\\[\(invalid)\(close)b\\end{matrix}"))
        }
    }

    func testClosedIntegralsAndChineseBoldLabels() throws {
        for name in ["oiint", "oiiint"] {
            guard case .largeOperator(let actual, _, .some, nil, _) = try document("\\\(name)_\\Sigma f").children.first else { return XCTFail() }
            XCTAssertEqual(actual, name)
            _ = try FormulaPainter.render(layout: layout("\\\(name)_\\Sigma f"), scale: 3)
        }
        guard case .text(let value, let font, _) = try document(#"\textbf{斯托克斯}"#).children.first else { return XCTFail() }
        XCTAssertEqual(value, "斯托克斯")
        XCTAssertEqual(font, .bold)
    }

    func testAll146FormulasFromPhoneMessageRenderInBothModesAndColors() throws {
        struct Sample: Decodable { let id: String; let source: String }
        let url = try XCTUnwrap(Bundle.module.url(forResource: "screenshot-20260911", withExtension: "json", subdirectory: "Fixtures"))
        let samples = try JSONDecoder().decode([Sample].self, from: Data(contentsOf: url))
        XCTAssertEqual(samples.count, 146)
        for sample in samples {
            for mode in [FormulaMode.inline, .display] {
                do {
                    let doc = try FormulaCompiler.compile(source: sample.source, mode: mode)
                    XCTAssertTrue(doc.diagnostics.isEmpty, sample.id)
                    let result = try FormulaTypesetter.layout(document: doc, style: .init(fontSize: 19, mode: mode))
                    for color in [FormulaColor.black, .init(red: 1, green: 1, blue: 1)] {
                        let image = try FormulaPainter.render(layout: result, color: color, scale: 3)
                        XCTAssertGreaterThan(image.width, 0, sample.id)
                    }
                } catch { XCTFail("\(sample.id): \(error)") }
            }
        }
    }
}
