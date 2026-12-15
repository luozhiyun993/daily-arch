import Foundation

// 提问卡片的第二档「改我的回答」：用户用英文写下自己的回答，勾几条要求，让 AI 照着改。
// 这里是要求本身（内置四条，可以在设置里改）、怎么把它们拼进发给 AI 的那条消息，
// 以及怎么从回答里认出「改好的句子」。

/// 一条要求：名字显示在卡片上，说明是发给 AI 的话。
public struct AskPreset: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var prompt: String

    public init(id: String = UUID().uuidString.lowercased(), title: String, prompt: String) {
        self.id = id
        self.title = title
        self.prompt = prompt
    }

    public static let builtIn: [AskPreset] = [
        AskPreset(id: "native", title: "更地道", prompt: "改写成母语者自然会说的版本，意思不变。"),
        AskPreset(id: "grammar", title: "纠正语法", prompt: "指出语法、用词和搭配上的错误并改正。"),
        AskPreset(id: "why", title: "讲讲为什么", prompt: "每一处改动都说明为什么要这样改。"),
        AskPreset(id: "simpler", title: "用更简单的词", prompt: "用更简单、更常用的词再说一遍。"),
    ]

    /// 第一次用时默认勾上的。
    public static let defaultSelection = ["native", "grammar"]

    public static let maxCount = 6
    public static let maxTitle = 12
    public static let maxPrompt = 100
    /// 自己写的回答最长多少字。连同要求一起不能超过服务端对一条提问的上限。
    public static let maxAnswer = 1000

    // MARK: 存取（只存在本机，和等级、字号这些设置一样）

    public static let storageKey = "askPresets"
    public static let selectionKey = "askPresetSelection"

    /// 用户的那一组要求。没改过就是内置的四条。
    public static func load(from defaults: UserDefaults = .standard) -> [AskPreset] {
        guard let data = defaults.data(forKey: storageKey) else { return builtIn }
        return decode(data)
    }

    public static func decode(_ data: Data) -> [AskPreset] {
        guard !data.isEmpty, let saved = try? JSONDecoder().decode([AskPreset].self, from: data) else { return builtIn }
        return sanitized(saved)
    }

    public static func encode(_ presets: [AskPreset]) -> Data {
        (try? JSONEncoder().encode(sanitized(presets))) ?? Data()
    }

    /// 去掉空的、重复的，截到上限。
    public static func sanitized(_ presets: [AskPreset]) -> [AskPreset] {
        var seen = Set<String>()
        var out: [AskPreset] = []
        for preset in presets {
            let title = String(preset.title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxTitle))
            let prompt = String(preset.prompt.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxPrompt))
            guard !title.isEmpty, !prompt.isEmpty, !preset.id.isEmpty, seen.insert(preset.id).inserted else { continue }
            out.append(AskPreset(id: preset.id, title: title, prompt: prompt))
            if out.count == maxCount { break }
        }
        return out
    }

    // MARK: 拼进提问

    /// 把自己写的回答和勾选的要求拼成发给 AI 的一条消息。
    public static func compose(answer: String, presets: [AskPreset]) -> String {
        let mine = String(answer.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxAnswer))
        var lines = ["针对划出的内容，我用英文写了下面这段话：", "<<<", mine, ">>>", "请按这些要求处理我写的这段话："]
        for (index, preset) in presets.prefix(maxCount).enumerated() {
            lines.append("\(index + 1). \(preset.prompt.prefix(maxPrompt))")
        }
        lines.append("格式：先写改好的完整英文，每一行都以「> 」开头。我写了几段就写几行，一段一行，"
            + "第二段起每一段前面同样要有「> 」（要给不止一个版本时，每个版本的每一段也各占一行；本来就没问题的段落原样写）。"
            + "然后用简体中文逐条说明，每条一行，以「- 」开头：先写原来的片段，再写「→」，再写改后的片段，最后写原因。不要客套。")
        return lines.joined(separator: "\n")
    }
}

