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
    public static func tokens(_ source: String) -> [TextToken] {
        var out: [TextToken] = []
        var offset = 0
        for span in InlineMarkdown.parse(source) {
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

    /// 取纯文本里的一段。
    public static func substring(_ plain: String, _ range: Range<Int>) -> String {
        let ns = plain as NSString
        let lower = max(0, min(range.lowerBound, ns.length))
        let upper = max(lower, min(range.upperBound, ns.length))
        return ns.substring(with: NSRange(location: lower, length: upper - lower))
    }
}
