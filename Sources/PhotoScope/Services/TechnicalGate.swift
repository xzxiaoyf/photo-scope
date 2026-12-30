import Foundation

/// 第一步：硬门槛剔除（二元判定，不进加权分）。
///
/// 判定只用两类可解释证据：
///  - 锐度信号的**绝对值 + 批内百分位**（体现「同一批互相比较」）；
///  - EXIF 物理风险（慢门 / 高 ISO）作为降低门槛的先验，不单独判废。
/// 保守策略：只有「绝对锐度偏低」且「批内垫底或物理风险明显」才剔除，
/// 避免整批佳作时仍按配额误杀。
enum TechnicalGate {

    /// 1024px 灰度 + 3×3 降噪后的拉普拉斯方差经验阈值；低于此值视为明显失焦。
    static let weakSharpness: Double = 12
    /// 批内锐度百分位低于此值算「垫底」。
    static let rejectPercentile: Double = 0.10
    /// 物理风险超过此值可单独与低锐度联合判废。
    static let strongRisk: Double = 0.35

    struct Result: Equatable {
        let verdict: CullingVerdict
        let reasons: [String]
    }

    static func classify(sharpness: Double, percentile: Double,
                         facts: CaptureFacts, measured: Bool) -> Result {
        guard measured, sharpness > 0 else {
            return Result(verdict: .kept,
                          reasons: ["无法测量锐度（视频或特殊格式），只参与连拍分组"])
        }
        let weak = sharpness < weakSharpness
        let lowest = percentile < rejectPercentile
        let risk = facts.risk
        var reasons: [String] = [
            String(format: "锐度 %.1f（批内 %.0f%%）", sharpness, percentile * 100)
        ]
        reasons += facts.riskReasons

        let reject = weak && (lowest || risk > strongRisk)
            || lowest && risk > 0.2 && sharpness < weakSharpness * 2
        if reject {
            reasons.append("硬门槛：锐度偏低 + \(lowest ? "批内垫底" : "物理风险")")
            return Result(verdict: .rejected, reasons: reasons)
        }
        return Result(verdict: .kept, reasons: reasons)
    }

    /// 批内百分位：并列取平均名次，0…1。纯函数，自检可覆盖边界情况。
    static func percentile(of values: [Double], at index: Int) -> Double {
        guard values.count > 1, values.indices.contains(index) else { return 1 }
        return percentile(ofValue: values[index], in: values.sorted())
    }

    /// 在已升序的分布里查某个值的百分位（二分 / 线性上界，O(log n) 起步）。
    static func percentile(ofValue value: Double, in sorted: [Double]) -> Double {
        guard sorted.count > 1 else { return 1 }
        let less = sorted.firstIndex { $0 >= value } ?? sorted.count
        let equalEnd = sorted.firstIndex { $0 > value } ?? sorted.count
        let equal = max(0, equalEnd - less)
        let rank = Double(less) + Double(equal - 1) / 2
        return min(1, max(0, rank / Double(sorted.count - 1)))
    }
}
