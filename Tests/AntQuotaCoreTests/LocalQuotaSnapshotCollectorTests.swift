import Foundation
import Testing

@testable import AntQuotaCore

@Suite("LocalQuotaSnapshotCollector")
struct LocalQuotaSnapshotCollectorTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("missing file reports source missing")
    func missingFileReportsSourceMissing() async throws {
        let collector = LocalQuotaSnapshotCollector(
            provider: .codex,
            sourceURL: try temporarySourceURL(filename: "missing.json"),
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

    @Test("valid percent JSON maps to snapshot")
    func validPercentJSONMapsToSnapshot() async throws {
        let sourceURL = try temporarySourceURL()
        try """
        {
          "provider": "claudeCode",
          "percentUsed": 0.78,
          "resetAt": "2027-01-15T10:30:00Z",
          "observedAt": "2027-01-15T09:00:00Z",
          "evidence": "live"
        }
        """.write(to: sourceURL, atomically: true, encoding: .utf8)

        let collector = LocalQuotaSnapshotCollector(
            provider: .claudeCode,
            sourceURL: sourceURL,
            nowProvider: { now }
        )

        let result = await collector.collect()

        guard case .snapshot(let snapshot) = result else {
            Issue.record("Expected snapshot")
            return
        }
        #expect(snapshot.provider == .claudeCode)
        #expect(snapshot.percentUsed == 0.78)
        #expect(snapshot.evidence == .live)
        #expect(snapshot.source == .localFile(path: sourceURL.path))
    }

    @Test("token counts compute percent used")
    func tokenCountsComputePercentUsed() async throws {
        let sourceURL = try temporarySourceURL()
        try """
        {
          "provider": "codex",
          "usedTokens": 450,
          "tokenLimit": 1000,
          "observedAt": 1800000000,
          "evidence": "localEstimate"
        }
        """.write(to: sourceURL, atomically: true, encoding: .utf8)

        let collector = LocalQuotaSnapshotCollector(
            provider: .codex,
            sourceURL: sourceURL,
            nowProvider: { now }
        )

        let result = await collector.collect()

        guard case .snapshot(let snapshot) = result else {
            Issue.record("Expected snapshot")
            return
        }
        #expect(snapshot.used == QuotaAmount(tokens: 450))
        #expect(snapshot.limit == QuotaAmount(tokens: 1000))
        #expect(abs((snapshot.percentUsed ?? 0) - 0.45) < 0.0001)
        #expect(snapshot.evidence == .localEstimate)
    }

    @Test("quota windows compute percent used")
    func quotaWindowsComputePercentUsed() async throws {
        let sourceURL = try temporarySourceURL()
        try """
        {
          "provider": "claudeCode",
          "observedAt": 1800000000,
          "evidence": "live",
          "windows": [
            {
              "kind": "five_hour",
              "percentUsed": 0.31,
              "resetAt": 1800003600
            },
            {
              "kind": "seven_day",
              "percentUsed": 0.62,
              "resetAt": 1800604800
            }
          ]
        }
        """.write(to: sourceURL, atomically: true, encoding: .utf8)

        let collector = LocalQuotaSnapshotCollector(
            provider: .claudeCode,
            sourceURL: sourceURL,
            nowProvider: { now }
        )

        let result = await collector.collect()

        guard case .snapshot(let snapshot) = result else {
            Issue.record("Expected snapshot")
            return
        }
        #expect(abs((snapshot.percentUsed ?? 0) - 0.62) < 0.0001)
        #expect(snapshot.resetAt == Date(timeIntervalSince1970: 1_800_604_800))
        #expect(snapshot.windows.map(\.kind) == [.fiveHour, .sevenDay])
    }

    @Test("old observedAt marks source stale")
    func oldObservedAtMarksSourceStale() async throws {
        let sourceURL = try temporarySourceURL()
        try """
        {
          "provider": "claudeCode",
          "percentUsed": 0.42,
          "observedAt": 1799999000,
          "evidence": "live"
        }
        """.write(to: sourceURL, atomically: true, encoding: .utf8)

        let collector = LocalQuotaSnapshotCollector(
            provider: .claudeCode,
            sourceURL: sourceURL,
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

    @Test("malformed JSON reports parse error")
    func malformedJSONReportsParseError() async throws {
        let sourceURL = try temporarySourceURL()
        try "{".write(to: sourceURL, atomically: true, encoding: .utf8)

        let collector = LocalQuotaSnapshotCollector(
            provider: .codex,
            sourceURL: sourceURL,
            nowProvider: { now }
        )

        let result = await collector.collect()

        guard case .failure(let failure) = result else {
            Issue.record("Expected parse failure")
            return
        }
        #expect(failure.reason == .parseError)
    }

    @Test("fallback collector uses fallback only for source missing")
    func fallbackCollectorUsesFallbackOnlyForSourceMissing() async throws {
        let fallbackSnapshot = ProviderQuotaSnapshot(
            provider: .claudeCode,
            percentUsed: 0.25,
            evidence: .localEstimate,
            source: .fixture,
            observedAt: now
        )
        let collector = FallbackQuotaProviderCollector(
            primary: LocalQuotaSnapshotCollector(
                provider: .claudeCode,
                sourceURL: try temporarySourceURL(filename: "missing.json"),
                nowProvider: { now }
            ),
            fallback: FixtureQuotaProviderCollector(
                provider: .claudeCode,
                result: .snapshot(fallbackSnapshot)
            )
        )

        let result = await collector.collect()

        guard case .snapshot(let snapshot) = result else {
            Issue.record("Expected fallback snapshot")
            return
        }
        #expect(snapshot.source == UsageSource.fixture)
        #expect(snapshot.percentUsed == 0.25)
    }

    private func temporarySourceURL(filename: String = "quota.json") throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AntQuotaTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent(filename)
    }
}
