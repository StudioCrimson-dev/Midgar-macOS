// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Midgar",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "Midgar", targets: ["Midgar"]),
    ],
    targets: [
        // System libraries present on every Mac (and on Linux, for running the core tests there).
        .systemLibrary(name: "CSQLite", path: "Sources/CSQLite"),
        .systemLibrary(name: "CZlib", path: "Sources/CZlib"),
        // Storage, Markdown and import/export: no UI, cross-platform, shared format with the other apps.
        .target(name: "MidgarCore", dependencies: ["CSQLite", "CZlib"]),
        // The SwiftUI macOS app.
        .executableTarget(name: "Midgar", dependencies: ["MidgarCore"]),
        .testTarget(
            name: "MidgarCoreTests",
            dependencies: ["MidgarCore"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
