import Foundation

/// 同步接口里的一条记录。`data` 是这条记录的 JSON 对象。
public struct WireChange: Sendable, Equatable {
    public var kind: String
    public var id: String
    public var updatedAt: Date
    public var deleted: Bool
    public var data: Data

    public init(kind: String, id: String, updatedAt: Date, deleted: Bool, data: Data) {
        self.kind = kind
        self.id = id
        self.updatedAt = updatedAt
        self.deleted = deleted
        self.data = data
    }
}

/// 一次同步的结果。
public struct SyncResult: Sendable {
    public var cursor: Int64
    public var more: Bool
    public var changes: [WireChange]

    public init(cursor: Int64, more: Bool, changes: [WireChange]) {
        self.cursor = cursor
        self.more = more
        self.changes = changes
    }
}

/// 同步的对端。真实实现是 APIClient，测试里用假的服务端。
public protocol SyncRemote: Sendable {
    func sync(since: Int64, changes: [WireChange]) async throws -> SyncResult
}

protocol SyncValue: Codable, Sendable, Identifiable where ID == String {
    static var syncKind: String { get }
}

extension MemoryItem: SyncValue { static let syncKind = "item" }
extension ReviewLog: SyncValue { static let syncKind = "log" }
extension ProgressMark: SyncValue { static let syncKind = "progress" }
extension Activity: SyncValue { static let syncKind = "activity" }
extension AskThread: SyncValue { static let syncKind = "ask" }

/// 本地的一行：值 + 同步需要的状态。
struct Stored<Value: SyncValue>: Codable, Sendable {
    var value: Value
    var updatedAt: Date
    var deleted = false
    /// 本地改过、还没传到服务端。
    var dirty = true
}

/// 一类记录的本地表。
struct Table<Value: SyncValue>: Sendable {
    var rows: [String: Stored<Value>] = [:]

    init(_ stored: [Stored<Value>] = []) {
        for row in stored { rows[row.value.id] = row }
    }

    var live: [Value] { rows.values.lazy.filter { !$0.deleted }.map(\.value) }

    func get(_ id: String) -> Value? {
        guard let row = rows[id], !row.deleted else { return nil }
        return row.value
    }

    mutating func put(_ value: Value, at time: Date) {
        rows[value.id] = Stored(value: value, updatedAt: time)
    }

    mutating func remove(_ id: String, at time: Date) {
        guard var row = rows[id], !row.deleted else { return }
        row.deleted = true
        row.dirty = true
        row.updatedAt = time
        rows[id] = row
    }

    func outgoing(limit: Int) throws -> [WireChange] {
        try rows.values.lazy.filter(\.dirty).prefix(limit).map { row in
            WireChange(
                kind: Value.syncKind, id: row.value.id, updatedAt: row.updatedAt, deleted: row.deleted,
                data: row.deleted ? Data("{}".utf8) : try ServerJSON.encode(row.value))
        }
    }

    /// 上传成功后调用。上传期间又被改过的行（更新时间变了）保持待上传。
    mutating func markClean(_ sent: [WireChange]) {
        for change in sent where change.kind == Value.syncKind {
            if var row = rows[change.id], row.updatedAt == change.updatedAt {
                row.dirty = false
                rows[change.id] = row
            }
        }
    }

    /// 应用服务端下发的一条。返回本地内容有没有变。
    mutating func apply(_ change: WireChange) -> Bool {
        if let local = rows[change.id] {
            // 本地有没传上去的、而且不比它旧的改动：保留本地的。
            if local.dirty, local.updatedAt >= change.updatedAt { return false }
            if local.updatedAt == change.updatedAt, local.deleted == change.deleted { return false }
        }
        if change.deleted {
            guard var local = rows[change.id] else { return false }
            let wasLive = !local.deleted
            local.deleted = true
            local.dirty = false
            local.updatedAt = change.updatedAt
            rows[change.id] = local
            return wasLive
        }
        guard let value = try? ServerJSON.decode(Value.self, from: change.data), value.id == change.id else {
            return false // 看不懂的记录（可能来自更新的版本）先跳过
        }
        rows[change.id] = Stored(value: value, updatedAt: change.updatedAt, deleted: false, dirty: false)
        return true
    }

    var pending: Int { rows.values.reduce(0) { $0 + ($1.dirty ? 1 : 0) } }
}

/// 界面用的只读快照。
public struct LearningSnapshot: Sendable, Equatable {
    /// 记忆本里的全部条目，新加的在前。
    public var items: [MemoryItem] = []
    /// 已加入的单词在正文里的各种写法（小写），用来画下划线。
    public var savedForms: Set<String> = []
    /// 已加入条目的键（见 `MemoryItem.key`）。
    public var savedKeys: Set<String> = []
    /// 已完成的进度目标。
    public var done: Set<String> = []
    public var activities: [Activity] = []
    /// 划词提问，按所在的段落分组，每组里先问的在前。
    public var asks: [String: [AskThread]] = [:]
    /// 今天待复盘的条数。
    public var dueCount = 0
    /// 还没传到服务端的改动数。
    public var pending = 0

