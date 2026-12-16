import DailyArchKit
import SwiftUI

// 划词提问的卡片。它们直接排在被提问的那一段正文下面，像批注一样跟着正文走：
// 平时收成一行，点开是一问一答，下面可以接着追问。
// 问和答里的英文和正文一样可以点词、长按选句、拖选短语（用的就是 EnglishText），只是不能再就它提问。

/// 一段正文下面的全部提问：已有的串，加上正在写的新提问。
struct AskStack: View {
    let threads: [AskThread]
    let draft: AskModel.Draft?

    @Environment(AskModel.self) private var asks: AskModel?

    var body: some View {
        if let asks {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(threads) { thread in
                    if asks.expanded.contains(thread.id) || DebugHooks.expandAsks {
                        AskCard(thread: thread)
                    } else {
                        AskRow(thread: thread)
                    }
                }
                if let draft {
                    AskDraftCard(draft: draft)
                }
            }
            .padding(.vertical, 2)
            .animation(.easeOut(duration: 0.18), value: asks.expanded)
        }
    }
}

/// 收起的一串：一行，显示第一问。
private struct AskRow: View {
    let thread: AskThread

    @Environment(AskModel.self) private var asks

    var body: some View {
        let count = thread.questionCount
        Button { asks.toggle(thread.id) } label: {
            HStack(spacing: 8) {
                Image(systemName: "text.bubble")
                    .font(.system(size: 12))
                Text(thread.messages.first?.text ?? thread.quote)
                    .font(.system(size: 13))
                    .lineLimit(1)
                if count > 1 {
                    Text("\(count) 问")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(Palette.secondary)
                }
                Spacer(minLength: 4)
                if asks.isAnswering(thread.id) {
                    ProgressView().controlSize(.mini)
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Palette.secondary)
            }
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, 10)
            .frame(minHeight: 32)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.lavenderSoft.opacity(0.55), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("提问：\(thread.messages.first?.text ?? thread.quote)")
        .accessibilityHint("点一下展开")
    }
}

/// 卡片的外框和顶上那一行：划出的原文，右边是操作。
private struct AskFrame<Actions: View, Content: View>: View {
    let quote: String
    @ViewBuilder var actions: Actions
    @ViewBuilder var content: Content

    @Environment(WordSelection.self) private var selection: WordSelection?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Palette.lavender)
                    .frame(width: 3)
                Text(quote)
                    .font(.mono(12))
                    .foregroundStyle(Palette.secondary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                actions
            }
            .fixedSize(horizontal: false, vertical: true)
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.ivory, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.hairline) }
        // 点卡片里的空白处：收起浮窗（问和答里的词也能点出浮窗）。点击到这里为止，不再往外传
        .onTapGesture { selection?.clear() }
    }
}

/// 卡片右上角的小圆按钮。
private struct AskIconButton: View {
    let symbol: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Palette.secondary)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// 展开的一串。
private struct AskCard: View {
    let thread: AskThread

    @Environment(AskModel.self) private var asks
    @State private var confirmingDelete = false

    private var source: TextOrigin { TextOrigin(ref: thread.ref, title: thread.title) }

    /// 第 `index` 条回答之前，用户要改的那段自己写的话；那一条是普通提问时没有。
    private func revised(before index: Int) -> String? {
        guard index > 0, index <= thread.messages.count else { return nil }
        let question = thread.messages[index - 1]
        return question.role == .user && question.presets != nil ? question.text : nil
    }

    var body: some View {
        let answering = asks.isAnswering(thread.id)
        AskFrame(quote: thread.quote) {
            Menu {
                Button("复制全部问答") { copyToPasteboard(transcript) }
                Button("删除这条提问", role: .destructive) { confirmingDelete = true }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.secondary)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("更多")
            AskIconButton(symbol: "chevron.up", label: "收起") { asks.toggle(thread.id) }
        } content: {
            ForEach(Array(thread.messages.enumerated()), id: \.offset) { index, message in
                switch message.role {
                case .user: QuestionBubble(message: message, id: "ask-\(thread.id)-\(index)", source: source)
                case .assistant:
                    AnswerView(
                        text: message.text, talking: false, speakID: "ask-\(thread.id)-\(index)",
                        source: source, mine: revised(before: index))
                }
            }
            if let partial = asks.streaming[thread.id] {
                AnswerView(
                    text: partial, talking: true, speakID: "ask-\(thread.id)-live",
                    source: source, mine: revised(before: thread.messages.count))
            }
            status(answering: answering)
            if answering {
                Button("停止") { asks.stop(thread.id) }
                    .buttonStyle(PillButtonStyle(compact: true))
            } else if asks.canFollowUp(thread) {
                AskComposer(askPrompt: "接着问…", startRevising: thread.messages.last { $0.role == .user }?.presets != nil) { text, presets in
                    asks.followUp(thread, text, presets: presets)
                }
            } else {
                Text("这一串已经问了 \(thread.questionCount) 次。想继续的话，重新划一次再问。")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.secondary)
            }
        }
        .confirmationDialog("删除这条提问？", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("删除", role: .destructive) { asks.delete(thread) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("问答会从你的所有设备上删掉。")
        }
    }

