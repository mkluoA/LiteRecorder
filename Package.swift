// swift-tools-version:5.8
import PackageDescription

let package = Package(
    name: "LiteRecorder",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "LiteRecorder",
            path: "Sources/LiteRecorder"
        )
    ]
)
