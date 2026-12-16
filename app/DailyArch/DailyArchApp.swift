import DailyArchKit
import os
import SwiftUI
import UserNotifications
#if os(iOS)
import BackgroundTasks
#endif

@main
struct DailyArchApp: App {
    // 系统可能不止一次创建这个 App 结构体。模型只能有一份：
    // 否则每多创建一次，就多一个对象去登录、同步、读写同一份学习数据（开发用的自动注册还会多注册一个用户）。
    @State private var model = AppModel.shared

    @Environment(\.scenePhase) private var scenePhase

    init() {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        #if DEBUG
        let flavor = "debug"
        #else
        let flavor = "release"
        #endif
        Log.app.notice("launch \(version, privacy: .public) (\(build, privacy: .public)) \(flavor, privacy: .public) \(ProcessInfo.processInfo.operatingSystemVersionString, privacy: .public)")
        Typeface.registerBundled()
        UNUserNotificationCenter.current().delegate = NotificationPresenter.shared
        // 朗读的命令行自检（DA_SPEAK_TEST），不依赖有没有窗口
        let speaker = _model.wrappedValue.speaker
        Task { await speaker.selfTestIfRequested() }
        #if DEBUG && os(macOS)
        if DebugSnapshot.requested { DebugSnapshot.run(model: _model.wrappedValue) }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .environment(model.speaker)
                // 目前只有浅色一套配色（设计文档 3.9 节）。
                .preferredColorScheme(.light)
                .tint(Palette.ink)
                // 朗读的模型加载要一两秒，趁启动的时候在后台先加载好
                .task { model.speaker.warmUp() }
        }
        #if os(macOS)
        .defaultSize(width: 1180, height: 780)
        #else
        // App 不在前台时，系统会不定期叫醒它去看有没有新内容（什么时候叫由系统决定）。
        .backgroundTask(.appRefresh(Notifier.refreshTaskID)) { await BackgroundRefresh.run() }
        .onChange(of: scenePhase) {
            Log.app.info("scene phase \(String(describing: scenePhase), privacy: .public)")
            if scenePhase == .background {
                BackgroundRefresh.schedule()
                // 模型占三四百 MB，留在后台容易让整个 App 被系统清掉
                model.speaker.releaseMemory()
            } else if scenePhase == .active {
                model.speaker.warmUp()
            }
        }
        #endif
    }
}

#if os(iOS)
enum BackgroundRefresh {
    static func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: Notifier.refreshTaskID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    static func run() async {
        schedule()
        guard let credentials = KeychainCredentialStore().load() else { return }
        let client = APIClient(credentials: credentials)
        _ = try? await Notifier.checkNewContent(client: client, userID: credentials.userID, notify: true)
        // 顺便把今天的一卒交给小组件
        let store = ContentStore(client: client, cache: .standard(userID: credentials.userID))
        if let daily = try? await store.fetchDaily(day: DayString.make(Date())) {
            WidgetBridge.update(daily)
        }
    }
}
#endif

