import DailyArchKit
import SwiftUI

/// 入口：没关联就是引导页，关联了就是主界面。
struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if let code = app.recoveryCodeToShow {
                RecoveryCodeView(code: code) { app.recoveryCodeToShow = nil }
            } else if let store = app.store, let credentials = app.credentials, let learning = app.learning {
                MainView(store: store)
                    .environment(learning)
                    .environment(app.asks)
                    .id(credentials.deviceID + credentials.serverURL.absoluteString) // 换了用户或服务器就整个重建
                    .task(id: credentials.deviceID + credentials.serverURL.absoluteString) {
                        _ = await Notifier.ensureAuthorized()
                        // 开着的时候每 15 分钟问一次服务端有没有新内容
                        while !Task.isCancelled {
                            await app.checkContent()
                            try? await Task.sleep(for: .seconds(DebugHooks.checkInterval))
                        }
                    }
                    .onChange(of: scenePhase) {
                        guard scenePhase == .active else { return }
                        Task {
                            await app.checkContent()
                            await learning.syncNow()
                        }
                    }
            } else {
                OnboardingView()
            }
        }
        .foregroundStyle(Palette.ink)
    }
}

enum Section: String, CaseIterable, Identifiable {
    case daily, scenes, review, me

    var id: String { rawValue }

    var title: String {
        switch self {
        case .daily: "每日"
        case .scenes: "实战"
        case .review: "复盘"
        case .me: "我的"
        }
    }

    var symbol: String {
        switch self {
        case .daily: "calendar"
        case .scenes: "checklist"
        case .review: "arrow.triangle.2.circlepath"
        case .me: "person"
        }
    }
}

#if os(iOS)

/// iPhone：四个栏目，底部是悬浮的药丸导航。进入阅读页时导航收起。
struct MainView: View {
    let store: ContentStore
    @Environment(AppModel.self) private var app
    @State private var section: Section = DebugHooks.initialSection
    @State private var path: [ArticleSummary] = []
    @State private var scenePath = NavigationPath()
    @State private var mePath = NavigationPath()

    private var atRoot: Bool {
        switch section {
        case .daily: path.isEmpty
        case .scenes: scenePath.isEmpty
        case .review: true
        case .me: mePath.isEmpty
        }
    }

    var body: some View {
        // 导航放在内容的下面，而不是盖在内容上再让内容留出空位：
        // 留空位的做法传不进导航栈里的滚动区域，页面滑到底时最后一截会被导航挡住。
        VStack(spacing: 0) {
            pages
            if atRoot {
                PillNav(selection: $section, badge: app.learning?.snapshot.dueCount ?? 0)
            }
        }
        .background(Palette.ivory)
    }

