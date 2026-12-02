// Appended only to the isolated copy of ChatScrollSupport.swift.
extension ChatScrollController {
    @MainActor func regressionAnchorVisible(_ id: UUID) -> Bool {
        guard let scrollView, let view = anchorViews[id]?.view, view.window != nil else { return false }
        let rect = view.convert(view.bounds, to: scrollView)
        return rect.height > 0 && rect.intersects(scrollView.bounds)
    }
}

@MainActor
enum ScrollStabilityRegression {
    private final class ControlledScroll: UIScrollView {
        var testTracking = false
        var testDragging = false
        var testDecelerating = false
        var offsetWrites = 0
        override var isTracking: Bool { testTracking }
        override var isDragging: Bool { testDragging }
        override var isDecelerating: Bool { testDecelerating }
        override func setContentOffset(_ contentOffset: CGPoint, animated: Bool) {
            offsetWrites += 1
            super.setContentOffset(contentOffset, animated: animated)
        }
    }

    static func run() async -> [[String: Any]] {
        var checks: [[String: Any]] = []
        func check(_ value: Bool, _ name: String) { checks.append(["name": name, "passed": value]) }
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return [] }
        let window = UIWindow(windowScene: scene)
        let root = UIViewController()
        window.rootViewController = root
        window.makeKeyAndVisible()
        let scroll = ControlledScroll(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        scroll.contentInsetAdjustmentBehavior = .never
        root.view.addSubview(scroll)
        scroll.contentSize = CGSize(width: 390, height: 3000)
        scroll.contentOffset.y = 900
        let controller = ChatScrollController()
        let owner = UUID()
        controller.attach(scroll, ownerID: owner)
        controller.suspendAutomaticFollowing()
        scroll.testDecelerating = true
        controller.scrollToBottomFromButton()
        check(abs(scroll.contentOffset.y - 2400) < 0.5, "explicit button can interrupt inertia and reach the bottom")
        check(!controller.isAutomaticFollowingSuspended, "explicit button resumes following only after accepting the action")
        check(!controller.scrollToBottom(animated: false), "automatic correction cannot interrupt the explicit button animation")
        try? await Task.sleep(nanoseconds: 250_000_000)

        scroll.testDecelerating = false
        scroll.contentOffset.y = 700
        controller.suspendAutomaticFollowing()
        scroll.testTracking = true
        scroll.testDragging = true
        controller.beginDirectInteraction()
        controller.scrollToBottomFromButton()
        check(abs(scroll.contentOffset.y - 700) < 0.5 && controller.isAutomaticFollowingSuspended,
              "button pressed during a held gesture preserves position and suspension")
        scroll.testTracking = false
        scroll.testDragging = false
        controller.endDirectInteraction()
        controller.retryExplicitScrollIfNeeded()
        check(abs(scroll.contentOffset.y - 2400) < 0.5, "retained button intent executes when the finger releases")
        try? await Task.sleep(nanoseconds: 250_000_000)

        controller.suspendAutomaticFollowing()
        scroll.contentOffset.y = 1000
        let anchorID = UUID()
        let marker = UIView(frame: CGRect(x: 0, y: 1020, width: 390, height: 100))
        scroll.addSubview(marker)
        controller.registerAnchor(anchorID, view: marker)
        controller.preserveReadingPosition()
        marker.frame.origin.y += 180
        scroll.contentSize.height += 180
        controller.preserveReadingPosition()
        check(abs(scroll.contentOffset.y - 1180) < 0.5, "idle reading anchor compensates content growth above the visible block")
        controller.preserveReadingPosition()
        check(abs(scroll.contentOffset.y - 1180) < 0.5, "unchanged layout does not repeatedly adjust the offset")
        marker.frame.origin.y -= 80
        scroll.contentSize.height -= 80
        controller.preserveReadingPosition()
        check(abs(scroll.contentOffset.y - 1100) < 0.5, "idle reading anchor compensates content shrink above the visible block")

        scroll.testDecelerating = true
        scroll.contentOffset.y += 60
        marker.frame.origin.y += 50
        controller.preserveReadingPosition()
        check(abs(scroll.contentOffset.y - 1160) < 0.5, "reading anchor never overrides an active inertial trajectory")
        scroll.testDecelerating = false
        controller.preserveReadingPosition()
        check(abs(scroll.contentOffset.y - 1160) < 0.5, "release does not replay an accumulated layout correction")
        marker.frame.origin.y += 60
        scroll.frame.size.height = 550
        controller.preserveReadingPosition()
        check(abs(scroll.contentOffset.y - 1160) < 0.5, "viewport resize resets the reading baseline")
        controller.unregisterAnchor(anchorID, view: marker)
        marker.removeFromSuperview()
        controller.preserveReadingPosition()
        check(abs(scroll.contentOffset.y - 1160) < 0.5, "removed anchor cannot move a different message")

        var rootPublications = 0
        var buttonPublications = 0
        let rootSubscription = controller.objectWillChange.sink { rootPublications += 1 }
        let buttonSubscription = controller.buttonState.objectWillChange.sink { buttonPublications += 1 }
        for distance in 100...200 { controller.updateDistanceFromBottom(CGFloat(distance)) }
        check(rootPublications == 0 && buttonPublications == 1,
              "precise scroll metrics only publish a button threshold transition")
        withExtendedLifetime((rootSubscription, buttonSubscription)) {}

        scroll.frame.size.height = 600
        scroll.contentSize.height = 3000
        controller.suspendAutomaticFollowing()
        let coordinator = ChatScrollObserver.Coordinator(controller: controller) { _ in }
        check(coordinator.regressionExplicitOwnershipProbe(scroll: scroll, controller: controller),
              "old gesture direction cannot cancel an accepted button action")
        check(!coordinator.regressionRearmProbe(scroll: scroll, shrank: true),
              "layout shrink reaching the bottom does not rearm automatic following")
        check(coordinator.regressionRearmProbe(scroll: scroll, shrank: false),
              "actual user movement to an unchanged bottom rearms following")

        check(coordinator.regressionDirectionReversalProbe(scroll: scroll),
              "reversing a pan away from the bottom clears prior follow intent on change and release")

        controller.resumeAutomaticFollowing()
        scroll.contentOffset.y = 1500
        scroll.offsetWrites = 0
        controller.beginDirectInteraction()
        check(controller.isAutomaticFollowingSuspended && scroll.offsetWrites == 0,
              "a pan suspends following before direction is known without issuing an offset write")
        for phase in 0..<3 {
            scroll.testTracking = phase == 0
            scroll.testDragging = phase == 1
            scroll.testDecelerating = phase == 2
            if phase == 2 { controller.endDirectInteraction() }
            scroll.contentSize.height += 120
            let offset = scroll.contentOffset.y
            scroll.offsetWrites = 0
            let followed = controller.scrollToBottom(animated: false, force: true, ensureLayout: true)
            controller.suspendAutomaticFollowing()
            check(!followed && scroll.offsetWrites == 0 && scroll.contentOffset.y == offset,
                  "stream growth never writes an offset during interaction phase \(phase)")
        }
        scroll.testDecelerating = false
        try? await Task.sleep(for: .milliseconds(200))
        check(controller.isAutomaticFollowingSuspended && scroll.offsetWrites == 0,
              "ending inertia does not replay a queued automatic scroll")

        // 2026-09-26：交互**真正结束**那一刻在真底（0.75pt 严格带）就恢复自动跟随。
        // 取代 09-25 那版"pan `.ended` 快照 + 松手后偏移不许动"——松手后几乎必然有惯性，
        // 惯性一动就作废，真机上结构不可达；而且当时没有任何断言覆盖它（interaction 那
        // 79 条不测手势，本文件既有的 rearm 断言又刻意构造"几何没变"）。现在判定改为事件
        // 驱动：`scrollViewDidEndDragging(willDecelerate: false)` 与 `scrollViewDidEndDecelerating`
        // 当场量，逻辑落在 `ChatScrollController.noteUserInteractionEnded(at:)`，故可直接调。
        scroll.frame.size.height = 600
        scroll.contentSize.height = 3000
        scroll.testTracking = false
        scroll.testDragging = false
        scroll.testDecelerating = false
        controller.clearPendingTrueBottomRearm()
        let rearmBottom = ChatScrollController.bottomContentOffsetY(in: scroll)

        // ① 慢慢拖到底、松手且没有惯性 ⇒ 必须锁存
        scroll.contentOffset.y = rearmBottom
        controller.noteUserInteractionEnded(at: scroll)
        check(controller.hasPendingTrueBottomRearm,
              "drag to the true bottom without inertia latches the rearm")

        // ② 真机成因本身：锁存之后流式继续长、底被推走 200pt，信号仍须送达。
        //    旧路径在这一刻重新量 0.75pt 距离，必然否决掉已经判定过的结论。
        scroll.contentSize.height += 200
        check(coordinator.regressionTrueBottomRearmProbe(scroll: scroll, force: true),
              "stream growth of 200pt after the release does not veto the decided rearm")

        // ③ 信号只消费一次，不每帧重复推送
        check(!coordinator.regressionTrueBottomRearmProbe(scroll: scroll, force: true),
              "the rearm signal is consumed once and does not repeat")

        // ④ 甩到底：惯性未结束时不报，惯性结束才报（上一批明确登记为未修的缺口）
        controller.clearPendingTrueBottomRearm()
        scroll.contentSize.height = 3000
        scroll.contentOffset.y = rearmBottom
        controller.noteUserInteractionEnded(at: scroll)
        scroll.testDecelerating = true
        check(!coordinator.regressionTrueBottomRearmProbe(scroll: scroll, force: true),
              "inertia still running does not report the rearm")
        scroll.testDecelerating = false
        check(coordinator.regressionTrueBottomRearmProbe(scroll: scroll, force: true),
              "flick to the bottom reports the rearm once inertia ends")

        // ⑤ 09-18 定调：上滑看历史、停在离底 12pt 松手，不能被拽下去
        controller.clearPendingTrueBottomRearm()
        scroll.contentSize.height = 3000
        scroll.contentOffset.y = rearmBottom - 12
        controller.noteUserInteractionEnded(at: scroll)
        check(!controller.hasPendingTrueBottomRearm,
              "stopping 12pt above the bottom does not latch the rearm (09-18 rule held)")

        // ⑥ 阈值带实测：带内 0.30pt 锁存、带外 1.50pt 不锁存。余量刻意大于 1/3pt——
        //    scale=3 下几何值按 1/3pt 量化（2026-09-19 实测；技术原则第 32 条"断言窗口
        //    要留余量并把实测值写进断言文本"）。第一次跑用 0.75/0.76，两者只差 0.01pt，
        //    被量化抹平成同一个值 ⇒ 两边判定相同 ⇒ 断言必然失败（已实测到这一次失败）。
        //    "用的是 0.75pt 严格带而不是 24pt 宽松带"已由上面 ⑤ 的 12pt 那条证明。
        //    回读实测值写进断言文本，再失败时能直接看出量化了多少。
        controller.clearPendingTrueBottomRearm()
        scroll.contentOffset.y = rearmBottom - 0.30
        let readBackInside = scroll.contentOffset.y - rearmBottom
        controller.noteUserInteractionEnded(at: scroll)
        let insideBand = controller.hasPendingTrueBottomRearm
        controller.clearPendingTrueBottomRearm()
        scroll.contentOffset.y = rearmBottom - 1.50
        let readBackOutside = scroll.contentOffset.y - rearmBottom
        controller.noteUserInteractionEnded(at: scroll)
        let outsideLatched = controller.hasPendingTrueBottomRearm
        check(insideBand && !outsideLatched,
              "true-bottom band latches inside and not outside (set -0.30 read \(String(format: "%.4f", readBackInside)) latched=\(insideBand); set -1.50 read \(String(format: "%.4f", readBackOutside)) latched=\(outsideLatched))")

        // ⑦ 新手势开始即作废，不跨手势复用
        scroll.contentOffset.y = rearmBottom
        controller.noteUserInteractionEnded(at: scroll)
        controller.beginDirectInteraction()
        check(!controller.hasPendingTrueBottomRearm,
              "a new gesture invalidates a pending rearm instead of reusing it")
        controller.endDirectInteraction()

        // ⑧ 去重不会吃掉信号：几何与偏移全不变，只有锁存位变化时仍须推送
        controller.clearPendingTrueBottomRearm()
        scroll.contentSize.height = 3000
        scroll.contentOffset.y = rearmBottom
        check(!coordinator.regressionTrueBottomRearmProbe(scroll: scroll, force: false),
              "baseline deduplicated packet reports no rearm when nothing is latched")
        controller.noteUserInteractionEnded(at: scroll)
        check(coordinator.regressionTrueBottomRearmProbe(scroll: scroll, force: false, seedLast: false),
              "latching alone defeats metrics deduplication with no geometry or offset change")

        controller.detach(scroll, ownerID: owner)
        window.isHidden = true
        return checks
    }
}

