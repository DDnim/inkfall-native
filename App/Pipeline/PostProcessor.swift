import Foundation
import InkfallCore

/// 一次加工的执行层：真的发请求。
///
/// 「请求长什么样、响应怎么解、这一段该不该加工」全在 InkfallCore 里（有单测），
/// 这里只剩下三件测不动的事：发出去、把失败分类、把耗时和账单打进日志。
enum PostProcessor {

    /// 单请求 45 s（spec/01 常数表）。client 总超时 60 s。
    static let requestTimeout: TimeInterval = 45
    static let resourceTimeout: TimeInterval = 60

    struct Success: Sendable {
        var text: String
        var elapsed: TimeInterval
        var costUSD: Double?
    }

    struct Failure: Error, Sendable {
        var kind: CloudFailureKind
        var message: String
    }

    enum Route: Sendable {
        case cloud(provider: CloudProvider, model: String, key: String, url: URL)
    }

    struct Request: Sendable {
        var instructions: String
        var input: String
        var route: Route
    }

    /// 跑一次加工。
    static func run(_ request: Request) async -> Result<Success, Failure> {
        switch request.route {
        case .cloud(let provider, let model, let key, let url):
            return await runCloud(provider: provider, model: model, key: key, url: url,
                                  instructions: request.instructions, input: request.input)
        }
    }

    // MARK: - 云端

    private static let session = makeSession()
    /// 自定义地址用的两个，都不跟着跳转：跳去别处，文字就离开了用户填的那台机器。
    /// 本机的那个连系统代理也不走，「文字留在这台 Mac 上」才是真的。
    private static let customSession = makeSession(delegate: NoRedirects())
    private static let thisMacSession = makeSession(delegate: NoRedirects(), usesProxy: false)

    private static func makeSession(delegate: URLSessionDelegate? = nil, usesProxy: Bool = true) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.timeoutIntervalForResource = resourceTimeout
        if !usesProxy { configuration.connectionProxyDictionary = [:] }
        return URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static func session(for provider: CloudProvider, url: URL) -> URLSession {
        guard provider == .custom else { return session }
        return (try? CustomServer(url.absoluteString))?.isThisMac == true ? thisMacSession : customSession
    }

    private static func runCloud(provider: CloudProvider, model: String, key: String, url: URL,
                                 instructions: String, input: String,
                                 thinkingOff: Bool = true) async -> Result<Success, Failure> {
        guard let body = TextGenerationAPI.body(provider: provider, model: model, instructions: instructions,
                                                input: input, thinkingOff: thinkingOff) else {
            return .failure(.init(kind: .other, message: L("请求构造失败")))
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        for (field, value) in TextGenerationAPI.headers(provider: provider, key: key) {
            request.setValue(value, forHTTPHeaderField: field)
        }

        let started = CFAbsoluteTimeGetCurrent()
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session(for: provider, url: url).data(for: request)
        } catch {
            // 无网 / DNS / TLS / 超时 / 拒连 —— 云端不可达，可以降级（A15）。
            return .failure(.init(kind: CloudFailureKind.sendError, message: short(error)))
        }

        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if thinkingOff, TextGenerationAPI.retriesWithoutThinkingParameter(provider: provider, status: status) {
            Log.write("process: \(provider.rawValue) 回 \(status)，去掉思考参数再试一次")
            return await runCloud(provider: provider, model: model, key: key, url: url,
                                  instructions: instructions, input: input, thinkingOff: false)
        }
        guard (200...299).contains(status) else {
            return .failure(.init(kind: .classify(status: status),
                                  message: CloudFailureKind.message(status: status, provider: provider,
                                                                    label: provider.label, body: data)))
        }

        do {
            let text = try TextGenerationAPI.parse(provider: provider, data: data)
            return .success(.init(text: text,
                                  elapsed: CFAbsoluteTimeGetCurrent() - started,
                                  costUSD: nil))
        } catch {
            return .failure(.init(kind: .other, message: short(error)))
        }
    }

    private static func short(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? "\(error)"
    }
}
