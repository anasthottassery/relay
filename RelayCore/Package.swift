// swift-tools-version: 6.3
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "RelayCore",
    products: [
        // Products define the executables and libraries a package produces, making them visible to other packages.
        .library(
            name: "RelayCore",
            targets: ["RelayCore"]
        ),
        .library(
            name: "RelaySecurity",
            targets: ["RelaySecurity"]
        ),
        .executable(
            name: "relay-metrics-compare",
            targets: ["RelayMetricsCompare"]
        ),
    ],
    targets: [
        // Targets are the basic building blocks of a package, defining a module or a test suite.
        // Targets can depend on other targets in this package and products from dependencies.
        .target(
            name: "RelayCore",
            dependencies: ["RelayDSP"]
        ),
        .target(name: "RelayDSP"),
        .target(
            name: "RelaySecurity",
            dependencies: ["RelayTLSBridge", "RelayCore"]
        ),
        .target(
            name: "RelayTLSBridge"
        ),
        .executableTarget(
            name: "RelayMetricsCompare",
            dependencies: ["RelayCore"]
        ),
        .testTarget(
            name: "RelayMetricsCompareTests",
            dependencies: ["RelayMetricsCompare", "RelayCore"]
        ),
        .testTarget(
            name: "RelayCoreTests",
            dependencies: ["RelayCore"]
        ),
        .testTarget(
            name: "RelaySecurityTests",
            dependencies: ["RelaySecurity", "RelayCore"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
