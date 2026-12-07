import Foundation
import NaturalLanguage

/// 一个词（或一个标点）和它该怎么念。
public struct PhonemeToken: Sendable, Equatable {
    public var text: String
    public var phonemes: String
    /// 后面有没有空格。
    public var whitespace: Bool
    /// 在原文里的位置（UTF-16 偏移）。
    public var range: Range<Int>
}

/// 英文转音素：misaki 的 en.G2P 的 Swift 版。
/// 原版用 spaCy 分词和判断词性，这里用系统的 NaturalLanguage 代替，两者在少数词上判断不同。
/// 原版查不到的词交给 espeak（GPL，不能打进 App），这里换成自己的一套简单规则。
public final class EnglishG2P: @unchecked Sendable {
    let lexicon: Lexicon
    public var british: Bool { lexicon.british }

    public init(british: Bool, lexiconDirectory: URL) throws {
        lexicon = try Lexicon(british: british, directory: lexiconDirectory)
    }

    public func callAsFunction(_ text: String) -> [PhonemeToken] {
        var words = retokenize(Tokenizer.tokens(in: text, keepsDot: keepsDot))
        var ctx = TokenContext()
        for index in words.indices.reversed() {
            if words[index].count == 1 {
                var token = words[index][0]
                if token.phonemes == nil { (token.phonemes, token.rating) = lexicon(token, ctx) }
                if token.phonemes == nil { (token.phonemes, token.rating) = fallback(token) }
                ctx = EnglishG2P.context(after: ctx, phonemes: token.phonemes, token: token)
                words[index][0] = token
                continue
            }
            // 没有空格隔开的一串（比如 retrieval-augmented、p99）：先整个查，查不到就从左边一点点缩短
            var group = words[index]
            var left = 0, right = group.count
            var needsFallback = false
            while left < right {
                let slice = Array(group[left..<right])
                let merged = slice.contains { $0.alias != nil || $0.phonemes != nil } ? nil : EnglishG2P.merge(slice, unknown: nil)
                let found: Lexicon.Result = merged.map { lexicon($0, ctx) } ?? (nil, nil)
                if let ps = found.ps, let merged {
                    group[left].phonemes = ps
                    group[left].rating = found.rating
                    for other in (left + 1)..<right {
                        group[other].phonemes = ""
                        group[other].rating = found.rating
                    }
                    ctx = EnglishG2P.context(after: ctx, phonemes: ps, token: merged)
                    right = left
                    left = 0
                } else if left + 1 < right {
                    left += 1
                } else {
                    right -= 1
                    if group[right].phonemes == nil {
                        if group[right].text.allSatisfy(Phones.subtokenJunks.contains) {
                            group[right].phonemes = ""
                            group[right].rating = 3
                        } else {
                            needsFallback = true
                            break
                        }
                    }
                    left = 0
                }
            }
            if needsFallback {
                let found = fallback(EnglishG2P.merge(group, unknown: nil))
                for other in group.indices {
                    group[other].phonemes = other == 0 ? found.ps : ""
                    group[other].rating = found.rating
                }
            } else {
                EnglishG2P.resolve(&group)
            }
            words[index] = group
        }
        return words.map { group in
            let token = group.count == 1 ? group[0] : EnglishG2P.merge(group, unknown: "")
            // 模型用的是 misaki 1.x 的音素表：闪音写成 T，喉塞音写成 t
            let phonemes = (token.phonemes ?? "").replacingOccurrences(of: "ɾ", with: "T").replacingOccurrences(of: "ʔ", with: "t")
            return PhonemeToken(text: token.text, phonemes: phonemes, whitespace: !token.whitespace.isEmpty, range: token.range)
        }
    }

    // MARK: 分词之后的整理

