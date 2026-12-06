import DailyArchKit
import SwiftUI

// 可以点词的英文正文。一卒、日读、实战里所有要学的英文都用它显示：
// 点一个词出浮窗（释义、发音、加入复盘），长按选中整句，已加入的词带下划线，朗读时跟着高亮。

/// 这段文字来自哪里。加入记忆本时记下来。
struct TextOrigin: Equatable {
    var ref: String?
    var title: String?
}

/// 当前选中的词或句子。整个页面共用一个，同一时间只有一个浮窗。
@MainActor
@Observable
final class WordSelection {
    struct Target: Equatable {
        enum Kind { case word, sentence }
        var kind: Kind
        var segmentID: String
        /// 选中的范围（纯文本里的 UTF-16 偏移）。
        var range: Range<Int>
        var text: String
        /// 所在的句子。选中的就是句子时和 `text` 相同。
        var sentence: String
        /// 这段文字的中文（整段只有一句时才用得上）。
        var zh: String?
        var origin: TextOrigin
        /// 在浮窗宿主坐标系里的位置。
        var frame: CGRect
        /// 它上方到滚动区域可见范围顶端还有多少空间，用来决定浮窗放上面还是下面。
        var roomAbove: CGFloat = 0
    }

    var target: Target?

    func clear() { target = nil }
}

private struct WordAttribute: TextAttribute {
    let index: Int
}

/// 在系统排好的文字上加画：选中的底色、朗读中的底色、已加入的下划线。
private struct StudyTextRenderer: TextRenderer {
    var selected: Set<Int>
    var speaking: Set<Int>
    var saved: Set<Int>
    /// 刚加入的那个词：下划线从左到右划出来。
    var drawing: Set<Int>
    var progress: Double

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        for line in layout {
            for run in line {
                if let word = run[WordAttribute.self] {
                    let rect = run.typographicBounds.rect
                    if selected.contains(word.index) {
                        context.fill(
                            Path(roundedRect: rect.insetBy(dx: -2, dy: -1), cornerRadius: 5),
                            with: .color(Palette.bubble))
                    } else if speaking.contains(word.index) {
                        context.fill(
                            Path(roundedRect: rect.insetBy(dx: -2, dy: -1), cornerRadius: 5),
                            with: .color(Palette.peach))
                    }
                    if saved.contains(word.index) {
                        let fraction = drawing.contains(word.index) ? progress : 1
                        if fraction > 0 {
                            var underline = Path()
                            let y = rect.maxY - 1
                            underline.move(to: CGPoint(x: rect.minX, y: y))
                            underline.addLine(to: CGPoint(x: rect.minX + rect.width * fraction, y: y))
                            context.stroke(underline, with: .color(Palette.clay), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        }
                    }
                }
                context.draw(run)
            }
        }
    }
}

struct EnglishText: View {
    /// 这一段的标识：朗读高亮和选中状态靠它对应。
    let id: String
    /// 可以带行内标记（加粗、斜体、行内代码）。
    let source: String
    var sentences: [String] = []
    var zh: String?
    var origin = TextOrigin()
    var size: CGFloat = 15
    var weight: Font.Weight = .regular
    var color: Color = Palette.ink
    /// 遮住的文字不能点。
    var interactive = true

    @Environment(WordSelection.self) private var selection: WordSelection?
    @Environment(Speaker.self) private var speaker: Speaker?
    @Environment(LearningModel.self) private var learning: LearningModel?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var underline = 1.0

    private var tokens: [TextToken] { Tokenizer.tokens(source) }

