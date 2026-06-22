import AntQuotaCore
import AppKit
import SwiftUI
import UserNotifications

@main
struct AntQuotaApp: App {
    private let claudeTelemetryStore: ClaudeTelemetryStore
    private let otlpReceiver: LocalOTLPReceiver
    @StateObject private var viewModel: AntQuotaViewModel

    init() {
        let claudeTelemetryStore = ClaudeTelemetryStore()
        let viewModel = AntQuotaViewModel(claudeTelemetryStore: claudeTelemetryStore)

        self.claudeTelemetryStore = claudeTelemetryStore
        otlpReceiver = LocalOTLPReceiver(
            store: claudeTelemetryStore,
            onMetricsAccepted: { [weak viewModel] _ in
                Task { @MainActor in
                    viewModel?.scheduleTelemetryRefresh()
                }
            }
        )
        _viewModel = StateObject(wrappedValue: viewModel)
        otlpReceiver.start()
    }

    var body: some Scene {
        MenuBarExtra {
            AntQuotaPopoverView(viewModel: viewModel)
                .frame(width: 392)
                .task {
                    await viewModel.refresh(trigger: .popoverOpened)
                }
        } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(viewModel.summary.riskLevel.statusColor)
                    .frame(width: 8, height: 8)
                Text(viewModel.summary.label)
            }
            .accessibilityLabel(viewModel.menuBarAccessibilityLabel)
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class AntQuotaViewModel: ObservableObject {
    @Published private(set) var providerStates: [ProviderDisplayState] = []
    @Published private(set) var notificationPermission: NotificationPermissionState = .unknown
    @Published private(set) var lastRefreshAt: Date?
    @Published private var warningThreshold: Double
    @Published private var criticalThreshold: Double

    private let scheduler = CollectorScheduler()
    private let nowProvider: @Sendable () -> Date
    private let alertEvaluator = AlertEvaluator()
    private let runtimeEnvironment: RuntimeEnvironment
    private let notificationDeliverer: any NotificationDelivering
    private let userDefaults: UserDefaults
    private let collectors: [any QuotaProviderCollector]
    private let snapshotStore: LatestSnapshotStore
    private var previousAlertStates: [Provider: ProviderAlertState] = [:]
    private var latestResults: [ProviderCollectionResult] = []
    private var backgroundTask: Task<Void, Never>?
    private var telemetryRefreshTask: Task<Void, Never>?

    init(
        nowProvider: @escaping @Sendable () -> Date = Date.init,
        userDefaults: UserDefaults = .standard,
        runtimeEnvironment: RuntimeEnvironment = .current,
        notificationDeliverer: (any NotificationDelivering)? = nil,
        collectors: [any QuotaProviderCollector]? = nil,
        claudeTelemetryStore: ClaudeTelemetryStore? = nil,
        snapshotStore: LatestSnapshotStore? = nil,
        startsBackgroundMonitoring: Bool = true
    ) {
        self.nowProvider = nowProvider
        self.userDefaults = userDefaults
        self.runtimeEnvironment = runtimeEnvironment
        self.notificationDeliverer = notificationDeliverer ?? UserNotificationDeliverer(runtimeEnvironment: runtimeEnvironment)
        self.snapshotStore = snapshotStore ?? Self.defaultSnapshotStore()
        self.collectors = collectors ?? Self.defaultCollectors(
            nowProvider: nowProvider,
            claudeTelemetryStore: claudeTelemetryStore,
            snapshotStore: self.snapshotStore
        )
        warningThreshold = Self.storedThreshold(
            forKey: "warningThreshold",
            in: userDefaults,
            defaultValue: ThresholdPolicy.defaults.warning
        )
        criticalThreshold = Self.storedThreshold(
            forKey: "criticalThreshold",
            in: userDefaults,
            defaultValue: ThresholdPolicy.defaults.critical
        )
        normalizeThresholds()

        let now = nowProvider()
        latestResults = Self.initialResults(now: now, snapshotStore: self.snapshotStore)
        providerStates = Self.displayStates(
            from: latestResults,
            policy: policy,
            now: now,
            previousAlertStates: previousAlertStates
        )
        previousAlertStates = Self.alertStates(from: providerStates)
        if runtimeEnvironment.supportsUserNotifications {
            refreshNotificationPermission()
        } else {
            notificationPermission = .unavailable
        }

        if startsBackgroundMonitoring {
            startBackgroundMonitoring()
        }
    }

    deinit {
        backgroundTask?.cancel()
        telemetryRefreshTask?.cancel()
    }

    var policy: ThresholdPolicy {
        (try? ThresholdPolicy(warning: warningThreshold, critical: criticalThreshold)) ?? .defaults
    }

    var summary: MenuBarSummary {
        MenuBarSummary.compact(from: providerStates)
    }

    var menuBarAccessibilityLabel: String {
        let details = providerStates
            .map { "\($0.provider.displayName), \($0.valueText), \($0.evidenceText)" }
            .joined(separator: ". ")
        return "AntQuota. \(details)."
    }

    var warningDisplay: String {
        "\(Int((policy.warning * 100).rounded()))%"
    }

    var criticalDisplay: String {
        "\(Int((policy.critical * 100).rounded()))%"
    }

    var warningThresholdPercent: Double {
        policy.warning * 100
    }

    var criticalThresholdPercent: Double {
        policy.critical * 100
    }

    func setWarningThresholdPercent(_ percent: Double) {
        warningThreshold = min(max(Self.normalizedThreshold(fromPercent: percent), 0.05), criticalThreshold - 0.05)
        persistThresholds()
        rebuildDisplayStatesWithoutAlert()
    }

    func setCriticalThresholdPercent(_ percent: Double) {
        criticalThreshold = max(min(Self.normalizedThreshold(fromPercent: percent), 1.0), warningThreshold + 0.05)
        persistThresholds()
        rebuildDisplayStatesWithoutAlert()
    }

    func refresh(trigger: RefreshTrigger = .manual) async {
        let now = nowProvider()
        guard scheduler.shouldRefresh(
            trigger: trigger,
            lastRefreshAt: lastRefreshAt,
            now: now
        ) else {
            return
        }

        let results = await collectResults()
        let nextStates = Self.displayStates(
            from: results,
            policy: policy,
            now: now,
            previousAlertStates: previousAlertStates
        )
        let events = nextStates.flatMap { state in
            alertEvaluator.evaluate(previous: previousAlertStates[state.provider], current: state)
        }

        providerStates = nextStates
        latestResults = results
        try? snapshotStore.saveSnapshots(from: results)
        previousAlertStates = Self.alertStates(from: nextStates)
        lastRefreshAt = now

        if trigger != .popoverOpened {
            await deliver(events: events)
        }
    }

    func requestNotifications() {
        guard runtimeEnvironment.supportsUserNotifications else {
            notificationPermission = .unavailable
            return
        }

        Task {
            do {
                let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
                await MainActor.run {
                    notificationPermission = granted ? .granted : .denied
                }
            } catch {
                await MainActor.run {
                    notificationPermission = .denied
                }
            }
        }
    }

    func scheduleTelemetryRefresh() {
        telemetryRefreshTask?.cancel()
        telemetryRefreshTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            await self?.refresh(trigger: .telemetryReceived)
        }
    }

