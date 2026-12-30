import AppKit

/// 「保存裁剪」面板的格式 / 质量选项：PNG 无损或 JPG（可调质量并保留 EXIF）。
final class CropSaveAccessoryView: NSView {

    let qualityView = JPEGQualityAccessoryView(quality: JPEGExporter.preferredQuality)
    var onFormatChanged: ((CropFormat) -> Void)?

    private let formatLabel = NSTextField(labelWithString: "格式：")
    private let formatPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let hint = NSTextField(labelWithString: "")
    private let pngHint = NSTextField(labelWithString: "PNG 为无损压缩，不设质量；同样尽量保留 EXIF / GPS。")

    var format: CropFormat {
        get { CropFormat.allCases.indices.contains(formatPopup.indexOfSelectedItem)
              ? CropFormat.allCases[formatPopup.indexOfSelectedItem] : .jpg }
        set {
            let index = CropFormat.allCases.firstIndex(of: newValue) ?? 0
            formatPopup.selectItem(at: index)
            sync()
        }
    }

    var quality: Double { qualityView.quality }

    convenience init() {
        self.init(frame: NSRect(x: 0, y: 0, width: 440, height: 112))
        setupViews()
        format = .jpg
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setupViews() {
        formatLabel.font = NSFont.systemFont(ofSize: 11)
        formatLabel.textColor = .labelColor
        formatLabel.frame = NSRect(x: 2, y: 84, width: 44, height: 20)
        addSubview(formatLabel)

        formatPopup.addItems(withTitles: CropFormat.allCases.map(\.title))
        formatPopup.font = NSFont.systemFont(ofSize: 11)
        formatPopup.frame = NSRect(x: 48, y: 80, width: 100, height: 26)
        formatPopup.target = self
        formatPopup.action = #selector(formatChanged(_:))
        addSubview(formatPopup)

        hint.font = NSFont.systemFont(ofSize: 10)
        hint.textColor = .secondaryLabelColor
        hint.frame = NSRect(x: 158, y: 84, width: 280, height: 18)
        addSubview(hint)

        qualityView.frame.origin = NSPoint(x: 0, y: 4)
        addSubview(qualityView)

        pngHint.font = NSFont.systemFont(ofSize: 10)
        pngHint.textColor = .secondaryLabelColor
        pngHint.frame = NSRect(x: 2, y: 26, width: 436, height: 20)
        addSubview(pngHint)
    }

    @objc private func formatChanged(_ sender: Any?) {
        sync()
        onFormatChanged?(format)
    }

    private func sync() {
        let isJPG = format == .jpg
        qualityView.isHidden = !isJPG
        pngHint.isHidden = isJPG
        hint.stringValue = isJPG
            ? "JPG 会迁移原始 EXIF / GPS，尺寸与方向按裁剪结果重写"
            : "PNG 无损，选区按原图像素导出"
    }
}
