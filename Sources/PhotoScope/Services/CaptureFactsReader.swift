import Foundation
import ImageIO

/// 硬门槛与连拍分组共用的少量拍摄事实。
///
/// 只用 ImageIO 就能读到的标准 EXIF 字段，不依赖 exiftool、不引入模型。
/// 快门 / 焦距 / ISO 是**物理约束**（安全快门、噪声预期），作为可解释证据参与判定，
/// 而不是靠统计模型猜「这张糊不糊」。
struct CaptureFacts: Equatable {
    var captureDate: Date?
    var subsecond: String?
    var model: String?
    var shutter: Double?          // 曝光时间，秒
    var iso: Double?
    var focalLength: Double?      // 实际焦距 mm
    var directory: String = ""

    /// EXIF 无拍摄时间时用文件修改时间兜底（连拍分组才不至于整批失效）。
    var fallbackDate: Date?
    var sequence: Int?            // 文件名末尾的数字序号

    var timeKey: Date? { captureDate ?? fallbackDate }

    /// 安全快门 1 / 焦距（秒）。等效焦距差异由相机自行处理，这里只用原始焦距做保守提示。
    var safeShutter: Double? {
        guard let focal = focalLength, focal > 0 else { return nil }
        return 1.0 / focal
    }

    /// 慢门手抖风险：曝光时间超过安全快门越多，风险越高（0…1）。
    var shakeRisk: Double {
        guard let shutter, shutter > 0, let safe = safeShutter else { return 0 }
        let ratio = shutter / safe
        guard ratio > 1 else { return 0 }
        return min(1, (ratio - 1) / 4)
    }

    /// 高 ISO 噪声风险（0…1），ISO 3200 起线性上升。
    var noiseRisk: Double {
        guard let iso, iso > 0 else { return 0 }
        return min(1, max(0, (iso - 3200) / 12800))
    }

    /// 物理风险合计，只用来降低锐度判定的门槛，不单独判废。
    var risk: Double { min(1, shakeRisk * 0.6 + noiseRisk * 0.4) }

    var riskReasons: [String] {
        var result: [String] = []
        if let shutter, let focal = focalLength, shakeRisk > 0.15 {
            let text = shutter < 1 ? "1/\(Int((1 / shutter).rounded()))s" : String(format: "%.1fs", shutter)
            result.append("\(text) @ \(Int(focal.rounded()))mm 手抖风险")
        }
        if let iso, noiseRisk > 0.15 {
            result.append("ISO\(Int(iso.rounded())) 高噪风险")
        }
        return result
    }
}

enum CaptureFactsReader {

    /// 解析 ImageIO 属性字典（纯函数，自检可直接构造字典）。
    static func parse(_ props: [String: Any], item: MediaItem) -> CaptureFacts {
        let exif = props[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
        let tiff = props[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
        var facts = CaptureFacts()
        facts.captureDate = date(firstString(exif[kCGImagePropertyExifDateTimeOriginal as String],
                                             exif["DateTimeDigitized"], tiff["DateTime"]))
        facts.subsecond = firstString(exif["SubSecTimeOriginal"], exif["SubSecTime"])
        facts.model = firstString(tiff[kCGImagePropertyTIFFModel as String], exif["Model"])
        facts.shutter = positive(ImageDecoder.numberValue(exif[kCGImagePropertyExifExposureTime as String]))
        facts.iso = positive(isoValue(exif[kCGImagePropertyExifISOSpeedRatings as String]))
        facts.focalLength = positive(ImageDecoder.numberValue(exif[kCGImagePropertyExifFocalLength as String]))
        facts.directory = item.url.deletingLastPathComponent().standardizedFileURL.path
        facts.fallbackDate = item.modifiedAt
        facts.sequence = trailingNumber(in: item.name)
        return facts
    }

    static func read(_ item: MediaItem) -> CaptureFacts {
        parse(ImageDecoder.imageProperties(for: item.url) ?? [:], item: item)
    }

    // MARK: - 纯函数工具

    /// 文件名末尾连续数字（DSC08474-1.jpeg → 1；DSC08474.jpg → 8474）。
    static func trailingNumber(in name: String) -> Int? {
        let stem = (name as NSString).deletingPathExtension
        var digits = ""
        for ch in stem.reversed() {
            guard ch.isNumber else { break }
            digits.insert(ch, at: digits.startIndex)
        }
        guard digits.count >= 1, let value = Int(digits) else { return nil }
        return value
    }

    static func isoValue(_ value: Any?) -> Double? {
        if let array = value as? [Any], let first = array.first {
            return ImageDecoder.numberValue(first)
        }
        return ImageDecoder.numberValue(value)
    }

    static func positive(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value > 0 else { return nil }
        return value
    }

    static func firstString(_ values: Any?...) -> String? {
        for value in values {
            if let string = value as? String,
               !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return string }
        }
        return nil
    }

    /// EXIF 日期为 "yyyy:MM:dd HH:mm:ss"；无时区信息时按本机时区解释。
    static func date(_ raw: String?) -> Date? {
        guard let string = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !string.isEmpty else { return nil }
        for format in ["yyyy:MM:dd HH:mm:ss", "yyyy-MM-dd HH:mm:ss", "yyyy:MM:dd"] {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = format
            formatter.timeZone = TimeZone.current
            if let date = formatter.date(from: string) { return date }
        }
        return nil
    }

    /// 连拍分组用的时间戳：亚秒字符串补到 EXIF 秒级时间上。
    static func preciseDate(_ facts: CaptureFacts) -> Date? {
        guard let base = facts.timeKey else { return nil }
        guard let sub = facts.subsecond?.trimmingCharacters(in: .whitespacesAndNewlines),
              !sub.isEmpty, let fraction = Double("0." + sub.filter(\.isNumber)),
              fraction > 0, fraction < 1 else { return base }
        return base.addingTimeInterval(fraction)
    }
}