    private static let subtokenPattern = try! NSRegularExpression(pattern:
        #"^['‘’]+|\p{Lu}(?=\p{Lu}\p{Ll})|(?:^-)?(?:\d?[,.]?\d)+|[-_]+|['‘’]{2,}|\p{L}*?(?:['‘’]\p{L})*?\p{Ll}(?=\p{Lu})|\p{L}+(?:['‘’]\p{L})*|[^-_\p{L}'‘’\d]|['‘’]+$"#)

    /// 把一个词再切细：驼峰、数字和字母、连字符都分开。返回每一小段和它在词里的位置。
    static func subtokenize(_ text: String) -> [(text: String, range: Range<Int>)] {
        let ns = text as NSString
        return subtokenPattern.matches(in: text, range: NSRange(location: 0, length: ns.length)).map {
            (ns.substring(with: $0.range), $0.range.location..<($0.range.location + $0.range.length))
        }
    }

    /// 标点直接定下来怎么念，其余的词按「中间有没有空格」分组。
    private func retokenize(_ tokens: [Tok]) -> [[Tok]] {
        var words: [(tokens: [Tok], open: Bool)] = []
        var currency: String?
        for (i, token) in tokens.enumerated() {
            var parts: [Tok] = token.phonemes != nil ? [token] : EnglishG2P.subtokenize(token.text).map { part in
                var sub = token
                sub.text = part.text
                sub.whitespace = ""
                sub.range = (token.range.lowerBound + part.range.lowerBound)..<(token.range.lowerBound + part.range.upperBound)
                return sub
            }
            if parts.isEmpty { continue }
            parts[parts.count - 1].whitespace = token.whitespace
            for j in parts.indices {
                var part = parts[j]
                if part.tag == "$", Phones.currencies[part.text] != nil {
                    currency = part.text
                    part.phonemes = ""
                    part.rating = 4
                } else if part.tag == ":", part.text == "-" || part.text == "–" {
                    part.phonemes = "—"
                    part.rating = 3
                } else if Phones.punctTags.contains(part.tag), !part.text.allSatisfy({ $0.isASCII && $0.isLetter }) {
                    part.phonemes = Phones.punctTagPhonemes[part.tag] ?? String(part.text.filter(Phones.puncts.contains))
                    part.rating = 4
                } else if currency != nil {
                    if part.tag != "CD" {
                        currency = nil
                    } else if j + 1 == parts.count, i + 1 == tokens.count || tokens[i + 1].tag != "CD" {
                        part.currency = currency
                    }
                } else if j > 0, j < parts.count - 1, part.text == "2",
                          let before = parts[j - 1].text.last, let after = parts[j + 1].text.first, before.isLetter, after.isLetter {
                    part.alias = "to"
                }
                if part.alias != nil || part.phonemes != nil {
                    words.append(([part], false))
                } else if let last = words.last, last.open, last.tokens.last?.whitespace.isEmpty == true {
                    part.isHead = false
                    words[words.count - 1].tokens.append(part)
                } else {
                    words.append(([part], part.whitespace.isEmpty))
                }
            }
        }
        return words.map(\.tokens)
    }

    static func context(after ctx: TokenContext, phonemes: String?, token: Tok) -> TokenContext {
        var vowel = ctx.futureVowel
        for c in phonemes ?? "" {
            if Phones.nonQuotePuncts.contains(c) { vowel = nil; break }
            if Phones.vowels.contains(c) { vowel = true; break }
            if Phones.consonants.contains(c) { vowel = false; break }
        }
        let futureTo = token.text == "to" || token.text == "To" || (token.text == "TO" && (token.tag == "TO" || token.tag == "IN"))
        return TokenContext(futureVowel: vowel, futureTo: futureTo)
    }

    /// 一组里每一小段都有了音素之后：决定要不要在中间加空格，以及哪些重音要减弱。
    static func resolve(_ tokens: inout [Tok]) {
        let text = merge(tokens, unknown: nil).text
        let kinds = Set(text.filter { !Phones.subtokenJunks.contains($0) }.map { c in
            c.isLetter ? 0 : (c.isASCII && c.isNumber ? 1 : 2)
        })
        let prespace = text.contains(" ") || text.contains("/") || kinds.count > 1
        for i in tokens.indices {
            if tokens[i].phonemes == nil {
                if i == tokens.count - 1, tokens[i].text.count == 1, Phones.nonQuotePuncts.contains(tokens[i].text.first!) {
                    tokens[i].phonemes = tokens[i].text
                    tokens[i].rating = 3
                } else if tokens[i].text.allSatisfy(Phones.subtokenJunks.contains) {
                    tokens[i].phonemes = ""
                    tokens[i].rating = 3
                }
            } else if i > 0 {
                tokens[i].prespace = prespace
            }
        }
        if prespace { return }
        var indices: [(primary: Bool, weight: Int, index: Int)] = []
        for (i, token) in tokens.enumerated() {
            guard let ps = token.phonemes, !ps.isEmpty else { continue }
            indices.append((ps.contains(Phones.primary), Phones.stressWeight(ps), i))
        }
        if indices.count == 2, tokens[indices[0].index].text.count == 1 {
            let i = indices[1].index
            tokens[i].phonemes = Phones.applyStress(tokens[i].phonemes, -0.5)
            return
        }
        if indices.count < 2 || indices.filter(\.primary).count <= (indices.count + 1) / 2 { return }
        indices.sort { ($0.primary ? 1 : 0, $0.weight, $0.index) < ($1.primary ? 1 : 0, $1.weight, $1.index) }
        for entry in indices.prefix(indices.count / 2) {
            tokens[entry.index].phonemes = Phones.applyStress(tokens[entry.index].phonemes, -0.5)
        }
    }

    /// 把一组小段合回一个词。unknown 为 nil 时不合音素（只是为了拿整个词去查词典）。
    static func merge(_ tokens: [Tok], unknown: String?) -> Tok {
        var phonemes: String?
        if let unknown {
            var joined = ""
            for token in tokens {
                if token.prespace, let last = joined.last, !last.isWhitespace, !(token.phonemes ?? "").isEmpty { joined += " " }
                joined += token.phonemes ?? unknown
            }
            phonemes = joined
        }
        func caseWeight(_ text: String) -> Int { text.reduce(0) { $0 + (String($1) == String($1).lowercased() ? 1 : 2) } }
        var best = tokens[0]
        for token in tokens.dropFirst() where caseWeight(token.text) > caseWeight(best.text) { best = token }
        let stresses = Set(tokens.compactMap(\.stress))
        let ratings = tokens.map(\.rating)
        var merged = Tok(
            text: tokens.dropLast().map { $0.text + $0.whitespace }.joined() + tokens[tokens.count - 1].text,
            tag: best.tag,
            whitespace: tokens[tokens.count - 1].whitespace,
            phonemes: phonemes,
            range: tokens[0].range.lowerBound..<tokens[tokens.count - 1].range.upperBound)
        merged.isHead = tokens[0].isHead
        merged.stress = stresses.count == 1 ? stresses.first : nil
        merged.currency = tokens.compactMap(\.currency).max()
        merged.numFlags = String(Set(tokens.flatMap { Array($0.numFlags) }).sorted())
        merged.prespace = tokens[0].prespace
        merged.rating = ratings.contains(nil) ? nil : ratings.compactMap { $0 }.min()
        return merged
    }

    // MARK: 词典里没有的词

    private static let dottedTitles: Set<String> = [
        "Dr.", "Mr.", "Mrs.", "Ms.", "Prof.", "St.", "Jr.", "Sr.", "Inc.", "Ltd.", "Co.", "Mt.", "Gen.", "Sen.", "Gov.", "etc.",
    ]

    /// 词尾的句点是不是这个词的一部分（U.S.、Dr.、vs.），而不是句号。
    private func keepsDot(_ word: String) -> Bool {
        if word.lowercased() == "vs." { return true }
        let letters = word.split(separator: ".", omittingEmptySubsequences: false)
        if letters.count >= 3, letters.last == "", letters.dropLast().allSatisfy({ $0.count == 1 && $0.allSatisfy(\.isLetter) }) {
            return true
        }
        return EnglishG2P.dottedTitles.contains(word) && lexicon.isKnown(word)
    }

    /// 词典查不到时：拆成小段各自再查一次，还查不到的字母词就猜。猜不出来的（比如中文）不念。
    private func fallback(_ token: Tok) -> Lexicon.Result {
        var spoken: [String] = []
        for part in EnglishG2P.subtokenize(token.alias ?? token.text) {
            if part.text.allSatisfy(Phones.subtokenJunks.contains) { continue }
            var sub = token
            sub.text = part.text
            sub.alias = nil
            sub.currency = nil
            if let ps = lexicon(sub, TokenContext()).ps {
                spoken.append(ps)
                continue
            }
            // 带重音符号的字母（café）去掉符号再试
            let plain = part.text.applyingTransform(.stripDiacritics, reverse: false) ?? part.text
            guard plain.isAlpha, plain.isLexiconText else { continue }
            sub.text = plain
            if let ps = lexicon(sub, TokenContext()).ps ?? guess(plain) { spoken.append(ps) }
        }
        return (spoken.joined(separator: " "), 1)
    }

    private func guess(_ word: String) -> String? {
        let lower = word.lowercased()
        let letters = Array(lower)
        if letters.count <= 3 || !letters.contains(where: "aeiouy".contains) { return lexicon.spelled(word).ps }
        // 两个认识的词拼起来的（比如 webhook）
        if letters.count >= 6 {
            for cut in stride(from: letters.count - 3, through: 3, by: -1) {
                if let head = lexicon.word(String(letters[..<cut]), nil, nil, nil).ps,
                   let tail = lexicon.word(String(letters[cut...]), nil, nil, nil).ps {
                    return head + (Phones.applyStress(tail, -0.5) ?? tail)
                }
            }
        }
        return LetterSounds.pronounce(lower, british: lexicon.british)
    }
}

/// 最后的办法：按拼写猜发音。只求能听懂，不求准。
enum LetterSounds {
    private static let rules: [(String, String)] = [
        ("tion", "ʃən"), ("sion", "ʒən"), ("ough", "O"), ("augh", "ɔ"), ("eigh", "A"), ("igh", "I"),
        ("tch", "ʧ"), ("sch", "sk"), ("dge", "ʤ"),
        ("ch", "ʧ"), ("sh", "ʃ"), ("th", "θ"), ("ph", "f"), ("wh", "w"), ("ck", "k"), ("ng", "ŋ"), ("qu", "kw"),
        ("kn", "n"), ("wr", "ɹ"),
        ("ee", "i"), ("ea", "i"), ("oo", "u"), ("ou", "W"), ("ow", "O"), ("oi", "Y"), ("oy", "Y"), ("ai", "A"),
        ("ay", "A"), ("au", "ɔ"), ("aw", "ɔ"), ("oa", "O"), ("ie", "i"), ("ei", "A"), ("ey", "i"), ("ue", "u"),
        ("ew", "ju"), ("ar", "ɑɹ"), ("er", "əɹ"), ("ir", "ɜɹ"), ("ur", "ɜɹ"), ("or", "ɔɹ"),
        ("a", "æ"), ("e", "ɛ"), ("i", "ɪ"), ("o", "ɑ"), ("u", "ʌ"), ("y", "i"),
        ("b", "b"), ("c", "k"), ("d", "d"), ("f", "f"), ("g", "ɡ"), ("h", "h"), ("j", "ʤ"), ("k", "k"), ("l", "l"),
        ("m", "m"), ("n", "n"), ("p", "p"), ("q", "k"), ("r", "ɹ"), ("s", "s"), ("t", "t"), ("v", "v"), ("w", "w"),
        ("x", "ks"), ("z", "z"),
    ]
    private static let longVowels: [Character: String] = ["a": "A", "e": "i", "i": "I", "o": "O", "u": "u"]
    private static let vowelLetters = Set("aeiou")

