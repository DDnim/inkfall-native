import AVFoundation
import CoreMedia
import Foundation
import InkfallCore
import SoundAnalysis

/// 这段录音里有没有人在说话（系统自带的声音分类，全在本机）。
///
/// 按住说话时，用户按着键就是在说话，`RecordingSubmissionPolicy` 的响度判据够用。
/// 「面向说话」不一样：人只是坐在 Mac 前面，麦克风里是键盘声、空调声，
/// 响度够得着门槛，Whisper 就会编一句出来 —— 而这一段会被**自动发送**。
enum SpeechCheck {
    static let confidence = 0.6

    /// 整段里「speech」最高的置信度。
    ///
    /// ⚠️ 前后各补一秒静音：分析窗口是一秒，比它还短的录音（只说一个「好」）
    /// 一个窗口都凑不出来，置信度是 0。补了之后短回复 0.88 以上，
    /// 噪声和键盘声 0.01（2026-12-22 用系统合成语音测的）。
    static func best(in audio: Data) throws -> Double {
        var padded = audio
        if let info = WAV.parse(audio) {
            let second = Data(count: Int(info.sampleRate) * Int(info.channels) * 2)
            padded = WAV.encode(pcm: second + audio[info.dataRange] + second,
                                sampleRate: info.sampleRate, channels: info.channels)
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("inkfall-speech-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        try padded.write(to: url)
        let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
        request.windowDuration = CMTime(seconds: 1, preferredTimescale: 1000)
        request.overlapFactor = 0.5
        let analyzer = try SNAudioFileAnalyzer(url: url)
        let observer = Observer()
        try analyzer.add(request, withObserver: observer)
        analyzer.analyze()
        if let error = observer.error { throw error }
        return observer.best
    }

    fileprivate final class Observer: NSObject, SNResultsObserving {
        var best = 0.0
        var error: Error?
        var onResult: ((Double) -> Void)?
        var onFailure: ((Error) -> Void)?

        func request(_ request: SNRequest, didProduce result: SNResult) {
            guard let r = result as? SNClassificationResult,
                  let speech = r.classification(forIdentifier: "speech") else { return }
            best = max(best, speech.confidence)
            onResult?(speech.confidence)
        }

        func request(_ request: SNRequest, didFailWithError error: Error) {
            self.error = error
            onFailure?(error)
        }
    }
}

/// 边听边判：麦克风开着，有没有人开口。用的是与 `SpeechCheck` 同一个分类器、同一条线。
///
/// 分类器出错时当作「听到了」：宁可退回一转过来就录，也不能让用户对着 Mac 说了半天没反应。
final class SpeechListener: @unchecked Sendable {
    /// 开口之后多久才认得出来不一定（窗口一秒、每 0.25 秒看一次），所以录音要往回带这么长。
    static let lookBackMs = 3000

    private let queue = DispatchQueue(label: "inkfall.speech-listener", qos: .userInitiated)
    private let lock = NSLock()
    private var found = false
    private let observer = SpeechCheck.Observer()
    private var analyzer: SNAudioStreamAnalyzer?
    private let format: AVAudioFormat?
    private let channels: Int
    private var position: AVAudioFramePosition = 0

    var heard: Bool { lock.withLock { found } }

    init(sampleRate: Double, channels: Int) {
        self.channels = max(channels, 1)
        format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)
        observer.onResult = { [weak self] in if $0 >= SpeechCheck.confidence { self?.mark() } }
        observer.onFailure = { [weak self] in self?.fail("\($0)") }
        guard let format else {
            fail("采样率 \(sampleRate)")
            return
        }
        do {
            let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
            request.windowDuration = CMTime(seconds: 1, preferredTimescale: 1000)
            request.overlapFactor = 0.75
            let analyzer = SNAudioStreamAnalyzer(format: format)
            try analyzer.add(request, withObserver: observer)
            self.analyzer = analyzer
        } catch {
            fail("\(error)")
        }
    }

    /// 任意线程；真正的分析排在自己的队列上。
    func feed(_ samples: [Float]) {
        guard !heard else { return }
        queue.async { [self] in
            let frames = samples.count / channels
            guard let analyzer, let format, frames > 0, !heard,
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
                  let out = buffer.floatChannelData?[0] else { return }
            for i in 0..<frames {
                var sum: Float = 0
                for c in 0..<channels { sum += samples[i * channels + c] }
                out[i] = sum / Float(channels)
            }
            buffer.frameLength = AVAudioFrameCount(frames)
            analyzer.analyze(buffer, atAudioFramePosition: position)
            position += AVAudioFramePosition(frames)
        }
    }

    /// 等已经喂进去的都分析完（自测用）。
    func drain() { queue.sync {} }

    private func mark() { lock.withLock { found = true } }

    private func fail(_ why: String) {
        Log.write("face: 说话检测失败，直接起录 \(why)")
        mark()
    }
}