    /// 出错、被打断、或者上次没等到回答时的一行说明，和「重新回答」。
    @ViewBuilder
    private func status(answering: Bool) -> some View {
        if !answering {
            let interrupted = thread.messages.last?.role == .assistant && thread.messages.last?.partial == true
            let message = asks.errors[thread.id]
                ?? (interrupted ? "回答没有说完。" : (thread.awaitingAnswer ? "这一问还没有回答。" : nil))
            if let message {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(message)
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.clayText)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if interrupted || thread.awaitingAnswer {
                        Button("重新回答") { asks.retry(thread) }
                            .buttonStyle(PillButtonStyle(compact: true))
                    }
                }
            }
        }
    }

    private var transcript: String {
        (["> " + thread.quote] + thread.messages.map { message -> String in
            guard message.role == .user else { return "答：" + message.text }
            guard let presets = message.presets, !presets.isEmpty else { return "问：" + message.text }
            return "我写的（\(presets.map(\.title).joined(separator: "、"))）：" + message.text
        })
        .joined(separator: "\n\n")
    }
}

/// 还没发出第一问：几个常问的问题，和输入区。
private struct AskDraftCard: View {
    let draft: AskModel.Draft

    @Environment(AskModel.self) private var asks

    /// 常问的问题。划的是一个词还是一段话，问法不一样。
    private var suggestions: [String] {
        draft.quote.contains(where: \.isWhitespace)
            ? ["这句话的结构是怎样的？", "为什么是这个意思？", "换一种更简单的说法"]
            : ["它在这里是什么意思？", "为什么用这个词？", "有哪些常见搭配？"]
    }

    var body: some View {
        AskFrame(quote: draft.quote) {
            AskIconButton(symbol: "xmark", label: "不问了") { asks.cancelDraft() }
        } content: {
            AskComposer(suggestions: suggestions, askPrompt: "问点什么…", focusOnAppear: true) { text, presets in
                asks.send(text, presets: presets)
            }
        }
    }
}

/// 输入区，分两档。「问它」：提问，新提问时上面有几个常问的问题。
/// 「改我的回答」：用英文写下自己的回答，勾几条要求（在「我的 › 提问预设」里改），让 AI 照着改。
private struct AskComposer: View {
    var suggestions: [String] = []
    let askPrompt: String
    var focusOnAppear = false
    let send: (String, [AskPreset]?) -> Void

    @Environment(AppModel.self) private var app
    @State private var revising: Bool
    @State private var text = ""
    @AppStorage(AskPreset.storageKey) private var presetData = Data()
    @AppStorage(AskPreset.selectionKey) private var selectionRaw = AskPreset.defaultSelection.joined(separator: ",")

    init(suggestions: [String] = [], askPrompt: String, focusOnAppear: Bool = false, startRevising: Bool = false,
         send: @escaping (String, [AskPreset]?) -> Void) {
        self.suggestions = suggestions
        self.askPrompt = askPrompt
        self.focusOnAppear = focusOnAppear
        self.send = send
        _revising = State(initialValue: startRevising)
    }

    private var presets: [AskPreset] { AskPreset.decode(presetData) }
    private var selected: Set<String> { Set(selectionRaw.split(separator: ",").map(String.init)) }
    private var chosen: [AskPreset] { presets.filter { selected.contains($0.id) } }

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var tooLong: Bool { revising && trimmed.count > AskPreset.maxAnswer }
    private var ready: Bool { !trimmed.isEmpty && (!revising || (!chosen.isEmpty && !tooLong)) }

