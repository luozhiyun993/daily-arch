import DailyArchKit
import KokoroKit
import SwiftUI

// 「我的」：足迹、账户、同步、设备、Agent 接入、设置、退出。

enum MeRoute: Hashable {
    case footprints, account, devices, agent, askPresets

    @MainActor @ViewBuilder var destination: some View {
        switch self {
        case .footprints: FootprintsView()
        case .account: AccountView()
        case .devices: DevicesView()
        case .agent: AgentView()
        case .askPresets: AskPresetsView()
        }
    }
}

struct MeView: View {
    @Environment(AppModel.self) private var app
    @Environment(LearningModel.self) private var learning
    @AppStorage("userLevel") private var userLevelRaw = CEFR.b1.rawValue
    @AppStorage(Speaker.voiceKey) private var voiceID = KokoroVoice.standard
    @Environment(Speaker.self) private var speaker
    @AppStorage("speechSpeed") private var speed = 1.0
    @AppStorage(Notifier.Keys.newContent) private var notifyContent = false
    @AppStorage(Notifier.Keys.review) private var notifyReview = false
    @AppStorage(Notifier.Keys.reviewMinutes) private var reviewMinutes = Notifier.Keys.defaultReviewMinutes
    @State private var confirmSignOut = false
    @State private var changingServer = false
    @State private var choosingVoice = false
    @State private var notificationsDenied = false
    @State private var syncing = false
    /// 本机缓存占的字节数；还没数出来时是 nil。
    @State private var cacheBytes: Int?
    @State private var clearingCache = false
    @State private var cacheCleared = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("我的").font(.serif(30))

                NavigationLink(value: MeRoute.footprints) { FootprintSummary(activities: learning.snapshot.activities) }
                    .buttonStyle(.plain)

                VStack(spacing: 0) {
                    // 分免费和付费的服务器上才有这一行；自己搭的、不分级的服务器不用提
                    if let account = app.account, account.tiered {
                        link("账户", account.plan.title, .account)
                        line
                    }
                    row("学习数据") {
                        Text(syncStatus)
                            .font(.system(size: 12))
                            .foregroundStyle(learning.syncError == nil ? Palette.secondary : Palette.clayText)
                            .lineLimit(2)
                            .multilineTextAlignment(.trailing)
                        Button(syncing ? "同步中…" : "同步") {
                            Task {
                                syncing = true
                                await learning.syncNow()
                                syncing = false
                            }
                        }
                        .buttonStyle(PillButtonStyle(compact: true))
                        .disabled(syncing)
                    }
                    line
                    link("设备", "关联新设备、移除旧设备", .devices)
                    line
                    link("Agent 接入", "让你的 Agent 推内容进来", .agent)
                }
                .card()

