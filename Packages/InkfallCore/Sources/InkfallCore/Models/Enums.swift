import Foundation

// MARK: - 转写模式

public enum TranscriptionMode: String, Codable, Sendable, CaseIterable {
    case openai, groq, gemini, cohere, openrouter, xai, elevenlabs, local

    /// 对应的云供应商；local 没有。两边的名字是同一个。
    public var cloudProviderForSelfTest: CloudProvider? {
        CloudProvider(rawValue: rawValue)
    }
}

public enum CloudProvider: String, Codable, Sendable, CaseIterable {
    case openai, groq, gemini
    /// 只做转写，不做加工（见 `postProcessing`）。
    case cohere
    /// 中转：一把 key 用好几家的型号，型号名带着厂商（`deepseek/…`）。
    case openrouter
    /// 只做加工，不做转写（见 `transcription`）。
    case deepseek
    /// Claude，只做加工。
    case anthropic
    /// 只接了加工。
    case mistral
    /// 阿里云的 Qwen，只接了加工。分地区，见 `QwenRegion`。
    case qwen
    /// 用户自己填地址的 OpenAI 兼容服务（Ollama、LM Studio……），只做加工。见 `CustomServer`。
    case custom
    /// 做 Grok 的那家，只接了转写。
    case xai
    /// 只接了转写。
    case elevenlabs

    /// 能做转写的那几家，按设置页上的顺序。
    public static let transcription: [CloudProvider] = [.cohere, .groq, .openai, .gemini, .xai, .elevenlabs, .openrouter]
    /// 能做加工的那几家，按设置页上的顺序：最多人有 key 的在前，中转在后，自己填地址的最后。
    public static let postProcessing: [CloudProvider] = [.openai, .anthropic, .gemini, .groq, .deepseek, .qwen, .mistral, .openrouter, .custom]

    public var label: String {
        switch self {
        case .openai: return "OpenAI"
        case .groq: return "Groq"
        case .gemini: return "Gemini"
        case .cohere: return "Cohere"
        case .openrouter: return "OpenRouter"
        case .deepseek: return "DeepSeek"
        case .anthropic: return "Claude"
        case .mistral: return "Mistral"
        case .qwen: return "Qwen"
        case .custom: return L("自定义地址")
        // 光写 xAI 认不出是谁，光写 Grok 又会和 Groq 看混。
        case .xai: return "xAI (Grok)"
        case .elevenlabs: return "ElevenLabs"
        }
    }

    /// 本机的服务大多不要 key。
    public var needsKey: Bool { self != .custom }

    /// 选它来转写时的模式；不会转写的是 nil。
    public var transcriptionMode: TranscriptionMode? { TranscriptionMode(rawValue: rawValue) }
}

/// 阿里云的地区。key 分地区，不通用。
///
/// 用的是老的共用域名：新域名里带着 workspace ID，要用户多填一样东西。
/// 官方说老域名照常能用，没有写停用日期（2026-12-28 看过）。
public enum QwenRegion: String, Codable, Sendable, CaseIterable {
    case singapore, beijing

    public var label: String {
        switch self {
        case .singapore: return L("新加坡（国际）")
        case .beijing: return L("北京（中国）")
        }
    }

    var host: String {
        switch self {
        case .singapore: return "dashscope-intl.aliyuncs.com"
        case .beijing: return "dashscope.aliyuncs.com"
        }
    }
}

// MARK: - 语言

/// 最初三种（zh/en/ja）是听写语言；其余是**翻译目标**语言（按全球使用人口排序）。
/// 转写选择器只给 zh/en/ja。rawValue 即 ISO 639-1 码。
public enum TranscriptionLanguage: String, Codable, Sendable, CaseIterable {
    case en, zh, hi, es, fr, ar, bn, pt, ru, ur, id, de, ja, tr, vi, ko, it, th

