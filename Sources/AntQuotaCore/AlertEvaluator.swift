import Foundation

public struct ProviderAlertState: Equatable, Sendable {
    public let provider: Provider
    public let riskLevel: RiskLevel
    public let failureReason: ProviderCollectionFailureReason?
    public let consecutiveFailureCount: Int

    public init(
        provider: Provider,
        riskLevel: RiskLevel,
        failureReason: ProviderCollectionFailureReason? = nil,
        consecutiveFailureCount: Int = 0
    ) {
        self.provider = provider
        self.riskLevel = riskLevel
        self.failureReason = failureReason
        self.consecutiveFailureCount = consecutiveFailureCount
    }

    public init(displayState: ProviderDisplayState) {
        self.provider = displayState.provider
        self.riskLevel = displayState.riskLevel
        self.failureReason = displayState.failureReason
        self.consecutiveFailureCount = displayState.consecutiveFailureCount
    }
}

public enum AlertEventKind: String, Equatable, Sendable {
    case warning
    case critical
    case exhausted
    case recovered
    case stale
    case collectorFailure
}

public struct AlertEvent: Equatable, Sendable {
    public let provider: Provider
    public let kind: AlertEventKind
    public let message: String

    public init(provider: Provider, kind: AlertEventKind, message: String) {
        self.provider = provider
        self.kind = kind
        self.message = message
    }
}

public struct AlertEvaluator: Sendable {
    public let repeatedFailureNotificationCount: Int

    public init(repeatedFailureNotificationCount: Int = 2) {
        self.repeatedFailureNotificationCount = max(2, repeatedFailureNotificationCount)
    }

    public func evaluate(
        previous: ProviderAlertState?,
        current displayState: ProviderDisplayState
    ) -> [AlertEvent] {
        let current = ProviderAlertState(displayState: displayState)
        var events: [AlertEvent] = []

        if shouldEmitRecovery(previous: previous, current: current) {
            events.append(AlertEvent(
                provider: current.provider,
                kind: .recovered,
                message: "\(current.provider.displayName) recovered."
            ))
        }

        switch current.riskLevel {
        case .warning where crossedUp(from: previous?.riskLevel, to: .warning):
            events.append(AlertEvent(
                provider: current.provider,
                kind: .warning,
                message: "\(current.provider.displayName) is at \(displayState.valueText)."
            ))
        case .critical where crossedUp(from: previous?.riskLevel, to: .critical):
            events.append(AlertEvent(
                provider: current.provider,
                kind: .critical,
                message: "\(current.provider.displayName) is critical at \(displayState.valueText)."
            ))
        case .exhausted where crossedUp(from: previous?.riskLevel, to: .exhausted):
            events.append(AlertEvent(
                provider: current.provider,
                kind: .exhausted,
                message: "\(current.provider.displayName) is exhausted."
            ))
        case .stale where previous?.riskLevel != .stale:
            events.append(AlertEvent(
                provider: current.provider,
                kind: .stale,
                message: "\(current.provider.displayName) source is stale."
            ))
        default:
            break
        }

        if let failureReason = current.failureReason,
           current.consecutiveFailureCount == repeatedFailureNotificationCount,
           previous?.failureReason == failureReason {
            events.append(AlertEvent(
                provider: current.provider,
                kind: .collectorFailure,
                message: "\(current.provider.displayName) collector failed: \(failureReason.displayName)."
            ))
        }

        return events
    }

    private func crossedUp(from previous: RiskLevel?, to target: RiskLevel) -> Bool {
        guard let previous else {
            return target == .warning || target == .critical || target == .exhausted
        }
        return previous < target
    }

    private func shouldEmitRecovery(previous: ProviderAlertState?, current: ProviderAlertState) -> Bool {
        guard let previous else {
            return false
        }
        return previous.riskLevel >= .warning && current.riskLevel == .safe
    }
}
