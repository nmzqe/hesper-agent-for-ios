import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum AppClipboard {
    private static let expirationInterval: TimeInterval = 5 * 60

    static func copy(_ text: String) {
        UIPasteboard.general.setItems(
            [[UTType.utf8PlainText.identifier: text]],
            options: [
                .localOnly: false,
                .expirationDate: Date().addingTimeInterval(expirationInterval)
            ]
        )
    }
}

struct MessageTextEnvironment: ViewModifier {
    let isUser: Bool
    let theme: AppThemeStyle

    func body(content: Content) -> some View {
        if isUser {
            content
                .font(.body)
                .foregroundStyle(theme.userText)
        } else {
            content
        }
    }
}

private struct ToolActivitySummary {
    let totalCount: Int
    let completedCount: Int
    let failedCount: Int
    let notExecutedCount: Int
    let runningCount: Int

    init(segments: [AssistantProcessSegment]) {
        var orderedKeys: [String] = []
        var latestActivityByKey: [String: AssistantProcessSegment] = [:]

        for segment in segments where segment.kind == .toolActivity {
            let key = segment.toolCallID.map { "tool:\($0)" }
                ?? "segment:\(segment.id.uuidString)"
            if latestActivityByKey[key] == nil {
                orderedKeys.append(key)
            }
            latestActivityByKey[key] = segment
        }

        let activities = orderedKeys.compactMap { latestActivityByKey[$0] }
        totalCount = activities.count
        completedCount = activities.count { $0.status == .completed }
        notExecutedCount = activities.count { $0.status == .notExecuted }
        runningCount = activities.count { $0.status == .running }
        failedCount = activities.count {
            switch $0.status {
            case .failed, .cancelled, nil:
                return true
            case .running, .completed, .notExecuted:
                return false
            }
        }
    }

    var statusText: String {
        var parts: [String] = []
        if completedCount > 0 {
            parts.append("成功 \(completedCount)")
        }
        if failedCount > 0 {
            parts.append("失败 \(failedCount)")
        }
        if notExecutedCount > 0 {
            parts.append("未执行 \(notExecutedCount)")
        }
        if runningCount > 0 {
            parts.append("执行中 \(runningCount)")
        }
        return parts.isEmpty ? "暂无状态" : parts.joined(separator: " · ")
    }
}

struct InterruptedToolRecoveryCard: View {
    private enum PendingAction: Equatable {
        case retry
        case continueConversation
    }

    let recovery: InterruptedToolRecovery
    let segments: [AssistantProcessSegment]
    let onRetry: (InterruptedToolRecovery) -> Bool
    let onContinue: (InterruptedToolRecovery) -> Bool
    @Environment(\.appThemeStyle) private var theme
    @State private var pendingAction: PendingAction?

    private var isBusy: Bool {
        recovery.isRetrying || pendingAction != nil
    }

    /// 第 62 条：工具行已经写着"执行已中断"，卡片不再重复一遍，只说接下来怎么办。
    var title: String {
        guard recovery.toolsFinished else { return "工具没做完" }
        return summary.failedCount + summary.notExecutedCount > 0
            ? "工具未成功，回答被中断"
            : "工具已完成，回答被中断"
    }

    var continueTitle: String {
        recovery.toolsFinished ? "重新回答" : "跳过并继续"
    }

    private var summary: ToolActivitySummary {
        ToolActivitySummary(
            segments: recovery.toolCallIDs.isEmpty
                ? segments
                : segments.filter {
                    $0.toolCallID.map(recovery.toolCallIDs.contains) == true
                }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "pause.circle.fill")
                    .foregroundStyle(theme.secondaryText)

                Text(title)
                    .font(.caption.weight(.semibold))

                Spacer(minLength: 8)
            }

            // 只有一个工具时，上面的工具行已经说清了；几个工具才列一下各多少。
            if summary.totalCount > 1 {
                Text(summary.statusText)
                    .font(.caption2)
                    .foregroundStyle(theme.secondaryText)
                    .monospacedDigit()
            }

            if isBusy {
                HStack(spacing: ActivityRowMetrics.spacing) {
                    DotMatrixSpinner(color: theme.primaryText)
                        .frame(width: ActivityRowMetrics.iconWidth)
                    Text(
                        recovery.toolsFinished
                            ? "正在重新回答"
                            : pendingAction == .continueConversation
                                ? "正在继续对话"
                                : "正在重新执行"
                    )
                        .font(.caption)
                        .foregroundStyle(theme.secondaryText)
                }
            } else {
                HStack(spacing: 14) {
                    if recovery.canRetry {
                        Button {
                            pendingAction = .retry
                            if !onRetry(recovery) {
                                pendingAction = nil
                            }
                        } label: {
                            Label("重试未完成", systemImage: "arrow.clockwise")
                                .font(.caption.weight(.medium))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.accentColor)
                        .accessibilityLabel("重试未完成的工具调用")
                    }

                    Button {
                        pendingAction = .continueConversation
                        if !onContinue(recovery) {
                            pendingAction = nil
                        }
                    } label: {
                        Label(continueTitle, systemImage: "arrow.right")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(recovery.toolsFinished ? Color.accentColor : theme.secondaryText)
                    .accessibilityLabel(recovery.toolsFinished ? "重新生成工具之后的回答" : "跳过未完成的工具调用并继续")
                }
                .controlSize(.small)
                .disabled(isBusy || !recovery.canAct)
            }
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(theme.border)
                .frame(height: 0.5)
        }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(theme.border)
                .frame(height: 0.5)
        }
        .onChange(of: recovery.isRetrying) { _, isRetrying in
            if !isRetrying {
                pendingAction = nil
            }
        }
        .accessibilityElement(children: .contain)
    }
}

struct AssistantProcessTimeline: View {
    @ObservedObject private var browser = WebBrowserTool.shared
    private struct ToolSequence: Identifiable {
        let id: UUID
        let segments: [AssistantProcessSegment]
    }

    private enum TimelineItem: Identifiable {
        case segment(AssistantProcessSegment)
        case toolSequence(ToolSequence)
        /// 一段连续的浏览器调用：只占一行（第 52 条，10-21 用户定）。
        case browserRun(BrowserActivityRun)
        /// AI 问你问题（一次 ask_user 的说明 + 状态）：一张折叠卡片（第 63 条）。
        case askCard(id: UUID, segments: [AssistantProcessSegment])
        /// 第 329 条：派子代理那一次（delegate_tasks）：一行"N 个子代理干活中"，点开列出每个子代理。
        case subagentRun(AssistantProcessSegment)

        var id: UUID {
            switch self {
            case .subagentRun(let segment):
                return segment.id
            case .segment(let segment):
                return segment.id
            case .toolSequence(let sequence):
                return sequence.id
            case .browserRun(let run):
                return run.id
            case .askCard(let id, _):
                return id
            }
        }
    }

    let segments: [AssistantProcessSegment]
    /// 小部件按对话存文件，画卡片要知道是哪个对话；没给就不画卡片。
    var sessionID: UUID? = nil
    /// 第 106 条（10-30 用户："只折叠文字 不折叠别的"）：回答收起时只收字（工具行、浏览器那一行、说明），
    /// 图、小部件、文件卡片、问答卡片、压缩那一行照旧原地画——同一个位置、同一个身份，点开收起时卡片不重建。
    var foldsText = false
    /// 第 334 条：一捆工具还在跑（前一条做完、后一条还没开始的空当）时，最后那一行照旧当"在跑"画，不闪成做完再变回来。
    var holdsLastRunOpen = false
    @Environment(\.appThemeStyle) private var theme

    var body: some View {
        let items = Self.items(for: segments)
        let heldID = holdsLastRunOpen ? items.last?.id : nil
        VStack(alignment: .leading, spacing: 6) {
            ForEach(items) { item in
                if !foldsText || Self.keepsWhenFolded(item, sessionID: sessionID) {
                    itemView(item, holdsOpen: item.id == heldID)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func itemView(_ item: TimelineItem, holdsOpen: Bool) -> some View {
        switch item {
        case .segment(let segment):
            segmentRow(segment)
                .transition(MessageBubble.processFoldTransition)
        case .toolSequence(let sequence):
            // 第 62 条：连着的工具调用合成一行，点开看每一步（原来每次一句说明 + 一行状态，超过 5 次才收起）。
            ToolActivityLine(run: BrowserActivityRun(id: sequence.id, segments: sequence.segments, holdsOpen: holdsOpen),
                             sessionID: sessionID, showsLine: !foldsText)
        case .browserRun(let run):
            BrowserActivityLine(
                run: run.holdingOpen(holdsOpen),
                sessionID: sessionID,
                pendingTakeover: browser.pendingTakeover.flatMap { pending in
                    pending.sessionID == sessionID && run.steps.contains { $0.toolCallID == pending.toolCallID } ? pending : nil
                }
            )
            .transition(MessageBubble.processFoldTransition)
        case .askCard(_, let segments):
            let key = segments.last { $0.kind == .toolActivity }?.askCardKey
            AskedQuestionsCard(segments: segments, cardKey: key)
        case .subagentRun(let segment):
            SubagentRunRow(segment: segment)
        }
    }

    /// 第 106 条：收起时这一段还画不画。字（说明、工具行、浏览器那一行）不画；压缩那一行、问答卡片画；
    /// 一串工具只在挂着图、小部件、文件卡片时画（只画卡片）。
    private static func keepsWhenFolded(_ item: TimelineItem, sessionID: UUID?) -> Bool {
        switch item {
        case .segment(let segment):
            return segment.kind == .compaction
        case .toolSequence(let sequence):
            return ToolActivityLine.hasCards(BrowserActivityRun(id: sequence.id, segments: sequence.segments), sessionID: sessionID)
        case .browserRun:
            return false
        case .askCard, .subagentRun:
            return true
        }
    }

    /// 第 106 条：收起时这些段还剩不剩东西画；没有就整段不放（`MessageBubble` 用），免得留一道空隙。
    static func keepsWhenFolded(_ segments: [AssistantProcessSegment], sessionID: UUID?) -> Bool {
        items(for: segments).contains { keepsWhenFolded($0, sessionID: sessionID) }
    }

    /// 工具段按先后分成四种：普通一段、连续的其它工具（合成一行）、连续的浏览器调用（永远一行）、问你问题（每次一张卡片）。
    private static func items(for segments: [AssistantProcessSegment]) -> [TimelineItem] {
        var items: [TimelineItem] = []
        var pendingToolSegments: [AssistantProcessSegment] = []
        var pendingBrowserSegments: [AssistantProcessSegment] = []

        func appendPendingToolSequence() {
            guard let firstSegment = pendingToolSegments.first else {
                return
            }
            items.append(
                .toolSequence(
                    ToolSequence(id: firstSegment.id, segments: pendingToolSegments)
                )
            )
            pendingToolSegments.removeAll(keepingCapacity: true)
        }

        func appendPendingBrowserRun() {
            guard let firstSegment = pendingBrowserSegments.first else {
                return
            }
            items.append(.browserRun(BrowserActivityRun(id: firstSegment.id, segments: pendingBrowserSegments)))
            pendingBrowserSegments.removeAll(keepingCapacity: true)
        }

        for segment in segments {
            // 第 329 条：派子代理那次单独一行（像压缩那一行），不和别的工具合成一串。
            if segment.toolName == ToolDefinition.delegateTasks.name {
                // 给用户的那句说明不单独一行，这一行自己写"几个子代理干活中"。
                guard segment.kind == .toolActivity else { continue }
                appendPendingToolSequence()
                appendPendingBrowserRun()
                items.append(.subagentRun(segment))
                continue
            }
            if segment.toolName == ToolDefinition.askUser.name {
                appendPendingToolSequence()
                appendPendingBrowserRun()
                if case .askCard(let id, var grouped)? = items.last, let callID = segment.toolCallID,
                   grouped.first?.toolCallID == callID {
                    grouped.append(segment)
                    items[items.count - 1] = .askCard(id: id, segments: grouped)
                } else {
                    items.append(.askCard(id: segment.id, segments: [segment]))
                }
                continue
            }
            let belongsToToolSequence = segment.kind == .toolActivity
                || segment.toolCallID != nil
            if belongsToToolSequence {
                if BrowserActivityRun.isBrowserSegment(segment) {
                    appendPendingToolSequence()
                    pendingBrowserSegments.append(segment)
                } else {
                    appendPendingBrowserRun()
                    pendingToolSegments.append(segment)
                }
            } else {
                appendPendingToolSequence()
                appendPendingBrowserRun()
                items.append(.segment(segment))
            }
        }
        appendPendingToolSequence()
        appendPendingBrowserRun()
        return items
    }

    @ViewBuilder
    private func segmentRow(_ segment: AssistantProcessSegment) -> some View {
        switch segment.kind {
        case .explanation:
            explanationRow(segment)
        case .toolActivity:
            // 工具状态都归进上面的一行里；单独到这里的只是兜底。
            ToolActivityLine(run: BrowserActivityRun(id: segment.id, segments: [segment]), sessionID: sessionID)
        case .roundText:
            // 分轮显示时由 MessageBubble 当正文画；这里只是兜底。
            Text(segment.text)
                .font(.body)
                .foregroundStyle(theme.primaryText)
                .fixedSize(horizontal: false, vertical: true)
        case .compaction:
            // 第 206 条：压完的一律写"上下文已压缩"，以前存下的"已压缩"也换。
            CompactionMarkerRow(text: segment.status == .completed ? ChatStore.compactionDoneText : segment.text,
                                status: segment.status, appearedAt: segment.createdAt)
        }
    }

    /// 第 62 条：每行后面的复制按钮去掉（一列一列比内容还显眼），要复制用回答末尾的复制，或长按出"选择"（第 157 条）。
    private func explanationRow(_ segment: AssistantProcessSegment) -> some View {
        // 颜色由它自己按字设置；外面再套 foregroundStyle 会盖掉逐字的透明度。
        RevealingExplanationText(text: segment.text, createdAt: segment.createdAt, color: theme.primaryText)
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ErrorDetailsSheet: View {
    let details: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(details)
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }
            .navigationTitle("详细报错")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") {
                        dismiss()
                    }
                }

                ToolbarItem(placement: .topBarTrailing) {
                    CopyFeedbackButton(accessibilityLabel: "复制完整报错") {
                        AppClipboard.copy(details)
                    }
                }
            }
        }
    }
}

