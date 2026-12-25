import Foundation
import RunCore

/// 画面確認用の記録（起動引数 -loadSample のときだけ、記録が空なら入れる。画面に「デモ」とは出さない）
enum SampleData {
    /// 道：距離（m）から緯度・経度・高度（m）を返す
    struct Route {
        let at: (Double) -> (lat: Double, lon: Double, alt: Double)
    }

    static func loop(center: (Double, Double), radius: Double, hill: Double) -> Route {
        Route { d in
            let a = d / radius
            let lat = center.0 + radius * sin(a) / 111_195
            let lon = center.1 + radius * cos(a) / (111_195 * cos(center.0 * .pi / 180))
            return (lat, lon, hill * sin(a))
        }
    }

    /// 2点の間の往復。曲がりを少し付ける
    static func outAndBack(from a: (Double, Double), to b: (Double, Double), wiggle: Double, climb: Double) -> Route {
        let len = Geo.distance(a.0, a.1, b.0, b.1)
        return Route { d in
            let lap = d.truncatingRemainder(dividingBy: 2 * len)
            let x = lap <= len ? lap / len : 2 - lap / len
            let off = wiggle * sin(x * .pi * 9)
            let lat = a.0 + (b.0 - a.0) * x + off / 111_195
            let lon = a.1 + (b.1 - a.1) * x + off / 111_195
            // 往きに登り、帰りに下る（climb が0なら平ら）。少し起伏を足す
            let alt = climb * (x * x * (3 - 2 * x)) + (climb > 0 ? 25 * sin(x * .pi * 7) : 0)
            return (lat, lon, alt)
        }
    }

    /// 曲がりくねった周回コース。向きをゆっくり一回りさせながら揺らし、丘を足す（10mごとに先に作っておく）
    static func winding(start: (Double, Double), length: Double, hills: [(at: Double, height: Double, width: Double)]) -> Route {
        var pts: [(lat: Double, lon: Double, alt: Double)] = []
        var lat = start.0, lon = start.1
        let mLon = 111_195 * cos(start.0 * .pi / 180)
        var d = 0.0
        while d <= length + 10 {
            let f = d / length
            let heading = 2 * .pi * f + 0.9 * sin(2 * .pi * f * 5 + 0.7) + 0.5 * sin(2 * .pi * f * 13)
            let alt = hills.map { h in h.height * exp(-pow((d - h.at) / h.width, 2)) }.reduce(0, +)
            pts.append((lat, lon, alt))
            lat += 10 * cos(heading) / 111_195
            lon += 10 * sin(heading) / mLon
            d += 10
        }
        return Route { d in pts[min(pts.count - 1, max(0, Int(d / 10)))] }
    }

    struct Spec {
        let daysAgo: Double
        let hour: Double
        let route: Route
        let distance: Double
        /// 距離（m）からペース（秒/km）
        let pace: (Double) -> Double
        let plan: String
        var terrain: RunPolicy.Terrain? = nil
        var note = ""
        /// コーチの一言：(km, きっかけ, 文言)
        var coach: [(Double, CueKind, String)] = []
        var chat: [(ChatEntry.Role, String)] = []
    }

