import Foundation
import ImageIO

/// 拍照对焦点（AF 框）读取。
///
/// 对焦点不在标准 EXIF 里，而在各厂商私有的 MakerNote 中，坐标系也各不相同。
/// 本程序不自己解 MakerNote，而是复用已有的可选外部工具 exiftool（GPS 写入已依赖它），
/// 只请求与对焦相关的标签，再把各品牌坐标统一换算成「原始图像的归一化矩形」：
///
/// | 品牌 | 标签 | 坐标系 |
/// | --- | --- | --- |
/// | Sony | FocusLocation + FocusFrameSize | `[画幅W, 画幅H, 中心X, 中心Y]`，像素，左上原点；框宽高同坐标系 |
/// | Canon | AFInfo / AFInfo2 | `AFImageWidth/Height` 为画面尺寸，`AFAreaX/YPositions` 以画面中心为原点（EOS 的 Y 向上） |
/// | Nikon | AFInfo2 | `AFAreaX/YPosition` 在 `AFImageWidth/Height` 坐标系，左上原点 |
/// | 通用 | EXIF SubjectArea (0x9214) | 主体区域 `[x, y, w, h]`，像素，左上原点 |
///
/// 没有 exiftool 时降级到 ImageIO 的 SubjectArea；两者都读不到即返回 nil，
/// 由调用方提示「没有对焦点」。
enum FocusPointReader {

    /// 只请求必要标签，避免把 Sony HiddenInfo 之类的大块二进制读进 JSON。
    static let tagArguments: [String] = [
        "-json", "-n", "-G1", "-a",
        "-Make", "-Model", "-Orientation",
        "-ImageWidth", "-ImageHeight", "-ExifImageWidth", "-ExifImageHeight",
        "-SubjectArea",
        "-FocusLocation", "-FocusLocation2", "-FocusFrameSize", "-FlexibleSpotPosition",
        "-FocalPlaneAFPointArea", "-FocalPlaneAFPointsUsed",
        "-AFImageWidth", "-AFImageHeight",
        "-AFAreaWidth", "-AFAreaHeight", "-AFAreaWidths", "-AFAreaHeights",
        "-AFAreaXPositions", "-AFAreaYPositions", "-AFAreaXPosition", "-AFAreaYPosition",
        "-AFPointsInFocus", "-AFPointsSelected", "-PrimaryAFPoint",
        "-CanonImageWidth", "-CanonImageHeight",
        "-FocusMode", "-AFAreaMode", "-AFAreaModeSetting"
    ]

    static func arguments(for url: URL) -> [String] {
        tagArguments + [url.path]
    }

    /// 同步读取，调用方应放在后台线程。结果按路径缓存（同一张照片反复切换时不再启动进程）。
    private static var cache: [String: FocusInfo?] = [:]
    private static let cacheLock = NSLock()

    static func read(_ url: URL) -> FocusInfo? {
        let key = url.standardizedFileURL.path
        cacheLock.lock()
        if let cached = cache[key] { cacheLock.unlock(); return cached }
        cacheLock.unlock()

        let info: FocusInfo?
        if ExifTool.isAvailable() {
            let result = ExifTool.run(arguments(for: url), timeout: 20)
            if result.exitCode == 0, !result.timedOut,
               let data = result.stdout.data(using: .utf8),
               let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
               let first = list.first {
                info = parse(first, imageSize: nil)
                    ?? parse(first, imageSize: imageSizeFromImageIO(url))
            } else {
                info = subjectAreaFromImageIO(url)
            }
        } else {
            info = subjectAreaFromImageIO(url)
        }

        cacheLock.lock()
        cache[key] = info
        // 只保留最近 256 张，避免长时间浏览后无上限增长。
        if cache.count > 256 { cache.removeAll(keepingCapacity: true) }
        cacheLock.unlock()
        return info
    }

    static func clearCache() {
        cacheLock.lock(); cache.removeAll(); cacheLock.unlock()
    }

    // MARK: - 解析（纯函数，自检可直接构造字典）

