import UIKit
import SwiftUI

/// 量 `PreparedConversationList.Coordinator.apply()` 的**记账开销随会话长度怎么长**。
///
/// 为什么要这个探针：2026-09-26 的六题横评里，A1 账指出 `apply()` 每轮要对**全部消息**
/// 做七趟遍历（建旧消息字典、取 id 名单、算就绪集合、算高度提案、深比挑出变了哪条、
/// 重建位置字典、重建全部行矩形），而 09-24 那道"手势期照常提交高度"的挡板位于这些
/// 遍历**之后**，所以手指按住拖动时一趟都没省。竞品对照：OpenMinis 也保留一趟
/// O(itemCount) 的 `prepare()`，但里面只读字典 + 累加，因此它敢全量 `invalidateLayout`。
///
/// 已有的 `RichTextScrollJankProbe` 只有 6 条消息，O(N) 的账在 N=6 上根本看不见；
/// 用户报的却是"输出越多越卡"。所以这里把 N 当自变量，取 60 / 200 / 500 三档，
/// 报"每轮毫秒"和**每行每轮的均摊纳秒**——后者才是不随 N 变的量，能直接证明线性。
///
/// 两个相位分开量，因为触发源不同：
///   stream = 流式发布驱动（约 10~30Hz），手指没碰屏幕；
///   scroll = 走动偏移让新行滚进视口驱动（模拟拖动），没有流式。
///
/// Test-only；不会被编进正式包。
@MainActor
enum ApplyCostProbe {

    /// 稳定的历史内容。刻意短：本探针要量的是"行数 N"的影响，不是"单条多长"的影响，
    /// 把单条撑长会让准备阶段的测量成本混进来。
    private static func historyText(index: Int) -> String {
        """
        ## 历史 \(index)

        这是一条已经定型的历史消息，用来把会话撑到 \(index) 条，正文不长，
        目的是让列表的行数成为唯一的自变量。

        - 一项
        - 两项
        """
    }

    private static func resetCounters() {
        let c = PreparedConversationList.Coordinator.self
        c.applyRounds = 0
        c.applyRowCountSum = 0
        c.applyScanMS = 0
        c.applyDictBuildMS = 0
        c.applyReadyLoopMS = 0
        c.applyHeightsLoopMS = 0
        c.applyChangedIDsMS = 0
        c.applyLayoutUpdateMS = 0
        c.applyConfigureMS = 0
        c.applyLayoutMS = 0
        c.applyMessageCompareCount = 0
        c.applyDurationsMS = []
        c.applyTimestamps = []
        c.rowBuildMS = 0
        c.rowBuildCount = 0
        c.configureCount = 0
    }

    private static func readCounters(phase: String, messageCount: Int, elapsedMS: Double) -> [String: Any] {
        let c = PreparedConversationList.Coordinator.self
        let rounds = c.applyRounds
        let rows = c.applyRowCountSum
        let durations = c.applyDurationsMS.sorted()
        func percentile(_ p: Double) -> Double {
            guard !durations.isEmpty else { return 0 }
            let idx = min(durations.count - 1, max(0, Int((Double(durations.count) - 1) * p)))
            return durations[idx]
        }
        return [
            "phase": phase,
            "messageCount": messageCount,
            "wallMS": elapsedMS,
            "applyRounds": rounds,
            "applyRowCountSum": rows,
            "meanRowsPerRound": rounds > 0 ? Double(rows) / Double(rounds) : 0,
            // 四段分别占总耗时的多少。scan 就是"对全部消息的遍历"那一段。
            "scanMS": c.applyScanMS,
            "layoutUpdateMS": c.applyLayoutUpdateMS,
            "configureMS": c.applyConfigureMS,
            "layoutIfNeededMS": c.applyLayoutMS,
            "scanMSPerRound": rounds > 0 ? c.applyScanMS / Double(rounds) : 0,
            "layoutUpdateMSPerRound": rounds > 0 ? c.applyLayoutUpdateMS / Double(rounds) : 0,
            "totalMSPerRound": rounds > 0 ? c.applyDurationsMS.reduce(0, +) / Double(rounds) : 0,
            "totalP50MS": percentile(0.5),
            "totalP90MS": percentile(0.9),
            "totalMaxMS": durations.last ?? 0,
            // **关键数**：每行每轮摊到多少纳秒。若它不随 N 变，就证明这段是 O(N) 线性。
            "scanNSPerRowPerRound": rows > 0 ? c.applyScanMS * 1_000_000 / Double(rows) : 0,
            "layoutUpdateNSPerRowPerRound": rows > 0 ? c.applyLayoutUpdateMS * 1_000_000 / Double(rows) : 0,
            // 记账四段细分（每轮毫秒 + 每行纳秒）。四段之和应当约等于 scanMS，
            // 差值就是没被这四段覆盖的部分（ids 名单、structuralChange 比对等）。
            "dictBuildMSPerRound": rounds > 0 ? c.applyDictBuildMS / Double(rounds) : 0,
            "readyLoopMSPerRound": rounds > 0 ? c.applyReadyLoopMS / Double(rounds) : 0,
            "heightsLoopMSPerRound": rounds > 0 ? c.applyHeightsLoopMS / Double(rounds) : 0,
            "changedIDsMSPerRound": rounds > 0 ? c.applyChangedIDsMS / Double(rounds) : 0,
            "dictBuildNSPerRow": rows > 0 ? c.applyDictBuildMS * 1_000_000 / Double(rows) : 0,
            "readyLoopNSPerRow": rows > 0 ? c.applyReadyLoopMS * 1_000_000 / Double(rows) : 0,
            "heightsLoopNSPerRow": rows > 0 ? c.applyHeightsLoopMS * 1_000_000 / Double(rows) : 0,
            "changedIDsNSPerRow": rows > 0 ? c.applyChangedIDsMS * 1_000_000 / Double(rows) : 0,
            "unaccountedNSPerRow": rows > 0
                ? (c.applyScanMS - c.applyDictBuildMS - c.applyReadyLoopMS
                    - c.applyHeightsLoopMS - c.applyChangedIDsMS) * 1_000_000 / Double(rows) : 0,
            "messageCompareCount": c.applyMessageCompareCount,
            "messageComparePerRound": rounds > 0 ? Double(c.applyMessageCompareCount) / Double(rounds) : 0,
            "rowBuildMS": c.rowBuildMS,
            "rowBuildCount": c.rowBuildCount,
            "configureCount": c.configureCount,
        ]
    }

