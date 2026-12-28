import UIKit
import SwiftUI

/// Locates the cost of the small stutters that remain when scrolling a lot of rich text.
///
/// The 2026-09-18 tail-measurement fix removed the second-scale freezes (the
/// HangTracer reports measured 0.57-1.13 s). This is a different symptom: a
/// sustained small stall while scrolling finished, rich messages. That is well
/// under HangTracer's reporting threshold, so it has to be measured, not
/// inferred from a log that may never fire.
///
/// This mounts the real chat list with realistic rich content and walks the
/// scroll position, timing each step on the main thread and attributing the
/// cost to the phases that can plausibly own it.
///
/// Test-only; never compiled into the shipping app.
@MainActor
enum RichTextScrollJankProbe {

    struct Step: Encodable {
        let index: Int
        let offset: CGFloat
        let totalMS: Double
        let setContentOffsetMS: Double
        let layoutIfNeededMS: Double
        let displayMS: Double
        let heightCommitMS: Double
        let cellsVisible: Int
        /// 2026-10-06：这一步里各层计数的增量（`AnswerPathProbe`，只在回归副本里），
        /// 用来对照封存 / 不封存时新一行第一次出现多做了什么。
        let probe: [String: Int]
    }

    /// Rich content shaped like real answers: headings, prose, lists, code,
    /// inline math and a table. Long enough that each message is several
    /// screens tall, which is when the stutter shows up.
    static func richFixture(count: Int) -> String {
        var out = ""
        for index in 0..<count {
            out += """
            ## 第 \(index) 节 富文本内容

            这一段用来占位，包含**加粗**、*斜体*、`行内代码`和行内公式 $a^2 + b^2 = c^2$。
            中文与 English mixed content 交替出现，行长接近真实回答。

            - 列表项一：说明文字，含 `code` 与公式 $x_{\(index)} = \\frac{1}{2}$
            - 列表项二：更长的说明，用来把这一段撑到多屏高度，便于观察滑动开销
            - 列表项三：结尾项

            ```swift
            func sample\(index)() -> Int {
                let values = (0..<100).map { $0 * 2 }
                return values.reduce(0, +)
            }
            ```

            | 列 A | 列 B | 列 C |
            | --- | --- | --- |
            | 值 \(index) | 数据 | 说明 |

            结尾段落，含公式 $\\sum_{i=1}^{n} i$ 与普通文字。

            """
        }
        return out
    }

    static func run() async -> [Step] {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return [] }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)

        // Vary the block count per message so the per-message mount cost can be
        // read against the number of rich blocks it contains.
        let messages: [ChatMessage] = (0..<6).map { index in
            ChatMessage(role: .assistant, text: richFixture(count: 1 + index * 2))
        }
        let session = ChatSession(messages: messages)
        let store = ChatStore(regressionSessions: [session])
        let screen = StreamingReplayScreen()
        let host = UIHostingController(
            rootView: StreamingReplayRoot(store: store, screen: screen).preferredColorScheme(.light)
        )
        window.rootViewController = host
        window.makeKeyAndVisible()

        // Let the list mount and prepare its rich blocks.
        for _ in 0..<80 {
            await StreamingPipelineRegression.pause(50)
            if let list = StreamingInteractionRegression.findList(host),
               list.collection.contentSize.height > list.collection.bounds.height * 3 {
                break
            }
        }
        guard let list = StreamingInteractionRegression.findList(host) else {
            window.isHidden = true
            return []
        }
        let collection = list.collection
        let coordinator = collection.dataSource as? PreparedConversationList.Coordinator

        // Walk the whole conversation the way a thumb would, one screen band
        // per step, so every cell gets built, laid out and drawn at least once.
        let maximum = max(0, collection.contentSize.height - collection.bounds.height)
        var steps: [Step] = []
        var offset: CGFloat = 0
        var index = 0
        let stride: CGFloat = 220
        while offset <= maximum, index < 200 {
            let started = CACurrentMediaTime()
            let probeBefore = AnswerPathProbe.snapshot()

            let t0 = CACurrentMediaTime()
            collection.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
            let setMS = (CACurrentMediaTime() - t0) * 1000

            let t1 = CACurrentMediaTime()
            collection.layoutIfNeeded()
            let layoutMS = (CACurrentMediaTime() - t1) * 1000

            let t2 = CACurrentMediaTime()
            if let window = collection.window {
                UIGraphicsImageRenderer(bounds: collection.bounds).image { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
            }
            let displayMS = (CACurrentMediaTime() - t2) * 1000

            let totalMS = (CACurrentMediaTime() - started) * 1000
            let probeAfter = AnswerPathProbe.snapshot()
            var probe: [String: Int] = [:]
            for point in AnswerPathProbe.Point.allCases where probeAfter[point.rawValue] != probeBefore[point.rawValue] {
                probe[point.name] = probeAfter[point.rawValue] - probeBefore[point.rawValue]
            }
            steps.append(Step(
                index: index, offset: offset, totalMS: totalMS,
                setContentOffsetMS: setMS, layoutIfNeededMS: layoutMS,
                displayMS: displayMS, heightCommitMS: 0,
                cellsVisible: collection.visibleCells.count, probe: probe
            ))
            _ = coordinator
            offset += stride
            index += 1
        }

        window.isHidden = true
        RichTextScrollJankProbe.rowBuildMS = PreparedConversationList.Coordinator.rowBuildMS
        RichTextScrollJankProbe.rowBuildCount = PreparedConversationList.Coordinator.rowBuildCount
        return steps
    }

    /// Row-view construction time (the rich-text renderer) and how many rows
    /// were configured, reported alongside the per-step timings.
    nonisolated(unsafe) static var rowBuildMS: Double = 0
    nonisolated(unsafe) static var rowBuildCount: Int = 0

    @MainActor
    static func runAndWrite() async {
        let steps = await run()
        let payload: [String: Any] = [
            "stepCount": steps.count,
            "rowBuildMS": RichTextScrollJankProbe.rowBuildMS,
            "rowBuildCount": RichTextScrollJankProbe.rowBuildCount,
            "cellBindMS": PreparedMessageCell.cellBindMS,
            "cellFrameMS": PreparedMessageCell.cellFrameMS,
            "applyConfigureMS": PreparedConversationList.Coordinator.applyConfigureMS,
            "applyLayoutMS": PreparedConversationList.Coordinator.applyLayoutMS,
            "messageBlocks": (0..<6).map { 1 + $0 * 2 },
            "sealedMeasureWidths": AnswerPathProbe.sealedMeasureWidths,
            "sealedKeyChanges": AnswerPathProbe.sealedKeyChanges,
            "sealedMeasureMS": AnswerPathProbe.sealedMeasureMS,
            "sealedCreateMS": AnswerPathProbe.sealedCreateMS,
            "steps": steps.map { step -> [String: Any] in
                ["index": step.index, "offset": step.offset,
                 "totalMS": step.totalMS, "setContentOffsetMS": step.setContentOffsetMS,
                 "layoutIfNeededMS": step.layoutIfNeededMS, "displayMS": step.displayMS,
                 "cellsVisible": step.cellsVisible, "probe": step.probe]
            },
        ]
        try! JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
            .write(to: StreamingPipelineRegression.directory
                .appendingPathComponent("rich-text-scroll-jank.json"))
        print("RICH_TEXT_SCROLL_JANK: \(steps.count) steps")
    }
}
