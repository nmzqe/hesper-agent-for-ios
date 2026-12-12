// 2026-10-22（问题清单第 56 条）：设置里的"用量统计"页。
// 从用量账本加：按模型、对话、请求种类分；输入、输出分开，总数两样都算。
// 算上思考 / 不算思考：各家的输出一般已经含思考，不算时从输出里减掉，算上时不重复加。
// 只显示 token，不折算钱；删掉的对话用量留着。
// 2026-10-23（第 65 条）：上面一直显示概览，图在 `UsageCharts.swift`。
// 2026-10-31（第 132 条，用户："用量统计支持 1.删除 2.手动修改时间范围和时间细粒度"，看了效果图："一个用来选时间 一个用来选图的类型"）：
// 原来五块折叠改成一行选时间（快捷范围 / 自定义起止日 + 粒度，换范围顺带换粒度，参考 New API 的思路）、一行选图，一次一张，都跟着选的时间；
// 累计和点状图还是算全部。删除挪到右上角菜单（这段时间 / 某天以前，先说共几条），明细左滑删一行。记住上次的快捷范围、粒度和图。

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
    @State private var showsTimePanel = false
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
        List {
            Section {
                overview
                if let series {
                    UsageDailyGrid(series: series, shownWeeks: gridWeeks)
                }
            }

            // 第 142 条（11-01 用户："这个用量统计 不用给用户解释 比如 换时间怎么怎么着"）：三处说明小字去掉。
            Section {
                Toggle("算上思考", isOn: $includesReasoning)
            }

            Section {
                timeRow(selection.label(interval, granularity: granularity))
                if showsTimePanel {
                    timePanel(days: UsageTimeSelection.days(in: interval), granularity: granularity)
                }
            }

            Section {
                Picker("图", selection: chartBinding) {
                    ForEach(ChartKind.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                chart(period, phrase: phrase, granularity: granularity, centerTitle: centerTitle(selection.preset))
            }
        }
        .listSectionSpacing(.compact)
        .navigationTitle("用量统计")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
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
                    Image(systemName: "ellipsis.circle")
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

    @ViewBuilder
    private var overview: some View {
        if let series {
            let peak = series.peak?.total ?? 0
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("累计").font(.footnote).foregroundStyle(.secondary)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(TokenCountText.short(series.total)).font(.title2.weight(.semibold).monospacedDigit())
                        Text("token").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 0) {
                    stat(TokenCountText.short(series.todayTotal), "今天", first: true)
                    stat(TokenCountText.short(peak), "单日最高")
                    stat("\(series.longestStreak) 天", "最长连续")
                    stat("\(series.currentStreak) 天", "现在连续")
                }
            }
            .padding(.vertical, 6)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("累计 \(TokenCountText.short(series.total)) token，今天 \(TokenCountText.short(series.todayTotal))，"
                                + "单日最高 \(TokenCountText.short(peak))，最长连续 \(series.longestStreak) 天，现在连续 \(series.currentStreak) 天")
        } else {
            HStack { ProgressView(); Text("正在读取……").foregroundStyle(.secondary) }
        }
    }

    private func stat(_ value: String, _ title: String, first: Bool = false) -> some View {
        HStack(spacing: 0) {
            if !first {
                Rectangle().fill(Color.secondary.opacity(0.25)).frame(width: 0.5, height: 26).padding(.trailing, 8)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(value)
                    .font(.subheadline.weight(.medium).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(title).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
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

    private func timeRow(_ label: String) -> some View {
        Button {
            withAnimation { showsTimePanel.toggle() }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "calendar").foregroundStyle(.secondary)
                Text("时间").foregroundStyle(.primary)
                Spacer(minLength: 8)
                Text(label).foregroundStyle(.secondary).lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(showsTimePanel ? 90 : 0))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("时间：\(label)")
        .accessibilityValue(showsTimePanel ? "已展开" : "已收起")
    }

    @ViewBuilder
    private func timePanel(days: Int, granularity: UsageGranularity) -> some View {
        Picker("范围", selection: presetBinding) {
            ForEach(UsageRangePreset.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        if isCustom {
            DatePicker("开始", selection: $customStart, in: ...Date(), displayedComponents: .date)
            DatePicker("结束", selection: $customEnd, in: ...Date(), displayedComponents: .date)
        }
        Picker("粒度", selection: Binding { granularity } set: { savedGranularity = $0.rawValue }) {
            ForEach(UsageGranularity.allowed(days: days)) { Text("按" + $0.title).tag($0) }
        }
        .pickerStyle(.segmented)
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
