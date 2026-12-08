import DailyArchKit
import SwiftUI

// 「实战」：按场景组织的学习项目。栏目 → 项目 → 节 → 内容块。

@MainActor
@Observable
final class ScenesModel {
    private let store: ContentStore
    private let onSignedOut: () -> Void
    private(set) var tracks: [Track]?
    private(set) var errorMessage: String?

    init(store: ContentStore, onSignedOut: @escaping () -> Void) {
        self.store = store
        self.onSignedOut = onSignedOut
    }

    func load() async {
        if tracks == nil { tracks = await store.cachedTracks() }
        do {
            tracks = try await store.fetchTracks()
            errorMessage = nil
        } catch APIError.signedOut {
            onSignedOut()
        } catch {
            errorMessage = (error as? APIError)?.message ?? error.localizedDescription
        }
    }
}

/// 项目列表，按栏目分组。
struct ScenesHome: View {
    @State private var model: ScenesModel
    var selectedID: String?
    /// 加载出来后自动打开第一个项目（macOS 的右栏不留空）。
    var autoOpenFirst = false
    let onOpen: (SceneSummary) -> Void

    @AppStorage("userLevel") private var userLevelRaw = CEFR.b1.rawValue
    @Environment(LearningModel.self) private var learning
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase

    init(store: ContentStore, selectedID: String? = nil, autoOpenFirst: Bool = false,
         onSignedOut: @escaping () -> Void, onOpen: @escaping (SceneSummary) -> Void) {
        _model = State(initialValue: ScenesModel(store: store, onSignedOut: onSignedOut))
        self.selectedID = selectedID
        self.autoOpenFirst = autoOpenFirst
        self.onOpen = onOpen
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .bottom) {
                    Text("实战").font(.serif(30))
                    Spacer()
                    AddToNotebookButton()
                }
                if let message = model.errorMessage, model.tracks != nil {
                    Text("离线中，显示的是上次的内容。\(message)")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.secondary)
                }
                if let tracks = model.tracks, !tracks.isEmpty {
                    ForEach(tracks) { track in
                        VStack(alignment: .leading, spacing: 8) {
                            SourceLabel(text: "\(track.title) · \(track.scenes.count) 个项目")
                            ForEach(track.scenes) { scene in
                                Button { onOpen(scene) } label: {
                                    SceneCard(scene: scene, userLevel: CEFR(rawValue: userLevelRaw) ?? .b1,
                                              done: doneCount(scene), selected: scene.id == selectedID)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                } else if model.tracks != nil {
                    StateMessage(title: "还没有实战项目", detail: "项目由 Agent 推送。把一个主题交给 Agent，它会拆成几节推上来。")
                } else if let message = model.errorMessage {
                    StateMessage(title: "没能拿到内容", detail: message, actionTitle: "再试一次") {
                        Task { await model.load() }
                    }
                } else {
                    HStack { Spacer(); ProgressView(); Spacer() }.padding(.top, 60)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Palette.ivory)
        .refreshable { await model.load() }
        .task { await model.load() }
        .onChange(of: scenePhase) {
            if scenePhase == .active { Task { await model.load() } }
        }
        .onChange(of: app.arrivals) { Task { await model.load() } }
        .onChange(of: model.tracks) {
            if autoOpenFirst, selectedID == nil, let first = model.tracks?.first?.scenes.first {
                onOpen(first)
            }
        }
    }

    private func doneCount(_ scene: SceneSummary) -> Int {
        (scene.sectionKeys ?? []).filter { learning.snapshot.done.contains("scene:\(scene.id)#\($0)") }.count
    }
}

private struct SceneCard: View {
    let scene: SceneSummary
    let userLevel: CEFR
    let done: Int
    let selected: Bool

    var body: some View {
        let total = scene.sectionKeys?.count ?? 0
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    LevelTag(level: scene.level, fits: CEFR(rawValue: scene.level)?.fits(userLevel: userLevel) ?? false)
                    if scene.mine {
                        Text("我的 Agent")
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.secondary)
                    }
                }
                Text(scene.title)
                    .font(.serif(19))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Text(scene.titleZh)
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity, alignment: .leading)

            if total > 0, done > 0 {
                ProgressBar(fraction: Double(done) / Double(total))
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)
            }
            Rectangle().fill(Palette.hairline).frame(height: 1)
            HStack {
                Text(footer(total))
                    .font(.system(size: 13))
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

    private func footer(_ total: Int) -> String {
        var parts: [String] = []
        if let minutes = scene.minutes { parts.append("约 \(minutes) 分钟") }
        parts.append(done == total && total > 0 ? "\(total) 节 · 已学完" : (done > 0 ? "学了 \(done) / \(total) 节" : "\(total) 节"))
        return parts.joined(separator: " · ")
    }
}

/// 导航到某一节。
struct SectionRoute: Hashable {
    let sceneID: String
    let key: String
}

