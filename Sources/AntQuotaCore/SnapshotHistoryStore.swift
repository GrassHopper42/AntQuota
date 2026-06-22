import Foundation

public struct SnapshotHistory: Equatable, Sendable {
    public let detailedSnapshots: [HistoricalQuotaSnapshot]
    public let dailyAggregates: [DailyQuotaAggregate]

    public init(
        detailedSnapshots: [HistoricalQuotaSnapshot],
        dailyAggregates: [DailyQuotaAggregate]
    ) {
        self.detailedSnapshots = detailedSnapshots
        self.dailyAggregates = dailyAggregates
    }
}

public struct SnapshotHistorySummary: Equatable, Sendable {
    public static let empty = SnapshotHistorySummary(providerSummaries: [])

    public let providerSummaries: [ProviderHistorySummary]

    public init(providerSummaries: [ProviderHistorySummary]) {
        self.providerSummaries = providerSummaries
    }

    public init(history: SnapshotHistory) {
        let detailedByProvider = Dictionary(grouping: history.detailedSnapshots, by: \.provider)
        let aggregatesByProvider = Dictionary(grouping: history.dailyAggregates, by: \.provider)

        providerSummaries = Provider.allCases.compactMap { provider in
            let detailed = detailedByProvider[provider] ?? []
            let aggregates = aggregatesByProvider[provider] ?? []
            return ProviderHistorySummary(
                provider: provider,
                detailedSnapshots: detailed,
                dailyAggregates: aggregates
            )
        }
    }

    public var isEmpty: Bool {
        providerSummaries.isEmpty
    }
}

public struct ProviderHistorySummary: Equatable, Identifiable, Sendable {
    public var id: Provider { provider }

    public let provider: Provider
    public let detailedSampleCount: Int
    public let aggregateSampleCount: Int
    public let latestObservedAt: Date?
    public let latestPercentUsed: Double?
    public let maxPercentUsed: Double?

    public init?(
        provider: Provider,
        detailedSnapshots: [HistoricalQuotaSnapshot],
        dailyAggregates: [DailyQuotaAggregate]
    ) {
        guard !detailedSnapshots.isEmpty || !dailyAggregates.isEmpty else {
            return nil
        }

        let latestSnapshot = detailedSnapshots.max { lhs, rhs in
            lhs.observedAt < rhs.observedAt
        }
        let latestAggregate = dailyAggregates.max { lhs, rhs in
            lhs.lastObservedAt < rhs.lastObservedAt
        }
        let latestCandidates = [
            latestSnapshot?.observedAt,
            latestAggregate?.lastObservedAt
        ].compactMap { $0 }

        self.provider = provider
        detailedSampleCount = detailedSnapshots.count
        aggregateSampleCount = dailyAggregates.reduce(0) { $0 + $1.sampleCount }
        latestObservedAt = latestCandidates.max()
        latestPercentUsed = latestSnapshot?.percentUsed
        maxPercentUsed = (
            detailedSnapshots.compactMap(\.percentUsed)
                + dailyAggregates.compactMap(\.maxPercentUsed)
        ).max()
    }

    public var sampleCount: Int {
        detailedSampleCount + aggregateSampleCount
    }
}

public struct HistoricalQuotaSnapshot: Equatable, Codable, Sendable {
    public let provider: Provider
    public let usedTokens: Int?
    public let tokenLimit: Int?
    public let percentUsed: Double?
    public let resetAt: Date?
    public let windows: [QuotaWindowSnapshot]
    public let observedAt: Date
    public let evidence: EvidenceLevel
    public let source: HistoricalUsageSource

    public init?(_ snapshot: ProviderQuotaSnapshot) {
        guard let source = HistoricalUsageSource(snapshot.source) else {
            return nil
        }

        provider = snapshot.provider
        usedTokens = snapshot.used?.tokens
        tokenLimit = snapshot.limit?.tokens
        percentUsed = snapshot.percentUsed
        resetAt = snapshot.resetAt
        windows = snapshot.windows
        observedAt = snapshot.observedAt
        evidence = snapshot.evidence
        self.source = source
    }

