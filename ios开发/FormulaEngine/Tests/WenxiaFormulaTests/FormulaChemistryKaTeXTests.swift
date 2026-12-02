import XCTest
import CoreGraphics
@testable import WenxiaFormula

/// 第 143 条（2026-11-01）：mhchem `\ce` / `\pu` 补全，KaTeX 命令表补缺。
final class FormulaChemistryKaTeXTests: XCTestCase {
    private func document(_ source: String) throws -> FormulaDocument {
        try FormulaCompiler.compile(source: source, mode: .display)
    }
    private func layout(_ source: String) throws -> FormulaLayout {
        try FormulaTypesetter.layout(document: document(source), style: .init(fontSize: 20, mode: .display))
    }
    private func render(_ source: String, file: StaticString = #filePath, line: UInt = #line) {
        do { _ = try FormulaPainter.render(layout: layout(source), scale: 2) }
        catch { XCTFail("\(source): \(error)", file: file, line: line) }
    }
    private func chemistry(_ source: String) throws -> [FormulaNode] {
        guard case .row(let nodes, _) = try document(source).children.first else { XCTFail("no row for \(source)"); return [] }
        return nodes
    }
    /// Flattens a node tree so tests can look for glyphs anywhere inside it.
    private func flatten(_ nodes: [FormulaNode]) -> [FormulaNode] {
        nodes.flatMap { node -> [FormulaNode] in
            switch node {
            case .row(let items, _): return [node] + flatten(items)
            case .scripts(let base, let sub, let sup, _): return [node] + flatten([base] + [sub, sup].compactMap { $0 })
            case .labeledArrow(_, let above, let below, _): return [node] + flatten([above] + [below].compactMap { $0 })
            case .fraction(let top, let bottom, _, _, _): return [node] + flatten([top, bottom])
            case .fontScope(_, let body, _), .mathStyle(_, let body, _), .accent(_, let body, _, _): return [node] + flatten([body])
            default: return [node]
            }
        }
    }
    private func glyphs(_ nodes: [FormulaNode]) -> [String] {
        flatten(nodes).compactMap { node in
            switch node {
            case .glyph(let value, _, _, _), .text(let value, _, _), .number(let value, _): return value
            default: return nil
            }
        }
    }

    /// 用户 11-01 截图里露出源码的五条，现在都能排。
    func testScreenshotEquationsRender() throws {
        let sources = [
            #"\ce{2H2 + O2 ->[\text{点燃}] 2H2O}"#, #"\ce{CaCO3 ->[\Delta] CaO + CO2 ^}"#, #"\ce{Ag+ + Cl- -> AgCl v}"#,
            #"\ce{N2 + 3H2 <=>[高温高压][催化剂] 2NH3}"#, #"\ce{Fe^{2+} + 2e^- -> Fe}"#
        ]
        for source in sources { render(source) }
        let ignite = try chemistry(sources[0])
        XCTAssertTrue(ignite.contains { if case .labeledArrow(.right, .row, nil, _) = $0 { return true }; return false })
        XCTAssertTrue(glyphs(ignite).contains("点燃"))
        XCTAssertTrue(glyphs(try chemistry(sources[1])).suffix(1) == ["↑"])
        XCTAssertTrue(glyphs(try chemistry(sources[1])).contains("Δ"))
        XCTAssertTrue(glyphs(try chemistry(sources[2])).suffix(1) == ["↓"])
        let haber = try chemistry(sources[3])
        XCTAssertTrue(haber.contains { if case .labeledArrow(.equilibrium, _, .some, _) = $0 { return true }; return false })
        XCTAssertTrue(glyphs(haber).contains("高温高压") && glyphs(haber).contains("催化剂"))
        let iron = try chemistry(sources[4])
        guard case .scripts(.glyph("Fe", _, .roman, _), nil, .row(let charge, _), _) = iron.first else { return XCTFail("Fe charge \(iron)") }
        XCTAssertEqual(glyphs(charge), ["2", "+"])
        XCTAssertTrue(iron.contains { if case .scripts(.glyph("e", _, _, _), nil, .glyph("−", _, _, _), _) = $0 { return true }; return false })
    }

