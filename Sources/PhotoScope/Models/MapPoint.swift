import Foundation

/// 地图上的一个照片坐标点。
/// `wgs*` 是 EXIF 原始坐标，`gcj*` 是送进高德底图的坐标（WGS-84 → GCJ-02）。
/// 1.8.1 起不再携带内联缩图（解码与 base64 注入拖慢目录地图打开），
/// 点击标注只显示文件名与坐标等文本信息。
struct MapPoint {
    let fileName: String
    let wgsLatitude: Double
    let wgsLongitude: Double
    let gcjLatitude: Double
    let gcjLongitude: Double
    let altitude: Double?
    let source: String

    init(fileName: String, gps: GPSLocation) {
        let converted = CoordinateConverter.wgs84ToGCJ02(latitude: gps.latitude,
                                                          longitude: gps.longitude)
        self.fileName = fileName
        self.wgsLatitude = gps.latitude
        self.wgsLongitude = gps.longitude
        self.gcjLatitude = converted.latitude
        self.gcjLongitude = converted.longitude
        self.altitude = gps.altitude
        self.source = gps.source
    }

    var wgsText: String { String(format: "%.6f°, %.6f°", wgsLatitude, wgsLongitude) }
    var gcjText: String { String(format: "%.6f°, %.6f°", gcjLatitude, gcjLongitude) }
    var altitudeText: String? { altitude.map { String(format: "海拔 %.1f m", $0) } }
}
