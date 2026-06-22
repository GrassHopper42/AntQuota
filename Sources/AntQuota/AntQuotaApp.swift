import AntQuotaCore
import AppKit
import SwiftUI
import UserNotifications

@main
struct AntQuotaApp: App {
    @StateObject private var viewModel = AntQuotaViewModel()

    var body: some Scene {
        MenuBarExtra {
            AntQuotaPopoverView(viewModel: viewModel)
                .frame(width: 392)
                .task {
                    viewModel.refreshClaudeStatusLineSetup()
                    viewModel.refreshHistorySummary()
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
    @Published private(set) var claudeStatusLineSetup: ClaudeStatusLineSetupViewState = .unknown
    @Published private(set) var historySummary: SnapshotHistorySummary = .empty
    @Published private(set) var localDataClearState: LocalDataClearState = .idle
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
    private let historyStore: SnapshotHistoryStore
    private var previousAlertStates: [Provider: ProviderAlertState] = [:]
    private var latestResults: [ProviderCollectionResult] = []
    private var backgroundTask: Task<Void, Never>?

    init(
        nowProvider: @escaping @Sendable () -> Date = Date.init,
        userDefaults: UserDefaults = .standard,
        runtimeEnvironment: RuntimeEnvironment = .current,
        notificationDeliverer: (any NotificationDelivering)? = nil,
        collectors: [any QuotaProviderCollector]? = nil,
        snapshotStore: LatestSnapshotStore? = nil,
        historyStore: SnapshotHistoryStore? = nil,
        startsBackgroundMonitoring: Bool = true
    ) {
        self.nowProvider = nowProvider
        self.userDefaults = userDefaults
        self.runtimeEnvironment = runtimeEnvironment
        self.notificationDeliverer = notificationDeliverer ?? UserNotificationDeliverer(runtimeEnvironment: runtimeEnvironment)
        self.snapshotStore = snapshotStore ?? Self.defaultSnapshotStore()
        self.historyStore = historyStore ?? Self.defaultHistoryStore()
        self.collectors = collectors ?? Self.defaultCollectors(
            nowProvider: nowProvider,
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
        historySummary = Self.historySummary(from: self.historyStore, now: now)
        if runtimeEnvironment.supportsUserNotifications {
            refreshNotificationPermission()
        } else {
            notificationPermission = .unavailable
        }
        refreshClaudeStatusLineSetup()

        if startsBackgroundMonitoring {
            startBackgroundMonitoring()
        }
    }

    deinit {
        backgroundTask?.cancel()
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
            now: now,
            consecutiveFailureCount: scheduler.failureBackoffCount(from: previousAlertStates)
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
        try? historyStore.recordSnapshots(from: results, now: now)
        historySummary = Self.historySummary(from: historyStore, now: now)
        previousAlertStates = Self.alertStates(from: nextStates)
        lastRefreshAt = now

        if trigger != .popoverOpened {
            await deliver(events: events)
        }
    }

    func refreshClaudeStatusLineSetup() {
        do {
            let runner = Self.defaultClaudeStatusLineSetupRunner()
            let inspection = try runner.installer.inspect()
            claudeStatusLineSetup = Self.claudeSetupState(from: inspection)
        } catch {
            claudeStatusLineSetup = .failed(error.localizedDescription)
        }
    }

    func installClaudeStatusLine() async {
        claudeStatusLineSetup = .installing

        do {
            let runner = Self.defaultClaudeStatusLineSetupRunner()
            _ = try await Task.detached {
                try runner.install()
            }.value
            refreshClaudeStatusLineSetup()
            await refresh(trigger: .manual)
        } catch {
            claudeStatusLineSetup = .failed(error.localizedDescription)
        }
    }

    func refreshHistorySummary() {
        historySummary = Self.historySummary(from: historyStore, now: nowProvider())
    }

    func clearLocalData() {
        do {
            try snapshotStore.clear()
            try historyStore.clear()
            try Provider.allCases.forEach { provider in
                try Self.removeFileIfExists(Self.localQuotaSourceURL(for: provider))
            }

            let now = nowProvider()
            latestResults = Self.fixtureResults(now: now)
            providerStates = Self.displayStates(
                from: latestResults,
                policy: policy,
                now: now,
                previousAlertStates: [:]
            )
            previousAlertStates = Self.alertStates(from: providerStates)
            historySummary = .empty
            lastRefreshAt = now
            localDataClearState = .cleared
        } catch {
            localDataClearState = .failed(error.localizedDescription)
        }
    }

    func resetLocalDataClearState() {
        localDataClearState = .idle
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

    private static func defaultHistoryStore() -> SnapshotHistoryStore {
        SnapshotHistoryStore(
            fileURL: FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/AntQuota/Snapshots", isDirectory: true)
                .appendingPathComponent("history.json")
        )
    }

    private static func historySummary(from store: SnapshotHistoryStore, now: Date) -> SnapshotHistorySummary {
        SnapshotHistorySummary(history: store.loadHistory(now: now))
    }

    private static func removeFileIfExists(_ url: URL) throws {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            return
        }
        guard !isDirectory.boolValue else {
            return
        }

        try FileManager.default.removeItem(at: url)
    }

    private static func defaultClaudeStatusLineSetupRunner() -> ClaudeStatusLineSetupRunner {
        let packageRoot = locatePackageRoot()
        let helperURL = configuredClaudeHelperURL(packageRoot: packageRoot)
        let installer = ClaudeStatusLineInstaller(
            settingsURL: configuredClaudeSettingsURL(),
            wrapperURL: configuredClaudeWrapperURL(),
            helperURL: helperURL
        )
        return ClaudeStatusLineSetupRunner(
            installer: installer,
            packageRoot: packageRoot
        )
    }

    private static func configuredClaudeSettingsURL() -> URL {
        if let path = ProcessInfo.processInfo.environment["ANTQUOTA_CLAUDE_SETTINGS_PATH"],
           !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return URL(fileURLWithPath: path)
        }

        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/settings.json")
    }

    private static func configuredClaudeWrapperURL() -> URL {
        if let path = ProcessInfo.processInfo.environment["ANTQUOTA_CLAUDE_WRAPPER_PATH"],
           !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return URL(fileURLWithPath: path)
        }

        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/antquota-statusline-wrapper.sh")
    }

    private static func configuredClaudeHelperURL(packageRoot: URL?) -> URL {
        if let path = ProcessInfo.processInfo.environment["ANTQUOTA_CLAUDE_HELPER_PATH"],
           !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return URL(fileURLWithPath: path)
        }

        let bundledURL = Bundle.main.url(forAuxiliaryExecutable: "antquota-claude-statusline")
        let resourceURL = Bundle.main.url(forResource: "antquota-claude-statusline", withExtension: nil)
        if Bundle.main.bundleURL.pathExtension.caseInsensitiveCompare("app") == .orderedSame,
           let appBundledURL = bundledURL ?? resourceURL {
            return appBundledURL
        }

        if let packageRoot {
            return packageRoot
                .appendingPathComponent(".build/release/antquota-claude-statusline")
        }

        if let bundledURL {
            return bundledURL
        }

        if let resourceURL {
            return resourceURL
        }

        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/AntQuota/antquota-claude-statusline")
    }

    private static func locatePackageRoot() -> URL? {
        if let path = ProcessInfo.processInfo.environment["ANTQUOTA_PACKAGE_PATH"],
           !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }

        let candidates = [
            Bundle.main.executableURL,
            CommandLine.arguments.first.map(URL.init(fileURLWithPath:))
        ].compactMap { $0 }

        for candidate in candidates {
            if let packageRoot = packageRoot(containing: candidate) {
                return packageRoot
            }
        }

        return nil
    }

