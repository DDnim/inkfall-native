import XCTest
@testable import InkfallCore

final class DeepSeekTests: XCTestCase {

    func testRequest() throws {
        XCTAssertEqual(ProviderModels.postProcessing(.deepseek), ["deepseek-flash", "deepseek-v4-pro"])
        for model in ProviderModels.postProcessing(.deepseek) {
            XCTAssertEqual(TextGenerationAPI.endpoint(provider: .deepseek, model: model)?.absoluteString,
                           "https://api.deepseek.com/responses")
            let data = try XCTUnwrap(TextGenerationAPI.body(provider: .deepseek, model: model,
                                                            instructions: "做这个", input: "这段话"))
            XCTAssertEqual(try JSONSerialization.jsonObject(with: data) as? NSDictionary,
                           ["model": model, "instructions": "做这个", "input": "这段话", "reasoning": ["effort": "none"]])
        }
        XCTAssertEqual(TextGenerationAPI.headers(provider: .deepseek, key: "k"),
                       ["Authorization": "Bearer k", "Content-Type": "application/json"])
        XCTAssertEqual(APIKeyNormalization.environmentVariableName(.deepseek), "INKFALL_DEEPSEEK_API_KEY")
    }

    func testParseAndErrors() throws {
        XCTAssertEqual(try TextGenerationAPI.parse(provider: .deepseek, data: Data("""
        {"status":"completed","error":null,"output":[{"type":"message","content":[{"type":"output_text","annotations":[],"text":"好。"}]}]}
        """.utf8)), "好。")
        // 拿假 key 实测到的响应体。
        let denied = #"{"error":{"message":"Authentication Fails, Your api key: ****-key is invalid (request_id: x)","type":"authentication_error","param":null,"code":"authentication_error"}}"#
        XCTAssertEqual(CloudFailureKind.message(status: 401, provider: .deepseek, label: "DeepSeek", body: Data(denied.utf8)),
                       "DeepSeek 拒绝了这把 key（401）—— 检查一下是不是过期或写错了")
    }

    /// 只会整理的不出现在转写里，也没有假的转写模式。
    func testProviderListsAreHonest() {
        XCTAssertNil(CloudProvider.deepseek.transcriptionMode)
        for provider in CloudProvider.allCases {
            let transcribes = provider.transcriptionMode != nil
            XCTAssertEqual(CloudProvider.transcription.contains(provider), transcribes, provider.rawValue)
            XCTAssertEqual(!ProviderModels.transcription(provider).isEmpty, transcribes, provider.rawValue)
            // 自定义地址的型号是用户填的，表里没有。
            XCTAssertEqual(!ProviderModels.postProcessing(provider).isEmpty || provider == .custom,
                           CloudProvider.postProcessing.contains(provider), provider.rawValue)
            XCTAssertTrue(transcribes || CloudProvider.postProcessing.contains(provider), "什么都不会的供应商")
            if let mode = provider.transcriptionMode { XCTAssertEqual(mode.cloudProviderForSelfTest, provider) }
        }
        XCTAssertThrowsError(try TranscriptionAPI.prepare(route: .init(provider: .deepseek, model: "", key: "k"),
                                                          audio: .init(data: Data("x".utf8), durationMs: 1), language: nil))
    }

    func testPickedBesideAnotherTranscriber() {
        var s = AppSettings()
        s.transcriptionMode = .groq
        s.postProcessingChoice = .deepseek
        s.sanitize()
        XCTAssertEqual(s.postProcessingProvider, .deepseek)
        XCTAssertEqual(s.activeCloudProviders, [.groq, .deepseek])
        XCTAssertEqual(s.postProcessingModel(for: .light), "deepseek-flash")
        XCTAssertEqual(s.postProcessingModel(for: .meeting), "deepseek-v4-pro")
    }

    /// 高峰是 UTC 1–4 点、6–10 点的工作日。换算后跨了天，「工作日」就不对了，改说北京时间。
    func testPeakHoursInLocalTime() {
        func note(_ hours: Double) -> String { DeepSeekPeak.note(utcOffset: Int(hours * 3600)) }
        XCTAssertEqual(note(9), "工作日 10:00–13:00、15:00–19:00（本地时间）价格翻倍，中国节假日除外。")
        XCTAssertEqual(note(5.5), "工作日 6:30–9:30、11:30–15:30（本地时间）价格翻倍，中国节假日除外。")
        XCTAssertEqual(note(0), "工作日 1:00–4:00、6:00–10:00（本地时间）价格翻倍，中国节假日除外。")
        XCTAssertEqual(note(14), "工作日 15:00–18:00、20:00–24:00（本地时间）价格翻倍，中国节假日除外。")
        let beijing = "北京时间工作日 9:00–12:00、14:00–18:00 价格翻倍，中国节假日除外。"
        XCTAssertEqual(note(-5), beijing)
        XCTAssertEqual(note(-8), beijing)
        XCTAssertEqual(note(14.5), beijing)
    }
}
