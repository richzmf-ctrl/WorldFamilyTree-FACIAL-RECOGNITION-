// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "EarthwatchCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "EarthwatchCore", targets: ["EarthwatchCore"])
    ],
    targets: [
        .target(name: "EarthwatchCore", path: "Sources/EarthwatchCore"),
        .testTarget(name: "EarthwatchCoreTests", dependencies: ["EarthwatchCore"], path: "Tests/EarthwatchCoreTests")
    ]
)
