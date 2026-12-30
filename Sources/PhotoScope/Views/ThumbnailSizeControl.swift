import AppKit

/// 状态栏右侧的「缩略图」尺寸滑杆，仅在「全部照片列表」视图显示。
///
/// 样式按参考截图：小号标签 + 绿色已填充轨道的横向滑杆，无刻度、无数值框，
/// 当前像素值放在 toolTip 与状态提示里，不占用状态栏宽度。
final class ThumbnailSizeControl: NSView {

    var onChange: ((GridThumbnailSize) -> Void)?

    private let label = NSTextField(labelWithString: "缩略图")
    private let slider = NSSlider(frame: .zero)

    /// 绿色轨道填充色，深色 / 浅色外观下都清晰。
    static let trackTint = NSColor(calibratedRed: 0.10, green: 0.78, blue: 0.36, alpha: 1)

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 184, height: 24))
        setupViews()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setupViews() {
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = NSFont.systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        label.alignment = .right
        label.toolTip = "拖动调整「全部照片列表」中缩略图的显示大小"
        addSubview(label)

        slider.translatesAutoresizingMaskIntoConstraints = false
        slider.sliderType = .linear
        slider.minValue = Double(GridThumbnailSize.minWidth)
        slider.maxValue = Double(GridThumbnailSize.maxWidth)
        slider.doubleValue = Double(GridThumbnailSize.current.width)
        slider.numberOfTickMarks = 0
        slider.allowsTickMarkValuesOnly = false
        // 连续拖动即时反馈；PhotoGridView 只重排可见单元，不重新解码缩图。
        slider.isContinuous = true
        slider.controlSize = .small
        slider.trackFillColor = Self.trackTint
        slider.target = self
        slider.action = #selector(sliderChanged(_:))
        slider.toolTip = "缩略图大小（96–320 px）"
        addSubview(slider)

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor),
            label.widthAnchor.constraint(equalToConstant: 44),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            slider.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 8),
            slider.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            slider.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        refreshToolTip()
    }

    func setSize(_ size: GridThumbnailSize) {
        if abs(slider.doubleValue - Double(size.width)) > 0.5 {
            slider.doubleValue = Double(size.width)
        }
        refreshToolTip()
    }

    var currentSize: GridThumbnailSize { GridThumbnailSize(width: CGFloat(slider.doubleValue)) }

    /// 自检 / 诊断用：滑杆范围与当前值。
    var sliderRange: (min: Double, max: Double) { (slider.minValue, slider.maxValue) }
    var sliderValue: Double { slider.doubleValue }

    private func refreshToolTip() {
        slider.toolTip = currentSize.statusText + "（拖动调整，偏好会记住）"
    }

    @objc private func sliderChanged(_ sender: NSSlider) {
        let size = currentSize
        refreshToolTip()
        onChange?(size)
    }

    /// 自动化诊断：模拟拖动滑杆到指定像素值。
    func debugSet(width: CGFloat) {
        slider.doubleValue = Double(GridThumbnailSize.clamped(width))
        sliderChanged(slider)
    }
}
