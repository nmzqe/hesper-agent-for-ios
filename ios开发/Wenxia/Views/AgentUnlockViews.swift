import SwiftUI
import UIKit

/// 第 171 条（11-04 用户："默认agent模式相关的都锁住 然后点击可以给一个弹窗 简单介绍一下 然后有一点很重要 就是这个具体效果取决于模型"）：
/// 发布版没买时，点 Agent 模式相关的地方（设置里那一行、对话里的开关）弹出的说明页。不提家人共享。买好（或恢复好）以后叫 `onUnlocked`、自己关掉。
/// 第 173 条（同日用户："这个 发布的付费墙 怎么这么简单"）改版：顶上 App 图标和一句话，五行能做什么，模型那句放灰底小框，
/// 底下一个带价格的大按钮、恢复购买。普通系统样式（不用渐变、发光），颜色跟着配色和强调色；原来的"开发版：直接解锁"去掉了。
struct AgentUnlockSheet: View {
    var onUnlocked: () -> Void = {}
    @ObservedObject private var purchase = AgentPurchase.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appThemeStyle) private var theme

    static var tagline: String { DeviceWording.local("让 AI 在手机上动手，帮你把事做完") }
    struct Feature {
        let symbol: String, title: String, detail: String
    }
    static let features = [
        Feature(symbol: "chart.bar.xaxis", title: "运行代码、画图表", detail: "算数据，做能点的小部件"),
        Feature(symbol: "safari", title: "浏览器", detail: "查网页，在网页上帮你点按"),
        Feature(symbol: "folder", title: "对话文件夹", detail: "读写、整理表格、文档和 PDF"),
        Feature(symbol: "bell", title: "提醒事项和闹钟", detail: "查看、新建、改时间"),
        // 第 335 条（2.0）：SSH、子代理。
        Feature(symbol: "terminal", title: "SSH 服务器", detail: "在你自己的服务器上运行命令"),
        Feature(symbol: "person.2", title: "子代理", detail: "把大任务拆开，由几个子代理同时处理"),
        Feature(symbol: "hand.raised", title: "动手前先问你", detail: "按你在设置里定的权限；密码、付款、验证码永远由你自己输")
    ]
    /// 第 173 条（16:2x 用户："应该说1.效果取决模型 2.需要模型支持工具调用 我觉得不要太口语化"、"不同设备使用同一appleid 选择恢复购买即可"）。
    static let modelNote = "1. 实际效果取决于所用模型。\n2. 需要模型支持工具调用，不支持的模型无法使用以上功能。"
    static let footnote = "一次购买，永久使用。不同设备使用同一 Apple ID，选择“恢复购买”即可。"

    /// 桌面上的 App 图标（`CFBundleIcons` 里登记的最大那张）；读不到就不放。
    static let appIcon: UIImage? = {
        guard let icons = Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any],
              let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
              let name = (primary["CFBundleIconFiles"] as? [String])?.last else { return nil }
        return UIImage(named: name)
    }()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 28) {
                    header
                    VStack(alignment: .leading, spacing: 18) {
                        ForEach(Self.features, id: \.title) { feature in
                            featureRow(feature)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Label {
                        Text(Self.modelNote)
                            .font(.subheadline)
                            .foregroundStyle(theme.primaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "info.circle")
                            .foregroundStyle(theme.secondaryText)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(theme.controlSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .padding(.horizontal, 24)
                .padding(.top, 4)
                .padding(.bottom, 16)
            }
            .safeAreaInset(edge: .bottom) { purchaseArea }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .tint(theme.accent)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .task { await purchase.loadProduct() }
        .onChange(of: purchase.isUnlocked) { _, unlocked in
            guard unlocked else { return }
            onUnlocked()
            dismiss()
        }
    }

    private var header: some View {
        VStack(spacing: 10) {
            if let icon = Self.appIcon {
                Image(uiImage: icon)
                    .resizable()
                    .frame(width: 72, height: 72)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(theme.subtleBorder, lineWidth: 0.5))
                    .accessibilityHidden(true)
            }
            Text(AdvancedTools.displayName)
                .font(.title2.weight(.bold))
                .foregroundStyle(theme.primaryText)
            Text(Self.tagline)
                .font(.subheadline)
                .foregroundStyle(theme.secondaryText)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
    }

    private func featureRow(_ feature: Feature) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: feature.symbol)
                .font(.title3)
                .foregroundStyle(theme.accent)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(feature.title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(theme.primaryText)
                Text(feature.detail)
                    .font(.subheadline)
                    .foregroundStyle(theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// 钉在底下：购买（价格写在按钮上）、恢复购买、一句小字；购买、恢复的结果写在按钮上面。
    private var purchaseArea: some View {
        VStack(spacing: 10) {
            if let message = purchase.message {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(theme.secondaryText)
                    .multilineTextAlignment(.center)
            }
            Button {
                Task { await purchase.buy() }
            } label: {
                HStack(spacing: 8) {
                    if purchase.phase == .purchasing || purchase.phase == .loadingProduct {
                        // 整页的 tint 是强调色，和按钮底色一样，转圈要换成白的才看得见。
                        ProgressView().tint(.white)
                    }
                    Text(buyTitle)
                        .font(.headline)
                }
                .frame(maxWidth: .infinity, minHeight: 50)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.roundedRectangle(radius: 14))
            .disabled(purchase.phase != .idle)
            Button {
                Task { await purchase.restore() }
            } label: {
                HStack(spacing: 6) {
                    if purchase.phase == .restoring { ProgressView() }
                    Text("恢复购买")
                }
            }
            .disabled(purchase.phase != .idle)
            Text(Self.footnote)
                .font(.caption)
                .foregroundStyle(theme.secondaryText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 24)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .background(Color(uiColor: .systemBackground))
    }

    private var buyTitle: String {
        if let product = purchase.product { return "购买 · \(product.displayPrice) 一次买断" }
        if purchase.phase == .loadingProduct || !purchase.productUnavailable { return "正在读取价格…" }
        return "暂时买不了，点一下再试"
    }
}
