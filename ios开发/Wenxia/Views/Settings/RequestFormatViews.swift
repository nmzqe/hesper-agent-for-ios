import SwiftUI

struct RequestFormatSelectionSheet: View {
    @Binding var selection: APIProtocolMode
    let category: APIProtocolCategory
    var usesOfficialNames = false
    var isSelectionSet = true
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            RequestFormatSelectionContent(
                category: category,
                selection: isSelectionSet ? selection : nil,
                usesOfficialNames: usesOfficialNames
            ) { mode in
                selection = mode
                dismiss()
            }
            .navigationTitle("选择请求格式")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }
}

private struct RequestFormatSelectionContent: View {
    let category: APIProtocolCategory
    let selection: APIProtocolMode?
    let usesOfficialNames: Bool
    let onSelect: (APIProtocolMode) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(category.compactTitle)
                        .font(.title3.weight(.bold))
                    Text(category.subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 4)

                ForEach(APIProtocolMode.cases(in: category)) { mode in
                    Button {
                        onSelect(mode)
                    } label: {
                        RequestFormatCard(
                            mode: mode,
                            isSelected: selection == mode,
                            usesOfficialName: usesOfficialNames
                        )
                    }
                    .buttonStyle(ScalePressButtonStyle())
                }

                Text("请按照接口文档选择兼容格式。格式不匹配时，可能导致请求失败，或无法正常使用工具调用、长期记忆、上下文压缩、联网搜索、图片输入等功能。格式名称只说明兼容的请求结构，不代表官方连接或合作关系。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
                    .padding(.top, 2)
            }
            .padding(18)
        }
        .background(Color(.systemGroupedBackground))
    }
}

private struct RequestFormatCard: View {
    let mode: APIProtocolMode
    let isSelected: Bool
    let usesOfficialName: Bool

    var body: some View {
        HStack(spacing: 13) {
            Image(systemName: mode.systemImage)
                .font(.headline.weight(.semibold))
                .foregroundStyle(mode.category == .chat ? Color.blue : Color.purple)
                .frame(width: 44, height: 44)
                .background(
                    (mode.category == .chat ? Color.blue : Color.purple).opacity(isSelected ? 0.18 : 0.10),
                    in: RoundedRectangle(cornerRadius: 13, style: .continuous)
                )

            VStack(alignment: .leading, spacing: 5) {
                Text(usesOfficialName ? mode.officialTitle : mode.compactTitle)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(mode.formatDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.35))
        }
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            isSelected ? Color.accentColor.opacity(0.08) : Color(.secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(isSelected ? Color.accentColor.opacity(0.38) : Color.primary.opacity(0.055), lineWidth: 1)
        }
        .contentShape(Rectangle())
    }
}