struct MessageAttachmentList: View {
    let attachments: [ChatAttachment]
    let isUser: Bool
    /// 放进对话文件夹的附件（第 83 条）点开预览文件夹里那一份，要知道是哪个对话的。
    var sessionID: UUID? = nil
    @Environment(\.appThemeStyle) private var theme
    @Environment(\.displayScale) fileprivate var displayScale

    var body: some View {
        VStack(alignment: isUser ? .trailing : .leading, spacing: 7) {
            ForEach(attachments) { attachment in
                if attachment.isMissing {
                    HStack(spacing: 8) {
                        Image(systemName: attachment.kind == .image ? "photo.badge.exclamationmark" : "doc.badge.ellipsis")
                            .font(.caption.weight(.semibold))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(attachment.displayName)
                                .font(.caption)
                                .lineLimit(1)
                            Text(attachment.kind == .image ? "图片已丢失" : "附件已丢失")
                                .font(.caption2)
                                .foregroundStyle(.red)
                        }
                    }
                    .foregroundStyle(theme.primaryText)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(theme.controlSurface)
                    }
                } else if attachment.kind == .image {
                    VStack(alignment: isUser ? .trailing : .leading, spacing: 4) {
                        // 第 91 条：点了全屏看大图。附件只在文件里（第 46 条）：缩略图存档里没有时才读原图。
                        Button { openImage(attachment) } label: {
                            PreparedChatImage(digest: attachment.contentDigest, session: sessionID) { attachment.rawData }
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 8)
                                        .stroke(Color(.separator).opacity(0.55), lineWidth: 0.5)
                                }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(attachment.displayName)
                        .accessibilityHint("查看大图")
                        Text(attachment.displayName)
                            .font(.caption2)
                            .foregroundStyle(theme.secondaryText)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, isUser ? 10 : 0)
                } else if let folderName = attachment.folderFileName {
                    folderChip(attachment, name: folderName)
                } else {
                    HStack(spacing: 8) {
                        FileTypeIcon(name: attachment.displayName, height: 24)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(attachment.displayName)
                                .font(.caption)
                                .lineLimit(1)
                            Text(attachment.formattedByteCount)
                                .font(.caption2)
                                .foregroundStyle(theme.secondaryText)
                        }
                    }
                    .foregroundStyle(theme.primaryText)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(theme.controlSurface)
                    }
                }
            }
        }
    }
}

extension MessageAttachmentList {
    fileprivate func openImage(_ attachment: ChatAttachment) {
        let thumbnail = ChatImagePresentationCache.shared.value(
            for: ChatImagePresentationCache.key(digest: attachment.contentDigest, scale: displayScale))?.image
        ChatImageViewer.present(attachment, placeholder: thumbnail)
    }

    /// 放进对话文件夹的附件（第 83 条）：文件夹图标，下面写大小和"在对话文件夹里"；点开预览，文件被删了写"已从文件夹删除"。
    @ViewBuilder
    fileprivate func folderChip(_ attachment: ChatAttachment, name: String) -> some View {
        let url = sessionID.flatMap { ConversationFiles.fileURL(sessionID: $0, path: name) }
        Button {
            if let sessionID, let current = ConversationFiles.fileURL(sessionID: sessionID, path: name) {
                ConversationFilePreview.present(current)
            }
        } label: {
            HStack(spacing: 8) {
                FileTypeIcon(name: name, height: 24)
                    .opacity(url == nil ? 0.45 : 1)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name)
                        .font(.caption)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(url == nil ? "已从文件夹删除" : "\(attachment.formattedByteCount) · 在对话文件夹里")
                        .font(.caption2)
                        .foregroundStyle(theme.secondaryText)
                }
            }
            .foregroundStyle(theme.primaryText)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background {
                RoundedRectangle(cornerRadius: 8)
                    .fill(theme.controlSurface)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(url == nil)
        .accessibilityLabel(url == nil ? "\(name)，已从文件夹删除" : "\(name)，在对话文件夹里，轻点预览")
        .accessibilityIdentifier("message-folder-attachment")
    }
}

struct Avatar: View {
    let systemImage: String
    let tint: Color
    @Environment(\.appThemeStyle) private var theme

    /// `MessageBubble.wideChat`（头像放到正文上面）时大一点（10-20 用户："头像可以再大一点"、"我想着要不再大一点点"）。
    private var side: CGFloat { MessageBubble.wideChat ? 42 : 30 }

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: side * 0.47, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: side, height: side)
            .background(theme.controlSurface, in: RoundedRectangle(cornerRadius: side / 3, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: side / 3, style: .continuous)
                    .stroke(theme.subtleBorder, lineWidth: 0.5)
            }
    }
}

enum GeneratedImageSource {
    case dataURL(String)
    case remoteURL(String)
}

struct GeneratedImageView: View {
    let source: GeneratedImageSource
    let cacheID: String
    var sessionID: UUID? = nil

    var body: some View {
        switch source {
        case let .dataURL(dataURL):
            PreparedChatImage(digest: cacheID, generated: true, session: sessionID) {
                ChatImagePresentationCache.bytes(fromBase64: dataURL)
            }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color(.separator).opacity(0.55), lineWidth: 0.5)
                }
                .frame(maxWidth: 360)
        case let .remoteURL(rawURL):
            if let url = URL(string: rawURL) {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .empty:
                        ProgressView()
                            .frame(width: 240, height: 180)
                    case let .success(image):
                        image
                            .resizable()
                            .scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .overlay {
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(Color(.separator).opacity(0.55), lineWidth: 0.5)
                            }
                            .frame(maxWidth: 360)
                    case .failure:
                        Link("打开图片", destination: url)
                    @unknown default:
                        EmptyView()
                    }
                }
            }
        }
    }
}

private struct PreparedChatImage: View {
    let digest: String
    var generated = false
    /// 记在哪个对话的账上（第 92 条：每个对话 20MB）。
    var session: UUID?
    /// 原图字节：缩略图存档里没有时才调。
    let load: @Sendable () -> Data?
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var preview: ChatImagePresentationCache.Preview?
    @State private var resolvedKey: String?
    /// 第 92 条（10-27，用户："我想的是可以做一个加载动画"）：缓存里没有、等了一小会儿还没好就转圈，好了淡入。
    @State private var waiting = false
    @State private var failed = false

    var body: some View {
        let key = ChatImagePresentationCache.key(digest: digest, scale: scale, generated: generated)
        let current = ChatImagePresentationCache.shared.value(for: key) ?? (resolvedKey == key ? preview : nil)
        let size = current?.size ?? ChatImagePresentationCache.shared.size(for: key)
            ?? CGSize(width: generated ? 360 : 220, height: 180)
        ZStack {
            if let current {
                Image(uiImage: current.image).resizable()
                    .transition(.opacity)
            } else {
                Color.secondary.opacity(0.08)
                if failed {
                    Image(systemName: "photo")
                        .font(.title3)
                        .foregroundStyle(.tertiary)
                } else if waiting {
                    ProgressView()
                }
            }
        }
        .aspectRatio(size.width / size.height, contentMode: .fit)
        .frame(maxWidth: size.width)
        .task(id: key) {
            preview = nil; waiting = false; failed = false
            guard ChatImagePresentationCache.shared.value(for: key, seen: true) == nil else { return }
#if DEBUG
            ChatImagePresentationCache.regressionMisses += 1
            ChatImagePresentationCache.regressionMissedKeys?.append(key)
#endif
            let spinner = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled else { return }
                waiting = true
#if DEBUG
                ChatImagePresentationCache.regressionSpinners += 1
#endif
            }
            defer { spinner.cancel() }
            let result = await ChatImagePresentationCache.shared.prepare(digest: digest, scale: scale,
                generated: generated, session: session, load: load)
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                preview = result
                resolvedKey = key
                failed = result == nil
                waiting = false
            }
        }
    }
}

/// 工具说明是模型调用工具时一次性给的整句。正在生成时新冒出来的那句，按 0.8～1 秒逐字淡入，
/// 和正文的出字一致（2026-10-03 用户要求，时长待真机试）。没出来的字先透明占位，行高一开始就定好。
/// 翻回旧消息、重新打开对话、或系统开了"减弱动态效果"时整句直接显示。
private struct RevealingExplanationText: View {
    let text: String
    let createdAt: Date
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var progress: Double

    init(text: String, createdAt: Date, color: Color) {
        self.text = text
        self.createdAt = createdAt
        self.color = color
        // 只在这一行第一次出现时决定：刚冒出来的从 0 开始，其余直接整句。
        _progress = State(initialValue: Date().timeIntervalSince(createdAt) < 1 ? 0 : 1)
    }

    private var duration: Double {
        min(1.0, max(0.8, Double(text.count) * 0.04))
    }

    var body: some View {
        ExplanationRevealFrame(text: text, color: color, progress: progress)
            .onAppear {
                guard progress < 1 else { return }
                if reduceMotion {
                    progress = 1
                } else {
                    withAnimation(.linear(duration: duration)) { progress = 1 }
                }
            }
    }
}

/// 由动画系统逐帧插值 `progress`：前面的字实色，最前沿几个字渐显，后面的字透明。
private struct ExplanationRevealFrame: View, Animatable {
    let text: String
    let color: Color
    var progress: Double

    // 动画系统可能在主线程以外读写这个值；它只是一个数，标成 nonisolated 是安全的。
    nonisolated var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    private static let fadeWidth = 4.0

    var body: some View {
        if progress >= 1 {
            Text(text).foregroundStyle(color)
        } else {
            Text(revealed)
        }
    }

    private var revealed: AttributedString {
        let characters = Array(text)
        let front = max(0, min(1, progress)) * (Double(characters.count) + Self.fadeWidth)
        var result = AttributedString()
        for (index, character) in characters.enumerated() {
            var piece = AttributedString(String(character))
            piece.foregroundColor = color.opacity(max(0, min(1, (front - Double(index)) / Self.fadeWidth)))
            result += piece
        }
        return result
    }
}


