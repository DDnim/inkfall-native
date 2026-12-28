import SwiftUI
import InkfallCore

// MARK: - 转写

struct TranscriptionPage: View {
    @Bindable var model: HubModel
    private static let providers = CloudProvider.transcription

    private var provider: CloudProvider? { model.settings.transcriptionMode.cloudProviderForSelfTest }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageHead(step: .transcription) {
                InkSegments(options: [(true, L("本机")), (false, L("云端"))], selection: provider == nil) { local in
                    guard local != (provider == nil) else { return }
                    // 已经配了 key 的优先；一个都没配就默认 Groq（又快又便宜）。
                    let preferred = Self.providers.first(where: model.keys.isConfigured) ?? .groq
                    model.settings.transcriptionMode = local ? .local : preferred.transcriptionMode ?? .groq
                }
            }
            if provider == nil { local } else { cloud }
            SettingRow(title: L("说的语言"), note: L("只说一种语言时固定下来，短句更不容易认错。")) {
                Picker(L("说的语言"), selection: language) {
                    ForEach([TranscriptionLanguage.zh, .en, .ja], id: \.rawValue) { Text($0.nativeLabel).tag($0.rawValue) }
                    Text(L("自动检测")).tag("auto")
                }
                .labelsHidden().fixedSize()
            }
        }
    }

    // MARK: 云端

    @ViewBuilder private var cloud: some View {
        ChoiceList {
            ForEach(Self.providers, id: \.self) { p in
                ChoiceRow(title: p.label, isOn: p == provider, first: p == Self.providers.first,
                          pick: { model.settings.transcriptionMode = p.transcriptionMode ?? .local }) { keyState(p) }
                if p == provider { details(p) }
            }
        }
        SettingRow(title: L("连不上时改用本机"), note: fallbackNote.0, noteColor: fallbackNote.1 ? Ink.warn : Ink.text2, ruled: false) {
            InkSwitch(label: L("连不上时改用本机"), isOn: model.binding(\.autoLocalFallbackEnabled))
        }
        .padding(.top, 8)
    }

    private var fallbackNote: (String, Bool) {
        guard let entry = model.models.selected else { return ("", false) }
        return entry.downloaded ? (L("用 \(entry.model.name)，已下载。key 不对或额度用完时会告诉你。"), false)
                                : (L("要用 \(entry.model.name)，还没下载。先切到「本机」下载。"), model.settings.autoLocalFallbackEnabled)
    }

    private func keyState(_ p: CloudProvider) -> some View {
        let (text, color): (String, Color) =
            model.keys.isFromEnvironment(p) ? (L("key 来自环境变量"), Ink.ok)
            : model.keys.isConfigured(p) ? (L("key 已存好"), Ink.ok)
            : model.keys.isMissing(p) ? (L("没有 key"), p == provider ? Ink.warn : Ink.text2) : ("", Ink.text2)
        return Text(text).font(.system(size: 12)).foregroundStyle(color)
    }

    private func details(_ p: CloudProvider) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingRow(title: L("模型"), ruled: false, minHeight: 38) {
                Picker(L("模型"), selection: Binding(
                    get: { model.settings.transcriptionModel(for: p) },
                    set: { model.settings.setTranscriptionModel($0, for: p) })) {
                    ForEach(ProviderModels.transcription(p), id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden().fixedSize()
            }
            SettingRow(title: "API key", ruled: false, minHeight: 38) { KeyEntry(provider: p) }
            if let note = note(p) { NoteText(note).padding(.top, 2) }
        }
        .padding(.leading, 40).padding(.trailing, 14).padding(.bottom, 12)
    }

    private func note(_ p: CloudProvider) -> String? {
        switch p {
        case .cohere: return L("会去掉「嗯」和重复的词。免费 key 每分钟 20 次、每月 1000 次。")
        case .groq: return L("key 以 gsk_ 开头，整段粘进来也行。")
        case .openrouter: return L("声音先到 OpenRouter，再转给运行这个型号的公司。一把 key 转写和整理都能用。")
        case .xai: return L("做 Grok 的那家，和 Groq 不是一家。key 在 console.x.ai 拿。")
        case .elevenlabs: return L("会去掉口头禅。每次都带上专有名词表，每小时因此多收 0.05 美元（原价 0.20）。")
        case .openai, .gemini, .deepseek, .anthropic, .mistral, .qwen, .custom: return nil
        }
    }

    // MARK: 本机

    @ViewBuilder private var local: some View {
        ChoiceList {
            ForEach(model.models.entries) { entry in
                ChoiceRow(title: entry.model.name, isOn: entry.id == model.models.selectedID,
                          first: entry.id == model.models.entries.first?.id,
                          pick: { model.models.select(entry.id) }) { modelState(entry) }
            }
        }
        if let error = model.models.lastError { NoteText(L("没下载成功：\(error)"), color: Ink.warn).padding(.top, 10) }
        if let pending = LocalModels.definition(id: model.settings.pendingLocalModelId) {
            NoteText(L("\(pending.name) 下好后会自动换上。")).padding(.top, 10)
        }
        NoteText(L("声音不离开这台 Mac。5 分钟不用，模型会自己从内存里退出。")).padding(.top, 10).padding(.bottom, 14)
    }

    @ViewBuilder private func modelState(_ entry: ModelCatalog.Entry) -> some View {
        let size = entry.sizeText.replacingOccurrences(of: "~", with: "")
        if let progress = entry.progress {
            Text("\(size) · \(Int(progress * 100))%").font(.system(size: 12)).monospacedDigit().foregroundStyle(Ink.text2)
            ProgressBar(value: progress).frame(width: 92, height: 4)
        } else {
            Text([Self.traits[entry.id], size].compactMap { $0 }.joined(separator: " · "))
                .font(.system(size: 12)).foregroundStyle(Ink.text2)
            if entry.downloaded {
                Button(L("删除")) { model.models.delete(entry.id) }.buttonStyle(.ink).disabled(model.models.busy != nil)
            } else {
                Button(L("下载")) { model.models.download(entry.id) }.buttonStyle(.ink).disabled(model.models.busy != nil)
            }
        }
    }

    private static var traits: [String: String] { ["whisper-tiny": L("最快"), "whisper-turbo": L("又快又准"), "whisper-large": L("最稳，慢一些")] }

    /// 自动，或固定成中 / 英 / 日。
    ///
    /// 固定模式每段都直接给语言码；自动模式靠前两段一致的检测结果锁定整场
    /// （`SessionLanguageLock`）。短句在自动下经常判错。
    private var language: Binding<String> {
        Binding(
            get: { model.settings.transcriptionLanguageMode == .fixed ? model.settings.fixedTranscriptionLanguage.rawValue : "auto" },
            set: { value in
                if let language = TranscriptionLanguage(rawValue: value) {
                    model.settings.transcriptionLanguageMode = .fixed
                    model.settings.fixedTranscriptionLanguage = language
                } else {
                    model.settings.transcriptionLanguageMode = .auto
                }
            })
    }
}

