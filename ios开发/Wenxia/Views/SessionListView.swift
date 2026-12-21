import Combine
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - iPad 左栏

/// iPad（宽屏）左栏。第 275 条起和手机侧边栏用同一套 `SessionSidebar`：对话分组、收藏夹、每行的"…"菜单、选择、长按拖动都一样
/// （11-28 用户在 iPad 上找不到收藏入口；原来这里是一个只有拖动排序和左滑删除的 `List`）。
struct SessionListView: View {
    let store: ChatStore
    /// 第 303 条：左栏底下"设置"一行（原来在系统顶栏左上的齿轮）。
    let onOpenSettings: () -> Void
    /// 第 282 条：左栏一直开着，store 每次有变化照旧都传过来（不像手机侧栏关上时攒着）。
    @StateObject private var updates: SessionListUpdates

    init(store: ChatStore, onOpenSettings: @escaping () -> Void = {}) {
        self.store = store
        self.onOpenSettings = onOpenSettings
        _updates = StateObject(wrappedValue: SessionListUpdates(store: store))
    }

    var body: some View {
        SessionSidebar(store: store, updates: updates, onOpenSettings: onOpenSettings)
            .background(Color(.systemGroupedBackground))
    }
}

// MARK: - 打开快一点（第 282 条）

/// 第 282 条（11-28 用户："总会有检测不出来的莫名笑卡顿……打开左侧的对话记录"；"可以先渲染一屏内的 就是打开就能看到的
/// 然后每一帧多搞一部分 我说一屏内的打开后缓存"）：侧栏 / 左栏要知道 store 什么时候变了。
/// 手机侧栏第一次打开以后关上只是藏起来（`ContentView.SideMenuOverlay`），藏着的时候 store 每变一次
/// （输入框每打一个字都算）不传进来，只记一笔"错过了"；再打开时补传一次，列表照最新的数据对一遍。
/// iPad 左栏和"选择"页一直开着，照旧每次都传。
@MainActor
final class SessionListUpdates: ObservableObject {
    /// 再打开的那一下（侧栏回到最上面、清掉没收尾的拖动）。
    let reopened = PassthroughSubject<Void, Never>()
    private(set) var isLive: Bool
    private(set) var missed = false
    #if DEBUG
    /// 回归用：传过去几次、藏着时攒下几次（技术原则第 49 条，证明"藏着不传"这条路走到过）。
    private(set) var forwarded = 0
    private(set) var held = 0
    #endif
    private var subscription: AnyCancellable?

    /// `live`：第 307 条起手机侧栏打开 App 时就先建好藏着（`ContentView`），那时传 false，一开始就攒着不传。
    init(store: ChatStore, live: Bool = true) {
        isLive = live
        subscription = store.objectWillChange.sink { [weak self] _ in
            MainActor.assumeIsolated { self?.storeWillChange() }
        }
    }

    private func storeWillChange() {
        if isLive {
            #if DEBUG
            forwarded += 1
            #endif
            objectWillChange.send()
        } else {
            #if DEBUG
            held += 1
            #endif
            missed = true
        }
    }

    func setLive(_ live: Bool) {
        guard live != isLive else { return }
        isLive = live
        guard live else { return }
        reopened.send()
        if missed {
            missed = false
            objectWillChange.send()
        }
    }
}

/// 第 286 条（11-28 用户："两个整块都能收起"、"可以一下子完全收起"）：两整块（对话分组、收藏夹）收没收起。
/// 侧栏和"选择"页用同一对记号（存在本机设置里），下次打开还是上次的样子。
struct SessionBlockCollapse: Equatable {
    static let groupsKey = "sidebarGroupsBlockCollapsed"
    static let favoritesKey = "sidebarFavoritesBlockCollapsed"

    var groups: Bool
    var favorites: Bool
}

/// 第 282 条：侧栏一次画多少行。打开时先画第一屏那些，之后每帧多画一批，直到画完；从上往下分
/// （对话分组里展开的 → 收藏夹里展开的 → 其他对话），和屏幕上的先后一样。画完以后不再限（`limit == .max`），
/// 也不再算这些数。分组名、收藏夹名这些标题行一直都画（很少几行）。第 286 条：整块收起的那块不画。
struct SessionRowQuota {
    /// 手机一屏大约 12 行、iPad 竖着大约 20 行，第一帧先画这么多。
    static let firstScreen = 16
    /// 之后每帧多画这么多（模拟器上一行建好、排好约 0.6ms，见 tests/results/20261128-282-first-open-stall）。
    static let batch = 12
    static let unlimited = SessionRowQuota()

    /// 分组、收藏夹的编号不会重，放在一起。
    private var folderCaps: [UUID: Int] = [:]
    private var othersCap = Int.max
    private var isUnlimited = true

    private init() {}

    @MainActor
    init(limit: Int, store: ChatStore, collapse: SessionBlockCollapse) {
        guard limit != .max else { return }
        isUnlimited = false
        var left = limit
        func take(_ count: Int) -> Int {
            let granted = min(count, left)
            left -= granted
            return granted
        }
        for folder in Self.expandedFolders(store, collapse: collapse) {
            folderCaps[folder.id] = take(store.sessions(inFolder: folder).count)
        }
        othersCap = take(store.ungroupedSessions.count)
    }

    func rows(inFolder id: UUID) -> Int { isUnlimited ? .max : folderCaps[id] ?? 0 }
    var otherRows: Int { isUnlimited ? .max : othersCap }

    /// 不限的话一共要画几行。
    @MainActor
    static func totalRows(_ store: ChatStore, collapse: SessionBlockCollapse) -> Int {
        expandedFolders(store, collapse: collapse).reduce(store.ungroupedSessions.count) { total, folder in
            total + store.sessions(inFolder: folder).count
        }
    }

    /// 从上往下、看得见行的那些文件夹（整块没收起、自己展开着）。
    @MainActor
    private static func expandedFolders(_ store: ChatStore, collapse: SessionBlockCollapse) -> [FavoriteFolder] {
        (collapse.groups ? [] : store.conversationGroups.filter(\.isExpanded))
            + (collapse.favorites ? [] : store.favoriteFolders.filter(\.isExpanded))
    }

    #if DEBUG
    /// 回归用：补画走了几步、最后一次补完时一共几行。
    @MainActor static var growthSteps = 0
    @MainActor static var lastCompletedTotal = -1
    #endif
}

private struct SessionRowGrowth: ViewModifier {
    @Binding var limit: Int
    let store: ChatStore
    let collapse: SessionBlockCollapse

    func body(content: Content) -> some View {
        content.task {
            while limit != .max, !Task.isCancelled {
                await FrameStep.next()
                guard !Task.isCancelled else { return }
                let total = SessionRowQuota.totalRows(store, collapse: collapse)
                #if DEBUG
                SessionRowQuota.growthSteps += 1
                #endif
                if limit + SessionRowQuota.batch >= total {
                    limit = .max
                    #if DEBUG
                    SessionRowQuota.lastCompletedTotal = total
                    #endif
                } else {
                    limit += SessionRowQuota.batch
                }
            }
        }
    }
}

extension View {
    /// 第 282 条：第一帧只画 `SessionRowQuota.firstScreen` 行，之后每帧多画一批，画完为止。
    func growingSessionRows(_ limit: Binding<Int>, store: ChatStore, collapse: SessionBlockCollapse) -> some View {
        modifier(SessionRowGrowth(limit: limit, store: store, collapse: collapse))
    }
}