    /// `imageSize` 是 SubjectArea 所需的像素尺寸；为 nil 时用 exiftool 返回的宽高。
    static func parse(_ info: [String: Any], imageSize: CGSize? = nil) -> FocusInfo? {
        let make = string(value(info, ["IFD0:Make", "XMP-tiff:Make", "Make"])) ?? ""
        let model = string(value(info, ["IFD0:Model", "XMP-tiff:Model", "Model"])) ?? ""
        let size = imageSize ?? CGSize(width: number(value(info, ["File:ImageWidth", "ExifIFD:ExifImageWidth", "IFD0:ImageWidth", "ImageWidth"])) ?? 0,
                                      height: number(value(info, ["File:ImageHeight", "ExifIFD:ExifImageHeight", "IFD0:ImageHeight", "ImageHeight"])) ?? 0)

        if let sony = sonyBoxes(info) {
            return FocusInfo(boxes: sony.boxes, make: make, model: model,
                             source: "Sony FocusLocation",
                             detail: sony.detail)
        }
        if let canon = canonBoxes(info, model: model) {
            return FocusInfo(boxes: canon, make: make, model: model,
                             source: "Canon AFInfo",
                             detail: "\(canon.count) 个合焦 / 选定对焦点，AF 坐标系已换算为图像比例")
        }
        if let nikon = nikonBoxes(info) {
            return FocusInfo(boxes: nikon, make: make, model: model,
                             source: "Nikon AFInfo2",
                             detail: "对比度 / 相位检测 AF 区域，AFImage 坐标系已换算为图像比例")
        }
        if let subject = subjectAreaBoxes(info, imageSize: size) {
            return FocusInfo(boxes: [subject], make: make, model: model,
                             source: "EXIF SubjectArea",
                             detail: "标准 EXIF 主体区域（部分机型写作对焦主体位置）")
        }
        return nil
    }

    // MARK: - 品牌解析

    /// Sony：FocusLocation = [画幅W, 画幅H, 中心X, 中心Y]；
    /// FocusFrameSize = [框W, 框H, 有效标志]，框以 FocusLocation 为中心。
    static func sonyBoxes(_ info: [String: Any]) -> (boxes: [FocusBox], detail: String)? {
        let raw = numbers(value(info, ["Sony:FocusLocation", "Sony:FocusLocation2",
                                       "FocusLocation", "FocusLocation2"]))
        guard raw.count >= 4, raw[0] > 0, raw[1] > 0 else { return nil }
        let frameW = CGFloat(raw[0]), frameH = CGFloat(raw[1])
        let center = CGPoint(x: raw[2] / frameW, y: raw[3] / frameH)
        guard center.x >= 0, center.x <= 1, center.y >= 0, center.y <= 1 else { return nil }

        let frame = numbers(value(info, ["Sony:FocusFrameSize", "FocusFrameSize"]))
        let valid = frame.count >= 3 ? frame[2] != 0 : (frame.count >= 2)
        let size = valid && frame.count >= 2 && frame[0] > 0 && frame[1] > 0
            ? CGSize(width: frame[0] / frameW, height: frame[1] / frameH)
            : FocusGeometry.defaultSize(frameWidth: frameW, frameHeight: frameH)
        let rect = FocusGeometry.box(center: center, size: size)
        guard rect.width > 0, rect.height > 0 else { return nil }

        let centerOnly = abs(center.x - 0.5) < 0.002 && abs(center.y - 0.5) < 0.002
        var detail = "画幅 \(Int(frameW))×\(Int(frameH))，焦点 (\(Int(raw[2])), \(Int(raw[3])))"
        if valid && frame.count >= 2 {
            detail += "，AF 框 \(Int(frame[0]))×\(Int(frame[1])) px"
        } else {
            detail += "，机身未记录框尺寸（显示默认大小）"
        }
        if centerOnly { detail += "；位于画面中心，可能为手动对焦 / 宽区域对焦的占位值" }
        return ([FocusBox(rect: rect, isPrimary: true)], detail)
    }

