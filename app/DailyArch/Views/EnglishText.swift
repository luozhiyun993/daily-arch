import DailyArchKit
import SwiftUI

// 可以点词的英文正文。一卒、日读、实战里所有要学的英文都用它显示：
// 点一个词出浮窗（释义、发音、加入复盘），长按选中整句，按住再拖（Mac 上直接拖）选一段短语，
// 已加入的词带下划线，朗读时跟着高亮。选中的内容可以向 AI 提问，问答排在这一段的下面。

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
        enum Kind { case word, sentence, phrase }
        var kind: Kind
        var segmentID: String
        /// 选中的范围（纯文本里的 UTF-16 偏移）。
        var range: Range<Int>
        var text: String
        /// 所在的句子。选中的就是句子时和 `text` 相同。
        var sentence: String
        /// 所在句子的范围。
        var sentenceRange: Range<Int>
        /// 所在的整段纯文本。提问时作为上下文。
        var paragraph: String
        /// 这段文字的中文（整段只有一句时才用得上）。
        var zh: String?
        var origin: TextOrigin
        /// 能不能就它提问。提问卡片里的文字不能：要问就在那一串里接着问。
        var canAsk = true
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

/// 在系统排好的文字上加画：选中的底色、朗读中的底色、提问过的底色、已加入的下划线。
private struct StudyTextRenderer: TextRenderer {
    var selected: Set<Int>
    var speaking: Set<Int>
    /// 提问过（或正要提问）的词。
    var asked: Set<Int>
    var saved: Set<Int>
    /// 刚加入的那个词：下划线从左到右划出来。
    var drawing: Set<Int>
    var progress: Double

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    private enum Tint: Equatable {
        case selected, speaking, asked

        var color: Color {
            switch self {
            case .selected: Palette.bubble
            case .speaking: Palette.peach
            case .asked: Palette.lavenderSoft
            }
        }
    }

    private func tint(_ index: Int) -> Tint? {
        if selected.contains(index) { return .selected }
        if speaking.contains(index) { return .speaking }
        if asked.contains(index) { return .asked }
        return nil
    }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        for line in layout {
            // 先画底色。同一行里挨着的同色的词连成一条，中间的空格和标点也盖住。
            var band: (tint: Tint, rect: CGRect, last: Int)?
            func flush() {
                if let band {
                    context.fill(
                        Path(roundedRect: band.rect.insetBy(dx: -2, dy: -1), cornerRadius: 5),
                        with: .color(band.tint.color))
                }
                band = nil
            }
            for run in line {
                guard let word = run[WordAttribute.self] else { continue }
                let rect = run.typographicBounds.rect
                guard let tint = tint(word.index) else {
                    flush()
                    continue
                }
                if let current = band, current.tint == tint, word.index - current.last <= 2 {
                    band = (tint, current.rect.union(rect), word.index)
                } else {
                    flush()
                    band = (tint, rect, word.index)
                }
            }
            flush()

            for run in line {
                if let word = run[WordAttribute.self], saved.contains(word.index) {
                    let rect = run.typographicBounds.rect
                    let fraction = drawing.contains(word.index) ? progress : 1
                    if fraction > 0 {
                        var underline = Path()
                        let y = rect.maxY - 1
                        underline.move(to: CGPoint(x: rect.minX, y: y))
                        underline.addLine(to: CGPoint(x: rect.minX + rect.width * fraction, y: y))
                        context.stroke(underline, with: .color(Palette.clay), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    }
                }
                context.draw(run)
            }
        }
    }
}

struct EnglishText: View {
    /// 这一段的标识：朗读高亮、选中状态和提问都靠它对应。
    let id: String
    /// 可以带行内标记（加粗、斜体、行内代码）。
    let source: String
    var sentences: [String] = []
    var zh: String?
    var origin = TextOrigin()
    var size: CGFloat = 15
    var weight: Font.Weight = .regular
    var color: Color = Palette.ink
    /// 英文学习内容用等宽字体。提问卡片里夹着中文的说明用系统字体。
    var mono = true
    /// 行距。不给就跟着字号走。
    var lineSpacing: CGFloat?
    /// 遮住的文字不能点。
    var interactive = true
    /// 行内标记（加粗、斜体、行内代码）要不要解析。用户自己打的字不解析。
    var markup = true
    /// 提问卡片里的文字（问和答）：没有分好的句子，长按时自己估一句；下面不再挂提问，浮窗里也没有「提问」。
    var aside = false

