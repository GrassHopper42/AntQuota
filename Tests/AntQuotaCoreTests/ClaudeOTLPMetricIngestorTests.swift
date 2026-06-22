import Foundation
import Testing

@testable import AntQuotaCore

@Suite("ClaudeOTLPMetricIngestor")
struct ClaudeOTLPMetricIngestorTests {
    private let observedAt = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("ingests Claude token and cost counters")
    func ingestsClaudeTokenAndCostCounters() async throws {
        let store = ClaudeTelemetryStore()
        let ingestor = ClaudeOTLPMetricIngestor()

        let count = try await ingestor.ingestMetricsJSON(metricsPayload(
            tokenValue: "1200",
            costValue: 0.42,
            observedAt: observedAt,
            aggregationTemporality: 2
        ), into: store)

        let result = await ClaudeTelemetryCollector(
            store: store,
            nowProvider: { observedAt.addingTimeInterval(30) }
        ).collect()

        guard case .snapshot(let snapshot) = result else {
            Issue.record("Expected Claude telemetry snapshot")
            return
        }
        #expect(count == 2)
        #expect(snapshot.provider == .claudeCode)
        #expect(snapshot.used == QuotaAmount(tokens: 1200))
        #expect(snapshot.costUSD == 0.42)
        #expect(snapshot.evidence == .live)
        #expect(snapshot.source == .localService(name: "Claude Code OTel"))
    }

    @Test("cumulative exports update instead of double counting")
    func cumulativeExportsUpdateInsteadOfDoubleCounting() async throws {
        let store = ClaudeTelemetryStore()
        let ingestor = ClaudeOTLPMetricIngestor()

        try await ingestor.ingestMetricsJSON(metricsPayload(
            tokenValue: "1200",
            costValue: 0.10,
            observedAt: observedAt,
            aggregationTemporality: 2
        ), into: store)
        try await ingestor.ingestMetricsJSON(metricsPayload(
            tokenValue: "1500",
            costValue: 0.20,
            observedAt: observedAt.addingTimeInterval(10),
            aggregationTemporality: 2
        ), into: store)

        let result = await ClaudeTelemetryCollector(
            store: store,
            nowProvider: { observedAt.addingTimeInterval(20) }
        ).collect()

        guard case .snapshot(let snapshot) = result else {
            Issue.record("Expected Claude telemetry snapshot")
            return
        }
        #expect(snapshot.used == QuotaAmount(tokens: 1500))
        #expect(snapshot.costUSD == 0.20)
    }

    @Test("stale telemetry maps to stale evidence")
    func staleTelemetryMapsToStaleEvidence() async throws {
        let store = ClaudeTelemetryStore()
        let ingestor = ClaudeOTLPMetricIngestor()

        try await ingestor.ingestMetricsJSON(metricsPayload(
            tokenValue: "800",
            costValue: 0.05,
            observedAt: observedAt,
            aggregationTemporality: 2
        ), into: store)

        let result = await ClaudeTelemetryCollector(
            store: store,
            staleAfter: 60,
            nowProvider: { observedAt.addingTimeInterval(120) }
        ).collect()

        guard case .snapshot(let snapshot) = result else {
            Issue.record("Expected stale Claude telemetry snapshot")
            return
        }
        #expect(snapshot.evidence == .stale)
        #expect(snapshot.warnings == [.sourceStale])
    }

    @Test("empty store reports source missing")
    func emptyStoreReportsSourceMissing() async {
        let store = ClaudeTelemetryStore()

        let result = await ClaudeTelemetryCollector(
            store: store,
            nowProvider: { observedAt }
        ).collect()

        guard case .failure(let failure) = result else {
            Issue.record("Expected source missing failure")
            return
        }
        #expect(failure.reason == .sourceMissing)
    }

    private func metricsPayload(
        tokenValue: String,
        costValue: Double,
        observedAt: Date,
        aggregationTemporality: Int
    ) -> Data {
        let nanos = Int64(observedAt.timeIntervalSince1970 * 1_000_000_000)
        return """
        {
          "resourceMetrics": [
            {
              "resource": {
                "attributes": [
                  {"key": "service.name", "value": {"stringValue": "claude-code"}},
                  {"key": "session.id", "value": {"stringValue": "session-a"}}
                ]
              },
              "scopeMetrics": [
                {
                  "metrics": [
                    {
                      "name": "claude_code.token.usage",
                      "sum": {
                        "aggregationTemporality": \(aggregationTemporality),
                        "dataPoints": [
                          {
                            "attributes": [{"key": "model", "value": {"stringValue": "claude-sonnet-4-6"}}],
                            "timeUnixNano": "\(nanos)",
                            "asInt": "\(tokenValue)"
                          }
                        ]
                      }
                    },
                    {
                      "name": "claude_code.cost.usage",
                      "sum": {
                        "aggregationTemporality": \(aggregationTemporality),
                        "dataPoints": [
                          {
                            "attributes": [{"key": "model", "value": {"stringValue": "claude-sonnet-4-6"}}],
                            "timeUnixNano": "\(nanos)",
                            "asDouble": \(costValue)
                          }
                        ]
                      }
                    }
                  ]
                }
              ]
            }
          ]
        }
        """.data(using: .utf8)!
    }
}
