import XCTest
@testable import DailyArchKit

private let server = URL(string: "http://127.0.0.1:8080")!
private let credentials = Credentials(serverURL: server, userID: "u1", deviceID: "d1", deviceCredential: "dadev_x")
private let sessionOK = StubTransport.Reply(status: 201, body: #"{"session_token":"dasess_1"}"#)

private func thread(_ quote: String = "which is why", segment: String = "a1#2", at: Date = Date(timeIntervalSince1970: 1_796_544_000)) -> AskThread {
    let context = "The key is derived from the body, which is why retries are safe."
    let start = (context as NSString).range(of: quote).location
    return AskThread(
        ref: "article:a1", title: "Idempotent writes", segment: segment, start: start, end: start + quote.utf16.count,
        quote: quote, context: context, messages: [.init(role: .user, text: "这里的 which 指什么？", at: at)], createdAt: at)
}

final class AskThreadTests: XCTestCase {
    func testRangeFollowsTheQuoteWhenTheTextMoves() {
        let t = thread()
        XCTAssertEqual(t.range(in: t.context!), t.start..<t.end)
        // 正文前面多了几个字：原来的位置对不上了，按文字重新找
        let edited = "In short: " + t.context!
        XCTAssertEqual(t.range(in: edited).map { Tokenizer.substring(edited, $0) }, "which is why")
        XCTAssertNil(t.range(in: "A completely different paragraph."))
        XCTAssertNil(t.range(in: ""))
    }

    func testRequestAlternatesAndTrims() throws {
        var t = thread()
        let at = t.createdAt
        // 上一问没等到回答，又问了一句；之后有一问一答
        t.messages.append(.init(role: .user, text: "还在吗？", at: at))
        t.messages.append(.init(role: .assistant, text: "指前面整句话。", at: at))
        t.messages.append(.init(role: .user, text: "能换个说法吗？", at: at))
        XCTAssertEqual(t.questionCount, 3)
        XCTAssertTrue(t.awaitingAnswer)
        let request = AskRequest(thread: t, level: "B1")
        XCTAssertEqual(request.messages.map(\.role), ["user", "assistant", "user"])
        XCTAssertEqual(request.messages[0].content, "这里的 which 指什么？\n还在吗？")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: ServerJSON.encode(request)) as? [String: Any])
        XCTAssertEqual(json["quote"] as? String, "which is why")
        XCTAssertEqual(json["level"] as? String, "B1")
        XCTAssertEqual(json["title"] as? String, "Idempotent writes")
        XCTAssertEqual((json["messages"] as? [[String: String]])?.last, ["role": "user", "content": "能换个说法吗？"])

        var long = thread()
        long.quote = String(repeating: "a", count: 5000)
        XCTAssertEqual(AskRequest(thread: long, level: nil).quote.count, 2000)
    }
}

final class AskPresetTests: XCTestCase {
    private let mine = "We can use a counter to make keys, and encode it by base 62."

    func testRevisingSendsTheAnswerWithItsRequirements() throws {
        var t = thread()
        let at = t.createdAt
        let chosen = Array(AskPreset.builtIn.prefix(2))
        t.messages = [.init(role: .user, text: mine, at: at, presets: chosen)]
        let content = try XCTUnwrap(AskRequest(thread: t, level: "B1").messages.first?.content)
        XCTAssertTrue(content.contains("<<<\n\(mine)\n>>>"))
        XCTAssertTrue(content.contains("1. \(chosen[0].prompt)"))
        XCTAssertTrue(content.contains("2. \(chosen[1].prompt)"))
        XCTAssertTrue(content.contains("以「> 」开头"))
        XCTAssertFalse(content.contains(AskPreset.builtIn[2].prompt))
        // 卡片上显示的还是用户自己写的那句
        XCTAssertEqual(t.messages[0].text, mine)

        // 接着追问一句普通的问题：原样发
        t.messages.append(.init(role: .assistant, text: "> We can generate keys from a counter.", at: at))
        t.messages.append(.init(role: .user, text: "generate 和 make 差在哪？", at: at))
        let next = AskRequest(thread: t, level: nil)
        XCTAssertEqual(next.messages.map(\.role), ["user", "assistant", "user"])
        XCTAssertEqual(next.messages[0].content, content)
        XCTAssertEqual(next.messages[2].content, "generate 和 make 差在哪？")
    }

