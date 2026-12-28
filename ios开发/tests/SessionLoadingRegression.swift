// Appended to MessageBubble.swift only in the isolated simulator test copy.
@MainActor
enum SessionLoadingRegression {
    static var events: [(String, UUID, Double)] = []
    static var mainReadAttempts = 0
    static var loadingScreenshotTaken = false
    static var window: UIWindow?
    static var checks: [[String: Any]] = []
    static var gaps: [Double] = []
    static weak var latestPresentation: PreparedConversationPresentation?
    static let viewport = SessionLoadingViewportModel()
    static var directory: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    static func record(_ phase: String, _ id: UUID) {
        events.append((phase, id, CACurrentMediaTime()))
        if phase == "loading", !loadingScreenshotTaken {
            loadingScreenshotTaken = true
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(30))
                screenshot("loading")
            }
        }
    }

    static func check(_ passed: Bool, _ name: String) {
        checks.append(["name": name, "passed": passed])
    }

    static func screenshot(_ name: String) {
        guard let window else { return }
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        try? image.pngData()?.write(to: directory.appendingPathComponent("session-\(name).png"))
    }

    static func waitVisible(_ id: UUID, after index: Int) async -> Bool {
        for _ in 0..<600 {
            if events.dropFirst(index).contains(where: { ($0.0 == "visible" || $0.0 == "empty") && $0.1 == id }) { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    static func cacheChecks() async {
        let identity = CompletedMarkdownIdentity(sessionID: UUID(), streamID: UUID(), sourceID: UUID())
        let source = "## 已完成内容\n\n这是**稳定文字**。\n\n$$\\frac{x^2+1}{2}$$"
        let parser = IncrementalMarkdownParseModel(identity: identity)
        parser.submitCompletion(generation: 1, source: source, characterCount: source.count, sourceMutationRevision: 1)
        for _ in 0..<200 {
            if parser.presentation.committedCharacterCount == source.count { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        let context = MarkdownPreparationContext(width: 340, typeSize: .large, direction: .leftToRight,
            legibility: nil, locale: Locale(identifier: "zh_CN"), colorScheme: .light, scale: 3, lineSpacing: 3)
        let blocks = parser.presentation.renderBlocks
        check(!blocks.isEmpty, "production parser completes the cold fixture")
        await context.prepare(blocks, sessionID: identity.sessionID)
        let keys = blocks.map { MarkdownBlockMeasurementCache.Key(id: $0.id, width: 340, environment: context.environment) }
        let sizes = keys.map { MarkdownBlockMeasurementCache.value(for: $0) }
        check(sizes.allSatisfy { $0 != nil }, "all stable fixture blocks have measured sizes")
        await PresentationArchiveStore.shared.flush()
        CompletedMarkdownPresentationCache.clear()
        MarkdownBlockMeasurementCache.clear()
        check(CompletedMarkdownPresentationCache.value(for: identity, source: source) == nil,
              "cold document lookup does not synchronously read its existing disk archive")
        check(keys.allSatisfy { MarkdownBlockMeasurementCache.value(for: $0) == nil },
              "cold layout lookup does not synchronously read its existing disk heights")
        await CompletedMarkdownPresentationCache.restore(identity: identity, source: source)
        await MarkdownBlockMeasurementCache.restore(keys)
        check(CompletedMarkdownPresentationCache.value(for: identity, source: source)?.presentation.renderBlocks.map(\.id) == blocks.map(\.id),
              "background restoration preserves stable block identities")
        check(keys.map { MarkdownBlockMeasurementCache.value(for: $0) } == sizes,
              "background restoration preserves exact measured heights")
        check(CompletedMarkdownPresentationCache.value(for: identity, source: source + "变更") == nil,
              "changed source cannot borrow the completed document")
        check(blocks.allSatisfy { MarkdownBlockMeasurementCache.value(for: .init(id: $0.id, width: 320, environment: context.environment)) == nil },
              "changed width cannot borrow old heights")
        let formula = FormulaRenderRequest(source: "\\frac{x^2+1}{2}", fontSize: 19, color: .black, scale: 3, display: true)
        let rendered = await BlockMathRenderer.render(request: formula)
        BlockMathRenderer.clear()
        check(BlockMathRenderer.cachedSize(request: formula) == nil, "cold formula geometry lookup is memory only")
        _ = await BlockMathRenderer.render(request: formula)
        check(rendered != nil && BlockMathRenderer.cachedSize(request: formula) == rendered?.size,
              "formula worker restores its exact geometry before display")
        let history = ChatSession(messages: (0..<10).map { ChatMessage(role: .assistant, text: "第 \($0) 条稳定消息") })
        await RichTextPresentationPreparation.prepare(history, width: 340, typeSize: .large, direction: .leftToRight,
            legibility: nil, locale: context.locale, colorScheme: .light, scale: 3, messageLimit: 6)
        let prepared = history.messages.map { message in
            CompletedMarkdownPresentationCache.value(for: .init(sessionID: history.id, streamID: message.id,
                sourceID: message.activeAssistantVariantID ?? message.id), source: message.text) != nil
        }
        check(prepared == [false, false, false, false, true, true, true, true, true, true],
              "explicit suffix preparation remains available for large-history batches")
        await RichTextPresentationPreparation.prepare(history, width: 340, typeSize: .large, direction: .leftToRight,
            legibility: nil, locale: context.locale, colorScheme: .light, scale: 3)
        check(history.messages.allSatisfy { message in
            CompletedMarkdownPresentationCache.value(for: .init(sessionID: history.id, streamID: message.id,
                sourceID: message.activeAssistantVariantID ?? message.id), source: message.text) != nil
        }, "whole preparation includes messages outside the initial suffix")
        _ = await PreparedCodeHighlightCache.prepare(code: "let answer = 42", language: "swift", dark: false)
        check(PreparedCodeHighlightCache.value(code: "let answer = 42", language: "swift", dark: false) != nil,
              "code colors are synchronously reusable before mounting")
        check(PreparedCodeHighlightCache.value(code: "let answer = 43", language: "swift", dark: false) == nil
            && PreparedCodeHighlightCache.value(code: "let answer = 42", language: "swift", dark: true) == nil,
              "code content and appearance changes cannot borrow old colors")
        parser.stop()
    }

    static func run() async {
        await cacheChecks()
        let store = ChatStore()
        for _ in 0..<200 {
            if store.isConversationDatabaseReady { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        check(store.isConversationDatabaseReady, "isolated conversation store initializes")
        let source = (0..<22).map { index in
            "## 第 \(index + 1) 节\n\n这是用于验证切换布局的**稳定内容**，含行内公式 $x^2+1$。\n\n$$\\frac{x^{\(index + 1)}+1}{\\sqrt{2}}$$\n\n- 第一点\n- 第二点\n"
        }.joined(separator: "\n")
        let a = ChatSession(title: "长公式对话", messages: [ChatMessage(role: .user, text: "解释这些公式"), ChatMessage(role: .assistant, text: source)])
        let b = ChatSession(title: "普通对话", messages: [ChatMessage(role: .user, text: "你好"), ChatMessage(role: .assistant, text: "已切换到普通对话。")])
        let empty = ChatSession(title: "空对话", messages: [])
        let blank = ChatSession(title: "空消息", messages: [ChatMessage(role: .assistant, text: "")])
        let long = ChatSession(title: "长历史", messages: (0..<70).map { ChatMessage(role: $0.isMultiple(of: 2) ? .user : .assistant, text: "第 \($0) 条消息。\n\n稳定内容。") })
        var liveMessage = ChatMessage(role: .assistant, text: "正在输出的内容")
        liveMessage.isStreaming = true
        let live = ChatSession(title: "流式对话", messages: [liveMessage])
        store.sessions = [a, b, empty, blank, long, live]
        store.selectSession(empty)
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
        let host = UIHostingController(rootView: SessionLoadingViewport(store: store, model: viewport))
        let testWindow = UIWindow(windowScene: scene)
        testWindow.rootViewController = host
        window = testWindow
        testWindow.makeKeyAndVisible()

        let pulse = Task { @MainActor in
            var previous = CACurrentMediaTime()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
                let now = CACurrentMediaTime(); gaps.append((now - previous) * 1000); previous = now
            }
        }
        check(await waitVisible(empty.id, after: 0), "startup empty conversation displays immediately")
        check(!events.contains { $0.0 == "loading" && $0.1 == empty.id }, "startup empty conversation never enters loading")
        let coldStart = events.count
        store.selectSession(a)
        check(await waitVisible(a.id, after: coldStart), "cold formula conversation reaches the visible state")
        try? await Task.sleep(for: .milliseconds(240))
        screenshot("visible")
        var start = events.count
        store.selectSession(b)
        check(await waitVisible(b.id, after: start), "ordinary conversation reaches the visible state")
        start = events.count
        store.selectSession(a)
        try? await Task.sleep(for: .milliseconds(25))
        store.selectSession(b)
        try? await Task.sleep(for: .milliseconds(25))
        store.selectSession(empty)
        check(await waitVisible(empty.id, after: start), "rapid A-B-empty switching finishes on the last choice")
        check(!events.dropFirst(start).contains { $0.0 == "loading" && $0.1 == empty.id },
              "switching to a new empty conversation bypasses loading")
        let afterLastChoice = events.count
        try? await Task.sleep(for: .milliseconds(300))
        check(!events.dropFirst(afterLastChoice).contains { $0.0 == "visible" && $0.1 != empty.id },
              "cancelled preparations never reveal an older destination")
        start = events.count
        store.selectSession(blank)
        check(await waitVisible(blank.id, after: start), "a zero-height final message cannot leave the loading screen stuck")
        start = events.count
        store.selectSession(long)
        check(await waitVisible(long.id, after: start), "lazy long history attaches its actual last message before revealing")
        check(latestPresentation?.entries.values.filter(\.ready).count == 70,
              "a small 70-message history has all rows prepared before reveal")
        start = events.count
        store.selectSession(live)
        let stream = Task { @MainActor in
            for _ in 0..<70 {
                if let index = store.sessions.firstIndex(where: { $0.id == live.id }) {
                    store.sessions[index].messages[0].text += " 新内容"
                    store.sessions[index].messages[0].streamRevision += 1
                }
                try? await Task.sleep(for: .milliseconds(30))
            }
        }
        check(await waitVisible(live.id, after: start), "SSE destination reveals without waiting for the response to finish")
        stream.cancel()
        start = events.count
        store.selectSession(a)
        check(await waitVisible(a.id, after: start), "warm return to the formula conversation reveals successfully")
        check(events.filter { $0.0 == "visible" }.allSatisfy { visible in
            events.contains { $0.0 == "mounted" && $0.1 == visible.1 && $0.2 <= visible.2 }
        }, "every reveal follows destination mounting")
        check(mainReadAttempts == 0, "actual cache and ChatView paths never request a main-thread archive read")
        pulse.cancel()
        await FullConversationRegression.run(store: store, window: testWindow)
        let failed = checks.filter { $0["passed"] as? Bool == false }.count
        let result: [String: Any] = ["checks": checks, "passed": checks.count - failed, "failed": failed,
            "heartbeatMaxMS": gaps.max() ?? 0,
            "events": events.map { ["phase": $0.0, "session": $0.1.uuidString, "time": $0.2] },
            "method": "Real production ChatView and caches in an isolated simulator app; synthetic conversations; no network or phone-performance claim."]
        try! JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
            .write(to: directory.appendingPathComponent("session-loading-results.json"))
        print("SESSION_LOADING: \(checks.count - failed)/\(checks.count)")
    }
}

@MainActor
final class SessionLoadingViewportModel: ObservableObject {
    @Published var width: CGFloat?
    @Published var typeSize: DynamicTypeSize = .large
}

private struct SessionLoadingViewport: View {
    @ObservedObject var store: ChatStore
    @ObservedObject var model: SessionLoadingViewportModel
    var body: some View {
        ChatView(store: store).preferredColorScheme(.light)
            .dynamicTypeSize(model.typeSize).frame(width: model.width)
    }
}
