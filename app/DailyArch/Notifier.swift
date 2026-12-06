import DailyArchKit
import Foundation
import UserNotifications
#if canImport(WidgetKit)
import WidgetKit
#endif

/// 本机通知：新内容到了提醒一下，每天定时提醒复盘。两样都默认关闭，在「我的」里打开。
/// 没有苹果的推送服务可用（需要付费开发者账号），所以是 App 自己定时去问服务端。
enum Notifier {
    enum Keys {
        static let newContent = "notifyNewContent"
        static let review = "notifyReview"
        /// 复盘提醒的时间：从零点起的分钟数。
        static let reviewMinutes = "reviewReminderMinutes"
        static let defaultReviewMinutes = 20 * 60
    }

    /// 一天最多发几条新内容通知。
    static let dailyCap = 5
    static let refreshTaskID = "dev.dailyarch.app.refresh"

    private static var defaults: UserDefaults { .standard }
    private static var center: UNUserNotificationCenter { .current() }

    /// 请求通知权限。用户在系统里拒绝过时返回 false。
    static func requestAuthorization() async -> Bool {
        (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    static func isDenied() async -> Bool {
        await center.notificationSettings().authorizationStatus == .denied
    }

    /// 开关开着、但系统那边还没问过权限（比如重装之后）时，补问一次。返回现在能不能发通知。
    static func ensureAuthorized() async -> Bool {
        guard defaults.bool(forKey: Keys.newContent) || defaults.bool(forKey: Keys.review) else { return true }
        switch await center.notificationSettings().authorizationStatus {
        case .notDetermined: return await requestAuthorization()
        case .denied: return false
        default: return true
        }
    }

    /// 问服务端有没有新内容。返回新内容的条数（第一次调用只记下位置，返回 0）。
    /// `notify` 为真且用户打开了通知时，把这一批合成一条通知发出来。
    @discardableResult
    static func checkNewContent(client: APIClient, userID: String, notify: Bool) async throws -> Int {
        let cursorKey = "changesCursor.\(userID)"
        let cursor = defaults.string(forKey: cursorKey)
        let result = try await client.changes(since: cursor)
        defaults.set(result.cursor, forKey: cursorKey)
        guard cursor != nil, !result.items.isEmpty else { return 0 }
        if notify, defaults.bool(forKey: Keys.newContent) {
            await post(result.items.filter(\.notify))
        }
        return result.items.count
    }

    private static func post(_ items: [ContentChanges.Item]) async {
        guard !items.isEmpty else { return }
        // 每天最多几条，免得 Agent 推得勤的时候一直响。
        let today = DayString.make(Date())
        let countKey = "notifyCount.\(today)"
        let sent = defaults.integer(forKey: countKey)
        guard sent < dailyCap else { return }
        defaults.set(sent + 1, forKey: countKey)

        let content = UNMutableNotificationContent()
        if items.count == 1, let item = items.first {
            content.title = "新的\(kindName(item.kind))" + (item.mine ? " · 我的 Agent" : "")
            content.body = item.title
        } else {
            content.title = "有 \(items.count) 条新内容"
            content.body = items.prefix(3).map { "\(kindName($0.kind))：\($0.title)" }.joined(separator: "\n")
        }
        content.sound = .default
        content.threadIdentifier = "content"
        add(UNNotificationRequest(identifier: "content-\(UUID().uuidString)", content: content, trigger: nil))
    }

    /// 交给系统就返回，不等结果。（系统这个接口的 async 版本在模拟器上实测会一直不返回，把后面的检查都卡住。）
    private static func add(_ request: UNNotificationRequest) {
        center.add(request) { _ in }
    }

    static func kindName(_ kind: String) -> String {
        switch kind {
        case "brief": "一卒"
        case "article": "日读"
        case "scene": "实战项目"
        default: "内容"
        }
    }

    /// 按记忆本的到期情况排好未来 7 天的复盘提醒。哪天没有到期的条目，那天就不提醒。
    static func scheduleReviewReminders(items: [MemoryItem]) async {
        let pending = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix("review-") }
        center.removePendingNotificationRequests(withIdentifiers: pending)
        guard defaults.bool(forKey: Keys.review) else { return }

        let calendar = Calendar.current
        let stored = defaults.object(forKey: Keys.reviewMinutes) as? Int ?? Keys.defaultReviewMinutes
        let now = Date()
        for offset in 0..<7 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now)),
                  let fire = calendar.date(byAdding: .minute, value: stored, to: day), fire > now,
                  let endOfDay = calendar.date(byAdding: .day, value: 1, to: day) else { continue }
            let due = items.filter { $0.srs.dueAt < endOfDay }.count
            guard due > 0 else { continue }
            let content = UNMutableNotificationContent()
            content.title = "今天有 \(due) 条待复盘"
            content.body = "花几分钟过一遍，记得更牢。"
            content.sound = .default
            content.threadIdentifier = "review"
            let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
            add(UNNotificationRequest(
                identifier: "review-\(DayString.make(day))", content: content,
                trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)))
        }
    }

    /// 退出设备时调用：清掉排好的提醒和记下的位置。
    static func reset(userID: String?) {
        center.removeAllPendingNotificationRequests()
        if let userID { defaults.removeObject(forKey: "changesCursor.\(userID)") }
        WidgetBridge.clear()
    }
}

/// App 在前台时也把通知显示出来（否则系统默认不显示）。
final class NotificationPresenter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationPresenter()

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }
}

/// 把今天的一卒交给桌面小组件（只有 iOS 有小组件）。怎么传的见 WidgetShare。
enum WidgetBridge {
    /// 上一次交出去的内容，没变就不重复写、不让小组件白刷新。
    private static var last: Data??

    struct Payload: Codable {
        var day: String
        var text: String
        var zh: String?
        var mine: Bool
    }

    static func update(_ daily: Daily) {
        guard daily.date == DayString.make(Date()) else { return }
        let brief = daily.briefs.first
        let payload = brief.map { Payload(day: daily.date, text: InlineMarkdown.plain($0.text), zh: $0.zh, mine: $0.mine) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        set(payload.flatMap { try? encoder.encode($0) })
    }

    static func clear() { set(nil) }

    private static func set(_ data: Data?) {
        #if os(iOS)
        if let last, last == data { return }
        last = .some(data)
        WidgetShare.write(data)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }
}
