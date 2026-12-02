/// "思考结束→正文开始"那一瞬间的**逐帧渲染**探针。
///
/// 前两轮修法（尾部空档归零、向下提交滤波）装真机后用户仍报这一刻有问题，
/// 而布局数字已经解释不了它，所以这轮直接量**画出来的画面**：每个 display frame
/// 把列表渲染进灰度缓冲，扫出"最上一处墨迹"和"最下一处墨迹"的屏幕 Y。
/// 内容整体上移 = 两个值一起变小；整体下移 = 一起变大（用户读作"先向下"）；
/// inkBottom 单独变大而 inkTop 不动 = 新行在底边露头。
///
/// 墨迹在 App 内算完只落数字（不看图、不烧额度）；只有当某帧墨迹位移超阈值时，
/// 才把**那一帧已经渲染好的缓冲**编码成 PNG 存盘（每场景最多 4 张），
/// 供人工确认"到底是哪一块在动"。
///
/// 两个场景对照：`burst` 把思考压在正文前一个大包里（用户描述的"极个别"形态，
/// 正文首字到达时思考还有几千字积压）；`trickle` 是思考匀速流完再出正文（无积压）。
/// 2026-09-22 起相位切换不再触发 0.25 秒强制排空，`burst` 的积压改由常规追赶
/// （backlog / 1.5s + 0.6s 低通）平滑放完；两场景的差异现在是"积压大小"本身。
@MainActor
enum WrapMotionProbe {

    private final class Sampler: NSObject {
        struct Frame {
            let t: Double
            let offset: CGFloat
            let contentH: CGFloat
            /// 列表坐标系（原点 = 列表可视区左上角）里最上/最下一处墨迹的 Y。
            /// -1 = 这一帧没抓到墨迹（渲染失败或全白）。
            let inkTop: CGFloat
            let inkBottom: CGFloat
            /// 抓到墨迹的行数，用来区分"没渲染出来"和"真的空"。
            let inkRows: Int
        }
        struct Shot {
            let tMS: Double
            let dInkTop: Double
            let dInkBottom: Double
            let png: Data
        }

        private(set) var frames: [Frame] = []
        private(set) var shots: [Shot] = []
        private weak var collection: UICollectionView?
        private var link: CADisplayLink?
        private var startT: CFTimeInterval = 0
        private var lastCapture: CFTimeInterval = 0
        /// 只截过渡这一段：思考大包在 ~0.3s 到达、正文 ~1s 开始、收尾 ~3s，
        /// 0.8–4.2s 覆盖"思考结束→正文开始→收尾"全过程。
        private let captureFrom: Double = 0.8
        private let captureTo: Double = 4.2
        /// `drawHierarchy(afterScreenUpdates: true)` 会强制提交一次 CA 事务，
        /// 每帧都做会把帧率拖垮、反过来改变要量的时序。按 ~30Hz 采样。
        private let captureInterval: CFTimeInterval = 1.0 / 30.0
        private let maxShots = 4
        private var buffer: [UInt8] = []
        private var bufferW = 0
        private var bufferH = 0

        @objc private func tick(_ link: CADisplayLink) {
            guard let cv = collection, cv.bounds.width > 0, cv.window != nil else { return }
            let t = CACurrentMediaTime()
            if startT == 0 { startT = t; lastCapture = t - captureInterval }
            let rel = t - startT
            var inkTop: CGFloat = -1
            var inkBottom: CGFloat = -1
            var inkRows = 0
            var rendered = false
            if rel >= captureFrom, rel <= captureTo, t - lastCapture >= captureInterval {
                lastCapture = t
                rendered = render(cv)
                if rendered {
                    let scan = inkScan()
                    inkTop = scan.top; inkBottom = scan.bottom; inkRows = scan.rows
                }
            }
            frames.append(Frame(t: t, offset: cv.contentOffset.y, contentH: cv.contentSize.height,
                inkTop: inkTop, inkBottom: inkBottom, inkRows: inkRows))
            guard rendered, frames.count > 1 else { return }
            // 只在墨迹真的跳了这一帧存图：位移阈值 8pt（约三分之一行）。
            let previous = frames[frames.count - 2]
            guard previous.inkTop >= 0, inkTop >= 0 else { return }
            let dTop = Double(inkTop - previous.inkTop)
            let dBottom = Double(inkBottom - previous.inkBottom)
            guard (abs(dTop) > 8 || abs(dBottom) > 8), shots.count < maxShots else { return }
            if let png = encodePNG() {
                shots.append(Shot(tMS: rel * 1000, dInkTop: dTop, dInkBottom: dBottom, png: png))
            }
        }