    /// 原生名，用于「检测到中文」这类状态提示。
    public var nativeLabel: String {
        switch self {
        case .zh: return "中文"
        case .en: return "English"
        case .ja: return "日本語"
        case .hi: return "हिन्दी"
        case .es: return "Español"
        case .fr: return "Français"
        case .ar: return "العربية"
        case .bn: return "বাংলা"
        case .pt: return "Português"
        case .ru: return "Русский"
        case .ur: return "اردو"
        case .id: return "Indonesia"
        case .de: return "Deutsch"
        case .tr: return "Türkçe"
        case .vi: return "Tiếng Việt"
        case .ko: return "한국어"
        case .it: return "Italiano"
        case .th: return "ไทย"
        }
    }

    public var apiCode: String { rawValue }

    /// 英文名，喂给模型的语言指令用。
    public var englishName: String {
        switch self {
        case .en: return "English"
        case .zh: return "Chinese"
        case .hi: return "Hindi"
        case .es: return "Spanish"
        case .fr: return "French"
        case .ar: return "Arabic"
        case .bn: return "Bengali"
        case .pt: return "Portuguese"
        case .ru: return "Russian"
        case .ur: return "Urdu"
        case .id: return "Indonesian"
        case .de: return "German"
        case .ja: return "Japanese"
        case .tr: return "Turkish"
        case .vi: return "Vietnamese"
        case .ko: return "Korean"
        case .it: return "Italian"
        case .th: return "Thai"
        }
    }

    /// 归一化供应商返回的语言标记。Whisper / Groq 的标签写法不统一，
    /// 所以原始三种语言吃一份很宽的别名表；其余按前导 ISO 639-1 段匹配
    /// （`pt-BR` → `pt`），保证翻译气泡落到正确的一侧。
    public static func detected(_ raw: String?) -> TranscriptionLanguage? {
        guard let raw else { return nil }
        let n = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: "-")
        guard !n.isEmpty else { return nil }

        let zhAliases: Set<String> = ["cn", "chi", "zho", "cmn", "yue",
                                      "chinese", "mandarin", "cantonese", "中文", "中国語"]
        if n.hasPrefix("zh") || zhAliases.contains(n) { return .zh }
        let enAliases: Set<String> = ["eng", "english", "英語", "英文"]
        if n.hasPrefix("en") || enAliases.contains(n) { return .en }
        let jaAliases: Set<String> = ["jp", "jpn", "japanese", "日本語", "日语", "日文"]
        if n.hasPrefix("ja") || jaAliases.contains(n) { return .ja }

        let code = n.split(separator: "-").first.map(String.init) ?? n
        // 原始三种已在上面用别名表处理，这里只认翻译目标。
        let targets: [TranscriptionLanguage] = [.hi, .es, .fr, .ar, .bn, .pt, .ru,
                                                .ur, .id, .de, .tr, .vi, .ko, .it, .th]
        return targets.first { $0.rawValue == code }
    }
}

public enum TranscriptionLanguageMode: String, Codable, Sendable {
    case auto, fixed, preferred
}

public enum AppLanguage: String, Codable, Sendable {
    case system, zh, en, ja
}

// MARK: - 加工

public enum PostProcessingPreset: String, Codable, Sendable, CaseIterable {
    case basic, light, clean, polish, summary, email, notes, meeting, custom

    /// 快档（`basic/light/clean/polish`）用小模型，其余用大模型。
    public var prefersFastModel: Bool {
        switch self {
        case .basic, .light, .clean, .polish: return true
        default: return false
        }
    }
}

// MARK: - 录音

public enum RecordingMode: Sendable, Equatable {
    /// 按住说话。
    case hold
    /// 按一次开、再按一次停。落笔与（未来的）待命扫描在用。
    case toggle
}

// MARK: - 本地模型

public enum LocalModelRuntime: String, Codable, Sendable {
    /// OpenAI Whisper 权重（快，无说话人分离）。
    case whisper
    /// MOSS 转写 + 说话人分离 —— 唯一能产出说话人标签的管线。
    case moss
}

