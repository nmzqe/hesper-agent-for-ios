// Appended only to a temporary copy of MessageBubble.swift by the regression script.
@MainActor
enum CompletedPresentationRegression {
    private static var checks: [[String: Any]] = []
    private static var started = false

    static func run() async {
        guard !started else { return }
        started = true
        let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        do {
            checks += StreamingBoundaryRegression.run()
            try await streamingBoundaryChecks()
            await endOfAnswerDropDiagnostics()
            await revealStartDelayChecks()
            await shownGraphemeCompletionChecks()
            await completionPageRegroupChecks()
            try await parserChecks()
            cjkEmphasisChecks()
            pageChecks()
            try await formulaChecks()
            checks += await ScrollStabilityRegression.run()
            try await visualChecks(directory: directory)
            checks += try await CompletedScrollRegression.run(directory: directory)
        } catch {
            check(false, "unexpected error: \(error)")
        }
        let failed = checks.filter { $0["passed"] as? Bool == false }.count
        let result: [String: Any] = [
            "checks": checks, "passed": checks.count - failed, "failed": failed,
            "method": "Actual production sources in an isolated simulator app; gesture flags injected for deterministic controller cases; no live model API or device-performance claim."
        ]
        let data = try! JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
        try! data.write(to: directory.appendingPathComponent("presentation-results.json"))
        print("PRESENTATION_REGRESSIONS: \(checks.count - failed)/\(checks.count)")
    }

    private static func check(_ value: Bool, _ name: String) {
        checks.append(["name": name, "passed": value])
    }

    private static func settle(_ milliseconds: UInt64 = 100) async {
        try? await Task.sleep(nanoseconds: milliseconds * 1_000_000)
    }

    private static func complete(_ parser: IncrementalMarkdownParseModel, source: String,
                                 generation: UInt64 = 1, revision: UInt64 = 1) async throws {
        parser.submitCompletion(generation: generation, source: source,
                                characterCount: source.count, sourceMutationRevision: revision)
        for _ in 0..<100 {
            if parser.presentation.committedCharacterCount == source.count,
               parser.presentation.pendingText.isEmpty,
               parser.presentation.renderBlocks.map(\.block) == RichMarkdownParser.parseSafely(source) { return }
            await settle(20)
        }
        throw NSError(domain: "CompletionTimeout", code: 1)
    }

    /// 中文加粗（2026-10-13，问题清单第 49 条）：`**` 挨着中文标点时也要认出来；
    /// 代码里的、英文的、单独的星号照旧，看不见的分隔不能留在显示的字里。
    private static func cjkEmphasisChecks() {
        func shape(_ values: [RichMarkdownInline]) -> String {
            values.map { value -> String in
                switch value {
                case .text(let text): return text
                case .code(let text): return "`\(text)`"
                case .strong(let children): return "<b>\(shape(children))</b>"
                case .emphasis(let children): return "<i>\(shape(children))</i>"
                case .link(_, _, let children): return "<a>\(shape(children))</a>"
                case .math(let math): return "$\(math.latex)$"
                default: return "?"
                }
            }.joined()
        }
        func rendered(_ source: String) -> String {
            RichMarkdownParser.parseSafely(source).map { block -> String in
                if case .paragraph(let content) = block { return shape(content) }
                return "?"
            }.joined(separator: "|")
        }
        let cases: [(String, String, String)] = [
            ("这张**“示例”整页的内容**，不只", "这张<b>“示例”整页的内容</b>，不只", "opening before CJK quote"),
            ("这是**“示例”**整页", "这是<b>“示例”</b>整页", "opening and closing around CJK quotes"),
            ("见**（注释）**后面", "见<b>（注释）</b>后面", "full-width parentheses"),
            ("读**《声速测量》**这本", "读<b>《声速测量》</b>这本", "title marks"),
            ("这张*“示例”*整页", "这张<i>“示例”</i>整页", "single star opening before quote"),
            ("这张__“示例”整页__，不只", "这张<b>“示例”整页</b>，不只", "underscore opening before quote"),
            ("前面**加粗**后面", "前面<b>加粗</b>后面", "plain CJK bold unchanged"),
            ("前面 **“加粗”** 后面", "前面 <b>“加粗”</b> 后面", "spaced bold unchanged"),
            ("foo**bar**baz", "foo<b>bar</b>baz", "ASCII intraword bold unchanged"),
            ("foo**\"bar\"**baz", "foo**\"bar\"**baz", "ASCII quote case stays CommonMark"),
            ("2**8 和 a ** b", "2**8 和 a ** b", "unpaired stars stay literal"),
            ("写成 `这张**“示例”**整页` 就行", "写成 `这张**“示例”**整页` 就行", "inline code keeps raw stars"),
            ("这张\\**“示例”**整页", "这张**“示例”**整页", "escaped star stays literal"),
            ("前**　加粗**后", "前**　加粗**后", "ideographic space is whitespace"),
            ("看[这张**“示例”**图](https://a.example/x**y**)吧", "看<a>这张<b>“示例”</b>图</a>吧", "link label fixed, destination untouched"),
            // 第 103 条（10-29）：链接、网址两边的加粗。
            ("请看**[加粗链接](https://example.com/b1)**这里。", "请看<b><a>加粗链接</a></b>这里。", "bold link between CJK"),
            ("**[链接](https://example.com/a)**说明", "<b><a>链接</a></b>说明", "bold link at line start"),
            ("请看[**里面加粗**](https://example.com/b2)这里。", "请看<a><b>里面加粗</b></a>这里。", "bold inside link"),
            ("请看 **[空格加粗](https://example.com/b4)** 这里。", "请看 <b><a>空格加粗</a></b> 这里。", "spaced bold link unchanged"),
            ("网址是**https://example.com/b3**。", "网址是<b><a>https://example.com/b3</a></b>。", "bold bare URL"),
            ("网址https://example.com/cn后面是中文。", "网址<a>https://example.com/cn</a>后面是中文。", "bare URL stops before CJK"),
            // 第 89 条（10-26 用户截图："上网搜索一下 deepseek的官网"那条，`**https://www.deepseek.com/**，` 星号露着）：网址以 `/` 结尾、后面跟全角逗号。
            ("官网是 **https://www.deepseek.com/**，可以直接打开。", "官网是 <b><a>https://www.deepseek.com/</a></b>，可以直接打开。", "bold URL ending in slash before CJK comma"),
            ("官网是**https://www.deepseek.com/**，可以直接打开。", "官网是<b><a>https://www.deepseek.com/</a></b>，可以直接打开。", "bold URL ending in slash, no space"),
            ("官网：**https://www.deepseek.com/**", "官网：<b><a>https://www.deepseek.com/</a></b>", "bold URL at end of line"),
            ("见**`代码`和说明**后面", "见<b>`代码`和说明</b>后面", "bold across inline code"),
            // 第 150 条（11-02 用户截图"App起名求建议"，deepseek-flash 原文）：一行几个纯英文加粗跟着全角括号，原来只有最后一个加粗。
            ("**Vero**（真）、**Ansa**（把手）、**Ordo**（秩序）、**Luma**",
             "<b>Vero</b>（真）、<b>Ansa</b>（把手）、<b>Ordo</b>（秩序）、<b>Luma</b>", "several ASCII bolds before full-width parentheses"),
            ("**Steward**（管家，照看但不占有）、**Herald**（传令）、**Verger**、**Keeper**",
             "<b>Steward</b>（管家，照看但不占有）、<b>Herald</b>（传令）、<b>Verger</b>、<b>Keeper</b>", "ASCII bolds then bolds without notes"),
            ("**Sonnet** —— Opus 那个位置，**Alma** 也行", "<b>Sonnet</b> —— Opus 那个位置，<b>Alma</b> 也行", "ASCII bold, CJK text, another bold"),
            ("**Vero**（真）、**咏叹**（清冷）", "<b>Vero</b>（真）、<b>咏叹</b>（清冷）", "ASCII bold then CJK bold"),
            ("*Vero*（真）、*Ansa*（把手）", "<i>Vero</i>（真）、<i>Ansa</i>（把手）", "several ASCII italics before full-width parentheses"),
        ]
        for (source, expected, name) in cases {
            let actual = rendered(source)
            check(actual == expected, "cjk emphasis: \(name)")
            if actual != expected { print("CJK_EMPHASIS_MISMATCH \(name): \(actual)") }
        }
        let multiline = rendered("第一行**“甲”**\n```\n这张**“示例”**整页\n```")
        check(!multiline.contains("WENXIACJKSEPARATOR"), "cjk emphasis: separator never shown")
    }

