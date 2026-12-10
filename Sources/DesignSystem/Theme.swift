import SwiftUI
import UIKit

/// 设计令牌，对应设计稿「视频 App · Liquid Glass UI」中的 CSS 变量
enum Theme {
    static let pink = Color(hex: 0xFB7299)
    static let uiPink = UIColor(hex: 0xFB7299)

    /// 使用原有索引 0 / 2，避免旧设置中的苹果蓝变成其他颜色。
    static let accents: [Color] = [pink, pink, Color(uiColor: .systemBlue)]
    static func accent(index: Int, custom: Int) -> Color {
        if index == 4 { return Color(hex: UInt32(clamping: custom) & 0xFFFFFF) }
        return index == 2 ? Color(uiColor: .systemBlue) : pink
    }

    static func uiAccent(index: Int, custom: Int) -> UIColor {
        if index == 4 { return UIColor(hex: UInt32(clamping: custom) & 0xFFFFFF) }
        return index == 2 ? .systemBlue : uiPink
    }

    @MainActor static var currentUIAccent: UIColor {
        let defaults = UserDefaults.standard
        let idx = defaults.integer(forKey: "accentIndex")
        let custom = defaults.object(forKey: "customAccentRGB") as? Int ?? 0xFB7299
        return uiAccent(index: idx, custom: custom)
    }

    @MainActor static var currentAccent: Color {
        let defaults = UserDefaults.standard
        let idx = defaults.integer(forKey: "accentIndex")
        let custom = defaults.object(forKey: "customAccentRGB") as? Int ?? 0xFB7299
        return accent(index: idx, custom: custom)
    }

    @MainActor static var background: Color {
        AppearancePalette.shared.soft ? Color(uiColor: .secondarySystemBackground) : Color(uiColor: .systemBackground)
    }

    @MainActor static var uiBackground: UIColor {
        AppearancePalette.shared.soft ? .secondarySystemBackground : .systemBackground
    }

    /// --fg2
    static let uiSecondaryText = UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 235 / 255, green: 235 / 255, blue: 245 / 255, alpha: 0.62)
            : UIColor(red: 60 / 255, green: 60 / 255, blue: 67 / 255, alpha: 0.78)
    }
    static let secondaryText = Color(uiColor: uiSecondaryText)

    /// --sel：选中胶囊底色
    static let uiSelection = UIColor { trait in
        trait.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.16) : UIColor(white: 0, alpha: 0.06)
    }
    static let selection = Color(uiColor: uiSelection)

    /// --sep
    static let uiSeparator = UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(white: 1, alpha: 0.12)
            : UIColor(red: 60 / 255, green: 60 / 255, blue: 67 / 255, alpha: 0.14)
    }
    static let separator = Color(uiColor: uiSeparator)

    /// --card：分组卡片
    private static let uiStandardCard = UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 0x1C / 255, green: 0x1C / 255, blue: 0x1E / 255, alpha: 1)
            : UIColor(red: 0xF2 / 255, green: 0xF2 / 255, blue: 0xF7 / 255, alpha: 1)
    }
    @MainActor static var uiCard: UIColor {
        AppearancePalette.shared.soft ? .tertiarySystemBackground : uiStandardCard
    }
    @MainActor static var card: Color { Color(uiColor: uiCard) }
}

@MainActor @Observable
final class AppearancePalette {
    static let shared = AppearancePalette()
    static let didChangeNotification = Notification.Name("NewBi.AppearancePaletteDidChange")

    var mode = UserDefaults.standard.integer(forKey: "appearance") {
        didSet {
            guard mode != oldValue else { return }
            NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
        }
    }
    var soft: Bool { mode == 3 || mode == 4 }

    var interfaceStyle: UIUserInterfaceStyle {
        switch mode {
        case 1, 3: .light
        case 2, 4: .dark
        default: .unspecified
        }
    }

    var accentIndex: Int = UserDefaults.standard.integer(forKey: "accentIndex") {
        didSet {
            guard accentIndex != oldValue else { return }
            NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
        }
    }

    var customAccentRGB: Int = UserDefaults.standard.object(forKey: "customAccentRGB") as? Int ?? 0xFB7299 {
        didSet {
            guard customAccentRGB != oldValue else { return }
            NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
        }
    }

    func syncFromDefaults() {
        let defaults = UserDefaults.standard
        mode = defaults.integer(forKey: "appearance")
        accentIndex = defaults.integer(forKey: "accentIndex")
        customAccentRGB = defaults.object(forKey: "customAccentRGB") as? Int ?? 0xFB7299
    }
}

