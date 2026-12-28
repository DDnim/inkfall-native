import Foundation

/// 一段话处理完之后，刘海上说什么。
///
/// 一切正常就只给一个勾 —— 文字已经在用户眼前了，不必再报一遍。
/// 出了岔子才写字，而且先说**文字在哪儿**，再说为什么。
public struct OverlayNotice: Sendable, Equatable {
    public var state: OverlayState
    public var line: String?
    public var detail: String?
    /// 替用户按过回车了。
    public var sent = false

    public init(_ state: OverlayState, _ line: String? = nil, detail: String? = nil, sent: Bool = false) {
        self.state = state
        self.line = line
        self.detail = detail
        self.sent = sent
    }

    /// 停多久。字越多停得越久；要用户去处理的事最久。
    public var seconds: Double {
        guard line != nil else { return 1.2 }
        if state == .error { return 3.6 }
        return detail == nil ? 2.0 : 3.0
    }

    /// - Parameters:
    ///   - sending: 面向说话的一段才有：回车按了没有。
    ///   - remark: 转写或整理那一步要说的话（换了本机、没配 key …）。单独闪一下会被
    ///     紧接着的粘贴结果盖掉，所以攒到这里一起说。
    public static func pasted(_ outcome: PasteOutcome, appName: String?,
                              sending: AutoSend.Decision? = nil, remark: String? = nil) -> OverlayNotice {
        var notice = place(outcome, appName: appName, sending: sending)
        guard let remark, outcome != .nothingToPaste else { return notice }
        notice.state = .error
        notice.line = notice.line ?? landed(appName)
        notice.detail = [notice.detail, remark].compactMap { $0 }.joined(separator: L("；"))
        return notice
    }

    private static func landed(_ appName: String?) -> String { appName.map { L("已粘回 \($0)") } ?? L("已粘贴") }

    private static func place(_ outcome: PasteOutcome, appName: String?,
                              sending: AutoSend.Decision?) -> OverlayNotice {
        let copied = L("已复制到剪贴板")
        switch outcome {
        case .inserted, .insertedRefocus:
            guard let sending, let why = AutoSend.whyNot(sending) else {
                return OverlayNotice(.success, sent: sending == .send)
            }
            return OverlayNotice(.success, L("\(landed(appName))，没有发送"), detail: why)
        // 用户自己选的「只放进剪贴板」，是正常结果。
        case .disabled: return OverlayNotice(.success, copied)
        case .noTarget: return OverlayNotice(.cancelled, copied)
        case .targetClosed: return OverlayNotice(.cancelled, copied, detail: appName.map { L("\($0) 已退出") } ?? L("那个窗口已经关了"))
        case .accessibilityDenied: return OverlayNotice(.error, copied, detail: L("没有辅助功能权限，粘不回去"))
        case .failedCopied: return OverlayNotice(.cancelled, copied, detail: appName.map { L("没能粘回 \($0)") } ?? L("没能粘回去"))
        case .nothingToPaste: return OverlayNotice(.cancelled, L("没听清"))
        }
    }

    /// 刘海右边的字。那一格只有 56 宽，译文要比设置里的同一个词短，所以单独成键。
    public static var transcribing: String { L("转写", context: "刘海") }
    public static var processing: String { L("整理", context: "刘海") }

    /// 刘海右边的计时。
    public static func clock(_ seconds: Int) -> String {
        let s = max(0, seconds)
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}
