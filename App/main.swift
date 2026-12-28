import AppKit
import ApplicationServices
import SwiftUI
import InkfallCore

/// 菜单栏常驻宿主。
///
/// 刻意用 AppKit 做宿主而不是纯 SwiftUI `App`：重写需要精确控制窗口层级、
/// 非激活 NSPanel、click-through、`orderFrontRegardless` —— 这些
/// `WindowGroup` 都表达不了。视图内部全用 SwiftUI。
///
/// 减法版（2026-09-23）只剩两个手势：**按住说话**（按下起录、松开转写插回）
/// 与**切换录音**（按一下开始长录音、再按一下转写插回）。落笔、贾维斯、
/// 问助手、截图、笔记、本地集成都已经砍掉。
/// 2026-12-22 加了第三个：**面向说话**（戴着 AirPods 转向 Mac 起录，
/// 转开几秒后转写、插回并发送）。默认关。
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {

    private var statusItem: NSStatusItem?
    private var onboardingWindow: NSWindow?
    private let permissions = PermissionCoordinator()
    private let store = SettingsStore()
    private let recorder = AudioRecorder()
    private let notch = NotchOverlayController()
    private lazy var models = ModelCatalog(store: store, transcriber: transcriber)
    private lazy var capture = ShortcutCapture(store: store)
    private lazy var hubModel = HubModel(store: store, permissions: permissions, models: models,
                                         head: head, capture: capture)
    private lazy var hub = HubWindowController(model: hubModel)

    private let transcriber = LocalTranscriber()
    /// 转写的唯一入口：按设置走云端或本地，云端不可达时降级到本地。
    private lazy var router = Transcriber(local: transcriber)
    /// 转写完到粘贴之间的那一步：预设、提示词、云端、降级。
    /// 两个手势共用同一个实例，提示与日志才只有一套。
    private lazy var processing = PostProcessingCoordinator(store: store)

    /// 加工那一步要跟用户说的话。攒到粘贴结果那一刻一起说 —— 单独闪一下
    /// 会被紧接着的「粘贴中 / 已粘回 X」在几十毫秒内盖掉。
    private var pendingProcessingNotice: String?
    /// 转写那一步的提示（云端没连上、没配 key 时的降级）。加工没话说时才轮到它。
    private var pendingTranscriptionNotice: String?

    /// 录音**开始那一刻**的前台窗口。等转写回来再看前台是谁，就粘到别人窗口里了。
    private var pasteTarget: PasteTarget?

    /// 「粘贴要辅助功能授权」这句引导，一次运行只弹一次。
    private var accessibilityPrompted = false

    /// 这一次「按住说话」是不是真的占着录音器。
    ///
    /// ⚠️ 没有这个标记就会丢掉整场长录。⌥Space 里的那个 ⌥ **就是推杆键本身**：
    /// 按下它，matcher 立刻发 `.overlayHoldPressed`，`beginHold()` 已经起录；
    /// 随后 Space 才到，切换录音接管同一个录音器；最后松开 ⌥ 发
    /// `.overlayHoldReleased` —— 无条件的 `endHold()` 就把长录的录音器停了。
    private var holdOwnsRecorder = false
    /// 切换录音进行中（按一下开始、再按一下结束）。
    private var toggleOwnsRecorder = false
    /// 面向说话进行中（转向 Mac 开始、转开结束）。
    private var faceOwnsRecorder = false
    private var faceGesture = FacingGesture()
    /// 开着麦克风等用户开口时才有。
    private var faceListener: SpeechListener?
    /// 听到开口的时刻；还在等就是 nil。
    private var faceTalkingSince: TimeInterval?
    let head = HeadTracker()

    /// 会话内语言锁定：**两段判出同一种语言才锁**（见 `SessionLanguageLock`）。
    /// Whisper 对短句的自动检测经常判错，一句两个字的中文被当成英文，
    /// 输出就是一串音译垃圾 —— 而第一句恰恰最短最急，最不该由它定生死。
    private var languageLock = SessionLanguageLock()
    private var sessionLanguage: TranscriptionLanguage? { languageLock.locked }
    /// 空闲一段时间就把模型还给系统 —— turbo 常驻 1.5 GB。
    private var unloadTimer: Timer?

    private var hotkeys: HotkeyMonitor?
    private var levelTimer: Timer?
    private var hideTimer: Timer?
    private var accessibilityWatch: Timer?

    /// 自测模式：把热键事件同时打到 stderr 并留档，供 `--hotkey-selftest` 断言。
    private var selfTest = false
    private var selfTestEvents: [HotkeyEvent] = []

    /// tap 回调只能拿到静态可达的东西 —— 委托本身不是 Sendable。
    /// 它与 App 同寿，所以这个引用永远有效。
    @MainActor static weak var shared: AppDelegate?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 菜单栏工具：无 Dock 图标（等价于 LSUIElement）。
        NSApp.setActivationPolicy(.accessory)
        AppDelegate.shared = self
        UIText.language = store.uiLanguage

        installStatusItem()
        installEditMenu()
        capture.suspend = { AppDelegate.shared?.hotkeys?.suspend($0) }
        capture.apply = { AppDelegate.shared?.hotkeys?.update(shortcuts: $0) }

        // 预热这份配置真会用到的 API key（后台线程读钥匙串）。
        // 绝不在「用户刚说完话、正等着文字落下来」的路径上现 fork 一个
        // `security` —— 那是最不能被阻塞的几百毫秒。
        processing.preloadKeys()

        let arguments = ProcessInfo.processInfo.arguments

        // 加工自测：把九个预设的提示词打出来，再真跑一次当前配置的加工。
        if let index = arguments.firstIndex(of: "--process-test") {
            let next = arguments[safe: index + 1] ?? ""
            runProcessTest(text: next.hasPrefix("--") ? "" : next)
            return
        }

        // 云端转写自测：拿一个 wav 走真实的 Transcriber（含降级），不需要麦克风。
        if let index = arguments.firstIndex(of: "--cloud-transcribe-test") {
            let wav = arguments[safe: index + 1] ?? ""
            runCloudTranscribeTest(wav: wav.hasPrefix("--") ? "" : wav)
            return
        }

        // 说话检查自测：打出一个 wav 里「有人说话」的置信度。
        if let index = arguments.firstIndex(of: "--speech-check") {
            let path = arguments[safe: index + 1] ?? ""
            let best = (try? SpeechCheck.best(in: Data(contentsOf: URL(fileURLWithPath: path)))) ?? -1
            emit(String(format: "speech=%.2f 判定=%@", best, best >= SpeechCheck.confidence ? "说话" : "没说话"))
            Log.flush()
            exit(best < 0 ? 1 : 0)
        }

        // 边听边判的自测：把 wav 按麦克风那样一小块一小块喂进去，看第几秒认出开口。不开麦克风。
        if let index = arguments.firstIndex(of: "--listen-test") {
            let data = (try? Data(contentsOf: URL(fileURLWithPath: arguments[safe: index + 1] ?? ""))) ?? Data()
            guard let info = WAV.parse(data) else {
                emit("❌ 读不了 wav")
                Log.flush()
                exit(1)
            }
            let rate = Int(info.sampleRate), channels = Int(info.channels)
            let pcm = [UInt8](data[info.dataRange])
            var samples = [Float](repeating: 0, count: rate * channels)   // 先安静一秒
            samples += stride(from: 0, to: pcm.count - 1, by: 2).map {
                Float(Int16(bitPattern: UInt16(pcm[$0]) | UInt16(pcm[$0 + 1]) << 8)) / 32768
            }
            samples += [Float](repeating: 0, count: rate * channels)
            let listener = SpeechListener(sampleRate: Double(rate), channels: channels)
            let chunk = rate / 100 * channels
            var at: Double?
            let began = CFAbsoluteTimeGetCurrent()
            for start in stride(from: 0, to: samples.count, by: chunk) {
                listener.feed(Array(samples[start..<min(start + chunk, samples.count)]))
                listener.drain()
                if listener.heard { at = Double(start + chunk) / Double(rate * channels) - 1; break }
            }
            let spent = CFAbsoluteTimeGetCurrent() - began
            emit((at.map { String(format: "开口后 %.2f 秒认出", $0) } ?? "没听到说话")
                 + String(format: "（%.1f 秒的声音算了 %.2f 秒）", Double(samples.count) / Double(rate * channels), spent))
            Log.flush()
            exit(0)
        }

        // 朝向自测：只读 AirPods，不录音。第一次会弹「运动与健身」授权。
        if arguments.contains("--head-test") {
            store.readOnly = true
            store.settings.faceToTalkEnabled = true
            head.apply(store.settings)
            var seen = 0
            Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
                MainActor.assumeIsolated {
                    guard let head = AppDelegate.shared?.head else { return }
                    seen += 1
                    if head.state == .uncalibrated { head.calibrate() }
                    emit("\(head.summary) 偏=\(head.offset.map(String.init) ?? "-")")
                    guard head.state == .facing || seen >= 40 else { return }
                    Log.flush()
                    exit(head.state == .facing ? 0 : 1)
                }
            }
            return
        }

        // ⌘V 能不能把 key 粘进设置页：事件只发给自己这个进程，不碰别的 App。
        if arguments.contains("--key-paste-test") {
            runKeyPasteTest()
            return
        }

        // 界面取证：画成 PNG，不需要屏幕录制权限。加 `--light` / `--dark` 固定明暗。
        if arguments.contains("--no-permissions") { permissions.pretendMissing = Set(Permission.allCases) }
        if let raw = arguments.firstIndex(of: "--facing").flatMap({ arguments[safe: $0 + 1] }) {
            store.readOnly = true
            store.settings.faceToTalkEnabled = raw == "on"
        }
        if let index = arguments.firstIndex(of: "--page-shot") {
            runPageShot(page: arguments[safe: index + 1] ?? "", path: arguments[safe: index + 2] ?? "/tmp/inkfall-page.png")
            return
        }
        if arguments.contains("--rebind-test") {
            runRebindTest()
            return
        }
        if let index = arguments.firstIndex(of: "--notch-shot") {
            runNotchShot(directory: arguments[safe: index + 1] ?? "/tmp")
            return
        }

        // 面向说话自测：真录音器换成一个 wav，其余全走真实路径，看会不会发出去。
        if let index = arguments.firstIndex(of: "--face-test") {
            runFaceTest(wav: arguments[safe: index + 1] ?? "")
            return
        }

        // 粘回自家窗口的自测：2026-08-04 那次崩溃的回归守卫。
        if arguments.contains("--self-paste-test") {
            runSelfPasteTest()
            return
        }

        // 录音自测：录 N 秒，落成 WAV，把提交策略的裁决一并打出来。
        if let index = arguments.firstIndex(of: "--record-test") {
            let seconds = Double(arguments[safe: index + 1] ?? "") ?? 3
            runRecordTest(seconds: seconds)
            return
        }

        // 本地转写自测：喂一个 WAV 进去，把模型下载 → 加载 → 转写 → 规则润色整条走完。
        if let index = arguments.firstIndex(of: "--transcribe-test") {
            runTranscribeTest(path: arguments[safe: index + 1] ?? "")
            return
        }

        // 全链路自测：右⌥ 按住 → 外放播一段语音 → 松开 → 转写 → 粘回文本编辑。
        if let index = arguments.firstIndex(of: "--loop-test") {
            runLoopTest(wav: arguments[safe: index + 1] ?? "", file: arguments[safe: index + 2] ?? "")
            return
        }

        // 模型下载自测：走 ModelCatalog 的完整流程。
        if let index = arguments.firstIndex(of: "--model-download-test") {
            runModelDownloadTest(id: arguments[safe: index + 1] ?? "")
            return
        }

        // 菜单自测：把托盘菜单（含模型子菜单）的实际结构打出来。
        if arguments.contains("--menu-dump") {
            // 和点开时一样重建一遍。
            if let menu = statusItem?.menu { menuNeedsUpdate(menu) }
            selfTest = true
            emit("托盘菜单：")
            for item in statusItem?.menu?.items ?? [] {
                emit("  \(item.isSeparatorItem ? "──────" : item.title)\(item.state == .on ? " ✓" : "")")
                for sub in item.submenu?.items ?? [] {
                    let mark = sub.state == .on ? "●" : (sub.isSeparatorItem ? " " : "○")
                    emit("    \(mark) \(sub.isSeparatorItem ? "──────" : sub.title)"
                         + (sub.isEnabled ? "" : "（不可用）"))
                }
            }
            Log.flush()
            exit(0)
        }

        // 粘贴自测：往当前前台窗口插一段带标记的文字，再用 AX 读回来核对。
        if arguments.contains("--paste-test") {
            runPasteTest()
            return
        }

        // 自动粘贴自测：剪贴板存/还原、目标退出/无目标/开关关闭的降级、焦点归还。
        if arguments.contains("--autopaste-test") {
            runAutoPasteTest()
            return
        }

        // 热键自测：合成一次真实的右 ⌥ 按住并松开，走完整条
        // CGEventPost → HID tap → 匹配器 → 录音 的链路。
        if arguments.contains("--hotkey-selftest") {
            runHotkeySelfTest()
            return
        }

        // 切换录音自测：合成 右⌥+Space 两次，验「按一下起录、再按一下停」，
        // 以及推杆那截副产物录音被丢掉、松开 ⌥ 不会误停长录。
        if arguments.contains("--toggle-selftest") {
            runToggleSelfTest()
            return
        }

        // 首启，**或者**老用户的辅助功能授权被撤销了 —— 两种情况都弹引导。
        if !store.settings.hasCompletedOnboarding || !permissions.isGranted(.accessibility) {
            showOnboarding()
        }

        startHotkeys()
        startFacing()
        models.resumePending()

        // 预热本地模型：第一次按住说话不该等几秒的 CoreML 编译。
        // 权重没下过就跳过 —— 静默拉 1.5 GB 是不能接受的。
        let modelID = store.settings.selectedLocalModelId
        if let model = LocalModels.definition(id: modelID),
           LocalTranscriber.isDownloaded(model) {
            Task { [transcriber] in await transcriber.prewarm(modelID: modelID) }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if faceOwnsRecorder { recorder.cancel() }
        hotkeys?.stop()
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }
    // MARK: - 菜单栏

    /// 看不见、但少不得的「编辑」菜单。
    ///
    /// ⌘V / ⌘C / ⌘X / ⌘A 不是输入框自己认的，是主菜单里的快捷键把它们变成
    /// `paste:` 之类的动作。只有菜单栏图标的 App 没有主菜单，于是设置窗里的
    /// key 怎么按 ⌘V 都粘不进去，只能右键。
    private func installEditMenu() {
        let edit = NSMenu(title: L("编辑"))
        edit.addItem(withTitle: L("撤销"), action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: L("重做"), action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: L("剪切"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: L("拷贝"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: L("粘贴"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: L("全选"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(withTitle: L("关闭窗口"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let main = NSMenu()
        main.addItem(withTitle: L("落音"), action: nil, keyEquivalent: "").submenu = NSMenu()
        main.addItem(withTitle: L("编辑"), action: nil, keyEquivalent: "").submenu = edit
        NSApp.mainMenu = main
    }

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            // 品牌字形（与 Tauri 版同一张 tray-icon）。
            // 必须是 template 才能跟随菜单栏色并自动适配明暗。
            let image = NSImage(named: "StatusIcon")
                ?? NSImage(systemSymbolName: "drop.fill", accessibilityDescription: "Inkfall")
            image?.isTemplate = true
            image?.accessibilityDescription = "Inkfall"
            button.image = image
        }

        let menu = NSMenu()
        menu.delegate = self
        // 自己决定哪几行能点。
        menu.autoenablesItems = false
        item.menu = menu
        statusItem = item
        rebuildMenu(menu)
        watchPermissions()
    }

    /// 缺权限时菜单栏图标上的那个黄点。图标本身是 template，跟着菜单栏变色，点只能另外画。
    private let statusDot: NSView = {
        let dot = NSView(frame: NSRect(x: 0, y: 0, width: 7, height: 7))
        dot.wantsLayer = true
        dot.layer?.backgroundColor = NSColor(srgbRed: 0xF0 / 255, green: 0xB0 / 255, blue: 0x4A / 255, alpha: 1).cgColor
        dot.layer?.cornerRadius = 3.5
        return dot
    }()

    private func watchPermissions() {
        let ready = withObservationTracking { permissions.requiredSatisfied } onChange: {
            Task { @MainActor in AppDelegate.shared?.watchPermissions() }
        }
        guard let button = statusItem?.button else { return }
        button.toolTip = ready ? "Inkfall" : L("Inkfall：\(missingPermission.0)")
        guard !ready else { return statusDot.removeFromSuperview() }
        statusDot.setFrameOrigin(NSPoint(x: button.bounds.maxX - 9, y: button.isFlipped ? button.bounds.maxY - 10 : 3))
        statusDot.autoresizingMask = [.minXMargin]
        button.addSubview(statusDot)
    }

    private var missingPermission: (String, String) {
        permissions.isGranted(.accessibility) ? (L("还差麦克风权限"), L("录不了音，点这里打开"))
                                              : (L("还差辅助功能权限"), L("快捷键没有反应，点这里打开"))
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        permissions.refresh()
        rebuildMenu(menu)
    }

    private func rebuildMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ note: String? = nil, _ action: Selector?, key: String = "") -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self
            item.isEnabled = action != nil
            if let note {
                if #available(macOS 14.4, *) { item.subtitle = note } else { item.title = L("\(title)：\(note)") }
            }
            menu.addItem(item)
            return item
        }
        /// 只是告诉用户该按什么，点不了。
        func shortcut(_ title: String, _ shortcut: Shortcut) {
            let style = NSMutableParagraphStyle()
            style.tabStops = [NSTextTab(textAlignment: .right, location: 210)]
            add(title, nil, nil).attributedTitle = NSAttributedString(
                string: "\(title)\t\(shortcut.compactLabel)",
                attributes: [.font: NSFont.menuFont(ofSize: 0), .paragraphStyle: style,
                             .foregroundColor: NSColor.secondaryLabelColor])
        }

        if permissions.requiredSatisfied {
            shortcut(L("按住说话"), store.shortcuts.overlayHold)
            shortcut(L("切换录音"), store.shortcuts.toggleRecording)
        } else {
            let (title, note) = missingPermission
            add(title, note, #selector(showPermissions)).image = NSImage(systemSymbolName: "exclamationmark.triangle.fill",
                                                                         accessibilityDescription: L("需要处理"))
        }
        menu.addItem(.separator())
        // 实验功能：在设置里打开了才出现，在这里可以随手关掉。
        if store.settings.faceToTalkEnabled {
            let status = head.offset.map { L("\(head.summary)，偏了 \(abs($0))°") } ?? head.summary
            add(L("面向说话（实验）"), status, #selector(turnOffFacing)).state = .on
            if head.state != .lost { _ = add(L("我现在正对着 Mac"), nil, #selector(calibrateFacing)) }
            menu.addItem(.separator())
        }
        _ = add(L("设置…"), nil, #selector(showSettings), key: ",")
        _ = add(L("退出 Inkfall"), nil, #selector(quit), key: "q")
    }

    @objc private func turnOffFacing() {
        store.settings.faceToTalkEnabled = false
        store.save()
    }

    @objc private func calibrateFacing() { head.calibrate() }
    @objc private func showPermissions() { hub.show(page: .permissions) }
    @objc private func showSettings() { hub.show() }

    // MARK: - 界面取证

    /// 把设置窗的一页（或 `onboarding1`…`3`）画成 PNG。
    private func runPageShot(page: String, path: String) {
        store.readOnly = true
        let arguments = ProcessInfo.processInfo.arguments
        // 只画图，不去抢用户正在用的窗口的焦点。
        NSApp.setActivationPolicy(.prohibited)
        if arguments.contains("--light") { NSApp.appearance = NSAppearance(named: .aqua) }
        if arguments.contains("--dark") { NSApp.appearance = NSAppearance(named: .darkAqua) }
        if let raw = arguments.firstIndex(of: "--mode").flatMap({ arguments[safe: $0 + 1] }),
           let mode = TranscriptionMode(rawValue: raw) { store.settings.transcriptionMode = mode }
        if let raw = arguments.firstIndex(of: "--preset").flatMap({ arguments[safe: $0 + 1] }),
           let preset = PostProcessingPreset(rawValue: raw) { store.settings.postProcessingPreset = preset }
        if let raw = arguments.firstIndex(of: "--provider").flatMap({ arguments[safe: $0 + 1] }),
           let provider = CloudProvider(rawValue: raw) { store.settings.postProcessingChoice = provider }
        KeyEntry.opensField = arguments.contains("--key-field")
        if page.hasPrefix("onboarding") {
            showOnboarding(step: OnboardingView.Step(rawValue: (Int(page.suffix(1)) ?? 1) - 1) ?? .permissions)
        } else {
            hub.show(page: SettingsStep(rawValue: page) ?? .speak)
        }
        // 窗口开着时再换语言，和在侧栏里选是同一条路。
        if let raw = arguments.firstIndex(of: "--language").flatMap({ arguments[safe: $0 + 1] }),
           let language = AppLanguage(rawValue: raw) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [self] in store.settings.appLanguage = language }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [self] in
            guard let view = onboardingWindow?.contentView ?? hub.debugContentView else { exit(1) }
            exit(Self.draw(view, to: path) ? 0 : 1)
        }
    }

    /// 在进程内画，锁着屏也能用。
    ///
    /// ⚠️ `cacheDisplay` 画不出贴着标题栏的 ScrollView（只有一片白），所以它的内容单独画一遍叠上去。
    private static func draw(_ view: NSView, to path: String) -> Bool {
        func cache(_ view: NSView) -> NSBitmapImageRep? {
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
            view.cacheDisplay(in: view.bounds, to: rep)
            return rep
        }
        func scrolls(_ view: NSView) -> [NSScrollView] {
            (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrolls)
        }
        guard let base = cache(view) else { return false }
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(base)
        let canvas = NSImage(size: view.bounds.size, flipped: false) { rect in
            image.draw(in: rect)
            for scroll in scrolls(view) where scroll.bounds.height > 300 {
                guard let document = scroll.documentView, let rep = cache(document) else { continue }
                func place(_ r: NSRect) -> NSRect {
                    view.isFlipped ? NSRect(x: r.minX, y: rect.height - r.maxY, width: r.width, height: r.height) : r
                }
                let frame = place(view.convert(scroll.bounds, from: scroll))
                view.effectiveAppearance.performAsCurrentDrawingAppearance { NSColor(Ink.bg).setFill() }
                frame.fill()
                NSGraphicsContext.current?.saveGraphicsState()
                frame.clip()
                // 直接画 rep 会把透明的地方也盖上去，套一层 NSImage 才是叠加。
                let content = NSImage(size: document.bounds.size)
                content.addRepresentation(rep)
                content.draw(in: place(view.convert(document.bounds, from: document)))
                NSGraphicsContext.current?.restoreGraphicsState()
            }
            return true
        }
        guard let tiff = canvas.tiffRepresentation, let out = NSBitmapImageRep(data: tiff) else { return false }
        return (try? out.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))) != nil
    }

    /// 改键的整条路：事件进队列 → 本地监听 → 录制器 → 换上去。事件只发给自己，也不写盘。
    private func runRebindTest() {
        store.readOnly = true
        store.shortcuts = ShortcutsConfig()
        let before = store.shortcuts
        var suspended: [Bool] = []
        var applied: [ShortcutsConfig] = []
        capture.suspend = { suspended.append($0) }
        capture.apply = { applied.append($0) }

        func post(_ type: NSEvent.EventType, _ keycode: UInt16, _ flags: UInt64, _ text: String = "") {
            guard let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: .init(rawValue: UInt(flags)),
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: keycode) else { return }
            NSApp.postEvent(event, atStart: false)
        }
        // 左 ⌃ = 59（0x40000 | 设备位 0x1），左 ⌘ = 55（0x100000 | 0x8），D = 2。
        let control: UInt64 = 0x40001, command: UInt64 = 0x100008
        Task { @MainActor in
            var ok = true
            func check(_ pass: Bool, _ what: String) {
                ok = ok && pass
                FileHandle.standardError.write(Data("\(pass ? "✅" : "❌") \(what)\n".utf8))
            }
            func settle() async { try? await Task.sleep(for: .milliseconds(300)) }

            capture.start(.hold)
            post(.flagsChanged, 59, control); post(.flagsChanged, 55, control | command)
            post(.flagsChanged, 55, control); post(.flagsChanged, 59, 0)
            await settle()
            check(applied.last?.overlayHold != before.overlayHold && capture.slot == nil,
                  "按住说话录成 \(store.shortcuts.overlayHold.compactLabel)")
            check(suspended == [true, false], "录的时候停了全局快捷键，录完恢复")

            capture.start(.toggle)
            post(.flagsChanged, 59, control); post(.keyDown, 2, control, "d")
            post(.keyUp, 2, control, "d"); post(.flagsChanged, 59, 0)
            await settle()
            check(applied.last?.toggleRecording != before.toggleRecording && capture.slot == nil,
                  "切换录音录成 \(store.shortcuts.toggleRecording.compactLabel)")

            let kept = store.shortcuts
            capture.start(.toggle)
            post(.keyDown, 2, 0, "d"); post(.keyUp, 2, 0, "d")
            await settle()
            check(capture.slot == .toggle && capture.message != nil && store.shortcuts == kept,
                  "单个字母不收：\(capture.message?.text ?? "")")
            post(.keyDown, 53, 0, "\u{1b}")
            await settle()
            check(capture.slot == nil && store.shortcuts == kept && suspended.last == false, "Esc 取消，原来的键不变")
            exit(ok ? 0 : 1)
        }
    }

    /// 刘海的每种状态各画一张。真机上它一闪而过，而且是 click-through 的，没法慢慢看。
    private func runNotchShot(directory: String) {
        let states: [(String, OverlayNotice, String)] = [
            ("waiting", .init(.waiting), ""), ("recording", .init(.recording), "0:07"), ("long", .init(.recording), "12:40"),
            ("transcribing", .init(.transcribing), OverlayNotice.transcribing), ("processing", .init(.processing), OverlayNotice.processing),
            ("success", .pasted(.inserted, appName: "WTome"), ""),
            ("sent", .pasted(.inserted, appName: "WTome", sending: .send), "↵"),
            ("short", .init(.cancelled, L("太短了，没录上")), ""),
            ("closed", .pasted(.targetClosed, appName: "Xcode"), ""),
            ("unsent", .pasted(.inserted, appName: L("终端"), sending: .unreadable), ""),
            ("fallback", .pasted(.inserted, appName: "WTome", remark: L("还没配 Groq 的 key，用本机转写的")), ""),
            ("failed", .init(.error, L("没转成文字"), detail: L("Groq 401：Invalid API Key。这个 key 可能已经停用了，换一个再试")), ""),
        ]
        var failed = false
        for flat in [false, true] {
            for (name, notice, trailing) in states {
                let model = NotchModel()
                model.topInset = flat ? 0 : 32
                model.notchWidth = flat ? 0 : OverlayGeometry.estimatedNotchWidth
                (model.state, model.trailing, model.line, model.detail) = (notice.state, trailing, notice.line, notice.detail)
                model.level = 0.5
                model.visible = true
                let host = NSHostingView(rootView: NotchOverlayView(model: model)
                    .background(Color(hex: 0x5B6C86, dark: 0x5B6C86)))
                host.frame = NSRect(x: 0, y: 0, width: OverlayGeometry.canvasWidth,
                                    height: OverlayGeometry.canvasHeight(topInset: model.topInset))
                host.layoutSubtreeIfNeeded()
                let path = "\(directory)/notch-\(flat ? "flat-" : "")\(name).png"
                if !Self.draw(host, to: path) { failed = true }
            }
        }
        exit(failed ? 1 : 0)
    }

    /// 录一段真实音频并把结果打到 stderr。
    private func runRecordTest(seconds: Double) {
        guard recorder.microphoneAuthorized else {
            emit("麦克风未授权 —— 先在引导里授权（或系统设置 → 隐私 → 麦克风）")
            recorder.requestMicrophoneAccess { granted in
                emit("请求结果 granted=\(granted)；授权后重跑本命令")
                exit(granted ? 0 : 1)
            }
            return
        }

        if let device = AudioDevices.builtInInput() {
            emit("绑定设备：\(AudioDevices.name(device))（内置）")
        } else if let device = AudioDevices.defaultInput() {
            emit("⚠️ 没有内置麦克风，回落默认输入：\(AudioDevices.name(device))")
        }
        AudioDevices.boostInputVolume(targetPercent: 80)

        do {
            try recorder.start()
        } catch {
            emit("start 失败：\(error)")
            exit(1)
        }
        emit("录音中 \(seconds)s…（说点什么）")

        // 中途采一次电平，确认回调真的在跑而不是只有一个空的 WAV 头。
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds / 2) { [self] in
            emit(String(format: "中途 level=%.4f 段峰值=%.4f 已录=%.2fs",
                        recorder.level, recorder.takePeak, recorder.takeDurationSeconds))
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [self] in
            do {
                let audio = try recorder.stop()
                let path = "/tmp/inkfall-record-test.wav"
                try audio.data.write(to: URL(fileURLWithPath: path))
                let info = WAV.parse(audio.data)
                let verdict = RecordingSubmissionPolicy.default.verdict(for: audio)
                emit("停止：bytes=\(audio.data.count) durationMs=\(audio.durationMs)")
                emit("WAV：rate=\(info?.sampleRate ?? 0) channels=\(info?.channels ?? 0) "
                     + "pcmBytes=\(info?.dataRange.count ?? 0)")
                emit("提交裁决：\(verdict.rawValue)")
                emit("已写入 \(path)")
                exit(0)
            } catch {
                emit("stop 失败：\(error)")
                exit(1)
            }
        }
    }

    /// 全链路自测。
    private func runLoopTest(wav: String, file: String) {
        selfTest = true
        guard AXIsProcessTrusted(), recorder.microphoneAuthorized else {
            emit("缺权限：辅助功能=\(AXIsProcessTrusted()) 麦克风=\(recorder.microphoneAuthorized)")
            Log.flush()
            exit(1)
        }
        startHotkeys()
        guard hotkeys != nil else {
            emit("tap 建立失败")
            Log.flush()
            exit(1)
        }

        DispatchQueue.global(qos: .userInitiated).async {
            NSWorkspace.shared.runningApplications
                .first { $0.bundleIdentifier == "com.apple.TextEdit" }?
                .activate(options: .activateAllWindows)
            Thread.sleep(forTimeInterval: 1.5)

            emit("→ 右⌥ 按下")
            Self.postRightOption(down: true)
            Thread.sleep(forTimeInterval: 0.5)

            // 外放播语音，让内置麦克风真的收一遍 —— 直接喂 WAV 就绕过了
            // AUHAL 采集这一段，等于没测。
            let player = Process()
            player.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
            player.arguments = [wav]
            try? player.run()
            player.waitUntilExit()

            Thread.sleep(forTimeInterval: 0.4)
            emit("→ 右⌥ 松开")
            Self.postRightOption(down: false)
            Thread.sleep(forTimeInterval: 1.0)

            // 系统输出接在蓝牙耳机上时，内置麦克风收不到外放，这一遍必然判静音。
            // 那就把同一段已知音频直接送进「转写 → 润色 → 三层插入」，
            // 至少让后半条链路是被真实驱动的。
            // （AUHAL 采集本身另有 `--record-test` 单独验证。）
            // 等转写 + 粘贴走完。分离开着时要多给一档。
            Thread.sleep(forTimeInterval: 20)
            NSWorkspace.shared.runningApplications
                .first { $0.bundleIdentifier == "com.apple.TextEdit" }?.activate()
            Thread.sleep(forTimeInterval: 0.4)
            MacAutomation.sendKey(1, command: true)   // ⌘S
            Thread.sleep(forTimeInterval: 1.2)

            let text = (try? String(contentsOfFile: file, encoding: .utf8)) ?? ""
            emit("文件内容：\(text)")
            let ok = text.trimmingCharacters(in: .whitespacesAndNewlines).count >= 6
            emit(ok ? "✅ 录音 → 本地转写 → 粘贴 全链路通" : "❌ 目标窗口里没有转写文字")
            Log.flush()
            exit(ok ? 0 : 1)
        }
    }

    /// 粘贴自测：先测「目标已在前台」的零激活路径，再测跨 App 路径。
    private func runPasteTest() {
        selfTest = true
        guard AXIsProcessTrusted() else {
            emit("未授权辅助功能")
            Log.flush()
            exit(1)
        }
        // 等前台稳定：`open` 拉起本进程时前台可能正在切换。
        // 整段跑在后台队列上 —— 主线程一堵，被测的路径就跟真实调用不一样了。
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 1.0) {
            // 自己把被测 App 拉到前台，别指望脚本调用时它还在 —— 上一次跑
            // 就因为别的 App 抢了焦点，把标记插进了无关窗口。
            NSWorkspace.shared.runningApplications
                .first { $0.bundleIdentifier == "com.apple.TextEdit" }?
                .activate(options: .activateAllWindows)
            Thread.sleep(forTimeInterval: 1.5)

            guard let target = PasteTarget.current() else {
                emit("抓不到前台 App")
                Log.flush()
                exit(1)
            }
            emit("目标：\(target.appName) pid=\(target.processID) "
                 + "窗口引用=\(target.window != nil) 前台=\(target.isFrontmost)")
            guard target.bundleID == "com.apple.TextEdit" else {
                emit("前台不是文本编辑，测不了 —— 先把它打开并置前")
                Log.flush()
                exit(1)
            }

            let markerA = "落音甲\(Int.random(in: 1000...9999))"
            let routeA = MacAutomation.insert(markerA, into: target)
            emit("① 目标在前台：route=\(routeA.route?.rawValue ?? "无") "
                 + "outcome=\(routeA.outcome.rawValue)")

            // 切走再插一次，走跨 App 的 B1/B2。
            NSWorkspace.shared.runningApplications
                .first { $0.bundleIdentifier == "com.apple.finder" }?.activate()
            Thread.sleep(forTimeInterval: 0.8)
            let markerB = "落音乙\(Int.random(in: 1000...9999))"
            let routeB = MacAutomation.insert(markerB, into: target)
            emit("② 跨 App：route=\(routeB.route?.rawValue ?? "无") "
                 + "outcome=\(routeB.outcome.rawValue)")

            // 存盘再从磁盘读 —— AX 读回会摸到窗口标题之类的邻近元素，
            // 不是可信的地面真相。
            NSRunningApplication(processIdentifier: target.processID)?.activate()
            Thread.sleep(forTimeInterval: 0.4)
            MacAutomation.sendKey(1, command: true)   // ⌘S
            Thread.sleep(forTimeInterval: 1.2)
            let path = ProcessInfo.processInfo.arguments.last ?? ""
            let readBack = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
            emit("文件内容：\(readBack.suffix(80))")
            let okA = readBack.contains(markerA)
            let okB = readBack.contains(markerB)
            emit("标记甲=\(okA) 标记乙=\(okB)")
            emit(okA && okB ? "✅ 粘贴链路通" : "❌ 有标记没落进目标窗口")
            Log.flush()
            exit(okA && okB ? 0 : 1)
        }
    }

    /// 自动粘贴自测：把**能程序化取证**的那几条挨个跑一遍。
    ///
    /// `--paste-test` 证的是「文字落进了目标窗口」。这一条证的是它证不了的部分：
    /// 剪贴板有没有被还原（A20）、目标退出/没有目标/没授权时会不会降级、
    /// 跨 App 粘完焦点有没有还回去。三层路线的**选择**逻辑在 InkfallCore 有单测，
    /// 这里跑的是接上真实系统调用之后的行为。
    private func runAutoPasteTest() {
        selfTest = true
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 1.0) {
            var failures: [String] = []
            func check(_ ok: Bool, _ what: String) {
                emit((ok ? "  ✓ " : "  ✗ ") + what)
                if !ok { failures.append(what) }
            }
            let pasteboard = NSPasteboard.general
            // 这个自测会反复改剪贴板 —— 跑完必须把用户自己的东西放回去，
            // 不然「验证剪贴板卫生」的自测本身成了破坏剪贴板的那个人。
            let userClipboard = pasteboard.string(forType: .string)
            func finish(_ ok: Bool) -> Never {
                if let userClipboard {
                    pasteboard.clearContents()
                    pasteboard.setString(userClipboard, forType: .string)
                }
                Log.flush()
                exit(ok ? 0 : 1)
            }
            let trusted = AXIsProcessTrusted()
            emit("辅助功能授权=\(trusted)")

            // ——— ① 没有目标：文字必须留在剪贴板上，绝不能凭空消失。
            emit("① 没有目标")
            let sentinel = "哨兵\(Int.random(in: 1000...9999))"
            pasteboard.clearContents()
            pasteboard.setString(sentinel, forType: .string)
            let noTargetText = "落音无目标\(Int.random(in: 1000...9999))"
            let noTarget = MacAutomation.insert(noTargetText, into: nil)
            check(noTarget.outcome == (trusted ? .noTarget : .accessibilityDenied),
                  "outcome=\(noTarget.outcome.rawValue)")
            check(pasteboard.string(forType: .string) == noTargetText,
                  "文字留在了剪贴板上（这一条**不**还原，那正是它的意义）")
            check(!noTarget.landedInTarget, "没被误标成已粘贴")

            // ——— ② 目标已退出：死进程 activate 是空操作，之后那一下 ⌘V
            // 会打进当时恰好在前台的别人窗口。必须在合成按键之前就拦住。
            emit("② 目标已退出（真实的死 pid）")
            let dying = Process()
            dying.executableURL = URL(fileURLWithPath: "/usr/bin/true")
            try? dying.run()
            dying.waitUntilExit()
            let dead = PasteTarget(bundleID: "app.inkfall.gone",
                                   processID: dying.processIdentifier,
                                   appName: "已退出的 App", window: nil)
            check(!dead.isRunning, "pid \(dead.processID) 判定为已退出")
            let deadText = "落音已退出\(Int.random(in: 1000...9999))"
            let deadResult = MacAutomation.insert(deadText, into: dead)
            check(deadResult.outcome == (trusted ? .targetClosed : .accessibilityDenied),
                  "outcome=\(deadResult.outcome.rawValue)")
            check(deadResult.route == .clipboardOnly, "只复制，没有合成任何按键")
            check(pasteboard.string(forType: .string) == deadText, "文字落到了剪贴板")
            let said = OverlayNotice.pasted(deadResult.outcome, appName: dead.appName)
            emit("  提示语：\(said.line ?? "") / \(said.detail ?? "")")

            // ——— ③ 开关关掉：同样只复制。
            emit("③ 自动粘贴开关关闭")
            let offText = "落音关闭\(Int.random(in: 1000...9999))"
            let off = MacAutomation.insert(
                offText, into: nil, options: PasteOptions(autoPasteEnabled: false))
            check(off.outcome == .disabled, "outcome=\(off.outcome.rawValue)（未授权也不该盖过它）")
            check(pasteboard.string(forType: .string) == offText, "文字落到了剪贴板")

            // ——— ④ 补换行。
            let newlineText = "落音换行\(Int.random(in: 1000...9999))"
            _ = MacAutomation.insert(newlineText, into: nil,
                                     options: PasteOptions(appendNewline: true))
            check(pasteboard.string(forType: .string) == newlineText + "\n",
                  "pasteAppendNewline 补上了行尾换行")

            guard trusted else {
                emit("⚠️ 未授权辅助功能：真实 ⌘V 的两条路线跑不了，"
                     + "上面验的是降级行为。授权后重跑本自测。")
                emit(failures.isEmpty ? "✅ 降级路径全部符合预期" : "❌ \(failures.count) 项不符")
                finish(failures.isEmpty)
            }

            // ——— ⑤ 目标在前台：零激活粘贴，粘完剪贴板必须还原（A20）。
            emit("⑤ 目标在前台（TextEdit）")
            // ⚠️ 用 `/usr/bin/open -b` 而不是 `NSRunningApplication.activate()`：
            // 自测跑起来时本 App 是后台的，而 macOS 14 起，非激活 App 发出的
            // activate 会被系统直接忽略 —— 于是被测的「前台」根本没换过。
            Self.activateViaLaunchServices("com.apple.TextEdit")
            Thread.sleep(forTimeInterval: 1.5)
            guard let target = PasteTarget.current(),
                  target.bundleID == "com.apple.TextEdit" else {
                emit("❌ 前台是「\(PasteTarget.current()?.appName ?? "?")」不是文本编辑，"
                     + "后两阶段测不了 —— 先把它打开并置前")
                finish(false)
            }
            pasteboard.clearContents()
            pasteboard.setString(sentinel, forType: .string)
            let inPlace = MacAutomation.insert("落音甲\(Int.random(in: 1000...9999))",
                                               into: target)
            check(inPlace.outcome == .inserted,
                  "outcome=\(inPlace.outcome.rawValue) route=\(inPlace.route?.rawValue ?? "无")")
            check(pasteboard.string(forType: .string) == sentinel,
                  "剪贴板还原成了哨兵「\(sentinel)」")

            // ——— ⑥ 跨 App：粘完剪贴板要还原，焦点要回到粘之前那个 App。
            emit("⑥ 跨 App（前台切到访达）")
            Self.activateViaLaunchServices("com.apple.finder")
            Thread.sleep(forTimeInterval: 1.2)
            let finderPID = MacAutomation.frontmostPID()
            pasteboard.clearContents()
            pasteboard.setString(sentinel, forType: .string)
            let crossApp = MacAutomation.insert("落音乙\(Int.random(in: 1000...9999))",
                                                into: target)
            check(crossApp.landedInTarget,
                  "outcome=\(crossApp.outcome.rawValue) route=\(crossApp.route?.rawValue ?? "无")")
            check(pasteboard.string(forType: .string) == sentinel, "剪贴板还原成了哨兵")
            let back = MacAutomation.frontmostPID()
            check(back == finderPID,
                  "焦点回到了粘之前那个 App（pid \(back.map(String.init) ?? "无") "
                  + "vs \(finderPID.map(String.init) ?? "无")）")

            // ——— ⑦ 逼出 B2（切过去粘再切回来）。访达的焦点元素是文件列表，
            // 不吃 `AXSelectedText` 写入，所以以它为目标就会落到最后那条回落路线 ——
            // 那也是 sleep 最多、最容易把剪贴板还原写错的一条。
            emit("⑦ 回落路线（目标=访达，AX 写入会被拒）")
            Self.activateViaLaunchServices("com.apple.finder")
            Thread.sleep(forTimeInterval: 1.2)
            let finderTarget = PasteTarget.current()
            Self.activateViaLaunchServices("com.apple.TextEdit")
            Thread.sleep(forTimeInterval: 1.2)
            let textEditPID = MacAutomation.frontmostPID()
            pasteboard.clearContents()
            pasteboard.setString(sentinel, forType: .string)
            let fallback = MacAutomation.insert("落音丙\(Int.random(in: 1000...9999))",
                                                into: finderTarget)
            emit("  route=\(fallback.route?.rawValue ?? "无") "
                 + "outcome=\(fallback.outcome.rawValue)")
            check(fallback.route == .activateAndPaste,
                  "走到了 activateAndPaste（访达拒绝 AX 写入）")
            check(pasteboard.string(forType: .string) == sentinel, "剪贴板还原成了哨兵")
            check(MacAutomation.frontmostPID() == textEditPID, "焦点还给了粘之前的文本编辑")

            emit(failures.isEmpty ? "✅ 自动粘贴全部符合预期"
                                  : "❌ \(failures.count) 项不符：\(failures.joined(separator: "；"))")
            finish(failures.isEmpty)
        }
    }

    /// 把某个 App 拉到前台。只给自测用。
    private static func activateViaLaunchServices(_ bundleID: String) {
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = ["-b", bundleID]
        try? open.run()
        open.waitUntilExit()
    }

    /// 读回焦点元素的全文，用来核对刚插进去的标记确实到了目标 App。
    private static func readFocusedText(pid: pid_t) -> String? {
        let app = AXUIElementCreateApplication(pid)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            app, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
            let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            focused as! AXUIElement, kAXValueAttribute as CFString, &value) == .success
        else { return nil }
        return value as? String
    }

    /// 本地转写自测。
    private func runTranscribeTest(path: String) {
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: url.path) else {
            emit("找不到音频：\(path)")
            Log.flush()
            exit(1)
        }
        let id = store.settings.selectedLocalModelId
        guard let model = LocalModels.definition(id: id) else {
            emit("未知模型 \(id)")
            Log.flush()
            exit(1)
        }
        emit("模型 \(model.name)（\(model.variant)，\(model.sizeLabel)）"
             + " 已下载=\(LocalTranscriber.isDownloaded(model))")
        emit("权重目录 \(LocalTranscriber.modelRoot.path)")

        Task { [transcriber] in
            let started = Date()
            do {
                let request = LocalTranscriber.Request(
                    wavURL: url, modelID: id,
                    language: TranscriptionLanguagePolicy(settings: store.settings).requested(),
                    replacements: ProcessInfo.processInfo.arguments.contains("--no-vocab")
                        ? [:] : store.settings.transcriptionReplacements)
                // 连跑三遍：第一遍含模型加载，后两遍才是常驻时的真实延迟。
                // 同时也是回归 —— 同一个实例上重复转写必须每次都出同样的文字。
                var texts: [String] = []
                for round in 1...3 {
                    let r = try await transcriber.transcribe(request)
                    texts.append(r.text)
                    emit(String(format: "第 %d 遍 %.2fs lang=%@ → 「%@」",
                                round, round == 1 ? Date().timeIntervalSince(started) : r.elapsed,
                                r.language ?? "?", r.text))
                }
                emit("润色：\(BasicPolisher.polish(texts[0]))")
                let stable = Set(texts).count == 1
                emit(stable ? "✅ 本地转写通（三遍一致）" : "❌ 重复转写结果不一致")
                Log.flush()
                exit(stable ? 0 : 1)
            } catch {
                emit("❌ 失败：\(error)")
                Log.flush()
                exit(1)
            }
        }
    }

    /// 合成一次右 ⌥ 按住 1.5 秒再松开，验证整条热键链路。
    private func runHotkeySelfTest() {
        selfTest = true
        guard AXIsProcessTrusted() else {
            // 顺手把自己登记进辅助功能列表并把面板打开 —— 否则用户在列表里
            // 根本找不到这个 App，只能手动拖二进制进去。
            permissions.request(.accessibility)
            emit("未授权辅助功能 —— 已打开系统设置，勾选「落音 Inkfall」后重跑本命令")
            exit(1)
        }
        startHotkeys()
        guard let monitor = hotkeys else {
            emit("tap 建立失败")
            exit(1)
        }
        emit("tap 已启用 enabled=\(monitor.isEnabled) 绑定=\(store.effectiveShortcuts.overlayHold.displayLabel)")

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [self] in
            emit("→ 合成 右⌥ 按下")
            Self.postRightOption(down: true)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [self] in
            emit("按住中：录音=\(recorder.isRecording) 刘海可见=\(notch.isVisible) "
                 + String(format: "已录=%.2fs", recorder.takeDurationSeconds))
            emit("  \(notch.debugSummary)")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.9) { [self] in
            emit("→ 合成 右⌥ 松开")
            Self.postRightOption(down: false)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) { [self] in
            emit("松开后：录音=\(recorder.isRecording) 刘海可见=\(notch.isVisible) "
                 + notch.debugSummary)
            emit("收到事件：\(selfTestEvents.map(String.init(describing:)).joined(separator: " → "))")
            let ok = selfTestEvents.contains(.overlayHoldPressed)
                && selfTestEvents.contains(.overlayHoldReleased)
            emit(ok ? "✅ 热键链路通" : "❌ 事件不完整")
            Log.flush()
            exit(ok ? 0 : 1)
        }
    }

    /// ⌥Space 切换录音的回归自测。
    ///
    /// 盯的是这个：右⌥ 按下时 matcher 必然先发一次 `.overlayHoldPressed`，
    /// `beginHold()` 已经起录；Space 随后才到。松开右⌥ 的 `.overlayHoldReleased`
    /// 不能把切换录音的录音器停掉 —— 所以断言的是**松开 ⌥ 若干秒之后录音器
    /// 还活着、计时还在走**；再按一次之后录音器必须停。
    private func runToggleSelfTest() {
        selfTest = true
        store.readOnly = true
        guard AXIsProcessTrusted() else {
            permissions.request(.accessibility)
            emit("未授权辅助功能 —— 已打开系统设置，勾选「落音 Inkfall」后重跑本命令")
            exit(1)
        }
        startHotkeys()
        guard hotkeys != nil else {
            emit("tap 建立失败")
            exit(1)
        }
        emit("绑定：toggle=\(store.effectiveShortcuts.toggleRecording.displayLabel)")

        func chord(_ label: String) {
            emit("→ 合成 \(label)：右⌥ 按下 · Space 按下/松开 · 右⌥ 松开")
            Self.postRightOption(down: true)
            Thread.sleep(forTimeInterval: 0.08)
            Self.postSpace(down: true)
            Thread.sleep(forTimeInterval: 0.05)
            Self.postSpace(down: false)
            Thread.sleep(forTimeInterval: 0.08)
            Self.postRightOption(down: false)
        }
        var failures: [String] = []
        func check(_ ok: Bool, _ what: String) {
            emit((ok ? "  ✓ " : "  ✗ ") + what)
            if !ok { failures.append(what) }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { chord("第一次") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [self] in
            emit("松开 ⌥ 两秒后：录音=\(recorder.isRecording) toggle=\(toggleOwnsRecorder) "
                 + "hold=\(holdOwnsRecorder) "
                 + String(format: "已录=%.2fs", recorder.takeDurationSeconds)
                 + " \(notch.debugSummary)")
            check(recorder.isRecording, "第一次按下后录音器在跑")
            check(toggleOwnsRecorder && !holdOwnsRecorder, "录音器归切换录音，不归推杆")
            check(recorder.takeDurationSeconds > 1.5, "松开 ⌥ 没有把长录停掉")
            check(notch.model.state == .recording && notch.model.trailing.hasPrefix("0:0"), "刘海显示切换录音的计时")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) { chord("第二次") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.4) { [self] in
            emit("第二次之后：录音=\(recorder.isRecording) toggle=\(toggleOwnsRecorder) "
                 + notch.debugSummary)
            check(!recorder.isRecording, "第二次按下后录音器停了")
            check(!toggleOwnsRecorder, "切换状态已清")
            let toggles = selfTestEvents.filter { $0 == .toggleRecordingPressed }.count
            check(toggles == 2, "收到两次 toggleRecordingPressed（实际 \(toggles)）")
            emit("收到事件：\(selfTestEvents.map(String.init(describing:)).joined(separator: " → "))")
            emit(failures.isEmpty ? "✅ 切换录音链路通" : "❌ \(failures.count) 项不通过")
            Log.flush()
            exit(failures.isEmpty ? 0 : 1)
        }
    }

    private static func postSpace(down: Bool) {
        let source = CGEventSource(stateID: .hidSystemState)
        guard let event = CGEvent(keyboardEventSource: source,
                                  virtualKey: 49, keyDown: down) else { return }
        // 右⌥ 还按着，所以 alternate 位（共享位 + 设备位）必须带上，
        // 否则 matcher 眼里这就是一个裸 Space。
        event.flags = CGEventFlags(rawValue: HotkeyMask.alternate | HotkeyMask.rightOptionDevice)
        event.post(tap: .cghidEventTap)
    }

    /// 合成一个右 ⌥ 的 flagsChanged。修饰键没有 keyDown/keyUp 事件，
    /// 只能造一个键盘事件再改成 flagsChanged。
    private static func postRightOption(down: Bool) {
        let source = CGEventSource(stateID: .hidSystemState)
        guard let event = CGEvent(keyboardEventSource: source,
                                  virtualKey: 61, keyDown: down) else { return }
        event.type = .flagsChanged
        event.flags = down
            ? CGEventFlags(rawValue: HotkeyMask.alternate | HotkeyMask.rightOptionDevice)
            : CGEventFlags(rawValue: 0)
        event.post(tap: .cghidEventTap)
    }

    private func runModelDownloadTest(id: String) {
        selfTest = true
        guard let model = LocalModels.definition(id: id) else {
            emit("未知模型 \(id)")
            Log.flush()
            exit(1)
        }
        // 先删干净，否则测的是「已经下过」而不是下载本身。
        models.delete(id)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [self] in
            emit("起始状态：已下载=\(models.entries.first { $0.id == id }?.downloaded ?? true)")
            models.download(id)
            emit("busy=\(models.busy ?? "无")")
            pollDownload(id: id, model: model, ticks: 0)
        }
    }

    private func pollDownload(id: String, model: LocalModelDefinition, ticks: Int) {
        guard ticks < 120 else {
            emit("❌ 超时")
            Log.flush()
            exit(1)
        }
        let entry = models.entries.first { $0.id == id }
        if let progress = entry?.progress {
            if ticks % 4 == 0 { emit(String(format: "进度 %.0f%%", progress * 100)) }
        } else if models.busy == nil, ticks > 0 {
            let done = entry?.downloaded ?? false
            emit("完成：已下载=\(done) 体积=\(entry?.sizeText ?? "?") "
                 + "错误=\(models.lastError ?? "无")")
            emit(done ? "✅ 模型下载流程通" : "❌ 下载后状态没刷新成已下载")
            Log.flush()
            exit(done ? 0 : 1)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [self] in
            pollDownload(id: id, model: model, ticks: ticks + 1)
        }
    }

    @objc private func quit() {
        // 隐私规则：录音绝不能活过 App。真正的录音器接上之后，
        // 这里要同步释放麦克风再退出。
        NSApp.terminate(nil)
    }

    // MARK: - 全局热键

    private func startHotkeys() {
        guard hotkeys == nil else { return }

        let monitor = HotkeyMonitor(shortcuts: store.effectiveShortcuts) { events in
            // HotkeyMonitor 保证这个闭包已经 async 回了主队列。
            MainActor.assumeIsolated { AppDelegate.shared?.handle(events) }
        }
        guard monitor.start() else {
            // 用户多半正在系统设置里勾选。授权成功没有任何通知，只能轮询。
            watchForAccessibility()
            return
        }
        hotkeys = monitor
        accessibilityWatch?.invalidate()
        accessibilityWatch = nil
        Log.write("hotkey: 已接管 \(store.effectiveShortcuts.overlayHold.displayLabel)")
    }

    private func watchForAccessibility() {
        guard accessibilityWatch == nil else { return }
        accessibilityWatch = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            Task { @MainActor in
                guard AXIsProcessTrusted() else { return }
                AppDelegate.shared?.permissions.refresh()
                AppDelegate.shared?.startHotkeys()
            }
        }
    }

    private func handle(_ events: [HotkeyEvent]) {
        if selfTest {
            selfTestEvents += events
            for event in events { emit("   ← \(event)") }
        }
        for event in events { apply(event) }
    }

    private func apply(_ event: HotkeyEvent) {
        switch event {
        case .overlayHoldPressed:
            beginHold()

        case .overlayHoldReleased:
            endHold()

        // ⌥Space：按一下开始长录音，再按一下停止并转写。
        case .toggleRecordingPressed:
            // ⌥ 按下的那一刻已经起了一截「按住说话」，那是组合键的副产物
            // 而不是说话内容。先把它丢掉，再接管录音器。
            abortSpuriousHold()
            if toggleOwnsRecorder {
                endToggle()
            } else {
                beginToggle()
            }
        }
    }

    /// 右⌥ 组合键被识别出来了：⌥ 按下时起的那截录音是组合键的副产物，不是说话。
    /// 丢掉它，并让随后的 `.overlayHoldReleased` 变成空操作。
    ///
    /// 不这么做的话，每按一次 ⌥Space / ⌥. / ⌥[ 都会附带转写并粘贴一小段噪声 ——
    /// 现在只是因为那截通常短到被 `RecordingSubmissionPolicy` 丢掉才没被发现。
    private func abortSpuriousHold() {
        guard holdOwnsRecorder else { return }
        holdOwnsRecorder = false
        guard recorder.isRecording else { return }
        recorder.cancel()
        stopLevelTicker()
        notch.hide()
        Log.write("hotkey: 右⌥ 组合键 —— 丢弃推杆按下时起的那截录音")
    }

    private func beginHold() {
        yieldFaceToHotkey()
        guard !recorder.isRecording else { return }
        // 切换录音进行中时，右⌥ 按住不另起一段 —— 一个麦克风不能同时喂两条管线。
        guard !toggleOwnsRecorder else { return }
        guard recorder.microphoneAuthorized else {
            flash(.init(.error, L("录不了音"), detail: L("麦克风权限没有打开")))
            return
        }
        if store.settings.micGainBoostEnabled {
            AudioDevices.boostInputVolume(targetPercent: store.settings.micGainBoostTargetPercent)
        }
        do {
            try recorder.start()
        } catch {
            Log.write("hotkey: 起录失败 \(error)")
            flash(.init(.error, L("录不了音"), detail: L("麦克风没能启动，再按一次试试")))
            return
        }
        holdOwnsRecorder = true
        // 必须在起录时抓，不能等转写回来 —— 那时用户多半已经切走了。
        pasteTarget = PasteTarget.current()
        Log.write("hotkey: 粘贴目标=\(pasteTarget?.appName ?? "无")")
        hideTimer?.invalidate()
        lastHoldNotchSecond = -1
        notch.show(state: .recording, trailing: OverlayNotice.clock(0))
        startLevelTicker()
    }

    private func endHold() {
        // 只收自己起的那次录音。切换录音接管之后这里必须是空操作 ——
        // 见 `holdOwnsRecorder` 的说明。
        guard holdOwnsRecorder else { return }
        holdOwnsRecorder = false
        guard recorder.isRecording else { return }
        stopLevelTicker()
        guard let audio = try? recorder.stop() else {
            flash(.init(.error, L("这一段没录下来"), detail: L("麦克风中途停了")))
            return
        }
        submit(audio, tag: "hotkey")
    }

    // MARK: - 切换录音

    /// 按一下开始长录音。刘海显示计时；再按一下走 `endToggle()`。
    private func beginToggle() {
        yieldFaceToHotkey()
        guard !recorder.isRecording else { return }
        guard recorder.microphoneAuthorized else {
            flash(.init(.error, L("录不了音"), detail: L("麦克风权限没有打开")))
            return
        }
        if store.settings.micGainBoostEnabled {
            AudioDevices.boostInputVolume(targetPercent: store.settings.micGainBoostTargetPercent)
        }
        do {
            try recorder.start()
        } catch {
            Log.write("toggle: 起录失败 \(error)")
            flash(.init(.error, L("录不了音"), detail: L("麦克风没能启动，再按一次试试")))
            return
        }
        toggleOwnsRecorder = true
        // 必须在起录时抓，不能等转写回来 —— 那时用户多半已经切走了。
        pasteTarget = PasteTarget.current()
        Log.write("toggle: 粘贴目标=\(pasteTarget?.appName ?? "无")")
        hideTimer?.invalidate()
        lastHoldNotchSecond = -1
        notch.show(state: .recording, trailing: OverlayNotice.clock(0))
        startLevelTicker()
        Log.write("toggle: 开始长录音")
    }

    /// 再按一下：停止、转写、插回起录时的那个窗口。
    private func endToggle() {
        guard toggleOwnsRecorder else { return }
        toggleOwnsRecorder = false
        guard recorder.isRecording else { return }
        stopLevelTicker()
        guard let audio = try? recorder.stop() else {
            flash(.init(.error, L("这一段没录下来"), detail: L("麦克风中途停了")))
            return
        }
        submit(audio, tag: "toggle")
    }

    // MARK: - 面向说话

    /// 跟着设置开关走：菜单、设置页改的都是 `store.settings`，这里只看结果。
    private func startFacing() {
        head.onUpdate = { [weak self] facing in self?.updateFacing(facing) }
        applyFacingSettings()
        // 锁屏后不该再开麦克风。
        DistributedNotificationCenter.default().addObserver(
            forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppDelegate.shared?.cancelFace("锁屏") }
        }
    }

    private func applyFacingSettings() {
        let settings = withObservationTracking { store.settings } onChange: {
            Task { @MainActor in AppDelegate.shared?.applyFacingSettings() }
        }
        head.apply(settings)
        if !store.settings.faceToTalkEnabled { cancelFace("已关闭") }
    }

    private func updateFacing(_ facing: Bool) {
        guard store.settings.faceToTalkEnabled else { return }
        let action = faceGesture.update(
            now: HeadTracker.now, facing: facing,
            frontApp: NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
            onlyApp: store.settings.faceOnlyApp, lastInput: RealInput.last(),
            heard: faceListener?.heard ?? false,
            quietFor: faceOwnsRecorder ? recorder.quietSeconds : nil, pause: store.settings.facePauseSeconds)
        switch action {
        case .none: waitForSpeech()
        case .listen: listenFace()
        case .begin: beginFace()
        case .finish(let touched): endFace(touched: touched)
        case .cancel(let reason): cancelFace(reason.rawValue)
        }
    }

    /// 开麦克风等用户开口。声音只在内存里留最后几秒，不算录音，也不送去任何地方。
    private func listenFace() {
        // 两个热键手势优先：录音器在它们手上时，这一次转头就不算。
        guard !recorder.isRecording, !holdOwnsRecorder, !toggleOwnsRecorder else { return faceGesture.reset() }
        guard recorder.microphoneAuthorized else {
            faceGesture.reset()
            flash(.init(.error, L("录不了音"), detail: L("麦克风权限没有打开")))
            return
        }
        if store.settings.micGainBoostEnabled {
            AudioDevices.boostInputVolume(targetPercent: store.settings.micGainBoostTargetPercent)
        }
        do {
            try recorder.start()
        } catch {
            faceGesture.reset()
            Log.write("face: 起录失败 \(error)")
            flash(.init(.error, L("录不了音"), detail: L("麦克风没能启动，再按一次试试")))
            return
        }
        faceOwnsRecorder = true
        faceTalkingSince = nil
        let format = recorder.format
        let listener = SpeechListener(sampleRate: format.sampleRate, channels: format.channels)
        faceListener = listener
        recorder.setTap { listener.feed($0) }
        waitForSpeech()
    }

    /// 等的时候每次头部读数都会来：丢掉旧声音，刘海空着就画上等开口的那滴墨
    /// （上一句的结果还没收走时不抢）。
    private func waitForSpeech() {
        guard faceOwnsRecorder, faceTalkingSince == nil else { return }
        recorder.keepTail(ms: SpeechListener.lookBackMs)
        if !notch.isVisible { notch.show(state: .waiting) }
    }

    /// 听到了：前几秒已经在录音器里，接着录就是。
    private func beginFace() {
        guard faceOwnsRecorder else { return }
        recorder.setTap(nil)
        faceListener = nil
        faceTalkingSince = HeadTracker.now
        pasteTarget = PasteTarget.current()
        Log.write("face: 听到说话，粘贴目标=\(pasteTarget?.appName ?? "无")")
        hideTimer?.invalidate()
        lastHoldNotchSecond = -1
        notch.show(state: .recording, trailing: OverlayNotice.clock(0))
        startLevelTicker()
    }

    private func endFace(touched: Bool) {
        guard faceOwnsRecorder else { return }
        faceOwnsRecorder = false
        guard recorder.isRecording else { return }
        stopLevelTicker()
        guard let audio = try? recorder.stop() else {
            flash(.init(.error, L("这一段没录下来"), detail: L("麦克风中途停了")))
            return
        }
        finishFace(audio, touched: touched)
    }

    /// 走到这里的都听到过说话；全静音只会是说话太轻，悄悄收掉。
    private func finishFace(_ audio: RecordedAudio, touched: Bool = false) {
        // 下一次转头会换掉 `pasteTarget`，所以现在就定下来。
        let target = pasteTarget
        notch.hide()
        // 「太短」不挡：裁掉静音之后，一个「好」就只有零点几秒。
        guard RecordingSubmissionPolicy.default.verdict(for: audio) != .silent else {
            Log.write("face: 没有声音，丢弃")
            return
        }
        Log.write("face: \(audio.durationMs) ms\(touched ? "，说话时动过手，不发送" : "")")
        transcribeAndInsert(audio, into: target, sending: FaceSend(spokeUntil: HeadTracker.now, touched: touched))
    }

    private func cancelFace(_ reason: String) {
        faceGesture.reset()
        guard faceOwnsRecorder else { return }
        faceOwnsRecorder = false
        recorder.cancel()
        stopLevelTicker()
        let waiting = faceTalkingSince == nil
        faceListener = nil
        faceTalkingSince = nil
        // 还在等的时候，刘海上可能是上一句的进度，别替它收掉。
        if !waiting || notch.model.state == .waiting { notch.hide() }
        Log.write("face: 取消（\(reason)）\(waiting ? "，还没开口" : "")")
    }

    /// 只是在等开口的话，麦克风让给按键手势。
    private func yieldFaceToHotkey() {
        if faceOwnsRecorder, faceTalkingSince == nil { cancelFace("热键") }
    }

    /// 两个手势共用的尾巴：太短 / 全静音的一段不进管线 —— 但**必须给反馈**。
    /// 早先这里是直接 `notch.hide()`：用户说了一句、刘海一闪就没了，
    /// 分不清是「没录上」还是「转写失败了」，只能干等。
    private func submit(_ audio: RecordedAudio, tag: String) {
        let verdict = RecordingSubmissionPolicy.default.verdict(for: audio)
        guard verdict == .submit else {
            Log.write("\(tag): 丢弃 \(verdict.rawValue) durationMs=\(audio.durationMs)")
            switch verdict {
            case .tooShort: flash(.init(.cancelled, L("太短了，没录上")))
            case .silent: flash(.init(.cancelled, L("没有听到声音")))
            case .submit: break
            }
            return
        }
        Log.write("\(tag): 采集完成 \(audio.data.count) 字节 / \(audio.durationMs) ms")
        transcribeAndInsert(audio)
    }

    // MARK: - 转写 → 加工 → 粘贴

    /// 转写（云端或本地，见 `Transcriber`）→ 加工 → 送回起录时的那个窗口。
    /// 加工那一段九个预设都在，见 `PostProcessingCoordinator`。
    ///
    /// - Parameter sending: 非 nil = 面向说话的一段，粘完可能还要替用户按回车。
    private func transcribeAndInsert(_ audio: RecordedAudio, into faceTarget: PasteTarget? = nil,
                                     sending: FaceSend? = nil) {
        let durationMs = audio.durationMs
        let settings = store.settings
        let modelID = settings.selectedLocalModelId
        let target = sending == nil ? pasteTarget : faceTarget
        notch.show(state: .transcribing, trailing: OverlayNotice.transcribing)

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("inkfall-take-\(UUID().uuidString).wav")
        do {
            try audio.data.write(to: url)
        } catch {
            flash(.init(.error, L("没转成文字"), detail: L("临时文件写不进去，磁盘可能满了")))
            return
        }

        let policy = TranscriptionLanguagePolicy(settings: store.settings)
        let request = LocalTranscriber.Request(
            wavURL: url,
            modelID: modelID,
            language: policy.requested(locked: sessionLanguage),
            replacements: store.settings.transcriptionReplacements)

        Task { [router] in
            defer { try? FileManager.default.removeItem(at: url) }
            do {
                let outcome = try await router.transcribe(audio: audio, local: request,
                                                          settings: settings, policy: policy)
                await MainActor.run {
                    AppDelegate.shared?.lockSessionLanguage(outcome.result.language, policy: policy)
                    AppDelegate.shared?.pendingTranscriptionNotice = outcome.notice
                    AppDelegate.shared?.deliver(outcome.result, into: target, durationMs: durationMs,
                                                route: outcome.route, sending: sending)
                }
            } catch {
                Log.write("transcribe: 失败 \(error)")
                await MainActor.run {
                    AppDelegate.shared?.flash(.init(.error, L("没转成文字"), detail: Self.short(error)))
                }
            }
        }
    }

    /// 把这一段的检测结果投进会话语言的票箱。两票一致才锁。
    private func lockSessionLanguage(_ detected: String?,
                                     policy: TranscriptionLanguagePolicy) {
        guard languageLock.observe(TranscriptionLanguage.detected(detected),
                                   policy: policy) else { return }
        Log.write("transcribe: 会话语言锁定 \(languageLock.locked?.rawValue ?? "?") "
            + "（\(languageLock.votes.map(\.rawValue).joined(separator: "→"))）")
    }

    private func deliver(_ result: LocalTranscriber.Result, into target: PasteTarget?,
                         durationMs: UInt64, route: String = "local",
                         sending: FaceSend? = nil) {
        guard !result.text.trimmingCharacters(in: .whitespaces).isEmpty else {
            flash(.init(.cancelled, L("没听清")))
            return
        }
        Log.write(String(format: "transcribe: %@ %.2fs lang=%@ → %d 字",
                         route, result.elapsed, result.language ?? "?", result.text.count))
        scheduleModelUnload()

        // 加工可能要一次网络往返或 fork 一个 claude，所以整条尾巴是异步的。
        // 不加工的分支不会真的挂起，行为和以前一样立刻粘出去。
        Task { [processing, store] in
            let outcome = await processing.process(
                result.text,
                settings: store.settings,
                durationMs: durationMs,
                onRemoteStart: { [weak self] _ in
                    self?.notch.show(state: .processing, trailing: OverlayNotice.processing)
                })
            // 他正打着字就等他停手，别插进半个拼音中间；一直不停手也不能一直等。
            for _ in 0..<50 where sending != nil && HeadTracker.now - RealInput.last() < 1 {
                try? await Task.sleep(for: .milliseconds(200))
            }
            self.insert(outcome, into: target, sending: sending)
        }
    }

    /// 面向说话的一段：这两样都没动过手，才会自动发送。
    private struct FaceSend {
        /// 说完的时刻，之后不该再有按键和点击。
        var spokeUntil: TimeInterval
        /// 说话时动过。
        var touched: Bool
    }

    /// 一次只粘一段：并发插入会把剪贴板的存/还原搅成一团（见 `MacAutomation.insert`）。
    private static let insertQueue = DispatchQueue(label: "app.inkfall.insert", qos: .userInitiated)

    /// 加工结果 → 剪贴板/目标窗口。降级提示先说，再粘。
    private func insert(_ outcome: PostProcessingCoordinator.Outcome, into target: PasteTarget?,
                        sending: FaceSend? = nil) {
        let text = outcome.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            flash(.init(.cancelled, L("没听清")))
            return
        }
        // ⚠️ 提示不能在这里 flash：粘完的结果会在几十毫秒内把它盖掉，
        // 用户根本来不及看见。攒到粘贴结果那一刻一起说（见 `reportPaste`）。
        pendingProcessingNotice = outcome.notice ?? pendingTranscriptionNotice
        pendingTranscriptionNotice = nil

        let options = PasteOptions(settings: store.settings)
        // ⚠️ 插入路径里是一连串 `Thread.sleep`（等剪贴板、等激活、等目标读完）。
        // 放主线程会把刘海动画连同整个 UI 冻住半秒以上，所以丢到后台队列。
        // 粘贴之前先看用户动没动过手；粘完再看就分不清是他还是我们合成的按键了。
        let typed = sending.map { $0.touched || RealInput.last() > $0.spokeUntil } ?? false
        let settings = store.settings
        RealInput.beginSynthetic()
        Self.insertQueue.async {
            let before = sending == nil ? nil : target.flatMap { MacAutomation.focusedText(pid: $0.processID) }
            let result = MacAutomation.insert(text, into: target, options: options)
            if sending != nil, let target {
                let sent = Self.send(after: result, target: target, before: before, typed: typed, settings: settings)
                DispatchQueue.main.async { AppDelegate.shared?.noteSend(sent) }
            }
            DispatchQueue.main.async {
                RealInput.endSynthetic()
                Log.write("paste: route=\(result.route?.rawValue ?? "无") "
                    + "outcome=\(result.outcome.rawValue) target=\(target?.appName ?? "无")")
                AppDelegate.shared?.reportPaste(result, appName: target?.appName)
            }
        }
    }

    /// 粘完之后按不按回车。规则在 `AutoSend`，这里只负责探测和按键。
    /// 在后台队列上跑：目标 App 收到 ⌘V 到文字出现要一会儿。
    nonisolated private static func send(after result: PasteResult, target: PasteTarget, before: String?,
                                         typed: Bool, settings: AppSettings) -> AutoSend.Decision {
        var after = MacAutomation.focusedText(pid: target.processID)
        for _ in 0..<15 where before != nil && after == before {
            Thread.sleep(forTimeInterval: 0.1)
            after = MacAutomation.focusedText(pid: target.processID)
        }
        let decision = AutoSend.decide(
            enabled: settings.faceAutoSend, pastedInPlace: result.route == .pasteInPlace,
            stillFrontmost: target.isFrontmost && target.allowsAccessibilityInsert,
            typedSinceSpeaking: typed, before: before, after: after,
            allowsUnreadable: settings.faceSendsUnreadable)
        if decision == .send { MacAutomation.sendKey(MacAutomation.keyReturn, command: false) }
        return decision
    }

    private func noteSend(_ decision: AutoSend.Decision) {
        Log.write("face: 发送=\(decision.rawValue)")
        pendingSend = decision
    }
    private var pendingSend: AutoSend.Decision?

    func reportPaste(_ result: PasteResult, appName: String?) {
        flash(.pasted(result.outcome, appName: appName, sending: pendingSend, remark: pendingProcessingNotice))
        pendingSend = nil
        pendingProcessingNotice = nil
        guard result.outcome.needsAccessibilityPrompt else { return }
        promptForAccessibilityOnce()
    }

    /// 引导只弹**一次**。每次听写都把系统设置怼到用户脸上比静默失败还烦人；
    /// 关掉之后设置页的权限行仍然一直摆在那儿。
    private func promptForAccessibilityOnce() {
        guard !accessibilityPrompted else { return }
        accessibilityPrompted = true
        Log.write("paste: 未授权辅助功能，已打开系统设置")
        permissions.request(.accessibility)
    }

    /// 5 分钟没再用就把模型卸掉。常驻 1.5 GB 只为省下 7 秒的重新加载，
    /// 对一个菜单栏小工具是不划算的买卖。
    private func scheduleModelUnload() {
        unloadTimer?.invalidate()
        unloadTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: false) { _ in
            Task { @MainActor in
                guard let self = AppDelegate.shared, !self.recorder.isRecording else { return }
                await self.transcriber.unload()
                Log.write("transcribe: 空闲 5 分钟，已卸载模型")
            }
        }
    }

    private static func short(_ error: Error) -> String {
        let text = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        return String(text.prefix(60))
    }

    // MARK: - 粘贴 key 的自测

    private func runKeyPasteTest() {
        selfTest = true
        store.readOnly = true
        store.settings.transcriptionMode = .cohere
        KeyEntry.opensField = true
        hub.show(page: .transcription)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [hub] in
            func fields(_ view: NSView) -> [NSTextField] {
                ((view as? NSSecureTextField).map { [$0] } ?? []) + view.subviews.flatMap(fields)
            }
            guard let root = hub.debugContentView, let window = root.window, let field = fields(root).first else {
                emit("❌ 找不到 key 输入框")
                Log.flush()
                exit(1)
            }
            window.makeFirstResponder(field)
            let board = NSPasteboard.general
            // 用户的剪贴板原样还回去，图片和富文本也一样。
            let saved = (board.pasteboardItems ?? []).map { old in
                let item = NSPasteboardItem()
                for type in old.types { if let data = old.data(forType: type) { item.setData(data, forType: type) } }
                return item
            }
            board.clearContents()
            board.setString("selftest-key", forType: .string)
            if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                            windowNumber: window.windowNumber, context: nil, characters: "v",
                                            charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9) {
                NSApp.sendEvent(event)
            }
            let ok = field.stringValue == "selftest-key"
            board.clearContents()
            if !saved.isEmpty { board.writeObjects(saved) }
            emit(ok ? "✅ ⌘V 粘进了 key 输入框" : "❌ 没粘进去（\(field.stringValue.count) 个字，窗口有焦点=\(window.isKeyWindow)）")
            Log.flush()
            exit(ok ? 0 : 1)
        }
    }

    // MARK: - 面向说话自测

    private final class FaceTestInput: NSTextView {
        var returns: [String] = []
        override func insertNewline(_ sender: Any?) { returns.append(string) }
    }
    private var faceTestInput: FaceTestInput?

    /// 目标是自家的一个输入框：录音用 wav 顶替，之后的说话检查、转写、加工、
    /// 粘贴、确认、回车全是真的。回车只在自家窗口还在前台时才会按下去。
    private func runFaceTest(wav: String) {
        selfTest = true
        store.readOnly = true
        store.settings.faceAutoSend = true
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: wav)), let info = WAV.parse(data) else {
            emit("❌ 读不了 \(wav)")
            Log.flush()
            exit(1)
        }
        guard AXIsProcessTrusted() else {
            emit("❌ 未授权辅助功能")
            Log.flush()
            exit(1)
        }
        if APIKeyStore.shared.isConfigured(.groq) || ProcessInfo.processInfo.arguments.contains("--groq") {
            store.settings.transcriptionMode = .groq
        }
        let input = FaceTestInput(frame: NSRect(x: 0, y: 0, width: 420, height: 120))
        input.string = "草稿 "
        faceTestInput = input
        let window = NSWindow(contentRect: input.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "落音自测（几秒后自己关）"
        window.contentView = input
        window.isReleasedWhenClosed = false
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(input)
        input.setSelectedRange(NSRange(location: input.string.utf16.count, length: 0))

        let bytes = info.dataRange.count
        let ms = UInt64(Double(bytes) / Double(info.sampleRate) / Double(info.channels) / 2 * 1000)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [self] in
            pasteTarget = PasteTarget.current()
            emit("目标=\(pasteTarget?.appName ?? "无") 录音=\(ms) ms")
            finishFace(RecordedAudio(data: data, durationMs: ms))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) {
            emit("输入框=「\(input.string)」 回车次数=\(input.returns.count) 回车时的内容=\(input.returns)")
            Log.flush()
            exit(0)
        }
    }

    // MARK: - 粘回自家窗口的自测

    /// 目标是**落音自己的窗口**时，插入路径不能把 App 弄崩。
    ///
    /// 这是 2026-08-04 那次真实崩溃的回归守卫：AX 对跨进程目标是消息传递，
    /// 后台线程调没问题；目标在本进程时请求**就地派发**，`kAXRaiseAction`
    /// 变成在后台线程上跑 `makeKeyAndOrderFront:`，AppKit 直接 trap
    /// （`Must only be used from the main thread`）。
    ///
    /// 复现条件必须一模一样：**真实的自家窗口** + **后台队列** + 真实的
    /// `MacAutomation.insert`。少一样都测不出来 —— 修之前跑这条会整个进程
    /// SIGTRAP，连一行断言都来不及打。
    private func runSelfPasteTest() {
        selfTest = true
        store.readOnly = true
        hub.show()
        NSApp.activate(ignoringOtherApps: true)

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [self] in
            guard let target = PasteTarget.current() else {
                emit("❌ 抓不到前台窗口")
                Log.flush()
                exit(1)
            }
            let mine = MacAutomation.targetsThisProcess(target.processID)
            emit("目标：\(target.appName) pid=\(target.processID) "
                 + "自家进程=\(mine ? "是" : "否") 窗口引用=\(target.window == nil ? "无" : "有")")
            guard mine else {
                emit("❌ 前台不是落音自己 —— 这条自测要的就是自家窗口")
                Log.flush()
                exit(1)
            }

            // ⚠️ 必须先把**别人**切到前台。目标仍在前台时插入会走
            // `pasteInPlace`（原地 ⌘V，不抬窗口），根本碰不到出事的那条路 ——
            // 崩溃发生在 `activateAndPaste`，而它只在目标掉出前台时才走。
            // 这正是真实场景：说话时面板在前台，几秒后转写回来时用户已经切走了。
            NSWorkspace.shared.runningApplications
                .first { $0.bundleIdentifier == "com.apple.finder" }?
                .activate(options: .activateAllWindows)
            Thread.sleep(forTimeInterval: 1.2)
            emit("已把 Finder 切到前台，目标现在不在前台："
                 + "isFrontmost=\(target.isFrontmost)")

            // ⚠️ 必须是后台队列：主线程上跑的话 `onMainIfSelf` 会直接执行，
            // 那正是崩溃**不会**发生的那条路，等于什么都没验。
            DispatchQueue.global(qos: .userInitiated).async {
                let result = MacAutomation.insert(
                    "落音自测：粘回自家窗口", into: target,
                    options: PasteOptions(autoPasteEnabled: true, appendNewline: false))
                DispatchQueue.main.async {
                    emit("插入完成：route=\(result.route?.rawValue ?? "无") "
                         + "outcome=\(result.outcome.rawValue)")
                    emit("✅ 自家窗口没把 App 弄崩（修复前这里是 SIGTRAP，跑不到这一行）")
                    Log.flush()
                    exit(0)
                }
            }
        }
    }

    // MARK: - 加工自测

    /// 加工链路的取证。
    ///
    /// 麦克风、转写、粘贴全绕开 —— 那几段各自有自己的自测。这里验的是中间
    /// 那一段：九个预设的提示词拼得对不对、当前配置会走哪条路、真发一次
    /// 请求能不能回来。
    /// 云端转写自测：真发一次当前配置的转写请求（或按 `--mode` 覆盖）。
    /// 验的是「这条路通不通」：key、地址、multipart、解析、降级。
    private func runCloudTranscribeTest(wav: String) {
        selfTest = true
        store.readOnly = true
        guard !wav.isEmpty, let data = try? Data(contentsOf: URL(fileURLWithPath: wav)) else {
            emit("用法：--cloud-transcribe-test <wav> [--mode openai|groq|gemini|cohere|openrouter|xai|elevenlabs|local]")
            exit(2)
        }
        let arguments = ProcessInfo.processInfo.arguments
        if let raw = arguments.firstIndex(of: "--mode").flatMap({ arguments[safe: $0 + 1] }) {
            guard let mode = TranscriptionMode(rawValue: raw) else {
                emit("未知的转写模式：\(raw)")
                exit(2)
            }
            store.settings.transcriptionMode = mode
        }
        // 自测里语言自动 —— 要验的正是 verbose_json 带回来的语言。
        store.settings.transcriptionLanguageMode = .auto
        let settings = store.settings
        // 秒数从 wav 头算；算不出来就按 0（只影响日志）。
        let durationMs: UInt64 = WAV.parse(data).map { info in
            let bytesPerSecond = Int(info.sampleRate) * Int(info.channels) * 2
            return bytesPerSecond > 0 ? UInt64(info.dataRange.count * 1000 / bytesPerSecond) : 0
        } ?? 0
        let audio = RecordedAudio(filename: (wav as NSString).lastPathComponent,
                                  data: data, durationMs: durationMs)
        let policy = TranscriptionLanguagePolicy(settings: settings)
        let request = LocalTranscriber.Request(
            wavURL: URL(fileURLWithPath: wav), modelID: settings.selectedLocalModelId,
            language: policy.requested(), replacements: settings.transcriptionReplacements)

        emit("转写模式=\(settings.transcriptionMode.rawValue) "
             + "模型=\(TranscriptionAPI.model(for: settings.transcriptionMode, settings: settings)) "
             + "本地模型就绪=\(Transcriber.localModelReady(settings) ? "是" : "否") "
             + "自动降级=\(settings.autoLocalFallbackEnabled ? "开" : "关") "
             + "音频=\(data.count) 字节 \(durationMs) ms")

        Task { [router] in
            let started = CFAbsoluteTimeGetCurrent()
            do {
                let outcome = try await router.transcribe(audio: audio, local: request,
                                                          settings: settings, policy: policy)
                emit(String(format: "路线=%@ 耗时=%.2fs lang=%@", outcome.route,
                            CFAbsoluteTimeGetCurrent() - started, outcome.result.language ?? "?"))
                if let notice = outcome.notice { emit("提示：\(notice)") }
                emit("结果：\(outcome.result.text)")
                Log.flush()
                exit(outcome.isProblem ? 1 : 0)
            } catch {
                emit("失败：\((error as? LocalizedError)?.errorDescription ?? "\(error)")")
                Log.flush()
                exit(1)
            }
        }
    }

    private func runProcessTest(text: String) {
        selfTest = true
        // ⚠️ 自测期间禁止落盘，否则临时改的开关会写进用户的 settings.json
        // （这条是踩过的坑：一次自测把语音命令替用户打开了）。
        store.readOnly = true
        let sample = text.isEmpty
            ? "嗯 那个 我觉得吧 这个功能 呃 应该可以先做一个最小版本 然后再迭代 你觉得呢"
            : text

        // 覆盖项只活在内存里。自测要能验**这条路通不通**，
        // 而不是只验「用户当前恰好选了什么」。
        let arguments = ProcessInfo.processInfo.arguments
        store.settings.postProcessingEnabled = true
        if let raw = arguments.firstIndex(of: "--preset").flatMap({ arguments[safe: $0 + 1] }),
           let preset = PostProcessingPreset(rawValue: raw) {
            store.settings.postProcessingPreset = preset
        }
        if let raw = arguments.firstIndex(of: "--provider").flatMap({ arguments[safe: $0 + 1] }),
           let provider = CloudProvider(rawValue: raw) {
            store.settings.postProcessingProvider = provider
        }
        if let raw = arguments.firstIndex(of: "--model").flatMap({ arguments[safe: $0 + 1] }) {
            store.settings.setPostProcessingModel(raw, for: store.settings.postProcessingPreset)
        }

        emit("加工设置：开关=\(store.settings.postProcessingEnabled ? "开" : "关") "
             + "预设=\(store.settings.postProcessingPreset.label) "
             + "供应商=\(store.settings.postProcessingProvider.label) "
             + "模型=\(store.settings.postProcessingModel(for: store.settings.postProcessingPreset))")

        emit("")
        emit("九个预设的提示词：")
        for preset in PostProcessingPreset.allCases {
            let built = try? PostProcessingPrompt.instructions(
                preset: preset, customPrompt: store.settings.customPostProcessingPrompt,
                memoryContext: store.settings.processingMemoryContext)
            guard let built else {
                emit("  \(preset.rawValue)：（自定义 prompt 为空 → 报错，符合预期）")
                continue
            }
            emit("  \(preset.rawValue)（\(preset.label)）\(built.count) 字："
                 + String(built.prefix(64)) + "…")
        }

        emit("")
        let decision = PostProcessingPolicy.decide(
            settings: store.settings, durationMs: 9_000, transcript: sample)
        emit("裁决（9 s / \(sample.count) 字）：\(decision)")

        emit("")
        emit("原文：\(sample)")
        emit("本地 basic：\(BasicPolisher.polish(sample))")

        Task { [processing, store] in
            let started = CFAbsoluteTimeGetCurrent()
            let outcome = await processing.process(
                sample, settings: store.settings, durationMs: 9_000,
                onRemoteStart: { preset in emit("→ 送出（\(preset.label)）") })
            emit("")
            emit(String(format: "路线=%@ 耗时=%.2fs", outcome.route,
                        CFAbsoluteTimeGetCurrent() - started))
            if let notice = outcome.notice { emit("提示：\(notice)") }
            emit("结果：\(outcome.text)")
            Log.flush()
            exit(outcome.isProblem ? 1 : 0)
        }
    }

    private func startLevelTicker() {
        levelTimer?.invalidate()
        levelTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { _ in
            Task { @MainActor in AppDelegate.shared?.pushLevel() }
        }
    }

    /// 录音期间刘海上的计时。**只在整秒变化时才写** ——
    /// 这个函数是 30 Hz 在跑的。
    private var lastHoldNotchSecond = -1
    private func pushLevel() {
        notch.setLevel(Double(recorder.level))
        guard holdOwnsRecorder || toggleOwnsRecorder || faceOwnsRecorder, recorder.isRecording else { return }
        // 面向说话往回带了几秒，计时从开口算。
        let whole = Int(faceOwnsRecorder ? HeadTracker.now - (faceTalkingSince ?? HeadTracker.now)
                                         : recorder.takeDurationSeconds)
        guard whole != lastHoldNotchSecond else { return }
        lastHoldNotchSecond = whole
        notch.show(state: .recording, trailing: OverlayNotice.clock(whole))
    }

    private func stopLevelTicker() {
        levelTimer?.invalidate()
        levelTimer = nil
        notch.setLevel(0)
    }

    private func flash(_ notice: OverlayNotice) {
        hideTimer?.invalidate()
        notch.show(notice)
        hideTimer = Timer.scheduledTimer(withTimeInterval: notice.seconds, repeats: false) { _ in
            Task { @MainActor in AppDelegate.shared?.notch.hide() }
        }
    }

    // MARK: - 引导窗口

    private func showOnboarding(step: OnboardingView.Step = .permissions) {
        permissions.refresh()

        if let window = onboardingWindow {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }

        let root = OnboardingView(step: step, model: hubModel, notch: notch.model) { [weak self] in
            self?.finishOnboarding()
        }
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: OnboardingView.size),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.title = "Inkfall"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: root)
        // 不许内容反过来撑窗口：标题栏那一截会在底下多出一条空白。
        host.sizingOptions = []
        window.contentView = host
        window.setContentSize(OnboardingView.size)
        window.center()

        onboardingWindow = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func finishOnboarding() {
        store.settings.hasCompletedOnboarding = true
        store.save()
        onboardingWindow?.orderOut(nil)
        // 引导里刚授权的辅助功能 —— 立刻接管热键，不等下次启动。
        startHotkeys()
    }
}

