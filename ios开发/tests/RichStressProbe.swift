// Appended only to the isolated simulator app (prepare-streaming-regressions.mjs). Measurement only, no assertions.
//
// 2026-10-03：用户真机反馈"输出一大串表情时最卡、切换对话卡、部分富文本没渲染"。样本是开发自己写的
// 合成压测文本（tests/Fixtures/richtext-stress-synthetic-1003.md），不含用户对话原文；切换对话另用
// 已有的两份回归样本。四部分：
// 1. 解析核对：每节解析成什么块、行内被认成什么（看哪些写法没被识别）；
// 2. 流式回放：按手机上的出字节奏重放，逐帧记录间隔，按"网络已收到的位置"归到各节；同时记下
//    测高草稿框被问到的、超过屏幕宽的宽度，以及每节花在测高上的主线程时间；
// 3. 回放结束后逐屏截图（完成态的真实渲染）；
// 4. 切换对话：冷/热两次的显示耗时与最长卡帧，以及每个块单独排版、上屏的主线程耗时排行。
@MainActor
enum RichStressProbe {
    @MainActor private final class FrameSampler: NSObject {
        var ticks: [(t: Double, position: Int)] = []
        /// 每帧列表内容总高（第 50 条，10-19：看写完封存那一下有没有跳）。
        var heights: [CGFloat] = []
        /// 每帧各计数（`counterNames`）的累计值（第 50 条，10-19：标出最慢那几帧里发生了什么）。
        var counters: [[Int]] = []
        private var link: CADisplayLink?
        private let position: @MainActor () -> Int
        private let height: @MainActor () -> CGFloat
        private let counter: @MainActor () -> [Int]

        init(position: @escaping @MainActor () -> Int, height: @escaping @MainActor () -> CGFloat = { 0 },
             counter: @escaping @MainActor () -> [Int] = { [] }) {
            self.position = position
            self.height = height
            self.counter = counter
        }

        @objc private func tick(_ link: CADisplayLink) {
            ticks.append((CACurrentMediaTime(), position()))
            heights.append(height())
            counters.append(counter())
        }

        func start() {
            let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            link.add(to: .main, forMode: .common)
            self.link = link
        }

        func stop() { link?.invalidate(); link = nil }
    }

    /// 第 50 条实验（10-19）：按固定速度把列表从一处滑到另一处（按时间算位置，卡了下一帧就多走一段，和手指甩出去一样）。
    @MainActor private final class ScrollDriver: NSObject {
        private let list: UIScrollView
        private let from: CGFloat, to: CGFloat, speed: CGFloat
        private var started: CFTimeInterval = 0
        private var link: CADisplayLink?
        private var continuation: CheckedContinuation<Void, Never>?

        init(list: UIScrollView, from: CGFloat, to: CGFloat, speed: CGFloat) {
            self.list = list; self.from = from; self.to = to; self.speed = speed
        }

        func run() async {
            await withCheckedContinuation { continuation in
                self.continuation = continuation
                started = CACurrentMediaTime()
                let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
                link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
                link.add(to: .main, forMode: .common)
                self.link = link
            }
        }

        @objc private func tick(_ link: CADisplayLink) {
            let total = abs(to - from)
            let moved = min(total, CGFloat(CACurrentMediaTime() - started) * speed)
            list.setContentOffset(CGPoint(x: list.contentOffset.x, y: from + (to > from ? moved : -moved)), animated: false)
            guard moved >= total else { return }
            link.invalidate()
            self.link = nil
            continuation?.resume()
            continuation = nil
        }
    }

    /// UIKit 表格各块现在留着的画好的图，按每像素 4 字节估（MB）。
    static func residentTableMB() -> Double { round1(Double(RichBlockCounters.tableResidentPixels) * 4 / 1_048_576) }

    static var directory: URL { StreamingPipelineRegression.directory.appendingPathComponent("rich-stress") }
    static func pause(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }

    static func run() async {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var result: [String: Any] = [
            "note": "合成样本，模拟器测量；绝对数值不代表手机，只看各节/各块之间的相对差别",
            "screen": ["width": Double(scene.screen.bounds.width), "scale": Double(scene.screen.scale)],
        ]
        // 只跑部分：WENXIA_RICH_STRESS_PARTS=breakdown,stream,...；默认全部。
        let parts = Set((ProcessInfo.processInfo.environment["WENXIA_RICH_STRESS_PARTS"] ?? "all")
            .split(separator: ",").map(String.init))
        func wants(_ part: String) -> Bool { parts.contains("all") || parts.contains(part) }
        if parts.contains("breakdown") {
            let window = UIWindow(windowScene: scene)
            window.rootViewController = UIViewController()
            window.makeKeyAndVisible()
            result["appendBreakdown"] = await appendBreakdown(window: window)
            window.isHidden = true
            write(result)
        }
        if wants("audit") {
            result["parseAudit"] = parseAudit(richStressSyntheticSource)
            write(result)
        }
        if wants("appendCost") {
            let costWindow = UIWindow(windowScene: scene)
            costWindow.rootViewController = UIViewController()
            costWindow.makeKeyAndVisible()
            result["appendCost"] = await appendCost(window: costWindow)
            costWindow.isHidden = true
            write(result)
        }
        if wants("shots") {
            let shotWindow = UIWindow(windowScene: scene)
            result["sectionShots"] = await sectionShots(window: shotWindow)
            shotWindow.isHidden = true
            write(result)
        }
        // 第 50 条（10-17）：引用竖条改画在背景里以后，和改前排出来是否一样。只在点名时跑
        //（PARTS=layoutShot）；同一份编译跑两遍，一遍 AB=quoteHStack 退回改前，逐像素比两边的图。
        // 第 50 条实验（10-19，用户："最小88点 我觉得没必要固定吧"）：六种常见表格各截一张（PARTS=tableShot），
        // 同一份编译换 AB 列宽规则各跑一遍，拼在一起比。
        // 第 50 条实验（10-20）：两张 110 行、格子长短不一的表各拍一整张（PARTS=tableShot2），记下要不要左右滑、内容比框宽几倍。
        // 第 50 条实验（10-20，用户："我觉得可以自适应选择3/4"）：六种常见表格 + 八列 + 两张长短不均的大表（第一屏、往下 1400 点），
        // 一次拍齐（PARTS=tableShot3），同一份编译换列宽规则各跑一遍。
        // 第 50 条实验（10-20，用户定的折行规则）：常见表 + 八列 + 约 1.2、1.4 倍宽的表 + 中途变宽 + 两张长短表（PARTS=tableShot4）。
        // 第 50 条实验（10-20，用户改口"一上来就超过 1.5 倍才滑"）：四张突变表 + 名字变长 + 中途变宽 + 两张长短表（PARTS=tableShot5）。
        if parts.contains("tableShot5") {
            let shotWindow = UIWindow(windowScene: scene)
            let small = [1, 3, 8, 30].map { "## 突变\($0)\n\n" + jumpTable(at: $0) + "\n" }.joined() + "## 名字变长\n\n" + longNameTable()
                + "\n## 名字早变长\n\n" + earlyLongNameTable()
            let big = "## 中途变宽\n\n" + growingTable() + "\n## 长短表3列\n\n" + unevenTable(columns: 3)
                + "\n## 长短表5列\n\n" + unevenTable(columns: 5)
            result["tableShot5"] = await sectionShots(window: shotWindow, source: small, prefix: "jump")
                + sectionShots(window: shotWindow, source: big, prefix: "big-top", viewport: 1_000)
                + sectionShots(window: shotWindow, source: big, prefix: "big-mid", viewport: 1_000, offset: 1_400)
            result["horizontalOverflow"] = shotOverflow
            result["tableShapes"] = shotShapes
            shotWindow.isHidden = true
            write(result)
        }
        if parts.contains("tableShot4") {
            let shotWindow = UIWindow(windowScene: scene)
            let eight = "\n## 八列\n\n| 代号 | 一季度 | 二季度 | 三季度 | 四季度 | 全年 | 同比 | 备注 |\n|---|---:|---:|---:|---:|---:|---:|---|\n"
                + "| A | 120 | 135 | 128 | 160 | 543 | +8% | 稳定 |\n| B | 98 | 87 | 110 | 102 | 397 | −3% | 二季度有波动 |\n"
                + "| C | 45 | 52 | 61 | 70 | 228 | +21% | 新开的线 |\n"
            let moderate = "\n## 约1.2倍\n\n| 名称 | 数量 | 说明 |\n|---|---:|---|\n| 苹果 | 12 | 红色，脆，放冰箱能多放几天口感不变 |\n"
                + "| 香蕉 | 3 | 熟得快，买回来两三天就要吃完 |\n| 黄金奇异果 | 7 | 偏甜，等软了再吃 |\n"
                + "\n## 约1.4倍\n\n| 城市 | 天气 | 气温 | 提醒 |\n|---|---|---:|---|\n| 北京 | 多云转阴 | 18 | 早晚温差大，出门记得带一件外套 |\n"
                + "| 乌鲁木齐 | 晴 | 12 | 紫外线强，注意防晒，多喝水 |\n| 广州 | 雷阵雨 | 27 | 下午有雷阵雨，记得带伞 |\n"
            let big = "## 中途变宽\n\n" + growingTable() + "\n## 长短表3列\n\n" + unevenTable(columns: 3)
                + "\n## 长短表5列\n\n" + unevenTable(columns: 5)
            result["tableShot4"] = await sectionShots(window: shotWindow, source: tableShotSource + eight + moderate, prefix: "shape")
                + sectionShots(window: shotWindow, source: big, prefix: "big-top", viewport: 1_000)
                + sectionShots(window: shotWindow, source: big, prefix: "big-mid", viewport: 1_000, offset: 1_400)
            result["horizontalOverflow"] = shotOverflow
            shotWindow.isHidden = true
            write(result)
        }
        if parts.contains("tableShot3") {
            let shotWindow = UIWindow(windowScene: scene)
            let eight = "\n## 八列\n\n| 代号 | 一季度 | 二季度 | 三季度 | 四季度 | 全年 | 同比 | 备注 |\n|---|---:|---:|---:|---:|---:|---:|---|\n"
                + "| A | 120 | 135 | 128 | 160 | 543 | +8% | 稳定 |\n| B | 98 | 87 | 110 | 102 | 397 | −3% | 二季度有波动 |\n"
                + "| C | 45 | 52 | 61 | 70 | 228 | +21% | 新开的线 |\n"
            let uneven = "## 长短表3列\n\n" + unevenTable(columns: 3) + "\n## 长短表5列\n\n" + unevenTable(columns: 5)
            result["tableShot3"] = await sectionShots(window: shotWindow, source: tableShotSource + eight, prefix: "shape")
                + sectionShots(window: shotWindow, source: uneven, prefix: "uneven-top", viewport: 1_000)
                + sectionShots(window: shotWindow, source: uneven, prefix: "uneven-mid", viewport: 1_000, offset: 1_400)
            result["horizontalOverflow"] = shotOverflow
            shotWindow.isHidden = true
            write(result)
        }
        if parts.contains("tableShot2") {
            let shotWindow = UIWindow(windowScene: scene)
            let source = "## 长短表3列\n\n" + unevenTable(columns: 3) + "\n## 长短表5列\n\n" + unevenTable(columns: 5)
            result["tableShot2"] = await sectionShots(window: shotWindow, source: source, prefix: "uneven-top", viewport: 1_000)
                + sectionShots(window: shotWindow, source: source, prefix: "uneven-mid", viewport: 1_000, offset: 1_400)
            result["horizontalOverflow"] = shotOverflow
            shotWindow.isHidden = true
            write(result)
        }
        if parts.contains("tableShot") {
            let shotWindow = UIWindow(windowScene: scene)
            result["tableShot"] = await sectionShots(window: shotWindow, source: tableShotSource, prefix: "table")
            shotWindow.isHidden = true
            write(result)
        }
        if parts.contains("layoutShot") {
            let shotWindow = UIWindow(windowScene: scene)
            result["layoutShot"] = await sectionShots(window: shotWindow, source: layoutShotSource, prefix: "layout")
            result["layoutShotDark"] = await sectionShots(window: shotWindow, source: layoutShotSource, prefix: "layout-dark", dark: true)
            // 第 50 条（10-19）：代码区换成系统文字框以后，选中跨行的一段（跨过第 20/21 行），按系统"拷贝"，剪贴板里的字和原文一样。
            result["codeCopy"] = codeCopyCheck(window: shotWindow)
            // WENXIA_LAYOUT_SHOT_HOLD=秒：最后一张留在屏幕上，用来手动长按代码看复制出来的是什么。
            if let hold = Int(ProcessInfo.processInfo.environment["WENXIA_LAYOUT_SHOT_HOLD"] ?? "") { await pause(hold * 1_000) }
            shotWindow.isHidden = true
            write(result)
        }
        if wants("stream") {
            let streamWindow = UIWindow(windowScene: scene)
            result["stream"] = await streamReplay(window: streamWindow)
            streamWindow.isHidden = true
            write(result)
        }
        // 问题清单第 50 条（2026-10-17，用户"你先测试50条"）：只在点名时跑（PARTS=openTail），不进 all。
        if parts.contains("openTail") {
            let openWindow = UIWindow(windowScene: scene)
            result["openTail"] = await streamReplay(window: openWindow, source: openTailSource, splitHalves: true)
            openWindow.isHidden = true
            write(result)
        }
        if wants("switch") {
            let switchWindow = UIWindow(windowScene: scene)
            result["switch"] = await switchProbe(window: switchWindow)
            switchWindow.isHidden = true
            write(result)
        }
        if wants("blocks") {
            let blockWindow = UIWindow(windowScene: scene)
            result["blocks"] = await blockCosts(window: blockWindow)
            blockWindow.isHidden = true
            write(result)
        }
        try? Data("{\"done\":true}\n".utf8).write(to: directory.appendingPathComponent("done.json"))
        print("RICH_STRESS_PROBE: done")
    }

