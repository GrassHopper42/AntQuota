import Foundation

public enum Provider: String, CaseIterable, Codable, Identifiable, Sendable {
    case claudeCode
    case codex

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .claudeCode:
            "Claude Code"
        case .codex:
            "Codex"
        }
    }

    public var compactName: String {
        switch self {
        case .claudeCode:
            "Claude"
        case .codex:
            "Codex"
        }
    }
}

public enum EvidenceLevel: String, CaseIterable, Codable, Sendable {
    case live
    case localEstimate
    case stale
    case unknown
    case unavailable

    public var displayName: String {
        switch self {
        case .live:
            "Live"
        case .localEstimate:
            "Local estimate"
        case .stale:
            "Stale"
        case .unknown:
            "Unknown"
        case .unavailable:
            "Unavailable"
        }
    }
}

public enum UsageSource: Equatable, Sendable {
    case fixture
    case localFile(path: String)
    case none

    public var displayName: String {
        switch self {
        case .fixture:
            "Fixture"
        case .localFile(let path):
            path
        case .none:
            "No source"
        }
    }
}

public enum QuotaWindowKind: String, CaseIterable, Codable, Sendable {
    case fiveHour = "five_hour"
    case sevenDay = "seven_day"
    case primary
    case secondary

    public var displayName: String {
        switch self {
        case .fiveHour:
            "5h"
        case .sevenDay:
            "7d"
        case .primary:
            "Primary"
        case .secondary:
            "Secondary"
        }
    }

    public var sortOrder: Int {
        switch self {
        case .fiveHour:
            0
        case .sevenDay:
            1
        case .primary:
            10
        case .secondary:
            11
        }
    }
}

public struct QuotaWindowSnapshot: Equatable, Codable, Sendable {
    public let kind: QuotaWindowKind
    public let percentUsed: Double
    public let resetAt: Date?

    public init(kind: QuotaWindowKind, percentUsed: Double, resetAt: Date? = nil) {
        self.kind = kind
        self.percentUsed = max(0, percentUsed)
        self.resetAt = resetAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            kind: try container.decode(QuotaWindowKind.self, forKey: .kind),
            percentUsed: try container.decode(Double.self, forKey: .percentUsed),
            resetAt: try container.decodeIfPresent(Date.self, forKey: .resetAt)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .kind)
        try container.encode(percentUsed, forKey: .percentUsed)
        try container.encodeIfPresent(resetAt, forKey: .resetAt)
    }

    private enum CodingKeys: String, CodingKey {
        case kind
        case percentUsed
        case resetAt
    }
}

public struct QuotaAmount: Equatable, Sendable {
    public let tokens: Int

    public init(tokens: Int) {
        self.tokens = max(0, tokens)
    }
}

public enum QuotaWarning: Equatable, Sendable {
    case nearLimit
    case overLimit
    case sourceStale
    case collectorFailure(ProviderCollectionFailureReason)
}

public struct ProviderQuotaSnapshot: Equatable, Sendable {
    public let provider: Provider
    public let used: QuotaAmount?
    public let limit: QuotaAmount?
    public let percentUsed: Double?
    public let resetAt: Date?
    public let windows: [QuotaWindowSnapshot]
    public let evidence: EvidenceLevel
    public let source: UsageSource
    public let observedAt: Date
    public let warnings: [QuotaWarning]

    public init(
        provider: Provider,
        used: QuotaAmount? = nil,
        limit: QuotaAmount? = nil,
        percentUsed: Double? = nil,
        resetAt: Date? = nil,
        windows: [QuotaWindowSnapshot] = [],
        evidence: EvidenceLevel,
        source: UsageSource,
        observedAt: Date,
        warnings: [QuotaWarning] = []
    ) {
        let sortedWindows = windows.sorted { lhs, rhs in
            if lhs.kind.sortOrder == rhs.kind.sortOrder {
                return lhs.kind.rawValue < rhs.kind.rawValue
            }
            return lhs.kind.sortOrder < rhs.kind.sortOrder
        }
        let highestWindow = sortedWindows.max { lhs, rhs in
            lhs.percentUsed < rhs.percentUsed
        }

        self.provider = provider
        self.used = used
        self.limit = limit
        self.percentUsed = percentUsed.map { max(0, $0) } ?? highestWindow?.percentUsed
        self.resetAt = resetAt ?? highestWindow?.resetAt
        self.windows = sortedWindows
        self.evidence = evidence
        self.source = source
        self.observedAt = observedAt
        self.warnings = warnings
    }
}

public enum ProviderCollectionFailureReason: String, CaseIterable, Sendable {
    case sourceMissing
    case permissionDenied
    case parseError
    case staleSource
    case unsupportedVersion
    case unknown

    public var displayName: String {
        switch self {
        case .sourceMissing:
            "Source missing"
        case .permissionDenied:
            "Permission needed"
        case .parseError:
            "Parse error"
        case .staleSource:
            "Stale"
        case .unsupportedVersion:
            "Unsupported version"
        case .unknown:
            "Unknown"
        }
    }
}

public struct ProviderCollectionFailure: Equatable, Sendable {
    public let provider: Provider
    public let reason: ProviderCollectionFailureReason
    public let source: UsageSource?
    public let observedAt: Date
    public let message: String

    public init(
        provider: Provider,
        reason: ProviderCollectionFailureReason,
        source: UsageSource? = nil,
        observedAt: Date,
        message: String
    ) {
        self.provider = provider
        self.reason = reason
        self.source = source
        self.observedAt = observedAt
        self.message = message
    }
}

public enum ProviderCollectionResult: Equatable, Sendable {
    case snapshot(ProviderQuotaSnapshot)
    case failure(ProviderCollectionFailure)

    public var provider: Provider {
        switch self {
        case .snapshot(let snapshot):
            snapshot.provider
        case .failure(let failure):
            failure.provider
        }
    }
}

public protocol QuotaProviderCollector: Sendable {
    var provider: Provider { get }
    func collect() async -> ProviderCollectionResult
}

public struct FixtureQuotaProviderCollector: QuotaProviderCollector {
    public let provider: Provider
    private let result: ProviderCollectionResult

    public init(provider: Provider, result: ProviderCollectionResult) {
        self.provider = provider
        self.result = result
    }

    public func collect() async -> ProviderCollectionResult {
        result
    }
}

public struct FallbackQuotaProviderCollector: QuotaProviderCollector {
    public let provider: Provider

    private let primary: any QuotaProviderCollector
    private let fallback: any QuotaProviderCollector
    private let fallbackFailureReasons: [ProviderCollectionFailureReason]

    public init(
        primary: any QuotaProviderCollector,
        fallback: any QuotaProviderCollector,
        fallbackFailureReasons: [ProviderCollectionFailureReason] = [.sourceMissing]
    ) {
        self.provider = primary.provider
        self.primary = primary
        self.fallback = fallback
        self.fallbackFailureReasons = fallbackFailureReasons
    }

    public func collect() async -> ProviderCollectionResult {
        let result = await primary.collect()
        guard case .failure(let failure) = result,
              fallbackFailureReasons.contains(failure.reason) else {
            return result
        }

        return await fallback.collect()
    }
}
