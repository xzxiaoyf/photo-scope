import Accelerate
import CoreGraphics
import Foundation

/// 无参考锐度信号（NR-IQA 的手工特征路线）。
///
/// 不用任何模型：灰度 → 3×3 轻度降噪（抑制高 ISO 噪点抬高拉普拉斯响应）
/// → 拉普拉斯方差。两处抗干扰设计：
///  1. 分块取 top 20% tile 的均值，避免大面积天空 / 水面 / 虚化背景拉低全图分数；
///  2. 有厂商对焦点时，额外按 `FocusPointReader` 的主对焦框开窗测主体锐度并加权。
struct SharpnessScore: Equatable {
    var subject: Double
    var topTiles: Double
    var combined: Double
    var hasSubjectWindow: Bool
}

enum SharpnessMeter {

    static let tileGrid = 8
    /// top 20% 分块（8×8 → 13 块）。
    static var topTileCount: Int { max(1, tileGrid * tileGrid / 5) }

    /// `boxes` 是已按 EXIF 方向 / 用户旋转映射过的显示坐标归一化矩形（左上原点，y 向下）。
    static func measure(_ image: CGImage, boxes: [CGRect] = []) -> SharpnessScore? {
        let width = image.width, height = image.height
        guard width > 16, height > 16,
              let gray = grayscale(image, width: width, height: height) else { return nil }
        let pixels = boxBlur(gray, width: width, height: height)

        let tileW = Double(width) / Double(tileGrid)
        let tileH = Double(height) / Double(tileGrid)
        var tiles: [Double] = []
        for row in 0..<tileGrid {
            for column in 0..<tileGrid {
                let rect = CGRect(x: Double(column) * tileW, y: Double(row) * tileH,
                                  width: tileW, height: tileH)
                tiles.append(variance(pixels: pixels, width: width, height: height, rect: rect))
            }
        }
        let top = tiles.sorted(by: >).prefix(topTileCount)
        let topTiles = top.isEmpty ? 0 : top.reduce(0, +) / Double(top.count)

        let primary = boxes.first(where: { $0.width > 0 && $0.height > 0 }) ?? boxes.first
        var subject = 0.0
        var hasWindow = false
        if let box = primary {
            var rect = CGRect(x: box.minX * Double(width), y: box.minY * Double(height),
                              width: box.width * Double(width), height: box.height * Double(height))
            // 对焦框太小时向外扩，保证有足够像素做统计。
            if rect.width < 40 || rect.height < 40 {
                let center = CGPoint(x: rect.midX, y: rect.midY)
                rect = CGRect(x: center.x - 32, y: center.y - 32, width: 64, height: 64)
            }
            subject = variance(pixels: pixels, width: width, height: height, rect: rect)
            hasWindow = subject > 0
        }
        let combined = hasWindow ? 0.65 * subject + 0.35 * topTiles : topTiles
        return SharpnessScore(subject: subject, topTiles: topTiles,
                              combined: combined, hasSubjectWindow: hasWindow)
    }

    /// 拉普拉斯方差。纯函数，自检可直接构造像素数组验证。
    static func variance(pixels: [UInt8], width: Int, height: Int, rect: CGRect) -> Double {
        let x0 = max(1, Int(rect.minX.rounded())), y0 = max(1, Int(rect.minY.rounded()))
        let x1 = min(width - 1, Int(rect.maxX.rounded())), y1 = min(height - 1, Int(rect.maxY.rounded()))
        guard x1 > x0, y1 > y0, pixels.count >= width * height else { return 0 }
        var sum = 0.0, sumSquares = 0.0, count = 0.0
        pixels.withUnsafeBufferPointer { p in
            for y in y0..<y1 {
                let row = y * width
                let up = row - width, down = row + width
                for x in x0..<x1 {
                    let center = Double(p[row + x])
                    let lap = 4 * center
                        - Double(p[row + x - 1]) - Double(p[row + x + 1])
                        - Double(p[up + x]) - Double(p[down + x])
                    sum += lap
                    sumSquares += lap * lap
                    count += 1
                }
            }
        }
        guard count > 0 else { return 0 }
        let mean = sum / count
        return max(0, sumSquares / count - mean * mean)
    }

    /// 3×3 均值降噪：抹掉孤立噪点，但保留真实边缘。
    /// 走 Accelerate / vImage 的 SIMD 卷积，避免逐像素 Swift 循环拖慢整批分析。
    static func boxBlur(_ src: [UInt8], width: Int, height: Int) -> [UInt8] {
        guard width > 2, height > 2, src.count >= width * height else { return src }
        var dst = src
        var kernel: [Int16] = [Int16](repeating: 1, count: 9)
        let result: vImage_Error = src.withUnsafeBytes { rawIn in
            dst.withUnsafeMutableBytes { rawOut in
                var source = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: rawIn.baseAddress!),
                                           height: vImagePixelCount(height),
                                           width: vImagePixelCount(width), rowBytes: width)
                var dest = vImage_Buffer(data: rawOut.baseAddress!,
                                         height: vImagePixelCount(height),
                                         width: vImagePixelCount(width), rowBytes: width)
                return vImageConvolve_Planar8(&source, &dest, nil, 0, 0,
                                              &kernel, 3, 3, 9, 0,
                                              vImage_Flags(kvImageEdgeExtend))
            }
        }
        return result == kvImageNoError ? dst : src
    }

    /// 8-bit 灰度位图。CGBitmapContext 的 data 第 0 行即图像顶行，
    /// 直接 draw 即可保持与 CGImage 一致，额外翻转反而会让主体窗口上下颠倒。
    private static func grayscale(_ image: CGImage, width: Int, height: Int) -> [UInt8]? {
        var pixels = [UInt8](repeating: 0, count: width * height)
        let space = CGColorSpaceCreateDeviceGray()
        guard let context = CGContext(data: &pixels, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: width,
                                      space: space,
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return pixels
    }
}
