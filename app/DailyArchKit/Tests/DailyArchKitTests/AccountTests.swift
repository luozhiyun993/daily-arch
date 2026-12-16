import XCTest
@testable import DailyArchKit

private let server = URL(string: "http://127.0.0.1:8080")!
private let credentials = Credentials(serverURL: server, userID: "u1", deviceID: "d1", deviceCredential: "dadev_x")
private let session = StubTransport.Reply(status: 201, body: #"{"session_token":"dases_1","expires_at":"2026-12-17T00:00:00Z","user_id":"u1","device_id":"d1"}"#)

// 这几段 JSON 是从真实服务端的响应里抄来的形状。
private let freeServer = #"{"ai_configured":true,"default_tier":"free","plan":{"tier":"free","push_per_day":20,"ai":false,"translate":false},"registration":"open"}"#
private let plainServer = #"{"ai_configured":false,"default_tier":"paid","plan":{"tier":"paid","push_per_day":null,"ai":true,"translate":true},"registration":"code"}"#

final class AccountTests: XCTestCase {
    func testServerInfo() async throws {
        let transport = StubTransport([
            .init(status: 200, body: freeServer), .init(status: 200, body: plainServer),
            .init(status: 404, body: #"{"error":{"code":"not_found","message":"no such endpoint"}}"#),
            .init(status: 500, body: "{}"),
        ])
        let free = try await Onboarding.serverInfo(server: server, transport: transport)
        XCTAssertEqual(free, ServerInfo(
            registration: "open", defaultTier: "free",
            plan: Plan(tier: "free", pushPerDay: 20, ai: false, translate: false), aiConfigured: true))
        XCTAssertEqual(transport.requests[0].url?.path, "/v1/server")
        XCTAssertNil(transport.requests[0].value(forHTTPHeaderField: "Authorization"))

        let plain = try await Onboarding.serverInfo(server: server, transport: transport)
        XCTAssertEqual(plain?.registration, "code")
        XCTAssertNil(plain?.plan.pushPerDay)

        // 旧服务端没有这个接口：不是错，只是没有说明
        let legacy = try await Onboarding.serverInfo(server: server, transport: transport)
        XCTAssertNil(legacy)
        // 别的错照常抛出来
        do {
            _ = try await Onboarding.serverInfo(server: server, transport: transport)
            XCTFail("expected an error")
        } catch {}
    }

    func testRegisterWithoutACode() async throws {
        let created = #"{"user_id":"u9","device":{"id":"d9","name":"Mac","platform":"macos"},"device_credential":"dadev_new","recovery_code":"da-rec-aaaa","plan":{"tier":"free","push_per_day":20,"ai":false,"translate":false}}"#
        let transport = StubTransport([.init(status: 201, body: created)])
        let registered = try await Onboarding.register(
            server: server, registrationCode: "", deviceName: "Mac", platform: "macos", transport: transport)
        XCTAssertEqual(registered.credentials.userID, "u9")
        XCTAssertEqual(registered.recoveryCode, "da-rec-aaaa")
    }

    func testAccount() async throws {
        let transport = StubTransport([
            session,
            .init(status: 200, body: #"{"user_id":"u1","default_tier":"free","ai_configured":true,"plan":{"tier":"free","push_per_day":20,"ai":false,"translate":false}}"#),
            .init(status: 404, body: #"{"error":{"code":"not_found","message":"no such endpoint"}}"#),
        ])
        let client = APIClient(credentials: credentials, transport: transport)
        let account = try await client.account()
        XCTAssertEqual(account?.userId, "u1")
        XCTAssertEqual(account?.plan.title, "免费账户")
        XCTAssertEqual(account?.tiered, true)
        XCTAssertEqual(account?.askLocked, true)
        XCTAssertEqual(account?.translateLocked, true)
        XCTAssertEqual(account?.limits, ["你的 Agent 每天最多推送 20 条内容", "不能用 AI：提问、改写和选中翻译"])
        XCTAssertEqual(transport.requests.last?.url?.path, "/v1/account")

        let legacy = try await client.account()
        XCTAssertNil(legacy)
    }

    func testLimitsFollowWhatTheServerSays() {
        let paid = Plan(tier: "paid", pushPerDay: nil, ai: true, translate: true)
        XCTAssertEqual(paid.limits(aiConfigured: true), [])
        XCTAssertEqual(paid.title, "付费账户")

        // 服务器没配 AI：谁都用不了，不算等级的区别
        let free = Plan(tier: "free", pushPerDay: 20, ai: false, translate: false)
        XCTAssertEqual(free.limits(aiConfigured: false), ["你的 Agent 每天最多推送 20 条内容"])
        XCTAssertEqual(Plan(tier: "free", pushPerDay: nil, ai: false, translate: true).limits(aiConfigured: true),
                       ["不能向 AI 提问、让 AI 改写"])
        XCTAssertEqual(Plan(tier: "free", pushPerDay: 5, ai: true, translate: false).limits(aiConfigured: true),
                       ["你的 Agent 每天最多推送 5 条内容", "不能用选中翻译"])

        // 自己搭的、不分级的服务器：界面上不提免费和付费
        let own = Account(userId: "u", plan: paid, defaultTier: "paid", aiConfigured: false)
        XCTAssertFalse(own.tiered)
        XCTAssertFalse(own.askLocked)
        // 分级的服务器上的付费用户
        XCTAssertTrue(Account(userId: "u", plan: paid, defaultTier: "free", aiConfigured: true).tiered)
        // 服务器没配 AI 时不说「付费才能用」，那是另一回事
        XCTAssertFalse(Account(userId: "u", plan: free, defaultTier: "free", aiConfigured: false).askLocked)
    }

    func testUpgradeRequiredMessage() {
        let error = APIError.server(status: 403, code: "upgrade_required", message: "asking the AI is for paid accounts on this server")
        XCTAssertEqual(error.message, "这是付费账户的功能。在「我的 › 账户」里可以看到怎么开通。")
    }

    func testQuotaWithAndWithoutATotal() throws {
        let new = #"{"date":"2026-12-16","resets_at":"2026-12-16T16:00:00Z","tier":"free","quota":{"brief":{"limit":20,"used":1,"remaining":19}},"total":{"limit":20,"used":3,"remaining":17},"storage":{"limit":2000,"used":3,"remaining":1997}}"#
        let old = #"{"date":"2026-12-16","resets_at":"2026-12-16T16:00:00Z","quota":{"brief":{"limit":20,"used":1,"remaining":19}},"storage":{"limit":2000,"used":3,"remaining":1997}}"#
        XCTAssertEqual(try ServerJSON.decode(PushQuota.self, from: Data(new.utf8)).total?.limit, 20)
        XCTAssertNil(try ServerJSON.decode(PushQuota.self, from: Data(old.utf8)).total)
    }

    func testPresetServer() {
        XCTAssertNil(ServerAddress.preset(nil))
        XCTAssertNil(ServerAddress.preset(""))
        XCTAssertNil(ServerAddress.preset("  "))
        XCTAssertEqual(ServerAddress.preset("arch.example.com")?.absoluteString, "https://arch.example.com")
        XCTAssertEqual(ServerAddress.preset("https://arch.example.com/")?.absoluteString, "https://arch.example.com")
        XCTAssertEqual(ServerAddress.preset("127.0.0.1:8080")?.absoluteString, "http://127.0.0.1:8080")
        // 公网地址不接受明文
        XCTAssertNil(ServerAddress.preset("http://arch.example.com"))
    }
}
