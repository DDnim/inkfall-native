import Foundation

/// 云端转写请求的**拼装与解析**，不碰网络（spec/05 §1）。
///
/// 七条云端路：OpenAI / Groq / Cohere / OpenRouter / xAI / ElevenLabs / Gemini。前六条都是
/// multipart（字段不同的见 `cohereForm`、`openRouterForm`、`xaiForm`、`elevenLabsForm`）；
/// Gemini 没有转写端点，走 `generateContent` 把音频以 inline_data 塞进去。
///
/// 真正发请求的那一层（`CloudTranscriber`）在 App 里；这里的每个字节
/// 都能被单测钉住 —— 这条链上最容易写错、也最该被测住的正是请求体。
public enum TranscriptionAPI {

    /// 音频上限 25 MiB（OpenAI / Groq 的硬限制；spec/01 常数表）。
    public static let maxAudioBytes = 25 * 1024 * 1024
    /// Cohere 和 OpenRouter 写的是 25MB，按十进制算才不会踩线。
    public static let decimalMaxAudioBytes = 25_000_000
    /// 单请求超时 45 s（spec/01 常数表）。
    public static let requestTimeout: TimeInterval = 45

    public static let openAIEndpoint = URL(string: "https://api.openai.com/v1/audio/transcriptions")!
    public static let groqEndpoint = URL(string: "https://api.groq.com/openai/v1/audio/transcriptions")!

    public static let cohereEndpoint = URL(string: "https://api.cohere.com/v2/audio/transcriptions")!
    public static let openRouterEndpoint = URL(string: "https://openrouter.ai/api/v1/audio/transcriptions")!
    public static let xaiEndpoint = URL(string: "https://api.grok.com/v1/stt")!

    public static let elevenLabsEndpoint = URL(string: "https://api.elevenlabs.io/v1/speech-to-text")!

    public enum Failure: LocalizedError, Equatable {
        case noAudio
        case audioTooLarge
        case malformedResponse
        /// 这家没有接转写。设置里选不到，只防写错。
        case unsupported
        case emptyTranscript(String)
        /// 状态码是 200，错误写在响应体里。
        case service(String, String)

        public var errorDescription: String? {
            switch self {
            case .noAudio: return L("没有音频")
            case .audioTooLarge: return L("音频超过 25 MB")
            case .malformedResponse, .unsupported: return L("响应解析失败")
            case .emptyTranscript(let label): return L("\(label) 返回了空转写")
            case .service(let label, let message): return L("\(label) 没有转写成：\(message)")
            }
        }
    }

    // MARK: - 路线

    public struct Route: Sendable, Equatable {
        public var provider: CloudProvider
        public var model: String
        public var key: String

        public init(provider: CloudProvider, model: String, key: String) {
            self.provider = provider
            self.model = model
            self.key = key
        }

        /// 界面与日志里的名字。
        public var label: String { provider.label }
        /// 错误提示里用的名字：`Groq whisper-large-v3-turbo`。
        public var errorLabel: String { "\(label) \(model)" }
    }

    /// 这个模式会用哪个型号；存着的不在表里就用默认。
    public static func model(for mode: TranscriptionMode, settings: AppSettings) -> String {
        mode.cloudProviderForSelfTest.map(settings.transcriptionModel) ?? settings.selectedLocalModelId
    }

    /// `verbose_json` 才带 `language` 字段回来（会话语言锁定靠它）。
    /// gpt-transcribe 不支持，它在普通 json 里用 `languages` 报（见 `parse`）。Groq 全支持。
    public static func supportsVerboseJSON(provider: CloudProvider) -> Bool {
        switch provider {
        case .openai: return false
        case .groq: return true
        case .gemini: return false
        // Cohere 也收 verbose_json，但 `language` 只是把请求里的值原样还回来
        // （要了 auto 就还 auto），对语言锁定没用。
        case .cohere: return false
        // 文档写的是「检测到的**或请求的**语言」，没请求时各家还回什么没写，拿不准就不要。
        // 而且 qwen 那个型号收到 verbose_json 会 400。
        case .openrouter: return false
        case .deepseek, .anthropic, .mistral, .qwen, .custom: return false
        // 没有这个参数：回来的 JSON 里总带着检测到的语言。
        case .xai, .elevenlabs: return false
        }
    }

    // MARK: - 拼请求

    public struct Prepared: Sendable, Equatable {
        public var url: URL
        public var headers: [String: String]
        public var body: Data
    }

