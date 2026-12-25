import Foundation

/// 天気をコーチに渡す短い文にする（例「気温3℃・体感0℃・湿度60%・風4m/s・晴れ」）
public enum WeatherText {
    public static func describe(temperature: Double?, apparent: Double?, humidity: Double?, wind: Double?, code: Int?) -> String? {
        var parts: [String] = []
        if let t = temperature { parts.append("気温\(Int(t.rounded()))℃") }
        if let a = apparent { parts.append("体感\(Int(a.rounded()))℃") }
        if let h = humidity { parts.append("湿度\(Int(h.rounded()))%") }
        if let w = wind { parts.append("風\(Int(w.rounded()))m/s") }
        if let c = code, let s = sky(c) { parts.append(s) }
        return parts.isEmpty ? nil : parts.joined(separator: "・")
    }

    /// WMO の天気コード（Open-Meteo の weather_code）
    public static func sky(_ code: Int) -> String? {
        switch code {
        case 0: "晴れ"
        case 1, 2: "晴れ時々くもり"
        case 3: "くもり"
        case 45, 48: "霧"
        case 51, 53, 55, 56, 57: "霧雨"
        case 61, 63, 66, 80, 81: "雨"
        case 65, 67, 82: "強い雨"
        case 71, 73, 75, 77, 85, 86: "雪"
        case 95, 96, 99: "雷雨"
        default: nil
        }
    }
}
