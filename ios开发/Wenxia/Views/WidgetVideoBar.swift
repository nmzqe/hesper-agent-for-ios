// 2026-11-26（功能设想第 265 条）：能录成视频的动画卡片下面一行（用户："都要"：卡片按钮 + 存相册；21:07 "去掉吧"：不存相册，只存对话文件夹）。
// 只在小部件记录里 videoOK == true 时放（工具出画面时查好的），高度固定 `WidgetVideo.barHeight`：卡片行高一开始就定，录的时候、录完都不变。
//
// 11-26 22:xx 第二版（用户："点击导出视频 两个折叠选项""一级子菜单不改变位置 二级放到右侧对应的地方""太粗糙了 最好有个小尖头标识一下"
// "点开后展示循环并标注（几秒）""应该说 一个循环""前两档有点口语化""在给我渲染一个这个导出的进度条 然后1.预估剩余 2.建议不要后台
// 3.超过5min的简单提示""长一点""视频较长，需要一会儿 太口语化了"）：
// - 平时：只有「导出视频」（11-27 用户："不用在下方默认显示信息"，原来后面跟着一行灰字"一个循环 6 秒 · 标准 · 30 帧"，去掉了）。
// - 点「导出视频」：按钮正下方弹出一级菜单（时长 / 码率 / 帧率 / 开始导出），顶上小尖头指着按钮；下面放不下就往上弹，尖头在底下。
//   点时长、码率、帧率，二级菜单开在一级右边、对着那一行，左边小尖头指着那一行；右边放不下开在左边。一级菜单一直不挪。
// - 导出中：长进度条 + 取消，下面一行"45% · 剩余约 20 秒 · 导出时请勿切到后台"；估计超过 5 分钟写"视频较长，耗时较久"。
// - 11-27 用户看了真机（"自定义这里可以手动填写而不是一个进度条""前后风格不搭""最高的给到1000s"）：自定义改成弹系统输入框填秒数，
//   最多 1000 秒；菜单跟着 App 的配色、强调色、字号（原来是单独弹的一层，拿不到 App 的配色，打勾和"开始导出"成了系统蓝）。
// - 导完：文件名 · 大小，"分享"（分享里没有"存储视频"，见 `ConversationFileShare`）、"再导出"（再弹菜单）。出错：原因 + "重试"。

import SwiftUI
import UIKit

struct WidgetVideoBar: View {
    let widget: JSWidgetStore.Widget
    let width: CGFloat
    @ObservedObject private var exporter = WidgetVideoExporter.shared
    @Environment(\.appThemeStyle) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    /// 弹菜单时从这个按钮算位置（`WidgetVideoMenuAnchorView` 记下按钮所在的那块 UIView）。
    @State private var anchor = WidgetVideoMenuAnchor()

    private var key: String { WidgetVideoExporter.key(sessionID: widget.sessionID, callID: widget.callID) }

    var body: some View {
        Group {
            switch exporter.phases[key] {
            case let .recording(progress)?:
                recordingRow(progress)
            case let .done(path)?:
                doneRow(path)
            case let .failed(message)?:
                HStack(spacing: 12) {
                    Text(message)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    menuButton("重试", systemImage: nil)
                }
            case nil:
                HStack(spacing: 10) {
                    menuButton("导出视频", systemImage: "film")
                    Spacer(minLength: 0)
                }
            }
        }
        .font(.caption)
        .buttonStyle(.borderless)
        .frame(width: width, height: WidgetVideo.barHeight, alignment: .leading)
        .accessibilityIdentifier("widget-video-bar-\(widget.callID)")
    }

    private func menuButton(_ title: String, systemImage: String?) -> some View {
        Button {
            WidgetVideoMenu.present(widget, anchor: anchor.view, theme: theme, typeSize: typeSize)
        } label: {
            if let systemImage {
                Label(title, systemImage: systemImage)
            } else {
                Text(title)
            }
        }
        .fixedSize()
        .background(WidgetVideoMenuAnchorView(anchor: anchor))
        .accessibilityIdentifier("widget-video-menu-button")
    }

