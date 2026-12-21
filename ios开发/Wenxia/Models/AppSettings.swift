import Foundation

/// 首页（空对话）上的小组件（第 64 条，10-23 用户："设置里面加一个首页显示 可以编辑小组件 比如接着聊 用量统计"）。
enum HomeWidget: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    /// 最近几个对话，点了回到那个对话。
    case recentChats
    /// 今天、本月用了多少 token，点了看用量统计。
    case usage

    var id: String { rawValue }

    var title: String {
        switch self {
        case .recentChats: return "接着聊"
        case .usage: return "用量统计"
        }
    }
}

/// 首页显示什么：小组件的先后顺序、开着哪几个；都没有时显示一句按时间的问候，问候也关了就完全空白。
struct HomeScreenSettings: Codable, Equatable, Sendable {
    /// 全部小组件的先后顺序（关着的也在里面，打开时回到原来的位置）。
    var order: [HomeWidget]
    var enabled: Set<HomeWidget>
    var showsGreeting: Bool

    init(order: [HomeWidget] = HomeWidget.allCases, enabled: Set<HomeWidget> = Set(HomeWidget.allCases), showsGreeting: Bool = true) {
        self.order = order
        self.enabled = enabled
        self.showsGreeting = showsGreeting
        normalize()
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        order = try container.decodeIfPresent([HomeWidget].self, forKey: .order) ?? HomeWidget.allCases
        enabled = try container.decodeIfPresent(Set<HomeWidget>.self, forKey: .enabled) ?? Set(HomeWidget.allCases)
        showsGreeting = try container.decodeIfPresent(Bool.self, forKey: .showsGreeting) ?? true
        normalize()
    }

    /// 开着的小组件，按顺序。
    var visibleWidgets: [HomeWidget] { order.filter(enabled.contains) }

    /// 顺序里去掉重复的，以后新加的小组件补在最后。
    private mutating func normalize() {
        var seen = Set<HomeWidget>()
        order = order.filter { seen.insert($0).inserted } + HomeWidget.allCases.filter { !seen.contains($0) }
    }

    static let defaults = HomeScreenSettings()
}

/// 点回答里的链接用什么打开（第 103 条，10-29 用户："103 这个可以设置里面选择 默认safari"）。
enum LinkOpenMode: String, Codable, CaseIterable, Sendable {
    /// 跳到 Safari。
    case safari
    /// 在 App 里弹出网页（SFSafariViewController），看完点完成回到对话。
    case inApp

    var title: String {
        switch self {
        case .safari: return "Safari"
        case .inApp: return "App 内"
        }
    }
}

/// 第 111 条（10-30 用户："这三个探测放到高级设置 每个都有三个开关 自动探测 手动强制指定 … 不传入"）：
/// 参数、图片、联网三类各怎么定。思考强度不归"参数"这一类，照旧自动处理。
enum CapabilityProbeMode: String, Codable, CaseIterable, Sendable {
    /// 选了模型就自动探测，按探测结果发。
    case automatic
    /// 不探测；具体发什么在对话设置里自己选，服务不支持时请求会报错。
    case manual
    /// 第 173 条（11-11 用户："图片其实加入一个 强制就行"）：只给"图片"用——不探测，图片一律发给模型，模型看不了图时请求会报错。
    case forced
    /// 不探测、不发；对话设置里不出现这一组。
    case omitted

    var title: String {
        switch self {
        case .automatic: return "自动探测"
        case .manual: return "手动指定"
        case .forced: return "强制发送"
        case .omitted: return "不传入"
        }
    }

    /// 参数、联网的选项（没有"强制发送"）。
    static let standardCases: [CapabilityProbeMode] = [.automatic, .manual, .omitted]
    /// 图片的选项。
    static let imageCases: [CapabilityProbeMode] = [.automatic, .manual, .forced, .omitted]
}

