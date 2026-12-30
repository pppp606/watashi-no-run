import Foundation
import Testing
@testable import RunCore

/// 北へ一定のペースで進む測位を作る（1秒ごと）
func straightRun(start: Date, seconds: Int, pace: Double, accuracy: Double = 5, from offset: Int = 0, lat0: Double = 35.6) -> [LocationSample] {
    let mPerDeg = 111_195.0
    let speed = 1000 / pace
    return (offset..<(offset + seconds)).map { i in
        LocationSample(timestamp: start.addingTimeInterval(Double(i)), latitude: lat0 + Double(i) * speed / mPerDeg,
                       longitude: 139.7, horizontalAccuracy: accuracy, speed: speed)
    }
}

/// 区間ごとにペースを変えた測位
func variableRun(start: Date, legs: [(seconds: Int, pace: Double)], accuracy: Double = 5) -> [LocationSample] {
    let mPerDeg = 111_195.0
    var out: [LocationSample] = []
    var lat = 35.6
    var t = 0
    for leg in legs {
        let v = 1000 / leg.pace
        for _ in 0..<leg.seconds {
            out.append(LocationSample(timestamp: start.addingTimeInterval(Double(t)), latitude: lat, longitude: 139.7, horizontalAccuracy: accuracy, speed: v))
            lat += v / mPerDeg
            t += 1
        }
    }
    return out
}

@Suite struct FormatTests {
    @Test func pace() {
        #expect(RunFormat.pace(270) == "4:30")
        #expect(RunFormat.pace(nil) == "—")
        #expect(SpeechFormat.pace(312) == "5分12秒")
        #expect(SpeechFormat.pace(300) == "5分ちょうど")
    }

    @Test func distanceAndDuration() {
        #expect(SpeechFormat.distance(3000) == "3キロ")
        #expect(SpeechFormat.distance(3500) == "3.5キロ")
        #expect(SpeechFormat.distance(500) == "500メートル")
        #expect(SpeechFormat.duration(3725) == "1時間2分")
        #expect(SpeechFormat.duration(3725, withSeconds: true) == "1時間2分5秒")
        #expect(SpeechFormat.duration(1200) == "20分")
        #expect(RunFormat.duration(6723) == "1:52:03")
        #expect(RunFormat.duration(2200) == "36:40")
    }

    @Test func diff() {
        #expect(SpeechFormat.diff(pace: 278, target: 270) == "目標より8秒遅い")
        #expect(SpeechFormat.diff(pace: 265, target: 270) == "目標より5秒速い")
        #expect(SpeechFormat.diff(pace: 272, target: 270) == "目標どおり")
    }
}

@Suite struct PolicyFallbackTests {
    @Test func paceRun() {
        let p = PolicyFallback.policy(from: "ペースランでキロ4:30で行けるところまで走る予定です")
        #expect(p.targetPace == 270)
        #expect(p.fastBound == 260)
        #expect(p.slowBound == 280)
        #expect(p.plannedDistance == nil)
        #expect(p.intervalUnit == .distance && p.intervalValue == 1000)
        #expect(p.summary == "1kmごと・4:20–4:40 /km・距離未定")
    }

    @Test func lsdByTime() {
        let p = PolicyFallback.policy(from: "今日はLSDで2時間が目標です")
        #expect(p.plannedDuration == 7200)
        #expect(p.targetPace == nil)
        #expect(p.intervalUnit == .time && p.intervalValue == 600)
    }

    @Test func variants() {
        #expect(PolicyFallback.policy(from: "キロ5分半で10キロ").targetPace == 330)
        #expect(PolicyFallback.policy(from: "キロ5分半で10キロ").plannedDistance == 10_000)
        #expect(PolicyFallback.policy(from: "４分５０秒で１５ｋｍ").targetPace == 290)
        #expect(PolicyFallback.policy(from: "４分５０秒で１５ｋｍ").plannedDistance == 15_000)
        #expect(PolicyFallback.policy(from: "キロ5分で90分").plannedDuration == 5400)
        #expect(PolicyFallback.policy(from: "キロ5分で90分").targetPace == 300)
        #expect(PolicyFallback.policy(from: "1時間半ジョグ").plannedDuration == 5400)
        #expect(PolicyFallback.policy(from: "").summary == "1kmごと")
        #expect(PolicyFallback.policy(from: "4:30/kmで").plannedDistance == nil)
    }

