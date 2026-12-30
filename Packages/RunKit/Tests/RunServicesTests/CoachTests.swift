import Foundation
import SeriesShared
import Testing
import RunCore
@testable import RunServices

/// 決まった JSON を返し、受け取った内容を記録する LLM
final class FakeLLM: LLMClient, @unchecked Sendable {
    let provider = LLMProvider.anthropic
    var outputs: [String]
    var received: [(system: String, messages: [LLMMessage], model: String)] = []
    init(_ outputs: [String]) { self.outputs = outputs }
    func listModels() async throws -> [LLMModel] { [] }
    func structuredJSON(system: String, messages: [LLMMessage], schemaName: String, schema: [String: Any],
                        model: String, maxTokens: Int, timeout: TimeInterval) async throws -> String {
        received.append((system, messages, model))
        return outputs.removeFirst()
    }
}

@Suite struct CoachTests {
    let bg = CoachBackground(goals: [Goal(text: "1月3日のマラソンでサブ3.5")], history: [])

    @Test func policyDecodedAndSanitized() async throws {
        let llm = FakeLLM([#"""
        {"interval_unit":"distance","interval_value":1000,"target_pace_sec_per_km":270,"fast_bound_sec_per_km":260,
         "slow_bound_sec_per_km":280,"planned_distance_m":null,"planned_duration_s":null,
         "milestones":[{"unit":"time","value":600,"label":"10分"}],"opening_line":"大会まで12日。今日は4分30秒で。"}
        """#])
        let coach = Coach(client: llm, model: "big", runModel: "small")
        let p = try await coach.policy(plan: "キロ4:30で行けるところまで", background: bg)
        #expect(p.source == .llm)
        #expect(p.summary == "1kmごと・4:20–4:40 /km・距離未定")
        #expect(p.milestones.count == 1)
        #expect(llm.received[0].model == "big")
        #expect(llm.received[0].messages[0].text.contains("<plan>キロ4:30で行けるところまで</plan>"))
        #expect(llm.received[0].messages[0].text.contains("サブ3.5"))
    }

    @Test func landmarksPickedAndChecked() async throws {
        let llm = FakeLLM([#"{"picks":[{"index":1,"label":"高尾山口駅"},{"index":9,"label":"ない"},{"index":1,"label":"重複"},{"index":0,"label":""}]}"#])
        let coach = Coach(client: llm, model: "big", runModel: "small")
        let c = [Coach.LandmarkCandidate(name: "高尾山 男坂・女坂", category: "hiking", near: "いちばん高い所", distance: 80),
                 Coach.LandmarkCandidate(name: "高尾山口駅 タクシー乗り場", category: "publicTransport", near: "開始地点", distance: 40)]
        let picks = try await coach.pickLandmarks(c, plan: "高尾山でトレラン")
        #expect(picks.map(\.index) == [1, 0])
        #expect(picks.map(\.label) == ["高尾山口駅", "高尾山 男坂・女坂"])
        #expect(llm.received[0].model == "small")
        #expect(llm.received[0].messages[0].text.contains("1\t高尾山口駅 タクシー乗り場\tpublicTransport\t開始地点\t40"))
    }

    @Test func commentWithUpdate() async throws {
        let llm = FakeLLM([#"""
        {"say":"今日はここまでにしましょう。残り1kmはゆっくり。","policy_update":{"interval_unit":"distance","interval_value":500,
         "target_pace_sec_per_km":null,"fast_bound_sec_per_km":330,"slow_bound_sec_per_km":null,"planned_distance_m":null,
         "planned_duration_s":null,"milestones":[],"opening_line":""}}
        """#, #"{"say":"","policy_update":null}"#])
        let coach = Coach(client: llm, model: "big", runModel: "small")
        let c = try await coach.comment(live: "x", background: bg)
        #expect(c.say == "今日はここまでにしましょう。残り1キロはゆっくり。")
        #expect(c.policyUpdate?.intervalValue == 500)
        #expect(c.policyUpdate?.fastBound == 330)
        #expect(llm.received[0].model == "small")
        #expect(llm.received[0].messages[0].cachedPrefix?.contains("サブ3.5") == true)
        #expect(llm.received[0].messages[0].text.hasPrefix("<now>"))
        // 今日の行に時刻を含めない（毎回変わるとキャッシュが効かない）
        let today = llm.received[0].messages[0].cachedPrefix?.split(separator: "\n").first.map(String.init) ?? ""
        #expect(today.hasPrefix("<today>") && !today.contains(":"), "\(today)")
        let none = try await coach.comment(live: "x", background: bg)
        #expect(none.say.isEmpty && none.policyUpdate == nil)
    }

    @Test func chatMessagesAlternate() async throws {
        let llm = FakeLLM([#"{"reply":"了解です","note":"ふくらはぎが張った","goal_completion":{"goal_number":1,"result":"3:28:40で完走"}}"#])
        let coach = Coach(client: llm, model: "big", runModel: "small")
        let review = RunReview(date: Date(), plan: "", policySummary: "1kmごと", distance: 5000, seconds: 1500,
                               splits: [Split(index: 1, distance: 1000, seconds: 300)], averageCadence: 178, spoken: [], note: "")
        let r = try await coach.chat(review: review, chat: [LLMMessage(.assistant, "きつかったですか"), LLMMessage(.user, "脚が張った")], background: bg)
        #expect(r.note == "ふくらはぎが張った")
        #expect(r.goalCompletion?.index == 1)
        let roles = llm.received[0].messages.map(\.role)
        #expect(roles == [.user, .assistant, .user])
        #expect(llm.received[0].messages[0].text.contains(#""pace":"5:00""#))
    }
}

/// 実際の API を呼ぶ（課金が発生する）。RUN_LIVE=1 と ANTHROPIC_API_KEY / OPENAI_API_KEY を渡したときだけ動く
@Suite(.enabled(if: ProcessInfo.processInfo.environment["RUN_LIVE"] == "1"))
struct LiveCoachTests {
    /// 実際に呼んだ分を利用の記録に書く（定期点検では SERIES_CONTAINER_DIR で帳簿に向き、1日の上限に数える）
    init() {
        LLMUsageLog.shared.sink = { u in
            SeriesUsageLog.append(SeriesUsage(at: Date(), app: "私のラン（テスト）", model: u.model, input: u.input,
                                              cacheRead: u.cachedInput, cacheWrite: u.cacheWrite, output: u.output))
        }
    }

    func coaches() -> [(String, Coach)] {
        let env = ProcessInfo.processInfo.environment
        var out: [(String, Coach)] = []
        if let k = env["ANTHROPIC_API_KEY"], !k.isEmpty {
            out.append(("anthropic", Coach(client: AnthropicClient(apiKey: k), model: AnthropicClient.suggestedModel, runModel: AnthropicClient.suggestedRunModel)))
        }
        if let k = env["OPENAI_API_KEY"], !k.isEmpty {
            out.append(("openai", Coach(client: OpenAIClient(apiKey: k), model: OpenAIClient.suggestedModel, runModel: OpenAIClient.suggestedRunModel)))
        }
        return out
    }

    @Test func endToEnd() async throws {
        let now = Date()
        let race = Calendar.current.date(byAdding: .day, value: 12, to: now)!
        let f = DateFormatter(); f.locale = Locale(identifier: "ja_JP"); f.dateFormat = "M月d日"
        let bg = CoachBackground(goals: [Goal(text: "\(f.string(from: race))のフルマラソンでサブ3.5"), Goal(text: "左膝を痛めやすいので違和感があれば無理しない")],
                                 history: [RunDigest(date: now.addingTimeInterval(-2 * 86400), distance: 30_000, seconds: 30_000 * 0.33, plan: "30km走", firstHalfPace: 325, secondHalfPace: 335, note: "後半きつかった")])
        for (name, coach) in coaches() {
            let t0 = Date()
            let p = try await coach.policy(plan: "ペースランでキロ4:30で行けるところまで走る予定です", background: bg)
            print("[\(name)] policy \(Int(Date().timeIntervalSince(t0) * 1000))ms: \(p.summary) / \(p.openingLine)")
            #expect(p.targetPace.map { abs($0 - 270) <= 10 } == true)

            var tracker = RunTracker(startedAt: now)
            let mPerDeg = 111_195.0
            var lat = 35.6
            for i in 0..<1800 {
                let pace: Double = i < 1350 ? 270 : 300
                lat += (1000 / pace) / mPerDeg
                tracker.add(LocationSample(timestamp: now.addingTimeInterval(Double(i)), latitude: lat, longitude: 139.7, horizontalAccuracy: 5, speed: 1000 / pace))
            }
            let live = CoachContext.live(tracker: tracker, now: now.addingTimeInterval(1800), cue: Cue(kind: .fading, distance: tracker.distance, elapsed: 1800),
                                         policy: p, plan: "ペースランでキロ4:30で行けるところまで走る予定です", spoken: ["開始：" + p.openingLine])
            let t1 = Date()
            let c = try await coach.comment(live: live, background: bg)
            print("[\(name)] comment \(Int(Date().timeIntervalSince(t1) * 1000))ms: \(c.say) / update: \(c.policyUpdate?.summary ?? "なし")")

            let review = RunReview(date: now, plan: "ペースランでキロ4:30で行けるところまで", policySummary: p.summary, distance: tracker.distance,
                                   seconds: 1800, splits: tracker.splitsIncludingPartial(at: now.addingTimeInterval(1800)), averageCadence: 180,
                                   spoken: ["6.0km 落ち込み：" + c.say], note: "")
            let q = try await coach.chat(review: review, chat: [], background: bg)
            print("[\(name)] chat: \(q.reply)")
            let t2 = Date()
            let fin = try await coach.finish(live: live, background: bg)
            print("[\(name)] finish \(Int(Date().timeIntervalSince(t2) * 1000))ms: \(fin)")
            #expect(!q.reply.isEmpty)
        }
    }

    /// 押す日と抑える日で声かけが変わるか（走行中の一言だけ）
    @Test func pushOrHold() async throws {
        let now = Date()
        let f = DateFormatter(); f.locale = Locale(identifier: "ja_JP"); f.dateFormat = "M月d日"
        let far = Calendar.current.date(byAdding: .day, value: 70, to: now)!
        let bg = CoachBackground(goals: [Goal(text: "\(f.string(from: far))のフルマラソンでサブ3.5。今は追い込みの時期")],
                                 history: [RunDigest(date: now.addingTimeInterval(-3 * 86400), distance: 10_000, seconds: 3300, plan: "ジョグ", firstHalfPace: 330, secondHalfPace: 330, note: "楽だった")])
        let cases: [(String, Double, Double, CueKind)] = [
            ("ペース走でキロ4:20を10km", 260, 275, .tooSlow),
            ("ゆっくりジョグ60分", 360, 300, .tooFast),
        ]
        for (name, coach) in coaches() {
            for (plan, early, late, kind) in cases {
                let p = try await coach.policy(plan: plan, background: bg)
                var tracker = RunTracker(startedAt: now)
                var lat = 35.6
                for i in 0..<1500 {
                    let pace = i < 1100 ? early : late
                    lat += (1000 / pace) / 111_195.0
                    tracker.add(LocationSample(timestamp: now.addingTimeInterval(Double(i)), latitude: lat, longitude: 139.7, horizontalAccuracy: 5, speed: 1000 / pace))
                }
                let live = CoachContext.live(tracker: tracker, now: now.addingTimeInterval(1500), cue: Cue(kind: kind, distance: tracker.distance, elapsed: 1500),
                                             policy: p, plan: plan, spoken: ["開始：" + p.openingLine])
                let c = try await coach.comment(live: live, background: bg)
                print("[\(name)] \(plan) / \(p.summary) / 開始：\(p.openingLine) / \(kind.label)：\(c.say)")
            }
        }
    }

    /// 決まった形の記録（3週間分）
    static func sampleHistory(now: Date, longRunDaysAgo: Int) -> [RunDigest] {
        func d(_ daysAgo: Int, _ km: Double, _ laps: [Double], _ plan: String, _ note: String, cad: Double = 178) -> RunDigest {
            let full = laps.isEmpty ? Array(repeating: 330.0, count: Int(km)) : laps
            let secs = full.reduce(0, +) + (km - Double(full.count)) * (full.last ?? 330)
            let half = full.count / 2
            let a = full.prefix(max(half, 1)).reduce(0, +) / Double(max(half, 1))
            let b = full.suffix(max(full.count - half, 1)).reduce(0, +) / Double(max(full.count - half, 1))
            let date = Calendar.current.date(byAdding: .day, value: -daysAgo, to: now)!.addingTimeInterval(-3600 * 2)
            return RunDigest(date: date, distance: km * 1000, seconds: secs, plan: plan, firstHalfPace: a, secondHalfPace: b, note: note,
                             lapPaces: full, averageCadence: cad, policySummary: "1kmごと")
        }
        var runs = [
            d(longRunDaysAgo, 30, Array(repeating: 325, count: 20) + [330, 332, 335, 338, 340, 342, 345, 348, 350, 352], "30km走。キロ5:25で", "25km以降に脚が重かった。左膝に軽い張り"),
            d(longRunDaysAgo + 3, 12, [270, 268, 270, 271, 269, 270, 272, 270, 268, 266, 265, 262], "ペース走キロ4:30で12km", "最後まで余裕があった"),
            d(longRunDaysAgo + 5, 8, [345, 340, 342, 340, 338, 341, 340, 336], "ジョグ", "楽だった"),
            d(longRunDaysAgo + 7, 10, [300, 290, 285, 280, 275, 270, 265, 260, 255, 250], "ビルドアップ5:00から4:10", "終盤きつかったが上げきれた"),
            d(longRunDaysAgo + 9, 25, [], "LSD", ""),
            d(longRunDaysAgo + 12, 8, [345, 340, 342, 340, 338, 341, 340, 336], "ジョグ", ""),
            d(longRunDaysAgo + 14, 14, Array(repeating: 272, count: 14), "ペース走", "後半少しきつい"),
        ]
        runs.sort { $0.date > $1.date }
        return runs
    }

    struct Scenario {
        let name: String; let goals: [Goal]; let longRunDaysAgo: Int; let plan: String; let early: Double; let late: Double; let switchAt: Int; let total: Int; let cue: CueKind
        /// ピッチ（序盤→切り替え後）と、走り始めの天気
        var cadence: (Double, Double) = (178, 176)
        var weather: String? = "気温12℃・体感11℃・湿度55%・風2m/s・くもり"
        var area: String? = nil
        /// このランで既に話したこと（開始の一言のあとに続ける）
        var said: [String] = []
    }

    /// 走行中のモデルを変えて比べる。方針は走った後用モデルで1回決め、一言だけを各モデルで2回ずつ聞く
    @Test func compareRunModels() async throws {
        let env = ProcessInfo.processInfo.environment
        let now = Date()
        let f = DateFormatter(); f.locale = Locale(identifier: "ja_JP"); f.dateFormat = "M月d日"
        let near = f.string(from: Calendar.current.date(byAdding: .day, value: 12, to: now)!)
        let far = f.string(from: Calendar.current.date(byAdding: .day, value: 70, to: now)!)
        let scenarios = [
            Scenario(name: "A 大会12日前・急な落ち込み", goals: [Goal(text: "\(near)のフルマラソンでサブ3.5"), Goal(text: "左膝を痛めやすいので違和感があれば無理しない")],
                     longRunDaysAgo: 2, plan: "ペースランでキロ4:30で行けるところまで走る予定です", early: 270, late: 300, switchAt: 1350, total: 1800, cue: .fading),
            Scenario(name: "B 鍛える時期・ペース走で遅れ", goals: [Goal(text: "\(far)のフルマラソンでサブ3.5。今は追い込みの時期")],
                     longRunDaysAgo: 6, plan: "ペース走でキロ4:20を10km", early: 260, late: 275, switchAt: 1100, total: 1500, cue: .tooSlow),
            Scenario(name: "C 鍛える時期・ジョグで上がりすぎ", goals: [Goal(text: "\(far)のフルマラソンでサブ3.5。今は追い込みの時期")],
                     longRunDaysAgo: 6, plan: "ゆっくりジョグ60分", early: 360, late: 300, switchAt: 1100, total: 1500, cue: .tooFast),
            // ペースはほぼ一定だが、ピッチが 180 → 166 に落ちている（定期の読み上げ）
            Scenario(name: "D ジョグ・ピッチが落ちた", goals: [Goal(text: "\(far)のフルマラソンでサブ3.5")],
                     longRunDaysAgo: 4, plan: "ジョグ10km", early: 340, late: 346, switchAt: 1700, total: 2800, cue: .periodic, cadence: (180, 166)),
            // 寒い朝のジョグ、1km の定期の読み上げ
            Scenario(name: "E 寒い朝・ジョグの序盤", goals: [Goal(text: "\(far)のフルマラソンでサブ3.5")],
                     longRunDaysAgo: 3, plan: "朝ジョグ8km", early: 380, late: 375, switchAt: 200, total: 380, cue: .periodic, cadence: (168, 170),
                     weather: "気温1℃・体感-3℃・湿度70%・風3m/s・晴れ", area: "世田谷区 砧公園"),
            // 長いLSDの後半。これまでペースと膝の話ばかりしてきた
            Scenario(name: "F LSD2時間の後半・同じ話が続いた", goals: [Goal(text: "\(far)のフルマラソンでサブ3.5")],
                     longRunDaysAgo: 7, plan: "LSDで2時間、キロ6分くらい", early: 360, late: 368, switchAt: 4800, total: 5700, cue: .periodic, cadence: (172, 170),
                     weather: "気温8℃・体感5℃・湿度45%・風5m/s・晴れ", area: "狛江市 多摩川",
                     said: ["5.0km 定期：いいペースです。このまま6分前後を保ちましょう", "10.0km 定期：左膝に違和感がなければ、このまま続けましょう", "13.0km 定期：ペースは安定しています。6分くらいで刻みましょう"]),
        ]
        var setups: [(String, LLMClient, String, [String])] = []
        if let k = env["ANTHROPIC_API_KEY"], !k.isEmpty {
            setups.append(("anthropic", AnthropicClient(apiKey: k), AnthropicClient.suggestedModel, ["claude-haiku-5-5", "claude-sonnet-5-6", "claude-opus-5-6"]))
        }
        if let k = env["OPENAI_API_KEY"], !k.isEmpty {
            let models = env["OPENAI_RUN_MODELS"].map { $0.split(separator: ",").map(String.init) } ?? ["gpt-5.4-mini", "gpt-5.4"]
            setups.append(("openai", OpenAIClient(apiKey: k), env["OPENAI_POLICY_MODEL"] ?? OpenAIClient.suggestedModel, models))
        }
        var dumped = false
        let only = env["RUN_MODELS"].map { Set($0.split(separator: ",").map(String.init)) }
        for (provider, client, big, allRunModels) in setups {
            let runModels = allRunModels.filter { only?.contains($0) ?? true }
            if runModels.isEmpty { continue }
            for sc in scenarios {
                let bg = CoachBackground(goals: sc.goals, history: Self.sampleHistory(now: now, longRunDaysAgo: sc.longRunDaysAgo), now: now)
                let p = try await Coach(client: client, model: big, runModel: big).policy(plan: sc.plan, background: bg, weather: sc.weather)
                var tracker = RunTracker(startedAt: now)
                var lat = 35.6
                for i in 0..<sc.total {
                    let pace = i < sc.switchAt ? sc.early : sc.late
                    lat += (1000 / pace) / 111_195.0
                    tracker.add(LocationSample(timestamp: now.addingTimeInterval(Double(i)), latitude: lat, longitude: 139.7, horizontalAccuracy: 5, speed: 1000 / pace))
                    if i % 10 == 0 {
                        // ピッチは切り替え後に徐々に変わる
                        let k = i < sc.switchAt ? 0 : min(1, Double(i - sc.switchAt) / 300)
                        tracker.addCadence(sc.cadence.0 + (sc.cadence.1 - sc.cadence.0) * k, at: now.addingTimeInterval(Double(i)))
                    }
                }
                let at = now.addingTimeInterval(Double(sc.total))
                let live = CoachContext.live(tracker: tracker, now: at, cue: Cue(kind: sc.cue, distance: tracker.distance, elapsed: Double(sc.total)),
                                             policy: p, plan: sc.plan, spoken: ["0.0km 開始：" + p.openingLine] + sc.said, weather: sc.weather, area: sc.area)
                if !dumped, let dir = env["CONTEXT_DUMP"] {
                    try? (bg.text + "\n<run>\n" + live + "\n</run>").write(toFile: dir, atomically: true, encoding: .utf8)
                    dumped = true
                }
                print("[\(provider)] \(sc.name) / 方針(\(big))：\(p.summary) / 開始：\(p.openingLine)")
                for m in runModels {
                    for n in 1...2 {
                        let t = Date()
                        do {
                            let c = try await Coach(client: client, model: big, runModel: m).comment(live: live, background: bg)
                            print("[\(provider)]   \(m) #\(n) \(Int(Date().timeIntervalSince(t) * 1000))ms：\(c.say)\(c.policyUpdate.map { "　→ 方針変更 \($0.summary)" } ?? "")")
                        } catch {
                            print("[\(provider)]   \(m) #\(n) 失敗：\(error)")
                        }
                    }
                }
            }
        }
    }

    /// 1回のラン（10km、1kmごと）にかかるトークンを測る：方針1回、走行中の一言11回（定期10＋終了）、チャット4往復。記録は20回分
    @Test func measureUsage() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let models = env["USAGE_MODELS"] else { return }   // 例 "anthropic:claude-opus-5-6:claude-haiku-5-5,openai:gpt-5.4:gpt-5.4-mini"
        let now = Date()
        var hist = Self.sampleHistory(now: now, longRunDaysAgo: 2)
        while hist.count < 20 { hist += Self.sampleHistory(now: now.addingTimeInterval(-Double(hist.count) * 3 * 86400), longRunDaysAgo: 20) }
        let f = DateFormatter(); f.locale = Locale(identifier: "ja_JP"); f.dateFormat = "M月d日"
        let bg = CoachBackground(goals: [Goal(text: "\(f.string(from: now.addingTimeInterval(70 * 86400)))のフルマラソンでサブ3.5。今は追い込みの時期"),
                                         Goal(text: "左膝を痛めやすいので違和感があれば無理しない")],
                                 history: Array(hist.prefix(20)), now: now)
        LLMUsageLog.shared.enabled = true
        for spec in models.split(separator: ",") {
            let parts = spec.split(separator: ":").map(String.init)
            let client: LLMClient = parts[0] == "anthropic" ? AnthropicClient(apiKey: env["ANTHROPIC_API_KEY"] ?? "") : OpenAIClient(apiKey: env["OPENAI_API_KEY"] ?? "")
            let coach = Coach(client: client, model: parts[1], runModel: parts[2])
            _ = LLMUsageLog.shared.drain()
            let plan = "ペース走でキロ4:20を10km"
            let p = try await coach.policy(plan: plan, background: bg)
            let policyUse = LLMUsageLog.shared.drain()
            var tracker = RunTracker(startedAt: now)
            var lat = 35.6
            var spoken = ["0.0km 開始：" + p.openingLine]
            var t = 0
            for km in 1...10 {
                while tracker.distance < Double(km) * 1000 {
                    lat += (1000 / 262.0) / 111_195.0
                    tracker.add(LocationSample(timestamp: now.addingTimeInterval(Double(t)), latitude: lat, longitude: 139.7, horizontalAccuracy: 5, speed: 1000 / 262))
                    t += 1
                }
                let live = CoachContext.live(tracker: tracker, now: now.addingTimeInterval(Double(t)), cue: Cue(kind: km == 10 ? .finish : .periodic, distance: tracker.distance, elapsed: Double(t)),
                                             policy: p, plan: plan, spoken: spoken)
                let c = km == 10 ? try await coach.finish(live: live, background: bg) : try await coach.comment(live: live, background: bg).say
                if !c.isEmpty { spoken.append("\(km).0km 定期：\(c)") }
            }
            let runUse = LLMUsageLog.shared.drain()
            let review = RunReview(date: now, plan: plan, policySummary: p.summary, distance: tracker.distance, seconds: Double(t),
                                   splits: tracker.splitsIncludingPartial(at: now.addingTimeInterval(Double(t))), averageCadence: 180, spoken: spoken, note: "")
            var chat: [LLMMessage] = []
            for userLine in ["脚は最後まで動いた。息はきつかった", "膝は大丈夫", "次は何に気をつければいい？", ""] {
                let r = try await coach.chat(review: review, chat: chat, background: bg)
                chat.append(LLMMessage(.assistant, r.reply))
                if userLine.isEmpty { break }
                chat.append(LLMMessage(.user, userLine))
            }
            let chatUse = LLMUsageLog.shared.drain()
            for (label, us) in [("方針", policyUse), ("走行中", runUse), ("チャット", chatUse)] {
                let i = us.map(\.input).reduce(0, +), c = us.map(\.cachedInput).reduce(0, +), o = us.map(\.output).reduce(0, +)
                let w = us.map(\.cacheWrite).reduce(0, +)
                print("USAGE \(parts[0]) \(label) \(us.first?.model ?? "-") calls=\(us.count) input=\(i) cached=\(c) write=\(w) output=\(o)")
            }
        }
    }

    /// 路面の見立て：トレイルと書いた日、何も書かずに坂の多い道を走った日
    @Test func terrain() async throws {
        let now = Date()
        let bg = CoachBackground(goals: [Goal(text: "来年3月のフルマラソンでサブ3.5")], history: Self.sampleHistory(now: now, longRunDaysAgo: 6), now: now)
        for (name, coach) in coaches() {
            let trail = try await coach.policy(plan: "高尾山でトレラン2時間", background: bg)
            print("[\(name)] トレラン：\(trail.summary) / terrain=\(trail.terrain?.rawValue ?? "nil") / \(trail.openingLine)")
            let plan = "ジョグ"
            let p = try await coach.policy(plan: plan, background: bg)
            // 1kmごとに 60m 登って 60m 下る道。登りは 7:30、下りは 5:00
            var tracker = RunTracker(startedAt: now)
            var lat = 35.6, d = 0.0
            var t = 0
            while tracker.distance < 4300 {
                let phase = tracker.distance.truncatingRemainder(dividingBy: 1000)
                let up = phase < 500
                let pace = up ? 450.0 : 300.0
                tracker.addAltitude(up ? phase * 0.12 : (1000 - phase) * 0.12)
                lat += (1000 / pace) / 111_195.0
                d += 1000 / pace
                tracker.add(LocationSample(timestamp: now.addingTimeInterval(Double(t)), latitude: lat, longitude: 139.7, horizontalAccuracy: 5, speed: 1000 / pace))
                t += 1
            }
            let live = CoachContext.live(tracker: tracker, now: now.addingTimeInterval(Double(t)), cue: Cue(kind: .periodic, distance: tracker.distance, elapsed: Double(t)),
                                         policy: p, plan: plan, spoken: ["0.0km 開始：" + p.openingLine])
            let c = try await coach.comment(live: live, background: bg)
            print("[\(name)] 坂のジョグ：\(p.summary) → \(c.say) / update: \(c.policyUpdate.map { "\($0.summary) terrain=\($0.terrain?.rawValue ?? "nil")" } ?? "なし")")
        }
    }
}

@Suite struct WeatherTests {
    @Test func parsesOpenMeteo() {
        let json = #"{"current":{"temperature_2m":2.6,"apparent_temperature":-0.8,"relative_humidity_2m":58,"wind_speed_10m":3.9,"weather_code":0}}"#
        #expect(WeatherClient.parse(Data(json.utf8)) == "気温3℃・体感-1℃・湿度58%・風4m/s・晴れ")
        #expect(WeatherClient.parse(Data("{}".utf8)) == nil)
    }
}

@Suite struct OpenAIOutputTests {
    /// 途中の言葉と最終の答えが別のメッセージで来たら、最終の答えだけを読む
    @Test func readsFinalAnswerOnly() throws {
        let json = #"{"status":"completed","output":[{"type":"reasoning"},{"type":"message","phase":"commentary","content":[{"type":"output_text","text":"{\"say\":\"下書き\"}"}]},{"type":"message","phase":"final_answer","content":[{"type":"output_text","text":"{\"say\":\"本番\"}"}]}]}"#
        #expect(try OpenAIClient.extractText(Data(json.utf8)) == #"{"say":"本番"}"#)
    }
}

@Suite struct LLMSettingsTests {
    /// 前の既定（OpenAI・走行中 sonnet）で保存されていたら、一度だけ Anthropic・走行中 opus に寄せる。本人が選んだモデルは変えない
    @Test func migratesToNewDefaults() throws {
        let d = try #require(UserDefaults(suiteName: "test.llmSettings.\(UUID())"))
        LLMSettings(provider: .openAI, modelIDs: [.anthropic: "claude-opus-5-6", .openAI: "gpt-5.4"],
                    runModelIDs: [.anthropic: "claude-sonnet-5-6", .openAI: "gpt-5.4"]).save(d)
        let s = LLMSettings.load(d)
        #expect(s.provider == .anthropic && s.currentRunModel == "claude-opus-5-6" && s.runModelIDs[.openAI] == "gpt-5.4")
        // 寄せたあとに本人が変えたものは、次に読んでも変わらない
        var mine = s; mine.provider = .openAI; mine.save(d)
        #expect(LLMSettings.load(d).provider == .openAI)
        // 新しく入れたときの既定
        let fresh = try #require(UserDefaults(suiteName: "test.llmSettings.\(UUID())"))
        #expect(LLMSettings.load(fresh).provider == .anthropic && LLMSettings.load(fresh).currentRunModel == "claude-opus-5-6")
    }
}

@Suite struct SeriesTests {
    /// 共有の名前は LLMProvider.keychainKey と同じ（私のAPI が保存した名前をそのまま読める）
    @Test func keyNamesMatchSeries() {
        #expect(LLMProvider.anthropic.keychainKey == SeriesShared.keyAccount("anthropic"))
        #expect(LLMProvider.openAI.keychainKey == SeriesShared.keyAccount("openAI"))
    }

    /// 401 は説明文を画面用に残し、ログには種類と決まった語だけを出す
    @Test func unauthorizedKeepsMessageOutOfLog() {
        let body = Data(#"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#.utf8)
        let resp = HTTPURLResponse(url: URL(string: "https://example.com")!, statusCode: 401, httpVersion: nil, headerFields: nil)!
        let e = LLMHTTP.mapStatus(401, data: body, headers: resp)
        #expect(e == .unauthorized("invalid x-api-key"))
        #expect(e?.errorDescription == "キーが使えません（401）：invalid x-api-key")
        #expect(e?.rejectionReason == "invalid" && e?.blocksCoach == true)
        #expect(e.map { SeriesLog.kind(of: $0) } == "LLMError.unauthorized")
        #expect(!LLMError.overloaded.blocksCoach)
    }

    /// 共有の場所のキーを優先し、入れ直したら次に読んだときから新しいキーになる
    @Test func sharedKeyWins() throws {
        let shared = InMemorySecretStore(["k": "a"]), legacy = InMemorySecretStore(["k": "old"])
        let store = SeriesSecretStore(shared: shared, legacy: legacy)
        #expect(try store.read("k") == "a")
        try shared.write("k", value: "b")
        #expect(try store.read("k") == "b")
    }

    /// 共有の場所になければ、前の場所のキーを写して使う
    @Test func legacyKeyIsCopied() throws {
        let shared = InMemorySecretStore(), legacy = InMemorySecretStore(["k": "old"])
        #expect(try SeriesSecretStore(shared: shared, legacy: legacy).read("k") == "old")
        #expect(try shared.read("k") == "old")
    }

    /// 共有の場所を読めなかっただけのときは、前の場所のキーで上書きしない
    @Test func unreadableSharedKeyIsNotOverwritten() throws {
        let shared = UnreadableStore()
        #expect(try SeriesSecretStore(shared: shared, legacy: InMemorySecretStore(["k": "old"])).read("k") == "old")
        #expect(shared.writes == 0)
    }

    final class UnreadableStore: SecretStore, @unchecked Sendable {
        var writes = 0
        func read(_ key: String) throws -> String? { throw SeriesKeychain.KeychainError.status(-25308) }
        func write(_ key: String, value: String) throws { writes += 1 }
        func delete(_ key: String) throws {}
    }

    /// 上限に達していたら LLM を呼ばない
    @Test func budgetBlocksCalls() async {
        let fake = FakeLLM([#"{"say":"x"}"#])
        let blocked = BudgetedLLMClient(fake, isOver: { true })
        await #expect(throws: LLMError.overBudget) {
            _ = try await blocked.structuredJSON(system: "", messages: [], schemaName: "x", schema: [:], model: "m", maxTokens: 10, timeout: 5)
        }
        #expect(fake.received.isEmpty)
        let open = BudgetedLLMClient(fake, isOver: { false })
        _ = try? await open.structuredJSON(system: "", messages: [], schemaName: "x", schema: [:], model: "m", maxTokens: 10, timeout: 5)
        #expect(fake.received.count == 1)
    }

    /// 呼び出しのたびに sink へ渡す（記録を集めるテスト用の enabled とは別）
    @Test func usageSink() throws {
        let box = UsageBox()
        LLMUsageLog.shared.sink = { box.add($0) }
        defer { LLMUsageLog.shared.sink = nil }
        let json = #"{"model":"claude-opus-5-6","usage":{"input_tokens":10,"cache_read_input_tokens":5,"cache_creation_input_tokens":2,"output_tokens":3},"content":[{"type":"text","text":"{}"}]}"#
        _ = try AnthropicClient.extractText(Data(json.utf8))
        #expect(box.items.first?.input == 17 && box.items.first?.cachedInput == 5 && box.items.first?.cacheWrite == 2)
    }

    final class UsageBox: @unchecked Sendable {
        var items: [LLMUsage] = []
        func add(_ u: LLMUsage) { items.append(u) }
    }
}
