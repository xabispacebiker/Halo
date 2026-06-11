// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Halo",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Halo",
            path: "Sources/Halo",
            resources: [.process("Resources")],
            swiftSettings: [
                // Pragmatic: AppKit/WebKit interop is far cleaner under the
                // Swift 5 concurrency model than Swift 6 strict checking.
                .swiftLanguageMode(.v5),
            ]
        )
    ]
)
