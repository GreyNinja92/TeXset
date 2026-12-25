// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "TeXsurdCore",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "TeXsurdCore", targets: ["TeXsurdCore"]),
    ],
    targets: [
        .target(name: "TeXsurdCore", path: "Sources/TeXsurdCore", linkerSettings: [.linkedLibrary("sqlite3"), .linkedLibrary("z")]),
        .testTarget(name: "TeXsurdCoreTests", dependencies: ["TeXsurdCore"], path: "Tests/TeXsurdCoreTests"),
    ]
)
