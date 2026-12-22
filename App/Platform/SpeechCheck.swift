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

    /// ⚠️ 阻塞，在后台队列上调。分析不了时返回 true：不能因为分类器出错丢掉真话，
    /// 后面还有 `HallucinationFilter`。
    static func hasSpeech(in audio: Data) -> Bool {
        do {
            return try best(in: audio) >= confidence
        } catch {
            Log.write("face: 说话检查失败，放行 \(error)")
            return true
        }
    }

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

    private final class Observer: NSObject, SNResultsObserving {
        var best = 0.0
        var error: Error?

        func request(_ request: SNRequest, didProduce result: SNResult) {
            guard let r = result as? SNClassificationResult,
                  let speech = r.classification(forIdentifier: "speech") else { return }
            best = max(best, speech.confidence)
        }

        func request(_ request: SNRequest, didFailWithError error: Error) { self.error = error }
    }
}
