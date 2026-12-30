import AppKit

/// 图片文字识别结果浮窗：文本可直接选中 / ⌘C 复制，也可一键复制全部或所选。
final class OCRWindowController: NSWindowController {

    private let textView = NSTextView()
    private let scrollView = NSScrollView()
    private let stateLabel = NSTextField(labelWithString: "")
    private let copyAllButton = NSButton(title: "复制全部", target: nil, action: nil)
    private let copySelectionButton = NSButton(title: "复制所选", target: nil, action: nil)

    private(set) var currentText = ""

    convenience init() {
        let panel = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 420),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered, defer: false
        )
        panel.title = "图片文字识别"
        panel.minSize = NSSize(width: 380, height: 280)
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.setFrameAutosaveName("PhotoScope.OCRPanel")
        self.init(window: panel)
        setupViews()
    }

    private func setupViews() {
        guard let content = window?.contentView else { return }

        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.font = NSFont.systemFont(ofSize: 13)
        textView.textColor = .labelColor
        textView.backgroundColor = .textBackgroundColor
        textView.textContainerInset = NSSize(width: 12, height: 12)
        textView.autoresizingMask = [.width, .height]

        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        stateLabel.font = NSFont.systemFont(ofSize: 11)
        stateLabel.textColor = .secondaryLabelColor
        stateLabel.lineBreakMode = .byTruncatingMiddle
        stateLabel.translatesAutoresizingMaskIntoConstraints = false

        for button in [copyAllButton, copySelectionButton] {
            button.bezelStyle = .rounded
            button.font = NSFont.systemFont(ofSize: 12)
            button.target = self
            button.translatesAutoresizingMaskIntoConstraints = false
        }
        copyAllButton.action = #selector(copyAll(_:))
        copySelectionButton.action = #selector(copySelected(_:))
        copyAllButton.keyEquivalent = "\r"

        content.addSubview(scrollView)
        content.addSubview(stateLabel)
        content.addSubview(copySelectionButton)
        content.addSubview(copyAllButton)

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: content.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: stateLabel.topAnchor, constant: -8),

            stateLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            stateLabel.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
            stateLabel.trailingAnchor.constraint(lessThanOrEqualTo: copySelectionButton.leadingAnchor, constant: -10),

            copySelectionButton.trailingAnchor.constraint(equalTo: copyAllButton.leadingAnchor, constant: -8),
            copySelectionButton.centerYAnchor.constraint(equalTo: copyAllButton.centerYAnchor),
            copyAllButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            copyAllButton.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10)
        ])
    }

    /// - Parameter scope: "全图" 或 "裁剪选区"，写进标题与状态栏。
    func show(result: OCRResult, fileName: String, scope: String) {
        currentText = result.text
        textView.string = result.text.isEmpty ? "（没有识别到文字）" : result.text
        window?.title = "图片文字识别 — \(fileName)"
        let base = "\(scope) · \(result.summary) · \(Int(result.pixelSize.width))×\(Int(result.pixelSize.height)) px"
        stateLabel.stringValue = base
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        // 打开即全选：⌘C 就能直接复制，不必先点按钮。
        if !result.text.isEmpty { textView.selectAll(nil) }
    }

    func showMessage(_ message: String) {
        currentText = ""
        textView.string = message
        stateLabel.stringValue = "识别未完成"
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    @objc func copyAll(_ sender: Any?) {
        copy(currentText.isEmpty ? textView.string : currentText)
    }

    @objc func copySelected(_ sender: Any?) {
        let range = textView.selectedRange()
        let source = currentText.isEmpty ? textView.string : currentText
        let text: String = range.length > 0
            ? (source as NSString).substring(with: range)
            : source
        copy(text)
    }

    private func copy(_ text: String) {
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        stateLabel.stringValue = "已复制 \(text.count) 个字符到剪贴板"
    }

    var debugText: String { currentText }
    var debugState: String { stateLabel.stringValue }
    var isVisible: Bool { window?.isVisible ?? false }
}
