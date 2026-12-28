import Foundation

/// 文本生成请求的**拼装与解析**，不碰网络。
///
/// 拆出来是为了能单测：真正发请求的那一层（`PostProcessor`）在 App 里，
/// 而「请求体长什么样、响应怎么解」是这一整条链上最容易写错、也最该被
/// 测住的部分。
///
/// OpenAI / Groq / OpenRouter / DeepSeek 走 **Responses API**（`/v1/responses`，`instructions` +
/// `input` 两段），与 Tauri 版一致 —— 不是 chat/completions。
/// Gemini 走 `:generateContent`，instructions 与 input 拼成一段文本。
public enum TextGenerationAPI {

    public enum Failure: LocalizedError, Equatable {
        case malformedResponse
        case emptyResult(CloudProvider)
        /// 状态码是 200，错误写在响应体里（OpenRouter 的上游中途出错时）。
        case service(CloudProvider, String)

        public var errorDescription: String? {
            switch self {
            case .malformedResponse: return L("响应解析失败")
            case .emptyResult(let provider): return L("\(provider.label) 返回了空结果")
            case .service(let provider, let message): return L("\(provider.label) 没有整理成：\(message)")
            }
        }
    }

    public static func endpoint(provider: CloudProvider, model: String) -> URL? {
        switch provider {
        case .openai:
            return URL(string: "https://api.openai.com/v1/responses")
        case .groq:
            return URL(string: "https://api.groq.com/openai/v1/responses")
        case .openrouter:
            return URL(string: "https://openrouter.ai/api/v1/responses")
        case .deepseek:
            return URL(string: "https://api.deepseek.com/responses")
        case .gemini:
            // 模型名进路径，必须转义 —— `/` 之类的字符会把路径拆断。
            let escaped = model.addingPercentEncoding(
                withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-._~"))) ?? model
            return URL(string:
                "https://generativelanguage.googleapis.com/v1beta/models/\(escaped):generateContent")
        case .cohere, .xai:
            return nil   // 只接了转写
        }
    }

    public static func headers(provider: CloudProvider, key: String) -> [String: String] {
        switch provider {
        case .openai, .groq, .cohere, .openrouter, .deepseek, .xai:
            return ["Authorization": "Bearer \(key)", "Content-Type": "application/json"]
        case .gemini:
            return ["x-goog-api-key": key, "Content-Type": "application/json"]
        }
    }

    public static func body(provider: CloudProvider, model: String,
                            instructions: String, input: String) -> Data? {
        let payload: [String: Any]
        switch provider {
        case .openai, .groq, .openrouter, .deepseek:
            var request: [String: Any] = [
                "model": model,
                "instructions": instructions,
                "input": input,
            ]
            if let effort = reasoningEffort(model: model) { request["reasoning"] = ["effort": effort] }
            payload = request
        case .gemini:
            payload = [
                "contents": [["parts": [["text": "\(instructions)\n\n\(input)"]]]],
                // helium 默认想到 high。温度不发：3.5 起已弃用，官方说以后可能直接 400。
                "generationConfig": ["thinkingConfig": ["thinkingLevel": "minimal"]],
            ]
        case .cohere, .xai:
            return nil
        }
        return try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
    }

    /// 加工是高频小活儿，用户正等着文字落下来，而这些型号默认都会先想一阵
    /// （gpt-6 系列默认 medium）。能关就关，关不掉的压到 low。
    static func reasoningEffort(model: String) -> String? {
        switch model {
        case "gpt-6-luna", "gpt-6.1-terra": return "none"
        case "deepseek-flash", "deepseek-v4-pro": return "none"   // 默认是 high
        case "deepseek/deepseek-v4.1-flash", "anthropic/claude-haiku-5.5",
             "qwen/qwen3.8-flash", "mistralai/mistral-small-2603": return "none"
        case "gpt-6.2-sol": return "low"   // 传 none 会被拒
        case _ where model.contains("gpt-oss"): return "low"   // 只收 low / medium / high
        default: return nil
        }
    }

    public static func parse(provider: CloudProvider, data: Data) throws -> String {
        let text: String
        switch provider {
        case .openai, .groq, .openrouter, .deepseek:
            text = try parseResponsesAPI(data)
            if text.isEmpty {
                let message = errorMessage(in: data)
                if !message.isEmpty { throw Failure.service(provider, message) }
            }
        case .gemini:
            text = try parseGemini(data)
        case .cohere, .xai:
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
    /// Cohere 是顶层的 `{"message":"…"}`）。
    /// 取不到就是空串 —— 调用方再决定要不要把整个响应体截一段出来。
    public static func errorMessage(in data: Data) -> String {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let message = (object["error"] as? [String: Any] ?? object)["message"] as? String else {
            return ""
        }
        return message.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - 解析

    /// Responses API：`output[]` 里挑出 message 项，再挑出 output_text 段拼起来。
    /// ⚠️ `type` 缺失时**当作** message / output_text —— 老响应体不带这个字段，
    /// 严格判等会把正常结果整个丢掉。
    private static func parseResponsesAPI(_ data: Data) throws -> String {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["output"] != nil || object["error"] is [String: Any] else {
            throw Failure.malformedResponse
        }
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
