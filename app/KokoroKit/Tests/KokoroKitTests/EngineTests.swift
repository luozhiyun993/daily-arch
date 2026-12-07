import XCTest
@testable import KokoroKit

final class EngineTests: XCTestCase {
    private let passage = """
    A URL shortener maps a long address to a short key. When a user opens the short link, the service looks up \
    the key and redirects the browser. "Is it read-heavy?" Yes: reads outnumber writes by about 100 to 1. \
    So we cache the hot keys in Redis, and we keep the write path simple.
    """

    func testSpeaksWithWordTimings() async throws {
        let engine = try KokoroEngine(assets: try Assets.require())
        let plan = try await engine.plan(passage, voice: "af_heart")
        XCTAssertGreaterThanOrEqual(plan.count, 2, "第一句单独成段，好让声音尽快出来")
        var spoken = 0.0
        var words = 0
        let started = Date()
        for utterance in plan {
            XCTAssertLessThanOrEqual(utterance.ids.count, KokoroEngine.modelLimit)
            let chunk = try await engine.render(utterance, voice: "af_heart", speed: 1)
            XCTAssertEqual(chunk.words.count, utterance.words.count)
            XCTAssertGreaterThan(chunk.duration, 1)
            var last = 0.0
            for word in chunk.words {
                XCTAssertGreaterThanOrEqual(word.start, last - 0.001, "词的时间要一个接一个")
                XCTAssertGreaterThan(word.end, word.start)
                XCTAssertLessThan(word.end - word.start, 2)
                last = word.end
            }
            XCTAssertLessThanOrEqual(last, chunk.duration + 0.05)
            XCTAssertGreaterThan(last, chunk.duration * 0.7, "最后一个词应该在这段声音的末尾附近")
            XCTAssertGreaterThan(chunk.samples.map(abs).max() ?? 0, 0.05, "不能是静音")
            spoken += chunk.duration
            words += chunk.words.count
        }
        let took = Date().timeIntervalSince(started)
        print(String(format: "合成 %.1f 秒的声音用了 %.1f 秒（含加载模型），%d 个词，分 %d 段", spoken, took, words, plan.count))
        // 每个词的位置都指回原文
        let first = try await engine.plan("Hello, world!", voice: "af_heart")
        let hello = "Hello, world!" as NSString
        XCTAssertEqual(
            first.first?.words.map { hello.substring(with: NSRange(location: $0.range.lowerBound, length: $0.range.count)) },
            ["Hello", "world"])
    }

    func testBritishVoiceAndSpeed() async throws {
        let engine = try KokoroEngine(assets: try Assets.require())
        let plan = try await engine.plan("The orchestrator schedules the tasks.", voice: "bf_emma")
        let normal = try await engine.render(plan[0], voice: "bf_emma", speed: 1)
        let slow = try await engine.render(plan[0], voice: "bf_emma", speed: 0.8)
        XCTAssertGreaterThan(slow.duration, normal.duration * 1.1)
        // 英音和美音的音素不一样（r 不卷舌）
        let american = try await engine.plan("The orchestrator schedules the tasks.", voice: "af_heart")
        XCTAssertNotEqual(american[0].ids, plan[0].ids)
    }

    func testLongParagraphIsSplitUnderTheModelLimit() async throws {
        let engine = try KokoroEngine(assets: try Assets.require())
        let long = Array(repeating: "the service looks up the key and redirects the browser to the original address", count: 12)
            .joined(separator: ", and then ")
        let plan = try await engine.plan(long, voice: "af_heart")
        XCTAssertGreaterThan(plan.count, 1)
        for utterance in plan { XCTAssertLessThanOrEqual(utterance.ids.count, KokoroEngine.modelLimit) }
        XCTAssertEqual(plan.reduce(0) { $0 + $1.words.count }, long.split(separator: " ").count, "切段不能丢词")
    }

    func testEveryVoiceFileIsListed() throws {
        let assets = try Assets.require()
        let files = try FileManager.default.contentsOfDirectory(atPath: assets.appendingPathComponent("voices").path)
            .filter { $0.hasSuffix(".bin") }.map { String($0.dropLast(4)) }.sorted()
        XCTAssertEqual(files, KokoroVoice.all.map(\.id).sorted())
        XCTAssertNotNil(KokoroVoice.named(KokoroVoice.standard))
    }
}
