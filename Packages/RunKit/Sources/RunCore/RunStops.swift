import Foundation

/// 信号などで止まったところ
public struct RunStop: Sendable, Equatable {
    /// 止まり始めた時刻（開始からの移動時間、秒）
    public var t: Double
    /// 止まっている間に測位が動いた範囲（累積距離、m）
    public var from: Double
    public var to: Double
    /// 止まっていた秒数
    public var seconds: Double
}

/// 軌跡から止まったところを見つける。ゆっくり歩いているのは止まったと数えない
public struct StopDetector: Sendable {
    /// これより遅い間を止まっていると見なす（m/s。歩きは1m/s以上）
    static let slow = 0.7
    /// 合わせてこの秒数より短いものは数えない
    static let minSeconds = 8.0
    /// 測位の揺れで途切れても、この秒数までは同じ停止と見なす
    static let bridge = 5.0
    /// 止まる前後の点の間の移動は、この速さで走ったものとして停止から除く（m/s）
    static let runSpeed = 2.6
    /// 止まった時間のうち、回復して得をした分としてペースに残す割合。根拠のある値ではなく仮の値（2026-12-30）。記録がたまったら見直す
    public static let recoveryShare = 0.3

    private var closed: [RunStop] = []
    private var current: RunStop?
    private var lastSlowEnd = 0.0

    public init() {}

    public static func stops(in track: [TrackPoint]) -> [RunStop] {
        var s = StopDetector()
        for (a, b) in zip(track, track.dropFirst()) { s.add(from: a, to: b) }
        return s.stops
    }

    public var stops: [RunStop] { closed + (current.flatMap { $0.seconds >= Self.minSeconds ? [$0] : nil } ?? []) }

    public mutating func add(from a: TrackPoint, to b: TrackPoint) {
        let dt = b.t - a.t, dd = b.d - a.d
        // 一時停止をまたぐ間は数えない
        if a.seg != b.seg { close(); return }
        guard dt > 0, dd / dt < Self.slow else {
            if b.t - lastSlowEnd > Self.bridge { close() }
            return
        }
        let seconds = max(0, dt - dd / Self.runSpeed)
        if var c = current { c.to = b.d; c.seconds += seconds; current = c }
        else { current = RunStop(t: a.t, from: a.d, to: b.d, seconds: seconds) }
        lastSlowEnd = b.t
    }

    private mutating func close() {
        closed = stops
        current = nil
    }
}

public extension Array where Element == RunStop {
    var totalSeconds: Double { reduce(0) { $0 + $1.seconds } }

    /// 距離の範囲の中で止まっていた秒数（境にかかる停止は距離で分ける）
    func seconds(from d0: Double, to d1: Double) -> Double {
        reduce(0) { sum, s in
            let width = s.to - s.from
            if width <= 0 { return sum + (s.from >= d0 && s.from < d1 ? s.seconds : 0) }
            return sum + s.seconds * Swift.max(0, Swift.min(d1, s.to) - Swift.max(d0, s.from)) / width
        }
    }

    /// 調整ペース（秒/km）：止まった時間から、回復の分だけを残して除く。止まっていなければ nil
    func adjustedPace(seconds: Double, distance: Double) -> Double? {
        guard !isEmpty, distance >= 100 else { return nil }
        return (seconds - totalSeconds * (1 - StopDetector.recoveryShare)) / distance * 1000
    }
}
