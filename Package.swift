// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "AntQuota",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "AntQuotaCore", targets: ["AntQuotaCore"]),
        .executable(name: "AntQuota", targets: ["AntQuota"]),
        .executable(name: "antquota-claude", targets: ["AntQuotaClaudeLauncher"])
    ],
    targets: [
        .target(name: "AntQuotaCore"),
        .executableTarget(
            name: "AntQuota",
            dependencies: ["AntQuotaCore"]
        ),
        .executableTarget(name: "AntQuotaClaudeLauncher"),
        .testTarget(
            name: "AntQuotaCoreTests",
            dependencies: ["AntQuotaCore"]
        )
    ]
)
