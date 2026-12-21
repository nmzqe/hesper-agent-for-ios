// 2026-10-23（问题清单第 65 条）：用量统计页的几张图和它们用的数。
// 点状图（每天）、折线（趋势）、柱状（几点）、圆饼（花在哪里）；图用系统自带的 Swift Charts，点状图自己画格子。
// 数都从账本按本地钟点加起来的格子算（`ConversationDatabase.usageHourBuckets`），圆饼和明细用按模型 / 对话 / 种类分的组。
// 2026-10-31（第 132 条）：除了点状图和累计，图都跟着页上选的时间走：快捷范围或自定义起止日，按小时 / 天 / 周 / 月切
// （`UsageTimeSelection`、`UsageGranularity`、`UsagePeriodSeries`）；柱状和折线共用一张图（`UsagePeriodChart`）。

import Charts
import SwiftUI
import UIKit

/// 大数字的短写法：1 万以下照写，1 万以上"12.4 万"，1 亿以上"1.25 亿"（首页用量、统计页概览和图共用）。
enum TokenCountText {
    static func short(_ value: Int) -> String {
        func trimmed(_ text: String) -> String { text.hasSuffix(".0") ? String(text.dropLast(2)) : text }
        if value < 10_000 { return "\(value)" }
        if value < 100_000_000 { return trimmed(String(format: "%.1f", Double(value) / 10_000)) + " 万" }
        return String(format: "%.2f", Double(value) / 100_000_000) + " 亿"
    }
}

/// 全部时间的数：按本地的天、累计和连续天数（概览和点状图用）。账本读回来（或换"算上思考"）时建一次。
struct UsageSeries {
    struct Day: Identifiable, Equatable {
        var date: Date
        var total: Int
        var id: Date { date }
    }

    let calendar: Calendar
    /// 今天的开头。
    let today: Date
    /// 用过的天（本地每天的开头）→ 那天的总数；没用的天不在里面。
    private(set) var dayTotals: [Date: Int] = [:]
    private(set) var total = 0
    private(set) var peak: Day?
    private(set) var longestStreak = 0
    private(set) var currentStreak = 0
    /// 点状图深浅的三道线（用过的天的四分位）和最大的那天。
    private var levelLines: [Int] = []

    init(buckets: [UsageHourBucket], includingReasoning: Bool, now: Date = Date(), calendar: Calendar = .current) {
        self.calendar = calendar
        today = calendar.startOfDay(for: now)
        for bucket in buckets {
            let value = bucket.total(includingReasoning: includingReasoning)
            guard value > 0 else { continue }
            total += value
            dayTotals[calendar.startOfDay(for: bucket.start), default: 0] += value
        }
        let days = dayTotals.sorted { $0.key < $1.key }
        var run = 0
        var previous: Date?
        for (day, value) in days {
            // 一样多的取最早那天。
            if value > (peak?.total ?? 0) {
                peak = Day(date: day, total: value)
            }
            run = previous.flatMap { calendar.date(byAdding: .day, value: 1, to: $0) } == day ? run + 1 : 1
            longestStreak = max(longestStreak, run)
            previous = day
        }
        // 今天还没用就从昨天往回数。
        var cursor = dayTotals[today] == nil ? calendar.date(byAdding: .day, value: -1, to: today) : today
        while let day = cursor, dayTotals[day] != nil {
            currentStreak += 1
            cursor = calendar.date(byAdding: .day, value: -1, to: day)
        }
        let values = days.map(\.value).sorted()
        if !values.isEmpty {
            levelLines = [1, 2, 3].map { values[values.count * $0 / 4] } + [values[values.count - 1]]
        }
    }

    var todayTotal: Int { dayTotals[today] ?? 0 }

    /// 某天所在那周的周一。
    func monday(of date: Date) -> Date {
        UsageGranularity.week.start(of: date, calendar: calendar)
    }