struct AppSettings: Codable, Equatable, Sendable {
    var configurations: [APIConfiguration]
    var activeConfigurationID: UUID?
    var theme: AppTheme
    /// 配色（第 62 条）。
    var palette: AppPalette
    var accentColor: AppAccentColor
    var fontSize: AppFontSize
    var showMessageStats: Bool
    var messageStatItems: Set<MessageStatItem>
    /// 第 141 条：输入框下面那行"内容由 AI 生成，AI 也会犯错"（设置 → 外观能关，默认开）。
    var showsComposerNote: Bool
    /// 第 138 条：App 在后台时，每做完一步（一个工具调用）发一条带声音的通知；默认关。
    var stepDoneSound: Bool
    /// 第 138 条：App 在后台时，回答全部写完发一条带声音的通知（静音模式下是震动，跟系统设置走）；默认关。
    var finishAlert: Bool
    /// 第 173 条（11-11 用户"常量也选上 默认开着"）：回答在写、App 在前台时屏幕不自动锁，一段时间不碰盖一层黑屏；默认开。
    var keepScreenAwake: Bool
    var contextCompactionMode: ContextCompactionMode
    var persistentMemoryMode: PersistentMemoryMode
    var textEncodingSettings: TextEncodingSettings
    var systemPromptTemplates: [PromptTemplate]
    var promptTemplates: [PromptTemplate]
    /// 自动重试次数：生成失败后自动重新请求的次数，0 表示关闭。
    var autoRetryCount: Int
    /// 重试次数默认值的版本：1 = 默认已从 3 改成 5（2026-10-22），旧设置里的 3 只在升到 1 时改一次。
    var autoRetryDefaultsRevision = 1
    /// 重试前，要撤销被换掉那几轮改过的长期记忆时先弹框确认（2026-10-04）。弹框里勾"不再提示"会关掉它。
    var asksBeforeUndoingMemory: Bool
    /// 重试（整条重来、从某一轮重来）前撤销被换掉那几轮 AI 改过的长期记忆（第 67 条，高级设置）。关掉就原样留着、也不弹框。
    var undoesMemoryOnRetry: Bool
    /// 显式缓存（第 104 条④，高级设置，默认开）：Anthropic 格式和百炼的请求带 `cache_control`，别的格式本来自动缓存、不带。
    var explicitPromptCacheEnabled: Bool
    /// 点回答里的链接用什么打开（第 103 条，默认 Safari）。
    var linkOpenMode: LinkOpenMode
    /// 第 111 条：温度这类生成参数默认不传入；图片、联网默认自动探测。
    var parameterProbeMode: CapabilityProbeMode
    var imageInputProbeMode: CapabilityProbeMode
    var webSearchProbeMode: CapabilityProbeMode
    /// 高级工具的权限（第 52 条）：浏览器默认"询问"，代码执行、搜旧对话默认"始终"。
    var browserPermission: ToolPermissionLevel
    var javaScriptPermission: ToolPermissionLevel
    var conversationSearchPermission: ToolPermissionLevel
    /// 读用户放进对话文件夹的文件（第 83 条，10-26 用户："首次询问 然后让用户选 2.没选所有对话始终 就每次对话第一次问他一下"）：
    /// 默认"询问"，每个对话第一次读时问一次。
    var userFilesPermission: ToolPermissionLevel
    /// 对话文件夹的读、改（第 81 条），默认都是"询问"。
    var fileReadPermission: ToolPermissionLevel
    var fileWritePermission: ToolPermissionLevel
    /// 系统"提醒事项"、闹钟（第 116、117 条），默认都是"询问"。
    var remindersPermission: ToolPermissionLevel
    var alarmsPermission: ToolPermissionLevel
    /// 网页下载、网页上传（第 184 条），默认都是"询问"。
    var webDownloadPermission: ToolPermissionLevel
    var webUploadPermission: ToolPermissionLevel
    /// 高级设置"所有对话可读可编辑"（第 81 条⑦）：打开后 AI 能用别的对话的文件夹；默认关，只用自己这个对话的。
    var allConversationFilesAccessible: Bool
    /// 浏览器危险动作里用户选过"这一类以后不再问"的类别；设置里能改回。
    var browserSkippedAskCategories: Set<BrowserActionCategory>
    /// AI 搜索用哪家（第 186 条，设置 → 浏览器），默认必应。
    var browserSearchEngine: BrowserSearchEngine
    /// 确认过"始终"的工具组（第 68 条）：询问卡上点过"所有对话始终允许"，或在设置里自己选了"始终"。
    /// 权限是"始终"但不在这里的（默认的代码执行、搜旧对话），第一次要用时也先问一次。
    var confirmedAlwaysToolGroups: Set<AdvancedTools.PermissionGroup>
    /// Agent 模式"完全权限"（第 255 条，11-24 用户定方案 B）：打开后各组工具都当"始终"、第一次用也不问，网页里提交、发送这类
    /// 动作也不问；几张防骗的询问照旧（见 `AdvancedTools.fullPermissionStillAsks`）。盖在各组设置上面，不改各组原来的设置。默认关。
    var fullAgentPermission: Bool
    /// 首页显示什么（第 64 条）。
    var homeScreen: HomeScreenSettings
    /// 第 329 条：子代理能用哪些模型（设置 → Agent 模式 → 子代理），默认只用主 AI 的模型。
    var subagentModelPolicy: SubagentModelPolicy = .mainModelOnly
    /// 第 329 条（2.0，第 82 条）：设置 → Agent 模式 → SSH 里的服务器（密码、私钥不在这里，在钥匙串）。
    var sshServers: [SSHServer] = []
    /// 第 333 条（12-15 用户："ssh和模型配置一样也要有一个保存草稿 草稿不给ai看"）：没填完的服务器单独放这里，AI 只读 `sshServers`。
    var sshServerDrafts: [SSHServer] = []
    /// SSH 跑命令的权限，默认每条先问；开了完全权限就不问。
    var sshPermission: ToolPermissionLevel = .ask
    /// SSH 页的使用须知点过"接受"（12-14 用户定：不接受不给用 SSH）。
    var sshNoticeAccepted = false
    /// 第 344 条：SSH 高危命令（删整个目录、格式化、关机重启……）"一直允许"：默认关＝每次单独问（开了完全权限也问）；
    /// 高危询问卡上点"一直允许"或 SSH 设置里改。子代理的高危命令不管这个，每条照样先给主 AI 审。
    var sshHighRiskAlwaysAllowed = false