extension ChatScrollObserver.Coordinator {
    fileprivate func regressionExplicitOwnershipProbe(scroll: UIScrollView, controller: ChatScrollController) -> Bool {
        self.scrollView = scroll
        isDraggingTowardOlderMessages = true
        interactionEndPending = true
        scroll.contentOffset.y = 900
        controller.scrollToBottomFromButton()
        var result = false
        onMetricsChange = { result = !$0.isDraggingTowardOlderMessages && !$0.didUserRearmAtBottom }
        sendMetrics(force: true)
        self.scrollView = nil
        return result
    }

    fileprivate func regressionRearmProbe(scroll: UIScrollView, shrank: Bool) -> Bool {
        self.scrollView = scroll
        scroll.contentSize.height = shrank ? 2500 : 3000
        let bottom = ChatScrollController.bottomContentOffsetY(in: scroll)
        scroll.contentOffset.y = bottom
        lastContentHeight = 3000
        lastBoundsHeight = scroll.bounds.height
        lastAdjustedContentInset = scroll.adjustedContentInset
        lastContentOffsetY = bottom - 10
        lastIsUserInteracting = true
        interactionEndPending = true
        didMoveTowardNewerMessagesDuringInteraction = true
        reachedBottomAfterMovingTowardNewerMessages = false
        var result = false
        onMetricsChange = { result = $0.didUserRearmAtBottom }
        sendMetrics(force: true)
        self.scrollView = nil
        return result
    }

