import CoreLocation
import MapKit
import RunCore
import RunServices
import SeriesShared

/// 図に添える目印の名前と位置
struct Landmark: Codable, Equatable, Sendable {
    let name: String
    let lat: Double
    let lon: Double
}

/// 走った跡の要所（いちばん高い所、折り返し、大きく曲がった所、開始地点、途中の点）の近くから、目印を数か所選ぶ。
/// 候補は Apple マップの周辺施設と、その地点の地名・名所（逆ジオコーディング）。どれを目印にするかはコーチ（LLM）が選ぶ。
/// LLM が使えないときは、公園・駅などの種類に絞って要所にいちばん近いものを選ぶ
@MainActor
enum LandmarkService {
    /// 探している最中のもの（終了時に始めたものを、詳細を開いたときにも待てるように）
    private static var inflight: [UUID: Task<[Landmark], Never>] = [:]

    /// 記録に保存済みならそれを返す。なければ選んで保存する。探している最中ならその結果を待つ。
    /// ふつうはランの終了時に呼ぶ。そのとき通信できなかったものは、詳細を開いたときに探す
    static func landmarks(for run: RunRecord, coach: Coach?, save: @escaping () -> Void, limit: Int = 8) async -> [Landmark] {
        if let saved = run.landmarks { return saved }
        if let t = inflight[run.id] { return await t.value }
        let t = Task { await pick(for: run, coach: coach, save: save, limit: limit) }
        inflight[run.id] = t
        let v = await t.value
        inflight[run.id] = nil
        return v
    }

    private static func pick(for run: RunRecord, coach: Coach?, save: () -> Void, limit: Int) async -> [Landmark] {
        let keys = TrackKeyPoints.find(run.track, limit: limit + 2)
        guard !keys.isEmpty else { return [] }
        let near = await candidates(around: keys)
        let names = Set(near.map(\.0.name))
        let found = near + (await famous(along: run.track)).filter { !names.contains($0.0.name) }
        guard !found.isEmpty else { SeriesLog.event("landmarks", ["result": "noCandidates"]); return [] }   // 通信できないときは保存せず、次に開いたときにまた探す

        var chosen: [Landmark] = []
        if let coach, let picks = try? await coach.pickLandmarks(found.map(\.0), plan: run.plan, limit: limit) {
            chosen = picks.map { Landmark(name: $0.label, lat: found[$0.index].1.latitude, lon: found[$0.index].1.longitude) }
        } else if coach == nil {
            chosen = fallback(found, keys: keys, limit: limit)
        } else {
            SeriesLog.event("landmarks", ["result": "llmFailed", "candidates": .int(found.count)])
            return []   // LLM が失敗したときも保存しない
        }
        SeriesLog.event("landmarks", ["result": coach == nil ? "fallback" : "llm", "candidates": .int(found.count), "chosen": .int(chosen.count)])
        #if DEBUG
        print("[目印] 候補:", found.map { "\($0.0.name)(\($0.0.category),\($0.0.near),\(Int($0.0.distance))m)" }.joined(separator: " / "))
        print("[目印] 選んだ:", chosen.map(\.name).joined(separator: " / "), coach == nil ? "（LLMなし）" : "（LLM）")
        #endif
        run.landmarks = chosen
        save()
        return chosen
    }

    // MARK: 候補を集める

    private static func label(_ k: TrackKeyPoints.Kind) -> String {
        switch k {
        case .highest: "いちばん高い所"; case .farthest: "折り返し"; case .turn: "曲がり角"; case .start: "開始地点"; case .along: "途中"
        }
    }

