import Combine
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - iPad 左栏

/// iPad（宽屏）左栏。第 275 条起和手机侧边栏用同一套 `SessionSidebar`：对话分组、收藏夹、每行的"…"菜单、选择、长按拖动都一样
/// （11-28 用户在 iPad 上找不到收藏入口；原来这里是一个只有拖动排序和左滑删除的 `List`）。
struct SessionListView: View {
    let store: ChatStore
    /// 第 282 条：左栏一直开着，store 每次有变化照旧都传过来（不像手机侧栏关上时攒着）。
    @StateObject private var updates: SessionListUpdates

    init(store: ChatStore) {
        self.store = store
        _updates = StateObject(wrappedValue: SessionListUpdates(store: store))
    }

    var body: some View {
        SessionSidebar(store: store, updates: updates) {
            EmptyView()
        } footer: {
            EmptyView()
        }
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
    private(set) var isLive = true
    private(set) var missed = false
    #if DEBUG
    /// 回归用：传过去几次、藏着时攒下几次（技术原则第 49 条，证明"藏着不传"这条路走到过）。
    private(set) var forwarded = 0
    private(set) var held = 0
    #endif
    private var subscription: AnyCancellable?

    init(store: ChatStore) {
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

/// 第 275、277、278 条（2026-11-28）：侧边栏的对话列表。从上到下：
/// 顶上单独一栏"新建对话分组 / 选择"（不跟着滑；用户："我想的是在最上面单独加一个栏 出现新建对话分组"；
/// 第 286 条加过"选择"左边一个全部收起的小圆钮，11-29 用户"这个不用 去掉吧"去掉了，整块收起点两行小字标题）→
/// 对话分组（能收起的文件夹，组里有＋）→ 收藏夹（第 286 条起和分组一个做法）→ 其他对话（既没分组也没收藏的）。
/// 几段同一个底色，只用小灰字和间距分开（用户："不同的底色硬隔离开吧 太不好看了"）。
struct SessionSidebar<Header: View, Footer: View>: View {
    /// 第 282 条：不直接盯 store（那样输入框每打一个字整列都要重新对一遍），改盯 `updates`：
    /// 手机侧栏藏着时它先攒着，iPad 左栏它照旧每次都传。
    let store: ChatStore
    @ObservedObject var updates: SessionListUpdates
    /// 点开了一个对话（手机上收起侧边栏）。
    let onOpenSession: () -> Void
    let header: Header
    let footer: Footer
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
        @ViewBuilder header: () -> Header,
        @ViewBuilder footer: () -> Footer
    ) {
        self.store = store
        self.updates = updates
        self.onOpenSession = onOpenSession
        self.header = header()
        self.footer = footer()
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
                    dragIDs: { [$0.id] }
                ) { session in
                    menuRow(session)
                } groupAccessory: { folder in
                    folderAccessory(folder)
                }
                // 第 131 条：左右 20 → 10，铺满一些（用户："左右两边可以铺的更满一些"）。
                .padding(.horizontal, 10)
                .padding(.vertical, 20)
                .id(sessionSidebarTop)
            }
            .background { SessionIdleDropArea(drag: drag) }
            // 第 131 条：列表从标题栏和底下按钮底下滚过去，边缘不再一刀切（用户："上下边界是否可以不那么硬"）。
            .drawerBars {
                VStack(spacing: 0) {
                    header
                    actionBar
                }
            } bottom: {
                footer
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

    /// 顶上一栏：左"新建对话分组"，右"选择"（第 277 条）。
    private var actionBar: some View {
        HStack(spacing: 10) {
            Button {
                groupNaming = .create(moving: [])
            } label: {
                Label("新建对话分组", systemImage: "folder.badge.plus")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 12)
                    .frame(height: 34)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.accentColor)

            Spacer()

            Button {
                showingSelection = true
            } label: {
                Text("选择")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16)
                    .frame(height: 34)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.accentColor)
        }
        .padding(.horizontal, 20)
        .padding(.top, 2)
        .padding(.bottom, 10)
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
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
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
                Image(systemName: "ellipsis")
                    .font(.body.weight(.bold))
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
        self.dragIDs = dragIDs
        self.row = row
        self.groupAccessory = groupAccessory
    }

