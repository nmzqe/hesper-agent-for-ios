// Appended only to isolated MessageBubble.swift. No test code ships to the phone.
@MainActor
enum DiagnosticSwitchRegression {
    static var window: UIWindow?

    static func run() async {
        var checks: [[String: Any]] = []
        func check(_ value: Bool, _ name: String) { checks.append(["passed": value, "name": name]) }
        let suite = "local.wenxia.diagnostic-test.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        func preferences(_ arguments: [String] = [], _ environment: [String: String] = [:]) -> DiagnosticPreferences {
            DiagnosticPreferences(defaults: defaults, arguments: arguments, environment: environment)
        }
        let first = preferences()
        check(first.configuration == 0, "fresh installation has no enabled performance probes")
        first.setMask(DevelopmentProbe.sessionSwitch.bit | DevelopmentProbe.scrollGeometry.bit)
        check(preferences().configuration == DevelopmentProbe.sessionSwitch.bit | DevelopmentProbe.scrollGeometry.bit,
              "a fresh preferences instance restores the exact persisted selection")
        _ = preferences(["app", "-WenxiaSessionSwitchProbe", "0"], ["WENXIA_SESSION_SWITCH_PROBE": "1"])
        check(preferences().configuration == DevelopmentProbe.scrollGeometry.bit,
              "explicit argument zero overrides environment one and persists disabling")
        _ = preferences([], ["WENXIA_DIAGNOSTIC_PROBES": "markdownLayout,streaming,unknown"])
        check(preferences().configuration == DevelopmentProbe.markdownLayout.bit | DevelopmentProbe.streaming.bit,
              "named launch selection enables only known requested categories")
        _ = preferences([], ["WENXIA_DIAGNOSTIC_PROBES": ""])
        check(preferences().configuration == 0, "explicit empty selection persists all-off")
        _ = preferences(["app", "-WenxiaPresentationDiagnostics", "0", "unrelated", "1"])
        check(preferences().configuration == 0, "an unrelated argument one cannot enable signposts")
        _ = preferences(["app", "-WenxiaPresentationDiagnostics", "1"])
        check(preferences().configuration == DevelopmentProbe.presentation.bit, "legacy signpost opt-in persists")

        DevelopmentDiagnostics.disableAll()
        var evaluated = 0, samples: [Int] = []
        func expensiveSample() -> Int { evaluated += 1; return evaluated }
        DevelopmentDiagnostics.append(expensiveSample(), to: &samples, probe: .listLayout)
        check(evaluated == 0 && samples.isEmpty && DevelopmentDiagnostics.start(.listLayout) == nil,
              "disabled probes do not evaluate sample payloads or start timing")
        DevelopmentDiagnostics.setEnabled(true, for: .listLayout)
        check(DevelopmentProbe.allCases.filter { DevelopmentDiagnostics.enabled($0) } == [.listLayout],
              "live enabling is isolated to one category")
        let old = DevelopmentDiagnostics.start(.listLayout)
        check(old != nil, "enabled main-thread timing path is exercised")
        DevelopmentDiagnostics.setEnabled(false, for: .listLayout)
        DevelopmentDiagnostics.setEnabled(true, for: .listLayout)
        check(DevelopmentDiagnostics.elapsed(old) == nil, "off/on transitions invalidate old timing spans")
        for _ in 0..<(DevelopmentDiagnostics.sampleLimit + 3) {
            DevelopmentDiagnostics.append(expensiveSample(), to: &samples, probe: .listLayout)
        }
        check(samples.count == DevelopmentDiagnostics.sampleLimit && evaluated == DevelopmentDiagnostics.sampleLimit,
              "full buffers stop both storage growth and payload evaluation")
        let backgroundRecords = await Task.detached { DevelopmentDiagnostics.records(.listLayout) }.value
        check(!backgroundRecords, "main-thread diagnostic buffers reject off-main layout sampling")

        DevelopmentDiagnostics.disableAll()
        let beforeList = PreparedConversationList.Coordinator.applyRounds
        let beforeGeometry = PreparedConversationList.Coordinator.heightEvents.count
        let beforeCache = MarkdownBlockMeasurementCache.snapshot()
        // Real ChatView cold A -> B -> warm A, with every diagnostic category off.
        await SessionSwitchProbeRegression.run()
        check(PreparedConversationList.Coordinator.applyRounds == beforeList,
              "real cold/warm mounting leaves list counters unchanged while disabled")
        check(PreparedConversationList.Coordinator.heightEvents.count == beforeGeometry,
              "real cold/warm mounting leaves geometry arrays unchanged while disabled")
        let afterCache = MarkdownBlockMeasurementCache.snapshot()
        check(afterCache.hitCount == beforeCache.hitCount && afterCache.missCount == beforeCache.missCount
            && afterCache.pagePassCount == beforeCache.pagePassCount,
              "real rich layout leaves cache diagnostic counters unchanged while disabled")

