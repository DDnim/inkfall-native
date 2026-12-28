import AppKit
import SwiftUI
import InkfallCore

// MARK: - 说话

struct SpeakPage: View {
    @Bindable var model: HubModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageHead(step: .speak)
            if !model.permissions.isGranted(.accessibility) {
                BrokenNotice(text: L("没有辅助功能权限，按这些键现在没有反应。")) { model.selection = .permissions }
            }
            HStack(alignment: .top, spacing: 14) {
                card(.hold, L("按住说话"), L("按下开始，松开就转写。适合一两句。"), model.store.shortcuts.overlayHold)
                card(.toggle, L("切换录音"), L("按一下开始，再按一下结束。适合长的一段。"), model.store.shortcuts.toggleRecording)
            }
            .padding(.top, 4)

            SectionTitle(L("麦克风"))
            SettingRow(title: L("录音时调高输入音量"), note: L("macOS 会把它压到 30%，声音太小就转不出字。"), ruled: false) {
                InkSwitch(label: L("录音时调高输入音量"), isOn: model.binding(\.micGainBoostEnabled))
            }
        }
    }

    private func card(_ slot: ShortcutRecorder.Slot, _ title: String, _ note: String, _ shortcut: Shortcut) -> some View {
        let recording = model.capture.slot == slot
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                if recording {
                    KeyCap(text: L("按下新的键…"), waiting: true)
                } else {
                    ForEach(Array(shortcut.caps.enumerated()), id: \.offset) { KeyCap(text: $0.element) }
                }
            }
            .frame(height: 48).padding(.bottom, 14)
            Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Ink.text)
            NoteText(note).frame(minHeight: 36, alignment: .topLeading).padding(.top, 3).padding(.bottom, 12)
            Button(recording ? L("取消") : L("改键")) {
                recording ? model.capture.stop() : model.capture.start(slot)
            }
            .buttonStyle(.ink)
            if let message = model.capture.message, message.owner == slot {
                NoteText(message.text, color: Ink.warn).padding(.top, 10)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Ink.card, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Ink.line))
    }
}

/// 这一页坏在权限上时，顶上的那一条。
struct BrokenNotice: View {
    let text: String
    let go: () -> Void
    var body: some View {
        HStack(spacing: 12) {
            NoteText(text, color: Ink.text)
            Spacer(minLength: 0)
            Button(L("去打开"), action: go).buttonStyle(.ink)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(Ink.warnSoft, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Ink.warn))
        .padding(.bottom, 14)
    }
}

// MARK: - 面向说话

struct FacingPage: View {
    @Bindable var model: HubModel

    var body: some View {
        let on = model.settings.faceToTalkEnabled
        VStack(alignment: .leading, spacing: 0) {
            PageHead(step: .facing) {
                InkSwitch(label: L("面向说话"), isOn: model.binding(\.faceToTalkEnabled))
            }
            NoteText(L("实验功能：戴着 AirPods 转向 Mac，开口就录，说完自己粘回去。还在试，可能漏听或误录。关掉后不读 AirPods，也不出现在菜单栏里。"))
                .padding(.bottom, 18)
            if on { controls }
        }
    }

    @ViewBuilder private var controls: some View {
        HStack(spacing: 26) {
            HeadDial(offset: model.head.offset, limit: model.settings.faceAngleDegrees,
                     facing: isFacing)
                .frame(width: 212, height: 212)
            VStack(alignment: .leading, spacing: 0) {
                Text(live.0).font(.system(size: 17, weight: .semibold)).foregroundStyle(Ink.text)
                NoteText(live.1).padding(.top, 4).padding(.bottom, 12)
                if model.head.denied {
                    Button(L("去系统设置打开")) {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Motion")!)
                    }
                    .buttonStyle(.ink)
                } else {
                    Button(L("我现在正对着 Mac")) { model.head.calibrate() }.buttonStyle(.ink)
                        .disabled(model.head.state == .lost)
                    NoteText(L("重新戴上 AirPods 后要再对一次。正对着 Mac 打几个字也行。")).padding(.top, 10)
                }
            }
            Spacer(minLength: 0)
        }

        SectionTitle(L("什么时候算"))
        slider(L("偏多少以内算面向"), \.faceAngleDegrees, 5...45, 5, ruled: false) { "\(Int($0))°" }
        slider(L("转开多久算离开"), \.faceLeaveSeconds, 0.5...10, 0.5) { L("\(Self.number($0)) 秒") }
        slider(L("停顿多久就发"), \.facePauseSeconds, 0...10, 0.5) { $0 == 0 ? L("不发") : L("\(Self.number($0)) 秒") }
        SettingRow(title: L("只在这个 App 里用"), minHeight: 40) {
            Picker(L("只在这个 App 里用"), selection: model.binding(\.faceOnlyApp)) {
                Text(L("任何 App")).tag("")
                ForEach(apps, id: \.id) { Text($0.name).tag($0.id) }
            }
            .labelsHidden().fixedSize()
        }

        SectionTitle(L("粘好以后"))
        SettingRow(title: L("按回车发送"), note: L("看到文字进了输入框才按。你动了键盘或鼠标就不按，文字照样粘回去。"), ruled: false) {
            InkSwitch(label: L("按回车发送"), isOn: model.binding(\.faceAutoSend))
        }
        SettingRow(title: L("看不到输入框时也按"), note: L("比如终端。那里正好在问你时，回车就等于同意。"), noteColor: Ink.warn) {
            InkSwitch(label: L("看不到输入框时也按"), isOn: model.binding(\.faceSendsUnreadable))
        }
        .padding(.leading, 18)
        .disabled(!model.settings.faceAutoSend)
        .opacity(model.settings.faceAutoSend ? 1 : 0.4)
    }

