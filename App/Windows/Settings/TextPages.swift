import SwiftUI
import InkfallCore

// MARK: - 转写

struct TranscriptionPage: View {
    @Bindable var model: HubModel
    private static let providers: [CloudProvider] = [.cohere, .groq, .openai, .gemini]

    private var provider: CloudProvider? { model.settings.transcriptionMode.cloudProviderForSelfTest }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageHead(step: .transcription) {
                InkSegments(options: [(true, "本机"), (false, "云端")], selection: provider == nil) { local in
                    guard local != (provider == nil) else { return }
                    // 已经配了 key 的优先；一个都没配就默认 Groq（又快又便宜）。
                    let preferred = Self.providers.first(where: model.keys.isConfigured) ?? .groq
                    model.settings.transcriptionMode = local ? .local : preferred.transcriptionMode
                }
            }
            if provider == nil { local } else { cloud }
            SettingRow(title: "说的语言", note: "只说一种语言时固定下来，短句更不容易认错。") {
                Picker("说的语言", selection: language) {
                    ForEach([TranscriptionLanguage.zh, .en, .ja], id: \.rawValue) { Text($0.nativeLabel).tag($0.rawValue) }
                    Text("自动检测").tag("auto")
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
                          pick: { model.settings.transcriptionMode = p.transcriptionMode }) { keyState(p) }
                if p == provider { details(p) }
            }
        }
        SettingRow(title: "连不上时改用本机", note: fallbackNote.0, noteColor: fallbackNote.1 ? Ink.warn : Ink.text2, ruled: false) {
            InkSwitch(label: "连不上时改用本机", isOn: model.binding(\.autoLocalFallbackEnabled))
        }
        .padding(.top, 8)
    }

    private var fallbackNote: (String, Bool) {
        guard let entry = model.models.selected else { return ("", false) }
        return entry.downloaded ? ("用 \(entry.model.name)，已下载。key 不对或额度用完时会告诉你。", false)
                                : ("要用 \(entry.model.name)，还没下载。先切到「本机」下载。", model.settings.autoLocalFallbackEnabled)
    }

    private func keyState(_ p: CloudProvider) -> some View {
        let (text, color): (String, Color) =
            model.keys.isFromEnvironment(p) ? ("key 来自环境变量", Ink.ok)
            : model.keys.isConfigured(p) ? ("key 已存好", Ink.ok)
            : model.keys.isMissing(p) ? ("没有 key", p == provider ? Ink.warn : Ink.text2) : ("", Ink.text2)
        return Text(text).font(.system(size: 12)).foregroundStyle(color)
    }

    private func details(_ p: CloudProvider) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingRow(title: "模型", ruled: false, minHeight: 38) {
                Picker("模型", selection: modelBinding(p)) {
                    ForEach(options(p), id: \.self) { Text($0).tag($0) }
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
        case .cohere: return "会去掉「嗯」和重复的词。免费 key 每分钟 20 次、每月 1000 次。"
        case .groq: return "key 以 gsk_ 开头，整段粘进来也行。"
        case .openai, .gemini: return nil
        }
    }

    private func options(_ p: CloudProvider) -> [String] {
        switch p {
        case .openai: return ProviderModels.openAITranscription
        case .groq: return ProviderModels.groqTranscription
        case .gemini: return ProviderModels.geminiTranscription
        case .cohere: return ProviderModels.cohereTranscription
        }
    }

    private func modelBinding(_ p: CloudProvider) -> Binding<String> {
        switch p {
        case .openai: return model.binding(\.selectedOpenAiModel)
        case .groq: return model.binding(\.selectedGroqModel)
        case .gemini: return model.binding(\.selectedGeminiModel)
        case .cohere: return model.binding(\.selectedCohereModel)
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
        if let error = model.models.lastError { NoteText("没下载成功：\(error)", color: Ink.warn).padding(.top, 10) }
        if let pending = LocalModels.definition(id: model.settings.pendingLocalModelId) {
            NoteText("\(pending.name) 下好后会自动换上。").padding(.top, 10)
        }
        NoteText("声音不离开这台 Mac。5 分钟不用，模型会自己从内存里退出。").padding(.top, 10).padding(.bottom, 14)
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
                Button("删除") { model.models.delete(entry.id) }.buttonStyle(.ink).disabled(model.models.busy != nil)
            } else {
                Button("下载") { model.models.download(entry.id) }.buttonStyle(.ink).disabled(model.models.busy != nil)
            }
        }
    }

    private static let traits = ["whisper-tiny": "最快", "whisper-turbo": "又快又准", "whisper-large": "最稳，慢一些"]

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
        .accessibilityElement().accessibilityLabel("下载进度").accessibilityValue("\(Int(value * 100))%")
    }
}

