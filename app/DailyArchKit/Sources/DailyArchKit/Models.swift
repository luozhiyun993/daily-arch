import Foundation

// 这些类型对应服务端 /v1/daily 和 /v1/contents/{id} 的响应。
// 字段名在 JSON 里是 snake_case，由 ServerJSON 统一转换。

/// 内容的出处。
public struct Source: Codable, Hashable, Sendable {
    public var name: String?
    public var url: String?
}

/// 一卒：每天的一句话。
public struct Brief: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let text: String
    public let zh: String?
    public let level: String?
    public let source: Source?
    public let scope: String
    /// 是不是自己的 Agent 推的（否则是广播）。
    public let mine: Bool
    public let publishedAt: Date
    public let sentences: [String]
}

/// 日读在列表里的样子：没有正文。
public struct ArticleSummary: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let category: String?
    public let level: String?
    public let title: String?
    public let scope: String
    public let mine: Bool
    public let publishedAt: Date
    public let wordCount: Int
    public let minutes: Int
    public let hasZh: Bool
    public let source: Source?
}

/// 正文的一个块。服务端已经把受限 Markdown 拆好并分了句。
public struct Block: Codable, Hashable, Sendable {
    public enum Kind: String, Sendable {
        case heading, paragraph, listItem = "list_item"
    }

    public let type: String
    public let level: Int?
    public let ordered: Bool?
    public let text: String
    public let zh: String?
    public let sentences: [String]

    /// 不认识的类型按段落显示，保证旧版 App 遇到新类型也不丢内容。
    public var kind: Kind { Kind(rawValue: type) ?? .paragraph }
}

public struct GlossaryItem: Codable, Hashable, Sendable {
    public let term: String
    public let meaning: String
    public let example: String?
}

/// 一篇日读的全文。
public struct Article: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let category: String?
    public let level: String?
    public let title: String?
    public let scope: String
    public let mine: Bool
    public let publishedAt: Date
    public let wordCount: Int
    public let minutes: Int
    public let hasZh: Bool
    public let source: Source?
    public let body: String?
    public let zh: String?
    /// 译文是否已按块对齐到 `blocks[].zh`。为 false 时译文只能整体显示。
    public let zhAligned: Bool?
    public let glossary: [GlossaryItem]?
    public let blocks: [Block]?
}

/// 某一天的内容。
public struct Daily: Codable, Hashable, Sendable {
    public let date: String
    public let briefs: [Brief]
    public let articles: [ArticleSummary]

    public var isEmpty: Bool { briefs.isEmpty && articles.isEmpty }
}

/// CEFR 六级。
public enum CEFR: String, CaseIterable, Comparable, Codable, Sendable {
    case a1 = "A1", a2 = "A2", b1 = "B1", b2 = "B2", c1 = "C1", c2 = "C2"

    private var rank: Int { Self.allCases.firstIndex(of: self)! }

    public static func < (lhs: CEFR, rhs: CEFR) -> Bool { lhs.rank < rhs.rank }

    /// 内容等级与用户等级相同或高一级时，标「适合你」。
    public func fits(userLevel: CEFR) -> Bool {
        rank == userLevel.rank || rank == userLevel.rank + 1
    }
}

/// 内置栏目的中文名。Agent 推的自定义栏目没有中文名，直接显示标识。
public enum Category {
    private static let names: [String: String] = [
        "world": "国际", "politics": "政治", "economy": "经济", "business": "商业",
        "tech": "科技", "ai": "AI", "science": "科学", "health": "健康",
        "culture": "文化", "sports": "体育", "life": "生活", "climate": "环境",
    ]

    public static func displayName(_ key: String?) -> String {
        guard let key, !key.isEmpty else { return "未分类" }
        return names[key] ?? key
    }
}

/// 日期在接口里是 YYYY-MM-DD 字符串。这里集中处理它和 Date 的转换。
public enum DayString {
    public static func make(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    public static func date(_ day: String, calendar: Calendar = .current) -> Date? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    public static func shift(_ day: String, by days: Int, calendar: Calendar = .current) -> String {
        guard let d = date(day, calendar: calendar),
              let moved = calendar.date(byAdding: .day, value: days, to: d) else { return day }
        return make(moved, calendar: calendar)
    }
}