        /// 把列表可视区渲染进 1px/pt 的灰度缓冲。返回是否成功。
        private func render(_ cv: UICollectionView) -> Bool {
            let w = Int(cv.bounds.width.rounded())
            let h = Int(cv.bounds.height.rounded())
            guard w > 0, h > 0 else { return false }
            if bufferW != w || bufferH != h {
                bufferW = w; bufferH = h
                buffer = [UInt8](repeating: 255, count: w * h)
            } else {
                for index in buffer.indices { buffer[index] = 255 }
            }
            guard let context = CGContext(data: &buffer, width: w, height: h, bitsPerComponent: 8,
                bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            // 翻成 UIKit 方向：缓冲第 0 行 = 列表可视区最上面一行。
            context.translateBy(x: 0, y: CGFloat(h))
            context.scaleBy(x: 1, y: -1)
            UIGraphicsPushContext(context)
            // afterScreenUpdates: true 才会把宿主 SwiftUI/TextKit 层画进来；
            // false 抓出来是全白（本轮第一次跑就是这样瞎掉的）。
            cv.drawHierarchy(in: CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h)),
                afterScreenUpdates: true)
            UIGraphicsPopContext()
            return true
        }

        /// 逐行统计暗像素。**阈值 238 是量出来的，不是拍的**：气泡底色实测 242，
        /// 淡入中的新字（透明度 0.18 起）实测 197～235，已定型正文最暗到 122。
        /// 第一版用 190 当阈值，正好把"刚出现、还在淡入的最新那几行"整片漏掉，
        /// 于是把淡入误读成"视口底部 97～137pt 全白"（2026-09-21 复核：那片区域
        /// 逐行暗像素数是 0/114/0/137/115… 的行纹，是字，不是空白）。
        /// 行判据 ≥8 像素：文本行实测 100+，气泡边缘的抗锯齿零星像素不算一行。
        private func inkScan() -> (top: CGFloat, bottom: CGFloat, rows: Int) {
            guard bufferW > 0, bufferH > 0 else { return (-1, -1, 0) }
            var top = -1
            var bottom = -1
            var rows = 0
            for y in 0..<bufferH {
                let base = y * bufferW
                var dark = 0
                var x = 0
                while x < bufferW {
                    if buffer[base + x] < 238 { dark += 1 }
                    x += 2
                }
                if dark >= 8 {
                    rows += 1
                    if top < 0 { top = y }
                    bottom = y
                }
            }
            return (CGFloat(top), CGFloat(bottom), rows)
        }

        private func encodePNG() -> Data? {
            guard bufferW > 0, bufferH > 0,
                  let context = CGContext(data: &buffer, width: bufferW, height: bufferH,
                    bitsPerComponent: 8, bytesPerRow: bufferW,
                    space: CGColorSpaceCreateDeviceGray(),
                    bitmapInfo: CGImageAlphaInfo.none.rawValue),
                  let image = context.makeImage() else { return nil }
            let rep = UIImage(cgImage: image)
            return rep.pngData()
        }

        func start(_ cv: UICollectionView) {
            collection = cv
            let link = CADisplayLink(target: self, selector: #selector(tick))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            link.add(to: .main, forMode: .common)
            self.link = link
        }
        func stop() { link?.invalidate(); link = nil }
    }

