// Appended to MessageBubble.swift only in the isolated regression app.
import Combine

final class StreamingReplayURLProtocol: URLProtocol, @unchecked Sendable {
    /// `status`：这一份的第一包不是 200 时，整次请求按这个状态码回（第 66 条测自动重试用），内容就是这一包的字。
    struct Packet: Sendable { let delayMS: Int; let data: Data; var status = 200 }
    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var packets: [Packet] = []
        /// 不为空时，第 N 次请求用第 N 份（超出用最后一份），用来模拟"先调工具、再回答"的多轮请求。
        var scripts: [[Packet]] = []
        var delivered = 0
        var requests = 0
        /// 每次请求的请求体，按顺序；回归据此核对"只重写工具后面的回答"时交给模型的内容。
        var bodies: [Data] = []
    }
    private static let state = State()
    private var replayTask: Task<Void, Never>?
    static func configure(_ packets: [Packet]) {
        state.lock.lock(); defer { state.lock.unlock() }
        state.packets = packets; state.scripts = []; state.delivered = 0; state.requests = 0; state.bodies = []
    }
    static func configureRequests(_ scripts: [[Packet]]) {
        state.lock.lock(); defer { state.lock.unlock() }
        state.packets = []; state.scripts = scripts; state.delivered = 0; state.requests = 0; state.bodies = []
    }
    static func requestBodies() -> [String] {
        state.lock.lock(); defer { state.lock.unlock() }
        return state.bodies.map { String(decoding: $0, as: UTF8.self) }
    }
    static func progress() -> (packets: Int, requests: Int) {
        state.lock.lock(); defer { state.lock.unlock() }
        return (state.delivered, state.requests)
    }
    /// 第 329 条（2.0 子代理）：几个对话同时发请求，先后不定，按请求体里的字挑回什么（不为 nil 时优先于 scripts / packets）。
    nonisolated(unsafe) static var router: (@Sendable (String) -> [Packet]?)?
    private static func begin(body: Data) -> [Packet] {
        state.lock.lock(); defer { state.lock.unlock() }
        state.requests += 1
        state.bodies.append(body)
        if let router, let routed = router(String(decoding: body, as: UTF8.self)) {
            return routed
        }
        if !state.scripts.isEmpty {
            return state.scripts[min(state.requests, state.scripts.count) - 1]
        }
        return state.packets
    }
    private static func delivered() {
        state.lock.lock(); defer { state.lock.unlock() }; state.delivered += 1
    }
    static func configuration() -> URLSessionConfiguration {
        let value = URLSessionConfiguration.ephemeral
        value.protocolClasses = [StreamingReplayURLProtocol.self] + (value.protocolClasses ?? [])
        return value
    }
    /// 2026-10-05 本机压测：只有发往本机 127.0.0.1 的请求放行走真实网络（Mac 上的 SSE 服务）；
    /// 其余地址照旧由这里接住，非 replay.invalid 的直接失败，测试不会连到外网。
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host != "127.0.0.1" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    /// 第 104 条④：测百炼地址的显式缓存时临时加上 dashscope 的地址，照样只在这里回放、不连外网。
    nonisolated(unsafe) static var replayedHosts: Set<String> = ["replay.invalid"]
    override func startLoading() {
        guard let url = request.url, let host = url.host, Self.replayedHosts.contains(host) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL)); return
        }
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 16_384)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                body.append(buffer, count: count)
            }
            stream.close()
        }
        let packets = Self.begin(body: body)
        let status = packets.first?.status ?? 200
        replayTask = Task.detached { @Sendable [self] in
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": status == 200 ? "text/event-stream" : "text/plain"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            for packet in packets {
                do { try await Task.sleep(for: .milliseconds(packet.delayMS)) } catch { return }
                guard !Task.isCancelled else { return }
                var offset = 0, piece = 0
                let sizes = [1, 2, 7, 31]
                while offset < packet.data.count {
                    let end = min(packet.data.count, offset + sizes[piece % sizes.count])
                    client?.urlProtocol(self, didLoad: packet.data.subdata(in: offset..<end))
                    offset = end; piece += 1
                }
                Self.delivered()
            }
            guard !Task.isCancelled else { return }
            client?.urlProtocolDidFinishLoading(self)
        }
    }
    override func stopLoading() { replayTask?.cancel() }
}

@MainActor
private final class StreamingReplayScreen: ObservableObject {
    @Published var showsSettings = false
}

private struct StreamingReplayRoot: View {
    @ObservedObject var store: ChatStore
    @ObservedObject var screen: StreamingReplayScreen
    var body: some View {
        ChatView(store: store)
            .fullScreenCover(isPresented: $screen.showsSettings) { SettingsView(store: store) }
    }
}

@MainActor
enum StreamingPipelineRegression {
    static var checks: [[String: Any]] = []
    static var directory: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    static func check(_ passed: Bool, _ name: String) { checks.append(["name": name, "passed": passed]) }
    static func pause(_ ms: Int = 150) async { try? await Task.sleep(for: .milliseconds(ms)) }

    static func run() async {
        await layoutChecks()
        inlineExtensionChecks()
        await visibilityChecks()
        await visibilityChecks(usesToolPath: false, includesReasoning: true)
        await visibilityChecks(usesToolPath: true, includesReasoning: true)
        await pipelineChecks()
        await providerChecks()
        await reasoningWidthDiagnostics()
        await codeCardReplayChecks()
        let result: [String: Any] = ["checks": checks,
            "passed": checks.filter { $0["passed"] as? Bool == true }.count,
            "failed": checks.filter { $0["passed"] as? Bool == false }.count]
        try! JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
            .write(to: directory.appendingPathComponent("streaming-results.json"))
        print("STREAMING_REGRESSIONS: \(result["passed"]!)/\(checks.count)")
    }

