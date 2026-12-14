import DailyArchKit
import SwiftUI

@MainActor
@Observable
final class ReaderModel {
    private let store: ContentStore
    private let id: String
    private let onSignedOut: () -> Void

    private(set) var article: Article?
    private(set) var errorMessage: String?

    init(store: ContentStore, id: String, onSignedOut: @escaping () -> Void) {
        self.store = store
        self.id = id
        self.onSignedOut = onSignedOut
    }

    func load() async {
        if article == nil {
            article = await store.cachedArticle(id: id)
        }
        do {
            article = try await store.fetchArticle(id: id)
            errorMessage = nil
        } catch APIError.signedOut {
            onSignedOut()
        } catch {
            errorMessage = (error as? APIError)?.message ?? error.localizedDescription
        }
    }
}

/// 阅读页：英文正文用等宽字体，按服务端分好的块显示。点词出浮窗，底部是朗读和「读完了」。
struct ReaderView: View {
    let summary: ArticleSummary
    @State private var model: ReaderModel

    @AppStorage("userLevel") private var userLevelRaw = CEFR.b1.rawValue
    @AppStorage("readerFontSize") private var fontSize = 15.0
    @State private var showZh = false
    @Environment(Speaker.self) private var speaker
    @Environment(LearningModel.self) private var learning
    @Environment(AskModel.self) private var asks: AskModel?

    init(summary: ArticleSummary, store: ContentStore, onSignedOut: @escaping () -> Void) {
        self.summary = summary
        _model = State(initialValue: ReaderModel(store: store, id: summary.id, onSignedOut: onSignedOut))
    }

    private var userLevel: CEFR { CEFR(rawValue: userLevelRaw) ?? .b1 }
    private var ref: String { "article:\(summary.id)" }
    private var origin: TextOrigin { TextOrigin(ref: ref, title: summary.title) }

    private func segmentID(_ index: Int) -> String { "\(summary.id)#\(index)" }

