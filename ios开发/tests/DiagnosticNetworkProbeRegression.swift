// Appended only to the isolated GeminiAPIClient.swift; no network requests.
@MainActor
enum DiagnosticNetworkProbeRegression {
    static func run() -> [[String: Any]] {
        var checks: [[String: Any]] = []
        func check(_ value: Bool, _ name: String) { checks.append(["passed": value, "name": name]) }
        let data = Data(#"{"candidates":[{"content":{"parts":[{"text":"diagnostic fixture"}]},"finishReason":"STOP"}]}"#.utf8)
        let response = try! JSONDecoder().decode(GeminiResponse.self, from: data)
        let collector = GeminiStreamDiagnostics()
        DevelopmentDiagnostics.setEnabled(false, for: .network)
        collector.recordFrame(eventName: "message", data: data)
        collector.recordDecoded(response); collector.recordDecodeFailure()
        check(collector.snapshot.totalFrames == 0 && collector.snapshot.decodedFrames == 0
            && collector.snapshot.failedFrames == 0, "network probe off skips all collector mutations")
        DevelopmentDiagnostics.setEnabled(true, for: .network)
        collector.recordFrame(eventName: "message", data: data)
        collector.recordDecoded(response); collector.recordDecodeFailure()
        check(collector.snapshot.totalFrames == 1 && collector.snapshot.decodedFrames == 1
            && collector.snapshot.failedFrames == 1, "network probe can be enabled during a request")
        check(collector.snapshot.topLevelKeys == "candidates" && collector.snapshot.partTypes == "text",
              "network metadata is observable without recording response text")
        DevelopmentDiagnostics.setEnabled(false, for: .network)
        collector.recordFrame(eventName: "later", data: data)
        collector.recordDecoded(response); collector.recordDecodeFailure()
        check(collector.snapshot.totalFrames == 1 && collector.snapshot.failedFrames == 1,
              "network probe stops recording immediately after disable")
        check(response.text == "diagnostic fixture", "response decoding is independent of the diagnostic switch")
        return checks
    }
}
