import Foundation

/// 初选 / 评星信息的本机索引。
///
/// 与 `RotationStore` 同一套「非破坏性覆盖」约定：只写 UserDefaults，
/// 不触碰原文件、不写 XMP、不影响其他看图软件；「复位」按目录前缀一次性清除。
/// 记录用 JSON 编码，避免 UserDefaults 字典里塞入嵌套对象造成的类型退化。
enum CullingStore {

    static let defaultsKey = "PhotoScope.cullingRecords"
    static let didChangeNotification = Notification.Name("PhotoScope.cullingDidChange")

    /// 允许注入偏好域，自检用临时 suite，不污染真实用户偏好。
    static var defaults: UserDefaults = .standard

    private static let decoder = JSONDecoder()
    private static let encoder = JSONEncoder()

    private static func path(_ url: URL) -> String {
        url.standardizedFileURL.path
    }

    private static func directoryPrefix(_ directory: URL) -> String {
        let path = directory.standardizedFileURL.path
        return path.hasSuffix("/") ? path : path + "/"
    }

    static var all: [String: CullingRecord] {
        guard let data = defaults.data(forKey: defaultsKey),
              let map = try? decoder.decode([String: CullingRecord].self, from: data) else { return [:] }
        return map
    }

    static func record(for url: URL) -> CullingRecord? {
        all[path(url)]
    }

    static func save(_ records: [String: CullingRecord]) {
        guard let data = try? encoder.encode(records) else { return }
        defaults.set(data, forKey: defaultsKey)
        // 一次性写入几百条记录，立即落盘：诊断模式可能直接结束进程，正常退出也不依赖 cfprefsd 时机。
        defaults.synchronize()
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }

    /// 只覆盖本次分析涉及的照片，其他目录的记录保持不变。
    static func merge(_ records: [String: CullingRecord]) {
        var map = all
        for (key, value) in records { map[key] = value }
        save(map)
    }

    /// 该目录（含递归子目录）内的记录数。
    static func count(in directory: URL) -> Int {
        let prefix = directoryPrefix(directory)
        return all.keys.filter { $0.hasPrefix(prefix) }.count
    }

    /// 复位：清除目录下全部照片的评星 / 初选信息，恢复原始状态。
    /// - Returns: 被清除的记录数。
    @discardableResult
    static func reset(directory: URL) -> Int {
        let prefix = directoryPrefix(directory)
        var map = all
        let targets = map.keys.filter { $0.hasPrefix(prefix) }
        guard !targets.isEmpty else { return 0 }
        for key in targets { map.removeValue(forKey: key) }
        save(map)
        return targets.count
    }

    /// 文件被移动 / 删除后清掉残留记录，避免路径复用时出现幽灵标记。
    static func purge(_ urls: [URL]) {
        var map = all
        for url in urls { map.removeValue(forKey: path(url)) }
        save(map)
    }

    /// 汇总当前列表对应的记录（只统计仍在列表里的照片）。
    static func summary(for items: [MediaItem]) -> CullingSummary {
        let map = all
        var summary = CullingSummary(total: items.count)
        var groups = Set<Int>()
        for item in items {
            guard let record = map[path(item.url)] else { continue }
            summary.analyzed += 1
            switch record.verdict {
            case .rejected: summary.rejected += 1
            case .kept: summary.kept += 1
            case .pick: summary.pick += 1
            }
            if record.sharpness <= 0 { summary.unmeasured += 1 }
            if record.group >= 0 { groups.insert(record.group) }
        }
        summary.groups = groups.count
        return summary
    }
}
