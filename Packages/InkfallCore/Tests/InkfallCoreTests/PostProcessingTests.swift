import XCTest
@testable import InkfallCore

// 加工链路里不需要活的 App 环境的那一半：提示词拼装、送不送云端的裁决、
// key 归一化、请求体与响应体的形状。
//
// 真正发请求那一层在 App 里（`PostProcessor`），靠 `--process-test` 真机验证。

final class PostProcessingPromptTests: XCTestCase {

    /// 结构是 `{base} {language_rule} {guard}` —— 顺序和空格都算行为，
    /// 提示词的任何漂移用户都感知得到。
    func testBuiltInPresetStructure() throws {
        let text = try PostProcessingPrompt.instructions(preset: .clean)
        XCTAssertEqual(text,
                       PostProcessingPreset.clean.basePrompt + " "
                       + PostProcessingPrompt.languageRule + " "
                       + PostProcessingPrompt.guardRule)
    }

    /// Custom **没有** language rule：用户完全可能就是要翻译。
    /// 但护栏还是要带。
    func testCustomPresetKeepsGuardButDropsLanguageRule() throws {
        let text = try PostProcessingPrompt.instructions(
            preset: .custom, customPrompt: "  Translate to English.  ")
        XCTAssertEqual(text, "Translate to English. " + PostProcessingPrompt.guardRule)
        XCTAssertFalse(text.contains(PostProcessingPrompt.languageRule))
    }

    func testEmptyCustomPromptThrows() {
        XCTAssertThrowsError(
            try PostProcessingPrompt.instructions(preset: .custom, customPrompt: "   ")
        ) { error in
            XCTAssertEqual(error as? PostProcessingPrompt.Failure, .emptyCustomPrompt)
        }
    }

    /// 九个预设都要有 base（custom 的 base 是用户给的，所以它是空的）。
    func testEveryPresetHasABasePrompt() {
        for preset in PostProcessingPreset.allCases where preset != .custom {
            XCTAssertFalse(preset.basePrompt.isEmpty, "\(preset.rawValue) 没有 base 提示词")
            XCTAssertFalse(preset.label.isEmpty, "\(preset.rawValue) 没有界面名字")
        }
        XCTAssertTrue(PostProcessingPreset.custom.basePrompt.isEmpty)
    }

    /// 记忆与近期上下文按固定顺序追加在末尾，空的时候一个字都不加。
    func testContextAppendedInOrder() throws {
        let plain = try PostProcessingPrompt.instructions(preset: .light,
                                                          memoryContext: "  ",
                                                          recentContext: "")
        XCTAssertFalse(plain.contains("Memory context:"))
        XCTAssertFalse(plain.contains("Recent dictations:"))

        let full = try PostProcessingPrompt.instructions(preset: .light,
                                                        memoryContext: "叫我老张",
                                                        recentContext: "上一段")
        let memoryAt = full.range(of: "Memory context:")
        let recentAt = full.range(of: "Recent dictations:")
        XCTAssertNotNil(memoryAt)
        XCTAssertNotNil(recentAt)
        XCTAssertTrue(memoryAt!.lowerBound < recentAt!.lowerBound, "记忆在前，近期在后")
        XCTAssertTrue(full.hasSuffix("上一段"))
    }

    /// 上下文有硬上限：8 000 字，谁也别想把 token 预算撑爆。
    func testContextTruncatedTo8000Characters() throws {
        let huge = String(repeating: "字", count: 12_000)
        let text = try PostProcessingPrompt.instructions(preset: .light, memoryContext: huge)
        let body = text.components(separatedBy: "Memory context:\n").last ?? ""
        XCTAssertEqual(body.count, PostProcessingPrompt.contextCharLimit)
    }

