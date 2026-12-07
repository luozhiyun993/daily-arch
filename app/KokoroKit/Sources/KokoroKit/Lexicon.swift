import Foundation

// 这个文件和 EnglishG2P.swift 是 misaki（Kokoro 配套的英语发音库，Apache-2.0）里 en.py 的 Swift 版。
// 模型是照着 misaki 的输出训练的，所以这里的规则尽量一条一条对着原版写，不要「顺手优化」。

/// 一个词：原文、词性、后面有没有空格，以及查出来的音素。
struct Tok {
    var text: String
    var tag: String
    var whitespace: String
    var phonemes: String?
    /// 在原文里的位置（UTF-16 偏移）。
    var range: Range<Int>
    var isHead = true
    var alias: String?
    var stress: Double?
    var currency: String?
    var numFlags = ""
    var prespace = false
    var rating: Int?
}

/// 从后往前查词时带着的上下文：后面那个词是不是元音开头、是不是 to。
struct TokenContext {
    var futureVowel: Bool?
    var futureTo = false
}

enum Phones {
    static let primary: Character = "ˈ"
    static let secondary: Character = "ˌ"
    static let stresses: Set<Character> = ["ˈ", "ˌ"]
    static let vowels = Set("AIOQWYaiuæɑɒɔəɛɜɪʊʌᵻ")
    static let consonants = Set("bdfhjklmnpstvwzðŋɡɹɾʃʒʤʧθ")
    static let diphthongs = Set("AIOQWYʤʧ")
    static let usTaus = Set("AIOWYiuæɑəɛɪɹʊʌ")
    static let puncts = Set(";:,.!?—…\"“”")
    static let nonQuotePuncts = Set(";:,.!?—…")
    static let subtokenJunks = Set("',-._‘’/")
    static let punctTags: Set<String> = [".", ",", "-LRB-", "-RRB-", "``", "\"\"", "''", ":", "$", "#", "NFP"]
    static let punctTagPhonemes = ["-LRB-": "(", "-RRB-": ")", "``": "“", "\"\"": "”", "''": "”"]
    static let currencies: [String: (String, String)] = [
        "$": ("dollar", "cent"), "£": ("pound", "pence"), "€": ("euro", "cent"),
    ]
    static let ordinals: Set<String> = ["st", "nd", "rd", "th"]
    static let symbols = ["%": "percent", "&": "and", "+": "plus", "@": "at"]

    static func stressWeight(_ phonemes: String?) -> Int {
        guard let phonemes else { return 0 }
        return phonemes.reduce(0) { $0 + (diphthongs.contains($1) ? 2 : 1) }
    }

    /// 调整一个词的重音。stress 的含义照 misaki：负数是减弱，正数是加强，nil 不动。
    static func applyStress(_ phonemes: String?, _ stress: Double?) -> String? {
        guard let ps = phonemes, let stress else { return phonemes }
        let hasPrimary = ps.contains(primary), hasSecondary = ps.contains(secondary)
        if stress < -1 {
            return ps.filter { !stresses.contains($0) }
        } else if stress == -1 || ((stress == 0 || stress == -0.5) && hasPrimary) {
            return String(ps.filter { $0 != secondary }.map { $0 == primary ? secondary : $0 })
        } else if (stress == 0 || stress == 0.5 || stress == 1) && !hasPrimary && !hasSecondary {
            guard ps.contains(where: vowels.contains) else { return ps }
            return restress(String(secondary) + ps)
        } else if stress >= 1 && !hasPrimary && hasSecondary {
            return String(ps.map { $0 == secondary ? primary : $0 })
        } else if stress > 1 && !hasPrimary && !hasSecondary {
            guard ps.contains(where: vowels.contains) else { return ps }
            return restress(String(primary) + ps)
        }
        return ps
    }

    /// 把重音符号挪到它后面第一个元音的前面。
    private static func restress(_ ps: String) -> String {
        let chars = Array(ps)
        var keyed: [(Double, Character)] = chars.enumerated().map { (Double($0.offset), $0.element) }
        for (i, c) in chars.enumerated() where stresses.contains(c) {
            if let j = chars[i...].firstIndex(where: vowels.contains) { keyed[i].0 = Double(j) - 0.5 }
        }
        return String(keyed.enumerated().sorted { ($0.element.0, $0.offset) < ($1.element.0, $1.offset) }.map { $0.element.1 })
    }
}

