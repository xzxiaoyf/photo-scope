import AppKit
import CoreGraphics
import UniformTypeIdentifiers

private enum ToolbarID {
    static let open = "ps.open"
    static let previous = "ps.previous"
    static let next = "ps.next"
    static let zoomOut = "ps.zoomOut"
    static let zoomIn = "ps.zoomIn"
    static let fit = "ps.fit"
    static let actual = "ps.actual"
    static let info = "ps.info"
    static let map = "ps.map"
    static let directoryMap = "ps.directoryMap"
    static let save = "ps.save"
    static let gpsWriter = "ps.gpsWriter"
}

/// 主窗口：左侧目录树 / 右上（单张大图、全部照片网格、并排双图）/ 右下缩略图条 / 顶部工具栏。
///
/// 代码按「服务层（Services）+ 视图层（Views）+ 控制器」划分，
/// 后续新增功能（幻灯片、批量导出、排序、评分、关键字检索等）只需在工具栏与控制器挂新入口。
final class MainWindowController: NSWindowController,
                                  NSToolbarDelegate,
                                  NSSplitViewDelegate,
                                  DirectoryTreeViewDelegate {

    // MARK: - 视图

    private let splitView = NSSplitView()
    private let treeView = DirectoryTreeView()
    private let viewerContainer = NSView()
    private let imageViewer = ImageViewer()
    private let videoView = VideoPlayerView()
    private let gridView = PhotoGridView()
    private let compareView = CompareView()
    private let stripView = ThumbnailStrip()
    private let statusLabel = NSTextField(labelWithString: "请选择左侧目录")
    private let zoomLabel = NSTextField(labelWithString: "")
    private let statusBarView = NSView()
    /// 1.8.2 网格缩略图大小滑杆（仅「全部照片列表」显示）。
    private let sizeControl = ThumbnailSizeControl()

    private var toolbarButtons: [String: NSButton] = [:]
    private var viewModeControl: ViewModeControl?
    private var backgroundButton: NSButton?
    private var settingsButton: NSButton?
    /// 1.8.3 拍照对焦点开关（标题栏右侧，不挤占已经很满的工具栏）。
    private var focusButton: NSButton?
    /// 1.8.4 照片初选与复位（同样挂标题栏，避免工具栏溢出）。
    private var cullingButton: NSButton?
    private var resetCullingButton: NSButton?
    /// 1.8.5 任意裁剪（开关 / 保存）与图片文字识别。
    private var cropButton: NSButton?
    private var saveCropButton: NSButton?
    private var ocrButton: NSButton?
    private var ocrController: OCRWindowController?
    private var infoController: MetadataWindowController?
    private var mapController: MapWindowController?
    private var gpsWriterController: GPSWriterWindowController?
    private var settingsController: SettingsWindowController?
    private var keyMonitor: Any?
    /// 自动化诊断：把保存面板中的质量控件渲染到指定 PNG 路径
    var qualityDumpPath: String?

    // MARK: - 状态

    private var items: [MediaItem] = []
    private var currentIndex: Int = -1
    private var currentDirectory: URL?
    private var currentMetadata: PhotoMetadata?

    /// 右上区域当前显示方式（偏好记忆）。
    private var viewMode: ViewMode = .single
    /// 并排对比：左右两侧对应的照片下标与当前活动侧。
    private var compareLeft: Int?
    private var compareRight: Int?
    private var compareActive: CompareSide = .left

    private var scanToken = UUID()
    private var imageToken = UUID()
    private var metadataToken = UUID()
    private var sortToken = UUID()
    private var mapScanToken = UUID()
    /// 1.8.3 对焦点读取的异步 token 与当前照片的解析结果。
    private var focusToken = UUID()
    private var focusInfo: FocusInfo?
    private var focusEnabled = FocusSettings.isEnabled
    /// 1.8.4 初选分析的异步 token 与进度状态。
    private var cullingToken = UUID()
    private var cullingBusy = false
    /// 1.8.5 裁剪保存 / OCR 的异步 token 与忙状态。
    private var cropSaveBusy = false
    private var ocrToken = UUID()
    private var ocrBusy = false
    /// 最近一次右键/菜单操作的提示，附加在状态栏末尾。
    private var statusNote: String?
    /// Finder「打开方式」传入单个文件时，等目录扫描完成后定位到它。
    /// 同时记录所属目录，避免用户随后点了别的目录时把选中项串过去。
    private var pendingSelection: (directory: URL, file: URL)?

    private let lastDirectoryKey = "PhotoScope.lastDirectory"

    private var currentItem: MediaItem? {
        items.indices.contains(currentIndex) ? items[currentIndex] : nil
    }

    /// 「显示」菜单里裁剪模式项的勾选状态。
    var isCropModeActive: Bool { imageViewer.cropEnabled }

    // MARK: - 初始化

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "PhotoScope — 照片查看器"
        window.minSize = NSSize(width: 940, height: 620)
        window.center()
        window.setFrameAutosaveName("PhotoScope.MainWindow")
        super.init(window: window)
        setupLayout()
        setupToolbar()
        setupInteractions()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func windowDidLoad() {
        super.windowDidLoad()
        splitView.setPosition(250, ofDividerAt: 0)
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        // NSSplitView 只有在窗口完成布局之后才能正确设置分隔线位置
        DispatchQueue.main.async { [weak self] in
            self?.splitView.setPosition(250, ofDividerAt: 0)
            self?.splitView.layoutSubtreeIfNeeded()
        }
    }

    deinit {
        if let monitor = keyMonitor { NSEvent.removeMonitor(monitor) }
    }

    // MARK: - 布局

    private func setupLayout() {
        guard let content = window?.contentView else { return }

        splitView.isVertical = true
        splitView.dividerStyle = .thin
        splitView.delegate = self
        splitView.translatesAutoresizingMaskIntoConstraints = false

        let leftPane = NSView()
        leftPane.translatesAutoresizingMaskIntoConstraints = false
        let rightPane = NSView()
        rightPane.translatesAutoresizingMaskIntoConstraints = false
        splitView.addArrangedSubview(leftPane)
        splitView.addArrangedSubview(rightPane)

        content.addSubview(splitView)
        NSLayoutConstraint.activate([
            splitView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            splitView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            splitView.topAnchor.constraint(equalTo: content.topAnchor),
            splitView.bottomAnchor.constraint(equalTo: content.bottomAnchor)
        ])

        // 左侧：目录树
        treeView.translatesAutoresizingMaskIntoConstraints = false
        leftPane.addSubview(treeView)
        pin(treeView, to: leftPane)

        // 右侧：大图 / 状态栏 / 缩略图条
        viewerContainer.translatesAutoresizingMaskIntoConstraints = false
        imageViewer.translatesAutoresizingMaskIntoConstraints = false
        videoView.translatesAutoresizingMaskIntoConstraints = false
        gridView.translatesAutoresizingMaskIntoConstraints = false
        compareView.translatesAutoresizingMaskIntoConstraints = false
        viewerContainer.addSubview(imageViewer)
        viewerContainer.addSubview(videoView)
        viewerContainer.addSubview(gridView)
        viewerContainer.addSubview(compareView)
        pin(imageViewer, to: viewerContainer)
        pin(videoView, to: viewerContainer)
        pin(gridView, to: viewerContainer)
        pin(compareView, to: viewerContainer)
        videoView.isHidden = true
        gridView.isHidden = true
        compareView.isHidden = true

        let statusBar = statusBarView
        statusBar.translatesAutoresizingMaskIntoConstraints = false
        statusBar.wantsLayer = true
        statusBar.layer?.backgroundColor = ViewerBackground.current.windowBackground.cgColor

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = NSFont.systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingMiddle
        zoomLabel.translatesAutoresizingMaskIntoConstraints = false
        zoomLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        zoomLabel.textColor = .secondaryLabelColor
        zoomLabel.alignment = .right
        statusBar.addSubview(statusLabel)
        statusBar.addSubview(zoomLabel)
        sizeControl.translatesAutoresizingMaskIntoConstraints = false
        sizeControl.isHidden = true
        statusBar.addSubview(sizeControl)

        stripView.translatesAutoresizingMaskIntoConstraints = false
        rightPane.addSubview(viewerContainer)
        rightPane.addSubview(statusBar)
        rightPane.addSubview(stripView)

        NSLayoutConstraint.activate([
            viewerContainer.leadingAnchor.constraint(equalTo: rightPane.leadingAnchor),
            viewerContainer.trailingAnchor.constraint(equalTo: rightPane.trailingAnchor),
            viewerContainer.topAnchor.constraint(equalTo: rightPane.topAnchor),
            viewerContainer.bottomAnchor.constraint(equalTo: statusBar.topAnchor),

            statusBar.leadingAnchor.constraint(equalTo: rightPane.leadingAnchor),
            statusBar.trailingAnchor.constraint(equalTo: rightPane.trailingAnchor),
            statusBar.heightAnchor.constraint(equalToConstant: 26),
            statusBar.bottomAnchor.constraint(equalTo: stripView.topAnchor),

            statusLabel.leadingAnchor.constraint(equalTo: statusBar.leadingAnchor, constant: 10),
            statusLabel.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: sizeControl.leadingAnchor, constant: -8),
            sizeControl.trailingAnchor.constraint(equalTo: zoomLabel.leadingAnchor, constant: -10),
            sizeControl.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),
            sizeControl.widthAnchor.constraint(equalToConstant: 184),
            sizeControl.heightAnchor.constraint(equalToConstant: 24),
            zoomLabel.trailingAnchor.constraint(equalTo: statusBar.trailingAnchor, constant: -10),
            zoomLabel.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),
            zoomLabel.widthAnchor.constraint(equalToConstant: 70),

            stripView.leadingAnchor.constraint(equalTo: rightPane.leadingAnchor),
            stripView.trailingAnchor.constraint(equalTo: rightPane.trailingAnchor),
            stripView.bottomAnchor.constraint(equalTo: rightPane.bottomAnchor),
            stripView.heightAnchor.constraint(equalToConstant: 132)
        ])
    }

    private func pin(_ view: NSView, to container: NSView) {
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            view.topAnchor.constraint(equalTo: container.topAnchor),
            view.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
    }

    // MARK: - 工具栏

    private func setupToolbar() {
        let toolbar = NSToolbar(identifier: NSToolbar.Identifier("PhotoScope.MainToolbar"))
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = false
        toolbar.sizeMode = .regular
        window?.toolbar = toolbar

        // 三段切换控件挂在标题栏右侧：不占用工具栏宽度，窗口较窄时也不会被收进溢出菜单。
        let control = ViewModeControl(selected: viewMode)
        control.onChange = { [weak self] mode in self?.applyViewMode(mode, persist: true) }
        viewModeControl = control
        let holder = NSView(frame: NSRect(x: 0, y: 0, width: 382, height: 28))
        holder.addSubview(control)
        control.frame.origin = NSPoint(x: 2, y: 1)

        // 对焦点开关：绿框显示 / 关闭，与风格、设置入口一起放在标题栏右侧。
        let focus = NSButton(frame: NSRect(x: 110, y: 2, width: 30, height: 26))
        focus.image = NSImage(systemSymbolName: "viewfinder.circle",
                              accessibilityDescription: "显示拍照对焦点")
        focus.imagePosition = .imageOnly
        focus.isBordered = false
        focus.target = self
        focus.action = #selector(toggleFocusPoints(_:))
        holder.addSubview(focus)
        focusButton = focus

        // 界面风格切换与设置入口和视图模式一起放在标题栏右侧，不占用工具栏宽度。
        let bgButton = NSButton(frame: NSRect(x: 144, y: 2, width: 30, height: 26))
        bgButton.image = NSImage(systemSymbolName: ViewerBackground.current.iconName,
                                 accessibilityDescription: "切换深色 / 浅色风格")
        bgButton.imagePosition = .imageOnly
        bgButton.isBordered = false
        bgButton.target = self
        bgButton.action = #selector(toggleBackground(_:))
        holder.addSubview(bgButton)
        backgroundButton = bgButton

        let gear = NSButton(frame: NSRect(x: 176, y: 2, width: 30, height: 26))
        gear.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: "设置")
        gear.imagePosition = .imageOnly
        gear.isBordered = false
        gear.target = self
        gear.action = #selector(showSettings(_:))
        gear.toolTip = "设置…（⌘,）：界面风格与高德 API Key"
        holder.addSubview(gear)
        settingsButton = gear

        // 1.8.4 照片初选（硬门槛剔除 + 连拍分组）与复位：复位只清本机索引，不动原文件。
        let culling = NSButton(frame: NSRect(x: 212, y: 2, width: 30, height: 26))
        culling.image = NSImage(systemSymbolName: "checkmark.seal",
                                accessibilityDescription: "照片初选")
        culling.imagePosition = .imageOnly
        culling.isBordered = false
        culling.target = self
        culling.action = #selector(runPhotoCulling(_:))
        culling.toolTip = "照片初选：硬门槛剔除 + 连拍分组选代表（⌥⌘K）"
        holder.addSubview(culling)
        cullingButton = culling

        let reset = NSButton(frame: NSRect(x: 246, y: 2, width: 30, height: 26))
        reset.image = NSImage(systemSymbolName: "arrow.counterclockwise.circle",
                              accessibilityDescription: "复位评星信息")
        reset.imagePosition = .imageOnly
        reset.isBordered = false
        reset.target = self
        reset.action = #selector(resetPhotoCulling(_:))
        reset.toolTip = "复位：清除本目录全部照片的初选 / 评星信息，恢复原始"
        holder.addSubview(reset)
        resetCullingButton = reset

        // 1.8.5 任意裁剪：开关 → 拖拽选区 → 保存为 PNG / JPG（JPG 带原始 EXIF）。
        let crop = NSButton(frame: NSRect(x: 280, y: 2, width: 30, height: 26))
        crop.image = NSImage(systemSymbolName: "crop", accessibilityDescription: "任意裁剪")
        crop.imagePosition = .imageOnly
        crop.isBordered = false
        crop.target = self
        crop.action = #selector(toggleCropMode(_:))
        holder.addSubview(crop)
        cropButton = crop

        let saveCrop = NSButton(frame: NSRect(x: 314, y: 2, width: 30, height: 26))
        saveCrop.image = NSImage(systemSymbolName: "square.and.arrow.down.on.square",
                                 accessibilityDescription: "保存裁剪")
        saveCrop.imagePosition = .imageOnly
        saveCrop.isBordered = false
        saveCrop.target = self
        saveCrop.action = #selector(saveCrop(_:))
        holder.addSubview(saveCrop)
        saveCropButton = saveCrop

        let ocr = NSButton(frame: NSRect(x: 348, y: 2, width: 30, height: 26))
        ocr.image = NSImage(systemSymbolName: "text.viewfinder",
                            accessibilityDescription: "识别图片文字")
        ocr.imagePosition = .imageOnly
        ocr.isBordered = false
        ocr.target = self
        ocr.action = #selector(recognizeText(_:))
        ocr.toolTip = "识别图片文字：可选中并复制；裁剪模式下只识别选区（⌥⌘T）"
        holder.addSubview(ocr)
        ocrButton = ocr

        updateBackgroundButton()
        updateFocusButton()
        updateCullingButtons()
        updateCropButtons()

        let accessory = NSTitlebarAccessoryViewController()
        accessory.view = holder
        accessory.layoutAttribute = .right
        window?.addTitlebarAccessoryViewController(accessory)

        NotificationCenter.default.addObserver(
            self, selector: #selector(appearanceChanged(_:)),
            name: ViewerBackground.didChangeNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(settingsRequested(_:)),
            name: SettingsWindowController.openRequestNotification, object: nil)
    }

    @objc private func settingsRequested(_ notification: Notification) {
        showSettings(nil)
    }

    /// 风格切换后刷新手工设置的静态 CGColor（动态 NSColor 由 AppKit 自行更新）。
    @objc private func appearanceChanged(_ notification: Notification) {
        statusBarView.layer?.backgroundColor = ViewerBackground.current.windowBackground.cgColor
        viewModeControl?.refreshAppearance()
        updateBackgroundButton()
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [
            NSToolbarItem.Identifier(ToolbarID.open),
            NSToolbarItem.Identifier(ToolbarID.previous),
            NSToolbarItem.Identifier(ToolbarID.next),
            .flexibleSpace,
            NSToolbarItem.Identifier(ToolbarID.zoomOut),
            NSToolbarItem.Identifier(ToolbarID.zoomIn),
            NSToolbarItem.Identifier(ToolbarID.fit),
            NSToolbarItem.Identifier(ToolbarID.actual),
            NSToolbarItem.Identifier(ToolbarID.info),
            NSToolbarItem.Identifier(ToolbarID.map),
            NSToolbarItem.Identifier(ToolbarID.directoryMap),
            NSToolbarItem.Identifier(ToolbarID.save),
            NSToolbarItem.Identifier(ToolbarID.gpsWriter)
        ]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar,
                 itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let id = itemIdentifier.rawValue
        let specs: [String: (String, String, Selector)] = [
            ToolbarID.open: ("打开文件夹", "folder", #selector(openFolder(_:))),
            ToolbarID.previous: ("上一张", "chevron.left", #selector(previousPhoto(_:))),
            ToolbarID.next: ("下一张", "chevron.right", #selector(nextPhoto(_:))),
            ToolbarID.zoomOut: ("缩小", "minus.magnifyingglass", #selector(zoomOut(_:))),
            ToolbarID.zoomIn: ("放大", "plus.magnifyingglass", #selector(zoomIn(_:))),
            ToolbarID.fit: ("适合窗口", "arrow.down.right.and.arrow.up.left", #selector(fitToWindow(_:))),
            ToolbarID.actual: ("实际大小", "1.circle", #selector(actualSize(_:))),
            ToolbarID.info: ("信息", "info.circle", #selector(toggleInfo(_:))),
            ToolbarID.map: ("地图位置", "mappin.circle", #selector(showMap(_:))),
            ToolbarID.directoryMap: ("目录坐标", "map", #selector(showDirectoryMap(_:))),
            ToolbarID.save: ("另存为 JPG", "square.and.arrow.down", #selector(saveAsJPEG(_:))),
            ToolbarID.gpsWriter: ("轨迹写入 GPS", "location.circle", #selector(showGPSWriter(_:)))
        ]
        guard let spec = specs[id] else { return nil }

        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        // 按钮本身只放图标，中文名称由 NSToolbarItem.label 显示在图标下方。
        // 这样窄窗口也不会把「另存为 JPG」等按钮挤进溢出菜单。
        let button = NSButton(title: "", target: self, action: spec.2)
        button.image = NSImage(systemSymbolName: spec.1, accessibilityDescription: spec.0)
        button.imagePosition = .imageOnly
        button.bezelStyle = .rounded
        button.toolTip = spec.0
        button.sizeToFit()
        var size = button.frame.size
        size.width = max(30, size.width + 8)
        size.height = max(26, size.height)
        button.setFrameSize(size)

        item.view = button
        item.label = spec.0
        item.paletteLabel = spec.0
        item.toolTip = spec.0

        toolbarButtons[id] = button
        return item
    }

    // MARK: - 交互绑定

    private func setupInteractions() {
        treeView.delegate = self
        sizeControl.onChange = { size in GridThumbnailSize.current = size }
        sizeControl.setSize(GridThumbnailSize.current)
        NotificationCenter.default.addObserver(
            self, selector: #selector(gridSizeChanged(_:)),
            name: GridThumbnailSize.didChangeNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(cullingDidChange(_:)),
            name: CullingStore.didChangeNotification, object: nil)
        stripView.onSelect = { [weak self] index in
            self?.select(index: index)
        }
        stripView.onContextAction = { [weak self] action, indexes in
            self?.handleContextAction(action, indexes: indexes)
        }
        gridView.onSelect = { [weak self] index in
            self?.select(index: index)
        }
        gridView.onActivate = { [weak self] index in
            guard let self else { return }
            self.select(index: index)
            self.applyViewMode(.single, persist: true)
        }
        gridView.onContextAction = { [weak self] action, indexes in
            self?.handleContextAction(action, indexes: indexes)
        }
        imageViewer.onZoomChanged = { [weak self] magnification in
            guard let self, self.viewMode == .single else { return }
            self.zoomLabel.stringValue = String(format: "%.0f%%", magnification * 100)
        }
        imageViewer.onCropChanged = { [weak self] _ in
            self?.updateCropButtons()
            self?.updateStatus()
        }
        compareView.onZoomChanged = { [weak self] magnification in
            guard let self, self.viewMode == .compare else { return }
            self.zoomLabel.stringValue = String(format: "%.0f%%", magnification * 100)
        }
        compareView.onActiveSideChanged = { [weak self] side in
            guard let self else { return }
            self.compareActive = side
            let index = side == .left ? self.compareLeft : self.compareRight
            if let index { self.select(index: index) }
            self.statusNote = side == .left ? "当前编辑：左侧 A" : "当前编辑：右侧 B"
            self.updateStatus()
        }

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self, self.window?.isKeyWindow == true else { return event }
            // 滑杆获得焦点时把 ←/→ 留给系统调节数值，不要切成上一张/下一张。
            if self.window?.firstResponder is NSTextView
                || self.window?.firstResponder is NSSlider { return event }
            switch event.keyCode {
            case 53: // Esc：退出裁剪模式
                if self.imageViewer.cropEnabled {
                    self.setCropMode(false)
                    return nil
                }
                return event
            case 36: // Return：裁剪模式下直接保存选区
                if self.imageViewer.cropEnabled, !self.imageViewer.cropSelection.isEmpty {
                    self.saveCrop(nil)
                    return nil
                }
                return event
            case 123: // ←
                self.previousPhoto(nil)
                return nil
            case 124: // →
                self.nextPhoto(nil)
                return nil
            default:
                return event
            }
        }

        applyViewMode(ViewMode.current, persist: false)
        updateSaveToolTip()
        restoreLastDirectory()
    }

    private func restoreLastDirectory() {
        // --dir 由 AppDelegate 在启动后统一处理，这里再恢复一次会产生并发扫描竞态。
        guard !CommandLine.arguments.contains("--dir") else { return }
        guard let path = UserDefaults.standard.string(forKey: lastDirectoryKey) else { return }
        let url = URL(fileURLWithPath: path)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
              isDirectory.boolValue else { return }
        treeView.addRoot(url: url, select: true)
    }

    // MARK: - 目录与列表

    func openDirectory(_ url: URL) {
        UserDefaults.standard.set(url.path, forKey: lastDirectoryKey)
        treeView.addRoot(url: url, select: true)
    }

    /// Finder「打开方式」/ 双击把目录或单个媒体文件交给本程序时调用。
    /// - Returns: 路径可用并已受理时返回 true；AppDelegate 据此回复 Launch Services。
    @discardableResult
    func revealFromFinder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              let request = OpenFileRouter.request(for: url, isDirectory: isDirectory.boolValue) else {
            return false
        }
        pendingSelection = request.selectedFile.map { (request.directory, $0) }
        openDirectory(request.directory)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        return true
    }

    func directoryTree(_ tree: DirectoryTreeView, didSelectDirectory url: URL) {
        currentDirectory = url
        UserDefaults.standard.set(url.path, forKey: lastDirectoryKey)
        reloadMedia()
    }

    func directoryTree(_ tree: DirectoryTreeView, didChangeRecursive flag: Bool) {
        reloadMedia()
    }

    private func reloadMedia() {
        guard let directory = currentDirectory else { return }
        let token = UUID()
        scanToken = token
        statusLabel.stringValue = "正在读取「\(directory.lastPathComponent)」…"

        // 仅当本次扫描的目录与 Finder 打开的文件所属目录一致时，才应用定位。
        let pendingFile: URL? = {
            guard let pending = pendingSelection,
                  pending.directory.standardizedFileURL == directory.standardizedFileURL else { return nil }
            return pending.file
        }()

        let recursive = treeView.isRecursive
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let found = MediaScanner.scan(directory: directory, recursive: recursive)
            // 目录加载即按用户记住的排序偏好排列（拍摄时间/型号/镜头需要读 EXIF）。
            MediaSortIndex.shared.sorted(found, options: MediaSortOptions.current) { [weak self] sorted in
                guard let self = self, self.scanToken == token,
                      self.currentDirectory?.standardizedFileURL == directory.standardizedFileURL else { return }
                self.pendingSelection = nil
                self.items = sorted
                self.stripView.reload(items: sorted)
                self.reloadAuxiliaryData()

                var index = sorted.isEmpty ? -1 : 0
                var note = "排序：\(MediaSortOptions.current.summary)"
                if let target = pendingFile {
                    if let found = sorted.firstIndex(where: { $0.url.standardizedFileURL == target }) {
                        index = found
                    } else {
                        note += " · 未列出「\(target.lastPathComponent)」"
                    }
                }
                self.select(index: index)
                self.updateToolbarState()
                self.updateCullingButtons()
                self.statusNote = note
                self.updateStatus()
            }
        }
    }

    // MARK: - 选中与加载

    private func select(index: Int) {
        statusNote = nil
        // 换照片时收起裁剪选区，避免把上一张的框带到新照片上。
        if imageViewer.cropEnabled { setCropMode(false) }
        guard index >= 0, index < items.count else {
            currentIndex = -1
            currentMetadata = nil
            imageToken = UUID()
            metadataToken = UUID()
            focusToken = UUID()
            focusInfo = nil
            imageViewer.focusBoxes = []
            stripView.select(index: -1)
            presentCurrentImage(for: nil)
            infoController?.update(with: nil, fileName: nil)
            updateToolbarState()
            updateStatus()
            return
        }

        currentIndex = index
        currentMetadata = nil
        focusInfo = nil
        let item = items[index]
        stripView.select(index: index)
        presentCurrentImage(for: item)
        loadMetadata(for: item)
        if focusEnabled, viewMode == .single, !item.isVideo {
            loadFocusPoints(for: item, notifyIfMissing: false)
        } else {
            focusToken = UUID()
            imageViewer.focusBoxes = []
        }
        updateToolbarState()
        updateStatus()
    }

    /// 按当前视图模式显示选中的照片：单张大图 / 网格选中 / 并排活动侧。
    private func presentCurrentImage(for item: MediaItem?) {
        let imageLoad = UUID()
        imageToken = imageLoad

        switch viewMode {
        case .single:
            gridView.isHidden = true
            compareView.isHidden = true
            guard let item else {
                imageViewer.clear()
                imageViewer.isHidden = false
                videoView.stop()
                videoView.isHidden = true
                zoomLabel.stringValue = ""
                return
            }
            if item.isVideo {
                imageViewer.clear()
                imageViewer.isHidden = true
                videoView.isHidden = false
                videoView.load(url: item.url)
                zoomLabel.stringValue = "—"
            } else {
                videoView.stop()
                videoView.isHidden = true
                imageViewer.isHidden = false
                imageViewer.clear()
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    let image = ImageDecoder.displayNSImage(url: item.url)
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.imageToken == imageLoad else { return }
                        self.imageViewer.setImage(image)
                        self.applyFocusBoxes()
                        self.zoomLabel.stringValue = String(format: "%.0f%%",
                                                            self.imageViewer.magnification * 100)
                    }
                }
            }

        case .grid:
            imageViewer.clear()
            imageViewer.isHidden = true
            videoView.stop()
            videoView.isHidden = true
            compareView.isHidden = true
            gridView.isHidden = false
            gridView.select(index: currentIndex)
            zoomLabel.stringValue = ""

        case .compare:
            imageViewer.clear()
            imageViewer.isHidden = true
            videoView.stop()
            videoView.isHidden = true
            gridView.isHidden = true
            compareView.isHidden = false
            if item != nil { assignActiveSide(index: currentIndex) }
            refreshCompare()
        }
    }

    private func loadMetadata(for item: MediaItem) {
        let metadataLoad = UUID()
        metadataToken = metadataLoad
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let metadata = MetadataReader.read(item)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.metadataToken == metadataLoad else { return }
                self.currentMetadata = metadata
                self.infoController?.update(with: metadata, fileName: item.name)
                self.updateToolbarState()
                self.updateStatus()
            }
        }
    }

    /// 切换显示方式。persist = false 用于启动恢复 / 自动化诊断，不改动用户偏好。
    func applyViewMode(_ mode: ViewMode, persist: Bool) {
        if mode != .single, imageViewer.cropEnabled { setCropMode(false) }
        viewMode = mode
        if persist { ViewMode.current = mode }
        viewModeControl?.setSelected(mode)
        sizeControl.isHidden = (mode != .grid)

        if mode == .grid {
            gridView.reload(items: items)
        }
        if mode == .compare {
            let pair = CompareView.defaultPair(current: currentIndex, count: items.count)
            compareLeft = pair.left
            compareRight = pair.right
            compareActive = .left
            compareView.clear()
        }
        presentCurrentImage(for: currentItem)
        applyFocusBoxes()
        updateToolbarState()
        updateStatus()
        NSLog("PhotoScope view mode -> %@", mode.rawValue)
    }

    /// 目录扫描 / 排序 / 删除后，网格与对比视图的数据必须同步重建。
    private func reloadAuxiliaryData() {
        gridView.reload(items: items)
        let pair = CompareView.defaultPair(current: currentIndex, count: items.count)
        compareLeft = pair.left
        compareRight = pair.right
        compareActive = .left
        compareView.clear()
    }

    private func assignActiveSide(index: Int) {
        if compareActive == .left { compareLeft = index } else { compareRight = index }
    }

    private func refreshCompare() {
        compareView.show(items: items, left: compareLeft, right: compareRight, active: compareActive)
        zoomLabel.stringValue = String(format: "%.0f%%", compareView.magnification * 100)
    }

    /// 自动化验证用：按文件名选中一张照片。
    func selectItem(named name: String) {
        if let index = items.firstIndex(where: { $0.name == name }) {
            select(index: index)
        }
    }

    private func updateToolbarState() {
        let hasItem = currentItem != nil
        let isImage = currentItem.map { !$0.isVideo } ?? false
        let hasGPS = currentMetadata?.gps != nil

        setEnabled(ToolbarID.previous, currentIndex > 0)
        setEnabled(ToolbarID.next, currentIndex >= 0 && currentIndex + 1 < items.count)
        // 网格模式没有大图，缩放按钮无意义；并排模式对两侧同时生效。
        let canZoom = viewMode != .grid && isImage
        setEnabled(ToolbarID.zoomIn, canZoom)
        setEnabled(ToolbarID.zoomOut, canZoom)
        setEnabled(ToolbarID.fit, canZoom)
        setEnabled(ToolbarID.actual, canZoom)
        setEnabled(ToolbarID.info, hasItem)
        setEnabled(ToolbarID.map, hasGPS)
        setEnabled(ToolbarID.directoryMap, !items.isEmpty)
        setEnabled(ToolbarID.save, hasItem)

        let infoVisible = infoController?.window?.isVisible ?? false
        toolbarButtons[ToolbarID.info]?.contentTintColor = infoVisible ? .controlAccentColor : nil
        toolbarButtons[ToolbarID.map]?.contentTintColor = hasGPS ? .controlAccentColor : nil
        updateFocusButton()
        updateCropButtons()
        updateSaveToolTip()
    }

    private func setEnabled(_ id: String, _ enabled: Bool) {
        toolbarButtons[id]?.isEnabled = enabled
    }

    private func updateStatus() {
        guard let item = currentItem else {
            statusLabel.stringValue = currentDirectory == nil
                ? "请选择左侧目录"
                : "该目录下没有可浏览的照片或视频"
            zoomLabel.stringValue = ""
            return
        }
        var parts: [String] = [
            item.name,
            "\(currentIndex + 1)/\(items.count)",
            MetadataReader.byteString(item.byteCount)
        ]
        if let size = currentMetadata?.pixelSize {
            parts.append("\(Int(size.width))×\(Int(size.height))")
        }
        if item.isVideo { parts.append("视频") }
        let turns = RotationStore.quarterTurns(for: item.url)
        if turns != 0 { parts.append("旋转 \(turns * 90)°") }
        switch viewMode {
        case .grid:
            parts.append("全部照片列表 · \(items.count) 张")
        case .single:
            break
        case .compare:
            let left = compareLeft.flatMap { items.indices.contains($0) ? items[$0].name : nil } ?? "—"
            let right = compareRight.flatMap { items.indices.contains($0) ? items[$0].name : nil } ?? "—"
            let active = compareActive == .left ? "A" : "B"
            parts.append("\(active) 侧编辑中 · A \(left) ↔ B \(right)")
        }
        if focusEnabled, let info = focusInfo, viewMode == .single {
            parts.append("对焦点：\(info.summary)")
        }
        if let record = CullingStore.record(for: item.url) {
            parts.append("本张：\(record.verdict.title)"
                         + (record.isRepresentative ? " · 组代表" : ""))
        }
        if imageViewer.cropEnabled, viewMode == .single {
            if imageViewer.cropSelection.isEmpty {
                parts.append("裁剪模式：拖拽画框 · Esc 退出")
            } else {
                parts.append(imageViewer.cropSelection.summary(pixelSize: imageViewer.cropSourcePixelSize))
                parts.append("⏎ 保存裁剪")
            }
        }
        if ocrBusy { parts.append("正在识别文字…") }
        if cropSaveBusy { parts.append("正在保存裁剪…") }
        if let note = statusNote { parts.append(note) }
        statusLabel.stringValue = parts.joined(separator: "   •   ")
    }

    // MARK: - 缩略图右键菜单：旋转 / 删除 / 排序

    private func handleContextAction(_ action: ThumbnailContextAction, indexes: [Int]) {
        let valid = Array(Set(indexes)).sorted().filter { items.indices.contains($0) }
        switch action {
        case .rotateClockwise: rotate(1, indexes: valid)
        case .rotateCounterClockwise: rotate(-1, indexes: valid)
        case .resetRotation: clearRotation(indexes: valid)
        case .delete: deleteItems(at: valid)
        case .revealInFinder: revealInFinder(valid)
        case .copyPath: copyPaths(valid)
        case .saveAsJPEG: saveAsJPEG(nil)
        case .sort(let key, let order): changeSort(key: key, order: order)
        case .resetSort: changeSort(key: .fileName, order: .ascending)
        }
    }

    /// 旋转为「非破坏性覆盖」：只写本机偏好，显示 / 缩略图 / JPG 导出统一叠加。
    private func rotate(_ delta: Int, indexes: [Int]) {
        let imageIndexes = indexes.filter { !items[$0].isVideo }
        guard !imageIndexes.isEmpty else { return }
        for index in imageIndexes {
            let url = items[index].url
            RotationStore.add(delta, for: url)
            ThumbnailCache.shared.invalidate(url)
        }
        stripView.refresh(indexes: imageIndexes)
        gridView.refresh(indexes: imageIndexes)
        if viewMode == .compare {
            for side in CompareSide.allCases {
                if let index = compareView.index(for: side), imageIndexes.contains(index) {
                    compareView.reload(side: side)
                }
            }
        }
        if imageIndexes.contains(currentIndex) { select(index: currentIndex) }
        statusNote = delta > 0
            ? "已顺时针旋转 \(imageIndexes.count) 张（原文件未改动）"
            : "已逆时针旋转 \(imageIndexes.count) 张（原文件未改动）"
        updateStatus()
    }

    private func clearRotation(indexes: [Int]) {
        guard !indexes.isEmpty else { return }
        for index in indexes {
            let url = items[index].url
            RotationStore.reset(for: url)
            ThumbnailCache.shared.invalidate(url)
        }
        stripView.refresh(indexes: indexes)
        gridView.refresh(indexes: indexes)
        if viewMode == .compare {
            for side in CompareSide.allCases {
                if let index = compareView.index(for: side), indexes.contains(index) {
                    compareView.reload(side: side)
                }
            }
        }
        if indexes.contains(currentIndex) { select(index: currentIndex) }
        statusNote = "已恢复 \(indexes.count) 张照片的原始方向"
        updateStatus()
    }

    /// 删除走系统废纸篓（可恢复），不做不可撤销的 rm。
    private func deleteItems(at indexes: [Int]) {
        let targets = indexes.compactMap { items.indices.contains($0) ? items[$0] : nil }
        guard !targets.isEmpty, let window = window else { return }
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = targets.count == 1
            ? "将「\(targets[0].name)」移到废纸篓？"
            : "将 \(targets.count) 个文件移到废纸篓？"
        alert.informativeText = "文件不会被永久删除，可从废纸篓恢复；这些照片的旋转设置也会一并清除。"
        alert.addButton(withTitle: "移到废纸篓")
        alert.addButton(withTitle: "取消")
        let anchor = indexes.min() ?? 0
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.performTrash(targets, anchor: anchor)
        }
    }

    private func performTrash(_ targets: [MediaItem], anchor: Int) {
        var removed = Set<URL>()
        var failures: [String] = []
        for item in targets {
            do {
                var resulting: NSURL?
                try FileManager.default.trashItem(at: item.url, resultingItemURL: &resulting)
                let standardized = item.url.standardizedFileURL
                removed.insert(standardized)
                ThumbnailCache.shared.invalidate(item.url)
                MediaSortIndex.shared.invalidate(item.url)
            } catch {
                failures.append("\(item.name)：\(error.localizedDescription)")
            }
        }
        let purged = targets.filter { removed.contains($0.url.standardizedFileURL) }.map(\.url)
        RotationStore.purge(purged)
        CullingStore.purge(purged)
        guard !removed.isEmpty else {
            showWarning("未能移到废纸篓", failures.joined(separator: "\n"))
            return
        }

        let remaining = items.filter { !removed.contains($0.url.standardizedFileURL) }
        items = remaining
        stripView.reload(items: remaining)
        reloadAuxiliaryData()
        let next = remaining.isEmpty ? -1 : min(max(0, anchor), remaining.count - 1)
        select(index: next)
        updateToolbarState()
        statusNote = "已移到废纸篓 \(removed.count) 个文件"
        updateStatus()
        if !failures.isEmpty {
            showWarning("部分文件未能移到废纸篓", failures.joined(separator: "\n"))
        }
    }

    private func revealInFinder(_ indexes: [Int]) {
        let urls = indexes.map { items[$0].url }
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    private func copyPaths(_ indexes: [Int]) {
        let paths = indexes.map { items[$0].url.path }
        guard !paths.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(paths.joined(separator: "\n"), forType: .string)
        statusNote = "已复制 \(paths.count) 个文件路径"
        updateStatus()
    }

    // MARK: - 排序

    private func changeSort(key: MediaSortKey?, order: MediaSortOrder?) {
        var options = MediaSortOptions.current
        if let key = key { options.key = key }
        if let order = order { options.order = order }
        MediaSortOptions.current = options
        applySort()
    }

    /// 排序后按文件 URL 找回当前照片，避免「排完序大图变成另一张」。
    private func applySort() {
        guard items.count > 1 else {
            statusNote = "排序：\(MediaSortOptions.current.summary)"
            updateStatus()
            return
        }
        let token = UUID()
        sortToken = token
        let anchorURL = currentItem?.url
        let options = MediaSortOptions.current
        statusLabel.stringValue = "正在按「\(options.summary)」排序…"
        MediaSortIndex.shared.sorted(items, options: options) { [weak self] sorted in
            guard let self = self, self.sortToken == token else { return }
            self.items = sorted
            self.stripView.reload(items: sorted)
            self.reloadAuxiliaryData()
            let index = anchorURL.flatMap { url in sorted.firstIndex { $0.url == url } }
                ?? (sorted.isEmpty ? -1 : 0)
            self.select(index: index)
            self.updateToolbarState()
            self.statusNote = "排序：\(options.summary)"
            self.updateStatus()
        }
    }

    private func showWarning(_ title: String, _ detail: String) {
        showNotice(title, detail, style: .warning)
    }

    private func showNotice(_ title: String, _ detail: String, style: NSAlert.Style) {
        let alert = NSAlert()
        alert.alertStyle = style
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "好")
        guard let window = window else { return }
        alert.beginSheetModal(for: window)
    }

    // MARK: - 拍照对焦点（1.8.3）

    /// 标题栏按钮 / 「显示」菜单 / ⌥⌘F：显示或关闭绿框对焦点。
    @objc func toggleFocusPoints(_ sender: Any?) {
        if focusEnabled {
            focusEnabled = false
            FocusSettings.isEnabled = false
            focusToken = UUID()
            focusInfo = nil
            imageViewer.focusBoxes = []
            statusNote = "已关闭对焦点显示"
            updateFocusButton()
            updateStatus()
            return
        }
        guard viewMode == .single, let item = currentItem, !item.isVideo else {
            showNotice("仅在大图显示时可用", "请先切到「单张大图」并选中一张照片，再打开对焦点显示。",
                       style: .informational)
            return
        }
        focusEnabled = true
        FocusSettings.isEnabled = true
        updateFocusButton()
        loadFocusPoints(for: item, notifyIfMissing: true)
    }

    private func loadFocusPoints(for item: MediaItem, notifyIfMissing: Bool) {
        let token = UUID()
        focusToken = token
        statusLabel.stringValue = "正在读取「\(item.name)」的 MakerNote 对焦点…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let info = FocusPointReader.read(item.url)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.focusToken == token, self.focusEnabled else { return }
                self.focusInfo = info
                self.applyFocusBoxes()
                self.updateToolbarState()
                self.updateStatus()
                guard notifyIfMissing else { return }
                if let info {
                    self.statusNote = "显示对焦点：\(info.summary)"
                    self.updateStatus()
                } else {
                    var detail = "「\(item.name)」没有记录可用的对焦点坐标。\n\n"
                        + "常见原因：手机 / 经过编辑导出的照片不含厂商 MakerNote；"
                        + "部分机型只记录对焦点编号而没有坐标；手动对焦或视频也可能不写。"
                    if !ExifTool.isAvailable() {
                        detail += "\n\n另外：未检测到 exiftool，Sony / Canon / Nikon 的私有对焦点数据无法解码，"
                            + "目前只能读取标准 EXIF 的 SubjectArea 主体区域。"
                    }
                    self.showNotice("没有对焦点", detail, style: .informational)
                    self.statusNote = "没有对焦点"
                    self.updateStatus()
                }
            }
        }
    }

    /// 把 MakerNote 的原始坐标按 EXIF 方向与用户追加旋转映射到当前显示的 NSImage。
    private func applyFocusBoxes() {
        guard focusEnabled, viewMode == .single,
              let item = currentItem, !item.isVideo,
              let info = focusInfo else {
            imageViewer.focusBoxes = []
            return
        }
        let mapped = FocusGeometry.boxes(info.boxes,
                                         orientation: ImageDecoder.orientation(for: item.url),
                                         quarterTurns: RotationStore.quarterTurns(for: item.url))
        imageViewer.focusBoxes = mapped
    }

    private func updateFocusButton() {
        let available = viewMode == .single && (currentItem.map { !$0.isVideo } ?? false)
        focusButton?.isEnabled = available
        focusButton?.contentTintColor = focusEnabled
            ? FocusOverlayView.green : .secondaryLabelColor
        focusButton?.toolTip = focusEnabled
            ? "关闭对焦点显示（⌥⌘F）"
            : "显示拍照对焦点，绿框标注（⌥⌘F；需 exiftool 读取 MakerNote）"
    }

    /// 自动化诊断：--dump-focus，打印当前照片的对焦点与绿框几何。
    func debugDumpFocus() {
        let info = focusInfo
        print("FOCUS enabled=\(focusEnabled ? 1 : 0) mode=\(viewMode.rawValue) "
              + "source=\(info?.source ?? "none") boxes=\(info?.boxes.count ?? 0) "
              + "detail=\(info?.detail ?? "none") exiftool=\(ExifTool.isAvailable() ? 1 : 0)")
        print(imageViewer.debugFocusOverlayText)
    }

    /// 自动化诊断：--show-focus，等价于点击标题栏按钮；已开启时仍强制重读并提示。
    func debugShowFocus() {
        if !focusEnabled {
            toggleFocusPoints(nil)
        } else if let item = currentItem {
            loadFocusPoints(for: item, notifyIfMissing: true)
        }
    }

    // MARK: - 照片初选（1.8.4：硬门槛剔除 + 连拍分组选代表）

    /// 标题栏按钮 / 「工具」菜单 / ⌥⌘K：对当前目录跑一次初选。
    @objc func runPhotoCulling(_ sender: Any?) {
        runCulling(notify: true)
    }

    private func runCulling(notify: Bool) {
        guard !cullingBusy else { return }
        guard currentDirectory != nil, !items.isEmpty else {
            showWarning("没有可分析的照片", "请先在左侧选择一个包含照片的目录。")
            return
        }
        let snapshot = items
        let token = UUID()
        cullingToken = token
        cullingBusy = true
        statusLabel.stringValue = "正在初选 \(snapshot.count) 张照片（读取 EXIF + 测量锐度）…"
        updateCullingButtons()

        PhotoCullingAnalyzer.analyze(snapshot, progress: { [weak self] done, total in
            guard let self, self.cullingToken == token else { return }
            self.statusLabel.stringValue = "正在初选… \(done)/\(total)"
        }, completion: { [weak self] summary, records in
            guard let self, self.cullingToken == token else { return }
            CullingStore.merge(records)
            self.cullingBusy = false
            self.updateCullingButtons()
            self.statusNote = summary.text
            self.updateStatus()
            guard notify else { return }
            self.showNotice("照片初选完成",
                            "\(summary.text)\n\n"
                            + "剔除：锐度偏低且批内垫底 / 快门-焦距-ISO 物理风险；"
                            + "精选：连拍组内锐度最高的一张。\n"
                            + "全部结果只记录在本机索引，不改动原文件；"
                            + "点标题栏复位按钮可一键清除本目录的初选 / 评星信息。",
                            style: .informational)
        })
    }

    /// 复位按钮 / 「工具」菜单：清除同目录下全部照片的初选 / 评星信息，恢复原始。
    @objc func resetPhotoCulling(_ sender: Any?) {
        resetCulling(confirm: true)
    }

    private func resetCulling(confirm: Bool) {
        guard let directory = currentDirectory else { return }
        let count = CullingStore.count(in: directory)
        guard count > 0 else {
            if confirm {
                showNotice("没有需要复位的信息",
                           "「\(directory.lastPathComponent)」下没有记录初选 / 评星信息。",
                           style: .informational)
            }
            return
        }
        let finish = { [weak self] in
            let removed = CullingStore.reset(directory: directory)
            self?.cullingToken = UUID()
            self?.cullingBusy = false
            self?.gridView.refreshCullingBadges()
            self?.stripView.refreshCullingBadges()
            self?.updateCullingButtons()
            self?.statusNote = "已复位：清除 \(removed) 张照片的初选 / 评星信息"
            self?.updateStatus()
        }
        guard confirm, let window else { finish(); return }
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "复位本目录的初选 / 评星信息？"
        alert.informativeText = "将清除「\(directory.lastPathComponent)」下 \(count) 张照片的剔除 / 精选标记与连拍分组，恢复原始状态。\n\n"
            + "只清除程序本机记录的信息，不会删除、移动或改写任何照片文件。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "清除信息")
        alert.beginSheetModal(for: window) { response in
            if response == .alertSecondButtonReturn { finish() }
        }
    }

    @objc private func cullingDidChange(_ notification: Notification) {
        gridView.refreshCullingBadges()
        stripView.refreshCullingBadges()
        updateCullingButtons()
        updateStatus()
    }

    private func updateCullingButtons() {
        let usable = currentDirectory != nil && !items.isEmpty
        cullingButton?.isEnabled = usable && !cullingBusy
        cullingButton?.contentTintColor = cullingBusy ? .controlAccentColor : .secondaryLabelColor
        let count = currentDirectory.map { CullingStore.count(in: $0) } ?? 0
        resetCullingButton?.isEnabled = count > 0 && !cullingBusy
        resetCullingButton?.contentTintColor = count > 0 ? .systemOrange : .secondaryLabelColor
        resetCullingButton?.toolTip = count > 0
            ? "复位：清除本目录 \(count) 张照片的初选 / 评星信息，恢复原始"
            : "复位（当前目录没有初选 / 评星信息）"
    }

    // MARK: - 自动化诊断（1.8.4）

    func debugRunCulling() { runCulling(notify: false) }

    func debugResetCulling() { resetCulling(confirm: false) }

    func debugDumpCulling() {
        let summary = CullingStore.summary(for: items)
        let directory = currentDirectory?.path ?? "none"
        print("CULLING dir=\(directory) items=\(items.count) analyzed=\(summary.analyzed) "
              + "rejected=\(summary.rejected) kept=\(summary.kept) pick=\(summary.pick) "
              + "groups=\(summary.groups) unmeasured=\(summary.unmeasured) "
              + "busy=\(cullingBusy ? 1 : 0) store=\(CullingStore.count(in: currentDirectory ?? URL(fileURLWithPath: "/__none__")))")
        for (index, item) in items.enumerated()
        where CullingStore.record(for: item.url)?.verdict == .rejected {
            let record = CullingStore.record(for: item.url)!
            print(String(format: "CULLINGREJECT index=%d name=%@ sharp=%.2f pct=%.2f reasons=%@",
                         index, item.name, record.sharpness, record.percentile,
                         record.reasons.joined(separator: " | ")))
        }
        for item in items.prefix(12) {
            guard let record = CullingStore.record(for: item.url) else {
                print("CULLINGITEM \(item.name) none")
                continue
            }
            print(String(format: "CULLINGITEM %@ verdict=%@ sharp=%.2f pct=%.2f group=%d rep=%d reasons=%@",
                         item.name, record.verdict.rawValue, record.sharpness,
                         record.percentile, record.group, record.isRepresentative ? 1 : 0,
                         record.reasons.joined(separator: " | ")))
        }
    }

    // MARK: - 任意裁剪与图片文字识别（1.8.5）

    /// 标题栏裁剪图标 / 「工具」菜单 / ⌥⌘C：进入或退出裁剪模式。
    @objc func toggleCropMode(_ sender: Any?) {
        setCropMode(!imageViewer.cropEnabled)
    }

    func setCropMode(_ on: Bool) {
        guard on else {
            imageViewer.cropEnabled = false
            statusNote = "已退出裁剪模式"
            updateCropButtons()
            updateStatus()
            return
        }
        guard viewMode == .single, let item = currentItem, !item.isVideo else {
            showNotice("仅在大图显示时可用",
                       "请先切到「单张大图」并选中一张照片，再开启任意裁剪。",
                       style: .informational)
            return
        }
        imageViewer.cropSourcePixelSize = cropSourcePixelSize(for: item)
        imageViewer.cropEnabled = true
        statusNote = "裁剪模式：拖拽画框，⏎ 保存裁剪 / Esc 退出"
        updateCropButtons()
        updateStatus()
    }

    /// 不解码全图，只按 EXIF 方向与用户旋转推导原始像素尺寸（选区上的尺寸标签用）。
    private func cropSourcePixelSize(for item: MediaItem) -> CGSize? {
        guard let raw = ImageDecoder.pixelSize(for: item.url) else { return nil }
        return CropGeometry.orientedPixelSize(
            raw: raw,
            orientation: ImageDecoder.orientation(for: item.url),
            quarterTurns: RotationStore.quarterTurns(for: item.url))
    }

    /// 标题栏保存图标 / 「文件」菜单 / ⏎：把选区另存为 PNG 或 JPG。
    @objc func saveCrop(_ sender: Any?) {
        guard let item = currentItem, let window = window else { return }
        guard viewMode == .single, !item.isVideo else {
            showNotice("仅在大图显示时可用", "请先切到「单张大图」并选中一张照片。",
                       style: .informational)
            return
        }
        let crop = imageViewer.cropSelection
        guard !crop.isEmpty else {
            showNotice("还没有裁剪范围",
                       "先点标题栏裁剪图标（⌥⌘C）进入裁剪模式，再在图片上拖拽出范围。",
                       style: .informational)
            return
        }
        guard !cropSaveBusy else { return }

        let panel = NSSavePanel()
        panel.nameFieldStringValue = CropGeometry.suggestedName(for: item, format: .jpg)
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [.jpeg, .png]
        panel.message = "按原图像素导出选区；JPG 保留原始 EXIF / GPS，PNG 无损"
        let accessory = CropSaveAccessoryView()
        accessory.onFormatChanged = { [weak panel] format in
            guard let panel else { return }
            let base = (panel.nameFieldStringValue as NSString).deletingPathExtension
            panel.nameFieldStringValue = base + "." + format.pathExtension
        }
        panel.accessoryView = accessory
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let destination = panel.url else { return }
            // 以保存面板最终的文件扩展名为准，避免格式弹钮与手动改名不一致。
            let format = CropFormat.from(destination)
            let quality = JPEGExporter.clamped(accessory.quality)
            if format == .jpg { JPEGExporter.preferredQuality = quality }
            self?.performCropExport(item: item, cropRect: crop, format: format,
                                    to: destination, quality: quality)
        }
    }

    /// 导出放在后台线程：全尺寸解码 + 裁剪 + 写元数据都比较耗时。
    private func performCropExport(item: MediaItem, cropRect: CropRect,
                                   format: CropFormat, to destination: URL,
                                   quality: Double) {
        cropSaveBusy = true
        statusLabel.stringValue = "正在保存裁剪（\(format.title)）…"
        updateCropButtons()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let result = try CropExporter.export(item, cropRect: cropRect,
                                                     format: format, to: destination,
                                                     quality: quality)
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.cropSaveBusy = false
                    self.updateCropButtons()
                    let exifNote: String
                    if format == .jpg {
                        exifNote = result.metadataPreserved
                            ? "，已保留 EXIF/GPS（\(result.metadataGroupCount) 组）"
                            : "，元数据写入失败，仅保存图像"
                    } else {
                        exifNote = result.metadataPreserved ? "，已写入 EXIF" : ""
                    }
                    self.statusNote = "已保存裁剪 \(format.title) "
                        + "\(Int(result.pixelSize.width))×\(Int(result.pixelSize.height))"
                        + "\(exifNote)：\(result.url.lastPathComponent)"
                    self.updateStatus()
                }
            } catch {
                DispatchQueue.main.async { [weak self] in
                    self?.cropSaveBusy = false
                    self?.updateCropButtons()
                    self?.showExportError(error)
                }
            }
        }
    }

    /// 标题栏文字图标 / 「工具」菜单 / ⌥⌘T：本机 Vision OCR，结果可一键复制。
    /// 裁剪模式下有选区时只识别选区，否则识别全图。
    @objc func recognizeText(_ sender: Any?) {
        guard let item = currentItem, !item.isVideo else {
            showNotice("没有可识别的照片", "请先选中一张照片；视频不做文字识别。",
                       style: .informational)
            return
        }
        guard !ocrBusy else { return }
        let crop: CropRect? = {
            guard imageViewer.cropEnabled, viewMode == .single,
                  !imageViewer.cropSelection.isEmpty else { return nil }
            return imageViewer.cropSelection
        }()
        let scope = crop == nil ? "全图" : "裁剪选区"
        let token = UUID()
        ocrToken = token
        ocrBusy = true
        statusLabel.stringValue = "正在识别「\(item.name)」的文字（\(scope)）…"
        updateCropButtons()
        updateStatus()

        // 解码放后台；Vision 在 GUI 进程里由后台队列执行会等十几秒（模型初始化与
        // AppKit 主线程争用），主线程同步 perform 反而只需几百毫秒。
        DispatchQueue.global(qos: .userInitiated).async {
            let decoded = ImageDecoder.bounded(url: item.url, maxPixel: OCRReader.maxPixel)?.cgImage
            DispatchQueue.main.async { [weak self] in
                guard let self, self.ocrToken == token else { return }
                self.finishOCR(decoded: decoded, item: item, scope: scope, crop: crop)
            }
        }
    }

    private func finishOCR(decoded: CGImage?, item: MediaItem, scope: String, crop: CropRect?) {
        let outcome: Result<OCRResult, Error>
        do {
            guard let decoded else { throw OCRError.requestFailed("无法解码该照片") }
            outcome = .success(try OCRReader.read(decoded, cropRect: crop))
        } catch {
            outcome = .failure(error)
        }
        ocrBusy = false
        updateCropButtons()
        if ocrController == nil { ocrController = OCRWindowController() }
        switch outcome {
        case .success(let result):
            ocrController?.show(result: result, fileName: item.name, scope: scope)
            statusNote = "文字识别：\(scope) · \(result.summary)"
                + (result.text.isEmpty ? " · 没有识别到文字" : " · 可直接 ⌘C 复制")
        case .failure(let error):
            ocrController?.showMessage("识别失败：\(error.localizedDescription)")
            statusNote = "文字识别失败：\(error.localizedDescription)"
        }
        updateStatus()
    }

    private func updateCropButtons() {
        let canCrop = viewMode == .single && (currentItem.map { !$0.isVideo } ?? false)
        let active = imageViewer.cropEnabled && canCrop
        let hasSelection = active && !imageViewer.cropSelection.isEmpty
        cropButton?.isEnabled = canCrop
        cropButton?.contentTintColor = active ? .controlAccentColor : .secondaryLabelColor
        cropButton?.toolTip = active
            ? "退出裁剪模式（⌥⌘C / Esc）"
            : "任意裁剪：在大图上拖拽选区，另存为 PNG / JPG（⌥⌘C）"
        saveCropButton?.isEnabled = hasSelection && !cropSaveBusy
        saveCropButton?.contentTintColor = hasSelection ? .controlAccentColor : .secondaryLabelColor
        saveCropButton?.toolTip = hasSelection
            ? "保存裁剪选区为 PNG 或 JPG（⏎）；JPG 保留原始 EXIF"
            : "保存裁剪（需先在裁剪模式拖出选区）"
        ocrButton?.isEnabled = (currentItem?.isVideo == false) && !ocrBusy
        ocrButton?.contentTintColor = ocrBusy ? .controlAccentColor : .secondaryLabelColor
        ocrButton?.toolTip = "识别图片文字并可复制（⌥⌘T）"
            + (active ? "；当前只识别裁剪选区" : "")
    }

    // MARK: - 自动化诊断（1.8.5）

    /// 目录扫描 / 排序是异步的；诊断动作等首张照片真正加载出来再执行。
    func debugWhenReady(_ action: @escaping () -> Void, attempt: Int = 0) {
        if currentItem != nil { action(); return }
        guard attempt < 30 else {
            NSLog("PhotoScope debugWhenReady timed out")
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.debugWhenReady(action, attempt: attempt + 1)
        }
    }

    /// 合成拖拽要等图片解码完成（叠加层画布有尺寸），否则命中检测会在零尺寸视图上退化成「画新框」。
    func debugWhenCropReady(_ action: @escaping () -> Void, attempt: Int = 0) {
        if imageViewer.debugCropOverlaySize.width > 1 && imageViewer.debugCropOverlaySize.height > 1 {
            action()
            return
        }
        guard attempt < 40 else {
            NSLog("PhotoScope debugWhenCropReady timed out")
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.debugWhenCropReady(action, attempt: attempt + 1)
        }
    }

    func debugShowCrop() {
        if viewMode != .single { applyViewMode(.single, persist: false) }
        setCropMode(true)
    }

    /// --crop-rect x,y,w,h：直接设置归一化选区，便于无交互导出 / 截图。
    func debugSetCropRect(_ raw: String) {
        let parts = raw.split(separator: ",").compactMap { Double($0) }
        guard parts.count == 4 else {
            NSLog("PhotoScope unknown --crop-rect: %@", raw)
            return
        }
        if !imageViewer.cropEnabled { debugShowCrop() }
        let crop = CropRect(rect: CGRect(x: parts[0], y: parts[1],
                                         width: parts[2], height: parts[3]))
        imageViewer.cropSelection = crop
        updateCropButtons()
        updateStatus()
    }

    /// --crop-gesture x1,y1,x2,y2[;...]：以归一化坐标连续模拟多段拖拽，验证移动 / 缩放。
    func debugCropGesture(_ raw: String) {
        if !imageViewer.cropEnabled { debugShowCrop() }
        for segment in raw.split(separator: ";") {
            let parts = segment.split(separator: ",").compactMap { Double($0) }
            guard parts.count == 4 else { continue }
            let result = imageViewer.debugSimulateCropGesture(
                start: CGPoint(x: parts[0], y: parts[1]),
                end: CGPoint(x: parts[2], y: parts[3]))
            print("CROPGESTURE \(segment) -> \(result.summary())")
        }
        updateCropButtons()
        updateStatus()
    }

    func debugDumpCrop() {
        let crop = imageViewer.cropSelection
        print(String(format: "CROP mode=%d view=%@ selection=%.3f,%.3f,%.3f,%.3f empty=%d source=%.0fx%.0f busy=%d",
                     imageViewer.cropEnabled ? 1 : 0, viewMode.rawValue,
                     crop.rect.minX, crop.rect.minY, crop.rect.width, crop.rect.height,
                     crop.isEmpty ? 1 : 0,
                     imageViewer.cropSourcePixelSize?.width ?? 0,
                     imageViewer.cropSourcePixelSize?.height ?? 0,
                     cropSaveBusy ? 1 : 0))
        print(imageViewer.debugCropOverlayText)
    }

    /// --save-crop <path>：不弹保存面板，直接按路径的扩展名导出当前选区。
    func debugSaveCrop(_ path: String) {
        guard let item = currentItem else { return }
        let url = URL(fileURLWithPath: path)
        performCropExport(item: item, cropRect: imageViewer.cropSelection,
                          format: CropFormat.from(url), to: url,
                          quality: JPEGExporter.preferredQuality)
    }

    func debugShowOCR() { recognizeText(nil) }

    func debugDumpOCR() {
        let text = ocrController?.debugText ?? ""
        print("OCR visible=\(ocrController?.isVisible ?? false ? 1 : 0) busy=\(ocrBusy ? 1 : 0) "
              + "chars=\(text.count) state=\(ocrController?.debugState ?? "none")")
        for line in text.split(separator: "\n").prefix(12) { print("OCRLINE \(line)") }
    }

    // MARK: - 主菜单入口（与右键菜单共用同一套处理）

    @objc func rotateClockwise(_ sender: Any?) { handleContextAction(.rotateClockwise, indexes: [currentIndex]) }
    @objc func rotateCounterClockwise(_ sender: Any?) { handleContextAction(.rotateCounterClockwise, indexes: [currentIndex]) }
    @objc func resetPhotoRotation(_ sender: Any?) { handleContextAction(.resetRotation, indexes: [currentIndex]) }
    @objc func deleteSelectedPhoto(_ sender: Any?) { handleContextAction(.delete, indexes: [currentIndex]) }
    @objc func sortByFileName(_ sender: Any?) { changeSort(key: .fileName, order: nil) }
    @objc func sortByCaptureDate(_ sender: Any?) { changeSort(key: .captureDate, order: nil) }
    @objc func sortByModel(_ sender: Any?) { changeSort(key: .model, order: nil) }
    @objc func sortByLens(_ sender: Any?) { changeSort(key: .lens, order: nil) }
    @objc func sortAscending(_ sender: Any?) { changeSort(key: nil, order: .ascending) }
    @objc func sortDescending(_ sender: Any?) { changeSort(key: nil, order: .descending) }
    @objc func switchToGridView(_ sender: Any?) { applyViewMode(.grid, persist: true) }
    @objc func switchToSingleView(_ sender: Any?) { applyViewMode(.single, persist: true) }
    @objc func switchToCompareView(_ sender: Any?) { applyViewMode(.compare, persist: true) }

    // MARK: - 界面风格（深色 / 浅色）

    @objc func toggleBackground(_ sender: Any?) {
        setBackground(ViewerBackground.current.other)
    }

    @objc func useDarkBackground(_ sender: Any?) { setBackground(.dark) }

    @objc func useGrayBackground(_ sender: Any?) { setBackground(.gray) }

    private func setBackground(_ background: ViewerBackground) {
        guard background != ViewerBackground.current else { return }
        ViewerBackground.current = background
        updateBackgroundButton()
        statusNote = "界面风格：\(background.title)"
        updateStatus()
    }

    /// 自动化诊断：--background dark|gray|light，启动时无交互切换。
    func debugSetBackground(_ raw: String) {
        let normalized = raw == "light" ? "gray" : raw
        guard let background = ViewerBackground(rawValue: normalized) else { return }
        ViewerBackground.current = background
        updateBackgroundButton()
    }

    func debugDumpBackground() {
        let theme = ViewerBackground.current
        print("BACKGROUND mode=\(theme.rawValue) appearance=\(theme.appearance.name.rawValue) "
              + "window=\(hex(theme.windowBackground)) canvas=\(hex(theme.canvas)) "
              + "pane=\(hex(theme.pane)) thumb=\(hex(theme.thumbCell))")
    }

    private func hex(_ color: NSColor) -> String {
        let c = color.usingColorSpace(.deviceRGB) ?? color
        return String(format: "#%02X%02X%02X",
                      Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
    }

    private func updateBackgroundButton() {
        let current = ViewerBackground.current
        backgroundButton?.image = NSImage(systemSymbolName: current.iconName,
                                          accessibilityDescription: "切换深色 / 浅色风格")
        backgroundButton?.contentTintColor = current == .gray
            ? ViewModeControl.accent : .secondaryLabelColor
        backgroundButton?.toolTip = "当前：\(current.title)，点击切换为\(current.other.title)（⌥⌘B）"
    }

    // MARK: - 设置面板

    /// 应用菜单「设置…」⌘, / 标题栏齿轮：界面风格与高德 API Key 统一在这里管理。
    @objc func showSettings(_ sender: Any?) {
        if settingsController == nil { settingsController = SettingsWindowController() }
        settingsController?.showWindow(nil)
        settingsController?.window?.makeKeyAndOrderFront(nil)
    }

    // MARK: - 工具栏 / 菜单动作

    @objc func openFolder(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "打开"
        panel.message = "选择要查看照片的目录"
        guard let window = window else { return }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.openDirectory(url)
        }
    }

    @objc func previousPhoto(_ sender: Any?) {
        guard currentIndex > 0 else { return }
        select(index: currentIndex - 1)
    }

    @objc func nextPhoto(_ sender: Any?) {
        guard currentIndex + 1 < items.count else { return }
        select(index: currentIndex + 1)
    }

    private var canZoomCurrent: Bool {
        guard viewMode != .grid, let item = currentItem else { return false }
        return viewMode == .compare || !item.isVideo
    }

    @objc func zoomIn(_ sender: Any?) {
        guard canZoomCurrent else { return }
        if viewMode == .compare { compareView.zoomIn() } else { imageViewer.zoomIn() }
    }

    @objc func zoomOut(_ sender: Any?) {
        guard canZoomCurrent else { return }
        if viewMode == .compare { compareView.zoomOut() } else { imageViewer.zoomOut() }
    }

    @objc func fitToWindow(_ sender: Any?) {
        guard canZoomCurrent else { return }
        if viewMode == .compare { compareView.fit() } else { imageViewer.fit() }
    }

    @objc func actualSize(_ sender: Any?) {
        guard canZoomCurrent else { return }
        if viewMode == .compare { compareView.actualSize() } else { imageViewer.actualSize() }
    }

    @objc func toggleInfo(_ sender: Any?) {
        if infoController == nil {
            infoController = MetadataWindowController()
            infoController?.mainController = self
        }
        infoController?.update(with: currentMetadata, fileName: currentItem?.name)
        infoController?.toggle()
        updateToolbarState()
    }

    func debugMapHTML() { mapController?.debugDumpHTML() }

    /// 自动化诊断：触发目录地图中某个标注的信息窗体。
    func debugClickMapMarker(_ index: Int) { mapController?.debugClickMarker(at: index) }

    func debugDumpMapInfoWindow() { mapController?.debugDumpInfoWindow() }

    func infoPanelDidClose() {
        updateToolbarState()
    }

    @objc func showMap(_ sender: Any?) {
        guard let gps = currentMetadata?.gps, let name = currentItem?.name else { return }
        if mapController == nil { mapController = MapWindowController() }
        mapController?.show(location: gps, fileName: name)
    }

    /// 把当前目录下所有含 GPS 的照片一次性标注到地图。
    /// 逐张读 EXIF 放在后台线程，结果用 token 防串台；不写任何文件。
    @objc func showDirectoryMap(_ sender: Any?) {
        guard let directory = currentDirectory, !items.isEmpty else {
            showWarning("没有可显示的照片", "请先在左侧选择一个包含照片的目录。")
            return
        }
        let snapshot = items
        let token = UUID()
        mapScanToken = token
        statusLabel.stringValue = "正在读取 \(snapshot.count) 张照片的 GPS 信息…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let points = MapPointCollector.collect(items: snapshot)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.mapScanToken == token else { return }
                self.updateStatus()
                guard !points.isEmpty else {
                    self.showWarning("没有找到 GPS 信息",
                                     "「\(directory.lastPathComponent)」的 \(snapshot.count) 个文件中，"
                                     + "没有读到 EXIF / XMP 里的拍摄坐标。\n"
                                     + "可先用「轨迹写入 GPS」按拍摄时间补写坐标。")
                    return
                }
                if self.mapController == nil { self.mapController = MapWindowController() }
                self.mapController?.show(points: points, directoryName: directory.lastPathComponent)
                self.statusNote = "目录坐标地图：\(points.count)/\(snapshot.count) 张含 GPS"
                self.updateStatus()
            }
        }
    }

    /// 自动化诊断：--dump-map-points，打印当前目录收集到的坐标点。
    func debugDumpMapPoints() {
        let snapshot = items
        DispatchQueue.global(qos: .userInitiated).async {
            let points = MapPointCollector.collect(items: snapshot)
            print("MAPPOINTS total=\(snapshot.count) withGPS=\(points.count)")
            for point in points.prefix(8) {
                print("MAPPOINT \(point.fileName) wgs=\(point.wgsText) gcj=\(point.gcjText)")
            }
            DispatchQueue.main.async { [weak self] in
                self?.mapController?.debugDumpPoints()
            }
        }
    }

    // MARK: - 轨迹匹配写入 GPS

    /// 工具栏 / 「工具」菜单入口：打开独立处理页面，并同步当前目录、列表与多选集合。
    @objc func showGPSWriter(_ sender: Any?) {
        openGPSWriter(diagnostic: nil)
    }

    private typealias GPSDiagnostic = (track: String?, xiaomi: Bool, scope: GPSWriteScope,
                                       dryRun: Bool, autoRun: Bool)

    private func openGPSWriter(diagnostic: GPSDiagnostic?) {
        if gpsWriterController == nil { gpsWriterController = GPSWriterWindowController() }
        guard let controller = gpsWriterController else { return }

        let indexes: [Int] = viewMode == .grid
            ? gridView.selectedIndexes
            : stripView.selectedIndexes
        let effective = indexes.isEmpty ? [currentIndex].filter { $0 >= 0 } : indexes
        controller.updateContext(directory: currentDirectory, items: items,
                                 selectedIndexes: effective)
        controller.onDidFinish = { [weak self] in
            guard let item = self?.currentItem else { return }
            self?.loadMetadata(for: item)
        }

        if let diagnostic {
            controller.diagnosticTrackPath = diagnostic.track
            controller.diagnosticXiaomi = diagnostic.xiaomi
            controller.diagnosticScope = diagnostic.scope
            controller.diagnosticDryRun = diagnostic.dryRun
            controller.autoRun = diagnostic.autoRun
        }
        controller.toggle()
    }

    /// 自动化诊断：--show-gps-writer / --gps-run，无交互地打开并（可选）自动提交。
    func debugOpenGPSWriter(track: String?, xiaomi: Bool, scope: GPSWriteScope,
                            dryRun: Bool, autoRun: Bool) {
        openGPSWriter(diagnostic: (track, xiaomi, scope, dryRun, autoRun))
    }

    @objc func saveAsJPEG(_ sender: Any?) {
        guard let item = currentItem, let window = window else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = JPEGExporter.suggestedName(for: item)
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [.jpeg]
        let qualityView = JPEGQualityAccessoryView(quality: JPEGExporter.preferredQuality)
        panel.accessoryView = qualityView
        panel.message = item.isVideo
            ? "提取视频代表帧保存为 JPG，写入拍摄时间与 GPS；可在下方调整质量"
            : "按原始尺寸转换为 JPG，保留原始 EXIF / GPS 信息；可在下方调整质量"
        if let dumpPath = qualityDumpPath {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                let ok = qualityView.renderToPNG(URL(fileURLWithPath: dumpPath))
                NSLog("PhotoScope quality accessory dump: %@ frame=%@ subviews=%d",
                      ok ? "ok" : "failed", NSStringFromRect(qualityView.frame),
                      qualityView.subviews.count)
            }
        }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let destination = panel.url else { return }
            let quality = JPEGExporter.clamped(qualityView.quality)
            JPEGExporter.preferredQuality = quality
            let percent = JPEGExporter.percent(quality)
            self?.updateSaveToolTip()
            self?.statusLabel.stringValue = "正在导出 JPG（质量 \(percent)%，写入 EXIF）…"
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let result = try JPEGExporter.exportDetailed(item, to: destination, quality: quality)
                    DispatchQueue.main.async { [weak self] in
                        self?.updateStatus()
                        let exifNote = result.metadataPreserved
                            ? "已保留 EXIF/GPS（\(result.metadataGroupCount) 组元数据）"
                            : "元数据写入失败，已仅保存图像"
                        self?.statusLabel.stringValue = "已导出 JPG（质量 \(percent)%，\(exifNote)）：\(result.url.path)"
                    }
                } catch {
                    DispatchQueue.main.async { [weak self] in
                        self?.updateStatus()
                        self?.showExportError(error)
                    }
                }
            }
        }
    }

    /// 文件菜单：预设/修改默认的 JPG 导出质量（导出时仍可临时覆盖）。
    @objc func configureJPEGQuality(_ sender: Any?) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "JPG 导出质量"
        alert.informativeText = "设置另存为 JPG 时使用的压缩质量。数值越大细节越多，文件也越大。"
        let qualityView = JPEGQualityAccessoryView(quality: JPEGExporter.preferredQuality)
        alert.accessoryView = qualityView
        alert.addButton(withTitle: "好")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let quality = JPEGExporter.clamped(qualityView.quality)
        JPEGExporter.preferredQuality = quality
        updateSaveToolTip()
        statusLabel.stringValue = "JPG 导出质量已设为 \(JPEGExporter.percent(quality))%（下次导出生效，也可在保存面板临时调整）"
    }

    private func updateSaveToolTip() {
        let percent = JPEGExporter.percent(JPEGExporter.preferredQuality)
        toolbarButtons[ToolbarID.save]?.toolTip = "另存为 JPG（默认质量 \(percent)%，保留原始 EXIF / GPS）"
    }

    private func showExportError(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "导出失败"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "好")
        guard let window = window else { return }
        alert.beginSheetModal(for: window)
    }

    // MARK: - 分栏约束

    func splitView(_ splitView: NSSplitView,
                   constrainMinCoordinate proposedMinimumPosition: CGFloat,
                   ofSubviewAt dividerIndex: Int) -> CGFloat {
        max(180, proposedMinimumPosition)
    }

    func splitView(_ splitView: NSSplitView,
                   constrainMaxCoordinate proposedMaximumPosition: CGFloat,
                   ofSubviewAt dividerIndex: Int) -> CGFloat {
        min(max(260, splitView.bounds.width - 520), proposedMaximumPosition)
    }

    // MARK: - 自动化诊断（--dump-layout / --rotate / --screenshot）

    /// 无交互地触发一次与右键菜单等价的动作，用于验证旋转/排序等链路。
    func debugApply(_ action: ThumbnailContextAction) {
        handleContextAction(action, indexes: [currentIndex])
    }

    func debugDumpOrder() {
        let preview = items.prefix(12).map(\.name).joined(separator: ", ")
        print("ORDER [\(MediaSortOptions.current.summary)] \(items.count) 项: \(preview)")
    }

    /// --view-mode grid|single|compare：启动即切换视图，不写入用户偏好。
    /// 深色 / 浅色风格切换时状态栏底色刷新，滑杆轨道色无需重取（静态强调色）。
    @objc private func gridSizeChanged(_ notification: Notification) {
        let size = GridThumbnailSize.current
        sizeControl.setSize(size)
        gridView.apply(size: size)
    }

    /// --grid-size <px>：诊断用，直接改视图与滑杆，不写用户偏好。
    func debugSetGridSize(_ raw: String) {
        guard let value = Double(raw) else {
            NSLog("PhotoScope unknown --grid-size: %@", raw)
            return
        }
        let size = GridThumbnailSize(width: CGFloat(value))
        sizeControl.setSize(size)
        gridView.apply(size: size)
        NSLog("PhotoScope --grid-size -> %@", size.statusText)
    }

    /// --dump-grid-size：打印当前滑杆值、单元尺寸、列数与可见性。
    func debugDumpGridSize() {
        let size = sizeControl.currentSize
        print(String(format: "GRIDSIZE width=%.0f cellHeight=%.0f thumb=%.0fx%.0f columns=%d visible=%d slider=%.0f pref=%.0f",
                     size.width, size.cellHeight, size.thumbWidth, size.thumbHeight,
                     size.columns(forWidth: gridView.bounds.width,
                                  spacing: PhotoGridView.spacing, inset: PhotoGridView.inset),
                     sizeControl.isHidden ? 0 : 1,
                     size.width, GridThumbnailSize.current.width))
    }

    func debugSetViewMode(_ raw: String) {
        guard let mode = ViewMode(rawValue: raw) else {
            NSLog("PhotoScope unknown --view-mode: %@", raw)
            return
        }
        applyViewMode(mode, persist: false)
    }

    /// --compare-side left|right：模拟点击某一侧，验证活动侧切换链路。
    func debugActivateCompareSide(_ raw: String) {
        guard viewMode == .compare else { return }
        let side: CompareSide = raw == "right" ? .right : .left
        compareActive = side
        compareView.setActive(side)
        let index = side == .left ? compareLeft : compareRight
        if let index { select(index: index) }
        statusNote = side == .left ? "当前编辑：左侧 A" : "当前编辑：右侧 B"
        updateStatus()
    }

    func debugDumpViewMode() {
        let left = compareLeft.flatMap { items.indices.contains($0) ? items[$0].name : nil } ?? "—"
        let right = compareRight.flatMap { items.indices.contains($0) ? items[$0].name : nil } ?? "—"
        print("VIEW mode=\(viewMode.rawValue) segments=\(ViewModeControl.segmentCount) "
              + "gridItems=\(items.count) gridColumns=\(PhotoGridView.columns(forWidth: gridView.bounds.width)) "
              + "gridHidden=\(gridView.isHidden) compareHidden=\(compareView.isHidden) "
              + "imageHidden=\(imageViewer.isHidden) active=\(compareActive.rawValue) "
              + "A=\(left) B=\(right)")
    }

    func dumpLayout() {
        guard let window = window, let content = window.contentView else { return }
        NSLog("PhotoScope layout: window=%@ content=%@ split=%@ tree=%@ viewer=%@ grid=%@ compare=%@ strip=%@ toolbar=%@",
              NSStringFromRect(window.frame), NSStringFromRect(content.bounds),
              NSStringFromRect(splitView.frame), NSStringFromRect(treeView.frame),
              NSStringFromRect(viewerContainer.frame), NSStringFromRect(gridView.frame),
              NSStringFromRect(compareView.frame), NSStringFromRect(stripView.frame),
              window.toolbar?.items.map { "\($0.itemIdentifier.rawValue):\(NSStringFromRect($0.view?.frame ?? .zero))" }.joined(separator: ",") ?? "none")
        treeView.dumpLayout()
        videoView.dumpLayout()
        debugDumpViewMode()
    }

    func captureScreenshot(to url: URL) -> Bool {
        guard let window = window else { return false }
        window.contentView?.layoutSubtreeIfNeeded()

        var rep: NSBitmapImageRep?
        // 优先抓取整个窗口（含标题栏与工具栏）
        if let cgImage = CGWindowListCreateImage(
            .null,
            .optionIncludingWindow,
            CGWindowID(window.windowNumber),
            [.boundsIgnoreFraming]
        ) {
            rep = NSBitmapImageRep(cgImage: cgImage)
        }
        // 无屏幕录制权限时回退到内容视图缓存
        if rep == nil, let view = window.contentView {
            let bounds = view.bounds
            let cached = view.bitmapImageRepForCachingDisplay(in: bounds)
            if let cached = cached { view.cacheDisplay(in: bounds, to: cached) }
            rep = cached
        }
        guard let imageRep = rep,
              let data = imageRep.representation(using: .png, properties: [:]) else { return false }
        do {
            try data.write(to: url)
            return true
        } catch {
            NSLog("PhotoScope screenshot write failed: %@", error.localizedDescription)
            return false
        }
    }
}
