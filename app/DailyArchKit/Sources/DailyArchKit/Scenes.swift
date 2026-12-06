import Foundation

// 实战项目。格式的唯一来源是 skills/daily-arch-push/references/blocks.md。

/// 一对英文和中文，两边都可能没有。
public struct TextPair: Codable, Hashable, Sendable {
    public var en: String?
    public var zh: String?
}

public struct TrackRef: Codable, Hashable, Sendable {
    public let key: String
    public let title: String
}

/// 项目在列表里的样子：没有内容块。
public struct SceneSummary: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let track: TrackRef
    public let title: String
    public let titleZh: String
    public let summary: String
    public let level: String
    public let minutes: Int?
    public let scope: String
    public let mine: Bool
    public let schema: Int
    public let sectionKeys: [String]?
}

/// 栏目和它下面的项目。
public struct Track: Codable, Identifiable, Hashable, Sendable {
    public let key: String
    public let title: String
    public let scenes: [SceneSummary]
    public var id: String { key }
}

public struct TrackList: Codable, Hashable, Sendable {
    public let tracks: [Track]
}

/// 一个完整的项目。
public struct LearningScene: Decodable, Identifiable, Hashable, Sendable {
    public let id: String
    public let track: TrackRef
    public let title: String
    public let titleZh: String
    public let summary: String
    public let level: String
    public let minutes: Int?
    public let scope: String
    public let mine: Bool
    public let schema: Int
    public let sections: [SceneSection]

    /// 进度里用的目标名。
    public func ref(section: SceneSection) -> String { "scene:\(id)#\(section.key)" }
}

public struct SceneSection: Decodable, Identifiable, Hashable, Sendable {
    public let key: String
    public let title: String
    public let subtitle: String?
    public let icon: String?
    public let minutes: Int?
    public let blocks: [SceneBlock]
    public var id: String { key }

    /// 卡片上的内容汇总，如「5 词 · 3 句 · 1 张图」。
    public var contentSummary: String {
        var words = 0, sentences = 0, questions = 0, diagrams = 0, dialogues = 0
        for block in blocks {
            switch block.content {
            case .vocab(let items): words += items.count
            case .phrases(let items): sentences += items.count
            case .qa: questions += 1
            case .diagram: diagrams += 1
            case .dialogue: dialogues += 1
            default: break
            }
        }
        var parts: [String] = []
        if words > 0 { parts.append("\(words) 词") }
        if sentences > 0 { parts.append("\(sentences) 句") }
        if dialogues > 0 { parts.append("\(dialogues) 段对话") }
        if questions > 0 { parts.append("\(questions) 个问题") }
        if diagrams > 0 { parts.append("\(diagrams) 张图") }
        if parts.isEmpty { parts.append("\(blocks.count) 块内容") }
        return parts.joined(separator: " · ")
    }
}

public struct VocabItem: Codable, Hashable, Sendable {
    public let term: String
    public let ipa: String?
    public let pos: String?
    public let meaning: String
    public let collocation: String?
    public let example: TextPair?
}

public struct PhraseItem: Codable, Hashable, Sendable {
    public let tag: String?
    public let en: String
    public let zh: String?
}

public struct Dialogue: Codable, Hashable, Sendable {
    public struct Role: Codable, Hashable, Sendable {
        public let id: String
        public let name: String
        public let learner: Bool?
    }

    public struct Turn: Codable, Hashable, Sendable {
        public let role: String
        public let en: String
        public let zh: String?
        public let hint: String?
    }

    public let context: String?
    public let roles: [Role]
    public let turns: [Turn]

    public var learnerRole: String? { roles.first { $0.learner == true }?.id }

    public func name(of role: String) -> String { roles.first { $0.id == role }?.name ?? role }
}

public struct QABlock: Codable, Hashable, Sendable {
    public struct Answer: Codable, Hashable, Sendable {
        public let label: String
        public let zh: String?
        public let say: [TextPair]?
    }

    public let question: TextPair
    public let answers: [Answer]
    public let takeaway: TextPair?
}

public struct Passage: Codable, Hashable, Sendable {
    public struct Paragraph: Codable, Hashable, Sendable {
        public let label: String?
        public let en: String
        public let zh: String?
    }

    /// read / recite / retell
    public let practice: String?
    public let paragraphs: [Paragraph]
}

public struct Outline: Codable, Hashable, Sendable {
    public struct Item: Codable, Hashable, Sendable {
        public let title: String
        public let detail: String?
        public let zh: String?
    }

    public let ordered: Bool?
    public let items: [Item]
}

public struct Compare: Codable, Hashable, Sendable {
    public struct Row: Codable, Hashable, Sendable {
        public let label: String
        public let cells: [String]
    }

    public let columns: [String]
    public let rows: [Row]
    public let conclusion: TextPair?
}

public struct Diagram: Codable, Hashable, Sendable {
    public struct Node: Codable, Hashable, Sendable, Identifiable {
        public let id: String
        public let label: String
        public let sub: String?
    }

