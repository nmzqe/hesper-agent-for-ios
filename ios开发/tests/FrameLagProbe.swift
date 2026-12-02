/// 清单第 2 项的帧级探针：量化"内容长高 → 高度提交 → 跟随偏移写入"之间的滞后。
///
/// 三个时间戳来源：
/// - `Coordinator.heightEvents`：宿主子视图按新高度排好的时刻，也就是屏幕上内容
///   **真正变高**的时刻；同时记录此刻 collection layout 还承诺的旧高度，差值就是
///   被 `clipsToBounds` 裁掉、用户还看不见的点数；
/// - `Coordinator.applyTimestamps`：高度提交与跟随偏移写入（同一个事务，`apply()`
///   里 `target = maximum` 那次 `setContentOffset`）；
/// - 探针自己的 CADisplayLink：每帧采样 distance-from-bottom，跟随完美时恒为 0。
///
/// 于是"往下挤／不连贯"可以被拆成两个可测的量：裁剪量（内容已经画了但被裁掉几点、
/// 裁了多久）和跟随滞后（apply 之后视口离真底还有几点、几帧）。只出指标不出断言；
/// 断言等清单第 3 项改完再加。
@MainActor
enum FrameLagProbe {

    private final class Sampler: NSObject {
        var samples: [(t: Double, dist: CGFloat, contentH: CGFloat, offset: CGFloat)] = []
        /// 第 262 条（11-25）：每帧屏幕上已经出到的正文字数，用来把"行变矮"对到正在出哪一段字。
        var shown: [(t: Double, count: Int)] = []
        var shownCount: (() -> Int?)?
        private weak var list: UICollectionView?
        private var link: CADisplayLink?

        @objc private func tick(_ link: CADisplayLink) {
            guard let list, list.bounds.height > 0 else { return }
            let bottom = list.contentSize.height - list.bounds.height + list.adjustedContentInset.bottom
            let now = CACurrentMediaTime()
            samples.append((now, bottom - list.contentOffset.y,
                list.contentSize.height, list.contentOffset.y))
            if let count = shownCount?() { shown.append((now, count)) }
        }

        func start(_ list: UICollectionView) {
            self.list = list
            let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            link.add(to: .main, forMode: .common)
            self.link = link
        }

        func stop() { link?.invalidate(); link = nil }
    }

    private static func percentile(_ sorted: [Double], _ fraction: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let position = Int((Double(sorted.count - 1) * fraction).rounded())
        return sorted[min(sorted.count - 1, max(0, position))]
    }

    struct Scenario {
        let name: String
        let gapMS: Int
        let thinkRepeat: Int
        /// 第 263 条（11-25）：正文每包几个字、隔多久一包、只放前多少字（0 = 全部）。原来六个场景都是 24 字 / 16ms（约 1500 字/秒）。
        var chunk = 24
        var delayMS = 16
        var limit = 0
        static let matrix: [Scenario] = [
            Scenario(name: "plain", gapMS: 0, thinkRepeat: 0),
            // 约 300 字/秒（DeepSeek 快的时候）、约 60 字/秒（慢模型）。
            Scenario(name: "fast300", gapMS: 0, thinkRepeat: 0, chunk: 6, delayMS: 20),
            Scenario(name: "slow60", gapMS: 0, thinkRepeat: 0, chunk: 3, delayMS: 50, limit: 3_000),
            Scenario(name: "think2s-gap0", gapMS: 0, thinkRepeat: 60),
            Scenario(name: "think2s-gap200", gapMS: 200, thinkRepeat: 60),
            Scenario(name: "think2s-gap400", gapMS: 400, thinkRepeat: 60),
            Scenario(name: "think2s-gap800", gapMS: 800, thinkRepeat: 60),
            Scenario(name: "think6s-gap400", gapMS: 400, thinkRepeat: 180),
        ]
    }

    /// 任何 400ms 窗口内行高增长的最大值 = "最坏冲量"。不依赖通道标记，
    /// 对空窗 0 的场景也成立。
    private static func worstSurge(_ rows: [[String: Any]]) -> (points: Double, atMS: Double) {
        var best = (0.0, 0.0)
        for (i, row) in rows.enumerated() {
            let start = row["tMS"] as! Double
            var sum = 0.0
            for other in rows[i...] {
                let t = other["tMS"] as! Double
                guard t - start <= 400 else { break }
                sum += max(0, other["stepPoints"] as! Double)
            }
            if sum > best.0 { best = (sum, start) }
        }
        return best
    }

