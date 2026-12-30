import CoreLocation
import Foundation
import Observation
import RunCore
import RunServices
import SeriesShared
import SwiftData

/// 1回のランの最中。測位 → きっかけの判定（端末内）→ 数値の読み上げ → コーチの一言（LLM、届いたら）
@MainActor @Observable
final class RunSession {
    let record: RunRecord
    let plan: String
    private(set) var tracker: RunTracker
    private(set) var policy: RunPolicy
    private(set) var spoken: [SpokenEntry] = []
    private(set) var isPaused = false
    private(set) var isFinished = false
    private(set) var gpsWeak = false

    @ObservationIgnored private var engine: CueEngine
    @ObservationIgnored private var announcer = Announcer()
    @ObservationIgnored private let location: LocationService
    @ObservationIgnored private let cadence = CadenceService()
    @ObservationIgnored private let altitude = AltitudeService()
    @ObservationIgnored private let speech: SpeechService
    @ObservationIgnored private let coach: Coach?
    @ObservationIgnored private let background: CoachBackground
    @ObservationIgnored private let context: ModelContext
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private let lockScreen = RunActivityController()
    /// 走り始めの天気（コーチに渡す）
    @ObservationIgnored var weather: String?
    /// いま走っている地区の名前（1kmごとに逆ジオコーディングで取り直す。コーチに渡す）
    @ObservationIgnored private var area: String?
    @ObservationIgnored private var areaCheckedAt: Double = -1000
    @ObservationIgnored private var lastSave = Date()
    @ObservationIgnored private var commentInFlight = false
    /// 走り始めてから LLM の読み上げ方が届くのを待っている
    @ObservationIgnored private var awaitingPolicy = false
    /// 走る前に聞き始めて、まだ届いていない読み上げ方
    @ObservationIgnored private var pendingPolicy: (@MainActor () async -> RunPolicy?)?

    /// 一言が届くまで待つ上限（これを過ぎたら捨てる）
    static let commentDeadline: TimeInterval = 30

    init(plan: String, policy: RunPolicy, policyIsFinal: Bool, coach: Coach?, background: CoachBackground,
         speech: SpeechService, context: ModelContext, location: LocationService? = nil, pendingPolicy: (@MainActor () async -> RunPolicy?)? = nil, now: Date = Date()) {
        self.pendingPolicy = pendingPolicy
        self.location = location ?? LocationService()
        self.plan = plan
        self.policy = policy
        self.coach = coach
        self.background = background
        self.speech = speech
        self.context = context
        self.tracker = RunTracker(startedAt: now)
        self.engine = CueEngine(policy: policy)
        self.record = RunRecord(startedAt: now, plan: plan, policy: policy)
        self.awaitingPolicy = !policyIsFinal && coach != nil
        context.insert(record)
        do { try context.save() } catch { SeriesLog.error("runSave", error) }
    }

    // MARK: 開始・一時停止・終了

    func start(announced: Bool = false) {
        location.onSample = { [weak self] s in self?.handle(sample: s) }
        cadence.onCadence = { [weak self] spm in self?.handleCadence(spm) }
        altitude.onAltitude = { [weak self] m in self?.handleAltitude(m) }
        location.start()
        lockScreen.start(now: tracker.startedAt)
        altitude.start()
        cadence.start(from: tracker.startedAt)
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        let opening = policy.openingLine
        let line = awaitingPolicy ? "" : opening
        say("開始。" + line, kind: .start, coach: !line.isEmpty, aloud: announced ? line : nil)
        if awaitingPolicy, let pendingPolicy {
            // カウントダウン中に聞き始めたものを待つ
            Task { self.applyStartPolicy(await pendingPolicy()) }
        } else if awaitingPolicy, let coach {
            // 走る前に決まらなかったときは、走り始めてから決める。届くまでは端末内の読み上げ方
            let bg = background, plan = plan
            Task {
                let p = try? await coach.policy(plan: plan, background: bg, timeout: 20)
                await MainActor.run { self.applyStartPolicy(p) }
            }
        }
    }