    func testRequestStaysWithinTheServersLimit() {
        var t = thread()
        let wordy = (0..<AskPreset.maxCount).map {
            AskPreset(id: "p\($0)", title: "要求", prompt: String(repeating: "改", count: AskPreset.maxPrompt))
        }
        t.messages = [.init(role: .user, text: String(repeating: "a", count: 5000), at: t.createdAt, presets: wordy)]
        let content = AskRequest(thread: t, level: nil).messages[0].content
        XCTAssertLessThanOrEqual(content.count, 2000)
        // 写得太长时截的是回答，要求和格式说明都还在
        XCTAssertTrue(content.contains("\(AskPreset.maxCount). 改"))
        XCTAssertTrue(content.contains("以「> 」开头"))
    }

    func testPresetsSurviveSavingAndOldRecordsStillRead() throws {
        var t = thread()
        t.messages = [.init(role: .user, text: mine, at: t.createdAt, presets: [AskPreset.builtIn[0]])]
        let saved = try ServerJSON.encode(t)
        XCTAssertEqual(try ServerJSON.decode(AskThread.self, from: saved), t)
        // 加这个功能之前存下的提问没有 presets 字段
        let old = try ServerJSON.encode(thread())
        XCTAssertFalse(String(decoding: old, as: UTF8.self).contains("presets"))
        XCTAssertNil(try ServerJSON.decode(AskThread.self, from: old).messages[0].presets)
    }

    func testStoredPresetsFallBackAndAreCleaned() {
        XCTAssertEqual(AskPreset.decode(Data()), AskPreset.builtIn)
        XCTAssertEqual(AskPreset.decode(Data("not json".utf8)), AskPreset.builtIn)
        XCTAssertEqual(AskPreset.builtIn.count, 4)
        XCTAssertTrue(AskPreset.defaultSelection.allSatisfy { id in AskPreset.builtIn.contains { $0.id == id } })

        let messy = [
            AskPreset(id: "a", title: "  更正式  ", prompt: " 改成书面语。 "),
            AskPreset(id: "a", title: "重复的", prompt: "同一个 id"),
            AskPreset(id: "b", title: "", prompt: "没有名字"),
            AskPreset(id: "c", title: String(repeating: "长", count: 40), prompt: String(repeating: "长", count: 400)),
        ]
        let cleaned = AskPreset.decode(AskPreset.encode(messy))
        XCTAssertEqual(cleaned.map(\.id), ["a", "c"])
        XCTAssertEqual(cleaned[0], AskPreset(id: "a", title: "更正式", prompt: "改成书面语。"))
        XCTAssertEqual(cleaned[1].title.count, AskPreset.maxTitle)
        XCTAssertEqual(cleaned[1].prompt.count, AskPreset.maxPrompt)
        // 用户把要求全删了：存下的是空的一组，不是回到内置的
        XCTAssertEqual(AskPreset.decode(AskPreset.encode([])), [])
        let many = (0..<10).map { AskPreset(id: "p\($0)", title: "t", prompt: "p") }
        XCTAssertEqual(AskPreset.sanitized(many).count, AskPreset.maxCount)
    }

