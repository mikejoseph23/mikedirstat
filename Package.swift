// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MikeDirStat",
    defaultLocalization: "en",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "MikeDirStat", targets: ["MikeDirStat"]),
        .executable(name: "mds", targets: ["mds"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.3.0"),
        // Sparkle 2 auto-update. Linked by the MikeDirStat app target only.
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.10.1"),
    ],
    targets: [
        // Scanner, tree store, extension stats, treemap layout, cushion renderer. No AppKit/SwiftUI.
        .target(name: "DirStatCore"),
        // SwiftUI shell, AppKit outline view, treemap view, view models, actions.
        // Resources/ holds the String Catalogs (Localizable, InfoPlist). SwiftPM compiles them
        // into <lang>.lproj folders, which make-app.sh installs in the app's Contents/Resources.
        .target(name: "DirStatUI", dependencies: ["DirStatCore"], resources: [.process("Resources")]),
        // Release and update rules shared by the app and mds: the dev feed
        // override, appcast generation and checks. Foundation and CryptoKit only.
        .target(name: "DirStatRelease"),
        // Thin executable: @main, Info.plist, entitlements, Sparkle updater.
        // make-app.sh copies Sparkle.framework into Contents/Frameworks.
        .executableTarget(
            name: "MikeDirStat",
            dependencies: [
                "DirStatUI",
                "DirStatRelease",
                .product(name: "Sparkle", package: "Sparkle"),
            ],
            exclude: ["Info.plist", "MikeDirStat.entitlements", "AppIcon.icns"],
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
            ]
        ),
        // CLI harness: scan, bench, render, synth.
        .executableTarget(
            name: "mds",
            dependencies: [
                "DirStatCore",
                "DirStatRelease",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .testTarget(name: "DirStatCoreTests", dependencies: ["DirStatCore"]),
        .testTarget(name: "DirStatUITests", dependencies: ["DirStatUI", "DirStatCore"]),
        .testTarget(name: "DirStatReleaseTests", dependencies: ["DirStatRelease"]),
    ],
    swiftLanguageModes: [.v6]
)
