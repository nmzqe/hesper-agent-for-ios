import SwiftUI

/// 附件超上限的详情页（第 79 条，2026-10-25）：点附件卡片上的叹号，或者带着叹号按发送时弹出。
/// 写清楚为什么不让发、上限多少、现在一共多少、哪几个超了；能执意发送的写清执意发送以后会怎样
/// （用户："这个最好在这个报错详情页面内写出来都"）。没有"移除"按钮（用户："这个移除的按钮不要这个"），删附件用卡片上的叉号。
struct AttachmentLimitSheet: View {
    let content: AttachmentLimitSheetContent
    let onSendAnyway: () -> Void
    let onClose: () -> Void
    @Environment(\.appThemeStyle) private var theme

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    header
                    if let bar = barValues {
                        LimitBar(value: bar.value, limit: bar.limit, limitLabel: bar.limitLabel, overLabel: bar.overLabel)
                    }
                    if !content.flaggedItems.isEmpty {
                        fileList
                    }
                    ForEach(sections, id: \.title) { section in
                        sectionView(section)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 28)
                .padding(.bottom, 16)
            }
            buttons
        }
        .background(theme.screenBackground)
    }

    // MARK: - 顶部

    private var title: String {
        content.issue == .tooLong ? "这条消息太长" : "附件超出上限"
    }

    private var headline: String {
        let report = content.report
        switch content.issue {
        case .overBudget:
            // 第 264 条（11-25 用户："可以去掉吧"）：不点名服务商，原来百炼的地址写"百炼一次"。
            return "这次的附件一共 \(Self.bytes(report.totalBytes))，一次最多能发 \(Self.bytes(report.limits.totalBytes))。"
        case .tooLong:
            let subject = content.flaggedItems.isEmpty ? "输入框里的字" : "这条消息连附件"
            guard let window = report.windowTokens, window > 0 else {
                return "\(subject)超过了这个模型一次能读的量。"
            }
            let ratio = Double(report.messageTokens) / Double(window)
            if ratio >= 1.1 {
                return "\(subject)大约是这个模型一次能读的 \(String(format: "%.1f", ratio)) 倍。"
            }
            return "\(subject)比这个模型一次能读的还多一点。"
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Color.red)
                Text(title)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(theme.primaryText)
            }
            Text(headline)
                .font(.body)
                .foregroundStyle(theme.primaryText)
                .fixedSize(horizontal: false, vertical: true)
            if content.issue == .tooLong, !content.modelName.isEmpty {
                Text("当前模型：\(content.modelName)")
                    .font(.footnote)
                    .foregroundStyle(theme.secondaryText)
            }
        }
    }

    /// 横条下面左边说灰色那段（上限），右边说红色那段（多出来的）。
    private var barValues: (value: Double, limit: Double, limitLabel: String, overLabel: String)? {
        let report = content.report
        switch content.issue {
        case .overBudget:
            let over = max(0, report.totalBytes - report.limits.totalBytes)
            return (Double(report.totalBytes), Double(report.limits.totalBytes),
                    "最多 \(Self.bytes(report.limits.totalBytes))", "多了 \(Self.bytes(over))")
        case .tooLong:
            guard let window = report.windowTokens, window > 0 else { return nil }
            return (Double(report.messageTokens), Double(window), "模型一次能读的量", "多出来的")
        }
    }

    // MARK: - 超出的文件

    private var fileList: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(content.issue == .tooLong ? "太长的是这几个" : "超出的是这几个")
                .font(.footnote.weight(.medium))
                .foregroundStyle(theme.secondaryText)
            VStack(spacing: 0) {
                ForEach(Array(content.flaggedItems.enumerated()), id: \.element.id) { index, item in
                    if index > 0 {
                        Divider().overlay(theme.subtleBorder).padding(.leading, 44)
                    }
                    HStack(spacing: 12) {
                        Image(systemName: item.isImage ? "photo" : "doc")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(theme.icon)
                            .frame(width: 20)
                        Text(item.name)
                            .font(.subheadline)
                            .foregroundStyle(theme.primaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 8)
                        Text(itemDetail(item))
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(theme.secondaryText)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 11)
                }
            }
            .background(theme.elevatedSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            Text("想少发一些，点输入框上方附件右边的叉号删掉就行。")
                .font(.footnote)
                .foregroundStyle(theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func itemDetail(_ item: AttachmentLimitReport.Item) -> String {
        if content.issue == .tooLong {
            if let characters = item.characters {
                return Self.characters(characters)
            }
            return item.isImage ? "图片" : Self.bytes(item.sentBytes)
        }
        return Self.bytes(item.sentBytes)
    }

    // MARK: - 说明

    private struct Section {
        var title: String
        var paragraphs: [String] = []
        var bullets: [String] = []
    }

    private var sections: [Section] {
        sectionsForIssue + (content.showsAgentHint ? [agentSection] : [])
    }

    /// 第 83 条（10-26 用户："未开启agent模式的时候 如果超限 我记得有个详细说明 可以在里面加上这个说明"）：只说明，不加按钮。
    private var agentSection: Section {
        Section(title: "打开\(AdvancedTools.displayName)就没有这个限制", paragraphs: [
            "在对话里打开“\(AdvancedTools.displayName)”后再加文件，文件不读成文字放进消息，原文件直接放进这个对话的文件夹，大小不限；AI 要看时用文件工具一段段读，用多少读多少。图片照旧直接发给模型。",
            "已经加进来的这几个要删掉，打开以后重新加。"
        ])
    }

    private var sectionsForIssue: [Section] {
        let report = content.report
        let sizeNote = "大小按真正发出去的算：文件算读出来的文字和图片，照片算压缩后的，所以可能和文件本身的大小不一样。"
        switch content.issue {
        case .overBudget where report.limits.isDashScope:
            return [
                Section(title: "为什么有上限", paragraphs: [
                    // 第 264 条：不点名服务商（原来写"百炼这个地址（dashscope）""百炼一定拒收"）。
                    "你用的这个服务地址一次最多只收 16 MB，比别家小很多。按 \(Self.bytes(report.limits.totalBytes)) 算，是给前面的聊天留点位置。",
                    sizeNote
                ]),
                Section(title: "为什么不能执意发送", paragraphs: [
                    "超过 16 MB 这个服务一定拒收，发了也是失败，所以这里没有执意发送。可以删掉一些附件，或者换别家服务商再发。"
                ])
            ]
        case .overBudget:
            return [
                Section(title: "为什么有上限", paragraphs: [
                    DeviceWording.local("附件是从手机直接发给服务商的，每家一次能收的大小不一样，少的只收 20 MB 左右。按 \(Self.bytes(report.limits.totalBytes)) 算，哪家都收得下，还给前面的聊天留了位置。"),
                    sizeNote
                ]),
                Section(title: "执意发送会怎样", bullets: [
                    "叹号消失，你再按发送才发出去。这个对话以后再超，不再提醒。",
                    "服务商要是说太大收不下，会自动把前面的聊天压缩一次再发。压缩要多花一次请求的钱。",
                    "压缩后还是太大，就停下来告诉你，不反复重试。",
                    "这条消息自己就超过模型一次能读的量时，压缩也帮不上，就不压缩，直接告诉你。"
                ])
            ]
        case .tooLong:
            return [
                Section(title: "为什么没有压缩", paragraphs: [
                    "前面的聊天压缩得再短，也腾不出这么多地方。压缩要花钱，压了也没用，所以这次没有压缩，也没有发出去，没花钱。"
                ]),
                Section(title: "可以怎么办", bullets: [
                    "换一个一次能读更多的模型。",
                    content.flaggedItems.isEmpty ? "把输入框里的字分几次发。" : "删掉一些附件，或者分几次发。"
                ])
            ]
        }
    }

    private func sectionView(_ section: Section) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(section.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(theme.primaryText)
            ForEach(section.paragraphs, id: \.self) { paragraph in
                Text(paragraph)
                    .font(.subheadline)
                    .foregroundStyle(theme.secondaryText)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(section.bullets, id: \.self) { bullet in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Circle()
                        .fill(theme.secondaryText.opacity(0.7))
                        .frame(width: 4, height: 4)
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 4 }
                    Text(bullet)
                        .font(.subheadline)
                        .foregroundStyle(theme.secondaryText)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    // MARK: - 按钮

    private var buttons: some View {
        VStack(spacing: 4) {
            Button(action: onClose) {
                Text("知道了")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color.white)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(theme.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            if content.canSendAnyway {
                Button(action: onSendAnyway) {
                    Text("执意发送")
                        .font(.body)
                        .foregroundStyle(theme.accent)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("叹号消失，再按发送才发出去；这个对话以后不再提醒")
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(theme.screenBackground)
        .overlay(alignment: .top) {
            Rectangle().fill(theme.subtleBorder).frame(height: 0.5)
        }
    }

    // MARK: - 数字

    /// 和附件卡片（`ChatAttachment.formattedByteCount`）同一个算法，同一个文件两处写的数一样。
    static func bytes(_ count: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .file)
    }

    static func characters(_ count: Int) -> String {
        if count >= 100_000 {
            return "约 \(Int((Double(count) / 10_000).rounded())) 万字"
        }
        if count >= 10_000 {
            return "约 \(String(format: "%.1f", Double(count) / 10_000)) 万字"
        }
        return "约 \(count) 字"
    }
}

/// 一根横条：灰色是上限以内，红色是超出的那段，竖线是上限。
private struct LimitBar: View {
    let value: Double
    let limit: Double
    let limitLabel: String
    let overLabel: String
    @Environment(\.appThemeStyle) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geometry in
                let scale = max(value, limit, 1)
                let width = geometry.size.width
                let limitX = width * limit / scale
                let valueX = width * min(value, scale) / scale
                ZStack(alignment: .leading) {
                    Capsule().fill(theme.controlSurface)
                    Capsule()
                        .fill(theme.secondaryText.opacity(0.35))
                        .frame(width: min(valueX, limitX))
                    if valueX > limitX {
                        Rectangle()
                            .fill(Color.red.opacity(0.85))
                            .frame(width: valueX - limitX)
                            .offset(x: limitX)
                    }
                    Rectangle()
                        .fill(theme.primaryText)
                        .frame(width: 2, height: 16)
                        .offset(x: max(0, limitX - 1))
                }
                .clipShape(Capsule())
                .frame(height: 10)
                .frame(maxHeight: .infinity, alignment: .center)
            }
            .frame(height: 16)
            HStack {
                Text(limitLabel)
                    .foregroundStyle(theme.secondaryText)
                Spacer()
                Text(overLabel)
                    .foregroundStyle(Color.red)
            }
            .font(.caption.monospacedDigit())
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(limitLabel)，\(overLabel)")
    }
}
