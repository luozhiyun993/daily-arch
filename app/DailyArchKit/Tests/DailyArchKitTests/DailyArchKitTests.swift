import XCTest
@testable import DailyArchKit

/// 按顺序回放预先写好的响应，并记下收到的请求。
final class StubTransport: HTTPTransport, @unchecked Sendable {
    struct Reply {
        var status: Int
        var body: String
    }

    private let lock = NSLock()
    private var replies: [Reply]
    private(set) var requests: [URLRequest] = []

    init(_ replies: [Reply]) { self.replies = replies }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let reply: Reply = lock.withLock {
            requests.append(request)
            return replies.isEmpty ? Reply(status: 500, body: "{}") : replies.removeFirst()
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: nil, headerFields: nil)!
        return (Data(reply.body.utf8), response)
    }
}

private let server = URL(string: "http://127.0.0.1:8080")!
private let credentials = Credentials(serverURL: server, userID: "u1", deviceID: "d1", deviceCredential: "dadev_x")

// 下面两段 JSON 是从真实服务端的响应里抄来的形状。
private let dailyJSON = """
{"date":"2026-12-06","briefs":[{"id":"b1","kind":"brief","text":"Small steps add up. Keep going.","zh":"小步也能走远。","level":"A2","source":{"name":"Daily Arch"},"scope":"broadcast","mine":false,"published_at":"2026-12-06T08:20:13.401234Z","sentences":["Small steps add up.","Keep going."]}],"articles":[{"id":"a1","kind":"article","category":"tech","level":"B1","title":"How a URL shortener keeps its keys unique","scope":"personal","mine":true,"published_at":"2026-12-06T08:20:14Z","word_count":280,"minutes":3,"has_zh":true}]}
"""

private let articleJSON = """
{"id":"a1","kind":"article","category":"tech","level":"B1","title":"T","scope":"personal","mine":true,"published_at":"2026-12-06T08:20:14.5Z","word_count":24,"minutes":1,"has_zh":true,"body":"One. Two.\\n\\n- item","zh":"一。二。\\n\\n- 项","zh_aligned":true,"glossary":[{"term":"idempotent","meaning":"幂等的","example":"The write API must be idempotent."},{"term":"collision","meaning":"碰撞"}],"blocks":[{"type":"paragraph","text":"One. Two.","zh":"一。二。","sentences":["One.","Two."]},{"type":"list_item","text":"item","zh":"项","sentences":["item"]},{"type":"table","text":"future block","sentences":[]}]}
"""

final class ModelTests: XCTestCase {
    func testDecodesDaily() throws {
        let daily = try ServerJSON.decode(Daily.self, from: Data(dailyJSON.utf8))
        XCTAssertEqual(daily.date, "2026-12-06")
        XCTAssertFalse(daily.isEmpty)
        XCTAssertEqual(daily.briefs.first?.sentences.count, 2)
        XCTAssertEqual(daily.briefs.first?.mine, false)
        XCTAssertEqual(daily.briefs.first?.source?.name, "Daily Arch")
        let article = try XCTUnwrap(daily.articles.first)
        XCTAssertEqual(article.wordCount, 280)
        XCTAssertEqual(article.minutes, 3)
        XCTAssertTrue(article.hasZh)
        XCTAssertNil(article.source)
    }

    func testDecodesArticleAndUnknownBlockFallsBackToParagraph() throws {
        let article = try ServerJSON.decode(Article.self, from: Data(articleJSON.utf8))
        XCTAssertEqual(article.zhAligned, true)
        XCTAssertEqual(article.glossary?.count, 2)
        XCTAssertNil(article.glossary?[1].example)
        let blocks = try XCTUnwrap(article.blocks)
        XCTAssertEqual(blocks.map(\.kind), [.paragraph, .listItem, .paragraph])
        XCTAssertEqual(blocks[0].zh, "一。二。")
    }

    func testParsesServerDates() throws {
        let plain = try XCTUnwrap(ServerJSON.parseDate("2026-12-06T08:20:14Z"))
        let micro = try XCTUnwrap(ServerJSON.parseDate("2026-12-06T08:20:14.401234Z"))
        let nano = try XCTUnwrap(ServerJSON.parseDate("2026-12-06T16:20:14.123456789+08:00"))
        XCTAssertEqual(micro.timeIntervalSince(plain), 0.401234, accuracy: 0.000001)
        XCTAssertEqual(nano.timeIntervalSince(plain), 0.123456789, accuracy: 0.000001)
        XCTAssertNil(ServerJSON.parseDate("yesterday"))
        XCTAssertNil(ServerJSON.parseDate("2026-12-06T08:20:14.Z"))
    }

