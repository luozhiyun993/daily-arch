import DailyArchKit
import os
import SwiftUI

/// 划词提问在界面层的入口：正在写的新提问、哪些串展开着、正在生成的回答。
/// 提问串本身是学习数据（存在 `LearningModel` 里，跟着同步）；这里只管「问」这个动作。
@MainActor
@Observable
final class AskModel {
    /// 划出来、还没发出第一问的那段文字。
    struct Draft: Equatable {
        var ref: String
        var title: String?
        var segment: String
        var range: Range<Int>
        var quote: String
        var context: String
    }

    /// 正在写的新提问。同一时间只有一个。
    private(set) var draft: Draft?
    /// 展开着的串。刚问的自动展开，其余的收成一行。
    private(set) var expanded: Set<String> = []
    /// 正在生成的回答：串的 id → 已经到的文字。
    private(set) var streaming: [String: String] = [:]
    /// 最近一次没问成的原因。
    private(set) var errors: [String: String] = [:]
    /// 正在提问的输入框里打字。阅读页据此收起底部的按钮栏，给键盘让地方。
    var typing = false

    @ObservationIgnored private let client: APIClient
    @ObservationIgnored private let learning: LearningModel
    @ObservationIgnored private let onSignedOut: () -> Void
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]

    init(client: APIClient, learning: LearningModel, onSignedOut: @escaping () -> Void) {
        self.client = client
        self.learning = learning
        self.onSignedOut = onSignedOut
    }

    func isAnswering(_ id: String) -> Bool { streaming[id] != nil }

    // MARK: 新提问

    func begin(_ draft: Draft) { self.draft = draft }

    func cancelDraft() { draft = nil }

    /// 发出第一问：建一串新的，开始等回答。`presets` 不为空时，这一条是用户自己写的英文回答，要 AI 按这几条要求改。
    func send(_ question: String, presets: [AskPreset]? = nil) {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let draft, !text.isEmpty else { return }
        let now = roundedToMillis(Date())
        let thread = AskThread(
            ref: draft.ref, title: draft.title, segment: draft.segment,
            start: draft.range.lowerBound, end: draft.range.upperBound, quote: draft.quote, context: draft.context,
            messages: [.init(role: .user, text: text, at: now, presets: Self.chosen(presets))], createdAt: now)
        self.draft = nil
        expanded.insert(thread.id)
        Task {
            await learning.saveAsk(thread)
            answer(thread)
        }
    }

    // MARK: 已有的串

    func toggle(_ id: String) {
        if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
    }

    /// 还能不能接着问：一串太长就该另起一串了。
    func canFollowUp(_ thread: AskThread) -> Bool {
        thread.questionCount < AskThread.maxQuestions && !isAnswering(thread.id)
    }

    func followUp(_ thread: AskThread, _ question: String, presets: [AskPreset]? = nil) {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, canFollowUp(thread) else { return }
        var next = thread
        next.messages.append(.init(role: .user, text: text, at: roundedToMillis(Date()), presets: Self.chosen(presets)))
        Task {
            await learning.saveAsk(next)
            answer(next)
        }
    }

    private static func chosen(_ presets: [AskPreset]?) -> [AskPreset]? {
        guard let presets, !presets.isEmpty else { return nil }
        return presets
    }

    /// 重新回答最后一问：没回答完的那半截丢掉。
    func retry(_ thread: AskThread) {
        guard !isAnswering(thread.id) else { return }
        var next = thread
        if let last = next.messages.last, last.role == .assistant, last.partial == true {
            next.messages.removeLast()
        }
        guard next.awaitingAnswer else { return }
        Task {
            if next != thread { await learning.saveAsk(next) }
            answer(next)
        }
    }

    /// 不等了。已经到的文字留下，标成没回答完。
    func stop(_ id: String) { tasks[id]?.cancel() }

    func delete(_ thread: AskThread) {
        tasks[thread.id]?.cancel()
        expanded.remove(thread.id)
        errors[thread.id] = nil
        Task { await learning.deleteAsk(id: thread.id) }
    }

    private func answer(_ thread: AskThread) {
        let id = thread.id
        guard tasks[id] == nil else { return }
        errors[id] = nil
        streaming[id] = ""
        tasks[id] = Task { [weak self] in
            guard let self else { return }
            var text = ""
            var failure: String?
            var signedOut = false
            let started = Date()
            Log.ask.notice("ask \(id, privacy: .public): question \(thread.questionCount) sent")
            do {
                let level = UserDefaults.standard.string(forKey: "userLevel") ?? CEFR.b1.rawValue
                for try await delta in try await client.ask(AskRequest(thread: thread, level: level)) {
                    text += delta
                    streaming[id] = text
                }
            } catch APIError.signedOut {
                signedOut = true
            } catch {
                failure = (error as? APIError)?.message ?? error.localizedDescription
                if !Task.isCancelled {
                    Log.ask.error("ask \(id, privacy: .public) failed after \(text.count) chars: \(String(describing: error), privacy: .public)")
                }
            }
            let stopped = Task.isCancelled
            if stopped { failure = nil } // 是用户自己点的停止
            let seconds = Date().timeIntervalSince(started)
            Log.ask.notice("ask \(id, privacy: .public): \(stopped ? "stopped" : failure == nil ? "answered" : "interrupted", privacy: .public), \(text.count) chars in \(seconds, format: .fixed(precision: 1))s")
            if !text.isEmpty, !signedOut {
                // 回答期间这一串可能在别处被改过或删掉了，以存着的为准
                if var current = await learning.ask(id: id), current.awaitingAnswer {
                    current.messages.append(.init(
                        role: .assistant, text: text, at: roundedToMillis(Date()),
                        partial: (stopped || failure != nil) ? true : nil))
                    await learning.saveAsk(current)
                }
            }
            streaming[id] = nil
            tasks[id] = nil
            errors[id] = failure
            if signedOut { onSignedOut() }
        }
    }
}