    /// 2026-10-03 三个小修：`==高亮==`、脚注、代码框末尾不再多一行空行号。
    static func inlineExtensionChecks() {
        func inlines(_ blocks: [RichMarkdownBlock]) -> [RichMarkdownInline] {
            blocks.flatMap { block -> [RichMarkdownInline] in
                switch block {
                case let .paragraph(content), let .heading(_, content): return content
                case let .unorderedList(items), let .orderedList(_, items): return items.flatMap { inlines($0.blocks) }
                case let .blockquote(children): return inlines(children)
                default: return []
                }
            }
        }
        func text(_ content: [RichMarkdownInline]) -> String {
            content.map { inline -> String in
                switch inline {
                case let .text(value): return value
                case let .code(value): return "`\(value)`"
                case let .highlight(children): return "<hl>" + text(children) + "</hl>"
                case let .underline(children): return "<u>" + text(children) + "</u>"
                case let .strikethrough(children): return "<del>" + text(children) + "</del>"
                case let .scaled(scale, children): return "<\(scale.rawValue)>" + text(children) + "</\(scale.rawValue)>"
                case let .strong(children): return "<b>" + text(children) + "</b>"
                case let .emphasis(children): return "<em>" + text(children) + "</em>"
                case let .link(_, _, children): return "<link>" + text(children) + "</link>"
                case let .html(value): return "{html \(value)}"
                default: return ""
                }
            }.joined()
        }
        func rendered(_ source: String) -> String { text(inlines(RichMarkdownParser.parse(source))) }
        check(rendered("这是==高亮==。") == "这是<hl>高亮</hl>。", "==highlight== works right next to Chinese text and punctuation")
        check(rendered("==**粗体**里==") == "<hl><b>粗体</b>里</hl>", "==highlight== can wrap other inline styles")
        check(rendered("if a==b and x == y") == "if a==b and x == y", "== between ASCII letters or with spaces stays literal")
        check(rendered("===不是=== 和 ====") == "===不是=== 和 ====", "three or more equals signs stay literal")
        check(rendered("只有一边==没有配对") == "只有一边==没有配对", "an unpaired == stays literal and leaves no marker")
        check(rendered("<mark>旧写法</mark>") == "<hl>旧写法</hl>", "<mark> still highlights")

        // 2026-10-07 用户截图：大量富文本输出测试里 <kbd> <del> <sup> <sub> <abbr> <progress> <meter> 原样显示成了源码。
        check(rendered("按 <kbd>Ctrl</kbd> + <kbd>C</kbd>") == "按 `Ctrl` + `C`", "<kbd> becomes inline code")
        check(rendered("<del>删</del> <s>旧</s> <strike>价</strike>") == "<del>删</del> <del>旧</del> <del>价</del>",
              "<del> <s> <strike> become strikethrough")
        check(rendered("H<sub>2</sub>O 与 E = mc<sup>2</sup>") == "H<subscript>2</subscript>O 与 E = mc<superscript>2</superscript>",
              "<sub> and <sup> become lowered and raised text")
        check(rendered("<small>小</small>和<big>大</big>") == "<smaller>小</smaller>和<larger>大</larger>", "<small> and <big> change the size")
        check(rendered("<b>粗</b><strong>粗</strong><i>斜</i><em>斜</em>") == "<b>粗</b><b>粗</b><em>斜</em><em>斜</em>",
              "<b> <strong> <i> <em> become bold and italic")
        check(rendered("<abbr title=\"HyperText Markup Language\">HTML</abbr> 和 <u class=\"x\">下划线</u>") == "HTML 和 <u>下划线</u>",
              "<abbr> shows its text and attributes are ignored")
        check(rendered("进度 <progress value=\"70\" max=\"100\"></progress>，完成 <progress value=\"0.25\"/>") == "进度 70%，完成 25%",
              "<progress> shows its percentage")
        check(rendered("<meter value=\"0.6\">六成</meter> <meter value=\"3\" min=\"0\" max=\"4\"></meter>") == "六成 75%",
              "<meter> shows its own text, or its percentage when empty")
        check(rendered("<u><sup>上</sup>和<mark>亮</mark></u>") == "<u><superscript>上</superscript>和<hl>亮</hl></u>",
              "nested tags keep every style")
        let deep = String(repeating: "<sup>", count: 12) + "深" + String(repeating: "</sup>", count: 12)
        check(rendered(deep) == String(repeating: "<superscript>", count: 8) + "深" + String(repeating: "</superscript>", count: 8),
              "tags nested deeper than 8 levels drop only the extra tags")
        check(rendered("<blink>不认</blink> <sup>没配对 <b>交叉<i>的</b>标签</i>")
              == "{html <blink>}不认{html </blink>} {html <sup>}没配对 {html <b>}交叉{html <i>}的{html </b>}标签{html </i>}",
              "unknown, unpaired or crossed tags stay literal")
        check(rendered("`<sup>2</sup>` 和 <b>只有一边==</b>") == "`<sup>2</sup>` 和 <b>只有一边==</b>",
              "tags inside inline code stay literal and a lone == inside a tag stays text")

        // 2026-10-07 其余写法（问题清单 #35）：下标、上标、表情代码、span/font/code、HTML 外壳、折叠块、定义列表。
        check(rendered("H~2~O 和 ~~删除~~ 和 ~有 空格~") == "H<subscript>2</subscript>O 和 <del>删除</del> 和 <del>有 空格</del>",
              "a single tilde without spaces becomes subscript; double tildes and spaced text stay strikethrough")
        check(rendered("- 水 H~2~O\n\n> 二氧化碳 CO~2~\n\n# 标题 X~1~\n\n第一行\n第二行 N~2~ 和 ~~删~~")
              == "水 H<subscript>2</subscript>O二氧化碳 CO<subscript>2</subscript>标题 X<subscript>1</subscript>第一行第二行 N<subscript>2</subscript> 和 <del>删</del>",
              "subscript is recognised in lists, quotes, headings and on a paragraph's second line")
        var tableCell = ""
        for block in RichMarkdownParser.parse("| 名称 | 化学式 |\n| --- | --- |\n| 水 | H~2~O 和 ~~旧~~ |") {
            if case let .table(table) = block, let cell = table.rows.first?.last { tableCell = text(cell) }
        }
        check(tableCell == "H<subscript>2</subscript>O 和 <del>旧</del>", "subscript is recognised inside a table cell: \(tableCell)")
        check(rendered("x^2^ 和 10^-3^，但 ^_^、2^10、x^2+y^2 不算") == "x<superscript>2</superscript> 和 10<superscript>-3</superscript>，但 ^_^、2^10、x^2+y^2 不算",
              "^text^ becomes superscript only when attached to a word and not part of a formula")
        check(rendered(":smile: :rocket: :white_check_mark: :+1: :not_a_real_emoji: 比例 1:100:2 和 `:smile:`")
              == "😄 🚀 ✅ 👍 :not_a_real_emoji: 比例 1:100:2 和 `:smile:`",
              "common emoji codes become emoji; unknown codes, ratios and code stay literal")
        check(rendered("<span style=\"color:red\">红色</span>、<font color=\"red\">字</font>、<code>x</code>") == "红色、字、`x`",
              "<span> and <font> show plain text and <code> becomes inline code")

        func kinds(_ blocks: [RichMarkdownBlock]) -> [String] {
            blocks.map { block in
                switch block {
                case .paragraph: return "p"
                case .blockquote: return "quote"
                case .orderedList: return "ol"
                case .htmlBlock: return "html"
                default: return "other"
                }
            }
        }
        let details = RichMarkdownParser.parse("<details>\n<summary>点击展开：部署步骤</summary>\n\n1. 拉取镜像\n2. 写入配置\n\n</details>")
        check(kinds(details) == ["p", "ol"] && text(inlines(Array(details.prefix(1)))) == "<b>点击展开：部署步骤</b>",
              "<details> is always expanded and its summary becomes a bold line: \(kinds(details))")
        let multiline = RichMarkdownParser.parse("<details>\n<summary>\n  多行标题\n</summary>\n内容\n</details>")
        check(kinds(multiline) == ["p", "p"] && text(inlines(multiline)) == "<b>多行标题</b>内容",
              "a summary spread over several lines still becomes one bold line: \(kinds(multiline))")
        let centered = RichMarkdownParser.parse("<div align=\"center\">\n  <strong>居中的提示文字</strong>\n</div>")
        check(kinds(centered) == ["p"] && text(inlines(centered)) == "<b>居中的提示文字</b>",
              "a <div> wrapper is removed and its content rendered normally")
        check(kinds(RichMarkdownParser.parse("<table><tr><td>格</td></tr></table>")) == ["html"]
              && kinds(RichMarkdownParser.parse("<div>\n<img src=\"a.png\">\n</div>")) == ["html"],
              "blocks with other tags such as tables or images stay as source")
        check(kinds(RichMarkdownParser.parse("前文\n\n<!-- 注释 -->\n\n后文")) == ["p", "p"], "an HTML comment is not shown")
        check(RichMarkdownParser.parse("<details>\n<summ").isEmpty && RichMarkdownParser.parse("<div align=\"cen").isEmpty
              && rendered("<details>\n<summary>标题") == "标题" && rendered("<details>\n<summary>标题</summ") == "标题",
              "a half-written tag while streaming is hidden and the title turns bold once </summary> arrives")
        check(rendered("<div>\n当 a<b 时\n</div>") == "当 a<b 时", "a < that does not start a tag stays literal inside a wrapper")

        let definitions = RichMarkdownParser.parse("术语甲\n: 第一条解释。\n\n术语乙\n: 第二条解释。\n: 另一种解释。")
        var quoteSizes: [Int] = []
        for block in definitions { if case let .blockquote(children) = block { quoteSizes.append(children.count) } }
        check(kinds(definitions) == ["p", "quote", "p", "quote"] && quoteSizes == [1, 2]
              && text(inlines(definitions)) == "<b>术语甲</b>第一条解释。<b>术语乙</b>第二条解释。另一种解释。",
              "a definition list shows the term in bold and each explanation indented: \(kinds(definitions)) \(quoteSizes)")
        let mixed = RichMarkdownParser.parse("第一行  \n第二行\n术语\n: 解释")
        var keepsHardBreak = false
        if case let .paragraph(content)? = mixed.first {
            keepsHardBreak = content.contains { if case .lineBreak = $0 { return true }; return false }
        }
        check(kinds(mixed) == ["p", "p", "quote"] && keepsHardBreak && kinds(RichMarkdownParser.parse(": 单独的解释")) == ["quote"],
              "lines before a term keep their line breaks and a lone explanation is still indented: \(kinds(mixed))")

        // 走 TextKit 的段落（带下划线、上下标等）里，行内代码也要有灰底；上标抬高。
        let textKit = MarkdownInlineRenderer.document(
            from: [.underline([.text("下划线")]), .code("Ctrl"), .scaled(.superscript, [.text("2")])],
            style: MarkdownInlineStyle(),
            dynamicTypeSize: .large
        ).attributedString(mathFontSize: 17, mathColor: .label, inheritedColor: .label, lineSpacing: 3)
        let whole = textKit.string as NSString
        let underlineAt = whole.range(of: "下划线").location, codeAt = whole.range(of: "Ctrl").location
        let raisedAt = whole.range(of: "2").location
        check(underlineAt != NSNotFound && codeAt != NSNotFound && raisedAt != NSNotFound
              && textKit.attribute(.backgroundColor, at: underlineAt, effectiveRange: nil) == nil
              && textKit.attribute(.backgroundColor, at: codeAt, effectiveRange: nil) != nil
              && ((textKit.attribute(.baselineOffset, at: raisedAt, effectiveRange: nil) as? NSNumber)?.doubleValue ?? 0) > 0,
              "inline code keeps its gray background on the TextKit path and superscript is raised")

        let footnotes = RichMarkdownParser.parse("正文[^1]，再来[^note]。\n\n[^1]: 第一条说明。\n[^note]: 第二条说明。")
        let body = footnotes.first.map { text(inlines([$0])) } ?? ""
        var sawBreak = false, listTexts: [String] = []
        for block in footnotes {
            if case .thematicBreak = block { sawBreak = true }
            if case let .orderedList(start, items) = block, start == 1 { listTexts = items.map { text(inlines($0.blocks)) } }
        }
        check(body == "正文¹，再来²。" && sawBreak && listTexts == ["第一条说明。", "第二条说明。"],
              "footnote references become superscript numbers and definitions are listed at the end: \(body) \(listTexts)")
        let guarded = RichMarkdownParser.parse("行内 `[^1]` 不动，引用[^1]。\n\n```\n[^1]: 代码里\n```\n\n[^1]: 定义")
        var codeKept = false
        for block in guarded { if case let .codeBlock(_, code) = block, code.contains("[^1]: 代码里") { codeKept = true } }
        check(codeKept && (guarded.first.map { text(inlines([$0])) } ?? "") == "行内 `[^1]` 不动，引用¹。",
              "footnote handling leaves inline code and fenced code untouched")
        check(rendered("引用[^x]没有定义") == "引用[^x]没有定义", "a footnote reference without a definition stays literal")

        check(MarkdownCodeBlock.lineCount("a\n") == 1 && MarkdownCodeBlock.lineCount("a\nb") == 2
              && MarkdownCodeBlock.lineCount("a\nb\n") == 2 && MarkdownCodeBlock.lineCount("") == 1
              && MarkdownCodeBlock.lineCount("\n") == 1,
              "a code block's final newline is not counted as an extra empty line")
    }

