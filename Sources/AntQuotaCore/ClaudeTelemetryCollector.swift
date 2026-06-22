import Foundation

public actor ClaudeTelemetryStore {
    private var cumulativeSeries: [String: Double] = [:]
    private var deltaTotals: [ClaudeTelemetryMetricKind: Double] = [:]
    private var lastObservedAt: Date?

    public init() {}

    public func record(_ samples: [ClaudeTelemetryMetricSample]) {
        for sample in samples {
            switch sample.temporality {
            case .delta:
                deltaTotals[sample.kind, default: 0] += sample.value
            case .cumulative, .unspecified:
                cumulativeSeries[sample.seriesKey] = sample.value
            }

            if lastObservedAt == nil || sample.observedAt > lastObservedAt! {
                lastObservedAt = sample.observedAt
            }
        }
    }

    public func snapshot(now: Date = Date(), staleAfter: TimeInterval = 5 * 60) -> ProviderCollectionResult {
        let tokenTotal = total(for: .tokens)
        let costTotal = total(for: .costUSD)

        guard tokenTotal > 0 || costTotal > 0, let observedAt = lastObservedAt else {
            return .failure(ProviderCollectionFailure(
                provider: .claudeCode,
                reason: .sourceMissing,
                source: .localService(name: "Claude Code OTel"),
                observedAt: now,
                message: "No Claude OTel metrics received"
            ))
        }

        let isStale = now.timeIntervalSince(observedAt) > staleAfter

        return .snapshot(ProviderQuotaSnapshot(
            provider: .claudeCode,
            used: QuotaAmount(tokens: Int(tokenTotal.rounded())),
            costUSD: costTotal > 0 ? costTotal : nil,
            evidence: isStale ? .stale : .live,
            source: .localService(name: "Claude Code OTel"),
            observedAt: observedAt,
            warnings: isStale ? [.sourceStale] : []
        ))
    }

    private func total(for kind: ClaudeTelemetryMetricKind) -> Double {
        let cumulativeTotal = cumulativeSeries
            .filter { key, _ in key.hasPrefix("\(kind.rawValue)|") }
            .map(\.value)
            .reduce(0, +)

        return cumulativeTotal + deltaTotals[kind, default: 0]
    }
}

public struct ClaudeTelemetryCollector: QuotaProviderCollector {
    public let provider: Provider = .claudeCode

    private let store: ClaudeTelemetryStore
    private let staleAfter: TimeInterval
    private let nowProvider: @Sendable () -> Date

    public init(
        store: ClaudeTelemetryStore,
        staleAfter: TimeInterval = 5 * 60,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.store = store
        self.staleAfter = max(60, staleAfter)
        self.nowProvider = nowProvider
    }

    public func collect() async -> ProviderCollectionResult {
        await store.snapshot(now: nowProvider(), staleAfter: staleAfter)
    }
}

public enum ClaudeTelemetryMetricKind: String, Sendable {
    case tokens
    case costUSD
}

public enum ClaudeTelemetryTemporality: Sendable {
    case unspecified
    case delta
    case cumulative
}

public struct ClaudeTelemetryMetricSample: Sendable {
    public let kind: ClaudeTelemetryMetricKind
    public let value: Double
    public let seriesKey: String
    public let temporality: ClaudeTelemetryTemporality
    public let observedAt: Date

    public init(
        kind: ClaudeTelemetryMetricKind,
        value: Double,
        seriesKey: String,
        temporality: ClaudeTelemetryTemporality,
        observedAt: Date
    ) {
        self.kind = kind
        self.value = max(0, value)
        self.seriesKey = seriesKey
        self.temporality = temporality
        self.observedAt = observedAt
    }
}
