import SwiftUI
import UIKit
import WebKit

struct ConversationLoadingPlan: Sendable {
    static let fullPreparationByteLimit = 20_000_000
    static let initialMessageCount = 12
    let storageBytes: Int
    let rowKeys: [UUID: String]
    var preparesWholeConversation: Bool { storageBytes <= Self.fullPreparationByteLimit }

    /// Count stored content, including inactive versions, without counting Base64
    /// expansion or disposable rendering caches. No image decoding runs here.
    static func make(_ session: ChatSession) async -> Self {
        let task = Task.detached(priority: .userInitiated) {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            var assets: [String: Int] = [:]
            var keys: [UUID: String] = [:]
            func stripAttachment(_ value: ChatAttachment) -> ChatAttachment {
                assets["attachment:\(value.contentDigest)"] = max(0, value.byteCount)
                var copy = value; copy.base64Data = ""
                return copy
            }
            func stripImage(_ value: String?, digest: String) {
                guard let value, value.hasPrefix("data:"), let comma = value.firstIndex(of: ",") else { return }
                let payload = value[value.index(after: comma)...]
                let padding = payload.hasSuffix("==") ? 2 : (payload.hasSuffix("=") ? 1 : 0)
                assets["generated:\(digest)"] = max(0, payload.utf8.count / 4 * 3 - padding)
            }
            func stripMessage(_ message: ChatMessage) -> ChatMessage {
                guard !Task.isCancelled else { return ChatMessage(role: message.role, text: "") }
                var copy = message
                stripImage(copy.imageDataURL, digest: message.imageDataURLDigest)
                copy.imageDataURL = nil
                copy.attachments = copy.attachments.map(stripAttachment)
                for i in copy.userVariants.indices {
                    copy.userVariants[i].attachments = copy.userVariants[i].attachments.map(stripAttachment)
                    copy.userVariants[i].continuationMessages = copy.userVariants[i].continuationMessages.map(stripMessage)
                }
                for i in copy.assistantVariants.indices {
                    stripImage(copy.assistantVariants[i].imageDataURL,
                        digest: message.assistantVariants[i].imageDataURLDigest)
                    copy.assistantVariants[i].imageDataURL = nil
                    copy.assistantVariants[i].continuationMessages = copy.assistantVariants[i].continuationMessages.map(stripMessage)
                }
                return copy
            }
            var copy = session
            copy.messages = session.messages.map { message in
                let stripped = stripMessage(message)
                let identity = message.imageDataURLDigest + message.attachments.map(\.contentDigest).joined()
                let data = (try? encoder.encode(stripped)) ?? Data()
                keys[message.id] = PresentationArchiveStore.digest(data + Data(identity.utf8))
                return stripped
            }
            let metadata = (try? encoder.encode(copy).count) ?? Self.fullPreparationByteLimit + 1
            return Self(storageBytes: metadata + assets.values.reduce(0, +), rowKeys: keys)
        }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }
}

@MainActor
final class PreparedConversationPresentation: ObservableObject {
    let activity = ChatPresentationActivity()
    struct Entry: Equatable { var height: CGFloat; var ready: Bool }
    struct Position { let id: UUID; let offsetWithinMessage: CGFloat }
    @Published private(set) var revision = 0
    private(set) var sessionID: UUID?
    private(set) var entries: [UUID: Entry] = [:]
    private var pending: [UUID: Entry] = [:]
    var priorityIDs: [UUID] = []
    var initialPosition: Position?
    var capturePosition: (() -> Position?)?
    var isInteracting: (() -> Bool)?
    var isLayoutReady: (() -> Bool)?
    weak var captureOwner: AnyObject?
    var isPreparing = false
    var generation: UInt64 = 0

    func reset(session: ChatSession, position: Position?) {
        generation &+= 1
        sessionID = session.id; initialPosition = position
        pending = [:]
        entries = Dictionary(uniqueKeysWithValues: session.messages.map {
            ($0.id, Entry(height: Self.estimate($0), ready: $0.isStreaming))
        })
        priorityIDs = []; isPreparing = true
        revision &+= 1
    }

    /// 第 166 条：画图卡片也先按每张 300 点估进去（量到了换成准的），超过 20MB 分批准备的对话里框也先留着。
    static func estimate(_ message: ChatMessage) -> CGFloat {
        // 第 337 条：子代理汇报只显示一行小字（正文是给主 AI 看的，不按正文长短估）。
        if message.subagentReport?.isReportOnly == true { return 28 }
        let lines = max(1, message.text.utf16.count / 32)
        return CGFloat(min(4000, 56 + lines * 23)) + CGFloat(message.attachments.count) * 210
            + CGFloat(message.widgetCallIDs.count) * 300
    }

    func stage(_ id: UUID, height: CGFloat) {
        guard height.isFinite, height > 0 else { return }
        pending[id] = Entry(height: ceil(height), ready: true)
    }

    func isReady(_ id: UUID) -> Bool { (pending[id] ?? entries[id])?.ready == true }

    func publish() {
        guard !pending.isEmpty else { return }
        entries.merge(pending) { _, new in new }
        pending = [:]
        revision &+= 1
    }

    func waitUntilMounted() async {
        var readyFrames = 0
        for _ in 0..<120 {
            guard await activity.waitUntilActive() else { return }
            do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
            readyFrames = isLayoutReady?() == true ? readyFrames + 1 : 0
            // 连续 3 次就绪才显示，加载画面结束时内容必须已经稳了。10-06 试过改成 2 次（早约 16ms）又退回
            // （用户：加载慢一点没事，别卡顿）。
            if readyFrames >= 3 { return }
        }
        PresentationDiagnostics.event("session.presentation.mountTimeout")
    }

    func waitForIdle() async -> Bool {
        guard await activity.waitUntilActive() else { return false }
        while isInteracting?() == true {
            do { try await Task.sleep(for: .milliseconds(60)) } catch { return false }
            guard await activity.waitUntilActive() else { return false }
        }
        return !Task.isCancelled
    }
}

@MainActor
enum ConversationRowHeightCache {
    struct Archive: Codable, Sendable { let height: CGFloat }
    private static var values: [String: CGFloat] = [:]
    private static var order: [String] = []
    private static var generation = 0

    static func clear() { values = [:]; order = []; generation += 1 }

    static func restore(_ key: String) async -> CGFloat? {
        if let value = values[key] { return value }
        let lease = generation
        let result = await Task.detached(priority: .utility) {
            PresentationArchiveStore.shared.read(Archive.self, kind: "row-height", key: key)?.height
        }.value
        if let result, !Task.isCancelled, lease == generation, result.isFinite, result > 0 {
            insert(result, key: key, persist: false); return result
        }
        return nil
    }

    static func insert(_ height: CGFloat, key: String, persist: Bool = true) {
        guard height.isFinite, height > 0 else { return }
        if values[key] == height { return }
        if values[key] == nil { order.append(key) }
        values[key] = height
        while order.count > 4096 { values.removeValue(forKey: order.removeFirst()) }
        if persist { PresentationArchiveStore.shared.write(Archive(height: height), kind: "row-height", key: key) }
    }
}

@MainActor
protocol PreparedRowViewportObserver: AnyObject {
    func preparedRowViewportDidChange(_ viewport: PreparedRowViewport)
}

/// 一个 cell 离视口有多近，用行内坐标表示，由列表在配置 cell 和每次滚动时更新。
///
/// 已完成的长回答据此只把视口附近的块真正排版，其余先放同高占位、空闲时再补齐
/// （2026-10-03 真机切换探针：底部长回答 120 个块在一次 apply 里全部上屏，卡 0.46 秒）。
/// 不是 ObservableObject：滚动时只通知登记过的观察者，不让整行 SwiftUI 重算。
@MainActor
final class PreparedRowViewport {
    nonisolated static let coordinateSpace = "preparedRow"
    /// 值得真正排版的范围（行内坐标）：可见区域上下各再加一屏。
    private(set) var window: ClosedRange<CGFloat>?
    /// 屏幕上真正看得见的范围（行内坐标）。
    private(set) var visible: ClosedRange<CGFloat>?
    /// 整个对话最底下两屏（行内坐标）。第 43 条（用户 10-14："无论如何最底下的一两屏留着"）：这里的块不因为预算扔掉。
    /// 和这一行不相交时也照样记，用的人自己比。
    private(set) var keep: ClosedRange<CGFloat>?
    private(set) var rowHeight: CGFloat = 0
    private(set) var rowWidth: CGFloat = 0
    weak var scrollView: UIScrollView?
    /// 这一行的 SwiftUI 宿主视图，坐标和行内坐标一样。第 43 条清图时按位置在它的图层里找块的图。
    weak var hostView: UIView?
    var isScrolling: Bool { scrollView.map { $0.isTracking || $0.isDecelerating } ?? false }
    /// 滚出屏幕的 cell 要等被复用时才清空，在那之前它的内容还活着；空闲补齐只给正在显示的 cell 做。
    var isDisplayed = false
    private struct WeakObserver { weak var value: PreparedRowViewportObserver? }
    private var observers: [WeakObserver] = []
    /// 这一行里的回答正文（带工具的回答一行有好几段），用来问"屏幕把字补完了没有"（2026-10-08，第 24 条）。
    /// 弱引用：行内容销毁时自然失效，不靠 onDisappear 清理；和观察者一样，`reset()` 不清。
    private struct WeakReveal { weak var model: StreamingRevealModel? }
    private var reveals: [WeakReveal] = []

    func noteReveal(_ model: StreamingRevealModel) {
        reveals.removeAll { $0.model == nil }
        if !reveals.contains(where: { $0.model === model }) { reveals.append(WeakReveal(model: model)) }
    }

    /// 这一行里还有回答正文没显示完。网络传完以后屏幕还要补一会儿字，列表在这期间照样先等一等再让这一行变矮
    /// （见 `Coordinator.pendingShrink`）。
    var isRevealing: Bool { reveals.contains { $0.model?.presentation.isPlaybackComplete == false } }

    /// 第 262 条：正文出字时自己先撑住不缩（`StreamingAnswerHeightHold`），撑满宽限才放。放的那一下已经等过宽限了，
    /// 列表直接提交、不再挡一回——再挡一回，格子比内容高，底下"生成中"和那排小图标又会往上缩 150ms。
    private var releasedHold: (amount: CGFloat, at: CFTimeInterval)?

    func noteReleasedHold(_ amount: CGFloat) { releasedHold = (amount, CACurrentMediaTime()) }

    /// 刚放过（0.3 秒内），而且这次变矮不比放的多：算已经等过了，用掉作废。
    func takeReleasedHold(covering drop: CGFloat) -> Bool {
        guard let hold = releasedHold, CACurrentMediaTime() - hold.at < 0.3 else { releasedHold = nil; return false }
        guard drop <= hold.amount + 1 else { return false }
        releasedHold = nil
        return true
    }

    func observe(_ observer: PreparedRowViewportObserver) {
        observers.removeAll { $0.value == nil || $0.value === observer }
        observers.append(WeakObserver(value: observer))
    }

    func remove(_ observer: PreparedRowViewportObserver) {
        observers.removeAll { $0.value == nil || $0.value === observer }
    }

    func update(window: ClosedRange<CGFloat>, visible: ClosedRange<CGFloat>, keep: ClosedRange<CGFloat>,
                rowHeight: CGFloat, rowWidth: CGFloat) {
        let moved = self.window.map {
            abs($0.lowerBound - window.lowerBound) > 1 || abs($0.upperBound - window.upperBound) > 1
        } ?? true
        self.window = window
        self.visible = visible
        self.keep = keep
        self.rowHeight = rowHeight
        self.rowWidth = rowWidth
        guard moved, !observers.isEmpty else { return }
        observers.removeAll { $0.value == nil }
        for observer in observers { observer.value?.preparedRowViewportDidChange(self) }
    }

    /// 不清观察者：同一行被立刻配回同一个 cell 时，SwiftUI 会保留原来的内容和状态，
    /// 清掉就再也收不到滚动通知了（2026-10-03 回归：跳回来后占位露在屏幕上）。
    /// 换成别的行时旧内容随之销毁，弱引用自然失效。
    func reset() {
        window = nil
        visible = nil
        keep = nil
        isDisplayed = false
    }
}

/// 一行用的宿主：SwiftUI 宿主和这一行的视口放在一起。平时一个格子一份，换行时清空重用；
/// 正在写的那一行（第 41 条）把它整份带走（`LiveRow`），格子换一份新的。
@MainActor
final class PreparedRowSlot {
    var controller: UIHostingController<AnyView>? { didSet { viewport.hostView = controller?.view } }
    let viewport = PreparedRowViewport()
    /// 现在装的是哪一行：同一行开始常驻时，正装着它的那一份直接交出去，内容不重建。
    var rowID: UUID?
}

/// 常驻的那一行还要不要"看不见也照常算"。行收掉之前先关上，内容消失时照常停表、停解析。
@MainActor
final class LiveRowKeepAlive {
    var isOn = true
}

/// 第 41 条（2026-10-10，用户："就正常的和平常一样计算就行 只是不显示了"）：正在生成的那一条回答，整行界面
/// （出字进度、解析、排版、量高度）不跟着格子走。滑出屏幕、格子要给别的行用时，这一行挪到窗口里一个看不见的
/// 地方（`LiveRows.park`）照常算，只是不画；再上屏时挪回格子，接着往下出，不重放。聊天被盖住时它在格子里照常算
///（ChatView 不让它跟着暂停）。换会话时它那一层列表留在后面（`ConversationLayers`），它照常在格子里算；
/// 列表被拆时收掉，见 `dismantleUIViewController`。
/// "正在生成"问 store（`ChatStore.isGeneratingAnswer`），不看列表手里那份消息：普通发送（不用工具）出字时不通知列表，
/// 那份一直是"等待"占位。
@MainActor
final class LiveRow {
    let id: UUID
    let sessionID: UUID
    let slot: PreparedRowSlot
    let keepAlive = LiveRowKeepAlive()
    /// 现在挂在哪个格子里；nil = 停在一边。
    weak var cell: PreparedMessageCell?
    /// 内容报上来的高度交给谁：挂进格子时由列表设好，停在一边时照用，所以列表里这一行的高度一直跟得上。
    var onHeight: ((CGFloat) -> Void)?
    private(set) var lastHeight: CGFloat?
    /// 不再生成的时刻。写完、屏幕补完字再过 3 秒才收掉：3 秒内重建会按"刚写完"再放一遍（`isRecentlyCompletedLiveAnswer`）。
    var finishedAt: CFTimeInterval?
    /// 这条回答还在不在生成。建这一行的列表从 ChatView 拿来（store 没了就当已经结束）。
    let isGenerating: (UUID) -> Bool