    var body: some View {
        ScrollViewReader { proxy in
            page
                // 跳到别的句子之后，把正在读的那一段滚到眼前。平时不跟着滚：用户可能正停在别处看
                .onChange(of: speaker.jumps) {
                    guard speaker.batch == ref, let id = speaker.currentID else { return }
                    withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(id, anchor: .center) }
                }
        }
        #if os(macOS)
        .background {
            SpeechKeys(active: { speaker.isReading(ref) }) { key in
                switch key {
                case .back: speaker.skipBack()
                case .forward: speaker.skipForward()
                case .pause: speaker.togglePause()
                }
            }
        }
        #endif
    }

    private var page: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                heading
                if let article = model.article {
                    body(of: article)
                } else if let message = model.errorMessage {
                    StateMessage(title: "没能打开这篇文章", detail: message, actionTitle: "再试一次") {
                        Task { await model.load() }
                    }
                } else {
                    HStack { Spacer(); ProgressView(); Spacer() }.padding(.top, 40)
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 16)
            .padding(.bottom, 40)
            .frame(maxWidth: 680, alignment: .leading)
            .wordPopoverHost()
            .frame(maxWidth: .infinity)
        }
        .background(Palette.card)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            // 在提问的输入框里打字时收起：不然它会顶在键盘上面，把输入框挡住
            if let article = model.article, !hidesBottomBar { bottomBar(article) }
        }
        .task { await model.load() }
        // 文章的朗读是打开了才合成的（一篇要占十几 MB，不替用户把没打开的也合成了）。
        // 按文字认：先显示本机存的、再换成服务端最新的，两份文字不一样时要按新的来
        .task(id: model.article.map(Speaker.texts)) {
            if let article = model.article { speaker.open(Speaker.texts(of: article), name: ref) }
        }
        .onDisappear {
            speaker.stop(batch: ref)
            speaker.close(name: ref)
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if summary.hasZh {
                    Button(showZh ? "隐藏译文" : "显示译文") { showZh.toggle() }
                }
                Menu {
                    Picker("字号", selection: $fontSize) {
                        Text("小").tag(14.0)
                        Text("中").tag(15.0)
                        Text("大").tag(17.0)
                        Text("特大").tag(19.0)
                    }
                    .pickerStyle(.inline)
                } label: {
                    Text("Aa").fontWeight(.semibold)
                }
                .accessibilityLabel("字号")
            }
        }
        .addToNotebookToolbar(source: origin)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Palette.card, for: .navigationBar)
        #endif
    }

    private var hidesBottomBar: Bool {
        #if os(iOS)
        asks?.typing ?? false
        #else
        false
        #endif
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(Category.displayName(summary.category))
                if let level = summary.level {
                    LevelTag(level: level, fits: CEFR(rawValue: level)?.fits(userLevel: userLevel) ?? false)
                }
                if summary.mine { Text("我的 Agent") }
            }
            .font(.system(size: 12))
            .foregroundStyle(Palette.secondary)

            Text(summary.title ?? "")
                .font(.serif(30))
                .foregroundStyle(Palette.ink)
                .fixedSize(horizontal: false, vertical: true)

            Text("约 \(summary.minutes) 分钟 · \(summary.wordCount) 词")
                .font(.system(size: 12))
                .foregroundStyle(Palette.secondary)
        }
    }

    @ViewBuilder
    private func body(of article: Article) -> some View {
        let blocks = article.blocks ?? []
        let aligned = article.zhAligned ?? false
        ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
            VStack(alignment: .leading, spacing: 6) {
                blockView(block, index: index, number: Self.orderedNumber(blocks, at: index))
                if showZh, aligned, let zh = block.zh, !zh.isEmpty {
                    Text(zh)
                        .font(.system(size: 13))
                        .lineSpacing(4)
                        .foregroundStyle(Palette.secondary)
                        .padding(.leading, block.kind == .listItem ? 22 : 0)
                }
            }
            .id(segmentID(index))
        }
        // 译文段数和正文对不上时，没法逐段显示，整体放在正文后面。
        if showZh, !aligned, let zh = article.zh, !zh.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                SourceLabel(text: "译文", color: Palette.lavender)
                Text(zh)
                    .font(.system(size: 14))
                    .lineSpacing(5)
                    .foregroundStyle(Palette.secondary)
                    .textSelection(.enabled)
            }
            .padding(.top, 8)
        }
        if let glossary = article.glossary, !glossary.isEmpty {
            GlossaryCard(items: glossary, origin: origin)
                .padding(.top, 8)
        }
        if let source = article.source, let name = source.name, !name.isEmpty {
            Text("来源：\(name)")
                .font(.system(size: 12))
                .foregroundStyle(Palette.secondary)
        }
    }

    @ViewBuilder
    private func blockView(_ block: Block, index: Int, number: Int?) -> some View {
        switch block.kind {
        case .heading:
            Text(InlineMarkdown.plain(block.text))
                .font(.serif((block.level ?? 2) <= 2 ? 22 : 18))
                .foregroundStyle(Palette.ink)
                .padding(.top, 6)
        case .listItem:
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(number.map { "\($0)." } ?? "•")
                    .font(.mono(fontSize))
                    .foregroundStyle(Palette.clayText)
                    .frame(minWidth: 14, alignment: .leading)
                english(block, index)
            }
        case .paragraph:
            english(block, index)
        }
    }

    private func english(_ block: Block, _ index: Int) -> some View {
        EnglishText(
            id: segmentID(index), source: block.text, sentences: block.sentences, zh: block.zh,
            origin: origin, size: fontSize)
    }

    /// 底部：朗读全文，和「读完了」。朗读的时候上面多一行进度。
    private func bottomBar(_ article: Article) -> some View {
        // 暂停着去读一个词、一句话的时候，这一篇还在（只是被压着），进度那一行不能收起
        let speaking = speaker.isReading(ref)
        let read = learning.snapshot.done.contains(ref)
        return VStack(spacing: 6) {
            if speaking {
                SpeechTransport(batch: ref)
            } else if let preparation = speaker.preparation, preparation.name == ref {
                SpeechPreparation(state: preparation)
            }
            HStack(spacing: 10) {
                if speaking {
                    FaceView(size: 30, mood: speaker.isPaused(ref) ? .idle : .talking)
                        .frame(width: 30, height: 30)
                }
                Button(speaking ? "停止朗读" : "朗读全文") {
                    let segments = Speaker.texts(of: article).enumerated().map { index, text in
                        Speaker.Segment(id: segmentID(index), text: text)
                    }
                    speaker.toggle(segments, batch: ref, pausable: true)
                }
                .buttonStyle(PillButtonStyle())
                Spacer()
                Button {
                    Task {
                        await learning.setDone(ref, !read)
                        if !read { await learning.record(.article, ref: ref, title: summary.title) }
                    }
                } label: {
                    Label(read ? "已读完" : "读完了", systemImage: read ? "checkmark.circle.fill" : "checkmark")
                }
                .buttonStyle(PillButtonStyle(primary: !read))
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
        .background(Palette.card)
        .overlay(alignment: .top) { Rectangle().fill(Palette.hairline).frame(height: 1) }
    }

    /// 有序列表项的序号：从它所在的那一串连续的有序项开头数起。
    static func orderedNumber(_ blocks: [Block], at index: Int) -> Int? {
        guard blocks[index].kind == .listItem, blocks[index].ordered == true else { return nil }
        var n = 1
        var i = index - 1
        while i >= 0, blocks[i].kind == .listItem, blocks[i].ordered == true {
            n += 1
            i -= 1
        }
        return n
    }
}

/// 没在朗读时的那一行小字：这篇文章的声音合成到哪了。合成好了点朗读立刻出声、跳句不用等。
private struct SpeechPreparation: View {
    let state: Speaker.Preparation

    private var percent: Int { min(99, Int((state.fraction * 100).rounded(.down))) }

    private var label: String {
        if state.ready { return "朗读已合成" }
        return state.working ? "正在合成朗读 \(percent)%" : "朗读未合成完，点朗读时边合成边读"
    }

    var body: some View {
        HStack(spacing: 8) {
            if state.ready {
                Image(systemName: "checkmark").font(.system(size: 9, weight: .semibold))
            }
            Text(label)
                .font(.system(size: 11))
                .monospacedDigit()
                .lineLimit(1)
            if state.ready || !state.working {
                Spacer(minLength: 0)
            } else {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Palette.bubble)
                        Capsule().fill(Palette.secondary)
                            .frame(width: max(3, geo.size.width * state.fraction))
                    }
                }
                .frame(height: 3)
                .animation(.easeOut(duration: 0.3), value: state.fraction)
            }
        }
        .foregroundStyle(Palette.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement()
        .accessibilityLabel("朗读合成")
        .accessibilityValue(state.ready ? "已合成" : state.working ? "\(percent)%" : "未合成完")
        .accessibilityIdentifier("speech-preparation")
    }
}

