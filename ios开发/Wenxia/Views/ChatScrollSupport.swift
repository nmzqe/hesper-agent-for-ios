import SwiftUI
import UIKit
import OSLog
import Combine

/// A retained chat can stop presenting without destroying its rows or parser
/// state. This is deliberately not an ObservableObject: changing visibility
/// must not invalidate every completed message in the view tree.
@MainActor
final class ChatPresentationActivity {
    let changes = CurrentValueSubject<Bool, Never>(true)
    var isActive: Bool { changes.value }

    func setActive(_ active: Bool) {
        guard active != isActive else { return }
        changes.send(active)
    }

    func waitUntilActive() async -> Bool {
        guard !Task.isCancelled else { return false }
        if isActive { return true }
        for await active in changes.values {
            if active, isActive { return !Task.isCancelled }
        }
        return false
    }
}

private struct ChatPresentationActivityKey: EnvironmentKey {
    static let defaultValue: ChatPresentationActivity? = nil
}

extension EnvironmentValues {
    var chatPresentationActivity: ChatPresentationActivity? {
        get { self[ChatPresentationActivityKey.self] }
        set { self[ChatPresentationActivityKey.self] = newValue }
    }
}

#if DEBUG
/// Debug-only signposts for the presentation pipeline. The default build path
/// reads the shared in-memory switch. Its setting persists across launches;
/// signposts themselves still go only to the system performance timeline.
enum PresentationDiagnostics {
    private static let log = OSLog(
        subsystem: "local.wenxia.app",
        category: "Presentation"
    )
    private static var enabled: Bool { DevelopmentDiagnostics.enabled(.presentation) }

    static func event(_ name: StaticString, value: Int = 0) {
        guard enabled else {
            return
        }
        if value == 0 {
            os_signpost(.event, log: log, name: name)
        } else {
            os_signpost(.event, log: log, name: name, "%{public}ld", value)
        }
    }

    static func begin(_ name: StaticString) -> OSSignpostID? {
        guard enabled else {
            return nil
        }
        let id = OSSignpostID(log: log)
        os_signpost(.begin, log: log, name: name, signpostID: id)
        return id
    }

    static func end(_ name: StaticString, id: OSSignpostID?) {
        guard enabled, let id else {
            return
        }
        os_signpost(.end, log: log, name: name, signpostID: id)
    }
}
#else
enum PresentationDiagnostics {
    @inline(__always)
    static func event(_ name: StaticString, value: Int = 0) {}

    @inline(__always)
    static func begin(_ name: StaticString) -> OSSignpostID? { nil }

    @inline(__always)
    static func end(_ name: StaticString, id: OSSignpostID?) {}
}
#endif

/// 第 43 条画图预算（`MarkdownDrawBudget`）的日志，正式版也记。和这里的 `PresentationDiagnostics` 用同一套系统日志。
enum DrawBudgetLog {
    private static let log = OSLog(subsystem: "local.wenxia.app", category: "DrawBudget")

    /// 只剩不能扔的部分还超。
    static func over(_ scope: String, megabytes: Int) {
        os_log("draw budget over: %{public}@ %ld MB", log: log, type: .default, scope, megabytes)
    }

    /// 清了图的块要求重画、等了 `waited` 秒还没画上，推倒重建；下一次多等一档（第 249 条起不再关掉清图）。
    static func redrawFailed(_ count: Int, waited: Double) {
        os_log("draw budget: %ld cleared blocks did not redraw within %.1fs, rebuilt", log: log, type: .error, count, waited)
    }
}

/// On-demand device probe. Hot paths only update fixed counters/timers;
/// JSON encoding and bounded file retention run on a utility queue. No text or
/// titles are collected. Remove after the session-switch investigation.
enum SessionSwitchDiagnostics {
    enum Metric: Int, CaseIterable, Sendable {
        case initialYieldWait, planWait, rowRichPreparationWait, rowHeightLookupWait
        case rowMeasure, rowHeightHit, rowHeightMiss, rowPrepared, rowYieldWait
        case documentHit, documentMiss, blockPreparationVisit, blockPreparationMeasure
        case blockSizeHit, blockSizeMiss, blockInvalidWidth, blockColdMeasure, blockPlace
        case listCreated, listDismantled, rowConfigured, rowBuild, cellBindAndFrame
        case apply, layoutIfNeeded, layoutAfterOffset, userInteractingApply, mountWait
    }
    struct Stamp: Sendable {
        let sequence: Int
        let phase: Int
        let started: Double
    }