    init(id: UUID, sessionID: UUID, slot: PreparedRowSlot, isGenerating: @escaping (UUID) -> Bool) {
        self.id = id; self.sessionID = sessionID; self.slot = slot; self.isGenerating = isGenerating
    }

    func report(_ height: CGFloat) {
        lastHeight = height
        onHeight?(height)
    }
}

/// 常驻的行，按消息 id 找。
@MainActor
enum LiveRows {
    private static var rows: [UUID: LiveRow] = [:]
    private static weak var parking: UIView?
    /// 最近一次挂常驻行的那个窗口：格子离开时列表自己可能已经不在窗口里了，照样停到这里。
    static weak var window: UIWindow?
    private static var sweepTimer: Timer?

    static func row(_ id: UUID) -> LiveRow? { rows[id] }
    #if DEBUG
    static var regressionCount: Int { rows.count }
    #endif
    static func rows(in sessionID: UUID) -> [LiveRow] { rows.values.filter { $0.sessionID == sessionID } }

    static func begin(_ id: UUID, sessionID: UUID, slot: PreparedRowSlot,
                      isGenerating: @escaping (UUID) -> Bool) -> LiveRow {
        let row = LiveRow(id: id, sessionID: sessionID, slot: slot, isGenerating: isGenerating)
        rows[id] = row
        if sweepTimer == nil {
            sweepTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
                MainActor.assumeIsolated { sweep() }
            }
        }
        return row
    }

    /// 写完、屏幕补完字、又过了 3 秒：可以收掉了。
    static func isSettled(_ row: LiveRow, now: CFTimeInterval = CACurrentMediaTime()) -> Bool {
        guard let finishedAt = row.finishedAt else { return false }
        return now - finishedAt > 3 && !row.slot.viewport.isRevealing
    }

    /// 离开格子时：还要接着算的挪到一边，算完了的收掉。
    static func leave(_ row: LiveRow, window: UIWindow?) {
        if isSettled(row) { release(row) } else { park(row, in: window ?? Self.window) }
    }

    /// 挪到窗口里屏幕外的一个容器里：还在窗口里，SwiftUI 照常更新、量高度，只是看不见。没有窗口只能收掉。
    private static func park(_ row: LiveRow, in window: UIWindow?) {
        guard rows[row.id] === row, let window, let host = row.slot.controller else { release(row); return }
        let container: UIView
        if let parking, parking.window === window {
            container = parking
        } else {
            container = UIView(frame: CGRect(x: -100_000, y: 0, width: 1, height: 1))
            container.isUserInteractionEnabled = false
            container.accessibilityElementsHidden = true
            window.insertSubview(container, at: 0)
            parking = container
        }
        if host.parent != nil { host.willMove(toParent: nil); host.removeFromParent() }
        container.addSubview(host.view)
        host.view.frame.origin = .zero
    }

    static func release(_ row: LiveRow) {
        if rows[row.id] === row { rows[row.id] = nil }
        row.keepAlive.isOn = false
        row.cell?.forget(row)
        row.onHeight = nil
        if let host = row.slot.controller {
            host.rootView = AnyView(EmptyView())
            host.willMove(toParent: nil)
            host.view.removeFromSuperview()
            host.removeFromParent()
        }
        row.slot.controller = nil
        if rows.isEmpty { sweepTimer?.invalidate(); sweepTimer = nil }
    }

    /// 每秒一次：不再生成的（写完、停止、消息删了都算）记下时刻，之后补完字再过 3 秒，停在一边的收掉，
    /// 挂在格子里的等离开格子。停在一边的所在窗口没了或藏起来了（整个界面不在了）也收掉。
    /// 挂在格子里的不因为不在窗口里收（第 84 条，10-26 用户："我从浏览器回来就空白了对话"）：全屏浏览器是 UIKit 全屏弹出，
    /// 系统把下面的聊天页暂时拿出窗口，原来这里一秒内就收掉，格子里只剩换上的空的一份，回来是空白、写完也不回来。
    ///（SwiftUI 的 fullScreenCover——设置页、拍照——不拿出窗口，回归 `fullscreenCover` 里两种都试过。）
    /// 列表真被拆时由 `dismantleUIViewController` 收；格子没了（`cell` 是 weak）就算停在一边，下一轮这里收。
    static func sweep(now: CFTimeInterval = CACurrentMediaTime()) {
        for row in Array(rows.values) {
            let window = row.slot.controller?.view.window
            if row.cell == nil, window == nil || window?.isHidden == true { release(row); continue }
            if row.isGenerating(row.id) {
                row.finishedAt = nil
                row.keepAlive.isOn = true
            } else if row.finishedAt == nil {
                row.finishedAt = now
            }
            if isSettled(row, now: now) {
                row.keepAlive.isOn = false
                if row.cell == nil { release(row) }
            }
        }
    }
}

private struct LiveRowKeepAliveKey: EnvironmentKey {
    static let defaultValue: LiveRowKeepAlive? = nil
}

private struct PreparedRowViewportKey: EnvironmentKey {
    static let defaultValue: PreparedRowViewport? = nil
}

extension EnvironmentValues {
    /// 只有消息列表的 cell 里才有；离屏测高、截图等宿主里是 nil，块全部照常排版。
    var preparedRowViewport: PreparedRowViewport? {
        get { self[PreparedRowViewportKey.self] }
        set { self[PreparedRowViewportKey.self] = newValue }
    }

    /// 只有常驻的那一行（第 41 条）才有：开着时，它的内容看不见了也不停表、不停解析。
    var liveRowKeepAlive: LiveRowKeepAlive? {
        get { self[LiveRowKeepAliveKey.self] }
        set { self[LiveRowKeepAliveKey.self] = newValue }
    }
}

/// UIKit owns the scrolling trajectory and reuses whole message cells. SwiftUI
/// still renders the original message body, including all actions and state.
struct PreparedConversationList: UIViewControllerRepresentable {
    let session: ChatSession
    @ObservedObject var presentation: PreparedConversationPresentation
    let scrollController: ChatScrollController
    var isPresentationActive: Bool = true
    /// 第 41 条：每个对话一层列表，这一层是不是现在显示的那层。藏在后面的不响应点状态栏回到顶部，读屏也读不到。
    var isShownLayer: Bool = true
    let row: (Int, ChatMessage) -> AnyView
    let footer: AnyView
    let hasFooter: Bool
    let rowRevision: String
    /// 第 94 条：会让一行"结构"变的界面状态（思考框开合）。和工具步骤一起看这一行是不是真变了，见 `Coordinator.rowShapeChanged`。
    var rowShapeRevision: String = ""
    let onMetrics: (ChatScrollMetrics) -> Void
    let onTap: () -> Void
    /// 第 157 条：长按一行出的菜单项（按消息 ID 现查，正在写的那条也是最新的）。ChatView 给。
    var messageMenu: ((UUID) -> [UIMenuElement])? = nil
    /// 第 41 条：这条回答是不是正在生成的那一条（`ChatStore.isGeneratingAnswer`）。ChatView 给（它有 store）：
    /// 普通发送时出字不通知列表，列表手里那份消息一直是"等待"占位，所以开始常驻、写完收掉都按这里。
    var isGeneratingAnswer: ((UUID) -> Bool)? = nil

