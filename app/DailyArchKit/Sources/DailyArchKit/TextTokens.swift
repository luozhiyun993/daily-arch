import Foundation

// 英文正文的处理：解析行内标记、切成可以点的词、找出一个词所在的句子。
// 位置一律用「去掉标记后的纯文本」里的 UTF-16 偏移，这样能直接对上系统语音合成报告的朗读位置。

/// 行内的一小段文字和它的样式。
public struct InlineSpan: Hashable, Sendable {
    public var text: String
    public var bold = false
    public var italic = false
    public var code = false
}

public enum InlineMarkdown {
    /// 解析受限 Markdown 的行内标记：`**加粗**`、`*斜体*`、`` `代码` ``。
    /// 不成对的标记按普通字符处理。
    public static func parse(_ source: String) -> [InlineSpan] {
        var spans: [InlineSpan] = []
        var current = InlineSpan(text: "")
        let chars = Array(source)
        var i = 0

        func flush() {
            if !current.text.isEmpty { spans.append(current) }
            current.text = ""
        }
        func closes(_ marker: [Character], from start: Int) -> Bool {
            guard start + marker.count <= chars.count else { return false }
            var j = start
            while j + marker.count <= chars.count {
                if Array(chars[j..<j + marker.count]) == marker { return j > start }
                j += 1
            }
            return false
        }

        while i < chars.count {
            let c = chars[i]
            if c == "`" {
                if current.code {
                    flush(); current.code = false; i += 1; continue
                }
                if closes(["`"], from: i + 1) {
                    flush(); current.code = true; i += 1; continue
                }
            } else if !current.code, c == "*" {
                let double = i + 1 < chars.count && chars[i + 1] == "*"
                if double {
                    if current.bold {
                        flush(); current.bold = false; i += 2; continue
                    }
                    if closes(["*", "*"], from: i + 2) {
                        flush(); current.bold = true; i += 2; continue
                    }
                } else {
                    if current.italic {
                        flush(); current.italic = false; i += 1; continue
                    }
                    // 两边都是空格的星号是乘号或列表符号，不是斜体
                    let nextIsSpace = i + 1 >= chars.count || chars[i + 1].isWhitespace
                    if !nextIsSpace, closes(["*"], from: i + 1) {
                        flush(); current.italic = true; i += 1; continue
                    }
                }
            }
            current.text.append(c)
            i += 1
        }
        flush()
        return spans
    }

    /// 去掉行内标记后的纯文本。
    public static func plain(_ source: String) -> String {
        parse(source).map(\.text).joined()
    }
}

/// 正文里的一小块：一个词，或者词之间的空白和标点。
public struct TextToken: Hashable, Sendable {
    public let text: String
    public let isWord: Bool
    /// 在纯文本里的位置（UTF-16 偏移）。
    public let start: Int
    public var end: Int { start + text.utf16.count }
    public var bold = false
    public var italic = false
    public var code = false
}

public enum Tokenizer {
    /// 把一段带行内标记的文字切成块。连起来就是去掉标记后的纯文本。
    /// `markup` 为 false 时不解析标记，星号和反引号原样留着（用户自己打的字）。
    public static func tokens(_ source: String, markup: Bool = true) -> [TextToken] {
        var out: [TextToken] = []
        var offset = 0
        for span in markup ? InlineMarkdown.parse(source) : [InlineSpan(text: source)] {
            for piece in split(span.text) {
                out.append(TextToken(
                    text: piece.text, isWord: piece.isWord, start: offset,
                    bold: span.bold, italic: span.italic, code: span.code))
                offset += piece.text.utf16.count
            }
        }
        return out
    }