    static func write(_ value: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? data.write(to: directory.appendingPathComponent("results.json"))
    }

    // MARK: 1. 解析核对

    static func flatten(_ inlines: [RichMarkdownInline]) -> String {
        inlines.map { inline -> String in
            switch inline {
            case let .text(value): return value
            case .softBreak: return "⏎"
            case .lineBreak: return "↵"
            case let .code(value): return "`\(value)`"
            case let .emphasis(children): return "<em>\(flatten(children))</em>"
            case let .strong(children): return "<b>\(flatten(children))</b>"
            case let .underline(children): return "<u>\(flatten(children))</u>"
            case let .strikethrough(children): return "<del>\(flatten(children))</del>"
            case let .highlight(children): return "<hl>\(flatten(children))</hl>"
            case let .scaled(scale, children): return "<\(scale.rawValue)>\(flatten(children))</\(scale.rawValue)>"
            case let .ruby(base, reading): return "<ruby>\(flatten(base))<rt>\(reading)</rt></ruby>"
            case let .link(destination, _, children): return "<link \(destination ?? "nil")>\(flatten(children))</link>"
            case let .image(source, _, alt): return "<img \(source ?? "nil")>\(flatten(alt))</img>"
            case let .html(value): return "{rawHTML \(value)}"
            case let .math(math): return "{math \(math.isDisplay ? "display" : "inline") \(math.latex.prefix(40))}"
            }
        }.joined()
    }

    static func describe(_ blocks: [RichMarkdownBlock], depth: Int = 0) -> [String] {
        let pad = String(repeating: "  ", count: depth)
        var lines: [String] = []
        for block in blocks {
            switch block {
            case let .heading(level, content):
                lines.append(pad + "h\(level) " + flatten(content))
            case let .paragraph(content):
                lines.append(pad + "p " + String(flatten(content).prefix(160)))
            case let .plainText(text):
                lines.append(pad + "plainText(\(text.utf16.count)) " + String(text.prefix(60)))
            case let .codeBlock(language, code):
                lines.append(pad + "code[\(language ?? "-")] \(code.split(separator: "\n").count) lines")
            case let .mathBlock(math):
                lines.append(pad + "mathBlock " + String(math.latex.prefix(60)).replacingOccurrences(of: "\n", with: "⏎"))
            case let .unorderedList(items):
                lines.append(pad + "ul \(items.count)")
                for item in items {
                    lines.append(pad + "  - item" + (item.checkbox.map { $0 ? " [x]" : " [ ]" } ?? ""))
                    lines += describe(item.blocks, depth: depth + 2)
                }
            case let .orderedList(start, items):
                lines.append(pad + "ol \(items.count) from \(start)")
                for item in items {
                    lines.append(pad + "  - item")
                    lines += describe(item.blocks, depth: depth + 2)
                }
            case let .blockquote(children):
                lines.append(pad + "quote")
                lines += describe(children, depth: depth + 1)
            case let .table(table):
                lines.append(pad + "table \(table.headers.count) cols × \(table.rows.count) rows: "
                    + table.headers.map(flatten).joined(separator: " | "))
                for row in table.rows { lines.append(pad + "  | " + row.map(flatten).joined(separator: " | ")) }
            case let .htmlBlock(value):
                lines.append(pad + "htmlBlock " + String(value.prefix(80)).replacingOccurrences(of: "\n", with: "⏎"))
            case .thematicBreak:
                lines.append(pad + "hr")
            case let .widget(callID, title):
                lines.append(pad + "widget \(callID) \(title)")
            }
        }
        return lines
    }

    static func parseAudit(_ source: String) -> [[String: Any]] {
        var groups: [[String: Any]] = []
        var title = "开头"
        var current: [RichMarkdownBlock] = []
        func flush() {
            if !current.isEmpty || title != "开头" { groups.append(["section": title, "blocks": describe(current)]) }
            current = []
        }
        for block in RichMarkdownParser.parseSafely(source) {
            if case let .heading(level, content) = block, level == 2 {
                flush()
                title = flatten(content)
            } else {
                current.append(block)
            }
        }
        flush()
        return groups
    }

    // MARK: 2–3. 流式回放与完成态截图

    struct Section { let title: String; let start: Int }

    /// 每节再分前后两半，看同一种写法越写越长时是不是越卡。
    static func halves(_ parts: [Section], total: Int) -> [Section] {
        var result: [Section] = []
        for (index, part) in parts.enumerated() {
            let end = index + 1 < parts.count ? parts[index + 1].start : total
            result.append(Section(title: part.title + "·前半", start: part.start))
            result.append(Section(title: part.title + "·后半", start: part.start + (end - part.start) / 2))
        }
        return result
    }

