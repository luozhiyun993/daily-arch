import DailyArchKit
import SwiftUI

/// 首次启动：新建用户，或用关联码 / 恢复码关联到已有数据。
struct OnboardingView: View {
    private enum Mode: String, CaseIterable {
        case create = "新建"
        case link = "关联已有数据"
    }

    @Environment(AppModel.self) private var app
    @AppStorage("lastServerURL") private var serverText = "http://127.0.0.1:8080"
    @State private var mode: Mode = .create
    @State private var code = ""
    @State private var isWorking = false
    @State private var errorMessage: String?

    private var canSubmit: Bool {
        !isWorking && !serverText.trimmingCharacters(in: .whitespaces).isEmpty
            && !code.trimmingCharacters(in: .whitespaces).isEmpty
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
                    field("服务器地址", text: $serverText, prompt: "http://127.0.0.1:8080", isURL: true)
                    if mode == .create {
                        field("注册口令", text: $code, prompt: "服务器上设置的口令")
                    } else {
                        field("关联码或恢复码", text: $code, prompt: "da-link-… 或 da-rec-…")
                    }
                }
                .padding(14)
                .card()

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
                     : "关联码在已登录设备的「设备」页生成，10 分钟内有效；恢复码是新建时给你的那一个。")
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
        switch ServerAddress.parse(serverText) {
        case .success(let url): server = url
        case .failure(.insecure):
            errorMessage = "公网上的服务器要用 https 开头的地址。"
            return
        case .failure(.malformed):
            errorMessage = "服务器地址看起来不对，例如 https://example.com 或 http://127.0.0.1:8080"
            return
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
                serverText = server.absoluteString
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