    /// 近期上下文：最近 6 条、每条 400 字、`---` 分隔、空条目丢掉。
    func testRecentContextShape() {
        let entries = (1...10).map { "第\($0)条" }
        let context = PostProcessingPrompt.recentContext(from: entries)
        XCTAssertEqual(context.components(separatedBy: "\n\n---\n\n").count, 6)
        XCTAssertTrue(context.hasPrefix("第1条"), "最新的在最前")
        XCTAssertFalse(context.contains("第7条"))

        let long = String(repeating: "话", count: 500)
        let capped = PostProcessingPrompt.recentContext(from: [long])
        XCTAssertEqual(capped.count, PostProcessingPrompt.recentEntryCharLimit + 1)
        XCTAssertTrue(capped.hasSuffix("…"), "截断要看得出来")

        XCTAssertEqual(PostProcessingPrompt.recentContext(from: ["", "  ", "有内容"]), "有内容")
    }

    func testUserBody() {
        XCTAssertEqual(PostProcessingPrompt.userBody(transcript: "你好"),
                       "Transcript to process:\n你好")
    }
}

// MARK: - 送不送云端

final class PostProcessingPolicyTests: XCTestCase {

    private func settings(enabled: Bool = true,
                          preset: PostProcessingPreset = .light) -> AppSettings {
        var s = AppSettings()
        s.transcriptionMode = .local
        s.postProcessingEnabled = enabled
        s.postProcessingPreset = preset
        s.postProcessingProvider = .groq
        s.sanitize()
        return s
    }

    private let sentence = "这是一段足够长的口述内容，够得上加工的门槛。"

    func testCloudWhenEverythingIsInPlace() {
        let decision = PostProcessingPolicy.decide(
            settings: settings(), durationMs: 5_000,
            transcript: sentence)
        XCTAssertEqual(decision, .cloud(preset: .light, provider: .groq,
                                        model: "openai/gpt-oss-20b"))
    }

    /// 开关关着就是原样输出 —— 这个开关以前是空的（点了没有任何行为差别），
    /// 现在它必须真的管事。
    func testDisabledMeansRaw() {
        XCTAssertEqual(
            PostProcessingPolicy.decide(settings: settings(enabled: false), durationMs: 9_000,
                                        transcript: sentence),
            .raw(.disabled))
    }

    /// basic 是本地预设：不联网、不要 key。
    func testBasicPresetStaysLocal() {
        XCTAssertEqual(
            PostProcessingPolicy.decide(settings: settings(preset: .basic), durationMs: 9_000,
                                        transcript: sentence),
            .local(.presetBasic))
    }

    /// 太短 / 字太少不值一次往返，但仍然过一遍本地润色
    /// （刻意不同于 Tauri 版的 raw —— 见 `PostProcessingPolicy` 的说明）。
    func testShortTakesFallBackToLocalPolish() {
        XCTAssertEqual(
            PostProcessingPolicy.decide(settings: settings(), durationMs: 2_999,
                                        transcript: sentence),
            .local(.tooShort))
        XCTAssertEqual(
            PostProcessingPolicy.decide(settings: settings(), durationMs: 9_000,
                                        transcript: "嗯好的"),
            .local(.tooFewCharacters))
    }

    func testEmptyTranscriptIsRaw() {
        XCTAssertEqual(
            PostProcessingPolicy.decide(settings: settings(), durationMs: 9_000,
                                        transcript: "  \n "),
            .raw(.emptyTranscript))
    }

    /// 每个预设可以单独配模型；快档用小模型，重活儿用大模型。
    func testPerPresetModelSelection() {
        var s = settings(preset: .meeting)
        XCTAssertEqual(s.postProcessingModel(for: .meeting), "openai/gpt-oss-120b")
        XCTAssertEqual(s.postProcessingModel(for: .light), "openai/gpt-oss-20b")
        s.postProcessingProvider = .openai
        XCTAssertEqual(s.postProcessingModel(for: .light), "gpt-6-luna")
        XCTAssertEqual(s.postProcessingModel(for: .meeting), "gpt-6.1-terra")
    }