    private static func packageRoot(containing url: URL) -> URL? {
        var directory = url.resolvingSymlinksInPath()
        if !directory.hasDirectoryPath {
            directory.deleteLastPathComponent()
        }

        while directory.path != "/" {
            if FileManager.default.fileExists(
                atPath: directory.appendingPathComponent("Package.swift").path
            ) {
                return directory
            }
            directory.deleteLastPathComponent()
        }

        return nil
    }

    private static func claudeSetupState(
        from inspection: ClaudeStatusLineSetupInspection
    ) -> ClaudeStatusLineSetupViewState {
        switch inspection.mode {
        case .notConfigured:
            return .needsConnection(existingCommand: nil)
        case .custom(let command):
            return .needsConnection(existingCommand: command)
        case .direct:
            if inspection.isConfigured {
                return .configured
            }
            return .repairNeeded("Claude Code points to AntQuota, but the helper executable is missing.")
        case .wrapper:
            if inspection.isConfigured {
                return .configured
            }
            if !inspection.helperExists {
                return .repairNeeded("Claude Code uses the AntQuota wrapper, but the helper executable is missing.")
            }
            if !inspection.wrapperUsesExpectedHelper {
                return .repairNeeded("Claude Code uses the AntQuota wrapper, but it points at an outdated helper.")
            }
            return .repairNeeded("Claude Code uses the AntQuota wrapper, but the wrapper script is missing.")
        }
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
        let claudeFailure = ProviderCollectionFailure(
            provider: .claudeCode,
            reason: .sourceMissing,
            source: UsageSource.none,
            observedAt: now,
            message: "No Claude Code account quota source found. Configure the AntQuota status line helper."
        )
        let codexFailure = ProviderCollectionFailure(
            provider: .codex,
            reason: .sourceMissing,
            source: UsageSource.none,
            observedAt: now,
            message: "No reliable local source found"
        )

        return [
            .failure(claudeFailure),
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

enum ClaudeStatusLineSetupViewState: Equatable {
    case unknown
    case configured
    case needsConnection(existingCommand: String?)
    case repairNeeded(String)
    case installing
    case failed(String)
}

enum LocalDataClearState: Equatable {
    case idle
    case cleared
    case failed(String)
}

private struct ClaudeStatusLineSetupRunner: Sendable {
    let installer: ClaudeStatusLineInstaller
    let packageRoot: URL?

    func install() throws -> ClaudeStatusLineInstallResult {
        try prepareHelper()
        return try installer.install()
    }

    private func prepareHelper() throws {
        if FileManager.default.isExecutableFile(atPath: installer.helperURL.path) {
            return
        }

        guard let packageRoot else {
            throw ClaudeStatusLineSetupError.helperUnavailable(installer.helperURL.path)
        }

        try buildHelper(packageRoot: packageRoot)

        guard FileManager.default.isExecutableFile(atPath: installer.helperURL.path) else {
            throw ClaudeStatusLineSetupError.helperUnavailable(installer.helperURL.path)
        }
    }

    private func buildHelper(packageRoot: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [
            "swift",
            "build",
            "-c",
            "release",
            "--product",
            "antquota-claude-statusline"
        ]
        process.currentDirectoryURL = packageRoot

        try process.run()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            throw ClaudeStatusLineSetupError.helperBuildFailed(process.terminationStatus)
        }
    }
}

private enum ClaudeStatusLineSetupError: Error, LocalizedError {
    case helperUnavailable(String)
    case helperBuildFailed(Int32)

    var errorDescription: String? {
        switch self {
        case .helperUnavailable(let path):
            "Could not find an executable AntQuota Claude status line helper at \(path). Run swift run antquota-setup-claude from the AntQuota checkout, or bundle the helper with the app."
        case .helperBuildFailed(let status):
            "Could not build antquota-claude-statusline (exit \(status))."
        }
    }
}

struct AntQuotaPopoverView: View {
    @ObservedObject var viewModel: AntQuotaViewModel
    @State private var hidesPermissionBanner = false
    @State private var confirmsClearLocalData = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            notificationPermission
            claudeStatusLineSetup
            providerRows
            historyPanel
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
                    viewModel.refreshClaudeStatusLineSetup()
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
    private var claudeStatusLineSetup: some View {
        switch viewModel.claudeStatusLineSetup {
        case .unknown, .configured:
            EmptyView()
        case .needsConnection(let existingCommand):
            PermissionBanner(
                title: "Connect Claude Code",
                message: claudeConnectionMessage(existingCommand: existingCommand),
                primaryTitle: "Connect Claude",
                secondaryTitle: "Refresh",
                primaryAction: connectClaudeStatusLine,
                secondaryAction: viewModel.refreshClaudeStatusLineSetup
            )
        case .repairNeeded(let message):
            PermissionBanner(
                title: "Repair Claude Code connection",
                message: "\(message) Reconnect to rebuild the helper or wrapper while preserving any existing status line command.",
                primaryTitle: "Repair",
                secondaryTitle: "Refresh",
                primaryAction: connectClaudeStatusLine,
                secondaryAction: viewModel.refreshClaudeStatusLineSetup
            )
        case .installing:
            PermissionBanner(
                title: "Connecting Claude Code",
                message: "Building the AntQuota helper if needed, then updating ~/.claude/settings.json.",
                primaryTitle: "Working",
                primaryDisabled: true,
                showsProgress: true,
                primaryAction: {}
            )
        case .failed(let message):
            PermissionBanner(
                title: "Claude setup failed",
                message: message,
                primaryTitle: "Try Again",
                secondaryTitle: "Refresh",
                primaryAction: connectClaudeStatusLine,
                secondaryAction: viewModel.refreshClaudeStatusLineSetup
            )
        }
    }

    private func claudeConnectionMessage(existingCommand: String?) -> String {
        if existingCommand == nil {
            return "Add AntQuota to Claude Code's status line so it can read account quota windows after Claude Code receives usage data."
        }

        return "Claude Code already has a status line command. AntQuota will preserve it through a wrapper and collect quota data in the background."
    }

    private func connectClaudeStatusLine() {
        Task {
            await viewModel.installClaudeStatusLine()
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

    private var historyPanel: some View {
        HistoryPanelView(
            summary: viewModel.historySummary,
            clearState: viewModel.localDataClearState,
            confirmsClear: $confirmsClearLocalData,
            clearAction: {
                viewModel.clearLocalData()
                confirmsClearLocalData = false
            },
            resetClearStateAction: viewModel.resetLocalDataClearState
        )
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

struct HistoryPanelView: View {
    let summary: SnapshotHistorySummary
    let clearState: LocalDataClearState
    @Binding var confirmsClear: Bool
    let clearAction: () -> Void
    let resetClearStateAction: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header

            if summary.isEmpty {
                Text("No retained quota history yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 8) {
                    ForEach(summary.providerSummaries) { providerSummary in
                        HistoryProviderRowView(summary: providerSummary)
                    }
                }
            }

            if confirmsClear {
                clearConfirmation
            } else {
                clearStatus
            }
        }
        .padding(12)
        .background(.background, in: RoundedRectangle(cornerRadius: 4))
        .overlay(
            RoundedRectangle(cornerRadius: 4)
                .stroke(.quaternary, lineWidth: 1)
        )
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("History")
                    .font(.subheadline.weight(.semibold))
                Text("14d detail, 90d daily max")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                confirmsClear = true
                resetClearStateAction()
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.bordered)
            .help("Clear local usage data")
            .accessibilityLabel("Clear local usage data")
        }
    }

    private var clearConfirmation: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Clear retained local usage data?")
                .font(.caption.weight(.semibold))
            Text("This removes source JSON files, latest cache, and history. Claude Code setup is kept.")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                Button("Clear", role: .destructive, action: clearAction)
                    .buttonStyle(.borderedProminent)
                Button("Cancel") {
                    confirmsClear = false
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(10)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
    }

    @ViewBuilder
    private var clearStatus: some View {
        switch clearState {
        case .idle:
            EmptyView()
        case .cleared:
            Text("Local usage data cleared.")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .failed(let message):
            Text("Clear failed: \(message)")
                .font(.caption)
                .foregroundStyle(.red)
        }
    }
}

struct HistoryProviderRowView: View {
    let summary: ProviderHistorySummary

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(summary.provider.displayName)
                        .font(.caption.weight(.semibold))
                    Text(sampleText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 1) {
                    Text(maxText)
                        .font(.caption.weight(.bold))
                        .monospacedDigit()
                    Text(latestText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            ProgressView(value: progressValue)
                .controlSize(.mini)
                .accessibilityHidden(true)
        }
    }

    private var sampleText: String {
        "\(summary.sampleCount) samples"
    }

    private var maxText: String {
        guard let percent = summary.maxPercentUsed else {
            return "Max --"
        }

        return "Max \(Int((min(percent, 9.99) * 100).rounded()))%"
    }

    private var latestText: String {
        guard let observedAt = summary.latestObservedAt else {
            return "No recent samples"
        }

        let prefix: String
        if let latestPercent = summary.latestPercentUsed {
            prefix = "Latest \(Int((min(latestPercent, 9.99) * 100).rounded()))%"
        } else {
            prefix = "Latest archived"
        }

        return "\(prefix) \(Self.relativeAge(since: observedAt))"
    }

    private var progressValue: Double {
        guard let percent = summary.maxPercentUsed else {
            return 0
        }
        return min(max(percent, 0), 1)
    }

    private static func relativeAge(since date: Date, now: Date = Date()) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date).rounded()))
        let days = seconds / 86_400
        let hours = (seconds % 86_400) / 3600
        let minutes = (seconds % 3600) / 60

        if days > 0 {
            return "\(days)d ago"
        }
        if hours > 0 {
            return "\(hours)h ago"
        }
        if minutes > 0 {
            return "\(minutes)m ago"
        }
        return "now"
    }
}

struct PermissionBanner: View {
    let title: String
    let message: String
    let primaryTitle: String
    let secondaryTitle: String?
    let primaryDisabled: Bool
    let showsProgress: Bool
    let primaryAction: () -> Void
    let secondaryAction: (() -> Void)?

    init(
        title: String,
        message: String,
        primaryTitle: String,
        secondaryTitle: String? = nil,
        primaryDisabled: Bool = false,
        showsProgress: Bool = false,
        primaryAction: @escaping () -> Void,
        secondaryAction: (() -> Void)? = nil
    ) {
        self.title = title
        self.message = message
        self.primaryTitle = primaryTitle
        self.secondaryTitle = secondaryTitle
        self.primaryDisabled = primaryDisabled
        self.showsProgress = showsProgress
        self.primaryAction = primaryAction
        self.secondaryAction = secondaryAction
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.subheadline.weight(.semibold))
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                if showsProgress {
                    ProgressView()
                        .controlSize(.small)
                }

                Button(primaryTitle, action: primaryAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(primaryDisabled)

                if let secondaryTitle, let secondaryAction {
                    Button(secondaryTitle, action: secondaryAction)
                        .buttonStyle(.bordered)
                }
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
