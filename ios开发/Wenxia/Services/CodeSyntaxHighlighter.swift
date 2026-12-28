import Foundation

struct CodeHighlightSpan: Equatable, Sendable {
    enum Kind: Sendable { case keyword, string, number, comment, function }
    let range: NSRange
    let kind: Kind
}

/// Lightweight lexical highlighting, authored locally. Never executes code.
/// This actor keeps tokenization off the UI actor and bounds retained results.
actor CodeSyntaxHighlighter {
    static let shared = CodeSyntaxHighlighter()
    static let maximumUTF16 = 16_384
    private struct Key: Hashable { let language: String; let code: String }
    private struct Entry { let spans: [CodeHighlightSpan]; let cost: Int }
    private var entries: [Key: Entry] = [:]
    private var order: [Key] = []
    private var totalCost = 0
    private var regexCache: [String: NSRegularExpression] = [:]

    func spans(code: String, language: String?) -> [CodeHighlightSpan] {
        guard !Task.isCancelled, code.utf16.count <= Self.maximumUTF16,
              let profile = Profile(language) else { return [] }
        let key = Key(language: profile.name, code: code)
        if let cached = entries[key] {
            order.removeAll { $0 == key }; order.append(key)
            return cached.spans
        }
        let spans = tokenize(code, profile: profile)
        guard !Task.isCancelled else { return [] }
        let cost = code.utf16.count * 2 + spans.count * 32
        while order.count >= 64 || totalCost + cost > 2 * 1_024 * 1_024 {
            guard !order.isEmpty else { break }
            if let removed = entries.removeValue(forKey: order.removeFirst()) { totalCost -= removed.cost }
        }
        entries[key] = Entry(spans: spans, cost: cost)
        order.append(key); totalCost += cost
        return spans
    }

    /// 不进结果缓存的版本，给流式代码框"每行写完只检测一次"用（2026-10-02）。每次只送新写完的
    /// 几行（或从一个还没收尾的多行注释、字符串的开头起），这些片段用一次就不再需要，放进上面
    /// 64 条的缓存只会挤掉完整代码块的结果。
    func uncachedSpans(code: String, language: String?) -> [CodeHighlightSpan] {
        guard !Task.isCancelled, code.utf16.count <= Self.maximumUTF16,
              let profile = Profile(language) else { return [] }
        return tokenize(code, profile: profile)
    }

    func clear() { entries.removeAll(); order.removeAll(); totalCost = 0; regexCache.removeAll() }

    private struct Profile {
        let name: String
        let keywords: Set<String>
        let comments: String
        let tripleQuotes: Bool
        let backticks: Bool
        let caseInsensitive: Bool
        let functions: Bool

        init?(_ language: String?) {
            let label = language?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            let aliases = ["py": "python", "python3": "python", "js": "javascript", "jsx": "javascript",
                "ts": "typescript", "tsx": "typescript", "sh": "bash", "shell": "bash", "zsh": "bash",
                "c++": "cpp", "c#": "csharp", "cs": "csharp", "rb": "ruby", "yml": "yaml"]
            name = aliases[label] ?? label
            var words: String
            var commentPattern = #"//[^\r\n]*|/\*[\s\S]*?(?:\*/|\z)"#
            var triples = false, ticks = false, insensitive = false, calls = true
            switch name {
            case "python":
                words = "False None True and as assert async await break class continue def del elif else except finally for from global if import in is lambda nonlocal not or pass raise return try while with yield match case"
                commentPattern = #"#[^\r\n]*"#; triples = true
            case "swift":
                words = "actor any as associatedtype async await break case catch class continue default defer deinit do else enum extension fallthrough false fileprivate for func guard if import in init inout internal is isolated let nonisolated nil open operator private protocol public repeat rethrows return self Self some static struct subscript super switch throw throws true try typealias var weak where while"
                triples = true
            case "javascript", "typescript":
                words = "abstract any as async await boolean break case catch class const constructor continue debugger declare default delete do else enum export extends false finally for from function get if implements import in infer instanceof interface keyof let namespace never new null number of private protected public readonly return set static string super switch symbol this throw true try type typeof undefined unknown var void while with yield"
                ticks = true
            case "json":
                words = "true false null"; commentPattern = "(?!)"; calls = false
            case "bash":
                words = "if then else elif fi for while until do done in case esac function select time coproc export local readonly return break continue"
                commentPattern = #"#[^\r\n]*"#; ticks = true
            case "sql":
                words = "select from where and or not null true false insert into values update set delete create table index view drop alter join left right inner outer full on as distinct order by group having limit offset union all exists in is like between case when then else end primary key foreign references begin commit rollback with returning asc desc"
                commentPattern = #"--[^\r\n]*|/\*[\s\S]*?(?:\*/|\z)"#; insensitive = true
            case "yaml":
                words = "true false null yes no on off"; commentPattern = #"#[^\r\n]*"#; calls = false
            case "ruby":
                words = "alias and begin break case class def defined do else elsif end ensure false for if in module next nil not or redo rescue retry return self super then true undef unless until when while yield"
                commentPattern = #"#[^\r\n]*"#
            case "c", "cpp", "csharp", "java", "kotlin", "go", "rust":
                words = "abstract alignas alignof as asm async auto await bool boolean break byte case catch char class const constexpr continue crate default defer delete do double dyn else enum explicit export extern false final finally float fn for friend fun func go goto if impl implements import in inline instanceOf instanceof int interface internal is let long map match mod move mut namespace new nil noexcept null nullptr object operator override package private protected pub public range ref register return select self short signed sizeof static string struct super switch synchronized template this throw throws trait true try type typedef typename typeof union unsafe unsigned use using val var virtual void volatile when where while yield"
            default: return nil
            }
            keywords = Set(words.split(separator: " ").map(String.init))
            comments = commentPattern; tripleQuotes = triples; backticks = ticks
            caseInsensitive = insensitive; functions = calls
        }
    }

    private func tokenize(_ code: String, profile: Profile) -> [CodeHighlightSpan] {
        // Consume strings/comments as whole tokens before considering words.
        // Incomplete strings in a growing code fence retain their string color.
        var strings = #""(?:\\[\s\S]|[^"\\])*(?:"|\z)|'(?:\\[\s\S]|[^'\\])*(?:'|\z)"#
        if profile.tripleQuotes {
            strings = #""""[\s\S]*?(?:"""|\z)|'''[\s\S]*?(?:'''|\z)|"# + strings
        }
        if profile.backticks { strings = #"`(?:\\[\s\S]|[^`\\])*(?:`|\z)|"# + strings }
        let number = #"\b(?:0[xX][0-9a-fA-F_]+|0[bB][01_]+|[0-9][0-9_]*(?:\.[0-9][0-9_]*)?(?:[eE][+-]?[0-9][0-9_]*)?)[uUlLfF]?\b"#
        let pattern = "(?<comment>" + profile.comments + ")|(?<string>" + strings
            + ")|(?<number>" + number + #")|(?<word>[\p{L}_][\p{L}\p{M}\p{N}_]*)"#
        let regex: NSRegularExpression
        if let cached = regexCache[profile.name] {
            regex = cached
        } else {
            guard let compiled = try? NSRegularExpression(pattern: pattern) else { return [] }
            regexCache[profile.name] = compiled
            regex = compiled
        }
        let text = code as NSString
        var spans: [CodeHighlightSpan] = []
        regex.enumerateMatches(in: code, range: NSRange(location: 0, length: text.length)) { match, _, stop in
            guard let match, !Task.isCancelled else { stop.pointee = true; return }
            let kind: CodeHighlightSpan.Kind?
            if match.range(withName: "comment").location != NSNotFound { kind = .comment }
            else if match.range(withName: "string").location != NSNotFound { kind = .string }
            else if match.range(withName: "number").location != NSNotFound { kind = .number }
            else {
                let word = text.substring(with: match.range)
                if profile.keywords.contains(profile.caseInsensitive ? word.lowercased() : word) { kind = .keyword }
                else if profile.functions {
                    var next = NSMaxRange(match.range)
                    while next < text.length, [9, 32].contains(text.character(at: next)) { next += 1 }
                    kind = next < text.length && text.character(at: next) == 40 ? .function : nil
                } else { kind = nil }
            }
            if let kind { spans.append(.init(range: match.range, kind: kind)) }
            if spans.count > 2_048 { stop.pointee = true }
        }
        return spans.count <= 2_048 ? spans : []
    }
}