/// 等下一帧（这一帧画出去以后）再接着干。第 282 条侧栏、用量统计分帧补画用。
@MainActor
enum FrameStep {
    static func next() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let waiter = FrameWaiter(continuation)
            CADisplayLink(target: waiter, selector: #selector(FrameWaiter.tick(_:))).add(to: .main, forMode: .common)
        }
    }

    private final class FrameWaiter: NSObject {
        private var continuation: CheckedContinuation<Void, Never>?

        init(_ continuation: CheckedContinuation<Void, Never>) {
            self.continuation = continuation
        }

        @objc func tick(_ link: CADisplayLink) {
            link.invalidate()
            continuation?.resume()
            continuation = nil
        }
    }
}

// MARK: - 侧边栏（手机、iPad 共用）

/// 第 275、277、278 条（2026-11-28）：侧边栏的对话列表。
/// 第 303 条（11-30 用户照原型改："主要是侧边 设置的问题 还有统计"）从上到下：
/// 顶上 Hesper 图标和名字、右边"选择"（用户："b留着"），下面一条整宽的"新对话"（这两样不跟着滑）→
/// 对话分组（标题右边＋新建分组；原来顶上单独一个"新建对话分组"按钮，去掉了）→ 收藏夹（标题右边＋新建收藏夹）→
/// 其他对话（既没分组也没收藏的；新对话默认在这里）→ 最下面"设置"一行。
/// 三段一直都在（没有分组时也留着标题和＋）；行直接铺在侧栏底色上，不再一张张卡片（第 131 条的卡片 → 原型的平铺）。
struct SessionSidebar: View {
    /// 第 282 条：不直接盯 store（那样输入框每打一个字整列都要重新对一遍），改盯 `updates`：
    /// 手机侧栏藏着时它先攒着，iPad 左栏它照旧每次都传。
    let store: ChatStore
    @ObservedObject var updates: SessionListUpdates
    /// 点开了一个对话、开了新对话（手机上收起侧边栏）。
    let onOpenSession: () -> Void
    let onOpenSettings: () -> Void
    @StateObject private var drag = SessionDragState()
    /// 第 282 条：这次画到第几行（`.max` = 都画了）。
    @State private var rowLimit = SessionRowQuota.firstScreen
    @State private var pendingDeletion: ChatSession?
    /// 要删的分组或收藏夹。
    @State private var pendingFolderDeletion: FavoriteFolder?
    /// 删的是收藏夹（标题跟着它，免得弹窗收起那一下标题变回"删除分组？"）。
    @State private var deletingFavoriteFolder = false
    @State private var groupNaming: SessionGroupNaming?
    @State private var renameTarget: ChatSession?
    @State private var renameTitle = ""
    @State private var showingSelection = false
    /// 第 286 条：两整块收没收起（和"选择"页同一对记号）。
    @AppStorage(SessionBlockCollapse.groupsKey) private var groupsCollapsed = false
    @AppStorage(SessionBlockCollapse.favoritesKey) private var favoritesCollapsed = false

    init(
        store: ChatStore,
        updates: SessionListUpdates,
        onOpenSession: @escaping () -> Void = {},
        onOpenSettings: @escaping () -> Void
    ) {
        self.store = store
        self.updates = updates
        self.onOpenSession = onOpenSession
        self.onOpenSettings = onOpenSettings
    }

    private var collapse: SessionBlockCollapse {
        SessionBlockCollapse(groups: groupsCollapsed, favorites: favoritesCollapsed)
    }

