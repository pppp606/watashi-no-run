import Foundation

/// 測位の1サンプル（Core Location に依存しない形）
public struct LocationSample: Sendable, Equatable {
    public var timestamp: Date
    public var latitude: Double
    public var longitude: Double
    public var altitude: Double?
    /// 水平精度（m）。負なら無効
    public var horizontalAccuracy: Double
    /// 速度（m/s）。負なら不明
    public var speed: Double

    public init(timestamp: Date, latitude: Double, longitude: Double, altitude: Double? = nil,
                horizontalAccuracy: Double, speed: Double = -1) {
        self.timestamp = timestamp
        self.latitude = latitude
        self.longitude = longitude
        self.altitude = altitude
        self.horizontalAccuracy = horizontalAccuracy
        self.speed = speed
    }
}

/// 記録に残す点。距離に採用した点だけを保存する
public struct TrackPoint: Codable, Sendable, Equatable {
    public var lat: Double
    public var lon: Double
    /// 開始からの移動時間（秒、一時停止を除く）
    public var t: Double
    /// 累積距離（m）
    public var d: Double
    /// 一時停止で区切った区間の番号（地図の線を区間ごとに分ける）
    public var seg: Int
    /// 開始からの相対高度（m、気圧計）。気圧計がなければ nil
    public var alt: Double?

    public init(lat: Double, lon: Double, t: Double, d: Double, seg: Int, alt: Double? = nil) {
        self.lat = lat
        self.lon = lon
        self.t = t
        self.d = d
        self.seg = seg
        self.alt = alt
    }
}

/// 1kmごとのラップ
public struct Split: Codable, Sendable, Equatable {
    /// 何km目か（1始まり）
    public var index: Int
    /// このラップの距離（m）。最後の端数は1000未満
    public var distance: Double
    /// このラップの時間（秒）
    public var seconds: Double
    /// このラップの登りと下り（m）。高度がなければ nil
    public var gain: Double?
    public var loss: Double?

    public init(index: Int, distance: Double, seconds: Double, gain: Double? = nil, loss: Double? = nil) {
        self.index = index
        self.distance = distance
        self.seconds = seconds
        self.gain = gain
        self.loss = loss
    }

    /// 秒/km
    public var pace: Double? { distance > 50 ? seconds / distance * 1000 : nil }
}

/// ピッチ（歩/分）の記録
public struct CadenceSample: Codable, Sendable, Equatable {
    public var t: Double
    public var spm: Double
    public init(t: Double, spm: Double) { self.t = t; self.spm = spm }
}

public enum Geo {
    /// ハーフマラソンの距離（m）
    public static let halfMarathon = 21_097.5

    /// 2点間の距離（m、ハバーサイン）
    public static func distance(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let r = 6_371_008.8
        let p1 = lat1 * .pi / 180, p2 = lat2 * .pi / 180
        let dp = (lat2 - lat1) * .pi / 180, dl = (lon2 - lon1) * .pi / 180
        let a = sin(dp / 2) * sin(dp / 2) + cos(p1) * cos(p2) * sin(dl / 2) * sin(dl / 2)
        return 2 * r * atan2(sqrt(a), sqrt(1 - a))
    }
}