    private var isFacing: Bool {
        switch model.head.state {
        case .facing, .leaving: return true
        default: return false
        }
    }

    private var live: (String, String) {
        if model.head.denied { return (L("读不到朝向"), L("macOS 的「运动与健身」权限没有给 Inkfall。")) }
        switch model.head.state {
        case .lost: return (L("没有收到 AirPods 的数据"), L("戴上 AirPods，几秒后这里会动起来。"))
        case .uncalibrated: return (L("还不知道哪边是 Mac"), L("正对着 Mac 点一下下面的按钮。"))
        case .away, .facing, .leaving:
            return (isFacing ? L("面向 Mac") : L("没有面向 Mac"), L("偏了 \(abs(model.head.offset ?? 0))°"))
        }
    }

    private static func number(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value)
    }

    private func slider(_ title: String, _ path: WritableKeyPath<AppSettings, Double>, _ range: ClosedRange<Double>,
                        _ step: Double, ruled: Bool = true, _ text: @escaping (Double) -> String) -> some View {
        SettingRow(title: title, ruled: ruled, minHeight: 40) {
            // 不用 `step:`：macOS 会画一排刻度。
            Slider(value: Binding(get: { model.settings[keyPath: path] },
                                  set: { new in
                                      let snapped = (new / step).rounded() * step
                                      if snapped != model.settings[keyPath: path] { model.settings[keyPath: path] = snapped }
                                  }), in: range)
                .tint(Ink.accentFill).frame(width: 190)
                .accessibilityLabel(title).accessibilityValue(text(model.settings[keyPath: path]))
            Text(text(model.settings[keyPath: path])).font(.system(size: 13)).monospacedDigit()
                .foregroundStyle(Ink.text).frame(width: 52, alignment: .trailing)
        }
    }

    /// 正在跑的普通 App，加上当前选中的（它可能没开着）。
    private var apps: [(id: String, name: String)] {
        var list = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app in app.bundleIdentifier.map { (id: $0, name: app.localizedName ?? $0) } }
        for id in [AppSettings.defaultFaceApp, model.settings.faceOnlyApp]
        where !id.isEmpty && !list.contains(where: { $0.id == id }) {
            list.append((id: id, name: HubModel.appName(id) ?? id))
        }
        var seen = Set<String>()
        return list.filter { seen.insert($0.id).inserted }.sorted { $0.name < $1.name }
    }
}

/// 从头顶往下看：Mac 在上方，扇形是算作面向的范围，中间的头朝着现在的方向。
private struct HeadDial: View {
    /// 偏离正前方多少度，向左为正；nil = 不知道。
    let offset: Int?
    let limit: Double
    let facing: Bool

    var body: some View {
        let lit = facing && offset != nil
        ZStack {
            Circle().stroke(Ink.line).frame(width: 176, height: 176).position(x: 106, y: 118)
            if offset != nil {
                Path { p in
                    p.move(to: CGPoint(x: 106, y: 118))
                    p.addArc(center: CGPoint(x: 106, y: 118), radius: 88,
                             startAngle: .degrees(-90 - limit), endAngle: .degrees(-90 + limit), clockwise: false)
                    p.closeSubpath()
                }
                .fill(Ink.accentSoft).stroke(Ink.accent, lineWidth: 1)
            }
            RoundedRectangle(cornerRadius: 3).fill(lit ? Ink.accent : Ink.text2)
                .frame(width: 52, height: 6).position(x: 106, y: 11)
            if let offset {
                head(lit ? Ink.accent : Ink.text2)
                    // 屏幕上顺时针为正，头向左转是逆时针。
                    .rotationEffect(.degrees(-Double(offset)))
                    .position(x: 106, y: 118)
                    .animation(.easeOut(duration: 0.15), value: offset)
            }
        }
        .frame(width: 212, height: 212)
        .accessibilityElement()
        .accessibilityLabel(L("头的方向"))
        .accessibilityValue(offset.map { facing ? L("偏 \(abs($0)) 度，面向 Mac") : L("偏 \(abs($0)) 度，没有面向 Mac") } ?? L("还不知道"))
    }

    private func head(_ color: Color) -> some View {
        ZStack {
            Path { p in
                p.move(to: CGPoint(x: 32, y: 0)); p.addLine(to: CGPoint(x: 40, y: 13)); p.addLine(to: CGPoint(x: 24, y: 13))
                p.closeSubpath()
            }
            .fill(color)
            Ellipse().fill(Ink.field).stroke(color, lineWidth: 1.5).frame(width: 38, height: 44).position(x: 32, y: 32)
            Capsule().fill(color).frame(width: 5, height: 13).position(x: 11.5, y: 32)
            Capsule().fill(color).frame(width: 5, height: 13).position(x: 52.5, y: 32)
        }
        .frame(width: 64, height: 64)
    }
}
