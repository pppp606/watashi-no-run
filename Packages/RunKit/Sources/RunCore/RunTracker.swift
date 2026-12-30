import Foundation

/// 走行中の距離・時間・ペース・ラップを積み上げる。測位の揺れと飛びを距離に入れない
public struct RunTracker: Sendable {
    public struct Options: Sendable {
        /// これより精度が悪い点は距離に使わない（m）
        public var maxAccuracy: Double = 30
        /// これより精度が悪い状態、または測位なしがこの秒数続いたら「不安定」
        public var weakAfter: TimeInterval = 20
        /// 速さの上限（m/s）。超える移動は飛びとして捨てる
        public var maxSpeed: Double = 9
        /// 止まっているときの揺れとして無視する移動（m）
        public var minStep: Double = 3
        /// 直近ペースを求める距離の窓（m）と最短時間（秒）
        public var paceWindow: Double = 300
        public var paceMinSeconds: Double = 40
        /// 登り下りに数える高度の変化（m）。気圧計の細かい揺れを数えない
        public var elevationStep: Double = 1
        /// 今の勾配を求める距離の窓（m）
        public var gradeWindow: Double = 150
        public init() {}
    }

    public let startedAt: Date
    public let options: Options

    public private(set) var distance: Double = 0
    public private(set) var track: [TrackPoint] = []
    public private(set) var splits: [Split] = []
    public private(set) var cadence: [CadenceSample] = []
    public private(set) var isPaused = false
    /// 登りと下りの合計（m）。高度がなければ nil
    public private(set) var elevationGain: Double?
    public private(set) var elevationLoss: Double?

    private var stopDetector = StopDetector()
    /// 信号などで止まったところ
    public var stops: [RunStop] { stopDetector.stops }

    private var pausedTotal: TimeInterval = 0
    private var pausedAt: Date?
    private var segment = 0
    private var needsAnchor = true
    private var anchor: LocationSample?
    private var lastGoodFix: Date?
    private var splitStart: (t: Double, d: Double) = (0, 0)
    /// 気圧計の最新の相対高度
    private var altitude: Double?
    /// 登り下りを数える基準の高度（一時停止のあとは数え直す）
    private var elevationRef: Double?
    private var splitGain: Double = 0
    private var splitLoss: Double = 0

    public init(startedAt: Date, options: Options = Options()) {
        self.startedAt = startedAt
        self.options = options
        self.lastGoodFix = startedAt
    }

    /// 一時停止を除いた経過時間
    public func elapsed(at now: Date) -> Double {
        var paused = pausedTotal
        if let p = pausedAt { paused += now.timeIntervalSince(p) }
        return max(0, now.timeIntervalSince(startedAt) - paused)
    }

    public mutating func pause(at now: Date) {
        guard !isPaused else { return }
        isPaused = true
        pausedAt = now
    }

    public mutating func resume(at now: Date) {
        guard isPaused, let p = pausedAt else { return }
        pausedTotal += now.timeIntervalSince(p)
        pausedAt = nil
        isPaused = false
        segment += 1
        needsAnchor = true
        elevationRef = nil
        lastGoodFix = now
    }

    /// 測位が不安定か（精度の悪い点しか来ない、または来ない状態が続いている）
    public func isGPSWeak(at now: Date) -> Bool {
        guard !isPaused else { return false }
        guard let g = lastGoodFix else { return true }
        return now.timeIntervalSince(g) >= options.weakAfter
    }

    /// 測位を取り込む。距離に採用したら true
    @discardableResult
    public mutating func add(_ s: LocationSample) -> Bool {
        guard !isPaused, s.timestamp >= startedAt else { return false }
        guard s.horizontalAccuracy >= 0, s.horizontalAccuracy <= options.maxAccuracy else { return false }
        lastGoodFix = s.timestamp
        let t = elapsed(at: s.timestamp)
        guard !needsAnchor, let a = anchor else {
            anchor = s
            needsAnchor = false
            track.append(TrackPoint(lat: s.latitude, lon: s.longitude, t: t, d: distance, seg: segment, alt: altitude))
            accumulateElevation()
            return true
        }
        let step = Geo.distance(a.latitude, a.longitude, s.latitude, s.longitude)
        let dt = s.timestamp.timeIntervalSince(a.timestamp)
        guard dt > 0 else { return false }
        if step / dt > options.maxSpeed {
            // 飛び。長く離れたままなら（トンネル出口など）そこを新しい起点にする
            if dt > 30 { anchor = s }
            return false
        }
        // 止まっている間の揺れ
        let stationary = s.speed >= 0 && s.speed < 0.5
        if step < options.minStep || (stationary && step < 8) { return false }
        let before = distance
        distance += step
        anchor = s
        track.append(TrackPoint(lat: s.latitude, lon: s.longitude, t: t, d: distance, seg: segment, alt: altitude))
        if track.count >= 2 { stopDetector.add(from: track[track.count - 2], to: track[track.count - 1]) }
        accumulateElevation()
        closeSplits(previous: (track.count >= 2 ? track[track.count - 2].t : t, before), current: (t, distance))
        return true
    }

