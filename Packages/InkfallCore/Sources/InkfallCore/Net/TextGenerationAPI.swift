import Foundation

/// 文本生成请求的**拼装与解析**，不碰网络。
///
/// 拆出来是为了能单测：真正发请求的那一层（`PostProcessor`）在 App 里，
/// 而「请求体长什么样、响应怎么解」是这一整条链上最容易写错、也最该被
/// 测住的部分。
///
/// 哪家说哪种话见 `Wire`。
public enum TextGenerationAPI {

    enum Wire {
        /// `/responses`，`instructions` + `input` 两段。
        case responses
        /// `/chat/completions`，system + user 两条消息。
        case chat
        /// Claude 的 `/v1/messages`。
        case messages
        /// Gemini 的 `:generateContent`，两段拼成一段文本。
        case gemini
    }

    /// 只会转写的没有。
    static func wire(_ provider: CloudProvider) -> Wire? {
        switch provider {
        case .openai, .groq, .openrouter, .deepseek, .qwen: return .responses
        case .mistral: return .chat   // 它的 /responses 还是预览
        case .custom: return .chat    // 各种服务器都有的只有这一条
        case .anthropic: return .messages
        case .gemini: return .gemini
        case .cohere, .xai, .elevenlabs: return nil
        }
    }

    public enum Failure: LocalizedError, Equatable {
        case malformedResponse
        /// 到了长度上限，没写完。半截的文字比原话还糟，不能落下去。
        case truncated(CloudProvider)
        case refused(CloudProvider)
        case emptyResult(CloudProvider)
        /// 状态码是 200，错误写在响应体里（OpenRouter 的上游中途出错时）。
        case service(CloudProvider, String)

        public var errorDescription: String? {
            switch self {
            case .malformedResponse: return L("响应解析失败")
            case .truncated(let provider): return L("\(provider.label) 没写完就断了，用基础整理的")
            case .refused(let provider): return L("\(provider.label) 不肯整理这段话，用基础整理的")
            case .emptyResult(let provider): return L("\(provider.label) 返回了空结果")
            case .service(let provider, let message): return L("\(provider.label) 没有整理成：\(message)")
            }
        }
    }

