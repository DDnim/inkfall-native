import XCTest
@testable import InkfallCore

final class OpenRouterTests: XCTestCase {

    private let audio = RecordedAudio(filename: "take.wav", data: Data("RIFFxxxx".utf8), durationMs: 1_000)

    private func body(_ model: String, language: String? = nil, vocabulary: [String] = []) throws -> String {
        let prepared = try TranscriptionAPI.prepare(
            route: .init(provider: .openrouter, model: model, key: "sk-or-1"), audio: audio,
            language: language, vocabulary: vocabulary, boundary: "B")
        XCTAssertEqual(prepared.url.absoluteString, "https://openrouter.ai/api/v1/audio/transcriptions")
        XCTAssertEqual(prepared.headers, ["Authorization": "Bearer sk-or-1",
                                          "Content-Type": "multipart/form-data; boundary=B"])
        return String(decoding: prepared.body, as: UTF8.self)
    }

    private func field(_ name: String, _ value: String) -> String {
        "--B\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n"
    }
    private let file = "--B\r\nContent-Disposition: form-data; name=\"file\"; filename=\"take.wav\"\r\n"
        + "Content-Type: audio/wav\r\n\r\nRIFFxxxx\r\n--B--\r\n"

    // MARK: 转写

    /// grok 和 scribe 的词表一词一个 `keyterms[]`；写成一个 JSON 数组会被当成一个词。
    func testKeytermsGoOneFieldEach() throws {
        for model in ["x-ai/grok-stt-2.0", "elevenlabs/scribe-v3"] {
            XCTAssertEqual(try body(model, language: "zh", vocabulary: [" 落音", "Inkfall", "落音", ""]),
                           field("model", model) + field("language", "zh")
                           + field("keyterms[]", "落音") + field("keyterms[]", "Inkfall") + file)
        }
    }

    /// qwen 传 `keyterms` 会 400；它的词表走 `prompt`。
    func testQwenTakesPromptInstead() throws {
        XCTAssertEqual(try body("qwen/qwen-audio-3.1-asr-flash", vocabulary: ["落音", "Inkfall"]),
                       field("model", "qwen/qwen-audio-3.1-asr-flash") + field("prompt", "落音, Inkfall") + file)
    }

    /// 自动检测就不写语言；不要 verbose_json（qwen 会 400）。
    func testNothingExtraIsSent() throws {
        for model in ProviderModels.transcription(.openrouter) {
            XCTAssertEqual(try body(model), field("model", model) + file)
        }
    }

    /// 一个不合规的词会让整段转写 400，所以宁可不发它。
    func testKeytermLimits() {
        XCTAssertEqual(TranscriptionAPI.keyterms(["a [b]", "c\\d", "<e>", "{f}", String(repeating: "长", count: 51),
                                                  "one two three four five six", "one two three four five",
                                                  String(repeating: "长", count: 50), "gpt-6.1"]),
                       ["one two three four five", String(repeating: "长", count: 50), "gpt-6.1"])
        XCTAssertEqual(TranscriptionAPI.keyterms((0..<150).map { "词\($0)" }).count, 100)
    }

    func testAudioCapIsDecimal() {
        let route = TranscriptionAPI.Route(provider: .openrouter, model: "x-ai/grok-stt-2.0", key: "k")
        let big = RecordedAudio(data: Data(count: 25_000_001), durationMs: 0)
        XCTAssertThrowsError(try TranscriptionAPI.prepare(route: route, audio: big, language: nil)) {
            XCTAssertEqual($0 as? TranscriptionAPI.Failure, .audioTooLarge)
        }
    }

