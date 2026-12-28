import XCTest
@testable import InkfallCore

/// `/chat/completions` 那一支：请求、解析、没写完的不算数。
final class ChatCompletionsTests: XCTestCase {

    private func parse(_ json: String) throws -> String {
        try TextGenerationAPI.parseChatCompletions(Data(json.utf8), provider: .openai)
    }

    func testRequest() {
        let body = TextGenerationAPI.chatBody(model: "m", instructions: "做这个", input: "这段话", effort: "none")
        XCTAssertEqual(body as NSDictionary, [
            "model": "m", "reasoning_effort": "none",
            "messages": [["role": "system", "content": "做这个"], ["role": "user", "content": "这段话"]],
        ])
        XCTAssertNil(TextGenerationAPI.chatBody(model: "m", instructions: "a", input: "b", effort: nil)["reasoning_effort"])
    }

    func testParse() throws {
        XCTAssertEqual(try parse(#"{"choices":[{"finish_reason":"stop","message":{"role":"assistant","content":"好。"}}]}"#), "好。")
        // 会思考的型号把内容拆成几块，只要写给人看的。
        XCTAssertEqual(try parse("""
        {"choices":[{"finish_reason":"stop","message":{"content":[
          {"type":"thinking","thinking":[{"type":"text","text":"想一想"}]},{"type":"text","text":"好"},{"type":"text","text":"的。"}]}}]}
        """), "好的。")
        XCTAssertEqual(try parse(#"{"choices":[{"message":{"content":null}}]}"#), "")
    }

    /// 半截的文字比原话还糟：当成失败，让本地整理接手。
    func testCutOffReplyIsAFailure() {
        for reason in ["length", "model_length"] {
            XCTAssertThrowsError(try parse(#"{"choices":[{"finish_reason":"\#(reason)","message":{"content":"明天下午"}}]}"#)) {
                XCTAssertEqual($0 as? TextGenerationAPI.Failure, .truncated(.openai))
            }
        }
        XCTAssertThrowsError(try parse(#"{"choices":[{"finish_reason":"content_filter","message":{"content":""}}]}"#)) {
            XCTAssertEqual($0 as? TextGenerationAPI.Failure, .refused(.openai))
        }
        // Responses API 里同一回事叫 incomplete。
        XCTAssertThrowsError(try TextGenerationAPI.parse(provider: .openai, data: Data(
            #"{"status":"incomplete","output":[{"type":"message","content":[{"type":"output_text","text":"明天"}]}]}"#.utf8))) {
            XCTAssertEqual($0 as? TextGenerationAPI.Failure, .truncated(.openai))
        }
    }

    func testErrors() {
        XCTAssertThrowsError(try parse(#"{"error":{"message":"overloaded"}}"#)) {
            XCTAssertEqual($0 as? TextGenerationAPI.Failure, .service(.openai, "overloaded"))
        }
        XCTAssertThrowsError(try parse("<html>")) {
            XCTAssertEqual($0 as? TextGenerationAPI.Failure, .malformedResponse)
        }
        // 错误写在 `detail` 里的三种写法。
        for body in [#"{"detail":"Bad thing"}"#, #"{"detail":{"status":"x","message":"Bad thing"}}"#,
                     #"{"detail":[{"loc":["body"],"msg":"Bad thing"}]}"#] {
            XCTAssertEqual(TextGenerationAPI.errorMessage(in: Data(body.utf8)), "Bad thing")
        }
    }
}