    public init() {}

    public func isSaved(_ type: MemoryItem.Kind, _ text: String) -> Bool {
        savedKeys.contains(MemoryItem.key(type: type, text: text))
    }
}

/// 用户学习数据的本地存储：离线可用，改动排队，联网后和服务端同步。
///
/// 数据量很小（几千条），整个存成一个 JSON 文件，每次改动后原子写入。
public actor LearningStore {
    private struct Persisted: Codable {
        var cursor: Int64 = 0
        var items: [Stored<MemoryItem>] = []
        var logs: [Stored<ReviewLog>] = []
        var progress: [Stored<ProgressMark>] = []
        var activities: [Stored<Activity>] = []
        /// 旧版本存的文件里没有这一项。
        var asks: [Stored<AskThread>]?
    }

    private var cursor: Int64 = 0
    private var items = Table<MemoryItem>()
    private var logs = Table<ReviewLog>()
    private var progress = Table<ProgressMark>()
    private var activities = Table<Activity>()
    private var asks = Table<AskThread>()

    private let fileURL: URL?
    private let clock: @Sendable () -> Date
    private let calendar: Calendar
    private var syncing = false
    /// 服务端拒收提问串（旧版服务端不认识这种记录）。这次运行期间先不传它们，别的照常同步。
    private var asksHeldBack = false

    /// `fileURL` 为 nil 时只存在内存里（测试用）。
    public init(fileURL: URL?, calendar: Calendar = .current, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.fileURL = fileURL
        self.calendar = calendar
        self.clock = clock
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           let saved = try? ServerJSON.decode(Persisted.self, from: data) {
            cursor = saved.cursor
            items = Table(saved.items)
            logs = Table(saved.logs)
            progress = Table(saved.progress)
            activities = Table(saved.activities)
            asks = Table(saved.asks ?? [])
        }
    }

    public static func fileURL(userID: String) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let safe = userID.filter { $0.isLetter || $0.isNumber || $0 == "-" }
        return base.appendingPathComponent("DailyArch/\(safe)/learning.json")
    }

    private func now() -> Date { roundedToMillis(clock()) }

    private func save() {
        guard let fileURL else { return }
        let state = Persisted(
            cursor: cursor, items: Array(items.rows.values), logs: Array(logs.rows.values),
            progress: Array(progress.rows.values), activities: Array(activities.rows.values),
            asks: Array(asks.rows.values))
        guard let data = try? ServerJSON.encode(state) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// 清掉本机的全部学习数据（退出这台设备时）。服务端的不受影响。
    public func eraseLocal() {
        cursor = 0
        items = Table()
        logs = Table()
        progress = Table()
        activities = Table()
        asks = Table()
        if let fileURL { try? FileManager.default.removeItem(at: fileURL) }
    }

    // MARK: 读

    public func snapshot() -> LearningSnapshot {
        var snap = LearningSnapshot()
        snap.items = items.live.sorted { ($0.createdAt, $0.id) > ($1.createdAt, $1.id) }
        let time = now()
        for item in snap.items {
            snap.savedKeys.insert(item.key)
            if item.type == .word {
                snap.savedForms.insert(item.text.lowercased())
                for form in item.forms ?? [] { snap.savedForms.insert(form) }
            }
            if SRS.isDue(item.srs, now: time, calendar: calendar) { snap.dueCount += 1 }
        }
        snap.done = Set(progress.live.lazy.filter(\.done).map(\.id))
        snap.activities = activities.live.sorted { ($0.at, $0.id) > ($1.at, $1.id) }
        for thread in asks.live.sorted(by: { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }) {
            snap.asks[thread.segment, default: []].append(thread)
        }
        snap.pending = items.pending + logs.pending + progress.pending + activities.pending + asks.pending
        return snap
    }

    public func item(id: String) -> MemoryItem? { items.get(id) }

    /// 今天该复习的条目，最早到期的在前。
    public func dueItems() -> [MemoryItem] {
        let time = now()
        return items.live.filter { SRS.isDue($0.srs, now: time, calendar: calendar) }
            .sorted { ($0.srs.dueAt, $0.id) < ($1.srs.dueAt, $1.id) }
    }

    /// 还没复习过、也还没到期的新条目。想提前过一遍时用。
    public func newItems() -> [MemoryItem] {
        let time = now()
        return items.live.filter { $0.isNew && !SRS.isDue($0.srs, now: time, calendar: calendar) }
            .sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
    }

    public func logs(for itemID: String) -> [ReviewLog] {
        logs.live.filter { $0.itemId == itemID }.sorted { $0.reviewedAt < $1.reviewedAt }
    }

    // MARK: 写

    /// 加入记忆本。已经有同样的一条时不重复加，返回已有的那条。
    @discardableResult
    public func add(_ draft: MemoryItem) -> MemoryItem {
        if let existing = items.live.first(where: { $0.key == draft.key }) { return existing }
        var item = draft
        item.text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
        item.createdAt = now()
        item.srs = SRS.initial(now: item.createdAt)
        items.put(item, at: item.createdAt)
        recordActivity(.item, ref: item.id, title: item.text)
        save()
        return item
    }

    /// 修改一条的内容（释义、笔记、例句……）。复习状态不受影响。
    public func update(_ item: MemoryItem) {
        guard let current = items.get(item.id) else { return }
        var next = item
        next.srs = current.srs
        next.createdAt = current.createdAt
        items.put(next, at: now())
        save()
    }

    public func delete(itemID: String) {
        items.remove(itemID, at: now())
        save()
    }

    /// 记一次复习：更新这一条的记忆状态，并追加一条日志。
    @discardableResult
    public func review(itemID: String, grade: ReviewGrade) -> MemoryItem? {
        guard var item = items.get(itemID) else { return nil }
        let time = now()
        item.srs = SRS.apply(grade, to: item.srs, now: time)
        items.put(item, at: time)
        logs.put(ReviewLog(id: UUID().uuidString.lowercased(), itemId: itemID, grade: grade, reviewedAt: time), at: time)
        save()
        return item
    }

    public func setDone(_ ref: String, _ done: Bool = true) {
        if progress.get(ref)?.done == done { return }
        let time = now()
        progress.put(ProgressMark(id: ref, done: done, at: time), at: time)
        save()
    }

    /// 在足迹里记一笔。同一天同一件事只记一次。
    public func record(_ kind: Activity.Kind, ref: String?, title: String?) {
        recordActivity(kind, ref: ref, title: title)
        save()
    }

    private func recordActivity(_ kind: Activity.Kind, ref: String?, title: String?) {
        let time = now()
        let day = DayString.make(time, calendar: calendar)
        let id = Activity.makeID(day: day, kind: kind, ref: ref)
        guard activities.rows[id] == nil else { return }
        activities.put(Activity(id: id, day: day, kind: kind, ref: ref, title: title, at: time), at: time)
    }

    // MARK: 划词提问

    public func ask(id: String) -> AskThread? { asks.get(id) }

    /// 新建或更新一串提问。
    public func saveAsk(_ thread: AskThread) {
        asks.put(thread, at: now())
        save()
    }

    public func deleteAsk(id: String) {
        asks.remove(id, at: now())
        save()
    }

    // MARK: 同步

    /// 把本地改动传上去，把服务端的改动拿下来。返回本地内容有没有因此变化。
    /// 已经有一次同步在进行时直接返回。
    @discardableResult
    public func sync(with remote: SyncRemote) async throws -> Bool {
        guard !syncing else { return false }
        syncing = true
        defer { syncing = false }

        let batch = 300
        var changed = false
        while true {
            var outgoing: [WireChange] = []
            outgoing += try items.outgoing(limit: batch)
            outgoing += try logs.outgoing(limit: batch - min(batch, outgoing.count))
            outgoing += try progress.outgoing(limit: batch - min(batch, outgoing.count))
            outgoing += try activities.outgoing(limit: batch - min(batch, outgoing.count))
            // 提问串比别的记录大得多，一次少带几条，免得请求体超限
            var askBatch = asksHeldBack ? [] : try asks.outgoing(limit: 10)
            let others = outgoing
            outgoing += askBatch

            var result: SyncResult
            do {
                result = try await remote.sync(since: cursor, changes: outgoing)
            } catch APIError.server(let status, let code, _) where status == 400 && code == "validation_failed" && !askBatch.isEmpty {
                // 旧版服务端不认识「提问」这种记录，会把整批都拒掉。不能让它拖住记忆本和进度：
                // 这次运行期间先不传提问串（它们留在本机，仍然标着没同步），下次启动再试。
                Log.sync.notice("server rejected a batch with \(askBatch.count) asks; holding asks back until next launch")
                asksHeldBack = true
                askBatch = []
                outgoing = others
                result = try await remote.sync(since: cursor, changes: outgoing)
            }
            Log.sync.info("sync sent \(outgoing.count) received \(result.changes.count) cursor \(result.cursor) more \(result.more)")

            items.markClean(outgoing)
            logs.markClean(outgoing)
            progress.markClean(outgoing)
            activities.markClean(outgoing)
            asks.markClean(outgoing)
            for change in result.changes {
                let applied: Bool
                switch change.kind {
                case MemoryItem.syncKind: applied = items.apply(change)
                case ReviewLog.syncKind: applied = logs.apply(change)
                case ProgressMark.syncKind: applied = progress.apply(change)
                case Activity.syncKind: applied = activities.apply(change)
                case AskThread.syncKind: applied = asks.apply(change)
                default: applied = false // 更新的版本加的类型，这一版不认识
                }
                changed = changed || applied
            }
            cursor = result.cursor
            save()
            if !result.more, outgoing.count < batch, askBatch.count < 10 { break }
        }
        return changed
    }
}
