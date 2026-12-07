import XCTest
@testable import DailyArchKit

final class SpeechOutlineTests: XCTestCase {
    typealias Position = SpeechOutline.Position

    private let first = "A URL shortener maps a long address to a short key. The hard part is not the mapping itself. It is making sure that two links never get the same key."
    private let second = "Most designs choose between two approaches:"
    private let third = "Hash the long URL, e.g. with SHA-256. Then handle each collision."

    private var outline: SpeechOutline { SpeechOutline([first, second, third]) }

    private func offset(of needle: String, in text: String) -> Int {
        let range = text.range(of: needle)!
        return text.utf16.distance(from: text.utf16.startIndex, to: range.lowerBound)
    }

    func testFindsSentences() {
        XCTAssertEqual(outline.starts[0], [0, offset(of: "The hard", in: first), offset(of: "It is", in: first)])
        XCTAssertEqual(outline.starts[1], [0])
        // 缩写里的点不是句子的结尾
        XCTAssertEqual(outline.starts[2], [0, offset(of: "Then", in: third)])
        XCTAssertEqual(outline.sentenceCount, 6)
        XCTAssertEqual(SpeechOutline(["  Hello there.  ", "…", ""]).starts, [[0], [0], [0]])
    }

    func testProgressCountsCharactersAcrossSegments() {
        let total = Double(first.utf16.count + second.utf16.count + third.utf16.count)
        XCTAssertEqual(outline.progress(.start), 0)
        XCTAssertEqual(outline.progress(Position(segment: 1, offset: 0)), Double(first.utf16.count) / total, accuracy: 1e-9)
        XCTAssertEqual(outline.progress(Position(segment: 2, offset: third.utf16.count)), 1, accuracy: 1e-9)
        XCTAssertEqual(outline.progress(Position(segment: 9, offset: 0)), 0, "an unknown segment is not a crash")
        XCTAssertEqual(SpeechOutline([]).progress(.start), 0)
    }

    func testNextAndPreviousWalkSentenceBySentence() {
        var position = Position.start
        var visited = [position]
        while let next = outline.next(after: position) {
            position = next
            visited.append(position)
        }
        XCTAssertEqual(visited.count, 6)
        XCTAssertEqual(visited.last, Position(segment: 2, offset: offset(of: "Then", in: third)))

        // 从句子中间往后：到下一句的开头；往前：到上一句的开头
        let middle = Position(segment: 0, offset: offset(of: "part", in: first))
        XCTAssertEqual(outline.sentenceStart(middle), Position(segment: 0, offset: offset(of: "The hard", in: first)))
        XCTAssertEqual(outline.next(after: middle), Position(segment: 0, offset: offset(of: "It is", in: first)))
        XCTAssertEqual(outline.previous(before: middle), .start)
        // 跨段
        XCTAssertEqual(outline.previous(before: Position(segment: 1, offset: 5)), Position(segment: 0, offset: offset(of: "It is", in: first)))
        XCTAssertEqual(outline.previous(before: .start), .start)
        var back = visited.last!
        for expected in visited.reversed().dropFirst() {
            back = outline.previous(before: back)
            XCTAssertEqual(back, expected)
        }
    }

    func testSeekingSnapsToTheStartOfASentence() {
        XCTAssertEqual(outline.position(at: 0), .start)
        XCTAssertEqual(outline.position(at: -1), .start)
        XCTAssertEqual(outline.position(at: 1), Position(segment: 2, offset: offset(of: "Then", in: third)))
        let inSecond = outline.progress(Position(segment: 1, offset: 10))
        XCTAssertEqual(outline.position(at: inSecond), Position(segment: 1, offset: 0))
        let inFirst = outline.progress(Position(segment: 0, offset: offset(of: "mapping itself", in: first)))
        XCTAssertEqual(outline.position(at: inFirst), Position(segment: 0, offset: offset(of: "The hard", in: first)))
        XCTAssertEqual(SpeechOutline([]).position(at: 0.5), .start)
    }
}