    /// Canon：AFInfo / AFInfo2 的对焦点阵列 + 合焦位掩码。
    static func canonBoxes(_ info: [String: Any], model: String) -> [FocusBox]? {
        let afW = number(value(info, ["Canon:AFImageWidth", "AFImageWidth"])) ?? 0
        let afH = number(value(info, ["Canon:AFImageHeight", "AFImageHeight"])) ?? 0
        guard afW > 0, afH > 0 else { return nil }
        let xs = numbers(value(info, ["Canon:AFAreaXPositions", "AFAreaXPositions"]))
        let ys = numbers(value(info, ["Canon:AFAreaYPositions", "AFAreaYPositions"]))
        guard !xs.isEmpty, xs.count == ys.count else { return nil }

        let widths = numbers(value(info, ["Canon:AFAreaWidths", "AFAreaWidths"]))
        let heights = numbers(value(info, ["Canon:AFAreaHeights", "AFAreaHeights"]))
        let singleW = number(value(info, ["Canon:AFAreaWidth", "AFAreaWidth"])) ?? afW * 0.06
        let singleH = number(value(info, ["Canon:AFAreaHeight", "AFAreaHeight"])) ?? afH * 0.08

        var indexes = bitIndexes(value(info, ["Canon:AFPointsInFocus", "AFPointsInFocus"]))
        if indexes.isEmpty {
            indexes = bitIndexes(value(info, ["Canon:AFPointsSelected", "AFPointsSelected"]))
        }
        if indexes.isEmpty, let primary = number(value(info, ["Canon:PrimaryAFPoint", "PrimaryAFPoint"])),
           primary > 0 {
            indexes = [Int(primary) - 1]     // exiftool 的点号从 1 开始
        }
        guard !indexes.isEmpty else { return nil }

        // PowerShot 的 Y 轴向下；EOS 单反 / 微单的 Y 轴向上。
        let yUp = !model.localizedCaseInsensitiveContains("powershot")
        var boxes: [FocusBox] = []
        for (order, index) in indexes.prefix(16).enumerated() {
            guard index >= 0, index < xs.count else { continue }
            let center = CGPoint(x: 0.5 + xs[index] / afW,
                                 y: 0.5 + (yUp ? -ys[index] : ys[index]) / afH)
            let w = widths.indices.contains(index) ? widths[index] : singleW
            let h = heights.indices.contains(index) ? heights[index] : singleH
            let rect = FocusGeometry.box(center: center,
                                         size: CGSize(width: w / afW, height: h / afH))
            if rect.width > 0, rect.height > 0 {
                boxes.append(FocusBox(rect: rect, isPrimary: order == 0))
            }
        }
        return boxes.isEmpty ? nil : boxes
    }

    /// Nikon：AFInfo2 的 AFAreaXPosition/YPosition 是 AF 区域中心（AFImage 坐标，左上原点）。
    static func nikonBoxes(_ info: [String: Any]) -> [FocusBox]? {
        let afW = number(value(info, ["Nikon:AFImageWidth", "AFImageWidth"])) ?? 0
        let afH = number(value(info, ["Nikon:AFImageHeight", "AFImageHeight"])) ?? 0
        guard afW > 0, afH > 0,
              let x = number(value(info, ["Nikon:AFAreaXPosition", "AFAreaXPosition"])),
              let y = number(value(info, ["Nikon:AFAreaYPosition", "AFAreaYPosition"])),
              x > 0, y > 0 else { return nil }
        let w = number(value(info, ["Nikon:AFAreaWidth", "AFAreaWidth"])) ?? afW * 0.06
        let h = number(value(info, ["Nikon:AFAreaHeight", "AFAreaHeight"])) ?? afH * 0.08
        let rect = FocusGeometry.box(center: CGPoint(x: x / afW, y: y / afH),
                                     size: CGSize(width: w / afW, height: h / afH))
        guard rect.width > 0, rect.height > 0 else { return nil }
        return [FocusBox(rect: rect, isPrimary: true)]
    }