    var body: some View {
        if app.account?.askLocked == true {
            // 免费账户：不让写了再被服务器拒，直接说清楚
            Text("向 AI 提问和「改我的回答」是付费账户的功能。你现在是免费账户，开通方式在「我的 › 账户」里。")
                .font(.system(size: 13))
                .foregroundStyle(Palette.secondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("ask-locked")
        } else {
            composer
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("方式", selection: $revising) {
                Text("问它").tag(false)
                Text("改我的回答").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityIdentifier("ask-mode")

            if !revising, !suggestions.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(suggestions, id: \.self) { text in
                        Button(text) { send(text, nil) }
                            .buttonStyle(PillButtonStyle(compact: true))
                    }
                }
            }
            HStack(alignment: .bottom, spacing: 8) {
                AskInput(
                    text: $text, prompt: revising ? "用英文写下你的回答…" : askPrompt,
                    english: revising, focusOnAppear: focusOnAppear, submit: submit)
                if !revising { sendButton }
            }
            if revising {
                if tooLong {
                    hint("太长了（\(trimmed.count) / \(AskPreset.maxAnswer) 字），删掉一些再发。")
                } else if presets.isEmpty {
                    hint("还没有可选的要求。到「我的 › 提问预设」里加一条。")
                } else if chosen.isEmpty {
                    hint("至少选一条，告诉它怎么改。")
                }
                HStack(alignment: .bottom, spacing: 8) {
                    FlowLayout(spacing: 6) {
                        ForEach(presets) { preset in
                            let on = selected.contains(preset.id)
                            Button { toggle(preset.id) } label: {
                                HStack(spacing: 4) {
                                    if on { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)) }
                                    Text(preset.title)
                                }
                            }
                            .buttonStyle(PillButtonStyle(primary: on, compact: true))
                            .accessibilityLabel(preset.title)
                            .accessibilityValue(on ? "已选" : "未选")
                            .accessibilityHint(preset.prompt)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    sendButton
                }
            }
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(Palette.clayText)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var sendButton: some View {
        Button(action: submit) {
            Image(systemName: "arrow.up")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Palette.ivory)
                .frame(width: 34, height: 34)
                .background(Palette.ink, in: Circle())
                .opacity(ready ? 1 : 0.3)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!ready)
        .accessibilityLabel("发送")
        .accessibilityIdentifier("ask-send")
    }

    private func submit() {
        guard ready else { return }
        send(trimmed, revising ? chosen : nil)
        text = ""
    }

    private func toggle(_ id: String) {
        var next = selected
        if next.contains(id) { next.remove(id) } else { next.insert(id) }
        // 按列表里的顺序存；已经不在列表里的顺手清掉
        selectionRaw = presets.map(\.id).filter(next.contains).joined(separator: ",")
    }
}

/// 输入框。
private struct AskInput: View {
    @Binding var text: String
    let prompt: String
    /// 写的是英文（自己的回答）：用等宽字体，多留几行。
    var english = false
    var focusOnAppear = false
    let submit: () -> Void

    #if !os(macOS)
    @FocusState private var focused: Bool
    #endif
    @Environment(AskModel.self) private var asks: AskModel?

    var body: some View {
        field
            .frame(minHeight: 34)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 17, style: .continuous).strokeBorder(Palette.hairline) }
    }

    #if os(macOS)
    /// Mac 上用自己包的文本框：写长了能滚，右边有滚动条（见 MacTextInput）。
    private var field: some View {
        MacTextInput(
            text: $text, prompt: prompt, font: english ? Self.monoFont : .systemFont(ofSize: 14),
            lineSpacing: english ? 4 : 0, lines: english ? 3...8 : 1...4,
            focusOnAppear: focusOnAppear, identifier: "ask-input",
            focusChanged: { asks?.typing = $0 }, submit: submit)
            // 滚动条不贴着圆角的边；文字滚到上下两头时离外框有一点距离
            .padding(.trailing, 3)
            .padding(.vertical, 4)
            .onDisappear { asks?.typing = false }
    }

    private static var monoFont: NSFont {
        let descriptor = NSFontDescriptor(fontAttributes: [.family: Typeface.monoFamily])
        return (Typeface.hasMono ? NSFont(descriptor: descriptor, size: 13) : nil)
            ?? .monospacedSystemFont(ofSize: 13, weight: .regular)
    }
    #else
    private var field: some View {
        TextField(prompt, text: $text, axis: .vertical)
            .textFieldStyle(.plain)
            .font(english ? .mono(13) : .system(size: 14))
            .lineSpacing(english ? 4 : 0)
            .lineLimit(english ? 3...8 : 1...4)
            .focused($focused)
            .submitLabel(.send)
            .onSubmit(submit)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .accessibilityLabel(prompt)
            .accessibilityIdentifier("ask-input")
            .onChange(of: focused) { asks?.typing = focused }
            .onDisappear { if focused { asks?.typing = false } }
            .onAppear {
                guard focusOnAppear else { return }
                // 卡片刚插进来时立刻要焦点，系统有时不认；晚一拍
                Task {
                    try? await Task.sleep(for: .milliseconds(150))
                    focused = true
                }
            }
    }
    #endif
}