    var identity: String {
        [
            provider.rawValue,
            source.value,
            String(observedAt.timeIntervalSince1970),
            percentUsed.map { String($0) } ?? "nil"
        ].joined(separator: "|")
    }
}

public struct DailyQuotaAggregate: Equatable, Codable, Sendable {
    public let provider: Provider
    public let dayStart: Date
    public let maxPercentUsed: Double?
    public let sampleCount: Int
    public let lastObservedAt: Date

    public init(
        provider: Provider,
        dayStart: Date,
        maxPercentUsed: Double?,
        sampleCount: Int,
        lastObservedAt: Date
    ) {
        self.provider = provider
        self.dayStart = dayStart
        self.maxPercentUsed = maxPercentUsed.map { max(0, $0) }
        self.sampleCount = max(0, sampleCount)
        self.lastObservedAt = lastObservedAt
    }

    func merged(with snapshot: HistoricalQuotaSnapshot) -> DailyQuotaAggregate {
        DailyQuotaAggregate(
            provider: provider,
            dayStart: dayStart,
            maxPercentUsed: [maxPercentUsed, snapshot.percentUsed].compactMap { $0 }.max(),
            sampleCount: sampleCount + 1,
            lastObservedAt: max(lastObservedAt, snapshot.observedAt)
        )
    }
}

public struct HistoricalUsageSource: Equatable, Codable, Sendable {
    public let kind: Kind
    public let value: String

    public init?(_ source: UsageSource) {
        switch source {
        case .localFile(let path):
            kind = .localFile
            value = path
        case .fixture, .none:
            return nil
        }
    }

    public enum Kind: String, Codable, Sendable {
        case localFile
    }
}

public struct SnapshotHistoryStore: Sendable {
    public let fileURL: URL
    public let detailedRetention: TimeInterval
    public let aggregateRetention: TimeInterval

    public init(
        fileURL: URL,
        detailedRetention: TimeInterval = 14 * 24 * 60 * 60,
        aggregateRetention: TimeInterval = 90 * 24 * 60 * 60
    ) {
        self.fileURL = fileURL
        self.detailedRetention = max(24 * 60 * 60, detailedRetention)
        self.aggregateRetention = max(self.detailedRetention, aggregateRetention)
    }

    public func loadHistory(now: Date = Date()) -> SnapshotHistory {
        guard let payload = try? loadPayload() else {
            return SnapshotHistory(detailedSnapshots: [], dailyAggregates: [])
        }

        return SnapshotHistory(
            detailedSnapshots: payload.detailedSnapshots.filter { snapshot in
                now.timeIntervalSince(snapshot.observedAt) <= detailedRetention
            },
            dailyAggregates: payload.dailyAggregates.filter { aggregate in
                now.timeIntervalSince(aggregate.dayStart) <= aggregateRetention
            }
        )
    }

    public func recordSnapshots(from results: [ProviderCollectionResult], now: Date = Date()) throws {
        let newSnapshots = results.compactMap { result -> HistoricalQuotaSnapshot? in
            guard case .snapshot(let snapshot) = result else {
                return nil
            }
            return HistoricalQuotaSnapshot(snapshot)
        }

        guard !newSnapshots.isEmpty else {
            return
        }

        let existing = (try? loadPayload()) ?? SnapshotHistoryPayload.empty
        let combinedDetailed = deduplicated(existing.detailedSnapshots + newSnapshots)
        let detailedCutoff = now.addingTimeInterval(-detailedRetention)
        let aggregateCutoff = now.addingTimeInterval(-aggregateRetention)

        let retainedDetailed = combinedDetailed
            .filter { $0.observedAt >= detailedCutoff }
            .sortedByProviderAndObservedAt()
        let agedSnapshots = combinedDetailed.filter { snapshot in
            snapshot.observedAt < detailedCutoff && snapshot.observedAt >= aggregateCutoff
        }

        let retainedAggregates = existing.dailyAggregates.filter { aggregate in
            aggregate.dayStart >= dayStart(for: aggregateCutoff)
        }
        let aggregates = aggregate(
            snapshots: agedSnapshots,
            into: retainedAggregates
        )

        let payload = SnapshotHistoryPayload(
            schemaVersion: SnapshotHistoryPayload.currentSchemaVersion,
            detailedSnapshots: retainedDetailed,
            dailyAggregates: aggregates
        )

        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        let data = try Self.makeEncoder().encode(payload)
        try data.write(to: fileURL, options: .atomic)
    }