/// 动效令牌，对应「动效规范」画板
enum Motion {
    /// 微交互 180ms (.2, .8, .2, 1)
    static let micro = Animation.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.18)
    /// 组件切换 spring response .32 · damping .86
    static let component = Animation.spring(response: 0.32, dampingFraction: 0.86)
    /// Tab / 频道切换：左右平移 420ms (.32, .72, 0, 1)
    static let tab = Animation.timingCurve(0.32, 0.72, 0, 1, duration: 0.42)
    /// 入场：blur 8 → 0、y 14 → 0，间隔 50ms
    static let entrance = Animation.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.56)
    static let stagger = 0.05
    /// 视频页从卡片封面展开
    static let stageOpen = Animation.spring(response: 0.46, dampingFraction: 0.88)
    /// 从迷你胶囊展开（距离更长，稍慢一点）
    static let stageExpand = Animation.spring(response: 0.5, dampingFraction: 0.87)
    /// 收进胶囊 / 收回卡片
    static let stageClose = Animation.spring(response: 0.42, dampingFraction: 0.9)

    // MARK: UIKit Spring Timing Parameters (120Hz UIViewPropertyAnimator)

    @MainActor
    static func stageOpenAnimator(initialVelocity: CGVector = .zero) -> UIViewPropertyAnimator {
        let timing = UISpringTimingParameters(duration: 0.46, bounce: 0.12, initialVelocity: initialVelocity)
        return UIViewPropertyAnimator(duration: 0, timingParameters: timing)
    }

    @MainActor
    static func stageExpandAnimator(initialVelocity: CGVector = .zero) -> UIViewPropertyAnimator {
        let timing = UISpringTimingParameters(duration: 0.50, bounce: 0.13, initialVelocity: initialVelocity)
        return UIViewPropertyAnimator(duration: 0, timingParameters: timing)
    }

    @MainActor
    static func stageCloseAnimator(initialVelocity: CGVector = .zero) -> UIViewPropertyAnimator {
        let timing = UISpringTimingParameters(duration: 0.42, bounce: 0.10, initialVelocity: initialVelocity)
        return UIViewPropertyAnimator(duration: 0, timingParameters: timing)
    }

    @MainActor
    static func componentAnimator() -> UIViewPropertyAnimator {
        let timing = UISpringTimingParameters(duration: 0.32, bounce: 0.14)
        return UIViewPropertyAnimator(duration: 0, timingParameters: timing)
    }
}

extension EnvironmentValues {
    @Entry var accent: Color = Theme.pink
}

extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }

    /// 浅色模式压暗 28% 保证 4.5:1 对比度
    func accentText(for style: UIUserInterfaceStyle) -> UIColor {
        guard style != .dark else { return self }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard getRed(&r, green: &g, blue: &b, alpha: &a) else { return self }
        let factor: CGFloat = 0.72
        return UIColor(red: r * factor, green: g * factor, blue: b * factor, alpha: a)
    }

    var accentFill: UIColor {
        accentText(for: .light)
    }
}

extension UIFont {
    static func serif(_ size: CGFloat, weight: UIFont.Weight = .semibold) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        if let descriptor = base.fontDescriptor.withDesign(.serif) {
            return UIFont(descriptor: descriptor, size: size)
        }
        return base
    }
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity
        )
    }

    static func dynamic(light: UIColor, dark: UIColor) -> Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : light })
    }

    /// --act：文字用强调色，浅色模式压暗 28% 保证 4.5:1 对比度
    func accentText(_ scheme: ColorScheme) -> Color {
        scheme == .light ? mix(with: .black, by: 0.28) : self
    }

    /// --acf：实心按钮底色（关注、发布、会员角标）
    var accentFill: Color { mix(with: .black, by: 0.28) }
}

extension Font {
    /// 设计稿标题用宋体（Songti SC）。iOS 未预装，见 DESIGN.md §7.3；暂以系统 serif 兜底
    static func serif(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .serif)
    }
}

extension Int {
    /// 12.6万 / 3.2亿
    var biliCount: String {
        let text: String
        switch self {
        case 100_000_000...: text = String(format: "%.1f亿", Double(self) / 1e8)
        case 10_000...: text = String(format: "%.1f万", Double(self) / 1e4)
        default: return "\(self)"
        }
        return text.replacingOccurrences(of: ".0", with: "")
    }

    /// 秒 → 12:08 / 1:02:33
    var durationText: String {
        let h = self / 3600, m = (self % 3600) / 60, s = self % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }
}

/// 主题背景必须画在页面内部，不能只放在容器背后。
private struct AppPageBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { Theme.background.ignoresSafeArea() }
    }
}

extension View {
    func appPageBackground() -> some View { modifier(AppPageBackground()) }
}