    struct Scenario {
        let name: String
        /// 思考是否压成一个大包（正文首字到达时留下几千字积压）。
        let burstThinking: Bool
    }

    static func run() async -> [String: Any] {
        await run(scenario: Scenario(name: "burst", burstThinking: true))
    }

    private static func run(scenario: Scenario) async -> [String: Any] {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return [:] }
        let thinking = String(repeating: "思考片段：核对记忆边界与措辞，列出学习相关内容，避免替用户记住私人部分。",
            count: 60)
        let bodySource = streamingScreenshotSource
        var packets: [StreamingReplayURLProtocol.Packet] = []
        let thinkChars = Array(thinking)
        if scenario.burstThinking {
            // 一个大包把思考全送完：正文首字到达时思考还有整段积压，触发排空。
            packets.append(StreamingPipelineRegression.packet(
                ["reasoning_content": thinking], delay: 300))
        } else {
            for index in stride(from: 0, to: thinkChars.count, by: 24) {
                packets.append(StreamingPipelineRegression.packet(
                    ["reasoning_content": String(thinkChars[index..<min(index + 24, thinkChars.count)])],
                    delay: 16))
            }
        }
        let bodyChars = Array(bodySource.prefix(1_600))
        for index in stride(from: 0, to: bodyChars.count, by: 24) {
            packets.append(StreamingPipelineRegression.packet(
                ["content": String(bodyChars[index..<min(index + 24, bodyChars.count)])], delay: 16))
        }
        packets.append(.init(delayMS: 400, data: Data("data: [DONE]\n\n".utf8)))
        StreamingReplayURLProtocol.configure(packets)

        let history = ChatMessage(role: .assistant,
            text: (0..<24).map { "## 历史 \($0)\n\n稳定的历史内容，用来让列表有真实的滚动体积。\n\n" }.joined())
        let assistant = ChatMessage(role: .assistant, text: "", isStreaming: true)
        let session = ChatSession(messages: [history, ChatMessage(role: .user, text: "继续"), assistant])
        let store = ChatStore(regressionSessions: [session])
        let screen = StreamingReplayScreen()
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        let host = UIHostingController(
            rootView: StreamingReplayRoot(store: store, screen: screen).preferredColorScheme(.light))
        window.rootViewController = host
        window.makeKeyAndVisible()
        await StreamingPipelineRegression.pause(900)

        var list: PreparedMessageListController?
        for _ in 0..<600 {
            list = StreamingInteractionRegression.findList(host)
            if list != nil { break }
            await StreamingPipelineRegression.pause(10)
        }
        guard let list else { window.isHidden = true; return ["error": "list did not mount"] }

        PreparedConversationList.Coordinator.heightEvents = []
        PreparedConversationList.Coordinator.rowHeightCommits = []
        PreparedConversationList.Coordinator.followDownWrites = []
        let sampler = Sampler()
        sampler.start(list.collection)
        let task = await store.regressionStartManagedStream(assistantID: assistant.id)
        await task.value
        await StreamingPipelineRegression.pause(1_200)
        sampler.stop()
        let frames = sampler.frames
        let shots = sampler.shots
        let heightEvents = PreparedConversationList.Coordinator.heightEvents
        let commits = PreparedConversationList.Coordinator.rowHeightCommits
        let downWrites = PreparedConversationList.Coordinator.followDownWrites
        window.isHidden = true
        guard let first = frames.first else { return ["error": "no frames"] }
        let t0 = first.t

        var shotRecords: [[String: Any]] = []
        for (index, shot) in shots.enumerated() {
            let name = "wrap-\(scenario.name)-\(index).png"
            let url = StreamingPipelineRegression.directory.appendingPathComponent(name)
            try? shot.png.write(to: url)
            shotRecords.append(["file": name, "tMS": shot.tMS,
                "dInkTop": shot.dInkTop, "dInkBottom": shot.dInkBottom])
        }

