import Foundation

enum StreamingBoundaryRegression {
    static func run() -> [[String: Any]] {
        var checks: [[String: Any]] = []
        func check(_ source: String, _ expected: Int, _ name: String) {
            let actual = StreamingMarkdownBoundary.safePrefixEnd(in: source)
            checks.append(["name": name, "passed": actual == expected, "expected": expected, "actual": actual])
        }
        let formula = #"$$\int_0^{\pi/2}\sin^n x\,dx=\begin{cases}\dfrac{(n-1)!!}{n!!}\cdot\dfrac\pi2,& n\text{偶}\\[2mm]\dfrac{(n-1)!!}{n!!},& n\text{奇}\end{cases}$$"#
        let following = "\n\n**Geometry**\n\n| Name | Value |\n| --- | --- |\n| Area | 1 |\n\n"
        let combined = formula + following
        check(combined, combined.count, "cases row spacing cannot hold subsequent closed Markdown blocks")
        check(formula + "\n", formula.count + 1, "single-line display formula closes without waiting for the whole answer")
        let multiline = "$$\n" + #"\begin{cases}1,&x>0\\[2mm]0,&x=0\end{cases}"# + "\n$$\n"
        check(multiline, multiline.count, "multiline dollar formula ignores internal row-spacing brackets")
        let bracket = "\\[\n" + #"\begin{cases}1,&x>0\\[2mm]0,&x=0\end{cases}"# + "\n\\]\n"
        check(bracket, bracket.count, "bracket-delimited formula closes after row spacing")
        check("$$\nx+1\n\n", 0, "unclosed dollar formula remains pending")
        check("\\[\nx+1\n\n", 0, "unclosed bracket formula remains pending")
        check("$$x+1$", 0, "split closing dollar delimiter remains pending")
        check("$$x+1$$", 0, "a line without its terminating newline remains pending")
        let escaped = #"Literal \\[2mm] and \$\$"# + "\n\n"
        check(escaped, escaped.count, "escaped delimiter text does not open display math")
        let inlineCode = "The code `\\[` and `$$` stays literal.\n\n"
        check(inlineCode, inlineCode.count, "inline code does not open display math")
        let longerTicks = "Code ``one ` \\[ $$`` is literal.\n\n"
        check(longerTicks, longerTicks.count, "longer inline code delimiters shield math markers")
        let fence = "```tex\n\\[\n$$\n```\n"
        check(fence, fence.count, "fenced code keeps formula delimiters literal")
        let crlf = combined.replacingOccurrences(of: "\n", with: "\r\n")
        check(crlf, crlf.count, "CRLF math boundaries remain Character-based")
        let prefix = "# Existing\n\n"
        check(prefix + "$$\nx+1\n", prefix.count, "an unfinished formula keeps the preceding block stable")
        check("$$x$$ \\[y\n", 0, "closing one delimiter cannot commit another unfinished formula")
        let onlyDollar = "$$\n\\[2mm]\n$$\n\nTail\n\n"
        check(onlyDollar, onlyDollar.count, "bracket-looking math content does not nest another delimiter type")
        let onlyBracket = "\\[\n\\text{$$}\n\\]\n\nTail\n\n"
        check(onlyBracket, onlyBracket.count, "dollar-looking math content does not nest inside bracket math")

        // 2026-10-09 第 24 条第 2 项：屏幕逐字放字，会停在空行后面下一项编号的一半（"1""1.""-"）。
        // 这时还不知道是不是同一个列表，不能在空行处切开。
        let holdsBefore = StreamingBoundaryProbe.halfMarkerHolds
        check("1. a\n2. b\n\n1", 0, "a half-arrived number after a blank line keeps the list open")
        check("1. a\n2. b\n\n1.", 0, "a half-arrived number with its dot keeps the list open")
        check("- a\n\n-", 0, "a half-arrived dash keeps the list open")
        check("* a\n\n *", 0, "a half-arrived star with a leading space keeps the list open")
        check("1. a\n\n12)", 0, "a half-arrived two-digit marker with a parenthesis keeps the list open")
        check("1. a\n\n1. ", 0, "a complete marker continues the list as before")
        let looseHead = "1. a\n\n"
        check(looseHead + "1 kg", looseHead.count, "a number followed by text is a paragraph: the list ends at the blank")
        check(looseHead + "Text", looseHead.count, "ordinary text after a blank still ends the list at once")
        check(looseHead + "#", looseHead.count, "a heading mark is not a list marker")
        check(looseHead + "-x", looseHead.count, "a dash glued to text is not a list marker")
        let loose = "1. a\n\n1. b\n\nTail\n"
        check(loose, "1. a\n\n1. b\n\n".count, "once the next line arrives the list ends where it really ends")
        check("> q\n\n>", 0, "a half-arrived quote marker still continues the quote")
        let holds = StreamingBoundaryProbe.halfMarkerHolds - holdsBefore
        checks.append(["name": "the half-arrived marker rule was reached (\(holds) holds, expected 5)", "passed": holds == 5])
        checks += richAudit()
        return checks
    }