    /// 2026-09-26：报出 metrics 里的 `didUserEndInteractionAtTrueBottom`，也就是
    /// "交互真正结束那一刻在真底"这条恢复入口有没有把信号送到 ChatView。
    ///
    /// 这条 probe 存在的理由是上一批的教训：09-25 加的恢复入口**没有任何断言覆盖**
    /// （interaction 那 79 条不测手势，本文件里既有的 rearm 断言又刻意构造"几何没变"，
    /// 断言名字自己就写着 unchanged bottom），所以它在真机上结构不可达而回归全绿。
    ///
    /// `seedLast: false` 用来专测去重：不重置 last\* 快照，于是除锁存位以外所有字段
    /// 都与上一包相同，只有锁存位变化时必须仍然推送——否则一次 8Hz 采样错拍就会把
    /// 这个事件吃掉（这正是 `lastDidUserEndInteractionAtTrueBottom` 进比较列表的原因）。
    fileprivate func regressionTrueBottomRearmProbe(
        scroll: UIScrollView,
        force: Bool,
        seedLast: Bool = true
    ) -> Bool {
        self.scrollView = scroll
        if seedLast {
            lastContentHeight = scroll.contentSize.height
            lastBoundsHeight = scroll.bounds.height
            lastAdjustedContentInset = scroll.adjustedContentInset
            lastContentOffsetY = scroll.contentOffset.y
            lastIsUserInteracting = scroll.isTracking || scroll.isDragging || scroll.isDecelerating
            lastIsDraggingTowardOlderMessages = false
            lastDidUserRearmAtBottom = false
            lastDidUserEndInteractionAtTrueBottom = false
            lastIsAutomaticFollowingSuspended = true
            lastIsPastContentBottom = false
        }
        // 去重判断的最后一项是 `!interactionEndNeedsDelivery`，不压掉它就测不出去重本身。
        interactionEndNeedsDelivery = false
        interactionEndPending = false
        isDraggingTowardOlderMessages = false
        didMoveTowardNewerMessagesDuringInteraction = false
        reachedBottomAfterMovingTowardNewerMessages = false
        var result = false
        onMetricsChange = { result = $0.didUserEndInteractionAtTrueBottom }
        sendMetrics(force: force)
        self.scrollView = nil
        return result
    }
}

