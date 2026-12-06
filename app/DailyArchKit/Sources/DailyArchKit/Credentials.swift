import Foundation
import Security

/// 一台设备连上服务端所需的全部信息。设备凭证长期有效，必须存在钥匙串里。
public struct Credentials: Codable, Equatable, Sendable {
    public var serverURL: URL
    public var userID: String
    public var deviceID: String
    public var deviceCredential: String

    public init(serverURL: URL, userID: String, deviceID: String, deviceCredential: String) {
        self.serverURL = serverURL
        self.userID = userID
        self.deviceID = deviceID
        self.deviceCredential = deviceCredential
    }
}

public protocol CredentialStore: Sendable {
    func load() -> Credentials?
    func save(_ credentials: Credentials) throws
    func clear()
}

/// 存在系统钥匙串里。
public struct KeychainCredentialStore: CredentialStore {
    private let service: String
    private let account = "device"

    public init(service: String = "dev.dailyarch.app") {
        self.service = service
    }

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    public func load() -> Credentials? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(Credentials.self, from: data)
    }

    public func save(_ credentials: Credentials) throws {
        let data = try JSONEncoder().encode(credentials)
        SecItemDelete(query as CFDictionary)
        var q = query
        q[kSecValueData as String] = data
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw APIError.transport("无法写入钥匙串（\(status)）")
        }
    }

    public func clear() {
        SecItemDelete(query as CFDictionary)
    }
}

/// 存在 App 自己的数据目录里的一个文件（权限 0600）。
///
/// 只给 macOS 的开发构建用：没有开发者账号签名的 Mac App 每次重新编译后，
/// 钥匙串都会弹窗要求输入密码才能读回上一次存的条目。正式构建一律用钥匙串。
public struct FileCredentialStore: CredentialStore {
    private let url: URL

    public init(url: URL) {
        self.url = url
    }

    public static func applicationSupport() -> FileCredentialStore {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return FileCredentialStore(url: base.appendingPathComponent("DailyArch/device.json"))
    }

    public func load() -> Credentials? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(Credentials.self, from: $0) }
    }

    public func save(_ credentials: Credentials) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(credentials).write(to: url, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    public func clear() {
        try? FileManager.default.removeItem(at: url)
    }
}

/// 只存在内存里，测试用。
public final class MemoryCredentialStore: CredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var value: Credentials?

    public init(_ value: Credentials? = nil) { self.value = value }

    public func load() -> Credentials? { lock.withLock { value } }
    public func save(_ credentials: Credentials) throws { lock.withLock { value = credentials } }
    public func clear() { lock.withLock { value = nil } }
}