@MainActor
@Observable
final class SceneModel {
    private let store: ContentStore
    private let id: String
    private let onSignedOut: () -> Void
    private(set) var scene: LearningScene?
    private(set) var errorMessage: String?

    init(store: ContentStore, id: String, onSignedOut: @escaping () -> Void) {
        self.store = store
        self.id = id
        self.onSignedOut = onSignedOut
    }

    func load() async {
        if scene == nil { scene = await store.cachedScene(id: id) }
        do {
            scene = try await store.fetchScene(id: id)
            errorMessage = nil
        } catch APIError.signedOut {
            onSignedOut()
        } catch {
            errorMessage = (error as? APIError)?.message ?? error.localizedDescription
        }
    }
}

/// 项目页：每一节一张卡片。
struct SceneView: View {
    let summary: SceneSummary
    @State private var model: SceneModel
    @AppStorage("userLevel") private var userLevelRaw = CEFR.b1.rawValue
    @Environment(LearningModel.self) private var learning

    init(summary: SceneSummary, store: ContentStore, onSignedOut: @escaping () -> Void) {
        self.summary = summary
        _model = State(initialValue: SceneModel(store: store, id: summary.id, onSignedOut: onSignedOut))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text(summary.track.title)
                        LevelTag(level: summary.level, fits: CEFR(rawValue: summary.level)?.fits(userLevel: CEFR(rawValue: userLevelRaw) ?? .b1) ?? false)
                        if summary.mine { Text("我的 Agent") }
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.secondary)
                    Text(summary.title)
                        .font(.serif(28))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(summary.titleZh)
                        .font(.system(size: 14))
                        .foregroundStyle(Palette.secondary)
                    Text(summary.summary)
                        .font(.system(size: 14))
                        .lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let scene = model.scene {
                    let done = scene.sections.filter { learning.snapshot.done.contains(scene.ref(section: $0)) }.count
                    HStack(spacing: 10) {
                        ProgressBar(fraction: scene.sections.isEmpty ? 0 : Double(done) / Double(scene.sections.count))
                        Text("\(done) / \(scene.sections.count) 节")
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(Palette.secondary)
                    }
                    ForEach(Array(scene.sections.enumerated()), id: \.element.key) { index, section in
                        NavigationLink(value: SectionRoute(sceneID: scene.id, key: section.key)) {
                            SectionCard(index: index + 1, section: section, done: learning.snapshot.done.contains(scene.ref(section: section)))
                        }
                        .buttonStyle(.plain)
                    }
                } else if let message = model.errorMessage {
                    StateMessage(title: "没能打开这个项目", detail: message, actionTitle: "再试一次") {
                        Task { await model.load() }
                    }
                } else {
                    HStack { Spacer(); ProgressView(); Spacer() }.padding(.top, 40)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, 32)
            .frame(maxWidth: 680, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(Palette.ivory)
        .task { await model.load() }
        .navigationDestination(for: SectionRoute.self) { route in
            if let scene = model.scene, let section = scene.sections.first(where: { $0.key == route.key }) {
                SectionView(scene: scene, section: section)
            }
        }
        .addToNotebookToolbar(source: TextOrigin(ref: "scene:\(summary.id)", title: summary.title))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Palette.ivory, for: .navigationBar)
        #endif
    }
}

/// 图标名（推送方从固定的 20 个里选）对应的系统图标。
enum SceneIcon {
    private static let symbols: [String: String] = [
        "book": "book", "chat": "bubble.left.and.bubble.right", "question": "questionmark.circle",
        "blocks": "square.stack.3d.up", "magnifier": "magnifyingglass", "mic": "mic", "target": "scope",
        "list": "list.bullet", "chart": "chart.bar", "code": "chevron.left.forwardslash.chevron.right",
        "lightbulb": "lightbulb", "flag": "flag", "star": "star", "plane": "airplane", "ticket": "ticket",
        "suitcase": "suitcase", "hotel": "bed.double", "food": "fork.knife", "map": "map", "briefcase": "briefcase",
    ]

    static func symbol(_ name: String?) -> String { symbols[name ?? ""] ?? "circle.grid.2x2" }
}

private struct SectionCard: View {
    let index: Int
    let section: SceneSection
    let done: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: SceneIcon.symbol(section.icon))
                    .font(.system(size: 16))
                    .frame(width: 36, height: 36)
                    .background(Palette.bubble, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(section.title)
                        .font(.serif(18))
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    if let subtitle = section.subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 13))
                            .foregroundStyle(Palette.secondary)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 4)
                if done {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(Palette.clay)
                        .accessibilityLabel("已学完")
                }
            }
            .padding(14)
            Rectangle().fill(Palette.hairline).frame(height: 1)
            HStack {
                Text(([section.minutes.map { "\($0) 分钟" }, section.contentSummary] as [String?]).compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 13))
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Palette.secondary)
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
        }
        .card()
        .contentShape(RoundedRectangle(cornerRadius: Metrics.cardRadius))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("第 \(index) 节 \(section.title)\(done ? "，已学完" : "")")
    }
}

