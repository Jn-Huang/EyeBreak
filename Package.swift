// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "EyeBreak",
    platforms: [.macOS(.v14)],
    targets: [
        // Pure logic: settings, pause rules, break scheduler. No AppKit, fully unit-tested.
        .target(name: "EyeBreakCore"),
        // The menu bar app: reads system signals, shows the heads-up and the break overlay.
        .executableTarget(name: "EyeBreak", dependencies: ["EyeBreakCore"]),
        .testTarget(name: "EyeBreakCoreTests", dependencies: ["EyeBreakCore"]),
    ]
)
