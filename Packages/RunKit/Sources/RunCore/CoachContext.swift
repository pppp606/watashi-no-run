import Foundation

/// 目標（自然言語）。いくつでも持てる
public struct Goal: Codable, Sendable, Equatable, Identifiable {
    public enum Status: String, Codable, Sendable { case active, done }
    public var id: UUID
    public var text: String
    public var status: Status
    public var createdAt: Date
    public var completedAt: Date?
    public var result: String

    public init(id: UUID = UUID(), text: String, status: Status = .active, createdAt: Date = Date(),
                completedAt: Date? = nil, result: String = "") {
        self.id = id
        self.text = text
        self.status = status
        self.createdAt = createdAt
        self.completedAt = completedAt
        self.result = result
    }
}

/// コーチに渡す1回分のランの要約（位置は含めない）
public struct RunDigest: Sendable, Equatable {
    public var date: Date
    public var distance: Double
    public var seconds: Double
    public var plan: String
    public var firstHalfPace: Double?
    public var secondHalfPace: Double?
    public var note: String
    /// 1kmごとのペース（秒/km）。最後の1km未満は含めない
    public var lapPaces: [Double]
    public var averageCadence: Double?
    public var policySummary: String
    public var elevationGain: Double?
    public var elevationLoss: Double?
    public var terrain: RunPolicy.Terrain?

    public init(date: Date, distance: Double, seconds: Double, plan: String, firstHalfPace: Double?, secondHalfPace: Double?, note: String,
                lapPaces: [Double] = [], averageCadence: Double? = nil, policySummary: String = "",
                elevationGain: Double? = nil, elevationLoss: Double? = nil, terrain: RunPolicy.Terrain? = nil) {
        self.elevationGain = elevationGain
        self.elevationLoss = elevationLoss
        self.terrain = terrain
        self.date = date
        self.distance = distance
        self.seconds = seconds
        self.plan = plan
        self.firstHalfPace = firstHalfPace
        self.secondHalfPace = secondHalfPace
        self.note = note
        self.lapPaces = lapPaces
        self.averageCadence = averageCadence
        self.policySummary = policySummary
    }

    public var averagePace: Double? { distance >= 100 ? seconds / distance * 1000 : nil }

    /// 信号などで止まっていた秒数と、調整ペース（止まっていなければ nil）
    public var stoppedSeconds: Double = 0
    public var adjustedPace: Double?

    /// 軌跡から前半・後半のペースを求めて作る
    public static func make(date: Date, track: [TrackPoint], distance: Double, seconds: Double, plan: String, note: String,
                            splits: [Split] = [], averageCadence: Double? = nil, policySummary: String = "",
                            terrain: RunPolicy.Terrain? = nil) -> RunDigest {
        var first: Double?, second: Double?
        if distance >= 1000, let half = track.first(where: { $0.d >= distance / 2 }), let last = track.last {
            first = half.t / max(half.d, 1) * 1000
            second = (last.t - half.t) / max(last.d - half.d, 1) * 1000
        }
        let stops = StopDetector.stops(in: track)
        var digest = RunDigest(date: date, distance: distance, seconds: seconds, plan: plan, firstHalfPace: first, secondHalfPace: second, note: note,
                         lapPaces: splits.filter { $0.distance >= 999 }.compactMap(\.pace), averageCadence: averageCadence, policySummary: policySummary,
                         elevationGain: splits.contains { $0.gain != nil } ? splits.compactMap(\.gain).reduce(0, +) : nil,
                         elevationLoss: splits.contains { $0.loss != nil } ? splits.compactMap(\.loss).reduce(0, +) : nil,
                         terrain: terrain)
        digest.stoppedSeconds = stops.totalSeconds
        digest.adjustedPace = stops.adjustedPace(seconds: seconds, distance: distance)
        return digest
    }
}

/// コーチの文脈を文章にする（プロンプトに入れる）
public enum CoachContext {
    public static func dayFormatter(_ calendar: Calendar) -> DateFormatter {
        let f = DateFormatter()
        f.calendar = calendar
        f.locale = Locale(identifier: "ja_JP")
        f.timeZone = calendar.timeZone
        f.dateFormat = "yyyy-MM-dd（EEE）"
        return f
    }

