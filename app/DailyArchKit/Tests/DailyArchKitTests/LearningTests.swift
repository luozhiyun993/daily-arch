import XCTest
@testable import DailyArchKit

final class TextTests: XCTestCase {
    func testInlineMarkdown() {
        let spans = InlineMarkdown.parse("Use **idempotent** writes and `PUT /keys`, not *maybe*.")
        XCTAssertEqual(spans.map(\.text), ["Use ", "idempotent", " writes and ", "PUT /keys", ", not ", "maybe", "."])
        XCTAssertEqual(spans.map(\.bold), [false, true, false, false, false, false, false])
        XCTAssertEqual(spans.map(\.code), [false, false, false, true, false, false, false])
        XCTAssertEqual(spans.map(\.italic), [false, false, false, false, false, true, false])
        XCTAssertEqual(InlineMarkdown.plain("**High cardinality** costs memory."), "High cardinality costs memory.")
    }

    func testUnpairedMarkersStayAsText() {
        XCTAssertEqual(InlineMarkdown.plain("2 * 3 = 6 and a ** b"), "2 * 3 = 6 and a ** b")
        XCTAssertEqual(InlineMarkdown.plain("a ` b"), "a ` b")
        XCTAssertEqual(InlineMarkdown.plain("10,000 × 100 * 2"), "10,000 × 100 * 2")
        // 代码里的星号不是加粗
        XCTAssertEqual(InlineMarkdown.parse("`a ** b`").map(\.text), ["a ** b"])
    }

    func testTokens() {
        let tokens = Tokenizer.tokens("Don’t over-think it: **read-heavy** systems, 62^7 keys.")
        let words = tokens.filter(\.isWord).map(\.text)
        XCTAssertEqual(words, ["Don’t", "over-think", "it", "read-heavy", "systems", "62", "7", "keys"])
        XCTAssertEqual(tokens.map(\.text).joined(), "Don’t over-think it: read-heavy systems, 62^7 keys.")
        XCTAssertEqual(tokens.first { $0.text == "read-heavy" }?.bold, true)
        // 偏移是纯文本里的 UTF-16 位置
        let plain = InlineMarkdown.plain("Don’t over-think it: **read-heavy** systems, 62^7 keys.") as NSString
        for token in tokens {
            XCTAssertEqual(plain.substring(with: NSRange(location: token.start, length: token.end - token.start)), token.text)
        }
    }

    func testChineseIsNotATappableWord() {
        let tokens = Tokenizer.tokens("幂等 means idempotent。")
        XCTAssertEqual(tokens.filter(\.isWord).map(\.text), ["means", "idempotent"])
    }

    func testSentenceRange() {
        let source = "A **URL shortener** maps keys. The hard part is not the mapping itself. Done!"
        let plain = InlineMarkdown.plain(source)
        let sentences = ["A **URL shortener** maps keys.", "The hard part is not the mapping itself.", "Done!"]
        let offset = (plain as NSString).range(of: "hard").location
        let range = Tokenizer.sentenceRange(at: offset, in: plain, sentences: sentences)
        XCTAssertEqual(Tokenizer.substring(plain, range), "The hard part is not the mapping itself.")
        let first = Tokenizer.sentenceRange(at: 3, in: plain, sentences: sentences)
        XCTAssertEqual(Tokenizer.substring(plain, first), "A URL shortener maps keys.")
        // 对不上时整段算一句
        let whole = Tokenizer.sentenceRange(at: 3, in: plain, sentences: ["Something else entirely."])
        XCTAssertEqual(Tokenizer.substring(plain, whole), plain)
        XCTAssertEqual(Tokenizer.substring(plain, Tokenizer.sentenceRange(at: 3, in: plain, sentences: [])), plain)
    }
}

