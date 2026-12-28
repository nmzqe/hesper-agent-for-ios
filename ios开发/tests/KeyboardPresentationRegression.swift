// Appended only to the isolated MessageBubble.swift. Uses real SwiftUI layout
// and a real first responder; no network requests or production conversation writes.
@MainActor
enum KeyboardPresentationRegression {
    @MainActor final class Model: ObservableObject {
        @Published var messages: [ChatMessage] = []
        let sessionID = UUID()
        let controller = ChatScrollController()
    }
    struct Root: View {
        @ObservedObject var model: Model
        var body: some View {
            VStack(spacing: 0) {
                Text("键盘与发送回归").frame(height: 70)
                GeometryReader { _ in
                    ScrollView {
                        ChatMessageStack(messages: model.messages) {
                            ForEach(model.messages) { message in
                                MessageBubble(message: message, sessionID: model.sessionID, showStats: false,
                                    statItems: [], conversationTokenCount: 0, interruptedToolRecovery: nil,
                                    isReasoningExpanded: .constant(false), onRetry: { _ in },
                                    onRetryInterruptedTool: { _ in false }, onContinueAfterInterruptedTool: { _ in false },
                                    onEdit: { _ in }, onCopy: { _ in }, onPreviousVariant: { _ in }, onNextVariant: { _ in })
                                    .equatable()
                                    .background { ChatReadingAnchorMarker(id: message.id) }
                            }
                        }.frame(maxWidth: .infinity).padding(12)
                            .environment(\.chatScrollController, model.controller)
                            .background { ChatScrollObserver(controller: model.controller) { metrics in
                                if !metrics.isUserInteracting, !metrics.isAutomaticFollowingSuspended,
                                   metrics.distanceFromBottom > 12 || metrics.isPastContentBottom {
                                    model.controller.scrollToBottom(animated: false, force: true, followUp: false)
                                }
                            } }
                    }.scrollDismissesKeyboard(.interactively)
                }
                Input().frame(height: 70)
            }.background(Color.black).preferredColorScheme(.dark)
        }
    }
    struct Input: UIViewRepresentable {
        func makeUIView(context: Context) -> UITextField {
            let field = UITextField(); field.placeholder = "输入测试"; field.textColor = .white
            return field
        }
        func updateUIView(_ view: UITextField, context: Context) {}
    }
    static func run() async {
        let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        var checks: [[String: Any]] = [], samples: [[String: Any]] = []
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
        let model = Model()
        model.messages = [ChatMessage(role: .user, text: "导数与积分"), ChatMessage(role: .assistant, text: keyboardMessageFixture)]
        let host = UIHostingController(rootView: Root(model: model))
        let window = UIWindow(windowScene: scene); window.rootViewController = host; window.makeKeyAndVisible()
        func descendants<T: UIView>(_ view: UIView, _ type: T.Type) -> [T] {
            (view as? T).map { [$0] } ?? view.subviews.flatMap { descendants($0, type) }
        }
        try? await Task.sleep(for: .seconds(2))
        guard let scroll = descendants(host.view, UIScrollView.self).max(by: { $0.bounds.height < $1.bounds.height }),
              let input = descendants(host.view, UITextField.self).first else { return }
        model.controller.requestScrollToBottomAfterLayout()
        try? await Task.sleep(for: .seconds(1))
        func sample(_ stage: String, elapsed: Double = 0) {
            host.view.layoutIfNeeded()
            samples.append(["stage": stage, "height": scroll.contentSize.height, "viewport": scroll.bounds.height,
                "offset": scroll.contentOffset.y, "bottom": ChatScrollController.bottomContentOffsetY(in: scroll),
                "elapsedMS": elapsed * 1000, "lastMessageVisible": model.controller.regressionAnchorVisible(model.messages.last!.id)])
            if stage == "send-0" || stage == "dismiss-2" {
                let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                try? image.pngData()?.write(to: directory.appendingPathComponent("keyboard-\(stage).png"))
            }
        }
        sample("initial")
        let initialHeight = scroll.contentSize.height
        for pass in 0..<3 {
            let begin = CACurrentMediaTime()
            input.becomeFirstResponder()
            // Safe-area injection also covers machines where simulator hardware
            // keyboard suppresses the software keyboard. Width is unchanged.
            host.additionalSafeAreaInsets.bottom = 300
            try? await Task.sleep(for: .milliseconds(500))
            sample("keyboard-\(pass)", elapsed: CACurrentMediaTime() - begin)
            model.messages.append(ChatMessage(role: .user, text: "新的消息 \(pass)"))
            model.messages.append(ChatMessage(role: .assistant, text: "已收到新的消息。"))
            model.controller.requestScrollToBottomAfterLayout()
            try? await Task.sleep(for: .milliseconds(500))
            sample("send-\(pass)")
            input.resignFirstResponder(); host.additionalSafeAreaInsets.bottom = 0
            try? await Task.sleep(for: .milliseconds(500))
            sample("dismiss-\(pass)")
        }
        checks.append(["name": "keyboard resizing never collapses previously completed content", "passed": samples.allSatisfy { ($0["height"] as? CGFloat ?? 0) >= initialHeight - 1 }])
        checks.append(["name": "six short appended messages cannot inflate the history by thousands of points", "passed": samples.allSatisfy { ($0["height"] as? CGFloat ?? 0) <= initialHeight + 1200 }])
        let keyboardHeights = samples.filter { ($0["stage"] as? String ?? "").hasPrefix("keyboard-") }.compactMap { $0["height"] as? CGFloat }
        checks.append(["name": "repeated keyboard changes preserve the document geometry", "passed": (keyboardHeights.max() ?? 0) - (keyboardHeights.min() ?? 0) < 1200])
        let pureResizes = samples.indices.dropFirst().filter { index in
            let stage = samples[index]["stage"] as? String ?? ""
            return stage.hasPrefix("keyboard-") || stage.hasPrefix("dismiss-")
        }
        checks.append(["name": "every keyboard-only resize preserves content height within one point", "passed": pureResizes.allSatisfy { index in
            abs((samples[index]["height"] as? CGFloat ?? 0) - (samples[index-1]["height"] as? CGFloat ?? 0)) < 1
        }])
        checks.append(["name": "last actual message stays visible instead of an empty estimated area", "passed": samples.allSatisfy { $0["lastMessageVisible"] as? Bool == true }])
        checks.append(["name": "keyboard and send settle on a valid bottom without a user swipe", "passed": samples.allSatisfy { abs(($0["offset"] as? CGFloat ?? 0) - ($0["bottom"] as? CGFloat ?? 0)) < 13 }])
        let formula = "(\\arccos x)'=-\\frac1{\\sqrt{1-x^2}}"
        let rendered = await BlockMathRenderer.render(request: .init(source: formula, fontSize: 19, color: .white, scale: 3, display: true))
        checks.append(["name": "screenshot arccos formula renders when passed as a complete math block", "passed": rendered != nil])
        let complete = RichMarkdownParser.parseSafely("\\[\n" + formula + "\n\\]")
        let interrupted = RichMarkdownParser.parseSafely("\\[\n" + formula + "\n")
        checks.append(["name": "closed delimiter creates math while interrupted source remains unclosed", "passed": complete != interrupted && complete.contains { if case .mathBlock = $0 { return true }; return false }])
        let failed = checks.filter { $0["passed"] as? Bool == false }.count
        try! JSONSerialization.data(withJSONObject: ["checks": checks,"samples":samples,"passed":checks.count-failed,"failed":failed], options: [.prettyPrinted,.sortedKeys])
            .write(to: directory.appendingPathComponent("keyboard-results.json"))
        window.isHidden = true
    }
}