struct ProgressBar: View {
    let value: Double
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Ink.off)
                Capsule().fill(Ink.accentFill).frame(width: g.size.width * min(max(value, 0), 1))
            }
        }
        .accessibilityElement().accessibilityLabel(L("下载进度")).accessibilityValue("\(Int(value * 100))%")
    }
}

// MARK: - 整理

struct ProcessingPage: View {
    @Bindable var model: HubModel

    private static var said: String { L("嗯那个，明天下午三点的会改到四点吧，然后，然后你帮我跟小林说一声，对了还有那个报价单也要带上。") }
    /// 写死的示例，不调模型：选之前先看得见各是什么样。
    private static var landed: [PostProcessingPreset: String] { [
        .basic: L("明天下午三点的会改到四点吧，然后你帮我跟小林说一声，对了还有那个报价单也要带上。"),
        .light: L("明天下午三点的会改到四点吧，你帮我跟小林说一声。对了，报价单也要带上。"),
        .clean: L("明天下午三点的会改到四点，帮我跟小林说一声，报价单也要带上。"),
        .polish: L("明天下午三点的会议改到四点，请帮我告知小林，并带上报价单。"),
        .summary: L("明天的会从三点改到四点；告诉小林；带报价单。"),
        .email: L("你好，\n明天下午三点的会议改到四点。麻烦转告小林，并带上报价单。\n谢谢！"),
        .notes: L("· 会议：明天 15:00 改到 16:00\n· 转告小林\n· 带报价单"),
        .meeting: L("变更：会议由明天 15:00 改为 16:00\n待办：转告小林；准备报价单"),
    ] }

