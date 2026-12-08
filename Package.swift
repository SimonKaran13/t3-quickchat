// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "T3QuickChat",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "T3QuickChat",
            path: "Sources/T3QuickChat",
            linkerSettings: [.linkedFramework("Carbon")]
        ),
        .testTarget(
            name: "T3QuickChatTests",
            dependencies: ["T3QuickChat"],
            path: "Tests/T3QuickChatTests"
        ),
    ]
)
