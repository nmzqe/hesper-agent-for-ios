import UIKit

/// Measures where the cost of sizing the streaming tail actually comes from.
///
/// The 2026-09-17 HangTracer reports show the main thread inside
/// `LargePlainTextKitView.sizeThatFits` -> `NSTextLayoutManager.ensureLayoutForBounds`
/// -> `_NSOptimalLineBreaker._calculateOptimalWrappingWithLineBreakFilter` for
/// 0.57-1.13 s. Before choosing a fix we need to know whether the cost is driven
/// by the amount of text, by the unbounded height proposal, or by repeated
/// measurement of unchanged text.
///
/// This probe is test-only and never runs in the shipping app.
enum StreamingTailMeasureProbe {

    struct Sample: Encodable {
        let name: String
        let characters: Int
        let milliseconds: Double
        let height: Double
    }

    /// CJK plus ASCII so the line breaker has real break opportunities.
    private static func makeText(characters: Int) -> String {
        let unit = "流式输出时这段文字还没有写完，需要不断地重新排版。The quick brown fox jumps over the lazy dog 12345。"
        var result = ""
        result.reserveCapacity(characters * 2)
        while result.utf16.count < characters {
            result += unit
        }
        return String(result.prefix(characters))
    }

    private static func makeTextView(font: UIFont) -> UITextView {
        let textView = UITextView(usingTextLayoutManager: true)
        textView.isEditable = false
        textView.isSelectable = false
        textView.isScrollEnabled = false
        textView.backgroundColor = .clear
        textView.contentInset = .zero
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        textView.textContainer.widthTracksTextView = true
        textView.textContainer.lineBreakMode = .byCharWrapping
        return textView
    }

    private static func time(_ body: () -> CGFloat) -> (Double, CGFloat) {
        let start = CACurrentMediaTime()
        let value = body()
        return ((CACurrentMediaTime() - start) * 1000, value)
    }

    @MainActor
    static func run() -> [Sample] {
        var samples: [Sample] = []
        let width: CGFloat = 360
        let font = UIFont.preferredFont(forTextStyle: .callout)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.label]

        for characters in [2_000, 8_000, 16_000, 32_000, 64_000] {
            let text = makeText(characters: characters)
            let attributed = NSAttributedString(string: text, attributes: attributes)
            let utf16 = text.utf16.count

            // A. The current shipping path: unbounded height proposal, fresh view.
            do {
                let textView = makeTextView(font: font)
                textView.attributedText = attributed
                let (ms, height) = time {
                    textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
                }
                samples.append(Sample(name: "A.unbounded-cold", characters: utf16,
                                      milliseconds: ms, height: Double(height)))
            }

            // B. Unbounded height, measured again on text that has not changed.
            //    Distinguishes "layout is cached" from "we re-lay-out every pass".
            do {
                let textView = makeTextView(font: font)
                textView.attributedText = attributed
                _ = textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
                let (ms, height) = time {
                    textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
                }
                samples.append(Sample(name: "B.unbounded-warm", characters: utf16,
                                      milliseconds: ms, height: Double(height)))
            }

            // C. Bounded height proposal. If this is cheap while A is expensive,
            //    the trigger is the unbounded proposal, not the text volume.
            do {
                let textView = makeTextView(font: font)
                textView.attributedText = attributed
                let (ms, height) = time {
                    textView.sizeThatFits(CGSize(width: width, height: 2_000)).height
                }
                samples.append(Sample(name: "C.bounded-2000-cold", characters: utf16,
                                      milliseconds: ms, height: Double(height)))
            }

            // D. Append-only growth, the actual streaming shape: keep one view
            //    and add a chunk, then measure. Shows the per-tick cost.
            do {
                let textView = makeTextView(font: font)
                textView.attributedText = NSAttributedString(string: "", attributes: attributes)
                var appended = 0
                var worst: Double = 0
                let chunk = 64
                while appended < utf16 {
                    let next = min(utf16, appended + chunk)
                    let slice = NSAttributedString(
                        string: (text as NSString).substring(with: NSRange(location: appended, length: next - appended)),
                        attributes: attributes
                    )
                    textView.textStorage.append(slice)
                    let (ms, _) = time {
                        textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
                    }
                    worst = max(worst, ms)
                    appended = next
                }
                samples.append(Sample(name: "D.append-worst-frame", characters: utf16,
                                      milliseconds: worst, height: 0))

                // E. The same view measured repeatedly with NO text change, which
                //    is what a SwiftUI layout pass that asks more than once looks
                //    like. If this is as expensive as A, TextKit is not caching and
                //    the fix must cache the height ourselves.
                let (warmMs, _) = time {
                    textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
                }
                samples.append(Sample(name: "E.repeat-nochange", characters: utf16,
                                      milliseconds: warmMs, height: 0))

                // F. Repeated measure after a small append: the streaming shape
                //    where the tail grows by a chunk before every layout pass.
                let slice = NSAttributedString(
                    string: String(repeating: "流", count: 32), attributes: attributes)
                textView.textStorage.append(slice)
                var repeated: Double = 0
                for _ in 0..<8 {
                    let (ms, _) = time {
                        textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
                    }
                    repeated += ms
                }
                samples.append(Sample(name: "F.8x-after-append-32", characters: utf16,
                                      milliseconds: repeated, height: 0))
            }
        }

