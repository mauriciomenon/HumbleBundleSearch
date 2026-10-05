// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "HumbleBundleSearch",
    platforms: [
        .macOS(.v15),
    ],
    targets: [
        .executableTarget(
            name: "HumbleBundleSearch",
            path: "Sources/HumbleBundleSearch",
            resources: [
                .process("Resources"),
            ])
    ]
)
