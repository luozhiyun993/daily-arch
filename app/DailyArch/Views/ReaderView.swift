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

    init(summary: ArticleSummary, store: ContentStore, onSignedOut: @escaping () -> Void) {
        self.summary = summary
        _model = State(initialValue: ReaderModel(store: store, id: summary.id, onSignedOut: onSignedOut))
    }

    private var userLevel: CEFR { CEFR(rawValue: userLevelRaw) ?? .b1 }
    private var ref: String { "article:\(summary.id)" }
    private var origin: TextOrigin { TextOrigin(ref: ref, title: summary.title) }

    private func segmentID(_ index: Int) -> String { "\(summary.id)#\(index)" }

    var body: some View {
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
            if let article = model.article { bottomBar(article) }
        }
        .task { await model.load() }
        .onDisappear { if speaker.batch == ref { speaker.stop() } }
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
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Palette.card, for: .navigationBar)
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

    /// 底部：朗读全文，和「读完了」。
    private func bottomBar(_ article: Article) -> some View {
        let speaking = speaker.batch == ref
        let read = learning.snapshot.done.contains(ref)
        return HStack(spacing: 10) {
            if speaking {
                FaceView(size: 30, mood: .talking)
                    .frame(width: 30, height: 30)
            }
            Button(speaking ? "停止朗读" : "朗读全文") {
                let segments = (article.blocks ?? []).enumerated().map { index, block in
                    Speaker.Segment(id: segmentID(index), text: InlineMarkdown.plain(block.text))
                }
                speaker.toggle(segments, batch: ref)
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
