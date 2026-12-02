import UIKit
import SwiftUI
import Foundation

/// Narrow probe for the one check that broke when the publication gate moved
/// from a wall clock to a character count:
/// "visible reasoning spreads a large first packet instead of publishing the
/// entire source". Prints the numbers the assertion compares so the failure is
/// attributable instead of guessed at. Test-only; never in the shipping app.
@MainActor
enum ReasoningSpreadProbe {

    static func run() async {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else {
            print("REASONING_SPREAD: no window scene")
            return
        }
        let liveSource = String(repeating: "思考🙂e\u{301} ", count: 120)
        let liveID = UUID(), sessionID = UUID()
        let window = UIWindow(windowScene: scene)
        let live = UIHostingController(rootView: ReasoningDisclosure(text: liveSource,
            isStreaming: true, sessionID: sessionID, isExpanded: .constant(true),
            sourceID: liveID, sourceRevision: 1))
        window.rootViewController = live
        window.makeKeyAndVisible()

        func texts(_ view: UIView) -> [UITextView] {
            (view as? UITextView).map { [$0] } ?? view.subviews.flatMap { texts($0) }
        }

        // Frame-level trace of the same run, so a late first paint is
        // attributable to the reveal model rather than to the hosting delay.
        var frames: [StreamingRevealModel.FrameRecord] = []
        var publications: [Int] = []
        StreamingRevealModel.frameRecorder = { frames.append($0) }
        StreamingRevealModel.publicationRecorder = { publications.append($0) }
        defer {
            StreamingRevealModel.frameRecorder = nil
            StreamingRevealModel.publicationRecorder = nil
        }

        var samples: [String] = []
        var firstNonEmptyAtMS: Int?
        for step in 1...24 {
            await StreamingPipelineRegression.pause(25)
            let count = texts(live.view).first?.text.count ?? -1
            if count > 0, firstNonEmptyAtMS == nil { firstNonEmptyAtMS = step * 25 }
            samples.append("t=\(step * 25)ms count=\(count) frames=\(frames.count) pubs=\(publications.count)")
        }
        let partial = texts(live.view).first?.text ?? ""
        print("REASONING_SPREAD: publications=\(publications)")
        print("REASONING_SPREAD: firstFrameElapsed=\(frames.first.map { String(format: "%.0fms", $0.elapsed * 1000) } ?? "none") firstBacklog=\(frames.first?.backlog ?? -1) firstStep=\(frames.first?.step ?? -1)")
        print("REASONING_SPREAD: frameElapsed=\(frames.map { String(format: "%.0f", $0.elapsed * 1000) })")
        print("REASONING_SPREAD: source=\(liveSource.count)")
        for sample in samples { print("REASONING_SPREAD:   \(sample)") }
        print("REASONING_SPREAD: prefix-ok=\(liveSource.hasPrefix(partial)) partial=\(partial.count)")
        print("REASONING_SPREAD: would-pass=\(!partial.isEmpty && partial.count < liveSource.count / 2)")

        live.rootView = ReasoningDisclosure(text: liveSource, isStreaming: false,
            sessionID: sessionID, isExpanded: .constant(true), sourceID: liveID, sourceRevision: 2)
        await StreamingPipelineRegression.pause(200)
        print("REASONING_SPREAD: after EOF count=\(texts(live.view).first?.text.count ?? -1)")
        await StreamingPipelineRegression.pause(4500)
        let final = texts(live.view).first?.text.count ?? -1
        print("REASONING_SPREAD: final=\(final) expected=\(liveSource.count) settled=\(final == liveSource.count)")
        window.isHidden = true

        let payload: [String: Any] = [
            "passed": 0, "failed": 0,
            "checks": [["name": "probe", "passed": true]],
            "source": liveSource.count,
            "samples": samples,
            "partial": partial.count,
            "prefixOK": liveSource.hasPrefix(partial),
            "final": final,
            "settled": final == liveSource.count,
            "publications": publications,
            "frameElapsedMS": frames.map { $0.elapsed * 1000 },
            "firstBacklog": frames.first?.backlog ?? -1,
            "firstNonEmptyAtMS": firstNonEmptyAtMS ?? -1,
        ]
        try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
            .write(to: StreamingPipelineRegression.directory
                .appendingPathComponent("reasoning-spread.json"))
    }
}