extension String {
    /// Python 的 str.isalpha()
    var isAlpha: Bool { !isEmpty && allSatisfy(\.isLetter) }
    /// 只由 0-9 组成
    var isDigits: Bool { !isEmpty && allSatisfy { $0.isASCII && $0.isNumber } }
    /// Python 的 str.capitalize()
    var pyCapitalized: String { prefix(1).uppercased() + dropFirst().lowercased() }
    /// 词典只收这些字符：字母、撇号、连字符。
    var isLexiconText: Bool {
        unicodeScalars.allSatisfy { $0 == "'" || $0 == "-" || ("A"..."Z").contains($0) || ("a"..."z").contains($0) }
    }
}

/// 发音词典。gold 是人工校对过的，silver 是机器生成的。
final class Lexicon: @unchecked Sendable {
    typealias Result = (ps: String?, rating: Int?)

    let british: Bool
    private let golds: NSDictionary
    private let silvers: NSDictionary
    /// 两本词典都没有的词：技术词和专有名词，见 app/scripts/kokoro-extras。
    private let extras: NSDictionary
    private let capStresses = (0.5, 2.0)

    init(british: Bool, directory: URL) throws {
        self.british = british
        let prefix = british ? "gb" : "us"
        func load(_ name: String) throws -> NSDictionary {
            let data = try Data(contentsOf: directory.appendingPathComponent("\(prefix)_\(name).json"), options: .mappedIfSafe)
            guard let dictionary = try JSONSerialization.jsonObject(with: data) as? NSDictionary else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return dictionary
        }
        golds = try load("gold")
        silvers = try load("silver")
        if let url = Bundle.module.url(forResource: "extra_\(prefix)", withExtension: "json"),
           let data = try? Data(contentsOf: url), let dictionary = try? JSONSerialization.jsonObject(with: data) as? NSDictionary {
            extras = dictionary
        } else {
            extras = [:]
        }
    }

    // misaki 载入词典时会给每个小写词补一个首字母大写的写法（反过来也补）。这里查的时候再算，效果一样。
    private func entry(_ dictionary: NSDictionary, _ word: String) -> Any? {
        if let value = dictionary[word] { return value }
        guard word.count >= 2 else { return nil }
        let lower = word.lowercased()
        if word == lower {
            let capitalized = word.pyCapitalized
            return capitalized == word ? nil : dictionary[capitalized]
        }
        return word == lower.pyCapitalized ? dictionary[lower] : nil
    }

    private func gold(_ word: String) -> Any? { entry(golds, word) }
    private func silver(_ word: String) -> Any? { entry(silvers, word) ?? entry(extras, word) }
    private func goldString(_ word: String, _ key: String = "DEFAULT") -> String? {
        let value = gold(word)
        if let text = value as? String { return text }
        return (value as? NSDictionary)?[key] as? String
    }

    static func parentTag(_ tag: String?) -> String? {
        guard let tag else { return nil }
        if tag.hasPrefix("VB") { return "VERB" }
        if tag.hasPrefix("NN") { return "NOUN" }
        if tag.hasPrefix("ADV") || tag.hasPrefix("RB") { return "ADV" }
        if tag.hasPrefix("ADJ") || tag.hasPrefix("JJ") { return "ADJ" }
        return tag
    }

    /// 带 -ed、-ing 的词，词干按动词的念法查（recorded 的 record 是动词）。
    /// 原版跟着整个词的词性走；这里的词性是估的，没有那么准，所以直接认定是动词。
    private static func verbTag(_ tag: String?) -> String {
        if let tag, tag.hasPrefix("VB") { return tag }
        return "VB"
    }