// MARK: - 小点阵（10-23 第三轮起；同日换成九宫斜扫）

/// 回答里一行一行的进行中提示（思考、工具、生成中）共用的尺寸：行首一个图标位，后面跟字。
/// 进行中图标位是小点阵，做完换成勾或叹号，字的位置不动。
enum ActivityRowMetrics {
    /// 10-31（第 138 条附带，用户"你先按照20做"）：行首换成会动的小图后从 14 放到 20；图标位的布局高度仍按 14 算（图上下各探出 3 点），行高不变。
    static let iconWidth: CGFloat = 20
    static let spacing: CGFloat = 6
}

/// 第 109 条：压缩上下文那一行（10-30 用户："像各种app一样 有个小的进度条 和调用工具一样 不要再像之前一个三五秒的悬浮窗"、
/// "压缩中就显示正在压缩对话... ok了就说已压缩"、"可以明显一点 而且不折叠"）。比工具行显眼：整行两边各一道细线，
/// 中间图标位（转圈 / 勾 / 叹号）和字，字用正文色。回答里的跟着回答存；手动压缩的放在对话最底下（`ChatStore.compactionNotices`）。
/// `status` 为 nil 是一句提示（"暂不需要压缩"这类），图标位放一个圆圈 i。
/// 第 110 条（10-30 用户："加一点动效"）：刚冒出来时字淡入、两边细线从中间往外伸（0.3 秒）；换字交叉淡入淡出；压着的时候字轻轻呼吸。
/// 翻回旧消息、重新打开对话、开了"减弱动态效果"时直接显示（初值在 `init` 里定，技术原则第 18 条）。
struct CompactionMarkerRow: View {
    let text: String
    let status: AssistantProcessStatus?
    private let appearedAt: Date?
    @Environment(\.appThemeStyle) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isShown: Bool
    @State private var isSlow: Bool

    /// `appearedAt`：这一行是什么时候有的（也就是压缩开始的时候）；1 秒内的算刚冒出来，播一次出场。
    init(text: String, status: AssistantProcessStatus?, appearedAt: Date? = nil) {
        self.text = text
        self.status = status
        self.appearedAt = appearedAt
        let fresh = appearedAt.map { Date().timeIntervalSince($0) < 1 } ?? false
        _isShown = State(initialValue: !fresh || UIAccessibility.isReduceMotionEnabled)
        _isSlow = State(initialValue: appearedAt.map { Date().timeIntervalSince($0) >= Self.slowAfter } ?? false)
    }

    /// 第 158 条（11-03 用户："过了1min还没有输出就前台加一个 小小的说明 放在正在压缩后面 可以像首页的问候语一样多样化"）：
    /// 压缩开始满 1 分钟还没完，"正在压缩对话…"后面加一句灰色小字。按开始时间挑一句，同一次压缩不换，下一次多半换一句。
    static let slowAfter: TimeInterval = 60
    static let slowNotes = [
        "对话长，模型在慢慢整理",
        "模型想得久一点，再等等",
        "内容多，摘要要多写一会儿",
        "还在写摘要，别急",
        "有的模型思考慢，稍等片刻",
        "前面聊得多，整理要些时间",
        "模型还在读前面的对话",
        "压缩比回答慢一些，正常"
    ]

    static func slowNote(startedAt: Date) -> String {
        let seed = Int(startedAt.timeIntervalSinceReferenceDate.rounded(.down))
        return slowNotes[((seed % slowNotes.count) + slowNotes.count) % slowNotes.count]
    }

    var body: some View {
        HStack(spacing: 10) {
            line(growingFrom: .trailing)
            HStack(spacing: ActivityRowMetrics.spacing) {
                if let status {
                    ActivityStatusIcon(isRunning: status == .running, hadTrouble: status != .running && status != .completed,
                                       label: text)
                } else {
                    Image(systemName: "info.circle")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(theme.secondaryText)
                        .frame(width: ActivityRowMetrics.iconWidth, height: 14)
                }
                // 换字时新旧两段叠在一处交叉淡入淡出（放在 HStack 里会并排挤开）。
                ZStack {
                    Text(text)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(theme.primaryText)
                        .id(text)
                        .transition(.opacity)
                }
                .breathing(status == .running)
                if isSlow, status == .running, let appearedAt {
                    Text(Self.slowNote(startedAt: appearedAt))
                        .font(.caption)
                        .foregroundStyle(theme.secondaryText)
                        .transition(.opacity)
                }
            }
            .fixedSize()
            .opacity(isShown ? 1 : 0)
            line(growingFrom: .leading)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: text)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
        .onAppear {
            guard !isShown else { return }
            withAnimation(.easeOut(duration: 0.3)) { isShown = true }
        }
        .task(id: status == .running) {
            guard status == .running, !isSlow, let appearedAt else { return }
            let wait = Self.slowAfter - Date().timeIntervalSince(appearedAt)
            if wait > 0 {
                try? await Task.sleep(for: .seconds(wait))
            }
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.3)) { isSlow = true }
        }
    }

    /// 细线从靠字的那头往外伸：左边那道钉在右端，右边那道钉在左端。只改画的比例，行高、宽度都不变。
    private func line(growingFrom anchor: UnitPoint) -> some View {
        Rectangle()
            .fill(theme.border)
            .frame(height: 1)
            .frame(maxWidth: .infinity)
            .scaleEffect(x: isShown ? 1 : 0.001, y: 1, anchor: anchor)
    }
}

/// 第 106 条：回答写完后，正文上面的思考和工具行收成的这一行（"思考 N 次 · 执行工具 N 次"）。
/// 样子和思考框的标题一样：行首图标位一个勾、小字、右箭头，点开箭头朝下。`fadesIn`：刚写完时淡入一下。
struct ProcessFoldRow: View {
    let title: String
    let isExpanded: Bool
    let anchorID: UUID
    let onToggle: () -> Void
    @Environment(\.appThemeStyle) private var theme
    @State private var isShown: Bool

    init(title: String, isExpanded: Bool, anchorID: UUID, fadesIn: Bool = false, onToggle: @escaping () -> Void) {
        self.title = title
        self.isExpanded = isExpanded
        self.anchorID = anchorID
        self.onToggle = onToggle
        _isShown = State(initialValue: !fadesIn)
    }

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: ActivityRowMetrics.spacing) {
                ActivityStatusIcon(isRunning: false)
                Text(title)
                    .font(.caption)
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                Spacer(minLength: 0)
            }
            .foregroundStyle(theme.secondaryText)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ChatReadingAnchorMarker(id: anchorID))
        .opacity(isShown ? 1 : 0)
        .onAppear {
            guard !isShown else { return }
            withAnimation(.easeOut(duration: 0.3)) { isShown = true }
        }
        .accessibilityLabel(isExpanded ? "收起\(title)" : "展开\(title)")
    }
}

/// "正在做"的记号：三行三列的小点，一道亮带沿斜线从左上扫到右下（10-23 用户从 36 个样子里挑的"九宫斜扫"，
/// 原来两列三行绕圈的那版用户嫌快、和别家雷同）。思考、执行工具、生成中、加载对话都用它。
/// 动画交给 Core Animation（每个点一条透明度关键帧，中间由它插值），不走 SwiftUI 刷新：不占主线程、
/// 不让所在的行重排，聊天页被盖住时也不添负担（技术原则第 24 条）。系统开了"减弱动态效果"时停在静止的样子。
struct DotMatrixSpinner: View {
    var color: Color
    var isAnimating = true
    var dotSize: CGFloat = 2.8
    var gap: CGFloat = 1.6
    /// 这个点阵是哪一行的（"正在思考""生成中"、工具这一步的说明）；回归按它找屏幕上正在转的提示。
    var label: String? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.self) private var environment

    var body: some View {
        let resolved = color.resolve(in: environment)
        DotMatrixRepresentable(
            color: UIColor(red: CGFloat(resolved.red), green: CGFloat(resolved.green),
                           blue: CGFloat(resolved.blue), alpha: CGFloat(resolved.opacity)),
            dotSize: dotSize, gap: gap, animates: isAnimating && !reduceMotion, label: label)
            .frame(width: dotSize * 3 + gap * 2, height: dotSize * 3 + gap * 2)
            .accessibilityHidden(true)
    }
}

private struct DotMatrixRepresentable: UIViewRepresentable {
    let color: UIColor
    let dotSize: CGFloat
    let gap: CGFloat
    let animates: Bool
    let label: String?

    func makeUIView(context: Context) -> DotMatrixView { DotMatrixView() }

    func updateUIView(_ view: DotMatrixView, context: Context) {
        view.activityText = label
        view.configure(color: color, dotSize: dotSize, gap: gap, animates: animates)
    }
}

final class DotMatrixView: UIView {
    /// 亮带从左上扫到右下用多久（扫完接着下一遍）。
    static let period: CFTimeInterval = 1.5
    /// 一遍取多少个关键帧；中间由 Core Animation 线性插值。
    static let samples = 30
    /// 不在亮带里的点的透明度。
    static let restingOpacity: Float = 0.15
    /// 停着（没在做、减弱动态效果）时的样子：亮带停在第二条斜线上。
    static let restingPhase = 2.5 / 7
    private static let animationKey = "wenxia.dots"

    /// 按行排：第 `row * 3 + column` 个。
    private let dots: [CALayer]
    /// 见 `DotMatrixSpinner.label`。
    var activityText: String?
    private var dotSize: CGFloat = 2.8
    private var gap: CGFloat = 1.6
    private var animates = false

    override init(frame: CGRect) {
        dots = (0..<9).map { _ in CALayer() }
        super.init(frame: frame)
        isUserInteractionEnabled = false
        for dot in dots { layer.addSublayer(dot) }
    }

    required init?(coder: NSCoder) { nil }

    /// 一遍走到 `phase`（0～1）时第 `row` 行第 `column` 列的透明度：亮带的位置从 -1.5 走到 5.5，
    /// 斜线（行 + 列）是 0～4；离亮带每远一条暗 0.6，最暗到 `restingOpacity`。两头九个点都是最暗，接下一遍不跳。
    static func opacity(row: Int, column: Int, phase: Double) -> Float {
        let band = phase * 7 - 1.5
        return max(restingOpacity, Float(1 - abs(band - Double(row + column)) * 0.6))
    }

    var isRunningAnimation: Bool { dots.first?.animation(forKey: Self.animationKey) != nil }

    func configure(color: UIColor, dotSize: CGFloat, gap: CGFloat, animates: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let cgColor = color.cgColor
        for dot in dots where dot.backgroundColor != cgColor { dot.backgroundColor = cgColor }
        CATransaction.commit()
        if self.dotSize != dotSize || self.gap != gap {
            self.dotSize = dotSize
            self.gap = gap
            setNeedsLayout()
        }
        self.animates = animates
        updateAnimation()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, dot) in dots.enumerated() {
            dot.frame = CGRect(x: CGFloat(index % 3) * (dotSize + gap), y: CGFloat(index / 3) * (dotSize + gap),
                               width: dotSize, height: dotSize)
            dot.cornerRadius = dotSize / 2
        }
        CATransaction.commit()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateAnimation()
    }

    private func updateAnimation() {
        guard animates, window != nil else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for (index, dot) in dots.enumerated() {
                dot.removeAnimation(forKey: Self.animationKey)
                dot.opacity = Self.opacity(row: index / 3, column: index % 3, phase: Self.restingPhase)
            }
            CATransaction.commit()
            return
        }
        guard !isRunningAnimation else { return }
        // 所有点阵按同一个时钟起跳，屏幕上同时有两个时步调一致。
        let now = CACurrentMediaTime()
        let begin = now - now.truncatingRemainder(dividingBy: Self.period)
        let steps = (0...Self.samples).map { Double($0) / Double(Self.samples) }
        for (index, dot) in dots.enumerated() {
            let animation = CAKeyframeAnimation(keyPath: "opacity")
            animation.values = steps.map { Self.opacity(row: index / 3, column: index % 3, phase: $0) }
            animation.keyTimes = steps.map { NSNumber(value: $0) }
            animation.duration = Self.period
            animation.beginTime = begin
            animation.repeatCount = .infinity
            animation.isRemovedOnCompletion = false
            dot.add(animation, forKey: Self.animationKey)
        }
    }
}