    func makeUIViewController(context: Context) -> PreparedMessageListController {
        SessionSwitchDiagnostics.count(.listCreated, sessionID: session.id)
        let result = PreparedMessageListController()
        context.coordinator.connect(result)
        return result
    }
    func updateUIViewController(_ controller: PreparedMessageListController, context: Context) {
        context.coordinator.update(self)
    }
    static func dismantleUIViewController(_ controller: PreparedMessageListController, coordinator: Coordinator) {
        SessionSwitchDiagnostics.count(.listDismantled, sessionID: coordinator.parent.session.id)
        let capturedPosition = coordinator.parent.presentation.captureOwner === coordinator
            ? coordinator.capturePosition() : nil
        coordinator.queuedHeightUpdate = nil
        FollowGapDiagnostics.detach(coordinator)
        coordinator.stopGlide(); coordinator.observer?.detach()
        controller.onResize = nil
        // 第 41 条：列表被拆（这一层被挤掉、排版环境变了要重新准备、聊天页整个不在了）时，这个会话的常驻行一并收掉，
        // 回来照旧重建。不挪到一边留着：一行挂进别的列表会被系统整个重建，从头再放（模拟器探针和实验，2026-10-10）。
        // 换会话不拆列表，见 ChatView 的 `ConversationLayers`。
        for case let cell as PreparedMessageCell in controller.collection.subviews {
            if let live = cell.takeLive() { LiveRows.release(live) }
        }
        if let shown = coordinator.displayedSessionID {
            for row in LiveRows.rows(in: shown) { LiveRows.release(row) }
        }
        for child in controller.children {
            child.willMove(toParent: nil); child.view.removeFromSuperview(); child.removeFromParent()
        }
        if coordinator.parent.presentation.captureOwner === coordinator {
            coordinator.parent.presentation.initialPosition = capturedPosition
                ?? coordinator.parent.presentation.initialPosition
            coordinator.parent.presentation.capturePosition = nil
            coordinator.parent.presentation.isInteracting = nil
            coordinator.parent.presentation.captureOwner = nil
            coordinator.parent.presentation.isLayoutReady = nil
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor
    final class Coordinator: NSObject, UICollectionViewDataSource, UICollectionViewDelegate, UICollectionViewDataSourcePrefetching {
        /// Time spent building row views (which runs the rich-text renderer) and
        /// how many times the cell was configured. Read only by the scroll-jank
        /// regression probe; the numbers say whether the cost of a newly visible
        /// message is in building its view or in mounting and laying it out.
        static var rowBuildMS: Double = 0
        static var rowBuildCount: Int = 0
        static var applyConfigureMS: Double = 0
        static var applyLayoutMS: Double = 0
        /// Wall-clock start of each `apply()`, so a slow frame in the layout
        /// probe can be attributed to list work rather than guessed at.
        static var applyTimestamps: [Double] = []
        /// How long each `apply()` took end to end.
        static var applyDurationsMS: [Double] = []
        /// (time, row id, height the hosted child just laid out at, height the
        /// collection layout had committed at that same moment). The difference
        /// is how many points the cell is drawing clipped, and the distance from
        /// `time` to the next `apply()` is how long that clip stays on screen.
        /// Read only by the frame-lag probe.
        static var heightEvents: [(time: Double, id: UUID, observed: CGFloat, committed: CGFloat)] = []
        /// 每次**向下**写贴底偏移的记录：时刻、点数、写入者。贴底跟随期间内容
        /// 只会长高，偏移只应向上；任何一条记录都直接对应用户看到的"整页先向下"。
        /// 用写入次数举证而不是帧采样——模拟器只有约 20fps，抓不到 30～50ms 的
        /// 塌陷，真机 60～120Hz 却每一次都画出来，所以探针"全绿"和真机"照旧"
        /// 可以同时成立（2026-09-20 复测教训）。
        static var followDownWrites: [(time: Double, points: CGFloat, source: String)] = []
        /// 每一次**提交高度发生变化**的归属：哪一行、从多少到多少、由哪个写入者
        /// 提出（correction=几何回调的增长、released=宽限到期的收缩、staged=
        /// presentation 条目、previous=沿用、fallback=兜底 100）。定位"谁把行高
        /// 改矮了"靠它，不靠推断。
        static var rowHeightCommits: [(time: Double, id: UUID, from: CGFloat, to: CGFloat, source: String)] = []
        /// 几何回调里每一次"上报高度比已提交的小"的判定现场：当时这一行是不是
        /// 流式行、是不是在准备期、有没有被宽限挡下。用来验证收缩宽限的前提
        /// 到底成不成立（2026-09-20 实测提交高度仍然下掉，说明前提有一处为假）。
        static var shrinkDecisions: [(time: Double, observed: CGFloat, committed: CGFloat,
            streaming: Bool, preparing: Bool, revealing: Bool, deferred: Bool)] = []
        static var configureCount = 0
        /// 一轮 `apply()` 的分段计时与行数。把一轮拆成"记账（对全部消息的遍历）/
        /// 布局表更新 / 重配可见 cell / layoutIfNeeded"四段，并记下这轮有多少行——
        /// O(全部消息数) 的账只有把行数一起记下才能证明它随会话长度线性增长，
        /// 也才能算出"每行每轮"的均摊成本（技术原则第 1 条要求拿数说话）。
        /// 只被 apply-cost 探针读取。
        static var applyRounds = 0
        static var applyRowCountSum = 0
        static var applyScanMS: Double = 0
        /// `applyScanMS` 的四段细分。加它们是因为 2026-09-27 第一轮基线只量到
        /// "记账 1.96µs/行/轮"这个总数，按第一性原理算不出这 2µs 花在哪
        /// （UUID 哈希约 25ns、字典插入约 50ns、结构体拷贝约 150ns，加起来只有一半），
        /// 与其猜不如直接分段量——同一轮里四段之和应当约等于 applyScanMS。
        static var applyDictBuildMS: Double = 0
        static var applyReadyLoopMS: Double = 0
        static var applyHeightsLoopMS: Double = 0
        static var applyChangedIDsMS: Double = 0
        static var applyLayoutUpdateMS: Double = 0
        /// `changedIDs` 那一趟做过的 `ChatMessage` 深比次数（上界：每轮每行一次）。
        static var applyMessageCompareCount = 0
        /// 只供隔离回归对拍与"这条路走到过没有"的核对，正式包无人读取。
        /// 2026-09-25 那批的教训：新增的恢复入口没有任何断言证明它被走到，
        /// 回归全绿也发现不了它结构上不可达。快路径同理——不记下来就无法证明
        /// "省掉了"不是因为"根本没走这条路"。
        private(set) var lastChangedIDs = Set<UUID>()
        /// 自 `regressionMarkChangedIDs()` 以来所有轮次报告过的"变了哪几行"的**并集**。
        /// 对拍要用并集而不是 lastChangedIDs：一次改动之后往往还会再跑几轮空转
        /// （高度回调、布局回调都会触发 apply），只看最后一轮必然读到空集，
        /// 断言会假红。
        private(set) var changedIDsSinceMark = Set<UUID>()
        func regressionMarkChangedIDs() { changedIDsSinceMark = [] }
        private(set) var lastHeights: [CGFloat] = []
        private(set) var lastScanWasPositional = false
        private(set) var positionalScanCount = 0
        private(set) var dictionaryScanCount = 0
        private(set) var readyFullScanCount = 0
        private(set) var readyNarrowScanCount = 0

        var parent: PreparedConversationList
        weak var controller: PreparedMessageListController?
        var observer: ChatScrollObserver.Coordinator?
        /// 跟随偏移的指数追踪：每帧把 contentOffset 向"当前真底"推进
        /// `1 - exp(-dt/tau)` 的比例。tau 45ms ⇒ 单次抬高约 135ms 收敛 95%；
        /// 连续抬高时速度近似恒定，不会一步一顿。2026-09-20 帧级矩阵实测旧行为
        /// 是每 400ms 把钉底视口 teleport 上千点（无思考纯正文最坏 2228pt），
        /// 读起来就是"不连贯/挤"；滑行把冲量摊成每帧几点的匀速上滚。
        private static let glideTau: CFTimeInterval = 0.045
        private var glideLink: CADisplayLink?
        private var glideLastTick: CFTimeInterval = 0
        private(set) var isGliding = false
        var displayedSessionID: UUID?
        var messages: [ChatMessage] = []
        var rowIDs: [UUID] = []
        var readyIDs = Set<UUID>()
        var pendingHeights: [UUID: CGFloat] = [:]
        /// 跟随探针用：每行 SwiftUI 最近一次报上来的自然高度（只在探针打开时写）。
        var followProbeObserved: [UUID: CGFloat] = [:]
        /// 流式行的**瞬时收缩**候选。块交接那一帧尾巴先把字交出去、新块还没排好，
        /// 行高会瞬时掉几百点；一旦提交，contentSize 缩水会把 UIScrollView 的
        /// offset 往下钳，下一帧行高恢复再弹回 —— 就是"先往下再往上"的挤动
        /// （2026-09-20 帧级矩阵：负步最大 -704pt）。这里先挂起，宽限期内行高
        /// 恢复即丢弃；收缩持续存在（真的折叠/替换）才提交。
        ///
        /// 2026-10-08（第 24 条）：几百点的那种是正文分页晚一轮更新造成的，已在源头改掉（分页和块列表同一次发布）；
        /// 剩下的是一段字从带符号的纯文字换成富文本时真的变短几十点，几毫秒后又被新字顶回去。宽限从"网络还在传"
        /// 延到"屏幕把字补完"（`PreparedRowViewport.isRevealing`）：网络一停、屏幕还在补字时没人挡，底部就上下跑。
        var pendingShrink: [UUID: (height: CGFloat, deadline: CFTimeInterval)] = [:]
        /// 第 262 条起正文自己撑住变矮也用这个时长（`StreamingAnswerHeightHold`）。
        static let shrinkGrace: CFTimeInterval = 0.15
        private static let shrinkGraceWhilePreparing: CFTimeInterval = 2.0
        /// 第 172 条（11-04 用户："输出结束后后面有一大块空白"、"app切到后台再切回来就好了"）：宽限到了由它叫一次重排，让变矮落地。
        /// 原来到期的变矮只在下一口字、下一次刷新或回到前台时顺手提交；回答结束那一下变矮以后再没有下一口，就一直挂着，
        /// 格子比内容高，下面空一大块。记着已经约好的那个时间，同一时间不重复约。
        private var shrinkCheckDeadline: CFTimeInterval?
        /// 第 94 条（10-27，用户："写一个豁免 就是这个思考内容骤变和svg出图情况下 可以立刻调整高度"）：上面这道挡是给
        /// 出字时的瞬时变矮的；思考写完开始调工具、前一轮思考收起，画图的框换成图，这些是真变矮，挡住了格子还是原来那么高、
        /// 内容已经缩了，屏幕上露出格子下面那片空白（录屏 1.4～2.5 秒）。所以每行记下"结构"（工具步骤的种类和状态、
        /// 思考框开合）和它最近一次变的时间，结构刚变过（半秒内）的变矮当场提交。
        private var rowShapes: [UUID: (shape: Int, changedAt: CFTimeInterval)] = [:]
        private static let shapeChangeWindow: CFTimeInterval = 0.5
#if DEBUG
        /// 回归对照用：关掉豁免，看原来那片空白还在不在。
        static var regressionShapeExemption = true
#endif
        var appliedRevision = -1
        var footerID = UUID()
        var rowWidth: CGFloat = 0
        var appliedEntries: [UUID: PreparedConversationPresentation.Entry] = [:]
        var appliedRowRevision = ""
        var isApplying = false
        /// 第 105 条保险：这一次主线程循环里因为行高变化当场重排了几次。
        private var heightRelayouts = HeightRelayoutBudget()
        private var heightUpdateSequence: UInt64 = 0
        fileprivate var queuedHeightUpdate: UInt64?
        var readingBaseline: VisibleAnchor?
        var baselineOffset: CGFloat?
        var baselineSize: CGSize?
        private(set) var isPresentationActive: Bool
        private var needsUpdateOnResume = false
        private var resumesGlide = false
        private(set) var unchangedResumeCount = 0

        final class VisibleAnchor {
            weak var view: UIView?
            let screenY: CGFloat
            let identity: UUID?
            init(view: UIView, screenY: CGFloat) {
                self.view = view; self.screenY = screenY
                identity = (view as? ChatReadingAnchorMarker.Marker)?.identity
            }
        }

        init(_ parent: PreparedConversationList) {
            self.parent = parent
            isPresentationActive = parent.isPresentationActive
        }

        func update(_ next: PreparedConversationList) {
            let wasActive = isPresentationActive
            parent = next
            controller?.setShownLayer(next.isShownLayer)
            isPresentationActive = next.isPresentationActive
            if !isPresentationActive {
                queuedHeightUpdate = nil
                if wasActive {
                    resumesGlide = isGliding
                    stopGlide()
                    observer?.detach()
                    parent.scrollController.cancelFollowUpScrolls()
                }
                parent.presentation.activity.setActive(false)
                return
            }
            parent.presentation.activity.setActive(true)
            if !wasActive {
                // Preserve both the cells and their exact layout. A visibility
                // change alone must not call apply/layoutIfNeeded or reloadData.
                let changed = needsUpdateOnResume || displayedSessionID != parent.session.id
                    || messages != parent.session.messages
                    || appliedRevision != parent.presentation.revision
                    || appliedRowRevision != parent.rowRevision
                    || rowIDs.count != messages.count + (parent.hasFooter ? 1 : 0)
                    || !pendingHeights.isEmpty || !pendingShrink.isEmpty
                if changed { scheduleUpdate() }
                else { if DevelopmentDiagnostics.records(.listLayout) { unchangedResumeCount += 1 } }
                if let controller { observer?.scheduleAttach(from: controller.observerMarker) }
                if resumesGlide, !parent.scrollController.isAutomaticFollowingSuspended { startGlide() }
                resumesGlide = false
            } else {
                scheduleUpdate()
            }
        }

        func connect(_ controller: PreparedMessageListController) {
            self.controller = controller
            controller.loadViewIfNeeded()
            controller.setShownLayer(parent.isShownLayer)
            let list = controller.collection
            list.dataSource = self; list.delegate = self; list.prefetchDataSource = self
            controller.onResize = { [weak self] in self?.scheduleUpdate() }
            list.didLayout = { [weak self] in
                // 2026-09-25：手势期不记阅读基线。`layoutSubviews` 每帧都会调到这里，
                // 而 recordReadingBaseline 要递归遍历所有可见 cell 的子树；旧代码靠
                // `updateTask != nil` 在手势期挡住它，09-24 删等待逻辑时把这道挡板一起
                // 删了 ⇒ 手指碰着时每帧多走一遍子树（真机报"微微变卡"）。
                // 基线在手势期本来也用不上（偏移一次都不写）。
                guard let self, self.isPresentationActive, !self.isApplying, self.pendingHeights.isEmpty,
                      self.parent.presentation.isInteracting?() != true else { return }
                self.recordReadingBaseline()
            }
            observer = ChatScrollObserver.Coordinator(controller: parent.scrollController, onMetricsChange: parent.onMetrics)
            if isPresentationActive { observer?.scheduleAttach(from: controller.observerMarker) }
            let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
            tap.cancelsTouchesInView = false; list.addGestureRecognizer(tap)
            parent.presentation.captureOwner = self
            parent.presentation.capturePosition = { [weak self] in self?.capturePosition() }
            parent.presentation.isInteracting = { [weak list, weak scroll = parent.scrollController] in
                guard let list else { return false }
                let pan = list.panGestureRecognizer.state
                return scroll?.isDirectInteractionActive == true
                    || list.isTracking || list.isDragging || list.isDecelerating
                    || pan == .began || pan == .changed
            }
            parent.presentation.isLayoutReady = { [weak self, weak list] in
                guard let self, let list else { return false }
                return list.window != nil && list.bounds.width > 0 && list.bounds.height > 0
                    && self.displayedSessionID == self.parent.session.id
                    && self.appliedRevision == self.parent.presentation.revision
                    && (self.parent.session.messages.last?.isStreaming == true || self.pendingHeights.isEmpty)
                    && !list.visibleCells.isEmpty
            }
        }

        @objc private func tapped() { parent.onTap() }

        func capturePosition() -> PreparedConversationPresentation.Position? {
            guard let controller else { return nil }
            return controller.layout.position(at: controller.collection.contentOffset.y)
        }

        private func captureVisibleAnchor() -> VisibleAnchor? {
            guard let controller, let window = controller.collection.window else { return nil }
            let viewport = controller.collection.bounds
            var candidates: [(UIView, CGRect)] = []
            func visit(_ view: UIView) {
                if let marker = view as? ChatReadingAnchorMarker.Marker,
                   marker.window != nil {
                    let rect = marker.convert(marker.bounds, to: controller.collection)
                    if rect.height > 0 && rect.intersects(viewport) { candidates.append((marker, rect)) }
                }
                view.subviews.forEach(visit)
            }
            controller.collection.visibleCells.forEach(visit)
            guard let candidate = candidates.min(by: { abs($0.1.minY - viewport.minY) < abs($1.1.minY - viewport.minY) }) else {
                return nil
            }
            let screenRect = candidate.0.convert(candidate.0.bounds, to: window)
            return VisibleAnchor(view: candidate.0, screenY: screenRect.minY)
        }

        private func recordReadingBaseline() {
            guard let list = controller?.collection else { return }
            readingBaseline = captureVisibleAnchor()
            baselineOffset = list.contentOffset.y
            baselineSize = list.bounds.size
        }

        private func resolve(_ anchor: VisibleAnchor, in list: UIView) -> UIView? {
            if let view = anchor.view, view.isDescendant(of: list) { return view }
            guard let id = anchor.identity else { return nil }
            func find(_ view: UIView) -> UIView? {
                if let marker = view as? ChatReadingAnchorMarker.Marker, marker.identity == id { return marker }
                for child in view.subviews { if let match = find(child) { return match } }
                return nil
            }
            return find(list)
        }

        /// 这一行的结构刚变过没有（见 `rowShapes`）。第一次看到只记下来。
        private func rowShapeChanged(_ id: UUID) -> Bool {
#if DEBUG
            guard Self.regressionShapeExemption else { return false }
#endif
            guard let message = parent.session.messages.last(where: { $0.id == id }) else { return false }
            var hasher = Hasher()
            hasher.combine(parent.rowShapeRevision)
            for segment in message.processSegments {
                hasher.combine(segment.id); hasher.combine(segment.kind); hasher.combine(segment.status)
            }
            let shape = hasher.finalize(), now = CACurrentMediaTime()
            guard let known = rowShapes[id] else {
                rowShapes[id] = (shape, -.infinity)
                return false
            }
            if known.shape != shape {
                rowShapes[id] = (shape, now)
                return true
            }
            return now - known.changedAt < Self.shapeChangeWindow
        }

        func scheduleUpdate() {
            guard !isApplying else { return }
            guard isPresentationActive else { needsUpdateOnResume = true; return }
            needsUpdateOnResume = false
            // 2026-09-20（清单第 3 项）：**同步**提交。旧路径要等
            // `Task.yield` + 下一个 display link，帧级探针实测这 1–2 跳让已经画好的
            // 内容被 cell 的 clipsToBounds 裁住中位 28.6ms / p90 95ms（中位 198pt、
            // 最大 674pt 看不见），提交那一刻整屏猛挪一下 —— 就是"往下挤／不连贯"。
            // 在同一次布局里提交，裁剪窗口收敛到 0 帧。
            //
            // 2026-09-24：手势期间走同一条同步路径，原来的 40ms 自旋 Task 删掉。
            // 高度照常落进布局，偏移一律不写（见 `apply()` 里的 `interacting`）。
            apply()
        }

        /// 行报高度以后的重排都走这里（第 105 条，10-29 手机上卡了至少 17 秒、复现不了）：系统报告里卡在一次画面提交里——
        /// 行报"高度变了"→ 当场重排整表（`apply` 里 `layoutIfNeeded`）→ 量格子又报高度变了……推测高度来回变、停不下来。
        /// 同一次主线程循环里当场重排超过上限，后面的高度留到下一次循环再排（`schedulePendingHeightUpdate`），
        /// 这次提交就能结束；正常一次循环只有几次。触发时记一条诊断（`RelayoutGuardDiagnostics`）。
        private func scheduleHeightUpdate() {
            let admitted = heightRelayouts.admit()
            if heightRelayouts.used == 1 {
                // 下一次主线程循环清零（这次提交没结束前轮不到它）。
                let sessionID = parent.session.id, messageCount = messages.count
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    if self.heightRelayouts.tripped {
                        RelayoutGuardDiagnostics.tripped(sessionID: sessionID, messageCount: messageCount,
                                                         relayouts: self.heightRelayouts.used)
                    }
                    self.heightRelayouts.reset()
                }
            }
            guard admitted else {
                schedulePendingHeightUpdate()
                return
            }
            scheduleUpdate()
        }

        /// 第 172 条：挂着的变矮里最早到期的那个，到期后叫一次重排（`apply` 里到期的会落地，没到期的再约下一个）。
        private func scheduleShrinkCheck() {
            guard let earliest = pendingShrink.values.map(\.deadline).min() else { return }
            if let scheduled = shrinkCheckDeadline, scheduled <= earliest { return }
            shrinkCheckDeadline = earliest
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0, earliest - CACurrentMediaTime()) + 0.01) { [weak self] in
                guard let self, self.shrinkCheckDeadline == earliest else { return }
                self.shrinkCheckDeadline = nil
                if !self.pendingShrink.isEmpty { self.scheduleUpdate() }
            }
        }

