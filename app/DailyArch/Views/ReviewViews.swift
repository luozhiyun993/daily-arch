import DailyArchKit
import SwiftUI

// 「复盘」：今天待复习的条目，和记忆本。

/// 一次复习。忘了的条目会在这一轮的末尾再出现一次。
@MainActor
@Observable
final class ReviewSession: Identifiable {
    let id = UUID()
    private(set) var queue: [MemoryItem]
    private(set) var position = 0
    private(set) var total: Int
    private(set) var remembered = 0
    private var retried: Set<String> = []
    var revealed = false

    init(items: [MemoryItem]) {
        queue = items
        total = items.count
    }

    var current: MemoryItem? { position < queue.count ? queue[position] : nil }
    var finished: Bool { position >= queue.count }
    /// 已经给过反馈的不同条目数。
    var doneCount: Int { min(total, Set(queue.prefix(position).map(\.id)).count) }

    func grade(_ grade: ReviewGrade) {
        guard let item = current else { return }
        if grade == .again, !retried.contains(item.id) {
            retried.insert(item.id)
            queue.append(item)
        }
        if grade == .good { remembered += 1 }
        position += 1
        revealed = false
    }
}

struct ReviewHome: View {
    @Environment(LearningModel.self) private var learning
    @State private var filter = MemoryItem.Kind.word
    @State private var query = ""
    @State private var session: ReviewSession?
    @State private var detail: MemoryItem?
    @State private var newCount = 0

    private var shown: [MemoryItem] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        return learning.snapshot.items.filter { item in
            item.type == filter && (needle.isEmpty
                || item.text.lowercased().contains(needle)
                || (item.meaning ?? "").lowercased().contains(needle)
                || (item.note ?? "").lowercased().contains(needle))
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .bottom) {
                    Text("复盘").font(.serif(30))
                    Spacer()
                    AddToNotebookButton()
                }
                dueCard
                notebook
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, 24)
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Palette.ivory)
        .task(id: learning.snapshot.items.count) { newCount = await learning.newItems().count }
        .sheet(item: $detail) { item in ItemDetailSheet(itemID: item.id) }
        #if os(iOS)
        .fullScreenCover(item: $session) { ReviewSessionView(session: $0) }
        #else
        .sheet(item: $session) { ReviewSessionView(session: $0).frame(minWidth: 520, minHeight: 560) }
        #endif
    }

    private var dueCard: some View {
        let due = learning.snapshot.dueCount
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(due > 0 ? "今天待复盘 \(due) 条" : "今天没有要复盘的")
                        .font(.serif(20))
                    Text(dueHint(due))
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                FaceView(size: 44, mood: due == 0 && !learning.snapshot.items.isEmpty ? .happy : .idle)
            }
            .padding(14)
            if due > 0 || newCount > 0 {
                Rectangle().fill(Palette.hairline).frame(height: 1)
                HStack {
                    if due > 0 {
                        Button("开始复盘") { start(early: false) }
                            .buttonStyle(PillButtonStyle(primary: true))
                    } else {
                        Button("先过一遍新加的 \(newCount) 条") { start(early: true) }
                            .buttonStyle(PillButtonStyle())
                    }
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
        .card()
    }

    private func dueHint(_ due: Int) -> String {
        if due > 0 { return "每条给一个反馈：忘了、模糊，或记得。" }
        if learning.snapshot.items.isEmpty { return "在正文里点词或长按句子，就能加进记忆本。" }
        if newCount > 0 { return "新加入的 \(newCount) 条明天开始复习。" }
        return "到期的条目会出现在这里。"
    }

    private func start(early: Bool) {
        Task {
            let items = early ? await learning.newItems() : await learning.dueItems()
            if !items.isEmpty { session = ReviewSession(items: items) }
        }
    }

    private var notebook: some View {
        VStack(alignment: .leading, spacing: 10) {
            SourceLabel(text: "记忆本 · \(learning.snapshot.items.count) 条")
            Picker("类型", selection: $filter) {
                ForEach(MemoryItem.Kind.allCases, id: \.self) { kind in
                    Text("\(kind.title) \(learning.snapshot.items.filter { $0.type == kind }.count)").tag(kind)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Palette.secondary)
                TextField("搜索", text: $query)
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
            }
            .font(.system(size: 14))
            .padding(.horizontal, 12)
            .frame(height: 38)
            .background(Palette.card, in: Capsule())
            .overlay { Capsule().strokeBorder(Palette.hairline) }

            if shown.isEmpty {
                Text(query.isEmpty ? "还没有\(filter.title)。" : "没有找到。")
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.secondary)
                    .padding(.vertical, 12)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { Rectangle().fill(Palette.hairline).frame(height: 1) }
                        Button { detail = item } label: { ItemRow(item: item) }
                            .buttonStyle(.plain)
                    }
                }
                .card()
            }
        }
    }
}