    static func run() async -> [String: Any] {
        await run(scenario: .matrix[0])
    }

    private static func run(scenario: Scenario) async -> [String: Any] {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return [:] }
        let source = scenario.limit > 0 ? String(streamingScreenshotSource.prefix(scenario.limit)) : streamingScreenshotSource
        let characters = Array(source)
        var packets: [StreamingReplayURLProtocol.Packet] = []
        if scenario.thinkRepeat > 0 {
            let thinking = String(repeating: "思考片段：核对记忆边界与措辞，列出学习相关内容，避免替用户记住私人部分。",
                count: scenario.thinkRepeat)
            let thinkChars = Array(thinking)
            for index in stride(from: 0, to: thinkChars.count, by: 24) {
                packets.append(StreamingPipelineRegression.packet(
                    ["reasoning_content": String(thinkChars[index..<min(index + 24, thinkChars.count)])],
                    delay: 16
                ))
            }
            // 思考通道结束到正文首字之间的自然空窗。
            if scenario.gapMS > 0 {
                packets.append(.init(delayMS: scenario.gapMS, data: Data(": heartbeat\r\n\r\n".utf8)))
            }
        }
        for index in stride(from: 0, to: characters.count, by: scenario.chunk) {
            packets.append(StreamingPipelineRegression.packet(
                ["content": String(characters[index..<min(index + scenario.chunk, characters.count)])],
                delay: scenario.delayMS
            ))
        }
        packets.append(.init(delayMS: 300, data: Data("data: [DONE]\n\n".utf8)))
        StreamingReplayURLProtocol.configure(packets)

        let history = ChatMessage(role: .assistant,
            text: (0..<30).map { "## 历史 \($0)\n\n稳定的历史内容，用来让列表有真实的滚动体积。\n\n" }.joined())
        let assistant = ChatMessage(role: .assistant, text: "", isStreaming: true)
        let session = ChatSession(messages: [history, ChatMessage(role: .user, text: "继续"), assistant])
        let store = ChatStore(regressionSessions: [session])
        let screen = StreamingReplayScreen()
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        let host = UIHostingController(
            rootView: StreamingReplayRoot(store: store, screen: screen).preferredColorScheme(.light)
        )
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
        PreparedConversationList.Coordinator.applyTimestamps = []
        PreparedConversationList.Coordinator.rowHeightCommits = []
        PreparedConversationList.Coordinator.shrinkDecisions = []
        PreparedConversationList.Coordinator.followDownWrites = []
        let sampler = Sampler()
        let assistantID = assistant.id
        sampler.shownCount = {
            StreamingRevealProgress.shown(messageID: assistantID, answerSourceID: assistantID, reasoning: "",
                                          reasoningSourceID: assistantID, reasoningStart: 0).text?.count
        }
        sampler.start(list.collection)
        let task = await store.regressionStartManagedStream(assistantID: assistant.id)
        await task.value
        // EOF 时刻。本批最关键的一条切分：流式**进行中**和收尾**之后**是两个
        // 完全不同的机制，混在一份统计里会得出错误结论（上一批就是这样把
        // "收尾塌陷"当成了"换行塌陷"）。
        let streamEndedAt = CACurrentMediaTime()
        await StreamingPipelineRegression.pause(1_400)
        sampler.stop()
        let events = PreparedConversationList.Coordinator.heightEvents
        let applies = PreparedConversationList.Coordinator.applyTimestamps
        let commits = PreparedConversationList.Coordinator.rowHeightCommits
        let decisions = PreparedConversationList.Coordinator.shrinkDecisions
        let downWrites = PreparedConversationList.Coordinator.followDownWrites
        let samples = sampler.samples
        window.isHidden = true