    func refreshNotificationPermission() {
        Task {
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            await MainActor.run {
                switch settings.authorizationStatus {
                case .authorized, .provisional:
                    notificationPermission = .granted
                case .denied:
                    notificationPermission = .denied
                case .notDetermined:
                    notificationPermission = .notDetermined
                @unknown default:
                    notificationPermission = .unknown
                }
            }
        }
    }

    private func startBackgroundMonitoring() {
        guard backgroundTask == nil else {
            return
        }

        backgroundTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                await self?.refresh(trigger: .background)
            }
        }
    }

    private func deliver(events: [AlertEvent]) async {
        guard !events.isEmpty else {
            return
        }

        for event in events {
            await notificationDeliverer.deliver(event)
        }
    }

    private func persistThresholds() {
        userDefaults.set(warningThreshold, forKey: "warningThreshold")
        userDefaults.set(criticalThreshold, forKey: "criticalThreshold")
    }

    private func normalizeThresholds() {
        warningThreshold = min(max(warningThreshold, 0.05), 0.95)
        criticalThreshold = min(max(criticalThreshold, 0.10), 1.0)

        if warningThreshold >= criticalThreshold {
            warningThreshold = min(0.70, criticalThreshold - 0.05)
            criticalThreshold = max(criticalThreshold, warningThreshold + 0.05)
        }

        persistThresholds()
    }

    private func rebuildDisplayStatesWithoutAlert() {
        let now = nowProvider()
        providerStates = Self.displayStates(
            from: latestResults,
            policy: policy,
            now: now,
            previousAlertStates: [:]
        )
        previousAlertStates = Self.alertStates(from: providerStates)
    }

    private func collectResults() async -> [ProviderCollectionResult] {
        var results: [ProviderCollectionResult] = []
        results.reserveCapacity(collectors.count)

        for collector in collectors {
            results.append(await collector.collect())
        }

        return results.sorted { lhs, rhs in
            let lhsIndex = Provider.allCases.firstIndex(of: lhs.provider) ?? 0
            let rhsIndex = Provider.allCases.firstIndex(of: rhs.provider) ?? 0
            return lhsIndex < rhsIndex
        }
    }

    private static func defaultCollectors(
        nowProvider: @escaping @Sendable () -> Date,
        claudeTelemetryStore: ClaudeTelemetryStore?,
        snapshotStore: LatestSnapshotStore
    ) -> [any QuotaProviderCollector] {
        let now = nowProvider()
        let fixturesByProvider = Dictionary(uniqueKeysWithValues: fixtureResults(now: now).map { result in
            (result.provider, result)
        })

        return Provider.allCases.compactMap { provider in
            guard let fixture = fixturesByProvider[provider] else {
                return nil
            }

            let localSourceCollector = LocalQuotaSnapshotCollector(
                provider: provider,
                sourceURL: localQuotaSourceURL(for: provider)
            )
            let fixtureCollector = FixtureQuotaProviderCollector(
                provider: provider,
                result: fixture
            )
            let cachedSnapshotCollector = LatestSnapshotCollector(
                provider: provider,
                store: snapshotStore,
                nowProvider: nowProvider
            )
            let cachedOrFixtureCollector = FallbackQuotaProviderCollector(
                primary: cachedSnapshotCollector,
                fallback: fixtureCollector
            )

            if provider == .codex {
                return FallbackQuotaProviderCollector(
                    primary: localSourceCollector,
                    fallback: FallbackQuotaProviderCollector(
                        primary: CodexSessionQuotaCollector(),
                        fallback: cachedOrFixtureCollector
                    )
                )
            }

            if provider == .claudeCode, let claudeTelemetryStore {
                return FallbackQuotaProviderCollector(
                    primary: localSourceCollector,
                    fallback: FallbackQuotaProviderCollector(
                        primary: ClaudeTelemetryCollector(
                            store: claudeTelemetryStore,
                            nowProvider: nowProvider
                        ),
                        fallback: cachedOrFixtureCollector
                    )
                )
            }

            return FallbackQuotaProviderCollector(
                primary: localSourceCollector,
                fallback: cachedOrFixtureCollector
            )
        }
    }

    private static func localQuotaSourceURL(for provider: Provider) -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/AntQuota/Sources", isDirectory: true)
            .appendingPathComponent(provider.localSourceFilename)
    }

    private static func defaultSnapshotStore() -> LatestSnapshotStore {
        LatestSnapshotStore(
            fileURL: FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/AntQuota/Snapshots", isDirectory: true)
                .appendingPathComponent("latest.json")
        )
    }

    private static func initialResults(now: Date, snapshotStore: LatestSnapshotStore) -> [ProviderCollectionResult] {
        let cachedResults = snapshotStore.loadResults(now: now)
        guard !cachedResults.isEmpty else {
            return fixtureResults(now: now)
        }

        let fixturesByProvider = Dictionary(uniqueKeysWithValues: fixtureResults(now: now).map { result in
            (result.provider, result)
        })
        let cachedByProvider = Dictionary(uniqueKeysWithValues: cachedResults.map { result in
            (result.provider, result)
        })

        return Provider.allCases.compactMap { provider in
            cachedByProvider[provider] ?? fixturesByProvider[provider]
        }
    }

    private static func fixtureResults(now: Date) -> [ProviderCollectionResult] {
        let claude = ProviderQuotaSnapshot(
            provider: .claudeCode,
            percentUsed: 0.78,
            resetAt: now.addingTimeInterval(72 * 60),
            evidence: .live,
            source: .fixture,
            observedAt: now
        )
        let codexFailure = ProviderCollectionFailure(
            provider: .codex,
            reason: .sourceMissing,
            source: UsageSource.none,
            observedAt: now,
            message: "No reliable local source found"
        )

        return [
            .snapshot(claude),
            .failure(codexFailure)
        ]
    }

    private static func displayStates(
        from results: [ProviderCollectionResult],
        policy: ThresholdPolicy,
        now: Date,
        previousAlertStates: [Provider: ProviderAlertState]
    ) -> [ProviderDisplayState] {
        results.map { result in
            ProviderDisplayState.from(
                result,
                policy: policy,
                now: now,
                consecutiveFailureCount: consecutiveFailureCount(
                    for: result,
                    previousAlertStates: previousAlertStates
                )
            )
        }
    }

    private static func consecutiveFailureCount(
        for result: ProviderCollectionResult,
        previousAlertStates: [Provider: ProviderAlertState]
    ) -> Int {
        guard case .failure(let failure) = result else {
            return 0
        }

        guard let previous = previousAlertStates[failure.provider],
              previous.failureReason == failure.reason else {
            return 1
        }
        return previous.consecutiveFailureCount + 1
    }

    private static func alertStates(from displayStates: [ProviderDisplayState]) -> [Provider: ProviderAlertState] {
        Dictionary(uniqueKeysWithValues: displayStates.map { state in
            (state.provider, ProviderAlertState(displayState: state))
        })
    }

    private static func storedThreshold(forKey key: String, in userDefaults: UserDefaults, defaultValue: Double) -> Double {
        guard userDefaults.object(forKey: key) != nil else {
            return defaultValue
        }
        return userDefaults.double(forKey: key)
    }

    private static func normalizedThreshold(fromPercent percent: Double) -> Double {
        let roundedPercent = (percent / 5).rounded() * 5
        return roundedPercent / 100
    }
}