    /// 気圧計の相対高度（m）を取り込む。次に距離に採用した点に付ける
    public mutating func addAltitude(_ relative: Double) {
        guard relative.isFinite else { return }
        altitude = relative
    }

    private mutating func accumulateElevation() {
        guard let a = altitude else { return }
        if elevationGain == nil { elevationGain = 0; elevationLoss = 0 }
        guard let ref = elevationRef else { elevationRef = a; return }
        let diff = a - ref
        guard abs(diff) >= options.elevationStep else { return }
        if diff > 0 { elevationGain! += diff; splitGain += diff } else { elevationLoss! -= diff; splitLoss -= diff }
        elevationRef = a
    }

    /// 今の勾配（登りが正、0.05 = 5%）。高度がない・窓に足りないときは nil
    public func recentGrade() -> Double? {
        guard let last = track.last, let la = last.alt else { return nil }
        var i = track.count - 1
        while i > 0, track[i - 1].seg == last.seg, last.d - track[i].d < options.gradeWindow { i -= 1 }
        let first = track[i]
        guard let fa = first.alt, last.d - first.d >= options.gradeWindow * 0.7 else { return nil }
        return (la - fa) / (last.d - first.d)
    }

    public mutating func addCadence(_ spm: Double, at now: Date) {
        guard !isPaused, spm.isFinite, spm > 0 else { return }
        cadence.append(CadenceSample(t: elapsed(at: now), spm: spm))
    }

    private mutating func closeSplits(previous: (t: Double, d: Double), current: (t: Double, d: Double)) {
        var next = Double(splits.count + 1) * 1000
        while current.d >= next {
            // 境界の時刻を線形補間
            let f = (next - previous.d) / max(current.d - previous.d, 0.001)
            let tb = previous.t + (current.t - previous.t) * min(max(f, 0), 1)
            let hasElev = elevationGain != nil
            splits.append(Split(index: splits.count + 1, distance: 1000, seconds: tb - splitStart.t,
                                gain: hasElev ? splitGain.rounded() : nil, loss: hasElev ? splitLoss.rounded() : nil))
            splitGain = 0
            splitLoss = 0
            splitStart = (tb, next)
            next += 1000
        }
    }

    /// 最後の端数を含むラップ（終了時の表示用）
    public func splitsIncludingPartial(at now: Date) -> [Split] {
        let rest = distance - splitStart.d
        guard rest >= 50 else { return splits }
        let t = track.last?.t ?? elapsed(at: now)
        let hasElev = elevationGain != nil
        return splits + [Split(index: splits.count + 1, distance: rest, seconds: t - splitStart.t,
                               gain: hasElev ? splitGain.rounded() : nil, loss: hasElev ? splitLoss.rounded() : nil)]
    }

    /// 直近のペース（秒/km、止まっていた時間を除く）。窓に足りないときは nil
    public func recentPace() -> Double? {
        guard let last = track.last, last.d >= options.paceWindow else { return nil }
        // 同じ区間の中で、窓の距離だけ前の点を探す
        var i = track.count - 1
        while i > 0, track[i - 1].seg == last.seg, last.d - track[i].d < options.paceWindow { i -= 1 }
        let first = track[i]
        let dd = last.d - first.d, dt = last.t - first.t - stops.seconds(from: first.d, to: last.d)
        guard dd >= options.paceWindow * 0.8, dt >= options.paceMinSeconds else { return nil }
        return dt / dd * 1000
    }

    /// 2つの距離の間の平均ペース（秒/km）
    public func pace(from d0: Double, to d1: Double) -> Double? {
        guard d1 - d0 >= 50, let t0 = time(atDistance: d0), let t1 = time(atDistance: d1) else { return nil }
        return (t1 - t0) / (d1 - d0) * 1000
    }

    /// 2つの距離の間の、止まっていた時間を除いた平均ペース（秒/km）
    public func runningPace(from d0: Double, to d1: Double) -> Double? {
        pace(from: d0, to: d1).map { $0 - stops.seconds(from: d0, to: d1) / (d1 - d0) * 1000 }
    }

    /// 調整ペース（秒/km）。止まっていなければ nil
    public var adjustedPace: Double? { track.last.flatMap { stops.adjustedPace(seconds: $0.t, distance: distance) } }

    /// ある距離を通過した移動時間（補間）
    public func time(atDistance d: Double) -> Double? {
        guard let first = track.first, let last = track.last, d >= first.d, d <= last.d else { return nil }
        var lo = 0, hi = track.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if track[mid].d < d { lo = mid } else { hi = mid }
        }
        let a = track[lo], b = track[hi]
        guard b.d > a.d else { return a.t }
        return a.t + (b.t - a.t) * (d - a.d) / (b.d - a.d)
    }

    /// 平均ペース（秒/km）
    public var averagePace: Double? {
        guard let last = track.last, distance >= 100 else { return nil }
        return last.t / distance * 1000
    }

    /// 直近のピッチ（歩/分、直近60秒の平均）
    public var recentCadence: Double? {
        guard let last = cadence.last else { return nil }
        let w = cadence.filter { $0.t >= last.t - 60 }
        return w.map(\.spm).reduce(0, +) / Double(w.count)
    }
}
