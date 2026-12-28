import XCTest
@testable import InkfallCore

/// 整理用谁：默认跟着转写走，也可以单独选一家。
final class CleanUpProviderTests: XCTestCase {

    private func decode(_ json: String) throws -> AppSettings {
        var s = try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
        s.sanitize()
        return s
    }

    private func settings(_ mode: TranscriptionMode) -> AppSettings {
        var s = AppSettings()
        s.transcriptionMode = mode
        s.sanitize()
        return s
    }

    func testFollowsByDefault() {
        for mode: TranscriptionMode in [.openai, .groq, .gemini, .openrouter] {
            let s = settings(mode)
            XCTAssertEqual(s.postProcessingProvider.rawValue, mode.rawValue)
            XCTAssertNil(s.postProcessingChoice, "nil = 和转写同一家")
            XCTAssertEqual(s.activeCloudProviders, [s.postProcessingProvider])
        }
    }

    /// 单独选的，换转写、存盘再读都不变。
    func testPickSurvivesChangingTranscription() throws {
        var s = settings(.groq)
        s.postProcessingChoice = .gemini
        for mode: TranscriptionMode in [.groq, .openai, .cohere, .local, .gemini, .openrouter] {
            s.transcriptionMode = mode
            s.sanitize()
            XCTAssertEqual(s.postProcessingProvider, .gemini, mode.rawValue)
            XCTAssertEqual(s.postProcessingChoice, .gemini)
        }
        let back = try decode(String(decoding: JSONEncoder().encode(s), as: UTF8.self))
        XCTAssertEqual(back, s)
        XCTAssertEqual(back.activeCloudProviders, [.openrouter, .gemini])
    }

    /// 单独选了和转写一样的那家，也算单独选的。
    func testPickingTheSameProviderPinsIt() {
        var s = settings(.groq)
        s.postProcessingChoice = .groq
        s.transcriptionMode = .openai
        s.sanitize()
        XCTAssertEqual(s.postProcessingProvider, .groq)
    }

    func testBackToFollowing() {
        var s = settings(.groq)
        s.postProcessingChoice = .gemini
        s.postProcessingChoice = nil
        XCTAssertEqual(s.postProcessingProvider, .groq)
        // 跟着的那家不会整理时，用上次单独选的。
        s.transcriptionMode = .cohere
        s.sanitize()
        XCTAssertEqual(s.postProcessingProvider, .gemini)
        XCTAssertEqual(s.postProcessingChoice, .gemini, "没有可跟的，就显示真正在用的")
    }

    func testFollowerWithoutAPickFallsBackToTheDefault() {
        var s = settings(.openai)
        s.transcriptionMode = .local
        s.sanitize()
        XCTAssertEqual(s.postProcessingProvider, .groq)
        s.transcriptionMode = .gemini
        s.sanitize()
        XCTAssertEqual(s.postProcessingProvider, .gemini, "没单独选过，换回来还是跟着")
    }

    // MARK: 老文件

    /// 0.3.0 里整理总是等于转写那家：读进来是「跟着」，换转写时继续跟。
    func testOldFileThatFollowedKeepsFollowing() throws {
        var s = try decode(#"{"transcriptionMode":"openai","postProcessingProvider":"openai"}"#)
        XCTAssertNil(s.postProcessingChoice)
        XCTAssertEqual(s.postProcessingProvider, .openai)
        s.transcriptionMode = .gemini
        s.sanitize()
        XCTAssertEqual(s.postProcessingProvider, .gemini)
    }

    /// 本机、Cohere 的人另选过一家：还用那家；以后换成会整理的转写，和以前一样跟过去。
    func testOldFileWithASeparatePickKeepsIt() throws {
        for mode in ["local", "cohere"] {
            var s = try decode(#"{"transcriptionMode":"\#(mode)","postProcessingProvider":"gemini"}"#)
            XCTAssertEqual(s.postProcessingProvider, .gemini)
            s.transcriptionMode = .groq
            s.sanitize()
            XCTAssertEqual(s.postProcessingProvider, .groq)
        }
    }

    /// 只会转写的写进了整理：换成默认，不留一个用不了的。
    func testUnusablePickFallsBack() throws {
        XCTAssertEqual(try decode(#"{"postProcessingFollows":false,"postProcessingPick":"cohere"}"#).postProcessingProvider, .groq)
        XCTAssertEqual(try decode(#"{"postProcessingFollows":false,"postProcessingPick":"from-the-future"}"#).postProcessingProvider, .groq)
    }

    // MARK: 侧栏、送出去的、都看真正在用的那家

    func testStatusAndRequestUseTheRealProvider() {
        var s = settings(.groq)
        s.postProcessingChoice = .gemini
        var facts = SettingsStatus.Facts()
        func status() -> SettingsStatus { .of(.processing, settings: s, shortcuts: ShortcutsConfig(), facts: facts) }
        XCTAssertEqual(status().text, "轻度整理 · Gemini")
        facts.missingKeys = [.groq]
        XCTAssertFalse(status().broken, "缺的是转写那家的 key，不是整理的")
        facts.missingKeys = [.gemini]
        XCTAssertEqual(status(), .init(text: "Gemini 还没有 key", broken: true))
        XCTAssertEqual(PostProcessingPolicy.decide(settings: s, durationMs: 9_000, transcript: "明天下午三点的会改到四点"),
                       .cloud(preset: .light, provider: .gemini, model: "gemini-3.5-flash-lite"))
    }
}