    /// 拼一次转写请求。
    ///
    /// - Parameters:
    ///   - language: 这一段要请求的 ISO 639-1 码；`nil` = 交给模型检测
    ///     （由 `TranscriptionLanguagePolicy.requested` 决定，这里不重算）。
    ///   - vocabulary: 专有名词表，作为 `prompt`（OpenRouter 是 `keyterms[]`）发出去。
    ///   - languageInstruction: Gemini 用的语言指令（`geminiLanguageInstruction`）。
    ///   - boundary: multipart 边界；测试时传固定值。
    public static func prepare(route: Route,
                               audio: RecordedAudio,
                               language: String?,
                               vocabulary: [String] = [],
                               languageInstruction: String = "",
                               boundary: String = MultipartForm.boundaryPrefix + UUID().uuidString)
        throws -> Prepared {
        guard !audio.data.isEmpty else { throw Failure.noAudio }
        guard audio.data.count <= maxAudioBytes else { throw Failure.audioTooLarge }

        let (model, key) = (route.model, route.key)
        switch route.provider {
        case .openai:
            return multipart(url: openAIEndpoint, auth: ["Authorization": "Bearer \(key)"],
                             model: model, provider: .openai, audio: audio, language: language,
                             vocabulary: vocabulary, boundary: boundary)
        case .groq:
            return multipart(url: groqEndpoint, auth: ["Authorization": "Bearer \(key)"],
                             model: model, provider: .groq, audio: audio, language: language,
                             vocabulary: vocabulary, boundary: boundary)
        case .cohere:
            guard audio.data.count <= decimalMaxAudioBytes else { throw Failure.audioTooLarge }
            return cohereForm(model: model, key: key, audio: audio, language: language, boundary: boundary)
        case .openrouter:
            guard audio.data.count <= decimalMaxAudioBytes else { throw Failure.audioTooLarge }
            return openRouterForm(model: model, key: key, audio: audio, language: language,
                                  vocabulary: vocabulary, boundary: boundary)
        case .elevenlabs:
            return elevenLabsForm(model: model, key: key, audio: audio, language: language,
                                  vocabulary: vocabulary, boundary: boundary)
        case .xai:
            return xaiForm(model: model, key: key, audio: audio, language: language,
                           vocabulary: vocabulary, boundary: boundary)
        case .deepseek, .anthropic, .mistral, .qwen, .custom:
            throw Failure.unsupported
        case .gemini:
            guard let url = TextGenerationAPI.endpoint(provider: .gemini, model: model),
                  let body = model == ProviderModels.geminiDedicatedTranscription
                      ? geminiDedicatedBody(audio: audio, language: language)
                      : geminiBody(audio: audio, languageInstruction: languageInstruction) else {
                throw Failure.malformedResponse
            }
            return Prepared(url: url,
                            headers: ["x-goog-api-key": key, "Content-Type": "application/json"],
                            body: body)
        }
    }

    private static func multipart(url: URL, auth: [String: String], model: String,
                                  provider: CloudProvider, audio: RecordedAudio,
                                  language: String?, vocabulary: [String],
                                  boundary: String) -> Prepared {
        var form = MultipartForm(boundary: boundary)
        form.addField("model", model)
        // gpt-transcribe 只认复数的 `languages[]`，不能再发 `language`。
        if let language { form.addField(provider == .openai ? "languages[]" : "language", language) }
        if supportsVerboseJSON(provider: provider) {
            form.addField("response_format", "verbose_json")
        }
        let prompt = vocabularyPrompt(vocabulary)
        if !prompt.isEmpty { form.addField("prompt", prompt) }
        form.addFile("file", filename: MultipartForm.sanitizeFilename(audio.filename),
                     mimeType: audio.mimeType, data: audio.data)
        var headers = auth
        headers["Content-Type"] = form.contentType
        return Prepared(url: url, headers: headers, body: form.build())
    }

    /// Cohere 的字段与另外两家不同：
    /// - `language` 必填，自动检测要明写 `auto`，省掉就是 400；
    /// - 不收专有名词表（没有 `prompt`），专有名词只能靠 `VocabularyCorrector`；
    /// - `transcript_mode=clean` 去掉「嗯」和重复，正是听写要的；
    /// - ⚠️ 文件必须是**最后一个**字段。文档没写，WTome 接它的时候（v0.2.226）
    ///   放在前面，收到的就是 400。
    private static func cohereForm(model: String, key: String, audio: RecordedAudio,
                                   language: String?, boundary: String) -> Prepared {
        var form = MultipartForm(boundary: boundary)
        form.addField("model", model)
        form.addField("language", language ?? "auto")
        form.addField("transcript_mode", "clean")
        form.addFile("file", filename: MultipartForm.sanitizeFilename(audio.filename),
                     mimeType: audio.mimeType, data: audio.data)
        return Prepared(url: cohereEndpoint,
                        headers: ["Authorization": "Bearer \(key)", "Content-Type": form.contentType],
                        body: form.build())
    }

