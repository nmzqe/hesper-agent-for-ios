import SwiftUI

/// 右上角用量环要的数（第 55 条，10-22 用户要"像 Claude 那样"）。
struct ContextUsageSnapshot: Equatable, Sendable {
    var usedTokens: Int
    var windowTokens: Int
    var thresholdTokens: Int
    /// 压过几次（第 206 条，11-16 用户："把图2的说明改成 压缩次数 n次 可以为0"）：当前这条线上"上下文已压缩"那几行，
    /// 和聊天里看到的一样多；老版本压过却没留下那一行的对话至少算 1。
    var compactionCount: Int
    var canCompact: Bool

    var fraction: Double {
        windowTokens > 0 ? min(1, Double(usedTokens) / Double(windowTokens)) : 0
    }

    var thresholdFraction: Double {
        windowTokens > 0 ? min(1, Double(thresholdTokens) / Double(windowTokens)) : 1
    }

    var percentage: Int { Int((fraction * 100).rounded()) }
}

extension CompactionEngine {
    func usageSnapshot(session: ChatSession, configuration: APIConfiguration) -> ContextUsageSnapshot {
        let usage = contextUsage(session: session, configuration: configuration)
        return ContextUsageSnapshot(
            usedTokens: usage.tokens,
            windowTokens: configuration.effectiveContextWindowTokens,
            thresholdTokens: configuration.automaticCompactionTokenThreshold,
            compactionCount: max(session.compactionMarkerCount, session.activeCompactState == nil ? 0 : 1),
            canCompact: canCompact(session)
        )
    }
}

/// 聊天页右上角的用量：写"现在用了多少 ÷ 上下文窗口"的百分比（10-23 第二轮以前是小圆环），快到压缩线变橙、过线变红；点开看数、手动压缩。
/// 算数放在后台，只在对话真的变了（多了消息、回答写完、压缩过、换了模型或线）时重算，流式输出时不跟着算。
/// 第 183 条（11-13）：回答还在写时，每调完一批工具用 ChatStore 算好的数（`liveContextTokens`）更新一次。
struct ContextUsageRing: View {
    @ObservedObject var store: ChatStore
    @Environment(\.appThemeStyle) private var theme
    @State private var snapshot: ContextUsageSnapshot?
    @State private var showingDetails = false
    /// 第 216 条：缓存命中，弹出框打开时从用量账本读一次（nil = 还没读完）。
    @State private var cacheHits: UsageCacheHits?

    private struct Key: Hashable {
        var sessionID: UUID
        var messageCount: Int
        var lastMessageID: UUID?
        var lastMessageIsStreaming: Bool
        var lastContextTokenCount: Int?
        var liveTokens: Int?
        var compactStateID: UUID?
        var configurationID: UUID
        var model: String
        var windowTokens: Int
        var thresholdTokens: Int
        var tokenSource: ContextTokenSource
    }

    var body: some View {
        if let session = store.selectedSession,
           !session.messages.isEmpty,
           case let configuration = store.currentConversationConfiguration,
           configuration.protocolMode.category == .chat {
            let key = Key(
                sessionID: session.id,
                messageCount: session.messages.count,
                lastMessageID: session.messages.last?.id,
                lastMessageIsStreaming: session.messages.last?.isStreaming ?? false,
                lastContextTokenCount: session.messages.last?.contextTokenCount,
                liveTokens: session.messages.last.flatMap { $0.isStreaming ? store.liveContextTokens[$0.id] : nil },
                compactStateID: session.activeCompactState?.id,
                configurationID: configuration.id,
                model: configuration.model,
                windowTokens: configuration.effectiveContextWindowTokens,
                thresholdTokens: configuration.automaticCompactionTokenThreshold,
                tokenSource: configuration.contextTokenSource
            )
            Button {
                showingDetails = true
            } label: {
                // 10-23 第二轮：原来是一个细环，用的很少时只剩一个小点，看着像在转圈加载。改成直接写百分比。
                Text(snapshot.map { "\($0.percentage)%" } ?? "–")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(usageColor)
                    .frame(minWidth: 36, minHeight: 48)
                    .contentShape(Rectangle())
                    .animation(.easeOut(duration: 0.2), value: snapshot)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("上下文用量")
            .accessibilityValue(snapshot.map { "\($0.percentage)%" } ?? "")
            .task(id: key) {
                let engine = store.compactionEngine
                let liveTokens = key.liveTokens
                snapshot = await Task.detached(priority: .utility) {
                    var snapshot = engine.usageSnapshot(session: session, configuration: configuration)
                    if let liveTokens { snapshot.usedTokens = liveTokens }
                    return snapshot
                }.value
            }
            .popover(isPresented: $showingDetails) {
                details
                    .presentationCompactAdaptation(.popover)
                    .task {
                        cacheHits = nil
                        cacheHits = await ConversationDatabase.shared.usageCacheHits(sessionID: session.id)
                    }
            }
        }
    }

    /// 平时是次要文字的颜色；离压缩线 10% 以内变橙，过了变红。
    private var usageColor: Color {
        guard let snapshot else { return theme.secondaryText }
        if snapshot.fraction >= snapshot.thresholdFraction {
            return .red
        }
        if snapshot.fraction >= snapshot.thresholdFraction - 0.1 {
            return .orange
        }
        return theme.secondaryText
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("上下文用量")
                .font(.headline)
            if let snapshot {
                // 第 84 条（10-26 用户："不要说是估算的"、"啥都别说"）：不写"约"、不写哪部分是估的；算法不变。
                row("已用", "\(APIConfiguration.formattedTokenLimit(snapshot.usedTokens)) / \(APIConfiguration.formattedTokenLimit(snapshot.windowTokens))（\(snapshot.percentage)%）")
                row("压缩线", "\(APIConfiguration.formattedTokenLimit(snapshot.thresholdTokens))（\(Int((snapshot.thresholdFraction * 100).rounded()))%）")
                row("压缩次数", "\(snapshot.compactionCount) 次")
                // 第 216 条（11-26 用户："显示缓存命中率 然后没有对应的字段显示 “-”"）：接口没给缓存数的写"-"。
                // 11-27 用户"只显示这个累积的 而且不要说累积 就说 缓存命中率"：只留这个对话合计的一行。
                row("缓存命中率", UsageCacheHits.text(cacheHits?.total))
                Button {
                    showingDetails = false
                    store.compactSelectedSession()
                } label: {
                    Label(store.isCompacting ? "正在压缩" : "现在压缩", systemImage: "arrow.down.doc")
                        .frame(maxWidth: .infinity, minHeight: 40)
                }
                .buttonStyle(.bordered)
                .disabled(!snapshot.canCompact || store.isSending || store.isCompacting)
                if !snapshot.canCompact {
                    Text("最近 3 轮之前还没有能压的对话。")
                        .font(.caption2)
                        .foregroundStyle(theme.secondaryText)
                }
            } else {
                ProgressView()
            }
        }
        .padding(16)
        .frame(width: 260, alignment: .leading)
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
                .foregroundStyle(theme.secondaryText)
            Spacer()
            Text(value)
                .foregroundStyle(theme.primaryText)
        }
        .font(.subheadline)
    }
}