    /// 把偏移从头走到尾，模拟一次拇指拖动：每步都会让新行滚进视口、触发高度回调、
    /// 进而触发 `apply()`。步长取约一屏的三分之一，比 `RichTextScrollJankProbe` 的
    /// 220pt 更密，目的是让"滚入新行"这件事发生得足够多次。
    private static func walk(collection: UICollectionView, steps: Int) {
        let maximum = max(0, collection.contentSize.height - collection.bounds.height)
        guard maximum > 0 else { return }
        let stride = maximum / CGFloat(max(1, steps))
        for index in 0...steps {
            let offset = min(maximum, CGFloat(index) * stride)
            collection.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
            collection.layoutIfNeeded()
        }
    }

    static func run(messageCount: Int) async -> [String: Any] {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return [:] }

        // 流式内容沿用既有夹具，包数与 FrameLagProbe 一致（每 24 字一包、16ms 间隔）。
        let characters = Array(streamingScreenshotSource)
        var packets: [StreamingReplayURLProtocol.Packet] = []
        for index in stride(from: 0, to: characters.count, by: 24) {
            packets.append(StreamingPipelineRegression.packet(
                ["content": String(characters[index..<min(index + 24, characters.count)])],
                delay: 16))
        }
        packets.append(.init(delayMS: 300, data: Data("data: [DONE]\n\n".utf8)))
        StreamingReplayURLProtocol.configure(packets)

        var messages: [ChatMessage] = (0..<max(0, messageCount - 2)).map { index in
            ChatMessage(role: index.isMultiple(of: 2) ? .user : .assistant, text: historyText(index: index))
        }
        messages.append(ChatMessage(role: .user, text: "继续"))
        let assistant = ChatMessage(role: .assistant, text: "", isStreaming: true)
        messages.append(assistant)

        let session = ChatSession(messages: messages)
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
        for _ in 0..<1_200 {
            list = StreamingInteractionRegression.findList(host)
            if list != nil { break }
            await StreamingPipelineRegression.pause(10)
        }
        guard let list else {
            window.isHidden = true
            return ["messageCount": messageCount, "error": "list did not mount"]
        }
        // 等历史行准备到位，否则"scroll 相位"量到的是准备期的测量成本而不是记账成本。
        for _ in 0..<600 {
            if store.selectedSession?.messages.count == messages.count,
               list.collection.contentSize.height > list.collection.bounds.height * 2 { break }
            await StreamingPipelineRegression.pause(20)
        }
        let mountedRows = list.collection.contentSize.height

        // ---- 相位一：流式 ----
        resetCounters()
        let streamStarted = CACurrentMediaTime()
        let task = await store.regressionStartManagedStream(assistantID: assistant.id)
        await task.value
        await StreamingPipelineRegression.pause(800)
        let streamSample = readCounters(phase: "stream", messageCount: messageCount,
            elapsedMS: (CACurrentMediaTime() - streamStarted) * 1000)

        // ---- 相位二：走动偏移（模拟拖动），此时已无流式 ----
        await StreamingPipelineRegression.pause(400)
        resetCounters()
        let scrollStarted = CACurrentMediaTime()
        walk(collection: list.collection, steps: 120)
        let scrollSample = readCounters(phase: "scroll", messageCount: messageCount,
            elapsedMS: (CACurrentMediaTime() - scrollStarted) * 1000)

        window.isHidden = true
        return [
            "messageCount": messageCount,
            "mountedContentHeight": mountedRows,
            "stream": streamSample,
            "scroll": scrollSample,
        ]
    }

    static func runAndWrite() async {
        var payload: [String: Any] = ["counts": [60, 200, 500]]
        var samples = 0
        for count in [60, 200, 500] {
            let sample = await run(messageCount: count)
            payload["n\(count)"] = sample
            // 没有 "error" 键才算采到：挂载失败时 run() 只回 messageCount + error。
            if sample["error"] == nil { samples += 2 }
        }
        // 这是采样探针，不是断言套件；但运行器把"没有 failed 字段"当成失败
        // （run-streaming-regressions.mjs 的 result.failed !== 0），所以显式给出。
        payload["passed"] = samples
        payload["failed"] = samples == 6 ? 0 : 1
        try! JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
            .write(to: StreamingPipelineRegression.directory
                .appendingPathComponent("apply-cost.json"))
        print("APPLY_COST: \(samples) samples")
    }
}