    static func layoutChecks() async {
        let definition = "[openai-docs]: https://platform.openai.com/docs\n\n"
        let parsed = RichMarkdownParser.parseSafely(definition)
        check(parsed.isEmpty, "CommonMark reference definition intentionally has no visible block")
        check(blocksOrPlainTextFallback(parsed, source: definition).isEmpty,
              "reference definitions do not become a 520-point literal fallback")
        let literal = UIHostingController(rootView: MarkdownBlockView(block: .plainText("short literal"), sessionID: UUID()))
        literal.safeAreaRegions = []
        let size = literal.sizeThatFits(in: CGSize(width: 318, height: CGFloat.greatestFiniteMagnitude))
        check(size.height < 100, "short raw fallback uses natural height")
        let model = StreamingRevealModel()
        let parser = IncrementalMarkdownParseModel()
        model.update(target: definition, revealsImmediately: true)
        parser.submitDisplayed(generation: model.presentation.generation,
            displayedCharacterCount: model.presentation.displayedCharacterCount,
            sourceMutationRevision: model.presentation.sourceMutationRevision, source: model)
        await pause(400)
        check(parser.presentation.renderBlocks.isEmpty && parser.presentation.pendingText.isEmpty,
              "streaming reference-only chunk consumes source without reserving a blank viewport")
        let suffix = "### 2.3 Link test\n\n- [safe](https://example.com)\n\n# Next\n\n"
        model.update(target: definition + suffix, revealsImmediately: true)
        parser.submitDisplayed(generation: model.presentation.generation,
            displayedCharacterCount: model.presentation.displayedCharacterCount,
            sourceMutationRevision: model.presentation.sourceMutationRevision, source: model)
        await pause(400)
        check(parser.presentation.renderBlocks.map(\.block) == RichMarkdownParser.parseSafely(definition + suffix),
              "following heading and links are identical during and after streaming")
        parser.stop(); model.stop()
        if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
           let start = streamingScreenshotSource.range(of: "### 2.2"),
           let end = streamingScreenshotSource.range(of: "\n---", range: start.upperBound..<streamingScreenshotSource.endIndex) {
            let excerpt = String(streamingScreenshotSource[start.lowerBound..<end.lowerBound])
            let heading = String(excerpt.prefix { $0 != "\n" }) + "\n\n"
            let visualModel = StreamingRevealModel()
            let window = UIWindow(windowScene: scene)
            let host = UIHostingController(rootView:
                VStack(alignment: .leading) {
                    StreamingMarkdownPresentationBody(streamID: UUID(), model: visualModel,
                        sessionID: UUID(), foregroundColor: .white, sourceIsFinishing: false)
                        .padding(20)
                    Spacer()
                }.frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.black).preferredColorScheme(.dark))
            window.rootViewController = host; window.makeKeyAndVisible()
            visualModel.update(target: heading, revealsImmediately: true)
            await pause(250)
            visualModel.update(target: heading + definition, revealsImmediately: true)
            await pause(400)
            visualModel.update(target: excerpt, revealsImmediately: true)
            await pause(700)
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            try? image.pngData()?.write(to: directory.appendingPathComponent("streaming-reference-section.png"))
            visualModel.stop(); window.isHidden = true
        }
    }

    /// 2026-10-02 诊断（只记录、不判定）：真机第二次录制里思考区测高镜像每秒新建 45～60 次，格子里单独放
    /// MessageBubble 时复现不出来。这里走真实 ChatView + SSE 回放，长思考流式期间读出每个测高协调器问到过的
    /// 宽度桶、保留的镜像宽度（17 位有效数字）和整篇排版次数。
    static func reasoningWidthDiagnostics() async {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
        let sentence = "先确认问题在问什么，再把条件逐条列出来，然后一步一步推下去。"
        var packets: [StreamingReplayURLProtocol.Packet] = []
        for index in 0..<150 {
            packets.append(packet(["reasoning_content": sentence + (index % 6 == 5 ? "\n" : "")], delay: 40))
        }
        packets.append(packet(["content": "结论。"], delay: 200))
        packets.append(.init(delayMS: 300, data: Data("data: [DONE]\r\n\r\n".utf8)))
        StreamingReplayURLProtocol.configure(packets)
        let assistant = ChatMessage(role: .assistant, text: "", isStreaming: true)
        let session = ChatSession(messages: [ChatMessage(role: .user, text: "宽度诊断"), assistant])
        let store = ChatStore(regressionSessions: [session])
        let screen = StreamingReplayScreen()
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: StreamingReplayRoot(store: store, screen: screen)
            .environment(\.locale, Locale(identifier: "zh_CN")))
        window.rootViewController = host; window.makeKeyAndVisible()
        await pause(300)
        LargePlainTextKitView.coordinatorCache.removeAll()
        FollowGapDiagnostics.flush()
        await FollowGapDiagnostics.drained()
        try? FileManager.default.removeItem(at: FollowGapDiagnostics.directory)
        var done = false
        let stream = Task {
            _ = try? await store.regressionStream(assistantID: assistant.id)
            done = true
        }
        var snapshots: [[String: Any]] = []
        func snapshot(_ label: String) {
            var rows: [[String: Any]] = []
            for (_, entry) in LargePlainTextKitView.coordinatorCache {
                guard let coordinator = entry.value else { continue }
                rows.append(["calls": coordinator.measureCallCount, "cached": coordinator.measureCachedCount,
                             "full": coordinator.measureRealCount, "incremental": coordinator.measureDeltaCount,
                             "widthBuckets": coordinator.measuredSizes.keys.sorted(),
                             "mirrorWidths": coordinator.measureMirrors.map { String(format: "%.17g", Double($0.width)) }])
            }
            rows.sort { ($0["calls"] as? Int ?? 0) > ($1["calls"] as? Int ?? 0) }
            snapshots.append(["at": label, "coordinators": Array(rows.prefix(8)), "coordinatorCount": rows.count])
        }
        for second in 1...20 {
            await pause(500)
            if second % 4 == 0 { snapshot("\(second / 2)s") }
            if done { break }
        }
        await pause(800)
        snapshot("end")
        _ = await stream.value
        // 跟随探针（2026-10-02）：打开「滚动与行高」时必须逐帧采样并写出分段文件。顺带记下模拟器里
        // 跟随期间“挤下去”的帧数，以及列表在流式期间是否知道最后一条正在流式（flags 第 4 位）。
        FollowGapDiagnostics.flush()
        await FollowGapDiagnostics.drained()
        let files = (try? FileManager.default.contentsOfDirectory(at: FollowGapDiagnostics.directory,
            includingPropertiesForKeys: nil).filter { $0.pathExtension == "json" }) ?? []
        var sampled = 0, gapFrames = 0, streamingFrames = 0, keptFrames = 0
        var maxGap = 0.0
        var sources: [String: Int] = [:]
        for file in files {
            guard let data = try? Data(contentsOf: file),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            sampled += json["framesSampled"] as? Int ?? 0
            gapFrames += json["framesGapWhileFollowing"] as? Int ?? 0
            maxGap = max(maxGap, json["maxGapWhileFollowing"] as? Double ?? 0)
            for frame in json["frames"] as? [[String: Any]] ?? [] {
                keptFrames += 1
                if (frame["flags"] as? Int ?? 0) & 4 != 0 { streamingFrames += 1 }
            }
            for write in json["writes"] as? [[String: Any]] ?? [] {
                sources[write["source"] as? String ?? "?", default: 0] += 1
            }
        }
        checks.append(["name": "follow probe samples frames and writes segment files while the scroll-geometry probe is on (\(files.count) files, \(sampled) frames)",
                       "passed": files.count > 0 && sampled > 100,
                       "framesGapWhileFollowing": gapFrames, "maxGapWhileFollowing": maxGap,
                       "keptFrames": keptFrames, "keptFramesListThinksStreaming": streamingFrames, "writeSources": sources])
        // 2026-10-02 去掉跟随滑行后的验收：手没碰屏幕的跟随里，最新内容底边每帧都贴着可视区底边。
        // 改前同一场景 467 帧里有 284 帧落在下面（最多 93.7pt），写入几乎全是滑行。
        let glideWrites = sources.filter { $0.key.hasPrefix("glide") }.values.reduce(0, +)
        checks.append(["name": "hands-off streaming follow keeps the newest content at the viewport bottom every frame",
                       "passed": sampled > 100 && gapFrames == 0 && glideWrites == 0,
                       "framesGapWhileFollowing": gapFrames, "maxGapWhileFollowing": maxGap, "glideWrites": glideWrites])
        checks.append(["name": "diagnostic: real ChatView reasoning measurement widths (\(snapshots.count) snapshots)",
                       "passed": true, "snapshots": snapshots])
        window.isHidden = true
    }

    /// 2026-10-02：用户 10-02 那条真实回答（`streamingCodeCardSource` 的前一段，含 Python / TypeScript / Go
    /// 代码块）走真实 ChatView + SSE 回放。出字全程每 80ms 扫一遍界面里的纯文本框：只要有一行以 ``` 或 ~~~
    /// 开头，就算"围栏符号漏出来了"，必须为 0；同时记下最后一条消息流式期间的行高变化，供与改前对照。
    static func codeCardReplayChecks() async {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
        let characters = Array(streamingCodeCardSource)
        let cut = min(characters.count, 9_000)
        let source = String(characters[0..<cut])
        var packets: [StreamingReplayURLProtocol.Packet] = []
        var index = 0
        while index < characters.count && index < cut {
            let size = [18, 24, 9, 30, 14][packets.count % 5]
            let end = min(cut, index + size)
            packets.append(packet(["content": String(characters[index..<end])], delay: 12))
            index = end
        }
        packets.append(.init(delayMS: 200, data: Data("data: [DONE]\r\n\r\n".utf8)))
        StreamingReplayURLProtocol.configure(packets)
        let assistant = ChatMessage(role: .assistant, text: "", isStreaming: true)
        let session = ChatSession(messages: [ChatMessage(role: .user, text: "输出大量富文本"), assistant])
        let store = ChatStore(regressionSessions: [session])
        let screen = StreamingReplayScreen()
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: StreamingReplayRoot(store: store, screen: screen)
            .environment(\.locale, Locale(identifier: "zh_CN")))
        window.rootViewController = host; window.makeKeyAndVisible()
        await pause(300)
        PreparedConversationList.Coordinator.rowHeightCommits.removeAll()
        let started = CACurrentMediaTime()
        var done = false
        let stream = Task {
            _ = try? await store.regressionStream(assistantID: assistant.id)
            done = true
        }
        func textViews(_ view: UIView) -> [UITextView] {
            if let textView = view as? UITextView { return [textView] }
            return view.subviews.flatMap(textViews)
        }
        var scans = 0, leaks = 0
        var leakSample = ""
        var streamEnded: Double?
        while CACurrentMediaTime() - started < 60 {
            await pause(80)
            scans += 1
            for view in textViews(window) {
                let lines = view.text.split(separator: "\n", omittingEmptySubsequences: false)
                if let line = lines.first(where: { $0.hasPrefix("```") || $0.hasPrefix("~~~") }) {
                    leaks += 1
                    if leakSample.isEmpty { leakSample = String(line.prefix(40)) }
                }
            }
            if store.message(id: assistant.id)?.isStreaming == false, streamEnded == nil {
                streamEnded = CACurrentMediaTime()
            }
            if done, let streamEnded, CACurrentMediaTime() - streamEnded > 3 { break }
        }
        _ = await stream.value
        let lastID = assistant.id
        let commits = PreparedConversationList.Coordinator.rowHeightCommits.filter { $0.id == lastID }
        let duringStream = commits.filter { streamEnded == nil || $0.time < streamEnded! }
        let shrinks = duringStream.filter { $0.to < $0.from - 0.5 }.map { Double($0.from - $0.to) }
        let growths = duringStream.filter { $0.to > $0.from + 0.5 }.map { Double($0.to - $0.from) }
        let finalText = store.message(id: assistant.id)?.text ?? ""
        checks.append(["name": "replaying the real rich answer never shows raw fence lines in the streaming tail (\(scans) scans)",
                       "passed": leaks == 0 && scans > 20 && finalText == source,
                       "leaks": leaks, "leakSample": leakSample, "finalMatchesSource": finalText == source,
                       "sourceUTF16": source.utf16.count])
        checks.append(["name": "diagnostic: last-row height commits while the real rich answer streams",
                       "passed": true, "commits": duringStream.count, "shrinks": shrinks.count,
                       "largestShrink": shrinks.max() ?? 0, "growthsOver66pt": growths.filter { $0 > 66 }.count,
                       "largestGrowth": growths.max() ?? 0])
        window.isHidden = true
    }

    static func packet(_ delta: [String: String], delay: Int) -> StreamingReplayURLProtocol.Packet {
        let data = try! JSONSerialization.data(withJSONObject: ["choices": [["delta": delta]]], options: [.sortedKeys])
        return .init(delayMS: delay, data: Data(": heartbeat\r\ndata: ".utf8) + data + Data("\r\n\r\n".utf8))
    }

    static func visibilityChecks(usesToolPath: Bool = false, includesReasoning: Bool = false) async {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
        let label = "\(usesToolPath ? "tool" : "ordinary")-\(includesReasoning ? "reasoning" : "text")"
        var packets = (0..<24).map { _ in packet(["content": "可见增量文字"], delay: 200) }
        if includesReasoning {
            packets = (0..<24).flatMap { _ in [packet(["reasoning_content": "思考可见文字"], delay: 100),
                packet(["content": "可见增量文字"], delay: 100)] }
        }
        packets.append(.init(delayMS: 1200, data: Data("data: [DONE]\n\n".utf8)))
        StreamingReplayURLProtocol.configure(packets)
        let assistant = ChatMessage(role: .assistant, text: "", isStreaming: false, statusText: "等待中")
        let session = ChatSession(messages: [ChatMessage(role: .user, text: "检查生成期间显示"), assistant])
        let store = ChatStore(regressionSessions: [session])
        let screen = StreamingReplayScreen()
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: StreamingReplayRoot(store: store, screen: screen))
        window.makeKeyAndVisible()
        await pause(700)
        var done = false
        let task = Task { @MainActor in
            do { _ = try await store.regressionStream(assistantID: assistant.id, usesToolPath: usesToolPath) }
            catch { check(false, "visible replay succeeds: \(error)") }
            done = true
        }
        func texts(_ view: UIView) -> [(UITextView, CGRect, CGFloat)] {
            var output: [(UITextView, CGRect, CGFloat)] = []
            if let text = view as? UITextView, text.text.contains("可见") {
                var rect = text.convert(text.bounds, to: window)
                var opacity: CGFloat = 1
                var ancestor: UIView? = text
                while let current = ancestor {
                    if current.isHidden { opacity = 0 }
                    opacity *= current.alpha
                    if current.clipsToBounds { rect = rect.intersection(current.convert(current.bounds, to: window)) }
                    ancestor = current.superview
                }
                output.append((text, rect.intersection(window.bounds), opacity))
            }
            for child in view.subviews { output += texts(child) }
            return output
        }
        var samples: [[String: Any]] = []
        for i in 0..<12 {
            await pause(350)
            window.layoutIfNeeded()
            let found = texts(window)
            let visible = found.filter { !$0.1.isNull && $0.1.height > 5 && $0.1.width > 5 && $0.2 > 0.1 }
            samples.append(["sample": i, "done": done,
                "received": store.message(id: assistant.id)?.text.count ?? 0,
                "textViews": found.map { $0.0.text.count },
                "visibleCharacters": visible.map { $0.0.text.count }.max() ?? 0,
                "visibleReasoning": visible.filter { $0.0.text.hasPrefix("思考") }.map { $0.0.text.count }.max() ?? 0,
                "visibleBody": visible.filter { $0.0.text.hasPrefix("可见") }.map { $0.0.text.count }.max() ?? 0,
                "frames": found.map { NSCoder.string(for: $0.1) }, "alpha": found.map { $0.2 }])
            if i == 2 || i == 8 {
                let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                try? image.pngData()?.write(to: directory.appendingPathComponent("visible-\(label)-before-eof-\(i).png"))
            }
        }
        let counts = samples.filter { $0["done"] as? Bool == false }.compactMap { $0["visibleBody"] as? Int }
        check(counts.filter { $0 > 0 }.count >= 8 && Set(counts.filter { $0 > 0 }).count >= 5,
              "\(label): complete chat grows visibly across multiple packets before EOF from waiting state")
        if includesReasoning {
            let reasoning = samples.compactMap { $0["visibleReasoning"] as? Int }
            check(reasoning.filter { $0 > 0 }.count >= 8 && Set(reasoning.filter { $0 > 0 }).count >= 5,
                  "\(label): reasoning grows visibly before EOF in the complete chat")
        }
        try! JSONSerialization.data(withJSONObject: samples, options: [.prettyPrinted, .sortedKeys])
            .write(to: directory.appendingPathComponent("visible-\(label)-before-eof.json"))
        await task.value
        window.isHidden = true
    }

    static func pipelineChecks() async {
        let source = streamingScreenshotSource
        var packets = [packet(["reasoning_content": "R"], delay: 30), packet(["content": "A"], delay: 0),
                       packet(["content": "B"], delay: 300)]
        let chars = Array(source)
        for start in stride(from: 0, to: chars.count, by: 8) {
            packets.append(packet(["content": String(chars[start..<min(start + 8, chars.count)])],
                delay: start == 0 ? 300 : 8))
        }
        packets.append(.init(delayMS: 250, data: Data("data: [DONE]\r\n\r\n".utf8)))
        StreamingReplayURLProtocol.configure(packets)
        let assistant = ChatMessage(role: .assistant, text: "", isStreaming: true)
        let session = ChatSession(messages: [ChatMessage(role: .user, text: "Replay"), assistant])
        let other = ChatSession(messages: [ChatMessage(role: .assistant, text: "Other conversation")])
        let store = ChatStore(regressionSessions: [session, other])
        check(store.regressionUnobservedStream(), "a newly mounted row immediately receives text buffered while unobserved")
        let screen = StreamingReplayScreen()
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: StreamingReplayRoot(store: store, screen: screen)
            .environment(\.locale, Locale(identifier: "zh_CN")).preferredColorScheme(.dark))
        window.rootViewController = host; window.makeKeyAndVisible()
        await pause(300)
        var publications = 0, settingsPublications = 0
        let observer = store.objectWillChange.sink {
            publications += 1
            if screen.showsSettings { settingsPublications += 1 }
        }
        var gaps: [Double] = []
        let heartbeat = Task { @MainActor in
            var last = CACurrentMediaTime()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
                let now = CACurrentMediaTime(); gaps.append((now - last) * 1000); last = now
            }
        }
        var done = false, result: ClientResult?, failure: String?
        let stream = Task {
            do { result = try await store.regressionStream(assistantID: assistant.id) }
            catch { failure = String(describing: error) }
            done = true
        }
        func current() -> ChatMessage? { store.sessions.first(where: { $0.id == session.id })?.messages.last }
        for _ in 0..<100 {
            if StreamingReplayURLProtocol.progress().packets >= 2 { break }
            await pause(5)
        }
        await pause(150)
        check(!done && current()?.text == "A" && current()?.reasoningText == "R",
              "one-character channels publish before the next packet or EOF")
        await pause(420)
        check(current()?.text == "AB", "a small final delta is not held until the next packet")
        await pause(500)
        screen.showsSettings = true
        await pause(900)
        check(!done && screen.showsSettings, "settings is usable while generation continues")
        check(settingsPublications < 8, "background SSE does not invalidate the settings page per text update")
        screen.showsSettings = false
        await pause(450)
        store.selectSession(other)
        await pause(300)
        store.selectSession(session)
        for _ in 0..<1500 { if done { break }; await pause(10) }
        if !done { stream.cancel() }
        await stream.value
        await pause(1000)
        observer.cancel(); heartbeat.cancel()
        check(failure == nil, "real transport, decoder and store complete: \(failure ?? "ok")")
        check(result?.text == "AB" + source && current()?.text == "AB" + source,
              "screenshot source survives split SSE, navigation and completion exactly")
        check(current()?.reasoningText == "R" && current()?.isStreaming == false,
              "reasoning and terminal state survive navigation")
        check(publications < 30, "global store invalidations are lifecycle events, not streaming frames")
        check(StreamingReplayURLProtocol.progress().requests == 1, "no fallback or real network request occurs")
        let saved = await store.regressionPersistedSession(session.id)
        check(saved?.messages.last?.text == "AB" + source, "durable generation stores the exact terminal source")
        let metrics: [String: Any] = ["globalInvalidations": publications,
            "settingsInvalidations": settingsPublications, "heartbeatGapsMS": gaps]
        try! JSONSerialization.data(withJSONObject: metrics, options: [.prettyPrinted, .sortedKeys])
            .write(to: directory.appendingPathComponent("streaming-metrics.json"))
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        try? image.pngData()?.write(to: directory.appendingPathComponent("streaming-final.png"))
        for (name, value) in await store.regressionStreamingLifecycle(assistantID: assistant.id) { check(value, name) }
        for (name, value) in await store.regressionRevisionRace(sessionID: session.id) { check(value, name) }
        // 第 198 条：输入框在组字时点发送，先结束组字、交回确认后的字，等的这一下发送键不接第二下。
        let composer = UITextView(frame: CGRect(x: 20, y: 120, width: 280, height: 44))
        window.addSubview(composer)
        composer.text = "轻量化"
        _ = composer.becomeFirstResponder()
        composer.setMarkedText("a gent", selectedRange: NSRange(location: 6, length: 0))
        let composingBefore = ComposerMarkedText.isComposing()
        async let ended = ComposerMarkedText.endComposition()
        let blockedSecondTap = ComposerMarkedText.isEnding
        let committed = await ended
        check(composingBefore && composer.markedTextRange == nil && !composer.isFirstResponder
              && committed == composer.text && committed?.hasPrefix("轻量化") == true
              && !ComposerMarkedText.isEnding,
              "composer: sending while composing ends the composition first and returns the committed text (\(committed ?? "nil"), blocked second tap \(blockedSecondTap))")
        check(!ComposerMarkedText.isComposing() && ComposerMarkedText.isEnding == false,
              "composer: an ordinary send (not composing) is not delayed")
        composer.removeFromSuperview()
        window.isHidden = true
        // 上面弹出又收起了键盘；等它收完再往下测，免得后面按时间判断的检查被键盘动画拖慢。
        await pause(1000)
    }

    static func providerChecks() async {
        let modes: [APIProtocolMode] = [.responses, .anthropicMessages, .geminiGenerateContent, .dashScopeChat, .dashScopeMultimodalChat]
        for mode in modes {
            var packets: [StreamingReplayURLProtocol.Packet] = []
            for (reasoning, text) in [(true, "R"), (false, "A"), (true, "S"), (false, "B")] {
                let object: [String: Any]
                switch mode {
                case .responses:
                    object = ["type": reasoning ? "response.reasoning_text.delta" : "response.output_text.delta", "delta": text]
                case .anthropicMessages:
                    object = ["type": "content_block_delta", "index": 0,
                        "delta": ["type": reasoning ? "thinking_delta" : "text_delta", reasoning ? "thinking" : "text": text]]
                case .geminiGenerateContent:
                    object = ["candidates": [["content": ["role": "model", "parts": [["text": text, "thought": reasoning]]]]]]
                default:
                    object = ["output": ["choices": [["message": ["role": "assistant", reasoning ? "reasoning_content" : "content": text]]]]]
                }
                let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
                packets.append(.init(delayMS: 0, data: Data("data: ".utf8) + data + Data("\n\n".utf8)))
            }
            packets.append(.init(delayMS: 300, data: Data(": end\n\n".utf8)))
            StreamingReplayURLProtocol.configure(packets)
            let config = APIConfiguration(name: "offline", baseURL: "https://replay.invalid/v1",
                model: "offline", instructions: "", protocolMode: mode,
                memoryMode: .manualTranscript, streamResponses: true, temperature: 1)
            var text = "", reasoning = "", done = false, failed = false
            let task = Task {
                do {
                    for try await event in OpenAIClient().stream(request: ChatRequest(prompt: "offline"),
                        session: ChatSession(messages: []), configuration: config, apiKey: "offline-unused") {
                        switch event {
                        case .textDelta(let value): text += value
                        case .reasoningDelta(let value): reasoning += value
                        default: break
                        }
                    }
                } catch { failed = true }
                done = true
            }
            await pause(150)
            check(!done && text == "AB" && reasoning == "RS", "\(mode.rawValue) flushes both channels before EOF")
            await task.value
            check(!failed && text == "AB" && reasoning == "RS", "\(mode.rawValue) ends without lost or duplicate deltas")
        }
    }
}