    var body: some View {
        let on = model.settings.postProcessingEnabled
        VStack(alignment: .leading, spacing: 0) {
            PageHead(step: .processing) {
                InkSwitch(label: L("整理"), isOn: model.binding(\.postProcessingEnabled))
            }
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 22) {
                    ChoiceList {
                        ForEach(PostProcessingPreset.allCases, id: \.self) { preset in
                            ChoiceRow(title: preset.label, isOn: preset == model.settings.postProcessingPreset,
                                      first: preset == .basic, minHeight: 38) {
                                model.settings.postProcessingPreset = preset
                            }
                        }
                    }
                    .frame(width: 168)
                    example
                }
                if !model.settings.postProcessingPreset.isLocal { provider.padding(.top, 18) }
            }
            .disabled(!on).opacity(on ? 1 : 0.4)

            NoteText(L("不到 3 秒、不足 10 个字，或者连不上时，用基础整理。文字不会丢。"))
                .padding(.top, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .top) { Rectangle().fill(Ink.line).frame(height: 1) }
                .padding(.top, model.settings.postProcessingPreset.isLocal ? 18 : 0)
        }
    }

    private var example: some View {
        let preset = model.settings.postProcessingPreset
        return VStack(alignment: .leading, spacing: 5) {
            Text(L("你说的")).font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.text2)
            Text(Self.said).font(.system(size: 14)).lineSpacing(5).foregroundStyle(Ink.text2)
                .fixedSize(horizontal: false, vertical: true)
            Rectangle().fill(Ink.line).frame(height: 1).padding(.vertical, 10)
            if model.settings.postProcessingEnabled, preset == .custom {
                Text(L("按你写的要求整理")).font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.text2)
                TextField(L("例如：译成英文，保持语气。"), text: model.binding(\.customPostProcessingPrompt), axis: .vertical)
                    .font(.system(size: 13)).lineLimit(4...8)
                    .padding(.vertical, 7).inkField()
                // 自定义**刻意不带**「保持原语言」那条规则 —— 用户完全可能就是要翻译。
                NoteText(L("别的几种都保持你说的语言，这里写了翻译就会翻译。"))
            } else {
                Text(L("落下来的")).font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.text2)
                Text(model.settings.postProcessingEnabled ? Self.landed[preset] ?? "" : Self.said)
                    .font(.system(size: 16)).lineSpacing(6).foregroundStyle(Ink.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private static var traits: [String: String] { [
        "gpt-6-luna": L("快，最便宜"), "gpt-6.1-terra": L("文笔更自然"), "gpt-6.2-sol": L("最强，慢一些"),
        "openai/gpt-oss-20b": L("最快"), "openai/gpt-oss-120b": L("更强"),
        "gemini-3.5-flash-lite": L("快"), "gemini-helium": L("更强"),
        "deepseek/deepseek-v4.1-flash": L("最便宜"),
        "deepseek-flash": L("快"), "deepseek-v4-pro": L("更强"),
        "claude-haiku-5-5": L("快"), "claude-sonnet-5-6": L("更强，慢一些"),
        "mistral-small-2603": L("快"), "mistral-large-4-0": L("更强，慢一些"),
        "qwen3.8-flash": L("快"), "qwen4-max": L("更强"),
    ] }

    private static func note(_ p: CloudProvider) -> String? {
        switch p {
        case .openrouter: return L("文字先到 OpenRouter，再转给运行这个型号的公司。")
        case .deepseek: return DeepSeekPeak.note()
        case .qwen: return L("阿里云的 Qwen，key 在百炼控制台拿。")
        case .openai, .groq, .gemini, .cohere, .xai, .elevenlabs, .anthropic, .mistral, .custom: return nil
        }
    }

    /// 默认和转写同一家，也可以单独选。转写那家不会整理（本机、Cohere、xAI、ElevenLabs）时没有「同一家」这一项。
    private var provider: some View {
        let speech = model.settings.transcriptionMode.cloudProviderForSelfTest
        let same = model.settings.followableProvider
        let current = model.settings.postProcessingProvider
        let preset = model.settings.postProcessingPreset
        let gap = model.settings.processingGap(missingKeys: model.keys.isMissing(current) ? [current] : [])
        let why = same != nil ? (model.settings.postProcessingChoice == nil ? L("换了转写，这里跟着换。") : L("单独选的，换了转写也不变。"))
            : speech.map { L("\($0.label) 只做转写，所以这里另选一家。") } ?? L("本机只做转写，所以这里另选一家。整理时文字会发给它。")
        return VStack(spacing: 0) {
            SettingRow(title: L("用谁来整理"), note: gap.map(Self.before) ?? why,
                       noteColor: gap == nil ? Ink.text2 : Ink.warn) {
                Picker(L("用谁来整理"), selection: model.binding(\.postProcessingChoice)) {
                    if let same {
                        Text(L("和转写同一家（\(same.label)）")).tag(CloudProvider?.none)
                        Divider()
                    }
                    ForEach(CloudProvider.postProcessing, id: \.self) { p in
                        if p == .custom { Divider() }
                        Text(p == .custom ? L("自定义地址（Ollama、LM Studio 等）") : p.label).tag(CloudProvider?.some(p))
                    }
                }
                .labelsHidden().fixedSize()
            }
            if current == .qwen {
                SettingRow(title: L("地区"), note: L("选开 key 时的那个地区，两地的 key 不通用。"), ruled: false, minHeight: 40) {
                    Picker(L("地区"), selection: model.binding(\.qwenRegion)) {
                        ForEach(QwenRegion.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                }
            }
            if current == .custom { customServer } else { modelRow(current, preset) }
            SettingRow(title: "API key", note: current.needsKey ? nil : L("服务器不要 key 就空着。"),
                       ruled: false, minHeight: 40) { KeyEntry(provider: current) }
            if let note = Self.note(current) {
                NoteText(note)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 2).padding(.bottom, 12)
            }
        }
    }

    private static func before(_ gap: ProcessingGap) -> String {
        if case .missingKey(let provider) = gap { return L("\(provider.label) 还没有 key，先用基础整理。") }
        return L("填好之前，先用基础整理。")
    }

    private func modelRow(_ current: CloudProvider, _ preset: PostProcessingPreset) -> some View {
        SettingRow(title: L("模型"), note: L("只用在「\(preset.label)」上，别的整理方式各记各的。"),
                   ruled: false, minHeight: 40) {
            Picker(L("模型"), selection: Binding(
                get: { model.settings.postProcessingModel(for: preset) },
                set: { model.settings.setPostProcessingModel($0, for: preset) })) {
                ForEach(ProviderModels.postProcessing(current), id: \.self) { id in
                    Text([id, Self.traits[id]].compactMap { $0 }.joined(separator: " · ")
                         + (ProviderModels.notRecommended.contains(id) ? L("（不推荐）") : "")).tag(id)
                }
            }
            .labelsHidden().fixedSize()
        }
    }

    private var customServer: some View {
        let (note, bad) = addressNote
        return VStack(spacing: 0) {
            SettingRow(title: L("地址"), note: note, noteColor: bad ? Ink.warn : Ink.text2, ruled: false, minHeight: 40) {
                field("http://localhost:11434", L("地址"), \.customAddress)
            }
            SettingRow(title: L("模型"), note: L("每种整理方式都用它。名字照服务器上的写。"), ruled: false, minHeight: 40) {
                field(L("例：qwen3:8b"), L("模型"), \.customModel)
            }
        }
    }

    private func field(_ prompt: String, _ label: String, _ path: WritableKeyPath<AppSettings, String>) -> some View {
        TextField(prompt, text: model.binding(path))
            .font(.system(size: 12, design: .monospaced)).autocorrectionDisabled()
            .inkField().frame(width: 270).accessibilityLabel(label)
    }

    /// 地址下面那句：不对就说哪里不对，对了就说文字会去哪儿。
    private var addressNote: (String, Bool) {
        let server: CustomServer
        do { server = try CustomServer(model.settings.customAddress) } catch {
            switch error {
            case .empty: return (L("带不带 /v1 都行。"), false)
            case .malformed: return (L("看不懂这个地址，例：http://localhost:11434"), true)
            case .needsHTTPS: return (L("不在本机或局域网上的，要用 https。"), true)
            }
        }
        if server.staysOnThisMac(model: model.settings.customModel) { return (L("文字留在这台 Mac 上。"), false) }
        if server.goesToOllamaCloud(model: model.settings.customModel) {
            return (L("这个型号在 Ollama 的云端跑，文字会离开这台 Mac。"), false)
        }
        return (L("文字会发到 \(server.host)。"), false)
    }
}

// MARK: - 落字

struct LandingPage: View {
    @Bindable var model: HubModel

    var body: some View {
        let paste = model.settings.autoPasteEnabled
        VStack(alignment: .leading, spacing: 0) {
            PageHead(step: .landing)
            if paste, !model.permissions.isGranted(.accessibility) {
                BrokenNotice(text: L("没有辅助功能权限，粘不回去，现在只会放进剪贴板。")) { model.selection = .permissions }
            }
            ChoiceList {
                ChoiceRow(title: L("粘回说话时的那个窗口"), note: L("说完切去别处也没关系，文字会回到原来的光标处。"),
                          isOn: paste, first: true, minHeight: 62) { model.settings.autoPasteEnabled = true }
                ChoiceRow(title: L("只放进剪贴板"), note: L("不替你按任何键，自己按 ⌘V。"),
                          isOn: !paste, minHeight: 62) { model.settings.autoPasteEnabled = false }
            }
            SettingRow(title: L("每说一段换一行"), note: L("连着说几段时，每段各占一行。"), ruled: false) {
                InkSwitch(label: L("每说一段换一行"), isOn: model.binding(\.pasteAppendNewline))
            }
            .padding(.top, 12)
            (Text(model.settings.pasteAppendNewline ? L("明天下午三点的会改到四点吧。\n报价单也要带上。\n")
                                                    : L("明天下午三点的会改到四点吧。报价单也要带上。"))
                + Text(verbatim: "|").foregroundStyle(Ink.accent))
                .font(.system(size: 15)).lineSpacing(6).foregroundStyle(Ink.text)
            .frame(maxWidth: .infinity, minHeight: 80, alignment: .topLeading)
            .padding(.horizontal, 18).padding(.vertical, 16)
            .background(Ink.card, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Ink.line))
            .padding(.top, 6)
            .accessibilityLabel(L("预览"))
        }
    }
}

// MARK: - 权限

struct PermissionsPage: View {
    @Bindable var model: HubModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PageHead(step: .permissions).padding(.bottom, -12)
            ForEach(Permission.allCases, id: \.self, content: card)
            NoteText(L("打开以后这里会自己更新，不用重启。"))
        }
    }

    private func card(_ p: Permission) -> some View {
        let granted = model.permissions.isGranted(p)
        let asks = p == .microphone && model.permissions.canAskForMicrophone
        return HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(p.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Ink.text)
                NoteText(p.why)
            }
            Spacer(minLength: 0)
            if granted {
                Text(L("已打开")).font(.system(size: 13)).foregroundStyle(Ink.ok)
            } else {
                Button(asks ? L("允许") : L("去系统设置打开")) { model.permissions.request(p) }.buttonStyle(.inkPrimary)
            }
        }
        .padding(18)
        .background(granted ? Ink.card : Ink.warnSoft, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(granted ? Ink.line : Ink.warn))
    }
}