    func testAnswerLinesPickOutTheRewrittenSentence() {
        let answer = """
        > **We can generate keys from a counter and encode them in base 62.**

        改了什么：
        - `make keys` → **generate keys**：技术语境里更常用。
        1. 第二点
        ## 小结
        >   "Collisions never happen."
        >
        """
        XCTAssertEqual(AskAnswerLine.parse(answer), [
            .english("We can generate keys from a counter and encode them in base 62."),
            .text(marker: nil, content: "改了什么：", heading: false),
            .text(marker: "•", content: "`make keys` → **generate keys**：技术语境里更常用。", heading: false),
            .text(marker: "1.", content: "第二点", heading: false),
            .text(marker: nil, content: "小结", heading: true),
            .english("Collisions never happen."),
        ])
        // 句子里自己带引号、带强调的不去动
        XCTAssertEqual(AskAnswerLine.parse(#"> "Yes," he said, "we can.""#), [.english(#""Yes," he said, "we can.""#)])
        XCTAssertEqual(AskAnswerLine.parse("> We *can* do **this**."), [.english("We *can* do **this**.")])
        XCTAssertEqual(AskAnswerLine.parse(""), [])
    }

    /// 改写有好几段时，模型常常只在第一段前面写「> 」（线上实际出现过的样子）。后面几段也要认成英文句子。
    func testAnswerLinesKeepTheParagraphsThatFollowTheFirst() {
        let answer = """
        > In my area, I don't think there are any floods, but there is another problem.

        Storms can be terrifying, and I remember a news story. A man didn't want his car to be blown over.

        So on a stormy day, we shouldn't go outside — we should stay at home.

        - In my area, I think there is no flood → In my area, I don't think there are any floods：否定词放在 think 前面更自然。
        - So in the storm day → So on a stormy day：day 前用 on。
        """
        XCTAssertEqual(AskAnswerLine.parse(answer), [
            .english("In my area, I don't think there are any floods, but there is another problem."),
            .english("Storms can be terrifying, and I remember a news story. A man didn't want his car to be blown over."),
            .english("So on a stormy day, we shouldn't go outside — we should stay at home."),
            .text(marker: "•", content: "In my area, I think there is no flood → In my area, I don't think there are any floods：否定词放在 think 前面更自然。", heading: false),
            .text(marker: "•", content: "So in the storm day → So on a stormy day：day 前用 on。", heading: false),
        ])
        // 前面没有英文句子时，一行英文还是普通的一行；夹着中文的、带箭头的、小标题都不算
        XCTAssertEqual(AskAnswerLine.parse("It means to stop trying."), [.text(marker: nil, content: "It means to stop trying.", heading: false)])
        let mixed = """
        > She gave up smoking.
        give up 在这里是「戒掉」。
        gave up → quit
        Another version:
        > She quit smoking.
        **She stopped smoking.**
        """
        XCTAssertEqual(AskAnswerLine.parse(mixed), [
            .english("She gave up smoking."),
            .text(marker: nil, content: "give up 在这里是「戒掉」。", heading: false),
            .text(marker: nil, content: "gave up → quit", heading: false),
            .text(marker: nil, content: "Another version:", heading: false),
            .english("She quit smoking."),
            .english("She stopped smoking."),
        ])
        // 加粗的小标题不算；短的一段（邮件里的 Thanks! / Best,）和带表情的算；小数开头的不当成编号
        let more = """
        > Hi Tom, thanks for the update.
        Thanks!
        I love ❤️ this plan so much.
        3.5 million people live here.
        Best,
        **A simpler version:**
        > Thanks for the update, Tom.
        Notes
        Really good.
        """
        XCTAssertEqual(AskAnswerLine.parse(more), [
            .english("Hi Tom, thanks for the update."),
            .english("Thanks!"),
            .english("I love ❤️ this plan so much."),
            .english("3.5 million people live here."),
            .english("Best,"),
            .text(marker: nil, content: "**A simpler version:**", heading: false),
            .english("Thanks for the update, Tom."),
            .text(marker: nil, content: "Notes", heading: false),
            .text(marker: nil, content: "Really good.", heading: false),
        ])
        XCTAssertEqual(AskAnswerLine.parse("3.5 million people"), [.text(marker: nil, content: "3.5 million people", heading: false)])
        XCTAssertEqual(AskAnswerLine.parse("3. Five million"), [.text(marker: "3.", content: "Five million", heading: false)])
        // 还在往外蹦字：没写完的最后一行先不算（它后面可能才是中文），写完了再算
        XCTAssertEqual(AskAnswerLine.parse("> She gave up smoking.\ngive up ", unfinished: true), [
            .english("She gave up smoking."), .text(marker: nil, content: "give up", heading: false),
        ])
        XCTAssertEqual(AskAnswerLine.parse("> She gave up smoking.\nShe quit for good.\n", unfinished: true), [
            .english("She gave up smoking."), .english("She quit for good."),
        ])
        XCTAssertEqual(AskAnswerLine.parse("> She gave up smoking.\nShe quit for good."), [
            .english("She gave up smoking."), .english("She quit for good."),
        ])
    }

    /// 提问卡片里的文字没有分好的句子：长按时自己估一句。
    func testLooseSentencesStopAtChineseAndArrows() {
        func sentence(_ word: String, in text: String) -> String {
            let at = (text as NSString).range(of: word).location
            return Tokenizer.substring(text, Tokenizer.looseSentenceRange(at: at, in: text))
        }
        // 表情不把一句话截断
        XCTAssertEqual(sentence("love", in: "I love ❤️ you so much. Really."), "I love ❤️ you so much.")
        XCTAssertEqual(sentence("you", in: "I love ❤️ you so much. Really."), "I love ❤️ you so much.")
        let line = "In my area, I think there is no flood → In my area, I don't think there are any floods：否定词放在 think 前面更自然；flood 是可数名词。"
        XCTAssertEqual(sentence("flood", in: line), "In my area, I think there is no flood")
        XCTAssertEqual(sentence("floods", in: line), "In my area, I don't think there are any floods")
        XCTAssertEqual(sentence("think 前面", in: line), "think")
        // 一段里好几句
        let paragraph = "Storms can be terrifying, and I remember a news story. A man didn't want his car to be blown over because the wind was too strong. So he held it down."
        XCTAssertEqual(sentence("Storms", in: paragraph), "Storms can be terrifying, and I remember a news story.")
        XCTAssertEqual(sentence("wind", in: paragraph), "A man didn't want his car to be blown over because the wind was too strong.")
        XCTAssertEqual(sentence("held", in: paragraph), "So he held it down.")
        // 缩写、小数、句点后面接小写的不断
        let tricky = "Dr. Smith paid 3.5 dollars, e.g. for tea. He left! \"Why?\" she asked."
        XCTAssertEqual(sentence("Smith", in: tricky), "Dr. Smith paid 3.5 dollars, e.g. for tea.")
        XCTAssertEqual(sentence("left", in: tricky), "He left!")
        XCTAssertEqual(sentence("asked", in: tricky), "\"Why?\" she asked.")
        // 用户写的好几段：换行就是边界
        let mine = "The rainy season is too long\n\nSo in the storm day, we should stay at home"
        XCTAssertEqual(sentence("rainy", in: mine), "The rainy season is too long")
        XCTAssertEqual(sentence("storm", in: mine), "So in the storm day, we should stay at home")
        // 中文里用引号括着的英文：引号不算进去
        XCTAssertEqual(sentence("news", in: "「一则新闻」说 “a news story” 或 a piece of news。"), "a news story")
        XCTAssertEqual(sentence("piece", in: "「一则新闻」说 “a news story” 或 a piece of news。"), "a piece of news")
        XCTAssertEqual(sentence("go", in: "(we should not go outside"), "we should not go outside")
        XCTAssertEqual(Tokenizer.looseSentenceRange(at: 0, in: ""), 0..<0)
        XCTAssertEqual(Tokenizer.looseSentenceRange(at: 99, in: "好"), 0..<1)
    }

    func testTokensCanLeaveMarkupAlone() {
        XCTAssertEqual(Tokenizer.tokens("a **b** `c`").map(\.text).joined(), "a b c")
        let verbatim = Tokenizer.tokens("a **b** `c`", markup: false)
        XCTAssertEqual(verbatim.map(\.text).joined(), "a **b** `c`")
        XCTAssertEqual(verbatim.filter(\.isWord).map(\.text), ["a", "b", "c"])
        XCTAssertFalse(verbatim.contains { $0.bold || $0.code })
    }
}

final class AskStoreTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_796_544_000)

