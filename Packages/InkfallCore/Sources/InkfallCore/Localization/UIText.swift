import Foundation

/// 界面上的字。代码里写中文，英文和日文在 `UIStrings.table`；
/// 漏翻、占位符对不上、忘了套 `L` 都由 `LocalizationTests` 拦下。
///
/// 只管给人看的字：日志、自测输出、给模型的提示词不走这里。
///
/// - Parameter context: 同一个中文词在两处要译成不同的话时才用；表里的键是 `词|context`。
public func L(_ text: UIString, context: String? = nil) -> String {
    UIText.string(text, context: context, in: UIText.language)
}

public enum UILanguage: String, Sendable, CaseIterable {
    case zh, en, ja

    /// 用它自己的语言写的名字：看不懂现在的界面，也认得出自己那一行。
    public var name: String {
        switch self {
        case .zh: return "简体中文"
        case .en: return "English"
        case .ja: return "日本語"
        }
    }

    /// 「跟随系统」按系统的语言顺序，取第一个我们有的；一个都没有就用英文。
    public static func resolve(_ setting: AppLanguage, preferred: [String]) -> UILanguage {
        switch setting {
        case .zh: return .zh
        case .en: return .en
        case .ja: return .ja
        case .system:
            for tag in preferred {
                let code = tag.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init)
                if let code, let language = UILanguage(rawValue: code) { return language }
            }
            return .en
        }
    }
}

public enum UIText {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var current: UILanguage = .zh

    /// 现在的界面语言。后台线程也会来问（云端失败的说明），所以上锁。
    public static var language: UILanguage {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }

    static func string(_ text: UIString, context: String? = nil, in language: UILanguage) -> String {
        let key = context.map { "\(text.key)|\($0)" } ?? text.key
        return fill(UIStrings.template(key, in: language) ?? text.key, text.args)
    }

    /// `{}` 依次取参数；语序变了就写 `{1}` `{2}`。
    static func fill(_ template: String, _ args: [String]) -> String {
        guard !args.isEmpty else { return template }
        var out = "", next = 0
        var rest = Substring(template)
        while let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") {
            let name = rest[rest.index(after: open)..<close]
            let index: Int?
            if name.isEmpty { index = next; next += 1 } else { index = Int(name).map { $0 - 1 } }
            out += rest[..<open]
            // 参数原样放进去，里面有花括号也不再解释。
            if let index, args.indices.contains(index) { out += args[index] } else { out += rest[open...close] }
            rest = rest[rest.index(after: close)...]
        }
        return out + rest
    }
}

/// `L("\(name) 已退出")` 的参数：键是 `{} 已退出`，插值另外存着。
public struct UIString: ExpressibleByStringInterpolation, Sendable {
    let key: String
    let args: [String]

    public init(stringLiteral value: String) { key = value; args = [] }
    public init(stringInterpolation parts: StringInterpolation) { key = parts.key; args = parts.args }

    public struct StringInterpolation: StringInterpolationProtocol {
        var key = ""
        var args: [String] = []
        public init(literalCapacity: Int, interpolationCount: Int) {}
        public mutating func appendLiteral(_ literal: String) { key += literal }
        public mutating func appendInterpolation<T>(_ value: T) { key += "{}"; args.append("\(value)") }
    }
}