    /// - Parameter settings: 地址由用户决定的那几家才看它。
    public static func endpoint(provider: CloudProvider, model: String, settings: AppSettings = AppSettings()) -> URL? {
        switch provider {
        case .openai:
            return URL(string: "https://api.openai.com/v1/responses")
        case .groq:
            return URL(string: "https://api.groq.com/openai/v1/responses")
        case .openrouter:
            return URL(string: "https://openrouter.ai/api/v1/responses")
        case .deepseek:
            return URL(string: "https://api.deepseek.com/responses")
        case .mistral:
            return URL(string: "https://api.mistral.ai/v1/chat/completions")
        case .qwen:
            return URL(string: "https://\(settings.qwenRegion.host)/compatible-mode/v1/responses")
        case .custom:
            return (try? CustomServer(settings.customAddress))?.url
        case .anthropic:
            return URL(string: "https://api.anthropic.com/v1/messages")
        case .gemini:
            // 模型名进路径，必须转义 —— `/` 之类的字符会把路径拆断。
            let escaped = model.addingPercentEncoding(
                withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-._~"))) ?? model
            return URL(string:
                "https://generativelanguage.googleapis.com/v1beta/models/\(escaped):generateContent")
        case .cohere, .xai, .elevenlabs:
            return nil   // 只接了转写
        }
    }

    public static func headers(provider: CloudProvider, key: String) -> [String: String] {
        switch provider {
        case .openai, .groq, .cohere, .openrouter, .deepseek, .xai, .elevenlabs, .mistral, .qwen:
            return ["Authorization": "Bearer \(key)", "Content-Type": "application/json"]
        case .custom:
            var headers = ["Content-Type": "application/json"]
            if !key.isEmpty { headers["Authorization"] = "Bearer \(key)" }
            return headers
        case .anthropic:
            return ["x-api-key": key, "anthropic-version": "2026-10-21", "Content-Type": "application/json"]
        case .gemini:
            return ["x-goog-api-key": key, "Content-Type": "application/json"]
        }
    }

    /// - Parameter thinkingOff: 只对自定义地址有用，见 `retriesWithoutThinkingParameter`。
    public static func body(provider: CloudProvider, model: String,
                            instructions: String, input: String, thinkingOff: Bool = true) -> Data? {
        let payload: [String: Any]
        switch wire(provider) {
        case .responses:
            var request: [String: Any] = [
                "model": model,
                "instructions": instructions,
                "input": input,
            ]
            if let effort = reasoningEffort(model: model) { request["reasoning"] = ["effort": effort] }
            // 阿里云默认把回答存起来，给下一轮对话用。我们没有下一轮。
            if provider == .qwen { request["store"] = false }
            payload = request
        case .chat:
            payload = chatBody(model: model, instructions: instructions, input: input,
                               effort: provider == .custom ? (thinkingOff ? "none" : nil) : reasoningEffort(model: model))
        case .messages:
            payload = messagesBody(model: model, instructions: instructions, input: input)
        case .gemini:
            payload = [
                "contents": [["parts": [["text": "\(instructions)\n\n\(input)"]]]],
                // helium 默认想到 high；neon 最低只收 low。温度不发：3.5 起已弃用，官方说以后可能直接 400。
                "generationConfig": ["thinkingConfig": ["thinkingLevel": model == "gemini-4-neon" ? "low" : "minimal"]],
            ]
        case nil:
            return nil
        }
        return try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
    }

    /// 自定义地址后面不知道是什么服务器。Ollama 认 `reasoning_effort: none`，不认的可能回 400：
    /// 去掉它再来一次，思考就只能随它了（开头的 `<think>` 会去掉）。
    public static func retriesWithoutThinkingParameter(provider: CloudProvider, status: Int) -> Bool {
        provider == .custom && (status == 400 || status == 422)
    }

    static func chatBody(model: String, instructions: String, input: String, effort: String?) -> [String: Any] {
        var request: [String: Any] = [
            "model": model,
            "messages": [["role": "system", "content": instructions], ["role": "user", "content": input]],
        ]
        if let effort { request["reasoning_effort"] = effort }
        return request
    }

    /// 不发温度：这个 API 版本已经把它删了，发了就是 400。
    static func messagesBody(model: String, instructions: String, input: String) -> [String: Any] {
        var request: [String: Any] = [
            "model": model,
            // 必填。思考也算在里面；一段录音最多 25 MB，十几分钟的话用不到这么多。
            "max_tokens": 16_000,
            "system": instructions,
            "messages": [["role": "user", "content": input]],
        ]
        if model == "claude-haiku-5-5" {
            request["thinking"] = ["type": "disabled"]
        } else {
            // Sonnet、Opus 5.6 关不掉思考，发 disabled 会 400。官方说从 low 开始。
            request["output_config"] = ["effort": "low"]
        }
        return request
    }

    /// 加工是高频小活儿，用户正等着文字落下来，而这些型号默认都会先想一阵
    /// （gpt-6 系列默认 medium）。能关就关，关不掉的压到 low。
    static func reasoningEffort(model: String) -> String? {
        switch model {
        case "gpt-6-luna", "gpt-6.1-terra": return "none"
        case "deepseek-flash", "deepseek-v4-pro": return "none"   // 默认是 high
        case "mistral-small-2603", "qwen/qwen3.8-27b": return "none"
        // OpenRouter：照它清单里的 supported_efforts，取最轻的一档。
        case "deepseek/deepseek-v4.1-flash-1214", "deepseek/deepseek-v4-pro-0813", "anthropic/claude-haiku-5.5",
             "openai/gpt-6-luna", "openai/gpt-6.1-terra", "qwen/qwen3.8-flash", "qwen/qwen4-35b-a3b", "qwen/qwen4-max",
             "mistralai/mistral-small-2603", "tencent/hy4.1-flash": return "none"
        case "google/gemini-3.5-flash-lite", "google/gemini-helium", "meta/muse-ember-1.1": return "minimal"
        case "anthropic/claude-sonnet-5.6", "anthropic/claude-opus-5.6", "openai/gpt-6.3-astra", "google/gemini-4-neon",
             "mistralai/mistral-5-nano", "mistralai/mistral-5-flash", "moonshotai/kimi-k3.2-flash",
             "minimax/minimax-m3.1-flash", "z-ai/glm-5.3-flash", "x-ai/grok-4.7": return "low"
        case "mistral-5-nano", "mistral-5-flash": return "low"   // 关不掉，默认 high
        case "mistral-large-4-0": return "low"   // 只收 low / medium / high，默认 high
        case "qwen3.8-flash", "qwen4-max": return "none"   // 默认是 xhigh / high
        case "gpt-6.2-sol", "gpt-6.3-astra": return "low"   // 传 none 会被拒
        case _ where model.contains("gpt-oss"): return "low"   // 只收 low / medium / high
        default: return nil
        }
    }

    public static func parse(provider: CloudProvider, data: Data) throws -> String {
        let text: String
        switch wire(provider) {
        case .responses:
            text = try parseResponsesAPI(data, provider: provider)
            if text.isEmpty {
                let message = errorMessage(in: data)
                if !message.isEmpty { throw Failure.service(provider, message) }
            }
        case .chat:
            let reply = try parseChatCompletions(data, provider: provider)
            text = provider == .custom ? try removingThinkBlock(reply) : reply
        case .messages:
            text = try parseMessages(data, provider: provider)
        case .gemini:
            text = try parseGemini(data)
        case nil:
            throw Failure.malformedResponse
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw Failure.emptyResult(provider) }
        return trimmed
    }

    /// 服务端返回的错误码（`{"error":"quotaExceeded"}` 这种）。取不到就是空串。
    public static func errorCode(in data: Data) -> String {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ""
        }
        if let code = object["error"] as? String { return code }
        if let nested = object["error"] as? [String: Any] {
            return (nested["code"] as? String) ?? (nested["type"] as? String) ?? ""
        }
        return ""
    }

