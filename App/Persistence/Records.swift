import Foundation
import RunCore
import SwiftData

/// 走行中に読み上げたこと
struct SpokenEntry: Codable, Hashable {
    /// 移動時間（秒）
    var t: Double
    /// 距離（m）
    var d: Double
    var kind: CueKind
    var text: String
    /// コーチ（LLM）の言葉か、端末で作った数値か
    var coach: Bool
}

/// 走った後のチャットの1件
struct ChatEntry: Codable, Hashable {
    enum Role: String, Codable { case user, assistant }
    var role: Role
    var text: String
    var at: Date
}

@Model
final class RunRecord {
    @Attribute(.unique) var id: UUID
    var startedAt: Date
    var endedAt: Date?
    /// 走る前に入れた文章
    var plan: String
    var policyData: Data
    var distance: Double
    /// 移動時間（一時停止を除く）
    var seconds: Double
    @Attribute(.externalStorage) var trackData: Data
    var splitsData: Data
    var cadenceData: Data
    var spokenData: Data
    var chatData: Data
    /// 振り返りのメモ（チャットからコーチが更新）。次回からの文脈に使う
    var note: String
    var finished: Bool
    /// 図に添える目印（一度選んだら保存して、開くたびに探し直さない）
    var landmarksData: Data = Data()

    init(id: UUID = UUID(), startedAt: Date, plan: String, policy: RunPolicy) {
        self.id = id
        self.startedAt = startedAt
        self.plan = plan
        self.policyData = (try? JSONEncoder().encode(policy)) ?? Data()
        self.distance = 0
        self.seconds = 0
        self.trackData = Data()
        self.splitsData = Data()
        self.cadenceData = Data()
        self.spokenData = Data()
        self.chatData = Data()
        self.note = ""
        self.finished = false
    }

    private static func decode<T: Decodable>(_ data: Data, _ fallback: T) -> T {
        data.isEmpty ? fallback : ((try? JSONDecoder().decode(T.self, from: data)) ?? fallback)
    }

    // 保存は JSON。画面を描くたびに読み直さないよう、読んだ値を覚えておく（書き込むと置き換える）
    @Transient private var policyCache: RunPolicy?
    @Transient private var trackCache: [TrackPoint]?
    @Transient private var splitsCache: [Split]?
    @Transient private var cadenceCache: [CadenceSample]?
    @Transient private var spokenCache: [SpokenEntry]?
    @Transient private var chatCache: [ChatEntry]?
    @Transient private var stopsCache: (count: Int, stops: [RunStop])?

    /// 目印の保存形式。選び方を変えたら version を上げ、古い形式は選び直す
    private struct SavedLandmarks: Codable { var version: Int; var items: [Landmark] }
    static let landmarksVersion = 3

    /// nil はまだ選んでいない（または選び方が変わった）
    var landmarks: [Landmark]? {
        get {
            guard !landmarksData.isEmpty, let s = try? JSONDecoder().decode(SavedLandmarks.self, from: landmarksData),
                  s.version == Self.landmarksVersion else { return nil }
            return s.items
        }
        set { landmarksData = newValue.flatMap { try? JSONEncoder().encode(SavedLandmarks(version: Self.landmarksVersion, items: $0)) } ?? Data() }
    }

    var policy: RunPolicy {
        get { if let c = policyCache { return c }; let v = Self.decode(policyData, RunPolicy.default); policyCache = v; return v }
        set { policyData = (try? JSONEncoder().encode(newValue)) ?? Data(); policyCache = newValue }
    }
    var track: [TrackPoint] {
        get { if let c = trackCache { return c }; let v: [TrackPoint] = Self.decode(trackData, []); trackCache = v; return v }
        set { trackData = (try? JSONEncoder().encode(newValue)) ?? Data(); trackCache = newValue }
    }
    var splits: [Split] {
        get { if let c = splitsCache { return c }; let v: [Split] = Self.decode(splitsData, []); splitsCache = v; return v }
        set { splitsData = (try? JSONEncoder().encode(newValue)) ?? Data(); splitsCache = newValue }
    }
    var cadence: [CadenceSample] {
        get { if let c = cadenceCache { return c }; let v: [CadenceSample] = Self.decode(cadenceData, []); cadenceCache = v; return v }
        set { cadenceData = (try? JSONEncoder().encode(newValue)) ?? Data(); cadenceCache = newValue }
    }
    var spoken: [SpokenEntry] {
        get { if let c = spokenCache { return c }; let v: [SpokenEntry] = Self.decode(spokenData, []); spokenCache = v; return v }
        set { spokenData = (try? JSONEncoder().encode(newValue)) ?? Data(); spokenCache = newValue }
    }
    var chat: [ChatEntry] {
        get { if let c = chatCache { return c }; let v: [ChatEntry] = Self.decode(chatData, []); chatCache = v; return v }
        set { chatData = (try? JSONEncoder().encode(newValue)) ?? Data(); chatCache = newValue }
    }

    var averagePace: Double? { distance >= 100 ? seconds / distance * 1000 : nil }

    /// 信号などで止まったところ。軌跡から求めるので、前の記録でも分かる
    var stops: [RunStop] {
        let t = track
        if let c = stopsCache, c.count == t.count { return c.stops }
        let v = StopDetector.stops(in: t)
        stopsCache = (t.count, v)
        return v
    }

    /// 調整ペース。止まっていなければ nil
    var adjustedPace: Double? { stops.adjustedPace(seconds: seconds, distance: distance) }

    var averageCadence: Double? {
        let c = cadence
        return c.isEmpty ? nil : c.map(\.spm).reduce(0, +) / Double(c.count)
    }

    var digest: RunDigest {
        RunDigest.make(date: startedAt, track: track, distance: distance, seconds: seconds, plan: plan, note: note,
                       splits: splits, averageCadence: averageCadence, policySummary: policy.summary,
                       terrain: policy.terrain)
    }
}

@Model
final class GoalRecord {
    @Attribute(.unique) var id: UUID
    var text: String
    var statusRaw: String
    var createdAt: Date
    var completedAt: Date?
    var result: String

    init(text: String, createdAt: Date = Date()) {
        self.id = UUID()
        self.text = text
        self.statusRaw = Goal.Status.active.rawValue
        self.createdAt = createdAt
        self.completedAt = nil
        self.result = ""
    }

    var status: Goal.Status {
        get { Goal.Status(rawValue: statusRaw) ?? .active }
        set { statusRaw = newValue.rawValue }
    }

    var goal: Goal {
        Goal(id: id, text: text, status: status, createdAt: createdAt, completedAt: completedAt, result: result)
    }
}
