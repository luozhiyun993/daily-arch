import CoreText
import SwiftUI

// 设计语言见设计文档 3.9 节（方案 E）。颜色、字体、形状都集中在这个文件里。

extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1)
    }
}

enum Palette {
    static let ivory = Color(hex: 0xFAF9F5)      // 页面底色
    static let card = Color.white
    static let ink = Color(hex: 0x141413)        // 正文
    static let secondary = Color(hex: 0x5E5D59)  // 次要文字
    static let hairline = Color(hex: 0xDEDBD0)   // 细线
    static let bubble = Color(hex: 0xEFEDE8)     // 灰色气泡、选中底
    static let sidebar = Color(hex: 0xF3F1EA)
    static let clay = Color(hex: 0xD97757)       // 强调色（色块）
    static let clayText = Color(hex: 0xB4532F)   // 强调色（小字）
    static let lavender = Color(hex: 0xC9C5DC)   // 自己的 Agent 的来源色
    static let lavenderSoft = Color(hex: 0xE4E1F0)
    static let peach = Color(hex: 0xF8DDD0)
    static let onGradient = Color(hex: 0x4A4947) // 渐变底上的次要文字
    static let fitBackground = Color(hex: 0xDDEFD9)
    static let fitText = Color(hex: 0x2E5B2A)
}

enum Typeface {
    // NL 是不带连字的版本：学习内容里的 != 、-> 要按原样显示。
    static let monoFamily = "JetBrains Mono NL"
    static let serifFamily = "Newsreader"

    private(set) static var hasMono = false
    private(set) static var hasSerif = false

    /// 注册打包在 App 里的字体，并记下哪些家族可用。启动时调用一次。
    static func registerBundled() {
        for ext in ["ttf", "otf"] {
            for url in Bundle.main.urls(forResourcesWithExtension: ext, subdirectory: nil) ?? [] {
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }
        let families = Set((CTFontManagerCopyAvailableFontFamilyNames() as? [String]) ?? [])
        hasMono = families.contains(monoFamily)
        hasSerif = families.contains(serifFamily)
    }
}

extension Font {
    /// 英文学习内容用的等宽字体。
    static func mono(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        Typeface.hasMono
            ? .custom(Typeface.monoFamily, fixedSize: size).weight(weight)
            : .system(size: size, weight: weight, design: .monospaced)
    }

    /// 标题用的衬线字体。
    static func serif(_ size: CGFloat) -> Font {
        Typeface.hasSerif
            ? .custom(Typeface.serifFamily, fixedSize: size).weight(.medium)
            : .system(size: size, weight: .medium, design: .serif)
    }
}

enum Metrics {
    #if os(macOS)
    static let pillHeight: CGFloat = 32
    #else
    static let pillHeight: CGFloat = 44
    #endif
    static let cardRadius: CGFloat = 16
}

/// 白色卡片 + 1px 细线。
struct CardBackground: ViewModifier {
    var selected = false

    func body(content: Content) -> some View {
        content
            .background(Palette.card, in: RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                    .strokeBorder(selected ? Palette.ink : Palette.hairline, lineWidth: selected ? 2 : 1)
            }
    }
}

extension View {
    func card(selected: Bool = false) -> some View { modifier(CardBackground(selected: selected)) }
}

/// 药丸形按钮。主按钮黑底白字，其余白底细线。
struct PillButtonStyle: ButtonStyle {
    var primary = false
    var square = false
    /// 浮窗和卡片里用的小一号按钮。
    var compact = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let height = compact ? 30 : Metrics.pillHeight
        configuration.label
            .font(.system(size: 13, weight: primary ? .semibold : .regular))
            .foregroundStyle(primary ? Palette.ivory : Palette.ink)
            .padding(.horizontal, square ? 0 : (compact ? 12 : 16))
            .frame(width: square ? height : nil, height: height)
            .background(primary ? Palette.ink : Palette.card, in: Capsule())
            .overlay { Capsule().strokeBorder(primary ? Palette.ink : Palette.hairline, lineWidth: 1) }
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.35)
            .contentShape(Capsule())
    }
}

/// 等级徽标：适合用户等级的用浅绿底，其余用灰底，都写出文字。
struct LevelTag: View {
    let level: String
    let fits: Bool

    var body: some View {
        Text(fits ? "\(level) · 适合你" : level)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(fits ? Palette.fitText : Palette.ink)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(fits ? Palette.fitBackground : Palette.bubble, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .fixedSize()
    }
}

/// 把文字复制到剪贴板。
func copyToPasteboard(_ text: String) {
    #if os(macOS)
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
    #else
    UIPasteboard.general.string = text
    #endif
}

/// 「3 分钟前」「昨天」这样的相对时间。界面只有中文，所以固定用中文。
func relativeText(_ date: Date) -> String {
    if abs(date.timeIntervalSinceNow) < 60 { return "刚刚" }
    return date.formatted(.relative(presentation: .named).locale(Locale(identifier: "zh_CN")))
}