    /// 选的模型只管这一种整理方式、这一家供应商，而且真的会被送出去、存得住。
    func testPickedModelStaysWithItsPresetAndProvider() throws {
        var s = settings(preset: .light)
        s.setPostProcessingModel("openai/gpt-oss-120b", for: .light)
        s.sanitize()
        XCTAssertEqual(PostProcessingPolicy.decide(settings: s, durationMs: 5_000, transcript: sentence),
                       .cloud(preset: .light, provider: .groq, model: "openai/gpt-oss-120b"))
        XCTAssertEqual(s.postProcessingModel(for: .clean), "openai/gpt-oss-20b")
        s.postProcessingProvider = .gemini
        XCTAssertEqual(s.postProcessingModel(for: .light), "gemini-3.5-flash-lite")
        s.postProcessingProvider = .groq
        let back = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back.postProcessingModel(for: .light), "openai/gpt-oss-120b")
    }

    /// 0.3.0 写在盘上的就是这些型号，有的已经下线。读进来要换成现行的。
    func testRetiredModelsOnDiskMoveToCurrentOnes() throws {
        let old = """
        {"selectedOpenAiModel":"gpt-4o-mini-transcribe","selectedGeminiModel":"gemini-3.1-flash-lite-preview",
         "postProcessingPresetModels":{
          "light":{"provider":"openai","openaiModel":"gpt-4o-mini","groqModel":"openai/gpt-oss-20b","geminiModel":"gemini-3.1-flash-lite-preview"},
          "meeting":{"provider":"openai","openaiModel":"gpt-4.1","groqModel":"qwen/qwen3-32b","geminiModel":"gemini-3-flash-preview"}}}
        """
        var s = try JSONDecoder().decode(AppSettings.self, from: Data(old.utf8))
        s.sanitize()
        XCTAssertEqual(s.transcriptionModel(for: .openai), "gpt-transcribe")
        XCTAssertEqual(s.transcriptionModel(for: .gemini), "gemini-3.5-flash-lite")
        for provider in CloudProvider.postProcessing {
            s.postProcessingProvider = provider
            XCTAssertEqual(s.postProcessingModel(for: .light), ProviderModels.postProcessingDefault(provider, fast: true))
            XCTAssertEqual(s.postProcessingModel(for: .meeting), ProviderModels.postProcessingDefault(provider, fast: false))
        }
    }

    func testEveryDefaultIsSelectable() {
        for provider in CloudProvider.postProcessing where provider != .custom {
            for fast in [true, false] {
                XCTAssertTrue(ProviderModels.postProcessing(provider)
                    .contains(ProviderModels.postProcessingDefault(provider, fast: fast)))
            }
        }
    }

}

// MARK: - 中文标点归一

final class CJKPunctuationTests: XCTestCase {

    /// 模型在中文里吐半角标点是常态（裁掉上下文之后尤其明显），
    /// 而加工的卖点之一就是「补标点」。
    func testHalfWidthPunctuationInChineseBecomesFullWidth() {
        XCTAssertEqual(
            CJKPunctuation.normalize("我觉得这个功能可以先做一个最小版本,然后再迭代,你觉得呢?"),
            "我觉得这个功能可以先做一个最小版本，然后再迭代，你觉得呢？")
        XCTAssertEqual(CJKPunctuation.normalize("好的."), "好的。")
        XCTAssertEqual(CJKPunctuation.normalize("注意:这里有坑;别踩"), "注意：这里有坑；别踩")
    }

    /// ⚠️ 这一条是这个函数存在的**风险面**：英文、小数、文件名、版本号里的
    /// 半角标点一个都不能动。判据是「前一个非空白字符是不是汉字」。
    func testNonChineseContextUntouched() {
        for text in ["Hello, world.", "3.14", "gpt-4.1-mini", "note.swift",
                     "见 note.swift", "用 gpt-4.1, 快", "https://a.com/b?c=1"] {
            XCTAssertEqual(CJKPunctuation.normalize(text), text, text)
        }
    }