    private func recordingRow(_ progress: WidgetVideoExporter.Progress) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 12) {
                ProgressView(value: min(max(progress.fraction, 0), 1))
                    .progressViewStyle(.linear)
                Button("取消") { exporter.cancel(sessionID: widget.sessionID, callID: widget.callID) }
                    .fixedSize()
            }
            // 放得下就写全，窄的卡片依次省掉前面的字（"导出时"、长提示），不折行。
            let captions = WidgetVideoMenuText.progressCaptions(progress)
            ViewThatFits(in: .horizontal) {
                Text(captions[0])
                Text(captions[1])
                Text(captions[2]).truncationMode(.tail)
            }
            .font(.caption2)
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
    }

    private func doneRow(_ path: String) -> some View {
        let url = ConversationFiles.fileURL(sessionID: widget.sessionID, path: path)
        return HStack(spacing: 12) {
            Text(WidgetVideoMenuText.doneText(path, byteCount: url.flatMap(Self.byteCount)))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            if url != nil {
                Button("分享") {
                    // 点的时候再找一次：文件可能在文件夹页面里被删了。
                    if let url = ConversationFiles.fileURL(sessionID: widget.sessionID, path: path) { ConversationFileShare.present(url) }
                }
                .fixedSize()
            }
            menuButton("再导出", systemImage: nil)
        }
    }

    private static func byteCount(_ url: URL) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
    }
}

// MARK: - 文字（单独拿出来，回归直接查）

enum WidgetVideoMenuText {
    /// 这张卡片打开菜单时先选什么：时长按记录（循环的一个循环、只播一遍的完整、读不出的 10 秒），帧率、码率用上次选的。
    @MainActor
    static func defaultOptions(_ widget: JSWidgetStore.Widget) -> WidgetVideo.Options {
        WidgetVideo.Options(length: WidgetVideo.Timing(widget).defaultLength, fps: WidgetVideo.savedFPS, quality: WidgetVideo.savedQuality)
    }

    static func seconds(_ value: Double) -> String { "\(ConversationFileTool.secondsText((value * 10).rounded() / 10)) 秒" }

    /// 二级菜单里读得出的时长："一个循环（6 秒）"、"完整（12.5 秒）"。读不出的没有，只能自定义。
    static func lengthItems(_ timing: WidgetVideo.Timing) -> [(length: WidgetVideo.Length, title: String)] {
        var items: [(WidgetVideo.Length, String)] = []
        if let loop = timing.loopSeconds { items.append((.loop, "一个循环（\(seconds(loop))）")) }
        if let full = timing.fullSeconds { items.append((.full, "完整（\(seconds(full))）")) }
        return items
    }

    static func customTitle(_ value: Double) -> String { "自定义（\(seconds(value))）" }

    /// 自定义输入框下面那行：能填多少。
    static func customHint(_ timing: WidgetVideo.Timing) -> String {
        let high = max(0.5, timing.customMax)
        if timing.loopSeconds == nil, timing.fullSeconds != nil { return "最多 \(seconds(high))（动画本身的长度）" }
        return "可填 \(ConversationFileTool.secondsText(min(1, high)))～\(seconds(high))"
    }