    /// 2026-10-09：照 App 出字时的做法离线切一遍——每放出 step 个字扫一次边界（同一个 `safePrefixEnd`、
    /// 同样每次最多看 16,384 个 UTF-16），切下来的每段用同一个解析器解析。看两件事：
    /// - 每个切口两边"分开解析 = 合起来解析"吗？不等就是切错了，按切的时候空行后面那半行分类；
    /// - 拼起来的块和整篇解析的前几块一样吗？一样，结束时才走"只追加"，不整篇换掉。
    /// 输入是 sse-stress-server.py 的 synthetic_rich_answer 生成的合成正文（tests/Fixtures，开发自写）。
    struct AuditResult {
        var step: Int
        var fragments = 0
        var halfMarker = 0
        var closeInContainer = 0
        var other = 0
        var prefixMatches = false
        var wholeBlocks = 0
        var samples: [String] = []
        var bad: Int { halfMarker + closeInContainer + other }
    }

    static func audit(_ source: String, step: Int) -> AuditResult {
        var result = AuditResult(step: step)
        let characters = Array(source)
        var committed = 0, displayed = 0
        var fragments: [String] = [], deciders: [String] = []
        while displayed < characters.count {
            displayed = min(characters.count, displayed + step)
            let pending = String(characters[committed..<displayed])
            let bounded = pending.prefix(upToUTF16Count: 16_384)
            let safe = StreamingMarkdownBoundary.safePrefixEnd(in: bounded)
            guard safe > 0 else { continue }
            fragments.append(String(characters[committed..<(committed + safe)]))
            deciders.append(String(bounded.dropFirst(safe)))
            committed += safe
        }
        result.fragments = fragments.count
        let parsed = fragments.map(RichMarkdownParser.parseSafely)
        let incremental = parsed.flatMap { $0 }
        let whole = RichMarkdownParser.parseSafely(source)
        result.wholeBlocks = whole.count
        result.prefixMatches = incremental.count <= whole.count && zip(incremental, whole).allSatisfy { $0 == $1 }
        func isHalfMarker(_ text: String) -> Bool {
            guard !text.contains(where: \.isNewline) else { return false }
            let content = text.drop { $0 == " " }
            guard text.count - content.count <= 3 else { return false }
            if content == "-" || content == "+" || content == "*" { return true }
            let digits = content.prefix { $0.isNumber }
            let rest = content.dropFirst(digits.count)
            return !digits.isEmpty && (rest.isEmpty || rest == "." || rest == ")")
        }
        // 切口在空行处（切下来的这段以空行结尾）才可能是"编号只到一半"那种；切在代码块、块公式收尾那一行的不算。
        func endsWithBlankLine(_ text: String) -> Bool {
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            return lines.count >= 2 && lines[lines.count - 2].allSatisfy { $0 == " " || $0 == "\t" }
        }
        func closesInsideContainer(_ before: String, _ after: String) -> Bool {
            let last = before.split(separator: "\n").last.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            let closes = last.hasPrefix("```") || last.hasPrefix("~~~") || last.hasSuffix("$$") || last == "\\]"
            let next = after.split(separator: "\n").first ?? ""
            return closes && (next.hasPrefix(" ") || next.hasPrefix(">")
                || next.first.map { "-*+".contains($0) || $0.isNumber } == true)
        }
        for index in 0..<max(0, fragments.count - 1) {
            let merged = RichMarkdownParser.parseSafely(fragments[index] + fragments[index + 1])
            guard merged != parsed[index] + parsed[index + 1] else { continue }
            if isHalfMarker(deciders[index]), endsWithBlankLine(fragments[index]) {
                result.halfMarker += 1
            } else if closesInsideContainer(fragments[index], fragments[index + 1]) {
                result.closeInContainer += 1
            } else {
                result.other += 1
            }
            if result.samples.count < 3 {
                result.samples.append(String(fragments[index].suffix(50)) + "‖" + String(fragments[index + 1].prefix(50))
                                      + " ⟨scanned after the cut: " + String(deciders[index].prefix(12)) + "⟩")
            }
        }
        return result
    }

