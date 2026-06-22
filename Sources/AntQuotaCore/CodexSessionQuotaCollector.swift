import Foundation

public struct CodexSessionQuotaCollector: QuotaProviderCollector {
    public let provider: Provider = .codex
    public let sessionsRootURL: URL
    public let staleAfter: TimeInterval
    public let maxFilesToScan: Int

    private let nowProvider: @Sendable () -> Date

    public init(
        sessionsRootURL: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/sessions", isDirectory: true),
        staleAfter: TimeInterval = 10 * 60,
        maxFilesToScan: Int = 20,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.sessionsRootURL = sessionsRootURL
        self.staleAfter = max(60, staleAfter)
        self.maxFilesToScan = max(1, maxFilesToScan)
        self.nowProvider = nowProvider
    }

    public func collect() async -> ProviderCollectionResult {
        let now = nowProvider()
        let files = sessionFiles()

        guard !files.isEmpty else {
            return missingSource(observedAt: now)
        }

        var latestCandidate: CodexRateLimitCandidate?

        for file in files.prefix(maxFilesToScan) {
            guard let candidate = latestRateLimitCandidate(in: file) else {
                continue
            }

            if latestCandidate == nil || candidate.observedAt > latestCandidate!.observedAt {
                latestCandidate = candidate
            }
        }

        guard let latestCandidate else {
            return missingSource(observedAt: now)
        }

        let isStale = now.timeIntervalSince(latestCandidate.observedAt) > staleAfter

        return .snapshot(ProviderQuotaSnapshot(
            provider: .codex,
            percentUsed: latestCandidate.percentUsed,
            resetAt: latestCandidate.resetAt,
            windows: latestCandidate.windows,
            evidence: isStale ? .stale : .live,
            source: .localFile(path: latestCandidate.sourceURL.path),
            observedAt: latestCandidate.observedAt,
            warnings: isStale ? [.sourceStale] : []
        ))
    }

    private func sessionFiles() -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: sessionsRootURL,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var files: [(url: URL, modifiedAt: Date)] = []

        for case let url as URL in enumerator where url.pathExtension == "jsonl" {
            guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]),
                  values.isRegularFile == true else {
                continue
            }

            files.append((url, values.contentModificationDate ?? .distantPast))
        }

        return files
            .sorted { lhs, rhs in lhs.modifiedAt > rhs.modifiedAt }
            .map(\.url)
    }

    private func latestRateLimitCandidate(in file: URL) -> CodexRateLimitCandidate? {
        guard let data = try? Data(contentsOf: file),
              let content = String(data: data, encoding: .utf8) else {
            return nil
        }

        var latestCandidate: CodexRateLimitCandidate?
        let decoder = Self.makeDecoder()

        for line in content.split(whereSeparator: \.isNewline) {
            guard let lineData = String(line).data(using: .utf8),
                  let record = try? decoder.decode(CodexSessionRecord.self, from: lineData),
                  let rateLimits = record.payload?.rateLimits,
                  let window = rateLimits.highestUsageWindow,
                  let percentUsed = window.normalizedPercentUsed else {
                continue
            }

            let observedAt = record.payload?.timestamp ?? record.timestamp ?? fileModificationDate(file) ?? nowProvider()
            let candidate = CodexRateLimitCandidate(
                percentUsed: percentUsed,
                resetAt: window.resetsAt,
                windows: rateLimits.quotaWindows,
                observedAt: observedAt,
                sourceURL: file
            )

            if latestCandidate == nil || candidate.observedAt >= latestCandidate!.observedAt {
                latestCandidate = candidate
            }
        }

        return latestCandidate
    }

    private func fileModificationDate(_ file: URL) -> Date? {
        try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    private func missingSource(observedAt: Date) -> ProviderCollectionResult {
        .failure(ProviderCollectionFailure(
            provider: .codex,
            reason: .sourceMissing,
            source: .localFile(path: sessionsRootURL.path),
            observedAt: observedAt,
            message: "No Codex rate limit source found"
        ))
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()

            if let seconds = try? container.decode(Double.self) {
                return Date(timeIntervalSince1970: seconds)
            }

            let string = try container.decode(String.self)
            if let date = parseDate(string) {
                return date
            }

            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Expected ISO 8601 date string or Unix timestamp"
            )
        }
        return decoder
    }

    private static func parseDate(_ string: String) -> Date? {
        let fractionalFormatter = ISO8601DateFormatter()
        fractionalFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        if let date = fractionalFormatter.date(from: string) {
            return date
        }

        return ISO8601DateFormatter().date(from: string)
    }
}

private struct CodexSessionRecord: Decodable {
    let timestamp: Date?
    let payload: CodexSessionPayload?
}

private struct CodexSessionPayload: Decodable {
    let timestamp: Date?
    let rateLimits: CodexRateLimits?
}

private struct CodexRateLimits: Decodable {
    let primary: CodexRateLimitWindow?
    let secondary: CodexRateLimitWindow?

    var highestUsageWindow: CodexRateLimitWindow? {
        [primary, secondary]
            .compactMap { $0 }
            .filter { $0.normalizedPercentUsed != nil }
            .max { lhs, rhs in
                (lhs.normalizedPercentUsed ?? 0) < (rhs.normalizedPercentUsed ?? 0)
            }
    }

    var quotaWindows: [QuotaWindowSnapshot] {
        [
            primary.flatMap { windowSnapshot(kind: .primary, window: $0) },
            secondary.flatMap { windowSnapshot(kind: .secondary, window: $0) }
        ].compactMap { $0 }
    }

    private func windowSnapshot(kind: QuotaWindowKind, window: CodexRateLimitWindow) -> QuotaWindowSnapshot? {
        guard let percentUsed = window.normalizedPercentUsed else {
            return nil
        }
        return QuotaWindowSnapshot(
            kind: kind,
            percentUsed: percentUsed,
            resetAt: window.resetsAt
        )
    }
}

private struct CodexRateLimitWindow: Decodable {
    let usedPercent: Double?
    let resetsAt: Date?
    let windowMinutes: Int?

    var normalizedPercentUsed: Double? {
        guard let usedPercent else {
            return nil
        }

        if usedPercent > 1 {
            return max(0, usedPercent) / 100
        }

        return max(0, usedPercent)
    }
}

private struct CodexRateLimitCandidate {
    let percentUsed: Double
    let resetAt: Date?
    let windows: [QuotaWindowSnapshot]
    let observedAt: Date
    let sourceURL: URL
}
