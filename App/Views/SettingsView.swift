import AVFoundation
import RunCore
import RunServices
import SwiftUI
import WatashiUI

/// 設定：目標、読み上げ、LLM、出典。目標の行は左へスワイプで 完了（完了済みは 戻す）・削除
struct SettingsView: View {
    let model: AppModel
    @State private var editing: GoalRecord?
    @State private var adding = false
    @AppStorage("settings.doneOpen") private var doneOpen = false

    var body: some View {
        // スワイプの操作は List でしか使えないので、設定全体を List にして見た目は今までに合わせる
        List {
            WEyebrow("目標").padding(.top, WSpace.l).padding(.bottom, WSpace.s).settingsRow()
            ForEach(model.activeGoals) { g in
                goalRow(g, rule: true)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        deleteButton(g)
                        Button { model.complete(g, result: "") } label: { Image(systemName: "checkmark") }
                            .tint(WColor.active)
                            .accessibilityLabel("完了")
                    }
            }
            Button { adding = true } label: {
                Image(systemName: "plus").font(.system(size: 17, weight: .semibold))
                    .frame(maxWidth: .infinity, minHeight: WSpace.tap, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("目標を追加")
            .settingsRow()
            if !model.doneGoals.isEmpty {
                // 開閉の見出しだけを WDisclosure で出し、完了した目標は1件ずつの行にする（スワイプのため）
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { doneOpen.toggle() }
                } label: {
                    HStack(spacing: WSpace.s) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .rotationEffect(.degrees(doneOpen ? 90 : 0))
                            .foregroundStyle(WColor.secondary)
                            .frame(width: 14)
                        Text("完了").font(WFont.label).foregroundStyle(WColor.secondary)
                        if !doneOpen { Text("\(model.doneGoals.count)件").font(WFont.caption) }
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: WSpace.tap)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(doneOpen ? "開いている" : "閉じている")
                .overlay(alignment: .top) { WRule() }
                .settingsRow()
                if doneOpen {
                    let done = model.doneGoals
                    ForEach(done) { g in
                        goalRow(g, rule: g.id != done.last?.id)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                deleteButton(g)
                                Button {
                                    g.status = .active
                                    g.completedAt = nil
                                    g.result = ""
                                    model.saveGoals()
                                } label: { Image(systemName: "arrow.uturn.backward") }
                                    .tint(WColor.secondary)
                                    .accessibilityLabel("進行中に戻す")
                            }
                    }
                }
            }
            Color.clear.frame(height: WSpace.l).overlay(alignment: .bottom) { WRule() }.settingsRow()
            VoiceSection(model: model).settingsRow()
            LLMSection(model: model).settingsRow()
            sources.settingsRow()
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 0)
        .contentMargins(.top, 0, for: .scrollContent)
        .background(WColor.paper)
        .scrollDismissesKeyboard(.interactively)
        .sheet(item: $editing) { g in GoalEditor(model: model, goal: g) }
        .sheet(isPresented: $adding) { GoalEditor(model: model, goal: nil) }
    }

    // MARK: 目標

    private func deleteButton(_ g: GoalRecord) -> some View {
        Button(role: .destructive) { model.delete(g) } label: { Image(systemName: "trash") }
            .accessibilityLabel("削除")
    }

    /// 文章と日付（進行中は登録日、完了は完了日と結果）。高さは記録の一覧の行と同じ
    private func goalRow(_ g: GoalRecord, rule: Bool) -> some View {
        Button { editing = g } label: {
            VStack(alignment: .leading, spacing: WSpace.xs) {
                Text(g.text).font(WFont.body.weight(g.status == .active ? .semibold : .regular))
                    .multilineTextAlignment(.leading).lineLimit(2)
                Text(Self.dateLine(g)).font(WFont.caption).foregroundStyle(WColor.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
            .padding(.vertical, WSpace.s)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) { if rule { WRule() } }
        .settingsRow()
    }

    private static func dateLine(_ g: GoalRecord) -> String {
        if g.status == .done {
            return ["\(RunDay.date(g.completedAt ?? g.createdAt)) 完了", g.result.isEmpty ? nil : g.result].compactMap { $0 }.joined(separator: "・")
        }
        return RunDay.date(g.createdAt)
    }

    private var sources: some View {
        WSection(showsRule: false) {
            VStack(alignment: .leading, spacing: 4) {
                WEyebrow("出典")
                WFineText("地図：Apple マップ")
                WFineText("読み上げ：iOS の音声")
                WFineText("コーチ：\(model.llmSettings.provider.label) API")
            }
        }
    }
}

private extension View {
    func settingsRow() -> some View {
        listRowInsets(EdgeInsets(top: 0, leading: WSpace.screen, bottom: 0, trailing: WSpace.screen))
            .listRowBackground(WColor.paper)
            .listRowSeparator(.hidden)
    }
}

/// 目標の編集：文章（完了した目標は完了日と結果も）。下へスワイプで閉じる
struct GoalEditor: View {
    let model: AppModel
    let goal: GoalRecord?
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var result = ""
    @State private var completedAt = Date()

    private var isDone: Bool { goal?.status == .done }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: WSpace.l) {
                TextEditor(text: $text)
                    .font(WFont.body)
                    .scrollContentBackground(.hidden)
                    .padding(7)
                    .frame(minHeight: 160)
                    .overlay(RoundedRectangle(cornerRadius: WRadius.control).stroke(WColor.border, lineWidth: 1))
                    .accessibilityLabel("目標")
                if isDone {
                    DatePicker("完了日", selection: $completedAt, displayedComponents: .date)
                        .font(WFont.body).tint(WColor.ink)
                    WField("結果") { TextField("", text: $result, axis: .vertical).lineLimit(1...4) }
                }
                Button("保存") { save() }
                    .buttonStyle(.wPrimary)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.top, WSpace.xl)
            .wScreen()
        }
        .onAppear {
            guard let goal else { return }
            text = goal.text
            result = goal.result
            completedAt = goal.completedAt ?? Date()
        }
        .presentationDragIndicator(.visible)
    }

    private func save() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let g = goal ?? model.addGoal(t)
        g.text = t
        if isDone {
            g.completedAt = completedAt
            g.result = result.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        model.saveGoals()
        dismiss()
    }
}