    public func clear() throws {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return
        }

        try FileManager.default.removeItem(at: fileURL)
    }

    private func deduplicated(_ snapshots: [HistoricalQuotaSnapshot]) -> [HistoricalQuotaSnapshot] {
        var seen: Set<String> = []
        var unique: [HistoricalQuotaSnapshot] = []
        unique.reserveCapacity(snapshots.count)

        for snapshot in snapshots {
            guard !seen.contains(snapshot.identity) else {
                continue
            }
            seen.insert(snapshot.identity)
            unique.append(snapshot)
        }

        return unique
    }

    private func aggregate(
        snapshots: [HistoricalQuotaSnapshot],
        into existingAggregates: [DailyQuotaAggregate]
    ) -> [DailyQuotaAggregate] {
        var aggregatesByKey = Dictionary(uniqueKeysWithValues: existingAggregates.map { aggregate in
            (aggregate.key, aggregate)
        })

        for snapshot in snapshots {
            let dayStart = dayStart(for: snapshot.observedAt)
            let key = DailyQuotaAggregate.key(provider: snapshot.provider, dayStart: dayStart)
            if let existing = aggregatesByKey[key] {
                aggregatesByKey[key] = existing.merged(with: snapshot)
            } else {
                aggregatesByKey[key] = DailyQuotaAggregate(
                    provider: snapshot.provider,
                    dayStart: dayStart,
                    maxPercentUsed: snapshot.percentUsed,
                    sampleCount: 1,
                    lastObservedAt: snapshot.observedAt
                )
            }
        }

        return aggregatesByKey.values.sorted {
            if $0.dayStart == $1.dayStart {
                return $0.provider.rawValue < $1.provider.rawValue
            }
            return $0.dayStart < $1.dayStart
        }
    }

    private func loadPayload() throws -> SnapshotHistoryPayload {
        let data = try Data(contentsOf: fileURL)
        return try Self.makeDecoder().decode(SnapshotHistoryPayload.self, from: data)
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()

            if let seconds = try? container.decode(Double.self) {
                return Date(timeIntervalSince1970: seconds)
            }

            let string = try container.decode(String.self)
            if let date = parseDate(string) {
                return date
            }

            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Expected ISO 8601 date string or Unix timestamp"
            )
        }
        return decoder
    }

    private static func parseDate(_ string: String) -> Date? {
        let fractionalFormatter = ISO8601DateFormatter()
        fractionalFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        if let date = fractionalFormatter.date(from: string) {
            return date
        }

        return ISO8601DateFormatter().date(from: string)
    }

    private func dayStart(for date: Date) -> Date {
        Date(timeIntervalSince1970: floor(date.timeIntervalSince1970 / 86_400) * 86_400)
    }
}

private struct SnapshotHistoryPayload: Codable {
    static let currentSchemaVersion = 1
    static let empty = SnapshotHistoryPayload(
        schemaVersion: currentSchemaVersion,
        detailedSnapshots: [],
        dailyAggregates: []
    )

    let schemaVersion: Int
    let detailedSnapshots: [HistoricalQuotaSnapshot]
    let dailyAggregates: [DailyQuotaAggregate]
}

private extension DailyQuotaAggregate {
    var key: String {
        Self.key(provider: provider, dayStart: dayStart)
    }

    static func key(provider: Provider, dayStart: Date) -> String {
        "\(provider.rawValue)|\(dayStart.timeIntervalSince1970)"
    }
}

private extension Array where Element == HistoricalQuotaSnapshot {
    func sortedByProviderAndObservedAt() -> [HistoricalQuotaSnapshot] {
        sorted { lhs, rhs in
            if lhs.observedAt == rhs.observedAt {
                return lhs.provider.rawValue < rhs.provider.rawValue
            }
            return lhs.observedAt < rhs.observedAt
        }
    }
}