    /// 点状图的列（每列一周，给的是周一），最后一列是这周；至少 `minimum` 列，最早用过的那周更早就从那周起。
    func weekStarts(minimum: Int = 26) -> [Date] {
        let thisWeek = monday(of: today)
        var first = calendar.date(byAdding: .day, value: -7 * (minimum - 1), to: thisWeek) ?? thisWeek
        if let earliest = dayTotals.keys.min() {
            first = min(first, monday(of: earliest))
        }
        var weeks: [Date] = []
        var cursor = first
        while cursor <= thisWeek {
            weeks.append(cursor)
            guard let next = calendar.date(byAdding: .day, value: 7, to: cursor) else { break }
            cursor = next
        }
        return weeks
    }

    /// 点状图深浅：没用是 0，用过的按所有用过的天分 1～4 档，最多的那天一定是 4。
    func level(_ value: Int) -> Int {
        guard value > 0, levelLines.count == 4 else { return 0 }
        if value >= levelLines[3] { return 4 }
        return min(4, 1 + levelLines.prefix(3).filter { value > $0 }.count)
    }

    /// "10 月 19 日 周一"，不是今年的前面加年份。
    func dayText(_ date: Date) -> String {
        UsageDateText.day(date, calendar: calendar, now: today)
    }
}

/// 用量统计里写日子的几种说法，不是今年的前面加年份。
enum UsageDateText {
    /// "10 月 19 日 周一"；`weekday: false` 不写星期。
    static func day(_ date: Date, calendar: Calendar, now: Date, weekday: Bool = true) -> String {
        let parts = calendar.dateComponents([.year, .month, .day, .weekday], from: date)
        let year = parts.year == calendar.component(.year, from: now) ? "" : "\(parts.year ?? 0) 年 "
        let week = weekday ? " 周" + ["日", "一", "二", "三", "四", "五", "六"][((parts.weekday ?? 1) - 1) % 7] : ""
        return "\(year)\(parts.month ?? 0) 月 \(parts.day ?? 0) 日\(week)"
    }

    /// "10/31"，不是今年的写"2025/12/1"。
    static func short(_ date: Date, calendar: Calendar, now: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        let year = parts.year == calendar.component(.year, from: now) ? "" : "\(parts.year ?? 0)/"
        return "\(year)\(parts.month ?? 0)/\(parts.day ?? 0)"
    }
}

// MARK: - 时间范围和粒度（第 132 条）

/// 统计页选的时间：几个快捷范围，或者自己选起止日。
enum UsageRangePreset: String, CaseIterable, Identifiable {
    case today, week, month, quarter, all, custom

    var id: Self { self }

    var title: String {
        switch self {
        case .today: return "今天"
        case .week: return "7 天"
        case .month: return "30 天"
        case .quarter: return "90 天"
        case .all: return "全部"
        case .custom: return "自定义"
        }
    }

    /// 快捷范围往回数几天（含今天）；全部、自定义另算。
    var days: Int? {
        switch self {
        case .today: return 1
        case .week: return 7
        case .month: return 30
        case .quarter: return 90
        case .all, .custom: return nil
        }
    }
}

/// 柱状 / 折线的一根（一个点）管多长。
enum UsageGranularity: String, CaseIterable, Identifiable {
    case hour, day, week, month

    var id: Self { self }

    var title: String {
        switch self {
        case .hour: return "小时"
        case .day: return "天"
        case .week: return "周"
        case .month: return "月"
        }
    }

    var component: Calendar.Component {
        switch self {
        case .hour: return .hour
        case .day: return .day
        case .week: return .weekOfYear
        case .month: return .month
        }
    }

    /// 这个时刻所在那一段的开头（周从周一算）。
    func start(of date: Date, calendar: Calendar) -> Date {
        switch self {
        case .hour:
            return calendar.dateInterval(of: .hour, for: date)?.start ?? date
        case .day:
            return calendar.startOfDay(for: date)
        case .week:
            let day = calendar.startOfDay(for: date)
            let sinceMonday = (calendar.component(.weekday, from: day) + 5) % 7
            return calendar.date(byAdding: .day, value: -sinceMonday, to: day) ?? day
        case .month:
            return calendar.dateInterval(of: .month, for: date)?.start ?? calendar.startOfDay(for: date)
        }
    }

