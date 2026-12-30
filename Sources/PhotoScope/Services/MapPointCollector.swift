import Foundation

/// 扫描当前目录的照片，收集所有带 GPS 的拍摄位置。
/// 同步实现，调用方负责放到后台线程；只读文件，不改动任何照片。
/// 1.8.1 起只读取 EXIF / XMP 坐标，不再解码照片生成缩图，避免目录地图打开缓慢。
enum MapPointCollector {
    static func collect(items: [MediaItem]) -> [MapPoint] {
        items.compactMap { item in
            guard let gps = MetadataReader.gpsLocation(for: item) else { return nil }
            return MapPoint(fileName: item.name, gps: gps)
        }
    }

    /// 供界面 / 自检核对的坐标范围。
    static func bounds(of points: [MapPoint]) -> (minLat: Double, maxLat: Double,
                                                   minLng: Double, maxLng: Double)? {
        guard let first = points.first else { return nil }
        var minLat = first.gcjLatitude, maxLat = first.gcjLatitude
        var minLng = first.gcjLongitude, maxLng = first.gcjLongitude
        for point in points.dropFirst() {
            minLat = min(minLat, point.gcjLatitude)
            maxLat = max(maxLat, point.gcjLatitude)
            minLng = min(minLng, point.gcjLongitude)
            maxLng = max(maxLng, point.gcjLongitude)
        }
        return (minLat, maxLat, minLng, maxLng)
    }
}