    /// 输入框里填的秒数：去掉空格，逗号当小数点；不是正数的给 nil（不改原来的）。
    static func parseSeconds(_ text: String) -> Double? {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "，", with: ".").replacingOccurrences(of: ",", with: ".")
            .replacingOccurrences(of: "秒", with: "").trimmingCharacters(in: .whitespaces)
        guard let value = Double(cleaned), value.isFinite, value > 0 else { return nil }
        return value
    }

    /// 一级菜单"时长"那一行右边的字。
    static func lengthValue(_ length: WidgetVideo.Length, timing: WidgetVideo.Timing) -> String {
        let span = timing.resolve(length)
        switch length {
        case .loop where timing.loopSeconds != nil: return "一个循环 \(seconds(span.seconds))"
        case .full where timing.fullSeconds != nil: return "完整 \(seconds(span.seconds))"
        default: return seconds(span.seconds)
        }
    }

    static func fpsValue(_ fps: WidgetVideo.FrameRate) -> String { "\(fps.label) 帧" }

    /// "0.6 Mbps"、"2.4 Mbps"、"12 Mbps"。
    static func mbps(_ bitrate: Int) -> String {
        let value = Double(bitrate) / 1_000_000
        return value >= 10 ? "\(Int(value.rounded())) Mbps" : String(format: "%.1f Mbps", value)
    }

    /// "20 秒"、"8 分钟"、"1 小时 15 分钟"（往上取整，不说少了）。
    static func remainingText(_ value: Double) -> String {
        let secondsLeft = max(1, Int(value.rounded(.up)))
        if secondsLeft < 60 { return "\(secondsLeft) 秒" }
        let minutes = Int((Double(secondsLeft) / 60).rounded(.up))
        if minutes < 60 { return "\(minutes) 分钟" }
        return minutes % 60 == 0 ? "\(minutes / 60) 小时" : "\(minutes / 60) 小时 \(minutes % 60) 分钟"
    }

    /// 导出中下面那行字，三种长短（卡片窄就用短的）。
    static func progressCaptions(_ progress: WidgetVideoExporter.Progress) -> [String] {
        let percent = "\(min(99, max(0, Int(progress.fraction * 100))))%"
        guard let remaining = progress.remaining else {
            return ["\(percent) · 正在估算剩余时间 · 导出时请勿切到后台", "\(percent) · 正在估算剩余时间 · 请勿切到后台", "\(percent) · 正在估算剩余时间"]
        }
        let left = "\(percent) · 剩余约 \(remainingText(remaining))"
        if remaining > WidgetVideo.longExportSeconds {
            return ["\(left) · 视频较长，耗时较久，请勿切到后台", "\(left) · 视频较长，耗时较久", left]
        }
        return ["\(left) · 导出时请勿切到后台", "\(left) · 请勿切到后台", left]
    }

    /// 导完那一行："圆点.mp4 · 1.2 MB"。
    static func doneText(_ path: String, byteCount: Int64?) -> String {
        guard let byteCount else { return path }
        return "\(path) · \(ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file))"
    }
}

// MARK: - 菜单的位置（单独拿出来，回归直接算）

struct WidgetVideoMenuLayout: Equatable {
    static let level1Width: CGFloat = 176
    static let level2Width: CGFloat = 174
    static let row: CGFloat = 44
    /// 小尖头伸出去多长、底边一半多宽。
    static let arrow: CGFloat = 7
    static let arrowHalf: CGFloat = 8
    static let corner: CGFloat = 13
    /// 离屏幕边、离按钮至少多远。
    static let margin: CGFloat = 8
    static let gap: CGFloat = 2

    /// 一级菜单（不含小尖头）、往上弹还是往下弹、尖头在菜单里的横坐标。
    struct Level1: Equatable { var rect: CGRect; var opensUp: Bool; var arrowX: CGFloat }
    /// 二级菜单（不含小尖头）、开在左边还是右边、尖头在菜单里的纵坐标。
    struct Level2: Equatable { var rect: CGRect; var onLeft: Bool; var arrowY: CGFloat }

    static func level1(anchor: CGRect, bounds: CGRect, safe: UIEdgeInsets, height: CGFloat) -> Level1 {
        let width = level1Width
        // 左边和按钮对齐；右边要给二级菜单留地方（窄屏上整体往左挪，一级菜单的位置只看按钮，开二级时不动）。
        let both = width + gap + arrow + level2Width
        var x = min(anchor.minX - 6, bounds.maxX - margin - both)
        x = max(bounds.minX + margin, x)
        let top = bounds.minY + safe.top + margin
        let bottom = bounds.maxY - safe.bottom - margin
        let downY = anchor.maxY + gap + arrow
        let upY = anchor.minY - gap - arrow - height
        let opensUp: Bool
        var y: CGFloat
        if downY + height <= bottom {
            opensUp = false; y = downY
        } else if upY >= top {
            opensUp = true; y = upY
        } else {
            // 上下都放不下（很少见：屏幕很矮）：哪边地方大放哪边，贴着屏幕边。
            opensUp = anchor.midY > bounds.midY
            y = opensUp ? max(top, upY) : min(downY, max(top, bottom - height))
        }
        let arrowX = clampArrow(anchor.midX - x, length: width)
        return Level1(rect: CGRect(x: x, y: y, width: width, height: height), opensUp: opensUp, arrowX: arrowX)
    }

