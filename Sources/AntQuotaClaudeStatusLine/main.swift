import AntQuotaCore
import Foundation

let sourceURL = configuredSourceURL()

let input = FileHandle.standardInput.readDataToEndOfFile()
let observedAt = Date()
let report = try? ClaudeStatusLineQuotaParser.parseReport(
    from: input,
    observedAt: observedAt,
    source: .localFile(path: sourceURL.path)
)

if let snapshot = report?.snapshot {
    try? write(snapshot: snapshot, to: sourceURL)
}

print(statusLineText(for: report))

private func write(snapshot: ProviderQuotaSnapshot, to url: URL) throws {
    let payload = NormalizedQuotaSnapshotPayload(snapshot: snapshot)
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

    try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )

    let data = try encoder.encode(payload)
    try data.write(to: url, options: .atomic)
}

private func statusLineText(for report: ClaudeStatusLineQuotaReport?) -> String {
    let model = report?.modelDisplayName ?? "Claude"
    guard let snapshot = report?.snapshot, !snapshot.windows.isEmpty else {
        return "[\(model)]"
    }

    let windows = snapshot.windows.map { window in
        let percent = Int((window.percentUsed * 100).rounded())
        return "\(window.kind.displayName): \(percent)%"
    }

    return "[\(model)] \(windows.joined(separator: " "))"
}

private struct NormalizedQuotaSnapshotPayload: Encodable {
    let provider: Provider
    let percentUsed: Double?
    let resetAt: Date?
    let observedAt: Date
    let evidence: EvidenceLevel
    let windows: [QuotaWindowSnapshot]

    init(snapshot: ProviderQuotaSnapshot) {
        provider = snapshot.provider
        percentUsed = snapshot.percentUsed
        resetAt = snapshot.resetAt
        observedAt = snapshot.observedAt
        evidence = snapshot.evidence
        windows = snapshot.windows
    }
}

private func configuredSourceURL() -> URL {
    if let path = ProcessInfo.processInfo.environment["ANTQUOTA_CLAUDE_SOURCE_PATH"],
       !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        return URL(fileURLWithPath: path)
    }

    return FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/AntQuota/Sources", isDirectory: true)
        .appendingPathComponent("claude-code.json")
}
