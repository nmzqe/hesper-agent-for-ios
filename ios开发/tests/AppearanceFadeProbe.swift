import UIKit
import SwiftUI

/// Measures how the streaming answer actually *appears* on screen, because the
/// user's report is about the look of the reveal — "add a fade in/out, make it
/// feel smoother" — rather than about the frame rate.
///
/// The rich-text surface has no appearance animation at all today: when the
/// parser commits a block, the whole block pops in on one frame. The plain-text
/// surfaces (streaming tail, reasoning) do fade, but only the newest glyph
/// rectangles and only over 180 ms.
///
/// This probe counts the appearance events so the fade can be designed against
/// real numbers: how many blocks pop in, how far apart, and how large each one
/// is. Test-only; never compiled into the shipping app.
@MainActor
enum AppearanceFadeProbe {

    /// One block becoming visible in the list, with the time since the
    /// previous one and how much text it carries.
    struct Appearance: Encodable {
        let index: Int
        let startMS: Double
        let sincePreviousMS: Double
        let utf16: Int
        let kind: String
        let fades: Bool
    }

    struct Report: Encodable {
        let name: String
        let appearances: [Appearance]
        let totalBlocks: Int
        let fadedBlocks: Int
        let medianGapMS: Double
        let minimumGapMS: Double
        let maximumGapMS: Double
        let characters: Int
    }

    private static func percentile(_ sorted: [Double], _ fraction: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let position = Int((Double(sorted.count - 1) * fraction).rounded())
        return sorted[min(sorted.count - 1, max(0, position))]
    }

    static func run() async -> [Report] {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return [] }
        let source = streamingScreenshotSource
        let characters = Array(source)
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

        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        let host = UIHostingController(
            rootView: StreamingReplayRoot(store: store, screen: screen).preferredColorScheme(.light)
        )
        window.rootViewController = host
        window.makeKeyAndVisible()
        await StreamingPipelineRegression.pause(900)

        MarkdownBlockAppearanceRecorder.reset()
        let origin = CACurrentMediaTime()
        let task = await store.regressionStartManagedStream(assistantID: assistant.id)
        await task.value
        await StreamingPipelineRegression.pause(1_400)
        let events = MarkdownBlockAppearanceRecorder.events
        window.isHidden = true

        var appearances: [Appearance] = []
        var previous = origin
        for (index, event) in events.enumerated() {
            let since = (event.at - previous) * 1000
            previous = event.at
            appearances.append(Appearance(
                index: index,
                startMS: (event.at - origin) * 1000,
                sincePreviousMS: since,
                utf16: event.utf16,
                kind: event.kind,
                fades: event.fades
            ))
        }
        let gaps = appearances.dropFirst().map(\.sincePreviousMS).sorted()
        return [Report(
            name: "rich-block-appearance",
            appearances: appearances,
            totalBlocks: appearances.count,
            fadedBlocks: appearances.filter(\.fades).count,
            medianGapMS: percentile(gaps, 0.5),
            minimumGapMS: gaps.first ?? 0,
            maximumGapMS: gaps.last ?? 0,
            characters: characters.count
        )]
    }

    @MainActor
    static func runAndWrite() async {
        let reports = await run()
        let payload: [String: Any] = [
            "reports": reports.map { report -> [String: Any] in
                [
                    "name": report.name,
                    "totalBlocks": report.totalBlocks,
                    "fadedBlocks": report.fadedBlocks,
                    "medianGapMS": report.medianGapMS,
                    "minimumGapMS": report.minimumGapMS,
                    "maximumGapMS": report.maximumGapMS,
                    "characters": report.characters,
                    "appearances": report.appearances.map {
                        ["index": $0.index, "startMS": $0.startMS,
                         "sincePreviousMS": $0.sincePreviousMS,
                         "utf16": $0.utf16, "kind": $0.kind,
                         "fades": $0.fades]
                    },
                ]
            },
        ]
        try! JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
            .write(to: StreamingPipelineRegression.directory
                .appendingPathComponent("appearance-fade.json"))
        print("APPEARANCE_FADE: \(reports.count) reports")
    }
}
