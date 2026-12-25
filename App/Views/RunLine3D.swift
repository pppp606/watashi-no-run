import RunCore
import SwiftUI
import WatashiUI

/// ランの線を立体にして斜め上から見る（地図は使わない）。高さは気圧計の高度を強調したもの。
/// 線は約50mごとに取り、なめらかにしてあるので、実際の道と完全には一致しない
struct RunLine3D: View {
    let track: [TrackPoint]
    /// 地面に置く目印（名前と位置）
    var landmarks: [Landmark] = []
    /// 見下ろす角度（水平から、度）。低い位置から見て起伏を見せる
    var elevation: Double = 14
    /// 線を回す角度（度）
    var yaw: Double = -28

    private struct P3 { var x: Double; var y: Double; var z: Double }

    /// 50mごとに取り、5点の移動平均でなめらかにした点（東・北・高さ、m）
    private var points: [P3] {
        guard let first = track.first, track.count >= 2 else { return [] }
        let mLat = 111_320.0, mLon = 111_320.0 * cos(first.lat * .pi / 180)
        var raw: [P3] = []
        var next = 0.0
        for p in track where p.d >= next {
            raw.append(P3(x: (p.lon - first.lon) * mLon, y: (p.lat - first.lat) * mLat, z: p.alt ?? 0))
            next = p.d + 50
        }
        if let l = track.last { raw.append(P3(x: (l.lon - first.lon) * mLon, y: (l.lat - first.lat) * mLat, z: l.alt ?? 0)) }
        guard raw.count >= 3 else { return raw }
        let w = 2
        return raw.indices.map { i in
            let s = raw[max(0, i - w)...min(raw.count - 1, i + w)]
            let n = Double(s.count)
            return P3(x: s.map(\.x).reduce(0, +) / n, y: s.map(\.y).reduce(0, +) / n, z: s.map(\.z).reduce(0, +) / n)
        }
    }

    var body: some View {
        Canvas { ctx, size in
            let pts = points
            guard pts.count >= 2 else { return }
            // 高さ：横の広がりの4分の1までになるよう強調。平らなコースが浮きすぎないよう、強調は8倍まで
            let spanXY = max(1, max(pts.map(\.x).max()! - pts.map(\.x).min()!, pts.map(\.y).max()! - pts.map(\.y).min()!))
            let zMin = pts.map(\.z).min()!, zRange = max(1, pts.map(\.z).max()! - zMin)
            let exag = min(spanXY * 0.25 / zRange, 8)
            let yawR = yaw * .pi / 180, e = elevation * .pi / 180
            func project(_ p: P3, ground: Bool = false) -> CGPoint {
                let x = p.x * cos(yawR) - p.y * sin(yawR)
                let y = p.x * sin(yawR) + p.y * cos(yawR)
                let z = ground ? 0 : (p.z - zMin) * exag
                return CGPoint(x: x, y: -(y * sin(e)) - z * cos(e))
            }
            let line = pts.map { project($0) }, shadow = pts.map { project($0, ground: true) }
            let first = track[0]
            let mLat = 111_320.0, mLon = 111_320.0 * cos(first.lat * .pi / 180)
            let marks = landmarks.map { m in (m, project(P3(x: (m.lon - first.lon) * mLon, y: (m.lat - first.lat) * mLat, z: 0), ground: true)) }
            // 画面に収める（目印も入るように）
            let all = line + shadow + marks.map(\.1)
            let minX = all.map(\.x).min()!, maxX = all.map(\.x).max()!, minY = all.map(\.y).min()!, maxY = all.map(\.y).max()!
            let pad: CGFloat = 36
            let k = min((size.width - pad * 2) / max(1, maxX - minX), (size.height - pad * 2) / max(1, maxY - minY))
            let ox = (size.width - (maxX - minX) * k) / 2 - minX * k, oy = (size.height - (maxY - minY) * k) / 2 - minY * k
            func fit(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * k + ox, y: p.y * k + oy) }
            func path(_ ps: [CGPoint]) -> Path {
                var path = Path()
                path.move(to: fit(ps[0]))
                for p in ps.dropFirst() { path.addLine(to: fit(p)) }
                return path
            }
            // 地面の影（灰）、立体の線（黒）の順に描く。縦の線は引かない
            ctx.stroke(path(shadow), with: .color(WColor.quiet), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            // 目印の点は線の下に
            for (_, p) in marks {
                let q = fit(p)
                ctx.fill(Path(ellipseIn: CGRect(x: q.x - 3, y: q.y - 3, width: 6, height: 6)), with: .color(WColor.quiet))
            }
            ctx.stroke(path(line), with: .color(WColor.ink), style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
            // 目印の名前は線の上に（白い下地で線が透けないように）。点の下、入らなければ上に置き、
            // 左右の端で切れないよう内側へ寄せる。先に置いた名前と重なるなら名前は出さない（点だけ残す）
            var placed: [CGRect] = []
            for (m, p) in marks {
                let q = fit(p)
                let label = ctx.resolve(Text(m.name).font(WFont.fine).foregroundStyle(WColor.secondary))
                let ts = label.measure(in: CGSize(width: 200, height: 40))
                let cx = min(max(q.x, ts.width / 2 + 4), size.width - ts.width / 2 - 4)
                let below = CGRect(x: cx - ts.width / 2 - 3, y: q.y + 5, width: ts.width + 6, height: ts.height + 2)
                let above = below.offsetBy(dx: 0, dy: -(ts.height + 2) - 10)
                guard let box = [below, above].first(where: { b in !placed.contains { $0.intersects(b.insetBy(dx: -2, dy: -1)) } }) else { continue }
                placed.append(box)
                ctx.fill(Path(roundedRect: box, cornerRadius: 3), with: .color(WColor.paper.opacity(0.9)))
                ctx.draw(label, at: CGPoint(x: cx, y: box.minY + 1), anchor: .top)
            }
            // 開始は白抜き、終わりは黒の点
            let s = fit(line[0]), g = fit(line[line.count - 1])
            ctx.fill(Path(ellipseIn: CGRect(x: s.x - 6, y: s.y - 6, width: 12, height: 12)), with: .color(WColor.paper))
            ctx.stroke(Path(ellipseIn: CGRect(x: s.x - 6, y: s.y - 6, width: 12, height: 12)), with: .color(WColor.ink), lineWidth: 2.5)
            ctx.fill(Path(ellipseIn: CGRect(x: g.x - 5, y: g.y - 5, width: 10, height: 10)), with: .color(WColor.ink))
        }
        .background(WColor.paper)
        .accessibilityLabel("ランの線")
    }
}