    @Test func sanitize() {
        let p = RunPolicy(intervalUnit: .distance, intervalValue: 50, targetPace: 270, fastBound: 300, slowBound: 250).sanitized()
        #expect(p.intervalValue == 200)
        #expect(p.fastBound == nil && p.slowBound == nil)
    }
}

@Suite struct TrackerTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func steadyPaceAndSplits() {
        var t = RunTracker(startedAt: start)
        for s in straightRun(start: start, seconds: 1350, pace: 270) { t.add(s) }
        #expect(abs(t.distance - 5000) < 30)
        #expect(t.splits.count == 4 || t.splits.count == 5)
        for s in t.splits { #expect(abs((s.pace ?? 0) - 270) < 2) }
        #expect(abs((t.recentPace() ?? 0) - 270) < 3)
        #expect(abs((t.averagePace ?? 0) - 270) < 3)
    }

    @Test func badAccuracyAndJumpsIgnored() {
        var t = RunTracker(startedAt: start)
        var samples = straightRun(start: start, seconds: 200, pace: 300)
        // 精度の悪い点と飛び
        samples[50].horizontalAccuracy = 80
        samples[100].latitude += 0.01
        for s in samples { t.add(s) }
        #expect(abs(t.distance - 199.0 / 300 * 1000) < 15)
    }

    @Test func stationaryJitterNotCounted() {
        var t = RunTracker(startedAt: start)
        for i in 0..<120 {
            let j = Double(i % 2) * 0.00002 // 約2m
            t.add(LocationSample(timestamp: start.addingTimeInterval(Double(i)), latitude: 35.6 + j, longitude: 139.7, horizontalAccuracy: 5, speed: 0))
        }
        #expect(t.distance < 5)
    }

    @Test func pauseExcludesTimeAndGap() {
        var t = RunTracker(startedAt: start)
        for s in straightRun(start: start, seconds: 300, pace: 300) { t.add(s) }
        t.pause(at: start.addingTimeInterval(300))
        t.resume(at: start.addingTimeInterval(600))
        // 一時停止中に500m離れた場所から再開
        for s in straightRun(start: start, seconds: 300, pace: 300, from: 600, lat0: 35.605) { t.add(s) }
        #expect(abs(t.elapsed(at: start.addingTimeInterval(900)) - 600) < 0.5)
        #expect(abs(t.distance - 2000) < 20)
        #expect(Set(t.track.map(\.seg)) == [0, 1])
    }

    @Test func gpsWeak() {
        var t = RunTracker(startedAt: start)
        for s in straightRun(start: start, seconds: 60, pace: 300) { t.add(s) }
        #expect(!t.isGPSWeak(at: start.addingTimeInterval(65)))
        #expect(t.isGPSWeak(at: start.addingTimeInterval(85)))
    }
}

