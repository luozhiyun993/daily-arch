// swift-tools-version: 6.0
import PackageDescription

// DailyArchKit：App 和小组件共用的代码。不依赖界面，可以单独 `swift test`。
let package = Package(
    name: "DailyArchKit",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "DailyArchKit", targets: ["DailyArchKit"]),
    ],
    targets: [
        .target(name: "DailyArchKit", swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(
            name: "DailyArchKitTests",
            dependencies: ["DailyArchKit"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
