import SwiftUI

extension View {
    /// 第 303 条（11-30 用户："部分页面右滑退不出来只能点击按钮"）：从屏幕左边往右滑就退出。给系统右滑返回管不到的页面用：
    /// 设置首页（整屏盖上来的）、编辑配置（返回箭头换成了"取消 / 保存"，第 276 条）、"选择"页（整屏盖上来的）。
    /// 手指要从左边缘起、往右滑够远、往右多于上下；松手才退（不跟手）。
    func edgeSwipeBack(enabled: Bool = true, perform action: @escaping () -> Void) -> some View {
        simultaneousGesture(
            DragGesture(minimumDistance: 20, coordinateSpace: .global)
                .onEnded { value in
                    guard enabled,
                          value.startLocation.x <= 30,
                          value.translation.width > 80,
                          value.translation.width > abs(value.translation.height) * 1.5 else { return }
                    action()
                }
        )
    }
}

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

/// 设置首页的一行。第 303 条（11-30 用户选原型那样，"a 按照现在的html改"，盖掉第 213 条的一行字）：
/// 左边浅灰小方块里一个图标，标题粗一点，下面一行灰字说明现在的状态。放在 `NavigationLink` 里，箭头由系统画。
struct SettingsNavRow: View {
    let title: String
    var subtitle: String = ""
    let systemImage: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .frame(width: 32, height: 32)
                .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                // 12-14 用户嫌"Agent 模式"字大：同样字号下加粗的英文显得更重，标题改成不加粗（和系统"设置"一样）。
                Text(title)
                    .font(.body)
                    .foregroundStyle(.primary)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 3)
    }
}
