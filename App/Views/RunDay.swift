import Foundation

/// 日付の書式。DateFormatter は作るのが重いので使い回す
@MainActor
enum RunDay {
    private static func make(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ja_JP")
        f.dateFormat = format
        return f
    }
    private static let short = make("M/d E")
    private static let dayOnly = make("d日 E")
    private static let month = make("yyyy年M月")
    private static let time = make("H:mm")
    private static let full = make("yyyy/M/d")

    static func text(_ d: Date) -> String { short.string(from: d) }
    static func day(_ d: Date) -> String { dayOnly.string(from: d) }
    static func monthTitle(_ d: Date) -> String { month.string(from: d) }
    static func clock(_ d: Date) -> String { time.string(from: d) }
    static func date(_ d: Date) -> String { full.string(from: d) }
}
