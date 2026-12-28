import AVFoundation
import Foundation
import RunCore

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
        renderer.stop()
        clipPlayer?.stop()
        clipEnd = .distantPast
    }

    private var voice: AVSpeechSynthesisVoice? {
        voiceID.flatMap(AVSpeechSynthesisVoice.init(identifier:)) ?? Self.bestVoice()
    }

    private func activate() {
        deactivateTask?.cancel()
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .voicePrompt, options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
        try? session.setActive(true)
    }

    // MARK: カウントダウン

    private let renderer = SpeechClipRenderer()
    private var clipPlayer: AVAudioPlayer?
    private var clipEnd = Date.distantPast

    /// 10秒前の案内を話しながら数字の声を作り、1秒ごとに鳴らす。onCount は画面の数字を変える時に、onZero は0になった時に呼ぶ。
    /// 案内と数字は選んだ声で作る。声の準備に時間がかかりすぎるときは iOS の声に替え、それも作れなければ短い音で数える
    func countDown(from seconds: Int, onCount: (Int) -> Void, onZero: () -> Void) async {
        // 数えている間は音量を下げたままにする
        activate()
        pending += 1
        defer { finished() }
        onCount(seconds)
        var voice = self.voice
        var intro = await renderer.render(CountdownVoice.announcement, voice: voice, rate: rate, timeout: 6)
        if Task.isCancelled { return }
        if intro == nil {
            voice = AVSpeechSynthesisVoice(language: "ja-JP")
            intro = await renderer.render(CountdownVoice.announcement, voice: voice, rate: rate, timeout: 3)
            if Task.isCancelled { return }
        }
        if let intro { play(intro) }
        // 案内のあとに待たせすぎない。間に合わなければ短い音で数える
        let limit = Date().addingTimeInterval(intro.map { max(6, $0.seconds + 3) } ?? 0)
        let clips = await countClips(from: seconds, voice: voice, until: limit)
        if Task.isCancelled { return }
        try? await Task.sleep(for: .seconds(max(0, clipEnd.timeIntervalSinceNow) + 0.3))
        if Task.isCancelled { return }
        let clock = ContinuousClock(), start = clock.now
        for n in stride(from: seconds, through: 1, by: -1) {
            onCount(n)
            play(clips[n] ?? .tick)
            try? await clock.sleep(until: start + .seconds(seconds - n + 1), tolerance: .milliseconds(5))
            if Task.isCancelled { return }
        }
        play(clips[0] ?? .tick)
        onZero()
    }

    /// 数字ごとの声。0は「スタート。」。全部をきれいに分けられなければ最後の3つだけにする
    private func countClips(from seconds: Int, voice: AVSpeechSynthesisVoice?, until limit: Date) async -> [Int: SpeechClip] {
        for first in Set([seconds, min(3, seconds)]).sorted(by: >) {
            let left = limit.timeIntervalSinceNow
            guard left > 0, let all = await renderer.render(CountdownVoice.script(from: first), voice: voice, rate: rate, timeout: left) else { return [:] }
            if Task.isCancelled { return [:] }
            if let parts = CountdownVoice.split(all.samples, sampleRate: all.sampleRate, count: first + 1) {
                return Dictionary(uniqueKeysWithValues: parts.enumerated().map {
                    (first - $0.offset, SpeechClip(samples: Array(all.samples[$0.element]), sampleRate: all.sampleRate))
                })
            }
        }
        return [:]
    }

    private func play(_ clip: SpeechClip) {
        clipPlayer?.stop()
        clipPlayer = try? AVAudioPlayer(data: clip.wav)
        clipPlayer?.play()
        clipEnd = Date().addingTimeInterval(clip.seconds)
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
