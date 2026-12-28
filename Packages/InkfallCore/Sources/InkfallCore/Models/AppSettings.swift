import Foundation

/// 全部设置。磁盘格式是 `settings.json`（camelCase key），**必须与现有数据兼容**。
///
/// ⚠️ 刻意不用合成的 `Codable`：Swift 默认的解码语义是「任一字段坏掉 → 整体失败」，
/// 而这里要的是「任一字段缺失/类型错 → 只回落**那一个**字段」，
/// 老配置（比如没有 `appLanguage` 的）才能完整加载而不丢用户其他设置。
public struct AppSettings: Codable, Sendable, Equatable {

    // 粘贴与输出
    public var insertNewlineBetweenSegments = true
    public var focusEditorAfterInsert = true
    /// 每次自动粘贴后补一个换行。默认关 —— 行内听写不该凭空多一个换行。
    public var pasteAppendNewline = false
    /// 听写完把文字直接粘回起录时的那个窗口。
    /// 关掉之后只复制到剪贴板（合成按键一个都不发），落笔的自动粘贴另有开关。
    /// 默认开 —— 这是听写的默认预期，关掉是显式选择。
    public var autoPasteEnabled = true

    // 转写
    /// 默认本机 —— 不需要 key、音频不出机器；云端是显式选择。
    public var transcriptionMode: TranscriptionMode = .local
    public var openAiProviderEnabled = false
    public var groqProviderEnabled = false
    public var geminiProviderEnabled = false
    /// 每家选了哪个转写型号：供应商 → 型号。**只记选过的**，没选过的用默认。
    /// 读写走 `transcriptionModel(for:)` / `setTranscriptionModel`；加一家供应商不用加字段。
    public var transcriptionModels: [String: String] = [:]
    public var selectedLocalModelId = "whisper-tiny"
    /// 引导里先用小模型，这一个在后台下，下好就换上；空串 = 没有在等的。
    /// 存盘是因为 1.5 GB 很可能要跨过一次退出才下得完。
    public var pendingLocalModelId = ""
    public var transcriptionLanguageMode: TranscriptionLanguageMode = .fixed
    public var fixedTranscriptionLanguage: TranscriptionLanguage = .zh
    public var preferredTranscriptionLanguages: [TranscriptionLanguage] = [.zh, .en, .ja]
    public var autoLocalFallbackEnabled = true
    /// 专有名词表。作为 prompt 发给**云端**转写（OpenAI / Groq 都支持）。
    /// ⚠️ 本地路径不用它 —— WhisperKit 带 promptTokens 时第二次转写起一律返回空。
    public var transcriptionVocabulary = defaultVocabulary
    public static let defaultVocabulary = ["落音", "Inkfall"]
    /// 听错的形态 → 正确写法。本地路径靠它纠专有名词（见 `VocabularyCorrector`）。
    public var transcriptionReplacements: [String: String] = [
        "洛因": "落音", "诺音": "落音", "落因": "落音", "inkfull": "Inkfall",
    ]

    // 加工
    /// 默认**开**。没配 key 时云端预设会静默回落到本地 basic 润色
    /// （见 `PostProcessingPolicy`），所以开着不会让任何人踩坑；
    /// 而默认关会让「填了 key 却什么都没变」成为第一个必踩的坑。
    public var postProcessingEnabled = true
    /// 整理和转写用同一家。跟着的那家不会整理（本机、Cohere）时，用 `postProcessingPick`。
    public var postProcessingFollows = true
    /// 单独选的那一家；没选过就是 Groq（加工是高频小请求，它的 gpt-oss-20b 又快又便宜）。
    /// 真正在用的是 `postProcessingProvider`，别直接看这个。
    public var postProcessingPick: CloudProvider = .groq
    public var postProcessingPreset: PostProcessingPreset = .light
    /// 每种整理方式、每家供应商选了哪个型号：预设 → 供应商 → 型号。同样只记选过的。
    public var postProcessingModels: [String: [String: String]] = [:]
    /// Qwen 的 key 是在哪个地区开的。
    public var qwenRegion: QwenRegion = .singapore
    /// 「自定义地址」填的，原样存着；用的时候走 `CustomServer`。
    public var customAddress = ""
    /// 「自定义地址」的型号，每种整理方式都用它。
    public var customModel = ""
    public var customPostProcessingPrompt = ""
    public var processingMemoryContext = ""

