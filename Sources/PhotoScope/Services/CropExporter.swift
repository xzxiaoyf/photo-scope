import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum CropExportError: LocalizedError {
    case decodeFailed(String)
    case cropFailed
    case destinationFailed(URL)
    case finalizeFailed(URL)
    case overwriteSource

    var errorDescription: String? {
        switch self {
        case .decodeFailed(let name): return "无法解码「\(name)」，系统可能不支持该格式。"
        case .cropFailed: return "裁剪范围无效，请重新拖拽选区。"
        case .destinationFailed(let url): return "无法创建输出文件：\(url.path)"
        case .finalizeFailed(let url): return "写入裁剪图片失败：\(url.path)"
        case .overwriteSource: return "输出文件与原文件相同，请选择另一个文件名。"
        }
    }
}

struct CropExportResult {
    let url: URL
    let format: CropFormat
    let pixelSize: CGSize
    /// 是否成功把原始 EXIF / GPS 一并写入（JPG 一定尽力写；PNG 为 eXIf 块）。
    let metadataPreserved: Bool
    let metadataGroupCount: Int
}

/// 把大图上的任意选区按「原图像素」裁出来另存为 PNG / JPG。
///
/// 关键点：选区是归一化的，导出时用全尺寸解码的 CGImage 做 pixel 级裁剪，
/// 所以输出不会受大图的 4096px 限幅或当前缩放倍率影响；
/// 方向 / 用户旋转在 `ImageDecoder.fullSize` 里已经烘焙，裁剪后不会再被旋转一次。
/// JPG 走 `EXIFPreserver.properties`，把原始 EXIF / TIFF / GPS / IPTC 迁移过去，
/// 并按裁剪后的真实像素重写尺寸、把 Orientation 归一化为 1。
enum CropExporter {

    /// 纯函数：归一化选区 → CGImage 像素裁剪（左上原点、y 向下）。
    static func crop(_ image: CGImage, cropRect: CropRect) -> CGImage? {
        guard !cropRect.isEmpty else { return nil }
        let rect = cropRect.pixelRect(width: image.width, height: image.height)
        guard rect.width >= 1, rect.height >= 1 else { return nil }
        return image.cropping(to: rect.integral)
    }

    /// 按当前照片取出「方向已烘焙」的全尺寸 CGImage；视频用代表帧。
    static func sourceImage(for item: MediaItem) throws -> CGImage {
        switch item.kind {
        case .image:
            guard let decoded = ImageDecoder.fullSize(url: item.url) else {
                throw CropExportError.decodeFailed(item.name)
            }
            return decoded.cgImage
        case .video:
            guard let frame = ImageDecoder.videoFrame(url: item.url, maxPixel: Int.max) else {
                throw CropExportError.decodeFailed(item.name)
            }
            return frame
        }
    }

    @discardableResult
    static func export(_ item: MediaItem, cropRect: CropRect, format: CropFormat,
                       to destination: URL, quality: Double? = nil) throws -> CropExportResult {
        let output = CropGeometry.normalized(destination, format: format)
        guard output.standardizedFileURL != item.url.standardizedFileURL else {
            throw CropExportError.overwriteSource
        }
        let full = try sourceImage(for: item)
        guard let cropped = crop(full, cropRect: cropRect) else {
            throw CropExportError.cropFailed
        }
        let q = JPEGExporter.clamped(quality ?? JPEGExporter.preferredQuality)
        let fullProps = EXIFPreserver.properties(for: item, image: cropped, quality: q)
        let pngProps = pngProperties(fullProps)

        if write(cropped, to: output, format: format, properties: format == .jpg ? fullProps : pngProps) {
            return result(output, format, cropped, groupCount(format == .jpg ? fullProps : pngProps))
        }
        // 厂商私有字段导致写入失败时按 JPEGExporter 同样的三级降级。
        let core = format == .jpg ? EXIFPreserver.coreProperties(fullProps) : pngProperties(EXIFPreserver.coreProperties(fullProps))
        if write(cropped, to: output, format: format, properties: core) {
            return result(output, format, cropped, groupCount(core))
        }
        let minimal = format == .jpg ? EXIFPreserver.minimalProperties(quality: q) : [:]
        if write(cropped, to: output, format: format, properties: minimal) {
            return result(output, format, cropped, 0)
        }
        try? FileManager.default.removeItem(at: output)
        throw CropExportError.finalizeFailed(output)
    }

    private static func result(_ url: URL, _ format: CropFormat, _ image: CGImage,
                               _ groupCount: Int) -> CropExportResult {
        CropExportResult(url: url, format: format,
                         pixelSize: CGSize(width: image.width, height: image.height),
                         metadataPreserved: groupCount > 0, metadataGroupCount: groupCount)
    }

    /// PNG 不需要有损压缩质量键；其余 EXIF / GPS 字典交给 ImageIO 写进 eXIf 块。
    static func pngProperties(_ props: [String: Any]) -> [String: Any] {
        var copy = props
        copy.removeValue(forKey: kCGImageDestinationLossyCompressionQuality as String)
        return copy
    }

    static func groupCount(_ props: [String: Any]) -> Int {
        props.filter { $0.value is [String: Any] }.count
    }

    private static func write(_ image: CGImage, to url: URL, format: CropFormat,
                              properties: [String: Any]) -> Bool {
        try? FileManager.default.removeItem(at: url)
        let type: UTType = format == .jpg ? .jpeg : .png
        guard let writer = CGImageDestinationCreateWithURL(
            url as CFURL, type.identifier as CFString, 1, nil
        ) else { return false }
        CGImageDestinationAddImage(writer, image, properties as CFDictionary)
        return CGImageDestinationFinalize(writer)
    }
}