    /// 第 50 条（用户 10-12："部分情况下仍然sse正文会微卡 只是这个有的时候随着富文本闭合 不卡了就"）：
    /// 每节一种写法，写这一节的整个过程中它都没写完（普通段落对照：每段很快写完）。每节约 2400 字。合成文本，不含用户对话。
    static var openTailSource: String {
        // `WENXIA_OPEN_TAIL_TARGET=9600`：每节写长一些（10-19 第 50 条：表格节约 380 行，还在 400 行的小框门槛以下）。
        let target = ProcessInfo.processInfo.environment["WENXIA_OPEN_TAIL_TARGET"].flatMap(Int.init) ?? 2_400
        let sentence = "这一句用来把段落撑长，里面有中文、English words、数字 12345 和标点，看看没写完时每出一个字要花多少。"
        var out = "下面分几节，每节一种写法，写的过程中这一节一直没有结束。\n\n"
        func fill(_ make: (Int) -> String) -> String {
            var section = "", index = 0
            while section.count < target { section += make(index); index += 1 }
            return section
        }
        // `WENXIA_OPEN_TAIL_SECTIONS=代码块,列表`：只放这几节（查某一种写法时配合系统采样用）。
        let only = ProcessInfo.processInfo.environment["WENXIA_OPEN_TAIL_SECTIONS"].map {
            Set($0.split(separator: ",").map(String.init))
        }
        func add(_ title: String, _ body: String) { if only?.contains(title) ?? true { out += "## \(title)\n\n" + body } }
        add("普通段落", fill { "第\($0)段：\(sentence)\n\n" })
        add("长段落", fill { "第\($0)句，\(sentence)" } + "\n\n")
        add("代码块", "```swift\n" + fill { "let value\($0) = compute(\($0), scale: 2.5) // 第 \($0) 行：说明这一步\n" } + "```\n\n")
        add("列表", fill { "- 第\($0)项：带**加粗**和`代码`的说明文字，再多写几个字\n" } + "\n")
        add("表格", "| 编号 | 名称 | 说明 |\n| --- | --- | --- |\n" + fill { "| \($0) | 名称\($0) | 第\($0)行的说明文字 |\n" } + "\n")
        add("引用", fill { "> 第\($0)行引用：\(sentence)\n" } + "\n")
        // 第 50 条实验（10-20，用户："我建议多几行 还有最好每个格子不要太均匀"）：110 行、格子长短不一的三列、五列表。只在点名时放。
        if only?.contains("长短表3列") == true { out += "## 长短表3列\n\n" + unevenTable(columns: 3) + "\n" }
        if only?.contains("长短表5列") == true { out += "## 长短表5列\n\n" + unevenTable(columns: 5) + "\n" }
        // 10-20：开头约 1.2 倍屏宽（该折），第 40 行起冒出很长的格子（超过 1.5 倍也要一直折，不改成左右滑）。
        if only?.contains("中途变宽") == true { out += "## 中途变宽\n\n" + growingTable() + "\n" }
        // 10-20（用户改口："如果以上来就是1.5超过了 然后就滑动 反之如果很久都不超过 中途超过 那就不滑动了 折行"）：
        // 第 1 / 3 / 8 / 30 行才突然超过 1.5 倍屏宽的四张表，看"一上来"看几行选的是滑还是折；名字中途变长的表，看甲、乙前面的行动不动。
        for jump in [1, 3, 8, 30] where only?.contains("突变\(jump)") == true {
            out += "## 突变\(jump)\n\n" + jumpTable(at: jump) + "\n"
        }
        if only?.contains("名字变长") == true { out += "## 名字变长\n\n" + longNameTable() + "\n" }
        // 10-20：长名字在开始折之前就出现（第 2 行），看乙会不会被它撑宽名字列（用户："好"）。
        if only?.contains("名字早变长") == true { out += "## 名字早变长\n\n" + earlyLongNameTable() + "\n" }
        // 第 50 条实验（10-19）：中途隔一阵出现很长一格的表，看列宽变几次、前面已经显示的行会不会被挤得变高。只在点名时放。
        if only?.contains("宽表格") == true {
            out += "## 宽表格\n\n| 编号 | 名称 | 说明 |\n| --- | --- | --- |\n" + fill { index in
                if index == 60 { return "| \(index) | 一个特别长的名字放在第二列 | 短 |\n" }
                if index % 25 == 24 {
                    return "| \(index) | 名称\(index) | 第\(index)行：这一格突然写得很长，用来看前面已经显示的行会不会跟着变宽、变高、跳一下 |\n"
                }
                return "| \(index) | 名称\(index) | 第\(index)行的说明 |\n"
            } + "\n"
        }
        out += "## 结尾\n\n完。\n"
        return out
    }

    /// 110 行、格子长短不一的表（合成文本，按行号算出来，每次一样）。三列：名称 / 数量 / 说明；五列：编号 / 城市 / 人口 / 天气 / 备注。
    /// 长格子隔一阵冒一次，第 70 行以后还有更长的。
    static func unevenTable(columns: Int, rows: Int = 110) -> String {
        func pick<T>(_ list: [T], _ row: Int, _ salt: Int) -> T { list[(row &* 2_654_435_761 &+ salt &* 40_503) % list.count] }
        if columns == 3 {
            let names = ["苹果", "火龙果", "猕猴桃", "车厘子（进口）", "青提", "百香果", "牛油果", "黄金奇异果礼盒装"]
            let counts = ["3", "12", "128", "4096", "7", "65", "1"]
            let notes = ["甜", "一般", "适合做沙拉", "放冰箱能多放几天，但口感会变差", "偏酸", "要等软了再吃",
                         "这一格写得比较长：产地、季节、口感都放在这里"]
            var out = "| 名称 | 数量 | 说明 |\n|---|---:|---|\n"
            for row in 0..<rows {
                var note = pick(notes, row, 3)
                if row % 23 == 11 { note = "这一格突然很长：产地、季节、口感、价格、储存方法、适合谁吃都写在这里，用来看列宽会不会被撑开" }
                if row >= 70, row % 17 == 3 { note += "；后面还补了一句更长的说明，看写到后面列宽还会不会再变" }
                out += "| \(pick(names, row, 1)) | \(pick(counts, row, 2)) | \(note) |\n"
            }
            return out
        }
        let cities = ["北京", "上海", "乌鲁木齐", "呼和浩特", "西双版纳傣族自治州", "广州", "哈尔滨"]
        let weather = ["晴", "多云", "多云转阴", "小雨", "雷阵雨伴有冰雹"]
        let notes = ["—", "无", "周末有活动", "交通管制，绕行", "see details", "记得带伞", "空气质量良，适合户外运动"]
        var out = "| 编号 | 城市 | 人口（万） | 天气 | 备注 |\n|---|---|---:|---|---|\n"
        for row in 0..<rows {
            var note = pick(notes, row, 4)
            if row % 29 == 13 { note = "Road closures on the ring road; expect delays during the evening rush hour" }
            if row >= 70, row % 19 == 5 { note = "这一格很长：活动、交通、天气提醒、注意事项都写在这里，看写到后面列宽会不会再变" }
            let population = [8, 2_189, 405, 345, 130, 1_873, 988][(row &* 3 &+ 1) % 7]
            out += "| A-\(row) | \(pick(cities, row, 2)) | \(population) | \(pick(weather, row, 3)) | \(note) |\n"
        }
        return out
    }

    /// 开头约 1.2 倍屏宽的三列表，第 40 行起隔一阵冒出很长的格子（合成文本）。
    static func growingTable(rows: Int = 90) -> String {
        let notes = ["这一格中等长度，十几个字的说明文字", "短一点的说明", "这一格写得稍微长一些，二十来个字的说明文字"]
        var out = "| 编号 | 名称 | 说明 |\n|---|---|---|\n"
        for row in 0..<rows {
            var note = notes[row % notes.count]
            if row >= 40, row % 15 == 10 {
                note = "从这里开始冒出很长的格子：这一格比前面的都长得多，整张表不折行的话会超过一点五倍屏宽，看会不会一直折、前面的行会不会被挤高"
            }
            out += "| \(row) | 名称\(row % 7 == 3 ? "比较长的一个名字" : "\(row)") | \(note) |\n"
        }
        return out
    }

    /// 前面放得下（约 0.7 倍屏宽），第 `jump` 行突然冒出一格很长的（不折的话约 2 倍屏宽），后面隔两行再来一格（合成文本）。
    static func jumpTable(at jump: Int) -> String {
        let long = "这一格突然写得很长：前面几行都很短，从这一行开始说明文字一下子多了起来，整张表不折的话差不多有两倍屏幕宽"
        var out = "| 编号 | 名称 | 说明 |\n|---|---|---|\n"
        for row in 1...(jump + 6) {
            let note = row == jump || (row > jump && (row - jump) % 3 == 0) ? long : "第\(row)行，短一点的说明文字"
            out += "| \(row) | 名称\(row) | \(note) |\n"
        }
        return out
    }

    /// 一开始约 1.2 倍屏宽（该折），名字都很短；第 15、25 行冒出很长的名字（合成文本）。
    static func longNameTable(rows: Int = 30) -> String {
        let names = ["苹果", "梨", "桃", "橙子", "李子"]
        let notes = ["这一格是中等长度的说明，放不下一整行，要折成两三行来显示", "短的说明", "这一格也比较长，写了产地、季节和口感，折起来两三行"]
        var out = "| 名称 | 数量 | 说明 |\n|---|---:|---|\n"
        for row in 1...rows {
            let name = row == 15 ? "黄金奇异果礼盒装（进口）" : row == 25 ? "新疆阿克苏冰糖心苹果特级大果" : names[row % names.count]
            out += "| \(name) | \(row * 7 % 50 + 1) | \(notes[row % notes.count]) |\n"
        }
        return out
    }

    /// 第 2 行就是很长的名字，前 4 行说明都很短（还放得下、没开始折），第 5 行起说明变长（合成文本）。
    static func earlyLongNameTable(rows: Int = 30) -> String {
        let names = ["苹果", "梨", "桃", "橙子", "李子"]
        let notes = ["这一格是中等长度的说明，放不下一整行，要折成两三行来显示", "短的说明", "这一格也比较长，写了产地、季节和口感，折起来两三行"]
        var out = "| 名称 | 数量 | 说明 |\n|---|---:|---|\n"
        for row in 1...rows {
            let name = row == 2 ? "黄金奇异果礼盒装（进口）" : names[row % names.count]
            out += "| \(name) | \(row * 7 % 50 + 1) | \(row < 5 ? "短的说明" : notes[row % notes.count]) |\n"
        }
        return out
    }

    /// `tableShot2` 用：每张截图里有几个内容比框宽、要左右滑的框，各宽几倍。
    static var shotOverflow: [String: [Double]] = [:]
    /// 每张截图里每张表的样子（列宽、一行几个字、最多折几行），10-20 起。
    static var shotShapes: [String: [String]] = [:]

    /// `tableShot` 用：六种常见表格（两列数字、三列带长说明、六列数字、全是长句、表头比内容长、英文长单词）。合成文本。
    static var tableShotSource: String {
        """
        ## 两列数字

        | 项目 | 数量 |
        |---|---:|
        | 苹果 | 3 |
        | 香蕉 | 12 |
        | 橙子 | 7 |

        ## 三列带长说明

        | 名称 | 数量 | 说明 |
        |---|---:|---|
        | 苹果 | 12 | 红色，脆 |
        | 香蕉 | 3 | 一句比较长的说明，用来看这一列会不会变宽、表格放不下时会不会横向滑动 |
        | **加粗** | −4.5 | `行内代码` |

        ## 六列数字

        | 年份 | 一月 | 二月 | 三月 | 四月 | 五月 |
        |---|---:|---:|---:|---:|---:|
        | 2024 | 12.5 | 13.1 | 9.8 | 11.0 | 14.2 |
        | 2025 | 10.2 | 15.6 | 12.3 | 8.9 | 13.7 |
        | 2026 | 11.8 | 12.0 | 14.5 | 10.1 | 9.6 |

        ## 全是长句

        | 方案 | 优点 | 缺点 |
        |---|---|---|
        | 先画后算 | 打开快，用户马上能看到东西，滑动的时候也不用等 | 第一次显示的位置可能不准，算完以后会挪一下 |
        | 先算后画 | 位置一开始就是准的，不会跳 | 内容多的时候要等一会儿才能看到，长回答尤其明显 |

        ## 表头比内容长

        | 这一列的表头名字特别长 | 另一列表头也不短 | 值 |
        |---|---|---:|
        | 是 | 否 | 1 |
        | 否 | 是 | 2 |

        ## 英文长单词

        | Model | Context window | Notes |
        |---|---:|---|
        | claude-opus-5-5 | 1,000,000 | Supports extended-thinking-with-interleaved-tool-use |
        | claude-haiku-5-5 | 200,000 | Fastest; internationalization-friendly |

        """
    }

