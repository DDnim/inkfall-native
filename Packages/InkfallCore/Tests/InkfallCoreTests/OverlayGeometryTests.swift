import XCTest
@testable import InkfallCore

/// 刘海几何的性质测试。
///
/// 窗口从不改尺寸，所以一个装不下画布的胶囊会被**静默裁掉**，任何地方都不会报错
/// —— 这类问题只能靠断言性质来防。
final class OverlayGeometryTests: XCTestCase {

    /// 一台刘海 MacBook，和一块没有刘海的外接屏。
    private let screens: [(notch: Double, inset: Double)] = [
        (OverlayGeometry.estimatedNotchWidth, 32),
        (0, 0),
    ]
    private let long = "OpenAI 的 key 不对，或者已经被停用了。去设置的「转写」里换一个再试一次"

    func testEveryCapsuleFitsInsideTheCanvas() {
        for screen in screens {
            for (line, detail) in [(nil, nil), ("没听清", nil), ("已复制到剪贴板", "Xcode 已退出"), ("没转成文字", long)] as [(String?, String?)] {
                let c = OverlayGeometry.open(topInset: screen.inset, notchWidth: screen.notch, line: line, detail: detail)
                XCTAssertLessThanOrEqual(c.width, OverlayGeometry.canvasWidth)
                XCTAssertLessThanOrEqual(c.height, OverlayGeometry.canvasHeight(topInset: screen.inset))
                XCTAssertGreaterThan(c.height, 0)
            }
        }
    }

    /// 没有话要说的时候，绝不往刘海下面伸 —— 它常驻屏幕顶部，占一点就挡一点。
    func testWithoutWordsItOnlyGrowsSideways() {
        let c = OverlayGeometry.open(topInset: 32, notchWidth: 184)
        XCTAssertEqual(c.height, 32)
        XCTAssertEqual(c.width, 296)
    }

    /// 收起时和硬件刘海一样大，看不出来。
    func testClosedIsExactlyTheNotch() {
        XCTAssertEqual(OverlayGeometry.closed(topInset: 37, notchWidth: 179), CapsuleSize(width: 179, height: 37))
        XCTAssertEqual(OverlayGeometry.closed(topInset: 0, notchWidth: 0).height, 0)
    }

    func testWordsOpenItDownwardLineByLine() {
        let one = OverlayGeometry.open(topInset: 32, notchWidth: 184, line: "没听清")
        let two = OverlayGeometry.open(topInset: 32, notchWidth: 184, line: "已复制到剪贴板", detail: "Xcode 已退出")
        let three = OverlayGeometry.open(topInset: 32, notchWidth: 184, line: "没转成文字", detail: long)
        XCTAssertEqual([one.height, two.height, three.height], [64, 82, 100])
        XCTAssertEqual(one.width, 296, "说话时不改宽度")
    }

    func testFlatScreensGetASmallStrip() {
        XCTAssertEqual(OverlayGeometry.open(topInset: 0, notchWidth: 0), CapsuleSize(width: 150, height: 28))
        XCTAssertEqual(OverlayGeometry.open(topInset: 0, notchWidth: 0, line: "没听清").width, 296)
    }
}
