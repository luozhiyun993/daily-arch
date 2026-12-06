import DailyArchKit
import SwiftUI

// 实战里的 12 种内容块。格式见 skills/daily-arch-push/references/blocks.md。

struct BlockView: View {
    let block: SceneBlock
    /// 这个块的标识，朗读高亮靠它对应。
    let id: String
    let origin: TextOrigin

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch block.content {
            case .vocab(let items): VocabBlock(title: block.title, items: items, id: id, origin: origin)
            case .phrases(let items): PhrasesBlock(title: block.title, items: items, id: id, origin: origin)
            case .dialogue(let dialogue): DialogueBlock(title: block.title, dialogue: dialogue, id: id, origin: origin)
            case .qa(let qa): QAView(title: block.title, qa: qa, id: id, origin: origin)
            case .passage(let passage): PassageBlock(title: block.title, passage: passage, id: id, origin: origin)
            case .outline(let outline): OutlineBlock(title: block.title, outline: outline, id: id, origin: origin)
            case .compare(let compare): CompareBlock(title: block.title, compare: compare, id: id, origin: origin)
            case .diagram(let diagram): DiagramBlock(title: block.title, diagram: diagram)
            case .code(let code): CodeBlock(title: block.title, code: code)
            case .facts(let facts): FactsBlock(title: block.title, facts: facts)
            case .note(let note): NoteBlock(title: block.title, note: note)
            case .checklist(let items): ChecklistBlock(title: block.title, items: items, id: id, origin: origin)
            case .unknown:
                // 新版本才有的块：有后备文字就显示后备文字，没有就说明原因。
                BlockHeader(title: block.title)
                Text(block.fallback?.isEmpty == false ? block.fallback! : "这块内容需要更新 App 才能显示。")
                    .font(.system(size: 14))
                    .lineSpacing(4)
                    .foregroundStyle(block.fallback?.isEmpty == false ? Palette.ink : Palette.secondary)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .card()
            }
        }
    }
}

/// 块的标题行，右边可以放练习开关。
private struct BlockHeader<Trailing: View>: View {
    let title: String?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        if title?.isEmpty == false || Trailing.self != EmptyView.self {
            HStack(alignment: .center, spacing: 8) {
                if let title, !title.isEmpty {
                    SourceLabel(text: title)
                }
                Spacer(minLength: 8)
                trailing
            }
        }
    }
}

extension BlockHeader where Trailing == EmptyView {
    init(title: String?) {
        self.title = title
        self.trailing = EmptyView()
    }
}

/// 练习开关：一个小药丸，打开时是实心的。
private struct PracticeToggle: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        Button(title) { isOn.toggle() }
            .buttonStyle(PillButtonStyle(primary: isOn, compact: true))
            .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// 练习时先遮住的内容。点一下显示，再点遮回去。
private struct Concealed<Content: View>: View {
    /// 外面的练习开关。关掉时内容直接显示。
    let active: Bool
    var prompt = "点一下显示"
    @ViewBuilder var content: Content
    @State private var revealed = false

    var body: some View {
        if active {
            content
                .opacity(revealed ? 1 : 0)
                .accessibilityHidden(!revealed)
                .overlay {
                    if !revealed {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Palette.bubble)
                            .overlay {
                                Text(prompt).font(.system(size: 12)).foregroundStyle(Palette.secondary)
                            }
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { revealed.toggle() }
                .onChange(of: active) { revealed = false }
                .accessibilityAction(named: revealed ? "遮住" : "显示") { revealed.toggle() }
        } else {
            content
        }
    }
}

private struct Divider1: View {
    var body: some View { Rectangle().fill(Palette.hairline).frame(height: 1) }
}

/// 中文说明：次要文字。
private func zhText(_ text: String, size: CGFloat = 13) -> some View {
    Text(text)
        .font(.system(size: size))
        .lineSpacing(3)
        .foregroundStyle(Palette.secondary)
        .fixedSize(horizontal: false, vertical: true)
}

/// 带行内标记的说明文字（中文为主，夹着英文术语）。支持加粗、行内代码和「- 」开头的列表。
private struct RichText: View {
    let text: String
    var size: CGFloat = 14

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(text.split(separator: "\n", omittingEmptySubsequences: true).enumerated()), id: \.offset) { _, raw in
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("- ") || line.hasPrefix("* ") {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•").foregroundStyle(Palette.clayText)
                        Text(Self.inline(String(line.dropFirst(2))))
                    }
                } else {
                    Text(Self.inline(line))
                }
            }
        }
        .font(.system(size: size))
        .lineSpacing(4)
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
    }

    static func inline(_ text: String) -> AttributedString {
        (try? AttributedString(
            markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )) ?? AttributedString(text)
    }
}

