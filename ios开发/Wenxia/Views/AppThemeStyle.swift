import SwiftUI
import UIKit

/// `Equatable` 供正文封存页判断"显示设置变没变"（`SealedMarkdownEnvironment`）。
/// 颜色都是现成的静态实例（浅色、深色各一份，跟着外观自己换），同一套配色比较时当场相等。
struct AppThemeStyle: Equatable {
    var screenBackground: Color
    var surface: Color
    var elevatedSurface: Color
    var composerSurface: Color
    var userBubble: Color
    var assistantBubble: Color
    var controlSurface: Color
    var border: Color
    var subtleBorder: Color
    var primaryText: Color
    var userText: Color
    var secondaryText: Color
    var icon: Color
    var shadow: Color
    /// 按钮、选中、重点图标的颜色：配色自带的，或用户在"强调色"里另选的（见 `AppSettings.themeStyle`）。
    var accent: Color
    var showsAssistantAvatar: Bool

    static let system = AppPalette.standard.style
}

private struct AppThemeStyleKey: EnvironmentKey {
    static let defaultValue = AppThemeStyle.system
}

extension EnvironmentValues {
    var appThemeStyle: AppThemeStyle {
        get { self[AppThemeStyleKey.self] }
        set { self[AppThemeStyleKey.self] = newValue }
    }
}

extension AppSettings {
    /// 当前配色 + 强调色。强调色选了"跟随配色"就用配色自带的。
    var themeStyle: AppThemeStyle {
        guard let fixed = accentColor.fixedColor else { return palette.style }
        var style = palette.style
        style.accent = fixed
        return style
    }
}

extension AppTheme {
    var colorScheme: ColorScheme? {
        switch self {
        case .system:
            return nil
        case .light:
            return .light
        case .dark:
            return .dark
        }
    }
}

/// 一套配色的原料：每样一个会跟着浅色 / 深色自己换的颜色。设置页的小样图把它们分别按浅色、深色取出来画，
/// 不跟着当前外观走（第 62 条：原来"浅色"的小样图在深色模式下画成了黑的）。
struct AppPaletteColors {
    let screen: UIColor
    let elevated: UIColor
    let composer: UIColor
    let userBubble: UIColor
    let control: UIColor
    let line: UIColor
    let primaryText: UIColor
    let secondaryText: UIColor
    let accent: UIColor
}

extension AppPalette {
    var colors: AppPaletteColors {
        switch self {
        case .standard: return Self.standardColors
        case .warm: return Self.warmColors
        case .slate: return Self.slateColors
        case .green: return Self.greenColors
        case .mono: return Self.monoColors
        }
    }

    var style: AppThemeStyle {
        switch self {
        case .standard: return Self.standardStyle
        case .warm: return Self.warmStyle
        case .slate: return Self.slateStyle
        case .green: return Self.greenStyle
        case .mono: return Self.monoStyle
        }
    }

    // MARK: 颜色值（浅色 / 深色）

    /// 系统：系统自带的颜色，蓝色强调（10-23 第二轮以前叫"默认"，默认配色改成了米黄）。
    private static let standardColors = AppPaletteColors(
        screen: .systemBackground,
        elevated: .secondarySystemBackground,
        composer: .secondarySystemBackground,
        userBubble: .secondarySystemBackground,
        control: .secondarySystemBackground,
        line: .separator,
        primaryText: .label,
        secondaryText: .secondaryLabel,
        accent: .systemBlue
    )

    /// 米黄：偏黄的纸色、墨色字，赭黄强调（10-22 用户要的那种暖黄色调）。
    /// 10-23 第三轮：前两轮的底色、深色值和 Claude 的一模一样、强调色是它的陶土橙（用户："不要照抄claude"），
    /// 换成自己的：纸色更黄一点，深色是偏暖的墨色，强调色赭黄（发送按钮上白色箭头，浅色约 5:1、深色约 3.7:1）。
    /// 10-23 11:5x：用户嫌深色"像屎"，看了浅色三个样图选 A"更白一点"：浅色的纸色、卡片、输入栏、气泡都往白里提一点（深色没动）。
    private static let warmColors = AppPaletteColors(
        screen: .pair(0xFDFBF6, 0x1F1E1B),
        elevated: .pair(0xF4F1E8, 0x2A2925),
        composer: .pair(0xFFFFFF, 0x2A2925),
        userBubble: .pair(0xF0ECE1, 0x34322D),
        control: .pair(0xF0ECE1, 0x2E2C28),
        line: .pair(0x24221D, 0xF1EDE3, alpha: 0.29),
        primaryText: .pair(0x24221D, 0xF1EDE3),
        secondaryText: .pair(0x6E685C, 0xA6A093),
        accent: .pair(0x9A611C, 0xB07A30)
    )

