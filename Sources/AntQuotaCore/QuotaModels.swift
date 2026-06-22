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
    case localService(name: String)
    case none

    public var displayName: String {
        switch self {
        case .fixture:
            "Fixture"
        case .localFile(let path):
            path
        case .localService(let name):
            name
        case .none:
            "No source"
        }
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
    public let costUSD: Double?
    public let resetAt: Date?
    public let evidence: EvidenceLevel
    public let source: UsageSource
    public let observedAt: Date
    public let warnings: [QuotaWarning]

    public init(
        provider: Provider,
        used: QuotaAmount? = nil,
        limit: QuotaAmount? = nil,
        percentUsed: Double? = nil,
        costUSD: Double? = nil,
        resetAt: Date? = nil,
        evidence: EvidenceLevel,
        source: UsageSource,
        observedAt: Date,
        warnings: [QuotaWarning] = []
    ) {
        self.provider = provider
        self.used = used
        self.limit = limit
        self.percentUsed = percentUsed.map { max(0, $0) }
        self.costUSD = costUSD.map { max(0, $0) }
        self.resetAt = resetAt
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