    /// 这么多天能选哪几种：超过 7 天不按小时（柱子太多），不到 2 天不按天，不到 14 天不按周，不到 60 天不按月。
    static func allowed(days: Int) -> [UsageGranularity] {
        allCases.filter {
            switch $0 {
            case .hour: return days <= 7
            case .day: return days >= 2
            case .week: return days >= 14
            case .month: return days >= 60
            }
        }
    }

    /// 换范围时自动配的（参考 New API 的思路，没用它的代码）：1 天按小时，一个月以内按天，半年以内按周，再长按月。
    static func suggested(days: Int) -> UsageGranularity {
        days <= 1 ? .hour : days <= 31 ? .day : days <= 180 ? .week : .month
    }
}

/// 页上选好的时间。算出来的一段从某天零点（含）到某天零点（不含）。
struct UsageTimeSelection: Equatable {
    var preset: UsageRangePreset
    /// 自定义的起止日（只看哪天，先后反了也行）。
    var customStart: Date
    var customEnd: Date

    /// `earliest`：账本里最早那条（"全部"从那天算）。
    func interval(now: Date = Date(), earliest: Date?, calendar: Calendar = .current) -> DateInterval {
        let today = calendar.startOfDay(for: now)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) ?? now
        let start: Date
        var end = tomorrow
        switch preset {
        case .all:
            start = min(today, earliest.map(calendar.startOfDay(for:)) ?? today)
        case .custom:
            start = calendar.startOfDay(for: min(customStart, customEnd))
            let last = calendar.startOfDay(for: max(customStart, customEnd))
            end = calendar.date(byAdding: .day, value: 1, to: last) ?? last
        default:
            start = calendar.date(byAdding: .day, value: 1 - (preset.days ?? 1), to: today) ?? today
        }
        return DateInterval(start: start, end: max(end, start))
    }

    /// 查库、删除用的边界：快捷范围到现在为止（"全部"从头），自定义按起止日。
    func bounds(_ interval: DateInterval) -> (from: Date?, to: Date?) {
        switch preset {
        case .all: return (nil, nil)
        case .custom: return (interval.start, interval.end)
        default: return (interval.start, nil)
        }
    }

    static func days(in interval: DateInterval, calendar: Calendar = .current) -> Int {
        max(1, calendar.dateComponents([.day], from: interval.start, to: interval.end).day ?? 1)
    }

    /// 时间那行写的："近 7 天 · 按天"、"10/18–10/20 · 按天"。
    func label(_ interval: DateInterval, granularity: UsageGranularity, now: Date = Date(), calendar: Calendar = .current) -> String {
        let range: String
        switch preset {
        case .today, .all:
            range = preset.title
        case .custom:
            let last = calendar.date(byAdding: .day, value: -1, to: interval.end) ?? interval.start
            let first = UsageDateText.short(interval.start, calendar: calendar, now: now)
            range = last <= interval.start ? first : first + "–" + UsageDateText.short(last, calendar: calendar, now: now)
        default:
            range = "近 " + preset.title
        }
        return range + " · 按" + granularity.title
    }

    /// 句子里说的："近 7 天"、"今天"、"全部时间"、"10 月 18 日到 10 月 20 日"。
    func phrase(_ interval: DateInterval, now: Date = Date(), calendar: Calendar = .current) -> String {
        switch preset {
        case .today:
            return "今天"
        case .all:
            return "全部时间"
        case .custom:
            let last = calendar.date(byAdding: .day, value: -1, to: interval.end) ?? interval.start
            let first = UsageDateText.day(interval.start, calendar: calendar, now: now, weekday: false)
            return last <= interval.start ? first : first + "到 " + UsageDateText.day(last, calendar: calendar, now: now, weekday: false)
        default:
            return "近 " + preset.title
        }
    }
}

/// 选的这段时间按粒度切开的数：柱状 / 折线每段一个点（没用的段是 0，还没到的段不画），时段图每个钟点加起来。
struct UsagePeriodSeries {
    struct Point: Identifiable, Equatable {
        var start: Date
        var total: Int
        /// 第 303 条：柱子分输入、输出两截（照原型）；输出 = 总数 − 输入。
        var input = 0
        var id: Date { start }
        var output: Int { max(0, total - input) }
    }

