import Foundation

public enum RefreshTrigger: Equatable, Sendable {
    case manual
    case popoverOpened
    case background
}

public struct CollectorScheduler: Equatable, Sendable {
    public let minimumBackgroundInterval: TimeInterval
    public let baseFailureBackoff: TimeInterval
    public let maximumFailureBackoff: TimeInterval

    public init(
        minimumBackgroundInterval: TimeInterval = 60,
        baseFailureBackoff: TimeInterval = 60,
        maximumFailureBackoff: TimeInterval = 15 * 60
    ) {
        self.minimumBackgroundInterval = max(60, minimumBackgroundInterval)
        self.baseFailureBackoff = max(1, baseFailureBackoff)
        self.maximumFailureBackoff = max(self.baseFailureBackoff, maximumFailureBackoff)
    }

    public func shouldRefresh(
        trigger: RefreshTrigger,
        lastRefreshAt: Date?,
        now: Date,
        consecutiveFailureCount: Int = 0
    ) -> Bool {
        switch trigger {
        case .manual, .popoverOpened:
            return true
        case .background:
            guard let lastRefreshAt else {
                return true
            }
            let requiredInterval = max(
                minimumBackgroundInterval,
                backoffDelay(afterConsecutiveFailures: consecutiveFailureCount)
            )
            return now.timeIntervalSince(lastRefreshAt) >= requiredInterval
        }
    }

    public func failureBackoffCount(from alertStates: [Provider: ProviderAlertState]) -> Int {
        alertStates.values
            .filter { $0.failureReason != nil }
            .map(\.consecutiveFailureCount)
            .max() ?? 0
    }

    public func backoffDelay(afterConsecutiveFailures failures: Int) -> TimeInterval {
        guard failures > 0 else {
            return minimumBackgroundInterval
        }

        let multiplier = pow(2.0, Double(max(0, failures - 1)))
        return min(baseFailureBackoff * multiplier, maximumFailureBackoff)
    }
}
