import MapKit
import RunCore
import SwiftUI
import WatashiUI

/// ランの軌跡を線で描く地図。選んでいるランは黒い太線、ほかは灰色の細線
struct RunLinesMap: View {
    let runs: [RunRecord]
    var selection: UUID?
    /// 線を押したとき（nil なら押しても何もしない）
    var onSelect: ((UUID?) -> Void)?
    var interactive = true
    /// 現在地を出す（地図のタブ）
    var showsUser = false
    @State private var position: MapCameraPosition = .automatic
    @State private var lines: [UUID: [[CLLocationCoordinate2D]]] = [:]

    var body: some View {
        MapReader { proxy in
            Map(position: $position, interactionModes: interactive ? [.pan, .zoom, .rotate] : []) {
                // 選んでいないランを先に（下に）描く
                ForEach(runs.filter { $0.id != selection }) { r in
                    ForEach(Array((lines[r.id] ?? []).enumerated()), id: \.offset) { _, seg in
                        MapPolyline(coordinates: seg).stroke(WColor.quiet, lineWidth: 2)
                    }
                }
                if let id = selection {
                    ForEach(Array((lines[id] ?? []).enumerated()), id: \.offset) { _, seg in
                        MapPolyline(coordinates: seg).stroke(WColor.ink, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                    }
                }
                if showsUser { UserAnnotation() }
            }
            .mapControls { if showsUser { MapUserLocationButton() } }
            .mapStyle(.standard(pointsOfInterest: .excludingAll))
            .onTapGesture { pt in
                guard let onSelect else { return }
                onSelect(nearest(to: pt, proxy: proxy))
            }
        }
        .onAppear {
            rebuildLines()
            focus(animated: false)
        }
        .onChange(of: runs.map(\.id)) { _, _ in rebuildLines() }
        .onChange(of: selection) { _, _ in focus(animated: true) }
    }

    /// 押した点に一番近い線のラン（画面上で28pt以内）。なければ nil
    private func nearest(to pt: CGPoint, proxy: MapProxy) -> UUID? {
        var best: (UUID, CGFloat)?
        for (id, segs) in lines {
            for seg in segs {
                for c in seg {
                    guard let p = proxy.convert(c, to: .local) else { continue }
                    let d = hypot(p.x - pt.x, p.y - pt.y)
                    if d < (best?.1 ?? 28) { best = (id, d) }
                }
            }
        }
        return best?.0
    }

    /// 地図用に点を間引く（1本あたり最大400点、区間ごと）。作った線は覚えておく
    private func rebuildLines() {
        var out: [UUID: [[CLLocationCoordinate2D]]] = [:]
        for r in runs { out[r.id] = RunLineCache.lines(for: r) }
        lines = out
    }

    /// 選んだランに寄る。選んでいなければ、最新のランから15km以内のランが収まる範囲（遠出の1本で地図が広がりすぎないように）
    private func focus(animated: Bool) {
        let coords: [CLLocationCoordinate2D]
        if let id = selection, let segs = lines[id] {
            coords = segs.flatMap { $0 }
        } else if selection == nil, let latest = runs.max(by: { $0.startedAt < $1.startedAt }), let home = lines[latest.id]?.first?.first {
            coords = runs.flatMap { r -> [CLLocationCoordinate2D] in
                guard let first = lines[r.id]?.first?.first,
                      Geo.distance(home.latitude, home.longitude, first.latitude, first.longitude) <= 15_000 else { return [] }
                return lines[r.id]?.flatMap { $0 } ?? []
            }
        } else {
            return
        }
        guard let minLat = coords.map(\.latitude).min(), let maxLat = coords.map(\.latitude).max(),
              let minLon = coords.map(\.longitude).min(), let maxLon = coords.map(\.longitude).max() else { return }
        let span = MKCoordinateSpan(latitudeDelta: max(0.004, (maxLat - minLat) * 1.4), longitudeDelta: max(0.004, (maxLon - minLon) * 1.4))
        let center = CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: (minLon + maxLon) / 2)
        let region = MKCoordinateRegion(center: center, span: span)
        if animated { withAnimation { position = .region(region) } } else { position = .region(region) }
    }
}

/// 日付の書式。DateFormatter は作るのが重いので使い回す
@MainActor
enum RunDay {
    private static func make(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ja_JP")
        f.dateFormat = format
        return f
    }
    private static let short = make("M/d E")
    private static let dayOnly = make("d日 E")
    private static let month = make("yyyy年M月")
    private static let time = make("H:mm")
    private static let full = make("yyyy/M/d")

    static func text(_ d: Date) -> String { short.string(from: d) }
    static func day(_ d: Date) -> String { dayOnly.string(from: d) }
    static func monthTitle(_ d: Date) -> String { month.string(from: d) }
    static func clock(_ d: Date) -> String { time.string(from: d) }
    static func date(_ d: Date) -> String { full.string(from: d) }
}

/// 地図用に間引いた線。ランごとに一度だけ作る（タブを切り替えるたびに軌跡を読み直さない）
@MainActor
enum RunLineCache {
    private static var cache: [UUID: (count: Int, segs: [[CLLocationCoordinate2D]])] = [:]

    static func lines(for r: RunRecord) -> [[CLLocationCoordinate2D]] {
        let t = r.track
        if let c = cache[r.id], c.count == t.count { return c.segs }
        var segs: [[CLLocationCoordinate2D]] = []
        if t.count >= 2 {
            let step = max(1, t.count / 400)
            var current: [CLLocationCoordinate2D] = []
            var seg = t[0].seg
            for (i, p) in t.enumerated() {
                if p.seg != seg {
                    if current.count >= 2 { segs.append(current) }
                    current = []
                    seg = p.seg
                }
                if i % step == 0 || i == t.count - 1 { current.append(CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon)) }
            }
            if current.count >= 2 { segs.append(current) }
        }
        cache[r.id] = (t.count, segs)
        return segs
    }
}
