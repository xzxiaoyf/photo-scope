import AppKit

/// 大图上的任意裁剪选区：鼠标拖拽画框，四周变暗，框内保持原亮度。
///
/// 与 FocusOverlayView 一样挂在 documentView（NSImageView）上，因此随滚轮缩放 /
/// 拖拽平移与图像像素严格对齐；线宽、角标与文字按 magnification 反向换算保持屏幕尺寸。
final class CropOverlayView: NSView {

    /// 归一化选区变化（拖拽结束时也会回调）。
    var onSelectionChanged: ((CropRect) -> Void)?
    /// 原始照片在「方向 + 用户旋转烘焙后」的像素尺寸，用于选区标签。
    var sourcePixelSize: CGSize?

    private(set) var selection = CropRect.empty {
        didSet { needsDisplay = true }
    }

    var magnification: CGFloat = 1 {
        didSet {
            if abs(magnification - oldValue) > 0.0005 {
                needsDisplay = true
                window?.invalidateCursorRects(for: self)
            }
        }
    }

    /// 只有裁剪模式开启时才接收鼠标事件。
    var isInteractive = false {
        didSet {
            isHidden = !isInteractive
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
        }
    }

    /// 三种拖拽：重新画框、整体平移、拖把手缩放。origin 是按下瞬间的归一化选区。
    private enum DragMode {
        case create(start: CGPoint)
        case move(start: CGPoint, origin: CGRect)
        case resize(handle: CropHandle, origin: CGRect)
    }

    private var dragMode: DragMode?

    /// 把手在屏幕上恒定 9pt，命中容差略放大便于抓取。
    private var hitTolerance: CGFloat {
        max(Self.handleSide(for: magnification) * 0.75, 10 / max(magnification, 0.001))
    }

    private var minimumDragSide: CGFloat { max(Self.handleSide(for: magnification), 4) }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = false
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - 交互

    /// 命中顺序：把手 → 框内（移动）→ 框外（重新画框）。
    private func mode(for point: CGPoint) -> DragMode {
        if !selection.isEmpty {
            if let handle = CropGeometry.hitHandle(point: point, rect: selection.rect,
                                                   in: bounds.size, tolerance: hitTolerance) {
                return .resize(handle: handle, origin: selection.rect)
            }
            if selectionFrame.contains(point) {
                return .move(start: point, origin: selection.rect)
            }
        }
        return .create(start: point)
    }

    private func update(for point: CGPoint) {
        guard let mode = dragMode else { return }
        let crop: CropRect
        switch mode {
        case .create(let start):
            crop = CropGeometry.normalized(start: start, end: point, in: bounds.size)
        case .move(let start, let origin):
            crop = CropRect(rect: CropGeometry.moved(origin, from: start, to: point, in: bounds.size))
        case .resize(let handle, let origin):
            crop = CropRect(rect: CropGeometry.resized(origin, handle: handle, to: point,
                                                       in: bounds.size,
                                                       minimum: minimumDragSide))
        }
        apply(crop)
    }