    /// 按字母一个一个念，比如 LLM。
    func spelled(_ word: String) -> Result {
        var joined = ""
        for c in word where c.isLetter {
            guard let ps = gold(c.uppercased()) as? String else { return (nil, nil) }
            joined += ps
        }
        guard let ps = Phones.applyStress(joined, 0) else { return (nil, nil) }
        guard let last = ps.lastIndex(of: Phones.secondary) else { return (ps, 3) }
        return (ps.replacingCharacters(in: last...last, with: String(Phones.primary)), 3)
    }

    private func specialCase(_ word: String, _ tag: String?, _ stress: Double?, _ ctx: TokenContext?) -> Result {
        if let symbol = Phones.symbols[word] { return lookup(symbol, nil, nil, ctx) }
        let trimmed = word.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if trimmed.contains("."), word.replacingOccurrences(of: ".", with: "").isAlpha,
           (word.split(separator: ".").map(\.count).max() ?? 0) < 3 {
            return spelled(word)
        }
        let futureVowel = ctx?.futureVowel
        let tag = tag ?? ""
        switch word {
        case "a", "A":
            return (tag == "DT" ? "ɐ" : "ˈA", 4)
        case "am", "Am", "AM":
            if tag.hasPrefix("NN") { return spelled(word) }
            if futureVowel == nil || word != "am" || (stress ?? 0) > 0 { return (goldString("am"), 4) }
            return ("ɐm", 4)
        case "an", "An", "AN":
            if word == "AN", tag.hasPrefix("NN") { return spelled(word) }
            return ("ɐn", 4)
        case "I" where tag == "PRP":
            return ("\(Phones.secondary)I", 4)
        case "by", "By", "BY":
            // 注意：Swift 的 where 只管一串模式里的最后一个，所以这里用 if
            if Lexicon.parentTag(tag) == "ADV" { return ("bˈI", 4) }
        case "to", "To":
            return (toPhonemes(futureVowel), 4)
        case "TO" where tag == "TO" || tag == "IN":
            return (toPhonemes(futureVowel), 4)
        case "in", "In":
            return ((futureVowel == nil || tag != "IN" ? "ˈ" : "") + "ɪn", 4)
        case "IN" where tag != "NNP":
            return ((futureVowel == nil || tag != "IN" ? "ˈ" : "") + "ɪn", 4)
        case "the", "The":
            return (futureVowel == true ? "ði" : "ðə", 4)
        case "THE" where tag == "DT":
            return (futureVowel == true ? "ði" : "ðə", 4)
        case "used", "Used", "USED":
            if tag == "VBD" || tag == "JJ", ctx?.futureTo == true { return (goldString("used", "VBD"), 4) }
            return (goldString("used"), 4)
        default:
            break
        }
        if tag == "IN", ["vs", "vs."].contains(word.lowercased()) { return lookup("versus", nil, nil, ctx) }
        return (nil, nil)
    }

    private func toPhonemes(_ futureVowel: Bool?) -> String? {
        switch futureVowel {
        case nil: return goldString("to")
        case false?: return "tə"
        case true?: return "tʊ"
        }
    }

    func isKnown(_ word: String) -> Bool {
        if gold(word) != nil || Phones.symbols[word] != nil || silver(word) != nil { return true }
        if !word.isAlpha || !word.isLexiconText { return false }
        if word.count == 1 { return true }
        if word == word.uppercased(), gold(word.lowercased()) != nil { return true }
        let rest = String(word.dropFirst())
        return rest == rest.uppercased()
    }

    func lookup(_ original: String, _ tag: String?, _ stress: Double?, _ ctx: TokenContext?) -> Result {
        var word = original
        var isProperNoun: Bool?
        if word == word.uppercased(), gold(word) == nil {
            word = word.lowercased()
            isProperNoun = tag == "NNP"
        }
        var value = gold(word)
        var rating = 4
        if value == nil {
            // 全大写的专有名词原版不查 silver（宁可按字母念）。补充词表是专门收这类词的，照查。
            value = isProperNoun == true ? entry(extras, word) : silver(word)
            rating = 3
        }
        var ps: String?
        if let variants = value as? NSDictionary {
            var key = tag ?? ""
            if let ctx, ctx.futureVowel == nil, variants["None"] != nil {
                key = "None"
            } else if variants[key] == nil {
                key = Lexicon.parentTag(tag) ?? ""
            }
            ps = (variants[key] ?? variants["DEFAULT"]) as? String
        } else {
            ps = value as? String
        }
        if ps == nil || (isProperNoun == true && !(ps ?? "").contains(Phones.primary)) {
            let spelledOut = spelled(word)
            if spelledOut.ps != nil { return spelledOut }
        }
        guard ps != nil else { return (nil, nil) }
        return (Phones.applyStress(ps, stress), rating)
    }

