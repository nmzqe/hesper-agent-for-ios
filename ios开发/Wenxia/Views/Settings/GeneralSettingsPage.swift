import SwiftUI

// MARK: - 设置的二级页（第 69 条，10-23 用户："设置比较乱 要求 高级设置单独提出来 … 设置里面不要一股脑全塞进去 可以设置二级菜单"）
// 原来的"系统设置"一页拆开：外观（再下一级：回答下面的统计）、记忆与上下文、Agent 模式；自动重试、文件编码进高级设置。

/// 外观：跟随系统 / 浅色 / 深色、配色、强调色、字号；"回答下面的统计"点进下一级。
struct AppearanceSettingsPage: View {
    @ObservedObject var store: ChatStore

    var body: some View {
        Form {
            // 第 62 条：外观（跟随系统 / 浅色 / 深色）和配色分开选；每种配色都有浅色、深色两套。顶上原来那张带渐变的大卡片去掉。
            Section {
                Picker("外观", selection: themeBinding) {
                    ForEach(AppTheme.allCases) { theme in
                        Text(theme.title).tag(theme)
                    }
                }
                .pickerStyle(.segmented)

                LazyVGrid(
                    columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                    spacing: 10
                ) {
                    ForEach(AppPalette.allCases) { palette in
                        Button {
                            store.updatePalette(palette)
                        } label: {
                            PaletteSelectionCard(palette: palette, isSelected: store.settings.palette == palette)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)

                VStack(alignment: .leading, spacing: 10) {
                    Text("强调色")
                        .font(.subheadline)

                    HStack(spacing: 4) {
                        ForEach(AppAccentColor.allCases) { accentColor in
                            Button {
                                accentColorBinding.wrappedValue = accentColor
                            } label: {
                                AccentColorSwatchButton(
                                    accentColor: accentColor,
                                    palette: store.settings.palette,
                                    isSelected: store.settings.accentColor == accentColor
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.vertical, 4)
            } header: {
                Text("外观与配色")
            } footer: {
                Text("小样图左边是浅色、右边是深色。换配色时强调色换回“跟随配色”。")
            }

            Section("字体") {
                Picker("字号", selection: fontSizeBinding) {
                    ForEach(AppFontSize.allCases) { fontSize in
                        Text(fontSize.title).tag(fontSize)
                    }
                }
                .pickerStyle(.segmented)

                VStack(alignment: .leading, spacing: 8) {
                    Text("预览")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Text("\(AboutPage.appName) 会按这个字号显示聊天、设置和输入区。")
                        .font(.body)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 4)
            }

            Section {
                NavigationLink(value: SettingsRoute.messageStats) {
                    LabeledContent("回答下面的统计", value: MessageStatsSettingsPage.summary(store.settings))
                }
                // 第 141 条（10-31 用户："设置里面可以关闭"）。
                Toggle("输入框下显示 AI 提示", isOn: Binding {
                    store.settings.showsComposerNote
                } set: { isOn in
                    store.updateShowsComposerNote(isOn)
                })
            } footer: {
                Text("输入框下面一行小字“内容由 AI 生成，AI 也会犯错”，不占地方，键盘弹出时不显示。")
            }
        }
        .navigationTitle("外观")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var themeBinding: Binding<AppTheme> {
        Binding {
            store.settings.theme
        } set: { theme in
            store.updateTheme(theme)
        }
    }

    private var accentColorBinding: Binding<AppAccentColor> {
        Binding {
            store.settings.accentColor
        } set: { accentColor in
            store.updateAccentColor(accentColor)
        }
    }

    private var fontSizeBinding: Binding<AppFontSize> {
        Binding {
            store.settings.fontSize
        } set: { fontSize in
            store.updateFontSize(fontSize)
        }
    }
}

/// 回答下面那行统计显示哪几项。
/// 第 303 条（11-30 用户："我建议一个完整显示表 就是把所有的可以选择的展示出来 用户自己勾选"）：
/// 原来上面一个总开关、关了下面各项就藏起来；现在各项一直全列着，点一下勾上 / 取消，一项都不勾就是不显示。
/// 存的还是原来那两样（总开关 + 勾了哪些，旧设置照样读）：总开关关着时这里看到的是一项都没勾，
/// 这时勾一项 = 打开、只显示这一项；把最后一项也取消 = 关上。
struct MessageStatsSettingsPage: View {
    @ObservedObject var store: ChatStore

    /// 现在显示哪几项（总开关关着算一项都没有）。
    static func shownItems(_ settings: AppSettings) -> Set<MessageStatItem> {
        settings.showMessageStats ? settings.messageStatItems : []
    }

    /// 外观页那一行右边的字。
    static func summary(_ settings: AppSettings) -> String {
        let count = shownItems(settings).count
        return count > 0 ? "已选 \(count) 项" : "关闭"
    }

    var body: some View {
        let shown = Self.shownItems(store.settings)
        Form {
            Section {
                ForEach(MessageStatItem.allCases) { item in
                    Button {
                        toggle(item, isShown: shown.contains(item), shownCount: shown.count)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: item.systemImage)
                                .foregroundStyle(.secondary)
                                .frame(width: 26)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                    .foregroundStyle(.primary)
                                Text(item.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer(minLength: 8)

                            if shown.contains(item) {
                                Image(systemName: "checkmark")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(shown.contains(item) ? .isSelected : [])
                }
            } header: {
                Text("勾上的显示在每条回答下面")
            } footer: {
                Text("一项都不勾就不显示。一行放不下时收成 ⓘ，点开看各项；“会话”算到那条回答为止。“上下文总 Token”是最后一次请求带上的内容加上看得见的回答，不算思考，不是模型上限，也不是花费；拆不出思考时显示“—”。")
            }
        }
        .navigationTitle("回答下面的统计")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func toggle(_ item: MessageStatItem, isShown: Bool, shownCount: Int) {
        if !store.settings.showMessageStats {
            // 原来关着：勾这一项就打开，只显示它（原来存着的那几项不跟着冒出来）。
            for other in store.settings.messageStatItems where other != item {
                store.updateMessageStatItem(other, isEnabled: false)
            }
            store.updateMessageStatItem(item, isEnabled: true)
            store.updateShowMessageStats(true)
        } else if isShown, shownCount == 1 {
            // 最后一项也取消：关上（勾选记录照样清掉，下次勾哪项就是哪项）。
            store.updateMessageStatItem(item, isEnabled: false)
            store.updateShowMessageStats(false)
        } else {
            store.updateMessageStatItem(item, isEnabled: !isShown)
        }
    }
}

/// 记忆与上下文：所有对话的默认（长期记忆开关、上下文压缩）和管理记忆。
/// 长期记忆原来分"关闭 / 手动 / 自动"，可"手动""自动"实际一样（每次回答都给 AI 记忆工具），"手动"只多一个"立即整理"按钮；
/// 第 69 条合成一个开关。用户："对话设置里的管的是当前的对话 设置管的是全局的 设置里面不应该包含这个立即整理"——
/// 这里不放"立即整理 / 立即压缩"，在对话设置里；某个对话在对话设置里改过的，按那个对话的来。
struct MemoryContextSettingsPage: View {
    @ObservedObject var store: ChatStore

    var body: some View {
        Form {
            Section {
                Toggle("长期记忆", isOn: Binding {
                    store.settings.persistentMemoryMode.isOn
                } set: { isOn in
                    store.updatePersistentMemoryEnabled(isOn)
                })
                NavigationLink(value: SettingsRoute.memoryManagement) {
                    MemoryManagementLinkLabel(count: store.persistentMemories.count)
                }
            } header: {
                Text("长期记忆")
            } footer: {
                Text(store.settings.persistentMemoryMode.isOn
                     ? "开着时，AI 每次回答都能读、改长期记忆。"
                     : "关着时，AI 看不到长期记忆，也不能改。")
            }

            Section {
                Picker("上下文压缩", selection: Binding {
                    store.settings.contextCompactionMode
                } set: { mode in
                    store.updateContextCompactionMode(mode)
                }) {
                    ForEach(ContextCompactionMode.selectionOrder) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            } header: {
                Text("上下文压缩")
            } footer: {
                Text(store.settings.contextCompactionMode.settingsNote
                     + "\n\n这一页是所有对话的默认。某个对话在“对话设置”（输入框“+”旁边）里改过的，按那个对话的来。"
                     + "\n\n“上下文用量”（按服务商返回 / 本机估算）按模型设，在“对话设置”的“上下文压缩”或服务商的模型页里改。")
            }
        }
        .navigationTitle("记忆与上下文")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            store.reloadPersistentMemories()
        }
    }
}

/// Agent 模式：最上面"完全权限"，下面各组工具的权限、浏览器（登录、网站数据、不再询问的动作）。
/// 设置 → Agent 模式。12-14 用户（"工具权限单开一页 还有这个有的设计的太廉价了 字体我咋感觉都不一样呢"）：
/// 这页只留完全权限开关、工具权限入口、跨对话文件夹开关和几个二级页入口；入口和设置首页一个样子（`SettingsNavRow`）。
struct AgentSettingsPage: View {
    @ObservedObject var store: ChatStore
    @State private var isShowingFullPermissionNotice = false
    /// 第 346 条（12-15 用户："警告最好可以后续继续浏览"）：从"完全权限说明"那行点开的只能看（没有倒数、没有"打开"）。
    @State private var isFullPermissionNoticeReadOnly = false

    var body: some View {
        Form {
            // 第 255 条（11-24 用户定）：打开先弹说明，等 5 秒才能点"打开"；关掉直接关，各组回到原来的设置。
            Section {
                Toggle(isOn: Binding {
                    store.settings.fullAgentPermission
                } set: { enabled in
                    if enabled {
                        isFullPermissionNoticeReadOnly = false
                        isShowingFullPermissionNotice = true
                    } else {
                        store.setFullAgentPermission(false)
                    }
                }) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(AdvancedTools.fullPermissionTitle)
                        Text(AdvancedTools.fullPermissionSubtitle)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                NavigationLink(value: SettingsRoute.toolPermissions) {
                    SettingsNavRow(title: "工具权限", subtitle: permissionSummary, systemImage: "checklist")
                }
                Button {
                    isFullPermissionNoticeReadOnly = true
                    isShowingFullPermissionNotice = true
                } label: {
                    SettingsNavRow(title: AdvancedTools.fullPermissionNoticeRowTitle, subtitle: "打开前显示的说明，可随时查看", systemImage: "doc.text")
                        // 按钮会把字染成主题色；和旁边几行一样用黑字灰字。
                        .foregroundStyle(Color.primary)
                }
            } footer: {
                Text(store.settings.fullAgentPermission
                     ? AdvancedTools.fullPermissionFooterOn : AdvancedTools.fullPermissionFooterOff)
            }

            // 第 327 条：和高级设置"文件"里是同一个开关，这里也放一个，从 Agent 这边也找得到。
            Section {
                Toggle(AdvancedTools.crossConversationFoldersTitle, isOn: Binding {
                    store.settings.allConversationFilesAccessible
                } set: { isOn in
                    store.updateAllConversationFilesAccessible(isOn)
                })
            } header: {
                Text("文件")
            } footer: {
                Text(AdvancedTools.crossConversationFoldersNote)
            }

            Section {
                // 浏览器页：先登录各网站、看哪些站存着登录数据、按站点清、"不再问"的改回。
                NavigationLink(value: SettingsRoute.browser) {
                    SettingsNavRow(title: "浏览器", subtitle: "登录、网站数据、不再询问的操作", systemImage: "safari")
                }
                // 第 117 条：App 定的闹钟不在"时钟"App 里，在这里看、删。
                if PhoneTools.alarmsSupported {
                    NavigationLink(value: SettingsRoute.alarms) {
                        SettingsNavRow(title: "闹钟", subtitle: "AI 定的闹钟", systemImage: "alarm")
                    }
                }
                // 第 329 条（2.0）：子代理用哪些模型。
                NavigationLink(value: SettingsRoute.subagents) {
                    SettingsNavRow(title: "子代理", subtitle: "能用哪些模型", systemImage: "person.2")
                }
                // 第 329 条（2.0，第 82 条）：SSH 服务器、权限。
                NavigationLink(value: SettingsRoute.ssh) {
                    SettingsNavRow(title: "SSH", subtitle: sshSummary, systemImage: "terminal")
                }
            } header: {
                Text("更多")
            }
        }
        .navigationTitle(AdvancedTools.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $isShowingFullPermissionNotice) {
            FullAgentPermissionNotice(onConfirm: isFullPermissionNoticeReadOnly ? nil : { store.setFullAgentPermission(true) })
        }
    }

    /// "工具权限"那一行的灰字：开了完全权限就写完全权限，不然数一下几项问、几项直接用。
    private var permissionSummary: String {
        if store.settings.fullAgentPermission { return "已开完全权限" }
        let groups = AdvancedTools.PermissionGroup.visibleCases
        let asking = groups.filter { store.settings.permissionLevel(for: $0) == .ask }.count
        return "询问 \(asking) 项 · 始终 \(groups.count - asking) 项"
    }

    private var sshSummary: String {
        let count = store.settings.sshServers.count
        if !store.settings.sshNoticeAccepted { return "未接受使用须知" }
        return count == 0 ? "未添加服务器" : "\(count) 台服务器"
    }
}

/// 设置 → Agent 模式 → 工具权限（12-14 从 Agent 模式页拆出来）。每行标题正常颜色、下面一行灰字；
/// 第 255 条：开了完全权限时右边写"完全权限"（灰），不能改；各组原来的设置留着，关掉完全权限就回来。
struct ToolPermissionsPage: View {
    @ObservedObject var store: ChatStore

    var body: some View {
        Form {
            // 2026-10-21 第 52 条④：用户定两档。浏览器默认"询问"，代码执行、搜旧对话默认"始终"（第 68 条：第一次用也先问）。
            Section {
                ForEach(AdvancedTools.PermissionGroup.visibleCases) { group in
                    if store.settings.fullAgentPermission {
                        HStack {
                            label(for: group)
                            Spacer()
                            Text(AdvancedTools.fullPermissionGroupValue)
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    } else {
                        Picker(selection: Binding {
                            store.settings.permissionLevel(for: group)
                        } set: { level in
                            store.updateToolPermission(level, for: group)
                        }) {
                            ForEach(ToolPermissionLevel.allCases) { level in
                                Text(level.title).tag(level)
                            }
                        } label: {
                            label(for: group)
                        }
                        .pickerStyle(.menu)
                    }
                }
                // 第 333 条（12-15 用户："放到这一页 然后默认不受完全权限影响"）：开了完全权限这一行也照常能改，默认"询问"。
                Picker(selection: Binding {
                    store.settings.sshHighRiskAlwaysAllowed
                } set: { allowed in
                    store.setSSHHighRiskAlwaysAllowed(allowed)
                }) {
                    Text(ToolPermissionLevel.ask.title).tag(false)
                    Text(ToolPermissionLevel.always.title).tag(true)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(AdvancedTools.sshHighRiskRowTitle)
                            .foregroundStyle(.primary)
                        Text(AdvancedTools.sshHighRiskRowNote)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .pickerStyle(.menu)
            } footer: {
                Text(store.settings.fullAgentPermission
                     ? AdvancedTools.toolPermissionsFooterOn : AdvancedTools.toolPermissionsFooterOff)
            }
        }
        .navigationTitle("工具权限")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func label(for group: AdvancedTools.PermissionGroup) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(group.title)
                .foregroundStyle(.primary)
            Text(Self.note(for: group))
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    /// 每组工具一句话说清它能碰到什么（原来挤在一大段说明里）。
    static func note(for group: AdvancedTools.PermissionGroup) -> String {
        switch group {
        case .javaScript: return DeviceWording.local("在手机上算数、画图，不联网")
        case .browser: return "会联网，会在网页上点按、填表"
        case .webDownload: return "把网页上的文件存进这个对话的文件夹"
        case .webUpload: return "把这个对话文件夹里的文件传到网页上"
        case .conversationSearch: return DeviceWording.local("只读这台手机上的旧对话")
        case .userFiles: return "发送的附件，每个对话问一次"
        case .fileRead: return "读 AI 生成/编辑的文件、别的对话的文件"
        case .fileWrite: return "在文件夹里写文件、改文件、删文件"
        case .reminders: return "在“提醒事项”里查看、新建、修改、删除"
        case .alarms: return "定闹钟、改、删，到点像系统闹钟一样响"
        case .ssh: return "在你配置的服务器上运行命令"
        }
    }
}

/// 设置 → Agent 模式 → 闹钟（第 117 条）：AI 在本 App 里定的闹钟不在"时钟"App 里，在这里看、左滑删除。
@available(iOS 26.0, *)
struct AppAlarmsPage: View {
    @State private var alarms: [PhoneAlarm] = []
    @State private var unavailableText: String?

    var body: some View {
        List {
            Section {
                if alarms.isEmpty {
                    Text(unavailableText ?? "现在没有 AI 定的闹钟。")
                        .foregroundStyle(.secondary)
                }
                ForEach(alarms) { alarm in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(alarm.timeText)
                            .font(.title2.monospacedDigit())
                        Text("\(alarm.label) · \(alarm.scheduleText)")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
                .onDelete { offsets in
                    for index in offsets {
                        try? AlarmsTool.shared.delete(id: alarms[index].id)
                    }
                    reload()
                }
            } footer: {
                Text("这些是 AI 按你的要求定的闹钟，到点像系统闹钟一样响。“时钟”App 里你自己定的闹钟不在这里。左滑可以删除。")
            }
        }
        .navigationTitle("闹钟")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: reload)
    }

    private func reload() {
        do {
            alarms = try AlarmsTool.shared.currentAlarms()
            unavailableText = nil
        } catch {
            alarms = []
            unavailableText = "还没有允许本 App 定闹钟。"
        }
    }
}

extension TextEncodingSettings {
    /// 高级设置里"文件编码"那行右边的字（原来在"系统设置"的文件那一行）。
    var summary: String {
        switch mode {
        case .automatic: return "自动识别 · \(automaticScope.title)"
        case .manual: return "指定使用 \(manualEncoding.title)"
        }
    }
}

extension ContextCompactionMode {
    /// 设置里上下文压缩下面那句话（第 69 条：原来"关闭"写着"手动按钮仍可用"，其实只有"手动"才有那个按钮）。
    var settingsNote: String {
        switch self {
        case .automatic: return "对话变长时，自动把前面的内容压成摘要（什么时候压，在模型配置里调）。"
        case .manual: return "只在你点“压缩上下文”时压（在对话设置里）。"
        case .off: return "不压缩。"
        }
    }

    /// 设置首页"记忆与上下文"那行小字里的一截。
    var settingsSummary: String {
        switch self {
        case .automatic: return "自动压缩"
        case .manual: return "手动压缩"
        case .off: return "不压缩"
        }
    }
}

struct TextEncodingSettingsPage: View {
    @ObservedObject var store: ChatStore
    @State private var isAutomaticScopeExpanded = false

    var body: some View {
        Form {
            Section {
                Picker("解析方式", selection: parsingModeBinding) {
                    ForEach(TextEncodingParsingMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            }

            switch store.settings.textEncodingSettings.mode {
            case .automatic:
                automaticSections
            case .manual:
                manualSections
            }
        }
        .navigationTitle("文件编码解析")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private var automaticSections: some View {
        Section {
            DisclosureGroup(isExpanded: $isAutomaticScopeExpanded) {
                ForEach(TextEncodingAutomaticScope.allCases) { scope in
                    Button {
                        selectAutomaticScope(scope)
                    } label: {
                        HStack {
                            Text(scope.title)
                                .foregroundStyle(.primary)
                            Spacer()
                            if store.settings.textEncodingSettings.automaticScope == scope {
                                Image(systemName: "checkmark")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        .contentShape(Rectangle())
                        .padding(.vertical, 8)
                    }
                    .buttonStyle(.plain)
                }
            } label: {
                LabeledContent("识别范围") {
                    Text(store.settings.textEncodingSettings.automaticScope.title)
                        .foregroundStyle(.secondary)
                }
            }

            if store.settings.textEncodingSettings.automaticScope == .custom {
                NavigationLink(value: SettingsRoute.automaticTextEncodings) {
                    LabeledContent("选择编码") {
                        Text("\(customEncodingCount) 种")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var manualSections: some View {
        Section {
            NavigationLink(value: SettingsRoute.manualTextEncoding) {
                LabeledContent("指定编码") {
                    Text(store.settings.textEncodingSettings.manualEncoding.title)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var parsingModeBinding: Binding<TextEncodingParsingMode> {
        Binding {
            store.settings.textEncodingSettings.mode
        } set: { mode in
            store.updateTextEncodingParsingMode(mode)
        }
    }

    private func selectAutomaticScope(_ scope: TextEncodingAutomaticScope) {
        if store.settings.textEncodingSettings.automaticScope != scope {
            store.updateTextEncodingAutomaticScope(scope)
        }
        withAnimation {
            isAutomaticScopeExpanded = false
        }
    }

    private var customEncodingCount: Int {
        TextFileEncoding.unicodeEncodings.count
            + store.settings.textEncodingSettings.customLegacyEncodings.count
    }

}

struct AutomaticTextEncodingSelectionPage: View {
    @ObservedObject var store: ChatStore

    var body: some View {
        Form {
            Section {
                ForEach(TextFileEncodingCategory.unicode.encodings) { encoding in
                    HStack {
                        Text(encoding.title)
                        Spacer()
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(Color.accentColor)
                    }
                }
            } header: {
                Text(TextFileEncodingCategory.unicode.title)
            } footer: {
                Text("Unicode 始终参与自动识别。如需强制使用某一种 Unicode 编码，请切换到“指定编码”。")
            }

            ForEach(TextFileEncodingCategory.allCases.filter { $0 != .unicode }) { category in
                Section(category.title) {
                    ForEach(category.encodings) { encoding in
                        Toggle(
                            encoding.title,
                            isOn: automaticEncodingBinding(encoding)
                        )
                    }
                }
            }
        }
        .navigationTitle("自动识别编码")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func automaticEncodingBinding(_ encoding: TextFileEncoding) -> Binding<Bool> {
        Binding {
            store.settings.textEncodingSettings.customLegacyEncodings.contains(encoding)
        } set: { isEnabled in
            store.updateAutomaticTextEncoding(encoding, isEnabled: isEnabled)
        }
    }
}

struct ManualTextEncodingSelectionPage: View {
    @ObservedObject var store: ChatStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            ForEach(TextFileEncodingCategory.allCases) { category in
                Section(category.title) {
                    ForEach(category.encodings) { encoding in
                        Button {
                            store.updateManualTextEncoding(encoding)
                            dismiss()
                        } label: {
                            HStack {
                                Text(encoding.title)
                                    .foregroundStyle(.primary)
                                Spacer()
                                if store.settings.textEncodingSettings.manualEncoding == encoding {
                                    Image(systemName: "checkmark")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .navigationTitle("指定编码")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 配色小样图：左半浅色、右半深色，各画一个用户气泡、一行回答、一个按钮。颜色按浅色 / 深色分别取，不跟着当前外观走。
private struct PaletteSelectionCard: View {
    let palette: AppPalette
    let isSelected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 0) {
                preview(.light)
                preview(.dark)
            }
            .frame(height: 64)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(isSelected ? Color.accentColor : Color(.separator), lineWidth: isSelected ? 2 : 0.5)
            }

            HStack(spacing: 4) {
                Text(palette.title)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                }
                Spacer(minLength: 0)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("配色 \(palette.title)")
        .accessibilityValue(isSelected ? "已选中" : "未选中")
        .accessibilityAddTraits(.isButton)
    }

    private func preview(_ style: UIUserInterfaceStyle) -> some View {
        let colors = palette.colors
        let traits = UITraitCollection(userInterfaceStyle: style)
        func resolved(_ color: UIColor) -> Color { Color(uiColor: color.resolvedColor(with: traits)) }
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Spacer(minLength: 0)
                Capsule().fill(resolved(colors.userBubble)).frame(width: 30, height: 9)
            }
            Capsule().fill(resolved(colors.primaryText).opacity(0.75)).frame(width: 40, height: 4)
            Capsule().fill(resolved(colors.secondaryText).opacity(0.6)).frame(width: 28, height: 4)
            HStack {
                Spacer(minLength: 0)
                Circle().fill(resolved(colors.accent)).frame(width: 10, height: 10)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(resolved(colors.screen))
    }
}

private struct AccentColorSwatchButton: View {
    let accentColor: AppAccentColor
    let palette: AppPalette
    let isSelected: Bool

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                Circle()
                    .fill(accentColor.swatchColor(palette: palette))
                    .frame(width: 28, height: 28)

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                }
            }
            .padding(3)
            .overlay {
                Circle()
                    .stroke(isSelected ? accentColor.swatchColor(palette: palette) : Color.clear, lineWidth: 1.5)
            }

            Text(accentColor.title)
                .font(.caption2)
                .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, minHeight: 56)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("强调色 \(accentColor.title)")
        .accessibilityValue(isSelected ? "已选中" : "未选中")
    }
}

struct AboutPage: View {
    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text(AboutPage.appName)
                        .font(.title.weight(.bold))
                    Text("SwiftUI iOS 聊天客户端")
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 8)
                // 第 69 条：设置首页加回"关于"（第 62 条重排后没有入口），这里多一行版本。
                LabeledContent("版本", value: Self.version)
                // 第 264 条：App 备案号，只放号（用户不要查询网站链接）；能长按选中复制。
                LabeledContent("备案号") {
                    Text(PrivacyConsent.icpFilingNumber)
                        .textSelection(.enabled)
                }
            }
            // 开源许可（第 52 条③加在这里）第 114 条起是设置首页单独一行"开源声明"。
        }
        .navigationTitle("关于")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// 第 163 条（11-04 用户："叫hesper就行"）：App 名跟着桌面上的名字（`CFBundleDisplayName`），不再写死。
    static var appName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Hesper"
    }

    static var version: String {
        guard AppEdition.isRelease else { return displayVersion }
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "—"
        return "\(shortVersion)（\(build)）"
    }

    /// 11-15 用户："开发版要有一个小标注 纯看数字我真分辨不出来""开发写1.2（开发） 发布啥都不用写"：
    /// 开发版（Agent 不用买那版，TestFlight 测试用的也是它）写"1.2（开发）"，发布版只写版本号。设置首页"更新日志"那行、"关于"的版本都用它。
    static var displayVersion: String {
        AppEdition.isRelease ? shortVersion : "\(shortVersion)（开发）"
    }

    /// 第 189 条：设置首页"更新日志"那行写的短版本号（"1.1"），和更新日志里的版本号同一种写法。
    static var shortVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
    }
}

// MARK: - 高级设置（第 67 条，10-23 用户："高级设置里面可以选择 重试一些请求的时候不再撤销记忆修改"；默认照旧先提示、可以不再提醒）

/// 失败自动重试、重试时撤不撤销被换掉那几轮 AI 改的记忆、文件编码。第 69 条起是设置首页单独一项；
/// 自动重试、文件编码原来在"系统设置"里，"撤销前先提示"原来在"持久化记忆"里（10-04）。
struct AdvancedSettingsPage: View {
    @ObservedObject var store: ChatStore

    var body: some View {
        Form {
            Section {
                Toggle("失败自动重试", isOn: Binding {
                    store.settings.autoRetryCount > 0
                } set: { isEnabled in
                    store.updateAutoRetryCount(isEnabled ? 5 : 0)
                })
                if store.settings.autoRetryCount > 0 {
                    Stepper("最多重试 \(store.settings.autoRetryCount) 次", value: Binding {
                        store.settings.autoRetryCount
                    } set: { count in
                        store.updateAutoRetryCount(count)
                    }, in: 1...5)
                }
            } header: {
                Text("失败自动重试")
            } footer: {
                Text("断网、超时、服务暂时出错时自动再试，隔 1、3、5 秒，之后每次 5 秒；屏幕上显示“正在重试 x/n”。你点了停止、切到后台、请求参数被拒时不重试。")
            }

            Section {
                Toggle("重试时撤销 AI 改的记忆", isOn: Binding {
                    store.settings.undoesMemoryOnRetry
                } set: { undoes in
                    store.updateUndoesMemoryOnRetry(undoes)
                })
                // 确认框里勾"不再提示"会把它关掉，在这里打开。
                Toggle("撤销前先提示", isOn: Binding {
                    store.settings.asksBeforeUndoingMemory
                } set: { asks in
                    store.updateAsksBeforeUndoingMemory(asks)
                })
                .disabled(!store.settings.undoesMemoryOnRetry)
            } header: {
                Text("重试和记忆")
            } footer: {
                Text("打开时，重试某一轮前，会先撤销那一轮及以后 AI 改过的长期记忆，你手动改的不撤。关掉后记忆原样留着，重来时模型能看到它之前写的。")
            }

            Section {
                NavigationLink(value: SettingsRoute.textEncodingParsing) {
                    LabeledContent("文件编码", value: store.settings.textEncodingSettings.summary)
                }
                // 第 81 条⑦（10-26 用户定）：默认每个对话只用自己的文件夹。
                // 第 327 条（12-13 用户："我没有找到跨对话搜索文件夹的选项"）：原名"所有对话可读可编辑"，改成看得出是什么的名字；Agent 页也放一个。
                Toggle(AdvancedTools.crossConversationFoldersTitle, isOn: Binding {
                    store.settings.allConversationFilesAccessible
                } set: { isOn in
                    store.updateAllConversationFilesAccessible(isOn)
                })
            } header: {
                Text("文件")
            } footer: {
                Text("文件编码：读文本附件时怎么认编码，一般不用改。" + AdvancedTools.crossConversationFoldersTitle + "：" + AdvancedTools.crossConversationFoldersNote)
            }

            // 第 104 条④（10-29 用户："显式缓存也是 加上这个开关 默认开"；说明："只对an请求和百炼请求生效 应该这么说"）。
            Section {
                Toggle("显式缓存", isOn: Binding {
                    store.settings.explicitPromptCacheEnabled
                } set: { isOn in
                    store.updateExplicitPromptCacheEnabled(isOn)
                })
            } header: {
                Text("缓存")
            } footer: {
                // 第 264 条（11-25 用户："改成 只对xx请求格式生效"）：不点名服务商，写请求格式。
                // 实际生效的：Anthropic Messages 格式；Chat Completions 格式只在百炼的地址上（ChatCompletionsAPIClient.isDashScope）。
                // 11-25 18:1x 用户："两个都要说清楚 可以不出现服务商 但是要说明请求格式"：两种格式都写出来，不写 DashScope / 百炼
                // （百炼原生格式本身不带显式缓存，DashScopeAPIClient 没加）。
                Text("只对两种请求格式生效：Anthropic Messages；Chat Completions（仅部分服务地址支持）。")
            }

            // 第 111 条（10-30 用户："这三个探测放到高级设置 每个都有三个开关 自动探测 手动强制指定 … 不传入"）。
            Section {
                Picker("参数", selection: Binding {
                    store.settings.parameterProbeMode
                } set: { mode in
                    store.updateParameterProbeMode(mode)
                }) {
                    ForEach(CapabilityProbeMode.standardCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                Picker("图片", selection: Binding {
                    store.settings.imageInputProbeMode
                } set: { mode in
                    store.updateImageInputProbeMode(mode)
                }) {
                    // 第 173 条：图片多一个"强制发送"。
                    ForEach(CapabilityProbeMode.imageCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                Picker("联网", selection: Binding {
                    store.settings.webSearchProbeMode
                } set: { mode in
                    store.updateWebSearchProbeMode(mode)
                }) {
                    ForEach(CapabilityProbeMode.standardCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
            } header: {
                Text("能力探测")
            } footer: {
                Text("参数指温度、Top P、最大输出长度这类，思考强度不在里面：它在对话设置的“思考强度”页单独选（自动 / 手动 / 强制）。自动探测：选了模型就发几个测试请求，看它支持什么，会用掉少量 Token。手动指定：不探测，在对话设置里自己选，服务不支持时请求会报错。不传入：不探测也不发，对话设置里不出现这一项。图片还有“强制发送”：不探测，所有模型一律发图，模型看不了图时请求会报错；自动探测时也能在对话设置里给单个模型选“强制发送”或“不发”。Claude 格式必须带最大输出长度，选“不传入”也会按模型的输出上限发。")
            }

            // 第 103 条（10-29 用户："103 这个可以设置里面选择 默认safari"）。
            Section {
                Picker("打开链接", selection: Binding {
                    store.settings.linkOpenMode
                } set: { mode in
                    store.updateLinkOpenMode(mode)
                }) {
                    ForEach(LinkOpenMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
            } header: {
                Text("链接")
            } footer: {
                Text("点回答里的链接：Safari 会跳出 App；App 内在当前页面上弹出网页，看完点“完成”回到对话。")
            }
        }
        .navigationTitle("高级设置")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 首页显示（第 64 条，10-23 用户："设置里面加一个首页显示 可以编辑小组件"；"也可以加一个按钮 就是不显示这些话 完全空白"）

/// 小组件各自开关、按住右边拖动排顺序；下面一个开关管问候。第 69 条（10-23 用户："我明明开着问候 结果还是没有显示"）：
/// 问候原来只在小组件都没有时显示，现在开着就显示在小组件上面。
struct HomeScreenSettingsPage: View {
    @ObservedObject var store: ChatStore

    var body: some View {
        List {
            Section {
                ForEach(store.settings.homeScreen.order) { widget in
                    Toggle(widget.title, isOn: Binding {
                        store.settings.homeScreen.enabled.contains(widget)
                    } set: { isOn in
                        store.updateHomeScreen { home in
                            if isOn { home.enabled.insert(widget) } else { home.enabled.remove(widget) }
                        }
                    })
                }
                .onMove { source, destination in
                    store.updateHomeScreen { $0.order.move(fromOffsets: source, toOffset: destination) }
                }
            } header: {
                Text("小组件")
            } footer: {
                Text("接着聊：最近 3 个对话，点一下回到那里。用量统计：今天和本月用了多少 token。按住右边拖动排顺序。")
            }

            Section {
                Toggle("显示问候", isOn: Binding {
                    store.settings.homeScreen.showsGreeting
                } set: { isOn in
                    store.updateHomeScreen { $0.showsGreeting = isOn }
                })
            } footer: {
                Text("新对话的首页按时间说一句话（早上好、夜深了……），下面写日期；有小组件时在小组件上面。小组件和问候都关掉就完全空白。")
            }
        }
        // 一直处在编辑状态，右边常驻拖动把手（只有小组件那一组能拖，没有删除）。
        .environment(\.editMode, .constant(.active))
        .navigationTitle("首页")
        .navigationBarTitleDisplayMode(.inline)
    }
}

extension HomeScreenSettings {
    /// 设置首页那一行的小字：问候和开着的小组件；都没有就是"空白"。
    var summary: String {
        let names = (showsGreeting ? ["问候"] : []) + visibleWidgets.map(\.title)
        return names.isEmpty ? "空白" : names.joined(separator: "、")
    }
}


// MARK: - 后台与提醒（第 138 条；11-11 第 173 条拿掉定位保活）

/// 11-01 用户："单独搞一个设置 是定位保活 …"（第 138 条）。11-11 苹果要求去掉后台定位，用户定"先不做保活了 … 去掉保活和继续任务"（第 173 条）：
/// 这页改叫"后台与提醒"，留常亮（默认开）、两个提醒（默认关，打开时问通知权限，被拒了给一行去系统设置的按钮）。
/// 11-11 加的"OpenAI 后台模式"一节 11-12 跟着后台模式一起去掉（第 179 条）。
struct BackgroundKeepAlivePage: View {
    @ObservedObject var store: ChatStore
    @ObservedObject private var run = AnswerBackgroundRun.shared
    @State private var notificationsDenied = false
    #if DEBUG
    /// 第 180 条：开发版定位保活开关（默认开）。
    @AppStorage(AnswerBackgroundRun.locationKeepAliveKey) private var locationKeepAlive = true
    #endif

    var body: some View {
        Form {
            #if DEBUG
            // 第 180 条（11-12 用户："我的开发板的app要有定位保活 … 就是我手机上的版本要有这个定位的"）：只在开发版，商店版没有这段。
            Section {
                Toggle("定位保活", isOn: Binding {
                    locationKeepAlive
                } set: { isOn in
                    locationKeepAlive = isOn
                    if isOn { run.requestLocationPermission() }
                })
                if locationKeepAlive,
                   run.locationAuthorization == .denied || run.locationAuthorization == .restricted {
                    Button("定位权限没开，去系统设置打开") { openSystemSettings() }
                }
            } header: {
                Text("定位保活（只在开发版）")
            } footer: {
                Text("打开后，回答还在写时你切到后台，本应用会用低精度定位让自己继续运行，写完或回到本应用就停。位置不保存、不上传。商店版没有这一项（苹果不让用后台定位）。")
            }
            #endif
            // 第 173 条（11-11 用户："常量也选上 默认开着"）。
            Section {
                Toggle("回答时屏幕不锁", isOn: Binding {
                    store.settings.keepScreenAwake
                } set: { isOn in
                    store.updateKeepScreenAwake(isOn)
                    run.preferencesChanged()
                })
            } footer: {
                Text("打开后，回答还在写时屏幕不会自动锁定，本应用一直在前台，回答不会被系统停掉；\(Int(ScreenAwakeDimmer.idleSeconds)) 秒不碰屏幕会盖上黑屏省电，点一下回来。写完后恢复系统的自动锁定。\n\n切到别的 App 或锁屏后，系统一般只让本应用再运行 30 秒左右，之后回答会停下，回来后可以点重试。")
            }
            Section {
                Toggle("每做完一步响一声", isOn: Binding {
                    store.settings.stepDoneSound
                } set: { isOn in
                    store.updateStepDoneSound(isOn)
                    if isOn { askNotifications() }
                })
                Toggle("全部写完时提醒", isOn: Binding {
                    store.settings.finishAlert
                } set: { isOn in
                    store.updateFinishAlert(isOn)
                    if isOn { askNotifications() }
                })
                if notificationsDenied, store.settings.stepDoneSound || store.settings.finishAlert {
                    Button("通知权限没开，去系统设置打开") { openSystemSettings() }
                }
            } header: {
                Text("提醒")
            } footer: {
                Text("只在本应用不在前台时提醒，用系统通知：响铃模式下响一声，静音模式下震动。“一步”是 AI 调用一次工具，比如搜索、运行代码。")
            }
        }
        .navigationTitle("后台与提醒")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            #if DEBUG
            run.refreshLocationAuthorization()
            // 默认开着但还没问过定位权限：进这页时问一次（问过的不会再弹）。
            if locationKeepAlive { run.requestLocationPermission() }
            #endif
        }
        .task { notificationsDenied = await run.notificationsDenied() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            Task { notificationsDenied = await run.notificationsDenied() }
        }
    }

    private func askNotifications() {
        Task { notificationsDenied = !(await run.requestNotificationPermission()) }
    }

    private func openSystemSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }
}

/// 第 255 条：打开"完全权限"前的说明（11-24 用户看过三版设计稿定的：分"不再询问 / 仍需询问 / 始终由你本人完成 / 风险提示"四块，
/// 书面写；"打开"前 5 秒是灰的、写着倒数，"取消"一直能点；下拉关掉等于取消）。
/// 第 346 条（12-15 用户："警告最好可以后续继续浏览"）：`onConfirm` 为 nil 是"只看"——同一份内容，底下只有"关闭"，不倒数。
struct FullAgentPermissionNotice: View {
    let onConfirm: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var remaining = AdvancedTools.fullPermissionReadSeconds

    init(onConfirm: (() -> Void)? = nil) {
        self.onConfirm = onConfirm
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(AdvancedTools.fullPermissionTitle)
                        .font(.title3.weight(.semibold))
                    Text(AdvancedTools.fullPermissionIntro)
                        .font(.subheadline)
                        .padding(.top, 6)
                    block("不再询问", AdvancedTools.fullPermissionNoLongerAsks)
                    block("仍需询问", AdvancedTools.fullPermissionStillAsks)
                    block("始终由你本人完成", AdvancedTools.fullPermissionUserOnly)
                    block("风险提示", AdvancedTools.fullPermissionRisks)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.top, 24)
                .padding(.bottom, 12)
            }
            HStack(spacing: 12) {
                if let onConfirm {
                    Button {
                        dismiss()
                    } label: {
                        Text("取消").frame(maxWidth: .infinity)
                    }
                    Button {
                        onConfirm()
                        dismiss()
                    } label: {
                        Text(remaining > 0 ? "打开（\(remaining)）" : "打开")
                            .monospacedDigit()
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(remaining > 0)
                } else {
                    Button {
                        dismiss()
                    } label: {
                        Text("关闭").frame(maxWidth: .infinity)
                    }
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 12)
        }
        .presentationDragIndicator(.visible)
        .task {
            guard onConfirm != nil else { return }
            while remaining > 0 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { return }
                remaining -= 1
            }
        }
    }

    private func block(_ title: String, _ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.subheadline.weight(.semibold))
            ForEach(lines, id: \.self) { line in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("·")
                    Text(line).fixedSize(horizontal: false, vertical: true)
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.top, 16)
    }
}