    func testSavesGroupsAndPersists() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("da-ask-\(UUID().uuidString)/learning.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let ticker = Ticker(start)
        let store = LearningStore(fileURL: file, clock: { ticker.now() })
        let first = thread(at: start)
        let second = thread("retries are safe", at: start.addingTimeInterval(60))
        let elsewhere = thread("derived", segment: "a1#5", at: start.addingTimeInterval(30))
        await store.saveAsk(second)
        await store.saveAsk(first)
        await store.saveAsk(elsewhere)

        var answered = first
        answered.messages.append(.init(role: .assistant, text: "指前面整句话。", at: start))
        await store.saveAsk(answered)

        let reopened = LearningStore(fileURL: file, clock: { ticker.now() })
        let snap = await reopened.snapshot()
        XCTAssertEqual(snap.asks["a1#2"]?.map(\.id), [first.id, second.id], "earlier questions come first")
        XCTAssertEqual(snap.asks["a1#2"]?.first?.messages.count, 2)
        XCTAssertEqual(snap.asks["a1#5"]?.map(\.quote), ["derived"])
        XCTAssertEqual(snap.pending, 3)

        await reopened.deleteAsk(id: second.id)
        let after = await reopened.snapshot()
        XCTAssertEqual(after.asks["a1#2"]?.map(\.id), [first.id])
        let missing = await reopened.ask(id: second.id)
        XCTAssertNil(missing)
    }

