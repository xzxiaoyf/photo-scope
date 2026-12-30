import Foundation
import CoreGraphics

/// 裁剪输出格式。JPG 会迁移原始 EXIF / GPS，PNG 也会尽力写入 eXIf 块。
enum CropFormat: String, CaseIterable {
    case jpg
    case png

    var title: String { self == .jpg ? "JPG" : "PNG" }
    var pathExtension: String { rawValue }

    /// 从保存面板 URL 推断；无法识别时默认 JPG。
    static func from(_ url: URL) -> CropFormat {
        url.pathExtension.lowercased() == "png" ? .png : .jpg
    }
}

/// 大图上的裁剪选区，使用 0…1 归一化坐标，y 轴向下（与 flipped NSView / CGImage.cropping 一致）。
///
/// 大图显示的是 4096px 限幅解码结果，导出用全尺寸解码；两者都是「EXIF 方向 +
/// 用户旋转已烘焙」且等比，所以归一化矩形可以直接映射到任意尺寸的同一张图。
struct CropRect: Equatable {
    var rect: CGRect

    static let empty = CropRect(rect: .zero)
    static let full = CropRect(rect: CGRect(x: 0, y: 0, width: 1, height: 1))

    /// 小于该比例的选区视为误点（拖拽时自动丢弃）。
    static let minimumSide: CGFloat = 0.004

    init(rect: CGRect) {
        self.rect = CropGeometry.clamped(rect)
    }

    init?(x: Double, y: Double, width: Double, height: Double) {
        self.init(rect: CGRect(x: x, y: y, width: width, height: height))
    }

    var isEmpty: Bool {
        rect.width < CropRect.minimumSide || rect.height < CropRect.minimumSide
    }

    /// 换算成图像像素坐标（左上原点、y 向下，可直接传给 CGImage.cropping(to:)）。
    func pixelRect(width: Int, height: Int) -> CGRect {
        CropGeometry.pixelRect(rect, width: width, height: height)
    }

    func pixelRect(size: CGSize) -> CGRect {
        CropGeometry.pixelRect(rect, width: Int(size.width.rounded()),
                               height: Int(size.height.rounded()))
    }

    /// 状态栏 / 选区标签用的简短说明。
    func summary(pixelSize: CGSize? = nil) -> String {
        if let size = pixelSize, size.width > 1, size.height > 1 {
            let w = Int((rect.width * size.width).rounded())
            let h = Int((rect.height * size.height).rounded())
            return String(format: "裁剪 %.0f%% × %.0f%% ≈ %d×%d px",
                          rect.minX * 100, rect.minY * 100, w, h)
        }
        return String(format: "裁剪 x=%.3f y=%.3f w=%.3f h=%.3f",
                      rect.minX, rect.minY, rect.width, rect.height)
    }
}

/// 选区八个控制把手：四角缩放两条边，四边中点缩放一条边。
enum CropHandle: Int, CaseIterable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

    var affectsLeft: Bool { [.topLeft, .left, .bottomLeft].contains(self) }
    var affectsRight: Bool { [.topRight, .right, .bottomRight].contains(self) }
    var affectsTop: Bool { [.topLeft, .top, .topRight].contains(self) }
    var affectsBottom: Bool { [.bottomLeft, .bottom, .bottomRight].contains(self) }
    var isCorner: Bool { affectsLeft || affectsRight ? affectsTop || affectsBottom : false }
}

enum CropGeometry {
    /// 归一化矩形上某个把手的归一化位置。
    static func handlePoint(_ handle: CropHandle, in rect: CGRect) -> CGPoint {
        let x = handle.affectsLeft ? rect.minX : (handle.affectsRight ? rect.maxX : rect.midX)
        let y = handle.affectsTop ? rect.minY : (handle.affectsBottom ? rect.maxY : rect.midY)
        return CGPoint(x: x, y: y)
    }

    /// 命中把手：point / size / tolerance 均为叠加层视图坐标；先判四角，避免与边把手争抢。
    static func hitHandle(point: CGPoint, rect: CGRect, in size: CGSize,
                          tolerance: CGFloat) -> CropHandle? {
        guard size.width > 0, size.height > 0, tolerance > 0 else { return nil }
        let hits: (CropHandle) -> Bool = { handle in
            let p = handlePoint(handle, in: rect)
            return abs(point.x - p.x * size.width) <= tolerance
                && abs(point.y - p.y * size.height) <= tolerance
        }
        return CropHandle.allCases.filter(\.isCorner).first(where: hits)
            ?? CropHandle.allCases.filter { !$0.isCorner }.first(where: hits)
    }

