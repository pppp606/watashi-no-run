import Foundation

/// 開始前のカウントを声で読むための決まり。音そのものの再生は扱わない
public enum CountdownVoice {
    public static let announcement = "10秒でスタートします。"
    /// コーチ（LLM）が使えないまま走り始めるときに、案内の前に言う
    public static let coachWarning = "コーチにつながりません。"

    /// 案内からスタートまでを1本の音にする。lead は前から順に話す声、digits は 数字 → 声（0は「スタート。」）。
    /// 1本にするのは、画面を消しても音が途切れず、アプリが止められないようにするため。
    /// - Returns: 音と、最初の数字が鳴る時刻（秒）
    public static func timeline(lead: [[Float]], digits: [Int: [Float]], from seconds: Int, sampleRate: Double) -> (samples: [Float], countStart: TimeInterval) {
        let gap = [Float](repeating: 0, count: Int(sampleRate * 0.3))
        var out = lead.flatMap { $0 + gap }
        let start = out.count
        for n in stride(from: seconds, through: 0, by: -1) {
            let at = start + Int(Double(seconds - n) * sampleRate)
            let clip = digits[n] ?? []
            // スタートのあとは少しだけ無音を足す
            let end = at + max(clip.count, n == 0 ? Int(sampleRate * 0.1) : Int(sampleRate))
            if out.count < end { out += [Float](repeating: 0, count: end - out.count) }
            for (i, v) in clip.enumerated() { out[at + i] += v }
        }
        return (out, Double(start) / sampleRate)
    }

    /// 声によってサンプルレートが違うので、直線補間でそろえる
    public static func resample(_ s: [Float], from: Double, to: Double) -> [Float] {
        guard from != to, from > 0, to > 0, s.count > 1 else { return s }
        return (0..<Int(Double(s.count) * to / from)).map { i in
            let x = Double(i) * from / to, k = min(Int(x), s.count - 1), next = min(k + 1, s.count - 1)
            return s[k] + (s[next] - s[k]) * Float(x - Double(k))
        }
    }

    /// 数字は1つの文でまとめて作り、間で切り分ける。1語ずつ作ると「私の声」の声では無音や途切れた声になることがある（2026-12-28 に3つの声で確認）
    public static func script(from seconds: Int) -> String {
        stride(from: seconds, through: 1, by: -1).map(String.init).joined(separator: "、") + "、スタート。"
    }

    /// 1秒の間に収まると見なす長さ
    public static let slot: TimeInterval = 0.95

    /// まとめて作った声を count 個に分ける。数が合わないか、最後（スタート）以外に1秒に収まらないものがあれば nil
    public static func split(_ samples: [Float], sampleRate: Double, count: Int) -> [Range<Int>]? {
        let step = max(1, Int(sampleRate / 100))
        let levels = stride(from: 0, to: samples.count, by: step).map { i in
            samples[i..<min(samples.count, i + step)].reduce(Float(0)) { max($0, abs($1)) }
        }
        guard let peak = levels.max(), peak > 0.05 else { return nil }
        // 0.2秒より短い間は、はち・ろくなどの語の中の途切れと見なす
        var parts: [Range<Int>] = []
        for (i, v) in levels.enumerated() where v > peak * 0.05 {
            if let last = parts.last, i - last.upperBound < 20 { parts[parts.count - 1] = last.lowerBound..<(i + 1) }
            else { parts.append(i..<(i + 1)) }
        }
        guard parts.count == count else { return nil }
        // 弱い出だし（さ・す）と余韻を落とさないよう、前に80ms・後ろに100ms足す。間は0.2秒以上あるので隣とは重ならない
        let ranges = parts.map { max(0, ($0.lowerBound - 8) * step)..<min(samples.count, ($0.upperBound + 10) * step) }
        guard ranges.dropLast().allSatisfy({ Double($0.count) / sampleRate <= slot }) else { return nil }
        return ranges
    }

    /// 前後の無音を除いた範囲。最大の音の3%を超える所を声と見なし、前に10ms、後ろに60ms残す
    public static func voiced(_ samples: [Float], sampleRate: Double) -> Range<Int> {
        let peak = samples.reduce(Float(0)) { max($0, abs($1)) }
        guard peak > 0.02, let first = samples.firstIndex(where: { abs($0) > peak * 0.03 }),
              let last = samples.lastIndex(where: { abs($0) > peak * 0.03 }) else { return 0..<0 }
        return max(0, first - Int(sampleRate * 0.01))..<min(samples.count, last + 1 + Int(sampleRate * 0.06))
    }
}