    func testParseTranscript() throws {
        let route = TranscriptionAPI.Route(provider: .openrouter, model: "m", key: "k")
        XCTAssertEqual(try TranscriptionAPI.parse(route: route, data: Data(
            #"{"text":" 你好 ","usage":{"seconds":9.2,"cost":0.000508}}"#.utf8)), .init(text: "你好", language: nil))
        // 上游中途出错时状态码仍是 200，错误在响应体里。
        XCTAssertThrowsError(try TranscriptionAPI.parse(route: route, data: Data(
            #"{"error":{"code":502,"message":"Provider returned error"}}"#.utf8))) {
            XCTAssertEqual($0 as? TranscriptionAPI.Failure, .service("OpenRouter m", "Provider returned error"))
        }
    }

    // MARK: 整理

    func testCleanUpRequest() throws {
        XCTAssertEqual(ProviderModels.postProcessing(.openrouter).prefix(2),
                       ["deepseek/deepseek-v4.1-flash-1214", "anthropic/claude-haiku-5.5"], "这两个是默认")
        for model in ProviderModels.postProcessing(.openrouter) {
            XCTAssertEqual(TextGenerationAPI.endpoint(provider: .openrouter, model: model)?.absoluteString,
                           "https://openrouter.ai/api/v1/responses")
            let data = try XCTUnwrap(TextGenerationAPI.body(provider: .openrouter, model: model,
                                                            instructions: "做这个", input: "这段话"))
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? NSDictionary)
            let effort = try XCTUnwrap(TextGenerationAPI.reasoningEffort(model: model), model)
            XCTAssertEqual(object, ["model": model, "instructions": "做这个", "input": "这段话",
                                    "reasoning": ["effort": effort]])
        }
        // 不报 App 的名字和网址。
        XCTAssertEqual(TextGenerationAPI.headers(provider: .openrouter, key: "k"),
                       ["Authorization": "Bearer k", "Content-Type": "application/json"])
    }

    func testParseCleanUp() throws {
        XCTAssertEqual(try TextGenerationAPI.parse(provider: .openrouter, data: Data("""
        {"status":"completed","error":null,"output":[{"type":"message","content":[{"type":"output_text","text":"好。"}]}]}
        """.utf8)), "好。")
        XCTAssertThrowsError(try TextGenerationAPI.parse(provider: .openrouter, data: Data("""
        {"status":"failed","output":[],"error":{"code":"server_error","message":"Upstream timeout"},"error_type":"timeout"}
        """.utf8))) {
            XCTAssertEqual($0 as? TextGenerationAPI.Failure, .service(.openrouter, "Upstream timeout"))
        }
    }

    // MARK: 设置与 key

    func testOneKeyRunsTheWholeLine() {
        var s = AppSettings()
        s.transcriptionMode = .openrouter
        s.sanitize()
        XCTAssertEqual(s.postProcessingProvider, .openrouter)
        XCTAssertEqual(s.activeCloudProviders, [.openrouter])
        XCTAssertEqual(TranscriptionAPI.model(for: .openrouter, settings: s), "x-ai/grok-stt-2.0")
        XCTAssertEqual(s.postProcessingModel(for: .light), "deepseek/deepseek-v4.1-flash-1214")
        XCTAssertEqual(s.postProcessingModel(for: .email), "anthropic/claude-haiku-5.5")
    }

    func testKey() throws {
        XCTAssertEqual(APIKeyNormalization.environmentVariableName(.openrouter), "INKFALL_OPENROUTER_API_KEY")
        XCTAssertEqual(try APIKeyNormalization.normalized(" Bearer sk-or-v1-abc\n", provider: .openrouter), "sk-or-v1-abc")
    }

    // MARK: 报错

    func testFailureMessages() {
        func say(_ status: Int, _ body: String, _ provider: CloudProvider = .openrouter) -> String {
            CloudFailureKind.message(status: status, provider: provider, label: provider.label, body: Data(body.utf8))
        }
        let denied = #"{"error":{"message":"User not found.","code":401}}"#
        XCTAssertEqual(say(401, denied), "OpenRouter 拒绝了这把 key（401）—— 检查一下是不是过期或写错了")
        XCTAssertEqual(say(402, "{}"), "OpenRouter 的额度用完了（402）")
        XCTAssertEqual(say(502, "{}"), "OpenRouter 服务端故障（502）")
        // OpenRouter 的 403 多半不是 key 的事：地区、审查、花费上限。照实说。
        XCTAssertEqual(say(403, #"{"error":{"code":403,"message":"This model is not available in your region."}}"#),
                       "OpenRouter 没有放行（403）：This model is not available in your region.")
        XCTAssertEqual(say(403, "{}", .groq), "Groq 拒绝了这把 key（403）—— 检查一下是不是过期或写错了")
        XCTAssertEqual(say(429, #"{"error":{"code":429,"message":"Rate limit exceeded"}}"#),
                       "OpenRouter 返回 429：Rate limit exceeded")
        XCTAssertEqual(say(400, #"{"error":"quotaExceeded"}"#, .groq), "Groq 返回 400：quotaExceeded")
        XCTAssertEqual(say(400, "a\n  b"), "OpenRouter 返回 400：a b")
        XCTAssertEqual(say(404, ""), "OpenRouter 返回 404")
    }
}