    // 面向说话（AirPods 的朝向当手势）
    /// 默认关 —— 它不用按键就会开麦克风，必须是显式选择。
    public var faceToTalkEnabled = false
    /// 转开多少秒算离开。
    public var faceLeaveSeconds = 3.0
    /// 说完停顿多少秒也发送，不用转开；0 = 关。
    public var facePauseSeconds = 3.0
    /// 偏离正前方多少度以内算面向。
    public var faceAngleDegrees = 20.0
    /// 粘完替用户按回车。
    public var faceAutoSend = true
    /// 读不到输入框内容时也按（终端）。默认关：终端里正好弹出确认时，
    /// 这一下回车就是「同意」。
    public var faceSendsUnreadable = false
    /// 只在这个 App 在前台时用（bundle id）；空串 = 任何 App。
    public var faceOnlyApp = AppSettings.defaultFaceApp
    public static let defaultFaceApp = "com.wtome.agenttome"

    // 其他
    public var appLanguage: AppLanguage = .system
    public var micGainBoostEnabled = true
    public var micGainBoostTargetPercent: UInt8 = 80
    public var hasCompletedOnboarding = false

    public init() {}

    /// 还没有 settings.json 时的设置：说的语言跟着系统，系统语言不在三种里就自动检测。
    public static func firstRun(preferredLanguages: [String]) -> AppSettings {
        var settings = AppSettings()
        settings.speak(preferredLanguages.first)
        return settings
    }

    /// 引导里选界面语言。第一次用的人选了哪种，多半也说哪种；老用户重看引导时只换界面。
    public mutating func chooseLanguageInOnboarding(_ language: AppLanguage, preferredLanguages: [String]) {
        appLanguage = language
        guard !hasCompletedOnboarding else { return }
        speak(language == .system ? preferredLanguages.first : language.rawValue)
    }

    private mutating func speak(_ tag: String?) {
        guard let tag else { return }
        if let language = TranscriptionLanguage.detected(tag), [.zh, .en, .ja].contains(language) {
            transcriptionLanguageMode = .fixed
            fixedTranscriptionLanguage = language
        } else {
            transcriptionLanguageMode = .auto
        }
    }

    // MARK: - 容错解码

    private enum K: String, CodingKey {
        case insertNewlineBetweenSegments, focusEditorAfterInsert, pasteAppendNewline
        case autoPasteEnabled
        case transcriptionMode, openAiProviderEnabled, groqProviderEnabled, geminiProviderEnabled
        case transcriptionModels, selectedLocalModelId
        case pendingLocalModelId
        case transcriptionLanguageMode, fixedTranscriptionLanguage, preferredTranscriptionLanguages
        case autoLocalFallbackEnabled, transcriptionVocabulary
        case transcriptionReplacements
        case postProcessingEnabled, postProcessingFollows, postProcessingPick, postProcessingPreset
        case postProcessingModels, qwenRegion, customAddress, customModel
        case customPostProcessingPrompt, processingMemoryContext
        case faceToTalkEnabled, faceLeaveSeconds, facePauseSeconds, faceAngleDegrees
        case faceAutoSend, faceSendsUnreadable, faceOnlyApp
        case appLanguage
        case micGainBoostEnabled, micGainBoostTargetPercent
        case hasCompletedOnboarding
    }

    /// 0.3.0 及以前：一家一个字段。只读不写。
    /// 那时还有 `selected…PostProcessModel` 三个，存了但从来没有生效过，不搬。
    private enum OldKey: String, CodingKey {
        case selectedOpenAiModel, selectedGroqModel, selectedGeminiModel, selectedCohereModel
        case postProcessingPresetModels, postProcessingProvider
    }