    var body: some View {
        let groups = store.conversationGroups
        let favorites = store.favoriteFolders
        let others = store.ungroupedSessions
        let hasFolders = !groups.isEmpty || !favorites.isEmpty
        // 第 282 条：其他对话这一段还没轮到画（前面几段先把第一屏占满了）就先不出，轮到了再出。
        let shownOthers = others.isEmpty ? 0 : quota.otherRows

        VStack(alignment: .leading, spacing: 18) {
            if !groups.isEmpty {
                folderBlock(title: "对话分组", folders: groups, collapsed: $groupsCollapsed)
            }

            if !favorites.isEmpty {
                folderBlock(title: "收藏夹", folders: favorites, collapsed: $favoritesCollapsed)
            }

            // 没有分组、收藏夹时和以前一样，只有一段、不写小字；有的话写"其他对话"，拖到这几个字上就移出分组、取消收藏。
            if shownOthers > 0 || (hasFolders && !drag.ids.isEmpty) {
                VStack(alignment: .leading, spacing: 10) {
                    if hasFolders {
                        SessionSectionLabel(title: "其他对话", highlighted: drag.slot == .into(group: nil))
                            .onDrop(of: [SessionDragState.type], delegate: SessionIntoDropDelegate(groupID: nil, drag: drag, store: store))
                    }

                    if shownOthers > 0 {
                        VStack(spacing: 0) {
                            rows(others, groupID: nil, shown: shownOthers)
                        }
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
                    }
                }
            }
        }
    }

    /// 一整块（对话分组或收藏夹）：上面一行小字能点着收起整块（收起后只剩这一行：名字、几个），下面一张卡片列各个文件夹。
    @ViewBuilder
    private func folderBlock(title: String, folders: [FavoriteFolder], collapsed: Binding<Bool>) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            SessionBlockTitle(title: title, count: folders.count, collapsed: collapsed.wrappedValue) {
                withAnimation(SessionFoldMotion.animation) {
                    collapsed.wrappedValue.toggle()
                }
            }

            SessionFoldContainer(isOpen: !collapsed.wrappedValue) {
                VStack(spacing: 0) {
                    ForEach(folders) { folder in
                        folderSection(folder)

                        if folder.id != folders.last?.id {
                            Divider()
                                .padding(.leading, 48)
                        }
                    }
                }
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
                .padding(.top, 10)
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
                        .padding(.leading, 48)
                        .padding(.bottom, 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    let shown = quota.rows(inFolder: folder.id)
                    if shown > 0 {
                        Divider()
                            .padding(.leading, 48)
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
                if index > 0 {
                    Divider()
                        .padding(.leading, 48)
                }
                row(session)
                    // 第 278 条：拖起来以后原来那一行变淡，看得出是从哪拿起来的。
                    .opacity(drag.ids.contains(session.id) ? 0.35 : 1)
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
struct SessionBlockTitle: View {
    let title: String
    let count: Int
    let collapsed: Bool
    let onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text("\(count)")
                    .font(.subheadline)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .rotationEffect(.degrees(collapsed ? 0 : 90))
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(collapsed ? "展开\(title)" : "收起\(title)")
    }
}

/// 段落上面的小灰字（"其他对话"）。拖到上面时变成主题色。
struct SessionSectionLabel: View {
    let title: String
    let highlighted: Bool

    var body: some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(highlighted ? Color.accentColor : .secondary)
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
            .background(highlighted ? Color.accentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
    }
}

/// 分组名那一行：文件夹图标、名字、几个对话、能收起的箭头，右边接＋和"…"（侧边栏）。拖到上面时整行变色。
struct SessionGroupHeader<Accessory: View>: View {
    let group: FavoriteFolder
    let count: Int
    let highlighted: Bool
    let accessory: Accessory
    let onToggle: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onToggle) {
                HStack(spacing: 10) {
                    Image(systemName: "folder.fill")
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 24)

                    Text(group.name)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Text("\(count)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    Spacer(minLength: 4)

                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(group.isExpanded ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(group.isExpanded ? "折叠\(group.name)" : "展开\(group.name)")

            accessory
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .frame(height: 48)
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
    nonisolated static func == (lhs: SessionMenuRow, rhs: SessionMenuRow) -> Bool {
        lhs.session.id == rhs.session.id && lhs.session.updatedAt == rhs.session.updatedAt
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
        HStack(spacing: 8) {
            Button(action: onSelect) {
                HStack(spacing: 12) {
                    Image(systemName: session.favoriteFolderID == nil ? "bubble.left" : "star.fill")
                        .font(.body)
                        .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                        .frame(width: 28)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(displayTitle)
                            .font(.body)
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        SessionRelativeTimeText(date: session.updatedAt)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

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
                Image(systemName: "ellipsis")
                    .font(.body.weight(.bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 38, height: 38)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("对话操作")
        }
        .padding(.horizontal, 14)
        // 第 131 条：72 → 56，标题正文字号、时间小字。
        .frame(height: 56)
        .contentShape(Rectangle())
        .background(isSelected ? Color.accentColor.opacity(0.08) : Color.clear, in: RoundedRectangle(cornerRadius: 12))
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
        store.sessions.map(\.id).filter(selection.contains)
    }

    private var allSelected: Bool {
        !store.sessions.isEmpty && store.sessions.allSatisfy { selection.contains($0.id) }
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
            .navigationTitle(selectedIDs.isEmpty ? "选择对话" : "已选 \(selectedIDs.count) 个")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        selection = allSelected ? [] : Set(store.sessions.map(\.id))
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
