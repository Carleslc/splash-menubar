// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "SplashMenuBar",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "SplashMenuBar", path: "Sources/SplashMenuBar"),
    ]
)
