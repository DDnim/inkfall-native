import CoreGraphics
import Foundation

/// 刘海岛（墨锭）的可见状态。每一种都有自己的**形状**，不只靠颜色分。
public enum OverlayState: String, Sendable, CaseIterable {
    /// 开着麦克风等用户开口（面向说话）。
    case waiting
    case recording
    case transcribing
    case processing
    case success
    /// 没录上、没粘回去：不是故障，但用户要知道。
    case cancelled
    /// 要用户去处理的事。
    case error
}

public struct CapsuleSize: Sendable, Equatable {
    public let width: Double
    public let height: Double
    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }
}

/// 刘海岛的几何。
///
/// **窗口尺寸永不变**：它是一块固定画布，可见的胶囊在里面变形。因为 overlay
/// 永久 click-through，多出来的透明区域挡不住任何东西 —— 「先长大窗口再展开、
/// 先收缩再缩小窗口」这套编排因此免费。
///
/// 平时只向两侧变宽，高度就是刘海的高度，不挡任何东西；
/// **有话要告诉人时**才往下展开一到三行。
public enum OverlayGeometry {

    /// 刘海两侧各一块：左边状态图形，右边计时或「转写」「整理」。
    /// 184 + 2×56 = 296。
    public static let notchWingWidth: Double = 56
    /// 刘海 MacBook 面板的摄像头区宽度。
    ///
    /// Tauri 版只能硬编码这个值（`NSScreen.auxiliaryTopLeftArea` 是 Swift-only
    /// API，Rust 读不到）。**原生版可以读真值** —— 见 `ScreenInfo.notchWidth`，
    /// 这里的常量只作为读不到时的回落。
    public static let estimatedNotchWidth: Double = 184

    /// 无刘海屏：一小条就够，有话说时才和有刘海的一样宽。
    public static let flatWidth: Double = 150
    public static let flatBandHeight: Double = 28

    /// 第一行话占的高度（含上下留白），之后每多一行加一行。
    public static let firstLineHeight: Double = 32
    public static let detailLineHeight: Double = 18

    /// 画布：永不改变。宽度留足余量 —— 真实刘海宽度是运行时读的，
    /// 胶囊可能比估算值宽。
    public static let canvasWidth: Double = 520
    public static let canvasContentHeight: Double = 136

    public static func canvasHeight(topInset: Double) -> Double {
        canvasContentHeight + topInset
    }

    /// 状态带的高度：有刘海就是刘海的高度。
    public static func bandHeight(topInset: Double) -> Double {
        topInset > 0 ? topInset : flatBandHeight
    }

    /// 收起时的大小。有刘海就和刘海一样大，所以看不出来；没有刘海就什么都没有。
    public static func closed(topInset: Double, notchWidth: Double) -> CapsuleSize {
        hasNotch(topInset, notchWidth) ? CapsuleSize(width: notchWidth, height: topInset)
                                       : CapsuleSize(width: flatWidth, height: 0)
    }

    /// 展开时的大小。
    ///
    /// - Parameters:
    ///   - topInset: 屏幕顶部安全区（刘海高度）；无刘海屏为 0。
    ///   - notchWidth: 硬件刘海宽度；无刘海屏为 0。
    ///   - line: 要说的那句话；没有就不往下展开。
    ///   - detail: 跟在下面的小字。
    public static func open(topInset: Double, notchWidth: Double,
                            line: String? = nil, detail: String? = nil) -> CapsuleSize {
        let band = bandHeight(topInset: topInset)
        let wide = (hasNotch(topInset, notchWidth) ? notchWidth : estimatedNotchWidth) + 2 * notchWingWidth
        guard line != nil else {
            return CapsuleSize(width: hasNotch(topInset, notchWidth) ? wide : flatWidth, height: band)
        }
        return CapsuleSize(width: wide, height: band + firstLineHeight
                           + Double(detailLines(detail, width: wide)) * detailLineHeight)
    }

    /// 小字要占几行（最多两行）。错误原因常常一行放不下，而它正是用户要看的那句。
    public static func detailLines(_ detail: String?, width: Double) -> Int {
        guard let detail, !detail.isEmpty else { return 0 }
        // 12pt 的汉字 12 宽，拉丁字母约 7。估宽一点：多留一行好过截掉半句。
        let units = detail.unicodeScalars.reduce(0.0) { $0 + ($1.value >= 0x2E80 ? 12 : 7) }
        return units > width - 2 * textMargin ? 2 : 1
    }

    /// 文字离胶囊边的距离。
    public static let textMargin: Double = 14

    private static func hasNotch(_ topInset: Double, _ notchWidth: Double) -> Bool {
        topInset > 0 && notchWidth > 0
    }
}
