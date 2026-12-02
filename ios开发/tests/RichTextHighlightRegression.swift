// Appended only to the isolated regression app. Uses production renderer types.
@MainActor
enum RichTextHighlightRegression {
    static func formulas(_ blocks: [RichMarkdownBlock]) -> [RichMarkdownMath] {
        func inline(_ values: [RichMarkdownInline]) -> [RichMarkdownMath] {
            values.flatMap { value -> [RichMarkdownMath] in
                switch value {
                case .math(let math): return [math]
                case .emphasis(let children), .strong(let children), .underline(let children),
                     .strikethrough(let children), .highlight(let children), .link(_, _, let children),
                     .scaled(_, let children): return inline(children)
                default: return []
                }
            }
        }
        return blocks.flatMap { block -> [RichMarkdownMath] in
            switch block {
            case .mathBlock(let math): return [math]
            case .heading(_, let content), .paragraph(let content): return inline(content)
            case .blockquote(let children): return formulas(children)
            case .unorderedList(let items), .orderedList(_, let items): return items.flatMap { formulas($0.blocks) }
            case .table(let table): return table.headers.flatMap(inline) + table.rows.flatMap { $0.flatMap(inline) }
            default: return []
            }
        }
    }

    static func run() async {
        let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        var checks = await CodeSyntaxRegression.run()
        var samples: [[String: Any]] = []
        func check(_ value: Bool, _ name: String) { checks.append(["name": name, "passed": value]) }
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = .dark
        for source in ["- Parent\n    - Nested $x^2$", "1. Parent\n   continuation\n\n   continued $x^2$", "> - Parent\n>     - Nested $x^2$"] {
            check(!formulas(RichMarkdownParser.parseSafely(source)).isEmpty, "nested list formula extracts")
        }
        for source in ["    $x^2$\n", "- Parent\n\n      $x^2$\n", "```latex\n$x^2$\n```", "Inline `$x^2$` example"] {
            check(formulas(RichMarkdownParser.parseSafely(source)).isEmpty, "true code keeps literal math source")
        }
        var count = 0
        for (message, source) in richTextScreenshotFixtures.enumerated() {
            let blocks = RichMarkdownParser.parseSafely(source)
            let values = formulas(blocks)
            count += values.count
            for (index, math) in values.enumerated() {
                let request = FormulaRenderRequest(source: math.latex, fontSize: math.isDisplay ? 19 : 17,
                    color: .white, scale: UIScreen.main.scale, display: math.isDisplay)
                let rendered = await BlockMathRenderer.render(request: request)
                check(rendered != nil, "original message \(message) formula \(index) renders")
                samples.append(["message": message, "index": index, "latex": math.latex, "display": math.isDisplay, "rendered": rendered != nil])
                if math.latex.contains("\\iota") {
                    await InlineMathRenderer.prepare(request: request)
                    let inline = InlineMathRenderer.render(latex: math.latex, fontSize: 17, color: .white)
                    check((inline?.fragments.count ?? 0) > 20, "long Greek list has safe wrapping points")
                    check(abs((inline?.fragments.reduce(CGFloat(0)) { $0 + $1.size.width } ?? 0) - (inline?.image.size.width ?? 0)) < 1,
                          "wrapping preserves every bitmap column")
                }
            }
            let context = MarkdownPreparationContext(width: 350, typeSize: .large, direction: .leftToRight,
                legibility: nil, locale: Locale(identifier: "zh_CN"), colorScheme: .dark, scale: UIScreen.main.scale)
            for (index, block) in blocks.enumerated() {
                await context.prepareFormulas(block)
                let view = MarkdownBlockView(block: block, sessionID: UUID()).frame(width: 350, alignment: .leading)
                    .environment(\.colorScheme, .dark).environment(\.displayScale, UIScreen.main.scale)
                    .padding(12).background(.black)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                if let image = renderer.uiImage {
                    try? image.pngData()?.write(to: directory.appendingPathComponent("block-\(message)-\(index).png"))
                }
                // ImageRenderer omits scroll view contents; verify representative
                // formulas and the original code fence in a mounted UIKit window.
                if ["0-3", "0-16", "0-28", "1-3", "1-7", "1-12", "1-20", "1-31", "1-34"].contains("\(message)-\(index)") {
                    let host = UIHostingController(rootView: view.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(.black))
                    window.rootViewController = host
                    window.makeKeyAndVisible()
                    try? await Task.sleep(for: .milliseconds(180))
                    snapshot(window, directory, "mounted-\(message)-\(index)")
                }
            }
        }
        check(count == 67, "both complete screenshot messages extract all 67 formulas")
        let code = "def 欢迎(name):\n    # 返回问候语\n    count = 42\n    return \"你好🙂 \" + str(count)\n\n欢迎(\"世界\")"
        let spans = await CodeSyntaxHighlighter.shared.spans(code: code, language: "py")
        let light = MarkdownCodeBlock.attributed(code: code, spans: spans, dark: false)
        let dark = MarkdownCodeBlock.attributed(code: code, spans: spans, dark: true)
        check(String(light.characters) == code && String(dark.characters) == code, "coloring preserves every source character")
        check(light != dark, "light and dark themes use distinct palettes")
        let ns = NSAttributedString(light)
        var colorOnly = true
        ns.enumerateAttributes(in: NSRange(location: 0, length: ns.length)) { attrs, _, _ in
            if attrs.keys.contains(where: { $0 != .foregroundColor }) { colorOnly = false }
        }
        check(colorOnly, "highlight attributes change color only, preserving font and geometry")
        for size: CGFloat in [14, 24, 40] {
            for value in ["return 42", "你好🙂\n世界", "a\r\nb\r\n", "", "a\u{2028}b"] {
                // 第 181 条（11-18）：代码块最后那个换行不多显示一行（1.0 起就这样，显示的字和行号两处一致），
                // 拿来比的系统文字也去掉它；CRLF 照旧算一个换行。
                let shown = value.last?.isNewline == true ? String(value.dropLast()) : value
                let textHost = UIHostingController(rootView: Text(shown.isEmpty ? " " : shown)
                    .font(.system(size: size, weight: .regular, design: .monospaced))
                    .lineSpacing(4).fixedSize(horizontal: true, vertical: true))
                let actual = textHost.sizeThatFits(in: CGSize(width: 350, height: 10_000)).height
                check(MarkdownCodeBlock.viewportHeight(code: value, fontSize: size) >= actual + 32 - 1,
                      "code viewport fits actual text, line endings, and enlarged font \(size): \(value.debugDescription)")
            }
        }
        let shortHost = UIHostingController(rootView: MarkdownCodeBlock(language: "swift", code: "let value = 42"))
        check(shortHost.sizeThatFits(in: CGSize(width: 350, height: 2000)).height < 110,
              "one-line code card no longer reserves a full-height panel")
        // 2026-09-18：代码块改为完整展开，不再截成 360pt 的内部滚动视口。
        // 断言随之改为“长代码的高度等于完整内容高度”，并把上限写成显式检查。
        let longLines = String(repeating: "line\n", count: 100)
        check(MarkdownCodeBlock.viewportHeight(code: longLines, fontSize: 14)
                == MarkdownCodeBlock.contentHeight(code: longLines, fontSize: 14) + 32,
              "long code expands to its full content height instead of a bounded viewport")
        check(MarkdownCodeBlock.viewportHeight(code: longLines, fontSize: 14) > 360,
              "long code is no longer capped at the old 360pt viewport")
        let model = CodeModel(code: code)
        let host = UIHostingController(rootView: CodePage(model: model))
        window.rootViewController = host
        window.overrideUserInterfaceStyle = .light
        window.makeKeyAndVisible()
        let first = host.sizeThatFits(in: CGSize(width: 390, height: 2000))
        try? await Task.sleep(for: .milliseconds(350))
        let second = host.sizeThatFits(in: CGSize(width: 390, height: 2000))
        check(abs(first.height - second.height) < 1, "visible code block height is unchanged after highlighting")
        snapshot(window, directory, "code-light")
        window.overrideUserInterfaceStyle = .dark
        try? await Task.sleep(for: .milliseconds(250))
        snapshot(window, directory, "code-dark")
        model.language = "json"
        model.code = #"{"message": "你好🙂", "count": 42, "ok": true}"#
        try? await Task.sleep(for: .milliseconds(200))
        snapshot(window, directory, "code-updated-json")
        model.language = "unknown"
        model.code = "unrecognized(code) stays plain: 123"
        try? await Task.sleep(for: .milliseconds(150))
        snapshot(window, directory, "code-updated-plain")
        // 第 181 条（11-18）：最后那个换行不多出一行（和显示的字一致）；CRLF 算一个换行。
        check(MarkdownCodeBlock.lineCount("a\r\nb\n") == 2 && MarkdownCodeBlock.lineCount("a\r\n\r\nb") == 3,
              "gutter counts CRLF once and adds no line for the trailing line break")
        model.language = "swift"
        model.code = (1...40).map { "let value\($0) = \"A long code line keeps its exact spacing and can scroll to END\($0)\"" }.joined(separator: "\n")
        try? await Task.sleep(for: .milliseconds(250))
        func allSubviews(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(allSubviews) }
        // 2026-09-18：代码块改为完整展开后，纵向不再有自己的滚动视口。
        // 保留的横向滚动（超长行）仍然独立；纵向由外层聊天列表接管，
        // 所以这里只要求存在横向滚动，并要求代码块的纵向高度等于完整内容。
        let scrolls = allSubviews(host.view).compactMap { $0 as? UIScrollView }
        let horizontal = scrolls.first { $0.contentSize.width > $0.bounds.width + 50 }
        let vertical = scrolls.first { $0.contentSize.height > $0.bounds.height + 50 }
        check(horizontal != nil, "editor keeps an independent horizontal scroll for long code lines")
        check(vertical == nil,
              "code block no longer owns a vertical scroll viewport; the outer chat list scrolls it")
        snapshot(window, directory, "code-numbered-start")
        if let horizontal {
            horizontal.setContentOffset(CGPoint(x: horizontal.contentSize.width - horizontal.bounds.width, y: 0), animated: false)
            try? await Task.sleep(for: .milliseconds(100))
            check(horizontal.contentOffset.x > 20, "long numbered code reaches the right edge")
        }
        snapshot(window, directory, "code-numbered-end")
        // 第 206 条（11-16 用户真机上手指滑不动）：照表格做——外面一层自己给宽度的横向滚动框，可滚宽度 = 最长那一行 + 16；
        // 里面的文字框不自己滚；下面有滑动条、两边渐隐。原来交给文字框自己算宽度，聊天列表里算成和框一样宽。
        func codeWidth(_ text: String) -> CGFloat {
            let font = CodeTextKitView.font(size: UIFontMetrics(forTextStyle: .callout).scaledValue(for: 14))
            let widest = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                .map { (String($0) as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
            return ceil(widest) + CodeTextKitView.trailingSpace
        }
        // 滑动条那两根（底槽、滑块）：和表格同一份 `HorizontalScrollHint`，系统灰 5 / 灰 2、3pt 高。
        func visibleHintBars(_ scroll: UIScrollView) -> [UIView] {
            scroll.subviews.filter { !$0.isHidden && $0.frame.height == 3
                && ($0.backgroundColor == .systemGray5 || $0.backgroundColor == .systemGray2) }
        }
        let codeScroll = allSubviews(host.view).compactMap { $0 as? CodeScrollView }.first
        check(codeScroll.map { abs($0.contentSize.width - codeWidth(model.code)) < 1.5 } == true
                && codeScroll?.isScrollEnabled == true && codeScroll?.textView.isScrollEnabled == false
                && codeScroll?.layer.mask != nil
                && codeScroll.map(visibleHintBars)?.count == 2,
              "long code scrolls in its own container as wide as the widest line, with the scroll bar and edge fades (\(codeScroll?.contentSize.width ?? -1) vs \(codeWidth(model.code)))")
        // 中文、全角符号的那种（用户那段）：宽度照样量得出来；后面只追加时宽度跟着长（只量新来的一截）。
        let cjkLine = "第1次：cd /var/log        → 服务器：好的。（挂断，这个 cd 白做了）"
        model.code = cjkLine
        try? await Task.sleep(for: .milliseconds(200))
        let cjkScroll = allSubviews(host.view).compactMap { $0 as? CodeScrollView }.first
        let cjkWidth = cjkScroll?.contentSize.width ?? -1
        model.code = cjkLine + "\n第2次：ls                 → 服务器：a.log b.log（挂断。它在哪？不知道，反正不在 /var/log）"
        try? await Task.sleep(for: .milliseconds(200))
        let appendedWidth = cjkScroll?.contentSize.width ?? -1
        model.code += "，再接着写一截"
        try? await Task.sleep(for: .milliseconds(200))
        let grownWidth = cjkScroll?.contentSize.width ?? -1
        check(abs(cjkWidth - codeWidth(cjkLine)) < 1.5 && abs(appendedWidth - codeWidth(model.code.replacingOccurrences(of: "，再接着写一截", with: ""))) < 1.5
                && abs(grownWidth - codeWidth(model.code)) < 1.5 && grownWidth > appendedWidth,
              "code width covers CJK lines and grows as text is appended (\(cjkWidth), \(appendedWidth), \(grownWidth) vs \(codeWidth(model.code)))")
        snapshot(window, directory, "code-cjk-scroll-bar")
        model.code = "let short = 1"
        try? await Task.sleep(for: .milliseconds(200))
        let shortScroll = allSubviews(host.view).compactMap { $0 as? CodeScrollView }.first
        check(shortScroll?.isScrollEnabled == false && shortScroll?.layer.mask == nil
                && shortScroll.map(visibleHintBars)?.isEmpty == true,
              "short code does not scroll and shows no scroll bar or fade")
        model.code = String(repeating: "line\n", count: 401)
        try? await Task.sleep(for: .milliseconds(180))
        let textView = allSubviews(host.view).compactMap { $0 as? UITextView }.first
        // 超高行数仍走原生 TextKit 渲染（保住大代码的排版性能），但不再
        // 自带纵向滚动：isScrollEnabled 变为 false，纵向高度即完整内容高度。
        // 第 181 条（11-18）：大代码同样去掉最后那个换行再显示（和小代码一致），其余一字不少。
        check(textView?.text == String(model.code.dropLast()) && textView?.isScrollEnabled == false,
              "very high line count uses the native text view fully expanded, without losing source")
        let expanded = host.sizeThatFits(in: CGSize(width: 390, height: 40_000)).height
        check(expanded > 400 * 20,
              "401 lines expand to their full height instead of a bounded viewport (got \(expanded))")
        // Replay partial Markdown through the unchanged message view and parser.
        let feed = Feed()
        let streamHost = UIHostingController(rootView: StreamPage(feed: feed))
        window.rootViewController = streamHost
        for source in richTextScreenshotFixtures {
            feed.text = ""; feed.id = UUID(); feed.finishing = false
            let characters = Array(source)
            for end in stride(from: 128, through: characters.count + 127, by: 128) {
                feed.text = String(characters.prefix(min(end, characters.count)))
                try? await Task.sleep(for: .milliseconds(20))
            }
            feed.finishing = true
            try? await Task.sleep(for: .milliseconds(500))
            let parser = IncrementalMarkdownParseModel()
            parser.submitCompletion(generation: 1, source: source, characterCount: source.count, sourceMutationRevision: 1)
            for _ in 0..<200 {
                if parser.presentation.committedCharacterCount == source.count { break }
                try? await Task.sleep(for: .milliseconds(10))
            }
            check(parser.presentation.renderBlocks.map(\.block) == RichMarkdownParser.parseSafely(source), "completed stream matches authoritative Markdown tree")
            parser.stop()
        }
        snapshot(window, directory, "richtext-stream-completed")
        let failed = checks.filter { $0["passed"] as? Bool == false }.count
        let result: [String: Any] = ["checks": checks, "samples": samples, "passed": checks.count - failed, "failed": failed,
            "method": "Original two phone message fixtures through production Markdown/formula/code views in isolated simulator. Color-only geometry check and live source/theme replacement screenshots. Stream replay is functional, not a phone performance measurement."]
        try! JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
            .write(to: directory.appendingPathComponent("richtext-highlighting-results.json"))
        window.isHidden = true
    }

    static func snapshot(_ window: UIWindow, _ directory: URL, _ name: String) {
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        try? image.pngData()?.write(to: directory.appendingPathComponent(name + ".png"))
    }
    final class CodeModel: ObservableObject {
        @Published var code: String
        @Published var language: String? = "python"
        init(code: String) { self.code = code }
    }
    struct CodePage: View {
        @ObservedObject var model: CodeModel
        var body: some View {
            VStack(alignment: .leading, spacing: 16) {
                Text("代码高亮").font(.title2.bold())
                MarkdownCodeBlock(language: model.language, code: model.code)
                Text("关键词 · 字符串 · 数字 · 注释 · 函数").font(.footnote).foregroundStyle(.secondary)
                Spacer()
            }.padding(24).background(Color(uiColor: .systemBackground))
        }
    }
    final class Feed: ObservableObject {
        @Published var text = ""
        @Published var id = UUID()
        @Published var finishing = false
        let session = UUID()
    }
    struct StreamPage: View {
        @ObservedObject var feed: Feed
        var body: some View {
            ScrollView {
                StreamingMarkdownMessageText(messageID: feed.id, text: feed.text,
                    sessionID: feed.session, isFinishing: feed.finishing)
                    .id(feed.id).frame(width: 350).padding(16)
            }.environment(\.colorScheme, .dark).background(.black)
        }
    }
}
