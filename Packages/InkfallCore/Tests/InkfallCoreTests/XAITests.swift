import XCTest
@testable import InkfallCore

final class XAITests: XCTestCase {

    private let route = TranscriptionAPI.Route(provider: .xai, model: "grok-voice-transcribe-2.0", key: "xai-1")
    private let audio = RecordedAudio(filename: "take.wav", data: Data("RIFFxxxx".utf8), durationMs: 1_000)

    private func field(_ name: String, _ value: String) -> String {
        "--B\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n"
    }
    private let file = "--B\r\nContent-Disposition: form-data; name=\"file\"; filename=\"take.wav\"\r\n"
        + "Content-Type: audio/wav\r\n\r\nRIFFxxxx\r\n--B--\r\n"

    /// 词表是一词一个 `keyterm`（没有 s，也没有方括号）；文件必须在最后；不开 `format`。
    func testRequest() throws {
        let prepared = try TranscriptionAPI.prepare(route: route, audio: audio, language: "ja",
                                                    vocabulary: [" 落音", "Inkfall", "落音"], boundary: "B")
        XCTAssertEqual(prepared.url.absoluteString, "https://api.grok.com/v1/stt")
        XCTAssertEqual(prepared.headers, ["Authorization": "Bearer xai-1",
                                          "Content-Type": "multipart/form-data; boundary=B"])
        XCTAssertEqual(String(decoding: prepared.body, as: UTF8.self),
                       field("model", "grok-voice-transcribe-2.0") + field("language", "ja")
                       + field("keyterm", "落音") + field("keyterm", "Inkfall") + file)
        let auto = try TranscriptionAPI.prepare(route: route, audio: audio, language: nil, boundary: "B")
        XCTAssertEqual(String(decoding: auto.body, as: UTF8.self), field("model", "grok-voice-transcribe-2.0") + file)
    }

    func testParse() throws {
        let parsed = try TranscriptionAPI.parse(route: route, data: Data(
            #"{"text":" 你好。","language":"zh","duration":3.45,"words":[{"text":"你好。","start":0.2,"end":0.5}]}"#.utf8))
        XCTAssertEqual(parsed, .init(text: "你好。", language: "zh"))
        XCTAssertThrowsError(try TranscriptionAPI.parse(route: route, data: Data(#"{"text":"","duration":1}"#.utf8))) {
            XCTAssertEqual($0 as? TranscriptionAPI.Failure, .emptyTranscript("xAI (Grok) grok-voice-transcribe-2.0"))
        }
    }

    /// key 写错时 xAI 回的是 400 不是 401（拿假 key 实测），`error` 直接是一句话。
    func testErrors() {
        func say(_ status: Int, _ body: String) -> String {
            CloudFailureKind.message(status: status, provider: .xai, label: route.errorLabel, body: Data(body.utf8))
        }
        XCTAssertEqual(say(400, #"{"code":"Client specified an invalid argument","error":"Incorrect API key provided. You can obtain an API key from https://console.x.ai."}"#),
                       "xAI (Grok) 拒绝了这把 key（400）—— 检查一下是不是过期或写错了")
        XCTAssertEqual(say(400, #"{"code":"Client specified an invalid argument","error":"Unsupported format"}"#),
                       "xAI (Grok) grok-voice-transcribe-2.0 返回 400：Unsupported format")
    }

    /// 只会转写：整理用上次单独选的，不会跟过去。
    func testTranscriptionOnly() {
        XCTAssertEqual(APIKeyNormalization.environmentVariableName(.xai), "INKFALL_XAI_API_KEY")
        var s = AppSettings()
        s.transcriptionMode = .xai
        s.sanitize()
        XCTAssertNil(s.followableProvider)
        XCTAssertEqual(s.activeCloudProviders, [.xai, .groq])
        XCTAssertEqual(TranscriptionAPI.model(for: .xai, settings: s), "grok-voice-transcribe-2.0")
    }
}
