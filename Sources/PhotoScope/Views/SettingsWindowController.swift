import AppKit

/// 「设置…」面板（⌘,）：界面风格 + 高德 API Key / 安全密钥。
///
/// 1.8 之前 Key 在地图窗口顶部输入并显示，容易在截图 / 演示时泄露，也不符合「设置」
/// 的心智模型；现在集中到本面板，地图窗口只读值用于生成 HTML，界面不展示密钥。
/// 布局固定尺寸（不参与缩放），避免窄窗口把输入框挤没。
final class SettingsWindowController: NSWindowController {

    /// 其它面板（如地图的状态条）请求打开设置时用通知，避免互相持有控制器。
    static let openRequestNotification = Notification.Name("PhotoScope.openSettingsRequested")

    static func requestOpen() {
        NotificationCenter.default.post(name: openRequestNotification, object: nil)
    }

    private let styleSegment = NSSegmentedControl()
    private let keyField = NSTextField()
    private let secretVisibleField = NSTextField()
    private let secretHiddenField = NSSecureTextField()
    private let showSecretCheckbox = NSButton(checkboxWithTitle: "显示", target: nil, action: nil)
    private let statusLabel = NSTextField(labelWithString: "")

    private let panelWidth: CGFloat = 540
    private let panelHeight: CGFloat = 470
    private let margin: CGFloat = 24
    private let fieldX: CGFloat = 112