    #if DEBUG
    private static let metricCount = Metric.allCases.count
    static var enabled: Bool { DevelopmentDiagnostics.enabled(.sessionSwitch) }
    struct Measurement: Codable, Sendable {
        var count = 0
        var totalMS: Double = 0
        var maxMS: Double = 0
    }
    struct Record: Codable, Sendable {
        let schema: Int
        let processID: Int32
        let processRun: UUID
        let sequence: Int
        let sessionID: UUID
        let previousSessionID: UUID?
        let reason: String
        let outcome: String
        let startedAt: Date
        let elapsedMS: Double
        let preparationAfterMS: Double?
        let visibleAfterMS: Double?
        let messageCount: Int
        let viewportWidth: Double
        let thermalStart: Int
        let thermalEnd: Int
        let metrics: [String: [String: Measurement]]
    }
    private final class Trace {
        let sequence: Int
        let sessionID: UUID
        let previousSessionID: UUID?
        let reason: String
        let configuration = DevelopmentDiagnostics.configuration
        let startedAt = Date()
        let started = CACurrentMediaTime()
        let thermalStart = ProcessInfo.processInfo.thermalState.rawValue
        var phase = 0
        var messageCount: Int
        var viewportWidth: Double = 0
        var preparationAfterMS: Double?
        var visibleAfterMS: Double?
        var measurements = Array(repeating: Measurement(), count: SessionSwitchDiagnostics.metricCount * 3)
        init(sequence: Int, sessionID: UUID, previous: UUID?, reason: String, messages: Int) {
            self.sequence = sequence; self.sessionID = sessionID
            previousSessionID = previous; self.reason = reason; messageCount = messages
        }
    }
    // All accesses are guarded by Thread.isMainThread, including SwiftUI Layout
    // callbacks which are not statically MainActor-isolated. Off-main callbacks
    // are excluded, so these are main-thread layout costs, not total CPU time.
    nonisolated(unsafe) private static var current: Trace?
    nonisolated(unsafe) private static var sequence = 0
    @MainActor private static var expiryTask: Task<Void, Never>?
    @MainActor private static var settledTask: Task<Void, Never>?
    private static let processRun = UUID()
    private static let writer = DispatchQueue(label: "local.wenxia.session-switch-probe", qos: .utility)
    private static let log = Logger(subsystem: "local.wenxia.app", category: "SessionSwitchProbe")
    static var directory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Diagnostics/SessionSwitch", isDirectory: true)
    }

    @MainActor
    static func selected(sessionID: UUID, previous: UUID?, messages: Int) {
        guard enabled, sessionID != previous else { return }
        start(sessionID: sessionID, previous: previous, messages: messages, reason: "selection")
    }

    @MainActor
    private static func start(sessionID: UUID, previous: UUID?, messages: Int, reason: String) {
        if let old = current { finish(sequence: old.sequence, outcome: "superseded") }
        sequence += 1
        let trace = Trace(sequence: sequence, sessionID: sessionID, previous: previous,
                          reason: reason, messages: messages)
        current = trace
        persist(record(trace, outcome: "started"), configuration: trace.configuration)
        let run = trace.sequence
        expiryTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled else { return }
            finish(sequence: run, outcome: "windowExpired")
        }
    }

    @MainActor
    static func preparing(sessionID: UUID, messages: Int, width: CGFloat) {
        guard enabled else { return }
        if current?.sessionID != sessionID {
            start(sessionID: sessionID, previous: nil, messages: messages, reason: "initialOrEnvironment")
        }
        guard let trace = current else { return }
        if trace.preparationAfterMS == nil {
            trace.preparationAfterMS = (CACurrentMediaTime() - trace.started) * 1000
        }
        trace.viewportWidth = Double(width)
    }

    @MainActor
    static func mounting(sessionID: UUID) {
        guard enabled, current?.sessionID == sessionID else { return }
        current?.phase = 1
    }

    @MainActor
    static func visible(sessionID: UUID) {
        guard enabled, let trace = current, trace.sessionID == sessionID,
              trace.visibleAfterMS == nil else { return }
        trace.visibleAfterMS = (CACurrentMediaTime() - trace.started) * 1000
        trace.phase = 2
        persist(record(trace, outcome: "visible"), configuration: trace.configuration)
        let run = trace.sequence
        settledTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            finish(sequence: run, outcome: "settledWindow")
        }
    }

    static func stamp(_ sessionID: UUID) -> Stamp? {
        guard enabled, Thread.isMainThread, let trace = current,
              trace.sessionID == sessionID else { return nil }
        return Stamp(sequence: trace.sequence, phase: trace.phase, started: CACurrentMediaTime())
    }

    static func end(_ metric: Metric, _ stamp: Stamp?) {
        guard enabled, let stamp, Thread.isMainThread, let trace = current,
              trace.configuration == DevelopmentDiagnostics.configuration,
              trace.sequence == stamp.sequence else { return }
        let ms = max(0, (CACurrentMediaTime() - stamp.started) * 1000)
        let index = stamp.phase * metricCount + metric.rawValue
        trace.measurements[index].count += 1
        trace.measurements[index].totalMS += ms
        trace.measurements[index].maxMS = max(trace.measurements[index].maxMS, ms)
    }

    static func count(_ metric: Metric, sessionID: UUID) {
        guard enabled, Thread.isMainThread, let trace = current,
              trace.sessionID == sessionID else { return }
        trace.measurements[trace.phase * metricCount + metric.rawValue].count += 1
    }

    @MainActor
    private static func finish(sequence: Int, outcome: String) {
        guard enabled, let trace = current, trace.sequence == sequence,
              trace.configuration == DevelopmentDiagnostics.configuration else { return }
        cancelCurrent()
        persist(record(trace, outcome: outcome), configuration: trace.configuration)
    }

    @MainActor
    static func cancelCurrent() {
        current = nil
        expiryTask?.cancel(); expiryTask = nil
        settledTask?.cancel(); settledTask = nil
    }

    private static func record(_ trace: Trace, outcome: String) -> Record {
        var metrics: [String: [String: Measurement]] = [:]
        for (phase, name) in ["preparation", "mounting", "afterVisible"].enumerated() {
            var values: [String: Measurement] = [:]
            for metric in Metric.allCases {
                let value = trace.measurements[phase * Metric.allCases.count + metric.rawValue]
                if value.count > 0 { values[String(describing: metric)] = value }
            }
            metrics[name] = values
        }
        return Record(schema: 1, processID: ProcessInfo.processInfo.processIdentifier,
            processRun: processRun, sequence: trace.sequence, sessionID: trace.sessionID,
            previousSessionID: trace.previousSessionID, reason: trace.reason, outcome: outcome,
            startedAt: trace.startedAt, elapsedMS: (CACurrentMediaTime() - trace.started) * 1000,
            preparationAfterMS: trace.preparationAfterMS, visibleAfterMS: trace.visibleAfterMS,
            messageCount: trace.messageCount, viewportWidth: trace.viewportWidth,
            thermalStart: trace.thermalStart, thermalEnd: ProcessInfo.processInfo.thermalState.rawValue,
            metrics: metrics)
    }

    private static func persist(_ record: Record, configuration: UInt64) {
        writer.async {
            guard DevelopmentDiagnostics.configuration == configuration else { return }
            do {
                let folder = directory
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let name = "\(Int64(record.startedAt.timeIntervalSince1970 * 1000))-\(record.processRun)-\(record.sequence).json"
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                encoder.dateEncodingStrategy = .iso8601
                let data = try encoder.encode(record)
                guard DevelopmentDiagnostics.configuration == configuration else { return }
                try data.write(to: folder.appendingPathComponent(name), options: .atomic)
                let files = try FileManager.default.contentsOfDirectory(at: folder,
                    includingPropertiesForKeys: nil).filter { $0.pathExtension == "json" }
                    .sorted { $0.lastPathComponent < $1.lastPathComponent }
                for old in files.prefix(max(0, files.count - 80)) {
                    try FileManager.default.removeItem(at: old)
                }
            } catch { log.error("Session switch probe write failed: \(error.localizedDescription, privacy: .public)") }
        }
    }

    static func flush() async {
        await withCheckedContinuation { continuation in
            writer.async { continuation.resume() }
        }
    }
    #else
    static let enabled = false
    static func selected(sessionID: UUID, previous: UUID?, messages: Int) {}
    static func preparing(sessionID: UUID, messages: Int, width: CGFloat) {}
    static func mounting(sessionID: UUID) {}
    static func visible(sessionID: UUID) {}
    static func stamp(_ sessionID: UUID) -> Stamp? { nil }
    static func end(_ metric: Metric, _ stamp: Stamp?) {}
    static func count(_ metric: Metric, sessionID: UUID) {}
    #endif
}

struct ChatScrollMetrics {
    let distanceFromBottom: CGFloat
    let contentOffsetY: CGFloat
    let isPastContentBottom: Bool
    let isUserInteracting: Bool
    let isDraggingTowardOlderMessages: Bool
    /// True only when the user has deliberately moved toward newer content
    /// during the current gesture and that interaction ends at the physical
    /// bottom. A layout shrink that merely clamps the offset to the bottom
    /// must not re-arm automatic following.
    let didUserRearmAtBottom: Bool
    let isAutomaticFollowingSuspended: Bool
    /// True when the current gesture has moved toward newer content — the
    /// direction that means "heading back to the bottom". Without this, being
    /// within `physicalBottomRearmDistance` of the bottom was on its own enough
    /// to re-arm following, so a short upward flick that happened to end near
    /// the bottom snapped back down.
    let isMovingTowardNewerMessages: Bool
    /// 2026-09-26（取代 09-25 的 `didUserReleaseAtBottom`）：用户主动交互**真正结束**
    /// 的那一刻——拖拽结束且没有惯性，或惯性结束——位置在真底（0.75pt 严格带）。
    /// 判定时机是事件不是采样，由 `PreparedConversationList.Coordinator` 的
    /// `scrollViewDidEndDragging(willDecelerate:)` / `scrollViewDidEndDecelerating`
    /// 写入，见 `ChatScrollController.noteUserEndedInteractionAtTrueBottom()`。
    /// 与 `didUserRearmAtBottom` 的区别：那条要 `geometryUnchanged`，而流式期间高度
    /// 每帧都在变，自 2026-09-24 手势期照常提交高度起它就已不可达。
    let didUserEndInteractionAtTrueBottom: Bool
}

private struct ChatScrollControllerKey: EnvironmentKey {
    static let defaultValue: ChatScrollController? = nil
}

extension EnvironmentValues {
    var chatScrollController: ChatScrollController? {
        get { self[ChatScrollControllerKey.self] }
        set { self[ChatScrollControllerKey.self] = newValue }
    }
}

struct ChatReadingAnchorMarker: UIViewRepresentable {
    let id: UUID
    @Environment(\.chatScrollController) private var controller

    final class Marker: UIView {
        var identity: UUID?
        weak var controller: ChatScrollController?
    }

    #if DEBUG
    /// 第 249 条问题二（11-23）：只数数——现在活着几个记号（弱引用，放掉了自己会少）。不改任何行为。
    static let regressionAlive = NSHashTable<Marker>.weakObjects()
    #endif

    func makeUIView(context: Context) -> Marker {
        let view = Marker()
        #if DEBUG
        Self.regressionAlive.add(view)
        #endif
        view.isUserInteractionEnabled = false
        updateUIView(view, context: context)
        return view
    }

    func updateUIView(_ view: Marker, context: Context) {
        if view.identity != id || view.controller !== controller {
            if let oldID = view.identity { view.controller?.unregisterAnchor(oldID, view: view) }
            view.identity = id
            view.controller = controller
            controller?.registerAnchor(id, view: view)
        }
    }

