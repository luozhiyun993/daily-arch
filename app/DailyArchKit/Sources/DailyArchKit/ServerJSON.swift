import Foundation

/// 服务端 JSON 的统一编解码：snake_case 字段名，RFC 3339 时间。
public enum ServerJSON {
    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            guard let date = parseDate(text) else {
                throw DecodingError.dataCorrupted(.init(
                    codingPath: decoder.codingPath, debugDescription: "not an RFC 3339 time: \(text)"))
            }
            return date
        }
        return try decoder.decode(type, from: data)
    }

    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(formatDate(date))
        }
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }

    /// 把时间写成 RFC 3339，UTC，毫秒精度。
    ///
    /// 先换成整数毫秒再拼字符串：系统的格式化是截断而不是四舍五入，
    /// 直接用它会让 .123 偶尔变成 .122，写出去再读回来就不相等了。
    public static func formatDate(_ date: Date) -> String {
        let millis = Int64((date.timeIntervalSince1970 * 1000).rounded())
        let seconds = Int64((Double(millis) / 1000).rounded(.down))
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let whole = formatter.string(from: Date(timeIntervalSince1970: Double(seconds)))
        return String(whole.dropLast()) + String(format: ".%03dZ", Int(millis - seconds * 1000))
    }

    /// 解析 RFC 3339 时间。服务端的小数秒位数不固定（0 到 9 位），
    /// 所以先把小数部分拿出来单独处理，剩下的交给系统解析。
    /// 结果按整数微秒算出来，和 `formatDate`、`roundedToMillis` 得到的值完全一致。
    public static func parseDate(_ text: String) -> Date? {
        var whole = text
        var micros: Int64 = 0
        if let dot = text.firstIndex(of: ".") {
            let afterDot = text[text.index(after: dot)...]
            let digits = afterDot.prefix { $0.isNumber }
            guard !digits.isEmpty else { return nil }
            micros = Int64(((Double("0." + digits) ?? 0) * 1_000_000).rounded())
            whole = String(text[..<dot]) + afterDot.dropFirst(digits.count)
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        guard let base = formatter.date(from: whole) else { return nil }
        let seconds = Int64(base.timeIntervalSince1970.rounded())
        return Date(timeIntervalSince1970: Double(seconds * 1_000_000 + micros) / 1_000_000)
    }
}
