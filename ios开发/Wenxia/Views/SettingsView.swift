import SwiftUI
import UIKit

struct SettingsView: View {
    @ObservedObject var store: ChatStore
    @Environment(\.dismiss) private var dismiss
    @State private var navigationPath = NavigationPath()
    @ObservedObject private var agentPurchase = AgentPurchase.shared
    @State private var isShowingAgentUnlock = false

    var body: some View {
        NavigationStack(path: $navigationPath) {
            // 第 62 条：普通分组列表（原来一张张带彩色小方块的卡片），系统自己画箭头。
            // 第 69 条（10-23 用户："设置比较乱 要求 高级设置单独提出来 … 不要一股脑全塞进去 可以设置二级菜单"）：
            // 原来的"系统设置"拆成一类一项，点进去是二级页；"关于"加回来（第 62 条以后没有入口），没入口的"默认模型"页删掉
            // （和聊天标题上点模型名弹出来的是同一个列表）。
            // 第 213 条（11-17 用户："设置界面有空格 不太好看"）：七组并成三组，组间距收窄。
            // 第 303 条（11-30 用户照原型改，"a 按照现在的html改"）：每行两行字（标题 + 一行灰字说明现在的状态），
            // 图标放在浅灰小方块里；第一组加小标题"模型与工具"；右上"完成"换成左上返回箭头。
            List {
                Section {
                    NavigationLink(value: SettingsRoute.providers) {
                        SettingsNavRow(title: "模型配置", subtitle: providersSummary, systemImage: "server.rack")
                    }
                    // 第 171 条：发布版没买时点这一行弹说明（`AgentUnlockSheet`），买了才进设置页。
                    if agentPurchase.isUnlocked {
                        NavigationLink(value: SettingsRoute.agent) {
                            SettingsNavRow(title: AdvancedTools.displayName, subtitle: "工具权限和浏览器",
                                           systemImage: AdvancedTools.composerSystemImage)
                        }
                    } else {
                        Button {
                            isShowingAgentUnlock = true
                        } label: {
                            HStack {
                                SettingsNavRow(title: AdvancedTools.displayName, subtitle: "未解锁",
                                               systemImage: AdvancedTools.composerSystemImage)
                                Spacer(minLength: 8)
                                Image(systemName: "lock.fill")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(AdvancedTools.displayName)，未解锁")
                    }
                } header: {
                    Text("模型与工具")
                }
                Section {
                    NavigationLink(value: SettingsRoute.appearance) {
                        SettingsNavRow(title: "外观", subtitle: appearanceSummary, systemImage: "paintpalette")
                    }
                    NavigationLink(value: SettingsRoute.homeScreen) {
                        SettingsNavRow(title: "首页", subtitle: "问候和小组件", systemImage: "house")
                    }
                    NavigationLink(value: SettingsRoute.memoryContext) {
                        SettingsNavRow(title: "记忆与上下文", subtitle: memorySummary, systemImage: "books.vertical")
                    }
                    // 第 86 条（10-26 用户："这个虚拟文件夹 要新加一个在设置里面出现"）。
                    NavigationLink(value: SettingsRoute.folders) {
                        SettingsNavRow(title: "文件夹", subtitle: "每个对话一个文件夹", systemImage: "folder")
                    }
                    // 第 138 条（11-01 用户："单独搞一个设置 是定位保活"）；11-11 第 173 条拿掉定位保活，改叫"后台与提醒"。
                    NavigationLink(value: SettingsRoute.backgroundKeepAlive) {
                        SettingsNavRow(title: "后台与提醒", subtitle: backgroundSummary, systemImage: "bell")
                    }
                    NavigationLink(value: SettingsRoute.usage) {
                        SettingsNavRow(title: "用量统计", subtitle: "每天用了多少 token", systemImage: "chart.bar")
                    }
                    NavigationLink(value: SettingsRoute.advanced) {
                        SettingsNavRow(title: "高级设置", subtitle: "自动重试、跨对话文件夹、编码和缓存", systemImage: "gearshape.2")
                    }
                } header: {
                    Text("使用")
                }
                Section {
                    // 10-31 用户："还有qaq问题 你随便搞几个页面"：常见问题放在隐私与协议上面。11-01 第 142 条用户定改名"Q&A"。
                    NavigationLink(value: SettingsRoute.help) {
                        SettingsNavRow(title: "Q&A", subtitle: "常见问题", systemImage: "questionmark.circle")
                    }
                    // 第 189 条（11-14 用户："设置里面加一个更新日志 和 版本号"）：写当前版本。
                    NavigationLink(value: SettingsRoute.changelog) {
                        SettingsNavRow(title: "更新日志", subtitle: "当前版本 \(AboutPage.displayVersion)",
                                       systemImage: "clock.arrow.circlepath")
                    }
                    // 第 115、114 条（10-30）：隐私与协议、开源声明各一行；"关于"只留版本。
                    NavigationLink(value: SettingsRoute.privacy) {
                        SettingsNavRow(title: "隐私与协议", subtitle: "隐私政策和用户协议", systemImage: "hand.raised")
                    }
                    NavigationLink(value: SettingsRoute.openSourceNotices) {
                        SettingsNavRow(title: "开源声明", subtitle: "用到的开源项目", systemImage: "doc.text")
                    }
                    NavigationLink(value: SettingsRoute.about) {
                        SettingsNavRow(title: "关于", subtitle: "版本信息", systemImage: "info.circle")
                    }
                } header: {
                    Text("其他")
                } footer: {
                    Text(DeviceWording.local("设置只存在这台手机上，API Key 存在系统钥匙串里。"))
                }
                #if DEBUG
                // 第 171 条：发布版不出诊断开关（性能探针也不开）。
                if !AppEdition.isRelease {
                Section {
                    NavigationLink(value: SettingsRoute.diagnostics) {
                        SettingsNavRow(title: "诊断开关", subtitle: "开发版调试开关", systemImage: "waveform.path.ecg")
                    }
                }
                }
                #endif
                // 第 222 条（11-17）：备案改成只备 App、不备网站（用户"去掉网站吧先"），第 202 条加的"网页版协议"一组去掉。
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(.compact)
            // 11-30 用户："部分页面右滑退不出来只能点击按钮"：设置是整屏盖上来的，系统右滑管不到，自己接。
            .edgeSwipeBack(enabled: navigationPath.isEmpty) { closeSettings() }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                // 第 303 条（11-30 用户："不要完成案件 要一个 回去的那个三角"）：左上返回箭头，做的事和原来的"完成"一样。
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        closeSettings()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.body.weight(.semibold))
                    }
                    .accessibilityLabel("返回")
                }
            }
            .sheet(isPresented: $isShowingAgentUnlock) {
                AgentUnlockSheet()
            }
            // 第 282 条：卡顿记录里标一下"打开设置"（开关关着时一进去就返回）。
            .onAppear { StallRecorder.mark("打开设置") }
            .navigationDestination(for: SettingsRoute.self) { route in
                switch route {
                case .providers:
                    ProviderListPage(store: store)
                case .providerDetail(let id):
                    ProviderDetailPage(store: store, configurationID: id)
                case .providerTemplateCategories:
                    ProviderCreationPage { category in
                        let template = ConfigurationTemplate.blankTemplate(for: category)
                        let newID = store.beginConfigurationDraft(from: template)
                        navigationPath.append(SettingsRoute.providerDetail(newID))
                    }
                case .memoryManagement:
                    MemoryManagementPage(store: store)
                case .appearance:
                    AppearanceSettingsPage(store: store)
                case .messageStats:
                    MessageStatsSettingsPage(store: store)
                case .memoryContext:
                    MemoryContextSettingsPage(store: store)
                case .agent:
                    AgentSettingsPage(store: store)
                case .advanced:
                    AdvancedSettingsPage(store: store)
                case .usage:
                    UsageStatisticsPage(store: store)
                case .homeScreen:
                    HomeScreenSettingsPage(store: store)
                case .browser:
                    BrowserSettingsPage(store: store)
                case .textEncodingParsing:
                    TextEncodingSettingsPage(store: store)
                case .automaticTextEncodings:
                    AutomaticTextEncodingSelectionPage(store: store)
                case .manualTextEncoding:
                    ManualTextEncodingSelectionPage(store: store)
                case .folders:
                    ConversationFoldersPage(store: store)
                case .conversationFolder(let id):
                    ConversationFolderPage(sessionID: id)
                case .about:
                    AboutPage()
                case .help:
                    HelpFAQPage()
                case .changelog:
                    ReleaseChangelogPage()
                case .openSourceNotices:
                    OpenSourceNoticesPage()
                case .privacy:
                    PrivacySettingsPage(store: store)
                case .backgroundKeepAlive:
                    BackgroundKeepAlivePage(store: store)
                case .alarms:
                    if #available(iOS 26.0, *) {
                        AppAlarmsPage()
                    }
                case .subagents:
                    SubagentSettingsPage(store: store)
                case .toolPermissions:
                    ToolPermissionsPage(store: store)
                case .ssh:
                    SSHSettingsPage(store: store)
                case let .sshServer(id):
                    SSHServerEditPage(store: store, serverID: id)
                #if DEBUG
                case .diagnostics:
                    DiagnosticSettingsPage()
                #endif
                }
            }
        }
        .alert(
            "操作无法完成",
            isPresented: Binding(
                get: { store.attachmentErrorMessage != nil },
                set: { isPresented in
                    if !isPresented {
                        store.clearAttachmentError()
                    }
                }
            )
        ) {
            Button("好", role: .cancel) {
                store.clearAttachmentError()
            }
        } message: {
            Text(store.attachmentErrorMessage ?? "")
        }
    }
}

