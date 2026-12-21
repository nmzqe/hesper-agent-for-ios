import SwiftUI
import UIKit

/// "+"菜单和旁边几个按钮要输入栏去弹的东西（相机、相册、文件、Agent 说明、对话设置、这个对话的文件夹）。
enum ComposerMenuAction {
    case camera
    case photo
    case file
    case advancedTools
    case conversationSettings
    /// 第 313 条：输入框下面的文件夹按钮。
    case folder
}

/// 输入栏的"+"（10-23 第三轮）：点了从旁边弹系统小菜单。第二轮是从底下弹的大面板（上面三格、下面开关），
/// 和 Claude 的几乎一样（用户："不要照抄claude"），换成 iOS 自带的菜单样子。
/// 第 69 条（10-23 用户："不要吧所有的东西都放到对话框的加号里面 多一个对话设置栏目"）：只留附件三项和常用提示词；
/// 第 84 条（10-26 用户："常用提示词去了吧"，确认后"去掉"）：常用提示词连同管理页一起去掉，只剩附件三项。
/// 联网搜索、Agent 模式、上下文与记忆搬进对话设置，对话设置的入口是"+"旁边的按钮（`ConversationSettingsButton`）。
struct ComposerPlusMenu: View {
    let canAttachImage: Bool
    let canAttachFile: Bool
    let onAction: (ComposerMenuAction) -> Void
    @Environment(\.appThemeStyle) private var theme

    var body: some View {
        Menu {
            Section {
                // 第 312 条（12-02 用户定）：回答时也能加附件，加的留在输入框里等下次发送。
                Button { onAction(.camera) } label: { Label("拍照", systemImage: "camera") }
                    .disabled(!canAttachImage || !UIImagePickerController.isSourceTypeAvailable(.camera))
                Button { onAction(.photo) } label: { Label("照片", systemImage: "photo") }
                    .disabled(!canAttachImage)
                Button { onAction(.file) } label: { Label("文件", systemImage: "doc") }
                    .disabled(!canAttachFile)
            }
        } label: {
            ComposerRoundIcon(systemImage: "plus")
        }
        .accessibilityLabel("更多功能")
        .accessibilityHint("附件")
    }

}

/// "+"旁边的"对话设置"（第 69 条）：点了打开对话设置（这个对话的联网、Agent 模式、长期记忆、上下文压缩……）。
/// 第 312 条（12-02 用户定）：回答时也能点开、能改，改的设置这次回答不用，回答完或停下后下一次发送 / 重试才用。
struct ConversationSettingsButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ComposerRoundIcon(systemImage: "slider.horizontal.3")
        }
        .buttonStyle(.plain)
        .accessibilityLabel("对话设置")
        .accessibilityHint("联网搜索、\(AdvancedTools.displayName)、长期记忆、上下文压缩")
    }
}

/// 对话设置旁边的文件夹（第 313 条，12-02 用户："这两个常驻得了 不开启agent两个都灰色"）：一直在。
/// Agent 开着时点了看这个对话的文件夹（回答时也能点）；没开时是灰的，点了和点灰的 Agent 一样（`ChatView.performComposerAction`）。
struct ConversationFolderButton: View {
    let isActive: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ComposerRoundIcon(systemImage: "folder", isDimmed: !isActive)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("文件夹")
        .accessibilityHint(isActive ? "这个对话的文件夹" : "打开\(AdvancedTools.displayName)后可用")
    }
}

/// 输入栏左下角的圆圈图标（"+"、对话设置、文件夹），一个样子；文件夹在 Agent 没开时是灰的。
private struct ComposerRoundIcon: View {
    let systemImage: String
    var isDimmed = false
    @Environment(\.appThemeStyle) private var theme

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(isDimmed ? theme.secondaryText : theme.primaryText)
            .frame(width: 34, height: 34)
            .overlay { Circle().stroke(theme.border, lineWidth: 0.5) }
            .frame(width: 40, height: 44)
            .contentShape(Rectangle())
    }
}

