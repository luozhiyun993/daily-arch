import Foundation

/// 把用户手填的服务器地址变成 URL。
///
/// 没写协议时：本机和局域网地址补 http，其他地址补 https。
/// 公网地址不接受明文 http，否则设备凭证会在网络上裸奔。
public enum ServerAddress {
    public enum Problem: Error, Equatable {
        case malformed
        case insecure
    }

    public static func parse(_ input: String) -> Result<URL, Problem> {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        guard !text.isEmpty else { return .failure(.malformed) }
        if !text.contains("://") {
            let host = URL(string: "http://" + text)?.host ?? ""
            text = (isLocal(host) ? "http://" : "https://") + text
        }
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), let host = url.host, !host.isEmpty else {
            return .failure(.malformed)
        }
        switch scheme {
        case "https": return .success(url)
        case "http": return isLocal(host) ? .success(url) : .failure(.insecure)
        default: return .failure(.malformed)
        }
    }

    /// 打包时写进 App 的默认服务器（Info.plist 的 DADefaultServer，可以只写主机名）。没写或写得不对就是没有。
    public static func preset(_ configured: String?) -> URL? {
        guard let configured, !configured.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return try? parse(configured).get()
    }

    /// 本机、局域网、Tailscale 这类不经过公网的地址。
    public static func isLocal(_ host: String) -> Bool {
        let host = host.lowercased()
        if host == "localhost" || host == "::1" || host.hasSuffix(".local") || host.hasSuffix(".localhost") { return true }
        if !host.contains(".") && !host.contains(":") { return !host.isEmpty } // 不带点的主机名
        let parts = host.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4, host.split(separator: ".").count == 4, parts.allSatisfy({ (0...255).contains($0) }) else { return false }
        switch (parts[0], parts[1]) {
        case (127, _), (10, _), (192, 168), (169, 254): return true
        case (172, 16...31): return true
        case (100, 64...127): return true // 运营商级 NAT 段，Tailscale 用的就是它
        default: return false
        }
    }
}
