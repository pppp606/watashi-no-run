import AVFoundation
import Foundation
import RunCore
import SeriesShared

/// iOS の声で読み上げる。他のアプリの音楽は止めず、読み上げる間だけ音量を下げる
@MainActor
final class SpeechService: NSObject, AVSpeechSynthesizerDelegate {
    private let synth = AVSpeechSynthesizer()
    private var pending = 0
    private var deactivateTask: Task<Void, Never>?
    var voiceID: String?
    /// AVSpeechUtterance の rate（0.0–1.0、既定 0.5）
    var rate: Float = AVSpeechUtteranceDefaultSpeechRate

    override init() {
        super.init()
        synth.delegate = self
    }

    var isSpeaking: Bool { pending > 0 }

    func speak(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        activate()
        let u = AVSpeechUtterance(string: t)
        u.voice = voice
        // 先に作った音声（「スタート。」）が鳴り終わってから話す
        u.preUtteranceDelay = max(0, clipEnd.timeIntervalSinceNow)
        u.rate = rate
        u.postUtteranceDelay = 0.15
        pending += 1
        synth.speak(u)
    }

    func stopAll() {
        synth.stopSpeaking(at: .immediate)
        clipPlayer?.stop()
        clipEnd = .distantPast
    }

    private var voice: AVSpeechSynthesisVoice? {
        voiceID.flatMap { id in Self.voicesCache?.first { $0.identifier == id } ?? AVSpeechSynthesisVoice(identifier: id) } ?? Self.bestVoice()
    }

    private func activate() {
        deactivateTask?.cancel()
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .voicePrompt, options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
        try? session.setActive(true)
    }

    // MARK: カウントダウン

    private var clipPlayer: AVAudioPlayer?
    private var clipEnd = Date.distantPast
    private var clips: CountdownClips?
    private var preparing: (key: String, task: Task<CountdownClips?, Never>)?
    private var counting = false
    private var waitingVoices = false

    private func key(_ v: AVSpeechSynthesisVoice) -> String { "\(v.identifier)|\(rate)" }
    private func matching(_ v: AVSpeechSynthesisVoice) -> CountdownClips? {
        if clips == nil { clips = CountdownClips.load() }
        return clips.flatMap { $0.voiceID == v.identifier && $0.rate == rate ? $0 : nil }
    }

    /// カウントの声を先に作っておく（開いたとき・声や速さを変えたとき）。1日たったものは作り直す（「私の声」で話し方を変えたときのため）
    func prepareCountdown() {
        // 声の一覧は時間がかかるので、裏で読み終わるのを待つ（画面を止めない）
        guard Self.voicesCache != nil else {
            if waitingVoices { return }
            waitingVoices = true
            Task { @MainActor in
                let limit = Date().addingTimeInterval(60)
                while Self.voicesCache == nil, Date() < limit { try? await Task.sleep(for: .milliseconds(100)) }
                waitingVoices = false
                if Self.voicesCache != nil { prepareCountdown() }
            }
            return
        }
        guard !counting, let voice else { return }
        if let c = matching(voice), Date().timeIntervalSince(c.madeAt) < 86_400 { return }
        let k = key(voice), rate = rate
        if preparing?.key == k { return }
        let previous = preparing?.task
        preparing = (k, Task { @MainActor in
            // 速さを続けて変えている間は待つ。前の分が終わってから作る
            try? await Task.sleep(for: .milliseconds(600))
            _ = await previous?.value
            guard self.preparing?.key == k else { return nil }
            // 「私の声」の声は、しばらく使っていないと最初の1回に十数秒かかることがある
            let made = await CountdownClips.make(voice: voice, rate: rate, firstTimeout: 45, timeout: 30, idle: 1, attempts: 3)
            if let made { self.clips = made; made.save() }
            if self.preparing?.key == k { self.preparing = nil }
            return made
        })
    }

