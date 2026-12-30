import AppKit

/// 整个应用的外观风格：原有深色（近黑）与 1.8 新增的浅灰白风格。
///
/// 与 1.7 只改「照片呈现区域」不同，1.8 起切换会设置 `NSApp.appearance`，
/// 因此目录树、工具栏、状态栏、窗口材质、菜单、滚动条、各独立面板一同切换，
/// 是真正的「全黑风格 ↔ 全浅色风格」。浅色不用纯白：纯白会让白底照片失去边界、
/// 长时间浏览刺眼，这里采用带一点冷灰的 `#F5F6F8` 系，与 macOS 原生浅色材质协调。
///
/// 说明：`dark` / `gray` 两个 rawValue 沿用 1.7，保证已保存的偏好和自检断言兼容；
/// 界面文案改为「深色风格 / 浅色风格」。
enum ViewerBackground: String, CaseIterable {
    case dark
    case gray

    static let defaultsKey = "PhotoScope.viewerBackground"
    static let didChangeNotification = Notification.Name("PhotoScope.viewerBackgroundDidChange")

    static var current: ViewerBackground {
        get {
            guard let raw = UserDefaults.standard.string(forKey: defaultsKey),
                  let value = ViewerBackground(rawValue: raw) else { return .dark }
            return value
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey)
            // 先切外观再发通知：各视图里读取 NSColor.windowBackgroundColor.cgColor
            // 时才能拿到新外观下的实际颜色。
            applyAppearance()
            NotificationCenter.default.post(name: didChangeNotification, object: nil)
        }
    }

    /// 启动时把保存的风格应用到整个 App（不会写偏好）。
    static func applyAppearance() {
        NSApp.appearance = current.appearance
    }

    var title: String { self == .dark ? "深色风格" : "浅色风格" }
    var other: ViewerBackground { self == .dark ? .gray : .dark }

    /// 系统外观名：darkAqua = 深色材质；aqua = 原生浅色材质。
    var appearance: NSAppearance { NSAppearance(named: self == .dark ? .darkAqua : .aqua)! }

    /// 标题栏风格按钮图标：显示当前风格，点击切到另一种。
    var iconName: String { self == .dark ? "moon.fill" : "sun.max.fill" }

    /// 大图画布（NSScrollView 与 NSClipView 必须同色，否则缩放时露底）。
    var canvas: NSColor {
        NSColor(calibratedWhite: self == .dark ? 0.14 : 0.91, alpha: 1)
    }

    /// 双图对比容器底色。
    var pane: NSColor {
        NSColor(calibratedWhite: self == .dark ? 0.10 : 0.95, alpha: 1)
    }

    /// 对比面板顶部标签底色。
    var header: NSColor {
        NSColor(calibratedWhite: self == .dark ? 0.16 : 0.886, alpha: 1)
    }

    /// 缩略图等比缩放后的留白底。
    var thumbCell: NSColor {
        NSColor(calibratedWhite: self == .dark ? 0.19 : 0.875, alpha: 1)
    }

    /// 手工用 `layer.backgroundColor` 绘制的窗口/状态条底色。
    /// 动态 NSColor 一旦取了 cgColor 就固定了，切换外观时必须显式重设。
    var windowBackground: NSColor {
        NSColor(calibratedWhite: self == .dark ? 0.118 : 0.963, alpha: 1)
    }

    /// 标题栏三段控件底色：不用系统动态色，避免刚切 NSApp.appearance 时
    /// `cgColor` 仍解析到旧外观（1.8 实测会出现浅色界面里一块深黑控件）。
    var controlBackground: NSColor {
        NSColor(calibratedWhite: self == .dark ? 0.17 : 0.985, alpha: 1)
    }

    /// 控件描边 / 分隔线。
    var separator: NSColor {
        NSColor(calibratedWhite: self == .dark ? 0.34 : 0.82, alpha: 1)
    }

    /// 自绘视图图标（非 template 图像，不会随 contentTintColor 自动变色）。
    var iconTint: NSColor {
        NSColor(calibratedWhite: self == .dark ? 0.72 : 0.42, alpha: 1)
    }

    /// 空状态提示文字：深色底用浅字，浅色底用深字。
    var placeholderText: NSColor {
        self == .dark
            ? NSColor(calibratedWhite: 0.62, alpha: 1)
            : NSColor(calibratedWhite: 0.36, alpha: 1)
    }

    /// 对比面板底部文件名文字。
    var captionText: NSColor {
        NSColor(calibratedWhite: self == .dark ? 0.78 : 0.11, alpha: 1)
    }
}