    static func pronounce(_ word: String, british: Bool) -> String {
        var letters = Array(word.lowercased().filter { $0.isASCII && $0.isLetter })
        var magic: Int?
        // 词尾不发音的 e：前面隔一个辅音的元音念长音（make、code）
        if letters.count > 3, letters.last == "e", !vowelLetters.contains(letters[letters.count - 2]),
           vowelLetters.contains(letters[letters.count - 3]), !vowelLetters.contains(letters[letters.count - 4]) {
            letters.removeLast()
            magic = letters.count - 2
        }
        var output = ""
        var i = 0
        while i < letters.count {
            let c = letters[i]
            let next: Character? = i + 1 < letters.count ? letters[i + 1] : nil
            if i == magic, let long = longVowels[c] {
                output += long
                i += 1
            } else if c == "y", i == 0 {
                output += "j"
                i += 1
            } else if c == "c", let next, "eiy".contains(next) {
                output += "s"
                i += 1
            } else if let next, c == next, !vowelLetters.contains(c) {
                i += 1 // 双写的辅音只念一次
            } else if let rule = rules.first(where: { letters[i...].starts(with: $0.0) }) {
                output += rule.1
                i += rule.0.count
            } else {
                i += 1
            }
        }
        if british {
            // 英音的音素表里没有 O、æ，r 在元音后不卷舌
            output = output.replacingOccurrences(of: "O", with: "Q").replacingOccurrences(of: "æ", with: "a")
                .replacingOccurrences(of: "ɑɹ", with: "ɑː").replacingOccurrences(of: "əɹ", with: "ə")
                .replacingOccurrences(of: "ɜɹ", with: "ɜː").replacingOccurrences(of: "ɔɹ", with: "ɔː")
                .replacingOccurrences(of: "ɑ", with: "ɒ").replacingOccurrences(of: "ɒː", with: "ɑː")
        }
        guard let vowel = output.firstIndex(where: Phones.vowels.contains) else { return output }
        output.insert(Phones.primary, at: vowel)
        return output
    }
}

/// 把一段英文切成词和标点，并给每个词估一个词性。相当于 misaki 里 spaCy 干的活。
enum Tokenizer {
    static func tokens(in text: String, keepsDot: (String) -> Bool) -> [Tok] {
        let chars = Array(text)
        var offsets: [Int] = []
        offsets.reserveCapacity(chars.count + 1)
        var offset = 0
        for c in chars {
            offsets.append(offset)
            offset += c.utf16.count
        }
        offsets.append(offset)

        var tokens: [Tok] = []
        func emit(_ lo: Int, _ hi: Int, _ tag: String) {
            tokens.append(Tok(text: String(chars[lo..<hi]), tag: tag, whitespace: "", range: offsets[lo]..<offsets[hi]))
        }

        /// 带连字符的词（human-in-the-loop）拆开，每一段各有各的词性，中间不留空格。
        func emitWord(_ lo: Int, _ hi: Int) {
            var start = lo
            for i in lo..<hi where chars[i] == "-" && i > lo && i + 1 < hi && chars[i - 1].isLetter && chars[i + 1].isLetter {
                emit(start, i, "")
                emit(i, i + 1, "HYPH")
                start = i + 1
            }
            emit(start, hi, "")
        }

        var index = 0
        while index < chars.count {
            if chars[index].isWhitespace {
                index += 1
                continue
            }
            var end = index
            while end < chars.count, !chars[end].isWhitespace { end += 1 }
            if separators.contains(String(chars[index..<end])) {
                var token = Tok(text: String(chars[index..<end]), tag: "SYM", whitespace: "", range: offsets[index]..<offsets[end])
                token.phonemes = ","
                token.rating = 3
                tokens.append(token)
                if end < chars.count { tokens[tokens.count - 1].whitespace = " " }
                index = end
                continue
            }
            var a = index, b = end
            var openedSingleQuote = false
            // 前面的括号、引号、货币符号
            leading: while a < b {
                switch chars[a] {
                case "(", "[", "{": emit(a, a + 1, "-LRB-")
                case "\"", "“": emit(a, a + 1, "``")
                case "'", "‘":
                    guard b - a > 1 else { break leading }
                    emit(a, a + 1, "``")
                    openedSingleQuote = true
                case "$", "£", "€": emit(a, a + 1, "$")
                case "#": emit(a, a + 1, "#")
                case "—", "–", "…": emit(a, a + 1, ":")
                default: break leading
                }
                a += 1
            }
            // 后面的标点，先记下来，等中间的词放进去之后再补
            var trailing: [(Int, Int, String)] = []
            trailingLoop: while b > a {
                let c = chars[b - 1]
                switch c {
                case ")", "]", "}": trailing.append((b - 1, b, "-RRB-"))
                case "\"", "”": trailing.append((b - 1, b, "''"))
                case "'", "’":
                    // users' 这种所有格的撇号留在词里
                    if !openedSingleQuote, b - 2 >= a, chars[b - 2].isLetter { break trailingLoop }
                    trailing.append((b - 1, b, "''"))
                case ",": trailing.append((b - 1, b, ","))
                case "!", "?": trailing.append((b - 1, b, "."))
                case ":", ";", "—", "–", "…": trailing.append((b - 1, b, ":"))
                case ".":
                    if b - a >= 3, chars[b - 2] == ".", chars[b - 3] == "." {
                        trailing.append((b - 3, b, ":"))
                        b -= 3
                        continue trailingLoop
                    }
                    if keepsDot(String(chars[a..<b])) { break trailingLoop }
                    trailing.append((b - 1, b, "."))
                default: break trailingLoop
                }
                b -= 1
            }
            // 中间：破折号和省略号把词隔开
            var start = a
            var i = a
            while i < b {
                var length = 0
                if chars[i] == "—" || chars[i] == "–" || chars[i] == "…" {
                    length = 1
                } else if chars[i] == ".", i + 2 < b, chars[i + 1] == ".", chars[i + 2] == "." {
                    length = 3
                } else if chars[i] == "-", i + 1 < b, chars[i + 1] == "-" {
                    length = 2
                }
                if length > 0 {
                    if start < i { emitWord(start, i) }
                    if length == 2 {
                        // 两个连字符当破折号
                        tokens.append(Tok(text: "—", tag: ":", whitespace: "", range: offsets[i]..<offsets[i + 2]))
                    } else {
                        emit(i, i + length, ":")
                    }
                    i += length
                    start = i
                } else {
                    i += 1
                }
            }
            if start < b {
                let alone = b - start == 1 && (chars[start] == "-" || chars[start] == "–")
                if alone { emit(start, b, ":") } else { emitWord(start, b) }
            }
            for mark in trailing.reversed() { emit(mark.0, mark.1, mark.2) }
            if end < chars.count, !tokens.isEmpty { tokens[tokens.count - 1].whitespace = " " }
            index = end
        }
        tag(&tokens, in: text)
        return tokens
    }

