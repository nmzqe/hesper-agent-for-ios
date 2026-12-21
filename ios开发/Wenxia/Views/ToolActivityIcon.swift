import SwiftUI
import UIKit

/// 第 138 条附带（2026-10-31 用户："这个动态的图标尽量多一点 各种各样 比如 修改记忆 就一个笔和魔法卷轴 写在上面一样
/// 代码 就一个电脑在工作"、"我觉得是不是app内的也可以借此机会重新设计一下"、"你先按照20做"）：回答里工具行、思考、"生成中"
/// 的行首，按在干什么各画一个会动的小图；做完停在静止的样子，勾 / 叹号挪到行尾。
/// 不认识的工具（`init?(toolName:)` 返回 nil）照旧用点阵。
enum ToolIconKind: Equatable {
    case thinking   // 大脑里的点一闪一闪
    case writing    // 笔在纸上写
    case memory     // 羽毛笔在卷轴上写，旁边闪星
    case browser    // 地球在转
    case code       // 电脑屏幕在滚代码
    case files      // 纸从文件夹里冒出来
    case history    // 放大镜扫过两个气泡
    case image      // 画框里太阳冒出来、山画出来
    case reminders  // 清单一项项打勾
    case alarm      // 闹钟摇铃
    case ask        // 气泡里的问号在跳
    case skill      // 书页翻过去

    init?(toolName: String?) {
        guard let toolName, let kind = Self.byToolName[toolName] else { return nil }
        self = kind
    }

    private static let byToolName: [String: ToolIconKind] = {
        var map: [String: ToolIconKind] = [:]
        func add(_ kind: ToolIconKind, _ tools: [ToolDefinition]) {
            for tool in tools { map[tool.name] = kind }
        }
        add(.memory, [.readMemory, .updateMemory, .replaceMemory, .deleteMemory])
        add(.browser, [.openWebPage, .webPageAct, .webPageText, .webPageScreenshot, .webPageImage,
                       .webPageReadFile, .manageWebPages, .requestUserTakeover])
        add(.code, [.runJavaScript, .sshExec, .sshJobs])
        add(.files, [.readFile, .writeFile, .listFiles, .deleteFile, .makeFolder, .moveFile, .copyFile, .processFiles, .convertFile, .recordWidgetVideo])
        add(.history, [.searchConversations, .readConversation, .retrieveContext, .retrieveToolHistory])
        add(.image, [.viewEarlierImage])
        add(.reminders, [.manageReminders])
        add(.alarm, [.manageAlarms])
        add(.ask, [.askUser])
        add(.skill, [.loadBrowserSkill, .loadFileSkill, .loadHistorySkill, .loadPhoneSkill, .loadSubagentSkill, .loadSSHSkill])
        return map
    }()
}

/// 画法和点阵（`DotMatrixSpinner`）一样交给 Core Animation：每层一条关键帧动画，不走 SwiftUI 刷新、不占主线程、
/// 不让所在的行重排（技术原则第 24 条）。没在做、开了"减弱动态效果"时停在静止的样子。
/// 线条用次要文字色，亮的部分用主题强调色，压在别的线上的部分（笔、羽毛笔、翻起的书页）用聊天底色填。
struct ToolActivityIcon: View {
    let kind: ToolIconKind
    var isAnimating = true
    var size: CGFloat = ActivityRowMetrics.iconWidth
    /// 这个图是哪一行的（同 `DotMatrixSpinner.label`，回归按它找屏幕上正在动的提示）。
    var label: String? = nil
    @Environment(\.appThemeStyle) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.self) private var environment

    var body: some View {
        ToolIconRepresentable(
            kind: kind,
            line: uiColor(theme.secondaryText),
            accent: uiColor(theme.accent),
            background: uiColor(theme.screenBackground),
            animates: isAnimating && !reduceMotion,
            label: label)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    private func uiColor(_ color: Color) -> UIColor {
        let resolved = color.resolve(in: environment)
        return UIColor(red: CGFloat(resolved.red), green: CGFloat(resolved.green),
                       blue: CGFloat(resolved.blue), alpha: CGFloat(resolved.opacity))
    }
}

private struct ToolIconRepresentable: UIViewRepresentable {
    let kind: ToolIconKind
    let line: UIColor
    let accent: UIColor
    let background: UIColor
    let animates: Bool
    let label: String?

    func makeUIView(context: Context) -> ToolIconView { ToolIconView() }

