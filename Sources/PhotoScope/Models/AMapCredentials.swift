import Foundation

/// 高德「Web端 (JS API)」Key 与安全密钥的唯一读写入口。
///
/// 1.8 起只由「设置…」面板负责输入与显示；地图窗口只读 `configuredKey` / `secret`
/// 用于生成 HTML，界面上不出现这两个值。保存后发通知，已打开的地图窗口自动重新加载。
/// 值仅保存在本机 UserDefaults，不写入源码、日志或随程序分发。
enum AMapCredentials {

    static let keyDefaultsKey = "PhotoScope.amapKey"
    static let secretDefaultsKey = "PhotoScope.amapSecurityCode"
    static let didChangeNotification = Notification.Name("PhotoScope.amapCredentialsDidChange")

    static var key: String {
        UserDefaults.standard.string(forKey: keyDefaultsKey) ?? ""
    }

    static var secret: String {
        UserDefaults.standard.string(forKey: secretDefaultsKey) ?? ""
    }

    /// 通过 `AMapHTMLBuilder.isValidKey` 校验后的 Key；未配置/占位符时为 nil。
    static var configuredKey: String? {
        let value = key
        return AMapHTMLBuilder.isValidKey(value) ? value : nil
    }

    static var statusText: String { configuredKey == nil ? "未配置" : "已配置" }

    static func save(key keyInput: String, secret secretInput: String) {
        let trimmedKey = keyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSecret = secretInput.trimmingCharacters(in: .whitespacesAndNewlines)
        UserDefaults.standard.set(trimmedKey, forKey: keyDefaultsKey)
        UserDefaults.standard.set(trimmedSecret, forKey: secretDefaultsKey)
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }
}
