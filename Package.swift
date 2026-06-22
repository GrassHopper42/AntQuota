// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "AntQuota",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "AntQuotaCore", targets: ["AntQuotaCore"]),
        .executable(name: "AntQuota", targets: ["AntQuota"])
    ],
    targets: [
        .target(name: "AntQuotaCore"),
        .executableTarget(
            name: "AntQuota",
            dependencies: ["AntQuotaCore"]
        ),
        .testTarget(
            name: "AntQuotaCoreTests",
            dependencies: ["AntQuotaCore"]
        )
    ]
)