    func testChargesCountsAndGroups() throws {
        let sulfate = try chemistry(#"\ce{SO4^2-}"#)
        guard case .scripts(.glyph("O", _, _, _), .number("4", _), .row(let charge, _), _) = sulfate.last else { return XCTFail("SO4 \(sulfate)") }
        XCTAssertEqual(glyphs(charge), ["2", "−"])
        let complex = try chemistry(#"\ce{[Cu(NH3)4]^2+}"#)
        guard case .scripts(.glyph("]", .close, _, _), nil, .row, _) = complex.last else { return XCTFail("complex \(complex)") }
        XCTAssertTrue(try chemistry(#"\ce{NH4+ + OH- ->[\Delta] NH3 ^ + H2O}"#).count > 6)
        guard case .scripts(.glyph("Cl", _, _, _), nil, .glyph("−", _, _, _), _) = try chemistry(#"\ce{Cl-}"#).first else { return XCTFail("Cl-") }
        guard case .scripts(_, nil, .glyph("III", _, .roman, _), _) = try chemistry(#"\ce{Fe^{III}}"#).first else { return XCTFail("oxidation state") }
        // 结晶水、同位素、键、分数和字母系数、状态。
        XCTAssertTrue(glyphs(try chemistry(#"\ce{CuSO4.5H2O}"#)).contains("·"))
        XCTAssertTrue(glyphs(try chemistry(#"\ce{CuSO4*5H2O}"#)).contains("·"))
        guard case .scripts(.row([], _), .number("6", _), .number("14", _), _) = try chemistry(#"\ce{^{14}_{6}C}"#).first else { return XCTFail("isotope") }
        guard case .scripts(.row([], _), _, .number("235", _), _) = try chemistry(#"\ce{{}^{235}U}"#).first else { return XCTFail("{} isotope") }
        XCTAssertTrue(glyphs(try chemistry(#"\ce{CH2=CH2}"#)).contains("="))
        XCTAssertTrue(glyphs(try chemistry(#"\ce{HC#CH}"#)).contains("≡"))
        XCTAssertTrue(glyphs(try chemistry(#"\ce{CH3-CH2-OH}"#)).filter { $0 == "−" }.count == 2)
        XCTAssertTrue(try chemistry(#"\ce{1/2O2}"#).contains { if case .fraction = $0 { return true }; return false })
        XCTAssertTrue(try chemistry(#"\ce{x NH3}"#).contains { if case .glyph("x", _, .italic, _) = $0 { return true }; return false })
        XCTAssertTrue(glyphs(try chemistry(#"\ce{NaCl(aq)}"#)).contains("(aq)"))
        XCTAssertTrue(glyphs(try chemistry(#"\ce{2Na + 2H2O = 2NaOH + H2 ^}"#)).contains("="))
        for source in [#"\ce{C_nH_{2n+2}}"#, #"\ce{Na2SO4·10H2O}"#, #"\ce{(NH4)2SO4}"#, #"\ce{[Fe(CN)6]^{3-}}"#,
                       #"\ce{^{235}_{92}U + ^{1}_{0}n -> ^{141}_{56}Ba + ^{92}_{36}Kr + 3^{1}_{0}n}"#, #"\ce{H3O+}"#,
                       #"\ce{Zn + 2H+ -> Zn^2+ + H2 ^}"#, #"\ce{A ->[{above}][{below}] B}"#, #"\ce{A <=>> B}"#, #"\ce{A <<=> B}"#,
                       #"\ce{A <--> B}"#, #"\ce{A <-> B}"#, #"\ce{A <- B}"#, #"\ce{CH3COOH <=> CH3COO- + H+}"#,
                       #"\ce{2KClO3 ->[MnO2][\Delta] 2KCl + 3O2 ^}"#, #"\ce{Cl^.}"#, #"\ce{$n$ H2O}"#, #"\ce{A \bond{~} B}"#,
                       #"\ce{H2O(l) <=> H+(aq) + OH-(aq)}"#, #"\ce{KCr(SO4)2*12H2O}"#, #"\ce{0.5H2O}"#] {
            render(source)
        }
        for source in [#"\ce{H2 ->}"#, #"\ce{H(OH}"#, #"\ce{H2 @ O2}"#, #"\ce{-> H2}"#, #"\ce{A +}"#, #"\ce{()}"#, #"\ce{H2]}"#] {
            XCTAssertThrowsError(try document(source), source)
        }
    }

    func testUnits() throws {
        XCTAssertEqual(glyphs(try chemistry(#"\pu{25 ^\circ C}"#)), ["25", "°C"])
        let energy = glyphs(try chemistry(#"\pu{-285.8 kJ.mol-1}"#))
        XCTAssertTrue(energy.contains("285.8") && energy.contains("kJ") && energy.contains("·") && energy.contains("mol") && energy.contains("1"))
        XCTAssertTrue(glyphs(try chemistry(#"\pu{1.2e3 kJ//mol}"#)).contains("×"))
        for source in [#"\pu{9.8 m/s^2}"#, #"\pu{0.1 mol L-1}"#, #"\pu{298 K}"#, #"\pu{1.013e5 Pa}"#] { render(source) }
        XCTAssertThrowsError(try document(#"\pu{@}"#))
    }

    func testExtensibleArrowsAndRules() throws {
        for (command, kind) in [("xrightleftharpoons", FormulaArrowKind.equilibrium), ("xlongequal", .equals),
                                ("xLeftrightarrow", .doubleLeftRight), ("xhookrightarrow", .hookRight), ("xmapsto", .mapsTo),
                                ("xtwoheadleftarrow", .twoHeadLeft), ("xleftharpoondown", .harpoonLeftDown), ("xtofrom", .rightOverLeft)] {
            let source = "\\\(command)[below]{above}"
            guard case .labeledArrow(kind, _, .some, _) = try document(source).children.first else { return XCTFail(source) }
            render(source)
        }
        // `\hline` 画横线：上下和中间各一条。
        let ruled = #"\begin{array}{c|c}\hline a&b\\\hline c&d\\\hline\end{array}"#
        guard case .matrix(_, let environment, _, _, _, _) = try document(ruled).children.first else { return XCTFail("array") }
        XCTAssertEqual(environment, "array:c|c#h0,1,2")
        var paths = 0
        func visit(_ node: LayoutNode) { if case .path = node.kind { paths += 1 }; node.children.forEach(visit) }
        visit(try layout(ruled).root)
        XCTAssertEqual(paths, 4)
        render(ruled)
    }

    func testKaTeXEnvironmentsAndCommands() throws {
        guard case .matrix(_, "cases", nil, "}", _, _) = try document(#"\begin{rcases}a&b\\c&d\end{rcases}"#).children.first else { return XCTFail("rcases") }
        guard case .matrix(_, "pmatrix:rr", "(", ")", _, _) = try document(#"\begin{pmatrix*}[r]-1&2\\3&-4\end{pmatrix*}"#).children.first else { return XCTFail("pmatrix*") }
        guard case .aligned(let lines, "gathered", _, _) = try document(#"a=b\\c=d"#).children.first else { return XCTFail("top-level line break") }
        XCTAssertEqual(lines.count, 2)
        guard case .mathStyle(.larger, _, _) = try document(#"\Large x"#).children.first else { return XCTFail("size") }
        XCTAssertGreaterThan(try layout(#"\Huge x"#).size.height, try layout("x").size.height)
        guard case .cancel(_, .horizontal, _) = try document(#"\sout{abc}"#).children.first else { return XCTFail("sout") }
        guard case .text("①", _, _) = try document(#"\textcircled{1}"#).children.first else { return XCTFail("textcircled") }
        for source in [
            #"\begin{dcases}x&x>0\\-x&x\le0\end{dcases}"#, #"\begin{drcases}a\\b\end{drcases}"#, #"\begin{alignat}{2}a&=b&c&=d\end{alignat}"#,
            #"\begin{gather*}a\\b\end{gather*}"#, #"\begin{multline}a+b\\+c\end{multline}"#, #"\begin{bmatrix*}[l]a&bb\end{bmatrix*}"#,
            #"\begin{darray}{cc}1&2\end{darray}"#, #"a\newline b"#, #"\genfrac{(}{)}{0pt}{}{n}{k}"#, #"a\hspace{1em}b\kern2pt c\mkern3mu d"#,
            #"\left\langle a \middle| b \right\rangle"#, #"\left\lgroup x \right\rgroup"#, #"\left< x \right>"#, #"x\tag*{A}"#,
            #"\operatornamewithlimits{argmax}_x f"#, #"\mathring{A}+\utilde{x}+\underrightarrow{AB}+\widecheck{x}"#,
            #"\bm{x}+\pmb{y}+\Bbb{R}+\frak{g}+\textsf{s}+\texttt{t}+\emph{e}"#, #"\tiny a\small b\normalsize c\large d\LARGE e"#,
            #"\R\N\Z\Complex\copyright\checkmark\euro\yen\pounds\bigstar"#, #"a\coloneqq b \eqqcolon c \dblcolon d"#,
            #"\larr\rarr\Lrarr\uArr\Lsh\Rsh"#, #"\injlim_{n}\varlimsup_{n}\arctg x\ch x"#, #"\smash[b]{y}\mathrlap{x}\mathstrut"#,
            #"\href{https://example.com}{x}+\url{example.com}"#, #"x\pmod{3}\pod{5}"#, #"\Alpha\Beta\varGamma\omicron"#,
            #"\begin{array}{cc}\hline 1&2\\\hdashline 3&4\end{array}"#, #"\ce{H2O}\pu{5 mL}"#
        ] { render(source) }
    }
}