    var body: some View {
        let tokens = self.tokens
        let renderer = StudyTextRenderer(
            selected: selectedTokens(tokens), speaking: speakingTokens(tokens),
            saved: savedTokens(tokens), drawing: drawingTokens(tokens), progress: underline)
        build(tokens)
            .font(.mono(size, weight: weight))
            .lineSpacing(size * 0.5)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .textRenderer(renderer)
            .overlayPreferenceValue(Text.LayoutKey.self) { layouts in
                if interactive, selection != nil, let anchored = layouts.first {
                    GeometryReader { geo in
                        let origin = geo[anchored.origin]
                        Color.clear
                            .contentShape(Rectangle())
                            .gesture(
                                LongPressGesture(minimumDuration: 0.35)
                                    .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .local))
                                    .onEnded { value in
                                        if case .second(true, let drag?) = value {
                                            pick(at: drag.startLocation, sentence: true, tokens, anchored.layout, origin, geo)
                                        }
                                    }
                                    .exclusively(before: SpatialTapGesture(coordinateSpace: .local).onEnded { value in
                                        pick(at: value.location, sentence: false, tokens, anchored.layout, origin, geo)
                                    })
                            )
                    }
                }
            }
            .onChange(of: learning?.justAdded) {
                guard !drawingTokens(tokens).isEmpty, !reduceMotion else { return }
                underline = 0
                withAnimation(.easeOut(duration: 0.55)) { underline = 1 }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(InlineMarkdown.plain(source))
    }

    private func build(_ tokens: [TextToken]) -> Text {
        var text = Text(verbatim: "")
        for (index, token) in tokens.enumerated() {
            var piece = Text(verbatim: token.text)
            if token.bold { piece = piece.fontWeight(.bold) }
            if token.italic { piece = piece.italic() }
            if token.code { piece = piece.foregroundStyle(Palette.clayText) }
            if token.isWord { piece = piece.customAttribute(WordAttribute(index: index)) }
            text = text + piece
        }
        return text
    }

    private static func form(_ token: TextToken) -> String {
        token.text.lowercased().replacingOccurrences(of: "’", with: "'")
    }

    private func savedTokens(_ tokens: [TextToken]) -> Set<Int> {
        guard let saved = learning?.snapshot.savedForms, !saved.isEmpty else { return [] }
        return Set(tokens.indices.filter { tokens[$0].isWord && saved.contains(Self.form(tokens[$0])) })
    }

    /// 刚加入的那个词在这一段里的位置（只在它被选中的这一段播放动画）。
    private func drawingTokens(_ tokens: [TextToken]) -> Set<Int> {
        guard let target = selection?.target, target.segmentID == id, target.kind == .word,
              let added = learning?.justAdded, let item = learning?.snapshot.items.first(where: { $0.key == added }),
              item.type == .word else { return [] }
        let forms = Set((item.forms ?? []) + [item.text.lowercased()])
        return Set(tokens.indices.filter { tokens[$0].isWord && forms.contains(Self.form(tokens[$0])) })
    }

    private func selectedTokens(_ tokens: [TextToken]) -> Set<Int> {
        guard let target = selection?.target, target.segmentID == id else { return [] }
        return Set(tokens.indices.filter { tokens[$0].isWord && tokens[$0].start < target.range.upperBound && tokens[$0].end > target.range.lowerBound })
    }

    private func speakingTokens(_ tokens: [TextToken]) -> Set<Int> {
        guard let speaker, speaker.currentID == id, let range = speaker.currentRange else { return [] }
        return Set(tokens.indices.filter { tokens[$0].isWord && tokens[$0].start < range.upperBound && tokens[$0].end > range.lowerBound })
    }

    /// 找出点到的词，记成当前选中的目标。点在空白处就取消选中。
    private func pick(
        at point: CGPoint, sentence wantSentence: Bool, _ tokens: [TextToken],
        _ layout: Text.Layout, _ origin: CGPoint, _ geo: GeometryProxy
    ) {
        guard let selection else { return }
        var hit: (index: Int, rect: CGRect)?
        var frames: [Int: CGRect] = [:]
        for line in layout {
            for run in line {
                guard let word = run[WordAttribute.self] else { continue }
                let rect = run.typographicBounds.rect.offsetBy(dx: origin.x, dy: origin.y)
                frames[word.index] = frames[word.index]?.union(rect) ?? rect
                // 行间的空隙也算在词上，手指不用点得那么准
                if hit == nil, rect.insetBy(dx: -1, dy: -size * 0.25).contains(point) {
                    hit = (word.index, rect)
                }
            }
        }
        guard let hit, tokens.indices.contains(hit.index) else {
            selection.clear()
            return
        }
        let token = tokens[hit.index]
        let plain = tokens.map(\.text).joined()
        let sentenceRange = Tokenizer.sentenceRange(at: token.start, in: plain, sentences: sentences)
        let sentenceText = Tokenizer.substring(plain, sentenceRange).trimmingCharacters(in: .whitespacesAndNewlines)
        let space = geo.frame(in: .named(WordPopoverHost.space)).origin
        let viewportTop = geo.frame(in: .scrollView(axis: .vertical)).origin.y
        let wholeIsOneSentence = sentenceText.count >= plain.trimmingCharacters(in: .whitespacesAndNewlines).count

        if wantSentence {
            // 句子可能跨好几行，浮窗贴着它的第一行
            let first = tokens.indices.first { tokens[$0].isWord && tokens[$0].start >= sentenceRange.lowerBound }
            let anchor = first.flatMap { frames[$0] } ?? hit.rect
            selection.target = .init(
                kind: .sentence, segmentID: id, range: sentenceRange, text: sentenceText, sentence: sentenceText,
                zh: wholeIsOneSentence ? zh : nil, origin: self.origin, frame: anchor.offsetBy(dx: space.x, dy: space.y),
                roomAbove: viewportTop + anchor.minY)
        } else {
            let next = WordSelection.Target(
                kind: .word, segmentID: id, range: token.start..<token.end, text: token.text, sentence: sentenceText,
                zh: wholeIsOneSentence ? zh : nil, origin: self.origin, frame: hit.rect.offsetBy(dx: space.x, dy: space.y),
                roomAbove: viewportTop + hit.rect.minY)
            // 再点一次同一个词是收起
            selection.target = selection.target == next ? nil : next
        }
    }
}

