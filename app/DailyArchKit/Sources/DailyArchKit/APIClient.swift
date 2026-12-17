import Foundation

/// 接口调用可能出的错。`message` 是可以直接显示给用户的中文。
public enum APIError: Error, Equatable, Sendable {
    /// 没连上服务端（没网、地址不对、服务没开）。
    case transport(String)
    /// 服务端明确拒绝，带错误码。
    case server(status: Int, code: String, message: String)
    /// 响应不是预期的格式。
    case decoding(String)
    /// 这台设备已被移除，需要重新关联。
    case signedOut

    public var message: String {
        switch self {
        case .transport(let detail):
            return "连不上服务器。\(detail)"
        case .server(_, let code, let message):
            return Self.friendly[code] ?? message
        case .decoding:
            return "服务器返回的内容看不懂，可能需要更新 App。"
        case .signedOut:
            return "这台设备已被移除，需要重新关联。"
        }
    }

    private static let friendly: [String: String] = [
        "invalid_registration_code": "注册口令不对。",
        "registration_closed": "这台服务器不接受新用户。",
        "invalid_code": "关联码不对、已过期或已经用过。",
        "too_many_attempts": "输错次数太多，请过 10 分钟再试。",
        "dict_not_loaded": "服务器上还没有导入词典。",
        "limit_reached": "已经到上限了，先删掉不用的。",
        "storage_full": "存满了，先清理一些旧内容。",
        "writes_disabled": "服务器暂时关闭了写入。",
        "rate_limited": "操作太频繁，请稍后再试。",
        "not_found": "没有找到这条内容，可能已被撤回。",
        "account_disabled": "这个账户被服务器的管理员停用了。本机的数据还在，恢复之后照常能用。",
        "ai_disabled": "这台服务器现在没有开 AI（要服务器的管理员在后台配置或者打开）。",
        "ai_unsupported": "服务器的版本还不支持提问，需要先更新服务端。",
        "ai_quota_exceeded": "今天的提问次数用完了，明天再问。",
        "ai_bad_key": "服务器上配置的 AI 密钥不对。",
        "ai_no_balance": "AI 账户的余额用完了。",
        "ai_busy": "AI 服务正忙，过一会儿再试。",
        "ai_unavailable": "服务器暂时连不上 AI 服务。",
        "ai_interrupted": "回答中断了。",
        "ai_empty": "AI 这次没有给出回答，再问一次试试。",
        "ai_too_long": "回答太长，到了服务器设的上限，后面的没有了。",
        "upgrade_required": "这是付费账户的功能。在「我的 › 账户」里可以看到怎么开通。",
        "quota_exceeded": "今天的推送配额用完了，明天再推。",
    ]
}

/// 发请求的最小接口，测试时可以替换成假的。
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
    /// 按行读响应体，用于边生成边传回来的接口。
    /// （必须是协议的要求而不只是扩展里的方法：否则通过协议类型调用时，永远走下面那个默认实现。）
    func lines(_ request: URLRequest) async throws -> (AsyncThrowingStream<String, Error>, HTTPURLResponse)
}

extension HTTPTransport {
    /// 默认实现等整个响应到了再拆行（测试里的假传输用它）；URLSession 是真的边收边给。
    public func lines(_ request: URLRequest) async throws -> (AsyncThrowingStream<String, Error>, HTTPURLResponse) {
        let (data, response) = try await send(request)
        let text = String(decoding: data, as: UTF8.self)
        return (AsyncThrowingStream { continuation in
            for line in text.split(whereSeparator: \.isNewline) { continuation.yield(String(line)) }
            continuation.finish()
        }, response)
    }
}