    static func dismantleUIView(_ view: Marker, coordinator: ()) {
        if let id = view.identity { view.controller?.unregisterAnchor(id, view: view) }
    }
}

@MainActor
final class ChatScrollButtonState: ObservableObject {
    @Published var isVisible = false
}

struct ChatScrollToBottomButton: View {
    @ObservedObject var state: ChatScrollButtonState
    let foreground: Color
    let background: Color
    let shadow: Color
    let action: () -> Void

    var body: some View {
        Group {
            if state.isVisible {
                Button(action: action) {
                    Image(systemName: "arrow.down")
                        .font(.headline.weight(.semibold))
                        .frame(width: 42, height: 42)
                        .foregroundStyle(foreground)
                        .background(background, in: Circle())
                        .shadow(color: shadow, radius: 10, x: 0, y: 4)
                        .frame(width: 48, height: 48)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("回到底部")
                .padding(.trailing, 18)
                .padding(.bottom, 18)
            }
        }
    }
}

@MainActor
final class ChatScrollController: ObservableObject {
    let buttonState = ChatScrollButtonState()
    var shouldAutoScrollToBottom = true
    var isUserScrollingMessages = false
    /// Distance from the bottom, kept only so the button can decide whether to
    /// show. Deliberately NOT `@Published`: the display link reports a new
    /// distance on every frame of a scroll, and publishing it here would
    /// invalidate the whole chat view — including the message list — each time.
    /// Only a change that crosses the visibility threshold reaches SwiftUI.
    private(set) var distanceFromBottom: CGFloat = 0

    static let bottomButtonVisibilityDistance: CGFloat = 96

    func updateDistanceFromBottom(_ value: CGFloat) {
        distanceFromBottom = value
        let visible = value > Self.bottomButtonVisibilityDistance
        if buttonState.isVisible != visible { buttonState.isVisible = visible }
    }
    private var pendingExplicitScroll = false
    private var explicitAnimationInFlight = false
    private var explicitAnimationGeneration: UInt64 = 0
    private(set) var explicitScrollRevision: UInt64 = 0
    private final class WeakAnchor {
        weak var view: UIView?
        init(_ view: UIView) { self.view = view }
    }
    private struct ReadingAnchor {
        let id: UUID
        let screenY: CGFloat
        let viewportHeight: CGFloat
        let inset: UIEdgeInsets
    }
    private var anchorViews: [UUID: WeakAnchor] = [:]
    private var readingAnchor: ReadingAnchor?
    private var anchorWasInteracting = false

    func registerAnchor(_ id: UUID, view: UIView) { anchorViews[id] = WeakAnchor(view) }

    func unregisterAnchor(_ id: UUID, view: UIView) {
        guard anchorViews[id]?.view === view else { return }
        anchorViews.removeValue(forKey: id)
        if readingAnchor?.id == id { readingAnchor = nil }
    }

    /// 第 62 条：点思考框顶上或底下开合时，点的那一头在屏幕上不动（底下收起时，下面的回答不动）。
    /// 先记下那条记号此刻在屏幕上的位置，列表接下来几次排版按它补偏移；行高可能晚一两轮才报上来，所以 0.6 秒内都按它。
    private var pinnedAnchor: (id: UUID, screenY: CGFloat, deadline: CFTimeInterval)?

    /// `duration`：第 305 条翻版本时缓存里没有要先量块高再换，钉 1.5 秒。
    func pinAnchor(_ id: UUID, duration: CFTimeInterval = 0.6) {
        guard let view = anchorViews[id]?.view, let window = view.window else { pinnedAnchor = nil; return }
        pinnedAnchor = (id, view.convert(view.bounds, to: window).minY, CACurrentMediaTime() + duration)
    }

    /// 还有效的那条记号（窗口坐标里的原位置）。手指一碰就作废：位置归手指管。
    func pinnedAnchorView() -> (view: UIView, screenY: CGFloat)? {
        guard let pinned = pinnedAnchor else { return nil }
        guard CACurrentMediaTime() < pinned.deadline, !isDirectInteractionActive,
              let view = anchorViews[pinned.id]?.view, view.window != nil else {
            pinnedAnchor = nil
            return nil
        }
        return (view, pinned.screenY)
    }