    override func mouseDown(with event: NSEvent) {
        guard isInteractive else { return }
        let point = convert(event.locationInWindow, from: nil)
        dragMode = mode(for: point)
        if let mode = dragMode, case .create(let start) = mode {
            // 重新画框时先清掉旧框，避免拖拽中同时显示两个矩形。
            apply(CropGeometry.normalized(start: start, end: start, in: bounds.size))
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard isInteractive, dragMode != nil else { return }
        update(for: convert(event.locationInWindow, from: nil))
        onSelectionChanged?(selection)
    }

    override func mouseUp(with event: NSEvent) {
        guard isInteractive, dragMode != nil else { return }
        update(for: convert(event.locationInWindow, from: nil))
        dragMode = nil
        onSelectionChanged?(selection)
    }

    /// 外部（保存面板 / OCR / 自动化诊断）设置选区。
    func apply(_ crop: CropRect) {
        selection = crop
        window?.invalidateCursorRects(for: self)
    }

    func clear() {
        dragMode = nil
        selection = .empty
        window?.invalidateCursorRects(for: self)
        onSelectionChanged?(.empty)
    }

    /// 光标反馈：框外十字（画新框）、框内手掌（移动）、把手箭头（缩放）。
    override func resetCursorRects() {
        guard isInteractive, !bounds.isEmpty else { return }
        addCursorRect(bounds, cursor: .crosshair)
        guard !selection.isEmpty else { return }
        addCursorRect(selectionFrame.intersection(bounds), cursor: .openHand)
        for handle in CropHandle.allCases {
            let rect = handleFrame(handle).intersection(bounds)
            if !rect.isEmpty { addCursorRect(rect, cursor: .arrow) }
        }
    }

    // MARK: - 绘制

    static func lineWidth(for magnification: CGFloat) -> CGFloat {
        min(max(2.0 / max(magnification, 0.001), 0.2), 60)
    }

    static func handleSide(for magnification: CGFloat) -> CGFloat {
        9 / max(magnification, 0.001)
    }

    static func fontSize(for magnification: CGFloat) -> CGFloat {
        12 / max(magnification, 0.001)
    }

    private var selectionFrame: NSRect {
        guard !selection.isEmpty, bounds.width > 1, bounds.height > 1 else { return .zero }
        return NSRect(x: selection.rect.minX * bounds.width,
                      y: selection.rect.minY * bounds.height,
                      width: selection.rect.width * bounds.width,
                      height: selection.rect.height * bounds.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isInteractive, bounds.width > 1, bounds.height > 1 else { return }
        let line = Self.lineWidth(for: magnification)
        let frame = selectionFrame

        // 四周压暗；无选区时整幅轻微压暗，提示「拖一下开始」。
        NSColor(calibratedWhite: 0.02, alpha: frame.isEmpty ? 0.22 : 0.48).setFill()
        if frame.isEmpty {
            NSBezierPath(rect: bounds).fill()
            drawHint()
            return
        }
        let cut = frame.intersection(bounds)
        for piece in surroundingRects(bounds: bounds, cut: cut) where !piece.isEmpty {
            NSBezierPath(rect: piece).fill()
        }

        // 深色底线 + 白框，浅色 / 深色照片上都清晰。
        let path = NSBezierPath(rect: cut.insetBy(dx: line / 2, dy: line / 2))
        path.lineWidth = line * 2.2
        NSColor(calibratedWhite: 0.05, alpha: 0.7).setStroke()
        path.stroke()
        path.lineWidth = line
        NSColor.white.setStroke()
        path.stroke()

        // 三分线：方便构图判断。
        let guides = NSBezierPath()
        for i in 1...2 {
            let x = cut.minX + cut.width * CGFloat(i) / 3
            guides.move(to: CGPoint(x: x, y: cut.minY))
            guides.line(to: CGPoint(x: x, y: cut.maxY))
            let y = cut.minY + cut.height * CGFloat(i) / 3
            guides.move(to: CGPoint(x: cut.minX, y: y))
            guides.line(to: CGPoint(x: cut.maxX, y: y))
        }
        guides.lineWidth = max(line * 0.5, 0.2)
        NSColor(calibratedWhite: 1, alpha: 0.45).setStroke()
        guides.stroke()

        drawHandles(side: Self.handleSide(for: magnification), line: line)
        drawSizeLabel(near: cut, line: line)
    }

    private func surroundingRects(bounds: NSRect, cut: NSRect) -> [NSRect] {
        [
            NSRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: cut.minY - bounds.minY),
            NSRect(x: bounds.minX, y: cut.maxY, width: bounds.width, height: bounds.maxY - cut.maxY),
            NSRect(x: bounds.minX, y: cut.minY, width: cut.minX - bounds.minX, height: cut.height),
            NSRect(x: cut.maxX, y: cut.minY, width: bounds.maxX - cut.maxX, height: cut.height)
        ].map { $0.intersection(bounds) }
    }

    /// 把手在叠加层视图坐标中的位置（与命中检测共用同一套归一化坐标）。
    private func handleFrame(_ handle: CropHandle) -> NSRect {
        let p = CropGeometry.handlePoint(handle, in: selection.rect)
        let side = Self.handleSide(for: magnification) * (handle.isCorner ? 1 : 0.8)
        return NSRect(x: p.x * bounds.width - side / 2,
                      y: p.y * bounds.height - side / 2,
                      width: side, height: side)
    }

    private func drawHandles(side: CGFloat, line: CGFloat) {
        let rects = CropHandle.allCases.map { handleFrame($0) }
            .map { $0.intersection(bounds) }.filter { !$0.isEmpty }
        NSColor.white.setFill()
        for rect in rects { NSBezierPath(rect: rect).fill() }
        // 四角方块、四边中点稍小的方块：与命中检测一一对应，提示可拖动缩放。
        NSColor(calibratedWhite: 0.1, alpha: 0.8).setStroke()
        for rect in rects {
            let p = NSBezierPath(rect: rect)
            p.lineWidth = max(line * 0.5, 0.2)
            p.stroke()
        }
    }

    private func drawSizeLabel(near cut: NSRect, line: CGFloat) {
        let size = Self.fontSize(for: magnification)
        let font = NSFont.boldSystemFont(ofSize: size)
        let text: String
        if let source = sourcePixelSize, source.width > 1, source.height > 1 {
            text = String(format: "%d × %d px",
                          Int((selection.rect.width * source.width).rounded()),
                          Int((selection.rect.height * source.height).rounded()))
        } else {
            text = String(format: "%.0f%% × %.0f%%",
                          selection.rect.width * 100, selection.rect.height * 100)
        }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: NSColor.white
        ]
        let labelSize = (text as NSString).size(withAttributes: attributes)
        let pad = size * 0.35
        var box = NSRect(x: cut.minX, y: cut.minY - labelSize.height - pad * 2 - line,
                         width: labelSize.width + pad * 2, height: labelSize.height + pad * 2)
        if box.minY < bounds.minY { box.origin.y = cut.minY + line }
        box.origin.x = min(max(box.minX, bounds.minX), max(bounds.minX, bounds.maxX - box.width))
        let bg = NSBezierPath(roundedRect: box, xRadius: size * 0.25, yRadius: size * 0.25)
        NSColor(calibratedWhite: 0.05, alpha: 0.75).setFill()
        bg.fill()
        (text as NSString).draw(at: CGPoint(x: box.minX + pad, y: box.minY + pad),
                                withAttributes: attributes)
    }

