import AppKit
import WebKit

/// 拍摄位置 / 目录坐标窗口。
///
/// 合规说明：底图使用高德地图 JS API 2.0（合规白名单内），不使用 Apple Maps / Google Maps /
/// OpenStreetMap 等境外底图。EXIF 的 WGS-84 坐标会先转换为 GCJ-02 再标注。
/// 1.8 起 Key 与安全密钥由「设置…」面板统一管理，本窗口只读用于生成 HTML，
/// 界面上不显示、也不能输入这两个值；凭据变更后自动重新加载地图。
final class MapWindowController: NSWindowController {

    private let webView = WKWebView()
    private let topBar = NSView()
    private let topStatusLabel = NSTextField(labelWithString: "")
    private let openSettingsButton = NSButton(title: "打开设置…", target: nil, action: nil)
    private let infoLabel = NSTextField(labelWithString: "")
    private let hintLabel = NSTextField(labelWithString: "")

    /// 单张照片位置 / 当前目录的全部坐标点，两种展示形态共用一个窗口。
    private enum MapContent {
        case single(GPSLocation, String)
        case directory([MapPoint], String)
    }

    private var content: MapContent?

    convenience init() {
        let panel = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 780, height: 600),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        panel.title = "拍摄位置 — 高德地图"
        panel.minSize = NSSize(width: 560, height: 460)
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.setFrameAutosaveName("PhotoScope.MapPanel")
        self.init(window: panel)
        setupViews()
    }

    private func setupViews() {
        guard let content = window?.contentView else { return }

        topBar.translatesAutoresizingMaskIntoConstraints = false
        topBar.wantsLayer = true
        topBar.layer?.backgroundColor = ViewerBackground.current.windowBackground.cgColor

        topStatusLabel.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        topStatusLabel.textColor = .secondaryLabelColor
        topStatusLabel.translatesAutoresizingMaskIntoConstraints = false

        openSettingsButton.bezelStyle = .rounded
        openSettingsButton.font = NSFont.systemFont(ofSize: 11)
        openSettingsButton.target = self
        openSettingsButton.action = #selector(openSettings(_:))
        openSettingsButton.translatesAutoresizingMaskIntoConstraints = false
        openSettingsButton.widthAnchor.constraint(equalToConstant: 92).isActive = true

        topBar.addSubview(topStatusLabel)
        topBar.addSubview(openSettingsButton)

        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.allowsBackForwardNavigationGestures = false
        webView.uiDelegate = self

        infoLabel.font = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
        infoLabel.textColor = .labelColor
        infoLabel.lineBreakMode = .byTruncatingMiddle
        infoLabel.translatesAutoresizingMaskIntoConstraints = false

        hintLabel.font = NSFont.systemFont(ofSize: 10)
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.lineBreakMode = .byTruncatingTail
        hintLabel.translatesAutoresizingMaskIntoConstraints = false

        content.addSubview(topBar)
        content.addSubview(webView)
        content.addSubview(infoLabel)
        content.addSubview(hintLabel)

        NSLayoutConstraint.activate([
            topBar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            topBar.topAnchor.constraint(equalTo: content.topAnchor),
            topBar.heightAnchor.constraint(equalToConstant: 34),

            topStatusLabel.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 12),
            topStatusLabel.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            topStatusLabel.trailingAnchor.constraint(lessThanOrEqualTo: openSettingsButton.leadingAnchor,
                                                     constant: -8),
            openSettingsButton.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -12),
            openSettingsButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),

            webView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            webView.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            webView.bottomAnchor.constraint(equalTo: infoLabel.topAnchor, constant: -6),

            infoLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            infoLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            infoLabel.bottomAnchor.constraint(equalTo: hintLabel.topAnchor, constant: -2),

            hintLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            hintLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            hintLabel.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -8)
        ])

        NotificationCenter.default.addObserver(
            self, selector: #selector(credentialsChanged(_:)),
            name: AMapCredentials.didChangeNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(appearanceChanged(_:)),
            name: ViewerBackground.didChangeNotification, object: nil)
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    // MARK: - 展示

    func show(location: GPSLocation, fileName: String) {
        content = .single(location, fileName)
        window?.title = "拍摄位置 — \(fileName)"
        configureLabels()
        present()
    }

    /// 目录坐标模式：points 已由 MapPointCollector 收集并换算好坐标系。
    func show(points: [MapPoint], directoryName: String) {
        content = .directory(points, directoryName)
        window?.title = "目录坐标 — \(directoryName)（\(points.count) 点）"
        configureLabels()
        present()
    }

    private func configureLabels() {
        guard let content else { return }
        switch content {
        case .single(let location, _):
            let converted = CoordinateConverter.wgs84ToGCJ02(latitude: location.latitude,
                                                              longitude: location.longitude)
            var text = String(format: "WGS-84 %.6f°, %.6f°   →   GCJ-02 %.6f°, %.6f°   来源：%@",
                              location.latitude, location.longitude,
                              converted.latitude, converted.longitude, location.source)
            if let altitude = location.altitude {
                text += String(format: "   海拔 %.1f m", altitude)
            }
            infoLabel.stringValue = text
        case .directory(let points, let name):
            var text = "目录「\(name)」· \(points.count) 张含 GPS 的照片"
            if let bounds = MapPointCollector.bounds(of: points) {
                text += String(format: " · GCJ-02 范围 %.5f…%.5f, %.5f…%.5f",
                               bounds.minLat, bounds.maxLat, bounds.minLng, bounds.maxLng)
            }
            infoLabel.stringValue = text
        }
        let configured = AMapCredentials.configuredKey != nil
        topStatusLabel.stringValue = configured
            ? "底图：高德地图 JS API 2.0（GCJ-02）· 已启用"
            : "底图：高德地图 JS API 2.0（GCJ-02）· 尚未配置 Key"
        openSettingsButton.isHidden = configured
        hintLabel.stringValue = configured
            ? "域名白名单请放行 photoscope.local 或留空 · 点击标注可查看文件名与坐标 · 凭据在「设置…」中管理"
            : "请在「设置…」（⌘,）中填写高德 API Key 与安全密钥，地图会自动刷新"
    }

    private func present() {
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        // WKWebView 在窗口可见之前发起的导航可能落空，显示后再加载
        DispatchQueue.main.async { [weak self] in
            self?.reloadMap()
        }
    }

    func debugDumpHTML() {
        let script = """
        JSON.stringify({
          href: document.location.href,
          state: document.readyState,
          len: document.documentElement.outerHTML.length,
          amap: typeof AMap,
          sdk: (document.querySelector('script[src*="webapi.amap.com"]') || {}).src || 'none',
          text: (document.body ? document.body.innerText : 'NO BODY').slice(0, 400)
        })
        """
        webView.evaluateJavaScript(script) { result, error in
            if let text = result as? String {
                NSLog("PhotoScope map DOM: %@", text)
            } else {
                NSLog("PhotoScope map DOM result: %@ | error: %@",
                      String(describing: result), String(describing: error))
            }
        }
    }

    @objc private func openSettings(_ sender: Any?) {
        SettingsWindowController.requestOpen()
    }

    @objc private func credentialsChanged(_ notification: Notification) {
        configureLabels()
        reloadMap()
    }

    @objc private func appearanceChanged(_ notification: Notification) {
        topBar.layer?.backgroundColor = ViewerBackground.current.windowBackground.cgColor
    }

    private func reloadMap() {
        guard let content else { return }
        let html: String
        let key = AMapCredentials.configuredKey
        let secret = AMapCredentials.secret
        switch content {
        case .single(let location, let fileName):
            let converted = CoordinateConverter.wgs84ToGCJ02(latitude: location.latitude,
                                                              longitude: location.longitude)
            if let key {
                html = AMapHTMLBuilder.onlineHTML(key: key, securityCode: secret,
                                                  latitude: converted.latitude,
                                                  longitude: converted.longitude,
                                                  fileName: fileName)
            } else {
                html = AMapHTMLBuilder.offlineHTML(wgsLatitude: location.latitude,
                                                   wgsLongitude: location.longitude,
                                                   gcjLatitude: converted.latitude,
                                                   gcjLongitude: converted.longitude,
                                                   fileName: fileName,
                                                   source: location.source)
            }
        case .directory(let points, let name):
            if let key {
                html = AMapHTMLBuilder.onlineMultiHTML(key: key, securityCode: secret,
                                                       points: points, directoryName: name)
            } else {
                html = AMapHTMLBuilder.offlineMultiHTML(points: points, directoryName: name)
            }
        }
        if let data = html.data(using: .utf8) {
            webView.load(data, mimeType: "text/html", characterEncodingName: "UTF-8",
                         baseURL: AMapHTMLBuilder.baseURL)
        }
    }

    /// 自动化诊断：打印当前地图窗口内的点数量与坐标。
    func debugDumpPoints() {
        guard let content, case .directory(let points, let name) = content else {
            NSLog("PhotoScope map points: no directory content")
            return
        }
        NSLog("PhotoScope map points: %d from %@", points.count, name)
        for point in points.prefix(5) {
            NSLog("PhotoScope point %@ wgs=%@ gcj=%@",
                  point.fileName, point.wgsText, point.gcjText)
        }
    }

    /// 自动化诊断：读取信息窗体的 DOM，确认只显示坐标等文本信息、不含缩图。
    func debugDumpInfoWindow() {
        let script = """
        (function () {
          var box = document.querySelector('.ptip');
          return JSON.stringify({
            hasCard: !!box,
            text: box ? box.innerText.replace(/\\s+/g, ' ').slice(0, 300) : '',
            hasImage: !!document.querySelector('.ptip img'),
            hasThumbField: typeof __points !== 'undefined'
              && __points.some(function (p) { return !!p.thumb; })
          });
        })()
        """
        webView.evaluateJavaScript(script) { result, error in
            NSLog("PhotoScope map info window: %@ | error: %@",
                  String(describing: result), String(describing: error))
        }
    }

    /// 自动化诊断：在页面里触发第 index 个标注的点击，验证坐标信息窗体。
    func debugClickMarker(at index: Int = 0) {
        let script = "typeof __debugClickMarker === 'function' ? __debugClickMarker(\(index)) : 'no-hook'"
        func evaluate(completion: @escaping (Any?, Error?) -> Void) {
            webView.evaluateJavaScript(script, completionHandler: completion)
        }
        evaluate { [weak self] result, error in
            let text = result as? String
            if text != nil && text != "no-hook" {
                NSLog("PhotoScope debugClickMarker(%d): %@ | error: %@", index,
                      String(describing: result), String(describing: error))
            } else {
                // 页面加载可能略晚于诊断触发，页面就绪后再试一次。
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                    self?.webView.evaluateJavaScript(script) { retry, retryError in
                        NSLog("PhotoScope debugClickMarker(retry %d): %@ | error: %@", index,
                              String(describing: retry), String(describing: retryError))
                    }
                }
            }
        }
    }
}

// MARK: - WKUIDelegate

/// 高德 SDK 在 Key / 安全密钥无效时会用 JS alert 报错；弹窗会暂停页面脚本，
/// 导致超时兜底无法出现。这里把提示转到窗口底部，让页面继续运行。
extension MapWindowController: WKUIDelegate {
    func webView(_ webView: WKWebView,
                 runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping () -> Void) {
        NSLog("PhotoScope AMap JS alert: %@", message)
        hintLabel.stringValue = "高德地图提示：\(message)（请在「设置…」中检查 Key 与安全密钥）"
        completionHandler()
    }

    func webView(_ webView: WKWebView,
                 runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (Bool) -> Void) {
        completionHandler(false)
    }
}