    static func richAudit() -> [[String: Any]] {
        var checks: [[String: Any]] = []
        func describe(_ r: AuditResult) -> [String: Any] {
            var row: [String: Any] = ["step": r.step, "fragments": r.fragments, "halfMarker": r.halfMarker]
            row["closeInContainer"] = r.closeInContainer
            row["other"] = r.other
            row["prefixMatches"] = r.prefixMatches
            row["wholeBlocks"] = r.wholeBlocks
            row["samples"] = r.samples
            return row
        }
        func add(_ name: String, _ passed: Bool, _ runs: [AuditResult]) {
            checks.append(["name": name, "passed": passed, "runs": runs.map(describe)])
        }
        let steps = [1, 2, 3, 4, 6, 9, 13, 24, 42]
        let started = CACurrentMediaTime()
        let current = steps.map { audit(streamingRichAuditSource, step: $0) }
        let size = streamingRichAuditSource.count
        let badCuts = current.map(\.bad)
        let cleanCuts = current.allSatisfy { $0.bad == 0 && $0.fragments > 20 }
        add("rich audit: cutting a \(size)-character answer the way streaming does never splits anything"
            + " the whole parse keeps together (bad cuts per step \(badCuts))", cleanCuts, current)
        let kept = current.filter(\.prefixMatches).count
        add("rich audit: every step ends with the streamed blocks equal to the start of the whole parse"
            + " (\(kept)/\(current.count))", kept == current.count, [])
        // 同一份编译退回改之前：同样的切法必须切错，证明上面那两条测得到这个问题（技术原则第 66 条）。
        StreamingBoundaryProbe.oldRule = true
        let old = steps.map { audit(streamingRichAuditSource, step: $0) }
        StreamingBoundaryProbe.oldRule = false
        let oldHalf = old.map(\.halfMarker)
        let oldKept = old.filter(\.prefixMatches).count
        let oldOnlyHalf = old.allSatisfy { $0.closeInContainer == 0 && $0.other == 0 }
        let oldCaught = old.contains { $0.halfMarker > 0 } && oldKept < old.count && oldOnlyHalf
        add("rich audit A/B: the old rule does split lists at a half-arrived marker"
            + " (half-marker cuts per step \(oldHalf), prefix kept \(oldKept)/\(old.count))", oldCaught, old)
        // 已知的另一种（没改，等用户定）：列表项里夹代码块或块公式，代码块一结束就切开。只记录。
        let hazards = [3, 9, 24].map { audit(streamingRichHazardSource, step: $0) }
        let hazardHalf = hazards.map(\.halfMarker)
        let hazardClose = hazards.map(\.closeInContainer)
        let hazardOther = hazards.map(\.other)
        add("diagnostic: rich audit with hazards: half-marker cuts \(hazardHalf),"
            + " cuts after a code/math block inside a list \(hazardClose), other cuts \(hazardOther)",
            hazards.allSatisfy { $0.halfMarker == 0 && $0.other == 0 }, hazards)
        let seconds = Double(Int((CACurrentMediaTime() - started) * 10)) / 10
        checks.append(["name": "diagnostic: rich audit took \(seconds)s", "passed": true])
        return checks
    }
}

