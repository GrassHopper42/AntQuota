import Foundation
import Testing

@testable import AntQuotaCore

@Suite("ClaudeStatusLineQuotaParser")
struct ClaudeStatusLineQuotaParserTests {
    private let observedAt = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("status line rate limits map to account quota windows")
    func statusLineRateLimitsMapToAccountQuotaWindows() throws {
        let data = """
        {
          "model": {"display_name": "Opus"},
          "rate_limits": {
            "five_hour": {
              "used_percentage": 28.4,
              "resets_at": 1800003600
            },
            "seven_day": {
              "used_percentage": 64.1,
              "resets_at": 1800604800
            }
          }
        }
        """.data(using: .utf8)!

        let report = try ClaudeStatusLineQuotaParser.parseReport(
            from: data,
            observedAt: observedAt,
            source: .localFile(path: "/tmp/claude-code.json")
        )

        #expect(report.modelDisplayName == "Opus")
        guard let snapshot = report.snapshot else {
            Issue.record("Expected snapshot")
            return
        }
        #expect(snapshot.provider == .claudeCode)
        #expect(abs((snapshot.percentUsed ?? 0) - 0.641) < 0.0001)
        #expect(snapshot.resetAt == Date(timeIntervalSince1970: 1_800_604_800))
        #expect(snapshot.windows.map(\.kind) == [.fiveHour, .sevenDay])
        #expect(snapshot.source == .localFile(path: "/tmp/claude-code.json"))
    }

    @Test("absent rate limits leaves snapshot empty")
    func absentRateLimitsLeavesSnapshotEmpty() throws {
        let data = """
        {
          "model": {"display_name": "Sonnet"}
        }
        """.data(using: .utf8)!

        let report = try ClaudeStatusLineQuotaParser.parseReport(
            from: data,
            observedAt: observedAt
        )

        #expect(report.modelDisplayName == "Sonnet")
        #expect(report.snapshot == nil)
    }
}
