import AppKit

/// 叠在大图 NSImageView 上的绿色对焦框。
///
/// 作为 documentView 的子视图，会随 NSScrollView 一起缩放 / 平移，天然不会与图片错位；
/// 线宽和最小框尺寸按当前 magnification 反向换算，保证屏幕上始终是固定粗细。
final class FocusOverlayView: NSView {

    static let green = NSColor(calibratedRed: 0.10, green: 0.88, blue: 0.22, alpha: 1.0)

    var boxes: [FocusBox] = [] {
        didSet { isHidden = boxes.isEmpty; needsDisplay = true }
    }

    /// 当前滚动视图放大倍率；用于保持恒定的屏幕线宽。
    var magnification: CGFloat = 1 {
        didSet {
            if abs(magnification - oldValue) > 0.0005 { needsDisplay = true }
        }
    }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = false
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 屏幕像素意义上的线宽（2.5pt）与最小框（26pt）换算到图像坐标系。
    static func lineWidth(for magnification: CGFloat) -> CGFloat {
        min(max(2.5 / max(magnification, 0.001), 0.25), 60)
    }

    static func minimumSide(for magnification: CGFloat) -> CGFloat {
        26 / max(magnification, 0.001)
    }

    /// 把归一化矩形换算到视图坐标，并按屏幕最小尺寸扩张、裁到画面内。
    static func frame(for box: FocusBox, in bounds: NSRect, magnification: CGFloat) -> NSRect {
        var rect = NSRect(x: box.rect.minX * bounds.width,
                          y: box.rect.minY * bounds.height,
                          width: box.rect.width * bounds.width,
                          height: box.rect.height * bounds.height)
        let minimum = minimumSide(for: magnification)
        if rect.width < minimum {
            let center = rect.midX
            rect.origin.x = center - minimum / 2
            rect.size.width = minimum
        }
        if rect.height < minimum {
            let center = rect.midY
            rect.origin.y = center - minimum / 2
            rect.size.height = minimum
        }
        return NSRect(x: rect.origin.x.rounded(), y: rect.origin.y.rounded(),
                      width: ceil(rect.width), height: ceil(rect.height))
            .intersection(bounds)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !boxes.isEmpty, bounds.width > 1, bounds.height > 1 else { return }
        let line = Self.lineWidth(for: magnification)
        for box in boxes {
            let rect = Self.frame(for: box, in: bounds, magnification: magnification)
            guard rect.width > line, rect.height > line else { continue }
            let path = NSBezierPath(rect: rect.insetBy(dx: line / 2, dy: line / 2))
            // 深色底线：浅色照片上也能看清绿框。
            path.lineWidth = line * 1.9
            NSColor(calibratedWhite: 0.05, alpha: 0.55).setStroke()
            path.stroke()
            path.lineWidth = line
            Self.green.setStroke()
            path.stroke()

            // 主对焦点补一个细十字，放大查看时能精确定位中心。
            if box.isPrimary, rect.width > line * 6, rect.height > line * 6 {
                let cross = min(max(line * 4, 6 / max(magnification, 0.001)),
                                min(rect.width, rect.height) / 4)
                let center = CGPoint(x: rect.midX, y: rect.midY)
                let mark = NSBezierPath()
                mark.move(to: CGPoint(x: center.x - cross, y: center.y))
                mark.line(to: CGPoint(x: center.x + cross, y: center.y))
                mark.move(to: CGPoint(x: center.x, y: center.y - cross))
                mark.line(to: CGPoint(x: center.x, y: center.y + cross))
                mark.lineWidth = max(line * 0.8, 0.3)
                Self.green.setStroke()
                mark.stroke()
            }
        }
    }

    /// 自动化诊断：打印叠加层中的绿框几何。
    func debugDescriptionText() -> String {
        let frames = boxes.map { Self.frame(for: $0, in: bounds, magnification: magnification) }
        return "FOCUSOVERLAY hidden=\(isHidden ? 1 : 0) boxes=\(boxes.count) "
            + "line=\(String(format: "%.2f", Self.lineWidth(for: magnification))) "
            + "frames=" + frames.map { NSStringFromRect($0) }.joined(separator: "|")
    }
}