    /// 单独出现时只当作停顿的符号：Browser / App、Request -> Response。
    private static let separators: Set<String> = ["/", "|", "->", "→", "=>", "⇒", "<-", "←", "·", "•", "~", "*"]

    /// 给还没有词性的词（tag 为空的）估词性。写成 spaCy 用的那套标记，因为词典里的多音词是按它分的。
    private static func tag(_ tokens: inout [Tok], in text: String) {
        var tagged: [(range: Range<Int>, tag: NLTag?)] = []
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        tagger.string = text
        tagger.setLanguage(.english, range: text.startIndex..<text.endIndex)
        tagger.enumerateTags(
            in: text.startIndex..<text.endIndex, unit: .word, scheme: .lexicalClass,
            options: [.omitWhitespace, .omitPunctuation]
        ) { tag, range in
            let lower = range.lowerBound.utf16Offset(in: text), upper = range.upperBound.utf16Offset(in: text)
            tagged.append((lower..<upper, tag))
            return true
        }
        let utf16 = Array(text.utf16)
        func caseWeight(_ range: Range<Int>) -> Int {
            let piece = String(utf16CodeUnits: Array(utf16[range]), count: range.count)
            return piece.reduce(0) { $0 + (String($1) == String($1).lowercased() ? 1 : 2) }
        }
        var cursor = 0
        for i in tokens.indices where tokens[i].tag.isEmpty {
            let range = tokens[i].range
            while cursor < tagged.count, tagged[cursor].range.upperBound <= range.lowerBound { cursor += 1 }
            // 一个词可能被系统切成几段（isn't 切成 is 和 n't）：跟 misaki 一样，取「分量」最重的那段的词性
            var best: (weight: Int, tag: NLTag?)?
            var probe = cursor
            while probe < tagged.count, tagged[probe].range.lowerBound < range.upperBound {
                let weight = caseWeight(tagged[probe].range.clamped(to: range))
                if best == nil || weight > best!.weight { best = (weight, tagged[probe].tag) }
                probe += 1
            }
            tokens[i].tag = penn(best?.tag, tokens[i].text)
        }
        // 系统的词性判断比 spaCy 弱，名词和动词经常分不清，而 record、present、close 这些词两种念法不一样。
        // 用前后的词再纠正一遍。这几条只对有两种念法的词起作用，判断错了也只是回到另一种念法。
        let wordIndices = tokens.indices.filter {
            !Phones.punctTags.contains(tokens[$0].tag) && tokens[$0].tag != "HYPH" && tokens[$0].tag != "SYM"
        }
        for (position, i) in wordIndices.enumerated() {
            let lower = tokens[i].text.lowercased()
            let previous = position > 0 && wordIndices[position - 1] == i - 1 && !tokens[i - 1].whitespace.isEmpty
                ? tokens[i - 1].text.lowercased() : nil
            let next = position + 1 < wordIndices.count && wordIndices[position + 1] == i + 1 && !tokens[i].whitespace.isEmpty
                ? tokens[i + 1].text.lowercased() : nil
            let tag = tokens[i].tag
            if tag == "NN" || tag == "JJ" || tag == "RB" {
                // 后面紧跟 the、it 这类词的，是动词：redirects the browser、Close the door
                if let next, objectCues.contains(next), previous.map(nounCues.contains) != true {
                    tokens[i].tag = "VB"
                } else if let previous, verbCues.contains(previous) {
                    tokens[i].tag = "VB"
                } else if tag != "RB", lower.hasSuffix("ed") {
                    // retrieval-augmented、a recorded call：-ed 的词按分词念
                    tokens[i].tag = "VBN"
                }
            } else if tag.hasPrefix("VB"), let previous, nounCues.contains(previous) {
                // 前面是 the、a、my 的，是名词：the record、a present
                tokens[i].tag = "NN"
            }
            switch lower {
            case "to": tokens[i].tag = "TO"
            case "vs", "vs.": tokens[i].tag = "IN"
            case "a": tokens[i].tag = next != nil ? "DT" : "NN"
            case "i": if tokens[i].text == "I" { tokens[i].tag = "PRP" }
            case "read":
                // read 当形容词念 /rɛd/ 的情况（well-read）很少见，系统却常把 read-heavy 里的 read 判成形容词
                if tokens[i].tag.hasPrefix("VB") { tokens[i].tag = readTag(previous: previous) } else { tokens[i].tag = "NN" }
            case "used":
                tokens[i].tag = previous.map(beForms.contains) == true ? "VBN" : "VBD"
            default: break
            }
        }
    }