/// 一节：内容块按顺序排下来，最后由用户自己确认「学完了」。
struct SectionView: View {
    let scene: LearningScene
    let section: SceneSection

    @Environment(LearningModel.self) private var learning
    @Environment(Speaker.self) private var speaker
    @Environment(\.dismiss) private var dismiss
    @State private var celebrating = false

    private var ref: String { scene.ref(section: section) }
    private var origin: TextOrigin { TextOrigin(ref: ref, title: "\(scene.title) · \(section.title)") }

    var body: some View {
        let done = learning.snapshot.done.contains(ref)
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(scene.title)
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.secondary)
                    Text(section.title)
                        .font(.serif(26))
                        .fixedSize(horizontal: false, vertical: true)
                    if let subtitle = section.subtitle, !subtitle.isEmpty {
                        Text(subtitle).font(.system(size: 14)).foregroundStyle(Palette.secondary)
                    }
                }
                ForEach(Array(section.blocks.enumerated()), id: \.offset) { index, block in
                    BlockView(block: block, id: "\(ref)#\(index)", origin: origin)
                }
                Button {
                    Task {
                        if done {
                            await learning.setDone(ref, false)
                        } else {
                            await learning.setDone(ref)
                            await learning.record(.section, ref: ref, title: "\(scene.title) · \(section.title)")
                            celebrating = true
                        }
                    }
                } label: {
                    Label(done ? "已学完（点一下取消）" : "这一节学完了", systemImage: done ? "checkmark.circle.fill" : "checkmark")
                }
                .buttonStyle(WideButtonStyle(primary: !done))
                .padding(.top, 6)
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, 32)
            .frame(maxWidth: 680, alignment: .leading)
            .wordPopoverHost()
            .frame(maxWidth: .infinity)
        }
        .background(Palette.ivory)
        .onDisappear { speaker.stop() }
        .overlay {
            if celebrating {
                SectionDone(
                    title: section.title,
                    done: scene.sections.filter { learning.snapshot.done.contains(scene.ref(section: $0)) }.count,
                    total: scene.sections.count
                ) {
                    celebrating = false
                    dismiss()
                }
            }
        }
        .animation(.easeOut(duration: 0.2), value: celebrating)
        .addToNotebookToolbar(source: origin)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Palette.ivory, for: .navigationBar)
        #endif
    }
}

/// 学完一节：进度条填满，手绘的勾画出来，笑脸眯眼笑。
private struct SectionDone: View {
    let title: String
    let done: Int
    let total: Int
    let onClose: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var progress = 0.0
    @State private var check = 0.0

    var body: some View {
        ZStack {
            Palette.ivory.opacity(0.96).ignoresSafeArea()
            VStack(spacing: 16) {
                ZStack(alignment: .bottomTrailing) {
                    FaceView(size: 96, mood: .happy)
                    HandDrawnCheck()
                        .trim(from: 0, to: check)
                        .stroke(Palette.ink, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                        .frame(width: 30, height: 26)
                        .padding(6)
                        .background(Palette.card, in: Circle())
                        .overlay { Circle().strokeBorder(Palette.hairline) }
                        .offset(x: 10, y: 0)
                }
                Text("学完了：\(title)")
                    .font(.serif(22))
                    .multilineTextAlignment(.center)
                VStack(spacing: 6) {
                    ProgressBar(fraction: progress).frame(width: 200)
                    Text(done >= total ? "整个项目学完了" : "这个项目学了 \(done) / \(total) 节")
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.secondary)
                }
                Button("继续") { onClose() }
                    .buttonStyle(PillButtonStyle(primary: true))
                    .padding(.top, 4)
            }
            .padding(24)
        }
        .onAppear {
            let target = total == 0 ? 1 : Double(done) / Double(total)
            if reduceMotion {
                progress = target
                check = 1
            } else {
                progress = total == 0 ? 0 : Double(max(0, done - 1)) / Double(total)
                withAnimation(.easeOut(duration: 0.5).delay(0.15)) { progress = target }
                withAnimation(.easeOut(duration: 0.45).delay(0.45)) { check = 1 }
            }
        }
        .accessibilityAddTraits(.isModal)
    }
}

/// 一笔画成的勾，稍微有点歪，像手写的。
struct HandDrawnCheck: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + rect.width * 0.06, y: rect.minY + rect.height * 0.56))
        path.addQuadCurve(
            to: CGPoint(x: rect.minX + rect.width * 0.38, y: rect.minY + rect.height * 0.92),
            control: CGPoint(x: rect.minX + rect.width * 0.22, y: rect.minY + rect.height * 0.66))
        path.addQuadCurve(
            to: CGPoint(x: rect.minX + rect.width * 0.96, y: rect.minY + rect.height * 0.08),
            control: CGPoint(x: rect.minX + rect.width * 0.56, y: rect.minY + rect.height * 0.42))
        return path
    }
}