    private func applyStartPolicy(_ p: RunPolicy?) {
        awaitingPolicy = false
        SeriesLog.event("policy", ["source": p == nil ? "fallback" : "llm", "when": "afterStart", "sec": .num(Date().timeIntervalSince(tracker.startedAt))])
        guard let p, !isFinished else { return }
        setPolicy(p)
        if !p.openingLine.isEmpty { say(p.openingLine, kind: .start, coach: true) }
    }

    func pause() {
        guard !isPaused, !isFinished else { return }
        tracker.pause(at: Date())
        isPaused = true
        SeriesLog.tap("run_pause", ["m": .int(Int(tracker.distance))])
        updateLockScreen(force: true)
        speech.speak("一時停止。")
        save()
    }

    func resume() {
        guard isPaused, !isFinished else { return }
        tracker.resume(at: Date())
        isPaused = false
        SeriesLog.tap("run_resume")
        updateLockScreen(force: true)
        speech.speak("再開。")
    }

    /// 終了。数値のまとめを読み上げ、コーチのまとめが届けば続ける
    func finish() {
        guard !isFinished else { return }
        let now = Date()
        if isPaused { tracker.resume(at: now) }
        isFinished = true
        timer?.invalidate()
        location.stop()
        cadence.stop()
        altitude.stop()
        lockScreen.end()
        let cue = Cue(kind: .finish, distance: tracker.distance, elapsed: tracker.elapsed(at: now))
        say(announcer.text(for: cue, policy: policy, tracker: tracker), kind: .finish, coach: false)
        record.endedAt = now
        record.finished = true
        SeriesLog.event("run_finish", ["m": .int(Int(tracker.distance)), "sec": .int(Int(tracker.elapsed(at: now))),
                                       "cues": .int(spoken.count), "coach": .int(spoken.filter(\.coach).count),
                                       "gpsWeak": .int(spoken.filter { $0.kind == .gpsWeak }.count), "terrain": .tag(of: policy.terrain?.rawValue ?? "unknown")])
        save(now: now)
        if let coach, tracker.distance >= 200 {
            let live = liveText(cue: cue, now: now)
            let bg = background
            Task {
                if let s = try? await coach.finish(live: live, background: bg), !s.isEmpty {
                    await MainActor.run {
                        self.say(s, kind: .finish, coach: true)
                        self.save()
                    }
                }
            }
        }
    }

    // MARK: 測位・時間

    private func handle(sample: LocationSample) {
        guard !isFinished else { return }
        tracker.add(sample)
        refreshArea(sample)
        evaluate(now: sample.timestamp)
    }

    private func refreshArea(_ sample: LocationSample) {
        guard sample.horizontalAccuracy > 0, sample.horizontalAccuracy < 50, tracker.distance - areaCheckedAt >= 1000 else { return }
        areaCheckedAt = tracker.distance
        let loc = CLLocation(latitude: sample.latitude, longitude: sample.longitude)
        Task {
            guard let p = try? await CLGeocoder().reverseGeocodeLocation(loc, preferredLocale: Locale(identifier: "ja_JP")).first else { return }
            let parts = [p.locality, p.subLocality].compactMap { $0 } + (p.areasOfInterest?.prefix(1).map { $0 } ?? [])
            await MainActor.run { if !parts.isEmpty { self.area = parts.joined(separator: " ") } }
        }
    }

    private func handleAltitude(_ m: Double) {
        guard !isFinished else { return }
        tracker.addAltitude(m)
    }

    private func handleCadence(_ spm: Double) {
        guard !isFinished else { return }
        tracker.addCadence(spm, at: Date())
    }

    private func updateLockScreen(force: Bool = false) {
        let now = Date()
        lockScreen.update(distance: tracker.distance, moving: tracker.elapsed(at: now), paused: isPaused, now: now, force: force)
    }

    private func tick() {
        guard !isFinished else { return }
        evaluate(now: Date())
        updateLockScreen()
        if Date().timeIntervalSince(lastSave) >= 60 { save() }
    }

