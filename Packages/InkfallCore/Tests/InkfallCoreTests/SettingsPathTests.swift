import XCTest
@testable import InkfallCore

final class SettingsPathTests: XCTestCase {

    private func text(_ step: SettingsStep, _ change: (inout AppSettings, inout SettingsStatus.Facts) -> Void = { _, _ in }) -> SettingsStatus {
        var s = AppSettings(), f = SettingsStatus.Facts()
        change(&s, &f)
        return SettingsStatus.of(step, settings: s, shortcuts: ShortcutsConfig(), facts: f)
    }

    func testDefaultsReadAsASentence() {
        XCTAssertEqual(SettingsStep.allCases.map { text($0).text },
                       ["右 ⌥ · 右 ⌥ Space", "本机 · 中文", "轻度整理 · Groq", "粘回说话时的窗口", "关着", "两项都给了"])
        XCTAssertFalse(SettingsStep.allCases.contains { text($0).broken })
    }

    /// 实验功能不混在每句话都要走的那条路里，默认也不开。
    func testExperimentsStayOffThePath() {
        XCTAssertEqual(SettingsStep.path, [.speak, .transcription, .processing, .landing])
        XCTAssertEqual(SettingsStep.experiments, [.facing])
        XCTAssertFalse(AppSettings().faceToTalkEnabled)
        XCTAssertEqual(Set(SettingsStep.path + SettingsStep.experiments + [.permissions]), Set(SettingsStep.allCases), "每一页都要有入口")
    }

    /// 缺辅助功能会弄坏三步，每一步都要自己说出来。
    func testMissingAccessibilityShowsOnEveryStepItBreaks() {
        let broken = SettingsStep.allCases.filter { step in text(step) { _ = $0; $1.accessibility = false }.broken }
        XCTAssertEqual(broken, [.speak, .landing, .permissions])
        XCTAssertFalse(text(.landing) { $0.autoPasteEnabled = false; $1.accessibility = false }.broken, "只复制不需要它")
    }

    func testTranscriptionProblems() {
        XCTAssertEqual(text(.transcription) { $0.transcriptionMode = .cohere; _ = $1 }.text, "Cohere · 中文")
        XCTAssertTrue(text(.transcription) { $0.transcriptionMode = .cohere; $1.missingKeys = [.cohere] }.broken)
        XCTAssertTrue(text(.transcription) { _ = $0; $1.localModelReady = false }.broken)
        XCTAssertFalse(text(.transcription) { $0.transcriptionMode = .groq; $1.localModelReady = false }.broken)
        XCTAssertEqual(text(.transcription) { $0.transcriptionLanguageMode = .auto; _ = $1 }.text, "本机 · 自动检测")
    }

    func testProcessing() {
        XCTAssertEqual(text(.processing) { $0.postProcessingEnabled = false; $1.missingKeys = [.groq] }.text, "关着，原样落下")
        XCTAssertEqual(text(.processing) { $0.postProcessingPreset = .basic; $1.missingKeys = [.groq] }, .init(text: "基础整理 · 本机"))
        XCTAssertTrue(text(.processing) { _ = $0; $1.missingKeys = [.groq] }.broken)
        XCTAssertTrue(text(.processing) { $0.postProcessingPreset = .custom; _ = $1 }.broken)
        XCTAssertFalse(text(.processing) { $0.postProcessingPreset = .custom; $0.customPostProcessingPrompt = "译成英文"; _ = $1 }.broken)
    }

    func testFacing() {
        XCTAssertEqual(text(.facing) { $0.faceToTalkEnabled = true; $1.faceAppName = "WTome" }.text, "开着，只在 WTome 里")
        XCTAssertEqual(text(.facing) { $0.faceToTalkEnabled = true; $0.faceOnlyApp = ""; _ = $1 }.text, "开着，任何 App")
        XCTAssertTrue(text(.facing) { $0.faceToTalkEnabled = true; $1.motionDenied = true }.broken)
        XCTAssertFalse(text(.facing) { _ = $0; $1.motionDenied = true }.broken, "没在用就不算坏")
    }

    /// 在后台下的大模型要记得住，但不能指着一个不存在的、或已经在用的。
    func testPendingLocalModelSurvivesButStaysSane() throws {
        var s = AppSettings()
        s.pendingLocalModelId = "whisper-turbo"
        s.sanitize()
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s)).pendingLocalModelId, "whisper-turbo")
        s.selectedLocalModelId = "whisper-turbo"
        s.sanitize()
        XCTAssertEqual(s.pendingLocalModelId, "")
        s.pendingLocalModelId = "没有这个"
        s.sanitize()
        XCTAssertEqual(s.pendingLocalModelId, "")
    }
}
