import Foundation
import Testing

@testable import AntQuotaCore

@Suite("Provider collection and display mapping")
struct ProviderCollectionResultTests {
    private let now = Date(timeIntervalSinceReferenceDate: 1_000)

    @Test("snapshot maps live percent to warning display state")
    func snapshotMapsToWarningDisplayState() {
        let snapshot = ProviderQuotaSnapshot(
            provider: .claudeCode,
            percentUsed: 0.78,
            resetAt: now.addingTimeInterval(72 * 60),
            evidence: .live,
            source: .fixture,
            observedAt: now
        )

        let display = ProviderDisplayState.from(.snapshot(snapshot), now: now)

        #expect(display.provider == .claudeCode)
        #expect(display.valueText == "78%")
        #expect(display.evidenceText == "Live")
        #expect(display.riskLevel == .warning)
        #expect(display.detailText == "Resets in 1h 12m")
    }

    @Test("snapshot windows render compact detail text")
    func snapshotWindowsRenderCompactDetailText() {
        let snapshot = ProviderQuotaSnapshot(
            provider: .claudeCode,
            windows: [
                QuotaWindowSnapshot(
                    kind: .fiveHour,
                    percentUsed: 0.28,
                    resetAt: now.addingTimeInterval(2 * 60 * 60)
                ),
                QuotaWindowSnapshot(
                    kind: .sevenDay,
                    percentUsed: 0.64,
                    resetAt: now.addingTimeInterval(6 * 24 * 60 * 60)
                )
            ],
            evidence: .live,
            source: .localFile(path: "/tmp/claude-code.json"),
            observedAt: now
        )

        let display = ProviderDisplayState.from(.snapshot(snapshot), now: now)

        #expect(display.valueText == "64%")
        #expect(display.riskLevel == .safe)
        #expect(display.detailText == "5h 28% resets in 2h | 7d 64% resets in 6d")
    }

    @Test("nil percent renders as unknown instead of guessing")
    func nilPercentRendersUnknown() {
        let snapshot = ProviderQuotaSnapshot(
            provider: .codex,
            percentUsed: nil,
            evidence: .unknown,
            source: UsageSource.none,
            observedAt: now
        )

        let display = ProviderDisplayState.from(.snapshot(snapshot), now: now)

        #expect(display.valueText == "--")
        #expect(display.evidenceText == "Unknown")
        #expect(display.riskLevel == .unknown)
        #expect(display.detailText == "No reliable local source found")
    }

    @Test("failure reasons remain available after display mapping", arguments: ProviderCollectionFailureReason.allCases)
    func failureReasonsRemainAvailable(reason: ProviderCollectionFailureReason) {
        let failure = ProviderCollectionFailure(
            provider: .codex,
            reason: reason,
            source: UsageSource.none,
            observedAt: now,
            message: "Fixture failure: \(reason.displayName)"
        )

        let display = ProviderDisplayState.from(
            .failure(failure),
            now: now,
            consecutiveFailureCount: 2
        )

        #expect(display.valueText == "--")
        #expect(display.failureReason == reason)
        #expect(display.consecutiveFailureCount == 2)
        #expect(display.detailText == "Fixture failure: \(reason.displayName)")
    }

    @Test("stale failure maps to stale risk instead of unknown risk")
    func staleFailureMapsToStaleRisk() {
        let failure = ProviderCollectionFailure(
            provider: .claudeCode,
            reason: .staleSource,
            observedAt: now,
            message: "Last update is stale"
        )

        let display = ProviderDisplayState.from(.failure(failure), now: now)

        #expect(display.riskLevel == .stale)
        #expect(display.evidenceText == "Stale")
    }

    @Test("highest-risk menu bar summary prioritizes warning over unknown")
    func highestRiskSummaryPrioritizesWarning() {
        let claude = ProviderDisplayState(
            provider: .claudeCode,
            valueText: "78%",
            detailText: "Resets in 1h",
            evidenceText: "Live",
            riskLevel: .warning,
            percentUsed: 0.78
        )
        let codex = ProviderDisplayState(
            provider: .codex,
            valueText: "--",
            detailText: "No reliable local source found",
            evidenceText: "Unknown",
            riskLevel: .unknown,
            percentUsed: nil
        )

        let summary = MenuBarSummary.compact(from: [codex, claude])

        #expect(summary.label == "Claude 78%")
        #expect(summary.riskLevel == .warning)
    }

    @Test("highest-risk menu bar summary shows unknown when all known providers are safe")
    func highestRiskSummaryShowsUnknownWhenSafeOtherwise() {
        let claude = ProviderDisplayState(
            provider: .claudeCode,
            valueText: "42%",
            detailText: "Live local source",
            evidenceText: "Live",
            riskLevel: .safe,
            percentUsed: 0.42
        )
        let codex = ProviderDisplayState(
            provider: .codex,
            valueText: "--",
            detailText: "No reliable local source found",
            evidenceText: "Unknown",
            riskLevel: .unknown,
            percentUsed: nil
        )

        let summary = MenuBarSummary.compact(from: [claude, codex])

        #expect(summary.label == "Codex --")
        #expect(summary.riskLevel == .unknown)
    }
}
