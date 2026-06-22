import Testing

@testable import AntQuotaCore

@Suite("AlertEvaluator")
struct AlertEvaluatorTests {
    private let evaluator = AlertEvaluator()

    @Test("warning emits only when crossing upward")
    func warningEmitsOnlyOnUpwardCrossing() {
        let current = display(provider: .claudeCode, risk: .warning, value: "78%")

        let firstEvents = evaluator.evaluate(previous: nil, current: current)
        let repeatedEvents = evaluator.evaluate(
            previous: ProviderAlertState(displayState: current),
            current: current
        )

        #expect(firstEvents.map(\.kind) == [.warning])
        #expect(repeatedEvents.isEmpty)
    }

    @Test("critical beats warning when risk increases")
    func criticalEmitsWhenRiskIncreases() {
        let previous = ProviderAlertState(provider: .claudeCode, riskLevel: .warning)
        let current = display(provider: .claudeCode, risk: .critical, value: "91%")

        let events = evaluator.evaluate(previous: previous, current: current)

        #expect(events.map(\.kind) == [.critical])
    }

    @Test("exhausted emits when crossing into exhausted")
    func exhaustedEmitsWhenCrossingIntoExhausted() {
        let previous = ProviderAlertState(provider: .claudeCode, riskLevel: .critical)
        let current = display(provider: .claudeCode, risk: .exhausted, value: "100%")

        let events = evaluator.evaluate(previous: previous, current: current)

        #expect(events.map(\.kind) == [.exhausted])
    }

    @Test("safe after warning emits recovery")
    func safeAfterWarningEmitsRecovery() {
        let previous = ProviderAlertState(provider: .claudeCode, riskLevel: .warning)
        let current = display(provider: .claudeCode, risk: .safe, value: "20%")

        let events = evaluator.evaluate(previous: previous, current: current)

        #expect(events.map(\.kind) == [.recovered])
    }

    @Test("stale emits once")
    func staleEmitsOnce() {
        let current = display(provider: .claudeCode, risk: .stale, value: "78%")

        let firstEvents = evaluator.evaluate(previous: nil, current: current)
        let repeatedEvents = evaluator.evaluate(
            previous: ProviderAlertState(displayState: current),
            current: current
        )

        #expect(firstEvents.map(\.kind) == [.stale])
        #expect(repeatedEvents.isEmpty)
    }

    @Test("unknown does not emit warning or critical")
    func unknownDoesNotEmitThresholdAlerts() {
        let current = display(provider: .codex, risk: .unknown, value: "--")

        let events = evaluator.evaluate(previous: nil, current: current)

        #expect(events.isEmpty)
    }

    @Test("repeated collector failure emits at threshold only")
    func repeatedCollectorFailureEmitsAtThresholdOnly() {
        let first = display(
            provider: .codex,
            risk: .unknown,
            value: "--",
            failureReason: .parseError,
            consecutiveFailureCount: 1
        )
        let second = display(
            provider: .codex,
            risk: .unknown,
            value: "--",
            failureReason: .parseError,
            consecutiveFailureCount: 2
        )
        let third = display(
            provider: .codex,
            risk: .unknown,
            value: "--",
            failureReason: .parseError,
            consecutiveFailureCount: 3
        )

        let firstEvents = evaluator.evaluate(previous: nil, current: first)
        let secondEvents = evaluator.evaluate(previous: ProviderAlertState(displayState: first), current: second)
        let thirdEvents = evaluator.evaluate(previous: ProviderAlertState(displayState: second), current: third)

        #expect(firstEvents.isEmpty)
        #expect(secondEvents.map(\.kind) == [.collectorFailure])
        #expect(thirdEvents.isEmpty)
    }

    private func display(
        provider: Provider,
        risk: RiskLevel,
        value: String,
        failureReason: ProviderCollectionFailureReason? = nil,
        consecutiveFailureCount: Int = 0
    ) -> ProviderDisplayState {
        ProviderDisplayState(
            provider: provider,
            valueText: value,
            detailText: "Fixture",
            evidenceText: risk.displayName,
            riskLevel: risk,
            percentUsed: nil,
            failureReason: failureReason,
            consecutiveFailureCount: consecutiveFailureCount
        )
    }
}