    func preserveReadingPosition() {
        // The reusable message list compensates within its height transaction.
        if scrollView is PreparedMessageCollectionView { readingAnchor = nil; return }
        guard let scrollView, isAutomaticFollowingSuspended else {
            readingAnchor = nil
            return
        }
        let interacting = scrollViewIsBeingInteractedWith || isDirectInteractionActive
        defer { anchorWasInteracting = interacting }
        let viewport = CGRect(origin: CGPoint(x: 0, y: scrollView.contentOffset.y), size: scrollView.bounds.size)
        if !interacting, !anchorWasInteracting,
           let anchor = readingAnchor,
           anchor.viewportHeight == scrollView.bounds.height,
           anchor.inset == scrollView.adjustedContentInset,
           let view = anchorViews[anchor.id]?.view, view.window != nil,
           view.isDescendant(of: scrollView) {
            let rect = view.convert(view.bounds, to: scrollView)
            let target = rect.minY - anchor.screenY
            let minimum = -scrollView.adjustedContentInset.top
            let maximum = Self.bottomContentOffsetY(in: scrollView)
            let clamped = min(maximum, max(minimum, target))
            if rect.height > 0, target.isFinite, abs(clamped - scrollView.contentOffset.y) > 0.5 {
                FollowGapDiagnostics.label("preserveReading")
                scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: clamped), animated: false)
                PresentationDiagnostics.event("scroll.anchor.restored")
            }
        }
        // A gesture owns its complete trajectory, including inertia. Rebase
        // during motion; never accumulate a correction to apply on release.
        let currentViewport = viewport.offsetBy(dx: 0, dy: scrollView.contentOffset.y - viewport.minY)
        let candidates = anchorViews.compactMap { id, weakView -> (UUID, CGRect)? in
            guard let view = weakView.view, view.window != nil, view.isDescendant(of: scrollView) else { return nil }
            let rect = view.convert(view.bounds, to: scrollView)
            guard rect.height > 0, rect.intersects(currentViewport) else { return nil }
            return (id, rect)
        }
        if let candidate = candidates.min(by: {
            abs($0.1.minY - currentViewport.minY) < abs($1.1.minY - currentViewport.minY)
        }) {
            readingAnchor = ReadingAnchor(
                id: candidate.0, screenY: candidate.1.minY - scrollView.contentOffset.y,
                viewportHeight: scrollView.bounds.height, inset: scrollView.adjustedContentInset
            )
        } else {
            readingAnchor = nil
        }
        anchorViews = anchorViews.filter { $0.value.view != nil }
    }
    static let physicalBottomThreshold: CGFloat = 0.75
    /// **不再用于恢复自动跟随。** 2026-09-18 用户明确要求“真正的回到底部
    /// 再自动跟随，而不是向下滑一点就跟随”。这个 24pt 宽松带原先既参与
    /// `didUserRearmAtBottom` 又参与 `ChatView` 的恢复判定，流式输出时页面
    /// 一直在长，用户往上滑看历史、停在离底十几点的位置就会被判成“想回到底”
    /// 而被拽下去。
    ///
    /// 现在它只保留一个用途：判断“当前视口算不算在底部附近”，用于
    /// `isUserScrollingMessages` 这类呈现判断。恢复自动跟随统一改用
    /// `physicalBottomThreshold`（0.75pt），见 `ChatView.updateAutoScrollState`。
    static let physicalBottomRearmDistance: CGFloat = 24

    private weak var scrollView: UIScrollView?
    /// SwiftUI can briefly keep old and new representable coordinators alive
    /// during an `.id`-driven list rebuild. The scroll-view identity alone is
    /// not enough to distinguish them, so stale teardown must carry an owner
    /// token and be ignored by the current attachment.
    private var attachedOwnerID: UUID?
    private var followUpTask: Task<Void, Never>?
    private var followUpGeneration: UInt64 = 0
    private var scrollViewGeneration: UInt64 = 0
    private var pendingInitialScrollTask: Task<Void, Never>?
    private var pendingInitialScrollAttemptID: UInt64 = 0
    private(set) var isAutomaticFollowingSuspended = false
    /// A recognized pan owns the position from its first frame. Following is
    /// resumed only by a deliberate return to the bottom or the bottom button.
    private(set) var isDirectInteractionActive = false

    func attach(_ scrollView: UIScrollView, ownerID: UUID) {
        let ownerChanged = attachedOwnerID != ownerID
        if self.scrollView !== scrollView || ownerChanged {
            scrollViewGeneration &+= 1
            cancelFollowUpScrolls()
            cancelPendingInitialScrollAttempt()
        }
        self.scrollView = scrollView
        attachedOwnerID = ownerID
        guard pendingInitialScroll else {
            return
        }

        schedulePendingInitialScrollAttempt(
            for: scrollView,
            generation: scrollViewGeneration,
            deferFirstAttempt: true
        )
    }

    func detach(_ scrollView: UIScrollView?, ownerID: UUID) {
        guard self.scrollView === scrollView,
              attachedOwnerID == ownerID else {
            return
        }
        scrollViewGeneration &+= 1
        self.scrollView = nil
        attachedOwnerID = nil
        isDirectInteractionActive = false
        cancelExplicitScroll()
        readingAnchor = nil
        cancelFollowUpScrolls()
        cancelPendingInitialScrollAttempt()
    }

    func cancelFollowUpScrolls() {
        followUpGeneration &+= 1
        followUpTask?.cancel()
        followUpTask = nil
    }

    func beginSessionPresentation() {
        cancelFollowUpScrolls()
        cancelExplicitScroll()
        pendingInitialScroll = false
        cancelPendingInitialScrollAttempt()
        readingAnchor = nil
        isDirectInteractionActive = false
        isUserScrollingMessages = false
        shouldAutoScrollToBottom = true
        resumeAutomaticFollowing()
    }

    /// A switch can reveal only after the destination marker is attached and
    /// its bottom position survives consecutive layout frames. Streaming only
    /// needs the bottom position: its content height is expected to keep growing.
    func waitForSessionPresentation(lastMessageID: () -> UUID?, isStreaming: () -> Bool) async -> Bool {
        var previousHeight: CGFloat?
        var stableFrames = 0
        while !Task.isCancelled {
            do { try await Task.sleep(for: .milliseconds(16)) } catch { return false }
            guard let scrollView, Self.hasUsableViewport(scrollView, requireWindow: true) else { continue }
            let lastRowAttached = lastMessageID().map { id in
                guard let marker = anchorViews[id]?.view else { return false }
                return marker.window != nil && marker.isDescendant(of: scrollView)
            } ?? true
            let wasAtBottom = abs(scrollView.contentOffset.y - Self.bottomContentOffsetY(in: scrollView)) <= 1
            _ = performScrollToBottom(animated: false, force: true, ensureLayout: false)
            let height = scrollView.contentSize.height
            let heightStable = previousHeight.map { abs($0 - height) <= 0.5 } ?? false
            let streaming = isStreaming()
            stableFrames = lastRowAttached && (wasAtBottom || streaming) && (streaming || heightStable) ? stableFrames + 1 : 0
            previousHeight = height
            if stableFrames >= 3 { return true }
        }
        return false
    }

    /// Requests one explicit post-layout correction. The request remains
    /// pending until a real scroll view has a usable viewport and the offset
    /// calculation completes; a transient zero-sized or detached view cannot
    /// consume the request.
    func requestScrollToBottomAfterLayout() {
        // A new list/session owns the next correction. Do not let a delayed
        // follow-up from the previous content write an offset while the new
        // hierarchy is still attaching and measuring.
        cancelFollowUpScrolls()
        cancelExplicitScroll()
        readingAnchor = nil
        pendingInitialScroll = true
        guard let scrollView else {
            PresentationDiagnostics.event("scroll.request.waitingForAttach")
            return
        }
        schedulePendingInitialScrollAttempt(
            for: scrollView,
            generation: scrollViewGeneration,
            deferFirstAttempt: true
        )
    }

    func retryPendingInitialScrollIfNeeded() {
        guard pendingInitialScroll,
              let scrollView else {
            return
        }
        schedulePendingInitialScrollAttempt(
            for: scrollView,
            generation: scrollViewGeneration,
            deferFirstAttempt: false
        )
    }

    func beginDirectInteraction() {
        isDirectInteractionActive = true
        // 新手势开始：上一次"交互结束在真底"的记录作废，不能跨手势复用。
        pendingTrueBottomRearm = false
        pinnedAnchor = nil
        cancelExplicitScroll()
        suspendAutomaticFollowing()
        readingAnchor = nil
        // A pending first-layout request belongs to the programmatic owner.
        // The moment a user starts a gesture that ownership is revoked; do
        // not let a delayed retry pull the list back after the gesture ends.
        pendingInitialScroll = false
        cancelPendingInitialScrollAttempt()
        cancelFollowUpScrolls()
        guard let scrollView else {
            return
        }
        scrollView.layer.removeAllAnimations()
    }

    func endDirectInteraction() {
        isDirectInteractionActive = false
    }

    /// 2026-09-26：用户主动交互**真正结束**的那一刻在真底（0.75pt 严格带）就置位，
    /// 等 metrics 取走。锁存位放在 controller 而不是 pan observer 里，是因为判定时机
    /// 必须是**事件**而不是**采样**：metrics 走 8Hz display link（最多晚 125ms），而流式
    /// 每 33ms 提交一次高度，等采到样底已被推走几十点，0.75pt 永远判不中——这正是
    /// 2026-09-26 真机"手动滑到底不恢复跟随"的成因，也是 09-25 那版失败的根因
    /// （它记的是 pan `.ended` 快照，还要求松手后偏移一动不动，惯性一动就作废）。
    ///
    /// `scrollViewDidEndDragging` / `scrollViewDidEndDecelerating` 只由用户滑动触发，
    /// 布局收缩把 offset 被动钳到底部不会触发它们，所以 09-18 定调要求的"必须是用户
    /// 自己回到底"这个证据天然成立，不必再叠速度方向推断。
    private var pendingTrueBottomRearm = false

    var hasPendingTrueBottomRearm: Bool { pendingTrueBottomRearm }

    /// 交互真正结束的那一刻调用，由 `PreparedConversationList.Coordinator` 的
    /// `scrollViewDidEndDragging(willDecelerate: false)` / `scrollViewDidEndDecelerating`
    /// 转发过来。当场用 **0.75pt 严格带**量"是否在真底"，是就置位等 metrics 取走。
    /// 判定放在 controller 而不是列表 Coordinator 里，是为了让隔离回归能直接调用它：
    /// 2026-09-25 那批失败的直接教训是新恢复入口**没有任何测试覆盖**，interaction
    /// 79/79 全绿也发现不了它结构上不可达。
    func noteUserInteractionEnded(at scrollView: UIScrollView) {
        let bottomOffsetY = Self.bottomContentOffsetY(in: scrollView)
        guard scrollView.contentOffset.y
                >= bottomOffsetY - Self.physicalBottomThreshold else {
            return
        }
        pendingTrueBottomRearm = true
    }

    func clearPendingTrueBottomRearm() {
        pendingTrueBottomRearm = false
    }

    /// The pan observer calls this on the first frame that moves toward older
    /// messages. Keeping the latch in the UIKit controller closes the race in
    /// which a SwiftUI state update and a delayed follow-up scroll cross on the
    /// main queue after the user's finger has already left the screen.
    func suspendAutomaticFollowing() {
        guard !isAutomaticFollowingSuspended else {
            return
        }
        isAutomaticFollowingSuspended = true
        pendingInitialScroll = false
        cancelPendingInitialScrollAttempt()
        cancelFollowUpScrolls()

        // Even assigning the same offset can cancel UIKit's live trajectory.
        // Relinquishing ownership must not issue a scroll command.
        scrollView?.layer.removeAllAnimations()
    }

    func resumeAutomaticFollowing() {
        isAutomaticFollowingSuspended = false
        readingAnchor = nil
    }

    private func cancelExplicitScroll() {
        pendingExplicitScroll = false
        explicitAnimationInFlight = false
        explicitAnimationGeneration &+= 1
    }

    func scrollToBottomFromButton() {
        cancelFollowUpScrolls()
        pendingInitialScroll = false
        cancelPendingInitialScrollAttempt()
        pendingExplicitScroll = true
        retryExplicitScrollIfNeeded()
    }

    func retryExplicitScrollIfNeeded() {
        guard pendingExplicitScroll, let scrollView,
              !isDirectInteractionActive,
              !scrollView.isTracking, !scrollView.isDragging,
              scrollView.panGestureRecognizer.state != .began,
              scrollView.panGestureRecognizer.state != .changed,
              Self.hasUsableViewport(scrollView, requireWindow: true) else { return }
        pendingExplicitScroll = false
        explicitScrollRevision &+= 1
        resumeAutomaticFollowing()
        shouldAutoScrollToBottom = true
        isUserScrollingMessages = false
        // An explicit tap owns the position and may interrupt inertia.
        FollowGapDiagnostics.label("buttonStopInertia")
        scrollView.setContentOffset(scrollView.contentOffset, animated: false)
        _ = performScrollToBottom(animated: true, force: true, explicit: true)
    }

    @discardableResult
    func scrollToBottom(
        animated: Bool,
        force: Bool = false,
        followUp: Bool = true,
        ensureLayout: Bool = false,
        glide: Bool = false
    ) -> Bool {
        guard !isAutomaticFollowingSuspended,
              !isDirectInteractionActive,
              !explicitAnimationInFlight,
              !scrollViewIsBeingInteractedWith else {
            PresentationDiagnostics.event("scroll.request.rejected")
            cancelFollowUpScrolls()
            return false
        }

        guard let scrollView else {
            // The SwiftUI tree can publish the first message before its
            // UIScrollView bridge is attached. Remember only an explicit
            // post-layout request; streaming corrections should simply wait
            // for the next display-link metrics pass.
            if ensureLayout {
                pendingInitialScroll = true
            }
            PresentationDiagnostics.event("scroll.request.waitingForAttach")
            return false
        }

        if ensureLayout {
            pendingInitialScroll = true
        }
        cancelFollowUpScrolls()
        PresentationDiagnostics.event(
            "scroll.request.accepted",
            value: (force ? 1 : 0) | (ensureLayout ? 2 : 0)
        )
        let didComplete = performScrollToBottom(
            animated: animated,
            force: force,
            ensureLayout: ensureLayout,
            glide: glide
        )
        guard didComplete else {
            if ensureLayout {
                schedulePendingInitialScrollAttempt(
                    for: scrollView,
                    generation: scrollViewGeneration,
                    deferFirstAttempt: true
                )
            }
            return false
        }
        if ensureLayout {
            pendingInitialScroll = false
            cancelPendingInitialScrollAttempt()
        }
        if followUp {
            scheduleFollowUpScrolls(force: force, animated: animated)
        }
        return true
    }

    private var pendingInitialScroll = false

    private func cancelPendingInitialScrollAttempt() {
        pendingInitialScrollAttemptID &+= 1
        pendingInitialScrollTask?.cancel()
        pendingInitialScrollTask = nil
    }

    private func schedulePendingInitialScrollAttempt(
        for scrollView: UIScrollView,
        generation: UInt64,
        deferFirstAttempt: Bool
    ) {
        guard pendingInitialScroll,
              self.scrollView === scrollView,
              scrollViewGeneration == generation,
              pendingInitialScrollTask == nil else {
            return
        }

        pendingInitialScrollAttemptID &+= 1
        let attemptID = pendingInitialScrollAttemptID
        pendingInitialScrollTask = Task { @MainActor [weak self, weak scrollView] in
            let deadlines: [UInt64] = deferFirstAttempt
                ? [16_000_000, 70_000_000, 180_000_000, 360_000_000, 700_000_000]
                : [0, 60_000_000, 160_000_000, 320_000_000]
            var elapsed: UInt64 = 0
            for deadline in deadlines {
                do {
                    try await Task.sleep(nanoseconds: deadline - elapsed)
                } catch {
                    return
                }
                elapsed = deadline

                guard let self,
                      let scrollView,
                      self.pendingInitialScroll,
                      self.scrollView === scrollView,
                      self.scrollViewGeneration == generation,
                      self.pendingInitialScrollAttemptID == attemptID else {
                    return
                }

                guard self.performScrollToBottom(
                    animated: false,
                    force: true,
                    skipIfUserInteracting: true,
                    ensureLayout: true
                ) else {
                    continue
                }

                self.pendingInitialScroll = false
                self.cancelPendingInitialScrollAttempt()
                self.scheduleFollowUpScrolls(force: true, animated: false)
                return
            }

            guard let self,
                  self.pendingInitialScrollAttemptID == attemptID else {
                return
            }
            self.pendingInitialScrollTask = nil
        }
    }

    private var scrollViewIsBeingInteractedWith: Bool {
        guard let scrollView else {
            return false
        }
        let panState = scrollView.panGestureRecognizer.state
        return scrollView.isTracking
            || scrollView.isDragging
            || scrollView.isDecelerating
            || panState == .began
            || panState == .changed
    }

    private static func hasUsableViewport(
        _ scrollView: UIScrollView,
        requireWindow: Bool
    ) -> Bool {
        guard (!requireWindow || scrollView.window != nil),
              scrollView.bounds.height > 1,
              scrollView.contentSize.height.isFinite,
              scrollView.contentSize.height >= 0 else {
            return false
        }

        let inset = scrollView.adjustedContentInset
        return inset.top.isFinite
            && inset.bottom.isFinite
            && inset.left.isFinite
            && inset.right.isFinite
    }

    static func bottomContentOffsetY(in scrollView: UIScrollView) -> CGFloat {
        let topOffsetY = -scrollView.adjustedContentInset.top
        let bottomOffsetY = scrollView.contentSize.height
            + scrollView.adjustedContentInset.bottom
            - scrollView.bounds.height

        guard bottomOffsetY.isFinite else {
            return topOffsetY
        }

        return max(topOffsetY, bottomOffsetY)
    }

    private func scheduleFollowUpScrolls(force: Bool, animated: Bool) {
        guard let scrollView else {
            return
        }

        cancelFollowUpScrolls()
        let taskGeneration = followUpGeneration
        let scrollGeneration = scrollViewGeneration
        followUpTask = Task { @MainActor [weak self, weak scrollView] in
            // Absolute deadlines avoid the former cumulative 2.5 second
            // correction chain. Content-size observation covers any later
            // layout updates; these are only short post-layout corrections.
            // Do not write a non-animated offset while the 180ms user-facing
            // bottom animation is still running.
            let deadlines: [UInt64] = force && animated
                ? [220_000_000, 420_000_000]
                : force
                    ? [100_000_000, 260_000_000]
                    : [120_000_000, 280_000_000]
            var elapsed: UInt64 = 0
            for deadline in deadlines {
                do {
                    try await Task.sleep(nanoseconds: deadline - elapsed)
                } catch {
                    return
                }
                elapsed = deadline
                guard let self,
                      let scrollView,
                      self.followUpGeneration == taskGeneration,
                      self.scrollViewGeneration == scrollGeneration,
                      self.scrollView === scrollView else {
                    return
                }
                self.performScrollToBottom(
                    animated: false,
                    force: force,
                    skipIfUserInteracting: true,
                    ensureLayout: false
                )
            }
            guard let self,
                  self.followUpGeneration == taskGeneration,
                  self.scrollViewGeneration == scrollGeneration else {
                return
            }
            self.followUpTask = nil
        }
    }

    @discardableResult
    private func performScrollToBottom(
        animated: Bool,
        force: Bool,
        skipIfUserInteracting: Bool = false,
        ensureLayout: Bool = false,
        explicit: Bool = false,
        glide: Bool = false
    ) -> Bool {
        guard !isAutomaticFollowingSuspended,
              let scrollView else {
            return false
        }

        // 流式跟随校正不 teleport：交给列表协调器的滑行时钟匀速追底。
        // 2026-09-20 帧级探针实测这条校正路径会在滑行刚抬起 distance-from-bottom
        // 的那一帧把 offset 一次性打回真底（单帧 +819pt），就是"往下挤"的写者。
        if glide,
           let coordinator = (scrollView as? UICollectionView)?.dataSource as? PreparedConversationList.Coordinator {
            coordinator.startGlide()
            return true
        }

        if !explicit && (isDirectInteractionActive
            || scrollView.isTracking
            || scrollView.isDragging
            || scrollView.isDecelerating
            || scrollView.panGestureRecognizer.state == .began
            || scrollView.panGestureRecognizer.state == .changed) {
            if skipIfUserInteracting {
                cancelFollowUpScrolls()
            }
            // Even a forced layout correction must not steal a live gesture.
            // The observer will request a new correction after interaction
            // only when automatic following still owns the position.
            return false
        }

        if force {
            // Removing a running animation is enough to make the next offset
            // authoritative. Re-applying the same offset on every stream
            // tick also generates needless UIKit/SwiftUI work.
            scrollView.layer.removeAllAnimations()
        }

        // Content size is already updated by the time the display-link
        // observer reports a change. Avoid forcing a synchronous SwiftUI
        // layout for every 0.75pt correction; if the size is still stale,
        // the next display-link pass will retry. The one explicit initial
        // request after sending/switching a session may opt into layout.
        if ensureLayout {
            let layoutSignpost = PresentationDiagnostics.begin("scroll.layout")
            scrollView.superview?.layoutIfNeeded()
            scrollView.layoutIfNeeded()
            PresentationDiagnostics.end("scroll.layout", id: layoutSignpost)
        }

        guard Self.hasUsableViewport(
            scrollView,
            requireWindow: ensureLayout
        ) else {
            PresentationDiagnostics.event("scroll.viewport.unusable")
            return false
        }

        let targetY = Self.bottomContentOffsetY(in: scrollView)
        guard targetY.isFinite else {
            return false
        }

        let resolvedTargetY = ensureLayout
            ? Self.bottomContentOffsetY(in: scrollView)
            : targetY
        guard resolvedTargetY.isFinite else {
            return false
        }

        let targetOffset = CGPoint(x: scrollView.contentOffset.x, y: resolvedTargetY)
        guard abs(scrollView.contentOffset.y - targetOffset.y) > 0.5 else {
            return true
        }

        PresentationDiagnostics.event("scroll.offsetApplied")

        if animated {
            if explicit { explicitAnimationInFlight = true }
            let animationGeneration = explicitAnimationGeneration
            UIView.animate(
                withDuration: 0.18,
                delay: 0,
                options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut]
            ) {
                FollowGapDiagnostics.label(explicit ? "scrollToBottomButton" : "scrollToBottomAnimated")
                scrollView.setContentOffset(targetOffset, animated: false)
            } completion: { [weak self] _ in
                guard let self, self.explicitAnimationGeneration == animationGeneration else { return }
                self.explicitAnimationInFlight = false
            }
        } else {
            FollowGapDiagnostics.label(ensureLayout ? "scrollToBottomInitial" : (force ? "scrollToBottomForced" : "scrollToBottom"))
            scrollView.setContentOffset(targetOffset, animated: false)
        }
        return true
    }
}

