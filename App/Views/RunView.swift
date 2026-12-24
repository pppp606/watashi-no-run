import RunCore
import SwiftUI
import UIKit
import WatashiUI

/// ラン：走る前は今日の文章と開始。走っている最中は経過時間・距離と操作だけ（画面は見ない前提）
struct RunView: View {
    let model: AppModel
    let onFinished: (UUID) -> Void

    var body: some View {
        if let s = model.session {
            RunningView(session: s, onFinish: {
                let id = s.record.id
                model.finishRun()
                onFinished(id)
            })
        } else {
            PrepView(model: model)
        }
    }
}

private struct PrepView: View {
    @Bindable var model: AppModel
    @FocusState private var focused: Bool
    @State private var debounce: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TextEditor(text: $model.planText)
                .focused($focused)
                .font(WFont.body)
                .scrollContentBackground(.hidden)
                .padding(7)
                .frame(minHeight: 120, maxHeight: 200)
                .overlay(RoundedRectangle(cornerRadius: WRadius.control).stroke(WColor.border, lineWidth: 1))
                .accessibilityLabel("今日の予定")
                .padding(.top, WSpace.l)
            HStack(spacing: WSpace.s) {
                if let p = model.preview {
                    Text(p.summary).font(WFont.caption).foregroundStyle(WColor.secondary)
                }
                if model.previewing { ProgressView().controlSize(.mini) }
                else if let e = model.previewError { WStatusTag(e, emphasis: .muted) }
                Spacer(minLength: 0)
            }
            .frame(minHeight: 28)
            .padding(.top, WSpace.s)
            Spacer()
            Button { model.startRun() } label: {
                Image(systemName: "play.fill")
                    .font(.system(size: 20, weight: .bold))
                    .frame(width: 56, height: 56)
                    .foregroundStyle(WColor.paper)
                    .background(WColor.active, in: RoundedRectangle(cornerRadius: WRadius.control))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("開始")
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.bottom, WSpace.l)
        }
        .wScreen()
        .onChange(of: model.planText) { _, _ in schedule(delay: 1.5) }
        .onChange(of: focused) { _, f in if !f { schedule(delay: 0) } }
        .task {
            // 画面確認用の起動引数（-startRun：すぐに走行中の画面にする）
            if ProcessInfo.processInfo.arguments.contains("-startRun") { model.startRun(); return }
            await model.refreshPreview()
        }
    }

    private func schedule(delay: Double) {
        debounce?.cancel()
        debounce = Task {
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            await model.refreshPreview()
        }
    }
}

private struct RunningView: View {
    let session: RunSession
    let onFinish: () -> Void
    @State private var holding = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer()
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                let t = RunFormat.duration(session.tracker.elapsed(at: ctx.date))
                Text(t)
                    .font(.system(size: 64, weight: .bold).monospacedDigit())
                    .lineLimit(1).minimumScaleFactor(0.5)
                    .offset(x: -InkEdge.leading(of: t, size: 64))
            }
            let km = RunFormat.km(session.tracker.distance)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(km).font(.system(size: 34, weight: .bold).monospacedDigit())
                Text("km").font(WFont.item)
            }
            // インクの端でそろえると小さい距離が左に出て見えるので、文字の大きさの0.3ぶん右へ（単位ごと動かす）
            .offset(x: -InkEdge.leading(of: km, size: 34) + 34 * 0.3)
            HStack(spacing: WSpace.s) {
                if session.gpsWeak { WStatusTag("測位不安定", symbol: "location.slash") }
                if session.isPaused { WStatusTag("一時停止", symbol: "pause", emphasis: .strong) }
            }
            .frame(minHeight: 28)
            .padding(.top, WSpace.m)
            Spacer()
            Button { session.isPaused ? session.resume() : session.pause() } label: {
                Text(session.isPaused ? "再開" : "一時停止").font(.system(size: 20, weight: .semibold)).frame(maxWidth: .infinity, minHeight: 72)
            }
            .buttonStyle(.plain)
            .overlay(RoundedRectangle(cornerRadius: WRadius.control).stroke(WColor.border, lineWidth: 1))
            .padding(.bottom, WSpace.m)
            // 誤操作を防ぐため長押しで終了
            Text("終了")
                .font(.system(size: 20, weight: .bold))
                .frame(maxWidth: .infinity, minHeight: 72)
                .foregroundStyle(WColor.paper)
                .background(alignment: .leading) {
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            WColor.active
                            Rectangle().fill(WColor.secondary).frame(width: holding ? g.size.width : 0)
                                .animation(holding ? .linear(duration: 1.2) : .none, value: holding)
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: WRadius.control))
                .onLongPressGesture(minimumDuration: 1.2, pressing: { holding = $0 }, perform: onFinish)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { onFinish() }
                .padding(.bottom, WSpace.l)
        }
        .wScreen()
    }
}

/// 文字の左端は、字の形の左の余白（等幅の数字では「1」が特に大きい）のぶん内側に見える。
/// 大きさの違う数字を縦に並べるとき、実際に描かれる左端（インクの端）でそろえるために、その余白を測る
@MainActor
enum InkEdge {
    static func leading(of text: String, size: CGFloat, weight: UIFont.Weight = .bold) -> CGFloat {
        guard let ch = text.first else { return 0 }
        // 等幅の数字の字形は書体の機能で選ばれるので、行として組んでから描かれる範囲を測る
        let font = UIFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: String(ch), attributes: [.font: font]))
        return max(0, CTLineGetImageBounds(line, nil).minX)
    }
}