        /// Geometry can report a new height inside apply's layoutIfNeeded, where
        /// scheduleUpdate's reentrancy guard must not call apply recursively.
        /// Drain only those new heights after this pass; replaying every rejected
        /// layout notification would create an update loop with no new work.
        private func schedulePendingHeightUpdate() {
            guard isPresentationActive, !pendingHeights.isEmpty,
                  queuedHeightUpdate == nil, parent.presentation.captureOwner === self else { return }
            heightUpdateSequence &+= 1
            let ticket = heightUpdateSequence
            let sessionID = parent.session.id
            let generation = parent.presentation.generation
            queuedHeightUpdate = ticket
            FollowGapDiagnostics.mark("deferHop")
            DispatchQueue.main.async { [weak self] in
                guard let self, self.queuedHeightUpdate == ticket else { return }
                self.queuedHeightUpdate = nil
                guard self.parent.session.id == sessionID,
                      self.parent.presentation.generation == generation,
                      self.parent.presentation.captureOwner === self,
                      !self.pendingHeights.isEmpty else { return }
                self.scheduleUpdate()
            }
        }

        /// 钉底跟随的滑行时钟。每帧追"当前真底"，而不是 apply 时记下的旧目标：
        /// 内容在滑行期间继续长高也能平滑跟上。
        ///
        /// 步长 = min(指数平滑步, 速度上限)。第一版只有指数平滑（tau 45ms），实测
        /// 遇到 900pt 级单次提交时第一帧就吃掉 67%（-622pt），只是把 teleport 换了
        /// 个时间点；第二版上限 3000pt/s 又追不上 5570pt/s 的发布突发，积压出
        /// 600–1000pt 的隐藏延迟。读起来"挤"的不是速度而是**离散**（0,0,0,2228,0,0），
        /// 匀速快滚本身是顺的，所以上限放到 8000pt/s：60Hz 上约 133pt/帧、120Hz
        /// 约 66pt/帧的匀速上滚，只在超过 8000pt/s 的突发时才短暂积压。
        private static let glideMaxSpeed: CGFloat = 8_000