extension MemoryItem.Kind {
    var title: String {
        switch self {
        case .word: "单词"
        case .sentence: "句子"
        case .paragraph: "段落"
        }
    }
}

private struct ItemRow: View {
    let item: MemoryItem

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.text)
                    .font(.mono(item.type == .word ? 15 : 13, weight: item.type == .word ? .medium : .regular))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(item.type == .word ? 1 : 2)
                    .multilineTextAlignment(.leading)
                if let meaning = item.meaning, !meaning.isEmpty {
                    Text(meaning.replacingOccurrences(of: "\n", with: "；"))
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Text(Self.dueLabel(item))
                .font(.system(size: 12))
                .foregroundStyle(SRS.isDue(item.srs, now: Date()) ? Palette.clayText : Palette.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    static func dueLabel(_ item: MemoryItem) -> String {
        let calendar = Calendar.current
        let days = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: Date()), to: calendar.startOfDay(for: item.srs.dueAt)).day ?? 0
        switch days {
        case ...0: return "今天"
        case 1: return "明天"
        default: return "\(days) 天后"
        }
    }
}

/// 复习界面：先看英文回想，再翻开看答案，给一个反馈。
struct ReviewSessionView: View {
    @Bindable var session: ReviewSession
    @Environment(LearningModel.self) private var learning
    @Environment(Speaker.self) private var speaker
    @Environment(\.dismiss) private var dismiss
    @State private var recorded = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button { dismiss() } label: { Image(systemName: "xmark") }
                    .buttonStyle(PillButtonStyle(square: true, compact: true))
                    .accessibilityLabel("结束复盘")
                ProgressBar(fraction: session.total == 0 ? 1 : Double(session.doneCount) / Double(session.total))
                Text("\(session.doneCount) / \(session.total)")
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(Palette.secondary)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)

            if let item = session.current {
                card(item)
            } else {
                finished
            }
        }
        .background(Palette.ivory)
        .foregroundStyle(Palette.ink)
        .onDisappear { speaker.stop() }
    }

    private func card(_ item: MemoryItem) -> some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .top) {
                        Text(item.text)
                            .font(.mono(item.type == .word ? 26 : 17, weight: item.type == .word ? .semibold : .regular))
                            .lineSpacing(6)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        SpeakButton(text: item.text, id: "review-\(item.id)")
                    }
                    if session.revealed {
                        answer(item)
                    }
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .card()
                .padding(.horizontal, 18)
                .padding(.top, 8)
            }
            Group {
                if session.revealed {
                    HStack(spacing: 8) {
                        gradeButton("忘了", .again, item)
                        gradeButton("模糊", .hard, item)
                        gradeButton("记得", .good, item, primary: true)
                    }
                } else {
                    Button("显示答案") { session.revealed = true }
                        .buttonStyle(WideButtonStyle(primary: true))
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
        .id(session.position)
    }

    @ViewBuilder
    private func answer(_ item: MemoryItem) -> some View {
        Rectangle().fill(Palette.hairline).frame(height: 1)
        if let phonetic = item.phonetic, !phonetic.isEmpty {
            Text("/\(phonetic)/").font(.system(size: 14)).foregroundStyle(Palette.secondary)
        }
        if let meaning = item.meaning, !meaning.isEmpty {
            Text(meaning).font(.system(size: 16)).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
        } else {
            Text("这条没有填释义。").font(.system(size: 14)).foregroundStyle(Palette.secondary)
        }
        if let context = item.context, !context.isEmpty, context != item.text {
            labeled("原句", context, mono: true)
        }
        if let example = item.example, !example.isEmpty {
            labeled("例句", example, mono: true)
        }
        if let note = item.note, !note.isEmpty {
            labeled("笔记", note, mono: false)
        }
    }

    private func labeled(_ label: String, _ text: String, mono: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.system(size: 12)).foregroundStyle(Palette.secondary)
            Text(text)
                .font(mono ? .mono(14) : .system(size: 14))
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func gradeButton(_ title: String, _ grade: ReviewGrade, _ item: MemoryItem, primary: Bool = false) -> some View {
        Button(title) {
            speaker.stop()
            Task { await learning.review(item, grade) }
            session.grade(grade)
        }
        .buttonStyle(WideButtonStyle(primary: primary))
    }

    private var finished: some View {
        VStack(spacing: 14) {
            Spacer()
            FaceView(size: 96, mood: .happy)
            Text("这一轮复盘完成了").font(.serif(24))
            Text("\(session.total) 条里记得 \(session.remembered) 条。忘了的会更早再出现。")
                .font(.system(size: 14))
                .foregroundStyle(Palette.secondary)
                .multilineTextAlignment(.center)
            Button("完成") { dismiss() }
                .buttonStyle(PillButtonStyle(primary: true))
                .padding(.top, 6)
            Spacer()
            Spacer()
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity)
        .task {
            guard !recorded else { return }
            recorded = true
            await learning.record(.review, ref: nil, title: "复盘 \(session.total) 条")
        }
    }
}