    public static func json(_ obj: Any) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes]),
              let t = String(data: d, encoding: .utf8) else { return "{}" }
        return t
    }

    public static func pace(_ p: Double?) -> Any { p.map { RunFormat.pace($0) } ?? NSNull() }
    public static func km(_ m: Double) -> Double { (m / 10).rounded() / 100 }
    public static func opt(_ v: Any?) -> Any { v ?? NSNull() }

    /// 目標の節（JSON）
    public static func goalsObject(_ goals: [Goal], calendar: Calendar = .current) -> [String: Any] {
        let f = dateOnly(calendar)
        let active = goals.filter { $0.status == .active }
        let done = goals.filter { $0.status == .done }
            .sorted { ($0.completedAt ?? $0.createdAt) > ($1.completedAt ?? $1.createdAt) }
            .prefix(5)
        return [
            "active": active.map { ["text": $0.text.trimmingCharacters(in: .whitespacesAndNewlines), "registered": f.string(from: $0.createdAt)] },
            "done": done.map { g -> [String: Any] in
                ["text": g.text.trimmingCharacters(in: .whitespacesAndNewlines), "completed": opt(g.completedAt.map { f.string(from: $0) }),
                 "result": g.result]
            },
        ]
    }

    public static func goals(_ goals: [Goal], calendar: Calendar = .current) -> String { json(goalsObject(goals, calendar: calendar)) }

    static func dateOnly(_ calendar: Calendar) -> DateFormatter {
        let f = dayFormatter(calendar)
        f.dateFormat = "yyyy-MM-dd"
        return f
    }

    static func weekday(_ d: Date, _ calendar: Calendar) -> String {
        let f = dayFormatter(calendar)
        f.dateFormat = "EEE"
        return f.string(from: d)
    }

    /// 記録の節（JSON）：直近のラン、週ごとの距離、最後の長い走り、前回からの日数
    public static func historyObject(_ runs: [RunDigest], now: Date, calendar: Calendar = .current, limit: Int = 20) -> [String: Any] {
        let f = dateOnly(calendar)
        let tf = dayFormatter(calendar)
        tf.dateFormat = "HH:mm"
        let sorted = runs.sorted { $0.date > $1.date }
        let list: [[String: Any]] = sorted.prefix(limit).map { r in
            [
                "date": f.string(from: r.date),
                "weekday": weekday(r.date, calendar),
                "start": tf.string(from: r.date),
                "distance_km": km(r.distance),
                "moving_time": RunFormat.duration(r.seconds),
                "avg_pace": pace(r.averagePace),
                "adjusted_pace": pace(r.adjustedPace),
                "stopped_sec": Int(r.stoppedSeconds.rounded()),
                "first_half_pace": pace(r.firstHalfPace),
                "second_half_pace": pace(r.secondHalfPace),
                "lap_paces": r.lapPaces.map { RunFormat.pace($0) },
                "avg_cadence_spm": opt(r.averageCadence.map { Int($0.rounded()) }),
                "elev_gain_m": opt(r.elevationGain.map { Int($0.rounded()) }),
                "elev_loss_m": opt(r.elevationLoss.map { Int($0.rounded()) }),
                "terrain": opt(r.terrain?.rawValue),
                "plan": r.plan,
                "policy": r.policySummary,
                "note": String(r.note.prefix(300)),
            ]
        }
        // 週ごと（月曜始まり、直近8週）
        var cal = calendar
        cal.firstWeekday = 2
        var weeks: [[String: Any]] = []
        for w in 0..<8 {
            guard let start = cal.date(byAdding: .weekOfYear, value: -w, to: cal.dateInterval(of: .weekOfYear, for: now)?.start ?? now),
                  let end = cal.date(byAdding: .day, value: 7, to: start) else { continue }
            let inWeek = sorted.filter { $0.date >= start && $0.date < end }
            weeks.append(["week_start": f.string(from: start), "km": km(inWeek.map(\.distance).reduce(0, +)), "runs": inWeek.count])
        }
        var longest: Any = NSNull()
        if let l = sorted.filter({ now.timeIntervalSince($0.date) <= 42 * 86400 }).max(by: { $0.distance < $1.distance }) {
            longest = ["date": f.string(from: l.date), "distance_km": km(l.distance)]
        }
        var days: Any = NSNull()
        if let last = sorted.first {
            days = calendar.dateComponents([.day], from: calendar.startOfDay(for: last.date), to: calendar.startOfDay(for: now)).day ?? 0
        }
        return ["runs": list, "weekly": weeks, "longest_run_6w": longest, "days_since_last_run": days, "total_runs": runs.count]
    }

    public static func history(_ runs: [RunDigest], now: Date, calendar: Calendar = .current, limit: Int = 20) -> String {
        json(historyObject(runs, now: now, calendar: calendar, limit: limit))
    }

    /// ラップ1件（JSON）
    public static func lapObject(_ s: Split) -> [String: Any] {
        ["km": s.index, "distance_m": Int(s.distance.rounded()), "pace": pace(s.pace),
         "up_m": opt(s.gain.map { Int($0) }), "down_m": opt(s.loss.map { Int($0) })]
    }

    /// ラップに、そのラップの間の平均ピッチ（歩/分）を足したもの。ピッチの記録がなければ null
    public static func lapObjects(_ splits: [Split], cadence: [CadenceSample], stops: [RunStop] = []) -> [[String: Any]] {
        var start = 0.0, from = 0.0
        return splits.map { s in
            var o = lapObject(s)
            let end = start + s.seconds
            let w = cadence.filter { $0.t >= start && $0.t < end }.map(\.spm)
            o["cadence_spm"] = w.isEmpty ? NSNull() : Int((w.reduce(0, +) / Double(w.count)).rounded()) as Any
            let stopped = stops.seconds(from: from, to: from + s.distance)
            if stopped >= 1, s.distance > 0 {
                o["stopped_sec"] = Int(stopped.rounded())
                o["running_pace"] = pace((s.seconds - stopped) / s.distance * 1000)
            }
            start = end
            from += s.distance
            return o
        }
    }

    /// 止まった回数・合計・最後の停止。止まっていなければ null
    public static func stopsObject(_ stops: [RunStop], distance: Double) -> Any {
        guard let last = stops.last else { return NSNull() }
        return ["count": stops.count, "total_sec": Int(stops.totalSeconds.rounded()),
                "last_sec": Int(last.seconds.rounded()), "last_m_ago": Int(max(0, distance - last.to).rounded())] as [String: Any]
    }

    /// 走行中の状態の節（JSON）
    /// - weather: 走り始めの天気（「気温3℃・体感0℃・風4m/s・晴れ」など）。取れなければ nil
    public static func liveObject(tracker: RunTracker, now: Date, cue: Cue?, policy: RunPolicy, plan: String, spoken: [String], weather: String? = nil, area: String? = nil) -> [String: Any] {
        var trigger: Any = NSNull()
        if let cue { trigger = ["kind": cue.kind.label, "detail": cue.label] }
        return [
            "plan": plan,
            "policy": policy.summary,
            "target_pace": pace(policy.targetPace),
            "elapsed": RunFormat.duration(tracker.elapsed(at: now)),
            "distance_km": km(tracker.distance),
            "avg_pace": pace(tracker.averagePace),
            "adjusted_pace": pace(tracker.adjustedPace),
            "recent_300m_pace": pace(tracker.recentPace()),
            "stops": stopsObject(tracker.stops, distance: tracker.distance),
            "cadence_spm": opt(tracker.recentCadence.map { Int($0.rounded()) }),
            "laps": lapObjects(tracker.splits, cadence: tracker.cadence, stops: tracker.stops),
            "weather": opt(weather),
            "area": opt(area),
            "terrain": opt(policy.terrain?.rawValue),
            "elev_gain_m": opt(tracker.elevationGain.map { Int($0.rounded()) }),
            "elev_loss_m": opt(tracker.elevationLoss.map { Int($0.rounded()) }),
            "grade_recent_pct": opt(tracker.recentGrade().map { Int(($0 * 100).rounded()) }),
            "gps": tracker.isGPSWeak(at: now) ? "weak" : "ok",
            "trigger": trigger,
            "coach_said": Array(spoken.suffix(12)),
        ]
    }

    public static func live(tracker: RunTracker, now: Date, cue: Cue?, policy: RunPolicy, plan: String, spoken: [String], weather: String? = nil, area: String? = nil) -> String {
        json(liveObject(tracker: tracker, now: now, cue: cue, policy: policy, plan: plan, spoken: spoken, weather: weather, area: area))
    }

    /// 日付だけ（キャッシュする前提の部分に入れるので時刻を含めない）
    public static func date(_ now: Date, calendar: Calendar = .current) -> String {
        dayFormatter(calendar).string(from: now)
    }

    public static func today(_ now: Date, calendar: Calendar = .current) -> String {
        let f = dayFormatter(calendar)
        f.dateFormat = "yyyy-MM-dd（EEE）HH:mm"
        return f.string(from: now)
    }
}
