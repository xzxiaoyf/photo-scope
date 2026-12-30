import AppKit
import CoreGraphics

/// 右上区域：可缩放的大图视图（NSScrollView 的 magnification 机制）。
final class ImageViewer: NSView {

    enum ZoomMode {
        case fit
        case manual
    }

    var onZoomChanged: ((CGFloat) -> Void)?
    /// 1.8.5 裁剪选区变化；控制器据此刷新状态栏与按钮可用性。
    var onCropChanged: ((CropRect) -> Void)?

    private let scrollView = ZoomScrollView()
    private let imageView = PannableImageView()
    private let focusOverlay = FocusOverlayView()
    /// 1.8.5 裁剪选区：同样挂在 documentView 上，随缩放 / 平移与图像对齐。
    private let cropOverlay = CropOverlayView()
    private let placeholder = NSTextField(labelWithString: "从左侧选择一个包含照片的目录")

    private(set) var mode: ZoomMode = .fit
    private var isApplyingFit = false
    /// 大图模式下的滚轮缩放；并排对比两侧也可受益，同经由 onZoomChanged 联动。
    var wheelZoomEnabled = true

    var magnification: CGFloat { scrollView.magnification }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupViews()
        observeMagnification()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setupViews() {
        scrollView.hasHorizontalScroller = true
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.allowsMagnification = true
        scrollView.minMagnification = 0.02
        scrollView.maxMagnification = 20
        scrollView.drawsBackground = true
        scrollView.backgroundColor = ViewerBackground.current.canvas
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.postsFrameChangedNotifications = true
        scrollView.onWheelZoom = { [weak self] event in
            self?.zoom(with: event) ?? false
        }

        // 默认 NSClipView 会把小于可视区的文档视图钉在左下角，这里改成居中。
        let clipView = CenteringClipView(frame: scrollView.contentView.frame)
        clipView.drawsBackground = true
        clipView.backgroundColor = ViewerBackground.current.canvas
        scrollView.contentView = clipView

        imageView.imageScaling = .scaleNone
        imageView.imageAlignment = .alignCenter
        imageView.wantsLayer = true
        imageView.frame = .zero
        imageView.canPan = { [weak self] in self?.isPannable ?? false }
        // 对焦框叠在 documentView 上，随缩放 / 平移与图片保持像素级对齐。
        imageView.addSubview(focusOverlay)
        cropOverlay.onSelectionChanged = { [weak self] crop in
            self?.onCropChanged?(crop)
        }
        imageView.addSubview(cropOverlay)
        scrollView.documentView = imageView

        placeholder.font = NSFont.systemFont(ofSize: 15, weight: .medium)
        placeholder.textColor = ViewerBackground.current.placeholderText
        placeholder.alignment = .center
        placeholder.translatesAutoresizingMaskIntoConstraints = false

        addSubview(scrollView)
        addSubview(placeholder)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

            placeholder.centerXAnchor.constraint(equalTo: centerXAnchor),
            placeholder.centerYAnchor.constraint(equalTo: centerYAnchor),
            placeholder.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -40)
        ])
    }

    private func observeMagnification() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(liveMagnificationEnded(_:)),
            name: NSScrollView.didEndLiveMagnifyNotification,
            object: scrollView
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(scrollFrameChanged(_:)),
            name: NSView.frameDidChangeNotification,
            object: scrollView
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(backgroundChanged(_:)),
            name: ViewerBackground.didChangeNotification,
            object: nil
        )
    }

    @objc private func backgroundChanged(_ notification: Notification) {
        applyBackground(ViewerBackground.current)
    }

    /// 背景切换后同时刷新画布、裁剪视图与空状态文字，避免缩放时露出旧底色。
    func applyBackground(_ background: ViewerBackground) {
        scrollView.backgroundColor = background.canvas
        (scrollView.contentView as? CenteringClipView)?.backgroundColor = background.canvas
        placeholder.textColor = background.placeholderText
    }

    @objc private func liveMagnificationEnded(_ notification: Notification) {
        mode = .manual
        notifyZoom()
    }

    @objc private func scrollFrameChanged(_ notification: Notification) {
        if mode == .fit { applyFit() }
    }

    // MARK: - 图像

    func setImage(_ image: NSImage?) {
        guard let image = image, image.size.width > 0, image.size.height > 0 else {
            clear()
            return
        }
        imageView.image = image
        imageView.setFrameSize(image.size)
        focusOverlay.frame = NSRect(origin: .zero, size: image.size)
        focusOverlay.magnification = scrollView.magnification
        cropOverlay.frame = NSRect(origin: .zero, size: image.size)
        cropOverlay.magnification = scrollView.magnification
        placeholder.isHidden = true
        if mode == .fit { applyFit() }
        notifyZoom()
    }

    func clear() {
        imageView.image = nil
        imageView.setFrameSize(.zero)
        focusOverlay.frame = .zero
        cropOverlay.frame = .zero
        placeholder.isHidden = false
        notifyZoom()
    }

    /// 1.8.3：显示 / 关闭拍照对焦点的绿框（坐标为已应用方向后的归一化矩形）。
    var focusBoxes: [FocusBox] {
        get { focusOverlay.boxes }
        set { focusOverlay.boxes = newValue }
    }

    var debugFocusOverlayText: String { focusOverlay.debugDescriptionText() }

    // MARK: - 裁剪模式（1.8.5）

    /// 裁剪模式：开启时禁用滚轮缩放 / 拖拽平移，把鼠标交给选区叠加层。
    var cropEnabled: Bool {
        get { cropOverlay.isInteractive }
        set {
            cropOverlay.isInteractive = newValue
            wheelZoomEnabled = !newValue
            refreshCursorRects()
            cropOverlay.magnification = scrollView.magnification
            if !newValue { cropOverlay.clear() }
        }
    }

    var cropSelection: CropRect {
        get { cropOverlay.selection }
        set { cropOverlay.apply(newValue) }
    }

    /// 原始照片（方向 + 旋转烘焙后）的像素尺寸，用于选区上的尺寸标签。
    var cropSourcePixelSize: CGSize? {
        get { cropOverlay.sourcePixelSize }
        set { cropOverlay.sourcePixelSize = newValue }
    }

    var debugCropOverlayText: String { cropOverlay.debugDescriptionText() }
    /// 诊断用：叠加层是否已有有效画布（图片解码完成后才非零）。
    var debugCropOverlaySize: CGSize { cropOverlay.bounds.size }

    func debugSimulateCropDrag(start: CGPoint, end: CGPoint) -> CropRect {
        cropOverlay.debugSimulateDrag(start: start, end: end)
    }

    /// 归一化坐标的一段真实鼠标链路（移动 / 缩放把手诊断）。
    func debugSimulateCropGesture(start: CGPoint, end: CGPoint) -> CropRect {
        let size = cropOverlay.bounds.size
        return cropOverlay.debugSimulateViewDrag(
            start: CGPoint(x: start.x * size.width, y: start.y * size.height),
            end: CGPoint(x: end.x * size.width, y: end.y * size.height))
    }

    // MARK: - 缩放

    func zoomIn() {
        mode = .manual
        setMagnification(scrollView.magnification * 1.25)
    }

    func zoomOut() {
        mode = .manual
        setMagnification(scrollView.magnification / 1.25)
    }

    func fit() {
        mode = .fit
        applyFit()
        notifyZoom()
    }

    func actualSize() {
        mode = .manual
        setMagnification(1.0)
    }

    private func setMagnification(_ value: CGFloat) {
        guard imageView.image != nil else { return }
        let clamped = min(max(value, scrollView.minMagnification), scrollView.maxMagnification)
        scrollView.magnification = clamped
        refreshCursorRects()
        notifyZoom()
    }

    /// 滚轮单步倍率：鼠标滚轮 deltaY 大、触控板连续小 deltaY，系数分别收敛避免跳变。
    /// 纯函数，供自检核验边界。
    static func wheelZoomFactor(deltaY: CGFloat, precise: Bool) -> CGFloat {
        let rate: CGFloat = precise ? 0.015 : 0.08
        return min(max(CGFloat(exp(Double(deltaY) * Double(rate))), 0.85), 1.18)
    }

    /// 拖拽位移换算成裁剪视图 bounds 原点的位移（非翻转坐标系）。
    static func panOrigin(_ origin: NSPoint, windowDelta delta: NSPoint) -> NSPoint {
        NSPoint(x: origin.x - delta.x, y: origin.y - delta.y)
    }

    /// 鼠标滚轮缩放：以指针位置为锚点，放大后该点下方的图像内容保持不动。
    /// 返回 true 表示事件已被消费，不再交给 NSScrollView 做滚动。
    private func zoom(with event: NSEvent) -> Bool {
        guard wheelZoomEnabled, imageView.image != nil else { return false }
        // 触控板双指滚动保留原生平移（捏合仍由 AppKit 放大）；按住 ⌥ 时双指滚动才缩放。
        if event.hasPreciseScrollingDeltas && !event.modifierFlags.contains(.option) { return false }
        let delta = event.deltaY
        guard abs(delta) > 0.0001 else { return false }
        let factor = ImageViewer.wheelZoomFactor(deltaY: delta,
                                                 precise: event.hasPreciseScrollingDeltas)
        let target = min(max(scrollView.magnification * factor,
                             scrollView.minMagnification), scrollView.maxMagnification)
        guard abs(target - scrollView.magnification) > 0.00005 else { return true }
        mode = .manual
        let anchor = scrollView.contentView.convert(event.locationInWindow, from: nil)
        scrollView.setMagnification(target, centeredAt: anchor)
        refreshCursorRects()
        notifyZoom()
        return true
    }

    /// 只有放大到超出「适合窗口」时才有可平移的余量。
    private var isPannable: Bool {
        guard !cropEnabled else { return false }
        guard let image = imageView.image, image.size.width > 0, image.size.height > 0 else { return false }
        let visible = scrollView.contentSize
        guard visible.width > 10, visible.height > 10 else { return false }
        let fitRatio = min(visible.width / image.size.width, visible.height / image.size.height)
        return scrollView.magnification > fitRatio * 1.002
    }

    private func refreshCursorRects() {
        window?.invalidateCursorRects(for: imageView)
    }

    /// 并排对比时把另一侧的缩放倍率同步过来。
    /// 不触发 onZoomChanged，避免两个视图互相通知形成回环。
    func applyExternalMagnification(_ value: CGFloat) {
        guard imageView.image != nil else { return }
        let clamped = min(max(value, scrollView.minMagnification), scrollView.maxMagnification)
        guard abs(scrollView.magnification - clamped) > 0.0005 else { return }
        mode = .manual
        scrollView.magnification = clamped
        refreshCursorRects()
    }

    private func applyFit() {
        guard let image = imageView.image,
              image.size.width > 0, image.size.height > 0 else { return }
        let visible = scrollView.contentSize
        guard visible.width > 10, visible.height > 10 else { return }
        let ratio = min(visible.width / image.size.width, visible.height / image.size.height)
        let clamped = min(max(ratio, scrollView.minMagnification), 4.0)
        if abs(scrollView.magnification - clamped) > 0.0005 {
            isApplyingFit = true
            scrollView.magnification = clamped
            isApplyingFit = false
            refreshCursorRects()
        }
    }

    override func layout() {
        super.layout()
        if mode == .fit && !isApplyingFit {
            applyFit()
        }
        focusOverlay.magnification = scrollView.magnification
        cropOverlay.magnification = scrollView.magnification
    }

    private func notifyZoom() {
        focusOverlay.magnification = scrollView.magnification
        cropOverlay.magnification = scrollView.magnification
        onZoomChanged?(scrollView.magnification)
    }

    // MARK: - 自动化诊断（合成真实 NSEvent，验证滚轮与拖拽链路）

    /// 用 CGEvent 造一个滚轮事件送进自定义 NSScrollView，返回缩放后的倍率。
    func debugSimulateWheel(deltaY: Int32) -> CGFloat {
        let cg = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                         wheel1: deltaY, wheel2: 0, wheel3: 0)
        if let cg, let event = NSEvent(cgEvent: cg) {
            scrollView.scrollWheel(with: event)
        }
        return scrollView.magnification
    }

    /// 造一组左键按下 / 拖动 / 抬起事件，返回裁剪视图最终原点。
    func debugSimulatePan(dx: CGFloat, dy: CGFloat) -> NSPoint {
        func mouse(_ type: NSEvent.EventType, _ location: NSPoint, _ number: Int) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                               timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window?.windowNumber ?? 0, context: nil,
                               eventNumber: number, clickCount: 1, pressure: 1)
        }
        if let down = mouse(.leftMouseDown, .zero, 1) { imageView.mouseDown(with: down) }
        if let drag = mouse(.leftMouseDragged, NSPoint(x: dx, y: dy), 2) {
            imageView.mouseDragged(with: drag)
        }
        if let up = mouse(.leftMouseUp, NSPoint(x: dx, y: dy), 3) { imageView.mouseUp(with: up) }
        return scrollView.contentView.bounds.origin
    }

    var debugMagnification: CGFloat { scrollView.magnification }
    var debugClipOrigin: NSPoint { scrollView.contentView.bounds.origin }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }
}