/// 设置的读写。
///
/// ⚠️ 这一版**读**现有 Tauri 版的 `app.inkfall.desktop/settings.json`（验证容错
/// 解码确实原地兼容），但**写**进自己的 `app.inkfall.native/` —— 骨架阶段绝不
/// 碰在用的数据。两边正式合流要等录音与笔记接上之后。
/// @Observable：面板上的三个开关直接读写 `store.settings`，不是副本。
/// 没有它，翻开关不会触发重绘 —— 值变了，界面还是旧的。
@MainActor
@Observable
final class SettingsStore {
    var settings: AppSettings {
        didSet { if settings.appLanguage != oldValue.appLanguage { UIText.language = uiLanguage } }
    }
    /// 界面现在用哪种语言。「跟随系统」也认系统设置里单独给 Inkfall 指定的语言。
    var uiLanguage: UILanguage { .resolve(settings.appLanguage, preferred: Locale.preferredLanguages) }
    /// 快捷键单独一个文件（与现有磁盘布局一致，不塞进 settings.json）。
    var shortcuts: ShortcutsConfig

    private static let legacyBundleID = "app.inkfall.desktop"
    private static let nativeBundleID = "app.inkfall.native"

    init() {
        // 第一次用：说的语言先跟着系统走，不然英文、日文用户的话会被当成中文转写。
        var loaded = AppSettings.firstRun(preferredLanguages: Locale.preferredLanguages)
        if let data = try? Data(contentsOf: Self.source("settings.json")),
           let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) {
            loaded = decoded
        }
        let beforeSanitize = loaded
        loaded.sanitize()
        settings = loaded
        // sanitize 改动了什么就当场写回去。否则迁移只活在内存里，
        // 盘上永远是旧值，每次启动都要重新迁移一遍，两边状态还对不上。
        let needsRewrite = beforeSanitize != loaded

