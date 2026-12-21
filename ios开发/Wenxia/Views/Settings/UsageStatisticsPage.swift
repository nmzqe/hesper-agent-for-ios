// 2026-10-22（问题清单第 56 条）：设置里的"用量统计"页。
// 从用量账本加：按模型、对话、请求种类分；输入、输出分开，总数两样都算。
// 算上思考 / 不算思考：各家的输出一般已经含思考，不算时从输出里减掉，算上时不重复加。
// 只显示 token，不折算钱；删掉的对话用量留着。
// 2026-10-23（第 65 条）：上面一直显示概览，图在 `UsageCharts.swift`。
// 2026-10-31（第 132 条，用户："用量统计支持 1.删除 2.手动修改时间范围和时间细粒度"，看了效果图："一个用来选时间 一个用来选图的类型"）：
// 原来五块折叠改成一行选时间（快捷范围 / 自定义起止日 + 粒度，换范围顺带换粒度，参考 New API 的思路）、一行选图，一次一张，都跟着选的时间；
// 累计和点状图还是算全部。删除挪到右上角菜单（这段时间 / 某天以前，先说共几条），明细左滑删一行。记住上次的快捷范围、粒度和图。
// 2026-11-30（第 303 条，用户照原型改："主要是侧边 设置的问题 还有统计"，"c 沿用现在html的外观"）：
// 顶上一张深色卡片（右边是 App 图标那幅画），写累计和四个数；"用量分析"里范围、统计粒度、图表三个选项横着排一行（原来"时间"一行点开再选）；
// 下面这段时间一共多少、图；最后"活跃日历"（原来的每日格子）。"算上思考"单独一行开关（卡片下面），删除记录照旧在右上"…"里。

import SwiftUI

struct UsageStatisticsPage: View {
    @ObservedObject var store: ChatStore
    /// 测试换成临时目录里的库。
    var database: ConversationDatabase = .shared

    /// 下面那张图是哪种。
    enum ChartKind: String, CaseIterable, Identifiable {
        case bar, line, hours, share, detail

        var id: Self { self }

        var title: String {
            switch self {
            case .bar: return "柱状"
            case .line: return "折线"
            case .hours: return "时段"
            case .share: return "占比"
            case .detail: return "明细"
            }
        }
    }

    /// 一次要删的：标题、共几条、哪段时间、只删哪类（nil = 这段时间全删）。
    struct Deletion {
        var title: String
        var detail: String
        var from: Date?
        var to: Date?
        var match: UsageMatch?
    }

    static let rangeKey = "usageStatisticsRange"
    static let granularityKey = "usageStatisticsGranularity"
    static let chartKey = "usageStatisticsChart"

    /// 上次的快捷范围（自定义不记，下次回到这个）、粒度、图。
    @AppStorage(UsageStatisticsPage.rangeKey) private var savedRange = UsageRangePreset.week.rawValue
    @AppStorage(UsageStatisticsPage.granularityKey) private var savedGranularity = UsageGranularity.day.rawValue
    @AppStorage(UsageStatisticsPage.chartKey) private var savedChart = ChartKind.bar.rawValue
    @State private var isCustom = false
    @State private var customStart = Calendar.current.date(byAdding: .day, value: -6, to: Calendar.current.startOfDay(for: Date())) ?? Date()
    @State private var customEnd = Calendar.current.startOfDay(for: Date())
    @State private var includesReasoning = true
    /// 全部记录按钟点加起来的格子（概览、点状图和各图都从它算），和由它算出来的全部时间的数。
    @State private var buckets: [UsageHourBucket] = []
    @State private var series: UsageSeries?
    @State private var grouping: UsageBreakdown.Grouping = .model
    /// 选的这段时间的组（占比和明细用）。
    @State private var groups: [UsageGroup] = []
    @State private var isLoading = true
    @State private var reloadToken = 0
    @State private var pendingDeletion: Deletion?
    @State private var choosingDeleteBefore = false
    /// 第 282 条（11-28 用户："用量统计也是 先展示能看见的 然后一帧一帧的快搞出来"）：数据第一次读回来以后分几帧出——
    /// 这一帧先出数字（概览），每日格子先只占着高度；下一帧格子出最近一屏那些周；再下一帧出图表；之后每帧补更早的周。
    /// 之后换时间、换图、删记录照旧一次出。`gridWeeks == .max` = 都出完了。
    @State private var gridWeeks = 0
    @State private var showsChart = false
    /// 手机上格子一屏大约 20 周，先画这么多；之后每帧多画这么多。
    static let firstGridWeeks = 22
    static let gridWeekBatch = 26
    #if DEBUG
    /// 回归用：分帧出完了几次（技术原则第 49 条）。
    @MainActor static var revealCompleted = 0
    #endif

