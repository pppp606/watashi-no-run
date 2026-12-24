import Foundation

/// 読み上げのきっかけ
public enum CueKind: String, Codable, Sendable, CaseIterable {
    case start, periodic, tooFast, tooSlow, fading, milestone, goalReached, gpsWeak, gpsRecovered, finish

    public var label: String {
        switch self {
        case .start: "開始"
        case .periodic: "定期"
        case .tooFast: "速すぎ"
        case .tooSlow: "遅すぎ"
        case .fading: "落ち込み"
        case .milestone: "区切り"
        case .goalReached: "予定到達"
        case .gpsWeak: "測位不安定"
        case .gpsRecovered: "測位回復"
        case .finish: "終了"
        }
    }
}

public struct Cue: Sendable, Equatable {
    public var kind: CueKind
    public var distance: Double
    public var elapsed: Double
    /// 区切りの言葉など
    public var label: String = ""

    public init(kind: CueKind, distance: Double, elapsed: Double, label: String = "") {
        self.kind = kind
        self.distance = distance
        self.elapsed = elapsed
        self.label = label
    }
}

/// きっかけを判定するための今の状態
public struct RunSnapshot: Sendable, Equatable {
    public var elapsed: Double
    public var distance: Double
    /// 直近のペース（秒/km）
    public var recentPace: Double?
    public var gpsWeak: Bool
    /// 今の勾配（登りが正）。高度がなければ nil
    public var grade: Double?

    public init(elapsed: Double, distance: Double, recentPace: Double?, gpsWeak: Bool, grade: Double? = nil) {
        self.elapsed = elapsed
        self.distance = distance
        self.recentPace = recentPace
        self.gpsWeak = gpsWeak
        self.grade = grade
    }
}

/// ポリシーに沿って、いつ読み上げるかを端末内で判定する（通信しない）
public struct CueEngine: Sendable {
    public struct Options: Sendable {
        /// 走り始めてこの距離まではペースの判定をしない（m）
        public var warmup: Double = 400
        /// 範囲外が続いたと見なす距離（m）と時間（秒）
        public var sustainDistance: Double = 300
        public var sustainSeconds: Double = 60
        /// 範囲に戻ったと見なす余裕（秒/km）
        public var hysteresis: Double = 3
        /// 同じ種類を繰り返さない間隔
        public var cooldownSeconds: Double = 180
        public var cooldownDistance: Double = 600
        /// 落ち込み：序盤（1–3km）の平均よりこの割合以上遅い状態が続いた
        public var fadingRatio: Double = 0.07
        public var fadingSustain: Double = 500
        /// 落ち込みを判定し始める距離（m）
        public var fadingFrom: Double = 3000
        /// 測位不安定・回復を言うまでの秒数
        public var gpsWeakSeconds: Double = 0
        public var gpsRecoverSeconds: Double = 10
        /// これより急な登りでは「遅すぎ」「落ち込み」を、急な下りでは「速すぎ」を言わない
        public var hillGrade: Double = 0.04
        public init() {}
    }

    public private(set) var policy: RunPolicy
    public let options: Options

    private var nextPeriodic: Double
    private var firedMilestones: Set<Int> = []
    private var goalFired = false
    private var outOfBand: (kind: CueKind, distance: Double, elapsed: Double)?
    private var lastFired: [CueKind: (distance: Double, elapsed: Double)] = [:]
    private var fadingSince: Double?
    private var gpsWeakAnnounced = false
    private var gpsGoodSince: Double?
    /// 序盤の平均ペース（落ち込みの基準）。呼び出し側が渡す
    public var baselinePace: Double?

    public init(policy: RunPolicy, options: Options = Options()) {
        self.policy = policy
        self.options = options
        self.nextPeriodic = policy.intervalValue
    }

    /// 走行中にポリシーを変える（LLM の更新など）。定期の次の地点は今から数え直す
    public mutating func setPolicy(_ p: RunPolicy, at s: RunSnapshot) {
        let changedInterval = p.intervalUnit != policy.intervalUnit || p.intervalValue != policy.intervalValue
        policy = p
        if changedInterval {
            let now = p.intervalUnit == .distance ? s.distance : s.elapsed
            nextPeriodic = (floor(now / p.intervalValue) + 1) * p.intervalValue
        }
        outOfBand = nil
    }

