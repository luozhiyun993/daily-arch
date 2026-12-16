import DailyArchKit
import SwiftUI

/// 首次启动：新建用户，或用关联码 / 恢复码关联到已有数据。
///
/// 包里带着默认服务器（`DefaultServer`）时，打开就是它，不用填地址，点「开始」就能用；
/// 页面上说明在默认服务器上新建的账户有什么限制，以及可以换成自己的服务器。
/// 没带默认服务器（自己从源码构建）时，地址要自己填。
struct OnboardingView: View {
    private enum Mode: String, CaseIterable {
        case create = "新建"
        case link = "关联已有数据"
    }

    /// 默认服务器的说明（怎么收新用户、新账户有什么限制）问到了没有。
    private enum Probe: Equatable {
        case loading
        case known(ServerInfo)
        /// 还没有分级的旧服务端：要注册口令，没有限制可说。
        case legacy
        case failed(String)
    }

    @Environment(AppModel.self) private var app
    @AppStorage("lastServerURL") private var lastServer = ""
    /// 用自己的服务器，而不是默认的那个。
    @State private var ownServer: Bool
    @State private var serverText: String
    @State private var mode: Mode = .create
    @State private var code = ""
    @State private var isWorking = false
    @State private var errorMessage: String?
    @State private var probe = Probe.loading

    private let preset = DefaultServer.url

    init() {
        // 上次用的地址（退出之后再回到这一页）：不是默认服务器的话，接着用它
        let last = UserDefaults.standard.string(forKey: "lastServerURL") ?? ""
        let preset = DefaultServer.url
        let own = preset == nil || (!last.isEmpty && ServerAddress.preset(last) != preset)
        _ownServer = State(initialValue: own)
        _serverText = State(initialValue: own ? (last.isEmpty && preset == nil ? "http://127.0.0.1:8080" : last) : "")
    }

    /// 新建时要不要显示注册口令那一栏。默认服务器问得到；自己的服务器不知道，留着让用户看情况填。
    private var showsCode: Bool {
        guard mode == .create else { return false }
        if ownServer { return true }
        switch probe {
        case .known(let info): return info.registration == "code"
        case .legacy: return true
        case .loading, .failed: return false
        }
    }

    /// 默认服务器不收新用户。
    private var closed: Bool {
        if !ownServer, mode == .create, case .known(let info) = probe { return info.registration == "closed" }
        return false
    }