@Suite struct CueEngineTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    func run(_ samples: [LocationSample], policy: RunPolicy, baseline: Double? = nil, altitude: ((Double) -> Double)? = nil) -> [Cue] {
        var t = RunTracker(startedAt: start)
        var e = CueEngine(policy: policy)
        e.baselinePace = baseline
        var cues: [Cue] = []
        for s in samples {
            if let altitude { t.addAltitude(altitude(t.distance)) }
            t.add(s)
            cues += e.update(RunSnapshot(elapsed: t.elapsed(at: s.timestamp), distance: t.distance, recentPace: t.recentPace(),
                                         gpsWeak: t.isGPSWeak(at: s.timestamp), grade: t.recentGrade()))
        }
        return cues
    }

    @Test func noTooSlowOnClimb() {
        let p = PolicyFallback.policy(from: "4:30")
        // 1.2kmまで平地を4:30、そのあと8%の登りを6:00
        let samples = variableRun(start: start, legs: [(324, 270), (900, 360)])
        let flat = run(samples, policy: p)
        #expect(!flat.filter { $0.kind == .tooSlow }.isEmpty)
        let hill = run(samples, policy: p, altitude: { d in max(0, d - 1200) * 0.08 })
        #expect(hill.filter { $0.kind == .tooSlow }.isEmpty, "\(hill)")
    }

    @Test func noTooFastOnDescent() {
        let p = RunPolicy(fastBound: 330)
        let samples = straightRun(start: start, seconds: 1200, pace: 290)
        let down = run(samples, policy: p, altitude: { d in -d * 0.06 })
        #expect(down.filter { $0.kind == .tooFast }.isEmpty)
    }

    @Test func noFadingOnTrail() {
        let samples = variableRun(start: start, legs: [(900, 300), (900, 360)])
        let road = run(samples, policy: .default, baseline: 300)
        #expect(!road.filter { $0.kind == .fading }.isEmpty)
        let trail = run(samples, policy: RunPolicy(terrain: .trail), baseline: 300)
        #expect(trail.filter { $0.kind == .fading }.isEmpty)
    }

    @Test func periodicEveryKm() {
        let cues = run(straightRun(start: start, seconds: 1360, pace: 270), policy: .default)
        #expect(cues.filter { $0.kind == .periodic }.count == 5)
        #expect(cues.allSatisfy { $0.kind == .periodic })
    }

    @Test func timeInterval() {
        let p = RunPolicy(intervalUnit: .time, intervalValue: 600)
        let cues = run(straightRun(start: start, seconds: 1850, pace: 360), policy: p)
        #expect(cues.filter { $0.kind == .periodic }.map { Int($0.elapsed) } == [600, 1200, 1800])
    }

    @Test func tooSlowNeedsSustain() {
        let p = PolicyFallback.policy(from: "4:30")
        // 1.5km目標どおり → 30秒だけ遅い → 戻る → 長く遅い
        let samples = variableRun(start: start, legs: [(400, 270), (30, 330), (200, 270), (600, 320)])
        let cues = run(samples, policy: p)
        let slow = cues.filter { $0.kind == .tooSlow }
        // 30秒だけの遅れ（1.5km付近）では言わず、長い遅れ（2.5km以降）で初めて言う
        #expect(slow.first.map { $0.distance > 2500 } == true, "\(cues)")
        #expect(slow.count == 3)
        #expect(cues.filter { $0.kind == .tooFast }.isEmpty)
    }

    @Test func tooFastCooldown() {
        let p = RunPolicy(fastBound: 330)
        let cues = run(straightRun(start: start, seconds: 1500, pace: 290), policy: p)
        let fast = cues.filter { $0.kind == .tooFast }
        // 初回のあと、3分かつ600mを空けて繰り返す
        #expect(fast.count >= 2)
        for (a, b) in zip(fast, fast.dropFirst()) {
            #expect(b.elapsed - a.elapsed >= 180)
            #expect(b.distance - a.distance >= 600)
        }
    }

    @Test func noPaceCueWhileGPSWeak() {
        let p = PolicyFallback.policy(from: "4:30")
        var samples = variableRun(start: start, legs: [(300, 270), (400, 330)])
        // 遅い区間は精度が悪い
        for i in 300..<samples.count { samples[i].horizontalAccuracy = 60 }
        let cues = run(samples, policy: p)
        #expect(cues.contains { $0.kind == .gpsWeak })
        #expect(!cues.contains { $0.kind == .tooSlow })
    }

    @Test func gpsRecovered() {
        var samples = straightRun(start: start, seconds: 200, pace: 300)
        for i in 50..<90 { samples[i].horizontalAccuracy = 60 }
        let kinds = run(samples, policy: .default).map(\.kind)
        #expect(kinds.filter { $0 == .gpsWeak }.count == 1)
        #expect(kinds.filter { $0 == .gpsRecovered }.count == 1)
    }

    @Test func goalAndMilestones() {
        var p = RunPolicy(plannedDistance: 3000)
        p.milestones = [.init(unit: .distance, value: 1500, label: "折り返し")]
        let cues = run(straightRun(start: start, seconds: 1000, pace: 300), policy: p)
        #expect(cues.filter { $0.kind == .goalReached }.count == 1)
        #expect(cues.first { $0.kind == .milestone }?.label == "折り返し")
        // 3km地点は予定到達にまとめ、定期は出さない
        #expect(cues.filter { $0.kind == .periodic }.count == 2)
    }

    @Test func fading() {
        let samples = variableRun(start: start, legs: [(900, 300), (900, 340)])
        let cues = run(samples, policy: .default, baseline: 300)
        #expect(cues.contains { $0.kind == .fading })
    }

    @Test func policyUpdateResetsPeriodic() {
        var e = CueEngine(policy: .default)
        _ = e.update(RunSnapshot(elapsed: 600, distance: 2100, recentPace: 290, gpsWeak: false))
        e.setPolicy(RunPolicy(intervalUnit: .distance, intervalValue: 500), at: RunSnapshot(elapsed: 610, distance: 2150, recentPace: 290, gpsWeak: false))
        #expect(e.update(RunSnapshot(elapsed: 650, distance: 2400, recentPace: 290, gpsWeak: false)).isEmpty)
        #expect(e.update(RunSnapshot(elapsed: 700, distance: 2500, recentPace: 290, gpsWeak: false)).map(\.kind) == [.periodic])
    }
}