                SourceLabel(text: "设置")
                VStack(spacing: 0) {
                    row("我的等级") {
                        Picker("我的等级", selection: $userLevelRaw) {
                            ForEach(CEFR.allCases, id: \.rawValue) { Text($0.rawValue).tag($0.rawValue) }
                        }
                        .labelsHidden().tint(Palette.ink).fixedSize()
                    }
                    line
                    link("提问预设", "「改我的回答」时可选的要求", .askPresets)
                    line
                    Button { choosingVoice = true } label: {
                        row("朗读音色") {
                            Text(Speaker.label(for: KokoroVoice.named(voiceID) ?? Speaker.voice))
                                .font(.system(size: 13))
                                .foregroundStyle(Palette.secondary)
                                .lineLimit(1)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Palette.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("朗读音色")
                    line
                    row("朗读语速") {
                        Picker("朗读语速", selection: $speed) {
                            Text("慢").tag(0.8)
                            Text("正常").tag(1.0)
                            Text("快").tag(1.2)
                        }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                    }
                    line
                    row("新内容通知") {
                        Toggle("新内容通知", isOn: $notifyContent).labelsHidden().toggleStyle(.switch).tint(Palette.clay)
                    }
                    line
                    row("复盘提醒") {
                        if notifyReview {
                            DatePicker("提醒时间", selection: reminderTime, displayedComponents: .hourAndMinute)
                                .labelsHidden().fixedSize()
                        }
                        Toggle("复盘提醒", isOn: $notifyReview).labelsHidden().toggleStyle(.switch).tint(Palette.clay)
                    }
                    line
                    Button { changingServer = true } label: {
                        row("服务器") {
                            Text(app.credentials?.serverURL.absoluteString ?? "")
                                .font(.mono(12))
                                .foregroundStyle(Palette.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Palette.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("服务器，\(app.credentials?.serverURL.absoluteString ?? "")")
                    .accessibilityIdentifier("服务器")
                    line
                    row("缓存") {
                        Text(cacheStatus)
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.secondary)
                            .lineLimit(1)
                            .accessibilityIdentifier("缓存大小")
                        Button(clearingCache ? "清除中…" : "清除") { clearCache() }
                            .buttonStyle(PillButtonStyle(compact: true))
                            .disabled(clearingCache || cacheBytes == nil)
                            .accessibilityIdentifier("清除缓存")
                    }
                }
                .card()

                Text(settingsHint)
                    .font(.system(size: 12))
                    .foregroundStyle(notificationsDenied ? Palette.clayText : Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Button("退出这台设备") { confirmSignOut = true }
                    .buttonStyle(PillButtonStyle())
                    .confirmationDialog("退出这台设备？", isPresented: $confirmSignOut, titleVisibility: .visible) {
                        Button("退出并清除本机数据", role: .destructive) { app.signOut() }
                        Button("取消", role: .cancel) {}
                    } message: {
                        Text(learning.snapshot.pending > 0
                             ? "有 \(learning.snapshot.pending) 处学习数据还没同步到服务器，退出后会丢失。建议先点「同步」。"
                             : "服务器上的数据不受影响。之后可以用恢复码或关联码重新关联。")
                    }
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, 24)
            .frame(maxWidth: 560, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Palette.ivory)
        .sheet(isPresented: $changingServer) { ServerSheet() }
        .sheet(isPresented: $choosingVoice) { VoiceSheet() }
        .onChange(of: notifyContent) { if notifyContent { askPermission { notifyContent = false } } }
        .onChange(of: notifyReview) {
            if notifyReview { askPermission { notifyReview = false } }
            reschedule()
        }
        .onChange(of: reviewMinutes) { reschedule() }
        .task { notificationsDenied = await !Notifier.ensureAuthorized() }
        // 每次回到这一页都重新数一遍：在别的页面看了内容、听了朗读，缓存就变了
        .task {
            cacheCleared = false
            cacheBytes = await app.cacheSize()
        }
    }

    private var cacheStatus: String {
        guard let cacheBytes else { return "" }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.allowsNonnumericFormatting = false
        let size = formatter.string(fromByteCount: Int64(cacheBytes))
        return cacheCleared ? "已清除 · \(size)" : size
    }

    private func clearCache() {
        clearingCache = true
        Task {
            await app.clearCaches()
            cacheBytes = await app.cacheSize()
            cacheCleared = true
            clearingCache = false
        }
    }

    private var line: some View { Rectangle().fill(Palette.hairline).frame(height: 1) }

    private var syncStatus: String {
        if let error = learning.syncError { return "没同步上：\(error)" }
        if learning.snapshot.pending > 0 { return "\(learning.snapshot.pending) 处改动待同步" }
        if let at = learning.lastSyncedAt { return "已同步 · \(at.formatted(date: .omitted, time: .shortened))" }
        return "还没同步过"
    }

    private var settingsHint: String {
        if notificationsDenied { return "系统设置里关掉了日拱的通知，要先在那里打开。" }
        var hint = "与你的等级相同或高一级的日读，会标上「适合你」。"
        hint += "缓存是下载过的内容和合成好的朗读，清除后再用到时会重新下载、重新合成；记忆本和学习记录不受影响。"
        if let problem = speaker.kokoroProblem {
            hint += "本机的语音模型用不了（\(problem)），朗读暂时用的是系统语音。"
        }
        if notifyContent { hint += "新内容通知靠 App 定时去问服务器，可能晚一会儿才到，一天最多 \(Notifier.dailyCap) 条。" }
        return hint
    }

    private var reminderTime: Binding<Date> {
        Binding {
            Calendar.current.date(byAdding: .minute, value: reviewMinutes, to: Calendar.current.startOfDay(for: Date())) ?? Date()
        } set: { date in
            let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
            reviewMinutes = (parts.hour ?? 20) * 60 + (parts.minute ?? 0)
        }
    }

    private func askPermission(onRefused: @escaping () -> Void) {
        Task {
            if await !Notifier.requestAuthorization() {
                notificationsDenied = true
                onRefused()
            } else {
                notificationsDenied = false
            }
        }
    }

    private func reschedule() {
        let items = learning.snapshot.items
        Task { await Notifier.scheduleReviewReminders(items: items) }
    }

    private func row<Trailing: View>(_ title: String, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 14))
            Spacer(minLength: 12)
            trailing()
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 48)
    }

    private func link(_ title: String, _ detail: String, _ route: MeRoute) -> some View {
        NavigationLink(value: route) {
            HStack(spacing: 8) {
                Text(title).font(.system(size: 14))
                Spacer(minLength: 12)
                Text(detail).font(.system(size: 12)).foregroundStyle(Palette.secondary).lineLimit(1)
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.secondary)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(title)
    }
}

// MARK: - 提问预设

/// 提问卡片「改我的回答」那一档里可以勾选的要求：改名字、改发给 AI 的话、增减，或者恢复成内置的四条。
/// 只存在这台设备上。
struct AskPresetsView: View {
    @AppStorage(AskPreset.storageKey) private var presetData = Data()
    @State private var editing: AskPreset?
    @State private var adding = false
    @State private var confirmReset = false

    private var presets: [AskPreset] { AskPreset.decode(presetData) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("提问预设").font(.serif(26))
                Text("划出一段文字、点「提问」之后，切到「改我的回答」，用英文写下你自己的回答，再勾选下面这些要求，AI 就照着改。")
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.secondary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)