struct ChatScrollObserver: UIViewRepresentable {
    let controller: ChatScrollController
    let onMetricsChange: (ChatScrollMetrics) -> Void

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.isUserInteractionEnabled = false
        context.coordinator.scheduleAttach(from: view)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.controller = controller
        context.coordinator.onMetricsChange = onMetricsChange
        context.coordinator.scheduleAttach(from: uiView)
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        coordinator.detach(from: uiView)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(controller: controller, onMetricsChange: onMetricsChange)
    }

    @MainActor
    final class Coordinator: NSObject {
        weak var controller: ChatScrollController?
        var onMetricsChange: (ChatScrollMetrics) -> Void
        private let ownerID = UUID()
        private weak var scrollView: UIScrollView?
        private var displayLink: CADisplayLink?
        private var isMetricsUpdateScheduled = false
        private var attachRequestTask: Task<Void, Never>?
        private var attachRequestGeneration: UInt64 = 0
        private weak var observerView: UIView?
        private var attachRetryTask: Task<Void, Never>?
        private var interactionEndTask: Task<Void, Never>?
        /// Invalidates delayed post-gesture metrics work independently from
        /// the Task handle. Cancellation can race with a task that has just
        /// resumed, so an old task must not publish metrics or clear the
        /// handle belonging to a newer gesture.
        private var interactionEndTaskGeneration: UInt64 = 0
        private var lastDistanceFromBottom: CGFloat?
        private var lastContentOffsetY: CGFloat?
        private var lastIsUserInteracting: Bool?
        private var lastIsDraggingTowardOlderMessages: Bool?
        private var lastDidUserRearmAtBottom: Bool?
        private var lastDidUserEndInteractionAtTrueBottom: Bool?
        private var lastIsAutomaticFollowingSuspended: Bool?
        private var lastIsPastContentBottom: Bool?
        private var lastContentHeight: CGFloat?
        private var lastBoundsHeight: CGFloat?
        private var lastAdjustedContentInset: UIEdgeInsets?
        private var gestureStartContentOffsetY: CGFloat?
        private var isDraggingTowardOlderMessages = false
        private var didMoveTowardNewerMessagesDuringInteraction = false
        private var reachedBottomAfterMovingTowardNewerMessages = false
        /// Set directly by the pan recognizer. A very fast gesture can begin
        /// and end between two display-link samples, so the previous
        /// frame-to-frame interaction inference is not sufficient.
        private var interactionEndPending = false
        private var interactionEndNeedsDelivery = false
        private var observedExplicitScrollRevision: UInt64 = 0

        init(
            controller: ChatScrollController,
            onMetricsChange: @escaping (ChatScrollMetrics) -> Void
        ) {
            self.controller = controller
            self.onMetricsChange = onMetricsChange
        }

        func scheduleAttach(from view: UIView) {
            if observerView === view {
                if let attachedScrollView = scrollView,
                   enclosingScrollView(for: view) === attachedScrollView {
                    // Streaming updates call updateUIView frequently. The
                    // existing bridge is still valid, so only request a
                    // metrics pass instead of creating/cancelling a Task on
                    // every snapshot.
                    scheduleMetricsUpdate()
                    return
                }
                if attachRequestTask != nil || attachRetryTask != nil {
                    return
                }
            }
            observerView = view
            attachRequestGeneration &+= 1
            let requestGeneration = attachRequestGeneration
            attachRequestTask?.cancel()
            attachRetryTask?.cancel()
            attachRequestTask = Task { @MainActor [weak self, weak view] in
                await Task.yield()
                guard let self,
                      let view,
                      self.attachRequestGeneration == requestGeneration,
                      self.observerView === view else {
                    return
                }
                self.attachRequestTask = nil
                self.attach(from: view, requestGeneration: requestGeneration)
            }
        }

        private func attach(
            from view: UIView,
            requestGeneration: UInt64? = nil
        ) {
            if let requestGeneration,
               requestGeneration != attachRequestGeneration {
                return
            }
            guard observerView === view else {
                return
            }

            guard let scrollView = enclosingScrollView(for: view) else {
                scheduleAttachRetry(from: view)
                return
            }

            attachRetryTask?.cancel()
            attachRetryTask = nil

            guard self.scrollView !== scrollView else {
                scheduleMetricsUpdate()
                return
            }

            stopObservingScrollView()
            self.scrollView = scrollView
            controller?.attach(scrollView, ownerID: ownerID)
            scrollView.panGestureRecognizer.addTarget(self, action: #selector(handlePanGesture(_:)))
            startDisplayLink()
            scheduleMetricsUpdate()
        }

        func detach(from view: UIView? = nil) {
            if let view,
               observerView !== view {
                // SwiftUI can dismantle an older representable after a new
                // one has already scheduled attachment on this coordinator.
                // The late teardown must not detach the new scroll view.
                return
            }
            attachRequestGeneration &+= 1
            attachRequestTask?.cancel()
            attachRequestTask = nil
            observerView = nil
            stopObservingScrollView()
        }

        private func stopObservingScrollView() {
            interactionEndTaskGeneration &+= 1
            attachRetryTask?.cancel()
            attachRetryTask = nil
            interactionEndTask?.cancel()
            interactionEndTask = nil
            if let scrollView {
                scrollView.panGestureRecognizer.removeTarget(self, action: #selector(handlePanGesture(_:)))
            }
            controller?.detach(scrollView, ownerID: ownerID)
            displayLink?.invalidate()
            displayLink = nil
            scrollView = nil
            lastDistanceFromBottom = nil
            lastContentOffsetY = nil
            lastIsUserInteracting = nil
            lastIsDraggingTowardOlderMessages = nil
            lastDidUserRearmAtBottom = nil
            lastIsAutomaticFollowingSuspended = nil
            lastIsPastContentBottom = nil
            lastContentHeight = nil
            lastBoundsHeight = nil
            lastAdjustedContentInset = nil
            gestureStartContentOffsetY = nil
            isDraggingTowardOlderMessages = false
            didMoveTowardNewerMessagesDuringInteraction = false
            reachedBottomAfterMovingTowardNewerMessages = false
            interactionEndPending = false
            interactionEndNeedsDelivery = false
        }

        @objc private func handlePanGesture(_ recognizer: UIPanGestureRecognizer) {
            switch recognizer.state {
            case .began:
                // A new gesture takes ownership immediately. Invalidate the
                // previous post-gesture metrics task before cancelling it so
                // a task that has just resumed cannot enqueue work for the
                // new interaction or clear its handle later.
                interactionEndTaskGeneration &+= 1
                interactionEndTask?.cancel()
                interactionEndTask = nil
                controller?.beginDirectInteraction()
                gestureStartContentOffsetY = scrollView?.contentOffset.y
                isDraggingTowardOlderMessages = false
                didMoveTowardNewerMessagesDuringInteraction = false
                reachedBottomAfterMovingTowardNewerMessages = false
                interactionEndPending = false
                interactionEndNeedsDelivery = false
            case .changed:
                if let scrollView {
                    let startOffsetY = gestureStartContentOffsetY
                        ?? scrollView.contentOffset.y
                    let movedTowardOlderContent = scrollView.contentOffset.y
                        < startOffsetY - 1
                    let fingerMovesTowardOlderContent = recognizer.translation(in: scrollView).y > 1
                    if movedTowardOlderContent || fingerMovesTowardOlderContent {
                        isDraggingTowardOlderMessages = true
                        controller?.suspendAutomaticFollowing()
                    }
                    if recognizer.velocity(in: scrollView).y > 1 {
                        didMoveTowardNewerMessagesDuringInteraction = false
                        reachedBottomAfterMovingTowardNewerMessages = false
                    } else if recognizer.velocity(in: scrollView).y < -1 {
                        // 慢速向上拖（累计位移朝新内容方向）也算“向底移动”，
                        // 避免用户慢慢拉到底后无法恢复自动跟随。
                        didMoveTowardNewerMessagesDuringInteraction = true
                    }
                }
            case .ended:
                if let scrollView {
                    let startOffsetY = gestureStartContentOffsetY
                        ?? scrollView.contentOffset.y
                    let translationY = recognizer.translation(in: scrollView).y
                    let velocityY = recognizer.velocity(in: scrollView).y
                    let movedTowardOlderContent = scrollView.contentOffset.y
                        < startOffsetY - 1
                    if movedTowardOlderContent
                        || translationY > 1
                        || velocityY > 1 {
                        isDraggingTowardOlderMessages = true
                        controller?.suspendAutomaticFollowing()
                    }
                    // Release direction wins over earlier cumulative translation.
                    if velocityY > 1 {
                        didMoveTowardNewerMessagesDuringInteraction = false
                        reachedBottomAfterMovingTowardNewerMessages = false
                    } else if velocityY < -1 {
                        didMoveTowardNewerMessagesDuringInteraction = true
                    }
                    // 2026-09-26：不再在这里记"松手瞬间是否在真底"。pan `.ended` 是
                    // **手指离开**，不是交互结束——甩到底时手指离开的那一刻还没到底；
                    // 而旧实现还要求"松手后偏移一动不动"，惯性一动就作废，真机上
                    // 结构不可达（技术原则第 23 条同一个坑第二次）。判定改由
                    // `scrollViewDidEndDragging(willDecelerate: false)` /
                    // `scrollViewDidEndDecelerating` 事件当场做，见
                    // `ChatScrollController.noteUserEndedInteractionAtTrueBottom()`。
                }
                interactionEndPending = true
                interactionEndNeedsDelivery = true
                controller?.endDirectInteraction()
                gestureStartContentOffsetY = nil
                schedulePostInteractionMetricsUpdates()
            case .cancelled, .failed:
                interactionEndPending = true
                interactionEndNeedsDelivery = true
                controller?.endDirectInteraction()
                gestureStartContentOffsetY = nil
                isDraggingTowardOlderMessages = false
                didMoveTowardNewerMessagesDuringInteraction = false
                reachedBottomAfterMovingTowardNewerMessages = false
                schedulePostInteractionMetricsUpdates()
            default:
                break
            }
            scheduleMetricsUpdate()
        }

        @objc private func displayLinkTick() {
            guard let scrollView else {
                return
            }

            controller?.retryExplicitScrollIfNeeded()

            let contentHeightChanged = lastContentHeight.map { abs($0 - scrollView.contentSize.height) > 0.5 } ?? true
            let boundsHeightChanged = lastBoundsHeight.map { abs($0 - scrollView.bounds.height) > 0.5 } ?? true
            let insetChanged = lastAdjustedContentInset.map { inset in
                abs(inset.top - scrollView.adjustedContentInset.top) > 0.5
                    || abs(inset.left - scrollView.adjustedContentInset.left) > 0.5
                    || abs(inset.bottom - scrollView.adjustedContentInset.bottom) > 0.5
                    || abs(inset.right - scrollView.adjustedContentInset.right) > 0.5
            } ?? true
            let contentOffsetChanged = lastContentOffsetY.map {
                abs($0 - scrollView.contentOffset.y) > 0.5
            } ?? true
            let panState = scrollView.panGestureRecognizer.state
            let isPanning = panState == .began || panState == .changed
            let isUserInteracting = scrollView.isTracking
                || scrollView.isDragging
                || scrollView.isDecelerating
                || isPanning
            let interactionStateChanged = lastIsUserInteracting.map {
                $0 != isUserInteracting
            } ?? true
            guard contentHeightChanged
                    || boundsHeightChanged
                    || insetChanged
                    || contentOffsetChanged
                    || interactionStateChanged
                    || interactionEndNeedsDelivery
                    || scrollView.isTracking
                    || scrollView.isDragging
                    || scrollView.isDecelerating else {
                return
            }

            controller?.preserveReadingPosition()
            sendMetrics(force: false)
        }

        private func startDisplayLink() {
            displayLink?.invalidate()
            let link = CADisplayLink(target: self, selector: #selector(displayLinkTick))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 2, maximum: 12, preferred: 8)
            link.add(to: .main, forMode: .common)
            displayLink = link
        }

        private func scheduleAttachRetry(from view: UIView) {
            attachRetryTask?.cancel()
            let requestGeneration = attachRequestGeneration
            attachRetryTask = Task { @MainActor [weak self, weak view] in
                do {
                    try await Task.sleep(nanoseconds: 50_000_000)
                } catch {
                    return
                }
                guard let self,
                      let view,
                      self.attachRequestGeneration == requestGeneration,
                      self.observerView === view else {
                    return
                }
                self.attachRetryTask = nil
                self.attach(from: view, requestGeneration: requestGeneration)
            }
        }

        private func schedulePostInteractionMetricsUpdates() {
            interactionEndTaskGeneration &+= 1
            let taskGeneration = interactionEndTaskGeneration
            interactionEndTask?.cancel()
            interactionEndTask = Task { @MainActor [weak self] in
                // Keep a short absolute schedule so a completed gesture does
                // not leave stale ownership metrics queued for over a second.
                var elapsed: UInt64 = 0
                for deadline: UInt64 in [100_000_000, 260_000_000] {
                    do {
                        try await Task.sleep(nanoseconds: deadline - elapsed)
                    } catch {
                        return
                    }
                    elapsed = deadline
                    guard let self,
                          self.interactionEndTaskGeneration == taskGeneration else {
                        return
                    }
                    self.scheduleMetricsUpdate()
                }
                guard let self,
                      self.interactionEndTaskGeneration == taskGeneration else {
                    return
                }
                self.interactionEndTask = nil
            }
        }

        private func scheduleMetricsUpdate() {
            guard !isMetricsUpdateScheduled else {
                return
            }

            isMetricsUpdateScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else {
                    return
                }
                self.isMetricsUpdateScheduled = false
                // Representable updates are frequent during streaming. The
                // display-link and gesture paths already invalidate metrics
                // when content, offset, or interaction ownership changes;
                // use the normal deduplicating path here so an unchanged
                // SwiftUI update cannot feed a state/layout loop.
                self.sendMetrics(force: false)
            }
        }

        private func sendMetrics(force: Bool) {
            guard let scrollView else {
                return
            }

            controller?.retryPendingInitialScrollIfNeeded()
            controller?.retryExplicitScrollIfNeeded()
            let explicitRevision = controller?.explicitScrollRevision ?? 0
            if explicitRevision != observedExplicitScrollRevision {
                observedExplicitScrollRevision = explicitRevision
                isDraggingTowardOlderMessages = false
                didMoveTowardNewerMessagesDuringInteraction = false
                reachedBottomAfterMovingTowardNewerMessages = false
                interactionEndPending = false
                interactionEndNeedsDelivery = false
            }
            PresentationDiagnostics.event("scroll.metrics", value: force ? 1 : 0)

            let bottomOffsetY = ChatScrollController.bottomContentOffsetY(in: scrollView)
            let contentOffsetY = scrollView.contentOffset.y
            let distanceFromBottom = max(0, bottomOffsetY - scrollView.contentOffset.y)
            let isPastContentBottom = scrollView.contentOffset.y > bottomOffsetY + 8
            let contentHeight = scrollView.contentSize.height
            let boundsHeight = scrollView.bounds.height
            let adjustedContentInset = scrollView.adjustedContentInset
            let panState = scrollView.panGestureRecognizer.state
            let isPanning = panState == .began || panState == .changed
            let isUserInteracting = scrollView.isTracking
                || scrollView.isDragging
                || scrollView.isDecelerating
                || isPanning
            let isAutomaticFollowingSuspended = controller?.isAutomaticFollowingSuspended
                ?? false
            let isAtPhysicalBottom = distanceFromBottom
                <= ChatScrollController.physicalBottomRearmDistance
                || isPastContentBottom
            let interactionJustEnded = interactionEndPending
                || (lastIsUserInteracting == true && !isUserInteracting)
            let geometryUnchanged = lastContentHeight.map { abs($0 - contentHeight) < 0.5 } == true
                && lastBoundsHeight.map { abs($0 - boundsHeight) < 0.5 } == true
                && lastAdjustedContentInset == adjustedContentInset
            if !geometryUnchanged { reachedBottomAfterMovingTowardNewerMessages = false }
            let advancedTowardBottom = lastContentOffsetY.map { contentOffsetY > $0 + 0.5 } == true
            if didMoveTowardNewerMessagesDuringInteraction,
               geometryUnchanged, advancedTowardBottom,
               isAtPhysicalBottom,
               isUserInteracting || interactionJustEnded {
                reachedBottomAfterMovingTowardNewerMessages = true
            }
            let didUserRearmAtBottom = !isUserInteracting
                && isAtPhysicalBottom
                && reachedBottomAfterMovingTowardNewerMessages
            // 2026-09-26：判定改由事件驱动——交互真正结束的那一刻当场量 0.75pt 真底，
            // 这里只负责把结果送出去。**非破坏性读取**：下面的去重判断可能让本帧不推送，
            // 若在此处就清除，信号会丢；清除放在真正推送之后。新手势 `.began` 经
            // `beginDirectInteraction()` 作废它，所以不会跨手势复用。
            let didUserEndInteractionAtTrueBottom = !isUserInteracting
                && controller?.hasPendingTrueBottomRearm == true

            if !force,
               let lastDistanceFromBottom,
               let lastContentOffsetY,
               let lastIsUserInteracting,
               let lastIsDraggingTowardOlderMessages,
               let lastDidUserRearmAtBottom,
               let lastDidUserEndInteractionAtTrueBottom,
               let lastIsAutomaticFollowingSuspended,
               let lastIsPastContentBottom,
               let lastContentHeight,
               let lastBoundsHeight,
               let lastAdjustedContentInset,
               abs(lastDistanceFromBottom - distanceFromBottom) < 0.5,
               abs(lastContentOffsetY - contentOffsetY) < 0.5,
               abs(lastContentHeight - contentHeight) < 0.5,
               abs(lastBoundsHeight - boundsHeight) < 0.5,
               abs(lastAdjustedContentInset.top - adjustedContentInset.top) < 0.5,
               abs(lastAdjustedContentInset.left - adjustedContentInset.left) < 0.5,
               abs(lastAdjustedContentInset.bottom - adjustedContentInset.bottom) < 0.5,
               abs(lastAdjustedContentInset.right - adjustedContentInset.right) < 0.5,
               lastIsUserInteracting == isUserInteracting,
               lastIsDraggingTowardOlderMessages == isDraggingTowardOlderMessages,
               lastDidUserRearmAtBottom == didUserRearmAtBottom,
               lastDidUserEndInteractionAtTrueBottom == didUserEndInteractionAtTrueBottom,
               lastIsAutomaticFollowingSuspended == isAutomaticFollowingSuspended,
               lastIsPastContentBottom == isPastContentBottom,
               !interactionEndNeedsDelivery {
                return
            }

            lastDistanceFromBottom = distanceFromBottom
            lastContentOffsetY = contentOffsetY
            lastIsUserInteracting = isUserInteracting
            lastIsDraggingTowardOlderMessages = isDraggingTowardOlderMessages
            lastDidUserRearmAtBottom = didUserRearmAtBottom
            lastDidUserEndInteractionAtTrueBottom = didUserEndInteractionAtTrueBottom
            lastIsAutomaticFollowingSuspended = isAutomaticFollowingSuspended
            lastIsPastContentBottom = isPastContentBottom
            lastContentHeight = contentHeight
            lastBoundsHeight = boundsHeight
            lastAdjustedContentInset = adjustedContentInset

            onMetricsChange(
                ChatScrollMetrics(
                    distanceFromBottom: distanceFromBottom,
                    contentOffsetY: contentOffsetY,
                    isPastContentBottom: isPastContentBottom,
                    isUserInteracting: isUserInteracting,
                    isDraggingTowardOlderMessages: isDraggingTowardOlderMessages,
                    didUserRearmAtBottom: didUserRearmAtBottom,
                    isAutomaticFollowingSuspended: isAutomaticFollowingSuspended,
                    isMovingTowardNewerMessages: didMoveTowardNewerMessagesDuringInteraction,
                    didUserEndInteractionAtTrueBottom: didUserEndInteractionAtTrueBottom
                )
            )

            // 信号已送达才消费。上面去重 return 的那些帧不消费，留到真正推送为止，
            // 否则一次 8Hz 采样错拍就会把这个事件吃掉。
            if didUserEndInteractionAtTrueBottom {
                controller?.clearPendingTrueBottomRearm()
            }
            interactionEndNeedsDelivery = false
            if !isUserInteracting {
                didMoveTowardNewerMessagesDuringInteraction = false
                reachedBottomAfterMovingTowardNewerMessages = false
                if interactionEndPending {
                    interactionEndPending = false
                    isDraggingTowardOlderMessages = false
                }
            }
        }

        private func enclosingScrollView(for view: UIView) -> UIScrollView? {
            var current = view.superview
            while let candidate = current {
                if let scrollView = candidate as? UIScrollView {
                    return scrollView
                }
                current = candidate.superview
            }
            return nil
        }
    }
}
