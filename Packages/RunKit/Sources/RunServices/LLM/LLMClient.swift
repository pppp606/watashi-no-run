import Foundation
import SeriesShared

public enum LLMProvider: String, Codable, Sendable, CaseIterable, Identifiable {
    case openAI, anthropic
    public var id: String { rawValue }
    public var label: String { self == .openAI ? "OpenAI" : "Anthropic" }
    public var keychainKey: String { "apiKey.\(rawValue)" }
}

public struct LLMModel: Hashable, Sendable, Identifiable {
    public var id: String
    public var displayName: String?
    public init(id: String, displayName: String? = nil) { self.id = id; self.displayName = displayName }
}

public enum LLMError: Error, LocalizedError, Equatable {
    case missingKey
    case missingModel
    case unauthorized(String)
    case permissionDenied(String)
    case modelNotFound(String)
    case rateLimited(retryAfter: TimeInterval?)
    case overloaded
    case badRequest(String)
    case server(Int)
    case network(String)
    case refused(String?)
    case truncated
    case invalidResponse(String)
    case overBudget

    public var errorDescription: String? {
        switch self {
        case .missingKey: "APIキーが設定されていません"
        case .missingModel: "モデルIDが設定されていません"
        case .unauthorized(let m): "キーが使えません（401）" + (m.isEmpty ? "" : "：\(m)")
        case .permissionDenied(let m): "このキーでは利用できません: \(m)"
        case .modelNotFound(let m): "モデルが見つかりません: \(m)"
        case .rateLimited(let r): "レート制限に達しました" + (r.map { "（約\(Int($0))秒後に再試行できます）" } ?? "")
        case .overloaded: "サービスが混雑しています。時間をおいて再試行してください"
        case .badRequest(let m): "リクエストが受け付けられませんでした: \(m)"
        case .server(let s): "サービス側のエラーです（\(s)）"
        case .network(let m): "通信エラー: \(m)"
        case .refused(let m): "応答を拒否されました" + (m.map { ": \($0)" } ?? "")
        case .truncated: "応答が途中で切れました"
        case .invalidResponse(let m): "応答を読み取れません: \(m)"
        case .overBudget: "今月の上限に達しています"
        }
    }

    /// 時間をおいても直らない、キー・権限・上限の問題
    public var blocksCoach: Bool {
        switch self {
        case .missingKey, .unauthorized, .permissionDenied, .overBudget: true
        default: false
        }
    }

    /// 401 の理由（ログ用の決まった短い語。説明文そのものは書かない）
    public var rejectionReason: String? {
        if case .unauthorized(let m) = self { SeriesKeyRejection.reason(m) } else { nil }
    }
}

/// 会話の1件
public struct LLMMessage: Sendable, Equatable {
    public enum Role: String, Sendable { case user, assistant }
    public var role: Role
    public var text: String
    /// text の前に置く、呼び出しをまたいで変わらない部分（目標と記録）。Anthropic ではここにキャッシュの区切りを置く
    public var cachedPrefix: String?
    public init(_ role: Role, _ text: String, cachedPrefix: String? = nil) { self.role = role; self.text = text; self.cachedPrefix = cachedPrefix }
    /// 区切りを付けない形の全文
    public var fullText: String { cachedPrefix.map { $0 + "\n" + text } ?? text }
}

/// 1回の呼び出しで使ったトークン数。端末ではシリーズ共有の利用の記録（私のAPI が集計）へ書き、テストでは費用の見積もりに使う
public struct LLMUsage: Sendable {
    public var model: String
    public var input: Int
    public var cachedInput: Int
    public var output: Int
    public var cacheWrite: Int = 0
}

public final class LLMUsageLog: @unchecked Sendable {
    public static let shared = LLMUsageLog()
    private let lock = NSLock()
    private var items: [LLMUsage] = []
    public var enabled = false
    /// 呼び出しのたびに渡す先（アプリが起動時に、シリーズ共有の記録へ書く関数を入れる）
    public var sink: (@Sendable (LLMUsage) -> Void)?
    func add(_ u: LLMUsage) {
        sink?(u)
        guard enabled else { return }
        lock.lock(); items.append(u); lock.unlock()
    }
    public func drain() -> [LLMUsage] { lock.lock(); defer { items = []; lock.unlock() }; return items }
}