/// 细的进度条，陶土色。
struct ProgressBar: View {
    var fraction: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.bubble)
                Capsule().fill(Palette.clay)
                    .frame(width: max(0, min(1, fraction)) * geo.size.width)
            }
        }
        .frame(height: 6)
        .animation(.easeOut(duration: 0.35), value: fraction)
        .accessibilityHidden(true)
    }
}

/// 占满一行的大按钮：复习的三个反馈、表单的保存。
struct WideButtonStyle: ButtonStyle {
    var primary = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(primary ? Palette.ivory : Palette.ink)
            .frame(maxWidth: .infinity)
            .frame(height: 48)
            .background(primary ? Palette.ink : Palette.card, in: Capsule())
            .overlay { Capsule().strokeBorder(primary ? Palette.ink : Palette.hairline) }
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.35)
            .contentShape(Capsule())
    }
}

/// 表单里的一个输入框，带标题。
struct LabeledField: View {
    let title: String
    @Binding var text: String
    var prompt = ""
    var mono = false
    var multiline = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 12)).foregroundStyle(Palette.secondary)
            TextField(title, text: $text, prompt: Text(prompt), axis: multiline ? .vertical : .horizontal)
                .textFieldStyle(.plain)
                .labelsHidden()
                .lineLimit(multiline ? 2...8 : 1...1)
                .font(mono ? .mono(15) : .system(size: 15))
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.hairline) }
                .accessibilityLabel(title)
                .accessibilityIdentifier(title)
        }
    }
}

/// 弹出页的统一外框：标题、关闭、可滚动的内容。
struct SheetScaffold<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).font(.serif(22))
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark") }
                    .buttonStyle(PillButtonStyle(square: true, compact: true))
                    .accessibilityLabel("关闭")
            }
            .padding(.horizontal, 18)
            .padding(.top, 18)
            .padding(.bottom, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) { content }
                    .padding(.horizontal, 18)
                    .padding(.bottom, 24)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(Palette.ivory)
        .foregroundStyle(Palette.ink)
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 480)
        #endif
    }
}

/// 「添加到记忆本」的入口：一个加号，点了出手动添加的表单。用在每日、实战、复盘的标题右边。
struct AddToNotebookButton: View {
    @State private var adding = false

    var body: some View {
        Button { adding = true } label: { Image(systemName: "plus") }
            .buttonStyle(PillButtonStyle(square: true))
            .accessibilityLabel("添加到记忆本")
            .accessibilityIdentifier("add-to-notebook")
            .help("添加到记忆本")
            .sheet(isPresented: $adding) { AddItemSheet() }
    }
}

/// 同一个入口放在导航栏里：日读、实战的项目页和一节。表单带着当前这篇内容作为来源。
private struct AddToNotebookToolbar: ViewModifier {
    let source: TextOrigin
    @State private var adding = false

    func body(content: Content) -> some View {
        content
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { adding = true } label: { Image(systemName: "plus") }
                        .accessibilityLabel("添加到记忆本")
                        .accessibilityIdentifier("add-to-notebook")
                        .help("添加到记忆本")
                }
            }
            .sheet(isPresented: $adding) { AddItemSheet(source: source) }
    }
}