    /// `layoutShot` 用：几种引用（短的、长的、里面有列表和代码块的），再是 20 行、21 行、45 行三个代码块（块边界上有空行、
    /// 有中文注释、有一行比屏幕宽），45 行那块放最后，留屏时长按它。合成文本。
    static var layoutShotSource: String {
        func line(_ index: Int) -> String {
            switch index {
            case 20, 21, 40: return ""
            case 7: return "let wide = [" + (0..<40).map { "item\($0)" }.joined(separator: ", ") + "] // 这一行比屏幕宽"
            default: return index % 3 == 0 ? "    // 第 \(index) 行：中文注释，说明这一步" : "let value\(index) = compute(\(index), scale: 2.5)"
            }
        }
        func block(_ count: Int) -> String { "```swift\n" + (1...count).map(line).joined(separator: "\n") + "\n```\n\n" }
        let quotes = "## 引用\n\n> 一行短引用。\n\n> **加粗开头**的引用，第二句比较长，用来折成好几行，看竖条是不是和文字一样高，"
            + "里面还有 `行内代码` 和 English words。\n> 软换行接着写第二行。\n\n"
            + "> 引用里的列表：\n>\n> - 第一项\n> - 第二项，写长一点让它折行，看竖条跟不跟着变高\n>\n> ```swift\n> let x = 1\n> ```\n\n"
            + (0..<12).map { "> 第\($0)行引用：这一句用来把段落撑长，里面有中文、English words、数字 12345 和标点。" }.joined(separator: "\n")
            + "\n\n"
        // 第 50 条（2026-10-18）表格改成按内容定列宽：窄表撑满、宽表横向滑、数字居中。
        let tables = "## 表格\n\n| 名称 | 数量 | 说明 |\n|---|---:|---|\n| 苹果 | 12 | 红色，脆 |\n"
            + "| 香蕉 | 3 | 一句比较长的说明，用来看这一列会不会变宽、表格放不下时会不会横向滑动 |\n"
            + "| **加粗** | −4.5 | `行内代码` |\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n"
        return quotes + tables + "## 二十行\n\n" + block(20) + "## 二十一行\n\n" + block(21) + "## 四十五行\n\n" + block(45)
    }

