import Foundation

/// 外观：跟随系统 / 浅色 / 深色（2026-10-23 第 62 条起只管这个，颜色由 `AppPalette` 管）。
/// 原来还有一个只有浅色的"暖白"（`claudePaper`），存着它的读成浅色 + 默认配色。
enum AppTheme: String, Codable, CaseIterable, Identifiable, Sendable {
    case system
    case light
    case dark

    var id: String { rawValue }

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = AppTheme(rawValue: raw) ?? (raw == "claudePaper" ? .light : .system)
    }

    var title: String {
        switch self {
        case .system:
            return "跟随系统"
        case .light:
            return "浅色"
        case .dark:
            return "深色"
        }
    }
}

/// 配色（第 62 条，10-22 用户："可以模仿claude app的一个黄色做主题 还有主题选择可以多样一些"）：每种都有浅色、深色两套，
/// 跟着外观（`AppTheme`）切换。颜色值在 Views/AppThemeStyle.swift。名字里不出现别家 App 的名字（用户 10-23）。
enum AppPalette: String, Codable, CaseIterable, Identifiable, Sendable {
    case warm
    case standard
    case slate
    case green
    case mono

    var id: String { rawValue }

    /// 新装、旧设置里没有这一项、认不出的值都用它（10-23 第二轮：用户嫌默认的纯黑配系统蓝"廉价"，改成米黄）。
    static let defaultPalette = AppPalette.warm

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = AppPalette(rawValue: raw) ?? .defaultPalette
    }

    var title: String {
        switch self {
        case .standard:
            return "系统"
        case .warm:
            return "米黄"
        case .slate:
            return "石板"
        case .green:
            return "松绿"
        case .mono:
            return "黑白"
        }
    }
}

/// 强调色。`automatic` = 跟着配色走（第 62 条起新装默认；换配色时也换回它）。
enum AppAccentColor: String, Codable, CaseIterable, Identifiable, Sendable {
    case automatic
    case blue
    case teal
    case green
    case orange
    case pink

    var id: String { rawValue }

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = AppAccentColor(rawValue: raw) ?? .automatic
    }

    var title: String {
        switch self {
        case .automatic:
            return "跟随配色"
        case .blue:
            return "蓝色"
        case .teal:
            return "青色"
        case .green:
            return "绿色"
        case .orange:
            return "橙色"
        case .pink:
            return "粉色"
        }
    }
}

enum AppFontSize: String, Codable, CaseIterable, Identifiable, Sendable {
    case compact
    case standard
    case large
    case extraLarge

    var id: String { rawValue }

    var title: String {
        switch self {
        case .compact:
            return "小"
        case .standard:
            return "标准"
        case .large:
            return "大"
        case .extraLarge:
            return "特大"
        }
    }
}

enum MessageStatItem: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case completionTime
    case responseDuration
    case tokenUsage
    case inputTokenUsage
    case outputTokenUsage
    case conversationTokenUsage
    case outputSpeed
    case replyCharacterCount
    case reasoningCharacterCount
    case toolCallCount

    var id: String { rawValue }

    static let defaultSelection: Set<MessageStatItem> = [
        .completionTime,
        .responseDuration,
        .tokenUsage
    ]

    var title: String {
        switch self {
        case .completionTime:
            return "完成时间"
        case .responseDuration:
            return "响应耗时"
        case .tokenUsage:
            return "上下文总 Token"
        case .inputTokenUsage:
            return "输入 Token（上传）"
        case .outputTokenUsage:
            return "输出 Token（下载）"
        case .conversationTokenUsage:
            return "会话累计 Token"
        case .outputSpeed:
            return "平均输出速度"
        case .replyCharacterCount:
            return "回复字数"
        case .reasoningCharacterCount:
            return "思考字数"
        case .toolCallCount:
            return "工具调用"
        }
    }

    var subtitle: String {
        switch self {
        case .completionTime:
            return "回复完成时的本地时间"
        case .responseDuration:
            return "从开始请求到回复完成"
        case .tokenUsage:
            return "最终输入上下文 + 可见回复输出，不包含思考 Token"
        case .inputTokenUsage:
            return "提示词、历史消息和工具结果占用"
        case .outputTokenUsage:
            return "模型生成正文与思考内容占用"
        case .conversationTokenUsage:
            return "当前会话中接口已返回的 Token 合计"
        case .outputSpeed:
            return "按输出 Token 和总响应时间计算"
        case .replyCharacterCount:
            return "回复正文包含的字符数量"
        case .reasoningCharacterCount:
            return "思考内容包含的字符数量"
        case .toolCallCount:
            return "本次回复调用工具的次数"
        }
    }

    var systemImage: String {
        switch self {
        case .completionTime:
            return "clock"
        case .responseDuration:
            return "stopwatch"
        case .tokenUsage:
            return "number.circle"
        case .inputTokenUsage:
            return "arrow.up.circle"
        case .outputTokenUsage:
            return "arrow.down.circle"
        case .conversationTokenUsage:
            return "sum"
        case .outputSpeed:
            return "speedometer"
        case .replyCharacterCount:
            return "textformat.123"
        case .reasoningCharacterCount:
            return "brain.head.profile"
        case .toolCallCount:
            return "wrench.and.screwdriver"
        }
    }
}