extension View {
    func addToNotebookToolbar(source: TextOrigin) -> some View { modifier(AddToNotebookToolbar(source: source)) }
}

/// 手动添加：单词会自动从词典带出音标和释义，可以改。
/// 在一篇日读或实战的一节里打开时带着来源，默认记句子；来源可以去掉。
struct AddItemSheet: View {
    /// 从哪里打开的。复盘、每日和实战的首页不带。
    var source: TextOrigin?

    @Environment(AppModel.self) private var app
    @Environment(LearningModel.self) private var learning
    @Environment(\.dismiss) private var dismiss

    @State private var type: MemoryItem.Kind
    @State private var keepSource = true
    @State private var text = ""
    @State private var meaning = ""
    @State private var phonetic = ""
    @State private var example = ""
    @State private var note = ""
    @State private var forms: [String]?
    @State private var hint: String?
    @State private var lookedUp = ""

    init(source: TextOrigin? = nil) {
        self.source = source
        _type = State(initialValue: source == nil ? .word : .sentence)
    }

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var duplicate: Bool { learning.snapshot.isSaved(type, trimmed) }
    /// 要记下的来源：有标题、用户也没去掉时才算。
    private var keptSource: TextOrigin? {
        guard keepSource, let source, source.title?.isEmpty == false else { return nil }
        return source
    }

