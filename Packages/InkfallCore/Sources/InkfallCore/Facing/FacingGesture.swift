import Foundation

/// 「面向说话」这个手势：转向 Mac 开始等，听到说话才起录，停顿或转开收尾。
///
/// 与两个热键手势不同，它不是用户**刻意**按下的 —— 人面向 Mac 多半是来看、来打字的。
/// 所以说话时碰了键盘鼠标、换了 App，这一段就不替他发送；但**说过的话不丢**，照样转成文字。
public struct FacingGesture: Sendable, Equatable {

    public enum CancelReason: String, Sendable, Equatable {
        /// 还没开口，前台就换了 App。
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
        /// 收掉这一段。`touched` = 说话时用户动过手，不要自动发送。
        case finish(touched: Bool)
        /// 还没开口就不等了，没有东西可丢。
        case cancel(CancelReason)
    }

    /// 一段最长多久。48 kHz 单声道 16 bit 的 WAV 四分钟约 23 MB，
    /// 再长就超过 Groq / OpenAI 单个文件 25 MB 的上限。
    public static let maximumTake: TimeInterval = 240

    private var listening = false
    private var talkingSince: TimeInterval?
    private var touched = false
    private var app: String?
    /// 起录失败、锁屏、麦克风让给了热键：要先转开才有下一次。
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

        if let talkingSince {
            // 每次都记下来：之后我们自己粘贴的按键会盖掉「上一次真实按键」。
            if lastInput > talkingSince { touched = true }
            // 换 App 总归是动了手，哪怕按键没看到。
            if frontApp != app { return end(.finish(touched: true)) }
            let paused = pause > 0 && (quietFor ?? 0) >= pause
            if !facing || paused || now - talkingSince >= Self.maximumTake {
                // 还面向着的话，下一次 update 立刻接着等，停顿之后的下一句才录得到。
                return end(.finish(touched: touched))
            }
            return .none
        }

        if listening {
            if frontApp != app { return end(.cancel(.otherApp)) }
            if !facing { return end(.cancel(.silent)) }
            // 打字不打断等待：键盘声不会被当成说话。
            guard heard else { return .none }
            talkingSince = now
            return .begin
        }

        guard facing, !spent, onlyApp.isEmpty || onlyApp == frontApp else { return .none }
        listening = true
        app = frontApp
        return .listen
    }

    /// 起录没成，或者整个功能被关掉了。
    public mutating func reset() {
        _ = end(.none)
        spent = true
    }

    private mutating func end(_ action: Action) -> Action {
        listening = false
        talkingSince = nil
        touched = false
        app = nil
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

    /// 该发却没发的原因；发了、或者本来就没打算发，都是 nil。
    public static func whyNot(_ decision: Decision) -> String? {
        switch decision {
        case .send, .off: return nil
        case .notInPlace: return L("那个窗口不在最前面了")
        case .typed: return L("你动了键盘或鼠标")
        case .unreadable: return L("看不到输入框")
        case .textMissing: return L("没看到文字进去")
        }
    }
}
