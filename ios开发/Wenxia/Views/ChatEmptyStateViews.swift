import SwiftUI
import UIKit

/// 首页（空对话）：设置里"首页"开着的小组件按顺序排（接着聊、用量统计）；一个都没有（或都没内容）时，
/// 中间一句按时间的问候和日期；问候也关了就完全空白（第 64 条，10-23 用户定）。
/// 第 69 条（10-23 用户："我明明开着问候 结果还是没有显示"；"这个可以大一点 剧中 稍微向下一点点"）：
/// 问候开着时，有小组件也显示，放在小组件上面、居中、比原来大一号，上面多留一点。
/// 更早：01:45 那版是常用提示词列表，第二、三轮试过大字问候、点阵 + 模型名；常用提示词后来挪进"+"菜单，10-26 第 84 条去掉了。
struct EmptyChatView: View {
    @ObservedObject var store: ChatStore
    @Environment(\.appThemeStyle) private var theme
    @State private var showingUsage = false

    var body: some View {
        let home = store.settings.homeScreen
        let recent = home.enabled.contains(.recentChats) ? recentSessions : []
        // 接着聊没有可接的对话时不占地方；剩下的一个都没有就按问候 / 空白处理。
        let widgets = home.visibleWidgets.filter { $0 != .recentChats || !recent.isEmpty }
        Group {
            if !widgets.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 28) {
                        if home.showsGreeting {
                            HomeGreetingView()
                                .frame(maxWidth: .infinity)
                                .padding(.top, 28)
                                .padding(.bottom, 12)
                        }
                        ForEach(widgets) { widget in
                            switch widget {
                            case .recentChats:
                                RecentChatsWidget(sessions: recent, store: store)
                            case .usage:
                                UsageWidget { showingUsage = true }
                            }
                        }
                    }
                    .frame(maxWidth: 520, alignment: .leading)
                    .padding(.horizontal, 22)
                    .padding(.top, 36)
                    .frame(maxWidth: .infinity)
                }
            } else if home.showsGreeting {
                HomeGreetingView()
                    .padding(.bottom, 40)
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $showingUsage) {
            NavigationStack {
                UsageStatisticsPage(store: store)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { showingUsage = false }
                        }
                    }
            }
            .environment(\.appThemeStyle, theme)
        }
    }

    /// 最近 3 个有内容的对话（不含眼前这个空的），新的在上。
    private var recentSessions: [ChatSession] {
        Array(store.sessions.lazy
            .filter { $0.id != store.selectedSessionID && !$0.messages.isEmpty && !$0.isSubagent }
            .sorted { $0.updatedAt > $1.updatedAt }
            .prefix(3))
    }
}

/// 小组件上面那行小字标题。
private struct HomeWidgetTitle: View {
    let text: String
    @Environment(\.appThemeStyle) private var theme

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(theme.secondaryText)
    }
}

/// 接着聊：最近几个对话，一行标题、一行最后一句、右边多久以前；点了回到那个对话。
private struct RecentChatsWidget: View {
    let sessions: [ChatSession]
    let store: ChatStore
    @Environment(\.appThemeStyle) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HomeWidgetTitle(text: HomeWidget.recentChats.title)
            ForEach(Array(sessions.enumerated()), id: \.element.id) { index, session in
                if index > 0 {
                    Rectangle().fill(theme.border).frame(height: 0.5)
                }
                Button {
                    store.selectSession(session)
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(store.displayTitle(for: session))
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(theme.primaryText)
                                .lineLimit(1)
                            if let preview = Self.preview(of: session) {
                                HomePreviewLine.text(preview, mathColor: UIColor(theme.secondaryText))
                                    .font(.caption)
                                    .foregroundStyle(theme.secondaryText)
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 8)
                        SessionRelativeTimeText(date: session.updatedAt)
                            .font(.caption)
                            .foregroundStyle(theme.secondaryText)
                    }
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("接着聊：\(store.displayTitle(for: session))")
                .accessibilityHint("轻点回到这个对话")
            }
        }
    }

    /// 最后一句有字的消息的第一行（Markdown 原文，画法见 `HomePreviewLine`）。只看前 160 个字，长回答不整段扫。
    static func preview(of session: ChatSession) -> String? {
        guard let text = session.messages.last(where: { $0.text.contains { !$0.isWhitespace } })?.text else { return nil }
        let line = text.prefix(160).split(whereSeparator: \.isNewline)
            .first { $0.contains { !$0.isWhitespace } }
            .map(String.init) ?? ""
        return line.isEmpty ? nil : line
    }
}