    var body: some View {
        SheetScaffold(title: "添加到记忆本") {
            Picker("类型", selection: $type) {
                ForEach(MemoryItem.Kind.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            LabeledField(title: "英文", text: $text, prompt: type == .word ? "一个词或短语" : "要记的英文", mono: true, multiline: type != .word)
            if type == .word {
                HStack {
                    Button("查词典") { Task { await lookUp() } }
                        .buttonStyle(PillButtonStyle(compact: true))
                        .disabled(trimmed.isEmpty)
                    if let hint {
                        Text(hint).font(.system(size: 12)).foregroundStyle(Palette.secondary)
                    }
                }
                LabeledField(title: "音标", text: $phonetic)
            }
            LabeledField(title: type == .word ? "释义" : "中文（可不填）", text: $meaning, multiline: true)
            if type == .word {
                LabeledField(title: "例句（可不填）", text: $example, mono: true, multiline: true)
            }
            LabeledField(title: "笔记（可不填）", text: $note, multiline: true)

            if let kept = keptSource, let title = kept.title {
                HStack(spacing: 10) {
                    Text("来源").font(.system(size: 12)).foregroundStyle(Palette.secondary)
                    Spacer(minLength: 8)
                    HStack(spacing: 2) {
                        Text(title)
                            .font(.system(size: 12))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button { keepSource = false } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(Palette.secondary)
                                .frame(width: 26, height: 26)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("不记来源")
                    }
                    .padding(.leading, 8)
                    .background(Palette.bubble, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("add-source")
            }

            if duplicate {
                Text("记忆本里已经有这一条了。").font(.system(size: 12)).foregroundStyle(Palette.clayText)
            }
            Button("保存") { Task { await save() } }
                .buttonStyle(WideButtonStyle(primary: true))
                .disabled(trimmed.isEmpty || duplicate)
        }
        .onChange(of: type) { hint = nil }
    }

    private func lookUp() async {
        guard let store = app.store, !trimmed.isEmpty else { return }
        hint = "正在查…"
        do {
            let result = try await store.lookup(trimmed)
            guard let entry = result.primary else { return }
            // 手动录入时保留用户输入的写法，只带出音标和释义
            if phonetic.isEmpty || lookedUp != trimmed { phonetic = entry.phonetic ?? "" }
            if meaning.isEmpty || lookedUp != trimmed { meaning = entry.translation.prefix(3).joined(separator: "\n") }
            forms = result.surfaceForms
            lookedUp = trimmed
            hint = entry.word.lowercased() == trimmed.lowercased() ? "已带出，可以修改。" : "按 \(entry.word) 带出，可以修改。"
        } catch {
            hint = (error as? APIError)?.message ?? "没查到，可以自己填。"
            if case APIError.server(_, "not_found", _) = error { hint = "词典里没有，可以自己填。" }
        }
    }

    private func save() async {
        func optional(_ s: String) -> String? {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        if type == .word, lookedUp != trimmed, meaning.isEmpty { await lookUp() }
        await learning.add(MemoryItem(
            type: type, text: trimmed, meaning: optional(meaning), phonetic: type == .word ? optional(phonetic) : nil,
            origin: .manual, sourceRef: keptSource?.ref, sourceTitle: keptSource?.title ?? "自己添加",
            note: optional(note), example: optional(example),
            forms: type == .word ? Array(Set((forms ?? []) + [trimmed.lowercased()])).sorted() : nil,
            createdAt: Date()))
        dismiss()
    }
}

/// 条目详情：比浮窗详细，可以改释义和笔记，可以删除。
struct ItemDetailSheet: View {
    let itemID: String
    @Environment(AppModel.self) private var app
    @Environment(LearningModel.self) private var learning
    @Environment(\.dismiss) private var dismiss

    @State private var meaning = ""
    @State private var note = ""
    @State private var example = ""
    @State private var loaded = false
    @State private var entry: DictEntry?
    @State private var reviews = 0
    @State private var confirmDelete = false

    private var item: MemoryItem? { learning.snapshot.items.first { $0.id == itemID } }

    var body: some View {
        SheetScaffold(title: item?.type.title ?? "条目") {
            if let item {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.text)
                            .font(.mono(item.type == .word ? 24 : 16, weight: item.type == .word ? .semibold : .regular))
                            .lineSpacing(5)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                        if let phonetic = item.phonetic, !phonetic.isEmpty {
                            Text("/\(phonetic)/").font(.system(size: 14)).foregroundStyle(Palette.secondary)
                        }
                    }
                    Spacer(minLength: 8)
                    SpeakButton(text: item.text, id: "detail-\(item.id)")
                }

                LabeledField(title: item.type == .word ? "释义" : "中文", text: $meaning, multiline: true)

                if let entry {
                    if !entry.formList.isEmpty {
                        info("词形变化", entry.formList.map { "\($0.name) \($0.value)" }.joined(separator: " · "))
                    }
                    if entry.translation.count > 3 {
                        info("词典里的完整释义", entry.translation.joined(separator: "\n"))
                    }
                }
                if let context = item.context, !context.isEmpty, context != item.text {
                    info("加入时的原句", context, mono: true)
                }
                if item.type == .word {
                    LabeledField(title: "例句", text: $example, mono: true, multiline: true)
                }
                LabeledField(title: "笔记", text: $note, multiline: true)

                info("来源", item.sourceTitle ?? (item.origin == .manual ? "自己添加" : "正文"))
                info("复习", "已复习 \(reviews) 次 · 下次：\(ItemRow.dueLabel(item)) · 间隔 \(Int(item.srs.interval)) 天")

                Button("保存修改") { Task { await save(item) } }
                    .buttonStyle(WideButtonStyle(primary: true))
                    .disabled(!changed(item))
                Button("从记忆本删除") { confirmDelete = true }
                    .buttonStyle(WideButtonStyle())
                    .confirmationDialog("删除这一条？", isPresented: $confirmDelete, titleVisibility: .visible) {
                        Button("删除", role: .destructive) {
                            Task {
                                await learning.delete(item)
                                dismiss()
                            }
                        }
                        Button("取消", role: .cancel) {}
                    } message: {
                        Text("它的复习记录也不再显示。所有设备上都会删除。")
                    }
            }
        }
        .task {
            guard !loaded, let item else { return }
            loaded = true
            meaning = item.meaning ?? ""
            note = item.note ?? ""
            example = item.example ?? ""
            reviews = await learning.logs(for: item).count
            if item.type == .word, let store = app.store {
                entry = try? await store.lookup(item.text).primary
            }
        }
    }

    private func info(_ label: String, _ text: String, mono: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.system(size: 12)).foregroundStyle(Palette.secondary)
            Text(text)
                .font(mono ? .mono(14) : .system(size: 14))
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }

    private func changed(_ item: MemoryItem) -> Bool {
        meaning != (item.meaning ?? "") || note != (item.note ?? "") || example != (item.example ?? "")
    }

    private func save(_ item: MemoryItem) async {
        func optional(_ s: String) -> String? {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        var next = item
        next.meaning = optional(meaning)
        next.note = optional(note)
        next.example = optional(example)
        await learning.update(next)
        dismiss()
    }
}