    func testCEFR() {
        XCTAssertTrue(CEFR.b1.fits(userLevel: .b1))
        XCTAssertTrue(CEFR.b2.fits(userLevel: .b1))
        XCTAssertFalse(CEFR.c1.fits(userLevel: .b1))
        XCTAssertFalse(CEFR.a2.fits(userLevel: .b1))
        XCTAssertLessThan(CEFR.a2, CEFR.c1)
        XCTAssertNil(CEFR(rawValue: "B3"))
    }

    func testCategoryNames() {
        XCTAssertEqual(Category.displayName("tech"), "科技")
        XCTAssertEqual(Category.displayName("my-topic"), "my-topic")
        XCTAssertEqual(Category.displayName(nil), "未分类")
    }

    func testDayString() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        // 2026-12-06 23:30 UTC 在上海已经是 12 月 7 日
        let date = ServerJSON.parseDate("2026-12-06T23:30:00Z")!
        XCTAssertEqual(DayString.make(date, calendar: calendar), "2026-12-07")
        XCTAssertEqual(DayString.shift("2026-12-31", by: 1, calendar: calendar), "2027-01-01")
        XCTAssertEqual(DayString.shift("2026-03-01", by: -1, calendar: calendar), "2026-02-28")
        XCTAssertNil(DayString.date("not-a-day", calendar: calendar))
    }
}

