import RunCore
import SwiftUI
import UIKit
import WatashiUI

/// 記録：月ごとに区切ったランの一覧。押すと詳細（そのランの地図、ラップ、図、チャット）。詳細からは左端のスワイプで戻る。
/// 行を左へスワイプすると削除
struct LogView: View {
    let model: AppModel
    @Binding var selection: UUID?

    private var finished: [RunRecord] { model.runs.filter(\.finished) }

    /// 月ごと（新しい順）
    private var months: [(start: Date, runs: [RunRecord])] {
        let cal = Calendar.current
        let groups = Dictionary(grouping: finished) { cal.dateInterval(of: .month, for: $0.startedAt)?.start ?? $0.startedAt }
        return groups.keys.sorted(by: >).map { k in (k, groups[k]!.sorted { $0.startedAt > $1.startedAt }) }
    }

    var body: some View {
        NavigationStack {
            // スワイプでの削除は List でしか使えないので、見た目は今までの一覧に合わせる
            List {
                ForEach(months, id: \.start) { m in
                    Section {
                        ForEach(m.runs) { r in
                            row(r)
                                .listRowInsets(EdgeInsets(top: 0, leading: WSpace.screen, bottom: 0, trailing: WSpace.screen))
                                .listRowBackground(WColor.paper)
                                .listRowSeparatorTint(WColor.rule)
                                .listRowSeparator(r.id == finished.last?.id ? .hidden : .visible, edges: .bottom)
                                .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                                .alignmentGuide(.listRowSeparatorTrailing) { d in d.width }
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button(role: .destructive) {
                                        if selection == r.id { selection = nil }
                                        model.delete(r)
                                    } label: {
                                        Image(systemName: "trash")
                                    }
                                    .accessibilityLabel("削除")
                                }
                        }
                    } header: {
                        monthHeader(m.start, m.runs)
                            .listRowInsets(EdgeInsets(top: 0, leading: WSpace.screen, bottom: 0, trailing: WSpace.screen))
                    }
                    .listSectionSeparator(.hidden)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListHeaderHeight, 0)
            .contentMargins(.top, 0, for: .scrollContent)
            .background(WColor.paper)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(item: $selection) { id in
                if let r = finished.first(where: { $0.id == id }) {
                    detail(r)
                }
            }
        }
        .onAppear {
            // 画面確認用の起動引数（-selectFirst）
            let a = ProcessInfo.processInfo.arguments
            if selection == nil, a.contains("-selectFirst") { selection = finished.first?.id }
            // -selectIndex n：n番目（0から）のランを開く
            if selection == nil, let i = a.firstIndex(of: "-selectIndex"), i + 1 < a.count, let n = Int(a[i + 1]), n < finished.count { selection = finished[n].id }
        }
    }

    // MARK: 一覧

    private func monthHeader(_ start: Date, _ runs: [RunRecord]) -> some View {
        let km = runs.map(\.distance).reduce(0, +)
        return HStack(alignment: .firstTextBaseline) {
            Text(RunDay.monthTitle(start)).font(WFont.label)
            Spacer()
            Text("\(runs.count)回・\(RunFormat.distanceKm(km))").font(WFont.caption).foregroundStyle(WColor.secondary)
        }
        .padding(.top, WSpace.l)
        .padding(.bottom, WSpace.s)
        .frame(maxWidth: .infinity)
        .background(WColor.paper)
        .overlay(alignment: .bottom) { WRule() }
    }

    private func row(_ r: RunRecord) -> some View {
        Button { selection = r.id } label: {
            HStack(alignment: .center, spacing: WSpace.m) {
                VStack(alignment: .leading, spacing: WSpace.xs) {
                    Text(RunDay.day(r.startedAt)).font(WFont.item)
                    Text(Self.subtitle(r)).font(WFont.caption).foregroundStyle(WColor.secondary).lineLimit(1)
                }
                Spacer(minLength: WSpace.s)
                VStack(alignment: .trailing, spacing: WSpace.xs) {
                    Text(RunFormat.distanceKm(r.distance)).font(WFont.item)
                    Text("\(RunFormat.duration(r.seconds))・\(RunFormat.pace(r.averagePace))").font(WFont.caption).foregroundStyle(WColor.secondary)
                }
            }
            .padding(.vertical, WSpace.m)
            .frame(minHeight: 72)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 今日の文章。なければ開始時刻と路面
    static func subtitle(_ r: RunRecord) -> String {
        let plan = r.plan.trimmingCharacters(in: .whitespacesAndNewlines)
        if !plan.isEmpty { return plan }
        return RunDay.clock(r.startedAt) + (r.policy.terrain.map { "・\($0.label)" } ?? "")
    }

    // MARK: 詳細

    private func detail(_ r: RunRecord) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                LineFigure(model: model, run: r)
                    .frame(height: 300)
                    .wBleed()
                RunDetailView(model: model, run: r)
            }
            .wScreen()
        }
        // ヘッダは出さず、左端のスワイプで戻る。地図はステータスバーの下から
        .scrollDismissesKeyboard(.interactively)
        .background(WColor.paper)
        .toolbar(.hidden, for: .navigationBar)
    }
}

/// ヘッダを隠しても左端のスワイプで戻れるようにする
extension UINavigationController: @retroactive UIGestureRecognizerDelegate {
    override open func viewDidLoad() {
        super.viewDidLoad()
        interactivePopGestureRecognizer?.delegate = self
    }

    public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        viewControllers.count > 1
    }
}

/// 立体の線に、目印を後から読み込んで足す
private struct LineFigure: View {
    let model: AppModel
    let run: RunRecord
    @State private var marks: [Landmark] = []

    var body: some View {
        RunLine3D(track: run.track, landmarks: marks)
            .task(id: run.id) {
                marks = run.landmarks ?? []
                if run.landmarks == nil {
                    marks = await LandmarkService.landmarks(for: run, coach: model.coach) { try? model.context.save() }
                }
            }
    }
}
