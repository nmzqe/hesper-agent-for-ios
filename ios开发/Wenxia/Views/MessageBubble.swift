import SwiftUI
import Combine
@preconcurrency import UIKit
import CoreText

struct InterruptedToolRecovery: Identifiable, Equatable, Sendable {
    let id: UUID
    let assistantMessageID: UUID
    let toolCallIDs: Set<String>
    var canRetry: Bool
    var isRetrying: Bool
    var canAct: Bool
    /// 这一批工具都已经有结果，中断的只是工具之后的回答。
    var toolsFinished: Bool

    init(
        id: UUID = UUID(),
        assistantMessageID: UUID,
        toolCallIDs: Set<String> = [],
        canRetry: Bool = false,
        isRetrying: Bool = false,
        canAct: Bool = true,
        toolsFinished: Bool = false
    ) {
        self.id = id
        self.assistantMessageID = assistantMessageID
        self.toolCallIDs = toolCallIDs
        self.canRetry = canRetry
        self.isRetrying = isRetrying
        self.canAct = canAct
        self.toolsFinished = toolsFinished
    }
}

/// 第 66 条：一条回答每一轮下面那一小排（重试、这一轮的几个版本）要显示什么。
/// 不记在消息里，由 store 按消息、工具记录和当前配置算好交进来（`ChatStore.answerRoundControls`），所以也算进气泡的比较。
struct AnswerRoundControls: Equatable, Sendable {
    struct Choice: Equatable, Sendable {
        /// 现在是第几个（从 0 数）、一共几个。
        var index: Int
        var count: Int
    }

    /// 最后一轮（回答正文那一轮）是第几轮；它的重试就是回答最下面那个。
    var finalRound: Int
    /// 调工具的那几轮里，哪几轮下面能重试。
    var retryableRounds: Set<Int> = []
    /// 哪几轮有几个版本、现在是第几个（只有一个版本的轮不放）。
    var choices: [Int: Choice] = [:]
}

struct MessageBubble: View, Equatable {
    let message: ChatMessage
    let sessionID: UUID
    let showStats: Bool
    let statItems: Set<MessageStatItem>
    let conversationTokenCount: Int
    let interruptedToolRecovery: InterruptedToolRecovery?
    let onRetry: (ChatMessage) -> Void
    let onRetryInterruptedTool: (InterruptedToolRecovery) -> Bool
    let onContinueAfterInterruptedTool: (InterruptedToolRecovery) -> Bool
    let onEdit: (ChatMessage) -> Void
    let onCopy: (ChatMessage) -> Void
    let onPreviousVariant: (ChatMessage) -> Void
    let onNextVariant: (ChatMessage) -> Void
    /// 分轮显示时，前面几轮思考框各自的展开状态（键是那一轮的 `ReasoningRounds.Round.key`）；
    /// 没有记录的收着（第 62 条），只有用户点开的才记。
    let reasoningRoundExpansion: [UUID: Bool]
    let onReasoningRoundExpansion: (UUID, Bool) -> Void
    /// 第 66 条：每一轮下面的重试和版本（nil = 旧记录或只有一个版本的普通回答，照旧只在最下面翻整条回答）。
    let roundControls: AnswerRoundControls?
    let onRetryRound: (ChatMessage, Int) -> Void
    let onSelectRoundVariant: (ChatMessage, Int, Int) -> Void
    @Environment(\.appThemeStyle) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.chatScrollController) private var scrollController
    @Binding private var isReasoningExpanded: Bool
    /// Snapshot of the binding's value taken at init. `==` is nonisolated
    /// (the conformance must not be main-actor isolated), so it compares this
    /// plain `let` instead of touching the property-wrapper storage.
    private let isReasoningExpandedValue: Bool
    @State private var isErrorDetailsPresented = false
    /// 第 164 条：点重试那行的 ⓘ 时记下当时的原始报错，弹出的页就看它（重试接着往下走也不换）；点"查看详情"时清掉。
    @State private var retryErrorDetails: String?
    @State private var isStatsDetailPresented = false
    @State private var isBackgroundStopHelpPresented = false
    @Environment(\.openKeepAliveSettings) private var openKeepAliveSettings
    /// 第 38 条：最后一轮（或整块）思考框里还有没放完的字。
    @State private var finalReasoningRevealing = false

    init(
        message: ChatMessage,
        sessionID: UUID,
        showStats: Bool = false,
        statItems: Set<MessageStatItem> = MessageStatItem.defaultSelection,
        conversationTokenCount: Int = 0,
        interruptedToolRecovery: InterruptedToolRecovery? = nil,
        isReasoningExpanded: Binding<Bool>,
        reasoningRoundExpansion: [UUID: Bool] = [:],
        roundControls: AnswerRoundControls? = nil,
        onRetry: @escaping (ChatMessage) -> Void = { _ in },
        onRetryInterruptedTool: @escaping (InterruptedToolRecovery) -> Bool = { _ in false },
        onContinueAfterInterruptedTool: @escaping (InterruptedToolRecovery) -> Bool = { _ in false },
        onEdit: @escaping (ChatMessage) -> Void = { _ in },
        onCopy: @escaping (ChatMessage) -> Void = { message in
            AppClipboard.copy(
                // 第 320 条：画图引用换成"[图：标题]"。
                (message.processSegments.map(\.copyText) + [message.text])
                    .map(WidgetReference.plainText)
                    .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                    .joined(separator: "\n\n")
            )
        },
        onPreviousVariant: @escaping (ChatMessage) -> Void = { _ in },
        onNextVariant: @escaping (ChatMessage) -> Void = { _ in },
        onReasoningRoundExpansion: @escaping (UUID, Bool) -> Void = { _, _ in },
        onRetryRound: @escaping (ChatMessage, Int) -> Void = { _, _ in },
        onSelectRoundVariant: @escaping (ChatMessage, Int, Int) -> Void = { _, _, _ in }
    ) {
        self.message = message
        self.sessionID = sessionID
        self.showStats = showStats
        self.statItems = statItems
        self.conversationTokenCount = conversationTokenCount
        self.interruptedToolRecovery = interruptedToolRecovery
        self._isReasoningExpanded = isReasoningExpanded
        self.isReasoningExpandedValue = isReasoningExpanded.wrappedValue
        self.onRetry = onRetry
        self.onRetryInterruptedTool = onRetryInterruptedTool
        self.onContinueAfterInterruptedTool = onContinueAfterInterruptedTool
        self.onEdit = onEdit
        self.onCopy = onCopy
        self.onPreviousVariant = onPreviousVariant
        self.onNextVariant = onNextVariant
        self.reasoningRoundExpansion = reasoningRoundExpansion
        self.onReasoningRoundExpansion = onReasoningRoundExpansion
        self.roundControls = roundControls
        self.onRetryRound = onRetryRound
        self.onSelectRoundVariant = onSelectRoundVariant
    }

    /// Value-only comparison so `.equatable()` lets SwiftUI skip rows whose
    /// inputs did not change during a streaming publish. Closures are
    /// intentionally excluded; every field read here is a Sendable `let`, which
    /// keeps the conformance nonisolated under Swift 6 (`View` is @MainActor).
    nonisolated static func == (lhs: MessageBubble, rhs: MessageBubble) -> Bool {
        lhs.message == rhs.message
            && lhs.sessionID == rhs.sessionID
            && lhs.showStats == rhs.showStats
            && lhs.statItems == rhs.statItems
            && lhs.conversationTokenCount == rhs.conversationTokenCount
            && lhs.interruptedToolRecovery == rhs.interruptedToolRecovery
            && lhs.isReasoningExpandedValue == rhs.isReasoningExpandedValue
            && lhs.reasoningRoundExpansion == rhs.reasoningRoundExpansion
            && lhs.roundControls == rhs.roundControls
    }

    private var isUser: Bool {
        message.role == .user
    }

    /// 助手正文实际拿到的宽度，与下面 body 的写法一一对应。`wideChat`（10-21 起）：头像在正文上面，正文 = 整行宽（最宽 760）；
    /// 原来的排法：头像 30 + 间距 8，正文最宽 760，右边 `Spacer(minLength: 24)` 加它前面的间距 8。
    ///
    /// 准备阶段按这个宽度预先量块高，必须与真正排版时一致。2026-10-03 切换探针：
    /// 原来只减了头像那 38，准备按 313 量、实际排版是 281，量好的全部作废，
    /// 冷切换时量整行又把每块重新量了一遍（真机 0.35 秒）。
    static func assistantBodyWidth(rowWidth: CGFloat, showsAvatar: Bool) -> CGFloat {
        if wideChat { return max(1, min(760, rowWidth)) }
        return max(1, min(760, rowWidth - (showsAvatar ? 30 + 8 : 0) - 8 - 24))
    }

    /// 第 51 条（10-20 用户："不如头像在气泡上面 然后左右两边少流点 给我渲染一个左右各22的"、"可以 头像可以再大一点"、
    /// 10-21 "直接做吧做完传我手机上"）：每行离屏幕左右各 22（原来 12），助手的头像放到正文上面（42 点，不再单占左边一列），
    /// 正文右边不再特意留 24，正文 = 整行宽。回归副本 `AnswerPathAB.narrowChat` 退回原来的排法。
    static let wideChat = true
    /// 一行离屏幕左右各留多少（列表排版、准备阶段量高都用它，三处必须一样）。
    static var rowSideMargin: CGFloat { wideChat ? 22 : 12 }
    /// `wideChat` 时头像和下面正文之间的间距。
    static let avatarGap: CGFloat = 6

    /// 助手回答这一行：[头像] [正文] [空白]，正文宽度按收到的行宽直接算（和 `assistantBodyWidth` 同一个式子，
    /// 也就是原来 HStack 分出来的宽度），只按这个宽度量正文。
    ///
    /// 第 26 条（2026-10-17 查到，用户"可以"）：原来是 `HStack` + 正文 `.frame(maxWidth: 760)`。iOS 26 上量整行时
    /// 正文先被按 760 点量了一遍整条回答，准备时按真实宽度（281 点）量好的块对不上，冷切换 160 块全部重量；iOS 27
    /// 不这样（`tests/results/20261017-three-tiers/RESULTS.md`"iOS 26.2"）。
    struct AssistantBubbleRowLayout: Layout {
        let showsAvatar: Bool

        /// 子视图：有头像时 [头像, 正文, 空白]，没头像时 [正文, 空白]。
        private var bodyIndex: Int { showsAvatar ? 1 : 0 }

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            guard subviews.count > bodyIndex else { return .zero }
            let avatar = showsAvatar ? subviews[0].sizeThatFits(.unspecified) : .zero
            // 没给宽度、或者给的是无穷宽（只是试探）：正文也按"不给宽度"问，不按 760 去量整条回答。
            guard let width = proposal.width, width.isFinite else {
                let body = subviews[bodyIndex].sizeThatFits(ProposedViewSize(width: nil, height: proposal.height))
                if MessageBubble.wideChat {
                    return CGSize(width: max(avatar.width, body.width),
                                  height: (showsAvatar ? avatar.height + MessageBubble.avatarGap : 0) + body.height)
                }
                let leading = showsAvatar ? avatar.width + 8 : 0
                return CGSize(width: leading + body.width + 8 + 24, height: max(avatar.height, body.height))
            }
            let bodyWidth = MessageBubble.assistantBodyWidth(rowWidth: width, showsAvatar: showsAvatar)
            let body = subviews[bodyIndex].sizeThatFits(ProposedViewSize(width: bodyWidth, height: proposal.height))
            if MessageBubble.wideChat {
                return CGSize(width: width, height: (showsAvatar ? avatar.height + MessageBubble.avatarGap : 0) + body.height)
            }
            return CGSize(width: width, height: max(avatar.height, body.height))
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            guard subviews.count > bodyIndex else { return }
            if MessageBubble.wideChat {
                // 头像在上，正文在下、占满整行。
                var y = bounds.minY
                if showsAvatar {
                    subviews[0].place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading, proposal: .unspecified)
                    y += subviews[0].sizeThatFits(.unspecified).height + MessageBubble.avatarGap
                }
                subviews[bodyIndex].place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading,
                                          proposal: ProposedViewSize(width: bounds.width, height: proposal.height))
                for index in subviews.indices where index > bodyIndex {
                    subviews[index].place(at: CGPoint(x: bounds.maxX, y: y), anchor: .topLeading,
                                          proposal: ProposedViewSize(width: 0, height: 0))
                }
                return
            }
            var x = bounds.minX
            if showsAvatar {
                subviews[0].place(at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading, proposal: .unspecified)
                x += 30 + 8
            }
            let bodyWidth = MessageBubble.assistantBodyWidth(rowWidth: bounds.width, showsAvatar: showsAvatar)
            subviews[bodyIndex].place(at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading,
                                      proposal: ProposedViewSize(width: bodyWidth, height: proposal.height))
            x += bodyWidth + 8
            for index in subviews.indices where index > bodyIndex {
                subviews[index].place(at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading,
                                      proposal: ProposedViewSize(width: max(0, bounds.maxX - x), height: 0))
            }
        }
    }

    /// 气泡外观的版本号，进行高缓存的钥匙（`ChatView.prepareConversationRow`）。行高存在手机里，改了气泡周围的样子
    /// （按钮、思考框、工具行、头像……）就加一，旧对话不再按旧高度摆。10-23 第二轮补：第 62 条两轮都改了样子，原来钥匙里没有这一项。
    /// chrome-3（第三轮）：思考框和工具行加了图标位，思考正文往里缩了。
    /// chrome-4（第 63 条）：AI 问你问题那一块从工具行里拆出来，成了一张折叠卡片。
    /// chrome-5（第 66 条）：调工具的每一轮下面多一排重试 / 版本切换；没有思考的模型每批工具各自成一轮。
    /// chrome-6（第 72 条）：自己的消息下面放回复制 / 重试 / 编辑。
    /// chrome-7（第 106 条）：写完的回答，思考和工具加起来超过 3 次的，正文上面收成一行。
    /// chrome-8（第 123 条）：下面那排多一个"选择文本"，窄屏上统计那一行可能挤到第二行。
    /// chrome-9（第 71 条）：问答卡片不再收成一行，每道题一问一答两行。
    /// chrome-11（第 138 条）：被系统在后台停掉那行红字后面多一个叹号，窄屏上可能多折一行。
    /// chrome-12（第 151 条）：统计放不下时不再挤到第二行，收成 ⓘ。
    /// chrome-13（第 167 条）：做完的工具行写最后一句说明（原来写次数），可能多折一行。
    /// chrome-14（第 169 条）：工具行分两行，第一行工具名（每个带小图标），第二行说明。
    static let chromeRevision = "chrome-14"

    /// 第 337 条（12-14 用户定）：App 自动交给主 AI 的子代理汇报不显示成气泡，只显示一行小字。
    var body: some View {
        if let note = message.subagentReport, note.isReportOnly {
            SubagentReportLine(note: note)
        } else {
            bubbleBody
        }
    }

    @ViewBuilder
    private var bubbleBody: some View {
        let _ = PresentationDiagnostics.event("MessageBubble.body")
        let reasoningLayout = self.reasoningLayout
        let foldTitle = processFoldTitle(reasoningLayout)
        let foldsProcess = foldTitle != nil && !(reasoningRoundExpansion[message.processFoldKey] ?? false)
        // 助手回答按收到的宽度直接给正文定宽（`AssistantBubbleRowLayout`），用户消息照旧横排。
        let rowLayout = isUser ? AnyLayout(HStackLayout(alignment: .top, spacing: 8))
            : AnyLayout(AssistantBubbleRowLayout(showsAvatar: theme.showsAssistantAvatar))
        rowLayout {
            if isUser {
                Spacer(minLength: 36)
            } else if theme.showsAssistantAvatar {
                // 第 62 条：不用闪光星星（最典型的"AI 图标"），换成普通的对话气泡。
                Avatar(systemImage: "text.bubble", tint: Color.accentColor)
            }

            VStack(alignment: isUser ? .trailing : .leading, spacing: 7) {
                if let foldTitle {
                    ProcessFoldRow(title: foldTitle, isExpanded: !foldsProcess, anchorID: message.processFoldAnchorID,
                                   fadesIn: recentlyCompleted) {
                        toggleProcessFold(expand: foldsProcess)
                    }
                }
                // 第 106 条（10-30 用户："只折叠文字 不折叠别的"）：收起时只收字——思考、调工具前说的话、工具行、每轮的重试；
                // 图、小部件、文件卡片、问答卡片、压缩那一行（第 109 条，"不折叠"）原地照画，身份不变，点开收起不重建。
                // 收着的字点开时淡入（`processFoldTransition`）。
                if let reasoningLayout {
                    // 2026-10-03 思考按轮分开：每批工具上面放它那一轮的思考，最后一轮的放在正文上面。
                    ForEach(reasoningLayout.rounds, id: \.key) { round in
                        if !foldsProcess, round.reasoning.hasNonWhitespaceContent {
                            ReasoningDisclosure(
                                text: round.reasoning,
                                isStreaming: false,
                                sessionID: sessionID,
                                isExpanded: roundExpansionBinding(round.key),
                                sourceID: round.key,
                                sourceRevision: 0,
                                bodyHasStarted: true,
                                completedAt: message.completedAt
                            )
                            .transition(Self.processFoldTransition)
                        }
                        // 这一轮在工具之前说的话，和正文一样显示。
                        if !foldsProcess {
                            ForEach(round.segments.filter { $0.kind == .roundText }) { segment in
                                RichMessageText(
                                    messageID: segment.id,
                                    text: WidgetReference.normalized(segment.text),
                                    rendersMarkdown: true,
                                    sessionID: sessionID,
                                    isStreaming: false,
                                    sourceID: segment.id,
                                    sourceRevision: 0
                                )
                                .lineSpacing(3)
                                .modifier(MessageTextEnvironment(isUser: false, theme: theme))
                                .transition(Self.processFoldTransition)
                            }
                        }
                        let toolSegments = round.segments.filter { $0.kind != .roundText }
                        if !toolSegments.isEmpty,
                           !foldsProcess || AssistantProcessTimeline.keepsWhenFolded(toolSegments, sessionID: sessionID) {
                            AssistantProcessTimeline(segments: toolSegments, sessionID: sessionID,
                                                     foldsText: foldsProcess,
                                                     holdsLastRunOpen: isToolBatchOpen && round.key == reasoningLayout.rounds.last?.key)
                        }
                        // 第 66 条：这一轮下面的重试和这一轮的几个版本。
                        if !foldsProcess, let batch = round.batchIndex {
                            roundBar(batch)
                                .transition(Self.processFoldTransition)
                        }
                    }
                } else {
                    if !foldsProcess, !isUser, hasVisibleReasoningText(reasoningLayout) {
                        ReasoningDisclosure(
                            text: message.reasoningText,
                            isStreaming: isReasoningStreaming,
                            sessionID: sessionID,
                            isExpanded: $isReasoningExpanded,
                            sourceID: message.activeAssistantVariantID ?? message.id,
                            sourceRevision: message.streamRevision,
                            bodyHasStarted: message.text.hasNonWhitespaceContent,
                            completedAt: message.completedAt,
                            progressMessageID: message.id,
                            progressStart: 0,
                            revealing: $finalReasoningRevealing
                        )
                        .transition(Self.processFoldTransition)
                    }

                    if !isUser, !message.processSegments.isEmpty,
                       !foldsProcess || AssistantProcessTimeline.keepsWhenFolded(message.processSegments, sessionID: sessionID) {
                        AssistantProcessTimeline(segments: message.processSegments, sessionID: sessionID,
                                                 foldsText: foldsProcess, holdsLastRunOpen: isToolBatchOpen)
                    }
                }

                if !isUser, let interruptedToolRecovery {
                    InterruptedToolRecoveryCard(
                        recovery: interruptedToolRecovery,
                        segments: message.processSegments,
                        onRetry: onRetryInterruptedTool,
                        onContinue: onContinueAfterInterruptedTool
                    )
                    .id(interruptedToolRecovery.id)
                }

                if !foldsProcess, let reasoningLayout, reasoningLayout.finalReasoning.hasNonWhitespaceContent {
                    ReasoningDisclosure(
                        text: reasoningLayout.finalReasoning,
                        isStreaming: isReasoningStreaming,
                        sessionID: sessionID,
                        // 最后一轮沿用整条消息的展开状态（出思考时自动展开）。
                        isExpanded: $isReasoningExpanded,
                        sourceID: reasoningLayout.finalKey,
                        sourceRevision: message.streamRevision,
                        bodyHasStarted: message.text.hasNonWhitespaceContent,
                        completedAt: message.completedAt,
                        progressMessageID: message.id,
                        progressStart: reasoningLayout.finalStart,
                        revealing: $finalReasoningRevealing
                    )
                    // 每多一批工具换一个身份：新一轮的思考从头播放，不会被当成上一轮的续写。
                    .id(reasoningLayout.finalKey)
                    .transition(Self.processFoldTransition)
                }

                // 2026-10-03：还没有正文时不再放"正在生成..."占位字，进行中只由下面那一行提示表示。
                // 自动重试前失败的那一次（第 66 条④）不写"请求失败"，下面那行灰字写"失败 · 代码"。
                if message.activeFailureCode != nil {
                    EmptyView()
                } else if let placeholder = ModelHistoryMessagePolicy.statusPlaceholder(message) {
                    Text(placeholder)
                        .font(.caption)
                        .foregroundStyle(theme.secondaryText)
                } else if !message.text.isEmpty || answerHasWidgets && !message.isStreaming {
                    // 第 320 条：画过图的回答盯着图的记录：回答写完、图放出来时，没引用到的图接在正文最后。
                    let waitsForReasoning = !isUser && hasVisibleReasoningText(reasoningLayout) && isReasoningExpanded && !foldsProcess
                    Group {
                        if answerHasWidgets {
                            WidgetAwareAnswerText(message: message, sessionID: sessionID, waitsForReasoning: waitsForReasoning)
                        } else {
                            RichMessageText(
                                messageID: message.id,
                                text: isUser ? message.text : WidgetReference.normalized(message.text),
                                rendersMarkdown: !isUser,
                                sessionID: sessionID,
                                isStreaming: message.isStreaming,
                                sourceID: isUser ? nil : (message.activeAssistantVariantID ?? message.id),
                                sourceRevision: message.streamRevision,
                                completedAt: message.completedAt,
                                // 第 38 条：思考框展开着，正文等它放完再出；收起了就不等。
                                waitsForReasoning: waitsForReasoning
                            )
                        }
                    }
                        .lineSpacing(3)
                        .padding(.horizontal, isUser ? 13 : 0)
                        .padding(.vertical, isUser ? 10 : 0)
                        .modifier(MessageTextEnvironment(isUser: isUser, theme: theme))
                        .background {
                            if isUser {
                                UnevenRoundedRectangle(
                                    cornerRadii: .init(
                                        topLeading: 17,
                                        bottomLeading: 17,
                                        bottomTrailing: 6,
                                        topTrailing: 17
                                    ),
                                    style: .continuous
                                )
                                    .fill(theme.userBubble)
                            }
                        }
                }

                if !message.attachments.isEmpty {
                    MessageAttachmentList(attachments: message.attachments, isUser: isUser, sessionID: sessionID)
                }

                if let imageDataURL = message.imageDataURL {
                    GeneratedImageView(source: .dataURL(imageDataURL), cacheID: message.imageDataURLDigest, sessionID: sessionID)
                } else if let imageURL = message.imageURL {
                    GeneratedImageView(source: .remoteURL(imageURL), cacheID: imageURL)
                } else if message.isImageDataMissing {
                    Label("图片已丢失", systemImage: "photo.badge.exclamationmark")
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                if message.imageURL != nil || message.imageDataURL != nil {
                    ShareLink(item: imageShareItem) {
                        Label("导出图片", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(imageShareItem.isEmpty)
                    .padding(.top, 2)
                }

                if let activityText = activityText(reasoningLayout) {
                    let line = AssistantStatusLine.split(activityText)
                    let gap = statusLineBottomGap
                    StreamingActivityText(text: line.status)
                        .padding(.top, 1)
                        .padding(.bottom, line.detail == nil ? gap : 0)
                    if let detail = line.detail {
                        RetryErrorLine(text: detail, color: theme.secondaryText) {
                            retryErrorDetails = line.details ?? detail
                            isErrorDetailsPresented = true
                        }
                            .padding(.leading, ActivityRowMetrics.iconWidth + ActivityRowMetrics.spacing)
                            .padding(.bottom, gap)
                    }
                }

                if interruptedToolRecovery == nil,
                   let errorDescription = message.errorDescription {
                    VStack(alignment: .leading, spacing: 5) {
                        if let failureCode = message.activeFailureCode {
                            // 10-22 定的：重试时的错误代码用灰色小字，失败的那一次也一样。
                            Text("失败 · \(failureCode)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(theme.secondaryText)
                        } else if BackgroundStopNote.matches(errorDescription) {
                            // 第 138 条（11-01 用户："当被sys杀了时 我们不是有提示吗 …要不要加一个叹号 点开就简单告知用户 为什么 可以怎么做"）。
                            HStack(alignment: .firstTextBaseline, spacing: 4) {
                                Text(errorDescription)
                                Button {
                                    isBackgroundStopHelpPresented = true
                                } label: {
                                    Image(systemName: "exclamationmark.circle")
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("为什么停了")
                            }
                            .font(.caption)
                            .foregroundStyle(.red)
                        } else {
                            Text(APIError.sanitizedUserFacingDescription(errorDescription))
                                .font(.caption)
                                .foregroundStyle(.red)
                        }

                        if availableErrorDetails != nil {
                            Button {
                                retryErrorDetails = nil
                                isErrorDetailsPresented = true
                            } label: {
                                Label("查看详情", systemImage: "info.circle")
                            }
                            .font(.caption)
                            .buttonStyle(.plain)
                            .foregroundStyle(theme.secondaryText)
                        }
                    }
                    .padding(.top, 2)
                }

                // 10-23 第二轮（用户嫌每条消息下面一排大图标"廉价"）：回答下面三个小图标，统计小字放同一行右边，放不下才换行。
                // 自己的消息那时改成不挂按钮、长按出菜单；第 72 条（10-23 23 点用户："要不放回去吧 编辑 重试 复制都放回去吧"）
                // 又放回同样的三个小图标，靠右，有几个版本时版本切换在同一排。长按菜单第 157 条起挪到列表那一层（`PreparedMessageCell`）。
                if isUser {
                    if shouldShowMessageActions {
                        messageActions(foldsProcess: foldsProcess)
                            .padding(.top, 2)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                } else {
                    let actions = shouldShowMessageActions
                    let stats = showStats ? statsParts : nil
                    if actions || stats != nil {
                        // 第 151 条（11-02 用户："过多的话就变成一个小叹号 点开始就是具体信息 这个也可以不做小叹号 做点别的标志也行"）：
                        // 统计小字和图标一行放得下就照旧；放不下不再另起一行，只放一个 ⓘ，点开一项一行
                        // （叹号已经用在"被系统停掉"那里，第 138 条）。
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 8) {
                                if actions { messageActions(foldsProcess: foldsProcess) }
                                Spacer(minLength: 0)
                                if let stats { statsLabel(stats.joined(separator: " · ")) }
                            }
                            HStack(spacing: 8) {
                                if actions { messageActions(foldsProcess: foldsProcess) }
                                Spacer(minLength: 0)
                                if let stats { statsInfoButton(stats) }
                            }
                        }
                        .padding(.top, 2)
                    }
                }
            }
            .frame(maxWidth: 760, alignment: isUser ? .trailing : .leading)

            if !isUser {
                Spacer(minLength: 24)
            }
        }
        .sheet(isPresented: $isErrorDetailsPresented) {
            ErrorDetailsSheet(details: retryErrorDetails ?? availableErrorDetails ?? "暂无详细报错。")
        }
        .alert("为什么停了", isPresented: $isBackgroundStopHelpPresented) {
            if let openKeepAliveSettings {
                Button("去看后台与提醒") { openKeepAliveSettings() }
            }
            Button("知道了", role: .cancel) {}
        } message: {
            // 第 173 条（11-11）：定位保活拿掉了，改说常亮；11-12 第 179 条 OpenAI 后台模式也去掉了，那一点跟着删。
            Text(DeviceWording.local("iOS 一般只让切到后台的 App 再运行 30 秒左右，之后会把它暂停，正在写的回答就断了；内存小的手机停得更早。\n\n可以这样做：\n• 写完之前留在本应用里等（“回答时屏幕不锁”默认开着，屏幕不会自动锁）\n• 已经断了的这条，点下面的重试重新写"))
        }
    }

    /// 回答和自己的消息下面那排：复制、重试、编辑，图标小、颜色淡（有几个版本时前面是版本切换）。
    /// 按轮翻版本的回答（第 66 条）这里只翻最后一轮的版本，前面几轮的在各自那一轮下面。
    /// 第 305 条（12-01 用户："不知道为什么a/b不显示了"）：过程折起来时各轮下面那排不画，前面几轮的版本就哪儿都看不见了
    /// （比如以前在你那条下面点重试存下的"整轮重来"）；这时最后一轮没有别的版本，就在这里翻最早有版本的那一轮。
    private func messageActions(foldsProcess: Bool) -> some View {
        HStack(spacing: 2) {
            if let controls = roundControls {
                let round = controls.choices[controls.finalRound] != nil || !foldsProcess
                    ? controls.finalRound
                    : controls.choices.keys.min() ?? controls.finalRound
                if let choice = controls.choices[round], !message.isStreaming {
                    roundNavigator(choice, round: round,
                                   previousLabel: "上一个消息版本", nextLabel: "下一个消息版本")
                        .padding(.trailing, 6)
                }
            } else if message.canNavigateMessageVariants {
                variantNavigator
                    .padding(.trailing, 6)
            }

            CopyFeedbackButton(
                accessibilityLabel: "复制",
                normalColor: theme.secondaryText,
                frameSize: 30,
                font: .system(size: 14)
            ) {
                onCopy(message)
            }

            // 第 123 条：弹出一页，整条消息能跨段自由选（用户："只给一个选择"）。
            // 10-31 用户："选中哪一条就搞那个"——这里只出正文，思考在各自的框上选（`ReasoningDisclosure`）。
            actionButton(systemImage: "character.cursor.ibeam", label: "选择文本") {
                SelectTextPage.present(isUser ? message.text : selectableText, isMarkdown: !isUser)
            }

            actionButton(systemImage: "arrow.clockwise", label: "重试") {
                onRetry(message)
            }

            actionButton(systemImage: "pencil", label: "编辑") {
                onEdit(message)
            }
        }
    }

    private func statsLabel(_ text: String) -> some View {
        Text(text)
            .font(.caption2.monospacedDigit())
            .foregroundStyle(theme.secondaryText)
            .lineLimit(1)
    }

    /// 第 151 条：一行放不下时那个 ⓘ，点开小框里一项一行。
    private func statsInfoButton(_ parts: [String]) -> some View {
        Button {
            isStatsDetailPresented = true
        } label: {
            Image(systemName: "info.circle")
                .font(.system(size: 14))
                .foregroundStyle(theme.secondaryText)
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("回答信息")
        .accessibilityValue(parts.joined(separator: "，"))
        .popover(isPresented: $isStatsDetailPresented) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                    Text(part)
                }
            }
            .font(.footnote.monospacedDigit())
            .foregroundStyle(theme.primaryText)
            .fixedSize()
            .padding(14)
            .presentationCompactAdaptation(.popover)
        }
    }

    /// 重试、编辑能不能点：在生成、有状态的时候不能（复制随时能）。
    private var actionsAvailable: Bool {
        !message.isStreaming && message.statusText.isEmpty
    }

    private var visibleStatusText: String {
        hasRunningToolProcess ? "" : message.statusText
    }

    /// 进行中的那一行提示，任何时候最多一行（2026-10-03 用户："停下了就不要再显示生成中了"）：
    /// 有具体状态（等结果时的"正在思考"、正在重试、正在压缩上下文）就显示状态，否则在生成时显示"正在思考"或"生成中"。
    /// 工具在跑时由工具时间线自己表示；思考框标题已经写着"正在思考"时也不再另起一行。
    private func activityText(_ reasoningLayout: ReasoningRounds.Layout?) -> String? {
        if !visibleStatusText.isEmpty { return visibleStatusText }
        guard message.isStreaming, !hasRunningToolProcess else { return nil }
        // 思考框还写着"正在思考"（思考还在来，或者展开着、字还没放完，第 38 条）时不再另起一行。
        if hasVisibleReasoningText(reasoningLayout),
           isReasoningStreaming || (isReasoningExpanded && finalReasoningRevealing) { return nil }
        // 第 147 条（11-02 用户："有些不输出思考过程的模型 在正式输出正文前都应该显示思考中"）：这一轮正文还没出字
        // （每轮开始时正文清空，前几轮的话在 roundText 里）写"正在思考"，出了字才是"生成中"。
        return message.text.hasNonWhitespaceContent ? "生成中" : Self.thinkingActivityText
    }

    static let thinkingActivityText = "正在思考"

    /// 第 93 条（10-27 用户："如果没有思考过程或者隐藏了 这个时候不要理下面太近了 不然不好看"、"正在写的无所谓 只是那一个标题"）：
    /// "生成中"这类状态行是这条回答最底下的东西（下面没有报错、没有复制 / 重试那排）时，下面垫 10 点，到输入框约 19 点（56 像素，
    /// 原来约 9 点）。下面有按钮、正文在写、写完以后都不变。
    private var statusLineBottomGap: CGFloat {
#if DEBUG
        guard Self.regressionStatusLineGap else { return 0 }
#endif
        let errorShown = interruptedToolRecovery == nil && message.errorDescription != nil
        let rowBelow = shouldShowMessageActions || (showStats && statsParts != nil)
        return errorShown || rowBelow ? 0 : 10
    }
#if DEBUG
    /// 回归对照用：关掉看原来的间距。
    static var regressionStatusLineGap = true
#endif

    private var shouldShowMessageActions: Bool {
        guard message.statusText.isEmpty else {
            return false
        }
        if isUser {
            return true
        }
        let hasMessageContent = message.text.hasNonWhitespaceContent
            || message.reasoningText.hasNonWhitespaceContent
            || !message.attachments.isEmpty
            || message.imageURL != nil
            || message.imageDataURL != nil
            || message.isImageDataMissing

        if interruptedToolRecovery != nil, !hasMessageContent {
            return false
        }

        return hasMessageContent
            || message.errorDescription != nil
    }

    /// 第 334 条：一捆工具还在跑（前一条做完、后一条还没开始的空当也算）。
    private var isToolBatchOpen: Bool { message.isStreaming && message.isToolBatchRunning }

    private var hasRunningToolProcess: Bool {
        isToolBatchOpen || message.processSegments.contains {
            ($0.kind == .toolActivity || $0.kind == .compaction) && $0.status == .running
        }
    }

    private var availableErrorDetails: String? {
        if let details = message.errorDetails,
           !details.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return details
        }

        guard let description = message.errorDescription else {
            return nil
        }
        let sanitized = APIError.sanitizedUserFacingDescription(description)
        return sanitized == description ? nil : description
    }

    private var variantNavigator: some View {
        navigator(
            index: message.messageVariantDisplayIndex,
            count: message.messageVariantCount,
            previousLabel: "上一个消息版本",
            nextLabel: "下一个消息版本",
            anchor: navigatorAnchorID(round: 0),
            onPrevious: { onPreviousVariant(message) },
            onNext: { onNextVariant(message) }
        )
    }

    /// 第 305 条：切换钮的阅读记号。每排一个（按第几轮变出来，0 是不分轮的那个），点了先钉住它。
    private func navigatorAnchorID(round: Int) -> UUID {
        message.id.derivedAnchorID(0x80 | UInt8(truncatingIfNeeded: round & 0x3F))
    }

    /// 第 66 条：某一轮的几个版本（最下面那排翻最后一轮的也用它）。
    private func roundNavigator(
        _ choice: AnswerRoundControls.Choice,
        round: Int,
        previousLabel: String = "这一轮的上一个版本",
        nextLabel: String = "这一轮的下一个版本"
    ) -> some View {
        navigator(
            index: choice.index,
            count: choice.count,
            previousLabel: previousLabel,
            nextLabel: nextLabel,
            anchor: navigatorAnchorID(round: round),
            onPrevious: { onSelectRoundVariant(message, round, -1) },
            onNext: { onSelectRoundVariant(message, round, 1) }
        )
    }

    /// 第 305 条：点了切换，这一排钉在屏幕上不动（`pinAnchor`，和思考框开合一样）：回答下面那排翻版本时，
    /// 换上的版本从最下面开始看；你那条下面那排翻时，你那条不动。版本缓存里没有时要先量块高再换，钉得久一点。
    private func navigator(
        index: Int,
        count: Int,
        previousLabel: String,
        nextLabel: String,
        anchor: UUID,
        onPrevious: @escaping () -> Void,
        onNext: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 8) {
            Button {
                scrollController?.pinAnchor(anchor, duration: 1.5)
                onPrevious()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.callout.weight(.semibold))
            }
            .buttonStyle(.plain)
            .disabled(message.isStreaming || index == 0)
            .accessibilityLabel(previousLabel)

            Text("\(index + 1) / \(count)")
                .font(.callout.monospacedDigit().weight(.semibold))
                .foregroundStyle(theme.secondaryText)
                .frame(minWidth: 46)

            Button {
                scrollController?.pinAnchor(anchor, duration: 1.5)
                onNext()
            } label: {
                Image(systemName: "chevron.right")
                    .font(.callout.weight(.semibold))
            }
            .buttonStyle(.plain)
            .disabled(message.isStreaming || index + 1 >= count)
            .accessibilityLabel(nextLabel)
        }
        .background(ChatReadingAnchorMarker(id: anchor))
    }

    /// 第 66 条：调工具的那一轮下面一小排：这一轮的几个版本（有两个以上才有）、从这一轮重试（浏览器那几轮没有）。
    /// 正在写、有状态时不显示。
    @ViewBuilder
    private func roundBar(_ round: Int) -> some View {
        if let controls = roundControls, !message.isStreaming, message.statusText.isEmpty {
            let choice = controls.choices[round]
            let canRetry = controls.retryableRounds.contains(round)
            if choice != nil || canRetry {
                HStack(spacing: 2) {
                    if let choice {
                        roundNavigator(choice, round: round)
                            .padding(.trailing, 6)
                    }
                    if canRetry {
                        actionButton(systemImage: "arrow.clockwise", label: "从这一轮重试") {
                            onRetryRound(message, round)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private func actionButton(systemImage: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 14))
                .foregroundStyle(theme.secondaryText)
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!actionsAvailable)
        .accessibilityLabel(label)
    }

    private var selectableText: String {
        Self.selectableText(of: message)
    }

    /// 选择文本页里回答的正文：每一轮调工具前说的话、最后的回答，按出现的先后；不含工具那几行。
    /// 第 157 条起长按菜单的"选择"也用它（`ChatView.messageMenu`）。
    static func selectableText(of message: ChatMessage) -> String {
        let rounds = message.processSegments.filter { $0.kind == .roundText }.map(\.text)
        // 第 320 条：画图引用换成"[图：标题]"。
        return (rounds + [message.text])
            .map(WidgetReference.plainText)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .joined(separator: "\n\n")
    }

    /// 第 320 条：这条回答画过图（工具做完的 run_javascript）。
    private var answerHasWidgets: Bool {
        !isUser && !message.widgetCallIDs.isEmpty
    }

    /// 第 320 条：回答正文交给排版的原文。画图引用单独一行时补好空行（写到下一段图就出来）；回答写完后，
    /// 给过引用、正文里却没写到的图按画的先后接在最后（用户定"放在回答最下面，等字放完再出"——接在原文最后，字放完才轮到它）。
    /// 显示和打开对话前的准备（`RichTextPresentationPreparation.prepare`）用同一份。
    static func answerDisplayText(of message: ChatMessage, sessionID: UUID) -> String {
        guard message.role == .assistant else { return message.text }
        let text = WidgetReference.normalized(message.text)
        let callIDs = message.widgetCallIDs
        guard !message.isStreaming, !callIDs.isEmpty else { return text }
        // 只认正式回答里的引用：调工具前说的话（过程）步骤多了会收起来，写在那里的图收起时看不见，所以那种照样在最后补一张。
        // 12-10 补漏：只认真的显示成图的（表格格子、标题行、代码块里的不算，那里出不了图）。
        let rest = JSWidgetStore.shared.unreferencedWidgets(sessionID: sessionID, callIDs: callIDs,
                                                            referenced: WidgetReference.shownCallIDs(in: text))
        guard !rest.isEmpty else { return text }
        let tail = rest.map { WidgetReference.markdown(title: $0.title, callID: $0.callID) }.joined(separator: "\n\n")
        return text.isEmpty ? tail : text + "\n\n" + tail
    }

    private var imageShareItem: String {
        message.imageURL ?? message.imageDataURL ?? ""
    }

    private var trimmedReasoningText: String {
        message.reasoningText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 第 106 条（10-29 用户："当输出结束了 部分可以设置一个折叠动画 折叠起来"；10-30："我建议总和大于3才折叠"）：
    /// 写完的回答（最后一轮思考也在屏幕上放完了），思考次数加执行工具次数大于 3 时，正文上面的思考、工具行、调工具前说的话、
    /// 每轮下面的重试收成一行"思考 N 次 · 执行工具 N 次"，点开照旧。写的时候照常一行行出。
    /// 10-30 用户："只折叠文字 不折叠别的"——图、小部件、文件卡片、问答卡片、压缩那一行不收（见 `body`）。
    /// 开合记在展开表里（`ChatMessage.processFoldKey`），没记的收着；中断后的"重试 / 继续"卡片在外面，不收。
    private func processFoldTitle(_ reasoningLayout: ReasoningRounds.Layout?) -> String? {
        guard !isUser, !message.isStreaming, !finalReasoningRevealing else { return nil }
        let thinking: Int
        if let reasoningLayout {
            thinking = reasoningLayout.rounds.filter { $0.reasoning.hasNonWhitespaceContent }.count
                + (reasoningLayout.finalReasoning.hasNonWhitespaceContent ? 1 : 0)
        } else {
            thinking = message.reasoningText.hasNonWhitespaceContent ? 1 : 0
        }
        let tools = message.processSegments.filter { $0.kind == .toolActivity }.count
        guard Self.foldsProcess(thinking: thinking, tools: tools) else { return nil }
        return Self.processFoldTitle(thinking: thinking, tools: tools)
    }

    static func foldsProcess(thinking: Int, tools: Int) -> Bool {
        thinking + tools > 3
    }

    /// 是 0 的那项不写（10-29 用户定："思考n次 执行工具n次"）。
    static func processFoldTitle(thinking: Int, tools: Int) -> String {
        [thinking > 0 ? "思考 \(thinking) 次" : nil, tools > 0 ? "执行工具 \(tools) 次" : nil]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    /// 展开时过程行淡入；收起时直接拿掉（淡出的会和已经变矮的行叠在一起）。行高只变一次，列表照常一次提交。
    static let processFoldTransition = AnyTransition.asymmetric(insertion: .opacity, removal: .identity)

    /// 刚写完（1.5 秒内）：收起的那一行淡入，算是"折起来"的动画；以前写完的回答滑进屏幕时不再播。
    private var recentlyCompleted: Bool {
        guard !reduceMotion, let completedAt = message.completedAt else { return false }
        return Date().timeIntervalSince(completedAt) < 1.5
    }

    /// 点那一行开合：这一行钉在屏幕上不动（和思考框一样，`pinAnchor`），展开时过程行淡入。
    private func toggleProcessFold(expand: Bool) {
        scrollController?.pinAnchor(message.processFoldAnchorID)
        withAnimation(expand && !reduceMotion ? .easeOut(duration: 0.2) : nil) {
            onReasoningRoundExpansion(message.processFoldKey, expand)
        }
    }

    /// 分轮显示时这里只看最后一轮（正文那一轮）的思考：它决定"正在思考"框和下面那一行进行中提示。
    /// 用 body 里已经算好的分轮结果（2026-10-05：原来进行中提示那里又切了一遍，每次重算气泡切两遍）。
    private func hasVisibleReasoningText(_ reasoningLayout: ReasoningRounds.Layout?) -> Bool {
        if let reasoningLayout {
            return reasoningLayout.finalReasoning.hasNonWhitespaceContent
        }
        return message.reasoningText.hasNonWhitespaceContent
    }

    /// 回答里记过分轮记号才有值；老记录、用户消息都是 nil，思考照旧整块放在最上面。
    private var reasoningLayout: ReasoningRounds.Layout? {
        guard !isUser else { return nil }
        return ReasoningRounds.layout(reasoning: message.reasoningText, segments: message.processSegments)
    }

    /// 第 62 条（10-23 用户："自动折叠非最后一个的思考"）：前几轮没点过的一律收着，不再跟着最后一轮开合。
    private func roundExpansionBinding(_ key: UUID) -> Binding<Bool> {
        Binding {
            reasoningRoundExpansion[key] ?? false
        } set: { expanded in
            onReasoningRoundExpansion(key, expanded)
        }
    }

    /// Most providers finish their reasoning channel before emitting answer
    /// text. Treat that transition as the end of the visible thinking phase
    /// even though the enclosing assistant message is still streaming.
    private var isReasoningStreaming: Bool {
        message.isStreaming && !message.text.hasNonWhitespaceContent
    }

    /// 回答下面那行统计的各项（第 151 条：一行放不下时点 ⓘ 一项一行看）。
    private var statsParts: [String]? {
        guard message.role == .assistant,
              !message.isStreaming,
              message.errorDescription == nil,
              let completedAt = message.completedAt else {
            return nil
        }

        let duration = max(0, completedAt.timeIntervalSince(responseStartedAt))
        var parts: [String] = []

        for item in MessageStatItem.allCases where statItems.contains(item) {
            switch item {
            case .completionTime:
                parts.append(completedAt.formatted(date: .omitted, time: .shortened))
            case .responseDuration:
                parts.append(formatDuration(duration))
            case .tokenUsage:
                if let contextTokenCount = message.contextTokenCount {
                    parts.append("上下文 \(contextTokenCount.formatted()) tokens")
                } else {
                    parts.append("上下文 Token —")
                }
            case .inputTokenUsage:
                if let inputTokenCount = message.inputTokenCount {
                    parts.append("输入 \(inputTokenCount.formatted())")
                } else {
                    parts.append("输入 —")
                }
            case .outputTokenUsage:
                if let outputTokenCount = message.outputTokenCount {
                    parts.append("输出 \(outputTokenCount.formatted())")
                } else {
                    parts.append("输出 —")
                }
            case .conversationTokenUsage:
                parts.append(conversationTokenCount > 0 ? "会话 \(conversationTokenCount.formatted()) tokens" : "会话 Token —")
            case .outputSpeed:
                if let outputTokenCount = message.outputTokenCount, duration > 0 {
                    parts.append("\(formatTokenRate(Double(outputTokenCount) / duration)) tok/s")
                } else {
                    parts.append("速度 —")
                }
            case .replyCharacterCount:
                parts.append("回复 \(message.text.count.formatted()) 字")
            case .reasoningCharacterCount:
                parts.append("思考 \(trimmedReasoningText.count.formatted()) 字")
            case .toolCallCount:
                let count = message.processSegments.filter { $0.kind == .toolActivity }.count
                parts.append("工具 \(count.formatted()) 次")
            }
        }

        return parts.isEmpty ? nil : parts
    }

    private var responseStartedAt: Date {
        guard message.role == .assistant,
              message.assistantVariants.indices.contains(message.assistantVariantDisplayIndex) else {
            return message.createdAt
        }
        return message.assistantVariants[message.assistantVariantDisplayIndex].createdAt
    }

    private func formatDuration(_ seconds: TimeInterval) -> String {
        if seconds < 1 {
            return "<1s"
        }
        if seconds < 60 {
            return "\(Int(seconds.rounded()))s"
        }

        let minutes = Int(seconds) / 60
        let remainingSeconds = Int(seconds) % 60
        return "\(minutes)m \(remainingSeconds)s"
    }

    private func formatTokenRate(_ rate: Double) -> String {
        if rate < 10 {
            return rate.formatted(.number.precision(.fractionLength(1)))
        }
        return rate.formatted(.number.precision(.fractionLength(0)))
    }
}

/// 第 164 条（11-03 用户："就放一行 满了就不展示 改成一个i符号 点开就知道什么报错"）："正在重试"下面那行报错：
/// 放得下就整行显示；放不下截断，末尾一个 ⓘ，点开看原始报错。
struct RetryErrorLine: View {
    let text: String
    let color: Color
    let showDetails: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            Text(text)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            HStack(spacing: 4) {
                Text(text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Button(action: showDetails) {
                    Image(systemName: "info.circle")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("查看原始报错")
            }
        }
        .font(.caption2.monospacedDigit())
        .foregroundStyle(color)
    }
}

/// Thinking is literal text; only the outer conversation owns scrolling.
/// 进行中的状态文字（生成中、正在思考、正在重试…）：前面一个小点阵在走，字不动。
/// 10-23 第三轮：原来是一道亮光从左往右扫过字（Claude、Codex 都是这个做法，用户说不要照抄），换成点阵；
/// 点阵的动画在 Core Animation 里跑，不占主线程（`DotMatrixSpinner`）。
/// 10-31：正在写回答（"生成中"）时换成笔在纸上写的小图（`ToolActivityIcon`），别的状态（重试、压缩……）照旧点阵。
/// 第 147 条：还没出正文的"正在思考"用思考框那个图标。
private struct StreamingActivityText: View {
    let text: String
    @Environment(\.appThemeStyle) private var theme

    var body: some View {
        HStack(spacing: ActivityRowMetrics.spacing) {
            Group {
                if text == "生成中" {
                    ToolActivityIcon(kind: .writing, label: text)
                } else if text == MessageBubble.thinkingActivityText {
                    ToolActivityIcon(kind: .thinking, label: text)
                } else {
                    DotMatrixSpinner(color: theme.primaryText, label: text)
                }
            }
            .frame(width: ActivityRowMetrics.iconWidth, height: 14)
            Text(text)
                .font(.caption)
                .foregroundStyle(theme.secondaryText)
                .lineLimit(1)
                .fixedSize()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }
}

/// 思考原文连同它的身份一起往下传，判断"变没变"不再逐字比（2026-10-05）。
///
/// 界面框架每次更新都会把各层视图的输入和上一次比，决定要不要重画；原来输入里直接放着整段原文，
/// 一次更新要逐字比好几遍（出字时原文还是从 NSMutableString 复制来的桥接字符串，逐字最慢）。
/// 模拟器端到端尺子 + 主线程采样：写到 12 万字时，主线程一半时间花在这几遍比较上。
///
/// 这里先比身份和长度（取现成的长度，不从头数，见 `ReasoningRounds.CheapLength`）：出字时每口都变长，
/// 当场判定"变了"；长度一样再比原文——出正文时思考没变，拿到的是同一份字符串，比较当场返回"没变"。
/// 前几轮思考的切片由 `ReasoningRounds` 交回同一份字符串，同理。
private struct ReasoningSource: Equatable {
    let text: String
    let sourceID: UUID
    let revision: Int
    let length: ReasoningRounds.CheapLength

    init(text: String, sourceID: UUID, revision: Int) {
        self.text = text
        self.sourceID = sourceID
        self.revision = revision
        length = ReasoningRounds.CheapLength(of: text)
    }

    /// 版本号不参与：出正文时整条消息的版本号每口都加一，但思考没变，不该当成变了。
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.sourceID == rhs.sourceID && lhs.length.mayMatch(rhs.length) && lhs.text == rhs.text
    }
}

/// 第 177 条（2026-11-10 用户："关于思考内容展开 这个跟随上次的选择 上次最终是折叠 本次就折叠 反之打开"）：
/// 新回答开始思考时，思考框自动展开还是收着，跟着上次。用户在**最新那条回答**的思考框上点开、收起就记下
/// （`ChatView.reasoningExpandedBinding`），点老回答的不算；所有对话共用一个，存盘，重开 App 也记得。从没点过 = 展开（和以前一样）。
@MainActor
enum ReasoningExpansionPreference {
    static let key = "reasoning.expandsNewThinking"

    static var expandsNewThinking: Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }

    static func record(_ expanded: Bool) {
        guard expandsNewThinking != expanded else { return }
        UserDefaults.standard.set(expanded, forKey: key)
    }
}

private struct ReasoningDisclosure: View {
    let source: ReasoningSource
    let isStreaming: Bool
    let sessionID: UUID
    @Binding var isExpanded: Bool
    /// 正文是否已经出现第一个非空白字符。默认 false，既有调用点（含测试）
    /// 不必改动，行为与加这个参数之前完全一致。
    var bodyHasStarted: Bool = false
    /// 见 `isRecentlyCompletedLiveAnswer`。
    var completedAt: Date? = nil
    /// 第 38、39 条：最后一轮（或不分轮时整块）的框才有，见 `StreamingRevealProgress`。
    var progressMessageID: UUID? = nil
    var progressStart = 0
    /// 第 38 条：里面还有没放完的字。标题等放完才从"正在思考"换成"思考内容"；外面那一行"生成中"也等它。
    var revealing: Binding<Bool>? = nil
    @Environment(\.appThemeStyle) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.chatScrollController) private var scrollController
    @State private var hasUserControlledExpansion = false

    /// 参数和原来的逐项初始化一致，调用点不用改；原文、身份、版本号收进 `source`。
    init(text: String, isStreaming: Bool, sessionID: UUID, isExpanded: Binding<Bool>,
         sourceID: UUID, sourceRevision: Int, bodyHasStarted: Bool = false, completedAt: Date? = nil,
         progressMessageID: UUID? = nil, progressStart: Int = 0, revealing: Binding<Bool>? = nil) {
        source = ReasoningSource(text: text, sourceID: sourceID, revision: sourceRevision)
        self.isStreaming = isStreaming
        self.sessionID = sessionID
        _isExpanded = isExpanded
        self.bodyHasStarted = bodyHasStarted
        self.completedAt = completedAt
        self.progressMessageID = progressMessageID
        self.progressStart = progressStart
        self.revealing = revealing
    }

    /// 标题还写"正在思考"：思考还在来，或者展开着、字还没放完。
    private var showsThinking: Bool {
        isStreaming || (isExpanded && revealing?.wrappedValue == true)
    }

    var text: String { source.text }
    var sourceID: UUID { source.sourceID }

    /// 第 62 条：框顶上（标题行）和底下（"收起思考"）各一条阅读记号，点哪头开合，哪头在屏幕上不动。
    /// 由框的身份固定变出来：行被重建后还是同一个，列表按它找得回来。
    private var topAnchorID: UUID { sourceID.derivedAnchorID(0x3C) }
    private var endAnchorID: UUID { sourceID.derivedAnchorID(0xC3) }

    /// 2026-10-23 第 62 条改样子：不再是灰底框，标题一行小字，展开后左边一道细线、底下一个"收起思考"
    /// （用户："顶部底部都有折叠思考这个东西"）。思考照旧纯文本、完整展开，不设高度上限（技术原则第 20 条）。
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Button {
                    toggle(keeping: topAnchorID)
                } label: {
                    // 10-23 第三轮：和工具行对齐——行首图标位进行中是点阵、想完了是勾，后面是字（"思考内容"四个字不改，用户定的）。
                    HStack(spacing: ActivityRowMetrics.spacing) {
                        ActivityStatusIcon(isRunning: showsThinking, label: "正在思考", kind: .thinking)
                        Text(showsThinking ? "正在思考" : "思考内容")
                            .font(.caption)
                            // 第 110 条：正在思考时字轻轻呼吸。
                            .breathing(showsThinking)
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
                .accessibilityLabel(isExpanded ? "收起思考内容" : "展开思考内容")
                // 第 123 条（10-31 用户："我选择的是一个思考 就只包括本条思考（一整个）"）：展开着、放完了，
                // 标题行右边一个"选择"，弹出的页里只有这一框的整条思考。和标题同字号同上下留白，行高不变。
                if isExpanded, !showsThinking {
                    Button {
                        SelectTextPage.present(text, isMarkdown: false, title: "选择思考")
                    } label: {
                        Text("选择")
                            .font(.caption)
                            .foregroundStyle(theme.secondaryText)
                            .padding(.vertical, 5)
                            .padding(.leading, 12)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("选择这条思考")
                }
            }
            .background(ChatReadingAnchorMarker(id: topAnchorID))
            if isExpanded {
                StreamingReasoningPlainText(source: source, isStreaming: isStreaming, sessionID: sessionID,
                    color: UIColor(theme.secondaryText), animatesAppend: !reduceMotion,
                    bodyHasStarted: bodyHasStarted, completedAt: completedAt,
                    progressMessageID: progressMessageID, progressStart: progressStart,
                    revealsLatestOnAppear: hasUserControlledExpansion && isStreaming,
                    revealing: revealing)
                // 细线落在图标位正中，字和标题的字对齐，看着是从标题那个点垂下来的。
                .padding(.leading, ActivityRowMetrics.iconWidth + ActivityRowMetrics.spacing)
                .padding(.vertical, 3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(ChatReadingAnchorMarker(id: sourceID))
                .overlay(alignment: .leading) {
                    Capsule().fill(theme.border).frame(width: 1.5)
                        .padding(.leading, ActivityRowMetrics.iconWidth / 2 - 0.75)
                }
                Button {
                    toggle(keeping: endAnchorID)
                } label: {
                    HStack(spacing: ActivityRowMetrics.spacing) {
                        Image(systemName: "chevron.up")
                            .font(.caption2.weight(.semibold))
                            .frame(width: ActivityRowMetrics.iconWidth)
                        Text("收起思考")
                            .font(.caption)
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(theme.secondaryText)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("收起思考内容")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) {
            ChatReadingAnchorMarker(id: endAnchorID).frame(height: 1)
        }
        .onAppear {
            if isStreaming, !hasUserControlledExpansion, ReasoningExpansionPreference.expandsNewThinking { isExpanded = true }
        }
        .onChange(of: isStreaming) { _, streaming in
            if streaming, !hasUserControlledExpansion, ReasoningExpansionPreference.expandsNewThinking { isExpanded = true }
        }
    }

    private func toggle(keeping anchor: UUID) {
        hasUserControlledExpansion = true
        scrollController?.pinAnchor(anchor)
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { isExpanded.toggle() }
    }
}

extension ChatMessage {
    /// 第 106 条：回答写完后过程行收成的那一行，开合记在展开表的哪个键上（和思考框、问答卡片共用一张表）。
    /// 由消息 id 固定变出来，和思考框（段或版本的 id、0x3C / 0xC3）、问答卡片（段 id 变 0x69）的键不撞。
    var processFoldKey: UUID { id.derivedAnchorID(0x6A) }
    /// 那一行的阅读记号：点开合时钉住它，这一行在屏幕上不动。
    var processFoldAnchorID: UUID { id.derivedAnchorID(0x6B) }
}

extension UUID {
    /// 同一块内容上再要一个阅读记号时，由它的身份固定变出来（同一个输入每次一样）。
    /// 改的字节和 `ReasoningRounds.layout` 变最后一轮身份的那两个不同，不会撞上。
    func derivedAnchorID(_ salt: UInt8) -> UUID {
        var value = uuid
        value.1 ^= salt
        value.14 ^= salt
        return UUID(uuid: value)
    }
}

/// Plain text only. Network completion does not bypass the visible cursor.
private struct StreamingReasoningPlainText: View {
    /// 原文连同身份一起存（见 `ReasoningSource`）：框架比较本视图的输入、`onChange` 判断变没变，都不再逐字比。
    let source: ReasoningSource
    let isStreaming: Bool
    /// 第 119 条：哪个对话的思考（思考块的内存额度按对话算，正在看的对话优先）。
    var sessionID: UUID? = nil
    let color: UIColor
    let animatesAppend: Bool
    /// 见 `ReasoningDisclosure.bodyHasStarted`。默认值写在下面的 `init` 里。
    var bodyHasStarted: Bool = false
    /// 见 `isRecentlyCompletedLiveAnswer`。默认值写在下面的 `init` 里。
    var completedAt: Date? = nil
    /// 第 38、39 条：这是哪条回答最后一轮的思考框，这一轮在整段思考里从第几个 UTF-16 开始。前面几轮的框不登记。
    var progressMessageID: UUID? = nil
    var progressStart = 0
    /// 第 38 条：用户自己展开的（正在思考时收起又展开）：直接显示到最新，后面的接着打，不从头再放。
    var revealsLatestOnAppear = false
    /// 第 38 条：思考那一段结束以后还有没放完的字（思考框标题等放完才换成"思考内容"）。思考还在来时不报，
    /// 免得每两口之间追平一下就来回改外面的状态。
    var revealing: Binding<Bool>? = nil
    @StateObject private var model = StreamingRevealModel()
    @Environment(\.chatPresentationActivity) private var presentationActivity
    /// 第 41 条：正在写的那一行看不见时也照常算，这时消失不停表。
    @Environment(\.liveRowKeepAlive) private var keepAlive
    /// 只交新增 + 按段封存（2026-10-01）：已显示的全文只存在这里，每口只把“这一截”和“追加/整段换掉”
    /// 交下去；写完的段封存成只读块，系统每口只排当前这一段。`blocksRevision` 让本视图在内容变化时重算 body。
    @StateObject private var blocks: PlainTextBlocks
    @State private var blocksRevision: UInt64 = 0
    /// 第 119 条：写好的块后来才量准、高度变了时加一，让 SwiftUI 重新问思考有多高。
    @State private var frozenHeightRevision: UInt64 = 0
    @State private var publishedCount = 0
    @State private var generation: UInt64 = 0
    @State private var mutation: UInt64 = 0
    /// 相位切换的“立即整段揭示”只做一次，且只用于正文已开始之后才挂载本视图的
    /// 情形（滚动回收、切回会话）。闩上之后供应商继续追加 reasoning 仍按正常节奏播放。
    @State private var hasFastForwardedForBody = false
    /// 建出来时已经整段放好（见 `init`）。之后第一口发布要按"整段换掉"算（内容相同不换代）；
    /// 按"接在后面"算的话，同一段会接成两遍（模拟器实测这一行从 644 长到 1084）。
    @State private var seededWhole: Bool

    /// 第一次排版就要有字（2026-10-03，用户报"结束问答时高频上下跳"）。
    ///
    /// 格子被复用时本视图会整个重建。原来字要等 `onAppear` 的 `publish()` 才放进去，第一次排版按空框量高，
    /// 行高少了整段思考并被列表提交；下一帧字到了又长回去。这一行因此滑出、滑回可视区，再被重建，来回循环。
    /// `onAppear` 那一口会整段揭示的情形（条件与下面 `onAppear` 里的一致：新建时模型还没收到过源、
    /// 也还没快进过），建出来时就先把整段放好；`onAppear` 再发布同样的内容时，`PlainTextBlocks.replace`
    /// 内容相同不换代。正在思考、或刚结束 3 秒内还要接着播放的，照旧从空开始。
    init(text: String, isStreaming: Bool, sourceID: UUID, sourceRevision: Int, color: UIColor,
         animatesAppend: Bool, bodyHasStarted: Bool = false, completedAt: Date? = nil) {
        self.init(source: ReasoningSource(text: text, sourceID: sourceID, revision: sourceRevision),
                  isStreaming: isStreaming, color: color, animatesAppend: animatesAppend,
                  bodyHasStarted: bodyHasStarted, completedAt: completedAt)
    }

    init(source: ReasoningSource, isStreaming: Bool, sessionID: UUID? = nil, color: UIColor,
         animatesAppend: Bool, bodyHasStarted: Bool = false, completedAt: Date? = nil,
         progressMessageID: UUID? = nil, progressStart: Int = 0, revealsLatestOnAppear: Bool = false,
         revealing: Binding<Bool>? = nil) {
        self.source = source
        let text = source.text
        self.isStreaming = isStreaming
        self.sessionID = sessionID
        self.color = color
        self.animatesAppend = animatesAppend
        self.bodyHasStarted = bodyHasStarted
        self.completedAt = completedAt
        self.progressMessageID = progressMessageID
        self.progressStart = progressStart
        self.revealsLatestOnAppear = revealsLatestOnAppear
        self.revealing = revealing
        let revealsWholeOnAppear = (!isStreaming && !isRecentlyCompletedLiveAnswer(completedAt)) || bodyHasStarted
            || revealsLatestOnAppear
        _seededWhole = State(initialValue: revealsWholeOnAppear)
        _blocks = StateObject(wrappedValue: {
            let blocks = PlainTextBlocks()
            if revealsWholeOnAppear { blocks.replace(with: text) }
            return blocks
        }())
    }

    var body: some View {
        PlainTextBlocksView(blocks: blocks, revision: blocksRevision,
            font: .preferredFont(forTextStyle: .callout), color: color, animatesAppend: animatesAppend,
            sessionID: sessionID, heightRevision: frozenHeightRevision,
            onHeightsChanged: { [revision = $frozenHeightRevision] in revision.wrappedValue &+= 1 })
        .onAppear {
            model.observePresentationActivity(presentationActivity)
            if let progressMessageID {
                StreamingRevealProgress.noteReasoning(model, messageID: progressMessageID, start: progressStart)
            }
            updateSource(immediate: (!isStreaming && !model.hasReceivedSource
                && !isRecentlyCompletedLiveAnswer(completedAt))
                || (bodyHasStarted && !hasFastForwardedForBody)
                || (revealsLatestOnAppear && !model.hasReceivedSource))
            if bodyHasStarted { hasFastForwardedForBody = true }
            publish()
        }
        // 同一身份下原文变了才在这里更新；换了身份交给下面那条（它先清"已快进"再更新），不重复更新。
        .onChange(of: source) { old, new in
            if old.sourceID == new.sourceID { updateSource() }
        }
        .onChange(of: sourceID) { _, _ in
            // 换了消息版本：整条流重新开始，相位切换要能再触发一次。
            hasFastForwardedForBody = false
            // 第 305 条：翻到的版本已经写完，整段直接出，不再重放。
            updateSource(immediate: !isStreaming)
        }
        .onChange(of: isStreaming) { _, _ in updateSource() }
        // 正文首字到达 = 思考阶段结束。把思考的播放游标一次性补完，
        // 否则用户会看到"上面还在打字、下面也开始打字"。
        //
        // 触发条件**不能**写成 `!isStreaming`：那是网络 EOF，既有不变量要求
        // 已挂载的字面播放游标继续自然放完（回归里的
        // `reasoning EOF keeps the already-mounted literal playback cursor`）。
        // `bodyHasStarted` 是一次真正的相位切换，与 EOF 是两回事。
        .onChange(of: bodyHasStarted) { _, started in
            guard started, !hasFastForwardedForBody else { return }
            hasFastForwardedForBody = true
            // 只把最新 source 喂进去。剩余思考交给常规积压追赶平滑加速放完
            // （backlog / 1.5s + 0.6s 低通 + 1.5× 爬升钳位），**不再**强制 0.25 秒
            // 排空：那会绕过爬升钳位和低通，积压长时一口交出几百字、单次行高提交
            // 实测到 +882pt，远超同帧贴底预算而改走滑行 —— 用户报的“先凸出一块、
            // 然后才向下滑”在思考侧就是这么来的。
            updateSource()
            publish()
        }
        // 直接发布：发布时机由 `StreamingRevealModel` 的字符闸门（每口 4~24 字、
        // 频率 ≤30Hz）决定。这里原先还压着一道 100ms 的 Task.sleep，睡醒后把这段
        // 时间已揭示的字一次性交出去，等于把三四口合成一口（实测提交间隔
        // 130~280ms、单次长高 63~352pt），字符闸门形同虚设。
        .onChange(of: model.presentation) { _, _ in publish() }
        .onDisappear {
            if keepAlive?.isOn != true { model.stop() }
            reportRevealing(false)
        }
    }

    private var text: String { source.text }
    private var sourceID: UUID { source.sourceID }

    private func reportRevealing(_ value: Bool) {
        if let revealing, revealing.wrappedValue != value { revealing.wrappedValue = value }
    }

    private func updateSource(immediate: Bool = false) {
        model.update(target: source.text, isFinishing: !isStreaming, revealsImmediately: immediate,
                     sourceID: source.sourceID, sourceRevision: source.revision)
    }

    private func publish() {
        let value = model.presentation
        reportRevealing(!isStreaming && model.hasReceivedSource && !value.isPlaybackComplete)
        // 先放好整段以后，显示模型还没真正发布过，拿到的就是它建出来时的空占位：聊天显示暂停时
        //（切到别的 App 刚回来、设置盖住聊天）`publishVisibleBuffer` 只记下"待发布"。照空占位"整段换掉"
        // 会把放好的字清空，显示恢复后才回来（模拟器实测 357 → 0 → 357）。先不动，等它真正发布了再按整段对一遍。
        if seededWhole, value == .empty { return }
        let replaces = seededWhole || generation != value.generation || mutation != value.sourceMutationRevision
            || publishedCount > value.displayedCharacterCount
        let start = replaces ? 0 : publishedCount
        guard let delta = model.displayedSourceDelta(from: start, to: value.displayedCharacterCount) else { return }
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction) {
            if replaces { blocks.replace(with: delta) } else { blocks.append(delta) }
            blocksRevision = blocks.revision
            publishedCount = value.displayedCharacterCount
            generation = value.generation; mutation = value.sourceMutationRevision
            if seededWhole { seededWhole = false }
        }
    }
}

/// Answer Markdown retains a closed prefix and a single literal active tail.
private struct StreamingMarkdownPresentationBody: View {
    let streamID: UUID
    @ObservedObject var model: StreamingRevealModel
    let sessionID: UUID
    let foregroundColor: Color
    let sourceIsFinishing: Bool
    var completionIdentity: CompletedMarkdownIdentity? = nil
    var initialCompletedSource: String? = nil

    /// The view publishes only a cursor. The parser owns the append-only
    /// pending tail, so no growing String is retained in SwiftUI state.
    @State private var publishedGeneration: UInt64 = 0
    @State private var publishedCharacterCount = 0
    /// A source mutation can preserve the visible Character count (for
    /// example `e` becoming `e\u{301}`, or a ZWJ/variation selector completing
    /// an already released grapheme). Keep this revision in the same atomic
    /// publication as the cursor so the child parser never receives a newer
    /// mutation paired with an older displayed source window.
    @State private var publishedSourceMutationRevision: UInt64 = 0

    var body: some View {
        let presentation = model.presentation
        let renderedGeneration = presentation.generation
        let generationIsPublished = publishedGeneration == renderedGeneration
        // Keep handing the old cursor to the mounted parser until the new
        // generation has crossed the SwiftUI state boundary. The parser has a
        // generation lease and retains its old surface while the replacement
        // is parsed; publishing a zero cursor here would queue an empty
        // replacement and create a black frame.
        let renderedGenerationForParser = generationIsPublished
            ? renderedGeneration
            : publishedGeneration
        let renderedCharacterCount = generationIsPublished
            ? min(
                publishedCharacterCount,
                presentation.displayedCharacterCount
            )
            : publishedCharacterCount
        let renderedSourceMutationRevision = generationIsPublished
            ? min(
                publishedSourceMutationRevision,
                presentation.sourceMutationRevision
            )
            : publishedSourceMutationRevision
        let publicationIsCurrent = generationIsPublished
            && publishedCharacterCount == presentation.displayedCharacterCount
            && publishedSourceMutationRevision == presentation.sourceMutationRevision
        // Completion is the only point at which a contiguous full source is
        // needed. Playback has drained the fade queue here, so this snapshot
        // no longer aliases a String that will be appended on a later tick.
        let completionSource = sourceIsFinishing
            && model.hasReceivedSource
            && presentation.isPlaybackComplete
            && publicationIsCurrent
            ? model.stableSourceSnapshot()
            : nil

        // One active Markdown block has exactly one vertical layout owner. The
        // parser receives cursor advances and appends the corresponding delta
        // to its own pending tail; historical blocks remain mounted there.
        StreamingMarkdownParsedContent(
            streamID: streamID,
            model: model,
            generation: renderedGenerationForParser,
            displayedCharacterCount: renderedCharacterCount,
            sourceMutationRevision: renderedSourceMutationRevision,
            completionSource: completionSource,
            sessionID: sessionID,
            sourceIsFinishing: sourceIsFinishing,
            completionIdentity: completionIdentity,
            initialCompletedSource: initialCompletedSource
        )
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(foregroundColor)
        .environment(\.markdownInheritedForegroundColor, foregroundColor)
        .onAppear {
            publishCurrentSource()
        }
        .onChange(of: presentation.displayedCharacterCount) { _, _ in
            publishCurrentSource()
        }
        .onChange(of: presentation.generation) { _, _ in
            publishCurrentSource()
        }
        .onChange(of: presentation.sourceMutationRevision) { _, _ in
            // A composed grapheme or provider correction can change source
            // bytes while the visible Character cursor stays constant. Keep
            // the cursor and ask the parser owner to replace its source in
            // place instead of clearing the current surface.
            publishCurrentSource()
        }
        .onChange(of: presentation.isPlaybackComplete) { _, isComplete in
            if isComplete {
                publishCurrentSource()
            }
        }
    }

    /// Publishes the cursor to the mounted parser. Called synchronously from the
    /// presentation change handlers: the reveal model's character gate (4~24
    /// characters, ≤30Hz) is the only publication throttle. A second 100ms
    /// coalescing sleep used to live here and batched three or four gated
    /// publications into one 63~352pt height commit, which always exceeded the
    /// 44pt same-frame follow budget and sent the list into the glide clock —
    /// new content landed outside the viewport and the page slid after it.
    private func publishCurrentSource() {
        let generation = model.presentation.generation
        let characterCount = model.presentation.displayedCharacterCount
        let sourceMutationRevision = model.presentation.sourceMutationRevision
        guard generation != publishedGeneration
                || characterCount != publishedCharacterCount
                || sourceMutationRevision != publishedSourceMutationRevision else {
            return
        }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            publishedGeneration = generation
            publishedCharacterCount = characterCount
            publishedSourceMutationRevision = sourceMutationRevision
        }
    }


}

private struct StreamingMarkdownParsedContent: View {
    let streamID: UUID
    let model: StreamingRevealModel
    let generation: UInt64
    let displayedCharacterCount: Int
    let sourceMutationRevision: UInt64
    let completionSource: StreamingStableSourceSnapshot?
    let sessionID: UUID
    let sourceIsFinishing: Bool
    let completionIdentity: CompletedMarkdownIdentity?
    let initialCompletedSource: String?

    var body: some View {
        // Keep one active-tail owner mounted for the whole stream. The model
        // receives append deltas and retains the parsed chunks/pending tail;
        // only completion carries a contiguous source for the authoritative
        // whole-document parse.
        IncrementalStreamingMarkdownText(
            generation: generation,
            model: model,
            displayedCharacterCount: displayedCharacterCount,
            sourceMutationRevision: sourceMutationRevision,
            completionSource: completionSource,
            sessionID: sessionID,
            sourceIsFinishing: sourceIsFinishing,
            completionIdentity: completionIdentity,
            initialCompletedSource: initialCompletedSource
        )
        // A generation is input state, not view identity. Keeping one parser
        // owner mounted lets it retain the last valid surface while a source
        // replacement is parsed off the main actor.
        .id(streamID)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct CopyFeedbackButton: View {
    let accessibilityLabel: String
    var normalColor: Color = .secondary
    var copiedColor: Color = .accentColor
    var frameSize: CGFloat = 28
    var font: Font = .caption.weight(.semibold)
    let action: () -> Void

    @State private var isCopied = false
    @State private var feedbackID = UUID()

    var body: some View {
        Button {
            action()
            showCopiedFeedback()
        } label: {
            Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                .font(font)
                .foregroundStyle(isCopied ? copiedColor : normalColor)
                .frame(width: frameSize, height: frameSize)
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isCopied ? "已复制" : accessibilityLabel)
    }

    private func showCopiedFeedback() {
        let currentFeedbackID = UUID()
        feedbackID = currentFeedbackID

        withAnimation(.easeOut(duration: 0.12)) {
            isCopied = true
        }

        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard feedbackID == currentFeedbackID else {
                return
            }

            withAnimation(.easeOut(duration: 0.16)) {
                isCopied = false
            }
        }
    }
}

/// 第 320 条：画过图的回答正文。盯着图的记录：回答正常写完、图放出来（`answerDidFinish`）时重算原文，没引用到的图接上去。
private struct WidgetAwareAnswerText: View {
    let message: ChatMessage
    let sessionID: UUID
    let waitsForReasoning: Bool
    @ObservedObject private var store = JSWidgetStore.shared

    var body: some View {
        let text = MessageBubble.answerDisplayText(of: message, sessionID: sessionID)
        if !text.isEmpty {
            RichMessageText(
                messageID: message.id,
                text: text,
                rendersMarkdown: true,
                sessionID: sessionID,
                isStreaming: message.isStreaming,
                sourceID: message.activeAssistantVariantID ?? message.id,
                sourceRevision: message.streamRevision,
                completedAt: message.completedAt,
                waitsForReasoning: waitsForReasoning
            )
        }
    }
}

private struct RichMessageText: View {
    let messageID: UUID
    let text: String
    let rendersMarkdown: Bool
    let sessionID: UUID
    let isStreaming: Bool
    let sourceID: UUID?
    let sourceRevision: Int?
    var completedAt: Date? = nil
    /// 第 38 条：见 `StreamingMarkdownMessageText.waitsForReasoning`。
    var waitsForReasoning = false

    var body: some View {
        Group {
            if rendersMarkdown {
                // Keep one surface mounted across the streaming -> completed
                // transition.  Replacing the whole tree at completion used to
                // change its measured height by fractions of a point and could
                // make a slowly dragged chat appear to tremble.
                StreamingMarkdownMessageText(
                    messageID: messageID,
                    text: text,
                    sessionID: sessionID,
                    isFinishing: !isStreaming,
                    sourceID: sourceID,
                    sourceRevision: sourceRevision,
                    completedAt: completedAt,
                    waitsForReasoning: waitsForReasoning
                )
            } else {
                Text(text)
            }
        }
        .onDisappear {
            StreamingMarkdownSnapshotCache.shared.finish(messageID: messageID)
        }
    }
}

/// Hard limits protect the short-lived live tail and individual expensive
/// leaves. They no longer decide whether a reasoning/answer document gets
/// Markdown at all: every stable or completed document uses the shared parser.
enum RichTextRenderBudget {
    static let maxMarkdownParseUTF16 = 320_000
    static let maxPendingPlainUTF16 = 12_000
    /// An unclosed streaming paragraph is not allowed to grow without bound
    /// inside a second Markdown parser. Once this limit is reached, the last
    /// rich snapshot remains mounted and the tail uses a lightweight pending
    /// surface until the authoritative completion parse arrives.
    static let maxStreamingTailParseUTF16 = 8_192
    /// A parser that is waiting on a large or pathological source must still
    /// leave something readable in the message. The preview is deliberately
    /// bounded; the message-level copy action continues to use the complete
    /// source text, so this limit never changes the user's data.
    static let maxPendingRawPreviewUTF16 = 24_000
    static let maxStreamingRawPreviewUTF16 = 16_000
    static let pendingRawPreviewHeight: CGFloat = 320
    static let maxRichInlineMathFormulaCount = 96
    static let maxInlineAttributedUTF16 = 16_000
    static let maxCJKNormalizationUTF16 = 8_000
    static let maxCJKNormalizationMarkers = 512
    static let maxInlineMathFormulasPerBlock = 64
    static let maxInlineMathUTF16 = 2_048
    static let maxDisplayMathUTF16 = 8_192
    static let maxLinkDestinationUTF16 = 4_096
}

private enum StreamingMarkdownTailPolicy {
    /// The active tail is intentionally slower than the visual playout clock.
    /// This keeps a long paragraph from starting a new full-tail parse for
    /// every 35-55 ms source publication.
    static func parseInterval(for text: String) -> TimeInterval {
        switch text.utf16.count {
        case 0..<512:
            return 0.12
        case 512..<2_048:
            return 0.18
        case 2_048..<8_192:
            return 0.28
        default:
            return 0.65
        }
    }
}

private enum StreamingPresentationTiming {
    static let completionGraceNanoseconds: UInt64 = 380_000_000
}

/// A short-lived stabilization segment. The rich Markdown surface is the sole
/// visible layout owner; this queue only delays the completion handoff until
/// the newest glyphs have remained on screen for one settling interval.
private struct StreamingRevealSegment: Equatable {
    let text: String
    let createdAt: TimeInterval
}

struct StreamingRevealPresentation: Equatable {
    let generation: UInt64
    /// Advances only when the source bytes change without a monotonic visible
    /// Character cursor (for example an accent completing the previous
    /// grapheme).  The parser observes this separately from the display
    /// cursor so it can replace its affected source without replaying the
    /// whole stream on every normal append.
    let sourceMutationRevision: UInt64
    let displayedCharacterCount: Int
    let stableCharacterCount: Int
    let isPlaybackComplete: Bool
    /// Only a bounded suffix is published at display-link cadence. The full
    /// authoritative source stays in the message/model target; the reveal
    /// buffers themselves are deliberately bounded so long history rows do
    /// not retain several copies of the whole document.
    let stableTailStartCharacterCount: Int
    let stableTailText: String

    static let empty = StreamingRevealPresentation(
        generation: 0,
        sourceMutationRevision: 0,
        displayedCharacterCount: 0,
        stableCharacterCount: 0,
        isPlaybackComplete: true,
        stableTailStartCharacterCount: 0,
        stableTailText: ""
    )
}

private struct StreamingStableSourceSnapshot: Equatable {
    let generation: UInt64
    let text: String
    let characterCount: Int
}

/// Keeps network delivery and visual delivery separate. Providers often send
/// a token batch every few milliseconds; showing that batch verbatim makes a
/// response look like it is mechanically spitting out blocks of text.
///
/// The important detail here is a *playout clock*.  We do not immediately
/// chase every newly published snapshot, and we do not jump from one fixed
/// character step to another when a burst arrives.  A fractional accumulator
/// runs at the display refresh rate, a low-pass filtered rate follows the
/// recent provider pace, and catch-up pressure is intentionally gentle.  The
/// The rich surface receives display-paced source snapshots rather than raw
/// provider packets, so no second plain-text edge competes for line wrapping.
///
/// This is deliberately a presentation buffer: it never changes the source
/// text, persistence snapshot, or copy action.
@MainActor
final class StreamingRevealModel: ObservableObject {
    @Published private(set) var presentation = StreamingRevealPresentation.empty
    private(set) var hasReceivedSource = false

    private static let defaultRevealRate: Double = 48
    private static let minimumRevealRate: Double = 12
    // Work ceiling, not a model-specific playback speed. Ordinary publication
    // remains 10Hz; fast input increases the characters in each publication.
    private static let maximumRevealRate: Double = 6_000
    private static let revealRateTimeConstant: Double = 0.6
    private static let backlogPlayoutHorizon: Double = 1.5
    /// Safety ceiling on one frame's reveal, not the playback speed. Pacing comes
    /// from `smoothedRevealRate * elapsed`, so this only bounds an outlier such as
    /// a display link that stalls for a second and then resumes. It must stay well
    /// above what the display actually plays at: at 60 Hz a value of 4 clipped the
    /// rate at 240 characters/second, which silently overwrote the rate the rest
    /// of this model had just computed (measured 2026-09-18: desired 205-443,
    /// delivered 3-4 per frame).
    private static let maximumCharactersPerFrame = 24
    /// How often a *new presentation value* may be published. This is the number
    /// that matters for cost: publishing invalidates SwiftUI and re-lays out the
    /// rich-text view, so the cadence is a direct multiplier on layout work.
    /// Revealing still runs every frame — the fade keeps the newest glyphs moving
    /// at display rate — but the text view is only told when the gate is met.
    ///
    /// **自适应（2026-09-20，用户授权）。** 这个门槛原来是写死的 12 个字，等于把
    /// "每口多大"钉住、让"每秒几次"随模型速度漂：快模型几乎每帧都发布，慢模型
    /// 每口又大到足以跨过行尾，于是整块在一帧内长高一行 —— 用户报的"突然一突/
    /// 一向下"。现在钉住的是**频率**（`maximumPublicationRate`），每口大小按实测
    /// 播放速率算，`minimumPublicationCharacters` 只作下限，让慢模型也小步出字。
    ///
    /// Measured before this gate existed (2026-09-18): 71-78 publications per
    /// second carrying 2-3 characters each, i.e. a full rich-text re-layout for
    /// almost every frame, which is what read as "micro-stutter while scrolling".
    /// 30 Hz 是本轮选的上限；网络侧约 10Hz 的合并是**另一层，未改动**。
    ///
    /// **每口另有硬上限 `maximumPublicationCharacters`。** 只按频率反推会让
    /// 积压追赶时每口涨到 165～200 字（实测：1800 字/秒输入下每口 165 字、
    /// 6000 字/秒上限下 200 字），一次砸下去三行，正是用户报的"突然一突"，
    /// 也让 `presentation.displayedCharacterCount` 的单帧步长冲破 128。所以
    /// 频率优先、上限兜底：正常速度下每口 4～10 字（比旧的写死 12 细），
    /// 极快输入下每口最多约一行、发布次数相应升高（这一档的开销由探针盯着）。
    private static let minimumPublicationCharacters = 4
    private static let maximumPublicationCharacters = 24
    private static let maximumPublicationRate: Double = 30
    /// Window over which the incoming pace is averaged. Long enough to span a
    /// provider's burst-and-pause cycle so the visible rate follows the real
    /// trend rather than each packet; short enough to still track a genuine
    /// speed change within a fraction of a second.
    private static let rateSampleWindow: CFTimeInterval = 0.9
    /// How large a single buffer must be before playback starts, so a first
    /// burst does not empty itself in one publication and then stall.
    private static let minimumStartBufferCharacters = 32
    /// Ceiling on how much the visible rate may rise from one publication to
    /// the next. At roughly 10 publications a second this still allows the
    /// display to fully follow a genuine speed change within a few hundred
    /// milliseconds, while a single provider burst cannot double it at once.
    private static let maximumRevealRateIncreasePerPublication = 1.5
    /// How long a newly revealed segment is held out of the stable buffer.
    ///
    /// This is bookkeeping, not the on-screen animation: it must cover the
    /// time the newest glyphs are still settling, which is the fade in
    /// `StreamingPlainTextView`. Keeping it slightly longer than that fade
    /// means a segment is never folded into the stable text while it is still
    /// visibly animating.
    static let fadeDuration: TimeInterval = 0.34
    private static let targetBufferCharacters = 18
    private static let maximumFadingSegments = 32
    private static let maximumPublishedStableTailCharacters = 12_000
    private static let publishedStableTailTrimThreshold = 13_024
    private static let initialJitterBuffer: CFTimeInterval = 0
    private static let initialPlayoutHorizon: CFTimeInterval = 1.10
    private static let minimumInitialRevealRate: Double = 18
    private static let maximumInitialRevealRate: Double = 72

    private let maxVisibleCharacters: Int?
    private let followsLatestText: Bool
    private var targetText = ""
    private var targetUTF8Count = 0
    private var targetCharacters: [Character] = []
    /// 第 305 条：正文那一层要问"是不是翻到了另一个版本"，只读。
    private(set) var currentSourceID: UUID?
    private var lastSourceRevision: Int?
    private var sourceMutationRevision: UInt64 = 0
    /// True only when the latest source mutation is the already-released final
    /// grapheme being extended (combining mark/ZWJ/variation selector). An
    /// arbitrary provider correction must still use the bounded full-repair
    /// path; treating it as a tail replacement would leave old committed
    /// Markdown blocks stale.
    private var sourceMutationIsTailGrapheme = false
    private var lastIsFinishing = false
    private var requestedVisibleStartCharacter = 0
    private var visibleStartCharacter = 0
    private var revealedCharacterCount = 0
    private var renderedBuffer = ""
    private var renderedBufferCharacterCount = 0
    private var stableBuffer = ""
    private var stableBufferCharacterCount = 0
    private var publishedStableTail = ""
    private var publishedStableTailCharacterCount = 0
    private var fadingSegments: [StreamingRevealSegment] = []
    private var presentationGeneration: UInt64 = 0
    private var fractionalReveal = 0.0
    private var estimatedInputRate = StreamingRevealModel.defaultRevealRate
    /// Recent (character count, timestamp) pairs used to measure the incoming
    /// pace over a window instead of packet to packet.
    private var rateSamples: [(characters: Int, time: CFTimeInterval)] = []
    /// Previous publication's resolved rate, so a burst cannot raise it at once.
    private var lastRevealRate: Double?
    private var smoothedRevealRate = StreamingRevealModel.defaultRevealRate
    private var lastTargetUpdateTime: CFTimeInterval?
    private var lastDisplayTime: CFTimeInterval?
    private var nextRevealDeadline: CFTimeInterval?
    private var lastPublicationCharacterCount: Int?
    private var hasPendingPublication = false
    private var hasPendingFadeCompaction = false
    private var hasStartedPlayback = false
    private var isFinishing = false
    private var isInImmediateRevealMode = false
    private var displayLink: CADisplayLink?
    private var displayLinkTarget: DisplayLinkTarget?
    private weak var presentationActivity: ChatPresentationActivity?
    private var activitySubscription: AnyCancellable?
    private var isPresentationActive = true
    /// 第 38 条：正文要不要先等着（返回 false 就先不放字）。只在还一个字都没放过时管用，放过以后不再等。
    var revealGate: (() -> Bool)?
    private var gateReleased = false
    /// 第 38 条：思考这边把收到的都放完了（而且思考那一段已经结束）时叫一次，好让等着的正文开始放。
    var onCaughtUp: (() -> Void)?
    private var reportedCaughtUp = false
    /// 思考那一段结束（正文开始来）时已经收到了几个字。正文只等这些放完；之后思考要是还在来（少数模型一边出正文
    /// 一边出思考），不再挡正文，否则正文要等到整条回答结束才出（回归 pipeline 那两条"思考和正文交替到"）。
    private var finishMarkCharacterCount: Int?

    /// 正文是不是还被思考挡着。一旦放行就记住，之后思考再来字也不再停（2026-10-12，第 38 条）。
    private var isHeldByGate: Bool {
        guard !gateReleased, let revealGate else { return false }
        if revealedCharacterCount > 0 || revealGate() {
            gateReleased = true
            return false
        }
        return true
    }

    /// 思考那一段结束了，结束时收到的字也都放出来了。
    var hasCaughtUp: Bool {
        hasReceivedSource && isFinishing
            && revealedCharacterCount >= min(finishMarkCharacterCount ?? .max, playableTargetCharacterCount)
    }

    /// 当前这份原文的身份（消息版本或思考轮次），点停止时用来核对屏幕上这份是不是同一条。
    var sourceIdentity: UUID? { currentSourceID }

    /// 已经交给屏幕的那些字（第 39 条：点停止只留到这里）。
    func displayedText() -> String {
        let start = min(visibleStartCharacter, targetCharacters.count)
        let end = min(start + presentation.displayedCharacterCount, targetCharacters.count)
        guard start < end else { return "" }
        return String(targetCharacters[start..<end])
    }

    /// 挡着正文的条件变了（思考放完、思考框收起）：能放就接着放。
    func reconsiderGate() {
        guard !isHeldByGate else { return }
        if revealedCharacterCount < playableTargetCharacterCount || !fadingSegments.isEmpty {
            startDisplayLinkIfNeeded()
        }
    }

    private func reportCaughtUpIfNeeded() {
        guard hasCaughtUp else { reportedCaughtUp = false; return }
        guard !reportedCaughtUp else { return }
        reportedCaughtUp = true
        onCaughtUp?()
    }

    func observePresentationActivity(_ activity: ChatPresentationActivity?) {
        guard presentationActivity !== activity || activitySubscription == nil else { return }
        activitySubscription?.cancel()
        presentationActivity = activity
        setPresentationActive(activity?.isActive ?? true)
        activitySubscription = activity?.changes.sink { [weak self] active in
            self?.setPresentationActive(active)
        }
    }

    private func setPresentationActive(_ active: Bool) {
        guard active != isPresentationActive else { return }
        isPresentationActive = active
        if !active {
            // Do not use stop(): even a final flush would wake hidden layout.
            stopDisplayLink()
        } else if revealedCharacterCount < playableTargetCharacterCount || !fadingSegments.isEmpty {
            startDisplayLinkIfNeeded()
        } else {
            flushPendingPublication()
        }
    }

    #if DEBUG
    /// Test-only: one entry per display-link frame, recording the inputs that
    /// decided how much text became visible. Compiled out of release builds.
    /// Exists because the only way to attribute an uneven reveal is to read the
    /// frame that produced it; polling the clock from outside the run loop
    /// cannot see the real frames.
    struct FrameRecord {
        let elapsed: Double
        let backlog: Int
        let desiredRate: Double
        let smoothedRate: Double
        let maximumStep: Int
        let available: Int
        let step: Int
    }
    static var frameRecorder: ((FrameRecord) -> Void)?

    /// Test-only: called each time a genuinely new presentation value is
    /// published, which is the event that invalidates SwiftUI and re-lays out
    /// the text view. Carries the visible character count.
    static var publicationRecorder: ((Int) -> Void)?

    /// Test-only: the frame-tick ordinal at the moment of each publication, so
    /// publications can be attributed to the frame that produced them.
    static var publicationFrameRecorder: ((Int) -> Void)?

    /// Test-only: increments on every frame tick, so a publication can be
    /// attributed to the tick that produced it.
    static var frameTickOrdinal = 0

    /// 第 305 条回归看：已经写完的原文换了身份（翻版本）却没整段直接出、要按出字节奏重放的次数。
    static var regressionFinishedSourceReplays = 0

    #endif

    /// Clears only the presentation source state. Callers use this for a
    /// variant/source identity change; the next update then seeds a fresh
    /// generation from the new text.
    private func resetSourceState() {
        presentationGeneration &+= 1
        targetText = ""
        targetUTF8Count = 0
        targetCharacters.removeAll(keepingCapacity: true)
        requestedVisibleStartCharacter = 0
        visibleStartCharacter = 0
        revealedCharacterCount = 0
        replaceRenderedBuffer(with: "", characterCount: 0)
        replaceStableBuffer(with: "", characterCount: 0)
        fadingSegments.removeAll(keepingCapacity: true)
        fractionalReveal = 0
        estimatedInputRate = Self.defaultRevealRate
        smoothedRevealRate = Self.defaultRevealRate
        rateSamples.removeAll(keepingCapacity: true)
        lastRevealRate = nil
        lastTargetUpdateTime = nil
        nextRevealDeadline = nil
        hasStartedPlayback = false
        isInImmediateRevealMode = false
        sourceMutationIsTailGrapheme = false
        gateReleased = false
        reportedCaughtUp = false
        finishMarkCharacterCount = nil
        stopDisplayLink()
    }

    init(
        maxVisibleCharacters: Int? = nil,
        followsLatestText: Bool = false
    ) {
        self.maxVisibleCharacters = maxVisibleCharacters
        self.followsLatestText = followsLatestText
    }

    func update(
        target: String,
        isFinishing: Bool = false,
        revealsImmediately: Bool = false,
        sourceID: UUID? = nil,
        sourceRevision: Int? = nil
    ) {
        update(
            target: target,
            visibleStartCharacter: 0,
            isFinishing: isFinishing,
            revealsImmediately: revealsImmediately,
            sourceID: sourceID,
            sourceRevision: sourceRevision
        )
    }

    func update(
        target: String,
        visibleStartCharacter: Int,
        isFinishing: Bool = false,
        revealsImmediately: Bool = false,
        sourceID: UUID? = nil,
        sourceRevision: Int? = nil
    ) {
        // A new hosting cell starts with an empty playout model. Its child
        // must not publish that placeholder as a completed empty document.
        hasReceivedSource = true
        let now = CACurrentMediaTime()
        // Keep the generation transition for this update explicit. A source
        // identity/revision reset already advances the generation; the
        // immediate-reveal path must not advance it a second time and create
        // an empty parser owner for one frame.
        var didAdvanceGenerationForReset = false

        // A message/variant identity is the ownership contract for the
        // append-only path. Retrying a message creates a new variant UUID even
        // when the text happens to share a prefix with the previous answer.
        // Reset before looking at the bytes so that source replacement can
        // never be mistaken for another network delta.
        if let sourceID,
           let currentSourceID,
           currentSourceID != sourceID {
            resetSourceState()
            didAdvanceGenerationForReset = true
            self.currentSourceID = sourceID
            lastSourceRevision = nil
            #if DEBUG
            if isFinishing, !revealsImmediately { Self.regressionFinishedSourceReplays += 1 }
            #endif
        } else if currentSourceID == nil {
            currentSourceID = sourceID
        }

        if let sourceRevision,
           let lastSourceRevision,
           sourceRevision < lastSourceRevision {
            resetSourceState()
            didAdvanceGenerationForReset = true
        }

        let previousTargetCount = targetCharacters.count
        let previousUTF8Count = targetUTF8Count
        let incomingUTF8Count = target.utf8.count
        let hasExistingSource = previousUTF8Count > 0
        // 第 39 条：点了停止，消息只留到屏幕上已经出到的字，新原文是旧原文的前缀。已经交给屏幕的不动、不换代，
        // 只把后面还没出的去掉；走下面"原文被改了"那条路的话，解析要整段重来（长回答卡一两秒）。
        // 截到已经交给屏幕的字以内（不该发生）时仍走那条路。
        if hasExistingSource, incomingUTF8Count < previousUTF8Count,
           targetText.utf8.starts(with: target.utf8) {
            let keptCount = target.count
            let shownEnd = visibleStartCharacter + presentation.displayedCharacterCount
            if keptCount >= max(stableBufferCharacterCount, shownEnd), keptCount <= previousTargetCount {
                targetCharacters.removeLast(previousTargetCount - keptCount)
                if revealedCharacterCount > keptCount {
                    fadingSegments.removeLast(min(revealedCharacterCount - keptCount, fadingSegments.count))
                    revealedCharacterCount = keptCount
                }
                targetText = target
                targetUTF8Count = incomingUTF8Count
                lastIsFinishing = isFinishing
                self.isFinishing = isFinishing
                if isFinishing, finishMarkCharacterCount == nil { finishMarkCharacterCount = keptCount }
                lastSourceRevision = sourceRevision
                fractionalReveal = 0
                nextRevealDeadline = nil
                publishVisibleBuffer()
                if fadingSegments.isEmpty {
                    flushPendingPublication()
                    stopDisplayLink()
                } else {
                    startDisplayLinkIfNeeded()
                }
                reportCaughtUpIfNeeded()
                return
            }
        }
        let lifecycleChanged = hasExistingSource
            && lastIsFinishing != isFinishing
        let revisionAdvanced: Bool
        if let sourceRevision {
            revisionAdvanced = lastSourceRevision.map {
                sourceRevision > $0
            } ?? true
        } else {
            revisionAdvanced = false
        }
        let hasTrustedAppendIdentity = sourceID != nil
            && sourceRevision != nil
            // Equal-length snapshots must still go through the exact UTF-8
            // comparison below. They may be a provider correction rather
            // than an unchanged answer, and blindly treating them as an
            // append leaves the old Character buffer mounted.
            && incomingUTF8Count > previousUTF8Count
            && !lifecycleChanged
            // A growing snapshot must carry a newer revision before we skip
            // the UTF-8 prefix check. Equal-length snapshots are deliberately
            // excluded above even when the global revision advances.
            && revisionAdvanced

        // Trusted stream snapshots are append-only by construction in
        // ChatStore. Avoid a full-string prefix walk on every packet. When no
        // identity is available, or when a lifecycle/length change occurs,
        // validate exact UTF-8 bytes before touching the Character buffer.
        let bytePrefixMatches: Bool
        if !hasExistingSource {
            bytePrefixMatches = true
        } else if hasTrustedAppendIdentity {
            bytePrefixMatches = true
        } else {
            bytePrefixMatches = incomingUTF8Count >= previousUTF8Count
                && target.utf8.starts(with: targetText.utf8)
        }

        let appendedText: String
        if bytePrefixMatches, incomingUTF8Count > previousUTF8Count {
            appendedText = String(
                decoding: target.utf8.dropFirst(previousUTF8Count),
                as: UTF8.self
            )
        } else {
            appendedText = ""
        }

        // Recompose the previous final grapheme with the new UTF-8 suffix.
        // This handles CRLF, combining marks and ZWJ/variation-selector emoji
        // without rescanning the complete source string.
        let recomposedTail: [Character]?
        let appendedTargetCharacterCount: Int
        if bytePrefixMatches, !appendedText.isEmpty, previousTargetCount > 0,
           let previousTail = targetCharacters.last {
            let recomposed = Array(String(previousTail) + appendedText)
            recomposedTail = recomposed
            appendedTargetCharacterCount = previousTargetCount - 1
                + recomposed.count
        } else if bytePrefixMatches {
            recomposedTail = nil
            appendedTargetCharacterCount = previousTargetCount
                + Array(appendedText).count
        } else {
            recomposedTail = nil
            appendedTargetCharacterCount = target.count
        }

        // A suffix can change the previous Character without increasing the
        // Character count ("e" + combining acute, CR + LF, or a ZWJ/VS
        // sequence). Once that glyph has been released, retaining the old
        // parser chunk would leave stale pixels forever. Treat it as a bounded
        // source replacement while preserving the already visible cursor.
        let mutatesReleasedGrapheme = bytePrefixMatches
            && !appendedText.isEmpty
            && previousTargetCount > 0
            && revealedCharacterCount >= previousTargetCount
            && recomposedTail?.first != targetCharacters.last
        let sourceReplacementRequested = previousTargetCount > 0
            && (!bytePrefixMatches || mutatesReleasedGrapheme)
        if sourceReplacementRequested {
            sourceMutationIsTailGrapheme = mutatesReleasedGrapheme
        }
        let canContinue = !sourceReplacementRequested
            && bytePrefixMatches
            && appendedTargetCharacterCount >= revealedCharacterCount
        let sourceWasReset = !canContinue && !sourceReplacementRequested

        if sourceWasReset {
            resetSourceState()
            didAdvanceGenerationForReset = true
            currentSourceID = sourceID
            publishVisibleBuffer()
        }

        let targetCharacterCount: Int
        if canContinue {
            if let recomposedTail,
               previousTargetCount > 0,
               !appendedText.isEmpty {
                _ = targetCharacters.popLast()
                targetCharacters.append(contentsOf: recomposedTail)
            } else if !appendedText.isEmpty {
                targetCharacters.append(contentsOf: Array(appendedText))
            }
            targetCharacterCount = targetCharacters.count
        } else {
            targetCharacters = Array(target)
            targetCharacterCount = targetCharacters.count
            if sourceReplacementRequested {
                // Keep the visual cursor where it was, clamped to the new
                // source. The buffers are rebuilt after the new visible
                // window is calculated below, so no empty frame is published.
                revealedCharacterCount = min(
                    revealedCharacterCount,
                    targetCharacterCount
                )
                self.visibleStartCharacter = min(
                    self.visibleStartCharacter,
                    revealedCharacterCount
                )
                fadingSegments.removeAll(keepingCapacity: true)
            }
        }

        let timingBaselineCharacterCount = sourceWasReset ? 0 : previousTargetCount
        let isInitialTarget = timingBaselineCharacterCount == 0
            && lastTargetUpdateTime == nil
            && !target.isEmpty
        if canContinue,
           targetCharacterCount > timingBaselineCharacterCount,
           let lastTargetUpdateTime {
            let elapsed = max(now - lastTargetUpdateTime, 1.0 / 120.0)
            let delta = targetCharacterCount - timingBaselineCharacterCount

            // Sample over a rolling window rather than the most recent packet
            // pair. Providers deliver in bursts — a measured 200-character read
            // followed by 20, then 200 again — so back-to-back packets describe
            // a wildly different pace each time. Driving the visible rate from
            // that made consecutive publications differ by orders of magnitude
            // (measured 2026-09-18: 8 characters in one publication, 494 in the
            // next), which is what reads as "not silky".
            rateSamples.append((characters: targetCharacterCount, time: now))
            while let first = rateSamples.first,
                  now - first.time > Self.rateSampleWindow {
                rateSamples.removeFirst()
            }
            let sampleRate: Double
            if let first = rateSamples.first, now - first.time > 0.001 {
                sampleRate = Double(targetCharacterCount - first.characters)
                    / (now - first.time)
            } else {
                sampleRate = min(
                    Self.maximumRevealRate * 2,
                    Double(delta) / elapsed
                )
            }
            // A long packet interval is strong evidence that the provider is
            // batching output. Follow that evidence quickly so a 20-character
            // packet is spread across the interval instead of being emptied
            // immediately and followed by a visible pause. Faster streams are
            // still filtered more heavily to avoid reacting to every token.
            let weight: Double
            if elapsed >= 0.75 {
                weight = 0.85
            } else if elapsed >= 0.25 {
                weight = 0.60
            } else {
                weight = 0.24
            }
            estimatedInputRate += (sampleRate - estimatedInputRate) * weight
            if elapsed >= 0.25, sampleRate < smoothedRevealRate {
                smoothedRevealRate += (sampleRate - smoothedRevealRate) * 0.55
            }
        }

        targetText = target
        targetUTF8Count = incomingUTF8Count
        lastIsFinishing = isFinishing
        lastSourceRevision = sourceRevision
        requestedVisibleStartCharacter = max(
            0,
            min(visibleStartCharacter, targetCharacterCount)
        )

        let nextVisibleStart: Int
        if followsLatestText,
           let maxVisibleCharacters,
           targetCharacterCount > maxVisibleCharacters {
            nextVisibleStart = max(
                requestedVisibleStartCharacter,
                targetCharacterCount - maxVisibleCharacters
            )
        } else {
            nextVisibleStart = requestedVisibleStartCharacter
        }

        if isInitialTarget {
            let initialCharacterCount = max(1, targetCharacterCount - nextVisibleStart)
            let initialRate = min(
                Self.maximumInitialRevealRate,
                max(
                    Self.minimumInitialRevealRate,
                    Double(initialCharacterCount) / Self.initialPlayoutHorizon
                )
            )
            estimatedInputRate = initialRate
            smoothedRevealRate = initialRate
        }

        self.isFinishing = isFinishing
        if isFinishing, finishMarkCharacterCount == nil { finishMarkCharacterCount = targetCharacterCount }
        if targetCharacterCount != previousTargetCount || isInitialTarget {
            lastTargetUpdateTime = now
        }

        let previousVisibleStart = self.visibleStartCharacter
        self.visibleStartCharacter = nextVisibleStart

        if sourceReplacementRequested {
            sourceMutationRevision &+= 1
            if followsLatestText {
                let visible = visibleBuffer()
                replaceRenderedBuffer(with: visible, characterCount: visible.count)
                replaceStableBuffer(with: visible, characterCount: visible.count)
            } else {
                replaceRenderedBuffer(with: "", characterCount: 0)
                replaceStableBufferWithTargetPrefix(upTo: revealedCharacterCount)
            }
            fadingSegments.removeAll(keepingCapacity: true)
        }

        if revealsImmediately {
            // Hidden reasoning still consumes the complete source stream, but
            // there is no reason to spend display-link work animating pixels
            // the user cannot see. Seed the accumulated text as stable so a
            // later expansion resumes from the true live tail without replaying
            // thousands of historical characters.
            let wasImmediateRevealMode = isInImmediateRevealMode
            isInImmediateRevealMode = true
            revealedCharacterCount = playableTargetCharacterCount

            if !wasImmediateRevealMode
                || previousVisibleStart != self.visibleStartCharacter
                || (followsLatestText && visibleStartCharacter > 0) {
                // Entering hidden mode may have a few glyphs still waiting in
                // the fade queue. Seed the stable source once, then append
                // only future deltas directly to it. `renderedBuffer` stays
                // empty while hidden, so it never shares the growing stable
                // string and never triggers an O(n) COW on every packet. The
                // latest-window mode keeps a bounded window rather than a
                // global cursor, so it must be reseeded whenever that mode is
                // active; otherwise a moving window would append duplicate
                // characters to the stable buffer.
                if !followsLatestText,
                   visibleStartCharacter == 0,
                   revealedCharacterCount == targetCharacters.count {
                    replaceStableBuffer(
                        with: targetText,
                        characterCount: targetCharacters.count
                    )
                } else {
                    let completeVisibleBuffer = visibleBuffer()
                    replaceStableBuffer(
                        with: completeVisibleBuffer,
                        characterCount: completeVisibleBuffer.count
                    )
                }
            } else if revealedCharacterCount > stableBufferCharacterCount {
                let stableEnd = min(
                    revealedCharacterCount,
                    targetCharacters.count
                )
                let stableStart = min(
                    max(stableBufferCharacterCount, visibleStartCharacter),
                    stableEnd
                )
                if stableStart < stableEnd {
                    appendToStableBuffer(
                        String(targetCharacters[stableStart..<stableEnd])
                    )
                }
            }
            replaceRenderedBuffer(with: "", characterCount: 0)
            fadingSegments.removeAll(keepingCapacity: true)
            fractionalReveal = 0
            nextRevealDeadline = nil
            hasStartedPlayback = !target.isEmpty
            publishVisibleBuffer()
            stopDisplayLink()
            reportCaughtUpIfNeeded()
            return
        }
        isInImmediateRevealMode = false

        // The display clock consumes bursts progressively; receiving a packet
        // must not move the visible cursor past thousands of unseen characters.

        if target.isEmpty {
            revealedCharacterCount = 0
            replaceRenderedBuffer(with: "", characterCount: 0)
            replaceStableBuffer(with: "", characterCount: 0)
            fadingSegments.removeAll(keepingCapacity: true)
            fractionalReveal = 0
            nextRevealDeadline = nil
            hasStartedPlayback = false
            publishVisibleBuffer()
        } else {
            if isInitialTarget,
               followsLatestText,
               let maxVisibleCharacters,
               targetCharacterCount > maxVisibleCharacters {
                // A latest-page fallback is created only after the rich live
                // view has already shown the earlier content, or when one
                // unusually large packet arrives at once. Seed that existing
                // page as stable text instead of replaying 2,800 characters
                // from an empty view for tens of seconds.
                revealedCharacterCount = playableTargetCharacterCount
                let visible = visibleBuffer()
                replaceRenderedBuffer(with: visible, characterCount: visible.count)
                replaceStableBuffer(with: visible, characterCount: visible.count)
                fadingSegments.removeAll(keepingCapacity: true)
                fractionalReveal = 0
                hasStartedPlayback = true
            } else {
                if revealedCharacterCount < self.visibleStartCharacter {
                    revealedCharacterCount = min(
                        self.visibleStartCharacter,
                        playableTargetCharacterCount
                    )
                    replaceRenderedBuffer(with: "", characterCount: 0)
                    fractionalReveal = 0
                }

                if self.visibleStartCharacter != previousVisibleStart {
                    // A latest-window slide is a new visual window. Rebuilding
                    // the small presentation buffer here avoids showing stale
                    // characters from the previous window at the left edge.
                    let visible = visibleBuffer()
                    replaceRenderedBuffer(with: visible, characterCount: visible.count)
                    replaceStableBuffer(with: visible, characterCount: visible.count)
                    fadingSegments.removeAll(keepingCapacity: true)
                }
            }
            // Once the display link is active it owns presentation cadence.
            // Network snapshots can arrive far faster than the screen refresh;
            // coalesce them into the next display frame instead of invalidating
            // SwiftUI/TextKit for every packet.
            if displayLink == nil {
                publishVisibleBuffer()
            }
        }

        if revealedCharacterCount < playableTargetCharacterCount {
            if isFinishing {
                nextRevealDeadline = nil
                hasStartedPlayback = true
            } else if nextRevealDeadline == nil, !hasStartedPlayback {
                nextRevealDeadline = now + Self.initialJitterBuffer
            }
            startDisplayLinkIfNeeded()
        } else if !fadingSegments.isEmpty {
            startDisplayLinkIfNeeded()
        } else {
            stopDisplayLink()
        }
        reportCaughtUpIfNeeded()
    }

    func stop() {
        if isPresentationActive { flushPendingPublication() }
        stopDisplayLink()
        activitySubscription?.cancel()
        activitySubscription = nil
        presentationActivity = nil
    }

    fileprivate func stableSourceSnapshot() -> StreamingStableSourceSnapshot {
        let endCharacterCount = min(
            revealedCharacterCount,
            targetCharacters.count
        )
        let source: String
        if visibleStartCharacter == 0,
           endCharacterCount == targetCharacters.count {
            // At completion the target is authoritative and already has the
            // exact grapheme segmentation supplied by ChatMessage. Reuse its
            // storage; the detached parser will retain its own value while
            // subsequent stream updates remain copy-on-write safe.
            source = targetText
        } else if endCharacterCount > 0 {
            source = String(targetCharacters[0..<endCharacterCount])
        } else {
            source = ""
        }
        return StreamingStableSourceSnapshot(
            generation: presentationGeneration,
            text: source,
            characterCount: source.count
        )
    }

    /// Returns only the characters released between two display cursors.
    /// Keeping this operation indexed by the Character buffer avoids exposing
    /// the growing `renderedBuffer` String to SwiftUI. The old full snapshot
    /// path made every published value alias the mutable buffer and forced a
    /// copy-on-write copy on the next display tick.
    fileprivate func displayedSourceDelta(
        from startCharacterCount: Int,
        to endCharacterCount: Int
    ) -> String? {
        let visibleCount = visibleCharacterCount
        guard startCharacterCount >= 0,
              endCharacterCount >= startCharacterCount,
              endCharacterCount <= visibleCount else {
            return nil
        }

        let absoluteStart = visibleStartCharacter + startCharacterCount
        let absoluteEnd = visibleStartCharacter + endCharacterCount
        guard absoluteStart >= 0,
              absoluteEnd >= absoluteStart,
              absoluteEnd <= targetCharacters.count else {
            return nil
        }
        return String(targetCharacters[absoluteStart..<absoluteEnd])
    }

    /// Counts the currently visible source without materializing a String.
    /// Callers use this only to decide whether an exceptional committed-block
    /// replacement is within its bounded repair budget; the loop exits as
    /// soon as the budget is exceeded.
    fileprivate func displayedSourceUTF16Count(
        upTo endCharacterCount: Int,
        maximum: Int
    ) -> Int? {
        guard maximum >= 0,
              endCharacterCount >= 0,
              endCharacterCount <= visibleCharacterCount else {
            return nil
        }

        let absoluteStart = visibleStartCharacter
        let absoluteEnd = visibleStartCharacter + endCharacterCount
        guard absoluteStart >= 0,
              absoluteEnd >= absoluteStart,
              absoluteEnd <= targetCharacters.count else {
            return nil
        }

        var count = 0
        for character in targetCharacters[absoluteStart..<absoluteEnd] {
            count += character.utf16.count
            if count > maximum {
                return count
            }
        }
        return count
    }

    fileprivate func sourceMutationCanReplacePendingTail() -> Bool {
        sourceMutationIsTailGrapheme
    }

    private func startDisplayLinkIfNeeded() {
        // 正文在等思考放完（第 38 条）：不起表，思考放完时由 `reconsiderGate()` 再叫。
        guard isPresentationActive, displayLink == nil, !isHeldByGate else {
            return
        }

        let target = DisplayLinkTarget(owner: self)
        let link = CADisplayLink(
            target: target,
            selector: #selector(DisplayLinkTarget.tick(_:))
        )
        link.preferredFrameRateRange = CAFrameRateRange(
            minimum: 60,
            maximum: 120,
            preferred: 120
        )
        link.add(to: .main, forMode: .common)
        displayLinkTarget = target
        displayLink = link
        lastDisplayTime = nil
        lastPublicationCharacterCount = nil
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
        displayLinkTarget = nil
        lastDisplayTime = nil
    }

    private func tick(at timestamp: CFTimeInterval) {
        guard isPresentationActive else { return }
        if isHeldByGate { stopDisplayLink(); return }
        #if DEBUG
        let tickStarted = DevelopmentDiagnostics.start(.streaming)
        defer { MarkdownBlockMeasurementCache.phase("reveal.tick", started: tickStarted) }
        #endif
        let playableCharacterCount = playableTargetCharacterCount
        guard revealedCharacterCount < playableCharacterCount else {
            compactFadingSegments(at: Date().timeIntervalSinceReferenceDate)
            if fadingSegments.isEmpty {
                // Revealing already finished; anything the throttle held back
                // must land before the display link goes away, or the tail of
                // the answer stays invisible until some later update.
                flushPendingPublication()
                stopDisplayLink()
            }
            return
        }

        let now = timestamp > 0 ? timestamp : CACurrentMediaTime()
        let elapsed = min(
            max(now - (lastDisplayTime ?? now), 0),
            0.05
        )
        lastDisplayTime = now
        guard elapsed > 0 else {
            return
        }

        // Hold only the first frame very briefly so a network burst can enter
        // the presentation buffer before the first glyph appears. Once
        // playback has started, a later packet must not restart this delay:
        // doing so turns every provider batch into a visible stop/start.
        if let nextRevealDeadline,
           now < nextRevealDeadline {
            return
        }
        self.nextRevealDeadline = nil
        hasStartedPlayback = true

        let wallClockNow = Date().timeIntervalSinceReferenceDate
        compactFadingSegmentsThrottled()

        let backlog = playableCharacterCount - revealedCharacterCount
        let desiredRate = revealRate(for: backlog)
        // Rate changes are intentionally eased over several frames. Without
        // this low-pass filter, each network burst changes the number of
        // visible characters immediately and the typewriter effect feels
        // mechanical again.
        let smoothing = 1 - exp(-elapsed / Self.revealRateTimeConstant)
        smoothedRevealRate += (desiredRate - smoothedRevealRate) * smoothing
        let normalStep = Self.maximumCharactersPerFrame
        let maximumStep = min(128, max(normalStep,
            Int(ceil(smoothedRevealRate * min(elapsed, 1.0 / 30.0)))))
        fractionalReveal = min(
            Double(maximumStep * 3),
            fractionalReveal + smoothedRevealRate * elapsed
        )

        let available = Int(fractionalReveal.rounded(.down))
        guard available > 0 else {
            #if DEBUG
            if DevelopmentDiagnostics.records(.streaming) {
                Self.frameRecorder?(FrameRecord(
                    elapsed: elapsed,
                    backlog: backlog,
                    desiredRate: desiredRate,
                    smoothedRate: smoothedRevealRate,
                    maximumStep: maximumStep,
                    available: available,
                    step: 0
                ))
            }
            #endif
            // No full Character is ready in this frame. Keep the fractional
            // accumulator and wait for the next display tick without
            // invalidating the rich-text view for an invisible partial glyph.
            publishVisibleBufferThrottled()
            return
        }

        let step = min(backlog, maximumStep, available)
        #if DEBUG
        if DevelopmentDiagnostics.records(.streaming) {
            Self.frameTickOrdinal &+= 1
            Self.frameRecorder?(FrameRecord(
                elapsed: elapsed,
                backlog: backlog,
                desiredRate: desiredRate,
                smoothedRate: smoothedRevealRate,
                maximumStep: maximumStep,
                available: available,
                step: step
            ))
        }
        #endif
        fractionalReveal = max(0, fractionalReveal - Double(step))
        let oldCount = revealedCharacterCount
        revealedCharacterCount = min(
            playableCharacterCount,
            revealedCharacterCount + step
        )

        if oldCount >= visibleStartCharacter {
            let newlyRevealed = String(
                targetCharacters[oldCount..<revealedCharacterCount]
            )
            if followsLatestText {
                // Normal answer rows do not need a second growing String:
                // `stableBuffer`/the fade queue already preserve their source
                // cursor. Keep this buffer only for the optional bounded
                // latest-window presentation.
                appendToRenderedBuffer(newlyRevealed)
            }

            // Retain the newest glyphs only long enough to make completion a
            // settled state. They are already visible through renderedBuffer;
            // no second Text view owns their layout.
            for character in newlyRevealed {
                fadingSegments.append(
                    StreamingRevealSegment(
                        text: String(character),
                        createdAt: wallClockNow
                    )
                )
            }
        } else {
            let visible = visibleBuffer()
            replaceRenderedBuffer(with: visible, characterCount: visible.count)
            replaceStableBuffer(with: visible, characterCount: visible.count)
            fadingSegments.removeAll(keepingCapacity: true)
        }

        if followsLatestText,
           let maxVisibleCharacters,
           renderedBufferCharacterCount > maxVisibleCharacters {
            trimPresentationToLatestWindow(maxVisibleCharacters)
        }

        compactFadingSegmentsThrottled()
        if revealedCharacterCount >= playableCharacterCount,
           fadingSegments.isEmpty {
            // Playback is over, so this is the last chance to show the tail.
            // Flushing here is what keeps the throttle from eating the final
            // characters of an answer.
            flushPendingPublication()
            stopDisplayLink()
        } else {
            publishVisibleBufferThrottled()
        }
        reportCaughtUpIfNeeded()
    }

    /// 在 `seconds` 内放完当前积压 —— 但仍然是**动画**，不是一次性跳到底。
    ///
    private func revealRate(for backlog: Int) -> Double {
        // EOF changes parse eligibility, never the visible playback speed.
        // Follow the provider's recent pace, but keep a small, deliberately
        // soft catch-up term for a burst. A slow provider therefore gets a
        // slow, continuous playout rate instead of being drained at an
        // arbitrary typewriter speed and leaving a dead pause afterward.
        let catchUp = min(
            72,
            Double(max(0, backlog - Self.targetBufferCharacters)) * 0.18
        )
        let target = min(
            Self.maximumRevealRate,
            max(Self.minimumRevealRate, estimatedInputRate * 0.96 + catchUp,
                Double(max(0, backlog - Self.targetBufferCharacters)) / Self.backlogPlayoutHorizon)
        )
        // Bound how much one publication may speed up relative to the previous
        // one. The smoothed rate already eases toward its target, but when the
        // target itself jumps — a provider burst — a single publication could
        // still carry several times the previous amount of text, which is the
        // visible jump. Slowing down is never clamped, so the display still
        // yields promptly when the provider goes quiet.
        guard let previous = lastRevealRate, target > previous else {
            lastRevealRate = target
            return target
        }
        let limited = min(target, previous * Self.maximumRevealRateIncreasePerPublication)
        lastRevealRate = limited
        return limited
    }

    /// Publishes unless the previous publication is still fresh. Used from the
    /// per-frame reveal, where the reveal itself must keep running but the
    /// rich-text view must not be invalidated 60-78 times a second.
    private func publishVisibleBufferThrottled() {
        guard shouldPublish() else {
            hasPendingPublication = true
            return
        }
        markPublished()
        hasPendingPublication = false
        publishVisibleBuffer()
    }

    /// The gate on everything that invalidates the rich-text view.
    ///
    /// Gated on revealed characters rather than on elapsed time. Character
    /// count is what the re-layout actually costs, and unlike a timer it does
    /// not depend on which clock drove the frame: the same policy holds under
    /// the display link, under `update` before playback starts, and under the
    /// synthetic clock the regression suite drives. A time gate also meant two
    /// independent timers beating against each other, publishing roughly twice
    /// as often as either intended (measured 2026-09-18: 34.7 Hz from two 50 ms
    /// gates).
    ///
    /// This replaces the raw 100 ms publish tick, which at 60-78 publications a
    /// second carried 2-3 characters each — a full rich-text re-layout for
    /// almost every frame.
    /// 每次发布需要的字符数。按实测播放速率自适应，使发布频率稳定在
    /// `maximumPublicationRate` 附近；下限 `minimumPublicationCharacters`
    /// 让慢模型也小步出字，上限 `maximumPublicationCharacters` 防止积压
    /// 追赶时每口涨到一两行以上。
    private func publicationGate() -> Int {
        min(Self.maximumPublicationCharacters,
            max(Self.minimumPublicationCharacters,
                Int(ceil(smoothedRevealRate / Self.maximumPublicationRate))))
    }

    private func shouldPublish() -> Bool {
        guard let last = lastPublicationCharacterCount else { return true }
        return visibleCharacterCount - last >= publicationGate()
    }

    private func markPublished() {
        lastPublicationCharacterCount = visibleCharacterCount
    }

    /// Publishes a pending reveal immediately, for the moments where a stale
    /// frame would be visible as a stall: the end of playback, a stop, and a
    /// state change that is not part of the smooth reveal.
    private func flushPendingPublication() {
        if hasPendingFadeCompaction {
            hasPendingFadeCompaction = false
            compactFadingSegments(at: Date().timeIntervalSinceReferenceDate)
        }
        guard hasPendingPublication else { return }
        lastPublicationCharacterCount = nil
        hasPendingPublication = false
        publishVisibleBuffer()
    }

    private func publishVisibleBuffer() {
        guard isPresentationActive else { hasPendingPublication = true; return }
        let stableTailStart = max(
            0,
            stableBufferCharacterCount - publishedStableTailCharacterCount
        )
        if presentation.generation != presentationGeneration
            || presentation.sourceMutationRevision != sourceMutationRevision
            || presentation.displayedCharacterCount != visibleCharacterCount
            || presentation.stableCharacterCount != stableBufferCharacterCount
            || presentation.isPlaybackComplete != isPlaybackComplete
            || presentation.stableTailStartCharacterCount != stableTailStart
            || presentation.stableTailText != publishedStableTail {
            #if DEBUG
            if DevelopmentDiagnostics.records(.streaming) {
                // A new presentation value is what actually invalidates SwiftUI and
                // re-lays out the rich-text view. Counting these — not the
                // display-link ticks — is what says how much work the stream costs.
                Self.publicationRecorder?(visibleCharacterCount)
                Self.publicationFrameRecorder?(Self.frameTickOrdinal)
            }
            #endif
            presentation = StreamingRevealPresentation(
                generation: presentationGeneration,
                sourceMutationRevision: sourceMutationRevision,
                displayedCharacterCount: visibleCharacterCount,
                stableCharacterCount: stableBufferCharacterCount,
                isPlaybackComplete: isPlaybackComplete,
                stableTailStartCharacterCount: stableTailStart,
                stableTailText: publishedStableTail
            )
        }
    }

    private var visibleCharacterCount: Int {
        let count = max(0, revealedCharacterCount - visibleStartCharacter)
        if followsLatestText, let maxVisibleCharacters {
            return min(maxVisibleCharacters, count)
        }
        return count
    }

    private var isPlaybackComplete: Bool {
        revealedCharacterCount >= targetCharacters.count
            && fadingSegments.isEmpty
    }

    /// A provider may split CRLF across two network deltas. Hold a lone final
    /// CR for one-delta lookahead so appending LF can recompose the final Swift
    /// Character without invalidating the generation or replaying the stream.
    /// Finishing releases the CR even when no LF ever arrives.
    private var playableTargetCharacterCount: Int {
        guard !isFinishing, targetText.last == "\r" else {
            return targetCharacters.count
        }
        return max(0, targetCharacters.count - 1)
    }

    /// Retires the newest-glyph fade segments that have finished fading.
    ///
    /// This runs on every display frame, and a segment retires on almost every
    /// frame, so publishing from here would invalidate the rich-text view ~60
    /// times a second no matter what else is throttled — measured 2026-09-18:
    /// 231 of 236 publications came from this one path. The retired text is
    /// already visible (the fade only modulates an overlay), so a short delay
    /// before it rejoins the stable buffer is not observable.
    ///
    /// 只有真的收拾了、发布了才算用掉这一口（2026-10-09，问题清单第 36 条）。原来门槛一到就先记
    /// "已发布"，可开头和停顿之后还没有字淡入完，这一步什么也没发布，同一帧里真正发布的那一步
    /// 就等不到门槛：要等第一个字淡入完（约 0.4 秒）才第一次出字，一下子出一串。
    private func compactFadingSegmentsThrottled() {
        guard shouldPublish() else {
            hasPendingFadeCompaction = true
            return
        }
        hasPendingFadeCompaction = false
        let published = compactFadingSegments(at: Date().timeIntervalSinceReferenceDate)
        if published {
            markPublished()
        }
    }

    /// 返回这次有没有收拾、发布。
    @discardableResult
    private func compactFadingSegments(at now: TimeInterval) -> Bool {
        #if DEBUG
        let fadeStarted = DevelopmentDiagnostics.start(.streaming)
        defer { MarkdownBlockMeasurementCache.phase("fade.compact", started: fadeStarted) }
        #endif
        let cutoff = now - Self.fadeDuration
        var didChange = false
        while let first = fadingSegments.first,
              first.createdAt <= cutoff
                || fadingSegments.count > Self.maximumFadingSegments {
            appendToStableBuffer(first.text)
            fadingSegments.removeFirst()
            didChange = true
        }

        if didChange {
            publishVisibleBuffer()
        }
        return didChange
    }

    private func replaceRenderedBuffer(
        with text: String,
        characterCount: Int? = nil
    ) {
        renderedBuffer = text
        renderedBufferCharacterCount = characterCount ?? text.count
    }

    private func appendToRenderedBuffer(_ text: String) {
        guard !text.isEmpty else {
            return
        }
        renderedBuffer.append(contentsOf: text)
        renderedBufferCharacterCount += text.count
    }

    private func replaceStableBuffer(
        with text: String,
        characterCount: Int? = nil
    ) {
        stableBufferCharacterCount = max(0, characterCount ?? text.count)
        if stableBufferCharacterCount
            > Self.maximumPublishedStableTailCharacters {
            stableBuffer = String(
                text.suffix(Self.maximumPublishedStableTailCharacters)
            )
        } else {
            stableBuffer = text
        }
        publishedStableTail = stableBuffer
        publishedStableTailCharacterCount = stableBuffer.count
    }

    private func appendToStableBuffer(_ text: String) {
        guard !text.isEmpty else {
            return
        }
        stableBuffer.append(text)
        let appendedCount = text.count
        stableBufferCharacterCount += appendedCount
        // 只数新来的字（2026-10-01 晚真机录制后）：`stableBuffer.count` 每次要把最多 1.2 万字从头
        // 数一遍，每口还会进来好几次，出字期间占主线程约 4%。追加的片段都是从目标文本按字符边界
        // 切出来的连续片段，拼接不会合并字符，所以字数可以直接累加——`stableBufferCharacterCount`
        // 本来就是这么累加的。
        publishedStableTailCharacterCount += appendedCount
        if publishedStableTailCharacterCount > Self.publishedStableTailTrimThreshold {
            stableBuffer = String(
                stableBuffer.suffix(Self.maximumPublishedStableTailCharacters)
            )
            publishedStableTailCharacterCount = Self.maximumPublishedStableTailCharacters
        }
        // Keep a separate value for SwiftUI's last published snapshot. It is
        // bounded to the same tail, so a subsequent append can never trigger
        // a copy of the complete answer.
        publishedStableTail = stableBuffer
    }

    /// Rebuild only the bounded published tail after a source replacement.
    /// `stableBufferCharacterCount` is an absolute cursor, while
    /// `stableBuffer` stores at most the newest 12K Characters; slicing the
    /// target here avoids materializing an entire long answer on the main
    /// actor just to replace one composed grapheme.
    private func replaceStableBufferWithTargetPrefix(upTo end: Int) {
        let boundedEnd = min(max(end, 0), targetCharacters.count)
        guard boundedEnd > 0 else {
            replaceStableBuffer(with: "", characterCount: 0)
            return
        }
        let start = max(
            0,
            boundedEnd - Self.maximumPublishedStableTailCharacters
        )
        let tail = String(targetCharacters[start..<boundedEnd])
        replaceStableBuffer(with: tail, characterCount: boundedEnd)
    }

    private func appendTargetRangeToStableBuffer(from start: Int, to end: Int) {
        guard start >= 0,
              end > start,
              start < targetCharacters.count else {
            return
        }
        let boundedEnd = min(end, targetCharacters.count)
        var cursor = start
        // Keep every temporary String small enough that a pathological first
        // packet cannot monopolize the main actor or trigger a giant COW.
        let sliceSize = 1_024
        while cursor < boundedEnd {
            let next = min(cursor + sliceSize, boundedEnd)
            appendToStableBuffer(
                String(targetCharacters[cursor..<next])
            )
            cursor = next
        }
    }

    private func trimPresentationToLatestWindow(_ maxVisibleCharacters: Int) {
        guard renderedBufferCharacterCount > maxVisibleCharacters else {
            return
        }

        let trimmed = String(renderedBuffer.suffix(maxVisibleCharacters))
        replaceRenderedBuffer(with: trimmed, characterCount: trimmed.count)
        replaceStableBuffer(with: trimmed, characterCount: trimmed.count)
        fadingSegments.removeAll(keepingCapacity: true)
    }

    private func visibleBuffer() -> String {
        guard revealedCharacterCount > visibleStartCharacter else {
            return ""
        }

        return String(
            targetCharacters[visibleStartCharacter..<revealedCharacterCount]
        )
    }

    @MainActor
    private final class DisplayLinkTarget: NSObject {
        weak var owner: StreamingRevealModel?

        init(owner: StreamingRevealModel) {
            self.owner = owner
        }

        @objc func tick(_ link: CADisplayLink) {
            // 模型已经没了（内容被拆掉时没来得及停表）：表自己停，不再空转。
            guard let owner else { link.invalidate(); return }
            owner.tick(at: link.timestamp)
        }
    }
}

/// 每条正在写的回答，屏幕上正文、思考各是哪个出字模型（2026-10-12，问题清单第 38、39 条）。
///
/// - 第 38 条：正文等思考放完再出。正文那边问"思考放完没有"，思考放完时叫醒正文。
/// - 第 39 条：点停止时，`ChatStore` 按这里拿到屏幕上已经出到的字截断消息，没出的都不要。
///
/// 只存弱引用：模型跟着界面走（第 41 条以后，正在写的那一行看不见时也留着），界面拆了这里自然就空了。
/// 思考只记最后一轮那个框（前面几轮在新一轮开始时已经整段放出）；思考框收起时没有模型，就当收到多少出多少。
@MainActor
enum StreamingRevealProgress {
    private final class Entry {
        weak var answer: StreamingRevealModel?
        weak var reasoning: StreamingRevealModel?
        /// 最后一轮思考在整段思考里从第几个 UTF-16 开始（没分轮时是 0）。
        var reasoningStart = 0
    }

    private static var entries: [UUID: Entry] = [:]

    private static func entry(_ messageID: UUID) -> Entry {
        if let existing = entries[messageID] { return existing }
        entries = entries.filter { $0.value.answer != nil || $0.value.reasoning != nil }
        let created = Entry()
        entries[messageID] = created
        return created
    }

    static func noteAnswer(_ model: StreamingRevealModel, messageID: UUID) {
        entry(messageID).answer = model
    }

    static func noteReasoning(_ model: StreamingRevealModel, messageID: UUID, start: Int) {
        let entry = entry(messageID)
        entry.reasoning = model
        entry.reasoningStart = start
        model.onCaughtUp = { [weak entry] in entry?.answer?.reconsiderGate() }
        // 思考框换了一个（新一轮、重新展开）：正文按新的这个再判断一次。
        entry.answer?.reconsiderGate()
    }

    /// 正文现在可以出了吗：没有思考框在放（收起了、没有思考），或者思考已经放完。
    static func reasoningAllowsAnswer(_ messageID: UUID) -> Bool {
        guard let reasoning = entries[messageID]?.reasoning else { return true }
        return reasoning.hasCaughtUp
    }

    /// 屏幕上已经出到的正文、思考。nil 表示屏幕上没有对得上的那一份（这一行没挂上过、版本对不上、
    /// 思考框收起），调用方照收到的留。这一行挂着、可正文还没有出字框（还没来、在等思考），正文算一个字没出。
    static func shown(messageID: UUID, answerSourceID: UUID,
                      reasoning: String, reasoningSourceID: UUID, reasoningStart: Int)
        -> (text: String?, reasoning: String?) {
        guard let entry = entries[messageID] else { return (nil, nil) }
        var text: String?
        if let answer = entry.answer {
            if answer.sourceIdentity == answerSourceID { text = answer.displayedText() }
        } else if entry.reasoning != nil {
            text = ""
        }
        var shownReasoning: String?
        if let model = entry.reasoning, model.sourceIdentity == reasoningSourceID,
           entry.reasoningStart == reasoningStart {
            shownReasoning = ReasoningRounds.prefix(of: reasoning, utf16Count: reasoningStart) + model.displayedText()
        }
        return (text, shownReasoning)
    }
}

extension StringProtocol {
    var hasNonWhitespaceContent: Bool {
        unicodeScalars.contains { !CharacterSet.whitespacesAndNewlines.contains($0) }
    }

    /// Returns a suffix that fits within the requested UTF-16 budget without
    /// splitting a grapheme cluster. `String.suffix(_:)` counts Characters,
    /// so it can exceed a UTF-16 safety limit when the source contains emoji
    /// or other multi-unit scalars. A single unusually large grapheme is kept
    /// intact even if it is wider than the budget; displaying it is safer than
    /// returning an empty preview or corrupting the user's text.
    func suffix(upToUTF16Count maximum: Int) -> String {
        guard maximum > 0, !isEmpty else {
            return ""
        }

        var start = endIndex
        var used = 0
        while start > startIndex {
            let previous = index(before: start)
            let cluster = self[previous..<start]
            let clusterUTF16Count = cluster.utf16.count
            guard used + clusterUTF16Count <= maximum else {
                if start == endIndex {
                    // Do not split one grapheme merely to satisfy a hard
                    // numeric bound. This is only reachable for a pathological
                    // combining sequence larger than the preview budget.
                    return String(cluster)
                }
                break
            }
            used += clusterUTF16Count
            start = previous
        }
        return String(self[start...])
    }

    /// Returns a prefix that fits within the requested UTF-16 budget without
    /// splitting a grapheme cluster. The streaming parser uses this when an
    /// unclosed tail has to be handed off as a bounded plain-text chunk.
    func prefix(upToUTF16Count maximum: Int) -> String {
        guard maximum > 0, !isEmpty else {
            return ""
        }

        var end = startIndex
        var used = 0
        while end < endIndex {
            let next = index(after: end)
            let cluster = self[end..<next]
            let clusterUTF16Count = cluster.utf16.count
            guard used + clusterUTF16Count <= maximum else {
                if end == startIndex {
                    // Preserve one pathological grapheme rather than
                    // returning an empty chunk and stalling the cursor.
                    return String(cluster)
                }
                break
            }
            used += clusterUTF16Count
            end = next
        }
        return String(self[..<end])
    }
}

/// Closed streaming blocks are parsed once and appended as render-model
/// chunks. The playout clock supplies append deltas; this view never receives
/// an ever-growing source String. The parse model owns the unparsed tail and
/// keeps a bounded raw preview mounted while a newer suffix is parsing.
private struct IncrementalStreamingMarkdownText: View {
    let generation: UInt64
    let model: StreamingRevealModel
    let displayedCharacterCount: Int
    let sourceMutationRevision: UInt64
    let completionSource: StreamingStableSourceSnapshot?
    let sessionID: UUID
    let sourceIsFinishing: Bool
    let completionIdentity: CompletedMarkdownIdentity?

    @StateObject private var parseModel: IncrementalMarkdownParseModel
    @Environment(\.chatPresentationActivity) private var presentationActivity
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.legibilityWeight) private var legibility
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @State private var preparationWidth: CGFloat = 0
    @Environment(\.lineSpacing) private var inheritedLineSpacing
    @State private var preparationRevision = 0
    /// How many leading blocks of the current environment are prepared.
    @State private var preparedBlockCount = 0
    @State private var preparedEnvironment = ""
    /// 用 `@State` 持有、不订阅：补齐时只让各页自己重算，不牵动这一层的整篇布局。
    @State private var materialization: MarkdownBlockMaterialization
    @Environment(\.preparedRowViewport) private var rowViewport
    @Environment(\.appThemeStyle) private var theme
    /// 第 41 条：正在写的那一行看不见时也照常解析，这时消失不停。
    @Environment(\.liveRowKeepAlive) private var keepAlive

    init(
        generation: UInt64, model: StreamingRevealModel,
        displayedCharacterCount: Int, sourceMutationRevision: UInt64,
        completionSource: StreamingStableSourceSnapshot?, sessionID: UUID,
        sourceIsFinishing: Bool, completionIdentity: CompletedMarkdownIdentity?,
        initialCompletedSource: String?
    ) {
        self.generation = generation
        self.model = model
        self.displayedCharacterCount = displayedCharacterCount
        self.sourceMutationRevision = sourceMutationRevision
        self.completionSource = completionSource
        self.sessionID = sessionID
        self.sourceIsFinishing = sourceIsFinishing
        self.completionIdentity = completionIdentity
        _parseModel = StateObject(wrappedValue: IncrementalMarkdownParseModel(
            identity: completionIdentity, initialSource: initialCompletedSource
        ))
        _materialization = State(initialValue: MarkdownBlockMaterialization(
            eligible: completionIdentity?.isReasoning != true,
            startsSparse: initialCompletedSource != nil
        ))

    }

    var body: some View {
        let presentation = parseModel.presentation
        let _ = preparationRevision
        let preparation = MarkdownPreparationContext(width: preparationWidth, typeSize: typeSize,
            direction: layoutDirection, legibility: legibility, locale: locale,
            colorScheme: colorScheme, scale: displayScale, lineSpacing: inheritedLineSpacing,
            waitForIdle: {
                guard let presentationActivity else { return !Task.isCancelled }
                return await presentationActivity.waitUntilActive()
            })

        // 和正在写的尾巴来自同一个发布值，块写完的那一次两边同时换（见 `IncrementalMarkdownPresentation.pages`）。
        let pages = presentation.pages
        let _ = armVersionMeasurement(preparation)
        let _ = primeMaterialization(presentation, preparation: preparation)
        BoundedMarkdownStack(count: pages.count, limit: 512, spacing: 9) {
            ForEach(pages) { page in
                StableStreamingMarkdownPage(page: page, sessionID: sessionID,
                    environment: preparation.key, layoutEnvironment: preparation.environment,
                    materialization: materialization,
                    sealsWhenCreated: presentation.completedRenderBlocks == nil).equatable()
            }
            if presentation.completedBlocks == nil {

                // A single fixed active-tail slot owns every character that
                // has not become a closed incremental chunk.
                //
                // 流式期间活动尾部只显示纯文本（PendingMarkdownText），不实时
                // 解析富文本：半截段落、半截列表、半截公式在尾部反复重排正是
                // 屏幕持续微震的来源。等块真正闭合后由 IncrementalMarkdownParseModel
                // 提交稳定块（上面的 chunks/completedBlocks），完成时再走
                // submitCompletion 做权威整篇解析。取消/失败时这里也是最终
                // 可见内容，纯文本可复制，不会丢失。
                //
                // 2026-10-02：尾部里顶格的代码块提前成框，见 `StreamingMarkdownTail`。没有开围栏时
                // 仍是原来那一个 PendingMarkdownText。
                // 第 320 条：尾巴里不露画图引用（写完的、写了一半的都藏着），成块以后在那里出卡片。
                if !presentation.pendingText.isEmpty {
                    StreamingMarkdownTailView(text: WidgetReference.hidingInTail(presentation.pendingText), sessionID: sessionID)
                        .background(ChatReadingAnchorMarker(id: completionIdentity?.streamID ?? sessionID))
                }
            }
        }
        // Give the outer message list the whole known extent. Fixing only each
        // group still leaves the nested LazyVStack free to estimate the sum;
        // keyboard/send changes can multiply those estimates for a tall row.
        .frame(height: presentation.completedBlocks == nil ? nil : preparation.height(of: presentation.renderBlocks), alignment: .top)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            preparationWidth = width
            materialization.validate(width: width, environment: preparation.environment,
                                     renderRevision: parseModel.presentation.renderRevision)
        }
        .onGeometryChange(for: CGFloat.self) {
            $0.frame(in: .named(PreparedRowViewport.coordinateSpace)).minY
        } action: { materialization.noteStackTop($0) }
        .onChange(of: preparation.environment) { _, environment in
            materialization.validate(width: preparationWidth, environment: environment,
                                     renderRevision: parseModel.presentation.renderRevision)
        }
        .preference(key: RichMessagePreparationWidthKey.self,
                    value: completionIdentity?.isReasoning == true ? 0 : preparationWidth)
        .task(id: MarkdownPreparationRequest(blockCount: presentation.renderBlocks.count,
            renderRevision: presentation.renderRevision, context: preparation.key)) {
            guard preparationWidth > 0 else { return }
            if let presentationActivity, !(await presentationActivity.waitUntilActive()) { return }
            if preparedEnvironment != preparation.key {
                preparedEnvironment = preparation.key
                preparedBlockCount = 0
            }
            // Blocks are append-only between resets, so what still needs
            // preparing is a suffix. Filtering the whole list against a
            // growing `Set` was O(total blocks) on every publication — the
            // same shape as the flattening above, and the second half of why
            // a long answer got slower as it grew.
            let blocks = presentation.renderBlocks
            let pending = preparedBlockCount <= blocks.count
                ? Array(blocks[preparedBlockCount...])
                : blocks
            guard !pending.isEmpty else { return }
            await preparation.prepare(pending, sessionID: sessionID)
            guard !Task.isCancelled else { return }
            preparedBlockCount = blocks.count
            preparationRevision &+= 1
        }
        .onAppear {
            parseModel.observePresentationActivity(presentationActivity)
            submitDisplayedDelta()
            submitCompletionIfNeeded()
        }
        .onChange(of: parseModel.presentation.renderRevision) { _, revision in
            materialization.validate(width: preparationWidth, environment: preparation.environment,
                                     renderRevision: revision)
        }
        .onChange(of: generation) { _, _ in
            parseModel.resetForNewGeneration(
                generation,
                sourceMutationRevision: sourceMutationRevision
            )
            // A new generation starts an empty document, so the prepared
            // prefix no longer describes what is on screen.
            preparedBlockCount = 0
            submitDisplayedDelta()
            submitCompletionIfNeeded()
        }
        .onChange(of: displayedCharacterCount) { _, _ in
            submitDisplayedDelta()
        }
        .onChange(of: parseModel.presentation.committedCharacterCount) { _, _ in
            // A display update may have been coalesced while a source
            // replacement was parsing. The replacement commit advances this
            // cursor, providing a deterministic resync hook for the newest
            // visible suffix.
            submitDisplayedDelta()
        }
        .onChange(of: parseModel.presentation.replacementCommitRevision) { _, _ in
            // The replacement can have the same Character count as the old
            // source, so the committed cursor alone may not change. Observe a
            // separate commit token to replay any suffix released meanwhile.
            //
            // A replacement is the only commit that puts content on screen
            // which was never visible before, so it is the only one whose
            // blocks are allowed to fade in; see MarkdownBlockAppearanceFade.
            MarkdownBlockAppearanceFade.noteReplacement(sessionID: sessionID)
            submitDisplayedDelta()
        }
        .onChange(of: sourceMutationRevision) { _, _ in
            // Carry the revision through the same entry point as cursor
            // updates. SwiftUI does not guarantee which `onChange` callback
            // runs first when both values change in one transaction.
            submitDisplayedDelta()
            submitCompletionIfNeeded()
        }
        .onChange(of: completionSource?.characterCount) { _, _ in
            submitCompletionIfNeeded()
        }
        .onDisappear {
            // A cover preserves this parser and its pending background result.
            // Actual row removal still cancels its work in the ordinary path.
            if presentationActivity?.isActive != false, keepAlive?.isOn != true { parseModel.stop() }
        }
    }

    /// 第一次算 body 时还没量到自己的宽度，按 cell 的行宽推算；推错了，量到真宽度时
    /// `validate` 会把占位全部换回真块。
    private func primeMaterialization(_ presentation: IncrementalMarkdownPresentation,
                                      preparation: MarkdownPreparationContext) {
        // 整篇解析完成后 `completedRenderBlocks` 才有值；`completedBlocks` 在沿用已挂载块时是 nil。
        // 第 43 条（10-17）：还在出字时也记账，只算已经写完的块（`renderBlocks`），正在写的尾巴不在里面。
        let streaming = !(presentation.completedRenderBlocks != nil && presentation.pendingText.isEmpty && sourceIsFinishing)
        materialization.prime(blocks: presentation.renderBlocks,
            renderRevision: presentation.renderRevision, preparedCount: preparedBlockCount,
            versionSwitch: presentation.versionSwitch,
            width: preparationWidth > 0 ? preparationWidth : MessageBubble.assistantBodyWidth(
                rowWidth: rowViewport?.rowWidth ?? 0, showsAvatar: theme.showsAssistantAvatar),
            environment: preparation.environment, scale: displayScale, sessionID: sessionID, viewport: rowViewport,
            streaming: streaming)
    }

    /// 第 305 条：翻到缓存里没有的版本时，换上之前用这一层的排版环境把块高量好（和准备阶段同一套量法，真量不估）。
    /// 思考、还没量到宽度时不量，照旧直接换。
    private func armVersionMeasurement(_ preparation: MarkdownPreparationContext) {
        guard completionIdentity?.isReasoning == false, preparation.width > 0 else {
            parseModel.measureBeforeVersionCommit = nil
            return
        }
        let sessionID = sessionID
        parseModel.measureBeforeVersionCommit = { blocks in
            await preparation.prepare(blocks, sessionID: sessionID)
        }
    }

    private func submitDisplayedDelta() {
        parseModel.setCompletionIdentity(completionIdentity, finished: sourceIsFinishing)
        if !sourceIsFinishing { parseModel.discardRestoredSource() }
        parseModel.submitDisplayed(
            generation: generation,
            displayedCharacterCount: displayedCharacterCount,
            sourceMutationRevision: sourceMutationRevision,
            source: model
        )
    }

    private func submitCompletionIfNeeded() {
        guard let completionSource else {
            return
        }
        parseModel.setCompletionIdentity(completionIdentity, finished: sourceIsFinishing)
        parseModel.submitCompletion(
            generation: generation,
            source: completionSource.text,
            characterCount: completionSource.characterCount,
            sourceMutationRevision: sourceMutationRevision
        )
    }
}

private struct StableMarkdownBlock: Identifiable, Sendable, Codable {
    let id: UUID
    let block: RichMarkdownBlock
    let layoutCost: MarkdownPageLayoutCost

    init(id: UUID, block: RichMarkdownBlock) {
        self.id = id
        self.block = block
        var cost = MarkdownPageLayoutCost()
        cost.add(block)
        layoutCost = cost
        #if DEBUG
        if DevelopmentDiagnostics.records(.markdownLayout) {
            MarkdownBlockMeasurementCache.note(id: id, kind: block.debugKind,
                cacheable: block.hasStableMeasurement)
        }
        #endif
        MarkdownBlockMeasurementCache.noteFormulas(id: id, sources: block.formulaSources)
    }
}

/// Materialize a bounded run of rich blocks together so their real heights are
/// known before scrolling within it. Only the containing runs are lazy. Runs
/// are append-stable: adding a block never moves the existing prefix between
/// view hierarchies, including when a stream becomes a completed document.
///
/// 2026-10-05 起，回答还在写时出现的页放进自己的显示宿主（`SealedMarkdownPageHost`），原因见那里。
private struct StableStreamingMarkdownPage: View, Equatable {
    let page: StableMarkdownPage
    let sessionID: UUID
    let environment: String
    let layoutEnvironment: String
    /// 同一条回答的所有页共用一个；占位换成真块时由它发布，页里的内容自己重算。
    let materialization: MarkdownBlockMaterialization
    /// 这一页第一次出现时回答还在写，才放进独立宿主；之后不再改，免得整页重建。
    ///
    /// 已经写完才出现的页（打开历史、滑到早就写完的回答）照旧挂在整篇正文那棵树上：
    /// 那时不会再来新字，封存没有收益，而第一次出现要多建一个宿主、在另一棵树里再排一遍。
    /// 2026-10-06 回归探针（scroll-jank，同一编译各三次）：长回答第一次滑进屏幕那一步，
    /// 封存 561～587ms、不封存 459～475ms（五次合计），其余各步一样。
    @State private var sealed: Bool
    @StateObject private var geometry = SealedMarkdownPageGeometry()
    // 封存页的宿主不继承这里的 SwiftUI 环境，块会读到的值在这里读出来带进去。
    @Environment(\.appThemeStyle) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.legibilityWeight) private var legibility
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.lineSpacing) private var lineSpacing
    @Environment(\.font) private var font
    @Environment(\.markdownInheritedForegroundColor) private var foregroundColor
    @Environment(\.chatScrollController) private var scrollController
    @Environment(\.chatPresentationActivity) private var presentationActivity
    @Environment(\.preparedRowViewport) private var rowViewport

    init(page: StableMarkdownPage, sessionID: UUID, environment: String, layoutEnvironment: String,
         materialization: MarkdownBlockMaterialization, sealsWhenCreated: Bool) {
        self.page = page
        self.sessionID = sessionID
        self.environment = environment
        self.layoutEnvironment = layoutEnvironment
        self.materialization = materialization
        _sealed = State(initialValue: sealsWhenCreated)
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.sessionID == rhs.sessionID && lhs.environment == rhs.environment
            && lhs.page.ids == rhs.page.ids
    }

    var body: some View {
        if sealed, SealedMarkdownPageHost.isEnabled {
            SealedMarkdownPageHost(
                page: page, sessionID: sessionID,
                layoutEnvironment: layoutEnvironment, materialization: materialization,
                inherited: SealedMarkdownEnvironment(
                    theme: theme, typeSize: typeSize, layoutDirection: layoutDirection,
                    legibility: legibility, locale: locale, colorScheme: colorScheme,
                    displayScale: displayScale, lineSpacing: lineSpacing, font: font,
                    foregroundColor: foregroundColor, scrollController: scrollController,
                    presentationActivity: presentationActivity, rowViewport: rowViewport),
                geometry: geometry, geometryRevision: geometry.revision)
        } else {
            StableMarkdownPageContent(page: page, sessionID: sessionID,
                layoutEnvironment: layoutEnvironment, materialization: materialization)
        }
    }
}

/// 一页里的块：按存好的尺寸摆放；还没真正排版的块先放同高占位。
private struct StableMarkdownPageContent: View {
    let page: StableMarkdownPage
    let sessionID: UUID
    let layoutEnvironment: String
    @ObservedObject var materialization: MarkdownBlockMaterialization

    var body: some View {
        StableMarkdownPageLayout(ids: page.ids, environment: layoutEnvironment) {
            ForEach(page.blocks) { item in
                if let height = materialization.placeholderHeight(item.id) {
                    MarkdownBlockPlaceholder(id: item.id, height: height)
                } else {
                    // 重画没画上的块，换个身份让 SwiftUI 拆掉重建（`MarkdownBlockMaterialization.verifyRestored`）。
                    StableMarkdownBlockView(item: item, sessionID: sessionID).equatable()
                        .id(materialization.rebuildToken(item.id))
                }
            }
        }
    }
}

/// 写完的一页放进自己的显示宿主，也就是独立的一棵 SwiftUI 视图树。只用于回答还在写时
/// 出现的页（`StableStreamingMarkdownPage.sealed`）。
///
/// 2026-10-05 本机压测：正文写完的块不再解析、尺寸也有缓存，可它们和正在长的尾巴
/// 挂在同一棵树上。每来一口新字，SwiftUI 都把整棵树标记、检查一遍
/// （`AG::Graph::propagate_dirty`、`UpdateStack::update`），9 万字时每口约 210ms，
/// 同样长的思考持平（思考写完的部分只是几个 UIKit 文本框）。放进独立宿主后，外层
/// 那棵树里每页只剩这一格，新字碰不到页里的块。对照实验见
/// tests/results/20261005-long-reasoning-ruler/RESULTS.md §10，改后的测量见
/// tests/results/20261005-sealed-pages/RESULTS.md。
///
/// - 尺寸：外层量这一格时，按宽度取 `Coordinator` 存好的高度；没有才让宿主当场量一次
///   （`UIHostingController.sizeThatFits`，页里各块的尺寸本来就有缓存）。
/// - 页里变高：公式图画好时，`publishFormulaGeometryChange` 作废块尺寸的同一刻通知
///   这里重量，和页里换上图在同一次更新里生效。其余情况（图片下载完等）靠页里报回的
///   自然高度兜底，最多晚一帧。
/// - 显示设置由 `SealedMarkdownEnvironment` 一项项带进去。
private struct SealedMarkdownPageHost: UIViewControllerRepresentable {
    /// 回归副本里可以关掉，用同一份编译对照"封存 / 不封存"。
    static let isEnabled = true

    let page: StableMarkdownPage
    let sessionID: UUID
    let layoutEnvironment: String
    let materialization: MarkdownBlockMaterialization
    let inherited: SealedMarkdownEnvironment
    let geometry: SealedMarkdownPageGeometry
    /// 只用来让外层在页里变高后重新量这一格。
    let geometryRevision: UInt64

    /// 页里内容由什么决定。只有它变了才换宿主的根视图。
    ///
    /// 不含页的 `environment`（准备阶段的键，带宽度）：页里用不到它，宽度由外层的提案给。
    /// 2026-10-06 回归探针：它在一行刚建出来时会从宽度 0 变成实际宽度，算进来的话，
    /// 每页建出来后都要白白换一次根视图、整页再量一次。
    struct Key: Equatable {
        let ids: [UUID]
        let sessionID: UUID
        let layoutEnvironment: String
        let materialization: ObjectIdentifier
        let inherited: SealedMarkdownEnvironment
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> UIHostingController<SealedMarkdownPageRoot> {
        let coordinator = context.coordinator
        let host = UIHostingController(rootView: root(coordinator))
        host.safeAreaRegions = []
        host.sizingOptions = []
        host.view.backgroundColor = .clear
        host.overrideUserInterfaceStyle = inherited.colorScheme == .dark ? .dark : .light
        coordinator.attach(geometry: geometry, key: key, ids: page.ids)
        return host
    }

    func updateUIViewController(_ host: UIHostingController<SealedMarkdownPageRoot>, context: Context) {
        let coordinator = context.coordinator
        coordinator.geometry = geometry
        let key = self.key
        guard coordinator.key != key else { return }
        host.overrideUserInterfaceStyle = inherited.colorScheme == .dark ? .dark : .light
        host.rootView = root(coordinator)
        coordinator.contentChanged(key: key, ids: page.ids)
    }

    func sizeThatFits(_ proposal: ProposedViewSize,
                      uiViewController host: UIHostingController<SealedMarkdownPageRoot>,
                      context: Context) -> CGSize? {
        context.coordinator.size(for: proposal, host: host)
    }

    static func dismantleUIViewController(_ host: UIHostingController<SealedMarkdownPageRoot>,
                                          coordinator: Coordinator) {
        coordinator.detach()
    }

    private var key: Key {
        Key(ids: page.ids, sessionID: sessionID,
            layoutEnvironment: layoutEnvironment, materialization: ObjectIdentifier(materialization),
            inherited: inherited)
    }

    private func root(_ coordinator: Coordinator) -> SealedMarkdownPageRoot {
        SealedMarkdownPageRoot(
            page: page, sessionID: sessionID, layoutEnvironment: layoutEnvironment,
            materialization: materialization, inherited: inherited,
            onNaturalSize: { [weak coordinator] size in coordinator?.innerReported(size) })
    }

    @MainActor
    final class Coordinator {
        fileprivate(set) var key: Key?
        weak var geometry: SealedMarkdownPageGeometry?
        /// 这一页的块。公式图画好时按它判断这一页要不要重量。
        private(set) var blockIDs: Set<UUID> = []
        /// 按宽度存的自然高度，最近用到的在最后。外层一次更新里会按两三个宽度来问。
        private var heights: [(width: CGFloat, height: CGFloat)] = []
        private var lastHeight: CGFloat = 0
        private var remeasureScheduled = false

        func attach(geometry: SealedMarkdownPageGeometry, key: Key, ids: [UUID]) {
            self.geometry = geometry
            self.key = key
            blockIDs = Set(ids)
            SealedMarkdownPageRegistry.register(self)
        }

        func contentChanged(key: Key, ids: [UUID]) {
            self.key = key
            blockIDs = Set(ids)
            heights.removeAll()
        }

        func detach() {
            SealedMarkdownPageRegistry.unregister(self)
        }

        func size(for proposal: ProposedViewSize,
                  host: UIHostingController<SealedMarkdownPageRoot>) -> CGSize {
            // 与 `StableMarkdownPageLayout` 一样：宽度不是正数的询问来自外层的探测，
            // 不当场量（零宽排字最贵又没用），给上一次的高度。
            guard let width = proposal.width, width.isFinite, width > 0 else {
                return CGSize(width: 0, height: lastHeight)
            }
            if let index = heights.lastIndex(where: { $0.width == width }) {
                let entry = heights[index]
                if index != heights.count - 1 {
                    heights.remove(at: index)
                    heights.append(entry)
                }
                lastHeight = entry.height
                return CGSize(width: width, height: entry.height)
            }
            let height = host.sizeThatFits(in: CGSize(width: width, height: 0)).height
            remember(width: width, height: height)
            return CGSize(width: width, height: height)
        }

        /// 页里排版后报回的自然尺寸。和存的不一样，说明页里自己变高了（图片下载完等）：
        /// 存下来，再让外层重量这一格。
        func innerReported(_ size: CGSize) {
            guard size.width > 0, size.height.isFinite else { return }
            if let entry = heights.last(where: { $0.width == size.width }),
               abs(entry.height - size.height) <= 0.5 { return }
            remember(width: size.width, height: size.height)
            guard !remeasureScheduled else { return }
            remeasureScheduled = true
            // 这时可能还在页里那棵树的更新过程中，推到下一轮再让外层重算，
            // 不在别人的更新里发布状态。
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.remeasureScheduled = false
                self.geometry?.invalidate()
            }
        }

        /// 公式图画好，这一页里有块的尺寸作废了：清掉存的高度，让外层这一轮就重量。
        func contentGeometryChanged() {
            heights.removeAll()
            geometry?.invalidate()
        }

        private func remember(width: CGFloat, height: CGFloat) {
            heights.removeAll { $0.width == width }
            heights.append((width, height))
            if heights.count > 3 { heights.removeFirst() }
            lastHeight = height
        }
    }
}

/// 外层靠它知道"页里的高度变了，再量一次这一格"。
@MainActor
private final class SealedMarkdownPageGeometry: ObservableObject {
    @Published private(set) var revision: UInt64 = 0
    func invalidate() { revision &+= 1 }
}

/// 活着的封存页。公式图画好时，`MarkdownBlockMeasurementCache.publishFormulaGeometryChange`
/// 按块找到含这个公式的页，让它们和页里换图在同一次更新里重量。
@MainActor
private enum SealedMarkdownPageRegistry {
    private static let live = NSHashTable<SealedMarkdownPageHost.Coordinator>.weakObjects()

    static func register(_ coordinator: SealedMarkdownPageHost.Coordinator) { live.add(coordinator) }
    static func unregister(_ coordinator: SealedMarkdownPageHost.Coordinator) { live.remove(coordinator) }

    static func noteGeometryChange(_ blockIDs: Set<UUID>) {
        for coordinator in live.allObjects where !coordinator.blockIDs.isDisjoint(with: blockIDs) {
            coordinator.contentGeometryChanged()
        }
    }

    /// `publishFormulaGeometryChange` 不在主线程隔离里声明，调用方实际都在主线程。
    nonisolated static func noteGeometryChangeFromAnyContext(_ blockIDs: Set<UUID>) {
        guard !blockIDs.isEmpty else { return }
        if Thread.isMainThread {
            MainActor.assumeIsolated { noteGeometryChange(blockIDs) }
        } else {
            Task { @MainActor in noteGeometryChange(blockIDs) }
        }
    }
}

/// 封存页里那棵树的根：带上外层的显示设置，报回内容的自然尺寸。
private struct SealedMarkdownPageRoot: View {
    let page: StableMarkdownPage
    let sessionID: UUID
    let layoutEnvironment: String
    let materialization: MarkdownBlockMaterialization
    let inherited: SealedMarkdownEnvironment
    let onNaturalSize: @MainActor (CGSize) -> Void

    var body: some View {
        SealedMarkdownPageRootLayout {
            StableMarkdownPageContent(page: page, sessionID: sessionID,
                layoutEnvironment: layoutEnvironment, materialization: materialization)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { onNaturalSize($0) }
        }
        .modifier(SealedMarkdownEnvironmentModifier(environment: inherited))
    }
}

/// 宿主量高时给的提案高是 0：报内容的自然高度。显示时给的是外层排好的高：照单全收，
/// 内容贴顶摆放。这样页里刚变高、外层还没跟上的那一帧，内容只会往下多出一截，
/// 不会被宿主居中挪动位置。
private struct SealedMarkdownPageRootLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 0
        if let height = proposal.height, height > 0, height < 1e7 {
            return CGSize(width: width, height: height)
        }
        let natural = subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) ?? .zero
        return CGSize(width: width, height: natural.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                              proposal: ProposedViewSize(width: bounds.width, height: nil))
    }

    /// 同 `StableMarkdownBlockLayout`：不把对齐询问转发进整页。
    func explicitAlignment(
        of guide: HorizontalAlignment, in bounds: CGRect,
        proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) -> CGFloat? { nil }

    func explicitAlignment(
        of guide: VerticalAlignment, in bounds: CGRect,
        proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) -> CGFloat? { nil }
}

/// 封存页要原样带进去的显示设置。
///
/// 独立宿主不继承外层的 SwiftUI 环境，所以正文这一路上祖先设过、块会读到的值，
/// 都要读出来在页里再设一遍：
/// - `ChatView.messageRow`：主题、字号、方向、字重、语言、深浅色、缩放、阅读位置登记、聊天显示状态；
/// - `MessageBubble`：行距；
/// - `StreamingMarkdownPresentationBody`：文字颜色；
/// - `IncrementalStreamingMarkdownText`：可选中文字；
/// - `PreparedConversationList`：这一行的视口（第 43 条长段落分块用）。
///
/// 漏一项，封存页就会和不封存时长得不一样。
private struct SealedMarkdownEnvironment: Equatable {
    var theme: AppThemeStyle
    var typeSize: DynamicTypeSize
    var layoutDirection: LayoutDirection
    var legibility: LegibilityWeight?
    var locale: Locale
    var colorScheme: ColorScheme
    var displayScale: CGFloat
    var lineSpacing: CGFloat
    var font: Font?
    var foregroundColor: Color
    var scrollController: ChatScrollController?
    var presentationActivity: ChatPresentationActivity?
    /// 第 43 条：长段落分块要知道这一行离屏幕多远。
    var rowViewport: PreparedRowViewport?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.theme == rhs.theme && lhs.typeSize == rhs.typeSize
            && lhs.layoutDirection == rhs.layoutDirection && lhs.legibility == rhs.legibility
            && lhs.locale == rhs.locale && lhs.colorScheme == rhs.colorScheme
            && lhs.displayScale == rhs.displayScale && lhs.lineSpacing == rhs.lineSpacing
            && lhs.font == rhs.font && lhs.foregroundColor == rhs.foregroundColor
            && lhs.scrollController === rhs.scrollController
            && lhs.presentationActivity === rhs.presentationActivity
            && lhs.rowViewport === rhs.rowViewport
    }
}

private struct SealedMarkdownEnvironmentModifier: ViewModifier {
    let environment: SealedMarkdownEnvironment

    func body(content: Content) -> some View {
        content
            .lineSpacing(environment.lineSpacing)
            .font(environment.font)
            .foregroundStyle(environment.foregroundColor)
            .environment(\.markdownInheritedForegroundColor, environment.foregroundColor)
            .environment(\.appThemeStyle, environment.theme)
            // 第 86 条：文件链接（`wenxia-file:`）。
            .environment(\.openURL, ConversationFileLink.openURLAction)
            .dynamicTypeSize(environment.typeSize)
            .environment(\.layoutDirection, environment.layoutDirection)
            .environment(\.legibilityWeight, environment.legibility)
            .environment(\.locale, environment.locale)
            .environment(\.colorScheme, environment.colorScheme)
            .environment(\.displayScale, environment.displayScale)
            .environment(\.chatScrollController, environment.scrollController)
            .environment(\.chatPresentationActivity, environment.presentationActivity)
            .environment(\.preparedRowViewport, environment.rowViewport)
    }
}

/// 还没真正排版的块：与缓存里的块高一样高，阅读锚点照常登记。
private struct MarkdownBlockPlaceholder: View {
    let id: UUID
    let height: CGFloat

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity, minHeight: height, maxHeight: height)
            .background { ChatReadingAnchorMarker(id: id) }
            .accessibilityHidden(true)
    }
}

/// 一条回答里的块离屏幕多远、留多少（问题清单第 43 条，用户 10-14、10-17 定）。三档：
/// 1. 屏幕附近：块和它画好的图都留着；
/// 2. 远一些：块留着，只清掉它画好的图（`cleared`），回到附近时要求重画——不重建、不重排，回来几乎不花时间；
/// 3. 更远：换成同高占位（`placeholders`），只留高度；只留块不留图的超过 `MarkdownDrawBudget.boxLimit` 个时，最远的落到这一档。
///
/// 2026-10-03 真机切换探针：切到长富文本对话时，底部那条回答的 120 个块在一次 apply
/// 里全部上屏，主线程连续卡 0.46 秒。块高在准备阶段已经量好、放在 `MarkdownBlockMeasurementCache` 里，
/// 页面布局本来就按缓存高度摆放，所以占位和真块一样高，换上真块时不会跳。
///
/// - 打开时就已写完的回答：只排屏幕上下各一屏和整个对话最底下两屏，其余放占位，不再空闲补满。
/// - 正在出字的回答也记账（只清图、不换占位），写完照常。
/// - 按估算的图的大小（块高 × 宽 × 倍数² × 4）记账，超了由 `MarkdownDrawBudget` 处理。
/// - 高度记在 `Entry` 上：内存警告会清掉高度缓存，占位照样知道多高。
///
/// 清图靠的是 SwiftUI 画字的图层（`CGDrawingLayer`）和系统文字框的字图层被清掉以后、`setNeedsDisplay` 会照常重画。
/// 这不是写进文档的行为（2026-10-17 实验：`tests/results/20261017-drop-picture-in-app/RESULTS.md`），所以回来以后
/// 会查一遍：没画上的块推倒重建；查之前等多久见 `MarkdownDrawBudget.redrawWait`（第 249 条起没画上只放宽等待，不再关掉清图）。
///
/// 高度不在缓存里的块（网络图片、HTML 等）不换占位、不清图。带公式的块和正文一样三档（2026-10-27 用户："公式要清除的
/// 和正文一样的方式啊"；10-14 本来就这么定，代码一直没做到），只是要等公式画好、按画好的样子量过高度才算（公式还在画的块
/// 量到的是临时高度，`MarkdownBlockMeasurementCache.unresolvedBlockIDs`）。只有公式图的块找不到能清的字图层，轮到它就直接换占位。
/// 宽度或排版环境一变，占位全部换成真块、清掉的图全部要求重画，等新的高度量好再重新决定；整篇重新解析时占位换回真块，
/// 清了图的块按身份留着。
@MainActor
private final class MarkdownBlockMaterialization: ObservableObject, PreparedRowViewportObserver {
    /// `top` 只累加了已知高度。高度不在缓存里的块记作 0，它们让后面块的真实位置
    /// 再往下一些，最多多出"行高减已知高度"；`exact` 表示前面没有这种块，量到正文顶端后位置就是准的。
    /// `reclaimable`：高度量好了（带公式的要公式都画好），可以换占位、清图。所有块都算进每个对话的预算：
    /// 表格 2026-10-21 起（用户："可以算进去"），按实际画着的块记账；带公式的 2026-10-27 起（以前豁免，长对话里涨到 310 MB 清不掉）。
    fileprivate struct Entry {
        let id: UUID; let top: CGFloat; let height: CGFloat
        let reclaimable: Bool; let exact: Bool
    }
    /// 预算挑块时护住哪些：`window` 屏幕上下各一屏和最底下两屏；`visible` 只护看得见的和最底下两屏；`nothing` 全都能动。
    fileprivate enum Protection { case window, visible, nothing }

    @Published private(set) var revision: UInt64 = 0
    private let eligible: Bool
    /// 进来时就已写完：第一次决定时远的块直接放占位。
    private let startsSparse: Bool
    private var primed = false
    /// 第 305 条：上一次按"刚翻过来"决定的是第几次翻版本（`IncrementalMarkdownParseModel.versionSwitchRevision`）。
    private var decidedVersionSwitch: UInt64 = 0
    #if DEBUG
    /// 第 305 条回归看：这一份最近一次决定的结果（全局事件里混着隐藏格子里的那份，分不清）。
    var regressionLastPrime = ""
    #endif
    /// 上一次决定用的是哪一版块、哪一份高度；一样就不再决定。
    private var decidedKey: String?
    private var lastPrime: CFTimeInterval = 0
    fileprivate private(set) var sessionID: UUID?
    /// 正在出字：只清图，不换占位（换了会让写好的页重算）。
    fileprivate private(set) var isStreaming = false
    private var placeholders: [UUID: CGFloat] = [:]
    /// 第二档：清掉了图的块 → 清掉的图层（弱引用）。系统文字框分块的段落（`ChunkedTextContainer`）自己管图，这里只记一个空表。
    private var cleared: [UUID: NSHashTable<CALayer>] = [:]
    /// 刚要求重画的块，下一轮预算时查有没有真画上。
    private var restored: [UUID: (layers: NSHashTable<CALayer>, at: CFTimeInterval)] = [:]
    /// 清了图又换成占位、界面还没拆的块的图层：占位还没画出来就又撤掉（滑回来了）时，块原样留着，要叫这些图层重画。
    private var swapped: [UUID: NSHashTable<CALayer>] = [:]
    /// 重画没画上、要推倒重来的块：数字一变，页面给这一块换身份，SwiftUI 拆掉重建（不靠占位先画出来再撤掉的时序）。
    private var rebuilds: [UUID: Int] = [:]
    fileprivate private(set) var entries: [Entry] = []
    private var key = ""
    private var renderRevision: UInt64 = 0
    private var knownHeight: CGFloat = 0
    private var hasUnknownHeights = false
    /// 正文这一摞在行内的顶端。第一次排版前不知道，按 0 到"行高减正文高"之间都可能来估。
    private var stackTop: CGFloat?
    fileprivate private(set) weak var viewport: PreparedRowViewport?
    /// 一点高的图多少字节：宽 × 倍数² × 4。
    private var bytesPerPoint: CGFloat = 0
    /// 预算紧：只把看得见的换上真块，不提前排上下各一屏。
    fileprivate var tight = false
    private var unpublished = false
    /// 这一轮预算里行内画着图的图层，按行内的上边排好（`layersInRow`），一轮只扫一次。
    private var passLayers: [(minY: CGFloat, maxY: CGFloat, layer: CALayer)]?
    /// 同一轮扫到的块锚点：块的身份 → 行内的上下边。
    private var passMarkers: [UUID: (minY: CGFloat, maxY: CGFloat)]?

    init(eligible: Bool, startsSparse: Bool) {
        self.eligible = eligible
        self.startsSparse = startsSparse
        #if DEBUG
        Self.live.add(self)
        #endif
    }

    #if DEBUG
    /// 回归用：当前还活着的实例（弱引用）。
    static let live = NSHashTable<MarkdownBlockMaterialization>.weakObjects()
    /// 只给回归和压测探针看：每次决定的结果、整批换回真块的原因、预算处理了几块。
    static var events: [String] = []
    fileprivate static func note(_ event: @autoclosure () -> String) {
        guard DevelopmentDiagnostics.records(.sessionSwitch) || DevelopmentDiagnostics.records(.markdownLayout),
              events.count < 400 else { return }
        events.append(String(format: "%.3f ", CACurrentMediaTime()) + event())
    }
    var regressionClearedIDs: Set<UUID> { Set(cleared.keys) }
    /// 回归和内存探针用：这个回答占的预算（画着的图加只留着的框），含表格、公式。
    var regressionBudgetBytes: Int { drawnBytes }
    /// 回归用：要求重画了、还没查的块；推倒重来过几块。
    var regressionPendingRestores: Int { restored.count }
    var regressionRebuildCount: Int { rebuilds.values.reduce(0, +) }
    /// 回归用：不真的叫图层重画，模拟"重画没画上"，看推倒重来能不能补上。
    static var regressionSkipRedraw = false
    #else
    fileprivate static func note(_ event: @autoclosure () -> String) {}
    #endif

    var hasPlaceholders: Bool { !placeholders.isEmpty }
    func placeholderHeight(_ id: UUID) -> CGFloat? { placeholders[id] }
    func rebuildToken(_ id: UUID) -> Int { rebuilds[id] ?? 0 }

    /// 能做决定时在 body 里调用。只改内部状态、不发布，紧接着的页面 body 直接读到。
    /// `preparedCount` 变了说明又量好了一批高度，再决定一次。正在出字时每秒最多决定一次。
    /// `versionSwitch`：第 305 条，翻到另一个写完的版本、换上了整篇新的块，这次决定和刚进来一样，远的块直接放占位。
    func prime(blocks: [StableMarkdownBlock], renderRevision: UInt64, preparedCount: Int, versionSwitch: UInt64 = 0,
               width: CGFloat, environment: String, scale: CGFloat, sessionID: UUID, viewport: PreparedRowViewport?,
               streaming: Bool) {
        guard eligible else { return }
        let attempt = "\(renderRevision)-\(preparedCount)-\(versionSwitch)-\(width)-\(environment)-\(streaming)"
        guard decidedKey != attempt else { return }
        let now = CACurrentMediaTime()
        if streaming, primed, isStreaming, now - lastPrime < 1 { return }
        decidedKey = attempt
        lastPrime = now
        guard let viewport, width > 1, blocks.count > 1 else {
            Self.note("skip viewport=\(viewport != nil) window=\(viewport?.window != nil) width=\(width) blocks=\(blocks.count)")
            return
        }
        // 第一次就放占位要知道屏幕在哪；不知道就当场全排，交给预算收。
        let switched = versionSwitch != decidedVersionSwitch
        let sparse = ((!primed && startsSparse) || switched) && !streaming && viewport.window != nil
        var built: [Entry] = []
        var y: CGFloat = 0
        var unknown = 0
        let drawingFormulas = MarkdownBlockMeasurementCache.unresolvedBlockIDs(blocks.map(\.id))
        for item in blocks {
            let cached = MarkdownBlockMeasurementCache.value(
                for: .init(id: item.id, width: width, environment: environment))
            let height = cached.map(\.height).flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
            built.append(Entry(id: item.id, top: y, height: height ?? 0,
                               reclaimable: height != nil && !drawingFormulas.contains(item.id), exact: unknown == 0))
            if let height { y += height } else { unknown += 1 }
            y += 9
        }
        guard built.contains(where: \.reclaimable) else {
            Self.note("skip nothing cached width=\(width) blocks=\(blocks.count)")
            return
        }
        let firstDecision = !primed
        primed = true
        if sparse { decidedVersionSwitch = versionSwitch }
        isStreaming = streaming
        entries = built
        let before = placeholders
        let reclaimable = Set(built.filter(\.reclaimable).map(\.id))
        // 已经是占位的块，只要还在、还能换，就留着占位，高度按这次量的。
        var next: [UUID: CGFloat] = [:]
        for entry in built where entry.reclaimable && (sparse || placeholders[entry.id] != nil) {
            next[entry.id] = entry.height
        }
        placeholders = next
        for (id, layers) in swapped where next[id] == nil {
            Self.redraw(layers)
            swapped[id] = nil
        }
        // 清了图的块不在了或者不能再清：不在了的随视图一起没了，还在的要求重画。
        for (id, layers) in cleared where !reclaimable.contains(id) {
            Self.redraw(layers)
            cleared[id] = nil
        }
        knownHeight = max(0, y - 9)
        hasUnknownHeights = unknown > 0
        key = "\(width)-\(environment)"
        self.renderRevision = renderRevision
        self.viewport = viewport
        self.sessionID = sessionID
        bytesPerPoint = width * scale * scale * 4
        if let range = revealRange { reveal(range, publish: false) }
        if sparse, let keep = viewport.keep { reveal(keep, publish: false) }
        // 页可能早就按旧的占位画好了（不是第一次决定、或者第一次决定得晚），占位变了要让页重算。
        // 这里在 body 里，不能当场发布，推到下一轮。
        if before != placeholders, !(firstDecision && before.isEmpty) {
            DispatchQueue.main.async { [weak self] in self?.revision &+= 1 }
        }
        #if DEBUG
        regressionLastPrime = "blocks=\(blocks.count) placeholders=\(placeholders.count) unknown=\(unknown) sparse=\(sparse)"
        #endif
        Self.note("prime blocks=\(blocks.count) placeholders=\(placeholders.count) cleared=\(cleared.count) unknown=\(unknown) width=\(width) window=\(viewport.window.map { "\(Int($0.lowerBound))...\(Int($0.upperBound))" } ?? "nil") row=\(Int(viewport.rowHeight)) known=\(Int(knownHeight)) sparse=\(sparse) streaming=\(streaming)")
        viewport.observe(self)
        MarkdownDrawBudget.track(self)
    }

    /// 宽度或排版环境变了：占位全部换成真块、清掉的图全部要求重画。块列表变了（出字时每写完一块、整篇重新解析）：
    /// 占位换成真块，清了图的块按身份留着（视图没换，图层还是那些），旧的块位置先留着——出字时前面的块不会挪，
    /// 滑回清了图的地方照样能按它们要求重画。都等新的高度量好再重新决定。
    func validate(width: CGFloat, environment: String, renderRevision: UInt64) {
        guard !entries.isEmpty else { return }
        let layoutChanged = width > 0 && "\(width)-\(environment)" != key
        guard layoutChanged || renderRevision != self.renderRevision else { return }
        Self.note("all key=\(key) now=\(width)-\(environment) revision=\(self.renderRevision)->\(renderRevision) left=\(placeholders.count) cleared=\(cleared.count)")
        self.renderRevision = renderRevision
        decidedKey = nil
        if layoutChanged {
            tight = false
            entries = []
            for layers in cleared.values { Self.redraw(layers) }
            cleared = [:]
            restored = [:]
        }
        for layers in swapped.values { Self.redraw(layers) }
        swapped = [:]
        guard !placeholders.isEmpty else { return }
        placeholders = [:]
        revision &+= 1
    }

    func noteStackTop(_ value: CGFloat) {
        guard value.isFinite, stackTop != value else { return }
        stackTop = value
        guard !placeholders.isEmpty || !cleared.isEmpty, let range = revealRange else { return }
        reveal(range, publish: true)
    }

    func preparedRowViewportDidChange(_ viewport: PreparedRowViewport) {
        guard let range = revealRange else { return }
        reveal(range, publish: true)
    }

    private var revealRange: ClosedRange<CGFloat>? { tight ? viewport?.visible : viewport?.window }

    /// 块在行内的顶端落在 [lowest, highest] 之间：正文顶端还没量到时，它可能在 0 到"行高减已知高度"之间；
    /// 量到之后，前面有高度未知的块的，还要再往下算上它们最多占的高度。
    private func offsets(_ entry: Entry) -> (lowest: CGFloat, highest: CGFloat) {
        let rowHeight = viewport?.rowHeight ?? 0
        guard let stackTop else { return (entry.top, entry.top + max(0, rowHeight - knownHeight)) }
        let slack = !entry.exact && hasUnknownHeights ? max(0, rowHeight - stackTop - knownHeight) : 0
        return (stackTop + entry.top, stackTop + entry.top + slack)
    }

    private func reveal(_ range: ClosedRange<CGFloat>, publish: Bool) {
        guard !placeholders.isEmpty || !cleared.isEmpty else { return }
        var changed = false, redrawn = 0
        for entry in entries {
            let (lowest, highest) = offsets(entry)
            if lowest > range.upperBound { break }
            guard highest + entry.height >= range.lowerBound else { continue }
            if placeholders[entry.id] != nil {
                placeholders[entry.id] = nil
                changed = true
                if let layers = swapped.removeValue(forKey: entry.id) { Self.redraw(layers) }
            }
            // 后台对话藏着看不见，清了的图先不重画（它跟着出字滑动时会反复画了又清），切回来时再画（`revealNow`）。
            if MarkdownDrawBudget.isCurrent(sessionID), let layers = cleared.removeValue(forKey: entry.id) {
                if let container = MarkdownDrawBudget.container(for: entry.id) {
                    container.refresh()
                } else {
                    Self.redraw(layers)
                    restored[entry.id] = (layers, CACurrentMediaTime())
                }
                redrawn += 1
            }
        }
        if redrawn > 0 { MarkdownDrawBudget.schedule() }
        guard changed, publish else { return }
        Self.note("reveal left=\(placeholders.count) cleared=\(cleared.count) top=\(stackTop.map { "\(Int($0))" } ?? "?")")
        revision &+= 1
        MarkdownDrawBudget.schedule()
    }

    /// 切回这个对话：屏幕附近清了图的块马上要求重画，占位换成真块。
    fileprivate func revealNow() {
        guard let range = revealRange else { return }
        reveal(range, publish: true)
    }

    /// 清了图的块被 SwiftUI 自己重画了（深浅色、主题变了等）：算回画着的。只画回来一部分的，其余的也要求重画，
    /// 不然那几层不再记着、回来时没人叫它们重画。
    fileprivate func reconcileCleared() {
        for (id, layers) in cleared where layers.count > 0 && layers.allObjects.contains(where: { $0.contents != nil }) {
            Self.redraw(layers)
            cleared[id] = nil
        }
    }

    private static func redraw(_ layers: NSHashTable<CALayer>) {
        #if DEBUG
        if regressionSkipRedraw { return }
        #endif
        for layer in layers.allObjects where layer.contents == nil { layer.setNeedsDisplay() }
    }

    // MARK: 预算用

    fileprivate var isTracked: Bool { !entries.isEmpty && viewport != nil && sessionID != nil }
    /// 只留块、不留图的有几个（第二档）。
    fileprivate var boxCount: Int { cleared.count }

    private enum State { case drawn, cleared, placeholder }
    private func state(_ id: UUID) -> State {
        placeholders[id] != nil ? .placeholder : cleared[id] != nil ? .cleared : .drawn
    }

    /// 这一块占的预算：画着的算图，只留块不留图的算框（用户 10-14 定"框和图合算"，每个框按 `MarkdownDrawBudget.boxBytes`），
    /// 占位不算。分块的长段落按它实际画着的块算图、按清了图还留着的块算框。
    fileprivate func bytes(_ index: Int) -> Int {
        let entry = entries[index]
        let current = state(entry.id)
        guard current != .placeholder else { return 0 }
        if let container = MarkdownDrawBudget.container(for: entry.id) {
            return container.drawnBytes + container.clearedCount * MarkdownDrawBudget.boxBytes
        }
        return current == .drawn ? Int(entry.height * bytesPerPoint) : MarkdownDrawBudget.boxBytes
    }

    /// 画着的图加只留着的框，每个对话和全 App 都按它算。
    fileprivate var drawnBytes: Int { entries.indices.reduce(0) { $0 + bytes($1) } }

    /// 可以往下降一档的块和它离屏幕多远，越大越先降。`clearedOnly`：只挑第二档的（拆成占位用）。
    /// 不在屏幕上的行只护最底下两屏，按离行底的远近排在最前面。
    /// 屏幕在哪知道就按它护（不看 `isDisplayed`：正在出字的那一行挂回格子时可能没收到"显示"通知，2026-10-17 review）。
    fileprivate func candidates(_ protection: Protection, clearedOnly: Bool = false) -> [(index: Int, distance: CGFloat)] {
        guard let viewport else { return [] }
        var guarded: [ClosedRange<CGFloat>] = []
        if protection != .nothing {
            if let keep = viewport.keep { guarded.append(keep) }
            if let range = protection == .window ? viewport.window : viewport.visible { guarded.append(range) }
        }
        let center = viewport.visible.map { ($0.lowerBound + $0.upperBound) / 2 }
        var result: [(index: Int, distance: CGFloat)] = []
        for (index, entry) in entries.enumerated() where entry.reclaimable {
            let current = state(entry.id)
            guard clearedOnly ? current == .cleared : current == .drawn else { continue }
            let (lowest, highest) = offsets(entry)
            let low = lowest, high = highest + entry.height
            if guarded.contains(where: { high >= $0.lowerBound && low <= $0.upperBound }) { continue }
            let distance = center.map { abs((low + high) / 2 - $0) } ?? (1e7 + viewport.rowHeight - low)
            result.append((index, distance))
        }
        return result
    }

    /// 第一档 → 第二档：清掉这一块画好的图。做不到（位置还不准、没找到图层）返回 false。
    fileprivate func clear(_ index: Int) -> Bool {
        let entry = entries[index]
        guard entry.reclaimable, state(entry.id) == .drawn else { return false }
        // 刚要求重画、还没查的作废：又清掉了，查的时候没图是应该的。
        restored[entry.id] = nil
        if let container = MarkdownDrawBudget.container(for: entry.id) {
            container.clearPictures(keepVisible: false)
            cleared[entry.id] = NSHashTable<CALayer>.weakObjects()
            return true
        }
        guard let host = viewport?.hostView else { return false }
        let layers = layersInRow(host)
        // 块的位置：先看块自己的阅读锚点（`ChatReadingAnchorMarker`，和块一样大），没有再按累加的高度算（前面有高度未知的块就不准，不清）。
        let low: CGFloat, high: CGFloat
        if let frame = passMarkers?[entry.id] {
            (low, high) = (frame.minY, frame.maxY)
        } else if entry.exact, let stackTop {
            (low, high) = (stackTop + entry.top, stackTop + entry.top + entry.height)
        } else {
            return false
        }
        // 画字的图层常比字的框多出几点（字形出头），按图层中线落在这一块里认；块间距 9 点，不会认到隔壁。
        let slack: CGFloat = 40
        // 按上边二分找起点，往后扫到上边超出这一块为止。
        var lo = 0, hi = layers.count
        while lo < hi { let mid = (lo + hi) / 2; if layers[mid].minY < low - slack { lo = mid + 1 } else { hi = mid } }
        let found = NSHashTable<CALayer>.weakObjects()
        var index = lo
        while index < layers.count, layers[index].minY <= high {
            let item = layers[index]
            let mid = (item.minY + item.maxY) / 2
            if mid >= low, mid <= high, item.maxY - item.minY <= high - low + slack, item.layer.contents != nil {
                item.layer.contents = nil
                found.add(item.layer)
            }
            index += 1
        }
        guard found.count > 0 else { return false }
        cleared[entry.id] = found
        return true
    }

    /// 行里能清的图层：SwiftUI 画字的图层，和系统文字框的字图层（它们清了以后会照 `setNeedsDisplay` 重画）。
    /// 图片之类的图层清了不会自己回来，不碰。
    private func layersInRow(_ host: UIView) -> [(minY: CGFloat, maxY: CGFloat, layer: CALayer)] {
        if let passLayers { return passLayers }
        var out: [(minY: CGFloat, maxY: CGFloat, layer: CALayer)] = []
        var markers: [UUID: (minY: CGFloat, maxY: CGFloat)] = [:]
        func visit(_ layer: CALayer) {
            if let marker = layer.delegate as? ChatReadingAnchorMarker.Marker, let id = marker.identity, !layer.bounds.isEmpty {
                let frame = layer.convert(layer.bounds, to: host.layer)
                markers[id] = (frame.minY, frame.maxY)
            } else if layer.contents != nil, Self.redrawable(layer), !layer.bounds.isEmpty {
                let frame = layer.convert(layer.bounds, to: host.layer)
                out.append((frame.minY, frame.maxY, layer))
            }
            layer.sublayers?.forEach(visit)
        }
        visit(host.layer)
        out.sort { $0.minY < $1.minY }
        passLayers = out
        passMarkers = markers
        return out
    }

    private static func redrawable(_ layer: CALayer) -> Bool {
        let name = NSStringFromClass(type(of: layer))
        if name.contains("CGDrawingLayer") { return true }
        if let view = layer.delegate as? UIView { return NSStringFromClass(type(of: view)).hasPrefix("_UITextLayout") }
        return false
    }

    /// 预算一轮结束：扔掉这一轮扫的图层表，把改了的发布出去。
    fileprivate func endPass() {
        passLayers = nil
        passMarkers = nil
        // 占位已经画出来、块拆掉了的不用再记。
        swapped = swapped.filter { $0.value.allObjects.contains { $0.superlayer != nil } }
        guard unpublished else { return }
        unpublished = false
        revision &+= 1
    }

    /// 降到第三档：换成同高占位。正在出字时不换（会让写好的页重算）。
    fileprivate func swap(_ index: Int) -> Bool {
        let entry = entries[index]
        guard entry.reclaimable, !isStreaming, state(entry.id) != .placeholder else { return false }
        if let layers = cleared.removeValue(forKey: entry.id), layers.count > 0 { swapped[entry.id] = layers }
        restored[entry.id] = nil
        placeholders[entry.id] = entry.height
        unpublished = true
        return true
    }

    /// 还有要求重画了、还没查的块：预算接着跑下一步，查完才停（不然要等下一次滑动才查，2026-10-17）。
    /// 返回最早那一块是什么时候要求的（第 249 条：预算按它睡到到点再查），没有是 nil。
    fileprivate var earliestRestore: CFTimeInterval? { restored.values.lazy.map { $0.at }.min() }

    /// 要求重画过的块，过一会儿查有没有真画上；没画上的推倒重来（`rebuilds`，页面换身份重建）。返回没画上、画上了各几块。
    fileprivate func verifyRestored() -> (failed: Int, passed: Int) {
        guard !restored.isEmpty else { return (0, 0) }
        let now = CACurrentMediaTime()
        var failed: [UUID] = []
        var passed = 0
        let wait = MarkdownDrawBudget.redrawWait
        for (id, record) in restored where now - record.at > wait {
            restored[id] = nil
            guard viewport?.isDisplayed == true else { continue }
            if record.layers.allObjects.contains(where: { $0.superlayer != nil && $0.contents == nil && !$0.bounds.isEmpty }) {
                failed.append(id)
            } else {
                passed += 1
            }
        }
        guard !failed.isEmpty else { return (0, passed) }
        for id in failed {
            cleared[id] = nil
            rebuilds[id, default: 0] += 1
        }
        revision &+= 1
        Self.note("redraw failed \(failed.count), rebuilding")
        return (failed.count, passed)
    }
}

/// 第 43 条（用户 10-14、10-17 定）：画好的图按估算的大小、只留着的框按每个 `boxBytes` 合起来记账，每个对话 150MB、全 App 500MB。
/// - 永远不扔、不受预算限制：屏幕上看得见的，每个对话最底下两屏。超了也只记日志。
/// - 一个对话超了：离屏幕最远的块先清图（第二档），图清完还超就把最远的框换成占位（第三档），再不提前排上下各一屏（`tight`）。
///   表格（2026-10-21 起，按实际画着的块记账）、带公式的块（10-27 起）都算进去。只留块不留图的超过 `boxLimit` 个，最远的也换成占位。
/// - 正在出字的对话（10-27 改，第 46 条）：也按 150MB（以前放宽到 300MB、不换占位、框不拆，长对话里清不下来）。
///   用户："出字肯定得清 但是可以缓慢的搞"：屏幕上下各一屏不动、不收紧，其余从最远的慢慢清——名额小（`streamingClears`、
///   `streamingSwaps`），步与步隔得久；正在写的那条回答照旧只清图、不换占位（`MarkdownBlockMaterialization.swap`）。
/// - 全 App 超了：最久没看的后台对话先全部清图、再拆框，连最底下两屏也动；当前对话不强扔。
/// - 内存警告：当前对话只留看得见的和最底下两屏，后台对话全清。
/// 清图不用重建界面，一步最多清 64 块；换占位要拆视图，一步只换几块：滑动中 4 块，停着 24 块。隔一会儿再下一步。
/// 清图名额用完就等下一步接着清；清不了的块才直接换占位。
@MainActor
enum MarkdownDrawBudget {
    #if DEBUG
    /// 回归里调小，验证各档。
    static var perConversationBytes = 150 * 1_048_576
    static var totalBytes = 500 * 1_048_576
    static var boxLimit = 300
    static var boxBytes = defaultBoxBytes
    /// 回归里改了预算以后，不等下一次滑动，直接按新预算检查一遍。
    static func regressionRebalance() { schedule() }
    /// 回归用：按"这一步失败几块、画上几块"喂给 `noteClearResults`，看等待放宽到哪一档；用完 `regressionResetRedrawWait` 恢复。
    static func regressionClearResults(failed: Int, passed: Int) { noteClearResults(failed: failed, passed: passed) }
    static func regressionResetRedrawWait() { redrawWaitLevel = 0 }
    #else
    static let perConversationBytes = 150 * 1_048_576
    static let totalBytes = 500 * 1_048_576
    static let boxLimit = 300
    static let boxBytes = defaultBoxBytes
    #endif
    /// 有回答正在出字时一步的名额和步与步的间隔：慢慢清，不和出字抢主线程（用户 10-27："可以缓慢的搞"）。
    static let streamingClears = 8
    static let streamingSwaps = 1
    /// 第 329 条（12-13 用户："正在看的话 缓存上限改成50mb 别的机制完全不变"）：子代理页按 50MB 算，退出就整层拆掉。
    static let subagentConversationBytes = 50 * 1_048_576
    /// 是子代理的对话（`ChatStore.publishSubagent` 登记）。
    static var subagentSessionIDs: Set<UUID> = []
    static let streamingStepMS = 250
    /// 只留块不留图时一个框还占多少：系统文字框实验每个约 0.16MB（`20261011-textkit2-research/RESULTS.md` §10）；
    /// SwiftUI 画的段落留着的视图按同样算，没单独量过。
    static let defaultBoxBytes = 167_772
    /// 第 249 条（2026-11-22，用户："这样稍微放款到1.5s"、"不能说一次误判后面都不生效"、"首次失败后第二次改成2s 第三次3s啥的"、
    /// 内存那边"直接改成触发式的"）：清了图的块要求重画以后，等这么久才查画上没有。先等 1.5 秒；这一步查出有没画上的，
    /// 下一次放宽一档（2、3、4 秒，最多 5 秒）；哪一步全画上了回到 1.5 秒。没画上的块照旧推倒重来（`rebuilds`），
    /// 清图不再关：超了预算下一步照样清。原来固定 0.12 秒、连着 3 块没画上就把清图关到重启 App——长对话压测（压到小核）里
    /// 主线程忙时一批 3～4 块同时算"没画上"，当场关掉，之后只剩每 250 毫秒换 1 块占位，显示缓存涨到 800 MB 以上。
    static let redrawWaitSteps: [CFTimeInterval] = [1.5, 2, 3, 4, 5]
    private(set) static var redrawWaitLevel = 0
    static var redrawWait: CFTimeInterval { redrawWaitSteps[redrawWaitLevel] }
    private(set) static var currentSessionID: UUID?
    private static var shown: [UUID: Int] = [:]
    private static var showCount = 0
    private static let live = NSHashTable<MarkdownBlockMaterialization>.weakObjects()
    /// 分块显示的长段落和表格，按块的身份找（第二档它们自己管图）。
    private static let containers = NSMapTable<NSUUID, AnyObject>.strongToWeakObjects()
    private static var pass: Task<Void, Never>?
    private static var warningObserver: NSObjectProtocol?
    private static var lastOverLog: CFTimeInterval = 0

    /// 这个对话显示出来了：它是当前对话，其余按看过的先后排。它藏在后面时可能被清过图，屏幕附近的马上要求重画。
    static func noteShown(_ id: UUID) {
        showCount += 1
        shown[id] = showCount
        currentSessionID = id
        for model in live.allObjects where model.sessionID == id { model.revealNow() }
        for case let container as any ChunkedDrawing in containers.objectEnumerator()?.allObjects ?? [] where container.sessionID == id {
            container.refresh()
        }
        ReasoningDrawBudget.noteShown(id)
        schedule()
    }

    /// 是不是正在看的对话（还没有对话显示过时都算）。
    static func isCurrent(_ id: UUID?) -> Bool { currentSessionID == nil || id == currentSessionID }

    fileprivate static func track(_ model: MarkdownBlockMaterialization) {
        live.add(model)
        observeWarnings()
        schedule()
    }

    static func register(_ container: any ChunkedDrawing, id: UUID) {
        containers.setObject(container, forKey: id as NSUUID)
        observeWarnings()
    }

    fileprivate static func container(for id: UUID) -> (any ChunkedDrawing)? {
        containers.object(forKey: id as NSUUID) as? any ChunkedDrawing
    }

    private static func observeWarnings() {
        guard warningObserver == nil else { return }
        warningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { _ in MainActor.assumeIsolated { memoryWarning() } }
    }

    fileprivate static func schedule() {
        guard pass == nil else { return }
        pass = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            while !Task.isCancelled, step() {
                // 第 249 条：只剩"等重画到点再查"（要等 1.5～5 秒）时不必每 80 毫秒跑一步，睡到到点，最多 0.5 秒醒一次
                // （醒来顺便接上这段时间里新来的预算活）。
                let interval = Double(gentle ? streamingStepMS : 80) / 1000
                let delay = restoreDue.map { min(max(interval, $0 - CACurrentMediaTime()), 0.5) } ?? interval
                try? await Task.sleep(for: .seconds(delay))
            }
            pass = nil
        }
    }

    /// 这一步只剩等重画到点再查时，最早一块到点的时刻；还有预算活要做时是 nil。
    private static var restoreDue: CFTimeInterval?

    /// 上一步时有回答正在出字：名额小、隔得久。
    private static var gentle = false

    #if DEBUG
    /// 回归用：跑过几步、清过几块、要求重画过几块。
    static var regressionSteps = 0, regressionClears = 0
    #endif

    /// 一步。还要接着做返回 true。
    private static func step() -> Bool {
        #if DEBUG
        regressionSteps += 1
        #endif
        let models = live.allObjects.filter(\.isTracked)
        guard !models.isEmpty else { return false }
        defer { for model in models { model.endPass() } }
        var failures = 0, passes = 0
        for model in models {
            model.reconcileCleared()
            let checked = model.verifyRestored()
            failures += checked.failed
            passes += checked.passed
        }
        noteClearResults(failed: failures, passed: passes)
        let scrolling = models.contains { $0.viewport?.isScrolling == true }
        gentle = models.contains(where: \.isStreaming)
        let clearQuota = gentle ? streamingClears : 64
        let swapQuota = gentle ? streamingSwaps : scrolling ? 4 : 24
        var clears = clearQuota, swaps = swapQuota
        var more = false
        let sessions = Dictionary(grouping: models) { $0.sessionID! }

        for (session, group) in sessions {
            let streaming = group.contains(where: \.isStreaming)
            let limit = subagentSessionIDs.contains(session) ? min(perConversationBytes, subagentConversationBytes) : perConversationBytes
            var counted = group.reduce(0) { $0 + $1.drawnBytes }
            if counted > limit {
                // 这一步的名额用完了：下一步接着做，也不提前收紧。出字时屏幕上下各一屏不动，不收紧。
                var paused = false
                let levels: [MarkdownBlockMaterialization.Protection] = streaming ? [.window] : [.window, .visible]
                for protection in levels {
                    if protection == .visible { for model in group { model.tight = true } }
                    let picks = group.flatMap { model in
                        model.candidates(protection).map { (model, $0.index, $0.distance) }
                    }
                        .sorted { $0.2 > $1.2 }
                    for (model, index, _) in picks {
                        guard counted > limit else { break }
                        // 清图名额用完就等下一步接着清，不拿换占位顶（换占位要拆界面，会卡；2026-10-17 review）。
                        guard clears > 0 else { paused = true; break }
                        let value = model.bytes(index)
                        if model.clear(index) {
                            clears -= 1
                            counted -= value - model.bytes(index)
                        } else if swaps > 0, model.swap(index) {
                            // 清不了的（位置不准、没找到图层、清图已经关了）才直接换占位。
                            swaps -= 1
                            counted -= value
                        } else if swaps == 0 {
                            paused = true
                            break
                        }
                    }
                    if counted <= limit || paused { break }
                    // 图清完了还超（框和图合算）：最远的只留块不留图的换成占位。正在写的那条不换（`swap` 拦）。
                    let boxes = group.flatMap { model in
                        model.candidates(protection, clearedOnly: true).map { (model, $0.index, $0.distance) }
                    }
                        .sorted { $0.2 > $1.2 }
                    for (model, index, _) in boxes {
                        guard counted > limit else { break }
                        let value = model.bytes(index)
                        // 拆了也省不下（框记 0）就不拆。
                        guard value > 0 else { continue }
                        guard swaps > 0 else { paused = true; break }
                        if model.swap(index) { swaps -= 1; counted -= value }
                    }
                    if counted <= limit || paused { break }
                }
                if counted > limit {
                    if paused { more = true } else { noteOver("conversation \(session)", bytes: counted) }
                }
            } else if counted < limit * 4 / 5 {
                for model in group { model.tight = false }
            }
            // 第三档：只留块不留图的太多，最远的换成占位（正在写的那条不换）。
            var boxes = group.reduce(0) { $0 + $1.boxCount }
            if boxes > boxLimit {
                let picks = group.flatMap { model in
                    model.candidates(.window, clearedOnly: true).map { (model, $0.index, $0.distance) }
                }.sorted { $0.2 > $1.2 }
                for (model, index, _) in picks where boxes > boxLimit {
                    guard swaps > 0 else { more = true; break }
                    if model.swap(index) { swaps -= 1; boxes -= 1 }
                }
            }
        }

        // 第 305 条：版本缓存（最多 50MB）也算在全 App 的 500MB 里。
        var total = models.reduce(0) { $0 + $1.drawnBytes } + CompletedMarkdownPresentationCache.pinnedBytes
        if total > totalBytes {
            // 还没显示过的（正要切过去的）算最新，不先清。
            let background = sessions.keys.filter { $0 != currentSessionID }
                .sorted { (shown[$0] ?? Int.max) < (shown[$1] ?? Int.max) }
            outer: for session in background {
                for model in sessions[session] ?? [] {
                    // 先清图，再把只留着的框换成占位。
                    for (index, _) in model.candidates(.nothing) {
                        guard total > totalBytes else { break outer }
                        guard clears > 0 else { more = true; break outer }
                        let value = model.bytes(index)
                        if model.clear(index) { clears -= 1; total -= value - model.bytes(index) }
                        else if swaps > 0, model.swap(index) { swaps -= 1; total -= value }
                        else if swaps == 0 { more = true; break outer }
                    }
                    for (index, _) in model.candidates(.nothing, clearedOnly: true) {
                        guard total > totalBytes else { break outer }
                        let value = model.bytes(index)
                        guard value > 0 else { continue }
                        guard swaps > 0 else { more = true; break outer }
                        if model.swap(index) { swaps -= 1; total -= value }
                    }
                }
            }
            if total > totalBytes, !more { noteOver("app", bytes: total) }
        }

        restoreDue = nil
        if let earliest = models.compactMap(\.earliestRestore).min() {
            if !more { restoreDue = earliest + redrawWait }
            more = true
        }

        let used = (clearQuota - clears) + (swapQuota - swaps)
        #if DEBUG
        regressionClears += clearQuota - clears
        #endif
        if used > 0 {
            MarkdownBlockMaterialization.note("budget reclaimed=\(used) clears=\(clearQuota - clears) more=\(more) gentle=\(gentle)")
        }
        return more
    }

    private static func memoryWarning() {
        // 第 305 条：内存紧先清版本缓存。
        CompletedMarkdownPresentationCache.dropPinnedVersions()
        var count = 0
        for model in live.allObjects where model.isTracked {
            let current = model.sessionID == currentSessionID
            if current { model.tight = true }
            for (index, _) in model.candidates(current ? .visible : .nothing) {
                if model.clear(index) || model.swap(index) { count += 1 }
            }
            model.endPass()
        }
        for case let container as any ChunkedDrawing in containers.objectEnumerator()?.allObjects ?? [] {
            container.clearPictures(keepVisible: true)
        }
        MarkdownBlockMaterialization.note("budget memory warning reclaimed=\(count)")
    }

    /// 这一步查出有没画上的：下一次多等一档（`redrawWaitSteps`，到 5 秒为止）；全画上了回到第一档（用户 10-17"画上一次就重新数"）。
    private static func noteClearResults(failed: Int, passed: Int) {
        guard failed > 0 else {
            if passed > 0 { redrawWaitLevel = 0 }
            return
        }
        DrawBudgetLog.redrawFailed(failed, waited: redrawWait)
        redrawWaitLevel = min(redrawWaitLevel + 1, redrawWaitSteps.count - 1)
    }

    /// 只剩不能扔的部分还超：照常显示，记一条（最多 10 秒一条）。
    private static func noteOver(_ scope: String, bytes: Int) {
        let now = CACurrentMediaTime()
        guard now - lastOverLog > 10 else { return }
        lastOverLog = now
        DrawBudgetLog.over(scope, megabytes: bytes / 1_048_576)
        MarkdownBlockMaterialization.note("budget over \(scope) \(bytes / 1_048_576)MB")
    }
}

private struct StableMarkdownPage: Identifiable {
    let blocks: [StableMarkdownBlock]
    /// Derived once, when the page is grouped. The equality check that lets
    /// SwiftUI skip an unchanged page and the layout identity both need it, and
    /// each used to re-derive it with `map` per publication — so keeping a page
    /// unchanged still cost a walk of that page plus two array allocations.
    let ids: [UUID]
    var id: UUID { ids[0] }

    init(blocks: [StableMarkdownBlock]) {
        self.blocks = blocks
        self.ids = blocks.map(\.id)
    }

    /// `previous`：结束核对后重分页时传核对前的页，沿用原来每一页的起点（2026-10-09）。核对时内容对上的块沿用
    /// 原来的身份，常常只有中间一两块变了（例如列表里夹代码块：出字时被切成两段，整篇解析合成一个列表）。只按
    /// 三条上限贪心重分时，变化点那一页一旦多放或少放一块（比如这一页是放满 128 块才关上的），后面每一页的分界
    /// 都跟着错开，后面所有页都成了新页、整页重画（本机 10 万字 hazards 那组：提交之后主线程卡 2.8 秒）。原来某一页
    /// 从哪一块开始，遇到这一块就在它前面断开：没变的页原样保留（页的身份是第一块的身份），只有含变化的那几页重分。
    static func pages(_ blocks: [StableMarkdownBlock], keepingStartsOf previous: [Self] = []) -> [Self] {
        let starts = Set(previous.map(\.id))
        var pages: [Self] = [], current: [StableMarkdownBlock] = []
        var cost = MarkdownPageLayoutCost()
        for block in blocks {
            if !current.isEmpty && (current.count >= 128 ||
                cost.utf16 + block.layoutCost.utf16 > 24_000 ||
                cost.nodes + block.layoutCost.nodes > 1_024 || starts.contains(block.id)) {
                pages.append(Self(blocks: current))
                current = []
                cost = MarkdownPageLayoutCost()
            }
            current.append(block)
            cost.utf16 += block.layoutCost.utf16
            cost.nodes += block.layoutCost.nodes
        }
        if !current.isEmpty { pages.append(Self(blocks: current)) }
        return pages
    }

    /// 追加的块只重排最后一页（2026-10-08）。上面的分组是贪心的：前面的页是因为下一块放不下才关上的，
    /// 后面追加什么都不会改它们，所以结果和整篇重分一样，每口的工作量只看最后一页有多大。
    static func append(_ blocks: [StableMarkdownBlock], to pages: inout [Self]) {
        guard !blocks.isEmpty else { return }
        let reopened = pages.popLast()?.blocks ?? []
        pages.append(contentsOf: Self.pages(reopened + blocks))
    }
}

/// Computed once with the parsed block, not by walking text on scroll updates.
/// Huge indivisible blocks still use their existing bounded TextKit/table views.
private struct MarkdownPageLayoutCost: Sendable, Codable {
    var utf16 = 0
    var nodes = 0
    private var exceeded: Bool { utf16 > 24_000 || nodes > 1_024 }

    mutating func add(_ block: RichMarkdownBlock) {
        guard !exceeded else { return }
        nodes += 1
        switch block {
        case .heading(_, let content), .paragraph(let content): add(content)
        case .plainText(let text), .htmlBlock(let text), .codeBlock(_, let text): utf16 += text.utf16.count
        case .mathBlock(let math): utf16 += math.source.utf16.count
        case .unorderedList(let items), .orderedList(_, let items):
            for item in items { for child in item.blocks { add(child) } }
        case .blockquote(let blocks): for child in blocks { add(child) }
        case .table(let table):
            for cell in table.headers { add(cell) }
            for row in table.rows { for cell in row { add(cell) } }
        case .thematicBreak, .widget: break
        }
    }

    private mutating func add(_ content: [RichMarkdownInline]) {
        for inline in content {
            guard !exceeded else { return }
            nodes += 1
            switch inline {
            case .text(let text), .code(let text), .html(let text): utf16 += text.utf16.count
            case .math(let math): utf16 += math.source.utf16.count
            case .emphasis(let children), .strong(let children), .underline(let children),
                 .strikethrough(let children), .highlight(let children), .link(_, _, let children),
                 .image(_, _, let children), .scaled(_, let children): add(children)
            case .ruby(let children, let reading):
                utf16 += reading.utf16.count
                add(children)
            case .softBreak, .lineBreak: break
            }
        }
    }
}

/// Records the moment each rich block first becomes visible, so the appearance
/// animation can be designed against the real cadence rather than guessed.
/// Read only by the appearance-fade regression probe.
#if DEBUG
@MainActor
enum MarkdownBlockAppearanceRecorder {
    struct Event { let at: CFTimeInterval; let utf16: Int; let kind: String; let fades: Bool }
    static var events: [Event] = []
    static var seen: Set<UUID> = []
    static func reset() { events = []; seen = [] }
    static func record(id: UUID, utf16: Int, kind: String, fades: Bool, at: CFTimeInterval) {
        guard DevelopmentDiagnostics.records(.streaming), events.count < DevelopmentDiagnostics.sampleLimit,
              seen.insert(id).inserted else { return }
        events.append(Event(at: at, utf16: utf16, kind: kind, fades: fades))
    }
}
#endif

/// One block of a streaming answer, faded in as it arrives.
///
/// The parser commits blocks in batches — measured 2026-09-18: 68 blocks
/// arriving in 14 groups, 3 to 8 of them on the *same* frame, 120 to 410 ms
/// apart. Rich blocks had no appearance animation at all, so each group
/// snapped into place, which is the "abrupt" the fade is meant to remove.
///
/// The fade is per block rather than per glyph: a committed block is a whole
/// paragraph or list, and fading its own view costs one opacity animation
/// instead of the per-glyph mask work the plain-text tail needs.
private struct StableMarkdownBlockView: View, Equatable {
    let item: StableMarkdownBlock
    let sessionID: UUID
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var direction
    @Environment(\.legibilityWeight) private var legibility
    @Environment(\.locale) private var locale
    @Environment(\.lineSpacing) private var inheritedLineSpacing
    @State private var appearance: Double = 1

    init(item: StableMarkdownBlock, sessionID: UUID) {
        self.item = item
        self.sessionID = sessionID
        // 淡入的**起始值必须在挂载前就定下来**，不能等 `onAppear`。
        //
        // 旧写法是「初值 1 → `onAppear` 里砸到 0 → 再动画回 1」，而 `onAppear`
        // 跑在第一帧渲染**之后**，于是块先满不透明出现一帧、瞬间消失、再淡回来
        // —— 用户报告的"闭合渲染后消失又出现"就是它。
        //
        // init 阶段 `@Environment` 还没注入，所以读 `UIAccessibility` 的全局值；
        // 它与 `\.accessibilityReduceMotion` 取值一致。万一不一致，下面的
        // `onAppear` 会兜底把 appearance 收到 1，块绝不会留在透明状态。
        //
        // 流式接管的块在这里 `shouldFade` 为 false（字已经在纯文本尾巴里可见），
        // 起始值直接是 1，满不透明接续，不做任何亮度变化。
        let fades = !UIAccessibility.isReduceMotionEnabled
            && MarkdownBlockAppearanceFade.shouldFade(item, sessionID: sessionID)
        _appearance = State(initialValue: fades ? 0 : 1)
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.item.id == rhs.item.id && lhs.sessionID == rhs.sessionID
    }

    var body: some View {
        StableMarkdownBlockLayout(
            id: item.id, sessionID: sessionID, environment: "\(typeSize)-\(direction)-\(String(describing: legibility))-\(locale.identifier)-\(inheritedLineSpacing)",
            reusesMeasurement: item.block.hasStableMeasurement
        ) {
            MarkdownBlockView(block: item.block, sessionID: sessionID)
                .environment(\.markdownTopLevelBlock, true)
                .environment(\.markdownBlockID, item.id)
        }
        .opacity(appearance)
        .background { ChatReadingAnchorMarker(id: item.id) }
        .onAppear {
            #if DEBUG
            if DevelopmentDiagnostics.records(.streaming) {
                // `appearance` still holds the init-time starting value here, so
                // "< 1" is exactly "this mount began transparent and will fade".
                MarkdownBlockAppearanceRecorder.record(
                    id: item.id, utf16: item.layoutCost.utf16,
                    kind: item.block.debugKind, fades: appearance < 1,
                    at: CACurrentMediaTime())
            }
            #endif
            // Blocks that arrive together still fade together; staggering them
            // would delay text the reader is already waiting for.
            //
            // 这里**只负责动画到 1**，绝不再把 appearance 砸回 0 —— 起始值是
            // `init` 里就定好的，见那里的说明。
            guard !reduceMotion,
                  MarkdownBlockAppearanceFade.shouldFade(item, sessionID: sessionID),
                  appearance < 1 else {
                appearance = 1
                return
            }
            withAnimation(.easeOut(duration: MarkdownBlockAppearanceFade.duration)) {
                appearance = 1
            }
        }
    }
}

/// Decides which commits are worth fading.
///
/// 2026-09-19 晚改为**只给整段替换淡入**。此前任何"流式期间挂载的块"都淡入，
/// 但流式挂载的块是从纯文本活动尾部**接管**同一段字符：那些字上一帧已经在
/// 尾巴里可见，块却从 opacity 0 开始淡入，读起来就是"先出现、再灭、再淡回来"
/// 的一闪一闪（用户 2026-09-19 真机报告）。接管不是"新内容出现"，是"同一段字
/// 换载体"，不该有亮度变化，所以直接满不透明接续。
///
/// 只有 source replacement（切换变体／编辑重发／恢复）会把**屏幕上从未出现过**
/// 的内容整棵换上来，那种挂载才淡入。滚动回收、翻页、会话切换、EOF 后的收尾
/// 重排都不淡入 —— 它们挂载的都是已经看过的字。
@MainActor
private enum MarkdownBlockAppearanceFade {
    /// 2026-09-19 由 0.24 改为 0.08，按用户要求："动画要不极短时间出现并渲染
    /// 然后再sse后面的"。现在只作用于整段替换的挂载。
    static let duration: TimeInterval = 0.08
    /// A block larger than this is a whole document section; fading it would
    /// dim a screenful of text rather than soften an arrival.
    static let maximumUTF16 = 2_000
    /// How long after a replacement commit its mounted blocks still fade.
    /// Mounts land in the same transaction as the commit; anything later is
    /// append-streaming takeover and must not fade.
    private static let window: TimeInterval = 1.5
    private static var replacements: [UUID: CFTimeInterval] = [:]

    /// Called when a source replacement commits, so its blocks are eligible.
    static func noteReplacement(sessionID: UUID) {
        let now = CACurrentMediaTime()
        replacements = replacements.filter { now - $0.value < window }
        replacements[sessionID] = now
    }

    static func shouldFade(_ item: StableMarkdownBlock, sessionID: UUID) -> Bool {
        guard item.layoutCost.utf16 <= maximumUTF16,
              let replaced = replacements[sessionID] else { return false }
        return CACurrentMediaTime() - replaced < window
    }

    static func reset() { replacements.removeAll() }
}

/// Identity only — the task body reads the blocks itself. Carrying the id
/// array meant copying and hashing every block of the answer on every
/// publication, just to conclude that nothing had changed.
private struct MarkdownPreparationRequest: Hashable {
    let blockCount: Int
    let renderRevision: UInt64
    let context: String
}

struct RichMessagePreparationWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

@MainActor
private struct MarkdownPreparationContext {
    let width: CGFloat
    let typeSize: DynamicTypeSize
    let direction: LayoutDirection
    let legibility: LegibilityWeight?
    let locale: Locale
    let colorScheme: ColorScheme
    let scale: CGFloat
    var lineSpacing: CGFloat = 0
    var waitForIdle: (@MainActor () async -> Bool)? = nil

    var environment: String { "\(typeSize)-\(direction)-\(String(describing: legibility))-\(locale.identifier)-\(lineSpacing)" }
    var key: String { "\(width)-\(environment)-\(colorScheme)-\(scale)" }
    private var color: UIColor {
        UIColor.label.resolvedColor(with: UITraitCollection(userInterfaceStyle: colorScheme == .dark ? .dark : .light))
    }

    func height(of blocks: [StableMarkdownBlock]) -> CGFloat? {
        guard width > 0 else { return nil }
        var total = CGFloat(max(0, blocks.count - 1)) * 9
        for block in blocks {
            guard let size = MarkdownBlockMeasurementCache.value(for: .init(id: block.id, width: width, environment: environment)) else { return nil }
            total += size.height
        }
        return total
    }

    func prepare(_ blocks: [StableMarkdownBlock], sessionID: UUID) async {
        guard width.isFinite, width > 0 else { return }
        let lease = CompletedMarkdownPresentationCache.epoch
        let sessionLease = CompletedMarkdownPresentationCache.sessionEpoch(sessionID)
        await MarkdownBlockMeasurementCache.restore(blocks.map {
            .init(id: $0.id, width: width, environment: environment)
        })
        for item in blocks {
            if let waitForIdle, !(await waitForIdle()) { return }
            guard !Task.isCancelled, lease == CompletedMarkdownPresentationCache.epoch,
                  sessionLease == CompletedMarkdownPresentationCache.sessionEpoch(sessionID) else { return }
            SessionSwitchDiagnostics.count(.blockPreparationVisit, sessionID: sessionID)
            let measurementKey = MarkdownBlockMeasurementCache.Key(id: item.id, width: width, environment: environment)
            // Images are still prepared even when their saved geometry is present.
            await prepareFormulas(item.block)
            if let waitForIdle, !(await waitForIdle()) { return }
            guard !Task.isCancelled, lease == CompletedMarkdownPresentationCache.epoch,
                  sessionLease == CompletedMarkdownPresentationCache.sessionEpoch(sessionID) else { return }
            if item.block.allowsPreparedMeasurement,
               MarkdownBlockMeasurementCache.value(for: measurementKey) == nil {
                let blockProbe = SessionSwitchDiagnostics.stamp(sessionID)
                let view = MarkdownBlockView(block: item.block, sessionID: sessionID)
                    .environment(\.markdownTopLevelBlock, true)
                    .dynamicTypeSize(typeSize).environment(\.layoutDirection, direction)
                    .environment(\.legibilityWeight, legibility).environment(\.locale, locale)
                    .environment(\.colorScheme, colorScheme).environment(\.displayScale, scale)
                    .lineSpacing(lineSpacing)
                    .environment(\.chatScrollController, nil)
                let host = UIHostingController(rootView: view)
                host.safeAreaRegions = []
                host.overrideUserInterfaceStyle = colorScheme == .dark ? .dark : .light
                let size = host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
                MarkdownBlockMeasurementCache.insert(size, for: measurementKey)
                SessionSwitchDiagnostics.end(.blockPreparationMeasure, blockProbe)
                // A scheduler yield can immediately resume on the main actor.
                // A short suspension lets UIKit process input/keyboard frames
                // between cold block measurements as well.
                await Task.yield()
            }
            // UIKit measurement stays on main, one block at a time. Parsing,
            // formula rasterization and archive writes use their own executors.
            await Task.yield()
        }
    }

    fileprivate func prepareFormulas(_ block: RichMarkdownBlock) async {
        switch block {
        case .codeBlock(let language, let code):
            _ = await PreparedCodeHighlightCache.prepare(code: code, language: language, dark: colorScheme == .dark)
        case .heading(let level, let content):
            let styles: [MarkdownInlineTextStyle] = [.title2, .title3, .headline, .subheadline, .body, .caption1]
            await prepareInline(content, style: styles[min(5, max(0, level - 1))])
        case .paragraph(let content): await prepareInline(content)
        case .mathBlock(let math):
            let traits = UITraitCollection(preferredContentSizeCategory: typeSize.uiContentSizeCategory)
            let fontSize = UIFontMetrics(forTextStyle: .body).scaledValue(for: 19, compatibleWith: traits)
            _ = await BlockMathRenderer.render(request: FormulaRenderRequest(source: math.latex, fontSize: fontSize,
                color: color, scale: scale, display: true))
        case .table(let table):
            for cell in table.headers { await prepareInline(cell, style: .caption1) }
            for row in table.rows { for cell in row { await prepareInline(cell, style: .caption1) } }
        case .blockquote(let blocks): for child in blocks { await prepareFormulas(child) }
        case .unorderedList(let items), .orderedList(_, let items):
            for item in items { for child in item.blocks { await prepareFormulas(child) } }
        default: break
        }
    }

    private func prepareInline(_ content: [RichMarkdownInline], style: MarkdownInlineTextStyle = .body) async {
        let size = MarkdownInlineStyle(textStyle: style).pointSize(dynamicTypeSize: typeSize)
        for value in content {
            guard !Task.isCancelled else { return }
            switch value {
            case .math(let math):
                await InlineMathRenderer.prepare(request: FormulaRenderRequest(source: math.latex,
                    fontSize: size, color: color, scale: scale, display: false))
            case .emphasis(let children), .strong(let children), .underline(let children), .strikethrough(let children),
                 .highlight(let children), .link(_, _, let children),
                 .scaled(_, let children), .ruby(let children, _): await prepareInline(children, style: style)
            default: break
            }
        }
    }
}

private extension RichMarkdownBlock {
    var allowsPreparedMeasurement: Bool {
        switch self {
        case .heading(_, let content), .paragraph(let content): return content.allSatisfy(\.allowsPreparedMeasurement)
        case .unorderedList(let items), .orderedList(_, let items):
            return items.count <= 64 && items.allSatisfy { $0.blocks.count <= 64 && $0.blocks.allSatisfy(\.allowsPreparedMeasurement) }
        case .blockquote(let blocks): return blocks.count <= 64 && blocks.allSatisfy(\.allowsPreparedMeasurement)
        case .table(let table): return table.headers.allSatisfy { $0.allSatisfy(\.allowsPreparedMeasurement) } &&
            table.rows.allSatisfy { $0.allSatisfy { $0.allSatisfy(\.allowsPreparedMeasurement) } }
        case .htmlBlock: return false
        // 第 320 条：卡片不在屏幕外的宿主里量（会登记上屏、让可交互的跑起来）。
        case .widget: return false
        default: return true
        }
    }
}

private extension RichMarkdownInline {
    var allowsPreparedMeasurement: Bool {
        switch self {
        case .image: return false
        case .emphasis(let children), .strong(let children), .underline(let children), .strikethrough(let children),
             .highlight(let children), .link(_, _, let children),
             .scaled(_, let children), .ruby(let children, _): return children.allSatisfy(\.allowsPreparedMeasurement)
        default: return true
        }
    }
}

/// The conversation scheduler selects whole history or a bounded batch.
@MainActor
enum RichTextPresentationPreparation {
    struct Revision: Hashable {
        let sessionID: UUID
        let messageIDs: [UUID]
        let variants: [UUID]
        let revisions: [Int]
        let streaming: [Bool]
    }

    static func revision(_ session: ChatSession) -> Revision {
        Revision(sessionID: session.id, messageIDs: session.messages.map(\.id),
            variants: session.messages.map { $0.activeAssistantVariantID ?? $0.id },
            revisions: session.messages.map { $0.isStreaming ? 0 : $0.streamRevision },
            streaming: session.messages.map(\.isStreaming))
    }

    static func prepare(_ session: ChatSession, width: CGFloat, typeSize: DynamicTypeSize, direction: LayoutDirection,
                        legibility: LegibilityWeight?, locale: Locale, colorScheme: ColorScheme, scale: CGFloat,
                        messageLimit: Int? = nil,
                        waitForIdle: (@MainActor () async -> Bool)? = nil) async {
        let sessionLease = CompletedMarkdownPresentationCache.sessionEpoch(session.id)
        // Width comes from a mounted assistant body; it is also valid for the
        // unmounted assistant bodies in this same conversation layout.
        let context = MarkdownPreparationContext(width: width, typeSize: typeSize, direction: direction,
            legibility: legibility, locale: locale, colorScheme: colorScheme, scale: scale, lineSpacing: 3,
            waitForIdle: waitForIdle)
        let messages = session.messages.suffix(messageLimit ?? session.messages.count)
        for message in messages.reversed() {
            if let waitForIdle, !(await waitForIdle()) { return }
            guard !Task.isCancelled else { return }
            // 第 92 条：先把尺寸定下来（排版用），像素只填这个对话的空位，从最新的往上填。
            await ChatImagePresentationCache.shared.prepare(message, scale: scale, session: session.id, background: true)
            guard message.role == .assistant, !message.isStreaming else { continue }
            let variant = message.activeAssistantVariantID ?? message.id
            // 第 320 条：和显示用同一份原文（画图引用补好空行、接上没引用到的图），准备好的解析才对得上。
            let sources = [
                (CompletedMarkdownIdentity(sessionID: session.id, streamID: message.id, sourceID: variant),
                 MessageBubble.answerDisplayText(of: message, sessionID: session.id))
            ]
            for (identity, source) in sources where !source.isEmpty && (messageLimit == nil || !identity.isReasoning) {
                guard await prepareDocument(identity, source: source, context: context, sessionLease: sessionLease) else { return }
            }
        }
    }

    /// 一篇写完的正文：整篇解析（先读内存、磁盘）、量好块高、公式画好。被打断返回 false。
    private static func prepareDocument(_ identity: CompletedMarkdownIdentity, source: String,
                                        context: MarkdownPreparationContext, sessionLease: UInt64) async -> Bool {
        let sessionID = identity.sessionID
        guard !Task.isCancelled, sessionLease == CompletedMarkdownPresentationCache.sessionEpoch(sessionID) else { return false }
        await CompletedMarkdownPresentationCache.restore(identity: identity, source: source)
        guard !Task.isCancelled, sessionLease == CompletedMarkdownPresentationCache.sessionEpoch(sessionID) else { return false }

        if let cached = CompletedMarkdownPresentationCache.value(for: identity, source: source) {
            SessionSwitchDiagnostics.count(.documentHit, sessionID: sessionID)
            // The parsed document alone is not enough: restore its
            // geometry and formulas before SwiftUI asks for layout.
            if !identity.isReasoning, context.width > 0 {
                await context.prepare(cached.presentation.renderBlocks, sessionID: sessionID)
            }
            return true
        }

        SessionSwitchDiagnostics.count(.documentMiss, sessionID: sessionID)
        let parser = IncrementalMarkdownParseModel(identity: identity, initialSource: source)
        if parser.presentation.renderBlocks.isEmpty {
            parser.submitCompletion(generation: 1, source: source, characterCount: source.count, sourceMutationRevision: 1)
            while parser.presentation.committedCharacterCount != source.count && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
        guard !Task.isCancelled else { parser.stop(); return false }
        if !identity.isReasoning, context.width > 0 {
            await context.prepare(parser.presentation.renderBlocks, sessionID: sessionID)
        } else {
            for item in parser.presentation.renderBlocks {
                guard !Task.isCancelled else { parser.stop(); return false }
                await context.prepareFormulas(item.block)
            }
        }
        parser.stop()
        await Task.yield()
        return true
    }

    /// 第 305 条：版本缓存要准备的版本。当前对话最后一条回答有好几个版本时，最下面那个切换钮左右各一个
    /// （没有右边就左边一个；分轮的回答按最后一轮的切换钮，最后一轮只有一个版本时按最早有版本的那一轮，和折起来时回答下面那排一样）。
    /// 那条回答只有一个版本、你最后那条消息有好几个版本时，取那边左右两个版本接着的最后一条回答。有消息正在写时不准备。
    fileprivate static func neighborVersions(of session: ChatSession) -> [(identity: CompletedMarkdownIdentity, source: String)] {
        guard !session.messages.contains(where: \.isStreaming),
              let answerIndex = session.messages.lastIndex(where: { $0.role == .assistant }) else { return [] }
        let answer = session.messages[answerIndex]
        if answer.assistantVariants.count > 1 {
            let display = answer.assistantVariantDisplayIndex
            var targets = [display - 1, display + 1]
            if answer.usesAnswerRounds {
                let tree = AnswerRoundTree(variants: answer.assistantVariants, active: display)
                let rounds = Set(answer.processSegments.compactMap(\.batchIndex)).sorted()
                let finalRound = (rounds.last ?? 0) + 1
                let choice = tree.choice(at: finalRound) ?? (rounds + [finalRound]).lazy.compactMap { tree.choice(at: $0) }.first
                targets = choice.map { choice in
                    [choice.index - 1, choice.index + 1].filter(choice.targets.indices.contains).map { choice.targets[$0] }
                } ?? []
            }
            return targets.filter { answer.assistantVariants.indices.contains($0) && $0 != display }.compactMap { index in
                let variant = answer.assistantVariants[index]
                guard !variant.text.isEmpty else { return nil }
                return (CompletedMarkdownIdentity(sessionID: session.id, streamID: answer.id, sourceID: variant.id), variant.text)
            }
        }
        guard let userIndex = session.messages[..<answerIndex].lastIndex(where: { $0.role == .user }),
              case let user = session.messages[userIndex], user.userVariants.count > 1 else { return [] }
        let display = user.userVariantDisplayIndex
        return [display - 1, display + 1].filter(user.userVariants.indices.contains).compactMap { index in
            guard let reply = user.userVariants[index].continuationMessages.last(where: { $0.role == .assistant }),
                  !reply.isStreaming, !reply.text.isEmpty else { return nil }
            return (CompletedMarkdownIdentity(sessionID: session.id, streamID: reply.id,
                                              sourceID: reply.activeAssistantVariantID ?? reply.id), reply.text)
        }
    }

    /// 第 305 条：要准备的是哪几个版本（聊天页据此决定要不要重新准备）。
    static func neighborVersionIDs(of session: ChatSession) -> [UUID] {
        neighborVersions(of: session).map(\.identity.sourceID)
    }

    /// 第 305 条：把 `neighborVersions` 那几个版本准备好、钉进版本缓存（换掉别的对话、别的版本钉着的）。
    static func prepareNeighborVersions(_ session: ChatSession, width: CGFloat, typeSize: DynamicTypeSize,
                                        direction: LayoutDirection, legibility: LegibilityWeight?, locale: Locale,
                                        colorScheme: ColorScheme, scale: CGFloat,
                                        waitForIdle: (@MainActor () async -> Bool)? = nil) async {
        let versions = neighborVersions(of: session)
        guard !versions.isEmpty else {
            CompletedMarkdownPresentationCache.pinVersions([])
            return
        }
        let sessionLease = CompletedMarkdownPresentationCache.sessionEpoch(session.id)
        let context = MarkdownPreparationContext(width: width, typeSize: typeSize, direction: direction,
            legibility: legibility, locale: locale, colorScheme: colorScheme, scale: scale, lineSpacing: 3,
            waitForIdle: waitForIdle)
        for version in versions {
            if let waitForIdle, !(await waitForIdle()) { return }
            guard await prepareDocument(version.identity, source: version.source, context: context,
                                        sessionLease: sessionLease) else { return }
        }
        CompletedMarkdownPresentationCache.pinVersions(versions)
    }
}

private extension RichMarkdownBlock {
    /// A short name for the block, used only to attribute measurement cost in
    /// the layout-cadence probe.
    #if DEBUG
    var debugKind: String {
        switch self {
        case .heading: return "heading"
        case .paragraph(let content):
            return content.contains { $0.containsMath } ? "paragraph/math" : "paragraph"
        case .plainText: return "plainText"
        case .codeBlock: return "codeBlock"
        case .mathBlock: return "mathBlock"
        case .unorderedList(let items):
            return items.contains { $0.blocks.contains { $0.containsMath } } ? "list/math" : "list"
        case .orderedList(let _, let items):
            return items.contains { $0.blocks.contains { $0.containsMath } } ? "orderedList/math" : "orderedList"
        case .blockquote(let blocks):
            return blocks.contains { $0.containsMath } ? "blockquote/math" : "blockquote"
        case .table: return "table"
        case .htmlBlock: return "htmlBlock"
        case .thematicBreak: return "thematicBreak"
        case .widget: return "widget"
        }
    }
    #endif

    var containsMath: Bool {
        switch self {
        case .mathBlock: return true
        case .heading(_, let content), .paragraph(let content): return content.contains { $0.containsMath }
        case .unorderedList(let items), .orderedList(_, let items):
            return items.contains { $0.blocks.contains { $0.containsMath } }
        case .blockquote(let blocks): return blocks.contains { $0.containsMath }
        case .table(let table):
            return table.headers.contains { $0.contains { $0.containsMath } }
                || table.rows.contains { $0.contains { $0.contains { $0.containsMath } } }
        default: return false
        }
    }

    /// Whether this block's measured size may be cached.
    ///
    /// Formula and HTML blocks used to be excluded here, on the reasoning that
    /// their size changes once a formula raster or an embedded view lands.
    /// Excluding them meant they could never be cached at all, so *every*
    /// display pass re-measured them: measured 2026-09-18, a single paragraph
    /// took the cold path 3,022 times in one stream, 2.8 ms each inside a
    /// 16.7 ms frame, and the two `htmlBlock`s another 4,446. That is the
    /// sustained micro-stutter, and the two HangTracer reports at 393 ms and
    /// 259 ms are its worst frames.
    ///
    /// The size is now cached unconditionally and retired by epoch instead —
    /// see `MarkdownBlockMeasurementCache.publishFormulaGeometryChange()`.
    /// A block that ends up measured while a formula is still missing costs
    /// one extra measurement when that formula resolves, rather than a
    /// measurement on every frame.
    var hasStableMeasurement: Bool {
        switch self {
        case .heading(_, let content), .paragraph(let content):
            return content.allSatisfy { $0.hasStableMeasurement }
        case .thematicBreak, .htmlBlock, .plainText, .codeBlock, .mathBlock: return true
        // 第 320 条：画图卡片的大小跟着图的记录变（长高、换成最后一版、还没画好），不进尺寸缓存，每次照卡片当场量（卡片框是定死的，量起来便宜）。
        case .widget: return false
        case .unorderedList(let items), .orderedList(_, let items):
            return items.count <= 64 && items.allSatisfy {
                $0.blocks.count <= 64 && $0.blocks.allSatisfy(\.hasStableMeasurement)
            }
        case .blockquote(let blocks):
            return blocks.count <= 64 && blocks.allSatisfy(\.hasStableMeasurement)
        case .table(let table):
            let cells = table.headers + table.rows.flatMap { $0 }
            return cells.count <= 512 && cells.allSatisfy { $0.allSatisfy(\.hasStableMeasurement) }
        }
    }

    /// The LaTeX of every formula in this block.
    ///
    /// Computed once when the block is built rather than by walking the tree
    /// on each measurement, so the per-frame check costs one set lookup.
    ///
    /// 必须与公式账本、出图请求用同一种写法：去掉定界符的 `latex`（`FormulaRenderRequest.source`）。
    /// 2026-10-05 以前这里取带 `$$` 的原文 `source`，和账本永远对不上：公式还在画时块不算"临时高度"，
    /// 图画好后也找不到要作废的块，占位高度一直留着，下面的内容就压到公式上（用户截图，重启后才好）。
    var formulaSources: [String] {
        var sources: [String] = []
        func walk(_ block: RichMarkdownBlock) {
            switch block {
            case .mathBlock(let math): sources.append(math.latex)
            case .heading(_, let content), .paragraph(let content): walk(content)
            case .unorderedList(let items), .orderedList(_, let items):
                for item in items { for child in item.blocks { walk(child) } }
            case .blockquote(let blocks): for child in blocks { walk(child) }
            case .table(let table):
                for cell in table.headers { walk(cell) }
                for row in table.rows { for cell in row { walk(cell) } }
            default: break
            }
        }
        func walk(_ content: [RichMarkdownInline]) {
            for inline in content {
                switch inline {
                case .math(let math): sources.append(math.latex)
                case .emphasis(let children), .strong(let children), .underline(let children),
                     .strikethrough(let children), .highlight(let children), .link(_, _, let children),
                     .image(_, _, let children), .scaled(_, let children), .ruby(let children, _): walk(children)
                default: break
                }
            }
        }
        walk(self)
        return sources
    }
}

private extension RichMarkdownInline {
    var containsMath: Bool {
        switch self {
        case .math: return true
        case .emphasis(let children), .strong(let children), .underline(let children),
             .strikethrough(let children), .highlight(let children), .link(_, _, let children),
             .image(_, _, let children), .scaled(_, let children), .ruby(let children, _):
            return children.contains { $0.containsMath }
        default: return false
        }
    }

    var hasStableMeasurement: Bool {
        switch self {
        // An inline baseline is fixed by the font, not by the raster: the
        // formula's descent is subtracted from the image height at draw time,
        // so the line box is already correct before the formula resolves.
        // A formula block's boolean here only gates the epoch.
        case .math: return true
        case .image: return false
        case .emphasis(let children), .strong(let children), .underline(let children),
             .strikethrough(let children), .highlight(let children), .link(_, _, let children),
             .scaled(_, let children), .ruby(let children, _):
            return children.allSatisfy(\.hasStableMeasurement)
        default: return true
        }
    }
}

private struct StableMarkdownBlockLayout: Layout {
    let id: UUID
    let sessionID: UUID
    let environment: String
    let reusesMeasurement: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        guard let width = proposal.width, width.isFinite, width > 0 else {
            SessionSwitchDiagnostics.count(.blockInvalidWidth, sessionID: sessionID)
            return child.sizeThatFits(proposal)
        }
        let key = MarkdownBlockMeasurementCache.Key(id: id, width: width, environment: environment)
        // A block whose formula has no raster yet would be measured against a
        // placeholder, so its size is neither read from nor written to the
        // cache until the formula resolves.
        let provisional = MarkdownBlockMeasurementCache.isProvisional(id)
        if !provisional, let size = MarkdownBlockMeasurementCache.value(for: key) {
            SessionSwitchDiagnostics.count(.blockSizeHit, sessionID: sessionID)
            return size
        }
        SessionSwitchDiagnostics.count(.blockSizeMiss, sessionID: sessionID)
        let blockProbe = SessionSwitchDiagnostics.stamp(sessionID)
        let size = child.sizeThatFits(ProposedViewSize(width: width, height: nil))
        SessionSwitchDiagnostics.end(.blockColdMeasure, blockProbe)
        if reusesMeasurement, !provisional { MarkdownBlockMeasurementCache.insert(size, for: key) }
        return size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let placeProbe = SessionSwitchDiagnostics.stamp(sessionID)
        defer { SessionSwitchDiagnostics.end(.blockPlace, placeProbe) }
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: proposal.width ?? bounds.width, height: bounds.height))
    }

    func spacing(subviews: Subviews, cache: inout ()) -> ViewSpacing { ViewSpacing() }

    /// `nil` stops the walk here.
    ///
    /// `Layout`'s default implementation forwards the query to every child,
    /// which means a page of 128 blocks answers 128 alignment probes — each
    /// one re-entering the child's own layout. This is the recursion visible
    /// in the 2026-09-18 HangTracer stacks as the repeated
    /// `protocol witness for Layout.explicitAlignment` frames underneath
    /// `StableMarkdownPageLayout.sizeThatFits`.
    ///
    /// This layout places exactly one child at a known origin, so it has no
    /// alignment guide of its own to offer.
    func explicitAlignment(
        of guide: HorizontalAlignment, in bounds: CGRect,
        proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) -> CGFloat? { nil }

    func explicitAlignment(
        of guide: VerticalAlignment, in bounds: CGRect,
        proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) -> CGFloat? { nil }
}

/// A normal VStack tries several priorities/proposals for every child. With
/// hundreds of completed blocks those repeated placements are expensive even
/// when the outer height is cached. Reuse the same measured width/height pair
/// for both measuring and placing each child.
private struct StableMarkdownPageLayout: Layout {
    let ids: [UUID]
    let environment: String
    /// The measured sizes for one proposal width.
    struct Slot {
        var width: CGFloat
        /// Size per block, positionally matching `ids`.
        var sizes: [CGSize] = []
        /// Whether each entry is a real measurement yet. A separate array
        /// rather than a `.zero` sentinel, because a legitimately empty block
        /// also measures to zero height.
        var measured: [Bool] = []
        /// Blocks that still need measuring at this width. Zero means settled,
        /// so a pass can answer from `settledSize` without visiting a subview.
        var pending = 0
        /// Extent returned the last time every block was settled.
        var settledSize: CGSize?
    }
    struct Cache {
        /// One slot per proposal width, least recently used first.
        ///
        /// A page is asked at more than one width during a single update, and
        /// there used to be a single slot, so every switch threw the other
        /// width's measurements away. A size measured here is never written
        /// back to the shared block cache, so the next pass at that width
        /// measured every block from scratch again: in a 4.8 s stream, 2,963
        /// switches, 94,854 shared-cache re-reads and 7,677 repeated cold
        /// measurements, which were 313 ms of the 353 ms this layout spent.
        var slots: [Slot] = []
        /// The block list these sizes belong to. A page's blocks are
        /// append-stable, so a mismatch only happens on a real reorganization.
        var ids: [UUID] = []
        /// The formula ledger revision these sizes were measured at.
        var formulaRevision: UInt64 = .max
    }
    /// Measured traffic is two real widths plus stragglers, so three slots hold
    /// the widths that matter without becoming a second size cache.
    static let widthSlotLimit = 3

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    /// Deliberately does *not* discard the sizes.
    ///
    /// This used to be `cache = Cache()`, which meant the page was re-measured
    /// from scratch on every layout pass — and a streaming answer re-publishes
    /// several times a second, each publication walking every page. That is
    /// the sustained stutter: measured 2026-09-18 with the reset in place,
    /// 8,572 page passes and 196,025 block visits inside a 4.8 s stream, with
    /// 36 frames over 33 ms in a run where the same window idle never missed a
    /// single 16.7 ms deadline.
    ///
    /// Sizes are now kept and reconciled in `sizeThatFits`, which only does
    /// work for blocks that are new, unmeasured, or waiting on a formula.
    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        if cache.ids == ids { return }
        // A page's blocks are append-stable, so the usual change is the
        // streaming tail gaining one block. Sizes already measured for that
        // prefix are still correct, and discarding them made every publication
        // re-resolve the whole page through the shared block cache: 131,500
        // lock/hash lookups for a 4,400-character answer. Only a real
        // regrouping starts over.
        let kept = ids.starts(with: cache.ids) ? cache.ids.count : 0
        #if DEBUG
        if DevelopmentDiagnostics.records(.markdownLayout) {
            if kept < cache.ids.count { MarkdownBlockMeasurementCache.regroupCount &+= 1 }
            else { MarkdownBlockMeasurementCache.appendUpdateCount &+= 1 }
        }
        #endif
        for index in cache.slots.indices {
            resize(&cache.slots[index], to: ids.count, keeping: kept)
            cache.slots[index].settledSize = nil
        }
        cache.ids = ids
    }

    /// Grows or trims one slot's per-block arrays in place, keeping the first
    /// `keeping` entries, and maintains `pending` to match.
    private func resize(_ slot: inout Slot, to count: Int, keeping kept: Int) {
        if kept < slot.measured.count {
            slot.pending -= slot.measured[kept...].filter { !$0 }.count
            slot.measured.removeLast(slot.measured.count - kept)
            slot.sizes.removeLast(slot.sizes.count - kept)
        }
        let added = count - slot.measured.count
        guard added > 0 else { return }
        slot.measured.append(contentsOf: repeatElement(false, count: added))
        slot.sizes.append(contentsOf: repeatElement(.zero, count: added))
        slot.pending += added
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        measure(proposal: proposal, subviews: subviews, cache: &cache, placement: false)
    }

    private func measure(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache,
                         placement: Bool) -> CGSize {
        #if DEBUG
        let passStarted = DevelopmentDiagnostics.start(.markdownLayout)
        defer {
            if let ms = DevelopmentDiagnostics.elapsed(passStarted) {
                MarkdownBlockMeasurementCache.pagePassCount &+= 1
                MarkdownBlockMeasurementCache.pagePassMS += ms
            }
        }
        #endif
        guard !subviews.isEmpty else { return .zero }
        #if DEBUG
        if DevelopmentDiagnostics.records(.markdownLayout) {
            if ids.count < subviews.count { MarkdownBlockMeasurementCache.idGapPassCount &+= 1 }
        }
        #endif
        guard let width = proposal.width, width.isFinite, width > 0 else {
            // A non-positive width is a probe from the hosting layer, not a size
            // anyone puts on screen. Text measured at zero width wraps every
            // character, so these were simultaneously the most expensive passes
            // and the least useful ones: 4,104 of 14,300 passes and 71,685 of
            // 72,000 block measurements in a 4.8 s stream. They also evicted the
            // real width's sizes, so every useful pass after one re-read the
            // whole page from the shared cache.
            #if DEBUG
            if DevelopmentDiagnostics.records(.markdownLayout) {
                MarkdownBlockMeasurementCache.zeroWidthPassCount &+= 1
            }
            #endif
            return CGSize(width: 0, height: cache.slots.last?.settledSize?.height ?? 0)
        }
        // Formula resolution is the only thing that can change a size already
        // measured in this page, so sizes are kept across passes and only
        // dropped when the ledger reports that something resolved.
        let formulaRevision = FormulaGeometryLedger.shared.currentRevision
        if cache.formulaRevision != formulaRevision {
            cache.formulaRevision = formulaRevision
            cache.slots.removeAll()
        }
        if let previous = cache.slots.lastIndex(where: { $0.width == width }),
           previous != cache.slots.count - 1 {
            #if DEBUG
            if DevelopmentDiagnostics.records(.markdownLayout) {
                MarkdownBlockMeasurementCache.widthFlipCount &+= 1
            }
            #endif
            cache.slots.append(cache.slots.remove(at: previous))
        }
        if cache.slots.last?.width != width {
            #if DEBUG
            if DevelopmentDiagnostics.records(.markdownLayout) {
                MarkdownBlockMeasurementCache.widthResetPassCount &+= 1
                if placement { MarkdownBlockMeasurementCache.placementResetCount &+= 1 }
            }
            #endif
            if cache.slots.count >= Self.widthSlotLimit { cache.slots.removeFirst() }
            cache.slots.append(Slot(width: width,
                sizes: Array(repeating: .zero, count: subviews.count),
                measured: Array(repeating: false, count: subviews.count),
                pending: subviews.count))
        }
        let slot = cache.slots.count - 1
        if cache.slots[slot].sizes.count != subviews.count {
            // Blocks were appended since the last pass and `updateCache` did not
            // run. Same reasoning as there: the prefix keeps its sizes, only the
            // new suffix starts unmeasured.
            #if DEBUG
            if DevelopmentDiagnostics.records(.markdownLayout) {
                MarkdownBlockMeasurementCache.appendPassCount &+= 1
            }
            #endif
            resize(&cache.slots[slot], to: subviews.count,
                   keeping: min(cache.slots[slot].sizes.count, subviews.count))
            cache.slots[slot].settledSize = nil
        }
        let provisionalIDs = MarkdownBlockMeasurementCache.unresolvedBlockIDs(ids)
        // Nothing new and nothing waiting on a formula: answer from the stored
        // extent. Without this every pass re-walked every block of every page,
        // and `placeSubviews` asks for the size again, so twice per layout.
        // That walk is the part of a long answer's cost that grew with what had
        // already been published rather than with what had just arrived.
        if provisionalIDs.isEmpty, cache.slots[slot].pending == 0,
           let settled = cache.slots[slot].settledSize {
            #if DEBUG
            if DevelopmentDiagnostics.records(.markdownLayout) {
                MarkdownBlockMeasurementCache.settledPassCount &+= 1
            }
            #endif
            return settled
        }
        for (index, child) in subviews.enumerated() {
            let id = index < ids.count ? ids[index] : nil
            // A block whose formula has no raster yet measures against a
            // placeholder, so its size is never reused and never stored.
            // Every other block is measured at most once per formula change.
            let provisional = id.map { provisionalIDs.contains($0) } ?? false
            if cache.slots[slot].measured[index] { continue }
            if !provisional, let id,
               let stored = MarkdownBlockMeasurementCache.value(
                for: .init(id: id, width: width, environment: environment)) {
                cache.slots[slot].sizes[index] = stored
                cache.slots[slot].measured[index] = true
                cache.slots[slot].pending -= 1
                continue
            }
            #if DEBUG
            if let id {
                MarkdownBlockMeasurementCache.recordColdMiss(.init(id: id, width: width, environment: environment),
                                                             provisional: provisional)
            }
            let coldStarted = DevelopmentDiagnostics.start(.markdownLayout)
            let measured = child.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if let coldMS = DevelopmentDiagnostics.elapsed(coldStarted) {
                MarkdownBlockMeasurementCache.pageBlockWalkCount &+= 1
                MarkdownBlockMeasurementCache.coldMeasureMS += coldMS
                MarkdownBlockMeasurementCache.recordColdMeasure(id: id, milliseconds: coldMS)
            }
            #else
            let measured = child.sizeThatFits(ProposedViewSize(width: width, height: nil))
            #endif
            cache.slots[slot].sizes[index] = measured
            cache.slots[slot].measured[index] = true
            cache.slots[slot].pending -= 1
        }
        let size = CGSize(width: width,
            height: cache.slots[slot].sizes.reduce(CGFloat(max(0, subviews.count - 1)) * 9) { $0 + $1.height })
        if provisionalIDs.isEmpty, cache.slots[slot].pending == 0 {
            cache.slots[slot].settledSize = size
        }
        return size
    }

    func spacing(subviews: Subviews, cache: inout Cache) -> ViewSpacing { ViewSpacing() }

    /// `nil` stops the walk here, as in `StableMarkdownBlockLayout`. A page
    /// reports its own extent through `sizeThatFits`; letting the default
    /// implementation recurse into every block to answer an alignment probe
    /// is the same 128-deep walk, once per pass, for a value this layout does
    /// not use.
    func explicitAlignment(
        of guide: HorizontalAlignment, in bounds: CGRect,
        proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache
    ) -> CGFloat? { nil }

    func explicitAlignment(
        of guide: VerticalAlignment, in bounds: CGRect,
        proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache
    ) -> CGFloat? { nil }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        _ = measure(proposal: ProposedViewSize(width: bounds.width, height: nil), subviews: subviews,
                    cache: &cache, placement: true)
        // `measure` just made the slot for `bounds.width` the most recent one.
        let sizes = cache.slots.last?.sizes ?? []
        var y = bounds.minY
        for (index, child) in subviews.enumerated() where index < sizes.count {
            let size = sizes[index]
            child.place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading,
                        proposal: ProposedViewSize(width: bounds.width, height: size.height))
            y += size.height + 9
        }
    }
}
enum MarkdownBlockMeasurementCache {
    struct Key: Hashable, Sendable, Codable {
        let id: UUID; let width: CGFloat; let environment: String
        var archiveKey: String { "\(id)-\(width)-\(environment)" }
    }

    /// Measurement traffic, read only by the layout-cadence regression probe.
    /// `hits` are the cheap dictionary lookups a page layout performs per block
    /// per pass; `misses` are the calls that fall through to a real
    /// `sizeThatFits`, which is the only part that costs time.
    #if DEBUG
    nonisolated(unsafe) static var hitCount = 0
    nonisolated(unsafe) static var missCount = 0
    nonisolated(unsafe) static var coldMeasureMS: Double = 0
    nonisolated(unsafe) static var pagePassCount = 0
    nonisolated(unsafe) static var pagePassMS: Double = 0
    nonisolated(unsafe) static var pageBlockWalkCount = 0
    /// Why a pass could not answer from settled sizes. Each cause needs a
    /// different fix: opening a width slot is a real first measurement, an
    /// append should only cost the new suffix, alternating between widths that
    /// are both known should be free, and an id gap means the layout was handed
    /// fewer ids than it has children, which silently disables the size cache.
    nonisolated(unsafe) static var widthResetPassCount = 0
    nonisolated(unsafe) static var appendPassCount = 0
    nonisolated(unsafe) static var settledPassCount = 0
    nonisolated(unsafe) static var idGapPassCount = 0
    nonisolated(unsafe) static var placementResetCount = 0
    nonisolated(unsafe) static var widthFlipCount = 0
    /// Page identity changes that were *not* a plain append. Each one throws
    /// away every size that page had, so a churn count here means blocks are
    /// being re-created rather than reused.
    nonisolated(unsafe) static var regroupCount = 0
    nonisolated(unsafe) static var appendUpdateCount = 0
    /// Passes asked at a non-positive width. These are answered from the last
    /// settled extent rather than by measuring text at zero width.
    nonisolated(unsafe) static var zeroWidthPassCount = 0
    struct Counters {
        let hitCount: Int
        let missCount: Int
        let emptyStoreMissCount: Int
        let coldMeasureMS: Double
        let pagePassCount: Int
        let pagePassMS: Double
        let pageBlockWalkCount: Int
        let widthResetPassCount: Int
        let appendPassCount: Int
        let settledPassCount: Int
        let idGapPassCount: Int
        let placementResetCount: Int
        let widthFlipCount: Int
        let zeroWidthPassCount: Int
        let regroupCount: Int
        let appendUpdateCount: Int
    }
    static func snapshot() -> Counters {
        Counters(hitCount: hitCount, missCount: missCount,
                 emptyStoreMissCount: emptyStoreMissCount, coldMeasureMS: coldMeasureMS,
                 pagePassCount: pagePassCount, pagePassMS: pagePassMS,
                 pageBlockWalkCount: pageBlockWalkCount,
                 widthResetPassCount: widthResetPassCount,
                 appendPassCount: appendPassCount, settledPassCount: settledPassCount,
                 idGapPassCount: idGapPassCount, placementResetCount: placementResetCount,
                 widthFlipCount: widthFlipCount, zeroWidthPassCount: zeroWidthPassCount,
                 regroupCount: regroupCount, appendUpdateCount: appendUpdateCount)
    }
    static func resetCounters() {
        hitCount = 0; missCount = 0; emptyStoreMissCount = 0; coldMeasureMS = 0
        pagePassCount = 0; pagePassMS = 0; pageBlockWalkCount = 0
        widthResetPassCount = 0; appendPassCount = 0; placementResetCount = 0
        settledPassCount = 0; idGapPassCount = 0
        widthFlipCount = 0; zeroWidthPassCount = 0
        regroupCount = 0; appendUpdateCount = 0
        coldMeasureIDCounts = [:]; coldMeasureMSByID = [:]; phaseTimeline = []
    }
    /// The few blocks that dominate the cold path, most-measured first.
    static func coldMeasureHotspots(limit: Int = 8) -> [(String, String, Int, Double)] {
        coldMeasureIDCounts
            .map { ($0.key.uuidString, blockKind[$0.key] ?? "unknown", $0.value, coldMeasureMSByID[$0.key] ?? 0) }
            .sorted { $0.2 > $1.2 }
            .prefix(limit)
            .map { ($0.0, $0.1, $0.2, $0.3) }
    }
    #endif
    private struct Archive: Codable, Sendable { let key: Key; let size: CGSize }
    // Layout's protocol is nonisolated. Protect its small value-only cache;
    // no view measurement or parsing happens while the lock is held.
    private final class Storage: @unchecked Sendable {
        let lock = NSLock()
        var values: [Key: CGSize] = [:]
        var order: [Key] = []
        var misses: Set<Key> = []
        var revision: UInt64 = 0
        var epoch: UInt64 = 0
    }
    private static let storage = Storage()
    /// Blocks whose formulas have not all produced a raster yet, plus the
    /// formula list each block owns and the ledger revision those answers were
    /// computed at. Mutated only while `storage.lock` is held.
    nonisolated(unsafe) private static var unresolved: Set<UUID> = []
    nonisolated(unsafe) private static var pendingSources: [UUID: [String]] = [:]
    nonisolated(unsafe) private static var pendingRevision: UInt64 = .max
    static var revision: UInt64 {
        storage.lock.lock(); defer { storage.lock.unlock() }
        return storage.revision
    }
    static func value(for key: Key) -> CGSize? {
        storage.lock.lock()
        defer { storage.lock.unlock() }
        let size = storage.values[key]
        #if DEBUG
        if DevelopmentDiagnostics.records(.markdownLayout) {
        if size == nil {
            missCount &+= 1
            // Chunks are assigned fresh UUIDs every time a stream is parsed,
            // so a key the preparation pass abandoned is a distinct miss from
            // one it never saw. Counting the empty-store case tells the two
            // apart without recording every key.
            if storage.values.isEmpty { emptyStoreMissCount &+= 1 }
        } else { hitCount &+= 1 }
        }
        #endif
        return size
    }

    #if DEBUG
    /// Timed phases of the streaming path, so a slow frame can be attributed
    /// to whoever actually spent the time rather than to the list rebuild it
    /// happens to overlap.
    nonisolated(unsafe) static var phaseTimeline: [(Double, String, Double)] = []
    static func phase(_ name: String, started: DevelopmentDiagnostics.Stamp?) {
        guard DevelopmentDiagnostics.records(.streaming), phaseTimeline.count < DevelopmentDiagnostics.sampleLimit,
              let started, let ms = DevelopmentDiagnostics.elapsed(started) else { return }
        phaseTimeline.append((started.started, name, ms))
    }
    /// Misses that happened while the store held no sizes at all, i.e. before
    /// any preparation pass had produced anything.
    nonisolated(unsafe) static var emptyStoreMissCount = 0
    /// How many times each block was measured on the cold path. A block that
    /// appears here far more often than the others is a block whose size is
    /// deliberately not cached, which is what turns one page walk into a
    /// full measurement.
    nonisolated(unsafe) static var coldMeasureIDCounts: [UUID: Int] = [:]
    nonisolated(unsafe) static var coldMeasureMSByID: [UUID: Double] = [:]
    /// What each block is and whether its size is eligible for the cache, so
    /// the hotspots can be read without guessing which blocks they are.
    nonisolated(unsafe) static var blockKind: [UUID: String] = [:]
    static func note(id: UUID, kind: String, cacheable: Bool) {
        guard DevelopmentDiagnostics.records(.markdownLayout),
              blockKind[id] != nil || blockKind.count < DevelopmentDiagnostics.sampleLimit else { return }
        blockKind[id] = cacheable ? kind : "\(kind)/unstable"
    }
    /// 第 26 条（10-17）：iOS 26 上冷切换时，准备时量好的块在最后一步又被重量。记下最后一步找的钥匙和缓存里同一块
    /// 已经存着的钥匙，看差在哪。只在诊断开着时记，最多 40 条。
    nonisolated(unsafe) static var coldMissSamples: [String] = []
    static func recordColdMiss(_ key: Key, provisional: Bool) {
        guard DevelopmentDiagnostics.records(.markdownLayout), coldMissSamples.count < 40 else { return }
        storage.lock.lock()
        let stored = storage.values.keys.filter { $0.id == key.id }.map { "\($0.width)|\($0.environment)" }
        let total = storage.values.count
        storage.lock.unlock()
        coldMissSamples.append("looked \(key.width)|\(key.environment) provisional=\(provisional) sameID=\(stored.count) "
            + "[\(stored.prefix(3).joined(separator: " ; "))] stored=\(total)")
    }
    static func recordColdMeasure(id: UUID?, milliseconds: Double) {
        guard DevelopmentDiagnostics.records(.markdownLayout), let id,
              coldMeasureIDCounts[id] != nil || coldMeasureIDCounts.count < DevelopmentDiagnostics.sampleLimit else { return }
        coldMeasureIDCounts[id, default: 0] += 1
        coldMeasureMSByID[id, default: 0] += milliseconds
    }
    /// How many blocks are currently held out of the size cache by an
    /// unresolved formula, and the ledger revision that answer was taken at.
    nonisolated(unsafe) static var provisionalBlockCount = 0
    nonisolated(unsafe) static var provisionalSamples: [Int] = []
    #endif

    private static func missing(_ keys: [Key]) -> (UInt64, [Key]) {
        storage.lock.lock()
        defer { storage.lock.unlock() }
        return (storage.epoch, keys.filter { storage.values[$0] == nil && !storage.misses.contains($0) })
    }

    static func restore(_ keys: [Key]) async {
        let (lease, missingKeys) = missing(keys)
        guard !missingKeys.isEmpty, !Task.isCancelled else { return }
        let worker = Task.detached(priority: .userInitiated) {
            for key in missingKeys {
                guard !Task.isCancelled else { return }
                let saved = PresentationArchiveStore.shared.read(Archive.self, kind: "block-size", key: key.archiveKey)
                accept(saved, for: key, lease: lease)
            }
        }
        await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
    }

    private static func accept(_ saved: Archive?, for key: Key, lease: UInt64) {
        storage.lock.lock()
        defer { storage.lock.unlock() }
        guard storage.epoch == lease, storage.values[key] == nil else { return }
        guard let saved, saved.key == key, saved.size.width.isFinite, saved.size.height.isFinite,
              saved.size.width > 0, saved.size.height > 0 else {
            if storage.misses.count >= 16_384 { storage.misses.removeAll() }
            storage.misses.insert(key)
            return
        }
        storage.values[key] = saved.size
        storage.order.append(key)
        storage.revision &+= 1
        while storage.order.count > 16_384 { storage.values.removeValue(forKey: storage.order.removeFirst()) }
    }
    static func insert(_ size: CGSize, for key: Key, persists: Bool = true) {
        guard size.width.isFinite, size.height.isFinite, size.height > 0 else { return }
        storage.lock.lock()
        let changed = storage.values[key] != size
        if changed { storage.revision &+= 1 }
        storage.misses.remove(key)
        if storage.values[key] == nil { storage.order.append(key) }
        storage.values[key] = size
        while storage.order.count > 16_384 { storage.values.removeValue(forKey: storage.order.removeFirst()) }
        storage.lock.unlock()
        if changed && persists { PresentationArchiveStore.shared.write(Archive(key: key, size: size), kind: "block-size", key: key.archiveKey) }
    }
    static func clear() {
        storage.lock.lock()
        defer { storage.lock.unlock() }
        storage.values.removeAll()
        storage.order.removeAll()
        storage.misses.removeAll()
        unresolved.removeAll()
        pendingSources.removeAll()
        pendingRevision = .max
        storage.revision &+= 1
        storage.epoch &+= 1
    }

    /// The subset of these blocks whose size cannot be final yet because one
    /// of their formulas has not produced a raster.
    ///
    /// Recomputed only when the ledger's revision moves, and skipped entirely
    /// while nothing is outstanding, so a pass costs one integer compare rather
    /// than a walk of every formula-bearing block ever cached.
    static func unresolvedBlockIDs(_ ids: [UUID]) -> Set<UUID> {
        let snapshot = FormulaGeometryLedger.shared.pendingSourceSnapshot()
        storage.lock.lock()
        if pendingRevision != snapshot.revision {
            pendingRevision = snapshot.revision
            // Nothing outstanding is the steady state, and recognising it must
            // not cost a walk of every formula-bearing block ever cached, nor a
            // lock round trip per block.
            unresolved = snapshot.sources.isEmpty ? [] : Set(pendingSources.compactMap { entry in
                entry.value.contains { snapshot.sources.contains($0) } ? entry.key : nil
            })
        }
        // `Set(ids)` copied the whole page on every pass, twice, whether or not
        // the answer had a single formula in it.
        let result = unresolved.isEmpty ? [] : unresolved.intersection(ids)
        #if DEBUG
        if DevelopmentDiagnostics.records(.markdownLayout) {
            provisionalBlockCount = unresolved.count
            if provisionalSamples.count < 64 { provisionalSamples.append(unresolved.count) }
        }
        #endif
        storage.lock.unlock()
        return result
    }

    /// Records the formulas a block contains, so the ledger can be consulted
    /// once per revision instead of once per block per frame.
    static func noteFormulas(id: UUID, sources: [String]) {
        storage.lock.lock()
        defer { storage.lock.unlock() }
        // Only formula-bearing blocks need an entry. Leaving them out keeps the
        // per-frame set small, which is what the whole check rides on.
        guard !sources.isEmpty else {
            if pendingSources.removeValue(forKey: id) != nil { pendingRevision = .max }
            return
        }
        guard pendingSources[id] != sources else { return }
        pendingSources[id] = sources
        pendingRevision = .max
    }

    /// True while this block's measured size would be a placeholder.
    static func isProvisional(_ id: UUID) -> Bool {
        storage.lock.lock()
        defer { storage.lock.unlock() }
        return unresolved.contains(id)
    }

    /// A formula's raster just landed. Every block containing it may have been
    /// measured against the placeholder, and that placeholder height is both
    /// cached here and archived on disk; left in place it is read back on every
    /// later pass and every later launch, so the blocks after it are laid out
    /// over the formula's own descent (seen on device 2026-09-24: a display
    /// formula's lower limit sitting under the next paragraph, with the
    /// following divider crossing the glyph).
    ///
    /// Retire exactly the blocks that own this source, not the whole cache:
    /// refusing to cache formula blocks at all is what made them re-measure on
    /// every frame (measured 2026-09-18). The page layout learns its own cache
    /// is stale from the formula ledger's revision, which moves at the same
    /// moment, so this costs one extra measurement per affected block.
    static func publishFormulaGeometryChange(source: String) {
        storage.lock.lock()
        let stale = Set(pendingSources.compactMap { $0.value.contains(source) ? $0.key : nil })
        var removed: [Key] = []
        if !stale.isEmpty {
            removed = storage.order.filter { stale.contains($0.id) }
            for key in removed {
                storage.values.removeValue(forKey: key)
                storage.misses.remove(key)
            }
            storage.order.removeAll { stale.contains($0.id) }
            for id in stale {
                guard var sources = pendingSources[id] else { continue }
                sources.removeAll { $0 == source }
                pendingSources[id] = sources.isEmpty ? nil : sources
            }
            pendingRevision = .max
        }
        storage.revision &+= 1
        storage.lock.unlock()
        for key in removed {
            PresentationArchiveStore.shared.remove(kind: "block-size", key: key.archiveKey)
        }
        // 封存页的外层不会自己知道页里的块变高了，同一刻通知它们重量。
        SealedMarkdownPageRegistry.noteGeometryChangeFromAnyContext(stale)
    }
}

private struct IncrementalMarkdownChunk: Identifiable {
    let id: UInt64
    let blocks: [RichMarkdownBlock]
    let renderBlocks: [StableMarkdownBlock]

    init(id: UInt64, blocks: [RichMarkdownBlock]) {
        self.id = id
        self.blocks = blocks
        self.renderBlocks = blocks.map { StableMarkdownBlock(id: UUID(), block: $0) }
    }
}

private struct IncrementalMarkdownPresentation {
    /// Mutated through `extend`/`replaceChunks` so the flattened view below
    /// stays in step without a second walk of the chunk list.
    private(set) var chunks: [IncrementalMarkdownChunk] = []
    var completedBlocks: [RichMarkdownBlock]?
    /// 整篇结果。只经 `complete(with:keepingStartsOf:)` 换，和分页一起换。
    private(set) var completedRenderBlocks: [StableMarkdownBlock]?
    /// `renderBlocks` 的分页，和块列表在同一个值里、同一次发布一起换（2026-10-08，第 24 条）。
    ///
    /// 原来分页是正文视图的 `@State`，在 `onChange(of: renderRevision)` 里才更新，而 onChange 在这次 body 之后才跑：
    /// 一块写完的那一次发布里，这段字已经离开正在写的尾巴、新块还没进分页，两边都没画，这一行矮了新块那么高，
    /// 下一轮又长回来。网络还在传时被列表的收缩宽限挡住，网络一停、屏幕还在补字时就是底部上下跑
    /// （本机端口很快档：最深 200pt，一次最多偏小 639pt）。
    private(set) var pages: [StableMarkdownPage] = []
    /// Every rendered block, in document order.
    ///
    /// This is read from `body`, from the preparation task and from the page
    /// split, so it is consulted several times per publication. It used to be
    /// `chunks.flatMap(\.renderBlocks)` computed on every access, which
    /// re-concatenated every chunk and allocated a fresh array each time —
    /// O(total blocks) per call, growing with every commit, which is why an
    /// answer stuttered more the longer it got (measured 2026-09-18:
    /// 90th-percentile frame time 16.7 ms at the start of a stream and 67 ms
    /// by the end).
    ///
    /// Chunks are append-only between resets, so the flattened result can be
    /// extended rather than rebuilt: `chunks` is accumulated by `extend`, and
    /// this returns the accumulated array without copying it.
    private var accumulatedRenderBlocks: [StableMarkdownBlock] = []
    var renderBlocks: [StableMarkdownBlock] {
        completedRenderBlocks ?? accumulatedRenderBlocks
    }
    /// Appends a chunk and extends the flattened view by only the new blocks.
    mutating func extend(with chunk: IncrementalMarkdownChunk) {
        chunks.append(chunk)
        accumulatedRenderBlocks.append(contentsOf: chunk.renderBlocks)
        // 已有整篇结果时显示的是整篇结果，追加的块不在 `renderBlocks` 里。
        if completedRenderBlocks == nil { StableMarkdownPage.append(chunk.renderBlocks, to: &pages) }
    }
    /// 换上整篇结果并按它分页（结束时整篇核对、从缓存恢复各一次），沿用 `previous` 每一页的起点
    /// （见 `StableMarkdownPage.pages(_:keepingStartsOf:)`）。之后追加或整批替换的段落不在显示的块里，也不进分页。
    mutating func complete(with blocks: [StableMarkdownBlock], keepingStartsOf previous: [StableMarkdownPage]) {
        completedRenderBlocks = blocks
        pages = StableMarkdownPage.pages(blocks, keepingStartsOf: previous)
    }
    /// Replaces every chunk at once, as an atomic commit does.
    mutating func replaceChunks(_ replacement: [IncrementalMarkdownChunk]) {
        chunks = replacement
        accumulatedRenderBlocks = replacement.flatMap(\.renderBlocks)
        if completedRenderBlocks == nil { pages = StableMarkdownPage.pages(accumulatedRenderBlocks) }
    }
    var committedCharacterCount = 0
    var replacementCommitRevision: UInt64 = 0
    /// Changes only when a stable Markdown block/page changes. Tail cursor
    /// publications reuse this value, so SwiftUI can leave stable pages alone.
    var renderRevision: UInt64 = 0
    var renderBlockIDs: [UUID] = []
    /// 第 305 条：这一份是第几次翻版本换上的（解析模型的 `versionSwitchRevision`）。跟着这份块一起交出去，
    /// 正文那一层按它决定"刚翻过来"，不会把这个记号用到还没换下去的旧版本的块上。
    var versionSwitch: UInt64 = 0
    /// Bounded source preview for the active, not-yet-committed tail. The full
    /// pending source remains private to the parser model.
    var pendingText = ""

    static let empty = IncrementalMarkdownPresentation()
}

private struct CompletedMarkdownIdentity: Hashable, Sendable, Codable {
    let sessionID: UUID
    let streamID: UUID
    let sourceID: UUID
    var isReasoning = false
    var archiveKey: String { "\(sessionID)-\(streamID)-\(sourceID)-\(isReasoning)" }
}

@MainActor
private enum CompletedMarkdownPresentationCache {
    struct Archive: Codable, Sendable {
        let identity: CompletedMarkdownIdentity
        let source: String
        let blocks: [StableMarkdownBlock]
    }
    private(set) static var epoch: UInt64 = 0
    private static var sessionEpochs: [UUID: UInt64] = [:]
    private static var deletingSessions: Set<UUID> = []
    static func sessionEpoch(_ id: UUID) -> UInt64 { sessionEpochs[id, default: 0] }
    struct Entry {
        let source: String
        let presentation: IncrementalMarkdownPresentation
        let cost: Int
    }
    private static var entries: [CompletedMarkdownIdentity: Entry] = [:]
    private static var order: [CompletedMarkdownIdentity] = []
    private static var cost = 0

    /// 第 305 条：版本缓存。当前对话最后一条回答左右两个版本整篇解析好的结果钉在这里，不被别的挤掉，
    /// 切过去直接用。每个最多 25MB、一共 50MB；算进全 App 500MB（`MarkdownDrawBudget`），手机内存紧时最先清。
    /// 字节是估的：原文 UTF-16 两字节，连同解析出的块和属性一共按这个的 4 倍算（没量过）。
    static let versionBytesLimit = 25 * 1_048_576
    static let versionTotalBytesLimit = 50 * 1_048_576
    private static var pinned: [CompletedMarkdownIdentity: Int] = [:]
    static var pinnedBytes: Int { pinned.values.reduce(0, +) }
    static func estimatedBytes(_ source: String) -> Int { source.utf16.count * 2 * 4 }

    /// 换成这几个版本（按先后，前面的先占名额）；只钉已经在缓存里、原文对得上的，没钉上的照常可以被挤掉。
    static func pinVersions(_ versions: [(identity: CompletedMarkdownIdentity, source: String)]) {
        pinned = [:]
        var total = 0
        for version in versions {
            guard let entry = entries[version.identity], entry.source == version.source else { continue }
            let bytes = estimatedBytes(entry.source)
            guard bytes <= versionBytesLimit, total + bytes <= versionTotalBytesLimit else { continue }
            pinned[version.identity] = bytes
            total += bytes
        }
    }

    /// 手机内存紧：钉着的版本连同整篇结果一起扔掉（正在看的版本不在里面）。
    static func dropPinnedVersions() {
        for identity in pinned.keys {
            if let entry = entries.removeValue(forKey: identity) { cost -= entry.cost }
            order.removeAll { $0 == identity }
        }
        pinned = [:]
    }

    #if DEBUG
    static var regressionPinnedIdentities: Set<CompletedMarkdownIdentity> { Set(pinned.keys) }
    #endif

    static func restore(identity: CompletedMarkdownIdentity, source: String) async {
        guard !deletingSessions.contains(identity.sessionID), entries[identity]?.source != source else { return }
        let lease = epoch
        let sessionLease = sessionEpoch(identity.sessionID)
        let saved = await Task.detached(priority: .utility) {
            PresentationArchiveStore.shared.read(Archive.self, kind: "document", key: identity.archiveKey)
        }.value
        guard !Task.isCancelled, lease == epoch, sessionLease == sessionEpoch(identity.sessionID),
              let saved, saved.identity == identity, saved.source == source,
              Set(saved.blocks.map(\.id)).count == saved.blocks.count else { return }
        var presentation = IncrementalMarkdownPresentation.empty
        presentation.completedBlocks = saved.blocks.map(\.block)
        presentation.complete(with: saved.blocks, keepingStartsOf: [])
        presentation.committedCharacterCount = source.count
        insert(presentation, source: source, for: identity, persists: false)
    }

    static func value(for identity: CompletedMarkdownIdentity, source: String) -> Entry? {
        // View construction and layout only consult memory. Disk restoration
        // is awaited by preparation or the parser's completion worker.
        guard !deletingSessions.contains(identity.sessionID),
              let entry = entries[identity], entry.source == source else { return nil }
        order.removeAll { $0 == identity }
        order.append(identity)
        return entry
    }

    static func insert(_ presentation: IncrementalMarkdownPresentation, source: String,
                       for identity: CompletedMarkdownIdentity, persists: Bool = true) {
        let newCost = source.utf16.count
        if persists {
            PresentationArchiveStore.shared.write(Archive(identity: identity, source: source, blocks: presentation.renderBlocks),
                kind: "document", key: identity.archiveKey)
        }
        guard newCost <= 2_000_000 else { return }
        if let old = entries.removeValue(forKey: identity) { cost -= old.cost }
        order.removeAll { $0 == identity }
        while order.count >= 512 || cost + newCost > 12_000_000 {
            // 第 305 条：钉着的版本不挤。
            guard let index = order.firstIndex(where: { pinned[$0] == nil }) else { break }
            if let old = entries.removeValue(forKey: order.remove(at: index)) { cost -= old.cost }
        }
        entries[identity] = Entry(source: source, presentation: presentation, cost: newCost)
        order.append(identity)
        cost += newCost
    }

    static func clear() {
        epoch &+= 1
        entries.removeAll()
        order.removeAll()
        cost = 0
        pinned = [:]
    }

    static func removeSession(_ id: UUID) {
        sessionEpochs[id, default: 0] &+= 1
        deletingSessions.insert(id)
        pinned = pinned.filter { $0.key.sessionID != id }
        for key in order.filter({ $0.sessionID == id }) {
            if let entry = entries.removeValue(forKey: key) { cost -= entry.cost }
        }
        order.removeAll { $0.sessionID == id }
    }

    static func finishRemovingSession(_ id: UUID, lease: UInt64) {
        if sessionEpoch(id) == lease { deletingSessions.remove(id) }
    }
}

/// Empty CommonMark results include reference definitions, not just whitespace.
private func blocksOrPlainTextFallback(
    _ blocks: [RichMarkdownBlock],
    source: String
) -> [RichMarkdownBlock] {
    // Literal recovery is already represented by .plainText in the parser.
    _ = source
    return blocks
}

@MainActor
private final class IncrementalMarkdownParseModel: ObservableObject {
    private var completionIdentity: CompletedMarkdownIdentity?
    private var restoredSource: String?
    /// 第 305 条：翻到了另一个已经写完的版本（身份变的时候原文已经写完），还没换上。出字时换身份（重试）不算。
    private var switchingVersion = false
    /// 第 305 条：每换上一个翻过来的版本加一，记在换上的那份结果上（`IncrementalMarkdownPresentation.versionSwitch`）。
    private var versionSwitchRevision: UInt64 = 0
    /// 第 305 条：翻到的版本缓存里没有时，整篇解析完、换上之前先把块高从下往上量好（旧版本先留着）。
    /// 正文那一层每次 body 交进来（宽度、排版环境跟着变）；没有宽度时是 nil，照旧直接换。
    var measureBeforeVersionCommit: (@MainActor ([StableMarkdownBlock]) async -> Void)?

    #if DEBUG
    /// 第 305 条回归看：翻版本时直接用了缓存里整篇解析好的结果几次。
    static var regressionVersionCacheAdoptions = 0
    /// 第 305 条回归看：翻到缓存里没有的版本、换上前先量块高几次。
    static var regressionVersionMeasures = 0
    #endif

    init(identity: CompletedMarkdownIdentity? = nil, initialSource: String? = nil) {
        completionIdentity = identity
        if let identity, let initialSource,
           let entry = CompletedMarkdownPresentationCache.value(for: identity, source: initialSource) {
            presentation = entry.presentation
            restoredSource = initialSource
            PresentationDiagnostics.event("markdown.completed.cacheHit")
        }
    }

    /// `finished`：原文已经写完。写完以后身份变了 = 翻版本（第 305 条）。
    func setCompletionIdentity(_ identity: CompletedMarkdownIdentity?, finished: Bool = false) {
        if completionIdentity != identity {
            restoredSource = nil
            switchingVersion = finished && completionIdentity != nil && identity?.isReasoning == false
        }
        completionIdentity = identity
    }

    func discardRestoredSource() { restoredSource = nil }
    /// A pathological stream can leave one paragraph or fence open for its
    /// whole lifetime. Keep the private tail bounded so boundary scans and
    /// detached parses have a finite working set. The terminal whole-document
    /// parse still receives the authoritative source from the reveal model.
    private static let maximumPendingSourceUTF16 = 64_000
    private static let retainedPendingSourceUTF16 = 32_000
    private static let maximumPendingAppendUTF16 = 16_384
    private static let fallbackChunkUTF16 = 16_384
    private static let maximumIncrementalFragmentUTF16 = 16_384
    /// A source replacement that reaches already-committed Markdown blocks is
    /// rare (normally only a provider correction or a grapheme composition at
    /// a block boundary). Keep that exceptional rebuild bounded; an active
    /// tail is handled in place below without copying the document prefix.
    private static let maximumDisplayedReplacementUTF16 = 64_000
    private static let maximumCompletionPrefixComparisonBlocks = 2_048
    private static let maximumCompletionPrefixComparisonCharacters = 120_000

    /// One published value makes "append render model + advance source
    /// boundary" atomic to SwiftUI. The full source is never published while
    /// the stream is live; only a bounded preview of the pending tail crosses
    /// the view boundary.
    @Published private var publicationRevision: UInt64 = 0
    private(set) var presentation =
        IncrementalMarkdownPresentation.empty
    private weak var presentationActivity: ChatPresentationActivity?
    private var activitySubscription: AnyCancellable?
    private var hasDeferredPublication = false

    func observePresentationActivity(_ activity: ChatPresentationActivity?) {
        guard presentationActivity !== activity || activitySubscription == nil else { return }
        activitySubscription?.cancel()
        presentationActivity = activity
        activitySubscription = activity?.changes.sink { [weak self] active in
            guard let self, active, self.hasDeferredPublication else { return }
            self.hasDeferredPublication = false
            self.publicationRevision &+= 1
        }
        if activity == nil, hasDeferredPublication {
            hasDeferredPublication = false
            publicationRevision &+= 1
        }
    }

    private func setPresentation(_ next: IncrementalMarkdownPresentation) {
        // An already-running parse may finish in the background. Keep its
        // result, but notify the retained surface only when visible again.
        if presentationActivity?.isActive == false { hasDeferredPublication = true }
        else { publicationRevision &+= 1 }
        presentation = next
    }

    private struct Request {
        let revision: UInt64
        let epoch: UInt64
        let generation: UInt64
        /// For an incremental request this is one closed-boundary fragment.
        /// For completion it is the authoritative whole document.
        let source: String
        let baseCharacterCount: Int
        let characterCount: Int
        let commitsEntireDocument: Bool
        let replacesDisplayedDocument: Bool
        let isWindowReplacement: Bool
        /// The source mutation revision represented by a replacement or
        /// completion request. Incremental append requests leave this nil.
        let sourceMutationRevision: UInt64?
    }

    private var currentGeneration: UInt64?
    private var latestRevision: UInt64 = 0
    private var epoch: UInt64 = 0
    private var nextChunkID: UInt64 = 0
    private var completedSource: String?
    private var pendingRequest: Request?
    private var worker: Task<Void, Never>?
    private var workerID: UUID?
    /// Characters received from the playout clock but not yet committed into
    /// parsed chunks. This String is private and remains uniquely owned except
    /// for one bounded fragment copied into a detached parse request.
    private var pendingSource = ""
    private var pendingSourceUTF16Count = 0
    private var pendingSourceCharacterCount = 0
    private var receivedSourceUTF16Count = 0
    private var receivedCharacterCount = 0
    /// The newest source mutation revision whose live representation has been
    /// reconciled (or deliberately deferred to the completion authority).
    /// This is separate from the displayed Character cursor: a combining mark
    /// can change source bytes without changing that cursor at all.
    private var handledSourceMutationRevision: UInt64 = 0
    /// A full replacement is parsed off the main actor. Keep its revision
    /// around so a row that leaves the hierarchy can retry it after `stop()`
    /// cancels the worker, instead of treating the old chunks as current.
    private var pendingReplacementMutationRevision: UInt64?
    private var deferredReplacementMutationRevision: UInt64?
    private var lastBoundaryScanTime: CFTimeInterval?
    private var boundaryScanTask: Task<Void, Never>?
    private var lastBoundaryScanUTF16Count = 0
    private var completionRequested = false
    private var requestedCompletionSource: String?
    /// A rare source replacement is parsed against a detached snapshot while
    /// the previous chunks remain mounted. Display updates that arrive during
    /// that parse are coalesced and replayed after the replacement commits.
    private var replacementInFlight = false
    private var deferredDisplayedCharacterCount: Int?
    private var deferredDisplayedMutationRevision: UInt64?
    private var deferredOversizedReplacementCharacterCount: Int?
    /// Once a committed block has been invalidated, every subsequent source
    /// mutation must use a full replacement until that replacement (or the
    /// terminal authority) commits. This prevents a later tail fast-path from
    /// attaching new text to an AST whose prefix is already stale.
    private var requiresFullReplacement = false
    /// A cancelled replacement may not produce another SwiftUI value while a
    /// lazy row is detached. Force reconciliation on its next appearance even
    /// when the source mutation revision itself did not change.
    private var needsReconcileOnResume = false
    /// A source generation can change while the previous rich surface is still
    /// valid on screen. Keep that surface mounted until the first replacement
    /// for the new generation commits; do not let an intermediate zero cursor
    /// turn the transition into a blank view.
    private var generationReplacementPending = false
    private var replacementCommitRevision: UInt64 = 0
    private var renderRevision: UInt64 = 0

    func submitDisplayed(
        generation: UInt64,
        displayedCharacterCount: Int,
        sourceMutationRevision: UInt64,
        source: StreamingRevealModel
    ) {
        guard restoredSource == nil else { return }
        let isNewGeneration: Bool
        if let currentGeneration {
            // SwiftUI can replay an older value after a newer transaction (in
            // particular when a lazy row is reattached). Never let that value
            // roll the parser back to an already superseded source.
            guard generation >= currentGeneration else {
                return
            }
            isNewGeneration = generation > currentGeneration
            if isNewGeneration {
                resetStorage(
                    for: generation,
                    sourceMutationRevision: sourceMutationRevision,
                    preservingPresentation: true
                )
            }
        } else {
            currentGeneration = generation
            isNewGeneration = false
        }

        // A newer generation is allowed to replace a previously completed
        // surface; an old/equal-generation display callback is not.
        guard !completionRequested else {
            return
        }

        // Reconcile source revisions before entering the generation lease. A
        // stale cursor must not be able to queue an empty/old replacement or
        // consume a newer correction that is already pending.
        if !isNewGeneration,
           sourceMutationRevision < handledSourceMutationRevision
            || sourceMutationRevision
                < (deferredReplacementMutationRevision ?? 0) {
            return
        }

        if !isNewGeneration,
           needsReconcileOnResume,
           deferredReplacementMutationRevision == sourceMutationRevision,
           deferredOversizedReplacementCharacterCount != nil {
            if retryDeferredOversizedReplacement(
                generation: generation,
                displayedCharacterCount: displayedCharacterCount,
                sourceMutationRevision: sourceMutationRevision,
                source: source
            ) {
                deferDisplayedCharacterCount(
                    displayedCharacterCount,
                    mutationRevision: sourceMutationRevision
                )
                needsReconcileOnResume = false
                return
            }
            // The bounded emergency retry is deliberately one-shot. If the
            // source is still too large, completion remains the authority and
            // repeated onAppear/display callbacks must not start a parse loop.
            needsReconcileOnResume = false
        }

        if generationReplacementPending {
            // A zero cursor is a legitimate first frame for a new source, but
            // it is not a reason to clear the old surface. Wait for the first
            // visible source (or for completion authority) before queueing the
            // atomic replacement.
            guard displayedCharacterCount > 0 else {
                return
            }
            if replacementInFlight {
                if sourceMutationRevision > handledSourceMutationRevision {
                    // A correction may arrive while the first generation
                    // replacement is still parsing. Invalidate that detached
                    // request and queue the newest bytes so the old result
                    // cannot briefly flash back onto the screen.
                    invalidateReplacementRequest()
                    guard let replacement = source.displayedSourceDelta(
                        from: 0,
                        to: displayedCharacterCount
                    ) else {
                        return
                    }
                    queueDisplayedDocumentReplacement(
                        generation: generation,
                        displayedCharacterCount: displayedCharacterCount,
                        source: replacement,
                        sourceMutationRevision: sourceMutationRevision,
                        isWindowReplacement: false
                    )
                }
                deferDisplayedCharacterCount(
                    displayedCharacterCount,
                    mutationRevision: sourceMutationRevision
                )
                return
            }
            guard let replacement = source.displayedSourceDelta(
                from: 0,
                to: displayedCharacterCount
            ) else {
                return
            }
            queueDisplayedDocumentReplacement(
                generation: generation,
                displayedCharacterCount: displayedCharacterCount,
                source: replacement,
                sourceMutationRevision: sourceMutationRevision,
                isWindowReplacement: false
            )
            deferDisplayedCharacterCount(
                displayedCharacterCount,
                mutationRevision: sourceMutationRevision
            )
            return
        }

        let hasNewSourceMutation = sourceMutationRevision
            > handledSourceMutationRevision
        let mustReconcileOnResume = needsReconcileOnResume

        // A same-generation window replacement has no source mutation number.
        // Re-queue it explicitly on re-attach; relying on an `onChange` for a
        // value that did not change would leave the old AST mounted forever.
        if !replacementInFlight,
           mustReconcileOnResume,
           requiresFullReplacement,
           pendingReplacementMutationRevision == nil,
           deferredReplacementMutationRevision == nil,
           !hasNewSourceMutation,
           let replacement = source.displayedSourceDelta(
               from: 0,
               to: displayedCharacterCount
           ) {
            queueDisplayedDocumentReplacement(
                generation: generation,
                displayedCharacterCount: displayedCharacterCount,
                source: replacement
            )
            deferDisplayedCharacterCount(
                displayedCharacterCount,
                mutationRevision: sourceMutationRevision
            )
            needsReconcileOnResume = false
            return
        }
        if replacementInFlight {
            // Keep the old AST mounted while a replacement is parsed. The
            // committed cursor is updated when that parse wins; this latch
            // lets the presentation view replay any characters released in
            // the meantime instead of appending them to stale chunks.
            let activeRevision = pendingReplacementMutationRevision ?? 0
            if sourceMutationRevision > activeRevision {
                deferDisplayedCharacterCount(
                    displayedCharacterCount,
                    mutationRevision: sourceMutationRevision
                )
                // A newer correction supersedes the detached parse that is
                // currently running. Bump both guards so its result cannot
                // briefly publish stale Markdown; the same worker will pick
                // up the newest queued replacement after it returns.
                invalidateReplacementRequest()
                replaceDisplayedSource(
                    generation: generation,
                    displayedCharacterCount: displayedCharacterCount,
                    sourceMutationRevision: sourceMutationRevision,
                    source: source
                )
                // `replaceDisplayedSource` clears the deferred latch when it
                // queues a new request. Restore it only when parsing is still
                // active; a synchronous tail repair has already reconciled
                // the cursor and must not retain a stale latch.
                if replacementInFlight {
                    deferDisplayedCharacterCount(
                        displayedCharacterCount,
                        mutationRevision: sourceMutationRevision
                    )
                }
            } else {
                deferDisplayedCharacterCount(
                    displayedCharacterCount,
                    mutationRevision: sourceMutationRevision
                )
                return
            }
            if replacementInFlight {
                return
            }
        } else if mustReconcileOnResume || hasNewSourceMutation {
            replaceDisplayedSource(
                generation: generation,
                displayedCharacterCount: displayedCharacterCount,
                sourceMutationRevision: sourceMutationRevision,
                source: source
            )
            if replacementInFlight {
                deferDisplayedCharacterCount(
                    displayedCharacterCount,
                    mutationRevision: sourceMutationRevision
                )
                needsReconcileOnResume = false
                return
            }
            if sourceMutationRevision > handledSourceMutationRevision,
               deferredReplacementMutationRevision != sourceMutationRevision {
                // The source could not be read within the bounded repair path.
                // Keep the resume latch so a later onAppear or completion can
                // retry instead of appending to stale chunks.
                needsReconcileOnResume = true
                return
            }
            needsReconcileOnResume = false
        }

        if deferredReplacementMutationRevision == sourceMutationRevision {
            // This revision reached an already-committed prefix that was too
            // large to rebuild live. Do not append a newer suffix to the old
            // AST; completion owns the authoritative hand-off.
            deferDisplayedCharacterCount(
                displayedCharacterCount,
                mutationRevision: sourceMutationRevision
            )
            return
        }

        // SwiftUI may deliver an older cursor after a newer display snapshot
        // in the same transaction. Never infer a generation reset from that
        // numeric regression: clearing `presentation` here produced the
        // one-frame black flash seen while scrolling. A real source identity
        // change is handled by the generation guard above.
        if displayedCharacterCount < receivedCharacterCount {
            return
        }

        guard displayedCharacterCount > receivedCharacterCount else {
            return
        }

        let startCharacterCount = receivedCharacterCount
        let delta: String
        if let sourceDelta = source.displayedSourceDelta(
            from: startCharacterCount,
            to: displayedCharacterCount
        ) {
            delta = sourceDelta
        } else {
            // A same-generation window slide (used by the optional latest
            // window mode) cannot be represented as an append. Queue an
            // atomic replacement while retaining the old AST until parsing
            // wins, so the scroll surface never passes through empty state.
            guard let replacement = source.displayedSourceDelta(
                from: 0,
                to: displayedCharacterCount
            ) else {
                return
            }
            queueDisplayedDocumentReplacement(
                generation: generation,
                displayedCharacterCount: displayedCharacterCount,
                source: replacement
            )
            deferDisplayedCharacterCount(
                displayedCharacterCount,
                mutationRevision: sourceMutationRevision
            )
            return
        }

        // A display cursor can jump by thousands of characters when the
        // initial network packet is large or the renderer catches up. Append
        // bounded pieces so the pending String never briefly aliases a
        // megabyte-sized delta and so the pressure valve can run between
        // pieces.
        var remaining = delta[...]
        while !remaining.isEmpty {
            let piece = remaining.prefix(
                upToUTF16Count: Self.maximumPendingAppendUTF16
            )
            let pieceText = detachedString(String(piece))
            guard !pieceText.isEmpty else {
                break
            }
            pendingSource.append(contentsOf: pieceText)
            pendingSourceUTF16Count += pieceText.utf16.count
            pendingSourceCharacterCount += pieceText.count
            receivedSourceUTF16Count += pieceText.utf16.count
            remaining = remaining.dropFirst(pieceText.count)
            enforcePendingSourceBudget()
        }
        receivedCharacterCount = displayedCharacterCount
        publishPendingPreview()
        scheduleIncrementalParseIfNeeded()
    }

    /// Parse a replacement source while retaining the currently mounted AST.
    /// This is uncommon (grapheme composition, CRLF, ZWJ/variation selectors,
    /// or a provider correction), so the old chunks remain visible until the
    /// detached parser returns an authoritative replacement. The commit then
    /// swaps the chunks atomically, avoiding a transient empty surface.
    func replaceDisplayedSource(
        generation: UInt64,
        displayedCharacterCount: Int,
        sourceMutationRevision: UInt64,
        source: StreamingRevealModel
    ) {
        guard !completionRequested else {
            return
        }

        let isPendingReplacementRetry =
            pendingReplacementMutationRevision == sourceMutationRevision
        let isDeferredReplacementRetry =
            deferredReplacementMutationRevision == sourceMutationRevision
        guard sourceMutationRevision > handledSourceMutationRevision
                || isPendingReplacementRetry
                || isDeferredReplacementRetry else {
            return
        }

        if sourceMutationRevision > handledSourceMutationRevision,
           deferredReplacementMutationRevision != sourceMutationRevision {
            deferredReplacementMutationRevision = nil
            deferredOversizedReplacementCharacterCount = nil
        }

        let committedCharacterCount = presentation.committedCharacterCount

        // In the normal case the changed grapheme is still in the active
        // pending tail. Replace that tail in place and keep every previously
        // parsed chunk mounted. This path copies only the uncommitted suffix,
        // not the complete answer prefix.
        //
        // 补全的那一口常常还带着后面几个字，屏幕同一次又多放了几个字也照样只换正在写的这一段
        // （2026-10-09，问题清单第 37 条）。原来要求显示的字数没变，不满足就走下面的整段重解析：
        // 已显示不到 64,000 个 UTF-16 时整篇换上，连没写完的最后一行也当成写完的一段提交；
        // 超过时留给结束核对，此后不再接收新字，屏幕停到回答结束。这里只核对解析这一层自己的账：
        // 正在写的这一段恰好是"已提交"到"已收到"之间的字，新显示的字数不比已收到的少。
        let expectedPendingCharacterCount = displayedCharacterCount
            - committedCharacterCount
        if !requiresFullReplacement,
           pendingReplacementMutationRevision == nil,
           deferredReplacementMutationRevision == nil,
           source.sourceMutationCanReplacePendingTail(),
           expectedPendingCharacterCount > 0,
           let pendingReplacement = source.displayedSourceDelta(
               from: committedCharacterCount,
               to: displayedCharacterCount
           ),
           pendingReplacement.count == expectedPendingCharacterCount,
           displayedCharacterCount >= receivedCharacterCount,
           pendingSourceCharacterCount == receivedCharacterCount - committedCharacterCount {
            let previousPendingUTF16Count = pendingSourceUTF16Count
            let replacementTail = detachedString(pendingReplacement)
            let replacementTailUTF16Count = replacementTail.utf16.count

            epoch &+= 1
            latestRevision &+= 1
            pendingRequest = nil
            pendingSource = replacementTail
            pendingSourceUTF16Count = replacementTailUTF16Count
            pendingSourceCharacterCount = max(
                0,
                displayedCharacterCount - committedCharacterCount
            )
            // The absolute UTF-16 cursor was already accounted for before the
            // replacement. Adjust only the active tail's changed byte count;
            // this avoids rescanning the committed prefix.
            receivedSourceUTF16Count = max(
                0,
                receivedSourceUTF16Count
                    + replacementTailUTF16Count
                    - previousPendingUTF16Count
            )
            receivedCharacterCount = displayedCharacterCount
            lastBoundaryScanTime = nil
            lastBoundaryScanUTF16Count = 0
            replacementInFlight = false
            pendingReplacementMutationRevision = nil
            deferredReplacementMutationRevision = nil
            deferredDisplayedCharacterCount = nil
            deferredDisplayedMutationRevision = nil
            deferredOversizedReplacementCharacterCount = nil
            handledSourceMutationRevision = max(
                handledSourceMutationRevision,
                sourceMutationRevision
            )
            needsReconcileOnResume = false
            publishPendingPreview()
            scheduleIncrementalParseIfNeeded(force: true)
            PresentationDiagnostics.event(
                "markdown.displayedSourceReplacement.tail",
                value: replacementTailUTF16Count
            )
            return
        }

        // If the changed grapheme is already inside committed blocks, a full
        // prefix replacement is the only lossless live repair. Bound that
        // exceptional path so a long answer never pays a large copy/parse just
        // because one combining mark arrived at a block boundary. Completion
        // will still parse the authoritative full source.
        if deferredReplacementMutationRevision == sourceMutationRevision,
           deferredOversizedReplacementCharacterCount != nil {
            return
        }
        guard let displayedUTF16Count = source.displayedSourceUTF16Count(
            upTo: displayedCharacterCount,
            maximum: Self.maximumDisplayedReplacementUTF16
        ),
        displayedUTF16Count <= Self.maximumDisplayedReplacementUTF16,
        let replacement = source.displayedSourceDelta(
            from: 0,
            to: displayedCharacterCount
        ) else {
            // Keep the currently mounted surface intact and hand this rare
            // long-prefix correction to the authoritative completion parse.
            // Invalidate any older incremental result so it cannot overwrite
            // the source revision that was just observed.
            epoch &+= 1
            latestRevision &+= 1
            pendingRequest = nil
            requiresFullReplacement = true
            replacementInFlight = false
            pendingReplacementMutationRevision = nil
            deferredReplacementMutationRevision = sourceMutationRevision
            deferredOversizedReplacementCharacterCount = displayedCharacterCount
            handledSourceMutationRevision = max(
                handledSourceMutationRevision,
                sourceMutationRevision
            )
            PresentationDiagnostics.event(
                "markdown.displayedSourceReplacement.deferred",
                value: displayedCharacterCount
            )
            return
        }

        // Invalidate an older incremental/replacement parse, but deliberately
        // leave `presentation` untouched until the replacement commit.
        epoch &+= 1
        latestRevision &+= 1
        pendingRequest = Request(
            revision: latestRevision,
            epoch: epoch,
            generation: generation,
            source: detachedString(replacement),
            baseCharacterCount: 0,
            characterCount: displayedCharacterCount,
            commitsEntireDocument: false,
            replacesDisplayedDocument: true,
            isWindowReplacement: false,
            sourceMutationRevision: sourceMutationRevision
        )
        requiresFullReplacement = true
        replacementInFlight = true
        pendingReplacementMutationRevision = sourceMutationRevision
        deferredReplacementMutationRevision = nil
        deferredOversizedReplacementCharacterCount = nil
        deferredDisplayedCharacterCount = nil
        deferredDisplayedMutationRevision = nil
        startWorkerIfNeeded()
    }

    func submitCompletion(
        generation: UInt64,
        source: String,
        characterCount: Int,
        sourceMutationRevision: UInt64
    ) {
        if let currentGeneration, generation < currentGeneration { return }
        let authoritativeCharacterCount = source.count
        // 第 305 条：翻版本先读缓存。这个版本以前整篇解析过（看过、或者提前准备过），直接换上存着的结果：
        // 块的身份和量好的高度对得上，不再整篇重新解析、重新编号（重新编号以后块高全对不上，长回答要整篇重排）。
        // 换上不算"整段替换"，块不淡入。
        if switchingVersion, restoredSource == nil, completedSource != source, let completionIdentity,
           let entry = CompletedMarkdownPresentationCache.value(for: completionIdentity, source: source) {
            var cached = entry.presentation
            cached.replacementCommitRevision = presentation.replacementCommitRevision
            switchingVersion = false
            versionSwitchRevision &+= 1
            cached.versionSwitch = versionSwitchRevision
            publish(cached)
            restoredSource = source
            PresentationDiagnostics.event("markdown.completed.versionCacheHit")
            #if DEBUG
            Self.regressionVersionCacheAdoptions += 1
            #endif
        }
        if restoredSource == source {
            resetStorage(for: generation, sourceMutationRevision: sourceMutationRevision,
                         preservingPresentation: true)
            currentGeneration = generation
            completedSource = source
            restoredSource = nil
            receivedCharacterCount = authoritativeCharacterCount
            receivedSourceUTF16Count = source.utf16.count
            nextChunkID = (presentation.chunks.map(\.id).max() ?? 0) &+ 1
            generationReplacementPending = false
            requiresFullReplacement = false
        }
        restoredSource = nil
        if characterCount != authoritativeCharacterCount {
            PresentationDiagnostics.event(
                "markdown.completion.cursorCorrected",
                value: characterCount
            )
        }
        if currentGeneration != generation {
            resetStorage(
                for: generation,
                sourceMutationRevision: sourceMutationRevision,
                preservingPresentation: true
            )
        } else if authoritativeCharacterCount < presentation.committedCharacterCount {
            // Keep the mounted incremental surface in place. Completion is an
            // atomic authority and can replace a shorter corrected document;
            // clearing here would create a black frame before that parse wins.
            PresentationDiagnostics.event(
                "markdown.completion.cursorShorterThanCommitted",
                value: authoritativeCharacterCount
            )
        } else if currentGeneration == nil {
            currentGeneration = generation
        }

        if completedSource == source {
            // A lazy row may be mounted again after the terminal parse. The
            // source is already authoritative, so acknowledge this revision
            // without scheduling another whole-document parse. Keep the
            // completion gate closed: any genuinely newer terminal source is
            // still accepted by `submitCompletion`, while a late/replayed
            // display cursor must not append onto the completed AST.
            handledSourceMutationRevision = max(
                handledSourceMutationRevision,
                sourceMutationRevision
            )
            requestedCompletionSource = source
            completionRequested = true
            return
        }
        guard requestedCompletionSource != source else {
            return
        }

        // Completion is the authority. Supersede a live replacement or an
        // incremental fragment before queueing the whole-document request.
        boundaryScanTask?.cancel()
        boundaryScanTask = nil
        epoch &+= 1
        latestRevision &+= 1
        pendingRequest = nil
        completionRequested = true
        requestedCompletionSource = source
        // Completion authority supersedes a pending generation replacement;
        // its winning parse will perform the one atomic hand-off instead.
        generationReplacementPending = false
        replacementInFlight = false
        pendingReplacementMutationRevision = nil
        requiresFullReplacement = true
        deferredReplacementMutationRevision = nil
        deferredDisplayedCharacterCount = nil
        deferredOversizedReplacementCharacterCount = nil
        pendingRequest = Request(
            revision: latestRevision,
            epoch: epoch,
            generation: generation,
            source: source,
            baseCharacterCount: presentation.committedCharacterCount,
            characterCount: authoritativeCharacterCount,
            commitsEntireDocument: true,
            replacesDisplayedDocument: false,
            isWindowReplacement: false,
            sourceMutationRevision: sourceMutationRevision
        )
        startWorkerIfNeeded()
    }

    func resetForNewGeneration(
        _ generation: UInt64,
        sourceMutationRevision: UInt64 = 0
    ) {
        guard currentGeneration != generation else {
            return
        }
        resetStorage(
            for: generation,
            sourceMutationRevision: sourceMutationRevision,
            preservingPresentation: true
        )
    }

    func stop() {
        // Invalidate the revision before cancelling the actor task. The
        // detached parser cannot always be interrupted, so an old result may
        // still return after this view is re-mounted; its revision must never
        // be allowed to become the new snapshot.
        boundaryScanTask?.cancel()
        boundaryScanTask = nil
        let replacementNeedsResume =
            replacementInFlight
                || pendingReplacementMutationRevision != nil
                || pendingRequest?.replacesDisplayedDocument == true
                || generationReplacementPending
        epoch &+= 1
        latestRevision &+= 1
        worker?.cancel()
        worker = nil
        workerID = nil
        pendingRequest = nil
        pendingSource = ""
        pendingSourceUTF16Count = 0
        pendingSourceCharacterCount = 0
        receivedSourceUTF16Count = 0
        // Keep the committed cursor when a lazy row temporarily leaves the
        // hierarchy. On re-attachment the next displayed delta starts after
        // this cursor; resetting it to zero would append the same source a
        // second time to the existing chunks.
        receivedCharacterCount = presentation.committedCharacterCount
        lastBoundaryScanTime = nil
        lastBoundaryScanUTF16Count = 0
        // A committed terminal document remains authoritative across lazy-row
        // detach/attach cycles. `submitCompletion` does not depend on this gate
        // and can still replace it if a genuinely newer final source arrives.
        completionRequested = completedSource != nil
        requestedCompletionSource = nil
        replacementInFlight = false
        deferredDisplayedCharacterCount = nil
        deferredDisplayedMutationRevision = nil
        // Keep replacement revision markers across a lazy row detach. If a
        // detached parse was cancelled, the next onAppear must retry it; if a
        // long repair was deferred, completion still owns that hand-off.
        needsReconcileOnResume = replacementNeedsResume
    }

    private func resetStorage(
        for generation: UInt64,
        sourceMutationRevision: UInt64? = nil,
        preservingPresentation: Bool = false
    ) {
        boundaryScanTask?.cancel()
        boundaryScanTask = nil
        epoch &+= 1
        currentGeneration = generation
        // A generation lease invalidates any detached parse from the previous
        // source. Cancel and release the task handle immediately so the new
        // replacement is not queued behind a stale whole-document parse; the
        // epoch/revision guards below still make a late result harmless.
        worker?.cancel()
        worker = nil
        workerID = nil
        if !preservingPresentation {
            setPresentation(.empty)
        }
        completedSource = nil
        nextChunkID = 0
        pendingRequest = nil
        pendingSource = ""
        pendingSourceUTF16Count = 0
        pendingSourceCharacterCount = 0
        receivedSourceUTF16Count = 0
        receivedCharacterCount = 0
        handledSourceMutationRevision = sourceMutationRevision
            ?? handledSourceMutationRevision
        pendingReplacementMutationRevision = nil
        deferredReplacementMutationRevision = nil
        lastBoundaryScanTime = nil
        lastBoundaryScanUTF16Count = 0
        completionRequested = false
        requestedCompletionSource = nil
        replacementInFlight = false
        requiresFullReplacement = false
        deferredDisplayedCharacterCount = nil
        deferredDisplayedMutationRevision = nil
        deferredOversizedReplacementCharacterCount = nil
        needsReconcileOnResume = false
        generationReplacementPending = preservingPresentation
        requiresFullReplacement = preservingPresentation
    }

    /// Invalidate a detached replacement without clearing the mounted
    /// presentation. The worker may still be inside cmark; epoch/revision
    /// guards make its eventual result a no-op while allowing the same worker
    /// to consume the newer request.
    private func invalidateReplacementRequest() {
        guard replacementInFlight else {
            return
        }
        epoch &+= 1
        latestRevision &+= 1
        pendingRequest = nil
        replacementInFlight = false
        pendingReplacementMutationRevision = nil
    }

    private func queueDisplayedDocumentReplacement(
        generation: UInt64,
        displayedCharacterCount: Int,
        source: String
    ) {
        queueDisplayedDocumentReplacement(
            generation: generation,
            displayedCharacterCount: displayedCharacterCount,
            source: source,
            sourceMutationRevision: nil,
            isWindowReplacement: true
        )
    }

    /// Queues one atomic replacement of the displayed document. A window
    /// replacement carries no source mutation number; a source-mutation
    /// replacement records the revision it represents so the commit path can
    /// acknowledge exactly that revision.
    private func queueDisplayedDocumentReplacement(
        generation: UInt64,
        displayedCharacterCount: Int,
        source: String,
        sourceMutationRevision: UInt64?,
        isWindowReplacement: Bool
    ) {
        guard !completionRequested else {
            return
        }
        epoch &+= 1
        latestRevision &+= 1
        pendingRequest = Request(
            revision: latestRevision,
            epoch: epoch,
            generation: generation,
            source: detachedString(source),
            baseCharacterCount: 0,
            characterCount: displayedCharacterCount,
            commitsEntireDocument: false,
            replacesDisplayedDocument: true,
            isWindowReplacement: isWindowReplacement,
            sourceMutationRevision: isWindowReplacement ? nil : sourceMutationRevision
        )
        requiresFullReplacement = true
        replacementInFlight = true
        pendingReplacementMutationRevision = isWindowReplacement ? nil : sourceMutationRevision
        deferredReplacementMutationRevision = nil
        deferredOversizedReplacementCharacterCount = nil
        deferredDisplayedCharacterCount = nil
        deferredDisplayedMutationRevision = nil
        startWorkerIfNeeded()
    }

    /// One-shot emergency retry for a correction that was deferred because its
    /// full-prefix replacement exceeded the live budget at the time. Returns
    /// true only when the bounded replacement was queued; false leaves the
    /// authoritative completion parse in charge and the caller must not loop.
    private func retryDeferredOversizedReplacement(
        generation: UInt64,
        displayedCharacterCount: Int,
        sourceMutationRevision: UInt64,
        source: StreamingRevealModel
    ) -> Bool {
        guard !completionRequested,
              !replacementInFlight,
              displayedCharacterCount > 0,
              let displayedUTF16Count = source.displayedSourceUTF16Count(
                  upTo: displayedCharacterCount,
                  maximum: Self.maximumDisplayedReplacementUTF16
              ),
              displayedUTF16Count <= Self.maximumDisplayedReplacementUTF16,
              let replacement = source.displayedSourceDelta(
                  from: 0,
                  to: displayedCharacterCount
              ) else {
            return false
        }
        queueDisplayedDocumentReplacement(
            generation: generation,
            displayedCharacterCount: displayedCharacterCount,
            source: replacement,
            sourceMutationRevision: sourceMutationRevision,
            isWindowReplacement: false
        )
        PresentationDiagnostics.event(
            "markdown.displayedSourceReplacement.retried",
            value: displayedCharacterCount
        )
        return true
    }

    private func deferDisplayedCharacterCount(
        _ characterCount: Int,
        mutationRevision: UInt64
    ) {
        if let existingRevision = deferredDisplayedMutationRevision,
           existingRevision > mutationRevision {
            return
        }
        if deferredDisplayedMutationRevision != mutationRevision {
            // A newer source revision may legitimately shrink the source, so
            // its cursor replaces the old revision's count.
            deferredDisplayedMutationRevision = mutationRevision
            deferredDisplayedCharacterCount = characterCount
            return
        }
        // SwiftUI can deliver an older transaction for the same revision after
        // a newer cursor update. Keep that same-revision cursor monotonic; a
        // late lower value must never cause the replacement commit to drop a
        // suffix that was already released by the playout clock.
        if let deferredDisplayedCharacterCount {
            self.deferredDisplayedCharacterCount = max(
                deferredDisplayedCharacterCount,
                characterCount
            )
        } else {
            deferredDisplayedCharacterCount = characterCount
        }
    }

    private func startWorkerIfNeeded() {
        guard worker == nil, pendingRequest != nil else {
            return
        }
        let id = UUID()
        workerID = id
        worker = Task { @MainActor [weak self] in
            await self?.drainRequests(workerID: id)
        }
    }

    private func drainRequests(workerID: UUID) async {
        while !Task.isCancelled, let request = pendingRequest {
            pendingRequest = nil

            if request.commitsEntireDocument {
                await commitCompletedDocument(request)
                continue
            } else if request.replacesDisplayedDocument {
                await commitDisplayedReplacement(request)
                continue
            }
            await commitIncrementalFragment(request)
        }

        guard self.workerID == workerID else {
            return
        }
        worker = nil
        self.workerID = nil
        scheduleIncrementalParseIfNeeded(force: true)
        startWorkerIfNeeded()
    }

    private func commitDisplayedReplacement(_ request: Request) async {
        guard !Task.isCancelled,
              replacementInFlight,
              request.sourceMutationRevision == pendingReplacementMutationRevision,
              request.epoch == epoch,
              request.generation == currentGeneration,
              request.revision == latestRevision else {
            return
        }

        let parsedBlocks = await MarkdownParseCache.shared.parse(
            request.source,
            storesResult: false
        )
        let replacementBlocks = blocksOrPlainTextFallback(
            parsedBlocks,
            source: request.source
        )
        guard !Task.isCancelled,
              replacementInFlight,
              request.sourceMutationRevision == pendingReplacementMutationRevision,
              request.epoch == epoch,
              request.generation == currentGeneration,
              request.revision == latestRevision else {
            return
        }

        // Keep the old presentation mounted until this point. Publishing one
        // complete replacement value makes the AST swap atomic and avoids the
        // blank/intermediate height that caused black flashes during scrolling.
        var next = IncrementalMarkdownPresentation.empty
        if !replacementBlocks.isEmpty {
            next.replaceChunks([
                IncrementalMarkdownChunk(
                    id: 0,
                    blocks: replacementBlocks
                )
            ])
        }
        next.committedCharacterCount = request.characterCount
        replacementCommitRevision &+= 1
        next.replacementCommitRevision = replacementCommitRevision
        next.pendingText = ""
        publish(next)

        nextChunkID = replacementBlocks.isEmpty ? 0 : 1
        pendingSource = ""
        pendingSourceUTF16Count = 0
        pendingSourceCharacterCount = 0
        receivedSourceUTF16Count = request.source.utf16.count
        receivedCharacterCount = request.characterCount
        lastBoundaryScanTime = nil
        lastBoundaryScanUTF16Count = receivedSourceUTF16Count
        replacementInFlight = false
        pendingReplacementMutationRevision = nil
        generationReplacementPending = false
        let hasNewerDeferredMutation: Bool
        if let deferredRevision = deferredReplacementMutationRevision {
            if let requestRevision = request.sourceMutationRevision {
                hasNewerDeferredMutation = deferredRevision > requestRevision
            } else {
                hasNewerDeferredMutation = !request.isWindowReplacement
            }
        } else {
            hasNewerDeferredMutation = false
        }
        if !hasNewerDeferredMutation {
            requiresFullReplacement = false
            deferredReplacementMutationRevision = nil
            deferredOversizedReplacementCharacterCount = nil
        }
        if let mutationRevision = request.sourceMutationRevision {
            handledSourceMutationRevision = max(
                handledSourceMutationRevision,
                mutationRevision
            )
        }
        let canConsumeDeferredCursor: Bool
        if let deferredRevision = deferredDisplayedMutationRevision {
            canConsumeDeferredCursor = request.sourceMutationRevision.map {
                deferredRevision <= $0
            } ?? request.isWindowReplacement
        } else {
            canConsumeDeferredCursor = true
        }
        if canConsumeDeferredCursor {
            let deferredCountCanBeConsumed =
                deferredDisplayedCharacterCount.map {
                    $0 <= request.characterCount
                } ?? true
            if deferredCountCanBeConsumed {
                deferredDisplayedCharacterCount = nil
                self.deferredDisplayedMutationRevision = nil
            }
        }
        needsReconcileOnResume = hasNewerDeferredMutation
        PresentationDiagnostics.event(
            "markdown.displayedSourceReplacement.commit",
            value: request.source.utf16.count
        )
    }

    private func commitIncrementalFragment(_ request: Request) async {
        let baseCharacterCount = request.baseCharacterCount
        guard request.characterCount >= baseCharacterCount,
              presentation.committedCharacterCount == baseCharacterCount else {
            return
        }

        let blocks = await MarkdownParseCache.shared.parse(
            request.source,
            storesResult: false
        )
        let visibleBlocks = blocksOrPlainTextFallback(
            blocks,
            source: request.source
        )
        guard !Task.isCancelled,
              request.epoch == epoch,
              request.generation == currentGeneration,
              request.revision == latestRevision,
              pendingRequest?.commitsEntireDocument != true,
              presentation.committedCharacterCount == baseCharacterCount else {
            return
        }

        let consumedCharacterCount = request.characterCount - baseCharacterCount
        guard consumePendingPrefix(
            characterCount: consumedCharacterCount,
            utf16Count: request.source.utf16.count
        ) else {
            return
        }
        publishIncrementalCommit(
            blocks: visibleBlocks,
            characterCount: request.characterCount
        )
    }

    private func commitCompletedDocument(_ request: Request) async {
        // Completion is the single authoritative hand-off. Parse the full
        // source once (bounded parser logic handles pathological documents),
        // then replace the incremental chunks atomically.
        guard completionRequestIsCurrent(request) else {
            return
        }
        let cacheEpoch = CompletedMarkdownPresentationCache.epoch
        let identity = completionIdentity
        let sessionEpoch = identity.map { CompletedMarkdownPresentationCache.sessionEpoch($0.sessionID) }
        let archived = await Task.detached(priority: .userInitiated) {
            guard let identity,
                  let saved = PresentationArchiveStore.shared.read(CompletedMarkdownPresentationCache.Archive.self,
                    kind: "document", key: identity.archiveKey), saved.identity == identity, saved.source == request.source,
                  Set(saved.blocks.map(\.id)).count == saved.blocks.count else { return nil as CompletedMarkdownPresentationCache.Archive? }
            return saved
        }.value
        let parsedBlocks: [RichMarkdownBlock]
        if let archived { parsedBlocks = archived.blocks.map(\.block) }
        else { parsedBlocks = await MarkdownParseCache.shared.parse(request.source, storesResult: false) }
        let wholeDocumentBlocks = blocksOrPlainTextFallback(
            parsedBlocks,
            source: request.source
        )
        guard completionRequestIsCurrent(request) else {
            return
        }

        let latestCached = identity.flatMap { CompletedMarkdownPresentationCache.value(for: $0, source: request.source) }
        // 第 305 条：翻版本时屏幕上的是别的版本的块，身份先按这个版本存过的来（磁盘上的整篇结果、块高都按它记）。
        let switchesVersion = switchingVersion
        let ownBlocks = latestCached?.presentation.renderBlocks ?? archived?.blocks
        let oldRenderBlocks = presentation.renderBlocks.isEmpty || (switchesVersion && ownBlocks != nil)
            ? ownBlocks ?? [] : presentation.renderBlocks
        // Matching runs with the parser work off the UI executor. Equal blocks
        // retain their identity even if a reference definition changes a sibling.
        let reconciledBlocks = await Task.detached(priority: .userInitiated) {
            var available: [RichMarkdownBlock: [UUID]] = [:]
            for item in oldRenderBlocks.reversed() {
                available[item.block, default: []].append(item.id)
            }
            return wholeDocumentBlocks.map { block in
                StableMarkdownBlock(id: available[block]?.popLast() ?? UUID(), block: block)
            }
        }.value
        guard completionRequestIsCurrent(request) else { return }

        // 第 305 条：翻到的版本缓存里没有：换上之前先把块高从下往上量好，旧版本先留着。换上以后和刚进来一样
        // 只排眼前的块，其余放同高占位（高度是真量的，不估），不会一下子把整篇排一遍。
        if switchesVersion, let measure = measureBeforeVersionCommit {
            #if DEBUG
            Self.regressionVersionMeasures += 1
            #endif
            await measure(reconciledBlocks.reversed())
            guard completionRequestIsCurrent(request) else { return }
        }
        if switchesVersion {
            switchingVersion = false
            versionSwitchRevision &+= 1
        }

        var next = presentation
        next.versionSwitch = switchesVersion ? versionSwitchRevision : presentation.versionSwitch
        // 整篇结果和分页一起先换上：内容对上的块沿用了原来的身份，分页也沿用原来每一页的起点，只重排有变化的
        // 那几页；下面追加或清空出字时的段落都不再动分页，整篇只分这一遍。
        next.complete(with: reconciledBlocks, keepingStartsOf: presentation.pages)
        if let matchingPrefixCount = matchingIncrementalPrefix(
            in: presentation.chunks,
            wholeDocumentBlocks: wholeDocumentBlocks
        ) {
            let remainingBlocks = Array(
                wholeDocumentBlocks.dropFirst(matchingPrefixCount)
            )
            if !remainingBlocks.isEmpty {
                next.extend(with: IncrementalMarkdownChunk(
                    id: nextChunkID,
                    blocks: remainingBlocks
                ))
                nextChunkID &+= 1
            }
            // Keep existing chunk views mounted. The terminal AST contributes
            // only blocks that were not already on screen.
            next.completedBlocks = nil
        } else {
            next.replaceChunks([])
            next.completedBlocks = wholeDocumentBlocks
        }
        next.committedCharacterCount = request.characterCount
        next.pendingText = ""
        publish(next)
        pendingSource = ""
        pendingSourceUTF16Count = 0
        pendingSourceCharacterCount = 0
        receivedSourceUTF16Count = request.source.utf16.count
        receivedCharacterCount = request.characterCount
        completedSource = request.source
        restoredSource = nil
        if let completionIdentity, CompletedMarkdownPresentationCache.epoch == cacheEpoch,
           sessionEpoch == CompletedMarkdownPresentationCache.sessionEpoch(completionIdentity.sessionID) {
            CompletedMarkdownPresentationCache.insert(next, source: request.source, for: completionIdentity)
        }
        if let mutationRevision = request.sourceMutationRevision {
            handledSourceMutationRevision = max(
                handledSourceMutationRevision,
                mutationRevision
            )
        }
        pendingReplacementMutationRevision = nil
        deferredReplacementMutationRevision = nil
        deferredOversizedReplacementCharacterCount = nil
        deferredDisplayedCharacterCount = nil
        deferredDisplayedMutationRevision = nil
        replacementInFlight = false
        requiresFullReplacement = false
        generationReplacementPending = false
        needsReconcileOnResume = false
        completionRequested = true
    }

    /// Compare the already-mounted incremental AST with the authoritative
    /// completion result at chunk boundaries. Cross-boundary Markdown (for
    /// example reference links or loose lists) can disagree; in that case the
    /// caller replaces the tree atomically instead of splicing by character
    /// count alone.
    private func matchingIncrementalPrefix(
        in chunks: [IncrementalMarkdownChunk],
        wholeDocumentBlocks: [RichMarkdownBlock]
    ) -> Int? {
        guard presentation.committedCharacterCount
                <= Self.maximumCompletionPrefixComparisonCharacters else {
            return nil
        }

        var wholeIndex = 0
        var comparedBlocks = 0
        for chunk in chunks {
            for block in chunk.blocks {
                comparedBlocks += 1
                guard comparedBlocks
                        <= Self.maximumCompletionPrefixComparisonBlocks,
                      wholeIndex < wholeDocumentBlocks.count,
                      wholeDocumentBlocks[wholeIndex] == block else {
                    return nil
                }
                wholeIndex += 1
            }
        }
        return wholeIndex
    }

    private func completionRequestIsCurrent(_ request: Request) -> Bool {
        !Task.isCancelled
            && request.epoch == epoch
            && request.generation == currentGeneration
            && request.revision == latestRevision
    }

    private func publishIncrementalCommit(
        blocks: [RichMarkdownBlock],
        characterCount: Int
    ) {
        var next = presentation
        if !blocks.isEmpty {
            next.extend(with: IncrementalMarkdownChunk(
                id: nextChunkID,
                blocks: blocks
            ))
            nextChunkID &+= 1
        }
        next.committedCharacterCount = characterCount
        next.pendingText = pendingPreview
        publish(next)
    }

    private func consumePendingPrefix(
        characterCount: Int,
        utf16Count: Int
    ) -> Bool {
        guard characterCount >= 0,
              characterCount <= pendingSourceCharacterCount else {
            return false
        }
        guard characterCount > 0 else {
            return true
        }
        let endIndex = pendingSource.index(
            pendingSource.startIndex,
            offsetBy: characterCount
        )
        pendingSource = String(pendingSource[endIndex...])
        pendingSourceUTF16Count = max(
            0,
            pendingSourceUTF16Count - utf16Count
        )
        pendingSourceCharacterCount -= characterCount
        return true
    }

    /// Convert the oldest part of an unclosed tail to a bounded fallback leaf.
    /// This is a pressure valve, not a data truncation: the full source remains
    /// in `StreamingRevealModel` and the completion parse replaces this
    /// temporary leaf with authoritative Markdown when possible.
    private func enforcePendingSourceBudget() {
        guard !completionRequested,
              pendingSourceUTF16Count
                > Self.maximumPendingSourceUTF16 else {
            return
        }

        // Trim enough in one pass to leave the retained tail under the hard
        // limit. The previous one-shot 32K trim could leave a multi-megabyte
        // first packet oversized for many turns and repeatedly copy its
        // suffix. Build bounded fallback leaves while walking the prefix so
        // no giant temporary String is needed.
        let trimBudget = max(
            1,
            pendingSourceUTF16Count
                - Self.retainedPendingSourceUTF16
        )

        var cursor = pendingSource.startIndex
        var chunkStart = cursor
        var consumedCharacterCount = 0
        var consumedUTF16Count = 0
        var chunkUTF16Count = 0
        var fallbackBlocks: [RichMarkdownBlock] = []

        while cursor < pendingSource.endIndex {
            let next = pendingSource.index(after: cursor)
            let clusterUTF16Count = pendingSource[cursor..<next].utf16.count
            // Keep a pathological single grapheme intact, but otherwise stop
            // at the exact UTF-16 trim budget.
            if consumedUTF16Count > 0,
               consumedUTF16Count + clusterUTF16Count > trimBudget {
                break
            }
            cursor = next
            consumedCharacterCount += 1
            consumedUTF16Count += clusterUTF16Count
            chunkUTF16Count += clusterUTF16Count

            if chunkUTF16Count >= Self.fallbackChunkUTF16
                || consumedUTF16Count >= trimBudget {
                let chunkText = detachedString(
                    String(pendingSource[chunkStart..<cursor])
                )
                if !chunkText.isEmpty {
                    fallbackBlocks.append(.plainText(chunkText))
                }
                chunkStart = cursor
                chunkUTF16Count = 0
            }
        }

        if chunkStart < cursor {
            let chunkText = detachedString(
                String(pendingSource[chunkStart..<cursor])
            )
            if !chunkText.isEmpty {
                fallbackBlocks.append(.plainText(chunkText))
            }
        }

        guard consumedCharacterCount > 0,
              consumedUTF16Count > 0,
              consumedCharacterCount <= pendingSourceCharacterCount,
              !fallbackBlocks.isEmpty else {
            return
        }

        // Any queued parse request was based on a cursor before this fallback
        // chunk. Invalidate it; the worker's post-parse guard will discard a
        // result that is already inside the detached Markdown parser.
        latestRevision &+= 1
        pendingRequest = nil

        pendingSource = String(pendingSource[cursor...])
        pendingSourceCharacterCount -= consumedCharacterCount
        pendingSourceUTF16Count = max(
            0,
            pendingSourceUTF16Count - consumedUTF16Count
        )

        var next = presentation
        for blocks in fallbackBlocks {
            next.extend(with: IncrementalMarkdownChunk(
                id: nextChunkID,
                blocks: [blocks]
            ))
            nextChunkID &+= 1
        }
        next.committedCharacterCount += consumedCharacterCount
        next.pendingText = pendingPreview
        publish(next)
        lastBoundaryScanUTF16Count = receivedSourceUTF16Count
        lastBoundaryScanTime = CACurrentMediaTime()
        PresentationDiagnostics.event(
            "markdown.pendingTail.fallback",
            value: consumedUTF16Count
        )
    }

    private var pendingPreview: String {
        // The parser's pressure valve converts older closed portions into
        // stable plain-text chunks. The active tail therefore stays bounded
        // without clipping the visible message to a fake viewport.
        return detachedString(pendingSource)
    }

    private func publishPendingPreview() {
        guard presentation.completedBlocks == nil else {
            return
        }
        var next = presentation
        next.pendingText = pendingPreview
        publish(next, stableContentChanged: false)
    }

    private func scheduleIncrementalParseIfNeeded(force: Bool = false) {
        guard !completionRequested,
              !pendingSource.isEmpty,
              pendingRequest == nil,
              worker == nil else {
            return
        }

        let now = CACurrentMediaTime()
        let interval = refreshInterval(
            forPendingUTF16Count: pendingSourceUTF16Count
        )
        if !force,
           let lastBoundaryScanTime,
           now - lastBoundaryScanTime < interval {
            if boundaryScanTask == nil {
                let delay = interval - (now - lastBoundaryScanTime)
                let scheduledEpoch = epoch
                boundaryScanTask = Task { @MainActor [weak self] in
                    do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
                    catch { return }
                    guard let self, !Task.isCancelled else { return }
                    self.boundaryScanTask = nil
                    guard self.epoch == scheduledEpoch else { return }
                    self.scheduleIncrementalParseIfNeeded(force: true)
                }
            }
            return
        }

        boundaryScanTask?.cancel()
        boundaryScanTask = nil

        // The thresholds below are UTF-16 based. Compare them with the
        // matching UTF-16 cursor so emoji and combining-heavy text do not
        // accidentally defer scans forever.
        let growth = max(
            0,
            receivedSourceUTF16Count - lastBoundaryScanUTF16Count
        )
        let minimumGrowth = minimumBoundaryScanGrowth(
            forPendingUTF16Count: pendingSourceUTF16Count
        )
        if !force, growth < minimumGrowth {
            return
        }

        lastBoundaryScanTime = now
        lastBoundaryScanUTF16Count = receivedSourceUTF16Count
        // A pending tail may contain many complete paragraphs at once. Parse
        // only a bounded prefix per worker turn; otherwise the first burst
        // can still hand cmark a hundreds-of-KB fragment even though the raw
        // tail budget is enforced separately.
        let boundedPrefix = pendingSource.prefix(
            upToUTF16Count: Self.maximumIncrementalFragmentUTF16
        )
        let boundedText = String(boundedPrefix)
        let safeEnd = StreamingMarkdownBoundary.safePrefixEnd(
            in: boundedText
        )
        guard safeEnd > 0,
              let endIndex = pendingSource.index(
                pendingSource.startIndex,
                offsetBy: safeEnd,
                limitedBy: pendingSource.endIndex
              ) else {
            return
        }
        // Detach the worker input from the mutable pending buffer. Without a
        // real copy, the next append would trigger copy-on-write for the whole
        // fragment while the detached parser is still holding it.
        let fragment = detachedString(String(pendingSource[..<endIndex]))
        let baseCharacterCount = presentation.committedCharacterCount
        latestRevision &+= 1
        pendingRequest = Request(
            revision: latestRevision,
            epoch: epoch,
            generation: currentGeneration ?? 0,
            source: fragment,
            baseCharacterCount: baseCharacterCount,
            characterCount: baseCharacterCount + safeEnd,
            commitsEntireDocument: false,
            replacesDisplayedDocument: false,
            isWindowReplacement: false,
            sourceMutationRevision: nil
        )
        startWorkerIfNeeded()
    }

    private func refreshInterval(
        forPendingUTF16Count utf16Count: Int
    ) -> TimeInterval {
        switch utf16Count {
        case 0..<512:
            return 0.035
        case 512..<2_048:
            return 0.055
        case 2_048..<8_192:
            return 0.11
        case 8_192..<24_000:
            return 0.25
        case 24_000..<80_000:
            return 0.45
        default:
            return 0.65
        }
    }

    private func minimumBoundaryScanGrowth(
        forPendingUTF16Count utf16Count: Int
    ) -> Int {
        switch utf16Count {
        case 0..<24_000:
            return 0
        case 24_000..<80_000:
            return 4_096
        case 80_000..<160_000:
            return 8_192
        default:
            return 16_384
        }
    }

    private func publish(_ next: IncrementalMarkdownPresentation, stableContentChanged: Bool = true) {
        var next = next
        if stableContentChanged {
            renderRevision &+= 1
            next.renderRevision = renderRevision
            next.renderBlockIDs = next.renderBlocks.map(\.id)
        } else {
            next.renderRevision = presentation.renderRevision
        }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            setPresentation(next)
        }
    }

    private func detachedString(_ text: String) -> String {
        guard !text.isEmpty else {
            return ""
        }
        var copy = String()
        copy.reserveCapacity(text.utf8.count)
        copy.append(contentsOf: text)
        return copy
    }
}

private struct MarkdownMessageText: View {
    let text: String
    let sessionID: UUID
    var cachesParseResult = true
    var minimumParseInterval: TimeInterval = 0
    var maximumParseUTF16: Int? = nil
    var usesStreamingPreview = false

    @StateObject private var parseModel = MarkdownParseModel()

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 9) {
            // While the active stream is still being parsed, mounting the
            // previous AST and a raw suffix creates two layout owners for the
            // same paragraph. Keep one bounded TextKit owner until an AST for
            // the complete pending source is ready; closed chunks above remain
            // fully rich throughout.
            if usesStreamingPreview,
               let renderedSnapshot = parseModel.renderedSnapshot,
               renderedSnapshot.source != text,
               !text.isEmpty {
                PendingMarkdownText(
                    text: text,
                    usesStreamingThreshold: true
                )
            } else if let renderedSnapshot = parseModel.renderedSnapshot,
                      renderedSnapshot.utf16Count <= text.utf16.count,
                      text.hasPrefix(renderedSnapshot.source) {
                if !renderedSnapshot.blocks.isEmpty {
                    ForEach(
                        Array(renderedSnapshot.blocks.enumerated()),
                        id: \.offset
                    ) { _, block in
                        MarkdownBlockView(block: block, sessionID: sessionID)
                    }
                }

                // Parsing is asynchronous and latest-wins. Keep the source
                // that arrived after the last completed AST visible while a
                // newer AST is being prepared. Previously this suffix was
                // silently dropped, which made a long streaming paragraph
                // appear frozen until completion (or forever after the 8K
                // safety limit was reached).
                if renderedSnapshot.source.count < text.count {
                    PendingMarkdownText(
                        text: String(text.dropFirst(renderedSnapshot.source.count)),
                        usesStreamingThreshold: usesStreamingPreview
                    )
                }
            } else if !text.isEmpty {
                PendingMarkdownText(
                    text: text,
                    usesStreamingThreshold: usesStreamingPreview
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear {
            submitParseRequest()
        }
        .onChange(of: text) { _, _ in
            submitParseRequest()
        }
        .onChange(of: cachesParseResult) { _, _ in
            submitParseRequest()
        }
        .onDisappear {
            parseModel.stop()
        }
    }

    private func submitParseRequest() {
        if let maximumParseUTF16,
           text.utf16.count > maximumParseUTF16 {
            // Keep the last complete AST mounted for a pathological active
            // tail. Completion will submit the authoritative whole document
            // through IncrementalMarkdownParseModel instead.
            return
        }
        parseModel.submit(
            source: text,
            storesResult: cachesParseResult,
            minimumInterval: minimumParseInterval
        )
    }
}

private struct RenderedMarkdownSnapshot: Equatable {
    let source: String
    let utf16Count: Int
    let blocks: [RichMarkdownBlock]
}

/// Serializes revisions for one mounted Markdown surface. A parser that is
/// already inside swift-markdown cannot be interrupted reliably, so replacing
/// `.task(id: text)` with this latest-wins queue is important: while revision
/// 30K is being parsed, revisions 40K and 50K collapse into only 50K instead of
/// leaving three detached jobs competing for CPU and memory.
@MainActor
private final class MarkdownParseModel: ObservableObject {
    @Published private(set) var renderedSnapshot: RenderedMarkdownSnapshot?

    private struct Request {
        let revision: UInt64
        let source: String
        let storesResult: Bool
        let minimumInterval: TimeInterval
    }

    private var latestRevision: UInt64 = 0
    private var pendingRequest: Request?
    private var worker: Task<Void, Never>?
    private var workerID: UUID?
    private var scheduledStartTask: Task<Void, Never>?
    private var lastParseStartTime: CFTimeInterval?
    private var renderedSnapshotWasStored = false

    func submit(
        source: String,
        storesResult: Bool,
        minimumInterval: TimeInterval = 0
    ) {
        PresentationDiagnostics.event(
            "markdown.request",
            value: source.utf16.count
        )
        if let renderedSnapshot,
           renderedSnapshot.source == source,
           !storesResult || renderedSnapshotWasStored {
            return
        }
        if let pendingRequest,
           pendingRequest.source == source,
           !storesResult || pendingRequest.storesResult {
            return
        }

        latestRevision &+= 1
        pendingRequest = Request(
            revision: latestRevision,
            source: source,
            storesResult: storesResult,
            minimumInterval: max(0, minimumInterval)
        )
        startWorkerIfNeeded()
    }

    func stop() {
        // Cancellation does not interrupt a detached Markdown parse that is
        // already inside cmark. Advance the revision first so a late result
        // cannot become the snapshot of a newly mounted surface.
        latestRevision &+= 1
        worker?.cancel()
        worker = nil
        workerID = nil
        scheduledStartTask?.cancel()
        scheduledStartTask = nil
        pendingRequest = nil
    }

    private func startWorkerIfNeeded() {
        guard worker == nil,
              scheduledStartTask == nil,
              let request = pendingRequest else {
            return
        }

        let delay: TimeInterval
        if let lastParseStartTime {
            delay = max(
                0,
                lastParseStartTime + request.minimumInterval
                    - CACurrentMediaTime()
            )
        } else {
            delay = 0
        }

        if delay > 0 {
            PresentationDiagnostics.event("markdown.parse.throttled")
            scheduledStartTask = Task { @MainActor [weak self] in
                do {
                    try await Task.sleep(
                        nanoseconds: UInt64(delay * 1_000_000_000)
                    )
                } catch {
                    return
                }
                guard !Task.isCancelled else {
                    return
                }
                self?.scheduledStartTask = nil
                self?.startWorkerIfNeeded()
            }
            return
        }

        let id = UUID()
        workerID = id
        worker = Task { @MainActor [weak self] in
            await self?.drainRequests(workerID: id)
        }
    }

    private func drainRequests(workerID: UUID) async {
        while !Task.isCancelled, let request = pendingRequest {
            pendingRequest = nil

            if let lastParseStartTime {
                let delay = max(
                    0,
                    lastParseStartTime + request.minimumInterval
                        - CACurrentMediaTime()
                )
                if delay > 0 {
                    do {
                        try await Task.sleep(
                            nanoseconds: UInt64(delay * 1_000_000_000)
                        )
                    } catch {
                        break
                    }
                }
            }
            // A newer source can arrive while the throttle sleep is in
            // progress. Do not spend a full parse on the obsolete request;
            // the next loop iteration consumes the latest one instead.
            guard !Task.isCancelled,
                  request.revision == latestRevision else {
                continue
            }
            guard !Task.isCancelled else {
                break
            }
            lastParseStartTime = CACurrentMediaTime()

            let parsedBlocks = await MarkdownParseCache.shared.parse(
                request.source,
                storesResult: request.storesResult
            )
            let blocks = blocksOrPlainTextFallback(
                parsedBlocks,
                source: request.source
            )
            guard !Task.isCancelled else {
                break
            }

            // An older completed prefix is still useful while the newest
            // append-only revision is parsing. For a retry/replacement, never
            // publish an unrelated old tree even momentarily.
            let newestSource = pendingRequest?.source
            if newestSource == nil
                || newestSource?.hasPrefix(request.source) == true {
                publish(
                    source: request.source,
                    blocks: blocks,
                    wasStored: request.storesResult
                )
            }
        }

        guard self.workerID == workerID else {
            return
        }
        worker = nil
        self.workerID = nil
        startWorkerIfNeeded()
    }

    private func publish(
        source: String,
        blocks: [RichMarkdownBlock],
        wasStored: Bool
    ) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            renderedSnapshot = RenderedMarkdownSnapshot(
                source: source,
                utf16Count: source.utf16.count,
                blocks: blocks
            )
            renderedSnapshotWasStored = wasStored
        }
    }
}

/// 流式尾部：按 `StreamingMarkdownTail.segments` 切开，纯文本段照旧走 `PendingMarkdownText`，
/// 代码段交给 `StreamingMarkdownCodeBlock`（与封存后同一个代码框）。段间距 9pt 与封存块之间一致。
private struct StreamingMarkdownTailView: View {
    let text: String
    let sessionID: UUID

    // 有没有代码段都走同一个 ForEach：代码框出现时，前面那段纯文本保持原来的视图身份，
    // 不会被重建、把已经显示的字再淡入一遍。
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(Array(StreamingMarkdownTail.resumedSegments(text).enumerated()), id: \.offset) { _, segment in
                switch segment {
                case let .plain(value):
                    PendingMarkdownText(text: value, usesStreamingThreshold: true)
                case let .code(language, code, closed):
                    StreamingMarkdownCodeBlock(language: language, code: code, closed: closed)
                case let .list(source):
                    StreamingRichTailBlock(blocks: StreamingTailParse.list(source), sessionID: sessionID)
                case let .table(source):
                    StreamingRichTailBlock(blocks: StreamingTailParse.table(source), sessionID: sessionID)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 尾巴里正在写的列表、表格（第 50 条，2026-10-18）：和封存后是同一个 `MarkdownBlockView`，写完那一下不换样子。
/// 10-19 试过放进独立显示宿主（同 `SealedMarkdownPageHost`），表格写的过程同一份编译对比分不出差别，撤了。
private struct StreamingRichTailBlock: View {
    let blocks: [RichMarkdownBlock]
    let sessionID: UUID

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(blocks.indices, id: \.self) { index in
                MarkdownBlockView(block: blocks[index], sessionID: sessionID)
                    .environment(\.markdownTopLevelBlock, true)
            }
        }
        // 正在写的列表一直用普通竖排：超过 64 项换懒加载竖排（`BoundedMarkdownStack`）时前面的项全部拆掉重建，
        // 写到第 65 项那一下停 100～180ms（10-19 iOS 27 模拟器，每次都在同一位置）。写完封存时照原规则。
        .environment(\.markdownEagerStacks, true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 尾巴里正在写的列表、表格怎么解析（第 50 条，2026-10-18，用户："有些可以不动的就不动了"）：
/// - 列表一项一项单独解析，表格一行一行单独解析（带着表头和分隔行），结果按原文记住。写完的项、写完的行
///   以后不再解析，每次只解析正在写的那一项；表格只在一行写完时多解析这一行。
/// - 单独解析对不上（不是正好一个列表一项、一张表一行）就整段解析，照旧能显示。
@MainActor
enum StreamingTailParse {
    private static var items: [String: RichMarkdownListItem] = [:]
    private static var listStarts: [String: Int] = [:]
    private static var heads: [String: RichMarkdownTable] = [:]
    private static var rows: [String: [[RichMarkdownInline]]] = [:]
    /// 上一次的结果（第 50 条，10-19）。原文没变（表格只在半行里出字，半行不显示）就原样返回同一份结果，
    /// SwiftUI 看到的是同一个数组，整张表只在一行写完时才重算；列表写完的项按位置沿用上一次的（按字节比，
    /// 不走字符串哈希）。iOS 27 模拟器上和不留时分不出明显差别（起伏比差别大），留着是因为它少做事。
    private static var lastList: (source: String, pieces: [String], items: [RichMarkdownListItem], starts: [Int?],
                                  blocks: [RichMarkdownBlock])?
    private static var lastTable: (source: String, blocks: [RichMarkdownBlock])?
    #if DEBUG
    /// 压测探针看：真解析了几次、一共多少毫秒（记住的不算）。
    static var regressionParses = 0, regressionParseMS = 0.0
    #endif

    private static func parse(_ source: String) -> [RichMarkdownBlock] {
        #if DEBUG
        let started = CACurrentMediaTime()
        defer { regressionParses += 1; regressionParseMS += (CACurrentMediaTime() - started) * 1000 }
        #endif
        return RichMarkdownParser.parseSafely(source)
    }

    /// 按字节比（不走 Unicode 规范等价的慢比较）；字节不同就当变了。
    private static func sameBytes(_ lhs: String, _ rhs: String) -> Bool {
        lhs.utf8.withContiguousStorageIfAvailable { left in
            rhs.utf8.withContiguousStorageIfAvailable { right in
                left.count == right.count && (left.count == 0 || memcmp(left.baseAddress!, right.baseAddress!, left.count) == 0)
            }
        }.flatMap { $0 } ?? lhs.utf8.elementsEqual(rhs.utf8)
    }

    private static func trimmed(_ value: String) -> String {
        var value = value
        while let last = value.last, last.isNewline || last == " " || last == "\t" { value.removeLast() }
        return value
    }

    static func list(_ source: String) -> [RichMarkdownBlock] {
        if let last = lastList, sameBytes(last.source, source) { return last.blocks }
        if items.count > 4_096 { items.removeAll(); listStarts.removeAll() }
        var pieces: [String] = []
        for line in source.split(separator: "\n", omittingEmptySubsequences: false) {
            let topLevel = line.first != " " && line.first != "\t" && StreamingMarkdownTail.listMarker(line) != nil
            if topLevel || pieces.isEmpty { pieces.append(String(line)) } else { pieces[pieces.count - 1] += "\n" + line }
        }
        var parsed: [RichMarkdownListItem] = []
        var trimmedPieces: [String] = [], starts: [Int?] = []
        var ordered: Int?
        func whole() -> [RichMarkdownBlock] {
            #if DEBUG
            RichBlockCounters.tailWholeParses += 1
            #endif
            let blocks = parse(source)
            lastList = (source, [], [], [], blocks)
            return blocks
        }
        for (index, raw) in pieces.enumerated() {
            let piece = trimmed(raw)
            let item: RichMarkdownListItem
            let start: Int?
            if let last = lastList, index < last.pieces.count, sameBytes(last.pieces[index], piece) {
                item = last.items[index]
                start = last.starts[index]
            } else if let known = items[piece] {
                item = known
                start = listStarts[piece]
            } else {
                // 单独解析出来必须正好是一个只有一项的列表（"- a\n---" 会多出一条分隔线，交给整段解析）。
                let blocks = parse(piece)
                switch blocks.count == 1 ? blocks.first : nil {
                case let .unorderedList(found)? where found.count == 1: (item, start) = (found[0], nil)
                case let .orderedList(first, found)? where found.count == 1: (item, start) = (found[0], first)
                default: return whole()
                }
                items[piece] = item
                listStarts[piece] = start
            }
            // 有序、无序看第一项；后面的项和第一项不是一种就整段解析。
            if index == 0 { ordered = start } else if (start == nil) != (ordered == nil) { return whole() }
            parsed.append(item)
            trimmedPieces.append(piece)
            starts.append(start)
        }
        guard !parsed.isEmpty else { return whole() }
        let blocks: [RichMarkdownBlock] = [ordered.map { .orderedList(start: $0, items: parsed) } ?? .unorderedList(parsed)]
        lastList = (source, trimmedPieces, parsed, starts, blocks)
        return blocks
    }

    static func table(_ source: String) -> [RichMarkdownBlock] {
        if let last = lastTable, sameBytes(last.source, source) { return last.blocks }
        let blocks = tableBlocks(source)
        lastTable = (source, blocks)
        return blocks
    }

    private static func tableBlocks(_ source: String) -> [RichMarkdownBlock] {
        if rows.count > 8_192 { rows.removeAll(); heads.removeAll() }
        let lines = source.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard lines.count >= 2 else { return parse(source) }
        let head = lines[0] + "\n" + lines[1]
        let table: RichMarkdownTable
        if let known = heads[head] {
            table = known
        } else if case let .table(found)? = parse(head + "\n").first {
            heads[head] = found
            table = found
        } else {
            return parse(source)
        }
        var parsedRows: [[[RichMarkdownInline]]] = []
        for line in lines.dropFirst(2) where !line.trimmingCharacters(in: .whitespaces).isEmpty {
            let key = head + "\n" + line
            if let row = rows[key] { parsedRows.append(row); continue }
            guard case let .table(found)? = parse(key + "\n").first, found.rows.count == 1 else { return parse(source) }
            rows[key] = found.rows[0]
            parsedRows.append(found.rows[0])
        }
        return [.table(RichMarkdownTable(alignments: table.alignments, headers: table.headers, rows: parsedRows))]
    }
}

/// Before the first rich AST exists, ordinary short text can appear directly;
/// a very large first packet shows a lightweight progress row instead of
/// constructing one enormous SwiftUI `Text` on the main thread. Once a rich
/// snapshot is mounted, `MarkdownMessageText` keeps that complete snapshot
/// visible until its next complete AST arrives—it never appends a simplified
/// raw suffix as a second layout owner.
private struct PendingMarkdownText: View {
    let text: String
    var usesStreamingThreshold = false

    @Environment(\.markdownInheritedForegroundColor) private var inheritedColor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 按行封存（2026-10-03）：写满的行挪进静态文字框，正在写的框只留最后两三行。
    @StateObject private var chunker = PendingLineChunker()
    @State private var chunkRevision: UInt64 = 0
    @State private var width: CGFloat = 0

    var body: some View {
        let _ = PresentationDiagnostics.event(
            "PendingMarkdownText.body",
            value: text.utf16.count
        )
        if !usesStreamingThreshold, text.utf16.count <= RichTextRenderBudget.maxPendingPlainUTF16 {
            Text(verbatim: text)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            let _ = chunkRevision
            let font = UIFont.preferredFont(forTextStyle: .body)
            let color = UIColor(inheritedColor)
            let split = chunker.split(text, width: width, font: font)
            // Keep the same text surface while the unfinished block grows.
            VStack(alignment: .leading, spacing: 0) {
                ForEach(split.frozen.indices, id: \.self) { index in
                    LargePlainTextKitView(
                        text: split.frozen[index].display,
                        font: font,
                        color: color,
                        maximumHeight: .greatestFiniteMagnitude,
                        isScrollEnabled: false,
                        showsVerticalScrollIndicator: false,
                        fixedHeight: split.frozen[index].height
                    )
                }
                LargePlainTextKitView(
                    text: split.live,
                    font: font,
                    color: color,
                    maximumHeight: .greatestFiniteMagnitude,
                    isScrollEnabled: false,
                    showsVerticalScrollIndicator: false,
                    animatesAppendedText: usesStreamingThreshold && !reduceMotion,
                    sourceOffsetUTF8: split.liveOffsetUTF8
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .onAppear { refreeze(text) }
            .onChange(of: text) { _, value in refreeze(value) }
            .onChange(of: width) { _, _ in refreeze(text) }
        }
    }

    private func refreeze(_ value: String) {
        guard usesStreamingThreshold else { return }
        if chunker.update(value, width: width, font: .preferredFont(forTextStyle: .body)) { chunkRevision &+= 1 }
    }
}

/// 正文尾巴的按行封存（2026-10-03）。可见文字框每次内容一变就整框重画，耗时与框里字数成正比
///（模拟器：1000 UTF-16 的表情段每追加一次上屏 12.5ms，60 UTF-16 时 2.2ms；手机约慢 3 倍，正是
/// "输出一串表情时最卡"，见 tests/results/20261003-rich-stress-probe）。
///
/// 正在写的那段一旦排到 `freezeAtLines` 行，就把除最后 `keepLiveLines` 行以外的行挪进一个新的静态框；
/// 正在写的框里只剩最后两三行，之后每次出字只重画这一小块。留两行：中文标点避头、末行防孤字会改动
/// 上一行的断点，最后两行还在一起排。按字符换行时一行在哪里断只取决于这一行自己，所以静态框里的行与
/// 原来完全一样。每切一刀都核对：静态框单独排出的行数和高度、剩下部分单独排出的各行起点，都必须与
/// 整段排版一致，对不上就不切。静态框的高度在切的时候量准后固定下来，不再测量。
/// 宽度或字号一变、或原文不再以已切部分开头（整段换掉），全部合回一个框，之后再重新切。
///
/// 中文带标点时，TextKit 在一整段里会因为后来的字回头改前面的断行（回归实测），所以切好以后总行数
/// 偶尔会比"一整段"多或少一行；各框自己的高度始终准确，已经写好的行也不再跳动。
@MainActor
private final class PendingLineChunker: ObservableObject {
    struct Chunk {
        /// 原文里的这一截（含末尾换行），用于前缀核对与偏移。
        let source: String
        /// 显示的文字：末尾的一个换行去掉——下一个框本来就从新的一行开始。
        let display: String
        let height: CGFloat
    }

    struct Split {
        let frozen: [Chunk]
        let live: String
        let liveOffsetUTF8: Int
    }

    static let freezeAtLines = 5
    static let keepLiveLines = 2
    /// 正在写的框每长这么多个 UTF-16 才重新数一次行，免得每口都排版一遍。
    static let checkStepUTF16 = 48
    /// 不到这么多 UTF-16 不可能排满 `freezeAtLines` 行（一行最少也有十几个全角字），先不数。
    static let minimumCheckUTF16 = 80

    #if DEBUG
    /// 回归和压测探针看（第 50 条，10-17）：试着切了几次、排满 5 行拿去核对几次、切成了几次、整段对不上重来几次。
    static var regressionAttempts = 0, regressionChecked = 0, regressionFrozen = 0, regressionResets = 0
    /// 核对没过的是哪一项：静态框行数、静态框高度、剩下部分的各行起点。
    static var regressionFailLines = 0, regressionFailHeight = 0, regressionFailRest = 0
    /// 高度对不上时的前几个样本：静态框单独排的高度、整段里切口那一行的上边、切在第几行/共几行。
    static var regressionHeightSamples: [String] = []
    #endif

    private(set) var frozen: [Chunk] = []
    private var frozenText = ""
    private var frozenUTF8 = 0
    private var frozenWidth: CGFloat = 0
    private var frozenFontSize: CGFloat = 0
    private var checkedLiveUTF16 = 0

    private lazy var layoutView: UITextView = {
        let view = UITextView(frame: .zero, textContainer: nil)
        view.isEditable = false
        view.isSelectable = false
        view.isScrollEnabled = false
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.textContainer.lineBreakMode = .byCharWrapping
        view.textContainer.widthTracksTextView = false
        view.textContainer.heightTracksTextView = false
        return view
    }()

    private func matches(_ text: String, width: CGFloat, font: UIFont) -> Bool {
        !frozen.isEmpty && abs(width - frozenWidth) < 0.5 && font.pointSize == frozenFontSize
            && text.utf8.count >= frozenUTF8 && text.utf8.starts(with: frozenText.utf8)
    }

    /// 只读：已切部分对这段文字和宽度仍成立就按切法显示，否则整段一个框。
    func split(_ text: String, width: CGFloat, font: UIFont) -> Split {
        guard matches(text, width: width, font: font) else { return Split(frozen: [], live: text, liveOffsetUTF8: 0) }
        return Split(frozen: frozen, live: String(decoding: text.utf8.dropFirst(frozenUTF8), as: UTF8.self),
                     liveOffsetUTF8: frozenUTF8)
    }

    /// 文字或宽度变了以后调用。返回 true 表示切法变了，需要重新显示。
    func update(_ text: String, width: CGFloat, font: UIFont) -> Bool {
        var changed = false
        if !frozen.isEmpty, !matches(text, width: width, font: font) {
            reset()
            changed = true
            #if DEBUG
            Self.regressionResets += 1
            #endif
        }
        guard width > 0 else { return changed }
        let live = String(decoding: text.utf8.dropFirst(frozenUTF8), as: UTF8.self)
        let liveUTF16 = live.utf16.count
        if liveUTF16 < checkedLiveUTF16 { checkedLiveUTF16 = 0 }
        guard liveUTF16 >= Self.minimumCheckUTF16,
              liveUTF16 >= checkedLiveUTF16 + Self.checkStepUTF16 else { return changed }
        checkedLiveUTF16 = liveUTF16
        #if DEBUG
        Self.regressionAttempts += 1
        #endif
        guard let cut = cutPoint(live, width: width, font: font) else { return changed }
        #if DEBUG
        Self.regressionFrozen += 1
        #endif
        if frozen.isEmpty {
            frozenWidth = width
            frozenFontSize = font.pointSize
        }
        frozen.append(cut.chunk)
        frozenText += cut.chunk.source
        frozenUTF8 += cut.chunk.source.utf8.count
        checkedLiveUTF16 = liveUTF16 - cut.chunk.source.utf16.count
        return true
    }

    func reset() {
        frozen = []
        frozenText = ""
        frozenUTF8 = 0
        frozenWidth = 0
        frozenFontSize = 0
        checkedLiveUTF16 = 0
    }

    private struct Line { let start: Int; let top: CGFloat }

    /// 每一行的起点和上边，加上每一段（排版片段）的起点和上边（在段落开头切时用段的上边核对）。
    private func lines(of text: String, width: CGFloat, font: UIFont)
        -> (lines: [Line], height: CGFloat, paragraphs: [Int: CGFloat])? {
        let view = layoutView
        view.textContainer.size = CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        view.attributedText = NSAttributedString(string: text, attributes: [.font: font])
        guard let layout = view.textLayoutManager, let content = layout.textContentManager else { return nil }
        var result: [Line] = []
        var bottom: CGFloat = 0
        var paragraphs: [Int: CGFloat] = [:]
        // 先整段排完再读位置：边排边读时，后面各段的位置是按前面各段的"估计高度"摆的，一段折成两行就整体偏上
        //（第 50 条 10-17：列表一项两行，读到的位置往回跳，核对全不过）。
        layout.ensureLayout(for: layout.documentRange)
        layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: [.ensuresLayout]) { fragment in
            let paragraphStart = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
            paragraphs[paragraphStart] = fragment.layoutFragmentFrame.minY
            for line in fragment.textLineFragments where line.characterRange.length > 0 {
                result.append(Line(start: paragraphStart + line.characterRange.location,
                                   top: fragment.layoutFragmentFrame.minY + line.typographicBounds.minY))
            }
            bottom = max(bottom, fragment.layoutFragmentFrame.maxY)
            return true
        }
        return (result, bottom, paragraphs)
    }

    private func cutPoint(_ live: String, width: CGFloat, font: UIFont) -> (chunk: Chunk, offset: Int)? {
        guard let whole = lines(of: live, width: width, font: font),
              whole.lines.count >= Self.freezeAtLines else { return nil }
        var cutLine = whole.lines.count - Self.keepLiveLines
        // 第 50 条（2026-10-17）：能在一段的开头切就在段落开头切（往前找最近的一段开头）。每段单独排版，切开前后各行
        // 一样；在一段中间切，系统为了避头、末行防孤字会改上一行断点，下面的核对常对不上——列表一项一段、两三行，
        // 原来按"倒数第 2 行"切几乎全在一项中间，一次都没切成（iOS 26.2、iOS 27 模拟器都是），整个列表一直在一个框里。
        let units = Array(live.utf16)
        if let paragraph = (1...cutLine).reversed().first(where: { line in
            let start = whole.lines[line].start
            return start > 0 && start <= units.count && units[start - 1] == 0x0A
        }) {
            cutLine = paragraph
        }
        let cut = whole.lines[cutLine].start
        // 切在段落开头时按那一段的上边核对（见 `lines`）。
        let height = whole.paragraphs[cut] ?? whole.lines[cutLine].top
        #if DEBUG
        Self.regressionChecked += 1
        #endif
        let utf16 = live.utf16
        guard cut > 0, cut < utf16.count, height > 0,
              let index = utf16.index(utf16.startIndex, offsetBy: cut, limitedBy: utf16.endIndex),
              index.samePosition(in: live.unicodeScalars) != nil else { return nil }
        let source = String(live[..<index])
        // 下标不在字素边界上时 Swift 会向前取整；对不上就不切。
        guard source.utf16.count == cut else { return nil }
        let display = source.hasSuffix("\n") ? String(source.dropLast()) : source
        // 核对：静态框单独排出来的行数和高度一致；剩下部分单独排出的各行起点与整段里一致。
        guard let frozenLayout = lines(of: display, width: width, font: font) else { return nil }
        guard frozenLayout.lines.count == cutLine else {
            #if DEBUG
            Self.regressionFailLines += 1
            #endif
            return nil
        }
        guard abs(frozenLayout.height - height) < 0.5 else {
            #if DEBUG
            Self.regressionFailHeight += 1
            if Self.regressionHeightSamples.count < 12 {
                Self.regressionHeightSamples.append("alone=\(frozenLayout.height) whole=\(height) cut=\(cutLine)/\(whole.lines.count) "
                    + "tops=\(whole.lines.prefix(cutLine + 1).map { Int($0.top * 10) })")
            }
            #endif
            return nil
        }
        let rest = String(live[index...])
        guard let restLayout = lines(of: rest, width: width, font: font),
              restLayout.lines.map(\.start) == whole.lines[cutLine...].map({ $0.start - cut }) else {
            #if DEBUG
            Self.regressionFailRest += 1
            #endif
            return nil
        }
        return (Chunk(source: source, display: display, height: height), cut)
    }
}

/// 刚结束的直播回答（完成于 3s 内）不算"历史"。
///
/// 行挂载晚于 EOF 时，`revealsImmediately` / `updateSource(immediate:)` 的
/// "不在流式 + 模型没收到过源"分支会把整段一次性揭示 —— 本意是给历史/回看用的，
/// 结果短回答（结束得快、行挂载时已完成）整段吐出，没有打字机观感
/// （用户 2026-09-20 真机报告："当内容很少的时候 还是会全吐出来"）。
/// 真历史与回看的 completedAt 都在 3s 之外，行为不变。
private func isRecentlyCompletedLiveAnswer(_ completedAt: Date?) -> Bool {
    guard let completedAt else { return false }
    return Date().timeIntervalSince(completedAt) < 3
}

private struct StreamingMarkdownMessageText: View {
    let messageID: UUID
    let text: String
    let sessionID: UUID
    var isFinishing = false
    let sourceID: UUID?
    let sourceRevision: Int?
    var completedAt: Date? = nil
    /// 第 38 条：上面的思考框展开着。这时正文照常接收，等思考把收到的都放完再开始出字。
    var waitsForReasoning = false

    @StateObject private var model: StreamingRevealModel
    @Environment(\.chatPresentationActivity) private var presentationActivity
    @Environment(\.preparedRowViewport) private var rowViewport
    /// 第 41 条：正在写的那一行看不见时也照常出字，这时消失不停表。
    @Environment(\.liveRowKeepAlive) private var keepAlive

    init(
        messageID: UUID,
        text: String,
        sessionID: UUID,
        isFinishing: Bool = false,
        sourceID: UUID? = nil,
        sourceRevision: Int? = nil,
        completedAt: Date? = nil,
        waitsForReasoning: Bool = false
    ) {
        self.messageID = messageID
        self.text = text
        self.sessionID = sessionID
        self.isFinishing = isFinishing
        self.sourceID = sourceID
        self.sourceRevision = sourceRevision
        self.completedAt = completedAt
        self.waitsForReasoning = waitsForReasoning
        _model = StateObject(
            wrappedValue: StreamingRevealModel()
        )
    }

    var body: some View {
        StreamingMarkdownPresentationBody(
            streamID: messageID,
            model: model,
            sessionID: sessionID,
            foregroundColor: .primary,
            sourceIsFinishing: isFinishing,
            completionIdentity: CompletedMarkdownIdentity(
                sessionID: sessionID, streamID: messageID, sourceID: sourceID ?? messageID
            ),
            initialCompletedSource: isFinishing ? text : nil
        )
        // 第 262 条：出字时正文先撑住不缩，下面"生成中"和那排小图标贴着格子底不动。
        .modifier(StreamingAnswerHeightHold(
            isActive: !isFinishing || !model.presentation.isPlaybackComplete,
            generation: model.presentation.generation
        ))
        .onAppear {
            model.observePresentationActivity(presentationActivity)
            // 让列表能问到这一段字补完没有：补字期间变矮先等一等（2026-10-08，第 24 条）。
            rowViewport?.noteReveal(model)
            // 第 38、39 条：登记这条回答的正文模型；要等思考的话先挡上，再交原文。
            StreamingRevealProgress.noteAnswer(model, messageID: messageID)
            updateReasoningGate()
            // A message first mounted in its completed state should appear
            // immediately. A message that was already visible while streaming
            // keeps draining the same visual playout clock at completion.
            model.update(
                target: text,
                isFinishing: isFinishing,
                revealsImmediately: isFinishing && !model.hasReceivedSource
                    && !isRecentlyCompletedLiveAnswer(completedAt),
                sourceID: sourceID,
                sourceRevision: sourceRevision
            )
        }
        .onChange(of: text) { _, newValue in
            model.update(
                target: newValue,
                isFinishing: isFinishing,
                revealsImmediately: switchesToFinishedVersion,
                sourceID: sourceID,
                sourceRevision: sourceRevision
            )
        }
        .onChange(of: sourceID) { _, _ in
            model.update(
                target: text,
                isFinishing: isFinishing,
                revealsImmediately: switchesToFinishedVersion,
                sourceID: sourceID,
                sourceRevision: sourceRevision
            )
        }
        .onChange(of: isFinishing) { _, newValue in
            model.update(
                target: text,
                isFinishing: newValue,
                sourceID: sourceID,
                sourceRevision: sourceRevision
            )
        }
        .onChange(of: waitsForReasoning) { _, _ in updateReasoningGate() }
        .onDisappear {
            if keepAlive?.isOn != true { model.stop() }
        }
    }

    /// 第 305 条：翻到另一个已经写完的版本（身份变了），整段直接出，不再按出字的节奏重放一遍。
    /// 原文和身份同一次变，两个 `onChange` 谁先跑都一样：先跑的那次换身份，后跑的身份已对上、不再算。
    private var switchesToFinishedVersion: Bool {
        isFinishing && model.currentSourceID != nil && model.currentSourceID != sourceID
    }

    /// 思考框展开着就问"思考放完没有"，收起了就不挡；变了以后能出就接着出。
    private func updateReasoningGate() {
        model.revealGate = waitsForReasoning
            ? { [messageID] in StreamingRevealProgress.reasoningAllowsAnswer(messageID) }
            : nil
        model.reconsiderGate()
    }
}

/// 第 262 条（11-25 用户："因为渲染要贴着底部 所以高度变化 但是最下面的一些小按钮也会上下跳动 这样不好 主要是这个问题"、
/// "先改这个a吧 就是按钮啥的贴底"）：出字时正在写的那一块写完会从露着记号的原样文字换成富文本，常常矮一两行。
/// 原来由列表撑 150ms 不让格子变矮（`Coordinator.pendingShrink`），可格子里内容顶对齐，正文下面的"生成中"和
/// 复制 / 选择 / 重试那排就跟着往上缩，下一口字或宽限到期才回来（录屏量到 300 字/秒时 15 秒 53 次，上下 1～69 点）。
/// 现在改由正文自己撑：变矮时正文这一块先保持原高（空出来的一条在正文和"生成中"之间），底下那排不动；
/// 一样从第一次变矮算起撑满宽限，没长回来就放，放的那一下列表直接提交、不再挡一回（`PreparedRowViewport.noteReleasedHold`）。
/// 撑和不撑是同一次排版里定的（按上一次量到的高度当下限），不会先跳一帧再回来。
/// 只在还在出字（接收中或屏幕还在补字）时撑；正文换了一份（新一轮、重新生成，`generation` 变了）不撑旧的高度。
struct StreamingAnswerHeightHold: ViewModifier {
    let isActive: Bool
    let generation: UInt64
    @Environment(\.preparedRowViewport) private var rowViewport
    /// 这一份正文出字以来量到的高度（变矮被撑住时不跟着降）。
    @State private var held: CGFloat = 0
    @State private var heldGeneration: UInt64 = 0
    @State private var natural: CGFloat = 0
    /// 这一次撑住从什么时候开始；长回来就清掉。
    @State private var holdStartedAt: CFTimeInterval?
#if DEBUG
    /// 回归对照用：关掉就是原来的样子（列表撑、底下那排跟着缩）。
    nonisolated(unsafe) static var regressionEnabled = true
    nonisolated(unsafe) static var regressionHolds = 0
    nonisolated(unsafe) static var regressionReleases = 0
    /// 最近一次看到的"撑出来的空白"有多高；出完字应回到 0。
    nonisolated(unsafe) static var regressionHeldExtra: CGFloat = 0
#endif

    private var enabled: Bool {
#if DEBUG
        guard Self.regressionEnabled else { return false }
#endif
        return isActive
    }

    func body(content: Content) -> some View {
        content
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { observe($0) }
            .frame(minHeight: enabled && heldGeneration == generation && held > 0 ? held : nil, alignment: .top)
            .onChange(of: isActive) { _, active in
                guard !active else { return }
                // 出完了：不再撑，剩下的空白由列表按收尾的规矩收（这时已不在接收、也不在补字，不挡）。
                held = 0
                holdStartedAt = nil
#if DEBUG
                Self.regressionHeldExtra = 0
#endif
            }
    }

    private func observe(_ height: CGFloat) {
        guard enabled else {
            if held != 0 { held = 0 }
            holdStartedAt = nil
            return
        }
        natural = height
        if heldGeneration != generation {
            heldGeneration = generation
            held = height
            holdStartedAt = nil
            return
        }
        if height >= held - 0.5 {
            held = height
            holdStartedAt = nil
#if DEBUG
            Self.regressionHeldExtra = 0
#endif
            return
        }
#if DEBUG
        Self.regressionHeldExtra = held - height
#endif
        // 从第一次变矮算起，后面接着变矮不往后推（和列表的宽限一样）。
        guard holdStartedAt == nil else { return }
        let started = CACurrentMediaTime()
        holdStartedAt = started
#if DEBUG
        Self.regressionHolds += 1
#endif
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(PreparedConversationList.Coordinator.shrinkGrace))
            release(startedAt: started)
        }
    }

    private func release(startedAt: CFTimeInterval) {
        guard holdStartedAt == startedAt else { return }
        holdStartedAt = nil
        guard natural < held - 0.5 else { return }
        rowViewport?.noteReleasedHold(held - natural)
        held = natural
#if DEBUG
        Self.regressionReleases += 1
        Self.regressionHeldExtra = 0
#endif
    }
}

private struct StreamingMarkdownSnapshot: Equatable {
    let text: String
    let characterCount: Int
    let utf16Count: Int

    static let empty = StreamingMarkdownSnapshot(
        text: "",
        characterCount: 0,
        utf16Count: 0
    )
}

@MainActor
private final class StreamingMarkdownSnapshotCache {
    static let shared = StreamingMarkdownSnapshotCache()

    private struct Entry {
        var generation: UInt64
        var snapshot: StreamingMarkdownSnapshot
        var lastScannedAt: Date
        var lastSourceUTF16Count: Int
        /// The source size at the last boundary scan. For a very long
        /// unclosed paragraph, time-based scans alone would repeatedly walk
        /// the same growing suffix from the main actor. A growth floor keeps
        /// that pathological case latest-wins without delaying short tails.
        var lastBoundaryScanUTF16Count: Int
        var containsEntireDocument: Bool
    }

    private var entries: [UUID: Entry] = [:]
    private var accessOrder: [UUID] = []
    private let maxItems = 12

    func snapshot(
        messageID: UUID,
        generation: UInt64,
        text: String,
        commitsEntireDocument: Bool = false
    ) -> StreamingMarkdownSnapshot {
        let now = Date()
        let sourceUTF16Count = text.utf16.count

        if var entry = entries[messageID] {
            touch(messageID)
            let sourceWasReset = generation != entry.generation
                || sourceUTF16Count < entry.lastSourceUTF16Count

            if sourceWasReset {
                let replacement: StreamingMarkdownSnapshot
                if commitsEntireDocument {
                    replacement = completeSnapshot(text)
                } else {
                    let safeEnd = StreamingMarkdownBoundary.safePrefixEnd(in: text)
                    replacement = renderablePrefix(from: text, safeEnd: safeEnd)
                }
                entry.generation = generation
                entry.snapshot = replacement
                entry.lastScannedAt = now
                entry.lastSourceUTF16Count = sourceUTF16Count
                entry.lastBoundaryScanUTF16Count = sourceUTF16Count
                entry.containsEntireDocument = commitsEntireDocument
                entries[messageID] = entry
                return replacement
            }

            if commitsEntireDocument,
               entry.containsEntireDocument,
               entry.lastSourceUTF16Count == sourceUTF16Count,
               entry.snapshot.text == text {
                return entry.snapshot
            }

            if commitsEntireDocument {
                entry.snapshot = completeSnapshot(text)
                entry.lastScannedAt = now
                entry.lastSourceUTF16Count = sourceUTF16Count
                entry.lastBoundaryScanUTF16Count = sourceUTF16Count
                entry.containsEntireDocument = true
                entries[messageID] = entry
                return entry.snapshot
            }

            entry.lastSourceUTF16Count = sourceUTF16Count
            entry.containsEntireDocument = false
            let elapsed = now.timeIntervalSince(entry.lastScannedAt)
            let pendingUTF16Count = max(
                0,
                sourceUTF16Count - entry.snapshot.utf16Count
            )
            let interval = refreshInterval(
                forPendingUTF16Count: pendingUTF16Count
            )

            // Network and the visual playout clock may both publish many
            // snapshots per display frame. Scanning the growing document on
            // every publication is quadratic. A stable block may appear up to
            // one cadence later; no source content is discarded meanwhile.
            if elapsed < interval {
                entries[messageID] = entry
                return entry.snapshot
            }

            let growthSinceBoundaryScan = max(
                0,
                sourceUTF16Count - entry.lastBoundaryScanUTF16Count
            )
            let minimumGrowth = minimumBoundaryScanGrowth(
                forPendingUTF16Count: pendingUTF16Count
            )
            if growthSinceBoundaryScan < minimumGrowth {
                PresentationDiagnostics.event("markdown.boundary.scan.deferred")
                entries[messageID] = entry
                return entry.snapshot
            }

            entry.snapshot = advancingRenderablePrefix(
                in: text,
                from: entry.snapshot
            )
            entry.lastScannedAt = now
            entry.lastBoundaryScanUTF16Count = sourceUTF16Count
            entries[messageID] = entry
            return entry.snapshot
        }

        let initialSnapshot: StreamingMarkdownSnapshot
        if commitsEntireDocument {
            initialSnapshot = completeSnapshot(text)
        } else {
            let safeEnd = StreamingMarkdownBoundary.safePrefixEnd(in: text)
            initialSnapshot = renderablePrefix(from: text, safeEnd: safeEnd)
        }
        entries[messageID] = Entry(
            generation: generation,
            snapshot: initialSnapshot,
            lastScannedAt: now,
            lastSourceUTF16Count: sourceUTF16Count,
            lastBoundaryScanUTF16Count: sourceUTF16Count,
            containsEntireDocument: commitsEntireDocument
        )
        accessOrder.append(messageID)
        pruneIfNeeded()
        return initialSnapshot
    }

    func finish(messageID: UUID) {
        entries.removeValue(forKey: messageID)
        accessOrder.removeAll { $0 == messageID }
    }

    func clear() {
        entries.removeAll()
        accessOrder.removeAll()
    }

    private func refreshInterval(
        forPendingUTF16Count utf16Count: Int
    ) -> TimeInterval {
        switch utf16Count {
        case 0..<512:
            return 0.035
        case 512..<2_048:
            return 0.055
        case 2_048..<8_192:
            return 0.11
        case 8_192..<24_000:
            return 0.25
        case 24_000..<80_000:
            return 0.45
        default:
            return 0.65
        }
    }

    private func minimumBoundaryScanGrowth(
        forPendingUTF16Count utf16Count: Int
    ) -> Int {
        switch utf16Count {
        case 0..<24_000:
            return 0
        case 24_000..<80_000:
            return 4_096
        case 80_000..<160_000:
            return 8_192
        default:
            return 16_384
        }
    }

    /// Every stored snapshot ends at a closed Markdown block boundary. Scan
    /// only the suffix after that boundary instead of repeatedly walking an
    /// ever-growing answer/reasoning document. The stream generation and
    /// monotonic character count are the ownership contract; retries and
    /// replacements advance the generation and take the reset path above.
    private func advancingRenderablePrefix(
        in text: String,
        from snapshot: StreamingMarkdownSnapshot
    ) -> StreamingMarkdownSnapshot {
        guard snapshot.characterCount < text.count else {
            return snapshot
        }

        guard let suffixStart = text.index(
            text.startIndex,
            offsetBy: snapshot.characterCount,
            limitedBy: text.endIndex
        ) else {
            // A cache/source character-boundary mismatch must degrade to a
            // fresh tail, never trap the main thread. This also protects data
            // created by older builds that counted CRLF as two characters.
            return .empty
        }
        let suffix = text[suffixStart...]
        let relativeSafeEnd = StreamingMarkdownBoundary.safePrefixEnd(
            in: String(suffix)
        )
        guard relativeSafeEnd > 0 else {
            return snapshot
        }

        guard let relativeEnd = suffix.index(
            suffix.startIndex,
            offsetBy: relativeSafeEnd,
            limitedBy: suffix.endIndex
        ) else {
            return snapshot
        }
        let addition = String(suffix[..<relativeEnd])
        return StreamingMarkdownSnapshot(
            text: snapshot.text + addition,
            characterCount: snapshot.characterCount + relativeSafeEnd,
            utf16Count: snapshot.utf16Count + addition.utf16.count
        )
    }

    private func renderablePrefix(
        from text: String,
        safeEnd: Int
    ) -> StreamingMarkdownSnapshot {
        guard safeEnd > 0 else {
            return .empty
        }
        guard let endIndex = text.index(
            text.startIndex,
            offsetBy: safeEnd,
            limitedBy: text.endIndex
        ) else {
            return .empty
        }
        let prefix = String(text[..<endIndex])
        return StreamingMarkdownSnapshot(
            text: prefix,
            characterCount: safeEnd,
            utf16Count: prefix.utf16.count
        )
    }

    private func completeSnapshot(_ text: String) -> StreamingMarkdownSnapshot {
        StreamingMarkdownSnapshot(
            text: text,
            characterCount: text.count,
            utf16Count: text.utf16.count
        )
    }

    private func touch(_ messageID: UUID) {
        accessOrder.removeAll { $0 == messageID }
        accessOrder.append(messageID)
    }

    private func pruneIfNeeded() {
        while accessOrder.count > maxItems {
            let oldest = accessOrder.removeFirst()
            entries.removeValue(forKey: oldest)
        }
    }
}

/// 流式尾部的"提前成形"（2026-10-02，用户："如果已经能看出来是那种文本了就渲染，后面慢慢补"）。
///
/// 还没封存的那一截原本整段当纯文本显示，顶格代码块要等到收尾的 ``` 才变成代码框。这里把尾部
/// 按行切成"纯文本 / 代码块"几段：一行顶格的 ``` 或 ~~~ 一到，从下一行起就交给和封存后同一个
/// 代码框显示，新字只往框里追加。
/// - 只认**顶格**的开围栏：缩进的、列表或引用里的代码块仍按纯文本显示，以后另做。
/// - 开围栏那一行没写完（语言名还在打）先不显示。代码框里最后一行若只有围栏符号，可能马上
///   变成收尾围栏，也先不显示；这样框不会先多一行再少一行。
/// - 代码内容的拼法与 swift-markdown 的 `CodeBlock.code` 一致：每行带换行，收尾后最后一行
///   之后有一个换行。所以封存后行数、高度不变。
/// 没有任何开围栏时原样返回一整段纯文本，与改前逐字相同。
enum StreamingMarkdownTail {
    enum Segment: Equatable {
        case plain(String)
        case code(language: String?, code: String, closed: Bool)
        /// 第 50 条（2026-10-18，用户："遇到富文本直接打包前面的"、"有些可以不动的就不动了"）：顶格的列表、表格一开头，
        /// 前面的字单独成一段，这一块边写边按富文本显示（`StreamingTailParse`）。表格只放写完的行；正在写的那一行
        /// 照常逐字显示原文（带竖线），紧跟在表格后面单独一段纯文本，写完那一下收进表格（10-19，用户："照常出字
        /// 然后ok了加入渲染 调整表格啥的"、"这个竖线我要"）。引用仍按纯文本，写完再变富文本。
        case list(String)
        case table(String)
    }

    /// 回归副本里 `AnswerPathAB.plainTailBlocks` 退回原来：列表、表格在尾巴里按纯文本显示。
    static let richBlocks = true

    private enum RichKind: Equatable { case list(Character), table }

    /// 顶格列表项的标记种类："-"、"*"、"+"，有序列表是"."或")"。标记后面还没有字（只打了"- "）时看不出来，算不是。
    /// 标记种类一变就是另一个列表（CommonMark），这一块到此为止。
    static func listMarker(_ line: Substring) -> Character? {
        let body = line.drop { $0 == " " }
        guard line.count - body.count <= 3, let first = body.first else { return nil }
        if first == "-" || first == "*" || first == "+" {
            let rest = body.dropFirst()
            // "- - -"、"* * *" 是分隔线，不是列表。
            guard rest.first == " ", rest.contains(where: { $0 != " " }),
                  !rest.allSatisfy({ $0 == " " || $0 == first }) else { return nil }
            return first
        }
        let digits = body.prefix { $0.isASCII && $0.isNumber }
        let rest = body.dropFirst(digits.count)
        guard (1...9).contains(digits.count), let delimiter = rest.first, delimiter == "." || delimiter == ")",
              rest.dropFirst().first == " ", rest.dropFirst().contains(where: { $0 != " " }) else { return nil }
        return delimiter
    }

    private static func isListItem(_ line: Substring) -> Bool { listMarker(line) != nil }

    /// 只有列表标记、后面还没字："-"、"- "、"12"、"3."、"3. "。
    private static func isBareMarker(_ line: Substring) -> Bool {
        let body = line.trimmingCharacters(in: .whitespaces)
        guard !body.isEmpty else { return false }
        if body.count == 1, "-*+".contains(body) { return true }
        let digits = body.prefix { $0.isASCII && $0.isNumber }
        guard (1...9).contains(digits.count) else { return false }
        let rest = body.dropFirst(digits.count)
        return rest.isEmpty || rest == "." || rest == ")"
    }

    private static func isQuote(_ line: Substring) -> Bool {
        let body = line.drop { $0 == " " }
        return line.count - body.count <= 3 && body.first == ">"
    }

    private static func isTableRow(_ line: Substring) -> Bool {
        line.drop { $0 == " " }.first == "|"
    }

    private static func isTableDelimiter(_ line: Substring) -> Bool {
        let body = line.trimmingCharacters(in: .whitespaces)
        guard body.contains("|"), body.contains("-") else { return false }
        return body.allSatisfy { $0 == "|" || $0 == "-" || $0 == ":" || $0 == " " }
    }

    /// 顶格开始另一种块的行：不能当成上一块的懒续行。
    private static func opensBlock(_ line: Substring) -> Bool {
        isListItem(line) || isQuote(line) || isTableRow(line)
            || line.hasPrefix("#") || line.hasPrefix("```") || line.hasPrefix("~~~")
    }

    /// 一行：字（不含换行）、后面有没有换行（没有 = 正在写的半行，只会是最后一行）、这一行连换行在内到第几个字节为止。
    private typealias Line = (text: String, newline: Bool, end: Int)

    private static func splitLines(_ text: Substring) -> [Line] {
        var lines: [Line] = []
        var current = ""
        var bytes = 0
        for character in text {
            bytes += character.utf8.count
            if character.isNewline {
                lines.append((current, true, bytes))
                current.removeAll(keepingCapacity: true)
            } else {
                current.append(character)
            }
        }
        if !current.isEmpty { lines.append((current, false, bytes)) }
        return lines
    }

    /// 一行一行往下认的状态：已经切好的段，还开着的纯文本、代码框、列表或表格。
    private struct Splitter {
        var segments: [Segment] = []
        var plain = ""
        var fence: (marker: Character, count: Int, language: String?, code: String)?
        var sawFence = false
        var rich: (kind: RichKind, source: String, lastBlank: Bool)?
        /// 表格正在写的那一行（还没换行），放在表格后面按纯文本显示。
        var tableHalfRow: String?

        // 紧挨代码框的空行由外层间距代替：代码框之前的纯文本段去掉末尾空行，之后的去掉开头空行。
        func trimmedAfterCode(_ text: String) -> String {
            switch segments.last {
            case .code, .list, .table: return String(text.drop { $0.isNewline })
            default: return text
            }
        }
        mutating func flushPlain() {
            while let last = plain.last, last.isNewline || last == " " || last == "\t" { plain.removeLast() }
            plain = trimmedAfterCode(plain)
            if !plain.isEmpty { segments.append(.plain(plain)) }
            plain = ""
        }
        mutating func flushRich() {
            guard var block = rich else { return }
            while let last = block.source.last, last.isNewline || last == " " { block.source.removeLast() }
            if !block.source.isEmpty { segments.append(block.kind == .table ? .table(block.source) : .list(block.source)) }
            rich = nil
        }

        /// 认一行。`next` 是下一行：表格要看下一行是不是分隔行才认。
        mutating func consume(_ line: Line, next: Line?) {
            let text = Substring(line.text)
            if var block = rich {
                let blank = text.allSatisfy { $0 == " " || $0 == "\t" }
                let indented = text.first == " " || text.first == "\t"
                let continues: Bool
                switch block.kind {
                case let .list(marker):
                    // 列表：空行、缩进的续行、同一种标记的下一项；紧跟在一项后面、没有空行隔开的普通字也算这一项的
                    //（CommonMark 懒续行）。
                    if let next = listMarker(text), !indented {
                        continues = next == marker
                    } else {
                        continues = blank || indented || (!block.lastBlank && !opensBlock(text))
                    }
                case .table:
                    continues = !blank && (isTableRow(text) || isTableDelimiter(text))
                }
                if continues {
                    // 表格的半行不进表格，照常按纯文本显示在表格后面；列表里只打了个标记（"-"、"- "、"3."）的半行
                    // 先不放，免得先冒出一个空项。
                    if !line.newline, block.kind == .table { tableHalfRow = line.text; rich = block; return }
                    if !line.newline, isBareMarker(text) { rich = block; return }
                    block.source += line.text + (line.newline ? "\n" : "")
                    block.lastBlank = blank
                    rich = block
                    return
                }
                flushRich()
            }
            if fence == nil, richBlocks {
                var kind: RichKind?
                if let marker = listMarker(text) {
                    kind = .list(marker)
                } else if isTableRow(text), line.newline, let next, next.newline, isTableDelimiter(Substring(next.text)) {
                    kind = .table
                }
                if let kind {
                    sawFence = true
                    flushPlain()
                    // 列表第一行没写完也放进来；表格要等分隔行到了才认，这时表头一定是整行。
                    rich = (kind, line.text + (line.newline ? "\n" : ""), false)
                    return
                }
            }
            if var open = fence {
                let indent = line.text.prefix { $0 == " " }.count
                let body = line.text.dropFirst(indent)
                let markers = body.prefix { $0 == open.marker }.count
                let onlyMarkers = indent <= 3 && markers > 0
                    && body.dropFirst(markers).allSatisfy { $0 == " " || $0 == "\t" }
                if onlyMarkers, markers >= open.count {
                    segments.append(.code(language: open.language, code: open.code, closed: true))
                    fence = nil
                    return
                }
                if line.newline {
                    open.code += line.text + "\n"
                } else if !onlyMarkers {
                    open.code += line.text
                }
                fence = open
                return
            }
            if let first = line.text.first, first == "`" || first == "~" {
                let count = line.text.prefix { $0 == first }.count
                let info = line.text.dropFirst(count)
                if count >= 3, !(first == "`" && info.contains("`")) {
                    sawFence = true
                    flushPlain()
                    if line.newline {
                        let label = info.trimmingCharacters(in: .whitespaces)
                        fence = (first, count, label.isEmpty ? nil : label, "")
                    }
                    return
                }
            }
            plain += line.text
            if line.newline { plain += "\n" }
        }

        /// 收尾：还开着的纯文本、代码框、列表或表格也放进去。一个代码框、列表、表格都没有时整段原样一段（`whole`）。
        func finished(_ whole: String) -> [Segment] {
            guard sawFence else { return [.plain(whole)] }
            var done = self
            if done.rich != nil {
                done.flushPlain()
                done.flushRich()
                if let tableHalfRow { done.segments.append(.plain(tableHalfRow)) }
            } else if let open = done.fence {
                done.flushPlain()
                done.segments.append(.code(language: open.language, code: open.code, closed: false))
            } else {
                let rest = done.trimmedAfterCode(done.plain)
                if !rest.isEmpty { done.segments.append(.plain(rest)) }
            }
            return done.segments
        }
    }

    /// 一个代码框、列表、表格的记号都没有：整段原样一段，不用一行一行认。
    private static func mayHaveBlocks(_ text: String) -> Bool {
        let mayHaveRich = richBlocks && (text.contains("- ") || text.contains("* ") || text.contains("+ ")
            || text.contains("|") || text.contains(". ") || text.contains(") "))
        return text.contains("```") || text.contains("~~~") || mayHaveRich
    }

    /// 整段从头认一遍。`resumedSegments` 的标准答案（回归逐字对拍），回归副本 `AnswerPathAB.fullTailSplit` 也走它。
    static func segments(_ text: String) -> [Segment] {
        guard mayHaveBlocks(text) else { return [.plain(text)] }
        let lines = splitLines(text[...])
        var splitter = Splitter()
        for index in lines.indices {
            splitter.consume(lines[index], next: index + 1 < lines.count ? lines[index + 1] : nil)
        }
        return splitter.finished(text)
    }

    /// 接着上次往下认（第 50 条，10-21 用户："这个从头切一遍是啥意思"、"行 做一下吧"）：
    /// 原来每次刷新都把整段尾巴从第一个字重新认一遍；表格写完前整张表都在尾巴里，1000 行约 2.9 万字，
    /// 写到后半段这一步占主线程约 15.5%（`tests/实验.md` 第 21 项）。现在记住认到哪一行、认到那里的状态，
    /// 尾巴只是往后加字时只认新来的几行。
    /// - 最后一整行先不记：它是不是表头要看下一行，下一行可能还没写完；正在写的半行每次都重新认。
    /// - 换行之后一定是字符边界，从记住的位置往下认和从头认切出来的字一样。
    /// - 尾巴前面变了（前面的段封存走了、重新生成）对不上就从头认。最多记 4 条尾巴。
    @MainActor
    static func resumedSegments(_ text: String) -> [Segment] {
        if !resumesSplit { return segments(text) }
        if let index = resumes.firstIndex(where: { $0.text == text }) {
            let hit = resumes.remove(at: index)
            resumes.append(hit)
            return hit.result
        }
        let previous = resumes.lastIndex { hasPrefix(text, $0.text, bytes: $0.consumed) }.map { resumes.remove(at: $0) }
        if previous == nil, !mayHaveBlocks(text) { return [.plain(text)] }
        let base = previous?.consumed ?? 0
        var splitter = previous?.splitter ?? Splitter()
        var kept = (splitter: splitter, consumed: base)
        let lines = splitLines(text[text.utf8.index(text.utf8.startIndex, offsetBy: base)...])
        // 新记住的位置：倒数第二个整行之后（最后一个整行是不是表头要看下一行；最后还可能有半行）。
        let complete = lines.last?.newline == false ? lines.count - 1 : lines.count
        for index in lines.indices {
            splitter.consume(lines[index], next: index + 1 < lines.count ? lines[index + 1] : nil)
            if index == complete - 2 { kept = (splitter, base + lines[index].end) }
        }
        let result = splitter.finished(text)
        resumes.append(Resume(text: text, consumed: kept.consumed, splitter: kept.splitter, result: result))
        if resumes.count > 4 { resumes.removeFirst() }
        return result
    }

    /// 回归副本 `AnswerPathAB.fullTailSplit` 退回每次从头认。
    static let resumesSplit = true

    private struct Resume {
        var text: String
        /// 记住的状态认到第几个字节（一定在某个换行之后）。
        var consumed: Int
        var splitter: Splitter
        var result: [Segment]
    }
    @MainActor private static var resumes: [Resume] = []

    private static func hasPrefix(_ text: String, _ prefix: String, bytes: Int) -> Bool {
        guard bytes > 0, text.utf8.count >= bytes, prefix.utf8.count >= bytes else { return false }
        var a = text, b = prefix
        return a.withUTF8 { x in b.withUTF8 { y in memcmp(x.baseAddress!, y.baseAddress!, bytes) == 0 } }
    }
}

private enum StreamingMarkdownBoundary {
    private enum OpenContainer {
        case list
        case blockquote
    }

    static func safePrefixEnd(in text: String) -> Int {
        var fenceMarker: Character?
        var fenceLength = 0
        var displayMath = MarkdownDisplayMathBoundary()
        var openContainer: OpenContainer?
        var pendingContainerBlankEnd: Int?
        var lastSafeIndex = 0
        var consumedCharacters = 0
        var currentLine = ""
        var lines: [(text: String, hasTerminatingNewline: Bool, end: Int)] = []

        // Swift treats CRLF as one extended grapheme cluster. Foundation's
        // `components(separatedBy: "\n")` leaves the `\r` in the line and the
        // old code then added another character for `\n`, over-counting every
        // CRLF boundary. Build lines by Character instead so returned offsets
        // are valid for String.index(offsetBy:) for LF, CRLF and the other
        // Unicode newline clusters.
        for character in text {
            consumedCharacters += 1
            if character.isNewline {
                lines.append((currentLine, true, consumedCharacters))
                currentLine.removeAll(keepingCapacity: true)
            } else {
                currentLine.append(character)
            }
        }
        lines.append((currentLine, false, consumedCharacters))

        for lineInfo in lines {
            let line = lineInfo.text
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            let hasTerminatingNewline = lineInfo.hasTerminatingNewline
            let lineEnd = lineInfo.end

            if let marker = fenceMarker {
                if trimmed.first == marker {
                    let count = trimmed.prefix { $0 == marker }.count
                    if count >= fenceLength,
                       trimmed.dropFirst(count).allSatisfy(\.isWhitespace) {
                        fenceMarker = nil
                        fenceLength = 0
                        if hasTerminatingNewline {
                            lastSafeIndex = lineEnd
                        }
                    }
                }
                continue
            } else if !displayMath.isOpen, let first = trimmed.first,
                      first == "`" || first == "~" {
                let count = trimmed.prefix { $0 == first }.count
                if count >= 3 {
                    fenceMarker = first
                    fenceLength = count
                    continue
                }
            }

            if displayMath.scanLine(trimmed), hasTerminatingNewline {
                lastSafeIndex = lineEnd
            }

            if !displayMath.isOpen {
                if let container = openContainer {
                    if trimmed.isEmpty {
                        if hasTerminatingNewline {
                            pendingContainerBlankEnd = lineEnd
                        }
                    } else if let pendingBoundary = pendingContainerBlankEnd {
                        if continues(container, rawLine: line, trimmed: trimmed) {
                            // A blank line inside a loose list item or quote is
                            // not a top-level boundary. Keep the whole
                            // container under one Markdown owner.
                            pendingContainerBlankEnd = nil
                        } else if !hasTerminatingNewline,
                                  mayStillStartListItem(line) {
                            // 空行后面这一行还没放完，只到了"1""1."或"-"，
                            // 下一个字可能让它成为同一个列表的下一项。先不下
                            // 结论：在空行处切开，整篇解析会把两段并成一个列表，
                            // 结束时对不上、整篇换掉（2026-10-08 复核，第 24 条）。
                        } else {
                            // Seeing the following top-level block proves the
                            // preceding container ended at the saved blank.
                            lastSafeIndex = pendingBoundary
                            openContainer = containerStarted(by: line, trimmed: trimmed)
                            pendingContainerBlankEnd = nil
                            if openContainer == nil,
                               hasTerminatingNewline,
                               isSelfContainedLineBlock(trimmed) {
                                lastSafeIndex = lineEnd
                            }
                        }
                    }
                } else if trimmed.isEmpty, hasTerminatingNewline {
                    lastSafeIndex = lineEnd
                } else {
                    openContainer = containerStarted(by: line, trimmed: trimmed)
                    if openContainer == nil,
                       hasTerminatingNewline,
                       isSelfContainedLineBlock(trimmed) {
                        lastSafeIndex = lineEnd
                    }
                }
            }
        }

        return lastSafeIndex
    }

    private static func containerStarted(
        by rawLine: String,
        trimmed: String
    ) -> OpenContainer? {
        if isBlockquoteLine(rawLine) {
            return .blockquote
        }
        if isTopLevelListMarker(rawLine) {
            return .list
        }
        return nil
    }

    private static func continues(
        _ container: OpenContainer,
        rawLine: String,
        trimmed: String
    ) -> Bool {
        switch container {
        case .blockquote:
            return isBlockquoteLine(rawLine)
        case .list:
            return leadingSpaceCount(in: rawLine) >= 2
                || isTopLevelListMarker(rawLine)
        }
    }

    private static func isBlockquoteLine(_ line: String) -> Bool {
        let leading = leadingSpaceCount(in: line)
        guard leading <= 3 else { return false }
        return line.dropFirst(leading).first == ">"
    }

    private static func isTopLevelListMarker(_ line: String) -> Bool {
        let leading = leadingSpaceCount(in: line)
        guard leading <= 3 else { return false }
        let content = line.dropFirst(leading)
        guard let first = content.first else { return false }

        if first == "-" || first == "+" || first == "*" {
            let after = content.index(after: content.startIndex)
            return after < content.endIndex && content[after].isWhitespace
        }

        var cursor = content.startIndex
        var digitCount = 0
        while cursor < content.endIndex,
              content[cursor].isNumber,
              digitCount < 9 {
            digitCount += 1
            cursor = content.index(after: cursor)
        }
        guard digitCount > 0,
              cursor < content.endIndex,
              content[cursor] == "." || content[cursor] == ")" else {
            return false
        }
        cursor = content.index(after: cursor)
        return cursor < content.endIndex && content[cursor].isWhitespace
    }

    /// 列表编号还没写完的一行："-""+""*""1""12.""3)"，后面还什么都没有。
    /// 数字的认法和 `isTopLevelListMarker` 一样：那边等空格到了会认作列表项的，
    /// 这里都先等一等。
    private static func mayStillStartListItem(_ line: String) -> Bool {
        let leading = leadingSpaceCount(in: line)
        guard leading <= 3 else { return false }
        let content = line.dropFirst(leading)
        if content == "-" || content == "+" || content == "*" {
            return true
        }
        let digits = content.prefix { $0.isNumber }
        guard (1...9).contains(digits.count) else { return false }
        let rest = content.dropFirst(digits.count)
        return rest.isEmpty || rest == "." || rest == ")"
    }

    private static func leadingSpaceCount(in line: String) -> Int {
        line.prefix { $0 == " " }.count
    }

    private static func isSelfContainedLineBlock(_ line: String) -> Bool {
        if line.hasPrefix("#") {
            let hashes = line.prefix { $0 == "#" }.count
            if (1...6).contains(hashes) {
                let rest = line.dropFirst(hashes)
                if rest.first?.isWhitespace == true {
                    return true
                }
            }
        }
        let compact = line.filter { !$0.isWhitespace }
        if compact.count >= 3,
           let marker = compact.first,
           marker == "-" || marker == "*" || marker == "_",
           compact.allSatisfy({ $0 == marker }) {
            return true
        }
        return false
    }

}

private extension Character {
    var isNewline: Bool {
        unicodeScalars.allSatisfy { CharacterSet.newlines.contains($0) }
    }
}

// MARK: - Markdown 解析缓存

@MainActor
private final class MarkdownParseCache {
    static let shared = MarkdownParseCache()

    private var cache: [String: [RichMarkdownBlock]] = [:]
    private var accessOrder: [String] = []
    private struct PendingParse {
        let id: UUID
        let task: Task<[RichMarkdownBlock], Never>
    }

    private var inFlight: [String: PendingParse] = [:]
    private var epoch: UInt64 = 0
    private var totalCharacters = 0
    private let maxItems = 80
    private let maxCharacters = 400_000

    func parse(
        _ text: String,
        storesResult: Bool = true
    ) async -> [RichMarkdownBlock] {
        if !storesResult {
            // Incremental fragments and the terminal hand-off are intentionally
            // uncached. Looking them up in a [String: ...] dictionary would
            // hash/equality-check the entire (sometimes very large) source on
            // the main actor before the detached parser even starts.
            PresentationDiagnostics.event("markdown.parse.start", value: text.utf16.count)
            let task = Task.detached(priority: .userInitiated) {
                RichMarkdownParser.parseSafely(text)
            }
            let blocks = await task.value
            PresentationDiagnostics.event("markdown.parse.finish", value: text.utf16.count)
            return blocks
        }

        if let cached = cache[text] {
            PresentationDiagnostics.event("markdown.cache.hit", value: text.utf16.count)
            touch(text)
            return cached
        }

        let requestEpoch = epoch
        let pending: PendingParse
        if let existing = inFlight[text] {
            PresentationDiagnostics.event("markdown.parse.joined", value: text.utf16.count)
            pending = existing
        } else {
            PresentationDiagnostics.event("markdown.parse.start", value: text.utf16.count)
            // `Markdown.Document` and its Markup nodes are intentionally born
            // and converted inside this detached closure. Only the App's own
            // Hashable + Sendable block model crosses back to MainActor.
            pending = PendingParse(
                id: UUID(),
                task: Task.detached(priority: .userInitiated) {
                    RichMarkdownParser.parseSafely(text)
                }
            )
            inFlight[text] = pending
        }

        let blocks = await pending.task.value
        PresentationDiagnostics.event("markdown.parse.finish", value: text.utf16.count)
        guard requestEpoch == epoch else {
            // swift-markdown parsing is synchronous inside its detached task
            // and may finish after a memory-pressure clear. Return the useful
            // result to its caller, but never refill the cleared shared cache.
            return blocks
        }
        if inFlight[text]?.id == pending.id {
            inFlight.removeValue(forKey: text)
        }
        guard storesResult else {
            return blocks
        }

        if let previous = cache[text] {
            touch(text)
            return previous
        }
        cache[text] = blocks
        accessOrder.append(text)
        totalCharacters += text.count

        while accessOrder.count > maxItems || totalCharacters > maxCharacters {
            let oldestKey = accessOrder.removeFirst()
            if cache.removeValue(forKey: oldestKey) != nil {
                totalCharacters -= oldestKey.count
            }
        }

        return blocks
    }

    private func touch(_ text: String) {
        accessOrder.removeAll { $0 == text }
        accessOrder.append(text)
    }

    func clear() {
        epoch &+= 1
        inFlight.values.forEach { $0.task.cancel() }
        inFlight.removeAll()
        cache.removeAll()
        accessOrder.removeAll()
        totalCharacters = 0
    }
}

/// 第 320 条：回答里 AI 写的画图引用那一块。引用的是被换掉的旧版时显示最后一版（`JSWidgetStore.referencedWidget`）；
/// 编号对不上（写错、记录没了）什么都不放，那张图按"没引用到"放在回答最后。换了版本时整张卡片重建（上屏登记、跑不跑跟着换）。
private struct MarkdownWidgetBlock: View {
    let sessionID: UUID
    let callID: String
    /// 这一块在回答里的身份：同一张图引用几处，每处各自算"在不在屏幕上、跑不跑"。
    let slot: String
    @ObservedObject private var store = JSWidgetStore.shared

    var body: some View {
        if let widget = store.referencedWidget(sessionID: sessionID, callID: callID) {
            JSWidgetCard(sessionID: sessionID, callID: widget.callID, placement: .answer(slot: slot))
                .id(widget.callID)
        }
    }
}

private struct MarkdownBlockView: View {
    let block: RichMarkdownBlock
    let sessionID: UUID
    @Environment(\.markdownTopLevelBlock) private var topLevel
    @Environment(\.markdownBlockID) private var blockID

    var body: some View {
        switch block {
        case let .heading(level, content):
            MarkdownInlineText(content: content, sessionID: sessionID)
                .textStyle(headingTextStyle(for: level), weight: .bold)
                .fixedSize(horizontal: false, vertical: true)
        case let .paragraph(content):
            MarkdownInlineText(content: content, sessionID: sessionID)
                .chunkable(topLevel)
                .fixedSize(horizontal: false, vertical: true)
        case let .plainText(text):
            LargePlainTextKitView(
                text: text.isEmpty ? " " : text,
                font: .preferredFont(forTextStyle: .body),
                color: .label,
                maximumHeight: 520
            )
            .frame(maxWidth: .infinity, alignment: .leading)
        case let .codeBlock(language, code):
            // 第 143 条：mermaid 流程图、时序图、饼图画出来；认不出的照旧显示代码。
            if let scene = MermaidDiagram.scene(language: language, code: code) {
                MarkdownMermaidBlock(scene: scene, code: code)
            } else {
                MarkdownCodeBlock(language: language, code: code)
            }
        case let .mathBlock(math):
            MarkdownMathBlock(math: math)
        case let .unorderedList(items):
            MarkdownList(items: items, style: .unordered, sessionID: sessionID)
                .environment(\.markdownTopLevelBlock, false)
        case let .orderedList(start, items):
            MarkdownList(items: items, style: .ordered(start: start), sessionID: sessionID)
                .environment(\.markdownTopLevelBlock, false)
        case let .blockquote(blocks):
            MarkdownBlockquote(blocks: blocks, sessionID: sessionID)
                .environment(\.markdownTopLevelBlock, false)
        case let .table(table):
            // 表格里面不算最外层（格子里的字不切块），所以它的预算身份在这里先取好。
            MarkdownTable(table: table, sessionID: sessionID, budgetID: topLevel ? blockID : nil)
                .environment(\.markdownTopLevelBlock, false)
        case let .htmlBlock(source):
            MarkdownHTMLBlock(source: source)
        case .thematicBreak:
            Divider()
                .overlay(Color(.separator).opacity(0.45))
                .padding(.vertical, 2)
        case let .widget(callID, _):
            MarkdownWidgetBlock(sessionID: sessionID, callID: callID, slot: blockID?.uuidString ?? callID)
        }
    }

    private func headingTextStyle(for level: Int) -> UIFont.TextStyle {
        switch level {
        case 1:
            return .title2
        case 2:
            return .title3
        case 3:
            return .headline
        case 4:
            return .subheadline
        case 5:
            return .body
        default:
            return .caption1
        }
    }
}

struct MarkdownInlineText: View {
    let content: [RichMarkdownInline]
    let sessionID: UUID
    private var style = MarkdownInlineStyle()
    /// 回答最外层的段落：超过 12 行、不带公式的切成 12 行一块（`ChunkedMarkdownTextKitSurface`）。
    private var allowsChunks = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(
        content: [RichMarkdownInline],
        sessionID: UUID,
        textStyle: UIFont.TextStyle = .body,
        fontWeight: UIFont.Weight = .regular,
        textColor: UIColor = .label
    ) {
        self.content = content
        self.sessionID = sessionID
        style = MarkdownInlineStyle(
            textStyle: .init(textStyle),
            weight: .init(fontWeight),
            tone: .init(textColor)
        )
    }

    var body: some View {
        Group {
            if allowsChunks, content.inlineMathFormulaCount == 0,
               content.estimatedUTF16Count <= RichTextRenderBudget.maxInlineAttributedUTF16,
               content.estimatedLineCount > ChunkedTextContainer.linesPerChunk {
                ChunkedMarkdownTextKitSurface(
                    content: content,
                    sessionID: sessionID,
                    style: style,
                    dynamicTypeSize: dynamicTypeSize
                )
            } else if content.estimatedUTF16Count
                    > RichTextRenderBudget.maxInlineAttributedUTF16
                || content.inlineMathFormulaCount
                    > RichTextRenderBudget.maxRichInlineMathFormulaCount {
                LongMarkdownInlineText(
                    content: content,
                    sessionID: sessionID,
                    style: style
                )
            } else if content.containsTextDecoration
                || content.containsSyntheticCJKBoldItalic(
                    inheritedBold: style.weight == .bold
                ) {
                CompactMarkdownTextKitSurface(
                    content: content,
                    sessionID: sessionID,
                    style: style,
                    dynamicTypeSize: dynamicTypeSize
                )
            } else {
                MarkdownInlineChunkText(
                    content: content,
                    sessionID: sessionID,
                    style: style,
                    dynamicTypeSize: dynamicTypeSize
                )
            }
        }
    }

    func chunkable(_ allowed: Bool) -> Self {
        var copy = self
        copy.allowsChunks = allowed
        return copy
    }

    func textStyle(_ textStyle: UIFont.TextStyle, weight: UIFont.Weight = .regular) -> Self {
        var copy = self
        copy.style.textStyle = .init(textStyle)
        copy.style.weight = .init(weight)
        return copy
    }

    func textColor(_ color: UIColor) -> Self {
        var copy = self
        copy.style.tone = .init(color)
        return copy
    }
}

/// A single unusually long paragraph must not fall back to plain text: that
/// used to discard emphasis, links, inline code and every formula after the
/// 16K safety threshold. TextKit keeps the parsed inline tree as one continuous
/// selectable document, while its bounded viewport defers expensive formula
/// images until their line fragments are actually visible.
private struct LongMarkdownInlineText: View {
    let content: [RichMarkdownInline]
    let sessionID: UUID
    let style: MarkdownInlineStyle

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.markdownInheritedForegroundColor) private var inheritedColor

    var body: some View {
        Group {
            if content.estimatedUTF16Count > 48_000
                || content.inlineMathFormulaCount > 256 {
                LazySegmentedMarkdownInlineText(
                    content: content,
                    sessionID: sessionID,
                    style: style,
                    dynamicTypeSize: dynamicTypeSize
                )
            } else {
                let key = MarkdownCacheKey(
                    content: content,
                    style: style,
                    dynamicTypeSize: dynamicTypeSize
                )
                let document = MarkdownAttributedCache.shared.document(
                    for: key,
                    sessionID: sessionID
                ) {
                    MarkdownInlineRenderer.document(
                        from: content,
                        style: style,
                        dynamicTypeSize: dynamicTypeSize
                    )
                }

                LongMarkdownTextKitView(
                    document: document,
                    documentKey: key,
                    mathFontSize: style.pointSize(
                        dynamicTypeSize: dynamicTypeSize
                    ),
                    mathColor: style.mathUIColor,
                    inheritedColor: inheritedColor,
                    lineSpacing: 3
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// TextKit can still allocate its complete line-fragment graph for one
/// pathological 100K paragraph or thousands of inline attachments. At that
/// tier, retain the full parsed tree but mount bounded rich chunks lazily in a
/// 420pt internal viewport. Chunk boundaries prefer whitespace and preserve
/// every style/math node; the message-level copy action still copies the exact
/// full Markdown source. A boundary can introduce one visual wrap in this
/// emergency tier, which is preferable to terminating the process.
private struct LazySegmentedMarkdownInlineText: View {
    private static let maximumHeight: CGFloat = 420

    let content: [RichMarkdownInline]
    let sessionID: UUID
    let style: MarkdownInlineStyle
    let dynamicTypeSize: DynamicTypeSize

    private var chunks: [[RichMarkdownInline]] {
        RichMarkdownInlineChunker.chunks(
            from: content,
            maximumUTF16: 4_096,
            maximumMathFormulas: 64
        )
    }

    var body: some View {
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(chunks.enumerated()), id: \.offset) { _, chunk in
                    Group {
                        if chunk.containsTextDecoration
                            || chunk.containsSyntheticCJKBoldItalic(
                                inheritedBold: style.weight == .bold
                            ) {
                            CompactMarkdownTextKitSurface(
                                content: chunk,
                                sessionID: sessionID,
                                style: style,
                                dynamicTypeSize: dynamicTypeSize
                            )
                        } else {
                            MarkdownInlineChunkText(
                                content: chunk,
                                sessionID: sessionID,
                                style: style,
                                dynamicTypeSize: dynamicTypeSize
                            )
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: Self.maximumHeight)
        .scrollIndicators(.visible)
        .accessibilityIdentifier("segmented-long-rich-markdown-text")
    }
}

private struct MarkdownInheritedForegroundColorKey: EnvironmentKey {
    static let defaultValue = Color.primary
}

private extension EnvironmentValues {
    var markdownInheritedForegroundColor: Color {
        get { self[MarkdownInheritedForegroundColorKey.self] }
        set { self[MarkdownInheritedForegroundColorKey.self] = newValue }
    }
}

/// A single 100K paragraph is a poor fit for one SwiftUI `Text`, while a stack
/// of 8K `Text` values inserts fake line breaks and breaks continuous selection.
/// TextKit 2 keeps one attributed document and a bounded, independently
/// scrollable viewport. Its viewport layout also means formula attachments are
/// rasterized only when TextKit asks to display them, not all at once.
private struct LongMarkdownTextKitView: UIViewRepresentable {
    private static let maximumHeight: CGFloat = 420

    let document: MarkdownInlineDocument
    let documentKey: MarkdownCacheKey
    let mathFontSize: CGFloat
    let mathColor: UIColor
    let inheritedColor: Color
    let lineSpacing: CGFloat

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> UITextView {
        let textView = UITextView(usingTextLayoutManager: true)
        textView.backgroundColor = .clear
        textView.isEditable = false
        textView.isSelectable = true
        textView.isScrollEnabled = true
        textView.alwaysBounceVertical = false
        textView.showsHorizontalScrollIndicator = false
        textView.showsVerticalScrollIndicator = true
        textView.scrollsToTop = false
        textView.contentInset = .zero
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        textView.textContainer.widthTracksTextView = true
        textView.textContainer.lineBreakMode = .byCharWrapping
        textView.adjustsFontForContentSizeCategory = true
        textView.dataDetectorTypes = []
        textView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textView.setContentHuggingPriority(.required, for: .vertical)
        textView.accessibilityIdentifier = "long-rich-markdown-text"
        // 第 86 条：文件链接点了打开文件夹，不交给系统。
        textView.delegate = MarkdownFileLinkDelegate.shared
        return textView
    }

    func updateUIView(_ textView: UITextView, context: Context) {
        let resolvedInheritedColor = UIColor(inheritedColor)
            .resolvedColor(with: textView.traitCollection)
        context.coordinator.apply(
            document,
            key: documentKey,
            mathFontSize: mathFontSize,
            mathColor: mathColor.resolvedColor(with: textView.traitCollection),
            inheritedColor: resolvedInheritedColor,
            lineSpacing: lineSpacing,
            to: textView
        )
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView textView: UITextView,
        context: Context
    ) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else {
            return nil
        }
        return CGSize(width: width, height: Self.maximumHeight)
    }

    @MainActor
    final class Coordinator {
        private var appliedKey: MarkdownCacheKey?
        private var appliedMathFontSize: CGFloat?
        private var appliedMathColorHash: Int?
        private var appliedInheritedColorHash: Int?
        private var appliedLineSpacing: CGFloat?

        @discardableResult
        func apply(
            _ document: MarkdownInlineDocument,
            key: MarkdownCacheKey,
            mathFontSize: CGFloat,
            mathColor: UIColor,
            inheritedColor: UIColor,
            lineSpacing: CGFloat,
            to textView: UITextView
        ) -> Bool {
            let mathColorHash = mathColor.resolvedColorHash
            let inheritedColorHash = inheritedColor.resolvedColorHash
            guard appliedKey != key
                    || appliedMathFontSize != mathFontSize
                    || appliedMathColorHash != mathColorHash
                    || appliedInheritedColorHash != inheritedColorHash
                    || appliedLineSpacing != lineSpacing else {
                return false
            }

            let selectedRange = textView.selectedRange
            let contentOffset = textView.contentOffset
            textView.attributedText = document.attributedString(
                mathFontSize: mathFontSize,
                mathColor: mathColor,
                inheritedColor: inheritedColor,
                lineSpacing: lineSpacing
            )
            let fullRange = NSRange(
                location: 0,
                length: textView.textStorage.length
            )
            textView.textStorage.enumerateAttribute(
                .attachment,
                in: fullRange
            ) { value, _, _ in
                (value as? LazyInlineMathTextAttachment)?.bind(to: textView)
            }
            // Assignment may have measured the document using lightweight
            // attachment estimates. A second viewport layout resolves only
            // the formulas that are actually visible, leaving distant ones
            // cheap until the user scrolls to them.
            textView.setNeedsLayout()
            if selectedRange.location != NSNotFound {
                let location = min(selectedRange.location, textView.textStorage.length)
                let length = min(
                    selectedRange.length,
                    textView.textStorage.length - location
                )
                textView.selectedRange = NSRange(location: location, length: length)
            }
            textView.setContentOffset(contentOffset, animated: false)

            appliedKey = key
            appliedMathFontSize = mathFontSize
            appliedMathColorHash = mathColorHash
            appliedInheritedColorHash = inheritedColorHash
            appliedLineSpacing = lineSpacing
            return true
        }
    }
}

/// SwiftUI `Text` preserves the synthetic CJK shear on physical devices but
/// silently collapses the fallback font's bold/heavy/black weights to the same
/// regular-looking glyphs. Keep the lightweight SwiftUI path for ordinary
/// short inline content; blocks containing CJK bold-italic runs or explicit
/// underline/strikethrough/highlight decoration or a size change (superscript,
/// subscript, small, big) use this non-scrolling TextKit surface.
/// Its concrete UIKit attributes preserve weight, rightward shear, both
/// decoration lines and the raised/lowered baseline on physical devices.
private struct CompactMarkdownTextKitSurface: View {
    let content: [RichMarkdownInline]
    let sessionID: UUID
    let style: MarkdownInlineStyle
    let dynamicTypeSize: DynamicTypeSize

    @Environment(\.markdownInheritedForegroundColor) private var inheritedColor

    var body: some View {
        let key = MarkdownCacheKey(
            content: content,
            style: style,
            dynamicTypeSize: dynamicTypeSize
        )
        let document = MarkdownAttributedCache.shared.document(
            for: key,
            sessionID: sessionID
        ) {
            MarkdownInlineRenderer.document(
                from: content,
                style: style,
                dynamicTypeSize: dynamicTypeSize
            )
        }

        CompactMarkdownTextKitView(
            document: document,
            documentKey: key,
            mathFontSize: style.pointSize(dynamicTypeSize: dynamicTypeSize),
            mathColor: style.mathUIColor,
            inheritedColor: inheritedColor,
            lineSpacing: 3
        )
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct CompactMarkdownTextKitView: UIViewRepresentable {
    let document: MarkdownInlineDocument
    let documentKey: MarkdownCacheKey
    let mathFontSize: CGFloat
    let mathColor: UIColor
    let inheritedColor: Color
    let lineSpacing: CGFloat

    func makeCoordinator() -> LongMarkdownTextKitView.Coordinator {
        LongMarkdownTextKitView.Coordinator()
    }

    func makeUIView(context: Context) -> UITextView {
        let textView = UITextView(usingTextLayoutManager: true)
        textView.backgroundColor = .clear
        textView.isEditable = false
        textView.isSelectable = true
        textView.isScrollEnabled = false
        textView.alwaysBounceVertical = false
        textView.showsHorizontalScrollIndicator = false
        textView.showsVerticalScrollIndicator = false
        textView.scrollsToTop = false
        textView.contentInset = .zero
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        textView.textContainer.widthTracksTextView = true
        textView.textContainer.lineBreakMode = .byCharWrapping
        textView.adjustsFontForContentSizeCategory = true
        textView.dataDetectorTypes = []
        textView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textView.setContentHuggingPriority(.required, for: .vertical)
        textView.accessibilityIdentifier = "compact-rich-markdown-text"
        // 第 86 条：文件链接点了打开文件夹，不交给系统。
        textView.delegate = MarkdownFileLinkDelegate.shared
        return textView
    }

    func updateUIView(_ textView: UITextView, context: Context) {
        let resolvedInheritedColor = UIColor(inheritedColor)
            .resolvedColor(with: textView.traitCollection)
        let didChange = context.coordinator.apply(
            document,
            key: documentKey,
            mathFontSize: mathFontSize,
            mathColor: mathColor.resolvedColor(with: textView.traitCollection),
            inheritedColor: resolvedInheritedColor,
            lineSpacing: lineSpacing,
            to: textView
        )
        if didChange {
            textView.invalidateIntrinsicContentSize()
        }
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView textView: UITextView,
        context: Context
    ) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else {
            return nil
        }
        let fittingSize = textView.sizeThatFits(CGSize(
            width: width,
            height: .greatestFiniteMagnitude
        ))
        return CGSize(
            width: width,
            height: max(1, ceil(fittingSize.height))
        )
    }
}

/// 第 43 条第二步（用户 10-14："直接16个12行"，"显示的还是走系统的框框"；10-17"一口气都做完"）：超过 12 行、
/// 不带公式的段落，按显示行切成 12 行一块，每块一个系统文字框（`ChunkedTextContainer`）。
/// 一整段用一个 SwiftUI `Text` 时只有一张图，露出一行也得整张留着、滑回来整段重画；切块以后图按块留、按块扔。
/// 只用于回答里最外层的段落（`markdownTopLevelBlock`）：列表、引用、表格里的不切，和准备阶段量高度时走同一条路。
private struct ChunkedMarkdownTextKitSurface: View {
    let content: [RichMarkdownInline]
    let sessionID: UUID
    let style: MarkdownInlineStyle
    let dynamicTypeSize: DynamicTypeSize

    @Environment(\.markdownInheritedForegroundColor) private var inheritedColor
    @Environment(\.preparedRowViewport) private var viewport
    @Environment(\.markdownBlockID) private var blockID

    var body: some View {
        let key = MarkdownCacheKey(content: content, style: style, dynamicTypeSize: dynamicTypeSize)
        let document = MarkdownAttributedCache.shared.document(for: key, sessionID: sessionID) {
            MarkdownInlineRenderer.document(from: content, style: style, dynamicTypeSize: dynamicTypeSize)
        }
        ChunkedMarkdownTextKitView(
            document: document, documentKey: key,
            mathFontSize: style.pointSize(dynamicTypeSize: dynamicTypeSize), mathColor: style.mathUIColor,
            inheritedColor: inheritedColor, viewport: viewport, blockID: blockID, sessionID: sessionID)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ChunkedMarkdownTextKitView: UIViewRepresentable {
    let document: MarkdownInlineDocument
    let documentKey: MarkdownCacheKey
    let mathFontSize: CGFloat
    let mathColor: UIColor
    let inheritedColor: Color
    let viewport: PreparedRowViewport?
    let blockID: UUID?
    let sessionID: UUID

    func makeUIView(context: Context) -> ChunkedTextContainer { ChunkedTextContainer(frame: .zero) }

    func updateUIView(_ container: ChunkedTextContainer, context: Context) {
        let inherited = UIColor(inheritedColor).resolvedColor(with: container.traitCollection)
        let math = mathColor.resolvedColor(with: container.traitCollection)
        let changed = container.configure(
            key: documentKey, colors: [inherited.resolvedColorHash, math.resolvedColorHash, Int(mathFontSize * 100)],
            viewport: viewport, blockID: blockID, sessionID: sessionID
        ) {
            document.attributedString(mathFontSize: mathFontSize, mathColor: math, inheritedColor: inherited, lineSpacing: 3)
        }
        if changed { container.invalidateIntrinsicContentSize() }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView container: ChunkedTextContainer, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        return CGSize(width: width, height: container.plan(for: width).height)
    }
}

/// 分块画的视图：长段落（`ChunkedTextContainer`）和 UIKit 表格（`MarkdownTableScrollView`）。画着图的块共用一个名额
/// （`DrawnChunkPool`），按块的身份登记给每个对话的预算（`MarkdownDrawBudget.container(for:)`，按实际画着的块记账）。
@MainActor
protocol ChunkedDrawing: AnyObject {
    var sessionID: UUID? { get }
    /// 画着图的块：第几块、离屏幕中线多远（窗口坐标；不在窗口里、不是正在看的对话算无穷远）、这次要不要护着（屏幕上的、提前准备的）。
    var drawnChunks: [(index: Int, distance: CGFloat, keep: Bool)] { get }
    func clearChunk(_ index: Int)
    /// 画着图的块估算的图的大小。
    var drawnBytes: Int { get }
    /// 清了图、框还留着的块有几个（按 `MarkdownDrawBudget.boxBytes` 记账）。
    var clearedCount: Int { get }
    /// 第二档：清掉图，框留着。`keepVisible`：屏幕上的不清（内存警告时）。
    func clearPictures(keepVisible: Bool)
    /// 按屏幕在哪重新决定画哪些块。
    func refresh()
}

/// 画着图的块共用一个名额（第 50 条，2026-10-21 用户："可以算进去 表格也按我说的分割 反正就16个框 满了就删"、
/// "就是表格也算进16个12行里面"、"这个12行不要让表格和正文混用一个框"）：长段落每 12 行一块、表格每 12 行一块，
/// 一块里只有一种；不管是哪段、哪张表，画着图的加起来最多 16 块，外加往滑动方向提前准备的 2 块，多了清掉离屏幕最远的块的图
/// （框留着，滑回来再画）。原来是每个长段落各自 16 + 2 块、表格不限块数（两屏以外清图）。
@MainActor
enum DrawnChunkPool {
    static let limit = 16
    static let prefetch = 2
    private static let owners = NSHashTable<AnyObject>.weakObjects()

    static func add(_ owner: any ChunkedDrawing) { owners.add(owner) }

    /// 有块画上以后调：超过名额就清掉离屏幕最远、这次不用护着的块。
    static func enforce() {
        var total = 0
        var candidates: [(owner: any ChunkedDrawing, index: Int, distance: CGFloat)] = []
        for case let owner as any ChunkedDrawing in owners.allObjects {
            for chunk in owner.drawnChunks {
                total += 1
                if !chunk.keep { candidates.append((owner, chunk.index, chunk.distance)) }
            }
        }
        let excess = total - limit - prefetch
        guard excess > 0 else { return }
        for item in candidates.sorted(by: { $0.distance > $1.distance }).prefix(excess) { item.owner.clearChunk(item.index) }
    }

    /// 窗口坐标里离屏幕中线多远。
    static func distance(of frame: CGRect, in view: UIView, sessionID: UUID?) -> CGFloat {
        guard let window = view.window, MarkdownDrawBudget.isCurrent(sessionID) else { return .infinity }
        return abs(view.convert(frame, to: window).midY - window.bounds.midY)
    }

    #if DEBUG
    /// 回归看：现在全 App 画着图的块一共几个。
    static var regressionDrawnCount: Int {
        owners.allObjects.reduce(0) { $0 + (($1 as? any ChunkedDrawing)?.drawnChunks.count ?? 0) }
    }
    #endif
}

/// 一个长段落：整段在后台排版（TextKit 2，和系统文字框同一套），按显示行每 12 行切一块，记下每块是哪几个字、在哪、多高；
/// 每块一个系统文字框，放在整段排版里它该在的位置上，所以和一整个框显示的位置一样（2026-10-11 实验 721 块高度全对上）。
/// 三档，和段这一级一样：
/// 1. 屏幕上的块当场建好；往滑动方向提前准备 2 块（一次只建一块）；画着图的块和表格的块共用名额（`DrawnChunkPool`，
///    最多 16 + 2 块），多了清掉最远的图；
/// 2. 清了图的块框留着、藏起来，回来时要求重画；
/// 3. 留着的框超过 `MarkdownDrawBudget.boxLimit` 个，最远的拆掉，只剩上面记的位置和高度。
/// 选字到块边界会停（每块一个框）。
@MainActor
private final class ChunkedTextContainer: UIView, PreparedRowViewportObserver, ChunkedDrawing {
    static let linesPerChunk = 12

    struct Chunk { let range: NSRange; let y: CGFloat; let height: CGFloat }
    struct Plan { let width: CGFloat; let chunks: [Chunk]; let height: CGFloat }

    private var text = NSAttributedString()
    private var appliedKey: MarkdownCacheKey?
    private var appliedColors: [Int] = []
    private var plans: [Plan] = []
    private var laidWidth: CGFloat = 0
    private(set) var views: [Int: UITextView] = [:]
    private(set) var cleared: Set<Int> = []
    private var lastVisibleMid: CGFloat?
    private var direction: CGFloat = -1
    private weak var viewport: PreparedRowViewport?
    private var blockID: UUID?
    /// 哪个对话的。不是正在看的对话就不建块、不重画（它藏在后面，跟着出字滑动时会画了又清），切回来时再刷新。
    private(set) var sessionID: UUID?
    /// 上一次 `refresh` 时屏幕上的和提前准备的块：名额满了也不清。
    private var kept: Set<Int> = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        accessibilityIdentifier = "chunked-rich-markdown-text"
        DrawnChunkPool.add(self)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 内容或颜色变了才重排、重建。返回有没有变。
    func configure(key: MarkdownCacheKey, colors: [Int], viewport: PreparedRowViewport?, blockID: UUID?, sessionID: UUID,
                   makeText: () -> NSAttributedString) -> Bool {
        self.sessionID = sessionID
        if viewport !== self.viewport {
            self.viewport?.remove(self)
            self.viewport = viewport
            viewport?.observe(self)
        }
        if let blockID, blockID != self.blockID {
            self.blockID = blockID
            MarkdownDrawBudget.register(self, id: blockID)
        }
        guard key != appliedKey || colors != appliedColors else { return false }
        appliedKey = key
        appliedColors = colors
        text = makeText()
        plans = []
        removeAllChunks()
        setNeedsLayout()
        return true
    }

    func plan(for width: CGFloat) -> Plan {
        if let plan = plans.first(where: { $0.width == width }) { return plan }
        let plan = Self.makePlan(text, width: width)
        plans.append(plan)
        if plans.count > 2 { plans.removeFirst() }
        return plan
    }

    /// 后台排版一遍，取每一行从第几个字开始、在哪；每 12 行一块。整段高度往上取整，和系统文字框量出来的一样。
    static func makePlan(_ text: NSAttributedString, width: CGFloat) -> Plan {
        let storage = NSTextContentStorage()
        let manager = NSTextLayoutManager()
        storage.addTextLayoutManager(manager)
        let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.lineBreakMode = .byCharWrapping
        manager.textContainer = container
        storage.attributedString = text
        var lines: [(start: Int, y: CGFloat)] = []
        manager.enumerateTextLayoutFragments(from: manager.documentRange.location, options: [.ensuresLayout]) { fragment in
            let base = storage.offset(from: storage.documentRange.location, to: fragment.rangeInElement.location)
            let top = fragment.layoutFragmentFrame.minY
            for line in fragment.textLineFragments where line.characterRange.length > 0 || lines.isEmpty {
                lines.append((base + line.characterRange.location, top + line.typographicBounds.minY))
            }
            return true
        }
        let height = max(1, ceil(manager.usageBoundsForTextContainer.height))
        var chunks: [Chunk] = []
        var index = 0
        while index < lines.count {
            let next = min(lines.count, index + linesPerChunk)
            let start = lines[index].start, end = next < lines.count ? lines[next].start : text.length
            let y = index == 0 ? 0 : lines[index].y
            let bottom = next < lines.count ? lines[next].y : height
            chunks.append(Chunk(range: NSRange(location: start, length: max(0, end - start)), y: y, height: max(1, bottom - y)))
            index = next
        }
        if chunks.isEmpty { chunks = [Chunk(range: NSRange(location: 0, length: text.length), y: 0, height: height)] }
        return Plan(width: width, chunks: chunks, height: height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0 else { return }
        if bounds.width != laidWidth {
            removeAllChunks()
            laidWidth = bounds.width
        }
        refresh()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { refresh() }
    }

    func preparedRowViewportDidChange(_ viewport: PreparedRowViewport) { refresh() }

    private var visibleRect: CGRect? {
        guard window != nil else { return nil }
        guard let scroll = viewport?.scrollView else { return bounds }
        return convert(scroll.bounds, from: scroll)
    }

    private func indexes(_ low: CGFloat, _ high: CGFloat, _ plan: Plan) -> [Int] {
        var lo = 0, hi = plan.chunks.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if plan.chunks[mid].y + plan.chunks[mid].height <= low { lo = mid + 1 } else { hi = mid }
        }
        var out: [Int] = []
        while lo < plan.chunks.count, plan.chunks[lo].y < high { out.append(lo); lo += 1 }
        return out
    }

    /// 按屏幕在哪建块、提前准备、清图、拆框。滑动时由行的视口通知调用。
    func refresh() {
        guard laidWidth > 0, MarkdownDrawBudget.isCurrent(sessionID), let visible = visibleRect else { return }
        let plan = self.plan(for: laidWidth)
        if let mid = lastVisibleMid, abs(visible.midY - mid) > 1 { direction = visible.midY > mid ? 1 : -1 }
        lastVisibleMid = visible.midY
        let shown = indexes(visible.minY, visible.maxY, plan)
        var drew = false
        for index in shown where ensure(index, plan) { drew = true }
        let aheadRange = direction > 0 ? (visible.maxY, visible.maxY + visible.height)
                                       : (visible.minY - visible.height, visible.minY)
        var ahead = indexes(aheadRange.0, aheadRange.1, plan).filter { !shown.contains($0) }
        if direction < 0 { ahead.reverse() }
        ahead = Array(ahead.prefix(DrawnChunkPool.prefetch))
        if let index = ahead.first(where: { views[$0] == nil || cleared.contains($0) }), ensure(index, plan) { drew = true }

        let keep = Set(shown).union(ahead)
        kept = keep
        if drew { DrawnChunkPool.enforce() }
        let center = visible.midY
        func distance(_ index: Int) -> CGFloat { abs(plan.chunks[index].y + plan.chunks[index].height / 2 - center) }
        if views.count > MarkdownDrawBudget.boxLimit {
            let order = views.keys.filter { !keep.contains($0) }.sorted { distance($0) > distance($1) }
            for index in order.prefix(views.count - MarkdownDrawBudget.boxLimit) {
                views.removeValue(forKey: index)?.removeFromSuperview()
                cleared.remove(index)
            }
        }
    }

    /// 建好或重画这一块；返回这次有没有画（本来就画着的不算）。
    @discardableResult
    private func ensure(_ index: Int, _ plan: Plan) -> Bool {
        if let view = views[index] {
            guard cleared.remove(index) != nil else { return false }
            view.isHidden = false
            Self.redraw(view.layer)
            return true
        }
        let chunk = plan.chunks[index]
        let view = UITextView(usingTextLayoutManager: true)
        view.backgroundColor = .clear
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = false
        view.scrollsToTop = false
        view.delegate = MarkdownFileLinkDelegate.shared
        view.contentInset = .zero
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.textContainer.lineBreakMode = .byCharWrapping
        view.dataDetectorTypes = []
        // 字形出头（重音、斜体）不在块边上被裁掉。
        view.clipsToBounds = false
        view.accessibilityIdentifier = "chunked-rich-markdown-text-chunk"
        view.attributedText = text.attributedSubstring(from: chunk.range)
        view.frame = CGRect(x: 0, y: chunk.y, width: laidWidth, height: chunk.height)
        addSubview(view)
        views[index] = view
        return true
    }

    func clearChunk(_ index: Int) {
        guard let view = views[index], cleared.insert(index).inserted else { return }
        view.isHidden = true
        Self.clear(view.layer)
    }

    var drawnChunks: [(index: Int, distance: CGFloat, keep: Bool)] {
        guard laidWidth > 0 else { return [] }
        let layout = self.plan(for: laidWidth)
        return views.keys.filter { !cleared.contains($0) && $0 < layout.chunks.count }.map { index in
            let chunk = layout.chunks[index]
            let frame = CGRect(x: 0, y: chunk.y, width: laidWidth, height: chunk.height)
            return (index, DrawnChunkPool.distance(of: frame, in: self, sessionID: sessionID), kept.contains(index))
        }
    }

    var clearedCount: Int { cleared.count }

    /// 第二档：清掉图，框留着。`keepVisible`：屏幕上的不清（内存警告时）。
    func clearPictures(keepVisible: Bool) {
        let layout = laidWidth > 0 ? self.plan(for: laidWidth) : nil
        let visible = keepVisible ? visibleRect : nil
        for index in views.keys where !cleared.contains(index) {
            if let visible, let layout, layout.chunks[index].y < visible.maxY,
               layout.chunks[index].y + layout.chunks[index].height > visible.minY { continue }
            clearChunk(index)
        }
    }

    /// 画着图的块估算的图的大小。
    var drawnBytes: Int {
        guard laidWidth > 0 else { return 0 }
        let layout = self.plan(for: laidWidth)
        let scale = window?.screen.scale ?? traitCollection.displayScale
        let area = views.keys.filter { !cleared.contains($0) }.reduce(CGFloat(0)) { $0 + layout.chunks[$1].height }
        return Int(area * laidWidth * scale * scale * 4)
    }

    private func removeAllChunks() {
        for view in views.values { view.removeFromSuperview() }
        views = [:]
        cleared = []
    }

    private static func clear(_ layer: CALayer) {
        layer.contents = nil
        layer.sublayers?.forEach(clear)
    }

    private static func redraw(_ layer: CALayer) {
        layer.setNeedsDisplay()
        layer.sublayers?.forEach(redraw)
    }
}

private struct MarkdownBlockIDKey: EnvironmentKey {
    static let defaultValue: UUID? = nil
}

/// 回答里最外层的块（不是列表、引用、表格里面的）。只有这里的长段落切块；准备阶段量高度时也要设。
private struct MarkdownTopLevelBlockKey: EnvironmentKey {
    static let defaultValue = false
}

/// 尾巴里正在写的块：`BoundedMarkdownStack` 不换懒加载竖排（第 50 条，10-19）。
private struct MarkdownEagerStacksKey: EnvironmentKey {
    static let defaultValue = false
}

private extension EnvironmentValues {
    var markdownBlockID: UUID? {
        get { self[MarkdownBlockIDKey.self] }
        set { self[MarkdownBlockIDKey.self] = newValue }
    }

    var markdownTopLevelBlock: Bool {
        get { self[MarkdownTopLevelBlockKey.self] }
        set { self[MarkdownTopLevelBlockKey.self] = newValue }
    }

    var markdownEagerStacks: Bool {
        get { self[MarkdownEagerStacksKey.self] }
        set { self[MarkdownEagerStacksKey.self] = newValue }
    }
}

private extension Array where Element == RichMarkdownInline {
    /// 大概几行（手机宽度上中文约 17 字一行、西文约 42 字一行，换行另算），只用来决定要不要切块；切的时候按真排版。
    var estimatedLineCount: Int {
        var wide = 0, narrow = 0, breaks = 0
        func visit(_ items: [RichMarkdownInline]) {
            for item in items {
                switch item {
                case let .text(text), let .code(text), let .html(text):
                    for scalar in text.unicodeScalars {
                        switch scalar.value {
                        case 0x1100...0x11FF, 0x2E80...0xA4CF, 0xAC00...0xD7AF, 0xF900...0xFAFF, 0xFE30...0xFE4F,
                             0xFF00...0xFF60, 0xFFE0...0xFFE6, 0x20000...0x3FFFD: wide += 1
                        default: narrow += 1
                        }
                    }
                case .lineBreak: breaks += 1
                case .softBreak: narrow += 1
                case let .emphasis(children), let .strong(children), let .underline(children),
                     let .strikethrough(children), let .highlight(children), let .scaled(_, children),
                     let .ruby(children, _):
                    visit(children)
                case let .link(_, _, children): visit(children)
                case let .image(_, _, alt): visit(alt)
                case .math: narrow += 4
                }
            }
        }
        visit(self)
        return wide / 17 + narrow / 42 + breaks
    }
}

private struct MarkdownInlineChunkText: View {
    let content: [RichMarkdownInline]
    let sessionID: UUID
    let style: MarkdownInlineStyle
    let dynamicTypeSize: DynamicTypeSize
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let key = MarkdownCacheKey(
            content: content,
            style: style,
            dynamicTypeSize: dynamicTypeSize
        )
        let document = MarkdownAttributedCache.shared.document(
            for: key,
            sessionID: sessionID
        ) {
            MarkdownInlineRenderer.document(
                from: content,
                style: style,
                dynamicTypeSize: dynamicTypeSize
            )
        }
        document.text(
            mathFontSize: style.pointSize(dynamicTypeSize: dynamicTypeSize),
            mathColor: style.mathUIColor.resolvedColor(with: UITraitCollection(
                userInterfaceStyle: colorScheme == .dark ? .dark : .light
            ))
        )
    }
}

@MainActor
enum RichTextCacheCoordinator {
    static func removeSession(_ id: UUID) {
        CompletedMarkdownPresentationCache.removeSession(id)
        MarkdownAttributedCache.shared.clearSession(id)
        PresentationArchiveStore.shared.removeSession(id)
        let lease = CompletedMarkdownPresentationCache.sessionEpoch(id)
        Task {
            await PresentationArchiveStore.shared.flush()
            CompletedMarkdownPresentationCache.finishRemovingSession(id, lease: lease)
        }
    }

    static func clearAll() {
        CompletedMarkdownPresentationCache.clear()
        MarkdownBlockMeasurementCache.clear()
        StreamingMarkdownSnapshotCache.shared.clear()
        MarkdownParseCache.shared.clear()
        MarkdownAttributedCache.shared.clearAll()
        FormulaRenderCoordinator.clear()
        ChatImagePresentationCache.shared.clear()
        ConversationRowHeightCache.clear()
        PreparedCodeHighlightCache.clear()
        Task { await CodeSyntaxHighlighter.shared.clear() }
    }
}

private struct MarkdownMathBlock: View {
    let math: RichMarkdownMath
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @ScaledMetric(relativeTo: .body) private var fontSize: CGFloat = 19
    @State private var rendered: BlockMathRenderer.Rendered?
    @State private var resolvedRequest: FormulaRenderRequest?

    private var rawSource: String {
        math.source.isEmpty ? (math.latex.isEmpty ? " " : math.latex) : math.source
    }

    var body: some View {
        let color = UIColor.label.resolvedColor(with: UITraitCollection(
            userInterfaceStyle: colorScheme == .dark ? .dark : .light
        ))
        let request = FormulaRenderRequest(
            source: math.latex, fontSize: fontSize, color: color,
            scale: displayScale, display: true
        )
        // Reuse the last surface only for the SAME source while a theme/size changes.
        // Content from another formula must never be shown under a new source.
        let current = BlockMathRenderer.cached(request: request)
            ?? (resolvedRequest?.source == request.source ? rendered : nil)
        let knownSize = BlockMathRenderer.cachedSize(request: request)
        Group {
            if let current {
                GeometryReader { proxy in
                    let picture = Image(uiImage: current.image)
                        .resizable().interpolation(.high)
                        .frame(width: current.size.width, height: current.size.height)
                        .accessibilityLabel(rawSource)
                    if current.size.width + 24 <= proxy.size.width {
                        picture.padding(.vertical, 12).frame(maxWidth: .infinity)
                    } else {
                        ScrollView(.horizontal, showsIndicators: true) {
                            picture.padding(.horizontal, 12).padding(.vertical, 12)
                        }
                    }
                }
                .frame(height: current.size.height + 24)
            } else if rawSource.utf16.count > RichTextRenderBudget.maxInlineAttributedUTF16 {
                LargePlainTextKitView(
                    text: rawSource, font: .monospacedSystemFont(ofSize: 16, weight: .regular),
                    color: .label, maximumHeight: 240
                ).padding(12)
            } else {
                ScrollView(.horizontal, showsIndicators: true) {
                    Text(rawSource).font(.body.monospaced())
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: true, vertical: false).padding(12)
                }
                .frame(height: knownSize.map { $0.height + 24 })
                .clipped()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: request) {
            let value = await BlockMathRenderer.render(request: request)
            guard !Task.isCancelled else { return }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                rendered = value
                resolvedRequest = request
            }
        }
        .overlay(alignment: .topTrailing) {
            CopyFeedbackButton(accessibilityLabel: "复制公式") {
                AppClipboard.copy(rawSource)
            }
        }
    }
}

@MainActor
private enum PreparedCodeHighlightCache {
    struct Key: Hashable { let code: String; let language: String?; let dark: Bool }
    private static var values: [Key: AttributedString] = [:]
    private static var order: [Key] = []
    private static var characters = 0
    private static var generation = 0

    static func value(code: String, language: String?, dark: Bool) -> AttributedString? {
        values[Key(code: code, language: language, dark: dark)]
    }

    static func prepare(code: String, language: String?, dark: Bool) async -> AttributedString? {
        guard code.utf16.count <= CodeSyntaxHighlighter.maximumUTF16 else { return nil }
        let key = Key(code: code, language: language, dark: dark)
        if let value = values[key] { return value }
        let lease = generation
        let spans = await CodeSyntaxHighlighter.shared.spans(code: code, language: language)
        guard !Task.isCancelled, generation == lease else { return nil }
        if let value = values[key] { return value }
        let value = MarkdownCodeBlock.attributed(code: code, spans: spans, dark: dark)
        while !order.isEmpty && (order.count >= 128 || characters + code.utf16.count > 262_144) {
            let removed = order.removeFirst()
            values.removeValue(forKey: removed); characters -= removed.code.utf16.count
        }
        values[key] = value; order.append(key); characters += code.utf16.count
        return value
    }

    /// 流式代码框最近一次上好的颜色（只留一份）。正式代码框刚换上、自己的整体检测还没回来时，
    /// 若它的代码以这段为开头，就先沿用这些颜色，不让颜色闪掉。
    struct StreamingHandoff { let language: String?; let dark: Bool; let prefix: String; let value: AttributedString }
    private(set) static var streamingHandoff: StreamingHandoff?

    static func noteStreaming(_ handoff: StreamingHandoff) { streamingHandoff = handoff }

    static func handoff(code: String, language: String?, dark: Bool) -> AttributedString? {
        guard let handoff = streamingHandoff, handoff.language == language, handoff.dark == dark,
              !handoff.prefix.isEmpty,
              LargePlainTextKitView.Coordinator.hasUTF8Prefix(code, handoff.prefix) else { return nil }
        let source = code as NSString
        let colored = (handoff.prefix as NSString).length
        var value = handoff.value
        if colored < source.length { value.append(AttributedString(source.substring(from: colored))) }
        return value
    }

    static func clear() { values = [:]; order = []; characters = 0; generation += 1; streamingHandoff = nil }
}

/// 代码区（第 50 条，2026-10-18，用户："代码块已经输出的就不用管了"、"代码块不能选择复制就太傻逼了"）：系统文字框。
/// - 新字只往后追加，已经排好的行不重排。原来是整块一个 SwiftUI `Text`，每出一个字整块重量。
/// - 不折行，超长行左右滑。第 206 条（2026-11-16，用户真机上手指滑不动："就仿照表格搞就行"）起照表格的做法：外面一层自己管的
///   横向滚动框（`CodeScrollView`），可滚宽度由我们给——自己量最长那一行（只量新来的，见 `Coordinator.measure`）；
///   里面的文字框不自己滚。原来让文字框自己滚，它的可滚宽度在聊天列表里没算出来（等于框宽），系统认为没得滚。
///   下面一条细滑动条、两边渐隐和表格共用一份（`HorizontalScrollHint`）。上下滑交给外层聊天列表（内容高度等于框高）。
/// - 高度不量：由 `MarkdownCodeBlock.contentHeight` 按行数算，每行固定行高，和左边行号逐行对齐；框再多出底下放滑动条的一截。
/// - 能选字，选区跨任意行。
/// - 颜色只改颜色：上好色的那一段变长时只给新的一截上色；颜色来源换了（写完整体校准、深浅色切换）整段重上一次。
private struct CodeTextKitView: UIViewRepresentable {
    /// 显示的代码：末尾那个换行已去掉，空代码是一个空格。
    let text: String
    /// 开头上好色的一段（流式逐行上色，或整体检测的结果），覆盖前 `coloredUTF16` 个 UTF-16。
    let colors: AttributedString?
    let coloredUTF16: Int
    /// 颜色来源（逐行上色 / 整体检测，深色 / 浅色），变了就整段重上。
    let colorKey: Int
    let fontSize: CGFloat
    /// 代码文字的高度（按行数算）；框比它多出底下 `HorizontalScrollHint.space`。
    let height: CGFloat

    static func font(size: CGFloat) -> UIFont { .monospacedSystemFont(ofSize: size, weight: .regular) }
    /// 最长那一行后面再留的空（原来是文字框右边的内边距）。
    static let trailingSpace: CGFloat = 16

    func makeUIView(context: Context) -> CodeScrollView {
        #if DEBUG
        RichBlockCounters.codeViews += 1
        #endif
        return CodeScrollView()
    }

    func updateUIView(_ view: CodeScrollView, context: Context) {
        context.coordinator.apply(self, to: view)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: CodeScrollView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 0, height: height + HorizontalScrollHint.space)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor
    final class Coordinator {
        private var shown = ""
        private var shownFontSize: CGFloat = 0
        private var colored = 0
        private var shownColorKey = 0
        /// 量宽度（第 206 条）：写完的行里最宽的；最后一行（可能还在长）的字、宽度、带没带制表符。
        private var widestLine: CGFloat = 0
        private var lastLine = ""
        private var lastLineWidth: CGFloat = 0
        private var lastLineHasTab = false

        func apply(_ input: CodeTextKitView, to scroll: CodeScrollView) {
            let view = scroll.textView
            let storage = view.textStorage
            let font = CodeTextKitView.font(size: input.fontSize)
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 4
            paragraph.minimumLineHeight = font.lineHeight
            paragraph.maximumLineHeight = font.lineHeight
            paragraph.lineBreakMode = .byClipping
            let base: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: paragraph, .foregroundColor: UIColor.label]
            if input.fontSize != shownFontSize || !input.text.utf8.starts(with: shown.utf8) {
                view.attributedText = NSAttributedString(string: input.text, attributes: base)
                shown = input.text
                shownFontSize = input.fontSize
                colored = 0
                widestLine = 0
                lastLine = ""
                lastLineWidth = 0
                lastLineHasTab = false
                measure(appended: input.text, attributes: base)
            } else if input.text.utf8.count > shown.utf8.count {
                let suffix = String(decoding: input.text.utf8.dropFirst(shown.utf8.count), as: UTF8.self)
                storage.append(NSAttributedString(string: suffix, attributes: base))
                shown = input.text
                measure(appended: suffix, attributes: base)
            }
            scroll.setText(width: ceil(max(widestLine, lastLineWidth)) + CodeTextKitView.trailingSpace, height: input.height)
            if input.colorKey != shownColorKey {
                if colored > 0 {
                    storage.addAttribute(.foregroundColor, value: UIColor.label,
                                         range: NSRange(location: 0, length: min(colored, storage.length)))
                }
                colored = 0
                shownColorKey = input.colorKey
            }
            let target = min(input.coloredUTF16, storage.length)
            guard target > colored, let colors = input.colors,
                  let painted = try? NSAttributedString(colors, including: \.uiKit) else { return }
            let end = min(target, painted.length)
            guard end > colored else { return }
            storage.beginEditing()
            painted.enumerateAttribute(.foregroundColor, in: NSRange(location: colored, length: end - colored)) { value, range, _ in
                storage.addAttribute(.foregroundColor, value: (value as? UIColor) ?? UIColor.label, range: range)
            }
            storage.endEditing()
            colored = end
        }

        /// 只量新来的那段（第 206 条；技术原则一"只算新的"）：写完的行量完记下最宽的，最后一行接着往上加。
        /// 等宽字一段段的宽度可以相加；带制表符的行（制表符多宽看前面排到哪）整行重量。
        private func measure(appended: String, attributes: [NSAttributedString.Key: Any]) {
            func width(_ text: String) -> CGFloat {
                text.isEmpty ? 0 : (text as NSString).size(withAttributes: attributes).width
            }
            for (index, piece) in appended.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
                if index > 0 {
                    widestLine = max(widestLine, lastLineWidth)
                    lastLine = ""
                    lastLineWidth = 0
                    lastLineHasTab = false
                }
                guard !piece.isEmpty else { continue }
                let text = String(piece)
                lastLine += text
                lastLineHasTab = lastLineHasTab || text.contains("\t")
                lastLineWidth = lastLineHasTab ? width(lastLine) : lastLineWidth + width(text)
            }
        }
    }
}

/// 代码区外面那层横向滚动框（第 206 条，照 `MarkdownTableScrollView`）：可滚宽度由我们给（最长那一行），不交给文字框自己算；
/// 内容高度等于框高，上下滑交给外层聊天列表。里面的文字框（`CodeTextView`）宽度撑到最长那一行，不自己滚。
private final class CodeScrollView: UIScrollView {
    let textView = CodeTextView(usingTextLayoutManager: true)
    private let hint = HorizontalScrollHint()
    private var textWidth: CGFloat = 0
    private var textHeight: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        alwaysBounceVertical = false
        alwaysBounceHorizontal = false
        scrollsToTop = false
        backgroundColor = .clear
        textView.isEditable = false
        textView.isSelectable = true
        // 第 157 条：长按选字时出的菜单和长按消息一样（"选择"）。
        textView.delegate = MarkdownFileLinkDelegate.shared
        textView.isScrollEnabled = false
        textView.backgroundColor = .clear
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        textView.textContainer.widthTracksTextView = false
        textView.textContainer.heightTracksTextView = false
        textView.textContainer.size = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer.lineBreakMode = .byClipping
        textView.scrollsToTop = false
        textView.adjustsFontForContentSizeCategory = false
        addSubview(textView)
        hint.install(in: self)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 最长那一行要多宽（已加上后面留的空）、代码文字多高；变了才重新摆。
    func setText(width: CGFloat, height: CGFloat) {
        guard abs(width - textWidth) > 0.5 || abs(height - textHeight) > 0.5 else { return }
        textWidth = width
        textHeight = height
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = max(textWidth, bounds.width)
        let frame = CGRect(x: 0, y: 0, width: width, height: textHeight)
        if textView.frame != frame { textView.frame = frame }
        let size = CGSize(width: width, height: bounds.height)
        if contentSize != size {
            contentSize = size
            let maxX = max(0, width - bounds.width)
            if contentOffset.x > maxX { contentOffset.x = maxX }
        }
        isScrollEnabled = width > bounds.width + 0.5
        hint.update(in: self, barY: textHeight + 4)
    }
}

/// 代码区的系统文字框（第 206 条起不自己滚，由外面的 `CodeScrollView` 左右滑）。压力探针按这个类名找它（`RichStressProbe`）。
private final class CodeTextView: UITextView {}

private struct MarkdownCodeBlock: View {
    let language: String?
    let code: String
    /// 流式尾部里还在长的代码框（2026-10-02）：不做整体检测，颜色由 `streamingColors` 给出。
    var isStreaming = false
    var streamingColors: StreamingCodeColors? = nil
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appThemeStyle) private var theme
    @ScaledMetric(relativeTo: .callout) private var codeFontSize: CGFloat = 14
    @State private var highlighted: AttributedString?
    @State private var resolvedRequest: HighlightRequest?

    private struct HighlightRequest: Hashable {
        let code: String
        let language: String?
        let dark: Bool
    }

    private var request: HighlightRequest {
        .init(code: code, language: language, dark: colorScheme == .dark)
    }

    /// 解析出来的代码以换行结尾，那个换行后面没有内容：显示、行号、高度都不把它算成一行
    ///（2026-10-03 修"每个代码框末尾多一行空行号"）。复制仍按原文。
    private var displayedCode: AttributedString {
        var value = colorizedCode
        if code.last?.isNewline == true, !value.characters.isEmpty { value.characters.removeLast() }
        return value.characters.isEmpty ? AttributedString(" ") : value
    }

    /// 回归副本里 `AnswerPathAB.codeInText` 退回整块一个 SwiftUI `Text`（第 50 条，2026-10-18）。
    static let codeInTextView = true

    /// 代码区系统文字框显示的字：末尾那个换行不显示，空代码显示一个空格。
    private var displayedText: String {
        let trimmed = code.last?.isNewline == true ? String(code.dropLast()) : code
        return trimmed.isEmpty ? " " : trimmed
    }

    /// 代码区系统文字框的颜色：哪一段上好了色、颜色从哪来（换来源就整段重上）。
    private var codeColors: (value: AttributedString?, utf16Count: Int, key: Int) {
        let dark = colorScheme == .dark ? 1 : 0
        if isStreaming {
            guard let colors = streamingColors, colors.utf16Count > 0 else { return (nil, 0, 2 + dark) }
            return (colors.value, colors.utf16Count, 2 + dark)
        }
        let length = (code as NSString).length
        if resolvedRequest == request, let highlighted { return (highlighted, length, 6 + dark) }
        if let cached = PreparedCodeHighlightCache.value(code: code, language: language, dark: dark == 1) {
            return (cached, length, 6 + dark)
        }
        // 出字时逐行上的色先接着用，整体检测回来（上面那支）换来源、整段重上一次。
        if let handoff = PreparedCodeHighlightCache.handoff(code: code, language: language, dark: dark == 1) {
            return (handoff, length, 4 + dark)
        }
        return (nil, 0, 8 + dark)
    }

    private var colorizedCode: AttributedString {
        if isStreaming {
            let source = code as NSString
            guard let colors = streamingColors, colors.utf16Count > 0, colors.utf16Count <= source.length else {
                return AttributedString(code.isEmpty ? " " : code)
            }
            var value = colors.value
            if colors.utf16Count < source.length { value.append(AttributedString(source.substring(from: colors.utf16Count))) }
            return value
        }
        if resolvedRequest == request, let highlighted { return highlighted }
        if let cached = PreparedCodeHighlightCache.value(code: code, language: language, dark: colorScheme == .dark) { return cached }
        if let handoff = PreparedCodeHighlightCache.handoff(code: code, language: language, dark: colorScheme == .dark) {
            return handoff
        }
        return AttributedString(code.isEmpty ? " " : code)
    }

    // Literal code and its gutter share the same unwrapped line metrics.
    static func lineCount(_ code: String) -> Int {
        let count = code.reduce(1) { $1.isNewline ? $0 + 1 : $0 }
        return code.last?.isNewline == true ? max(1, count - 1) : count
    }

    static func contentHeight(code: String, fontSize: CGFloat) -> CGFloat {
        let lines = lineCount(code)
        let lineHeight = UIFont.monospacedSystemFont(ofSize: fontSize, weight: .regular).lineHeight
        return ceil(CGFloat(lines) * lineHeight + CGFloat(lines - 1) * 4)
    }

    /// 代码块按完整内容展开，不再截成 360pt 的上下滚动视口。
    ///
    /// 早先这里返回 `min(360, 高度 + 32)`，于是任何超过约 360pt 的代码块都
    /// 只能在一个内部小窗口里上下滚。用户明确要求完整显示，所以视口高度就是
    /// 内容高度本身；长代码仍由 `usesLargeViewport` 交给 TextKit 渲染并保留
    /// 左右滚动，但纵向不再截断。
    static func viewportHeight(code: String, fontSize: CGFloat) -> CGFloat {
        contentHeight(code: code, fontSize: fontSize) + 32
    }

    private var usesLargeViewport: Bool {
        code.utf16.count > RichTextRenderBudget.maxInlineAttributedUTF16 || Self.lineCount(code) > 400
    }

    private var lineNumbers: String { (1...Self.lineCount(code)).map(String.init).joined(separator: "\n") }

    private var languageLabel: String {
        let label = language?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let names = ["python": "Python", "py": "Python", "swift": "Swift", "js": "JavaScript",
            "javascript": "JavaScript", "ts": "TypeScript", "typescript": "TypeScript", "json": "JSON",
            "html": "HTML", "css": "CSS", "sql": "SQL", "bash": "Bash", "sh": "Shell",
            "shell": "Shell", "yaml": "YAML", "yml": "YAML", "cpp": "C++", "c++": "C++",
            "c": "C", "csharp": "C#", "cs": "C#", "java": "Java", "kotlin": "Kotlin",
            "go": "Go", "rust": "Rust", "ruby": "Ruby"]
        return label.isEmpty ? "代码" : names[label.lowercased()] ?? label
    }

    private var isDark: Bool { colorScheme == .dark }
    /// 10-23 第三轮：代码框的底色跟配色走（原来是编辑器那种偏蓝的灰，标签上一道蓝线、蓝图标，米黄配色里很扎眼）。
    /// 上色的颜色（关键字、字符串……）不变。
    private var editorBackground: Color { theme.elevatedSurface }
    private var tabBackground: Color { theme.controlSurface }
    private var editorForeground: Color { .primary }
    private var editorBorder: Color { Color.primary.opacity(isDark ? 0.09 : 0.07) }
    private var lineNumberColor: Color {
        isDark ? Color(red: 0.43, green: 0.46, blue: 0.51) : Color(white: 0.48)
    }

    // Editor-style colors, applied by the app's own bounded lexer. No external
    // editor runtime, font, icon pack or theme file is bundled.
    private static let controlWords: Set<String> = [
        "if", "else", "elif", "for", "while", "do", "switch", "case", "default", "break", "continue",
        "return", "yield", "throw", "throws", "try", "catch", "finally", "guard", "defer", "await",
        "import", "from", "export", "in", "of", "with", "as", "pass", "raise", "when", "then", "end"
    ]

    static func attributed(code: String, spans: [CodeHighlightSpan], dark: Bool) -> AttributedString {
        let result = NSMutableAttributedString(string: code.isEmpty ? " " : code)
        let source = code as NSString
        for span in spans where span.range.location >= 0 && NSMaxRange(span.range) <= source.length {
            result.addAttribute(.foregroundColor, value: color(span.kind, token: source.substring(with: span.range), dark: dark),
                                range: span.range)
        }
        return AttributedString(result)
    }

    /// 一个高亮片段的颜色。整体检测与流式逐行上色共用，保证两边颜色一致。
    static func color(_ kind: CodeHighlightSpan.Kind, token: String, dark: Bool) -> UIColor {
        let hex: UInt32
        switch (kind, dark) {
        case (.keyword, true): hex = controlWords.contains(token.lowercased()) ? 0xC586C0 : 0x569CD6
        case (.keyword, false): hex = controlWords.contains(token.lowercased()) ? 0xAF00DB : 0x0000FF
        case (.string, true): hex = 0xCE9178
        case (.string, false): hex = 0xA31515
        case (.number, true): hex = 0xB5CEA8
        case (.number, false): hex = 0x098658
        case (.comment, true): hex = 0x6A9955
        case (.comment, false): hex = 0x008000
        case (.function, true): hex = 0xDCDCAA
        case (.function, false): hex = 0x795E26
        }
        return UIColor(red: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                       blue: CGFloat(hex & 255) / 255, alpha: 1)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Text(languageLabel.lowercased())
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(theme.secondaryText)
                    .lineLimit(1)
                    .padding(.horizontal, 14)
                    .frame(height: 38)

                Spacer(minLength: 8)
                CopyFeedbackButton(accessibilityLabel: "复制代码", normalColor: theme.secondaryText, frameSize: 32) {
                    AppClipboard.copy(code)
                }
                .padding(.trailing, 6)
            }
            .background(tabBackground)
            editorBorder.frame(height: 0.5)

            if usesLargeViewport {
                // maximumHeight 不再是 360：那段上限正是内部滚动窗口的来源。
                // 交给无限高，由 `resolveHeight` 报回完整内容高度；静态代码的
                // 文本+宽度测量会命中缓存，不会每次重排 TextKit。
                LargePlainTextKitView(
                    text: code.last?.isNewline == true ? (code.dropLast().isEmpty ? " " : String(code.dropLast()))
                        : (code.isEmpty ? " " : code),
                    font: .monospacedSystemFont(ofSize: codeFontSize, weight: .regular),
                    color: .label,
                    maximumHeight: .greatestFiniteMagnitude,
                    isScrollEnabled: false,
                    showsVerticalScrollIndicator: false
                )
                .padding(16)
            } else {
                // 代码块按完整内容展开：这里不再套纵向 ScrollView。
                // 原先外面那层纵向 ScrollView 配合 360pt 视口才成立，视口去掉
                // 以后它高度等于内容高度、自己滚不动，却会抢走纵向手势，让
                // 手指在代码块上滑动时外层聊天列表不动。纵向手势交还给外层，
                // 横向滚动（超长行）保留。
                HStack(alignment: .top, spacing: 0) {
                    Text(lineNumbers)
                        .font(.system(size: codeFontSize, weight: .regular, design: .monospaced))
                        .lineSpacing(4)
                        .multilineTextAlignment(.trailing)
                        .foregroundStyle(lineNumberColor)
                        .fixedSize(horizontal: true, vertical: true)
                        .padding(.leading, 12)
                        .padding(.trailing, 16)
                        .accessibilityHidden(true)
                    if Self.codeInTextView {
                        let colors = codeColors
                        CodeTextKitView(text: displayedText, colors: colors.value, coloredUTF16: colors.utf16Count,
                                        colorKey: colors.key, fontSize: codeFontSize,
                                        height: Self.contentHeight(code: code, fontSize: codeFontSize))
                    } else {
                        ScrollView(.horizontal, showsIndicators: true) {
                            Text(displayedCode)
                                .font(.system(size: codeFontSize, weight: .regular, design: .monospaced))
                                .foregroundStyle(editorForeground)
                                .lineSpacing(4)
                                .fixedSize(horizontal: true, vertical: true)
                                .padding(.trailing, 16)
                        }
                        .scrollBounceBehavior(.basedOnSize)
                    }
                }
                // 第 206 条：系统文字框那条路下面多出放滑动条的一截（`HorizontalScrollHint.space`），底下留白跟着少，总高不变。
                .padding(.top, 16)
                .padding(.bottom, Self.codeInTextView ? 16 - HorizontalScrollHint.space : 16)
                .frame(height: Self.viewportHeight(code: code, fontSize: codeFontSize), alignment: .top)
            }
        }
        .background(editorBackground)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(editorBorder, lineWidth: 0.5)
        }
        .task(id: isStreaming ? nil : request) {
            guard !isStreaming else { return }
            let target = request
            guard !usesLargeViewport, target.code.utf16.count <= CodeSyntaxHighlighter.maximumUTF16 else { return }
            let trace = PresentationDiagnostics.begin("code.highlight.prepare")
            defer { PresentationDiagnostics.end("code.highlight.prepare", id: trace) }
            let value = await PreparedCodeHighlightCache.prepare(code: target.code, language: target.language, dark: target.dark)
            guard !Task.isCancelled, target == request else { return }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                highlighted = value
                resolvedRequest = target
            }
        }
    }
}

/// 流式代码框里已经上好色的那一段：开头 `utf16Count` 个 UTF-16 单元，正好是若干整行。
struct StreamingCodeColors: Equatable {
    let value: AttributedString
    let utf16Count: Int
}

/// 流式代码框的逐行上色（2026-10-02，用户："每写完一行，整体校准颜色；都写完了再来个总的"）。
///
/// 上色器（`CodeSyntaxHighlighter`）从前往后扫：多行注释、多行字符串没收尾时一直延伸到末尾，
/// 所以一行写完以后，带着它前面所有行算出来的颜色，就是整块写完后它的颜色，后面写什么都改变不了。
/// 因此"每写完一行整体校准"在实现上只算新写完的几行：
/// - 一般从上次上色的末尾开始；
/// - 末尾停在一个还没收尾的多行注释或字符串里时，从那个片段的开头开始。
/// 结果与每次整块重算逐字相同，回归逐行对拍守住。
///
/// "写完再来个总的"由正式代码框负责：封存后它照常做一次整体检测。检测回来之前，先沿用这里
/// 已经上好的颜色（`PreparedCodeHighlightCache.streamingHandoff`）。
/// 两次上色之间至少隔 `interval` 秒，一次补上这段时间里写完的所有行；正在写的最后一行先用默认颜色。
@MainActor
final class StreamingCodeColorModel: ObservableObject {
    @Published private(set) var colors: StreamingCodeColors?
    var interval: CFTimeInterval = 0.3
    private var code = ""
    private var language: String?
    private var dark = false
    private var closed = false
    private var colored = NSMutableAttributedString()
    private var coloredText = ""
    private var coloredUTF16 = 0
    private var openTokenStart: Int?
    private var lastPass: CFTimeInterval = 0
    private var pass: Task<Void, Never>?
    private var lease = 0
    /// 回归用：每次上色覆盖的 UTF-16 区间，应首尾相接、互不重叠。
    private(set) var passRanges: [Range<Int>] = []

    func update(code: String, language: String?, dark: Bool, closed: Bool) {
        let continues = language == self.language && dark == self.dark
            && LargePlainTextKitView.Coordinator.hasUTF8Prefix(code, coloredText)
        if !continues { reset() }
        self.code = code
        self.language = language
        self.dark = dark
        self.closed = closed
        schedule()
    }

    /// 回归用：等手上这一轮和之后排上的上色都做完。
    func drained() async {
        while let running = pass { await running.value }
    }

    private func reset() {
        lease &+= 1
        pass?.cancel(); pass = nil
        colored = NSMutableAttributedString(); coloredText = ""; coloredUTF16 = 0
        openTokenStart = nil; passRanges = []
        colors = nil
    }

    /// 已经写完的整行到哪里为止（UTF-16）；代码块收尾后就是全部。
    private func completedEnd() -> Int {
        let source = code as NSString
        if closed { return source.length }
        let newline = source.range(of: "\n", options: .backwards)
        return newline.location == NSNotFound ? 0 : NSMaxRange(newline)
    }

    private func schedule() {
        guard pass == nil, completedEnd() > coloredUTF16 else { return }
        let wait = max(0, interval - (CACurrentMediaTime() - lastPass))
        let token = lease
        pass = Task { [weak self] in
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            guard !Task.isCancelled else { return }
            await self?.colorCompletedLines(lease: token)
        }
    }

    private func colorCompletedLines(lease token: Int) async {
        guard token == lease else { return }
        let source = code as NSString
        let end = completedEnd()
        guard end > coloredUTF16, end <= source.length else { pass = nil; return }
        let start = openTokenStart ?? coloredUTF16
        let window = source.substring(with: NSRange(location: start, length: end - start))
        let spans = await CodeSyntaxHighlighter.shared.uncachedSpans(code: window, language: language)
        guard token == lease, !Task.isCancelled else { return }
        let windowText = window as NSString
        let piece = NSMutableAttributedString(string: source.substring(with: NSRange(location: coloredUTF16, length: end - coloredUTF16)))
        var open: Int?
        for span in spans where NSMaxRange(span.range) <= windowText.length {
            let absoluteStart = start + span.range.location
            let absoluteEnd = absoluteStart + span.range.length
            let low = max(absoluteStart, coloredUTF16), high = min(absoluteEnd, end)
            if high > low {
                piece.addAttribute(.foregroundColor,
                    value: MarkdownCodeBlock.color(span.kind, token: windowText.substring(with: span.range), dark: dark),
                    range: NSRange(location: low - coloredUTF16, length: high - low))
            }
            // 一直延伸到末尾的注释或字符串还没收尾：下一轮从它的开头扫起。
            if !closed, absoluteEnd == end, span.kind == .string || span.kind == .comment { open = absoluteStart }
        }
        colored.append(piece)
        coloredText += piece.string
        passRanges.append(coloredUTF16..<end)
        coloredUTF16 = end
        openTokenStart = open
        lastPass = CACurrentMediaTime()
        let value = AttributedString(colored)
        colors = StreamingCodeColors(value: value, utf16Count: end)
        PreparedCodeHighlightCache.noteStreaming(.init(language: language, dark: dark, prefix: coloredText, value: value))
        pass = nil
        schedule()
    }
}

/// 尾部里还在长的代码块：同一个 `MarkdownCodeBlock`，颜色由逐行上色给出。
private struct StreamingMarkdownCodeBlock: View {
    let language: String?
    let code: String
    let closed: Bool
    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var colorModel = StreamingCodeColorModel()

    var body: some View {
        MarkdownCodeBlock(language: language, code: code, isStreaming: true, streamingColors: colorModel.colors)
            .onAppear { colorModel.update(code: code, language: language, dark: colorScheme == .dark, closed: closed) }
            .onChange(of: code) { _, value in
                colorModel.update(code: value, language: language, dark: colorScheme == .dark, closed: closed)
            }
            .onChange(of: closed) { _, value in
                colorModel.update(code: code, language: language, dark: colorScheme == .dark, closed: value)
            }
            .onChange(of: colorScheme) { _, value in
                colorModel.update(code: code, language: language, dark: value == .dark, closed: closed)
            }
    }
}

/// Safety surface for one enormous literal block. TextKit 2 lays out its
/// viewport incrementally, whereas a 100K SwiftUI `Text` inside a two-axis
/// scroll view can create a very large transient CoreText backing allocation.
struct LargePlainTextKitView: UIViewRepresentable {
    let text: String
    let font: UIFont
    let color: UIColor
    let maximumHeight: CGFloat
    /// Long literal blocks and pending previews are intentionally bounded. A
    /// nested text viewport lets the user inspect the retained raw content
    /// without making the outer chat stack measure an unbounded Text view.
    var isScrollEnabled = true
    var showsVerticalScrollIndicator = true
    var animatesAppendedText = false
    /// 非 nil 时内容来自 `feed`，`text` 不参与显示与测高（调用方传空串）。只有思考区用它；
    /// 其余调用方仍走原有的整串路径。`feedRevision` 只用来让 SwiftUI 发现输入变了——
    /// 比较一个整数，而不是比较全文。
    var feed: PlainTextFeed? = nil
    var feedRevision: UInt64 = 0
    /// 正文尾巴按行封存（2026-10-03，见 `PendingLineChunker`）：`text` 在整段原文里的起点（UTF-8）。
    /// 只增不减；变大时，可见视图把开头被挪走的那几行直接删掉，不整框重装，正在淡入的字不中断。
    var sourceOffsetUTF8: Int = 0
    /// 非 nil 时直接报这个高度、不测量：挪进静态框的那几行，高度在切的时候已经量准。
    var fixedHeight: CGFloat? = nil

    /// Live coordinators keyed by their text view, so a regression probe can
    /// report how many measurements were real and how many came from cache.
    /// Registration is disabled with the streaming probe and capped. Dead
    /// weak entries can be removed on lookup; functional size caches are separate.
    static var coordinatorCache: [ObjectIdentifier: WeakCoordinator] = [:]

    final class WeakCoordinator {
        weak var value: Coordinator?
        init(_ value: Coordinator) { self.value = value }
    }

    private static func register(_ coordinator: Coordinator, for textView: UITextView) {
        guard DevelopmentDiagnostics.records(.streaming),
              coordinatorCache.count < DevelopmentDiagnostics.sampleLimit else { return }
        coordinatorCache[ObjectIdentifier(textView)] = WeakCoordinator(coordinator)
    }

    static func coordinator(for textView: UITextView) -> Coordinator? {
        guard let entry = coordinatorCache[ObjectIdentifier(textView)] else { return nil }
        guard let live = entry.value else {
            coordinatorCache.removeValue(forKey: ObjectIdentifier(textView))
            return nil
        }
        return live
    }

    /// Width is snapped to whole points so SwiftUI's repeated probes at
    /// fractional widths reuse one entry.
    static let widthBucketPoints: CGFloat = 1
    /// How many distinct widths may be remembered at once. SwiftUI can probe a
    /// view at two or three nearby widths inside a single layout pass; a
    /// single-width cache misses every time in that situation.
    private static let widthBucketLimit = 4
    /// The cached content must be this many UTF-16 units or longer before any
    /// reuse happens. Below this TextKit still caches its own layout and the
    /// measurement is cheap, so caching only adds a chance of being wrong.
    /// 只管整串路径；思考区的 feed 路径不分长短都缓存（见 `resolveHeight(feed:)`）。
    private static let minimumCacheableUTF16 = 512
    // 增量高度（2026-10-01 起）：`Coordinator.measureIncrementally` 为每个实际
    // 宽度保留一份只追加的离屏 TextKit 副本，新内容只把新增后缀接上去，已排好的
    // 段落由 TextKit 自己保留，高度仍是 `UITextView.sizeThatFits` 的精确结果。
    // 取代了 09-18/09-19 的「锚点末段校正 + 每 40 步全文回测 + 换行结尾全文回测
    // + 长段近似」：那几条回退路径在长思考里每一两秒触发一次全文重排，
    // 09-28 手机 140 份卡顿报告中 125 份主线程过半耗在这里。

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> UITextView {
        // The designated initializer initializes Swift subclass storage; a
        // nil container keeps the default TextKit 2 layout manager.
        let textView = StreamingPlainTextView(frame: .zero, textContainer: nil)
        textView.backgroundColor = .clear
        textView.isEditable = false
        textView.isSelectable = true
        // 第 157 条：长按选字时出的菜单和长按消息一样（"选择"）。
        textView.delegate = MarkdownFileLinkDelegate.shared
        textView.isScrollEnabled = isScrollEnabled
        textView.alwaysBounceVertical = false
        textView.showsVerticalScrollIndicator = showsVerticalScrollIndicator
        textView.showsHorizontalScrollIndicator = false
        textView.contentInset = .zero
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        textView.textContainer.widthTracksTextView = true
        textView.textContainer.lineBreakMode = .byCharWrapping
        textView.dataDetectorTypes = []
        textView.adjustsFontForContentSizeCategory = true
        return textView
    }

    func updateUIView(_ textView: UITextView, context: Context) {
        textView.isScrollEnabled = isScrollEnabled
        textView.showsVerticalScrollIndicator = showsVerticalScrollIndicator
        Self.register(context.coordinator, for: textView)
        if let feed {
            context.coordinator.apply(
                feed: feed,
                font: font,
                color: color.resolvedColor(with: textView.traitCollection),
                to: textView,
                animatesAppend: animatesAppendedText
            )
            return
        }
        context.coordinator.apply(
            text: text,
            font: font,
            color: color.resolvedColor(with: textView.traitCollection),
            to: textView,
            animatesAppend: animatesAppendedText,
            sourceOffsetUTF8: sourceOffsetUTF8
        )
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView textView: UITextView,
        context: Context
    ) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else {
            return nil
        }
        if let fixedHeight { return CGSize(width: width, height: fixedHeight) }
        if let feed {
            return Self.resolveHeight(
                feed: feed,
                font: font,
                color: color,
                maximumHeight: maximumHeight,
                width: width,
                textView: textView,
                coordinator: context.coordinator
            )
        }
        return Self.resolveHeight(
            text: text,
            font: font,
            color: color,
            isScrollEnabled: isScrollEnabled,
            maximumHeight: maximumHeight,
            width: width,
            textView: textView,
            coordinator: context.coordinator
        )
    }

    /// The sizing decision, callable without a SwiftUI context so the
    /// regression probe exercises exactly the shipping path.
    static func resolveHeight(
        text: String,
        font: UIFont,
        color: UIColor,
        isScrollEnabled: Bool,
        maximumHeight: CGFloat,
        width: CGFloat,
        textView: UITextView,
        coordinator: Coordinator
    ) -> CGSize {
        guard width.isFinite, width > 0, !text.isEmpty else {
            return .zero
        }

        guard !isScrollEnabled || text.utf16.count <= 8_192 else {
            return CGSize(width: width, height: maximumHeight)
        }

        // A non-scrolling preview participates in the outer chat scroll view,
        // so report its natural height up to the safety cap instead of always
        // reserving a 320pt viewport. This keeps short and long active tails
        // on the same sizing path while still bounding pathological input.
        let measuredHeight: CGFloat
        if text.utf16.count < minimumCacheableUTF16 {
            // Short content: TextKit still caches its own layout and this is
            // cheap, so measure the live view directly and skip the cache
            // entirely. Nothing here can return a stale height.
            let fittingSize = textView.sizeThatFits(
                CGSize(width: width, height: .greatestFiniteMagnitude)
            )
            measuredHeight = fittingSize.height.isFinite
                ? fittingSize.height
                : textView.contentSize.height
        } else {
            let fontSize = font.pointSize
            let widthKey = Int((width / widthBucketPoints).rounded())
            if DevelopmentDiagnostics.records(.streaming) { coordinator.measureCallCount += 1 }

            // Exact content and width already measured.
            if let cached = coordinator.cachedHeight(
                text: text, fontSize: fontSize, widthKey: widthKey
            ) {
                if DevelopmentDiagnostics.records(.streaming) { coordinator.measureCachedCount += 1 }
                return CGSize(width: width, height: min(maximumHeight, max(1, cached)))
            }
            // Same content, a width within a point or two.
            if let nearby = coordinator.nearbyHeight(
                text: text, fontSize: fontSize, widthKey: widthKey
            ) {
                if DevelopmentDiagnostics.records(.streaming) { coordinator.measureCachedCount += 1 }
                return CGSize(width: width, height: min(maximumHeight, max(1, nearby)))
            }
            // 只算新的：离屏镜像只接上新增的字；替换、字号或颜色变化才整篇重排。
            let started = DevelopmentDiagnostics.start(.streaming)
            let measured = coordinator.measureIncrementally(
                text: text, font: font, color: color, width: width
            )
            if DevelopmentDiagnostics.records(.streaming) {
                if measured.incremental {
                    coordinator.measureDeltaCount += 1
                } else {
                    coordinator.measureRealCount += 1
                }
            }
            if let ms = DevelopmentDiagnostics.elapsed(started) { coordinator.measureTotalMS += ms }
            measuredHeight = measured.size.height > 0 ? measured.size.height : textView.contentSize.height
            // 精确缓存让同一内容的重复布局查询直接返回，不再碰镜像。
            if measuredHeight.isFinite, measuredHeight > 0 {
                coordinator.rememberSize(
                    text: text, fontSize: fontSize, height: measuredHeight, widthKey: widthKey
                )
            }
        }
        return CGSize(
            width: width,
            height: min(
                maximumHeight,
                max(1, measuredHeight.isFinite ? measuredHeight : 1)
            )
        )
    }

    /// `feed` 版测高：精确缓存 → 邻近宽度 → 离屏镜像只追加，与上面的整串版同序；区别只在“怎么认出
    /// 是同一内容 / 是不是追加”——按 `(id, generation, utf8Count)` 比整数，不比较全文。只服务不内滚的
    /// 思考区，所以没有整串版里内滚预览的 8,192 截断分支。
    ///
    /// 不分长短一律走缓存（2026-10-01 晚真机录制后）：整串版“不足 512 个 UTF-16 直接量可见视图、
    /// 不缓存”的理由是短文便宜、按原文作键怕认错；feed 的键是三个整数、字一变键就变，不会认错，而
    /// 真机上几百个汉字量一次要几毫秒、每口还会被问好几次——思考区一段封存约 600 字，尾块大半时间
    /// 落在 512 以下，那条分支占了出字期间主线程的 29%。
    static func resolveHeight(
        feed: PlainTextFeed,
        font: UIFont,
        color: UIColor,
        maximumHeight: CGFloat,
        width: CGFloat,
        textView: UITextView,
        coordinator: Coordinator
    ) -> CGSize {
        guard width.isFinite, width > 0, feed.utf8Count > 0 else {
            return .zero
        }
        let fontSize = font.pointSize
        let widthKey = Int((width / widthBucketPoints).rounded())
        let key = Coordinator.MeasureKey.feed(
            id: feed.id, generation: feed.generation, utf8Count: feed.utf8Count
        )
        if DevelopmentDiagnostics.records(.streaming) { coordinator.measureCallCount += 1 }
        if let cached = coordinator.cachedHeight(key: key, fontSize: fontSize, widthKey: widthKey) {
            if DevelopmentDiagnostics.records(.streaming) { coordinator.measureCachedCount += 1 }
            return CGSize(width: width, height: min(maximumHeight, max(1, cached)))
        }
        if let nearby = coordinator.nearbyHeight(key: key, fontSize: fontSize, widthKey: widthKey) {
            if DevelopmentDiagnostics.records(.streaming) { coordinator.measureCachedCount += 1 }
            return CGSize(width: width, height: min(maximumHeight, max(1, nearby)))
        }
        let started = DevelopmentDiagnostics.start(.streaming)
        let measured = coordinator.measureIncrementally(
            feed: feed, font: font, color: color, width: width
        )
        if DevelopmentDiagnostics.records(.streaming) {
            if measured.incremental {
                coordinator.measureDeltaCount += 1
            } else {
                coordinator.measureRealCount += 1
            }
        }
        if let ms = DevelopmentDiagnostics.elapsed(started) { coordinator.measureTotalMS += ms }
        let measuredHeight = measured.size.height > 0 ? measured.size.height : textView.contentSize.height
        if measuredHeight.isFinite, measuredHeight > 0 {
            coordinator.rememberSize(
                key: key, fontSize: fontSize, height: measuredHeight, widthKey: widthKey
            )
        }
        return CGSize(
            width: width,
            height: min(
                maximumHeight,
                max(1, measuredHeight.isFinite ? measuredHeight : 1)
            )
        )
    }

    @MainActor
    final class Coordinator {
        private var appliedText = ""
        private var appliedFont: UIFont?
        private var appliedColor: UIColor?

        /// One remembered measurement: the exact text it measured, at a width.
        ///
        /// The text itself is the key. An earlier version keyed on the UTF-16
        /// length alone and returned a stale height whenever two different
        /// strings shared a length — an ordinary occurrence when a tail is
        /// replaced rather than appended to, and when a delayed update makes the
        /// viewed text differ from the text being measured. That produced
        /// infinite-width frames in the chat list, so the key is now the source.
        ///
        /// `.feed` 是思考区的键（2026-10-01）：同一 feed、同一 generation 下内容只追加，
        /// 字节数就唯一确定内容，比较的是三个整数。`.text` 仍是原文本身，语义不变。
        enum MeasureKey: Equatable {
            case text(String)
            case feed(id: UInt64, generation: UInt64, utf8Count: Int)
        }

        struct MeasuredSize {
            var key: MeasureKey
            var fontSize: CGFloat
            var height: CGFloat
        }
        var measuredSizes: [Int: [MeasuredSize]] = [:]


        /// Counters for the tail-measurement fix. Read only by regression probes.
        var measureCallCount = 0
        var measureRealCount = 0
        var measureCachedCount = 0
        /// 由离屏镜像只追加新增后缀完成的测量次数（没有整篇重排）。
        /// `measureRealCount` 计的是镜像整篇重排（首次、替换、字号/颜色变化、新宽度）。
        var measureDeltaCount = 0
        var measureTotalMS: Double = 0

        /// 只写精确匹配缓存。**幂等**：同一 `(text, fontSize, widthKey)` 重复
        /// 调用收敛到同一状态，而且不碰离屏镜像。因此可以在尺寸查询里
        /// 安全调用 —— SwiftUI 一次 layout pass 会用几个邻近宽度反复探测，
        /// 查询改状态就等于让 `resolveHeight` 不再幂等。
        func rememberSize(
            text: String, fontSize: CGFloat, height: CGFloat, widthKey: Int
        ) {
            rememberSize(key: .text(text), fontSize: fontSize, height: height, widthKey: widthKey)
        }

        func rememberSize(
            key: MeasureKey, fontSize: CGFloat, height: CGFloat, widthKey: Int
        ) {
            var entries = measuredSizes[widthKey] ?? []
            entries.removeAll { $0.key == key && $0.fontSize == fontSize }
            entries.append(MeasuredSize(key: key, fontSize: fontSize, height: height))
            // Only the newest few distinct contents matter: a growing tail
            // replaces its predecessor, and an older one will never be asked
            // for again.
            if entries.count > 3 { entries.removeFirst(entries.count - 3) }
            measuredSizes[widthKey] = entries
            if measuredSizes.count > LargePlainTextKitView.widthBucketLimit,
               let evicted = Self.farthestBucket(from: widthKey, in: measuredSizes),
               evicted != widthKey {
                measuredSizes.removeValue(forKey: evicted)
            }
        }

        /// 宽度桶淘汰必须**确定性**，而且绝不能淘汰刚写进去的那个桶。
        ///
        /// 旧的 `keys.first` 依赖 `Dictionary` 的迭代顺序：Swift 不保证它，
        /// 于是同一串查询可能淘汰掉当前宽度的条目，下一次探测就退回全文重排，
        /// 高度基准随之改变 —— 这是抖动的又一个来源。距离相同再比键值，
        /// 保证 `max(by:)` 有唯一答案。
        private static func farthestBucket<Value>(
            from widthKey: Int, in buckets: [Int: Value]
        ) -> Int? {
            buckets.keys.max { lhs, rhs in
                let lhsDistance = abs(lhs - widthKey)
                let rhsDistance = abs(rhs - widthKey)
                return lhsDistance != rhsDistance ? lhsDistance < rhsDistance : lhs < rhs
            }
        }

        /// Height already measured for exactly this text at exactly this width.
        func cachedHeight(text: String, fontSize: CGFloat, widthKey: Int) -> CGFloat? {
            cachedHeight(key: .text(text), fontSize: fontSize, widthKey: widthKey)
        }

        func cachedHeight(key: MeasureKey, fontSize: CGFloat, widthKey: Int) -> CGFloat? {
            measuredSizes[widthKey]?.first {
                $0.key == key && $0.fontSize == fontSize
            }?.height
        }

        /// Height measured for this same text at a width within a couple of
        /// points. Self-sizing cells are probed at slightly different widths
        /// inside one pass; a height measured a point away describes the same
        /// wrapping. A genuine width change (rotation, split view) moves far
        /// more than this and still re-measures.
        func nearbyHeight(text: String, fontSize: CGFloat, widthKey: Int) -> CGFloat? {
            nearbyHeight(key: .text(text), fontSize: fontSize, widthKey: widthKey)
        }

        func nearbyHeight(key: MeasureKey, fontSize: CGFloat, widthKey: Int) -> CGFloat? {
            var best: CGFloat?
            var bestDelta = Int.max
            // 桶按序遍历：同一输入永远得到同一结果。旧的 `for (bucket, entries)
            // in measuredSizes` 在 delta 相同时取到谁取决于字典顺序。
            for bucket in measuredSizes.keys.sorted() {
                let delta = abs(bucket - widthKey)
                guard delta > 0, delta <= 2, delta < bestDelta,
                      let entry = measuredSizes[bucket]?.first(where: {
                          $0.key == key && $0.fontSize == fontSize
                      }) else { continue }
                bestDelta = delta
                best = entry.height
            }
            guard let best else { return nil }
            // **只填精确缓存，不碰离屏镜像。** 借来的高度是在别的宽度上测出来的；
            // 一次尺寸查询不能改掉后续查询依赖的状态，`resolveHeight` 必须幂等。
            rememberSize(key: key, fontSize: fontSize, height: best, widthKey: widthKey)
            return best
        }

        /// 一个实际宽度上的只追加离屏副本。容器宽度在创建时钉死、高度不限，
        /// 之后 `sizeThatFits` 不再改动容器尺寸，TextKit 就会保留未受影响段落的排版。
        /// 2026-10-01 模拟器对拍：若不钉死容器（frame 为零、宽度跟随视图），
        /// 同样只追加也会每次整篇重排（4 万字约 80ms，与全文重测相同）；
        /// 钉死后与全文重测逐次一致（最大差 0pt），4 万字时每次约 2.7ms。
        @MainActor
        final class MeasureMirror {
            let view: UITextView
            let width: CGFloat
            /// 与高度缓存同一套 1pt 分桶（`widthBucketPoints`）。同桶的询问共用这份镜像。
            let bucket: Int
            var text = ""
            /// feed 路径的内容标记：不存全文，只记是哪份输入、第几代、已装进多少字节。
            /// 整串路径载入时清为 nil；feed 路径载入时把 `text` 清空，两条路径互不冒认。
            var feedID: UInt64?
            var feedGeneration: UInt64 = 0
            var feedUTF8Count = 0
            var font: UIFont?
            var color: UIColor?
            var lastUse: UInt64 = 0

            init(width: CGFloat, bucket: Int) {
                self.width = width
                self.bucket = bucket
                let view = UITextView(frame: .zero, textContainer: nil)
                view.isEditable = false
                view.isSelectable = false
                view.isScrollEnabled = false
                view.backgroundColor = .clear
                view.contentInset = .zero
                view.textContainerInset = .zero
                view.textContainer.lineFragmentPadding = 0
                view.textContainer.lineBreakMode = .byCharWrapping
                view.textContainer.widthTracksTextView = false
                view.textContainer.heightTracksTextView = false
                view.textContainer.size = CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)
                self.view = view
            }
        }

        /// 按 **1pt 宽度桶**各留一份镜像（与高度缓存同一套分桶），最多 4 份：SwiftUI 在几个宽度间
        /// 交替询问时，每份各自只追加，谁都不用整篇重排。超出上限淘汰最久未用的那份。
        ///
        /// 2026-10-02 以前按**精确**宽度只留 2 份。真机录制里测高草稿框每秒新建 45～60 次、整篇重装
        /// 25～40 次，而显示用的文字框全程只建了 24 个：同一个文字框被问到的宽度多于 2 种，记住的
        /// 不断被挤掉。同桶共用一份镜像，与高度缓存"同桶内同一内容只量一次"的口径一致——缓存命中时
        /// 返回的本来就是这个桶里第一次量出的高度。
        private(set) var measureMirrors: [MeasureMirror] = []
        private var measureMirrorClock: UInt64 = 0
        static let measureMirrorLimit = 4

        /// 字节级前缀比较。`String.hasPrefix` 按字素做规范等价比较、`utf8.starts(with:)`
        /// 逐元素迭代，在 Debug 构建里长文都明显更慢；原生字符串直接 memcmp。
        nonisolated static func hasUTF8Prefix(_ text: String, _ prefix: String) -> Bool {
            let count = prefix.utf8.count
            guard count > 0 else { return true }
            guard text.utf8.count >= count else { return false }
            let fast: Bool?? = text.utf8.withContiguousStorageIfAvailable {
                (whole: UnsafeBufferPointer<UInt8>) -> Bool? in
                prefix.utf8.withContiguousStorageIfAvailable {
                    (head: UnsafeBufferPointer<UInt8>) -> Bool in
                    guard let lhs = whole.baseAddress, let rhs = head.baseAddress else { return false }
                    return memcmp(lhs, rhs, count) == 0
                }
            }
            if let outer = fast, let result = outer { return result }
            return text.utf8.starts(with: prefix.utf8)
        }

        /// 取这个宽度所在 1pt 桶的镜像；没有就新建，超出上限淘汰最久未用的那份。
        /// `created` 只给诊断计数用。
        private func measureMirror(width: CGFloat) -> (mirror: MeasureMirror, created: Bool) {
            measureMirrorClock &+= 1
            let bucket = Int((width / LargePlainTextKitView.widthBucketPoints).rounded())
            if let existing = measureMirrors.first(where: { $0.bucket == bucket }) {
                existing.lastUse = measureMirrorClock
                return (existing, false)
            }
            let mirror = MeasureMirror(width: width, bucket: bucket)
            mirror.lastUse = measureMirrorClock
            measureMirrors.append(mirror)
            if measureMirrors.count > Self.measureMirrorLimit,
               let oldest = measureMirrors.min(by: { $0.lastUse < $1.lastUse }) {
                measureMirrors.removeAll { $0 === oldest }
            }
            return (mirror, true)
        }

        /// 只算新的：同一宽度、同一样式下，新文本若以镜像现有文本为前缀，只把
        /// 新增后缀追加进镜像的文字存储，再按钉死的容器问一次尺寸；否则整篇载入。
        /// `incremental == false` 表示这一次做了整篇重排。
        func measureIncrementally(
            text: String, font: UIFont, color: UIColor, width: CGFloat
        ) -> (size: CGSize, incremental: Bool) {
            guard width.isFinite, width > 0 else { return (.zero, false) }
            let (mirror, created) = measureMirror(width: width)
            mirror.feedID = nil
            let sameStyle = mirror.font?.isEqual(font) == true && mirror.color?.isEqual(color) == true
            let previousCount = mirror.text.utf8.count
            let incremental: Bool
            if sameStyle, text.utf8.count >= previousCount, previousCount > 0 || text.isEmpty,
               Self.hasUTF8Prefix(text, mirror.text) {
                if text.utf8.count > previousCount {
                    let suffix = String(decoding: text.utf8.dropFirst(previousCount), as: UTF8.self)
                    mirror.view.textStorage.append(NSAttributedString(
                        string: suffix, attributes: [.font: font, .foregroundColor: color]
                    ))
                }
                incremental = true
            } else {
                mirror.view.font = font
                mirror.view.textColor = color
                mirror.view.attributedText = NSAttributedString(
                    string: text, attributes: [.font: font, .foregroundColor: color]
                )
                incremental = false
            }
            mirror.text = text
            mirror.font = font
            mirror.color = color
            FollowGapDiagnostics.mirrorMeasured(view: ObjectIdentifier(self), width: width, bucket: mirror.bucket,
                                                created: created, full: !incremental)
            let size = mirror.view.sizeThatFits(CGSize(width: mirror.width, height: .greatestFiniteMagnitude))
            guard size.height.isFinite, size.width.isFinite else { return (.zero, incremental) }
            return (size, incremental)
        }

        /// feed 版：同一份输入、同一代、同一样式且字节数没变少，镜像里的内容就一定是 feed 的前缀
        ///（`PlainTextFeed` 的契约），直接按字节偏移接上新增后缀，不做前缀比较；否则整篇载入。
        func measureIncrementally(
            feed: PlainTextFeed, font: UIFont, color: UIColor, width: CGFloat
        ) -> (size: CGSize, incremental: Bool) {
            guard width.isFinite, width > 0 else { return (.zero, false) }
            let (mirror, created) = measureMirror(width: width)
            let sameStyle = mirror.font?.isEqual(font) == true && mirror.color?.isEqual(color) == true
            let previousCount = mirror.feedUTF8Count
            let count = feed.utf8Count
            let incremental: Bool
            if sameStyle, mirror.feedID == feed.id, mirror.feedGeneration == feed.generation,
               previousCount > 0, count >= previousCount {
                if count > previousCount {
                    let suffix = String(decoding: feed.text.utf8.dropFirst(previousCount), as: UTF8.self)
                    mirror.view.textStorage.append(NSAttributedString(
                        string: suffix, attributes: [.font: font, .foregroundColor: color]
                    ))
                }
                incremental = true
            } else {
                mirror.view.font = font
                mirror.view.textColor = color
                mirror.view.attributedText = NSAttributedString(
                    string: feed.text, attributes: [.font: font, .foregroundColor: color]
                )
                incremental = false
            }
            mirror.text = ""
            mirror.feedID = feed.id
            mirror.feedGeneration = feed.generation
            mirror.feedUTF8Count = count
            mirror.font = font
            mirror.color = color
            FollowGapDiagnostics.mirrorMeasured(view: ObjectIdentifier(self), width: width, bucket: mirror.bucket,
                                                created: created, full: !incremental)
            let size = mirror.view.sizeThatFits(CGSize(width: mirror.width, height: .greatestFiniteMagnitude))
            guard size.height.isFinite, size.width.isFinite else { return (.zero, incremental) }
            return (size, incremental)
        }

        /// 全文重测基准：每次整篇载入再量。生产路径已改走 `measureIncrementally`，
        /// 这里保留给隔离回归与探针对拍（2026-10-01）。
        ///
        /// Off-screen measurer, never added to a window.
        ///
        /// Measuring on the live view means SwiftUI's `sizeThatFits` can be
        /// re-entered from inside the measurement, because assigning text or
        /// invalidating layout on an attached view schedules another layout
        /// pass. That is the re-entrant loop OpenMinis recorded as an infinite
        /// recursion and a watchdog kill. A detached view has no window, so
        /// nothing it does can schedule work that comes back here.
        private lazy var measureTextView: UITextView = {
            let textView = UITextView(frame: .zero, textContainer: nil)
            textView.isEditable = false
            textView.isSelectable = false
            textView.isScrollEnabled = false
            textView.backgroundColor = .clear
            textView.contentInset = .zero
            textView.textContainerInset = .zero
            textView.textContainer.lineFragmentPadding = 0
            textView.textContainer.widthTracksTextView = true
            textView.textContainer.lineBreakMode = .byCharWrapping
            return textView
        }()

        func measureDetached(text: String, font: UIFont, color: UIColor, width: CGFloat) -> CGSize {
            // A width that is not a real, finite number cannot produce a
            // meaningful layout and would poison the cache with an infinite
            // height. Report nothing and let the caller fall back.
            guard width.isFinite, width > 0 else { return .zero }
            measureTextView.font = font
            measureTextView.textColor = color
            measureTextView.attributedText = NSAttributedString(
                string: text,
                attributes: [.font: font, .foregroundColor: color]
            )
            let size = measureTextView.sizeThatFits(
                CGSize(width: width, height: .greatestFiniteMagnitude)
            )
            guard size.height.isFinite, size.width.isFinite else { return .zero }
            return size
        }

        /// 整串路径已装进可见视图的那段文字在整段原文里的起点（UTF-8），见 `sourceOffsetUTF8`。
        private var appliedSourceOffsetUTF8 = 0

        func apply(
            text: String,
            font: UIFont,
            color: UIColor,
            to textView: UITextView,
            animatesAppend: Bool = false,
            sourceOffsetUTF8: Int = 0
        ) {
            let revealView = textView as? StreamingPlainTextView
            if !animatesAppend { revealView?.finishAppendReveal() }
            guard text != appliedText
                    || appliedFont?.isEqual(font) != true
                    || appliedColor?.isEqual(color) != true else {
                appliedSourceOffsetUTF8 = sourceOffsetUTF8
                return
            }
            let selectedRange = textView.selectedRange
            let contentOffset = textView.contentOffset
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font, .foregroundColor: color
            ]
            // 开头几行被挪进了静态框：直接删掉这几行，剩下的照旧只追加。
            let dropped = sourceOffsetUTF8 - appliedSourceOffsetUTF8
            if dropped > 0, appliedFont?.isEqual(font) == true, appliedColor?.isEqual(color) == true,
               appliedText.utf8.count >= dropped,
               text.utf8.starts(with: appliedText.utf8.dropFirst(dropped)) {
                let removedUTF16 = String(decoding: appliedText.utf8.prefix(dropped), as: UTF8.self).utf16.count
                if removedUTF16 <= textView.textStorage.length {
                    textView.textStorage.deleteCharacters(in: NSRange(location: 0, length: removedUTF16))
                    revealView?.shiftReveals(by: -removedUTF16)
                    appliedText = String(decoding: appliedText.utf8.dropFirst(dropped), as: UTF8.self)
                }
            }
            appliedSourceOffsetUTF8 = sourceOffsetUTF8
            if text == appliedText { return }
            let previousLength = textView.textStorage.length
            let isAppend = appliedFont?.isEqual(font) == true
                && appliedColor?.isEqual(color) == true
                && text.utf8.count > appliedText.utf8.count
                && text.utf8.starts(with: appliedText.utf8)
            if isAppend {
                let suffix = String(decoding: text.utf8.dropFirst(appliedText.utf8.count), as: UTF8.self)
                textView.textStorage.append(NSAttributedString(string: suffix, attributes: attributes))
            } else {
                revealView?.finishAppendReveal()
                textView.attributedText = NSAttributedString(string: text, attributes: attributes)
            }
            let location = min(selectedRange.location, textView.textStorage.length)
            let length = min(
                selectedRange.length,
                textView.textStorage.length - location
            )
            let restoredSelection = NSRange(location: location, length: length)
            if textView.selectedRange != restoredSelection { textView.selectedRange = restoredSelection }
            if textView.isScrollEnabled, !textView.isTracking, !textView.isDragging,
               !textView.isDecelerating, textView.contentOffset != contentOffset {
                textView.setContentOffset(contentOffset, animated: false)
            }
            appliedText = text
            appliedFont = font
            appliedColor = color
            appliedFeedID = nil
            if animatesAppend, isAppend || previousLength == 0 {
                revealView?.revealAppend(NSRange(location: previousLength,
                    length: textView.textStorage.length - previousLength))
            }
        }

        /// feed 路径已装进可见视图的内容：哪份输入、第几代、多少字节，以及当时的样式。
        /// 与整串路径的 `appliedText/appliedFont/appliedColor` 分开存，两条路径互相作废。
        private var appliedFeedID: UInt64?
        private var appliedFeedGeneration: UInt64 = 0
        private var appliedFeedUTF8Count = 0
        private var appliedFeedFont: UIFont?
        private var appliedFeedColor: UIColor?

        /// feed 版可见视图更新：上游已经说清是追加还是整段换掉，这里只按字节偏移接上新增的字，
        /// 不再拿全文和上一次比较。选区、外层偏移与新字淡入的处理与整串版相同。
        func apply(
            feed: PlainTextFeed,
            font: UIFont,
            color: UIColor,
            to textView: UITextView,
            animatesAppend: Bool = false
        ) {
            let revealView = textView as? StreamingPlainTextView
            if !animatesAppend { revealView?.finishAppendReveal() }
            let count = feed.utf8Count
            let sameStyle = appliedFeedFont?.isEqual(font) == true && appliedFeedColor?.isEqual(color) == true
            let sameSource = appliedFeedID == feed.id && appliedFeedGeneration == feed.generation
            guard !(sameStyle && sameSource && appliedFeedUTF8Count == count) else {
                return
            }
            let selectedRange = textView.selectedRange
            let contentOffset = textView.contentOffset
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font, .foregroundColor: color
            ]
            let previousLength = textView.textStorage.length
            let isAppend = sameStyle && sameSource && count > appliedFeedUTF8Count
            if isAppend {
                let suffix = String(decoding: feed.text.utf8.dropFirst(appliedFeedUTF8Count), as: UTF8.self)
                textView.textStorage.append(NSAttributedString(string: suffix, attributes: attributes))
            } else {
                revealView?.finishAppendReveal()
                textView.attributedText = NSAttributedString(string: feed.text, attributes: attributes)
            }
            let location = min(selectedRange.location, textView.textStorage.length)
            let length = min(
                selectedRange.length,
                textView.textStorage.length - location
            )
            let restoredSelection = NSRange(location: location, length: length)
            if textView.selectedRange != restoredSelection { textView.selectedRange = restoredSelection }
            if textView.isScrollEnabled, !textView.isTracking, !textView.isDragging,
               !textView.isDecelerating, textView.contentOffset != contentOffset {
                textView.setContentOffset(contentOffset, animated: false)
            }
            appliedFeedID = feed.id
            appliedFeedGeneration = feed.generation
            appliedFeedUTF8Count = count
            appliedFeedFont = font
            appliedFeedColor = color
            // 让整串路径下一次必定整篇载入，不会把 feed 装进去的内容当成自己的前缀。
            appliedText = ""
            appliedFont = nil
            appliedColor = nil
            if animatesAppend, isAppend || previousLength == 0 {
                revealView?.revealAppend(NSRange(location: previousLength,
                    length: textView.textStorage.length - previousLength))
            }
        }
    }
}

/// Only the new glyph rectangles fade. Core Animation changes mask opacity;
/// the text storage, its metrics and the already visible prefix stay untouched.
final class StreamingPlainTextView: UITextView {
    private struct Reveal {
        var range: NSRange
        let start: CFTimeInterval
        let layer = CAShapeLayer()
    }
    /// How long the newest glyphs take to reach full opacity.
    ///
    /// Publication is gated on accumulated characters and lands near 18 Hz, so
    /// a batch arrives every ~55 ms. At the previous 180 ms the fade was still
    /// running when the next batch reset it, which left a band of permanently
    /// half-faded text trailing the cursor — the "abrupt" the reader described.
    ///
    /// Chatbox's streaming renderer uses 300 ms `ease-out both` for the same
    /// effect, with a 2 px rise. This keeps the fade shorter than the 350 ms
    /// segment retention used there and longer than one publication interval,
    /// so the band is legible as motion rather than as flicker.
    /// Readable by the interaction regression so its timing assertions follow
    /// the animation instead of duplicating its number.
    static let revealDuration: CFTimeInterval = 0.30
    /// Starting opacity of a newly revealed glyph.
    static let revealStartOpacity: Float = 0.18
    private var reveals: [Reveal] = []
    private var revealRevision: UInt64 = 0
    private var needsRevealLayout = false
    private var revealSize = CGSize.zero
    private let revealMask = CALayer()
    private let settledMask = CAShapeLayer()

    func revealAppend(_ range: NSRange) {
        guard range.length > 0, !isScrollEnabled else { return }
        let now = CACurrentMediaTime()
        reveals.removeAll { now - $0.start >= Self.revealDuration }
        reveals.append(Reveal(range: range, start: now))
        if reveals.count > 4 { reveals.removeFirst(reveals.count - 4) }
        revealRevision &+= 1
        let revision = revealRevision
        needsRevealLayout = true
        setNeedsLayout()
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.revealDuration) { [weak self] in
            guard let self, self.revealRevision == revision else { return }
            self.finishAppendReveal()
        }
    }

    /// 开头删掉了几个字：仍在淡入的范围跟着前移，已经移出开头的丢掉。
    func shiftReveals(by delta: Int) {
        guard !reveals.isEmpty else { return }
        reveals = reveals.compactMap { reveal in
            var moved = reveal
            let end = NSMaxRange(reveal.range) + delta
            guard end > 0 else { return nil }
            moved.range = NSRange(location: max(0, reveal.range.location + delta),
                                  length: end - max(0, reveal.range.location + delta))
            return moved
        }
        needsRevealLayout = true
        setNeedsLayout()
    }

    func finishAppendReveal() {
        guard !reveals.isEmpty || layer.mask != nil else { return }
        revealRevision &+= 1
        reveals.removeAll()
        layer.mask = nil
        revealMask.sublayers = nil
        needsRevealLayout = false
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { finishAppendReveal() }
    }

    override func layoutSubviews() {
        // 第 50 条（2026-10-18）：不滚动的框，排字不受框高限制。系统在不滚动时让文字区跟着框高走；框高是按
        // 整段排版量出来的，可能比这几行自己排出来少零点零几点（行高不是整数），最后一行"放不下"就整行不排，
        // 屏幕上空一行。实测正文尾巴冻住的 3 行框只排了 2 行（`viewportRange` 盖住 38/57 个字，文字区 66pt）。
        // 框本身的高度不变，下面的东西不动。
        if !isScrollEnabled, textContainer.heightTracksTextView {
            textContainer.heightTracksTextView = false
            textContainer.size = CGSize(width: textContainer.size.width, height: .greatestFiniteMagnitude)
        }
        super.layoutSubviews()
        guard !reveals.isEmpty, bounds.width > 0, bounds.height > 0,
              needsRevealLayout || revealSize != bounds.size else { return }
        // A width change reflows existing glyphs; reveal effects never mask a
        // different range after that reflow. Very large literals remain plain.
        guard (revealSize.width == 0 || abs(revealSize.width - bounds.width) < 0.5),
              bounds.width * bounds.height <= 4_000_000 else {
            finishAppendReveal()
            revealSize = bounds.size
            return
        }
        needsRevealLayout = false
        revealSize = bounds.size
        let now = CACurrentMediaTime()
        reveals.removeAll { now - $0.start >= Self.revealDuration }
        let settledPath = UIBezierPath(rect: bounds)
        var active: [CALayer] = [settledMask]
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for reveal in reveals {
            guard let start = position(from: beginningOfDocument, offset: reveal.range.location),
                  let end = position(from: start, offset: reveal.range.length),
                  let range = textRange(from: start, to: end) else { continue }
            let path = UIBezierPath()
            for selection in selectionRects(for: range) where !selection.rect.isEmpty {
                let rect = selection.rect.intersection(bounds)
                if !rect.isNull {
                    path.append(UIBezierPath(rect: rect))
                    settledPath.append(UIBezierPath(rect: rect))
                }
            }
            reveal.layer.path = path.cgPath
            reveal.layer.fillColor = UIColor.black.cgColor
            reveal.layer.opacity = 1
            // Only opacity is animated here. A rise would have to move this
            // layer, and this layer's geometry is the glyph rectangles
            // themselves, so shifting it would slide already-settled text.
            if reveal.layer.animation(forKey: "append") == nil {
                let opacity = CABasicAnimation(keyPath: "opacity")
                opacity.fromValue = Self.revealStartOpacity
                opacity.toValue = 1
                opacity.duration = Self.revealDuration
                opacity.beginTime = reveal.layer.convertTime(reveal.start, from: nil)
                opacity.timingFunction = CAMediaTimingFunction(name: .easeOut)
                reveal.layer.add(opacity, forKey: "append")
            }
            active.append(reveal.layer)
        }
        settledMask.path = settledPath.cgPath
        settledMask.fillRule = .evenOdd
        settledMask.fillColor = UIColor.black.cgColor
        revealMask.frame = bounds
        revealMask.sublayers = active
        layer.mask = revealMask
        CATransaction.commit()
    }
}

private struct BoundedMarkdownStack<Content: View>: View {
    let count: Int
    var limit: Int = 64
    let spacing: CGFloat
    @ViewBuilder var content: () -> Content
    @Environment(\.markdownEagerStacks) private var eager

    var body: some View {
        if count <= limit || eager {
            VStack(alignment: .leading, spacing: spacing, content: content)
        } else {
            LazyVStack(alignment: .leading, spacing: spacing, content: content)
        }
    }
}

private struct MarkdownList: View {
    enum Style {
        case unordered
        case ordered(start: Int)
    }

    let items: [RichMarkdownListItem]
    let style: Style
    let sessionID: UUID

    var body: some View {
        BoundedMarkdownStack(count: items.count, spacing: 5) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                HStack(alignment: .top, spacing: 8) {
                    if let isChecked = item.checkbox {
                        Image(systemName: isChecked ? "checkmark.square.fill" : "square")
                            .font(.body)
                            .foregroundStyle(isChecked ? Color.accentColor : .secondary)
                            .frame(minWidth: 22, alignment: .trailing)
                            .padding(.top, 1)
                            .accessibilityLabel(isChecked ? "已完成" : "未完成")
                    } else {
                        Text(marker(for: index))
                            .font(.body.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 22, alignment: .trailing)
                            .padding(.top, 1)
                    }

                    MarkdownListItemContent(
                        blocks: item.blocks,
                        sessionID: sessionID
                    )
                }
            }
        }
    }

    private func marker(for index: Int) -> String {
        switch style {
        case .unordered:
            return "•"
        case let .ordered(start):
            return "\(start + index)."
        }
    }
}

private struct MarkdownListItemContent: View {
    let blocks: [RichMarkdownBlock]
    let sessionID: UUID

    private var singleParagraph: [RichMarkdownInline]? {
        guard blocks.count == 1 else {
            return nil
        }
        if case let .paragraph(paragraph) = blocks[0] {
            return paragraph
        }
        return nil
    }

    var body: some View {
        if let paragraph = singleParagraph {
            MarkdownInlineText(content: paragraph, sessionID: sessionID)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            BoundedMarkdownStack(count: blocks.count, spacing: 7) {
                ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                    MarkdownBlockView(block: block, sessionID: sessionID)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct MarkdownBlockquote: View {
    let blocks: [RichMarkdownBlock]
    let sessionID: UUID
    /// 第 50 条（2026-10-17）：左边的竖条画在背景里，内容左边空出竖条加间距（3 + 9）。原来竖条和内容并排放在
    /// `HStack` 里，`HStack` 先按最窄、最宽各量一遍内容再按实际宽度量一遍，长引用里的整段字要排三遍；iOS 26.2
    /// 模拟器上 2400 字的引用写完换成定型那一下停 0.8 秒（`tests/results/20261017-open-tail-cost`）。背景跟着内容
    /// 的高度走，内容只量一遍。回归副本里 `AnswerPathAB.quoteHStack` 退回原来的并排。
    static let barInBackground = true

    var body: some View {
        if let alert = MarkdownAlert(blocks: blocks) {
            // 第 143 条：GitHub 提示框，竖条换成那一类的颜色，上面一行图标 + 标题，正文不变灰。
            VStack(alignment: .leading, spacing: 6) {
                Label(alert.kind.title, systemImage: alert.kind.symbol)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(alert.kind.color)
                if !alert.blocks.isEmpty {
                    content(alert.blocks).foregroundStyle(.primary)
                }
            }
            .padding(.leading, 12)
            .background(alignment: .leading) { bar(alert.kind.color) }
            .padding(.vertical, 2)
        } else if Self.barInBackground {
            content(blocks)
                .foregroundStyle(.secondary)
                .padding(.leading, 12)
                .background(alignment: .leading) { bar(Color.accentColor.opacity(0.45)) }
                .padding(.vertical, 2)
        } else {
            HStack(alignment: .top, spacing: 9) {
                bar(Color.accentColor.opacity(0.45))
                content(blocks).foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)
        }
    }

    private func bar(_ color: Color) -> some View {
        Rectangle()
            .fill(color)
            .frame(width: 3)
    }

    private func content(_ blocks: [RichMarkdownBlock]) -> some View {
        BoundedMarkdownStack(count: blocks.count, spacing: 7) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                MarkdownBlockView(block: block, sessionID: sessionID)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// 第 143 条（11-01 用户："富文本尽可能广泛的拓展一下"）：GitHub 的提示框写法 `> [!NOTE]`、`[!TIP]`、`[!IMPORTANT]`、
/// `[!WARNING]`、`[!CAUTION]`。引用第一段开头是这个记号就算，记号本身不显示；不是就照普通引用画。
struct MarkdownAlert {
    enum Kind: String, CaseIterable {
        case note = "NOTE", tip = "TIP", important = "IMPORTANT", warning = "WARNING", caution = "CAUTION"

        /// 按 GitHub 中文界面的叫法。
        var title: String {
            switch self {
            case .note: return "注意"
            case .tip: return "提示"
            case .important: return "重要"
            case .warning: return "警告"
            case .caution: return "谨慎"
            }
        }

        var symbol: String {
            switch self {
            case .note: return "info.circle"
            case .tip: return "lightbulb"
            case .important: return "exclamationmark.bubble"
            case .warning: return "exclamationmark.triangle"
            case .caution: return "exclamationmark.octagon"
            }
        }

        var color: Color {
            switch self {
            case .note: return Color(.systemBlue)
            case .tip: return Color(.systemGreen)
            case .important: return Color(.systemPurple)
            case .warning: return Color(.systemOrange)
            case .caution: return Color(.systemRed)
            }
        }
    }

    let kind: Kind
    /// 去掉记号后的正文；记号单独一行时第一段整段去掉。
    let blocks: [RichMarkdownBlock]

    init?(blocks: [RichMarkdownBlock]) {
        guard case .paragraph(let inlines)? = blocks.first else { return nil }
        // 解析器可能把记号拆成几段文字（"[" "!NOTE" "]"），先把开头连着的文字拼起来，拼到 "]" 为止。
        var prefix = "", used = 0
        for inline in inlines {
            guard case .text(let text) = inline else { break }
            prefix += text; used += 1
            if prefix.contains("]") { break }
        }
        let trimmed = prefix.drop(while: \.isWhitespace)
        guard trimmed.hasPrefix("[!"), let close = trimmed.firstIndex(of: "]"),
              let kind = Kind(rawValue: trimmed[trimmed.index(trimmed.startIndex, offsetBy: 2)..<close].uppercased()) else { return nil }
        var rest = Array(inlines.dropFirst(used))
        let tail = String(trimmed[trimmed.index(after: close)...]).drop(while: \.isWhitespace)
        if !tail.isEmpty { rest.insert(.text(String(tail)), at: 0) }
        while let first = rest.first, first == .softBreak || first == .lineBreak { rest.removeFirst() }
        self.kind = kind
        self.blocks = (rest.isEmpty ? [] : [.paragraph(rest)]) + blocks.dropFirst()
    }
}

#if DEBUG
/// 压测探针看（第 50 条，10-19）：最慢那几帧里新建了几个表格排版、量了几行、记着的用了几行，新建了几个代码框，
/// 列表、表格退回整段解析几次。只记录，不改行为。
enum RichBlockCounters {
    nonisolated(unsafe) static var tableCaches = 0, tableRowsMeasured = 0, tableRowsRemembered = 0
    nonisolated(unsafe) static var codeViews = 0, tailWholeParses = 0
    nonisolated(unsafe) static var tableChunkDraws = 0, tableDrawMS = 0.0
    nonisolated(unsafe) static var tableChunkTrims = 0, tableResidentPixels = 0
    nonisolated(unsafe) static var tableWidthChanges = 0, tableRowsReflowed = 0
}
#endif

private struct MarkdownHTMLBlock: View {
    let source: String

    var body: some View {
        Group {
            if source.utf16.count > RichTextRenderBudget.maxInlineAttributedUTF16 {
                LargePlainTextKitView(
                    text: source.isEmpty ? " " : source,
                    font: .monospacedSystemFont(ofSize: 16, weight: .regular),
                    color: .secondaryLabel,
                    maximumHeight: 320
                )
            } else {
                Text(source.isEmpty ? " " : source)
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color(.secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 8)
        )
    }
}

