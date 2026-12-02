import UIKit
import SwiftUI

/// Attributes the "rich text still micro-stutters" report to the cost that
/// actually runs during streaming.
///
/// The three 2026-09-18 HangTracer reports all land in the same place:
/// `StableMarkdownPageLayout.sizeThatFits` walking one block at a time, once
/// (270 ms, the 14:49:52 report) through CJK line-break arbitration and
/// MeCab tokenization, and twice (393 ms / 259 ms) through per-block
/// measurement. A page walk is only supposed to cost dictionary lookups —
/// the cold path caches every size the preparation pass produced — so the
/// question this probe answers is: during a real stream, how much of the
/// main thread is spent re-walking blocks that are already measured, and how
/// much is spent measuring blocks that are not?
///
/// It streams the real fixture through the real chat list, samples the true
/// display-link frame interval (the same clock the reader sees), and reports
/// the measurement counters alongside. Test-only; never compiled into the
/// shipping app.
@MainActor
enum MarkdownLayoutCadenceProbe {

    struct FrameRun: Encodable {
        let name: String
        let gaps: [FrameSampler.Interval]
        let frameCount: Int
        let medianMS: Double
        let p90MS: Double
        let maximumMS: Double
        let over33MS: Int
        let over100MS: Int
        let pagePasses: Int
        let pagePassMS: Double
        let blockWalks: Int
        let cacheHits: Int
        let cacheMisses: Int
        let emptyStoreMisses: Int
        let coldMeasureMS: Double
        let widthResetPasses: Int
        let appendPasses: Int
        let settledPasses: Int
        let idGapPasses: Int
        let placementResetPasses: Int
        let widthFlips: Int
        let zeroWidthPasses: Int
        let regroups: Int
        let appendUpdates: Int
        let characters: Int
        let elapsedMS: Double
    }

    /// One `PreparedConversationList.Coordinator.apply()` call, which is the
    /// list rebuild each streaming publication triggers.
    struct TimelineEntry: Encodable {
        let index: Int
        let startMS: Double
        let durationMS: Double
    }

    /// One block's share of the cold measurement path.
    struct Hotspot: Encodable {
        let id: String
        let kind: String
        let timesMeasured: Int
        let milliseconds: Double
    }

    /// Display-link target that records the interval between its own calls,
    /// each stamped against a shared origin so a long frame can be lined up
    /// with the work that caused it.
    /// Wall-clock origin of the run being reported, so every recorded event
    /// can be placed on one timeline.
    nonisolated(unsafe) static var streamOrigin: Double = 0

    final class FrameSampler: NSObject {
        struct Interval: Encodable {
            let startMS: Double
            let milliseconds: Double
        }
        var intervals: [Interval] = []
        private var previous: CFTimeInterval?
        private var link: CADisplayLink?
        private var origin: CFTimeInterval = 0

        func start(on view: UIView) {
            origin = CACurrentMediaTime()
            let link = CADisplayLink(target: self, selector: #selector(tick))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            link.add(to: .main, forMode: .common)
            self.link = link
        }

        @objc private func tick(_ link: CADisplayLink) {
            if let previous {
                intervals.append(Interval(startMS: (previous - origin) * 1000,
                                          milliseconds: (link.timestamp - previous) * 1000))
            }
            previous = link.timestamp
        }

        func stop() {
            link?.invalidate()
            link = nil
        }
    }

    private static func percentile(_ sorted: [Double], _ fraction: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let position = Int((Double(sorted.count - 1) * fraction).rounded())
        return sorted[min(sorted.count - 1, max(0, position))]
    }

    /// Streams one rich answer into the live chat list and samples real frame
    /// intervals across the whole receive. Runs the same source twice: once
    /// cold (nothing measured yet) and once with the presentation archive
    /// already populated from the first run, which is the state a reader is
    /// actually in when they scroll back through a finished answer.
    static func run() async -> [(FrameRun, [Hotspot], [TimelineEntry], Int)] {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return [] }
        var runs: [(FrameRun, [Hotspot], [TimelineEntry], Int)] = []
        // The idle control runs first and longest. It says what this window
        // costs when nothing is arriving, so the streaming runs can be read as
        // a difference rather than in isolation.
        runs.append(await idle(scene: scene))
        for name in ["streaming-cold", "streaming-restored"] {
            guard let run = await stream(name: name, scene: scene) else { continue }
            runs.append(run)
        }
        return runs
    }

