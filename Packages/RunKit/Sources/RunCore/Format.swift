import Foundation

/// 画面に出す数値の書式
public enum RunFormat {
    /// 秒/km → "4:58"
    public static func pace(_ secPerKm: Double?) -> String {
        guard let s = secPerKm, s.isFinite, s > 0 else { return "—" }
        let r = Int(s.rounded())
        return String(format: "%d:%02d", r / 60, r % 60)
    }

    /// 秒 → "36:40" / "1:52:03"
    public static func duration(_ seconds: Double) -> String {
        let r = max(0, Int(seconds.rounded(.down)))
        let h = r / 3600, m = (r % 3600) / 60, s = r % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// m → "7.82 km"
    public static func distanceKm(_ meters: Double) -> String {
        String(format: "%.2f km", meters / 1000)
    }

    /// m → "7.82"
    public static func km(_ meters: Double) -> String {
        String(format: "%.2f", meters / 1000)
    }
}

/// 読み上げ用の書式（iOS の日本語音声で自然に読める形）
public enum SpeechFormat {
    /// 秒/km → "5分12秒" / "5分ちょうど"
    public static func pace(_ secPerKm: Double) -> String {
        let r = Int(secPerKm.rounded())
        let m = r / 60, s = r % 60
        return s == 0 ? "\(m)分ちょうど" : "\(m)分\(s)秒"
    }

    /// m → "3キロ" / "3.5キロ" / "500メートル"
    public static func distance(_ meters: Double) -> String {
        if meters < 1000 { return "\(Int((meters / 10).rounded()) * 10)メートル" }
        let km = meters / 1000
        let tenth = (km * 10).rounded() / 10
        if abs(tenth - tenth.rounded()) < 0.001 { return "\(Int(tenth.rounded()))キロ" }
        return String(format: "%.1fキロ", tenth)
    }

    /// 秒 → "1時間2分" （秒を含めるなら "1時間2分5秒"）
    public static func duration(_ seconds: Double, withSeconds: Bool = false) -> String {
        let r = max(0, Int(seconds.rounded(.down)))
        let h = r / 3600, m = (r % 3600) / 60, s = r % 60
        var out = ""
        if h > 0 { out += "\(h)時間" }
        if m > 0 || (h == 0 && !withSeconds) { out += "\(m)分" }
        if withSeconds && (s > 0 || out.isEmpty) { out += "\(s)秒" }
        return out
    }

    /// 目標との差 → "目標より8秒遅い" / "目標より5秒速い" / "目標どおり"
    public static func diff(pace: Double, target: Double, tolerance: Double = 3) -> String {
        let d = Int((pace - target).rounded())
        if abs(Double(d)) <= tolerance { return "目標どおり" }
        return d > 0 ? "目標より\(d)秒遅い" : "目標より\(-d)秒速い"
    }
}