    let interval: DateInterval
    let granularity: UsageGranularity
    let calendar: Calendar
    let now: Date
    private(set) var points: [Point] = []
    /// 这段时间每个钟点加起来，0～23 点。
    private(set) var hourTotals = Array(repeating: 0, count: 24)
    private(set) var total = 0
    /// 这段时间账本里有几条（删之前告诉用户）。
    private(set) var recordCount = 0

    init(buckets: [UsageHourBucket], interval: DateInterval, granularity: UsageGranularity, includingReasoning: Bool,
         now: Date = Date(), calendar: Calendar = .current) {
        self.interval = interval
        self.granularity = granularity
        self.calendar = calendar
        self.now = now
        var totals: [Date: Int] = [:]
        var inputs: [Date: Int] = [:]
        for bucket in buckets where bucket.start >= interval.start && bucket.start < interval.end {
            let value = bucket.total(includingReasoning: includingReasoning)
            let slot = granularity.start(of: bucket.start, calendar: calendar)
            recordCount += bucket.requestCount
            total += value
            totals[slot, default: 0] += value
            inputs[slot, default: 0] += bucket.inputTokens
            hourTotals[calendar.component(.hour, from: bucket.start)] += value
        }
        let stop = min(interval.end, now)
        var cursor = granularity.start(of: interval.start, calendar: calendar)
        while cursor < stop {
            points.append(Point(start: cursor, total: totals[cursor] ?? 0, input: inputs[cursor] ?? 0))
            guard let next = calendar.date(byAdding: granularity.component, value: 1, to: cursor), next > cursor else { break }
            cursor = next
        }
    }

    /// 用得最多的钟点（都没用就没有）。
    var peakHour: Int? {
        guard let most = hourTotals.max(), most > 0 else { return nil }
        return hourTotals.firstIndex(of: most)
    }

    /// 这一段的下一段开头。
    func end(of start: Date) -> Date {
        calendar.date(byAdding: granularity.component, value: 1, to: start) ?? start
    }

    /// 点到的那一段怎么说："10 月 19 日 21 点"、"10 月 19 日 周一"、"10 月 13 日起一周"、"10 月"。
    func periodText(_ start: Date) -> String {
        switch granularity {
        case .hour:
            return UsageDateText.day(start, calendar: calendar, now: now, weekday: false) + " \(calendar.component(.hour, from: start)) 点"
        case .day:
            return UsageDateText.day(start, calendar: calendar, now: now)
        case .week:
            return UsageDateText.day(start, calendar: calendar, now: now, weekday: false) + "起一周"
        case .month:
            let parts = calendar.dateComponents([.year, .month], from: start)
            let year = parts.year == calendar.component(.year, from: now) ? "" : "\(parts.year ?? 0) 年 "
            return "\(year)\(parts.month ?? 0) 月"
        }
    }

    /// 横轴上的字：只看一天的按小时写"9 点"，其余写"10/19"，按月写"10月"。
    func axisText(_ date: Date) -> String {
        let parts = calendar.dateComponents([.month, .day, .hour], from: date)
        switch granularity {
        case .hour where UsageTimeSelection.days(in: interval, calendar: calendar) <= 1:
            return "\(parts.hour ?? 0) 点"
        case .month:
            return "\(parts.month ?? 0)月"
        default:
            return "\(parts.month ?? 0)/\(parts.day ?? 0)"
        }
    }
}

/// 账本的组按模型 / 对话 / 种类再合一次（统计页的明细和圆饼共用）。
struct UsageBreakdownRow: UsageTokenCounts, Identifiable, Equatable {
    var id: String
    var title: String
    var subtitle: String?
    /// 这一行是账本里哪些记录（左滑删除用；合成一行的总数没有）。
    var match: UsageMatch?
    var requestCount = 0
    var inputTokens = 0
    var outputTokens = 0
    var reasoningTokens = 0
}

enum UsageBreakdown {
    enum Grouping: String, CaseIterable, Identifiable {
        case model = "按模型"
        case conversation = "按对话"
        case kind = "按种类"

        var id: Self { self }
    }

    /// 圆饼的一块。
    struct Slice: Identifiable, Equatable {
        var id: String
        var title: String
        var total: Int
    }

