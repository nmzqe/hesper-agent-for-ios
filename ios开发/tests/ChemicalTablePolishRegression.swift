// Injected into the isolated app only.
@MainActor
enum ChemicalTablePolishRegression {
    static var gridFrames: [CGRect] = []
    static var checks: [[String: Any]] = []
    static func check(_ passed: Bool, _ name: String) { checks.append(["name": name, "passed": passed]) }

    static func run() async {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
        let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let window = UIWindow(windowScene: scene)
        let symbols = [" ", "H", "O", "N", "·", "⁺", "⁻", "²", "—", "║", "│", "↔"]
        let fonts = [UIFont.monospacedSystemFont(ofSize: 14, weight: .regular),
            UIFont(name: "Menlo-Regular", size: 14)!]
        let metrics = fonts.map { font in
            ["font": font.fontName, "widths": Dictionary(uniqueKeysWithValues: symbols.map { symbol in
                (symbol, (symbol as NSString).size(withAttributes: [.font: font]).width)
            })] as [String: Any]
        }
        try? JSONSerialization.data(withJSONObject: metrics, options: [.prettyPrinted, .sortedKeys])
            .write(to: directory.appendingPathComponent("chemical-font-metrics.json"))
        let glyphWidths = symbols.map { symbol in
            UIHostingController(rootView: Text(symbol).font(.system(size: 14, design: .monospaced))
                .fixedSize()).sizeThatFits(in: CGSize(width: 100, height: 100)).width
        }
        check((glyphWidths.max() ?? 0) - (glyphWidths.min() ?? 0) < 0.1,
            "actual code font keeps electron dots, charges, bonds and atoms monospaced")

        let tableStart = polishTableSource.range(of: "## 二级标题：表格测试")!.lowerBound
        let tableEnd = polishTableSource.range(of: "## 二级标题：代码块测试")!.lowerBound
        let source = String(polishTableSource[tableStart..<tableEnd])
        for width: CGFloat in [342, 278, 600] {
            for typeSize: DynamicTypeSize in [.large, .xxLarge] {
                let sessionID = UUID()
                let blocks = RichMarkdownParser.parseSafely(source).map { StableMarkdownBlock(id: UUID(), block: $0) }
                let context = MarkdownPreparationContext(width: width, typeSize: typeSize, direction: .leftToRight,
                    legibility: nil, locale: Locale(identifier: "zh_CN"), colorScheme: .dark, scale: 3, lineSpacing: 3)
                await context.prepare(blocks, sessionID: sessionID)
                let page = StableMarkdownPageLayout(ids: blocks.map(\.id), environment: context.environment) {
                    ForEach(blocks) { item in StableMarkdownBlockView(item: item, sessionID: sessionID) }
                }
                .frame(width: width).dynamicTypeSize(typeSize).lineSpacing(3)
                .environment(\.locale, context.locale).environment(\.displayScale, 3)
                .environment(\.colorScheme, .dark)
                let host = UIHostingController(rootView: ScrollView { page }.background(Color.black))
                host.safeAreaRegions = []
                window.rootViewController = host
                window.overrideUserInterfaceStyle = .dark
                window.makeKeyAndVisible()
                gridFrames = []
                try? await Task.sleep(for: .milliseconds(200))
                host.view.layoutIfNeeded()
                let actualGridHeights = gridFrames.map(\.height)
                let tableHeights = blocks.compactMap { item -> CGFloat? in
                    guard case .table = item.block else { return nil }
                    return MarkdownBlockMeasurementCache.value(for: .init(id: item.id, width: width, environment: context.environment))?.height
                }
                check(tableHeights.count == 2 && !actualGridHeights.isEmpty,
                    "table geometry is captured at width \(width), text \(typeSize)")
                check((actualGridHeights.max() ?? 0) <= (tableHeights.max() ?? 0) + 1,
                    "prepared table contains the actual grid height at width \(width), text \(typeSize)")
                if width == 342 && typeSize == .large { snapshot(window, directory, "table-polish") }
                if width == 278 && typeSize == .xxLarge { snapshot(window, directory, "table-polish-narrow") }
            }
        }
        let codeBlocks = RichMarkdownParser.parseSafely(polishChemicalSource).compactMap { block -> String? in
            guard case .codeBlock(_, let code) = block else { return nil }; return code
        }
        check(codeBlocks.first?.contains("        ··       N⁺ — O⁻ ··\nH — O —          │     ··") == true,
            "the original misplaced chemical bond is preserved verbatim instead of inventing connectivity")
        let host = UIHostingController(rootView: ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(codeBlocks.enumerated()), id: \.offset) { _, code in
                    MarkdownCodeBlock(language: "text", code: code)
                }
            }.frame(width: 342).padding(.top, 70)
        }.background(Color.black).environment(\.colorScheme, .dark))
        window.rootViewController = host
        try? await Task.sleep(for: .milliseconds(200))
        snapshot(window, directory, "chemical-polish")
        let failed = checks.filter { $0["passed"] as? Bool == false }.count
        try? JSONSerialization.data(withJSONObject: ["checks": checks, "passed": checks.count - failed, "failed": failed],
            options: [.prettyPrinted, .sortedKeys]).write(to: directory.appendingPathComponent("polish-results.json"))
    }

    static func snapshot(_ window: UIWindow, _ directory: URL, _ name: String) {
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        try? image.pngData()?.write(to: directory.appendingPathComponent(name + ".png"))
    }
}

// 第 207 条第 3 步（11-16）：表格搬去 MarkdownTableViews.swift，探针插在那里，所以这里不能再是 private。
struct PolishGridProbe: UIViewRepresentable {
    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ view: Probe, context: Context) {}
    final class Probe: UIView {
        override func layoutSubviews() {
            super.layoutSubviews()
            if window != nil, bounds.height > 0 { ChemicalTablePolishRegression.gridFrames.append(bounds) }
        }
    }
}
