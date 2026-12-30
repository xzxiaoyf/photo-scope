import AppKit

/// 视图模式「全部照片列表」：右上区域改为可上下滚动的网格，
/// 一次列出当前目录（含递归子目录，若目录树开关打开）的所有照片。
///
/// 每格显示缩略图、文件名与 4 行简要 EXIF；支持单击选中、⌘/Shift 多选、
/// 右键复用缩略图条的操作菜单、双击回到单张大图。
final class PhotoGridView: NSView, NSCollectionViewDataSource, NSCollectionViewDelegate {

    var onSelect: ((Int) -> Void)?
    var onActivate: ((Int) -> Void)?
    var onContextAction: ((ThumbnailContextAction, [Int]) -> Void)?

    static var itemWidth: CGFloat { GridThumbnailSize.current.width }
    static var itemHeight: CGFloat { GridThumbnailSize.current.cellHeight }
    static let spacing: CGFloat = 10
    static let inset: CGFloat = 12

    /// 纯计算：给定可用宽度能排下几列（自检与布局说明共用）。
    static func columns(forWidth width: CGFloat) -> Int {
        GridThumbnailSize.current.columns(forWidth: width, spacing: spacing, inset: inset)
    }

    /// 当前滑杆尺寸；拖动时由通知同步，不重新解码缩略图。
    private var size = GridThumbnailSize.current

    private let scrollView = NSScrollView()
    private let collectionView = GridCollectionView()
    private let flowLayout = NSCollectionViewFlowLayout()
    private let cellIdentifier = NSUserInterfaceItemIdentifier("PhotoScope.GridCell")

    private var items: [MediaItem] = []
    private var isProgrammaticSelection = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupViews()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setupViews() {
        flowLayout.scrollDirection = .vertical
        flowLayout.itemSize = size.itemSize
        flowLayout.minimumInteritemSpacing = Self.spacing
        flowLayout.minimumLineSpacing = Self.spacing
        flowLayout.sectionInset = NSEdgeInsets(top: Self.inset, left: Self.inset,
                                               bottom: Self.inset, right: Self.inset)

        collectionView.collectionViewLayout = flowLayout
        collectionView.isSelectable = true
        collectionView.allowsMultipleSelection = true
        collectionView.allowsEmptySelection = true
        collectionView.backgroundColors = [.windowBackgroundColor]
        collectionView.register(GridPhotoItem.self, forItemWithIdentifier: cellIdentifier)
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        collectionView.onContextMenu = { [weak self] event in self?.buildContextMenu(for: event) }
        collectionView.onDoubleClick = { [weak self] index in self?.onActivate?(index) }

        scrollView.documentView = collectionView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .windowBackgroundColor
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        NotificationCenter.default.addObserver(
            self, selector: #selector(backgroundChanged(_:)),
            name: ViewerBackground.didChangeNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(sizeChanged(_:)),
            name: GridThumbnailSize.didChangeNotification, object: nil)
    }

    @objc private func backgroundChanged(_ notification: Notification) {
        applyThumbnailBackground()
    }

    /// 滑杆变化：只更新布局与可见单元的子视图 frame，缩略图缓存与摘要索引全部复用。
    @objc private func sizeChanged(_ notification: Notification) {
        apply(size: GridThumbnailSize.current)
    }

    func apply(size newSize: GridThumbnailSize) {
        guard newSize != size else { return }
        size = newSize
        flowLayout.itemSize = newSize.itemSize
        flowLayout.invalidateLayout()
        for item in collectionView.visibleItems() {
            (item as? GridPhotoItem)?.apply(size: newSize)
        }
        collectionView.layoutSubtreeIfNeeded()
        syncDocumentSize()
    }