        var keys = ShortcutsConfig()
        if let data = try? Data(contentsOf: Self.source("shortcuts.json")),
           let decoded = try? JSONDecoder().decode(ShortcutsConfig.self, from: data) {
            keys = decoded
        }
        shortcuts = keys
        if needsRewrite { save() }
    }

    /// 交给监听器的配置。
    var effectiveShortcuts: ShortcutsConfig { shortcuts }

    private static func source(_ name: String) -> URL {
        let native = directory(nativeBundleID).appendingPathComponent(name)
        let legacy = directory(legacyBundleID).appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: native.path) ? native : legacy
    }

    /// 自测期间**禁止落盘**。
    ///
    /// ⚠️ 血的教训：自测只在内存里改开关（`store.settings.x = true`），本以为
    /// 退出即恢复 —— 但界面上任何一个绑定被 SwiftUI 写一次就会调 `save()`，
    /// 把那些临时值连同整份配置一起写进用户的 settings.json。
    /// 于是「跑了一遍自测」变成了「替用户改了一堆设置」。
    var readOnly = false

    /// 改过的键。原子写：写一半断电也不会留下半个文件。
    func saveShortcuts() {
        guard !readOnly else { return }
        let dir = Self.directory(Self.nativeBundleID)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try encoder.encode(shortcuts).write(to: dir.appendingPathComponent("shortcuts.json"), options: .atomic)
        } catch {
            Log.write("hotkey: 快捷键没存上 \(error)")
        }
    }

    func save() {
        guard !readOnly else { return }
        settings.sanitize()
        let dir = Self.directory(Self.nativeBundleID)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        // 与现有磁盘格式一致：pretty + key 排序。
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(settings) else { return }
        // 原子写：临时文件 + 替换。
        let target = dir.appendingPathComponent("settings.json")
        let tmp = dir.appendingPathComponent("settings.json.tmp")
        try? data.write(to: tmp)
        _ = try? FileManager.default.replaceItemAt(target, withItemAt: tmp)
    }

    private static func directory(_ bundleID: String) -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support")
            .appendingPathComponent(bundleID)
    }
}

/// 自测用的 stderr 输出。提到文件级是因为麦克风授权回调是 `@Sendable` 的，
/// 捕获一个主 actor 隔离的局部函数过不了 Swift 6 的并发检查。
private func emit(_ line: String) {
    FileHandle.standardError.write(Data((line + "\n").utf8))
    // 自测经常要通过 `open` 启动（直接 exec 二进制时 TCC 归责到父进程，
    // 辅助功能会判为未授权），那条路上 stderr 收不到 —— 所以一并落日志。
    Log.write("selftest: " + line)
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

// 显式启动，不用 @NSApplicationMain —— 宿主的每一步都要看得见。
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