    /// The same window with the same content, and no stream in flight.
    private static func idle(scene: UIWindowScene) async -> (FrameRun, [Hotspot], [TimelineEntry], Int) {
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        let history = ChatMessage(role: .assistant,
            text: (0..<30).map { "## 历史 \($0)\n\n稳定的历史内容，用来让列表有真实的滚动体积。\n\n" }.joined())
        let finished = ChatMessage(role: .assistant, text: streamingScreenshotSource, isStreaming: false)
        let session = ChatSession(messages: [history, ChatMessage(role: .user, text: "继续"), finished])
        let store = ChatStore(regressionSessions: [session])
        let screen = StreamingReplayScreen()
        let host = UIHostingController(
            rootView: StreamingReplayRoot(store: store, screen: screen).preferredColorScheme(.light)
        )
        window.rootViewController = host
        window.makeKeyAndVisible()
        await StreamingPipelineRegression.pause(1_400)

        let sampler = FrameSampler()
        MarkdownBlockMeasurementCache.resetCounters()
        let started = CACurrentMediaTime()
        sampler.start(on: host.view)
        await StreamingPipelineRegression.pause(4_800)
        sampler.stop()
        let elapsed = (CACurrentMediaTime() - started) * 1000

        let intervals = sampler.intervals
        let sorted = intervals.map(\.milliseconds).sorted()
        let counters = MarkdownBlockMeasurementCache.snapshot()
        window.isHidden = true
        return (FrameRun(
            name: "idle-control",
            gaps: intervals,
            frameCount: intervals.count,
            medianMS: percentile(sorted, 0.5),
            p90MS: percentile(sorted, 0.9),
            maximumMS: sorted.last ?? 0,
            over33MS: intervals.filter { $0.milliseconds > 33.4 }.count,
            over100MS: intervals.filter { $0.milliseconds > 100 }.count,
            pagePasses: counters.pagePassCount,
            pagePassMS: counters.pagePassMS,
            blockWalks: counters.pageBlockWalkCount,
            cacheHits: counters.hitCount,
            cacheMisses: counters.missCount,
            emptyStoreMisses: counters.emptyStoreMissCount,
            coldMeasureMS: counters.coldMeasureMS,
            widthResetPasses: counters.widthResetPassCount,
            appendPasses: counters.appendPassCount,
            settledPasses: counters.settledPassCount,
            idGapPasses: counters.idGapPassCount,
            placementResetPasses: counters.placementResetCount,
            widthFlips: counters.widthFlipCount,
            zeroWidthPasses: counters.zeroWidthPassCount,
            regroups: counters.regroupCount,
            appendUpdates: counters.appendUpdateCount,
            characters: streamingScreenshotSource.count,
            elapsedMS: elapsed
        ), [], [], 0)
    }

    private static func stream(name: String, scene: UIWindowScene) async -> (FrameRun, [Hotspot], [TimelineEntry], Int)? {
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)