    /// 中文后面紧跟英文/数字时也不动 —— 那是「中文里嵌了一段英文」，
    /// 半角标点在那儿是对的。
    func testChineseFollowedByLatinKeepsHalfWidth() {
        XCTAssertEqual(CJKPunctuation.normalize("模型是 gpt-4.1"), "模型是 gpt-4.1")
        XCTAssertEqual(CJKPunctuation.normalize("文件叫 note.swift"), "文件叫 note.swift")
    }

    func testAlreadyFullWidthUnchanged() {
        let text = "我觉得这个可以，然后再迭代。你觉得呢？"
        XCTAssertEqual(CJKPunctuation.normalize(text), text)
    }
}

// MARK: - key 归一化

final class APIKeyNormalizationTests: XCTestCase {

    func testGroqKeyTakenAsIs() throws {
        XCTAssertEqual(try APIKeyNormalization.normalized("  gsk_abc123  ", provider: .groq),
                       "gsk_abc123")
    }

    /// 用户粘的经常是一整行说明或 `export FOO="gsk_…"` —— 把 key 抠出来，
    /// 而不是让他自己去掐两头。
    func testGroqKeyExtractedFromPastedJunk() throws {
        XCTAssertEqual(
            try APIKeyNormalization.normalized("export GROQ_API_KEY=\"gsk_Ab-9_x\"",
                                               provider: .groq),
            "gsk_Ab-9_x")
    }

    func testGroqKeyWithoutTokenThrows() {
        XCTAssertThrowsError(try APIKeyNormalization.normalized("sk-openai-key", provider: .groq)) {
            XCTAssertEqual($0 as? APIKeyNormalization.Failure, .groqFormat)
        }
    }

    func testBearerPrefixStripped() throws {
        XCTAssertEqual(try APIKeyNormalization.normalized("Bearer sk-123", provider: .openai),
                       "sk-123")
        XCTAssertEqual(try APIKeyNormalization.normalized("bearer  AIza9  ", provider: .gemini),
                       "AIza9")
    }

    func testEmptyThrows() {
        XCTAssertThrowsError(try APIKeyNormalization.normalized("  ", provider: .groq)) {
            XCTAssertEqual($0 as? APIKeyNormalization.Failure, .empty(.groq))
        }
    }

    /// 设置页会被截图、会被投屏 —— 全长永远不显示。
    func testMaskingHidesTheMiddle() {
        let masked = APIKeyNormalization.masked("gsk_abcdefghijklmnop")
        XCTAssertEqual(masked, "gsk_abcd…mnop")
        XCTAssertFalse(masked.contains("efghij"))
    }

    func testEnvironmentVariableNames() {
        XCTAssertEqual(APIKeyNormalization.environmentVariableName(.groq), "INKFALL_GROQ_API_KEY")
        XCTAssertEqual(APIKeyNormalization.environmentVariableName(.openai),
                       "INKFALL_OPENAI_API_KEY")
        XCTAssertEqual(APIKeyNormalization.environmentVariableName(.gemini),
                       "INKFALL_GEMINI_API_KEY")
    }
}

// MARK: - 请求与响应的形状

final class TextGenerationAPITests: XCTestCase {

    private func json(_ data: Data?) -> [String: Any] {
        guard let data,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return object
    }

    /// OpenAI / Groq 走 Responses API：`instructions` + `input` 两段，
    /// 不是 chat/completions 的 messages 数组。
    func testResponsesAPIBody() {
        let body = json(TextGenerationAPI.body(provider: .openai, model: "gpt-6-luna",
                                               instructions: "做这个", input: "这段话"))
        XCTAssertEqual(body["model"] as? String, "gpt-6-luna")
        XCTAssertEqual(body["instructions"] as? String, "做这个")
        XCTAssertEqual(body["input"] as? String, "这段话")
        XCTAssertNil(body["temperature"], "gpt-6 系列不收温度")
    }

