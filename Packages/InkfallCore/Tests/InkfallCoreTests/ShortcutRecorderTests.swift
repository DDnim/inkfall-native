import XCTest
@testable import InkfallCore

final class ShortcutRecorderTests: XCTestCase {

    private let rightOption = HotkeyMask.alternate | HotkeyMask.rightOptionDevice
    private let leftOption = HotkeyMask.alternate | HotkeyMask.leftOptionDevice

    private func flags(_ r: inout ShortcutRecorder, _ key: UInt16, _ flags: UInt64) -> ShortcutRecorder.Step {
        r.handle(type: HotkeyEventType.flagsChanged, keycode: key, flags: flags)
    }
    private func down(_ r: inout ShortcutRecorder, _ key: UInt16, _ flags: UInt64 = 0, _ text: String = "") -> ShortcutRecorder.Step {
        r.handle(type: HotkeyEventType.keyDown, keycode: key, flags: flags, characters: text)
    }

    func testHoldRecordsAModifierOnRelease() {
        var r = ShortcutRecorder(slot: .hold)
        XCTAssertEqual(flags(&r, 61, rightOption), .waiting)
        XCTAssertEqual(flags(&r, 61, 0), .done(Shortcut([(61, "Right Option")]), caution: nil))
    }

    func testHoldTakesTwoModifiersTogether() {
        var r = ShortcutRecorder(slot: .hold)
        _ = flags(&r, 59, HotkeyMask.control)
        _ = flags(&r, 58, HotkeyMask.control | leftOption)
        XCTAssertEqual(flags(&r, 59, leftOption), .waiting, "还有一个没松开")
        XCTAssertEqual(flags(&r, 58, 0), .done(Shortcut([(59, "Control"), (58, "Option")]), caution: nil))
    }

    /// 单按 ⌘ 会让每一次 ⌘C 都开始录音；普通键按住会一直往窗口里打字。
    func testHoldRefusesKeysThatAreAlwaysInUse() {
        for (key, mask) in [(55, HotkeyMask.command), (56, HotkeyMask.shift), (59, HotkeyMask.control), (58, leftOption)] as [(UInt16, UInt64)] {
            var r = ShortcutRecorder(slot: .hold)
            _ = flags(&r, key, mask)
            guard case .rejected = flags(&r, key, 0) else { return XCTFail("\(key) 不该能单独用") }
        }
        var r = ShortcutRecorder(slot: .hold)
        guard case .rejected = down(&r, 49) else { return XCTFail("Space 不该能按住说话") }
    }

    func testFnIsAllowedWithACaution() {
        var r = ShortcutRecorder(slot: .hold)
        _ = flags(&r, 63, HotkeyMask.secondaryFn)
        guard case .done(let s, let caution) = flags(&r, 63, 0) else { return XCTFail() }
        XCTAssertEqual(s.caps, ["Fn"])
        XCTAssertNotNil(caution)
    }

    func testToggleRecordsOnTheKeyDown() {
        var r = ShortcutRecorder(slot: .toggle)
        _ = flags(&r, 61, rightOption)
        XCTAssertEqual(down(&r, 49, rightOption, " "), .done(ShortcutsConfig().toggleRecording, caution: nil))
        XCTAssertEqual(flags(&r, 61, 0), .waiting, "松开 ⌥ 不能再录一次")
    }

    func testToggleNeedsSomethingThatDoesNotBlockTyping() {
        var r = ShortcutRecorder(slot: .toggle)
        guard case .rejected = down(&r, 0, 0, "a") else { return XCTFail("裸的 A") }
        _ = flags(&r, 56, HotkeyMask.shift)
        guard case .rejected = down(&r, 0, HotkeyMask.shift, "A") else { return XCTFail("⇧A") }
        _ = flags(&r, 56, 0)
        XCTAssertEqual(down(&r, 96), .done(Shortcut([(96, "F5")]), caution: nil), "功能键可以单用")
        _ = flags(&r, 55, HotkeyMask.command)
        guard case .rejected = flags(&r, 55, 0) else { return XCTFail("只有修饰键") }
    }

    func testSystemCombinationsOnlyWarn() {
        var r = ShortcutRecorder(slot: .toggle)
        _ = flags(&r, 55, HotkeyMask.command)
        guard case .done(_, let caution?) = down(&r, 49, HotkeyMask.command) else { return XCTFail() }
        XCTAssertTrue(caution.contains("macOS"))
    }

    func testEscapeAloneCancels() {
        var r = ShortcutRecorder(slot: .toggle)
        XCTAssertEqual(down(&r, 53), .cancelled)
        _ = flags(&r, 58, leftOption)
        guard case .done(let s, _) = down(&r, 53, leftOption) else { return XCTFail() }
        XCTAssertEqual(s.compactLabel, "⌥ Esc")
    }

    /// 录下来的，监听器必须真的认得。
    func testWhatIsRecordedAlsoMatches() {
        var r = ShortcutRecorder(slot: .toggle)
        _ = flags(&r, 58, leftOption)
        guard case .done(let s, _) = down(&r, 2, leftOption, "d") else { return XCTFail() }
        XCTAssertEqual(s.caps, ["⌥", "D"])
        var m = HotkeyMatcher(shortcuts: ShortcutsConfig(toggleRecording: s))
        _ = m.handle(type: HotkeyEventType.flagsChanged, keycode: 58, flags: leftOption, now: 0)
        let hit = m.handle(type: HotkeyEventType.keyDown, keycode: 2, flags: leftOption, now: 0.1)
        XCTAssertEqual(hit.events, [.toggleRecordingPressed])
        XCTAssertTrue(hit.suppress)
    }

    /// 写进 shortcuts.json 再读回来还是它。
    func testRoundTripsThroughTheFile() throws {
        let config = ShortcutsConfig(overlayHold: Shortcut([(63, "Fn")]), toggleRecording: Shortcut([(55, "Command"), (2, "D")]))
        XCTAssertEqual(try JSONDecoder().decode(ShortcutsConfig.self, from: JSONEncoder().encode(config)), config)
    }

    func testDefaultLabels() {
        XCTAssertEqual(ShortcutsConfig().overlayHold.compactLabel, "右 ⌥")
        XCTAssertEqual(ShortcutsConfig().toggleRecording.compactLabel, "右 ⌥ Space")
    }
}