    @Environment(WordSelection.self) private var selection: WordSelection?
    @Environment(Speaker.self) private var speaker: Speaker?
    @Environment(LearningModel.self) private var learning: LearningModel?
    @Environment(AskModel.self) private var asks: AskModel?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var underline = 1.0
    /// 正在拖选的范围，用来实时高亮。手一松就清掉。
    @State private var dragging: Range<Int>?
    @State private var track = DragTrack()

    private var tokens: [TextToken] { Tokenizer.tokens(source, markup: markup) }

    var body: some View {
        let tokens = self.tokens
        let plain = tokens.map(\.text).joined()
        // 遮住练习的时候不显示提问，免得把答案露出来
        let threads = interactive && !aside ? (learning?.snapshot.asks[id] ?? []) : []
        let draft = interactive && !aside && asks?.draft?.segment == id ? asks?.draft : nil
        let renderer = StudyTextRenderer(
            selected: selectedTokens(tokens), speaking: speakingTokens(tokens),
            asked: askedTokens(tokens, plain, threads, draft),
            saved: savedTokens(tokens), drawing: drawingTokens(tokens), progress: underline)
        VStack(alignment: .leading, spacing: 8) {
            build(tokens)
                .font(mono ? .mono(size, weight: weight) : .system(size: size, weight: weight))
                .lineSpacing(lineSpacing ?? size * 0.5)
                .foregroundStyle(color)
                .fixedSize(horizontal: false, vertical: true)
                .textRenderer(renderer)
                .overlayPreferenceValue(Text.LayoutKey.self) { layouts in
                    if interactive, selection != nil, let anchored = layouts.first {
                        GeometryReader { geo in
                            touchLayer(Touch(tokens: tokens, plain: plain, layout: anchored.layout, origin: geo[anchored.origin], geo: geo))
                        }
                    }
                }
                .onChange(of: learning?.justAdded) {
                    guard !drawingTokens(tokens).isEmpty, !reduceMotion else { return }
                    underline = 0
                    withAnimation(.easeOut(duration: 0.55)) { underline = 1 }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(plain)
            if !threads.isEmpty || draft != nil {
                AskStack(threads: threads, draft: draft)
            }
        }
        // 提问卡片收起、删掉、重新回答时，里面的文字没了，指着它的浮窗跟着收起
        .onDisappear {
            if aside, selection?.target?.segmentID == id { selection?.clear() }
        }
    }

    /// 一次触摸要用到的东西：排好的文字和它在这个视图里的位置。
    private struct Touch {
        let tokens: [TextToken]
        let plain: String
        let layout: Text.Layout
        let origin: CGPoint
        let geo: GeometryProxy
    }

    /// 一次拖动的进展。放在引用类型里，改它不会让界面重画。
    private final class DragTrack {
        var start: CGPoint?
        /// 已经算作「在选一段」了。
        var armed = false
        /// 上一次拖选出结果的时间。紧跟着的那一下点击不算数。
        var committedAt = Date.distantPast
    }

    /// 盖在文字上接手势的一层：点一下选词，长按选整句，按住之后拖动（Mac 上直接拖）选一段。
    ///
    /// 两个平台的写法不一样，改之前先看清楚这两条：
    /// - 「拖动中」的回调不能加在「长按接拖动」这个组合手势上（onChanged、updating 都不行）：加了之后点击就不再触发。
    ///   可以加在组合里面的那个拖动手势上，它在长按成立之后才开始。
    /// - iPhone 上不能再并排放一个最小距离为 0 的拖动手势：手指落在文字上的滑动会被它截走，页面滚不动。
    @ViewBuilder
    private func touchLayer(_ touch: Touch) -> some View {
        let tap = SpatialTapGesture(coordinateSpace: .local).onEnded { value in
            if dragging != nil { dragging = nil }
            guard Date().timeIntervalSince(track.committedAt) > 0.3 else { return }
            pick(at: value.location, sentence: false, touch)
        }
        #if os(macOS)
        let press = LongPressGesture(minimumDuration: 0.35)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .local))
            .onEnded { value in
                guard case .second(true, let drag?) = value else { return }
                // 鼠标挪开了就是在拖选，由下面的 sweep 处理；原地松手才是选整句
                if dragRange(from: drag.startLocation, to: drag.location, touch) == nil {
                    pick(at: drag.startLocation, sentence: true, touch)
                }
            }
        // 鼠标可以直接拖着选，不用先按住（Mac 上拖动不会滚动页面）
        let sweep = DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { drag in
                if track.start != drag.startLocation {
                    track.start = drag.startLocation
                    track.armed = false
                }
                if !track.armed {
                    track.armed = hypot(drag.translation.width, drag.translation.height) > 6
                }
                guard track.armed else { return }
                let range = dragRange(from: drag.startLocation, to: drag.location, touch)
                if range != dragging { dragging = range }
            }
            .onEnded { drag in
                let armed = track.armed
                track.start = nil
                track.armed = false
                dragging = nil
                if armed, let range = dragRange(from: drag.startLocation, to: drag.location, touch) {
                    track.committedAt = Date()
                    pick(range: range, touch)
                }
            }
        Color.clear
            .contentShape(Rectangle())
            .gesture(press.exclusively(before: tap))
            .simultaneousGesture(sweep)
        #else
        // 按住 0.35 秒之后的拖动：边拖边显示选到了哪里
        let hold = DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { drag in
                let range = dragRange(from: drag.startLocation, to: drag.location, touch)
                if range != dragging { dragging = range }
            }
        let press = LongPressGesture(minimumDuration: 0.35)
            .sequenced(before: hold)
            .onEnded { value in
                dragging = nil
                guard case .second(true, let drag?) = value else { return }
                if let range = dragRange(from: drag.startLocation, to: drag.location, touch) {
                    track.committedAt = Date()
                    pick(range: range, touch)
                } else {
                    // 原地松手是选整句
                    pick(at: drag.startLocation, sentence: true, touch)
                }
            }
        Color.clear
            .contentShape(Rectangle())
            .gesture(press.exclusively(before: tap))
        #endif
    }

    private func build(_ tokens: [TextToken]) -> Text {
        var text = Text(verbatim: "")
        for (index, token) in tokens.enumerated() {
            var piece = Text(verbatim: token.text)
            if token.bold { piece = piece.fontWeight(.bold) }
            if token.italic { piece = piece.italic() }
            if token.code {
                piece = piece.foregroundStyle(Palette.clayText)
                if !mono { piece = piece.font(.mono(size - 1, weight: weight)) }
            }
            if token.isWord { piece = piece.customAttribute(WordAttribute(index: index)) }
            text = text + piece
        }
        return text
    }

    private static func form(_ token: TextToken) -> String {
        token.text.lowercased().replacingOccurrences(of: "’", with: "'")
    }

    private static func words(_ tokens: [TextToken], in range: Range<Int>) -> Set<Int> {
        Set(tokens.indices.filter { tokens[$0].isWord && tokens[$0].start < range.upperBound && tokens[$0].end > range.lowerBound })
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
        if let dragging { return Self.words(tokens, in: dragging) }
        guard let target = selection?.target, target.segmentID == id else { return [] }
        return Self.words(tokens, in: target.range)
    }

    private func speakingTokens(_ tokens: [TextToken]) -> Set<Int> {
        guard let range = speaker?.spokenRange(in: id) else { return [] }
        return Self.words(tokens, in: range)
    }

    /// 提问过的文字，加上正要提问的那一段。
    private func askedTokens(_ tokens: [TextToken], _ plain: String, _ threads: [AskThread], _ draft: AskModel.Draft?) -> Set<Int> {
        var out: Set<Int> = []
        for thread in threads {
            if let range = thread.range(in: plain) { out.formUnion(Self.words(tokens, in: range)) }
        }
        if let draft { out.formUnion(Self.words(tokens, in: draft.range)) }
        return out
    }

    /// 每个词在这个视图里的位置。一个词折成两行时是两块。
    private func wordRects(_ touch: Touch) -> [(index: Int, rect: CGRect)] {
        var out: [(Int, CGRect)] = []
        for line in touch.layout {
            for run in line {
                guard let word = run[WordAttribute.self] else { continue }
                out.append((word.index, run.typographicBounds.rect.offsetBy(dx: touch.origin.x, dy: touch.origin.y)))
            }
        }
        return out
    }

    /// 离这个点最近的词。先比行（竖直方向的距离算得重），再比左右。
    private func nearestWord(to point: CGPoint, _ rects: [(index: Int, rect: CGRect)]) -> Int? {
        func distance(_ rect: CGRect) -> CGFloat {
            let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
            let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
            return dx + dy * 8
        }
        return rects.min { distance($0.rect) < distance($1.rect) }?.index
    }

    /// 从按下的地方拖到现在的地方，盖住了哪一段。手还没怎么动、或者只盖住一个词的一部分时返回 nil。
    private func dragRange(from start: CGPoint, to end: CGPoint, _ touch: Touch) -> Range<Int>? {
        guard hypot(end.x - start.x, end.y - start.y) > 8 else { return nil }
        let rects = wordRects(touch)
        guard let a = nearestWord(to: start, rects), let b = nearestWord(to: end, rects) else { return nil }
        let first = touch.tokens[min(a, b)], last = touch.tokens[max(a, b)]
        return first.start..<last.end
    }

    private func sentence(at offset: Int, _ touch: Touch) -> (range: Range<Int>, text: String) {
        let range = aside
            ? Tokenizer.looseSentenceRange(at: offset, in: touch.plain)
            : Tokenizer.sentenceRange(at: offset, in: touch.plain, sentences: sentences)
        return (range, Tokenizer.substring(touch.plain, range).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// 选中的内容所在的那一段。提问卡片里用户写的话可能有好几段，只取选中的那一段，不把整条都当上下文。
    private func paragraph(around range: Range<Int>, _ touch: Touch) -> String {
        guard aside else { return touch.plain }
        let ns = touch.plain as NSString
        let location = max(0, min(range.lowerBound, ns.length))
        let length = max(0, min(range.upperBound, ns.length) - location)
        return ns.substring(with: ns.lineRange(for: NSRange(location: location, length: length)))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 把选中的范围记成当前的目标。`anchor` 是选中的文字占的那一块，浮窗贴着它。
    private func select(
        _ kind: WordSelection.Target.Kind, range: Range<Int>, text: String,
        sentence: (range: Range<Int>, text: String), anchor: CGRect, _ touch: Touch
    ) -> WordSelection.Target {
        let space = touch.geo.frame(in: .named(WordPopoverHost.space)).origin
        let viewportTop = touch.geo.frame(in: .scrollView(axis: .vertical)).origin.y
        let wholeIsOneSentence = sentence.text.count >= touch.plain.trimmingCharacters(in: .whitespacesAndNewlines).count
        return .init(
            kind: kind, segmentID: id, range: range, text: text, sentence: sentence.text,
            sentenceRange: sentence.range, paragraph: paragraph(around: range, touch),
            zh: wholeIsOneSentence && kind != .phrase ? zh : nil, origin: origin, canAsk: !aside,
            frame: anchor.offsetBy(dx: space.x, dy: space.y), roomAbove: viewportTop + anchor.minY)
    }

    /// 一组词合起来占的那一块。选中的内容可能跨好几行：浮窗放在这一块的上面或下面，不盖住选中的文字。
    private func bounds(of words: Set<Int>, _ rects: [(index: Int, rect: CGRect)]) -> CGRect? {
        rects.filter { words.contains($0.index) }.map(\.rect).reduce(nil) { $0?.union($1) ?? $1 }
    }

    /// 拖选结束：盖住一个词就当作点了这个词，盖住好几个就是一段短语。
    private func pick(range: Range<Int>, _ touch: Touch) {
        guard let selection else { return }
        let rects = wordRects(touch)
        let covered = Self.words(touch.tokens, in: range).sorted()
        guard let first = covered.first, let anchor = bounds(of: Set(covered), rects) else { return }
        let context = sentence(at: touch.tokens[first].start, touch)
        if covered.count == 1 {
            let token = touch.tokens[first]
            selection.target = select(.word, range: token.start..<token.end, text: token.text, sentence: context, anchor: anchor, touch)
            return
        }
        let text = Tokenizer.substring(touch.plain, range)
        // 正好是一整句的话就按句子算，可以带上中文
        if text == context.text {
            selection.target = select(.sentence, range: context.range, text: text, sentence: context, anchor: anchor, touch)
        } else {
            selection.target = select(.phrase, range: range, text: text, sentence: context, anchor: anchor, touch)
        }
    }

    /// 找出点到的词，记成当前选中的目标。点在空白处就取消选中。
    private func pick(at point: CGPoint, sentence wantSentence: Bool, _ touch: Touch) {
        guard let selection else { return }
        let rects = wordRects(touch)
        // 行间的空隙也算在词上，手指不用点得那么准
        guard let hit = rects.first(where: { $0.rect.insetBy(dx: -1, dy: -size * 0.25).contains(point) }),
              touch.tokens.indices.contains(hit.index) else {
            selection.clear()
            return
        }
        let token = touch.tokens[hit.index]
        let context = sentence(at: token.start, touch)
        if wantSentence {
            let anchor = bounds(of: Self.words(touch.tokens, in: context.range), rects) ?? hit.rect
            selection.target = select(.sentence, range: context.range, text: context.text, sentence: context, anchor: anchor, touch)
        } else {
            let next = select(.word, range: token.start..<token.end, text: token.text, sentence: context, anchor: hit.rect, touch)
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

/// 浮窗本身。单词：音标、发音、最多三行释义、加入复盘。句子和短语：朗读、中文、加入复盘。都可以提问。
private struct WordPopover: View {
    let target: WordSelection.Target

    @Environment(AppModel.self) private var app
    @Environment(WordSelection.self) private var selection
    @Environment(Speaker.self) private var speaker
    @Environment(LearningModel.self) private var learning
    @Environment(AskModel.self) private var asks: AskModel?

    private enum Lookup {
        case loading
        case found(DictResult)
        case missing(String)
    }

    @State private var lookup = Lookup.loading

    /// 句子和短语的中文：内容里带着就用带着的，没有就问 AI 要。
    private enum Translation: Equatable {
        case none
        case loading
        case done(String)
        case failed(String)
        /// 翻译是付费账户的功能
        case locked
    }

    @State private var translation = Translation.none

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch target.kind {
            case .word: word
            case .sentence, .phrase: sentence
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.hairline) }
        .shadow(color: .black.opacity(0.12), radius: 14, y: 6)
        .onTapGesture {} // 点浮窗内部不收起
        .task(id: target.text) {
            if target.kind == .word { await load() } else { await translate() }
        }
    }

    /// 选中的是短语时，把它所在的句子一起给 AI，译文才贴合上下文；选中的是整句时给整段。
    private var translationContext: String? {
        let around = target.kind == .phrase ? target.sentence : target.paragraph
        return around == target.text ? nil : around
    }

    private func translate() async {
        if let zh = target.zh, !zh.isEmpty { return }
        guard let translator = app.translator else { return }
        if let known = translator.cached(target.text, context: translationContext) {
            translation = .done(known)
            return
        }
        translation = .loading
        do {
            translation = .done(try await translator.translate(
                target.text, context: translationContext, title: target.origin.title))
        } catch Translator.Failure.message(let message) {
            translation = .failed(message)
        } catch Translator.Failure.locked {
            translation = .locked
        } catch {
            // 这台服务器没有翻译，或者浮窗已经收起：不显示任何东西
            translation = .none
        }
    }

    /// 浮窗里显示的中文，也是加入复盘时记下的释义。
    private var chinese: String? {
        if let zh = target.zh, !zh.isEmpty { return zh }
        if case .done(let zh) = translation { return zh }
        return nil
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
                next.range = target.sentenceRange
                selection.target = next
            }
            .buttonStyle(PillButtonStyle(compact: true))
            askButton
        }
        .padding(.top, 2)
    }

    /// 就选中的这段文字向 AI 提问：浮窗收起，提问卡片出现在这一段的下面。
    @ViewBuilder
    private var askButton: some View {
        if let asks, target.canAsk, let ref = target.origin.ref {
            Button("提问") {
                asks.begin(.init(
                    ref: ref, title: target.origin.title, segment: target.segmentID, range: target.range,
                    quote: target.text, context: target.paragraph))
                selection.clear()
            }
            .buttonStyle(PillButtonStyle(compact: true))
        }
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
            Text(target.text)
                .font(.mono(13))
                .foregroundStyle(Palette.ink)
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            SpeakButton(text: target.text, id: "popover-sentence")
        }
        if let zh = chinese {
            Text(zh)
                .font(.system(size: 13))
                .foregroundStyle(Palette.secondary)
                .lineLimit(6)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .accessibilityIdentifier("popover-translation")
        } else if translation == .loading {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("翻译中…")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.secondary)
            }
            .frame(height: 18)
        } else if case .failed(let message) = translation {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.clayText)
                    .fixedSize(horizontal: false, vertical: true)
                Button("重试") { Task { await translate() } }
                    .font(.system(size: 12, weight: .semibold))
                    .buttonStyle(.plain)
                    .foregroundStyle(Palette.ink)
            }
        } else if translation == .locked {
            Text("翻译是付费账户的功能")
                .font(.system(size: 12))
                .foregroundStyle(Palette.secondary)
                .accessibilityIdentifier("popover-translation-locked")
        }
        HStack(spacing: 8) {
            let saved = learning.snapshot.isSaved(.sentence, target.text)
            Button(saved ? "已加入" : "加入复盘") {
                Task {
                    // 短语没有现成的中文，记下它所在的句子
                    await learning.add(MemoryItem(
                        type: .sentence, text: target.text, meaning: chinese,
                        context: target.kind == .phrase ? target.sentence : nil, origin: .selected,
                        sourceRef: target.origin.ref, sourceTitle: target.origin.title, createdAt: Date()))
                }
            }
            .buttonStyle(PillButtonStyle(primary: !saved, compact: true))
            .disabled(saved)
            Button("复制") { copyToPasteboard(target.text) }
                .buttonStyle(PillButtonStyle(compact: true))
            askButton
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
