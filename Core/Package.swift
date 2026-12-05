// swift-tools-version: 6.0
import PackageDescription

// Pure logic (GitHub API, models, reminder rules) lives here so it can be
// tested with a plain `swift test`, without launching the menu bar app.
let package = Package(
    name: "ReviewCore",
    platforms: [.macOS(.v15)],
    products: [.library(name: "ReviewCore", targets: ["ReviewCore"])],
    targets: [
        .target(name: "ReviewCore"),
        .testTarget(name: "ReviewCoreTests", dependencies: ["ReviewCore"]),
    ]
)
