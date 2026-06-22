import Foundation
import Testing

@testable import AntQuotaCore

@Suite("ClaudeStatusLineInstaller")
struct ClaudeStatusLineInstallerTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("missing settings installs helper directly")
    func missingSettingsInstallsHelperDirectly() throws {
        let root = try temporaryDirectory()
        let settingsURL = root.appendingPathComponent(".claude/settings.json")
        let helperURL = root.appendingPathComponent(".build/release/antquota-claude-statusline")
        let wrapperURL = root.appendingPathComponent(".claude/antquota-statusline-wrapper.sh")
        let installer = ClaudeStatusLineInstaller(
            settingsURL: settingsURL,
            wrapperURL: wrapperURL,
            helperURL: helperURL
        )

        let result = try installer.install(now: now)
        let settings = try readJSON(settingsURL)
        let statusLine = try #require(settings["statusLine"] as? [String: Any])

        #expect(result.mode == .direct)
        #expect(result.backupURL == nil)
        #expect(result.installedCommand == helperURL.path)
        #expect(statusLine["type"] as? String == "command")
        #expect(statusLine["command"] as? String == helperURL.path)
        #expect(!FileManager.default.fileExists(atPath: wrapperURL.path))
    }

    @Test("existing status line command is preserved through wrapper")
    func existingStatusLineCommandIsPreservedThroughWrapper() throws {
        let root = try temporaryDirectory()
        let claudeDirectory = root.appendingPathComponent(".claude", isDirectory: true)
        try FileManager.default.createDirectory(at: claudeDirectory, withIntermediateDirectories: true)
        let settingsURL = claudeDirectory.appendingPathComponent("settings.json")
        let helperURL = root.appendingPathComponent(".build/release/antquota-claude-statusline")
        let wrapperURL = claudeDirectory.appendingPathComponent("antquota-statusline-wrapper.sh")
        try """
        {
          "statusLine": {
            "type": "command",
            "command": "/usr/local/bin/existing-status --compact",
            "padding": 1
          },
          "theme": "dark"
        }
        """.write(to: settingsURL, atomically: true, encoding: .utf8)

        let installer = ClaudeStatusLineInstaller(
            settingsURL: settingsURL,
            wrapperURL: wrapperURL,
            helperURL: helperURL
        )

        let result = try installer.install(now: now)
        let settings = try readJSON(settingsURL)
        let statusLine = try #require(settings["statusLine"] as? [String: Any])
        let wrapper = try String(contentsOf: wrapperURL, encoding: .utf8)

        #expect(result.mode == .wrapper)
        #expect(result.previousCommand == "/usr/local/bin/existing-status --compact")
        #expect(result.backupURL != nil)
        #expect(statusLine["type"] as? String == "command")
        #expect(statusLine["command"] as? String == wrapperURL.path)
        #expect(statusLine["padding"] as? Int == 1)
        #expect(settings["theme"] as? String == "dark")
        #expect(wrapper.contains("antquota_helper='\(helperURL.path)'"))
        #expect(wrapper.contains("original_command='/usr/local/bin/existing-status --compact'"))
    }

    @Test("already configured wrapper is idempotent")
    func alreadyConfiguredWrapperIsIdempotent() throws {
        let root = try temporaryDirectory()
        let claudeDirectory = root.appendingPathComponent(".claude", isDirectory: true)
        try FileManager.default.createDirectory(at: claudeDirectory, withIntermediateDirectories: true)
        let settingsURL = claudeDirectory.appendingPathComponent("settings.json")
        let helperURL = root.appendingPathComponent(".build/release/antquota-claude-statusline")
        let wrapperURL = claudeDirectory.appendingPathComponent("antquota-statusline-wrapper.sh")
        try """
        {
          "statusLine": {
            "type": "command",
            "command": "\(wrapperURL.path)"
          }
        }
        """.write(to: settingsURL, atomically: true, encoding: .utf8)
        let existingWrapper = ClaudeStatusLineInstaller.wrapperScript(
            helperPath: helperURL.path,
            originalCommand: "/usr/local/bin/existing-status"
        )
        try existingWrapper.write(to: wrapperURL, atomically: true, encoding: .utf8)

        let installer = ClaudeStatusLineInstaller(
            settingsURL: settingsURL,
            wrapperURL: wrapperURL,
            helperURL: helperURL
        )

        let result = try installer.install(now: now)
        let wrapper = try String(contentsOf: wrapperURL, encoding: .utf8)

        #expect(result.mode == .alreadyConfigured)
        #expect(result.backupURL == nil)
        #expect(wrapper == existingWrapper)
    }

    @Test("already configured stale wrapper is refreshed with original command")
    func alreadyConfiguredStaleWrapperIsRefreshedWithOriginalCommand() throws {
        let root = try temporaryDirectory()
        let claudeDirectory = root.appendingPathComponent(".claude", isDirectory: true)
        try FileManager.default.createDirectory(at: claudeDirectory, withIntermediateDirectories: true)
        let settingsURL = claudeDirectory.appendingPathComponent("settings.json")
        let oldHelperURL = root.appendingPathComponent(".build/debug/antquota-claude-statusline")
        let helperURL = root.appendingPathComponent(".build/release/antquota-claude-statusline")
        let wrapperURL = claudeDirectory.appendingPathComponent("antquota-statusline-wrapper.sh")
        try FileManager.default.createDirectory(
            at: helperURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        FileManager.default.createFile(atPath: helperURL.path, contents: Data())
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helperURL.path)
        try """
        {
          "statusLine": {
            "type": "command",
            "command": "\(wrapperURL.path)"
          }
        }
        """.write(to: settingsURL, atomically: true, encoding: .utf8)
        try ClaudeStatusLineInstaller.wrapperScript(
            helperPath: oldHelperURL.path,
            originalCommand: "/tmp/existing 'status'"
        ).write(to: wrapperURL, atomically: true, encoding: .utf8)

        let installer = ClaudeStatusLineInstaller(
            settingsURL: settingsURL,
            wrapperURL: wrapperURL,
            helperURL: helperURL
        )
        let beforeInspection = try installer.inspect()

        let result = try installer.install(now: now)
        let wrapper = try String(contentsOf: wrapperURL, encoding: .utf8)
        let afterInspection = try installer.inspect()

        #expect(beforeInspection.mode == .wrapper)
        #expect(!beforeInspection.wrapperUsesExpectedHelper)
        #expect(!beforeInspection.isConfigured)
        #expect(result.mode == .alreadyConfigured)
        #expect(result.backupURL == nil)
        #expect(wrapper.contains("antquota_helper='\(helperURL.path)'"))
        #expect(wrapper.contains("original_command='/tmp/existing '\"'\"'status'\"'\"''"))
        #expect(afterInspection.wrapperUsesExpectedHelper)
        #expect(afterInspection.isConfigured)
    }

    @Test("inspect reports missing settings as not configured")
    func inspectReportsMissingSettingsAsNotConfigured() throws {
        let root = try temporaryDirectory()
        let installer = ClaudeStatusLineInstaller(
            settingsURL: root.appendingPathComponent(".claude/settings.json"),
            wrapperURL: root.appendingPathComponent(".claude/antquota-statusline-wrapper.sh"),
            helperURL: root.appendingPathComponent(".build/release/antquota-claude-statusline")
        )

        let inspection = try installer.inspect()

        #expect(inspection.mode == .notConfigured)
        #expect(!inspection.helperExists)
        #expect(!inspection.wrapperExists)
        #expect(!inspection.isConfigured)
    }

    @Test("inspect reports direct configuration only when helper exists")
    func inspectReportsDirectConfigurationOnlyWhenHelperExists() throws {
        let root = try temporaryDirectory()
        let helperURL = root.appendingPathComponent(".build/release/antquota-claude-statusline")
        let settingsURL = root.appendingPathComponent(".claude/settings.json")
        try FileManager.default.createDirectory(
            at: settingsURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: helperURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try """
        {
          "statusLine": {
            "type": "command",
            "command": "\(helperURL.path)"
          }
        }
        """.write(to: settingsURL, atomically: true, encoding: .utf8)

        let installer = ClaudeStatusLineInstaller(
            settingsURL: settingsURL,
            wrapperURL: root.appendingPathComponent(".claude/antquota-statusline-wrapper.sh"),
            helperURL: helperURL
        )
        var inspection = try installer.inspect()
        #expect(inspection.mode == .direct)
        #expect(!inspection.helperExists)
        #expect(!inspection.isConfigured)

        FileManager.default.createFile(atPath: helperURL.path, contents: Data())
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helperURL.path)

        inspection = try installer.inspect()
        #expect(inspection.mode == .direct)
        #expect(inspection.helperExists)
        #expect(inspection.isConfigured)
    }

    @Test("inspect reports custom status line commands")
    func inspectReportsCustomStatusLineCommands() throws {
        let root = try temporaryDirectory()
        let claudeDirectory = root.appendingPathComponent(".claude", isDirectory: true)
        try FileManager.default.createDirectory(at: claudeDirectory, withIntermediateDirectories: true)
        let settingsURL = claudeDirectory.appendingPathComponent("settings.json")
        try """
        {
          "statusLine": {
            "type": "command",
            "command": "/usr/local/bin/current-status"
          }
        }
        """.write(to: settingsURL, atomically: true, encoding: .utf8)

        let installer = ClaudeStatusLineInstaller(
            settingsURL: settingsURL,
            wrapperURL: claudeDirectory.appendingPathComponent("antquota-statusline-wrapper.sh"),
            helperURL: root.appendingPathComponent(".build/release/antquota-claude-statusline")
        )

        let inspection = try installer.inspect()

        #expect(inspection.mode == .custom(command: "/usr/local/bin/current-status"))
        #expect(!inspection.isConfigured)
    }

    @Test("wrapper script escapes single quotes in original command")
    func wrapperScriptEscapesSingleQuotesInOriginalCommand() {
        let script = ClaudeStatusLineInstaller.wrapperScript(
            helperPath: "/tmp/antquota helper",
            originalCommand: "/tmp/existing 'status'"
        )

        #expect(script.contains("antquota_helper='/tmp/antquota helper'"))
        #expect(script.contains("original_command='/tmp/existing '\"'\"'status'\"'\"''"))
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AntQuotaClaudeInstallerTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func readJSON(_ url: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: url)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}
