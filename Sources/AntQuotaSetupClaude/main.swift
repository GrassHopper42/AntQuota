import AntQuotaCore
import Foundation

do {
    let packageRoot = try locatePackageRoot()
    try buildStatusLineHelper(packageRoot: packageRoot)

    let helperURL = packageRoot
        .appendingPathComponent(".build/release/antquota-claude-statusline")
    let installer = ClaudeStatusLineInstaller(
        settingsURL: configuredSettingsURL(),
        wrapperURL: configuredWrapperURL(),
        helperURL: helperURL
    )
    let result = try installer.install()

    print(summary(for: result))
} catch {
    fputs("AntQuota Claude setup failed: \(error.localizedDescription)\n", stderr)
    exit(1)
}

private func locatePackageRoot() throws -> URL {
    if let path = ProcessInfo.processInfo.environment["ANTQUOTA_PACKAGE_PATH"],
       !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    var directory = URL(fileURLWithPath: CommandLine.arguments[0])
        .resolvingSymlinksInPath()
        .deletingLastPathComponent()

    while directory.path != "/" {
        if FileManager.default.fileExists(
            atPath: directory.appendingPathComponent("Package.swift").path
        ) {
            return directory
        }
        directory.deleteLastPathComponent()
    }

    throw SetupError.packageRootNotFound
}

private func buildStatusLineHelper(packageRoot: URL) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = [
        "swift",
        "build",
        "-c",
        "release",
        "--product",
        "antquota-claude-statusline"
    ]
    process.currentDirectoryURL = packageRoot

    try process.run()
    process.waitUntilExit()

    guard process.terminationStatus == 0 else {
        throw SetupError.helperBuildFailed(process.terminationStatus)
    }
}

private func configuredSettingsURL() -> URL {
    if let path = ProcessInfo.processInfo.environment["ANTQUOTA_CLAUDE_SETTINGS_PATH"],
       !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        return URL(fileURLWithPath: path)
    }

    return FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".claude/settings.json")
}

private func configuredWrapperURL() -> URL {
    if let path = ProcessInfo.processInfo.environment["ANTQUOTA_CLAUDE_WRAPPER_PATH"],
       !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        return URL(fileURLWithPath: path)
    }

    return FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".claude/antquota-statusline-wrapper.sh")
}

private func summary(for result: ClaudeStatusLineInstallResult) -> String {
    var lines = ["AntQuota Claude setup complete."]

    switch result.mode {
    case .direct:
        lines.append("Claude statusLine.command now runs AntQuota directly.")
    case .wrapper:
        lines.append("Existing Claude statusLine.command was preserved through a wrapper.")
        if let previousCommand = result.previousCommand {
            lines.append("Previous command: \(previousCommand)")
        }
    case .alreadyConfigured:
        lines.append("Claude statusLine.command was already configured for AntQuota.")
    }

    lines.append("Installed command: \(result.installedCommand)")
    if let wrapperURL = result.wrapperURL {
        lines.append("Wrapper: \(wrapperURL.path)")
    }
    if let backupURL = result.backupURL {
        lines.append("Backup: \(backupURL.path)")
    }
    lines.append("Settings: \(result.settingsURL.path)")
    lines.append("Restart Claude Code or wait for the next status line refresh.")

    return lines.joined(separator: "\n")
}

private enum SetupError: Error, LocalizedError {
    case packageRootNotFound
    case helperBuildFailed(Int32)

    var errorDescription: String? {
        switch self {
        case .packageRootNotFound:
            "Could not locate Package.swift. Run this command from the AntQuota checkout or set ANTQUOTA_PACKAGE_PATH."
        case .helperBuildFailed(let status):
            "Could not build antquota-claude-statusline (exit \(status))."
        }
    }
}
