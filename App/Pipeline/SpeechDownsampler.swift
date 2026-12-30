import AVFoundation
import InkfallCore

/// 把长录音降到 16 kHz 单声道，上传量是 48 kHz 的三分之一。
/// 识别模型听的本来就是 16 kHz。只给超过上传上限的录音用，短的照原样发。
enum SpeechDownsampler {

    static let rate: Double = 16_000

    /// 转不了就返回 nil，调用方拿原来的录音接着做。
    static func convert(_ audio: RecordedAudio) -> RecordedAudio? {
        guard let info = WAV.parse(audio.data), Double(info.sampleRate) > rate,
              let source = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(info.sampleRate),
                                         channels: AVAudioChannelCount(info.channels), interleaved: true),
              let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: rate,
                                         channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: source, to: target) else { return nil }
        converter.downmix = true

        let frameBytes = Int(info.channels) * 2
        let frames = info.dataRange.count / frameBytes
        guard let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(frames)),
              let output = AVAudioPCMBuffer(
                pcmFormat: target,
                frameCapacity: AVAudioFrameCount(Double(frames) * rate / Double(info.sampleRate)) + 4096),
              let bytes = input.int16ChannelData?[0] else { return nil }
        input.frameLength = AVAudioFrameCount(frames)
        audio.data.withUnsafeBytes { raw in
            UnsafeMutableRawPointer(bytes).copyMemory(
                from: raw.baseAddress! + info.dataRange.lowerBound, byteCount: frames * frameBytes)
        }

        // 整段一次喂进去，喂完就说没有了，转换器会把尾巴也吐出来。
        nonisolated(unsafe) var pending: AVAudioPCMBuffer? = input
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, state in
            guard let buffer = pending else {
                state.pointee = .endOfStream
                return nil
            }
            pending = nil
            state.pointee = .haveData
            return buffer
        }
        guard status != .error, output.frameLength > 0, let samples = output.int16ChannelData?[0] else {
            Log.write("long-audio: 降采样失败 \(error?.localizedDescription ?? "?")，用原来的录音")
            return nil
        }
        let pcm = Data(bytes: samples, count: Int(output.frameLength) * 2)
        return RecordedAudio(filename: audio.filename,
                             data: WAV.encode(pcm: pcm, sampleRate: UInt32(rate), channels: 1),
                             durationMs: audio.durationMs)
    }
}
