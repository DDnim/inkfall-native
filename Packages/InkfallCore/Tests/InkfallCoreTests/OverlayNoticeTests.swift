import XCTest
@testable import InkfallCore

final class OverlayNoticeTests: XCTestCase {

    /// 粘好了就一个勾，不报一遍用户已经看见的事。
    func testSuccessSaysNothing() {
        XCTAssertEqual(OverlayNotice.pasted(.inserted, appName: "Xcode"), .init(.success))
        XCTAssertEqual(OverlayNotice.pasted(.insertedRefocus, appName: "Xcode", sending: .off), .init(.success))
        XCTAssertEqual(OverlayNotice.pasted(.inserted, appName: "WTome", sending: .send), .init(.success, sent: true))
    }

    /// 每条降级都要说清楚**去哪儿找那段文字**。
    func testEveryFallbackTellsWhereTheTextWent() {
        for outcome: PasteOutcome in [.noTarget, .targetClosed, .accessibilityDenied, .failedCopied, .disabled] {
            XCTAssertEqual(OverlayNotice.pasted(outcome, appName: "Xcode").line, "已复制到剪贴板", outcome.rawValue)
        }
        XCTAssertEqual(OverlayNotice.pasted(.targetClosed, appName: "Xcode").detail, "Xcode 已退出")
        XCTAssertEqual(OverlayNotice.pasted(.targetClosed, appName: nil).detail, "那个窗口已经关了")
        XCTAssertEqual(OverlayNotice.pasted(.accessibilityDenied, appName: "Xcode").state, .error)
        XCTAssertEqual(OverlayNotice.pasted(.disabled, appName: nil).state, .success, "自己选的，不是失败")
        XCTAssertEqual(OverlayNotice.pasted(.nothingToPaste, appName: nil).line, "没听清")
    }

    /// 该发没发，一定要说，还要说为什么。
    func testNotSendingIsExplained() {
        for decision: AutoSend.Decision in [.typed, .unreadable, .textMissing, .notInPlace] {
            let notice = OverlayNotice.pasted(.inserted, appName: "终端", sending: decision)
            XCTAssertEqual(notice.line, "已粘回 终端，没有发送")
            XCTAssertNotNil(notice.detail)
            XCTAssertFalse(notice.sent)
        }
        // 根本没粘进去时，说的是剪贴板，不是回车。
        XCTAssertEqual(OverlayNotice.pasted(.targetClosed, appName: "终端", sending: .notInPlace).line, "已复制到剪贴板")
    }

    /// 转写、整理那一步的话不能被粘贴结果盖掉，也不能反过来盖掉粘贴结果。
    func testRemarksRideAlong() {
        let ok = OverlayNotice.pasted(.inserted, appName: "WTome", sending: .send, remark: "还没配 Groq 的 key")
        XCTAssertEqual(ok, .init(.error, "已粘回 WTome", detail: "还没配 Groq 的 key", sent: true))
        XCTAssertEqual(OverlayNotice.pasted(.inserted, appName: nil, remark: "x").line, "已粘贴")
        XCTAssertEqual(OverlayNotice.pasted(.targetClosed, appName: "Xcode", remark: "换了本机").detail, "Xcode 已退出；换了本机")
    }

    func testMoreWordsStayLonger() {
        let s = [OverlayNotice(.success), .init(.success, "a"), .init(.success, "a", detail: "b"), .init(.error, "a")].map(\.seconds)
        XCTAssertEqual(s, s.sorted())
    }

    func testClock() {
        XCTAssertEqual([0, 7, 65, 760, -1].map(OverlayNotice.clock), ["0:00", "0:07", "1:05", "12:40", "0:00"])
    }
}
