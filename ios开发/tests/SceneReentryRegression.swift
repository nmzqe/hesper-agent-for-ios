// Appended only to the isolated regression app, alongside the production parser.
@MainActor
private final class SceneReentryScreen: ObservableObject {
    @Published var active = true
    @Published var appActive = true
    @Published var covered = false
    @Published var width: CGFloat? = nil
    @Published var typeSize = DynamicTypeSize.large
}

private struct SceneReentryRoot: View {
    @ObservedObject var store: ChatStore
    @ObservedObject var screen: SceneReentryScreen
    var body: some View {
        // These UIKit-hosted fixture windows do not inherit WindowGroup's
        // scenePhase environment. Feed the same visibility gate from actual
        // UIApplication lifecycle notifications for the external scene test.
        ChatView(store: store, isPresentationActive: screen.active && !screen.covered && screen.appActive)
            .frame(width: screen.width)
            .dynamicTypeSize(screen.typeSize)
            .fullScreenCover(isPresented: $screen.covered) { SettingsView(store: store) }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                screen.appActive = false
                SceneReentryRegression.scenePhases.append("inactive")
                store.updateAppActivityState(isActive: false)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
                SceneReentryRegression.scenePhases.append("background")
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                screen.appActive = true
                SceneReentryRegression.scenePhases.append("active")
                store.updateAppActivityState(isActive: true)
            }
    }
}

@MainActor
enum SceneReentryRegression {
    static var checks: [[String: Any]] = []
    static var scenePhases: [String] = []
    static var directory: URL { StreamingPipelineRegression.directory }
    static func pause(_ ms: Int) async { await StreamingPipelineRegression.pause(ms) }
    static func check(_ passed: Bool, _ name: String, _ data: [String: Any] = [:]) {
        var item = data; item["name"] = name; item["passed"] = passed; checks.append(item)
    }

    /// 第 41 条以后每个对话一层列表：找现在显示的那层。
    static func list(_ host: UIViewController) -> PreparedMessageListController? {
        StreamingInteractionRegression.findList(host)
    }