/// Agent 模式的说明（10-21 用户定：点了先弹一段说明 + 打开 / 关闭，不直接开关）。
struct AdvancedToolsSheet: View {
    let isEnabled: Bool
    /// 第 255 条：开着"完全权限"时多一行"完全权限已打开 >"，点了去 Agent 模式设置页。
    var fullPermission: Bool = false
    /// 第 313 条：请求格式用不了 Agent 时，底下不放打开 / 关闭，写这句。
    var unavailableReason: String? = nil
    var onOpenSettings: () -> Void = {}
    let onSelect: (Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appThemeStyle) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: AdvancedTools.composerSystemImage)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(theme.secondaryText)
                Text(AdvancedTools.displayName)
                    .font(.headline)
                    .foregroundStyle(theme.primaryText)
                Spacer()
                Text(unavailableReason != nil ? "用不了" : (isEnabled ? "已打开" : "已关闭"))
                    .font(.footnote.monospaced())
                    .foregroundStyle(theme.secondaryText)
            }
            Text(AdvancedTools.panelSummary)
                .font(.subheadline)
                .foregroundStyle(theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            if fullPermission {
                Button {
                    onOpenSettings()
                    dismiss()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "lock.open")
                            .font(.subheadline)
                        Text(AdvancedTools.fullPermissionPanelLine)
                            .font(.subheadline)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(theme.secondaryText)
                    }
                    .foregroundStyle(theme.primaryText)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .background(theme.controlSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
            if let unavailableReason {
                Text(unavailableReason)
                    .font(.subheadline)
                    .foregroundStyle(theme.primaryText)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Button {
                    onSelect(!isEnabled)
                    dismiss()
                } label: {
                    Text(isEnabled ? "关闭 \(AdvancedTools.displayName)" : "打开 \(AdvancedTools.displayName)")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(isEnabled ? theme.primaryText : Color.white)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(isEnabled ? theme.controlSurface : theme.accent,
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 24)
        .padding(.bottom, 12)
        .background(theme.screenBackground)
    }
}

/// 输入框上面那条询问（第 52 条，10-22 用户："不要变成消息的样子 改成像 codex 那样对话框上 三个选项"）：
/// 第一行写 AI 想干什么（"AI 想打开：网址""AI 想在 某站 上：点…"），下面是模型的说明 / 收件地址，
/// 三个按钮"允许 / 始终允许 / 不允许"；强制问的（唤起 App、网页邮箱里发送、第一次开数字地址 / 本地名字）只有"允许 / 不允许"。
/// 询问卡上用户点了哪一行。
enum ToolPermissionChoice: Equatable {
    case allow
    case allowAlways
    /// "所有对话始终允许"（第 68 条）：只有工具权限的询问有。
    case allowEverywhere
    case deny
    /// "其他"：这一步不做，这句话交给 AI。
    case other(String)
}

/// 询问卡（10-22 晚改：用户发来 Claude 手机版问答卡截图"就类似这种"；原来是一行标题 + 三个小胶囊按钮，用户嫌难看）。
/// 一句问话做大标题，灰框里是要开的网址 / 要点的按钮 / 代码开头，下面每个选项一行（粗体名字 + 一行后果），最后一行"其他"能写字给 AI。
/// 点哪一行就是选哪个。只问一次的那几种（数字地址、新收件人、唤起 App）没有"始终允许"。
struct ToolPermissionBar: View {
    let pending: ChatStore.PendingToolPermission
    /// 第 62 条：卡片出来时顶掉输入栏，输入栏上的停止按钮跟着没了，停止放到卡片最下面。
    var onStop: (() -> Void)? = nil
    let onAnswer: (ToolPermissionChoice) -> Void
    @Environment(\.appThemeStyle) private var theme
    @State private var otherText = ""
    @State private var isShowingDetails = false

    var body: some View {
        AskCard {
            // 第 237 条（11-18 用户定的样子）：右上角 × 终止这次回答（原来最下面的"停止回答"去掉）；
            // 卡片上只放问题、提示、"详细信息"和选项；AI 写的话、要填的字、完整网址都在"详细信息"里。
            HStack(alignment: .top) {
                AskCardTopLine(icon: icon, text: topLine)
                Spacer(minLength: 4)
                if let onStop {
                    Button(action: onStop) {
                        Image(systemName: "xmark")
                            .font(.footnote.weight(.semibold))
                            .frame(width: 30, height: 30)
                            .background(Circle().fill(theme.controlSurface))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(theme.secondaryText)
                    .accessibilityLabel("停止这次回答")
                }
            }
            Text(pending.question.isEmpty ? pending.title : pending.question)
                .font(.title3.weight(.semibold))
                .foregroundStyle(theme.primaryText)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 8)
            // App 自己写的提示（发邮件时"发给这些人，请仔细核对"这类）留在卡片上；AI 写的话收进"详细信息"。
            if !messageIsFromAI, !pending.message.isEmpty {
                Text(pending.message)
                    .font(.footnote)
                    .foregroundStyle(theme.secondaryText)
                    .lineLimit(4)
                    .padding(.bottom, 6)
            }
            // 10-22 下午用户定：这次对话 AI 用过局域网沙箱之后，互联网网页上的询问都加这一行醒目提示。
            if let warning = pending.warning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 6)
                    .accessibilityLabel("提示：\(warning)")
            }
            // 第 344 条：高危命令把要跑的命令原样摆在卡片上（太长的看"详细信息"）。
            if pending.kind == .sshHighRisk, !pending.detail.isEmpty {
                Text(pending.detail)
                    .font(.footnote.monospaced())
                    .foregroundStyle(theme.primaryText)
                    .lineLimit(8)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(theme.controlSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .padding(.bottom, 6)
                    .accessibilityLabel("要运行的命令：\(pending.detail)")
            }
            if hasDetails {
                Button { isShowingDetails = true } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle")
                        VStack(alignment: .leading, spacing: 2) {
                            Text("详细信息")
                                .font(.callout)
                            Text("点开看 AI 要做什么、为什么")
                                .font(.caption)
                                .foregroundStyle(theme.secondaryText)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(theme.secondaryText)
                    }
                    .foregroundStyle(Color.accentColor)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("详细信息，点开看 AI 要做什么、为什么")
                Divider()
            }
            if pending.kind == .sshHighRisk {
                // 第 344 条（12-14 用户："ok 本次对话ok 一直ok 不ok"）。
                AskOptionRow(label: "允许", description: "只这一次。") { onAnswer(.allow) }
                AskOptionRow(label: "本次对话允许", description: "这个对话里的高危命令不再单独问，照你的 SSH 权限设置走。") { onAnswer(.allowAlways) }
                AskOptionRow(label: "一直允许", description: "以后所有对话的高危命令不再单独询问，可在工具权限中改回。") { onAnswer(.allowEverywhere) }
                AskOptionRow(label: "不允许", description: "这条不跑，AI 会知道你不同意。") { onAnswer(.deny) }
            } else if pending.kind == .sshHostKey {
                // 第 329 条（SSH）：指纹变了只有"继续 / 不继续"。
                AskOptionRow(label: "继续", description: "记住新的指纹，AI 接着干。") { onAnswer(.allow) }
                AskOptionRow(label: "不继续", description: "这条命令不跑，AI 会知道你没同意，接着干别的。") { onAnswer(.deny) }
            } else if pending.usesConversationOptions {
                AskOptionRow(label: "允许", description: pending.allowOnceNote) { onAnswer(.allow) }
                AskOptionRow(label: "本次对话允许，不再询问", description: "这个对话里不再为这事问你。") { onAnswer(.allowAlways) }
                AskOptionRow(label: "拒绝", description: pending.denyNote) { onAnswer(.deny) }
            } else {
                AskOptionRow(label: "允许", description: allowCoversConversation ? "这个对话里不再问。" : "只这一次。") { onAnswer(.allow) }
                if let note = pending.alwaysAllowNote {
                    // 第 68 条（10-23 用户选"两种都给"）：工具权限的询问分"这个对话 / 所有对话"两行；浏览器危险动作的"这一类"只有一行。
                    AskOptionRow(label: pending.kind == .subagentReview ? "这批同类都同意"
                                    : pending.everywhereNote == nil ? "始终允许" : "这个对话始终允许",
                                 description: alwaysDescription(note)) { onAnswer(.allowAlways) }
                }
                if let note = pending.everywhereNote {
                    AskOptionRow(label: "所有对话始终允许", description: note + "，设置里能改回。") { onAnswer(.allowEverywhere) }
                }
                AskOptionRow(label: "不允许", description: "AI 会知道你不同意，自己换办法。") { onAnswer(.deny) }
            }
            AskOtherRow(description: "告诉 AI 你想让它怎么做，这一步先不做。", placeholder: "比如：先别点，问问我再说", text: $otherText,
                        onSend: { text in onAnswer(.other(text)) })
                .padding(.bottom, 6)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("询问：\(pending.question.isEmpty ? pending.title : pending.question)")
        .sheet(isPresented: $isShowingDetails) {
            AskDetailsSheet(pending: pending)
        }
    }

    /// 有 AI 写的话或 App 解析出来的内容才放"详细信息"那一行。
    private var hasDetails: Bool {
        !pending.aiExplanation.isEmpty || !pending.aiPurpose.isEmpty || !pending.appDetailItems.isEmpty
    }

    /// "读你放的文件"（第 83 条）：点"允许"就是这个对话都允许，没有单独的"这个对话始终允许"。
    private var allowCoversConversation: Bool {
        if case let .toolPermission(group) = pending.kind { return group.allowCoversConversation }
        return false
    }

    /// 工具权限那种，下面那行是模型写给用户的话；浏览器自己问的（危险动作、数字地址、唤起 App）是 App 的说明。
    private var messageIsFromAI: Bool {
        if case .toolPermission = pending.kind { return true }
        return false
    }

    private var topLine: String {
        // 第 329 条：子代理问的写上是哪个子代理（几个子代理的卡片排队，一张一张出）。
        let prefix = pending.subagentTitle.map { "子代理「\($0)」 · " } ?? ""
        switch pending.kind {
        case let .toolPermission(group): return prefix + "\(group.title) · 等你同意"
        case .browserAction, .openApp: return prefix + "浏览器 · 等你同意"
        case .numericHost: return prefix + "浏览器 · 这次对话只问一次"
        case .localRedirect: return prefix + "浏览器 · 网页要跳进局域网"
        case .mailLink: return prefix + "浏览器 · 邮件里的链接"
        case .subagentReview: return prefix + (pending.reviewAgreedByMain ? "主 AI 同意了，再问你" : "主 AI 拿不准，问你")
        case .sshHostKey: return prefix + "SSH · 服务器指纹变了"
        case .sshHighRisk: return prefix + "SSH · 高危命令"
        }
    }

    private func alwaysDescription(_ note: String) -> String {
        if case .browserAction = pending.kind { return note + "，设置里能改回。" }
        return note + "。"
    }

    private var icon: String {
        switch pending.kind {
        case let .toolPermission(group):
            switch group {
            case .javaScript: return "chevron.left.forwardslash.chevron.right"
            case .browser: return "globe"
            case .webDownload: return "arrow.down.doc"
            case .webUpload: return "arrow.up.doc"
            case .conversationSearch: return "magnifyingglass"
            case .userFiles: return "folder"
            case .fileRead: return "doc.text"
            case .fileWrite: return "square.and.pencil"
            case .reminders: return "checklist"
            case .alarms: return "alarm"
            case .ssh: return "terminal"
            }
        case .browserAction: return "exclamationmark.bubble"
        case .openApp: return "arrow.up.forward.app"
        case .numericHost, .localRedirect: return "network"
        case .mailLink: return "envelope"
        case .subagentReview: return "person.2"
        case .sshHostKey: return "exclamationmark.shield"
        case .sshHighRisk: return "exclamationmark.triangle"
        }
    }
}

/// AI 问你问题（10-22 晚，用户："我也想把问题的这个功能也加进去 你看着做吧"）：样子照 Claude 手机版问答卡。
/// 多道题时顶上"第 1 个，共 2 个"左右翻；每道题选完点"下一步"，最后一道是"提交"；× 是跳过（AI 自己定）。
struct UserQuestionSheet: View {
    let pending: ChatStore.PendingUserQuestions
    /// 见 `ToolPermissionBar.onStop`。
    var onStop: (() -> Void)? = nil
    let onFinish: ([UserQuestionAnswer]?) -> Void
    @Environment(\.appThemeStyle) private var theme
    @State private var page = 0
    @State private var selections: [Set<Int>]
    @State private var others: [String]
    @State private var otherChosen: [Bool]

    init(pending: ChatStore.PendingUserQuestions, onStop: (() -> Void)? = nil,
         onFinish: @escaping ([UserQuestionAnswer]?) -> Void) {
        self.pending = pending
        self.onStop = onStop
        self.onFinish = onFinish
        let count = pending.questions.count
        _selections = State(initialValue: Array(repeating: [], count: count))
        _others = State(initialValue: Array(repeating: "", count: count))
        _otherChosen = State(initialValue: Array(repeating: false, count: count))
    }

    private var question: UserQuestion { pending.questions[page] }
    private var isLast: Bool { page == pending.questions.count - 1 }

    var body: some View {
        AskCard {
            HStack(spacing: 6) {
                if pending.questions.count > 1 {
                    Button { page = max(0, page - 1) } label: { Image(systemName: "chevron.left").frame(width: 28, height: 28) }
                        .disabled(page == 0)
                        .accessibilityLabel("上一个问题")
                    Text("第 \(page + 1) 个，共 \(pending.questions.count) 个")
                        .font(.footnote)
                        .foregroundStyle(theme.secondaryText)
                    Button { page = min(pending.questions.count - 1, page + 1) } label: { Image(systemName: "chevron.right").frame(width: 28, height: 28) }
                        .disabled(isLast)
                        .accessibilityLabel("下一个问题")
                } else {
                    AskCardTopLine(icon: "questionmark.bubble", text: question.header.isEmpty ? "AI 想问你" : "AI 想问你 · \(question.header)")
                }
                Spacer(minLength: 4)
                Button { onFinish(nil) } label: {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.semibold))
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(theme.controlSurface))
                }
                .accessibilityLabel("跳过，让 AI 自己定")
            }
            .buttonStyle(.plain)
            .foregroundStyle(theme.secondaryText)
            .padding(.bottom, 6)
            Text(question.question)
                .font(.title3.weight(.semibold))
                .foregroundStyle(theme.primaryText)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 4)
            if question.multiSelect {
                Text("可以选多个")
                    .font(.caption)
                    .foregroundStyle(theme.secondaryText)
                    .padding(.bottom, 2)
            }
            ForEach(Array(question.options.enumerated()), id: \.offset) { index, option in
                AskOptionRow(label: option.label, description: option.description, isSelected: selections[page].contains(index)) {
                    choose(index)
                }
            }
            AskOtherRow(description: "自己写给 AI。", placeholder: "写你的想法", isSelected: otherChosen[page],
                        text: $others[page], onBegin: { beginOther() })
                .id(page)
            HStack {
                if let onStop {
                    AskStopButton(action: onStop)
                }
                Spacer()
                Button {
                    if !isLast {
                        page += 1
                    } else if let answers {
                        onFinish(answers)
                    } else if let unanswered = pending.questions.indices.first(where: { !isAnswered($0) }) {
                        // 用箭头跳过了前面的题：翻回第一道没答的，不当成跳过。
                        page = unanswered
                    }
                } label: {
                    Label(isLast ? "提交" : "下一步", systemImage: isLast ? "checkmark" : "arrow.right")
                        .labelStyle(.titleAndIcon)
                        .font(.callout.weight(.semibold))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(isAnswered(page) ? Color.accentColor : theme.controlSurface))
                        .foregroundStyle(isAnswered(page) ? Color.white : theme.secondaryText)
                }
                .buttonStyle(.plain)
                .disabled(!isAnswered(page))
            }
            .padding(.vertical, 10)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("AI 的问题：\(question.question)")
    }

    private func choose(_ index: Int) {
        if question.multiSelect {
            if selections[page].contains(index) { selections[page].remove(index) } else { selections[page].insert(index) }
        } else {
            selections[page] = [index]
            otherChosen[page] = false
        }
    }

    private func beginOther() {
        if !question.multiSelect { selections[page] = [] }
        otherChosen[page] = true
    }

    private func isAnswered(_ index: Int) -> Bool {
        !selections[index].isEmpty || (otherChosen[index] && !others[index].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private var answers: [UserQuestionAnswer]? {
        guard pending.questions.indices.allSatisfy(isAnswered) else { return nil }
        return pending.questions.indices.map { index in
            let other = others[index].trimmingCharacters(in: .whitespacesAndNewlines)
            return UserQuestionAnswer(selected: selections[index].sorted().map { pending.questions[index].options[$0].label },
                                      other: otherChosen[index] && !other.isEmpty ? String(other.prefix(500)) : nil)
        }
    }
}

/// 询问卡、问题卡共用的外框：大圆角、和输入框一样的底色、细边。
struct AskCard<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.appThemeStyle) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(theme.composerSurface)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(theme.border, lineWidth: 0.5)
        }
    }
}