                SourceLabel(text: "要求 · \(presets.count) / \(AskPreset.maxCount)")
                if presets.isEmpty {
                    Text("一条都没有了。加一条，或者恢复默认。")
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.secondary)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(presets.enumerated()), id: \.element.id) { index, preset in
                            if index > 0 { Rectangle().fill(Palette.hairline).frame(height: 1) }
                            Button { editing = preset } label: {
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(preset.title).font(.system(size: 14, weight: .semibold))
                                        Text(preset.prompt)
                                            .font(.system(size: 12))
                                            .foregroundStyle(Palette.secondary)
                                            .lineLimit(2)
                                            .multilineTextAlignment(.leading)
                                    }
                                    Spacer(minLength: 8)
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(Palette.secondary)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                .frame(minHeight: 48)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("preset-\(preset.title)")
                        }
                    }
                    .card()
                }

                HStack(spacing: 8) {
                    Button("加一条") { adding = true }
                        .buttonStyle(PillButtonStyle(primary: true))
                        .disabled(presets.count >= AskPreset.maxCount)
                    Button("恢复默认") { confirmReset = true }
                        .buttonStyle(PillButtonStyle())
                        .disabled(presets == AskPreset.builtIn)
                        .confirmationDialog("恢复成内置的四条？", isPresented: $confirmReset, titleVisibility: .visible) {
                            Button("恢复默认", role: .destructive) { save(AskPreset.builtIn) }
                            Button("取消", role: .cancel) {}
                        } message: {
                            Text("你改过和新加的要求会被换掉。已经问过的不受影响。")
                        }
                }
                if presets.count >= AskPreset.maxCount {
                    Text("最多 \(AskPreset.maxCount) 条。")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.secondary)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, 24)
            .frame(maxWidth: 560, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Palette.ivory)
        .sheet(item: $editing) { preset in
            AskPresetSheet(preset: preset, isNew: false) { changed in
                save(presets.map { $0.id == preset.id ? changed : $0 })
            } onDelete: {
                save(presets.filter { $0.id != preset.id })
            }
        }
        .sheet(isPresented: $adding) {
            AskPresetSheet(preset: AskPreset(title: "", prompt: ""), isNew: true) { created in
                save(presets + [created])
            } onDelete: {}
        }
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Palette.ivory, for: .navigationBar)
        #endif
    }

    private func save(_ next: [AskPreset]) { presetData = AskPreset.encode(next) }
}

/// 改一条要求，或者新加一条。
private struct AskPresetSheet: View {
    let preset: AskPreset
    let isNew: Bool
    let onSave: (AskPreset) -> Void
    let onDelete: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var prompt = ""
    @State private var confirmDelete = false

    private var cleanTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var cleanPrompt: String { prompt.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var problem: String? {
        if cleanTitle.count > AskPreset.maxTitle { return "名字最多 \(AskPreset.maxTitle) 个字，现在 \(cleanTitle.count) 个。" }
        if cleanPrompt.count > AskPreset.maxPrompt { return "说明最多 \(AskPreset.maxPrompt) 个字，现在 \(cleanPrompt.count) 个。" }
        return nil
    }
    private var ready: Bool {
        !cleanTitle.isEmpty && !cleanPrompt.isEmpty && problem == nil
            && (isNew || cleanTitle != preset.title || cleanPrompt != preset.prompt)
    }

    var body: some View {
        SheetScaffold(title: isNew ? "加一条要求" : "修改要求") {
            LabeledField(title: "名字（显示在提问卡片上）", text: $title, prompt: "比如：更正式")
            LabeledField(
                title: "对 AI 说的话", text: $prompt, prompt: "比如：改成适合写在邮件里的正式说法。", multiline: true)
            Text("写清楚要它对你写的那段英文做什么。回答的格式（改好的句子单独一行、逐条说明）App 会自动加上。")
                .font(.system(size: 12))
                .foregroundStyle(Palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let problem {
                Text(problem).font(.system(size: 12)).foregroundStyle(Palette.clayText)
            }
            Button("保存") {
                onSave(AskPreset(id: preset.id, title: cleanTitle, prompt: cleanPrompt))
                dismiss()
            }
            .buttonStyle(WideButtonStyle(primary: true))
            .disabled(!ready)
            if !isNew {
                Button("删除这一条") { confirmDelete = true }
                    .buttonStyle(WideButtonStyle())
                    .confirmationDialog("删除「\(preset.title)」？", isPresented: $confirmDelete, titleVisibility: .visible) {
                        Button("删除", role: .destructive) {
                            onDelete()
                            dismiss()
                        }
                        Button("取消", role: .cancel) {}
                    }
            }
        }
        .onAppear {
            title = preset.title
            prompt = preset.prompt
        }
    }
}

// MARK: - 足迹

/// 一天做了什么，汇总成几个数。
private struct DayTally {
    var articles = 0, sections = 0, reviews = 0, items = 0, briefs = 0

    init(_ activities: [Activity]) {
        for activity in activities {
            switch activity.kind {
            case .article: articles += 1
            case .section: sections += 1
            case .review: reviews += 1
            case .item: items += 1
            case .brief: briefs += 1
            }
        }
    }

    var parts: [String] {
        var out: [String] = []
        if articles > 0 { out.append("读完 \(articles) 篇") }
        if sections > 0 { out.append("学完 \(sections) 节") }
        if reviews > 0 { out.append("复盘 \(reviews) 次") }
        if items > 0 { out.append("新记 \(items) 条") }
        return out
    }
}

/// 「我的」页顶部的足迹卡片：最近 7 天，哪天来过。
private struct FootprintSummary: View {
    let activities: [Activity]

    var body: some View {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let days = (0..<7).reversed().compactMap { calendar.date(byAdding: .day, value: -$0, to: today) }
        let active = Set(activities.map(\.day))
        let month = DayString.make(Date()).prefix(7)
        let monthDays = Set(activities.filter { $0.day.hasPrefix(month) }.map(\.day)).count
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(monthDays > 0 ? "这个月来了 \(monthDays) 天" : "这个月还没有足迹").font(.serif(20))
                    HStack(spacing: 6) {
                        ForEach(days, id: \.self) { day in
                            let on = active.contains(DayString.make(day))
                            VStack(spacing: 4) {
                                Circle()
                                    .fill(on ? Palette.clay : Palette.bubble)
                                    .frame(width: 18, height: 18)
                                Text(Self.weekday(day)).font(.system(size: 10)).foregroundStyle(Palette.secondary)
                            }
                        }
                    }
                    .padding(.top, 4)
                    .accessibilityHidden(true)
                }
                Spacer(minLength: 8)
                FaceView(size: 44, mood: active.contains(DayString.make(today)) ? .happy : .idle)
            }
            .padding(14)
            Rectangle().fill(Palette.hairline).frame(height: 1)
            HStack {
                Text("足迹").font(.system(size: 13))
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.secondary)
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
        }
        .card()
        .contentShape(RoundedRectangle(cornerRadius: Metrics.cardRadius))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("足迹")
    }

    static func weekday(_ date: Date) -> String {
        ["日", "一", "二", "三", "四", "五", "六"][Calendar.current.component(.weekday, from: date) - 1]
    }
}