    fileprivate static func mount(_ store: ChatStore, _ screen: SceneReentryScreen)
        async -> (UIWindow, UIHostingController<SceneReentryRoot>, PreparedMessageListController)? {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return nil }
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: SceneReentryRoot(store: store, screen: screen))
        window.rootViewController = host; window.makeKeyAndVisible()
        for _ in 0..<600 {
            if let current = list(host),
               let owner = current.collection.dataSource as? PreparedConversationList.Coordinator,
               !owner.parent.presentation.isPreparing, owner.parent.presentation.isLayoutReady?() == true {
                await pause(350)
                return (window, host, current)
            }
            await pause(20)
        }
        let owner = list(host)?.collection.dataSource as? PreparedConversationList.Coordinator
        check(false, "fixture mounts and finishes initial preparation", [
            "listExists": list(host) != nil, "preparing": owner?.parent.presentation.isPreparing ?? false,
            "activity": owner?.isPresentationActive ?? false, "loadingEvents": loadingCount()])
        window.isHidden = true
        return nil
    }

    static func loadingCount() -> Int { SessionLoadingRegression.events.filter { $0.0 == "loading" }.count }

    static func run() async {
        await modelChecks()
        await completedChecks()
        await streamChecks(finishesWhileHidden: false)
        await streamChecks(finishesWhileHidden: true)
        let result: [String: Any] = ["checks": checks, "scenePhases": scenePhases,
            "passed": checks.filter { $0["passed"] as? Bool == true }.count,
            "failed": checks.filter { $0["passed"] as? Bool == false }.count]
        try! JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
            .write(to: directory.appendingPathComponent("scene-reentry-results.json"))
    }

    static func modelChecks() async {
        let activity = ChatPresentationActivity()
        let model = StreamingRevealModel()
        model.observePresentationActivity(activity)
        let sourceID = UUID()
        let prefix = String(repeating: "已有文字🙂", count: 40)
        model.update(target: prefix, sourceID: sourceID, sourceRevision: 1)
        await pause(220)
        activity.setActive(false)
        let before = model.presentation
        let ticks = StreamingRenderProbe.ticks
        let full = prefix + String(repeating: "后台新字e\u{301}", count: 60)
        model.update(target: full, isFinishing: true, sourceID: sourceID, sourceRevision: 2)
        await pause(250)
        check(model.presentation == before && StreamingRenderProbe.ticks == ticks,
              "paused reveal keeps its cursor and publishes no hidden frames")
        activity.setActive(true)
        await pause(250)
        check(model.presentation.generation == before.generation
            && model.presentation.displayedCharacterCount > before.displayedCharacterCount
            && model.presentation.displayedCharacterCount < full.count,
              "resume reuses the cursor and samples gradual catch-up instead of dumping the backlog")
        model.stop()

        let parser = IncrementalMarkdownParseModel()
        activity.setActive(false)
        parser.observePresentationActivity(activity)
        var notifications = 0
        let subscription = parser.objectWillChange.sink { notifications += 1 }
        let markdown = "## Already queued\n\nA **closed block** and $x^2$.\n\n"
        parser.submitCompletion(generation: 1, source: markdown, characterCount: markdown.count, sourceMutationRevision: 0)
        for _ in 0..<200 {
            if parser.presentation.committedCharacterCount == markdown.count { break }
            await pause(10)
        }
        let ids = parser.presentation.renderBlocks.map(\.id)
        check(!ids.isEmpty && notifications == 0,
              "queued background parse finishes without notifying hidden SwiftUI")
        activity.setActive(true)
        check(notifications == 1 && parser.presentation.renderBlocks.map(\.id) == ids,
              "resume publishes the prepared result once with the same block identities")
        subscription.cancel(); parser.stop()

        activity.setActive(false)
        let waiter = Task { await activity.waitUntilActive() }
        await pause(30); waiter.cancel()
        check(await waiter.value == false, "cancelled hidden preparation exits without waiting for a future return")
    }

    static func completedChecks() async {
        let messages = (0..<8).map { index in
            ChatMessage(role: .assistant, text: "## Completed \(index)\n\n" +
                String(repeating: "Stable **formatted** text with $x^2+1$.\n\n", count: 4))
        }
        let session = ChatSession(messages: messages)
        let other = ChatSession(messages: [ChatMessage(role: .assistant, text: "Other conversation")])
        let store = ChatStore(regressionSessions: [session, other])
        let screen = SceneReentryScreen()
        guard let (window, host, current) = await mount(store, screen),
              let owner = current.collection.dataSource as? PreparedConversationList.Coordinator else { return }
        defer { window.isHidden = true }
        owner.parent.scrollController.suspendAutomaticFollowing()
        current.collection.setContentOffset(CGPoint(x: 0, y: 80), animated: false)
        await pause(350)
        let position = owner.capturePosition()
        let generation = owner.parent.presentation.generation
        let loading = loadingCount()
        let children = current.children.map(ObjectIdentifier.init)
        let applies = PreparedConversationList.Coordinator.applyRounds
        let misses = MarkdownBlockMeasurementCache.missCount
        for _ in 0..<3 { screen.active = false; await pause(150); screen.active = true; await pause(200) }
        let after = owner.capturePosition()
        check(list(host) === current && owner.parent.presentation.generation == generation && loadingCount() == loading,
              "three unchanged inactive/active cycles retain the list and never restart preparation")
        check(current.children.map(ObjectIdentifier.init) == children && owner.unchangedResumeCount >= 3,
              "unchanged resume fast path is reached and preserves hosted row instances",
              ["unchangedResumes": owner.unchangedResumeCount])
        check(PreparedConversationList.Coordinator.applyRounds == applies && MarkdownBlockMeasurementCache.missCount == misses,
              "unchanged cycles do zero list apply rounds and zero block cache misses",
              ["applyRounds": PreparedConversationList.Coordinator.applyRounds - applies,
               "cacheMisses": MarkdownBlockMeasurementCache.missCount - misses])
        check(after?.id == position?.id && abs((after?.offsetWithinMessage ?? -99) - (position?.offsetWithinMessage ?? 0)) < 1,
              "unchanged resume preserves the exact message and reading offset")
        screen.covered = true; await pause(600)
        let hiddenApplies = PreparedConversationList.Coordinator.applyRounds
        await pause(200)
        check(list(host) === current && !owner.isPresentationActive
            && PreparedConversationList.Coordinator.applyRounds == hiddenApplies,
              "settings retains the completed list without hidden layout work")
        screen.covered = false; await pause(650)
        check(list(host) === current && owner.parent.presentation.generation == generation && loadingCount() == loading,
              "return from a real full-screen cover does not restart the completed task")

        if ProcessInfo.processInfo.environment["WENXIA_REENTRY_REAL_SCENE"] == "1" {
            scenePhases = []
            try? Data("ready".utf8).write(to: directory.appendingPathComponent("scene-reentry-request.txt"))
            await pause(5000)
            check(scenePhases.contains("background") && scenePhases.contains("active") && list(host) === current
                && owner.parent.presentation.generation == generation && loadingCount() == loading,
                  "actual simulator background/foreground cycle retains list and preparation",
                  ["phases": scenePhases])
        }

        // Real invalidation must still work; a preserved page must not become a
        // stale-cache shortcut when the display environment or session changes.
        screen.active = false; await pause(100)
        screen.width = 320; screen.typeSize = .xxxLarge
        await pause(150)
        check(loadingCount() == loading, "changed hidden environment waits instead of measuring offscreen")
        screen.active = true
        for _ in 0..<500 {
            if loadingCount() > loading, let changed = list(host),
               let next = changed.collection.dataSource as? PreparedConversationList.Coordinator,
               !next.parent.presentation.isPreparing { break }
            await pause(20)
        }
        check(loadingCount() > loading, "width and font changes take the real preparation path")
        screen.active = false; await pause(100)
        store.selectSession(other); await pause(150); screen.active = true
        for _ in 0..<300 {
            if (list(host)?.collection.dataSource as? PreparedConversationList.Coordinator)?.displayedSessionID == other.id { break }
            await pause(20)
        }
        check((list(host)?.collection.dataSource as? PreparedConversationList.Coordinator)?.displayedSessionID == other.id,
              "switching sessions while hidden cannot restore the previous conversation")
    }

    static func streamChecks(finishesWhileHidden: Bool) async {
        let label = finishesWhileHidden ? "EOF while hidden" : "live return"
        let assistant = ChatMessage(role: .assistant, text: "", isStreaming: true)
        let session = ChatSession(messages: [ChatMessage(role: .user, text: "Replay"), assistant])
        let store = ChatStore(regressionSessions: [session])
        let screen = SceneReentryScreen()
        guard let (window, host, current) = await mount(store, screen),
              let owner = current.collection.dataSource as? PreparedConversationList.Coordinator else { return }
        defer { window.isHidden = true }
        let part = "新增正文🙂 **bold**\n\n"
        let reasoningPart = "新增思考🙂\n"
        let count = finishesWhileHidden ? 22 : 65
        let packets = (0..<count).map { _ in StreamingPipelineRegression.packet(
            ["content": part, "reasoning_content": reasoningPart], delay: 55) }
            + [.init(delayMS: 60, data: Data("data: [DONE]\n\n".utf8))]
        StreamingReplayURLProtocol.configure(packets)
        let task = await store.regressionStartManagedStream(assistantID: assistant.id)
        await pause(350)
        let generation = owner.parent.presentation.generation
        let loading = loadingCount()
        screen.active = false; await pause(150)
        let ticks = StreamingRenderProbe.ticks
        let applies = PreparedConversationList.Coordinator.applyRounds
        let received = StreamingReplayURLProtocol.progress().packets
        await pause(finishesWhileHidden ? 1500 : 550)
        check(StreamingReplayURLProtocol.progress().packets > received,
              "\(label): SSE continues receiving while presentation is paused")
        // 2026-10-10 第 41 条：正在写的那一条例外，界面藏起来时照常出字（只是不画），出字时钟要接着走；
        // 原来这里要求一下都不走。列表照旧不重排。这一页只有这一条在出字。
        check(list(host) === current && !owner.isPresentationActive && StreamingRenderProbe.ticks > ticks
            && PreparedConversationList.Coordinator.applyRounds == applies,
              "\(label): retained hidden page keeps revealing the streaming answer with no list apply rounds",
              ["ticks": StreamingRenderProbe.ticks - ticks, "applies": PreparedConversationList.Coordinator.applyRounds - applies])
        if finishesWhileHidden {
            await task.value
            check(store.message(id: assistant.id)?.text == String(repeating: part, count: count)
                && store.message(id: assistant.id)?.isStreaming == false,
                  "EOF while hidden: complete source and terminal state are retained")
            let saved = await store.regressionPersistedSession(session.id)
            check(saved?.messages.first(where: { $0.id == assistant.id })?.text == String(repeating: part, count: count),
                  "EOF while hidden: complete source is persisted")
        }
        screen.active = true; await pause(350)
        check(list(host) === current && owner.parent.presentation.generation == generation && loadingCount() == loading,
              "\(label): resume reuses the same list and preparation generation")
        check(StreamingRenderProbe.ticks > ticks, "\(label): retained reveal clock resumes")
        await task.value
        let fullSource = String(repeating: part, count: count)
        let identity = CompletedMarkdownIdentity(sessionID: session.id, streamID: assistant.id,
            sourceID: store.message(id: assistant.id)?.activeAssistantVariantID ?? assistant.id)
        for _ in 0..<600 {
            if CompletedMarkdownPresentationCache.value(for: identity, source: fullSource) != nil { break }
            await pause(20)
        }
        let completed = CompletedMarkdownPresentationCache.value(for: identity, source: fullSource)
        check(completed?.presentation.renderBlocks.map(\.block) == RichMarkdownParser.parseSafely(fullSource),
              "\(label): retained on-screen parser completes the entire resumed answer")
        check(store.message(id: assistant.id)?.text == String(repeating: part, count: count),
              "\(label): no source characters are lost")
        check(store.message(id: assistant.id)?.reasoningText == String(repeating: reasoningPart, count: count),
              "\(label): reasoning and body both survive hidden reception")
        check(!owner.parent.scrollController.isAutomaticFollowingSuspended,
              "\(label): automatic-follow intent survives pause")
    }
}