final class DateRoundTripTests: XCTestCase {
    /// 学习数据的时间写出去再读回来必须完全相等，两台设备才能比出谁的改动更新。
    func testMillisecondDatesSurviveEncodeAndDecode() throws {
        struct Box: Codable, Equatable { let at: Date }
        var seed: UInt64 = 42
        for _ in 0..<5000 {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let seconds = 1_700_000_000 + Double(seed >> 40) + Double(seed % 1_000_000) / 1_000_000
            let original = roundedToMillis(Date(timeIntervalSince1970: seconds))
            let text = ServerJSON.formatDate(original)
            XCTAssertEqual(ServerJSON.parseDate(text), original, text)
            let decoded = try ServerJSON.decode(Box.self, from: ServerJSON.encode(Box(at: original)))
            XCTAssertEqual(decoded.at, original, text)
            XCTAssertEqual(roundedToMillis(decoded.at), original)
        }
        XCTAssertEqual(ServerJSON.formatDate(Date(timeIntervalSince1970: 1_796_544_000.0004)), "2026-12-06T08:00:00.000Z")
        XCTAssertEqual(ServerJSON.formatDate(Date(timeIntervalSince1970: 1_796_544_000.9996)), "2026-12-06T08:00:01.000Z")
        XCTAssertEqual(ServerJSON.formatDate(Date(timeIntervalSince1970: 1_796_544_000.123)), "2026-12-06T08:00:00.123Z")
        // 服务端的微秒时间读进来、取整到毫秒，再写出去是稳定的
        let server = try XCTUnwrap(ServerJSON.parseDate("2026-12-06T08:20:13.401234Z"))
        XCTAssertEqual(ServerJSON.formatDate(server), "2026-12-06T08:20:13.401Z")
        XCTAssertEqual(ServerJSON.parseDate("2026-12-06T16:20:13.5+08:00"), ServerJSON.parseDate("2026-12-06T08:20:13.500Z"))
    }
}

final class SRSTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 86_400

    func testIntervalSequence() {
        // 1 天、3 天，之后每次乘以难度系数
        var s = SRS.initial(now: t0)
        XCTAssertEqual(s.dueAt, t0.addingTimeInterval(day))
        s = SRS.apply(.good, to: s, now: s.dueAt)
        XCTAssertEqual(s.interval, 3)
        s = SRS.apply(.good, to: s, now: s.dueAt)
        XCTAssertEqual(s.interval, 8) // 3 × 2.5 = 7.5，取整
        s = SRS.apply(.good, to: s, now: s.dueAt)
        XCTAssertEqual(s.interval, 20)
        XCTAssertEqual(s.reps, 3)
        XCTAssertEqual(s.ease, 2.5)
    }

    func testHardKeepsIntervalAndLowersEase() {
        var s = SRS.apply(.good, to: SRS.initial(now: t0), now: t0)
        let now = t0.addingTimeInterval(3 * day)
        s = SRS.apply(.hard, to: s, now: now)
        XCTAssertEqual(s.interval, 3)
        XCTAssertEqual(s.ease, 2.35, accuracy: 1e-9)
        XCTAssertEqual(s.dueAt, now.addingTimeInterval(3 * day))
        XCTAssertEqual(s.reps, 1)
    }

    func testAgainResetsAndEaseHasAFloor() {
        var s = SRS.initial(now: t0)
        s = SRS.apply(.good, to: s, now: t0)
        s = SRS.apply(.good, to: s, now: t0)
        s = SRS.apply(.again, to: s, now: t0)
        XCTAssertEqual(s.interval, 1)
        XCTAssertEqual(s.reps, 0)
        XCTAssertEqual(s.lapses, 1)
        XCTAssertEqual(s.ease, 2.3, accuracy: 1e-9)
        for _ in 0..<20 { s = SRS.apply(.again, to: s, now: t0) }
        XCTAssertEqual(s.ease, SRS.minEase)
        // 忘过之后重新走 1 天、3 天
        s = SRS.apply(.good, to: s, now: t0)
        XCTAssertEqual(s.interval, 3)
    }

    func testDueIsByLocalDay() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let morning = calendar.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 8))!
        let tonight = calendar.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 23, minute: 30))!
        let tomorrow = calendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 0, minute: 10))!
        XCTAssertTrue(SRS.isDue(SRSState(dueAt: tonight), now: morning, calendar: calendar), "due later today counts as today")
        XCTAssertFalse(SRS.isDue(SRSState(dueAt: tomorrow), now: morning, calendar: calendar))
        XCTAssertTrue(SRS.isDue(SRSState(dueAt: morning.addingTimeInterval(-9 * 86_400)), now: morning, calendar: calendar))
    }
}

