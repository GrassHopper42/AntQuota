import Foundation

public struct ClaudeStatusLineQuotaReport: Equatable, Sendable {
    public let modelDisplayName: String?
    public let snapshot: ProviderQuotaSnapshot?

    public init(modelDisplayName: String?, snapshot: ProviderQuotaSnapshot?) {
        self.modelDisplayName = modelDisplayName
        self.snapshot = snapshot
    }
}

public enum ClaudeStatusLineQuotaParser {
    public static func parseReport(
        from data: Data,
        observedAt: Date = Date(),
        source: UsageSource = .none
    ) throws -> ClaudeStatusLineQuotaReport {
        let input = try JSONDecoder().decode(ClaudeStatusLineInput.self, from: data)
        let windows = input.rateLimits?.quotaWindows ?? []

        let snapshot: ProviderQuotaSnapshot?
        if windows.isEmpty {
            snapshot = nil
        } else {
            snapshot = ProviderQuotaSnapshot(
                provider: .claudeCode,
                windows: windows,
                evidence: .live,
                source: source,
                observedAt: observedAt
            )
        }

        return ClaudeStatusLineQuotaReport(
            modelDisplayName: input.model?.displayName,
            snapshot: snapshot
        )
    }
}

private struct ClaudeStatusLineInput: Decodable {
    let model: ClaudeStatusLineModel?
    let rateLimits: ClaudeStatusLineRateLimits?

    enum CodingKeys: String, CodingKey {
        case model
        case rateLimits = "rate_limits"
    }
}

private struct ClaudeStatusLineModel: Decodable {
    let displayName: String?

    enum CodingKeys: String, CodingKey {
        case displayName = "display_name"
    }
}

private struct ClaudeStatusLineRateLimits: Decodable {
    let fiveHour: ClaudeStatusLineWindow?
    let sevenDay: ClaudeStatusLineWindow?

    enum CodingKeys: String, CodingKey {
        case fiveHour = "five_hour"
        case sevenDay = "seven_day"
    }

    var quotaWindows: [QuotaWindowSnapshot] {
        [
            fiveHour.flatMap { windowSnapshot(kind: .fiveHour, window: $0) },
            sevenDay.flatMap { windowSnapshot(kind: .sevenDay, window: $0) }
        ].compactMap { $0 }
    }

    private func windowSnapshot(kind: QuotaWindowKind, window: ClaudeStatusLineWindow) -> QuotaWindowSnapshot? {
        guard let percent = window.normalizedPercentUsed else {
            return nil
        }
        return QuotaWindowSnapshot(
            kind: kind,
            percentUsed: percent,
            resetAt: window.resetsAt
        )
    }
}

private struct ClaudeStatusLineWindow: Decodable {
    let usedPercentage: Double?
    let resetTimestamp: Double?

    enum CodingKeys: String, CodingKey {
        case usedPercentage = "used_percentage"
        case resetTimestamp = "resets_at"
    }

    var normalizedPercentUsed: Double? {
        guard let usedPercentage else {
            return nil
        }
        return max(0, usedPercentage) / 100
    }

    var resetsAt: Date? {
        guard let resetTimestamp else {
            return nil
        }
        return Date(timeIntervalSince1970: resetTimestamp)
    }
}