    /// 词 = 一串字母或数字，中间可以有撇号和连字符（don't、read-heavy）。
    static func split(_ text: String) -> [(text: String, isWord: Bool)] {
        var out: [(String, Bool)] = []
        let chars = Array(text)
        var i = 0
        func isCore(_ c: Character) -> Bool {
            guard c.isLetter || c.isNumber else { return false }
            // 中日韩文字不当作可点的英文词
            return !(c.unicodeScalars.first.map { $0.value >= 0x2E80 } ?? false)
        }
        func isJoiner(_ c: Character) -> Bool { c == "'" || c == "’" || c == "-" || c == "‑" }
        while i < chars.count {
            var j = i
            if isCore(chars[i]) {
                while j < chars.count {
                    if isCore(chars[j]) {
                        j += 1
                    } else if isJoiner(chars[j]), j + 1 < chars.count, isCore(chars[j + 1]) {
                        j += 2
                    } else {
                        break
                    }
                }
                out.append((String(chars[i..<j]), true))
            } else {
                while j < chars.count, !isCore(chars[j]) { j += 1 }
                out.append((String(chars[i..<j]), false))
            }
            i = j
        }
        return out
    }

    /// 找出某个位置所在的句子在纯文本里的范围。
    ///
    /// `sentences` 是服务端分好的句子（可能带行内标记、空白已压缩）。对不上时把整段当成一句。
    public static func sentenceRange(at offset: Int, in plain: String, sentences: [String]) -> Range<Int> {
        let whole = 0..<plain.utf16.count
        let ns = plain as NSString
        var cursor = 0
        for sentence in sentences {
            let needle = InlineMarkdown.plain(sentence).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !needle.isEmpty else { continue }
            let found = ns.range(of: needle, options: [], range: NSRange(location: cursor, length: ns.length - cursor))
            guard found.location != NSNotFound else { return whole }
            if offset >= found.location, offset < found.location + found.length {
                return found.location..<(found.location + found.length)
            }
            cursor = found.location + found.length
        }
        return whole
    }

    /// 没有分好的句子时（提问卡片里的问和答），估出某个位置所在的英文句子。
    ///
    /// 先取这个位置前后连着的那段英文：碰到中文、全角标点、箭头、换行就停，
    /// 因为回答里常见的是「原来的片段 → 改后的片段：中文说明」。
    /// 再在这段里按句号、问号、叹号断句，规则和服务端分句一样保守。最后去掉两头的空白和落单的引号、括号。
    public static func looseSentenceRange(at offset: Int, in plain: String) -> Range<Int> {
        let units = Array(plain.utf16)
        guard !units.isEmpty else { return 0..<0 }
        let at = max(0, min(offset, units.count - 1))
        guard !isBarrier(units[at]) else { return at..<(at + 1) }
        var lower = at, upper = at + 1
        while lower > 0, !isBarrier(units[lower - 1]) { lower -= 1 }
        while upper < units.count, !isBarrier(units[upper]) { upper += 1 }

        var start = lower
        var i = lower
        while i < upper {
            guard isTerminator(units[i]) else {
                i += 1
                continue
            }
            var j = i + 1
            while j < upper, isTerminator(units[j]) { j += 1 }
            while j < upper, closers.contains(units[j]) { j += 1 }
            if j < upper {
                var next = j
                while next < upper, isSpace(units[next]) { next += 1 }
                let notAnEnd = !isSpace(units[j]) // 3.5、example.com、U.S.A
                    || (units[i] == period && j == i + 1 && endsWithAbbreviation(units[start..<i]))
                    || (next < upper && character(units[next])?.isLowercase == true) // 后面接小写，多半不是句末
                if notAnEnd {
                    i = j
                    continue
                }
            }
            if at < j { break }
            start = j
            i = j
        }
        var end = upper
        if i < upper {
            // 停在了包含这个位置的那一句的句末
            var j = i + 1
            while j < upper, isTerminator(units[j]) { j += 1 }
            while j < upper, closers.contains(units[j]) { j += 1 }
            end = j
        }
        let tidy = tidied(start..<end, units)
        return tidy.isEmpty ? at..<(at + 1) : tidy
    }

