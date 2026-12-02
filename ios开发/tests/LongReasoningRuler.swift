// Appended only to the isolated simulator app (prepare-streaming-regressions.mjs). Measurement only for now.
//
// 2026-10-05：用户真机 10-04 18:36 那条回答，思考 14 万字、中间三批工具，越写越卡。手机帧数记录：
// 4～5 万字起每秒帧数下降，最后 15 秒只剩 10～20 帧；思考框每秒测高约 4000 次，还被问到几千点的宽度。
// 以前每次只用"那一层自己的计数"证明不算旧的，没有在真实界面里按长度分档量过整条路径
// （技术原则第 54 条），这把尺子就是补这个。
//
// 样本是开发自写的合成思考（形状照那条：大多是英文和数字、平均每行约 65 字、偶有超长行和中文），
// 不含用户原文。按手机节奏（每 42ms 一口、平均 25 字，约每秒 600 字）走真实的工具循环和真实聊天界面。
// 两种：plain 一口气 14 万字不调工具；tools 照那条的结构，5.1 万字后 4 个工具，再两批各 1 个，最后 8.5 万字。
// 第三种 server（2026-10-05 用户提议"搞个本地服务……来个猛的"）：不走进程内回放，真实网络请求 Mac 上的
// SSE 服务（tests/results/20261005-long-reasoning-ruler/sse-server.py，只听 127.0.0.1），
// 固定给 10 万字思考 + 10 万字 Markdown 正文；收完把最终的思考和正文写进结果目录，由脚本和服务端原文逐字核对。
// 每 250ms 记一次，思考阶段按"已输出的思考长度"分档，正文阶段按"已输出的正文长度"另外分档：
// - 主线程醒着干活的时间、画面帧数、每口发布次数；
// - 测高：每个文字框的草稿框测量次数，分"内容没变的旧段"和"正在长的段"；
// - 被问到超过屏幕宽度的测高宽度和当时的调用栈（回归副本在 measureMirror 之后注入 `noteMirror`）。
@MainActor
enum LongReasoningRuler {
    static var directory: URL { StreamingPipelineRegression.directory.appendingPathComponent("long-reasoning-ruler") }
    static func pause(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
    static func round1(_ value: Double) -> Double { (value * 10).rounded() / 10 }

    // MARK: 测高记录点（回归副本注入，见 prepare-streaming-regressions.mjs）

    static var screenWidth: CGFloat = 0
    static var mirrorCalls = 0
    static var mirrorCreated = 0
    static var callsByCoordinator: [ObjectIdentifier: Int] = [:]
    static var wideWidths: [Int: Int] = [:]
    static var wideFirstSeenAt: [Int: Int] = [:]
    static var staticCoordinators: Set<ObjectIdentifier> = []
    static var currentReasoningLength = 0
    static var stacks: [[String: Any]] = []
    private static var stackSignatures: Set<String> = []
    private static var wideCalls = 0
    private static var staticCalls = 0
    private static var stackAttempts = 0

    static func noteMirror(coordinator: ObjectIdentifier, width: CGFloat, created: Bool) {
        mirrorCalls += 1
        if created { mirrorCreated += 1 }
        callsByCoordinator[coordinator, default: 0] += 1
        let isWide = screenWidth > 0 && width > screenWidth + 1
        if isWide {
            wideCalls += 1
            let key = Int(width.rounded())
            wideWidths[key, default: 0] += 1
            if wideFirstSeenAt[key] == nil { wideFirstSeenAt[key] = currentReasoningLength }
        }
        let isStatic = staticCoordinators.contains(coordinator)
        if isStatic { staticCalls += 1 }
        // 取调用栈很贵，只抽样：超宽的每 25 次、内容没变却又被量的旧段每 300 次取一次，
        // 一共最多试 60 次、同一条路径只留一份，免得记录本身把测量拖慢。
        let wantsWide = isWide && wideCalls % 25 == 1
        let wantsStatic = isStatic && staticCalls % 300 == 1
        guard wantsWide || wantsStatic, stackAttempts < 60 else { return }
        stackAttempts += 1
        let symbols = Array(Thread.callStackSymbols.dropFirst(1).prefix(48))
        let signature = (wantsWide ? "wide:" : "static:") + symbols.prefix(24).map { line in
            line.split(separator: " ", omittingEmptySubsequences: true).dropFirst(3).first.map(String.init) ?? line
        }.joined(separator: "|")
        guard stackSignatures.insert(signature).inserted else { return }
        stacks.append(["kind": wantsWide ? "wide" : "static", "width": round1(Double(width)), "created": created,
                       "reasoningLength": currentReasoningLength, "symbols": symbols])
    }

    // MARK: 合成思考

    /// 确定性的伪随机，同一种子每次生成同样的文本。
    private struct Generator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state >> 33
        }
        mutating func pick<T>(_ values: [T]) -> T { values[Int(next() % UInt64(values.count))] }
        mutating func number(_ scale: Double, digits: Int = 3) -> String {
            let fraction: Double = Double(next() % 100_000) / 100_000.0
            let value: Double = fraction * scale
            return String(format: "%.\(digits)f", value)
        }
    }

    static func syntheticReasoning(characters: Int, seed: UInt64) -> String {
        var generator = Generator(state: seed)
        func sentence() -> String {
            switch generator.next() % 13 {
            case 0: return "Let z = \(generator.number(30, digits: 1)) cm, so z + L/2 = \(generator.number(40)) and the root is \(generator.number(50))."
            case 1: return "Then B(z) is about \(generator.number(10)) mT against the center value \(generator.number(10)) mT."
            case 2: return "Check: \(generator.number(10)) x 0.95 = \(generator.number(10)), which is below \(generator.number(10))."
            case 3: return "Wait, X = \(generator.number(31, digits: 1)) cm means z = \(generator.number(16, digits: 1)) cm."
            case 4: return "U+ = U0 + UB = \(generator.number(1)) + \(generator.number(10)) = \(generator.number(10)) mV."
            case 5: return "Hmm, maybe I should recompute the ratio \(generator.number(1, digits: 4))."
            case 6: return "So the end value is \(generator.number(5)) / \(generator.number(10)) = \(generator.number(100, digits: 1))%."
            case 7: return "再核对一下第 \(generator.next() % 9 + 1) 组：平均值 \(generator.number(10)) mV。"
            case 8: return "OK."
            case 9: return "Interpolate between \(generator.number(10)) and \(generator.number(10)) at step 0.5."
            case 10: return "The sensitivity K_H = \(generator.number(20, digits: 1)) mV/mT stays fixed."
            case 11: return "Row \(generator.next() % 60): \(generator.number(31, digits: 1)) | \(generator.number(10)) | -\(generator.number(10)) | \(generator.number(10))"
            default: return "That matches, moving on to the next point."
            }
        }
        var output = ""
        output.reserveCapacity(characters + 1_024)
        var count = 0
        while count < characters {
            // 平均每行约 65 字：多数一句，少数两句，偶有 4～6 句和 12 句的长行。
            let roll = generator.next() % 100
            let sentences = roll < 80 ? 1 : roll < 95 ? 2 : roll < 99 ? 4 + Int(generator.next() % 3) : 12
            var line = ""
            for index in 0..<sentences {
                if index > 0 { line += " " }
                line += sentence()
            }
            line += generator.next() % 25 == 0 ? "\n\n" : "\n"
            output += line
            count += line.count
        }
        return output
    }

    static let answer = """
    ## 结论

    按上面的模拟条件，中心处磁场约 9.27 mT，端面处约为中心的一半。

    - 均匀区（5% 判据）大约在 4.85～27.15 cm 之间；
    - 正反向读数相减即可消去不等位电势。

    以上是合成样本的回答部分，只用来结束这次回放。
    """

    // MARK: 回放

    typealias Packet = StreamingReplayURLProtocol.Packet

    static func reasoningPackets(_ text: String) -> [Packet] {
        var packets: [Packet] = []
        let characters = Array(text)
        let sizes = [25, 19, 31, 22, 28, 16, 34, 25]
        var index = 0, step = 0
        while index < characters.count {
            let end = min(characters.count, index + sizes[step % sizes.count])
            packets.append(StreamingPipelineRegression.packet(["reasoning_content": String(characters[index..<end])], delay: 42))
            index = end
            step += 1
        }
        return packets
    }

    static func contentPackets(_ text: String) -> [Packet] {
        var packets: [Packet] = []
        let characters = Array(text)
        var index = 0
        while index < characters.count {
            let end = min(characters.count, index + 6)
            packets.append(StreamingPipelineRegression.packet(["content": String(characters[index..<end])], delay: 42))
            index = end
        }
        return packets
    }

    static func raw(_ object: [String: Any], delay: Int) -> Packet {
        let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return .init(delayMS: delay, data: Data("data: ".utf8) + data + Data("\r\n\r\n".utf8))
    }

    static func memoryCalls(_ calls: [(id: String, content: String)]) -> [Packet] {
        calls.enumerated().map { index, call in
            let arguments = String(data: try! JSONSerialization.data(withJSONObject: [
                "purpose": "记下实验条件", "user_message": "我先把这一组条件记下来", "content": call.content
            ], options: [.sortedKeys]), encoding: .utf8)!
            return raw(["choices": [["index": 0, "delta": ["role": "assistant", "tool_calls": [[
                "index": index, "id": call.id, "type": "function",
                "function": ["name": "update_memory", "arguments": arguments]
            ]]]]]], delay: 10)
        } + [raw(["choices": [["index": 0, "delta": [String: String](), "finish_reason": "tool_calls"]]], delay: 10)]
    }

    static let done = Packet(delayMS: 5, data: Data("data: [DONE]\r\n\r\n".utf8))

    // MARK: 采样

    private final class BusyMeter: @unchecked Sendable {
        var busy: Double = 0
        var awakeSince: Double = -1
    }

    @MainActor private final class FrameCounter: NSObject {
        var ticks = 0
        var last: Double = 0
        var maxDelta: Double = 0
        private var link: CADisplayLink?
        @objc private func tick(_ link: CADisplayLink) {
            let now = CACurrentMediaTime()
            if last > 0 { maxDelta = max(maxDelta, now - last) }
            last = now
            ticks += 1
        }
        func start() {
            let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            link.add(to: .main, forMode: .common)
            self.link = link
        }
        func stop() { link?.invalidate(); link = nil }
    }

    static func textViews(_ view: UIView) -> [UITextView] {
        if let textView = view as? UITextView { return [textView] }
        return view.subviews.flatMap(textViews)
    }

    static func ancestors(_ view: UIView) -> [String] {
        var names: [String] = []
        var current = view.superview
        while let ancestor = current, names.count < 24 {
            names.append(String(String(describing: type(of: ancestor)).prefix(90)))
            current = ancestor.superview
        }
        return names
    }

    struct Variant {
        let name: String
        let scripts: [[Packet]]
        let totalReasoning: Int
        /// 有值时走真实网络到这个地址（本机 SSE 服务），不用回放。
        var baseURL: String? = nil
    }

    static func variants(scale: Double) -> [Variant] {
        func size(_ value: Int) -> Int { max(400, Int(Double(value) * scale)) }
        let tag = String(UUID().uuidString.prefix(6))
        let plainReasoning = syntheticReasoning(characters: size(140_867), seed: 20261005)
        let plain = Variant(name: "plain", scripts: [
            reasoningPackets(plainReasoning) + contentPackets(answer) + [done]
        ], totalReasoning: plainReasoning.utf16.count)
        let r1 = syntheticReasoning(characters: size(51_362), seed: 1)
        let r2 = syntheticReasoning(characters: size(1_680), seed: 2)
        let r3 = syntheticReasoning(characters: size(2_536), seed: 3)
        let r4 = syntheticReasoning(characters: size(85_289), seed: 4)
        let tools = Variant(name: "tools", scripts: [
            reasoningPackets(r1) + contentPackets("好的，我先把数据整理一下。")
                + memoryCalls((1...4).map { ("call_ruler_1_\($0)", "回归测量记忆 \(tag)-1-\($0)") }) + [done],
            reasoningPackets(r2) + memoryCalls([("call_ruler_2_1", "回归测量记忆 \(tag)-2")]) + [done],
            reasoningPackets(r3) + memoryCalls([("call_ruler_3_1", "回归测量记忆 \(tag)-3")]) + [done],
            reasoningPackets(r4) + contentPackets(answer) + [done],
        ], totalReasoning: (r1 + r2 + r3 + r4).utf16.count)
        var all = [plain, tools]
        if let server = ProcessInfo.processInfo.environment["WENXIA_RULER_SERVER"], !server.isEmpty {
            let expected = Int(ProcessInfo.processInfo.environment["WENXIA_RULER_SERVER_REASONING"] ?? "") ?? 100_000
            all.append(Variant(name: "server", scripts: [], totalReasoning: expected, baseURL: server))
        }
        return all
    }

    static func run() async {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let environment = ProcessInfo.processInfo.environment
        let scale = Double(environment["WENXIA_RULER_SCALE"] ?? "1") ?? 1
        let parts = Set((environment["WENXIA_RULER_PARTS"] ?? "plain,tools").split(separator: ",").map(String.init))
        let limitOverride = Double(environment["WENXIA_RULER_LIMIT_SECONDS"] ?? "")
        var result: [String: Any] = [
            "note": "合成样本、模拟器测量；绝对数值不代表手机，只看长档和短档之间的差别",
            "scale": scale,
            "screen": ["width": Double(scene.screen.bounds.width), "scale": Double(scene.screen.scale)],
            "diagnostics": environment["WENXIA_DIAGNOSTIC_PROBES"] ?? "",
        ]
        for variant in variants(scale: scale) where parts.contains(variant.name) {
            let window = UIWindow(windowScene: scene)
            result[variant.name] = await replay(variant, window: window, scale: scale, limitOverride: limitOverride)
            window.isHidden = true
            write(result)
            await pause(1_000)
        }
        try? Data("{\"done\":true}\n".utf8).write(to: directory.appendingPathComponent("done.json"))
        print("LONG_REASONING_RULER: done")
    }

    static func write(_ value: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? data.write(to: directory.appendingPathComponent("results.json"))
    }

    static func replay(_ variant: Variant, window: UIWindow, scale: Double, limitOverride: Double? = nil) async -> [String: Any] {
        StreamingReplayURLProtocol.configureRequests(variant.scripts)
        RegressionToolLoopProbe.lastError = nil
        let assistant = ChatMessage(role: .assistant, text: "", isStreaming: true)
        let session = ChatSession(title: "长思考测量 \(variant.name)",
                                  messages: [ChatMessage(role: .user, text: "模拟霍尔效验证实验数据"), assistant])
        let store = ChatStore(regressionSessions: [session])
        window.rootViewController = UIHostingController(rootView: ChatView(store: store).preferredColorScheme(.dark))
        window.makeKeyAndVisible()
        screenWidth = window.bounds.width
        _ = await SessionLoadingRegression.waitVisible(session.id, after: 0)
        await pause(400)

        mirrorCalls = 0; mirrorCreated = 0; callsByCoordinator = [:]; wideWidths = [:]; wideFirstSeenAt = [:]
        staticCoordinators = []; stacks = []; stackSignatures = []; currentReasoningLength = 0
        wideCalls = 0; staticCalls = 0; stackAttempts = 0
        var publications = 0
        let previousRecorder = StreamingRevealModel.publicationRecorder
        StreamingRevealModel.publicationRecorder = { _ in publications += 1 }
        defer { StreamingRevealModel.publicationRecorder = previousRecorder }

        let meter = BusyMeter()
        let observer = CFRunLoopObserverCreateWithHandler(kCFAllocatorDefault,
            CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { _, activity in
            let now = CACurrentMediaTime()
            if activity == .afterWaiting {
                meter.awakeSince = now
            } else if meter.awakeSince > 0 {
                meter.busy += now - meter.awakeSince
                meter.awakeSince = -1
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        defer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
        let frames = FrameCounter()
        frames.start()
        defer { frames.stop() }

        let id = assistant.id
        let loop = await store.regressionStartManagedToolLoop(assistantID: id,
            baseURL: variant.baseURL ?? "https://replay.invalid/v1")
        var finished = false
        let watcher = Task { @MainActor in _ = await loop.value; finished = true }

        struct ViewState { var utf16: Int; var calls: Int }
        var views: [ObjectIdentifier: ViewState] = [:]
        var samples: [[String: Any]] = []
        var wideViews: [String: [String: Any]] = [:]
        var last = (t: CACurrentMediaTime(), busy: meter.busy, ticks: frames.ticks, publications: publications,
                    mirror: mirrorCalls, created: mirrorCreated)
        // 2026-10-05 正文那条路各层的重算次数（`AnswerPathProbe`）和"块换真身"发布次数，按采样取差值。
        var lastProbe = AnswerPathProbe.snapshot()
        func materializationRevisions() -> Int {
            MarkdownBlockMaterialization.live.allObjects.reduce(0) { $0 + Int(truncatingIfNeeded: $1.revision) }
        }
        var lastMaterialization = materializationRevisions()
        let started = last.t
        var finishedAt: Double?
        var quietSamples = 0
        let limit = limitOverride ?? (60 + 360 * max(scale, 0.05))
        while CACurrentMediaTime() - started < limit {
            await pause(250)
            let now = CACurrentMediaTime()
            let message = store.message(id: id)
            let reasoningLength = message?.reasoningText.utf16.count ?? 0
            let answerLength = message?.text.utf16.count ?? 0
            currentReasoningLength = reasoningLength
            // 每个文字框：内容长度没变的算"旧段"，变了的算"正在长的段"，各自记这段时间里被测量了几次。
            var staticMirror = 0, growingMirror = 0, staticViews = 0, growingViews = 0
            var nextStatic: Set<ObjectIdentifier> = []
            let liveViews = textViews(window)
            for view in liveViews {
                guard let coordinator = LargePlainTextKitView.coordinator(for: view) else { continue }
                let key = ObjectIdentifier(coordinator)
                let utf16 = view.text.utf16.count
                let calls = callsByCoordinator[key] ?? 0
                let previous = views[key]
                let delta = calls - (previous?.calls ?? 0)
                if let previous, previous.utf16 == utf16 {
                    staticViews += 1; staticMirror += delta; nextStatic.insert(key)
                } else {
                    growingViews += 1; growingMirror += delta
                }
                views[key] = ViewState(utf16: utf16, calls: calls)
                let widest = coordinator.measureMirrors.map(\.width).max() ?? 0
                if widest > screenWidth + 1 {
                    let name = "\(Int(widest.rounded()))"
                    if wideViews[name] == nil {
                        wideViews[name] = ["width": round1(Double(widest)), "textUTF16": utf16,
                                           "reasoningLength": reasoningLength,
                                           "mirrorWidths": coordinator.measureMirrors.map { round1(Double($0.width)) },
                                           "placedFrame": NSCoder.string(for: view.convert(view.bounds, to: window)),
                                           "ancestors": ancestors(view)]
                    }
                }
            }
            staticCoordinators = nextStatic
            let elapsed = now - last.t
            let progress = StreamingReplayURLProtocol.progress()
            let probe = AnswerPathProbe.snapshot()
            let probeDelta = zip(probe, lastProbe).map { $0 - $1 }
            lastProbe = probe
            let materialization = materializationRevisions()
            let materializationDelta = materialization - lastMaterialization
            lastMaterialization = materialization
            samples.append([
                "t": round1(now - started), "reasoning": reasoningLength, "answer": answerLength,
                "request": progress.requests,
                "rounds": message?.processSegments.contains { $0.reasoningBoundary != nil } == true,
                "ms": round1(elapsed * 1000), "busyMS": round1((meter.busy - last.busy) * 1000),
                "frames": frames.ticks - last.ticks, "maxFrameMS": round1(frames.maxDelta * 1000),
                "publications": publications - last.publications,
                "mirror": mirrorCalls - last.mirror, "created": mirrorCreated - last.created,
                "staticMirror": staticMirror, "growingMirror": growingMirror,
                "staticViews": staticViews, "growingViews": growingViews, "textViews": liveViews.count,
                "probe": probeDelta, "materialization": materializationDelta,
            ])
            frames.maxDelta = 0
            let publishedThisSample = publications - last.publications
            last = (now, meter.busy, frames.ticks, publications, mirrorCalls, mirrorCreated)
            if finished, finishedAt == nil { finishedAt = now }
            // 网络收完后显示还要追一会儿：等连续 1 秒没有新的发布再停（最多再等 90 秒）。
            quietSamples = publishedThisSample == 0 && finished ? quietSamples + 1 : 0
            if let finishedAt, now - finishedAt > 3, quietSamples >= 4 || now - finishedAt > 90 { break }
        }
        watcher.cancel()
        let final = store.message(id: id)

        // 思考阶段按已输出的思考长度分档，正文阶段按已输出的正文长度分档（满量程每档 1 万字）。
        let bucket = max(1_000, Int((10_000 * scale).rounded()))
        func sum(_ rows: [[String: Any]], _ key: String) -> Double {
            rows.reduce(0) { $0 + (($1[key] as? Double) ?? Double($1[key] as? Int ?? 0)) }
        }
        func bucketed(_ rows: [[String: Any]], by key: String) -> [[String: Any]] {
            var grouped: [Int: [[String: Any]]] = [:]
            for sample in rows { grouped[(sample[key] as? Int ?? 0) / bucket, default: []].append(sample) }
            return grouped.keys.sorted().map { index in
                let rows = grouped[index]!
                let seconds = sum(rows, "ms") / 1000
                let publicationCount = max(1, sum(rows, "publications"))
                var perPublication: [String: Double] = [:]
                for point in AnswerPathProbe.Point.allCases {
                    var total = 0
                    for row in rows { total += (row["probe"] as? [Int])?[point.rawValue] ?? 0 }
                    perPublication[point.name] = round1(Double(total) / publicationCount)
                }
                let materializationPerPublication = round1(sum(rows, "materialization") / publicationCount)
                return ["from": index * bucket, "to": (index + 1) * bucket, "samples": rows.count,
                        "seconds": round1(seconds),
                        "busyPercent": round1(sum(rows, "busyMS") / max(1, sum(rows, "ms")) * 100),
                        "framesPerSecond": round1(sum(rows, "frames") / max(0.001, seconds)),
                        "publicationsPerSecond": round1(sum(rows, "publications") / max(0.001, seconds)),
                        "busyMSPerPublication": round1(sum(rows, "busyMS") / publicationCount),
                        "mirrorPerSecond": round1(sum(rows, "mirror") / max(0.001, seconds)),
                        "mirrorPerPublication": round1(sum(rows, "mirror") / publicationCount),
                        "staticMirrorPerPublication": round1(sum(rows, "staticMirror") / publicationCount),
                        "growingMirrorPerPublication": round1(sum(rows, "growingMirror") / publicationCount),
                        "mirrorsCreated": Int(sum(rows, "created")),
                        "textViewsAtEnd": rows.last?["textViews"] ?? 0,
                        "maxFrameMS": rows.map { $0["maxFrameMS"] as? Double ?? 0 }.max() ?? 0,
                        "rounds": rows.contains { $0["rounds"] as? Bool == true },
                        "perPublication": perPublication,
                        "materializationPerPublication": materializationPerPublication]
            }
        }
        let thinking = samples.filter { ($0["reasoning"] as? Int ?? 0) > 0 && ($0["answer"] as? Int ?? 0) == 0 }
        let answering = samples.filter { ($0["answer"] as? Int ?? 0) > 0 }
        let buckets = bucketed(thinking, by: "reasoning")
        let answerBuckets = bucketed(answering, by: "answer")
        if variant.baseURL != nil {
            // 合成样本，不是用户内容：留给脚本和服务端的原文逐字核对。
            try? (final?.reasoningText ?? "").write(to: directory.appendingPathComponent("server-final-reasoning.txt"),
                                                    atomically: true, encoding: .utf8)
            try? (final?.text ?? "").write(to: directory.appendingPathComponent("server-final-answer.txt"),
                                           atomically: true, encoding: .utf8)
        }
        return ["reasoningExpected": variant.totalReasoning,
                "answerFinal": final?.text.utf16.count ?? 0,
                "loopError": RegressionToolLoopProbe.lastError ?? "",
                "answerBuckets": answerBuckets,
                "reasoningFinal": final?.reasoningText.utf16.count ?? 0,
                "answerMatches": final?.text == answer, "finished": finishedAt != nil,
                "toolLines": final?.processSegments.filter { $0.kind == .toolActivity }.count ?? 0,
                "seconds": round1((finishedAt ?? CACurrentMediaTime()) - started),
                "bucketSize": bucket, "buckets": buckets,
                "mirrorCalls": mirrorCalls, "mirrorCreated": mirrorCreated,
                "wideWidths": wideWidths.sorted { $0.value > $1.value }.prefix(24).map {
                    ["width": $0.key, "calls": $0.value, "firstSeenAtReasoning": wideFirstSeenAt[$0.key] ?? -1]
                },
                "wideViews": Array(wideViews.values.prefix(12)),
                "stacks": stacks, "samples": samples]
    }
}
