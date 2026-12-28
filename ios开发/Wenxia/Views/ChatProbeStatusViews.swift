import SwiftUI

struct ParameterProbeHistoryPage: View {
    @ObservedObject var store: ChatStore
    @State private var isConfirmingClear = false

    var body: some View {
        Group {
            if store.parameterProbeHistory.isEmpty {
                ContentUnavailableView(
                    "暂无探测记录",
                    systemImage: "clock.arrow.circlepath",
                    description: Text("完成一次生成参数探测后，结果会保存在这里。")
                )
            } else {
                List(store.parameterProbeHistory) { entry in
                    ParameterProbeHistoryRow(entry: entry)
                }
            }
        }
        .navigationTitle("探测历史")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(role: .destructive) {
                    isConfirmingClear = true
                } label: {
                    Image(systemName: "trash")
                }
                .disabled(store.parameterProbeHistory.isEmpty)
                .accessibilityLabel("清空探测历史")
            }
        }
        .confirmationDialog(
            "清空全部探测历史？",
            isPresented: $isConfirmingClear,
            titleVisibility: .visible
        ) {
            Button("清空历史", role: .destructive) {
                store.clearParameterProbeHistory()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只会删除历史记录，不会清除已经探测出的模型能力。")
        }
    }
}

private struct ParameterProbeHistoryRow: View {
    let entry: ParameterProbeHistoryEntry

    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 9) {
                LabeledContent("阶段", value: entry.stage)
                LabeledContent("请求格式", value: entry.protocolMode.compactTitle)
                if let statusCode = entry.httpStatusCode {
                    LabeledContent("HTTP 状态", value: "\(statusCode)")
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("Base URL")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(entry.baseURL.isEmpty ? "未填写" : entry.baseURL)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.outcome == .failed ? "错误详情" : "探测摘要")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(entry.detail)
                        .font(.caption)
                        .textSelection(.enabled)
                }
            }
            .padding(.top, 8)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: entry.outcome == .succeeded
                    ? "checkmark.circle.fill"
                    : "exclamationmark.triangle.fill")
                    .foregroundStyle(entry.outcome == .succeeded ? .green : .red)
                VStack(alignment: .leading, spacing: 3) {
                    Text(historyIdentity)
                        .font(.body.weight(.medium))
                        .lineLimit(2)
                    Text(entry.timestamp.formatted(date: .abbreviated, time: .standard))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var historyIdentity: String {
        let provider = entry.providerName.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = entry.model.trimmingCharacters(in: .whitespacesAndNewlines)
        if provider.isEmpty { return model.isEmpty ? "未命名模型" : model }
        if model.isEmpty { return provider }
        return "\(provider) · \(model)"
    }
}

struct ProbeDisclosureLabel: View {
    let title: String
    let systemImage: String
    let status: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 22)
            Text(title)
                .font(.body.weight(.medium))
            Spacer(minLength: 10)
            Text(status)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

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
            return (acceptedTitle, "checkmark.circle.dashed", .blue)
        case .failed:
            return ("检测失败", "exclamationmark.triangle", .red)
        }
    }
}
