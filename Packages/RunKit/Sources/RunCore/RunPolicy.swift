import Foundation

/// 今日の読み上げ方。走る前に LLM（使えなければ端末内の解析）が決める
public struct RunPolicy: Codable, Sendable, Equatable {
    public enum IntervalUnit: String, Codable, Sendable { case distance, time }

    public enum Source: String, Codable, Sendable { case llm, fallback }

    /// 路面。今日の文章と登り下りから、コーチ（使えなければ文章の言葉）が決める
    public enum Terrain: String, Codable, Sendable {
        case road, trail
        public var label: String { self == .road ? "ロード" : "トレイル" }
    }

    public struct Milestone: Codable, Sendable, Equatable, Hashable {
        public var unit: IntervalUnit
        /// m または 秒
        public var value: Double
        /// 読み上げる言葉（空なら距離・時間だけ）
        public var label: String
        public init(unit: IntervalUnit, value: Double, label: String = "") {
            self.unit = unit
            self.value = value
            self.label = label
        }
    }

    public var intervalUnit: IntervalUnit
    /// m または 秒
    public var intervalValue: Double
    /// 目標ペース（秒/km）
    public var targetPace: Double?
    /// これより速いと「速すぎ」（秒/km、小さいほど速い）
    public var fastBound: Double?
    /// これより遅いと「遅すぎ」
    public var slowBound: Double?
    public var plannedDistance: Double?
    public var plannedDuration: Double?
    public var milestones: [Milestone]
    /// 開始時に話す一言
    public var openingLine: String
    public var source: Source
    /// 路面。分からなければ nil
    public var terrain: Terrain?

    public init(intervalUnit: IntervalUnit = .distance, intervalValue: Double = 1000, targetPace: Double? = nil,
                fastBound: Double? = nil, slowBound: Double? = nil, plannedDistance: Double? = nil,
                plannedDuration: Double? = nil, milestones: [Milestone] = [], openingLine: String = "",
                source: Source = .fallback, terrain: Terrain? = nil) {
        self.terrain = terrain
        self.intervalUnit = intervalUnit
        self.intervalValue = intervalValue
        self.targetPace = targetPace
        self.fastBound = fastBound
        self.slowBound = slowBound
        self.plannedDistance = plannedDistance
        self.plannedDuration = plannedDuration
        self.milestones = milestones
        self.openingLine = openingLine
        self.source = source
    }

    /// 判断材料がないとき
    public static let `default` = RunPolicy()

    public static let distanceIntervals: ClosedRange<Double> = 200...5000
    public static let timeIntervals: ClosedRange<Double> = 60...1800
    public static let paceRange: ClosedRange<Double> = 150...720

    /// 走行中にコーチが返した更新を受け入れる。読み上げの間隔は次のように扱う：
    /// - 抑える方向の更新（目標ペースも遅すぎの境もない＝ダウンやジョグ）では、今より細かくしない
    /// - 押している最中（目標か遅すぎの境がある）なら、終盤の一押しのために細かくしてよいが、今の半分まで・最短500m（時間なら2分）
    /// - 単位は変えずに今の単位のまま（距離と時間を行き来すると数え方がずれる）。長くするのはそのまま受け入れる
    public func acceptingUpdate(_ new: RunPolicy) -> RunPolicy {
        var p = new.sanitized()
        // 新しい間隔を今の単位に直して比べる（1km ≒ 5分）
        let asCurrent = p.intervalUnit == intervalUnit ? p.intervalValue
            : (intervalUnit == .distance ? p.intervalValue / 0.3 : p.intervalValue * 0.3)
        if asCurrent < intervalValue {
            let pushing = p.targetPace != nil || p.slowBound != nil
            let floor = max(intervalValue / 2, intervalUnit == .distance ? 500 : 120)
            let step: Double = intervalUnit == .distance ? 100 : 10
            p.intervalUnit = intervalUnit
            p.intervalValue = pushing ? min(intervalValue, (max(asCurrent, floor) / step).rounded() * step) : intervalValue
        }
        if p.openingLine.isEmpty { p.openingLine = openingLine }
        if p.terrain == nil { p.terrain = terrain }
        return p
    }

    /// 範囲外の値を直す（LLM の出力を信用しすぎない）
    public func sanitized() -> RunPolicy {
        var p = self
        switch p.intervalUnit {
        case .distance: p.intervalValue = min(max(p.intervalValue, Self.distanceIntervals.lowerBound), Self.distanceIntervals.upperBound)
        case .time: p.intervalValue = min(max(p.intervalValue, Self.timeIntervals.lowerBound), Self.timeIntervals.upperBound)
        }
        func pace(_ v: Double?) -> Double? { v.flatMap { Self.paceRange.contains($0) ? $0 : nil } }
        p.targetPace = pace(p.targetPace)
        p.fastBound = pace(p.fastBound)
        p.slowBound = pace(p.slowBound)
        if let f = p.fastBound, let s = p.slowBound, f >= s { p.fastBound = nil; p.slowBound = nil }
        if let t = p.targetPace {
            if let f = p.fastBound, f > t { p.fastBound = nil }
            if let s = p.slowBound, s < t { p.slowBound = nil }
        }
        if let d = p.plannedDistance, !(100...100_000).contains(d) { p.plannedDistance = nil }
        if let d = p.plannedDuration, !(60...36_000).contains(d) { p.plannedDuration = nil }
        p.milestones = p.milestones.filter { $0.value > 0 && $0.value <= 100_000 }.prefix(20).map { $0 }
        return p
    }

