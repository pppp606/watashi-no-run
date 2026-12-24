import RunCore
import SwiftUI
import WatashiUI

/// 地図：過去のランをすべて線で重ねて全画面に出す。線を押すと選び、下の一行を押すと記録を開く
struct MapTabView: View {
    let model: AppModel
    let onOpen: (UUID) -> Void
    @State private var selection: UUID?

    private var finished: [RunRecord] { model.runs.filter(\.finished) }
    private var selected: RunRecord? { finished.first { $0.id == selection } }

    var body: some View {
        RunLinesMap(runs: finished, selection: selection, onSelect: { selection = $0 }, showsUser: true)
            .onAppear { LocationPermission.request() }
            .ignoresSafeArea(edges: .top)
            .overlay(alignment: .bottom) {
                if let r = selected {
                    Button { onOpen(r.id) } label: {
                        HStack(spacing: WSpace.m) {
                            Text(RunDay.text(r.startedAt))
                            Spacer()
                            Text(RunFormat.distanceKm(r.distance))
                            Text(RunFormat.duration(r.seconds))
                            Text(RunFormat.pace(r.averagePace))
                            Image(systemName: "chevron.right").font(WFont.caption).foregroundStyle(WColor.secondary)
                        }
                        .font(WFont.body.monospacedDigit())
                        .padding(.horizontal, WSpace.m)
                        .frame(minHeight: WSpace.tap + 8)
                        .background(WColor.paper)
                        .overlay(alignment: .top) { WRule() }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
    }
}
