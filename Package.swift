// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MapSocket",
    platforms: [
        .iOS(.v15),
        .macOS(.v11),
    ],
    products: [
        .library(name: "MapSocket", targets: ["MapSocket"]),
    ],
    targets: [
        // Networking, offline queue, tracking decisions: pure Swift, builds and tests on macOS and Linux too.
        .target(name: "MapSocketCore", path: "Sources/MapSocketCore"),
        // The `MapSocket` facade and the CoreLocation / UIKit glue (iOS only, behind #if os(iOS)).
        .target(name: "MapSocket", dependencies: ["MapSocketCore"], path: "Sources/MapSocket"),
        .testTarget(name: "MapSocketCoreTests", dependencies: ["MapSocketCore"], path: "Tests/MapSocketCoreTests"),
        .testTarget(name: "MapSocketTests", dependencies: ["MapSocket"], path: "Tests/MapSocketTests"),
    ]
)