/// 各社LLMの共通インターフェース。走る前・走行中のコーチ・走った後のチャットで使う
public protocol LLMClient: Sendable {
    var provider: LLMProvider { get }
    func listModels() async throws -> [LLMModel]
    /// JSON Schema に従う構造化出力（JSON文字列）を返す。messages は古い順で、最後は user
    func structuredJSON(system: String, messages: [LLMMessage], schemaName: String, schema: [String: Any],
                        model: String, maxTokens: Int, timeout: TimeInterval) async throws -> String
}

extension LLMClient {
    public func structuredJSON(system: String, user: String, schemaName: String, schema: [String: Any], model: String,
                               maxTokens: Int = 4000, timeout: TimeInterval = 120) async throws -> String {
        try await structuredJSON(system: system, messages: [LLMMessage(.user, user)], schemaName: schemaName, schema: schema,
                                 model: model, maxTokens: maxTokens, timeout: timeout)
    }

    /// 接続テスト：モデル一覧の取得（課金のない呼び出し）
    public func testConnection() async throws -> Int { try await listModels().count }
}

enum LLMHTTP {
    static func mapStatus(_ status: Int, data: Data, headers: HTTPURLResponse) -> LLMError? {
        guard !(200..<300).contains(status) else { return nil }
        let message = Self.errorMessage(data)
        switch status {
        case 401: return .unauthorized(message)
        case 403: return .permissionDenied(message)
        case 404: return .modelNotFound(message)
        case 429:
            let retry = (headers.value(forHTTPHeaderField: "retry-after")).flatMap(TimeInterval.init)
            return .rateLimited(retryAfter: retry)
        case 529, 503: return .overloaded
        case 400, 413, 422: return .badRequest(message)
        default: return .server(status)
        }
    }

    static func errorMessage(_ data: Data) -> String {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return String(data: data.prefix(200), encoding: .utf8) ?? ""
        }
        if let e = obj["error"] as? [String: Any], let m = e["message"] as? String { return String(m.prefix(300)) }
        return ""
    }

    static func send(_ http: HTTPClient, _ req: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, resp) = try await http.send(req)
            if let e = mapStatus(resp.statusCode, data: data, headers: resp) { throw e }
            return (data, resp)
        } catch let e as LLMError {
            throw e
        } catch {
            throw LLMError.network((error as? URLError)?.localizedDescription ?? error.localizedDescription)
        }
    }
}

/// Anthropic Messages API（公式REST）。https://platform.claude.com/docs
public struct AnthropicClient: LLMClient {
    public let provider = LLMProvider.anthropic
    let apiKey: String
    let http: HTTPClient
    let base = URL(string: "https://api.anthropic.com/v1/")!
    public static let apiVersion = "2026-10-21"
    /// 既定の候補（設定で変更可能。存在確認はモデル一覧で行う）
    public static let suggestedModel = "claude-opus-5-6"
    public static let suggestedRunModel = "claude-opus-5-6"

    public init(apiKey: String, http: HTTPClient = URLSessionHTTPClient()) {
        self.apiKey = apiKey
        self.http = http
    }

    func request(_ path: String, method: String = "GET") -> URLRequest {
        var r = URLRequest(url: base.appendingPathComponent(path), timeoutInterval: 120)
        r.httpMethod = method
        r.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        r.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")
        r.setValue("application/json", forHTTPHeaderField: "content-type")
        return r
    }