/// 第 107 条③（10-31 用户："接着聊可以渲染上富文本"）："接着聊"那一行原来只去掉行首的 `#>*-` 记号，行中间的 `**`、`$…$`
/// 原样露着。现在这一行按 Markdown 解析，拼成一个 `Text`：粗体、斜体、删除线、行内代码照正文的样子，行内公式画成图
/// （比一行字高很多的写原文，免得这一行撑高），链接、图片只留字；标题、列表、引用的记号不显示。还是一行、字号颜色照旧。
@MainActor
enum HomePreviewLine {
    /// 首页会反复重画，同一行不重复解析、画公式（最多留 30 行）。
    private static var cache: [String: Text] = [:]

    static func text(_ markdown: String, mathColor: UIColor) -> Text {
        // 字号也进键：改了系统字号，公式图要按新字号重画。
        let size = UIFont.preferredFont(forTextStyle: .caption1).pointSize
        let key = markdown + "\u{1}" + mathColor.description + "\u{1}\(size)"
        if let cached = cache[key] { return cached }
        let text = inlines(of: RichMarkdownParser.parse(markdown).first).map {
            $0.reduce(Text("")) { $0 + piece($1, mathColor: mathColor, size: size) }
        } ?? Text(markdown)
        if cache.count >= 30 { cache.removeAll() }
        cache[key] = text
        return text
    }

    /// 这一行第一块里的字：标题、段落照用，列表取第一项、引用取里面第一块，代码块取代码。
    private static func inlines(of block: RichMarkdownBlock?) -> [RichMarkdownInline]? {
        switch block {
        case let .heading(_, content)?, let .paragraph(content)?:
            return content
        case let .unorderedList(items)?, let .orderedList(_, items)?:
            return inlines(of: items.first?.blocks.first)
        case let .blockquote(blocks)?:
            return inlines(of: blocks.first)
        case let .codeBlock(language, code)?:
            let first = code.split(whereSeparator: \.isNewline).first.map(String.init) ?? language ?? ""
            return first.isEmpty ? nil : [.code(first)]
        case let .plainText(text)?:
            return [.text(text)]
        default:
            return nil
        }
    }

    private static func piece(_ inline: RichMarkdownInline, mathColor: UIColor, size: CGFloat) -> Text {
        func join(_ children: [RichMarkdownInline]) -> Text {
            children.reduce(Text("")) { $0 + piece($1, mathColor: mathColor, size: size) }
        }
        switch inline {
        case let .text(text):
            return Text(text)
        case .softBreak, .lineBreak:
            return Text(" ")
        case let .code(code):
            return Text(code).font(.caption.monospaced())
        case let .emphasis(children):
            return join(children).italic()
        case let .strong(children):
            return join(children).bold()
        case let .strikethrough(children):
            return join(children).strikethrough()
        case let .underline(children), let .highlight(children), let .scaled(_, children):
            return join(children)
        case let .ruby(children, reading):
            return join(children) + Text("(\(reading))")
        case let .link(_, _, children):
            return join(children)
        case let .image(_, _, alt):
            return join(alt)
        case let .html(html):
            return Text(html)
        case let .math(math):
            guard !math.isDisplay,
                  let rendered = InlineMathRenderer.render(latex: math.latex, fontSize: size, color: mathColor),
                  rendered.image.size.height <= size * 1.6 else {
                return Text(math.latex)
            }
            return Text(Image(uiImage: rendered.image)).baselineOffset(-rendered.descent)
        }
    }
}

