import CoreGraphics
import Foundation

/// 「照片初选」编排：硬门槛剔除 → 连拍分组 → 组内选代表。
///
/// 全部在本机完成：EXIF 物理事实 + 无参考锐度信号，零模型、零网络、零写文件。
/// 结果写进 `CullingStore`（本机索引），可用「复位」按目录一次性清除。
enum PhotoCullingAnalyzer {

    /// 分析用解码上限：224px 会抹掉高频，1024px 兼顾精度与耗时。
    static let analysisMaxPixel = 1024

    /// 后台执行；`progress` 与 `completion` 均在主线程回调。
    static func analyze(_ items: [MediaItem],
                        progress: @escaping (Int, Int) -> Void,
                        completion: @escaping (CullingSummary, [String: CullingRecord]) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let count = items.count
            var facts = [CaptureFacts](repeating: CaptureFacts(), count: count)
            var sharp = [Double](repeating: 0, count: count)
            var measured = [Bool](repeating: false, count: count)
            let lock = NSLock()
            var done = 0

            DispatchQueue.concurrentPerform(iterations: count) { index in
                let item = items[index]
                let fact = CaptureFactsReader.read(item)
                var score: SharpnessScore?
                if !item.isVideo, let decoded = ImageDecoder.bounded(url: item.url,
                                                                      maxPixel: analysisMaxPixel) {
                    var boxes: [CGRect] = []
                    if let info = FocusPointReader.read(item.url) {
                        boxes = FocusGeometry.boxes(
                            info.boxes,
                            orientation: ImageDecoder.orientation(for: item.url),
                            quarterTurns: RotationStore.quarterTurns(for: item.url)
                        ).map(\.rect)
                    }
                    score = SharpnessMeter.measure(decoded.cgImage, boxes: boxes)
                }
                lock.lock()
                facts[index] = fact
                sharp[index] = score?.combined ?? 0
                measured[index] = score != nil
                done += 1
                let current = done
                lock.unlock()
                if current % 8 == 0 || current == count {
                    DispatchQueue.main.async { progress(current, count) }
                }
            }

            let distribution = (0..<count).filter { measured[$0] }.map { sharp[$0] }.sorted()
            let now = Date().timeIntervalSinceReferenceDate
            var records: [String: CullingRecord] = [:]
            var summary = CullingSummary(total: count, analyzed: count)
            var eligible = Set<Int>()

            for index in 0..<count {
                let item = items[index]
                let percentile = TechnicalGate.percentile(ofValue: sharp[index], in: distribution)
                // measured=false 的照片不参与百分位，展示为 100%。
                let shownPercentile = measured[index] ? percentile : 1
                let gate = TechnicalGate.classify(sharpness: sharp[index],
                                                  percentile: shownPercentile,
                                                  facts: facts[index], measured: measured[index])
                // 视频无法测锐度，也不该被选成「精选」代表；只让照片进入连拍分组。
                if gate.verdict != .rejected && !item.isVideo { eligible.insert(index) }
                if !measured[index] { summary.unmeasured += 1 }
                records[items[index].url.standardizedFileURL.path] = CullingRecord(
                    verdict: gate.verdict, sharpness: sharp[index],
                    percentile: shownPercentile, group: -1,
                    isRepresentative: false, reasons: gate.reasons, analyzedAt: now)
            }

            let groups = BurstGrouper.groups(facts, eligible: eligible, sharpness: sharp)
            summary.groups = groups.count
            for group in groups {
                let label = "连拍组 #\(group.id + 1)（\(group.members.count) 张）"
                for member in group.members {
                    let key = items[member].url.standardizedFileURL.path
                    guard var record = records[key] else { continue }
                    record.group = group.id
                    record.isRepresentative = member == group.representative
                    record.reasons.append(label + (record.isRepresentative ? " · 组内代表" : " · 组内成员"))
                    if record.isRepresentative, record.verdict == .kept {
                        record.verdict = .pick
                        summary.pick += 1
                    }
                    records[key] = record
                }
            }
            summary.rejected = records.values.filter { $0.verdict == .rejected }.count
            summary.kept = records.values.filter { $0.verdict == .kept }.count
            summary.pick = records.values.filter { $0.verdict == .pick }.count

            DispatchQueue.main.async { completion(summary, records) }
        }
    }
}
