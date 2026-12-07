import Foundation
import NaturalLanguage

/// 一批要朗读的文字的「目录」：每一段多长、每一句从哪里开始。
///
/// 朗读的进度条、上一句 / 下一句、拖到某个位置，都靠它在「第几段的第几个字」和「整篇的百分之几」之间换算。
/// 进度按字数算而不是按时间：声音是边读边合成的，后面还没合成的部分有多长事先不知道。
/// 位置里的 offset 是 UTF-16 偏移，和朗读高亮用的一样。
public struct SpeechOutline: Sendable {
    public struct Position: Equatable, Sendable {
        public var segment: Int
        public var offset: Int

        public init(segment: Int, offset: Int) {
            self.segment = segment
            self.offset = offset
        }

        public static let start = Position(segment: 0, offset: 0)
    }

    /// 每一段里每一句的开头。每段至少有一个 0。
    public let starts: [[Int]]
    private let lengths: [Int]
    /// 每一段之前一共有多少字。
    private let before: [Int]
    public let total: Int

    public init(_ texts: [String]) {
        var starts: [[Int]] = [], lengths: [Int] = [], before: [Int] = []
        var total = 0
        for text in texts {
            starts.append(Self.sentenceStarts(text))
            lengths.append(text.utf16.count)
            before.append(total)
            total += text.utf16.count
        }
        self.starts = starts
        self.lengths = lengths
        self.before = before
        self.total = total
    }

    public var sentenceCount: Int { starts.reduce(0) { $0 + $1.count } }

    /// 读到这个位置时，整篇过了多少（0 到 1）。
    public func progress(_ position: Position) -> Double {
        guard total > 0, lengths.indices.contains(position.segment) else { return 0 }
        let offset = min(max(position.offset, 0), lengths[position.segment])
        return Double(before[position.segment] + offset) / Double(total)
    }

    /// 这个位置所在的那一句的开头。
    public func sentenceStart(_ position: Position) -> Position {
        guard starts.indices.contains(position.segment) else { return .start }
        let offset = starts[position.segment].last(where: { $0 <= position.offset }) ?? 0
        return Position(segment: position.segment, offset: offset)
    }

    /// 整篇的百分之几对应哪一句（落在句子中间的，算这一句的开头）。
    public func position(at fraction: Double) -> Position {
        guard total > 0 else { return .start }
        let target = min(Int((min(max(fraction, 0), 1) * Double(total)).rounded(.down)), total - 1)
        let segment = before.lastIndex(where: { $0 <= target }) ?? 0
        return sentenceStart(Position(segment: segment, offset: target - before[segment]))
    }

    /// 下一句的开头。已经是最后一句时为 nil。
    public func next(after position: Position) -> Position? {
        guard starts.indices.contains(position.segment) else { return nil }
        if let offset = starts[position.segment].first(where: { $0 > position.offset }) {
            return Position(segment: position.segment, offset: offset)
        }
        let following = position.segment + 1
        return following < starts.count ? Position(segment: following, offset: 0) : nil
    }

    /// 上一句的开头。已经是第一句时就是第一句的开头。
    public func previous(before position: Position) -> Position {
        let current = sentenceStart(position)
        guard starts.indices.contains(current.segment) else { return .start }
        if let offset = starts[current.segment].last(where: { $0 < current.offset }) {
            return Position(segment: current.segment, offset: offset)
        }
        guard current.segment > 0 else { return .start }
        return Position(segment: current.segment - 1, offset: starts[current.segment - 1].last ?? 0)
    }

    static func sentenceStarts(_ text: String) -> [Int] {
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        tokenizer.setLanguage(.english)
        var out: [Int] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            // 只有标点和空白的「句子」不算
            if text[range].contains(where: { $0.isLetter || $0.isNumber }) {
                out.append(text.utf16.distance(from: text.utf16.startIndex, to: range.lowerBound))
            }
            return true
        }
        if out.isEmpty { return [0] }
        out[0] = 0 // 开头的空白归第一句
        return out
    }
}