/// 整个 App 的登录状态：有没有关联到服务端，以及随之而来的内容入口。
@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    private(set) var credentials: Credentials?
    private(set) var store: ContentStore?
    /// 用户自己的学习数据：记忆本、进度、足迹。
    private(set) var learning: LearningModel?
    /// 划词提问。
    private(set) var asks: AskModel?
    /// 选中文字的翻译。
    private(set) var translator: Translator?
    /// 设备、令牌这些账号相关的接口直接用它调。
    private(set) var client: APIClient?
    /// 这个用户在服务器上是免费还是付费账户、能做什么。还没问到，或者服务端是没有分级的旧版本时是 nil。
    private(set) var account: Account?
    let speaker = Speaker()
    /// 新建用户后要给用户看一次的恢复码。看完置空。
    var recoveryCodeToShow: String?
    /// 开发用的自动注册失败时的原因。
    private(set) var setupError: String?
    /// 每发现一次新内容加一。内容列表看到它变了就刷新。
    private(set) var arrivals = 0

    @ObservationIgnored private var learningStore: LearningStore?
    @ObservationIgnored private let credentialStore: CredentialStore

    private init() {
        #if DEBUG && os(macOS)
        // 没有开发者账号签名的 Mac 构建，每次重新编译后读钥匙串都会弹密码框，
        // 所以开发构建把凭证存在 App 沙盒里的一个文件中。正式构建用钥匙串。
        credentialStore = FileCredentialStore.applicationSupport()
        #elseif os(macOS)
        // Mac 的正式构建：优先钥匙串；钥匙串写不进去时（签名方式不同，情况不一样）退回沙盒里的文件，保证能登录。
        credentialStore = FallbackCredentialStore(
            primary: KeychainCredentialStore(), fallback: FileCredentialStore.applicationSupport())
        #else
        credentialStore = KeychainCredentialStore()
        #endif

        #if DEBUG
        // 界面测试用：带 DA_RESET=1 启动时先清掉本机凭证和提问预设，保证从引导页开始。
        if ProcessInfo.processInfo.environment["DA_RESET"] == "1" {
            credentialStore.clear()
            // 提问预设存在本机设置里，上一轮测试改过的不能带到这一轮
            UserDefaults.standard.removeObject(forKey: AskPreset.storageKey)
            UserDefaults.standard.removeObject(forKey: AskPreset.selectionKey)
        }
        #endif
        if let saved = credentialStore.load() {
            activate(saved)
        } else {
            Log.app.notice("no saved credentials, starting at onboarding")
        }
        #if DEBUG
        if credentials == nil {
            autoSetupIfRequested()
        }
        #endif
    }

    private func activate(_ credentials: Credentials) {
        Log.app.notice("signed in: user \(credentials.userID, privacy: .public) device \(credentials.deviceID, privacy: .public) server \(credentials.serverURL.host() ?? "?", privacy: .public)")
        let client = APIClient(credentials: credentials)
        self.client = client
        self.credentials = credentials
        self.account = nil
        self.store = ContentStore(client: client, cache: .standard(userID: credentials.userID))
        let learningStore = LearningStore(fileURL: LearningStore.fileURL(userID: credentials.userID))
        let learning = LearningModel(store: learningStore, remote: client) { [weak self] in
            self?.signOut(revoke: false)
        }
        self.learningStore = learningStore
        self.learning = learning
        self.asks = AskModel(client: client, learning: learning) { [weak self] in
            self?.signOut(revoke: false)
        }
        self.translator = Translator(client: client, userID: credentials.userID) { [weak self] in
            self?.signOut(revoke: false)
        }
        learning.onChange = { snapshot in
            Task {
                await Notifier.scheduleReviewReminders(items: snapshot.items)
                #if DEBUG
                // 开发用：DA_DUMP_PENDING=1 时把排好的提醒打印出来，方便核对
                if ProcessInfo.processInfo.environment["DA_DUMP_PENDING"] == "1" {
                    try? await Task.sleep(for: .seconds(1))
                    for request in await UNUserNotificationCenter.current().pendingNotificationRequests() {
                        print("PENDING", request.identifier, request.content.title)
                    }
                }
                #endif
            }
        }
        Task {
            await learning.refresh()
            await learning.syncNow()
        }
        Task { await refreshAccount() }
    }

    /// 问服务器这个用户现在是哪一级。等级是运营者在服务器上改的，所以回到前台、定时查新内容时都顺便问一次。
    func refreshAccount() async {
        guard let client else { return }
        do {
            let fresh = try await client.account()
            guard self.client === client else { return } // 等的时候退出了，或者换了服务器
            if fresh?.plan != account?.plan {
                Log.app.notice("account: \(fresh?.plan.tier ?? "no tiers on this server", privacy: .public)")
            }
            account = fresh
            translator?.locked = fresh?.translateLocked ?? false
            if fresh?.aiConfigured == true { translator?.serverHasAI() }
        } catch APIError.signedOut {
            // 等的时候已经退出、又登了别的账户：这个 401 是旧账户的，不能把新账户登出去
            guard self.client === client else { return }
            signOut(revoke: false)
        } catch {
            // 没网之类的：留着上次问到的
        }
    }

    /// 关联成功后调用：保存凭证并进入主界面。
    func signIn(_ credentials: Credentials, recoveryCode: String? = nil) throws {
        try credentialStore.save(credentials)
        activate(credentials)
        if let recoveryCode, !recoveryCode.isEmpty {
            recoveryCodeToShow = recoveryCode
        }
    }

    /// 换一个服务器地址，用在服务端连同数据一起搬了家的时候。
    /// 先拿这台设备的凭证去新地址试一下，新服务器认得才保存；不认得就什么都不改。
    func changeServer(to url: URL) async throws {
        guard var next = credentials, next.serverURL != url else { return }
        next.serverURL = url
        _ = try await APIClient(credentials: next).devices()
        Log.app.notice("server changed to \(url.host() ?? "?", privacy: .public)")
        try credentialStore.save(next)
        speaker.stopAll()
        activate(next)
    }

    /// 退出这台设备：清掉本机的凭证和缓存，并尽量在服务端把这台设备移除。
    /// `revoke` 为 false 用于服务端已经不认这台设备的情况。
    func signOut(revoke: Bool = true) {
        Log.app.notice("signing out (revoke: \(revoke))")
        let client = self.client
        let store = self.store
        let learningStore = self.learningStore
        speaker.stopAll()
        Notifier.reset(userID: credentials?.userID)
        Task {
            if revoke { try? await client?.removeThisDevice() }
            await store?.clearCache()
            await learningStore?.eraseLocal()
        }
        credentialStore.clear()
        self.client = nil
        self.store = nil
        self.learning = nil
        self.asks = nil
        self.translator = nil
        self.learningStore = nil
        self.credentials = nil
        self.account = nil
        self.recoveryCodeToShow = nil
    }

    /// 「清除缓存」不动的文件：这个用户的翻译。它最多一千五百条、不占地方，而重新翻译一遍要占当天的 AI 次数。
    private var keptInCaches: Set<String> {
        credentials.map { [Translator.path(userID: $0.userID)] } ?? []
    }

    /// 本机缓存一共占了多少字节：下载过的内容（每日、文章、实战、查过的词）和合成好的朗读。翻译不算在内。
    func cacheSize() async -> Int {
        let kept = keptInCaches
        return await Task.detached(priority: .utility) { LocalCaches.size(keeping: kept) }.value
    }

    /// 设置里的「清除缓存」。只删能重新得到的东西：内容再打开时重新下载，朗读再用到时重新合成。
    /// 记忆本、学习记录、设置、登录都不在缓存里，不受影响。
    func clearCaches() async {
        let kept = keptInCaches
        let before = await cacheSize()
        // 朗读的先清：正合成着的要先停下来，不然清完它又存进来一段
        await speaker.clearCache()
        await Task.detached(priority: .userInitiated) { LocalCaches.clear(keeping: kept) }.value
        // 系统替 App 存的网络响应也一起清；它的大小系统自己管着，不算在上面的数里
        URLCache.shared.removeAllCachedResponses()
        Log.app.notice("caches cleared, \(before) bytes before")
    }

    /// 把今天的一卒提前合成成声音，之后点朗读不用等。打开 App、回到前台、发现新内容之后都会走到这里；
    /// 已经合成过的会跳过，所以多调几次没有代价。
    /// 日读的文章不在这里合成：一篇几分钟的文章要占十几 MB，用户不一定每篇都听，打开哪篇才合成哪篇（`Speaker.open`）。
    func prepareSpeech() async {
        guard let store else { return }
        let day = DayString.make(Date())
        var daily = try? await store.fetchDaily(day: day)
        if daily == nil { daily = await store.cachedDaily(day: day) }
        guard let daily else { return }
        speaker.prepare(daily.briefs.map { InlineMarkdown.plain($0.text) })
    }

    /// 问服务端有没有新内容。App 不在前台时（Mac 上窗口在后面）发通知，在前台时只刷新列表。
    func checkContent() async {
        guard let client, let userID = credentials?.userID else { return }
        var inFront = true
        #if os(macOS)
        inFront = NSApplication.shared.isActive
        #endif
        #if DEBUG
        if ProcessInfo.processInfo.environment["DA_NOTIFY_ALWAYS"] == "1" { inFront = false }
        #endif
        do {
            let found = try await Notifier.checkNewContent(client: client, userID: userID, notify: !inFront)
            Log.app.info("content check: \(found) new")
            if found > 0 { arrivals += 1 }
        } catch APIError.signedOut {
            // 同上：只有还是这个账户时才登出
            guard self.client === client else { return }
            signOut(revoke: false)
        } catch {
            // 没网之类的，下次再问
            Log.app.info("content check failed: \(String(describing: error), privacy: .public)")
        }
        await refreshAccount()
        // 没网时也走一遍：已经下载过的内容照样可以提前合成
        await prepareSpeech()
    }

    #if DEBUG
    /// 开发和截图用：启动时带上 DA_AUTOSETUP_URL 和 DA_AUTOSETUP_CODE 就自动注册，跳过引导页。
    private func autoSetupIfRequested() {
        let env = ProcessInfo.processInfo.environment
        guard let urlText = env["DA_AUTOSETUP_URL"], let url = URL(string: urlText) else { return }
        let code = env["DA_AUTOSETUP_CODE"]
        // DA_AUTOLINK_CODE：用关联码或恢复码关联到已有用户，而不是新建
        let linkCode = env["DA_AUTOLINK_CODE"]
        guard code != nil || linkCode != nil else { return }
        Task {
            do {
                let credentials: Credentials
                if let linkCode {
                    credentials = try await Onboarding.link(
                        server: url, code: linkCode, deviceName: DeviceInfo.name, platform: DeviceInfo.platform)
                } else {
                    credentials = try await Onboarding.register(
                        server: url, registrationCode: code ?? "",
                        deviceName: DeviceInfo.name, platform: DeviceInfo.platform).credentials
                }
                try signIn(credentials)
            } catch {
                setupError = (error as? APIError)?.message ?? error.localizedDescription
            }
        }
    }
    #endif
}

