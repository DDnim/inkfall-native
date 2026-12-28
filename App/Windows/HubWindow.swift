import AppKit
import SwiftUI
import InkfallCore

/// 设置窗。左边是一句话走过的路：说话 → 转写 → 整理 → 落字，每一步写着现在的值，
/// 坏了的那一步变黄；实验功能单独一组。右边是选中那一步的设置。
@MainActor
final class HubWindowController: NSObject, NSWindowDelegate {

    private var window: NSWindow?
    private let model: HubModel
    private var watching = false

    init(model: HubModel) { self.model = model }

    func show(page: SettingsStep? = nil) {
        ensureWindow()
        window?.title = L("Inkfall 设置")
        if let page { model.selection = page }
        // 权重可能被用户在访达里删掉了 —— 每次打开都按磁盘现状重来。
        model.models.refresh()
        // 设置页会显示每个供应商各自配没配过 key，所以这里把它们都预热一遍
        // （后台线程；平时的听写路径只预热真正在用的那个）。
        model.keys.preload(Set(CloudProvider.allCases))
        // 权限是在系统设置里给的，回来时没有通知，窗口开着就一直看。
        if !watching {
            watching = true
            model.permissions.startPolling()
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        model.capture.stop()
        guard watching else { return }
        watching = false
        model.permissions.stopPolling()
    }

    /// 切去别处了就别再等他按键，不然全局快捷键一直是停着的。
    func windowDidResignKey(_ notification: Notification) { model.capture.stop() }

    /// 取证用：SwiftUI 真的画出东西了，这里就有对应的宿主视图与文本视图；
    /// 画不出来就是一层空壳。截图受 TCC 限制、AX 自读窗口树在本机时灵时不灵，
    /// 所以这是「这一页到底渲染出来没有」最可靠的一条通道。
    var debugContentView: NSView? { window?.contentView }

    static let size = NSSize(width: 800, height: 690)

    private func ensureWindow() {
        guard window == nil else { return }
        let w = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 740, height: 480)
        w.delegate = self
        let host = NSHostingView(rootView: HubView(model: model))
        // ⚠️ NSHostingView 默认把 SwiftUI 内容的尺寸诉求传播给窗口，
        // 会把窗口撑到内容的理想高度（实测 760 → 866）。窗口尺寸由我们定，
        // 不由内容定。
        host.sizingOptions = []
        w.contentView = host
        w.setContentSize(Self.size)
        w.center()
        window = w
    }
}

@MainActor
@Observable
final class HubModel {
    var selection: SettingsStep = .speak
    let store: SettingsStore
    let permissions: PermissionCoordinator
    let models: ModelCatalog
    let head: HeadTracker
    let capture: ShortcutCapture
    /// 设置页要显示「配没配过 key」，所以它读的是同一个进程内缓存 ——
    /// 不是每次重绘都去 fork 一个 `security`。
    let keys = APIKeyStore.shared

    init(store: SettingsStore, permissions: PermissionCoordinator, models: ModelCatalog,
         head: HeadTracker, capture: ShortcutCapture) {
        self.store = store
        self.permissions = permissions
        self.models = models
        self.head = head
        self.capture = capture
    }

    var settings: AppSettings {
        get { store.settings }
        set { store.settings = newValue; store.save() }
    }

    func binding<Value>(_ path: WritableKeyPath<AppSettings, Value>) -> Binding<Value> {
        Binding(get: { self.settings[keyPath: path] }, set: { self.settings[keyPath: path] = $0 })
    }

    func status(_ step: SettingsStep) -> SettingsStatus {
        var facts = SettingsStatus.Facts()
        facts.accessibility = permissions.isGranted(.accessibility)
        facts.microphone = permissions.isGranted(.microphone)
        facts.motionDenied = head.denied
        facts.missingKeys = Set(CloudProvider.allCases.filter(keys.isMissing))
        facts.localModelReady = models.selected?.downloaded ?? false
        facts.faceAppName = Self.appName(settings.faceOnlyApp)
        return SettingsStatus.of(step, settings: settings, shortcuts: store.shortcuts, facts: facts)
    }

    static func appName(_ bundleID: String) -> String? {
        guard !bundleID.isEmpty else { return nil }
        if bundleID == AppSettings.defaultFaceApp { return "WTome" }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            .map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? bundleID
    }
}

struct HubView: View {
    @Bindable var model: HubModel