    /// 默认都会先想一阵，而加工是高频小活儿：能关就关，关不掉的压到 low。
    func testReasoningIsOffOrLowForEveryModel() {
        let expected = ["gpt-6-luna": "none", "gpt-6.1-terra": "none", "gpt-6.2-sol": "low", "gpt-6.3-astra": "low",
                        "openai/gpt-oss-20b": "low", "openai/gpt-oss-120b": "low", "qwen/qwen3.8-27b": "none",
                        "deepseek/deepseek-v4.1-flash-1214": "none", "deepseek/deepseek-v4-pro-0813": "none",
                        "anthropic/claude-haiku-5.5": "none", "anthropic/claude-sonnet-5.6": "low", "anthropic/claude-opus-5.6": "low",
                        "openai/gpt-6-luna": "none", "openai/gpt-6.1-terra": "none", "openai/gpt-6.3-astra": "low",
                        "google/gemini-3.5-flash-lite": "minimal", "google/gemini-helium": "minimal", "google/gemini-4-neon": "low",
                        "qwen/qwen4-35b-a3b": "none", "qwen/qwen4-max": "none",
                        "mistralai/mistral-5-nano": "low", "mistralai/mistral-5-flash": "low",
                        "moonshotai/kimi-k3.2-flash": "low", "minimax/minimax-m3.1-flash": "low", "z-ai/glm-5.3-flash": "low",
                        "tencent/hy4.1-flash": "none", "meta/muse-ember-1.1": "minimal", "x-ai/grok-4.7": "low",
                        "deepseek-flash": "none", "deepseek-v4-pro": "none", "qwen3.8-flash": "none", "qwen4-max": "none",
                        "qwen/qwen3.8-flash": "none", "mistralai/mistral-small-2603": "none"]
        for provider in CloudProvider.postProcessing where TextGenerationAPI.wire(provider) == .responses {
            for model in ProviderModels.postProcessing(provider) {
                let body = json(TextGenerationAPI.body(provider: provider, model: model,
                                                       instructions: "a", input: "b"))
                XCTAssertNotNil(expected[model], "新加的型号要先定思考档位：\(model)")
                XCTAssertEqual((body["reasoning"] as? [String: Any])?["effort"] as? String, expected[model], model)
            }
        }
    }

    /// 标着「不推荐」「预览」的不能是默认（Groq 例外：能直接用的正式版只有那两个老的）。
    func testMarkedModelsAreListedAndNeverTheDefault() {
        let listed = Set(CloudProvider.postProcessing.flatMap { ProviderModels.postProcessing($0) })
        XCTAssertEqual(ProviderModels.heavy.union(ProviderModels.preview).union(ProviderModels.notRecommended).subtracting(listed),
                       [], "型号删了，标记也要删")
        for provider in CloudProvider.postProcessing where provider != .groq && provider != .custom {
            for fast in [true, false] {
                XCTAssertEqual(ProviderModels.mark(ProviderModels.postProcessingDefault(provider, fast: fast)), "", provider.rawValue)
            }
        }
        XCTAssertEqual(ProviderModels.mark("claude-opus-5-6"), "（较慢，不推荐）")
        XCTAssertEqual(ProviderModels.mark("openai/gpt-oss-20b"), "（不推荐）")
        XCTAssertEqual(ProviderModels.mark("mistral-5-flash"), "（预览）")
    }

    /// Neon 不收 minimal，发了就是 400。
    func testGeminiNeonThinksAtLow() {
        let body = json(TextGenerationAPI.body(provider: .gemini, model: "gemini-4-neon", instructions: "a", input: "b"))
        let config = body["generationConfig"] as? [String: Any]
        XCTAssertEqual((config?["thinkingConfig"] as? [String: Any])?["thinkingLevel"] as? String, "low")
    }

