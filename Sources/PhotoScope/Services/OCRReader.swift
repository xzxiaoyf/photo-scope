import AppKit
import CoreGraphics
import Foundation
import Vision

struct OCRLine: Equatable {
    let text: String
    let confidence: Float
    /// Vision 的归一化 boundingBox：左下原点、y 向上。
    let boundingBox: CGRect

    var midY: CGFloat { boundingBox.midY }
    var minX: CGFloat { boundingBox.minX }
}

struct OCRResult: Equatable {
    var lines: [OCRLine]
    /// 按阅读顺序整理好的纯文本，可直接复制。
    var text: String
    var pixelSize: CGSize
    var elapsed: TimeInterval

    var averageConfidence: Float {
        guard !lines.isEmpty else { return 0 }
        return lines.reduce(0) { $0 + $1.confidence } / Float(lines.count)
    }

    var summary: String {
        String(format: "识别 %d 行 · 平均置信度 %.0f%%", lines.count, averageConfidence * 100)
    }
}

enum OCRError: LocalizedError {
    case requestFailed(String)
    case cropFailed

    var errorDescription: String? {
        switch self {
        case .requestFailed(let detail): return "文字识别失败：\(detail)"
        case .cropFailed: return "裁剪范围无效，无法只识别选区。"
        }
    }
}

/// 用 Apple Vision 的 VNRecognizeTextRequest 做本机 OCR（不联网、不需要任何 API Key）。
///
/// - 中文简体 / 繁体 + 英文，accurate 级别，开启语言校正；
/// - 识别前按最长边 4096px 限幅，避免 6000 万像素 RAW 拖慢或占满内存；
/// - 传入 cropRect 时只识别裁剪选区，适合拍到的文件、招牌、屏幕截图；
/// - 结果按「从上到下、从左到右」整理为可复制的纯文本。
enum OCRReader {

    static let maxPixel = 4096

    /// 与系统实际支持的语言取交集；不支持中文时自动退回系统默认语言，避免请求抛错。
    static func preferredLanguages(_ supported: [String]) -> [String] {
        let wanted = ["zh-Hans", "en-US"]
        return wanted.filter { supported.contains($0) }
    }

    /// 把 Vision 观测值整理成行模型（每个观测取置信度最高的候选）。
    static func lines(from observations: [VNRecognizedTextObservation]) -> [OCRLine] {
        observations.compactMap { observation in
            guard let candidate = observation.topCandidates(1).first,
                  !candidate.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
            return OCRLine(text: candidate.string, confidence: candidate.confidence,
                           boundingBox: observation.boundingBox)
        }
    }

    /// 纯函数：按阅读顺序分组并拼成可复制文本，便于自检。
    ///
    /// Vision 的 y 轴向上，所以先按 midY 降序（从上往下）；中心 y 接近的合并为同一行，
    /// 行内按 minX 升序；中文之间不加空格，中英/英文之间补一个空格。
    static func orderedText(_ lines: [OCRLine]) -> String {
        let valid = lines.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !valid.isEmpty else { return "" }
        let meanHeight = valid.reduce(0) { $0 + $1.boundingBox.height } / CGFloat(valid.count)
        let tolerance = max(meanHeight * 0.6, 0.008)
        let sorted = valid.sorted { lhs, rhs in
            abs(lhs.midY - rhs.midY) > tolerance
                ? lhs.midY > rhs.midY
                : lhs.minX < rhs.minX
        }

        var rows: [[OCRLine]] = []
        var anchorY: CGFloat?
        for line in sorted {
            if let anchor = anchorY, abs(line.midY - anchor) <= tolerance,
               var last = rows.last {
                last.append(line)
                rows[rows.count - 1] = last
            } else {
                rows.append([line])
                anchorY = line.midY
            }
        }
        return rows.map { row in
            let ordered = row.sorted { $0.minX < $1.minX }
            var text = ""
            for (index, line) in ordered.enumerated() {
                let piece = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if index > 0, needsSpace(between: ordered[index - 1].text, and: piece) {
                    text += " "
                }
                text += piece
            }
            return text
        }.joined(separator: "\n")
    }

    /// 两端都不是 CJK 时才补空格；中文行保持紧凑。
    static func needsSpace(between lhs: String, and rhs: String) -> Bool {
        guard let a = lhs.trimmingCharacters(in: .whitespacesAndNewlines).last,
              let b = rhs.first else { return false }
        return !isCJK(a) && !isCJK(b)
    }

    static func isCJK(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        let value = scalar.value
        return (0x3400...0x9FFF).contains(value)
            || (0xF900...0xFAFF).contains(value)
            || (0x3000...0x303F).contains(value)
            || (0xFF00...0xFFEF).contains(value)
    }

    /// 同步识别；调用方必须在后台线程执行。
    /// - Parameter cropRect: 非空时只识别该选区（按同一套归一化坐标裁剪）。
    static func read(_ image: CGImage, cropRect: CropRect? = nil) throws -> OCRResult {
        let started = Date()
        var target = image
        if let cropRect, !cropRect.isEmpty {
            guard let cut = CropExporter.crop(image, cropRect: cropRect) else {
                throw OCRError.cropFailed
            }
            target = cut
        } else if max(image.width, image.height) > maxPixel {
            let scale = CGFloat(maxPixel) / CGFloat(max(image.width, image.height))
            if let bounded = resized(target, scale: scale) { target = bounded }
        }

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        // 语言校正能显著改善英文拼写（实测关掉后 "PHOTO SCOPE" 会识别成乱码）。
        request.usesLanguageCorrection = true
        let supported = (try? VNRecognizeTextRequest.supportedRecognitionLanguages(
            for: .accurate, revision: VNRecognizeTextRequest.currentRevision)) ?? []
        let languages = preferredLanguages(supported)
        if !languages.isEmpty { request.recognitionLanguages = languages }

        do {
            try VNImageRequestHandler(cgImage: target, options: [:]).perform([request])
        } catch {
            throw OCRError.requestFailed(error.localizedDescription)
        }
        let observations = request.results ?? []
        let lines = OCRReader.lines(from: observations)
        return OCRResult(lines: lines, text: orderedText(lines),
                         pixelSize: CGSize(width: target.width, height: target.height),
                         elapsed: Date().timeIntervalSince(started))
    }

    /// 启动期在后台用一张极小的文字图跑一次完整请求，把 Vision 文本模型加载
    /// 的十几秒挪到用户点击之前；之后同进程识别只需几百毫秒。
    static func warmUp() {
        DispatchQueue.global(qos: .utility).async {
            guard let image = warmUpImage() else { return }
            _ = try? read(image)
            NSLog("PhotoScope OCR warm-up done")
        }
    }

    private static func warmUpImage() -> CGImage? {
        let width = 240, height = 80
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                         pixelsWide: width, pixelsHigh: height,
                                         bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        ("ABC 123" as NSString).draw(at: NSPoint(x: 12, y: 18), withAttributes: [
            .font: NSFont.boldSystemFont(ofSize: 38),
            .foregroundColor: NSColor.black
        ])
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage
    }

    /// 限幅重绘（保持像素内容与裁剪坐标一致，不做插值放大）。
    private static func resized(_ image: CGImage, scale: CGFloat) -> CGImage? {
        let width = max(1, Int((CGFloat(image.width) * scale).rounded()))
        let height = max(1, Int((CGFloat(image.height) * scale).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return nil
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}
