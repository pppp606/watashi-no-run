import Foundation

/// 走った跡の「目印を置きたい点」：いちばん高い所、開始地点からいちばん離れた所（折り返し）、大きく向きを変えた所、開始地点、
/// 残りは途中の点（距離で等分）で埋めて、コース全体に散らばるようにする。
/// 互いに離れた点だけを、優先の高い順に返す（地図に目印を置く場所を決めるのに使う）
public enum TrackKeyPoints {
    public enum Kind: Equatable, Sendable { case highest, farthest, turn, start, along }

    public struct Point: Equatable, Sendable {
        public let kind: Kind
        public let lat: Double
        public let lon: Double
    }

    /// - minTurn: これ以上（度）向きを変えた所を曲がり角とする
    /// - spacing: 点どうしをこれ（m）以上離す。nil ならコースの広がりの8分の1（250m以上）
    public static func find(_ track: [TrackPoint], limit: Int = 10, minTurn: Double = 50, spacing: Double? = nil) -> [Point] {
        guard track.count >= 2 else { return [] }
        var out: [Point] = []
        let lats = track.map(\.lat), lons = track.map(\.lon)
        let extent = Geo.distance(lats.min()!, lons.min()!, lats.max()!, lons.max()!)
        let gap = spacing ?? max(250, extent / 8)
        func add(_ k: Kind, _ lat: Double, _ lon: Double) {
            guard out.count < limit, out.allSatisfy({ Geo.distance($0.lat, $0.lon, lat, lon) >= gap }) else { return }
            out.append(Point(kind: k, lat: lat, lon: lon))
        }

        // 1. いちばん高い所（気圧計があり、起伏が10m以上あるとき）
        let alts = track.compactMap(\.alt)
        if let hi = alts.max(), let lo = alts.min(), hi - lo >= 10, let top = track.first(where: { $0.alt == hi }) {
            add(.highest, top.lat, top.lon)
        }

        // 2. 開始地点からいちばん離れた所（折り返し）
        if let far = track.max(by: { Geo.distance(track[0].lat, track[0].lon, $0.lat, $0.lon) < Geo.distance(track[0].lat, track[0].lon, $1.lat, $1.lon) }) {
            add(.farthest, far.lat, far.lon)
        }

        // 3. 曲がり角：線を単純化して、頂点での向きの変化が大きい順
        let simple = TrackShape.simplify(track.map { .init(lat: $0.lat, lon: $0.lon) }, tolerance: 40, smoothing: 0)
        if simple.count >= 3 {
            var turns: [(angle: Double, p: TrackShape.Point)] = []
            for i in 1..<(simple.count - 1) {
                let a = bearing(simple[i - 1], simple[i]), b = bearing(simple[i], simple[i + 1])
                var d = abs(b - a).truncatingRemainder(dividingBy: 360)
                if d > 180 { d = 360 - d }
                if d >= minTurn { turns.append((d, simple[i])) }
            }
            for t in turns.sorted(by: { $0.angle > $1.angle }) { add(.turn, t.p.lat, t.p.lon) }
        }

        // 4. 開始地点
        add(.start, track[0].lat, track[0].lon)

        // 5. 途中の点：距離で等分した点を、まだ近くに点がない所から
        if let total = track.last?.d, total > 0 {
            let n = 12
            for i in 1..<n {
                let target = total * Double(i) / Double(n)
                if let p = track.first(where: { $0.d >= target }) { add(.along, p.lat, p.lon) }
            }
        }
        return out
    }

    /// 北を0度とした向き（度）
    private static func bearing(_ a: TrackShape.Point, _ b: TrackShape.Point) -> Double {
        let dx = (b.lon - a.lon) * cos(a.lat * .pi / 180), dy = b.lat - a.lat
        return atan2(dx, dy) * 180 / .pi
    }
}