// MARK: - 1. 词汇

private struct VocabBlock: View {
    let title: String?
    let items: [VocabItem]
    let id: String
    let origin: TextOrigin

    @Environment(LearningModel.self) private var learning
    @State private var hideMeaning = false

    var body: some View {
        BlockHeader(title: title ?? "词汇") {
            PracticeToggle(title: "遮住释义", isOn: $hideMeaning)
        }
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                if index > 0 { Divider1() }
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(item.term).font(.mono(16, weight: .semibold))
                            if let ipa = item.ipa, !ipa.isEmpty {
                                Text(ipa.hasPrefix("/") ? ipa : "/\(ipa)/").font(.system(size: 12)).foregroundStyle(Palette.secondary)
                            }
                            if let pos = item.pos, !pos.isEmpty {
                                Text(pos).font(.system(size: 12)).italic().foregroundStyle(Palette.secondary)
                            }
                        }
                        Concealed(active: hideMeaning) {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(item.meaning).font(.system(size: 14)).fixedSize(horizontal: false, vertical: true)
                                if let collocation = item.collocation, !collocation.isEmpty {
                                    Text(collocation).font(.mono(12)).foregroundStyle(Palette.clayText)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if let en = item.example?.en, !en.isEmpty {
                            EnglishText(id: "\(id)#\(index)", source: en, zh: item.example?.zh, origin: origin, size: 13, color: Palette.secondary)
                            if let zh = item.example?.zh, !zh.isEmpty, !hideMeaning { zhText(zh, size: 12) }
                        }
                    }
                    Spacer(minLength: 4)
                    VStack(spacing: 6) {
                        SpeakButton(text: item.term, id: "\(id)#\(index)#term", label: "朗读 \(item.term)")
                        AddButton(name: item.term, saved: learning.snapshot.isSaved(.word, item.term)) {
                            await learning.add(MemoryItem(
                                type: .word, text: item.term, meaning: item.meaning, phonetic: item.ipa.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "/")) },
                                origin: .selected, sourceRef: origin.ref, sourceTitle: origin.title,
                                note: item.collocation, example: item.example?.en,
                                forms: [item.term.lowercased()], createdAt: Date()))
                        }
                    }
                }
                .padding(14)
            }
        }
        .card()
    }
}

// MARK: - 2. 句型

private struct PhrasesBlock: View {
    let title: String?
    let items: [PhraseItem]
    let id: String
    let origin: TextOrigin

    @Environment(LearningModel.self) private var learning
    @State private var hideEnglish = false

    private var hasZh: Bool { items.contains { $0.zh?.isEmpty == false } }

    var body: some View {
        BlockHeader(title: title ?? "句型") {
            if hasZh { PracticeToggle(title: "遮住英文", isOn: $hideEnglish) }
        }
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                if index > 0 { Divider1() }
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 5) {
                        if let tag = item.tag, !tag.isEmpty {
                            Text(tag)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Palette.secondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Palette.bubble, in: Capsule())
                        }
                        Concealed(active: hideEnglish && item.zh?.isEmpty == false, prompt: "先自己说一遍，再点开") {
                            EnglishText(id: "\(id)#\(index)", source: item.en, zh: item.zh, origin: origin, size: 14, interactive: !hideEnglish)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if let zh = item.zh, !zh.isEmpty { zhText(zh) }
                    }
                    Spacer(minLength: 4)
                    VStack(spacing: 6) {
                        SpeakButton(text: InlineMarkdown.plain(item.en), id: "\(id)#\(index)")
                        AddButton(name: "这一句", saved: learning.snapshot.isSaved(.sentence, InlineMarkdown.plain(item.en))) {
                            await learning.add(MemoryItem(
                                type: .sentence, text: InlineMarkdown.plain(item.en), meaning: item.zh, origin: .selected,
                                sourceRef: origin.ref, sourceTitle: origin.title, note: item.tag, createdAt: Date()))
                        }
                    }
                }
                .padding(14)
            }
        }
        .card()
    }
}

