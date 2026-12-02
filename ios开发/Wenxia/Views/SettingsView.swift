import SwiftUI
import UIKit

struct SettingsView: View {
    @ObservedObject var store: ChatStore
    @Environment(\.dismiss) private var dismiss
    @State private var navigationPath = NavigationPath()
    @ObservedObject private var agentPurchase = AgentPurchase.shared
    @State private var isShowingAgentUnlock = false
    /// 第 202 条：撤回同意后点"网页版协议"，提示一句、不打开网页。
    @State private var isShowingLegalWebsiteConsentNote = false

    var body: some View {
        NavigationStack(path: $navigationPath) {
            // 第 62 条：普通分组列表（原来一张张带彩色小方块的卡片），系统自己画箭头。
            // 第 69 条（10-23 用户："设置比较乱 要求 高级设置单独提出来 … 不要一股脑全塞进去 可以设置二级菜单"）：
            // 原来的"系统设置"拆成一类一项，点进去是二级页；"关于"加回来（第 62 条以后没有入口），没入口的"默认模型"页删掉
            // （和聊天标题上点模型名弹出来的是同一个列表）。
            List {
                Section {
                    NavigationLink(value: SettingsRoute.providers) {
                        SettingsPlainRow(title: "模型配置",
                                         subtitle: "\(store.settings.configurations.count) 个接口",
                                         systemImage: "server.rack")
                    }
                }
                Section {
                    NavigationLink(value: SettingsRoute.appearance) {
                        SettingsPlainRow(title: "外观", subtitle: appearanceSummary, systemImage: "paintpalette")
                    }
                    NavigationLink(value: SettingsRoute.homeScreen) {
                        SettingsPlainRow(title: "首页", subtitle: store.settings.homeScreen.summary, systemImage: "house")
                    }
                    NavigationLink(value: SettingsRoute.memoryContext) {
                        SettingsPlainRow(title: "记忆与上下文", subtitle: memoryContextSummary, systemImage: "books.vertical")
                    }
                    // 第 171 条：发布版没买时点这一行弹说明（`AgentUnlockSheet`），买了才进设置页。
                    if agentPurchase.isUnlocked {
                        NavigationLink(value: SettingsRoute.agent) {
                            SettingsPlainRow(title: AdvancedTools.displayName, subtitle: agentSummary,
                                             systemImage: AdvancedTools.composerSystemImage)
                        }
                    } else {
                        Button {
                            isShowingAgentUnlock = true
                        } label: {
                            HStack {
                                SettingsPlainRow(title: AdvancedTools.displayName, subtitle: "未解锁，点一下看介绍",
                                                 systemImage: AdvancedTools.composerSystemImage)
                                Spacer()
                                Image(systemName: "lock.fill")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(AdvancedTools.displayName)，未解锁")
                    }
                    // 第 86 条（10-26 用户："这个虚拟文件夹 要新加一个在设置里面出现"）。
                    NavigationLink(value: SettingsRoute.folders) {
                        SettingsPlainRow(title: "文件夹", subtitle: "每个对话独立文件夹，不可跨对话读取", systemImage: "folder")
                    }
                }
                // 第 138 条（11-01 用户："单独搞一个设置 是定位保活"）；11-11 第 173 条拿掉定位保活，改叫"后台与提醒"。
                Section {
                    NavigationLink(value: SettingsRoute.backgroundKeepAlive) {
                        SettingsPlainRow(title: "后台与提醒",
                                         subtitle: store.settings.keepScreenAwake ? "回答时屏幕不锁" : "切到后台约 30 秒停",
                                         systemImage: "bell")
                    }
                }
                Section {
                    NavigationLink(value: SettingsRoute.usage) {
                        SettingsPlainRow(title: "用量统计", subtitle: "各模型、各对话用了多少", systemImage: "chart.bar")
                    }
                }
                Section {
                    NavigationLink(value: SettingsRoute.advanced) {
                        SettingsPlainRow(title: "高级设置", subtitle: "重试、记忆撤销、文件、缓存、链接", systemImage: "gearshape.2")
                    }
                    // 10-31 用户："还有qaq问题 你随便搞几个页面"：常见问题放在隐私与协议上面。11-01 第 142 条用户定改名"Q&A"。
                    NavigationLink(value: SettingsRoute.help) {
                        SettingsPlainRow(title: "Q&A", subtitle: "API Key、Token、上下文、费用", systemImage: "questionmark.circle")
                    }
                    // 第 189 条（11-14 用户："设置里面加一个更新日志 和 版本号"）：右边小字写当前版本。
                    NavigationLink(value: SettingsRoute.changelog) {
                        SettingsPlainRow(title: "更新日志", subtitle: "当前版本 \(AboutPage.displayVersion)", systemImage: "clock.arrow.circlepath")
                    }
                    // 第 115、114 条（10-30）：隐私与协议、开源声明各一行；"关于"只留版本。
                    NavigationLink(value: SettingsRoute.privacy) {
                        SettingsPlainRow(title: "隐私与协议", subtitle: "隐私政策、用户协议、撤回同意", systemImage: "hand.raised")
                    }
                    NavigationLink(value: SettingsRoute.openSourceNotices) {
                        SettingsPlainRow(title: "开源声明", subtitle: "第三方开源软件许可", systemImage: "doc.text")
                    }
                    NavigationLink(value: SettingsRoute.about) {
                        SettingsPlainRow(title: "关于", subtitle: "版本", systemImage: "info.circle")
                    }
                } footer: {
                    Text("设置只存在这台手机上，API Key 存在系统钥匙串里。")
                }
                #if DEBUG
                // 第 171 条：发布版不出诊断开关（性能探针也不开）。
                if !AppEdition.isRelease {
                Section {
                    NavigationLink(value: SettingsRoute.diagnostics) {
                        SettingsPlainRow(title: "诊断开关", subtitle: "按需记录性能，重启后保留开关", systemImage: "waveform.path.ecg")
                    }
                }
                }
                #endif
                // 第 202 条（11-15）：App 备案要求 App 实际访问备案填报的域名和服务器（备案平台工单回复），
                // 设置最下面放"网页版协议"（用户："这个放到设置最下面就行"）。11-15 18:10 备案平台第二张工单答复跳 Safari 也算接入，
                // 用户定改成跳 Safari（"好的 就是204 都改吧"）：网站日志就不算 App 收集的数据。
                Section {
                    Button {
                        openLegalWebsite()
                    } label: {
                        SettingsPlainRow(title: "网页版协议", subtitle: LegalWebsite.host, systemImage: "globe")
                    }
                } footer: {
                    Text("为依照国家关于移动互联网应用程序（App）备案的有关规定办理备案，开发者设立了网站 \(LegalWebsite.host)，仅用于发布《用户协议》《隐私政策》的网页版本。点击后将跳转至 Safari 打开该网站；该网站仅记录必要的访问日志，本应用的其他功能均不经过该网站。")
                }
            }
            .listStyle(.insetGrouped)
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
            .alert("需要您的同意", isPresented: $isShowingLegalWebsiteConsentNote) {
                Button("好", role: .cancel) {}
            } message: {
                Text("您已撤回同意。在您重新同意《用户协议》和《隐私政策》之前，本应用不会打开网页版协议。您可以在“隐私与协议”中阅读本应用内保存的协议全文。")
            }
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

    // 设置首页每行下面那行小字（第 69 条）：写现在选的是什么。

    private var appearanceSummary: String {
        "\(store.settings.theme.title) · \(store.settings.palette.title) · \(store.settings.fontSize.title)字号"
    }

    private var memoryContextSummary: String {
        "长期记忆\(store.settings.persistentMemoryMode.isOn ? "开" : "关") · \(store.settings.contextCompactionMode.settingsSummary)"
    }

    /// 第 131 条：只说有哪些，不列每项的权限状态（原来 8 项带"始终 / 询问"占两行；用户："agent模式下方不要有这么多的说明解释"）。
    private var agentSummary: String { "代码、浏览器、文件、提醒等" }

    /// 第 202 条：交给系统用 Safari 打开网页版协议（11-15 用户定跳 Safari，原来是 App 内的系统网页窗口）。
    /// 不走 `HTTPTransport` 那道同意检查，这里自己看：撤回同意后不打开（隐私政策第十部分"同意与撤回同意"）。
    private func openLegalWebsite() {
        guard PrivacyConsent.isGranted else {
            isShowingLegalWebsiteConsentNote = true
            return
        }
        UIApplication.shared.open(LegalWebsite.url)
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

    private let items: [(DevelopmentProbe, String, String)] = [
        (.sessionSwitch, "切换对话", "记录准备、缓存命中、挂载和开始显示的耗时。"),
        (.listLayout, "消息列表布局", "记录列表更新、行构建和布局各阶段的耗时。"),
        (.scrollGeometry, "滚动与行高", "记录高度变化、裁剪和滚动位置的写入。"),
        (.markdownLayout, "富文本布局", "记录块尺寸缓存、测量及页面布局成本。"),
        (.streaming, "文字显示与淡入", "记录显示节奏、淡入和纯文本测量。"),
        (.presentation, "性能时间线", "向 Instruments 输出呈现阶段的时间标记。"),
        (.network, "请求诊断", "记录 Gemini 流事件结构和请求回退信息。")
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
    }
}
#endif