        let textView = StreamingPlainTextView(frame: .zero, textContainer: nil)
        textView.textContainerInset = .zero; textView.textContainer.lineFragmentPadding = 0
        let coordinator = LargePlainTextKitView.Coordinator()
        let text = String(repeating: "完整的纯文本测量。\n", count: 100)
        func measure() -> CGSize {
            LargePlainTextKitView.resolveHeight(text: text, font: .systemFont(ofSize: 17), color: .label,
                isScrollEnabled: false, maximumHeight: .greatestFiniteMagnitude,
                width: 340, textView: textView, coordinator: coordinator)
        }
        let offSize = measure()
        check(offSize.height > 0 && coordinator.measureCallCount == 0 && coordinator.measureTotalMS == 0,
              "plain text still measures correctly with recording off")
        DevelopmentDiagnostics.setEnabled(true, for: .streaming)
        let onSize = measure()
        check(onSize == offSize && coordinator.measureCachedCount > 0,
              "enabling diagnostics preserves the functional text size cache")

        var frames = 0, publications = 0
        StreamingRevealModel.frameRecorder = { _ in frames += 1 }
        StreamingRevealModel.publicationRecorder = { _ in publications += 1 }
        defer { StreamingRevealModel.frameRecorder = nil; StreamingRevealModel.publicationRecorder = nil }
        func reveal() -> Int {
            let model = StreamingRevealModel()
            model.update(target: String(repeating: "新文字", count: 100)); model.stop()
            let start = CACurrentMediaTime()
            for frame in 0..<300 { model.regressionTick(start + Double(frame) / 60) }
            model.stop(); return model.presentation.displayedCharacterCount
        }
        let onCount = reveal()
        check(frames > 0 && publications > 0, "enabled display probes receive actual reveal/publication callbacks")
        let beforeFrames = frames, beforePublications = publications
        DevelopmentDiagnostics.setEnabled(false, for: .streaming)
        let offCount = reveal()
        check(offCount == onCount && offCount == 300 && frames == beforeFrames && publications == beforePublications,
              "disabled display probes stop callbacks while complete natural revealing continues")

        checks += DiagnosticNetworkProbeRegression.run()
        DevelopmentDiagnostics.disableAll()
        DevelopmentDiagnostics.setEnabled(true, for: .sessionSwitch)
        let oldSession = UUID()
        SessionSwitchDiagnostics.selected(sessionID: oldSession, previous: nil, messages: 1)
        let stale = SessionSwitchDiagnostics.stamp(oldSession)
        await SessionSwitchDiagnostics.flush()
        DevelopmentDiagnostics.setEnabled(false, for: .sessionSwitch)
        let nextSession = UUID()
        SessionSwitchDiagnostics.selected(sessionID: nextSession, previous: oldSession, messages: 1)
        check(SessionSwitchDiagnostics.stamp(nextSession) == nil, "switch capture stops when disabled in settings")
        DevelopmentDiagnostics.setEnabled(true, for: .sessionSwitch)
        SessionSwitchDiagnostics.selected(sessionID: nextSession, previous: oldSession, messages: 1)
        SessionSwitchDiagnostics.end(.rowMeasure, stale)
        SessionSwitchDiagnostics.visible(sessionID: nextSession)
        await SessionSwitchDiagnostics.flush()
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let records = ((try? FileManager.default.contentsOfDirectory(at: SessionSwitchDiagnostics.directory,
            includingPropertiesForKeys: nil)) ?? []).compactMap { url -> SessionSwitchDiagnostics.Record? in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return try? decoder.decode(SessionSwitchDiagnostics.Record.self, from: data)
            }
        let record = records.last { $0.sessionID == nextSession }
        check(record?.visibleAfterMS != nil && record?.metrics.values.allSatisfy { $0["rowMeasure"] == nil } == true,
              "off/on switch capture cannot credit an old span to the next session")
        DevelopmentDiagnostics.disableAll()

        if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
            let page = UIHostingController(rootView: NavigationStack { DiagnosticSettingsPage() })
            let preview = UIWindow(windowScene: scene)
            preview.rootViewController = page; window = preview; preview.makeKeyAndVisible()
        }

        let failed = checks.filter { $0["passed"] as? Bool != true }.count
        let output: [String: Any] = ["passed": checks.count - failed, "failed": failed,
            "checks": checks, "processID": ProcessInfo.processInfo.processIdentifier,
            "method": "Persisted settings, live off/on, bounded lazy recording, real ChatView with all probes off, text/cache/reveal and Gemini metadata isolation."]
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        try! JSONSerialization.data(withJSONObject: output, options: [.prettyPrinted, .sortedKeys])
            .write(to: documents.appendingPathComponent("diagnostic-switch-results.json"))
    }
}