    init(
        configurations: [APIConfiguration],
        activeConfigurationID: UUID?,
        theme: AppTheme = .system,
        palette: AppPalette = .defaultPalette,
        accentColor: AppAccentColor = .automatic,
        fontSize: AppFontSize = .standard,
        showMessageStats: Bool = true,
        messageStatItems: Set<MessageStatItem> = MessageStatItem.defaultSelection,
        showsComposerNote: Bool = true,
        stepDoneSound: Bool = false,
        finishAlert: Bool = false,
        keepScreenAwake: Bool = true,
        contextCompactionMode: ContextCompactionMode = .automatic,
        // 第 146 条（11-02 用户"长期记忆默认关掉吧"）：新装默认关。旧设置文件里没有这一项的照旧按开读（下面 decode），不改已经在用的人。
        persistentMemoryMode: PersistentMemoryMode = .off,
        textEncodingSettings: TextEncodingSettings = .defaults,
        systemPromptTemplates: [PromptTemplate] = PromptTemplate.systemDefaults,
        promptTemplates: [PromptTemplate] = [],
        autoRetryCount: Int = 5,
        asksBeforeUndoingMemory: Bool = true,
        undoesMemoryOnRetry: Bool = true,
        explicitPromptCacheEnabled: Bool = true,
        linkOpenMode: LinkOpenMode = .safari,
        parameterProbeMode: CapabilityProbeMode = .omitted,
        imageInputProbeMode: CapabilityProbeMode = .automatic,
        webSearchProbeMode: CapabilityProbeMode = .automatic,
        browserPermission: ToolPermissionLevel = .ask,
        browserSkippedAskCategories: Set<BrowserActionCategory> = [],
        browserSearchEngine: BrowserSearchEngine = .bing,
        javaScriptPermission: ToolPermissionLevel = .always,
        conversationSearchPermission: ToolPermissionLevel = .always,
        userFilesPermission: ToolPermissionLevel = .ask,
        fileReadPermission: ToolPermissionLevel = .ask,
        fileWritePermission: ToolPermissionLevel = .ask,
        remindersPermission: ToolPermissionLevel = .ask,
        alarmsPermission: ToolPermissionLevel = .ask,
        webDownloadPermission: ToolPermissionLevel = .ask,
        webUploadPermission: ToolPermissionLevel = .ask,
        allConversationFilesAccessible: Bool = false,
        confirmedAlwaysToolGroups: Set<AdvancedTools.PermissionGroup> = [],
        fullAgentPermission: Bool = false,
        homeScreen: HomeScreenSettings = .defaults
    ) {
        self.configurations = configurations
        self.activeConfigurationID = activeConfigurationID
        self.theme = theme
        self.palette = palette
        self.accentColor = accentColor
        self.fontSize = fontSize
        self.showMessageStats = showMessageStats
        self.messageStatItems = messageStatItems
        self.showsComposerNote = showsComposerNote
        self.stepDoneSound = stepDoneSound
        self.finishAlert = finishAlert
        self.keepScreenAwake = keepScreenAwake
        self.contextCompactionMode = contextCompactionMode
        self.persistentMemoryMode = persistentMemoryMode
        self.textEncodingSettings = textEncodingSettings
        self.systemPromptTemplates = systemPromptTemplates
        self.promptTemplates = promptTemplates
        self.autoRetryCount = autoRetryCount
        self.asksBeforeUndoingMemory = asksBeforeUndoingMemory
        self.undoesMemoryOnRetry = undoesMemoryOnRetry
        self.explicitPromptCacheEnabled = explicitPromptCacheEnabled
        self.linkOpenMode = linkOpenMode
        self.parameterProbeMode = parameterProbeMode
        self.imageInputProbeMode = imageInputProbeMode
        self.webSearchProbeMode = webSearchProbeMode
        self.browserPermission = browserPermission
        self.browserSkippedAskCategories = browserSkippedAskCategories
        self.browserSearchEngine = browserSearchEngine
        self.javaScriptPermission = javaScriptPermission
        self.conversationSearchPermission = conversationSearchPermission
        self.userFilesPermission = userFilesPermission
        self.fileReadPermission = fileReadPermission
        self.fileWritePermission = fileWritePermission
        self.remindersPermission = remindersPermission
        self.alarmsPermission = alarmsPermission
        self.webDownloadPermission = webDownloadPermission
        self.webUploadPermission = webUploadPermission
        self.allConversationFilesAccessible = allConversationFilesAccessible
        self.confirmedAlwaysToolGroups = confirmedAlwaysToolGroups
        self.fullAgentPermission = fullAgentPermission
        self.homeScreen = homeScreen
    }

