import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 命令行自检：不启动 UI，验证扫描 / 解码 / EXIF / GPS / JPG 导出。
/// 用法：PhotoScope --selftest --dir /path/to/photos
enum SelfTest {

    static func run(directory: String?) -> Int32 {
        let root = URL(fileURLWithPath: directory
                       ?? firstExistingPath(["/Volumes/machack2/download/photo_images/test-photo",
                                            "/Volumes/machack2/download/test-photo"])
                       ?? "/Volumes/machack2/download/test-photo")
        print("=== PhotoScope 自检 ===")
        print("目录: \(root.path)")

        var failures = 0
        func check(_ condition: Bool, _ label: String) {
            print("\(condition ? "PASS" : "FAIL")  \(label)")
            if !condition { failures += 1 }
        }

        // 1. 格式判定
        check(MediaSupport.kind(of: URL(fileURLWithPath: "/tmp/a.ARW")) == .image, "Sony ARW 识别为照片")
        check(MediaSupport.kind(of: URL(fileURLWithPath: "/tmp/a.HEIC")) == .image, "HEIC 识别为照片")
        check(MediaSupport.kind(of: URL(fileURLWithPath: "/tmp/a.DNG")) == .image, "DNG 识别为照片")
        check(MediaSupport.kind(of: URL(fileURLWithPath: "/tmp/a.MP4")) == .video, "MP4 识别为视频")
        check(MediaSupport.kind(of: URL(fileURLWithPath: "/tmp/a.dop")) == nil, "DxO 旁路文件被排除")
        check(MediaSupport.kind(of: URL(fileURLWithPath: "/tmp/a.gpx")) == nil, "GPX 轨迹被排除")

        let gcj = CoordinateConverter.wgs84ToGCJ02(latitude: 34.2312667, longitude: 117.160083)
        let delta = abs(gcj.latitude - 34.2312667) + abs(gcj.longitude - 117.160083)
        check(delta > 0.0001 && delta < 0.05, "WGS-84 → GCJ-02 偏移在合理范围 (Δ=\(String(format: "%.5f", delta)))")
        let overseas = CoordinateConverter.wgs84ToGCJ02(latitude: 35.6895, longitude: 139.6917)
        check(overseas.latitude == 35.6895 && overseas.longitude == 139.6917, "境外坐标不做偏移")

        // 1.5 高德地图页面结构（不发起网络请求，不内含任何真实密钥）
        check(!AMapHTMLBuilder.isValidKey(AMapHTMLBuilder.placeholderKey), "Key 占位符不会被当作有效密钥")
        check(AMapHTMLBuilder.baseURL.host == "photoscope.local", "WKWebView origin 与域名白名单一致")
        let sampleHTML = AMapHTMLBuilder.onlineHTML(key: "DUMMY_KEY", securityCode: "DUMMY_CODE",
                                                    latitude: 34.2312667, longitude: 117.160083,
                                                    fileName: "O'Brien <test>.jpg")
        check(sampleHTML.contains("webapi.amap.com/maps?v=2.0&key="), "高德 JS API 2.0 SDK URL")
        check(sampleHTML.contains("callback=onAMapLoaded"), "SDK 异步回调已声明")
        check(sampleHTML.contains("_AMapSecurityConfig") && sampleHTML.contains("DUMMY_CODE"),
              "安全密钥在 SDK 引入之前配置")
        check(sampleHTML.contains("AMap.Marker") && sampleHTML.contains("AMap.InfoWindow"),
              "高德标注与信息窗体 API")
        check(sampleHTML.contains("[117.1600830, 34.2312667]"), "GCJ-02 坐标按 [经度, 纬度] 传入")
        check(sampleHTML.contains("O\\'Brien") && sampleHTML.contains("&lt;test&gt;"),
              "文件名中的引号与尖括号已转义")
        check(!sampleHTML.localizedCaseInsensitiveContains("map.qq.com") && !sampleHTML.contains("TMap."),
              "底图仅使用高德 SDK")
        let noSecretHTML = AMapHTMLBuilder.onlineHTML(key: "DUMMY_KEY", securityCode: "",
                                                      latitude: 34.0, longitude: 117.0, fileName: "a.jpg")
        check(!noSecretHTML.contains("_AMapSecurityConfig"), "老 Key 可省略安全密钥")
        let offline = AMapHTMLBuilder.offlineHTML(wgsLatitude: 34.0, wgsLongitude: 117.0,
                                                 gcjLatitude: 34.001, gcjLongitude: 117.005,
                                                 fileName: "a.jpg", source: "EXIF GPS")
        check(offline.contains("lbs.amap.com") && offline.contains("photoscope.local"),
              "离线卡片包含高德申请指引与域名白名单说明")

        // 1.8 目录坐标地图（多点标注）：HTML 结构与注入安全
        let p1 = MapPoint(fileName: "O'Brien </script><b>.jpg",
                          gps: GPSLocation(latitude: 34.2312667, longitude: 117.160083,
                                           altitude: 42.5, source: "EXIF GPS"))
        let p2 = MapPoint(fileName: "DSC08035.JPG",
                          gps: GPSLocation(latitude: 34.227386, longitude: 117.161217,
                                           altitude: nil, source: "EXIF GPS"))
        let p3 = MapPoint(fileName: "Tokyo.MOV",
                          gps: GPSLocation(latitude: 35.6895, longitude: 139.6917,
                                           altitude: nil, source: "XMP"))
        let points = [p1, p2, p3]
        let multi = AMapHTMLBuilder.onlineMultiHTML(key: "DUMMY_KEY", securityCode: "DUMMY_CODE",
                                                    points: points, directoryName: "20261004")
        check(multi.contains("webapi.amap.com/maps?v=2.0&key=") && multi.contains("callback=onAMapLoaded"),
              "目录地图使用高德 JS API 2.0 与异步回调")
        check(multi.contains("_AMapSecurityConfig") && multi.contains("DUMMY_CODE"),
              "目录地图安全密钥在 SDK 之前配置")
        check(multi.contains("var __points = ["), "目录地图注入 JSON 坐标数组")
        check(multi.contains("setFitView") && multi.contains("AMap.Marker") && multi.contains("AMap.InfoWindow"),
              "目录地图自动缩放至全部标注并提供信息窗体")
        check(multi.contains("34.2312667") || multi.contains("117.160083"),
              "目录地图含 GCJ-02 坐标文本")
        check(multi.contains("O'Brien") && multi.contains("<\\/script>") && !multi.contains("</script><b>"),
              "文件名里的 </script> 被转义，不会提前闭合脚本")
        check(!multi.localizedCaseInsensitiveContains("map.qq.com") && !multi.contains("TMap."),
              "目录地图仍仅使用高德底图")
        let multiOffline = AMapHTMLBuilder.offlineMultiHTML(points: points, directoryName: "20261004")
        check(multiOffline.contains("O'Brien") && multiOffline.contains("&lt;b&gt;"),
              "离线目录卡片转义文件名尖括号")
        check(multiOffline.contains("3") && multiOffline.contains("GCJ-02")
              && multiOffline.contains("lbs.amap.com"),
              "离线目录卡片列出点数、坐标系与申请指引")
        check(multiOffline.contains("Tokyo.MOV"), "离线目录卡片列出全部照片")

        // 1.9 深色 / 灰色背景与滚轮缩放纯逻辑
        check(ViewerBackground(rawValue: "dark") == .dark && ViewerBackground(rawValue: "gray") == .gray,
              "背景主题可由偏好字符串还原")
        check(ViewerBackground.dark.other == .gray && ViewerBackground.gray.other == .dark,
              "深色 / 灰色互为切换目标")
        check(ViewerBackground.gray.canvas.usingColorSpace(.deviceRGB)!.redComponent
              > ViewerBackground.dark.canvas.usingColorSpace(.deviceRGB)!.redComponent,
              "灰色画布比深色画布更亮")
        check(ViewerBackground.gray.placeholderText.usingColorSpace(.deviceRGB)!.redComponent
              < ViewerBackground.gray.canvas.usingColorSpace(.deviceRGB)!.redComponent,
              "灰底配深色提示文字")
        check(ImageViewer.wheelZoomFactor(deltaY: 3, precise: false) > 1.0
              && ImageViewer.wheelZoomFactor(deltaY: -3, precise: false) < 1.0,
              "滚轮上滚放大 / 下滚缩小")
        check(ImageViewer.wheelZoomFactor(deltaY: 100, precise: false) <= 1.18
              && ImageViewer.wheelZoomFactor(deltaY: -100, precise: true) >= 0.85,
              "单步缩放倍率有上下限，避免跳变")
        let panned = ImageViewer.panOrigin(NSPoint(x: 100, y: 100), windowDelta: NSPoint(x: 20, y: -10))
        check(panned.x == 80 && panned.y == 110, "按住图片拖拽换算为裁剪视图平移")

        // 1.10 目录坐标收集：坐标系换算、坐标范围
        check(abs(p1.gcjLatitude - p1.wgsLatitude) > 0.0001, "MapPoint 完成 WGS-84 → GCJ-02 换算")
        check(p3.gcjLatitude == p3.wgsLatitude, "境外 MapPoint 坐标不偏移")
        check(p1.altitudeText == "海拔 42.5 m" && p2.altitudeText == nil, "MapPoint 海拔格式")
        if let bounds = MapPointCollector.bounds(of: points) {
            check(bounds.minLat <= p2.gcjLatitude && bounds.maxLat >= p3.gcjLatitude
                  && bounds.minLng <= p1.gcjLongitude && bounds.maxLng >= p3.gcjLongitude,
                  "目录坐标范围计算正确")
        } else { check(false, "目录坐标范围计算正确") }
        check(MapPointCollector.bounds(of: []) == nil, "空目录坐标范围为空")

        // 1.11 合成 NSEvent 验证滚轮缩放与拖拽平移的真实链路
        let viewer = ImageViewer(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        viewer.layoutSubtreeIfNeeded()
        if let probe = makeStripImage() {
            viewer.setImage(NSImage(cgImage: probe, size: NSSize(width: 400, height: 300)))
            let fit = viewer.debugMagnification
            let zoomed = viewer.debugSimulateWheel(deltaY: 3)
            check(fit > 0.1 && zoomed > fit * 1.05,
                  "滚轮事件经 ZoomScrollView 触发以指针为锚点的放大")
            check(viewer.mode == .manual, "滚轮缩放后退出「适合窗口」模式")
            let shrunk = viewer.debugSimulateWheel(deltaY: -3)
            check(shrunk < zoomed, "反向滚轮缩小")
            let before = viewer.debugClipOrigin
            let after = viewer.debugSimulatePan(dx: 20, dy: 10)
            check(after != before, "按住图片拖拽平移裁剪视图")
        } else {
            check(false, "可生成滚轮 / 拖拽测试图")
        }

        // 1.12 界面风格：整窗外观（NSApp.appearance）与语义色
        check(ViewerBackground.dark.appearance.name == .darkAqua
              && ViewerBackground.gray.appearance.name == .aqua,
              "深色风格用 darkAqua、浅色风格用 aqua（整窗切换）")
        check(ViewerBackground.gray.title == "浅色风格" && ViewerBackground.dark.title == "深色风格",
              "风格菜单文案")
        check(ViewerBackground.gray.windowBackground.usingColorSpace(.deviceRGB)!.redComponent
              > ViewerBackground.dark.windowBackground.usingColorSpace(.deviceRGB)!.redComponent,
              "浅色风格的窗口/状态栏底色更亮")
        check(ViewerBackground.gray.thumbCell.usingColorSpace(.deviceRGB)!.redComponent > 0.8,
              "浅色风格缩略图留白为浅灰白（非纯白、非中灰）")
        check(ViewerBackground.dark.iconName != ViewerBackground.gray.iconName,
              "标题栏风格按钮随风格换图标")

        // 1.13 设置面板与高德凭据（只读偏好，不写入任何 Key）
        check(AMapCredentials.keyDefaultsKey == "PhotoScope.amapKey"
              && AMapCredentials.secretDefaultsKey == "PhotoScope.amapSecurityCode",
              "凭据沿用原有偏好键，升级不丢用户 Key")
        check(AMapCredentials.configuredKey == nil
              || AMapCredentials.configuredKey == AMapCredentials.key,
              "configuredKey 只做有效性校验，不改写原值")
        check(AMapCredentials.statusText == "已配置" || AMapCredentials.statusText == "未配置",
              "设置面板状态文本可判定")
        check(AMapCredentials.didChangeNotification.rawValue == "PhotoScope.amapCredentialsDidChange",
              "凭据变更通知名")
        check(SettingsWindowController.openRequestNotification.rawValue
              == "PhotoScope.openSettingsRequested", "设置面板打开请求通知名")
        let settingsOffline = AMapHTMLBuilder.offlineHTML(wgsLatitude: 34, wgsLongitude: 117,
                                                         gcjLatitude: 34.001, gcjLongitude: 117.005,
                                                         fileName: "a.jpg", source: "EXIF GPS")
        check(settingsOffline.contains("设置…") && !settingsOffline.contains("请在上方填入")
              && !settingsOffline.contains("点击「应用」"),
              "地图离线卡片引导到设置面板，不再提示窗口内输入 Key")
        check(multi.contains("设置…") && !multi.contains("请在上方填入"),
              "地图超时兜底同样指向设置面板")

        // 1.14 目录坐标点击标注：1.8.1 去掉缩图，只显示坐标等文本信息（打开更快）
        check(multi.contains("__debugClickMarker") && multi.contains("function openAt"),
              "标注点击链路可自动化验证")
        check(multi.contains("esc(p.name)") && multi.contains("esc(p.wgs)")
              && multi.contains("esc(p.gcj)") && multi.contains("p.src")
              && multi.contains("p.alt"),
              "信息窗体保留序号/文件名/两套坐标/来源/海拔且做 HTML 转义")
        check(multi.contains("\"wgs\"") && multi.contains("\"gcj\"") && multi.contains("\"src\""),
              "坐标 JSON 仍含 WGS-84 / GCJ-02 / 来源文本")
        check(!multi.contains("pthumb") && !multi.contains("p.thumb")
              && !multi.contains("data:image/jpeg;base64,") && !multi.contains("\"thumb\""),
              "在线目录地图不再解码或注入照片缩图")
        check(multi.contains("点击标注查看文件名与坐标"),
              "图例引导点击标注查看坐标信息")
        let cleanOffline = AMapHTMLBuilder.offlineMultiHTML(points: points, directoryName: "d")
        check(cleanOffline.contains("WGS-84") && cleanOffline.contains("GCJ-02")
              && cleanOffline.contains("Tokyo.MOV"),
              "离线清单仍逐条列出文件名与两套坐标")
        check(!cleanOffline.contains("rowthumb") && !cleanOffline.contains("data:image/jpeg;base64,"),
              "离线清单不再附带照片缩图")
        check(MapPointCollector.collect(items: []).isEmpty, "空目录坐标收集结果为空")

        // 1.6 JPG 导出质量设置
        check(JPEGExporter.clamped(2.0) == 1.0, "质量上限约束为 100%")
        check(JPEGExporter.clamped(-1.0) == JPEGExporter.minimumQuality, "质量下限约束为 10%")
        check(JPEGExporter.percent(0.90) == 90, "质量百分比换算（默认 90%）")

        // 1.7 旋转、排序与右键菜单
        check(RotationStore.normalized(-1) == 3 && RotationStore.normalized(5) == 1, "旋转角度归一化到 0…3")
        let rotationProbe = URL(fileURLWithPath: "/tmp/PhotoScope-Rotation-\(UUID().uuidString).jpg")
        RotationStore.purge([rotationProbe])
        check(RotationStore.quarterTurns(for: rotationProbe) == 0, "旋转记录初始为空")
        check(RotationStore.add(1, for: rotationProbe) == 1, "顺时针旋转写入覆盖")
        check(RotationStore.add(-1, for: rotationProbe) == 0, "顺 / 逆旋转相互抵消")
        check(RotationStore.add(-1, for: rotationProbe) == 3 && RotationStore.degrees(for: rotationProbe) == 270,
              "逆时针 90° 记为 270°")
        RotationStore.purge([rotationProbe])
        check(RotationStore.quarterTurns(for: rotationProbe) == 0, "删除文件后清除旋转记录")

        if let base = makeStripImage() {
            let cw = ImageDecoder.rotated(base, quarterTurns: 1)
            check(cw.width == 1 && cw.height == 2, "顺时针 90° 交换宽高 2×1 → 1×2")
            if let top = pixel(of: cw, x: 0, y: 0), let bottom = pixel(of: cw, x: 0, y: 1) {
                check(isRed(top) && isGreen(bottom), "顺时针 90° 方向正确（左红→上，右绿→下）")
            } else { check(false, "顺时针 90° 像素可读") }

            let ccw = ImageDecoder.rotated(base, quarterTurns: -1)
            if let top = pixel(of: ccw, x: 0, y: 0), let bottom = pixel(of: ccw, x: 0, y: 1) {
                check(isGreen(top) && isRed(bottom), "逆时针 90° 方向正确（右绿→上，左红→下）")
            } else { check(false, "逆时针 90° 像素可读") }

            let half = ImageDecoder.rotated(base, quarterTurns: 2)
            check(half.width == 2 && half.height == 1, "180° 不改变宽高")
            if let left = pixel(of: half, x: 0, y: 0), let right = pixel(of: half, x: 1, y: 0) {
                check(isGreen(left) && isRed(right), "180° 左右互换")
            }
            check(ImageDecoder.rotated(base, quarterTurns: 4).width == 2, "旋转 4 次回到原始方向")
        } else {
            check(false, "生成旋转测试图")
        }

        check(MediaSortIndex.compareNames("a.jpg", "b.jpg", order: .ascending) == .orderedAscending, "文件名升序")
        check(MediaSortIndex.compareNames("a.jpg", "b.jpg", order: .descending) == .orderedDescending, "文件名降序")
        check(MediaSortIndex.compareString(nil, "X", order: .ascending) == .orderedDescending, "空型号 / 镜头升序置底")
        check(MediaSortIndex.compareString(nil, "X", order: .descending) == .orderedDescending, "空型号 / 镜头降序仍置底")
        let d1 = Date(timeIntervalSince1970: 1000), d2 = Date(timeIntervalSince1970: 2000)
        check(MediaSortIndex.compareDate(d1, d2, order: .ascending) == .orderedAscending, "拍摄时间升序")
        check(MediaSortIndex.compareDate(d1, d2, order: .descending) == .orderedDescending, "拍摄时间降序")
        check(MediaSortIndex.compareDate(nil, d1, order: .descending) == .orderedDescending, "无拍摄时间恒置底")
        check(MediaSortKey.allCases.count == 4 && MediaSortOrder.allCases.count == 2, "4 种排序字段 / 2 种方向")

        let probeTarget = MenuProbe()
        let probeAction = #selector(MenuProbe.tapped(_:))
        let menu = ThumbnailContextMenu.build(target: probeTarget, action: probeAction,
                                              indexes: [0, 1], hasRotation: true, containsVideo: false)
        let titles = menu.items.map(\.title)
        check(titles.contains("顺时针旋转 90°") && titles.contains("逆时针旋转 90°"), "菜单含顺 / 逆时针旋转")
        check(titles.contains("恢复原始方向"), "菜单含恢复原始方向")
        check(titles.contains(where: { $0.hasPrefix("移到废纸篓") }), "菜单含移到废纸篓")
        check(titles.contains("在 Finder 中显示") && titles.contains("复制文件路径"), "菜单含额外实用操作")
        check(menu.items.filter { !$0.isSeparatorItem }.allSatisfy { $0.image != nil }, "菜单项均带图标")
        if let sub = menu.items.first(where: { $0.submenu != nil })?.submenu {
            let subTitles = sub.items.map(\.title)
            for field in ["按文件名", "按拍摄日期及时间", "按型号名", "按镜头名", "升序排序", "降序排序"] {
                check(subTitles.contains(field), "排序子菜单含「\(field)」")
            }
            let on = sub.items.filter { $0.state == .on }.map(\.title)
            let options = MediaSortOptions.current
            check(on.count == 2
                  && on.contains(options.key.menuTitle)
                  && on.contains(options.order == .ascending ? "升序排序" : "降序排序"),
                  "排序子菜单勾选与当前偏好一致")
            check(sub.items.filter { !$0.isSeparatorItem }.allSatisfy { $0.representedObject is ThumbnailContextActionBox },
                  "排序项均绑定动作")
        } else {
            check(false, "排序子菜单存在")
        }
        let videoMenu = ThumbnailContextMenu.build(target: probeTarget, action: probeAction,
                                                   indexes: [0], hasRotation: false, containsVideo: true)
        check(videoMenu.items.first(where: { $0.title == "顺时针旋转 90°" })?.isEnabled == false,
              "视频禁用旋转（播放器方向不可覆盖）")

        // 1.8 EXIF 迁移的纯函数行为
        let syntheticGPS = EXIFPreserver.gpsDictionary(
            GPSLocation(latitude: -33.865, longitude: 151.209, altitude: -12, source: "自检"))
        check(syntheticGPS[kCGImagePropertyGPSLatitudeRef as String] as? String == "S"
              && syntheticGPS[kCGImagePropertyGPSLongitudeRef as String] as? String == "E",
              "GPS 兜底字典正确写入 N/S/E/W")
        check((syntheticGPS[kCGImagePropertyGPSLatitude as String] as? Double) == 33.865
              && syntheticGPS[kCGImagePropertyGPSAltitudeRef as String] as? Int == 1,
              "GPS 兜底字典取绝对值并标注负海拔")
        check(syntheticGPS[kCGImagePropertyGPSMapDatum as String] as? String == "WGS-84",
              "EXIF 写入 WGS-84（不做 GCJ-02 偏移）")
        if let strip = makeStripImage() {
            let probeItem = MediaItem(url: URL(fileURLWithPath: "/tmp/PhotoScope-EXIF-Probe-\(UUID().uuidString).jpg"),
                                      kind: .image, byteCount: 0, modifiedAt: nil)
            let props = EXIFPreserver.properties(for: probeItem, image: strip, quality: 0.9)
            check(ImageDecoder.numberValue(props[kCGImagePropertyOrientation as String]) == 1,
                  "导出属性把顶层方向重置为 1")
            let tiff = props[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
            check(ImageDecoder.numberValue(tiff[kCGImagePropertyTIFFOrientation as String]) == 1,
                  "导出属性把 TIFF 方向重置为 1（避免二次旋转）")
            let exif = props[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
            check((props[kCGImagePropertyPixelWidth as String] as? Int) == 2
                  && (props[kCGImagePropertyPixelHeight as String] as? Int) == 1
                  && (exif[kCGImagePropertyExifPixelXDimension as String] as? Int) == 2
                  && (exif[kCGImagePropertyExifPixelYDimension as String] as? Int) == 1,
                  "导出属性按真实像素重写四类尺寸字段")
            check(tiff[kCGImagePropertyTIFFCompression as String] == nil
                  && exif[kCGImagePropertyExifCompressedBitsPerPixel as String] == nil,
                  "导出属性剔除随压缩质量变化的失效字段")
            let core = EXIFPreserver.coreProperties(props)
            check(core.keys.allSatisfy { key in
                [kCGImagePropertyExifDictionary as String,
                 kCGImagePropertyTIFFDictionary as String,
                 kCGImagePropertyGPSDictionary as String,
                 kCGImagePropertyOrientation as String,
                 kCGImagePropertyPixelWidth as String,
                 kCGImagePropertyPixelHeight as String,
                 kCGImageDestinationLossyCompressionQuality as String].contains(key)
            }, "写入失败时的核心元数据降级集合")
            check(EXIFPreserver.minimalProperties(quality: 0.9).count == 1,
                  "最终兜底仅保留压缩质量")
        } else {
            check(false, "生成 EXIF 属性测试图")
        }

        // 1.9 访达「打开方式」路由（解决 “cannot open files in the JPEG image format”）
        let openDir = URL(fileURLWithPath: "/tmp")
        if let dirRequest = OpenFileRouter.request(for: openDir, isDirectory: true) {
            check(dirRequest.directory.path == "/tmp" && dirRequest.selectedFile == nil,
                  "访达打开目录 → 直接作为根目录")
        } else { check(false, "访达打开目录 → 直接作为根目录") }
        let jpegFile = URL(fileURLWithPath: "/tmp/DSC07599-1.jpeg")
        if let fileRequest = OpenFileRouter.request(for: jpegFile, isDirectory: false) {
            check(fileRequest.directory.path == "/tmp"
                  && fileRequest.selectedFile?.lastPathComponent == "DSC07599-1.jpeg",
                  "访达打开 .jpeg → 打开所在目录并定位该文件")
        } else { check(false, "访达打开 .jpeg → 打开所在目录并定位该文件") }
        check(OpenFileRouter.request(for: URL(fileURLWithPath: "/tmp/DSC01955.ARW"),
                                     isDirectory: false)?.selectedFile?.pathExtension == "ARW",
              "访达打开 RAW → 同样受理")
        check(OpenFileRouter.request(for: URL(fileURLWithPath: "/tmp/a.txt"), isDirectory: false) == nil
              && OpenFileRouter.request(for: URL(fileURLWithPath: "/tmp/a.mkv"), isDirectory: false) == nil,
              "访达打开不支持的文件 → 明确回绝")
        check(AppDelegate().responds(to: NSSelectorFromString("application:openFile:")),
              "AppDelegate 实现 Launch Services 打开文档回调")

        // 1.10 三种视图模式（网格全览 / 单张 / 并排双图）
        check(ViewMode.allCases == [.grid, .single, .compare],
              "视图模式恰好 3 种：网格 / 单张 / 双张")
        check(ViewMode(rawValue: "grid") == .grid
              && ViewMode(rawValue: "compare") == .compare
              && ViewMode(rawValue: "unknown") == nil, "视图模式字符串解析")
        check(ViewModeControl.segmentCount == 3
              && ViewModeControl.mode(at: 0) == .grid
              && ViewModeControl.mode(at: 1) == .single
              && ViewModeControl.mode(at: 2) == .compare
              && ViewModeControl.mode(at: 3) == nil,
              "右上角切换控件三段顺序与越界保护")
        check(ViewModeControl.icon(for: .compare, highlighted: true).size == NSSize(width: 26, height: 20),
              "切换控件图标尺寸固定")
        let pairMid = CompareView.defaultPair(current: 5, count: 10)
        let pairLast = CompareView.defaultPair(current: 9, count: 10)
        let pairEmpty = CompareView.defaultPair(current: 0, count: 0)
        check(pairMid.left == 5 && pairMid.right == 6, "并排默认为相邻两张 A/B")
        check(pairLast.left == 9 && pairLast.right == 8, "末张时 B 回退到前一张")
        check(pairEmpty.left == nil && pairEmpty.right == nil, "空目录不产生并排索引")
        check(CompareSide.allCases.count == 2 && CompareSide.left.other == .right,
              "并排活动侧可互相切换")
        // 用户可能把滑杆偏好设成 276px 之类的大尺寸，直接断言 PhotoGridView.columns
        // 会随偏好漂移；这里用默认尺寸验证几何，再单独核对视图确实读当前偏好。
        let defaultGrid = GridThumbnailSize(width: GridThumbnailSize.defaultWidth)
        check(defaultGrid.columns(forWidth: 900, spacing: PhotoGridView.spacing,
                                  inset: PhotoGridView.inset) >= 4
              && defaultGrid.columns(forWidth: 200, spacing: PhotoGridView.spacing,
                                     inset: PhotoGridView.inset) == 1,
              "网格列数随宽度自适应（默认缩图尺寸）")
        check(PhotoGridView.columns(forWidth: 900)
              == GridThumbnailSize.current.columns(forWidth: 900,
                                                   spacing: PhotoGridView.spacing,
                                                   inset: PhotoGridView.inset),
              "PhotoGridView 列数使用当前记住的缩图尺寸")
        check(MediaSummaryIndex.formatDate("2024:01:02 03:04:05") == "2024-01-02 03:04",
              "网格简要信息把 EXIF 日期转为可读格式")
        let exposure = MediaSummaryIndex.formatExposure(iso: [100], aperture: 6.3,
                                                        shutter: 1.0 / 60.0, focal: 50)
        check(exposure?.contains("ISO100") == true && exposure?.contains("F6.3") == true
              && exposure?.contains("50mm") == true, "网格曝光摘要含 ISO / 光圈 / 焦距")
        check(MediaSummary(date: "a", model: "b", lens: "c", exposure: "d").lines.count == 4,
              "网格每格最多 4 行简要 EXIF")

        // 1.10b 网格缩略图尺寸滑杆（1.8.2）
        let gridDefault = GridThumbnailSize()
        check(gridDefault.width == 168 && gridDefault.thumbWidth == 152
              && gridDefault.thumbHeight == 104 && gridDefault.cellHeight == 188,
              "默认缩图尺寸与 1.8.1 静态布局一致（单元 168×188，缩图 152×104）")
        check(gridDefault.thumbFrame == NSRect(x: 8, y: 76, width: 152, height: 104)
              && gridDefault.badgeFrame.origin.x == 130 && gridDefault.badgeFrame.origin.y == 164,
              "默认缩图 / 角标 frame 保持原像素位置")
        check(GridThumbnailSize.clamped(20) == 96 && GridThumbnailSize.clamped(999) == 320
              && GridThumbnailSize.clamped(169) == 168
              && GridThumbnailSize.clamped(.nan) == 168,
              "滑杆值夹到 96–320、对齐 4px 且非法值回退默认")
        let smallGrid = GridThumbnailSize(width: 96)
        let largeGrid = GridThumbnailSize(width: 320)
        check(smallGrid.thumbHeight < gridDefault.thumbHeight
              && largeGrid.thumbHeight > gridDefault.thumbHeight
              && smallGrid.cellHeight < largeGrid.cellHeight,
              "缩图高度与单元高度随滑杆单调变化")
        check(largeGrid.columns(forWidth: 900) < gridDefault.columns(forWidth: 900)
              && smallGrid.columns(forWidth: 900) > gridDefault.columns(forWidth: 900)
              && largeGrid.columns(forWidth: 100) == 1,
              "放大缩图减少列数、缩小缩图增加列数、极窄宽度至少 1 列")
        check(GridThumbnailSize.defaultsKey == "PhotoScope.gridThumbnailSize"
              && GridThumbnailSize.didChangeNotification.rawValue == "PhotoScope.gridThumbnailSizeDidChange"
              && gridDefault.statusText == "缩略图 168 px",
              "尺寸偏好键、刷新通知与状态文案固定")
        check(PhotoGridView.itemWidth == GridThumbnailSize.current.width
              && PhotoGridView.itemHeight == GridThumbnailSize.current.cellHeight,
              "网格静态尺寸入口改为读取当前滑杆值")
        let sizeControl = ThumbnailSizeControl()
        check(sizeControl.sliderRange.min == Double(GridThumbnailSize.minWidth)
              && sizeControl.sliderRange.max == Double(GridThumbnailSize.maxWidth)
              && sizeControl.sliderValue == Double(GridThumbnailSize.current.width),
              "滑杆范围 96–320 且初值取当前偏好")
        sizeControl.debugSet(width: 240)
        check(sizeControl.currentSize.width == 240 && sizeControl.sliderValue == 240,
              "可模拟拖动滑杆到指定像素值")

        // 1.10c 拍照对焦点（1.8.3）：MakerNote 坐标解析、方向映射、绿框几何
        let sonyTags: [String: Any] = [
            "IFD0:Make": "SONY", "IFD0:Model": "ILCE-6700", "IFD0:Orientation": 1,
            "File:ImageWidth": 6192, "File:ImageHeight": 4128,
            "Sony:FocusLocation": "6192 4128 2883 1014",
            "Sony:FocusFrameSize": "97 97 257"
        ]
        let sonyFocus = FocusPointReader.parse(sonyTags)
        check(sonyFocus?.source == "Sony FocusLocation" && sonyFocus?.boxes.count == 1,
              "Sony FocusLocation 解析为 1 个对焦框")
        if let box = sonyFocus?.boxes.first?.rect {
            check(abs(box.midX - 2883.0 / 6192.0) < 0.001
                  && abs(box.midY - 1014.0 / 4128.0) < 0.001
                  && abs(box.width - 97.0 / 6192.0) < 0.001
                  && abs(box.height - 97.0 / 4128.0) < 0.001,
                  "Sony 画幅 / 中心 / 框尺寸按整幅像素归一化")
        } else { check(false, "Sony 对焦框非空") }
        check(FocusPointReader.parse(["Sony:FocusLocation": "6192 4128 2883 1014"])?.boxes.first?.rect.width ?? 0 > 0,
              "缺 FocusFrameSize 时用默认框尺寸")
        check(FocusPointReader.parse(["File:ImageWidth": 2000, "File:ImageHeight": 1000,
                                     "ExifIFD:SubjectArea": "1000 500 200 150"])?.source
              == "EXIF SubjectArea", "标准 EXIF SubjectArea 兜底")

        let canonTags: [String: Any] = [
            "IFD0:Make": "Canon", "IFD0:Model": "EOS R5",
            "Canon:AFImageWidth": 4000, "Canon:AFImageHeight": 3000,
            "Canon:AFAreaXPositions": "0 500 -500", "Canon:AFAreaYPositions": "0 300 -300",
            "Canon:AFAreaWidths": "100 100 100", "Canon:AFAreaHeights": "80 80 80",
            "Canon:AFPointsInFocus": "2 0"
        ]
        let canonFocus = FocusPointReader.parse(canonTags)
        check(canonFocus?.source == "Canon AFInfo" && canonFocus?.boxes.count == 1,
              "Canon 合焦位掩码选中 1 个对焦点")
        if let box = canonFocus?.boxes.first?.rect {
            check(abs(box.midX - 0.625) < 0.001 && abs(box.midY - 0.4) < 0.001,
                  "Canon 中心原点与 EOS 的 Y 轴向上已换算")
        } else { check(false, "Canon 对焦框非空") }
        check(FocusPointReader.bitIndexes("0 2") == [17], "16 位位掩码按低位在前解码")

        let nikonTags: [String: Any] = [
            "IFD0:Make": "NIKON CORPORATION", "IFD0:Model": "NIKON Z 8",
            "Nikon:AFImageWidth": 1000, "Nikon:AFImageHeight": 800,
            "Nikon:AFAreaXPosition": 250, "Nikon:AFAreaYPosition": 200,
            "Nikon:AFAreaWidth": 100, "Nikon:AFAreaHeight": 80
        ]
        check(FocusPointReader.parse(nikonTags)?.source == "Nikon AFInfo2",
              "Nikon AFInfo2 区域坐标可解析")
        check(FocusPointReader.parse(["IFD0:Make": "Apple"]) == nil,
              "无 MakerNote / 无 SubjectArea 时返回 nil（提示没有对焦点）")
        check(FocusPointReader.numbers("97 97 257") == [97, 97, 257]
              && FocusPointReader.numbers([1, 2.5]) == [1, 2.5],
              "exiftool 空格分隔数组与 JSON 数组都能解析")

        let rotated = FocusGeometry.rect(CGRect(x: 0.2, y: 0.3, width: 0.1, height: 0.2),
                                         orientation: 6, quarterTurns: 0)
        check(abs(rotated.minX - 0.5) < 1e-6 && abs(rotated.minY - 0.2) < 1e-6
              && abs(rotated.width - 0.2) < 1e-6 && abs(rotated.height - 0.1) < 1e-6,
              "EXIF 方向 6（顺时针 90°）同步旋转对焦框并交换宽高")
        check(FocusGeometry.point(CGPoint(x: 0.25, y: 0.5), orientation: 1, quarterTurns: 1)
              == CGPoint(x: 0.5, y: 0.25), "用户追加旋转也参与坐标映射")
        let overlayBounds = NSRect(x: 0, y: 0, width: 1000, height: 500)
        let overlayFrame = FocusOverlayView.frame(
            for: FocusBox(rect: CGRect(x: 0.5, y: 0.5, width: 0.01, height: 0.01)),
            in: overlayBounds, magnification: 0.25)
        check(abs(FocusOverlayView.lineWidth(for: 0.25) - 10) < 0.001
              && abs(overlayFrame.width - 104) < 0.001
              && abs(overlayFrame.height - 104) < 0.001,
              "绿框线宽与最小尺寸按放大倍率反向换算，屏幕上保持固定粗细")
        check(FocusSettings.defaultsKey == "PhotoScope.showFocusPoints"
              && FocusPointReader.arguments(for: URL(fileURLWithPath: "/tmp/a.jpg")).last == "/tmp/a.jpg"
              && FocusPointReader.tagArguments.contains("-FocusLocation"),
              "开关偏好键与 exiftool 参数包含对焦标签")

        // 1.12 照片初选（1.8.4）：EXIF 物理事实、锐度信号、硬门槛、连拍分组、复位
        let fakeItem = MediaItem(url: URL(fileURLWithPath: "/tmp/PhotoScopeSelfTest/DSC08474.jpg"),
                                 kind: .image, byteCount: 1024, modifiedAt: nil)
        let gateProps: [String: Any] = [
            "{Exif}": [
                "DateTimeOriginal": "2026:12:23 09:14:51",
                "SubSecTimeOriginal": "37",
                "ExposureTime": 0.001,          // 1/1000s，快于 1/400s 安全快门
                "ISOSpeedRatings": [400],
                "FocalLength": 400.0,
                "LensModel": "FE 200-600mm"
            ] as [String: Any],
            "{TIFF}": ["Model": "ILCE-6700"] as [String: Any]
        ]
        let gateFacts = CaptureFactsReader.parse(gateProps, item: fakeItem)
        check(gateFacts.model == "ILCE-6700" && gateFacts.shutter == 0.001
              && gateFacts.iso == 400 && gateFacts.focalLength == 400,
              "初选读取 EXIF 拍摄时间 / 快门 / ISO / 焦距")
        check(gateFacts.captureDate != nil && gateFacts.subsecond == "37"
              && CaptureFactsReader.preciseDate(gateFacts) != nil,
              "亚秒时间可补到拍摄时间（连拍分组用）")
        check(gateFacts.safeShutter == 1.0 / 400 && gateFacts.shakeRisk == 0
              && gateFacts.noiseRisk == 0, "1/200s @ 400mm 无手抖风险、ISO400 无噪声风险")
        check(CaptureFactsReader.trailingNumber(in: "DSC08474.jpg") == 8474
              && CaptureFactsReader.trailingNumber(in: "DSC08474-1.jpeg") == 1,
              "文件名末尾数字序号可解析")
        var risky = gateFacts
        risky.shutter = 1.0 / 30
        risky.iso = 12800
        check(risky.shakeRisk > 0.5 && risky.noiseRisk > 0.5 && risky.riskReasons.count == 2,
              "1/30s @ 400mm 与 ISO12800 生成可解释的物理风险证据")
        check(CaptureFactsReader.date("2026:12:23 09:14:51") != nil
              && CaptureFactsReader.date("bad") == nil, "EXIF 日期格式解析")

        check(TechnicalGate.percentile(of: [1, 2, 3, 4, 5], at: 0) == 0
              && TechnicalGate.percentile(of: [1, 2, 3, 4, 5], at: 4) == 1
              && TechnicalGate.percentile(of: [1, 2, 3, 4, 5], at: 2) == 0.5,
              "批内百分位首尾与中位正确")
        check(TechnicalGate.percentile(ofValue: 1, in: [1, 1, 1, 9]) == 1.0 / 3,
              "并列值取平均名次")
        check(TechnicalGate.classify(sharpness: 80, percentile: 0.9,
                                    facts: gateFacts, measured: true).verdict == .kept,
              "锐度高且批内靠前的照片保留")
        check(TechnicalGate.classify(sharpness: 3, percentile: 0.02,
                                    facts: gateFacts, measured: true).verdict == .rejected,
              "锐度低且批内垫底才剔除")
        check(TechnicalGate.classify(sharpness: 3, percentile: 0.8,
                                    facts: gateFacts, measured: true).verdict == .kept,
              "整批都糊时不会按配额误杀（保守策略）")
        check(TechnicalGate.classify(sharpness: 0, percentile: 0,
                                    facts: gateFacts, measured: false).verdict == .kept,
              "无法测量锐度的视频 / 特殊格式不判废")

        let t0 = CaptureFactsReader.date("2026:12:23 09:14:51")!
        func burstFacts(_ offset: TimeInterval, _ dir: String = "/tmp/PhotoScopeSelfTest") -> CaptureFacts {
            var f = CaptureFacts(captureDate: t0.addingTimeInterval(offset), model: "ILCE-6700",
                                 directory: dir)
            f.subsecond = "00"
            return f
        }
        check(BurstGrouper.isSameBurst(burstFacts(0), burstFacts(1)),
              "1 秒间隔 / 同目录 / 同机型判为同一次连拍")
        check(!BurstGrouper.isSameBurst(burstFacts(0), burstFacts(30))
              && !BurstGrouper.isSameBurst(burstFacts(0), burstFacts(1, "/tmp/other")),
              "间隔过大或跨目录不并组")
        let burstFactsArray = [burstFacts(0), burstFacts(0.5), burstFacts(1.0), burstFacts(40)]
        let groups = BurstGrouper.groups(burstFactsArray, eligible: Set(0...3),
                                         sharpness: [10, 90, 40, 5])
        check(groups.count == 1 && groups[0].members.count == 3
              && groups[0].representative == 1,
              "连拍分组只保留 3 张成组，并选锐度最高的作为代表")

        // 合成像素：上半部高频条纹、下半部纯灰，验证锐度信号与主体窗口方向。
        let sw = 64, sh = 64
        var stripe = [UInt8](repeating: 128, count: sw * sh)
        for y in 0..<(sh / 2) {
            for x in 0..<sw { stripe[y * sw + x] = (x % 2 == 0) ? 0 : 255 }
        }
        let full = CGRect(x: 0, y: 0, width: sw, height: sh)
        let sharpVar = SharpnessMeter.variance(pixels: stripe, width: sw, height: sh, rect: full)
        let flatVar = SharpnessMeter.variance(pixels: [UInt8](repeating: 128, count: sw * sh),
                                              width: sw, height: sh, rect: full)
        check(sharpVar > flatVar && flatVar == 0, "拉普拉斯方差区分清晰条纹与纯色块")
        let blurred = SharpnessMeter.boxBlur(stripe, width: sw, height: sh)
        check(SharpnessMeter.variance(pixels: blurred, width: sw, height: sh, rect: full) < sharpVar,
              "3×3 降噪抑制高频噪声但降低响应")
        if let stripeImage = makeSelfTestGrayImage(width: sw, height: sh, pixels: stripe) {
            let top = SharpnessMeter.measure(stripeImage,
                                             boxes: [CGRect(x: 0, y: 0, width: 1, height: 0.45)])
            let bottom = SharpnessMeter.measure(stripeImage,
                                                boxes: [CGRect(x: 0, y: 0.55, width: 1, height: 0.45)])
            check((top?.subject ?? 0) > (bottom?.subject ?? 0) * 2
                  && top?.hasSubjectWindow == true,
                  "对焦点开窗落在主体时锐度明显更高（归一化坐标 y 向下）")
            check((top?.topTiles ?? 0) > 0, "top 20% 分块不受大面积纯色背景拖累")
        } else {
            check(false, "可构造合成灰阶图用于锐度自检")
        }

        // 复位：临时偏好域，不污染真实用户偏好。
        let suiteName = "PhotoScope.SelfTest.\(ProcessInfo.processInfo.processIdentifier)"
        let tempDefaults = UserDefaults(suiteName: suiteName)!
        tempDefaults.removePersistentDomain(forName: suiteName)
        let previousDefaults = CullingStore.defaults
        CullingStore.defaults = tempDefaults
        let base = URL(fileURLWithPath: "/tmp/PhotoScopeSelfTest/rolling")
        let urlA = base.appendingPathComponent("a.jpg")
        let urlB = base.appendingPathComponent("b.jpg")
        let urlC = base.appendingPathComponent("sub/c.jpg")
        let record = CullingRecord(verdict: .pick, sharpness: 42, percentile: 0.8,
                                   group: 0, isRepresentative: true,
                                   reasons: ["锐度 42.0"], analyzedAt: 0)
        CullingStore.merge([urlA.path: record, urlB.path: record, urlC.path: record])
        check(CullingStore.count(in: base) == 3 && CullingStore.record(for: urlC)?.verdict == .pick,
              "初选记录按目录前缀索引（含递归子目录）")
        check(CullingBadge.style(for: urlA, isVideo: false, turns: 1)?.text == "★ 精选",
              "精选角标优先于旋转角标")
        check(CullingStore.reset(directory: base) == 3
              && CullingStore.record(for: urlA) == nil
              && CullingBadge.style(for: urlA, isVideo: false, turns: 1)?.text == "90°",
              "复位清除同目录全部评星 / 初选信息并恢复原有角标")
        check(CullingStore.reset(directory: base) == 0, "重复复位安全返回 0")
        CullingStore.defaults = previousDefaults
        tempDefaults.removePersistentDomain(forName: suiteName)
        check(CullingStore.defaultsKey == "PhotoScope.cullingRecords"
              && CullingSummary(total: 3, analyzed: 3, rejected: 1, groups: 1).text.contains("剔除 1"),
              "初选偏好键与汇总文案")

        // 1.13 任意裁剪 + 图片文字识别（1.8.5）：归一化几何、像素映射、EXIF 迁移、OCR 文本规整
        check(CropFormat.allCases.map(\.rawValue) == ["jpg", "png"], "裁剪输出格式 JPG / PNG")
        check(CropFormat.from(URL(fileURLWithPath: "/tmp/a.PNG")) == .png
              && CropFormat.from(URL(fileURLWithPath: "/tmp/a.jpeg")) == .jpg,
              "保存路径扩展名推断格式（大小写不敏感）")
        check(CropGeometry.normalized(URL(fileURLWithPath: "/tmp/a.txt"), format: .png).lastPathComponent == "a.png"
              && CropGeometry.normalized(URL(fileURLWithPath: "/tmp/a"), format: .jpg).lastPathComponent == "a.jpg",
              "裁剪输出自动补全 / 修正扩展名")
        let cropItem = MediaItem(url: URL(fileURLWithPath: "/tmp/DSC0001.ARW"),
                                 kind: .image, byteCount: 0, modifiedAt: nil)
        check(CropGeometry.suggestedName(for: cropItem, format: .jpg) == "DSC0001-crop.jpg"
              && CropGeometry.suggestedName(for: cropItem, format: .png) == "DSC0001-crop.png",
              "裁剪默认文件名带 -crop 后缀")
        let clampedCrop = CropGeometry.clamped(CGRect(x: -0.2, y: 0.3, width: 1.5, height: 0.9))
        check(abs(clampedCrop.minX) < 1e-6 && abs(clampedCrop.width - 1.0) < 1e-6
              && abs(clampedCrop.minY - 0.3) < 1e-6 && abs(clampedCrop.height - 0.7) < 1e-6,
              "归一化选区裁到画面内（负起点 / 超界尺寸）")
        let reversedDrag = CropGeometry.normalized(start: CGPoint(x: 300, y: 200),
                                                   end: CGPoint(x: 100, y: 50),
                                                   in: CGSize(width: 400, height: 200))
        check(abs(reversedDrag.rect.minX - 0.25) < 1e-6 && abs(reversedDrag.rect.minY - 0.25) < 1e-6
              && abs(reversedDrag.rect.width - 0.5) < 1e-6 && abs(reversedDrag.rect.height - 0.75) < 1e-6,
              "反向拖拽同样得到正的归一化矩形")
        let pixelCrop = CropGeometry.pixelRect(CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5),
                                               width: 4000, height: 3000)
        check(pixelCrop == CGRect(x: 1000, y: 750, width: 2000, height: 1500),
              "归一化选区换算为整数像素矩形")
        check(CropGeometry.pixelRect(CGRect(x: 0.99, y: 0.99, width: 1.0, height: 1.0),
                                     width: 400, height: 300) == CGRect(x: 396, y: 297, width: 4, height: 3),
              "越界像素矩形被夹紧且至少 1×1")
        let oriented = CropGeometry.orientedPixelSize(raw: CGSize(width: 6000, height: 4000),
                                                       orientation: 6, quarterTurns: 0)
        check(oriented == CGSize(width: 4000, height: 6000), "EXIF 方向 6 交换原始宽高")
        check(CropGeometry.orientedPixelSize(raw: CGSize(width: 6000, height: 4000),
                                             orientation: 1, quarterTurns: 1)
              == CGSize(width: 4000, height: 6000), "用户 90° 旋转交换宽高")
        check(CropRect(rect: CGRect(x: 0.1, y: 0.1, width: 0.001, height: 0.3)).isEmpty,
              "过小的选区视为误点")
        check(CropRect.full.summary().contains("裁剪"), "选区摘要文案")

        if let strip = makeStripImage() {
            let right = CropExporter.crop(strip, cropRect: CropRect(rect: CGRect(x: 0.5, y: 0, width: 0.5, height: 1)))
            check(right?.width == 1 && right.flatMap({ pixel(of: $0, x: 0, y: 0) }).map(isGreen) == true,
                  "裁剪右半幅得到绿色像素（CGImage 左上原点坐标系）")
            let left = CropExporter.crop(strip, cropRect: CropRect(rect: CGRect(x: 0, y: 0, width: 0.5, height: 1)))
            check(left.flatMap({ pixel(of: $0, x: 0, y: 0) }).map(isRed) == true,
                  "裁剪左半幅得到红色像素")
            check(CropExporter.crop(strip, cropRect: .empty) == nil, "空选区不执行裁剪")
        } else { check(false, "合成条纹图可用于裁剪验证") }
        let pngProps = CropExporter.pngProperties([
            kCGImageDestinationLossyCompressionQuality as String: 0.9,
            "{Exif}": ["DateTimeOriginal": "2026:12:25 10:00:00"]
        ])
        check(pngProps[kCGImageDestinationLossyCompressionQuality as String] == nil
              && (pngProps["{Exif}"] as? [String: Any])?["DateTimeOriginal"] as? String == "2026:12:25 10:00:00",
              "PNG 属性去掉有损质量键但保留 EXIF")
        check(CropExporter.groupCount(pngProps) == 1, "元数据组数统计")
        check(CropExportError.overwriteSource.errorDescription?.contains("相同") == true,
              "覆盖原文件时给出明确错误")

        check(OCRReader.preferredLanguages(["en-US", "fr-FR", "zh-Hans", "zh-Hant"])
              == ["zh-Hans", "en-US"], "OCR 语言取系统支持交集，中文优先且不加载多余语言模型")
        check(OCRReader.preferredLanguages(["fr-FR"]).isEmpty, "不支持中文时不强行设置语言")
        check(OCRReader.isCJK("照") && OCRReader.isCJK("，") && !OCRReader.isCJK("A"),
              "CJK 字符判定")
        check(OCRReader.needsSpace(between: "Photo", and: "Scope")
              && !OCRReader.needsSpace(between: "深圳", and: "湾"),
              "英文间补空格，中文间不加空格")
        func ocrLine(_ text: String, _ x: CGFloat, _ y: CGFloat) -> OCRLine {
            OCRLine(text: text, confidence: 0.9,
                    boundingBox: CGRect(x: x, y: y, width: 0.18, height: 0.05))
        }
        let ocrLines = [
            ocrLine("Scope", 0.6, 0.8), ocrLine("Photo", 0.1, 0.8),
            ocrLine("深圳", 0.5, 0.4), ocrLine("湾", 0.1, 0.4)
        ]
        check(OCRReader.orderedText(ocrLines) == "Photo Scope\n湾深圳",
              "OCR 结果按从上到下、从左到右整理为可复制文本")
        check(OCRReader.orderedText([]).isEmpty, "无识别结果时返回空文本")
        check(OCRResult(lines: ocrLines, text: "x", pixelSize: .zero, elapsed: 0).summary.contains("4 行"),
              "OCR 结果汇总含行数")

        let overlay = CropOverlayView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        overlay.isInteractive = true
        overlay.sourcePixelSize = CGSize(width: 4000, height: 3000)
        let dragged = overlay.debugSimulateDrag(start: CGPoint(x: 50, y: 50),
                                                 end: CGPoint(x: 250, y: 200))
        // 合成事件给的是窗口坐标（y 向上），flipped 叠加层转换后 y 向下：
        // (50,50)→(50,250)、(250,200)→(250,100)，故 minY=100/300。
        check(abs(dragged.rect.minX - 0.125) < 1e-6 && abs(dragged.rect.minY - 1.0 / 3.0) < 1e-6
              && abs(dragged.rect.width - 0.5) < 1e-6 && abs(dragged.rect.height - 0.5) < 1e-6,
              "合成鼠标拖拽（窗口坐标 → flipped 视图）得到正确的归一化选区")
        check(CropOverlayView.lineWidth(for: 2) < CropOverlayView.lineWidth(for: 0.5)
              && CropOverlayView.fontSize(for: 2) < CropOverlayView.fontSize(for: 0.5),
              "裁剪框线宽 / 标签按倍率反向换算保持屏幕尺寸")

        // 1.8.6 选区可移动 / 缩放：八个把手、命中顺序、纯函数与真实鼠标链路
        let hitBox = CGRect(x: 0.2, y: 0.2, width: 0.4, height: 0.4)
        let hitSize = CGSize(width: 400, height: 300)
        check(CropHandle.allCases.count == 8 && CropHandle.topLeft.isCorner
              && !CropHandle.left.isCorner && !CropHandle.top.isCorner,
              "四个角把手 + 四个边中点把手")
        let bottomRightHandle = CropGeometry.handlePoint(.bottomRight, in: hitBox)
        let rightHandle = CropGeometry.handlePoint(.right, in: hitBox)
        check(abs(bottomRightHandle.x - 0.6) < 1e-6 && abs(bottomRightHandle.y - 0.6) < 1e-6
              && abs(rightHandle.x - 0.6) < 1e-6 && abs(rightHandle.y - 0.4) < 1e-6,
              "把手位置由归一化矩形推导")
        check(CropGeometry.hitHandle(point: CGPoint(x: 80, y: 60), rect: hitBox,
                                     in: hitSize, tolerance: 10) == .topLeft
              && CropGeometry.hitHandle(point: CGPoint(x: 160, y: 60), rect: hitBox,
                                        in: hitSize, tolerance: 10) == .top
              && CropGeometry.hitHandle(point: CGPoint(x: 200, y: 120), rect: hitBox,
                                        in: hitSize, tolerance: 10) == nil,
              "四角优先命中、边中点命中、框内不误判为把手")
        let movedBox = CropGeometry.moved(hitBox, from: .zero,
                                          to: CGPoint(x: 80, y: 30), in: hitSize)
        check(abs(movedBox.minX - 0.4) < 1e-6 && abs(movedBox.minY - 0.3) < 1e-6
              && abs(movedBox.width - 0.4) < 1e-6 && abs(movedBox.height - 0.4) < 1e-6,
              "整框平移保持尺寸")
        let stuckBox = CropGeometry.moved(hitBox, from: .zero,
                                          to: CGPoint(x: 1000, y: -1000), in: hitSize)
        check(abs(stuckBox.maxX - 1.0) < 1e-6 && abs(stuckBox.minY) < 1e-6
              && abs(stuckBox.width - 0.4) < 1e-6,
              "平移到边界时贴边停下，不越界也不缩框")
        let grownBox = CropGeometry.resized(hitBox, handle: .bottomRight,
                                            to: CGPoint(x: 320, y: 240),
                                            in: hitSize, minimum: 8)
        check(abs(grownBox.minX - 0.2) < 1e-6 && abs(grownBox.minY - 0.2) < 1e-6
              && abs(grownBox.width - 0.6) < 1e-6 && abs(grownBox.height - 0.6) < 1e-6,
              "拖右下角把手放大，左上角固定")
        let edgeBox = CropGeometry.resized(hitBox, handle: .top,
                                           to: CGPoint(x: 200, y: 30),
                                           in: hitSize, minimum: 8)
        check(abs(edgeBox.minX - 0.2) < 1e-6 && abs(edgeBox.width - 0.4) < 1e-6
              && abs(edgeBox.minY - 0.1) < 1e-6 && abs(edgeBox.maxY - 0.6) < 1e-6,
              "拖上边中点只改高度，横向与下边不动")
        let crossedBox = CropGeometry.resized(hitBox, handle: .topLeft,
                                              to: CGPoint(x: 400, y: 300),
                                              in: hitSize, minimum: 8)
        check(crossedBox.width > 0 && crossedBox.height > 0
              && crossedBox.minX < hitBox.maxX && crossedBox.minY < hitBox.maxY
              && crossedBox.width <= 0.021 && crossedBox.height <= 0.028,
              "把手越过对边时钳到最小尺寸，不翻转成反向矩形")

        // 同一个 overlay 上连续三次合成拖拽：框内移动 → 角把手缩放 → 框外重画。
        // 窗口坐标 y 向上，flipped 叠加层 y = 300 - windowY。
        let afterMove = overlay.debugSimulateDrag(start: CGPoint(x: 100, y: 150),
                                                  end: CGPoint(x: 150, y: 120))
        check(abs(afterMove.rect.minX - 0.25) < 1e-6
              && abs(afterMove.rect.minY - (1.0 / 3.0 + 0.1)) < 1e-6
              && abs(afterMove.rect.width - 0.5) < 1e-6
              && abs(afterMove.rect.height - 0.5) < 1e-6,
              "框内拖拽走真实鼠标链路整体移动选区")
        let afterResize = overlay.debugSimulateDrag(start: CGPoint(x: 300, y: 20),
                                                    end: CGPoint(x: 340, y: 10))
        check(abs(afterResize.rect.minX - 0.25) < 1e-6
              && abs(afterResize.rect.minY - (1.0 / 3.0 + 0.1)) < 1e-6
              && abs(afterResize.rect.width - 0.6) < 1e-6
              && abs(afterResize.rect.height - (160.0 / 300.0)) < 1e-6,
              "拖右下角把手走真实鼠标链路缩放选区")
        let redrawn = overlay.debugSimulateDrag(start: CGPoint(x: 10, y: 280),
                                                end: CGPoint(x: 50, y: 240))
        check(abs(redrawn.rect.minX - 0.025) < 1e-6
              && abs(redrawn.rect.width - 0.1) < 1e-6,
              "框外拖拽仍然重新画框")
        check(overlay.debugDescriptionText().contains("handles=8"),
              "叠加层诊断输出包含把手数量")

        // 1.11 轨迹解析与 GPS 写入（GPX / TCX、小米伪 Z 修正、匹配、写入参数）
        let zulu = GPSTrack.parseTime("2026-09-26T09:34:29.000Z")
        check(zulu.map { GPSTrack.utcString($0) } == "2026-09-26 09:34:29",
              "轨迹 Z 时间默认按真 UTC 墙钟解释")
        check(GPSTrack.parseTime("2026-09-26T09:34:29.000Z", xiaomiCorrection: true)
                .map { GPSTrack.utcString($0) } == "2026-09-26 01:34:29",
              "小米修正把伪 Z 的北京时间减 8 小时")
        check(GPSTrack.parseTime("2026-09-26T09:34:29.000z") == zulu,
              "小写 z / 小数秒时间解析与大写 Z 一致")
        let offsetTime = GPSTrack.parseTime("2026-09-26T09:34:29+08:00")
        check(offsetTime.map { GPSTrack.utcString($0) } == "2026-09-26 01:34:29",
              "带数字偏移的时间按偏移真换算成 UTC")
        check(GPSTrack.parseTime("2026-09-26T09:34:29+08:00", xiaomiCorrection: true) == offsetTime,
              "小米修正不影响带数字偏移的时间")
        check(GPSTrack.parseTime("2026-09-26 09:34:29").map { GPSTrack.utcString($0) }
              == "2026-09-26 09:34:29", "空格分隔 / 缺时区后缀的时间可解析")
        check(GPSTrack.parseTime("not-a-time") == nil, "非法轨迹时间返回 nil")
        check(GPSTrack.beijingString(zulu!) == "2026-09-26 17:34:29",
              "轨迹时间可按 +8 显示北京时间供人工核对")

        let gpx = """
        <?xml version="1.0"?><gpx version="1.1" creator="test">
          <trk><trkseg>
            <trkpt lat="34.223122" lon="117.185898"><ele>123.4</ele><time>2026-09-26T09:34:29Z</time></trkpt>
            <trkpt lat="34.223123" lon="117.185899"><ele>124.0</ele><time>2026-09-26T09:34:31Z</time></trkpt>
            <trkpt lat="34.223124" lon="117.185900"><time>2026-09-26T09:34:33Z</time></trkpt>
          </trkseg></trk>
        </gpx>
        """
        let gpxPoints = GPSTrack.parse(data: Data(gpx.utf8), format: .gpx, xiaomiCorrection: false)
        check(gpxPoints.count == 3, "GPX 解析出 3 个 trkpt")
        check(gpxPoints.first?.altitude == 123.4 && gpxPoints.last?.altitude == nil,
              "GPX 海拔可选读取")
        let gpxInfo = GPSTrack.info(for: gpxPoints, url: URL(fileURLWithPath: "/tmp/a.gpx"), format: .gpx)
        check(gpxInfo.withTime == 3 && gpxInfo.withAltitude == 2
              && gpxInfo.samples.count == GPSTrack.previewSampleCount,
              "轨迹统计含时间点数 / 海拔点数 / 前 3 条预览")
        let correctedGPX = GPSTrack.parse(data: Data(gpx.utf8), format: .gpx, xiaomiCorrection: true)
        check(correctedGPX.first?.time.map { GPSTrack.utcString($0) } == "2026-09-26 01:34:29",
              "小米修正同时作用于 GPX 全部 Z 时间点")

        let tcx = """
        <TrainingCenterDatabase><Activities><Activity><Lap><Track>
          <Trackpoint><Time>2026-09-26T09:34:29Z</Time><Position>
            <LatitudeDegrees>34.223122</LatitudeDegrees>
            <LongitudeDegrees>117.185898</LongitudeDegrees>
            <AltitudeMeters>2478.5</AltitudeMeters>
          </Position></Trackpoint>
          <Trackpoint><Time>2026-09-26T09:34:31Z</Time>
            <LatitudeDegrees>34.223123</LatitudeDegrees>
            <LongitudeDegrees>117.185899</LongitudeDegrees>
            <AltitudeMeters>2479.0</AltitudeMeters>
          </Trackpoint>
        </Track></Lap></Activity></Activities></TrainingCenterDatabase>
        """
        let tcxPoints = GPSTrack.parse(data: Data(tcx.utf8), format: .tcx, xiaomiCorrection: false)
        check(tcxPoints.count == 2, "TCX 解析出 2 个 Trackpoint")
        check(tcxPoints[0].altitude == 2478.5 && tcxPoints[1].altitude == 2479.0,
              "TCX 两种海拔布局（Position 内 / 直接子元素）都能读")
        check(tcxPoints[0].rawTime == "2026-09-26T09:34:29Z", "TCX 原始时间文本保留供预览")
        check(GPSTrack.parse(data: Data(tcx.utf8), format: .tcx, xiaomiCorrection: true)
                .first?.time.map { GPSTrack.utcString($0) } == "2026-09-26 01:34:29",
              "TCX 小米时间修正生效")

        // 1.6 FIT 二进制轨迹（合成样本：大小端 / 压缩时间戳 / 无效值 / 小米修正隔离）
        let fitLE = syntheticFIT(bigEndian: false, compressedSecond: false)
        let fitBE = syntheticFIT(bigEndian: true, compressedSecond: false)
        let fitCompressed = syntheticFIT(bigEndian: false, compressedSecond: true)
        check(FITTrackParser.hasValidHeader(fitLE)
              && !FITTrackParser.hasValidHeader(Data(fitLE.dropFirst(3))),
              "FIT 文件头魔数与数据长度校验")
        let lePoints = GPSTrack.parse(data: fitLE, format: .fit, xiaomiCorrection: false)
        let bePoints = GPSTrack.parse(data: fitBE, format: .fit, xiaomiCorrection: false)
        check(lePoints.count == 2 && bePoints.count == 2,
              "FIT 大端 / 小端样本各解析出 2 个 record 点")
        check(lePoints.first?.time.map { GPSTrack.utcString($0) } == "2026-10-04 02:15:09"
              && bePoints.first?.time.map { GPSTrack.utcString($0) } == "2026-10-04 02:15:09",
              "FIT 时间戳按 FIT epoch(1989-12-31) 还原为 UTC")
        check(abs((lePoints.first?.latitude ?? 0) - 34.227386) < 1e-6
              && abs((lePoints.first?.longitude ?? 0) - 117.161217) < 1e-6
              && abs((bePoints.first?.latitude ?? 0) - 34.227386) < 1e-6,
              "FIT semicircles 坐标换算成度（大小端结果一致）")
        check(lePoints.first?.altitude == 34.0 && lePoints.last?.altitude == nil,
              "FIT 海拔 scale/offset 换算，0xFFFF 无效值不写入")
        check(lePoints.first?.rawTime == "2026-10-04T02:15:09Z"
              && lePoints.first?.timeIsBinary == true,
              "FIT 生成等价 rawTime 文本并标记二进制时间")
        let correctedFIT = GPSTrack.parse(data: fitLE, format: .fit, xiaomiCorrection: true)
        check(correctedFIT.first?.time.map { GPSTrack.utcString($0) } == "2026-10-04 02:15:09",
              "小米伪 Z 修正不影响 FIT 二进制 UTC 时间")
        let compressedResult = FITTrackParser.parseDetailed(fitCompressed)
        check(compressedResult.compressedTimestampHeaders == 1
              && compressedResult.points.count == 2
              && compressedResult.points.last?.time.map { GPSTrack.utcString($0) } == "2026-10-04 02:15:10",
              "FIT 压缩时间戳头还原出第二点时间")
        let fitProbe = GPSTrack.parseTime("2026-10-04T02:15:09Z")!
        check(GPSTrack.nearest(to: fitProbe, in: lePoints)?.difference == 0,
              "FIT 点可直接参与最近时间匹配")
        let fitTemp = FileManager.default.temporaryDirectory
            .appendingPathComponent("PhotoScope-FIT-\(UUID().uuidString).bin")
        try? fitLE.write(to: fitTemp)
        check(GPSTrack.detectFormat(fitTemp) == .fit, "无扩展名文件按 .FIT 魔数识别")
        if let loaded = try? GPSTrack.load(url: fitTemp, xiaomiCorrection: false) {
            check(loaded.info.format == .fit && loaded.info.total == 2 && loaded.info.withTime == 2,
                  "GPSTrack.load 接受 FIT 并产出标准 TrackInfo")
        } else {
            check(false, "GPSTrack.load 接受 FIT 并产出标准 TrackInfo")
        }
        try? FileManager.default.removeItem(at: fitTemp)

        // 1.7 本机真实 FIT 回归（样本不存在时跳过，保证其它机器上自检也能跑）
        let realFIT = firstExistingURL(["/Volumes/machack2/download/photo_images/20261004/20261004健走_Z.fit",
                                         "/Volumes/machack2/download/20261004/20261004健走_Z.fit"])
        let realGPX = firstExistingURL(["/Volumes/machack2/download/photo_images/20261004/20261004健走_Z.gpx",
                                         "/Volumes/machack2/download/20261004/20261004健走_Z.gpx"])
        if let realFIT {
            do {
                let fit = try GPSTrack.load(url: realFIT, xiaomiCorrection: false)
                check(fit.info.total == 2400 && fit.info.withTime == 2400,
                      "真实 FIT（20261004 健走）解析出 2400 个带时间戳的点")
                let first = GPSTrack.sortedByTime(fit.points).first
                check(first?.time.map { GPSTrack.utcString($0) } == "2026-10-04 02:15:09"
                      && abs((first?.latitude ?? 0) - 34.227386) < 1e-5
                      && abs((first?.longitude ?? 0) - 117.161217) < 1e-5,
                      "真实 FIT 首点时间 / 坐标与独立解码结果一致")
                if let realGPX {
                    let gpx = try GPSTrack.load(url: realGPX, xiaomiCorrection: false)
                    let gpxFirst = GPSTrack.sortedByTime(gpx.points).first
                    check(gpx.info.total == fit.info.total
                          && gpxFirst?.time == first?.time
                          && abs((gpxFirst?.latitude ?? 0) - (first?.latitude ?? 0)) < 1e-5
                          && abs((gpxFirst?.longitude ?? 0) - (first?.longitude ?? 0)) < 1e-5,
                          "FIT 与同名 GPX 是同一条轨迹（点数 / 首点时间和坐标一致）")
                } else {
                    print("SKIP  同名 GPX 不存在，跳过 FIT/GPX 对照")
                }
            } catch {
                check(false, "真实 FIT 加载失败：\(error.localizedDescription)")
            }
        } else {
            print("SKIP  本机无真实 FIT 样本，跳过端到端对照")
        }
        let hikingFIT = firstExistingURL(["/Volumes/machack2/download/photo_images/20260728/Hiking_20260728_090715.fit",
                                           "/Volumes/machack2/download/20260728/Hiking_20260728_090715.fit"])
        if let hikingFIT {
            if let loaded = try? GPSTrack.load(url: hikingFIT, xiaomiCorrection: false) {
                check(loaded.info.total == 4041 && loaded.info.withTime == 4041,
                      "第二个真实 FIT（20260728 徒步）解析出 4041 个有效点")
                check(GPSTrack.sortedByTime(loaded.points).first?.time
                        .map { GPSTrack.utcString($0) } == "2026-07-28 01:07:19",
                      "第二个真实 FIT 首点时间正确")
            } else {
                check(false, "第二个真实 FIT 加载失败")
            }
        } else {
            print("SKIP  本机无第二个真实 FIT 样本")
        }

        let probeTime = GPSTrack.parseTime("2026-09-26T09:34:32Z")!
        let match = GPSTrack.nearest(to: probeTime, in: gpxPoints)
        check(match?.difference == 1 && match?.point.rawTime == "2026-09-26T09:34:31Z",
              "最近轨迹点按绝对时间差匹配（并列取先出现者）")
        check(GPSTrack.nearest(to: probeTime, in: [TrackPoint(latitude: 1, longitude: 1,
                                                             altitude: nil, time: nil,
                                                             rawTime: nil)]) == nil,
              "全部无时间戳时匹配返回 nil")
        let unsorted = Array(gpxPoints.reversed())
        check(GPSTrack.sortedByTime(unsorted).first?.rawTime == "2026-09-26T09:34:29Z",
              "轨迹点按时间升序排列")

        let photoTime = ExifTool.parseMediaTime("2026:07:28 09:12:45")
        check(photoTime?.utc == nil
              && photoTime.map { GPSTrack.utcString($0.wall) } == "2026-07-28 09:12:45",
              "照片 EXIF 时间按本地墙钟解析（不带偏移）")
        let videoTime = ExifTool.parseMediaTime("2026:09:26 09:36:02+08:00")
        check(videoTime?.utc.map { GPSTrack.utcString($0) } == "2026-09-26 01:36:02",
              "视频 QuickTimeUTC 带偏移时间真换算成 UTC")

        let positive = TrackPoint(latitude: 34.2, longitude: 117.1, altitude: 25.2,
                                  time: nil, rawTime: nil)
        let positiveArgs = ExifTool.gpsWriteArguments(point: positive, isVideo: false)
        check(positiveArgs.contains("-GPSLatitudeRef=N") && positiveArgs.contains("-GPSLongitudeRef=E")
              && positiveArgs.contains("-GPSAltitudeRef=Above Sea Level"),
              "GPS 写入参数含 N/E 与字符串海拔参考")
        let negative = TrackPoint(latitude: -34.2, longitude: -117.1, altitude: -12.5,
                                  time: nil, rawTime: nil)
        let negativeArgs = ExifTool.gpsWriteArguments(point: negative, isVideo: false)
        check(negativeArgs.contains("-GPSLatitudeRef=S") && negativeArgs.contains("-GPSLongitudeRef=W")
              && negativeArgs.contains("-GPSAltitudeRef=Below Sea Level")
              && negativeArgs.contains("-GPSAltitude=12.5"),
              "负坐标 / 负海拔写入 S/W 与 Below Sea Level")
        let videoArgs = ExifTool.gpsWriteArguments(point: positive, isVideo: true)
        check(videoArgs.contains("-Keys:GPSCoordinates=34.200000 117.100000")
              && !videoArgs.contains(where: { $0.contains("GPSAltitude") }),
              "视频写入只用两段 Keys:GPSCoordinates，不带海拔")
        let logName = GPSWriter.logFileName(date: GPSTrack.parseTime("2026-11-26T04:05:06Z")!)
        check(logName == "GPS写入日志_20261126_120506.log",
              "日志文件名为带时间戳的 .log（北京时间口径）")
        check(GPSTrack.detectFormat(URL(fileURLWithPath: "/tmp/t.GPX")) == .gpx
              && GPSTrack.detectFormat(URL(fileURLWithPath: "/tmp/t.tcx")) == .tcx
              && GPSTrack.detectFormat(URL(fileURLWithPath: "/tmp/t.fit")) == .fit,
              "轨迹格式按扩展名识别")
        check(GPSWriteOptions().tolerance == 30 && GPSWriteOptions().photoTimezoneHours == 8
              && GPSWriteOptions().backupBeforeWrite,
              "写入默认：容差 30s / UTC+8 / 默认开启备份")
        if ExifTool.isAvailable() {
            check(ExifTool.version()?.isEmpty == false, "exiftool 可用且能读取版本")
        } else {
            print("INFO  本机未安装 exiftool，跳过版本断言（GUI 会提示优雅降级）")
        }

        // 2. 目录扫描
        let items = MediaScanner.scan(directory: root)
        check(!items.isEmpty, "扫描到 \(items.count) 个媒体文件")
        let images = items.filter { !$0.isVideo }
        let videos = items.filter { $0.isVideo }
        if let sample = images.first {
            let summary = MediaSummaryIndex.shared.summary(for: sample)
            check(!summary.lines.isEmpty, "网格简要 EXIF 可读（\(sample.name)：\(summary.lines.joined(separator: " / "))）")
        } else {
            print("SKIP  目录中没有可用于网格摘要的照片")
        }

        // 2.5 真实目录排序（同步路径，覆盖 EXIF 读取与缓存）
        if items.count > 1 {
            let asc = MediaSortIndex.shared.sortedSync(items, options: MediaSortOptions(key: .fileName, order: .ascending))
            let desc = MediaSortIndex.shared.sortedSync(items, options: MediaSortOptions(key: .fileName, order: .descending))
            check(asc.map(\.name) == desc.reversed().map(\.name), "文件名升序 / 降序互为逆序")
            let byDate = MediaSortIndex.shared.sortedSync(items, options: MediaSortOptions(key: .captureDate, order: .ascending))
            let byModel = MediaSortIndex.shared.sortedSync(items, options: MediaSortOptions(key: .model, order: .ascending))
            let byLens = MediaSortIndex.shared.sortedSync(items, options: MediaSortOptions(key: .lens, order: .ascending))
            check(byDate.count == items.count && byModel.count == items.count && byLens.count == items.count,
                  "拍摄日期 / 型号 / 镜头排序均不丢失条目")
            if let sample = images.first {
                let facts = MediaSortIndex.shared.facts(for: sample)
                check(facts.captureDate != nil || facts.model != nil || facts.lens != nil,
                      "EXIF 排序字段提取成功（\(sample.name)）")
            }
        } else {
            print("SKIP  目录文件不足，跳过排序对比")
        }

        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("PhotoScope-SelfTest-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)

        // 3. 按扩展名抽样：解码 + 元数据 + JPG 导出
        var seenExtensions = Set<String>()
        var exported = 0
        var gpsFound = 0
        for item in images {
            let ext = item.url.pathExtension.lowercased()
            if seenExtensions.contains(ext) { continue }
            seenExtensions.insert(ext)

            let decoded = ImageDecoder.bounded(url: item.url, maxPixel: 1200)
            check(decoded?.cgImage.width ?? 0 > 0, "解码 \(item.name) -> \(decoded?.cgImage.width ?? 0)×\(decoded?.cgImage.height ?? 0)")

            let metadata = MetadataReader.read(item)
            check(!metadata.sections.isEmpty, "EXIF 分组 \(metadata.sections.count) 组 / \(item.name)")
            if metadata.gps != nil { gpsFound += 1 }

            let destination = scratch.appendingPathComponent("export-\(ext).jpg")
            do {
                let output = try JPEGExporter.export(item, to: destination)
                let data = try Data(contentsOf: output)
                let isJPEG = data.count > 2 && data[0] == 0xFF && data[1] == 0xD8
                let readable = ImageDecoder.imageProperties(for: output) != nil
                let size = ImageDecoder.pixelSize(for: output)
                let sizeText = size.map { "\(Int($0.width))×\(Int($0.height))" } ?? "未知尺寸"
                check(isJPEG && readable, "导出 JPG \(item.name) -> \(sizeText) / \(MetadataReader.byteString(Int64(data.count)))")
                if isJPEG { exported += 1 }
                compareEXIF(source: item.url, output: output, name: item.name, check: check)
            } catch {
                check(false, "导出 JPG \(item.name): \(error.localizedDescription)")
            }

            if seenExtensions.count >= 8 { break }
        }
        print("INFO 覆盖扩展名: \(seenExtensions.sorted().joined(separator: ", "))")
        print("INFO 检出 GPS 的照片: \(gpsFound)")

        // 3.5 质量参数确实影响输出体积（显式传参，不改动使用者偏好）
        if let probe = images.first {
            do {
                let low = try JPEGExporter.export(probe, to: scratch.appendingPathComponent("quality-30.jpg"),
                                                  quality: 0.30)
                let high = try JPEGExporter.export(probe, to: scratch.appendingPathComponent("quality-98.jpg"),
                                                   quality: 0.98)
                let lowSize = (try? Data(contentsOf: low).count) ?? 0
                let highSize = (try? Data(contentsOf: high).count) ?? 0
                check(lowSize > 0 && highSize > lowSize,
                      "质量 30% / 98% 生效（\(MetadataReader.byteString(Int64(lowSize))) → \(MetadataReader.byteString(Int64(highSize)))）")
            } catch {
                check(false, "不同质量导出 \(probe.name): \(error.localizedDescription)")
            }
        } else {
            print("SKIP  目录中没有可用于质量对比的照片")
        }

        // 3.6 旋转覆盖必须同样作用于 JPG 导出，而不只是屏幕显示
        if let probe = images.first,
           let small = ImageDecoder.bounded(url: probe.url, maxPixel: 640)?.cgImage {
            let source = scratch.appendingPathComponent("rotation-source.jpg")
            let rotationSourceProps: [String: Any] = [
                "{TIFF}": ["Make": "PhotoScope 自检", "Model": "Rotation-EXIF"],
                "{Exif}": ["DateTimeOriginal": "2024:01:02 03:04:05", "LensModel": "Test Lens 50mm"],
                "{GPS}": ["Latitude": 34.2312667, "LatitudeRef": "N",
                          "Longitude": 117.160083, "LongitudeRef": "E", "MapDatum": "WGS-84"],
                kCGImageDestinationLossyCompressionQuality as String: 0.95
            ]
            if let writer = CGImageDestinationCreateWithURL(
                source as CFURL, UTType.jpeg.identifier as CFString, 1, nil
            ) {
                CGImageDestinationAddImage(writer, small, rotationSourceProps as CFDictionary)
                if CGImageDestinationFinalize(writer) {
                    let item = MediaItem(url: source, kind: .image, byteCount: 0, modifiedAt: nil)
                    do {
                        let plainURL = try JPEGExporter.export(item, to: scratch.appendingPathComponent("no-rotation.jpg"))
                        RotationStore.add(1, for: source)
                        let turnedURL = try JPEGExporter.export(item, to: scratch.appendingPathComponent("with-rotation.jpg"))
                        let plain = ImageDecoder.pixelSize(for: plainURL)
                        let turned = ImageDecoder.pixelSize(for: turnedURL)
                        let swapped = plain.flatMap { a in turned.map { b in
                            Int(a.width) == Int(b.height) && Int(a.height) == Int(b.width)
                        }} ?? false
                        let sizeText = { (size: CGSize?) in
                            size.map { "\(Int($0.width))×\(Int($0.height))" } ?? "?"
                        }
                        check(swapped, "旋转覆盖作用于 JPG 导出（\(sizeText(plain)) → \(sizeText(turned))）")
                        let turnedProps = ImageDecoder.imageProperties(for: turnedURL) ?? [:]
                        let turnedExif = turnedProps["{Exif}"] as? [String: Any] ?? [:]
                        let turnedTIFF = turnedProps["{TIFF}"] as? [String: Any] ?? [:]
                        let turnedGPS = turnedProps["{GPS}"] as? [String: Any] ?? [:]
                        check(turnedExif["DateTimeOriginal"] as? String == "2024:01:02 03:04:05"
                              && turnedExif["LensModel"] as? String == "Test Lens 50mm"
                              && turnedTIFF["Make"] as? String == "PhotoScope 自检"
                              && ImageDecoder.numberValue(turnedGPS[kCGImagePropertyGPSLatitude as String]) != nil,
                              "旋转后导出仍保留 EXIF / GPS")
                        check(ImageDecoder.numberValue(turnedProps[kCGImagePropertyOrientation as String]) == 1
                              && Int(ImageDecoder.numberValue(turnedExif[kCGImagePropertyExifPixelXDimension as String] ?? -1) ?? -1) == Int(turned?.width ?? 0)
                              && Int(ImageDecoder.numberValue(turnedExif[kCGImagePropertyExifPixelYDimension as String] ?? -1) ?? -1) == Int(turned?.height ?? 0),
                              "旋转后导出的方向与尺寸元数据同步修正")
                    } catch {
                        check(false, "旋转导出 \(probe.name): \(error.localizedDescription)")
                    }
                    RotationStore.purge([source])
                } else {
                    print("SKIP  无法生成旋转测试源图")
                }
            }
        }

        // 3.7 源 EXIF 方向非 1 时：像素烘焙 + 方向归一 + 元数据保留 + 不会二次旋转
        if let base = images.first,
           let cg = ImageDecoder.bounded(url: base.url, maxPixel: 640)?.cgImage {
            let orientedSource = scratch.appendingPathComponent("oriented-source.jpg")
            let sourceProps: [String: Any] = [
                kCGImagePropertyOrientation as String: 6,
                "{TIFF}": ["Orientation": 6, "Make": "PhotoScope 自检", "Model": "Orientation-6"],
                "{Exif}": ["DateTimeOriginal": "2024:01:02 03:04:05", "LensModel": "Test Lens 50mm"],
                kCGImageDestinationLossyCompressionQuality as String: 0.95
            ]
            if let writer = CGImageDestinationCreateWithURL(
                orientedSource as CFURL, UTType.jpeg.identifier as CFString, 1, nil
            ) {
                CGImageDestinationAddImage(writer, cg, sourceProps as CFDictionary)
                if CGImageDestinationFinalize(writer) {
                    check(ImageDecoder.orientation(for: orientedSource) == 6, "构造出 EXIF 方向 6 的测试源")
                    let item = MediaItem(url: orientedSource, kind: .image,
                                         byteCount: 0, modifiedAt: nil)
                    do {
                        let first = try JPEGExporter.export(item, to: scratch.appendingPathComponent("oriented-out1.jpg"))
                        let p1 = ImageDecoder.imageProperties(for: first) ?? [:]
                        let e1 = p1["{Exif}"] as? [String: Any] ?? [:]
                        let t1 = p1["{TIFF}"] as? [String: Any] ?? [:]
                        let s1 = ImageDecoder.pixelSize(for: first)
                        check(s1.map { Int($0.width) == cg.height && Int($0.height) == cg.width } ?? false,
                              "EXIF 方向 6 已烘焙进像素（\(cg.width)×\(cg.height) → \(s1.map { "\(Int($0.width))×\(Int($0.height))" } ?? "?")）")
                        check(ImageDecoder.numberValue(p1[kCGImagePropertyOrientation as String]) == 1
                              && ImageDecoder.numberValue(t1["Orientation"]) == 1,
                              "方向 6 导出后归一化为 1")
                        check(e1["DateTimeOriginal"] as? String == "2024:01:02 03:04:05"
                              && e1["LensModel"] as? String == "Test Lens 50mm"
                              && t1["Make"] as? String == "PhotoScope 自检"
                              && t1["Model"] as? String == "Orientation-6",
                              "方向 6 导出后 EXIF / TIFF 自定义字段完整保留")
                        let secondItem = MediaItem(url: first, kind: .image, byteCount: 0, modifiedAt: nil)
                        let second = try JPEGExporter.export(secondItem, to: scratch.appendingPathComponent("oriented-out2.jpg"))
                        let s2 = ImageDecoder.pixelSize(for: second)
                        check(s1.map { a in s2.map { b in Int(a.width) == Int(b.width) && Int(a.height) == Int(b.height) } ?? false } ?? false,
                              "二次导出尺寸不变（无重复旋转）")
                        let e2 = (ImageDecoder.imageProperties(for: second) ?? [:])["{Exif}"] as? [String: Any] ?? [:]
                        check(e2["DateTimeOriginal"] as? String == "2024:01:02 03:04:05",
                              "二次导出仍保留 EXIF")
                    } catch {
                        check(false, "EXIF 方向 6 导出: \(error.localizedDescription)")
                    }
                } else {
                    print("SKIP  无法生成方向 6 的测试源")
                }
            }
        }

        // 3.8 带 GPS 的照片必须单独导出验证（按扩展名抽样可能恰好跳过它）
        if let gpsPhoto = images.first(where: { MetadataReader.gpsLocation(for: $0) != nil }) {
            do {
                let output = try JPEGExporter.export(
                    gpsPhoto, to: scratch.appendingPathComponent("gps-preserved.jpg"))
                compareEXIF(source: gpsPhoto.url, output: output, name: gpsPhoto.name, check: check)
                let props = ImageDecoder.imageProperties(for: output) ?? [:]
                let gps = props["{GPS}"] as? [String: Any] ?? [:]
                check(ImageDecoder.numberValue(gps[kCGImagePropertyGPSLatitude as String]) != nil
                      && ImageDecoder.numberValue(gps[kCGImagePropertyGPSLongitude as String]) != nil
                      && gps[kCGImagePropertyGPSLatitudeRef as String] as? String != nil,
                      "GPS 字典完整写入导出 JPG（\(gpsPhoto.name)）")
            } catch {
                check(false, "GPS 照片导出 \(gpsPhoto.name): \(error.localizedDescription)")
            }
        } else {
            print("SKIP  目录中没有带 GPS 的照片")
        }

        // 3.9 裁剪导出（1.8.5）：按原图像素裁剪，JPG 逐字段保留 EXIF，PNG 无损可解码
        if let sample = images.first {
            let crop = CropRect(rect: CGRect(x: 0.1, y: 0.1, width: 0.6, height: 0.6))
            do {
                let jpg = try CropExporter.export(sample, cropRect: crop, format: .jpg,
                                                  to: scratch.appendingPathComponent("crop-out.jpg"),
                                                  quality: 0.9)
                let expected: CGSize
                if let full = ImageDecoder.fullSize(url: sample.url)?.cgImage {
                    let rect = crop.pixelRect(width: full.width, height: full.height)
                    expected = rect.size
                } else {
                    expected = .zero
                }
                check(expected.width > 0 && jpg.pixelSize == expected,
                      "裁剪 JPG 按全尺寸图像的像素矩形输出 \(Int(jpg.pixelSize.width))×\(Int(jpg.pixelSize.height))")
                check(jpg.metadataPreserved && jpg.metadataGroupCount > 0,
                      "裁剪 JPG 写入了 \(jpg.metadataGroupCount) 组原始元数据")
                compareEXIF(source: sample.url, output: jpg.url,
                            name: "裁剪 \(sample.name)", check: check)
                let png = try CropExporter.export(sample, cropRect: crop, format: .png,
                                                  to: scratch.appendingPathComponent("crop-out.png"),
                                                  quality: 0.9)
                check(png.pixelSize == expected
                      && ImageDecoder.pixelSize(for: png.url) == expected,
                      "裁剪 PNG 无损输出且解码尺寸与 JPG 一致")
            } catch {
                check(false, "裁剪导出 \(sample.name): \(error.localizedDescription)")
            }
        } else {
            print("SKIP  目录中没有可做裁剪导出的照片")
        }

        // 3.10 Vision OCR：合成印刷体文字图，验证本机识别链路（识别率随系统版本浮动）
        if let textImage = makeSelfTestTextImage("PHOTO 2026") {
            do {
                let result = try OCRReader.read(textImage)
                let upper = result.text.uppercased()
                print("INFO  OCR 合成样本: lines=\(result.lines.count) text=\(result.text)")
                check(!result.text.isEmpty && (upper.contains("PHOTO") || upper.contains("2026")),
                      "本机 Vision 识别到合成文字并可输出可复制文本")
            } catch {
                print("SKIP  Vision 识别不可用（\(error.localizedDescription)）")
            }
        } else {
            print("SKIP  无法生成合成文字图")
        }

        // 4. 生成一张 HEIC 并验证解码链路（覆盖本机没有 HEIC 样本的情况）
        if let first = images.first, let cg = ImageDecoder.fullSize(url: first.url)?.cgImage {
            let heicURL = scratch.appendingPathComponent("generated.heic")
            if let writer = CGImageDestinationCreateWithURL(
                heicURL as CFURL, UTType.heic.identifier as CFString, 1, nil
            ) {
                CGImageDestinationAddImage(writer, cg, nil)
                if CGImageDestinationFinalize(writer) {
                    let heic = MediaItem(url: heicURL, kind: .image, byteCount: 0, modifiedAt: nil)
                    let decoded = ImageDecoder.bounded(url: heic.url, maxPixel: 1200)
                    check(decoded?.cgImage.width ?? 0 > 0, "HEIC 生成并解码成功")
                    let props = MetadataReader.read(heic)
                    check(!props.sections.isEmpty, "HEIC 元数据读取成功")
                } else {
                    print("SKIP  当前系统不支持 HEIC 编码")
                }
            } else {
                print("SKIP  当前系统不支持 HEIC 编码")
            }
        }

        // 5. 视频：取帧 + 元数据
        if let video = videos.first {
            let poster = ImageDecoder.videoPoster(url: video.url, maxPixel: 600)
            check(poster != nil, "视频取帧 \(video.name)")
            let metadata = MetadataReader.read(video)
            check(!metadata.sections.isEmpty, "视频元数据 \(video.name)")
            do {
                let output = try JPEGExporter.export(video, to: scratch.appendingPathComponent("video-frame.jpg"))
                let props = ImageDecoder.imageProperties(for: output) ?? [:]
                let exif = props["{Exif}"] as? [String: Any] ?? [:]
                check(ImageDecoder.numberValue(props[kCGImagePropertyOrientation as String]) == 1,
                      "视频取帧 JPG 方向为 1")
                if MetadataReader.videoCaptureDate(for: video.url) != nil {
                    check(exif[kCGImagePropertyExifDateTimeOriginal as String] as? String != nil,
                          "视频取帧 JPG 写入原始拍摄时间")
                } else {
                    print("SKIP  视频素材未记录创建时间，跳过拍摄时间断言")
                }
                if metadata.gps != nil {
                    let exported = MediaItem(url: output, kind: .image, byteCount: 0, modifiedAt: nil)
                    let gps = MetadataReader.gpsLocation(for: exported)
                    check(gps != nil, "视频 GPS 写入取帧 JPG 后仍可识别")
                }
            } catch {
                check(false, "视频取帧导出 JPG \(video.name): \(error.localizedDescription)")
            }
        } else {
            print("SKIP  目录中没有视频文件")
        }

        print("=== 结果: \(failures == 0 ? "全部通过" : "\(failures) 项失败")，JPG 导出 \(exported) 张 ===")
        try? FileManager.default.removeItem(at: scratch)
        return failures == 0 ? 0 : 1
    }
}

/// 素材目录可能被整理到 photo_images/ 下，按顺序找第一个存在的路径。
private func firstExistingPath(_ candidates: [String]) -> String? {
    candidates.first { FileManager.default.fileExists(atPath: $0) }
}

private func firstExistingURL(_ candidates: [String]) -> URL? {
    firstExistingPath(candidates).map { URL(fileURLWithPath: $0) }
}

private final class MenuProbe: NSObject {
    @objc func tapped(_ sender: Any?) {}
}

/// 2×1 测试图：左红右绿，用于验证 90° 旋转的视觉方向。
private func makeStripImage() -> CGImage? {
    guard let context = CGContext(
        data: nil, width: 2, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }
    context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
    context.setFillColor(CGColor(red: 0, green: 1, blue: 0, alpha: 1))
    context.fill(CGRect(x: 1, y: 0, width: 1, height: 1))
    return context.makeImage()
}

private func pixel(of image: CGImage, x: Int, y: Int) -> (Int, Int, Int)? {
    let rep = NSBitmapImageRep(cgImage: image)
    guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return nil }
    return (Int(color.redComponent * 255), Int(color.greenComponent * 255), Int(color.blueComponent * 255))
}

private func isRed(_ p: (Int, Int, Int)) -> Bool { p.0 > 150 && p.0 > p.1 * 2 }
private func isGreen(_ p: (Int, Int, Int)) -> Bool { p.1 > 150 && p.1 > p.0 * 2 }

// MARK: - EXIF 保留比对

/// 取出需要「原样带过去」的字段。刻意排除方向、尺寸、压缩相关字段——
/// 这些字段由 EXIFPreserver 按本次导出重新计算，另有单独断言。
private func exifSnapshot(_ url: URL) -> [String: Any] {
    guard let props = ImageDecoder.imageProperties(for: url) else { return [:] }
    let groups: [String: [String]] = [
        "{Exif}": ["DateTimeOriginal", "DateTimeDigitized", "LensModel", "LensMake",
                   "ISOSpeedRatings", "FNumber", "ExposureTime", "FocalLength",
                   "FocalLenIn35mmFilm", "LensSpecification", "ExposureBiasValue",
                   "MeteringMode", "ExposureProgram", "Flash", "WhiteBalance",
                   "OffsetTime", "OffsetTimeOriginal", "UserComment", "MakerNote",
                   "BodySerialNumber", "LensSerialNumber", "CameraOwnerName", "ColorSpace",
                   "SensitivityType", "LightSource", "MaxApertureValue", "BrightnessValue"],
        "{TIFF}": ["Make", "Model", "Software", "DateTime", "Artist", "Copyright",
                   "ImageDescription", "XResolution", "YResolution", "ResolutionUnit"],
        "{GPS}": ["Latitude", "Longitude", "LatitudeRef", "LongitudeRef", "Altitude",
                  "AltitudeRef", "MapDatum", "DateStamp", "TimeStamp", "ImgDirection"],
        "{ExifAux}": ["LensModel", "LensID", "ImageStabilization"],
        "{IPTC}": ["Caption/Abstract", "Keywords", "ObjectName"]
    ]
    var snapshot: [String: Any] = [:]
    for (group, keys) in groups {
        guard let dict = props[group] as? [String: Any] else { continue }
        for key in keys where dict[key] != nil {
            snapshot["\(group).\(key)"] = dict[key]
        }
    }
    return snapshot
}

/// JPEG 重写 EXIF 时浮点数会有极小的量化误差（如度分秒往返），用容差比较。
private func sameMetadataValue(_ lhs: Any, _ rhs: Any) -> Bool {
    if let a = ImageDecoder.numberValue(lhs), let b = ImageDecoder.numberValue(rhs) {
        return abs(a - b) <= max(1e-6, max(abs(a), abs(b)) * 1e-5)
    }
    if let a = lhs as? [Any], let b = rhs as? [Any] {
        return a.count == b.count && zip(a, b).allSatisfy { sameMetadataValue($0, $1) }
    }
    if let a = lhs as? String, let b = rhs as? String {
        return a.trimmingCharacters(in: .whitespacesAndNewlines)
            == b.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    if let a = lhs as? Data, let b = rhs as? Data { return a == b }
    return String(describing: lhs) == String(describing: rhs)
}

private func compareEXIF(source: URL, output: URL, name: String,
                         check: (Bool, String) -> Void) {
    let before = exifSnapshot(source)
    let after = exifSnapshot(output)
    if !before.isEmpty {
        // 实测：即使把源文件整份 properties 原样回写，ImageIO 的 JPEG 编码器也会丢掉
        // 这两个辅助字段（ExifAux 是只读解析组；RAW 的 ColorSpace 由 ICC profile 表达）。
        let encoderDropped: Set<String> = ["{ExifAux}.ImageStabilization", "{Exif}.ColorSpace"]
        let allMissing = before.keys.filter { after[$0] == nil }.sorted()
        let tolerated = allMissing.filter { encoderDropped.contains($0) }
        let missing = allMissing.filter { !encoderDropped.contains($0) }
        let changed = before.keys.filter { key in
            guard let target = after[key] else { return false }
            return !sameMetadataValue(before[key]!, target)
        }.sorted()
        let detail = (missing.isEmpty ? "" : " / 缺失 \(missing.joined(separator: ","))")
            + (changed.isEmpty ? "" : " / 变化 \(changed.joined(separator: ","))")
        check(missing.isEmpty && changed.isEmpty,
              "EXIF/GPS 逐字段保留 \(name)：\(before.count) 项\(detail)")
        if !tolerated.isEmpty {
            print("INFO 编码器忽略的辅助字段 \(name)：\(tolerated.joined(separator: ","))")
        }
    } else {
        print("SKIP  源文件无 EXIF 字段：\(name)")
    }

    let props = ImageDecoder.imageProperties(for: output) ?? [:]
    let tiff = props["{TIFF}"] as? [String: Any] ?? [:]
    let exif = props["{Exif}"] as? [String: Any] ?? [:]
    let size = ImageDecoder.pixelSize(for: output)
    check(ImageDecoder.numberValue(props[kCGImagePropertyOrientation as String]) == 1
          && ImageDecoder.numberValue(tiff[kCGImagePropertyTIFFOrientation as String]) == 1,
          "导出方向归一化为 1（\(name)）")
    let width = Int(size?.width ?? 0)
    let height = Int(size?.height ?? 0)
    let dimsMatch = width > 0
        && Int(ImageDecoder.numberValue(props[kCGImagePropertyPixelWidth as String]) ?? -1) == width
        && Int(ImageDecoder.numberValue(props[kCGImagePropertyPixelHeight as String]) ?? -1) == height
        && Int(ImageDecoder.numberValue(exif[kCGImagePropertyExifPixelXDimension as String] ?? -1) ?? -1) == width
        && Int(ImageDecoder.numberValue(exif[kCGImagePropertyExifPixelYDimension as String] ?? -1) ?? -1) == height
    check(dimsMatch, "导出尺寸元数据与真实像素一致 \(width)×\(height)（\(name)）")

    let sourceItem = MediaItem(url: source, kind: .image, byteCount: 0, modifiedAt: nil)
    if let original = MetadataReader.gpsLocation(for: sourceItem) {
        let exported = MediaItem(url: output, kind: .image, byteCount: 0, modifiedAt: nil)
        if let preserved = MetadataReader.gpsLocation(for: exported) {
            check(abs(original.latitude - preserved.latitude) < 1e-5
                  && abs(original.longitude - preserved.longitude) < 1e-5,
                  "GPS 坐标保留且仍可被地图按钮识别（\(name)）")
        } else {
            check(false, "GPS 坐标保留（\(name)）")
        }
    }
}

// MARK: - FIT 自检样本构造

/// 构造最小但合法的 FIT 文件：14 字节头 + definition(msg 20) + 2 个 data message + CRC。
/// `compressedSecond = true` 时第二个点用「压缩时间戳头」并省略 definition 里的 253 字段。
private func syntheticFIT(bigEndian: Bool, compressedSecond: Bool) -> Data {
    let t0: UInt32 = 1_160_014_509          // 2026-10-04 02:15:09 UTC，FIT epoch 起算
    let lat0: Int32 = 408_348_621           // 34.227386°
    let lon0: Int32 = 1_397_787_765         // 117.161217°
    let lat1: Int32 = 408_348_669
    let lon1: Int32 = 1_397_787_848

    func u16(_ value: UInt16) -> [UInt8] {
        let low = UInt8(value & 0xFF), high = UInt8(value >> 8)
        return bigEndian ? [high, low] : [low, high]
    }
    func u32(_ value: UInt32) -> [UInt8] {
        let bytes = [UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF),
                     UInt8((value >> 16) & 0xFF), UInt8((value >> 24) & 0xFF)]
        return bigEndian ? Array(bytes.reversed()) : bytes
    }
    func s32(_ value: Int32) -> [UInt8] { u32(UInt32(bitPattern: value)) }
    let arch: UInt8 = bigEndian ? 1 : 0

    var body: [UInt8] = []
    // definition 0：record(global #20)，字段 253 timestamp / 0 lat / 1 lon / 2 altitude
    body += [0x40, 0x00, arch] + u16(20)
        + [4, 253, 4, 0x86, 0, 4, 0x85, 1, 4, 0x85, 2, 2, 0x84]
    // data 0：正常头，海拔 raw 2670 → (2670/5)-500 = 34.0 m
    body += [0x00] + u32(t0) + s32(lat0) + s32(lon0) + u16(2670)

    if compressedSecond {
        // definition 1：同一个 record，去掉 timestamp 字段，由压缩头提供时间
        body += [0x41, 0x00, arch] + u16(20)
            + [3, 0, 4, 0x85, 1, 4, 0x85, 2, 2, 0x84]
        let offset = UInt8((t0 + 1) & 0x1F)
        body += [0x80 | (1 << 5) | offset] + s32(lat1) + s32(lon1) + u16(2675)
    } else {
        // data 1：正常头，海拔 0xFFFF 是 FIT 的无效值
        body += [0x00] + u32(t0 + 1) + s32(lat1) + s32(lon1) + u16(0xFFFF)
    }

    var header: [UInt8] = [14, 0x20, 0x00, 0x00]   // header size / protocol 2.0 / profile
    let size = UInt32(body.count)
    header += [UInt8(size & 0xFF), UInt8((size >> 8) & 0xFF),
               UInt8((size >> 16) & 0xFF), UInt8((size >> 24) & 0xFF)]
    header += [0x2E, 0x46, 0x49, 0x54, 0x00, 0x00] // ".FIT" + header CRC（本解析器不校验 CRC）
    return Data(header + body + [0x00, 0x00])        // file CRC
}

// MARK: - 1.8.4 锐度自检样本构造

/// 从 8-bit 灰度像素构造 CGImage（data 第 0 行对应图像顶部）。
/// 1.8.5 OCR 自检样本：白底黑字，用 AppKit 文本绘制生成 CGImage。
private func makeSelfTestTextImage(_ text: String) -> CGImage? {
    let width = 900, height = 240
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                     isPlanar: false, colorSpaceName: .deviceRGB,
                                     bytesPerRow: 0, bitsPerPixel: 0),
          let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    NSColor.white.setFill()
    NSRect(x: 0, y: 0, width: width, height: height).fill()
    (text as NSString).draw(at: NSPoint(x: 40, y: 60), withAttributes: [
        .font: NSFont.boldSystemFont(ofSize: 96),
        .foregroundColor: NSColor.black
    ])
    NSGraphicsContext.restoreGraphicsState()
    return rep.cgImage
}

private func makeSelfTestGrayImage(width: Int, height: Int, pixels: [UInt8]) -> CGImage? {
    guard pixels.count == width * height,
          let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
    return CGImage(width: width, height: height,
                   bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                   space: CGColorSpaceCreateDeviceGray(),
                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                   provider: provider, decode: nil,
                   shouldInterpolate: false, intent: .defaultIntent)
}