    static func level2(level1: CGRect, row index: Int, bounds: CGRect, safe: UIEdgeInsets, height: CGFloat) -> Level2 {
        let width = level2Width
        let rowTop = level1.minY + CGFloat(index) * row
        let rightX = level1.maxX + gap + arrow
        let leftX = level1.minX - gap - arrow - width
        let onLeft: Bool
        let x: CGFloat
        if rightX + width <= bounds.maxX - margin {
            onLeft = false; x = rightX
        } else if leftX >= bounds.minX + margin {
            onLeft = true; x = leftX
        } else {
            onLeft = false; x = bounds.maxX - margin - width
        }
        let top = bounds.minY + safe.top + margin
        let bottom = bounds.maxY - safe.bottom - margin
        let y = max(top, min(rowTop, bottom - height))
        let arrowY = clampArrow(rowTop + row / 2 - y, length: height)
        return Level2(rect: CGRect(x: x, y: y, width: width, height: height), onLeft: onLeft, arrowY: arrowY)
    }

    /// 尖头不压到圆角上。
    static func clampArrow(_ value: CGFloat, length: CGFloat) -> CGFloat {
        let low = corner + arrowHalf, high = length - corner - arrowHalf
        guard high > low else { return length / 2 }
        return min(max(value, low), high)
    }
}

// MARK: - 弹出菜单

/// 记下"导出视频"按钮所在的那块 UIView，弹菜单时换算成窗口里的位置（SwiftUI 在 UIKit 的列表格子里，直接拿 UIView 换算最准）。
final class WidgetVideoMenuAnchor {
    weak var view: UIView?
}

struct WidgetVideoMenuAnchorView: UIViewRepresentable {
    let anchor: WidgetVideoMenuAnchor

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        anchor.view = view
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        anchor.view = uiView
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: ()) {}
}

@MainActor
enum WidgetVideoMenu {
    /// 从最上面那一层盖一层透明的全屏页，菜单画在上面；点菜单外面收起。presenter 只有回归传（测试窗口不是 key window）。
    static func present(_ widget: JSWidgetStore.Widget, anchor: UIView?, theme: AppThemeStyle = .system, typeSize: DynamicTypeSize = .large,
                        from presenter: UIViewController? = nil) {
        guard let presenter = presenter ?? ConversationFilePreview.topPresenter(), let window = presenter.view.window else { return }
        let rect = anchor.flatMap { $0.window == nil ? nil : $0.convert($0.bounds, to: window) }
            ?? CGRect(x: window.bounds.midX, y: window.bounds.midY, width: 0, height: 0)
        // 11-27 修（用户："退出这个导出 全都点不动"）：原来这里是 [weak holder]，present 一返回 holder 就没了，收起时那层透明页关不掉、
        // 盖在最上面挡住所有点按。闭包要强引用 holder（holder 对页面是弱引用，不会互相拉住）。
        let holder = WidgetVideoMenuHolder()
        let menu = WidgetVideoMenuView(widget: widget, anchor: rect, safe: window.safeAreaInsets,
                                       options: WidgetVideoMenuText.defaultOptions(widget),
                                       scale: window.screen.scale, theme: theme, typeSize: typeSize) {
            holder.controller?.dismiss(animated: false)
        }
        let controller = UIHostingController(rootView: menu)
        controller.modalPresentationStyle = .overFullScreen
        controller.view.backgroundColor = .clear
        controller.view.accessibilityViewIsModal = true
        holder.controller = controller
        presenter.present(controller, animated: false)
    }
}