    func updateUIView(_ view: ToolIconView, context: Context) {
        view.activityText = label
        view.configure(kind: kind, line: line, accent: accent, background: background, animates: animates)
    }
}

final class ToolIconView: UIView {
    /// 图在 48×48 的格子里画，按实际大小整体缩放。
    static let grid: CGFloat = 48
    private static let animationKey = "wenxia.toolIcon"

    /// 见 `ToolActivityIcon.label`。
    var activityText: String?
    private(set) var kind: ToolIconKind?
    private let canvas = CALayer()
    private var inks: [(layer: CAShapeLayer, ink: Ink)] = []
    /// 动的那些层和各自的动画（只在动的时候挂上）。
    private var motions: [(layer: CALayer, animation: CAAnimation)] = []
    private var colors = (line: UIColor.gray, accent: UIColor.orange, background: UIColor.white)
    private var animates = false

    /// 一笔用什么颜色：线条、强调色的线、强调色填充、淡线、淡色填充、底色填充压住下面的线（描边是线条色 / 强调色）。
    private enum Ink {
        case line, accent, accentFill, faint, faintFill, cover, coverAccent
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        // 缩放以左上角为准（`sublayerTransform` 绕锚点算，锚点在中间的话整张图会往右下偏）。
        canvas.anchorPoint = .zero
        layer.addSublayer(canvas)
    }

    required init?(coder: NSCoder) { nil }

    var isRunningAnimation: Bool { motions.first?.layer.animation(forKey: Self.animationKey) != nil }

    func configure(kind: ToolIconKind, line: UIColor, accent: UIColor, background: UIColor, animates: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let rebuilt = self.kind != kind
        if rebuilt {
            self.kind = kind
            rebuild(kind)
        }
        if rebuilt || colors.line != line || colors.accent != accent || colors.background != background {
            colors = (line, accent, background)
            for (shape, ink) in inks { paint(shape, ink) }
        }
        CATransaction.commit()
        self.animates = animates
        updateAnimation()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        canvas.frame = bounds
        let scale = bounds.width / Self.grid
        canvas.sublayerTransform = CATransform3DMakeScale(scale, scale, 1)
        CATransaction.commit()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateAnimation()
    }

    private func updateAnimation() {
        guard animates, window != nil else {
            for (layer, _) in motions { layer.removeAnimation(forKey: Self.animationKey) }
            return
        }
        guard !isRunningAnimation else { return }
        // 同一种图按同一个时钟起跳，屏幕上同时有两个时步调一致。
        let now = CACurrentMediaTime()
        for (layer, animation) in motions {
            let copy = animation.copy() as! CAAnimation
            copy.beginTime = now - now.truncatingRemainder(dividingBy: animation.duration)
            copy.repeatCount = .infinity
            copy.isRemovedOnCompletion = false
            layer.add(copy, forKey: Self.animationKey)
        }
    }

    private func paint(_ shape: CAShapeLayer, _ ink: Ink) {
        let line = colors.line.cgColor, accent = colors.accent.cgColor, background = colors.background.cgColor
        switch ink {
        case .line: shape.strokeColor = line; shape.fillColor = nil
        case .accent: shape.strokeColor = accent; shape.fillColor = nil
        case .accentFill: shape.strokeColor = nil; shape.fillColor = accent
        case .faint: shape.strokeColor = colors.line.withAlphaComponent(0.4).cgColor; shape.fillColor = nil
        case .faintFill: shape.strokeColor = nil; shape.fillColor = colors.line.withAlphaComponent(0.45).cgColor
        case .cover: shape.strokeColor = line; shape.fillColor = background
        case .coverAccent: shape.strokeColor = accent; shape.fillColor = background
        }
    }

    // MARK: - 搭图

    private func rebuild(_ kind: ToolIconKind) {
        canvas.sublayers?.forEach { $0.removeFromSuperlayer() }
        inks = []
        motions = []
        switch kind {
        case .thinking: buildThinking()
        case .writing: buildWriting()
        case .memory: buildMemory()
        case .browser: buildBrowser()
        case .code: buildCode()
        case .files: buildFiles()
        case .history: buildHistory()
        case .image: buildImage()
        case .reminders: buildReminders()
        case .alarm: buildAlarm()
        case .ask: buildAsk()
        case .skill: buildSkill()
        }
    }