    private func evaluate(now: Date) {
        guard !isPaused else { return }
        gpsWeak = tracker.isGPSWeak(at: now)
        if engine.baselinePace == nil, tracker.distance >= 3000 {
            engine.baselinePace = tracker.runningPace(from: 1000, to: 3000)
        }
        let snap = RunSnapshot(elapsed: tracker.elapsed(at: now), distance: tracker.distance, recentPace: tracker.recentPace(), gpsWeak: gpsWeak,
                               grade: tracker.recentGrade())
        let cues = engine.update(snap)
        // 同時に複数あれば、ペースに関するものを優先して1つにまとめる
        guard let cue = cues.first(where: { [.tooFast, .tooSlow, .fading].contains($0.kind) }) ?? cues.last else { return }
        for other in cues where other.kind == .gpsWeak || other.kind == .gpsRecovered {
            if other.kind != cue.kind { say(announcer.text(for: other, policy: policy, tracker: tracker), kind: other.kind, coach: false) }
        }
        say(announcer.text(for: cue, policy: policy, tracker: tracker), kind: cue.kind, coach: false)
        requestComment(for: cue, now: now)
    }

    // MARK: コーチ

    private func requestComment(for cue: Cue, now: Date) {
        guard let coach, !commentInFlight, cue.kind != .gpsWeak, cue.kind != .gpsRecovered else { return }
        commentInFlight = true
        let live = liveText(cue: cue, now: now)
        let bg = background
        let asked = Date()
        Task {
            let c = try? await coach.comment(live: live, background: bg, timeout: Self.commentDeadline)
            await MainActor.run {
                self.commentInFlight = false
                let late = Date().timeIntervalSince(asked) > Self.commentDeadline + 1
                // コーチの一言の行方：話した・言うことなし・遅れて捨てた・失敗・終了後
                let outcome = c == nil ? "failed" : self.isFinished ? "afterFinish" : late ? "late" : c!.say.isEmpty ? "silent" : "spoken"
                SeriesLog.event("coach_comment", ["cue": .tag(of: cue.kind.rawValue), "outcome": .tag(of: outcome),
                                                  "sec": .num(Date().timeIntervalSince(asked)), "policyUpdate": .bool(c?.policyUpdate != nil)])
                guard let c, !self.isFinished, !late else { return }
                if !c.say.isEmpty { self.say(c.say, kind: cue.kind, coach: true) }
                if let p = c.policyUpdate { self.setPolicy(self.policy.acceptingUpdate(p)) }
            }
        }
    }

    private func liveText(cue: Cue?, now: Date) -> String {
        CoachContext.live(tracker: tracker, now: now, cue: cue, policy: policy, plan: plan,
                          spoken: spoken.map { "\(RunFormat.km($0.d))km \($0.kind.label)：\($0.text)" }, weather: weather, area: area)
    }

    private func setPolicy(_ p: RunPolicy) {
        let now = Date()
        var np = p
        if np.openingLine.isEmpty { np.openingLine = policy.openingLine }
        policy = np
        engine.setPolicy(np, at: RunSnapshot(elapsed: tracker.elapsed(at: now), distance: tracker.distance, recentPace: tracker.recentPace(), gpsWeak: gpsWeak, grade: tracker.recentGrade()))
        record.policy = np
    }

    /// aloud：記録に残す文と、声に出す文が違うとき
    private func say(_ text: String, kind: CueKind, coach: Bool, aloud: String? = nil) {
        speech.speak(aloud ?? text)
        let now = Date()
        spoken.append(SpokenEntry(t: tracker.elapsed(at: now), d: tracker.distance, kind: kind, text: text, coach: coach))
    }

    // MARK: 保存

    private func save(now: Date = Date()) {
        lastSave = now
        record.distance = tracker.distance
        record.seconds = isFinished ? (tracker.track.last?.t ?? tracker.elapsed(at: now)) : tracker.elapsed(at: now)
        record.track = tracker.track
        record.splits = tracker.splitsIncludingPartial(at: now)
        record.cadence = tracker.cadence
        record.spoken = spoken
        do { try context.save() } catch { SeriesLog.error("runSave", error) }
    }
}
