import Foundation

/// きっかけごとに、端末内で作る数値の読み上げ文
public struct Announcer: Sendable {
    /// 直前に定期の読み上げをした地点（間隔のペースの起点）
    public private(set) var lastPeriodic: (distance: Double, elapsed: Double) = (0, 0)

    /// これより短い停止は読み上げない（秒）
    static let stopWorthSaying = 10.0

    public init() {}

    /// 文を作る。tracker は今の状態
    public mutating func text(for cue: Cue, policy: RunPolicy, tracker: RunTracker) -> String {
        let target = policy.targetPace ?? center(policy)
        switch cue.kind {
        case .start:
            return "開始。"
        case .periodic, .milestone, .goalReached:
            var parts: [String] = []
            switch cue.kind {
            case .goalReached:
                if let d = policy.plannedDistance, cue.distance >= d { parts.append("予定の\(SpeechFormat.distance(d))に到達") }
                else if let t = policy.plannedDuration { parts.append("予定の\(SpeechFormat.duration(t))に到達") }
            case .milestone where !cue.label.isEmpty:
                parts.append(cue.label)
            default: break
            }
            if policy.intervalUnit == .time {
                parts.append(SpeechFormat.duration(cue.elapsed))
                parts.append(SpeechFormat.distance(cue.distance))
            } else {
                parts.append(SpeechFormat.distance(cue.distance))
            }
            // 直前の定期の地点からのペース。短すぎるときは直近のペース
            let span = cue.distance - lastPeriodic.distance
            let pace = span >= 150 ? (cue.elapsed - lastPeriodic.elapsed) / span * 1000 : tracker.recentPace()
            // 止まった時間があれば、その秒数と、除いたペースを足す。目標との差は走りのペースで比べる
            let stopped = span >= 150 ? tracker.stops.seconds(from: lastPeriodic.distance, to: cue.distance) : 0
            if let pace, stopped >= Self.stopWorthSaying {
                let running = pace - stopped / span * 1000
                parts.append(SpeechFormat.duration(pace.rounded(), withSeconds: true))
                parts.append("停止\(SpeechFormat.duration(stopped.rounded(), withSeconds: true))")
                if RunPolicy.paceRange.contains(running) {
                    parts.append("走りは\(SpeechFormat.pace(running))")
                    if let target { parts.append(SpeechFormat.diff(pace: running, target: target)) }
                }
            } else if let pace, RunPolicy.paceRange.contains(pace) {
                parts.append(SpeechFormat.pace(pace))
                if let target { parts.append(SpeechFormat.diff(pace: pace, target: target)) }
            }
            if cue.kind == .periodic { lastPeriodic = (cue.distance, cue.elapsed) }
            return parts.joined(separator: "。") + "。"
        case .tooFast, .tooSlow:
            guard let p = tracker.recentPace() else { return cue.kind == .tooFast ? "ペースが速すぎます。" : "ペースが落ちています。" }
            let head = cue.kind == .tooFast ? "速すぎます" : "遅れています"
            let diff = target.map { "。" + SpeechFormat.diff(pace: p, target: $0) } ?? ""
            return "\(head)。直近\(SpeechFormat.pace(p))\(diff)。"
        case .fading:
            let p = tracker.recentPace().map { "。直近\(SpeechFormat.pace($0))" } ?? ""
            return "ペースが落ちてきました\(p)。"
        case .gpsWeak:
            return "測位不安定。"
        case .gpsRecovered:
            return "測位回復。"
        case .finish:
            var s = "終了。\(SpeechFormat.distance(tracker.distance))。\(SpeechFormat.duration(cue.elapsed, withSeconds: true))"
            if let a = tracker.averagePace { s += "。平均\(SpeechFormat.pace(a))" }
            if tracker.stops.totalSeconds >= Self.stopWorthSaying, let a = tracker.adjustedPace { s += "。停止を調整して\(SpeechFormat.pace(a))" }
            return s + "。"
        }
    }

    private func center(_ p: RunPolicy) -> Double? {
        if let f = p.fastBound, let s = p.slowBound { return (f + s) / 2 }
        return nil
    }
}