    /// 以"## "开头的行分节，位置用 UTF-8 偏移，与 `text.utf8.count` 对得上。
    static func sections(_ source: String) -> [Section] {
        var result = [Section(title: "开头", start: 0)]
        var offset = 0
        for line in source.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("## ") { result.append(Section(title: String(line.dropFirst(3).prefix(16)), start: offset)) }
            offset += line.utf8.count + 1
        }
        return result
    }

    static func frameStats(_ deltas: [Double]) -> [String: Any] {
        let sorted = deltas.sorted()
        let p95 = sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * 0.95))]
        return ["frames": deltas.count,
                "over25ms": deltas.filter { $0 > 25 }.count,
                "over50ms": deltas.filter { $0 > 50 }.count,
                "over100ms": deltas.filter { $0 > 100 }.count,
                "maxMS": round1(sorted.last ?? 0), "p95MS": round1(p95),
                "lostMS": round1(deltas.reduce(0) { $0 + max(0, $1 - 16.7) }),
                "seconds": round1(deltas.reduce(0, +) / 1000)]
    }

    static func round1(_ value: Double) -> Double { (value * 10).rounded() / 10 }

    /// 屏幕上那个代码框（`layoutShot` 最后一张是 45 行的代码）：程序选中第 2 行到第 28 行，调系统的"拷贝"，读剪贴板。
    /// 模拟器里手点系统菜单的"拷贝"不一定点得中，所以复制的内容在这里核对；跨行拖选另外手动看过。
    static func codeCopyCheck(window: UIWindow) -> [String: Any] {
        func find(_ view: UIView) -> CodeTextView? {
            if let code = view as? CodeTextView { return code }
            for child in view.subviews { if let found = find(child) { return found } }
            return nil
        }
        guard let view = find(window) else { return ["error": "no code text view"] }
        let text = view.text ?? ""
        let lines = text.components(separatedBy: "\n")
        guard lines.count > 30 else { return ["error": "only \(lines.count) lines"] }
        let start = (lines[0] as NSString).length + 1 + 4
        let end = lines.prefix(27).reduce(0) { $0 + ($1 as NSString).length + 1 } + 14
        view.selectedRange = NSRange(location: start, length: end - start)
        UIPasteboard.general.string = ""
        view.copy(nil)
        let copied = UIPasteboard.general.string ?? ""
        let expected = (text as NSString).substring(with: NSRange(location: start, length: end - start))
        return ["matches": copied == expected, "selected": NSStringFromRange(view.selectedRange),
                "copiedLines": copied.components(separatedBy: "\n").count, "copiedUTF16": (copied as NSString).length,
                "head": String(copied.prefix(24)), "tail": String(copied.suffix(24))]
    }

    /// 逐帧记的计数：封存页宿主、新建的块、宿主当场量高、正文封存一批、积压太多先按纯文字顶上、整篇重新解析、
    /// 留到结束整篇核对、已显示的字被补全，以及第 50 条新加的表格排版、表格量行 / 记着的行、代码框、
    /// 尾巴整段解析、尾巴真解析。
    static let counterNames = ["sealedHost", "blockCreated", "sealedMeasure", "fragmentCommit", "plainFallback",
                               "fullReplace", "deferredReplace", "tailRepair", "tableLayout", "tableRowsMeasured",
                               "tableRowsRemembered", "codeView", "tailWholeParse", "tailParse",
                               "tableChunkDraw", "tableDrawMS", "tableTrim", "tableWidthChange", "tableReflow"]

    static func counterSnapshot() -> [Int] {
        let path = AnswerPathProbe.snapshot()
        return [path[AnswerPathProbe.Point.sealedHostCreated.rawValue], path[AnswerPathProbe.Point.blockCreated.rawValue],
                path[AnswerPathProbe.Point.sealedMeasure.rawValue], ParseCadenceProbe.fragmentCommits,
                ParseCadenceProbe.fallbacks, ParseCadenceProbe.fullReplacements, ParseCadenceProbe.deferredReplacements,
                ParseCadenceProbe.tailRepairs, RichBlockCounters.tableCaches, RichBlockCounters.tableRowsMeasured,
                RichBlockCounters.tableRowsRemembered, RichBlockCounters.codeViews,
                RichBlockCounters.tailWholeParses, StreamingTailParse.regressionParses,
                RichBlockCounters.tableChunkDraws, Int(RichBlockCounters.tableDrawMS), RichBlockCounters.tableChunkTrims,
                RichBlockCounters.tableWidthChanges, RichBlockCounters.tableRowsReflowed]
    }

    /// 两帧之间哪些计数变了、变了多少，例如 "sealedHost+1 blockCreated+3"。
    static func counterDelta(_ before: [Int], _ after: [Int]) -> String {
        zip(counterNames, zip(before, after)).compactMap { name, pair in
            pair.1 != pair.0 ? "\(name)+\(pair.1 - pair.0)" : nil
        }.joined(separator: " ")
    }

    /// 最慢的 3 帧：毫秒、开始后第几秒、网络收到的字节数、那一刻正在写的那一行（UTF-8 位置往前找换行）、这一帧里变了的计数。
    static func worstFrames(_ frames: [(ms: Double, position: Int, t: Double, events: String)], source: String) -> [String] {
        let bytes = Array(source.utf8)
        return frames.sorted { $0.ms > $1.ms }.prefix(3).map { frame in
            let end = min(frame.position, bytes.count)
            var start = end
            while start > 0, bytes[start - 1] != 10 { start -= 1 }
            let line = String(decoding: bytes[start..<end], as: UTF8.self)
            return "\(round1(frame.ms))ms @\(round1(frame.t))s pos=\(frame.position) line=\(line.suffix(40)) [\(frame.events)]"
        }
    }

    static func textViews(_ view: UIView) -> [UITextView] {
        if let textView = view as? UITextView { return [textView] }
        return view.subviews.flatMap(textViews)
    }

    static func collection(_ view: UIView) -> UICollectionView? {
        if let list = view as? UICollectionView { return list }
        for child in view.subviews { if let list = collection(child) { return list } }
        return nil
    }

    static func ancestors(_ view: UIView) -> [String] {
        var names: [String] = []
        var current = view.superview
        while let ancestor = current, names.count < 24 {
            var name = String(String(describing: type(of: ancestor)).prefix(90))
            if let scroll = ancestor as? UIScrollView {
                name += " [scroll w=\(Int(scroll.bounds.width)) contentW=\(Int(scroll.contentSize.width))]"
            }
            names.append(name)
            current = ancestor.superview
        }
        return names
    }

    /// 写完以后从顶滚到底，每停一次查屏幕里所有不滚动的系统文字框：系统排了的字是不是盖住全文。
    static func viewportAudit(window: UIWindow) async -> [String: Any] {
        guard let list = collection(window) else { return ["error": "no list"] }
        // 先停掉自动贴底，不然列表会自己滚回最底下（同 StreamingInteractionRegression 的做法）。
        (list.delegate as? PreparedConversationList.Coordinator)?.parent.scrollController.suspendAutomaticFollowing()
        var checked = Set<ObjectIdentifier>(), partial: [ObjectIdentifier: String] = [:]
        let step = list.bounds.height * 0.6
        var offset = -list.adjustedContentInset.top
        list.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
        list.layoutIfNeeded()
        var stops: [Int] = []
        while true {
            await pause(400)
            stops.append(Int(list.contentOffset.y))
            for view in textViews(window) where !view.isScrollEnabled && !view.isHidden && view.window != nil {
                let frame = view.convert(view.bounds, to: window)
                guard frame.height > 1, frame.minY >= 0, frame.maxY <= window.bounds.height,
                      let layout = view.textLayoutManager, let content = layout.textContentManager,
                      let range = layout.textViewportLayoutController.viewportRange else { continue }
                checked.insert(ObjectIdentifier(view))
                let total = content.offset(from: content.documentRange.location, to: content.documentRange.endLocation)
                let covered = content.offset(from: content.documentRange.location, to: range.endLocation)
                if covered < total {
                    partial[ObjectIdentifier(view)] = "\(type(of: view)) covered=\(covered)/\(total) h=\(Int(view.bounds.height)) "
                        + "container=\(Int(view.textContainer.size.height)) \(String(view.text.prefix(14)))"
                }
            }
            let bottom = list.contentSize.height - list.bounds.height + list.adjustedContentInset.bottom
            if offset >= bottom { break }
            offset = min(bottom, offset + step)
            list.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
            list.layoutIfNeeded()
        }
        return ["checkedViews": checked.count, "partialViews": partial.count, "samples": Array(partial.values.prefix(12)),
                "contentHeight": Double(list.contentSize.height), "stops": stops]
    }

    static func streamReplay(window: UIWindow, source: String = richStressSyntheticSource,
                             splitHalves: Bool = false) async -> [String: Any] {
        let reasoning = String(repeating: "先确认要覆盖哪些写法，再按类别组织示例：图表、公式、折叠、脚注、表情和符号都要有。", count: 8)
        var packets: [StreamingReplayURLProtocol.Packet] = []
        let reasoningCharacters = Array(reasoning)
        var index = 0
        while index < reasoningCharacters.count {
            let end = min(reasoningCharacters.count, index + 5)
            packets.append(StreamingPipelineRegression.packet(["reasoning_content": String(reasoningCharacters[index..<end])], delay: 42))
            index = end
        }
        // 按 Unicode 标量切口，和真实 SSE 一样可能把一个组合表情拆在两口里。
        let scalars = Array(source.unicodeScalars)
        let sizes = [4, 6, 3, 8, 5, 7, 2]
        index = 0
        var count = 0
        while index < scalars.count {
            let end = min(scalars.count, index + sizes[count % sizes.count])
            var piece = String.UnicodeScalarView()
            piece.append(contentsOf: scalars[index..<end])
            packets.append(StreamingPipelineRegression.packet(["content": String(piece)], delay: 42))
            index = end
            count += 1
        }
        packets.append(.init(delayMS: 200, data: Data("data: [DONE]\r\n\r\n".utf8)))
        StreamingReplayURLProtocol.configure(packets)

        let assistant = ChatMessage(role: .assistant, text: "", isStreaming: true)
        let session = ChatSession(messages: [ChatMessage(role: .user, text: "输出大量富文本"), assistant])
        let store = ChatStore(regressionSessions: [session])
        let screen = StreamingReplayScreen()
        let host = UIHostingController(rootView: StreamingReplayRoot(store: store, screen: screen)
            .environment(\.locale, Locale(identifier: "zh_CN")))
        window.rootViewController = host
        window.makeKeyAndVisible()
        await pause(500)

        let id = assistant.id
        var listView: UICollectionView?
        let sampler = FrameSampler(position: { store.message(id: id)?.text.utf8.count ?? 0 }, height: {
            if listView == nil { listView = collection(window) }
            return listView?.contentSize.height ?? 0
        }, counter: counterSnapshot)
        let parts = splitHalves ? halves(sections(source), total: source.utf8.count) : sections(source)
        func sectionIndex(_ position: Int) -> Int { parts.lastIndex { $0.start <= position } ?? 0 }
        var measureMSBySection = Array(repeating: 0.0, count: parts.count)
        // 第 50 条（10-17）：正文尾巴按行封存每节试切、核对、切成、重来各几次。
        var chunkerBySection = Array(repeating: [0, 0, 0, 0, 0, 0, 0], count: parts.count)
        func chunkerCounts() -> [Int] {
            [PendingLineChunker.regressionAttempts, PendingLineChunker.regressionChecked,
             PendingLineChunker.regressionFrozen, PendingLineChunker.regressionResets,
             PendingLineChunker.regressionFailLines, PendingLineChunker.regressionFailHeight,
             PendingLineChunker.regressionFailRest]
        }
        var lastChunker = chunkerCounts()
        // 第 50 条实验（10-18）：尾巴里列表、引用、表格按富文本显示，每节解析了几次、花了多少毫秒。
        var richBySection = Array(repeating: [0.0, 0.0], count: parts.count)
        var lastRich = (StreamingTailParse.regressionParses, StreamingTailParse.regressionParseMS)
        // 第 50 条实验（10-19）：UIKit 表格每节重画了几块、画了多少毫秒；10-20 加上列宽变了几次、前面的行有几行被挤得变高。
        var drawBySection = Array(repeating: [0.0, 0.0, 0.0, 0.0], count: parts.count + 1)
        var lastDraw = (RichBlockCounters.tableChunkDraws, RichBlockCounters.tableDrawMS,
                        RichBlockCounters.tableWidthChanges, RichBlockCounters.tableRowsReflowed)
        // 第 50 条（10-20）：分开记录 App 总 CPU 时间和主线程 CPU 时间。
        // 每节整个 App 用了多少 CPU 毫秒（所有线程）、主线程用了多少。
        var cpuBySection = Array(repeating: [0.0, 0.0], count: parts.count + 1)
        var lastCPU = cpuMS()
        let cpuStart = lastCPU
        let footprintBefore = footprintMB()
        // WENXIA_OPEN_TAIL_SHOTS=1：每进一节拍一张屏幕（写到一半是什么样）。截图本身会让那一刻卡一下，测速时别开。
        let shotsWanted = ProcessInfo.processInfo.environment["WENXIA_OPEN_TAIL_SHOTS"] == "1"
        var shotSection = -1
        var partialViewports = 0
        var partialSamples: [String] = []
        var fullLoadsBySection = Array(repeating: 0, count: parts.count)
        var lastMeasure: [ObjectIdentifier: (ms: Double, real: Int)] = [:]
        var perView: [ObjectIdentifier: [String: Any]] = [:]
        var wide: [ObjectIdentifier: [String: Any]] = [:]
        let screenWidth = window.bounds.width

        sampler.start()
        let started = CACurrentMediaTime()
        var finished = false
        let stream = Task { @MainActor in
            _ = try? await store.regressionStream(assistantID: id)
            finished = true
        }
        var streamEnded: Double?
        var scans = 0
        // `WENXIA_OPEN_TAIL_LIMIT=600`：最多等几秒（1000 行的表要写四分多钟）。
        let limit = ProcessInfo.processInfo.environment["WENXIA_OPEN_TAIL_LIMIT"].flatMap(Double.init) ?? 300
        while CACurrentMediaTime() - started < limit {
            await pause(250)
            scans += 1
            let position = store.message(id: id)?.text.utf8.count ?? 0
            let section = sectionIndex(position)
            let nowChunker = chunkerCounts()
            for k in nowChunker.indices { chunkerBySection[section][k] += nowChunker[k] - lastChunker[k] }
            lastChunker = nowChunker
            richBySection[section][0] += Double(StreamingTailParse.regressionParses - lastRich.0)
            richBySection[section][1] += StreamingTailParse.regressionParseMS - lastRich.1
            lastRich = (StreamingTailParse.regressionParses, StreamingTailParse.regressionParseMS)
            let drawSlot = streamEnded == nil ? section : parts.count
            drawBySection[drawSlot][0] += Double(RichBlockCounters.tableChunkDraws - lastDraw.0)
            drawBySection[drawSlot][1] += RichBlockCounters.tableDrawMS - lastDraw.1
            drawBySection[drawSlot][2] += Double(RichBlockCounters.tableWidthChanges - lastDraw.2)
            drawBySection[drawSlot][3] += Double(RichBlockCounters.tableRowsReflowed - lastDraw.3)
            lastDraw = (RichBlockCounters.tableChunkDraws, RichBlockCounters.tableDrawMS,
                        RichBlockCounters.tableWidthChanges, RichBlockCounters.tableRowsReflowed)
            let nowCPU = cpuMS()
            cpuBySection[drawSlot][0] += nowCPU.process - lastCPU.process
            cpuBySection[drawSlot][1] += nowCPU.main - lastCPU.main
            lastCPU = nowCPU
            // 第 50 条（10-18）：冻住的文字框有一行没画出来。查系统文字框只排了一截（viewport 没盖住全文）的有几个。
            for view in textViews(window) where !view.isScrollEnabled {
                guard let layout = view.textLayoutManager, let content = layout.textContentManager,
                      let range = layout.textViewportLayoutController.viewportRange else { continue }
                let total = content.offset(from: content.documentRange.location, to: content.documentRange.endLocation)
                let covered = content.offset(from: content.documentRange.location, to: range.endLocation)
                let frame = view.convert(view.bounds, to: window)
                guard covered < total, frame.minY >= 0, frame.maxY <= window.bounds.height else { continue }
                partialViewports += 1
                if partialSamples.count < 12 {
                    var fragments: [String] = []
                    layout.enumerateTextLayoutFragments(from: content.documentRange.location, options: []) { fragment in
                        fragments.append("\(Int(fragment.layoutFragmentFrame.minY))-\(Int(fragment.layoutFragmentFrame.maxY))"
                            + "/\(fragment.textLineFragments.count)")
                        return true
                    }
                    partialSamples.append("covered=\(covered)/\(total) bounds=\(view.bounds) content=\(view.contentSize) "
                        + "container=\(view.textContainer.size) tracksH=\(view.textContainer.heightTracksTextView) "
                        + "inset=\(view.textContainerInset) fragments=\(fragments) text=\(view.text.debugDescription.prefix(70))")
                }
            }
            if shotsWanted, section != shotSection {
                shotSection = section
                let format = UIGraphicsImageRendererFormat()
                format.scale = 1.5
                let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
                }
                try? image.pngData()?.write(to: directory.appendingPathComponent(String(format: "tail-%02d.png", section)))
            }
            for view in textViews(window) {
                guard let coordinator = LargePlainTextKitView.coordinator(for: view) else { continue }
                let key = ObjectIdentifier(view)
                let previous = lastMeasure[key] ?? (0, 0)
                measureMSBySection[section] += max(0, coordinator.measureTotalMS - previous.ms)
                fullLoadsBySection[section] += max(0, coordinator.measureRealCount - previous.real)
                lastMeasure[key] = (coordinator.measureTotalMS, coordinator.measureRealCount)
                perView[key] = ["textPrefix": String(view.text.prefix(24)), "textUTF16": view.text.utf16.count,
                                "measureMS": round1(coordinator.measureTotalMS), "fullLoads": coordinator.measureRealCount,
                                "appends": coordinator.measureDeltaCount, "calls": coordinator.measureCallCount]
                let widths = coordinator.measureMirrors.map(\.width)
                guard let widest = widths.max(), widest > screenWidth + 1 else { continue }
                var entry = wide[key] ?? [:]
                if (entry["maxWidth"] as? Double ?? 0) < Double(widest) {
                    entry["maxWidth"] = Double(widest)
                    entry["mirrorWidths"] = widths.map { round1(Double($0)) }
                    entry["textPrefix"] = String(view.text.prefix(30))
                    entry["textUTF16"] = view.text.utf16.count
                    entry["placedFrame"] = NSCoder.string(for: view.convert(view.bounds, to: window))
                    entry["section"] = parts[section].title
                    entry["ancestors"] = ancestors(view)
                }
                entry["scansSeen"] = (entry["scansSeen"] as? Int ?? 0) + 1
                wide[key] = entry
            }
            if store.message(id: id)?.isStreaming == false, streamEnded == nil { streamEnded = CACurrentMediaTime() }
            if finished, let streamEnded, CACurrentMediaTime() - streamEnded > 4 { break }
        }
        sampler.stop()
        _ = await stream.value
        // 写完、收尾也过了 4 秒：这时进程占的内存（和开始前比）。
        let footprintAfter = footprintMB()
        let tableMBAfter = residentTableMB()
        // 第 50 条（10-18）：写完以后从头滚到尾，挨个查不滚动的系统文字框有没有少排的行（框里文字区只盖住一部分）。
        let audit = await viewportAudit(window: window)
        // 第 50 条实验（10-19，用户："假设1000行 …… 再向上滑动会卡顿吗"）：`WENXIA_OPEN_TAIL_SCROLL=3000,10000`，
        // 写完以后按这几种速度（点/秒）从底滑到顶、再滑回底，每一趟记卡顿、重画了几块、表格图和进程内存。
        var scrollPasses: [[String: Any]] = []
        if let speeds = ProcessInfo.processInfo.environment["WENXIA_OPEN_TAIL_SCROLL"], let list = collection(window) {
            for speed in speeds.split(separator: ",").compactMap({ Double($0) }) {
                for up in [true, false] {
                    let top = -list.adjustedContentInset.top
                    let bottom = max(top, list.contentSize.height - list.bounds.height + list.adjustedContentInset.bottom)
                    let from = up ? bottom : top, to = up ? top : bottom
                    list.setContentOffset(CGPoint(x: 0, y: from), animated: false)
                    await pause(800)
                    let before = counterSnapshot()
                    let pass = FrameSampler(position: { 0 })
                    pass.start()
                    await ScrollDriver(list: list, from: from, to: to, speed: CGFloat(speed)).run()
                    pass.stop()
                    await pause(300)
                    var deltas: [Double] = []
                    for i in pass.ticks.indices.dropFirst() { deltas.append((pass.ticks[i].t - pass.ticks[i - 1].t) * 1000) }
                    var row = frameStats(deltas)
                    row["speed"] = speed
                    row["direction"] = up ? "up" : "down"
                    row["distance"] = round1(Double(abs(to - from)))
                    row["events"] = counterDelta(before, counterSnapshot())
                    row["tableResidentMB"] = residentTableMB()
                    row["footprintMB"] = footprintMB().now
                    scrollPasses.append(row)
                }
            }
        }

        // 帧间隔归节：内容还没开始 = 思考阶段；网络结束之后 = 收尾（完成态替换）。
        var reasoningDeltas: [Double] = []
        var tailDeltas: [Double] = []
        var deltas = Array(repeating: [Double](), count: parts.count)
        // 列表内容一帧里变矮（出字时只该变高）或一下高出 40 点以上的，记下在哪一节、差多少：写完换样子那一下会这样。
        var shrinks = Array(repeating: [Double](), count: parts.count + 1)
        var bigGrowths = Array(repeating: [Double](), count: parts.count + 1)
        // 每节最慢的几帧：那一刻网络收到第几个字节、那一行写到哪（10-19：看最长的一帧是封存还是别的）。
        var worst = Array(repeating: [(ms: Double, position: Int, t: Double, events: String)](), count: parts.count + 1)
        let ticks = sampler.ticks
        let contentStarted = ticks.first { $0.position > 0 }?.t ?? .infinity
        if ticks.count > 1 {
            for i in 1..<ticks.count {
                let delta = (ticks[i].t - ticks[i - 1].t) * 1000
                if ticks[i].t < contentStarted { reasoningDeltas.append(delta) }
                else if let streamEnded, ticks[i].t > streamEnded { tailDeltas.append(delta) }
                else { deltas[sectionIndex(ticks[i].position)].append(delta) }
                let step = Double(sampler.heights[i] - sampler.heights[i - 1])
                guard ticks[i].t >= contentStarted, sampler.heights[i - 1] > 0 else { continue }
                let slot = streamEnded.map { ticks[i].t > $0 } == true ? parts.count : sectionIndex(ticks[i].position)
                if step < -0.5 { shrinks[slot].append(round1(step)) }
                if step > 40 { bigGrowths[slot].append(round1(step)) }
                worst[slot].append((delta, ticks[i].position, ticks[i].t - started,
                                    counterDelta(sampler.counters[i - 1], sampler.counters[i])))
            }
        }
        var bySection: [[String: Any]] = []
        for (i, part) in parts.enumerated() {
            var row = frameStats(deltas[i])
            row["section"] = part.title
            row["measureMS"] = round1(measureMSBySection[i])
            row["lineChunker"] = ["attempts": chunkerBySection[i][0], "checked": chunkerBySection[i][1],
                                  "frozen": chunkerBySection[i][2], "resets": chunkerBySection[i][3],
                                  "failLines": chunkerBySection[i][4], "failHeight": chunkerBySection[i][5],
                                  "failRest": chunkerBySection[i][6]]
            row["fullLoads"] = fullLoadsBySection[i]
            row["richTailParses"] = Int(richBySection[i][0])
            row["richTailParseMS"] = round1(richBySection[i][1])
            row["tableChunkDraws"] = Int(drawBySection[i][0])
            row["tableDrawMS"] = round1(drawBySection[i][1])
            row["tableWidthChanges"] = Int(drawBySection[i][2])
            row["tableRowsReflowed"] = Int(drawBySection[i][3])
            row["cpu"] = cpuRow(cpuBySection[i], seconds: row["seconds"] as? Double ?? 0)
            row["heightShrinks"] = shrinks[i]
            row["heightJumpsOver40"] = bigGrowths[i]
            row["worstFrames"] = worstFrames(worst[i], source: source)
            bySection.append(row)
        }
        var reasoningRow = frameStats(reasoningDeltas); reasoningRow["section"] = "思考阶段"
        var tailRow = frameStats(tailDeltas); tailRow["section"] = "网络结束后（完成态替换）"
        tailRow["heightShrinks"] = shrinks[parts.count]
        tailRow["heightJumpsOver40"] = bigGrowths[parts.count]
        tailRow["worstFrames"] = worstFrames(worst[parts.count], source: source)
        tailRow["tableChunkDraws"] = Int(drawBySection[parts.count][0])
        tailRow["tableDrawMS"] = round1(drawBySection[parts.count][1])
        tailRow["tableWidthChanges"] = Int(drawBySection[parts.count][2])
        tailRow["tableRowsReflowed"] = Int(drawBySection[parts.count][3])
        tailRow["cpu"] = cpuRow(cpuBySection[parts.count], seconds: tailRow["seconds"] as? Double ?? 0)
        let cpuEnd = cpuMS()
        let wholeSeconds = CACurrentMediaTime() - started
        let finalText = store.message(id: id)?.text ?? ""
        // 完成后的最后一屏（真实列表）；各节完成态另由 `sectionShots` 单独排版截图。
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.5
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        try? image.pngData()?.write(to: directory.appendingPathComponent("stream-final-screen.png"))
        return ["packets": packets.count, "scans": scans, "finalMatchesSource": finalText == source,
                "lineChunkerHeightSamples": PendingLineChunker.regressionHeightSamples,
                "partialViewports": partialViewports, "partialViewportSamples": partialSamples,
                "viewportAudit": audit,
                "footprintMB": ["beforeStream": footprintBefore.now, "afterDone": footprintAfter.now,
                                "peak": footprintAfter.peak, "peakAfterScroll": footprintMB().peak],
                "tableResidentMBAfterDone": tableMBAfter, "displayScale": Double(window.screen.scale),
                // 第 50 条实验（10-19）：UIKit 表格列宽一共变了几次、已经显示的行一共有几行被挤得变高（写完换定型那张不算）。
                "tableWidthChanges": RichBlockCounters.tableWidthChanges, "tableRowsReflowed": RichBlockCounters.tableRowsReflowed,
                "cpuWhole": cpuRow([cpuEnd.process - cpuStart.process, cpuEnd.main - cpuStart.main], seconds: wholeSeconds),
                "tableShapesAtEnd": tableShapes(in: window),
                "scrollPasses": scrollPasses,
                "sourceUTF16": source.utf16.count,
                "streamSeconds": round1(((streamEnded ?? CACurrentMediaTime()) - started)),
                "reasoning": reasoningRow, "bySection": bySection, "afterNetworkEnd": tailRow,
                "wideMeasureViews": Array(wide.values),
                "textViews": perView.values.sorted { ($0["measureMS"] as? Double ?? 0) > ($1["measureMS"] as? Double ?? 0) }.prefix(12).map { $0 }]
    }

    /// 进程到现在一共用了多少 CPU 毫秒（所有线程），主线程用了多少（要在主线程上调）。
    static func cpuMS() -> (process: Double, main: Double) {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let process = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) * 1_000
            + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000
        var info = thread_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info_data_t>.size / MemoryLayout<integer_t>.size)
        let thread = pthread_mach_thread_np(pthread_self())
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                thread_info(thread, thread_flavor_t(THREAD_BASIC_INFO), $0, &count)
            }
        }
        let main = status == KERN_SUCCESS
            ? Double(info.user_time.seconds + info.system_time.seconds) * 1_000
                + Double(info.user_time.microseconds + info.system_time.microseconds) / 1_000
            : 0
        return (process, main)
    }

    /// 一段时间里 CPU 用了多少毫秒、占这段时间的百分之几（整个 App 可以超过 100%：几个核一起算）。
    static func cpuRow(_ ms: [Double], seconds: Double) -> [String: Double] {
        let wall = max(seconds * 1_000, 1)
        return ["processMS": round1(ms[0]), "mainMS": round1(ms[1]),
                "processPercent": round1(ms[0] / wall * 100), "mainPercent": round1(ms[1] / wall * 100)]
    }

    /// 窗口里每张 UIKit 表格现在的样子（`MarkdownTableScrollView.debugShape`）。
    static func tableShapes(in view: UIView) -> [String] {
        var shapes: [String] = []
        func visit(_ view: UIView) {
            if view.responds(to: NSSelectorFromString("debugShape")), let shape = view.value(forKey: "debugShape") as? String,
               !shape.isEmpty {
                shapes.append(shape)
            }
            view.subviews.forEach(visit)
        }
        visit(view)
        return shapes
    }

    /// 进程现在和最高占的内存（MB，`phys_footprint`，和系统"内存"一栏同一个数）。
    static func footprintMB() -> (now: Double, peak: Double) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        guard result == KERN_SUCCESS else { return (-1, -1) }
        return (round1(Double(info.phys_footprint) / 1_048_576), round1(Double(info.ledger_phys_footprint_peak) / 1_048_576))
    }

    // MARK: 2b. 追加几个字的代价（同一段越长越贵？哪种字最贵？）

    /// 与流式尾巴相同的配置（TextKit 2、按字符换行、正文字号、无内边距）。每步追加 3 个字符，
    /// 然后问尺寸、排版、提交绘制；另一份不进窗口的副本只问尺寸，对应测高草稿框。
    static func appendCost(window: UIWindow) async -> [[String: Any]] {
        let width = window.bounds.width - 32
        let font = UIFont.preferredFont(forTextStyle: .body)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.label]
        let samples: [(String, String)] = [
            ("中文", "天地玄黄宇宙洪荒日月盈昃辰宿列张寒来暑往秋收冬藏闰余成岁律吕调阳云腾致雨露结为霜"),
            ("英文", "The quick brown fox jumps over the lazy dog and keeps running far away "),
            ("表情", "😀 😃 😄 👍🏽 👋🏿 👨‍👩‍👧‍👦 👩‍💻 🏳️‍🌈 🇨🇳 🇯🇵 ❤️ ✅ ☀️ ⚠️ 1️⃣ #️⃣ 🫠 🥹 "),
            ("符号", "∀ ∂ ∃ ∅ ∇ ∈ ∉ ∑ √ ∞ ∫ ≈ ≠ ≤ ≥ ⊂ ⊃ ⊕ ⊗ ⋯ ⇒ ⇔ ℃ ℵ ⅋ ⟹ ₿ "),
        ]
        func makeView() -> UITextView {
            let view = UITextView(frame: CGRect(x: 16, y: 0, width: width, height: 10), textContainer: nil)
            view.isEditable = false
            view.isScrollEnabled = false
            view.backgroundColor = .clear
            view.textContainerInset = .zero
            view.textContainer.lineFragmentPadding = 0
            view.textContainer.lineBreakMode = .byCharWrapping
            return view
        }
        var rows: [[String: Any]] = []
        for (name, unit) in samples {
            let characters = Array(unit)
            for length in [60, 300, 600, 1000, 1500] {
                var base = ""
                var index = 0
                while base.utf16.count < length { base.append(characters[index % characters.count]); index += 1 }
                let visible = makeView()
                let mirror = makeView()
                window.rootViewController?.view.addSubview(visible)
                visible.attributedText = NSAttributedString(string: base, attributes: attributes)
                mirror.attributedText = NSAttributedString(string: base, attributes: attributes)
                _ = mirror.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
                visible.frame.size.height = visible.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
                visible.layoutIfNeeded()
                CATransaction.flush()
                var visibleTotal = 0.0, mirrorTotal = 0.0
                let steps = 30
                for _ in 0..<steps {
                    var piece = ""
                    for _ in 0..<3 { piece.append(characters[index % characters.count]); index += 1 }
                    let appended = NSAttributedString(string: piece, attributes: attributes)
                    let t0 = CACurrentMediaTime()
                    visible.textStorage.append(appended)
                    let size = visible.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
                    visible.frame.size.height = size.height
                    visible.layoutIfNeeded()
                    CATransaction.flush()
                    let t1 = CACurrentMediaTime()
                    mirror.textStorage.append(appended)
                    _ = mirror.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
                    let t2 = CACurrentMediaTime()
                    visibleTotal += t1 - t0
                    mirrorTotal += t2 - t1
                    await Task.yield()
                }
                visible.removeFromSuperview()
                rows.append(["type": name, "paragraphUTF16": length,
                             "visibleMSPerAppend": round1(visibleTotal / Double(steps) * 1000 * 10) / 10,
                             "mirrorMSPerAppend": round1(mirrorTotal / Double(steps) * 1000 * 10) / 10])
            }
        }
        return rows
    }

    /// 追加一次的耗时拆成四步：接字、问尺寸、排版、提交绘制；另量离屏草稿框只问尺寸。三种文字：
    /// 一整段约 1000 UTF-16、同样长度但每约 40 UTF-16 插一个段落分隔符（相当于切好的）、只有 60 UTF-16。
    /// 用来判断哪一步跟"全文长度"挂钩、哪一步只跟"最后一段"挂钩。
    static func appendBreakdown(window: UIWindow) async -> [[String: Any]] {
        let width: CGFloat = 340
        let font = UIFont.preferredFont(forTextStyle: .body)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.label]
        let unit = Array("😀 👍🏽 👨‍👩‍👧‍👦 🏳️‍🌈 🇨🇳 ❤️ ✅ 1️⃣ ☀️ ")
        func build(_ length: Int, cutEvery: Int?) -> (String, Int) {
            var text = "", i = 0, sinceCut = 0
            while text.utf16.count < length {
                let character = unit[i % unit.count]
                text.append(character); i += 1; sinceCut += String(character).utf16.count
                if let cutEvery, sinceCut >= cutEvery { text.append("\u{2029}"); sinceCut = 0 }
            }
            return (text, i)
        }
        var rows: [[String: Any]] = []
        for (name, length, cutEvery) in [("一整段1000", 1_000, nil), ("切好的1000", 1_000, 40), ("短段60", 60, nil),
                                          ("一整段2000", 2_000, nil), ("切好的2000", 2_000, 40)] as [(String, Int, Int?)] {
            let (base, next) = build(length, cutEvery: cutEvery)
            let visible = UITextView(frame: CGRect(x: 16, y: 0, width: width, height: 10), textContainer: nil)
            visible.isEditable = false; visible.isScrollEnabled = false; visible.backgroundColor = .clear
            visible.textContainerInset = .zero; visible.textContainer.lineFragmentPadding = 0
            visible.textContainer.lineBreakMode = .byCharWrapping
            window.rootViewController?.view.addSubview(visible)
            visible.attributedText = NSAttributedString(string: base, attributes: attributes)
            visible.frame.size.height = visible.sizeThatFits(CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)).height + 400
            visible.layoutIfNeeded(); CATransaction.flush()
            let mirror = UITextView(frame: .zero, textContainer: nil)
            mirror.isScrollEnabled = false; mirror.textContainerInset = .zero
            mirror.textContainer.lineFragmentPadding = 0; mirror.textContainer.lineBreakMode = .byCharWrapping
            mirror.textContainer.widthTracksTextView = false; mirror.textContainer.heightTracksTextView = false
            mirror.textContainer.size = CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)
            mirror.attributedText = NSAttributedString(string: base, attributes: attributes)
            _ = mirror.sizeThatFits(CGSize(width: width, height: CGFloat.greatestFiniteMagnitude))
            var tAppend = 0.0, tSize = 0.0, tLayout = 0.0, tFlush = 0.0, tMirror = 0.0
            var index = next
            let steps = 30
            for _ in 0..<steps {
                var piece = ""
                for _ in 0..<3 { piece.append(unit[index % unit.count]); index += 1 }
                let appended = NSAttributedString(string: piece, attributes: attributes)
                let t0 = CACurrentMediaTime()
                visible.textStorage.append(appended)
                let t1 = CACurrentMediaTime()
                _ = visible.sizeThatFits(CGSize(width: width, height: CGFloat.greatestFiniteMagnitude))
                let t2 = CACurrentMediaTime()
                visible.layoutIfNeeded()
                let t3 = CACurrentMediaTime()
                CATransaction.flush()
                let t4 = CACurrentMediaTime()
                mirror.textStorage.append(appended)
                _ = mirror.sizeThatFits(CGSize(width: width, height: CGFloat.greatestFiniteMagnitude))
                let t5 = CACurrentMediaTime()
                tAppend += t1 - t0; tSize += t2 - t1; tLayout += t3 - t2; tFlush += t4 - t3; tMirror += t5 - t4
                await Task.yield()
            }
            func ms(_ value: Double) -> Double { (value / Double(steps) * 1000 * 100).rounded() / 100 }
            rows.append(["text": name, "append": ms(tAppend), "visibleSizeThatFits": ms(tSize), "layout": ms(tLayout),
                         "flush": ms(tFlush), "mirrorAppendAndSize": ms(tMirror)])
            visible.removeFromSuperview()
        }
        return rows
    }

    // MARK: 3. 完成态逐节截图（与已封存块同一个渲染视图）

    /// `viewport` 给了：窗口只开这么高、内容往上挪 `offset` 再截（很高的内容整张截出来是全黑的，10-20 表格 3200 点高时就这样）。
    static func sectionShots(window: UIWindow, source: String = richStressSyntheticSource,
                             prefix: String = "section", dark: Bool = false,
                             viewport: CGFloat? = nil, offset: CGFloat = 0) async -> [String] {
        var groups: [[RichMarkdownBlock]] = [[]]
        for block in RichMarkdownParser.parseSafely(source) {
            if case let .heading(level, _) = block, level == 2, !(groups.last?.isEmpty ?? true) { groups.append([]) }
            groups[groups.count - 1].append(block)
        }
        // `WENXIA_SHOT_CONTENT_WIDTH=280`：正文只有这么宽（聊天里一条回答左右留了边，表格比整屏窄；10-20 起按聊天里的宽度拍）。
        let width = ProcessInfo.processInfo.environment["WENXIA_SHOT_CONTENT_WIDTH"].flatMap(Double.init).map { CGFloat($0) + 32 }
            ?? window.windowScene?.screen.bounds.width ?? 402
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.5
        var names: [String] = []
        let sessionID = UUID()
        for (index, group) in groups.enumerated() {
            let content = VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(group.enumerated()), id: \.offset) { _, block in
                    MarkdownBlockView(block: block, sessionID: sessionID)
                }
            }
            .padding(16)
            .frame(width: width, alignment: .leading)
            .background(dark ? Color.black : Color.white)
            .preferredColorScheme(dark ? .dark : .light)
            let host = UIHostingController(rootView: AnyView(content))
            host.safeAreaRegions = []
            let size = host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
            var height = min(max(size.height, 40), 6_000)
            if let viewport {
                height = viewport
                host.rootView = AnyView(content.offset(y: -offset).frame(width: width, height: viewport, alignment: .top).clipped())
            }
            window.frame = CGRect(x: 0, y: 0, width: width, height: height)
            window.rootViewController = host
            window.makeKeyAndVisible()
            host.view.frame = window.bounds
            await pause(1_500)
            host.view.layoutIfNeeded()
            let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            let name = String(format: "%@-%02d.png", prefix, index)
            try? image.pngData()?.write(to: directory.appendingPathComponent(name))
            names.append(name)
            var ratios: [Double] = []
            func overflow(_ view: UIView) {
                if let scroll = view as? UIScrollView, scroll.bounds.width > 0, scroll.contentSize.width > scroll.bounds.width + 1 {
                    ratios.append(round1(Double(scroll.contentSize.width / scroll.bounds.width)))
                }
                view.subviews.forEach(overflow)
            }
            overflow(host.view)
            shotOverflow[name] = ratios
            shotShapes[name] = tableShapes(in: host.view)
        }
        return names
    }

    // MARK: 4. 切换对话与逐块耗时

    static func switchProbe(window: UIWindow) async -> [String: Any] {
        let old = Date(timeIntervalSinceNow: -3600)
        let empty = ChatSession(title: "空", messages: [])
        let big = ChatSession(title: "压测", messages: [
            ChatMessage(role: .user, text: "第一问"),
            ChatMessage(role: .assistant, text: streamingScreenshotSource, completedAt: old),
            ChatMessage(role: .user, text: "第二问"),
            ChatMessage(role: .assistant, text: streamingCodeCardSource, completedAt: old),
            ChatMessage(role: .user, text: "第三问"),
            ChatMessage(role: .assistant, text: richStressSyntheticSource, completedAt: old),
        ])
        let store = ChatStore(regressionSessions: [empty, big])
        let host = UIHostingController(rootView: ChatView(store: store).preferredColorScheme(.light))
        window.rootViewController = host
        window.makeKeyAndVisible()
        _ = await SessionLoadingRegression.waitVisible(empty.id, after: 0)
        await pause(600)
        var output: [String: Any] = [:]
        for label in ["cold", "warm"] {
            let sampler = FrameSampler { 0 }
            sampler.start()
            let mark = SessionLoadingRegression.events.count
            let begin = CACurrentMediaTime()
            store.selectSession(big)
            let visible = await SessionLoadingRegression.waitVisible(big.id, after: mark)
            let visibleMS = (CACurrentMediaTime() - begin) * 1000
            await pause(2500)
            sampler.stop()
            var deltas: [Double] = []
            let ticks = sampler.ticks
            if ticks.count > 1 { for i in 1..<ticks.count { deltas.append((ticks[i].t - ticks[i - 1].t) * 1000) } }
            var row = frameStats(deltas)
            row["visible"] = visible
            row["visibleMS"] = round1(visibleMS)
            row["longest"] = deltas.sorted(by: >).prefix(5).map(round1)
            row["begin"] = begin
            row["longFrames"] = ticks.indices.dropFirst().filter { (ticks[$0].t - ticks[$0 - 1].t) * 1000 > 40 }
                .map { String(format: "%.3f-%.3f", ticks[$0 - 1].t - begin, ticks[$0].t - begin) }
            row["cacheKeys"] = MarkdownBlockMeasurementCache.probeKeyGroups()
            row["materialization"] = MarkdownBlockMaterialization.events
            MarkdownBlockMaterialization.events = []
            output[label] = row
            let back = SessionLoadingRegression.events.count
            store.selectSession(empty)
            _ = await SessionLoadingRegression.waitVisible(empty.id, after: back)
            await pause(800)
        }
        await SessionSwitchDiagnostics.flush()
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let records = ((try? FileManager.default.contentsOfDirectory(at: SessionSwitchDiagnostics.directory,
                                                                     includingPropertiesForKeys: nil)) ?? [])
            .compactMap { url -> SessionSwitchDiagnostics.Record? in
                guard let data = try? Data(contentsOf: url),
                      let value = try? decoder.decode(SessionSwitchDiagnostics.Record.self, from: data),
                      value.processID == ProcessInfo.processInfo.processIdentifier, value.sessionID == big.id else { return nil }
                return value
            }
            .sorted { $0.sequence < $1.sequence }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(records) {
            try? data.write(to: directory.appendingPathComponent("switch-records.json"))
        }
        output["switchRecords"] = records.count
        return output
    }

    static func kind(_ block: RichMarkdownBlock) -> String {
        switch block {
        case let .heading(level, _): return "heading\(level)"
        case .paragraph: return "paragraph"
        case .plainText: return "plainText"
        case let .codeBlock(language, code): return "code[\(language ?? "-")] \(code.split(separator: "\n").count)行"
        case .mathBlock: return "mathBlock"
        case let .unorderedList(items): return "list \(items.count)项"
        case let .orderedList(_, items): return "orderedList \(items.count)项"
        case .blockquote: return "quote"
        case let .table(table): return "table \(table.headers.count)列×\(table.rows.count)行"
        case .htmlBlock: return "htmlBlock"
        case .thematicBreak: return "hr"
        case .widget: return "widget"
        }
    }

    static func family(_ block: RichMarkdownBlock) -> String {
        switch block {
        case .heading: return "heading"
        case .paragraph: return "paragraph"
        case .plainText: return "plainText"
        case .codeBlock: return "code"
        case .mathBlock: return "math"
        case .unorderedList, .orderedList: return "list"
        case .blockquote: return "quote"
        case .table: return "table"
        case .htmlBlock: return "html"
        case .thematicBreak: return "hr"
        case .widget: return "widget"
        }
    }

    static func blockCosts(window: UIWindow) async -> [String: Any] {
        let width = window.bounds.width - 32
        var rows: [[String: Any]] = []
        var families: [String: (count: Int, measureMS: Double, renderMS: Double)] = [:]
        window.makeKeyAndVisible()
        for (name, source) in [("0915", streamingScreenshotSource), ("codecards", streamingCodeCardSource),
                               ("synthetic", richStressSyntheticSource)] {
            for (index, block) in RichMarkdownParser.parseSafely(source).enumerated() {
                let host = UIHostingController(rootView: MarkdownBlockView(block: block, sessionID: UUID())
                    .frame(width: width)
                    .preferredColorScheme(.light))
                host.safeAreaRegions = []
                let t0 = CACurrentMediaTime()
                let size = host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
                let t1 = CACurrentMediaTime()
                window.rootViewController = host
                host.view.frame = CGRect(x: 0, y: 0, width: width, height: max(1, min(size.height, 20_000)))
                host.view.layoutIfNeeded()
                CATransaction.flush()
                let t2 = CACurrentMediaTime()
                let measureMS = (t1 - t0) * 1000, renderMS = (t2 - t1) * 1000
                rows.append(["source": name, "index": index, "kind": kind(block), "height": round1(Double(size.height)),
                             "measureMS": round1(measureMS), "renderMS": round1(renderMS),
                             "totalMS": round1(measureMS + renderMS)])
                let group = family(block)
                let previous = families[group] ?? (0, 0, 0)
                families[group] = (previous.count + 1, previous.measureMS + measureMS, previous.renderMS + renderMS)
                await Task.yield()
            }
        }
        let top = rows.sorted { ($0["totalMS"] as? Double ?? 0) > ($1["totalMS"] as? Double ?? 0) }.prefix(20).map { $0 }
        let byFamily = families.map { key, value -> [String: Any] in
            ["family": key, "count": value.count, "measureMS": round1(value.measureMS), "renderMS": round1(value.renderMS),
             "totalMS": round1(value.measureMS + value.renderMS)]
        }.sorted { ($0["totalMS"] as? Double ?? 0) > ($1["totalMS"] as? Double ?? 0) }
        return ["blocks": rows.count, "width": Double(width), "top": top, "byFamily": byFamily,
                "totalMS": round1(rows.reduce(0) { $0 + ($1["totalMS"] as? Double ?? 0) })]
    }
}

extension MarkdownBlockMeasurementCache {
    /// 压测探针专用：按（宽度, 环境）分组统计缓存里有多少块、多少个不同编号。
    static func probeKeyGroups() -> [[String: Any]] {
        storage.lock.lock(); defer { storage.lock.unlock() }
        var groups: [String: Set<UUID>] = [:]
        for key in storage.values.keys { groups["\(key.width)|\(key.environment)", default: []].insert(key.id) }
        return groups.map { ["group": $0.key, "ids": $0.value.count] }.sorted { ($0["group"] as! String) < ($1["group"] as! String) }
    }
}