@Suite struct AnnouncerTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func periodicText() {
        var t = RunTracker(startedAt: start)
        for s in straightRun(start: start, seconds: 900, pace: 280) { t.add(s) }
        var a = Announcer()
        let p = PolicyFallback.policy(from: "4:30")
        let text = a.text(for: Cue(kind: .periodic, distance: 3000, elapsed: 840), policy: p, tracker: t)
        #expect(text == "3キロ。4分40秒。目標より10秒遅い。")
        let next = a.text(for: Cue(kind: .periodic, distance: 4000, elapsed: 1110), policy: p, tracker: t)
        #expect(next == "4キロ。4分30秒。目標どおり。")
    }

    @Test func timeText() {
        var t = RunTracker(startedAt: start)
        for s in straightRun(start: start, seconds: 1300, pace: 360) { t.add(s) }
        var a = Announcer()
        let p = RunPolicy(intervalUnit: .time, intervalValue: 1200)
        #expect(a.text(for: Cue(kind: .periodic, distance: 3330, elapsed: 1200), policy: p, tracker: t) == "20分。3.3キロ。6分0秒。".replacingOccurrences(of: "6分0秒", with: "6分ちょうど"))
    }

    @Test func finishText() {
        var t = RunTracker(startedAt: start)
        for s in straightRun(start: start, seconds: 601, pace: 300) { t.add(s) }
        var a = Announcer()
        let s = a.text(for: Cue(kind: .finish, distance: t.distance, elapsed: 600), policy: .default, tracker: t)
        #expect(s.hasPrefix("終了。2キロ。10分。平均5分"), "\(s)")
    }
}

@Suite struct ElevationTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func gainLossPerLapAndGrade() throws {
        var t = RunTracker(startedAt: start)
        // 1km目は5%登り、2km目は3%下り、気圧計の揺れ（±0.3m）を足す
        for (i, s) in straightRun(start: start, seconds: 640, pace: 300).enumerated() {
            let d = t.distance
            let alt = (d <= 1000 ? d * 0.05 : 50 - (d - 1000) * 0.03) + (i % 2 == 0 ? 0.3 : -0.3)
            t.addAltitude(alt)
            t.add(s)
        }
        try #require(t.splits.count == 2)
        #expect(abs((t.splits[0].gain ?? 0) - 50) <= 2, "\(t.splits)")
        #expect((t.splits[0].loss ?? 99) <= 1)
        #expect(abs((t.splits[1].loss ?? 0) - 30) <= 2)
        #expect(abs((t.recentGrade() ?? 0) + 0.03) < 0.005)
    }

    @Test func noAltimeter() {
        var t = RunTracker(startedAt: start)
        for s in straightRun(start: start, seconds: 400, pace: 300) { t.add(s) }
        #expect(t.elevationGain == nil && t.recentGrade() == nil && t.splits[0].gain == nil)
    }

    @Test func pauseDoesNotCountElevation() {
        var t = RunTracker(startedAt: start)
        t.addAltitude(0)
        for s in straightRun(start: start, seconds: 100, pace: 300) { t.add(s) }
        t.pause(at: start.addingTimeInterval(100))
        t.addAltitude(40)   // 止まっている間に階段を上がった
        t.resume(at: start.addingTimeInterval(200))
        for s in straightRun(start: start, seconds: 100, pace: 300, from: 200, lat0: 35.7) { t.add(s) }
        #expect(t.elevationGain == 0)
    }

    @Test func fallbackTerrain() {
        #expect(PolicyFallback.policy(from: "高尾山でトレラン2時間").terrain == .trail)
        #expect(PolicyFallback.policy(from: "峠走 15km").terrain == .trail)
        #expect(PolicyFallback.policy(from: "ロードでキロ5分").terrain == .road)
        #expect(PolicyFallback.policy(from: "キロ4:30で10km").terrain == nil)
        #expect(PolicyFallback.policy(from: "高尾山でトレラン2時間").summary.hasPrefix("トレイル・"))
    }
}

