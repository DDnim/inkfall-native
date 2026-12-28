import AppKit
import SwiftUI
import InkfallCore

/// 墨锭 · 刘海岛。
///
/// 窗口是一块 520 × (136 + 安全区) 的**固定画布**，永不改尺寸；可见的胶囊在
/// 里面变形。因为窗口永久 click-through，多出来的透明区域挡不住任何东西 ——
/// 「先长大再展开」的编排因此免费。
///
/// 平时只从刘海向两侧变宽：左边一滴墨说现在在做什么，右边是计时或「转写」「整理」。
/// 有话要告诉人时才往下展开。
@MainActor
final class NotchOverlayController {

    private var window: NSPanel?
    let model = NotchModel()

    /// 只有目标屏真的变了才 setFrame —— 它是这条路径上最贵的一步。
    private var currentScreenFrame: CGRect?
    /// 收起的动画放完才真的把窗口拿走。
    private var orderOut: DispatchWorkItem?
    private static let closing: TimeInterval = 0.3

    /// - Parameters:
    ///   - trailing: 刘海右边的几个字：计时、「转写」。
    ///   - line: 要告诉用户的话；没有就不往下展开。
    func show(state: OverlayState, trailing: String = "", line: String? = nil, detail: String? = nil) {
        orderOut?.cancel()
        orderOut = nil
        ensureWindow()
        position()
        window?.orderFrontRegardless()
        // 只念要告诉用户的话；录音、转写这些过程不去打断他。
        if let line, line != model.line || !model.visible { announce(line, detail) }
        model.state = state
        model.trailing = trailing
        model.line = line
        model.detail = detail
        model.visible = true
    }

    func show(_ notice: OverlayNotice) {
        show(state: notice.state, trailing: notice.sent ? "↵" : "", line: notice.line, detail: notice.detail)
    }

    func hide() {
        guard model.visible else { return }
        model.visible = false
        let work = DispatchWorkItem { [weak self] in self?.window?.orderOut(nil) }
        orderOut = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.closing, execute: work)
    }

    var isVisible: Bool { model.visible }

    /// 录音电平（0…1）。墨滴下面的水纹跟着它走。
    func setLevel(_ level: Double) {
        model.level = min(max(level, 0), 1)
    }

    private func announce(_ line: String, _ detail: String?) {
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: [line, detail].compactMap { $0 }.joined(separator: L("，")),
            .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
    }

    // MARK: - 窗口

    private func ensureWindow() {
        guard window == nil else { return }

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0,
                                width: OverlayGeometry.canvasWidth,
                                height: OverlayGeometry.canvasContentHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)

        panel.isOpaque = false
        panel.backgroundColor = .clear
        // ⚠️ 必须关掉阴影。窗口是一块比可见胶囊大得多的画布，
        // AppKit 的阴影会沿它的顶边在硬件刘海**上方**画出一条可见的缝。
        // 胶囊自己在内容里画阴影。
        panel.hasShadow = false
        // NSStatusWindowLevel = 25：盖过菜单栏，让这块黑读成刘海本身。
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true      // 永久 click-through
        panel.isMovable = false

        let host = NSHostingView(rootView: NotchOverlayView(model: model))
        host.frame = panel.contentView?.bounds ?? .zero
        host.autoresizingMask = [.width, .height]
        panel.contentView = host

        window = panel
    }

    /// 把岛停在首选屏的顶部居中，紧贴顶边，与刘海融为一体。
    private func position() {
        guard let panel = window, let screen = ScreenInfo.preferred() else { return }

        let frame = screen.frame
        let inset = ScreenInfo.topInset(screen)
        model.topInset = inset
        model.notchWidth = ScreenInfo.notchWidth(screen)

        guard currentScreenFrame != frame else { return }
        currentScreenFrame = frame

        let width = OverlayGeometry.canvasWidth
        let height = OverlayGeometry.canvasHeight(topInset: inset)
        let x = (frame.origin.x + frame.width / 2 - width / 2).rounded()
        // Cocoa 是左下原点：贴顶 = 屏幕顶边减去画布高。
        let y = frame.origin.y + frame.height - height
        panel.setFrame(NSRect(x: x, y: y, width: width, height: height), display: false)
    }

    /// 自测用：现在画的是什么。
    var debugSummary: String {
        let c = model.capsule
        return "状态=\(model.state.rawValue) 右=「\(model.trailing)」 话=「\(model.line ?? "")」"
            + String(format: " 刘海=%.0f×%.0f 胶囊=%.0f×%.0f", model.notchWidth, model.topInset, c.width, c.height)
    }
}