        func startGlide() {
            guard isPresentationActive, glideLink == nil, controller?.collection != nil else { return }
            let link = CADisplayLink(target: self, selector: #selector(glideTick))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            link.add(to: .main, forMode: .common)
            glideLink = link
            glideLastTick = CACurrentMediaTime()
            isGliding = true
            FollowGapDiagnostics.mark("glideStart")
        }

        func stopGlide() {
            if isGliding { FollowGapDiagnostics.mark("glideStop") }
            glideLink?.invalidate()
            glideLink = nil
            isGliding = false
        }

        @objc private func glideTick(_ link: CADisplayLink) {
            guard isPresentationActive, let list = controller?.collection, !isApplying else { return }
            guard parent.presentation.isInteracting?() != true,
                  !parent.scrollController.isAutomaticFollowingSuspended else {
                stopGlide(); return
            }
            // 流式结束即定格：剩余差距一次贴回，不再滑行。
            guard messages.last?.isStreaming == true else {
                let maximum = max(-list.adjustedContentInset.top,
                    list.contentSize.height - list.bounds.height + list.adjustedContentInset.bottom)
                if maximum - list.contentOffset.y > 0.5 {
                    FollowGapDiagnostics.label("glideEndSnap")
                    list.setContentOffset(CGPoint(x: 0, y: maximum), animated: false)
                }
                stopGlide()
                return
            }
            let now = CACurrentMediaTime()
            let dt = min(0.05, max(0, now - glideLastTick))
            glideLastTick = now
            let maximum = max(-list.adjustedContentInset.top,
                list.contentSize.height - list.bounds.height + list.adjustedContentInset.bottom)
            let current = list.contentOffset.y
            let diff = maximum - current
            guard diff > 0.5 else {
                // 内容收缩导致越过真底时直接贴回，然后收钟。
                if diff < -0.5 {
                    DevelopmentDiagnostics.append((CACurrentMediaTime(), -diff, "glide"), to: &Coordinator.followDownWrites, probe: .scrollGeometry)
                    FollowGapDiagnostics.label("glideOvershootSnap")
                    list.setContentOffset(CGPoint(x: 0, y: maximum), animated: false)
                }
                stopGlide()
                return
            }
            let alpha = 1 - exp(-dt / Self.glideTau)
            let step = min(diff * alpha, Self.glideMaxSpeed * CGFloat(dt))
            FollowGapDiagnostics.label("glide")
            list.setContentOffset(CGPoint(x: 0, y: current + step), animated: false)
        }

        private func apply() {
            guard isPresentationActive, let controller, parent.presentation.sessionID == parent.session.id,
                  controller.collection.bounds.width > 0 else { return }
            FollowGapDiagnostics.attach(self)
            // A synchronous pass consumes the same pending heights. Invalidate
            // its queued predecessor so that it cannot add a redundant pass or
            // clear a newer ticket produced by this pass.
            queuedHeightUpdate = nil
            // 2026-09-24（手势期只提交高度）：手指按在列表上时不再整轮跳过。旧行为
            // 是在这个 guard 里直接 return —— 揭示时钟照跑、几何回调照报，但
            // layout.update 不跑，cell 框冻结，clipsToBounds 把已经画好的新行裁掉，
            // 用户看到的就是"手指一碰字就冻住"。现在高度照常提交，**全部偏移写入
            // 让给手势**：不做锚点补偿、不启动滑行、不 setContentOffset。
            // 已知残留：手势期不补偿，所以上方行高变化仍会让眼前内容位移一点，
            // 松手后的第一轮 apply 会以最新可见内容为锚点吸收掉。
            let interacting = parent.presentation.isInteracting?() == true
            let applyProbe = SessionSwitchDiagnostics.stamp(parent.session.id)
            if interacting { SessionSwitchDiagnostics.count(.userInteractingApply, sessionID: parent.session.id) }
            isApplying = true
            let applyStarted = DevelopmentDiagnostics.start(.listLayout)
            if let applyStarted {
                DevelopmentDiagnostics.append(applyStarted.started, to: &Coordinator.applyTimestamps, probe: .listLayout)
            }
            defer {
                isApplying = false
                if let ms = DevelopmentDiagnostics.elapsed(applyStarted) {
                    DevelopmentDiagnostics.append(ms, to: &Coordinator.applyDurationsMS, probe: .listLayout)
                }
                SessionSwitchDiagnostics.end(.apply, applyProbe)
                schedulePendingHeightUpdate()
            }
            let list = controller.collection
            observer?.onMetricsChange = parent.onMetrics
            observer?.scheduleAttach(from: controller.observerMarker)
            let isNewSession = displayedSessionID != parent.session.id
            let scanStarted = DevelopmentDiagnostics.start(.listLayout)
            let previousMessages = messages
            let baselineMS = DevelopmentDiagnostics.elapsed(scanStarted) ?? 0
            messages = parent.session.messages
            let ids = messages.map(\.id) + (parent.hasFooter ? [footerID] : [])
            let structuralChange = rowIDs != ids || isNewSession
            // 2026-09-27（只算新的）：上一轮的消息**不再复制进字典**。
            //
            // 旧写法每轮 `Dictionary(uniqueKeysWithValues: messages.map { ($0.id, $0) })`：
            // N 次 ChatMessage 结构体拷贝（约 25 个字段，其中 6 个数组、4 个字符串，
            // 拷贝即二十几次原子引用计数）+ N 次 UUID 哈希 + N 次插入。探针实测这一段
            // **502ns/行/轮，占整段记账的 26%**。更贵的是它的用法：`oldMessages[id]`
            // 这个下标每次都会再拷一份 `ChatMessage?` 出来，就绪循环里一行拷两次、
            // "挑变了哪条"里再拷一次——那一段实测 **700ns/行/轮，占 36%**。
            //
            // 结构没变时 `rowIDs == ids`，即上一轮与本轮的 id 顺序逐位相同，所以按位置
            // 比即可，字典整个不必建；`previousMessages = messages` 只是数组的 COW
            // retain，O(1)。只有结构真变的那一轮（新会话、增删消息）才回退到字典——
            // 那一轮本来就要 reloadData，不是热路径。
            //
            // **判定口径一个字没改**：仍然是同一个 `ChatMessage` 深比，改的只是"怎么找到
            // 对照物"，所以不存在"内容变了但那格没刷新"这类新风险。
            let positional = !structuralChange && previousMessages.count == messages.count
            let dictStarted = DevelopmentDiagnostics.start(.listLayout)
            let oldMessages: [UUID: ChatMessage] = positional ? [:]
                : Dictionary(uniqueKeysWithValues: previousMessages.map { ($0.id, $0) })
            if let ms = DevelopmentDiagnostics.elapsed(dictStarted) { Coordinator.applyDictBuildMS += baselineMS + ms }
            /// 上一轮有没有这条消息。positional 时按位置判，零哈希零拷贝。
            func existedBefore(_ index: Int, id: UUID) -> Bool {
                positional ? index < previousMessages.count : oldMessages[id] != nil
            }
            /// 这条消息与上一轮相比是否变了（**不存在 ⇒ false**）。与旧写法
            /// `oldMessages[id].map({ $0 != message }) == true` 逐字等价。
            func changedSincePrevious(_ index: Int, id: UUID, _ message: ChatMessage) -> Bool {
                if positional {
                    return index < previousMessages.count && previousMessages[index] != message
                }
                guard let previous = oldMessages[id] else { return false }
                return previous != message
            }
            // "哪几行变了"提前到这里算：下面的就绪循环要用它把扫描范围从 N 行缩到
            // 真正变了的那几行。非 positional 分支保留旧口径 `oldMessages[id] != message`
            // ——不存在即算变了（新消息当然变了）。
            let changedIDsStarted = DevelopmentDiagnostics.start(.listLayout)
            var changedIndices: [Int] = []
            if positional {
                for index in messages.indices where previousMessages[index] != messages[index] {
                    changedIndices.append(index)
                }
            } else {
                for (index, message) in messages.enumerated() where oldMessages[message.id] != message {
                    changedIndices.append(index)
                }
            }
            let changedIDs = Set(changedIndices.map { messages[$0].id })
            if let ms = DevelopmentDiagnostics.elapsed(changedIDsStarted) { Coordinator.applyChangedIDsMS += ms }
            if DevelopmentDiagnostics.records(.listLayout) {
                Coordinator.applyMessageCompareCount += messages.count
                lastChangedIDs = Set(changedIDs.prefix(DevelopmentDiagnostics.sampleLimit))
                changedIDsSinceMark.formUnion(changedIDs.prefix(max(0, DevelopmentDiagnostics.sampleLimit - changedIDsSinceMark.count)))
                lastScanWasPositional = positional
                if positional { positionalScanCount += 1 } else { dictionaryScanCount += 1 }
            }
            let position = isNewSession ? parent.presentation.initialPosition : capturePosition()
            // 手势期强制不算跟随：偏移根本不写，位置归手指管。
            let followsBottom = !isNewSession && !interacting
                && !parent.scrollController.isAutomaticFollowingSuspended
            // Geometry notifications arrive after the hosted child has laid out.
            // Keep the last committed screen position, not that already-moved child.
            let canReuseBaseline = baselineOffset == list.contentOffset.y && baselineSize == list.bounds.size
            // 手势期不抓锚点：偏移不写，抓了也用不上，而 captureVisibleAnchor
            // 要遍历所有可见 cell 的子树，正好是按住时不该加的主线程负担。
            // 第 62 条：刚点了思考框的开合，先按点的那一头补（见 `ChatScrollController.pinAnchor`）。
            let pinned = !isNewSession && !followsBottom && !interacting
                ? parent.scrollController.pinnedAnchorView().map { VisibleAnchor(view: $0.view, screenY: $0.screenY) } : nil
            let visibleAnchor = !isNewSession && !followsBottom && !interacting
                ? pinned ?? (canReuseBaseline ? readingBaseline : nil) ?? captureVisibleAnchor() : nil
            if isNewSession {
                readyIDs = []; pendingHeights = [:]; pendingShrink = [:]; appliedEntries = [:]; rowShapes = [:]
            }
            var corrections = pendingHeights
            pendingHeights = [:]
            let shrinkNow = CACurrentMediaTime()
            // 宽限已到期、允许落地的真收缩。记下来是为了给下面的归属记录用。
            var releasedShrinks = Set<UUID>()
            for (id, shrink) in pendingShrink where shrinkNow > shrink.deadline || rowShapeChanged(id) {
                corrections[id] = shrink.height
                if DevelopmentDiagnostics.records(.scrollGeometry) { releasedShrinks.insert(id) }
                pendingShrink[id] = nil
            }
            scheduleShrinkCheck()
            let published = appliedRevision != parent.presentation.revision
            let lastIsStreaming = messages.last?.isStreaming == true
            let readyLoopStarted = DevelopmentDiagnostics.start(.listLayout)
            // readyIDs 只增不减（只有新会话才清空），所以只需要看"这一轮有没有可能新立
            // 起来"的行。对一条**没变**的消息，四个立起条件里：
            //   · `entries[id]?.ready` 只在 publish() 里变，而 publish 必然抬 revision
            //     ⇒ 那一轮 published 为真；
            //   · `isStreaming` 是消息自己的字段，它变了这条就落在 changedIndices 里；
            //   · 后两条本来就以"变了 / 新来的"为前提，而"新来的"必属结构变化。
            // 于是：既没发布、结构也没变时，只有 changedIndices 那几行需要看。
            // 实测这一段 335ns/行/轮，而流式期间几乎每轮都在白跑全部 N 行。
            func considerReady(_ index: Int) {
                let message = messages[index]
                if parent.presentation.entries[message.id]?.ready == true || message.isStreaming
                    || changedSincePrevious(index, id: message.id, message)
                    || (!existedBefore(index, id: message.id) && !parent.presentation.isPreparing) {
                    readyIDs.insert(message.id)
                }
            }
            if structuralChange || published {
                if DevelopmentDiagnostics.records(.listLayout) { readyFullScanCount += 1 }
                for index in messages.indices { considerReady(index) }
            } else {
                if DevelopmentDiagnostics.records(.listLayout) { readyNarrowScanCount += 1 }
                for index in changedIndices { considerReady(index) }
            }
            if let ms = DevelopmentDiagnostics.elapsed(readyLoopStarted) { Coordinator.applyReadyLoopMS += ms }
            let heightsLoopStarted = DevelopmentDiagnostics.start(.listLayout)
            // 试过"ids 逐位相同时按位置取上一轮高度、免掉每行一次 UUID 哈希"：
            // 2026-09-27 探针实测**反而变慢**（212 → 244ns/行/轮），因为多出来的
            // `committedIDs == ids` 那趟 O(N) 比对吃掉了省下的哈希。别再试第二次。
            var heights: [CGFloat] = []
            for id in ids {
                let previous = controller.layout.height(for: id)
                // `staged` 只在两种情况下真的会被读到：本轮有发布（entryChanged 可能为
                // 真），或这一行布局里还没有高度（previous == nil ⇒ 新行）。其余情况
                // candidate 在 `?? previous` 就短路了，staged 永远读不到，而读它要付一次
                // entries 的 UUID 哈希。
                let staged = (published || previous == nil)
                    ? parent.presentation.entries[id]?.height : nil
                let entryChanged = published && appliedEntries[id] != parent.presentation.entries[id]
                // corrections 绝大多数轮次是空的；空字典也照样要付一次
                // UUID 哈希，所以先判空再查，并且一行只查一次。
                let correction = corrections.isEmpty ? nil : corrections[id]
                let candidate = correction ?? (entryChanged ? staged : previous) ?? staged ?? previous ?? 100
                // 归属记录：谁把行高改成了多少。2026-09-20 复测靠它推翻了
                // "块交接塌陷被提交"的假设——流式期间提交高度一次都没有下掉，
                // 三次下掉全在 EOF 收尾（3.43/4.02/4.29s，流在 3.47s 结束）。
                if DevelopmentDiagnostics.records(.scrollGeometry), abs(candidate - (previous ?? candidate)) > 0.5 {
                    let source = releasedShrinks.contains(id) ? "released"
                        : (correction != nil ? "correction"
                        : (entryChanged ? "staged" : (previous == nil ? "fallback" : "previous")))
                    DevelopmentDiagnostics.append((shrinkNow, id, previous ?? -1, candidate, source), to: &Coordinator.rowHeightCommits, probe: .scrollGeometry)
                    FollowGapDiagnostics.height(lastMessage: id == messages.last?.id, from: previous ?? -1, to: candidate, source: source)
                }
                // 贴底时变矮也是这一帧落完（2026-10-12，第 40 条）：UIKit 在下面的 layoutIfNeeded 里把
                // 偏移钳到新底，底部贴住、上面的内容一下往下挪。2026-09-20 起这里按帧慢慢收（向下提交
                // 滤波，约 0.25 秒），收的时候行比里面的内容高，贴底时底下空着一块；用户："向下挪一下也
                // 不是不可以接受……只是不要空着一大块就行"。别再加回慢慢收。流式期间的瞬时塌陷仍由
                // pendingShrink 挡。
                heights.append(candidate)
            }
            if let ms = DevelopmentDiagnostics.elapsed(heightsLoopStarted) { Coordinator.applyHeightsLoopMS += ms }
            if DevelopmentDiagnostics.records(.listLayout) {
                lastHeights = heights.count <= DevelopmentDiagnostics.sampleLimit ? heights : Array(heights.prefix(DevelopmentDiagnostics.sampleLimit))
            }
            rowIDs = ids; displayedSessionID = parent.session.id
            appliedRevision = parent.presentation.revision
            appliedEntries = parent.presentation.entries
            let rowInputsChanged = appliedRowRevision != parent.rowRevision
            appliedRowRevision = parent.rowRevision
            rowWidth = max(1, min(860, list.bounds.width - MessageBubble.rowSideMargin * 2))
            if let ms = DevelopmentDiagnostics.elapsed(scanStarted) { Coordinator.applyScanMS += ms }
            if DevelopmentDiagnostics.records(.listLayout) { Coordinator.applyRounds += 1 }
            if DevelopmentDiagnostics.records(.listLayout) { Coordinator.applyRowCountSum += ids.count }
            UIView.performWithoutAnimation {
                let layoutUpdateStarted = DevelopmentDiagnostics.start(.listLayout)
                controller.layout.update(ids: ids, heights: heights, width: list.bounds.width,
                    trailingPadding: PreparedMessageLayout.trailingPadding(streaming: lastIsStreaming))
                if let ms = DevelopmentDiagnostics.elapsed(layoutUpdateStarted) { Coordinator.applyLayoutUpdateMS += ms }
                let configureStarted = DevelopmentDiagnostics.start(.listLayout)
                if structuralChange { list.reloadData() }
                else {
                    for path in list.indexPathsForVisibleItems {
                        guard let cell = list.cellForItem(at: path) as? PreparedMessageCell,
                              path.item < ids.count else { continue }
                        let id = ids[path.item]
                        if rowInputsChanged || changedIDs.contains(id) || cell.isReady != readyIDs.contains(id) || cell.rowWidth != rowWidth || id == footerID {
                            configure(cell, at: path)
                        }
                    }
                }
                if let ms = DevelopmentDiagnostics.elapsed(configureStarted) { Coordinator.applyConfigureMS += ms }
                let layoutStarted = DevelopmentDiagnostics.start(.listLayout)
                let offsetBeforeLayout = list.contentOffset.y
                let layoutProbe = SessionSwitchDiagnostics.stamp(parent.session.id)
                list.layoutIfNeeded()
                SessionSwitchDiagnostics.end(.layoutIfNeeded, layoutProbe)
                // contentSize 缩小时 UIKit 会在这次 layout 里自己把 offset 钳下来，
                // 不经过我们任何一次 setContentOffset。2026-09-20 实测三次向下位移
                // 全部这样写出（`followDownWrites` 里没有一条我们的记录），所以
                // "守住自己的写入"挡不住"整页先向下"，能守的只有 contentSize。
                if list.contentOffset.y < offsetBeforeLayout - 0.5 {
                    DevelopmentDiagnostics.append((CACurrentMediaTime(),
                        offsetBeforeLayout - list.contentOffset.y, "uikitClamp"), to: &Coordinator.followDownWrites, probe: .scrollGeometry)
                }
                if let ms = DevelopmentDiagnostics.elapsed(layoutStarted) { Coordinator.applyLayoutMS += ms }
                // 手势到此为止。上面已经把高度提交完了（layout.update + configure +
                // layoutIfNeeded 都跑过，cell 框跟着内容长，clipsToBounds 不再裁字）；
                // 下面全部是偏移写入——锚点补偿、滑行启动、setContentOffset——一律不做，
                // 位置归用户的手指管。唯一挡不住的是 UIKit 在 contentSize 缩小时自己
                // 的钳制（发生在 layoutSubviews 里，比我们任何一次写入都早），它已经
                // 按 "uikitClamp" 记进 followDownWrites，真机验收要看这一项。
                guard !interacting else { return }
                let maximum = max(-list.adjustedContentInset.top,
                    list.contentSize.height - list.bounds.height + list.adjustedContentInset.bottom)
                var anchored = false
                var anchoredOffset = list.contentOffset.y
                if let visibleAnchor, let anchorView = resolve(visibleAnchor, in: list),
                   let window = list.window {
                    let newY = anchorView.convert(anchorView.bounds, to: window).minY
                    let delta = newY - visibleAnchor.screenY
                    if delta.isFinite {
                        anchored = true
                        if abs(delta) > 0.5 {
                            // Clamp the proposed position before issuing one scroll write.
                            anchoredOffset += delta
                            PresentationDiagnostics.event("session.visibleAnchor.compensated")
                        }
                    }
                }
                let target: CGFloat
                var probeSource = "applyKeep"
                if anchored { target = anchoredOffset; probeSource = "applyAnchor" }
                else if let position, let y = controller.layout.y(for: position.id), !followsBottom {
                    target = y + position.offsetWithinMessage; probeSource = "applyPosition"
                } else if isNewSession || followsBottom {
                    target = maximum; probeSource = isNewSession ? "applyNewSession" : "applyFollow"
                }
                else { target = list.contentOffset.y }
                let clamped = min(maximum, max(-list.adjustedContentInset.top, target))
                // 跟随时不论一次长多高都同帧贴底（2026-10-02 用户定调"其实并不突兀"）。
                // 原先超过 44pt 改走滑行，真机探针实测 3～4 行的突发会让新字先伸到
                // 输入框下面 50～335ms（最多 107pt）再滑回，就是"突然向下挪又归位"。
                if abs(clamped - list.contentOffset.y) > 0.5 {
                    if clamped < list.contentOffset.y - 0.5 {
                        DevelopmentDiagnostics.append((CACurrentMediaTime(),
                            list.contentOffset.y - clamped, followsBottom ? "follow" : "anchor"), to: &Coordinator.followDownWrites, probe: .scrollGeometry)
                    }
                    stopGlide()
                    FollowGapDiagnostics.label(probeSource)
                    list.setContentOffset(CGPoint(x: 0, y: clamped), animated: false)
                    let offsetLayoutProbe = SessionSwitchDiagnostics.stamp(parent.session.id)
                    list.layoutIfNeeded()
                    SessionSwitchDiagnostics.end(.layoutAfterOffset, offsetLayoutProbe)
                    PresentationDiagnostics.event("session.anchor.batch")
                }
            }
            // 手势期不记阅读基线：偏移不写、锚点也用不上，而记一次要遍历可见 cell
            // 的子树。手指真的移动过时，scrollViewDidScroll 早已把基线清空（它只在
            // !isApplying 时清），所以松手后第一轮 apply 会抓一个新鲜锚点；只是按住
            // 不动时保留的旧基线也仍然与当前偏移一致，同样可用。
            if !interacting { recordReadingBaseline() }
            updateVisibleViewports()
            prioritizeVisible()
        }

        func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { rowIDs.count }
        func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "message", for: indexPath) as! PreparedMessageCell
            configure(cell, at: indexPath)
            return cell
        }

        private func configure(_ cell: PreparedMessageCell, at path: IndexPath) {
            guard let controller, path.item < rowIDs.count else { return }
            SessionSwitchDiagnostics.count(.rowConfigured, sessionID: parent.session.id)
            if DevelopmentDiagnostics.records(.listLayout) { Coordinator.configureCount += 1 }
            let id = rowIDs[path.item]
            let generation = parent.presentation.generation
            let sessionID = parent.session.id
            let ready = id == footerID || readyIDs.contains(id)
            let content: AnyView
            // Building the row can run the whole rich-text renderer, while
            // mounting and laying it out is a separate cost. They are measured
            // apart because they need different fixes (prepare earlier vs. make
            // the layout cheaper).
            let rowBuildStarted = DevelopmentDiagnostics.start(.listLayout)
            let rowBuildProbe = SessionSwitchDiagnostics.stamp(parent.session.id)
            if id == footerID { content = parent.footer }
            else if ready { content = parent.row(path.item, messages[path.item]) }
            else {
                content = AnyView(Color.secondary.opacity(0.04)
                    .frame(height: controller.layout.height(for: id) ?? 100).accessibilityHidden(true))
            }
            if ready {
                PresentationDiagnostics.event("session.row.build")
                if let ms = DevelopmentDiagnostics.elapsed(rowBuildStarted) { Coordinator.rowBuildMS += ms }
                if DevelopmentDiagnostics.records(.listLayout) { Coordinator.rowBuildCount += 1 }
            }
            SessionSwitchDiagnostics.end(.rowBuild, rowBuildProbe)
            let cellProbe = SessionSwitchDiagnostics.stamp(parent.session.id)
            defer { SessionSwitchDiagnostics.end(.cellBindAndFrame, cellProbe) }
            // 第 41 条：正在生成的回答常驻（滑出屏幕也照常算，只是不画）。这个格子挂着别的常驻行就先取走；
            // 这一行已经常驻就挂回来；刚开始生成的，格子正装着它就整份升成常驻（不重建）。
            if let attached = cell.live, attached.id != id, let taken = cell.takeLive() {
                LiveRows.leave(taken, window: controller.view.window)
            }
            // 占位（还没准备好）不能放进常驻行的宿主：会把正在出的内容换掉。这时常驻行先停在一边。
            var live = ready ? LiveRows.row(id) : nil
            if live == nil, ready, id != footerID, messages[path.item].role == .assistant,
               let isGenerating = parent.isGeneratingAnswer, isGenerating(id) {
                live = LiveRows.begin(id, sessionID: sessionID, slot: cell.promoteSlot(for: id) ?? PreparedRowSlot(),
                                      isGenerating: isGenerating)
            }
            if live != nil, let window = controller.view.window { LiveRows.window = window }
            let rowViewport = live?.slot.viewport ?? cell.viewport
            // 新内容第一次算 body 时就要知道自己离视口多远，否则长回答只能先全摆上去。
            updateViewport(rowViewport, at: path)
            let adopting = live.map { $0.cell !== cell } ?? false
            defer {
                // 从一边挂回来的常驻行：高度在停着的时候已经报过，这里再按最后一次报一遍，挂回来的这一刻就对。
                if adopting, let live {
                    DispatchQueue.main.async { [weak live] in
                        if let live, let height = live.lastHeight { live.onHeight?(height) }
                    }
                }
            }
            // 第 157 条：长按出的菜单，按 ID 现查（占位、底部那行没有）。
            cell.messageMenu = ready && id != footerID && parent.messageMenu != nil
                ? { [weak self] in self?.parent.messageMenu?(id) ?? [] } : nil
            cell.set(content: content, id: id, width: rowWidth, ready: ready, parent: controller, live: live) {
                [weak self, weak rowViewport] height in
                if FollowGapDiagnostics.enabled, height.isFinite { self?.followProbeObserved[id] = ceil(height) }
                RelayoutGuardDiagnostics.note(id: id, height: height, committed: self?.controller?.layout.height(for: id) ?? 0)
                guard let self, ready, self.parent.presentation.generation == generation,
                      self.displayedSessionID == sessionID, self.rowIDs.contains(id), height.isFinite, height > 0 else { return }
                guard abs((self.controller?.layout.height(for: id) ?? 0) - height) > 0.5 else {
                    // 正好长回已提交的高度：挂着的变矮作废。不然宽限一到照样提交，这一行被裁掉一截，
                    // 之后高度不再变就没人改回来（2026-10-08，第 24 条，补字期间也挡以后更容易碰上）。
                    if !self.pendingShrink.isEmpty { self.pendingShrink[id] = nil }
                    return
                }
                DevelopmentDiagnostics.append((CACurrentMediaTime(), id, ceil(height),
                    self.controller?.layout.height(for: id) ?? 0), to: &Coordinator.heightEvents, probe: .scrollGeometry)
                let rounded = ceil(height)
                let committed = self.controller?.layout.height(for: id) ?? 0
                let shrinking = rounded < committed - 0.5
                let rowIsStreaming = self.messages.first(where: { $0.id == id })?.isStreaming == true
                let preparing = self.parent.presentation.isPreparing
                // 网络传完、屏幕还在补字，和还在接收一样挡（2026-10-08，见 `pendingShrink`）。
                let revealing = shrinking && rowViewport?.isRevealing == true
                // 正在写的行每次报高度都看一眼结构，记下的样子一直是新的（第 94 条）。
                let reshaped = rowIsStreaming || preparing || revealing ? self.rowShapeChanged(id) : false
                if shrinking {
                    DevelopmentDiagnostics.append((CACurrentMediaTime(), rounded, committed, rowIsStreaming, preparing,
                        revealing, rowIsStreaming || preparing || revealing), to: &Coordinator.shrinkDecisions, probe: .scrollGeometry)
                }
                // 第 262 条：正文自己撑满宽限才放的那一下已经等过了，直接提交（准备期间照旧按准备的宽限挡）。
                let alreadyWaited = shrinking && !preparing
                    && rowViewport?.takeReleasedHold(covering: committed - rounded) == true
                if shrinking, rowIsStreaming || preparing || revealing, !reshaped, !alreadyWaited {
                    // EOF 收尾时尾巴被清空、富文本块还在后台准备，行高会真实下陷
                    // 几百点且持续超过 150ms；一旦提交，contentSize 缩水把 offset
                    // 往下钳再弹回，就是"结束那一刻挤一下"（帧级探针：流的 83–91%
                    // 处单帧 +360pt）。准备期间宽限放到 2s，等块落位后自然恢复。
                    // 第 172 条：到期时间从第一次变矮算起，后面接着报的变矮不往后推（准备富文本时照旧延到块落位）。补字时约 80ms
                    // 报一次，原来每报一次推后 0.15 秒，回答结束思考和工具收起（第 106 条）那一下要等字补完才落地，底下先空一阵。
                    let now = CACurrentMediaTime(), earlier = self.pendingShrink[id]?.deadline
                    self.pendingShrink[id] = (rounded, preparing
                        ? max(earlier ?? 0, now + Self.shrinkGraceWhilePreparing)
                        : min(earlier ?? .infinity, now + Self.shrinkGrace))
                    // 第 172 条：到期由它叫一次重排（见 `shrinkCheckDeadline`），不靠下一口字。
                    self.scheduleShrinkCheck()
                    self.scheduleHeightUpdate()
                    return
                }
                self.pendingShrink[id] = nil
                self.pendingHeights[id] = rounded
                self.scheduleHeightUpdate()
            }
        }

        /// 行内坐标里可见区域上下各加一屏。偏移写入（含切换时滚到底、跟随滑行）也会走
        /// `scrollViewDidScroll`，所以这里不看 `isApplying` / `isGliding`。
        private func updateViewport(of cell: PreparedMessageCell, at path: IndexPath) {
            updateViewport(cell.viewport, at: path)
        }

        private func updateViewport(_ viewport: PreparedRowViewport, at path: IndexPath) {
            guard let controller, path.item < rowIDs.count else { return }
            let id = rowIDs[path.item]
            let list = controller.collection
            guard let y = controller.layout.y(for: id), let height = controller.layout.height(for: id) else { return }
            let margin = max(1, list.bounds.height)
            viewport.scrollView = list
            let bottom = max(list.contentSize.height, list.bounds.maxY)
            viewport.update(window: (list.bounds.minY - margin - y)...(list.bounds.maxY + margin - y),
                            visible: (list.bounds.minY - y)...(list.bounds.maxY - y),
                            keep: (bottom - 2 * margin - y)...(bottom - y),
                            rowHeight: height, rowWidth: rowWidth)
        }

        private func updateVisibleViewports() {
            guard let controller else { return }
            for case let cell as PreparedMessageCell in controller.collection.visibleCells {
                guard let path = controller.collection.indexPath(for: cell) else { continue }
                updateViewport(of: cell, at: path)
            }
        }

        func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell,
                            forItemAt indexPath: IndexPath) {
            guard let cell = cell as? PreparedMessageCell else { return }
            // 第 85 条（10-26，用户："这个上下滑动或者点击收起思考 会出现图中消失的情况"）：写完的回答滑出屏幕时常驻行收掉了，
            // 格子自己那一份在开始常驻时已经交出去（`promoteSlot`），是空的；系统把刚离开的格子原样放回来时不重新配置，
            // 就是一片空白（长思考点"收起思考"后列表挪得多，走的是同一条路）。格子没装着这一行就在上屏前补配一次。
            if indexPath.item < rowIDs.count, !cell.holds(rowIDs[indexPath.item]) { configure(cell, at: indexPath) }
            cell.viewport.isDisplayed = true
            // 预取的 cell 可能早就配置好了，真正上屏时按当前偏移再算一次。
            updateViewport(of: cell, at: indexPath)
        }

        func collectionView(_ collectionView: UICollectionView, didEndDisplaying cell: UICollectionViewCell,
                            forItemAt indexPath: IndexPath) {
            guard let cell = cell as? PreparedMessageCell else { return }
            cell.viewport.isDisplayed = false
            // 第 41 条：正在写的那一行滑出屏幕，格子回复用池（藏起来、之后给别的行用），行挪到一边照常算。
            if let live = cell.takeLive() { LiveRows.leave(live, window: collectionView.window) }
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard isPresentationActive else { return }
            updateVisibleViewports()
            if !isApplying && !isGliding {
                // User/programmatic movement invalidates the previous reading point.
                readingBaseline = nil; baselineOffset = nil
                prioritizeVisible()
            }
        }

        // 2026-09-26：交互**真正结束**的那一刻当场量一次"是否在真底"。判定时机必须是
        // 事件而不是采样：metrics 走 8Hz display link（最多晚 125ms），而流式每 33ms
        // 提交一次高度，等采到样底已被推走几十点，0.75pt 严格带永远判不中——这就是
        // 真机"手动滑到底不恢复跟随"的成因，也是 09-25 那版（记 pan `.ended` 快照、
        // 还要求松手后偏移一动不动）在真机上结构不可达的根因。
        //
        // 这两个回调只由用户滑动触发：`willDecelerate == false` 是拖拽结束且没有惯性，
        // `DidEndDecelerating` 是惯性结束（覆盖"甩到底"——松手时还没到底、靠惯性滑到底，
        // 09-26 上一批明确登记为未修的缺口）。布局收缩把 offset 被动钳到底部**不会**触发
        // 它们，所以 09-18 定调要求的"必须是用户自己回到底"这个证据天然成立，不必再叠
        // 速度方向推断。
        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            // 判定与 0.75pt 严格带都在 `ChatScrollController.noteUserInteractionEnded(at:)`
            // 里，这样隔离回归能直接调它——2026-09-25 那批失败的直接教训是新恢复入口
            // 没有任何测试覆盖，回归全绿也发现不了它结构上不可达。
            if isPresentationActive, !decelerate { parent.scrollController.noteUserInteractionEnded(at: scrollView) }
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
            if isPresentationActive { parent.scrollController.noteUserInteractionEnded(at: scrollView) }
        }
        func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) { prioritizeVisible(extra: indexPaths) }
        private func prioritizeVisible(extra: [IndexPath] = []) {
            guard isPresentationActive, let controller else { return }
            let paths = controller.collection.indexPathsForVisibleItems.sorted { $0.item < $1.item }
            let first = paths.first?.item ?? 0
            let last = paths.last?.item ?? first
            let direction = controller.collection.panGestureRecognizer.velocity(in: controller.collection).y
            let nearby = direction >= 0 ? Array(max(0, first - 8)..<first).reversed().map { $0 }
                : Array(min(rowIDs.count, last + 1)..<min(rowIDs.count, last + 9))
            let indices = paths.map(\.item) + nearby + extra.map(\.item)
            parent.presentation.priorityIDs = indices.compactMap { $0 < rowIDs.count ? rowIDs[$0] : nil }
            prefetchImages()
        }

        // 第 92 条（10-27，用户："快画到了提前预加载一下"）：顺着滑的方向，把前面两屏里的图先做好放进缓存，
        // 按最大框估着一次最多 10MB（每个对话 20MB，留一半给屏幕上的）。每滑过四分之一屏重新挑一次，排成一队一张张做。
        private var imagePrefetchOffset: CGFloat?
        private var imagePrefetchDownward = false
        private var imagePrefetchQueue: [ChatMessage] = []
        private var isPrefetchingImages = false