        let inked = frames.filter { $0.inkTop >= 0 }
        // 相邻"有墨迹帧"的位移：整体下移（inkTop 与 inkBottom 同帧变大）= 用户
        // 看到的"先向下"；inkBottom 单独变大而 inkTop 不动 = 新行在底边露头。
        var jumps: [[String: Any]] = []
        for i in 1..<inked.count {
            let dTop = Double(inked[i].inkTop - inked[i - 1].inkTop)
            let dBottom = Double(inked[i].inkBottom - inked[i - 1].inkBottom)
            let dOffset = Double(inked[i].offset - inked[i - 1].offset)
            let dContent = Double(inked[i].contentH - inked[i - 1].contentH)
            guard dTop > 6 || dBottom > 6 || dTop < -60 || dBottom < -60 else { continue }
            jumps.append([
                "tMS": (inked[i].t - t0) * 1000,
                "dInkTop": dTop, "dInkBottom": dBottom,
                "dOffset": dOffset, "dContent": dContent,
                "inkTop": Double(inked[i].inkTop), "inkBottom": Double(inked[i].inkBottom),
            ])
        }
        let downJumps = jumps.filter { ($0["dInkTop"] as! Double) > 6 && ($0["dInkBottom"] as! Double) > 6 }
        let bottomOnly = jumps.filter { ($0["dInkBottom"] as! Double) > 6 && ($0["dInkTop"] as! Double) <= 6 }
        let samples: [[String: Any]] = frames.map {
            ["tMS": ($0.t - t0) * 1000, "offset": Double($0.offset), "contentH": Double($0.contentH),
             "inkTop": Double($0.inkTop), "inkBottom": Double($0.inkBottom), "inkRows": $0.inkRows]
        }
        let shrinkCommits: [[String: Any]] = commits.filter { $0.to < $0.from - 0.5 }.map {
            ["tMS": ($0.time - t0) * 1000, "from": Double($0.from), "to": Double($0.to), "source": $0.source]
        }
        let followWrites: [[String: Any]] = downWrites.map {
            ["tMS": ($0.time - t0) * 1000, "points": Double($0.points), "source": $0.source]
        }
        let heightEventRecords: [[String: Any]] = heightEvents.map {
            ["tMS": ($0.time - t0) * 1000, "observed": Double($0.observed), "committed": Double($0.committed)]
        }
        let downMax = downJumps.map { $0["dInkTop"] as! Double }.max() ?? 0
        let bottomMax = bottomOnly.map { $0["dInkBottom"] as! Double }.max() ?? 0
        let intervalMS = frames.count > 1
            ? (frames.last!.t - t0) * 1000 / Double(frames.count - 1) : 0
        return [
            "scenario": scenario.name,
            "frames": frames.count,
            "inkedFrames": inked.count,
            "frameIntervalMS": intervalMS,
            "shots": shotRecords,
            "samples": samples,
            "jumps": jumps,
            "wholePageDownJumps": ["count": downJumps.count, "maxPoints": downMax,
                "events": Array(downJumps.prefix(20))],
            "newLineAtBottomEdge": ["count": bottomOnly.count, "maxPoints": bottomMax,
                "events": Array(bottomOnly.prefix(20))],
            "heightEvents": heightEventRecords,
            "heightShrinkCommits": shrinkCommits,
            "followDownWrites": followWrites,
        ]
    }

    static func runAndWrite() async {
        var payload: [String: Any] = [:]
        for scenario in [Scenario(name: "burst", burstThinking: true),
                         Scenario(name: "trickle", burstThinking: false)] {
            payload[scenario.name] = await run(scenario: scenario)
        }
        try! JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
            .write(to: StreamingPipelineRegression.directory
                .appendingPathComponent("wrap-motion.json"))
        print("WRAP_MOTION: 2 scenarios")
    }
}