    /// 按选的方式合（nil = 全部合成一行），按总数从大到小。
    static func rows(
        _ groups: [UsageGroup],
        by grouping: Grouping?,
        includingReasoning: Bool,
        conversationTitle: (UUID?) -> String
    ) -> [UsageBreakdownRow] {
        var rows: [String: UsageBreakdownRow] = [:]
        for group in groups {
            let id: String
            let title: String
            var subtitle: String?
            var match: UsageMatch?
            switch grouping {
            case nil:
                id = "total"
                title = ""
            case .model?:
                id = group.providerName + "\n" + group.model
                title = group.model.isEmpty ? "（没写模型）" : group.model
                subtitle = group.providerName.isEmpty ? nil : group.providerName
                match = .model(provider: group.providerName, model: group.model)
            case .conversation?:
                id = group.sessionID?.uuidString ?? "none"
                title = conversationTitle(group.sessionID)
                match = .session(group.sessionID)
            case .kind?:
                id = group.kind.rawValue
                title = group.kind.title
                match = .kind(group.kind)
            }
            var row = rows[id] ?? UsageBreakdownRow(id: id, title: title, subtitle: subtitle, match: match)
            row.requestCount += group.requestCount
            row.inputTokens += group.inputTokens
            row.outputTokens += group.outputTokens
            row.reasoningTokens += group.reasoningTokens
            rows[id] = row
        }
        return rows.values.sorted {
            $0.total(includingReasoning: includingReasoning) > $1.total(includingReasoning: includingReasoning)
        }
    }

    /// 圆饼：最多 `limit` 块，多了就留前 `limit - 1` 个，剩下的并成"其他 N 个"。
    static func slices(_ rows: [UsageBreakdownRow], includingReasoning: Bool, limit: Int = 5) -> [Slice] {
        let all = rows
            .map { Slice(id: $0.id, title: $0.title, total: $0.total(includingReasoning: includingReasoning)) }
            .filter { $0.total > 0 }
            .sorted { $0.total > $1.total }
        guard all.count > limit else { return all }
        let rest = all.dropFirst(limit - 1)
        return Array(all.prefix(limit - 1))
            + [Slice(id: "rest", title: "其他 \(rest.count) 个", total: rest.reduce(0) { $0 + $1.total })]
    }

    /// 圆饼的颜色：第一块用强调色，后面几块是几种不抢眼的颜色（浅色、深色各一套）。
    static func color(_ index: Int, accent: Color) -> Color {
        let others: [UIColor] = [.pair(0x4F7A74, 0x6FA39B), .pair(0x5C6B8A, 0x8494B5), .pair(0x8A7A3D, 0xB0A061), .pair(0xA8A196, 0x857F75)]
        return index == 0 ? accent : Color(others[min(index - 1, others.count - 1)])
    }
}

// MARK: - 点状图

/// 每天用量：一列一周（周一在上），越深用得越多；一打开靠右（这周），往左滑看更早。点一格，下面写那天多少。
struct UsageDailyGrid: View {
    let series: UsageSeries
    /// 第 282 条：只画最近这么多周（用量统计页分帧补画，从右边最近的往左补）；默认全画。
    var shownWeeks: Int = .max
    @Environment(\.appThemeStyle) private var theme
    @State private var selected: Date?

    private let cell: CGFloat = 12
    private let gap: CGFloat = 3

