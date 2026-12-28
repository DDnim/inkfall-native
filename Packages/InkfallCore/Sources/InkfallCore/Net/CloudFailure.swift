import Foundation

/// 一次云端调用失败的粗分类 —— 粗到足以驱动降级决策，细到不会让
/// 鉴权/配额问题被一次静默的本地重试掩盖掉。
public enum CloudFailureKind: Sendable, Equatable {
    /// 传输层失败：无网络、DNS/TLS 错、拒连、超时。云端不可达。
    case network
    /// 服务端 5xx —— 能连上，但是坏的。
    case serverError
    /// 401/403：账号或凭据本身有问题。
    case auth
    /// 402：会员额度用尽。
    case quota
    /// 其他非成功状态（如 400），或解不出来的响应。
    case other

    /// 只有网络中断和服务端故障才降级：云端做不了这活儿，本地模型顶上。
    /// 鉴权 / 配额 / 其他**刻意不合格** —— 静默的本地重试会掩盖一个
    /// 用户必须处理的问题。
    public var isFallbackEligible: Bool {
        self == .network || self == .serverError
    }

    public static func classify(status: Int) -> CloudFailureKind {
        switch status {
        case 500...599: return .serverError
        case 401, 403: return .auth
        case 402: return .quota
        default: return .other
        }
    }

    /// 任何传输层的发送/读取错误都意味着云端不可达，具体原因（超时、连接、
    /// DNS…）不影响降级决策。
    public static let sendError: CloudFailureKind = .network

    /// 非 2xx 时对用户说的话。鉴权、额度要说成人话；别的先要服务端那句给人看的，
    /// 再退到错误码，最后才截一段响应体 —— 一坨多行 JSON 弹出来等于没说。
    ///
    /// - Parameter label: 「返回 400」那句里的名字，转写带型号（`Groq whisper-large-v3`）。
    public static func message(status: Int, provider: CloudProvider, label: String, body: Data) -> String {
        let human = TextGenerationAPI.errorMessage(in: body)
        let code = TextGenerationAPI.errorCode(in: body)
        let rejected = L("\(provider.label) 拒绝了这把 key（\(status)）—— 检查一下是不是过期或写错了")
        switch classify(status: status) {
        // OpenRouter 的 403 是地区、内容审查、花费上限这些，换 key 没用，照它的原话说。
        case .auth where provider == .openrouter && status == 403 && !human.isEmpty:
            return L("\(provider.label) 没有放行（403）：\(human)")
        case .auth where provider == .custom: return L("自定义地址要一把有效的 key（\(status)）")
        case .auth where provider == .qwen: return L("Qwen 拒绝了这把 key（\(status)）—— 检查 key 和地区，两地的 key 不通用")
        case .auth: return rejected
        // xAI 对写错的 key 回 400，不是 401。
        case .other where provider == .xai && status == 400 && code.contains("API key"): return rejected
        case .quota: return L("\(provider.label) 的额度用完了（\(status)）")
        case .serverError: return L("\(provider.label) 服务端故障（\(status)）")
        case .network, .other:
            let detail = !human.isEmpty ? human : (!code.isEmpty ? code : excerpt(body))
            return detail.isEmpty ? L("\(label) 返回 \(status)") : L("\(label) 返回 \(status)：\(detail)")
        }
    }

    private static func excerpt(_ body: Data) -> String {
        let text = String(decoding: body, as: UTF8.self)
            .split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.count <= 120 ? text : String(text.prefix(120)) + "…"
    }
}

public enum FallbackPolicy {
    /// 转写失败要不要降级到本地模型。
    /// 除了失败类型合格，还要求用户没关掉自动降级、且本地模型确实可用。
    public static func shouldFallbackTranscription(
        autoLocalFallbackEnabled: Bool,
        kind: CloudFailureKind,
        localModelReady: Bool
    ) -> Bool {
        autoLocalFallbackEnabled && kind.isFallbackEligible && localModelReady
    }

    /// 加工失败要不要降级到本地 basic 润色。
    /// basic 是纯规则、全本地，所以**不需要**任何已下载的模型。
    public static func shouldFallbackPostProcessing(
        autoLocalFallbackEnabled: Bool,
        kind: CloudFailureKind
    ) -> Bool {
        autoLocalFallbackEnabled && kind.isFallbackEligible
    }
}
