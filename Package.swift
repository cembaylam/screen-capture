// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ScreenCapture",
    platforms: [.macOS("27.0")],
    targets: [
        .executableTarget(
            name: "ScreenCapture",
            path: "Sources/ScreenCapture",
            swiftSettings: [
                .defaultIsolation(MainActor.self),
                .swiftLanguageMode(.v5),
            ]
        )
    ]
)