@Suite struct PolicyUpdateTests {
    @Test func updateDoesNotShortenIntervalWhenEasing() {
        let cur = RunPolicy(intervalUnit: .distance, intervalValue: 1000, targetPace: 270, fastBound: 260, slowBound: 280, openingLine: "開始")
        // ダウン（目標も遅すぎの境もない）では細かくしない
        let down = cur.acceptingUpdate(RunPolicy(intervalUnit: .distance, intervalValue: 200, fastBound: 330))
        #expect(down.intervalValue == 1000 && down.targetPace == nil && down.fastBound == 330 && down.openingLine == "開始")
        let longer = cur.acceptingUpdate(RunPolicy(intervalUnit: .distance, intervalValue: 2000))
        #expect(longer.intervalValue == 2000)
        let toLongTime = cur.acceptingUpdate(RunPolicy(intervalUnit: .time, intervalValue: 600))
        #expect(toLongTime.intervalUnit == .time && toLongTime.intervalValue == 600)
    }

    /// 押している最中は終盤の一押しのために細かくしてよい。ただし今の半分まで・最短500m（時間は2分）
    @Test func pushMayShortenWithinLimits() {
        let cur = RunPolicy(intervalUnit: .distance, intervalValue: 1000, targetPace: 270, fastBound: 260, slowBound: 280)
        let push200 = cur.acceptingUpdate(RunPolicy(intervalUnit: .distance, intervalValue: 200, targetPace: 270, fastBound: 260, slowBound: 280))
        #expect(push200.intervalValue == 500)
        let push700 = cur.acceptingUpdate(RunPolicy(intervalUnit: .distance, intervalValue: 700, targetPace: 270))
        #expect(push700.intervalValue == 700)
        // 時間の60秒に変えようとしても、今の単位（距離）のまま半分まで
        let toTime = cur.acceptingUpdate(RunPolicy(intervalUnit: .time, intervalValue: 60, targetPace: 270))
        #expect(toTime.intervalUnit == .distance && toTime.intervalValue == 500)
        // 2km ごとなら半分の1km まで
        let cur2 = RunPolicy(intervalUnit: .distance, intervalValue: 2000, targetPace: 300)
        #expect(cur2.acceptingUpdate(RunPolicy(intervalUnit: .distance, intervalValue: 200, targetPace: 300)).intervalValue == 1000)
        // 時間ごと：10分 → 最短5分
        let curT = RunPolicy(intervalUnit: .time, intervalValue: 600, slowBound: 360)
        #expect(curT.acceptingUpdate(RunPolicy(intervalUnit: .time, intervalValue: 60, slowBound: 360)).intervalValue == 300)
        // 500m ごとからはそれ以上細かくしない
        let cur5 = RunPolicy(intervalUnit: .distance, intervalValue: 500, targetPace: 270)
        #expect(cur5.acceptingUpdate(RunPolicy(intervalUnit: .distance, intervalValue: 200, targetPace: 270)).intervalValue == 500)
    }
}