    /// OpenRouter：字段是 OpenAI 的写法，专有名词表按上游分两种。
    /// - grok、scribe 收 `keyterms[]`，一词一个；`prompt` 会被悄悄忽略。
    /// - qwen 反过来：`keyterms` 会 400，`prompt` 会变成它的 system message。
    private static func openRouterForm(model: String, key: String, audio: RecordedAudio, language: String?,
                                       vocabulary: [String], boundary: String) -> Prepared {
        var form = MultipartForm(boundary: boundary)
        form.addField("model", model)
        if let language { form.addField("language", language) }
        if model.hasPrefix("qwen/") {
            let prompt = vocabularyPrompt(vocabulary)
            if !prompt.isEmpty { form.addField("prompt", prompt) }
        } else {
            let terms = model.hasPrefix("elevenlabs/") ? paidKeyterms(vocabulary) : keyterms(vocabulary)
            form.addFields(terms.map { ("keyterms[]", $0) })
        }
        form.addFile("file", filename: MultipartForm.sanitizeFilename(audio.filename),
                     mimeType: audio.mimeType, data: audio.data)
        return Prepared(url: openRouterEndpoint,
                        headers: ["Authorization": "Bearer \(key)", "Content-Type": form.contentType],
                        body: form.build())
    }

    /// xAI 自有一套字段：词表是一词一个 `keyterm`；文件必须在最后，排在它后面的字段可能被忽略。
    ///
    /// 不开 `format`：它把说出来的数字、金额改写成书面写法（文档的例子：one hundred dollars → $100），
    /// 那是整理的活儿，转写要照着说的写。口头禅它默认就会去掉。
    private static func xaiForm(model: String, key: String, audio: RecordedAudio, language: String?,
                                vocabulary: [String], boundary: String) -> Prepared {
        var form = MultipartForm(boundary: boundary)
        form.addField("model", model)
        if let language { form.addField("language", language) }
        form.addFields(keyterms(vocabulary).map { ("keyterm", $0) })
        form.addFile("file", filename: MultipartForm.sanitizeFilename(audio.filename),
                     mimeType: audio.mimeType, data: audio.data)
        return Prepared(url: xaiEndpoint,
                        headers: ["Authorization": "Bearer \(key)", "Content-Type": form.contentType],
                        body: form.build())
    }

    /// ElevenLabs：声音标签（「（笑声）」）和时间戳都不要；`no_verbatim` 去掉口头禅、说到一半重来的和杂音。
    /// 带 `keyterms` 要加钱，见 `paidKeyterms`。
    private static func elevenLabsForm(model: String, key: String, audio: RecordedAudio, language: String?,
                                       vocabulary: [String], boundary: String) -> Prepared {
        var form = MultipartForm(boundary: boundary)
        form.addField("model_id", model)
        if let language { form.addField("language_code", language) }
        form.addFields([("tag_audio_events", "false"), ("timestamps_granularity", "none"), ("no_verbatim", "true")])
        form.addFields(paidKeyterms(vocabulary).map { ("keyterms", $0) })
        form.addFile("file", filename: MultipartForm.sanitizeFilename(audio.filename),
                     mimeType: audio.mimeType, data: audio.data)
        return Prepared(url: elevenLabsEndpoint,
                        headers: ["xi-api-key": key, "Content-Type": form.contentType],
                        body: form.build())
    }

    /// ElevenLabs 只要带了词表就加收两成多。没改过的默认词表只有本 App 的名字，不值这个钱
    /// （认错了还有本地的替换表兜着），所以自己加过词才送。
    static func paidKeyterms(_ vocabulary: [String]) -> [String] {
        vocabulary == AppSettings.defaultVocabulary ? [] : keyterms(vocabulary)
    }

    /// 专有名词表 → `keyterms`。xAI 最多 100 个、每个 50 字；ElevenLabs 另外要求不超过 5 个词、
    /// 不带 `<>{}[]\`。取两家都收的：多一个不合规的词，整段转写就是 400。
    static func keyterms(_ vocabulary: [String]) -> [String] {
        Array(unique(vocabulary).filter { term in
            term.unicodeScalars.count <= 50
                && term.split(whereSeparator: \.isWhitespace).count <= 5
                && !term.contains(where: "<>{}[]\\".contains)
        }.prefix(100))
    }

