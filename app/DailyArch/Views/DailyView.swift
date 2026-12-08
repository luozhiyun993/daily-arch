import DailyArchKit
import SwiftUI

/// 「每日」页的数据：某一天的内容，先给缓存、再拿最新的。
@MainActor
@Observable
final class DailyModel {
    private let store: ContentStore
    private let onSignedOut: () -> Void

    private(set) var day: String
    private(set) var daily: Daily?
    private(set) var isLoading = false
    /// 这次拉取失败的原因。此时 `daily` 可能是缓存。
    private(set) var errorMessage: String?
    /// 刚到的内容：先显示三个跳动的点，过一会儿再换成卡片。
    private(set) var arriving: Set<String> = []

    init(store: ContentStore, onSignedOut: @escaping () -> Void) {
        self.store = store
        self.onSignedOut = onSignedOut
        self.day = DayString.make(Date())
    }

    var isToday: Bool { day == DayString.make(Date()) }

    func go(by days: Int) {
        let target = DayString.shift(day, by: days)
        guard target <= DayString.make(Date()) else { return } // 不看未来
        day = target
        daily = nil
        errorMessage = nil
    }

    func goToToday() {
        guard !isToday else { return }
        day = DayString.make(Date())
        daily = nil
        errorMessage = nil
    }

    func load() async {
        let requested = day
        if daily == nil, let cached = await store.cachedDaily(day: requested), requested == day {
            daily = cached
        }
        isLoading = true
        defer { if requested == day { isLoading = false } }
        do {
            let fresh = try await store.fetchDaily(day: requested)
            guard requested == day else { return } // 用户已经翻到别的日期
            if let previous = daily {
                let known = Set(previous.briefs.map(\.id) + previous.articles.map(\.id))
                let added = Set(fresh.briefs.map(\.id) + fresh.articles.map(\.id)).subtracting(known)
                if !added.isEmpty {
                    arriving = added
                    Task {
                        try? await Task.sleep(for: .seconds(1.2))
                        arriving = []
                    }
                }
            }
            daily = fresh
            errorMessage = nil
            WidgetBridge.update(fresh)
        } catch APIError.signedOut {
            onSignedOut()
        } catch {
            guard requested == day else { return }
            errorMessage = (error as? APIError)?.message ?? error.localizedDescription
        }
    }
}

/// 对话流：一卒在上，日读跟在后面，每条前面标来源和时间。iOS 和 macOS 共用。
struct DailyThread: View {
    @State private var model: DailyModel
    /// 当前打开的文章（macOS 上用来高亮卡片）。
    var selectedID: String?
    /// 内容加载出来后自动打开第一篇（macOS 的右栏不留空）。
    var autoOpenFirst = false
    let onOpen: (ArticleSummary) -> Void

    @AppStorage("userLevel") private var userLevelRaw = CEFR.b1.rawValue
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(LearningModel.self) private var learning
    @Environment(AppModel.self) private var app

    init(store: ContentStore, selectedID: String? = nil, autoOpenFirst: Bool = false,
         onSignedOut: @escaping () -> Void, onOpen: @escaping (ArticleSummary) -> Void) {
        _model = State(initialValue: DailyModel(store: store, onSignedOut: onSignedOut))
        self.selectedID = selectedID
        self.autoOpenFirst = autoOpenFirst
        self.onOpen = onOpen
    }

    private var userLevel: CEFR { CEFR(rawValue: userLevelRaw) ?? .b1 }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                if let message = model.errorMessage, model.daily != nil {
                    Text("离线中，显示的是上次的内容。\(message)")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.secondary)
                }
                content
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
            .wordPopoverHost()
        }
        .background(Palette.ivory)
        .refreshable { await model.load() }
        .task(id: model.day) { await model.load() }
        .onChange(of: scenePhase) {
            if scenePhase == .active { Task { await model.load() } }
        }
        .onChange(of: app.arrivals) { Task { await model.load() } }
        .animation(.easeOut(duration: 0.3), value: model.arriving)
        .onChange(of: model.daily) {
            if autoOpenFirst, selectedID == nil, let first = model.daily?.articles.first {
                onOpen(first)
            }
        }
    }

    private var header: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                Text("每日")
                    .font(.serif(30))
                Text(Self.dayTitle(model.day))
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.secondary)
            }
            Spacer()
            HStack(spacing: 8) {
                if !model.isToday {
                    Button("今天") { model.goToToday() }
                        .buttonStyle(PillButtonStyle())
                }
                Button { model.go(by: -1) } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(PillButtonStyle(square: true))
                    .accessibilityLabel("前一天")
                Button { model.go(by: 1) } label: { Image(systemName: "chevron.right") }
                    .buttonStyle(PillButtonStyle(square: true))
                    .disabled(model.isToday)
                    .accessibilityLabel("后一天")
                AddToNotebookButton()
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if let daily = model.daily, !daily.isEmpty {
            ForEach(daily.briefs) { brief in
                if isArriving(brief.id) {
                    ArrivalDots(label: "一卒", color: brief.mine ? Palette.lavender : Palette.clay)
                } else {
                    BriefCard(brief: brief).transition(.opacity.combined(with: .offset(y: 8)))
                }
            }
            articleGroup("我的 Agent", daily.articles.filter(\.mine), color: Palette.lavender)
            articleGroup(nil, daily.articles.filter { !$0.mine }, color: Palette.clay)
        } else if model.daily != nil {
            StateMessage(
                title: "这一天还没有内容",
                detail: "内容由 Agent 推送，推上来之后下拉刷新就能看到。")
        } else if let message = model.errorMessage {
            StateMessage(title: "没能拿到内容", detail: message, actionTitle: "再试一次") {
                Task { await model.load() }
            }
        } else {
            HStack { Spacer(); ProgressView(); Spacer() }
                .padding(.top, 60)
        }
    }

    @ViewBuilder
    private func articleGroup(_ source: String?, _ articles: [ArticleSummary], color: Color) -> some View {
        if !articles.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                SourceLabel(text: "日读\(source.map { " · \($0)" } ?? "") · \(articles.count) 篇", color: color)
                ForEach(articles) { article in
                    if isArriving(article.id) {
                        ArrivalDots(label: nil, color: color)
                    } else {
                        Button { onOpen(article) } label: {
                            ArticleCard(
                                article: article, userLevel: userLevel, selected: article.id == selectedID,
                                read: learning.snapshot.done.contains("article:\(article.id)"))
                        }
                        .buttonStyle(.plain)
                        .transition(.opacity.combined(with: .offset(y: 8)))
                    }
                }
            }
        }
    }

    /// 开了「减弱动态效果」时不演示到达的过程，直接显示。
    private func isArriving(_ id: String) -> Bool { !reduceMotion && model.arriving.contains(id) }

    /// 「12 月 7 日 · 周一」
    static func dayTitle(_ day: String) -> String {
        guard let date = DayString.date(day) else { return day }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M 月 d 日 · EEE"
        return formatter.string(from: date)
    }
}