    var body: some View {
        // 第 282 条：先画第一屏的行，之后每帧多画一批（画完以后 quota 不限，也不再算）。
        let quota = rowLimit == .max ? SessionRowQuota.unlimited
            : SessionRowQuota(limit: rowLimit, store: store, collapse: collapse)
        ScrollViewReader { scroller in
            ScrollView {
                SessionSections(
                    store: store,
                    updates: updates,
                    drag: drag,
                    quota: quota,
                    groupsCollapsed: $groupsCollapsed,
                    favoritesCollapsed: $favoritesCollapsed,
                    flat: true,
                    onAddFolder: { favorite in
                        groupNaming = .create(moving: [], favorite: favorite)
                    },
                    dragIDs: { [$0.id] }
                ) { session in
                    menuRow(session)
                } groupAccessory: { folder in
                    folderAccessory(folder)
                }
                // 第 131 条：左右 20 → 10，铺满一些（用户："左右两边可以铺的更满一些"）。
                .padding(.horizontal, 10)
                .padding(.top, 8)
                .padding(.bottom, 20)
                .id(sessionSidebarTop)
            }
            .background { SessionIdleDropArea(drag: drag) }
            // 第 131 条：列表从标题栏和底下按钮底下滚过去，边缘不再一刀切（用户："上下边界是否可以不那么硬"）。
            .drawerBars {
                brandBar
            } bottom: {
                settingsRow
            }
            // 手机侧栏关上是藏起来、不再拆掉（第 282 条），原来每次打开都从最上面开始、拖动收尾，这里照旧：
            // 再打开时回到最上面（侧栏这时还在屏幕左边外面，看不见这一下）、清掉没收尾的拖动。
            .onReceive(updates.reopened) {
                drag.finish()
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    scroller.scrollTo(sessionSidebarTop, anchor: .top)
                }
            }
        }
        .growingSessionRows($rowLimit, store: store, collapse: collapse)
        .onDisappear { drag.finish() }
        .sessionDeletionConfirmation(store: store, pendingSession: $pendingDeletion)
        .sessionGroupNameAlert(store: store, naming: $groupNaming)
        .alert(
            deletingFavoriteFolder ? "删除收藏夹？" : "删除分组？",
            isPresented: Binding(
                get: { pendingFolderDeletion != nil },
                set: { if !$0 { pendingFolderDeletion = nil } }
            ),
            presenting: pendingFolderDeletion
        ) { folder in
            Button("取消", role: .cancel) { pendingFolderDeletion = nil }
            Button("删除", role: .destructive) {
                pendingFolderDeletion = nil
                withAnimation(.easeInOut(duration: 0.2)) {
                    store.deleteFolder(folder)
                }
            }
        } message: { folder in
            if folder.isConversationGroup {
                Text("“\(folder.name)”里的对话会回到“其他对话”，不会被删除。")
            } else {
                Text("“\(folder.name)”里的对话会取消收藏，不会被删除。")
            }
        }
        .alert(
            "重命名对话",
            isPresented: Binding(
                get: { renameTarget != nil },
                set: { if !$0 { renameTarget = nil } }
            )
        ) {
            TextField("对话名称", text: $renameTitle)
            Button("取消", role: .cancel) { renameTarget = nil }
            Button("保存") {
                if let renameTarget {
                    store.renameSession(renameTarget, title: renameTitle)
                }
                renameTarget = nil
            }
        }
        .fullScreenCover(isPresented: $showingSelection) {
            SessionSelectionView(store: store)
        }
    }

    /// 顶上：Hesper 图标和名字，右边"选择"（第 277 条，第 303 条从原来顶上那一栏挪来）；下面"新对话"一行。
    /// 第 307 条（12-02 用户照 Codex 的"会话侧栏"稿）：图标小一点、名字大一点不那么粗，"选择"灰字；
    /// "新对话"不再是整宽浅底块，改成一行：主题色的笔 + 粗字、靠左，下面一条细线。颜色跟主题（11-30 用户"颜色按照当前的不改"）。
    private var brandBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                // 第 307 条：小图另放一张（96 像素），不用每次把 960 的那张缩成 31 点。
                Image("HesperMark")
                    .resizable()
                    .scaledToFill()
                    .frame(width: 31, height: 31)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityHidden(true)

                Text(AboutPage.appName)
                    .font(.system(.title, design: .serif).weight(.medium))
                    .foregroundStyle(.primary)

                Spacer(minLength: 8)

                Button {
                    showingSelection = true
                } label: {
                    Text("选择")
                        .font(.subheadline)
                        .padding(.horizontal, 10)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
            // 图标、新对话的笔、下面各行的字左边对齐（稿子里都在一条线上）。
            .padding(.leading, 10)

            Button {
                store.createSession()
                onOpenSession()
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "square.and.pencil")
                        .font(.title3)
                        .foregroundStyle(Color.accentColor)
                    Text("新对话")
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("新会话")
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 4)
        // 第 303 条（11-30 用户："有的重叠了"）：上下两栏不透明，行从底下滚过去时看不见字叠在一起；往上铺到状态栏后面。
        .background(Color(.systemGroupedBackground).ignoresSafeArea(edges: .top))
        .overlay(alignment: .bottom) { Divider().padding(.horizontal, 14) }
    }

    /// 最下面"设置"一行（第 303 条：原来是整宽的实心大按钮；第 307 条照稿子改灰字）。
    private var settingsRow: some View {
        Button(action: onOpenSettings) {
            Label("设置", systemImage: "gearshape")
                .font(.body)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .padding(.horizontal, 14)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color(.systemGroupedBackground).ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { Divider().padding(.horizontal, 14) }
    }

    private func menuRow(_ session: ChatSession) -> some View {
        SessionMenuRow(
            session: session,
            displayTitle: store.displayTitle(for: session),
            isSending: store.isSending(sessionID: session.id),
            isSelected: session.id == store.selectedSession?.id,
            groups: store.conversationGroups,
            favorites: store.favoriteFolders,
            onSelect: {
                store.selectSession(session)
                onOpenSession()
            },
            onRename: {
                renameTitle = session.title
                renameTarget = session
            },
            onMoveToGroup: { groupID in
                withAnimation(.easeInOut(duration: 0.2)) {
                    store.setConversationGroup(groupID, for: [session.id])
                }
            },
            onNewGroup: {
                groupNaming = .create(moving: [session.id])
            },
            onMoveToFavorite: { folderID in
                withAnimation(.easeInOut(duration: 0.2)) {
                    store.setFavoriteFolder(folderID, for: [session.id])
                }
            },
            onNewFavorite: {
                groupNaming = .create(moving: [session.id], favorite: true)
            },
            onDelete: {
                pendingDeletion = session
            }
        )
        // 第 282 条：没变的行不再重算（侧栏每帧补新行、再打开补一次、iPad 打字时）。
        .equatable()
    }

    /// 分组名、收藏夹名那一行右边：＋ 在这里面开新对话；"…"重命名、删除（第 286 条收藏夹也有）。
    private func folderAccessory(_ folder: FavoriteFolder) -> some View {
        let kind = folder.isConversationGroup ? "分组" : "收藏夹"
        return HStack(spacing: 0) {
            Button {
                if store.createSession(inFolder: folder.id) {
                    onOpenSession()
                }
            } label: {
                Image(systemName: "plus")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 34, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("在\(folder.name)里新建对话")

            Menu {
                Button {
                    groupNaming = .rename(folder)
                } label: {
                    Label("重命名\(kind)", systemImage: "pencil")
                }
                Button(role: .destructive) {
                    deletingFavoriteFolder = !folder.isConversationGroup
                    pendingFolderDeletion = folder
                } label: {
                    Label("删除\(kind)", systemImage: "trash")
                }
            } label: {
                // 第 307 条：和对话行的"…"一样小。
                Image(systemName: "ellipsis")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 34, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(kind)操作")
        }
    }
}

/// 侧栏最上面（再打开时滚回这里，第 282 条）。
private let sessionSidebarTop = "session-sidebar-top"

// MARK: - 分组 + 收藏夹 + 其他对话（侧边栏和"选择"共用）

/// 对话分组一段、收藏夹一段（第 286 条起和分组一个做法，"选择"里也列）、其他对话一段。每一行都能长按拖：
/// 拖到两行之间，交界处出一条线（第 281 条，原来第 278 条的"轻轻让开"会抖）；拖到分组名、收藏夹名上那一行变色，松手放进去；
/// 拖到"其他对话"小字上就移出分组、取消收藏。拖起来震一下，每换一个位置轻震一下。
/// 一个对话可以同时在一个分组和一个收藏夹里，两处都列出来。
struct SessionSections<Row: View, GroupAccessory: View>: View {
    /// 第 282 条：盯 `updates` 不直接盯 store（见 `SessionListUpdates`）。
    let store: ChatStore
    @ObservedObject var updates: SessionListUpdates
    @ObservedObject var drag: SessionDragState
    /// 第 282 条：这一帧每段画几行（先第一屏，之后每帧多一批）。
    let quota: SessionRowQuota
    /// 第 286 条：两整块收没收起；点"对话分组""收藏夹"那两行小字切换。
    @Binding var groupsCollapsed: Bool
    @Binding var favoritesCollapsed: Bool
    /// 第 303 条：侧栏照原型平铺（不画卡片、行间不画线，分组里的行往里缩一点）；"选择"页照旧一张张卡片。
    let flat: Bool
    /// 第 303 条：侧栏"对话分组""收藏夹"标题右边的＋（参数：是不是收藏夹）。有它时两段一直留着，空的也有标题。
    let onAddFolder: ((Bool) -> Void)?
    /// 按住这一行拖起来时带走哪些对话（"选择"里勾了的一起走）。
    let dragIDs: (ChatSession) -> [UUID]
    let row: (ChatSession) -> Row
    let groupAccessory: (FavoriteFolder) -> GroupAccessory

    init(
        store: ChatStore,
        updates: SessionListUpdates,
        drag: SessionDragState,
        quota: SessionRowQuota,
        groupsCollapsed: Binding<Bool>,
        favoritesCollapsed: Binding<Bool>,
        flat: Bool = false,
        onAddFolder: ((Bool) -> Void)? = nil,
        dragIDs: @escaping (ChatSession) -> [UUID],
        @ViewBuilder row: @escaping (ChatSession) -> Row,
        @ViewBuilder groupAccessory: @escaping (FavoriteFolder) -> GroupAccessory
    ) {
        self.store = store
        self.updates = updates
        self.drag = drag
        self.quota = quota
        _groupsCollapsed = groupsCollapsed
        _favoritesCollapsed = favoritesCollapsed
        self.flat = flat
        self.onAddFolder = onAddFolder
        self.dragIDs = dragIDs
        self.row = row
        self.groupAccessory = groupAccessory
    }

    var body: some View {
        let groups = store.conversationGroups
        let favorites = store.favoriteFolders
        let others = store.ungroupedSessions
        // 第 303 条：侧栏三段一直都在（有＋的话），"选择"页照旧有才列。
        let keepsBlocks = onAddFolder != nil
        let hasFolders = !groups.isEmpty || !favorites.isEmpty
        let labelsOthers = hasFolders || keepsBlocks
        // 第 282 条：其他对话这一段还没轮到画（前面几段先把第一屏占满了）就先不出，轮到了再出。
        let shownOthers = others.isEmpty ? 0 : quota.otherRows

        // 第 307 条（照 Codex 的"会话侧栏"稿）：侧栏"对话分组""收藏夹"两行挨着，"其他对话"上面一条细线隔开。
        VStack(alignment: .leading, spacing: flat ? 0 : 18) {
            if !groups.isEmpty || keepsBlocks {
                folderBlock(title: "对话分组", folders: groups, favorite: false, collapsed: $groupsCollapsed)
            }

            if !favorites.isEmpty || keepsBlocks {
                folderBlock(title: "收藏夹", folders: favorites, favorite: true, collapsed: $favoritesCollapsed)
            }

            // 只有一段时不写小字；有分组、收藏夹（或侧栏）时写"其他对话"，拖到这几个字上就移出分组、取消收藏。
            if shownOthers > 0 || (labelsOthers && (keepsBlocks || !drag.ids.isEmpty)) {
                VStack(alignment: .leading, spacing: flat ? 2 : 10) {
                    if labelsOthers {
                        SessionSectionLabel(title: "其他对话", highlighted: drag.slot == .into(group: nil), small: flat)
                            .onDrop(of: [SessionDragState.type], delegate: SessionIntoDropDelegate(groupID: nil, drag: drag, store: store))
                    }

                    if shownOthers > 0 {
                        VStack(spacing: 0) {
                            rows(others, groupID: nil, shown: shownOthers)
                        }
                        .background(flat ? Color.clear : Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
                    }
                }
                // 第 307 条：侧栏"其他对话"上面一条细线（和"新对话"下面那条一样宽）。
                .padding(.top, flat ? 12 : 0)
                .overlay(alignment: .top) {
                    if flat {
                        Divider().padding(.horizontal, 4)
                    }
                }
                .padding(.top, flat ? 12 : 0)
            }
        }
    }

    /// 一整块（对话分组或收藏夹）：上面一行小字能点着收起整块（收起后只剩这一行），右边＋新建（侧栏）；
    /// 下面列各个文件夹（"选择"页是一张卡片，侧栏平铺）。
    @ViewBuilder
    private func folderBlock(title: String, folders: [FavoriteFolder], favorite: Bool, collapsed: Binding<Bool>) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            SessionBlockTitle(
                title: title,
                collapsed: collapsed.wrappedValue,
                // 第 307 条：侧栏标题前面加图标（稿子：文件夹 / 星），"选择"页照旧没有。
                systemImage: flat ? (favorite ? "star" : "folder") : nil,
                onAdd: onAddFolder.map { add in { add(favorite) } }
            ) {
                withAnimation(SessionFoldMotion.animation) {
                    collapsed.wrappedValue.toggle()
                }
            }

            if !folders.isEmpty {
                SessionFoldContainer(isOpen: !collapsed.wrappedValue) {
                    VStack(spacing: 0) {
                        ForEach(folders) { folder in
                            if flat {
                                // 第 307 条（稿子）：侧栏里各个分组 / 收藏夹往里缩，左边一条竖细线。
                                VStack(spacing: 0) {
                                    folderSection(folder)
                                }
                                .padding(.leading, 12)
                                .overlay(alignment: .leading) {
                                    HStack(spacing: 0) { Divider() }
                                }
                                .padding(.leading, 14)
                            } else {
                                folderSection(folder)

                                if folder.id != folders.last?.id {
                                    Divider()
                                        .padding(.leading, 48)
                                }
                            }
                        }
                    }
                    .background(flat ? Color.clear : Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
                    .padding(.top, flat ? 2 : 10)
                }
            }
        }
    }

    @ViewBuilder
    private func folderSection(_ folder: FavoriteFolder) -> some View {
        let members = store.sessions(inFolder: folder)

        SessionGroupHeader(
            group: folder,
            count: members.count,
            highlighted: drag.slot == .into(group: folder.id),
            flat: flat,
            accessory: groupAccessory(folder)
        ) {
            withAnimation(SessionFoldMotion.animation) {
                store.toggleFolderExpansion(folder)
            }
        }
        .onDrop(of: [SessionDragState.type], delegate: SessionIntoDropDelegate(groupID: folder.id, drag: drag, store: store))

        SessionFoldContainer(isOpen: folder.isExpanded) {
            VStack(spacing: 0) {
                if members.isEmpty {
                    // 第 280 条：空的也列着，写一句"还没有对话"（第 286 条起分组也这样）。
                    Text("还没有对话")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        // 第 307 条：侧栏这里已经整块往里缩了，和组里各行的字对齐。
                        .padding(.leading, flat ? 14 : 48)
                        .padding(.bottom, flat ? 8 : 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    let shown = quota.rows(inFolder: folder.id)
                    if shown > 0 {
                        if !flat {
                            Divider()
                                .padding(.leading, 48)
                        }
                        rows(members, groupID: folder.id, shown: shown)
                    }
                }
            }
        }
    }

    /// `shown`：这一帧画前几行（第 282 条）。前后是谁、是不是这一段最后一行，照整段算。
    /// `groupID`：这一段是哪个分组或收藏夹（nil = 其他对话）。
    @ViewBuilder
    private func rows(_ list: [ChatSession], groupID: UUID?, shown: Int) -> some View {
        ForEach(Array(list.prefix(shown).enumerated()), id: \.element.id) { index, session in
            VStack(spacing: 0) {
                if !flat, index > 0 {
                    Divider()
                        .padding(.leading, 48)
                }
                row(session)
                    // 第 278 条：拖起来以后原来那一行变淡，看得出是从哪拿起来的。
                    .opacity(drag.ids.contains(session.id) ? 0.35 : 1)
                // 第 307 条（12-02 用户照 Codex 的"会话侧栏"稿）：侧栏各行不再一块块浅底（第 303 条 11-30 加的），
                // 直接铺在底色上，只有当前那行有浅底和左边短线（`SessionMenuRow`）；分组里的往里缩改在整组上（`folderBlock`）。
            }
            // 第 281 条：落点画成一条线，盖在两行交界上，不挪任何一行（原来撑开 14 点的缝会把手指下的行推走，落点来回跳）。
            .overlay(alignment: .top) {
                if drag.slot == .before(session.id, group: groupID) {
                    SessionDropLine()
                        .offset(y: index > 0 ? -1 : 1)
                }
            }
            .overlay(alignment: .bottom) {
                if index == list.count - 1, drag.slot == .end(group: groupID) {
                    SessionDropLine()
                        .offset(y: -1)
                }
            }
            .contentShape(Rectangle())
            .onDrag {
                drag.begin(dragIDs(session), sessionID: session.id, from: groupID)
            } preview: {
                SessionDragPreview(title: store.displayTitle(for: session), count: dragIDs(session).count)
            }
            .onDrop(
                of: [SessionDragState.type],
                delegate: SessionRowDropDelegate(
                    sessionID: session.id,
                    groupID: groupID,
                    nextID: index + 1 < list.count ? list[index + 1].id : nil,
                    drag: drag,
                    store: store
                )
            )
        }
    }
}

/// 第 281 条（11-28 用户："改成这个两个中间加条线 两头空中间实的那种渐变"）：落点那条线，主题色，两头渐渐淡没、中间实。
struct SessionDropLine: View {
    var body: some View {
        LinearGradient(
            stops: [
                .init(color: Color.accentColor.opacity(0), location: 0),
                .init(color: Color.accentColor, location: 0.3),
                .init(color: Color.accentColor, location: 0.7),
                .init(color: Color.accentColor.opacity(0), location: 1)
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
        .frame(height: 2)
        .clipShape(Capsule())
        .padding(.horizontal, 10)
        .allowsHitTesting(false)
        .transition(.opacity)
    }
}

/// 第 286 条（11-29 用户："对话分组和收藏夹收起来的时候动画稍微丝滑一些"）：整块、单个文件夹收起展开共用的动画。
/// 原来 0.16 秒 easeInOut、内容直接淡掉，下面的一下跳上来；改成稍慢、收尾柔和的曲线。
enum SessionFoldMotion {
    static let animation = Animation.smooth(duration: 0.32)
}

/// 收起展开的那块：展开时从标题下面往下滑出来、边滑边显出来，收起时反过来收回标题下面；外面这层跟着变高变矮、超出的裁掉，
/// 看着是"折进去"，不是原来那样一下淡掉。收起时里面不画（侧栏的行数照旧省着，第 282 条）。
struct SessionFoldContainer<Content: View>: View {
    let isOpen: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            if isOpen {
                content()
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .clipped()
    }
}

/// 第 286 条（11-28 用户："点击全部收起 而不是简单的那个小三角"）："对话分组""收藏夹"那一行小灰字：名字、有几个、箭头，
/// 整行点一下收起 / 展开整块。收起后这一行留着（11-28 用户："留着吧"）。
/// 第 303 条：右边＋新建分组 / 收藏夹（侧栏；用户："应该在边上改一下加一个"）；箭头在字后面，字和下面各行的字对齐（11-30 用户"错位了"）。
struct SessionBlockTitle: View {
    let title: String
    let collapsed: Bool
    /// 第 307 条：侧栏标题前面的图标（稿子：对话分组是文件夹、收藏夹是星）；有它时这一行和对话行一样高。
    var systemImage: String? = nil
    var onAdd: (() -> Void)?
    let onToggle: () -> Void

    var body: some View {
        let rowHeight: CGFloat = systemImage == nil ? 32 : 44
        HStack(spacing: 0) {
            Button(action: onToggle) {
                // 11-30 用户（"错位了"）：字和下面各行的字对齐，箭头放在字后面。
                HStack(spacing: 11) {
                    if let systemImage {
                        Image(systemName: systemImage)
                            .font(.body)
                            .frame(width: 20)
                    }
                    HStack(spacing: 5) {
                        Text(title)
                            .font(.subheadline.weight(.semibold))
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.bold))
                            .rotationEffect(.degrees(collapsed ? 0 : 90))
                    }
                    Spacer(minLength: 4)
                }
                .foregroundStyle(.secondary)
                .padding(.leading, 14)
                .frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(collapsed ? "展开\(title)" : "收起\(title)")

            if let onAdd {
                Button(action: onAdd) {
                    Image(systemName: "plus")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 40, height: rowHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(title == "收藏夹" ? "新建收藏夹" : "新建对话分组")
            }
        }
    }
}

/// 段落上面的小灰字（"其他对话"）。拖到上面时变成主题色。
struct SessionSectionLabel: View {
    let title: String
    let highlighted: Bool
    /// 第 307 条：侧栏里是更小的灰字（稿子）；"选择"页照旧。
    var small = false

    var body: some View {
        Text(title)
            .font(small ? .caption.weight(.semibold) : .subheadline.weight(.semibold))
            .foregroundStyle(highlighted ? Color.accentColor : .secondary)
            .padding(.leading, 14)
            .frame(maxWidth: .infinity, minHeight: small ? 28 : 32, alignment: .leading)
            .background(highlighted ? Color.accentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
    }
}

/// 分组名那一行：能收起的箭头、文件夹图标（收藏夹是星）、名字、几个对话，右边接＋和"…"（侧边栏）。拖到上面时整行变色。
/// 第 303 条：图标不再填色，箭头放在个数后面（11-30 用户"错位了"：图标和"其他对话"各行的字对齐）。
struct SessionGroupHeader<Accessory: View>: View {
    let group: FavoriteFolder
    let count: Int
    let highlighted: Bool
    /// 第 307 条：侧栏照稿子——前面是箭头（图标已经在整块标题上），名字灰一点小一点，个数更小；"选择"页照旧。
    var flat = false
    let accessory: Accessory
    let onToggle: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onToggle) {
                if flat {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(group.isExpanded ? 90 : 0))
                            .frame(width: 14)

                        Text(group.name)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)

                        Text("\(count)")
                            .font(.caption)
                            .foregroundStyle(.tertiary)

                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                } else {
                    HStack(spacing: 8) {
                        Image(systemName: group.isConversationGroup ? "folder" : "star")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(width: 20)

                        Text(group.name)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        Text("\(count)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)

                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(group.isExpanded ? 90 : 0))

                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(group.isExpanded ? "折叠\(group.name)" : "展开\(group.name)")

            accessory
        }
        .padding(.leading, flat ? 2 : 14)
        .padding(.trailing, 2)
        .frame(height: 44)
        .background(highlighted ? Color.accentColor.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 12))
        .contentShape(Rectangle())
    }
}

// MARK: - 一行对话（侧边栏）

struct SessionMenuRow: View, Equatable {
    let session: ChatSession
    let displayTitle: String
    let isSending: Bool
    let isSelected: Bool
    let groups: [FavoriteFolder]
    let favorites: [FavoriteFolder]
    let onSelect: () -> Void
    let onRename: () -> Void
    /// 第 275 条（11-28 用户："这个三个点也加入放入对话分组"）：nil = 移出分组。
    let onMoveToGroup: (UUID?) -> Void
    let onNewGroup: () -> Void
    /// 第 286 条：收藏照分组来，nil = 取消收藏。
    let onMoveToFavorite: (UUID?) -> Void
    let onNewFavorite: () -> Void
    let onDelete: () -> Void

    /// 第 282 条：只比这一行画出来用到的值，闭包不比（闭包里用到的对话标题、编号都在比的里面）。
    /// 第 303 条起行里不写时间，`updatedAt` 不再比。
    nonisolated static func == (lhs: SessionMenuRow, rhs: SessionMenuRow) -> Bool {
        lhs.session.id == rhs.session.id
            && lhs.session.title == rhs.session.title
            && lhs.session.favoriteFolderID == rhs.session.favoriteFolderID
            && lhs.session.conversationGroupID == rhs.session.conversationGroupID
            && lhs.displayTitle == rhs.displayTitle && lhs.isSending == rhs.isSending
            && lhs.isSelected == rhs.isSelected && lhs.groups == rhs.groups
            && lhs.favorites == rhs.favorites
    }

    /// 在哪个分组、哪个收藏夹里（找不到了的不算）。
    private var currentGroupID: UUID? {
        session.conversationGroupID.flatMap { id in groups.contains { $0.id == id } ? id : nil }
    }

    private var currentFavoriteID: UUID? {
        session.favoriteFolderID.flatMap { id in favorites.contains { $0.id == id } ? id : nil }
    }

    /// 子菜单里列出各个分组（或收藏夹），现在在的那个打勾。
    @ViewBuilder
    private func folderChoices(_ folders: [FavoriteFolder], current: UUID?, onPick: @escaping (UUID?) -> Void) -> some View {
        ForEach(folders) { folder in
            Button {
                if folder.id != current {
                    onPick(folder.id)
                }
            } label: {
                if folder.id == current {
                    Label(folder.name, systemImage: "checkmark")
                } else {
                    Text(folder.name)
                }
            }
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onSelect) {
                // 第 303 条（照原型）：一行只写标题，不再有前面的小图标和下面的时间。
                HStack(spacing: 10) {
                    Text(displayTitle)
                        .font(.body.weight(isSelected ? .semibold : .regular))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    if isSending {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityLabel("正在生成回复")
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // 第 286 条（11-28 用户："放入对话分组这个 改成两个 移出分组 和 更换分组 只能在一个组里面"）：
            // 不在分组里是"放入分组 ›"；在分组里是"更换分组 ›"和"移出分组"。收藏一样："收藏到 ›"，收藏了是"更换收藏夹 ›"和"取消收藏"。
            Menu {
                Button(action: onRename) {
                    Label("重命名对话", systemImage: "pencil")
                }

                Menu {
                    folderChoices(groups, current: currentGroupID, onPick: onMoveToGroup)
                    Button(action: onNewGroup) {
                        Label("新建分组…", systemImage: "folder.badge.plus")
                    }
                } label: {
                    Label(currentGroupID == nil ? "放入分组" : "更换分组", systemImage: "folder")
                }

                if currentGroupID != nil {
                    Button {
                        onMoveToGroup(nil)
                    } label: {
                        Label("移出分组", systemImage: "folder.badge.minus")
                    }
                }

                Menu {
                    folderChoices(favorites, current: currentFavoriteID, onPick: onMoveToFavorite)
                    Button(action: onNewFavorite) {
                        Label("新建收藏夹…", systemImage: "star.square.on.square")
                    }
                } label: {
                    Label(currentFavoriteID == nil ? "收藏到" : "更换收藏夹", systemImage: currentFavoriteID == nil ? "star" : "star.fill")
                }

                if currentFavoriteID != nil {
                    Button {
                        onMoveToFavorite(nil)
                    } label: {
                        Label("取消收藏", systemImage: "star.slash")
                    }
                }

                Divider()

                Button(role: .destructive, action: onDelete) {
                    Label("删除对话", systemImage: "trash")
                }
            } label: {
                // 第 307 条：稿子里"…"小一点、淡一点。
                Image(systemName: "ellipsis")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 38, height: 38)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("对话操作")
        }
        .padding(.leading, 14)
        .padding(.trailing, 2)
        // 第 131 条：72 → 56；第 303 条只剩一行标题，56 → 44。
        .frame(height: 44)
        .contentShape(Rectangle())
        // 第 307 条（稿子）：各行不带底色，只有当前那行浅底 + 左边一小条主题色短线（字本来就加粗）。
        .background {
            if isSelected {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.accentColor.opacity(0.12))
            }
        }
        .overlay(alignment: .leading) {
            if isSelected {
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: 2.5, height: 16)
                    .accessibilityHidden(true)
            }
        }
    }
}

// MARK: - 选择（第 277 条）

/// 第 277 条（11-28 用户："加一个按键——选择 点击的时候进入全屏这个对话页 然后可以全选 全不选 可以删除 可以一起移动到xxx对话分组/收藏分组
/// 也可以一个一个单独的上下移动 这个移动到xx分组是 长按拖动到xx 不全选也一样"；"全选边上一个圆 选了里面有对勾 反之则无"）。
/// 全屏列表：左上角圆圈 + "全选"（全勾上时圆里打勾，再点全不选）；每行前面一个圈；底下"删除"和"移到…"（分组、收藏夹）；
/// 长按拖动和侧边栏一样，按住的那行勾着就带着所有勾了的一起走，没勾就只拖它。
/// 第 286 条（11-28 用户："收藏也可以"）：收藏夹那一段也列，能拖进拖出、一次移进移出好几个；两整块收没收起和侧栏一样。
struct SessionSelectionView: View {
    @ObservedObject var store: ChatStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var drag = SessionDragState()
    /// 第 282 条：和侧栏一样，先画第一屏的行、之后每帧多画一批；这一页开着时 store 每次变化都传。
    @StateObject private var updates: SessionListUpdates
    @State private var rowLimit = SessionRowQuota.firstScreen
    @State private var selection = Set<UUID>()
    @State private var confirmingDelete = false
    @State private var groupNaming: SessionGroupNaming?
    @AppStorage(SessionBlockCollapse.groupsKey) private var groupsCollapsed = false
    @AppStorage(SessionBlockCollapse.favoritesKey) private var favoritesCollapsed = false

    init(store: ChatStore) {
        self.store = store
        _updates = StateObject(wrappedValue: SessionListUpdates(store: store))
    }

    private var collapse: SessionBlockCollapse {
        SessionBlockCollapse(groups: groupsCollapsed, favorites: favoritesCollapsed)
    }

    /// 勾了的，按列表里的先后（删掉了的自动不算）。
    private var selectedIDs: [UUID] {
        store.visibleSessions.map(\.id).filter(selection.contains)
    }

    private var allSelected: Bool {
        !store.visibleSessions.isEmpty && store.visibleSessions.allSatisfy { selection.contains($0.id) }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                SessionSections(
                    store: store,
                    updates: updates,
                    drag: drag,
                    quota: rowLimit == .max ? .unlimited
                        : SessionRowQuota(limit: rowLimit, store: store, collapse: collapse),
                    groupsCollapsed: $groupsCollapsed,
                    favoritesCollapsed: $favoritesCollapsed,
                    dragIDs: { session in
                        selection.contains(session.id) ? selectedIDs : [session.id]
                    }
                ) { session in
                    SessionSelectRow(
                        session: session,
                        title: store.displayTitle(for: session),
                        isSelected: selection.contains(session.id)
                    ) {
                        if selection.contains(session.id) {
                            selection.remove(session.id)
                        } else {
                            selection.insert(session.id)
                        }
                    }
                    .equatable()
                } groupAccessory: { _ in
                    EmptyView()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 20)
            }
            .growingSessionRows($rowLimit, store: store, collapse: collapse)
            .background { SessionIdleDropArea(drag: drag) }
            .background(Color(.systemGroupedBackground))
            // 11-30 用户："部分页面右滑退不出来只能点击按钮"：整屏盖上来的，自己接右滑。
            .edgeSwipeBack { dismiss() }
            .navigationTitle(selectedIDs.isEmpty ? "选择对话" : "已选 \(selectedIDs.count) 个")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        selection = allSelected ? [] : Set(store.visibleSessions.map(\.id))
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: allSelected ? "checkmark.circle.fill" : "circle")
                            Text("全选")
                        }
                    }
                    .accessibilityLabel(allSelected ? "全不选" : "全选")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                bottomBar
            }
        }
        .tint(store.settings.themeStyle.accent)
        .onDisappear { drag.finish() }
        .sessionGroupNameAlert(store: store, naming: $groupNaming)
        .alert("删除 \(selectedIDs.count) 个对话？", isPresented: $confirmingDelete) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                let ids = selectedIDs
                selection = []
                withAnimation(.easeInOut(duration: 0.2)) {
                    store.deleteSessions(ids)
                }
            }
        } message: {
            Text("此操作无法撤销。")
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 12) {
            Button {
                confirmingDelete = true
            } label: {
                Text("删除")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(selectedIDs.isEmpty ? Color.secondary : Color.red)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(Color(.secondarySystemGroupedBackground), in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)

            Menu {
                Section("对话分组") {
                    ForEach(store.conversationGroups) { group in
                        Button {
                            moveSelection(toGroup: group.id)
                        } label: {
                            Label(group.name, systemImage: "folder")
                        }
                    }
                    Button {
                        groupNaming = .create(moving: selectedIDs)
                    } label: {
                        Label("新建分组…", systemImage: "folder.badge.plus")
                    }
                    Button {
                        moveSelection(toGroup: nil)
                    } label: {
                        Label("移出分组", systemImage: "folder.badge.minus")
                    }
                }
                Section("收藏夹") {
                    ForEach(store.favoriteFolders) { folder in
                        Button {
                            store.setFavoriteFolder(folder.id, for: selectedIDs)
                            selection = []
                        } label: {
                            Label(folder.name, systemImage: "star")
                        }
                    }
                    Button {
                        groupNaming = .create(moving: selectedIDs, favorite: true)
                    } label: {
                        Label("新建收藏夹…", systemImage: "star.square.on.square")
                    }
                    Button {
                        store.setFavoriteFolder(nil, for: selectedIDs)
                        selection = []
                    } label: {
                        Label("取消收藏", systemImage: "star.slash")
                    }
                }
            } label: {
                Text("移到…")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(selectedIDs.isEmpty ? Color.secondary : Color(.systemBackground))
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(selectedIDs.isEmpty ? Color(.secondarySystemGroupedBackground) : Color.accentColor, in: Capsule())
                    .contentShape(Capsule())
            }
        }
        .disabled(selectedIDs.isEmpty)
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 10)
        .background(.bar)
    }

    private func moveSelection(toGroup groupID: UUID?) {
        let ids = selectedIDs
        selection = []
        withAnimation(.easeInOut(duration: 0.2)) {
            store.setConversationGroup(groupID, for: ids)
        }
    }
}

