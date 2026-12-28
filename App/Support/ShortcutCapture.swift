import AppKit
import InkfallCore
import Observation

/// 「改键」：听用户按一次新的键，校验、存盘、马上生效。
///
/// 用窗口自己的本地监听，不经过全局 tap —— 这样没给辅助功能权限时也能改。
/// 判断全在 `ShortcutRecorder`（有单测）。
@MainActor
@Observable
final class ShortcutCapture {

    private(set) var slot: ShortcutRecorder.Slot?
    /// 录不了的原因，或录好之后要提醒的事。`owner` 是它该写在哪张卡上。
    private(set) var message: (owner: ShortcutRecorder.Slot, text: String)?

    /// 暂停 / 恢复全局快捷键；新的键换上去。由 App 接。
    @ObservationIgnored var suspend: (Bool) -> Void = { _ in }
    @ObservationIgnored var apply: (ShortcutsConfig) -> Void = { _ in }

    @ObservationIgnored private let store: SettingsStore
    @ObservationIgnored private var recorder = ShortcutRecorder(slot: .hold)
    @ObservationIgnored private var monitor: Any?

    init(store: SettingsStore) { self.store = store }

    func start(_ slot: ShortcutRecorder.Slot) {
        stop()
        message = nil
        self.slot = slot
        recorder = ShortcutRecorder(slot: slot)
        suspend(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            // 本地监听的回调就在主线程上。
            MainActor.assumeIsolated { self?.receive(event) }
            return nil
        }
    }

    func stop() {
        guard slot != nil else { return }
        slot = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        suspend(false)
    }

    private func receive(_ event: NSEvent) {
        guard let slot, !(event.type == .keyDown && event.isARepeat) else { return }
        // flagsChanged 上取字符会直接抛异常。
        let text = event.type == .keyDown ? event.characters(byApplyingModifiers: []) ?? "" : ""
        switch recorder.handle(type: UInt32(event.type.rawValue), keycode: event.keyCode,
                               flags: UInt64(event.modifierFlags.rawValue), characters: text) {
        case .waiting: break
        case .cancelled: stop()
        case .rejected(let why): message = (slot, why)
        case .done(let shortcut, let caution): finish(slot, shortcut, caution)
        }
    }

    private func finish(_ slot: ShortcutRecorder.Slot, _ shortcut: Shortcut, _ caution: String?) {
        var config = store.shortcuts
        guard config.conflictingSlot(shortcut, skip: slot == .hold ? "overlayHold" : "toggleRecording") == nil else {
            message = (slot, L("\(shortcut.compactLabel) 已经给另一个用了"))
            return
        }
        switch slot {
        case .hold: config.overlayHold = shortcut
        case .toggle: config.toggleRecording = shortcut
        }
        store.shortcuts = config
        store.saveShortcuts()
        apply(config)
        Log.write("hotkey: \(slot.rawValue) 改成 \(shortcut.displayLabel)")
        message = caution.map { (slot, $0) }
        stop()
    }
}