/// 打包时写进来的默认服务器（Config/Base.xcconfig 里的 DA_DEFAULT_SERVER）。有它时，引导页不用填地址。
///
/// 开发构建不认包里写的那个，只认环境变量 DA_DEFAULT_SERVER：界面测试是从引导页开始新建用户的，
/// 不能一不小心建到线上的服务器上去。
enum DefaultServer {
    static let url: URL? = {
        #if DEBUG
        ServerAddress.preset(ProcessInfo.processInfo.environment["DA_DEFAULT_SERVER"])
        #else
        ServerAddress.preset(Bundle.main.object(forInfoDictionaryKey: "DADefaultServer") as? String)
        #endif
    }()
}

enum DeviceInfo {
    static var platform: String {
        #if os(macOS)
        "macos"
        #else
        "ios"
        #endif
    }

    static var name: String {
        #if os(macOS)
        Host.current().localizedName ?? "Mac"
        #else
        UIDevice.current.model
        #endif
    }
}

/// 先用第一个存储，写不进去时退回第二个。
struct FallbackCredentialStore: CredentialStore {
    let primary: CredentialStore
    let fallback: CredentialStore

    func load() -> Credentials? { primary.load() ?? fallback.load() }

    func save(_ credentials: Credentials) throws {
        do {
            try primary.save(credentials)
            fallback.clear()
        } catch {
            try fallback.save(credentials)
        }
    }

    func clear() {
        primary.clear()
        fallback.clear()
    }
}