    /// 画面に出す要約："1kmごと・4:20–4:40 /km・距離未定"
    public var summary: String {
        var parts: [String] = []
        if terrain == .trail { parts.append("トレイル") }
        switch intervalUnit {
        case .distance:
            parts.append(intervalValue >= 1000 && intervalValue.truncatingRemainder(dividingBy: 1000) == 0
                         ? "\(Int(intervalValue / 1000))kmごと"
                         : intervalValue >= 1000 ? String(format: "%.1fkmごと", intervalValue / 1000) : "\(Int(intervalValue))mごと")
        case .time:
            parts.append("\(Int((intervalValue / 60).rounded()))分ごと")
        }
        switch (fastBound, slowBound) {
        case let (f?, s?): parts.append("\(RunFormat.pace(f))–\(RunFormat.pace(s)) /km")
        case let (f?, nil): parts.append("速すぎ \(RunFormat.pace(f)) /km 未満")
        case let (nil, s?): parts.append("遅すぎ \(RunFormat.pace(s)) /km 超")
        case (nil, nil): if let t = targetPace { parts.append("\(RunFormat.pace(t)) /km") }
        }
        if let d = plannedDistance { parts.append(RunFormat.distanceKm(d)) }
        if let t = plannedDuration { parts.append(SpeechFormat.duration(t)) }
        if plannedDistance == nil && plannedDuration == nil && (targetPace != nil || fastBound != nil || slowBound != nil) {
            parts.append("距離未定")
        }
        return parts.joined(separator: "・")
    }
}

/// LLM が使えないときに、文章から目標ペース・距離・時間だけを取り出す
public enum PolicyFallback {
    public static func policy(from text: String) -> RunPolicy {
        let s = normalize(text)
        var p = RunPolicy.default
        p.targetPace = pace(in: s)
        p.plannedDistance = distance(in: s)
        p.plannedDuration = duration(in: s)
        p.terrain = terrain(in: s)
        if let t = p.targetPace {
            p.fastBound = t - 10
            p.slowBound = t + 10
        }
        if p.plannedDistance == nil, p.plannedDuration != nil, p.targetPace == nil {
            p.intervalUnit = .time
            p.intervalValue = 600
        }
        return p.sanitized()
    }

    /// "トレイル" "トレラン" "山" "峠" → trail、"ロード" → road
    static func terrain(in s: String) -> RunPolicy.Terrain? {
        if firstMatch(#"トレイル|トレラン|山道|登山|峠|林道|[^\p{Han}]?山[をでへに]"#, in: s) != nil { return .trail }
        if s.contains("ロード") { return .road }
        return nil
    }

    static func normalize(_ text: String) -> String {
        // 全角の英数字・記号だけを半角に（カタカナは変えない）
        String(String.UnicodeScalarView(text.unicodeScalars.map { u in
            (0xFF01...0xFF5E).contains(u.value) ? Unicode.Scalar(u.value - 0xFEE0)! : u
        }))
    }

    static func firstMatch(_ pattern: String, in s: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = s as NSString
        guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<m.numberOfRanges).map { i in
            let r = m.range(at: i)
            return r.location == NSNotFound ? "" : ns.substring(with: r)
        }
    }

    /// "4:30" "4分30秒" "キロ4分半" "キロ5分" → 秒/km
    static func pace(in s: String) -> Double? {
        if let m = firstMatch(#"(?<![0-9])([2-9]|1[0-2]):([0-5][0-9])(?![0-9:])"#, in: s),
           let a = Double(m[1]), let b = Double(m[2]) { return a * 60 + b }
        if let m = firstMatch(#"([2-9]|1[0-2])分([0-5]?[0-9])秒"#, in: s), let a = Double(m[1]), let b = Double(m[2]) { return a * 60 + b }
        if let m = firstMatch(#"(?:キロ|km|/km)\s*([2-9]|1[0-2])分?半"#, in: s), let a = Double(m[1]) { return a * 60 + 30 }
        if let m = firstMatch(#"(?:キロ|km)\s*([2-9]|1[0-2])分(?![0-9])"#, in: s), let a = Double(m[1]) { return a * 60 }
        return nil
    }

    /// "10キロ" "21.1km" "ハーフ" → m
    static func distance(in s: String) -> Double? {
        if let m = firstMatch(#"(?<![0-9.:])([0-9]+(?:\.[0-9]+)?)\s*(?:km|キロ|ｋｍ)"#, in: s), let v = Double(m[1]), v >= 0.5, v <= 100 {
            return v * 1000
        }
        if let m = firstMatch(#"(?<![0-9.])([0-9]{3,5})\s*(?:m|メートル)(?![a-z])"#, in: s), let v = Double(m[1]), v >= 200 { return v }
        if s.contains("ハーフ") { return Geo.halfMarathon }
        return nil
    }

    /// "2時間" "90分" "1時間半" → 秒（ペースの "4分30秒" や "キロ5分" は除く）
    static func duration(in s: String) -> Double? {
        if let m = firstMatch(#"([0-9]+(?:\.[0-9]+)?)\s*時間(半)?"#, in: s), let v = Double(m[1]) {
            return v * 3600 + (m[2].isEmpty ? 0 : 1800)
        }
        if let m = firstMatch(#"(?<![0-9キロkm:])([0-9]{2,3})\s*分(?![0-9半])"#, in: s), let v = Double(m[1]), v >= 10 {
            return v * 60
        }
        return nil
    }
}
