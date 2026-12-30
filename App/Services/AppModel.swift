import Foundation
import SeriesShared
import Observation
import RunCore
import RunServices
import SwiftData

@MainActor @Observable
final class AppModel {
    let context: ModelContext
    /// API キーはシリーズ共有のキーチェーン（私のAPI が管理）から読む。前の版でこのアプリに保存したキーは共有の場所へ写す
    let secrets: SecretStore = SeriesSecretStore()
    let speech = SpeechService()

    var llmSettings: LLMSettings {
        didSet {
            llmSettings.save()
            invalidateCoach()
            if oldValue.provider != llmSettings.provider { checkCoach() }
        }
    }
    var voiceID: String? {
        didSet { UserDefaults.standard.set(voiceID, forKey: "voiceID"); speech.voiceID = voiceID; speech.prepareCountdown() }
    }
    /// 声の速さ（AVSpeechUtterance の rate）
    var speechRate: Float {
        didSet { UserDefaults.standard.set(speechRate, forKey: "speechRate"); speech.rate = speechRate; speech.prepareCountdown() }
    }

    private(set) var runs: [RunRecord] = []
    private(set) var goals: [GoalRecord] = []
    private(set) var session: RunSession?

    /// 走る前の文章と、そこから決まった読み上げ方
    var planText: String {
        didSet { UserDefaults.standard.set(planText, forKey: "planText") }
    }
    private(set) var preview: RunPolicy?
    private(set) var previewText: String?
    private(set) var previewing = false
    private(set) var previewError: String?
    /// 開始までの残り秒（カウントダウン中だけ）
    private(set) var countdown: Int?
    private var countdownTask: Task<Void, Never>?

    /// 今の文章をまだ送っていない（送信ボタンを押すと読み上げ方を決め直す）
    var planUnsent: Bool { previewText != planText.trimmingCharacters(in: .whitespacesAndNewlines) }

    init(context: ModelContext) {
        self.context = context
        self.llmSettings = LLMSettings.load()
        let d = UserDefaults.standard
        self.voiceID = d.string(forKey: "voiceID")
        self.speechRate = d.object(forKey: "speechRate") as? Float ?? 0.52
        self.planText = d.string(forKey: "planText") ?? ""
        speech.voiceID = voiceID
        speech.rate = speechRate
        closeUnfinished()
        reload()
        // LLM を呼ぶたびに、シリーズ共有の利用の記録へ書く（私のAPI が使用額を集計する）
        LLMUsageLog.shared.sink = { u in
            SeriesUsageLog.append(SeriesUsage(at: Date(), app: "私のラン", model: u.model, input: u.input,
                                              cacheRead: u.cachedInput, cacheWrite: u.cacheWrite, output: u.output))
            SeriesLog.event("llm_tokens", ["model": .tag(of: u.model), "in": .int(u.input), "cacheRead": .int(u.cachedInput),
                                           "cacheWrite": .int(u.cacheWrite), "out": .int(u.output)])
        }
        #if DEBUG
        // 開発用：シミュレータの起動時に環境変数で渡したキーをキーチェーンへ入れる（ソースや設定ファイルには置かない）
        for p in LLMProvider.allCases {
            let env = p == .openAI ? "DEV_OPENAI_API_KEY" : "DEV_ANTHROPIC_API_KEY"
            if let k = ProcessInfo.processInfo.environment[env], !k.isEmpty {
                do { try secrets.write(p.keychainKey, value: k) } catch { print("[キー] 保存できません:", error) }
            }
        }
        if ProcessInfo.processInfo.arguments.contains("-resetLandmarks") {
            for r in runs { r.landmarksData = Data() }
            persist("save")
        }
        #endif
        _ = coach
        SpeechService.preloadVoices()
    }

    /// 保存する。失敗したら利用状況のログに残す
    func persist(_ place: String) {
        do { try context.save() } catch { SeriesLog.error(place, error) }
    }

