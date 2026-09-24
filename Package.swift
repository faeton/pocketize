// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Pocketize",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Pocketize",
            path: "Sources/Pocketize"
        )
    ]
)