final class WidgetVideoMenuHolder {
    weak var controller: UIViewController?
}

struct WidgetVideoMenuView: View {
    enum Section: Int { case length, quality, fps }

    let widget: JSWidgetStore.Widget
    let anchor: CGRect
    let safe: UIEdgeInsets
    @State var options: WidgetVideo.Options
    let scale: CGFloat
    /// 一打开就展开哪个二级菜单（回归截图用；平时是 nil）。
    var initiallyOpen: Section? = nil
    /// App 的配色、字号（弹出来的这一层是单独的页面，拿不到聊天页的环境，要传进来）。
    var theme: AppThemeStyle = .system
    var typeSize: DynamicTypeSize = .large
    let close: () -> Void

    @State private var open: Section?
    @State private var shown = false
    @State private var custom: Double = WidgetVideo.defaultSeconds
    /// 自定义：弹系统输入框填秒数。
    @State private var askingCustom = false
    @State private var customText = ""

    private typealias Layout = WidgetVideoMenuLayout
    private var timing: WidgetVideo.Timing { WidgetVideo.Timing(widget) }

    var body: some View {
        GeometryReader { proxy in
            let bounds = CGRect(origin: .zero, size: proxy.size)
            let first = Layout.level1(anchor: anchor, bounds: bounds, safe: safe, height: 4 * Layout.row)
            ZStack(alignment: .topLeading) {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { dismiss() }
                    .accessibilityHidden(true)
                // 出来、收起：淡入淡出，顺着尖头的方向挪 4 点（平移和位置无关，不会因为缩放的原点跑偏）。
                let firstSide: WidgetVideoBubble.Side = first.opensUp ? .bottom : .top
                let firstFrame = Self.frame(of: first.rect, side: firstSide)
                bubble(side: firstSide, arrowAt: first.arrowX, rect: first.rect) {
                    level1
                }
                .offset(x: firstFrame.minX, y: firstFrame.minY + (shown ? 0 : (first.opensUp ? 4 : -4)))
                .opacity(shown ? 1 : 0)
                .accessibilityIdentifier("widget-video-menu")
                if let open, shown {
                    let second = Layout.level2(level1: first.rect, row: open.rawValue, bounds: bounds, safe: safe,
                                               height: level2Height(open))
                    let secondSide: WidgetVideoBubble.Side = second.onLeft ? .trailing : .leading
                    let secondFrame = Self.frame(of: second.rect, side: secondSide)
                    bubble(side: secondSide, arrowAt: second.arrowY, rect: second.rect) {
                        level2(open)
                    }
                    .offset(x: secondFrame.minX, y: secondFrame.minY)
                    .id(open)
                    .transition(.opacity.combined(with: .offset(x: second.onLeft ? 6 : -6)))
                    .accessibilityIdentifier("widget-video-menu-\(open)")
                }
            }
        }
        .ignoresSafeArea()
        .environment(\.appThemeStyle, theme)
        .tint(theme.accent)
        .dynamicTypeSize(min(typeSize, .xLarge))
        .alert("自定义时长", isPresented: $askingCustom) {
            TextField("秒数", text: $customText)
                .keyboardType(.decimalPad)
            Button("取消", role: .cancel) {}
            Button("确定") {
                if let value = WidgetVideoMenuText.parseSeconds(customText) { setCustom(value) }
            }
        } message: {
            Text(WidgetVideoMenuText.customHint(timing))
        }
        .onAppear {
            if case let .custom(seconds) = options.length { custom = seconds } else {
                custom = min(WidgetVideo.defaultSeconds, timing.customMax)
            }
            open = initiallyOpen
            withAnimation(.easeOut(duration: 0.16)) { shown = true }
        }
    }

    // MARK: 一级

