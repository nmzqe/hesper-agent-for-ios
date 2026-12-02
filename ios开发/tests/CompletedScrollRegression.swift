// Appended to the production MessageBubble.swift in the isolated test app only.
@MainActor
enum CompletedScrollRegression {
    static func run(directory: URL) async throws -> [[String: Any]] {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return [] }
        let sessionID = UUID(), messageID = UUID()
        let syntheticSource = (0..<35).map { i in
            """
            ## 第 \(i) 节：已经停止输出的内容

            \(String(repeating: "这一段文字已经完整生成，反复上下阅读时位置应当保持稳定。", count: 2 + i % 4))

            $$\\frac{\\sum_{k=0}^{\(i + 1)} k^2}{\\sqrt{1+x^2}}=a_{\(i)}$$

            | 几何量 | 公式 |
            | --- | --- |
            | 面积 | $\\int_a^b f(x)\\,dx$ |
            | 体积 | $\\pi\\int_a^b y^2\\,dx$ |

            """
        }.joined(separator: "\n")
        let source = screenshotMessageFixture
        let parsedBlocks = RichMarkdownParser.parseSafely(source)
        var formulas: [RichMarkdownMath] = []
        func inlineMath(_ values: [RichMarkdownInline]) {
            for value in values {
                switch value {
                case .math(let math): formulas.append(math)
                case .emphasis(let children), .strong(let children), .underline(let children), .strikethrough(let children),
                     .highlight(let children), .link(_, _, let children), .image(_, _, let children),
                     .scaled(_, let children): inlineMath(children)
                default: break
                }
            }
        }
        func blockMath(_ blocks: [RichMarkdownBlock]) {
            for block in blocks {
                switch block {
                case .paragraph(let children), .heading(_, let children): inlineMath(children)
                case .mathBlock(let math): formulas.append(math)
                case .blockquote(let children): blockMath(children)
                case .unorderedList(let items), .orderedList(_, let items): for item in items { blockMath(item.blocks) }
                case .table(let table):
                    for cell in table.headers { inlineMath(cell) }
                    for row in table.rows { for cell in row { inlineMath(cell) } }
                default: break
                }
            }
        }
        blockMath(parsedBlocks)
        var renderedFormulas = 0
        for math in formulas {
            if math.isDisplay {
                let value = await BlockMathRenderer.render(request: FormulaRenderRequest(source: math.latex,
                    fontSize: 19, color: .black, scale: 3, display: true))
                if value != nil { renderedFormulas += 1 }
            } else if InlineMathRenderer.render(latex: math.latex, fontSize: 19, color: .black) != nil {
                renderedFormulas += 1
            }
        }
        // Keep the viewport test cold after validating the exact app entry points.
        FormulaRenderCoordinator.clear()
        print("SCROLL_FIXTURE blocks=\(RichMarkdownParser.parseSafely(source).count), characters=\(source.count), synthetic=\(syntheticSource.count)")
        let host = UIHostingController(rootView:
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    StreamingMarkdownMessageText(messageID: messageID, text: source,
                        sessionID: sessionID, isFinishing: true).padding(16)
                }
            }
        )
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.makeKeyAndVisible()
        try await Task.sleep(for: .milliseconds(1000))
        func scrolls(_ view: UIView) -> [UIScrollView] {
            (view as? UIScrollView).map { [$0] } ?? view.subviews.flatMap(scrolls)
        }
        guard let scroll = scrolls(host.view).max(by: { $0.bounds.height < $1.bounds.height }) else {
            window.isHidden = true
            return [["name": "completed long message has scroll container", "passed": false]]
        }
        var samples: [[String: Any]] = []
        // A stopped document, real SwiftUI lazy layout, deterministic viewport
        // traversal. This measures layout corrections, not physical finger FPS.
        for pass in 0..<3 {
            let initialHeight = scroll.contentSize.height
            for step in 0...35 {
                let fraction = CGFloat(step) / 35
                let target = max(0, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom) * (pass != 1 ? 1 - fraction : fraction)
                let begin = CACurrentMediaTime()
                scroll.setContentOffset(CGPoint(x: 0, y: target), animated: false)
                try await Task.sleep(for: .milliseconds(60))
                samples.append(["pass": pass, "step": step, "requested": target,
                                "offset": scroll.contentOffset.y, "height": scroll.contentSize.height,
                                "initialHeight": initialHeight, "stepSeconds": CACurrentMediaTime() - begin])
            }
        }
        try JSONSerialization.data(withJSONObject: samples, options: [.prettyPrinted, .sortedKeys])
            .write(to: directory.appendingPathComponent("completed-scroll-samples.json"))
        let warmed = samples.filter { $0["pass"] as? Int == 2 }
        let heights = warmed.compactMap { $0["height"] as? CGFloat }
        let drift = (heights.max() ?? 0) - (heights.min() ?? 0)
        let corrections = warmed.map { abs(($0["offset"] as? CGFloat ?? 0) - ($0["requested"] as? CGFloat ?? 0)) }
        window.isHidden = true
        let cold = samples.filter { $0["pass"] as? Int == 0 }.compactMap { $0["height"] as? CGFloat }
        let coldDrift = (cold.max() ?? 0) - (cold.min() ?? 0)
        return [["name": "all phone-message formulas pass actual Markdown and inline/display app renderers", "passed": formulas.count == 146 && renderedFormulas == 146, "formulaCount": formulas.count, "renderedCount": renderedFormulas],
                ["name": "completed screenshot message retains document height on first upward traversal", "passed": coldDrift < 1, "heightDrift": coldDrift, "blockCount": RichMarkdownParser.parseSafely(source).count],
                ["name": "completed rich message retains document height while scrolling up after warm traversal", "passed": drift < 1, "heightDrift": drift],
                ["name": "completed rich message does not correct requested upward viewport by more than one point", "passed": (corrections.max() ?? 0) < 1, "maxCorrection": corrections.max() ?? 0]]
    }
}
