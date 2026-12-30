import Foundation

/// 「照片初选」的三态结果。
///
/// 1.8.4 只做筛选漏斗的前两步（硬门槛剔除 + 连拍分组选代表），
/// 不合成加权总分、不做配额定星。星级是后续步骤的可视化，不在本步产生。
enum CullingVerdict: String, Codable {
    /// 硬门槛命中：明显失焦 / 高噪 / 慢门风险且锐度在批内垫底。
    case rejected
    /// 通过硬门槛，正常保留。
    case kept
    /// 连拍组内代表（从保留照片中选出），相当于「本组精选」。
    case pick

    var title: String {
        switch self {
        case .rejected: return "剔除"
        case .kept: return "保留"
        case .pick: return "精选"
        }
    }

    /// 缩略图 / 网格角标文字。
    var badge: String {
        switch self {
        case .rejected: return "× 剔除"
        case .kept: return ""
        case .pick: return "★ 精选"
        }
    }
}

/// 单张照片的初选记录。所有信息只存在本机索引，不写回原文件 / XMP。
struct CullingRecord: Codable, Equatable {
    var verdict: CullingVerdict
    /// 主体窗口 / top-tile 融合后的锐度（拉普拉斯方差，无量纲）。
    var sharpness: Double
    /// 锐度在本批次中的百分位（0…1）。
    var percentile: Double
    /// 连拍组号，-1 表示未分组。
    var group: Int
    var isRepresentative: Bool
    /// 可解释证据，例如「主体锐度 12.4（批内 8%）」「1/30s @ 400mm 手抖风险」。
    var reasons: [String]
    /// 分析时间点，用于诊断与后续增量重算。
    var analyzedAt: TimeInterval

    var evidence: String {
        reasons.isEmpty ? verdict.title : reasons.joined(separator: " · ")
    }
}

/// 一次目录分析的汇总，用于状态栏、提示框与诊断输出。
struct CullingSummary: Equatable {
    var total: Int = 0
    var analyzed: Int = 0
    var rejected: Int = 0
    var kept: Int = 0
    var pick: Int = 0
    var groups: Int = 0
    /// 无法解码锐度的照片（视频 / 特殊 RAW），只按拍摄时间参与分组。
    var unmeasured: Int = 0

    var text: String {
        "初选：剔除 \(rejected) / 精选 \(pick) / 共 \(analyzed) 张 · \(groups) 组连拍"
    }
}
