import Foundation

public enum ThresholdPolicyError: Error, Equatable, Sendable {
    case valueOutOfRange
    case warningMustBeBelowCritical
}

public struct ThresholdPolicy: Equatable, Sendable {
    public static let defaults = try! ThresholdPolicy(warning: 0.70, critical: 0.90)

    public let warning: Double
    public let critical: Double

    public init(warning: Double, critical: Double) throws {
        guard (0...1).contains(warning), (0...1).contains(critical) else {
            throw ThresholdPolicyError.valueOutOfRange
        }
        guard warning < critical else {
            throw ThresholdPolicyError.warningMustBeBelowCritical
        }
        self.warning = warning
        self.critical = critical
    }
}

public enum RiskLevel: Int, Comparable, Sendable {
    case safe = 0
    case stale = 1
    case unknown = 2
    case warning = 3
    case critical = 4
    case exhausted = 5

    public static func < (lhs: RiskLevel, rhs: RiskLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var displayName: String {
        switch self {
        case .safe:
            "Safe"
        case .stale:
            "Stale"
        case .unknown:
            "Unknown"
        case .warning:
            "Warning"
        case .critical:
            "Critical"
        case .exhausted:
            "Exhausted"
        }
    }
}

public struct ProviderDisplayState: Equatable, Identifiable, Sendable {
    public var id: Provider { provider }

    public let provider: Provider
    public let valueText: String
    public let detailText: String
    public let evidenceText: String
    public let riskLevel: RiskLevel
    public let percentUsed: Double?
    public let failureReason: ProviderCollectionFailureReason?
    public let consecutiveFailureCount: Int

    public init(
        provider: Provider,
        valueText: String,
        detailText: String,
        evidenceText: String,
        riskLevel: RiskLevel,
        percentUsed: Double?,
        failureReason: ProviderCollectionFailureReason? = nil,
        consecutiveFailureCount: Int = 0
    ) {
        self.provider = provider
        self.valueText = valueText
        self.detailText = detailText
        self.evidenceText = evidenceText
        self.riskLevel = riskLevel
        self.percentUsed = percentUsed
        self.failureReason = failureReason
        self.consecutiveFailureCount = consecutiveFailureCount
    }

    public static func from(
        _ result: ProviderCollectionResult,
        policy: ThresholdPolicy = .defaults,
        now: Date = Date(),
        consecutiveFailureCount: Int = 0
    ) -> ProviderDisplayState {
        switch result {
        case .snapshot(let snapshot):
            fromSnapshot(snapshot, policy: policy, now: now)
        case .failure(let failure):
            fromFailure(failure, consecutiveFailureCount: consecutiveFailureCount)
        }
    }

    private static func fromSnapshot(
        _ snapshot: ProviderQuotaSnapshot,
        policy: ThresholdPolicy,
        now: Date
    ) -> ProviderDisplayState {
        guard let percent = snapshot.percentUsed else {
            return ProviderDisplayState(
                provider: snapshot.provider,
                valueText: "--",
                detailText: detailText(for: snapshot),
                evidenceText: EvidenceLevel.unknown.displayName,
                riskLevel: .unknown,
                percentUsed: nil
            )
        }

        let clampedDisplayPercent = min(percent, 9.99)
        let value = "\(Int((clampedDisplayPercent * 100).rounded()))%"
        let risk = riskLevel(for: snapshot.evidence, percent: percent, policy: policy)

        return ProviderDisplayState(
            provider: snapshot.provider,
            valueText: value,
            detailText: detailText(for: snapshot, now: now),
            evidenceText: snapshot.evidence.displayName,
            riskLevel: risk,
            percentUsed: percent
        )
    }

    private static func fromFailure(
        _ failure: ProviderCollectionFailure,
        consecutiveFailureCount: Int
    ) -> ProviderDisplayState {
        ProviderDisplayState(
            provider: failure.provider,
            valueText: "--",
            detailText: failure.message,
            evidenceText: failure.reason.displayName,
            riskLevel: failure.reason == .staleSource ? .stale : .unknown,
            percentUsed: nil,
            failureReason: failure.reason,
            consecutiveFailureCount: consecutiveFailureCount
        )
    }

