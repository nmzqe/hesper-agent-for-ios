// Appended to PreparedConversationList.swift only in the isolated app. The
// controlled callbacks run inside a real collection layout, under isApplying.
@MainActor
enum SessionSwitchHeightDrainRegression {
    static var checks: [[String: Any]] = []
    static var offsetWriteCalls = 0
    static var mountTimeouts = 0
    static func check(_ value: Bool, _ name: String, _ data: [String: Any] = [:]) {
        var result = data; result["name"] = name; result["passed"] = value; checks.append(result)
    }
    static func pause(_ ms: Int = 80) async { try? await Task.sleep(for: .milliseconds(ms)) }

    @MainActor
    final class Fixture {
        let presentation = PreparedConversationPresentation()
        let scroll = ChatScrollController()
        let controller = PreparedMessageListController()
        let window: UIWindow
        let message = ChatMessage(role: .assistant, text: "Controlled layout row")
        var session: ChatSession
        var owner: PreparedConversationList.Coordinator!
        var height: CGFloat = 1200

        init(_ scene: UIWindowScene) {
            window = UIWindow(windowScene: scene)
            session = ChatSession(messages: [message])
            prepare()
            owner = PreparedConversationList.Coordinator(parent())
            owner.connect(controller)
            window.rootViewController = controller
            window.makeKeyAndVisible()
            controller.view.frame = window.bounds
            controller.view.layoutIfNeeded()
            owner.scheduleUpdate()
        }
        func prepare() {
            presentation.reset(session: session, position: nil)
            presentation.stage(message.id, height: height)
            presentation.publish(); presentation.isPreparing = false
        }
        func parent(active: Bool = true) -> PreparedConversationList {
            PreparedConversationList(session: session, presentation: presentation, scrollController: scroll,
                isPresentationActive: active, row: { [weak self] _, _ in
                    AnyView(Color.clear.frame(height: self?.height ?? 1200))
                }, footer: AnyView(EmptyView()), hasFooter: false, rowRevision: "fixed",
                onMetrics: { _ in }, onTap: {})
        }
        func injectDuringLayout(_ heights: [CGFloat]) {
            let previous = controller.collection.didLayout
            controller.collection.didLayout = { [weak self] in
                previous?()
                guard let self, self.owner.isApplying else { return }
                self.controller.collection.didLayout = previous
                check(true, "height callback actually executes during apply")
                for height in heights {
                    self.owner.pendingHeights[self.message.id] = height
                    self.owner.scheduleUpdate()
                }
            }
            controller.collection.setNeedsLayout()
            owner.scheduleUpdate()
            check(owner.queuedHeightUpdate != nil && !owner.pendingHeights.isEmpty,
                  "reentrant height is retained and one continuation is queued")
        }
        func close() {
            PreparedConversationList.dismantleUIViewController(controller, coordinator: owner)
            window.isHidden = true
        }
    }

