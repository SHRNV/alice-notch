// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "AliceNotch",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "AliceNotch",
            path: "Sources/AliceNotch"
        )
    ]
)
