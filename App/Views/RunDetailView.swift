import Charts
import RunCore
import RunServices
import SeriesShared
import SwiftUI
import WatashiUI

/// 選んだランの詳細：今日の文章、数値、ペースの図、ラップ、コーチが話したこと、チャット
struct RunDetailView: View {
    let model: AppModel
    let run: RunRecord
    @AppStorage("detail.lapsOpen") private var lapsOpen = false
    @AppStorage("detail.spokenOpen") private var spokenOpen = false
    /// チャットは開くまで閉じておく（開いたときにコーチが最初の質問をする）
    @State private var chatOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            let stopped = run.stops.totalSeconds
            let cadence = run.averageCadence.map { [WMetric("ピッチ", value: "\(Int($0.rounded()))")] } ?? []
            WMetricRow([
                WMetric("距離", value: RunFormat.km(run.distance), unit: "km"),
                WMetric("時間", value: RunFormat.duration(run.seconds)),
                WMetric("平均", value: RunFormat.pace(run.averagePace), unit: "/km"),
            ] + (stopped > 0 ? [] : cadence))
            .padding(.vertical, WSpace.m)
            // 止まったランだけ：止まった時間の7割を引いたペースと、止まっていた時間
            if stopped > 0 {
                WMetricRow([
                    WMetric("調整", value: RunFormat.pace(run.adjustedPace), unit: "/km"),
                    WMetric("停止", value: RunFormat.duration(stopped)),
                ] + cadence)
                .padding(.bottom, WSpace.m)
            }
            RunChart(track: run.track, cadence: run.cadence, spoken: run.spoken.filter(\.coach), average: run.averagePace)
                .wBleed()
            laps
            spokenLog
            WDisclosure("チャット", summary: run.chat.isEmpty ? "—" : "\(run.chat.count)件", showsRule: false, isExpanded: $chatOpen) {
                ChatSection(model: model, run: run)
            }
            .onChange(of: chatOpen) { _, o in SeriesLog.tap("chat_toggle", ["open": .bool(o)]) }
            .onChange(of: lapsOpen) { _, o in SeriesLog.tap("laps_toggle", ["open": .bool(o)]) }
            .onChange(of: spokenOpen) { _, o in SeriesLog.tap("spoken_toggle", ["open": .bool(o)]) }
        }
    }

    private var laps: some View {
        let s = run.splits
        let fastest = s.filter { $0.distance >= 999 }.compactMap(\.pace).min()
        let hasElev = s.contains { $0.gain != nil }
        let stops = run.stops
        // ラップごとの停止（秒）
        let stopped = Dictionary(uniqueKeysWithValues: zip(s, s.indices.map { i in s[..<i].reduce(0) { $0 + $1.distance } })
            .map { ($0.index, stops.seconds(from: $1, to: $1 + $0.distance)) })
        let gain = Int(s.compactMap(\.gain).reduce(0, +))
        let summary = s.isEmpty ? "—" : "\(s.count)本" + (fastest.map { "・最速 \(RunFormat.pace($0))" } ?? "") + (hasElev ? "・登り \(gain)m" : "")
        return WDisclosure("ラップ", summary: summary, isExpanded: $lapsOpen) {
            VStack(spacing: 0) {
                ForEach(s, id: \.index) { l in
                    HStack {
                        Text(l.distance >= 999 ? "\(l.index)" : "\(l.index)（\(Int(l.distance))m）").frame(width: 80, alignment: .leading)
                        Spacer()
                        if let st = stopped[l.index], st >= 1 {
                            Text("停止 \(RunFormat.duration(st))").font(WFont.caption).foregroundStyle(WColor.secondary).monospacedDigit()
                        }
                        if let g = l.gain, let lo = l.loss {
                            Text("+\(Int(g)) −\(Int(lo))").font(WFont.caption).foregroundStyle(WColor.secondary).monospacedDigit()
                                .frame(width: 80, alignment: .trailing)
                        }
                        Text(RunFormat.pace(l.pace)).font(WFont.body.weight(l.pace == fastest ? .bold : .regular))
                    }
                    .font(WFont.body)
                    .frame(minHeight: 32)
                }
            }
        }
    }

    private var spokenLog: some View {
        let entries = run.spoken
        return WDisclosure("読み上げ", summary: "\(entries.count)回・コーチ\(entries.filter(\.coach).count)回", isExpanded: $spokenOpen) {
            VStack(alignment: .leading, spacing: WSpace.s) {
                ForEach(Array(entries.enumerated()), id: \.offset) { _, e in
                    HStack(alignment: .firstTextBaseline, spacing: WSpace.s) {
                        Text(RunFormat.km(e.d)).font(WFont.caption).foregroundStyle(WColor.secondary).frame(width: 44, alignment: .trailing)
                        Text(e.text).font(e.coach ? WFont.body.weight(.semibold) : WFont.body).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}

/// ランの図。タッチで ペース → 標高 → ピッチ を切り替え（記録がないものは飛ばす）、ピンチで拡大。横軸は距離
struct RunChart: View {
    enum Metric: String, CaseIterable { case pace, elevation, cadence }

    let track: [TrackPoint]
    let cadence: [CadenceSample]
    let spoken: [SpokenEntry]
    let average: Double?
    @AppStorage("runChart.metric") private var metricRaw = Metric.pace.rawValue
    @State private var zoom: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1

    struct Point: Identifiable { let id: Int; let km: Double; let y: Double }

    /// 100mごとに区切った点（3区間の移動平均で滑らかにする）
    private static func series(_ track: [TrackPoint], _ cadence: [CadenceSample], _ m: Metric) -> [Point] {
        guard let last = track.last, last.d >= 300 else { return [] }
        var bins: [TrackPoint] = []
        var next = 0.0
        for p in track where p.d >= next {
            bins.append(p)
            next = p.d + 100
        }
        var raw: [(d: Double, y: Double)] = []
        switch m {
        case .pace:
            for (a, b) in zip(bins, bins.dropFirst()) where b.d > a.d {
                let pace = (b.t - a.t) / (b.d - a.d) * 1000
                if RunPolicy.paceRange.contains(pace) { raw.append((b.d, pace)) }
            }
        case .elevation:
            raw = bins.compactMap { p in p.alt.map { (p.d, $0) } }
        case .cadence:
            guard !cadence.isEmpty else { return [] }
            var j = 0
            for (a, b) in zip(bins, bins.dropFirst()) {
                var sum = 0.0, n = 0.0
                while j < cadence.count, cadence[j].t < a.t { j += 1 }
                var k = j
                while k < cadence.count, cadence[k].t <= b.t { sum += cadence[k].spm; n += 1; k += 1 }
                if n > 0 { raw.append((b.d, sum / n)) }
            }
        }
        return raw.indices.map { i in
            let w = raw[max(0, i - 1)...min(raw.count - 1, i + 1)]
            return Point(id: i, km: raw[i].d / 1000, y: w.map(\.y).reduce(0, +) / Double(w.count))
        }
    }

    private var available: [Metric] {
        Metric.allCases.filter { m in
            switch m {
            case .pace: true
            case .elevation: track.contains { $0.alt != nil }
            case .cadence: !cadence.isEmpty
            }
        }
    }

    private var metric: Metric {
        let m = Metric(rawValue: metricRaw) ?? .pace
        return available.contains(m) ? m : .pace
    }

    private func advance() {
        let a = available
        guard let i = a.firstIndex(of: metric) else { return }
        metricRaw = a[(i + 1) % a.count].rawValue
    }

    private func yLabel(_ v: Double) -> String {
        switch metric {
        case .pace: RunFormat.pace(v)
        case .elevation: "\(Int(v.rounded()))m"
        case .cadence: "\(Int(v.rounded()))"
        }
    }

    private var title: String {
        switch metric {
        case .pace: "ペース"
        case .elevation: "標高"
        case .cadence: "ピッチ"
        }
    }

    var body: some View {
        let m = metric
        let pts = Self.series(track, cadence, m)
        if pts.isEmpty {
            EmptyView()
        } else {
            let ys = pts.map(\.y)
            let pad: Double = m == .elevation ? 5 : (m == .cadence ? 3 : 10)
            let lo = (ys.min() ?? 0) - pad
            let hi = (ys.max() ?? 1) + pad
            let maxX = pts.last?.km ?? 1
            let scale = max(1, zoom * pinch)
            VStack(alignment: .leading, spacing: WSpace.xs) {
                Text(title).font(WFont.label).foregroundStyle(WColor.secondary).padding(.horizontal, WSpace.s)
                Chart {
                    ForEach(pts) { p in
                        if m == .elevation {
                            AreaMark(x: .value("km", p.km), yStart: .value("下", lo), yEnd: .value(title, p.y))
                                .foregroundStyle(WColor.surface)
                        }
                        LineMark(x: .value("km", p.km), y: .value(title, p.y))
                            .foregroundStyle(WColor.ink)
                            .lineStyle(StrokeStyle(lineWidth: 2))
                            .interpolationMethod(.monotone)
                    }
                    if m == .pace, let average {
                        RuleMark(y: .value("平均", average))
                            .foregroundStyle(WColor.secondary)
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    }
                    ForEach(Array(spoken.enumerated()), id: \.offset) { _, s in
                        let x = s.d / 1000
                        if let near = pts.min(by: { abs($0.km - x) < abs($1.km - x) }) {
                            PointMark(x: .value("km", x), y: .value(title, near.y))
                                .symbolSize(30)
                                .foregroundStyle(WColor.ink)
                        }
                    }
                }
                // ペースは速いほど上、標高とピッチは大きいほど上
                .chartYScale(domain: m == .pace ? [hi, lo] : [lo, hi])
                .chartXScale(domain: 0...maxX)
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { v in
                        AxisGridLine().foregroundStyle(WColor.rule)
                        AxisValueLabel { if let y = v.as(Double.self) { Text(yLabel(y)).font(WFont.fine) } }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 6)) { v in
                        AxisValueLabel { if let x = v.as(Double.self) { Text("\(Int(x))km").font(WFont.fine) } }
                    }
                }
                .chartScrollableAxes(scale > 1.05 ? .horizontal : [])
                .chartXVisibleDomain(length: maxX / Double(scale))
                .frame(height: 150)
                .padding(.horizontal, WSpace.s)
                .contentShape(Rectangle())
                .onTapGesture { advance(); SeriesLog.tap("chart_switch", ["to": .tag(of: metric.rawValue)]) }
                .gesture(MagnifyGesture().updating($pinch) { v, s, _ in s = v.magnification }.onEnded { v in
                    zoom = min(8, max(1, zoom * v.magnification))
                    SeriesLog.tap("chart_zoom", ["zoom": .num(Double(zoom))])
                })
                .accessibilityLabel("\(title)の図")
                .accessibilityAddTraits(.isButton)
            }
            .padding(.bottom, WSpace.m)
        }
    }
}

/// 走った後のチャット。開くとコーチが先に聞く
struct ChatSection: View {
    let model: AppModel
    let run: RunRecord
    @State private var input = ""
    @State private var sending = false
    @State private var error: String?
    @State private var completion: (goal: GoalRecord, result: String)?
    @FocusState private var focused: Bool
    @Environment(KeyboardState.self) private var keyboard

    /// 先頭は走る前に書いた今日の文章（本人の発言として）。その後にチャット
    private var bubbles: [(role: ChatEntry.Role, text: String)] {
        (run.plan.isEmpty ? [] : [(.user, run.plan)]) + run.chat.map { ($0.role, $0.text) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: WSpace.s) {
            ForEach(Array(bubbles.enumerated()), id: \.offset) { _, m in
                Text(m.text)
                    .font(WFont.body)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, WSpace.m)
                    .padding(.vertical, 10)
                    .foregroundStyle(m.role == .user ? WColor.paper : WColor.ink)
                    .background(m.role == .user ? WColor.active : WColor.surface, in: RoundedRectangle(cornerRadius: WRadius.panel))
                    .frame(maxWidth: 300, alignment: m.role == .user ? .trailing : .leading)
                    .frame(maxWidth: .infinity, alignment: m.role == .user ? .trailing : .leading)
                    .textSelection(.enabled)
            }
            if sending { ProgressView().padding(.vertical, WSpace.s) }
            if let error { WStatusTag(error, symbol: "exclamationmark.triangle") }
            if let c = completion {
                Button {
                    model.complete(c.goal, result: c.result)
                    completion = nil
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("完了にする：\(c.goal.text)").font(WFont.label).lineLimit(2)
                        Text(c.result).font(WFont.caption).foregroundStyle(WColor.secondary)
                    }
                    .padding(WSpace.m)
                    .frame(maxWidth: .infinity, minHeight: WSpace.tap, alignment: .leading)
                    .overlay(RoundedRectangle(cornerRadius: WRadius.control).stroke(WColor.border))
                }
                .buttonStyle(.plain)
            }
            if model.hasCoach {
                HStack(alignment: .bottom, spacing: WSpace.s) {
                    TextField("", text: $input, axis: .vertical)
                        .font(WFont.body)
                        .lineLimit(1...5)
                        .padding(11)
                        .frame(minHeight: WSpace.tap)
                        .overlay(RoundedRectangle(cornerRadius: WRadius.control).stroke(WColor.border, lineWidth: 1))
                        .focused($focused)
                        .accessibilityLabel("コーチへ")
                    if focused {
                        Button { focused = false } label: {
                            Image(systemName: "keyboard.chevron.compact.down").font(.system(size: 17))
                                .frame(width: WSpace.tap, height: WSpace.tap)
                                .overlay(RoundedRectangle(cornerRadius: WRadius.control).stroke(WColor.rule))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("キーボードを閉じる")
                    }
                    Button { Task { await send() } } label: {
                        Image(systemName: "arrow.up").font(.system(size: 17, weight: .bold))
                            .frame(width: WSpace.tap, height: WSpace.tap)
                            .foregroundStyle(WColor.paper)
                            .background(WColor.active, in: RoundedRectangle(cornerRadius: WRadius.control))
                    }
                    .buttonStyle(.plain)
                    .disabled(sending || input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel("送る")
                }
            } else if run.chat.isEmpty {
                WStatusTag("LLMなし", emphasis: .muted)
            }
        }
        .padding(.vertical, WSpace.l)
        .onChange(of: focused) { _, f in keyboard.suppressed = f }
        .onDisappear { keyboard.suppressed = false }
        .task(id: run.id) {
            if run.chat.isEmpty, model.hasCoach { await ask() }
        }
    }

    private func send() async {
        let t = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        input = ""
        SeriesLog.tap("chat_send", ["len": .int(t.count)])
        model.appendUserMessage(t, to: run)
        await ask()
    }

    private func ask() async {
        sending = true
        error = nil
        defer { sending = false }
        do {
            if let r = try await model.askCoach(about: run), let g = r.goalCompletion {
                let active = model.activeGoals
                if g.index >= 1, g.index <= active.count { completion = (active[g.index - 1], g.result) }
            }
        } catch {
            SeriesLog.error("chat", error)
            self.error = (error as? LocalizedError)?.errorDescription ?? "送れませんでした"
        }
    }
}