    /// 专有名词表 → Whisper 的 `prompt`。逗号分隔、去空白、去重。
    public static func vocabularyPrompt(_ vocabulary: [String]) -> String {
        unique(vocabulary).joined(separator: ", ")
    }

    private static func unique(_ vocabulary: [String]) -> [String] {
        var seen = Set<String>()
        return vocabulary
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    // MARK: - Gemini

    /// Gemini 的转写提示词（**verbatim**，与 Tauri 版一致）。
    public static let geminiPromptBase =
        "You are a speech-to-text engine. Return only the transcript text, without markdown, "
        + "labels, timestamps, explanations, or summaries. Preserve the speaker's meaning and "
        + "natural punctuation."

    /// Gemini 没有 `language` 参数，语言要写进提示词。
    /// 有明确要求的语言（固定模式或会话已锁定）就点名；否则按语言模式给提示。
    public static func geminiLanguageInstruction(policy: TranscriptionLanguagePolicy,
                                                 requested: String?) -> String {
        if let requested, let language = TranscriptionLanguage(rawValue: requested) {
            return "Transcribe in \(language.englishName)."
        }
        switch policy.mode {
        case .fixed:
            return "Transcribe in \(policy.fixed.englishName)."
        case .preferred where !policy.preferred.isEmpty:
            let names = policy.preferred.map(\.englishName).joined(separator: ", ")
            return "Prefer these languages when the audio is ambiguous: \(names)."
        case .auto, .preferred:
            return "Detect the spoken language automatically."
        }
    }

    static func geminiBody(audio: RecordedAudio, languageInstruction: String) -> Data? {
        let instruction = languageInstruction.trimmingCharacters(in: .whitespacesAndNewlines)
        let prompt = instruction.isEmpty ? geminiPromptBase : "\(geminiPromptBase) \(instruction)"
        let payload: [String: Any] = [
            "contents": [[
                "parts": [
                    ["text": prompt],
                    ["inline_data": ["mime_type": audio.mimeType,
                                     "data": audio.data.base64EncodedString()]],
                ],
            ]],
        ]
        return try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
    }

    /// 专用转写型号：只收音频，不发提示词；语言写成带地区的代码，省掉就是自动检测。
    static func geminiDedicatedBody(audio: RecordedAudio, language: String?) -> Data? {
        var payload: [String: Any] = [
            "contents": [["parts": [["inline_data": ["mime_type": audio.mimeType,
                                                     "data": audio.data.base64EncodedString()]]]]],
        ]
        let codes = ["zh": "cmn-Hans-CN", "en": "en-US", "ja": "ja-JP"]
        if let code = language.flatMap({ codes[$0] }) {
            payload["generationConfig"] = ["audioTranscriptionConfig": ["languageCodes": [code]]]
        }
        return try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
    }

    // MARK: - 解析

    public struct Parsed: Sendable, Equatable {
        public var text: String
        /// 供应商报的语言（原始字符串，`TranscriptionLanguage.detected` 负责归一化）。
        /// 只有 `verbose_json` 才有；Gemini 从不报。
        public var language: String?

        public init(text: String, language: String?) {
            self.text = text
            self.language = language
        }
    }

    public static func parse(route: Route, data: Data) throws -> Parsed {
        switch route.provider {
        case .openai, .groq, .cohere, .openrouter, .xai, .elevenlabs:
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let raw = object["text"] as? String else {
                let message = TextGenerationAPI.errorMessage(in: data)
                throw message.isEmpty ? Failure.malformedResponse : .service(route.errorLabel, message)
            }
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw Failure.emptyTranscript(route.errorLabel) }
            let language = (object["language"] as? String)
                ?? (object["detectedLanguage"] as? String)
                ?? (object["language_code"] as? String)
                ?? soleLanguage(object["languages"])
            return Parsed(text: text, language: language)
        case .deepseek, .anthropic, .mistral, .qwen, .custom:
            throw Failure.unsupported
        case .gemini:
            let text: String
            do {
                text = try TextGenerationAPI.parse(provider: .gemini, data: data)
            } catch TextGenerationAPI.Failure.emptyResult {
                throw Failure.emptyTranscript(route.errorLabel)
            } catch {
                throw Failure.malformedResponse
            }
            return Parsed(text: text, language: nil)
        }
    }

    /// gpt-transcribe 的 `"languages": [{"code": "zh"}]`。夹着说几种语言时不算数：
    /// 语言锁定要的是「这一段就是这种」。
    private static func soleLanguage(_ raw: Any?) -> String? {
        guard let list = raw as? [[String: Any]], list.count == 1 else { return nil }
        return list[0]["code"] as? String
    }

}
