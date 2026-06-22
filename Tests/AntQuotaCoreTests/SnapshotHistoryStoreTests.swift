import Foundation
import Testing

@testable import AntQuotaCore

@Suite("SnapshotHistoryStore")
struct SnapshotHistoryStoreTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("records non-fixture snapshots as detailed history")
    func recordsNonFixtureSnapshotsAsDetailedHistory() throws {
        let store = SnapshotHistoryStore(fileURL: try temporaryStoreURL())
        let snapshot = ProviderQuotaSnapshot(
            provider: .claudeCode,
            percentUsed: 0.42,
            evidence: .live,
            source: .localFile(path: "/tmp/claude-code.json"),
            observedAt: now
        )

        try store.recordSnapshots(from: [.snapshot(snapshot)], now: now)
        let history = store.loadHistory(now: now)

        #expect(history.detailedSnapshots.count == 1)
        #expect(history.detailedSnapshots.first?.provider == .claudeCode)
        #expect(history.detailedSnapshots.first?.percentUsed == 0.42)
        #expect(history.dailyAggregates.isEmpty)
    }

    @Test("fixture snapshots are ignored")
    func fixtureSnapshotsAreIgnored() throws {
        let storeURL = try temporaryStoreURL()
        let store = SnapshotHistoryStore(fileURL: storeURL)
        let fixture = ProviderQuotaSnapshot(
            provider: .codex,
            percentUsed: 0.50,
            evidence: .live,
            source: .fixture,
            observedAt: now
        )

        try store.recordSnapshots(from: [.snapshot(fixture)], now: now)

        #expect(store.loadHistory(now: now).detailedSnapshots.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: storeURL.path))
    }

    @Test("duplicate snapshots are not recorded twice")
    func duplicateSnapshotsAreNotRecordedTwice() throws {
        let store = SnapshotHistoryStore(fileURL: try temporaryStoreURL())
        let snapshot = ProviderQuotaSnapshot(
            provider: .codex,
            percentUsed: 0.33,
            evidence: .live,
            source: .localFile(path: "/tmp/codex.json"),
            observedAt: now
        )

        try store.recordSnapshots(from: [.snapshot(snapshot)], now: now)
        try store.recordSnapshots(from: [.snapshot(snapshot)], now: now)

        #expect(store.loadHistory(now: now).detailedSnapshots.count == 1)
    }

    @Test("snapshots older than detailed retention roll into daily aggregate")
    func oldSnapshotsRollIntoDailyAggregate() throws {
        let store = SnapshotHistoryStore(
            fileURL: try temporaryStoreURL(),
            detailedRetention: 14 * 24 * 60 * 60,
            aggregateRetention: 90 * 24 * 60 * 60
        )
        let old = ProviderQuotaSnapshot(
            provider: .claudeCode,
            percentUsed: 0.61,
            evidence: .live,
            source: .localFile(path: "/tmp/claude-code.json"),
            observedAt: now.addingTimeInterval(-15 * 24 * 60 * 60)
        )
        let recent = ProviderQuotaSnapshot(
            provider: .claudeCode,
            percentUsed: 0.22,
            evidence: .live,
            source: .localFile(path: "/tmp/claude-code.json"),
            observedAt: now.addingTimeInterval(-60)
        )

        try store.recordSnapshots(from: [.snapshot(old), .snapshot(recent)], now: now)
        let history = store.loadHistory(now: now)

        #expect(history.detailedSnapshots.map(\.percentUsed) == [0.22])
        #expect(history.dailyAggregates.count == 1)
        #expect(history.dailyAggregates.first?.provider == .claudeCode)
        #expect(history.dailyAggregates.first?.maxPercentUsed == 0.61)
        #expect(history.dailyAggregates.first?.sampleCount == 1)
    }

    @Test("aggregates older than aggregate retention are dropped")
    func oldAggregatesAreDropped() throws {
        let store = SnapshotHistoryStore(
            fileURL: try temporaryStoreURL(),
            detailedRetention: 14 * 24 * 60 * 60,
            aggregateRetention: 90 * 24 * 60 * 60
        )
        let old = ProviderQuotaSnapshot(
            provider: .codex,
            percentUsed: 0.91,
            evidence: .live,
            source: .localFile(path: "/tmp/codex.json"),
            observedAt: now.addingTimeInterval(-91 * 24 * 60 * 60)
        )

        try store.recordSnapshots(from: [.snapshot(old)], now: now)
        let history = store.loadHistory(now: now)

        #expect(history.detailedSnapshots.isEmpty)
        #expect(history.dailyAggregates.isEmpty)
    }

    @Test("summary groups detailed and aggregate history by provider")
    func summaryGroupsHistoryByProvider() throws {
        let history = SnapshotHistory(
            detailedSnapshots: [
                try #require(HistoricalQuotaSnapshot(ProviderQuotaSnapshot(
                    provider: .claudeCode,
                    percentUsed: 0.24,
                    evidence: .live,
                    source: .localFile(path: "/tmp/claude-code.json"),
                    observedAt: now.addingTimeInterval(-120)
                ))),
                try #require(HistoricalQuotaSnapshot(ProviderQuotaSnapshot(
                    provider: .claudeCode,
                    percentUsed: 0.51,
                    evidence: .live,
                    source: .localFile(path: "/tmp/claude-code.json"),
                    observedAt: now.addingTimeInterval(-60)
                )))
            ],
            dailyAggregates: [
                DailyQuotaAggregate(
                    provider: .claudeCode,
                    dayStart: now.addingTimeInterval(-20 * 24 * 60 * 60),
                    maxPercentUsed: 0.72,
                    sampleCount: 3,
                    lastObservedAt: now.addingTimeInterval(-20 * 24 * 60 * 60)
                ),
                DailyQuotaAggregate(
                    provider: .codex,
                    dayStart: now.addingTimeInterval(-24 * 60 * 60),
                    maxPercentUsed: 0.35,
                    sampleCount: 2,
                    lastObservedAt: now.addingTimeInterval(-24 * 60 * 60)
                )
            ]
        )

        let summary = SnapshotHistorySummary(history: history)
        let claude = try #require(summary.providerSummaries.first { $0.provider == .claudeCode })
        let codex = try #require(summary.providerSummaries.first { $0.provider == .codex })

        #expect(summary.providerSummaries.map(\.provider) == [.claudeCode, .codex])
        #expect(claude.detailedSampleCount == 2)
        #expect(claude.aggregateSampleCount == 3)
        #expect(claude.sampleCount == 5)
        #expect(claude.latestPercentUsed == 0.51)
        #expect(claude.maxPercentUsed == 0.72)
        #expect(codex.latestPercentUsed == nil)
        #expect(codex.maxPercentUsed == 0.35)
    }

    @Test("clear removes history file")
    func clearRemovesHistoryFile() throws {
        let store = SnapshotHistoryStore(fileURL: try temporaryStoreURL())
        let snapshot = ProviderQuotaSnapshot(
            provider: .codex,
            percentUsed: 0.39,
            evidence: .live,
            source: .localFile(path: "/tmp/codex.json"),
            observedAt: now
        )

        try store.recordSnapshots(from: [.snapshot(snapshot)], now: now)
        try store.clear()

        #expect(store.loadHistory(now: now).detailedSnapshots.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
    }

    private func temporaryStoreURL() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AntQuotaSnapshotHistoryStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("history.json")
    }
}
