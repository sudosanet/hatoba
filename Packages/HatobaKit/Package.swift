// swift-tools-version: 6.4
import PackageDescription

/// アプリ (Xcode の SWIFT_APPROACHABLE_CONCURRENCY) と同じ。
let approachable: [SwiftSetting] = [
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
]

let package = Package(
    name: "HatobaKit",
    defaultLocalization: "ja",
    platforms: [.macOS(.v27)],
    products: [
        .library(name: "HatobaKit", targets: ["HatobaKit"]),
        .library(name: "HatobaWeb", targets: ["HatobaWeb"]),
    ],
    dependencies: [
        .package(url: "https://github.com/sudosanet/swift-plamo-translate-coreai.git", from: "0.2.0"),
        .package(url: "https://github.com/sudosanet/swift-waifu2x-coreai.git", from: "0.2.0"),
    ],
    targets: [
        .target(
            name: "HatobaKit",
            dependencies: [.product(name: "PlamoTranslate", package: "swift-plamo-translate-coreai"),
                           .product(name: "Waifu2x", package: "swift-waifu2x-coreai")],
            resources: [.copy("Translation/License"), .copy("Upscale/Waifu2xModels")],
            swiftSettings: approachable
        ),
        // shim/ は ShimBundler が shim.js にする
        .target(
            name: "HatobaWeb",
            dependencies: ["HatobaKit"],
            exclude: ["shim"],
            swiftSettings: approachable + [.defaultIsolation(MainActor.self)],
            plugins: ["ShimBundler"]
        ),
        .plugin(name: "ShimBundler", capability: .buildTool()),
        .target(
            name: "HatobaTestSupport",
            dependencies: ["HatobaKit"],
            path: "Tests/HatobaTestSupport",
            swiftSettings: approachable
        ),
        .testTarget(
            name: "HatobaKitTests",
            dependencies: ["HatobaKit", "HatobaTestSupport"],
            resources: [.copy("Vectors")],
            swiftSettings: approachable
        ),
        .testTarget(
            name: "HatobaWebTests",
            dependencies: ["HatobaWeb", "HatobaKit", "HatobaTestSupport"],
            swiftSettings: approachable + [.defaultIsolation(MainActor.self)]
        ),
    ]
)