    /// 一笔：路径用 48 格的坐标；`parent` 是要跟着一起动的那一组。
    @discardableResult
    private func shape(_ path: CGPath, _ ink: Ink, width: CGFloat = 3, in parent: CALayer? = nil) -> CAShapeLayer {
        let shape = CAShapeLayer()
        shape.frame = CGRect(x: 0, y: 0, width: Self.grid, height: Self.grid)
        shape.path = path
        shape.lineWidth = width
        shape.lineCap = .round
        shape.lineJoin = .round
        inks.append((shape, ink))
        (parent ?? canvas).addSublayer(shape)
        return shape
    }

    /// 一组一起动的层（笔、放大镜、闹钟……），锚点放在 `anchor`（48 格坐标）。
    private func group(anchor: CGPoint = CGPoint(x: 24, y: 24), in parent: CALayer? = nil) -> CALayer {
        let group = CALayer()
        group.bounds = CGRect(x: 0, y: 0, width: Self.grid, height: Self.grid)
        group.anchorPoint = CGPoint(x: anchor.x / Self.grid, y: anchor.y / Self.grid)
        group.position = anchor
        (parent ?? canvas).addSublayer(group)
        return group
    }

    /// 一道会从左往右长出来的短横（写字）：锚点在左端。
    @discardableResult
    private func bar(x: CGFloat, y: CGFloat, width: CGFloat, ink: Ink = .accentFill, in parent: CALayer? = nil) -> CAShapeLayer {
        let bar = CAShapeLayer()
        bar.anchorPoint = CGPoint(x: 0, y: 0.5)
        bar.bounds = CGRect(x: 0, y: 0, width: width, height: 2.6)
        bar.position = CGPoint(x: x, y: y + 1.3)
        bar.path = CGPath(roundedRect: bar.bounds, cornerWidth: 1.3, cornerHeight: 1.3, transform: nil)
        inks.append((bar, ink))
        (parent ?? canvas).addSublayer(bar)
        return bar
    }