/// 一卒：每天最显眼的一块，流动的渐变底色加笑脸。
private struct BriefCard: View {
    let brief: Brief

    @Environment(Speaker.self) private var speaker
    @Environment(LearningModel.self) private var learning

    private var segmentID: String { "brief:\(brief.id)" }

    private var label: String {
        // 只给自己的 Agent 推的内容标来源，其余的不标
        let source = brief.mine ? " · 我的 Agent" : ""
        return "一卒\(source) · \(brief.publishedAt.formatted(date: .omitted, time: .shortened))"
    }

    var body: some View {
        let speaking = speaker.batch == segmentID
        let saved = learning.snapshot.isSaved(.sentence, brief.text)
        VStack(alignment: .leading, spacing: 8) {
            SourceLabel(text: label, color: brief.mine ? Palette.lavender : Palette.clay)
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        EnglishText(
                            id: segmentID, source: brief.text, sentences: brief.sentences, zh: brief.zh,
                            origin: TextOrigin(ref: segmentID, title: "一卒"))
                        if let zh = brief.zh, !zh.isEmpty {
                            Text(zh)
                                .font(.system(size: 13))
                                .lineSpacing(3)
                                .foregroundStyle(Palette.onGradient)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    FaceView(size: 52, mood: speaking ? .talking : .idle)
                }
                HStack(spacing: 8) {
                    Button(speaking ? "停止" : "朗读") {
                        speaker.toggle([.init(id: segmentID, text: InlineMarkdown.plain(brief.text))], batch: segmentID)
                    }
                    .buttonStyle(PillButtonStyle(compact: true))
                    Button(saved ? "已加入" : "加入复盘") {
                        Task {
                            await learning.add(MemoryItem(
                                type: .sentence, text: InlineMarkdown.plain(brief.text), meaning: brief.zh,
                                origin: .selected, sourceRef: segmentID, sourceTitle: "一卒", createdAt: Date()))
                        }
                    }
                    .buttonStyle(PillButtonStyle(compact: true))
                    .disabled(saved)
                }
            }
            .padding(.leading, 16)
            .padding(.trailing, 14)
            .padding(.vertical, 14)
            .background { FlowingGradient() }
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        // 看到了就算读过：在足迹里记一笔（同一天同一条只记一次）。
        .task { await learning.record(.brief, ref: segmentID, title: InlineMarkdown.plain(brief.text)) }
    }
}

/// 日读卡片：栏目、等级、标题，底部一行「信息 + 箭头」。
private struct ArticleCard: View {
    let article: ArticleSummary
    let userLevel: CEFR
    let selected: Bool
    var read = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(Category.displayName(article.category))
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.secondary)
                    if let level = article.level {
                        LevelTag(level: level, fits: CEFR(rawValue: level)?.fits(userLevel: userLevel) ?? false)
                    }
                }
                Text(article.title ?? "")
                    .font(.serif(19))
                    .foregroundStyle(Palette.ink)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity, alignment: .leading)

            Rectangle().fill(Palette.hairline).frame(height: 1)

            HStack {
                Text("约 \(article.minutes) 分钟 · \(article.wordCount) 词")
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.ink)
                if read {
                    Label("已读", systemImage: "checkmark")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Palette.clayText)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Palette.secondary)
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
        }
        .card(selected: selected)
        .contentShape(RoundedRectangle(cornerRadius: Metrics.cardRadius))
    }
}

/// 空状态和出错时的提示：笑脸 + 一句话。
struct StateMessage: View {
    let title: String
    let detail: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: 12) {
            FaceView(size: 72)
            Text(title)
                .font(.serif(22))
            Text(detail)
                .font(.system(size: 13))
                .foregroundStyle(Palette.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(PillButtonStyle())
                    .padding(.top, 4)
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 48)
        .frame(maxWidth: .infinity)
    }
}
