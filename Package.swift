// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "HumbleBundleSearch",
    platforms: [
        .macOS(.v15),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", exact: "7.11.1"),
    ],
    targets: [
        .target(
            name: "LibraryCore",
            dependencies: [.product(name: "GRDB", package: "GRDB.swift")],
            path: "Sources/LibraryCore"),
        .executableTarget(
            name: "HumbleBundleSearch",
            dependencies: ["LibraryCore"],
            path: "Sources/HumbleBundleSearch",
            // leitor de EPUB (foliate-js): pasta inteira, sem processar —
            // package_app.sh copia Resources/ pro .app com a estrutura
            exclude: ["Resources/foliate"],
            resources: [
                .process("Resources"),
            ]),
        .testTarget(
            name: "LibraryCoreTests",
            dependencies: ["LibraryCore"],
            path: "Tests/LibraryCoreTests"),
    ]
)