    private static func parserChecks() async throws {
        CompletedMarkdownPresentationCache.clear()
        let identity = CompletedMarkdownIdentity(sessionID: UUID(), streamID: UUID(), sourceID: UUID())
        let text = "# Stable heading\n\nFirst **paragraph**.\n\n- One\n- Two\n\n$$\\frac{1}{2}$$\n"
        let parser = IncrementalMarkdownParseModel(identity: identity)
        try await complete(parser, source: text)
        let before = parser.presentation.renderBlocks.map(\.id)
        check(!before.isEmpty, "completed content has stable block identities")
        parser.stop()
        let restored = IncrementalMarkdownParseModel(identity: identity, initialSource: text)
        check(restored.presentation.renderBlocks.map(\.id) == before, "new owner immediately restores the completed surface")
        restored.resetForNewGeneration(3)
        try await complete(restored, source: text, generation: 3)
        check(restored.presentation.renderBlocks.map(\.id) == before, "remount generation preserves block IDs")
        restored.submitCompletion(generation: 1, source: "stale", characterCount: 5, sourceMutationRevision: 1)
        await settle()
        check(restored.presentation.renderBlocks.map(\.id) == before, "late older generation cannot roll back a completed document")

        let edited = text.replacingOccurrences(of: "First", with: "Other")
        let mismatch = IncrementalMarkdownParseModel(identity: identity, initialSource: edited)
        check(mismatch.presentation.renderBlocks.isEmpty, "same-length edited source misses the completed cache")
        try await complete(restored, source: edited, generation: 3, revision: 2)
        let after = restored.presentation.renderBlocks
        check(after.first?.id == before.first, "unchanged heading retains identity after a sibling edit")
        check(after[1].id != before[1], "edited block receives a fresh identity and measurement")
        check(after.last?.id == before.last, "unchanged formula retains identity after a sibling edit")
        let otherVariant = CompletedMarkdownIdentity(sessionID: identity.sessionID, streamID: identity.streamID, sourceID: UUID())
        check(IncrementalMarkdownParseModel(identity: otherVariant, initialSource: text).presentation.renderBlocks.isEmpty,
              "another answer variant never borrows a stale completed surface")

        let live = IncrementalMarkdownParseModel()
        let reveal = StreamingRevealModel()
        let prefix = "# Prefix\n\nParagraph stays.\n\n[link][target]\n\n"
        reveal.update(target: prefix, revealsImmediately: true)
        live.submitDisplayed(generation: reveal.presentation.generation,
                             displayedCharacterCount: reveal.presentation.displayedCharacterCount,
                             sourceMutationRevision: reveal.presentation.sourceMutationRevision, source: reveal)
        await settle(300)
        let liveBefore = live.presentation.renderBlocks
        check(liveBefore.count >= 2, "live stream commits closed blocks before completion")
        let terminal = prefix + "[target]: https://example.com\n\nLast paragraph."
        try await complete(live, source: terminal, generation: reveal.presentation.generation,
                           revision: reveal.presentation.sourceMutationRevision)
        check(live.presentation.renderBlocks.first?.id == liveBefore.first?.id,
              "completion with cross-block reference semantics retains an unaffected prefix")
        check(live.presentation.renderBlocks.map(\.block) == RichMarkdownParser.parseSafely(terminal),
              "terminal AST still resolves cross-block Markdown references")
        live.stop()
        reveal.stop()

        let race = IncrementalMarkdownParseModel()
        race.submitCompletion(generation: 1, source: String(repeating: "old **text**\n\n", count: 1000),
                              characterCount: 1, sourceMutationRevision: 1)
        try await complete(race, source: "New terminal source", generation: 2, revision: 2)
        await settle(200)
        check(race.presentation.renderBlocks.map(\.block) == RichMarkdownParser.parseSafely("New terminal source"),
              "superseded async completion cannot publish its old result")
        race.stop()

        let sample = parser.presentation
        for index in 0..<85 {
            let key = CompletedMarkdownIdentity(sessionID: UUID(), streamID: UUID(), sourceID: UUID())
            CompletedMarkdownPresentationCache.insert(sample, source: "entry \(index)", for: key)
        }
        check(CompletedMarkdownPresentationCache.value(for: identity, source: edited) != nil,
              "completed presentation memory now retains more than the former eighty entries")
        CompletedMarkdownPresentationCache.insert(sample, source: text, for: identity)
        await PresentationArchiveStore.shared.flush()
        CompletedMarkdownPresentationCache.clear()
        await CompletedMarkdownPresentationCache.restore(identity: identity, source: text)
        check(CompletedMarkdownPresentationCache.value(for: identity, source: text)?.presentation.renderBlocks.map(\.id) == sample.renderBlocks.map(\.id),
              "memory pressure can restore the completed document and stable identities from disk")
    }