    private static func riskLevel(
        for evidence: EvidenceLevel,
        percent: Double,
        policy: ThresholdPolicy
    ) -> RiskLevel {
        switch evidence {
        case .stale:
            return .stale
        case .unknown, .unavailable:
            return .unknown
        case .live, .localEstimate:
            if percent >= 1 {
                return .exhausted
            }
            if percent >= policy.critical {
                return .critical
            }
            if percent >= policy.warning {
                return .warning
            }
            return .safe
        }
    }

    private static func detailText(for snapshot: ProviderQuotaSnapshot, now: Date = Date()) -> String {
        if !snapshot.windows.isEmpty {
            return windowDetailText(for: snapshot.windows, now: now)
        }

        if let resetAt = snapshot.resetAt {
            return "Resets \(relativeTime(until: resetAt, now: now))"
        }

        switch snapshot.evidence {
        case .live:
            return sourceDescription(for: snapshot.source)
        case .localEstimate:
            return "Local estimate"
        case .stale:
            return "Last update is stale"
        case .unknown:
            return "No reliable local source found"
        case .unavailable:
            return "Source unavailable"
        }
    }

    private static func windowDetailText(for windows: [QuotaWindowSnapshot], now: Date) -> String {
        windows
            .sorted { lhs, rhs in
                if lhs.kind.sortOrder == rhs.kind.sortOrder {
                    return lhs.kind.rawValue < rhs.kind.rawValue
                }
                return lhs.kind.sortOrder < rhs.kind.sortOrder
            }
            .map { window in
                let percent = Int((min(window.percentUsed, 9.99) * 100).rounded())
                guard let resetAt = window.resetAt else {
                    return "\(window.kind.displayName) \(percent)%"
                }
                return "\(window.kind.displayName) \(percent)% resets \(relativeTime(until: resetAt, now: now))"
            }
            .joined(separator: " | ")
    }

    private static func sourceDescription(for source: UsageSource) -> String {
        switch source {
        case .fixture:
            return "Fixture"
        case .localFile:
            return "Local file"
        case .none:
            return "No source"
        }
    }

    private static func relativeTime(until date: Date, now: Date) -> String {
        let seconds = max(0, Int(date.timeIntervalSince(now).rounded()))
        let days = seconds / 86_400
        let hours = (seconds % 86_400) / 3600
        let minutes = (seconds % 3600) / 60

        if days > 0, hours > 0 {
            return "in \(days)d \(hours)h"
        }
        if days > 0 {
            return "in \(days)d"
        }
        if hours > 0, minutes > 0 {
            return "in \(hours)h \(minutes)m"
        }
        if hours > 0 {
            return "in \(hours)h"
        }
        return "in \(minutes)m"
    }
}

public struct MenuBarSummary: Equatable, Sendable {
    public let label: String
    public let riskLevel: RiskLevel

    public static func compact(from states: [ProviderDisplayState]) -> MenuBarSummary {
        guard let highestRisk = states.max(by: { lhs, rhs in
            if lhs.riskLevel == rhs.riskLevel {
                return lhs.provider.compactName > rhs.provider.compactName
            }
            return lhs.riskLevel < rhs.riskLevel
        }) else {
            return MenuBarSummary(label: "AntQuota --", riskLevel: .unknown)
        }

        switch highestRisk.riskLevel {
        case .safe:
            return MenuBarSummary(label: "AntQuota safe", riskLevel: .safe)
        case .stale:
            return MenuBarSummary(label: "\(highestRisk.provider.compactName) stale", riskLevel: .stale)
        case .unknown:
            return MenuBarSummary(label: "\(highestRisk.provider.compactName) --", riskLevel: .unknown)
        case .warning, .critical, .exhausted:
            return MenuBarSummary(
                label: "\(highestRisk.provider.compactName) \(highestRisk.valueText)",
                riskLevel: highestRisk.riskLevel
            )
        }
    }
}