    /// 整框平移：保持尺寸，越界时贴边停下。point / start / size 为视图坐标，rect 为归一化。
    static func moved(_ rect: CGRect, from start: CGPoint, to point: CGPoint,
                      in size: CGSize) -> CGRect {
        guard size.width > 0, size.height > 0 else { return rect }
        let dx = (point.x - start.x) / size.width
        let dy = (point.y - start.y) / size.height
        let x = min(max(rect.minX + dx, 0), max(0, 1 - rect.width))
        let y = min(max(rect.minY + dy, 0), max(0, 1 - rect.height))
        return clamped(CGRect(x: x, y: y, width: rect.width, height: rect.height))
    }

    /// 拖把手缩放：对边固定，越过对边时钳到最小尺寸而不翻转。
    /// point / size / minimum 为视图坐标，rect 为归一化，minimum 是最小边长（视图像素）。
    static func resized(_ rect: CGRect, handle: CropHandle, to point: CGPoint,
                        in size: CGSize, minimum: CGFloat = 8) -> CGRect {
        guard size.width > 0, size.height > 0 else { return rect }
        let floorSide = max(minimum, 1)
        let p = CGPoint(x: min(max(point.x, 0), size.width),
                        y: min(max(point.y, 0), size.height))
        var left = rect.minX * size.width
        var right = rect.maxX * size.width
        var top = rect.minY * size.height
        var bottom = rect.maxY * size.height
        let minW = min(floorSide, size.width)
        let minH = min(floorSide, size.height)
        if handle.affectsLeft { left = min(p.x, right - minW) }
        if handle.affectsRight { right = max(p.x, left + minW) }
        if handle.affectsTop { top = min(p.y, bottom - minH) }
        if handle.affectsBottom { bottom = max(p.y, top + minH) }
        left = min(max(left, 0), size.width)
        right = min(max(right, 0), size.width)
        top = min(max(top, 0), size.height)
        bottom = min(max(bottom, 0), size.height)
        return clamped(CGRect(x: left / size.width, y: top / size.height,
                              width: (right - left) / size.width,
                              height: (bottom - top) / size.height))
    }

    /// 把任意拖拽矩形裁到 [0,1] 区间并去掉零/负值。
    static func clamped(_ rect: CGRect) -> CGRect {
        let bounds = CGRect(x: 0, y: 0, width: 1, height: 1)
        let standardized = rect.standardized.intersection(bounds)
        guard !standardized.isNull, standardized.width > 0, standardized.height > 0 else {
            return .zero
        }
        return standardized
    }

    /// 由视图内的两个点构造归一化选区（视图坐标 y 向下）。
    static func normalized(start: CGPoint, end: CGPoint, in size: CGSize) -> CropRect {
        guard size.width > 0, size.height > 0 else { return .empty }
        let rect = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                          width: abs(end.x - start.x), height: abs(end.y - start.y))
        return CropRect(rect: CGRect(x: rect.minX / size.width, y: rect.minY / size.height,
                                     width: rect.width / size.width, height: rect.height / size.height))
    }

    /// 归一化矩形 → 整数像素矩形；至少 1×1，且不越界。
    static func pixelRect(_ rect: CGRect, width: Int, height: Int) -> CGRect {
        guard width > 0, height > 0 else { return .zero }
        let x = Int(floor(rect.minX * CGFloat(width)))
        let y = Int(floor(rect.minY * CGFloat(height)))
        let right = Int(ceil(rect.maxX * CGFloat(width)))
        let bottom = Int(ceil(rect.maxY * CGFloat(height)))
        let px = min(max(x, 0), width - 1)
        let py = min(max(y, 0), height - 1)
        let pw = min(max(right - px, 1), width - px)
        let ph = min(max(bottom - py, 1), height - py)
        return CGRect(x: px, y: py, width: pw, height: ph)
    }

    /// 自动补全 / 修正扩展名，保持用户选择的文件名主体。
    static func normalized(_ url: URL, format: CropFormat) -> URL {
        let ext = url.pathExtension.lowercased()
        if ext == format.pathExtension { return url }
        if ext.isEmpty { return url.appendingPathExtension(format.pathExtension) }
        return url.deletingPathExtension().appendingPathExtension(format.pathExtension)
    }

    static func suggestedName(for item: MediaItem, format: CropFormat) -> String {
        item.url.deletingPathExtension().lastPathComponent + "-crop." + format.pathExtension
    }

    /// 原始像素尺寸 → 应用 EXIF 方向与用户旋转之后的尺寸（选区标签用，不必解码全图）。
    static func orientedPixelSize(raw: CGSize, orientation: UInt32, quarterTurns: Int) -> CGSize {
        var width = raw.width
        var height = raw.height
        guard width > 0, height > 0 else { return .zero }
        // EXIF 5…8 为竖拍方向，宽高互换。
        if (5...8).contains(orientation) { swap(&width, &height) }
        if RotationStore.normalized(quarterTurns) % 2 == 1 { swap(&width, &height) }
        return CGSize(width: width, height: height)
    }
}
