import Foundation

/// 在设置里按一次新的键，录成一个快捷键。
///
/// 输入和 `HotkeyMatcher` 一样是原始的键事件，所以录得下来的组合，
/// 监听器一定认得出来。
public struct ShortcutRecorder: Sendable {

    public enum Slot: String, Sendable { case hold, toggle }

    public enum Step: Equatable, Sendable {
        /// 还在按。
        case waiting
        /// 单按了 Esc。
        case cancelled
        /// 录好了。`caution` 是要提醒、但不拦着的事。
        case done(Shortcut, caution: String?)
        /// 这个组合用不了，继续等下一次。
        case rejected(String)
    }

    private let slot: Slot
    private var held: Set<UInt16> = []
    /// 这一轮按下过的修饰键。全松开时还没碰普通键，录的就是它们。
    private var peak: Set<UInt16> = []

    public init(slot: Slot) { self.slot = slot }

    /// - Parameter characters: 不带修饰键时这个键打出来的字，用作键帽上的名字。
    public mutating func handle(type: UInt32, keycode: UInt16, flags: UInt64, characters: String = "") -> Step {
        let key = Shortcut.normalize(keycode)
        switch type {
        case HotkeyEventType.flagsChanged:
            guard let down = Self.isDown(key, flags: flags) else { return .waiting }
            if down {
                held.insert(key)
                peak.insert(key)
                return .waiting
            }
            held.remove(key)
            guard held.isEmpty, !peak.isEmpty else { return .waiting }
            defer { peak = [] }
            return check(Shortcut(keys: Self.modifiers(peak)))
        case HotkeyEventType.keyDown:
            guard !Keycode.modifiers.contains(key) else { return .waiting }
            if key == Keycode.escape, held.isEmpty { return .cancelled }
            // 之后松开修饰键不再算一次。
            peak = []
            return check(Shortcut(keys: Self.modifiers(held)
                                  + [ShortcutKey(keycode: key, label: Self.label(key, characters))]))
        default:
            return .waiting
        }
    }

    private func check(_ shortcut: Shortcut) -> Step {
        let modifiers = shortcut.keys.filter { Keycode.modifiers.contains($0.keycode) }
        let plain = shortcut.keys.first { !Keycode.modifiers.contains($0.keycode) }
        switch slot {
        case .hold:
            // 按住的键不会被吞掉，普通键按住就会往窗口里一直打字。
            guard plain == nil else { return .rejected(L("按住说话只能用修饰键，比如右 ⌥、Fn，或两个一起按")) }
            if modifiers.count == 1, ![Keycode.rightOption, Keycode.fn].contains(modifiers[0].keycode) {
                return .rejected(L("\(shortcut.compactLabel) 平时一直在用，单独按会误触。再加一个，或用右 ⌥、Fn"))
            }
            let fn = modifiers.contains { $0.keycode == Keycode.fn }
            return .done(shortcut, caution: fn ? L("系统设置 → 键盘里，把「按下 🌐 键时」改成「无操作」，不然会一起触发") : nil)
        case .toggle:
            guard let plain else { return .rejected(L("切换录音要带一个普通键，比如 Space")) }
            // 只加 ⇧ 等于打大写字母，和不加一样会吃掉正常输入。
            if modifiers.allSatisfy({ $0.keycode == 56 }), !Self.functionKeys.keys.contains(plain.keycode) {
                return .rejected(L("只用 \(shortcut.compactLabel) 会挡住打字，再加 ⌘、⌥ 或 ⌃"))
            }
            return .done(shortcut, caution: ShortcutsConfig.isSystemReserved(shortcut)
                         ? L("macOS 也在用这个组合，可能会先被它拿走") : nil)
        }
    }

    // MARK: - 键

    private static func isDown(_ key: UInt16, flags: UInt64) -> Bool? {
        switch key {
        case 55: return flags & HotkeyMask.command != 0
        case 56: return flags & HotkeyMask.shift != 0
        // 有的键盘不带左右的设备位：有共享位、又不是右边，就是左边。
        case 58: return flags & HotkeyMask.leftOptionDevice != 0
            || (flags & HotkeyMask.alternate != 0 && flags & HotkeyMask.rightOptionDevice == 0)
        case 59: return flags & HotkeyMask.control != 0
        case 61: return flags & HotkeyMask.rightOptionDevice != 0
        case 63: return flags & HotkeyMask.secondaryFn != 0
        default: return nil
        }
    }

    /// 按键帽上习惯的顺序排。名字沿用 shortcuts.json 里已有的写法。
    private static func modifiers(_ keys: Set<UInt16>) -> [ShortcutKey] {
        [(63, "Fn"), (59, "Control"), (58, "Option"), (61, "Right Option"), (56, "Shift"), (55, "Command")]
            .filter { keys.contains($0.0) }.map { ShortcutKey(keycode: $0.0, label: $0.1) }
    }

    private static let functionKeys: [UInt16: String] = [
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10",
        103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15", 106: "F16", 64: "F17", 79: "F18", 80: "F19", 90: "F20",
    ]
    private static let named: [UInt16: String] = [
        49: "Space", 36: "Return", 76: "Enter", 48: "Tab", 51: "Delete", 117: "Del", 53: "Esc",
        123: "←", 124: "→", 125: "↓", 126: "↑", 115: "Home", 119: "End", 116: "PgUp", 121: "PgDn",
    ]

    private static func label(_ key: UInt16, _ characters: String) -> String {
        if let name = named[key] ?? functionKeys[key] { return name }
        let text = characters.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters)).uppercased()
        return text.isEmpty ? L("键 \(key)") : text
    }
}