    enum CodingKeys: String, CodingKey {
        case configurations
        case activeConfigurationID
        case theme
        case palette
        case accentColor
        case fontSize
        case showMessageStats
        case messageStatItems
        case showsComposerNote
        case stepDoneSound
        case finishAlert
        case keepScreenAwake
        case contextCompactionMode
        case persistentMemoryMode
        case textEncodingSettings
        case systemPromptTemplates
        case promptTemplates
        case autoRetryCount
        case autoRetryDefaultsRevision
        case asksBeforeUndoingMemory
        case undoesMemoryOnRetry
        case explicitPromptCacheEnabled
        case linkOpenMode
        case parameterProbeMode
        case imageInputProbeMode
        case webSearchProbeMode
        case browserPermission
        case javaScriptPermission
        case conversationSearchPermission
        case userFilesPermission
        case fileReadPermission
        case fileWritePermission
        case remindersPermission
        case alarmsPermission
        case webDownloadPermission
        case webUploadPermission
        case allConversationFilesAccessible
        case browserSkippedAskCategories
        case browserSearchEngine
        case confirmedAlwaysToolGroups
        case fullAgentPermission
        case homeScreen
        case subagentModelPolicy
        case sshServers
        case sshServerDrafts
        case sshPermission
        case sshNoticeAccepted
        case sshHighRiskAlwaysAllowed
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        configurations = try container.decode([APIConfiguration].self, forKey: .configurations)
        activeConfigurationID = try container.decodeIfPresent(UUID.self, forKey: .activeConfigurationID)
        theme = try container.decodeIfPresent(AppTheme.self, forKey: .theme) ?? .system
        palette = try container.decodeIfPresent(AppPalette.self, forKey: .palette) ?? .defaultPalette
        accentColor = try container.decodeIfPresent(AppAccentColor.self, forKey: .accentColor) ?? .automatic
        fontSize = try container.decodeIfPresent(AppFontSize.self, forKey: .fontSize) ?? .standard
        showMessageStats = try container.decodeIfPresent(Bool.self, forKey: .showMessageStats) ?? true
        messageStatItems = try container.decodeIfPresent(Set<MessageStatItem>.self, forKey: .messageStatItems)
            ?? MessageStatItem.defaultSelection
        showsComposerNote = try container.decodeIfPresent(Bool.self, forKey: .showsComposerNote) ?? true
        stepDoneSound = try container.decodeIfPresent(Bool.self, forKey: .stepDoneSound) ?? false
        finishAlert = try container.decodeIfPresent(Bool.self, forKey: .finishAlert) ?? false
        keepScreenAwake = try container.decodeIfPresent(Bool.self, forKey: .keepScreenAwake) ?? true
        contextCompactionMode = try container.decodeIfPresent(ContextCompactionMode.self, forKey: .contextCompactionMode) ?? .automatic
        persistentMemoryMode = try container.decodeIfPresent(PersistentMemoryMode.self, forKey: .persistentMemoryMode) ?? .off
        textEncodingSettings = try container.decodeIfPresent(TextEncodingSettings.self, forKey: .textEncodingSettings) ?? .defaults
        systemPromptTemplates = try container.decodeIfPresent([PromptTemplate].self, forKey: .systemPromptTemplates)
            ?? PromptTemplate.systemDefaults
        promptTemplates = try container.decodeIfPresent([PromptTemplate].self, forKey: .promptTemplates) ?? []
        // 第 84 条去掉了常用提示词：旧的 settings.json 里的 promptOptions 读的时候不管，下次存就没了。
        // 2026-10-22 默认从 3 次改成 5 次。存着旧默认 3、又没换过版本的，一次性改成 5；以后用户再调成几次就是几次。
        let storedRetryCount = try container.decodeIfPresent(Int.self, forKey: .autoRetryCount)
        let retryDefaultsRevision = try container.decodeIfPresent(Int.self, forKey: .autoRetryDefaultsRevision) ?? 0
        if let storedRetryCount, !(storedRetryCount == 3 && retryDefaultsRevision < 1) {
            autoRetryCount = storedRetryCount
        } else {
            autoRetryCount = 5
        }
        asksBeforeUndoingMemory = try container.decodeIfPresent(Bool.self, forKey: .asksBeforeUndoingMemory) ?? true
        undoesMemoryOnRetry = try container.decodeIfPresent(Bool.self, forKey: .undoesMemoryOnRetry) ?? true
        explicitPromptCacheEnabled = try container.decodeIfPresent(Bool.self, forKey: .explicitPromptCacheEnabled) ?? true
        linkOpenMode = (try? container.decodeIfPresent(LinkOpenMode.self, forKey: .linkOpenMode)) ?? .safari
        parameterProbeMode = (try? container.decodeIfPresent(CapabilityProbeMode.self, forKey: .parameterProbeMode)) ?? .omitted
        imageInputProbeMode = (try? container.decodeIfPresent(CapabilityProbeMode.self, forKey: .imageInputProbeMode)) ?? .automatic
        webSearchProbeMode = (try? container.decodeIfPresent(CapabilityProbeMode.self, forKey: .webSearchProbeMode)) ?? .automatic
        browserPermission = try container.decodeIfPresent(ToolPermissionLevel.self, forKey: .browserPermission) ?? .ask
        javaScriptPermission = try container.decodeIfPresent(ToolPermissionLevel.self, forKey: .javaScriptPermission) ?? .always
        conversationSearchPermission = try container.decodeIfPresent(ToolPermissionLevel.self, forKey: .conversationSearchPermission) ?? .always
        userFilesPermission = try container.decodeIfPresent(ToolPermissionLevel.self, forKey: .userFilesPermission) ?? .ask
        fileReadPermission = try container.decodeIfPresent(ToolPermissionLevel.self, forKey: .fileReadPermission) ?? .ask
        fileWritePermission = try container.decodeIfPresent(ToolPermissionLevel.self, forKey: .fileWritePermission) ?? .ask
        remindersPermission = try container.decodeIfPresent(ToolPermissionLevel.self, forKey: .remindersPermission) ?? .ask
        alarmsPermission = try container.decodeIfPresent(ToolPermissionLevel.self, forKey: .alarmsPermission) ?? .ask
        webDownloadPermission = try container.decodeIfPresent(ToolPermissionLevel.self, forKey: .webDownloadPermission) ?? .ask
        webUploadPermission = try container.decodeIfPresent(ToolPermissionLevel.self, forKey: .webUploadPermission) ?? .ask
        allConversationFilesAccessible = try container.decodeIfPresent(Bool.self, forKey: .allConversationFilesAccessible) ?? false
        browserSkippedAskCategories = try container.decodeIfPresent(Set<BrowserActionCategory>.self, forKey: .browserSkippedAskCategories) ?? []
        // 认不出的（以后版本加的搜索引擎）退回必应，不让整份设置读不出来。
        browserSearchEngine = (try? container.decodeIfPresent(BrowserSearchEngine.self, forKey: .browserSearchEngine)) ?? .bing
        confirmedAlwaysToolGroups = try container.decodeIfPresent(Set<AdvancedTools.PermissionGroup>.self, forKey: .confirmedAlwaysToolGroups) ?? []
        fullAgentPermission = try container.decodeIfPresent(Bool.self, forKey: .fullAgentPermission) ?? false
        homeScreen = try container.decodeIfPresent(HomeScreenSettings.self, forKey: .homeScreen) ?? .defaults
        subagentModelPolicy = (try? container.decodeIfPresent(SubagentModelPolicy.self, forKey: .subagentModelPolicy)) ?? .mainModelOnly
        sshServers = (try? container.decodeIfPresent([SSHServer].self, forKey: .sshServers)) ?? []
        sshServerDrafts = (try? container.decodeIfPresent([SSHServer].self, forKey: .sshServerDrafts)) ?? []
        sshPermission = (try? container.decodeIfPresent(ToolPermissionLevel.self, forKey: .sshPermission)) ?? .ask
        sshNoticeAccepted = (try? container.decodeIfPresent(Bool.self, forKey: .sshNoticeAccepted)) ?? false
        sshHighRiskAlwaysAllowed = (try? container.decodeIfPresent(Bool.self, forKey: .sshHighRiskAlwaysAllowed)) ?? false
    }

    /// 新装的 App 没有模型配置，用户自己在"设置 → 模型配置"里加（11-02 用户："空白的app 会有一个默认的空的模型配置 不要 删掉"）。
    /// 没有配置时 `activeConfiguration` 给一份不存盘的空白配置兜底。
    static let defaults = AppSettings(
        configurations: [],
        activeConfigurationID: nil
    )

    var activeConfiguration: APIConfiguration {
        configurations.first { $0.id == activeConfigurationID } ?? configurations.first ?? .blankProvider
    }
}
