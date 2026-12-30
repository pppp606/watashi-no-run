import Foundation
import SeriesShared

extension SeriesKeychain: SecretStore {}

/// API キーはシリーズ共有のキーチェーン（私のAPI が管理）から読む。
/// 共有の場所になく、このアプリだけの場所（前の版で保存したキー）にあれば、共有の場所へ写してから返す
public struct SeriesSecretStore: SecretStore {
    let shared: SecretStore
    let legacy: SecretStore

    public init(shared: SecretStore = SeriesKeychain(), legacy: SecretStore = KeychainStore()) {
        self.shared = shared
        self.legacy = legacy
    }

    /// key は LLMProvider.keychainKey（"apiKey.anthropic" など）。共有の名前と同じ
    public func read(_ key: String) throws -> String? {
        var failure: Error?
        do {
            if let v = try shared.read(key), !v.isEmpty {
                Self.log(key, source: "shared")
                return v
            }
        } catch { failure = error }
        guard let old = try legacy.read(key), !old.isEmpty else {
            Self.log(key, source: "none", failure)
            return nil
        }
        // 共有の場所に「ない」と分かったときだけ写す。読めなかっただけのときに写すと、新しいキーを古いキーで上書きしかねない
        if failure == nil { try? shared.write(key, value: old) }
        Self.log(key, source: "legacy", failure)
        return old
    }

    /// 利用状況のログ：キーをどこから読んだか（認証に失敗したときの切り分け用）。キーの中身や長さは書かない
    private static func log(_ key: String, source: String, _ failure: Error? = nil) {
        var f: [String: SeriesLogValue] = ["name": .tag(of: key), "source": .tag(of: source)]
        if let failure {
            if case SeriesKeychain.KeychainError.status(let s) = failure { f["sharedStatus"] = .int(Int(s)) }
            else { f["sharedError"] = .tag(of: SeriesLog.kind(of: failure)) }
        }
        SeriesLog.event("llm_key", f)
    }

    public func write(_ key: String, value: String) throws { try shared.write(key, value: value) }

    public func delete(_ key: String) throws {
        try shared.delete(key)
        try? legacy.delete(key)
    }
}

/// 月の上限に達していたら呼ばない LLM。上限は私のAPI で決める
public struct BudgetedLLMClient: LLMClient {
    let inner: LLMClient
    let isOver: @Sendable () -> Bool
    public init(_ inner: LLMClient, isOver: @escaping @Sendable () -> Bool = { SeriesBudget.isOver() }) {
        self.inner = inner
        self.isOver = isOver
    }
    public var provider: LLMProvider { inner.provider }
    public func listModels() async throws -> [LLMModel] { try await inner.listModels() }
    public func structuredJSON(system: String, messages: [LLMMessage], schemaName: String, schema: [String: Any],
                               model: String, maxTokens: Int, timeout: TimeInterval) async throws -> String {
        if isOver() {
            SeriesLog.llm(purpose: schemaName, model: model, seconds: 0, result: "overBudget")
            throw LLMError.overBudget
        }
        // 利用状況のログ：用途（スキーマ名）、モデル、かかった時間、結果（トークン数は利用の記録の側で書く）
        let start = Date()
        do {
            let out = try await inner.structuredJSON(system: system, messages: messages, schemaName: schemaName, schema: schema,
                                                     model: model, maxTokens: maxTokens, timeout: timeout)
            SeriesLog.llm(purpose: schemaName, model: model, seconds: Date().timeIntervalSince(start), result: "ok")
            return out
        } catch {
            SeriesLog.llm(purpose: schemaName, model: model, seconds: Date().timeIntervalSince(start), result: SeriesLog.kind(of: error))
            if let r = (error as? LLMError)?.rejectionReason { SeriesLog.event("llm_rejected", ["reason": .tag(of: r)]) }
            throw error
        }
    }
}
