import Foundation

/// AirPods 的一次读数，单位是度。`turnRate` 是头转动的速度（度/秒）。
public struct HeadSample: Equatable, Sendable {
    public var time: TimeInterval
    public var yaw: Double
    public var pitch: Double
    public var turnRate: Double

    public init(time: TimeInterval, yaw: Double, pitch: Double, turnRate: Double = 0) {
        self.time = time
        self.yaw = yaw
        self.pitch = pitch
        self.turnRate = turnRate
    }
}

/// 头是不是朝着这台 Mac。
///
/// AirPods 只知道「从开始上报到现在头转了多少」，不知道哪边是 Mac，而且会慢慢漂移。
/// 所以正前方要学：用户自己点校准，或者他正在打字（那时一定面向 Mac）。
public struct FacingDetector: Sendable {
    public struct Config: Equatable, Sendable {
        /// 偏离正前方这么多以内才算转过来……
        public var enterAngle: Double = 20
        /// ……超过这么多才算转开；两者之间保持原状，免得在边界上来回跳。
        public var leaveAngle: Double = 35
        /// 低头看键盘也算面向：上下方向多放宽这么多。
        public var pitchSlack: Double = 15
        /// 转过来之后要停住多久才算。
        public var enterDelay: TimeInterval = 0.6
        /// 转开之后过多久才算离开。
        public var leaveDelay: TimeInterval = 3
        /// 转得比这还快的只是路过。
        public var steadyRate: Double = 40
        /// 这么久没有读数就当 AirPods 摘下来了。
        public var lostAfter: TimeInterval = 1.5

        public init() {}

        /// 按设置里的角度配好进出两道线。中间的缓冲平时是 15°；
        /// 最低那一档（5°）收窄到 10°，不然转进来很严、转开却还是很松。
        public mutating func setAngle(_ degrees: Double) {
            enterAngle = degrees
            leaveAngle = degrees + min(15, degrees * 2)
        }
    }

    public enum State: Equatable, Sendable {
        /// 没有读数。
        case lost
        /// 有读数，还不知道正前方在哪。
        case uncalibrated
        case away
        case facing
        /// 转开了，还没到时间。
        case leaving(since: TimeInterval)
    }

    public var config: Config
    public private(set) var state: State = .lost
    /// 偏离正前方多少度，给界面看。
    public private(set) var offset: Double?
    public private(set) var last: HeadSample?
    private var center: (yaw: Double, pitch: Double)?
    private var enteredAt: TimeInterval?
    private var steadySince: TimeInterval?

    public init(config: Config = Config()) {
        self.config = config
    }

    public var isFacing: Bool {
        switch state {
        case .facing, .leaving: return true
        default: return false
        }
    }

    public var isCalibrated: Bool { center != nil }

    /// 用户说：我现在正对着 Mac。
    public mutating func calibrate() {
        guard let s = last else { return }
        center = (s.yaw, s.pitch)
        offset = 0
        enteredAt = nil
        if !isFacing { state = .away }
    }

    /// - Parameters:
    ///   - sinceKey: 距离上一次真实按键几秒。
    ///   - sinceInput: 距离上一次真实输入（键盘、鼠标）几秒。
    public mutating func update(_ s: HeadSample, sinceKey: TimeInterval = .infinity, sinceInput: TimeInterval = .infinity) {
        let dt = min(0.2, max(0, s.time - (last?.time ?? s.time)))
        last = s
        if s.turnRate < config.steadyRate / 2 {
            if steadySince == nil { steadySince = s.time }
        } else {
            steadySince = nil
        }
        let steady = steadySince.map { s.time - $0 >= 1 } ?? false
        if steady, sinceKey < 1 || (center == nil && sinceInput < 3) {
            center = (s.yaw, s.pitch)
        }
        guard let c = center else {
            offset = nil
            state = .uncalibrated
            return
        }
        let dYaw = Self.wrap(s.yaw - c.yaw)
        let dPitch = s.pitch - c.pitch
        offset = dYaw
        let inside = abs(dYaw) <= config.enterAngle && abs(dPitch) <= config.enterAngle + config.pitchSlack
        let outside = abs(dYaw) > config.leaveAngle || abs(dPitch) > config.leaveAngle + config.pitchSlack

        switch state {
        case .lost, .uncalibrated:
            state = .away
            enteredAt = nil
            fallthrough
        case .away:
            guard inside, s.turnRate < config.steadyRate else {
                enteredAt = nil
                return
            }
            if enteredAt == nil { enteredAt = s.time }
            if s.time - enteredAt! >= config.enterDelay {
                state = .facing
                enteredAt = nil
            }
        case .facing:
            if outside {
                state = .leaving(since: s.time)
            } else if inside, dt > 0 {
                // 面向 Mac 期间慢慢跟着漂移走。
                center = (c.yaw + dYaw * dt / 120, c.pitch + dPitch * dt / 120)
            }
        case .leaving(let since):
            // 回到「转开」那道线以内就算回来了，不必转回正中 ——
            // 最严那一档要求回到 5° 以内，人说着话头歪在 10° 就被当成离开，话只发出去半句。
            if !outside {
                state = .facing
            } else if s.time - since >= config.leaveDelay {
                state = .away
            }
        }
    }

    /// 定时调用，用来发现读数停了。重新戴上的 AirPods 会换一个新的零点，
    /// 所以正前方也一并作废。
    public mutating func tick(now: TimeInterval) {
        guard let l = last, now - l.time > config.lostAfter else { return }
        if case .leaving(let since) = state, now - since < config.leaveDelay { return }
        if state == .facing {
            state = .leaving(since: l.time)
            return
        }
        lose()
    }

    /// AirPods 不在了。
    public mutating func lose() {
        state = .lost
        offset = nil
        last = nil
        center = nil
        enteredAt = nil
        steadySince = nil
    }

    static func wrap(_ d: Double) -> Double {
        var x = d.truncatingRemainder(dividingBy: 360)
        if x > 180 { x -= 360 }
        if x < -180 { x += 360 }
        return x
    }
}
