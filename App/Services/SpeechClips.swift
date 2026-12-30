import AVFoundation
import Foundation
import RunCore

/// 先に作っておく短い音声（前後の無音は除く）
struct SpeechClip: Codable {
    let samples: [Float]
    let sampleRate: Double
    var seconds: TimeInterval { Double(samples.count) / sampleRate }

    /// 16ビット・モノラルの WAV
    var wav: Data {
        var d = Data()
        func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { d.append(contentsOf: $0) } }
        let bytes = samples.count * 2, rate = Int(sampleRate)
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 + bytes); d.append(contentsOf: Array("WAVEfmt ".utf8))
        u32(16); u16(1); u16(1); u32(rate); u32(rate * 2); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(bytes)
        for s in samples { withUnsafeBytes(of: Int16(max(-1, min(1, s)) * 32767).littleEndian) { d.append(contentsOf: $0) } }
        return d
    }

    /// 声の代わりに鳴らす短い音
    static let tick: SpeechClip = {
        let rate = 48_000.0, count = Int(rate * 0.07)
        return SpeechClip(samples: (0..<count).map { i in
            let fade = min(1, Float(min(i, count - 1 - i)) / Float(rate * 0.008))
            return 0.25 * fade * sinf(2 * .pi * 880 * Float(i) / Float(rate))
        }, sampleRate: rate)
    }()
}

/// 選んだ声を鳴らさずに音声データとして受け取る
@MainActor
final class SpeechClipRenderer: NSObject, AVSpeechSynthesizerDelegate {
    private let synth = AVSpeechSynthesizer()
    private var job: (utterance: ObjectIdentifier, job: Job)?

    override init() {
        super.init()
        synth.delegate = self
    }

    private final class Job: @unchecked Sendable {
        private let lock = NSLock()
        private var samples: [Float] = []
        private var rate = 0.0
        private var continuation: CheckedContinuation<SpeechClip?, Never>?
        private var last: Date?
        private let idle: TimeInterval
        init(_ c: CheckedContinuation<SpeechClip?, Never>, idle: TimeInterval) { continuation = c; self.idle = idle }

        /// 音が届いたあと、続きが来なくなった
        var isIdle: Bool { lock.withLock { last.map { Date().timeIntervalSince($0) > idle } ?? false } }

        /// 空のバッファは終わりの合図。ただし「私の声」の声では来ないことがあるので、ほかの方法でも終わりを見る
        func receive(_ buffer: AVAudioBuffer) {
            guard let b = buffer as? AVAudioPCMBuffer, b.frameLength > 0 else { finish(); return }
            let n = Int(b.frameLength), step = b.stride
            var part: [Float] = []
            if let p = b.floatChannelData { part = (0..<n).map { p[0][$0 * step] } }
            else if let p = b.int16ChannelData { part = (0..<n).map { Float(p[0][$0 * step]) / 32768 } }
            else if let p = b.int32ChannelData { part = (0..<n).map { Float(p[0][$0 * step]) / 2_147_483_648 } }
            lock.withLock { samples += part; rate = b.format.sampleRate; last = Date() }
        }
        func finish(failed: Bool = false) {
            let (c, clip): (CheckedContinuation<SpeechClip?, Never>?, SpeechClip?) = lock.withLock {
                let c = continuation
                continuation = nil
                let range = failed || rate == 0 ? 0..<0 : CountdownVoice.voiced(samples, sampleRate: rate)
                return (c, range.isEmpty ? nil : SpeechClip(samples: Array(samples[range]), sampleRate: rate))
            }
            c?.resume(returning: clip)
        }
    }

    /// 時間内に作れなければ nil。idle は、続きが来なくなってから終わりと見なすまでの時間
    func render(_ text: String, voice: AVSpeechSynthesisVoice?, rate: Float, timeout: TimeInterval, idle: TimeInterval = 0.15) async -> SpeechClip? {
        let u = AVSpeechUtterance(string: text)
        u.voice = voice
        u.rate = rate
        var watchdog: Task<Void, Never>?
        let clip: SpeechClip? = await withCheckedContinuation { c in
            let job = Job(c, idle: idle)
            self.job = (ObjectIdentifier(u), job)
            watchdog = Task { @MainActor in
                let limit = Date().addingTimeInterval(timeout)
                while !job.isIdle, Date() < limit {
                    try? await Task.sleep(for: .milliseconds(20))
                    if Task.isCancelled { return }
                }
                job.finish(failed: !job.isIdle)
                // 次の声を待たせないよう、終わっていない扱いの読み上げを止める
                self.synth.stopSpeaking(at: .immediate)
            }
            synth.write(u) { job.receive($0) }
        }
        watchdog?.cancel()
        return clip
    }

    func stop() { synth.stopSpeaking(at: .immediate) }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        ended(ObjectIdentifier(utterance), failed: false)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        ended(ObjectIdentifier(utterance), failed: true)
    }

    /// 前の声の遅れた知らせで、いま作っている声を終わらせない
    nonisolated private func ended(_ id: ObjectIdentifier, failed: Bool) {
        Task { @MainActor in
            guard let job, job.utterance == id else { return }
            job.job.finish(failed: failed)
        }
    }
}