/// 浮窗的宿主：套在页面的滚动内容上。浮窗跟着内容一起滚动，点别处收起。
struct WordPopoverHost: ViewModifier {
    static let space = "word-popover-host"

    @State private var selection = WordSelection()
    @State private var hostSize = CGSize.zero

    func body(content: Content) -> some View {
        content
            .coordinateSpace(.named(Self.space))
            .contentShape(Rectangle())
            .onTapGesture { selection.clear() }
            .onGeometryChange(for: CGSize.self, of: { $0.size }) { hostSize = $0 }
            .overlay(alignment: .topLeading) {
                if let target = selection.target {
                    let width = min(320, max(220, hostSize.width - 16))
                    // 水平方向尽量对着词，但不出边界
                    let x = min(max(8, target.frame.midX - width / 2), max(8, hostSize.width - width - 8))
                    // 上面的可见空间够就放在词的上方，不够就放下方
                    let above = target.roomAbove > 200 && target.frame.minY > 200
                    WordPopover(target: target)
                        .frame(width: width)
                        .fixedSize(horizontal: false, vertical: true)
                        // 放上方时：套一个从宿主顶端到词顶端的框，浮窗贴着框的底边，于是正好停在词的上面
                        .frame(height: above ? max(1, target.frame.minY - 8) : nil, alignment: .bottom)
                        .offset(x: x, y: above ? 0 : target.frame.maxY + 8)
                        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: above ? .bottom : .top)))
                        .id(target.segmentID + "\(target.range.lowerBound)" + "\(target.kind)")
                        .zIndex(10)
                }
            }
            .animation(.easeOut(duration: 0.15), value: selection.target)
            // 放在最后：正文和浮窗都要拿到它
            .environment(selection)
    }
}

extension View {
    /// 让里面的 `EnglishText` 可以点词出浮窗。
    func wordPopoverHost() -> some View { modifier(WordPopoverHost()) }
}

/// 浮窗本身。单词：音标、发音、最多三行释义、加入复盘。句子：朗读、中文、加入复盘。
private struct WordPopover: View {
    let target: WordSelection.Target

    @Environment(AppModel.self) private var app
    @Environment(WordSelection.self) private var selection
    @Environment(Speaker.self) private var speaker
    @Environment(LearningModel.self) private var learning

    private enum Lookup {
        case loading
        case found(DictResult)
        case missing(String)
    }

