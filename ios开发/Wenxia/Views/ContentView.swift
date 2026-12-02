import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ContentView: View {
    @StateObject private var store = ChatStore()
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @State private var showingSettings = false
    @State private var showingSessionMenu = false
    @AppStorage(PrivacyConsent.versionKey) private var privacyAgreedVersion = 0

    var body: some View {
        ZStack(alignment: .leading) {
            mainContent
                .disabled(showingSessionMenu)

            if showingSessionMenu {
                SideMenuOverlay(
                    store: store,
                    onOpenSettings: {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                            showingSessionMenu = false
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                            showingSettings = true
                        }
                    },
                    onDismiss: {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                            showingSessionMenu = false
                        }
                    }
                )
                .transition(.move(edge: .leading).combined(with: .opacity))
                .zIndex(2)
            }
        }
        .simultaneousGesture(edgeSwipeGesture)
        .animation(.spring(response: 0.28, dampingFraction: 0.88), value: showingSessionMenu)
        // 第 115 条：在"隐私与协议"里撤回同意后，关掉设置和侧栏，用同意页盖住主界面；重新同意才能继续用。
        .overlay {
            if privacyAgreedVersion < PrivacyConsent.currentVersion {
                PrivacyConsentView { PrivacyConsent.grant() }
                    .transition(.opacity)
            }
        }
        .onChange(of: privacyAgreedVersion) { _, version in
            guard version < PrivacyConsent.currentVersion else { return }
            showingSessionMenu = false
            showingSettings = false
        }
        .fullScreenCover(
            isPresented: $showingSettings,
            onDismiss: {
                // 第 225 条：动过的草稿留着（存在本机），只丢没动过的。
                store.discardUntouchedConfigurationDrafts()
            }
        ) {
            SettingsView(store: store)
        }
        .alert(
            "本地存储提示",
            isPresented: Binding(
                get: {
                    store.isConversationDatabaseReady
                        && store.conversationStorageWarningMessage != nil
                },
                set: { isPresented in
                    if !isPresented {
                        store.clearConversationStorageWarning()
                    }
                }
            )
        ) {
            Button("好", role: .cancel) {
                store.clearConversationStorageWarning()
            }
        } message: {
            Text(store.conversationStorageWarningMessage ?? "")
        }
        .onAppear {
            store.updateAppActivityState(isActive: scenePhase == .active, isInBackground: scenePhase == .background)
        }
        .onChange(of: scenePhase) { _, newPhase in
            store.updateAppActivityState(isActive: newPhase == .active, isInBackground: newPhase == .background)
        }
        .onChange(of: store.conversationDatabaseState) { _, newState in
            guard newState != .ready else { return }
            showingSessionMenu = false
            showingSettings = false
        }
        .onReceive(
            NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)
        ) { _ in
            RichTextCacheCoordinator.clearAll()
        }
        .preferredColorScheme(store.settings.theme.colorScheme)
        .environment(\.appThemeStyle, store.settings.themeStyle)
        .dynamicTypeSize(store.settings.fontSize.dynamicTypeSize)
        .tint(store.settings.themeStyle.accent)
        .accentColor(store.settings.themeStyle.accent)
        .dismissKeyboardOnBackgroundTap()
    }

    private var edgeSwipeGesture: some Gesture {
        DragGesture(minimumDistance: 18, coordinateSpace: .local)
            .onEnded { value in
                guard store.isConversationDatabaseReady else {
                    return
                }
                guard horizontalSizeClass == .compact else {
                    return
                }

                let horizontal = value.translation.width
                let vertical = value.translation.height
                guard abs(horizontal) > abs(vertical) * 1.25 else {
                    return
                }

                if !showingSessionMenu,
                   value.startLocation.x <= 28,
                   horizontal > 64 {
                    openSessionMenu()
                } else if showingSessionMenu, horizontal < -64 {
                    closeSessionMenu()
                }
            }
    }

    private func openSessionMenu() {
        guard store.isConversationDatabaseReady else { return }
        withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
            showingSessionMenu = true
        }
    }

    private func closeSessionMenu() {
        withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
            showingSessionMenu = false
        }
    }

    @ViewBuilder
    private var mainContent: some View {
        switch store.conversationDatabaseState {
        case .ready:
            readyConversationContent
        case .preparing:
            databaseRecoveryView(
                detail: "正在确认本地会话数据库。",
                isRetrying: true
            )
        case .retrying:
            databaseRecoveryView(
                detail: "正在重新读取本地会话。",
                isRetrying: true
            )
        case let .unavailable(detail):
            databaseRecoveryView(detail: detail, isRetrying: false)
        }
    }

    @ViewBuilder
    private var readyConversationContent: some View {
        if horizontalSizeClass == .compact {
            ChatView(
                store: store,
                isPresentationActive: !showingSettings && scenePhase == .active,
                onOpenMenu: {
                    openSessionMenu()
                }
            )
        } else {
            NavigationSplitView {
                SessionListView(store: store)
                    .navigationTitle(AboutPage.appName)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button {
                                showingSettings = true
                            } label: {
                                Image(systemName: "gearshape")
                            }
                            .accessibilityLabel("设置")
                        }

                        ToolbarItem(placement: .topBarTrailing) {
                            Button {
                                store.createSession()
                            } label: {
                                Image(systemName: "square.and.pencil")
                            }
                            .accessibilityLabel("新会话")
                        }
                    }
            } detail: {
                ChatView(store: store, isPresentationActive: !showingSettings && scenePhase == .active)
            }
        }
    }

    private func databaseRecoveryView(
        detail: String,
        isRetrying: Bool
    ) -> some View {
        VStack(spacing: 18) {
            Image(systemName: "externaldrive.badge.exclamationmark")
                .font(.system(size: 44, weight: .semibold))
                .foregroundStyle(.orange)

            VStack(spacing: 8) {
                Text("本地会话暂时无法读取")
                    .font(.title3.weight(.semibold))
                Text("没有把读取失败当成空会话，你的历史没有被覆盖。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            if isRetrying {
                ProgressView()
                    .accessibilityLabel("正在重试读取本地会话")
            } else {
                Button("重试") {
                    store.retryConversationDatabase()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: 360)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
    }
}

#Preview {
    ContentView()
}

private extension View {
    /// 第 131 条：侧边列表的标题栏和"设置"按钮浮在列表上面，列表从底下滚过去。iOS 26 起用系统的柔和边缘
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

private struct SideMenuOverlay: View {
    @ObservedObject var store: ChatStore
    let onOpenSettings: () -> Void
    let onDismiss: () -> Void
    @State private var showingFavoritePicker = false
    @State private var showingRenameDialog = false
    @State private var renameTitle = ""
    @State private var pendingDeletion: ChatSession?
    /// 第 157 条：正在长按拖动的那一行。
    @State private var draggingSessionID: UUID?

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Color.black.opacity(0.28)
                    .ignoresSafeArea()
                    .onTapGesture(perform: onDismiss)

                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        favoriteFolderSection

                        VStack(spacing: 0) {
                            ForEach(store.sessions) { session in
                                SessionMenuRow(
                                    session: session,
                                    displayTitle: store.displayTitle(for: session),
                                    isSending: store.isSending(sessionID: session.id),
                                    isSelected: session.id == store.selectedSession?.id,
                                    onSelect: {
                                        store.selectSession(session)
                                        onDismiss()
                                    },
                                    onRename: {
                                        openRenameDialog(session)
                                    },
                                    onFavorite: {
                                        openFavoritePicker(session)
                                    },
                                    onRemoveFavorite: {
                                        store.setFavoriteFolder(nil, for: session)
                                    },
                                    onDelete: {
                                        pendingDeletion = session
                                    }
                                )
                                // 第 157 条（11-03 用户："这些对话长安可以上下移动顺序"）：长按浮起来，拖过哪一行就挪到哪，松手存。
                                .onDrag {
                                    draggingSessionID = session.id
                                    return NSItemProvider(object: session.id.uuidString as NSString)
                                } preview: {
                                    SessionDragPreview(title: store.displayTitle(for: session))
                                }
                                .onDrop(
                                    of: [UTType.text],
                                    delegate: SessionReorderDropDelegate(
                                        targetID: session.id,
                                        draggingID: $draggingSessionID,
                                        store: store
                                    )
                                )

                                if session.id != store.sessions.last?.id {
                                    Divider()
                                        .padding(.leading, 48)
                                }
                            }
                        }
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
                    }
                    // 第 131 条：左右 20 → 10，铺满一些（用户："左右两边可以铺的更满一些"）。
                    .padding(.horizontal, 10)
                    .padding(.vertical, 20)
                }
                // 第 131 条：列表从标题栏和"设置"按钮底下滚过去，边缘不再一刀切（用户："上下边界是否可以不那么硬"）。
                .drawerBars {
                    HStack(spacing: 12) {
                        Text("对话记录")
                            .font(.title2.weight(.bold))

                        Spacer()

                        Button {
                            store.createSession()
                            onDismiss()
                        } label: {
                            Image(systemName: "square.and.pencil")
                                .font(.headline.weight(.semibold))
                                .frame(width: 44, height: 44)
                                .foregroundStyle(Color.accentColor)
                                .background(Color.accentColor.opacity(0.14), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("新会话")
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, max(proxy.safeAreaInsets.top + 62, 78))
                    .padding(.bottom, 12)
                } bottom: {
                    Button(action: onOpenSettings) {
                        // 第 131 条：52 → 44，和变扁的对话行一起（用户："太肥美了 ……可以扁一点点"）。
                        Label("设置", systemImage: "gearshape")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .padding(.horizontal, 10)
                    .padding(.top, 12)
                    .padding(.bottom, max(proxy.safeAreaInsets.bottom + 12, 16))
                }
                .frame(width: min(proxy.size.width * 0.88, 390))
                .frame(maxHeight: .infinity)
                .background(Color(.systemGroupedBackground))
                .ignoresSafeArea(edges: .vertical)
            }
        }
        .ignoresSafeArea()
        // 第 157 条：拖完松在别处（不在哪一行上）时没走 performDrop，菜单收起时把拖过的顺序存下来。
        .onDisappear { store.commitSessionOrder() }
        .sessionDeletionConfirmation(
            store: store,
            pendingSession: $pendingDeletion
        )
        .sheet(isPresented: $showingFavoritePicker) {
            FavoritePickerSheet(store: store)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .alert("重命名对话", isPresented: $showingRenameDialog) {
            TextField("对话名称", text: $renameTitle)
            Button("取消", role: .cancel) {}
            Button("保存") {
                if let session = store.selectedSession {
                    store.renameSession(session, title: renameTitle)
                }
            }
        }
    }

    @ViewBuilder
    private var favoriteFolderSection: some View {
        let folders = store.favoriteFolders.filter { !store.favoriteSessions(in: $0).isEmpty }

        if !folders.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("收藏夹")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)

                VStack(spacing: 0) {
                    ForEach(folders) { folder in
                        VStack(alignment: .leading, spacing: 0) {
                            Button {
                                withAnimation(.easeInOut(duration: 0.16)) {
                                    store.toggleFavoriteFolderExpansion(folder)
                                }
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "folder.fill")
                                        .foregroundStyle(Color.accentColor)
                                        .frame(width: 24)

                                    Text(folder.name)
                                        .font(.headline)
                                        .foregroundStyle(.primary)

                                    Spacer()

                                    Text("\(store.favoriteSessions(in: folder).count)")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)

                                    Image(systemName: "chevron.right")
                                        .font(.footnote.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .rotationEffect(.degrees(folder.isExpanded ? 90 : 0))
                                }
                            }
                            .buttonStyle(.plain)
                            .padding(.horizontal, 14)
                            .frame(height: 48)
                            .contentShape(Rectangle())
                            .accessibilityLabel(folder.isExpanded ? "折叠\(folder.name)" : "展开\(folder.name)")

                            if folder.isExpanded {
                                ForEach(store.favoriteSessions(in: folder)) { session in
                                    SessionMenuRow(
                                        session: session,
                                        displayTitle: store.displayTitle(for: session),
                                        isSending: store.isSending(sessionID: session.id),
                                        isSelected: session.id == store.selectedSession?.id,
                                        onSelect: {
                                            store.selectSession(session)
                                            onDismiss()
                                        },
                                        onRename: {
                                            openRenameDialog(session)
                                        },
                                        onFavorite: {
                                            openFavoritePicker(session)
                                        },
                                        onRemoveFavorite: {
                                            store.setFavoriteFolder(nil, for: session)
                                        },
                                        onDelete: {
                                            pendingDeletion = session
                                        }
                                    )
                                }
                            }
                        }

                        if folder.id != folders.last?.id {
                            Divider()
                                .padding(.leading, 48)
                        }
                    }
                }
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
            }
        }
    }

    private func openRenameDialog(_ session: ChatSession) {
        store.selectSession(session)
        renameTitle = session.title
        showingRenameDialog = true
    }

    private func openFavoritePicker(_ session: ChatSession) {
        store.selectSession(session)
        showingFavoritePicker = true
    }
}