    func reload() {
        runs = (try? context.fetch(FetchDescriptor<RunRecord>(sortBy: [SortDescriptor(\.startedAt, order: .reverse)]))) ?? []
        goals = (try? context.fetch(FetchDescriptor<GoalRecord>(sortBy: [SortDescriptor(\.createdAt)]))) ?? []
    }

    /// 前回アプリが途中で終了したランは、保存済みの所までで終わったことにする
    private func closeUnfinished() {
        RunActivityController.endStale()
        let open = (try? context.fetch(FetchDescriptor<RunRecord>(predicate: #Predicate { !$0.finished }))) ?? []
        for r in open {
            r.finished = true
            r.endedAt = r.endedAt ?? r.startedAt.addingTimeInterval(r.seconds)
            if r.distance < 50 { context.delete(r) }
        }
        if !open.isEmpty { SeriesLog.event("run_recovered", ["count": .int(open.count)]) }
        persist("closeUnfinished")
    }

    // MARK: コーチ

    /// キーチェーンを読むのは、設定が変わったときと前面に来たときだけにする（画面を描くたびに読まない）
    @ObservationIgnored private var coachCache: Coach??
    /// コーチが使えるか（キーがあるか）。画面の表示切り替えに使う
    private(set) var hasCoach = false

    var coach: Coach? {
        if let c = coachCache { return c }
        var c: Coach?
        if let client = try? LLMFactory.client(for: llmSettings.provider, secrets: secrets) {
            c = Coach(client: client, model: llmSettings.currentModel, runModel: llmSettings.currentRunModel)
        }
        coachCache = .some(c)
        if hasCoach != (c != nil) { hasCoach = c != nil }
        return c
    }

    /// プロバイダー・モデルが変わったとき、キーが変わったかもしれないとき（前面に来たとき）に呼ぶ。走っている最中のランには影響しない
    func invalidateCoach() {
        coachCache = nil
        _ = coach
    }

    /// コーチが使えない理由（画面に出す文）。使える・まだ分からないときは nil
    private(set) var coachProblem: String?
    @ObservationIgnored private var coachCheck: Task<Void, Never>?
    @ObservationIgnored private var coachChecked = false

    /// 前面に来たとき：キーを読み直して使えるか確かめ、カウントの声を用意する。走っている最中は何もしない
    func becameActive() {
        invalidateCoach()
        guard session == nil, countdown == nil else { return }
        checkCoach()
        speech.prepareCountdown()
    }

    /// キーが使えるかを確かめる（モデルの一覧を取るだけで費用はかからない）
    func checkCoach() {
        coachChecked = true
        coachCheck?.cancel()
        let provider = llmSettings.provider, secrets = secrets
        coachCheck = Task {
            let started = Date()
            var problem: Error?
            do {
                let client = try LLMFactory.client(for: provider, secrets: secrets)
                if SeriesBudget.isOver() { throw LLMError.overBudget }
                _ = try await client.testConnection()
            } catch { problem = error }
            if Task.isCancelled { return }
            coachProblem = problem?.localizedDescription
            var f: [String: SeriesLogValue] = ["result": .tag(of: problem.map { SeriesLog.kind(of: $0) } ?? "ok"), "sec": .num(Date().timeIntervalSince(started))]
            if let r = (problem as? LLMError)?.rejectionReason { f["reason"] = .tag(of: r) }
            SeriesLog.event("coach_check", f)
            coachCheck = nil
        }
    }

    func background(excluding id: UUID? = nil, now: Date = Date()) -> CoachBackground {
        CoachBackground(goals: goals.map(\.goal),
                        history: runs.filter { $0.finished && $0.id != id && $0.distance >= 200 }.map(\.digest),
                        now: now)
    }

    // MARK: 天気

    /// 走り始めの天気（コーチに渡す）。30分は取り直さない
    private(set) var weather: String?
    @ObservationIgnored private var weatherAt: Date?

    func refreshWeather() async {
        if let at = weatherAt, Date().timeIntervalSince(at) < 1800 { return }
        guard let loc = LocationPermission.lastLocation else { return }
        do {
            weather = try await WeatherClient().current(latitude: loc.coordinate.latitude, longitude: loc.coordinate.longitude)
            weatherAt = Date()
        } catch {
            SeriesLog.error("weather", error)
        }
    }

    // MARK: 走る前

    /// 起動時：前回の文章から端末内で読み上げ方を作って薄く出す（送るまでは未送信の扱い）。
    /// 文章が空なら送るものがないので、送り済みの扱いにする（送信ボタンを押せる状態にしない）
    func showLocalPreview() {
        guard preview == nil else { return }
        let text = planText.trimmingCharacters(in: .whitespacesAndNewlines)
        preview = PolicyFallback.policy(from: text)
        if text.isEmpty { previewText = text }
    }

    /// 聞いている最中の読み上げ方（同じ文章で二重に LLM を呼ばないように）
    @ObservationIgnored private var previewTask: (text: String, task: Task<Void, Never>)?

    /// 文章から読み上げ方を決める（LLM、使えなければ端末内）。同じ文章で聞いている最中なら、その結果を待つ
    func refreshPreview() async {
        let text = planText.trimmingCharacters(in: .whitespacesAndNewlines)
        if let p = previewTask, p.text == text { await p.task.value; return }
        guard previewText != text || preview?.source != .llm else { return }
        let t = Task { await fetchPreview(text) }
        previewTask = (text, t)
        await t.value
        if previewTask?.text == text { previewTask = nil }
    }

    private func fetchPreview(_ text: String) async {
        previewText = text
        preview = PolicyFallback.policy(from: text)
        previewError = nil
        guard let coach else { previewError = "LLMなし"; SeriesLog.event("policy", ["source": "noLLM"]); return }
        previewing = true
        defer { previewing = false }
        await refreshWeather()
        do {
            let p = try await coach.policy(plan: text, background: background(), weather: weather, timeout: 25)
            // 待っている間に文章が変わっていたら捨てる
            if previewText == text { preview = p }
            coachProblem = nil
            SeriesLog.event("policy", ["source": "llm", "when": "before"])
        } catch {
            if let e = error as? LLMError, e.blocksCoach { coachProblem = e.localizedDescription }
            if previewText == text { previewError = "端末内" }
            SeriesLog.event("policy", ["source": "fallback", "when": "before"])
        }
    }

    /// 開始ボタン：「10秒でスタートします」のあと10秒数えて走り始める。数字は選んだ声で毎秒読み上げる（画面を見ずに構えられるように）
    func beginCountdown() {
        guard session == nil, countdown == nil else { return }
        SeriesLog.tap("start", ["planSent": .bool(!planUnsent), "planLen": .int(planText.count)])
        // 数えている10秒の間に読み上げ方を聞き始める（走り始めに開始の一言が間に合うように。費用は開始後に聞くのと同じ1回）
        if coach != nil { Task { await refreshPreview() } }
        if !coachChecked { checkCoach() }
        // 数えている間に画面を消しても止められず、そのまま走り始められるよう、前面にいるうちに測位を始める
        let warm = LocationService()
        warm.start()
        warmLocation = warm
        countdown = CountdownClips.seconds
        countdownTask = Task { @MainActor in
            // 開いてすぐ押したときは、キーの確認を少しだけ待つ
            let limit = Date().addingTimeInterval(2)
            while coachCheck != nil, Date() < limit, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(50)) }
            if Task.isCancelled { return }
            await speech.countDown(warnCoach: coachProblem != nil, onCount: { countdown = $0 }, onZero: {
                countdown = nil
                countdownTask = nil
                startRun(announced: true)
            })
        }
    }

    /// 数えている間に始めた測位（走り始めたらランに渡す）
    @ObservationIgnored private var warmLocation: LocationService?

    func cancelCountdown() {
        warmLocation?.stop()
        warmLocation = nil
        SeriesLog.tap("countdown_cancel", ["left": .int(countdown ?? 0)])
        countdownTask?.cancel()
        countdownTask = nil
        countdown = nil
        speech.stopAll()
    }

    /// announced：カウントの終わりに「スタート。」と言ったので、開始を言い直さない
    func startRun(announced: Bool = false) {
        guard session == nil else { return }
        let text = planText.trimmingCharacters(in: .whitespacesAndNewlines)
        let ready = previewText == text ? preview : nil
        let policy = ready ?? PolicyFallback.policy(from: text)
        // カウントダウン中に聞き始めたものがまだ届いていなければ、走り始めてからその結果を使う（もう一度は呼ばない）
        var pending: (@MainActor () async -> RunPolicy?)?
        if ready?.source != .llm, let p = previewTask, p.text == text {
            pending = { [weak self] in
                await p.task.value
                guard let self, self.previewText == text, self.preview?.source == .llm else { return nil }
                return self.preview
            }
        }
        SeriesLog.event("run_start", ["policyReady": .bool(ready?.source == .llm), "pending": .bool(pending != nil), "hasCoach": .bool(coach != nil)])
        let s = RunSession(plan: text, policy: policy, policyIsFinal: ready?.source == .llm, coach: coach,
                           background: background(), speech: speech, context: context, location: warmLocation, pendingPolicy: pending)
        warmLocation = nil
        s.weather = weather
        session = s
        s.start(announced: announced)
        if weather == nil { Task { await refreshWeather(); s.weather = weather } }
    }

    func finishRun() {
        guard let s = session else { return }
        s.finish()
        // 記録になった時点で目印を選んで保存しておく（開いたときに待たせない）
        let record = s.record
        if record.finished, record.modelContext != nil {
            Task { _ = await LandmarkService.landmarks(for: record, coach: coach) { [context] in try? context.save() } }
        }
        session = nil
        planText = ""
        previewText = nil
        preview = nil
        reload()
    }

    func delete(_ run: RunRecord) {
        SeriesLog.tap("run_delete")
        context.delete(run)
        persist("save")
        reload()
    }

    // MARK: 目標

    @discardableResult
    func addGoal(_ text: String) -> GoalRecord {
        SeriesLog.tap("goal_add")
        let g = GoalRecord(text: text)
        context.insert(g)
        persist("save")
        reload()
        return g
    }

    func saveGoals() {
        persist("save")
        reload()
    }

    func complete(_ goal: GoalRecord, result: String, at date: Date = Date()) {
        SeriesLog.tap("goal_complete")
        goal.status = .done
        goal.completedAt = date
        goal.result = result
        saveGoals()
    }

    func delete(_ goal: GoalRecord) {
        SeriesLog.tap("goal_delete")
        context.delete(goal)
        saveGoals()
    }

    var activeGoals: [GoalRecord] { goals.filter { $0.status == .active } }
    var doneGoals: [GoalRecord] {
        goals.filter { $0.status == .done }.sorted { ($0.completedAt ?? $0.createdAt) > ($1.completedAt ?? $1.createdAt) }
    }

    // MARK: チャット

    func review(for r: RunRecord) -> RunReview {
        RunReview(date: r.startedAt, plan: r.plan, policySummary: r.policy.summary, distance: r.distance, seconds: r.seconds,
                  splits: r.splits, averageCadence: r.averageCadence,
                  spoken: r.spoken.map { "\(RunFormat.km($0.d))km \($0.kind.label)：\($0.text)" }, note: r.note,
                  terrain: r.policy.terrain, stops: r.stops)
    }

    /// コーチに返事をもらう。chat が空なら最初の質問
    func askCoach(about r: RunRecord) async throws -> CoachChatReply? {
        guard let coach else { return nil }
        let msgs = r.chat.map { LLMMessage($0.role == .user ? .user : .assistant, $0.text) }
        let reply = try await coach.chat(review: review(for: r), chat: msgs, background: background(excluding: r.id))
        var c = r.chat
        c.append(ChatEntry(role: .assistant, text: reply.reply, at: Date()))
        r.chat = c
        if !reply.note.isEmpty { r.note = reply.note }
        persist("save")
        return reply
    }

    func appendUserMessage(_ text: String, to r: RunRecord) {
        var c = r.chat
        c.append(ChatEntry(role: .user, text: text, at: Date()))
        r.chat = c
        persist("save")
    }
}