// MARK: - 整理

struct ProcessingPage: View {
    @Bindable var model: HubModel

    private static let said = "嗯那个，明天下午三点的会改到四点吧，然后，然后你帮我跟小林说一声，对了还有那个报价单也要带上。"
    /// 写死的示例，不调模型：选之前先看得见各是什么样。
    private static let landed: [PostProcessingPreset: String] = [
        .basic: "明天下午三点的会改到四点吧，然后你帮我跟小林说一声，对了还有那个报价单也要带上。",
        .light: "明天下午三点的会改到四点吧，你帮我跟小林说一声。对了，报价单也要带上。",
        .clean: "明天下午三点的会改到四点，帮我跟小林说一声，报价单也要带上。",
        .polish: "明天下午三点的会议改到四点，请帮我告知小林，并带上报价单。",
        .summary: "明天的会从三点改到四点；告诉小林；带报价单。",
        .email: "你好，\n明天下午三点的会议改到四点。麻烦转告小林，并带上报价单。\n谢谢！",
        .notes: "· 会议：明天 15:00 改到 16:00\n· 转告小林\n· 带报价单",
        .meeting: "变更：会议由明天 15:00 改为 16:00\n待办：转告小林；准备报价单",
    ]

    var body: some View {
        let on = model.settings.postProcessingEnabled
        VStack(alignment: .leading, spacing: 0) {
            PageHead(step: .processing) {
                InkSwitch(label: "整理", isOn: model.binding(\.postProcessingEnabled))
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

            NoteText("不到 3 秒、不足 10 个字，或者连不上时，用基础整理。文字不会丢。")
                .padding(.top, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .top) { Rectangle().fill(Ink.line).frame(height: 1) }
                .padding(.top, model.settings.postProcessingPreset.isLocal ? 18 : 0)
        }
    }

    private var example: some View {
        let preset = model.settings.postProcessingPreset
        return VStack(alignment: .leading, spacing: 5) {
            Text("你说的").font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.text2)
            Text(Self.said).font(.system(size: 14)).lineSpacing(5).foregroundStyle(Ink.text2)
                .fixedSize(horizontal: false, vertical: true)
            Rectangle().fill(Ink.line).frame(height: 1).padding(.vertical, 10)
            if model.settings.postProcessingEnabled, preset == .custom {
                Text("按你写的要求整理").font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.text2)
                TextField("例如：译成英文，保持语气。", text: model.binding(\.customPostProcessingPrompt), axis: .vertical)
                    .font(.system(size: 13)).lineLimit(4...8)
                    .padding(.vertical, 7).inkField()
                // 自定义**刻意不带**「保持原语言」那条规则 —— 用户完全可能就是要翻译。
                NoteText("别的几种都保持你说的语言，这里写了翻译就会翻译。")
            } else {
                Text("落下来的").font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.text2)
                Text(model.settings.postProcessingEnabled ? Self.landed[preset] ?? "" : Self.said)
                    .font(.system(size: 16)).lineSpacing(6).foregroundStyle(Ink.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private static let traits = [
        "gpt-6-luna": "快，最便宜", "gpt-6.1-terra": "文笔更自然", "gpt-6.2-sol": "最强，慢一些",
        "openai/gpt-oss-20b": "最快", "openai/gpt-oss-120b": "更强",
        "gemini-3.5-flash-lite": "快", "gemini-helium": "更强",
    ]

    /// 整理跟着转写用同一家；本机和 Cohere 只会转写，才要另选。
    private var provider: some View {
        let mode = model.settings.transcriptionMode
        let current = model.settings.postProcessingProvider
        let preset = model.settings.postProcessingPreset
        let missing = model.keys.isMissing(current)
        let why = mode == .local ? "本机只做转写，所以这里另选一家。整理时文字会发给它。"
            : mode == .cohere ? "Cohere 只做转写，所以这里另选一家。" : "和转写用同一家。"
        return VStack(spacing: 0) {
            SettingRow(title: "用谁来整理", note: missing ? "\(current.label) 还没有 key，先用基础整理。" : why,
                       noteColor: missing ? Ink.warn : Ink.text2) {
                if mode == .local || mode == .cohere {
                    Picker("用谁来整理", selection: model.binding(\.postProcessingProvider)) {
                        ForEach(CloudProvider.postProcessing, id: \.self) { Text($0.label).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                } else {
                    Text(current.label).font(.system(size: 13, weight: .semibold)).foregroundStyle(Ink.text)
                }
            }
            SettingRow(title: "模型", note: "只用在「\(preset.label)」上，别的整理方式各记各的。",
                       ruled: false, minHeight: 40) {
                Picker("模型", selection: Binding(
                    get: { model.settings.postProcessingModel(for: preset) },
                    set: { model.settings.setPostProcessingModel($0, for: preset) })) {
                    ForEach(ProviderModels.postProcessing(current), id: \.self) { id in
                        Text([id, Self.traits[id]].compactMap { $0 }.joined(separator: " · ")
                             + (ProviderModels.notRecommended.contains(id) ? "（不推荐）" : "")).tag(id)
                    }
                }
                .labelsHidden().fixedSize()
            }
            SettingRow(title: "API key", ruled: false, minHeight: 40) { KeyEntry(provider: current) }
        }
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
                BrokenNotice(text: "没有辅助功能权限，粘不回去，现在只会放进剪贴板。") { model.selection = .permissions }
            }
            ChoiceList {
                ChoiceRow(title: "粘回说话时的那个窗口", note: "说完切去别处也没关系，文字会回到原来的光标处。",
                          isOn: paste, first: true, minHeight: 62) { model.settings.autoPasteEnabled = true }
                ChoiceRow(title: "只放进剪贴板", note: "不替你按任何键，自己按 ⌘V。",
                          isOn: !paste, minHeight: 62) { model.settings.autoPasteEnabled = false }
            }
            SettingRow(title: "每说一段换一行", note: "连着说几段时，每段各占一行。", ruled: false) {
                InkSwitch(label: "每说一段换一行", isOn: model.binding(\.pasteAppendNewline))
            }
            .padding(.top, 12)
            (Text(model.settings.pasteAppendNewline ? "明天下午三点的会改到四点吧。\n报价单也要带上。\n"
                                                    : "明天下午三点的会改到四点吧。报价单也要带上。")
                + Text(verbatim: "|").foregroundStyle(Ink.accent))
                .font(.system(size: 15)).lineSpacing(6).foregroundStyle(Ink.text)
            .frame(maxWidth: .infinity, minHeight: 80, alignment: .topLeading)
            .padding(.horizontal, 18).padding(.vertical, 16)
            .background(Ink.card, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Ink.line))
            .padding(.top, 6)
            .accessibilityLabel("预览")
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
            NoteText("打开以后这里会自己更新，不用重启。")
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
                Text("已打开").font(.system(size: 13)).foregroundStyle(Ink.ok)
            } else {
                Button(asks ? "允许" : "去系统设置打开") { model.permissions.request(p) }.buttonStyle(.inkPrimary)
            }
        }
        .padding(18)
        .background(granted ? Ink.card : Ink.warnSoft, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(granted ? Ink.line : Ink.warn))
    }
}