    private func applyThumbnailBackground() {
        let color = ViewerBackground.current.thumbCell.cgColor
        for item in collectionView.visibleItems() {
            (item as? GridPhotoItem)?.applyCellBackground(color)
        }
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    override func layout() {
        super.layout()
        syncDocumentSize()
    }

    /// 垂直滚动时 documentView 的高度必须等于内容高度，宽度跟随可视区以决定列数。
    private func syncDocumentSize() {
        let width = max(scrollView.contentSize.width, size.width + Self.inset * 2)
        let height = max(flowLayout.collectionViewContentSize.height, scrollView.contentSize.height)
        let current = collectionView.frame.size
        if abs(current.width - width) > 0.5 || abs(current.height - height) > 0.5 {
            collectionView.setFrameSize(NSSize(width: width, height: height))
            flowLayout.invalidateLayout()
        }
    }

    // MARK: - 数据

    func reload(items: [MediaItem]) {
        self.items = items
        flowLayout.invalidateLayout()
        collectionView.reloadData()
        collectionView.layoutSubtreeIfNeeded()
        syncDocumentSize()
    }

    /// 当前多选集合（供「仅处理选中的照片」等批量功能读取）。
    var selectedIndexes: [Int] {
        collectionView.selectionIndexPaths.map(\.item).filter { items.indices.contains($0) }.sorted()
    }

    func select(index: Int, scroll: Bool = true) {
        isProgrammaticSelection = true
        if index < 0 || index >= items.count {
            collectionView.deselectAll(nil)
        } else {
            let path = IndexPath(item: index, section: 0)
            collectionView.deselectAll(nil)
            collectionView.selectItems(at: Set([path]),
                                       scrollPosition: scroll ? .centeredVertically : [])
            if scroll {
                collectionView.scrollToItems(at: Set([path]), scrollPosition: .centeredVertically)
            }
        }
        isProgrammaticSelection = false
    }

    func refresh(indexes: [Int]) {
        let paths = indexes.filter { items.indices.contains($0) }.map { IndexPath(item: $0, section: 0) }
        guard !paths.isEmpty else { return }
        collectionView.reloadItems(at: Set(paths))
    }

    /// 初选分析完成 / 复位后，只刷新可见单元的角标，不重新解码缩略图。
    func refreshCullingBadges() {
        for item in collectionView.visibleItems() {
            (item as? GridPhotoItem)?.refreshCullingBadge()
        }
    }

    // MARK: - 右键菜单

    private func buildContextMenu(for event: NSEvent) -> NSMenu? {
        let point = collectionView.convert(event.locationInWindow, from: nil)
        guard let indexPath = collectionView.indexPathForItem(at: point),
              items.indices.contains(indexPath.item) else { return nil }
        let index = indexPath.item
        let selection = collectionView.selectionIndexPaths
        let indexes: [Int]
        if selection.count > 1 && selection.contains(indexPath) {
            indexes = selection.map(\.item).sorted()
        } else {
            indexes = [index]
            if !selection.contains(indexPath) { onSelect?(index) }
        }
        let hasRotation = indexes.contains { RotationStore.quarterTurns(for: items[$0].url) != 0 }
        let containsVideo = indexes.contains { items[$0].isVideo }
        return ThumbnailContextMenu.build(target: self, action: #selector(contextMenuItemClicked(_:)),
                                          indexes: indexes, hasRotation: hasRotation,
                                          containsVideo: containsVideo)
    }

    @objc private func contextMenuItemClicked(_ sender: NSMenuItem) {
        guard let box = sender.representedObject as? ThumbnailContextActionBox else { return }
        onContextAction?(box.action, box.indexes)
    }

    // MARK: - NSCollectionViewDataSource

    func numberOfSections(in collectionView: NSCollectionView) -> Int { 1 }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        items.count
    }

    func collectionView(_ collectionView: NSCollectionView,
                        itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        guard let cell = collectionView.makeItem(withIdentifier: cellIdentifier,
                                                 for: indexPath) as? GridPhotoItem else {
            return GridPhotoItem()
        }
        guard items.indices.contains(indexPath.item) else { return cell }
        let item = items[indexPath.item]
        // 复用单元可能仍是旧尺寸的 frame，先按当前滑杆值重排。
        cell.apply(size: size)
        cell.configure(with: item, image: ThumbnailCache.shared.cached(item.url))

        ThumbnailCache.shared.image(for: item) { [weak cell] image in
            guard let cell = cell, cell.currentURL == item.url else { return }
            cell.setThumbnail(image)
        }
        if let summary = MediaSummaryIndex.shared.cached(item) {
            cell.setSummary(summary)
        } else {
            cell.setSummary(.empty)
            MediaSummaryIndex.shared.summary(for: item) { [weak cell] value in
                guard let cell = cell, cell.currentURL == item.url else { return }
                cell.setSummary(value)
            }
        }
        return cell
    }

    // MARK: - NSCollectionViewDelegate

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        guard !isProgrammaticSelection, indexPaths.count == 1, let indexPath = indexPaths.first else { return }
        onSelect?(indexPath.item)
    }
}

