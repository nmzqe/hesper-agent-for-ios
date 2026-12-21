import SwiftUI

/// 第 329 条（2.0 子代理）：聊天里派子代理那一行。样子照"上下文已压缩"那一行（两边细线从中间伸出、字淡入、干活时呼吸）：
/// "3 个子代理干活中 · 完成 1/3"，全部结束变成勾和"3 个子代理已完成"。默认收着，点一下展开，只列名字和状态图标；
/// 点名字从右边推进那个子代理的页面（12-13 用户："点击去就从右往左进入 全覆盖就行"）。
struct SubagentRunRow: View {
    let segment: AssistantProcessSegment
    @ObservedObject private var hub = SubagentHub.shared
    @Environment(\.appThemeStyle) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isExpanded = false
    @State private var isShown: Bool

    init(segment: AssistantProcessSegment) {
        self.segment = segment
        // 刚冒出来（1 秒内）的播一次出场；翻回旧消息、重开对话直接显示（初值在 init 里定，技术原则第 18 条）。
        let fresh = Date().timeIntervalSince(segment.createdAt) < 1
        _isShown = State(initialValue: !fresh || UIAccessibility.isReduceMotionEnabled)
    }

    private var items: [SubagentHub.Item] {
        segment.toolCallID.map { hub.items(forCall: $0) } ?? []
    }

    private var isRunning: Bool {
        segment.status == .running || items.contains { !$0.status.isFinished }
    }

    private var title: String {
        let all = items
        guard !all.isEmpty else { return segment.text }
        let finished = all.filter { $0.status.isFinished }.count
        if isRunning {
            return "\(all.count) 个子代理干活中 · 完成 \(finished)/\(all.count)"
        }
        let done = all.filter { $0.status == .done }.count
        return done == all.count ? "\(all.count) 个子代理已完成" : "\(all.count) 个子代理已结束 · 完成 \(done)/\(all.count)"
    }

    var body: some View {
        VStack(spacing: 4) {
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 10) {
                    line(growingFrom: .trailing)
                    HStack(spacing: ActivityRowMetrics.spacing) {
                        ActivityStatusIcon(isRunning: isRunning,
                                           hadTrouble: !isRunning && items.contains { $0.status != .done },
                                           label: title)
                        ZStack {
                            Text(title)
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(theme.primaryText)
                                .id(title)
                                .transition(.opacity)
                        }
                        .breathing(isRunning)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(theme.secondaryText)
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    }
                    .fixedSize()
                    .opacity(isShown ? 1 : 0)
                    line(growingFrom: .leading)
                }
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: title)
            .accessibilityLabel(title)
            .accessibilityHint(isExpanded ? "收起子代理列表" : "展开子代理列表")

            if isExpanded {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(items) { item in
                        SubagentListRow(item: item)
                    }
                }
                .padding(.horizontal, 24)
                .transition(.opacity)
            }
        }
        .onAppear {
            guard !isShown else { return }
            withAnimation(.easeOut(duration: 0.3)) { isShown = true }
        }
    }

    /// 细线从靠字的那头往外伸（和压缩那一行一样）。
    private func line(growingFrom anchor: UnitPoint) -> some View {
        Rectangle()
            .fill(theme.border)
            .frame(height: 1)
            .scaleEffect(x: isShown ? 1 : 0, y: 1, anchor: anchor)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: isShown)
    }
}

/// 展开后的一行：名字 + 状态图标（12-13 用户："展开后 不用显示别的信息"），点了进它的页面。
struct SubagentListRow: View {
    let item: SubagentHub.Item
    @Environment(\.appThemeStyle) private var theme

    var body: some View {
        Button {
            SubagentHub.shared.open(item.id)
        } label: {
            HStack(spacing: 8) {
                SubagentStatusGlyph(status: item.status, closed: item.closed)
                Text(item.title)
                    .font(.footnote)
                    .foregroundStyle(item.closed ? theme.secondaryText : theme.primaryText)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(theme.secondaryText)
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(item.title)，\(item.closed && item.status.isFinished ? "已关闭" : item.status.title)")
    }
}

/// 子代理状态的小图标：干活中转圈，排队灰圈，完成勾，出错、停了叹号；关掉的变灰。
struct SubagentStatusGlyph: View {
    let status: SubagentStatus
    var closed = false
    @Environment(\.appThemeStyle) private var theme

    var body: some View {
        Group {
            switch status {
            case .running:
                DotMatrixSpinner(color: theme.primaryText, label: nil)
            case .queued:
                Image(systemName: "circle.dotted")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(theme.secondaryText)
            case .done:
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(closed ? theme.secondaryText : theme.primaryText)
            case .failed, .stopped:
                Image(systemName: "exclamationmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(theme.secondaryText)
            }
        }
        .frame(width: ActivityRowMetrics.iconWidth, height: 14)
    }
}

/// 第 337 条（12-14 用户："这个最终汇报应该出现在主代理的轻量和全量上下文里 但是不用给用户显示"；问要不要一行小字提示，
/// 用户："可以"）：App 自动交给主 AI 的子代理汇报，聊天里只显示这一行，汇报原文不显示。
struct SubagentReportLine: View {
    let note: SubagentReportNote
    @Environment(\.appThemeStyle) private var theme

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "person.2")
                .font(.system(size: 11, weight: .regular))
            Text(note.lineText)
                .font(.footnote)
                .lineLimit(2)
                .multilineTextAlignment(.center)
        }
        .foregroundStyle(theme.secondaryText)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(note.lineText)
    }
}