    var body: some View {
        let weeks = series.weekStarts()
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 6) {
                VStack(alignment: .leading, spacing: gap) {
                    ForEach(0..<7, id: \.self) { row in
                        Text(["一", "", "三", "", "五", "", "日"][row])
                            .font(.system(size: 9))
                            .foregroundStyle(theme.secondaryText)
                            .frame(height: cell)
                    }
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: gap) {
                        ForEach(weeks.indices.suffix(min(shownWeeks, weeks.count)), id: \.self) { index in
                            column(weeks[index], label: monthLabel(weeks, index))
                        }
                    }
                    // 第 282 条：格子还没画时也撑住一列的高（7 格 + 下面月份那一行），补上格子时下面的不跳。
                    .frame(minHeight: 7 * cell + 7 * gap + 12, alignment: .top)
                    .padding(.trailing, 14)
                }
                .defaultScrollAnchor(.trailing)
            }
            HStack(spacing: 4) {
                if let selected {
                    Text(series.dayText(selected) + " · " + TokenCountText.short(series.dayTotals[selected] ?? 0))
                        .foregroundStyle(theme.primaryText)
                } else {
                    Text("往左滑看更早").foregroundStyle(theme.secondaryText)
                }
                Spacer(minLength: 8)
                Text("少").foregroundStyle(theme.secondaryText)
                ForEach(0..<5, id: \.self) { level in
                    RoundedRectangle(cornerRadius: 2.5).fill(color(level)).frame(width: 10, height: 10)
                }
                Text("多").foregroundStyle(theme.secondaryText)
            }
            .font(.caption2)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilitySummary(weeks: weeks))
    }

    private func column(_ monday: Date, label: String?) -> some View {
        VStack(alignment: .leading, spacing: gap) {
            ForEach(0..<7, id: \.self) { offset in
                let day = series.calendar.date(byAdding: .day, value: offset, to: monday) ?? monday
                if day > series.today {
                    Color.clear.frame(width: cell, height: cell)
                } else {
                    RoundedRectangle(cornerRadius: 2.5)
                        .fill(color(series.level(series.dayTotals[day] ?? 0)))
                        .overlay {
                            if selected == day {
                                RoundedRectangle(cornerRadius: 2.5).strokeBorder(theme.primaryText, lineWidth: 1.2)
                            }
                        }
                        .frame(width: cell, height: cell)
                        .contentShape(Rectangle())
                        .onTapGesture { selected = selected == day ? nil : day }
                }
            }
            Text(label ?? "")
                .font(.system(size: 9))
                .foregroundStyle(theme.secondaryText)
                .fixedSize()
                .frame(width: cell, height: 12, alignment: .leading)
        }
    }

    /// 这一列的周日和上一列的周日不在一个月，就在下面标这个月（第一列不标，免得和第二列挤在一起）。
    private func monthLabel(_ weeks: [Date], _ index: Int) -> String? {
        guard index > 0 else { return nil }
        func sundayMonth(_ monday: Date) -> Int {
            series.calendar.component(.month, from: series.calendar.date(byAdding: .day, value: 6, to: monday) ?? monday)
        }
        let month = sundayMonth(weeks[index])
        return month == sundayMonth(weeks[index - 1]) ? nil : "\(month)月"
    }

    private func color(_ level: Int) -> Color {
        level == 0 ? theme.primaryText.opacity(0.07) : theme.accent.opacity([0.3, 0.5, 0.75, 1][min(level, 4) - 1])
    }

    private func accessibilitySummary(weeks: [Date]) -> String {
        let start = weeks.first ?? series.today
        let used = series.dayTotals.keys.filter { $0 >= start }.count
        var text = "每天用量：近 \(weeks.count) 周用过 \(used) 天"
        if let peak = series.peak {
            text += "，最多的一天是\(series.dayText(peak.date))，\(TokenCountText.short(peak.total))"
        }
        return text
    }
}

// MARK: - 柱状 / 折线

/// 选的这段时间每段一个（第 132 条：代替原来只按天、自带 7 / 30 / 90 天的"变化趋势"）。点一下看那段（再点收起）。
/// 只有轻点：第 309 条（12-02）原来还挂着"先按住再拖"看一路的数，手指放在图上页面就上下滑不动（模拟器上复现过），
/// 用户定"想细看点一下就行 不用长按也不用滑动"，去掉。也不用系统的 `chartXSelection`（拖着选，推测同样会和上下滑抢）。
/// 离手指最近的那段就是选中的（柱子量中间，折线量开头）。
struct UsagePeriodChart: View {
    enum Style { case bar, line }

    let series: UsagePeriodSeries
    let style: Style
    /// 读屏念的一句（"柱状图：近 7 天按天，共 12 万 token"）。
    let summary: String
    @Environment(\.appThemeStyle) private var theme
    @State private var selection: Date?