    private func drawHint() {
        let size = Self.fontSize(for: magnification) * 1.1
        let text = "在图片上拖拽出裁剪范围 · Esc 退出"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.boldSystemFont(ofSize: size), .foregroundColor: NSColor.white
        ]
        let label = (text as NSString).size(withAttributes: attributes)
        (text as NSString).draw(at: CGPoint(x: (bounds.width - label.width) / 2,
                                            y: (bounds.height - label.height) / 2),
                                withAttributes: attributes)
    }

    // MARK: - 自动化诊断

    /// 用合成的 NSEvent 走完整拖拽链路，返回最终归一化选区。
    func debugSimulateDrag(start: CGPoint, end: CGPoint) -> CropRect {
        func mouse(_ type: NSEvent.EventType, _ location: NSPoint, _ number: Int) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                               timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window?.windowNumber ?? 0, context: nil,
                               eventNumber: number, clickCount: 1, pressure: 1)
        }
        if let down = mouse(.leftMouseDown, start, 1) { mouseDown(with: down) }
        if let drag = mouse(.leftMouseDragged, end, 2) { mouseDragged(with: drag) }
        if let up = mouse(.leftMouseUp, end, 3) { mouseUp(with: up) }
        return selection
    }

    /// 以叠加层视图坐标给出起止点，转成窗口坐标后走完整鼠标链路（真实窗口诊断用）。
    func debugSimulateViewDrag(start: CGPoint, end: CGPoint) -> CropRect {
        debugSimulateDrag(start: convert(start, to: nil), end: convert(end, to: nil))
    }

    func debugDescriptionText() -> String {
        String(format: "CROPOVERLAY interactive=%d hidden=%d handles=%d line=%.2f frame=%@ %@",
               isInteractive ? 1 : 0, isHidden ? 1 : 0, CropHandle.allCases.count,
               Self.lineWidth(for: magnification), NSStringFromRect(selectionFrame),
               selection.summary(pixelSize: sourcePixelSize))
    }
}