    private var level1: some View {
        VStack(spacing: 0) {
            sectionRow(.length, title: "时长", value: WidgetVideoMenuText.lengthValue(options.length, timing: timing))
            sectionRow(.quality, title: "码率", value: options.quality.rawValue)
            sectionRow(.fps, title: "帧率", value: WidgetVideoMenuText.fpsValue(options.fps))
            Button {
                start()
            } label: {
                HStack(spacing: 8) {
                    Text("开始导出")
                        .fontWeight(.semibold)
                    Spacer(minLength: 4)
                    Image(systemName: "film")
                }
                .foregroundStyle(.tint)
                .menuRow()
            }
            .buttonStyle(WidgetVideoMenuRowStyle(pressed: highlight))
            .accessibilityIdentifier("widget-video-menu-start")
        }
    }

    private func sectionRow(_ section: Section, title: String, value: String) -> some View {
        Button {
            withAnimation(.easeOut(duration: 0.14)) { open = open == section ? nil : section }
        } label: {
            HStack(spacing: 8) {
                Text(title)
                    .foregroundStyle(theme.primaryText)
                    .fixedSize()
                Spacer(minLength: 6)
                Text(value)
                    .foregroundStyle(theme.secondaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.secondaryText.opacity(0.7))
            }
            .menuRow(highlight: open == section ? highlight : nil)
        }
        .buttonStyle(WidgetVideoMenuRowStyle(pressed: highlight))
        .overlay(alignment: .bottom) { separator }
        .accessibilityIdentifier("widget-video-menu-row-\(section)")
    }

    // MARK: 二级

    private func level2Height(_ section: Section) -> CGFloat {
        switch section {
        case .length:
            let known = WidgetVideoMenuText.lengthItems(timing).count
            return CGFloat(known + 1) * Layout.row + (known == 0 ? 30 : 0)
        case .quality: return CGFloat(WidgetVideo.Quality.allCases.count) * Layout.row
        case .fps: return CGFloat(WidgetVideo.FrameRate.presets.count) * Layout.row
        }
    }

    private var isCustom: Bool {
        if case .custom = options.length { return true }
        return false
    }