/// 第 110 条（10-30 用户："加一点动效 还有思考中 代码运行中啥的"）：进行中的字轻轻呼吸——亮度在 60%～100% 慢慢来回，
/// 一次 1.5 秒，和点阵同一个时钟。做法：字上面盖一层和聊天底色一样的纱，Core Animation 让纱的透明度在 0～0.4 来回，
/// 看上去就是字在变淡变亮；不走 SwiftUI 刷新、不占主线程、不让这一行重排（同点阵）。不做扫光、发光。
/// 开了"减弱动态效果"时不盖。只用在底色是聊天底色（`screenBackground`）的行上。
extension View {
    func breathing(_ isActive: Bool) -> some View {
        overlay {
            if isActive { BreathingVeil() }
        }
    }
}

private struct BreathingVeil: View {
    @Environment(\.appThemeStyle) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.self) private var environment

    var body: some View {
        if !reduceMotion {
            let resolved = theme.screenBackground.resolve(in: environment)
            BreathingVeilRepresentable(color: UIColor(red: CGFloat(resolved.red), green: CGFloat(resolved.green),
                                                      blue: CGFloat(resolved.blue), alpha: CGFloat(resolved.opacity)))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

private struct BreathingVeilRepresentable: UIViewRepresentable {
    let color: UIColor

    func makeUIView(context: Context) -> BreathingVeilView { BreathingVeilView() }

    func updateUIView(_ view: BreathingVeilView, context: Context) {
        view.configure(color: color)
    }
}

final class BreathingVeilView: UIView {
    /// 纱最浓时的透明度：字剩 60% 的亮度。
    static let deepestOpacity: Float = 0.4
    private static let animationKey = "wenxia.breathing"

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        layer.opacity = 0
    }

    required init?(coder: NSCoder) { nil }

    var isRunningAnimation: Bool { layer.animation(forKey: Self.animationKey) != nil }

    func configure(color: UIColor) {
        guard backgroundColor != color else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backgroundColor = color
        CATransaction.commit()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            guard !isRunningAnimation else { return }
            // 和点阵按同一个时钟起跳：字变淡的时候点阵的亮带正走到中间。
            let now = CACurrentMediaTime()
            let animation = CAKeyframeAnimation(keyPath: "opacity")
            animation.values = [0, Self.deepestOpacity, 0]
            animation.keyTimes = [0, 0.5, 1]
            animation.timingFunctions = [CAMediaTimingFunction(name: .easeInEaseOut), CAMediaTimingFunction(name: .easeInEaseOut)]
            animation.duration = DotMatrixView.period
            animation.beginTime = now - now.truncatingRemainder(dividingBy: DotMatrixView.period)
            animation.repeatCount = .infinity
            animation.isRemovedOnCompletion = false
            layer.add(animation, forKey: Self.animationKey)
        } else {
            layer.removeAnimation(forKey: Self.animationKey)
        }
    }
}

/// 进行中的那一行后面的秒数（"12s"，一分钟以上"1:05"）：等宽数字，一秒一跳，宽度留够不让字挪。
struct ElapsedSecondsText: View {
    let since: Date
    @Environment(\.appThemeStyle) private var theme

    var body: some View {
        TimelineView(.periodic(from: since, by: 1)) { context in
            Text(Self.format(context.date.timeIntervalSince(since)))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(theme.secondaryText.opacity(0.75))
                .frame(minWidth: 30, alignment: .trailing)
        }
        .accessibilityHidden(true)
    }

    static func format(_ interval: TimeInterval) -> String {
        let seconds = max(0, Int(interval))
        return seconds < 60 ? "\(seconds)s" : String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

/// 一行做完后的图标：没出岔子是淡色的勾，出过岔子是橙色叹号。点阵换成它时缩放淡入一下。
struct ActivityDoneIcon: View {
    let hadTrouble: Bool
    @Environment(\.appThemeStyle) private var theme

    var body: some View {
        if hadTrouble {
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.orange)
        } else {
            Image(systemName: "checkmark")
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(theme.secondaryText)
        }
    }
}

/// 行首图标位：进行中是点阵，做完是勾 / 叹号（换的时候点阵淡出、勾从小放大）。
/// 给了 `kind`（10-31）就画这一类的小图：进行中在动，做完停住；勾 / 叹号由行自己放到行尾。
struct ActivityStatusIcon: View {
    let isRunning: Bool
    var hadTrouble = false
    var label: String? = nil
    var kind: ToolIconKind? = nil
    @Environment(\.appThemeStyle) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let kind {
                ToolActivityIcon(kind: kind, isAnimating: isRunning, label: isRunning ? label : nil)
            } else if isRunning {
                DotMatrixSpinner(color: theme.primaryText, label: label)
                    .transition(.opacity)
            } else {
                ActivityDoneIcon(hadTrouble: hadTrouble)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.4).combined(with: .opacity))
            }
        }
        .frame(width: ActivityRowMetrics.iconWidth, height: 14)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.24), value: isRunning)
    }
}

// MARK: - 浏览器调用在回答里只占一行（2026-10-21 第 52 条，用户："像 Claude 的思考一样 一个位置 同时只显示一条 然后加点动效
// 可以点开就能看到全部的操作过程 再点开单独的就能看到具体的操作指令"；范围"涉及到 browser 的才这么干"，别的工具照旧）。

/// 一段连续的浏览器调用。每一步 = 模型的说明（user_message）+ 状态行；按 toolCallID 配对。
struct BrowserActivityRun: Identifiable, Equatable {
    struct Step: Identifiable, Equatable {
        let id: UUID
        let toolCallID: String?
        var toolName: String?
        /// 模型给用户看的那句说明（user_message）；没有就空。
        var explanation: String
        /// 状态行文字："正在打开网页 …""已打开 …""等你同意：…""这一步需要你自己来：…"。
        var statusText: String
        var status: AssistantProcessStatus?
        /// 说明那句是什么时候来的：刚冒出来的在那一行里逐字淡入（`RevealingExplanationText`）。
        var createdAt: Date?
        /// 这一步写出的文件（第 81 条，`AssistantProcessSegment.writtenFiles`），挂文件卡片。
        var writtenFiles: [String]? = nil

        /// 状态行开头的网页标记"〔p2 本地〕"（对话里开着不止一个网页时才有；10-22 下午用户定：每一步注明是哪个网页）。
        var pageTag: String? {
            guard statusText.hasPrefix("〔"), let close = statusText.firstIndex(of: "〕") else { return nil }
            return String(statusText[statusText.index(after: statusText.startIndex)..<close])
        }

        /// 去掉网页标记后的状态行。
        var statusBody: String {
            guard statusText.hasPrefix("〔"), let close = statusText.firstIndex(of: "〕") else { return statusText }
            return String(statusText[statusText.index(after: close)...])
        }
    }

    let id: UUID
    let steps: [Step]

    static func isBrowserSegment(_ segment: AssistantProcessSegment) -> Bool {
        segment.toolName.map(ToolDefinition.webBrowserToolNames.contains) == true
    }

    /// 第 334 条：一捆工具还没跑完（见 `ChatMessage.isToolBatchRunning`）：两条之间的空当里最后一步照旧算"在做"。
    private(set) var holdsOpen = false

    init(id: UUID, segments: [AssistantProcessSegment], holdsOpen: Bool = false) {
        self.id = id
        self.holdsOpen = holdsOpen
        var steps: [Step] = []
        var indexByCall: [String: Int] = [:]
        for segment in segments {
            let key = segment.toolCallID
            if let key, let index = indexByCall[key] {
                if segment.kind == .toolActivity {
                    steps[index].statusText = segment.text
                    steps[index].status = segment.status
                    steps[index].writtenFiles = segment.writtenFiles
                } else if steps[index].explanation.isEmpty {
                    steps[index].explanation = segment.text
                    steps[index].createdAt = segment.createdAt
                }
                if steps[index].toolName == nil { steps[index].toolName = segment.toolName }
                continue
            }
            let step = Step(
                id: segment.id,
                toolCallID: key,
                toolName: segment.toolName,
                explanation: segment.kind == .toolActivity ? "" : segment.text,
                statusText: segment.kind == .toolActivity ? segment.text : "",
                status: segment.kind == .toolActivity ? segment.status : nil,
                createdAt: segment.createdAt,
                writtenFiles: segment.kind == .toolActivity ? segment.writtenFiles : nil
            )
            if let key { indexByCall[key] = steps.count }
            steps.append(step)
        }
        self.steps = steps
    }

    /// 还在跑的那一步（有就是"正在做"）。一捆还没跑完时，空当里最后一步也算。
    var runningStep: Step? { steps.last { $0.status == .running } ?? (holdsOpen ? steps.last : nil) }

    func holdingOpen(_ open: Bool) -> BrowserActivityRun {
        var copy = self
        copy.holdsOpen = open
        return copy
    }

    /// 第 334 条（12-14 用户同意）：正在做、那一行写的是 AI 的说明（不是"等你……"这类要你看的状态）时只占一行，
    /// 换下一条只换字、高度不变；做完照旧最多两行。
    var keepsLineShort: Bool {
        guard let running = runningStep, !running.explanation.isEmpty else { return false }
        return lineText == running.explanation
    }

    var isRunning: Bool { runningStep != nil }

    var completedCount: Int { steps.count { $0.status == .completed } }
    var notExecutedCount: Int { steps.count { $0.status == .notExecuted } }
    var failedCount: Int {
        steps.count {
            switch $0.status {
            case .failed, .cancelled, nil: return true
            case .running, .completed, .notExecuted: return false
            }
        }
    }

    /// 那一行显示的字：正在做时显示最新一步的说明（等用户回答 / 接手这类状态优先显示状态），做完显示汇总。
    var lineText: String {
        if let running = runningStep {
            if running.statusText.hasPrefix("等你") || running.statusText.hasPrefix("这一步需要你自己来") || running.statusText.hasPrefix("你操作完了") {
                return running.statusText
            }
            return running.explanation.isEmpty ? running.statusBody : running.explanation
        }
        // 做完了：留最后一步的说明（10-22 用户："不用写 n 次浏览器"），前面的图标换成 ✓ 或 !（见 BrowserActivityLine.icon）。
        guard let last = steps.last else { return "" }
        return last.explanation.isEmpty ? last.statusBody : last.explanation
    }

    /// 那一行前面的网页标记（正在做的那步的，做完是最后一步的）；只开着一个网页时没有。
    var lineTag: String? { (runningStep ?? steps.last)?.pageTag }

    /// 做完后有没有出过岔子（失败或没执行）：行首图标用 ! 而不是 ✓。
    var hadTrouble: Bool { failedCount > 0 || notExecutedCount > 0 }

    // MARK: 别的工具（第 62 条，10-23 用户："可以模仿截图中claude的指令执行做法 但是不要照抄"）

    /// 按工具分的次数（面板标题）："执行代码 2 次、搜旧对话 1 次 · 1 次没成功"。
    var toolSummaryText: String {
        var counts: [(label: String, count: Int)] = []
        for step in steps {
            let label = Self.actionName(forTool: step.toolName)
            if let index = counts.firstIndex(where: { $0.label == label }) { counts[index].count += 1 } else { counts.append((label, 1)) }
        }
        let summary = counts.map { "\($0.label) \($0.count) 次" }.joined(separator: "、")
        let trouble = failedCount + notExecutedCount
        return trouble > 0 ? "\(summary) · \(trouble) 次没成功" : summary
    }

    /// 正在做时那一行写什么：等你回答这类状态优先，其次是这一步的说明，没有说明就写状态。
    var runningLineText: String? {
        guard let running = runningStep else { return nil }
        if running.statusText.hasPrefix("等你") { return running.statusText }
        return running.explanation.isEmpty ? running.statusBody : running.explanation
    }