#if DEBUG
        static var regressionImagePrefetch = true
#endif

        private func prefetchImages() {
#if DEBUG
            guard Self.regressionImagePrefetch else { return }
#endif
            guard let controller else { return }
            let list = controller.collection
            let y = list.contentOffset.y, height = list.bounds.height
            guard height > 0 else { return }
            if let last = imagePrefetchOffset {
                guard abs(y - last) >= height / 4 else { return }
                imagePrefetchDownward = y > last
            }
            imagePrefetchOffset = y
            let ahead = CGRect(x: 0, y: imagePrefetchDownward ? list.bounds.maxY : list.bounds.minY - height * 2,
                               width: list.bounds.width, height: height * 2)
            let items = (controller.layout.layoutAttributesForElements(in: ahead) ?? []).map(\.indexPath.item)
                .filter { $0 < messages.count }
            let scale = list.traitCollection.displayScale
            var room = ChatImagePresentationCache.sessionByteLimit / 2
            var queue: [ChatMessage] = []
            for item in imagePrefetchDownward ? items.sorted() : items.sorted(by: >) {
                let cost = ChatImagePresentationCache.shared.pendingCost(messages[item], scale: scale)
                guard cost > 0 else { continue }
                guard cost <= room else { break }
                room -= cost
                queue.append(messages[item])
            }
            imagePrefetchQueue = queue
            guard !isPrefetchingImages, !queue.isEmpty else { return }
            isPrefetchingImages = true
            let sessionID = parent.session.id
            Task { [weak self] in
                while let message = self?.imagePrefetchQueue.first {
                    self?.imagePrefetchQueue.removeFirst()
                    await ChatImagePresentationCache.shared.prepare(message, scale: scale, session: sessionID, background: false)
                }
                self?.isPrefetchingImages = false
            }
        }
    }
}

final class PreparedMessageListController: UIViewController {
    let layout = PreparedMessageLayout()
    lazy var collection = PreparedMessageCollectionView(frame: .zero, collectionViewLayout: layout)
    let observerMarker = UIView()
    var onResize: (() -> Void)?
    /// 第 41 条：是不是现在显示的那层（每个对话一层列表）。点状态栏回到顶部只给这一层：按系统文档，
    /// 屏幕上有不止一个开着的滚动视图时，点状态栏哪个都不滚。
    private(set) var isShownLayer = true
    func setShownLayer(_ shown: Bool) {
        guard shown != isShownLayer else { return }
        isShownLayer = shown
        collection.scrollsToTop = shown
        collection.accessibilityElementsHidden = !shown
    }
    private var previousSize = CGSize.zero
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if previousSize != view.bounds.size { previousSize = view.bounds.size; onResize?() }
    }
    override func loadView() {
        view = collection
        collection.backgroundColor = .clear
        collection.alwaysBounceVertical = true
        collection.showsVerticalScrollIndicator = false
        collection.keyboardDismissMode = .interactive
        collection.contentInsetAdjustmentBehavior = .never
        collection.register(PreparedMessageCell.self, forCellWithReuseIdentifier: "message")
        observerMarker.isUserInteractionEnabled = false
        collection.addSubview(observerMarker)
    }
}

final class PreparedMessageCollectionView: UICollectionView {
    var didLayout: (() -> Void)?
    override var contentOffset: CGPoint {
        didSet {
            if FollowGapDiagnostics.enabled, oldValue.y != contentOffset.y {
                FollowGapDiagnostics.wrote(from: oldValue.y, to: contentOffset.y)
            }
        }
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        didLayout?()
    }