        var lagMS: [Double] = []
        var clipped: [Double] = []
        var rows: [[String: Any]] = []
        var lastObserved: [UUID: CGFloat] = [:]
        var perRow: [String: Int] = [:]
        for event in events {
            let nextApply = applies.first { $0 >= event.time }
            let lag = nextApply.map { ($0 - event.time) * 1000 } ?? -1
            let clip = Double(event.observed - event.committed)
            let step = Double(event.observed - (lastObserved[event.id] ?? event.committed))
            lastObserved[event.id] = event.observed
            lagMS.append(lag)
            clipped.append(clip)
            // 行归属：塌陷到底发生在流式行还是历史行，决定钳制该加在哪一条上。
            let key = event.id == assistant.id ? "streaming" : event.id.uuidString.prefix(4).description
            perRow[String(key), default: 0] += 1
            rows.append([
                "tMS": event.time * 1000,
                "row": String(key),
                "observed": Double(event.observed),
                "committed": Double(event.committed),
                "stepPoints": step,
                "clippedPoints": clip,
                "lagToApplyMS": lag,
            ])
        }
        let dists = samples.map { Double($0.dist) }.sorted()
        let positive = dists.filter { $0 > 1 }
        let sortedLag = lagMS.filter { $0 >= 0 }.sorted()
        let sortedClip = clipped.sorted()
        let surge = worstSurge(rows)
        // 相邻两帧 distance-from-bottom 的最大**下降** = 视口被一次性往上 teleport
        // 的点数（内容长高只会让它上升）。滑行改造后这个值应该只剩每帧几pt。
        var lurch = 0.0
        var lurchFrame = -1
        var speeds: [Double] = []
        for i in 1..<samples.count {
            let delta = Double(samples[i].dist - samples[i - 1].dist)
            let dt = samples[i].t - samples[i - 1].t
            if delta < lurch { lurch = delta; lurchFrame = i }
            if dt > 0.001 {
                speeds.append(Double(samples[i].offset - samples[i - 1].offset) / dt)
            }
        }
        // 模拟器帧率不稳（实测 ~20fps），单帧步长会误判；偏移**速度**才是可比的：
        // 旧行为是 0,0,0,16000pt/s,0,0 的尖峰，匀速滑行应是一条平线。
        let sortedSpeeds = speeds.sorted()
        var attribution: [String: Any] = [:]
        if lurchFrame > 0 {
            attribution = [
                "contentDelta": Double(samples[lurchFrame].contentH - samples[lurchFrame - 1].contentH),
                "offsetDelta": Double(samples[lurchFrame].offset - samples[lurchFrame - 1].offset),
            ]
        }
        // 逐项先算成局部量再组装：整份报告塞进一个 [String: Any] 字面量会让
        // 类型检查器超时（本批第一次构建就是这样失败的）。
        let framesBelowBottom = samples.filter { $0.dist < -0.5 }.count
        let downDuring = downWrites.filter { $0.time <= streamEndedAt }
        let downAfter = downWrites.filter { $0.time > streamEndedAt }
        var downBySource: [String: Int] = [:]
        for write in downWrites { downBySource[write.source, default: 0] += 1 }
        let downEvents: [[String: Any]] = downWrites.map {
            ["tMS": $0.time * 1000, "points": Double($0.points), "source": $0.source]
        }
        let downSummary: [String: Any] = [
            "count": downWrites.count,
            "duringStream": downDuring.count,
            "afterEOF": downAfter.count,
            "pointsMax": downWrites.map { Double($0.points) }.max() ?? 0,
            "bySource": downBySource,
            "events": downEvents,
        ]
        // 提交高度**变小**的归属，按流式中／EOF 后切开。上一批把两者混在一起，
        // 于是把收尾塌陷误判成换行塌陷，改了一处触发 0 次的钳制。
        let shrinkCommits = commits.filter { $0.to < $0.from - 0.5 }
        let shrinkDuring = shrinkCommits.filter { $0.time <= streamEndedAt }
        let shrinkAfter = shrinkCommits.filter { $0.time > streamEndedAt }
        var shrinkSources: [String: Int] = [:]
        for commit in shrinkCommits { shrinkSources[commit.source, default: 0] += 1 }
        let notDeferred = decisions.filter { !$0.deferred }
        let heightSummary: [String: Any] = [
            "shrinkCommits": shrinkCommits.count,
            "shrinkCommitsDuringStream": shrinkDuring.count,
            "shrinkPointsMaxDuringStream": shrinkDuring.map { Double($0.from - $0.to) }.max() ?? 0,
            "shrinkCommitsAfterEOF": shrinkAfter.count,
            "shrinkPointsMaxAfterEOF": shrinkAfter.map { Double($0.from - $0.to) }.max() ?? 0,
            "shrinkCommitsBySource": shrinkSources,
            "shrinkReports": decisions.count,
            "shrinkReportsNotDeferred": notDeferred.count,
            "shrinkReportsNotDeferredDuringStream": notDeferred.filter { $0.time <= streamEndedAt }.count,
        ]
        let commitRows: [[String: Any]] = shrinkCommits.map {
            ["tMS": $0.time * 1000, "row": $0.id == assistant.id ? "streaming" : $0.id.uuidString.prefix(4).description,
             "from": Double($0.from), "to": Double($0.to), "source": $0.source,
             "afterEOF": $0.time > streamEndedAt]
        }
        var report: [String: Any] = [
            "scenario": scenario.name,
            "gapMS": scenario.gapMS,
            "frames": samples.count,
            "heightEvents": events.count,
            "applies": applies.count,
            "lurchPoints": lurch,
            "lurchAttribution": attribution,
            "samples": samples.map {
                ["tMS": $0.t * 1000, "dist": Double($0.dist),
                 "contentH": Double($0.contentH), "offset": Double($0.offset)]
            },
            "offsetSpeedPS": [
                "p50": percentile(sortedSpeeds, 0.5),
                "p90": percentile(sortedSpeeds, 0.9),
                "max": sortedSpeeds.last ?? 0,
            ],
            "distanceFromBottom": [
                "median": percentile(dists, 0.5),
                "p90": percentile(dists, 0.9),
                "max": dists.last ?? 0,
                "framesAbove1pt": positive.count,
            ],
            // 偏移越过真底（contentSize 缩水把 UIKit 自己钳下去）的帧数。
            "framesBelowBottom": framesBelowBottom,
            "streamEndedAtMS": streamEndedAt * 1000,
            // 提交高度变小的归属，按流式中／EOF 后切开。
            "heightShrinkCommits": heightSummary,
            "shrinkCommitEvents": commitRows,
            // 向下写贴底偏移的次数。这是"整页先向下"的**帧率无关**举证：
            // 模拟器 20fps 抓不到 30～50ms 的塌陷，真机 60～120Hz 却每次都画出来，
            // 所以只看帧采样会得出"探针全绿、真机照旧"。
            "followDownWrites": downSummary,
            "eventsPerRow": perRow,
            "clipPoints": [
                "median": percentile(sortedClip, 0.5),
                "p90": percentile(sortedClip, 0.9),
                "max": sortedClip.last ?? 0,
            ],
            "lagToApplyMS": [
                "median": percentile(sortedLag, 0.5),
                "p90": percentile(sortedLag, 0.9),
                "max": sortedLag.last ?? 0,
            ],
            "events": rows,
        ]
        report["worstSurge400MS"] = ["points": surge.points, "atMS": surge.atMS]
        // 第 262 条：流式中这一行每次变矮时，屏幕上正出到哪：前 60 个字 + "⟂" + 后 20 个字（字是测试样本，不是用户数据）。
        let shownSamples = sampler.shown
        var shrinkContext: [[String: Any]] = []
        for row in rows where (row["row"] as? String) == "streaming" && (row["stepPoints"] as? Double ?? 0) < -0.5
            && (row["tMS"] as? Double ?? 0) <= streamEndedAt * 1000 {
            let t = (row["tMS"] as! Double) / 1000
            guard let count = shownSamples.last(where: { $0.t <= t })?.count ?? shownSamples.first?.count else { continue }
            let clamped = min(count, characters.count)
            let before = String(characters[max(0, clamped - 60)..<clamped])
            let after = String(characters[clamped..<min(characters.count, clamped + 20)])
            shrinkContext.append(["tMS": row["tMS"]!, "step": row["stepPoints"]!, "shown": count, "context": before + "⟂" + after])
        }
        report["shrinkContext"] = shrinkContext
        return report
    }

    static func runAndWrite() async {
        var payload: [String: Any] = [:]
        for scenario in Scenario.matrix {
            payload[scenario.name] = await run(scenario: scenario)
        }
        try! JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
            .write(to: StreamingPipelineRegression.directory
                .appendingPathComponent("frame-lag.json"))
        print("FRAME_LAG: \(Scenario.matrix.count) scenarios")
    }
}