/// 2026-10-09 第 24 条第 2 项：只在回归副本里有。prepare-presentation-regressions.mjs 把 `holdsHalfMarker()`
/// 接进"空行后面那半行还可能是列表编号，先不下结论"那条分支的条件里（只计数、不改行为）。
/// `oldRule` 为真时退回改之前（直接在空行处切），同一份编译新旧对照；WENXIA_AB 含 oldListBoundary 时一开始就是旧做法。
enum StreamingBoundaryProbe {
    nonisolated(unsafe) static var halfMarkerHolds = 0
    nonisolated(unsafe) static var oldRule = (ProcessInfo.processInfo.environment["WENXIA_AB"] ?? "")
        .split(separator: ",").contains("oldListBoundary")

    static func holdsHalfMarker() -> Bool {
        halfMarkerHolds += 1
        return !oldRule
    }
}

/// 2026-10-09 问题清单第 36 条：只在回归副本里有。prepare-presentation-regressions.mjs 接在
/// `compactFadingSegmentsThrottled` 里：门槛到了、却没有字淡入完、什么都没发布的次数（改后这时不清零计数）。
/// `oldRule` 为真时退回改之前（门槛一到就清零）；WENXIA_AB 含 oldFadeGate 时一开始就是旧做法。
enum RevealGateProbe {
    nonisolated(unsafe) static var slotsKept = 0
    nonisolated(unsafe) static var oldRule = (ProcessInfo.processInfo.environment["WENXIA_AB"] ?? "")
        .split(separator: ",").contains("oldFadeGate")
}

/// 2026-10-09 问题清单第 37 条：只在回归副本里有。prepare-presentation-regressions.mjs 把"能不能只换正在写的一段"的
/// 最后两条换成 `accepts`：`withAdvance` 数补全时屏幕又多放了字、照样只换一段的次数（新分支走到过）；
/// `oldRule` 为真时退回改之前（显示的字数必须没变）；WENXIA_AB 含 oldTailRepair 时一开始就是旧做法。
enum TailRepairProbe {
    nonisolated(unsafe) static var withAdvance = 0
    nonisolated(unsafe) static var oldRule = (ProcessInfo.processInfo.environment["WENXIA_AB"] ?? "")
        .split(separator: ",").contains("oldTailRepair")

    static func accepts(displayed: Int, received: Int, pending: Int, committed: Int) -> Bool {
        if oldRule { return pending == displayed - committed }
        guard displayed >= received, pending == received - committed else { return false }
        if displayed > received { withAdvance += 1 }
        return true
    }
}

/// 2026-10-09 列表里夹代码块（结束时卡一下）：只在回归副本里有。prepare-presentation-regressions.mjs 接在
/// `commitCompletedDocument` 重分页那一行：结束核对后有几页和核对前一模一样（沿用）、几页是新的；
/// `oldRule` 为真时不沿用原来每页的起点（退回贪心重分）；WENXIA_AB 含 oldPageRegroup 时一开始就是旧做法。
enum PageAnchorProbe {
    nonisolated(unsafe) static var keptPages = 0
    nonisolated(unsafe) static var newPages = 0
    nonisolated(unsafe) static var oldRule = (ProcessInfo.processInfo.environment["WENXIA_AB"] ?? "")
        .split(separator: ",").contains("oldPageRegroup")

    fileprivate static func note(before: [StableMarkdownPage], after: [StableMarkdownPage]) {
        let previous = Set(before.map(\.ids))
        for page in after {
            if previous.contains(page.ids) { keptPages += 1 } else { newPages += 1 }
        }
    }
}
