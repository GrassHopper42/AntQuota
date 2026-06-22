import Foundation

public enum ClaudeStatusLineInstallMode: Equatable, Sendable {
    case direct
    case wrapper
    case alreadyConfigured
}

public struct ClaudeStatusLineInstallResult: Equatable, Sendable {
    public let mode: ClaudeStatusLineInstallMode
    public let settingsURL: URL
    public let backupURL: URL?
    public let wrapperURL: URL?
    public let previousCommand: String?
    public let installedCommand: String

    public init(
        mode: ClaudeStatusLineInstallMode,
        settingsURL: URL,
        backupURL: URL?,
        wrapperURL: URL?,
        previousCommand: String?,
        installedCommand: String
    ) {
        self.mode = mode
        self.settingsURL = settingsURL
        self.backupURL = backupURL
        self.wrapperURL = wrapperURL
        self.previousCommand = previousCommand
        self.installedCommand = installedCommand
    }
}

public enum ClaudeStatusLineSetupMode: Equatable, Sendable {
    case notConfigured
    case direct
    case wrapper
    case custom(command: String)
}

public struct ClaudeStatusLineSetupInspection: Equatable, Sendable {
    public let mode: ClaudeStatusLineSetupMode
    public let settingsURL: URL
    public let wrapperURL: URL
    public let helperURL: URL
    public let helperExists: Bool
    public let wrapperExists: Bool
    public let wrapperUsesExpectedHelper: Bool

    public init(
        mode: ClaudeStatusLineSetupMode,
        settingsURL: URL,
        wrapperURL: URL,
        helperURL: URL,
        helperExists: Bool,
        wrapperExists: Bool,
        wrapperUsesExpectedHelper: Bool
    ) {
        self.mode = mode
        self.settingsURL = settingsURL
        self.wrapperURL = wrapperURL
        self.helperURL = helperURL
        self.helperExists = helperExists
        self.wrapperExists = wrapperExists
        self.wrapperUsesExpectedHelper = wrapperUsesExpectedHelper
    }

    public var isConfigured: Bool {
        switch mode {
        case .direct:
            helperExists
        case .wrapper:
            helperExists && wrapperExists && wrapperUsesExpectedHelper
        case .notConfigured, .custom:
            false
        }
    }
}

public enum ClaudeStatusLineInstallerError: Error, LocalizedError, Equatable, Sendable {
    case settingsRootIsNotObject(URL)
    case statusLineIsNotObject(URL)
    case invalidJSON(URL, String)

    public var errorDescription: String? {
        switch self {
        case .settingsRootIsNotObject(let url):
            "Claude settings root must be a JSON object: \(url.path)"
        case .statusLineIsNotObject(let url):
            "Claude settings statusLine must be a JSON object: \(url.path)"
        case .invalidJSON(let url, let message):
            "Could not parse Claude settings at \(url.path): \(message)"
        }
    }
}

public struct ClaudeStatusLineInstaller: Sendable {
    public let settingsURL: URL
    public let wrapperURL: URL
    public let helperURL: URL

    public init(settingsURL: URL, wrapperURL: URL, helperURL: URL) {
        self.settingsURL = settingsURL
        self.wrapperURL = wrapperURL
        self.helperURL = helperURL
    }

    public func install(now: Date = Date()) throws -> ClaudeStatusLineInstallResult {
        let settingsExisted = FileManager.default.fileExists(atPath: settingsURL.path)
        var settings = try loadSettings()
        let previousCommand = try existingStatusLineCommand(in: settings)
        let helperCommand = helperURL.path

        if previousCommand == helperCommand || previousCommand == wrapperURL.path {
            if previousCommand == wrapperURL.path, wrapperNeedsRewrite() {
                try writeWrapper(originalCommand: managedWrapperOriginalCommand())
            }

            return ClaudeStatusLineInstallResult(
                mode: .alreadyConfigured,
                settingsURL: settingsURL,
                backupURL: nil,
                wrapperURL: previousCommand == wrapperURL.path ? wrapperURL : nil,
                previousCommand: previousCommand,
                installedCommand: previousCommand ?? helperCommand
            )
        }

        let installedCommand: String
        let mode: ClaudeStatusLineInstallMode
        let installedWrapperURL: URL?

        if let previousCommand, !previousCommand.isEmpty {
            try writeWrapper(originalCommand: previousCommand)
            installedCommand = wrapperURL.path
            installedWrapperURL = wrapperURL
            mode = .wrapper
        } else {
            installedCommand = helperCommand
            installedWrapperURL = nil
            mode = .direct
        }

        let backupURL = try backupSettingsIfNeeded(settingsExisted: settingsExisted, now: now)
        settings["statusLine"] = updatedStatusLine(in: settings, command: installedCommand)
        try writeSettings(settings)

        return ClaudeStatusLineInstallResult(
            mode: mode,
            settingsURL: settingsURL,
            backupURL: backupURL,
            wrapperURL: installedWrapperURL,
            previousCommand: previousCommand,
            installedCommand: installedCommand
        )
    }

