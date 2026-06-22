import Foundation
import Testing

@testable import AntQuotaCore

@Suite("CodexSessionQuotaCollector")
struct CodexSessionQuotaCollectorTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("missing sessions directory reports source missing")
    func missingSessionsDirectoryReportsSourceMissing() async throws {
        let collector = CodexSessionQuotaCollector(
            sessionsRootURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("AntQuotaMissing-\(UUID().uuidString)", isDirectory: true),
            nowProvider: { now }
        )

        let result = await collector.collect()

        guard case .failure(let failure) = result else {
            Issue.record("Expected source missing failure")
            return
        }
        #expect(failure.provider == .codex)
        #expect(failure.reason == .sourceMissing)
    }

    @Test("rate limit JSONL maps to Codex snapshot")
    func rateLimitJSONLMapsToCodexSnapshot() async throws {
        let root = try temporarySessionsRoot()
        let sourceURL = try writeSession(
            in: root,
            filename: "rollout.jsonl",
            contents: """
            {"timestamp":"2027-01-15T09:00:00Z","payload":{"timestamp":"2027-01-15T09:01:00Z","rate_limits":{"primary":{"used_percent":4.0,"resets_at":1800001800,"window_minutes":300},"secondary":{"used_percent":9.0,"resets_at":1800100000,"window_minutes":10080}}}}
            """
        )

        let collector = CodexSessionQuotaCollector(
            sessionsRootURL: root,
            staleAfter: 10 * 60,
            nowProvider: { Date(timeIntervalSince1970: 1_800_000_100) }
        )

        let result = await collector.collect()

        guard case .snapshot(let snapshot) = result else {
            Issue.record("Expected snapshot")
            return
        }
        #expect(snapshot.provider == .codex)
        #expect(abs((snapshot.percentUsed ?? 0) - 0.09) < 0.0001)
        #expect(snapshot.resetAt == Date(timeIntervalSince1970: 1_800_100_000))
        #expect(snapshot.evidence == .live)
        guard case .localFile(let sourcePath) = snapshot.source else {
            Issue.record("Expected local file source")
            return
        }
        #expect(URL(fileURLWithPath: sourcePath).resolvingSymlinksInPath().path == sourceURL.resolvingSymlinksInPath().path)
    }

    @Test("fractional used percent remains fractional")
    func fractionalUsedPercentRemainsFractional() async throws {
        let root = try temporarySessionsRoot()
        try writeSession(
            in: root,
            filename: "rollout.jsonl",
            contents: """
            {"timestamp":1800000000,"payload":{"rate_limits":{"primary":{"used_percent":0.42,"resets_at":1800001800,"window_minutes":300}}}}
            """
        )

        let collector = CodexSessionQuotaCollector(
            sessionsRootURL: root,
            nowProvider: { now }
        )

        let result = await collector.collect()

        guard case .snapshot(let snapshot) = result else {
            Issue.record("Expected snapshot")
            return
        }
        #expect(abs((snapshot.percentUsed ?? 0) - 0.42) < 0.0001)
    }

    @Test("old rate limit event maps to stale snapshot")
    func oldRateLimitEventMapsToStaleSnapshot() async throws {
        let root = try temporarySessionsRoot()
        try writeSession(
            in: root,
            filename: "rollout.jsonl",
            contents: """
            {"timestamp":1799999000,"payload":{"rate_limits":{"primary":{"used_percent":55.0,"resets_at":1800001800,"window_minutes":300}}}}
            """
        )

        let collector = CodexSessionQuotaCollector(
            sessionsRootURL: root,
            staleAfter: 5 * 60,
            nowProvider: { now }
        )

        let result = await collector.collect()

        guard case .snapshot(let snapshot) = result else {
            Issue.record("Expected stale snapshot")
            return
        }
        #expect(snapshot.evidence == .stale)
        #expect(snapshot.warnings == [.sourceStale])
    }

    @Test("latest event across recent files wins")
    func latestEventAcrossRecentFilesWins() async throws {
        let root = try temporarySessionsRoot()
        try writeSession(
            in: root,
            filename: "older.jsonl",
            contents: """
            {"timestamp":1799999900,"payload":{"rate_limits":{"primary":{"used_percent":95.0,"resets_at":1800001800,"window_minutes":300}}}}
            """
        )
        try writeSession(
            in: root,
            filename: "newer.jsonl",
            contents: """
            {"timestamp":1800000000,"payload":{"rate_limits":{"primary":{"used_percent":12.0,"resets_at":1800001800,"window_minutes":300}}}}
            """
        )

        let collector = CodexSessionQuotaCollector(
            sessionsRootURL: root,
            maxFilesToScan: 10,
            nowProvider: { now }
        )

        let result = await collector.collect()

        guard case .snapshot(let snapshot) = result else {
            Issue.record("Expected snapshot")
            return
        }
        #expect(abs((snapshot.percentUsed ?? 0) - 0.12) < 0.0001)
    }

    private func temporarySessionsRoot() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AntQuotaCodexTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    @discardableResult
    private func writeSession(in root: URL, filename: String, contents: String) throws -> URL {
        let dateDirectory = root
            .appendingPathComponent("2027", isDirectory: true)
            .appendingPathComponent("01", isDirectory: true)
            .appendingPathComponent("15", isDirectory: true)
        try FileManager.default.createDirectory(at: dateDirectory, withIntermediateDirectories: true)

        let fileURL = dateDirectory.appendingPathComponent(filename)
        try contents.write(to: fileURL, atomically: true, encoding: .utf8)
        return fileURL
    }
}
