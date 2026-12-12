import SwiftUI
import UIKit

struct ContentView: View {
    @StateObject private var store = ChatStore()
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @State private var showingSettings = false
    @State private var showingSessionMenu = false
    /// 第 282 条：手机侧栏第一次打开以后就留着（关上只是藏起来），见 `SideMenuOverlay`。
    @State private var sessionMenuKept = false
    /// 第 273 条（11-28，用户在 iPad 上试："最左侧的 点击收起就出不来了"）：宽屏左右分栏时左栏开 / 收。
    /// 聊天页把系统顶栏整个藏了（标题栏自己画），系统放在那里的"显示边栏"按钮跟着没了，左栏收起后就拉不回来；
    /// 现在标题栏左上角三条横线在宽屏时开 / 收左栏。`splitIsLandscape` 只用来猜还没人动过时左栏开没开。
    /// 另记 `splitVisibilityUntouched`：SwiftUI 里 `.automatic == .doubleColumn`（Mac 上单独试过），光看值分不出"还没人动过"和"两栏都开着"。
    @State private var splitColumnVisibility: NavigationSplitViewVisibility = .automatic
    @State private var splitVisibilityUntouched = true
    @State private var splitIsLandscape = true
    @AppStorage(PrivacyConsent.versionKey) private var privacyAgreedVersion = 0

    var body: some View {
        ZStack(alignment: .leading) {
            mainContent
                .disabled(showingSessionMenu)

            // 第 282 条：第一次打开时建、滑进来；之后关上只藏起来。宽屏用左右分栏，不留。
            if sessionMenuKept, horizontalSizeClass == .compact {
                SideMenuOverlay(
                    store: store,
                    isOpen: showingSessionMenu,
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
                .equatable()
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
            StallRecorder.setAppActive(scenePhase == .active)
        }
        .onChange(of: scenePhase) { _, newPhase in
            store.updateAppActivityState(isActive: newPhase == .active, isInBackground: newPhase == .background)
            StallRecorder.setAppActive(newPhase == .active)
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
            // 第 282 条：内存紧时，关着的侧栏也放掉，下次打开再建。
            if !showingSessionMenu {
                sessionMenuKept = false
            }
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
        StallRecorder.mark("打开侧栏")
        withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
            sessionMenuKept = true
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
            NavigationSplitView(columnVisibility: Binding(
                get: { splitColumnVisibility },
                set: { splitColumnVisibility = $0; splitVisibilityUntouched = false }
            )) {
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
                ChatView(
                    store: store,
                    isPresentationActive: !showingSettings && scenePhase == .active,
                    onOpenMenu: {
                        withAnimation {
                            splitColumnVisibility = Self.toggledSidebar(
                                splitColumnVisibility, untouched: splitVisibilityUntouched, landscape: splitIsLandscape)
                            splitVisibilityUntouched = false
                        }
                    }
                )
            }
            .onGeometryChange(for: Bool.self) { $0.size.width > $0.size.height } action: { splitIsLandscape = $0 }
        }
    }

    /// 宽屏三条横线按下后左栏该是什么样（第 273 条）。还没人动过（开头的 `.automatic`）：系统横着时把左栏并排摆着（算开着），
    /// 竖着时收着。动过以后只有 `.detailOnly` 算收着（用左栏自己的系统按钮收起时系统写的就是它），别的都算开着。
    nonisolated static func toggledSidebar(_ current: NavigationSplitViewVisibility, untouched: Bool, landscape: Bool) -> NavigationSplitViewVisibility {
        let shown = untouched ? landscape : current != .detailOnly
        return shown ? .detailOnly : .all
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

/// 手机侧边栏：半透明底 + 左边一栏（标题"对话记录"、新会话按钮、底下"设置"）。列表本身是 `SessionSidebar`（Views/SessionListView.swift，iPad 左栏也用它）。
/// 第 282 条（11-28 用户："可以先渲染一屏内的……我说一屏内的打开后缓存"）：第一次打开以后关上只是藏起来
/// （挪到左边外面、透明、点不到、读屏跳过），下次打开直接拿出来，不再从头建。原来关上时那个"往左滑走 + 淡出"
/// 用同样的位移和透明度做，看着一样。藏着时 store 的变化先攒着（`SessionListUpdates`），再打开补一次。
private struct SideMenuOverlay: View, Equatable {
    let store: ChatStore
    let isOpen: Bool
    let onOpenSettings: () -> Void
    let onDismiss: () -> Void
    @StateObject private var updates: SessionListUpdates

    init(store: ChatStore, isOpen: Bool, onOpenSettings: @escaping () -> Void, onDismiss: @escaping () -> Void) {
        self.store = store
        self.isOpen = isOpen
        self.onOpenSettings = onOpenSettings
        self.onDismiss = onDismiss
        _updates = StateObject(wrappedValue: SessionListUpdates(store: store))
    }

    /// 只看开没开：外面（`ContentView`）每次随 store 重算都不往里传，闭包也不比。
    nonisolated static func == (lhs: SideMenuOverlay, rhs: SideMenuOverlay) -> Bool {
        lhs.isOpen == rhs.isOpen
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Color.black.opacity(0.28)
                    .ignoresSafeArea()
                    .onTapGesture(perform: onDismiss)

                SideMenuPanel(store: store, updates: updates, topInset: proxy.safeAreaInsets.top,
                              bottomInset: proxy.safeAreaInsets.bottom, width: min(proxy.size.width * 0.88, 390),
                              onOpenSettings: onOpenSettings, onDismiss: onDismiss)
                    .equatable()
            }
            .offset(x: isOpen ? 0 : -proxy.size.width)
        }
        .ignoresSafeArea()
        .opacity(isOpen ? 1 : 0)
        .allowsHitTesting(isOpen)
        .accessibilityHidden(!isOpen)
        .onChange(of: isOpen) { _, open in
            updates.setLive(open)
            // 第 157 条：拖完松在别处时，菜单收起时把拖过的顺序存下来（第 278 条起拖动松手就存，这里留着兜底；
            // 第 282 条前挂在 onDisappear 上，现在关上不再拆掉）。
            if !open { store.commitSessionOrder() }
        }
        .onDisappear { store.commitSessionOrder() }
    }
}

/// 侧边栏那一栏本身。只在安全区、宽度变了时重画；store 的变化由 `SessionSidebar` 盯着 `updates` 自己取（第 282 条）。
private struct SideMenuPanel: View, Equatable {
    let store: ChatStore
    let updates: SessionListUpdates
    let topInset: CGFloat
    let bottomInset: CGFloat
    let width: CGFloat
    let onOpenSettings: () -> Void
    let onDismiss: () -> Void

    nonisolated static func == (lhs: SideMenuPanel, rhs: SideMenuPanel) -> Bool {
        lhs.topInset == rhs.topInset && lhs.bottomInset == rhs.bottomInset && lhs.width == rhs.width
    }

    var body: some View {
        SessionSidebar(store: store, updates: updates, onOpenSession: onDismiss) {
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
            .padding(.top, max(topInset + 62, 78))
            .padding(.bottom, 12)
        } footer: {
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
            .padding(.bottom, max(bottomInset + 12, 16))
        }
        .frame(width: width)
        .frame(maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
        .ignoresSafeArea(edges: .vertical)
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