    convenience init() {
        let panel = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 470),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        panel.title = "设置"
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.center()
        self.init(window: panel)
        setupViews()
        reload()
    }

    private func setupViews() {
        guard let content = window?.contentView else { return }

        section("界面风格", y: 424)

        styleSegment.segmentStyle = .texturedRounded
        styleSegment.trackingMode = .selectOne
        styleSegment.segmentCount = 2
        styleSegment.setLabel("深色风格", forSegment: 0)
        styleSegment.setLabel("浅色风格", forSegment: 1)
        styleSegment.setWidth(110, forSegment: 0)
        styleSegment.setWidth(110, forSegment: 1)
        styleSegment.frame = NSRect(x: margin, y: 388, width: 222, height: 28)
        styleSegment.target = self
        styleSegment.action = #selector(styleChanged(_:))
        content.addSubview(styleSegment)

        label("切换会应用到整个应用：目录树、工具栏、状态栏、缩略图与各独立面板。",
              x: margin, y: 350, w: panelWidth - margin * 2, h: 30,
              size: 11, color: .secondaryLabelColor, wrapping: true, to: content)

        separator(y: 338, in: content)
        section("高德地图 API（底图服务）", y: 308)

        label("API Key", x: margin, y: 278, w: 84, h: 20,
              size: 12, color: .labelColor, to: content)
        configure(field: keyField, placeholder: "高德「Web端 (JS API)」Key")
        keyField.frame = NSRect(x: fieldX, y: 276, width: 404, height: 24)
        content.addSubview(keyField)

        label("安全密钥", x: margin, y: 242, w: 84, h: 20,
              size: 12, color: .labelColor, to: content)
        configure(field: secretVisibleField, placeholder: "jscode（2021-12-02 后申请的 Key 必填）")
        configure(field: secretHiddenField, placeholder: "jscode（2021-12-02 后申请的 Key 必填）")
        secretVisibleField.frame = NSRect(x: fieldX, y: 240, width: 316, height: 24)
        secretHiddenField.frame = secretVisibleField.frame
        content.addSubview(secretVisibleField)
        content.addSubview(secretHiddenField)

        showSecretCheckbox.font = NSFont.systemFont(ofSize: 11)
        showSecretCheckbox.frame = NSRect(x: 440, y: 242, width: 76, height: 20)
        showSecretCheckbox.target = self
        showSecretCheckbox.action = #selector(showSecretToggled(_:))
        showSecretCheckbox.toolTip = "勾选后明文显示安全密钥，方便核对"
        content.addSubview(showSecretCheckbox)

        let save = NSButton(title: "保存", target: self, action: #selector(saveCredentials(_:)))
        save.bezelStyle = .rounded
        save.font = NSFont.systemFont(ofSize: 12)
        save.frame = NSRect(x: fieldX, y: 200, width: 84, height: 28)
        save.keyEquivalent = "\r"
        content.addSubview(save)

        statusLabel.font = NSFont.systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.frame = NSRect(x: 208, y: 207, width: 308, height: 18)
        content.addSubview(statusLabel)

        label("申请入口：高德开放平台 lbs.amap.com → 控制台 → 应用管理 → 添加 Key，"
              + "服务平台选「Web端 (JS API)」，同页可查看「安全密钥 jscode」。\n"
              + "若 Key 启用了域名白名单，请放行 photoscope.local 或留空白名单。\n"
              + "Key 与安全密钥只保存在本机，不会写入源码或随程序分发，也不会显示在地图窗口。",
              x: margin, y: 96, w: panelWidth - margin * 2, h: 92,
              size: 11, color: .secondaryLabelColor, wrapping: true, to: content)

        separator(y: 84, in: content)
        let close = NSButton(title: "关闭", target: self, action: #selector(closePanel(_:)))
        close.bezelStyle = .rounded
        close.font = NSFont.systemFont(ofSize: 12)
        close.frame = NSRect(x: 436, y: 20, width: 80, height: 28)
        content.addSubview(close)

        NotificationCenter.default.addObserver(
            self, selector: #selector(appearanceChanged(_:)),
            name: ViewerBackground.didChangeNotification, object: nil)
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    /// 每次打开都从偏好重新读值，避免显示过期内容。
    func reload() {
        styleSegment.selectedSegment = ViewerBackground.current == .dark ? 0 : 1
        keyField.stringValue = AMapCredentials.key
        secretVisibleField.stringValue = AMapCredentials.secret
        secretHiddenField.stringValue = AMapCredentials.secret
        showSecretCheckbox.state = .on            // 设置面板默认明文「输入并显示」
        syncSecretVisibility()
        statusLabel.stringValue = "当前状态：\(AMapCredentials.statusText)"
    }

    override func showWindow(_ sender: Any?) {
        reload()
        super.showWindow(sender)
    }

    private func configure(field: NSTextField, placeholder: String) {
        field.font = NSFont.systemFont(ofSize: 12)
        field.placeholderString = placeholder
        field.lineBreakMode = .byTruncatingHead
        field.target = self
        field.action = #selector(saveCredentials(_:))
    }

    private func syncSecretVisibility() {
        let visible = showSecretCheckbox.state == .on
        if visible {
            secretVisibleField.stringValue = secretHiddenField.stringValue
        } else {
            secretHiddenField.stringValue = secretVisibleField.stringValue
        }
        secretVisibleField.isHidden = !visible
        secretHiddenField.isHidden = visible
    }

    private func section(_ title: String, y: CGFloat) {
        guard let content = window?.contentView else { return }
        label(title, x: margin, y: y, w: panelWidth - margin * 2, h: 20,
              size: 13, color: .labelColor, bold: true, to: content)
    }

    private func label(_ text: String, x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat,
                       size: CGFloat, color: NSColor, bold: Bool = false,
                       wrapping: Bool = false, to parent: NSView) {
        let field = NSTextField(labelWithString: text)
        field.font = bold ? NSFont.boldSystemFont(ofSize: size) : NSFont.systemFont(ofSize: size)
        field.textColor = color
        field.frame = NSRect(x: x, y: y, width: w, height: h)
        if wrapping {
            field.lineBreakMode = .byWordWrapping
            field.maximumNumberOfLines = 6
            field.cell?.wraps = true
            field.cell?.isScrollable = false
        }
        parent.addSubview(field)
    }

    private func separator(y: CGFloat, in parent: NSView) {
        let line = NSBox(frame: NSRect(x: margin, y: y, width: panelWidth - margin * 2, height: 1))
        line.boxType = .separator
        parent.addSubview(line)
    }

    // MARK: - 动作

    @objc private func styleChanged(_ sender: Any?) {
        let selected: ViewerBackground = styleSegment.selectedSegment == 0 ? .dark : .gray
        if selected != ViewerBackground.current { ViewerBackground.current = selected }
    }

    @objc private func appearanceChanged(_ notification: Notification) {
        styleSegment.selectedSegment = ViewerBackground.current == .dark ? 0 : 1
    }

    @objc private func showSecretToggled(_ sender: Any?) {
        syncSecretVisibility()
    }

    @objc private func saveCredentials(_ sender: Any?) {
        syncSecretVisibility()
        AMapCredentials.save(key: keyField.stringValue,
                             secret: showSecretCheckbox.state == .on
                                ? secretVisibleField.stringValue : secretHiddenField.stringValue)
        statusLabel.stringValue = "已保存 · 当前状态：\(AMapCredentials.statusText)（地图窗口已自动刷新）"
    }

    @objc private func closePanel(_ sender: Any?) {
        window?.close()
    }
}