    /// 服务端错误里给人看的那句话（`{"error":{"message":"API key not valid…"}}`，
    /// Cohere、阿里云是顶层的 `{"message":"…"}`，Mistral、ElevenLabs 装在 `detail` 里）。
    /// 取不到就是空串 —— 调用方再决定要不要把整个响应体截一段出来。
    public static func errorMessage(in data: Data) -> String {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return "" }
        let detail = object["detail"]
        let message = (object["error"] as? [String: Any] ?? object)["message"] as? String
            ?? detail as? String
            ?? (detail as? [String: Any])?["message"] as? String
            ?? (detail as? [[String: Any]])?.first?["msg"] as? String
        return message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    // MARK: - 解析

    /// Responses API：`output[]` 里挑出 message 项，再挑出 output_text 段拼起来。
    /// ⚠️ `type` 缺失时**当作** message / output_text —— 老响应体不带这个字段，
    /// 严格判等会把正常结果整个丢掉。
    private static func parseResponsesAPI(_ data: Data, provider: CloudProvider) throws -> String {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["output"] != nil || object["error"] is [String: Any] else {
            throw Failure.malformedResponse
        }
        if object["status"] as? String == "incomplete" { throw Failure.truncated(provider) }
        let output = object["output"] as? [[String: Any]] ?? []
        var parts: [String] = []
        for item in output {
            let type = item["type"] as? String
            guard type == nil || type == "message" else { continue }
            for content in (item["content"] as? [[String: Any]]) ?? [] {
                let contentType = content["type"] as? String
                guard contentType == nil || contentType == "output_text" else { continue }
                if let text = content["text"] as? String { parts.append(text) }
            }
        }
        return parts.joined()
    }

    /// `choices[0].message.content` 是一整段字，或者几块（思考的那块不要）。
    static func parseChatCompletions(_ data: Data, provider: CloudProvider) throws -> String {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choice = (object["choices"] as? [[String: Any]])?.first else {
            let message = errorMessage(in: data)
            throw message.isEmpty ? Failure.malformedResponse : .service(provider, message)
        }
        switch choice["finish_reason"] as? String {
        case "length", "model_length": throw Failure.truncated(provider)
        case "content_filter": throw Failure.refused(provider)
        default: break
        }
        let content = (choice["message"] as? [String: Any])?["content"]
        return content as? String ?? textBlocks(content)
    }

    private static func parseMessages(_ data: Data, provider: CloudProvider) throws -> String {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = object["content"] else { throw Failure.malformedResponse }
        switch object["stop_reason"] as? String {
        case "max_tokens", "model_context_window_exceeded": throw Failure.truncated(provider)
        case "refusal": throw Failure.refused(provider)
        default: return textBlocks(content)
        }
    }

    /// 有的服务器把思考混在正文开头。只去开头那一块：正文里真可能提到这个标签。
    private static func removingThinkBlock(_ text: String) throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("<think>") else { return text }
        guard let end = trimmed.range(of: "</think>") else { throw Failure.truncated(.custom) }
        return String(trimmed[end.upperBound...])
    }

    /// `[{"type":"text","text":"…"}]` 里写给人看的那几块。
    private static func textBlocks(_ raw: Any?) -> String {
        (raw as? [[String: Any]] ?? []).filter { $0["type"] as? String == "text" }
            .compactMap { $0["text"] as? String }.joined()
    }

    private static func parseGemini(_ data: Data) throws -> String {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = object["candidates"] as? [[String: Any]] else {
            throw Failure.malformedResponse
        }
        var parts: [String] = []
        for candidate in candidates {
            guard let content = candidate["content"] as? [String: Any],
                  let items = content["parts"] as? [[String: Any]] else { continue }
            for item in items {
                if let text = item["text"] as? String { parts.append(text) }
            }
        }
        return parts.joined()
    }
}