    private func animate(_ layer: CALayer, _ keyPath: String, _ values: [Any], at times: [Double],
                         period: CFTimeInterval, smooth: Bool = false, offset: CFTimeInterval = 0) {
        let animation = CAKeyframeAnimation(keyPath: keyPath)
        animation.values = values
        animation.keyTimes = times.map { NSNumber(value: $0) }
        animation.duration = period
        animation.timeOffset = offset
        if smooth {
            animation.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: values.count - 1)
        }
        motions.append((layer, animation))
    }

    private static func points(_ list: [(CGFloat, CGFloat)], closed: Bool = false) -> CGPath {
        let path = CGMutablePath()
        path.addLines(between: list.map { CGPoint(x: $0.0, y: $0.1) })
        if closed { path.closeSubpath() }
        return path
    }

    private static func roundedRect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ radius: CGFloat) -> CGPath {
        CGPath(roundedRect: CGRect(x: x, y: y, width: width, height: height),
               cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    private static func circle(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) -> CGPath {
        CGPath(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2), transform: nil)
    }

    /// 四角星（闪光），以 (x, y) 为中心；放在自己的层里，好原地缩放。
    private func sparkle(_ x: CGFloat, _ y: CGFloat, radius: CGFloat) -> CAShapeLayer {
        let star = CAShapeLayer()
        star.bounds = CGRect(x: 0, y: 0, width: radius * 2, height: radius * 2)
        star.position = CGPoint(x: x, y: y)
        let inner = radius * 0.3
        let path = CGMutablePath()
        for index in 0..<8 {
            let angle = CGFloat(index) * .pi / 4 - .pi / 2
            let length = index.isMultiple(of: 2) ? radius : inner
            let point = CGPoint(x: radius + cos(angle) * length, y: radius + sin(angle) * length)
            if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        star.path = path
        inks.append((star, .accentFill))
        canvas.addSublayer(star)
        return star
    }

    /// 笔尖沿三行字走：每行从左写到右，写完第三行停一下，回到开头。
    private func writeAlongLines(_ layer: CALayer, left: CGFloat, right: CGFloat, rows: [CGFloat], period: CFTimeInterval) {
        let stops = [(left, rows[0]), (right, rows[0]), (left, rows[1]), (right, rows[1]),
                     (left, rows[2]), (right, rows[2]), (right, rows[2]), (left, rows[0])]
        animate(layer, "position", stops.map { NSValue(cgPoint: CGPoint(x: $0.0, y: $0.1)) },
                at: [0, 0.2, 0.25, 0.45, 0.5, 0.7, 0.85, 1], period: period)
        layer.position = CGPoint(x: right, y: rows[2])
    }

    /// 三道字一行接一行写出来，停一下一起擦掉。
    private func writeBars(_ bars: [CAShapeLayer], period: CFTimeInterval) {
        let plans: [([Double], [Double])] = [
            ([0, 1, 1, 0], [0, 0.2, 0.85, 1]),
            ([0, 0, 1, 1, 0], [0, 0.25, 0.45, 0.85, 1]),
            ([0, 0, 1, 1, 0], [0, 0.5, 0.7, 0.85, 1])
        ]
        for (bar, plan) in zip(bars, plans) {
            animate(bar, "transform.scale.x", plan.0, at: plan.1, period: period)
        }
    }

    // MARK: - 十二个图

    private func buildThinking() {
        func lobe(_ mirror: Bool) -> CGPath {
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: mirror ? 48 - x : x, y: y) }
            let path = CGMutablePath()
            path.move(to: p(22, 12))
            path.addCurve(to: p(14, 15), control1: p(19, 10), control2: p(15, 11))
            path.addCurve(to: p(10, 22), control1: p(10, 15), control2: p(8, 19))
            path.addCurve(to: p(10, 30), control1: p(7, 24), control2: p(7, 28))
            path.addCurve(to: p(17, 36), control1: p(9, 34), control2: p(13, 37))
            path.addCurve(to: p(22, 38), control1: p(18, 38), control2: p(20, 39))
            path.closeSubpath()
            return path
        }
        shape(lobe(false), .line)
        shape(lobe(true), .line)
        for (index, center) in [(16, 21), (17, 30), (32, 21), (31, 30)].enumerated() {
            let dot = shape(Self.circle(CGFloat(center.0), CGFloat(center.1), 2.6), .accentFill)
            animate(dot, "opacity", [0.15, 1, 0.15], at: [0, 0.5, 1], period: 1.2, offset: Double(index) * 0.3)
        }
    }

    private func buildWriting() {
        shape(Self.roundedRect(10, 8, 26, 32, 3), .line)
        let bars = [15, 21, 27].map { bar(x: 15, y: CGFloat($0), width: 14) }
        writeBars(bars, period: 3)
        let pen = group(anchor: .zero)
        shape(Self.points([(0, 0), (1.5, -5), (9.5, -13), (13, -9.5), (5, -1.5)], closed: true), .cover, width: 2.2, in: pen)
        writeAlongLines(pen, left: 15, right: 29, rows: [16, 22, 28], period: 3)
    }

    private func buildMemory() {
        shape(Self.points([(11, 11), (35, 11), (35, 38), (11, 38)], closed: true), .line)
        shape(Self.roundedRect(8, 8, 30, 5, 2.5), .cover)
        shape(Self.roundedRect(8, 36, 30, 5, 2.5), .cover)
        let bars = [18, 24, 30].map { bar(x: 14, y: CGFloat($0), width: 16) }
        writeBars(bars, period: 3)
        for (index, star) in [sparkle(43, 13.5, radius: 4), sparkle(5, 24.8, radius: 3.2)].enumerated() {
            animate(star, "transform.scale", [0.2, 1, 0.2], at: [0, 0.5, 1], period: 1.6, smooth: true, offset: Double(index) * 0.6)
        }
        let quill = group(anchor: .zero)
        let feather = CGMutablePath()
        feather.move(to: .zero)
        feather.addCurve(to: CGPoint(x: 17, y: -15), control1: CGPoint(x: 3, y: -7), control2: CGPoint(x: 9, y: -13))
        feather.addCurve(to: .zero, control1: CGPoint(x: 15, y: -7), control2: CGPoint(x: 9, y: -3))
        shape(feather, .cover, width: 2.2, in: quill)
        shape(Self.points([(0, 0), (10, -8)]), .line, width: 1.6, in: quill)
        writeAlongLines(quill, left: 14, right: 30, rows: [19, 25, 31], period: 3)
    }

    private func buildBrowser() {
        shape(Self.circle(24, 24, 14), .line)
        shape(Self.points([(10, 24), (38, 24)]), .faint)
        shape(Self.points([(13, 17), (35, 17)]), .faint)
        shape(Self.points([(13, 31), (35, 31)]), .faint)
        func meridian(_ radiusX: CGFloat) -> CGPath {
            CGPath(ellipseIn: CGRect(x: 24 - radiusX, y: 10, width: radiusX * 2, height: 28), transform: nil)
        }
        let front = shape(meridian(6), .accent)
        let back = shape(meridian(0.5), .accent)
        animate(front, "path", [meridian(14), meridian(0.5), meridian(14)], at: [0, 0.5, 1], period: 2.4)
        animate(back, "path", [meridian(0.5), meridian(14), meridian(0.5)], at: [0, 0.5, 1], period: 2.4)
    }

    private func buildCode() {
        shape(Self.roundedRect(7, 9, 34, 23, 3), .line)
        shape(Self.points([(18, 38), (30, 38)]), .line)
        shape(Self.points([(24, 32), (24, 38)]), .line)
        let screen = CALayer()
        screen.frame = CGRect(x: 10, y: 12, width: 28, height: 17)
        screen.masksToBounds = true
        canvas.addSublayer(screen)
        let lines = CALayer()
        lines.frame = CGRect(x: 0, y: 0, width: 28, height: 40)
        screen.addSublayer(lines)
        // 四行一组循环（每组 16 高），往上滚一组正好接上。
        let pattern: [(CGFloat, CGFloat, Bool)] = [(2, 9, true), (4, 16, false), (4, 8, true), (2, 13, false)]
        for row in 0..<9 {
            let item = pattern[row % 4]
            bar(x: item.0, y: CGFloat(2 + row * 4), width: item.1, ink: item.2 ? .accentFill : .faintFill, in: lines)
        }
        animate(lines, "transform.translation.y", [0, -16], at: [0, 1], period: 2)
    }

    private func buildFiles() {
        shape(Self.points([(8, 16), (19, 16), (22, 19), (40, 19), (40, 38), (8, 38)], closed: true), .line)
        let sheet = group()
        shape(Self.roundedRect(13, 12, 22, 20, 1.5), .cover, in: sheet)
        shape(Self.points([(17, 17), (31, 17)]), .accent, in: sheet)
        shape(Self.points([(17, 21), (27, 21)]), .accent, in: sheet)
        animate(sheet, "transform.translation.y", [7, -3, 7], at: [0, 0.5, 1], period: 2, smooth: true)
        shape(Self.points([(8, 23), (40, 23), (40, 38), (8, 38)], closed: true), .cover)
    }

    private func buildHistory() {
        shape(Self.roundedRect(6, 9, 22, 13, 4), .line)
        shape(Self.roundedRect(20, 26, 22, 13, 4), .line)
        shape(Self.points([(11, 15.5), (23, 15.5)]), .faint)
        shape(Self.points([(25, 32.5), (37, 32.5)]), .faint)
        let lens = group(anchor: .zero)
        shape(Self.circle(0, 0, 6), .coverAccent, in: lens)
        shape(Self.points([(4.5, 4.5), (9.5, 9.5)]), .accent, in: lens)
        lens.position = CGPoint(x: 15, y: 16)
        animate(lens, "position", [CGPoint(x: 15, y: 16), CGPoint(x: 30, y: 32), CGPoint(x: 15, y: 16)].map { NSValue(cgPoint: $0) },
                at: [0, 0.5, 1], period: 2.6, smooth: true)
    }

    private func buildImage() {
        shape(Self.roundedRect(8, 10, 32, 28, 3), .line)
        let sun = group(anchor: CGPoint(x: 17, y: 19))
        shape(Self.circle(17, 19, 3.2), .accentFill, in: sun)
        animate(sun, "transform.scale", [0, 0, 1, 1, 0], at: [0, 0.1, 0.35, 0.85, 1], period: 2.6)
        let hills = shape(Self.points([(11, 34), (20, 25), (26, 31), (30, 27), (37, 34)]), .accent)
        animate(hills, "strokeEnd", [0, 1, 1, 0], at: [0, 0.45, 0.85, 1], period: 2.6)
    }

    private func buildReminders() {
        let plans: [([Double], [Double])] = [
            ([0, 1, 1, 0], [0, 0.15, 0.85, 1]),
            ([0, 0, 1, 1, 0], [0, 0.25, 0.4, 0.85, 1]),
            ([0, 0, 1, 1, 0], [0, 0.5, 0.65, 0.85, 1])
        ]
        for (row, top) in [10, 21, 32].enumerated() {
            let y = CGFloat(top)
            shape(Self.roundedRect(9, y, 7, 7, 1.5), .line)
            shape(Self.points([(21, y + 3.5), (row == 2 ? 33 : 39, y + 3.5)]), .faint)
            let check = shape(Self.points([(10.5, y + 3.5), (12.5, y + 5.5), (16.5, y + 1)]), .accent)
            animate(check, "strokeEnd", plans[row].0, at: plans[row].1, period: 3)
        }
    }

    private func buildAlarm() {
        let clock = group(anchor: CGPoint(x: 24, y: 26))
        shape(Self.circle(24, 26, 12), .line, in: clock)
        shape(Self.points([(24, 20), (24, 26), (29, 29)]), .accent, in: clock)
        let bells = CGMutablePath()
        bells.move(to: CGPoint(x: 11, y: 15))
        bells.addQuadCurve(to: CGPoint(x: 18, y: 10), control: CGPoint(x: 12, y: 9))
        bells.move(to: CGPoint(x: 37, y: 15))
        bells.addQuadCurve(to: CGPoint(x: 30, y: 10), control: CGPoint(x: 36, y: 9))
        bells.move(to: CGPoint(x: 16, y: 37))
        bells.addLine(to: CGPoint(x: 13, y: 40))
        bells.move(to: CGPoint(x: 32, y: 37))
        bells.addLine(to: CGPoint(x: 35, y: 40))
        shape(bells, .line, in: clock)
        let tilt = 0.17
        animate(clock, "transform.rotation.z", [0, -tilt, tilt, -tilt, tilt, -tilt, tilt, -tilt, 0, 0],
                at: [0, 0.05, 0.1, 0.15, 0.2, 0.25, 0.3, 0.35, 0.4, 1], period: 1.6)
    }

    private func buildAsk() {
        let bubble = CGMutablePath()
        bubble.move(to: CGPoint(x: 12, y: 9))
        bubble.addLine(to: CGPoint(x: 36, y: 9))
        bubble.addQuadCurve(to: CGPoint(x: 40, y: 13), control: CGPoint(x: 40, y: 9))
        bubble.addLine(to: CGPoint(x: 40, y: 28))
        bubble.addQuadCurve(to: CGPoint(x: 36, y: 32), control: CGPoint(x: 40, y: 32))
        bubble.addLine(to: CGPoint(x: 21, y: 32))
        bubble.addLine(to: CGPoint(x: 14, y: 38))
        bubble.addLine(to: CGPoint(x: 14, y: 32))
        bubble.addLine(to: CGPoint(x: 12, y: 32))
        bubble.addQuadCurve(to: CGPoint(x: 8, y: 28), control: CGPoint(x: 8, y: 32))
        bubble.addLine(to: CGPoint(x: 8, y: 13))
        bubble.addQuadCurve(to: CGPoint(x: 12, y: 9), control: CGPoint(x: 8, y: 9))
        bubble.closeSubpath()
        shape(bubble, .line)
        let mark = group()
        let hook = CGMutablePath()
        hook.addArc(center: CGPoint(x: 24, y: 16.5), radius: 4, startAngle: .pi, endAngle: .pi * 0.38, clockwise: false)
        hook.addQuadCurve(to: CGPoint(x: 24, y: 23), control: CGPoint(x: 24, y: 21))
        shape(hook, .accent, in: mark)
        shape(Self.circle(24, 26.8, 1.7), .accentFill, in: mark)
        animate(mark, "transform.translation.y", [0, -2.5, 0], at: [0, 0.5, 1], period: 1, smooth: true)
    }

    private func buildSkill() {
        func page(_ mirror: Bool) -> CGPath {
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: mirror ? 48 - x : x, y: y) }
            let path = CGMutablePath()
            path.move(to: p(24, 14))
            path.addCurve(to: p(8, 12), control1: p(20, 11), control2: p(14, 11))
            path.addLine(to: p(8, 36))
            path.addCurve(to: p(24, 38), control1: p(14, 35), control2: p(20, 35))
            path.closeSubpath()
            return path
        }
        shape(page(false), .line)
        shape(page(true), .line)
        let leaf = group()
        shape(page(true), .coverAccent, in: leaf)
        animate(leaf, "transform.scale.x", [1, 1, -1, -1], at: [0, 0.15, 0.65, 1], period: 2.2, smooth: true)
    }
}