    // 下面三组是给没收进词典的变形词用的：复数、过去式、进行时。

    private func addS(_ stem: String?) -> String? {
        guard let stem, let last = stem.last else { return nil }
        if "ptkfθ".contains(last) { return stem + "s" }
        if "szʃʒʧʤ".contains(last) { return stem + (british ? "ɪ" : "ᵻ") + "z" }
        return stem + "z"
    }

    func stemS(_ word: String, _ tag: String?, _ stress: Double?, _ ctx: TokenContext?) -> Result {
        guard word.count >= 3, word.hasSuffix("s") else { return (nil, nil) }
        let stem: String
        if !word.hasSuffix("ss"), isKnown(String(word.dropLast())) {
            stem = String(word.dropLast())
        } else if word.hasSuffix("'s") || (word.count > 4 && word.hasSuffix("es") && !word.hasSuffix("ies")),
                  isKnown(String(word.dropLast(2))) {
            stem = String(word.dropLast(2))
        } else if word.count > 4, word.hasSuffix("ies"), isKnown(word.dropLast(3) + "y") {
            stem = word.dropLast(3) + "y"
        } else {
            return (nil, nil)
        }
        let found = lookup(stem, tag, stress, ctx)
        return (addS(found.ps), found.rating)
    }

    private func addEd(_ stem: String?) -> String? {
        guard let stem, let last = stem.last else { return nil }
        if "pkfθʃsʧ".contains(last) { return stem + "t" }
        if last == "d" { return stem + (british ? "ɪ" : "ᵻ") + "d" }
        if last != "t" { return stem + "d" }
        if british || stem.count < 2 { return stem + "ɪd" }
        if Phones.usTaus.contains(stem[stem.index(stem.endIndex, offsetBy: -2)]) { return stem.dropLast() + "ɾᵻd" }
        return stem + "ᵻd"
    }

    func stemEd(_ word: String, _ tag: String?, _ stress: Double?, _ ctx: TokenContext?) -> Result {
        guard word.count >= 4, word.hasSuffix("d") else { return (nil, nil) }
        let stem: String
        if !word.hasSuffix("dd"), isKnown(String(word.dropLast())) {
            stem = String(word.dropLast())
        } else if word.count > 4, word.hasSuffix("ed"), !word.hasSuffix("eed"), isKnown(String(word.dropLast(2))) {
            stem = String(word.dropLast(2))
        } else {
            return (nil, nil)
        }
        let found = lookup(stem, Lexicon.verbTag(tag), stress, ctx)
        return (addEd(found.ps), found.rating)
    }

    private func addIng(_ stem: String?) -> String? {
        guard let stem, let last = stem.last else { return nil }
        if british {
            if "əː".contains(last) { return nil }
        } else if stem.count > 1, last == "t", Phones.usTaus.contains(stem[stem.index(stem.endIndex, offsetBy: -2)]) {
            return stem.dropLast() + "ɾɪŋ"
        }
        return stem + "ɪŋ"
    }

    private static let doubledBeforeIng = try! NSRegularExpression(pattern: "([bcdgklmnprstvxz])\\1ing$|cking$")

    func stemIng(_ word: String, _ tag: String?, _ stress: Double?, _ ctx: TokenContext?) -> Result {
        guard word.count >= 5, word.hasSuffix("ing") else { return (nil, nil) }
        let stem: String
        if word.count > 5, isKnown(String(word.dropLast(3))) {
            stem = String(word.dropLast(3))
        } else if isKnown(word.dropLast(3) + "e") {
            stem = word.dropLast(3) + "e"
        } else if word.count > 5,
                  Lexicon.doubledBeforeIng.firstMatch(in: word, range: NSRange(word.startIndex..., in: word)) != nil,
                  isKnown(String(word.dropLast(4))) {
            stem = String(word.dropLast(4))
        } else {
            return (nil, nil)
        }
        let found = lookup(stem, Lexicon.verbTag(tag), stress, ctx)
        return (addIng(found.ps), found.rating)
    }