/// 用量统计：今天、本月一共用了多少 token（输入 + 输出，含思考，和用量统计页"算上思考"一样）；点了看用量统计页。
private struct UsageWidget: View {
    let onOpen: () -> Void
    @Environment(\.appThemeStyle) private var theme
    @State private var today: Int?
    @State private var month: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HomeWidgetTitle(text: HomeWidget.usage.title)
            Button(action: onOpen) {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    figure("今天", today)
                    figure("本月", month)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(theme.secondaryText)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("用量统计：今天 \(today.map(TokenCountText.short) ?? "—")，本月 \(month.map(TokenCountText.short) ?? "—") token")
        }
        .task { await load() }
    }

    private func figure(_ title: String, _ value: Int?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value.map(TokenCountText.short) ?? "—")
                .font(.title3.monospacedDigit())
                .foregroundStyle(theme.primaryText)
            Text(title + " · token")
                .font(.caption)
                .foregroundStyle(theme.secondaryText)
        }
        .frame(minWidth: 120, alignment: .leading)
    }

    private func load() async {
        let calendar = Calendar.current
        let now = Date()
        let dayStart = calendar.startOfDay(for: now)
        let monthStart = calendar.dateInterval(of: .month, for: now)?.start ?? dayStart
        func total(_ groups: [UsageGroup]) -> Int { groups.reduce(0) { $0 + $1.total(includingReasoning: true) } }
        month = total(await ConversationDatabase.shared.usageGroups(from: monthStart, to: nil))
        today = total(await ConversationDatabase.shared.usageGroups(from: dayStart, to: nil))
    }
}

/// 问候：一句按时间的话，下面一行日期。每次进首页随机挑一句，同一时段里不换；跨时段（每分钟看一次）淡淡地换成下一段的。
private struct HomeGreetingView: View {
    @Environment(\.appThemeStyle) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var seed = Int.random(in: 0..<10_000)
    @State private var shown = false

    var body: some View {
        TimelineView(.everyMinute) { context in
            let line = HomeGreeting.line(for: context.date, seed: seed)
            VStack(spacing: 8) {
                Text(line)
                    .font(.title2)
                    .foregroundStyle(theme.primaryText)
                    .multilineTextAlignment(.center)
                    .id(line)
                    .transition(.opacity)
                Text(HomeGreeting.dateLine(for: context.date))
                    .font(.footnote)
                    .foregroundStyle(theme.secondaryText)
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.5), value: line)
        }
        .padding(.horizontal, 32)
        .opacity(shown ? 1 : 0)
        .offset(y: shown || reduceMotion ? 0 : 6)
        .onAppear {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.6)) { shown = true }
        }
        .accessibilityElement(children: .combine)
    }
}

/// 首页那句话（第 64 条：10-23 用户看过我拟的句子，"可以"）。先看节日，再看周一早上、周五晚上、周末白天，最后按时段；
/// 每种几句，按 `seed` 挑一句。
enum HomeGreeting {
    static func line(for date: Date, seed: Int, calendar: Calendar = .current) -> String {
        let pool = lines(for: date, calendar: calendar)
        return pool[abs(seed) % pool.count]
    }

    static func lines(for date: Date, calendar: Calendar = .current) -> [String] {
        if let festival = festivalLines(on: date, calendar: calendar) { return festival }
        let hour = calendar.component(.hour, from: date)
        let weekday = calendar.component(.weekday, from: date)
        if weekday == 2, (5..<11).contains(hour) { return ["周一了，先列个清单？"] }
        if weekday == 6, (17..<23).contains(hour) { return ["周五晚上，放松一下？"] }
        if weekday == 1 || weekday == 7, (8..<19).contains(hour) { return ["周末好，难得歇一歇。", "周末了，想折腾点什么？"] }
        switch hour {
        case 0..<5: return ["夜深了，想聊些什么？", "这么晚还没睡？", "夜里安静，适合想事情。", "睡不着的话，陪你聊会儿。"]
        case 5..<8: return ["早上好，今天打算做什么？", "起得真早。", "新的一天，从哪儿开始？"]
        case 8..<11: return ["上午好，有什么要处理的？", "上午脑子最清楚，来点难的？", "今天的第一件事是什么？"]
        case 11..<13: return ["中午好，吃饭了吗？", "歇一会儿也行，随便聊聊。"]
        case 13..<17: return ["下午好，进展怎么样？", "下午容易犯困，来点有意思的？", "卡在哪儿了？说来听听。"]
        case 17..<19: return ["傍晚了，今天收工了吗？", "下班路上，想聊点什么？"]
        case 19..<23: return ["晚上好，今天过得怎么样？", "有什么想慢慢研究的？"]
        default: return ["快到明天了，还在忙？", "今天最后一件事，交给我吧。", "夜深了，想聊些什么？"]
        }
    }

