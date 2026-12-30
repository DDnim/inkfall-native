import Foundation

/// 超过单次上传上限的录音：切成几段依次转写，再把文字接回去。
///
/// 没超过上限的录音原样返回，走的还是一次请求。
public enum LongAudio {

    /// 单次上传的上限。各家写的都是 25 MB，取最严的十进制那个。
    public static let uploadLimit = TranscriptionAPI.decimalMaxAudioBytes
    /// 在理想切点前后各找这么远，挑最安静的地方下刀。
    static let searchSeconds: Double = 15
    /// 「安静」要持续这么久才算停顿，免得切在字与字之间的一瞬间。
    static let quietSeconds: Double = 0.3

    public static func needsSplitting(_ audio: RecordedAudio, limit: Int = uploadLimit) -> Bool {
        audio.data.count > limit
    }

    /// 切成每段都不超过上限的几段，首尾相接，一个采样都不丢。
    /// 解析不出来的格式原样返回，由 `TranscriptionAPI.prepare` 报「太大」。
    public static func pieces(_ audio: RecordedAudio, limit: Int = uploadLimit) -> [RecordedAudio] {
        guard needsSplitting(audio, limit: limit), let info = WAV.parse(audio.data) else { return [audio] }
        let rate = Double(info.sampleRate)
        let frameBytes = Int(info.channels) * 2
        let pcm = audio.data.subdata(in: (audio.data.startIndex + info.dataRange.lowerBound)
                                        ..< (audio.data.startIndex + info.dataRange.upperBound))
        let frames = pcm.count / frameBytes

        let longest = (limit - 44) / frameBytes
        // 切点会前后挪，先把挪动的余量让出来；上限小得离谱时别让余量吃光整段。
        let search = min(Int(searchSeconds * rate), longest / 4)
        let ideal = longest - 2 * search
        guard ideal > 0 else { return [audio] }

        // 平均分，不留一两秒的尾巴：太短的一段容易转成空的。
        let count = (frames + ideal - 1) / ideal
        var cuts = [0]
        for index in 1..<count {
            let target = frames * index / count
            cuts.append(quietestFrame(pcm: pcm, channels: Int(info.channels), rate: rate,
                                      in: (target - search)..<(target + search)))
        }
        cuts.append(frames)

        let base = (audio.filename as NSString).deletingPathExtension
        return zip(cuts, cuts.dropFirst()).enumerated().map { index, range in
            let slice = pcm.subdata(in: (range.0 * frameBytes)..<(range.1 * frameBytes))
            return RecordedAudio(filename: "\(base)-\(index + 1).wav",
                                 data: WAV.encode(pcm: slice, sampleRate: info.sampleRate, channels: info.channels),
                                 durationMs: UInt64(Double(range.1 - range.0) / rate * 1000))
        }
    }

    /// 范围里最安静的那段停顿的正中间。
    private static func quietestFrame(pcm: Data, channels: Int, rate: Double, in range: Range<Int>) -> Int {
        let window = max(1, Int(AudioLevel.defaultWindowSeconds * rate))
        let count = range.count / window
        let run = max(1, Int((quietSeconds / AudioLevel.defaultWindowSeconds).rounded()))
        guard count > run else { return range.lowerBound + range.count / 2 }

        var energy = [Double](repeating: 0, count: count)
        pcm.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            for index in 0..<count {
                let start = (range.lowerBound + index * window) * channels * 2
                var sum = 0.0
                for offset in stride(from: start, to: start + window * channels * 2, by: 2) {
                    let value = Double(Int16(bitPattern: UInt16(raw[offset]) | (UInt16(raw[offset + 1]) << 8)))
                    sum += value * value
                }
                energy[index] = sum
            }
        }

        var sum = energy[0..<run].reduce(0, +)
        var (best, bestSum) = (0, sum)
        for start in 1...(count - run) {
            sum += energy[start + run - 1] - energy[start - 1]
            if sum < bestSum { (best, bestSum) = (start, sum) }
        }
        return range.lowerBound + best * window + run * window / 2
    }

    /// 把各段的文字接起来。中文、日文直接相连，其余的中间补一个空格。
    public static func join(_ texts: [String]) -> String {
        texts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .reduce(into: "") { joined, text in
                if let left = joined.unicodeScalars.last, let right = text.unicodeScalars.first,
                   !isCJK(left), !isCJK(right) {
                    joined += " "
                }
                joined += text
            }
    }

    /// 汉字、假名和全角标点。
    private static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3000...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF,
             0xFF00...0xFFEF, 0x20000...0x3FFFF: return true
        // 中文引号、省略号、破折号
        case 0x2018...0x201D, 0x2026, 0x2014: return true
        default: return false
        }
    }
}
