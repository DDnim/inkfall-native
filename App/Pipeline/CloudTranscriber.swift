import Foundation
import InkfallCore

/// 云端转写的执行层：真的把 multipart 发出去。
///
/// 「请求长什么样、响应怎么解」全在 InkfallCore 的 `TranscriptionAPI` 里（有单测），
/// 这里只剩下测不动的三件事：发出去、把失败分类（A15 的降级判据）、
/// 把耗时打进日志。
enum CloudTranscriber {

    struct Success: Sendable {
        var text: String
        /// 供应商报的语言（原始字符串）；只有 verbose_json 才有。
        var language: String?
        var elapsed: TimeInterval
    }

    struct Failure: Error, Sendable {
        var kind: CloudFailureKind
        var message: String
        /// 请求成功了，只是没有文字。长录音里可能有一段本来就没人说话。
        var isEmpty = false
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = TranscriptionAPI.requestTimeout
        // 25 MB 的上传在慢网络上不止 45 s；总超时给到 90 s，
        // 与 Tauri 版的 client 总超时同一量级。
        configuration.timeoutIntervalForResource = 90
        return URLSession(configuration: configuration)
    }()

    /// 转写一段录音。超过单次上传上限的先降到 16 kHz，再切段依次发、把文字接起来。
    static func run(route: TranscriptionAPI.Route,
                    audio: RecordedAudio,
                    language: String?,
                    vocabulary: [String],
                    languageInstruction: String) async -> Result<Success, Failure> {
        func send(_ audio: RecordedAudio) async -> Result<Success, Failure> {
            await self.send(route: route, audio: audio, language: language, vocabulary: vocabulary,
                            languageInstruction: languageInstruction)
        }
        guard LongAudio.needsSplitting(audio) else { return await send(audio) }

        let started = CFAbsoluteTimeGetCurrent()
        let pieces = LongAudio.pieces(SpeechDownsampler.convert(audio) ?? audio)
        Log.write("long-audio: \(audio.data.count) 字节 / \(audio.durationMs) ms，分 \(pieces.count) 段 "
                  + pieces.map { "\($0.durationMs)ms" }.joined(separator: " "))

        var texts: [String] = []
        var detected: String?
        for piece in pieces {
            // 没人说话的一段不发：Whisper 会对着静音编出字来。
            guard RecordingSubmissionPolicy.default.verdict(for: piece) != .silent else { continue }
            var outcome = await send(piece)
            // 段数多了，碰上一次断线的机会也多；重发一次，免得整段录音白说。
            if case .failure(let failure) = outcome, failure.kind.isFallbackEligible {
                Log.write("long-audio: \(failure.message)，重发这一段")
                outcome = await send(piece)
            }
            switch outcome {
            case .success(let success):
                detected = detected ?? success.language
                if !HallucinationFilter.isHallucination(success.text) { texts.append(success.text) }
            case .failure(let failure):
                guard failure.isEmpty else { return .failure(failure) }
            }
        }
        guard !texts.isEmpty else {
            let empty = TranscriptionAPI.Failure.emptyTranscript(route.errorLabel)
            return .failure(.init(kind: .other, message: short(empty), isEmpty: true))
        }
        return .success(.init(text: LongAudio.join(texts), language: detected,
                              elapsed: CFAbsoluteTimeGetCurrent() - started))
    }

    /// 发一次请求。
    private static func send(route: TranscriptionAPI.Route,
                    audio: RecordedAudio,
                    language: String?,
                    vocabulary: [String],
                    languageInstruction: String) async -> Result<Success, Failure> {
        let prepared: TranscriptionAPI.Prepared
        do {
            prepared = try TranscriptionAPI.prepare(route: route, audio: audio, language: language,
                                                    vocabulary: vocabulary,
                                                    languageInstruction: languageInstruction)
        } catch {
            return .failure(.init(kind: .other, message: short(error)))
        }

        var request = URLRequest(url: prepared.url)
        request.httpMethod = "POST"
        request.httpBody = prepared.body
        for (field, value) in prepared.headers {
            request.setValue(value, forHTTPHeaderField: field)
        }

        Log.write("cloud-transcribe: 送 \(route.label)/\(route.model) "
                  + "lang=\(language ?? "auto") bytes=\(prepared.body.count)")
        let started = CFAbsoluteTimeGetCurrent()
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            // 无网 / DNS / TLS / 超时 / 拒连 —— 云端不可达，可以降级（A15）。
            return .failure(.init(kind: CloudFailureKind.sendError, message: short(error)))
        }
        let elapsed = CFAbsoluteTimeGetCurrent() - started

        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        Log.write(String(format: "cloud-transcribe: %@ %d %.2fs bytes=%d",
                         route.label, status, elapsed, data.count))

        guard (200...299).contains(status) else {
            return .failure(.init(kind: .classify(status: status),
                                  message: CloudFailureKind.message(status: status, provider: route.provider,
                                                                    label: route.errorLabel, body: data)))
        }

        do {
            let parsed = try TranscriptionAPI.parse(route: route, data: data)
            return .success(.init(text: parsed.text, language: parsed.language, elapsed: elapsed))
        } catch let error as TranscriptionAPI.Failure {
            var failure = Failure(kind: .other, message: short(error))
            if case .emptyTranscript = error { failure.isEmpty = true }
            return .failure(failure)
        } catch {
            return .failure(.init(kind: .other, message: short(error)))
        }
    }

    private static func short(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? "\(error)"
    }
}