@Suite struct CoachContextTests {
    @Test func goals() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let gs = [
            Goal(text: "1月3日のマラソンでサブ3.5", createdAt: now),
            Goal(text: "10月のハーフ", status: .done, createdAt: now, completedAt: now, result: "1:38:12"),
        ]
        let o = CoachContext.goalsObject(gs)
        let active = o["active"] as! [[String: Any]]
        let done = o["done"] as! [[String: Any]]
        #expect(active.count == 1 && active[0]["text"] as? String == "1月3日のマラソンでサブ3.5")
        #expect(done[0]["result"] as? String == "1:38:12")
        #expect(CoachContext.goals(gs).hasPrefix("{"))
    }

    @Test func history() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 20))!
        let runs = [
            RunDigest(date: cal.date(byAdding: .day, value: -1, to: now)!, distance: 10_000, seconds: 3000, plan: "ジョグ", firstHalfPace: 300, secondHalfPace: 300, note: "楽だった"),
            RunDigest(date: cal.date(byAdding: .day, value: -9, to: now)!, distance: 30_000, seconds: 10_200, plan: "", firstHalfPace: 330, secondHalfPace: 350, note: ""),
        ]
        let o = CoachContext.historyObject(runs, now: now, calendar: cal)
        let list = o["runs"] as! [[String: Any]]
        #expect(list[0]["date"] as? String == "2026-12-21")
        #expect(list[0]["weekday"] as? String == "月")
        #expect(list[0]["distance_km"] as? Double == 10.0)
        #expect(list[0]["avg_pace"] as? String == "5:00")
        #expect(list[0]["note"] as? String == "楽だった")
        #expect(list[1]["first_half_pace"] as? String == "5:30")
        let weekly = o["weekly"] as! [[String: Any]]
        #expect(weekly[0]["week_start"] as? String == "2026-12-21" && weekly[0]["km"] as? Double == 10.0)
        #expect(weekly[2]["week_start"] as? String == "2026-12-07" && weekly[2]["km"] as? Double == 30.0)
        #expect((o["longest_run_6w"] as? [String: Any])?["date"] as? String == "2026-12-13")
        #expect(o["days_since_last_run"] as? Int == 1)
        let empty = CoachContext.historyObject([], now: now, calendar: cal)
        #expect((empty["runs"] as! [Any]).isEmpty && empty["days_since_last_run"] is NSNull)
    }

    @Test func digestHalves() {
        var track: [TrackPoint] = []
        for i in 0...100 {
            let extra: Double = i > 50 ? Double(i - 50) * 3 : 0
            track.append(TrackPoint(lat: 0, lon: 0, t: Double(i) * 30 + extra, d: Double(i) * 100, seg: 0))
        }
        let d = RunDigest.make(date: Date(), track: track, distance: 10_000, seconds: track.last!.t, plan: "", note: "")
        #expect(abs((d.firstHalfPace ?? 0) - 300) < 1)
        #expect(abs((d.secondHalfPace ?? 0) - 330) < 1)
    }
}

@Suite struct TrackShapeTests {
    /// 北へ1km、東西に±5mの揺れ → 揺れは落ちて両端だけ残る
    @Test func dropsJitterOnStraight() {
        let pts = (0...200).map { i in
            TrackShape.Point(lat: 35.0 + Double(i) * 5 / 111_320, lon: 139.0 + (i % 2 == 0 ? 5.0 : -5.0) / 91_000)
        }
        let out = TrackShape.simplify(pts, tolerance: 25, smoothing: 0)
        #expect(out.count == 2)
        #expect(out.first == pts.first)
        #expect(out.last == pts.last)
    }

    /// L字の角は残る。なめらかにしても両端は動かない
    @Test func keepsCornerAndEnds() {
        var pts: [TrackShape.Point] = []
        for i in 0...100 { pts.append(.init(lat: 35.0 + Double(i) * 5 / 111_320, lon: 139.0)) }
        for i in 1...100 { pts.append(.init(lat: pts[100].lat, lon: 139.0 + Double(i) * 5 / 91_000)) }
        let raw = TrackShape.simplify(pts, tolerance: 25, smoothing: 0)
        #expect(raw.count == 3)
        let smooth = TrackShape.simplify(pts, tolerance: 25, smoothing: 2)
        #expect(smooth.first == pts.first)
        #expect(smooth.last == pts.last)
        #expect(smooth.count > raw.count)
    }
}

@Suite struct TrackKeyPointsTests {
    /// 北へ1km → 東へ1km（L字）。高い所は角の手前。開始・高い所・角が互いに離れて返る
    @Test func findsHighestTurnAndStart() {
        var t: [TrackPoint] = []
        var d = 0.0
        for i in 0...100 {
            let alt = 50 * sin(Double(i) / 100 * .pi)   // 北へ行く途中に山
            t.append(TrackPoint(lat: 35.0 + Double(i) * 10 / 111_320, lon: 139.0, t: d / 3, d: d, seg: 0, alt: alt))
            d += 10
        }
        for i in 1...100 {
            t.append(TrackPoint(lat: t[100].lat, lon: 139.0 + Double(i) * 10 / 91_200, t: d / 3, d: d, seg: 0, alt: 0))
            d += 10
        }
        let k = TrackKeyPoints.find(t, spacing: 300)
        #expect(k.first?.kind == .highest)
        #expect(k.contains { $0.kind == .farthest })
        #expect(k.contains { $0.kind == .turn && abs($0.lat - t[100].lat) < 0.0005 && abs($0.lon - 139.0) < 0.0005 })
        #expect(k.contains { $0.kind == .start })
    }

