import XCTest
import CoreGraphics
@testable import WenxiaFormula

final class FormulaCompatibilityTests: XCTestCase {
    private func compile(_ source: String, mode: FormulaMode = .inline) throws -> FormulaDocument {
        try FormulaCompiler.compile(source: source, mode: mode)
    }

    private func onlyNode(_ source: String, mode: FormulaMode = .inline,
                          file: StaticString = #filePath, line: UInt = #line) throws -> FormulaNode {
        let document = try compile(source, mode: mode)
        XCTAssertTrue(document.diagnostics.isEmpty, source, file: file, line: line)
        XCTAssertEqual(document.children.count, 1, source, file: file, line: line)
        return try XCTUnwrap(document.children.first, source, file: file, line: line)
    }

    private func assertGlyph(_ node: FormulaNode, _ value: String, _ mathClass: FormulaMathClass,
                             font: FormulaFontStyle = .math,
                             file: StaticString = #filePath, line: UInt = #line) {
        guard case .glyph(let actual, let actualClass, let actualFont, _) = node else {
            return XCTFail("Expected glyph \(value), got \(node)", file: file, line: line)
        }
        XCTAssertEqual(actual, value, file: file, line: line)
        XCTAssertEqual(actualClass, mathClass, file: file, line: line)
        XCTAssertEqual(actualFont, font, file: file, line: line)
    }

