import XCTest
@testable import KokoroKit

/// 模型、词典这些大文件不在 git 里（见 app/scripts/fetch-kokoro.sh）。没有的时候相关测试跳过。
enum Assets {
    static let directory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("KokoroAssets")

    static func require() throws -> URL {
        guard FileManager.default.fileExists(atPath: directory.appendingPathComponent("model_quantized.onnx").path) else {
            throw XCTSkip("没有 KokoroAssets，先跑 app/scripts/fetch-kokoro.sh")
        }
        return directory
    }
}

final class G2PTests: XCTestCase {
    private struct Row: Decodable {
        let text: String
        let phonemes: String
        let tokens: [[String]]
    }

    /// 参考答案是 misaki 0.9.4（带 espeak 兜底）对 App 自带的示例内容和一批刁钻句子的输出。
    private func compare(_ name: String, british: Bool) throws -> (words: Int, wrong: [String]) {
        let assets = try Assets.require()
        let g2p = try EnglishG2P(british: british, lexiconDirectory: assets.appendingPathComponent("lexicon"))
        let url = try XCTUnwrap(Bundle.module.url(forResource: "g2p-\(name)", withExtension: "json", subdirectory: "Fixtures"))
        let rows = try JSONDecoder().decode([Row].self, from: Data(contentsOf: url))
        var words = 0
        var wrong: [String] = []
        for row in rows {
            let expected = row.tokens.filter { !$0[1].isEmpty }.map { $0[1] }
            let ours = g2p(row.text)
            let actual = ours.filter { !$0.phonemes.isEmpty }.map(\.phonemes)
            words += expected.count
            if expected == actual { continue }
            if expected.count == actual.count {
                let named = row.tokens.filter { !$0[1].isEmpty }
                for (index, pair) in zip(expected, actual).enumerated() where pair.0 != pair.1 {
                    wrong.append("\(named[index][0]): \(pair.0) → \(pair.1)   [\(row.text.prefix(50))]")
                }
            } else {
                wrong.append("切分不同: \(row.text.prefix(70))\n      参考 \(expected.joined(separator: " "))\n      我们 \(actual.joined(separator: " "))")
            }
            // 每个词的位置都要能在原文里找到这个词
            for token in ours {
                let piece = (row.text as NSString).substring(with: NSRange(location: token.range.lowerBound, length: token.range.count))
                XCTAssertEqual(piece, token.text, row.text)
            }
        }
        return (words, wrong)
    }

    func testMatchesMisakiAmerican() throws {
        let result = try compare("us", british: false)
        if ProcessInfo.processInfo.environment["G2P_VERBOSE"] == "1" { result.wrong.forEach { print("US", $0) } }
        print("US: \(result.words) 个词，\(result.wrong.count) 处不同")
        XCTAssertLessThan(Double(result.wrong.count) / Double(result.words), 0.015)
    }

    func testMatchesMisakiBritish() throws {
        let result = try compare("gb", british: true)
        if ProcessInfo.processInfo.environment["G2P_VERBOSE"] == "1" { result.wrong.forEach { print("GB", $0) } }
        print("GB: \(result.words) 个词，\(result.wrong.count) 处不同")
        XCTAssertLessThan(Double(result.wrong.count) / Double(result.words), 0.015)
    }

    private func say(_ text: String, british: Bool = false) throws -> String {
        let g2p = try EnglishG2P(british: british, lexiconDirectory: try Assets.require().appendingPathComponent("lexicon"))
        return g2p(text).map { $0.phonemes + ($0.whitespace ? " " : "") }.joined().trimmingCharacters(in: .whitespaces)
    }

    /// 同一个拼写、两种念法的词，靠前后的词来分。
    func testHeteronyms() throws {
        XCTAssertEqual(try say("I read the book yesterday, and I will read it again."),
                       "ˌI ɹˈɛd ðə bˈʊk jˈɛstəɹdˌA, ænd ˌI wɪl ɹˈid ɪt əɡˈɛn.")
        XCTAssertEqual(try say("Read the passage aloud."), "ɹˈid ðə pˈæsɪʤ əlˈWd.")
        XCTAssertEqual(try say("They present the present."), "ðˌA pɹizˈɛnt ðə pɹˈɛzᵊnt.")
        XCTAssertEqual(try say("Close the door; the store is close."), "klˈOz ðə dˈɔɹ; ðə stˈɔɹ ɪz klˈOs.")
        XCTAssertEqual(try say("It is used to record a record. I used to live here."),
                       "ˌɪt ɪz jˈuzd tə ɹəkˈɔɹd ɐ ɹˈɛkəɹd. ˌI jˈust tə lˈɪv hˈɪɹ.")
    }

    func testNumbersAndSymbols() throws {
        XCTAssertEqual(try say("It costs $12.50 in 1999."), "ˌɪt kˈɔsts twˈɛlv dˈɑləɹz ænd fˈɪfti sˈɛnts ɪn nˌIntˈin nˈIndi nˈIn.")
        XCTAssertEqual(try say("the 3rd of 1,250 at 50%"), "ðə θˈɜɹd ʌv wˈʌn θˈWzᵊnd tˈu hˈʌndɹəd fˈɪfti æt fˈɪfti pəɹsˈɛnt")
        // 单独的斜杠和箭头只是停顿，不念出来
        XCTAssertEqual(try say("Browser / App -> Server"), "bɹˈWzəɹ , ˈæp , sˈɜɹvəɹ")
        // 中文和表情不念，也不能让它出错
        XCTAssertEqual(try say("幂等 means idempotent 👍"), "mˈinz ˌIdɛmpˈOtᵊnt")
    }

    /// 词典里没有的技术词走补充词表（scripts/kokoro-extras），缩写按字母念。
    func testTechnicalWords() throws {
        XCTAssertEqual(try say("Kubernetes evals"), "kˌubəɹnˈɛTiz ɪvˈælz")
        XCTAssertEqual(try say("an LLM API"), "ɐn ˌɛlˌɛlˈɛm ˌApˌiˈI")
        XCTAssertEqual(try say("Redis and Postgres"), "ɹˈɛdɪs ænd pˈOstɡɹɛs")
        // 驼峰写法拆开念
        XCTAssertEqual(try say("ChatGPT"), "ʧˌætʤˌipˌitˈi")
        XCTAssertEqual(try say("the orchestrator", british: true), "ði ˈɔːkɪstɹˌAtə")
        // 什么词表都没有的生造词：不求准，但要能念出声来
        XCTAssertFalse(try say("zorblatt").isEmpty)
    }
}
