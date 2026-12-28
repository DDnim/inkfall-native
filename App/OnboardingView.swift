import SwiftUI
import InkfallCore

/// 第一次打开。三步：给权限 → 选声音在哪里变成文字 → 当场试一句。
///
/// **权限那一步卡住「继续」**：辅助功能与麦克风少一个，产品的核心动作一个都做不了，
/// 与其让用户走完引导再发现是坏的，不如在这里挡住。
struct OnboardingView: View {

    enum Step: Int, CaseIterable { case permissions, transcription, trial }

    static let size = NSSize(width: 640, height: 520)

    @State var step: Step = .permissions
    let model: HubModel
    let notch: NotchModel
    let onFinish: () -> Void

    @State private var cloud = false
    @State private var provider: CloudProvider = .groq
    @State private var key = ""
    @State private var keyError: String?
    @State private var said = ""
    @FocusState private var padFocused: Bool

    private var permissions: PermissionCoordinator { model.permissions }
    private var holdKey: String { model.store.shortcuts.overlayHold.compactLabel }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                switch step {
                case .permissions: permissionStep
                case .transcription: transcriptionStep
                case .trial: trialStep
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            // 换了语言就把这一步的字重写一遍；走到第几步、填了什么都在外面这层，不会丢。
            .id(model.settings.appLanguage)
            footer
        }
        .padding(.horizontal, 56).padding(.top, 58).padding(.bottom, 32)
        .background(Ink.bg)
        .overlay(alignment: .topTrailing) { language.padding(.top, 16).padding(.trailing, 20) }
        .frame(width: Self.size.width, height: Self.size.height)
        .ignoresSafeArea()
        .onAppear {
            permissions.startPolling()
            model.keys.preload(Set(CloudProvider.allCases))
            // 老用户也会走到这里（授权被撤销时），从他现在的设置开始。
            if let current = model.settings.transcriptionMode.cloudProviderForSelfTest {
                cloud = true
                provider = current
            }
        }
        .onDisappear { permissions.stopPolling() }
    }

    /// 一开始跟着系统的语言；每一步的右上角都能换。
    private var language: some View {
        LanguageMenu(selection: Binding(
            get: { model.settings.appLanguage },
            set: { model.settings.chooseLanguageInOnboarding($0, preferredLanguages: Locale.preferredLanguages) })) {
            HStack(spacing: 6) {
                Image(systemName: "globe").font(.system(size: 12, weight: .semibold))
                Text(verbatim: model.store.uiLanguage.name).font(.system(size: 13))
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
            }
            .foregroundStyle(Ink.text2)
            .padding(.horizontal, 10).frame(height: 28)
            .contentShape(Rectangle())
        }
        .fixedSize()
        .accessibilityValue(model.store.uiLanguage.name)
    }

    private func heading(_ title: String, _ lead: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 26, weight: .semibold)).lineSpacing(4).foregroundStyle(Ink.text)
                .accessibilityAddTraits(.isHeader)
            Text(lead).font(.system(size: 14)).foregroundStyle(Ink.text2)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.bottom, 22)
    }

    // MARK: - 1 权限

    private var permissionStep: some View {
        VStack(alignment: .leading, spacing: 0) {
            heading(L("按住\(holdKey) 说话，松手，\n文字落在光标处"), L("先给两个权限，它才听得到键、录得到音。"))
            permissionRow(.accessibility, L("听到快捷键，把文字粘回你在用的窗口。"), ruled: false)
            permissionRow(.microphone, L("录你说的话。"), ruled: true)
        }
    }

    private func permissionRow(_ p: Permission, _ why: String, ruled: Bool) -> some View {
        SettingRow(title: p.title, note: why, ruled: ruled, minHeight: 72) {
            if permissions.isGranted(p) {
                Text(L("已打开")).font(.system(size: 13)).foregroundStyle(Ink.ok)
            } else {
                let asks = p == .microphone && permissions.canAskForMicrophone
                Button(asks ? L("允许") : L("打开系统设置")) { permissions.request(p) }
                    .buttonStyle(InkButtonStyle(primary: p == .accessibility))
            }
        }
    }

    // MARK: - 2 转写

    private var transcriptionStep: some View {
        VStack(alignment: .leading, spacing: 0) {
            heading(L("声音在哪里变成文字"), L("以后在设置里随时能换。"))
            ChoiceList {
                ChoiceRow(title: L("在这台 Mac 上"), note: localNote, isOn: !cloud, first: true, minHeight: 66) { cloud = false }
                ChoiceRow(title: L("在云端"), note: L("不用下载，要有 Groq、OpenAI、Gemini 等其中一家的 key。"),
                          isOn: cloud, minHeight: 66) { cloud = true }
            }
            if cloud {
                HStack(spacing: 8) {
                    if hasKey {
                        Text(L("\(provider.label) 的 key 已存好")).font(.system(size: 13)).foregroundStyle(Ink.ok)
                        Spacer()
                    } else {
                        SecureField(L("粘贴 key"), text: $key).font(.system(size: 12, design: .monospaced))
                            .inkField(height: 32).onSubmit(next)
                    }
                    Picker(L("哪一家"), selection: $provider) {
                        ForEach([CloudProvider.groq, .cohere, .openai, .gemini, .xai, .elevenlabs, .openrouter], id: \.self) { Text($0.label).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                }
                .padding(.top, 14)
                if let keyError { NoteText(keyError, color: Ink.warn).padding(.top, 6) }
                if provider == .openrouter {
                    NoteText(L("声音先到 OpenRouter，再转给运行型号的公司。")).padding(.top, 6)
                }
            }
        }
        .onChange(of: provider) { key = ""; keyError = nil }
    }

    private var hasKey: Bool { model.keys.isConfigured(provider) }
    private var localReady: Bool { model.models.selected?.downloaded ?? false }
    private var localNote: String {
        localReady ? L("声音不出机器，不要 key。\(model.models.selected?.model.name ?? L("模型")) 已经下好了。")
                   : L("声音不出机器，不要 key。先用 75 MB 的小模型，1.5 GB 的在后台下好再换上。")
    }

    // MARK: - 3 试一句

    private var trialStep: some View {
        let recording = notch.visible && notch.state == .recording
        return VStack(alignment: .leading, spacing: 0) {
            heading(L("试一句"), L("按住键盘上的\(holdKey)，说点什么，再松手。"))
            // 真的输入框：文字走和平时一模一样的路粘进来。
            TextEditor(text: $said)
                .font(.system(size: 17)).lineSpacing(6).foregroundStyle(Ink.text)
                .scrollContentBackground(.hidden)
                .focused($padFocused)
                .padding(.horizontal, 15).padding(.vertical, 16)
                .frame(height: 124)
                .background(Ink.card, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Ink.line))
                .accessibilityLabel(L("文字会落在这里"))
            HStack(spacing: 16) {
                HStack(spacing: 6) {
                    ForEach(Array(model.store.shortcuts.overlayHold.caps.enumerated()), id: \.offset) {
                        KeyCap(text: $0.element, lit: recording)
                    }
                }
                NoteText(hint.0, color: hint.1 ? Ink.warn : Ink.text2)
                if retry { Button(L("再下一次")) { model.models.resumePending() }.buttonStyle(.ink) }
            }
            .padding(.top, 20)
        }
        .onAppear { padFocused = true }
    }

    /// 选了本机、但模型一个都还没下好。
    private var waitingForModel: Bool { model.settings.transcriptionMode == .local && !localReady }
    private var retry: Bool { waitingForModel && model.models.busy == nil && model.models.lastError != nil }

    private var hint: (String, Bool) {
        if waitingForModel {
            if let error = model.models.lastError, model.models.busy == nil { return (L("没下载成功：\(error)"), true) }
            return (L("小模型还在下载，\(Int((model.models.selected?.progress ?? 0) * 100))%，下好就能试"), false)
        }
        if notch.visible {
            if let line = notch.line {
                return ([line, notch.detail].compactMap { $0 }.joined(separator: L("，")), notch.state != .success)
            }
            switch notch.state {
            case .recording: return (L("在听，说完松手"), false)
            case .transcribing, .processing: return (L("正在变成文字"), false)
            default: break
            }
        }
        return said.isEmpty ? (L("说一句今天要做的事"), false) : (L("就是这样。以后 Inkfall 待在菜单栏里。"), false)
    }

    // MARK: - 底部

    private var footer: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                ForEach(Step.allCases, id: \.self) { s in
                    InkDrop().fill(s == step ? Ink.accent : Ink.off).frame(width: 10, height: 13)
                }
            }
            .accessibilityElement().accessibilityLabel(L("第 \(step.rawValue + 1) 步，共 \(Step.allCases.count) 步"))
            Spacer()
            if let back = Step(rawValue: step.rawValue - 1) {
                Button(L("上一步")) { step = back }.buttonStyle(.plain).font(.system(size: 14)).foregroundStyle(Ink.text2)
                    .padding(.trailing, 6)
            }
            Button(nextTitle, action: next).buttonStyle(.inkBig)
                .keyboardShortcut(step == .trial ? nil : .defaultAction)
                .disabled(blocked)
        }
    }

    private var nextTitle: String {
        switch step {
        case .permissions: return L("继续")
        case .transcription:
            if cloud { return hasKey ? L("继续") : L("保存并继续") }
            return localReady ? L("继续") : L("下载并继续")
        case .trial: return L("开始用")
        }
    }

    private var blocked: Bool {
        switch step {
        case .permissions: return !permissions.requiredSatisfied
        case .transcription: return cloud && !hasKey && key.trimmingCharacters(in: .whitespaces).isEmpty
        case .trial: return false
        }
    }

    private func next() {
        guard !blocked else { return }
        switch step {
        case .permissions: step = .transcription
        case .transcription:
            if cloud {
                do {
                    if !hasKey { try model.keys.save(key, for: provider) }
                } catch {
                    keyError = (error as? LocalizedError)?.errorDescription ?? "\(error)"
                    return
                }
                key = ""
                if let mode = provider.transcriptionMode { model.settings.transcriptionMode = mode }
            } else {
                model.settings.transcriptionMode = .local
                model.models.setUpLocal()
            }
            step = .trial
        case .trial: onFinish()
        }
    }
}