    public func listModels() async throws -> [LLMModel] {
        guard !apiKey.isEmpty else { throw LLMError.missingKey }
        var models: [LLMModel] = []
        var after: String?
        repeat {
            var comps = URLComponents(url: base.appendingPathComponent("models"), resolvingAgainstBaseURL: false)!
            comps.queryItems = [URLQueryItem(name: "limit", value: "100")] + (after.map { [URLQueryItem(name: "after_id", value: $0)] } ?? [])
            var r = request("models")
            r.url = comps.url
            let (data, _) = try await LLMHTTP.send(http, r)
            guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any], let arr = obj["data"] as? [[String: Any]] else {
                throw LLMError.invalidResponse("models")
            }
            models += arr.compactMap { m in (m["id"] as? String).map { LLMModel(id: $0, displayName: m["display_name"] as? String) } }
            after = (obj["has_more"] as? Bool) == true ? obj["last_id"] as? String : nil
        } while after != nil && models.count < 1000
        return models
    }

    /// 拒否時にサーバー側で別モデルへ切り替える機能（対応モデルのみ）
    static func supportsServerFallback(_ model: String) -> Bool {
        ["claude-opus-5-5", "claude-opus-5", "claude-fable-5-1", "claude-fable-5-2", "claude-sonnet-5-5"].contains(model)
    }

    public func structuredJSON(system: String, messages: [LLMMessage], schemaName: String, schema: [String: Any],
                               model: String, maxTokens: Int, timeout: TimeInterval) async throws -> String {
        guard !apiKey.isEmpty else { throw LLMError.missingKey }
        guard !model.isEmpty else { throw LLMError.missingModel }
        var body: [String: Any] = [
            "model": model,
            "max_tokens": maxTokens,
            "system": system,
            "messages": messages.map { m -> [String: Any] in
                guard let prefix = m.cachedPrefix else { return ["role": m.role.rawValue, "content": m.text] }
                // 1時間のキャッシュ：走行中の一言は数分〜20分おきなので、5分では切れる
                return ["role": m.role.rawValue, "content": [
                    ["type": "text", "text": prefix, "cache_control": ["type": "ephemeral", "ttl": "1h"]],
                    ["type": "text", "text": m.text],
                ]]
            },
            "output_config": ["format": ["type": "json_schema", "schema": schema]],
        ]
        var r = request("messages", method: "POST")
        r.timeoutInterval = timeout
        if Self.supportsServerFallback(model) {
            body["fallbacks"] = "default"
            r.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        }
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, _) = try await LLMHTTP.send(http, r)
        return try Self.extractText(data)
    }

    static func extractText(_ data: Data) throws -> String {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw LLMError.invalidResponse("JSONではありません") }
        let stop = obj["stop_reason"] as? String
        if stop == "refusal" {
            let d = obj["stop_details"] as? [String: Any]
            throw LLMError.refused(d?["explanation"] as? String)
        }
        if let u = obj["usage"] as? [String: Any] {
            let i = u["input_tokens"] as? Int ?? 0, cr = u["cache_read_input_tokens"] as? Int ?? 0, cw = u["cache_creation_input_tokens"] as? Int ?? 0
            LLMUsageLog.shared.add(LLMUsage(model: obj["model"] as? String ?? "", input: i + cr + cw, cachedInput: cr, output: u["output_tokens"] as? Int ?? 0, cacheWrite: cw))
        }
        if stop == "max_tokens" { throw LLMError.truncated }
        let content = obj["content"] as? [[String: Any]] ?? []
        let text = content.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
        guard !text.isEmpty else { throw LLMError.invalidResponse("テキストがありません") }
        return text
    }
}

/// OpenAI Responses API（公式REST）。https://developers.openai.com/api/docs
public struct OpenAIClient: LLMClient {
    public let provider = LLMProvider.openAI
    let apiKey: String
    let http: HTTPClient
    let base = URL(string: "https://api.openai.com/v1/")!
    public static let suggestedModel = "gpt-5.4"
    public static let suggestedRunModel = "gpt-5.4"

    public init(apiKey: String, http: HTTPClient = URLSessionHTTPClient()) {
        self.apiKey = apiKey
        self.http = http
    }

    func request(_ path: String, method: String = "GET") -> URLRequest {
        var r = URLRequest(url: base.appendingPathComponent(path), timeoutInterval: 120)
        r.httpMethod = method
        r.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return r
    }