    private mutating func adoptOldFields(from decoder: Decoder) {
        guard let c = try? decoder.container(keyedBy: OldKey.self) else { return }
        // 那时整理一定和转写同一家，只有转写那家不会整理时才是单独选的 —— 正好是「跟着，跟不了用这家」。
        if let old = try? c.decode(CloudProvider.self, forKey: .postProcessingProvider) { postProcessingPick = old }
        if transcriptionModels.isEmpty {
            let fields: [(CloudProvider, OldKey)] = [(.openai, .selectedOpenAiModel), (.groq, .selectedGroqModel),
                                                     (.gemini, .selectedGeminiModel), (.cohere, .selectedCohereModel)]
            for (provider, key) in fields {
                transcriptionModels[provider.rawValue] = try? c.decode(String.self, forKey: key)
            }
        }
        if postProcessingModels.isEmpty,
           let presets = try? c.decode([String: [String: String]].self, forKey: .postProcessingPresetModels) {
            let fields: [(CloudProvider, String)] = [(.openai, "openaiModel"), (.groq, "groqModel"), (.gemini, "geminiModel")]
            for (preset, old) in presets {
                for (provider, key) in fields {
                    if let model = old[key] { postProcessingModels[preset, default: [:]][provider.rawValue] = model }
                }
            }
        }
    }

    public init(from decoder: Decoder) throws {
        self.init()
        guard let c = try? decoder.container(keyedBy: K.self) else { return }
        func f<T: Decodable>(_ key: K, _ fallback: T) -> T {
            (try? c.decodeIfPresent(T.self, forKey: key)) ?? fallback
        }

        insertNewlineBetweenSegments = f(.insertNewlineBetweenSegments, insertNewlineBetweenSegments)
        focusEditorAfterInsert = f(.focusEditorAfterInsert, focusEditorAfterInsert)
        pasteAppendNewline = f(.pasteAppendNewline, pasteAppendNewline)
        autoPasteEnabled = f(.autoPasteEnabled, autoPasteEnabled)

        transcriptionMode = f(.transcriptionMode, transcriptionMode)
        openAiProviderEnabled = f(.openAiProviderEnabled, openAiProviderEnabled)
        groqProviderEnabled = f(.groqProviderEnabled, groqProviderEnabled)
        geminiProviderEnabled = f(.geminiProviderEnabled, geminiProviderEnabled)
        transcriptionModels = f(.transcriptionModels, transcriptionModels)
        selectedLocalModelId = f(.selectedLocalModelId, selectedLocalModelId)
        pendingLocalModelId = f(.pendingLocalModelId, pendingLocalModelId)
        transcriptionLanguageMode = f(.transcriptionLanguageMode, transcriptionLanguageMode)
        fixedTranscriptionLanguage = f(.fixedTranscriptionLanguage, fixedTranscriptionLanguage)
        preferredTranscriptionLanguages = f(.preferredTranscriptionLanguages,
                                            preferredTranscriptionLanguages)
        autoLocalFallbackEnabled = f(.autoLocalFallbackEnabled, autoLocalFallbackEnabled)
        transcriptionVocabulary = f(.transcriptionVocabulary, transcriptionVocabulary)
        transcriptionReplacements = f(.transcriptionReplacements, transcriptionReplacements)

        postProcessingEnabled = f(.postProcessingEnabled, postProcessingEnabled)
        postProcessingFollows = f(.postProcessingFollows, postProcessingFollows)
        postProcessingPick = f(.postProcessingPick, postProcessingPick)
        postProcessingPreset = f(.postProcessingPreset, postProcessingPreset)
        postProcessingModels = f(.postProcessingModels, postProcessingModels)
        qwenRegion = f(.qwenRegion, qwenRegion)
        customAddress = f(.customAddress, customAddress)
        customModel = f(.customModel, customModel)
        adoptOldFields(from: decoder)
        customPostProcessingPrompt = f(.customPostProcessingPrompt, customPostProcessingPrompt)
        processingMemoryContext = f(.processingMemoryContext, processingMemoryContext)

        faceToTalkEnabled = f(.faceToTalkEnabled, faceToTalkEnabled)
        faceLeaveSeconds = f(.faceLeaveSeconds, faceLeaveSeconds)
        facePauseSeconds = f(.facePauseSeconds, facePauseSeconds)
        faceAngleDegrees = f(.faceAngleDegrees, faceAngleDegrees)
        faceAutoSend = f(.faceAutoSend, faceAutoSend)
        faceSendsUnreadable = f(.faceSendsUnreadable, faceSendsUnreadable)
        faceOnlyApp = f(.faceOnlyApp, faceOnlyApp)

        appLanguage = f(.appLanguage, appLanguage)
        micGainBoostEnabled = f(.micGainBoostEnabled, micGainBoostEnabled)
        micGainBoostTargetPercent = f(.micGainBoostTargetPercent, micGainBoostTargetPercent)

        // ⚠️ 与其他字段相反：**缺失时默认 true**。
        // 现有的 settings.json 没有这个 key 说明是老用户，不该再弹一次引导。
        hasCompletedOnboarding = f(.hasCompletedOnboarding, true)
    }

