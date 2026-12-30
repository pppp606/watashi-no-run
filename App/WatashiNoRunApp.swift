import SeriesShared
import SwiftData
import SwiftUI
import WatashiUI

@main
struct WatashiNoRunApp: App {
    let container: ModelContainer
    @State private var model: AppModel

    @Environment(\.scenePhase) private var scenePhase

    init() {
        // 利用状況のログ（Library/Logs/series。種類・回数・時間だけで、文章・地名・位置は書かない）
        SeriesLog.start()
        do {
            // App Group（シリーズ共有）を付けると、既定では保存先が共有の場所に移る。記録はこのアプリの場所に置いたままにする
            container = try ModelContainer(for: RunRecord.self, GoalRecord.self, configurations: ModelConfiguration(groupContainer: .none))
        } catch {
            fatalError("保存領域を開けません: \(error)")
        }
        let m = AppModel(context: container.mainContext)
        if ProcessInfo.processInfo.arguments.contains("-clearSample") { SampleData.clear(from: m) }
        if ProcessInfo.processInfo.arguments.contains("-loadSample") { SampleData.load(into: m) }
        _model = State(initialValue: m)
    }

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
                .preferredColorScheme(.light)
        }
        .modelContainer(container)
        .onChange(of: scenePhase) { _, p in
            if p == .active {
                SeriesLog.phase(active: true)
                // 後ろにいる間に私のAPI でキーを入れ直していることがあるので、読み直して確かめる
                model.becameActive()
            } else if p == .background { SeriesLog.phase(active: false) }
        }
    }
}

enum Tab: Hashable { case run, log, settings }

struct RootView: View {
    let model: AppModel
    @State private var tab: Tab = {
        // 画面確認用の起動引数（-tab log|settings）
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-tab"), i + 1 < args.count else { return .run }
        switch args[i + 1] { case "log", "history": return .log; case "settings": return .settings; default: return .run }
    }()
    @State private var selectedRun: UUID?
    @State private var visited: Set<Tab> = []

    @ViewBuilder private func page(_ t: Tab) -> some View {
        switch t {
        case .run: RunView(model: model, onFinished: { id in
            selectedRun = id
            tab = .log
        })
        case .log: LogView(model: model, selection: $selectedRun)
        case .settings: SettingsView(model: model)
        }
    }
    @State private var keyboard = KeyboardState()

    var body: some View {
        // 下の安全領域の高さを読み、タブの押せる範囲をホームバーの下まで広げる
        GeometryReader { geo in
        VStack(spacing: 0) {
            // 一度開いたタブは作り直さずに残す（一覧を切り替えのたびに作り直さない）
            ZStack {
                ForEach([Tab.run, .log, .settings], id: \.self) { t in
                    if visited.contains(t) {
                        page(t)
                            .opacity(tab == t ? 1 : 0)
                            .allowsHitTesting(tab == t)
                            .accessibilityHidden(tab != t)
                    }
                }
            }
            .onChange(of: tab, initial: true) { _, t in
                visited.insert(t)
                SeriesLog.screen(t == .run ? "run" : t == .log ? (selectedRun == nil ? "log" : "detail") : "settings")
            }
            .onChange(of: selectedRun) { _, id in if tab == .log { SeriesLog.screen(id == nil ? "log" : "detail") } }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .keyboardDismissButton(keyboard)
            .environment(keyboard)
            if !keyboard.isVisible {
                WTabBar(items: [
                    .init(value: Tab.run, title: "ラン", symbol: "figure.run"),
                    .init(value: Tab.log, title: "記録", symbol: "list.bullet"),
                    .init(value: Tab.settings, title: "設定", symbol: "slider.horizontal.3"),
                ], selection: $tab, bottomInset: geo.safeAreaInsets.bottom)
            }
        }
        .ignoresSafeArea(.container, edges: keyboard.isVisible ? [] : .bottom)
        }
        .background(WColor.paper)
        .foregroundStyle(WColor.ink)
        .task {
            // 走りに出る前に位置の許可を求めておく（外で画面を見なくて済むように）
            LocationPermission.request()
            // 動作確認用の起動引数（-autostart -plan "文章"）。シミュレータで位置を流して確かめる
            let args = ProcessInfo.processInfo.arguments
            guard args.contains("-autostart"), model.session == nil else { return }
            if let i = args.firstIndex(of: "-plan"), i + 1 < args.count { model.planText = args[i + 1] }
            model.startRun()
        }
    }
}