    public func listModels() async throws -> [LLMModel] {
        guard !apiKey.isEmpty else { throw LLMError.missingKey }
        let (data, _) = try await LLMHTTP.send(http, request("models"))
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any], let arr = obj["data"] as? [[String: Any]] else {
            throw LLMError.invalidResponse("models")
        }
        return arr.compactMap { ($0["id"] as? String).map { LLMModel(id: $0) } }.sorted { $0.id < $1.id }
    }

    public func structuredJSON(system: String, messages: [LLMMessage], schemaName: String, schema: [String: Any],
                               model: String, maxTokens: Int, timeout: TimeInterval) async throws -> String {
        guard !apiKey.isEmpty else { throw LLMError.missingKey }
        guard !model.isEmpty else { throw LLMError.missingModel }
        let input: [[String: Any]] = [["role": "developer", "content": system]] + messages.map { ["role": $0.role.rawValue, "content": $0.fullText] }
        let body: [String: Any] = [
            "model": model,
            "input": input,
            "text": ["format": ["type": "json_schema", "name": schemaName, "schema": schema, "strict": true]],
            "max_output_tokens": maxTokens,
            "store": false,
        ]
        var r = request("responses", method: "POST")
        r.timeoutInterval = timeout
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, _) = try await LLMHTTP.send(http, r)
        return try Self.extractText(data)
    }

    static func extractText(_ data: Data) throws -> String {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw LLMError.invalidResponse("JSONではありません") }
        if let u = obj["usage"] as? [String: Any] {
            let cached = (u["input_tokens_details"] as? [String: Any])?["cached_tokens"] as? Int ?? 0
            LLMUsageLog.shared.add(LLMUsage(model: obj["model"] as? String ?? "", input: u["input_tokens"] as? Int ?? 0, cachedInput: cached, output: u["output_tokens"] as? Int ?? 0))
        }
        if obj["status"] as? String == "incomplete" { throw LLMError.truncated }
        let output = obj["output"] as? [[String: Any]] ?? []
        // 新しいモデルは途中の言葉（phase: commentary）と最終の答え（final_answer）を別のメッセージで返すことがある。最終の答えだけを読む
        let messages = output.filter { $0["type"] as? String == "message" }
        let finals = messages.filter { $0["phase"] as? String == "final_answer" }
        var text = ""
        for item in (finals.isEmpty ? messages.suffix(1) : finals.suffix(1)) {
            for c in item["content"] as? [[String: Any]] ?? [] {
                if c["type"] as? String == "refusal" { throw LLMError.refused(c["refusal"] as? String) }
                if c["type"] as? String == "output_text", let t = c["text"] as? String { text += t }
            }
        }
        guard !text.isEmpty else { throw LLMError.invalidResponse("テキストがありません") }
        return text
    }
}

/// 設定（秘密情報以外）。UserDefaults に保存
public struct LLMSettings: Codable, Hashable, Sendable {
    public var provider: LLMProvider
    /// 走った後（チャット）と走る前（読み上げ方）に使うモデル
    public var modelIDs: [LLMProvider: String]
    /// 走行中のコーチに使う速いモデル
    public var runModelIDs: [LLMProvider: String]

    public init(provider: LLMProvider = .anthropic,
                modelIDs: [LLMProvider: String] = [.anthropic: AnthropicClient.suggestedModel, .openAI: OpenAIClient.suggestedModel],
                runModelIDs: [LLMProvider: String] = [.anthropic: AnthropicClient.suggestedRunModel, .openAI: OpenAIClient.suggestedRunModel]) {
        self.provider = provider
        self.modelIDs = modelIDs
        self.runModelIDs = runModelIDs
    }

    public var currentModel: String { modelIDs[provider] ?? "" }
    public var currentRunModel: String { runModelIDs[provider] ?? "" }

    static let defaultsKey = "llmSettings.run.v1"

    /// 既定を変えたときに、保存済みの設定を一度だけ新しい既定へ寄せるための版
    static let defaultsVersionKey = "llmSettings.run.defaultsVersion"
    static let defaultsVersion = 2

    public static func load(_ defaults: UserDefaults = .standard) -> LLMSettings {
        guard let d = defaults.data(forKey: defaultsKey), var s = try? JSONDecoder().decode(LLMSettings.self, from: d) else {
            defaults.set(defaultsVersion, forKey: defaultsVersionKey)
            return LLMSettings()
        }
        // 版2（2026-12-25）：既定を Anthropic・走行中 claude-opus-5-6 に変えた。前の既定のままのものだけ寄せる
        if defaults.integer(forKey: defaultsVersionKey) < 2 {
            if s.provider == .openAI { s.provider = .anthropic }
            if s.runModelIDs[.anthropic] == "claude-sonnet-5-6" || s.runModelIDs[.anthropic] == nil { s.runModelIDs[.anthropic] = AnthropicClient.suggestedRunModel }
            if s.modelIDs[.anthropic] == nil { s.modelIDs[.anthropic] = AnthropicClient.suggestedModel }
            s.save(defaults)
            defaults.set(defaultsVersion, forKey: defaultsVersionKey)
        }
        return s
    }

    public func save(_ defaults: UserDefaults = .standard) {
        if let d = try? JSONEncoder().encode(self) { defaults.set(d, forKey: Self.defaultsKey) }
    }
}

public enum LLMFactory {
    public static func client(for provider: LLMProvider, secrets: SecretStore, http: HTTPClient = URLSessionHTTPClient()) throws -> LLMClient {
        guard let key = try secrets.read(provider.keychainKey), !key.isEmpty else { throw LLMError.missingKey }
        switch provider {
        case .anthropic: return BudgetedLLMClient(AnthropicClient(apiKey: key, http: http))
        case .openAI: return BudgetedLLMClient(OpenAIClient(apiKey: key, http: http))
        }
    }
}