    func word(_ original: String, _ tag: String?, _ stress: Double?, _ ctx: TokenContext?) -> Result {
        let special = specialCase(original, tag, stress, ctx)
        if special.ps != nil { return special }
        var word = original
        let lower = word.lowercased()
        let rest = String(word.dropFirst())
        if word.count > 1, word.replacingOccurrences(of: "'", with: "").isAlpha, word != lower,
           tag != "NNP" || word.count > 7, gold(word) == nil, silver(word) == nil,
           word == word.uppercased() || rest == rest.lowercased(),
           gold(lower) != nil || silver(lower) != nil
            || stemS(lower, tag, stress, ctx).ps != nil || stemEd(lower, tag, stress, ctx).ps != nil
            || stemIng(lower, tag, stress, ctx).ps != nil {
            word = lower
        }
        if isKnown(word) { return lookup(word, tag, stress, ctx) }
        if word.hasSuffix("s'"), isKnown(word.dropLast(2) + "'s") { return lookup(word.dropLast(2) + "'s", tag, stress, ctx) }
        if word.hasSuffix("'"), isKnown(String(word.dropLast())) { return lookup(String(word.dropLast()), tag, stress, ctx) }
        let plural = stemS(word, tag, stress, ctx)
        if plural.ps != nil { return plural }
        let past = stemEd(word, tag, stress, ctx)
        if past.ps != nil { return past }
        let progressive = stemIng(word, tag, stress ?? 0.5, ctx)
        if progressive.ps != nil { return progressive }
        return (nil, nil)
    }

    private static func isCurrencyAmount(_ word: String) -> Bool {
        let parts = word.split(separator: ".", omittingEmptySubsequences: false)
        if parts.count == 1 { return true }
        if parts.count > 2 { return false }
        return parts[1].count < 3
    }

    private static let trailingLetters = try! NSRegularExpression(pattern: "[a-z']+$")

