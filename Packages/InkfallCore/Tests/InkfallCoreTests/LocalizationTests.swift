import XCTest
@testable import InkfallCore

/// 三种语言齐不齐，靠扫源码来保证：漏翻一句，编译器不会说话，用户才会看到。
final class LocalizationTests: XCTestCase {

    // MARK: - 选哪种语言

    func testFollowsTheSystemOrder() {
        func pick(_ tags: String...) -> UILanguage { .resolve(.system, preferred: tags) }
        XCTAssertEqual(pick("zh-Hans-JP", "en-JP", "ja-JP"), .zh)
        XCTAssertEqual(pick("zh-Hant-TW"), .zh)
        XCTAssertEqual(pick("ja-JP", "en-US"), .ja)
        XCTAssertEqual(pick("fr-FR", "ja-JP"), .ja, "系统排第一的我们没有，就看下一个")
        XCTAssertEqual(pick("fr-FR"), .en, "一个都没有就用英文")
        XCTAssertEqual(pick(), .en)
    }

    func testChosenLanguageWinsOverTheSystem() {
        XCTAssertEqual(UILanguage.resolve(.ja, preferred: ["zh-Hans"]), .ja)
        XCTAssertEqual(UILanguage.resolve(.zh, preferred: ["en"]), .zh)
    }

    func testFirstRunSpeaksTheSystemLanguage() {
        func first(_ tags: String...) -> AppSettings { .firstRun(preferredLanguages: tags) }
        XCTAssertEqual(first("en-US").fixedTranscriptionLanguage, .en)
        XCTAssertEqual(first("ja-JP", "en-US").fixedTranscriptionLanguage, .ja)
        XCTAssertEqual(first("zh-Hans-CN").transcriptionLanguageMode, .fixed)
        XCTAssertEqual(first("fr-FR").transcriptionLanguageMode, .auto)
        XCTAssertEqual(first(), AppSettings())
    }

    func testChoosingInOnboardingAlsoSetsTheSpokenLanguage() {
        var new = AppSettings.firstRun(preferredLanguages: ["fr-FR"])
        new.chooseLanguageInOnboarding(.ja, preferredLanguages: ["fr-FR"])
        XCTAssertEqual(new.appLanguage, .ja)
        XCTAssertEqual(new.transcriptionLanguageMode, .fixed)
        XCTAssertEqual(new.fixedTranscriptionLanguage, .ja)
        new.chooseLanguageInOnboarding(.system, preferredLanguages: ["fr-FR"])
        XCTAssertEqual(new.transcriptionLanguageMode, .auto, "选回跟随系统，说的语言也回去")

        var old = AppSettings()
        old.hasCompletedOnboarding = true
        old.chooseLanguageInOnboarding(.en, preferredLanguages: ["zh-Hans"])
        XCTAssertEqual(old.appLanguage, .en)
        XCTAssertEqual(old.fixedTranscriptionLanguage, .zh, "老用户说的语言不动")
    }

    // MARK: - 取文字

    func testFillsPlaceholders() {
        let text: UIString = "已粘回 \("WTome")"
        XCTAssertEqual(UIText.string(text, in: .zh), "已粘回 WTome")
        XCTAssertEqual(UIText.string(text, in: .en), "Pasted into WTome")
        XCTAssertEqual(UIText.string(text, in: .ja), "WTome に貼り付けました")
        XCTAssertEqual(UIText.fill("{2} of {1}", ["a", "b"]), "b of a")
        XCTAssertEqual(UIText.fill("{} {}", ["{}", "x"]), "{} x", "参数里的花括号原样留着")
    }

    func testContextPicksItsOwnTranslation() {
        XCTAssertEqual(UIText.string("转写", in: .en), "Transcribe")
        XCTAssertEqual(UIText.string("转写", context: "刘海", in: .en), "Text")
        XCTAssertEqual(UIText.string("转写", context: "刘海", in: .zh), "转写")
    }

    func testSwitchingChangesWhatTheSidebarSays() {
        defer { UIText.language = .zh }
        var settings = AppSettings()
        settings.autoPasteEnabled = false
        func said() -> String {
            SettingsStatus.of(.landing, settings: settings, shortcuts: ShortcutsConfig(), facts: .init()).text
        }
        XCTAssertEqual(said(), "只放进剪贴板")
        UIText.language = .en
        XCTAssertEqual(said(), "Copy to the clipboard only")
        XCTAssertEqual(ShortcutsConfig().overlayHold.compactLabel, "Right ⌥")
        UIText.language = .ja
        XCTAssertEqual(said(), "クリップボードに入れるだけ")
    }

    // MARK: - 齐不齐

    func testEveryTranslationKeepsItsPlaceholders() {
        for (key, entry) in UIStrings.table {
            let args = (0..<key.components(separatedBy: "{}").count - 1).map { "<\($0)>" }
            for (name, text) in [("en", entry.en), ("ja", entry.ja)] {
                XCTAssertFalse(text.isEmpty, "\(name) 是空的：\(key)")
                let filled = UIText.fill(text, args)
                for arg in args { XCTAssertTrue(filled.contains(arg), "\(name) 少了 \(arg)：\(key)") }
                XCTAssertFalse(filled.contains("{"), "\(name) 多了占位符：\(key)")
            }
        }
    }