    @ViewBuilder
    private func level2(_ section: Section) -> some View {
        VStack(spacing: 0) {
            switch section {
            case .length:
                let items = WidgetVideoMenuText.lengthItems(timing)
                if items.isEmpty {
                    Text("读不出动画长度，请自己选")
                        .font(.caption2)
                        .foregroundStyle(theme.secondaryText)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .frame(height: 30)
                }
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    choiceRow(item.title, selected: options.length == item.length) { options.length = item.length }
                }
                // 点了就选上自定义，并弹输入框填秒数（11-27 用户："自定义这里可以手动填写而不是一个进度条"）。
                choiceRow(WidgetVideoMenuText.customTitle(clampedCustom(custom)), selected: isCustom, last: true) {
                    options.length = .custom(clampedCustom(custom))
                    customText = ConversationFileTool.secondsText(clampedCustom(custom))
                    askingCustom = true
                }
                .accessibilityIdentifier("widget-video-menu-custom")
            case .quality:
                let cases = WidgetVideo.Quality.allCases
                ForEach(cases, id: \.self) { quality in
                    choiceRow(quality.rawValue, detail: WidgetVideoMenuText.mbps(bitrate(quality)), selected: options.quality == quality,
                              last: quality == cases.last) { options.quality = quality }
                }
            case .fps:
                let presets = WidgetVideo.FrameRate.presets
                ForEach(presets, id: \.self) { fps in
                    choiceRow(fps.label, selected: options.fps == fps, last: fps == presets.last) { options.fps = fps }
                }
            }
        }
    }

    private func choiceRow(_ title: String, detail: String? = nil, selected: Bool, last: Bool = false,
                           action: @escaping () -> Void) -> some View {
        Button {
            withAnimation(.easeOut(duration: 0.14)) { action() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "checkmark")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tint)
                    .opacity(selected ? 1 : 0)
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .foregroundStyle(theme.primaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    if let detail {
                        Text(detail)
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(theme.secondaryText)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .menuRow(leading: 10)
        }
        .buttonStyle(WidgetVideoMenuRowStyle(pressed: highlight))
        .overlay(alignment: .bottom) { if !last { separator } }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var customRange: ClosedRange<Double> {
        let high = max(0.5, timing.customMax)
        return min(1, high)...high
    }

    private func clampedCustom(_ value: Double) -> Double {
        min(max(value, customRange.lowerBound), customRange.upperBound)
    }

    /// 填的秒数：留一位小数，超出范围的拉回范围里（最多 1000 秒，不循环的最多是它自己的长度）。
    private func setCustom(_ value: Double) {
        custom = clampedCustom((value * 10).rounded() / 10)
        options.length = .custom(custom)
    }

    private func bitrate(_ quality: WidgetVideo.Quality) -> Int {
        let pixels = WidgetVideo.pixelSize(for: CGSize(width: widget.width, height: widget.height), screenScale: scale)
        return WidgetVideo.bitrate(width: Int(pixels.width), height: Int(pixels.height), fps: options.fps, quality: quality)
    }

    // MARK: 外壳

    /// 行与行之间的细线、按下 / 展开着的那一行的底色，都用 App 配色里的。
    private var separator: some View {
        Rectangle()
            .fill(theme.border)
            .frame(height: 1 / max(scale, 1))
            .padding(.leading, 14)
    }

    private var highlight: Color { theme.primaryText.opacity(0.07) }

    /// 菜单连尖头占的那块地方（菜单本身 + 尖头那一边多出 arrow）。
    static func frame(of rect: CGRect, side: WidgetVideoBubble.Side) -> CGRect {
        let arrow = Layout.arrow
        switch side {
        case .top: return CGRect(x: rect.minX, y: rect.minY - arrow, width: rect.width, height: rect.height + arrow)
        case .bottom: return CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height + arrow)
        case .leading: return CGRect(x: rect.minX - arrow, y: rect.minY, width: rect.width + arrow, height: rect.height)
        case .trailing: return CGRect(x: rect.minX, y: rect.minY, width: rect.width + arrow, height: rect.height)
        }
    }

    /// 带尖头的框：App 配色里输入栏那种浮起来的底色、配色的细描边、柔和阴影；里面的行按圆角裁好。
    private func bubble<Content: View>(side: WidgetVideoBubble.Side, arrowAt: CGFloat, rect: CGRect,
                                       @ViewBuilder content: () -> Content) -> some View {
        let shape = WidgetVideoBubble(side: side, arrowAt: arrowAt)
        return content()
            .font(.subheadline)
            .frame(width: rect.width, height: rect.height, alignment: .top)
            .clipShape(RoundedRectangle(cornerRadius: Layout.corner, style: .continuous))
            .padding(side.padding, Layout.arrow)
            .background {
                shape.fill(theme.composerSurface)
                    .shadow(color: .black.opacity(0.16), radius: 14, x: 0, y: 4)
            }
            .overlay { shape.stroke(theme.border, lineWidth: 0.5) }
    }

    private func start() {
        var chosen = options
        if case .custom = chosen.length { chosen.length = .custom(clampedCustom(custom)) }
        WidgetVideo.savedFPS = chosen.fps
        WidgetVideo.savedQuality = chosen.quality
        WidgetVideoExporter.shared.start(widget, options: chosen)
        dismiss()
    }

    private func dismiss() {
        withAnimation(.easeIn(duration: 0.12)) {
            shown = false
            open = nil
        } completion: {
            close()
        }
    }
}

private struct WidgetVideoMenuRowStyle: ButtonStyle {
    var pressed: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? pressed : Color.clear)
    }
}

private extension View {
    /// 菜单一行：44 高、左右留白、整行能点；highlight 是二级菜单开着的那一行的底色。
    func menuRow(highlight: Color? = nil, leading: CGFloat = 14) -> some View {
        padding(.leading, leading)
            .padding(.trailing, 14)
            .frame(maxWidth: .infinity, minHeight: WidgetVideoMenuLayout.row, maxHeight: WidgetVideoMenuLayout.row, alignment: .leading)
            .background(highlight ?? Color.clear)
            .contentShape(Rectangle())
    }
}