    @ViewBuilder private var pages: some View {
        Group {
            switch section {
            case .daily:
                NavigationStack(path: $path) {
                    DailyThread(
                        store: store, autoOpenFirst: DebugHooks.openFirstArticle,
                        onSignedOut: { app.signOut(revoke: false) },
                        onOpen: { if path.isEmpty { path.append($0) } }
                    )
                    .toolbar(.hidden, for: .navigationBar)
                    .navigationDestination(for: ArticleSummary.self) { summary in
                        ReaderView(summary: summary, store: store) { app.signOut(revoke: false) }
                    }
                }
            case .scenes:
                NavigationStack(path: $scenePath) {
                    ScenesHome(store: store, onSignedOut: { app.signOut(revoke: false) }) { scenePath.append($0) }
                        .toolbar(.hidden, for: .navigationBar)
                        .navigationDestination(for: SceneSummary.self) { summary in
                            SceneView(summary: summary, store: store) { app.signOut(revoke: false) }
                        }
                }
            case .review:
                ReviewHome()
            case .me:
                NavigationStack(path: $mePath) {
                    MeView()
                        .toolbar(.hidden, for: .navigationBar)
                        .navigationDestination(for: MeRoute.self) { $0.destination }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct PillNav: View {
    @Binding var selection: Section
    /// 今天待复盘的条数，显示在「复盘」上。
    var badge = 0

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Section.allCases) { item in
                let on = item == selection
                Button { selection = item } label: {
                    VStack(spacing: 2) {
                        Image(systemName: item.symbol)
                            .font(.system(size: 17))
                            .overlay(alignment: .topTrailing) {
                                if item == .review, badge > 0 {
                                    Circle().fill(Palette.clay).frame(width: 7, height: 7).offset(x: 6, y: -2)
                                }
                            }
                        Text(item.title)
                            .font(.system(size: 12, weight: on ? .bold : .regular))
                    }
                    .foregroundStyle(on ? Palette.ink : Palette.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(on ? Palette.bubble : .clear, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item == .review && badge > 0 ? "\(item.title)，\(badge) 条待复盘" : item.title)
                .accessibilityIdentifier(item.title)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(5)
        .frame(height: 62)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Palette.hairline) }
        .padding(.horizontal, 32)
        .padding(.top, 6)
        .padding(.bottom, 4)
        .background(Palette.ivory)
    }
}

#else

/// Mac：三栏。左边导航，中间对话流，右边阅读区。
struct MainView: View {
    let store: ContentStore
    @Environment(AppModel.self) private var app
    @State private var section: Section = DebugHooks.initialSection
    @State private var selected: ArticleSummary?
    @State private var selectedScene: SceneSummary?

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 200)
            Rectangle().fill(Palette.hairline).frame(width: 1)
            switch section {
            case .daily:
                DailyThread(
                    store: store, selectedID: selected?.id, autoOpenFirst: true,
                    onSignedOut: { app.signOut(revoke: false) },
                    onOpen: { selected = $0 }
                )
                .frame(width: 380)
                Rectangle().fill(Palette.hairline).frame(width: 1)
                NavigationStack {
                    if let selected {
                        ReaderView(summary: selected, store: store) { app.signOut(revoke: false) }
                            .id(selected.id)
                    } else {
                        StateMessage(title: "选一篇开始读", detail: "左边是今天的内容。")
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                            .background(Palette.card)
                    }
                }
            case .scenes:
                ScenesHome(store: store, selectedID: selectedScene?.id, autoOpenFirst: true, onSignedOut: { app.signOut(revoke: false) }) {
                    selectedScene = $0
                }
                .frame(width: 380)
                Rectangle().fill(Palette.hairline).frame(width: 1)
                NavigationStack {
                    if let selectedScene {
                        SceneView(summary: selectedScene, store: store) { app.signOut(revoke: false) }
                    } else {
                        StateMessage(title: "选一个项目", detail: "左边是按栏目分好的实战项目。")
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                            .background(Palette.ivory)
                    }
                }
                .id(selectedScene?.id)
            case .review:
                ReviewHome()
            case .me:
                NavigationStack {
                    MeView()
                        .navigationDestination(for: MeRoute.self) { $0.destination }
                }
            }
        }
        .frame(minWidth: 980, minHeight: 600)
        .background(Palette.ivory)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                SourceDot(size: 24)
                Text("日拱").font(.serif(20))
            }
            .padding(.horizontal, 10)
            VStack(spacing: 2) {
                ForEach(Section.allCases) { item in
                    let on = item == section
                    Button { section = item } label: {
                        HStack(spacing: 8) {
                            Image(systemName: item.symbol).frame(width: 18)
                            Text(item.title)
                            Spacer()
                            if item == .review, let due = app.learning?.snapshot.dueCount, due > 0 {
                                Text("\(due)")
                                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(Palette.clayText)
                            }
                        }
                        .font(.system(size: 14, weight: on ? .semibold : .regular))
                        .foregroundStyle(Palette.ink)
                        .padding(.horizontal, 10)
                        .frame(height: 34)
                        .background(on ? Color(hex: 0xE7E4DA) : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 20)
        .frame(maxHeight: .infinity)
        .background(Palette.sidebar)
    }
}

#endif

/// 只在开发构建里生效的开关，用来自动化截图。
@MainActor
enum DebugHooks {
    #if DEBUG
    /// 离屏渲染时用：指定下一个建出来的主界面停在哪个栏目。
    static var sectionOverride: Section?
    #endif
    /// DA_SECTION=me 之类：启动后直接停在某个栏目。
    static var initialSection: Section {
        #if DEBUG
        if let sectionOverride { return sectionOverride }
        return Section(rawValue: ProcessInfo.processInfo.environment["DA_SECTION"] ?? "") ?? .daily
        #else
        .daily
        #endif
    }

    /// 多久问一次有没有新内容（秒）。DA_CHECK_SECONDS 可以调短，方便测试。
    static var checkInterval: Double {
        #if DEBUG
        if let text = ProcessInfo.processInfo.environment["DA_CHECK_SECONDS"], let value = Double(text), value >= 1 { return value }
        #endif
        return 15 * 60
    }

    /// DA_EXPAND_ASKS=1：正文里的提问全部展开显示（离屏截图时没法去点）。
    static var expandAsks: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["DA_EXPAND_ASKS"] == "1"
        #else
        false
        #endif
    }

    static var openFirstArticle: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["DA_OPEN_FIRST_ARTICLE"] == "1"
        #else
        false
        #endif
    }
}