/// 朗读全文时的那一行：上一句、暂停 / 继续、下一句，右边是进度条（可以点、可以拖）。
/// Mac 上这三个按钮有快捷键：←、空格、→（见 SpeechKeys）。
///
/// 进度按字数算（见 SpeechOutline），跳转都落在句子的开头：声音是边读边合成的，没有一条现成的时间轴可以拖。
private struct SpeechTransport: View {
    /// 管的是哪一批朗读。
    let batch: String
    @Environment(Speaker.self) private var speaker
    /// 正在拖：手指下面的位置。松手才真的跳过去。
    @State private var scrubbing: Double?

    var body: some View {
        let paused = speaker.isPaused(batch)
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Button { speaker.skipBack() } label: {
                    Image(systemName: "backward.end.fill").font(.system(size: 12))
                }
                .buttonStyle(PillButtonStyle(square: true))
                .accessibilityLabel("上一句")
                .shortcutHint("上一句", key: "←")
                Button { speaker.togglePause() } label: {
                    Image(systemName: paused ? "play.fill" : "pause.fill").font(.system(size: 12))
                }
                .buttonStyle(PillButtonStyle(primary: paused, square: true))
                .accessibilityLabel(paused ? "继续朗读" : "暂停朗读")
                .accessibilityIdentifier("speak-pause")
                .shortcutHint(paused ? "继续" : "暂停", key: "空格")
                Button { speaker.skipForward() } label: {
                    Image(systemName: "forward.end.fill").font(.system(size: 12))
                }
                .buttonStyle(PillButtonStyle(square: true))
                .accessibilityLabel("下一句")
                .shortcutHint("下一句", key: "→")
            }
            bar
        }
    }

    private var bar: some View {
        let value = min(max(scrubbing ?? speaker.progress(of: batch), 0), 1)
        let knob: CGFloat = scrubbing == nil ? 10 : 16
        return GeometryReader { geo in
            let width = geo.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.bubble).frame(height: 4)
                Capsule().fill(Palette.ink).frame(width: max(4, width * value), height: 4)
                Circle().fill(Palette.ink)
                    .frame(width: knob, height: knob)
                    .offset(x: min(max(width * value - knob / 2, 0), max(width - knob, 0)))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in scrubbing = fraction(drag.location.x, width) }
                    .onEnded { drag in
                        speaker.seek(to: fraction(drag.location.x, width))
                        scrubbing = nil
                    }
            )
            .animation(.linear(duration: 0.15), value: value)
        }
        .frame(height: Metrics.pillHeight)
        .accessibilityElement()
        .accessibilityLabel("朗读进度")
        .accessibilityValue("\(Int((value * 100).rounded()))%")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: speaker.skipForward()
            case .decrement: speaker.skipBack()
            @unknown default: break
            }
        }
        .accessibilityIdentifier("speak-progress")
    }

    private func fraction(_ x: CGFloat, _ width: CGFloat) -> Double {
        width > 0 ? Double(min(max(x / width, 0), 1)) : 0
    }
}

