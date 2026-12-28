import XCTest
@testable import InkfallCore

/// 自定义地址：贴进来的各种写法、什么时候准用 http、没有 key 也算正常。
final class CustomServerTests: XCTestCase {

    private func url(_ raw: String) -> String? { (try? CustomServer(raw))?.url.absoluteString }
    private func problem(_ raw: String) -> CustomServer.Problem? {
        do { _ = try CustomServer(raw); return nil } catch { return error }
    }

    func testAcceptsWhatPeoplePaste() {
        for raw in ["http://localhost:11434", "http://localhost:11434/", "http://localhost:11434/v1", " http://localhost:11434/v1/ \n",
                    "http://localhost:11434/v1/chat/completions", "http://localhost:11434/v1/chat/completions/",
                    "localhost:11434", "localhost:11434/v1", "HTTP://LocalHost:11434", "http://localhost:11434/v1/models",
                    "http://localhost:11434/v1/responses"] {
            XCTAssertEqual(url(raw), "http://localhost:11434/v1/chat/completions", raw)
        }
        // 版本写在中间或不叫 v1 的，照原样接上去。
        XCTAssertEqual(url("https://api.example.com/openai/v1"), "https://api.example.com/openai/v1/chat/completions")
        XCTAssertEqual(url("https://api.example.com/api/paas/v4/"), "https://api.example.com/api/paas/v4/chat/completions")
        XCTAssertEqual(url("https://api.example.com/v1beta/openai"), "https://api.example.com/v1beta/openai/chat/completions")
        XCTAssertEqual(url("https://me.example.com/ollama"), "https://me.example.com/ollama/v1/chat/completions")
        // 贴了完整地址就一个字不改。
        XCTAssertEqual(url("https://me.example.com/api/chat/completions"), "https://me.example.com/api/chat/completions")
        // 没写协议：外面的地址补 https。
        XCTAssertEqual(url("api.example.com/v1"), "https://api.example.com/v1/chat/completions")
        XCTAssertEqual(url("192.168.1.5:1234"), "http://192.168.1.5:1234/v1/chat/completions")
        // Ollama 的监听地址，照着贴也连得上。
        XCTAssertEqual(url("0.0.0.0:11434"), "http://127.0.0.1:11434/v1/chat/completions")
    }

    func testPlainHTTPOnlyNearby() {
        for raw in ["http://127.0.0.1:1", "http://127.8.8.8", "http://[::1]:11434", "http://10.0.0.2", "http://172.16.0.1", "http://172.31.9.9",
                    "http://192.168.0.9:1234/v1", "http://169.254.1.1", "http://mac-mini.local:11434", "http://nas:11434",
                    "http://[fe80::1]", "http://[fd12::1]:80"] {
            XCTAssertNil(problem(raw), raw)
        }
        for raw in ["http://api.example.com", "http://8.8.8.8", "http://172.32.0.1", "http://192.169.0.1", "http://100.64.0.1",
                    "http://[2001:db8::1]", "http://localhost.example.com", "http://127.0.0.1.example.com",
                    // 换个写法的 8.8.8.8，看着像局域网的机器名。
                    "http://134744072", "http://0x08080808", "http://foo.lan"] {
            XCTAssertEqual(problem(raw), .needsHTTPS, raw)
        }
        XCTAssertNil(problem("https://8.8.8.8/v1"))
    }

    func testRejectsWhatIsNotAnAddress() {
        XCTAssertEqual(problem(" "), .empty)
        for raw in ["ftp://localhost", "http://", "你好 世界", "http://user:pass@localhost", "http://localhost@evil.example.com"] {
            XCTAssertEqual(problem(raw), .malformed, raw)
        }
    }

    /// 「文字留在这台 Mac 上」只在真的是这样时才说。
    func testStaysOnThisMac() throws {
        func stays(_ raw: String, _ model: String = "qwen3:8b") -> Bool {
            (try? CustomServer(raw))?.staysOnThisMac(model: model) ?? false
        }
        XCTAssertTrue(stays("localhost:11434"))
        XCTAssertTrue(stays("http://127.0.0.1:1234/v1"))
        XCTAssertTrue(stays("http://[::1]:1234"))
        XCTAssertFalse(stays("192.168.1.5:1234"), "局域网上的另一台")
        XCTAssertFalse(stays("nas:11434"))
        XCTAssertFalse(stays("https://api.example.com"))
        XCTAssertFalse(stays("localhost:11434", "gemma4:cloud"), "Ollama 的云端型号从本机转出去")
        XCTAssertFalse(stays("localhost:11434", "gpt-oss:120b-cloud"))
        XCTAssertEqual(try CustomServer("http://[::1]:1234").host, "::1")
    }

    // MARK: 设置

    private func settings(_ address: String, _ model: String) -> AppSettings {
        var s = AppSettings()
        s.postProcessingChoice = .custom
        s.customAddress = address
        s.customModel = model
        s.sanitize()
        return s
    }