    /// 标准 EXIF SubjectArea：`[x, y]` 点、`[x, y, r]` 圆或 `[x, y, w, h]` 矩形，像素单位。
    static func subjectAreaBoxes(_ info: [String: Any], imageSize: CGSize) -> FocusBox? {
        guard imageSize.width > 0, imageSize.height > 0,
              let key = info.keys.sorted().first(where: {
                  $0 == "ExifIFD:SubjectArea" || $0.hasSuffix(":SubjectArea") || $0 == "SubjectArea"
              }) else { return nil }
        let v = numbers(info[key])
        guard v.count >= 2 else { return nil }
        let center = CGPoint(x: v[0] / imageSize.width, y: v[1] / imageSize.height)
        let size: CGSize
        if v.count >= 4 {
            size = CGSize(width: v[2] / imageSize.width, height: v[3] / imageSize.height)
        } else if v.count == 3 {
            size = CGSize(width: 2 * v[2] / imageSize.width, height: 2 * v[2] / imageSize.height)
        } else {
            size = FocusGeometry.defaultSize(frameWidth: imageSize.width, frameHeight: imageSize.height)
        }
        let rect = FocusGeometry.box(center: center, size: size)
        return rect.width > 0 && rect.height > 0 ? FocusBox(rect: rect, isPrimary: true) : nil
    }

    // MARK: - 降级：ImageIO 的 SubjectArea

    private static func imageSizeFromImageIO(_ url: URL) -> CGSize? {
        ImageDecoder.pixelSize(for: url)
    }

    private static func subjectAreaFromImageIO(_ url: URL) -> FocusInfo? {
        guard let props = ImageDecoder.imageProperties(for: url),
              let exif = props["{Exif}"] as? [String: Any],
              let size = ImageDecoder.pixelSize(for: url),
              let box = subjectAreaBoxes(["ExifIFD:SubjectArea": exif[kCGImagePropertyExifSubjectArea as String] as Any],
                                         imageSize: size) else { return nil }
        let tiff = props["{TIFF}"] as? [String: Any] ?? [:]
        return FocusInfo(boxes: [box],
                         make: (tiff[kCGImagePropertyTIFFMake as String] as? String) ?? "",
                         model: (tiff[kCGImagePropertyTIFFModel as String] as? String) ?? "",
                         source: "EXIF SubjectArea (ImageIO)",
                         detail: "未安装 exiftool，使用标准 EXIF 主体区域")
    }

    // MARK: - 值解析工具

    /// `-G1` 输出的键带组名前缀（如 `Sony:FocusLocation`）；先精确匹配，再按后缀兜底。
    static func value(_ info: [String: Any], _ names: [String]) -> Any? {
        for name in names where info[name] != nil { return info[name] }
        for name in names {
            let bare = name.contains(":") ? String(name.split(separator: ":").last!) : name
            for key in info.keys.sorted() where key == bare || key.hasSuffix(":" + bare) {
                return info[key]
            }
        }
        return nil
    }

    /// exiftool -json -n 把数组写成空格分隔字符串；也兼容 JSON 数组与单个数值。
    static func numbers(_ raw: Any?) -> [Double] {
        switch raw {
        case let array as [Any]: return array.compactMap { number($0) }
        case let string as String:
            return string.split(whereSeparator: { $0 == " " || $0 == "," || $0 == "\n" })
                .compactMap { Double($0) }
        case let other: return number(other).map { [$0] } ?? []
        }
    }

    static func number(_ raw: Any?) -> Double? {
        if let n = raw as? NSNumber { return n.doubleValue }
        if let s = raw as? String { return Double(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    static func string(_ raw: Any?) -> String? {
        guard let s = raw as? String else { return nil }
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Canon 的 AFPointsInFocus / AFPointsSelected 是 16 位字组成的位掩码，低位在前。
    static func bitIndexes(_ raw: Any?) -> [Int] {
        let words = numbers(raw).map { Int($0) }
        var indexes: [Int] = []
        for (wordIndex, word) in words.enumerated() where word > 0 {
            for bit in 0..<16 where (word >> bit) & 1 == 1 {
                indexes.append(wordIndex * 16 + bit)
            }
        }
        return indexes
    }
}
