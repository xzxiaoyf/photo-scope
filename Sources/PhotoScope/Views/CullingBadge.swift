import AppKit

/// 缩略图 / 网格单元右上角的初选角标。
///
/// 优先级：初选三态 > 视频 > 旋转。复位后没有记录时自动回到原有角标逻辑。
enum CullingBadge {

    static let width: CGFloat = 46

    struct Style {
        let text: String
        let color: NSColor
        let toolTip: String?
    }

    static func style(for url: URL, isVideo: Bool, turns: Int) -> Style? {
        if let record = CullingStore.record(for: url) {
            switch record.verdict {
            case .rejected:
                return Style(text: "× 剔除", color: NSColor.systemRed.withAlphaComponent(0.88),
                             toolTip: record.evidence)
            case .pick:
                return Style(text: "★ 精选", color: NSColor.systemGreen.withAlphaComponent(0.9),
                             toolTip: record.evidence)
            case .kept:
                if record.group >= 0 {
                    return Style(text: "组 \(record.group + 1)",
                                 color: NSColor.systemBlue.withAlphaComponent(0.82),
                                 toolTip: record.evidence)
                }
            }
        }
        return fallback(isVideo: isVideo, turns: turns)
    }

    static func fallback(isVideo: Bool, turns: Int) -> Style? {
        if isVideo { return Style(text: "视频", color: NSColor.black.withAlphaComponent(0.6), toolTip: nil) }
        if turns != 0 { return Style(text: "\(turns * 90)°", color: NSColor.black.withAlphaComponent(0.6), toolTip: nil) }
        return nil
    }

    /// 统一设置角标；frame 由各单元自行按尺寸摆放。
    static func apply(_ label: NSTextField, url: URL, isVideo: Bool, turns: Int) {
        guard let style = style(for: url, isVideo: isVideo, turns: turns) else {
            label.isHidden = true
            label.stringValue = ""
            label.toolTip = nil
            return
        }
        label.stringValue = style.text
        label.toolTip = style.toolTip
        label.layer?.backgroundColor = style.color.cgColor
        label.isHidden = false
    }
}