// MARK: - 3. 对话

private struct DialogueBlock: View {
    let title: String?
    let dialogue: Dialogue
    let id: String
    let origin: TextOrigin

    @Environment(Speaker.self) private var speaker
    @State private var practice = false

    var body: some View {
        let learner = dialogue.learnerRole
        let playing = speaker.batch == id
        BlockHeader(title: title ?? "对话") {
            if learner != nil { PracticeToggle(title: "遮住我的台词", isOn: $practice) }
            Button(playing ? "停止" : "播放") {
                let segments = dialogue.turns.enumerated().map { index, turn in
                    Speaker.Segment(id: "\(id)#\(index)", text: InlineMarkdown.plain(turn.en))
                }
                speaker.toggle(segments, batch: id)
            }
            .buttonStyle(PillButtonStyle(compact: true))
        }
        if let context = dialogue.context, !context.isEmpty { zhText(context) }
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(dialogue.turns.enumerated()), id: \.offset) { index, turn in
                let mine = turn.role == learner
                VStack(alignment: mine ? .trailing : .leading, spacing: 4) {
                    Text(dialogue.name(of: turn.role))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Palette.secondary)
                    VStack(alignment: .leading, spacing: 5) {
                        if mine, practice, let hint = turn.hint, !hint.isEmpty {
                            Text("提示：\(hint)").font(.system(size: 12)).foregroundStyle(Palette.clayText)
                        }
                        Concealed(active: mine && practice, prompt: "先自己说，再点开") {
                            VStack(alignment: .leading, spacing: 5) {
                                EnglishText(id: "\(id)#\(index)", source: turn.en, zh: turn.zh, origin: origin, size: 14, interactive: !(mine && practice))
                                if let zh = turn.zh, !zh.isEmpty { zhText(zh, size: 12) }
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(mine ? Palette.lavenderSoft : Palette.bubble, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .frame(maxWidth: 520, alignment: mine ? .trailing : .leading)
                }
                .padding(mine ? .leading : .trailing, 28)
                .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
            }
        }
    }
}

// MARK: - 4. 问答

private struct QAView: View {
    let title: String?
    let qa: QABlock
    let id: String
    let origin: TextOrigin

    @Environment(Speaker.self) private var speaker
    @State private var hideAnswers = false

    var body: some View {
        BlockHeader(title: title ?? "问答") {
            PracticeToggle(title: "先自己答", isOn: $hideAnswers)
        }
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .top, spacing: 8) {
                    if let en = qa.question.en, !en.isEmpty {
                        EnglishText(id: "\(id)#q", source: en, zh: qa.question.zh, origin: origin, size: 15, weight: .medium)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        SpeakButton(text: InlineMarkdown.plain(en), id: "\(id)#q", label: "朗读问题")
                    }
                }
                if let zh = qa.question.zh, !zh.isEmpty { zhText(zh) }
            }
            .padding(14)
            ForEach(Array(qa.answers.enumerated()), id: \.offset) { index, answer in
                Divider1()
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(answer.label).font(.system(size: 13, weight: .semibold))
                        Spacer(minLength: 4)
                        if let say = answer.say, !say.isEmpty {
                            let batch = "\(id)#a\(index)"
                            Button(speaker.batch == batch ? "停止" : "听一遍") {
                                let segments = say.enumerated().compactMap { i, line in
                                    line.en.map { Speaker.Segment(id: "\(batch)#\(i)", text: InlineMarkdown.plain($0)) }
                                }
                                speaker.toggle(segments, batch: batch)
                            }
                            .buttonStyle(PillButtonStyle(compact: true))
                        }
                    }
                    if let zh = answer.zh, !zh.isEmpty { zhText(zh) }
                    if let say = answer.say, !say.isEmpty {
                        Concealed(active: hideAnswers, prompt: "先用英文说一遍，再点开") {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(Array(say.enumerated()), id: \.offset) { i, line in
                                    VStack(alignment: .leading, spacing: 3) {
                                        if let en = line.en, !en.isEmpty {
                                            EnglishText(id: "\(id)#a\(index)#\(i)", source: en, zh: line.zh, origin: origin, size: 14, interactive: !hideAnswers)
                                        }
                                        if let zh = line.zh, !zh.isEmpty { zhText(zh, size: 12) }
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .padding(14)
            }
            if let takeaway = qa.takeaway, takeaway.en?.isEmpty == false || takeaway.zh?.isEmpty == false {
                Divider1()
                VStack(alignment: .leading, spacing: 4) {
                    Text("要点").font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.clayText)
                    if let en = takeaway.en, !en.isEmpty {
                        EnglishText(id: "\(id)#takeaway", source: en, zh: takeaway.zh, origin: origin, size: 14)
                    }
                    if let zh = takeaway.zh, !zh.isEmpty { zhText(zh) }
                }
                .padding(14)
            }
        }
        .card()
    }
}

