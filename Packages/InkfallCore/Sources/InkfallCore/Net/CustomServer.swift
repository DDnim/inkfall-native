import Foundation

/// 用户自己填的服务器地址（Ollama、LM Studio，或别的 OpenAI 兼容服务）。
///
/// 大家贴进来的写法很多：带不带 `/v1`、带不带结尾的斜杠、整条 `/chat/completions`，
/// 这里都整理成真正要请求的那一条。
public struct CustomServer: Equatable, Sendable {

    public enum Problem: Error, Equatable, Sendable {
        case empty
        case malformed
        /// 不在本机也不在局域网上，却写了 http：文字和 key 会明着走在网上。
        case needsHTTPS
    }

    private enum Place { case thisMac, localNetwork, elsewhere }

    /// 整条 `…/chat/completions`。
    public let url: URL
    /// 给人看的机器名，IPv6 不带方括号。
    public let host: String
    private let place: Place

    public init(_ raw: String) throws(Problem) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw .empty }
        let hasScheme = text.contains("://")
        guard var parts = URLComponents(string: hasScheme ? text : "http://" + text),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              parts.user == nil, parts.password == nil,
              let rawHost = parts.host?.lowercased(), !rawHost.isEmpty,
              !rawHost.contains(where: { $0.isWhitespace || $0 == "%" }) else { throw .malformed }

        let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        place = Self.place(of: host)
        parts.scheme = hasScheme ? scheme : (place == .elsewhere ? "https" : "http")
        guard parts.scheme == "https" || place != .elsewhere else { throw .needsHTTPS }

        // 0.0.0.0 是「在所有网卡上听」，不是能去连的地址。
        parts.host = host == "0.0.0.0" ? "127.0.0.1" : rawHost
        parts.percentEncodedPath = Self.path(parts.percentEncodedPath)
        parts.query = nil
        parts.fragment = nil
        guard let url = parts.url else { throw .malformed }
        self.url = url
        self.host = host
    }

    /// 只有服务在这台 Mac 上、型号也在这里跑，才能说文字不离开。
    /// Ollama 的云端型号（`gemma4:cloud`）也是连本机，再由它转出去。
    public func staysOnThisMac(model: String) -> Bool {
        place == .thisMac && !Self.isOllamaCloud(model)
    }

    /// 连的是本机，型号却在 Ollama 的云端。
    public func goesToOllamaCloud(model: String) -> Bool {
        place == .thisMac && Self.isOllamaCloud(model)
    }

    public var isThisMac: Bool { place == .thisMac }

    private static func isOllamaCloud(_ model: String) -> Bool {
        let name = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return name.hasSuffix(":cloud") || name.hasSuffix("-cloud")
    }

    private static func path(_ raw: String) -> String {
        var parts = raw.split(separator: "/").map(String.init)
        if parts.suffix(2) == ["chat", "completions"] { return "/" + parts.joined(separator: "/") }
        if let last = parts.last, ["models", "responses", "completions"].contains(last) { parts.removeLast() }
        // `v1`、`v4`、`v1beta`：已经带着版本，别再加一个。
        let versioned = parts.contains { $0.range(of: #"^v\d"#, options: .regularExpression) != nil }
        return "/" + (parts + (versioned ? [] : ["v1"]) + ["chat", "completions"]).joined(separator: "/")
    }

    /// 与系统放行 http 的范围对齐（Info.plist 的 `NSAllowsLocalNetworking`：IP、`.local`、不带点的名字），
    /// 再把公网 IP 挡在外面。
    private static func place(of host: String) -> Place {
        if host == "localhost" || host.hasSuffix(".localhost") { return .thisMac }
        // `inet_aton` 连 `134744072`、`0x08080808` 这种写法也认，和真正去连时一样。
        var v4 = in_addr()
        if inet_aton(host, &v4) != 0 {
            let ip = UInt32(bigEndian: v4.s_addr)
            switch (ip >> 24, (ip >> 16) & 0xFF) {
            case (127, _): return .thisMac
            case (10, _), (172, 16...31), (192, 168), (169, 254): return .localNetwork
            default: return ip == 0 ? .thisMac : .elsewhere
            }
        }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, host, &v6) == 1 {
            let bytes = withUnsafeBytes(of: v6) { Array($0) }
            if bytes == Array(repeating: 0, count: 15) + [1] { return .thisMac }
            let isLocal = bytes[0] & 0xFE == 0xFC || (bytes[0] == 0xFE && bytes[1] & 0xC0 == 0x80)
            return isLocal ? .localNetwork : .elsewhere
        }
        return host.hasSuffix(".local") || !host.contains(".") ? .localNetwork : .elsewhere
    }
}

/// 整理还差什么才能用。有值时用基础整理顶着。
public enum ProcessingGap: Equatable, Sendable {
    case missingKey(CloudProvider)
    case noAddress, badAddress, needsHTTPS, noModel

    /// 侧栏上那半句。
    public var label: String {
        switch self {
        case .missingKey(let provider): return L("\(provider.label) 还没有 key")
        case .noAddress: return L("还没填地址")
        case .badAddress: return L("地址看不懂")
        case .needsHTTPS: return L("地址要用 https")
        case .noModel: return L("还没填型号")
        }
    }
}

public extension AppSettings {
    /// - Parameter missingKeys: 问过钥匙串、确实没有 key 的供应商。
    func processingGap(missingKeys: Set<CloudProvider>) -> ProcessingGap? {
        let provider = postProcessingProvider
        if provider == .custom {
            do { _ = try CustomServer(customAddress) } catch {
                switch error {
                case .empty: return .noAddress
                case .malformed: return .badAddress
                case .needsHTTPS: return .needsHTTPS
                }
            }
            if postProcessingModel(for: postProcessingPreset).isEmpty { return .noModel }
        }
        return provider.needsKey && missingKeys.contains(provider) ? .missingKey(provider) : nil
    }
}