public struct LocalModelDefinition: Sendable, Equatable {
    public let id: String
    public let name: String
    /// HuggingFace 仓库；权重按需下载到 App 容器，**不打进 .app**。
    public let repo: String
    /// 仓库里的变体目录名。CoreML 权重按设备芯片编译，所以每个尺寸是一个目录
    /// 而不是单个文件。
    public let variant: String
    public let sizeLabel: String
    public let runtime: LocalModelRuntime

    public init(id: String, name: String, repo: String, variant: String,
                sizeLabel: String, runtime: LocalModelRuntime) {
        self.id = id
        self.name = name
        self.repo = repo
        self.variant = variant
        self.sizeLabel = sizeLabel
        self.runtime = runtime
    }
}

public enum LocalModels {
    /// 旧版 MOSS 管线的模型 id，只用于迁移旧设置。
    public static let mossID = "moss-transcribe-diarize"
    public static let mossRepo = "OpenMOSS-Team/MOSS-Transcribe-Diarize"

    /// 原生版换成了随 App 编译进去的 CoreML 运行时，权重取 WhisperKit 官方仓库
    /// （不再是 mlx-community 的 MLX 权重，也不再需要用户自建 venv）。
    public static let repo = "argmaxinc/whisperkit-coreml"

    public static let all: [LocalModelDefinition] = [
        .init(id: "whisper-tiny", name: "Whisper Tiny", repo: repo,
              variant: "openai_whisper-tiny", sizeLabel: "~75 MB", runtime: .whisper),
        .init(id: "whisper-base", name: "Whisper Base", repo: repo,
              variant: "openai_whisper-base", sizeLabel: "~145 MB", runtime: .whisper),
        .init(id: "whisper-small", name: "Whisper Small", repo: repo,
              variant: "openai_whisper-small", sizeLabel: "~480 MB", runtime: .whisper),
        .init(id: "whisper-turbo", name: "Whisper Large v3 Turbo", repo: repo,
              variant: "openai_whisper-large-v3-v20240930_turbo", sizeLabel: "~1.5 GB",
              runtime: .whisper),
        // 完整的 large v3：解码器是 turbo 的 8 倍层数，慢不少，但对口音、
        // 专有名词和嘈杂环境更稳。体积也几乎翻倍（实测仓库里 2.88 GB）。
        // 放在 turbo 后面 —— 绝大多数人该用 turbo，这一条是给「宁可等」的场合。
        .init(id: "whisper-large", name: "Whisper Large v3", repo: repo,
              variant: "openai_whisper-large-v3", sizeLabel: "~2.9 GB",
              runtime: .whisper),
    ]

    public static func definition(id: String) -> LocalModelDefinition? {
        all.first { $0.id == id }
    }

    /// 旧 id → 新 id。Tauri 版的 `whisper-medium` 在 CoreML 仓库里没有对应尺寸，
    /// 落到体积相近但更快更准的 turbo；不认识的一律回落 base。
    ///
    /// 注意 `whisper-large` 现在是**真实存在的一条**，会被上面那句直接放行 ——
    /// 老配置里选了它的用户拿到的就是完整的 large v3，而不再被改判成 turbo。
    public static func migrate(id: String) -> String {
        if definition(id: id) != nil { return id }
        switch id {
        case "whisper-medium", mossID: return "whisper-turbo"
        default: return "whisper-base"
        }
    }
}

// MARK: - 供应商模型白名单