        // G. Find the character count where TextKit stops caching the layout.
        //    A warm measure that costs as much as a cold one means every layout
        //    pass pays full price for the whole tail. That is the shape of the
        //    0.57-1.13 s hangs in the 2026-09-17 HangTracer reports.
        for characters in [8_000, 12_000, 15_000, 16_000, 17_000, 20_000, 24_000, 48_000] {
            let text = makeText(characters: characters)
            let textView = makeTextView(font: font)
            textView.attributedText = NSAttributedString(string: text, attributes: attributes)
            let (cold, _) = time {
                textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
            }
            var warmTotal: Double = 0
            for _ in 0..<5 {
                let (ms, _) = time {
                    textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
                }
                warmTotal += ms
            }
            samples.append(Sample(name: "G.cold", characters: text.utf16.count,
                                  milliseconds: cold, height: 0))
            samples.append(Sample(name: "G.warm-average", characters: text.utf16.count,
                                  milliseconds: warmTotal / 5, height: 0))
        }

        // H. Deviation and cost: TextKit 2 measurement vs bare CoreText.
        //
        //    Rendering stays on TextKit 2. This asks only whether the *height
        //    measurement* can be taken by CTFramesetter, which OpenMinis reports
        //    as 70-738x faster on many-line text because it skips TextKit's
        //    near-quadratic wrapper. The risk is that the two disagree: OpenMinis
        //    records +2..+36pt deviation vs actual TextKit rendering. If the gap
        //    here is a large fraction of a line height, the fast path is unusable
        //    for laying out a growing tail and only the caching layers can help.
        //
        //    Only valid for attachment-free text; the streaming tail is plain
        //    text by construction, which is exactly why this is worth checking.
        for characters in [2_000, 8_000, 12_000, 16_000, 32_000, 64_000, 96_000] {
            let text = makeText(characters: characters)
            let attributed = NSAttributedString(string: text, attributes: attributes)
            let utf16 = text.utf16.count

            let textView = makeTextView(font: font)
            textView.attributedText = attributed
            let (textKitMs, textKitHeight) = time {
                textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
            }

            let (coreTextMs, coreTextHeight) = time {
                CGFloat(ctFramesetterHeight(for: attributed, width: width))
            }

            samples.append(Sample(name: "H.framesetter-delta-pt", characters: utf16,
                                  milliseconds: Double(coreTextHeight - textKitHeight), height: 0))
            samples.append(Sample(name: "H.textkit-ms", characters: utf16,
                                  milliseconds: textKitMs, height: 0))
            samples.append(Sample(name: "H.framesetter-ms", characters: utf16,
                                  milliseconds: coreTextMs, height: 0))
        }

        // A single line's height sets the scale for judging the delta above.
        do {
            let oneLine = NSAttributedString(string: "一行文字", attributes: attributes)
            samples.append(Sample(name: "H.line-height", characters: 0,
                                  milliseconds: Double(oneLine.size().height), height: 0))
        }

