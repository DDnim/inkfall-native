import XCTest
@testable import InkfallCore

final class ClaudeTests: XCTestCase {

    private func body(_ model: String) throws -> NSDictionary? {
        let data = try XCTUnwrap(TextGenerationAPI.body(provider: .anthropic, model: model,
                                                        instructions: "做这个", input: "这段话"))
        return try JSONSerialization.jsonObject(with: data) as? NSDictionary
    }

    func testRequest() throws {
        XCTAssertEqual(ProviderModels.postProcessing(.anthropic), ["claude-haiku-5-5", "claude-sonnet-5-6", "claude-opus-5-6"])
        XCTAssertEqual(TextGenerationAPI.endpoint(provider: .anthropic, model: "x")?.absoluteString,
                       "https://api.anthropic.com/v1/messages")
        XCTAssertEqual(TextGenerationAPI.headers(provider: .anthropic, key: "k"),
                       ["x-api-key": "k", "anthropic-version": "2026-10-21", "Content-Type": "application/json"])
        XCTAssertEqual(APIKeyNormalization.environmentVariableName(.anthropic), "INKFALL_ANTHROPIC_API_KEY")
        XCTAssertEqual(try body("claude-haiku-5-5"), [
            "model": "claude-haiku-5-5", "max_tokens": 16_000, "system": "做这个",
            "messages": [["role": "user", "content": "这段话"]], "thinking": ["type": "disabled"],
        ])
        // Sonnet、Opus 5.6 一直会思考，发 thinking: disabled 是 400，只能把力气调到最低。
        for model in ["claude-sonnet-5-6", "claude-opus-5-6"] {
            XCTAssertEqual(try body(model), [
                "model": model, "max_tokens": 16_000, "system": "做这个",
                "messages": [["role": "user", "content": "这段话"]], "output_config": ["effort": "low"],
            ])
        }
    }

    private func parse(_ json: String) throws -> String {
        try TextGenerationAPI.parse(provider: .anthropic, data: Data(json.utf8))
    }

    func testParsePicksTextBlocks() throws {
        XCTAssertEqual(try parse("""
        {"type":"message","content":[{"type":"thinking","thinking":"想","signature":"s"},
          {"type":"text","text":"好"},{"type":"text","text":"的。"}],"stop_reason":"end_turn"}
        """), "好的。")
    }

    func testStopReasonsThatAreFailures() {
        func failure(_ reason: String) -> TextGenerationAPI.Failure? {
            do {
                _ = try parse(#"{"type":"message","content":[{"type":"text","text":"半句"}],"stop_reason":"\#(reason)"}"#)
                return nil
            } catch { return error as? TextGenerationAPI.Failure }
        }
        XCTAssertEqual(failure("refusal"), .refused(.anthropic))
        XCTAssertEqual(failure("max_tokens"), .truncated(.anthropic))
        XCTAssertEqual(failure("model_context_window_exceeded"), .truncated(.anthropic))
        XCTAssertNil(failure("end_turn"))
    }

    /// 拿假 key 实测到的响应体。
    func testWrongKey() {
        let denied = #"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"},"request_id":"r"}"#
        XCTAssertEqual(CloudFailureKind.message(status: 401, provider: .anthropic, label: "Claude", body: Data(denied.utf8)),
                       "Claude 拒绝了这把 key（401）—— 检查一下是不是过期或写错了")
        XCTAssertEqual(CloudFailureKind.classify(status: 529), .serverError, "过载时改用基础整理")
    }
}
