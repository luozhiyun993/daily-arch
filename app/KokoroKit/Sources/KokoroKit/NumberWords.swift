import Foundation

/// 把数字写成英文单词，写法跟 Python 的 num2words 一致（去掉了 and，朗读时本来也不念）。
enum NumberWords {
    private static let small = [
        "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
        "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen",
    ]
    private static let tens = ["", "", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"]
    private static let scales: [(Int, String)] = [
        (1_000_000_000_000, "trillion"), (1_000_000_000, "billion"), (1_000_000, "million"), (1000, "thousand"),
    ]
    private static let irregularOrdinals = [
        "one": "first", "two": "second", "three": "third", "five": "fifth", "eight": "eighth", "nine": "ninth",
        "twelve": "twelfth",
    ]

    static func cardinal(_ value: Int) -> [String] {
        if value < 0 { return ["minus"] + cardinal(-value) }
        if value < 20 { return [small[value]] }
        if value < 100 {
            return value % 10 == 0 ? [tens[value / 10]] : [tens[value / 10], small[value % 10]]
        }
        if value < 1000 {
            return [small[value / 100], "hundred"] + (value % 100 == 0 ? [] : cardinal(value % 100))
        }
        for (scale, name) in scales where value >= scale {
            return cardinal(value / scale) + [name] + (value % scale == 0 ? [] : cardinal(value % scale))
        }
        return []
    }

    static func ordinal(_ value: Int) -> [String] {
        var words = cardinal(value)
        guard let last = words.popLast() else { return [] }
        if let irregular = irregularOrdinals[last] {
            words.append(irregular)
        } else if last.hasSuffix("y") {
            words.append(last.dropLast() + "ieth")
        } else {
            words.append(last + "th")
        }
        return words
    }

    /// 年份的念法：1999 是 nineteen ninety-nine，2005 是 two thousand five，1905 是 nineteen oh five。
    static func year(_ value: Int) -> [String] {
        let high = value / 100, low = value % 100
        if high == 0 || (high % 10 == 0 && low < 10) || high >= 100 { return cardinal(value) }
        if low == 0 { return cardinal(high) + ["hundred"] }
        if low < 10 { return cardinal(high) + ["oh", small[low]] }
        return cardinal(high) + cardinal(low)
    }

    /// 小数：整数部分照常念，小数点后一位一位念。传进来的是 "3.50" 这样的字符串。
    static func decimal(_ text: String) -> [String]? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, let whole = Int(parts[0].isEmpty ? "0" : parts[0]) else { return nil }
        var fraction = String(parts[1])
        guard fraction.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        while fraction.count > 1, fraction.hasSuffix("0") { fraction.removeLast() }
        if fraction.isEmpty { fraction = "0" }
        return cardinal(whole) + ["point"] + fraction.compactMap { $0.wholeNumberValue }.map { small[$0] }
    }
}