/// 刘海要画的内容。
@MainActor
@Observable
final class NotchModel {
    var state: OverlayState = .waiting
    var trailing = ""
    var line: String?
    var detail: String?
    var level: Double = 0
    var visible = false
    var topInset: Double = 32
    var notchWidth: Double = OverlayGeometry.estimatedNotchWidth

    var capsule: CapsuleSize {
        visible ? OverlayGeometry.open(topInset: topInset, notchWidth: notchWidth, line: line, detail: detail)
                : OverlayGeometry.closed(topInset: topInset, notchWidth: notchWidth)
    }
}

struct NotchOverlayView: View {
    let model: NotchModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let capsule = model.capsule
        ZStack(alignment: .top) {
            Color.clear
            UnevenRoundedRectangle(bottomLeadingRadius: 12, bottomTrailingRadius: 12)
                // ⚠️ 纯黑。任何偏色的近黑都会在硬件刘海边缘露出接缝。
                .fill(Color.black)
                .overlay(alignment: .top) {
                    if model.visible { content.transition(.opacity) }
                }
                .frame(width: capsule.width, height: capsule.height)
                .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 12, bottomTrailingRadius: 12))
                .shadow(color: .black.opacity(model.line == nil ? 0 : 0.4), radius: 10, y: 5)
        }
        .frame(width: OverlayGeometry.canvasWidth,
               height: OverlayGeometry.canvasHeight(topInset: model.topInset),
               alignment: .top)
        .animation(reduceMotion ? nil : .spring(duration: 0.3, bounce: 0.12), value: capsule)
        .animation(.easeOut(duration: 0.15), value: model.visible)
        .accessibilityHidden(true)
    }

    private var content: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                NotchGlyph(state: model.state, level: model.level, still: reduceMotion)
                    .frame(width: OverlayGeometry.notchWingWidth)
                Spacer(minLength: 0)
                Text(model.trailing)
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(NotchInk.text)
                    .lineLimit(1).fixedSize()
                    .frame(width: OverlayGeometry.notchWingWidth)
            }
            .frame(height: OverlayGeometry.bandHeight(topInset: model.topInset))

            if let line = model.line {
                VStack(spacing: 0) {
                    Text(line).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(NotchInk.text)
                        .lineLimit(1).truncationMode(.middle)
                        .frame(height: 19)
                    if let detail = model.detail, !detail.isEmpty {
                        Text(detail).font(.system(size: 12)).foregroundStyle(NotchInk.text2)
                            .lineLimit(2).multilineTextAlignment(.center)
                    }
                }
                .padding(.top, 3)
                .padding(.horizontal, OverlayGeometry.textMargin)
            }
        }
        // 宽度固定成展开后的大小，变形时字不跟着挤来挤去。
        .frame(width: OverlayGeometry.open(topInset: model.topInset, notchWidth: model.notchWidth, line: model.line).width)
    }
}

/// 状态图形。每种状态的**形状**都不一样，不只是换个颜色。
struct NotchGlyph: View {
    let state: OverlayState
    var level: Double = 0
    var still = false

