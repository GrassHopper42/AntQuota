import Foundation
import Testing

@testable import AntQuotaCore

@Suite("CollectorScheduler")
struct CollectorSchedulerTests {
    private let now = Date(timeIntervalSinceReferenceDate: 1_000)

    @Test("manual popover and telemetry refresh always refresh")
    func manualPopoverAndTelemetryAlwaysRefresh() {
        let scheduler = CollectorScheduler()
        let lastRefresh = now

        #expect(scheduler.shouldRefresh(trigger: .manual, lastRefreshAt: lastRefresh, now: now))
        #expect(scheduler.shouldRefresh(trigger: .popoverOpened, lastRefreshAt: lastRefresh, now: now))
        #expect(scheduler.shouldRefresh(trigger: .telemetryReceived, lastRefreshAt: lastRefresh, now: now))
    }

    @Test("background refresh respects minimum sixty second interval")
    func backgroundRefreshRespectsMinimumInterval() {
        let scheduler = CollectorScheduler(minimumBackgroundInterval: 10)
        let lastRefresh = now

        #expect(!scheduler.shouldRefresh(
            trigger: .background,
            lastRefreshAt: lastRefresh,
            now: now.addingTimeInterval(59)
        ))
        #expect(scheduler.shouldRefresh(
            trigger: .background,
            lastRefreshAt: lastRefresh,
            now: now.addingTimeInterval(60)
        ))
    }

    @Test("background refresh applies exponential failure backoff")
    func backgroundRefreshAppliesFailureBackoff() {
        let scheduler = CollectorScheduler(
            minimumBackgroundInterval: 60,
            baseFailureBackoff: 60,
            maximumFailureBackoff: 15 * 60
        )
        let lastRefresh = now

        #expect(scheduler.backoffDelay(afterConsecutiveFailures: 1) == 60)
        #expect(scheduler.backoffDelay(afterConsecutiveFailures: 2) == 120)
        #expect(scheduler.backoffDelay(afterConsecutiveFailures: 5) == 15 * 60)
        #expect(!scheduler.shouldRefresh(
            trigger: .background,
            lastRefreshAt: lastRefresh,
            now: now.addingTimeInterval(119),
            consecutiveFailureCount: 2
        ))
        #expect(scheduler.shouldRefresh(
            trigger: .background,
            lastRefreshAt: lastRefresh,
            now: now.addingTimeInterval(120),
            consecutiveFailureCount: 2
        ))
    }
}