/// 卡片最下面的"停止回答"（第 62 条）：和输入栏上的停止按钮一样，这次回答停下，卡片收掉。
struct AskStopButton: View {
    let action: () -> Void
    @Environment(\.appThemeStyle) private var theme

    var body: some View {
        Button(action: action) {
            Label("停止回答", systemImage: "stop.circle")
                .font(.callout)
                .foregroundStyle(theme.secondaryText)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("停止这次回答")
    }
}

/// 卡片顶上那行小字："浏览器 · 等你同意"。
struct AskCardTopLine: View {
    let icon: String
    let text: String
    @Environment(\.appThemeStyle) private var theme

    var body: some View {
        Label(text, systemImage: icon)
            .font(.footnote)
            .foregroundStyle(theme.secondaryText)
            .padding(.bottom, 6)
    }
}

/// 询问卡的"详细信息"（第 237 条，11-18 用户："点开先展示ai说的意图 然后是app解析"）：
/// 上面是 AI 自己写的（给用户的说明、目的），下面是 App 按规则解析出来的每一步，要填的字、完整网址、代码给全文。
struct AskDetailsSheet: View {
    let pending: ChatStore.PendingToolPermission
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if !pending.aiExplanation.isEmpty || !pending.aiPurpose.isEmpty {
                    Section {
                        if !pending.aiExplanation.isEmpty { row("给你的说明", pending.aiExplanation) }
                        if !pending.aiPurpose.isEmpty { row("它说的目的", pending.aiPurpose) }
                    } header: {
                        Text("AI 的说明")
                    } footer: {
                        Text("这是 AI 自己写的，不一定准。以下面 App 看到的为准。")
                    }
                }
                if !pending.appDetailItems.isEmpty {
                    Section {
                        ForEach(Array(pending.appDetailItems.enumerated()), id: \.offset) { _, item in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(item.title)
                                    .font(.callout)
                                    .fixedSize(horizontal: false, vertical: true)
                                if !item.body.isEmpty {
                                    Text(item.body)
                                        .font(item.body.allSatisfy(\.isASCII) ? .footnote.monospaced() : .footnote)
                                        .textSelection(.enabled)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 8)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(.tertiarySystemFill)))
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    } header: {
                        Text("App 看到它要做的")
                    }
                }
            }
            .navigationTitle("详细信息")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private func row(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .padding(.vertical, 2)
    }
}