    /// 使うカウントの声：作ってあるもの → 作っている最中のもの（少し待つ） → iOS の声
    private func countdownClips() async -> (clips: CountdownClips?, source: String) {
        if let voice {
            if let c = matching(voice) { return (c, "saved") }
            if preparing?.key != key(voice) { prepareCountdown() }
            let limit = Date().addingTimeInterval(8)
            while preparing?.key == key(voice), Date() < limit, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(50)) }
            if let c = matching(voice) { return (c, "waited") }
        }
        guard !Task.isCancelled, let ios = AVSpeechSynthesisVoice(language: "ja-JP") else { return (nil, "tick") }
        let c = await CountdownClips.make(voice: ios, rate: rate, firstTimeout: 3, timeout: 3, idle: 0.3, attempts: 1)
        return (c, c == nil ? "tick" : "ios")
    }

    /// 案内のあと10秒数える。案内から「スタート。」までを1本の音で鳴らす。onCount は画面の数字を変える時に、onZero は0になった時に呼ぶ。
    /// 声が用意できなければ短い音で数える。warnCoach なら、案内の前にコーチが使えないことを言う
    func countDown(warnCoach: Bool, onCount: (Int) -> Void, onZero: () -> Void) async {
        let seconds = CountdownClips.seconds
        // 数えている間は音量を下げたままにする
        activate()
        pending += 1
        defer { finished() }
        onCount(seconds)
        let (c, source) = await countdownClips()
        if Task.isCancelled { return }
        counting = true
        defer { counting = false }
        let rate = c?.intro.sampleRate ?? SpeechClip.tick.sampleRate
        func at(_ clip: SpeechClip) -> [Float] { CountdownVoice.resample(clip.samples, from: clip.sampleRate, to: rate) }
        let lead = [warnCoach ? c?.warning : nil, c?.intro].compactMap { $0 }.map(at)
        let digits = Dictionary(uniqueKeysWithValues: (0...seconds).map { ($0, at(c?.digits[$0] ?? .tick)) })
        let line = CountdownVoice.timeline(lead: lead, digits: digits, from: seconds, sampleRate: rate)
        let clock = ContinuousClock(), start = clock.now + .seconds(line.countStart)
        let playing = play(SpeechClip(samples: line.samples, sampleRate: rate))
        SeriesLog.event("countdown", ["source": .tag(of: source), "playing": .bool(playing), "warned": .bool(warnCoach && c?.warning != nil)])
        for n in stride(from: seconds, through: 0, by: -1) {
            try? await clock.sleep(until: start + .seconds(seconds - n), tolerance: .milliseconds(5))
            if Task.isCancelled { return }
            if n > 0 { onCount(n) }
        }
        SeriesLog.event("countdown_end", ["lateSec": .num(start.duration(to: clock.now) / .seconds(1) - Double(seconds))])
        onZero()
    }

    @discardableResult
    private func play(_ clip: SpeechClip) -> Bool {
        clipPlayer?.stop()
        clipPlayer = try? AVAudioPlayer(data: clip.wav)
        clipEnd = Date().addingTimeInterval(clip.seconds)
        return clipPlayer?.play() ?? false
    }

    private func finished() {
        pending = max(0, pending - 1)
        guard pending == 0 else { return }
        // 続けて話すことがあるかもしれないので少し待ってから音量を戻す
        deactivateTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, self.pending == 0 else { return }
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.finished() }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in self.finished() }
    }

    // MARK: 声

    /// 端末に入っている日本語の声（品質の高い順）
    static func japaneseVoices() -> [AVSpeechSynthesisVoice] {
        if let c = voicesCache { return c }
        let v = AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language == "ja-JP" }
            .sorted { a, b in
                a.quality.rawValue != b.quality.rawValue ? a.quality.rawValue > b.quality.rawValue : a.name < b.name
            }
        voicesCache = v
        return v
    }

    /// 声の一覧は取得に時間がかかるので、起動時に一度だけ読んで覚えておく
    private static var voicesCache: [AVSpeechSynthesisVoice]?
    static var cachedVoices: [AVSpeechSynthesisVoice]? { voicesCache }

    static func preloadVoices() {
        Task.detached(priority: .utility) {
            nonisolated(unsafe) let v = AVSpeechSynthesisVoice.speechVoices()
                .filter { $0.language == "ja-JP" }
                .sorted { a, b in
                    a.quality.rawValue != b.quality.rawValue ? a.quality.rawValue > b.quality.rawValue : a.name < b.name
                }
            await MainActor.run { if voicesCache == nil { voicesCache = v } }
        }
    }

    static func bestVoice() -> AVSpeechSynthesisVoice? {
        japaneseVoices().first ?? AVSpeechSynthesisVoice(language: "ja-JP")
    }

    static func label(_ v: AVSpeechSynthesisVoice) -> String {
        let q: String
        switch v.quality {
        case .premium: q = "プレミアム"
        case .enhanced: q = "高品質"
        default: q = "標準"
        }
        var name = v.name.trimmingCharacters(in: .whitespaces)
        // 名前が空・記号だけの声は識別子から名前を取る（例：…gryphon-neural_O-Ren_ja-JP_premium → O-Ren）
        if name.count < 2 || name == "-" {
            let last = v.identifier.components(separatedBy: ".").last ?? v.identifier
            let parts = last.components(separatedBy: "_")
            name = parts.count >= 3 ? parts[1] : last
        }
        return "\(name)（\(q)）"
    }
}
