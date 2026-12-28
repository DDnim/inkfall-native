import XCTest
@testable import InkfallCore

final class ElevenLabsTests: XCTestCase {

    private let route = TranscriptionAPI.Route(provider: .elevenlabs, model: "scribe_v3", key: "sk_1")
    private let audio = RecordedAudio(filename: "take.wav", data: Data("RIFFxxxx".utf8), durationMs: 1_000)

    private func field(_ name: String, _ value: String) -> String {
        "--B\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n"
    }

    /// 词表是一词一个 `keyterms`（没有方括号）；不要声音标签和时间戳；去掉口头禅。
    func testRequest() throws {
        let options = field("tag_audio_events", "false") + field("timestamps_granularity", "none") + field("no_verbatim", "true")
        let file = "--B\r\nContent-Disposition: form-data; name=\"file\"; filename=\"take.wav\"\r\n"
            + "Content-Type: audio/wav\r\n\r\nRIFFxxxx\r\n--B--\r\n"
        let prepared = try TranscriptionAPI.prepare(route: route, audio: audio, language: "ja",
                                                    vocabulary: ["落音", "Inkfall", "a<b"], boundary: "B")
        XCTAssertEqual(prepared.url.absoluteString, "https://api.elevenlabs.io/v1/speech-to-text")
        XCTAssertEqual(prepared.headers, ["xi-api-key": "sk_1", "Content-Type": "multipart/form-data; boundary=B"])
        XCTAssertEqual(String(decoding: prepared.body, as: UTF8.self),
                       field("model_id", "scribe_v3") + field("language_code", "ja") + options
                       + field("keyterms", "落音") + field("keyterms", "Inkfall") + file)
        // 自动检测：什么语言都不写。`secondary_language_codes` 要和主语言一起给，单独给会怎样文档没写。
        let auto = try TranscriptionAPI.prepare(route: route, audio: audio, language: nil, boundary: "B")
        XCTAssertEqual(String(decoding: auto.body, as: UTF8.self), field("model_id", "scribe_v3") + options + file)
    }

    /// 带词表要加钱：只有 App 名字的默认词表不送，直连和经 OpenRouter 都一样。grok 不加钱，照送。
    func testDefaultVocabularyIsNotPaidFor() throws {
        func body(_ provider: CloudProvider, _ model: String, _ vocabulary: [String]) throws -> String {
            String(decoding: try TranscriptionAPI.prepare(route: .init(provider: provider, model: model, key: "k"), audio: audio,
                                                          language: nil, vocabulary: vocabulary, boundary: "B").body, as: UTF8.self)
        }
        let standard = AppSettings().transcriptionVocabulary
        for (provider, model) in [(CloudProvider.elevenlabs, "scribe_v3"), (.openrouter, "elevenlabs/scribe-v3")] {
            XCTAssertFalse(try body(provider, model, standard).contains("keyterms"))
            XCTAssertTrue(try body(provider, model, standard + ["WTome"]).contains("WTome"))
        }
        XCTAssertTrue(try body(.openrouter, "x-ai/grok-stt-2.0", standard).contains("keyterms"))
    }

    /// 语言写成三个字母的代码，会话锁定也认得。
    func testParse() throws {
        for (code, language) in [("zho", TranscriptionLanguage.zh), ("eng", .en), ("jpn", .ja)] {
            let parsed = try TranscriptionAPI.parse(route: route, data: Data(
                #"{"language_code":"\#(code)","language_probability":0.98,"text":" 好。","words":[]}"#.utf8))
            XCTAssertEqual(parsed, .init(text: "好。", language: code))
            XCTAssertEqual(TranscriptionLanguage.detected(parsed.language), language)
        }
    }

    func testErrors() {
        func say(_ status: Int, _ body: String) -> String {
            CloudFailureKind.message(status: status, provider: .elevenlabs, label: route.errorLabel, body: Data(body.utf8))
        }
        // 拿假 key 实测到的响应体。
        XCTAssertEqual(say(401, #"{"detail":{"type":"authentication_error","code":"unauthorized","message":"Invalid API key","status":"invalid_api_key"}}"#),
                       "ElevenLabs 拒绝了这把 key（401）—— 检查一下是不是过期或写错了")
        XCTAssertEqual(say(400, #"{"detail":{"type":"validation_error","message":"Bad audio"}}"#), "ElevenLabs scribe_v3 返回 400：Bad audio")
    }

    func testTranscriptionOnly() {
        XCTAssertEqual(APIKeyNormalization.environmentVariableName(.elevenlabs), "INKFALL_ELEVENLABS_API_KEY")
        var s = AppSettings()
        s.transcriptionMode = .elevenlabs
        s.sanitize()
        XCTAssertNil(s.followableProvider)
        XCTAssertEqual(TranscriptionAPI.model(for: .elevenlabs, settings: s), "scribe_v3")
    }
}
