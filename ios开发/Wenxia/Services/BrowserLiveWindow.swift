// 浏览器小窗的状态（第 207 条第二轮从 WebBrowserTool.swift 原样搬来）。

import Foundation
import UIKit
import WebKit

// MARK: - 浏览器小窗的状态

/// 浏览器小窗（第 52 条，10-21 用户："类似于 codex 那样的 在屏幕上有个小的缩略图 可以展示 ai 操作的网页 自己也能点开 能最大/最小化
/// 点击叉号就提示会关掉 当前任务会停下"）：模型一用浏览器，聊天上面浮一个能拖的小窗，显示那个网页的画面（每做一步更新一次截图，
/// 不一直刷）和模型正在做什么；点小窗全屏（就是接手界面，能看、能点、能换网址，右上角"缩小"回来）；能缩成屏幕边上的小圆点；
/// 点 × 先问"会停下这次回答"；回答结束自动缩成小圆点（第 274 条改成 1 分钟没人动再收进标题栏的地球），点开还能看最后那一页；换对话只显示那个对话自己的。
/// 单独一个可观察对象：只有小窗自己订阅它，消息列表里的行不跟着每次截图重画。画面在 Views/ChatView.swift → BrowserFloatingWindow。
@MainActor
final class BrowserLiveWindow: ObservableObject {
    static let shared = BrowserLiveWindow()

    enum Mode: Equatable {
        case thumbnail
        case dot
    }

    struct State: Equatable {
        var sessionID: UUID
        var mode: Mode
        /// 最近一步做完时的页面画面（小图）；页面拆掉后仍留着给用户看最后那一页。
        var snapshot: UIImage?
        /// 模型正在做什么（工具调用的 user_message）。
        var stepText: String
        var isWorking: Bool
        var url: String
        /// 页面还在不在（10 分钟没用、内存紧张会拆掉；拆了点小窗就只能看截图）。
        var hasPage: Bool
        /// 画面是哪个网页（p2）、哪个沙箱（互联网 / 局域网）、这个对话开着几个网页（10-22 下午用户定：小窗标"互联网 / 局域网"）。
        var pageLabel = ""
        var sandboxTitle = ""
        var pageCount = 0
        /// 给用户的一句话，比如"这个地址要在局域网沙箱开"；下一步开始时清掉。
        var notice = ""
        /// 这次回答还没结束（第一步浏览器调用起，到回答结束）：全屏看着时只在这期间标出 AI 正在用的网页（第 84 条）。
        var answerRunning = true
    }

    @Published private(set) var state: State? {
        didSet {
            if oldValue?.sessionID != state?.sessionID || oldValue?.answerRunning != state?.answerRunning {
                WebBrowserTool.shared.updateAIMarker()
            }
            restartIdleCountdown()
        }
    }

    /// 第 274 条（11-28 用户："先不要着急收回去 1min内ai和人不动自己丝滑收回上方然后变成一个浏览器的按钮在哪呆着
    /// 现有的按钮不用改 你做个动画就行"）：回答结束不再马上缩；小窗开着时 AI 和人都 1 分钟没动它，才自己收进标题栏的地球
    /// （动画在 `BrowserFloatingWindow`）。小窗有任何变化（AI 走一步、换截图、开 / 收、关全屏后换图）和用户拖它都算动了，从头计时；
    /// 网页还在加载、用户正全屏看着时到点也不收，接着再等。回归里会把时长改短。
    static var idleCollapseDelay: Duration = .seconds(60)
    private var idleTask: Task<Void, Never>?

    /// 标题栏地球按钮在屏幕上的位置（`BrowserHeaderButton` 量好写进来），小窗朝它收、从它长出来。只给动画用，不发通知。
    var globeFrame: CGRect = .zero

    /// 用户动了小窗（拖它）：从头计时。
    func noteUserActivity() {
        restartIdleCountdown()
    }

    private func restartIdleCountdown() {
        idleTask?.cancel()
        idleTask = nil
        guard let state, state.mode == .thumbnail else { return }
        let delay = Self.idleCollapseDelay
        idleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.collapseAfterIdle()
        }
    }

    private func collapseAfterIdle() {
        guard var current = state, current.mode == .thumbnail else { return }
        if current.isWorking || WebBrowserTool.shared.takeoverController != nil {
            restartIdleCountdown()
            return
        }
        current.mode = .dot
        state = current
    }

    /// 模型开始一步浏览器调用：没有小窗就开一个（缩略图），有就只换文字。
    func beginStep(sessionID: UUID, text: String) {
        if var current = state, current.sessionID == sessionID {
            current.stepText = text
            current.isWorking = true
            current.hasPage = true
            current.notice = ""
            current.answerRunning = true
            state = current
        } else {
            state = State(sessionID: sessionID, mode: .thumbnail, snapshot: nil, stepText: text, isWorking: true, url: "", hasPage: true)
        }
    }

    /// 一步做完：换截图和网址，记下是哪个网页、哪个沙箱。
    func endStep(sessionID: UUID, snapshot: UIImage?, url: String, pageLabel: String = "", sandboxTitle: String = "", pageCount: Int = 0, notice: String = "") {
        guard var current = state, current.sessionID == sessionID else { return }
        current.isWorking = false
        if let snapshot { current.snapshot = snapshot }
        current.url = url
        current.hasPage = true
        if !pageLabel.isEmpty { current.pageLabel = pageLabel }
        if !sandboxTitle.isEmpty { current.sandboxTitle = sandboxTitle }
        if pageCount > 0 { current.pageCount = pageCount }
        current.notice = notice
        state = current
    }

    func pageGone(sessionID: UUID) {
        guard var current = state, current.sessionID == sessionID else { return }
        current.hasPage = false
        current.isWorking = false
        state = current
    }

    /// 第 149 条：用户点标题栏的地球、这个对话却没有小窗（App 重开过、别的对话后来用了浏览器）：挂回一个，不在回答中。
    /// 网页没了就只记最后那一页的地址，点画面重新打开。
    func restore(sessionID: UUID, url: String, hasPage: Bool) {
        state = State(sessionID: sessionID, mode: .thumbnail, snapshot: nil,
                      stepText: hasPage || url.isEmpty ? "" : "点画面重新打开这一页",
                      isWorking: false, url: url, hasPage: hasPage, answerRunning: false)
    }

    /// 第 149 条：用户点了画面、正按最后那一页的地址重新打开。
    func reopening(sessionID: UUID) {
        guard var current = state, current.sessionID == sessionID else { return }
        current.hasPage = true
        current.isWorking = true
        current.stepText = "正在重新打开这一页"
        state = current
    }

    /// 回答结束：原来马上缩成小圆点；第 274 条起不缩，开着的小窗 1 分钟没人动再自己收（`restartIdleCountdown`）。
    func answerDidFinish(sessionID: UUID) {
        guard var current = state, current.sessionID == sessionID else { return }
        current.isWorking = false
        current.answerRunning = false
        state = current
    }

    func setMode(_ mode: Mode) {
        guard var current = state else { return }
        current.mode = mode
        state = current
    }

    /// 接手卡片出来了：这个对话的小窗缩成小圆点，别挡着卡片。
    func shrinkForTakeover(sessionID: UUID) {
        guard var current = state, current.sessionID == sessionID, current.mode != .dot else { return }
        current.mode = .dot
        state = current
    }

    func close(sessionID: UUID? = nil) {
        if let sessionID, state?.sessionID != sessionID { return }
        state = nil
    }
}