    /// 手指按在活的小部件里自己处理拖动的地方（画布、滑杆……）时列表不滑，拖动全给网页（第 78 条②，
    /// 10-24 用户："上下滑动的时候屏幕还是会上下动"）。按在小部件别处照常滑。
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === panGestureRecognizer {
            let now = panGestureRecognizer.location(in: self)
            let moved = panGestureRecognizer.translation(in: self)
            if JSWidgetStore.shared.grabsTouch(at: CGPoint(x: now.x - moved.x, y: now.y - moved.y), in: self) {
                return false
            }
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }
}

final class PreparedMessageCell: UICollectionViewCell, @preconcurrency UIEditMenuInteractionDelegate, UIGestureRecognizerDelegate {
    /// 第 157 条（11-03 用户："长安消息应该出现选择 然后可以正常选择啥的 不要出现复制和分享 都放到选择里面"）：
    /// 长按这一行出的菜单——"选择"（自己的消息另有编辑、重试），样子和系统选字的那个小菜单一样，不把整条浮起来。
    /// 列表配置这一行时给；占位、底部那行没有。正文里的文字框长按也出这一份（`MarkdownFileLinkDelegate`）。
    var messageMenu: (() -> [UIMenuElement])?
    private lazy var editMenu = UIEditMenuInteraction(delegate: self)

    override init(frame: CGRect) {
        super.init(frame: frame)
        #if DEBUG
        PreparedRowCounts.cells.add(self)
        PreparedRowCounts.cellsMade += 1
        #endif
        addInteraction(editMenu)
        let press = UILongPressGestureRecognizer(target: self, action: #selector(longPressed(_:)))
        press.delegate = self
        addGestureRecognizer(press)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func longPressed(_ press: UILongPressGestureRecognizer) {
        guard press.state == .began, messageMenu != nil else { return }
        editMenu.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: press.location(in: self)))
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
                             suggestedActions: [UIMenuElement]) -> UIMenu? {
        guard let items = messageMenu?(), !items.isEmpty else { return nil }
        return UIMenu(children: items)
    }

    /// 文字框（自己会选字、出同一份菜单）、网页（小部件）、系统控件上的长按交给它们自己。
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard messageMenu != nil else { return false }
        var view = touch.view
        while let current = view, current !== self {
            if current is UITextView || current is WKWebView || current is UIControl { return false }
            view = current.superview
        }
        return true
    }

    /// 格子自己那一份：跟着 cell 走、不跟着行走，换行时 `prepareForReuse` 清空，由列表在配置前重新填。
    private var slot = PreparedRowSlot()
    /// 正在写的那一行挂在这个格子里时用它带来的那一份（第 41 条），格子自己那一份先从内容区拿下来留着。
    private(set) var live: LiveRow?
    var viewport: PreparedRowViewport { (live?.slot ?? slot).viewport }
    private(set) var isReady = false
    private(set) var rowWidth: CGFloat = 0
    private var configuration = 0
    func set(content: AnyView, id: UUID, width: CGFloat, ready: Bool, parent: UIViewController,
             live: LiveRow? = nil, onHeight: @escaping (CGFloat) -> Void) {
        isReady = ready; rowWidth = width
        configuration += 1
        let current = configuration
        if let live { attach(live, parent: parent) }
        else if let taken = takeLive() { LiveRows.leave(taken, window: window) }
        let target = live?.slot ?? slot
        let report: (CGFloat) -> Void
        if let live {
            // 常驻的那一行不管挂在哪个格子、还是停在一边，高度都按行报给列表。
            live.onHeight = onHeight
            report = { [weak live] height in live?.report(height) }
        } else {
            report = { [weak self] height in
                guard self?.configuration == current else { return }
                onHeight(height)
            }
        }
        // 常驻和普通两种写法的结构必须一样（只是环境里的值不同）：一行开始常驻时整份交出去，
        // 结构一样 SwiftUI 才保留原来的内容和状态，不重建。
        let root = AnyView(content
            .environment(\.preparedRowViewport, target.viewport)
            .environment(\.liveRowKeepAlive, live?.keepAlive)
            .coordinateSpace(.named(PreparedRowViewport.coordinateSpace))
            .frame(width: width, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in report(height) }
            .id(id)
            // The outer cell height can lag the child's natural height. Never
            // center the new child inside that stale frame before committing it.
            .frame(minHeight: 0, maxHeight: .infinity, alignment: .topLeading))
        target.rowID = id
        let bindStarted = DevelopmentDiagnostics.start(.listLayout)
        if let host = target.controller { host.rootView = root }
        else {
            let host = UIHostingController(rootView: root)
            #if DEBUG
            PreparedRowCounts.hosts.add(host)
            PreparedRowCounts.hostsMade += 1
            #endif
            host.safeAreaRegions = []
            parent.addChild(host)
            host.view.backgroundColor = .clear
            contentView.addSubview(host.view)
            host.didMove(toParent: parent)
            target.controller = host
        }
        if let ms = DevelopmentDiagnostics.elapsed(bindStarted) { Self.cellBindMS += ms }
        clipsToBounds = true
        let frameStarted = DevelopmentDiagnostics.start(.listLayout)
        target.controller?.view.frame = contentView.bounds
        target.controller?.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        if let ms = DevelopmentDiagnostics.elapsed(frameStarted) { Self.cellFrameMS += ms }
    }

    /// 格子现在装着不装着这一行（第 85 条）：常驻行挂在这里，或者格子自己那一份装着它。
    func holds(_ id: UUID) -> Bool {
        if let live { return live.id == id }
        return slot.rowID == id && slot.controller != nil
    }

    /// 这一行开始常驻：格子正装着它，就把格子这一份整个交出去（内容不重建），格子换一份新的。
    func promoteSlot(for id: UUID) -> PreparedRowSlot? {
        guard live == nil, slot.rowID == id, slot.controller != nil else { return nil }
        let promoted = slot
        slot = PreparedRowSlot()
        return promoted
    }

    /// 把常驻的那一行挂进这个格子（从一边、或从别的格子挪过来）。
    private func attach(_ live: LiveRow, parent: UIViewController) {
        guard self.live !== live else { return }
        if let taken = takeLive() { LiveRows.leave(taken, window: window) }
        live.cell?.forget(live)
        slot.controller?.view.removeFromSuperview()
        self.live = live
        live.cell = self
        guard let host = live.slot.controller else { return }
        if host.parent !== parent {
            if host.parent != nil { host.willMove(toParent: nil); host.removeFromParent() }
            parent.addChild(host)
            contentView.addSubview(host.view)
            host.didMove(toParent: parent)
        } else {
            contentView.addSubview(host.view)
        }
    }

    /// 常驻的那一行离开这个格子（滑出屏幕、格子要给别的行用、列表要拆）：交回去由列表挪到一边或收掉，
    /// 格子换回自己那一份。
    func takeLive() -> LiveRow? {
        guard let live else { return nil }
        forget(live)
        return live
    }

    /// 常驻的那一行已经挪去别处：只是不再记着它，并把格子自己那一份放回内容区。
    func forget(_ live: LiveRow) {
        guard self.live === live else { return }
        self.live = nil
        if live.cell === self { live.cell = nil }
        if let own = slot.controller?.view, own.superview !== contentView { contentView.addSubview(own) }
    }

    /// Phase timings for the scroll-jank probe: handing a new SwiftUI tree to an
    /// existing hosting controller, versus resizing that hosting view. Both are
    /// candidates for the stall a newly visible rich message causes.
    nonisolated(unsafe) static var cellBindMS: Double = 0
    nonisolated(unsafe) static var cellFrameMS: Double = 0
    override func prepareForReuse() {
        super.prepareForReuse()
        configuration += 1
        // 常驻的那一行不在这里清：列表配置前会把它取走，挪到一边或收掉。
        slot.controller?.rootView = AnyView(EmptyView())
        slot.rowID = nil
        slot.viewport.reset()
        isReady = false
        messageMenu = nil
    }

    /// 第 249 条问题二（11-23，用户："看看吧 然后改了做测试"）：格子被列表扔掉时，把格子自己那一份宿主从列表控制器上摘下来。
    /// 宿主是列表控制器的子控制器（`set` 里 `addChild`），列表控制器一直拿着它；格子没了却不摘，宿主连同里面那条消息的
    /// 整棵界面（块、位置记号、占位）就一直活着、看不见也放不掉（count1：15 分钟里外壳 7 → 49 个，48 个挂在列表上、
    /// 在屏幕上的只有 5～9 个；格子数 3～7 个上下变，说明格子确实会被扔掉再新建）。
    /// 常驻行带走的那一份不在这里摘：它的格子没了（`cell` 是 weak），`LiveRows.sweep` 下一轮就收掉或停到一边。
    /// 格子由 UIKit 在主线程放掉。
    deinit {
        MainActor.assumeIsolated { [slot] in
            guard let host = slot.controller else { return }
            host.willMove(toParent: nil)
            host.removeFromParent()
        }
    }
}

/// Heights are committed as one batch. The coordinator uses the old visible
/// message + intra-message offset as the origin when applying the new prefix sums.
final class PreparedMessageLayout: UICollectionViewLayout {
    private var ids: [UUID] = []
    private var positions: [UUID: Int] = [:]
    private var frames: [CGRect] = []
    private var contentSize = CGSize.zero
    private var heights: [CGFloat] = []
    private var trailingPadding: CGFloat = 0

    /// 最后一行下面那段尾部空档（行间距 16 + 尾部 4 = 20pt）。**流式期间必须是 0**：
    /// 贴底跟随时视口底边 = contentSize 底边，这 20pt 落在屏幕内，于是行高一提交、
    /// 偏移还没跟上的那几帧里，新长出的那一行正好露在这 20pt 空档里——用户看到的
    /// "上面的字不动、最新那行先掉在最底下、然后整体才往上让位"（2026-09-20 真机
    /// 两次报告，追问确认"整个过程都有、只有最新那行掉在下面"）。空档归零后视口
    /// 底边就是最后一行文字的的底边，新行只能在偏移追上来时从底边被推出来。
    /// 延长 cell 的裁剪框解决不了这个问题：内容本来就在 cell 内部，不是溢出被裁。
    static func trailingPadding(streaming: Bool) -> CGFloat { streaming ? 0 : 20 }

    func update(ids: [UUID], heights: [CGFloat], width: CGFloat, trailingPadding: CGFloat) {
        guard self.ids != ids || self.heights != heights || contentSize.width != width
            || self.trailingPadding != trailingPadding else { return }
        // 位置字典只在 ids 真变了的时候重建。流式期间的常态是"只有最后一行的高度变了"，
        // 这时 ids 与上一轮逐位相同，重建 positions 等于白付 N 次 UUID 哈希 + N 次插入。
        let idsChanged = self.ids != ids
        self.ids = ids
        self.heights = heights
        self.trailingPadding = trailingPadding
        if idsChanged {
            positions = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($0.element, $0.offset) })
        }
        let rowWidth = max(1, min(860, width - MessageBubble.rowSideMargin * 2))
        var y: CGFloat = 20
        frames = heights.map { height in
            let rect = CGRect(x: (width - rowWidth) / 2, y: y, width: rowWidth, height: max(1, height))
            y += rect.height + 16
            return rect
        }
        // y 此时 = 最后一行底边 + 16。空档 20 时等于旧公式 y + 4，逐字节不变。
        contentSize = CGSize(width: width,
            height: heights.isEmpty ? y : (y - 16 + trailingPadding))
        invalidateLayout()
    }
    func height(for id: UUID) -> CGFloat? { positions[id].map { frames[$0].height } }
    func y(for id: UUID) -> CGFloat? { positions[id].map { frames[$0].minY } }
    func position(at y: CGFloat) -> PreparedConversationPresentation.Position? {
        guard !frames.isEmpty else { return nil }
        let index = min(firstIndex(endingAfter: y), frames.count - 1)
        return .init(id: ids[index], offsetWithinMessage: y - frames[index].minY)
    }
    private func firstIndex(endingAfter y: CGFloat) -> Int {
        var lo = 0, hi = frames.count
        while lo < hi { let mid = (lo + hi) / 2; if frames[mid].maxY < y { lo = mid + 1 } else { hi = mid } }
        return lo
    }
    override var collectionViewContentSize: CGSize { contentSize }
    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        var output: [UICollectionViewLayoutAttributes] = []
        var i = firstIndex(endingAfter: rect.minY)
        while i < frames.count, frames[i].minY <= rect.maxY {
            if let attributes = layoutAttributesForItem(at: IndexPath(item: i, section: 0)) { output.append(attributes) }
            i += 1
        }
        return output
    }
    override func layoutAttributesForItem(at path: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard path.item < frames.count else { return nil }
        let attributes = UICollectionViewLayoutAttributes(forCellWith: path)
        attributes.frame = frames[path.item]
        return attributes
    }
}

/// 第 105 条保险的计数：同一次主线程循环里因为行高变化当场重排整表最多 `limit` 次。
struct HeightRelayoutBudget {
    static let limit = 30
    private(set) var used = 0

    /// 记一次；true = 这次还能当场重排。
    mutating func admit() -> Bool {
        used += 1
        return used <= Self.limit
    }

    /// 这次循环超过上限了（保险起过作用）。
    var tripped: Bool { used > Self.limit }

    mutating func reset() { used = 0 }
}

#if DEBUG
/// 第 249 条问题二（11-23 用户："对你先做实验看一下"）：只数数，不改行为。内存快照里一行一个的界面外壳
///（`UIHostingController<AnyView>`）第 10 轮 13 个、第 70 轮 73 个，先查它们是不是每轮多一个、在不在窗口里。
/// 弱引用表：放掉了自己会少，数到的就是真活着的。
/// 11-23 改（格子放掉时摘宿主，见 `PreparedMessageCell.deinit`）同批加"一共建过几个"：建过的格子比活着的多，
/// 就是格子被扔掉再新建过；改后活着的宿主应该跟着格子数走，不再跟着轮数涨。
@MainActor
enum PreparedRowCounts {
    static let hosts = NSHashTable<UIViewController>.weakObjects()
    static let cells = NSHashTable<UICollectionViewCell>.weakObjects()
    static var hostsMade = 0
    static var cellsMade = 0
}

