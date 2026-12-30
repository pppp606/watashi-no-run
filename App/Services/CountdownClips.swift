import AVFoundation
import Foundation
import RunCore
import SeriesShared

/// 開始前のカウントに使う声の一式。言うことは決まっているので、先に作って保存しておく
struct CountdownClips: Codable {
    var voiceID: String
    var rate: Float
    var madeAt: Date
    var intro: SpeechClip
    var warning: SpeechClip?
    /// 数字 → 声。0は「スタート。」
    var digits: [Int: SpeechClip]

    static let seconds = 10

    // MARK: 保存

    private static var url: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.appendingPathComponent("countdown.plist")
    }

    static func load() -> CountdownClips? {
        url.flatMap { try? Data(contentsOf: $0) }.flatMap { try? PropertyListDecoder().decode(CountdownClips.self, from: $0) }
    }

    func save() {
        guard let url = Self.url else { return }
        do {
            let e = PropertyListEncoder()
            e.outputFormat = .binary
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try e.encode(self).write(to: url, options: .atomic)
        } catch { SeriesLog.error("countdownSave", error) }
    }

    // MARK: 作る

    /// 数字は1つの文から切り分ける。きれいに分けられなければ作り直し、attempts 回で作れなければ nil
    @MainActor
    static func make(voice: AVSpeechSynthesisVoice, rate: Float, firstTimeout: TimeInterval, timeout: TimeInterval, idle: TimeInterval, attempts: Int) async -> CountdownClips? {
        let started = Date()
        let r = SpeechClipRenderer()
        let own = voice.identifier.hasPrefix("local.watashi.koe")
        var tries = 0
        func log(_ result: String) {
            SeriesLog.event("countdown_voice", ["result": .tag(of: result), "own": .bool(own),
                                                "tries": .int(tries), "sec": .num(Date().timeIntervalSince(started))])
        }
        guard let intro = await r.render(CountdownVoice.announcement, voice: voice, rate: rate, timeout: firstTimeout, idle: idle) else { log("noIntro"); return nil }
        var digits: [Int: SpeechClip] = [:]
        while tries < attempts, digits.isEmpty {
            tries += 1
            guard let all = await r.render(CountdownVoice.script(from: seconds), voice: voice, rate: rate, timeout: timeout, idle: idle),
                  let parts = CountdownVoice.split(all.samples, sampleRate: all.sampleRate, count: seconds + 1) else { continue }
            for (i, p) in parts.enumerated() { digits[seconds - i] = SpeechClip(samples: Array(all.samples[p]), sampleRate: all.sampleRate) }
        }
        // iOS の声は1語ずつでも読めるので、分けられなければ1つずつ作る（「私の声」の声は1語だと無音や途切れた声になる）
        if digits.isEmpty, !own {
            for n in 0...seconds {
                guard let c = await r.render(n == 0 ? "スタート。" : "\(n)", voice: voice, rate: rate, timeout: timeout, idle: idle),
                      n == 0 || c.seconds <= CountdownVoice.slot else { digits = [:]; break }
                digits[n] = c
            }
        }
        guard !digits.isEmpty else { log("noDigits"); return nil }
        let warning = await r.render(CountdownVoice.coachWarning, voice: voice, rate: rate, timeout: timeout, idle: idle)
        log("ok")
        return CountdownClips(voiceID: voice.identifier, rate: rate, madeAt: Date(), intro: intro, warning: warning, digits: digits)
    }
}
