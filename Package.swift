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
        .executable(name: "antquota-claude-statusline", targets: ["AntQuotaClaudeStatusLine"]),
        .executable(name: "antquota-setup-claude", targets: ["AntQuotaSetupClaude"])
    ],
    targets: [
        .target(name: "AntQuotaCore"),
        .executableTarget(
            name: "AntQuota",
            dependencies: ["AntQuotaCore"]
        ),
        .executableTarget(
            name: "AntQuotaClaudeStatusLine",
            dependencies: ["AntQuotaCore"]
        ),
        .executableTarget(
            name: "AntQuotaSetupClaude",
            dependencies: ["AntQuotaCore"]
        ),
        .testTarget(
            name: "AntQuotaCoreTests",
            dependencies: ["AntQuotaCore"]
        )
    ]
)
