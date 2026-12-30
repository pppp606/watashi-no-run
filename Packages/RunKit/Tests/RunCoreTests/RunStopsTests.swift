import Foundation
import Testing
@testable import RunCore

@Suite struct RunStopsTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    /// 3m/s で走り、stops（距離 → 秒）で止まる。緯度の方向に進む
    private func tracker(distance: Double, stops: [Double: Double], speed: Double = 3) -> (RunTracker, Double) {
        var t = RunTracker(startedAt: start), time = 0.0, d = 0.0, left = stops
        func fix(_ v: Double) { t.add(LocationSample(timestamp: start.addingTimeInterval(time), latitude: 35 + d / 111_195, longitude: 139, altitude: nil, horizontalAccuracy: 5, speed: v)) }
        fix(speed)
        while d < distance {
            if let s = left.keys.filter({ $0 <= d }).min(), let sec = left.removeValue(forKey: s) {
                for _ in 0..<Int(sec) { time += 1; fix(0) }
            }
            // 測位の揺れ（3m）で捨てられないよう、1歩を少し大きくする
            time += 1.1; d += speed * 1.1; fix(speed)
        }
        return (t, time)
    }

    @Test func findsStopsOnly() {
        let (t, _) = tracker(distance: 2100, stops: [500: 60, 1500: 20, 1800: 4])
        #expect(t.stops.count == 2)
        #expect(abs(t.stops[0].seconds - 60) < 1.5 && abs(t.stops[0].from - 500) < 10)
        #expect(abs(t.stops[1].seconds - 20) < 1.5)
        #expect(StopDetector.stops(in: t.track) == t.stops)   // 記録から計算し直しても同じ
        // 歩きは止まったと数えない
        #expect(tracker(distance: 300, stops: [:], speed: 1.1).0.stops.isEmpty)
    }

    @Test func pacesWithStop() throws {
        let (t, time) = tracker(distance: 1500, stops: [1300: 60])
        let running = 1000.0 / 3
        #expect(abs(try #require(t.recentPace()) - running) < 8)                         // 直近300mに停止があっても走りのペース
        #expect(abs(try #require(t.runningPace(from: 1000, to: 1500)) - running) < 5)
        #expect(abs(try #require(t.pace(from: 1000, to: 1500)) - running - 120) < 5)    // 元のペースは止まった時間を含む
        // 60秒のうち42秒を引く
        #expect(abs(try #require(t.adjustedPace) - (time - 42) / t.distance * 1000) < 2)
        #expect(tracker(distance: 500, stops: [:]).0.adjustedPace == nil)
    }

    @Test func splitsStopAtBoundary() {
        let s = [RunStop(t: 0, from: 990, to: 1010, seconds: 40)]
        #expect(s.seconds(from: 0, to: 1000) == 20 && s.seconds(from: 1000, to: 2000) == 20)
    }

    @Test func announcesStop() {
        let (t, time) = tracker(distance: 1000, stops: [400: 60])
        var a = Announcer()
        let text = a.text(for: Cue(kind: .periodic, distance: t.distance, elapsed: time), policy: .default, tracker: t)
        #expect(text.contains("停止1分。走りは5分3"), "\(text)")
        #expect(text.hasPrefix("1キロ。6分3"), "\(text)")
        #expect(a.text(for: Cue(kind: .finish, distance: t.distance, elapsed: time), policy: .default, tracker: t).contains("停止を調整して5分5"))
    }

    /// 手元の記録で確かめる（RUN_TRACK=軌跡のJSON）
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUN_TRACK"] != nil)) func realTrack() throws {
        let track = try JSONDecoder().decode([TrackPoint].self, from: Data(contentsOf: URL(fileURLWithPath: ProcessInfo.processInfo.environment["RUN_TRACK"]!)))
        let s = StopDetector.stops(in: track), last = track.last!
        print("STOPS", s.count, s.totalSeconds, s.map { "\(Int($0.from)):\(Int($0.seconds))" }, "adj", s.adjustedPace(seconds: last.t, distance: last.d)!)
    }
}

@Suite struct StopContextTests {
    /// コーチに渡す数値：停止のあるラップにだけ秒数と走りのペースを付ける
    @Test func coachSeesStops() {
        let stops = [RunStop(t: 100, from: 1500, to: 1503, seconds: 60)]
        let laps = CoachContext.lapObjects([Split(index: 1, distance: 1000, seconds: 330), Split(index: 2, distance: 1000, seconds: 390)], cadence: [], stops: stops)
        #expect(laps[0]["stopped_sec"] == nil)
        #expect(laps[1]["stopped_sec"] as? Int == 60 && laps[1]["running_pace"] as? String == RunFormat.pace(330))
        let o = CoachContext.stopsObject(stops, distance: 1803) as? [String: Any]
        #expect(o?["count"] as? Int == 1 && o?["last_m_ago"] as? Int == 300)
        #expect(CoachContext.stopsObject([], distance: 0) is NSNull)
    }
}
