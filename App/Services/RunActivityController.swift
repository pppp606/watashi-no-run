import ActivityKit
import Foundation
import SeriesShared
import UIKit

/// ロック画面のライブアクティビティを始め、距離と時間を更新し、終える
@MainActor
final class RunActivityController {
    private var activity: Activity<RunActivityAttributes>?
    private var last: RunActivityAttributes.ContentState?
    private var lastUpdate = Date.distantPast
    /// 後ろにいて始められなかった。前面に来たら始め直す
    private var needsStart = false

    /// 前に終わらずに残ったもの（アプリが途中で終了したとき）を消す
    static func endStale() {
        for a in Activity<RunActivityAttributes>.activities {
            Task { await a.end(nil, dismissalPolicy: .immediate) }
        }
    }

    func start(now: Date = Date()) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { SeriesLog.event("live_activity", ["result": "disabled"]); return }
        let s = RunActivityAttributes.ContentState(distance: 0, timerStart: now, pausedSeconds: nil)
        do {
            activity = try Activity.request(attributes: RunActivityAttributes(), content: .init(state: s, staleDate: nil))
            needsStart = false
            SeriesLog.event("live_activity", ["result": "started"])
        } catch {
            needsStart = UIApplication.shared.applicationState != .active
            SeriesLog.error("liveActivity", error)
        }
        last = s
        lastUpdate = now
    }

    /// 距離の表示（10m）が変わったときだけ、5秒に1回まで更新する。一時停止・再開はすぐ
    func update(distance: Double, moving: Double, paused: Bool, now: Date = Date(), force: Bool = false) {
        if needsStart, !paused, UIApplication.shared.applicationState == .active { start(now: now.addingTimeInterval(-moving)) }
        guard let activity else { return }
        let s = RunActivityAttributes.ContentState(distance: distance, timerStart: now.addingTimeInterval(-moving), pausedSeconds: paused ? moving : nil)
        if !force, let last {
            let sameKm = Int(last.distance / 10) == Int(distance / 10)
            if sameKm || now.timeIntervalSince(lastUpdate) < 5 { return }
        }
        // 時計の起点が1秒未満ずれただけなら前のものを使い、数字が揺れないようにする
        var next = s
        if let last, !paused, last.pausedSeconds == nil, abs(last.timerStart.timeIntervalSince(s.timerStart)) < 1.5 { next.timerStart = last.timerStart }
        last = next
        lastUpdate = now
        Task { await activity.update(.init(state: next, staleDate: nil)) }
    }

    func end() {
        needsStart = false
        guard let activity else { return }
        let final = last
        self.activity = nil
        Task { await activity.end(final.map { .init(state: $0, staleDate: nil) }, dismissalPolicy: .immediate) }
    }
}