    var body: some View {
        let points = series.points
        let selected = points.first { $0.start == selection }
        VStack(alignment: .leading, spacing: 10) {
            // 第 303 条：一共多少挪到图上面（页里写），这里柱状图只写两截各是什么颜色。
            if style == .bar {
                HStack(spacing: 12) {
                    Spacer(minLength: 0)
                    legend("输入", color: theme.accent)
                    legend("输出", color: theme.accent.opacity(Self.outputOpacity))
                }
                .font(.caption)
                .foregroundStyle(theme.secondaryText)
            }
            Chart {
                ForEach(points) { point in
                    if style == .bar {
                        let dimmed = selection != nil && selection != point.start
                        BarMark(x: .value("时间", point.start, unit: series.granularity.component), y: .value("token", point.input))
                            .foregroundStyle(theme.accent.opacity(dimmed ? 0.35 : 1))
                        BarMark(x: .value("时间", point.start, unit: series.granularity.component), y: .value("token", point.output))
                            .foregroundStyle(theme.accent.opacity(Self.outputOpacity * (dimmed ? 0.35 : 1)))
                    } else {
                        LineMark(x: .value("时间", point.start), y: .value("token", point.total))
                            .interpolationMethod(.monotone)
                            .foregroundStyle(theme.accent)
                        if points.count <= 14 {
                            PointMark(x: .value("时间", point.start), y: .value("token", point.total))
                                .foregroundStyle(theme.accent)
                                .symbolSize(18)
                        }
                    }
                }
                if let selected {
                    RuleMark(x: .value("时间", anchor(selected.start)))
                        .foregroundStyle(theme.secondaryText.opacity(0.45))
                        .lineStyle(StrokeStyle(lineWidth: 1))
                        .annotation(position: .top, spacing: 4, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                            Text(series.periodText(selected.start) + "  " + TokenCountText.short(selected.total))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(theme.primaryText)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(theme.elevatedSurface, in: RoundedRectangle(cornerRadius: 5))
                                .overlay(RoundedRectangle(cornerRadius: 5).stroke(theme.border, lineWidth: 0.5))
                        }
                    if style == .line {
                        PointMark(x: .value("时间", selected.start), y: .value("token", selected.total))
                            .foregroundStyle(theme.accent)
                            .symbolSize(40)
                    }
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    Rectangle()
                        .fill(.clear)
                        .contentShape(Rectangle())
                        .onTapGesture { location in
                            let start = nearest(to: location, in: points, proxy: proxy, geometry: geometry)
                            selection = start == selection ? nil : start
                        }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let number = value.as(Int.self) { Text(TokenCountText.short(number)) }
                    }
                }
            }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) { value in
                    AxisValueLabel {
                        if let date = value.as(Date.self) { Text(series.axisText(date)) }
                    }
                }
            }
            .frame(height: 170)
            .padding(.top, 14)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(summary)
    }

    /// 输出那一截：主题色淡一些（原型是另一种暖色，主题色是橙的时候两截分不出来）。
    static let outputOpacity = 0.4

    private func legend(_ title: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(title)
        }
    }

    /// 柱子量中间，折线量开头。
    private func anchor(_ start: Date) -> Date {
        style == .bar ? start.addingTimeInterval(series.end(of: start).timeIntervalSince(start) / 2) : start
    }

    private func nearest(to location: CGPoint, in points: [UsagePeriodSeries.Point], proxy: ChartProxy, geometry: GeometryProxy) -> Date? {
        guard let plot = proxy.plotFrame,
              let touched: Date = proxy.value(atX: location.x - geometry[plot].origin.x) else { return nil }
        return points.min { abs(anchor($0.start).timeIntervalSince(touched)) < abs(anchor($1.start).timeIntervalSince(touched)) }?.start
    }
}

// MARK: - 时段

/// 几点用得多：选的这段时间每个钟点加起来，最多的那根用强调色。
struct UsageHourChart: View {
    let series: UsagePeriodSeries
    /// 下面那行字开头说的时间（"近 7 天"）。
    let phrase: String
    @Environment(\.appThemeStyle) private var theme