/// 第 105 条保险起作用时记一条（开发版，写到 Documents/Diagnostics/RelayoutGuard，留最近 40 条）：
/// 哪个对话、多少条消息、这一次循环重排了几次、最近几十次行高报告（哪几行、报的高度、当时已提交的高度），
/// 下次再碰上能看清是不是两个高度来回变。
@MainActor
enum RelayoutGuardDiagnostics {
    private struct Report: Codable {
        let row: String
        let height: Double
        let committed: Double
    }
    private struct Record: Codable {
        let at: Date
        let sessionID: UUID
        let messageCount: Int
        let relayouts: Int
        let limit: Int
        let recentHeights: [Report]
    }
    private static var recent: [Report] = []
    /// 回归测试看保险有没有起过作用。
    private(set) static var tripCount = 0
    private static let writer = DispatchQueue(label: "local.wenxia.relayout-guard", qos: .utility)

    static func note(id: UUID, height: CGFloat, committed: CGFloat) {
        recent.append(Report(row: String(id.uuidString.prefix(8)), height: Double(height), committed: Double(committed)))
        if recent.count > 60 { recent.removeFirst(recent.count - 60) }
    }

    static func tripped(sessionID: UUID, messageCount: Int, relayouts: Int) {
        tripCount += 1
        let record = Record(at: Date(), sessionID: sessionID, messageCount: messageCount, relayouts: relayouts,
                            limit: HeightRelayoutBudget.limit, recentHeights: recent)
        recent = []
        // 第 171 条：发布版不存诊断记录。
        guard !AppEdition.isRelease else { return }
        writer.async {
            let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Diagnostics/RelayoutGuard", isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            guard let data = try? encoder.encode(record) else { return }
            try? data.write(to: folder.appendingPathComponent("\(Int64(record.at.timeIntervalSince1970 * 1000)).json"),
                            options: .atomic)
            let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "json" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            for old in files.prefix(max(0, files.count - 40)) { try? FileManager.default.removeItem(at: old) }
        }
    }
}
#else
enum RelayoutGuardDiagnostics {
    static func note(id: UUID, height: CGFloat, committed: CGFloat) {}
    static func tripped(sessionID: UUID, messageCount: Int, relayouts: Int) {}
}
#endif

/// 2026-10-02 跟随探针：只在「诊断开关 → 滚动与行高」打开时工作，平时每处挂点只多一次开关判断。
///
/// 起因：用户报“自动跟随时，时不时突然向下挪一下，然后自动归位，但不会向上跑”（截图里“正在生成…”
/// 被输入框挡住一半，即 `小问题.md` 第 19 条）。模拟器只有约 20fps，抓不到 30～50ms 的事件，
/// 必须在真机上逐帧记录：
/// - 每帧：最新内容底边比可视区底边低多少（`gap`，>0 就是“挤下去”）、最后一条消息被格子裁掉多少
///   （`clip`，SwiftUI 已长高、列表还没提交）、尾部空档，以及跟随 / 手势 / 流式 / 滑行 / 提交中这几个状态；
/// - 每次滚动位置被改：从多少到多少、是谁改的（我方各写入点打标签，没标签的算 UIKit 或手指）；
/// - 每次行高提交：从多少到多少、来源；以及高度被推到下一轮主队列的次数（`deferHop`）。
/// 只记几何数字，不记对话内容。每 5 秒写一份 `Documents/Diagnostics/FollowGap/*.json`，最多保留 200 份。
#if DEBUG
@MainActor
enum FollowGapDiagnostics {
    struct Frame: Codable { let t: Double; let gap: Double; let clip: Double; let offset: Double
        let content: Double; let viewport: Double; let tail: Double; let flags: Int }
    struct Write: Codable { let t: Double; let from: Double; let to: Double; let flags: Int; let source: String }
    struct Height: Codable { let t: Double; let lastMessage: Bool; let from: Double; let to: Double; let source: String }
    struct Marker: Codable { let t: Double; let kind: String }
    /// 思考区测高草稿框（离屏镜像）的计数（2026-10-02）。用来在真机上确认镜像还会不会被反复新建，
    /// 以及同一个文字框到底被问到几种宽度。
    struct Measure: Codable {
        var mirrorsCreated = 0
        var fullLoads = 0
        var appends = 0
        /// 本段里被问到的不同精确宽度（保留两位小数，最多 32 个）。
        var widthsAsked: [Double] = []
        /// 本段里单个文字框被问到的不同精确宽度、不同 1pt 桶的最大数目。
        var maxWidthsPerView = 0
        var maxBucketsPerView = 0
    }
    struct Segment: Codable {
        let schema: Int
        let processID: Int32
        let processRun: UUID
        let sequence: Int
        let startedAt: Date
        let endedAt: Date
        /// flags 位：1 跟随中，2 手势中，4 列表认为最后一条在流式，8 滑行中，16 正在 apply。
        let flagBits: String
        let framesSampled: Int
        let framesGapWhileFollowing: Int
        let maxGapWhileFollowing: Double
        let framesClipped: Int
        let maxClip: Double
        let frames: [Frame]
        let writes: [Write]
        let heights: [Height]
        let markers: [Marker]
        let measure: Measure?
    }

    nonisolated static var enabled: Bool { DevelopmentDiagnostics.enabled(.scrollGeometry) }
    private static let limit = 4_000
    private static let processRun = UUID()
    nonisolated private static let writer = DispatchQueue(label: "local.wenxia.follow-gap-probe", qos: .utility)
    private static weak var coordinator: PreparedConversationList.Coordinator?
    private static var link: CADisplayLink?
    private static let ticker = Ticker()
    private static var pendingSource: String?
    private static var sequence = 0
    private static var segmentStart = Date()
    private static var segmentClock = CACurrentMediaTime()
    private static var framesSampled = 0, framesGap = 0, framesClipped = 0
    private static var maxGap = 0.0, maxClip = 0.0
    private static var lastFlags = -1
    private static var lastBaseline = 0.0
    private static var frames: [Frame] = []
    private static var writes: [Write] = []
    private static var heights: [Height] = []
    private static var markers: [Marker] = []
    private static var measure = Measure()
    private static var widthsByView: [ObjectIdentifier: (widths: Set<Double>, buckets: Set<Int>)] = [:]
    nonisolated static var directory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Diagnostics/FollowGap", isDirectory: true)
    }

    private final class Ticker: NSObject {
        @objc func tick(_ link: CADisplayLink) {
            MainActor.assumeIsolated { FollowGapDiagnostics.tick() }
        }
    }

    private static var now: Double { (CACurrentMediaTime() - segmentClock) * 1000 }

    static func attach(_ owner: PreparedConversationList.Coordinator) {
        guard enabled else { return }
        if coordinator !== owner { coordinator = owner }
        guard link == nil else { return }
        let display = CADisplayLink(target: ticker, selector: #selector(Ticker.tick(_:)))
        display.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        display.add(to: .main, forMode: .common)
        link = display
    }

    static func detach(_ owner: PreparedConversationList.Coordinator) {
        guard coordinator === owner else { return }
        flush()
        link?.invalidate(); link = nil
        coordinator = nil
    }

    /// 我方写入点在 `setContentOffset` 之前调用，给紧接着的那一次位置变化署名。
    static func label(_ source: String) {
        guard enabled else { return }
        pendingSource = source
    }

    static func wrote(from: CGFloat, to: CGFloat) {
        guard enabled, writes.count < limit else { pendingSource = nil; return }
        let flags = coordinator?.followProbeFlags() ?? 0
        let source = pendingSource ?? (flags & 2 != 0 ? "user" : "uikit")
        pendingSource = nil
        writes.append(Write(t: now, from: Double(from), to: Double(to), flags: flags, source: source))
    }

    static func height(lastMessage: Bool, from: CGFloat, to: CGFloat, source: String) {
        guard enabled, heights.count < limit else { return }
        heights.append(Height(t: now, lastMessage: lastMessage, from: Double(from), to: Double(to), source: source))
    }

    static func mark(_ kind: String) {
        guard enabled, markers.count < limit else { return }
        markers.append(Marker(t: now, kind: kind))
    }

    /// 每次镜像测高调用一次：`created` 表示这次新建了草稿框，`full` 表示整篇重装（否则只追加）。
    static func mirrorMeasured(view: ObjectIdentifier, width: CGFloat, bucket: Int, created: Bool, full: Bool) {
        guard enabled else { return }
        if created { measure.mirrorsCreated += 1 }
        if full { measure.fullLoads += 1 } else { measure.appends += 1 }
        let rounded = (Double(width) * 100).rounded() / 100
        var seen = widthsByView[view] ?? (widths: [], buckets: [])
        seen.widths.insert(rounded)
        seen.buckets.insert(bucket)
        widthsByView[view] = seen
        measure.maxWidthsPerView = max(measure.maxWidthsPerView, seen.widths.count)
        measure.maxBucketsPerView = max(measure.maxBucketsPerView, seen.buckets.count)
        if !measure.widthsAsked.contains(rounded), measure.widthsAsked.count < 32 {
            measure.widthsAsked.append(rounded)
        }
    }

    private static func tick() {
        guard enabled, let coordinator, let sample = coordinator.followProbeSample() else {
            if !enabled { flush(); link?.invalidate(); link = nil }
            return
        }
        framesSampled += 1
        let following = sample.flags & 1 != 0 && sample.flags & 2 == 0
        if following, sample.gap > 0.5 {
            framesGap += 1
            maxGap = max(maxGap, Double(sample.gap))
        }
        if sample.clip > 0.5 {
            framesClipped += 1
            maxClip = max(maxClip, Double(sample.clip))
        }
        let t = now
        if (sample.gap > 0.5 || sample.clip > 0.5 || sample.flags != lastFlags || t - lastBaseline >= 1000),
           frames.count < limit {
            frames.append(Frame(t: t, gap: Double(sample.gap), clip: Double(sample.clip),
                                offset: Double(sample.offset), content: Double(sample.content),
                                viewport: Double(sample.viewport), tail: Double(sample.tail), flags: sample.flags))
            lastFlags = sample.flags
            lastBaseline = t
        }
        if t >= 5_000 { flush() }
    }

    /// 写出当前这一段并开始下一段；没有任何记录时只重置计时。
    static func flush() {
        defer {
            segmentStart = Date(); segmentClock = CACurrentMediaTime()
            framesSampled = 0; framesGap = 0; framesClipped = 0; maxGap = 0; maxClip = 0
            lastFlags = -1; lastBaseline = 0
            frames = []; writes = []; heights = []; markers = []
            measure = Measure(); widthsByView = [:]
        }
        let measured = measure.mirrorsCreated + measure.fullLoads + measure.appends > 0
        guard framesSampled > 0 || !writes.isEmpty || !heights.isEmpty || measured else { return }
        sequence += 1
        let segment = Segment(schema: 1, processID: ProcessInfo.processInfo.processIdentifier,
            processRun: processRun, sequence: sequence, startedAt: segmentStart, endedAt: Date(),
            flagBits: "1 following, 2 interacting, 4 listThinksStreaming, 8 gliding, 16 applying",
            framesSampled: framesSampled, framesGapWhileFollowing: framesGap, maxGapWhileFollowing: maxGap,
            framesClipped: framesClipped, maxClip: maxClip,
            frames: frames, writes: writes, heights: heights, markers: markers,
            measure: measured ? measure : nil)
        let configuration = DevelopmentDiagnostics.configuration
        writer.async {
            guard DevelopmentDiagnostics.configuration == configuration else { return }
            do {
                let folder = directory
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let name = "\(Int64(segment.startedAt.timeIntervalSince1970 * 1000))-\(segment.processRun)-\(segment.sequence).json"
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                encoder.dateEncodingStrategy = .iso8601
                try encoder.encode(segment).write(to: folder.appendingPathComponent(name), options: .atomic)
                let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                    .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
                for old in files.prefix(max(0, files.count - 200)) { try FileManager.default.removeItem(at: old) }
            } catch {}
        }
    }

    /// 回归用：等写盘队列排空。
    nonisolated static func drained() async {
        await withCheckedContinuation { continuation in writer.async { continuation.resume() } }
    }
}

extension PreparedConversationList.Coordinator {
    struct FollowProbeSample { let gap: CGFloat; let clip: CGFloat; let offset: CGFloat
        let content: CGFloat; let viewport: CGFloat; let tail: CGFloat; let flags: Int }

    func followProbeFlags() -> Int {
        var flags = 0
        if !parent.scrollController.isAutomaticFollowingSuspended { flags |= 1 }
        if parent.presentation.isInteracting?() == true { flags |= 2 }
        if messages.last?.isStreaming == true { flags |= 4 }
        if isGliding { flags |= 8 }
        if isApplying { flags |= 16 }
        return flags
    }

    func followProbeSample() -> FollowProbeSample? {
        guard let controller else { return nil }
        let list = controller.collection
        guard list.window != nil else { return nil }
        let maximum = max(-list.adjustedContentInset.top,
            list.contentSize.height - list.bounds.height + list.adjustedContentInset.bottom)
        var clip: CGFloat = 0
        if let id = messages.last?.id, let committed = controller.layout.height(for: id),
           let observed = followProbeObserved[id] {
            clip = observed - committed
        }
        var tail: CGFloat = -1
        if let id = rowIDs.last, let y = controller.layout.y(for: id), let height = controller.layout.height(for: id) {
            tail = list.contentSize.height - (y + height)
        }
        return FollowProbeSample(gap: maximum - list.contentOffset.y, clip: clip, offset: list.contentOffset.y,
            content: list.contentSize.height, viewport: list.bounds.height, tail: tail, flags: followProbeFlags())
    }
}
#else
enum FollowGapDiagnostics {
    static let enabled = false
    static func attach(_ owner: PreparedConversationList.Coordinator) {}
    static func detach(_ owner: PreparedConversationList.Coordinator) {}
    static func label(_ source: String) {}
    static func wrote(from: CGFloat, to: CGFloat) {}
    static func height(lastMessage: Bool, from: CGFloat, to: CGFloat, source: String) {}
    static func mark(_ kind: String) {}
    static func mirrorMeasured(view: ObjectIdentifier, width: CGFloat, bucket: Int, created: Bool, full: Bool) {}
}
#endif
