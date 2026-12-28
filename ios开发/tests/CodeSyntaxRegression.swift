import Foundation

enum CodeSyntaxRegression {
    static func run() async -> [[String: Any]] {
        let lexer = CodeSyntaxHighlighter()
        var checks: [[String: Any]] = []
        func check(_ value: Bool, _ name: String) { checks.append(["name": name, "passed": value]) }
        let source = "def 欢迎(name):\n    # return 123\n    return \"你好🙂 if 42\" + str(12.5)\n"
        let spans = await lexer.spans(code: source, language: "python")
        func tokens(_ source: String, _ spans: [CodeHighlightSpan], _ kind: CodeHighlightSpan.Kind) -> [String] {
            spans.filter { $0.kind == kind }.map { (source as NSString).substring(with: $0.range) }
        }
        check(tokens(source, spans, .keyword) == ["def", "return"], "Python keywords exclude strings and comments")
        check(tokens(source, spans, .function) == ["欢迎", "str"], "Unicode function names use exact UTF16 ranges")
        check(tokens(source, spans, .string) == ["\"你好🙂 if 42\""], "string with emoji remains one token")
        check(tokens(source, spans, .comment) == ["# return 123"], "comment consumes inner words and numbers")
        check(tokens(source, spans, .number) == ["12.5"], "decimal literal remains one token")
        check(await lexer.spans(code: source, language: " PY ") == spans, "language alias and whitespace normalize")
        check(await lexer.spans(code: source, language: "unknown").isEmpty, "unknown language stays plain")
        check(await lexer.spans(code: source, language: nil).isEmpty, "unlabeled code stays plain")
        let json = #"{"message":"return // 123", "ok":true, "n":-2.4e+3}"#
        let jsonSpans = await lexer.spans(code: json, language: "json")
        check(tokens(json, jsonSpans, .keyword) == ["true"] && tokens(json, jsonSpans, .number) == ["2.4e+3"], "JSON values preserve string isolation")
        let sql = "SELECT count(*) FROM t -- WHERE 123\nWHERE n = 1"
        let sqlSpans = await lexer.spans(code: sql, language: "sql")
        check(tokens(sql, sqlSpans, .keyword) == ["SELECT", "FROM", "WHERE"], "SQL keywords are case insensitive")
        let multiline = "x = \"\"\"if\nreturn 123\"\"\"\nreturn x"
        let multilineSpans = await lexer.spans(code: multiline, language: "py")
        check(tokens(multiline, multilineSpans, .keyword) == ["return"] && tokens(multiline, multilineSpans, .string).count == 1,
              "triple quoted string spans lines")
        let js = "const s = `if ${value}`; /* return 123 */ foo(0xff);"
        let jsSpans = await lexer.spans(code: js, language: "js")
        check(tokens(js, jsSpans, .keyword) == ["const"] && tokens(js, jsSpans, .number) == ["0xff"], "JS template and block comment remain opaque")
        let partial = "let x = \"still typing if 123"
        check(tokens(partial, await lexer.spans(code: partial, language: "swift"), .string) == ["\"still typing if 123"], "incomplete streamed string keeps string color")
        check(await lexer.spans(code: String(repeating: "x", count: 16_385), language: "swift").isEmpty, "oversized source bypasses lexical work")
        check(await lexer.spans(code: String(repeating: "if ", count: 2_049), language: "swift").isEmpty, "token count is bounded")
        for language in ["swift", "ts", "bash", "yaml", "ruby", "c", "cpp", "cs", "java", "kotlin", "go", "rust"] {
            let sample = language == "yaml" ? "ok: true" : "if test(42)"
            check(!(await lexer.spans(code: sample, language: language)).isEmpty, "\(language) profile produces tokens")
        }
        await lexer.clear()
        check(await lexer.spans(code: source, language: "python") == spans, "clearing cache preserves output")
        return checks
    }
}

#if CODE_SYNTAX_STANDALONE
@main struct CodeSyntaxHarness {
    static func main() async throws {
        let checks = await CodeSyntaxRegression.run()
        print(String(data: try JSONSerialization.data(withJSONObject: checks, options: [.prettyPrinted, .sortedKeys]), encoding: .utf8)!)
        if checks.contains(where: { $0["passed"] as? Bool == false }) { exit(1) }
    }
}
#endif