/// 双击回到单张大图；右键沿用 AppKit 默认的 menu(for:) 流程。
private final class GridCollectionView: NSCollectionView {
    var onContextMenu: ((NSEvent) -> NSMenu?)?
    var onDoubleClick: ((Int) -> Void)?

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            let point = convert(event.locationInWindow, from: nil)
            if let indexPath = indexPathForItem(at: point) { onDoubleClick?(indexPath.item) }
        }
        super.mouseDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        onContextMenu?(event) ?? super.menu(for: event)
    }
}

/// 单个网格单元：缩略图 + 文件名 + 4 行简要 EXIF。
private final class GridPhotoItem: NSCollectionViewItem {

    private let thumbnailView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private var infoLabels: [NSTextField] = []
    private let badge = NSTextField(labelWithString: "")
    private var isVideo = false

    var currentURL: URL?

    override func loadView() {
        let size = GridThumbnailSize.current
        let container = NSView(frame: NSRect(origin: .zero, size: size.itemSize))
        container.wantsLayer = true
        container.layer?.cornerRadius = 4
        self.view = container

        thumbnailView.imageScaling = .scaleProportionallyUpOrDown
        thumbnailView.imageAlignment = .alignCenter
        thumbnailView.wantsLayer = true
        thumbnailView.layer?.cornerRadius = 3
        thumbnailView.layer?.masksToBounds = true
        thumbnailView.layer?.backgroundColor = ViewerBackground.current.thumbCell.cgColor
        container.addSubview(thumbnailView)

        nameLabel.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
        nameLabel.textColor = .labelColor
        nameLabel.alignment = .left
        nameLabel.lineBreakMode = .byTruncatingMiddle
        container.addSubview(nameLabel)

        for _ in 0..<4 {
            let label = NSTextField(labelWithString: "")
            label.font = NSFont.monospacedSystemFont(ofSize: 9, weight: .regular)
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byTruncatingTail
            container.addSubview(label)
            infoLabels.append(label)
        }

        badge.font = NSFont.boldSystemFont(ofSize: 9)
        badge.textColor = .white
        badge.alignment = .center
        badge.wantsLayer = true
        badge.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.6).cgColor
        badge.layer?.cornerRadius = 3
        badge.isHidden = true
        container.addSubview(badge)

        apply(size: size)
    }

    /// 滑杆调整后按新尺寸重排子视图；文字区高度与字号固定，只改宽度与缩略图高度。
    func apply(size: GridThumbnailSize) {
        let width = size.thumbWidth
        thumbnailView.frame = size.thumbFrame
        nameLabel.frame = NSRect(x: GridThumbnailSize.horizontalPadding, y: 58,
                                 width: width, height: 15)
        for (row, label) in infoLabels.enumerated() {
            label.frame = NSRect(x: GridThumbnailSize.horizontalPadding,
                                 y: 44 - CGFloat(row) * 12, width: width, height: 11)
        }
        badge.frame = NSRect(x: size.width - GridThumbnailSize.horizontalPadding - CullingBadge.width,
                             y: GridThumbnailSize.textAreaHeight + size.thumbHeight - 16,
                             width: CullingBadge.width, height: 14)
    }

    override var isSelected: Bool {
        didSet { updateHighlight() }
    }

    func applyCellBackground(_ color: CGColor) {
        thumbnailView.layer?.backgroundColor = color
    }

    func configure(with item: MediaItem, image: NSImage?) {
        applyCellBackground(ViewerBackground.current.thumbCell.cgColor)
        currentURL = item.url
        isVideo = item.isVideo
        nameLabel.stringValue = item.name
        nameLabel.toolTip = item.name
        refreshCullingBadge()
        thumbnailView.image = image ?? NSImage(systemSymbolName: item.isVideo ? "film" : "photo",
                                               accessibilityDescription: nil)
        infoLabels.forEach { $0.stringValue = "" }
        updateHighlight()
    }

    func refreshCullingBadge() {
        guard let url = currentURL else { return }
        CullingBadge.apply(badge, url: url, isVideo: isVideo,
                           turns: RotationStore.quarterTurns(for: url))
    }

    func setThumbnail(_ image: NSImage?) {
        guard let image else { return }
        thumbnailView.image = image
    }

    func setSummary(_ summary: MediaSummary) {
        let lines = summary.lines
        for (index, label) in infoLabels.enumerated() {
            let text = index < lines.count ? lines[index] : ""
            label.stringValue = text
            label.toolTip = text
        }
    }

    private func updateHighlight() {
        guard let layer = view.layer else { return }
        layer.borderWidth = isSelected ? 3 : 0
        layer.borderColor = ViewModeControl.accent.cgColor
    }
}