    /// 要所ごとに、目印になりやすい種類の施設（半径800m、近い順に8件）、ごく近くの施設（半径250m、近い順に5件）、その地点の名所・地名
    private static func candidates(around keys: [TrackKeyPoints.Point]) async -> [(Coach.LandmarkCandidate, CLLocationCoordinate2D)] {
        var out: [(Coach.LandmarkCandidate, CLLocationCoordinate2D)] = []
        var names = Set<String>()
        func add(_ name: String, _ category: String, _ k: TrackKeyPoints.Point, _ c: CLLocationCoordinate2D) {
            let name = name.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, names.insert(name).inserted else { return }
            let d = Geo.distance(k.lat, k.lon, c.latitude, c.longitude)
            out.append((.init(name: name, category: category, near: label(k.kind), distance: d), c))
        }
        func search(_ k: TrackKeyPoints.Point, radius: Double, filter: MKPointOfInterestFilter?, count: Int) async {
            let request = MKLocalPointsOfInterestRequest(center: CLLocationCoordinate2D(latitude: k.lat, longitude: k.lon), radius: radius)
            if let filter { request.pointOfInterestFilter = filter }
            guard let items = try? await MKLocalSearch(request: request).start().mapItems else { return }
            let near = items.map { ($0, coordinate($0)) }
                .sorted { Geo.distance(k.lat, k.lon, $0.1.latitude, $0.1.longitude) < Geo.distance(k.lat, k.lon, $1.1.latitude, $1.1.longitude) }
                .prefix(count)
            for (item, c) in near {
                add(item.name ?? "", item.pointOfInterestCategory?.rawValue.replacingOccurrences(of: "MKPOICategory", with: "") ?? "", k, c)
            }
        }
        for k in keys {
            await search(k, radius: 800, filter: MKPointOfInterestFilter(including: placeCategories), count: 8)
            await search(k, radius: 250, filter: nil, count: 5)
            if let p = try? await CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: k.lat, longitude: k.lon), preferredLocale: Locale(identifier: "ja_JP")).first {
                let c = CLLocationCoordinate2D(latitude: k.lat, longitude: k.lon)
                for a in p.areasOfInterest ?? [] { add(a, "名所・自然", k, c) }
                if let s = p.subLocality ?? p.locality { add(s, "地名", k, c) }
            }
        }
        return out
    }

    /// コースのまわりで名の通った名所（地図の「名所」の検索で上位に出るもの）。要所の近くでなくても、
    /// コースから1.5km以内なら候補にする（例：近くを通ったときのスカイツリー）。距離はコースからいちばん近い所まで
    private static func famous(along track: [TrackPoint]) async -> [(Coach.LandmarkCandidate, CLLocationCoordinate2D)] {
        var pts: [TrackPoint] = []
        var next = 0.0
        for p in track where p.d >= next { pts.append(p); next = p.d + 100 }
        guard let lat0 = pts.map(\.lat).min(), let lat1 = pts.map(\.lat).max(),
              let lon0 = pts.map(\.lon).min(), let lon1 = pts.map(\.lon).max() else { return [] }
        let center = CLLocationCoordinate2D(latitude: (lat0 + lat1) / 2, longitude: (lon0 + lon1) / 2)
        let margin = 1500.0
        let height = Geo.distance(lat0, center.longitude, lat1, center.longitude) + margin * 2
        let width = Geo.distance(center.latitude, lon0, center.latitude, lon1) + margin * 2
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = "名所"
        request.resultTypes = .pointOfInterest
        request.region = MKCoordinateRegion(center: center, latitudinalMeters: height, longitudinalMeters: width)
        guard let items = try? await MKLocalSearch(request: request).start().mapItems else { return [] }
        var out: [(Coach.LandmarkCandidate, CLLocationCoordinate2D)] = []
        for item in items {
            let c = coordinate(item)
            let d = pts.map { Geo.distance($0.lat, $0.lon, c.latitude, c.longitude) }.min() ?? .infinity
            guard d <= margin, let name = item.name?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { continue }
            let category = item.pointOfInterestCategory?.rawValue.replacingOccurrences(of: "MKPOICategory", with: "") ?? ""
            out.append((.init(name: name, category: category, near: "コース沿いの名所", distance: d), c))
        }
        return out
    }

    /// 目印になりやすい種類
    private static let placeCategories: [MKPointOfInterestCategory] = [
        .park, .nationalPark, .publicTransport, .castle, .fortress, .landmark, .nationalMonument, .stadium,
        .zoo, .aquarium, .amusementPark, .beach, .marina, .museum, .university, .library, .theater,
        .planetarium, .conventionCenter, .fairground, .hiking, .campground, .golf, .baseball, .soccer, .skiing,
    ]

    private static func coordinate(_ item: MKMapItem) -> CLLocationCoordinate2D {
        if #available(iOS 26.0, *) { return item.location.coordinate }
        return item.placemark.coordinate
    }

    // MARK: LLM なしのとき

    private static let places: Set<String> = [
        "Park", "NationalPark", "PublicTransport", "Castle", "Fortress", "Landmark", "NationalMonument", "Stadium",
        "Zoo", "Aquarium", "AmusementPark", "Beach", "Marina", "Museum", "University", "Hiking", "名所・自然",
    ]

    private static func fallback(_ found: [(Coach.LandmarkCandidate, CLLocationCoordinate2D)], keys: [TrackKeyPoints.Point], limit: Int) -> [Landmark] {
        var chosen: [Landmark] = []
        for k in keys where chosen.count < limit {
            let best = found.filter { $0.0.near == label(k.kind) && places.contains($0.0.category) && $0.0.distance <= 300 }
                .min { $0.0.distance < $1.0.distance }
            if let b = best, !chosen.contains(where: { $0.name == b.0.name }) {
                chosen.append(Landmark(name: b.0.name, lat: b.1.latitude, lon: b.1.longitude))
            }
        }
        return chosen
    }
}
