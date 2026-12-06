#if DEBUG && os(macOS)
import AppKit
import SwiftUI

/// 开发用：带 DA_SNAPSHOT=1 启动时，把四个栏目各渲染成一张图存到 App 的临时目录，然后退出。
/// 不需要窗口真的显示在屏幕上，所以屏幕锁着或者在没有显示器的机器上也能检查 Mac 的界面。
@MainActor
enum DebugSnapshot {
    private static var windows: [NSWindow] = []

    static var requested: Bool { ProcessInfo.processInfo.environment["DA_SNAPSHOT"] == "1" }

    static func run(model: AppModel) {
        Task {
            // 等登录完成
            for _ in 0..<60 where model.learning == nil {
                try? await Task.sleep(for: .milliseconds(250))
            }
            let size = CGSize(width: 1180, height: 780)
            var hosts: [(Section, NSHostingView<AnyView>)] = []
            for section in Section.allCases {
                DebugHooks.sectionOverride = section
                let root = RootView()
                    .environment(model)
                    .environment(model.speaker)
                    .preferredColorScheme(.light)
                    .tint(Palette.ink)
                    .frame(width: size.width, height: size.height)
                let host = NSHostingView(rootView: AnyView(root))
                host.frame = CGRect(origin: .zero, size: size)
                let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
                window.contentView = host
                window.orderBack(nil)
                windows.append(window)
                hosts.append((section, host))
                try? await Task.sleep(for: .milliseconds(300))
            }
            // 等内容加载出来
            try? await Task.sleep(for: .seconds(6))
            for (section, host) in hosts {
                host.layoutSubtreeIfNeeded()
                guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
                host.cacheDisplay(in: host.bounds, to: rep)
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("da-snapshot-\(section.rawValue).png")
                try? rep.representation(using: .png, properties: [:])?.write(to: url)
            }
            NSApp.terminate(nil)
        }
    }
}
#endif