final class ClientTests: XCTestCase {
    private let sessionOK = StubTransport.Reply(status: 201, body: #"{"session_token":"dasess_1"}"#)
    private let expired = StubTransport.Reply(status: 401, body: #"{"error":{"code":"invalid_session","message":"expired"}}"#)

    func testFetchesSessionThenData() async throws {
        let transport = StubTransport([sessionOK, .init(status: 200, body: dailyJSON)])
        let client = APIClient(credentials: credentials, transport: transport)
        let data = try await client.dailyData(day: "2026-12-06")
        XCTAssertEqual(try ServerJSON.decode(Daily.self, from: data).briefs.count, 1)

        XCTAssertEqual(transport.requests.count, 2)
        XCTAssertEqual(transport.requests[0].url?.path, "/v1/sessions")
        XCTAssertEqual(String(data: transport.requests[0].httpBody ?? Data(), encoding: .utf8), #"{"device_credential":"dadev_x"}"#)
        XCTAssertEqual(transport.requests[1].url?.absoluteString, "http://127.0.0.1:8080/v1/daily?date=2026-12-06")
        XCTAssertEqual(transport.requests[1].value(forHTTPHeaderField: "Authorization"), "Bearer dasess_1")
    }

    func testReusesSession() async throws {
        let transport = StubTransport([sessionOK, .init(status: 200, body: dailyJSON), .init(status: 200, body: articleJSON)])
        let client = APIClient(credentials: credentials, transport: transport)
        _ = try await client.dailyData(day: nil)
        _ = try await client.contentData(id: "a1")
        XCTAssertEqual(transport.requests.map { $0.url!.path }, ["/v1/sessions", "/v1/daily", "/v1/contents/a1"])
        XCTAssertNil(transport.requests[1].url?.query)
    }

    func testRenewsExpiredSessionOnce() async throws {
        let renewed = StubTransport.Reply(status: 201, body: #"{"session_token":"dasess_2"}"#)
        let transport = StubTransport([sessionOK, expired, renewed, .init(status: 200, body: dailyJSON)])
        let client = APIClient(credentials: credentials, transport: transport)
        _ = try await client.dailyData(day: nil)
        XCTAssertEqual(transport.requests.count, 4)
        XCTAssertEqual(transport.requests[3].value(forHTTPHeaderField: "Authorization"), "Bearer dasess_2")
    }

    /// 账户被运营者停用时服务器回 403 account_disabled，不是 401：这不算「设备被移除」，
    /// App 不能因此退出登录、清掉本机的数据；恢复之后要照常能用。
    func testDisabledAccountIsNotSignedOut() async {
        let disabled = StubTransport.Reply(status: 403, body: #"{"error":{"code":"account_disabled","message":"disabled"}}"#)
        // 换会话时就被拒；有会话、请求被拒
        for replies in [[disabled], [sessionOK, disabled]] {
            let client = APIClient(credentials: credentials, transport: StubTransport(replies))
            do {
                _ = try await client.dailyData(day: nil)
                XCTFail("expected an error")
            } catch {
                XCTAssertNotEqual(error as? APIError, .signedOut)
                XCTAssertEqual(error as? APIError, .server(status: 403, code: "account_disabled", message: "disabled"))
                XCTAssertEqual((error as? APIError)?.message.contains("停用"), true)
            }
        }
    }

    func testRemovedDeviceIsSignedOut() async {
        let rejected = StubTransport.Reply(status: 401, body: #"{"error":{"code":"invalid_credential","message":"removed"}}"#)
        let client = APIClient(credentials: credentials, transport: StubTransport([rejected]))
        do {
            _ = try await client.dailyData(day: nil)
            XCTFail("expected signedOut")
        } catch {
            XCTAssertEqual(error as? APIError, .signedOut)
        }
    }

    func testServerErrorCarriesCodeAndFriendlyMessage() async {
        let notFound = StubTransport.Reply(status: 404, body: #"{"error":{"code":"not_found","message":"no such content"}}"#)
        let client = APIClient(credentials: credentials, transport: StubTransport([sessionOK, notFound]))
        do {
            _ = try await client.contentData(id: "gone")
            XCTFail("expected an error")
        } catch let error as APIError {
            XCTAssertEqual(error, .server(status: 404, code: "not_found", message: "no such content"))
            XCTAssertEqual(error.message, "没有找到这条内容，可能已被撤回。")
        } catch {
            XCTFail("unexpected error \(error)")
        }
    }

    func testRegisterAndLinkRequests() async throws {
        let created = #"{"user_id":"u9","device":{"id":"d9","name":"Mac","platform":"macos"},"device_credential":"dadev_new","recovery_code":"da-rec-aaaa"}"#
        let transport = StubTransport([.init(status: 201, body: created), .init(status: 201, body: created), .init(status: 201, body: created)])

        let registered = try await Onboarding.register(
            server: server, registrationCode: "secret", deviceName: "Mac", platform: "macos", transport: transport)
        XCTAssertEqual(registered.credentials, Credentials(serverURL: server, userID: "u9", deviceID: "d9", deviceCredential: "dadev_new"))
        XCTAssertEqual(registered.recoveryCode, "da-rec-aaaa")

        _ = try await Onboarding.link(server: server, code: " DA-LINK-7K2M-9XQP-4TNC ", deviceName: "Mac", platform: "macos", transport: transport)
        _ = try await Onboarding.link(server: server, code: "da-rec-aaaa-bbbb", deviceName: "Mac", platform: "macos", transport: transport)

        func body(_ i: Int) throws -> [String: Any] {
            try XCTUnwrap(JSONSerialization.jsonObject(with: transport.requests[i].httpBody ?? Data()) as? [String: Any])
        }
        XCTAssertEqual(transport.requests.map { $0.url!.path }, ["/v1/users", "/v1/devices/link", "/v1/devices/link"])
        XCTAssertEqual(try body(0)["registration_code"] as? String, "secret")
        XCTAssertEqual((try body(0)["device"] as? [String: String])?["platform"], "macos")
        XCTAssertEqual(try body(1)["code"] as? String, "da-link-7k2m-9xqp-4tnc")
        XCTAssertNil(try body(1)["recovery_code"])
        XCTAssertEqual(try body(2)["recovery_code"] as? String, "da-rec-aaaa-bbbb")
        XCTAssertNil(try body(2)["code"])
    }

    func testWrongRegistrationCodeMessage() async {
        let rejected = StubTransport.Reply(status: 403, body: #"{"error":{"code":"invalid_registration_code","message":"registration code is wrong"}}"#)
        do {
            _ = try await Onboarding.register(server: server, registrationCode: "x", deviceName: "Mac", platform: "macos", transport: StubTransport([rejected]))
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual((error as? APIError)?.message, "注册口令不对。")
        }
    }
}

final class StoreTests: XCTestCase {
    func testCachesDailyAndServesItOffline() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("da-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = StubTransport.Reply(status: 201, body: #"{"session_token":"dasess_1"}"#)
        let transport = StubTransport([session, .init(status: 200, body: dailyJSON), .init(status: 200, body: articleJSON)])
        let store = ContentStore(client: APIClient(credentials: credentials, transport: transport), cache: DiskCache(directory: directory))

        let before = await store.cachedDaily(day: "2026-12-06")
        XCTAssertNil(before)
        let fetched = try await store.fetchDaily(day: "2026-12-06")
        let cached = await store.cachedDaily(day: "2026-12-06")
        XCTAssertEqual(cached, fetched)

        let article = try await store.fetchArticle(id: "a1")
        let cachedArticle = await store.cachedArticle(id: "a1")
        XCTAssertEqual(cachedArticle, article)

        // 另一个进程（比如重启后）用同一个目录也能读到
        let offline = ContentStore(client: APIClient(credentials: credentials, transport: StubTransport([])), cache: DiskCache(directory: directory))
        let again = await offline.cachedDaily(day: "2026-12-06")
        XCTAssertEqual(again, fetched)

        await store.clearCache()
        let cleared = await store.cachedDaily(day: "2026-12-06")
        XCTAssertNil(cleared)
    }

    func testCacheKeysCannotEscapeTheDirectory() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("da-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = DiskCache(directory: directory)
        cache.write("../../escape", Data("x".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("escape.json").path))
        XCTAssertNotNil(cache.read("escape"))
    }

    /// 设置里的「清除缓存」：缓存目录里各个用户的内容、合成好的朗读都清掉，指定留下的文件（翻译）留着，大小也不把它算进去。
    func testClearingTheCachesKeepsWhatIsAskedFor() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("da-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertEqual(LocalCaches.size(in: root), 0, "the folder does not exist yet")
        LocalCaches.clear(in: root) // 还没有这个文件夹时不出错

        let mine = DiskCache(directory: root.appendingPathComponent("me"))
        mine.write("daily-2026-12-06", Data(count: 300))
        mine.write("content-abc", Data(count: 500))
        try Data(count: 70).write(to: root.appendingPathComponent("me/translations.json"))
        // 以前登录过的另一个用户留下的
        DiskCache(directory: root.appendingPathComponent("someone-else")).write("tracks", Data(count: 40))
        let speech = SpeechCache(directory: root.appendingPathComponent("speech"))
        await speech.store(CachedSpeech(sampleRate: 24000, samples: [0.1, 0.2, 0.3], words: []), key: "ab12")
        let spoken = await speech.size()
        XCTAssertGreaterThan(spoken, 0)

        XCTAssertEqual(LocalCaches.size(in: root), 910 + spoken)
        XCTAssertEqual(LocalCaches.size(in: root, keeping: ["me/translations.json"]), 840 + spoken)

        LocalCaches.clear(in: root, keeping: ["me/translations.json"])
        XCTAssertEqual(LocalCaches.size(in: root, keeping: ["me/translations.json"]), 0)
        XCTAssertNil(mine.read("daily-2026-12-06"))
        XCTAssertNil(mine.read("content-abc"))
        let left = await speech.load("ab12")
        XCTAssertNil(left)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("me/translations.json")).count, 70)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["me"], "emptied folders are removed")

        // 清完还能接着用
        mine.write("content-abc", Data(count: 10))
        await speech.store(CachedSpeech(sampleRate: 24000, samples: [0.1], words: []), key: "ab12")
        let again = await speech.size()
        XCTAssertEqual(LocalCaches.size(in: root, keeping: ["me/translations.json"]), 10 + again)
    }

    func testFileCredentialStore() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("da-test-\(UUID().uuidString)/device.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = FileCredentialStore(url: url)
        XCTAssertNil(store.load())
        try store.save(credentials)
        XCTAssertEqual(FileCredentialStore(url: url).load(), credentials)
        let mode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)
        XCTAssertEqual(mode.intValue, 0o600)
        store.clear()
        XCTAssertNil(store.load())
    }

    func testRemoveThisDevice() async throws {
        let session = StubTransport.Reply(status: 201, body: #"{"session_token":"dasess_1"}"#)
        let transport = StubTransport([session, .init(status: 204, body: "")])
        try await APIClient(credentials: credentials, transport: transport).removeThisDevice()
        XCTAssertEqual(transport.requests[1].httpMethod, "DELETE")
        XCTAssertEqual(transport.requests[1].url?.path, "/v1/devices/d1")
    }

    func testMemoryCredentialStore() throws {
        let store = MemoryCredentialStore()
        XCTAssertNil(store.load())
        try store.save(credentials)
        XCTAssertEqual(store.load(), credentials)
        store.clear()
        XCTAssertNil(store.load())
    }
}

/// 对着真实服务端跑。需要 DA_LIVE_URL 和 DA_LIVE_REG_CODE，没设就跳过。
final class LiveTests: XCTestCase {
    func testRegisterAndReadToday() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let urlText = env["DA_LIVE_URL"], let url = URL(string: urlText), let code = env["DA_LIVE_REG_CODE"] else {
            throw XCTSkip("DA_LIVE_URL / DA_LIVE_REG_CODE not set")
        }
        let (creds, recovery) = try await Onboarding.register(
            server: url, registrationCode: code, deviceName: "kit-live-test", platform: "macos")
        XCTAssertTrue(creds.deviceCredential.hasPrefix("dadev_"))
        XCTAssertTrue(recovery.hasPrefix("da-rec-"))

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("da-live-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ContentStore(client: APIClient(credentials: creds), cache: DiskCache(directory: directory))
        let today = try ServerJSON.decode(Daily.self, from: try await APIClient(credentials: creds).dailyData(day: nil))
        let daily = try await store.fetchDaily(day: today.date)
        XCTAssertFalse(daily.briefs.isEmpty, "seed the server first: server/scripts/seed-sample.sh")
        let summary = try XCTUnwrap(daily.articles.first)
        let article = try await store.fetchArticle(id: summary.id)
        XCTAssertEqual(article.title, summary.title)
        XCTAssertFalse(try XCTUnwrap(article.blocks).isEmpty)

        // 第二台设备用恢复码关联后，看到的是同一个用户
        let linked = try await Onboarding.link(server: url, code: recovery, deviceName: "kit-live-test", platform: "ios")
        XCTAssertEqual(linked.userID, creds.userID)
        XCTAssertNotEqual(linked.deviceID, creds.deviceID)
    }

    /// 词典、同步、实战、设备、令牌：对着真实服务端走一遍。
    func testLearningFeaturesAgainstRealServer() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let urlText = env["DA_LIVE_URL"], let url = URL(string: urlText), let code = env["DA_LIVE_REG_CODE"] else {
            throw XCTSkip("DA_LIVE_URL / DA_LIVE_REG_CODE not set")
        }
        let (creds, _) = try await Onboarding.register(
            server: url, registrationCode: code, deviceName: "kit-live-phone", platform: "ios")
        let phoneClient = APIClient(credentials: creds)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("da-live-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let content = ContentStore(client: phoneClient, cache: DiskCache(directory: directory))

        // 词典：变形词能还原，短语能查，查过的走缓存
        let running = try await content.lookup("running")
        XCTAssertEqual(running.headword, "run")
        XCTAssertFalse(try XCTUnwrap(running.primary).translation.isEmpty)
        XCTAssertTrue(running.surfaceForms.contains("ran"))
        let phrase = try await content.lookup("look up")
        XCTAssertEqual(phrase.entry?.word, "look up")
        let contraction = try await content.lookup("don’t")
        XCTAssertNotNil(contraction.primary)
        do {
            _ = try await content.lookup("zzzqqqxx")
            XCTFail("expected not_found")
        } catch APIError.server(let status, _, _) {
            XCTAssertEqual(status, 404)
        }

        // 设备：生成关联码，第二台设备用它关联
        let link = try await phoneClient.createLinkCode()
        XCTAssertTrue(link.code.hasPrefix("da-link-"))
        XCTAssertGreaterThan(link.expiresAt, Date())
        let macCreds = try await Onboarding.link(server: url, code: link.code, deviceName: "kit-live-mac", platform: "macos")
        let macClient = APIClient(credentials: macCreds)
        let devices = try await phoneClient.devices()
        XCTAssertEqual(Set(devices.map(\.name)), ["kit-live-phone", "kit-live-mac"])
        XCTAssertEqual(devices.filter(\.current).map(\.id), [creds.deviceID])

        // 同步：手机加词，Mac 拿到；Mac 复习，手机拿到
        let phone = LearningStore(fileURL: nil)
        let mac = LearningStore(fileURL: nil)
        let item = await phone.add(MemoryItem(
            type: .word, text: running.headword, meaning: "跑", phonetic: "rʌn", context: "He is running — 他在跑。",
            origin: .selected, sourceRef: "article:x", sourceTitle: "标题", forms: running.surfaceForms, createdAt: Date()))
        await phone.setDone("scene:abc#deep-dive")
        try await phone.sync(with: phoneClient)
        try await mac.sync(with: macClient)
        var macSnap = await mac.snapshot()
        XCTAssertEqual(macSnap.items.first?.context, "He is running — 他在跑。")
        XCTAssertEqual(macSnap.items.first?.forms, running.surfaceForms)
        XCTAssertEqual(macSnap.done, ["scene:abc#deep-dive"])
        XCTAssertEqual(macSnap.items.first?.createdAt, item.createdAt, "times survive the round trip exactly")
        _ = await mac.review(itemID: item.id, grade: .good)
        try await mac.sync(with: macClient)
        let changed = try await phone.sync(with: phoneClient)
        XCTAssertTrue(changed)
        let onPhone = await phone.item(id: item.id)
        XCTAssertEqual(onPhone?.srs.reps, 1)
        let again = try await phone.sync(with: phoneClient)
        XCTAssertFalse(again, "nothing new: a second sync changes nothing")
        macSnap = await mac.snapshot()
        XCTAssertEqual(macSnap.pending, 0)

        // 实战：示例项目能读出来，每种块都认识
        let tracks = try await content.fetchTracks()
        let scenes = tracks.flatMap(\.scenes)
        XCTAssertFalse(scenes.isEmpty, "seed the server first: server/scripts/seed-sample.sh")
        var seen: Set<String> = []
        for summary in scenes {
            let scene = try await content.fetchScene(id: summary.id)
            XCTAssertEqual(scene.sections.map(\.key), summary.sectionKeys)
            for block in scene.sections.flatMap(\.blocks) {
                if case .unknown(let type) = block.content { XCTFail("unknown block \(type) in \(scene.title)") }
                seen.insert(String(describing: block.content).prefix { $0 != "(" }.description)
            }
        }
        XCTAssertEqual(seen.count, 12, "the two sample scenes cover all 12 block types: \(seen.sorted())")
        let cachedTracks = await content.cachedTracks()
        XCTAssertEqual(cachedTracks?.count, tracks.count)

        // Agent 接入：令牌、配额、推送记录、新内容
        let created = try await phoneClient.createToken(name: "live test", scopes: ["brief"])
        XCTAssertTrue(created.secret.hasPrefix("da_"))
        let listed = try await phoneClient.tokens()
        XCTAssertEqual(listed.tokens.map(\.id), [created.info.id])
        XCTAssertGreaterThan(listed.max, 0)
        let quota = try await phoneClient.quota()
        XCTAssertEqual(quota.quota["brief"]?.used, 0)
        XCTAssertNotNil(quota.quota["scene"]?.limit)
        let cursor = try await phoneClient.changes(since: nil).cursor
        let changes = try await phoneClient.changes(since: cursor)
        XCTAssertTrue(changes.items.isEmpty)
        let logs = try await phoneClient.pushLogs()
        XCTAssertTrue(logs.isEmpty)
        try await phoneClient.revokeToken(id: created.info.id)
        let afterRevoke = try await phoneClient.tokens()
        XCTAssertTrue(afterRevoke.tokens.isEmpty)

        // 恢复码重置后是新的；移除 Mac 后它的请求被拒
        let recovery = try await phoneClient.resetRecoveryCode()
        XCTAssertTrue(recovery.hasPrefix("da-rec-"))
        try await phoneClient.removeDevice(id: macCreds.deviceID)
        do {
            _ = try await macClient.devices()
            XCTFail("a removed device must be signed out")
        } catch APIError.signedOut {}
        try await phoneClient.removeThisDevice()
    }
}