    /// 第 169 条（11-03 用户："第一行系统层级 比如记忆修改何代码 第二行是ai的解释"）：第一行的一组——同一种叫法的几次调用。
    struct ToolGroup: Equatable {
        let label: String
        let kind: ToolIconKind?
        var count: Int
        var isRunning: Bool
        var title: String { count > 1 ? "\(label) ×\(count)" : label }
    }

    /// 第一行按调用顺序的几组；每组前面放自己的小图标（用户选的方案 C："c吧"），正在做的那组的图标在动。
    var toolGroups: [ToolGroup] {
        var groups: [ToolGroup] = []
        let runningID = runningStep?.id
        for step in steps {
            let label = Self.actionName(forTool: step.toolName)
            let running = step.id == runningID
            if let index = groups.firstIndex(where: { $0.label == label }) {
                groups[index].count += 1
                groups[index].isRunning = groups[index].isRunning || running
            } else {
                groups.append(ToolGroup(label: label, kind: ToolIconKind(toolName: step.toolName), count: 1, isRunning: running))
            }
        }
        return groups
    }

    /// 第一行的字（读屏、测试用）："修改记忆 · 执行代码 ×2"。
    var toolNamesLine: String { toolGroups.map(\.title).joined(separator: " · ") }

    /// 第二行 AI 的说明：正在做时是这一步的（"等你……"这类状态优先），做完是最后一个写了说明的那步（第 167 条，
    /// 11-03 用户："这个user字段 是默认输出出来的 这个毕竟就是给用户看的"），从正在做到做完不换字；一步说明都没有（旧记录、读技能）就没有第二行。
    var explanationLine: String? {
        runningLineText ?? steps.last { !$0.explanation.isEmpty }?.explanation
    }

    /// 那一行写的是哪一步的说明：正在做的那步（"等你……"优先、没写说明时没有），做完了是最后一个写了说明的。
    var explanationStep: Step? {
        guard let running = runningStep else { return steps.last { !$0.explanation.isEmpty } }
        return running.statusText.hasPrefix("等你") || running.explanation.isEmpty ? nil : running
    }

    /// 那一行字的身份：换了一步才滑动换字；正在做的那步做完、字没变时不动。
    var lineID: UUID? { explanationStep?.id ?? runningStep?.id }

    /// 工具的叫法（汇总、面板里没有说明的那一步用）。
    static func actionName(forTool name: String?) -> String {
        switch name {
        case ToolDefinition.runJavaScript.name: return "执行代码"
        case ToolDefinition.updateMemory.name, ToolDefinition.replaceMemory.name, ToolDefinition.deleteMemory.name: return "修改记忆"
        case ToolDefinition.retrieveContext.name: return "查旧上下文"
        case ToolDefinition.retrieveToolHistory.name: return "查工具记录"
        case ToolDefinition.askUser.name: return "问你"
        case ToolDefinition.loadBrowserSkill.name: return "读取浏览器技能"
        case ToolDefinition.loadFileSkill.name: return "读取文件技能"
        case ToolDefinition.loadPhoneSkill.name: return "读取提醒和闹钟技能"
        case ToolDefinition.loadHistorySkill.name: return "读取查记录技能"
        case ToolDefinition.loadSSHSkill.name: return "读取 SSH 技能"
        case ToolDefinition.sshExec.name, ToolDefinition.sshJobs.name: return "用服务器"
        case ToolDefinition.readMemory.name: return "看记忆"
        case ToolDefinition.getCurrentTime.name: return "查时间"
        case let name? where ToolDefinition.fileToolNames.contains(name): return "用文件"
        case ToolDefinition.viewEarlierImage.name: return "看图片"
        case let name? where ToolDefinition.conversationSearchToolNames.contains(name): return "搜旧对话"
        case let name? where ToolDefinition.webBrowserToolNames.contains(name): return "用浏览器"
        case ToolDefinition.manageReminders.name: return "用提醒事项"
        case ToolDefinition.manageAlarms.name: return "用闹钟"
        default: return "用工具"
        }
    }

    /// 面板里一步的状态行：执行被打断的那种统一写"执行已中断"。
    static func statusLine(for step: Step) -> String {
        switch step.status {
        case .notExecuted: return "未执行"
        case .failed where step.statusText.contains("执行被中断"): return "执行已中断"
        case nil: return step.statusText.isEmpty ? "—" : "执行失败"
        default: return step.statusText.isEmpty ? "—" : step.statusBody
        }
    }
}

/// 面板要看工具记录（参数、结果）才能显示"具体的操作指令"；由 ChatView 在行上挂进来，
/// 离屏测高、截图这些宿主里是 nil（面板只显示步骤和状态，不影响排版）。
private struct BrowserStepRecordsKey: EnvironmentKey {
    static let defaultValue: (@MainActor @Sendable (UUID, [String]) -> [ToolInteractionRecord])? = nil
}

extension EnvironmentValues {
    var browserStepRecords: (@MainActor @Sendable (UUID, [String]) -> [ToolInteractionRecord])? {
        get { self[BrowserStepRecordsKey.self] }
        set { self[BrowserStepRecordsKey.self] = newValue }
    }
}

/// 第 138 条：被系统停掉那行红字后面的叹号里"去看后台与提醒"（11-11 前叫"去打开定位保活"）；由 ChatView 在行上挂进来，离屏测高的宿主里是 nil（不显示这个按钮）。
private struct OpenKeepAliveSettingsKey: EnvironmentKey {
    static let defaultValue: (@MainActor @Sendable () -> Void)? = nil
}

extension EnvironmentValues {
    var openKeepAliveSettings: (@MainActor @Sendable () -> Void)? {
        get { self[OpenKeepAliveSettingsKey.self] }
        set { self[OpenKeepAliveSettingsKey.self] = newValue }
    }
}

/// 那一行：图标 + 最新一步的说明。新一步来了旧的往上滑走、新的从下面滑进来；正在做时行首是小点阵、后面带秒数，
/// 做完换成 ✓ 或 !（10-22 用户定；10-23 第三轮把原来脉动的地球换成和别的工具一样的点阵）。
/// 一行高度固定（lineLimit 1），每一步更新都不改行高，列表不用重排整段回答。点一行从下面弹面板。
struct BrowserActivityLine: View {
    let run: BrowserActivityRun
    let sessionID: UUID?
    /// 浏览器等用户自己操作、并且就是这一段里的某一步时给；卡片挂在这一行下面，不收起。
    let pendingTakeover: WebBrowserTool.TakeoverRequest?
    @Environment(\.appThemeStyle) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.browserStepRecords) private var records

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                presentSheet()
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: ActivityRowMetrics.spacing) {
                    ActivityStatusIcon(isRunning: run.isRunning, hadTrouble: run.hadTrouble, label: run.lineText, kind: .browser)
                        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }

                    if let tag = run.lineTag {
                        Text(tag)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(theme.controlSurface))
                            .fixedSize()
                    }

                    ZStack(alignment: .leading) {
                        Text(run.lineText)
                            .id(run.lineText)
                            .transition(reduceMotion
                                ? .opacity
                                : .asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity),
                                              removal: .move(edge: .top).combined(with: .opacity)))
                    }
                    .clipped()
                    .lineLimit(run.keepsLineShort ? 1 : 2)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.28), value: run.lineText)
                    // 第 110 条：正在做时字轻轻呼吸。
                    .breathing(run.isRunning)

                    Spacer(minLength: 2)

                    if run.isRunning, let start = run.steps.first?.createdAt {
                        ElapsedSecondsText(since: start)
                    } else if !run.isRunning {
                        ActivityDoneIcon(hadTrouble: run.hadTrouble)
                    }

                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                }
                .font(.caption)
                .foregroundStyle(theme.secondaryText)
                // 第 62 条：长的（"等你回答：AI 想打开数字地址：http://…"）原来截成一截，现在最多两行。
                .lineLimit(2)
                .padding(.trailing, 6)
                .padding(.vertical, 5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("浏览器：\(run.lineText)")
            .accessibilityHint("轻点看全部操作过程")

            if let pendingTakeover {
                BrowserTakeoverCard(reason: pendingTakeover.reason)
            }
        }
    }

    /// 面板用 UIKit 弹（从最上面的控制器 present）：这一行住在消息列表的 cell 里，SwiftUI 的 sheet 在那里不可靠。
    private func presentSheet() {
        guard let window = JavaScriptSandbox.hostWindow(), var presenter = window.rootViewController else { return }
        while let next = presenter.presentedViewController, !next.isBeingDismissed { presenter = next }
        let callIDs = run.steps.compactMap(\.toolCallID)
        let found = sessionID.flatMap { id in records?(id, callIDs) } ?? []
        let sheet = BrowserStepsSheet(run: run, records: Dictionary(found.map { ($0.callID, $0) }, uniquingKeysWith: { _, last in last }))
            .environment(\.appThemeStyle, theme)
        let controller = UIHostingController(rootView: sheet)
        controller.modalPresentationStyle = .pageSheet
        if let presentation = controller.sheetPresentationController {
            presentation.detents = [.medium(), .large()]
            presentation.prefersGrabberVisible = true
        }
        presenter.present(controller, animated: true)
    }
}