        // I. Line-count sensitivity. OpenMinis reports 71-738x for the fast
        //    path on MANY-LINE text (100 lines, 1000 lines) and describes the
        //    TextKit wrapper cost as near-O(n^2) in line count. Sample H used a
        //    single long paragraph, which is the cheapest case for both paths.
        //    Real streamed answers contain headings, list items and short
        //    paragraphs, so this measures the shape that actually occurs.
        for lines in [20, 100, 300, 1_000] {
            var builder = ""
            for index in 0..<lines {
                builder += "- 第 \(index) 条：流式输出的一个列表项，包含若干中文和 numbers 12345。\n"
            }
            let attributed = NSAttributedString(string: builder, attributes: attributes)
            let utf16 = attributed.length

            let textView = makeTextView(font: font)
            textView.attributedText = attributed
            let (textKitMs, textKitHeight) = time {
                textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
            }
            let (coreTextMs, coreTextHeight) = time {
                CGFloat(ctFramesetterHeight(for: attributed, width: width))
            }

            samples.append(Sample(name: "I.list-textkit-ms", characters: utf16,
                                  milliseconds: textKitMs, height: 0))
            samples.append(Sample(name: "I.list-framesetter-ms", characters: utf16,
                                  milliseconds: coreTextMs, height: 0))
            samples.append(Sample(name: "I.list-delta-pt", characters: utf16,
                                  milliseconds: Double(coreTextHeight - textKitHeight), height: 0))
            samples.append(Sample(name: "I.list-lines", characters: utf16,
                                  milliseconds: Double(lines), height: 0))
        }

        // J. Does a detached measurer agree with an attached one?
        //
        //    The cache measures the growing tail on a text view that was never
        //    added to a window, because writing to an attached view from inside
        //    its own sizing pass can schedule another pass that re-enters. That
        //    is only sound if the two agree. A window-attached lineLimit or a
        //    different safe-area inset would silently break the height the
        //    chat list reserves for the tail.
        do {
            guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else {
                return samples
            }
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: width + 40, height: 800)
            let root = UIViewController()
            window.rootViewController = root
            window.makeKeyAndVisible()

            for characters in [1_000, 9_000, 24_000] {
                let text = makeText(characters: characters)
                let attributed = NSAttributedString(string: text, attributes: attributes)

                let attached = makeTextView(font: font)
                attached.frame = CGRect(x: 20, y: 0, width: width, height: 400)
                root.view.addSubview(attached)
                attached.attributedText = attributed
                attached.layoutIfNeeded()
                let attachedHeight = attached.sizeThatFits(
                    CGSize(width: width, height: .greatestFiniteMagnitude)).height

                let detached = makeTextView(font: font)
                detached.attributedText = attributed
                let detachedHeight = detached.sizeThatFits(
                    CGSize(width: width, height: .greatestFiniteMagnitude)).height

                samples.append(Sample(name: "J.attached-detached-delta-pt",
                                      characters: text.utf16.count,
                                      milliseconds: Double(detachedHeight - attachedHeight),
                                      height: 0))
                attached.removeFromSuperview()
            }
            window.isHidden = true
        }

        return samples
    }

    /// Bare CoreText measurement with no TextKit wrapper. Mirrors OpenMinis'
    /// `ctFramesetterHeight`; text height only, so callers must add any
    /// `textContainerInset` to match `UITextView.sizeThatFits`.
    static func ctFramesetterHeight(for attributed: NSAttributedString, width: CGFloat) -> CGFloat {
        guard attributed.length > 0, width > 0 else { return 0 }
        let framesetter = CTFramesetterCreateWithAttributedString(attributed)
        let size = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter,
            CFRange(location: 0, length: 0),
            nil,
            CGSize(width: width, height: .greatestFiniteMagnitude),
            nil
        )
        return ceil(size.height)
    }

    @MainActor
    static func runAndWrite() async {
        let samples = run()
        let directory = StreamingPipelineRegression.directory
        let payload: [String: Any] = [
            "samples": samples.map { sample -> [String: Any] in
                ["name": sample.name, "characters": sample.characters,
                 "milliseconds": sample.milliseconds, "height": sample.height]
            },
        ]
        try! JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
            .write(to: directory.appendingPathComponent("streaming-tail-measure.json"))
        print("STREAMING_TAIL_MEASURE: \(samples.count) samples")
    }
}