/// 一行选项：粗体名字 + 一行后果，上面一条细线；整行可点。
struct AskOptionRow: View {
    let label: String
    let description: String
    var isSelected = false
    let action: () -> Void
    @Environment(\.appThemeStyle) private var theme

    var body: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(label)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(isSelected ? Color.accentColor : theme.primaryText)
                    if !description.isEmpty {
                        Text(description)
                            .font(.subheadline)
                            .foregroundStyle(theme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .top) { Rectangle().fill(theme.border).frame(height: 0.5) }
        .accessibilityLabel(label)
        .accessibilityHint(description)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// 最后一行"其他"：点了在这一行里打字。询问卡（onSend 有值）点"发送"就交卷；问题卡（onSend 为 nil）只记下文字，靠"下一步 / 提交"交。
struct AskOtherRow: View {
    let description: String
    let placeholder: String
    var isSelected = false
    @Binding var text: String
    var onBegin: () -> Void = {}
    var onSend: ((String) -> Void)? = nil
    @Environment(\.appThemeStyle) private var theme
    @State private var isWriting = false
    @FocusState private var focused: Bool

    var body: some View {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        VStack(alignment: .leading, spacing: 0) {
            AskOptionRow(label: "其他", description: description, isSelected: isSelected || (isWriting && onSend != nil)) {
                isWriting = true
                onBegin()
                focused = true
            }
            if isSelected || (isWriting && onSend != nil) {
                HStack(alignment: .bottom, spacing: 8) {
                    TextField(placeholder, text: $text, axis: .vertical)
                        .lineLimit(1...4)
                        .font(.body)
                        .focused($focused)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(theme.border, lineWidth: 0.5))
                    if focused {
                        // 第 321 条：问答卡、询问卡的"其他"框打字时也能收键盘（问答卡的"下一步 / 提交"常被键盘挡住）。
                        KeyboardHideButton(height: 36) { focused = false }
                    }
                    if let onSend {
                        Button("发送") { onSend(trimmed) }
                            .font(.callout.weight(.semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background(Capsule().fill(trimmed.isEmpty ? theme.controlSurface : Color.accentColor))
                            .foregroundStyle(trimmed.isEmpty ? theme.secondaryText : Color.white)
                            .buttonStyle(.plain)
                            .disabled(trimmed.isEmpty)
                    }
                }
                .padding(.bottom, 10)
            }
        }
    }
}

/// 第 321 条（12-10 用户："就是收起键盘 你看看这个收不起来的难受死了"、"放到发送框 但是用乙的样子"）：
/// 打字时收键盘的"⌨ 收起"，和输入栏上 Agent 一个样子；只在输入框有焦点（键盘弹出）时放出来，回车照旧换行。
/// 正常聊天放在发送键左边（`ChatView.composerBottomRow`），问答卡、询问卡放在"其他"框右边（`AskOtherRow`）。
struct KeyboardHideButton: View {
    /// 点的范围多高：输入栏那排是 44；卡片里和"其他"框一样高（36），免得一出来把框往下顶。
    var height: CGFloat = 44
    let action: () -> Void
    @Environment(\.appThemeStyle) private var theme

    var body: some View {
        Button(action: action) {
            Label("收起", systemImage: "keyboard.chevron.compact.down")
                .labelStyle(.titleAndIcon)
                .font(.caption.weight(.medium))
                .foregroundStyle(theme.secondaryText)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(theme.controlSurface, in: Capsule())
                .frame(height: height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("收起键盘")
    }
}

struct PendingAttachmentStrip: View {
    let attachments: [ChatAttachment]
    let parsingState: (ChatAttachment) -> PendingAttachmentParsingState?
    /// 第 79 条：超了上限的标红、带叹号，点开看详情。
    var limitIssue: (ChatAttachment) -> AttachmentLimitIssue? = { _ in nil }
    var onShowLimit: (AttachmentLimitIssue) -> Void = { _ in }
    let onRemove: (ChatAttachment) -> Void
    @Environment(\.appThemeStyle) private var theme

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                chips
            }
            // 带叹号的都在后面（按加进来的顺序数），常在屏幕外；出现时把第一个滚进来。
            .onChange(of: attachments.first { limitIssue($0) != nil }?.id) { _, flaggedID in
                guard let flaggedID else { return }
                withAnimation(.easeOut(duration: 0.25)) {
                    proxy.scrollTo(flaggedID)
                }
            }
        }
    }

    private var chips: some View {
        HStack(spacing: 8) {
            ForEach(attachments) { attachment in
                let issue = limitIssue(attachment)
                HStack(spacing: 7) {
                    Button {
                        if let issue { onShowLimit(issue) }
                    } label: {
                        HStack(spacing: 7) {
                            FileTypeIcon(name: attachment.displayName, height: 24, kind: attachment.kind == .image ? .image : nil)

                            VStack(alignment: .leading, spacing: 1) {
                                Text(attachment.displayName)
                                    .font(.caption)
                                    .foregroundStyle(theme.primaryText)
                                    .lineLimit(1)
                                if let issue {
                                    Label(issue == .tooLong ? "太长了" : "超出上限", systemImage: "exclamationmark.circle.fill")
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(Color.red)
                                        .labelStyle(TightLabelStyle())
                                } else {
                                    attachmentStatus(attachment)
                                }
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(issue == nil)
                    .accessibilityHint(issue == nil ? "" : "点开看为什么不能发")

                    Button {
                        onRemove(attachment)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(theme.secondaryText)
                            .frame(width: 32, height: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("移除附件")
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .background(theme.controlSurface, in: RoundedRectangle(cornerRadius: 8))
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(issue == nil ? theme.border : Color.red.opacity(0.6), lineWidth: issue == nil ? 0.5 : 1)
                }
                .id(attachment.id)
            }
        }
        .padding(.horizontal, 1)
    }

    @ViewBuilder
    private func attachmentStatus(_ attachment: ChatAttachment) -> some View {
        switch parsingState(attachment) {
        case .parsing, .compressing, .copying:
            HStack(spacing: 4) {
                ProgressView()
                    .controlSize(.mini)
                Text(progressText(parsingState(attachment)))
            }
            .font(.caption2)
            .foregroundStyle(theme.secondaryText)
            .accessibilityElement(children: .combine)
        case let .ready(encoding?):
            Text("\(encoding.title) · \(attachment.formattedByteCount)")
                .font(.caption2)
                .foregroundStyle(theme.secondaryText)
                .accessibilityLabel("按 \(encoding.title) 解析")
        case .failed:
            Label("解析失败", systemImage: "exclamationmark.circle.fill")
                .font(.caption2)
                .foregroundStyle(.red)
        case .ready(nil), .none:
            // 第 83 条：开着 Agent 加的文件不解析，发送时放进对话文件夹。拷完就写"已放入文件夹"（10-26 用户定的说法，
            // 其实这时在暂存处，按发送才进当时那个对话的文件夹）。
            Text(attachment.isInConversationFolder ? "\(attachment.formattedByteCount) · 已放入文件夹" : attachment.formattedByteCount)
                .font(.caption2)
                .foregroundStyle(theme.secondaryText)
        }
    }

    private func progressText(_ state: PendingAttachmentParsingState?) -> String {
        switch state {
        case .compressing: return "正在压缩…"
        case .copying: return "正在放进文件夹…"
        default: return "正在解析…"
        }
    }
}

struct MessageEditorSheet: View {
    let message: ChatMessage
    let onCancel: () -> Void
    let onSave: (String) -> Void
    /// 第 72 条（10-23 用户："编辑完了后左上角最好多一个立即发送"，"取消"也留着）：只编辑自己的消息时有，
    /// 存成新版本后马上重新回答；"保存"照旧只改字。装机后用户："这俩连一起了还有我建议不要和那行字放一起"，
    /// "我的意思是 这三个放到那行字的下面 然后三个均分这一行 按键颜色啥的都一样"——标题栏只留标题，
    /// 取消 / 立即发送 / 保存在标题下面一行平分、一个样子（编辑 AI 回答时是取消 / 保存两个）。
    let onSend: ((String) -> Void)?
    @Environment(\.appThemeStyle) private var theme
    @State private var text: String

    init(
        message: ChatMessage,
        initialText: String,
        onCancel: @escaping () -> Void,
        onSave: @escaping (String) -> Void,
        onSend: ((String) -> Void)? = nil
    ) {
        self.message = message
        self.onCancel = onCancel
        self.onSave = onSave
        self.onSend = onSend
        _text = State(initialValue: initialText)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                HStack(spacing: 10) {
                    rowButton("取消", action: onCancel)
                    if let onSend {
                        rowButton("立即发送") { onSend(text) }
                            .disabled(isBlank)
                    }
                    rowButton("保存") { onSave(text) }
                        .disabled(isBlank)
                }

                TextEditor(text: $text)
                    .scrollContentBackground(.hidden)
                    .foregroundStyle(theme.primaryText)
                    .padding(10)
                    .background(theme.composerSurface, in: RoundedRectangle(cornerRadius: 8))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(theme.border, lineWidth: 0.5)
                    }
            }
            .padding(16)
            .background(theme.screenBackground)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func rowButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.body.weight(.medium))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .tint(theme.accent)
    }

    private var isBlank: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var title: String {
        switch message.role {
        case .user:
            return "编辑用户消息"
        case .assistant:
            return "编辑助手回复"
        case .system:
            return "编辑消息"
        }
    }
}

/// 图标和字挨得近一点（附件卡片里那行小字用）。
private struct TightLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) {
            configuration.icon
            configuration.title
        }
    }
}
