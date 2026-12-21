import SwiftUI
import UIKit

/// 第 332 条（12-14 用户："app在启动的时候加一个加载动画 然后很多该热的热一下"；样式来回看了几版后定："算了 就去掉博文就行 开始做吧"）：
/// 打开 App 时整屏盖一层开屏——App 图标在中间偏上（上下空白 2:3），下面 "Hesper"，屏幕最底下灰色小字"加载中"。
/// 不做动画（波纹用户去掉了），后面主线程忙着预热、读对话也看不出卡。什么时候淡出见 `LaunchSplashGate`，热什么见 `LaunchWarmUp`。
struct LaunchSplashView: View {
    @Environment(\.appThemeStyle) private var theme

    static let iconSide: CGFloat = 76
    /// 图标、字一组的高度（图标 + 间距 + 字），用来按 2:3 分上下空白。
    private static let groupHeight: CGFloat = iconSide + 22 + 26

    var body: some View {
        GeometryReader { proxy in
            let spare = max(0, proxy.size.height - Self.groupHeight)
            VStack(spacing: 0) {
                Color.clear.frame(height: spare * 0.4)
                Image("LaunchIcon")
                    .resizable()
                    .interpolation(.high)
                    .frame(width: Self.iconSide, height: Self.iconSide)
                    .clipShape(RoundedRectangle(cornerRadius: Self.iconSide * 0.2237, style: .continuous))
                Text("Hesper")
                    .font(.system(size: 20, weight: .medium))
                    .tracking(1.2)
                    .foregroundStyle(theme.primaryText)
                    .frame(height: 26)
                    .padding(.top, 22)
                Spacer(minLength: 0)
                Text("加载中")
                    .font(.system(size: 13))
                    .tracking(1.6)
                    .foregroundStyle(theme.secondaryText)
                    .padding(.bottom, 30)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .background(theme.screenBackground.ignoresSafeArea())
        // 盖着的时候点不到下面（底色本身就接点按，这里写明）。
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Hesper，加载中")
    }
}

/// 开屏什么时候淡出（第 332 条）：对话显示出来、预热做完才淡出；最少 0.8 秒，最多 3 秒（到点不管好没好都淡出，剩下的交给"加载对话中"）。
enum LaunchSplashGate {
    static let minimumSeconds: Double = 0.8
    static let maximumSeconds: Double = 3
    static let fadeSeconds: Double = 0.45

    /// 还要再等多少秒；`nil` 表示现在就淡出。没好的时候返回到最多 3 秒还剩多少（中途好了会再算一次）。
    static func remainingWait(elapsed: Double, ready: Bool) -> Double? {
        if elapsed >= maximumSeconds { return nil }
        if ready { return elapsed >= minimumSeconds ? nil : minimumSeconds - elapsed }
        return maximumSeconds - elapsed
    }
}

/// 开屏后面先把"第一次用才准备、准备时会卡"的东西做一遍（第 332 条）。挑哪些看的是真机卡顿记录（12-12～12-14 带栈的 156 条）：
/// 键盘那套（TextInputUI，83 条）、第一次排中文和读字体（CoreNLP/mecab、FontParser）、打开设置时读系统图标（CoreUI）。
/// WebKit/JS 只出现 4 次、热它太重，不热。每一步之间让出一帧，开屏先画出来；整段在主线程上（这些缓存都是全进程的，主线程做最稳）。
@MainActor
enum LaunchWarmUp {
    /// 开屏后面跑一遍，返回用了多少毫秒。
    @discardableResult
    static func run(dynamicTypeSize: DynamicTypeSize) async -> Double {
        // 先等开屏画出来（系统启动白屏换成开屏），再开始占主线程。
        try? await Task.sleep(for: .milliseconds(60))
        let start = CACurrentMediaTime()
        StallRecorder.mark("开屏预热")
        warmKeyboard()
        try? await Task.sleep(for: .milliseconds(16))
        warmText(dynamicTypeSize: dynamicTypeSize)
        try? await Task.sleep(for: .milliseconds(16))
        warmSymbols()
        _ = APIConfiguration.catalogMetadata(for: "launch-warm-up")
        #if DEBUG
        lastKeyboardWarmed = keyboardWarmed
        #endif
        return (CACurrentMediaTime() - start) * 1000
    }

    #if DEBUG
    /// 测试用：最近一次预热里，看不见的输入框有没有真的成为第一响应者（没成就等于没热到键盘）。
    static var lastKeyboardWarmed = false
    #endif
    private static var keyboardWarmed = false

    /// 键盘：一个看不见的系统文字框（聊天输入框 `TextEditor` 底下也是它）同一轮里打开再收起，键盘那套第一次的准备先做掉。
    /// 同一轮里收起，键盘不会画出来（推测，测试里数键盘通知）。开屏盖着，这时没有别的输入框在输入。
    static func warmKeyboard(in window: UIWindow? = nil) {
        keyboardWarmed = false
        guard let window = window ?? activeWindow() else { return }
        let field = UITextView(frame: CGRect(x: -4000, y: -4000, width: 40, height: 40))
        field.autocapitalizationType = .sentences
        field.autocorrectionType = .default
        field.isAccessibilityElement = false
        field.accessibilityElementsHidden = true
        window.addSubview(field)
        if field.becomeFirstResponder() {
            keyboardWarmed = true
            field.resignFirstResponder()
        }
        field.removeFromSuperview()
    }

    static let sampleText = "你好，今天想聊点什么？我们可以一起整理思路、写代码、查资料。回答会分段显示，公式、表格和代码块也能看清楚。Hesper 1234567890 ABCabc，。！？、（）《》"

    /// 中文和字体：常用的几种字号、粗细和等宽字，各把一段中英混排的话排版（和正文一样用 TextKit 2）、再画一遍，
    /// 字体文件、断行和字形缓存先建好。字号跟设置里的"字体大小"。
    static func warmText(dynamicTypeSize: DynamicTypeSize) {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))
        let styles: [UIFont.TextStyle] = [.body, .subheadline, .headline, .footnote, .caption1, .title3]
        var fonts = styles.map { UIFont.preferredFont(forTextStyle: $0, compatibleWith: traits) }
        let bodySize = fonts[0].pointSize
        fonts.append(.systemFont(ofSize: bodySize, weight: .medium))
        fonts.append(.systemFont(ofSize: bodySize, weight: .semibold))
        fonts.append(.systemFont(ofSize: bodySize, weight: .bold))
        fonts.append(.monospacedSystemFont(ofSize: bodySize * 0.88, weight: .regular))
        let width: CGFloat = 220
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: 160))
        _ = renderer.image { _ in
            for font in fonts {
                let text = NSAttributedString(string: sampleText, attributes: [.font: font])
                let storage = NSTextContentStorage()
                let manager = NSTextLayoutManager()
                storage.addTextLayoutManager(manager)
                let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
                container.lineFragmentPadding = 0
                manager.textContainer = container
                storage.attributedString = text
                manager.ensureLayout(for: manager.documentRange)
                text.draw(with: CGRect(x: 0, y: 0, width: width, height: 160), options: [.usesLineFragmentOrigin], context: nil)
            }
        }
    }

    /// 设置首页那一列系统图标（`SettingsView` 里的 systemImage）先读出来画一遍：真机"打开设置"的卡顿里不少在读图标（CoreUI）。
    static let settingsSymbols = [
        "house", "server.rack", "paintpalette", "gearshape.2", "folder", "doc.text", "books.vertical", "bell",
        "clock.arrow.circlepath", "chart.bar", "waveform.path.ecg", "hand.raised", "questionmark.circle", "info.circle",
        "lock.fill", "chevron.left", "chevron.right"
    ]

    static func warmSymbols() {
        let configuration = UIImage.SymbolConfiguration(textStyle: .body)
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 28, height: 28))
        _ = renderer.image { _ in
            for name in settingsSymbols {
                UIImage(systemName: name, withConfiguration: configuration)?.draw(in: CGRect(x: 2, y: 2, width: 24, height: 24))
            }
        }
    }

    private static func activeWindow() -> UIWindow? {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
        return windows.first(where: \.isKeyWindow) ?? windows.first
    }
}
