import DailyArchKit
import os
import SwiftUI

/// 学习数据在界面层的入口：持有一份快照给界面看，所有改动都经过它，改完自动同步。
@MainActor
@Observable
final class LearningModel {
    private(set) var snapshot = LearningSnapshot()
    /// 最近一次同步失败的原因；成功后清空。
    private(set) var syncError: String?
    private(set) var lastSyncedAt: Date?
    /// 刚加入记忆本的条目，正文用它来播放下划线划出来的动画。
    private(set) var justAdded: String?

    @ObservationIgnored private let store: LearningStore
    @ObservationIgnored private let remote: SyncRemote
    @ObservationIgnored private let onSignedOut: () -> Void
    @ObservationIgnored private var pendingSync: Task<Void, Never>?
    /// 数据变了（本地改动或同步下来的）之后调用，用来重排提醒、刷新小组件。
    @ObservationIgnored var onChange: ((LearningSnapshot) -> Void)?

    init(store: LearningStore, remote: SyncRemote, onSignedOut: @escaping () -> Void) {
        self.store = store
        self.remote = remote
        self.onSignedOut = onSignedOut
    }

    func refresh() async {
        let fresh = await store.snapshot()
        if fresh != snapshot {
            snapshot = fresh
            onChange?(fresh)
        }
    }

    /// 改动后稍等一下再同步，连续的几次改动合成一次请求。
    private func changed() async {
        await refresh()
        pendingSync?.cancel()
        pendingSync = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            await self?.syncNow()
        }
    }

    func syncNow() async {
        do {
            try await store.sync(with: remote)
            syncError = nil
            lastSyncedAt = Date()
        } catch APIError.signedOut {
            Log.sync.notice("sync: this device is no longer recognised, signing out")
            onSignedOut()
            return
        } catch {
            Log.sync.error("sync failed: \(String(describing: error), privacy: .public)")
            syncError = (error as? APIError)?.message ?? error.localizedDescription
        }
        await refresh()
    }

    @discardableResult
    func add(_ item: MemoryItem) async -> MemoryItem {
        let saved = await store.add(item)
        justAdded = saved.key
        await changed()
        return saved
    }

    func update(_ item: MemoryItem) async {
        await store.update(item)
        await changed()
    }

    func delete(_ item: MemoryItem) async {
        await store.delete(itemID: item.id)
        if justAdded == item.key { justAdded = nil }
        await changed()
    }

    func review(_ item: MemoryItem, _ grade: ReviewGrade) async {
        await store.review(itemID: item.id, grade: grade)
        await changed()
    }

    func setDone(_ ref: String, _ done: Bool = true) async {
        await store.setDone(ref, done)
        await changed()
    }

    func record(_ kind: Activity.Kind, ref: String?, title: String?) async {
        await store.record(kind, ref: ref, title: title)
        await changed()
    }

    // MARK: 划词提问

    func ask(id: String) async -> AskThread? { await store.ask(id: id) }

    func saveAsk(_ thread: AskThread) async {
        await store.saveAsk(thread)
        await changed()
    }

    func deleteAsk(id: String) async {
        await store.deleteAsk(id: id)
        await changed()
    }

    func dueItems() async -> [MemoryItem] { await store.dueItems() }
    func newItems() async -> [MemoryItem] { await store.newItems() }
    func logs(for item: MemoryItem) async -> [ReviewLog] { await store.logs(for: item.id) }

    func item(type: MemoryItem.Kind, text: String) -> MemoryItem? {
        let key = MemoryItem.key(type: type, text: text)
        return snapshot.items.first { $0.key == key }
    }
}
