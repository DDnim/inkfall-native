import SwiftUI
import InkfallCore

/// 「靛墨」：颜色取自 app 图标的靛色，跟随系统明暗。颜色只在这里改。
/// 设计稿：`产品/designs/Inkfall 界面重新设计/shared.css`，名字一一对应。
enum Ink {
    // 面
    static let bg = Color(hex: 0xFFFFFF, dark: 0x1A1A1F)
    static let side = Color(hex: 0xF2F1F7, dark: 0x131317)
    static let card = Color(hex: 0xF7F6FB, dark: 0x232329)
    static let field = Color(hex: 0xFFFFFF, dark: 0x2E2E37)
    static let line = Color(hex: 0x231C55, dark: 0xFFFFFF, alpha: 0.14, darkAlpha: 0.10)

    // 字：正文、说明、占位
    static let text = Color(hex: 0x1C1B26, dark: 0xEDECF2)
    static let text2 = Color(hex: 0x4F4D63, dark: 0xB6B4C2)
    static let text3 = Color(hex: 0x6A687D, dark: 0x9391A1)

    // 靛：`accent` 用在字和图形上，`accentFill` 是底色（上面放白字），`accentSoft` 是选中的底
    static let accent = Color(hex: 0x5449B5, dark: 0xA39CF4)
    static let accentFill = Color(hex: 0x5449B5, dark: 0x6459D1)
    static let accentSoft = Color(hex: 0x5449B5, dark: 0x8C82F0, alpha: 0.10, darkAlpha: 0.16)

    static let ok = Color(hex: 0x1C765C, dark: 0x5DBB9B)
    /// 需要注意、要用户动手的事。
    static let warn = Color(hex: 0x8A5A05, dark: 0xE5AC50)
    static let warnSoft = Color(hex: 0xB4770E, dark: 0xE5AC50, alpha: 0.12, darkAlpha: 0.13)
    /// 关着的开关、还没走到的一步。
    static let off = Color(hex: 0xC3C1D0, dark: 0x4A4A55)
}

/// 刘海上的颜色。它永远浮在别人的窗口上、贴着硬件刘海，所以**固定，不随系统明暗翻转**，
/// 底必须是纯黑：任何偏色的近黑都会在刘海边缘露出接缝。
enum NotchInk {
    static let text = Color(hex: 0xF5F2EA, dark: 0xF5F2EA)
    static let text2 = Color(hex: 0xC9C5BB, dark: 0xC9C5BB)

    static func tint(_ state: OverlayState) -> Color {
        let hex: UInt32 = switch state {
        case .waiting: 0xC9C5BB
        case .recording: 0xFF6B57
        case .transcribing: 0x6FCBBB
        case .processing: 0xA9A2FF
        case .success: 0x7CCB7A
        case .cancelled: 0xA5A199
        case .error: 0xF0B04A
        }
        return Color(hex: hex, dark: hex)
    }
}

extension Color {
    /// 明暗两套值。SwiftUI 的 `Color` 没有直接的动态构造，
    /// 借 `NSColor` 的 appearance-aware 初始化。
    init(hex light: UInt32, dark: UInt32, alpha: CGFloat = 1, darkAlpha: CGFloat? = nil) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let rgb = isDark ? dark : light
            return NSColor(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255,
                           green: CGFloat((rgb >> 8) & 0xFF) / 255,
                           blue: CGFloat(rgb & 0xFF) / 255,
                           alpha: isDark ? darkAlpha ?? alpha : alpha)
        })
    }
}

/// 墨滴：图标、侧栏当前步骤、引导进度、刘海状态都是它。画在 24×31 的格子里。
struct InkDrop: Shape {
    func path(in rect: CGRect) -> Path {
        let k = min(rect.width / 24, rect.height / 31)
        let ox = rect.midX - 12 * k, oy = rect.midY - 15.5 * k
        func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: ox + x * k, y: oy + y * k) }
        var path = Path()
        path.move(to: p(12, 1))
        path.addCurve(to: p(2.5, 20.5), control1: p(9, 7), control2: p(2.5, 14))
        path.addCurve(to: p(12, 30), control1: p(2.5, 25.75), control2: p(6.75, 30))
        path.addCurve(to: p(21.5, 20.5), control1: p(17.25, 30), control2: p(21.5, 25.75))
        path.addCurve(to: p(12, 1), control1: p(21.5, 14), control2: p(15, 7))
        path.closeSubpath()
        return path
    }
}