/// 一行放不下就折到下一行的排列，用来放那几条可以勾选的要求。
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: rows.width, height: rows.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = arrange(subviews, width: bounds.width)
        for (subview, origin) in zip(subviews, rows.origins) {
            subview.place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: .unspecified)
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (origins: [CGPoint], width: CGFloat, height: CGFloat) {
        var origins: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            origins.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return (origins, widest, y + rowHeight)
    }
}

/// 用户的一条：提问，或者自己写的英文回答（下面标着要 AI 怎么改）。
private struct QuestionBubble: View {
    let message: AskThread.Message
    /// 这一条的标识：选中状态靠它对应。
    let id: String
    let source: TextOrigin

    var body: some View {
        let presets = message.presets ?? []
        VStack(alignment: .trailing, spacing: 5) {
            EnglishText(
                id: id, source: message.text, origin: source, size: presets.isEmpty ? 14 : 13,
                mono: !presets.isEmpty, lineSpacing: presets.isEmpty ? 5 : 6, markup: false, aside: true)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Palette.bubble, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            if !presets.isEmpty {
                Text(presets.map(\.title).joined(separator: " · "))
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, 28)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(presets.isEmpty
            ? "问：\(message.text)"
            : "我写的：\(message.text)。要求：\(presets.map(\.title).joined(separator: "、"))")
    }
}

/// AI 的一条回答：上面是笑脸，正在回答时嘴在动；内容在它下面，用满卡片的宽度。
private struct AnswerView: View {
    let text: String
    let talking: Bool
    let speakID: String
    let source: TextOrigin
    /// 这条回答改的是用户自己写的哪段话。普通提问的回答没有。
    let mine: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                FaceView(size: 20, color: Palette.lavender, mood: talking ? .talking : .idle)
                    .frame(width: 20, height: 22)
                if text.isEmpty {
                    ProgressView()
                        .controlSize(.small)
                        .frame(height: 20)
                        .accessibilityLabel("正在回答")
                }
            }
            if !text.isEmpty {
                AnswerText(text: text, live: talking, speakID: speakID, source: source, mine: mine)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 把回答排出来：加粗、斜体、行内代码、列表；英文句子（以「> 」开头的，和紧跟在它后面的英文段落）单独成块，
/// 可以朗读、复制、加入复盘。别的标记按原样显示。回答说完之后，里面的英文可以点词、选句。
struct AnswerText: View {
    let text: String
    /// 还在往外蹦字：句子可能没写完，先不给操作按钮。
    var live = false
    var speakID = "answer"
    var source = TextOrigin()
    var mine: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(AskAnswerLine.parse(text, unfinished: live).enumerated()), id: \.offset) { index, line in
                switch line {
                case .english(let sentence):
                    AnswerSentence(
                        text: sentence, speakID: "\(speakID)-\(index)", source: source, mine: mine, live: live)
                case .text(let marker, let content, let heading):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        if let marker {
                            Text(marker)
                                .font(.system(size: 14).monospacedDigit())
                                .foregroundStyle(Palette.clayText)
                        }
                        EnglishText(
                            id: "\(speakID)-\(index)", source: content, origin: source, size: 14,
                            weight: heading ? .semibold : .regular, mono: false, lineSpacing: 6,
                            interactive: !live, aside: true)
                    }
                    .padding(.top, heading && index > 0 ? 4 : 0)
                }
            }
        }
    }
}

/// 回答里的一句英文：改好的句子或例句。可以直接收进记忆本。
private struct AnswerSentence: View {
    let text: String
    let speakID: String
    let source: TextOrigin
    let mine: String?
    let live: Bool

    @Environment(LearningModel.self) private var learning

    /// 去掉行内标记的句子：显示、朗读、复制、收进记忆本的都是它。
    private var sentence: String { InlineMarkdown.plain(text) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // 标识和朗读按钮的一样，读到的词跟着高亮
            EnglishText(
                id: speakID, source: text, origin: source, size: 14, lineSpacing: 6,
                interactive: !live, aside: true)
            if !live {
                HStack(spacing: 8) {
                    let saved = learning.snapshot.isSaved(.sentence, sentence)
                    Button(saved ? "已加入" : "加入复盘") { Task { await save() } }
                        .buttonStyle(PillButtonStyle(primary: !saved, compact: true))
                        .disabled(saved)
                    Button("复制") { copyToPasteboard(sentence) }
                        .buttonStyle(PillButtonStyle(compact: true))
                    Spacer(minLength: 4)
                    SpeakButton(text: sentence, id: speakID)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.hairline) }
    }

    private func save() async {
        await learning.add(MemoryItem(
            type: .sentence, text: sentence, origin: .manual, sourceRef: source.ref,
            sourceTitle: source.title ?? "AI 的回答", note: mine.map { "我原来写的：\($0)" }, createdAt: Date()))
    }
}
