// Appended only to the isolated simulator app. Exercises real ChatView switches
// and reads the same bounded JSON records that are collected from the phone.
@MainActor
enum SessionSwitchProbeRegression {
    static var window: UIWindow?

    static func run() async {
        let mode = ProcessInfo.processInfo.environment["WENXIA_SESSION_SWITCH_PROBE_TEST"] ?? "disabled"
        let started = Date()
        var checks: [[String: Any]] = []
        func check(_ value: Bool, _ name: String) { checks.append(["name": name, "passed": value]) }
        let directory = SessionSwitchDiagnostics.directory
        let previousFiles = Set((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
        func records() -> [SessionSwitchDiagnostics.Record] {
            let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
            return ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
                .compactMap { url in
                    guard let data = try? Data(contentsOf: url),
                          let value = try? decoder.decode(SessionSwitchDiagnostics.Record.self, from: data),
                          value.processID == ProcessInfo.processInfo.processIdentifier else { return nil }
                    return value
                }.sorted { $0.sequence < $1.sequence }
        }
        func count(_ record: SessionSwitchDiagnostics.Record?, _ metric: String) -> Int {
            record?.metrics.values.reduce(0) { $0 + ($1[metric]?.count ?? 0) } ?? 0
        }
        func settled() async {
            try? await Task.sleep(for: .milliseconds(2200))
            await SessionSwitchDiagnostics.flush()
        }
        check(SessionSwitchDiagnostics.enabled == (mode == "enabled"), "probe honors explicit launch opt-in")
        let empty = ChatSession(title: "probe-empty", messages: [])
        let a = ChatSession(title: "probe-private-title", messages: [
            ChatMessage(role: .user, text: "probe-private-user-text"),
            ChatMessage(role: .assistant, text: "## 稳定内容\n\nprobe-private-answer-text **粗体**。\n\n$$\\frac{x^2+1}{2}$$\n\n```swift\nlet x = 1\n```\n\n末尾段落。")
        ])
        let b = ChatSession(title: "probe-b", messages: [ChatMessage(role: .assistant, text: "另一个短对话。")])
        let store = ChatStore(regressionSessions: [empty, a, b])
        SessionLoadingRegression.events = []
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
        let host = UIHostingController(rootView: ChatView(store: store).preferredColorScheme(.light))
        let testWindow = UIWindow(windowScene: scene)
        testWindow.rootViewController = host; window = testWindow; testWindow.makeKeyAndVisible()
        check(await SessionLoadingRegression.waitVisible(empty.id, after: 0), "empty startup remains visible")
        var mark = SessionLoadingRegression.events.count
        store.selectSession(a)
        check(await SessionLoadingRegression.waitVisible(a.id, after: mark), "cold rich conversation becomes visible")
        await settled()
        let cold = records().last { $0.sessionID == a.id }
        mark = SessionLoadingRegression.events.count
        store.selectSession(b)
        check(await SessionLoadingRegression.waitVisible(b.id, after: mark), "second conversation becomes visible")
        // 第 41 条以后 A 留在后面，切回来直接换过去，没有准备可记。这里记的是重新加载那条路（缓存是热的）：
        // 先用内存警告把 A 挤掉，和被挤掉的对话切回来一样。
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: UIApplication.shared)
        try? await Task.sleep(for: .milliseconds(200))
        mark = SessionLoadingRegression.events.count
        store.selectSession(a)
        check(await SessionLoadingRegression.waitVisible(a.id, after: mark), "cached conversation becomes visible again")
        await settled()
        let warm = records().last { $0.sessionID == a.id }
        if mode == "enabled" {
            check(cold?.outcome == "settledWindow" && warm?.outcome == "settledWindow", "visible and settled checkpoints persist")
            check(count(cold, "rowHeightMiss") == a.messages.count && count(cold, "rowMeasure") == a.messages.count,
                  "fresh conversation records actual row cache misses and measurements")
            check(count(warm, "rowHeightHit") == a.messages.count && count(warm, "rowMeasure") == 0,
                  "warm return records row cache hits without cold row measurement")
            check(count(warm, "documentHit") > 0 && count(warm, "blockPreparationVisit") > 0,
                  "document cache reuse and remaining block preparation are both observable")
            check(count(warm, "listCreated") > 0 && count(warm, "blockPlace") > 0 && count(warm, "apply") > 0,
                  "real warm mounting and placement enter the collector")
            check(warm?.metrics["mounting"]?["mountWait"]?.count == 1,
                  "mount wait has its own phase rather than being counted as CPU time")
            check(warm?.visibleAfterMS != nil && (warm?.viewportWidth ?? 0) > 0,
                  "records contain switch timing and the actual viewport width")
            // A cancelled async span must not leak into A when B is immediately replaced.
            store.selectSession(b)
            let stale = SessionSwitchDiagnostics.stamp(b.id)
            mark = SessionLoadingRegression.events.count
            store.selectSession(a)
            SessionSwitchDiagnostics.end(.rowMeasure, stale)
            // The final selection may keep the already-visible A before SwiftUI
            // processes B; either way the stale B span must be absent from A.
            try? await Task.sleep(for: .milliseconds(100))
            SessionSwitchDiagnostics.visible(sessionID: a.id)
            await settled()
            let afterRapid = records().last { $0.sessionID == a.id }
            check(count(afterRapid, "rowMeasure") == 0, "superseded async spans cannot be credited to the new switch")
            check(records().last { $0.sessionID == b.id }?.outcome == "superseded",
                  "rapid switching preserves a distinct cancelled destination record")
            let encoder = JSONEncoder()
            let text = String(data: (try? encoder.encode(records())) ?? Data(), encoding: .utf8) ?? ""
            check(!text.contains("probe-private-title") && !text.contains("probe-private-user-text")
                    && !text.contains("probe-private-answer-text"), "diagnostic files contain no titles or message text")
            check(records().allSatisfy { value in value.metrics.values.allSatisfy { phase in
                phase.values.allSatisfy { $0.totalMS.isFinite && $0.maxMS.isFinite && $0.totalMS >= $0.maxMS && $0.maxMS >= 0 }
            } }, "timings are finite, nonnegative and internally consistent")
        } else {
            let afterFiles = Set((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
            check(afterFiles == previousFiles, "disabled probe creates no diagnostic files during real switches")
            check(SessionSwitchDiagnostics.stamp(a.id) == nil, "disabled layout timing returns immediately")
        }
        testWindow.isHidden = true; window = nil
        let failed = checks.filter { $0["passed"] as? Bool == false }.count
        let output: [String: Any] = ["passed": checks.count - failed, "failed": failed, "checks": checks,
            "mode": mode, "startedAt": started.timeIntervalSince1970,
            "method": "Production ChatView A-B-A in isolated simulator; verifies probe paths and records, not phone performance."]
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        try! JSONSerialization.data(withJSONObject: output, options: [.prettyPrinted, .sortedKeys])
            .write(to: documents.appendingPathComponent("session-switch-probe-results.json"))
    }
}