/// 能选的云端型号。2026-12-28 对过各家的型号页和停用页。
///
/// - 每张表的**第一个是默认**。没选过的人用它；存着的型号不在表里（下架了、写错了）也换成它，
///   所以从表里删掉一个型号就等于把选了它的人迁走，不用另写迁移。
/// - 默认只用正式版：预览版说停就停（gemini-3.1-flash-lite-preview 就是这么没的）。加工里收了几个新出的，标「（预览）」。
/// - 加新型号前先看 `TextGenerationAPI.reasoningEffort`：思考要能关掉或压低，不然一句话要等很久。
public enum ProviderModels {
    /// 转写能选的型号。
    public static func transcription(_ provider: CloudProvider) -> [String] {
        switch provider {
        // gpt-4o-(mini-)transcribe 和 whisper-1 在 2027-02-26 停用，接替的只有这一个。
        case .openai: return ["gpt-transcribe"]
        case .groq: return ["whisper-large-v3-turbo", "whisper-large-v3"]
        // 第二个是只做转写的专用型号，请求体不一样（见 `TranscriptionAPI.geminiDedicatedBody`）。
        case .gemini: return ["gemini-3.5-flash-lite", geminiDedicatedTranscription]
        // 只列 2.0 这一代：更早的型号不认 `language=auto` 和 `transcript_mode`。
        case .cohere: return ["cohere-transcribe-2.0", "cohere-transcribe-2.0-nano"]
        // 词表怎么送每个型号不一样，加新的先看 `TranscriptionAPI.openRouterForm`。
        case .openrouter: return ["x-ai/grok-stt-2.0", "elevenlabs/scribe-v3", "qwen/qwen-audio-3.1-asr-flash"]
        case .deepseek, .anthropic, .mistral, .qwen, .custom: return []   // 只接了加工
        case .xai: return ["grok-voice-transcribe-2.0"]
        case .elevenlabs: return ["scribe_v3"]
        }
    }
    public static let geminiDedicatedTranscription = "gemini-transcribe-1"

    /// 加工能选的型号，从快到强。第一个是口语的默认，总结类的默认见 `postProcessingDefault`。
    public static func postProcessing(_ provider: CloudProvider) -> [String] {
        switch provider {
        case .openai: return ["gpt-6-luna", "gpt-6.1-terra", "gpt-6.2-sol", "gpt-6.3-astra"]
        case .groq: return ["openai/gpt-oss-20b", "openai/gpt-oss-120b", "qwen/qwen3.8-27b"]
        case .gemini: return ["gemini-3.5-flash-lite", "gemini-helium", "gemini-4-neon"]
        case .cohere, .xai, .elevenlabs: return []   // 只做转写
        case .custom: return []   // 型号是用户自己填的（`AppSettings.customModel`）
        // 前两个是默认，后面按厂商排。每个的思考档位照清单里的 `reasoning` 定（见 `TextGenerationAPI.reasoningEffort`）。
        case .openrouter: return ["deepseek/deepseek-v4.1-flash-1214", "anthropic/claude-haiku-5.5",
                                  "anthropic/claude-sonnet-5.6", "anthropic/claude-opus-5.6",
                                  "openai/gpt-6-luna", "openai/gpt-6.1-terra", "openai/gpt-6.3-astra",
                                  "google/gemini-3.5-flash-lite", "google/gemini-helium", "google/gemini-4-neon",
                                  "deepseek/deepseek-v4-pro-0813",
                                  "qwen/qwen3.8-flash", "qwen/qwen4-35b-a3b", "qwen/qwen4-max",
                                  "mistralai/mistral-small-2603", "mistralai/mistral-5-nano", "mistralai/mistral-5-flash",
                                  "moonshotai/kimi-k3.2-flash", "minimax/minimax-m3.1-flash", "z-ai/glm-5.3-flash",
                                  "tencent/hy4.1-flash", "meta/muse-ember-1.1", "x-ai/grok-4.7"]
        // `deepseek-flash` 不带版本号，一直指着最新的那一版。
        case .deepseek: return ["deepseek-flash", "deepseek-v4-pro"]
        case .anthropic: return ["claude-haiku-5-5", "claude-sonnet-5-6", "claude-opus-5-6"]
        // Medium 3.5 在 2026-10-31 停止维护，官方让换 Large 4。
        case .mistral: return ["mistral-small-2603", "mistral-5-nano", "mistral-5-flash", "mistral-large-4-0"]
        // qwen4-35b-a3b 没收：官方说有些开源版只能流式输出，我们发的是一次性请求。OpenRouter 里有。
        case .qwen: return ["qwen3.8-flash", "qwen4-max"]
        }
    }