    /// Gemini 没有 instructions 字段，两段拼一起；思考压到最低，不发温度。
    func testGeminiBody() {
        let body = json(TextGenerationAPI.body(provider: .gemini, model: "gemini-helium",
                                               instructions: "做这个", input: "这段话"))
        let contents = body["contents"] as? [[String: Any]]
        let parts = contents?.first?["parts"] as? [[String: Any]]
        XCTAssertEqual(parts?.first?["text"] as? String, "做这个\n\n这段话")
        let config = body["generationConfig"] as? [String: Any]
        XCTAssertEqual((config?["thinkingConfig"] as? [String: Any])?["thinkingLevel"] as? String, "minimal")
        XCTAssertNil(config?["temperature"])
    }

    func testEndpointsAndHeaders() {
        XCTAssertEqual(TextGenerationAPI.endpoint(provider: .groq, model: "x")?.absoluteString,
                       "https://api.groq.com/openai/v1/responses")
        XCTAssertEqual(TextGenerationAPI.endpoint(provider: .openai, model: "x")?.absoluteString,
                       "https://api.openai.com/v1/responses")
        // 模型名进路径，`/` 必须转义，否则路径被拆断。
        let gemini = TextGenerationAPI.endpoint(provider: .gemini, model: "a/b")?.absoluteString
        XCTAssertEqual(gemini,
                       "https://generativelanguage.googleapis.com/v1beta/models/a%2Fb:generateContent")

        XCTAssertEqual(TextGenerationAPI.headers(provider: .groq, key: "k")["Authorization"],
                       "Bearer k")
        XCTAssertEqual(TextGenerationAPI.headers(provider: .gemini, key: "k")["x-goog-api-key"], "k")
        XCTAssertNil(TextGenerationAPI.headers(provider: .gemini, key: "k")["Authorization"])
    }

    func testParseResponsesAPI() throws {
        let payload = """
        {"output":[{"type":"reasoning","content":[{"type":"output_text","text":"想"}]},
                   {"type":"message","content":[{"type":"output_text","text":"你好"},
                                                {"type":"output_text","text":"世界"}]}]}
        """
        XCTAssertEqual(try TextGenerationAPI.parse(provider: .groq, data: Data(payload.utf8)),
                       "你好世界")
    }

    /// `type` 缺失的响应体（老格式）当作 message / output_text —— 严格判等
    /// 会把一次完全正常的结果整个丢掉。
    func testParseToleratesMissingTypes() throws {
        let payload = #"{"output":[{"content":[{"text":"好"}]}]}"#
        XCTAssertEqual(try TextGenerationAPI.parse(provider: .openai, data: Data(payload.utf8)),
                       "好")
    }

    func testParseGemini() throws {
        let payload = #"{"candidates":[{"content":{"parts":[{"text":" 你好 "}]}}]}"#
        XCTAssertEqual(try TextGenerationAPI.parse(provider: .gemini, data: Data(payload.utf8)),
                       "你好")
    }

    func testEmptyAndMalformedResponses() {
        XCTAssertThrowsError(
            try TextGenerationAPI.parse(provider: .groq,
                                        data: Data(#"{"output":[]}"#.utf8))
        ) { XCTAssertEqual($0 as? TextGenerationAPI.Failure, .emptyResult(.groq)) }

        XCTAssertThrowsError(
            try TextGenerationAPI.parse(provider: .groq, data: Data("不是 JSON".utf8))
        ) { XCTAssertEqual($0 as? TextGenerationAPI.Failure, .malformedResponse) }
    }

    /// 会员错误要能从响应体里认出来，才好翻成「请升级」而不是一串英文。
    func testErrorCodeExtraction() {
        XCTAssertEqual(TextGenerationAPI.errorCode(in: Data(#"{"error":"quotaExceeded"}"#.utf8)),
                       "quotaExceeded")
        XCTAssertEqual(
            TextGenerationAPI.errorCode(in: Data(#"{"error":{"code":"invalid_api_key"}}"#.utf8)),
            "invalid_api_key")
        XCTAssertEqual(TextGenerationAPI.errorCode(in: Data("{}".utf8)), "")
    }
}
