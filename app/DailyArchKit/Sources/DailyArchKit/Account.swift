import Foundation

/// 一个等级的账户能做什么。服务器上的用户分免费（free）和付费（paid）两级，
/// 免费的受哪些限制由服务器的配置决定，App 只照着服务器说的显示。
public struct Plan: Codable, Hashable, Sendable {
    /// free 或 paid。
    public let tier: String
    /// Agent 每天能新推多少条内容（一卒、日读、实战加在一起）。nil 表示不限。
    public let pushPerDay: Int?
    /// 能不能向 AI 提问、让 AI 改写。
    public let ai: Bool
    /// 能不能用选中翻译。
    public let translate: Bool

    public init(tier: String, pushPerDay: Int?, ai: Bool, translate: Bool) {
        self.tier = tier
        self.pushPerDay = pushPerDay
        self.ai = ai
        self.translate = translate
    }

    public var isFree: Bool { tier == "free" }

    public var title: String { isFree ? "免费账户" : "付费账户" }

    /// 写给用户看的限制，一条一句。没有限制时是空的。
    /// `aiConfigured` 是这台服务器有没有配 AI：没配的话谁都用不了，就不拿它当等级的区别来说。
    public func limits(aiConfigured: Bool) -> [String] {
        var out: [String] = []
        if let pushPerDay {
            out.append("你的 Agent 每天最多推送 \(pushPerDay) 条内容")
        }
        if aiConfigured {
            switch (ai, translate) {
            case (false, false): out.append("不能用 AI：提问、改写和选中翻译")
            case (false, true): out.append("不能向 AI 提问、让 AI 改写")
            case (true, false): out.append("不能用选中翻译")
            case (true, true): break
            }
        }
        return out
    }
}

/// 不用登录就能问到的服务器说明（`GET /v1/server`），引导页用。
public struct ServerInfo: Codable, Hashable, Sendable {
    /// 怎么收新用户：open（直接建）、code（要注册口令）、closed（不收）。
    public let registration: String
    public let defaultTier: String
    /// 在这台服务器上新建的账户能做什么。
    public let plan: Plan
    public let aiConfigured: Bool

    public init(registration: String, defaultTier: String, plan: Plan, aiConfigured: Bool) {
        self.registration = registration
        self.defaultTier = defaultTier
        self.plan = plan
        self.aiConfigured = aiConfigured
    }
}

/// 登录着的这个用户（`GET /v1/account`）。
public struct Account: Codable, Hashable, Sendable {
    public let userId: String
    public let plan: Plan
    /// 这台服务器上新用户的等级。是 paid 说明这台服务器不分级。
    public let defaultTier: String
    public let aiConfigured: Bool

    public init(userId: String, plan: Plan, defaultTier: String, aiConfigured: Bool) {
        self.userId = userId
        self.plan = plan
        self.defaultTier = defaultTier
        self.aiConfigured = aiConfigured
    }

    /// 这台服务器对这个用户来说分不分级。不分的（自己搭的服务器，人人都是完整账户）界面上不用提「免费 / 付费」。
    public var tiered: Bool { plan.isFree || defaultTier == "free" }
    /// 服务器配了 AI，但这个等级不让提问。
    public var askLocked: Bool { aiConfigured && !plan.ai }
    /// 服务器配了 AI，但这个等级不让翻译。
    public var translateLocked: Bool { aiConfigured && !plan.translate }
    public var limits: [String] { plan.limits(aiConfigured: aiConfigured) }
}