private extension Provider {
    var localSourceFilename: String {
        switch self {
        case .claudeCode:
            "claude-code.json"
        case .codex:
            "codex.json"
        }
    }
}

protocol NotificationDelivering: Sendable {
    func deliver(_ event: AlertEvent) async
}

struct UserNotificationDeliverer: NotificationDelivering, Sendable {
    private let runtimeEnvironment: RuntimeEnvironment

    init(runtimeEnvironment: RuntimeEnvironment = .current) {
        self.runtimeEnvironment = runtimeEnvironment
    }

    func deliver(_ event: AlertEvent) async {
        guard runtimeEnvironment.supportsUserNotifications else {
            return
        }

        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized
            || settings.authorizationStatus == .provisional else {
            return
        }

        let content = UNMutableNotificationContent()
        content.title = "AntQuota"
        content.body = event.message
        content.sound = event.kind == .recovered ? nil : .default

        let request = UNNotificationRequest(
            identifier: "antquota.\(event.provider.id).\(event.kind.rawValue)",
            content: content,
            trigger: nil
        )

        try? await center.add(request)
    }
}

enum NotificationPermissionState {
    case unknown
    case notDetermined
    case granted
    case denied
    case unavailable
}

struct AntQuotaPopoverView: View {
    @ObservedObject var viewModel: AntQuotaViewModel
    @State private var hidesPermissionBanner = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            notificationPermission
            providerRows
            quietNotice
            Divider()
            thresholdSettings
        }
        .padding(16)
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text("AntQuota")
                    .font(.headline.weight(.bold))
                Text("Local usage monitor")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                Task {
                    await viewModel.refresh(trigger: .manual)
                }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
            .help("Refresh usage")
            .accessibilityLabel("Refresh usage")
        }
    }

    @ViewBuilder
    private var notificationPermission: some View {
        if hidesPermissionBanner {
            EmptyView()
        } else {
            permissionBanner
        }
    }

    @ViewBuilder
    private var permissionBanner: some View {
        switch viewModel.notificationPermission {
        case .granted:
            EmptyView()
        case .unavailable:
            PermissionBanner(
                title: "Notifications unavailable",
                message: "Usage monitoring works in SwiftPM run mode. Build AntQuota as an app bundle to enable threshold alerts.",
                primaryTitle: "OK",
                secondaryTitle: "Dismiss",
                primaryAction: { hidesPermissionBanner = true },
                secondaryAction: { hidesPermissionBanner = true }
            )
        case .notDetermined, .unknown:
            PermissionBanner(
                title: "Notifications are off",
                message: "AntQuota can still show current usage. Enable notifications for warning, critical, and recovery alerts.",
                primaryTitle: "Enable Alerts",
                secondaryTitle: "Not Now",
                primaryAction: viewModel.requestNotifications,
                secondaryAction: { hidesPermissionBanner = true }
            )
        case .denied:
            PermissionBanner(
                title: "Notifications are blocked",
                message: "Usage still works. Enable notifications in System Settings if you want threshold alerts.",
                primaryTitle: "Open Settings",
                secondaryTitle: "Dismiss",
                primaryAction: openNotificationSettings,
                secondaryAction: { hidesPermissionBanner = true }
            )
        }
    }

    private var providerRows: some View {
        VStack(spacing: 10) {
            ForEach(viewModel.providerStates) { state in
                ProviderRowView(state: state)
            }
        }
    }

    private var quietNotice: some View {
        Text("Quiet mode: warn at \(viewModel.warningDisplay), critical at \(viewModel.criticalDisplay). Unknown sources never trigger critical alerts.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
    }

    private var thresholdSettings: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Alert thresholds")
                .font(.subheadline.weight(.semibold))

            Stepper(value: warningThreshold, in: 5...95, step: 5) {
                LabeledContent("Warning", value: viewModel.warningDisplay)
            }
            .accessibilityLabel("Warning threshold")
            .accessibilityValue(viewModel.warningDisplay)

            Stepper(value: criticalThreshold, in: 10...100, step: 5) {
                LabeledContent("Critical", value: viewModel.criticalDisplay)
            }
            .accessibilityLabel("Critical threshold")
            .accessibilityValue(viewModel.criticalDisplay)
        }
    }

    private var warningThreshold: Binding<Double> {
        Binding(
            get: { viewModel.warningThresholdPercent },
            set: { viewModel.setWarningThresholdPercent($0) }
        )
    }

    private var criticalThreshold: Binding<Double> {
        Binding(
            get: { viewModel.criticalThresholdPercent },
            set: { viewModel.setCriticalThresholdPercent($0) }
        )
    }

    private func openNotificationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}