// MARK: - 5. 短文

private struct PassageBlock: View {
    let title: String?
    let passage: Passage
    let id: String
    let origin: TextOrigin

    @Environment(Speaker.self) private var speaker
    @State private var practicing = false

    /// 推送方建议的练法：read 通读、recite 分段背诵、retell 只看小标题复述。
    private var mode: String { passage.practice ?? "read" }

    private var practiceTitle: String? {
        switch mode {
        case "recite": "背诵"
        case "retell": "复述"
        default: nil
        }
    }

    var body: some View {
        let playing = speaker.batch == id
        BlockHeader(title: title ?? "短文") {
            if let practiceTitle { PracticeToggle(title: practiceTitle, isOn: $practicing) }
            Button(playing ? "停止" : "朗读") {
                let segments = passage.paragraphs.enumerated().map { index, p in
                    Speaker.Segment(id: "\(id)#\(index)", text: InlineMarkdown.plain(p.en))
                }
                speaker.toggle(segments, batch: id)
            }
            .buttonStyle(PillButtonStyle(compact: true))
        }
        if practicing {
            zhText(mode == "retell" ? "只看小标题，用自己的话把每一段说出来，再点开对照。" : "每一段先背，再点开对照。")
        }
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(passage.paragraphs.enumerated()), id: \.offset) { index, paragraph in
                if index > 0 { Divider1() }
                VStack(alignment: .leading, spacing: 6) {
                    if let label = paragraph.label, !label.isEmpty {
                        Text(label).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.clayText)
                    }
                    Concealed(active: practicing) {
                        EnglishText(id: "\(id)#\(index)", source: paragraph.en, zh: paragraph.zh, origin: origin, size: 14, interactive: !practicing)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if let zh = paragraph.zh, !zh.isEmpty, !(practicing && mode == "retell") { zhText(zh) }
                }
                .padding(14)
            }
        }
        .card()
    }
}

// MARK: - 6. 提纲

private struct OutlineBlock: View {
    let title: String?
    let outline: Outline
    let id: String
    let origin: TextOrigin

    var body: some View {
        BlockHeader(title: title)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(outline.items.enumerated()), id: \.offset) { index, item in
                if index > 0 { Divider1() }
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    if outline.ordered == true {
                        Text("\(index + 1)")
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .frame(width: 22, height: 22)
                            .background(Palette.bubble, in: Circle())
                    } else {
                        Circle().fill(Palette.clay).frame(width: 6, height: 6).offset(y: -3)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        EnglishText(id: "\(id)#\(index)t", source: item.title, origin: origin, size: 14, weight: .semibold)
                        if let detail = item.detail, !detail.isEmpty {
                            EnglishText(id: "\(id)#\(index)d", source: detail, zh: item.zh, origin: origin, size: 13)
                        }
                        if let zh = item.zh, !zh.isEmpty { zhText(zh) }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .card()
    }
}

// MARK: - 7. 对比

private struct CompareBlock: View {
    let title: String?
    let compare: Compare
    let id: String
    let origin: TextOrigin