    /// 平らでまっすぐ1km：高い所も曲がり角もない。折り返し（終わり）、開始、途中の点で、互いに250m以上離れる
    @Test func flatStraightFarthestStartAlong() {
        let t = (0...100).map { i in TrackPoint(lat: 35.0 + Double(i) * 10 / 111_320, lon: 139.0, t: Double(i), d: Double(i) * 10, seg: 0, alt: 0) }
        let k = TrackKeyPoints.find(t)
        #expect(k.first?.kind == .farthest)
        #expect(k.contains { $0.kind == .start })
        #expect(k.contains { $0.kind == .along })
        #expect(!k.contains { $0.kind == .highest || $0.kind == .turn })
        for a in k { for b in k where a != b { #expect(Geo.distance(a.lat, a.lon, b.lat, b.lon) >= 250) } }
    }
}

@Suite struct CountdownVoiceTests {
    /// (声の長さ, そのあとの間) を並べた音。1000Hz
    private func tones(_ parts: [(Int, Int)]) -> [Float] {
        [Float](repeating: 0, count: 300) + parts.flatMap { [Float](repeating: 0.5, count: $0.0) + [Float](repeating: 0.001, count: $0.1) }
    }

    @Test func script() {
        #expect(CountdownVoice.script(from: 3) == "3、2、1、スタート。")
    }

    @Test func splitsAtPausesButNotInsideWords() {
        // 2つ目は語の中に0.1秒の途切れがある
        let s = tones([(300, 400), (100, 100), (100, 400), (500, 300)])
        #expect(CountdownVoice.split(s, sampleRate: 1000, count: 3) == [220..<700, 920..<1400, 1620..<2300])
    }

    @Test func refusesWrongCountLongNumbersAndSilence() {
        #expect(CountdownVoice.split(tones([(300, 400), (300, 400)]), sampleRate: 1000, count: 3) == nil)
        #expect(CountdownVoice.split(tones([(900, 400), (300, 400)]), sampleRate: 1000, count: 2) == nil)
        // 最後（スタート）は長くてよい
        #expect(CountdownVoice.split(tones([(300, 400), (900, 400)]), sampleRate: 1000, count: 2) != nil)
        #expect(CountdownVoice.split([Float](repeating: 0.0005, count: 3000), sampleRate: 1000, count: 1) == nil)
        #expect(CountdownVoice.split([], sampleRate: 1000, count: 1) == nil)
    }

    @Test func timelinePlacesDigitsOneSecondApart() {
        let r = CountdownVoice.timeline(lead: [[Float](repeating: 0.2, count: 700)], digits: [2: [0.5, 0.5], 1: [0.6], 0: [Float](repeating: 0.7, count: 300)],
                                        from: 2, sampleRate: 1000)
        #expect(r.countStart == 1.0)
        #expect(r.samples[699] == 0.2 && r.samples[700] == 0 && r.samples[1000] == 0.5 && r.samples[2000] == 0.6 && r.samples[3000] == 0.7)
        #expect(r.samples.count == 3300)
        // 声がなくても時間どおりの長さになる
        #expect(CountdownVoice.timeline(lead: [], digits: [:], from: 3, sampleRate: 1000).samples.count == 3100)
    }

    @Test func resamples() {
        #expect(CountdownVoice.resample([0, 1, 2, 3], from: 1, to: 2) == [0, 0.5, 1, 1.5, 2, 2.5, 3, 3])
        #expect(CountdownVoice.resample([1, 2], from: 5, to: 5) == [1, 2])
    }

    @Test func trimsSilence() {
        let s = [Float](repeating: 0, count: 1000) + [Float](repeating: 0.5, count: 500) + [Float](repeating: 0.001, count: 2000)
        #expect(CountdownVoice.voiced(s, sampleRate: 1000) == 990..<1560)
        #expect(CountdownVoice.voiced([0, 0, 0], sampleRate: 1000).isEmpty)
        #expect(CountdownVoice.voiced([], sampleRate: 1000).isEmpty)
    }
}