/// 主对话右上角：这个对话派过子代理才有。点开像上下文用量那样弹一个栏目，分"干活中 / 开着 / 已关闭"列出来，点进去看它的对话。
/// 子代理页上不放（12-13 用户："只在主代理对话页面"）。
struct SubagentListButton: View {
    let parentID: UUID
    @ObservedObject private var hub = SubagentHub.shared
    @Environment(\.appThemeStyle) private var theme
    @State private var showingList = false

    private var items: [SubagentHub.Item] { hub.items(forParent: parentID) }

    var body: some View {
        if !items.isEmpty {
            let running = items.filter { !$0.status.isFinished }.count
            Button {
                showingList = true
            } label: {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: "person.2")
                        .font(.system(size: 16, weight: .regular))
                        .foregroundStyle(theme.primaryText)
                        .frame(width: 40, height: 48)
                    if running > 0 {
                        Text("\(running)")
                            .font(.caption2.monospacedDigit().weight(.semibold))
                            .foregroundStyle(theme.surface)
                            .padding(.horizontal, 4)
                            .frame(minWidth: 15, minHeight: 15)
                            .background(theme.primaryText, in: Capsule())
                            .offset(x: -2, y: 8)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("子代理")
            .accessibilityValue(running > 0 ? "\(running) 个在干活" : "\(items.count) 个")
            .popover(isPresented: $showingList) {
                list
                    .presentationCompactAdaptation(.popover)
            }
        }
    }

    private var list: some View {
        let running = items.filter { !$0.status.isFinished }
        let open = items.filter { $0.status.isFinished && !$0.closed }
        let closed = items.filter { $0.status.isFinished && $0.closed }
        return ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("子代理")
                        .font(.headline)
                    Spacer(minLength: 12)
                    // 第 337 条（12-14 用户："在右上角也可以有一个一键停下所有子代理"）：停止键只停主 AI，子代理在这里停。
                    if !running.isEmpty {
                        Button("全部停下") {
                            hub.stopAll(parentID: parentID)
                        }
                        .font(.subheadline)
                        .foregroundStyle(theme.primaryText)
                    }
                }
                section("干活中", running)
                section("开着", open)
                section("已关闭", closed)
            }
            .padding(16)
        }
        .frame(minWidth: 260, idealWidth: 300, maxHeight: 420)
    }

    @ViewBuilder
    private func section(_ title: String, _ items: [SubagentHub.Item]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(theme.secondaryText)
                ForEach(items) { item in
                    SubagentListRow(item: item)
                        .simultaneousGesture(TapGesture().onEnded { showingList = false })
                }
            }
        }
    }
}

/// 设置 → Agent 模式 → 子代理：子代理能用哪些模型（12-13 用户："在agent页单开一个 默认只能和当前调用的模型一致 可以选择 同分组（同供应商）也可以选择不限制"）。
struct SubagentSettingsPage: View {
    @ObservedObject var store: ChatStore

    var body: some View {
        Form {
            Section {
                Picker("子代理用的模型", selection: Binding {
                    store.settings.subagentModelPolicy
                } set: { policy in
                    store.updateSubagentModelPolicy(policy)
                }) {
                    ForEach(SubagentModelPolicy.allCases) { policy in
                        Text(policy.title).tag(policy)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } header: {
                Text("子代理用的模型")
            } footer: {
                Text(store.settings.subagentModelPolicy.note
                     + (store.settings.subagentModelPolicy == .unrestricted
                        ? "选别的配置时，子代理的请求发给那个配置的服务商，按那边计费，对话内容也会发过去。"
                        : ""))
            }

            Section {
                Text("主 AI 遇到大活、能拆开同时做的，会派几个子代理分头干，最多同时 5 个。子代理用和主 AI 一样的工具权限；删掉整个文件夹、网页上提交或发送这类操作先给主 AI 审一下。派出去以后主 AI 不用干等，你可以接着和它说话，子代理做完会自己交回给它。点右上角的子代理按钮能看到每个在做什么、一键全部停下，点进某一个能单独停下；停止键只停主 AI 这一轮回答。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("子代理")
        .navigationBarTitleDisplayMode(.inline)
    }
}
