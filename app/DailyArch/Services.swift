import AVFoundation
import DailyArchKit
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
            onSignedOut()
            return
        } catch {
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

    func dueItems() async -> [MemoryItem] { await store.dueItems() }
    func newItems() async -> [MemoryItem] { await store.newItems() }
    func logs(for item: MemoryItem) async -> [ReviewLog] { await store.logs(for: item.id) }

    func item(type: MemoryItem.Kind, text: String) -> MemoryItem? {
        let key = MemoryItem.key(type: type, text: text)
        return snapshot.items.first { $0.key == key }
    }
}

/// 朗读：用系统自带的语音合成。一次可以排多段，界面能知道读到了哪一段的哪个位置。
@MainActor
@Observable
final class Speaker: NSObject, AVSpeechSynthesizerDelegate {
    struct Segment {
        let id: String
        let text: String
    }

    /// 正在读的那一段。
    private(set) var currentID: String?
    /// 正在读的词在这一段里的位置（UTF-16 偏移）。
    private(set) var currentRange: Range<Int>?
    /// 这一批朗读的名字（比如文章的 id），界面用它判断「是不是我在读」。
    private(set) var batch: String?

    @ObservationIgnored private let synthesizer = AVSpeechSynthesizer()
    @ObservationIgnored private var ids: [ObjectIdentifier: String] = [:]
    @ObservationIgnored private var remaining = 0

    var isSpeaking: Bool { batch != nil }

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    /// 口音：en-US 或 en-GB。
    static var accent: String { UserDefaults.standard.string(forKey: "voiceAccent") ?? "en-US" }
    /// 语速倍数：0.8 慢、1.0 正常、1.2 快。
    static var speed: Double {
        let value = UserDefaults.standard.double(forKey: "speechSpeed")
        return value == 0 ? 1.0 : value
    }

    /// 这个口音下设备上装着的最好的音色：优质 > 增强 > 系统默认。
    /// 优质和增强音色要用户自己在系统设置里下载，装了才会被选中。
    static func bestVoice(for accent: String) -> AVSpeechSynthesisVoice? {
        let installed = AVSpeechSynthesisVoice.speechVoices().filter { voice in
            voice.language == accent
                && !voice.voiceTraits.contains(.isNoveltyVoice)
                && !voice.voiceTraits.contains(.isPersonalVoice)
        }
        let best = installed.max { $0.quality.rawValue < $1.quality.rawValue }
        if let best, best.quality != .default { return best }
        return AVSpeechSynthesisVoice(language: accent)
    }

    /// 给设置页看的：现在用的是哪个音色、什么档次。
    static func voiceSummary(for accent: String) -> (name: String, upgraded: Bool) {
        guard let voice = bestVoice(for: accent) else { return ("系统默认", false) }
        switch voice.quality {
        case .premium: return ("\(voice.name) · 优质", true)
        case .enhanced: return ("\(voice.name) · 增强", true)
        default: return ("\(voice.name) · 默认", false)
        }
    }

    func speak(_ segments: [Segment], batch: String) {
        stop()
        let usable = segments.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !usable.isEmpty else { return }
        #if os(iOS)
        // 静音键打开时也出声：这是用户主动点的朗读。
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        self.batch = batch
        remaining = usable.count
        let voice = Self.bestVoice(for: Self.accent)
        for segment in usable {
            let utterance = AVSpeechUtterance(string: segment.text)
            utterance.voice = voice
            // 默认语速对学习者偏快，基准放慢一点。
            utterance.rate = Float(Double(AVSpeechUtteranceDefaultSpeechRate) * 0.9 * Self.speed)
            utterance.postUtteranceDelay = 0.15
            ids[ObjectIdentifier(utterance)] = segment.id
            synthesizer.speak(utterance)
        }
    }

    func speak(_ text: String, id: String) {
        speak([Segment(id: id, text: text)], batch: id)
    }

    func stop() {
        guard batch != nil else { return }
        reset()
        synthesizer.stopSpeaking(at: .immediate)
    }

    func toggle(_ segments: [Segment], batch: String) {
        if self.batch == batch { stop() } else { speak(segments, batch: batch) }
    }

    private func reset() {
        batch = nil
        currentID = nil
        currentRange = nil
        ids = [:]
        remaining = 0
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        #endif
    }

    private func finished(_ key: ObjectIdentifier) {
        guard ids.removeValue(forKey: key) != nil else { return } // 已经被 stop() 清掉的旧朗读
        remaining -= 1
        if remaining <= 0 { reset() }
    }

    // 系统在后台线程回调，回到主线程再改状态。
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        let key = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard let id = self.ids[key] else { return }
            self.currentID = id
            self.currentRange = nil
        }
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString characterRange: NSRange, utterance: AVSpeechUtterance
    ) {
        let key = ObjectIdentifier(utterance)
        let range = characterRange.location..<(characterRange.location + characterRange.length)
        Task { @MainActor in
            guard self.ids[key] != nil else { return }
            self.currentRange = range
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let key = ObjectIdentifier(utterance)
        Task { @MainActor in self.finished(key) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let key = ObjectIdentifier(utterance)
        Task { @MainActor in self.finished(key) }
    }
}