/// 第 148 条（11-02 用户："我们做个开关 1.按照服务器返回的token进行上下文估算 2.按照本机规则进行估算 然后q&a说明为啥有这两个选项"）：
/// 起因是一个中转站命中缓存时只报没命中的那部分输入，右上角掉到 1%、自动压缩不再触发；别的服务商都正常，所以不做专门适配，交给用户按模型选。
enum ContextTokenSource: String, Codable, CaseIterable, Identifiable, Sendable {
    /// 按服务商每次报回来的 token 数（原来的算法，默认）。
    case server
    /// 本机估算：不看服务商报的数，也不拿它校准，按字数粗算。
    case local

    var id: String { rawValue }

    var title: String {
        switch self {
        case .server:
            return "按服务商返回"
        case .local:
            return "本机估算"
        }
    }

    /// 选项旁边的问号点开看到的说明（Q&A 里也有一问，说法一致）。
    static let helpText = """
    按服务商返回：用服务商每次报回来的 token 数算，通常最准。

    本机估算：不看服务商报的数，按字数在本机粗算，只是个大概；系统提示和工具说明不算在内，会比实际少一些。

    为什么有两种：有的中转站报回来的数不对（比如把命中缓存的部分减掉了），右上角的用量会突然变得很小，自动压缩也不会触发。遇到这种情况，给这个模型选“本机估算”。

    只影响右上角的用量和自动压缩；回答下面的“输入”“输出”仍是服务商报的数。
    """
}

enum ContextCompactionMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case off
    case manual
    case automatic

    var id: String { rawValue }

    static let selectionOrder: [ContextCompactionMode] = [.automatic, .manual, .off]

    var title: String {
        switch self {
        case .off:
            return "关闭"
        case .manual:
            return "手动"
        case .automatic:
            return "自动"
        }
    }
}

enum PersistentMemoryMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case off
    case manual
    case automatic

    var id: String { rawValue }

    /// 第 69 条起设置里只剩"开 / 关"：原来"手动""自动"实际一样（每次回答都给 AI 记忆工具），"手动"只多一个"立即整理"按钮。
    /// 旧设置里存的 manual 照样读得出来，算开着。
    var isOn: Bool { self != .off }

    var title: String {
        switch self {
        case .off:
            return "关闭"
        case .manual:
            return "手动"
        case .automatic:
            return "自动"
        }
    }
}

struct PromptTemplate: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var title: String
    var content: String
    var createdAt: Date

    init(
        id: UUID = UUID(),
        title: String,
        content: String,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.content = content
        self.createdAt = createdAt
    }

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case content
        case createdAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try container.decode(String.self, forKey: .title)
        content = try container.decode(String.self, forKey: .content)
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
    }

    /// 第 121 条（10-31 用户："删"）：去掉"默认"那条（"你是一个简洁、准确、有帮助的中文助手。"）；已经存下的模板不动。
    static let systemDefaults: [PromptTemplate] = [
        PromptTemplate(
            id: UUID(uuidString: "70D93FA6-611D-4A9F-8C34-B1B7C4B07180")!,
            title: "空",
            content: ""
        )
    ]
}

/// 高级工具的权限（2026-10-21 第 52 条，用户定两档）："询问"＝模型要用这个工具时先弹框问一声，点"允许"才执行；"始终"＝直接执行。
/// 浏览器默认"询问"（会联网、会在网页上点按填表），不联网的代码执行、搜旧对话默认"始终"。
enum ToolPermissionLevel: String, Codable, CaseIterable, Identifiable, Sendable {
    case ask
    case always

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ask:
            return "询问"
        case .always:
            return "始终"
        }
    }
}
