import Foundation
import os

/// 运行日志，排查问题用。写进系统的统一日志，不落自己的文件。
///
/// 怎么看（subsystem 是 dev.dailyarch.app，category 是下面这几个名字）：
/// - Mac：`/usr/bin/log show --last 1h --info --predicate 'subsystem == "dev.dailyarch.app"'`，实时看用 `/usr/bin/log stream`，
///   或者在「控制台」App 里按 subsystem 过滤。
/// - iPhone：手机连上 Mac，在「控制台」App 左边选手机；事后取用 `sudo /usr/bin/log collect --device --last 1h`。
/// 完整的命令在 app/README 的「日志和崩溃」。
///
/// 约定：
/// - 会影响排查的事（开始、结束、失败、切换）用 notice 或 error，这两级会存盘，App 崩了之后还查得到；
///   每个请求一行这种啰嗦的用 info / debug，只在实时看的时候有。
/// - 不记令牌、凭证、恢复码，也不记用户问了什么、AI 答了什么；只记 id、数量、状态码、耗时。
public enum Log {
    public static let subsystem = "dev.dailyarch.app"

    /// 启动、登录、退出、后台刷新。
    public static let app = Logger(subsystem: subsystem, category: "app")
    /// 每个发给服务端的请求。
    public static let api = Logger(subsystem: subsystem, category: "api")
    /// 学习数据同步。
    public static let sync = Logger(subsystem: subsystem, category: "sync")
    /// 朗读。
    public static let speech = Logger(subsystem: subsystem, category: "speech")
    /// 划词提问。
    public static let ask = Logger(subsystem: subsystem, category: "ask")
}
