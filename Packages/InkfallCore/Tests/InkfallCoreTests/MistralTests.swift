import XCTest
@testable import InkfallCore

final class MistralTests: XCTestCase {

    func testRequest() throws {
        XCTAssertEqual(TextGenerationAPI.endpoint(provider: .mistral, model: "x")?.absoluteString,
                       "https://api.mistral.ai/v1/chat/completions")
        XCTAssertEqual(TextGenerationAPI.headers(provider: .mistral, key: "k")["Authorization"], "Bearer k")
        XCTAssertEqual(APIKeyNormalization.environmentVariableName(.mistral), "INKFALL_MISTRAL_API_KEY")
        // Large 4 不收 none，low 是最轻的一档；省掉就是 high。
        XCTAssertEqual(ProviderModels.postProcessing(.mistral), ["mistral-small-2603", "mistral-5-nano", "mistral-5-flash", "mistral-large-4-0"])
        for (model, effort) in [("mistral-small-2603", "none"), ("mistral-5-nano", "low"),
                                ("mistral-5-flash", "low"), ("mistral-large-4-0", "low")] {
            let data = try XCTUnwrap(TextGenerationAPI.body(provider: .mistral, model: model,
                                                            instructions: "做这个", input: "这段话"))
            XCTAssertEqual(try JSONSerialization.jsonObject(with: data) as? NSDictionary, [
                "model": model, "reasoning_effort": effort,
                "messages": [["role": "system", "content": "做这个"], ["role": "user", "content": "这段话"]],
            ])
        }
    }

    /// Large 4 就算是 low 也带一块思考回来。
    func testParseDropsTheThinkingChunk() throws {
        XCTAssertEqual(try TextGenerationAPI.parse(provider: .mistral, data: Data("""
        {"choices":[{"finish_reason":"stop","message":{"content":[
          {"type":"thinking","thinking":[{"type":"text","text":"想"}]},{"type":"text","text":"好。"}]}}]}
        """.utf8)), "好。")
    }

    func testErrors() {
        func say(_ status: Int, _ body: String) -> String {
            CloudFailureKind.message(status: status, provider: .mistral, label: "Mistral", body: Data(body.utf8))
        }
        // 拿假 key 实测到的响应体。
        XCTAssertEqual(say(401, #"{"detail":"Invalid API Key"}"#), "Mistral 拒绝了这把 key（401）—— 检查一下是不是过期或写错了")
        XCTAssertEqual(say(422, #"{"detail":[{"msg":"Field required"}]}"#), "Mistral 返回 422：Field required")
    }
}