extension URLSession: HTTPTransport {
    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        return (data, http)
    }

    public func lines(_ request: URLRequest) async throws -> (AsyncThrowingStream<String, Error>, HTTPURLResponse) {
        let (bytes, response) = try await bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        let stream = AsyncThrowingStream<String, Error> { continuation in
            let task = Task {
                do {
                    for try await line in bytes.lines { continuation.yield(line) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            // 不再读了（用户点了停止）就断开连接，服务端随之停掉上游的生成
            continuation.onTermination = { _ in task.cancel() }
        }
        return (stream, http)
    }
}

private struct ErrorEnvelope: Decodable {
    struct Body: Decodable {
        let code: String
        let message: String?
    }
    let error: Body
}

/// 不带身份的底层请求：拼地址、发请求、把非 2xx 变成 APIError。
enum HTTP {
    static func request(
        _ method: String, _ base: URL, _ path: String,
        query: [URLQueryItem] = [], body: Data? = nil, bearer: String? = nil,
        transport: HTTPTransport
    ) async throws -> Data {
        let request = try makeRequest(method, base, path, query: query, body: body, bearer: bearer, timeout: 15)
        let started = Date()
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.send(request)
        } catch {
            Log.api.error("\(method, privacy: .public) \(path, privacy: .public) 没连上: \(error.localizedDescription, privacy: .public)")
            throw APIError.transport(error.localizedDescription)
        }
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        guard (200..<300).contains(response.statusCode) else {
            let error = failure(status: response.statusCode, body: data)
            if case .server(let status, let code, _) = error {
                // 401 是会话到期，马上会换一个新的重试，不算出错
                Log.api.log(
                    level: status == 401 ? .info : .error,
                    "\(method, privacy: .public) \(path, privacy: .public) → \(status) \(code, privacy: .public) \(ms)ms")
            }
            throw error
        }
        Log.api.info("\(method, privacy: .public) \(path, privacy: .public) → \(response.statusCode) \(ms)ms \(data.count)B")
        return data
    }

    /// 非 2xx 的响应变成 APIError。
    static func failure(status: Int, body: Data) -> APIError {
        if let envelope = try? JSONDecoder().decode(ErrorEnvelope.self, from: body) {
            return .server(
                status: status, code: envelope.error.code,
                message: envelope.error.message ?? "请求失败（\(status)）")
        }
        return .server(status: status, code: "http_\(status)", message: "请求失败（\(status)）")
    }

    static func makeRequest(
        _ method: String, _ base: URL, _ path: String,
        query: [URLQueryItem] = [], body: Data? = nil, bearer: String? = nil, timeout: TimeInterval
    ) throws -> URLRequest {
        guard var components = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false) else {
            throw APIError.transport("服务器地址不对。")
        }
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else { throw APIError.transport("服务器地址不对。") }

        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let bearer {
            request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do {
            return try ServerJSON.decode(type, from: data)
        } catch {
            throw APIError.decoding(String(describing: error))
        }
    }
}

/// 首次启动时的两条路：新建用户，或关联到已有用户。
public enum Onboarding {
    private struct DeviceInfo: Encodable {
        let name: String
        let platform: String
    }

    private struct DeviceOut: Decodable {
        let id: String
    }

    private struct LinkResult: Decodable {
        let userId: String
        let device: DeviceOut
        let deviceCredential: String
        let recoveryCode: String?
    }

    /// 问服务器怎么收新用户、新账户有什么限制。还没有这个接口的旧服务端返回 nil（那种服务器一定要注册口令，也不分级）。
    public static func serverInfo(
        server: URL, transport: HTTPTransport = URLSession.shared
    ) async throws -> ServerInfo? {
        do {
            return try HTTP.decode(ServerInfo.self, try await HTTP.request("GET", server, "v1/server", transport: transport))
        } catch APIError.server(let status, _, _) where status == 404 {
            return nil
        }
    }

    /// 新建用户。返回这台设备的凭证和恢复码；恢复码只有这一次机会看到。
    /// 服务器开放注册时口令可以是空的。
    public static func register(
        server: URL, registrationCode: String, deviceName: String, platform: String,
        transport: HTTPTransport = URLSession.shared
    ) async throws -> (credentials: Credentials, recoveryCode: String) {
        struct Body: Encodable {
            let registrationCode: String
            let device: DeviceInfo
        }
        let body = try ServerJSON.encode(Body(
            registrationCode: registrationCode, device: .init(name: deviceName, platform: platform)))
        let data = try await HTTP.request("POST", server, "v1/users", body: body, transport: transport)
        let result = try HTTP.decode(LinkResult.self, data)
        return (
            Credentials(serverURL: server, userID: result.userId, deviceID: result.device.id,
                        deviceCredential: result.deviceCredential),
            result.recoveryCode ?? ""
        )
    }

    /// 用关联码或恢复码把这台设备绑到已有用户上。两种码靠前缀区分。
    public static func link(
        server: URL, code: String, deviceName: String, platform: String,
        transport: HTTPTransport = URLSession.shared
    ) async throws -> Credentials {
        struct Body: Encodable {
            var code: String?
            var recoveryCode: String?
            let device: DeviceInfo
        }
        let normalized = code.lowercased().filter { !$0.isWhitespace }
        var payload = Body(device: .init(name: deviceName, platform: platform))
        if normalized.hasPrefix("da-rec-") {
            payload.recoveryCode = normalized
        } else {
            payload.code = normalized
        }
        let data = try await HTTP.request(
            "POST", server, "v1/devices/link", body: try ServerJSON.encode(payload), transport: transport)
        let result = try HTTP.decode(LinkResult.self, data)
        return Credentials(serverURL: server, userID: result.userId, deviceID: result.device.id,
                           deviceCredential: result.deviceCredential)
    }
}

/// 已关联设备的接口调用。会话令牌过期时自动用设备凭证换新的。
public actor APIClient {
    private let credentials: Credentials
    private let transport: HTTPTransport
    private var session: String?

    public init(credentials: Credentials, transport: HTTPTransport = URLSession.shared) {
        self.credentials = credentials
        self.transport = transport
    }

    private struct SessionOut: Decodable {
        let sessionToken: String
    }

    private func renewSession() async throws -> String {
        struct Body: Encodable {
            let deviceCredential: String
        }
        do {
            let data = try await HTTP.request(
                "POST", credentials.serverURL, "v1/sessions",
                body: try ServerJSON.encode(Body(deviceCredential: credentials.deviceCredential)),
                transport: transport)
            let token = try HTTP.decode(SessionOut.self, data).sessionToken
            session = token
            return token
        } catch APIError.server(let status, _, _) where status == 401 {
            throw APIError.signedOut
        }
    }

    /// 带会话令牌发请求。遇到 401 说明会话过期，换一次新的再试；再不行就是设备被移除了。
    private func authorized(
        _ method: String, _ path: String, query: [URLQueryItem] = [], body: Data? = nil
    ) async throws -> Data {
        let token: String
        if let session {
            token = session
        } else {
            token = try await renewSession()
        }
        do {
            return try await HTTP.request(
                method, credentials.serverURL, path, query: query, body: body, bearer: token, transport: transport)
        } catch APIError.server(let status, _, _) where status == 401 {
            let fresh = try await renewSession()
            do {
                return try await HTTP.request(
                    method, credentials.serverURL, path, query: query, body: body, bearer: fresh, transport: transport)
            } catch APIError.server(let status, _, _) where status == 401 {
                throw APIError.signedOut
            }
        }
    }

    /// 在服务端移除这台设备。之后它的凭证和会话都失效。
    public func removeThisDevice() async throws {
        _ = try await authorized("DELETE", "v1/devices/\(credentials.deviceID)")
        session = nil
    }

    /// 某一天的一卒和日读，返回原始 JSON（方便原样缓存）。`day` 为 nil 表示服务端的今天。
    public func dailyData(day: String?) async throws -> Data {
        let query = day.map { [URLQueryItem(name: "date", value: $0)] } ?? []
        return try await authorized("GET", "v1/daily", query: query)
    }

    /// 一条内容的全文，返回原始 JSON。
    public func contentData(id: String) async throws -> Data {
        try await authorized("GET", "v1/contents/\(id)")
    }

    // MARK: 词典与实战

    /// 查一个词，返回原始 JSON。
    public func dictData(word: String) async throws -> Data {
        try await authorized("GET", "v1/dict/\(word)")
    }

    public func tracksData() async throws -> Data {
        try await authorized("GET", "v1/tracks")
    }

    public func sceneData(id: String) async throws -> Data {
        try await authorized("GET", "v1/scenes/\(id)")
    }

    // MARK: 账户

    /// 这个用户是哪一级、能做什么。还没有这个接口的旧服务端返回 nil。
    public func account() async throws -> Account? {
        do {
            return try HTTP.decode(Account.self, try await authorized("GET", "v1/account"))
        } catch APIError.server(let status, _, _) where status == 404 {
            return nil
        }
    }

    // MARK: 设备

    public func devices() async throws -> [Device] {
        struct Out: Decodable { let devices: [Device] }
        return try HTTP.decode(Out.self, try await authorized("GET", "v1/devices")).devices
    }

    /// 生成一次性关联码，10 分钟内有效。
    public func createLinkCode() async throws -> LinkCode {
        try HTTP.decode(LinkCode.self, try await authorized("POST", "v1/link-codes"))
    }

    public func removeDevice(id: String) async throws {
        _ = try await authorized("DELETE", "v1/devices/\(id)")
    }

    /// 重置恢复码，旧码立即作废。
    public func resetRecoveryCode() async throws -> String {
        struct Out: Decodable { let recoveryCode: String }
        return try HTTP.decode(Out.self, try await authorized("POST", "v1/recovery-code")).recoveryCode
    }

    // MARK: Agent 接入

    public func tokens() async throws -> (tokens: [AgentToken], max: Int) {
        struct Out: Decodable {
            let tokens: [AgentToken]
            let max: Int
        }
        let out = try HTTP.decode(Out.self, try await authorized("GET", "v1/tokens"))
        return (out.tokens, out.max)
    }

    /// 创建访问令牌。返回的令牌明文只有这一次机会看到。
    public func createToken(name: String, scopes: [String]) async throws -> (secret: String, info: AgentToken) {
        struct Body: Encodable {
            let name: String
            let scopes: [String]
        }
        struct Out: Decodable {
            let token: String
            let info: AgentToken
        }
        let data = try await authorized("POST", "v1/tokens", body: try ServerJSON.encode(Body(name: name, scopes: scopes)))
        let out = try HTTP.decode(Out.self, data)
        return (out.token, out.info)
    }

    public func revokeToken(id: String) async throws {
        _ = try await authorized("DELETE", "v1/tokens/\(id)")
    }

    public func quota() async throws -> PushQuota {
        try HTTP.decode(PushQuota.self, try await authorized("GET", "v1/push/quota"))
    }

    public func pushLogs() async throws -> [PushLogEntry] {
        struct Out: Decodable { let logs: [PushLogEntry] }
        return try HTTP.decode(Out.self, try await authorized("GET", "v1/push/logs")).logs
    }

    // MARK: 选中文字的翻译

    /// 把选中的一句话或一段短语翻译成中文。context 是它所在的句子或段落，只用来帮 AI 理解。
    public func translate(_ text: String, context: String? = nil, title: String? = nil) async throws -> String {
        struct In: Encodable {
            let text: String
            let context: String?
            let title: String?
        }
        struct Out: Decodable { let zh: String }
        let body = try ServerJSON.encode(In(text: text, context: context, title: title))
        return try HTTP.decode(Out.self, try await authorized("POST", "v1/ai/translate", body: body)).zh
    }

    // MARK: 划词提问

    /// 就划出的一段文字向 AI 提问。返回的流一段一段给出回答的文字，回答完整结束时正常结束；
    /// 中途断了会抛错（已经给出的文字仍然有效）。不再读这个流，请求就会取消。
    public func ask(_ question: AskRequest) async throws -> AsyncThrowingStream<String, Error> {
        let body = try ServerJSON.encode(question)
        var token: String
        if let session {
            token = session
        } else {
            token = try await renewSession()
        }
        for attempt in 0..<2 {
            // 两段文字之间可能隔很久（上游在排队或者在思考），所以超时放得很宽
            let request = try HTTP.makeRequest(
                "POST", credentials.serverURL, "v1/ai/ask", body: body, bearer: token, timeout: 120)
            let lines: AsyncThrowingStream<String, Error>
            let response: HTTPURLResponse
            do {
                (lines, response) = try await transport.lines(request)
            } catch {
                throw APIError.transport(error.localizedDescription)
            }
            if response.statusCode == 401 {
                // 会话过期：换一次新的再试；再不行就是设备被移除了
                guard attempt == 0 else { throw APIError.signedOut }
                token = try await renewSession()
                continue
            }
            guard (200..<300).contains(response.statusCode) else {
                var raw = ""
                for try await line in lines { raw += line }
                if response.statusCode == 404 {
                    throw APIError.server(status: 404, code: "ai_unsupported", message: "this server does not support asking")
                }
                throw HTTP.failure(status: response.statusCode, body: Data(raw.utf8))
            }
            return AsyncThrowingStream { continuation in
                let task = Task {
                    do {
                        for try await line in lines {
                            guard line.hasPrefix("data:"),
                                  let event = try? JSONDecoder().decode(AskEvent.self, from: Data(line.dropFirst(5).utf8))
                            else { continue }
                            if let delta = event.delta, !delta.isEmpty { continuation.yield(delta) }
                            if event.done == true {
                                continuation.finish()
                                return
                            }
                            if let error = event.error {
                                continuation.finish(throwing: APIError.server(
                                    status: 200, code: error.code, message: error.message ?? "回答中断了。"))
                                return
                            }
                        }
                        // 没等到结束标记连接就断了
                        continuation.finish(throwing: APIError.server(status: 200, code: "ai_interrupted", message: "回答中断了。"))
                    } catch is CancellationError {
                        continuation.finish(throwing: CancellationError())
                    } catch {
                        continuation.finish(throwing: APIError.transport(error.localizedDescription))
                    }
                }
                continuation.onTermination = { _ in task.cancel() }
            }
        }
        throw APIError.signedOut
    }

    // MARK: 新内容

    /// 上次之后有没有新内容。`since` 为 nil 时只拿游标。
    public func changes(since: String?) async throws -> ContentChanges {
        let query = since.map { [URLQueryItem(name: "since", value: $0)] } ?? []
        return try HTTP.decode(ContentChanges.self, try await authorized("GET", "v1/changes", query: query))
    }
}

extension APIClient: SyncRemote {
    /// 学习数据同步：上传改动，拿回 `since` 之后的全部改动。
    public func sync(since: Int64, changes: [WireChange]) async throws -> SyncResult {
        // 每条记录的 data 是任意 JSON 对象，这里直接拼和拆，不经过 Codable 的字段名转换。
        let payload: [String: Any] = [
            "since": since,
            "changes": try changes.map { change -> [String: Any] in
                var object: [String: Any] = [
                    "kind": change.kind, "id": change.id,
                    "updated_at": ServerJSON.formatDate(change.updatedAt),
                    "data": try JSONSerialization.jsonObject(with: change.data),
                ]
                if change.deleted { object["deleted"] = true }
                return object
            },
        ]
        let data = try await authorized("POST", "v1/sync", body: try JSONSerialization.data(withJSONObject: payload))
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cursor = (root["cursor"] as? NSNumber)?.int64Value,
              let list = root["changes"] as? [[String: Any]] else {
            throw APIError.decoding("sync response")
        }
        var out: [WireChange] = []
        for object in list {
            guard let kind = object["kind"] as? String, let id = object["id"] as? String,
                  let updatedAt = (object["updated_at"] as? String).flatMap(ServerJSON.parseDate),
                  let body = object["data"], JSONSerialization.isValidJSONObject(body) else { continue }
            out.append(WireChange(
                kind: kind, id: id, updatedAt: roundedToMillis(updatedAt), deleted: object["deleted"] as? Bool ?? false,
                data: try JSONSerialization.data(withJSONObject: body)))
        }
        return SyncResult(cursor: cursor, more: root["more"] as? Bool ?? false, changes: out)
    }
}

/// 一次提问：划出的文字、它所在的段落，和这一串到目前为止的问答（最后一条是这次要问的）。
public struct AskRequest: Encodable, Sendable {
    public struct Message: Encodable, Sendable {
        public var role: String
        public var content: String

        public init(role: String, content: String) {
            self.role = role
            self.content = content
        }
    }

    public var quote: String
    public var context: String?
    public var title: String?
    /// 用户的 CEFR 等级，AI 按它决定讲多深。
    public var level: String?
    public var messages: [Message]

    public init(quote: String, context: String? = nil, title: String? = nil, level: String? = nil, messages: [Message]) {
        self.quote = quote
        self.context = context
        self.title = title
        self.level = level
        self.messages = messages
    }

    /// 从一串提问拼出请求。
    public init(thread: AskThread, level: String?) {
        var messages: [Message] = []
        for message in thread.messages {
            let role = message.role.rawValue
            if messages.last?.role == role {
                // 连着两条同一方的（上一问没等到回答）：合成一条，保持一问一答交替
                messages[messages.count - 1].content += "\n" + message.prompt
            } else {
                messages.append(Message(role: role, content: message.prompt))
            }
        }
        // 服务端对一条提问有长度上限（2000 字）
        for index in messages.indices where messages[index].role == "user" {
            messages[index].content = String(messages[index].content.prefix(2000))
        }
        // 服务端对每一项有长度上限，超出的截掉，不让整个请求被拒
        self.init(
            quote: String(thread.quote.prefix(2000)), context: thread.context.map { String($0.prefix(8000)) },
            title: thread.title.map { String($0.prefix(300)) }, level: level, messages: messages)
    }
}

private struct AskEvent: Decodable {
    struct Failure: Decodable {
        let code: String
        let message: String?
    }
    let delta: String?
    let done: Bool?
    let error: Failure?
}

/// 关联到同一个用户的一台设备。
public struct Device: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let platform: String
    public let createdAt: Date
    public let lastSeenAt: Date?
    /// 是不是发请求的这一台。
    public let current: Bool
}