    @State private var lookup = Lookup.loading

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch target.kind {
            case .word: word
            case .sentence: sentence
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.hairline) }
        .shadow(color: .black.opacity(0.12), radius: 14, y: 6)
        .onTapGesture {} // 点浮窗内部不收起
        .task(id: target.text) {
            guard target.kind == .word else { return }
            await load()
        }
    }

    private func load() async {
        lookup = .loading
        guard let store = app.store else { return }
        do {
            lookup = .found(try await store.lookup(target.text))
        } catch APIError.server(_, let code, _) where code == "not_found" {
            lookup = .missing("词典里没有这个词。")
        } catch APIError.signedOut {
            app.signOut(revoke: false)
        } catch {
            lookup = .missing((error as? APIError)?.message ?? error.localizedDescription)
        }
    }

    private var headword: String {
        if case .found(let result) = lookup { return result.headword }
        return target.text
    }

    @ViewBuilder
    private var word: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(headword)
                .font(.mono(17, weight: .semibold))
                .foregroundStyle(Palette.ink)
            if case .found(let result) = lookup, let phonetic = result.primary?.phonetic, !phonetic.isEmpty {
                Text("/\(phonetic)/")
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            SpeakButton(text: headword, id: "popover-word")
        }
        switch lookup {
        case .loading:
            ProgressView().controlSize(.small).frame(height: 36)
        case .missing(let message):
            Text(message)
                .font(.system(size: 13))
                .foregroundStyle(Palette.secondary)
        case .found(let result):
            if headword.lowercased() != target.text.lowercased() {
                Text("\(target.text) 的原形")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.secondary)
            }
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array((result.primary?.translation ?? []).prefix(3).enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.system(size: 14))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        HStack(spacing: 8) {
            let saved = learning.snapshot.isSaved(.word, headword)
            Button(saved ? "已加入" : "加入复盘") { Task { await addWord() } }
                .buttonStyle(PillButtonStyle(primary: !saved, compact: true))
                .disabled(saved || isLoading)
            Button("整句") {
                var next = target
                next.kind = .sentence
                next.text = target.sentence
                selection.target = next
            }
            .buttonStyle(PillButtonStyle(compact: true))
        }
        .padding(.top, 2)
    }

    private var isLoading: Bool {
        if case .loading = lookup { return true }
        return false
    }

    private func addWord() async {
        var item = MemoryItem(
            type: .word, text: headword, context: target.sentence, origin: .selected,
            sourceRef: target.origin.ref, sourceTitle: target.origin.title, createdAt: Date())
        if case .found(let result) = lookup {
            item.meaning = result.primary?.translation.prefix(3).joined(separator: "\n")
            item.phonetic = result.primary?.phonetic
            item.forms = result.surfaceForms
        } else {
            item.forms = [target.text.lowercased()]
        }
        await learning.add(item)
    }

    @ViewBuilder
    private var sentence: some View {
        HStack(alignment: .top, spacing: 8) {
            Text(target.sentence)
                .font(.mono(13))
                .foregroundStyle(Palette.ink)
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            SpeakButton(text: target.sentence, id: "popover-sentence")
        }
        if let zh = target.zh, !zh.isEmpty {
            Text(zh)
                .font(.system(size: 13))
                .foregroundStyle(Palette.secondary)
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)
        }
        HStack(spacing: 8) {
            let saved = learning.snapshot.isSaved(.sentence, target.sentence)
            Button(saved ? "已加入" : "加入复盘") {
                Task {
                    await learning.add(MemoryItem(
                        type: .sentence, text: target.sentence, meaning: target.zh, origin: .selected,
                        sourceRef: target.origin.ref, sourceTitle: target.origin.title, createdAt: Date()))
                }
            }
            .buttonStyle(PillButtonStyle(primary: !saved, compact: true))
            .disabled(saved)
            Button("复制") { copyToPasteboard(target.sentence) }
                .buttonStyle(PillButtonStyle(compact: true))
        }
        .padding(.top, 2)
    }
}

/// 朗读按钮：一个小喇叭。正在读自己这一段时变成停止。
struct SpeakButton: View {
    let text: String
    let id: String
    var label = "朗读"

    @Environment(Speaker.self) private var speaker

    var body: some View {
        let active = speaker.batch == id
        Button {
            if active { speaker.stop() } else { speaker.speak(text, id: id) }
        } label: {
            Image(systemName: active ? "stop.fill" : "speaker.wave.2")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Palette.ink)
                .frame(width: 30, height: 30)
                .background(Palette.bubble, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(active ? "停止朗读" : label)
    }
}
