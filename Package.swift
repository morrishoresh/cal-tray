// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "CalTray",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "CalTray", path: "Sources/CalTray")
    ]
)
