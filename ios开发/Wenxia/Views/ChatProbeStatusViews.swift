import SwiftUI

struct SimpleProbeStatusView: View {
    let isRunning: Bool
    let message: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: statusImage)
                .font(.caption.weight(.semibold))
            Text(message)
                .font(.caption)
        }
        .foregroundStyle(statusTint)
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(statusTint.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var statusImage: String {
        if isRunning {
            return "clock"
        }
        if message.hasPrefix("探测完成") || message.hasPrefix("检测成功") {
            return "checkmark.circle.fill"
        }
        if message.contains("失败") {
            return "exclamationmark.triangle.fill"
        }
        if message.contains("未确认联网") || message.contains("不支持") {
            return "exclamationmark.circle"
        }
        if message.hasPrefix("请先") {
            return "exclamationmark.circle"
        }
        return "info.circle"
    }

    private var statusTint: Color {
        if isRunning {
            return .blue
        }
        if message.hasPrefix("探测完成") || message.hasPrefix("检测成功") {
            return .green
        }
        if message.contains("失败") {
            return .red
        }
        if message.contains("未确认联网") || message.contains("不支持") {
            return .orange
        }
        if message.hasPrefix("请先") {
            return .orange
        }
        return .secondary
    }
}

struct ProbeActionButton: View {
    let title: String
    let systemImage: String
    let isRunning: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 20)
                Text(title)
                    .font(.body.weight(.medium))
                Spacer(minLength: 8)
                if isRunning {
                    Image(systemName: "clock")
                        .font(.caption.weight(.semibold))
                }
            }
            .foregroundStyle(isRunning ? Color.secondary : Color.accentColor)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(
                Color.accentColor.opacity(isRunning ? 0.05 : 0.10),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct ModelCapabilityRow: View {
    let title: String
    let systemImage: String
    let state: ModelCapabilityProbeState
    let acceptedTitle: String

    var body: some View {
        let presentation = state.presentation(acceptedTitle: acceptedTitle)

        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 20)

            Text(title)
                .font(.body.weight(.medium))

            Spacer(minLength: 12)

            HStack(spacing: 5) {
                Image(systemName: presentation.systemImage)
                    .font(.caption.weight(.semibold))

                Text(presentation.title)
                    .font(.caption.weight(.semibold))
            }
            .foregroundStyle(presentation.tint)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(presentation.tint.opacity(0.12), in: Capsule())
        }
        .frame(minHeight: 34)
    }
}

extension ModelCapabilityProbeState {
    var shortTitle: String {
        switch self {
        case .unknown: return "待检测"
        case .supported: return "支持"
        case .unsupported: return "不支持"
        case .accepted: return "待确认"
        case .failed: return "检测失败"
        }
    }

    func presentation(acceptedTitle: String) -> (title: String, systemImage: String, tint: Color) {
        switch self {
        case .unknown:
            return ("待检测", "questionmark.circle", .secondary)
        case .supported:
            return ("支持", "checkmark.circle", .green)
        case .unsupported:
            return ("不支持", "xmark.circle", .orange)
        case .accepted:
            // 第 258 条（11-27）：原来写的 "checkmark.circle.dashed" 系统里没有这个图标，一直不显示；
            // 换成"对号加问号"（iOS 16 起有）：接口收下了，还没确认。
            return (acceptedTitle, "checkmark.circle.badge.questionmark", .blue)
        case .failed:
            return ("检测失败", "exclamationmark.triangle", .red)
        }
    }
}
