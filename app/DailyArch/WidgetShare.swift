import Foundation
import Security

/// App 和桌面小组件之间传「今天的一卒」用的一小块共享存储。App 写，小组件读。
///
/// 用的是两边共用的一个钥匙串分组，而不是常见的 App Group：App Group 要在开发者账号里逐个注册，
/// 免费的个人账号只能在 Xcode 界面里手动加；钥匙串分组只要是同一个开发团队签的就能共用，不用注册。
/// 内容本身不是秘密，只是借这条通道。
enum WidgetShare {
    /// 分组名前面要带开发团队的前缀，构建时写进了 Info.plist。
    private static var group: String {
        (Bundle.main.object(forInfoDictionaryKey: "DAKeychainPrefix") as? String ?? "") + "dev.dailyarch.shared"
    }

    private static var base: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "dev.dailyarch.widget",
            kSecAttrAccount as String: "brief",
            kSecAttrAccessGroup as String: group,
        ]
    }

    static func read() -> Data? {
        var query = base
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess else { return nil }
        return out as? Data
    }

    /// 传 nil 是清掉。写不进去时返回 false（比如这个构建没有共享分组的权限），调用方当作没有小组件处理。
    @discardableResult
    static func write(_ data: Data?) -> Bool {
        SecItemDelete(base as CFDictionary)
        guard let data else { return true }
        var item = base
        item[kSecValueData as String] = data
        // 手机重启后解锁过一次就能读，这样锁屏上的小组件也有内容
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
}