    func testEnglishHasNoChineseLeft() {
        for (key, entry) in UIStrings.table {
            XCTAssertNil(entry.en.range(of: #"[\x{4E00}-\x{9FFF}，。；：（）「」]"#, options: .regularExpression), key)
        }
    }

    func testEverythingWrappedIsTranslatedAndNothingIsStale() throws {
        var used = Set<String>()
        for (file, literal) in try Self.literals() {
            guard let key = literal.key else { continue }
            used.insert(key)
            XCTAssertNotNil(UIStrings.table[key], "\(file):\(literal.line) 没有译文：\(key)")
        }
        XCTAssertGreaterThan(used.count, 200, "扫描没找到东西，多半是路径变了")
        XCTAssertEqual(Set(UIStrings.table.keys).subtracting(used), [], "这些译文已经没人用了")
    }

    /// 界面代码里直接写的中文：不是日志、不是自测输出，就该套 `L`。
    func testNoBareChineseInInterfaceCode() throws {
        for (file, literal) in try Self.literals() where literal.key == nil && Self.isInterface(file) {
            guard literal.text.range(of: #"[\x{4E00}-\x{9FFF}]"#, options: .regularExpression) != nil else { continue }
            // `L("转写", context: "刘海")` 里的 context 也不是给人看的。
            if literal.callers.last == "L" || literal.callers.contains(where: Self.notForPeople.contains) { continue }
            XCTFail("\(file):\(literal.line) 没有套 L：\(literal.text)")
        }
    }

    private static let notForPeople: Set<String> = ["write", "emit", "check", "fail", "preconditionFailure", "cancelFace"]

    /// main.swift 里自测和界面混在一起，靠上面那条「译文齐不齐」管，不在这里查。
    private static func isInterface(_ file: String) -> Bool {
        let core = ["SettingsPath.swift", "OverlayNotice.swift", "ShortcutRecorder.swift", "FacingGesture.swift", "APIKeyNormalization.swift", "CloudFailure.swift"]
        return file.hasPrefix("App/") && !["App/main.swift", "App/Platform/SpeechCheck.swift", "App/Platform/HotkeyMonitor.swift"].contains(file)
            && !file.hasSuffix("NotchOverlay.swift") || core.contains { file.hasSuffix($0) }
    }

    // MARK: - 扫源码

    private struct Literal {
        var line: Int
        /// 字面量的正文，插值换成 `{}`。
        var text: String
        /// 被 `L(` 直接包着时，它在表里的键。
        var key: String?
        /// 外面一层层是哪些调用。
        var callers: [String]
    }

    private static func literals() throws -> [(String, Literal)] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../..").standardizedFileURL
        var found: [(String, Literal)] = []
        for folder in ["App", "Packages/InkfallCore/Sources"] {
            let files = FileManager.default.enumerator(at: root.appendingPathComponent(folder), includingPropertiesForKeys: nil)
            while let url = files?.nextObject() as? URL {
                guard url.pathExtension == "swift", !url.path.contains("/Localization/") else { continue }
                let name = String(url.standardizedFileURL.path.dropFirst(root.path.count + 1))
                var scanner = Scanner(Array(try String(contentsOf: url, encoding: .utf8)))
                scanner.run()
                found += scanner.found.map { (name, $0) }
            }
        }
        return found
    }

    /// 只认得够用的 Swift：注释、字符串（含插值里的字符串）、括号外面是谁。
    private struct Scanner {
        let s: [Character]
        var i = 0, line = 1
        var callers: [String] = []
        var found: [Literal] = []

        init(_ s: [Character]) { self.s = s }

        mutating func run(untilClosed: Bool = false) {
            var word = ""
            let depth = callers.count
            while i < s.count {
                let c = s[i]
                if c == "/", i + 1 < s.count, s[i + 1] == "/" {
                    while i < s.count, s[i] != "\n" { i += 1 }
                    continue
                }
                if c == "\"" {
                    if i > 0, s[i - 1] == "#" { skipRaw() } else { literal() }
                    word = ""
                    continue
                }
                if c == "\n" { line += 1 }
                if c == "(" { callers.append(word) }
                if c == ")" {
                    if untilClosed, callers.count == depth { return }
                    if !callers.isEmpty { callers.removeLast() }
                }
                word = c.isLetter || c.isNumber || c == "_" ? word + String(c) : ""
                i += 1
            }
        }

        private mutating func skipRaw() {
            i += 1
            while i + 1 < s.count, !(s[i] == "\"" && s[i + 1] == "#") { i += 1 }
            i += 2
        }

        private mutating func literal() {
            let start = line, wrapped = callers.last == "L" && s[i - 1] == "("
            var text = ""
            i += 1
            while i < s.count, s[i] != "\"" {
                if s[i] == "\\" {
                    switch s[i + 1] {
                    case "(":
                        i += 2
                        text += "{}"
                        callers.append("")
                        run(untilClosed: true)
                        callers.removeLast()
                        i += 1
                        continue
                    case "n": text += "\n"
                    case "t": text += "\t"
                    default: text.append(s[i + 1])
                    }
                    i += 2
                    continue
                }
                text.append(s[i])
                i += 1
            }
            i += 1
            var key = wrapped ? text : nil
            // L("转写", context: "刘海")
            let after = String(s[i..<min(i + 40, s.count)])
            if wrapped, after.hasPrefix(", context: \"") {
                key = text + "|" + after.dropFirst(", context: \"".count).prefix { $0 != "\"" }
            }
            found.append(Literal(line: start, text: text, key: key, callers: callers))
        }
    }
}
