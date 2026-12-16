import DailyArchKit
import Foundation
import os

/// 选中一句话或一段短语时的中文翻译。内容里没有现成的中文时，问服务端要（服务端转给 AI）。
///
/// 翻译过的记在本机：同一段文字再选中一次不用再问，也不再占当天的次数。
@MainActor
final class Translator {
    enum Failure: Error {
        /// 这台服务器没有翻译：版本太旧，或者没有配 AI。这种情况浮窗里什么都不显示。
        case unavailable
        /// 翻译是付费账户的功能，这个用户是免费账户。浮窗里显示一行说明。
        case locked
        case message(String)
    }

    private struct Entry: Codable {
        var key: String
        var zh: String
    }

    private let client: APIClient
    private let file: URL
    private let onSignedOut: () -> Void
    private var entries: [Entry] = []
    private var index: [String: String] = [:]
    /// 确认过这台服务器不翻译之后先不再问。服务器的 AI 是运营者随时能开关的，
    /// 所以 `AppModel` 问到「AI 开着」时会调 `serverHasAI()` 把它放开。
    private var unavailable = false
    /// 这个用户的等级不能用翻译。`AppModel` 每次问到账户信息都会更新它，开通之后马上能用。
    var locked = false
    private static let capacity = 1500
    /// 这个用户的翻译存在哪：相对 `LocalCaches.root` 的路径。「清除缓存」时要绕开它。
    static func path(userID: String) -> String { "\(userID)/translations.json" }

    init(client: APIClient, userID: String, onSignedOut: @escaping () -> Void) {
        self.client = client
        self.onSignedOut = onSignedOut
        file = LocalCaches.root.appendingPathComponent(Self.path(userID: userID))
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([Entry].self, from: data) {
            entries = saved
            index = Dictionary(saved.map { ($0.key, $0.zh) }, uniquingKeysWith: { _, last in last })
        }
    }

    private static func key(_ text: String, _ context: String?) -> String { text + "\n" + (context ?? "") }

    /// 服务器说它的 AI 现在开着：之前记下的「这台服务器不翻译」作废，下次选中再问一次。
    func serverHasAI() { unavailable = false }

    /// 已经翻译过的，不用等。
    func cached(_ text: String, context: String?) -> String? { index[Self.key(text, context)] }

    func translate(_ text: String, context: String?, title: String?) async throws -> String {
        let key = Self.key(text, context)
        if let known = index[key] { return known }
        if unavailable { throw Failure.unavailable }
        if locked { throw Failure.locked }
        let started = Date()
        do {
            let zh = try await client.translate(text, context: context, title: title)
            Log.ask.info("translated \(text.count) chars in \(Int(Date().timeIntervalSince(started) * 1000))ms")
            remember(key, zh)
            return zh
        } catch APIError.signedOut {
            onSignedOut()
            throw Failure.unavailable
        } catch APIError.server(let status, let code, let message) {
            // 404：服务端还是没有这个接口的旧版本
            if status == 404 || code == "ai_disabled" {
                unavailable = true
                Log.ask.notice("this server does not translate (\(status) \(code, privacy: .public))")
                throw Failure.unavailable
            }
            if code == "upgrade_required" {
                locked = true
                throw Failure.locked
            }
            Log.ask.error("translation failed: \(status) \(code, privacy: .public)")
            throw Failure.message(Self.explain(code: code, fallback: message))
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw Failure.message((error as? APIError)?.message ?? error.localizedDescription)
        }
    }

    private static func explain(code: String, fallback: String) -> String {
        switch code {
        case "ai_quota_exceeded": "今天的翻译次数用完了，明天再来。"
        case "rate_limited": "翻译得太快了，等一会儿再试。"
        case "ai_bad_key": "服务器上的 AI 密钥不对，翻译用不了。"
        case "ai_no_balance": "服务器上的 AI 账户没有余额了。"
        case "ai_busy", "ai_unavailable", "ai_interrupted": "AI 服务暂时没有回应，过一会儿再试。"
        default: fallback
        }
    }

    private func remember(_ key: String, _ zh: String) {
        entries.append(Entry(key: key, zh: zh))
        index[key] = zh
        if entries.count > Self.capacity {
            for old in entries.prefix(entries.count - Self.capacity) { index[old.key] = nil }
            entries.removeFirst(entries.count - Self.capacity)
        }
        let snapshot = entries
        let file = self.file
        Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? JSONEncoder().encode(snapshot).write(to: file, options: .atomic)
        }
    }
}
