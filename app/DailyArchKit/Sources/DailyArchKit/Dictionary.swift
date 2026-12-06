import Foundation

/// 词典里的一个词条（服务端 /v1/dict/{word}）。
public struct DictEntry: Codable, Hashable, Sendable {
    public let word: String
    public let phonetic: String?
    public let translation: [String]
    public let definition: [String]?
    /// 词形变化：past、done、ing、third、plural、comparative、superlative。
    public let forms: [String: String]?
    public let tags: [String]?
    public let collins: Int?
    public let oxford: Bool?

    private static let formOrder = ["third", "past", "done", "ing", "plural", "comparative", "superlative"]
    private static let formNames = [
        "third": "第三人称单数", "past": "过去式", "done": "过去分词", "ing": "现在分词",
        "plural": "复数", "comparative": "比较级", "superlative": "最高级",
    ]

    /// 词形变化，按固定顺序排好，带中文名。
    public var formList: [(name: String, value: String)] {
        guard let forms else { return [] }
        return Self.formOrder.compactMap { key in forms[key].map { (Self.formNames[key] ?? key, $0) } }
    }
}

/// 查一个词的结果：词条本身和它的原形，至少有一个。
public struct DictResult: Codable, Hashable, Sendable {
    public let query: String
    public let entry: DictEntry?
    public let lemma: DictEntry?

    /// 浮窗里显示哪一条：词条本身优先；它只是「xx 的过去式」这类说明时，原形更有用。
    public var primary: DictEntry? {
        if let entry, let lemma, entry.translation.count == 1, entry.translation[0].contains(lemma.word) {
            return lemma
        }
        return entry ?? lemma
    }

    /// 加入记忆本时用哪个词：有原形就记原形（记 run，不记 running）。
    public var headword: String { lemma?.word ?? entry?.word ?? query }

    /// 正文里哪些写法算是这个词（都是小写）。用来给已加入的词画下划线。
    public var surfaceForms: [String] {
        var set: Set<String> = [query.lowercased(), headword.lowercased()]
        for entry in [entry, lemma].compactMap({ $0 }) {
            set.insert(entry.word.lowercased())
            for value in (entry.forms ?? [:]).values { set.insert(value.lowercased()) }
        }
        return set.sorted()
    }
}