/// 带小尖头的圆角框：一整条轮廓（尖头和框连在一起，描边不会在尖头底下多一道线）。
struct WidgetVideoBubble: Shape {
    enum Side {
        case top, bottom, leading, trailing

        var padding: Edge.Set {
            switch self {
            case .top: return .top
            case .bottom: return .bottom
            case .leading: return .leading
            case .trailing: return .trailing
            }
        }
    }

    var side: Side
    /// 尖头在框里的位置：上下边是离框左边多远，左右边是离框上边多远（不算尖头本身）。
    var arrowAt: CGFloat
    var arrow: CGFloat = WidgetVideoMenuLayout.arrow
    var half: CGFloat = WidgetVideoMenuLayout.arrowHalf
    var corner: CGFloat = WidgetVideoMenuLayout.corner

    func path(in rect: CGRect) -> Path {
        var body = rect
        switch side {
        case .top: body.origin.y += arrow; body.size.height -= arrow
        case .bottom: body.size.height -= arrow
        case .leading: body.origin.x += arrow; body.size.width -= arrow
        case .trailing: body.size.width -= arrow
        }
        let r = min(corner, body.width / 2, body.height / 2)
        func along(_ start: CGFloat, _ length: CGFloat) -> CGFloat {
            let low = start + r + half, high = start + length - r - half
            return high > low ? min(max(start + arrowAt, low), high) : start + length / 2
        }
        var path = Path()
        func tip(_ base1: CGPoint, _ point: CGPoint, _ base2: CGPoint, _ after: CGPoint) {
            path.addArc(tangent1End: base1, tangent2End: point, radius: 2)
            path.addArc(tangent1End: point, tangent2End: base2, radius: 2.5)
            path.addArc(tangent1End: base2, tangent2End: after, radius: 2)
        }
        path.move(to: CGPoint(x: body.minX + r, y: body.minY))
        if side == .top {
            let c = along(body.minX, body.width)
            tip(CGPoint(x: c - half, y: body.minY), CGPoint(x: c, y: body.minY - arrow), CGPoint(x: c + half, y: body.minY),
                CGPoint(x: body.maxX - r, y: body.minY))
        }
        path.addLine(to: CGPoint(x: body.maxX - r, y: body.minY))
        path.addArc(tangent1End: CGPoint(x: body.maxX, y: body.minY), tangent2End: CGPoint(x: body.maxX, y: body.minY + r), radius: r)
        if side == .trailing {
            let c = along(body.minY, body.height)
            tip(CGPoint(x: body.maxX, y: c - half), CGPoint(x: body.maxX + arrow, y: c), CGPoint(x: body.maxX, y: c + half),
                CGPoint(x: body.maxX, y: body.maxY - r))
        }
        path.addLine(to: CGPoint(x: body.maxX, y: body.maxY - r))
        path.addArc(tangent1End: CGPoint(x: body.maxX, y: body.maxY), tangent2End: CGPoint(x: body.maxX - r, y: body.maxY), radius: r)
        if side == .bottom {
            let c = along(body.minX, body.width)
            tip(CGPoint(x: c + half, y: body.maxY), CGPoint(x: c, y: body.maxY + arrow), CGPoint(x: c - half, y: body.maxY),
                CGPoint(x: body.minX + r, y: body.maxY))
        }
        path.addLine(to: CGPoint(x: body.minX + r, y: body.maxY))
        path.addArc(tangent1End: CGPoint(x: body.minX, y: body.maxY), tangent2End: CGPoint(x: body.minX, y: body.maxY - r), radius: r)
        if side == .leading {
            let c = along(body.minY, body.height)
            tip(CGPoint(x: body.minX, y: c + half), CGPoint(x: body.minX - arrow, y: c), CGPoint(x: body.minX, y: c - half),
                CGPoint(x: body.minX, y: body.minY + r))
        }
        path.addLine(to: CGPoint(x: body.minX, y: body.minY + r))
        path.addArc(tangent1End: CGPoint(x: body.minX, y: body.minY), tangent2End: CGPoint(x: body.minX + r, y: body.minY), radius: r)
        path.closeSubpath()
        return path
    }
}
