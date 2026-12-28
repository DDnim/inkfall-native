import AppKit
import AVFoundation
import ApplicationServices
import CoreGraphics
import InkfallCore

/// 两个 TCC 权限的检测、请求与设置面板跳转。
///
/// ⚠️ 两条与签名相关的硬约束（见 inkfall-docs/spec/10 A17）：
/// 1. 必须带 entitlement `com.apple.security.device.audio-input`，否则签名版的
///    麦克风访问会被**直接拒绝且不弹 TCC 提示** —— 看起来像录音器坏了。
/// 2. 签名身份必须稳定。ad-hoc 签名每次构建 CDHash 都变，辅助功能授权会随之失效。
public enum Permission: String, CaseIterable, Sendable {
    case accessibility
    case microphone

    public var title: String {
        switch self {
        case .accessibility: return L("辅助功能")
        case .microphone: return L("麦克风")
        }
    }

    /// 用来做什么；没给之前会怎样。
    public var why: String {
        switch self {
        case .accessibility: return L("用来听到快捷键，并把文字粘回去。没给之前，按键没有反应，文字只能放进剪贴板。")
        case .microphone: return L("录你说的话。用本机转写时，声音不离开这台 Mac。")
        }
    }

    /// 两项都是必需的：没有热键就没有入口，没有麦克风就没有声音。
    public var isRequired: Bool { true }

    var settingsURL: URL {
        let anchor: String
        switch self {
        case .accessibility: anchor = "Privacy_Accessibility"
        case .microphone: anchor = "Privacy_Microphone"
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!
    }
}

@MainActor
@Observable
public final class PermissionCoordinator {

    public private(set) var granted: [Permission: Bool] = [:]

    private var pollTimer: Timer?
    /// 引导和设置窗都可能在看，都不看了才停。
    private var watchers = 0

    /// 取证用：假装这几项没给，看缺权限时的样子。
    var pretendMissing: Set<Permission> = [] { didSet { refresh() } }

    public init() {
        refresh()
    }

    public func isGranted(_ p: Permission) -> Bool { granted[p] ?? false }

    /// 必需的两项都拿到了吗 —— 引导的「下一步」以此为门禁。
    public var requiredSatisfied: Bool {
        Permission.allCases.filter(\.isRequired).allSatisfy(isGranted)
    }

    public func refresh() {
        var now: [Permission: Bool] = [
            .accessibility: AXIsProcessTrusted(),
            .microphone: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
        ]
        for p in pretendMissing { now[p] = false }
        if now != granted { granted = now }
    }

    /// 请求授权。辅助功能只能「提示 + 打开设置面板」，
    /// 麦克风可以走系统弹窗。
    public func request(_ p: Permission) {
        switch p {
        case .accessibility:
            // 带 prompt 的检查会让系统弹出「打开系统设置」的提示，
            // 同时把本 App 登记进辅助功能列表里。
            // 用字符串字面量而不是 kAXTrustedCheckOptionPrompt：那是个 C 全局 var，
            // Swift 6 的严格并发不让跨隔离域引用。键名本身是稳定的公开常量。
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
            openSettings(p)
        case .microphone:
            // 系统只问一次。拒绝过以后再请求是空操作，只能带用户去系统设置。
            guard canAskForMicrophone else { return openSettings(p) }
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
        }
    }

    /// 麦克风还没问过，点一下系统就会弹窗。
    public var canAskForMicrophone: Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined
    }

    public func openSettings(_ p: Permission) {
        NSWorkspace.shared.open(p.settingsURL)
    }

    /// 用户是去系统设置里授权的，回来时没有任何通知 —— 只能轮询。
    /// 与现有实现同频：每 2 秒一次。
    public func startPolling() {
        watchers += 1
        refresh()
        guard pollTimer == nil else { return }
        pollTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    public func stopPolling() {
        watchers = max(0, watchers - 1)
        guard watchers == 0 else { return }
        pollTimer?.invalidate()
        pollTimer = nil
    }
}