    private static let objectCues: Set<String> = [
        "the", "a", "an", "this", "that", "these", "those", "my", "your", "his", "her", "its", "our", "their",
        "it", "them", "him", "us", "me", "each", "every",
    ]
    private static let nounCues: Set<String> = [
        "the", "a", "an", "my", "your", "his", "her", "its", "our", "their", "of", "no", "each", "every", "some", "any",
        "another",
    ]
    private static let verbCues: Set<String> = [
        "will", "would", "can", "could", "should", "must", "may", "might", "shall", "don't", "doesn't", "didn't",
        "won't", "can't", "cannot", "couldn't", "wouldn't", "shouldn't", "let's", "please", "i", "we", "they", "you",
        "i'll", "we'll", "they'll", "you'll",
    ]
    private static let beForms: Set<String> = ["is", "are", "was", "were", "be", "been", "being", "'s", "'re", "isn't", "aren't", "it's"]
    private static let baseFormCues: Set<String> = [
        "to", "will", "would", "can", "could", "should", "must", "may", "might", "shall", "do", "does", "did", "don't",
        "doesn't", "didn't", "won't", "can't", "cannot", "let's", "please", "and", "or", "then", "not", "never", "always",
        "just", "also", "you'll", "i'll", "we'll", "they'll", "you", "we", "they",
    ]