/// "选择"里的一行：前面一个圈（勾上了圈里打勾），点整行勾 / 不勾。
private struct SessionSelectRow: View, Equatable {
    let session: ChatSession
    let title: String
    let isSelected: Bool
    let onToggle: () -> Void

    /// 第 282 条：同 `SessionMenuRow`，没变的行不再重算。
    nonisolated static func == (lhs: SessionSelectRow, rhs: SessionSelectRow) -> Bool {
        lhs.session.id == rhs.session.id && lhs.session.updatedAt == rhs.session.updatedAt
            && lhs.title == rhs.title && lhs.isSelected == rhs.isSelected
    }

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 12) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    .frame(width: 28)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    SessionRelativeTimeText(date: session.updatedAt)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Spacer()
            }
            .padding(.horizontal, 14)
            .frame(height: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(isSelected ? Color.accentColor.opacity(0.08) : Color.clear, in: RoundedRectangle(cornerRadius: 12))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - 新建 / 重命名分组

enum SessionGroupNaming: Equatable {
    /// 新建；`moving` 是建好以后放进去的对话（从"…"或"选择"里点"新建分组…"）。
    /// 第 286 条：`favorite` 是新建收藏夹（"收藏到 › 新建收藏夹…"）。
    case create(moving: [UUID], favorite: Bool = false)
    /// 重命名分组或收藏夹。
    case rename(FavoriteFolder)
}

extension View {
    func sessionGroupNameAlert(store: ChatStore, naming: Binding<SessionGroupNaming?>) -> some View {
        modifier(SessionGroupNameAlert(store: store, naming: naming))
    }
}

private struct SessionGroupNameAlert: ViewModifier {
    @ObservedObject var store: ChatStore
    @Binding var naming: SessionGroupNaming?
    @State private var text = ""

    /// 弹窗收起那一下 `naming` 已经清了，标题、占位字照弹出时的来，免得一闪变回"新建对话分组"。
    @State private var shown: SessionGroupNaming?

    private var current: SessionGroupNaming? {
        naming ?? shown
    }

    private var isRename: Bool {
        if case .rename = current { return true }
        return false
    }

    private var isFavorite: Bool {
        switch current {
        case let .create(_, favorite): return favorite
        case let .rename(folder): return !folder.isConversationGroup
        case nil: return false
        }
    }

    private var title: String {
        switch (isRename, isFavorite) {
        case (true, true): return "重命名收藏夹"
        case (true, false): return "重命名分组"
        case (false, true): return "新建收藏夹"
        case (false, false): return "新建对话分组"
        }
    }

    func body(content: Content) -> some View {
        content
            .alert(
                title,
                isPresented: Binding(
                    get: { naming != nil },
                    set: { if !$0 { naming = nil } }
                )
            ) {
                TextField(isFavorite ? "收藏夹名称" : "分组名称", text: $text)
                Button("取消", role: .cancel) { naming = nil }
                Button(isRename ? "保存" : "新建") { commit() }
            }
            .onChange(of: naming) { _, newValue in
                guard let newValue else { return }
                shown = newValue
                if case let .rename(folder) = newValue {
                    text = folder.name
                } else {
                    text = ""
                }
            }
    }

    private func commit() {
        switch naming {
        case let .create(moving, favorite):
            withAnimation(.easeInOut(duration: 0.2)) {
                if favorite {
                    let folder = store.createFavoriteFolder(named: text)
                    if !moving.isEmpty {
                        store.setFavoriteFolder(folder.id, for: moving)
                    }
                } else {
                    let group = store.createConversationGroup(named: text)
                    if !moving.isEmpty {
                        store.setConversationGroup(group.id, for: moving)
                    }
                }
            }
        case let .rename(folder):
            store.renameFolder(folder, to: text)
        case nil:
            break
        }
        naming = nil
    }
}

// MARK: - 长按拖动（第 278 条）

/// 落点：落在某一行前面 / 落在一段最后 / 落在分组名、收藏夹名（或"其他对话"小字）上。`group` 是分组或收藏夹的编号，nil 指"其他对话"。
enum SessionDropSlot: Equatable {
    case before(UUID, group: UUID?)
    case end(group: UUID?)
    case into(group: UUID?)
}

/// 第 278 条（11-28 用户："长安后可以震动 然后出现一个位置标识 展示当前位置会放到哪里""选中的可以稍微缩小"，落点定"轻轻让开"）：
/// 一次拖动的状态。还是系统的拖放（第 157 条起就是，能自己往上下滚），只是不再一经过别的行就换位置：
/// 拖着时只标出落点（两行之间一条线 / 分组名变色；第 281 条起不再让开），松手才挪。拖起来震一下（中），换落点轻震一下，碰到分组名震一下（轻）。
@MainActor
final class SessionDragState: ObservableObject {
    /// 只在本 App 里认的数据（不是文字），拖到输入框里不会贴出一串字。
    static let type = UTType.data

    @Published private(set) var ids: [UUID] = []
    @Published private(set) var slot: SessionDropSlot?
    /// 第 286 条：从哪个分组或收藏夹拖出来的（nil = 其他对话）。拖到别处就离开它。
    private var source: UUID?
    private var token = 0

    /// 拖起来：记下带走哪些、从哪段拖出来，返回给系统的拖动对象（拖动结束时系统放掉它，借此清状态）。
    func begin(_ ids: [UUID], sessionID: UUID, from source: UUID?) -> NSItemProvider {
        token += 1
        let current = token
        self.source = source
        withAnimation(.easeInOut(duration: 0.18)) {
            self.ids = ids
            slot = nil
        }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        let provider = SessionDragItemProvider { [weak self] in
            self?.end(token: current)
        }
        let payload = Data(sessionID.uuidString.utf8)
        provider.registerDataRepresentation(forTypeIdentifier: Self.type.identifier, visibility: .ownProcess) { completion in
            completion(payload, nil)
            return nil
        }
        return provider
    }

    /// 手指移到新落点（nil = 空白处，松手不会挪）。
    func hover(_ newSlot: SessionDropSlot?) {
        guard !ids.isEmpty, newSlot != slot else { return }
        withAnimation(.easeInOut(duration: 0.18)) {
            slot = newSlot
        }
        switch newSlot {
        case .into:
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case .before, .end:
            UISelectionFeedbackGenerator().selectionChanged()
        case nil:
            break
        }
    }

    /// 松手：按落点挪（放进分组、收藏夹的话顺手把收着的那个打开）。
    @discardableResult
    func drop(into store: ChatStore) -> Bool {
        let moving = ids
        let target = slot
        let source = source
        finish()
        guard !moving.isEmpty, let target else { return false }
        withAnimation(.easeInOut(duration: 0.2)) {
            switch target {
            case let .before(id, group):
                store.dropSessions(moving, before: id, into: group, from: source)
            case let .end(group):
                store.dropSessions(moving, before: nil, into: group, from: source)
            case let .into(group):
                if let group, let folder = store.folder(withID: group) {
                    store.dropSessions(moving, before: store.sessions(inFolder: folder).first?.id, into: group, from: source)
                    if !folder.isExpanded {
                        store.toggleFolderExpansion(folder)
                    }
                } else {
                    store.dropSessions(moving, before: store.ungroupedSessions.first?.id, into: nil, from: source)
                }
            }
        }
        return true
    }

    /// 系统那边这次拖动结束了（放下、取消、拖到别处）。已经开始下一次拖动的话不管。
    func end(token: Int) {
        guard token == self.token else { return }
        finish()
    }

    func finish() {
        token += 1
        source = nil
        guard !ids.isEmpty || slot != nil else { return }
        withAnimation(.easeInOut(duration: 0.18)) {
            ids = []
            slot = nil
        }
    }
}

/// SwiftUI 的 `onDrag` 没有"拖完了"的回调；系统在这次拖动结束时放掉拖动对象，借它的 deinit 收尾。
final class SessionDragItemProvider: NSItemProvider {
    private let onEnd: @MainActor @Sendable () -> Void

    init(onEnd: @escaping @MainActor @Sendable () -> Void) {
        self.onEnd = onEnd
        super.init()
    }

    deinit {
        let onEnd = onEnd
        Task { @MainActor in onEnd() }
    }
}

/// 拖到一行上：上半截落在它前面，下半截落在它后面（= 下一行前面，或这一段最后）。
private struct SessionRowDropDelegate: DropDelegate {
    let sessionID: UUID
    let groupID: UUID?
    let nextID: UUID?
    let drag: SessionDragState
    let store: ChatStore

    func validateDrop(info: DropInfo) -> Bool {
        !drag.ids.isEmpty
    }

    func dropEntered(info: DropInfo) {
        update(info)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        update(info)
        return DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        drag.drop(into: store)
    }

    private func update(_ info: DropInfo) {
        if info.location.y < 28 {
            drag.hover(.before(sessionID, group: groupID))
        } else if let nextID {
            drag.hover(.before(nextID, group: groupID))
        } else {
            drag.hover(.end(group: groupID))
        }
    }
}

/// 拖到分组名、收藏夹名（或"其他对话"小字）上：放进去（移出分组、取消收藏），排在最前面。
private struct SessionIntoDropDelegate: DropDelegate {
    let groupID: UUID?
    let drag: SessionDragState
    let store: ChatStore

    func validateDrop(info: DropInfo) -> Bool {
        !drag.ids.isEmpty
    }

    func dropEntered(info: DropInfo) {
        drag.hover(.into(group: groupID))
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        drag.hover(.into(group: groupID))
        return DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        drag.drop(into: store)
    }
}

/// 列表后面的空白处：拖到这里落点收起，松手不挪（拖动对象飞回原处）。
private struct SessionIdleDropArea: View {
    @ObservedObject var drag: SessionDragState

    var body: some View {
        Color.primary.opacity(0.001)
            .onDrop(of: [SessionDragState.type], delegate: SessionIdleDropDelegate(drag: drag))
    }
}

private struct SessionIdleDropDelegate: DropDelegate {
    let drag: SessionDragState

    func validateDrop(info: DropInfo) -> Bool {
        !drag.ids.isEmpty
    }

    func dropEntered(info: DropInfo) {
        drag.hover(nil)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        drag.hover(nil)
        return DropProposal(operation: .cancel)
    }

    func performDrop(info: DropInfo) -> Bool {
        false
    }
}

/// 拖动时手指下面那一块：比对话行窄一点（第 278 条"选中的可以稍微缩小"），图标 + 标题；一次拖几个时写"几个对话"。
private struct SessionDragPreview: View {
    let title: String
    let count: Int

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: count > 1 ? "square.stack" : "bubble.left")
                .foregroundStyle(.secondary)
                .frame(width: 28)
            Text(count > 1 ? "\(count) 个对话" : title)
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: 240, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - 侧边栏上下两栏

extension View {
    /// 第 131 条：侧边列表的标题栏和底下按钮浮在列表上面，列表从底下滚过去。iOS 26 起用系统的柔和边缘
    /// （液态玻璃那种越靠边越模糊、越淡）；更早的系统没有这个效果，两栏垫一层系统磨砂。
    @ViewBuilder
    func drawerBars<Top: View, Bottom: View>(@ViewBuilder _ top: () -> Top, @ViewBuilder bottom: () -> Bottom) -> some View {
        if #available(iOS 26.0, *) {
            self
                .safeAreaBar(edge: .top, spacing: 0) { top() }
                .safeAreaBar(edge: .bottom, spacing: 0) { bottom() }
                .scrollEdgeEffectStyle(.soft, for: .vertical)
        } else {
            self
                .safeAreaInset(edge: .top, spacing: 0) { top().background(.regularMaterial) }
                .safeAreaInset(edge: .bottom, spacing: 0) { bottom().background(.regularMaterial) }
        }
    }
}