    /// 没有提问功能的旧版本存下来的文件，新版本要能照常读。
    func testReadsFilesWrittenBeforeAsksExisted() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("da-ask-\(UUID().uuidString)/learning.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let ticker = Ticker(start)
        let store = LearningStore(fileURL: file, clock: { ticker.now() })
        await store.setDone("article:a1")
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        XCTAssertNotNil(object.removeValue(forKey: "asks"))
        try JSONSerialization.data(withJSONObject: object).write(to: file)

        let reopened = LearningStore(fileURL: file, clock: { ticker.now() })
        let snap = await reopened.snapshot()
        XCTAssertEqual(snap.done, ["article:a1"])
        XCTAssertTrue(snap.asks.isEmpty)
    }

    /// 新版 App 连着旧版服务端：提问串传不上去，但不能拖住别的学习数据。
    func testOldServerRejectingAsksDoesNotBlockTheRest() async throws {
        let remote = FakeSyncServer()
        await remote.setKnowsAsks(false)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("ask-old-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let phone = LearningStore(fileURL: file)
        await phone.saveAsk(thread(segment: "a1#0", at: start))
        await phone.setDone("article:a1", true)

        try await phone.sync(with: remote)
        let afterFirst = await remote.count
        XCTAssertEqual(afterFirst, 1, "the progress mark went up without the ask")
        let kept = await phone.snapshot().asks["a1#0"]?.count
        XCTAssertEqual(kept, 1, "the ask stays on this device")

        // 这次运行期间不再带着提问串去试
        await phone.setDone("article:a2", true)
        let before = await remote.calls
        try await phone.sync(with: remote)
        let calls = await remote.calls
        XCTAssertEqual(calls - before, 1)

        // 服务端更新之后，重新启动的 App 把攒着的提问串补传上去
        await remote.setKnowsAsks(true)
        let relaunched = LearningStore(fileURL: file)
        try await relaunched.sync(with: remote)
        let afterUpgrade = await remote.count
        XCTAssertEqual(afterUpgrade, 3)
    }

    func testTwoDevicesShareThreads() async throws {
        let remote = FakeSyncServer()
        let ticker = Ticker(start)
        let phone = LearningStore(fileURL: nil, clock: { ticker.now() })
        let mac = LearningStore(fileURL: nil, clock: { ticker.now() })

        // 手机上问了很多条：一次带不完，分几次传
        var all: [AskThread] = []
        for index in 0..<23 {
            let t = thread(segment: "a1#\(index)", at: start.addingTimeInterval(Double(index)))
            all.append(t)
            await phone.saveAsk(t)
        }
        try await phone.sync(with: remote)
        let phonePending = await phone.snapshot().pending
        XCTAssertEqual(phonePending, 0)
        let uploaded = await remote.count
        XCTAssertEqual(uploaded, 23)

        let changed = try await mac.sync(with: remote)
        XCTAssertTrue(changed)
        var macSnap = await mac.snapshot()
        XCTAssertEqual(macSnap.asks.count, 23)
        XCTAssertEqual(macSnap.asks["a1#0"]?.first, all[0])

        // Mac 上追问一句，手机拿到；手机上删掉另一串，Mac 上也没了
        ticker.advance(60)
        var followed = all[0]
        followed.messages.append(.init(role: .assistant, text: "指前面整句话。", at: roundedToMillis(ticker.now())))
        await mac.saveAsk(followed)
        await phone.deleteAsk(id: all[1].id)
        try await mac.sync(with: remote)
        try await phone.sync(with: remote)
        try await mac.sync(with: remote)
        let phoneSnap = await phone.snapshot()
        macSnap = await mac.snapshot()
        XCTAssertEqual(phoneSnap.asks["a1#0"]?.first?.messages.map(\.text), ["这里的 which 指什么？", "指前面整句话。"])
        XCTAssertNil(macSnap.asks["a1#1"])
        XCTAssertEqual(phoneSnap.asks, macSnap.asks)
    }
}

final class AskClientTests: XCTestCase {
    private func collect(_ stream: AsyncThrowingStream<String, Error>) async -> (text: String, error: Error?) {
        var text = ""
        do {
            for try await delta in stream { text += delta }
            return (text, nil)
        } catch {
            return (text, error)
        }
    }