public struct LinkCode: Codable, Hashable, Sendable {
    public let code: String
    public let expiresAt: Date
}

/// Agent 的访问令牌（不含明文）。
public struct AgentToken: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    /// 令牌的末 4 位。
    public let hint: String
    public let scopes: [String]
    public let createdAt: Date
    public let lastUsedAt: Date?
}

public struct PushQuota: Codable, Hashable, Sendable {
    public struct Item: Codable, Hashable, Sendable {
        /// nil 表示不限。
        public let limit: Int?
        public let used: Int
        public let remaining: Int?
    }

    public let date: String
    public let quota: [String: Item]
    /// 各类内容加在一起今天能新建多少：免费账户有上限。旧服务端没有这一项。
    public let total: Item?
    public let storage: Item
}

public struct PushLogEntry: Codable, Identifiable, Hashable, Sendable {
    public let id: Int
    public let token: String?
    public let kind: String
    /// created / updated / deleted / rejected
    public let status: String
    public let reason: String?
    public let externalId: String?
    public let createdAt: Date
}

public struct ContentChanges: Codable, Hashable, Sendable {
    public struct Item: Codable, Identifiable, Hashable, Sendable {
        public let id: String
        public let kind: String
        public let date: String
        public let scope: String
        public let mine: Bool
        public let title: String
        public let notify: Bool
    }

    public let cursor: String
    public let items: [Item]
}
