// 停止、中断、切到后台时的处理（第 207 条第二轮从 ChatStore.swift 原样搬来）。

import Foundation
import ImageIO
import OSLog
import UIKit
import UniformTypeIdentifiers

extension ChatStore {
    // MARK: - Cancellation and interruption handling

    /// `assistantIndex`：第 66 条在某一轮切版本时直接给目标版本，不按前后挪。
    func selectMessageVariant(id: UUID, offset: Int, assistantIndex: Int? = nil) {
        guard !isUpdatingMemory,
              let location = messageLocation(id: id) else {
            return
        }
        guard !isSendingOrCompacting(sessionID: sessions[location.sessionIndex].id) else {
            return
        }

        var session = sessions[location.sessionIndex]
        let continuationStart = location.messageIndex + 1
        let continuationMessages = Array(session.messages[continuationStart...])
        let selectedContinuation: [ChatMessage]?
        switch session.messages[location.messageIndex].role {
        case .assistant:
            if let assistantIndex {
                selectedContinuation = session.messages[location.messageIndex].selectAssistantVariant(
                    at: assistantIndex,
                    archiving: continuationMessages
                )
            } else {
                selectedContinuation = session.messages[location.messageIndex].selectAssistantVariant(
                    offset: offset,
                    archiving: continuationMessages
                )
            }
        case .user:
            selectedContinuation = session.messages[location.messageIndex].selectUserVariant(
                offset: offset,
                archiving: continuationMessages
            )
        case .system:
            selectedContinuation = nil
        }
        guard let selectedContinuation else {
            return
        }
        session.messages.replaceSubrange(
            continuationStart..<session.messages.endIndex,
            with: selectedContinuation
        )
        session.previousResponseID = nil
        touchSession(&session)
        sessions[location.sessionIndex] = session
        persistChangedSession(id: session.id)   // 第 342 条：切回答版本只动这一个对话
    }

    func shouldRetryWithoutStreaming(after error: Error) -> Bool {
        if isCancellation(error) || isLikelyBackgroundInterruption(error) {
            return false
        }
        // 具体哪些错能改不流式重发，和压缩共用一份（`APIError.allowsNonStreamingRetry`）。
        return (error as? APIError)?.allowsNonStreamingRetry ?? false
    }

    func toolStreamFallbackReason(_ error: Error) -> String {
        if let apiError = error as? APIError {
            switch apiError {
            case .emptyResponse:
                return "empty_stream"
            case .invalidResponse:
                return "invalid_stream_response"
            case let .httpStatus(code, _):
                return "http_\(code)"
            case let .providerError(error):
                return "provider_\(error.category.rawValue)"
            case .missingAPIKey, .invalidBaseURL, .cancelled, .unsupportedFeature:
                return "not_retryable"
            }
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            return "url_error_\(nsError.code)"
        }
        return "stream_transport_error"
    }

    func checkSendCancellation(_ sendID: UUID) throws {
        if Task.isCancelled || !activeSendIDs.values.contains(sendID) {
            throw APIError.cancelled
        }
    }

    /// 第 179 条（11-12 用户："我没有切换到后台 竟然也报错了 就告诉我 切换到后台 导致任务中断"）：
    /// 以前"不活跃"或刚不活跃 10 秒内就算，下拉一下通知中心时碰上超时也写成"切到后台"；现在只认真进过后台。
    func isLikelyBackgroundInterruption(_ error: Error) -> Bool {
        guard appIsInBackground || lastInBackgroundAt.map({ Date().timeIntervalSince($0) < 10 }) == true else {
            return false
        }

        if isCancellation(error) {
            return true
        }

        let nsError = error as NSError
        guard nsError.domain == NSURLErrorDomain else {
            return false
        }

        switch URLError.Code(rawValue: nsError.code) {
        case .cancelled, .networkConnectionLost, .notConnectedToInternet, .timedOut:
            return true
        default:
            return false
        }
    }

    func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError {
            return true
        }
        if let apiError = error as? APIError {
            switch apiError {
            case .cancelled:
                return true
            case .missingAPIKey, .invalidBaseURL, .invalidResponse, .httpStatus, .providerError, .emptyResponse, .unsupportedFeature:
                return false
            }
        }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == URLError.cancelled.rawValue
    }

    /// 第 138 条：两个提醒和屏幕不锁（11-11 第 173 条拿掉了定位保活），要用时现读设置（回归副本的商店也接上）。
    func connectAnswerBackgroundRun() {
        AnswerBackgroundRun.shared.preferences = { [weak self] in
            guard let settings = self?.settings else { return AnswerBackgroundRun.Preferences() }
            return AnswerBackgroundRun.Preferences(
                stepSound: settings.stepDoneSound, finishAlert: settings.finishAlert, keepScreenAwake: settings.keepScreenAwake
            )
        }
    }

    func beginSendBackgroundTask(for sessionID: UUID, sendID: UUID) {
        guard sendBackgroundTasks[sessionID] == nil,
              activeSendIDs[sessionID] == sendID else {
            return
        }

        // 第 138 条：记下这个对话在写（提醒、常亮用）。
        AnswerBackgroundRun.shared.begin(sessionID: sessionID)

        let identifier = UIApplication.shared.beginBackgroundTask(
            withName: "Wenxia Send \(sessionID.uuidString)"
        ) { [weak self] in
            Task { @MainActor in
                guard let self,
                      self.activeSendIDs[sessionID] == sendID else {
                    return
                }
                // 第 138 条：30 秒到点停回答，写完提醒里说是被系统停的。
                // 第 180 条：开发版定位保活正护着就不停（商店版 covers 永远 false）。
                // （11-11 第 173 条加的 OpenAI 后台模式 11-12 第 179 条去掉了：很多中转站不认。）
                if !AnswerBackgroundRun.shared.covers(sessionID) {
                    AnswerBackgroundRun.shared.markCutOff(sessionID, title: self.sessions.first { $0.id == sessionID }?.title ?? "")
                    self.sendTasks[sessionID]?.cancel()
                }
                self.endSendBackgroundTask(for: sessionID, sendID: sendID)
            }
        }
        guard identifier != .invalid else {
            return
        }
        sendBackgroundTasks[sessionID] = SendBackgroundTask(
            sendID: sendID,
            identifier: identifier
        )
    }

    func endSendBackgroundTask(for sessionID: UUID, sendID: UUID) {
        guard let backgroundTask = sendBackgroundTasks[sessionID],
              backgroundTask.sendID == sendID else {
            return
        }

        sendBackgroundTasks.removeValue(forKey: sessionID)
        UIApplication.shared.endBackgroundTask(backgroundTask.identifier)
    }

    func messageLocation(id: UUID) -> (sessionIndex: Int, messageIndex: Int)? {
        for sessionIndex in sessions.indices {
            if let messageIndex = sessions[sessionIndex].messages.firstIndex(where: { $0.id == id }) {
                return (sessionIndex, messageIndex)
            }
        }
        return nil
    }

}