    var body: some View {
        BlockHeader(title: title ?? "对比")
        VStack(alignment: .leading, spacing: 0) {
            // 列多了手机上放不下，可以横向滑动。
            ScrollView(.horizontal, showsIndicators: false) {
                Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                    GridRow {
                        Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                        ForEach(Array(compare.columns.enumerated()), id: \.offset) { _, column in
                            Text(column)
                                .font(.mono(13, weight: .semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 10)
                                .frame(width: 148, alignment: .leading)
                        }
                    }
                    ForEach(Array(compare.rows.enumerated()), id: \.offset) { _, row in
                        Divider1().gridCellColumns(compare.columns.count + 1)
                        GridRow {
                            Text(row.label)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Palette.secondary)
                                .padding(.leading, 14)
                                .padding(.trailing, 6)
                                .padding(.vertical, 10)
                                .frame(width: 76, alignment: .leading)
                            ForEach(Array(row.cells.enumerated()), id: \.offset) { _, cell in
                                Text(RichText.inline(cell))
                                    .font(.system(size: 13))
                                    .lineSpacing(3)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 10)
                                    .frame(width: 148, alignment: .leading)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }
            if let conclusion = compare.conclusion, conclusion.en?.isEmpty == false || conclusion.zh?.isEmpty == false {
                Divider1()
                VStack(alignment: .leading, spacing: 4) {
                    Text("结论").font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.clayText)
                    if let en = conclusion.en, !en.isEmpty {
                        EnglishText(id: "\(id)#conclusion", source: en, zh: conclusion.zh, origin: origin, size: 14)
                    }
                    if let zh = conclusion.zh, !zh.isEmpty { zhText(zh) }
                }
                .padding(14)
            }
        }
        .card()
    }
}

// MARK: - 8. 图

private struct NodeFrames: PreferenceKey {
    static let defaultValue: [String: Anchor<CGRect>] = [:]
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

/// 节点按连线关系分层排开，连线画在节点之间。推送方只给节点和连线，排版在这里做。
private struct DiagramBlock: View {
    let title: String?
    let diagram: Diagram

    private var horizontal: Bool { diagram.direction == "right" }