    public struct Edge: Codable, Hashable, Sendable {
        public let from: String
        public let to: String
        public let label: String?
    }

    public let direction: String?
    public let nodes: [Node]
    public let edges: [Edge]

    /// 把节点分层：没有入边的在第 0 层，其余的在它最深的前驱的下一层。
    /// 有环时，环上的节点按出现顺序排在后面，保证每个节点都画得出来。
    public func layers() -> [[Node]] {
        let back = backEdges()
        var depth: [String: Int] = [:]
        var incoming: [String: [String]] = [:]
        for (index, edge) in edges.enumerated() where edge.from != edge.to && !back.contains(index) {
            incoming[edge.to, default: []].append(edge.from)
        }
        var visiting: Set<String> = []
        func resolve(_ id: String) -> Int {
            if let known = depth[id] { return known }
            guard visiting.insert(id).inserted else { return 0 } // 去掉回头的线后不该再有环，保险起见
            let d = (incoming[id] ?? []).map { resolve($0) + 1 }.max() ?? 0
            visiting.remove(id)
            depth[id] = d
            return d
        }
        var out: [[Node]] = []
        for node in nodes {
            let d = resolve(node.id)
            while out.count <= d { out.append([]) }
            out[d].append(node)
        }
        return out.filter { !$0.isEmpty }
    }

    /// 「回头」的连线在 `edges` 里的下标：按节点写的顺序顺着连线往下走，指回到还没走完的节点的那些线。
    /// 画循环（比如 Agent 把工具结果交回给模型）时会有这种线。排层时不看它们，节点才能保持作者写的先后顺序。
    public func backEdges() -> Set<Int> {
        let known = Set(nodes.map(\.id))
        var outgoing: [String: [(index: Int, to: String)]] = [:]
        for (index, edge) in edges.enumerated() where edge.from != edge.to && known.contains(edge.to) {
            outgoing[edge.from, default: []].append((index, edge.to))
        }
        var state: [String: Bool] = [:] // false：正在走；true：走完了
        var back: Set<Int> = []
        func walk(_ id: String) {
            state[id] = false
            for next in outgoing[id] ?? [] {
                switch state[next.to] {
                case .some(false): back.insert(next.index)
                case .none: walk(next.to)
                case .some(true): break
                }
            }
            state[id] = true
        }
        for node in nodes where state[node.id] == nil { walk(node.id) }
        return back
    }
}

public struct CodeSample: Codable, Hashable, Sendable {
    public let lang: String?
    public let caption: String?
    public let text: String
}

public struct Fact: Codable, Hashable, Sendable {
    public let value: String
    public let label: String
    public let note: String?
}

public struct Note: Codable, Hashable, Sendable {
    /// info / tip / key / warning
    public let style: String?
    public let text: String
}

/// 一个内容块。不认识的类型落到 `.unknown`，由界面显示 `fallback`。
public struct SceneBlock: Decodable, Hashable, Sendable {
    public enum Content: Hashable, Sendable {
        case vocab([VocabItem])
        case phrases([PhraseItem])
        case dialogue(Dialogue)
        case qa(QABlock)
        case passage(Passage)
        case outline(Outline)
        case compare(Compare)
        case diagram(Diagram)
        case code(CodeSample)
        case facts([Fact])
        case note(Note)
        case checklist([TextPair])
        case unknown(type: String)
    }

    public let title: String?
    public let fallback: String?
    public let content: Content

    private enum Keys: String, CodingKey {
        case type, title, fallback, items
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        let type = try c.decode(String.self, forKey: .type)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        fallback = try c.decodeIfPresent(String.self, forKey: .fallback)
        // 认识的类型如果字段对不上（比如以后改了格式），也当成不认识的块，而不是让整个项目打不开。
        func attempt(_ make: () throws -> Content) -> Content {
            (try? make()) ?? .unknown(type: type)
        }
        switch type {
        case "vocab": content = attempt { .vocab(try c.decode([VocabItem].self, forKey: .items)) }
        case "phrases": content = attempt { .phrases(try c.decode([PhraseItem].self, forKey: .items)) }
        case "dialogue": content = attempt { .dialogue(try Dialogue(from: decoder)) }
        case "qa": content = attempt { .qa(try QABlock(from: decoder)) }
        case "passage": content = attempt { .passage(try Passage(from: decoder)) }
        case "outline": content = attempt { .outline(try Outline(from: decoder)) }
        case "compare": content = attempt { .compare(try Compare(from: decoder)) }
        case "diagram": content = attempt { .diagram(try Diagram(from: decoder)) }
        case "code": content = attempt { .code(try CodeSample(from: decoder)) }
        case "facts": content = attempt { .facts(try c.decode([Fact].self, forKey: .items)) }
        case "note": content = attempt { .note(try Note(from: decoder)) }
        case "checklist": content = attempt { .checklist(try c.decode([TextPair].self, forKey: .items)) }
        default: content = .unknown(type: type)
        }
    }
}
