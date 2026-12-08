import Foundation

// 用户自己的学习数据：记忆本条目、复习日志、进度、足迹。
// 这些类型编码成 JSON 后就是同步接口里每条记录的 data（字段名 snake_case）。

/// 记忆曲线的状态（设计文档第 9 节）。
public struct SRSState: Codable, Hashable, Sendable {
    public var dueAt: Date
    /// 当前间隔，单位天。
    public var interval: Double
    /// 难度系数，初始 2.5，不低于 1.3。
    public var ease: Double
    /// 连续记住的次数。
    public var reps: Int
    /// 忘记的次数。
    public var lapses: Int

    public init(dueAt: Date, interval: Double = 1, ease: Double = 2.5, reps: Int = 0, lapses: Int = 0) {
        self.dueAt = dueAt
        self.interval = interval
        self.ease = ease
        self.reps = reps
        self.lapses = lapses
    }
}

/// 复习时的三档反馈。
public enum ReviewGrade: String, Codable, CaseIterable, Sendable {
    case again  // 忘了
    case hard   // 模糊
    case good   // 记得
}

/// 简化的 SM-2。
public enum SRS {
    static let day: TimeInterval = 86_400
    public static let minEase = 1.3

    /// 新条目：1 天后第一次复习。
    public static func initial(now: Date) -> SRSState {
        SRSState(dueAt: now.addingTimeInterval(day))
    }

    public static func apply(_ grade: ReviewGrade, to state: SRSState, now: Date) -> SRSState {
        var s = state
        switch grade {
        case .good:
            // 间隔序列：1 天、3 天，之后每次乘以难度系数。
            s.interval = s.reps == 0 ? 3 : (s.interval * s.ease).rounded()
            s.reps += 1
        case .hard:
            s.ease = max(minEase, s.ease - 0.15)
        case .again:
            s.interval = 1
            s.ease = max(minEase, s.ease - 0.2)
            s.reps = 0
            s.lapses += 1
        }
        s.dueAt = now.addingTimeInterval(s.interval * day)
        return s
    }

    /// 今天（按本地日历）该不该复习：到期时间在明天零点之前。
    public static func isDue(_ state: SRSState, now: Date, calendar: Calendar = .current) -> Bool {
        let startOfToday = calendar.startOfDay(for: now)
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: startOfToday) else { return state.dueAt <= now }
        return state.dueAt < tomorrow
    }
}

/// 记忆本里的一条。
public struct MemoryItem: Codable, Identifiable, Hashable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case word, sentence, paragraph
    }

    public enum Origin: String, Codable, Sendable {
        case selected  // 在正文里选的
        case manual    // 自己添加的
    }

    public var id: String
    public var type: Kind
    public var text: String
    /// 单词的释义，或句子的中文。
    public var meaning: String?
    public var phonetic: String?
    /// 加入时所在的原句。
    public var context: String?
    public var origin: Origin
    /// 来源，如 `article:<id>`、`scene:<id>#<节>`、`brief:<id>`。
    public var sourceRef: String?
    public var sourceTitle: String?
    public var note: String?
    public var example: String?
    /// 正文里哪些写法算是这个词（小写）。
    public var forms: [String]?
    public var createdAt: Date
    public var srs: SRSState

    public init(
        id: String = UUID().uuidString.lowercased(), type: Kind, text: String, meaning: String? = nil,
        phonetic: String? = nil, context: String? = nil, origin: Origin, sourceRef: String? = nil,
        sourceTitle: String? = nil, note: String? = nil, example: String? = nil, forms: [String]? = nil,
        createdAt: Date, srs: SRSState? = nil
    ) {
        self.id = id
        self.type = type
        self.text = text
        self.meaning = meaning
        self.phonetic = phonetic
        self.context = context
        self.origin = origin
        self.sourceRef = sourceRef
        self.sourceTitle = sourceTitle
        self.note = note
        self.example = example
        self.forms = forms
        self.createdAt = createdAt
        self.srs = srs ?? SRS.initial(now: createdAt)
    }

    /// 判断「是不是同一条」用的键：同类型、同文字（不分大小写、不计首尾空白）。
    public var key: String { Self.key(type: type, text: text) }

    public static func key(type: Kind, text: String) -> String {
        "\(type.rawValue):" + text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// 还没复习过的新条目。
    public var isNew: Bool { srs.reps == 0 && srs.lapses == 0 }
}

/// 一次复习的记录。只追加，不修改。
public struct ReviewLog: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var itemId: String
    public var grade: ReviewGrade
    public var reviewedAt: Date
}

