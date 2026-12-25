import ActivityKit
import Foundation

/// ロック画面とダイナミックアイランドに出す、走っている最中の距離と時間
struct RunActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// 距離（m）
        var distance: Double
        /// 時間を数え始めた時刻（いまから移動時間を引いたもの）。一時停止中は使わない
        var timerStart: Date
        /// 一時停止中の移動時間（秒）。走っている間は nil で、timerStart から数える
        var pausedSeconds: Double?
    }
}
