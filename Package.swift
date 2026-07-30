// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Hush",
    platforms: [.macOS("26.0")],
    targets: [
        .executableTarget(
            name: "Hush",
            path: "Sources/Hush"
        )
    ]
)