/// 読み上げ：声と速さ
private struct VoiceSection: View {
    @Bindable var model: AppModel
    @State private var voices: [AVSpeechSynthesisVoice] = []

    private static let rates: [(Float, String)] = [(0.46, "ゆっくり"), (0.52, "ふつう"), (0.58, "はやめ")]

    var body: some View {
        WSection {
            VStack(alignment: .leading, spacing: WSpace.m) {
                WEyebrow("読み上げ")
                Picker("声", selection: Binding(get: { model.voiceID ?? voices.first?.identifier ?? "" }, set: {
                    model.voiceID = $0
                    model.speech.speak("3キロ。4分32秒。目標どおり。")
                })) {
                    ForEach(voices, id: \.identifier) { v in Text(SpeechService.label(v)).tag(v.identifier) }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .tint(WColor.ink)
                WSegmented(Self.rates, selection: Binding(get: {
                    Self.rates.min(by: { abs($0.0 - model.speechRate) < abs($1.0 - model.speechRate) })?.0 ?? 0.52
                }, set: {
                    model.speechRate = $0
                    model.speech.speak("3キロ。4分32秒。目標どおり。")
                }), accessibilityLabel: "速さ")
            }
        }
        .task {
            // 起動時に読んでおいた一覧を使う（まだなら少し待ってから読む）
            for _ in 0..<20 where voices.isEmpty {
                voices = SpeechService.cachedVoices ?? []
                if voices.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
            }
            if voices.isEmpty { voices = SpeechService.japaneseVoices() }
        }
    }
}

/// LLM：プロバイダー、APIキー、モデルID（走った後・走行中）、接続テスト
private struct LLMSection: View {
    @Bindable var model: AppModel
    @State private var keyInput = ""
    @State private var showKey = false
    @State private var storedKeyExists = false
    @State private var message: String?
    @State private var testing = false
    @State private var models: [LLMModel] = []
    @State private var modelInput = ""
    @State private var runModelInput = ""

