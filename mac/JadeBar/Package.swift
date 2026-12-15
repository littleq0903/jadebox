// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "JadeBar",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "JadeBar",
            path: "Sources/JadeBar",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "JadeBarTests",
            dependencies: ["JadeBar"],
            path: "Tests/JadeBarTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