/// 别的工具（浏览器以外）连着调用的那一行（第 62 条）：原来每次调用一句说明、一行状态，一列一列排下去；
/// 现在合成一行——正在做时写这一步在干什么（刚来的说明逐字淡入），做完行尾 ✓ 或 !；第 169 条起分两行：第一行 App 写的工具名（各带小图标），第二行 AI 的说明。
/// 点一下从下面弹面板看每一步；代码画出来的图、小部件照旧挂在这一行下面。
struct ToolActivityLine: View {
    let run: BrowserActivityRun
    let sessionID: UUID?
    /// 第 106 条（10-30 用户："只折叠文字 不折叠别的"）：回答收起时不画这一行字，下面的图、小部件、文件卡片照旧原地画。
    var showsLine = true
    @Environment(\.appThemeStyle) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.browserStepRecords) private var records

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if showsLine {
                lineButton
                    .transition(MessageBubble.processFoldTransition)
            }

            // 代码执行画了图 / 做了小部件：卡片挂在这一行下面，大小一开始就定（第 52 条②）。
            // 第 134 条（10-31）：还在画的不再先放框（第 94 条原来放），这一步做完、回答结束（第 118 条）才出卡片。
            // 第 320 条（12-09）起画的图给过 AI 引用，不挂这里（`JSWidgetStore.toolLineWidget`），出在正文引用处或回答最后；这里只剩旧记录。
            if let sessionID {
                ForEach(run.steps.filter { $0.toolName == ToolDefinition.runJavaScript.name && $0.status == .completed }) { step in
                    if let callID = step.toolCallID {
                        JSWidgetCard(sessionID: sessionID, callID: callID)
                    }
                }
                // 写了文件（第 81 条⑤）：每个文件一张卡片，点开预览、分享、存到"文件"。
                ForEach(run.steps.filter { $0.status == .completed && $0.writtenFiles?.isEmpty == false }) { step in
                    ForEach(step.writtenFiles ?? [], id: \.self) { path in
                        ConversationFileCard(sessionID: sessionID, path: path)
                    }
                }
            }
        }
    }

    /// 第 106 条：收起时这一串还剩不剩东西画（图、小部件、文件卡片）。条件和上面画卡片的一样；没有就整串不放，免得留一道空隙。
    static func hasCards(_ run: BrowserActivityRun, sessionID: UUID?) -> Bool {
        guard let sessionID else { return false }
        return run.steps.contains { step in
            guard step.status == .completed else { return false }
            if step.writtenFiles?.isEmpty == false { return true }
            guard step.toolName == ToolDefinition.runJavaScript.name, let callID = step.toolCallID else { return false }
            // 第 320 条：给过引用的图不挂在这一行下面（出在正文引用处或回答最后），收起时不算这一串的卡片。
            return JSWidgetStore.shared.toolLineWidget(sessionID: sessionID, callID: callID) != nil
        }
    }

    /// 第 169 条：第一行最多放几组，多的写"+N"，免得一行放不下。
    static let maxShownGroups = 3

    private var lineButton: some View {
        Button {
            presentSheet()
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: ActivityRowMetrics.spacing) {
                VStack(alignment: .leading, spacing: 2) {
                    namesRow

                    if run.explanationLine != nil {
                        ZStack(alignment: .leading) {
                            lineText
                                .id(run.lineID)
                                .transition(reduceMotion
                                    ? .opacity
                                    : .asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity),
                                                  removal: .move(edge: .top).combined(with: .opacity)))
                        }
                        .clipped()
                        .lineLimit(run.keepsLineShort ? 1 : 2)
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.28), value: run.lineID)
                        // 第 110 条：正在做时字轻轻呼吸。
                        .breathing(run.isRunning)
                        // 和第一行第一个工具名的字对齐。
                        .padding(.leading, ActivityRowMetrics.iconWidth + Self.groupSpacing)
                    }
                }

                Spacer(minLength: 2)

                // 10-23 第三轮：正在做时后面带秒数（从这一串的第一步算起）。
                if run.isRunning, let start = run.steps.first?.createdAt {
                    ElapsedSecondsText(since: start)
                } else if !run.isRunning, run.toolGroups.contains(where: { $0.kind != nil }) {
                    ActivityDoneIcon(hadTrouble: run.hadTrouble)
                }

                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
            }
            .font(.caption)
            .foregroundStyle(theme.secondaryText)
            .lineLimit(2)
            .padding(.trailing, 6)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel([run.toolNamesLine, run.explanationLine].compactMap { $0 }.joined(separator: "，"))
        .accessibilityHint("轻点看每一步")
    }

    private static let groupSpacing: CGFloat = 4

    /// 第一行（第 169 条）：每组一个小图标 + App 写的工具名。图标还是原来那套（11-03 用户："当前的小图标不要换"），
    /// 正在做的那组在动，别的停住。
    private var namesRow: some View {
        let groups = run.toolGroups
        return HStack(alignment: .firstTextBaseline, spacing: Self.groupSpacing) {
            ForEach(Array(groups.prefix(Self.maxShownGroups).enumerated()), id: \.element.label) { index, group in
                if index > 0 { Text("·") }
                ActivityStatusIcon(isRunning: group.isRunning, hadTrouble: run.hadTrouble, label: run.runningLineText, kind: group.kind)
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                Text(group.title)
                    .foregroundStyle(theme.primaryText)
            }
            if groups.count > Self.maxShownGroups {
                Text("+\(groups.count - Self.maxShownGroups)")
            }
        }
        .lineLimit(1)
    }

    /// 第二行 AI 的说明。正在做和做完写说明走同一个分支（第 167 条），做完那一下不换视图、不闪。
    @ViewBuilder
    private var lineText: some View {
        if let step = run.explanationStep, let createdAt = step.createdAt {
            // 颜色由它自己按字设置；外面再套 foregroundStyle 会盖掉逐字的透明度。
            RevealingExplanationText(text: step.explanation, createdAt: createdAt, color: theme.secondaryText)
        } else if let text = run.explanationLine {
            Text(text)
        }
    }

    /// 面板用 UIKit 弹（理由同 `BrowserActivityLine.presentSheet`）。
    private func presentSheet() {
        guard let window = JavaScriptSandbox.hostWindow(), var presenter = window.rootViewController else { return }
        while let next = presenter.presentedViewController, !next.isBeingDismissed { presenter = next }
        let callIDs = run.steps.compactMap(\.toolCallID)
        let found = sessionID.flatMap { id in records?(id, callIDs) } ?? []
        let sheet = ToolStepsSheet(run: run, records: Dictionary(found.map { ($0.callID, $0) }, uniquingKeysWith: { _, last in last }))
            .environment(\.appThemeStyle, theme)
        let controller = UIHostingController(rootView: sheet)
        controller.modalPresentationStyle = .pageSheet
        if let presentation = controller.sheetPresentationController {
            presentation.detents = [.medium(), .large()]
            presentation.prefersGrabberVisible = true
        }
        presenter.present(controller, animated: true)
    }
}

// MARK: - AI 问你问题：回答里一张问答卡片（第 63 条；第 71 条 10-31 改成一问一答）

/// 每道题两行："问"一行、"答"一行，各只占一行，长了末尾"…"（10-31 用户："就是比如两行 一问一答就行"、"过长的话就只渲染一行"）。
/// 答写实际的回答（几项用"、"连，"其他"里写的照原样）；没回答写"未回复"（用户："没回复就直接空着 显示未回复"）。
/// 几道题竖着排、细线隔开，不折叠、没有标题（原来收起一行、点开看每道题和选项说明，第 63 条）。
/// 还在等你回答时是点阵 + "等你回答问题……"；没执行、中断的是叹号 + 那句状态；旧记录没存题目的只有"答"那一行。
struct AskedQuestionsCard: View {
    /// 同一次 ask_user 的说明和状态两段。
    let segments: [AssistantProcessSegment]
    /// 卡片顶上的阅读记号（`AssistantProcessSegment.askCardKey`）。
    let cardKey: UUID?
    @Environment(\.appThemeStyle) private var theme