    private func assertRejected(_ source: String, containing message: String? = nil,
                                file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try compile(source), source, file: file, line: line) { error in
            guard case FormulaError.diagnostics(let diagnostics) = error else {
                return XCTFail("Expected parser diagnostics, got \(error)", file: file, line: line)
            }
            XCTAssertTrue(diagnostics.contains {
                $0.severity == .error && (message.map($0.message.contains) ?? true)
            }, "\(source): \(diagnostics)", file: file, line: line)
            for diagnostic in diagnostics {
                XCTAssertGreaterThanOrEqual(diagnostic.range.lowerBound, 0, file: file, line: line)
                XCTAssertLessThanOrEqual(diagnostic.range.upperBound, source.utf16.count, file: file, line: line)
                XCTAssertGreaterThanOrEqual(diagnostic.range.upperBound, diagnostic.range.lowerBound, file: file, line: line)
            }
        }
    }

    func testExplicitBinomialStyleSurvivesBothDocumentModes() throws {
        for mode in [FormulaMode.inline, .display] {
            for (command, expectedStyle) in [("dbinom", FormulaMathStyle.display), ("tbinom", .text)] {
                let source = "\\\(command){n}{k}"
                guard case .mathStyle(let style, let body, let range) = try onlyNode(source, mode: mode),
                      case .fraction(let numerator, let denominator, let fractionStyle, let rule, let fractionRange) = body,
                      case .row(let top, _) = numerator, case .row(let bottom, _) = denominator else {
                    return XCTFail("Expected a style scope around a binomial: \(source)")
                }
                XCTAssertEqual(style, expectedStyle)
                XCTAssertEqual(fractionStyle, .binomial)
                XCTAssertFalse(rule)
                XCTAssertEqual(range, .init(0, source.utf16.count))
                XCTAssertEqual(fractionRange, range)
                XCTAssertEqual(top.count, 1); XCTAssertEqual(bottom.count, 1)
                assertGlyph(try XCTUnwrap(top.first), "n", .ordinary)
                assertGlyph(try XCTUnwrap(bottom.first), "k", .ordinary)
            }
            guard case .fraction(_, _, .binomial, false, _) = try onlyNode(#"\binom{n}{k}"#, mode: mode) else {
                return XCTFail("Unqualified binom must retain the surrounding style")
            }
        }
    }

    func testBinomialStyleDoesNotConsumeScriptsOrFollowingAtoms() throws {
        let document = try compile(#"\dbinom{n}{k}^2+x"#)
        XCTAssertEqual(document.children.count, 3)
        guard case .scripts(let base, nil, .number("2", _)?, _) = document.children.first,
              case .mathStyle(.display, .fraction(_, _, .binomial, false, _), _) = base else {
            return XCTFail("The exponent must attach to the styled binomial")
        }
        assertGlyph(document.children[1], "+", .binary)
        assertGlyph(document.children[2], "x", .ordinary)
    }

    func testNotPrecomposesCommonRelationsAndKeepsSourceRanges() throws {
        let examples = [
            (#"\not="# , "≠"), (#"\not<"#, "≮"), (#"\not>"#, "≯"),
            (#"\not\leq"#, "≰"), (#"\not\geq"#, "≱"), (#"\not\in"#, "∉"),
            (#"\not\ni"#, "∌"), (#"\not\subset"#, "⊄"), (#"\not\subseteq"#, "⊈"),
            (#"\not\supseteq"#, "⊉"), (#"\not\sim"#, "≁"), (#"\not\cong"#, "≇"),
            (#"\not\equiv"#, "≢"), (#"\not\to"#, "↛"), (#"\not\Leftarrow"#, "⇍"),
            (#"\not\Leftrightarrow"#, "⇎"), (#"\not\vdash"#, "⊬"), (#"\not\models"#, "⊭"),
            (#"\not∈"#, "∉"), (#"\not⊆"#, "⊈")
        ]
        for (source, expected) in examples {
            let node = try onlyNode(source)
            assertGlyph(node, expected, .relation)
            XCTAssertEqual(nodeRange(node), .init(0, source.utf16.count), source)
        }
    }

    func testNotFallbackPreservesOperandAndScriptBinding() throws {
        let source = #"a\not\propto_{i}b"#
        let document = try compile(source)
        XCTAssertEqual(document.children.count, 3)
        guard case .scripts(let base, .row(let sub, _)?, nil, _) = document.children[1],
              case .cancel(let operand, .forward, let range) = base else {
            return XCTFail("Expected scripts on the negated relation")
        }
        assertGlyph(operand, "∝", .relation)
        XCTAssertEqual(nodeRange(operand), .init(5, 12))
        XCTAssertEqual(range, .init(1, 12))
        assertGlyph(try XCTUnwrap(sub.first), "i", .ordinary)
        assertGlyph(document.children[0], "a", .ordinary)
        assertGlyph(document.children[2], "b", .ordinary)

        for (source, relation) in [(#"\not\leqslant"#, "⩽"), (#"\nleqslant"#, "⩽"),
                                   (#"\not\neq"#, "≠"), (#"\nsubseteqq"#, "⫅")] {
            guard case .cancel(let operand, .forward, _) = try onlyNode(source) else {
                return XCTFail("Expected retained relation plus forward cancellation: \(source)")
            }
            assertGlyph(operand, relation, .relation)
        }
        guard case .cancel(.row(let nodes, _), .forward, _) = try onlyNode(#"\not{\leq}"#) else {
            return XCTFail("A grouped relation must not disappear")
        }
        XCTAssertEqual(nodes.count, 1)
        assertGlyph(try XCTUnwrap(nodes.first), "≤", .relation)
    }

    func testNotRejectsMissingOperands() {
        for source in [#"\not"#, #"\not{}"#, #"\not^2"#, #"\begin{matrix}\not&x\end{matrix}"#] {
            assertRejected(source)
        }
    }

    func testNamedFunctionsHaveUprightOperatorSemantics() throws {
        for name in ["coth", "arccot", "dim", "hom", "deg", "sech", "csch", "arcsec", "arccsc"] {
            assertGlyph(try onlyNode("\\" + name), name, .operatorClass, font: .roman)
        }
        assertGlyph(try onlyNode(#"\bmod"#), "mod", .binary, font: .roman)
        assertGlyph(try onlyNode(#"\mod"#), "mod", .operatorClass, font: .roman)
        guard case .scripts(let base, .glyph("i", _, _, _)?, nil, _) = try onlyNode(#"\coth_i"#) else {
            return XCTFail("Ordinary function subscripts should remain side scripts")
        }
        assertGlyph(base, "coth", .operatorClass, font: .roman)
    }

    func testLimitOperatorsPreserveLabelsPoliciesAndScripts() throws {
        for mode in [FormulaMode.inline, .display] {
            for (command, expected) in [("limsup", "lim sup"), ("liminf", "lim inf"), ("Pr", "Pr")] {
                guard case .largeOperator(let label, let policy, .glyph("i", _, _, _)?, .glyph("n", _, _, _)?, _) =
                        try onlyNode("\\\(command)_i^n", mode: mode) else {
                    return XCTFail("Expected a limit-bearing operator")
                }
                XCTAssertEqual(label, expected)
                XCTAssertEqual(policy, .auto)
            }
        }
        for (source, label, expectedPolicy) in [
            (#"\limsup\nolimits_i"#, "lim sup", FormulaLimitsPolicy.noLimits),
            (#"\Pr\limits_i"#, "Pr", .limits), (#"\coth\limits_i"#, "coth", .limits),
            (#"\operatorname{rank}\nolimits_i"#, "rank", .noLimits)
        ] {
            guard case .largeOperator(let name, let policy, .glyph("i", _, _, _)?, nil, _) = try onlyNode(source) else {
                return XCTFail("Explicit limit policy was lost: \(source)")
            }
            XCTAssertEqual(name, label); XCTAssertEqual(policy, expectedPolicy)
        }
    }

    func testSymbolsKeepMathematicalClasses() throws {
        let examples: [(String, String, FormulaMathClass)] = [
            ("nexists", "∄", .ordinary), ("complement", "∁", .ordinary), ("gimel", "ℷ", .ordinary),
            ("bot", "⊥", .ordinary), ("Diamond", "◇", .ordinary), ("blacklozenge", "⧫", .ordinary),
            ("land", "∧", .binary), ("lor", "∨", .binary), ("veebar", "⊻", .binary),
            ("boxplus", "⊞", .binary), ("ltimes", "⋉", .binary), ("doublecap", "⋒", .binary),
            ("diamond", "⋄", .binary), ("triangleleft", "◁", .binary), ("cdot", "·", .binary),
            ("perp", "⊥", .relation), ("vartriangleleft", "⊲", .relation), ("leqslant", "⩽", .relation),
            ("lesssim", "≲", .relation), ("subsetneq", "⊊", .relation), ("therefore", "∴", .relation),
            ("because", "∵", .relation), ("Vdash", "⊩", .relation), ("nVDash", "⊯", .relation),
            ("ncong", "≇", .relation), ("nsim", "≁", .relation), ("ntrianglelefteq", "⋬", .relation),
            ("nRightarrow", "⇏", .relation), ("twoheadrightarrow", "↠", .relation),
            ("leftrightharpoons", "⇋", .relation), ("rightsquigarrow", "⇝", .relation),
            ("Uparrow", "⇑", .relation), ("Downarrow", "⇓", .relation), ("Updownarrow", "⇕", .relation),
            ("colon", ":", .punctuation), ("ldotp", ".", .punctuation), ("cdotp", "·", .punctuation),
            ("lvert", "|", .open), ("rvert", "|", .close), ("lVert", "‖", .open), ("rVert", "‖", .close)
        ]
        for (command, value, mathClass) in examples {
            let source = "\\" + command
            let node = try onlyNode(source)
            assertGlyph(node, value, mathClass)
            XCTAssertEqual(nodeRange(node), .init(0, source.utf16.count), command)
        }
        for value in ["⇑", "↠", "∉", "⊈", "≇", "⩽"] {
            assertGlyph(try onlyNode(value), value, .relation)
        }
    }

    func testBoldsymbolAndMathbfUseDistinctFontScopes() throws {
        let document = try compile(#"\mathbf{\alpha+x}+\boldsymbol{\beta+\frac{y}{z}}"#)
        XCTAssertEqual(document.children.count, 3)
        guard case .fontScope(.bold, .row(let bold, _), _) = document.children[0],
              case .fontScope(.boldItalic, .row(let boldItalic, _), _) = document.children[2] else {
            return XCTFail("boldsymbol must keep bold italic independently of mathbf")
        }
        XCTAssertEqual(bold.count, 3); XCTAssertEqual(boldItalic.count, 3)
        assertGlyph(bold[0], "α", .ordinary)
        assertGlyph(boldItalic[0], "β", .ordinary)
        guard case .fraction(_, _, .normal, true, _) = boldItalic[2] else {
            return XCTFail("Font scopes must preserve math structure")
        }
    }

    func testTextcolorPreservesFractionRadicalScriptsAndScopeBoundary() throws {
        let source = #"\textcolor{#12AbEF}{\frac{x_1}{\sqrt{y}}+\alpha}z"#
        let document = try compile(source)
        XCTAssertTrue(document.diagnostics.isEmpty)
        XCTAssertEqual(document.children.count, 2)
        guard case .colorScope(let color, .row(let nodes, _), let range) = document.children[0],
              nodes.count == 3,
              case .fraction(.row(let numerator, _), .row(let denominator, _), .normal, true, _) = nodes[0],
              case .scripts(let x, .number("1", _)?, nil, _) = numerator.first,
              case .radical(.row(let radicand, _), nil, _) = denominator.first else {
            return XCTFail("textcolor must parse its body as math")
        }
        XCTAssertEqual(color.red, 18.0 / 255, accuracy: 0.000001)
        XCTAssertEqual(color.green, 171.0 / 255, accuracy: 0.000001)
        XCTAssertEqual(color.blue, 239.0 / 255, accuracy: 0.000001)
        XCTAssertEqual(range, .init(0, source.utf16.count - 1))
        assertGlyph(x, "x", .ordinary)
        assertGlyph(try XCTUnwrap(radicand.first), "y", .ordinary)
        assertGlyph(nodes[1], "+", .binary); assertGlyph(nodes[2], "α", .ordinary)
        assertGlyph(document.children[1], "z", .ordinary)
    }

    func testNestedColorsHaveOneBodyEachAndPreserveExplicitText() throws {
        let document = try compile(#"\textcolor{red}{a+\textcolor{blue}{\text{中文}}+c}+d"#)
        XCTAssertEqual(document.children.count, 3)
        guard case .colorScope(let red, .row(let outer, _), _) = document.children[0], outer.count == 5,
              case .colorScope(let blue, .row(let inner, _), _) = outer[2], inner.count == 1,
              case .text("中文", .text, _) = inner[0] else {
            return XCTFail("Nested scopes must contain each operand exactly once")
        }
        XCTAssertEqual(red, .init(red: 1, green: 0, blue: 0))
        XCTAssertEqual(blue, .init(red: 0, green: 0, blue: 1))
        assertGlyph(outer[0], "a", .ordinary); assertGlyph(outer[4], "c", .ordinary)
        assertGlyph(document.children[2], "d", .ordinary)

        let declaration = try compile(#"{\color{red}a+b}+c"#)
        guard case .row(let group, _) = declaration.children.first, group.count == 1,
              case .colorScope(_, .row(let body, _), _) = group[0] else {
            return XCTFail("A color declaration must end with its group")
        }
        XCTAssertEqual(body.count, 3)
        XCTAssertEqual(declaration.children.count, 3)
        assertGlyph(declaration.children[2], "c", .ordinary)
    }

    func testSupportedColorsHaveExactComponents() throws {
        let examples: [(String, FormulaColor)] = [
            ("black", .black), ("red", .init(red: 1, green: 0, blue: 0)),
            ("green", .init(red: 0, green: 1, blue: 0)), ("blue", .init(red: 0, green: 0, blue: 1)),
            ("yellow", .init(red: 1, green: 1, blue: 0)), ("white", .init(red: 1, green: 1, blue: 1)),
            ("orange", .init(red: 1, green: 0.5, blue: 0)), ("purple", .init(red: 0.5, green: 0, blue: 0.5)),
            ("gray", .init(red: 0.5, green: 0.5, blue: 0.5)), (" ReD ", .init(red: 1, green: 0, blue: 0)),
            ("#000000", .black), ("#Ff0080", .init(red: 1, green: 0, blue: 128.0 / 255))
        ]
        for (literal, expected) in examples {
            guard case .colorScope(let color, .row(let nodes, _), _) = try onlyNode("\\textcolor{\(literal)}{x}") else {
                return XCTFail("Expected color scope: \(literal)")
            }
            XCTAssertEqual(color, expected, literal)
            XCTAssertEqual(nodes.count, 1)
            assertGlyph(try XCTUnwrap(nodes.first), "x", .ordinary)
        }
    }

    func testInvalidColorsCannotBecomeBlackOrLoseStructuredTokens() {
        for value in ["", "unknown", "#fff", "#12345", "#1234567", "#11223344", "##112233", "#112233#",
                      "112233", "#GG0000", "#ff 0000", "r ed", "red_0", "r{e}d", #"re\frac{x}{y}d"#] {
            assertRejected("\\textcolor{\(value)}{x}", containing: "color")
        }
        for source in [#"\color{invalid}x"#, #"\pcolor{invalid}{x}"#, #"\colorbox{invalid}{x}"#,
                       #"\fcolorbox{red}{invalid}{x}"#, #"\fcolorbox{invalid}{blue}{x}"#,
                       #"\color{#123456"#, #"\textcolor red{x}"#, #"\textcolor{red}"#] {
            assertRejected(source)
        }
    }

    func testArrayPreservesDeclaredAndExplicitEmptyColumns() throws {
        let source = #"\begin{array}{r l c}a&b\\c&d&\end{array}"#
        guard case .matrix(let rows, let environment, nil, nil, _, _) = try onlyNode(source) else {
            return XCTFail("Expected array")
        }
        XCTAssertEqual(environment, "array:rlc")
        XCTAssertEqual(rows.map(\.count), [3, 3])
        for row in rows {
            guard case .row(let empty, _) = row[2] else { return XCTFail("Expected empty trailing cell") }
            XCTAssertTrue(empty.isEmpty)
        }
        guard case .matrix(let matrixRows, _, _, _, _, _) = try onlyNode(#"\begin{matrix}a&\end{matrix}"#) else {
            return XCTFail("Expected matrix")
        }
        XCTAssertEqual(matrixRows.map(\.count), [2], "Explicit trailing & must not disappear")
        for spec in ["l", "c"] {
            guard case .matrix(let rows, let environment, _, _, _, _) = try onlyNode("\\begin{subarray}{\(spec)}a\\\\b\\end{subarray}") else {
                return XCTFail("Expected subarray")
            }
            XCTAssertEqual(environment, "subarray:" + spec)
            XCTAssertEqual(rows.map(\.count), [1, 1])
        }
    }

    func testArrayRejectsExcessColumnsAndUnsupportedSpecifications() {
        for source in [#"\begin{array}{c}a&b\end{array}"#, #"\begin{array}{c}a&\end{array}"#,
                       #"\begin{array}{c}a&b\\c\end{array}"#, #"\begin{subarray}{c}a&b\end{subarray}"#] {
            assertRejected(source, containing: "Too many columns")
        }
        for spec in ["", "|||", "p{2cm}", "*{2}{c}", "c^2", #"c\quad"#, "{c}", String(repeating: "c", count: 129)] {
            assertRejected("\\begin{array}{\(spec)}a\\end{array}")
        }
        for spec in ["cc", "lr", "r"] {
            assertRejected("\\begin{subarray}{\(spec)}a\\end{subarray}", containing: "exactly one l or c")
        }
        assertRejected(#"\begin{array}c a\end{array}"#, containing: "braced literal")
    }

    func testAlignedatRetainsPairCountAndPadsOmittedTrailingCells() throws {
        let source = #"\begin{alignedat}{2}a&=b&c&=d\\e&=f\end{alignedat}"#
        guard case .aligned(let rows, let environment, _, _) = try onlyNode(source) else {
            return XCTFail("Expected alignedat")
        }
        XCTAssertEqual(environment, "alignedat:rlrl")
        XCTAssertEqual(rows.map(\.count), [4, 4])
        guard case .row(let last, _) = rows[0][3] else { return XCTFail("Expected fourth cell") }
        XCTAssertEqual(last.count, 2)
        assertGlyph(last[0], "=", .relation); assertGlyph(last[1], "d", .ordinary)
        for index in [2, 3] {
            guard case .row(let empty, _) = rows[1][index] else { return XCTFail("Expected padded cell") }
            XCTAssertTrue(empty.isEmpty)
        }
        guard case .aligned(let emptyRows, let emptyEnvironment, _, _) = try onlyNode(#"\begin{alignedat}{1}\end{alignedat}"#) else {
            return XCTFail("Expected empty alignedat with its declared pair")
        }
        XCTAssertEqual(emptyEnvironment, "alignedat:rl")
        XCTAssertEqual(emptyRows.map(\.count), [2])
    }

    func testAlignedatRejectsInvalidPairCountsAndExcessCells() {
        for value in ["", "0", "-1", "+2", "1.5", "1 2", "two", "２", "65", "999999999999999999999999",
                      "2_0", #"2\phantom{x}"#, "{2}"] {
            assertRejected("\\begin{alignedat}{\(value)}a&=b\\end{alignedat}", containing: "alignedat")
        }
        for source in [#"\begin{alignedat}a&=b\end{alignedat}"#,
                       #"\begin{alignedat}{1}a&=b&c\end{alignedat}"#,
                       #"\begin{alignedat}{1}a&=b&\end{alignedat}"#] {
            assertRejected(source)
        }
    }
}
