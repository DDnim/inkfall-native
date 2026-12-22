import Foundation

/// 「面向说话」这个手势：转向 Mac 开始等，听到说话才起录，停顿或转开收尾。
///
/// 与两个热键手势不同，它不是用户**刻意**按下的 —— 人面向 Mac 多半是来看、来打字的。
/// 所以打了字、换了 App 就作废，而且一次转头只起录一次。
public struct FacingGesture: Sendable, Equatable {

    public enum CancelReason: String, Sendable, Equatable {
        /// 录音期间打字或点了鼠标。
        case typed
        /// 录音期间前台换了 App。
        case otherApp
        /// 一直没开口就转开了。
        case silent
    }

    public enum Action: Sendable, Equatable {
        case none
        /// 开麦克风等着，还不算录音。
        case listen
        /// 听到说话了，从这里开始录。
        case begin
        case finish
        case cancel(CancelReason)
    }

    /// 刚打过字就转过来的，是来接着打字的。
    public static let typingGrace: TimeInterval = 2.5
    /// 一段最长多久。48 kHz 单声道 16 bit 的 WAV 四分钟约 23 MB，
    /// 再长就超过 Groq / OpenAI 单个文件 25 MB 的上限。
    public static let maximumTake: TimeInterval = 240

    private var listeningSince: TimeInterval?
    private var talkingSince: TimeInterval?
    private var app: String?
    /// 这一次转头已经用掉了，要先转开才有下一次。
    private var spent = false

    public init() {}

    public var isTalking: Bool { talkingSince != nil }

    /// - Parameters:
    ///   - frontApp: 前台 App 的 bundle id。
    ///   - onlyApp: 只在这个 App 里用；空串 = 任何 App。
    ///   - lastInput: 上一次真实按键或点击的时刻（与 `now` 同一个时钟）。
    ///   - heard: 开麦克风以来有没有听到人说话。
    ///   - quietFor: 出过声之后安静了几秒；这一段还没出过声就是 nil。
    ///   - pause: 停顿这么久就先收一段；0 = 只在转开时收。
    public mutating func update(now: TimeInterval, facing: Bool, frontApp: String?,
                                onlyApp: String, lastInput: TimeInterval, heard: Bool,
                                quietFor: TimeInterval? = nil, pause: TimeInterval = 0) -> Action {
        if !facing { spent = false }

        if let listeningSince {
            if lastInput > listeningSince { return end(.cancel(.typed)) }
            if frontApp != app { return end(.cancel(.otherApp)) }
            guard let talkingSince else {
                if !facing { return end(.cancel(.silent)) }
                guard heard else { return .none }
                talkingSince = now
                return .begin
            }
            if !facing { return end(.finish) }
            let paused = pause > 0 && (quietFor ?? 0) >= pause
            if paused || now - talkingSince >= Self.maximumTake {
                // 还面向着：收掉这一段，下一次 update 立刻接着录。
                // 不接的话，停顿之后的下一句就录不到。
                let action = end(.finish)
                spent = false
                return action
            }
            return .none
        }

        guard facing, !spent else { return .none }
        spent = true
        guard now - lastInput >= Self.typingGrace else { return .none }
        guard onlyApp.isEmpty || onlyApp == frontApp else { return .none }
        listeningSince = now
        app = frontApp
        return .listen
    }

    /// 起录没成，或者整个功能被关掉了。
    public mutating func reset() {
        listeningSince = nil
        talkingSince = nil
        app = nil
        spent = true
    }

    private mutating func end(_ action: Action) -> Action {
        listeningSince = nil
        talkingSince = nil
        app = nil
        // 还面向着就结束的（打字、换 App），要先转开。
        spent = true
        return action
    }
}

/// 粘完之后要不要替用户按回车。
///
/// ⚠️ 回车是整条管线里唯一收不回来的一步：按错了就是把消息发出去，
/// 或者在终端里替用户点了「同意」。所以**拿不准就不按**，文字留在输入框里。
public enum AutoSend {

    public enum Decision: String, Sendable, Equatable {
        case send
        /// 自动发送关着。
        case off
        /// 没粘进起录时的那个 App，或者它已经不在前台。
        case notInPlace
        /// 说完之后用户又动手了。
        case typed
        /// 读不到输入框内容（例如终端），没法确认文字到了没有。
        case unreadable
        /// 读得到，但文字没进去。
        case textMissing
    }

    public static func decide(enabled: Bool, pastedInPlace: Bool, stillFrontmost: Bool,
                              typedSinceSpeaking: Bool, before: String?, after: String?,
                              allowsUnreadable: Bool) -> Decision {
        guard enabled else { return .off }
        guard pastedInPlace, stillFrontmost else { return .notInPlace }
        guard !typedSinceSpeaking else { return .typed }
        guard let before, let after else { return allowsUnreadable ? .send : .unreadable }
        return after != before && !after.isEmpty ? .send : .textMissing
    }

    /// 没发出去时跟在「已粘回 X」后面的那半句。
    public static func notice(_ decision: Decision) -> String? {
        switch decision {
        case .send: return "已发送"
        case .off, .notInPlace: return nil
        case .typed: return "你在操作，没有发送"
        case .unreadable: return "读不到输入框，没有发送"
        case .textMissing: return "没确认到文字，没有发送"
        }
    }
}