    var body: some View {
        let selection = timeSelection
        let interval = selection.interval(earliest: buckets.first?.start)
        let granularity = resolvedGranularity(UsageTimeSelection.days(in: interval))
        let period = UsagePeriodSeries(buckets: buckets, interval: interval, granularity: granularity,
                                       includingReasoning: includesReasoning)
        let phrase = selection.phrase(interval)
        let bounds = selection.bounds(interval)
        let days = UsageTimeSelection.days(in: interval)
        List {
            Section {
                overview
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }

            // 11-30 用户（放在右上角点不动）："思考改成一个开关 单独放一航 然后删除就放在三个点里面"。
            Section {
                Toggle("算上思考", isOn: $includesReasoning)
            }

            // 第 142 条（11-01 用户："这个用量统计 不用给用户解释 比如 换时间怎么怎么着"）：说明小字不加。
            Section {
                analysisControls(days: days, granularity: granularity)
                if isCustom {
                    DatePicker("开始", selection: $customStart, in: ...Date(), displayedComponents: .date)
                    DatePicker("结束", selection: $customEnd, in: ...Date(), displayedComponents: .date)
                }
                periodHeader(selection.label(interval, granularity: granularity), total: period.total)
                chart(period, phrase: phrase, granularity: granularity, centerTitle: centerTitle(selection.preset))
            } header: {
                sectionTitle("用量分析")
            }

            Section {
                if let series {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("\(series.dayTotals.count)")
                            .font(.title2.weight(.bold).monospacedDigit())
                        Text("个活跃日")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    UsageDailyGrid(series: series, shownWeeks: gridWeeks)
                }
            } header: {
                sectionTitle("活跃日历")
            }
        }
        .listSectionSpacing(.compact)
        .navigationTitle("用量统计")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            // 右上"…"里删记录。
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button(role: .destructive) {
                        pendingDeletion = Deletion(title: selection.preset == .all ? "删除全部用量记录？" : "删除这段时间的用量记录？",
                                                   detail: "\(phrase)，共 \(period.recordCount) 条。只删统计记录，不动对话。",
                                                   from: bounds.from, to: bounds.to)
                    } label: {
                        Label(selection.preset == .all ? "删除全部记录" : "删除这段时间的记录", systemImage: "trash")
                    }
                    .disabled(period.recordCount == 0)
                    Button(role: .destructive) {
                        choosingDeleteBefore = true
                    } label: {
                        Label("删除某天以前的记录…", systemImage: "calendar.badge.minus")
                    }
                    .disabled(buckets.isEmpty)
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel("更多")
            }
        }
        .task(id: reloadToken) {
            buckets = await database.usageHourBuckets(from: nil, to: nil)
            series = UsageSeries(buckets: buckets, includingReasoning: includesReasoning)
            await revealStepByStep()
        }
        .onAppear { StallRecorder.mark("打开用量统计") }
        .task(id: "\(bounds.from?.timeIntervalSince1970 ?? 0) \(bounds.to?.timeIntervalSince1970 ?? 0) \(reloadToken)") {
            isLoading = true
            groups = await database.usageGroups(from: bounds.from, to: bounds.to)
            isLoading = false
        }
        .onChange(of: includesReasoning) {
            series = UsageSeries(buckets: buckets, includingReasoning: includesReasoning)
        }
        .onChange(of: customStart) { suggestGranularity() }
        .onChange(of: customEnd) { suggestGranularity() }
        .confirmationDialog(
            pendingDeletion?.title ?? "",
            isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
            titleVisibility: .visible,
            presenting: pendingDeletion
        ) { deletion in
            Button("删除", role: .destructive) {
                Task {
                    await database.deleteUsage(from: deletion.from, to: deletion.to, only: deletion.match)
                    reloadToken += 1
                }
            }
        } message: { deletion in
            Text(deletion.detail)
        }
        .sheet(isPresented: $choosingDeleteBefore) {
            UsageDeleteBeforeSheet(buckets: buckets) { day in
                Task {
                    await database.deleteUsage(from: nil, to: day)
                    reloadToken += 1
                }
            }
        }
    }

    /// 第 282 条：见 `gridWeeks`。中途被打断（页面关了、重新读）下次接着出，不会停在半截。
    private func revealStepByStep() async {
        guard gridWeeks != .max, let series else { return }
        if gridWeeks == 0 {
            await FrameStep.next()
            guard !Task.isCancelled else { return }
            gridWeeks = Self.firstGridWeeks
        }
        if !showsChart {
            await FrameStep.next()
            guard !Task.isCancelled else { return }
            showsChart = true
        }
        let total = series.weekStarts().count
        while gridWeeks < total {
            await FrameStep.next()
            guard !Task.isCancelled else { return }
            gridWeeks += Self.gridWeekBatch
        }
        gridWeeks = .max
        #if DEBUG
        Self.revealCompleted += 1
        #endif
    }

    // MARK: 概览

    /// 第 303 条：顶上的深色卡片（照原型，深浅色模式都是这个底）。右边铺 App 图标那幅画，左边渐渐压暗好认字。
    private static let heroBase = Color(red: 0.149, green: 0.137, blue: 0.2)
    private static let heroShade = Color(red: 0.204, green: 0.176, blue: 0.251)

    @ViewBuilder
    private var overview: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Label("累计用量", systemImage: "square.stack.3d.up")
                    .font(.subheadline.weight(.semibold))
                if let series {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(series.total.formatted(.number))
                            .font(.system(size: 38, weight: .semibold).monospacedDigit())
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                        Text("token").font(.subheadline)
                    }
                } else {
                    HStack(spacing: 8) {
                        ProgressView().tint(.white)
                        Text("正在读取……")
                    }
                    .frame(height: 46)
                }
                Text("全部模型 · 全部时间")
                    .font(.footnote)
                    .opacity(0.75)
            }
            .padding(.horizontal, 18)
            .padding(.top, 20)
            .padding(.bottom, 22)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { heroArt }

            Rectangle().fill(.white.opacity(0.12)).frame(height: 0.5)

            HStack(spacing: 0) {
                let peak = series?.peak?.total ?? 0
                stat(series.map { TokenCountText.short($0.todayTotal) } ?? "—", "今天", first: true)
                stat(series == nil ? "—" : TokenCountText.short(peak), "单日最高")
                stat(series.map { "\($0.longestStreak)" } ?? "—", "最长连续", unit: "天")
                stat(series.map { "\($0.currentStreak)" } ?? "—", "现在连续", unit: "天")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
        .foregroundStyle(.white)
        .background(Self.heroBase)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.white.opacity(0.08), lineWidth: 0.5))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(overviewAccessibilityLabel)
    }

    private var overviewAccessibilityLabel: String {
        guard let series else { return "正在读取用量" }
        let peak = series.peak?.total ?? 0
        return "累计 \(TokenCountText.short(series.total)) token，今天 \(TokenCountText.short(series.todayTotal))，"
            + "单日最高 \(TokenCountText.short(peak))，最长连续 \(series.longestStreak) 天，现在连续 \(series.currentStreak) 天"
    }

    /// 卡片上半截的底：从左到右由深变浅，右边七成铺那幅画、往左渐渐盖暗。
    private var heroArt: some View {
        GeometryReader { geometry in
            ZStack(alignment: .trailing) {
                LinearGradient(colors: [Self.heroBase, Color(red: 0.216, green: 0.188, blue: 0.267),
                                        Color(red: 0.298, green: 0.235, blue: 0.329)],
                               startPoint: .leading, endPoint: .trailing)
                Image("HesperArt")
                    .resizable()
                    .scaledToFill()
                    .frame(width: geometry.size.width * 0.73, height: geometry.size.height)
                    .clipped()
                    .overlay {
                        LinearGradient(stops: [.init(color: Self.heroShade, location: 0),
                                               .init(color: Self.heroShade.opacity(0.63), location: 0.24),
                                               .init(color: Self.heroShade.opacity(0), location: 0.61)],
                                       startPoint: .leading, endPoint: .trailing)
                    }
            }
        }
        .accessibilityHidden(true)
    }

    private func stat(_ value: String, _ title: String, unit: String = "", first: Bool = false) -> some View {
        HStack(spacing: 0) {
            if !first {
                Rectangle().fill(.white.opacity(0.15)).frame(width: 0.5, height: 30).padding(.trailing, 10)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.caption2).opacity(0.75).lineLimit(1)
                HStack(alignment: .firstTextBaseline, spacing: 1) {
                    Text(value)
                        .font(.headline.weight(.bold).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    if !unit.isEmpty {
                        Text(unit).font(.caption2).opacity(0.75)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
    }

    /// "用量分析""活跃日历"这样的段落大标题（照原型，不是系统那种小灰字）。
    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.title3.weight(.bold))
            .foregroundStyle(.primary)
            .textCase(nil)
            .padding(.leading, -4)
    }

    // MARK: 选时间

    private var savedPreset: UsageRangePreset {
        UsageRangePreset(rawValue: savedRange).flatMap { $0 == .custom ? nil : $0 } ?? .week
    }

    private var timeSelection: UsageTimeSelection {
        UsageTimeSelection(preset: isCustom ? .custom : savedPreset, customStart: customStart, customEnd: customEnd)
    }

    /// 记住的粒度这段时间能用就用，不能用就按天数配一个。
    private func resolvedGranularity(_ days: Int) -> UsageGranularity {
        let saved = UsageGranularity(rawValue: savedGranularity)
        return saved.flatMap { UsageGranularity.allowed(days: days).contains($0) ? $0 : nil } ?? .suggested(days: days)
    }

    /// 换了范围就按新范围的天数配粒度（换快捷范围时传新的，别读刚写进去的状态）。
    private func suggestGranularity(for preset: UsageRangePreset? = nil) {
        var selection = timeSelection
        selection.preset = preset ?? selection.preset
        let interval = selection.interval(earliest: buckets.first?.start)
        savedGranularity = UsageGranularity.suggested(days: UsageTimeSelection.days(in: interval)).rawValue
    }

    private var presetBinding: Binding<UsageRangePreset> {
        Binding {
            isCustom ? .custom : savedPreset
        } set: { preset in
            isCustom = preset == .custom
            if preset != .custom {
                savedRange = preset.rawValue
            }
            suggestGranularity(for: preset)
        }
    }

    /// 范围在格子里写的："今天""近 7 天""全部""自定义"。
    private func rangeTitle(_ preset: UsageRangePreset) -> String {
        switch preset {
        case .today, .all, .custom: return preset.title
        default: return "近 " + preset.title
        }
    }

    /// 第 303 条：范围、统计粒度、图表三个格子横着排一行，点了弹菜单选（原来"时间"一行点开、再加一行选图）。
    private func analysisControls(days: Int, granularity: UsageGranularity) -> some View {
        HStack(spacing: 0) {
            menuCell("范围", value: rangeTitle(isCustom ? .custom : savedPreset)) {
                Picker("范围", selection: presetBinding) {
                    ForEach(UsageRangePreset.allCases) { Text(rangeTitle($0)).tag($0) }
                }
            }
            Divider()
            menuCell("统计粒度", value: granularity.title) {
                Picker("统计粒度", selection: Binding { granularity } set: { savedGranularity = $0.rawValue }) {
                    ForEach(UsageGranularity.allowed(days: days)) { Text("按" + $0.title).tag($0) }
                }
            }
            Divider()
            menuCell("图表", value: chartKind.title) {
                Picker("图表", selection: chartBinding) {
                    ForEach(ChartKind.allCases) { Text($0.title).tag($0) }
                }
            }
        }
        .buttonStyle(.borderless)
        .listRowInsets(EdgeInsets(top: 10, leading: 6, bottom: 10, trailing: 6))
    }

    private func menuCell<Choices: View>(_ title: String, value: String, @ViewBuilder choices: () -> Choices) -> some View {
        Menu {
            choices()
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 4) {
                    Text(value)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("\(title)：\(value)")
    }

    /// 图上面：这段时间怎么分（"近 7 天 · 按天"）和一共多少。
    private func periodHeader(_ label: String, total: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .accessibilityLabel("时间：\(label)")
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(total.formatted(.number))
                    .font(.title2.weight(.bold).monospacedDigit())
                Text("token")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
        }
        .padding(.vertical, 2)
    }

    private func centerTitle(_ preset: UsageRangePreset) -> String {
        preset == .custom ? "这段时间" : preset.title
    }

    // MARK: 图

    private var chartKind: ChartKind {
        ChartKind(rawValue: savedChart) ?? .bar
    }

    private var chartBinding: Binding<ChartKind> {
        Binding { chartKind } set: { savedChart = $0.rawValue }
    }

    @ViewBuilder
    private func chart(_ period: UsagePeriodSeries, phrase: String, granularity: UsageGranularity, centerTitle: String) -> some View {
        if series == nil || !showsChart {
            ProgressView()
        } else {
            switch chartKind {
            case .bar, .line:
                let style: UsagePeriodChart.Style = chartKind == .bar ? .bar : .line
                UsagePeriodChart(series: period, style: style,
                                 summary: "\(chartKind == .bar ? "柱状图" : "折线图")：\(phrase)按\(granularity.title)，共 \(TokenCountText.short(period.total)) token")
                    // 换时间、粒度、图就清掉点选的那段。
                    .id("\(period.interval.start.timeIntervalSince1970) \(period.interval.end.timeIntervalSince1970) \(granularity.rawValue) \(chartKind.rawValue)")
            case .hours:
                UsageHourChart(series: period, phrase: phrase)
            case .share:
                UsageShareChart(groups: groups, includesReasoning: includesReasoning, centerTitle: centerTitle,
                                conversationTitle: conversationTitle)
            case .detail:
                detail(phrase: phrase)
            }
        }
    }

    // MARK: 明细

    @ViewBuilder
    private func detail(phrase: String) -> some View {
        if isLoading {
            HStack { ProgressView(); Text("正在读取……").foregroundStyle(.secondary) }
        } else {
            let total = rows(by: nil).first ?? UsageBreakdownRow(id: "total", title: "")
            LabeledContent("总数", value: formatted(total.total(includingReasoning: includesReasoning)))
            LabeledContent("输入", value: formatted(total.inputTokens))
            LabeledContent("输出", value: formatted(total.output(includingReasoning: includesReasoning)))
            LabeledContent("请求次数", value: formatted(total.requestCount))
        }

        Picker("分组", selection: $grouping) {
            ForEach(UsageBreakdown.Grouping.allCases) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        let list = rows(by: grouping)
        if !isLoading, list.isEmpty {
            Text("这段时间没有记录").foregroundStyle(.secondary)
        }
        ForEach(list) { row in
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(row.title).lineLimit(1)
                    Spacer()
                    Text(formatted(row.total(includingReasoning: includesReasoning))).monospacedDigit()
                }
                Text(detailLine(row))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            // 不用 `.destructive`：那样系统会先把这行划走，确认框里点取消它也回不来。
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button {
                    let bounds = timeSelection.bounds(timeSelection.interval(earliest: buckets.first?.start))
                    pendingDeletion = Deletion(title: "删除“\(row.title)”这段时间的记录？",
                                               detail: "\(phrase)，共 \(row.requestCount) 条。只删统计记录，不动对话。",
                                               from: bounds.from, to: bounds.to, match: row.match)
                } label: {
                    Label("删除", systemImage: "trash")
                }
                .tint(.red)
            }
        }
    }

    private func rows(by grouping: UsageBreakdown.Grouping?) -> [UsageBreakdownRow] {
        UsageBreakdown.rows(groups, by: grouping, includingReasoning: includesReasoning, conversationTitle: conversationTitle)
    }

    private func detailLine(_ row: UsageBreakdownRow) -> String {
        var parts = [
            "输入 " + formatted(row.inputTokens),
            "输出 " + formatted(row.output(includingReasoning: includesReasoning)),
            "\(row.requestCount) 次"
        ]
        if let subtitle = row.subtitle {
            parts.append(subtitle)
        }
        return parts.joined(separator: " · ")
    }

    private func formatted(_ value: Int) -> String {
        value.formatted(.number)
    }

    private func conversationTitle(_ sessionID: UUID?) -> String {
        guard let sessionID else { return "不属于对话" }
        guard let session = store.sessions.first(where: { $0.id == sessionID }) else {
            return "已删除的对话"
        }
        return store.displayTitle(for: session)
    }
}

/// "删除某天以前的记录"：选一天，写出这天以前共几条（不含这天），点删除才删（第 132 条；先数再删的做法参考 New API 删旧日志）。
struct UsageDeleteBeforeSheet: View {
    let buckets: [UsageHourBucket]
    let onDelete: (Date) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var day = Calendar.current.startOfDay(for: Date())

    /// 这天零点以前有几条。
    static func count(_ buckets: [UsageHourBucket], before day: Date) -> Int {
        buckets.reduce(0) { $1.start < day ? $0 + $1.requestCount : $0 }
    }

    var body: some View {
        let cutoff = Calendar.current.startOfDay(for: day)
        let count = Self.count(buckets, before: cutoff)
        NavigationStack {
            Form {
                Section {
                    DatePicker("这天以前", selection: $day, in: ...Date(), displayedComponents: .date)
                        .datePickerStyle(.graphical)
                } footer: {
                    Text(count == 0 ? "这天以前没有记录。" : "这天以前共 \(count) 条（不含这天）。")
                }
                Section {
                    Button("删除 \(count) 条记录", role: .destructive) {
                        onDelete(cutoff)
                        dismiss()
                    }
                    .disabled(count == 0)
                }
            }
            .navigationTitle("删除某天以前的记录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }
}
