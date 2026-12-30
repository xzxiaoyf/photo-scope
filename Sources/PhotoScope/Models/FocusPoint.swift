import CoreGraphics
import Foundation

/// 一个对焦框。`rect` 是**原始（未旋转）传感器图像**上的归一化矩形，
/// 原点在左上角，x 向右、y 向下，范围为 0…1。
///
/// 之所以统一成归一化坐标：各厂商 MakerNote 的坐标系完全不同
/// （Sony 是整幅像素、Canon 以画面中心为原点、Nikon 用 AFImage 坐标），
/// 而显示用的 NSImage 又经过 EXIF 方向与用户旋转，还可能被限幅到 4096 px。
struct FocusBox: Equatable {
    let rect: CGRect
    let isPrimary: Bool

    init(rect: CGRect, isPrimary: Bool = false) {
        let clamped = CGRect(x: min(max(rect.minX, 0), 1),
                             y: min(max(rect.minY, 0), 1),
                             width: min(max(rect.width, 0), 1),
                             height: min(max(rect.height, 0), 1))
        self.rect = clamped
        self.isPrimary = isPrimary
    }
}

/// 一张照片解析出的对焦点集合。
struct FocusInfo: Equatable {
    let boxes: [FocusBox]
    let make: String
    let model: String
    /// 数据来源标签，例如 "Sony FocusLocation"。
    let source: String
    /// 状态栏 / 提示框里展示的说明。
    let detail: String

    var summary: String {
        "\(source) · \(boxes.count) 个对焦框"
    }
}

/// 「显示对焦点」开关的持久化状态。
enum FocusSettings {
    static let defaultsKey = "PhotoScope.showFocusPoints"

    static var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: defaultsKey) }
        set { UserDefaults.standard.set(newValue, forKey: defaultsKey) }
    }
}

/// 把原始图像坐标映射到「已应用 EXIF 方向 + 用户旋转」的显示图像坐标。
/// 所有变换都是轴对齐的旋转/镜像，因此映射矩形的两个对角点再取包络即可。
enum FocusGeometry {

    static func point(_ p: CGPoint, orientation: UInt32, quarterTurns: Int) -> CGPoint {
        rotated(oriented(p, orientation), quarterTurns: quarterTurns)
    }

    static func rect(_ rect: CGRect, orientation: UInt32, quarterTurns: Int) -> CGRect {
        let a = point(CGPoint(x: rect.minX, y: rect.minY),
                      orientation: orientation, quarterTurns: quarterTurns)
        let b = point(CGPoint(x: rect.maxX, y: rect.maxY),
                      orientation: orientation, quarterTurns: quarterTurns)
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y),
                      width: abs(b.x - a.x), height: abs(b.y - a.y))
    }

    static func boxes(_ boxes: [FocusBox], orientation: UInt32, quarterTurns: Int) -> [FocusBox] {
        boxes.map {
            FocusBox(rect: rect($0.rect, orientation: orientation, quarterTurns: quarterTurns),
                     isPrimary: $0.isPrimary)
        }
    }

    /// EXIF Orientation 1…8。6 = 顺时针 90°，8 = 顺时针 270°（即逆时针 90°）。
    static func oriented(_ p: CGPoint, _ orientation: UInt32) -> CGPoint {
        let x = p.x, y = p.y
        switch orientation {
        case 2: return CGPoint(x: 1 - x, y: y)          // 水平翻转
        case 3: return CGPoint(x: 1 - x, y: 1 - y)      // 180°
        case 4: return CGPoint(x: x, y: 1 - y)          // 垂直翻转
        case 5: return CGPoint(x: y, y: x)              // 转置
        case 6: return CGPoint(x: 1 - y, y: x)          // 顺时针 90°
        case 7: return CGPoint(x: 1 - y, y: 1 - x)      // 反置
        case 8: return CGPoint(x: y, y: 1 - x)          // 顺时针 270°
        default: return p
        }
    }

    /// 用户追加的非破坏性旋转（顺时针 90° 为单位）。
    static func rotated(_ p: CGPoint, quarterTurns: Int) -> CGPoint {
        let turns = ((quarterTurns % 4) + 4) % 4
        switch turns {
        case 1: return CGPoint(x: 1 - p.y, y: p.x)
        case 2: return CGPoint(x: 1 - p.x, y: 1 - p.y)
        case 3: return CGPoint(x: p.y, y: 1 - p.x)
        default: return p
        }
    }

    /// 默认对焦框尺寸：按画幅比例换算成一个近似正方形的框。
    static func defaultSize(frameWidth: CGFloat, frameHeight: CGFloat) -> CGSize {
        guard frameWidth > 0, frameHeight > 0 else { return CGSize(width: 0.05, height: 0.075) }
        let aspect = frameWidth / frameHeight
        return CGSize(width: 0.05, height: min(0.05 * aspect, 0.4))
    }

    /// 以中心点为基准生成归一化矩形，并裁到 0…1。
    static func box(center: CGPoint, size: CGSize) -> CGRect {
        CGRect(x: center.x - size.width / 2,
               y: center.y - size.height / 2,
               width: size.width, height: size.height)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }
}
