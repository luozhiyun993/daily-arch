import XCTest
@testable import DailyArchKit

final class SpeechCacheTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("speech-cache-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    /// 一秒 100 个采样，方便心算：三个词，各占一段。
    private func sample() -> CachedSpeech {
        CachedSpeech(
            sampleRate: 100,
            samples: (0..<300).map { Float($0) / 300 - 0.5 },
            words: [
                .init(range: 0..<5, from: 0.10, to: 0.60),
                .init(range: 6..<11, from: 1.00, to: 1.50),
                .init(range: 13..<18, from: 2.05, to: 2.80),
            ])
    }

    func testKeyChangesWithEverythingThatChangesTheSound() {
        let base = SpeechCache.key(text: "Hello world.", voice: "af_heart", speed: 1, engine: "k1")
        XCTAssertEqual(base, SpeechCache.key(text: "Hello world.", voice: "af_heart", speed: 1.0, engine: "k1"))
        XCTAssertEqual(base.count, 64)
        XCTAssertNotEqual(base, SpeechCache.key(text: "Hello world!", voice: "af_heart", speed: 1, engine: "k1"))
        XCTAssertNotEqual(base, SpeechCache.key(text: "Hello world.", voice: "bm_george", speed: 1, engine: "k1"))
        XCTAssertNotEqual(base, SpeechCache.key(text: "Hello world.", voice: "af_heart", speed: 1.2, engine: "k1"))
        XCTAssertNotEqual(base, SpeechCache.key(text: "Hello world.", voice: "af_heart", speed: 1, engine: "k2"))
    }

    func testStoresAndLoadsSoundTogetherWithWordTimes() async {
        let cache = SpeechCache(directory: directory)
        let key = SpeechCache.key(text: "Hello brave world", voice: "v", speed: 1, engine: "e")
        let missing = await cache.load(key)
        XCTAssertNil(missing)
        let before = await cache.contains(key)
        XCTAssertFalse(before)

        await cache.store(sample(), key: key)
        let after = await cache.contains(key)
        XCTAssertTrue(after)
        let loaded = await cache.load(key)
        XCTAssertEqual(loaded?.words, sample().words)
        XCTAssertEqual(loaded?.sampleRate, 100)
        XCTAssertEqual(loaded?.samples.count, 300)
        // 存成 16 位整数，误差在万分之一以内
        for (a, b) in zip(loaded?.samples ?? [], sample().samples) {
            XCTAssertEqual(a, b, accuracy: 0.0001)
        }
    }

    func testTellsWhichOfSeveralKeysAreStored() async {
        let cache = SpeechCache(directory: directory)
        let keys = ["one", "two", "three"].map { SpeechCache.key(text: $0, voice: "v", speed: 1, engine: "e") }
        let nothing = await cache.present(keys)
        XCTAssertEqual(nothing, [])
        await cache.store(sample(), key: keys[0])
        await cache.store(sample(), key: keys[2])
        let stored = await cache.present(keys)
        XCTAssertEqual(stored, [keys[0], keys[2]])
    }

    func testBrokenFilesCountAsMissingAndAreRemoved() async throws {
        let cache = SpeechCache(directory: directory)
        let key = SpeechCache.key(text: "x", voice: "v", speed: 1, engine: "e")
        await cache.store(sample(), key: key)
        let file = directory.appendingPathComponent("\(key).speech")
        let whole = try Data(contentsOf: file)

        // 写到一半断电：声音数据短了
        try whole.prefix(whole.count - 10).write(to: file)
        let truncated = await cache.load(key)
        XCTAssertNil(truncated)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))

        try Data("not a speech file".utf8).write(to: file)
        let garbage = await cache.load(key)
        XCTAssertNil(garbage)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testAppendShiftsTheTimesOfLaterChunks() {
        var speech = CachedSpeech(sampleRate: 100, samples: [Float](repeating: 0, count: 150),
                                  words: [.init(range: 0..<3, from: 0.2, to: 0.9)])
        speech.append(samples: [Float](repeating: 0, count: 50), words: [.init(range: 4..<8, from: 0.1, to: 0.4)])
        XCTAssertEqual(speech.samples.count, 200)
        XCTAssertEqual(speech.duration, 2, accuracy: 0.0001)
        XCTAssertEqual(speech.words[1].range, 4..<8)
        XCTAssertEqual(speech.words[1].from, 1.6, accuracy: 0.0001)
        XCTAssertEqual(speech.words[1].to, 1.9, accuracy: 0.0001)
    }

    func testTailCutsSoundAndTimesAtTheSameWord() throws {
        let speech = sample()
        XCTAssertEqual(speech.tail(from: 0), speech)
        // 落在第一个词之内或之前：没有可以切的地方，整段都要
        XCTAssertEqual(speech.tail(from: -3), speech)

        // 从第二个词开始：两个词隔得远，往前留 0.12 秒
        let second = try XCTUnwrap(speech.tail(from: 6))
        XCTAssertEqual(second.samples.count, 300 - 88)
        XCTAssertEqual(second.samples.first, speech.samples[88])
        XCTAssertEqual(second.words.map(\.range), [6..<11, 13..<18])
        XCTAssertEqual(second.words[0].from, 0.12, accuracy: 0.0001)
        XCTAssertEqual(second.words[1].from, 2.05 - 0.88, accuracy: 0.0001)
        // 切完之后，每个词的时间仍然落在声音的长度之内
        XCTAssertLessThanOrEqual(second.words.last!.to, second.duration + 0.0001)

        // 位置落在两个词之间（标点、空格上）：从后面那个词开始
        let third = try XCTUnwrap(speech.tail(from: 12))
        XCTAssertEqual(third.words.map(\.range), [13..<18])
        XCTAssertEqual(third.samples.count, 300 - 193)

        // 后面没有词了
        XCTAssertNil(speech.tail(from: 19))
    }

    func testTailNeverCutsIntoThePreviousWord() throws {
        // 两个词连读，中间没有空隙：切在上一个词结束的地方，不往前多留
        let speech = CachedSpeech(sampleRate: 100, samples: [Float](repeating: 0, count: 200), words: [
            .init(range: 0..<4, from: 0.0, to: 1.0),
            .init(range: 5..<9, from: 1.0, to: 1.9),
        ])
        let tail = try XCTUnwrap(speech.tail(from: 5))
        XCTAssertEqual(tail.samples.count, 100)
        XCTAssertEqual(tail.words[0].from, 0, accuracy: 0.0001)
    }

    func testPrunesTheLeastRecentlyUsedWhenOverTheLimit() async throws {
        // 每份 700 字节上下（300 个采样 × 2 + 文件头）；上限放得下两份，放不下三份
        let cache = SpeechCache(directory: directory, limit: 2000)
        let keys = (0..<3).map { SpeechCache.key(text: "text \($0)", voice: "v", speed: 1, engine: "e") }
        for (n, key) in keys.prefix(2).enumerated() {
            await cache.store(sample(), key: key)
            // 把「上次用过」的时间拉开：第 0 份最旧
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSinceNow: Double(n - 10) * 60)],
                ofItemAtPath: directory.appendingPathComponent("\(key).speech").path)
        }
        // 读一下第 0 份，它就成了刚用过的
        _ = await cache.load(keys[0])
        await cache.store(sample(), key: keys[2])

        let kept0 = await cache.contains(keys[0])
        let kept1 = await cache.contains(keys[1])
        let kept2 = await cache.contains(keys[2])
        XCTAssertTrue(kept0)
        XCTAssertFalse(kept1, "the least recently used entry should have been removed")
        XCTAssertTrue(kept2)
        let size = await cache.size()
        XCTAssertLessThanOrEqual(size, 2000)
    }
}
