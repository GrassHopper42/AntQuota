import Foundation

public struct LatestSnapshotStore: Sendable {
    public let fileURL: URL
    public let staleAfter: TimeInterval

    public init(fileURL: URL, staleAfter: TimeInterval = 5 * 60) {
        self.fileURL = fileURL
        self.staleAfter = max(60, staleAfter)
    }

    public func loadResults(now: Date = Date()) -> [ProviderCollectionResult] {
        guard let payload = try? loadPayload() else {
            return []
        }

        return payload.snapshots
            .compactMap { $0.snapshot(now: now, staleAfter: staleAfter) }
            .map(ProviderCollectionResult.snapshot)
            .sortedByProviderOrder()
    }

    public func saveSnapshots(from results: [ProviderCollectionResult]) throws {
        let newSnapshots = results.compactMap { result -> PersistedSnapshot? in
            guard case .snapshot(let snapshot) = result else {
                return nil
            }
            return PersistedSnapshot(snapshot: snapshot)
        }

        guard !newSnapshots.isEmpty else {
            return
        }

        let existing = (try? loadPayload().snapshots) ?? []
        var snapshotsByProvider = Dictionary(uniqueKeysWithValues: existing.map { ($0.provider, $0) })

        for snapshot in newSnapshots {
            snapshotsByProvider[snapshot.provider] = snapshot
        }

        let payload = LatestSnapshotPayload(
            schemaVersion: LatestSnapshotPayload.currentSchemaVersion,
            snapshots: Provider.allCases.compactMap { snapshotsByProvider[$0] }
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

    private func loadPayload() throws -> LatestSnapshotPayload {
        let data = try Data(contentsOf: fileURL)
        return try Self.makeDecoder().decode(LatestSnapshotPayload.self, from: data)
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
}

public struct LatestSnapshotCollector: QuotaProviderCollector {
    public let provider: Provider

    private let store: LatestSnapshotStore
    private let nowProvider: @Sendable () -> Date

    public init(
        provider: Provider,
        store: LatestSnapshotStore,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.provider = provider
        self.store = store
        self.nowProvider = nowProvider
    }

    public func collect() async -> ProviderCollectionResult {
        let now = nowProvider()
        if let result = store.loadResults(now: now).first(where: { $0.provider == provider }) {
            return result
        }

        return .failure(ProviderCollectionFailure(
            provider: provider,
            reason: .sourceMissing,
            source: .localFile(path: store.fileURL.path),
            observedAt: now,
            message: "No cached snapshot found at \(store.fileURL.path)"
        ))
    }
}

private struct LatestSnapshotPayload: Codable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let snapshots: [PersistedSnapshot]
}

private struct PersistedSnapshot: Codable {
    let provider: Provider
    let usedTokens: Int?
    let tokenLimit: Int?
    let percentUsed: Double?
    let resetAt: Date?
    let windows: [QuotaWindowSnapshot]?
    let observedAt: Date
    let evidence: EvidenceLevel
    let source: PersistedUsageSource

    init?(snapshot: ProviderQuotaSnapshot) {
        guard let source = PersistedUsageSource(snapshot.source) else {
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

    func snapshot(now: Date, staleAfter: TimeInterval) -> ProviderQuotaSnapshot? {
        guard let usageSource = source.usageSource else {
            return nil
        }

        let isStale = now.timeIntervalSince(observedAt) > staleAfter
        let warnings: [QuotaWarning] = isStale ? [.sourceStale] : []

        return ProviderQuotaSnapshot(
            provider: provider,
            used: usedTokens.map(QuotaAmount.init(tokens:)),
            limit: tokenLimit.map(QuotaAmount.init(tokens:)),
            percentUsed: percentUsed,
            resetAt: resetAt,
            windows: windows ?? [],
            evidence: isStale ? .stale : evidence,
            source: usageSource,
            observedAt: observedAt,
            warnings: warnings
        )
    }
}

private struct PersistedUsageSource: Codable {
    let kind: Kind
    let value: String

    init?(_ source: UsageSource) {
        switch source {
        case .localFile(let path):
            kind = .localFile
            value = path
        case .fixture, .none:
            return nil
        }
    }

    var usageSource: UsageSource? {
        switch kind {
        case .localFile:
            return .localFile(path: value)
        }
    }

    enum Kind: String, Codable {
        case localFile
    }
}

private extension Array where Element == ProviderCollectionResult {
    func sortedByProviderOrder() -> [ProviderCollectionResult] {
        sorted { lhs, rhs in
            let lhsIndex = Provider.allCases.firstIndex(of: lhs.provider) ?? 0
            let rhsIndex = Provider.allCases.firstIndex(of: rhs.provider) ?? 0
            return lhsIndex < rhsIndex
        }
    }
}
