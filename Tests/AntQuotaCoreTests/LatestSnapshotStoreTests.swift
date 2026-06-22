import Foundation
import Testing

@testable import AntQuotaCore

@Suite("LatestSnapshotStore")
struct LatestSnapshotStoreTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("saves and loads latest non-fixture snapshots")
    func savesAndLoadsLatestSnapshots() throws {
        let store = LatestSnapshotStore(fileURL: try temporaryStoreURL())
        let snapshot = ProviderQuotaSnapshot(
            provider: .claudeCode,
            windows: [
                QuotaWindowSnapshot(
                    kind: .fiveHour,
                    percentUsed: 0.42,
                    resetAt: now.addingTimeInterval(3600)
                )
            ],
            evidence: .live,
            source: .localFile(path: "/tmp/claude-code.json"),
            observedAt: now
        )

        try store.saveSnapshots(from: [.snapshot(snapshot)])
        let results = store.loadResults(now: now.addingTimeInterval(30))

        guard case .snapshot(let loaded)? = results.first else {
            Issue.record("Expected cached snapshot")
            return
        }

        #expect(loaded.provider == .claudeCode)
        #expect(loaded.percentUsed == 0.42)
        #expect(loaded.windows == [
            QuotaWindowSnapshot(
                kind: .fiveHour,
                percentUsed: 0.42,
                resetAt: now.addingTimeInterval(3600)
            )
        ])
        #expect(loaded.evidence == .live)
        #expect(loaded.source == .localFile(path: "/tmp/claude-code.json"))
    }

    @Test("old cached snapshots load as stale")
    func oldCachedSnapshotsLoadAsStale() throws {
        let store = LatestSnapshotStore(fileURL: try temporaryStoreURL(), staleAfter: 60)
        let snapshot = ProviderQuotaSnapshot(
            provider: .codex,
            percentUsed: 0.42,
            evidence: .live,
            source: .localFile(path: "/tmp/codex.json"),
            observedAt: now
        )

        try store.saveSnapshots(from: [.snapshot(snapshot)])
        let results = store.loadResults(now: now.addingTimeInterval(120))

        guard case .snapshot(let loaded)? = results.first else {
            Issue.record("Expected stale cached snapshot")
            return
        }

        #expect(loaded.evidence == .stale)
        #expect(loaded.warnings == [.sourceStale])
    }

    @Test("fixture snapshots are not persisted")
    func fixtureSnapshotsAreNotPersisted() throws {
        let store = LatestSnapshotStore(fileURL: try temporaryStoreURL())
        let fixture = ProviderQuotaSnapshot(
            provider: .claudeCode,
            percentUsed: 0.78,
            evidence: .live,
            source: .fixture,
            observedAt: now
        )

        try store.saveSnapshots(from: [.snapshot(fixture)])

        #expect(store.loadResults(now: now).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
    }

    @Test("saving one provider preserves other cached providers")
    func savingOneProviderPreservesOtherCachedProviders() throws {
        let store = LatestSnapshotStore(fileURL: try temporaryStoreURL())
        let claude = ProviderQuotaSnapshot(
            provider: .claudeCode,
            percentUsed: 0.20,
            evidence: .live,
            source: .localFile(path: "/tmp/claude-code.json"),
            observedAt: now
        )
        let codex = ProviderQuotaSnapshot(
            provider: .codex,
            percentUsed: 0.35,
            evidence: .live,
            source: .localFile(path: "/tmp/codex.json"),
            observedAt: now
        )

        try store.saveSnapshots(from: [.snapshot(claude)])
        try store.saveSnapshots(from: [.snapshot(codex)])

        let providers = store.loadResults(now: now).map(\.provider)
        #expect(providers == [.claudeCode, .codex])
    }

    @Test("clear removes latest snapshot cache")
    func clearRemovesLatestSnapshotCache() throws {
        let store = LatestSnapshotStore(fileURL: try temporaryStoreURL())
        let snapshot = ProviderQuotaSnapshot(
            provider: .claudeCode,
            percentUsed: 0.20,
            evidence: .live,
            source: .localFile(path: "/tmp/claude-code.json"),
            observedAt: now
        )

        try store.saveSnapshots(from: [.snapshot(snapshot)])
        try store.clear()

        #expect(store.loadResults(now: now).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
    }

    @Test("collector returns cached snapshot for requested provider")
    func collectorReturnsCachedSnapshotForRequestedProvider() async throws {
        let store = LatestSnapshotStore(fileURL: try temporaryStoreURL())
        let snapshot = ProviderQuotaSnapshot(
            provider: .codex,
            percentUsed: 0.61,
            evidence: .live,
            source: .localFile(path: "/tmp/codex.json"),
            observedAt: now
        )
        try store.saveSnapshots(from: [.snapshot(snapshot)])

        let collector = LatestSnapshotCollector(
            provider: .codex,
            store: store,
            nowProvider: { now }
        )
        let result = await collector.collect()

        guard case .snapshot(let loaded) = result else {
            Issue.record("Expected cached snapshot")
            return
        }

        #expect(loaded.provider == .codex)
        #expect(loaded.percentUsed == 0.61)
    }

    @Test("collector reports source missing when provider is not cached")
    func collectorReportsSourceMissingWhenProviderIsNotCached() async throws {
        let store = LatestSnapshotStore(fileURL: try temporaryStoreURL())
        let collector = LatestSnapshotCollector(
            provider: .claudeCode,
            store: store,
            nowProvider: { now }
        )

        let result = await collector.collect()

        guard case .failure(let failure) = result else {
            Issue.record("Expected missing cache failure")
            return
        }

        #expect(failure.reason == .sourceMissing)
        #expect(failure.source == .localFile(path: store.fileURL.path))
    }

    private func temporaryStoreURL() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AntQuotaLatestSnapshotStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("latest.json")
    }
}