    private static func streamingBoundaryChecks() async throws {
        func submit(_ text: String, to parser: IncrementalMarkdownParseModel, reveal: StreamingRevealModel) {
            reveal.update(target: text, revealsImmediately: true)
            parser.submitDisplayed(generation: reveal.presentation.generation,
                                   displayedCharacterCount: reveal.presentation.displayedCharacterCount,
                                   sourceMutationRevision: reveal.presentation.sourceMutationRevision, source: reveal)
        }
        let source = #"$$\int_0^{\pi/2}\sin^n x\,dx=\begin{cases}\dfrac{(n-1)!!}{n!!}\cdot\dfrac\pi2,& n\text{偶}\\[2mm]\dfrac{(n-1)!!}{n!!},& n\text{奇}\end{cases}$$"# + "\n\n**Geometry**\n\n| Name | Value |\n| --- | --- |\n| Area | 1 |\n\n"
        for newline in ["\n", "\r\n"] {
            let text = source.replacingOccurrences(of: "\n", with: newline)
            let parser = IncrementalMarkdownParseModel()
            let reveal = StreamingRevealModel()
            // Both submissions happen inside one scan interval; no more network
            // packets or completion event follow the closing delimiter.
            submit("$$x", to: parser, reveal: reveal)
            submit("$$x$$" + newline, to: parser, reveal: reveal)
            await settle(250)
            check(parser.presentation.committedCharacterCount == ("$$x$$" + newline).count,
                  "throttled closure commits without another packet: \(newline == "\n" ? "LF" : "CRLF")")
            parser.stop()
            reveal.stop()

            let screenshotParser = IncrementalMarkdownParseModel()
            let screenshotReveal = StreamingRevealModel()
            let split = text.range(of: #"\\[2mm]"#)!.lowerBound
            submit(String(text[..<split]) + "\\", to: screenshotParser, reveal: screenshotReveal)
            check(screenshotParser.presentation.renderBlocks.isEmpty, "unfinished cases formula is not prematurely rendered")
            submit(text, to: screenshotParser, reveal: screenshotReveal)
            await settle(350)
            let blocks = screenshotParser.presentation.renderBlocks.map(\.block)
            check(blocks == RichMarkdownParser.parseSafely(text) && screenshotParser.presentation.pendingText.isEmpty,
                  "closed cases formula, bold paragraph and table render while the answer is still streaming")
            let formula = blocks.compactMap { block -> RichMarkdownMath? in
                if case .mathBlock(let math) = block { return math }; return nil
            }.first
            if let formula {
                let rendered = await BlockMathRenderer.render(request: FormulaRenderRequest(
                    source: formula.latex, fontSize: 19, color: .black, scale: 2, display: true
                ))
                check(rendered != nil, "screenshot-like cases syntax reaches and passes the native formula renderer")
            } else {
                check(false, "screenshot-like source produces a display-math block")
            }
            screenshotParser.stop()
            screenshotReveal.stop()
        }
        let stopped = IncrementalMarkdownParseModel()
        let stoppedReveal = StreamingRevealModel()
        submit("$$x", to: stopped, reveal: stoppedReveal)
        submit("$$x$$\n", to: stopped, reveal: stoppedReveal)
        stopped.stop()
        await settle(150)
        check(stopped.presentation.renderBlocks.isEmpty, "detaching a row cancels a pending boundary wakeup")
        stoppedReveal.stop()

        // 2026-10-09 第 24 条第 2 项：真模型。字放到下一项编号的一半时停一下（扫描正好在这时跑），
        // 再放完。改后前半个列表不能先被切走，出字时的块要和整篇解析一样；退回改之前时同一组必须对不上，
        // 证明这组测得到这个问题（技术原则第 66 条）。
        let halfMarkerCases: [(name: String, partial: String, full: String)] = [
            ("loose numbered list", "1. a\n\n2. b\n\n3", "1. a\n\n2. b\n\n3. c\n\nTail\n\n"),
            ("loose bullet list", "- a\n\n- b\n\n-", "- a\n\n- b\n\n- c\n\nTail\n\n"),
            ("two numbered lists one blank apart", "1. x\n2. y\n\n1.", "1. x\n2. y\n\n1. z\n2. w\n\nTail\n\n"),
        ]
        for oldRule in [false, true] {
            StreamingBoundaryProbe.oldRule = oldRule
            for item in halfMarkerCases {
                let parser = IncrementalMarkdownParseModel()
                let reveal = StreamingRevealModel()
                submit(item.partial, to: parser, reveal: reveal)
                await settle(250)
                submit(item.full, to: parser, reveal: reveal)
                await settle(350)
                let blocks = parser.presentation.renderBlocks.map(\.block)
                let whole = RichMarkdownParser.parseSafely(item.full)
                if oldRule {
                    check(!blocks.isEmpty && blocks != whole,
                          "A/B: the old rule splits the \(item.name) when it pauses on a half-arrived marker (\(blocks.count) blocks vs \(whole.count))")
                } else {
                    check(blocks == whole && parser.presentation.pendingText.isEmpty,
                          "\(item.name): pausing on a half-arrived marker keeps one list, same as the whole parse (\(blocks.count) blocks)")
                }
                parser.stop()
                reveal.stop()
            }
        }
        StreamingBoundaryProbe.oldRule = false
    }

    private static func formulaChecks() async throws {
        BlockMathRenderer.clear()
        let request = FormulaRenderRequest(source: #"\frac{x^2+1}{\sqrt{y}}"#, fontSize: 19,
                                           color: .black, scale: 2, display: true)
        check(BlockMathRenderer.cached(request: request) == nil, "cold formula has no fake cached image")
        let rendered = await BlockMathRenderer.render(request: request)
        let cached = BlockMathRenderer.cached(request: request)
        check(rendered != nil && cached?.image === rendered?.image, "formula remount synchronously reuses the actual image")
        check(cached?.size == rendered?.size && (cached?.size.height ?? 0) > 10,
              "formula remount reuses its exact measured size")
        let large = FormulaRenderRequest(source: request.source, fontSize: 28, color: .black, scale: 2, display: true)
        let dark = FormulaRenderRequest(source: request.source, fontSize: 19, color: .white, scale: 2, display: true)
        check(BlockMathRenderer.cached(request: large) == nil && BlockMathRenderer.cached(request: dark) == nil,
              "formula cache separates font size and appearance")
        check(BlockMathRenderer.cachedSize(request: dark) == rendered?.size && BlockMathRenderer.cachedSize(request: large) == nil,
              "formula geometry survives a theme change and separates font sizes")
        for index in 0..<205 {
            _ = await BlockMathRenderer.render(request: FormulaRenderRequest(source: "x_{\(index)}", fontSize: 19,
                    color: .black, scale: 2, display: true))
        }
        check(BlockMathRenderer.cached(request: request) == nil && BlockMathRenderer.cachedSize(request: request) == rendered?.size,
              "formula image eviction retains the exact layout geometry")
        let evictedHost = UIHostingController(rootView: MarkdownMathBlock(math: RichMarkdownMath(
            latex: request.source, source: "$$" + request.source + "$$", isDisplay: true)))
        let evictedHeight = evictedHost.sizeThatFits(in: CGSize(width: 390, height: 2000)).height
        check(abs(evictedHeight - ((rendered?.size.height ?? 0) + 24)) < 0.5,
              "evicted formula reserves its real height before asynchronous raster loading")
        let largeResult = await BlockMathRenderer.render(request: large)
        check((largeResult?.size.height ?? 0) > (rendered?.size.height ?? 0), "font change produces a newly measured formula")
        BlockMathRenderer.clear()
        check(BlockMathRenderer.cached(request: request) == nil, "formula presentation memory can be reclaimed")
        await PresentationArchiveStore.shared.flush()
        _ = await BlockMathRenderer.render(request: request)
        check(BlockMathRenderer.cachedSize(request: request) == rendered?.size, "formula geometry restores asynchronously after memory cleanup")
    }

    private static func pageChecks() {
        let blocks = (0..<260).map { _ in StableMarkdownBlock(id: UUID(), block: .paragraph([.text("already complete")])) }
        let pages = StableMarkdownPage.pages(blocks)
        check(pages.map { $0.blocks.count } == [128, 128, 4], "rich message materialization stays bounded")
        check(pages.flatMap(\.blocks).map(\.id) == blocks.map(\.id), "page grouping preserves every block in source order")
        let partial = StableMarkdownPage.pages(Array(blocks.prefix(129)))
        check(partial.map(\.id) == Array(pages.prefix(2)).map(\.id) && partial[0].blocks.map(\.id) == pages[0].blocks.map(\.id),
              "appending blocks preserves existing page and block identities")
        let large = (0..<3).map { _ in StableMarkdownBlock(id: UUID(), block: .paragraph([.text(String(repeating: "x", count: 16_000))])) }
        check(StableMarkdownPage.pages(large).count == 3, "text budget limits eagerly materialized runs")
        let dense = StableMarkdownBlock(id: UUID(), block: .paragraph(Array(repeating: .text("x"), count: 1_025)))
        check(StableMarkdownPage.pages([dense, blocks[0]]).count == 2, "node budget isolates dense rich blocks")
        streamedPageChecks()
    }

    /// 2026-10-08 第 24 条：分页放进解析结果（`IncrementalMarkdownPresentation.pages`），和块列表同一次发布一起换，
    /// 追加时只重排最后一页。一块一块、几块一起、跨过每页 128 块、文字上限和节点上限地往上加，每一步都要和整篇重分
    /// 一模一样；再数追加时一共过了多少块（`PageGroupingProbe`，回归副本里才有），证明没有每次整篇重分。
    private static func streamedPageChecks() {
        let short: RichMarkdownBlock = .paragraph([.text("streamed block")])
        let long: RichMarkdownBlock = .paragraph([.text(String(repeating: "y", count: 9_000))])
        let dense: RichMarkdownBlock = .paragraph(Array(repeating: .text("z"), count: 300))
        var streamed = IncrementalMarkdownPresentation.empty
        var appended: [StableMarkdownBlock] = []
        var chunkID: UInt64 = 0
        var appends = 0, grouped = 0, wholeRegroupCost = 0
        var sameAsWhole = true
        func add(_ blocks: [RichMarkdownBlock]) {
            let chunk = IncrementalMarkdownChunk(id: chunkID, blocks: blocks)
            chunkID += 1
            let counted = PageGroupingProbe.blocks
            streamed.extend(with: chunk)
            grouped += PageGroupingProbe.blocks - counted
            appends += 1
            appended += chunk.renderBlocks
            wholeRegroupCost += appended.count
            sameAsWhole = sameAsWhole && streamed.pages.map(\.ids) == StableMarkdownPage.pages(appended).map(\.ids)
        }
        for _ in 0..<1_000 { add([short]) }
        add(Array(repeating: short, count: 200))
        for _ in 0..<3 { add([long]) }
        for _ in 0..<4 { add([dense]) }
        add([short, long, dense, short])
        let pageCount = streamed.pages.count
        check(sameAsWhole && pageCount > 8,
              "streamed pages: appending chunks matches a full regroup at every step (\(appends) appends, \(appended.count) blocks, \(pageCount) pages)")
        // 每次追加最多重排最后一页（≤128 块）加新块；每次整篇重分的话是 wholeRegroupCost。
        check(grouped <= 128 * appends + appended.count && grouped * 4 < wholeRegroupCost,
              "streamed pages: appending regroups only the last page (\(grouped) blocks grouped; a full regroup each time would be \(wholeRegroupCost))")

        // 整篇结果到了以后按整篇结果分（沿用原来每页的起点），页里正好是整篇的块、顺序不变；之后再追加的块不在显示的
        // 块里，也不进分页。
        let whole = Array(appended.reversed())
        let streamedPages = streamed.pages
        streamed.complete(with: whole, keepingStartsOf: streamedPages)
        let completedIDs = StableMarkdownPage.pages(whole, keepingStartsOf: streamedPages).map(\.ids)
        let completedPages = streamed.pages.map(\.ids) == completedIDs && completedIDs.flatMap { $0 } == whole.map(\.id)
        streamed.extend(with: IncrementalMarkdownChunk(id: chunkID, blocks: [short]))
        let ignoresLateChunk = streamed.pages.map(\.ids) == completedIDs
        check(completedPages && ignoresLateChunk,
              "streamed pages: a whole-document result is grouped from its own blocks and later chunks stay out of the pages")
        var replaced = IncrementalMarkdownPresentation.empty
        let first = IncrementalMarkdownChunk(id: 0, blocks: Array(repeating: short, count: 130))
        let second = IncrementalMarkdownChunk(id: 1, blocks: [long, dense])
        replaced.replaceChunks([first, second])
        check(replaced.pages.map(\.ids) == StableMarkdownPage.pages(first.renderBlocks + second.renderBlocks).map(\.ids)
              && IncrementalMarkdownPresentation.empty.pages.isEmpty,
              "streamed pages: replacing every chunk regroups the new blocks; an empty presentation has no pages")
    }

    private static func visualChecks(directory: URL) async throws {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        let identity = CompletedMarkdownIdentity(sessionID: UUID(), streamID: UUID(), sourceID: UUID())
        let source = "# Layout stability\n\nAn already completed paragraph with **bold text**, a link to [example](https://example.com), and multiple lines for width measurement.\n\n- First stable item\n- Second item with a longer sentence\n\n> A completed quotation stays in place.\n\n$$\\frac{x^2+1}{\\sqrt{y}}$$\n\n| Name | Value |\n| --- | --- |\n| Width | 390 |\n| Scale | 2 |\n"
        let parser = IncrementalMarkdownParseModel(identity: identity)
        try await complete(parser, source: source)
        let host = UIHostingController(rootView: visualSurface(parser.presentation, sessionID: identity.sessionID))
        window.rootViewController = host
        window.makeKeyAndVisible()
        await settle(500)
        host.view.layoutIfNeeded()
        let first = host.sizeThatFits(in: CGSize(width: 390, height: 4000))
        let remount = IncrementalMarkdownParseModel(identity: identity, initialSource: source)
        host.rootView = visualSurface(remount.presentation, sessionID: identity.sessionID)
        host.view.layoutIfNeeded()
        let next = host.sizeThatFits(in: CGSize(width: 390, height: 4000))
        check(abs(first.height - next.height) < 1, "completed rich-content remount keeps its height")
        try snapshot(window, to: directory.appendingPathComponent("completed-light.png"))
        host.overrideUserInterfaceStyle = .dark
        window.overrideUserInterfaceStyle = .dark
        await settle(300)
        try snapshot(window, to: directory.appendingPathComponent("completed-dark.png"))

        let paragraph = StableMarkdownBlock(id: UUID(), block: .paragraph([.text(String(repeating: "Measured text wraps correctly. ", count: 12))]))
        let measureHost = UIHostingController(rootView: StableMarkdownBlockView(item: paragraph, sessionID: identity.sessionID))
        let narrow = measureHost.sizeThatFits(in: CGSize(width: 220, height: 4000))
        let wide = measureHost.sizeThatFits(in: CGSize(width: 600, height: 4000))
        let narrowAgain = measureHost.sizeThatFits(in: CGSize(width: 220, height: 4000))
        check(narrow.height > wide.height && abs(narrow.height - narrowAgain.height) < 0.5,
              "text measurements separate widths and reuse a matching width")
        let larger = UIHostingController(rootView: StableMarkdownBlockView(item: paragraph, sessionID: identity.sessionID).dynamicTypeSize(.accessibility3))
        check(larger.sizeThatFits(in: CGSize(width: 220, height: 8000)).height > narrow.height,
              "dynamic type invalidates the old text height")
        let completedID = UUID()
        let makeMessage = {
            StreamingMarkdownMessageText(messageID: completedID, text: source,
                                         sessionID: identity.sessionID, isFinishing: true)
                .padding(16)
        }
        let messageHost = UIHostingController(rootView: makeMessage())
        window.rootViewController = messageHost
        await settle(700)
        messageHost.view.layoutIfNeeded()
        let messageHeight = messageHost.sizeThatFits(in: CGSize(width: 390, height: 4000)).height
        let remountedMessage = UIHostingController(rootView: makeMessage())
        window.rootViewController = remountedMessage
        remountedMessage.view.layoutIfNeeded()
        let immediateHeight = remountedMessage.sizeThatFits(in: CGSize(width: 390, height: 4000)).height
        await settle(400)
        let settledHeight = remountedMessage.sizeThatFits(in: CGSize(width: 390, height: 4000)).height
        check(messageHeight > 100 && abs(messageHeight - immediateHeight) < 1 && abs(immediateHeight - settledHeight) < 1,
              "complete message entry path restores its height before asynchronous onAppear work")
        window.isHidden = true
    }

    /// 2026-10-09 第 24 条第 3 项（回答结束时最后一次性往下挪一下）：只量、不判。用真的消息视图：先按"还在出字"放完
    /// 一段开场白（后面空一行，提交成块）加最后一块（后面没有字了，留在尾巴里按纯文字显示，带着 Markdown 符号），
    /// 等显示追完量一次；再改成"已结束"，整篇解析、最后一块换成排好版的样子，再量一次。两次之差就是结束那一下
    /// 这一行变矮多少。最后一块分别试段落、列表、引用、表格、代码，各带/不带结尾换行（真模型的回答结尾通常没有换行，
    /// 本机压测服务的合成正文结尾有一个）。
    private static func endOfAnswerDropDiagnostics() async {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let intro = "开头先概括一下，下面是最后一块。\n\n"
        let lastBlocks: [(kind: String, text: String)] = [
            ("paragraph", "网络稳定在 1.42 cm，并且 **p99 baseline** 为 86.7 ms。部署约为 1.35 MB，其中 `flush()` 是中间量，读数约为 2.33 cm，误差保持在 0.10 %。"),
            ("list", "1. **霍尔电压**：读数约为 2.33 cm。\n   - 细项：渲染接近 4.01 QPS。\n2. 线程保持在 3.44 mT。\n3. **内存**保持在 7.34 cm。"),
            ("quote", "> **提示**：缓存约为 6.17 mT。\n> 内存接近 5.28 QPS。"),
            ("table", "| 缓存 | 线程 | 读数 |\n| --- | :---: | ---: |\n| 1.0 | **2.0** | 3.0 |\n| 4.0 | 5.0 | 6.0 |"),
            ("code", "```python\nvalue = 1\nprint(value)\n```"),
        ]
        var rows: [[String: Any]] = []
        for item in lastBlocks {
            for newline in [true, false] {
                let text = intro + item.text + (newline ? "\n" : "")
                let messageID = UUID(), sessionID = UUID()
                let make = { (finishing: Bool) in
                    AnyView(StreamingMarkdownMessageText(messageID: messageID, text: text, sessionID: sessionID,
                                                         isFinishing: finishing).padding(16))
                }
                let host = UIHostingController(rootView: make(false))
                window.rootViewController = host
                await settle(4000)
                host.view.layoutIfNeeded()
                let streaming = host.sizeThatFits(in: CGSize(width: 390, height: 4000)).height
                host.rootView = make(true)
                await settle(1500)
                host.view.layoutIfNeeded()
                let finished = host.sizeThatFits(in: CGSize(width: 390, height: 4000)).height
                rows.append(["kind": item.kind, "trailingNewline": newline, "streaming": Double(streaming),
                             "finished": Double(finished), "drop": Double(streaming - finished)])
            }
        }
        let summary = rows.map { row -> String in
            let drop = row["drop"] as? Double ?? 0
            return "\(row["kind"] ?? "")\((row["trailingNewline"] as? Bool) == true ? "+\\n" : "") \(Int(drop.rounded()))pt"
        }.joined(separator: ", ")
        checks.append(["name": "diagnostic: end-of-answer drop when the last block turns from plain tail to rich: \(summary)",
                       "passed": true, "rows": rows])
    }

    /// 2026-10-09 问题清单第 36 条：第一口字到了以后多久屏幕上第一次出字、一次出几个。改之前每帧先"收拾淡入完的字"
    /// 再"发布"，两步共用一个计数门槛；收拾那一步门槛一到就清零，可开头和停顿之后还没有字淡入完、什么也没发布，
    /// 要等第一个字淡入完（约 0.4 秒）才第一次发布、一下子出一串。改后没发布就不清零。
    /// 用真模型、真显示时钟量两次：第一口 25 个字；全部显示完、淡入也结束以后再来一口 25 个字。
    /// 同一份编译退回改之前（`RevealGateProbe.oldRule`）时必须慢，证明这条测得到（技术原则第 66 条）。
    private static func revealStartDelayChecks() async {
        func firstShown(_ reveal: StreamingRevealModel, after baseline: Int) async -> (ms: Int, count: Int) {
            let started = CACurrentMediaTime()
            while CACurrentMediaTime() - started < 2 {
                let shown = reveal.presentation.displayedCharacterCount
                if shown > baseline { return (Int((CACurrentMediaTime() - started) * 1000), shown - baseline) }
                await settle(2)
            }
            return (-1, 0)
        }
        let first = "开头这一口一共二十五个字，用来量第一次出字要等多。"
        let second = "停了一会儿以后又来了一口，也是二十五个字左右样子。"
        func measure() async -> (start: (ms: Int, count: Int), again: (ms: Int, count: Int)) {
            let reveal = StreamingRevealModel()
            reveal.update(target: first)
            let start = await firstShown(reveal, after: 0)
            await settle(2500)
            let shownBefore = reveal.presentation.displayedCharacterCount
            reveal.update(target: first + second)
            let again = await firstShown(reveal, after: shownBefore)
            reveal.stop()
            return (start, again)
        }
        let keptBefore = RevealGateProbe.slotsKept
        RevealGateProbe.oldRule = false
        let fixed = await measure()
        let kept = RevealGateProbe.slotsKept - keptBefore
        RevealGateProbe.oldRule = true
        let old = await measure()
        RevealGateProbe.oldRule = false
        check(fixed.start.ms >= 0 && fixed.start.ms < 350 && fixed.again.ms >= 0 && fixed.again.ms < 350,
              "reveal start: the first text shows up \(fixed.start.ms)ms after the first packet (\(fixed.start.count) characters at once)"
              + " and \(fixed.again.ms)ms after an idle pause (\(fixed.again.count) at once); limit 350ms")
        check(kept > 0, "reveal start: the fade step kept the publication count when it had nothing to publish (\(kept) times)")
        check(old.start.ms > 400,
              "A/B: the old fade gate holds the first text back (\(old.start.ms)ms, \(old.start.count) at once;"
              + " after a pause \(old.again.ms)ms, \(old.again.count) at once)")
    }

    /// 2026-10-09 问题清单第 37 条：一个已经显示出来的字被下一口补全（先到"👍"，下一口才到肤色"🏽"）。
    /// 改之前只有补全那一口只带肤色、显示的字数没变时，才只换正在写的一段；那一口还带着后面几个字时，
    /// 就把已显示的全文整段重新解析、整篇换上，连没写完的半句也当成写完的一段提交（结束时对不上、整篇换掉）；
    /// 已显示超过 64,000 个 UTF-16 时改成留给结束核对，此后新显示的字一个都进不了解析层、上不了屏。
    /// 用真模型对照两种到达方式，再在已显示 6.9 万字之后来一次；同一份编译退回改之前
    /// （`TailRepairProbe.oldRule`）时必须出错，证明这条测得到（技术原则第 66 条）。
    private static func shownGraphemeCompletionChecks() async {
        func submit(_ text: String, to parser: IncrementalMarkdownParseModel, reveal: StreamingRevealModel) {
            reveal.update(target: text, revealsImmediately: true)
            parser.submitDisplayed(generation: reveal.presentation.generation,
                                   displayedCharacterCount: reveal.presentation.displayedCharacterCount,
                                   sourceMutationRevision: reveal.presentation.sourceMutationRevision, source: reveal)
        }
        let head = "第一段。\n\n第二段说到一半 👍"
        let full = "第一段。\n\n第二段说到一半 👍🏽，后面还有一句话。\n\n第三段。\n\n"
        let whole = RichMarkdownParser.parseSafely(full)
        struct Short { let wholeReparse: Bool; let committedBefore: Int; let committedAfter: Int; let blocks: [RichMarkdownBlock] }
        func shortCase(_ middle: String) async -> Short {
            let parser = IncrementalMarkdownParseModel()
            let reveal = StreamingRevealModel()
            submit(head, to: parser, reveal: reveal)
            await settle(300)
            let committedBefore = parser.presentation.committedCharacterCount
            let replacementsBefore = parser.presentation.replacementCommitRevision
            submit(middle, to: parser, reveal: reveal)
            await settle(300)
            let wholeReparse = parser.presentation.replacementCommitRevision != replacementsBefore
            let committedAfter = parser.presentation.committedCharacterCount
            submit(full, to: parser, reveal: reveal)
            await settle(400)
            let blocks = parser.presentation.renderBlocks.map(\.block)
            parser.stop()
            reveal.stop()
            return Short(wholeReparse: wholeReparse, committedBefore: committedBefore, committedAfter: committedAfter, blocks: blocks)
        }
        // 一次给 6 万多字会先撞上"积压太多先按纯文字顶上"，所以每次多给 200 段、等它提交完再给下一批。
        let paragraphs = (0..<1_600).map { "第\($0)段：这里是一段用来把回答撑长的普通文字，每段都以空行结束，方便一块块提交。\n\n" }
        let filler = paragraphs.joined()
        struct Long { let holds: Int; let shown: Int; let afterCompletion: Int }
        func longCase() async -> Long {
            let parser = IncrementalMarkdownParseModel()
            let reveal = StreamingRevealModel()
            var given = ""
            for start in stride(from: 0, to: paragraphs.count, by: 200) {
                given += paragraphs[start..<min(start + 200, paragraphs.count)].joined()
                submit(given, to: parser, reveal: reveal)
                for _ in 0..<60 where parser.presentation.committedCharacterCount < given.count { await settle(50) }
            }
            let longFull = filler + "第二段说到一半 👍🏽，后面还有一句话。\n\n第三段。\n\n"
            submit(filler + "第二段说到一半 👍", to: parser, reveal: reveal)
            await settle(300)
            submit(filler + "第二段说到一半 👍🏽，后面还有", to: parser, reveal: reveal)
            await settle(300)
            submit(longFull, to: parser, reveal: reveal)
            for _ in 0..<40 where parser.presentation.committedCharacterCount < longFull.count { await settle(50) }
            let holds = parser.presentation.committedCharacterCount + parser.presentation.pendingText.count
            parser.submitCompletion(generation: reveal.presentation.generation, source: longFull,
                                    characterCount: longFull.count, sourceMutationRevision: reveal.presentation.sourceMutationRevision)
            for _ in 0..<100 where parser.presentation.committedCharacterCount < longFull.count { await settle(50) }
            let afterCompletion = parser.presentation.committedCharacterCount
            parser.stop()
            reveal.stop()
            return Long(holds: holds, shown: longFull.count, afterCompletion: afterCompletion)
        }
        let withAdvanceBefore = TailRepairProbe.withAdvance
        for oldRule in [false, true] {
            TailRepairProbe.oldRule = oldRule
            let alone = await shortCase("第一段。\n\n第二段说到一半 👍🏽")
            let withText = await shortCase("第一段。\n\n第二段说到一半 👍🏽，后面还有")
            let long = await longCase()
            let shown = "第一段。\n\n第二段说到一半 👍🏽，后面还有".count
            if oldRule {
                check(withText.wholeReparse && withText.blocks != whole,
                      "A/B: the old rule re-parses the whole shown text when the completion brings more characters,"
                      + " committing the unfinished sentence (committed \(withText.committedBefore)→\(withText.committedAfter) of \(shown),"
                      + " \(withText.blocks.count) blocks vs \(whole.count))")
                check(long.holds < long.shown,
                      "A/B: the old rule stops taking newer characters after \(filler.utf16.count) UTF-16 shown"
                      + " (\(long.holds) of \(long.shown) reach the parser before completion)")
            } else {
                check(!alone.wholeReparse && alone.blocks == whole,
                      "shown emoji completed by a packet with only the modifier: only the unfinished tail is replaced, blocks match the whole parse")
                check(!withText.wholeReparse && withText.committedAfter == withText.committedBefore && withText.blocks == whole,
                      "shown emoji completed by a packet that also brings more characters: only the unfinished tail is replaced"
                      + " (committed stays \(withText.committedAfter) of \(shown)), blocks match the whole parse (\(withText.blocks.count) vs \(whole.count))")
                check(long.holds == long.shown && long.afterCompletion == long.shown,
                      "after \(filler.utf16.count) UTF-16 shown, every newer character still reaches the parser"
                      + " (\(long.holds) of \(long.shown)); completion commits \(long.afterCompletion)")
            }
        }
        TailRepairProbe.oldRule = false
        check(TailRepairProbe.withAdvance > withAdvanceBefore,
              "tail-only repair with newly shown characters was reached (\(TailRepairProbe.withAdvance - withAdvanceBefore) times)")
    }

    /// 2026-10-09 列表里夹代码块（结束时卡一下）：出字时列表里一个代码块写完就在那里切开，前一项先排好版，下一项另起一个
    /// 列表；结束核对时整篇解析把它们合成一个列表，对不上、整篇换掉。合并本身只差一块，贵的是重分页：贪心重分时
    /// 合并点后面每一页的分界都错一格，后面所有页都成了新页、整页重画。改后沿用原来每一页的起点，只有含合并的
    /// 那一页是新的。这里用真模型造出这种切开（代码块收尾那一刻正好扫一次），后面接 300 段让它跨好几页；
    /// 同一份编译退回贪心重分（`PageAnchorProbe.oldRule`）时，合并点后面的页必须全变（证明测得到）。
    private static func completionPageRegroupChecks() async {
        func submit(_ text: String, to parser: IncrementalMarkdownParseModel, reveal: StreamingRevealModel) {
            reveal.update(target: text, revealsImmediately: true)
            parser.submitDisplayed(generation: reveal.presentation.generation,
                                   displayedCharacterCount: reveal.presentation.displayedCharacterCount,
                                   sourceMutationRevision: reveal.presentation.sourceMutationRevision, source: reveal)
        }
        let firstItem = "1. 第一步：\n\n   ```bash\n   echo one\n   ```\n"
        let secondItem = "\n2. 第二步：\n\n   ```bash\n   echo two\n   ```\n"
        let filler = (0..<300).map { "第\($0)段：列表后面的普通文字，一段一块，用来把回答撑到好几页。\n\n" }.joined()
        let full = firstItem + secondItem + "\n" + filler
        let whole = RichMarkdownParser.parseSafely(full)
        struct Result { let pagesBefore: Int; let kept: Int; let fresh: Int; let split: Bool; let matches: Bool }
        func run() async -> Result {
            let parser = IncrementalMarkdownParseModel()
            let reveal = StreamingRevealModel()
            submit(firstItem, to: parser, reveal: reveal)
            for _ in 0..<40 where parser.presentation.committedCharacterCount < firstItem.count { await settle(25) }
            submit(firstItem + secondItem, to: parser, reveal: reveal)
            for _ in 0..<40 where parser.presentation.committedCharacterCount < (firstItem + secondItem).count { await settle(25) }
            submit(full, to: parser, reveal: reveal)
            for _ in 0..<80 where parser.presentation.committedCharacterCount < full.count { await settle(25) }
            let streamed = parser.presentation.renderBlocks.map(\.block)
            let split = streamed.prefix(2).allSatisfy {
                if case .orderedList = $0 { return true }
                return false
            }
            let pagesBefore = parser.presentation.pages
            let keptBefore = PageAnchorProbe.keptPages, freshBefore = PageAnchorProbe.newPages
            parser.submitCompletion(generation: reveal.presentation.generation, source: full,
                                    characterCount: full.count, sourceMutationRevision: reveal.presentation.sourceMutationRevision)
            for _ in 0..<100 where parser.presentation.renderBlocks.map(\.block) != whole { await settle(25) }
            let matches = parser.presentation.renderBlocks.map(\.block) == whole
            parser.stop()
            reveal.stop()
            return Result(pagesBefore: pagesBefore.count, kept: PageAnchorProbe.keptPages - keptBefore,
                          fresh: PageAnchorProbe.newPages - freshBefore, split: split, matches: matches)
        }
        PageAnchorProbe.oldRule = false
        let fixed = await run()
        PageAnchorProbe.oldRule = true
        let old = await run()
        PageAnchorProbe.oldRule = false
        check(fixed.split && fixed.matches && fixed.pagesBefore >= 3 && fixed.fresh == 1 && fixed.kept == fixed.pagesBefore - 1,
              "completion after a list split at a code block: only the page with the merged list is new"
              + " (\(fixed.kept) of \(fixed.pagesBefore) pages kept, \(fixed.fresh) new; streamed split \(fixed.split), final = whole parse \(fixed.matches))")
        check(old.split && old.matches && old.kept < fixed.kept,
              "A/B: greedy regrouping renews every page after the merge (\(old.kept) of \(old.pagesBefore) pages kept, \(old.fresh) new)")
    }

    private static func visualSurface(_ presentation: IncrementalMarkdownPresentation, sessionID: UUID) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(presentation.renderBlocks) { item in StableMarkdownBlockView(item: item, sessionID: sessionID) }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .systemBackground))
    }

    private static func snapshot(_ window: UIWindow, to url: URL) throws {
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        try image.pngData()!.write(to: url)
    }
}

/// 2026-10-08 第 24 条：分页时一共过了多少块。只在回归副本里有：prepare-presentation-regressions.mjs 在
/// `StableMarkdownPage.pages` 开头加一行计数（只记录，不改行为），`streamedPageChecks` 据此证明追加时只重排最后一页。
enum PageGroupingProbe {
    nonisolated(unsafe) static var blocks = 0
}
