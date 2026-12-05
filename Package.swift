// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Point",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "PointSource", targets: ["PointSource"]),
        .executable(name: "point", targets: ["point"]),
        .executable(name: "PointApp", targets: ["PointApp"]),
    ],
    targets: [
        .target(name: "PointCore", linkerSettings: [.linkedLibrary("sqlite3")]),
        .target(name: "PointServer", dependencies: ["PointCore"]),
        .target(name: "PointMCP", dependencies: ["PointCore"]),
        .target(name: "PointCapture", dependencies: ["PointCore"]),
        .target(name: "PointSource"),
        .executableTarget(name: "point", dependencies: ["PointCore", "PointServer", "PointMCP", "PointCapture"]),
        .executableTarget(name: "PointApp", dependencies: ["PointCore", "PointServer", "PointCapture"]),
        .executableTarget(name: "PointDemo", dependencies: ["PointSource"], path: "Examples/PointDemo"),
        .testTarget(name: "PointCoreTests", dependencies: ["PointCore", "PointServer", "PointMCP", "PointCapture"]),
    ]
)