    // MARK: - Sanitize

    /// 把非法/过期的值收拾回合法状态。load 与 save 两侧都要跑。
    public mutating func sanitize() {
        // 下架的型号丢掉，就回到默认了。不认识的供应商是更新的版本写的，留着不动。
        func offered(_ provider: String, _ model: String, _ table: (CloudProvider) -> [String]) -> Bool {
            CloudProvider(rawValue: provider).map { table($0).contains(model) } ?? true
        }
        transcriptionModels = transcriptionModels.filter { offered($0.key, $0.value, ProviderModels.transcription) }
        postProcessingModels = postProcessingModels
            .mapValues { $0.filter { offered($0.key, $0.value, ProviderModels.postProcessing) } }
            .filter { !$0.value.isEmpty }
        if preferredTranscriptionLanguages.isEmpty {
            preferredTranscriptionLanguages = [.zh, .en, .ja]
        }
        // 迁移而不是清零：原生版换了推理运行时，模型 id 表也跟着变了，
        // 直接回落默认会把用户选过的档位悄悄降级。
        selectedLocalModelId = LocalModels.migrate(id: selectedLocalModelId)
        if LocalModels.definition(id: pendingLocalModelId) == nil || pendingLocalModelId == selectedLocalModelId {
            pendingLocalModelId = ""
        }
        processingMemoryContext = String(processingMemoryContext.prefix(8000))
        faceLeaveSeconds = min(max(faceLeaveSeconds, 0.5), 10)
        facePauseSeconds = min(max(facePauseSeconds, 0), 10)
        faceAngleDegrees = min(max(faceAngleDegrees, 5), 45)
        // 提示词会占解码上下文，词表必须有上限；顺带去空去重。
        var seenVocabulary = Set<String>()
        transcriptionVocabulary = transcriptionVocabulary
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seenVocabulary.insert($0).inserted }
            .prefix(32)
            .map { String($0.prefix(40)) }
        // 空键会把整段文本炸成逐字插入；自反规则纯属浪费。
        transcriptionReplacements = transcriptionReplacements.filter {
            !$0.key.trimmingCharacters(in: .whitespaces).isEmpty && $0.key != $0.value
        }

        if !CloudProvider.postProcessing.contains(postProcessingPick) { postProcessingPick = .groq }
    }

    // MARK: - 整理用谁

    /// 整理能跟着的那一家：转写用的、而且会整理的。没有就是 nil，只能单独选。
    public var followableProvider: CloudProvider? {
        transcriptionMode.cloudProviderForSelfTest.flatMap { CloudProvider.postProcessing.contains($0) ? $0 : nil }
    }

    /// 真正拿来整理的那一家。写它等于单独选一家。
    public var postProcessingProvider: CloudProvider {
        get { postProcessingFollows ? followableProvider ?? postProcessingPick : postProcessingPick }
        set { postProcessingChoice = newValue }
    }

    /// 「用谁来整理」选着的那一项；nil = 和转写同一家。
    public var postProcessingChoice: CloudProvider? {
        get { postProcessingFollows && followableProvider != nil ? nil : postProcessingPick }
        set {
            postProcessingFollows = newValue == nil
            if let newValue { postProcessingPick = newValue }
        }
    }

    /// 某家转写用哪个型号。存着的不在表里就用默认。
    public func transcriptionModel(for provider: CloudProvider) -> String {
        let offered = ProviderModels.transcription(provider)
        return transcriptionModels[provider.rawValue].flatMap { offered.contains($0) ? $0 : nil } ?? offered.first ?? ""
    }

    public mutating func setTranscriptionModel(_ model: String, for provider: CloudProvider) {
        transcriptionModels[provider.rawValue] = model
    }

    /// 这份配置真正会调用的云供应商 —— 只碰（也只向 Keychain 索要）在用的
    /// 那几个 key，而不是每个供应商都读一遍。
    public var activeCloudProviders: Set<CloudProvider> {
        var providers = Set<CloudProvider>()
        if let t = transcriptionMode.cloudProviderForSelfTest { providers.insert(t) }
        if postProcessingEnabled { providers.insert(postProcessingProvider) }
        return providers
    }
}
