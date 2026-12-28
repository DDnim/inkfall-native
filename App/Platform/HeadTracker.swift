import AppKit
import CoreMotion
import InkfallCore
import Observation

/// AirPods 的朝向 → `FacingDetector`。只管「现在是不是面向 Mac」，不管录音。
///
/// 只在「面向说话」打开时才碰 CoreMotion —— 第一次碰就会弹「运动与健身」授权，
/// 不用这个功能的人不该看见它。
@MainActor
@Observable
final class HeadTracker {

    private(set) var state: FacingDetector.State = .lost
    /// 偏离正前方的整数度数，给界面看。
    private(set) var offset: Int?
    private(set) var denied = false
    private(set) var isRunning = false

    /// 每次读数、以及读数停掉时的定时检查，都会叫一次。
    @ObservationIgnored var onUpdate: (_ facing: Bool) -> Void = { _ in }

    @ObservationIgnored private let motion = CMHeadphoneMotionManager()
    @ObservationIgnored private var detector = FacingDetector()
    @ObservationIgnored private var timer: Timer?

    /// 与 `HeadSample.time`、`FacingGesture` 共用的时钟。
    nonisolated static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func apply(_ settings: AppSettings) {
        detector.config.setAngle(settings.faceAngleDegrees)
        detector.config.leaveDelay = settings.faceLeaveSeconds
        settings.faceToTalkEnabled ? start() : stop()
    }

    func calibrate() {
        detector.calibrate()
        Log.write("face: 手动校准")
        publish()
    }

    private func start() {
        guard !isRunning else { return }
        isRunning = true
        motion.startDeviceMotionUpdates(to: .main) { @Sendable sample, error in
            // CMDeviceMotion 不是 Sendable：在回调里就换成自己的值类型。
            let degrees = 180 / Double.pi
            let reading = sample.map { m in
                let r = m.rotationRate
                return HeadSample(time: Self.now,
                                  yaw: m.attitude.yaw * degrees,
                                  pitch: m.attitude.pitch * degrees,
                                  turnRate: (r.x * r.x + r.y * r.y + r.z * r.z).squareRoot() * degrees)
            }
            let problem = error?.localizedDescription
            MainActor.assumeIsolated {
                guard let tracker = AppDelegate.shared?.head else { return }
                if let reading { tracker.receive(reading) }
                if let problem { Log.write("face: 朝向数据出错 \(problem)") }
            }
        }
        // 读数会不声不响地停（摘下、被 iPhone 接走），只能自己看着。
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { _ in
            MainActor.assumeIsolated { AppDelegate.shared?.head.tick() }
        }
        Log.write("face: 开始跟踪朝向")
    }

    private func stop() {
        guard isRunning else { return }
        isRunning = false
        motion.stopDeviceMotionUpdates()
        timer?.invalidate()
        timer = nil
        detector.lose()
        publish()
        Log.write("face: 停止跟踪朝向")
    }

    private func receive(_ sample: HeadSample) {
        guard isRunning else { return }
        detector.update(sample,
                        sinceKey: RealInput.age(of: [.keyDown]),
                        sinceInput: RealInput.age(of: [.keyDown, .leftMouseDown, .mouseMoved, .scrollWheel]))
        publish()
    }

    private func tick() {
        detector.tick(now: Self.now)
        let status = CMHeadphoneMotionManager.authorizationStatus()
        let isDenied = status == .denied || status == .restricted
        if denied != isDenied { denied = isDenied }
        publish()
    }

    private func publish() {
        if state != detector.state {
            Log.write("face: \(state) → \(detector.state) 偏 \(detector.offset.map { "\(Int($0))°" } ?? "-")")
            state = detector.state
        }
        let rounded = detector.offset.map { Int($0.rounded()) }
        if offset != rounded { offset = rounded }
        onUpdate(detector.isFacing)
    }

    /// 给菜单和设置页的那一句。
    var summary: String {
        if denied { return L("没有「运动与健身」权限") }
        guard isRunning else { return L("未开启") }
        switch state {
        case .lost: return L("没有收到 AirPods 的数据")
        case .uncalibrated: return L("还不知道哪边是 Mac")
        case .away: return L("没有面向 Mac")
        case .facing, .leaving: return L("面向 Mac")
        }
    }
}

/// 用户的手上一次动键盘鼠标是什么时候。
///
/// 我们自己合成的 ⌘V 和回车也会刷新系统的计时，所以插入前后各记一笔，
/// 夹在中间的输入不算用户的 —— 不然上一句刚粘出去，正在说的这一句就被当成
/// 「用户在打字」取消了。
@MainActor
enum RealInput {
    private static var synthetic: ClosedRange<TimeInterval>?

    /// 还没粘完的有几段。停顿发送时，上一段可能还在路上，下一段就来了。
    private static var inserting = 0

    static func beginSynthetic() {
        inserting += 1
        if inserting == 1 { synthetic = HeadTracker.now...(.infinity) }
    }

    static func endSynthetic() {
        inserting -= 1
        guard inserting == 0, let from = synthetic?.lowerBound else { return }
        synthetic = from...(HeadTracker.now + 0.1)
    }

    /// 上一次真实按键或点击的时刻（`HeadTracker.now` 那个时钟）。
    static func last(of types: [CGEventType] = [.keyDown, .leftMouseDown, .rightMouseDown]) -> TimeInterval {
        let at = HeadTracker.now - rawAge(types)
        return synthetic?.contains(at) == true ? -.infinity : at
    }

    static func age(of types: [CGEventType]) -> TimeInterval { HeadTracker.now - last(of: types) }

    private static func rawAge(_ types: [CGEventType]) -> TimeInterval {
        types.map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? .infinity
    }
}
