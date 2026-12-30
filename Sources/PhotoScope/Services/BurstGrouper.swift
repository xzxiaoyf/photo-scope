import Foundation

/// 一个连拍组。`members` 是 `MediaItem` 在列表中的下标，`representative` 为组内代表。
struct BurstGroup: Equatable {
    let id: Int
    let members: [Int]
    let representative: Int
}

/// 第二步：连拍分组（在评分 / 评星之前）。
///
/// 依据优先级：EXIF 拍摄时间（含 SubSecTimeOriginal 亚秒）→ 文件修改时间；
/// 相邻间隔 ≤ `gap`、同目录、同机型即视为同一组。纯图像特征不需要，
/// 时间戳已经是相机自己写入的一手证据，比事后比对像素更可靠且零成本。
enum BurstGrouper {

    /// 连拍最大间隔（秒）。
    static let gap: TimeInterval = 2.0

    static func groups(_ facts: [CaptureFacts], eligible: Set<Int>,
                       sharpness: [Double]) -> [BurstGroup] {
        let sorted = eligible.sorted { lhs, rhs in
            let l = CaptureFactsReader.preciseDate(facts[lhs])
            let r = CaptureFactsReader.preciseDate(facts[rhs])
            switch (l, r) {
            case let (a?, b?):
                return a == b ? lhs < rhs : a < b
            case (nil, _): return false
            case (_, nil): return true
            }
        }

        var clusters: [[Int]] = []
        for index in sorted {
            guard var last = clusters.last, let anchor = last.last else {
                clusters.append([index]); continue
            }
            if isSameBurst(facts[index], facts[anchor]) {
                last.append(index)
                clusters[clusters.count - 1] = last
            } else {
                clusters.append([index])
            }
        }

        var result: [BurstGroup] = []
        var id = 0
        for cluster in clusters where cluster.count >= 2 {
            let best = cluster.max { lhs, rhs in
                let l = sharpness.indices.contains(lhs) ? sharpness[lhs] : 0
                let r = sharpness.indices.contains(rhs) ? sharpness[rhs] : 0
                return l == r ? lhs > rhs : l < r
            } ?? cluster[0]
            result.append(BurstGroup(id: id, members: cluster, representative: best))
            id += 1
        }
        return result
    }

    /// 纯函数：两张照片是否属于同一次连拍。
    static func isSameBurst(_ lhs: CaptureFacts, _ rhs: CaptureFacts,
                            gap: TimeInterval = gap) -> Bool {
        guard lhs.directory == rhs.directory else { return false }
        if let a = lhs.model, let b = rhs.model, a != b { return false }
        guard let l = CaptureFactsReader.preciseDate(lhs),
              let r = CaptureFactsReader.preciseDate(rhs) else { return false }
        let delta = abs(l.timeIntervalSince(r))
        return delta <= gap
    }
}