    private func cooled(_ k: CueKind, _ s: RunSnapshot) -> Bool {
        guard let l = lastFired[k] else { return true }
        return s.elapsed - l.elapsed >= options.cooldownSeconds && s.distance - l.distance >= options.cooldownDistance
    }

    private mutating func fire(_ k: CueKind, _ s: RunSnapshot, label: String = "") -> Cue {
        lastFired[k] = (s.distance, s.elapsed)
        return Cue(kind: k, distance: s.distance, elapsed: s.elapsed, label: label)
    }

    /// 状態を渡し、読み上げるきっかけを返す（同時に複数あれば優先度の高い順）
    public mutating func update(_ s: RunSnapshot) -> [Cue] {
        var out: [Cue] = []

        // 測位
        if s.gpsWeak {
            gpsGoodSince = nil
            if !gpsWeakAnnounced {
                gpsWeakAnnounced = true
                out.append(fire(.gpsWeak, s))
            }
        } else if gpsWeakAnnounced {
            if gpsGoodSince == nil { gpsGoodSince = s.elapsed }
            if let g = gpsGoodSince, s.elapsed - g >= options.gpsRecoverSeconds {
                gpsWeakAnnounced = false
                gpsGoodSince = nil
                out.append(fire(.gpsRecovered, s))
            }
        }

        // 予定の距離・時間
        if !goalFired {
            if let d = policy.plannedDistance, s.distance >= d { goalFired = true; out.append(fire(.goalReached, s)) }
            else if let t = policy.plannedDuration, s.elapsed >= t { goalFired = true; out.append(fire(.goalReached, s)) }
        }

        // 区切り
        for (i, m) in policy.milestones.enumerated() where !firedMilestones.contains(i) {
            let v = m.unit == .distance ? s.distance : s.elapsed
            if v >= m.value {
                firedMilestones.insert(i)
                out.append(fire(.milestone, s, label: m.label))
            }
        }

        // 定期（同時に区切り・予定到達があればそちらにまとめる）
        let now = policy.intervalUnit == .distance ? s.distance : s.elapsed
        if now >= nextPeriodic {
            while nextPeriodic <= now { nextPeriodic += policy.intervalValue }
            if out.allSatisfy({ $0.kind == .gpsWeak || $0.kind == .gpsRecovered }) {
                out.append(fire(.periodic, s))
            }
        }

        // ペースの範囲（測位が悪い間・序盤は判定しない）
        if !s.gpsWeak, !gpsWeakAnnounced, s.distance >= options.warmup, let pace = s.recentPace {
            let climbing = (s.grade ?? 0) >= options.hillGrade
            let descending = (s.grade ?? 0) <= -options.hillGrade
            // 坂でペースが変わるのは当然なので、その向きの警告は数えない
            let fast = !descending && (policy.fastBound.map { pace < $0 } ?? false)
            let slow = !climbing && (policy.slowBound.map { pace > $0 } ?? false)
            let inside = (policy.fastBound.map { pace >= $0 + options.hysteresis } ?? true)
                && (policy.slowBound.map { pace <= $0 - options.hysteresis } ?? true)
            if fast || slow {
                let k: CueKind = fast ? .tooFast : .tooSlow
                if outOfBand?.kind != k { outOfBand = (k, s.distance, s.elapsed) }
                if let o = outOfBand,
                   s.distance - o.distance >= options.sustainDistance,
                   s.elapsed - o.elapsed >= options.sustainSeconds,
                   cooled(k, s) {
                    out.append(fire(k, s))
                    outOfBand = (k, s.distance, s.elapsed)
                }
            } else if inside || climbing || descending {
                outOfBand = nil
            }

            // 落ち込み（遅すぎを言ったばかりなら言わない）
            // トレイルは地形でペースが大きく変わるので、序盤との比較はしない
            if policy.terrain != .trail, !climbing,
               let base = baselinePace, s.distance >= options.fadingFrom, pace > base * (1 + options.fadingRatio) {
                if fadingSince == nil { fadingSince = s.distance }
                if let f = fadingSince, s.distance - f >= options.fadingSustain,
                   cooled(.fading, s), cooled(.tooSlow, s), !out.contains(where: { $0.kind == .tooSlow }) {
                    out.append(fire(.fading, s))
                    fadingSince = s.distance
                }
            } else {
                fadingSince = nil
            }
        }
        return out
    }
}
