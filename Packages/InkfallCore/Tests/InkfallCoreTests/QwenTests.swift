import XCTest
@testable import InkfallCore

final class QwenTests: XCTestCase {

    func testRequest() throws {
        XCTAssertEqual(ProviderModels.postProcessing(.qwen), ["qwen3.8-flash", "qwen4-max"])
        for model in ProviderModels.postProcessing(.qwen) {
            let data = try XCTUnwrap(TextGenerationAPI.body(provider: .qwen, model: model, instructions: "做这个", input: "这段话"))
            // 阿里云默认会把回答存起来给下一轮用，我们用不上。
            XCTAssertEqual(try JSONSerialization.jsonObject(with: data) as? NSDictionary,
                           ["model": model, "instructions": "做这个", "input": "这段话",
                            "reasoning": ["effort": "none"], "store": false])
        }
        XCTAssertEqual(TextGenerationAPI.headers(provider: .qwen, key: "k")["Authorization"], "Bearer k")
        XCTAssertEqual(APIKeyNormalization.environmentVariableName(.qwen), "INKFALL_QWEN_API_KEY")
    }

    func testRegionPicksTheHost() throws {
        var s = AppSettings()
        func url() -> String? { TextGenerationAPI.endpoint(provider: .qwen, model: "x", settings: s)?.absoluteString }
        XCTAssertEqual(url(), "https://dashscope-intl.aliyuncs.com/compatible-mode/v1/responses")
        s.qwenRegion = .beijing
        XCTAssertEqual(url(), "https://dashscope.aliyuncs.com/compatible-mode/v1/responses")
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s)).qwenRegion, .beijing)
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: Data(#"{"qwenRegion":"mars"}"#.utf8)).qwenRegion, .singapore)
    }

    /// 两地的 key 不通用，选错地区和写错 key 回的是同一个 401（拿假 key 实测到的响应体）。
    func testWrongKeyMentionsTheRegion() {
        let denied = #"{"code":"InvalidApiKey","message":"Invalid API-key provided.","request_id":"r"}"#
        XCTAssertEqual(CloudFailureKind.message(status: 401, provider: .qwen, label: "Qwen", body: Data(denied.utf8)),
                       "Qwen 拒绝了这把 key（401）—— 检查 key 和地区，两地的 key 不通用")
        XCTAssertEqual(CloudFailureKind.message(status: 400, provider: .qwen, label: "Qwen", body: Data(#"{"code":"x","message":"Bad model"}"#.utf8)),
                       "Qwen 返回 400：Bad model")
    }
}
