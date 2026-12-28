import XCTest
@testable import InkfallCore

/// 「哪家用哪个型号」存成一张表。老文件一家一个字段，读进来一个都不能丢。
final class ModelChoiceTests: XCTestCase {

    private func decode(_ json: String) throws -> AppSettings {
        var s = try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
        s.sanitize()
        return s
    }

    /// 0.3.0 写在盘上的样子，每一处都特意选了**不是默认**的那个。
    private let old = """
    {"transcriptionMode":"local","postProcessingProvider":"openai","postProcessingPreset":"meeting",
     "selectedOpenAiModel":"gpt-transcribe","selectedGroqModel":"whisper-large-v3",
     "selectedGeminiModel":"gemini-transcribe-1","selectedCohereModel":"cohere-transcribe-2.0-nano",
     "selectedLocalModelId":"whisper-large","selectedOpenAiPostProcessModel":"gpt-6-luna",
     "openAiProviderEnabled":false,"groqProviderEnabled":false,"geminiProviderEnabled":false,
     "postProcessingPresetModels":{
      "light":{"provider":"openai","openaiModel":"gpt-6.2-sol","groqModel":"openai/gpt-oss-120b","geminiModel":"gemini-helium"},
      "meeting":{"provider":"openai","openaiModel":"gpt-6-luna","groqModel":"openai/gpt-oss-20b","geminiModel":"gemini-3.5-flash-lite"}}}
    """

    func testOldFileKeepsEveryChoice() throws {
        let s = try decode(old)
        XCTAssertEqual(s.transcriptionModel(for: .openai), "gpt-transcribe")
        XCTAssertEqual(s.transcriptionModel(for: .groq), "whisper-large-v3")
        XCTAssertEqual(s.transcriptionModel(for: .gemini), "gemini-transcribe-1")
        XCTAssertEqual(s.transcriptionModel(for: .cohere), "cohere-transcribe-2.0-nano")
        XCTAssertEqual(s.selectedLocalModelId, "whisper-large")
        XCTAssertEqual(s.postProcessingProvider, .openai)
        XCTAssertEqual(s.postProcessingPreset, .meeting)
        let expected: [CloudProvider: (light: String, meeting: String)] = [
            .openai: ("gpt-6.2-sol", "gpt-6-luna"),
            .groq: ("openai/gpt-oss-120b", "openai/gpt-oss-20b"),
            .gemini: ("gemini-helium", "gemini-3.5-flash-lite"),
        ]
        for (provider, models) in expected {
            var picked = s
            picked.postProcessingProvider = provider
            XCTAssertEqual(picked.postProcessingModel(for: .light), models.light)
            XCTAssertEqual(picked.postProcessingModel(for: .meeting), models.meeting)
            // 老文件里没写的那几种，用这一家的默认。
            XCTAssertEqual(picked.postProcessingModel(for: .email),
                           ProviderModels.postProcessingDefault(provider, fast: false))
        }
    }

    /// 存一次就换成新写法，再读回来还是原样；老字段不再写。
    func testRewrittenFileReadsBackTheSame() throws {
        let s = try decode(old)
        let data = try JSONEncoder().encode(s)
        XCTAssertEqual(try decode(String(decoding: data, as: UTF8.self)), s)
        let keys = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any]).keys
        XCTAssertTrue(keys.contains("transcriptionModels") && keys.contains("postProcessingModels"))
        XCTAssertFalse(keys.contains("selectedGroqModel") || keys.contains("postProcessingPresetModels"))
    }

    /// 没选过的不写进文件：以后默认换了，没选过的人跟着换。
    func testOnlyRealChoicesAreStored() {
        var s = AppSettings()
        s.sanitize()
        XCTAssertEqual(s.transcriptionModels, [:])
        XCTAssertEqual(s.postProcessingModels, [:])
        s.setTranscriptionModel("whisper-large-v3", for: .groq)
        XCTAssertEqual(s.transcriptionModels, ["groq": "whisper-large-v3"])
        XCTAssertEqual(s.transcriptionModel(for: .gemini), "gemini-3.5-flash-lite")
    }

    /// 表里没有的型号丢掉、回到默认；不认识的供应商是更新的版本写的，留着。
    func testSanitizeDropsRetiredModelsButKeepsUnknownProviders() throws {
        let s = try decode("""
        {"transcriptionModels":{"groq":"made-up","from-the-future":"x"},
         "postProcessingModels":{"light":{"groq":"qwen/qwen3-32b","from-the-future":"y"},"email":{"openai":"gpt-4.1"}}}
        """)
        XCTAssertEqual(s.transcriptionModels, ["from-the-future": "x"])
        XCTAssertEqual(s.postProcessingModels, ["light": ["from-the-future": "y"]])
        XCTAssertEqual(s.transcriptionModel(for: .groq), "whisper-large-v3-turbo")
    }

    /// 坏掉的一处只影响它自己。
    func testBrokenOldFieldOnlyLosesItself() throws {
        let s = try decode(#"{"selectedGroqModel":42,"selectedCohereModel":"cohere-transcribe-2.0-nano","postProcessingPresetModels":"x"}"#)
        XCTAssertEqual(s.transcriptionModels, ["cohere": "cohere-transcribe-2.0-nano"])
        XCTAssertEqual(s.postProcessingModels, [:])
    }
}