    /// read 的现在时念 /riːd/，过去时念 /rɛd/。没有句法分析，只能看前一个词猜。
    private static func readTag(previous: String?) -> String {
        guard let previous else { return "VB" } // 句子开头：祈使句
        if baseFormCues.contains(previous) { return "VB" }
        return "VBD"
    }

    private static func penn(_ tag: NLTag?, _ text: String) -> String {
        if let first = text.first, first.isNumber { return "CD" }
        // 全大写的词（API、ID）当专有名词，除非是 NOT、MUST 这种只是为了强调而大写的常用词
        if text.count > 1, text == text.uppercased(), text != text.lowercased(), !shouted.contains(text.lowercased()) {
            return "NNP"
        }
        switch tag {
        case .noun?: return "NN"
        case .verb?: return "VB"
        case .adjective?: return "JJ"
        case .adverb?: return "RB"
        case .pronoun?: return "PRP"
        case .determiner?: return "DT"
        case .particle?: return "RP"
        case .preposition?: return "IN"
        case .number?: return "CD"
        case .conjunction?: return "CC"
        case .interjection?: return "UH"
        default: return "NN"
        }
    }

    private static let shouted: Set<String> = [
        "and", "or", "but", "not", "no", "yes", "the", "of", "to", "in", "on", "at", "by", "for", "with", "from", "is",
        "are", "was", "be", "do", "does", "did", "if", "so", "as", "all", "any", "you", "we", "he", "she", "it", "they",
        "my", "your", "our", "this", "that", "must", "never", "always", "only", "very", "now", "new", "ok", "can", "will",
        "should", "may", "one", "two", "more", "most", "what", "why", "how", "when", "who", "do", "don't", "stop", "note",
    ]
}
