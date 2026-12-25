import ActivityKit
import RunCore
import SwiftUI
import WatashiUI
import WidgetKit

@main
struct RunWidgets: WidgetBundle {
    var body: some Widget { RunLiveActivity() }
}

/// 走っている最中の距離と時間（ロック画面・ダイナミックアイランド）
struct RunLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RunActivityAttributes.self) { context in
            HStack(alignment: .firstTextBaseline) {
                Distance(state: context.state, size: 40)
                Spacer()
                Elapsed(state: context.state).font(.system(size: 40, weight: .bold).monospacedDigit())
            }
            .foregroundStyle(WColor.ink)
            .padding(.horizontal, 20).padding(.vertical, 16)
            .activityBackgroundTint(WColor.paper)
            .activitySystemActionForegroundColor(WColor.ink)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Distance(state: context.state, size: 28).padding(.leading, 6)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Elapsed(state: context.state).font(.system(size: 28, weight: .bold).monospacedDigit()).padding(.trailing, 6)
                }
            } compactLeading: {
                Text(RunFormat.km(context.state.distance)).font(.system(size: 15, weight: .semibold).monospacedDigit())
            } compactTrailing: {
                Elapsed(state: context.state).font(.system(size: 15, weight: .semibold).monospacedDigit()).frame(maxWidth: 56)
            } minimal: {
                Text(RunFormat.km(context.state.distance)).font(.system(size: 12, weight: .semibold).monospacedDigit())
            }
        }
    }
}

private struct Distance: View {
    let state: RunActivityAttributes.ContentState
    let size: CGFloat
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(RunFormat.km(state.distance)).font(.system(size: size, weight: .bold).monospacedDigit())
            Text("km").font(.system(size: size * 0.4, weight: .semibold))
        }
    }
}

/// 走っている間は自分で進む時計、一時停止中は止まった時間
private struct Elapsed: View {
    let state: RunActivityAttributes.ContentState
    var body: some View {
        if let s = state.pausedSeconds {
            Text(RunFormat.duration(s)).opacity(0.45)
        } else {
            Text(timerInterval: state.timerStart...Date.distantFuture, countsDown: false)
                .multilineTextAlignment(.trailing)
        }
    }
}
