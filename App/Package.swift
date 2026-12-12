// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "NotchWork",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "NotchWork", path: "Sources/NotchWork")
    ]
)