/// 假的服务端：和真的一样按更新时间后写覆盖、按序号增量下发。
actor FakeSyncServer: SyncRemote {
    private var rows: [String: (change: WireChange, seq: Int64)] = [:]
    private var seq: Int64 = 0
    private(set) var calls = 0
    private var failNext = false
    private var knowsAsks = true
    var pageSize = 500

    func failOnce() { failNext = true }
    /// 装成还不认识「提问」这种记录的旧版服务端：带了它的那一批整批拒掉。
    func setKnowsAsks(_ value: Bool) { knowsAsks = value }
    func setPageSize(_ n: Int) { pageSize = n }
    var count: Int { rows.count }

    func sync(since: Int64, changes: [WireChange]) async throws -> SyncResult {
        calls += 1
        if failNext {
            failNext = false
            throw APIError.transport("offline")
        }
        if !knowsAsks, changes.contains(where: { $0.kind == "ask" }) {
            throw APIError.server(status: 400, code: "validation_failed", message: "request body is invalid")
        }
        for change in changes {
            let key = "\(change.kind)/\(change.id)"
            if let old = rows[key], old.change.updatedAt >= change.updatedAt { continue }
            seq += 1
            rows[key] = (change, seq)
        }
        let newer = rows.values.filter { $0.seq > since }.sorted { $0.seq < $1.seq }
        let page = newer.prefix(pageSize)
        return SyncResult(cursor: page.last?.seq ?? since, more: newer.count > page.count, changes: page.map(\.change))
    }
}

final class Ticker: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    init(_ start: Date) { current = start }
    func now() -> Date { lock.withLock { current } }
    func advance(_ seconds: TimeInterval) { lock.withLock { current = current.addingTimeInterval(seconds) } }
}

