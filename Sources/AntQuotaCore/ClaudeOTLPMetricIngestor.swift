import Foundation

public struct ClaudeOTLPMetricIngestor: Sendable {
    public init() {}

    @discardableResult
    public func ingestMetricsJSON(_ data: Data, into store: ClaudeTelemetryStore) async throws -> Int {
        let export = try Self.decoder.decode(OTLPMetricExport.self, from: data)
        let samples = export.samples()
        await store.record(samples)
        return samples.count
    }

    private static let decoder: JSONDecoder = {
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
    }()

    private static func parseDate(_ string: String) -> Date? {
        let fractionalFormatter = ISO8601DateFormatter()
        fractionalFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        if let date = fractionalFormatter.date(from: string) {
            return date
        }

        return ISO8601DateFormatter().date(from: string)
    }
}

private struct OTLPMetricExport: Decodable {
    let resourceMetrics: [OTLPResourceMetrics]?

    func samples() -> [ClaudeTelemetryMetricSample] {
        resourceMetrics?.flatMap { $0.samples() } ?? []
    }
}

private struct OTLPResourceMetrics: Decodable {
    let resource: OTLPResource?
    let scopeMetrics: [OTLPScopeMetrics]?

    func samples() -> [ClaudeTelemetryMetricSample] {
        scopeMetrics?.flatMap { $0.samples(resourceAttributes: resource?.attributes ?? []) } ?? []
    }
}

private struct OTLPResource: Decodable {
    let attributes: [OTLPAttribute]?
}

private struct OTLPScopeMetrics: Decodable {
    let metrics: [OTLPMetric]?

    func samples(resourceAttributes: [OTLPAttribute]) -> [ClaudeTelemetryMetricSample] {
        metrics?.flatMap { $0.samples(resourceAttributes: resourceAttributes) } ?? []
    }
}

private struct OTLPMetric: Decodable {
    let name: String
    let sum: OTLPSum?

    func samples(resourceAttributes: [OTLPAttribute]) -> [ClaudeTelemetryMetricSample] {
        guard let kind = metricKind else {
            return []
        }

        return sum?.dataPoints?.compactMap { point in
            guard let value = point.value else {
                return nil
            }

            let observedAt = point.observedAt ?? Date()
            let attributes = resourceAttributes + (point.attributes ?? [])
            let seriesKey = Self.seriesKey(kind: kind, attributes: attributes)

            return ClaudeTelemetryMetricSample(
                kind: kind,
                value: value,
                seriesKey: seriesKey,
                temporality: sum?.temporality ?? .unspecified,
                observedAt: observedAt
            )
        } ?? []
    }

    private var metricKind: ClaudeTelemetryMetricKind? {
        switch name {
        case "claude_code.token.usage":
            return .tokens
        case "claude_code.cost.usage":
            return .costUSD
        default:
            return nil
        }
    }

    private static func seriesKey(kind: ClaudeTelemetryMetricKind, attributes: [OTLPAttribute]) -> String {
        let attributeKey = attributes
            .map { "\($0.key)=\($0.value.seriesValue)" }
            .sorted()
            .joined(separator: "|")

        return "\(kind.rawValue)|\(attributeKey)"
    }
}

private struct OTLPSum: Decodable {
    let dataPoints: [OTLPNumberDataPoint]?
    let aggregationTemporality: Int?

    var temporality: ClaudeTelemetryTemporality {
        switch aggregationTemporality {
        case 1:
            return .delta
        case 2:
            return .cumulative
        default:
            return .unspecified
        }
    }
}

private struct OTLPNumberDataPoint: Decodable {
    let attributes: [OTLPAttribute]?
    let timeUnixNano: String?
    let asDouble: Double?
    let asInt: String?

    var value: Double? {
        if let asDouble {
            return asDouble
        }
        if let asInt {
            return Double(asInt)
        }
        return nil
    }

    var observedAt: Date? {
        guard let timeUnixNano,
              let nanoseconds = Double(timeUnixNano) else {
            return nil
        }

        return Date(timeIntervalSince1970: nanoseconds / 1_000_000_000)
    }
}

private struct OTLPAttribute: Decodable {
    let key: String
    let value: OTLPAnyValue
}

private struct OTLPAnyValue: Decodable {
    let stringValue: String?
    let intValue: String?
    let doubleValue: Double?
    let boolValue: Bool?

    var seriesValue: String {
        stringValue
            ?? intValue
            ?? doubleValue.map { String($0) }
            ?? boolValue.map { String($0) }
            ?? ""
    }
}