    var body: some View {
        BlockHeader(title: title ?? "图")
        Group {
            if horizontal {
                // 横向的图节点多了放不下，可以左右滑动
                ScrollView(.horizontal, showsIndicators: false) { canvas }
            } else {
                canvas
            }
        }
        .frame(maxWidth: .infinity)
        .card()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    private var canvas: some View {
        let layers = diagram.layers()
        return Group {
            Group {
                if horizontal {
                    HStack(alignment: .center, spacing: 56) {
                        ForEach(Array(layers.enumerated()), id: \.offset) { _, layer in
                            VStack(spacing: 14) { ForEach(layer) { node($0) } }
                        }
                    }
                } else {
                    VStack(alignment: .center, spacing: 46) {
                        ForEach(Array(layers.enumerated()), id: \.offset) { _, layer in
                            HStack(alignment: .top, spacing: 10) { ForEach(layer) { node($0) } }
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(16)
            .backgroundPreferenceValue(NodeFrames.self) { anchors in
                GeometryReader { geo in
                    let frames = anchors.mapValues { geo[$0] }
                    Canvas { context, _ in
                        // 标签最后统一画，免得先画的字被后画的线或别的标签的底色盖住
                        var labels: [(text: GraphicsContext.ResolvedText, box: CGRect)] = []
                        for edge in diagram.edges {
                            guard let a = frames[edge.from], let b = frames[edge.to], edge.from != edge.to else { continue }
                            var start = Self.exit(from: a, toward: b)
                            var end = Self.exit(from: b, toward: a)
                            // 两个节点之间一来一回各有一条线时，把它们往两边错开，标签各放在自己那条线的外侧
                            let paired = diagram.edges.contains { $0.from == edge.to && $0.to == edge.from }
                            var side = CGVector.zero
                            if paired {
                                let length = max(1, hypot(end.x - start.x, end.y - start.y))
                                side = CGVector(dx: -(end.y - start.y) / length, dy: (end.x - start.x) / length)
                                start = CGPoint(x: start.x + side.dx * 9, y: start.y + side.dy * 9)
                                end = CGPoint(x: end.x + side.dx * 9, y: end.y + side.dy * 9)
                            }
                            var line = Path()
                            line.move(to: start)
                            line.addLine(to: end)
                            context.stroke(line, with: .color(Palette.secondary), style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
                            context.fill(Self.arrowHead(at: end, from: start), with: .color(Palette.secondary))
                            if let label = edge.label, !label.isEmpty {
                                let text = context.resolve(Text(label).font(.system(size: 11)).foregroundStyle(Palette.secondary))
                                let size = text.measure(in: CGSize(width: 140, height: 40))
                                // 一来一回的两条线，标签各自靠近自己的起点，上下错开
                                let along: CGFloat = paired ? 0.3 : 0.5
                                var mid = CGPoint(x: start.x + (end.x - start.x) * along, y: start.y + (end.y - start.y) * along)
                                if paired {
                                    // 标签留在两层节点之间的空隙里，不然会被节点盖住：竖排的图往左右挪，横排的往上下挪
                                    if horizontal || abs(side.dx) < 0.2 {
                                        mid.y += (side.dy < 0 ? -1 : 1) * (size.height / 2 + 6)
                                    } else {
                                        mid.x += (side.dx < 0 ? -1 : 1) * (size.width / 2 + 8)
                                    }
                                }
                                let box = CGRect(x: mid.x - size.width / 2 - 4, y: mid.y - size.height / 2 - 1, width: size.width + 8, height: size.height + 2)
                                labels.append((text, box))
                            }
                        }
                        for label in labels {
                            context.fill(Path(roundedRect: label.box, cornerRadius: 4), with: .color(Palette.card))
                        }
                        for label in labels {
                            context.draw(label.text, in: label.box.insetBy(dx: 4, dy: 1))
                        }
                    }
                }
            }
        }
    }

    private func node(_ node: Diagram.Node) -> some View {
        VStack(spacing: 2) {
            Text(node.label)
                .font(.mono(12, weight: .medium))
                .multilineTextAlignment(.center)
            if let sub = node.sub, !sub.isEmpty {
                Text(sub)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(minWidth: 64, maxWidth: 150)
        .fixedSize(horizontal: false, vertical: true)
        .background(Palette.ivory, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.hairline) }
        .anchorPreference(key: NodeFrames.self, value: .bounds) { [node.id: $0] }
    }

    /// 读屏时把图念成「A 到 B」的列表。
    private var spoken: String {
        let names = Dictionary(diagram.nodes.map { ($0.id, $0.label) }, uniquingKeysWith: { a, _ in a })
        let edges = diagram.edges.map { edge in
            "\(names[edge.from] ?? edge.from) 到 \(names[edge.to] ?? edge.to)" + (edge.label.map { "，\($0)" } ?? "")
        }
        return "\(title ?? "图")：" + (edges.isEmpty ? diagram.nodes.map(\.label).joined(separator: "、") : edges.joined(separator: "；"))
    }

    /// 从一个框的中心朝另一个框的中心走，走到自己边框上的那个点（再往外留一点空）。
    static func exit(from a: CGRect, toward b: CGRect) -> CGPoint {
        let dx = b.midX - a.midX, dy = b.midY - a.midY
        guard dx != 0 || dy != 0 else { return CGPoint(x: a.midX, y: a.midY) }
        let tx = dx == 0 ? CGFloat.infinity : (a.width / 2 + 3) / abs(dx)
        let ty = dy == 0 ? CGFloat.infinity : (a.height / 2 + 3) / abs(dy)
        let t = min(tx, ty, 0.5)
        return CGPoint(x: a.midX + dx * t, y: a.midY + dy * t)
    }

    static func arrowHead(at tip: CGPoint, from start: CGPoint) -> Path {
        let angle = atan2(tip.y - start.y, tip.x - start.x)
        let length: CGFloat = 7, spread: CGFloat = 0.45
        var path = Path()
        path.move(to: tip)
        path.addLine(to: CGPoint(x: tip.x - length * cos(angle - spread), y: tip.y - length * sin(angle - spread)))
        path.addLine(to: CGPoint(x: tip.x - length * cos(angle + spread), y: tip.y - length * sin(angle + spread)))
        path.closeSubpath()
        return path
    }
}

// MARK: - 9. 代码

private struct CodeBlock: View {
    let title: String?
    let code: CodeSample
    @State private var copied = false

    var body: some View {
        BlockHeader(title: title ?? code.lang?.uppercased()) {
            Button(copied ? "已复制" : "复制") {
                copyToPasteboard(code.text)
                copied = true
            }
            .buttonStyle(PillButtonStyle(compact: true))
        }
        ScrollView(.horizontal, showsIndicators: false) {
            Text(verbatim: code.text)
                .font(.mono(12))
                .lineSpacing(4)
                .textSelection(.enabled)
                .fixedSize()
                .padding(14)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.bubble, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        if let caption = code.caption, !caption.isEmpty { zhText(caption) }
    }
}

// MARK: - 10. 数字

private struct FactsBlock: View {
    let title: String?
    let facts: [Fact]

    var body: some View {
        BlockHeader(title: title)
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 10, alignment: .top)], alignment: .leading, spacing: 10) {
            ForEach(Array(facts.enumerated()), id: \.offset) { _, fact in
                VStack(alignment: .leading, spacing: 3) {
                    Text(fact.value).font(.serif(24)).minimumScaleFactor(0.6).lineLimit(1)
                    Text(fact.label).font(.system(size: 13, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                    if let note = fact.note, !note.isEmpty { zhText(note, size: 12) }
                }
                .padding(12)
                .frame(maxWidth: .infinity, minHeight: 84, alignment: .topLeading)
                .card()
                .accessibilityElement(children: .combine)
            }
        }
    }
}

// MARK: - 11. 说明

private struct NoteBlock: View {
    let title: String?
    let note: Note

    private var style: (label: String, symbol: String, tint: Color, background: Color) {
        switch note.style {
        case "tip": ("技巧", "lightbulb", Palette.fitText, Palette.fitBackground)
        case "key": ("重点", "star", Palette.clayText, Palette.peach)
        case "warning": ("常见错误", "exclamationmark.triangle", Palette.clayText, Palette.card)
        default: ("说明", "info.circle", Palette.secondary, Palette.bubble)
        }
    }

    var body: some View {
        let style = self.style
        VStack(alignment: .leading, spacing: 6) {
            Label(title?.isEmpty == false ? title! : style.label, systemImage: style.symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(style.tint)
            RichText(text: note.text)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(style.background, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            if note.style == "warning" {
                RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.clay)
            }
        }
    }
}

// MARK: - 12. 自查

/// 自查清单。勾选只在这次打开期间有效：它是给自己过一遍用的，不算进度。
private struct ChecklistBlock: View {
    let title: String?
    let items: [TextPair]
    let id: String
    let origin: TextOrigin
    @State private var checked: Set<Int> = []

    var body: some View {
        BlockHeader(title: title ?? "自查") {
            Text("\(checked.count) / \(items.count)")
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(Palette.secondary)
        }
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                if index > 0 { Divider1() }
                let on = checked.contains(index)
                HStack(alignment: .top, spacing: 10) {
                    Button {
                        if on { checked.remove(index) } else { checked.insert(index) }
                    } label: {
                        Image(systemName: on ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 20))
                            .foregroundStyle(on ? Palette.clay : Palette.hairline)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(on ? "已做到" : "标记为做到")
                    VStack(alignment: .leading, spacing: 3) {
                        if let en = item.en, !en.isEmpty {
                            EnglishText(id: "\(id)#\(index)", source: en, zh: item.zh, origin: origin, size: 14)
                        }
                        if let zh = item.zh, !zh.isEmpty { zhText(zh) }
                    }
                    .padding(.top, 4)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .card()
    }
}