    /// 石板：偏冷的灰蓝。
    private static let slateColors = AppPaletteColors(
        screen: .pair(0xF7F8FA, 0x15181C),
        elevated: .pair(0xEEF1F5, 0x1F242A),
        composer: .pair(0xFFFFFF, 0x1F242A),
        userBubble: .pair(0xE8ECF2, 0x262C34),
        control: .pair(0xEBEEF3, 0x232931),
        line: .pair(0x1C2128, 0xE8ECF1, alpha: 0.29),
        primaryText: .pair(0x1C2128, 0xE8ECF1),
        secondaryText: .pair(0x5F6874, 0x9AA4B0),
        accent: .pair(0x3F6597, 0x5B82C2)
    )

    /// 松绿：淡淡的绿灰。
    private static let greenColors = AppPaletteColors(
        screen: .pair(0xF6F8F4, 0x141915),
        elevated: .pair(0xEDF1EA, 0x1D241F),
        composer: .pair(0xFFFFFF, 0x1D241F),
        userBubble: .pair(0xE6ECE2, 0x253028),
        control: .pair(0xE9EEE5, 0x222A24),
        line: .pair(0x1B211C, 0xE6ECE7, alpha: 0.29),
        primaryText: .pair(0x1B211C, 0xE6ECE7),
        secondaryText: .pair(0x5E6A60, 0x98A59B),
        accent: .pair(0x2F7A55, 0x3F9A6C)
    )

    /// 黑白：浅色纯白、深色纯黑（OLED 省电），蓝色强调。
    private static let monoColors = AppPaletteColors(
        screen: .pair(0xFFFFFF, 0x000000),
        elevated: .pair(0xF4F4F4, 0x121212),
        composer: .pair(0xF4F4F4, 0x141414),
        userBubble: .pair(0xF0F0F0, 0x1C1C1C),
        control: .pair(0xF0F0F0, 0x1A1A1A),
        line: .pair(0x000000, 0xFFFFFF, alpha: 0.29),
        primaryText: .pair(0x000000, 0xFFFFFF),
        secondaryText: .pair(0x6B6B6B, 0x9A9A9A),
        accent: .systemBlue
    )

    private static let standardStyle = makeStyle(standardColors)
    private static let warmStyle = makeStyle(warmColors)
    private static let slateStyle = makeStyle(slateColors)
    private static let greenStyle = makeStyle(greenColors)
    private static let monoStyle = makeStyle(monoColors)

    /// 用户气泡一律是中性底 + 正文颜色的字（第 62 条：原来默认是亮蓝底白字）。
    private static func makeStyle(_ colors: AppPaletteColors) -> AppThemeStyle {
        let primary = Color(uiColor: colors.primaryText)
        return AppThemeStyle(
            screenBackground: Color(uiColor: colors.screen),
            surface: Color(uiColor: colors.screen),
            elevatedSurface: Color(uiColor: colors.elevated),
            composerSurface: Color(uiColor: colors.composer),
            userBubble: Color(uiColor: colors.userBubble),
            assistantBubble: Color.clear,
            controlSurface: Color(uiColor: colors.control),
            border: Color(uiColor: colors.line).opacity(0.32),
            subtleBorder: Color(uiColor: colors.line).opacity(0.18),
            primaryText: primary,
            userText: primary,
            secondaryText: Color(uiColor: colors.secondaryText),
            icon: Color(uiColor: colors.secondaryText),
            shadow: Color.black.opacity(0.10),
            accent: Color(uiColor: colors.accent),
            // 10-23 第二轮：回答前面不放头像（用户嫌灰底方块"廉价"，样图里没有头像，用户说"做去吧"）。
            showsAssistantAvatar: false
        )
    }
}

extension AppAccentColor {
    /// 用户另选的强调色；"跟随配色"时是 nil。每种只建一次，`AppThemeStyle` 比较时当场相等。
    var fixedColor: Color? {
        Self.fixedColors[self]
    }

    /// 设置页色块用：跟随配色时画当前配色自带的强调色。
    func swatchColor(palette: AppPalette) -> Color {
        fixedColor ?? palette.style.accent
    }

    var uiColor: UIColor? {
        switch self {
        case .automatic:
            return nil
        case .blue:
            return UIColor(red: 0.000, green: 0.478, blue: 1.000, alpha: 1)
        case .teal:
            return UIColor(red: 0.000, green: 0.680, blue: 0.640, alpha: 1)
        case .green:
            return UIColor(red: 0.204, green: 0.780, blue: 0.349, alpha: 1)
        case .orange:
            return UIColor(red: 1.000, green: 0.584, blue: 0.000, alpha: 1)
        case .pink:
            return UIColor(red: 1.000, green: 0.176, blue: 0.333, alpha: 1)
        }
    }

    private static let fixedColors: [AppAccentColor: Color] = Dictionary(uniqueKeysWithValues:
        allCases.compactMap { accent in accent.uiColor.map { (accent, Color(uiColor: $0)) } })
}

/// 配色和用量统计的图（第 65 条）共用。
extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }

    /// 浅色、深色各一个值，跟着界面外观自己换。
    static func pair(_ light: UInt32, _ dark: UInt32, alpha: CGFloat = 1) -> UIColor {
        let lightColor = UIColor(hex: light, alpha: alpha)
        let darkColor = UIColor(hex: dark, alpha: alpha)
        return UIColor { $0.userInterfaceStyle == .dark ? darkColor : lightColor }
    }
}
