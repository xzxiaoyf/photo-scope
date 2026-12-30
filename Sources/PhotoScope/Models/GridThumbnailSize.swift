import AppKit

/// 「全部照片列表」网格单元尺寸：滑杆值就是单元宽度（px）。
///
/// 默认 168×188 与 1.8.1 的静态布局**像素级一致**：
/// 缩略图 (8, 76, 152, 104) + 下方 76px 文字区 + 顶部 8px 留白。
/// 尺寸变化时只改缩略图区域，文字区高度与字号固定，避免小尺寸下文字挤叠。
struct GridThumbnailSize: Equatable {

    static let defaultsKey = "PhotoScope.gridThumbnailSize"
    static let didChangeNotification = Notification.Name("PhotoScope.gridThumbnailSizeDidChange")

    static let minWidth: CGFloat = 96
    static let maxWidth: CGFloat = 320
    static let defaultWidth: CGFloat = 168

    /// 单元格左右内边距，与 `NSCollectionViewFlowLayout.sectionInset` 无关。
    static let horizontalPadding: CGFloat = 8
    /// 缩略图原始宽高比 152:104（1.8.1 静态值）。
    static let thumbAspect: CGFloat = 104.0 / 152.0
    /// 文件名 + 4 行 EXIF 的固定高度（y = 0…76）。
    static let textAreaHeight: CGFloat = 76
    /// 顶部留白。
    static let topInset: CGFloat = 8

    let width: CGFloat

    init(width: CGFloat = defaultWidth) {
        self.width = Self.clamped(width)
    }

    /// 夹到合法区间并对齐到 4px，减少拖动时不必要的重排。
    static func clamped(_ value: CGFloat) -> CGFloat {
        guard value.isFinite else { return defaultWidth }
        let bounded = min(max(value, minWidth), maxWidth)
        return (bounded / 4).rounded() * 4
    }

    static var current: GridThumbnailSize {
        get {
            let raw = UserDefaults.standard.object(forKey: defaultsKey) as? Double
                ?? Double(defaultWidth)
            return GridThumbnailSize(width: CGFloat(raw))
        }
        set {
            UserDefaults.standard.set(Double(newValue.width), forKey: defaultsKey)
            NotificationCenter.default.post(name: didChangeNotification, object: nil)
        }
    }

    var thumbWidth: CGFloat { width - Self.horizontalPadding * 2 }
    var thumbHeight: CGFloat { (thumbWidth * Self.thumbAspect).rounded() }
    var cellHeight: CGFloat { Self.textAreaHeight + Self.topInset + thumbHeight }
    var itemSize: NSSize { NSSize(width: width, height: cellHeight) }

    /// 缩略图在单元内的 frame（原点左下，与 NSView 默认坐标系一致）。
    var thumbFrame: NSRect {
        NSRect(x: Self.horizontalPadding,
               y: Self.textAreaHeight,
               width: thumbWidth,
               height: thumbHeight)
    }

    /// 视频 / 旋转角标 frame：贴在缩略图右上角内侧。
    var badgeFrame: NSRect {
        NSRect(x: width - Self.horizontalPadding - 30,
               y: Self.textAreaHeight + thumbHeight - 16,
               width: 30, height: 14)
    }

    /// 给定可用宽度能排下几列（与 `PhotoGridView.columns(forWidth:)` 共用）。
    func columns(forWidth available: CGFloat,
                 spacing: CGFloat = 10, inset: CGFloat = 12) -> Int {
        guard available > 0 else { return 1 }
        let usable = available - inset * 2 + spacing
        return max(1, Int(floor(usable / (width + spacing))))
    }

    var statusText: String { "缩略图 \(Int(width)) px" }
}
