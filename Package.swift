// swift-tools-version:6.0
import PackageDescription

// Stage 1 of the Swift 6 move: the Swift 6 toolchain with the Swift 5 language
// mode, plus complete strict-concurrency checking. Data-race problems show up as
// build warnings instead of errors. When `swift build` is warning-free, delete
// `swiftLanguageModes` (and the strict-concurrency flag) to switch to Swift 6 mode.
let strictConcurrency: [SwiftSetting] = [.enableUpcomingFeature("StrictConcurrency")]

let package = Package(
    name: "Relay",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Relay",
            path: "Sources/Relay",
            swiftSettings: strictConcurrency
        ),
        .testTarget(
            name: "RelayTests",
            dependencies: ["Relay"],
            path: "Tests/RelayTests",
            swiftSettings: strictConcurrency
        ),
    ],
    swiftLanguageModes: [.v5]
)