struct ProviderRowView: View {
    let state: ProviderDisplayState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(state.provider.displayName)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer()
                Text(state.valueText)
                    .font(.title2.weight(.bold))
                    .monospacedDigit()
            }

            ProgressView(value: progressValue)
                .tint(state.riskLevel.statusColor)
                .accessibilityHidden(true)

            HStack(alignment: .firstTextBaseline) {
                Text(state.detailText)
                    .lineLimit(2)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(state.evidenceText)
                    .fontWeight(.semibold)
                    .foregroundStyle(state.riskLevel.statusColor)
            }
            .font(.caption)
        }
        .padding(12)
        .background(.background, in: RoundedRectangle(cornerRadius: 4))
        .overlay(
            RoundedRectangle(cornerRadius: 4)
                .stroke(.quaternary, lineWidth: 1)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
    }

    private var progressValue: Double {
        guard let percent = state.percentUsed else {
            return 0
        }
        return min(max(percent, 0), 1)
    }

    private var accessibilityLabel: String {
        "\(state.provider.displayName). \(state.valueText). \(state.evidenceText). \(state.detailText)."
    }
}

struct PermissionBanner: View {
    let title: String
    let message: String
    let primaryTitle: String
    let secondaryTitle: String
    let primaryAction: () -> Void
    let secondaryAction: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.subheadline.weight(.semibold))
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                Button(primaryTitle, action: primaryAction)
                    .buttonStyle(.borderedProminent)
                Button(secondaryTitle, action: secondaryAction)
                    .buttonStyle(.bordered)
            }
        }
        .padding(12)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
    }
}

private extension RiskLevel {
    var statusColor: Color {
        switch self {
        case .safe:
            .green
        case .stale:
            .gray
        case .unknown:
            .secondary
        case .warning:
            .orange
        case .critical, .exhausted:
            .red
        }
    }
}
