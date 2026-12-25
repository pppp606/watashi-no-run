import Foundation

/// 地図に描く線の形を整える。細かい揺れと、まっすぐな所の点を落とし（Douglas–Peucker）、残った点をなめらかにつなぐ（Chaikin）。
/// 距離や記録には使わない（描くときだけ）
public enum TrackShape {
    public struct Point: Equatable, Sendable {
        public var lat: Double
        public var lon: Double
        public init(lat: Double, lon: Double) { self.lat = lat; self.lon = lon }
    }

    /// - tolerance: 線からこれ（m）以内の点は落とす
    /// - smoothing: なめらかにする回数（1回で角が1段丸くなる）
    public static func simplify(_ pts: [Point], tolerance: Double = 25, smoothing: Int = 2) -> [Point] {
        guard pts.count > 2 else { return pts }
        // 最初の点のまわりで平面（m）に直して計算する
        let lat0 = pts[0].lat * .pi / 180
        let mLat = 111_320.0, mLon = 111_320.0 * cos(lat0)
        let xy = pts.map { (x: ($0.lon - pts[0].lon) * mLon, y: ($0.lat - pts[0].lat) * mLat) }
        var keep = [Bool](repeating: false, count: pts.count)
        keep[0] = true
        keep[pts.count - 1] = true
        var stack = [(0, pts.count - 1)]
        while let (a, b) = stack.popLast() {
            guard b > a + 1 else { continue }
            var far = 0.0, idx = -1
            for i in (a + 1)..<b {
                let d = distance(xy[i], xy[a], xy[b])
                if d > far { far = d; idx = i }
            }
            if far > tolerance, idx >= 0 {
                keep[idx] = true
                stack.append((a, idx))
                stack.append((idx, b))
            }
        }
        var out = pts.indices.filter { keep[$0] }.map { pts[$0] }
        for _ in 0..<smoothing where out.count > 2 {
            var next = [out[0]]
            for (p, q) in zip(out, out.dropFirst()) {
                next.append(Point(lat: 0.75 * p.lat + 0.25 * q.lat, lon: 0.75 * p.lon + 0.25 * q.lon))
                next.append(Point(lat: 0.25 * p.lat + 0.75 * q.lat, lon: 0.25 * p.lon + 0.75 * q.lon))
            }
            next.append(out[out.count - 1])
            out = next
        }
        return out
    }

    /// 点 p と線分 a–b の距離（m）
    private static func distance(_ p: (x: Double, y: Double), _ a: (x: Double, y: Double), _ b: (x: Double, y: Double)) -> Double {
        let dx = b.x - a.x, dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        if len2 == 0 { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }
}