private final class ReversalProbePan: UIPanGestureRecognizer {
    var phase: UIGestureRecognizer.State = .possible
    var speed: CGFloat = 0
    override var state: UIGestureRecognizer.State {
        get { phase }
        set { phase = newValue }
    }
    override func velocity(in view: UIView?) -> CGPoint { CGPoint(x: 0, y: speed) }
    override func translation(in view: UIView?) -> CGPoint { CGPoint(x: 0, y: -100) }
}

extension ChatScrollObserver.Coordinator {
    fileprivate func regressionDirectionReversalProbe(scroll: UIScrollView) -> Bool {
        self.scrollView = scroll
        let pan = ReversalProbePan()
        pan.phase = .began
        handlePanGesture(pan)
        pan.phase = .changed; pan.speed = -100
        handlePanGesture(pan)
        let approached = didMoveTowardNewerMessagesDuringInteraction
        reachedBottomAfterMovingTowardNewerMessages = true
        pan.speed = 100
        handlePanGesture(pan)
        let reversed = !didMoveTowardNewerMessagesDuringInteraction
            && !reachedBottomAfterMovingTowardNewerMessages
        pan.phase = .ended
        handlePanGesture(pan)
        return approached && reversed && !didMoveTowardNewerMessagesDuringInteraction
            && !reachedBottomAfterMovingTowardNewerMessages
    }
}