    @MainActor
    static func load(into model: AppModel) {
        guard model.runs.isEmpty else { return }
        let now = Date()
        let kokyo = loop(center: (35.6852, 139.7528), radius: 795, hill: 12)       // 1周 約5km
        let yoyogi = loop(center: (35.6717, 139.6949), radius: 330, hill: 4)        // 1周 約2km
        let sumida = outAndBack(from: (35.7125, 139.8000), to: (35.6790, 139.7905), wiggle: 40, climb: 0)
        let hills = winding(start: (35.6080, 139.4300), length: 16_000,
                            hills: [(2_500, 70, 900), (6_500, 135, 1_300), (11_000, 95, 1_000), (14_000, 40, 600)])
        let takao = outAndBack(from: (35.6325, 139.2700), to: (35.6251, 139.2437), wiggle: 30, climb: 420)

        let specs: [Spec] = [
            Spec(daysAgo: 0.4, hour: 7, route: hills, distance: 16_000, pace: { d in 330 + 25 * sin(d / 16_000 * .pi * 8) },
                 plan: "丘陵のアップダウンを16kmジョグ", note: "2つ目の長い登りで脚が重かった",
                 coach: [(0, .start, "今日はアップダウンのあるジョグです。登りはペースを気にせず、呼吸を一定に。"),
                         (6.5, .periodic, "長い登りでしたね。下りは脚を使いすぎず、力を抜いていきましょう。")]),
            Spec(daysAgo: 1, hour: 6.5, route: kokyo, distance: 10_050, pace: { d in d < 9000 ? 270 - d / 9000 * 2 : 263 },
                 plan: "ペース走でキロ4:30を10km", note: "最後まで余裕があった。息は8割くらい",
                 coach: [(0, .start, "鍛える時期のペース走です。4分30秒を10キロ、入りは落ち着いていきましょう。"),
                         (5, .periodic, "前回のペース走より楽に刻めています。このままあと5キロです。"),
                         (9, .periodic, "余裕があれば、最後の1キロだけ少し上げてもいいです。")],
                 chat: [(.assistant, "最後まで4分30秒を切って刻めました。9キロ以降に上げたのは、余裕があったからですか。"),
                        (.user, "そう。息は8割くらいで脚もまだ動いた"),
                        (.assistant, "いい状態です。次のペース走は12キロに延ばしても良さそうです。")]),
            Spec(daysAgo: 3, hour: 7, route: yoyogi, distance: 8_100, pace: { _ in 342 },
                 plan: "ジョグ", note: "楽だった"),
            Spec(daysAgo: 5, hour: 8, route: takao, distance: 10_400,
                 pace: { d in d < 5_200 ? 470 + 40 * sin(d / 300) : 330 },
                 plan: "高尾山でトレラン", terrain: .trail, note: "下りで左膝に少し違和感。登りは歩いた区間あり",
                 coach: [(0, .start, "今日はトレイルです。ペースは気にせず、急な登りは歩きましょう。"),
                         (5.2, .periodic, "ここから下りです。歩幅を小さくして、脚を使いすぎないように。"),
                         (8, .periodic, "左膝に違和感があれば、無理せず歩いてください。")],
                 chat: [(.assistant, "下りで少しペースが落ちました。左膝はどうでしたか。"),
                        (.user, "下りの後半で少し違和感。今は平気"),
                        (.assistant, "次のランは平らな道のジョグにして、膝の様子を見ましょう。")]),
            Spec(daysAgo: 7, hour: 6, route: sumida, distance: 20_200, pace: { d in d < 15_000 ? 330 : 330 + (d - 15_000) / 5_000 * 25 },
                 plan: "LSDで2時間", note: "15km以降に脚が重かった",
                 coach: [(0, .start, "LSDです。話せるくらいのペースで、上がりすぎに気をつけましょう。"),
                         (17, .fading, "ペースが落ちてきました。無理に戻さず、このまま楽に最後まで。")]),
            Spec(daysAgo: 9, hour: 19, route: kokyo, distance: 5_100, pace: { _ in 330 },
                 plan: "", note: ""),
            Spec(daysAgo: 12, hour: 6.5, route: kokyo, distance: 10_000, pace: { d in 300 - min(d, 9_999) / 1000 * 5 },
                 plan: "ビルドアップ5:00から4:10", note: "終盤きつかったが上げきれた",
                 coach: [(5, .periodic, "予定どおり上がっています。次の1キロは4分35秒です。"),
                         (9, .periodic, "最後の1キロです。4分10秒まで上げましょう。")]),
            Spec(daysAgo: 14, hour: 7, route: yoyogi, distance: 6_000, pace: { _ in 345 },
                 plan: "ジョグ", note: ""),
            Spec(daysAgo: 16, hour: 6, route: sumida, distance: 25_300, pace: { d in d < 18_000 ? 325 : 325 + (d - 18_000) / 7_000 * 40 },
                 plan: "30km走。キロ5:25で", note: "25kmで切り上げ。ふくらはぎが張った",
                 coach: [(20, .fading, "ペースが落ちています。大会まで時間があるので、今日は25キロで切り上げましょう。"),
                         (25, .goalReached, "お疲れさまでした。残りはゆっくり歩いて戻りましょう。")],
                 chat: [(.assistant, "18キロ以降にペースが落ちました。脚と息、どちらがきつかったですか。"),
                        (.user, "脚。ふくらはぎが張ってた"),
                        (.assistant, "張りが抜けるまで、2日ほどはジョグにしましょう。")]),
            Spec(daysAgo: 19, hour: 6.5, route: kokyo, distance: 15_100, pace: { d in 275 + d / 15_000 * 6 },
                 plan: "ペース走キロ4:35で15km", note: "後半少しきつい"),
            Spec(daysAgo: 23, hour: 7, route: yoyogi, distance: 8_000, pace: { _ in 340 },
                 plan: "ジョグ", note: ""),
            Spec(daysAgo: 26, hour: 19.5, route: kokyo, distance: 10_000, pace: { _ in 320 },
                 plan: "", note: ""),
            Spec(daysAgo: 30, hour: 9, route: kokyo, distance: 21_100, pace: { d in 280 + max(0, d - 15_000) / 6_000 * 15 },
                 plan: "ハーフの大会。1:38切りが目標", note: "1:39:20。15km以降に失速",
                 coach: [(15, .periodic, "ここからが勝負です。腕を振ってリズムを保ちましょう。")]),
        ]

        let cal = Calendar.current
        for s in specs {
            let day = cal.startOfDay(for: now.addingTimeInterval(-s.daysAgo * 86400))
            let start = day.addingTimeInterval(s.hour * 3600)
            var tracker = RunTracker(startedAt: start)
            var d = 0.0
            var t = 0.0
            var spoken: [SpokenEntry] = []
            var nextKm = 1.0
            while d < s.distance {
                let pace = s.pace(d)
                let p = s.route.at(d)
                tracker.addAltitude(p.alt)
                tracker.add(LocationSample(timestamp: start.addingTimeInterval(t), latitude: p.lat, longitude: p.lon,
                                           horizontalAccuracy: 5, speed: 1000 / pace))
                if Int(t) % 10 == 0 {
                    tracker.addCadence(s.terrain == .trail ? 168 + 6 * sin(d / 500) : 178 + 2 * sin(d / 700),
                                       at: start.addingTimeInterval(t))
                }
                if tracker.distance >= nextKm * 1000, let lap = tracker.splits.last {
                    spoken.append(SpokenEntry(t: t, d: tracker.distance, kind: .periodic,
                                              text: "\(Int(nextKm))キロ。\(SpeechFormat.pace(lap.pace ?? pace))。", coach: false))
                    nextKm += 1
                }
                t += 1
                d += 1000 / pace
            }
            for (km, kind, text) in s.coach {
                let dd = km * 1000
                spoken.append(SpokenEntry(t: tracker.time(atDistance: dd) ?? 0, d: dd, kind: kind, text: text, coach: true))
            }
            spoken.sort { $0.d == $1.d ? !$0.coach : $0.d < $1.d }

            var policy = PolicyFallback.policy(from: s.plan)
            policy.terrain = s.terrain ?? policy.terrain
            policy.source = .llm
            let rec = RunRecord(startedAt: start, plan: s.plan, policy: policy)
            rec.distance = tracker.distance
            rec.seconds = tracker.track.last?.t ?? 0
            rec.track = tracker.track
            rec.splits = tracker.splitsIncludingPartial(at: start.addingTimeInterval(t))
            rec.cadence = tracker.cadence
            rec.spoken = spoken
            rec.endedAt = start.addingTimeInterval(t)
            rec.finished = true
            rec.note = s.note
            rec.chat = s.chat.enumerated().map { i, c in
                ChatEntry(role: c.0, text: c.1, at: start.addingTimeInterval(t + 600 + Double(i) * 60))
            }
            model.context.insert(rec)
        }
        try? model.context.save()

        if model.goals.isEmpty {
            let f = DateFormatter()
            f.locale = Locale(identifier: "ja_JP")
            f.dateFormat = "M月d日"
            let race = f.string(from: now.addingTimeInterval(70 * 86400))
            _ = model.addGoal("\(race)のフルマラソンでサブ3.5。今は追い込みの時期")
            _ = model.addGoal("左膝を痛めやすいので、違和感があったら無理しない")
            let half = model.addGoal("ハーフで1時間38分を切る")
            model.complete(half, result: "1:39:20。15km以降に失速", at: now.addingTimeInterval(-30 * 86400))
        }
        model.reload()
    }

    /// デモの記録をすべて消し、デモの目標（文章が一致するもの）も消す。本人が足した目標は残す。起動引数 -clearSample
    @MainActor static func clear(from model: AppModel) {
        for r in model.runs { model.context.delete(r) }
        let demo = ["左膝を痛めやすいので、違和感があったら無理しない", "ハーフで1時間38分を切る"]
        for g in model.goals where demo.contains(g.text) || g.text.hasSuffix("のフルマラソンでサブ3.5。今は追い込みの時期") {
            model.context.delete(g)
        }
        try? model.context.save()
        model.reload()
    }
}