/// AI 回答里的一行。
public enum AskAnswerLine: Equatable, Sendable {
    /// 普通的一行，可能带列表记号（「•」或「1.」）；`heading` 是标题行。内容里的行内标记原样留着。
    case text(marker: String?, content: String, heading: Bool)
    /// 以「> 」开头的一行：一句可以直接拿去用的英文（改好的句子、例句）。已经去掉了外面的引号和加粗。
    case english(String)

    /// 把回答按行拆开。空行丢掉。
    ///
    /// 改写有好几段时，AI 常常只在第一段前面写「> 」，后面几段就是普通的一行。
    /// 所以紧跟在英文句子后面、整行都是英文的，也算英文句子。
    ///
    /// `unfinished`：回答还在往外蹦字。这时最后一行可能没写完（先到的是英文，后面才是中文），
    /// 先不按上面那条规则把它算成英文句子，等这一行写完再说，免得它一会儿是一块、一会儿又不是。
    public static func parse(_ answer: String, unfinished: Bool = false) -> [AskAnswerLine] {
        var out: [AskAnswerLine] = []
        let lines = answer.split(whereSeparator: \.isNewline)
        let open = unfinished && answer.last?.isNewline == false
        for (number, raw) in lines.enumerated() {
            var line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            if let match = line.firstMatch(of: #/^(>\s*)+/#) {
                line.removeSubrange(match.range)
                let english = plain(line)
                if !english.isEmpty { out.append(.english(english)) }
                continue
            }
            if case .english = out.last, !(open && number == lines.count - 1), looksEnglish(line) {
                out.append(.english(plain(line)))
                continue
            }
            var marker: String?
            var heading = false
            if let match = line.firstMatch(of: #/^[-*•]\s+/#) {
                marker = "•"
                line.removeSubrange(match.range)
            } else if let match = line.firstMatch(of: #/^(\d{1,2})[.)、](?!\d)\s*/#) {
                marker = "\(match.1)."
                line.removeSubrange(match.range)
            } else if let match = line.firstMatch(of: #/^\#{1,6}\s+/#) {
                heading = true
                line.removeSubrange(match.range)
            }
            out.append(.text(marker: marker, content: line, heading: heading))
        }
        return out
    }

    /// 这一行是不是一段英文：没有中文，不是列表、标题，也不是「原来 → 改后」那样的说明或以冒号结尾的小标题
    /// （小标题常常整个加粗，所以去掉外面的标记再看）。要有好几个词；只有一两个词的（Thanks! / Best,）
    /// 得以句末的标点或逗号结尾才算，免得把 Notes 这样的小标题也算进来。
    static func looksEnglish(_ line: String) -> Bool {
        guard line.firstMatch(of: #/^([-*•]\s|\d{1,2}[.)、](?!\d)|\#{1,6}\s)/#) == nil else { return false }
        guard let last = plain(line).last, last != ":" else { return false }
        var letters = 0, spaces = 0
        for scalar in line.unicodeScalars {
            if Tokenizer.isCJK(scalar.value) || Tokenizer.isArrow(scalar.value) { return false }
            if scalar.isASCII, scalar.properties.isAlphabetic { letters += 1 }
            if scalar == " " { spaces += 1 }
        }
        if letters >= 4 && spaces >= 1 { return true }
        return letters >= 2 && ".!?,\"”'’)".contains(last)
    }

    /// 去掉包在一句英文外面的加粗、行内代码和引号。
    static func plain(_ line: String) -> String {
        var text = line.trimmingCharacters(in: .whitespaces)
        let wrappers: [(String, String)] = [("**", "**"), ("`", "`"), ("\"", "\""), ("“", "”"), ("*", "*")]
        var changed = true
        while changed {
            changed = false
            for (open, close) in wrappers
            where text.count > open.count + close.count && text.hasPrefix(open) && text.hasSuffix(close) {
                // 句子里面自己还有同样的记号时不动它（"Yes," he said, "no." 这种）
                let inner = text.dropFirst(open.count).dropLast(close.count)
                guard !inner.contains(open), !inner.contains(close) else { continue }
                text = inner.trimmingCharacters(in: .whitespaces)
                changed = true
            }
        }
        return text
    }
}