    var body: some View {
        let tint = NotchInk.tint(state)
        switch state {
        case .success:
            Path { p in
                p.move(to: CGPoint(x: 3.5, y: 9.6))
                p.addLine(to: CGPoint(x: 7.2, y: 13.3))
                p.addLine(to: CGPoint(x: 14.6, y: 5))
            }
            .stroke(tint, style: StrokeStyle(lineWidth: 2.3, lineCap: .round, lineJoin: .round))
            .frame(width: 18, height: 18)
        case .waiting, .transcribing, .processing:
            TimelineView(.animation(minimumInterval: 1 / 30, paused: still)) { context in
                drop(tint, at: still ? 0.75 : context.date.timeIntervalSinceReferenceDate)
            }
        default:
            drop(tint, at: 0)
        }
    }

    /// 24×33 的格子画成 20 宽。
    private func drop(_ tint: Color, at time: Double) -> some View {
        let hollow = state == .waiting || state == .cancelled
        return ZStack(alignment: .topLeading) {
            InkDrop()
                .stroke(tint, lineWidth: hollow ? 1.4 : 0)
                .background { if !hollow { InkDrop().fill(tint) } }
                .frame(width: 13, height: 17)
                .offset(x: 3.5, y: 0.5 + fall(time))
                .opacity(state == .waiting ? 0.72 + 0.28 * cos(time * 2 * .pi / 2.4) : 1)
            if let ripples = ripples(time) {
                ripple(from: CGPoint(x: 6.5, y: 25.5), width: 11, dip: 3.6, tint, ripples.0)
                ripple(from: CGPoint(x: 3, y: 29), width: 18, dip: 5.4, tint, ripples.1)
            }
            if state == .cancelled {
                slash.stroke(Color.black, lineWidth: 4.5)
                slash.stroke(tint, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
            }
            if state == .error {
                VStack(spacing: 1.8) {
                    Capsule().frame(width: 1.8, height: 5)
                    Circle().frame(width: 2, height: 2)
                }
                .foregroundStyle(.black).offset(x: 9.1, y: 7)
            }
        }
        .frame(width: 20, height: 27, alignment: .topLeading)
    }

    private var slash: Path {
        Path { p in
            p.move(to: CGPoint(x: 4, y: 18.5))
            p.addLine(to: CGPoint(x: 16, y: 3))
        }
    }

    private func ripple(from: CGPoint, width: Double, dip: Double, _ tint: Color, _ opacity: Double) -> some View {
        let k = 20.0 / 24
        return Path { p in
            p.move(to: CGPoint(x: from.x * k, y: from.y * k))
            p.addQuadCurve(to: CGPoint(x: (from.x + width) * k, y: from.y * k),
                           control: CGPoint(x: (from.x + width / 2) * k, y: (from.y + dip) * k))
        }
        .stroke(tint, style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
        .opacity(opacity)
    }

    /// 转写时墨滴一滴一滴往下落。
    private func fall(_ time: Double) -> Double {
        guard state == .transcribing else { return 0 }
        let t = time.truncatingRemainder(dividingBy: 1)
        return t < 0.6 ? -4 * (1 - pow(t / 0.6, 2)) : 0
    }

    /// 内外两圈水纹的深浅；没有水纹的状态是 nil。
    private func ripples(_ time: Double) -> (Double, Double)? {
        func hit(_ period: Double, _ delay: Double) -> Double {
            let t = ((time - delay) / period).truncatingRemainder(dividingBy: 1)
            return t < 0.55 ? 0.2 : t < 0.75 ? 0.2 + (t - 0.55) * 4 : 1 - (t - 0.75) * 3.2
        }
        switch state {
        // 录音时跟着真实的声音走：没声音就是平的，一眼看得出麦克风收没收到。
        case .recording: return (0.3 + 0.7 * min(1, level * 1.6), 0.12 + 0.88 * max(0, min(1, level * 1.8 - 0.25)))
        case .transcribing: return (hit(1, 0), 0.2)
        case .processing: return (hit(1.2, 0), hit(1.2, 0.3))
        default: return nil
        }
    }
}