    static func controlledChecks() async {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else {
            check(false, "window scene exists"); return
        }
        do {
            let f = Fixture(scene); await pause()
            f.injectDuringLayout([1240, 1260, 1280])
            let rounds = PreparedConversationList.Coordinator.applyRounds
            await pause()
            check(f.owner.pendingHeights.isEmpty && f.owner.queuedHeightUpdate == nil,
                  "deferred heights drain without another external update")
            check(f.controller.layout.height(for: f.message.id) == 1280,
                  "multiple callbacks commit the latest height", ["height": f.controller.layout.height(for: f.message.id) ?? -1])
            check(PreparedConversationList.Coordinator.applyRounds - rounds == 1,
                  "multiple reentrant notifications coalesce into one pass",
                  ["extraPasses": PreparedConversationList.Coordinator.applyRounds - rounds])
            let idle = PreparedConversationList.Coordinator.applyRounds
            await pause(180)
            check(PreparedConversationList.Coordinator.applyRounds == idle,
                  "drained layout does not keep scheduling empty passes")
            f.close()
        }
        do {
            let f = Fixture(scene); await pause()
            f.injectDuringLayout([1280])
            f.owner.pendingHeights[f.message.id] = 1300
            f.owner.scheduleUpdate()
            let rounds = PreparedConversationList.Coordinator.applyRounds
            check(f.controller.layout.height(for: f.message.id) == 1300 && f.owner.pendingHeights.isEmpty,
                  "ordinary height updates still commit synchronously")
            await pause()
            check(PreparedConversationList.Coordinator.applyRounds == rounds,
                  "a synchronous pass cancels its redundant queued predecessor")
            f.close()
        }
        do {
            let f = Fixture(scene); await pause()
            f.injectDuringLayout([1280])
            f.owner.update(f.parent(active: false))
            let rounds = PreparedConversationList.Coordinator.applyRounds
            await pause()
            check(PreparedConversationList.Coordinator.applyRounds == rounds && !f.owner.pendingHeights.isEmpty,
                  "hidden page cancels queued layout but retains pending height")
            f.owner.update(f.parent())
            check(f.controller.layout.height(for: f.message.id) == 1280 && f.owner.pendingHeights.isEmpty,
                  "resume submits retained height through the existing active path")
            f.close()
        }
        do {
            let f = Fixture(scene); await pause()
            f.injectDuringLayout([1280])
            f.session = ChatSession(messages: [f.message])
            f.prepare(); f.owner.update(f.parent())
            let rounds = PreparedConversationList.Coordinator.applyRounds
            await pause()
            check(f.owner.displayedSessionID == f.session.id && f.controller.layout.height(for: f.message.id) == 1200,
                  "old heights cannot leak to a new session even with the same row ID")
            check(PreparedConversationList.Coordinator.applyRounds == rounds,
                  "previous session's queued callback performs no additional layout")
            f.close()
        }
        do {
            let f = Fixture(scene); await pause()
            f.injectDuringLayout([1280])
            let rounds = PreparedConversationList.Coordinator.applyRounds
            // ChatView resets before removing its old list; exercise the gap
            // before dismantle, without pretending a new list is already ready.
            f.presentation.reset(session: f.session, position: nil)
            await pause()
            check(PreparedConversationList.Coordinator.applyRounds == rounds,
                  "a new preparation generation rejects the old queued callback")
            f.close()
        }
        do {
            let f = Fixture(scene); await pause()
            f.injectDuringLayout([1280])
            f.close()
            let rounds = PreparedConversationList.Coordinator.applyRounds
            await pause()
            check(PreparedConversationList.Coordinator.applyRounds == rounds && f.owner.queuedHeightUpdate == nil,
                  "dismantled list performs no queued layout")
        }
        do {
            let f = Fixture(scene); await pause()
            f.scroll.beginDirectInteraction()
            check(f.presentation.isInteracting?() == true, "gesture check enters the actual interaction gate")
            offsetWriteCalls = 0
            let offset = f.controller.collection.contentOffset.y
            f.injectDuringLayout([1280])
            await pause()
            check(f.controller.layout.height(for: f.message.id) == 1280 && f.owner.pendingHeights.isEmpty,
                  "interaction still commits the deferred height")
            check(offsetWriteCalls == 0 && abs(f.controller.collection.contentOffset.y - offset) < 0.75,
                  "interaction commits height without a scroll write",
                  ["setContentOffsetCalls": offsetWriteCalls, "offsetDelta": f.controller.collection.contentOffset.y - offset])
            f.scroll.endDirectInteraction(); f.close()
        }
    }

    static func realSwitchChecks() async {
        mountTimeouts = 0
        await SessionSwitchProbeRegression.run()
        let documents = StreamingPipelineRegression.directory
        let probe = try! JSONSerialization.jsonObject(with: Data(contentsOf:
            documents.appendingPathComponent("session-switch-probe-results.json"))) as! [String: Any]
        checks.append(contentsOf: probe["checks"] as! [[String: Any]])
        await SessionSwitchDiagnostics.flush()
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let records = ((try? FileManager.default.contentsOfDirectory(at: SessionSwitchDiagnostics.directory,
            includingPropertiesForKeys: nil)) ?? []).compactMap { url -> SessionSwitchDiagnostics.Record? in
                guard let data = try? Data(contentsOf: url),
                      let value = try? decoder.decode(SessionSwitchDiagnostics.Record.self, from: data),
                      value.processID == ProcessInfo.processInfo.processIdentifier,
                      [2, 3, 4].contains(value.sequence) else { return nil }
                return value
            }.sorted { $0.sequence < $1.sequence }
        check(records.count == 3, "cold A / B / warm A each have a switch record")
        for record in records {
            let wait = record.metrics["mounting"]?["mountWait"]?.totalMS ?? .infinity
            check(wait < 1000, "real switch \(record.sequence) becomes ready before timeout",
                  ["mountWaitMS": wait.isFinite ? wait : -1, "visibleAfterMS": record.visibleAfterMS ?? -1])
        }
        check(mountTimeouts == 0, "real switches reach readiness rather than falling through timeout",
              ["mountTimeouts": mountTimeouts])
    }

    static func run() async {
        await realSwitchChecks()
        await controlledChecks()
        let result: [String: Any] = ["checks": checks,
            "passed": checks.filter { $0["passed"] as? Bool == true }.count,
            "failed": checks.filter { $0["passed"] as? Bool == false }.count,
            "method": "Real ChatView A-B-A plus controlled reentrant height callbacks during UICollectionView layout; gesture uses the production direct-interaction gate, not physical touch."]
        try! JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
            .write(to: StreamingPipelineRegression.directory.appendingPathComponent("session-switch-height-drain-results.json"))
    }
}