    var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar(model: model).frame(width: 220)
            Rectangle().fill(Ink.line).frame(width: 1)
            ScrollView {
                page
                    .frame(maxWidth: 640, alignment: .leading)
                    .padding(.horizontal, 32).padding(.bottom, 24)
                    .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            // 换一页从头看起，也不把上一页输到一半的东西带过来。
            .id(model.selection)
        }
        // 换了语言，整个窗口的字都要重写一遍。
        .id(model.settings.appLanguage)
        .background(Ink.bg)
        .ignoresSafeArea()
        .onChange(of: model.selection) { model.capture.stop() }
    }

    @ViewBuilder private var page: some View {
        switch model.selection {
        case .speak: SpeakPage(model: model)
        case .facing: FacingPage(model: model)
        case .transcription: TranscriptionPage(model: model)
        case .processing: ProcessingPage(model: model)
        case .landing: LandingPage(model: model)
        case .permissions: PermissionsPage(model: model)
        }
    }
}

/// 每一页的标题，右边可以放这一页的总开关。
struct PageHead<Control: View>: View {
    let step: SettingsStep
    @ViewBuilder let control: Control

    var body: some View {
        HStack {
            Text(step.title).font(.system(size: 20, weight: .semibold)).foregroundStyle(Ink.text)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            control
        }
        .padding(.top, 8).frame(height: 68)
    }
}

extension PageHead where Control == EmptyView {
    init(step: SettingsStep) { self.init(step: step) { EmptyView() } }
}

private struct SettingsSidebar: View {
    @Bindable var model: HubModel

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 4) { ForEach(SettingsStep.path) { row($0) } }
                .background(alignment: .topLeading) {
                    // 从第一步的墨滴连到最后一步。
                    Rectangle().fill(Ink.line).frame(width: 1.5, height: CGFloat(SettingsStep.path.count - 1) * 56).offset(x: 19.25, y: 24)
                }
                .padding(.horizontal, 10).padding(.top, 58)
            Text(L("实验功能")).font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.text2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 22).padding(.top, 22).padding(.bottom, 4)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 4) { ForEach(SettingsStep.experiments) { row($0) } }.padding(.horizontal, 10)
            Spacer(minLength: 12)
            Rectangle().fill(Ink.line).frame(height: 1)
            VStack(spacing: 4) { row(.permissions); language }.padding(.horizontal, 10).padding(.vertical, 8)
        }
        .background(Ink.side)
        .accessibilityElement(children: .contain).accessibilityLabel(L("设置"))
    }

    /// 界面语言。和「说的语言」是两回事，所以不放在转写页；地球图标是给看不懂现在这种语言的人认的。
    private var language: some View {
        let setting = model.settings.appLanguage
        let value = setting == .system ? L("跟随系统") : model.store.uiLanguage.name
        return Menu {
            Picker(L("界面语言"), selection: model.binding(\.appLanguage)) {
                Text(L("跟随系统")).tag(AppLanguage.system)
                Text(verbatim: UILanguage.zh.name).tag(AppLanguage.zh)
                Text(verbatim: UILanguage.en.name).tag(AppLanguage.en)
                Text(verbatim: UILanguage.ja.name).tag(AppLanguage.ja)
            }
            .pickerStyle(.inline).labelsHidden()
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "globe").font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.text2)
                    .frame(width: 16, height: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(L("界面语言")).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Ink.text)
                    Text(value).font(.system(size: 12)).foregroundStyle(Ink.text2)
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, 12).padding(.trailing, 10).padding(.top, 9)
            .frame(height: 52, alignment: .top)
            .contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .accessibilityLabel(L("界面语言")).accessibilityValue(value)
    }

    private func row(_ step: SettingsStep) -> some View {
        let on = model.selection == step
        let status = model.status(step)
        return Button { model.selection = step } label: {
            HStack(alignment: .top, spacing: 12) {
                node(step, on: on, broken: status.broken).frame(width: 16, height: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(step.title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Ink.text)
                    Text(status.text).font(.system(size: 12)).foregroundStyle(status.broken ? Ink.warn : Ink.text2)
                        // 日文的「整え方 · 供应商」刚好放不下，先挤一挤再截断。
                        .lineLimit(1).truncationMode(.tail).minimumScaleFactor(0.9)
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, 12).padding(.trailing, 10).padding(.top, 9)
            .frame(height: 52, alignment: .top)
            .background(on ? Ink.accentSoft : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(status.text)
        .accessibilityLabel(step.title).accessibilityValue(status.text)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    @ViewBuilder private func node(_ step: SettingsStep, on: Bool, broken: Bool) -> some View {
        if step == .permissions {
            Image(systemName: broken ? "exclamationmark" : "checkmark")
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(broken ? Ink.warn : Ink.ok)
        } else if on {
            InkDrop().fill(Ink.accent).frame(width: 12, height: 16)
        } else {
            ZStack {
                Ink.side
                if broken {
                    Circle().fill(Ink.warn).frame(width: 9, height: 9)
                } else {
                    Circle().strokeBorder(Ink.text3, lineWidth: 1.5).frame(width: 9, height: 9)
                }
            }
        }
    }
}