    private let request = AskRequest(thread: thread(), level: "B1")

    func testStreamsTheAnswer() async throws {
        let body = """
        data: {"delta":""}

        data: {"delta":"这是"}

        : keep-alive

        data: {"delta":"定语从句。"}

        data: {"done":true}

        """
        let transport = StubTransport([sessionOK, .init(status: 200, body: body)])
        let client = APIClient(credentials: credentials, transport: transport)
        let (text, error) = await collect(try await client.ask(request))
        XCTAssertEqual(text, "这是定语从句。")
        XCTAssertNil(error)

        let sent = transport.requests[1]
        XCTAssertEqual(sent.url?.path, "/v1/ai/ask")
        XCTAssertEqual(sent.httpMethod, "POST")
        XCTAssertEqual(sent.value(forHTTPHeaderField: "Authorization"), "Bearer dasess_1")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: sent.httpBody ?? Data()) as? [String: Any])
        XCTAssertEqual(json["quote"] as? String, "which is why")
        XCTAssertEqual((json["context"] as? String)?.hasPrefix("The key is derived"), true)
    }

    func testInterruptedAnswerKeepsWhatArrived() async throws {
        // 服务端明说断了
        var transport = StubTransport([sessionOK, .init(status: 200, body: """
        data: {"delta":"这是"}
        data: {"error":{"code":"ai_interrupted","message":"the answer was cut short"}}
        """)])
        var (text, error) = await collect(try await APIClient(credentials: credentials, transport: transport).ask(request))
        XCTAssertEqual(text, "这是")
        XCTAssertEqual((error as? APIError)?.message, "回答中断了。")

        // 连接直接断了，没有结束标记
        transport = StubTransport([sessionOK, .init(status: 200, body: #"data: {"delta":"这"}"#)])
        (text, error) = await collect(try await APIClient(credentials: credentials, transport: transport).ask(request))
        XCTAssertEqual(text, "这")
        guard case .server(_, "ai_interrupted", _)? = error as? APIError else { return XCTFail("got \(String(describing: error))") }
    }

    func testErrorsBeforeTheAnswerStarts() async {
        func failure(_ status: Int, _ code: String) async -> APIError? {
            let transport = StubTransport([sessionOK, .init(status: status, body: #"{"error":{"code":"\#(code)","message":"m"}}"#)])
            do {
                _ = try await APIClient(credentials: credentials, transport: transport).ask(request)
                return nil
            } catch {
                return error as? APIError
            }
        }
        let disabled = await failure(503, "ai_disabled")
        XCTAssertEqual(disabled?.message.contains("DA_AI_API_KEY"), true)
        let quota = await failure(429, "ai_quota_exceeded")
        XCTAssertEqual(quota?.message, "今天的提问次数用完了，明天再问。")
        // 旧版本的服务端没有这个接口
        let old = await failure(404, "not_found")
        XCTAssertEqual(old?.message.contains("更新服务端"), true)
    }

    func testRenewsExpiredSessionThenGivesUp() async throws {
        let expired = StubTransport.Reply(status: 401, body: #"{"error":{"code":"invalid_session","message":"expired"}}"#)
        let renewed = StubTransport.Reply(status: 201, body: #"{"session_token":"dasess_2"}"#)
        var transport = StubTransport([sessionOK, expired, renewed, .init(status: 200, body: #"data: {"done":true}"#)])
        let (_, error) = await collect(try await APIClient(credentials: credentials, transport: transport).ask(request))
        XCTAssertNil(error)
        XCTAssertEqual(transport.requests.last?.value(forHTTPHeaderField: "Authorization"), "Bearer dasess_2")

        transport = StubTransport([sessionOK, expired, renewed, expired])
        do {
            _ = try await APIClient(credentials: credentials, transport: transport).ask(request)
            XCTFail("expected signedOut")
        } catch {
            XCTAssertEqual(error as? APIError, .signedOut)
        }
    }

    /// 回答要一段一段到：传输层自己的按行读取必须被用上，而不是退回「等整个响应到了再拆行」。
    func testUsesTheTransportsOwnLineStream() async throws {
        /// 会话照常回，提问的响应只能按行读；整块读会失败。
        final class LineOnlyTransport: HTTPTransport, @unchecked Sendable {
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                guard request.url?.path == "/v1/sessions" else { throw URLError(.cannotParseResponse) }
                let response = HTTPURLResponse(url: request.url!, statusCode: 201, httpVersion: nil, headerFields: nil)!
                return (Data(#"{"session_token":"dasess_1"}"#.utf8), response)
            }

            func lines(_ request: URLRequest) async throws -> (AsyncThrowingStream<String, Error>, HTTPURLResponse) {
                let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (AsyncThrowingStream { continuation in
                    continuation.yield(#"data: {"delta":"一段"}"#)
                    continuation.yield(#"data: {"done":true}"#)
                    continuation.finish()
                }, response)
            }
        }
        let client = APIClient(credentials: credentials, transport: LineOnlyTransport())
        let (text, error) = await collect(try await client.ask(request))
        XCTAssertEqual(text, "一段")
        XCTAssertNil(error)
    }

    /// 对着真实服务端问一次。服务端要配好 AI（可以指向一个假的上游）。没设 DA_LIVE_AI=1 时跳过。
    func testAskAgainstRealServer() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let urlText = env["DA_LIVE_URL"], let url = URL(string: urlText), let code = env["DA_LIVE_REG_CODE"],
              env["DA_LIVE_AI"] == "1" else {
            throw XCTSkip("DA_LIVE_URL / DA_LIVE_REG_CODE / DA_LIVE_AI not set")
        }
        let (creds, _) = try await Onboarding.register(
            server: url, registrationCode: code, deviceName: "kit-live-ask", platform: "ios")
        let client = APIClient(credentials: creds)
        var arrivals: [Date] = []
        var text = ""
        for try await delta in try await client.ask(request) {
            arrivals.append(Date())
            text += delta
        }
        XCTAssertFalse(text.isEmpty)
        XCTAssertGreaterThan(arrivals.count, 1, "the answer arrives in more than one piece")
        let spread = try XCTUnwrap(arrivals.last).timeIntervalSince(try XCTUnwrap(arrivals.first))
        XCTAssertGreaterThan(spread, 0.2, "the pieces arrive over time, not all at once when the answer is complete")

        // 提问串跟着学习数据同步到另一台设备
        var saved = thread(at: roundedToMillis(Date()))
        saved.messages.append(.init(role: .assistant, text: text, at: roundedToMillis(Date())))
        let phone = LearningStore(fileURL: nil)
        await phone.saveAsk(saved)
        try await phone.sync(with: client)
        let link = try await client.createLinkCode()
        let macCreds = try await Onboarding.link(server: url, code: link.code, deviceName: "kit-live-ask-mac", platform: "macos")
        let mac = LearningStore(fileURL: nil)
        try await mac.sync(with: APIClient(credentials: macCreds))
        let got = await mac.snapshot().asks[saved.segment]
        XCTAssertEqual(got, [saved])
    }
}

final class TranslateClientTests: XCTestCase {
    func testSendsTheSelectionWithItsContext() async throws {
        let transport = StubTransport([sessionOK, .init(status: 200, body: #"{"zh":"在 1583 年 12 月 28 日傍晚"}"#)])
        let client = APIClient(credentials: credentials, transport: transport)
        let zh = try await client.translate(
            "On the evening of December 28, 1583", context: "On the evening of December 28, 1583, the ship set sail.")
        XCTAssertEqual(zh, "在 1583 年 12 月 28 日傍晚")

        let sent = transport.requests[1]
        XCTAssertEqual(sent.url?.path, "/v1/ai/translate")
        XCTAssertEqual(sent.httpMethod, "POST")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: sent.httpBody ?? Data()) as? [String: Any])
        XCTAssertEqual(json["text"] as? String, "On the evening of December 28, 1583")
        XCTAssertEqual((json["context"] as? String)?.hasSuffix("the ship set sail."), true)
        // 没有的字段不发，服务端不认识多余的字段
        XCTAssertEqual(Set(json.keys), ["text", "context"])
    }

    func testOldServerAnswersNotFound() async {
        // 还没有这个接口的旧服务端
        let transport = StubTransport([sessionOK, .init(status: 404, body: "404 page not found\n")])
        let client = APIClient(credentials: credentials, transport: transport)
        do {
            _ = try await client.translate("set sail")
            XCTFail("expected an error")
        } catch APIError.server(let status, _, _) {
            XCTAssertEqual(status, 404)
        } catch {
            XCTFail("unexpected error \(error)")
        }
    }
}