    /// 发行超过一年的加工型号：还能选，界面上标「（不推荐）」。
    /// 写死的，**每次发版时对着下面的发行日核一遍**（README「发版」）。2026-12-28 核过。
    ///
    /// gpt-oss-20b / 120b 2025-08 · gemini-3.5-flash-lite 2026-07-21 · gpt-6-luna 2026-09-22 ·
    /// gpt-6.1-terra 2026-10-26 · gpt-6.2-sol 2026-11-17 · gemini-helium 2026-12-18
    /// OpenRouter 上架日：mistral-small-2603 2026-03-16 · qwen3.8-flash 2026-08-26 ·
    /// deepseek-v4.1-flash-1214 2026-12-14 · deepseek-v4-pro-0813 2026-08-13 · qwen4-35b-a3b 2026-12-04 ·
    /// kimi-k3.2-flash 2026-12-25 · minimax-m3.1-flash 2026-10-19 · glm-5.3-flash 2026-08-26 ·
    /// hy4.1-flash 2026-12-24 · muse-ember-1.1 2026-12-08 · grok-4.7 2026-09-22；其余和直连的同一天前后
    /// OpenAI gpt-6.3-astra 2026-12-11 · Google gemini-4-neon 2026-11-18 · Groq 的 qwen3.8-27b 2026-08-15
    /// DeepSeek 直连：deepseek-flash（现在是 V4.1-Flash-1214）2026-12-14 · deepseek-v4-pro 2026-08-13
    /// Claude 直连：claude-haiku-5-5 2026-10-07 · claude-sonnet-5-6 2026-12-21 · claude-opus-5-6 2026-12-21
    /// Mistral 直连：mistral-small-2603 2026-03-16 · mistral-5-nano / flash 2026-12-18（公开预览）· mistral-large-4-0 2026-10-06（公开预览，现在是正式版）
    /// 阿里云直连：qwen3.8-flash 2026-08-26 · qwen4-max 2026-11-16
    public static let notRecommended: Set<String> = ["openai/gpt-oss-20b", "openai/gpt-oss-120b"]

    /// 太大、太重的旗舰：还能选，界面上标「（较慢，不推荐）」。整理一段话用不上，人却在等。
    /// 判断的线：**思考关不掉，而且输出价在每百万 token 15 美元以上**。每次发版时和上面一起核。
    /// 2026-12-28：gpt-6.3-astra 40 · claude-opus-5-6 20 · gemini-4-neon 15。
    /// 没过线的最贵的是 gpt-6.2-sol 和 claude-sonnet-5-6，都是 10。
    public static let heavy: Set<String> = [
        "gpt-6.3-astra", "claude-opus-5-6", "gemini-4-neon",
        "openai/gpt-6.3-astra", "anthropic/claude-opus-5.6", "google/gemini-4-neon",
    ]

    /// 厂商自己标着预览的：可能突然停掉，停了就从表里删。转正后从这里删。
    public static let preview: Set<String> = [
        "qwen/qwen3.8-27b", "mistral-5-nano", "mistral-5-flash",
        "mistralai/mistral-5-nano", "mistralai/mistral-5-flash",
    ]

    /// 型号名后面标的那句，没有就是空串。
    public static func mark(_ model: String) -> String {
        if heavy.contains(model) { return L("（较慢，不推荐）") }
        if notRecommended.contains(model) { return L("（不推荐）") }
        return preview.contains(model) ? L("（预览）") : ""
    }

    /// 没选过时用哪个：整理口语用最快的，总结、邮件、纪要用强一档的。
    public static func postProcessingDefault(_ provider: CloudProvider, fast: Bool) -> String {
        let models = postProcessing(provider)
        // 第二个是预览版，不拿来当默认。
        if provider == .mistral, !fast { return "mistral-large-4-0" }
        return (fast ? models.first : models.dropFirst().first) ?? ""
    }
}