/// 第 157 条：拖着一行经过别的行时挪到那一行的位置，松手存顺序。
private struct SessionReorderDropDelegate: DropDelegate {
    let targetID: UUID
    @Binding var draggingID: UUID?
    let store: ChatStore

    func dropEntered(info: DropInfo) {
        guard let draggingID, draggingID != targetID else { return }
        withAnimation(.easeInOut(duration: 0.2)) {
            store.moveSession(draggingID, toPositionOf: targetID)
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        draggingID = nil
        store.commitSessionOrder()
        return true
    }
}

/// 拖动时手指下面那一块：图标 + 标题，和对话行一样的底色。
private struct SessionDragPreview: View {
    let title: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "bubble.left")
                .foregroundStyle(.secondary)
                .frame(width: 28)
            Text(title)
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: 260, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private struct SessionMenuRow: View {
    let session: ChatSession
    let displayTitle: String
    let isSending: Bool
    let isSelected: Bool
    let onSelect: () -> Void
    let onRename: () -> Void
    let onFavorite: () -> Void
    let onRemoveFavorite: () -> Void
    let onDelete: () -> Void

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

            Menu {
                Button(action: onRename) {
                    Label("重命名对话", systemImage: "pencil")
                }

                Button(action: onFavorite) {
                    Label(
                        session.favoriteFolderID == nil ? "收藏对话" : "更改收藏夹",
                        systemImage: session.favoriteFolderID == nil ? "star" : "star.fill"
                    )
                }

                if session.favoriteFolderID != nil {
                    Button(action: onRemoveFavorite) {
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


extension AppFontSize {
    var dynamicTypeSize: DynamicTypeSize {
        switch self {
        case .compact:
            return .medium
        case .standard:
            return .large
        case .large:
            return .xLarge
        case .extraLarge:
            return .xxLarge
        }
    }
}