/// 把滚轮事件转成以指针为锚点的缩放；没有图片 / 关闭滚轮缩放时退回原生滚动。
private final class ZoomScrollView: NSScrollView {
    var onWheelZoom: ((NSEvent) -> Bool)?

    override func scrollWheel(with event: NSEvent) {
        if onWheelZoom?(event) == true { return }
        super.scrollWheel(with: event)
    }
}

/// 放大后按住图片拖动即可平移查看，光标给出张开 / 握拳手的提示。
private final class PannableImageView: NSImageView {
    var canPan: (() -> Bool)?

    private var lastWindowPoint: NSPoint?
    private var cursorPushed = false

    override func mouseDown(with event: NSEvent) {
        guard image != nil, canPan?() == true, enclosingScrollView?.contentView != nil else {
            super.mouseDown(with: event)
            return
        }
        lastWindowPoint = event.locationInWindow
        NSCursor.closedHand.push()
        cursorPushed = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let last = lastWindowPoint, let clip = enclosingScrollView?.contentView else {
            super.mouseDragged(with: event)
            return
        }
        let point = event.locationInWindow
        let origin = ImageViewer.panOrigin(clip.bounds.origin,
                                           windowDelta: NSPoint(x: point.x - last.x,
                                                                y: point.y - last.y))
        let constrained = clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size))
        clip.scroll(to: constrained.origin)
        lastWindowPoint = point
    }

    override func mouseUp(with event: NSEvent) {
        if cursorPushed { NSCursor.pop() }
        cursorPushed = false
        lastWindowPoint = nil
        super.mouseUp(with: event)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: canPan?() == true ? .openHand : .arrow)
    }
}

/// Apple 官方示例做法：文档视图小于可视区时保持居中，而不是贴在左下角。
private final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let document = documentView else { return rect }
        let documentFrame = document.frame
        if rect.size.width >= documentFrame.size.width {
            rect.origin.x = (documentFrame.size.width - rect.size.width) / 2
        }
        if rect.size.height >= documentFrame.size.height {
            rect.origin.y = (documentFrame.size.height - rect.size.height) / 2
        }
        return rect
    }
}
