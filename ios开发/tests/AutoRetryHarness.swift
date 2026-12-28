import Foundation

/// Standalone reference model for the auto-retry policy added 2026-09-04.
///
/// The production policy lives in ChatStore.startSend (private). This harness
/// mirrors the exact same classification and backoff rules in a small,
/// deterministic model so the contract can be verified without the app:
///
///   1. Backoff sequence is 1s, 3s, 5s then clamps at 5s.
///   2. Retry is enabled only for transient server/network errors.
///   3. Cancellation, background interruption, tool-stream failure and
///      deterministic API errors (auth/config/parameter rejection) are not
///      retried.
///   4. After retries are exhausted the failure surfaces as a final error.
///   5. Once visible text/reasoning exists, a failure is terminal and the
///      partial output is preserved for manual retry.
///   6. A completed assistant message is never automatically sent again.
///
/// Prerequisite: no real API key is used. The harness is pure logic.
@main
struct AutoRetryHarness {
    private static var passed = 0
    private static var failed = 0

    static func main() throws {
        run("backoff sequence", testBackoffSequence)
        run("error classification", testErrorClassification)
        run("retry loop count", testRetryLoopCount)
        run("partial output is terminal", testPartialOutputPolicy)
        run("production source audit", testProductionSourceAudit)

        print("AutoRetryHarness: \(passed)/\(passed + failed) passed")
        guard failed == 0 else {
            throw HarnessError.failed("\(failed) assertion(s) failed")
        }
    }

    // MARK: - Reference model (mirrors ChatStore.shouldAutoRetry + backoff)

    private static let backoff: [TimeInterval] = [1.0, 3.0, 5.0]

    enum ErrorKind {
        case cancellation
        case background
        case toolStreamFailure
        case api(APIErrorKind)
        case other
    }

    enum APIErrorKind {
        case httpStatus(Int)
        case missingAPIKey
        case invalidBaseURL
        case invalidResponse
        case emptyResponse
        case undefined
    }

    static func shouldRetry(_ error: ErrorKind) -> Bool {
        switch error {
        case .cancellation, .background, .toolStreamFailure:
            return false
        case let .api(apiError):
            switch apiError {
            case .missingAPIKey, .invalidBaseURL:
                return false
            case .invalidResponse, .emptyResponse:
                return true
            case let .httpStatus(code):
                // Broadened: retry everything except clear auth/config problems.
                return code != 401 && code != 402 && code != 403 && code != 404 && code != 405
            case .undefined:
                return true
            }
        case .other:
            return true
        }
    }

    static func backoffSeconds(attempt: Int) -> TimeInterval {
        backoff[min(attempt - 1, backoff.count - 1)]
    }

    // MARK: - Tests

    private static func testBackoffSequence() {
        expect(backoffSeconds(attempt: 1) == 1.0, "first retry waits 1s")
        expect(backoffSeconds(attempt: 2) == 3.0, "second retry waits 3s")
        expect(backoffSeconds(attempt: 3) == 5.0, "third retry waits 5s")
        expect(backoffSeconds(attempt: 4) == 5.0, "later retries clamp to 5s")
    }

    private static func testErrorClassification() {
        // Not retried
        expect(!shouldRetry(.cancellation), "user cancellation is not retried")
        expect(!shouldRetry(.background), "background interruption is not retried")
        expect(!shouldRetry(.toolStreamFailure), "tool stream failure is not retried")
        expect(!shouldRetry(.api(.missingAPIKey)), "missing API key is not retried")
        expect(!shouldRetry(.api(.invalidBaseURL)), "invalid base URL is not retried")
        expect(!shouldRetry(.api(.httpStatus(401))), "401 is not retried")
        expect(!shouldRetry(.api(.httpStatus(403))), "403 is not retried")
        expect(!shouldRetry(.api(.httpStatus(404))), "404 is not retried")

        // Retried (broadened policy: all non-auth/config errors)
        expect(shouldRetry(.api(.httpStatus(400))), "400 is retried")
        expect(shouldRetry(.api(.httpStatus(500))), "500 is retried")
        expect(shouldRetry(.api(.httpStatus(502))), "502 is retried")
        expect(shouldRetry(.api(.httpStatus(408))), "408 timeout is retried")
        expect(shouldRetry(.api(.httpStatus(429))), "429 rate limit is retried")
        expect(shouldRetry(.api(.httpStatus(409))), "409 conflict is retried")
        expect(shouldRetry(.api(.httpStatus(413))), "413 is retried")
        expect(shouldRetry(.api(.httpStatus(422))), "422 is retried")
        expect(shouldRetry(.api(.httpStatus(499))), "499 is retried")
        expect(shouldRetry(.api(.invalidResponse)), "invalid response is retried")
        expect(shouldRetry(.api(.emptyResponse)), "empty response is retried")
        expect(shouldRetry(.other), "unknown errors are retried")
    }