        let source = streamingScreenshotSource
        let characters = Array(source)
        // A packet every 16 ms is a fast provider; the point is to keep the
        // commit path busy, since committed blocks are what the page layout
        // is asked to size.
        var packets: [StreamingReplayURLProtocol.Packet] = []
        for index in stride(from: 0, to: characters.count, by: 24) {
            packets.append(StreamingPipelineRegression.packet(
                ["content": String(characters[index..<min(index + 24, characters.count)])],
                delay: 16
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
        let host = UIHostingController(
            rootView: StreamingReplayRoot(store: store, screen: screen).preferredColorScheme(.light)
        )
        window.rootViewController = host
        window.makeKeyAndVisible()
        await StreamingPipelineRegression.pause(900)

        let sampler = FrameSampler()
        MarkdownBlockMeasurementCache.resetCounters()
        PreparedConversationList.Coordinator.applyTimestamps = []
        PreparedConversationList.Coordinator.applyDurationsMS = []
        PreparedConversationList.Coordinator.configureCount = 0
        let started = CACurrentMediaTime()
        MarkdownLayoutCadenceProbe.streamOrigin = started
        sampler.start(on: host.view)
        let task = await store.regressionStartManagedStream(assistantID: assistant.id)
        await task.value
        // Let the final commit, the completion parse and the last layout land.
        await StreamingPipelineRegression.pause(1_200)
        sampler.stop()
        let elapsed = (CACurrentMediaTime() - started) * 1000

        let intervals = sampler.intervals
        let sorted = intervals.map(\.milliseconds).sorted()
        let counters = MarkdownBlockMeasurementCache.snapshot()
        let hotspots = MarkdownBlockMeasurementCache.coldMeasureHotspots()
            .map { Hotspot(id: $0.0, kind: $0.1, timesMeasured: $0.2, milliseconds: $0.3) }
        window.isHidden = true
        return (FrameRun(
            name: name,
            gaps: intervals,
            frameCount: intervals.count,
            medianMS: percentile(sorted, 0.5),
            p90MS: percentile(sorted, 0.9),
            maximumMS: sorted.last ?? 0,
            over33MS: intervals.filter { $0.milliseconds > 33.4 }.count,
            over100MS: intervals.filter { $0.milliseconds > 100 }.count,
            pagePasses: counters.pagePassCount,
            pagePassMS: counters.pagePassMS,
            blockWalks: counters.pageBlockWalkCount,
            cacheHits: counters.hitCount,
            cacheMisses: counters.missCount,
            emptyStoreMisses: counters.emptyStoreMissCount,
            coldMeasureMS: counters.coldMeasureMS,
            widthResetPasses: counters.widthResetPassCount,
            appendPasses: counters.appendPassCount,
            settledPasses: counters.settledPassCount,
            idGapPasses: counters.idGapPassCount,
            placementResetPasses: counters.placementResetCount,
            widthFlips: counters.widthFlipCount,
            zeroWidthPasses: counters.zeroWidthPassCount,
            regroups: counters.regroupCount,
            appendUpdates: counters.appendUpdateCount,
            characters: characters.count,
            elapsedMS: elapsed
        ), hotspots, timeline: PreparedConversationList.Coordinator.applyTimestamps.enumerated().map {
            TimelineEntry(index: $0.offset, startMS: ($0.element - MarkdownLayoutCadenceProbe.streamOrigin) * 1000,
                          durationMS: PreparedConversationList.Coordinator.applyDurationsMS.indices.contains($0.offset)
                            ? PreparedConversationList.Coordinator.applyDurationsMS[$0.offset] : 0)
        }, configureCount: PreparedConversationList.Coordinator.configureCount)
    }

    @MainActor
    static func runAndWrite() async {
        let runs = await run()
        let payload: [String: Any] = [
            "runs": runs.map { entry -> [String: Any] in
                let run = entry.0
                return [
                    "name": run.name,
                    "characters": run.characters,
                    "elapsedMS": run.elapsedMS,
                    "frameCount": run.frameCount,
                    "medianMS": run.medianMS,
                    "p90MS": run.p90MS,
                    "maximumMS": run.maximumMS,
                    "over33MS": run.over33MS,
                    "over100MS": run.over100MS,
                    "pagePasses": run.pagePasses,
                    "pagePassMS": run.pagePassMS,
                    "blockWalks": run.blockWalks,
                    "cacheHits": run.cacheHits,
                    "cacheMisses": run.cacheMisses,
                    "emptyStoreMisses": run.emptyStoreMisses,
                    "coldMeasureMS": run.coldMeasureMS,
                    "widthResetPasses": run.widthResetPasses,
                    "appendPasses": run.appendPasses,
                    "settledPasses": run.settledPasses,
                    "idGapPasses": run.idGapPasses,
                    "placementResetPasses": run.placementResetPasses,
                    "widthFlips": run.widthFlips,
                    "zeroWidthPasses": run.zeroWidthPasses,
                    "regroups": run.regroups,
                    "appendUpdates": run.appendUpdates,
                    "coldHotspots": entry.1.map {
                        ["id": $0.id, "kind": $0.kind, "timesMeasured": $0.timesMeasured,
                         "milliseconds": $0.milliseconds]
                    },
                    "provisionalBlockCount": MarkdownBlockMeasurementCache.provisionalBlockCount,
                    "provisionalSamples": MarkdownBlockMeasurementCache.provisionalSamples,
                    "formulaLedgerRevision": FormulaGeometryLedger.shared.currentRevision,
                    "gaps": run.gaps.map { ["startMS": $0.startMS, "milliseconds": $0.milliseconds] },
                    "applyTimeline": entry.2.map {
                        ["index": $0.index, "startMS": $0.startMS, "durationMS": $0.durationMS]
                    },
                    "configureCount": entry.3,
                    "phases": MarkdownBlockMeasurementCache.phaseTimeline.map {
                        ["started": $0.0 - MarkdownLayoutCadenceProbe.streamOrigin,
                         "name": $0.1, "milliseconds": $0.2]
                    },
                ]
            },
        ]
        try! JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
            .write(to: StreamingPipelineRegression.directory
                .appendingPathComponent("markdown-layout-cadence.json"))
        print("MARKDOWN_LAYOUT_CADENCE: \(runs.count) runs")
    }
}
