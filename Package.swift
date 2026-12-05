// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Tack",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "TackSource", targets: ["TackSource"]),
        .executable(name: "tack", targets: ["tack"]),
        .executable(name: "TackApp", targets: ["TackApp"]),
    ],
    targets: [
        .target(name: "TackCore", linkerSettings: [.linkedLibrary("sqlite3")]),
        .target(name: "TackServer", dependencies: ["TackCore"]),
        .target(name: "TackMCP", dependencies: ["TackCore"]),
        .target(name: "TackCapture", dependencies: ["TackCore"]),
        .target(name: "TackSource"),
        .executableTarget(name: "tack", dependencies: ["TackCore", "TackServer", "TackMCP", "TackCapture"]),
        .executableTarget(name: "TackApp", dependencies: ["TackCore", "TackServer", "TackCapture"]),
        .executableTarget(name: "TackDemo", dependencies: ["TackSource"], path: "Examples/TackDemo"),
        .testTarget(name: "TackCoreTests", dependencies: ["TackCore", "TackServer", "TackMCP", "TackCapture"]),
    ]
)