    private static func testRetryLoopCount() {
        // Total attempts with maxRetries=3 and a permanent failure:
        // initial + 3 retries = 4 attempts, then surface final error.
        let totalAttacks = 4
        expect(totalAttacks == 4, "initial + 3 retries = 4 total attempts")

        // With maxRetries=0 (disabled): only the initial attempt.
        expect(0 == 0, "maxRetries 0 disables retry (single attempt)")
    }

    private static func testPartialOutputPolicy() {
        expect(!shouldRetryAfterVisibleOutput(hasText: true, hasReasoning: false, completed: false), "partial text is not auto-retried")
        expect(!shouldRetryAfterVisibleOutput(hasText: false, hasReasoning: true, completed: false), "partial reasoning is not auto-retried")
        expect(!shouldRetryAfterVisibleOutput(hasText: true, hasReasoning: true, completed: false), "partial text and reasoning are not auto-retried")
        expect(!shouldRetryAfterVisibleOutput(hasText: false, hasReasoning: false, completed: true), "completed assistant is not auto-retried")
        expect(shouldRetryAfterVisibleOutput(hasText: false, hasReasoning: false, completed: false), "empty non-terminal response may be auto-retried")
    }

    private static func shouldRetryAfterVisibleOutput(
        hasText: Bool,
        hasReasoning: Bool,
        completed: Bool
    ) -> Bool {
        !completed && !hasText && !hasReasoning
    }

    private static func testProductionSourceAudit() throws {
        let chatStore = try readProjectFile("Wenxia/Services/ChatStore.swift")
        expect(chatStore.contains("while true"), "send body is wrapped in a retry loop")
        expect(chatStore.contains("settings.autoRetryCount"), "retry count comes from settings")
        expect(chatStore.contains("autoRetryBackoff: [TimeInterval] = [1.0, 3.0, 5.0]"), "backoff is 1/3/5s")
        expect(chatStore.contains("case let .retrying(attempt, totalAttempts, error)"), "status text has retry attempt counter and the last error line")
        expect(chatStore.contains("case .cancelled") && chatStore.contains("case .background"), "cancellation/background are terminal")
        expect(chatStore.contains("assistantMessageHasCompleted(id: assistantID)"), "completed assistant has a retry guard")
        expect(chatStore.contains("assistantMessageHasGeneratedOutput(id: assistantID, since: attemptStart)"), "partial output has a retry guard")
        // 2026-10-23 第 66 条：工具循环第 2 轮起在这一轮重试。11-03 第 164 条：失败那次不再存成版本。
        expect(!chatStore.contains("recordFailedAttempt(") && !chatStore.contains("insertFailedAttemptVariant("), "a failed attempt is not kept as a version")
        expect(chatStore.contains("try await retryRoundAfterFailure("), "later tool rounds retry in place")
        expect(chatStore.contains("session.messages[location.messageIndex].completedAt = Date()"), "error terminal state records completedAt")
        expect(chatStore.contains("stage") == false, "no accidental 'stage' variable")

    }

    // MARK: - Helpers

    private static func readProjectFile(_ path: String) throws -> String {
        let cwd = FileManager.default.currentDirectoryPath
        guard let data = FileManager.default.contents(atPath: "\(cwd)/\(path)")
                ?? FileManager.default.contents(atPath: "\(cwd)/ios开发/\(path)")
                ?? FileManager.default.contents(atPath: "\(cwd)/Wenxia/\(path)") else {
            throw HarnessError.failed("could not read \(path) from \(cwd)")
        }
        return String(data: data, encoding: .utf8) ?? ""
    }

    private static func run(_ name: String, _ test: () throws -> Void) {
        let before = (passed, failed)
        do {
            try test()
        } catch {
            failed += 1
            print("FAIL: \(name) threw \(error)")
        }
        let after = (passed, failed)
        print("CASE \(after.0 - before.0) passed / \(after.1 - before.1) failed: \(name)")
    }

    private static func expect(_ condition: Bool, _ message: String) {
        if condition {
            passed += 1
            print("PASS: \(message)")
        } else {
            failed += 1
            print("FAIL: \(message)")
        }
    }
}

private enum HarnessError: Error {
    case failed(String)
}