final class LearningStoreTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_796_544_000) // 2026-12-06 16:00 +08:00
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return c
    }()

    private func makeStore(_ ticker: Ticker, file: URL? = nil) -> LearningStore {
        LearningStore(fileURL: file, calendar: calendar, clock: { ticker.now() })
    }

    private func word(_ text: String, forms: [String]? = nil) -> MemoryItem {
        MemoryItem(type: .word, text: text, meaning: "释义", origin: .selected, sourceRef: "article:a1", forms: forms, createdAt: Date())
    }

    func testAddDedupesAndBuildsSnapshot() async {
        let ticker = Ticker(start)
        let store = makeStore(ticker)
        let first = await store.add(word("run", forms: ["run", "running", "ran"]))
        ticker.advance(60)
        let again = await store.add(word(" Run "))
        XCTAssertEqual(first.id, again.id, "the same word is not added twice")
        await store.add(MemoryItem(type: .sentence, text: "Keep going.", origin: .manual, createdAt: Date()))

        let snap = await store.snapshot()
        XCTAssertEqual(snap.items.map(\.text), ["Keep going.", "run"])
        XCTAssertEqual(snap.savedForms, ["run", "running", "ran"])
        XCTAssertTrue(snap.isSaved(.word, "RUN"))
        XCTAssertTrue(snap.isSaved(.sentence, "keep going."))
        XCTAssertFalse(snap.isSaved(.word, "keep going."))
        XCTAssertEqual(snap.dueCount, 0, "new items are due tomorrow, not today")
        XCTAssertEqual(snap.pending, 4, "2 items + 2 footprint entries wait for upload")
        XCTAssertEqual(snap.activities.map(\.kind), [.item, .item])
    }

    func testReviewFlow() async {
        let ticker = Ticker(start)
        let store = makeStore(ticker)
        let item = await store.add(word("idempotent"))
        var due = await store.dueItems()
        XCTAssertTrue(due.isEmpty)
        var fresh = await store.newItems()
        XCTAssertEqual(fresh.map(\.id), [item.id])

        ticker.advance(86_400) // 第二天
        due = await store.dueItems()
        XCTAssertEqual(due.map(\.id), [item.id])
        fresh = await store.newItems()
        XCTAssertTrue(fresh.isEmpty, "a due item is not offered again as new")

        let reviewed = await store.review(itemID: item.id, grade: .good)
        XCTAssertEqual(reviewed?.srs.interval, 3)
        due = await store.dueItems()
        XCTAssertTrue(due.isEmpty)
        let logs = await store.logs(for: item.id)
        XCTAssertEqual(logs.map(\.grade), [.good])

        ticker.advance(3 * 86_400)
        due = await store.dueItems()
        XCTAssertEqual(due.count, 1)
        _ = await store.review(itemID: item.id, grade: .again)
        let after = await store.item(id: item.id)
        XCTAssertEqual(after?.srs.lapses, 1)
        let missing = await store.review(itemID: "nope", grade: .good)
        XCTAssertNil(missing)
    }

    func testUpdateKeepsReviewState() async {
        let ticker = Ticker(start)
        let store = makeStore(ticker)
        var item = await store.add(word("gate"))
        ticker.advance(86_400)
        _ = await store.review(itemID: item.id, grade: .good)
        item.note = "登机口"
        item.srs = SRSState(dueAt: .distantPast) // 界面手里的旧状态不应该覆盖复习结果
        await store.update(item)
        let saved = await store.item(id: item.id)
        XCTAssertEqual(saved?.note, "登机口")
        XCTAssertEqual(saved?.srs.interval, 3)

        await store.delete(itemID: item.id)
        let snap = await store.snapshot()
        XCTAssertTrue(snap.items.isEmpty)
        XCTAssertFalse(snap.isSaved(.word, "gate"))
    }

    func testProgressAndFootprintsOncePerDay() async {
        let ticker = Ticker(start)
        let store = makeStore(ticker)
        await store.setDone("article:a1")
        await store.setDone("article:a1")
        await store.record(.article, ref: "article:a1", title: "T")
        await store.record(.article, ref: "article:a1", title: "T")
        await store.record(.brief, ref: "brief:b1", title: "B")
        var snap = await store.snapshot()
        XCTAssertEqual(snap.done, ["article:a1"])
        XCTAssertEqual(snap.activities.count, 2)
        XCTAssertEqual(snap.activities.first?.day, "2026-12-06")

        ticker.advance(86_400)
        await store.record(.article, ref: "article:a1", title: "T") // 第二天重读，再记一笔
        await store.setDone("article:a1", false)
        snap = await store.snapshot()
        XCTAssertEqual(snap.activities.count, 3)
        XCTAssertTrue(snap.done.isEmpty)
    }

    func testPersistsToDisk() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("da-learning-\(UUID().uuidString)/learning.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let ticker = Ticker(start)
        let store = makeStore(ticker, file: file)
        let item = await store.add(word("scene_key#fooBar"))
        await store.setDone("scene:11111111-2222-3333-4444-555555555555#deep-dive")

        let reopened = makeStore(ticker, file: file)
        let snap = await reopened.snapshot()
        XCTAssertEqual(snap.items.map(\.id), [item.id])
        XCTAssertEqual(snap.items.first?.text, "scene_key#fooBar")
        XCTAssertEqual(snap.done, ["scene:11111111-2222-3333-4444-555555555555#deep-dive"], "ids survive the JSON round trip unchanged")
        XCTAssertEqual(snap.pending, 3)

        await reopened.eraseLocal()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        let empty = makeStore(ticker, file: file)
        let emptySnap = await empty.snapshot()
        XCTAssertTrue(emptySnap.items.isEmpty)
    }

    func testTwoDevicesConverge() async throws {
        let server = FakeSyncServer()
        let ticker = Ticker(start)
        let phone = makeStore(ticker)
        let mac = makeStore(ticker)

        let item = await phone.add(word("throughput"))
        await phone.setDone("article:a1")
        var changed = try await phone.sync(with: server)
        XCTAssertFalse(changed, "uploading my own changes does not count as a local change")
        let phoneSnap = await phone.snapshot()
        XCTAssertEqual(phoneSnap.pending, 0)

        changed = try await mac.sync(with: server)
        XCTAssertTrue(changed)
        var macSnap = await mac.snapshot()
        XCTAssertEqual(macSnap.items.map(\.text), ["throughput"])
        XCTAssertEqual(macSnap.done, ["article:a1"])
        XCTAssertEqual(macSnap.pending, 0)
        XCTAssertEqual(macSnap.activities.count, 1)

        // Mac 上复习，手机拿到新的记忆状态和日志
        ticker.advance(86_400)
        _ = await mac.review(itemID: item.id, grade: .good)
        try await mac.sync(with: server)
        try await phone.sync(with: server)
        let onPhone = await phone.item(id: item.id)
        XCTAssertEqual(onPhone?.srs.interval, 3)
        let phoneLogs = await phone.logs(for: item.id)
        XCTAssertEqual(phoneLogs.count, 1)

        // 两边离线各改一次：后改的赢
        var a = try XCTUnwrap(onPhone)
        a.note = "phone note"
        await phone.update(a)
        ticker.advance(10)
        let onMac = await mac.item(id: item.id)
        var b = try XCTUnwrap(onMac)
        b.note = "mac note"
        await mac.update(b)
        try await phone.sync(with: server)
        try await mac.sync(with: server)
        try await phone.sync(with: server)
        let phoneNote = await phone.item(id: item.id)?.note
        let macNote = await mac.item(id: item.id)?.note
        XCTAssertEqual(phoneNote, "mac note")
        XCTAssertEqual(macNote, "mac note")

        // 删除也会传过去
        ticker.advance(10)
        await phone.delete(itemID: item.id)
        try await phone.sync(with: server)
        changed = try await mac.sync(with: server)
        XCTAssertTrue(changed)
        macSnap = await mac.snapshot()
        XCTAssertTrue(macSnap.items.isEmpty)

        // 没有新东西时，同步不报告变化
        changed = try await mac.sync(with: server)
        XCTAssertFalse(changed)
    }

    func testOfflineChangesWaitAndRetry() async throws {
        let server = FakeSyncServer()
        let ticker = Ticker(start)
        let phone = makeStore(ticker)
        await phone.add(word("delay"))
        await server.failOnce()
        do {
            try await phone.sync(with: server)
            XCTFail("expected the first sync to fail")
        } catch {}
        var snap = await phone.snapshot()
        XCTAssertEqual(snap.pending, 2, "a failed sync keeps the changes queued")
        try await phone.sync(with: server)
        snap = await phone.snapshot()
        XCTAssertEqual(snap.pending, 0)
        let stored = await server.count
        XCTAssertEqual(stored, 2)
    }

    func testPagedDownloadAndLargeUpload() async throws {
        let server = FakeSyncServer()
        await server.setPageSize(100)
        let ticker = Ticker(start)
        let phone = makeStore(ticker)
        for i in 0..<350 {
            await phone.add(word("word\(i)"))
        }
        try await phone.sync(with: server) // 350 条 + 350 笔足迹，分批上传
        let stored = await server.count
        XCTAssertEqual(stored, 700)
        let pending = await phone.snapshot().pending
        XCTAssertEqual(pending, 0)

        let mac = makeStore(ticker)
        try await mac.sync(with: server) // 一页 100，分多页拿完
        let macSnap = await mac.snapshot()
        XCTAssertEqual(macSnap.items.count, 350)
        XCTAssertEqual(macSnap.activities.count, 350)
    }

    func testUnknownRecordsAreSkipped() async throws {
        let server = FakeSyncServer()
        let now = roundedToMillis(start)
        _ = try await server.sync(since: 0, changes: [
            WireChange(kind: "hologram", id: "h1", updatedAt: now, deleted: false, data: Data("{}".utf8)),
            WireChange(kind: "item", id: "broken", updatedAt: now, deleted: false, data: Data(#"{"text":1}"#.utf8)),
            WireChange(kind: "item", id: "gone", updatedAt: now, deleted: true, data: Data("{}".utf8)),
        ])
        let store = makeStore(Ticker(start))
        let changed = try await store.sync(with: server)
        XCTAssertFalse(changed)
        let snap = await store.snapshot()
        XCTAssertTrue(snap.items.isEmpty)
    }
}

final class DictAndSceneTests: XCTestCase {
    func testDictResult() throws {
        let json = #"{"query":"Ran","entry":{"word":"ran","phonetic":"ræn","translation":["run的过去式"]},"lemma":{"word":"run","phonetic":"rʌn","translation":["vi. 跑","vt. 经营"],"forms":{"past":"ran","done":"run","ing":"running","third":"runs"},"tags":["cet4"],"collins":5,"oxford":true}}"#
        let result = try ServerJSON.decode(DictResult.self, from: Data(json.utf8))
        XCTAssertEqual(result.primary?.word, "run", "an entry that only points at its base form gives way to the base form")
        XCTAssertEqual(result.headword, "run")
        XCTAssertEqual(result.surfaceForms, ["ran", "run", "running", "runs"])
        XCTAssertEqual(result.lemma?.formList.map(\.name), ["第三人称单数", "过去式", "过去分词", "现在分词"])

        let own = #"{"query":"running","entry":{"word":"running","translation":["n. 赛跑","a. 连续的"]},"lemma":{"word":"run","translation":["vi. 跑"]}}"#
        let second = try ServerJSON.decode(DictResult.self, from: Data(own.utf8))
        XCTAssertEqual(second.primary?.word, "running")
        XCTAssertEqual(second.headword, "run")
    }

    func testDecodesSceneWithEveryBlockType() throws {
        let json = #"""
        {"id":"s1","track":{"key":"t","title":"栏目"},"title":"T","title_zh":"题","summary":"s","level":"B2","minutes":20,"scope":"broadcast","mine":false,"schema":1,"updated_at":"2026-12-06T08:00:00Z",
         "sections":[{"key":"a","title":"A","subtitle":"sub","icon":"book","minutes":3,"blocks":[
          {"type":"vocab","items":[{"term":"gate","meaning":"登机口","example":{"en":"Which gate?","zh":"哪个登机口？"}},{"term":"delay","meaning":"延误"}]},
          {"type":"phrases","title":"句子","items":[{"tag":"问","en":"How many?","zh":"多少？"}]},
          {"type":"dialogue","roles":[{"id":"a","name":"Agent"},{"id":"you","name":"You","learner":true}],"turns":[{"role":"a","en":"Passport, please."},{"role":"you","en":"Here you are.","hint":"递护照"}]},
          {"type":"qa","question":{"zh":"怎么办？"},"answers":[{"label":"A","zh":"讲解","say":[{"en":"We batch."}]}],"takeaway":{"en":"Batch."}},
          {"type":"passage","practice":"retell","paragraphs":[{"label":"Opening","en":"First, clarify.","zh":"先确认。"}]},
          {"type":"outline","ordered":true,"items":[{"title":"One","detail":"d","zh":"一"}]},
          {"type":"compare","columns":["A","B"],"rows":[{"label":"x","cells":["1","2"]}],"conclusion":{"zh":"选 A"}},
          {"type":"diagram","direction":"down","nodes":[{"id":"c","label":"Client"},{"id":"s","label":"Server","sub":"api"}],"edges":[{"from":"c","to":"s","label":"call"}]},
          {"type":"code","lang":"text","caption":"cap","text":"a{b=\"c\"}"},
          {"type":"facts","items":[{"value":"40 / s","label":"writes","note":"n"}]},
          {"type":"note","style":"key","text":"**重点**"},
          {"type":"checklist","items":[{"en":"Can you?","zh":"能吗？"}]},
          {"type":"hologram","fallback":"需要新版","items":[1,2]},
          {"type":"vocab","items":"not a list"}
         ]}]}
        """#
        let scene = try ServerJSON.decode(LearningScene.self, from: Data(json.utf8))
        let section = try XCTUnwrap(scene.sections.first)
        XCTAssertEqual(scene.titleZh, "题")
        XCTAssertEqual(scene.ref(section: section), "scene:s1#a")
        XCTAssertEqual(section.blocks.count, 14)
        XCTAssertEqual(section.contentSummary, "2 词 · 1 句 · 1 段对话 · 1 个问题 · 1 张图")

        var kinds: [String] = []
        for block in section.blocks {
            switch block.content {
            case .vocab(let items): kinds.append("vocab\(items.count)")
            case .phrases: kinds.append("phrases")
            case .dialogue(let d):
                kinds.append("dialogue")
                XCTAssertEqual(d.learnerRole, "you")
                XCTAssertEqual(d.name(of: "a"), "Agent")
            case .qa(let qa):
                kinds.append("qa")
                XCTAssertEqual(qa.answers.first?.say?.first?.en, "We batch.")
            case .passage(let p):
                kinds.append("passage")
                XCTAssertEqual(p.practice, "retell")
            case .outline(let o):
                kinds.append("outline")
                XCTAssertEqual(o.ordered, true)
            case .compare(let c):
                kinds.append("compare")
                XCTAssertEqual(c.rows.first?.cells, ["1", "2"])
            case .diagram(let d):
                kinds.append("diagram")
                XCTAssertEqual(d.layers().map { $0.map(\.id) }, [["c"], ["s"]])
            case .code(let c):
                kinds.append("code")
                XCTAssertEqual(c.text, #"a{b="c"}"#)
            case .facts: kinds.append("facts")
            case .note(let n):
                kinds.append("note")
                XCTAssertEqual(n.style, "key")
            case .checklist: kinds.append("checklist")
            case .unknown(let type): kinds.append("unknown:\(type)")
            }
        }
        XCTAssertEqual(kinds, ["vocab2", "phrases", "dialogue", "qa", "passage", "outline", "compare", "diagram",
                               "code", "facts", "note", "checklist", "unknown:hologram", "unknown:vocab"])
        XCTAssertEqual(section.blocks[12].fallback, "需要新版")
        XCTAssertEqual(section.blocks[1].title, "句子")
    }

    func testDiagramLayers() throws {
        func diagram(_ nodes: [String], _ edges: [(String, String)]) throws -> Diagram {
            let object: [String: Any] = [
                "nodes": nodes.map { ["id": $0, "label": $0] },
                "edges": edges.map { ["from": $0.0, "to": $0.1] },
            ]
            return try ServerJSON.decode(Diagram.self, from: JSONSerialization.data(withJSONObject: object))
        }
        // 菱形：a → b、a → c、b → d、c → d
        let diamond = try diagram(["a", "b", "c", "d"], [("a", "b"), ("a", "c"), ("b", "d"), ("c", "d")])
        XCTAssertEqual(diamond.layers().map { $0.map(\.id) }, [["a"], ["b", "c"], ["d"]])
        // 有环也要每个节点都出现一次
        let cycle = try diagram(["a", "b", "c"], [("a", "b"), ("b", "c"), ("c", "a")])
        XCTAssertEqual(Set(cycle.layers().flatMap { $0 }.map(\.id)), ["a", "b", "c"])
        XCTAssertEqual(cycle.layers().flatMap { $0 }.count, 3)
        // 循环里一来一回的两条线：回头的那条不影响先后顺序
        let loop = try diagram(
            ["task", "model", "harness", "env", "answer"],
            [("task", "model"), ("model", "harness"), ("harness", "env"), ("harness", "model"), ("model", "answer")])
        XCTAssertEqual(loop.layers().map { $0.map(\.id) }, [["task"], ["model"], ["harness", "answer"], ["env"]])
        XCTAssertEqual(loop.backEdges(), [3])
        XCTAssertEqual(diamond.backEdges(), [])
        XCTAssertEqual(cycle.backEdges(), [2])
        XCTAssertEqual(cycle.layers().map { $0.map(\.id) }, [["a"], ["b"], ["c"]])
        // 没有连线：都在第一层
        let loose = try diagram(["a", "b"], [])
        XCTAssertEqual(loose.layers().map { $0.map(\.id) }, [["a", "b"]])
    }

    func testServerAddress() {
        func url(_ text: String) -> String? { try? ServerAddress.parse(text).get().absoluteString }
        // 没写协议：本机和局域网补 http，其他补 https
        XCTAssertEqual(url("127.0.0.1:8080"), "http://127.0.0.1:8080")
        XCTAssertEqual(url(" 192.168.1.20:8080/ "), "http://192.168.1.20:8080")
        XCTAssertEqual(url("100.89.31.122:8080"), "http://100.89.31.122:8080")
        XCTAssertEqual(url("mac-mini.local:8080"), "http://mac-mini.local:8080")
        XCTAssertEqual(url("203.0.113.7:8444"), "https://203.0.113.7:8444")
        XCTAssertEqual(url("example.com"), "https://example.com")
        XCTAssertEqual(url("https://example.com:8444/"), "https://example.com:8444")
        // 公网地址不接受明文
        XCTAssertEqual(ServerAddress.parse("http://203.0.113.7:8444"), .failure(.insecure))
        XCTAssertEqual(ServerAddress.parse("http://example.com"), .failure(.insecure))
        XCTAssertEqual(ServerAddress.parse("http://172.32.0.1"), .failure(.insecure))
        XCTAssertEqual(url("http://172.20.0.1"), "http://172.20.0.1")
        // 不像地址
        XCTAssertEqual(ServerAddress.parse("   "), .failure(.malformed))
        XCTAssertEqual(ServerAddress.parse("ftp://example.com"), .failure(.malformed))
    }
}
