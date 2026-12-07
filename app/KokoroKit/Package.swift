// swift-tools-version: 6.0
import PackageDescription

// KokoroKit：在设备上跑的朗读。把英文变成音素（照着 misaki 的做法），再用 Kokoro 模型合成声音。
// 运行库和模型不在 git 里，先跑一次 app/scripts/fetch-kokoro.sh。
let package = Package(
    name: "KokoroKit",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "KokoroKit", targets: ["KokoroKit"]),
    ],
    targets: [
        .binaryTarget(name: "onnxruntime", path: "Vendor/onnxruntime.xcframework"),
        // 用 C 包一层 ONNX Runtime，Swift 这边只看得到加载和合成两个函数。
        .target(
            name: "KokoroORT",
            dependencies: ["onnxruntime"],
            linkerSettings: [
                .linkedLibrary("c++"),
                .linkedFramework("Foundation"),
                .linkedFramework("Network"),
            ]
        ),
        .target(
            name: "KokoroKit",
            dependencies: ["KokoroORT"],
            resources: [.process("Resources")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "KokoroKitTests",
            dependencies: ["KokoroKit"],
            resources: [.copy("Fixtures")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
