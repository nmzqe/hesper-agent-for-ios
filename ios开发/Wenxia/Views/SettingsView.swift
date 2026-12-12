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
            // 第 213 条（11-17 用户："设置界面有空格 不太好看"，选了"小标题放在卡片之间的缝里"那版）：七组并成三组，
            // 组间距收窄；每行一行字、状态写在右边，图标用主题色。
            List {
                Section {
                    NavigationLink(value: SettingsRoute.providers) {
                        SettingsValueRow(title: "模型配置",
                                         value: "\(store.settings.configurations.count) 个",
                                         systemImage: "server.rack")
                    }
                    // 第 171 条：发布版没买时点这一行弹说明（`AgentUnlockSheet`），买了才进设置页。
                    if agentPurchase.isUnlocked {
                        NavigationLink(value: SettingsRoute.agent) {
                            SettingsValueRow(title: AdvancedTools.displayName, systemImage: AdvancedTools.composerSystemImage)
                        }
                    } else {
                        Button {
                            isShowingAgentUnlock = true
                        } label: {
                            HStack {
                                SettingsValueRow(title: AdvancedTools.displayName, value: "未解锁",
                                                 systemImage: AdvancedTools.composerSystemImage)
                                Image(systemName: "lock.fill")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(AdvancedTools.displayName)，未解锁")
                    }
                }
                Section {
                    NavigationLink(value: SettingsRoute.appearance) {
                        SettingsValueRow(title: "外观", value: store.settings.theme.title, systemImage: "paintpalette")
                    }
                    NavigationLink(value: SettingsRoute.homeScreen) {
                        SettingsValueRow(title: "首页", systemImage: "house")
                    }
                    NavigationLink(value: SettingsRoute.memoryContext) {
                        SettingsValueRow(title: "记忆与上下文",
                                         value: store.settings.persistentMemoryMode.isOn ? "记忆开" : "记忆关",
                                         systemImage: "books.vertical")
                    }
                    // 第 86 条（10-26 用户："这个虚拟文件夹 要新加一个在设置里面出现"）。
                    NavigationLink(value: SettingsRoute.folders) {
                        SettingsValueRow(title: "文件夹", systemImage: "folder")
                    }
                    // 第 138 条（11-01 用户："单独搞一个设置 是定位保活"）；11-11 第 173 条拿掉定位保活，改叫"后台与提醒"。
                    NavigationLink(value: SettingsRoute.backgroundKeepAlive) {
                        SettingsValueRow(title: "后台与提醒",
                                         value: store.settings.keepScreenAwake ? "回答时不锁屏" : "",
                                         systemImage: "bell")
                    }
                    NavigationLink(value: SettingsRoute.usage) {
                        SettingsValueRow(title: "用量统计", systemImage: "chart.bar")
                    }
                    NavigationLink(value: SettingsRoute.advanced) {
                        SettingsValueRow(title: "高级设置", systemImage: "gearshape.2")
                    }
                } header: {
                    Text("使用")
                }
                Section {
                    // 10-31 用户："还有qaq问题 你随便搞几个页面"：常见问题放在隐私与协议上面。11-01 第 142 条用户定改名"Q&A"。
                    NavigationLink(value: SettingsRoute.help) {
                        SettingsValueRow(title: "Q&A", systemImage: "questionmark.circle")
                    }
                    // 第 189 条（11-14 用户："设置里面加一个更新日志 和 版本号"）：右边写当前版本。
                    NavigationLink(value: SettingsRoute.changelog) {
                        SettingsValueRow(title: "更新日志", value: AboutPage.displayVersion, systemImage: "clock.arrow.circlepath")
                    }
                    // 第 115、114 条（10-30）：隐私与协议、开源声明各一行；"关于"只留版本。
                    NavigationLink(value: SettingsRoute.privacy) {
                        SettingsValueRow(title: "隐私与协议", systemImage: "hand.raised")
                    }
                    NavigationLink(value: SettingsRoute.openSourceNotices) {
                        SettingsValueRow(title: "开源声明", systemImage: "doc.text")
                    }
                    NavigationLink(value: SettingsRoute.about) {
                        SettingsValueRow(title: "关于", systemImage: "info.circle")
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
                        SettingsValueRow(title: "诊断开关", systemImage: "waveform.path.ecg")
                    }
                }
                }
                #endif
                // 第 222 条（11-17）：备案改成只备 App、不备网站（用户"去掉网站吧先"），第 202 条加的"网页版协议"一组去掉。
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(.compact)
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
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

