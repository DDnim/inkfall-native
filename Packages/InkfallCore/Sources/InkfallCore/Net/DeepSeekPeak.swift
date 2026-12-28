import Foundation

/// DeepSeek 的高峰时段：工作日 UTC 1–4 点、6–10 点，价格翻倍。2026-12-28 核过价格页。
public enum DeepSeekPeak {

    private static let utcHours = [(1, 4), (6, 10)]

    /// 能换成本地时间就说本地的；换算后跨了天（美洲），「工作日」对不上，就照说北京时间。
    public static func note(utcOffset: Int = TimeZone.current.secondsFromGMT()) -> String {
        func clock(_ hour: Int) -> String {
            let minutes = hour * 60 + utcOffset / 60
            return String(format: "%d:%02d", minutes / 60, minutes % 60)
        }
        let sameDay = utcHours.allSatisfy { $0.0 * 3600 + utcOffset >= 0 && $0.1 * 3600 + utcOffset <= 24 * 3600 }
        guard sameDay else { return L("北京时间工作日 9:00–12:00、14:00–18:00 价格翻倍，中国节假日除外。") }
        let ranges = utcHours.map { "\(clock($0.0))–\(clock($0.1))" }
        return L("工作日 \(ranges[0])、\(ranges[1])（本地时间）价格翻倍，中国节假日除外。")
    }
}