    var body: some View {
        WSection {
            VStack(alignment: .leading, spacing: WSpace.m) {
                WEyebrow("LLM")
                WSegmented(LLMProvider.allCases.map { ($0, $0.label) }, selection: Binding(get: { model.llmSettings.provider }, set: {
                    model.llmSettings.provider = $0
                    load()
                }), accessibilityLabel: "プロバイダー")
                WField("APIキー") {
                    HStack {
                        Group {
                            if showKey { TextField(storedKeyExists ? "保存済み" : "", text: $keyInput) }
                            else { SecureField(storedKeyExists ? "保存済み" : "", text: $keyInput) }
                        }
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textContentType(.password)
                        Button { showKey.toggle() } label: { Image(systemName: showKey ? "eye.slash" : "eye") }
                            .accessibilityLabel(showKey ? "APIキーを隠す" : "APIキーを表示")
                            .frame(width: WSpace.tap, height: 30)
                    }
                }
                HStack(spacing: WSpace.s) {
                    Button("保存") { saveKey() }.buttonStyle(.wPrimary).disabled(keyInput.isEmpty)
                    Button("削除", role: .destructive) { deleteKey() }.buttonStyle(.wSecondary).disabled(!storedKeyExists)
                }
                WField("走った後") {
                    TextField("", text: $modelInput)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .onSubmit { model.llmSettings.modelIDs[model.llmSettings.provider] = modelInput }
                }
                WField("走行中") {
                    TextField("", text: $runModelInput)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .onSubmit { model.llmSettings.runModelIDs[model.llmSettings.provider] = runModelInput }
                }
                if !models.isEmpty {
                    modelPicker("走った後", selection: $modelInput) { model.llmSettings.modelIDs[model.llmSettings.provider] = $0 }
                    modelPicker("走行中", selection: $runModelInput) { model.llmSettings.runModelIDs[model.llmSettings.provider] = $0 }
                }
                Button { Task { await test() } } label: {
                    HStack { if testing { ProgressView() }; Text("接続テスト") }
                }
                .buttonStyle(.wSecondary)
                .disabled(testing || !storedKeyExists)
                if let message { WNotice(message, symbol: "info.circle") }
            }
        }
        .onAppear(perform: load)
        // タブは切り替えても消えないので、入力のたびに保存する
        .onChange(of: modelInput) { _, _ in commitModels() }
        .onChange(of: runModelInput) { _, _ in commitModels() }
    }

    private func modelPicker(_ title: String, selection: Binding<String>, onSet: @escaping (String) -> Void) -> some View {
        Picker(title, selection: Binding(get: { selection.wrappedValue }, set: { selection.wrappedValue = $0; onSet($0) })) {
            if !models.contains(where: { $0.id == selection.wrappedValue }) {
                Text(selection.wrappedValue.isEmpty ? "未選択" : selection.wrappedValue).tag(selection.wrappedValue)
            }
            ForEach(models) { Text($0.displayName ?? $0.id).tag($0.id) }
        }
        .tint(WColor.ink)
    }

    private func load() {
        let p = model.llmSettings.provider
        storedKeyExists = ((try? model.secrets.read(p.keychainKey)) ?? nil)?.isEmpty == false
        keyInput = ""
        modelInput = model.llmSettings.modelIDs[p] ?? ""
        runModelInput = model.llmSettings.runModelIDs[p] ?? ""
        models = []
        message = nil
    }

    private func commitModels() {
        let p = model.llmSettings.provider
        if model.llmSettings.modelIDs[p] != modelInput { model.llmSettings.modelIDs[p] = modelInput }
        if model.llmSettings.runModelIDs[p] != runModelInput { model.llmSettings.runModelIDs[p] = runModelInput }
    }

    private func saveKey() {
        do {
            try model.secrets.write(model.llmSettings.provider.keychainKey, value: keyInput.trimmingCharacters(in: .whitespacesAndNewlines))
            keyInput = ""
            storedKeyExists = true
            model.invalidateCoach()
            message = "保存しました"
        } catch { message = error.localizedDescription }
    }

    private func deleteKey() {
        do {
            try model.secrets.delete(model.llmSettings.provider.keychainKey)
            storedKeyExists = false
            model.invalidateCoach()
            message = "削除しました"
        } catch { message = error.localizedDescription }
    }

    private func test() async {
        testing = true
        defer { testing = false }
        commitModels()
        do {
            let client = try LLMFactory.client(for: model.llmSettings.provider, secrets: model.secrets)
            models = try await client.listModels()
            let missing = [modelInput, runModelInput].filter { id in !id.isEmpty && !models.contains { $0.id == id } }
            message = "OK（\(models.count)モデル）" + (missing.isEmpty ? "" : "・一覧にない：\(missing.joined(separator: "、"))")
        } catch {
            message = error.localizedDescription
        }
    }
}