private extension SettingsView {
    /// 返回箭头、右滑都走这里（原来的"完成"）。
    func closeSettings() {
        // The parent toolbar can dismiss the entire
        // full-screen settings stack while a detail draft is
        // still on the navigation path.  Commit only complete
        // drafts and discard incomplete ones before the outer
        // presentation disappears; this keeps the no-empty-
        // configuration guarantee independent of navigation
        // callback ordering.
        store.finalizeConfigurationDraftsBeforeSettingsDismissal()
        store.saveSettings()
        dismiss()
    }
}

// 第 303 条：设置首页每行下面那行灰字。只用设置里现成的值，不去数文件、不去算用量（设置开着时 store 一变这里就重算）。
private extension SettingsView {
    var providersSummary: String {
        let configurations = store.settings.configurations
        guard !configurations.isEmpty else { return "还没有模型配置" }
        let active = configurations.first { $0.id == store.settings.activeConfigurationID }
        let name = active?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? "\(configurations.count) 个配置" : "\(configurations.count) 个配置 · 默认 \(name)"
    }

    var appearanceSummary: String {
        let settings = store.settings
        return "\(settings.theme.title) · \(settings.palette.title) · 字号\(settings.fontSize.title)"
    }

    var memorySummary: String {
        guard store.settings.persistentMemoryMode.isOn else { return "长期记忆已关闭" }
        return "长期记忆已打开 · \(store.persistentMemories.count) 条"
    }