// MARK: - 删除确认、相对时间

extension View {
    func sessionDeletionConfirmation(
        store: ChatStore,
        pendingSession: Binding<ChatSession?>
    ) -> some View {
        modifier(
            SessionDeletionConfirmationModifier(
                store: store,
                pendingSession: pendingSession
            )
        )
    }
}

private struct SessionDeletionConfirmationModifier: ViewModifier {
    @ObservedObject var store: ChatStore
    @Binding var pendingSession: ChatSession?

    func body(content: Content) -> some View {
        content.alert(
            "删除对话？",
            isPresented: Binding(
                get: { pendingSession != nil },
                set: { isPresented in
                    if !isPresented {
                        pendingSession = nil
                    }
                }
            ),
            presenting: pendingSession
        ) { session in
            Button("取消", role: .cancel) {
                pendingSession = nil
            }
            Button("删除", role: .destructive) {
                pendingSession = nil
                store.deleteSession(session)
            }
        } message: { session in
            Text("要删除“\(store.displayTitle(for: session))”吗？此操作无法撤销。")
        }
    }
}

struct SessionRelativeTimeText: View {
    let date: Date

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            Text(Self.format(date, relativeTo: context.date))
        }
    }

    private static func format(_ date: Date, relativeTo now: Date) -> String {
        let elapsed = max(0, now.timeIntervalSince(date))

        if elapsed < 60 {
            return "刚刚"
        }

        if elapsed < 3_600 {
            let minutes = max(1, Int(elapsed / 60))
            return "\(minutes) 分钟前"
        }

        if elapsed < 86_400 {
            let hours = max(1, Int(elapsed / 3_600))
            return "\(hours) 小时前"
        }

        let days = max(1, Int(elapsed / 86_400))
        return "\(days) 天前"
    }
}