/// 足迹：按月的日历，哪天学了什么。只是回看，不催。
struct FootprintsView: View {
    @Environment(LearningModel.self) private var learning
    @State private var month = Calendar.current.dateInterval(of: .month, for: Date())?.start ?? Date()
    @State private var selectedDay = DayString.make(Date())

    private var calendar: Calendar {
        var calendar = Calendar.current
        calendar.firstWeekday = 2 // 周一开头
        return calendar
    }

    var body: some View {
        let byDay = Dictionary(grouping: learning.snapshot.activities, by: \.day)
        let prefix = String(DayString.make(month).prefix(7))
        let monthActivities = learning.snapshot.activities.filter { $0.day.hasPrefix(prefix) }
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("足迹").font(.serif(30))
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(Self.monthTitle(month)).font(.serif(20))
                        Spacer()
                        Button { shift(-1) } label: { Image(systemName: "chevron.left") }
                            .buttonStyle(PillButtonStyle(square: true, compact: true))
                            .accessibilityLabel("上个月")
                        Button { shift(1) } label: { Image(systemName: "chevron.right") }
                            .buttonStyle(PillButtonStyle(square: true, compact: true))
                            .disabled(isCurrentMonth)
                            .accessibilityLabel("下个月")
                    }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 6) {
                        ForEach(["一", "二", "三", "四", "五", "六", "日"], id: \.self) { name in
                            Text(name).font(.system(size: 11)).foregroundStyle(Palette.secondary)
                        }
                        ForEach(Array(cells.enumerated()), id: \.offset) { _, date in
                            if let date {
                                dayCell(date, count: byDay[DayString.make(date)]?.count ?? 0)
                            } else {
                                Color.clear.frame(height: 36)
                            }
                        }
                    }
                    let tally = DayTally(monthActivities)
                    Text(monthActivities.isEmpty
                         ? "这个月还没有记录。"
                         : (["来了 \(Set(monthActivities.map(\.day)).count) 天"] + tally.parts).joined(separator: " · "))
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.secondary)
                }
                .padding(14)
                .card()

                VStack(alignment: .leading, spacing: 8) {
                    SourceLabel(text: DailyThread.dayTitle(selectedDay))
                    let list = (byDay[selectedDay] ?? []).sorted { $0.at < $1.at }
                    if list.isEmpty {
                        Text("这一天没有记录。").font(.system(size: 13)).foregroundStyle(Palette.secondary)
                    } else {
                        VStack(spacing: 0) {
                            ForEach(Array(list.enumerated()), id: \.element.id) { index, activity in
                                if index > 0 { Rectangle().fill(Palette.hairline).frame(height: 1) }
                                HStack(alignment: .firstTextBaseline, spacing: 10) {
                                    Text(Self.kindTitle(activity.kind))
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(Palette.clayText)
                                        .frame(width: 64, alignment: .leading)
                                    Text(activity.title ?? "")
                                        .font(.system(size: 13))
                                        .lineLimit(2)
                                    Spacer(minLength: 4)
                                    Text(activity.at.formatted(date: .omitted, time: .shortened))
                                        .font(.system(size: 12))
                                        .foregroundStyle(Palette.secondary)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                            }
                        }
                        .card()
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, 24)
            .frame(maxWidth: 560, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Palette.ivory)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Palette.ivory, for: .navigationBar)
        #endif
    }

    private var isCurrentMonth: Bool { calendar.isDate(month, equalTo: Date(), toGranularity: .month) }

    private func shift(_ by: Int) {
        guard let next = calendar.date(byAdding: .month, value: by, to: month), next <= Date() else { return }
        month = next
    }

    /// 这个月的格子，前面补空位让 1 号落在对应的星期上。
    private var cells: [Date?] {
        guard let range = calendar.range(of: .day, in: .month, for: month) else { return [] }
        let leading = (calendar.component(.weekday, from: month) - calendar.firstWeekday + 7) % 7
        return Array(repeating: nil, count: leading) + range.compactMap { calendar.date(byAdding: .day, value: $0 - 1, to: month) }
    }

    private func dayCell(_ date: Date, count: Int) -> some View {
        let day = DayString.make(date)
        let selected = day == selectedDay
        let future = date > Date()
        return Button { selectedDay = day } label: {
            Text("\(calendar.component(.day, from: date))")
                .font(.system(size: 13, weight: count > 0 ? .semibold : .regular).monospacedDigit())
                .foregroundStyle(count > 0 ? Palette.ivory : (future ? Palette.hairline : Palette.ink))
                .frame(width: 34, height: 34)
                .background(count > 0 ? Palette.clay.opacity(count >= 4 ? 1 : 0.72) : .clear, in: Circle())
                .overlay { if selected { Circle().strokeBorder(Palette.ink, lineWidth: 1.5) } }
                .frame(maxWidth: .infinity, minHeight: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(future)
        .accessibilityLabel("\(calendar.component(.day, from: date)) 日" + (count > 0 ? "，\(count) 条记录" : ""))
    }

    static func monthTitle(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy 年 M 月"
        return formatter.string(from: date)
    }

    static func kindTitle(_ kind: Activity.Kind) -> String {
        switch kind {
        case .brief: "一卒"
        case .article: "读完日读"
        case .section: "学完一节"
        case .review: "复盘"
        case .item: "记了一条"
        }
    }
}

// MARK: - 设备

struct DevicesView: View {
    @Environment(AppModel.self) private var app
    @State private var devices: [Device]?
    @State private var message: String?
    @State private var linkCode: LinkCode?
    @State private var recoveryCode: String?
    @State private var removing: Device?
    @State private var confirmReset = false
    @State private var busy = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("设备").font(.serif(30))
                if let message {
                    Text(message).font(.system(size: 13)).foregroundStyle(Palette.clayText)
                }
                if let devices {
                    VStack(spacing: 0) {
                        ForEach(Array(devices.enumerated()), id: \.element.id) { index, device in
                            if index > 0 { Rectangle().fill(Palette.hairline).frame(height: 1) }
                            HStack(spacing: 10) {
                                Image(systemName: device.platform == "macos" ? "laptopcomputer" : "iphone")
                                    .frame(width: 24)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(device.name + (device.current ? "（这台）" : "")).font(.system(size: 14, weight: .medium))
                                    Text(Self.seen(device)).font(.system(size: 12)).foregroundStyle(Palette.secondary)
                                }
                                Spacer(minLength: 8)
                                if !device.current {
                                    Button("移除") { removing = device }
                                        .buttonStyle(PillButtonStyle(compact: true))
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                        }
                    }
                    .card()
                } else if message == nil {
                    HStack { Spacer(); ProgressView(); Spacer() }.padding(.top, 30)
                }

                SourceLabel(text: "关联新设备")
                VStack(alignment: .leading, spacing: 10) {
                    Text("在新设备上打开日拱，选「关联已有数据」，服务器用和这台一样的（\(app.credentials?.serverURL.host() ?? "见「我的」里的服务器")），再填下面的关联码。关联码 10 分钟内有效，只能用一次。")
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let linkCode {
                        SecretRow(value: linkCode.code, name: "关联码")
                        Text("有效到 \(linkCode.expiresAt.formatted(date: .omitted, time: .shortened))")
                            .font(.system(size: 12)).foregroundStyle(Palette.secondary)
                    }
                    Button(linkCode == nil ? "生成关联码" : "重新生成") {
                        run { linkCode = try await $0.createLinkCode() }
                    }
                    .buttonStyle(PillButtonStyle(primary: linkCode == nil))
                    .disabled(busy)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .card()

                SourceLabel(text: "恢复码")
                VStack(alignment: .leading, spacing: 10) {
                    Text("所有设备都丢了的时候，靠恢复码找回数据。重置后旧的恢复码作废。")
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let recoveryCode {
                        SecretRow(value: recoveryCode, name: "恢复码")
                        Text("只显示这一次，请存到安全的地方。").font(.system(size: 12)).foregroundStyle(Palette.clayText)
                    }
                    Button("重置恢复码") { confirmReset = true }
                        .buttonStyle(PillButtonStyle())
                        .disabled(busy)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .card()
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, 24)
            .frame(maxWidth: 560, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Palette.ivory)
        .task { await load() }
        .confirmationDialog("移除「\(removing?.name ?? "")」？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button("移除", role: .destructive) {
                if let device = removing {
                    run {
                        try await $0.removeDevice(id: device.id)
                        await load()
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("那台设备会退出，之后要重新关联才能用。")
        }
        .confirmationDialog("重置恢复码？", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("重置", role: .destructive) { run { recoveryCode = try await $0.resetRecoveryCode() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("旧的恢复码立刻作废。")
        }
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Palette.ivory, for: .navigationBar)
        #endif
    }

    private func load() async {
        guard let client = app.client else { return }
        do {
            devices = try await client.devices()
            message = nil
        } catch APIError.signedOut {
            app.signOut(revoke: false)
        } catch {
            message = (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    private func run(_ work: @escaping (APIClient) async throws -> Void) {
        guard let client = app.client else { return }
        busy = true
        Task {
            do {
                try await work(client)
                message = nil
            } catch APIError.signedOut {
                app.signOut(revoke: false)
            } catch {
                message = (error as? APIError)?.message ?? error.localizedDescription
            }
            busy = false
        }
    }

    static func seen(_ device: Device) -> String {
        let platform = device.platform == "macos" ? "Mac" : "iPhone"
        guard let last = device.lastSeenAt else { return "\(platform) · 还没用过" }
        return "\(platform) · 最近使用 \(relativeText(last))"
    }
}

// MARK: - 账户

/// 这个用户在这台服务器上是免费还是付费账户、受哪些限制、怎么开通付费、以及可以换成自己的服务器。
struct AccountView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("账户").font(.serif(30))
                if let account = app.account {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(account.plan.title)
                                .font(.system(size: 17, weight: .semibold))
                                .accessibilityIdentifier("账户等级")
                            Spacer(minLength: 8)
                            Text(app.credentials?.serverURL.host() ?? "")
                                .font(.mono(12))
                                .foregroundStyle(Palette.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        if account.limits.isEmpty {
                            Text(account.aiConfigured
                                 ? "没有每日推送上限，可以用 AI 提问、改写和选中翻译。"
                                 : "没有每日推送上限。")
                                .font(.system(size: 13))
                                .foregroundStyle(Palette.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text("在这台服务器上，免费账户：")
                                .font(.system(size: 13))
                                .foregroundStyle(Palette.secondary)
                            ForEach(account.limits, id: \.self) { line in
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Text("·").font(.system(size: 13, weight: .bold))
                                    Text(line)
                                        .font(.system(size: 13))
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .card()

                    if account.plan.isFree {
                        SourceLabel(text: "开通付费账户")
                        VStack(alignment: .leading, spacing: 10) {
                            Text("付费账户没有上面这些限制。开通由这台服务器的运营者办理：把下面的用户 ID 发给运营者，开通后马上生效，不用重新登录。")
                                .font(.system(size: 13))
                                .foregroundStyle(Palette.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            SecretRow(value: account.userId, name: "用户 ID")
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .card()

                        SourceLabel(text: "用自己的服务器")
                        Text("服务端是开源的。自己部署一台，能推多少、能不能用 AI 都由你自己定。换过去要先退出这台设备，再在开始页点「换成自己的」填地址；这台服务器上的学习数据不会跟过去。")
                            .font(.system(size: 13))
                            .foregroundStyle(Palette.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        SourceLabel(text: "用户 ID")
                        SecretRow(value: account.userId, name: "用户 ID")
                    }
                } else {
                    HStack { Spacer(); ProgressView(); Spacer() }.padding(.top, 30)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, 24)
            .frame(maxWidth: 560, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Palette.ivory)
        // 运营者刚开通的话，进来这一页就能看到
        .task { await app.refreshAccount() }
        .refreshable { await app.refreshAccount() }
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Palette.ivory, for: .navigationBar)
        #endif
    }
}

/// 一行要抄走的东西（关联码、恢复码、令牌）：等宽显示，可以复制。
struct SecretRow: View {
    let value: String
    let name: String
    @State private var copied = false

    var body: some View {
        HStack(spacing: 8) {
            Text(value)
                .font(.mono(14, weight: .medium))
                .lineLimit(2)
                .minimumScaleFactor(0.6)
                .textSelection(.enabled)
                .accessibilityIdentifier(name)
            Spacer(minLength: 4)
            Button(copied ? "已复制" : "复制") {
                copyToPasteboard(value)
                copied = true
            }
            .buttonStyle(PillButtonStyle(compact: true))
            .accessibilityLabel("复制\(name)")
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .background(Palette.bubble, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - Agent 接入

struct AgentView: View {
    @Environment(AppModel.self) private var app
    @State private var tokens: [AgentToken] = []
    @State private var maxTokens = 5
    @State private var quota: PushQuota?
    @State private var logs: [PushLogEntry] = []
    @State private var loaded = false
    @State private var message: String?
    @State private var name = ""
    @State private var newSecret: String?
    @State private var revoking: AgentToken?
    @State private var busy = false

    private var server: String { app.credentials?.serverURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) ?? "" }

    private var curl: String {
        """
        curl -X POST \(server)/v1/push/brief \\
          -H 'Authorization: Bearer \(newSecret ?? "da_你的令牌")' \\
          -H 'Content-Type: application/json' \\
          -d '{"external_id":"hello-1","text":"A pawn moves one square at a time."}'
        """
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Agent 接入").font(.serif(30))
                Text("给你的 Agent 一个访问令牌，它就能把一卒、日读和实战项目推进来。它推的内容只有你自己看得到。")
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let message {
                    Text(message).font(.system(size: 13)).foregroundStyle(Palette.clayText)
                }

                SourceLabel(text: "访问令牌 · \(tokens.count) / \(maxTokens)")
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(tokens) { token in
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(token.name).font(.system(size: 14, weight: .medium))
                                Text("da_…\(token.hint) · " + (token.lastUsedAt.map { "最近使用 \(relativeText($0))" } ?? "还没用过"))
                                    .font(.system(size: 12)).foregroundStyle(Palette.secondary)
                            }
                            Spacer(minLength: 8)
                            Button("吊销") { revoking = token }
                                .buttonStyle(PillButtonStyle(compact: true))
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        Rectangle().fill(Palette.hairline).frame(height: 1)
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        if let newSecret {
                            SecretRow(value: newSecret, name: "访问令牌")
                            Text("令牌只显示这一次。离开这个页面就看不到了，丢了就吊销重建。")
                                .font(.system(size: 12)).foregroundStyle(Palette.clayText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        HStack(spacing: 8) {
                            LabeledFieldBare(title: "令牌名称", text: $name, prompt: "比如 my agent")
                            Button("新建") { create() }
                                .buttonStyle(PillButtonStyle(primary: true))
                                .disabled(busy || tokens.count >= maxTokens)
                        }
                    }
                    .padding(14)
                }
                .card()

                SourceLabel(text: "怎么用")
                VStack(alignment: .leading, spacing: 10) {
                    Text("推一条试试：")
                        .font(.system(size: 13))
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(verbatim: curl).font(.mono(11)).lineSpacing(3).textSelection(.enabled).fixedSize().padding(12)
                    }
                    .background(Palette.bubble, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    Button("复制命令") { copyToPasteboard(curl) }
                        .buttonStyle(PillButtonStyle(compact: true))
                    Text("完整的格式说明在项目的 skills/daily-arch-push 目录里。把这个目录交给你的 Agent（Claude Code、Hermes 等），再告诉它服务器地址和令牌，它就知道怎么推了。")
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .card()

                if let quota {
                    SourceLabel(text: "今天的配额")
                    VStack(spacing: 0) {
                        // 免费账户：各类内容加在一起的上限
                        if let total = quota.total, total.limit != nil {
                            quotaRow("今天一共（免费账户）", total)
                            Rectangle().fill(Palette.hairline).frame(height: 1)
                        }
                        ForEach(Array(["brief", "article", "scene"].enumerated()), id: \.offset) { index, kind in
                            if let item = quota.quota[kind] {
                                if index > 0 { Rectangle().fill(Palette.hairline).frame(height: 1) }
                                quotaRow(Notifier.kindName(kind), item)
                            }
                        }
                        Rectangle().fill(Palette.hairline).frame(height: 1)
                        quotaRow("个人内容总数", quota.storage)
                    }
                    .card()
                }

                if loaded {
                    SourceLabel(text: "最近的推送")
                    if logs.isEmpty {
                        Text("还没有推送记录。").font(.system(size: 13)).foregroundStyle(Palette.secondary)
                    } else {
                        VStack(spacing: 0) {
                            ForEach(Array(logs.prefix(20).enumerated()), id: \.element.id) { index, log in
                                if index > 0 { Rectangle().fill(Palette.hairline).frame(height: 1) }
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text(Self.statusTitle(log.status))
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(log.status == "rejected" ? Palette.clayText : Palette.fitText)
                                        .frame(width: 44, alignment: .leading)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(Notifier.kindName(log.kind) + (log.externalId.map { " · \($0)" } ?? ""))
                                            .font(.system(size: 13)).lineLimit(1)
                                        if let reason = log.reason, !reason.isEmpty {
                                            Text(reason).font(.system(size: 12)).foregroundStyle(Palette.secondary).lineLimit(2)
                                        }
                                    }
                                    Spacer(minLength: 4)
                                    Text(relativeText(log.createdAt))
                                        .font(.system(size: 12)).foregroundStyle(Palette.secondary)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 9)
                            }
                        }
                        .card()
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, 24)
            .frame(maxWidth: 560, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Palette.ivory)
        .task { await load() }
        .refreshable { await load() }
        .confirmationDialog("吊销「\(revoking?.name ?? "")」？", isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } }), titleVisibility: .visible) {
            Button("吊销", role: .destructive) {
                if let token = revoking {
                    perform {
                        try await $0.revokeToken(id: token.id)
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("用这个令牌的 Agent 立刻不能再推送。它已经推的内容还在。")
        }
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Palette.ivory, for: .navigationBar)
        #endif
    }

    private func quotaRow(_ title: String, _ item: PushQuota.Item) -> some View {
        HStack {
            Text(title).font(.system(size: 14))
            Spacer()
            Text(item.limit.map { "\(item.used) / \($0)" } ?? "\(item.used) · 不限")
                .font(.system(size: 13).monospacedDigit())
                .foregroundStyle(Palette.secondary)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 44)
    }

    static func statusTitle(_ status: String) -> String {
        switch status {
        case "created": "新建"
        case "updated": "更新"
        case "deleted": "删除"
        case "rejected": "拒绝"
        default: status
        }
    }

    private func load() async {
        guard let client = app.client else { return }
        do {
            async let tokenList = client.tokens()
            async let quotaNow = client.quota()
            async let logList = client.pushLogs()
            let result = try await tokenList
            tokens = result.tokens
            maxTokens = result.max
            quota = try await quotaNow
            logs = try await logList
            loaded = true
            message = nil
        } catch APIError.signedOut {
            app.signOut(revoke: false)
        } catch {
            message = (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    private func create() {
        let label = name.trimmingCharacters(in: .whitespaces)
        perform { client in
            let created = try await client.createToken(name: label.isEmpty ? "my agent" : label, scopes: [])
            newSecret = created.secret
            name = ""
        }
    }

    private func perform(_ work: @escaping (APIClient) async throws -> Void) {
        guard let client = app.client else { return }
        busy = true
        Task {
            do {
                try await work(client)
                message = nil
                await load()
            } catch APIError.signedOut {
                app.signOut(revoke: false)
            } catch {
                message = (error as? APIError)?.message ?? error.localizedDescription
            }
            busy = false
        }
    }
}

/// 选朗读的音色。每个都可以先试听。
struct VoiceSheet: View {
    @Environment(Speaker.self) private var speaker
    @AppStorage(Speaker.voiceKey) private var selected = KokoroVoice.standard

    private static let groups: [(title: String, voices: [KokoroVoice])] = [
        ("美音 · 女声", KokoroVoice.all.filter { !$0.british && $0.female }),
        ("美音 · 男声", KokoroVoice.all.filter { !$0.british && !$0.female }),
        ("英音 · 女声", KokoroVoice.all.filter { $0.british && $0.female }),
        ("英音 · 男声", KokoroVoice.all.filter { $0.british && !$0.female }),
    ]

    var body: some View {
        SheetScaffold(title: "朗读音色") {
            Text("声音由 App 自带的模型在这台设备上合成，不用联网。点名字选用，点右边的喇叭先听一听。每组里越靠前的音质越好。")
                .font(.system(size: 13))
                .foregroundStyle(Palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(Self.groups, id: \.title) { group in
                SourceLabel(text: group.title)
                VStack(spacing: 0) {
                    ForEach(Array(group.voices.enumerated()), id: \.element.id) { index, voice in
                        if index > 0 { Rectangle().fill(Palette.hairline).frame(height: 1) }
                        row(voice)
                    }
                }
                .card()
            }
        }
        .onDisappear { if speaker.batch?.hasPrefix(Self.previewPrefix) == true { speaker.stop() } }
    }

    private static let previewPrefix = "voice-preview-"

    private func row(_ voice: KokoroVoice) -> some View {
        let previewID = Self.previewPrefix + voice.id
        let playing = speaker.batch == previewID
        return HStack(spacing: 10) {
            Button { selected = voice.id } label: {
                HStack(spacing: 10) {
                    Image(systemName: selected == voice.id ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 17))
                        .foregroundStyle(selected == voice.id ? Palette.clay : Palette.hairline)
                    Text(voice.name)
                        .font(.system(size: 15, weight: selected == voice.id ? .semibold : .regular))
                    if voice.recommended {
                        Text("推荐")
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.clayText)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Palette.clay.opacity(0.12), in: Capsule())
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("voice-\(voice.id)")
            .accessibilityAddTraits(selected == voice.id ? .isSelected : [])
            Button {
                if playing {
                    speaker.stop()
                } else {
                    let text = "Hi, I'm \(voice.name). Let's read today's English together."
                    speaker.speak([.init(id: previewID, text: text)], batch: previewID, voice: voice)
                }
            } label: {
                Image(systemName: playing ? "stop.fill" : "speaker.wave.2")
            }
            .buttonStyle(PillButtonStyle(square: true, compact: true))
            .accessibilityLabel(playing ? "停止试听" : "试听 \(voice.name)")
            .accessibilityIdentifier("preview-\(voice.id)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}

/// 更换服务器地址。服务端搬家（数据一起搬）之后用，不用退出重新关联。
struct ServerSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var working = false
    @State private var errorMessage: String?

    var body: some View {
        SheetScaffold(title: "服务器地址") {
            Text("服务端连同数据搬到新地址之后，在这里改一下就行，不用重新关联。新服务器不认识这台设备时不会保存。")
                .font(.system(size: 13))
                .foregroundStyle(Palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
            LabeledFieldBare(title: "新的服务器地址", text: $text, prompt: "https://")
                .font(.mono(13))
                #if os(iOS)
                .keyboardType(.URL)
                #endif
                .onSubmit(save)
            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.clayText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button(working ? "正在连接…" : "保存", action: save)
                .buttonStyle(PillButtonStyle(primary: true))
                .disabled(working || text.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .onAppear { text = app.credentials?.serverURL.absoluteString ?? "" }
    }

    private func save() {
        guard !working else { return }
        let url: URL
        switch ServerAddress.parse(text) {
        case .success(let parsed): url = parsed
        case .failure(.insecure):
            errorMessage = "公网上的服务器要用 https 开头的地址。"
            return
        case .failure(.malformed):
            errorMessage = "地址看起来不对，例如 https://example.com:8444"
            return
        }
        if url == app.credentials?.serverURL {
            dismiss()
            return
        }
        working = true
        errorMessage = nil
        Task {
            do {
                try await app.changeServer(to: url)
                dismiss()
            } catch APIError.signedOut {
                errorMessage = "这个服务器不认识这台设备。数据搬过去了吗？"
            } catch {
                errorMessage = (error as? APIError)?.message ?? error.localizedDescription
            }
            working = false
        }
    }
}

/// 不带标题的输入框（标题只给读屏用）。
struct LabeledFieldBare: View {
    let title: String
    @Binding var text: String
    var prompt = ""

    var body: some View {
        TextField(title, text: $text, prompt: Text(prompt))
            .textFieldStyle(.plain)
            .font(.system(size: 14))
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.never)
            #endif
            .padding(.horizontal, 12)
            .frame(height: Metrics.pillHeight)
            .background(Palette.ivory, in: Capsule())
            .overlay { Capsule().strokeBorder(Palette.hairline) }
            .accessibilityLabel(title)
            .accessibilityIdentifier(title)
    }
}