    var backgroundSummary: String {
        var parts: [String] = []
        if store.settings.keepScreenAwake { parts.append("回答时不锁屏") }
        if store.settings.finishAlert { parts.append("写完提醒") }
        return parts.isEmpty ? "提醒和锁屏" : parts.joined(separator: " · ")
    }
}

enum SettingsRoute: Hashable {
    case providers
    case providerDetail(UUID)
    case providerTemplateCategories
    case memoryManagement
    case appearance
    case messageStats
    case memoryContext
    case agent
    case advanced
    case usage
    case homeScreen
    case browser
    case textEncodingParsing
    case automaticTextEncodings
    case manualTextEncoding
    case folders
    case conversationFolder(UUID)
    case about
    case help
    /// 设置 → 更新日志（第 189 条）。
    case changelog
    case openSourceNotices
    case privacy
    /// 设置 → 后台与提醒（第 138 条；11-11 第 173 条前叫"定位保活"）。
    case backgroundKeepAlive
    /// 设置 → Agent 模式 → 闹钟（第 117 条，iOS 26 起）。
    case alarms
    /// 设置 → Agent 模式 → 子代理（第 329 条，2.0）。
    case subagents
    /// 设置 → Agent 模式 → 工具权限（12-14 用户："工具权限单开一页"）。
    case toolPermissions
    /// 第 329 条（2.0）：设置 → Agent 模式 → SSH；点进某一台（nil 是新加）。
    case ssh
    case sshServer(UUID?)
    #if DEBUG
    case diagnostics
    #endif
}

