// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "TeXsetCore",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "TeXsetCore", targets: ["TeXsetCore"]),
    ],
    targets: [
        .target(name: "TeXsetCore", path: "Sources/TeXsetCore", linkerSettings: [.linkedLibrary("sqlite3"), .linkedLibrary("z")]),
        .testTarget(name: "TeXsetCoreTests", dependencies: ["TeXsetCore"], path: "Tests/TeXsetCoreTests"),
    ]
)