    /// 节日当天的话：元旦、国庆按公历；春节、元宵、端午、七夕、中秋按系统自带的农历（闰月不算）。
    static func festivalLines(on date: Date, calendar: Calendar = .current) -> [String]? {
        let solar = calendar.dateComponents([.month, .day], from: date)
        switch (solar.month, solar.day) {
        case (1, 1): return ["元旦快乐。", "元旦快乐，新的一年想先做点什么？"]
        case (10, 1): return ["国庆快乐。", "国庆快乐，假期想折腾点什么？"]
        default: break
        }
        var chinese = Calendar(identifier: .chinese)
        chinese.timeZone = calendar.timeZone
        let lunar = chinese.dateComponents([.month, .day], from: date)
        guard lunar.isLeapMonth != true else { return nil }
        switch (lunar.month, lunar.day) {
        case (1, 1): return ["新年好。", "春节快乐，今年想做点什么？"]
        case (1, 15): return ["元宵节快乐。", "元宵快乐，汤圆吃了吗？"]
        case (5, 5): return ["端午安康。", "端午安康，粽子吃了吗？"]
        case (7, 7): return ["七夕快乐。"]
        case (8, 15): return ["中秋快乐。", "中秋快乐，记得看看月亮。"]
        default: return nil
        }
    }

    /// "周四 · 10 月 23 日"。
    static func dateLine(for date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.weekday, .month, .day], from: date)
        let weekdays = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
        let weekday = weekdays[((parts.weekday ?? 1) - 1 + 7) % 7]
        return "\(weekday) · \(parts.month ?? 1) 月 \(parts.day ?? 1) 日"
    }
}

struct CorruptConversationMessageCard: View {
    let records: [ConversationCorruptionRecord]
    let onDetails: () -> Void
    @Environment(\.appThemeStyle) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("本对话部分内容可能已遗失", systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.orange)

            Text(summaryText)
                .font(.caption)
                .foregroundStyle(theme.primaryText)
                .fixedSize(horizontal: false, vertical: true)

            Button("查看原因", action: onDetails)
                .font(.caption.weight(.medium))
                .foregroundStyle(Color.accentColor)
                .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: 760, alignment: .leading)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.orange.opacity(0.34), lineWidth: 0.7)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("本对话部分内容可能已遗失。\(summaryText)。查看原因")
    }

    private var summaryText: String {
        let messageCount = records.filter { $0.table == .messages }.count
        let toolCount = records.filter { $0.table == .toolInteractions }.count
        var parts: [String] = []
        if messageCount > 0 { parts.append("\(messageCount) 条消息") }
        if toolCount > 0 { parts.append("\(toolCount) 条工具记录") }
        return "\(parts.joined(separator: "、"))暂时无法读取，其他内容仍然保留。"
    }
}

struct CorruptionDetailsSheet: View {
    let records: [ConversationCorruptionRecord]
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appThemeStyle) private var theme

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(DeviceWording.local("部分内容可能因 App 保存时意外中断、手机存储异常或数据格式问题而无法读取。损坏记录已保留，不会自动删除或覆盖；其他内容仍可正常使用。"))
                        .font(.body)
                        .foregroundStyle(theme.primaryText)
                        .fixedSize(horizontal: false, vertical: true)

                    ForEach(records) { record in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.circle")
                                .foregroundStyle(Color.orange)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(recordTitle(record))
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(theme.primaryText)
                                Text(record.reason)
                                    .font(.caption)
                                    .foregroundStyle(theme.secondaryText)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(theme.controlSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
                .padding(18)
            }
            .navigationTitle("内容遗失说明")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func recordTitle(_ record: ConversationCorruptionRecord) -> String {
        switch record.table {
        case .messages:
            return "消息暂时无法读取"
        case .toolInteractions:
            return "工具记录暂时无法读取"
        }
    }
}