    public func inspect() throws -> ClaudeStatusLineSetupInspection {
        let settings = try loadSettings()
        let command = try existingStatusLineCommand(in: settings)
        let mode: ClaudeStatusLineSetupMode

        switch command {
        case .none:
            mode = .notConfigured
        case .some(let value) where value.isEmpty:
            mode = .notConfigured
        case .some(let value) where value == helperURL.path:
            mode = .direct
        case .some(let value) where value == wrapperURL.path:
            mode = .wrapper
        case .some(let value):
            mode = .custom(command: value)
        }

        return ClaudeStatusLineSetupInspection(
            mode: mode,
            settingsURL: settingsURL,
            wrapperURL: wrapperURL,
            helperURL: helperURL,
            helperExists: FileManager.default.isExecutableFile(atPath: helperURL.path),
            wrapperExists: FileManager.default.isExecutableFile(atPath: wrapperURL.path),
            wrapperUsesExpectedHelper: wrapperUsesExpectedHelper()
        )
    }

    private func loadSettings() throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: settingsURL.path) else {
            return [:]
        }

        do {
            let data = try Data(contentsOf: settingsURL)
            let object = try JSONSerialization.jsonObject(with: data)
            guard let settings = object as? [String: Any] else {
                throw ClaudeStatusLineInstallerError.settingsRootIsNotObject(settingsURL)
            }
            return settings
        } catch let error as ClaudeStatusLineInstallerError {
            throw error
        } catch let error as DecodingError {
            throw ClaudeStatusLineInstallerError.invalidJSON(settingsURL, error.localizedDescription)
        } catch let error as NSError where error.domain == NSCocoaErrorDomain {
            throw ClaudeStatusLineInstallerError.invalidJSON(settingsURL, error.localizedDescription)
        }
    }

    private func existingStatusLineCommand(in settings: [String: Any]) throws -> String? {
        guard let statusLine = settings["statusLine"] else {
            return nil
        }

        guard let object = statusLine as? [String: Any] else {
            throw ClaudeStatusLineInstallerError.statusLineIsNotObject(settingsURL)
        }

        return object["command"] as? String
    }

    private func updatedStatusLine(in settings: [String: Any], command: String) -> [String: Any] {
        var statusLine = (settings["statusLine"] as? [String: Any]) ?? [:]
        statusLine["type"] = "command"
        statusLine["command"] = command
        return statusLine
    }

    private func backupSettingsIfNeeded(settingsExisted: Bool, now: Date) throws -> URL? {
        guard settingsExisted else {
            return nil
        }

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let timestamp = formatter.string(from: now)
            .replacingOccurrences(of: ":", with: "")

        let backupURL = settingsURL
            .deletingLastPathComponent()
            .appendingPathComponent("settings.antquota-backup-\(timestamp).json")
        try FileManager.default.copyItem(at: settingsURL, to: backupURL)
        return backupURL
    }

    private func writeSettings(_ settings: [String: Any]) throws {
        try FileManager.default.createDirectory(
            at: settingsURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        let data = try JSONSerialization.data(
            withJSONObject: settings,
            options: [.prettyPrinted, .sortedKeys]
        )
        try data.write(to: settingsURL, options: .atomic)
    }

    private func writeWrapper(originalCommand: String?) throws {
        try FileManager.default.createDirectory(
            at: wrapperURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        let script = Self.wrapperScript(helperPath: helperURL.path, originalCommand: originalCommand)
        try script.write(to: wrapperURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: wrapperURL.path
        )
    }

    private func wrapperNeedsRewrite() -> Bool {
        !FileManager.default.fileExists(atPath: wrapperURL.path) || !wrapperUsesExpectedHelper()
    }

    private func wrapperUsesExpectedHelper() -> Bool {
        guard let script = try? String(contentsOf: wrapperURL, encoding: .utf8) else {
            return false
        }

        return script.contains("antquota_helper=\(Self.shellSingleQuoted(helperURL.path))")
    }

    private func managedWrapperOriginalCommand() -> String? {
        guard let script = try? String(contentsOf: wrapperURL, encoding: .utf8) else {
            return nil
        }

        return script
            .split(separator: "\n", omittingEmptySubsequences: false)
            .lazy
            .compactMap { line in
                Self.decodeShellSingleQuotedAssignment(String(line), prefix: "original_command=")
            }
            .first
    }

    public static func wrapperScript(helperPath: String, originalCommand: String?) -> String {
        var lines = [
            "#!/bin/bash",
            "# Generated by AntQuota. Re-run antquota-setup-claude to regenerate.",
            "input=$(cat)",
            "antquota_helper=\(shellSingleQuoted(helperPath))",
            "printf '%s' \"$input\" | \"$antquota_helper\" >/dev/null 2>&1"
        ]

        if let originalCommand, !originalCommand.isEmpty {
            lines.append("original_command=\(shellSingleQuoted(originalCommand))")
            lines.append("printf '%s' \"$input\" | /bin/bash -lc \"$original_command\"")
        } else {
            lines.append("printf '%s' \"$input\" | \"$antquota_helper\"")
        }

        return lines.joined(separator: "\n") + "\n"
    }

    private static func shellSingleQuoted(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\"'\"'"))'"
    }

    private static func decodeShellSingleQuotedAssignment(_ line: String, prefix: String) -> String? {
        let trimmedLine = line.trimmingCharacters(in: .whitespaces)
        guard trimmedLine.hasPrefix(prefix) else {
            return nil
        }

        let encoded = String(trimmedLine.dropFirst(prefix.count))
        guard encoded.first == "'", encoded.last == "'" else {
            return nil
        }

        return String(encoded.dropFirst().dropLast())
            .replacingOccurrences(of: "'\"'\"'", with: "'")
    }
}
