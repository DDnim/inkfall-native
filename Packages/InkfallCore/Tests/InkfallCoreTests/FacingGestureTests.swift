import XCTest
@testable import InkfallCore

final class FacingGestureTests: XCTestCase {
    private var g = FacingGesture()
    private var t = 100.0
    private var lastInput = 0.0
    private var front: String? = "wtome"
    private var only = "wtome"
    private var actions: [FacingGesture.Action] = []

    override func setUp() {
        g = FacingGesture()
        t = 100
        lastInput = 0
        front = "wtome"
        only = "wtome"
        actions = []
    }

    private func run(_ seconds: Double, facing: Bool) {
        for _ in 0..<Int((seconds * 25).rounded()) {
            t += 0.04
            let a = g.update(now: t, facing: facing, frontApp: front, onlyApp: only, lastInput: lastInput)
            if a != .none { actions.append(a) }
        }
    }

    func testFacingBeginsAndLeavingFinishes() {
        run(5, facing: true)
        XCTAssertEqual(actions, [.begin])
        run(5, facing: false)
        XCTAssertEqual(actions, [.begin, .finish])
        run(5, facing: true)
        XCTAssertEqual(actions, [.begin, .finish, .begin])
    }

    func testTypingCancelsUntilTheNextTurn() {
        run(3, facing: true)
        lastInput = t
        run(10, facing: true)
        XCTAssertEqual(actions, [.begin, .cancel(.typed)])
        run(1, facing: false)
        run(3, facing: true)
        XCTAssertEqual(actions, [.begin, .cancel(.typed), .begin])
    }

    func testTurningBackToTypeDoesNotBegin() {
        lastInput = t - 0.5
        run(10, facing: true)
        XCTAssertEqual(actions, [])
    }

    func testSwitchingAppsCancels() {
        run(3, facing: true)
        front = "mail"
        run(3, facing: true)
        XCTAssertEqual(actions, [.begin, .cancel(.otherApp)])
    }

    func testOnlyTheChosenApp() {
        front = "mail"
        run(3, facing: true)
        XCTAssertEqual(actions, [])
        run(1, facing: false)
        only = ""
        run(3, facing: true)
        XCTAssertEqual(actions, [.begin])
    }

    func testALongTakeIsCutBeforeTheUploadLimit() {
        run(FacingGesture.maximumTake + 30, facing: true)
        XCTAssertEqual(actions, [.begin, .finish, .begin], "接着录，不用先转开")
        let bytes = FacingGesture.maximumTake * 48_000 * 2
        XCTAssertLessThan(bytes, 25_000_000)
    }

    func testAPauseSendsAndKeepsListening() {
        func step(quiet: TimeInterval?, pause: TimeInterval = 3) -> FacingGesture.Action {
            t += 0.04
            return g.update(now: t, facing: true, frontApp: front, onlyApp: only, lastInput: 0,
                            quietFor: quiet, pause: pause)
        }
        XCTAssertEqual(step(quiet: nil), .begin)
        XCTAssertEqual(step(quiet: nil), .none, "还没开口，等多久都不收")
        XCTAssertEqual(step(quiet: 0.1), .none)
        XCTAssertEqual(step(quiet: 2.9), .none)
        XCTAssertEqual(step(quiet: 3), .finish)
        XCTAssertEqual(step(quiet: nil), .begin, "不用转开就接着听")
        XCTAssertEqual(step(quiet: 60, pause: 0), .none, "关着就只看转开")
        XCTAssertEqual(g.update(now: t + 1, facing: false, frontApp: front, onlyApp: only, lastInput: 0), .finish)
    }

    func testAFailedStartWaitsForTheNextTurn() {
        run(1, facing: true)
        g.reset()
        run(3, facing: true)
        XCTAssertEqual(actions, [.begin])
        XCTAssertFalse(g.isTalking)
    }
}

final class AutoSendTests: XCTestCase {
    private func decide(enabled: Bool = true, inPlace: Bool = true, front: Bool = true, typed: Bool = false,
                        before: String? = "", after: String? = "你好", blind: Bool = false) -> AutoSend.Decision {
        AutoSend.decide(enabled: enabled, pastedInPlace: inPlace, stillFrontmost: front, typedSinceSpeaking: typed,
                        before: before, after: after, allowsUnreadable: blind)
    }

    func testSendsOnlyWhenTheTextIsThere() {
        XCTAssertEqual(decide(), .send)
        XCTAssertEqual(decide(before: "草稿", after: "草稿"), .textMissing)
        XCTAssertEqual(decide(before: "草稿", after: ""), .textMissing)
        XCTAssertEqual(decide(before: "草稿", after: "草稿你好"), .send)
    }

    func testDoubtMeansNoReturn() {
        XCTAssertEqual(decide(enabled: false), .off)
        XCTAssertEqual(decide(inPlace: false), .notInPlace)
        XCTAssertEqual(decide(front: false), .notInPlace)
        XCTAssertEqual(decide(typed: true), .typed)
    }

    func testTerminalsNeedTheSwitch() {
        XCTAssertEqual(decide(before: nil, after: nil), .unreadable)
        XCTAssertEqual(decide(before: nil, after: nil, blind: true), .send)
        XCTAssertEqual(decide(typed: true, before: nil, after: nil, blind: true), .typed)
    }
}

final class FacingSettingsTests: XCTestCase {
    func testOldSettingsKeepItOff() throws {
        let s = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"transcriptionMode":"groq"}"#.utf8))
        XCTAssertFalse(s.faceToTalkEnabled)
        XCTAssertEqual(s.faceLeaveSeconds, 3)
        XCTAssertEqual(s.facePauseSeconds, 3)
        XCTAssertEqual(s.transcriptionMode, .groq)
    }

    func testRoundTripAndLimits() throws {
        var s = AppSettings()
        s.faceToTalkEnabled = true
        s.faceLeaveSeconds = 0
        s.faceAngleDegrees = 400
        s.faceOnlyApp = ""
        s.sanitize()
        XCTAssertEqual(s.faceLeaveSeconds, 0.5)
        XCTAssertEqual(s.faceAngleDegrees, 45)
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s)), s)
    }
}