    var body: some View {
        let hours = series.hourTotals
        let peak = series.peakHour
        VStack(alignment: .leading, spacing: 10) {
            Chart(0..<24, id: \.self) { hour in
                BarMark(x: .value("钟点", String(hour)), y: .value("token", hours[hour]))
                    .foregroundStyle(hour == peak ? theme.accent : theme.accent.opacity(0.4))
                    .cornerRadius(2)
            }
            // 只标 0 / 6 / 12 / 18 点（`AxisMarks(values:)` 在分类轴上照样每根都标，挤成一片）。
            .chartXAxis {
                AxisMarks { value in
                    if let hour = value.as(String.self), ["0", "6", "12", "18"].contains(hour) {
                        AxisValueLabel { Text("\(hour) 点") }
                    }
                }
            }
            .chartYAxis(.hidden)
            .frame(height: 110)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("时段图：\(phrase)按钟点，共 \(TokenCountText.short(series.total)) token")
            // 第 142 条：不再写"几点用得最多"，只在整段都没用时说一句。
            if peak == nil {
                Text("\(phrase)没有记录")
                    .font(.footnote)
                    .foregroundStyle(theme.secondaryText)
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - 圆饼

/// 花在哪里：选的这段时间按模型 / 对话 / 种类分，中间写总数，下面列每块的百分比和数。
struct UsageShareChart: View {
    let groups: [UsageGroup]
    let includesReasoning: Bool
    /// 圆圈中间总数上面那行（"7 天"、"今天"、"这段时间"）。
    let centerTitle: String
    let conversationTitle: (UUID?) -> String
    @Environment(\.appThemeStyle) private var theme
    @State private var grouping: UsageBreakdown.Grouping = .model

    var body: some View {
        let rows = UsageBreakdown.rows(groups, by: grouping, includingReasoning: includesReasoning,
                                       conversationTitle: conversationTitle)
        let slices = UsageBreakdown.slices(rows, includingReasoning: includesReasoning)
        let total = slices.reduce(0) { $0 + $1.total }
        VStack(spacing: 14) {
            Picker("分组", selection: $grouping) {
                ForEach(UsageBreakdown.Grouping.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            if total == 0 {
                Text("这段时间没有记录")
                    .foregroundStyle(theme.secondaryText)
                    .frame(maxWidth: .infinity, minHeight: 60)
            } else {
                Chart(Array(slices.enumerated()), id: \.element.id) { index, slice in
                    SectorMark(angle: .value("token", slice.total), innerRadius: .ratio(0.62), angularInset: 1.2)
                        .foregroundStyle(UsageBreakdown.color(index, accent: theme.accent))
                }
                .chartLegend(.hidden)
                .chartBackground { proxy in
                    GeometryReader { geometry in
                        if let plot = proxy.plotFrame {
                            let frame = geometry[plot]
                            VStack(spacing: 2) {
                                Text(centerTitle).font(.caption).foregroundStyle(theme.secondaryText)
                                Text(TokenCountText.short(total)).font(.headline.monospacedDigit()).foregroundStyle(theme.primaryText)
                            }
                            .position(x: frame.midX, y: frame.midY)
                        }
                    }
                }
                .frame(height: 180)
                .accessibilityHidden(true)
                VStack(spacing: 0) {
                    ForEach(Array(slices.enumerated()), id: \.element.id) { index, slice in
                        if index > 0 { Divider().padding(.leading, 18) }
                        legendRow(slice, index: index, total: total)
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func legendRow(_ slice: UsageBreakdown.Slice, index: Int, total: Int) -> some View {
        let percent = Double(slice.total) / Double(max(total, 1)) * 100
        let percentText = percent > 0 && percent < 0.5 ? "<1%" : "\(Int(percent.rounded()))%"
        return HStack(spacing: 10) {
            Circle().fill(UsageBreakdown.color(index, accent: theme.accent)).frame(width: 8, height: 8)
            Text(slice.title).lineLimit(1).foregroundStyle(theme.primaryText)
            Spacer(minLength: 8)
            Text(percentText).monospacedDigit().foregroundStyle(theme.secondaryText)
            Text(TokenCountText.short(slice.total)).monospacedDigit().foregroundStyle(theme.primaryText)
                .frame(minWidth: 64, alignment: .trailing)
        }
        .font(.subheadline)
        .padding(.vertical, 7)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(slice.title)：\(percentText)，\(TokenCountText.short(slice.total))")
    }
}
