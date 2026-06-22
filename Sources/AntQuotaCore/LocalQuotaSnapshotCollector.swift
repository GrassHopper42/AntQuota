import Foundation

public struct LocalQuotaSnapshotCollector: QuotaProviderCollector {
    public let provider: Provider
    public let sourceURL: URL
    public let staleAfter: TimeInterval

    private let nowProvider: @Sendable () -> Date

    public init(
        provider: Provider,
        sourceURL: URL,
        staleAfter: TimeInterval = 5 * 60,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.provider = provider
        self.sourceURL = sourceURL
        self.staleAfter = max(60, staleAfter)
        self.nowProvider = nowProvider
    }

    public func collect() async -> ProviderCollectionResult {
        let now = nowProvider()
        var isDirectory: ObjCBool = false

        guard FileManager.default.fileExists(atPath: sourceURL.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else {
            return failure(
                reason: .sourceMissing,
                observedAt: now,
                message: "No quota source found at \(sourceURL.path)"
            )
        }

        do {
            let data = try Data(contentsOf: sourceURL)
            let payload = try Self.makeDecoder().decode(LocalQuotaSnapshotPayload.self, from: data)
            return makeResult(from: payload, observedAt: now)
        } catch let error as DecodingError {
            return failure(
                reason: .parseError,
                observedAt: now,
                message: "Could not parse quota source: \(error.shortDescription)"
            )
        } catch let error as CocoaError where error.code == .fileReadNoPermission {
            return failure(
                reason: .permissionDenied,
                observedAt: now,
                message: "Permission needed to read \(sourceURL.path)"
            )
        } catch {
            return failure(
                reason: .unknown,
                observedAt: now,
                message: "Could not read quota source: \(error.localizedDescription)"
            )
        }
    }

    private func makeResult(from payload: LocalQuotaSnapshotPayload, observedAt now: Date) -> ProviderCollectionResult {
        if let payloadProvider = payload.provider, payloadProvider != provider {
            return failure(
                reason: .parseError,
                observedAt: now,
                message: "Quota source is for \(payloadProvider.displayName), not \(provider.displayName)"
            )
        }

        let windows = payload.windows ?? []
        guard let usage = usage(from: payload, windows: windows) else {
            return failure(
                reason: .parseError,
                observedAt: now,
                message: "Quota source must include percentUsed, windows, or usedTokens and tokenLimit"
            )
        }

        let payloadObservedAt = payload.observedAt ?? now
        let isStale = now.timeIntervalSince(payloadObservedAt) > staleAfter
        let evidence = isStale ? EvidenceLevel.stale : (payload.evidence ?? .localEstimate)
        let warnings: [QuotaWarning] = isStale ? [.sourceStale] : []

        return .snapshot(ProviderQuotaSnapshot(
            provider: provider,
            used: usage.used,
            limit: usage.limit,
            percentUsed: usage.percentUsed,
            resetAt: payload.resetAt,
            windows: windows,
            evidence: evidence,
            source: .localFile(path: sourceURL.path),
            observedAt: payloadObservedAt,
            warnings: warnings
        ))
    }

    private func usage(from payload: LocalQuotaSnapshotPayload, windows: [QuotaWindowSnapshot]) -> LocalQuotaUsage? {
        if let percentUsed = payload.percentUsed {
            return LocalQuotaUsage(
                used: payload.usedTokens.map(QuotaAmount.init(tokens:)),
                limit: payload.tokenLimit.map(QuotaAmount.init(tokens:)),
                percentUsed: percentUsed
            )
        }

        if let highestWindowPercent = windows.map(\.percentUsed).max() {
            return LocalQuotaUsage(
                used: payload.usedTokens.map(QuotaAmount.init(tokens:)),
                limit: payload.tokenLimit.map(QuotaAmount.init(tokens:)),
                percentUsed: highestWindowPercent
            )
        }

        guard let usedTokens = payload.usedTokens,
              let tokenLimit = payload.tokenLimit,
              tokenLimit > 0 else {
            return nil
        }

        return LocalQuotaUsage(
            used: QuotaAmount(tokens: usedTokens),
            limit: QuotaAmount(tokens: tokenLimit),
            percentUsed: Double(max(0, usedTokens)) / Double(tokenLimit)
        )
    }

    private func failure(
        reason: ProviderCollectionFailureReason,
        observedAt: Date,
        message: String
    ) -> ProviderCollectionResult {
        .failure(ProviderCollectionFailure(
            provider: provider,
            reason: reason,
            source: .localFile(path: sourceURL.path),
            observedAt: observedAt,
            message: message
        ))
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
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

private struct LocalQuotaSnapshotPayload: Decodable {
    let provider: Provider?
    let usedTokens: Int?
    let tokenLimit: Int?
    let percentUsed: Double?
    let resetAt: Date?
    let observedAt: Date?
    let evidence: EvidenceLevel?
    let windows: [QuotaWindowSnapshot]?
}

private struct LocalQuotaUsage {
    let used: QuotaAmount?
    let limit: QuotaAmount?
    let percentUsed: Double
}

private extension DecodingError {
    var shortDescription: String {
        switch self {
        case .dataCorrupted(let context),
             .keyNotFound(_, let context),
             .typeMismatch(_, let context),
             .valueNotFound(_, let context):
            context.debugDescription
        @unknown default:
            "Invalid JSON"
        }
    }
}
