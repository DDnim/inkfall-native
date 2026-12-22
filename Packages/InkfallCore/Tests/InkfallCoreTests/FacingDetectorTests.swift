import XCTest
@testable import InkfallCore

final class FacingDetectorTests: XCTestCase {
    private var d = FacingDetector()
    private var t = 0.0

    override func setUp() {
        d = FacingDetector()
        t = 0
    }

    /// Holds the head at `yaw` for some seconds, 25 readings a second.
    private func hold(_ yaw: Double, pitch: Double = 0, for seconds: Double, rate: Double = 0,
                      sinceKey: Double = .infinity, sinceInput: Double = .infinity) {
        for _ in 0..<Int((seconds * 25).rounded()) {
            t += 0.04
            d.update(HeadSample(time: t, yaw: yaw, pitch: pitch, turnRate: rate), sinceKey: sinceKey, sinceInput: sinceInput)
        }
    }

    private func calibratedAway() {
        hold(0, for: 0.2)
        d.calibrate()
        hold(90, for: 4)
        XCTAssertEqual(d.state, .away)
    }

    func testNeedsACentreFirst() {
        hold(0, for: 5)
        XCTAssertEqual(d.state, .uncalibrated)
        d.calibrate()
        hold(0, for: 1)
        XCTAssertEqual(d.state, .facing)
    }

    func testTypingGivesTheCentre() {
        hold(130, for: 1.5, sinceKey: 0.1, sinceInput: 0.1)
        XCTAssertTrue(d.isCalibrated)
        hold(130, for: 1)
        XCTAssertEqual(d.state, .facing)
    }

    func testTurningToTheMacStartsAfterTheDelay() {
        calibratedAway()
        hold(5, for: 0.4)
        XCTAssertFalse(d.isFacing)
        hold(5, for: 0.4)
        XCTAssertTrue(d.isFacing)
    }

    func testPassingByDoesNotStart() {
        calibratedAway()
        hold(5, for: 2, rate: 120)
        XCTAssertFalse(d.isFacing)
    }

    func testAShortGlanceAwayKeepsFacing() {
        calibratedAway()
        hold(0, for: 1)
        hold(80, for: 2.5)
        XCTAssertTrue(d.isFacing)
        hold(0, for: 1)
        XCTAssertEqual(d.state, .facing)
        hold(80, for: 2.5)
        XCTAssertTrue(d.isFacing, "the count starts again")
    }

    func testStayingAwayEnds() {
        calibratedAway()
        hold(0, for: 1)
        hold(-80, for: 3.2)
        XCTAssertEqual(d.state, .away)
    }

    func testLookingAtTheKeyboardIsFacing() {
        calibratedAway()
        hold(0, for: 1)
        hold(0, pitch: -40, for: 5)
        XCTAssertEqual(d.state, .facing)
    }

    func testAcross180() {
        hold(175, for: 0.2)
        d.calibrate()
        hold(-178, for: 1)
        XCTAssertEqual(d.state, .facing)
        XCTAssertEqual(d.offset!, 7, accuracy: 0.5)
    }

    func testSlowDriftIsFollowed() {
        calibratedAway()
        hold(0, for: 1)
        // 60 degrees in an hour.
        for i in 1...3600 { hold(Double(i) / 60, for: 1) }
        XCTAssertEqual(d.state, .facing)
        XCTAssertLessThan(abs(d.offset!), 5)
    }

    func testTakingTheAirPodsOutEnds() {
        calibratedAway()
        hold(0, for: 1)
        d.tick(now: t + 1)
        XCTAssertEqual(d.state, .facing)
        d.tick(now: t + 2)
        XCTAssertTrue(d.isFacing)
        d.tick(now: t + 3.5)
        XCTAssertEqual(d.state, .lost)
        XCTAssertFalse(d.isCalibrated)
    }

    func testAnglesKeepTheirGapExceptTheLowest() {
        var c = FacingDetector.Config()
        for (angle, leave) in [(5.0, 15.0), (10, 25), (20, 35), (45, 60)] {
            c.setAngle(angle)
            XCTAssertEqual(c.enterAngle, angle)
            XCTAssertEqual(c.leaveAngle, leave)
        }
    }

    /// 2026-12-22 真机：5° 那一档，头歪出去又回到 10° 左右，一秒后话只发了半句。
    func testComingBackDoesNotNeedTheExactCentre() {
        d.config.setAngle(5)
        d.config.leaveDelay = 1
        calibratedAway()
        hold(0, for: 1)
        hold(-17, for: 0.6)
        XCTAssertTrue(d.isFacing)
        hold(-10, for: 5)
        XCTAssertEqual(d.state, .facing)
        hold(-17, for: 1.2)
        XCTAssertEqual(d.state, .away)
    }

    func testTheLowestStepIsStricterBothWays() {
        d.config.setAngle(5)
        d.config.leaveDelay = 0.5
        calibratedAway()
        hold(8, for: 3)
        XCTAssertFalse(d.isFacing, "8° 在 10° 那一档算面向，在 5° 这一档不算")
        hold(3, for: 1)
        XCTAssertTrue(d.isFacing)
        hold(18, for: 0.8)
        XCTAssertFalse(d.isFacing)
    }
}
