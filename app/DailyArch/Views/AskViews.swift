import DailyArchKit
import SwiftUI

// 划词提问的卡片。它们直接排在被提问的那一段正文下面，像批注一样跟着正文走：
// 平时收成一行，点开是一问一答，下面可以接着追问。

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

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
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
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.ivory, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.hairline) }
        .onTapGesture {} // 点卡片内部不算点在正文的空白处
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
    @State private var followUp = ""
    @State private var confirmingDelete = false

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
            ForEach(Array(thread.messages.enumerated()), id: \.offset) { _, message in
                switch message.role {
                case .user: QuestionBubble(text: message.text)
                case .assistant: AnswerView(text: message.text, talking: false)
                }
            }
            if let partial = asks.streaming[thread.id] {
                AnswerView(text: partial, talking: true)
            }
            status(answering: answering)
            if answering {
                Button("停止") { asks.stop(thread.id) }
                    .buttonStyle(PillButtonStyle(compact: true))
            } else if asks.canFollowUp(thread) {
                AskField(text: $followUp, prompt: "接着问…") {
                    asks.followUp(thread, followUp)
                    followUp = ""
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
        (["> " + thread.quote] + thread.messages.map { ($0.role == .user ? "问：" : "答：") + $0.text })
            .joined(separator: "\n\n")
    }
}

/// 还没发出第一问：几个常问的问题，和一个输入框。
private struct AskDraftCard: View {
    let draft: AskModel.Draft

    @Environment(AskModel.self) private var asks
    @State private var question = ""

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
            VStack(alignment: .leading, spacing: 6) {
                ForEach(suggestions, id: \.self) { text in
                    Button(text) { asks.send(text) }
                        .buttonStyle(PillButtonStyle(compact: true))
                }
            }
            AskField(text: $question, prompt: "问点什么…", focusOnAppear: true) {
                asks.send(question)
            }
        }
    }
}

/// 输入框 + 发送。
private struct AskField: View {
    @Binding var text: String
    let prompt: String
    var focusOnAppear = false
    let send: () -> Void

    @FocusState private var focused: Bool
    @Environment(AskModel.self) private var asks: AskModel?

    private var ready: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField(prompt, text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .lineLimit(1...4)
                .focused($focused)
                .submitLabel(.send)
                .onSubmit { if ready { send() } }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .frame(minHeight: 34)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 17, style: .continuous).strokeBorder(Palette.hairline) }
                .accessibilityLabel(prompt)
            Button(action: send) {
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
}

private struct QuestionBubble: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 14))
            .foregroundStyle(Palette.ink)
            .lineSpacing(3)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Palette.bubble, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, 36)
            .textSelection(.enabled)
            .accessibilityLabel("问：\(text)")
    }
}

/// AI 的一条回答：前面是笑脸，正在回答时嘴在动。
private struct AnswerView: View {
    let text: String
    let talking: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            FaceView(size: 20, color: Palette.lavender, mood: talking ? .talking : .idle)
                .frame(width: 20, height: 22)
            if text.isEmpty {
                ProgressView()
                    .controlSize(.small)
                    .frame(height: 20)
                    .accessibilityLabel("正在回答")
            } else {
                AnswerText(text: text)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 把回答里的简单标记排出来：加粗、行内代码、列表。别的标记按原样显示。
struct AnswerText: View {
    let text: String

    struct Line: Equatable {
        var marker: String?
        var content: AttributedString
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(Self.lines(text).enumerated()), id: \.offset) { _, line in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let marker = line.marker {
                        Text(marker)
                            .font(.system(size: 14).monospacedDigit())
                            .foregroundStyle(Palette.clayText)
                    }
                    Text(line.content)
                        .font(.system(size: 14))
                        .lineSpacing(4)
                        .foregroundStyle(Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .textSelection(.enabled)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("答：\(text)")
    }

    static func lines(_ text: String) -> [Line] {
        var out: [Line] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            var marker: String?
            var heading = false
            if let match = line.firstMatch(of: #/^[-*•]\s+/#) {
                marker = "•"
                line.removeSubrange(match.range)
            } else if let match = line.firstMatch(of: #/^(\d{1,2})[.)、]\s*/#) {
                marker = "\(match.1)."
                line.removeSubrange(match.range)
            } else if let match = line.firstMatch(of: #/^\#{1,6}\s+/#) {
                heading = true
                line.removeSubrange(match.range)
            }
            var content = (try? AttributedString(
                markdown: line,
                options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)))
                ?? AttributedString(line)
            if heading { content.inlinePresentationIntent = .stronglyEmphasized }
            out.append(Line(marker: marker, content: content))
        }
        return out
    }
}