#if DEBUG
struct DiagnosticSettingsPage: View {
    @State private var enabled: Set<DevelopmentProbe> = []
    /// 第 282 条：卡顿记录最近 20 笔（新的在前）。
    @State private var stalls: [StallRecorder.Record] = []

    private let items: [(DevelopmentProbe, String, String)] = [
        (.sessionSwitch, "切换对话", "记录准备、缓存命中、挂载和开始显示的耗时。"),
        (.listLayout, "消息列表布局", "记录列表更新、行构建和布局各阶段的耗时。"),
        (.scrollGeometry, "滚动与行高", "记录高度变化、裁剪和滚动位置的写入。"),
        (.markdownLayout, "富文本布局", "记录块尺寸缓存、测量及页面布局成本。"),
        (.streaming, "文字显示与淡入", "记录显示节奏、淡入和纯文本测量。"),
        (.presentation, "性能时间线", "向 Instruments 输出呈现阶段的时间标记。"),
        (.network, "请求诊断", "记录 Gemini 流事件结构和请求回退信息。"),
        (.mainThreadStall, "卡顿记录", "主线程卡住 100ms 以上就记一笔：什么时候、卡了多久、之前刚在做什么。开着时每帧看一次，多耗一点电。")
    ]

    var body: some View {
        Form {
            Section {
                ForEach(items, id: \.0) { probe, title, detail in
                    Toggle(isOn: Binding(get: { enabled.contains(probe) }, set: { value in
                        DevelopmentDiagnostics.setEnabled(value, for: probe)
                        reload()
                    })) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(title)
                            Text(detail).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("diagnostics.\(probe.name)")
                }
            } footer: {
                Text("开关即时生效，仅保存在本机，重启后保持。只开启正在排查的项目；关闭后停止新增记录。记录容量有限，不保存对话正文。")
            }
            if enabled.contains(.mainThreadStall) || !stalls.isEmpty {
                Section {
                    if stalls.isEmpty {
                        Text("还没有记录").foregroundStyle(.secondary)
                    }
                    ForEach(Array(stalls.enumerated()), id: \.offset) { _, record in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(record.ms) ms").monospacedDigit()
                            Text(stallDetail(record)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if !stalls.isEmpty {
                        Button("清空卡顿记录", role: .destructive) {
                            StallRecorder.clear()
                            stalls = []
                        }
                    }
                } header: {
                    Text("最近的卡顿")
                }
            }
            Section {
                Button("全部关闭") {
                    DevelopmentDiagnostics.disableAll()
                    reload()
                }
                .disabled(enabled.isEmpty)
            } footer: {
                Text("此页仅开发版可见。系统卡顿报告由 iOS 生成，不受这些开关控制。")
            }
        }
        .navigationTitle("诊断开关")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { reload() }
    }

    private func reload() {
        enabled = Set(DevelopmentProbe.allCases.filter { DevelopmentDiagnostics.enabled($0) })
        stalls = StallRecorder.loadRecent(20)
    }

    private func stallDetail(_ record: StallRecorder.Record) -> String {
        let time = record.at.formatted(date: .abbreviated, time: .standard)
        guard let after = record.after, let ms = record.afterMS else { return time }
        return "\(time) · \(after)后 \(ms) ms"
    }
}
#endif