private extension View {
    /// Mac 上鼠标停在按钮上时提示它的快捷键。
    @ViewBuilder
    func shortcutHint(_ title: String, key: String) -> some View {
        #if os(macOS)
        help("\(title)（\(key)）")
        #else
        self
        #endif
    }
}

#if os(macOS)
/// 朗读全文时的快捷键：← 上一句，→ 下一句，空格 暂停 / 继续。
///
/// 这几个键没有修饰键，不能做成菜单那样的快捷键：那样在输入框里打空格、按方向键挪光标也会被截走。
/// 所以是自己看这个窗口的按键：焦点在能打字的地方时不管，别的时候才当快捷键。
private struct SpeechKeys: NSViewRepresentable {
    enum Key { case back, forward, pause }

    /// 现在是不是在朗读这一篇。不是的话按键照常交给系统。
    let active: () -> Bool
    let handle: (Key) -> Void

    func makeNSView(context: Context) -> Catcher {
        let view = Catcher()
        view.active = active
        view.handle = handle
        return view
    }

    func updateNSView(_ view: Catcher, context: Context) {
        view.active = active
        view.handle = handle
    }

    final class Catcher: NSView {
        var active: () -> Bool = { false }
        var handle: (Key) -> Void = { _ in }
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopWatching()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, self.takes(event) else { return event }
                return nil
            }
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }

        private func stopWatching() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        private func takes(_ event: NSEvent) -> Bool {
            // 只管这一页所在的窗口，上面盖着表单时也不管
            guard let window, event.window === window, window.attachedSheet == nil else { return false }
            guard event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return false }
            // 正在输入框里打字（包括输入法还没选完字的时候）
            if let text = window.firstResponder as? NSText, text.isEditable { return false }
            let key: Key
            switch event.keyCode {
            case 123: key = .back
            case 124: key = .forward
            case 49: key = .pause
            default: return false
            }
            guard active() else { return false }
            // 按住不放时只算一次
            if !event.isARepeat { handle(key) }
            return true
        }
    }
}
#endif

/// 文章自带的重点词。可以直接加入复盘。
private struct GlossaryCard: View {
    let items: [GlossaryItem]
    let origin: TextOrigin

    @Environment(LearningModel.self) private var learning

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SourceLabel(text: "重点词 · \(items.count) 个")
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    if index > 0 {
                        Rectangle().fill(Palette.hairline).frame(height: 1)
                    }
                    HStack(alignment: .top, spacing: 8) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.term)
                                .font(.mono(15, weight: .medium))
                                .foregroundStyle(Palette.ink)
                            Text(item.meaning)
                                .font(.system(size: 13))
                                .foregroundStyle(Palette.ink)
                            if let example = item.example, !example.isEmpty {
                                Text(example)
                                    .font(.mono(13))
                                    .foregroundStyle(Palette.secondary)
                            }
                        }
                        Spacer(minLength: 4)
                        AddButton(name: item.term, saved: learning.snapshot.isSaved(.word, item.term)) {
                            await learning.add(MemoryItem(
                                type: .word, text: item.term, meaning: item.meaning, origin: .selected,
                                sourceRef: origin.ref, sourceTitle: origin.title, example: item.example,
                                forms: [item.term.lowercased()], createdAt: Date()))
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .background(Palette.ivory, in: RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous).strokeBorder(Palette.hairline)
            }
        }
    }
}

/// 小的「加入复盘」按钮：一个加号，加入后变成勾。
struct AddButton: View {
    /// 要加入的内容，读屏时念出来。
    let name: String
    let saved: Bool
    let action: () async -> Void

    var body: some View {
        Button {
            Task { await action() }
        } label: {
            Image(systemName: saved ? "checkmark" : "plus")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(saved ? Palette.clayText : Palette.ink)
                .frame(width: 30, height: 30)
                .background(Palette.bubble, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(saved)
        .accessibilityLabel(saved ? "\(name) 已在记忆本里" : "把 \(name) 加入记忆本")
    }
}