    func testStoredAndReadBack() throws {
        let s = settings("localhost:11434", " qwen3:8b ")
        let back = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back, s)
        for preset in PostProcessingPreset.allCases { XCTAssertEqual(back.postProcessingModel(for: preset), "qwen3:8b") }
        XCTAssertEqual(TextGenerationAPI.endpoint(provider: .custom, model: "x", settings: back)?.absoluteString,
                       "http://localhost:11434/v1/chat/completions")
        XCTAssertNil(TextGenerationAPI.endpoint(provider: .custom, model: "x", settings: AppSettings()))
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8)).customAddress, "")
    }

    /// 没有 key 是正常的；没有地址或型号才算没配好。
    func testWhatIsMissing() {
        let missing: Set<CloudProvider> = [.custom, .groq]
        XCTAssertNil(settings("localhost:11434", "m").processingGap(missingKeys: missing))
        XCTAssertEqual(settings("", "m").processingGap(missingKeys: missing), .noAddress)
        XCTAssertEqual(settings("ftp://x", "m").processingGap(missingKeys: missing), .badAddress)
        XCTAssertEqual(settings("http://api.example.com", "m").processingGap(missingKeys: missing), .needsHTTPS)
        XCTAssertEqual(settings("localhost:11434", " ").processingGap(missingKeys: missing), .noModel)
        XCTAssertEqual(AppSettings().processingGap(missingKeys: missing), .missingKey(.groq))
        XCTAssertNil(AppSettings().processingGap(missingKeys: []))

        var facts = SettingsStatus.Facts()
        facts.missingKeys = missing
        func status(_ s: AppSettings) -> SettingsStatus { .of(.processing, settings: s, shortcuts: ShortcutsConfig(), facts: facts) }
        XCTAssertEqual(status(settings("localhost:11434", "m")), .init(text: "轻度整理 · 自定义地址"))
        XCTAssertEqual(status(settings("", "")), .init(text: "还没填地址", broken: true))
        XCTAssertEqual(status(settings("localhost:1", "")), .init(text: "还没填型号", broken: true))
    }

    // MARK: 请求与解析

    func testKeyIsOptional() {
        XCTAssertEqual(TextGenerationAPI.headers(provider: .custom, key: ""), ["Content-Type": "application/json"])
        XCTAssertEqual(TextGenerationAPI.headers(provider: .custom, key: "k")["Authorization"], "Bearer k")
        XCTAssertFalse(CloudProvider.custom.needsKey)
        XCTAssertTrue(CloudProvider.allCases.filter { $0 != .custom }.allSatisfy(\.needsKey))
        XCTAssertEqual(APIKeyNormalization.environmentVariableName(.custom), "INKFALL_CUSTOM_API_KEY")
    }

    /// 先请它别思考；不认这个参数的服务器回 400，就去掉再来一次。
    func testThinkingOffWithoutBreakingServers() throws {
        func effort(_ off: Bool) throws -> String? {
            let data = try XCTUnwrap(TextGenerationAPI.body(provider: .custom, model: "m", instructions: "a", input: "b", thinkingOff: off))
            return (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["reasoning_effort"] as? String
        }
        XCTAssertEqual(try effort(true), "none")
        XCTAssertNil(try effort(false))
        XCTAssertTrue(TextGenerationAPI.retriesWithoutThinkingParameter(provider: .custom, status: 400))
        XCTAssertTrue(TextGenerationAPI.retriesWithoutThinkingParameter(provider: .custom, status: 422))
        XCTAssertFalse(TextGenerationAPI.retriesWithoutThinkingParameter(provider: .custom, status: 401))
        XCTAssertFalse(TextGenerationAPI.retriesWithoutThinkingParameter(provider: .mistral, status: 400))
    }

    func testStripsALeadingThinkBlock() throws {
        func parse(_ content: String, _ provider: CloudProvider = .custom) throws -> String {
            let data = try JSONSerialization.data(withJSONObject: ["choices": [["finish_reason": "stop", "message": ["content": content]]]])
            return try TextGenerationAPI.parse(provider: provider, data: data)
        }
        XCTAssertEqual(try parse("<think>\n想一想\n</think>\n\n好。"), "好。")
        XCTAssertEqual(try parse("\n<think></think>好。"), "好。")
        XCTAssertEqual(try parse("标签 <think>x</think> 在中间"), "标签 <think>x</think> 在中间", "只去开头那一块")
        XCTAssertThrowsError(try parse("<think>想到一半")) {
            XCTAssertEqual($0 as? TextGenerationAPI.Failure, .truncated(.custom))
        }
        XCTAssertThrowsError(try parse("<think>想</think>"))
    }

    func testErrors() {
        func say(_ status: Int, _ body: String) -> String {
            CloudFailureKind.message(status: status, provider: .custom, label: CloudProvider.custom.label, body: Data(body.utf8))
        }
        XCTAssertEqual(say(401, "{}"), "自定义地址要一把有效的 key（401）")
        XCTAssertEqual(say(404, #"{"error":{"message":"model \"m\" not found","type":"api_error"}}"#),
                       #"自定义地址 返回 404：model "m" not found"#)
    }
}
