import AVFoundation
import Foundation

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
        deactivateTask?.cancel()
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .voicePrompt, options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
        try? session.setActive(true)
        let u = AVSpeechUtterance(string: t)
        u.voice = voiceID.flatMap(AVSpeechSynthesisVoice.init(identifier:)) ?? Self.bestVoice()
        u.rate = rate
        u.postUtteranceDelay = 0.15
        pending += 1
        synth.speak(u)
    }

    func stopAll() {
        synth.stopSpeaking(at: .immediate)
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