    private var activity: AssistantProcessSegment? { segments.last { $0.kind == .toolActivity } }
    private var questions: [AskedQuestion] { activity?.askedQuestions ?? [] }
    private var isRunning: Bool { activity.map { $0.status == .running } ?? true }
    private var hadTrouble: Bool { !isRunning && activity?.status != .completed }
    private var statusText: String { activity?.text ?? "等你回答问题……" }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if isRunning || hadTrouble {
                statusRow
            } else if questions.isEmpty {
                answerLine(Self.savedAnswer(statusText))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
            } else {
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(Array(questions.enumerated()), id: \.offset) { index, item in
                        if index > 0 {
                            Rectangle().fill(theme.border).frame(height: 0.5)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            line("问", item.question, font: .caption, color: theme.secondaryText)
                            answerLine(item.answer)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(theme.elevatedSurface))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(theme.border, lineWidth: 0.5))
        .background(alignment: .top) {
            if let cardKey { ChatReadingAnchorMarker(id: cardKey).frame(height: 1) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    /// 还在等、没执行、中断：图标 + 那句状态（和别的工具行一样）。
    private var statusRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: ActivityRowMetrics.spacing) {
            ActivityStatusIcon(isRunning: isRunning, hadTrouble: hadTrouble, label: isRunning ? statusText : nil, kind: .ask)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            Text(statusText)
                .foregroundStyle(theme.secondaryText)
                .lineLimit(2)
            Spacer(minLength: 4)
            if hadTrouble {
                ActivityDoneIcon(hadTrouble: true)
            }
        }
        .font(.footnote)
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
    }

    private func answerLine(_ answer: String?) -> some View {
        line("答", answer ?? AskedQuestion.unanswered, font: .subheadline, color: answer == nil ? theme.secondaryText : theme.primaryText)
    }

    private func line(_ label: String, _ text: String, font: Font, color: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(label)
                .font(.caption)
                .foregroundStyle(theme.secondaryText)
            Text(text)
                .font(font)
                .foregroundStyle(color)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    /// 没存题目的旧记录只剩那句状态（`UserQuestionTool.completedText`）：10-31 起是"答：…"，
    /// 以前是"你选了：…""你没回答问题，AI 自己定"；只取回答，没回答是 nil。
    static func savedAnswer(_ text: String) -> String? {
        var answer = text
        for prefix in ["答：", "你选了："] where answer.hasPrefix(prefix) {
            answer = String(answer.dropFirst(prefix.count))
        }
        return answer == AskedQuestion.unanswered || text == "你没回答问题，AI 自己定" ? nil : answer
    }

    private var accessibilityText: String {
        if isRunning || hadTrouble { return statusText }
        guard !questions.isEmpty else { return "答：" + (Self.savedAnswer(statusText) ?? AskedQuestion.unanswered) }
        let pairs = questions.map { "\($0.question)，答：\($0.answer ?? AskedQuestion.unanswered)" }
        return "AI 问你：" + pairs.joined(separator: "；")
    }
}

/// 别的工具的面板：每一步一行（序号、说明、状态），点一步看指令（代码 / 参数）和结果。样子和浏览器那个面板一致。
struct ToolStepsSheet: View {
    let run: BrowserActivityRun
    let records: [String: ToolInteractionRecord]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(Array(run.steps.enumerated()), id: \.element.id) { index, step in
                        NavigationLink {
                            ToolStepDetailView(index: index, step: step,
                                               detail: step.toolCallID.flatMap { records[$0] }.map(ToolStepDescriber.describe) ?? .init())
                        } label: {
                            HStack(alignment: .top, spacing: 8) {
                                Text("\(index + 1)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 20, alignment: .trailing)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(step.explanation.isEmpty ? BrowserActivityRun.actionName(forTool: step.toolName) : step.explanation)
                                        .font(.subheadline)
                                    HStack(spacing: 5) {
                                        BrowserStepStatusIcon(status: step.status)
                                        Text(BrowserActivityRun.statusLine(for: step))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                } footer: {
                    Text("点一步看具体的指令和结果。")
                }
            }
            .navigationTitle(run.isRunning ? "进行中（\(run.steps.count) 步）" : run.toolSummaryText)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}

/// 一步的细节：说明、指令（运行代码就是代码本身，别的是参数）、结果（截断显示）。
struct ToolStepDetailView: View {
    let index: Int
    let step: BrowserActivityRun.Step
    let detail: ToolStepDescriber.Detail

    var body: some View {
        List {
            Section("说明") {
                Text(step.explanation.isEmpty ? "—" : step.explanation)
                    .font(.subheadline)
                    .textSelection(.enabled)
            }
            // 第 161 条：读技能那几步没有参数，"指令"整块不显示。
            if !detail.isSkillLoad {
                Section("指令") {
                    if detail.commands.isEmpty {
                        Text("（没有记录）").foregroundStyle(.secondary)
                    } else {
                        ForEach(Array(detail.commands.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(detail.isCode ? .footnote.monospaced() : .subheadline)
                                .textSelection(.enabled)
                        }
                    }
                }
            }
            Section("结果") {
                HStack(spacing: 6) {
                    BrowserStepStatusIcon(status: step.status)
                    Text(BrowserActivityRun.statusLine(for: step)).font(.subheadline)
                }
                if !detail.result.isEmpty {
                    Text(detail.result)
                        .font(.footnote.monospaced())
                        .textSelection(.enabled)
                }
            }
        }
        .navigationTitle("第 \(index + 1) 步 · \(BrowserActivityRun.actionName(forTool: step.toolName))")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 把别的工具的记录翻成人看的样子：运行代码给代码原文，别的给参数（去掉给用户看的说明那几项），结果只给简单的（第 168 条）。纯函数，回归直接测。
enum ToolStepDescriber {
    struct Detail: Equatable {
        var commands: [String] = []
        var isCode = false
        var result = ""
        /// 读技能的那一步：只留"已读取…技能"那一行。
        var isSkillLoad = false
    }

    /// 第 161 条（11-03 用户："不要把提示词暴露出来 这个skill类的不要给用户看这个"）：读技能的工具返回的是给模型的使用规则，
    /// 详情页不显示原文（也不显示空的"指令"）。
    static let skillLoadToolNames: Set<String> = [
        ToolDefinition.loadFileSkill.name,
        ToolDefinition.loadBrowserSkill.name,
        ToolDefinition.loadHistorySkill.name,
        ToolDefinition.loadPhoneSkill.name,
        ToolDefinition.loadSubagentSkill.name,
        ToolDefinition.loadSSHSkill.name
    ]

    static let maxCode = 4_000
    static let maxResult = 1_200
    static let maxArgument = 300
    /// 只给用户看、不算指令的参数。
    static let hiddenArguments: Set<String> = ["purpose", "user_message", ToolDefinition.progressParameterName]
    /// 跑代码的工具：结果里给返回值、打印和代码自己的报错。
    static let codeToolNames: Set<String> = [ToolDefinition.runJavaScript.name, ToolDefinition.processFiles.name]

    static func describe(_ record: ToolInteractionRecord) -> Detail {
        describe(toolName: record.name, argumentsJSON: record.argumentsJSON, output: record.output)
    }

    static func describe(toolName: String, argumentsJSON: String, output: String) -> Detail {
        var detail = Detail()
        guard !skillLoadToolNames.contains(toolName) else {
            detail.isSkillLoad = true
            return detail
        }
        let arguments = (try? JSONSerialization.jsonObject(with: Data(argumentsJSON.utf8))) as? [String: Any] ?? [:]
        if toolName == ToolDefinition.runJavaScript.name, let code = arguments["code"] as? String {
            detail.commands = [clip(code, maxCode)]
            detail.isCode = true
        } else {
            detail.commands = arguments.keys.sorted().filter { !hiddenArguments.contains($0) }.compactMap { key in
                arguments[key].map { "\(key)：\(clip(text($0), maxArgument))" }
            }
        }
        detail.result = clip(userFacingResult(toolName: toolName, output: output), maxResult)
        return detail
    }

    /// 第 168 条（11-03 用户："可以简单显示 比如ok 啥的 错误因为什么 简单显示 不要暴露内部提示词"）：成功失败和原因看上面状态那行；
    /// 跑代码的再给代码自己出的东西（返回值、打印、报错）。别的工具不再原样显示返回的 JSON——里面有写给模型的提示和编号
    /// （第 165 条原来只去掉几个键，别的照样露）。
    private static func userFacingResult(toolName: String, output: String) -> String {
        guard codeToolNames.contains(toolName),
              let object = (try? JSONSerialization.jsonObject(with: Data(output.utf8))) as? [String: Any] else { return "" }
        var lines: [String] = []
        if object["ok"] as? Bool == false {
            // 代码跑出来的报错才给；参数不对、超时这些在状态那行。
            if (object["error_code"] as? String).map({ $0 == "javascript_error" }) ?? true, let error = object["error"] as? String {
                lines.append("报错：" + error)
            }
        } else if let value = object["result"], !(value is NSNull) {
            lines.append("返回：" + text(value))
        }
        if let logs = object["logs"] as? [String], !logs.isEmpty {
            lines.append("打印：\n" + logs.joined(separator: "\n"))
        }
        return lines.joined(separator: "\n")
    }

    private static func text(_ value: Any) -> String {
        if let string = value as? String { return string }
        if JSONSerialization.isValidJSONObject(value),
           let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes]) {
            return String(decoding: data, as: UTF8.self)
        }
        return String(describing: value)
    }

    private static func clip(_ text: String, _ limit: Int) -> String {
        text.count > limit ? String(text.prefix(limit)) + "…" : text
    }
}

/// 从下面弹出的面板：按顺序列出全部步骤（说明 + 成功/失败），再点一步看指令和结果。
struct BrowserStepsSheet: View {
    let run: BrowserActivityRun
    let records: [String: ToolInteractionRecord]
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appThemeStyle) private var theme

    private var hasOldMailPlaceholders: Bool {
        run.steps.contains { step in
            guard let id = step.toolCallID, let output = records[id]?.output else { return false }
            return output.contains(#""transient":true"#)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(Array(run.steps.enumerated()), id: \.element.id) { index, step in
                        NavigationLink {
                            BrowserStepDetailView(index: index, step: step, detail: BrowserStepDescriber.describe(step: step, records: records, run: run))
                        } label: {
                            HStack(alignment: .top, spacing: 8) {
                                Text("\(index + 1)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 20, alignment: .trailing)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(step.explanation.isEmpty ? (WebBrowserTool.actionName(forTool: step.toolName ?? "") ?? "浏览器") : step.explanation)
                                        .font(.subheadline)
                                    HStack(spacing: 5) {
                                        BrowserStepStatusIcon(status: step.status)
                                        if let tag = step.pageTag {
                                            Text(tag)
                                                .font(.caption2.weight(.semibold))
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(Capsule().fill(Color.secondary.opacity(0.15)))
                                                .fixedSize()
                                        }
                                        Text(step.statusBody.isEmpty ? "—" : step.statusBody)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                } footer: {
                    // 第 311 条起邮箱网页的内容和别的网页一样存进对话；只有以前版本读的邮箱网页当时没存，只剩占位，有这种步骤时才说。
                    Text(hasOldMailPlaceholders
                         ? "点一步看具体的指令和结果。以前版本读的邮箱网页当时没保存内容，那几步只有占位。"
                         : "点一步看具体的指令和结果。")
                }
            }
            .navigationTitle(run.summaryTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}

private extension BrowserActivityRun {
    var summaryTitle: String {
        isRunning ? "浏览器 · 进行中（\(steps.count) 步）" : "浏览器 · \(steps.count) 步"
    }
}

struct BrowserStepStatusIcon: View {
    let status: AssistantProcessStatus?

    var body: some View {
        switch status {
        case .running:
            DotMatrixSpinner(color: .primary)
        case .completed:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.green).font(.caption)
        case .cancelled:
            Image(systemName: "stop.circle").foregroundStyle(.secondary).font(.caption)
        case .notExecuted:
            Image(systemName: "minus.circle").foregroundStyle(.secondary).font(.caption)
        case .failed, nil:
            Image(systemName: "xmark.circle.fill").foregroundStyle(Color.red).font(.caption)
        }
    }
}

/// 一步的细节：指令（网址、点了哪个元素、填了什么）、结果（成功或失败原因、标题、前几行）。只放轻量的，长的截断。
struct BrowserStepDetailView: View {
    let index: Int
    let step: BrowserActivityRun.Step
    let detail: BrowserStepDescriber.Detail

    var body: some View {
        List {
            Section("说明") {
                Text(step.explanation.isEmpty ? "—" : step.explanation)
                    .font(.subheadline)
                    .textSelection(.enabled)
            }
            Section("指令") {
                if detail.commands.isEmpty {
                    Text("（没有记录）").foregroundStyle(.secondary)
                } else {
                    ForEach(Array(detail.commands.enumerated()), id: \.offset) { _, line in
                        Text(line).font(.subheadline).textSelection(.enabled)
                    }
                }
            }
            Section("结果") {
                HStack(spacing: 6) {
                    BrowserStepStatusIcon(status: step.status)
                    Text(step.statusText.isEmpty ? "—" : step.statusText).font(.subheadline)
                }
                ForEach(Array(detail.results.enumerated()), id: \.offset) { _, line in
                    Text(line).font(.subheadline).textSelection(.enabled)
                }
            }
        }
        .navigationTitle("第 \(index + 1) 步 · \(WebBrowserTool.actionName(forTool: step.toolName ?? "") ?? "浏览器")")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 把工具记录（参数 JSON、结果 JSON）翻成人看的几行。纯函数，回归直接测。
enum BrowserStepDescriber {
    struct Detail: Equatable {
        var commands: [String] = []
        var results: [String] = []
    }

    static let maxLine = 160
    static let maxTextPreview = 240

    static func describe(step: BrowserActivityRun.Step, records: [String: ToolInteractionRecord], run: BrowserActivityRun) -> Detail {
        guard let callID = step.toolCallID, let record = records[callID] else { return Detail() }
        // 上一步的结果里有元素清单，点的 e3 是什么能从那里查到（邮箱站的结果是占位，查不到就只显示编号）。
        var previous: ToolInteractionRecord?
        if let position = run.steps.firstIndex(where: { $0.id == step.id }) {
            for earlier in run.steps[..<position].reversed() {
                if let id = earlier.toolCallID, let found = records[id], decode(found.output)?["elements"] != nil { previous = found; break }
            }
        }
        return describe(toolName: record.name, argumentsJSON: record.argumentsJSON, output: record.output,
                        previousOutput: previous?.output)
    }

    static func describe(toolName: String, argumentsJSON: String, output: String, previousOutput: String?) -> Detail {
        var detail = Detail()
        let arguments = decode(argumentsJSON) ?? [:]
        let result = decode(output)
        let transient = result?["transient"] as? Bool == true
        let labels = elementLabels(previousOutput)
        func label(_ ref: String) -> String {
            if let text = labels[ref], !text.isEmpty { return "“\(clip(text, 40))”（\(ref)）" }
            return ref.isEmpty ? "（没给编号）" : ref
        }
        // 10-22 下午用户定：每一步注明是哪个网页。指定了 page 的写出来；结果里的 page_id 在下面"结果"里。
        if let page = arguments["page"] as? String, !page.isEmpty {
            detail.commands.append(page.lowercased() == "new" ? "另开一个网页" : "在网页 \(clip(page, 10)) 上")
        }
        switch toolName {
        case ToolDefinition.openWebPage.name:
            detail.commands.append("打开 " + clip((arguments["url"] as? String) ?? "", maxLine))
        case ToolDefinition.webPageAct.name where arguments["hidden"] is String:
            // 邮箱站上填的字没存（10-22 用户定），记录里只有占位。
            detail.commands.append((arguments["hidden"] as? String) ?? WebMailSites.hiddenArgumentsNote)
        case ToolDefinition.webPageAct.name:
            let actions = (arguments["actions"] as? [[String: Any]]) ?? []
            for (index, action) in actions.enumerated() {
                let kind = (action["action"] as? String) ?? "?"
                let ref = (action["ref"] as? String) ?? ""
                let text = (action["text"] as? String) ?? ""
                // 邮箱站上填的字按"不存"规则不显示（记录里虽有参数，这里只给占位）。
                let shownText = transient ? "（邮箱内容不显示）" : "“\(clip(text, 80))”"
                let line: String
                switch kind {
                case "click": line = "点 \(label(ref))"
                case "type": line = "往 \(label(ref)) 里填 \(shownText)"
                case "select": line = "在 \(label(ref)) 里选 \(shownText)"
                case "press_enter": line = "在 \(label(ref)) 里按回车"
                case "scroll": line = text == "up" ? "往上滚" : "往下滚"
                case "back": line = "后退"
                case "wait": line = "等一下"
                default: line = kind
                }
                detail.commands.append("\(index + 1). \(line)")
            }
        case ToolDefinition.webPageText.name:
            let offset = (arguments["offset"] as? NSNumber)?.intValue ?? 0
            detail.commands.append("从第 \(offset) 字起继续读正文")
        case ToolDefinition.requestUserTakeover.name:
            detail.commands.append("请你自己操作：" + clip((arguments["reason"] as? String) ?? "", maxLine))
        case ToolDefinition.webPageScreenshot.name:
            detail.commands.append("把当前画面截图给模型看")
        case ToolDefinition.webPageImage.name:
            detail.commands.append("把图片 \(label((arguments["ref"] as? String) ?? "")) 给模型看")
        case ToolDefinition.webPageReadFile.name:
            let ref = (arguments["ref"] as? String) ?? ""
            let url = (arguments["url"] as? String) ?? ""
            detail.commands.append("在内存里读文件 " + (ref.isEmpty ? clip(url, maxLine) : label(ref)))
        case ToolDefinition.manageWebPages.name:
            detail.commands.append((arguments["action"] as? String) == "close" ? "关掉网页 \(clip((arguments["page"] as? String) ?? "", 10))" : "列出打开着的网页")
        default:
            break
        }
        guard let result else {
            detail.results.append(clip(output, maxTextPreview))
            return detail
        }
        if transient {
            detail.results.append((result["note"] as? String) ?? WebMailSites.placeholderNote)
            if let mailbox = result["mailbox"] as? String { detail.results.append("邮箱：" + clip(mailbox, 60)) }
            return detail
        }
        // 第 168 条：失败只写简单原因（和状态那行同一句），不给错误代码、不给写给模型的指点。
        if result["ok"] as? Bool == false {
            detail.results.append("失败：" + ToolFailureText.reason(result))
            return detail
        }
        if let pageID = result["page_id"] as? String {
            let sandbox = (result["sandbox"] as? String).flatMap(WebBrowserPolicy.BrowserSandbox.init(rawValue:))?.title ?? ""
            detail.results.append("网页 \(clip(pageID, 10))" + (sandbox.isEmpty ? "" : "（\(sandbox)沙箱）"))
        }
        if let url = result["url"] as? String, !url.isEmpty { detail.results.append("网址：" + clip(url, maxLine)) }
        if let title = result["title"] as? String, !title.isEmpty { detail.results.append("标题：" + clip(title, 80)) }
        if let closed = result["closed_page"] as? String { detail.results.append("已关掉网页 " + clip(closed, 10)) }
        if let open = result["open_pages"] as? [[String: Any]], result["limits"] != nil {
            detail.results.append(open.isEmpty ? "没有打开着的网页" : "开着：" + clip(open.map { "\(($0["page_id"] as? String) ?? "?") \((($0["sandbox"] as? String).flatMap(WebBrowserPolicy.BrowserSandbox.init(rawValue:))?.title) ?? "") \(($0["url"] as? String) ?? "")" }.joined(separator: "；"), maxTextPreview))
        }
        if let reason = result["user_took_over"] as? String { detail.results.append("你自己操作了：" + clip(reason, 80)) }
        if let done = result["actions_done"] as? [String], !done.isEmpty { detail.results.append("做了：" + clip(done.joined(separator: "、"), maxLine)) }
        if let filename = result["filename"] as? String { detail.results.append("文件：" + clip(filename, 80)) }
        if result["image_ref"] != nil { detail.results.append("图已给模型看（不保存）") }
        if let text = result["text"] as? String {
            let body = stripWrapper(text)
            if !body.isEmpty { detail.results.append("前几行：" + clip(body, maxTextPreview)) }
        }
        if let dialogs = result["dialogs"] as? [String], !dialogs.isEmpty { detail.results.append("网页弹过 \(dialogs.count) 个对话框，已自动关掉") }
        let notes = ((result["notes"] as? [String]) ?? []).map(withoutToolHints).filter { !$0.isEmpty }
        if !notes.isEmpty { detail.results.append(clip(notes.joined(separator: "；"), maxTextPreview)) }
        return detail
    }

    /// 第 168 条：提示里点了工具名、参数名的半句是写给模型的（"缺东西可以用 web_page_act 的 wait 等一下再读"），不显示。
    static func withoutToolHints(_ note: String) -> String {
        note.components(separatedBy: "；")
            .filter { $0.range(of: "[a-z]+_[a-z_]+", options: .regularExpression) == nil }
            .joined(separator: "；")
    }

    static func clip(_ text: String, _ limit: Int) -> String {
        let flat = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
        return flat.count > limit ? String(flat.prefix(limit)) + "…" : flat
    }

    /// 去掉"[网页内容开始 #…]…[网页内容结束 #…]"的包装，只留正文。
    static func stripWrapper(_ text: String) -> String {
        var body = text
        if let close = body.firstIndex(of: "]"), body.hasPrefix("[网页内容开始") { body = String(body[body.index(after: close)...]) }
        if let open = body.range(of: "[网页内容结束", options: .backwards) { body = String(body[..<open.lowerBound]) }
        return body.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func elementLabels(_ output: String?) -> [String: String] {
        guard let output, let elements = decode(output)?["elements"] as? [[String: Any]] else { return [:] }
        var labels: [String: String] = [:]
        for element in elements {
            guard let ref = element["ref"] as? String else { continue }
            labels[ref] = (element["text"] as? String) ?? (element["placeholder"] as? String) ?? (element["name"] as? String) ?? ""
        }
        return labels
    }

    private static func decode(_ text: String) -> [String: Any]? {
        guard let data = text.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
}

/// 浏览器停在需要用户自己来的那一步（第 52 条）：卡片 + "我来操作"按钮，点了把同一个页面亮出来。
struct BrowserTakeoverCard: View {
    let reason: String
    @Environment(\.appThemeStyle) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // 原因在上面的状态行（"这一步需要你自己来：…"），这里只说怎么做。
            Text("点下面打开网页自己做，做完点“好了，交还”，AI 再接着做。这期间 AI 不看也不动这个页面。")
                .font(.subheadline)
                .foregroundStyle(theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                WebBrowserTool.shared.presentTakeover()
            } label: {
                Label("我来操作", systemImage: "hand.tap")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(theme.secondaryText.opacity(0.08)))
        .padding(.leading, 8)
        .padding(.trailing, 2)
        .padding(.vertical, 4)
    }
}

/// 第 123 条（10-31 用户："还有一个最重要的 就是选择性复制"、"我就想夸段自由选择"、"只给一个选择 a做吧"）：
/// 聊天里的正文是一段段 SwiftUI 文字分开画的，手机上只能整段复制（苹果的限制），不能跨段选。
/// 消息下面那排加一个"选择文本"：弹出一页，整条消息放进一个系统文字框，能拖两头跨段自由选，系统菜单里复制、查询、翻译。
/// 聊天里的显示一点不动。正文去掉 Markdown 记号再显示（标题加粗、列表圆点、代码等宽、表格去竖线，公式照原文）；思考照旧是纯文本。
enum SelectTextPage {
    @MainActor
    /// 一页只放一样东西：回答的正文，或者一框思考（10-31 用户："选中哪一条就搞那个"）。
    /// `isMarkdown` 为 false（自己发的消息、思考）时原样显示，不去记号。
    static func present(_ text: String, isMarkdown: Bool, title: String = "选择文本") {
        guard let presenter = ConversationFilePreview.topPresenter() else { return }
        weak var shown: UIViewController?
        let sheet = SelectableTextSheet(text: isMarkdown ? SelectableText.attributed(markdown: text) : SelectableText.plain(text),
                                        title: title) { shown?.dismiss(animated: true) }
        let hosting = UIHostingController(rootView: sheet)
        hosting.modalPresentationStyle = .pageSheet
        shown = hosting
        presenter.present(hosting, animated: true)
    }
}

struct SelectableTextSheet: View {
    let text: NSAttributedString
    let title: String
    let onDone: () -> Void

    var body: some View {
        NavigationStack {
            SelectableTextView(text: text)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成", action: onDone)
                    }
                }
        }
    }
}

/// 只读、能选的系统文字框；换内容时回到顶上。
struct SelectableTextView: UIViewRepresentable {
    let text: NSAttributedString

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.alwaysBounceVertical = true
        view.backgroundColor = .systemBackground
        view.textContainerInset = UIEdgeInsets(top: 16, left: 12, bottom: 32, right: 12)
        view.adjustsFontForContentSizeCategory = true
        view.accessibilityIdentifier = "select-text-view"
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        guard view.attributedText != text else { return }
        view.attributedText = text
        view.setContentOffset(CGPoint(x: 0, y: -view.adjustedContentInset.top), animated: false)
    }
}

/// 选择文本页里的样子：Markdown 记号去掉，复制出来也就是看到的字。按行处理，不求和聊天里一模一样。
enum SelectableText {
    static func plain(_ text: String) -> NSAttributedString {
        NSAttributedString(string: text.trimmingCharacters(in: .whitespacesAndNewlines), attributes: [
            .font: UIFont.preferredFont(forTextStyle: .body), .foregroundColor: UIColor.label
        ])
    }

    static func attributed(markdown: String) -> NSAttributedString {
        let body = UIFont.preferredFont(forTextStyle: .body)
        let mono = UIFont.monospacedSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .callout).pointSize, weight: .regular)
        let base: [NSAttributedString.Key: Any] = [.font: body, .foregroundColor: UIColor.label]
        let pattern = try? NSRegularExpression(pattern: inlinePattern)
        func inline(_ text: String, font: UIFont, mono: UIFont, color: UIColor = .label) -> NSAttributedString {
            SelectableText.inline(text, font: font, mono: mono, color: color, pattern: pattern)
        }
        let result = NSMutableAttributedString()
        var inFence = false
        var first = true
        for rawLine in markdown.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n") {
            let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                inFence.toggle()
                continue
            }
            let piece: NSAttributedString
            let hashes = trimmed.prefix { $0 == "#" }.count
            let indent = String(line.prefix { $0 == " " || $0 == "\t" })
            if inFence {
                piece = NSAttributedString(string: line, attributes: [.font: mono, .foregroundColor: UIColor.label,
                                                                      .backgroundColor: UIColor.secondarySystemBackground])
            } else if (1...6).contains(hashes), trimmed.dropFirst(hashes).first == " " {
                let size = body.pointSize + CGFloat(max(0, 4 - hashes)) * 2
                piece = inline(trimmed.dropFirst(hashes).trimmingCharacters(in: .whitespaces),
                               font: .systemFont(ofSize: size, weight: .semibold), mono: mono)
            } else if trimmed.count >= 3, Set(trimmed.filter { $0 != " " }).count == 1, ["*", "-", "_"].contains(trimmed.first) {
                piece = NSAttributedString(string: "", attributes: base)
            } else if trimmed.hasPrefix("|") {
                // 表格：分隔行不要，单元格之间用制表符。
                guard trimmed.contains(where: { $0 != "|" && $0 != "-" && $0 != ":" && $0 != " " }) else { continue }
                let cells = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "|")).components(separatedBy: "|")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                piece = inline(cells.joined(separator: "\t"), font: body, mono: mono)
            } else if trimmed.hasPrefix(">") {
                piece = inline(trimmed.dropFirst().trimmingCharacters(in: .whitespaces), font: body, mono: mono, color: .secondaryLabel)
            } else if let marker = trimmed.first, "-*+".contains(marker), trimmed.dropFirst().first == " " {
                piece = inline(indent + "• " + trimmed.dropFirst(2), font: body, mono: mono)
            } else {
                piece = inline(line, font: body, mono: mono)
            }
            if !first { result.append(NSAttributedString(string: "\n", attributes: base)) }
            first = false
            result.append(piece)
        }
        return result
    }

    /// 加粗、删除线、行内代码、链接、斜体；公式（$…$）照原文。
    private static let inlinePattern = #"(\*\*|__)(.+?)\1|~~(.+?)~~|`([^`]+)`|\[([^\]]+)\]\(([^)\s]+)[^)]*\)|(?<![*\w])\*(?![\s*])(.+?)(?<![\s*])\*(?!\*)"#

    /// 一行里的记号去掉，换成对应的样子。
    private static func inline(_ text: String, font: UIFont, mono: UIFont, color: UIColor, pattern: NSRegularExpression?) -> NSAttributedString {
        let source = text as NSString
        let result = NSMutableAttributedString()
        func styled(_ range: NSRange, _ attributes: [NSAttributedString.Key: Any]) {
            result.append(NSAttributedString(string: source.substring(with: range), attributes: attributes))
        }
        func traits(_ trait: UIFontDescriptor.SymbolicTraits) -> UIFont {
            UIFont(descriptor: font.fontDescriptor.withSymbolicTraits(trait) ?? font.fontDescriptor, size: font.pointSize)
        }
        var cursor = 0
        for match in pattern?.matches(in: text, range: NSRange(location: 0, length: source.length)) ?? [] {
            styled(NSRange(location: cursor, length: match.range.location - cursor), [.font: font, .foregroundColor: color])
            if match.range(at: 2).location != NSNotFound {
                styled(match.range(at: 2), [.font: traits(.traitBold), .foregroundColor: color])
            } else if match.range(at: 3).location != NSNotFound {
                styled(match.range(at: 3), [.font: font, .foregroundColor: color, .strikethroughStyle: NSUnderlineStyle.single.rawValue])
            } else if match.range(at: 4).location != NSNotFound {
                styled(match.range(at: 4), [.font: mono, .foregroundColor: color, .backgroundColor: UIColor.secondarySystemBackground])
            } else if match.range(at: 5).location != NSNotFound {
                var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.link]
                if let url = URL(string: source.substring(with: match.range(at: 6))) { attributes[.link] = url }
                styled(match.range(at: 5), attributes)
            } else if match.range(at: 7).location != NSNotFound {
                styled(match.range(at: 7), [.font: traits(.traitItalic), .foregroundColor: color])
            }
            cursor = match.range.location + match.range.length
        }
        styled(NSRange(location: cursor, length: source.length - cursor), [.font: font, .foregroundColor: color])
        return result
    }
}
