import XCTest
import CoreGraphics
@testable import WenxiaFormula

final class FormulaCorpusTests: XCTestCase {
    struct Sample: Decodable { let id: String; let source: String }
    private func samples(_ name: String) throws -> [Sample] {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try JSONDecoder().decode([Sample].self, from: Data(contentsOf: url))
    }

    func testCorpusInBothModesAndThemes() throws {
        let corpus = try samples("formulas")
        XCTAssertEqual(corpus.count, 76)
        for sample in corpus {
            for mode in [FormulaMode.inline, .display] {
                let document = try FormulaCompiler.compile(source: sample.source, mode: mode)
                XCTAssertEqual(document.source, sample.source)
                let layout = try FormulaTypesetter.layout(document: document, style: .init(fontSize: 24, mode: mode))
                for color in [FormulaColor.black, .init(red: 1, green: 1, blue: 1)] {
                    let image = try FormulaPainter.render(layout: layout, color: color, scale: 2)
                    let data = Array(try XCTUnwrap(image.dataProvider?.data) as Data)
                    XCTAssertTrue(stride(from: 3, to: data.count, by: 4).contains { data[$0] > 0 }, sample.id)
                    // Every corpus item contains visible content and must retain
                    // a transparent border; a successful image cannot be cropped.
                    var edgeInk = 0
                    for x in 0..<image.width {
                        edgeInk += Int(data[x * 4 + 3])
                        edgeInk += Int(data[(image.height - 1) * image.bytesPerRow + x * 4 + 3])
                    }
                    for y in 0..<image.height {
                        edgeInk += Int(data[y * image.bytesPerRow + 3])
                        edgeInk += Int(data[y * image.bytesPerRow + (image.width - 1) * 4 + 3])
                    }
                    XCTAssertEqual(edgeInk, 0, "Clipped ink: " + sample.id + " " + mode.rawValue)
                }
            }
        }
    }

    func testInvalidCorpusReportsErrors() throws {
        for sample in try samples("invalid") {
            for mode in [FormulaMode.inline, .display] {
                XCTAssertThrowsError(try FormulaCompiler.compile(source: sample.source, mode: mode), sample.id)
            }
        }
    }
}