/// 进度标记：某篇日读读完了、某一节学完了、清单里某一项勾上了。
public struct ProgressMark: Codable, Identifiable, Hashable, Sendable {
    /// 目标，如 `article:<id>`、`scene:<id>#<节>`。
    public var id: String
    public var done: Bool
    public var at: Date
}

/// 足迹里的一笔。同一天、同一件事只记一次（id 由这三者拼成，两台设备各记一次也只有一条）。
public struct Activity: Codable, Identifiable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case brief    // 读了一卒
        case article  // 读完一篇日读
        case section  // 学完实战的一节
        case review   // 完成一次复盘
        case item     // 往记忆本里加了一条
    }

    public var id: String
    /// 本地日期 YYYY-MM-DD。
    public var day: String
    public var kind: Kind
    public var ref: String?
    public var title: String?
    public var at: Date

    public static func makeID(day: String, kind: Kind, ref: String?) -> String {
        let safeRef = (ref ?? "").map { c -> Character in
            c.isASCII && (c.isLetter || c.isNumber || "._:#-".contains(c)) ? c : "-"
        }
        return "\(day):\(kind.rawValue):\(String(safeRef))"
    }
}

/// 划词提问的一串：在正文里划出一段文字，就它向 AI 提问，后面可以接着追问。
public struct AskThread: Codable, Identifiable, Hashable, Sendable {
    public struct Message: Codable, Hashable, Sendable {
        public enum Role: String, Codable, Sendable {
            case user, assistant
        }

        public var role: Role
        public var text: String
        public var at: Date
        /// 回答没传完就断了（只对 AI 的回答有意义）。
        public var partial: Bool?
        /// 这一条不是提问，是用户自己写的英文回答，要 AI 按这几条要求来改（只对用户的消息有意义）。
        /// 存的是发出时的要求原文：之后在设置里改了要求，已经问过的不跟着变。
        public var presets: [AskPreset]?

        public init(role: Role, text: String, at: Date, partial: Bool? = nil, presets: [AskPreset]? = nil) {
            self.role = role
            self.text = text
            self.at = at
            self.partial = partial
            self.presets = presets
        }

        /// 发给 AI 的内容：提问就是原文；自己写的回答要连同要求一起拼好。
        public var prompt: String {
            guard role == .user, let presets, !presets.isEmpty else { return text }
            return AskPreset.compose(answer: text, presets: presets)
        }
    }

    public var id: String
    /// 所在的材料，如 `article:<id>`、`scene:<id>#<节>`。
    public var ref: String
    public var title: String?
    /// 所在的那一段的标识（正文里每一段都有一个，全局唯一）。
    public var segment: String
    /// 划出的范围：那一段纯文本里的 UTF-16 偏移。
    public var start: Int
    public var end: Int
    /// 划出的文字。
    public var quote: String
    /// 那一段的纯文本，提问时作为上下文发给 AI。
    public var context: String?
    public var messages: [Message]
    public var createdAt: Date

    public init(
        id: String = UUID().uuidString.lowercased(), ref: String, title: String? = nil, segment: String,
        start: Int, end: Int, quote: String, context: String? = nil, messages: [Message] = [], createdAt: Date
    ) {
        self.id = id
        self.ref = ref
        self.title = title
        self.segment = segment
        self.start = start
        self.end = end
        self.quote = quote
        self.context = context
        self.messages = messages
        self.createdAt = createdAt
    }

    /// 一串里最多问几次。再多就该另起一串了（同步的每条记录有大小上限）。
    public static let maxQuestions = 12

    public var questionCount: Int { messages.reduce(0) { $0 + ($1.role == .user ? 1 : 0) } }

    /// 最后一条是用户的提问，还没有回答（没发出去、被打断，或者 App 中途退出了）。
    public var awaitingAnswer: Bool { messages.last?.role == .user }

    /// 这段文字在正文里的位置。正文改过、原来的位置对不上时，按文字重新找一次；找不到返回 nil。
    public func range(in plain: String) -> Range<Int>? {
        let ns = plain as NSString
        if start >= 0, end <= ns.length, start < end, ns.substring(with: NSRange(location: start, length: end - start)) == quote {
            return start..<end
        }
        let found = ns.range(of: quote)
        return found.location == NSNotFound ? nil : found.location..<(found.location + found.length)
    }
}

/// 把时间取整到毫秒。所有学习数据的时间都先过它，保证存盘、上传、再下载回来还相等。
public func roundedToMillis(_ date: Date) -> Date {
    Date(timeIntervalSince1970: Double(Int64((date.timeIntervalSince1970 * 1000).rounded()) * 1000) / 1_000_000)
}
