// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MikeDirStat",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "MikeDirStat", targets: ["MikeDirStat"]),
        .executable(name: "mds", targets: ["mds"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.3.0"),
    ],
    targets: [
        // Scanner, tree store, extension stats, treemap layout, cushion renderer. No AppKit/SwiftUI.
        .target(name: "DirStatCore"),
        // SwiftUI shell, AppKit outline view, treemap view, view models, actions.
        .target(name: "DirStatUI", dependencies: ["DirStatCore"]),
        // Thin executable: @main, Info.plist, entitlements.
        .executableTarget(
            name: "MikeDirStat",
            dependencies: ["DirStatUI"],
            exclude: ["Info.plist", "MikeDirStat.entitlements"]
        ),
        // CLI harness: scan, bench, render, synth.
        .executableTarget(
            name: "mds",
            dependencies: [
                "DirStatCore",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .testTarget(name: "DirStatCoreTests", dependencies: ["DirStatCore"]),
        .testTarget(name: "DirStatUITests", dependencies: ["DirStatUI", "DirStatCore"]),
    ],
    swiftLanguageModes: [.v6]
)