    private static let period: UInt16 = 0x2E
    private static let openers = Array("\"“‘'([".utf16)
    private static let closers = Array("\"”’')]".utf16)
    private static let abbreviations: Set<String> = [
        "mr", "mrs", "ms", "dr", "prof", "sr", "jr", "st", "vs", "e.g", "i.e", "fig", "inc", "ltd", "u.s", "u.k",
    ]

    private static func character(_ unit: UInt16) -> Character? {
        UnicodeScalar(unit).map(Character.init)
    }

    private static func isSpace(_ unit: UInt16) -> Bool { unit == 0x20 || unit == 0x09 || unit == 0xA0 }
    private static func isTerminator(_ unit: UInt16) -> Bool { unit == 0x2E || unit == 0x21 || unit == 0x3F }

    /// 一段英文到这里为止：换行、箭头、中日韩文字和全角标点。表情（代理对、变体选择符）不算。
    private static func isBarrier(_ unit: UInt16) -> Bool {
        if unit == 0x0A || unit == 0x0D || unit == 0x2028 || unit == 0x2029 { return true }
        return isArrow(UInt32(unit)) || isCJK(UInt32(unit))
    }

    /// 中日韩的文字和标点、全角字符。表情和它的变体选择符（U+FE0F）不在里面。
    static func isCJK(_ value: UInt32) -> Bool {
        switch value {
        case 0x2E80...0xA4CF, 0xAC00...0xD7AF, 0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFFEF, 0x2_0000...0x3_FFFF:
            return true
        default:
            return false
        }
    }

    static func isArrow(_ value: UInt32) -> Bool { (0x2190...0x21FF).contains(value) }

    private static func isWordUnit(_ unit: UInt16) -> Bool {
        guard let c = character(unit) else { return true }
        return c.isLetter || c.isNumber
    }

    /// 句点前的那个词是不是缩写，或者单个大写字母（人名首字母）。
    private static func endsWithAbbreviation(_ units: ArraySlice<UInt16>) -> Bool {
        var i = units.endIndex
        while i > units.startIndex, units[i - 1] == period || (character(units[i - 1])?.isLetter ?? false) { i -= 1 }
        let word = String(decoding: units[i..<units.endIndex], as: UTF16.self)
        if word.count == 1, word.first?.isUppercase == true { return true }
        return abbreviations.contains(word.lowercased())
    }

    /// 去掉两头的空白、零碎的标点，和只有一半的引号、括号；整段被一对引号包着时把引号也去掉。
    private static func tidied(_ range: Range<Int>, _ units: [UInt16]) -> Range<Int> {
        var lo = range.lowerBound, hi = range.upperBound
        var changed = true
        while changed, lo < hi {
            changed = false
            while lo < hi, !isWordUnit(units[lo]), !openers.contains(units[lo]) { lo += 1 }
            while hi > lo, !isWordUnit(units[hi - 1]), !isTerminator(units[hi - 1]), !closers.contains(units[hi - 1]) { hi -= 1 }
            guard lo < hi else { break }
            if let k = openers.firstIndex(of: units[lo]), !units[(lo + 1)..<hi].contains(closers[k]) {
                lo += 1
                changed = true
            } else if let k = closers.firstIndex(of: units[hi - 1]), !units[lo..<(hi - 1)].contains(openers[k]) {
                hi -= 1
                changed = true
            } else if hi - lo > 2, let k = openers.firstIndex(of: units[lo]), units[hi - 1] == closers[k],
                      !units[(lo + 1)..<(hi - 1)].contains(where: { $0 == openers[k] || $0 == closers[k] }) {
                lo += 1
                hi -= 1
                changed = true
            }
        }
        return lo..<max(lo, hi)
    }

    /// 取纯文本里的一段。
    public static func substring(_ plain: String, _ range: Range<Int>) -> String {
        let ns = plain as NSString
        let lower = max(0, min(range.lowerBound, ns.length))
        let upper = max(lower, min(range.upperBound, ns.length))
        return ns.substring(with: NSRange(location: lower, length: upper - lower))
    }
}