    func number(_ original: String, currency: String?, isHead: Bool) -> Result {
        var word = original
        var suffix: String?
        if let match = Lexicon.trailingLetters.firstMatch(in: word, range: NSRange(word.startIndex..., in: word)),
           let range = Range(match.range, in: word) {
            suffix = String(word[range])
            word = String(word[..<range.lowerBound])
        }
        var result: [Result] = []
        if word.hasPrefix("-") {
            result.append(lookup("minus", nil, nil, nil))
            word.removeFirst()
        }
        func say(_ words: [String]) {
            for w in words where !w.isEmpty && w != "and" {
                result.append(lookup(w, nil, w == "point" ? -2 : nil, nil))
            }
        }
        func sayInt(_ digits: some StringProtocol) {
            if let value = Int(digits), digits.count <= 15 {
                say(NumberWords.cardinal(value))
            } else {
                for digit in digits { say(NumberWords.cardinal(digit.wholeNumberValue ?? 0)) }
            }
        }
        let plain = word.replacingOccurrences(of: ",", with: "")
        let isOrdinal = suffix.map(Phones.ordinals.contains) ?? false
        if word.isDigits, isOrdinal, let value = Int(word) {
            say(NumberWords.ordinal(value))
        } else if result.isEmpty, word.count == 4, Phones.currencies[currency ?? ""] == nil, word.isDigits, let value = Int(word) {
            say(NumberWords.year(value))
        } else if !isHead, !word.contains(".") {
            let digits = Array(plain)
            if digits.first == "0" || digits.count > 3 {
                for digit in digits { sayInt(String(digit)) }
            } else if digits.count == 3, !plain.hasSuffix("00") {
                sayInt(String(digits[0]))
                if digits[1] == "0" {
                    result.append(lookup("O", nil, -2, nil))
                    sayInt(String(digits[2]))
                } else {
                    sayInt(String(digits[1...]))
                }
            } else {
                sayInt(plain)
            }
        } else if word.filter({ $0 == "." }).count > 1 || !isHead {
            for part in plain.split(separator: ".") {
                let digits = Array(part)
                if digits.first == "0" || (digits.count != 2 && digits.dropFirst().contains { $0 != "0" }) {
                    for digit in digits { sayInt(String(digit)) }
                } else {
                    sayInt(part)
                }
            }
        } else if let units = Phones.currencies[currency ?? ""], Lexicon.isCurrencyAmount(word) {
            var pairs = zip(plain.split(separator: ".", omittingEmptySubsequences: false), [units.0, units.1])
                .map { (Int($0.0) ?? 0, $0.1) }
            if pairs.count > 1 {
                if pairs[1].0 == 0 { pairs = [pairs[0]] } else if pairs[0].0 == 0 { pairs = [pairs[1]] }
            }
            for (index, (amount, unit)) in pairs.enumerated() {
                if index > 0 { result.append(lookup("and", nil, nil, nil)) }
                say(NumberWords.cardinal(amount))
                result.append(abs(amount) != 1 && unit != "pence" ? stemS(unit + "s", nil, nil, nil) : lookup(unit, nil, nil, nil))
            }
        } else if word.isDigits {
            sayInt(word)
        } else if !word.contains(".") {
            guard let value = Int(plain) else { return (nil, nil) }
            say(isOrdinal ? NumberWords.ordinal(value) : NumberWords.cardinal(value))
        } else if plain.hasPrefix(".") {
            say(["point"])
            for digit in plain.dropFirst() { sayInt(String(digit)) }
        } else {
            guard let words = NumberWords.decimal(plain) else { return (nil, nil) }
            say(words)
        }
        let spoken = result.compactMap(\.ps)
        guard !spoken.isEmpty else { return (nil, nil) }
        let joined = spoken.joined(separator: " ")
        let rating = result.compactMap(\.rating).min()
        switch suffix {
        case "s", "'s": return (addS(joined), rating)
        case "ed", "'d": return (addEd(joined), rating)
        case "ing": return (addIng(joined), rating)
        default: return (joined, rating)
        }
    }

    private func appendCurrency(_ ps: String?, _ currency: String?) -> String? {
        guard let ps, let currency, let units = Phones.currencies[currency] else { return ps }
        guard let name = stemS(units.0 + "s", nil, nil, nil).ps else { return ps }
        return "\(ps) \(name)"
    }

    static func isNumber(_ original: String, isHead: Bool) -> Bool {
        guard original.contains(where: { $0.isASCII && $0.isNumber }) else { return false }
        var word = original
        for suffix in ["ing", "'d", "ed", "'s", "st", "nd", "rd", "th", "s"] where word.hasSuffix(suffix) {
            word = String(word.dropLast(suffix.count))
            break
        }
        return word.enumerated().allSatisfy { index, c in
            (c.isASCII && c.isNumber) || c == "," || c == "." || (isHead && index == 0 && c == "-")
        }
    }

    /// 查一个词。查不到返回 nil，由调用方决定怎么办。
    func callAsFunction(_ token: Tok, _ ctx: TokenContext) -> Result {
        var word = (token.alias ?? token.text)
            .replacingOccurrences(of: "‘", with: "'").replacingOccurrences(of: "’", with: "'")
            .precomposedStringWithCompatibilityMapping
        word = String(word.map { c in
            guard c.isNumber, !c.isASCII, let value = c.wholeNumberValue else { return c }
            return Character(String(value))
        })
        let stress: Double? = word == word.lowercased() ? nil : (word == word.uppercased() ? capStresses.1 : capStresses.0)
        let found = self.word(word, token.tag, stress, ctx)
        if found.ps != nil {
            return (Phones.applyStress(appendCurrency(found.ps, token.currency), token.stress), found.rating)
        }
        if Lexicon.isNumber(word, isHead: token.isHead) {
            let spoken = number(word, currency: token.currency, isHead: token.isHead)
            return (Phones.applyStress(spoken.ps, token.stress), spoken.rating)
        }
        return (nil, nil)
    }
}
