import SwiftUI

struct ScalePressButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed ? 0.975 : 1)
            .opacity(configuration.isPressed ? 0.88 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// 设置里一行（第 62 条）：左边一个不带底色的小图标，标题 + 一行说明。放在 `NavigationLink` 里，箭头由系统画。
struct SettingsPlainRow: View {
    let title: String
    var subtitle: String = ""
    let systemImage: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.body)
                .foregroundStyle(.secondary)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .foregroundStyle(.primary)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        .padding(.vertical, 2)
    }
}

struct RequestFormatSummaryRow: View {
    let mode: APIProtocolMode
    let isSelectionSet: Bool

    init(mode: APIProtocolMode, isSelectionSet: Bool = true) {
        self.mode = mode
        self.isSelectionSet = isSelectionSet
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: isSelectionSet ? mode.systemImage : "questionmark")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(
                    isSelectionSet
                        ? (mode.category == .chat ? Color.blue : Color.purple)
                        : Color.secondary
                )
                .frame(width: 26)

            VStack(alignment: .leading, spacing: 3) {
                Text(isSelectionSet ? mode.officialTitle : "未选择")
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                Text(
                    isSelectionSet
                        ? mode.formatDescription
                        : "选择接口使用的兼容请求格式"
                )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .layoutPriority(1)

            Spacer(minLength: 8)

            Image(systemName: "chevron.right")
                .font(.caption.weight(.bold))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
        .contentShape(Rectangle())
    }
}

struct RequestPurposeSummaryRow: View {
    let category: APIProtocolCategory

    var body: some View {
        HStack(spacing: 12) {
            Text("配置用途")
                .foregroundStyle(.primary)

            Spacer(minLength: 12)

            HStack(spacing: 7) {
                Image(systemName: category.systemImage)
                    .font(.subheadline.weight(.semibold))
                Text(category.compactTitle)
                    .font(.subheadline.weight(.medium))
            }
            .foregroundStyle(category == .chat ? Color.blue : Color.purple)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }
}