    private var canSubmit: Bool {
        guard !isWorking else { return false }
        let entered = !code.trimmingCharacters(in: .whitespaces).isEmpty
        if ownServer {
            guard !serverText.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
            // 自己的服务器可能开放注册，口令可以不填
            return mode == .create || entered
        }
        if mode == .link { return entered }
        switch probe {
        case .known(let info):
            return info.registration == "open" || (info.registration == "code" && entered)
        case .legacy: return entered
        case .loading, .failed: return false
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                FaceView(size: 72)
                    .padding(.top, 24)
                VStack(alignment: .leading, spacing: 6) {
                    Text("日拱")
                        .font(.serif(34))
                    Text("每天一小步。内容由 Agent 推送进来。")
                        .font(.system(size: 14))
                        .foregroundStyle(Palette.secondary)
                }

                Picker("方式", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                VStack(alignment: .leading, spacing: 14) {
                    if ownServer {
                        field("服务器地址", text: $serverText, prompt: "https://你的服务器", isURL: true)
                        if preset != nil {
                            Button("用回默认服务器") { ownServer = false }
                                .buttonStyle(PillButtonStyle(compact: true))
                                .accessibilityIdentifier("用回默认服务器")
                        }
                    } else if let preset {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("默认服务器")
                                    .font(.system(size: 12))
                                    .foregroundStyle(Palette.secondary)
                                Text(preset.host() ?? preset.absoluteString)
                                    .font(.mono(14))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            .accessibilityElement(children: .combine)
                            Spacer(minLength: 8)
                            Button("换成自己的") { ownServer = true }
                                .buttonStyle(PillButtonStyle(compact: true))
                                .accessibilityIdentifier("换成自己的服务器")
                        }
                    }
                    if showsCode {
                        field("注册口令", text: $code,
                              prompt: ownServer ? "服务器开放注册时不用填" : "服务器上设置的口令")
                    }
                    if mode == .link {
                        field("关联码或恢复码", text: $code, prompt: "da-link-… 或 da-rec-…")
                    }
                }
                .padding(14)
                .card()

                guide

                if let errorMessage = errorMessage ?? app.setupError {
                    Text(errorMessage)
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.clayText)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Button(action: submit) {
                    HStack(spacing: 8) {
                        if isWorking { ProgressView().controlSize(.small).tint(Palette.ivory) }
                        Text(mode == .create ? "开始" : "关联这台设备")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(PillButtonStyle(primary: true))
                .disabled(!canSubmit)

                Text(mode == .create
                     ? "没有账号和密码。新建后会给你一个恢复码，换设备或重装时靠它找回数据。"
                     : "关联码在已登录设备的「设备」页生成，10 分钟内有效；恢复码是新建时给你的那一个。数据在哪台服务器上，这里就要用哪台服务器。")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 32)
            .frame(maxWidth: 440)
            .frame(maxWidth: .infinity)
        }
        .background(Palette.ivory)
        .onChange(of: mode) {
            code = ""
            errorMessage = nil
        }
        .onChange(of: ownServer) {
            code = ""
            errorMessage = nil
        }
        .task(id: ownServer) { await askDefaultServer() }
    }

    // MARK: 说明

    /// 新建时的说明：默认服务器上的账户有什么限制，以及服务器可以换成自己的。
    @ViewBuilder
    private var guide: some View {
        if mode == .create, preset != nil {
            VStack(alignment: .leading, spacing: 8) {
                if ownServer {
                    note("填你自己部署的服务器的地址。能推多少内容、能不能用 AI，都由你的服务器决定。")
                } else {
                    switch probe {
                    case .loading:
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            note("正在连接默认服务器…")
                        }
                    case .failed(let message):
                        note(message, color: Palette.clayText)
                        Button("再试一次") { Task { await askDefaultServer() } }
                            .buttonStyle(PillButtonStyle(compact: true))
                    case .legacy:
                        note(Self.ownServerNote)
                    case .known(let info):
                        if closed {
                            note("默认服务器现在不接受新用户。", color: Palette.clayText)
                        } else {
                            let limits = info.plan.limits(aiConfigured: info.aiConfigured)
                            if !limits.isEmpty {
                                Text(info.plan.isFree ? "在默认服务器上新建的是免费账户：" : "在默认服务器上：")
                                    .font(.system(size: 13, weight: .medium))
                                ForEach(limits, id: \.self) { line in
                                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                                        Text("·").font(.system(size: 13, weight: .bold))
                                        Text(line)
                                            .font(.system(size: 13))
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                if info.plan.isFree {
                                    note("付费账户没有这些限制，开通方式在进去之后的「我的 › 账户」里。")
                                }
                            }
                        }
                        note(Self.ownServerNote)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.bubble, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("服务器说明")
        }
    }

    private static let ownServerNote = "服务器也可以换成你自己的：服务端是开源的，自己部署一台，限制由你自己定。点上面的「换成自己的」填地址。"

    private func note(_ text: String, color: Color = Palette.secondary) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(color)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func askDefaultServer() async {
        guard !ownServer, let preset else { return }
        probe = .loading
        do {
            if let info = try await Onboarding.serverInfo(server: preset) {
                probe = .known(info)
            } else {
                probe = .legacy
            }
        } catch {
            if Task.isCancelled { return }
            probe = .failed((error as? APIError)?.message ?? error.localizedDescription)
        }
    }

    private func field(_ title: String, text: Binding<String>, prompt: String, isURL: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(Palette.secondary)
            TextField(title, text: text, prompt: Text(prompt))
                .textFieldStyle(.plain)
                .font(.mono(14))
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(isURL ? .URL : .asciiCapable)
                #endif
                .padding(.horizontal, 12)
                .frame(height: 44)
                .background(Palette.ivory, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.hairline)
                }
                .onSubmit(submit)
                .accessibilityLabel(title)
                .accessibilityIdentifier(title)
        }
    }

    private func submit() {
        guard canSubmit else { return }
        let server: URL
        if !ownServer, let preset {
            server = preset
        } else {
            switch ServerAddress.parse(serverText) {
            case .success(let url): server = url
            case .failure(.insecure):
                errorMessage = "公网上的服务器要用 https 开头的地址。"
                return
            case .failure(.malformed):
                errorMessage = "服务器地址看起来不对，例如 https://example.com 或 http://127.0.0.1:8080"
                return
            }
        }
        let entered = code.trimmingCharacters(in: .whitespaces)
        isWorking = true
        errorMessage = nil
        Task {
            defer { isWorking = false }
            do {
                if mode == .create {
                    let result = try await Onboarding.register(
                        server: server, registrationCode: entered,
                        deviceName: DeviceInfo.name, platform: DeviceInfo.platform)
                    try app.signIn(result.credentials, recoveryCode: result.recoveryCode)
                } else {
                    let credentials = try await Onboarding.link(
                        server: server, code: entered,
                        deviceName: DeviceInfo.name, platform: DeviceInfo.platform)
                    try app.signIn(credentials)
                }
                lastServer = server.absoluteString
            } catch APIError.server(_, "invalid_registration_code", _) where entered.isEmpty {
                errorMessage = "这台服务器要填注册口令。"
            } catch {
                errorMessage = (error as? APIError)?.message ?? error.localizedDescription
            }
        }
    }
}

/// 新建用户后只显示一次的恢复码。
struct RecoveryCodeView: View {
    let code: String
    let onDone: () -> Void
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            FaceView(size: 64, mood: .happy)
            VStack(alignment: .leading, spacing: 6) {
                Text("保存你的恢复码")
                    .font(.serif(28))
                Text("它只显示这一次。所有设备都丢了，或者要在另一台设备上用同一份数据时，靠它找回。")
                    .font(.system(size: 14))
                    .foregroundStyle(Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(code)
                .font(.mono(16, weight: .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .card()
            HStack(spacing: 8) {
                Button(copied ? "已复制" : "复制") {
                    copyToPasteboard(code)
                    copied = true
                }
                .buttonStyle(PillButtonStyle())
                Button("我已保存，继续", action: onDone)
                    .buttonStyle(PillButtonStyle(primary: true))
            }
            Text("请把它存进密码管理器，不要发给别人。")
                .font(.system(size: 12))
                .foregroundStyle(Palette.secondary)
        }
        .padding(24)
        .frame(maxWidth: 440)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.ivory)
    }
}
