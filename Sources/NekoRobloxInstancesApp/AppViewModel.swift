import Foundation
import SwiftUI
import AppKit
import NekoRobloxInstancesCore

enum AppUpdatePhase: Equatable {
    case idle
    case upToDate(version: String)
    case available(AppRelease)
    case failed(message: String)
}

@MainActor
final class AppViewModel: ObservableObject {
    @Published private(set) var snapshot: AppSnapshot
    @Published var errorMessage: String?
    @Published private(set) var isBusy = false
    @Published private(set) var activeRow: Int?
    @Published private(set) var activeOperation: String?
    @Published private(set) var toastMessage: String?
    @Published private(set) var latestKnownVersion: String?
    @Published private(set) var lastUpdateCheck: Date?
    @Published private(set) var updateCheckError: String?
    @Published private(set) var autoUpdateNotice: String?
    /// User preference: when off, nothing is checked, downloaded, or rebuilt automatically.
    @Published private(set) var autoUpdateEnabled: Bool
    /// Self-update state for NekoRobloxInstances itself (GitHub Releases).
    @Published private(set) var appUpdatePhase: AppUpdatePhase = .idle
    @Published private(set) var appUpdateCheckedAt: Date?
    @Published private(set) var isCheckingAppUpdate = false
    @Published private(set) var installingAppUpdate = false
    @Published private(set) var appUpdateProgress = ""
    let currentAppVersion: String
    let canInstallAppUpdate: Bool

    private var service: NekoRobloxService?
    private let config: Config
    private var toastTask: Task<Void, Never>?
    private var localTimer: Timer?
    private var remoteTimer: Timer?
    private var keychainUnlockTimer: Timer?
    private var autoUpdatesStarted = false
    private var lastAutoFailure: Date?
    private let localUpdateInterval: TimeInterval = 8
    private let remoteUpdateInterval: TimeInterval = 30 * 60
    private static let autoUpdateDefaultsKey = "autoUpdateEnabled"

    init(config: Config = .default) {
        self.config = config
        let savedAutoUpdate = UserDefaults.standard.object(forKey: Self.autoUpdateDefaultsKey) as? Bool
        self.autoUpdateEnabled = savedAutoUpdate ?? true
        let bundle = Bundle.main
        self.currentAppVersion = AppUpdateChecker.currentVersion(bundle: bundle)
        let bundleURL = bundle.bundleURL.standardizedFileURL
        self.canInstallAppUpdate = bundle.bundleIdentifier == AppUpdateChecker.bundleIdentifier
            && bundleURL.pathExtension == "app"
            && !bundleURL.path.contains("/AppTranslocation/")
            && FileManager.default.isWritableFile(atPath: bundleURL.deletingLastPathComponent().path)
        self.snapshot = Self.placeholderSnapshot(config: config, message: "Loading…")
        do {
            let service = try NekoRobloxService(config: config)
            self.service = service
            self.snapshot = service.snapshot()
        } catch {
            self.errorMessage = "\(error)"
        }
    }

    // MARK: - Derived state

    func isWorking(on number: Int) -> Bool {
        isBusy && activeRow == number
    }

    var generatedRows: [InstanceRow] {
        snapshot.rows.filter { !$0.isOfficial }
    }

    var readyCount: Int {
        snapshot.rows.filter { $0.status == .ready }.count
    }

    var availableAppRelease: AppRelease? {
        if case .available(let release) = appUpdatePhase { return release }
        return nil
    }

    var appUpdateNeedsAttention: Bool {
        if case .failed = appUpdatePhase { return true }
        if case .available = appUpdatePhase { return true }
        return false
    }

    var appUpdateSummary: String {
        if installingAppUpdate {
            return appUpdateProgress.isEmpty ? "Updating app…" : appUpdateProgress
        }
        if isCheckingAppUpdate {
            return "Checking GitHub for the latest release…"
        }
        switch appUpdatePhase {
        case .idle:
            return "Check GitHub for the latest NekoRobloxInstances release"
        case .upToDate(let latest):
            var text = "Up to date · latest v\(latest)"
            if let checked = appUpdateCheckedAt {
                text += " · checked \(checked.formatted(date: .omitted, time: .shortened))"
            }
            return text
        case .available(let release):
            return "v\(release.version) is available · you have v\(currentAppVersion)"
        case .failed(let message):
            return "Check failed · \(message)"
        }
    }

    // MARK: - Disk refresh

    /// Re-reads `state.json`, `instances-meta.json` and the installed Roblox version from disk.
    func refresh(announce: Bool = true) {
        guard !isBusy else { return }
        guard let service = ensureService() else { return }
        do {
            snapshot = try service.refresh()
            if announce {
                showToast("Reloaded from disk")
            }
        } catch {
            errorMessage = "\(error)"
        }
    }

    func dismissError() {
        errorMessage = nil
    }

    // MARK: - Metadata operations (instances-meta.json)

    func addInstance(
        name: String,
        account: String,
        notes: String,
        completion: @escaping @MainActor @Sendable (Bool) -> Void
    ) {
        perform(
            title: "Saving new instance…",
            work: { service, _ in
                // New rows always append to the bottom of the current order.
                let entry = try service.addInstance(name: name, account: account, notes: notes)
                return ["Added instance \(entry.number): \(entry.name)"]
            },
            successToast: "Instance added",
            completion: completion
        )
    }

    /// Drag-and-drop reorder: moves a row to another row's position and persists sequential orders.
    func moveInstance(draggedNumber: Int, to targetNumber: Int) {
        guard !isBusy, draggedNumber != targetNumber else { return }
        guard let service = ensureService() else { return }
        do {
            try service.moveInstance(draggedNumber: draggedNumber, to: targetNumber)
            withAnimation(.easeOut(duration: 0.18)) {
                snapshot = service.snapshot()
            }
        } catch {
            errorMessage = "\(error)"
        }
    }

    func updateMetadata(
        number: Int,
        name: String,
        account: String,
        notes: String,
        order: Int,
        completion: @escaping @MainActor @Sendable (Bool) -> Void
    ) {
        perform(
            title: "Saving changes…",
            work: { service, _ in
                try service.updateMetadata(number: number, name: name, account: account, notes: notes, order: order)
                return ["Updated instance \(number)"]
            },
            successToast: "Saved",
            completion: completion
        )
    }

    func deleteInstance(number: Int, completion: (@MainActor @Sendable (Bool) -> Void)? = nil) {
        perform(
            title: "Deleting instance \(number)…",
            row: number,
            operation: "Deleting",
            work: { service, progress in
                try service.deleteInstance(number: number, progress: progress)
            },
            successToast: "Instance \(number) deleted",
            completion: completion
        )
    }

    // MARK: - Core operations

    func prepareAll() {
        perform(
            title: "Preparing all instances…",
            work: { service, progress in
                try service.prepareAll(progress: progress)
            },
            successToast: "All instances prepared"
        )
    }

    func rebuild(number: Int) {
        perform(
            title: "Rebuilding instance \(number)…",
            row: number,
            operation: "Rebuilding",
            work: { service, progress in
                try service.rebuild(number: number, progress: progress)
            },
            successToast: "Instance \(number) rebuilt"
        )
    }

    func launch(number: Int) {
        perform(
            title: "Launching instance \(number)…",
            row: number,
            operation: "Launching",
            work: { service, progress in
                try service.launch(number: number, progress: progress)
            },
            successToast: "Launched instance \(number)"
        )
    }

    func clean(resetMetadata: Bool) {
        perform(
            title: resetMetadata ? "Cleaning copies and metadata…" : "Cleaning generated copies…",
            work: { service, progress in
                try service.clean(resetMetadata: resetMetadata, progress: progress)
            },
            successToast: resetMetadata ? "Copies removed, metadata reset" : "Generated copies removed"
        )
    }

    /// Force-quits every running Roblox instance, including official instance 1.
    func stopAll() {
        perform(
            title: "Stopping all Roblox instances…",
            operation: "Stopping all",
            work: { service, progress in
                try service.stopAll(progress: progress)
            },
            successToast: "All Roblox instances stopped"
        )
    }

    // MARK: - Automatic Roblox updates

    /// Starts the background update loop: a fast local watcher for stale copies and
    /// a slower official-server check that also downloads new Roblox releases.
    func startAutoUpdates() {
        guard !autoUpdatesStarted else { return }
        autoUpdatesStarted = true

        let local = Timer(timeInterval: localUpdateInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.autoLocalTick()
            }
        }
        RunLoop.main.add(local, forMode: .common)
        localTimer = local

        let remote = Timer(timeInterval: remoteUpdateInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.checkForUpdates(manual: false)
                self?.checkAppUpdate(manual: false)
            }
        }
        RunLoop.main.add(remote, forMode: .common)
        remoteTimer = remote

        // The private keychain has no idle timeout or sleep lock, but Roblox still
        // removes the shared placeholder after reading it. Keep it unlocked and
        // the placeholder present while the app is running so a long Roblox session
        // or a follow-up launch never sees a keychain prompt. No-op before the
        // private keychain has been created.
        let keychainConfig = config
        let keychainUnlock = Timer(timeInterval: 60, repeats: true) { _ in
            DispatchQueue.global(qos: .utility).async {
                KeychainBridge.replantIfPresent(
                    keychainURL: keychainConfig.keychainURL,
                    trustedAppPaths: KeychainBridge.trustedAppPaths(
                        sourceApp: keychainConfig.sourceApp,
                        instancesDirectory: keychainConfig.instancesDirectory
                    ),
                    updateSearchList: keychainConfig.updatesKeychainSearchList
                )
            }
        }
        RunLoop.main.add(keychainUnlock, forMode: .common)
        keychainUnlockTimer = keychainUnlock
        DispatchQueue.global(qos: .utility).async {
            KeychainBridge.replantIfPresent(
                keychainURL: keychainConfig.keychainURL,
                trustedAppPaths: KeychainBridge.trustedAppPaths(
                    sourceApp: keychainConfig.sourceApp,
                    instancesDirectory: keychainConfig.instancesDirectory
                ),
                updateSearchList: keychainConfig.updatesKeychainSearchList
            )
        }

        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard let self, !Task.isCancelled else { return }
            self.refresh(announce: false)
            guard self.autoUpdateEnabled else { return }
            self.checkForUpdates(manual: false)
            self.checkAppUpdate(manual: false)
        }
    }

    /// Turns the background auto-update watcher on or off and remembers the choice locally.
    func setAutoUpdateEnabled(_ enabled: Bool) {
        guard autoUpdateEnabled != enabled else { return }
        autoUpdateEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.autoUpdateDefaultsKey)

        autoUpdateNotice = nil
        lastAutoFailure = nil
        updateCheckError = nil
        if enabled {
            // Reset so the next local tick performs a fresh server check if we are busy now.
            lastUpdateCheck = nil
            showToast("Auto-update on")
            guard !isBusy else { return }
            refresh(announce: false)
            checkForUpdates(manual: false)
            checkAppUpdate(manual: false)
        } else {
            showToast("Auto-update off · manual updates only")
        }
    }

    /// Manual update button: works whether Auto-update is on or off.
    func updateNow() {
        checkForUpdates(manual: true)
    }

    private func checkForUpdates(manual: Bool) {
        if !manual && !autoUpdateEnabled { return }
        guard !isBusy else {
            if manual {
                showToast("Update already in progress")
            }
            return
        }
        runUpdateFlow(userInitiated: manual, checkRemote: true)
    }

    private func autoLocalTick() {
        guard autoUpdatesStarted, autoUpdateEnabled, !isBusy else { return }
        if let lastAutoFailure, Date().timeIntervalSince(lastAutoFailure) < 60 { return }

        // If the initial remote check was skipped because the user was busy, run it now.
        if lastUpdateCheck == nil {
            checkForUpdates(manual: false)
            return
        }

        refresh(announce: false)
        let hasIdleStaleCopy = snapshot.rows.contains { row in
            !row.isOfficial && row.status == .stale && !row.isRunning
        }
        guard hasIdleStaleCopy else { return }
        runUpdateFlow(userInitiated: false, checkRemote: false)
    }

    private struct UpdateRunResult {
        let snapshot: AppSnapshot
        let lines: [String]
        let remoteError: String?
        let syncError: String?
        let latestVersion: String?
        let downloaded: Bool
    }

    private func runUpdateFlow(userInitiated: Bool, checkRemote: Bool) {
        guard !isBusy else { return }
        guard let service = ensureService() else { return }

        isBusy = true
        activeRow = nil
        activeOperation = nil
        if userInitiated {
            errorMessage = nil
        }

        let progress: ProgressHandler = { _ in }

        Task { @MainActor [weak self] in
            let result = await Self.executeUpdate(service: service, checkRemote: checkRemote, progress: progress)
            guard let self else { return }

            self.snapshot = result.snapshot
            self.isBusy = false
            self.activeRow = nil
            self.activeOperation = nil

            if checkRemote {
                self.lastUpdateCheck = Date()
                if let latest = result.latestVersion {
                    self.latestKnownVersion = latest
                }
                self.updateCheckError = result.remoteError
            }

            if let syncError = result.syncError {
                if userInitiated {
                    self.errorMessage = syncError
                } else if self.autoUpdateEnabled {
                    self.autoUpdateNotice = "Couldn't update instances — retrying automatically"
                    self.lastAutoFailure = Date()
                }
                return
            }

            self.lastAutoFailure = nil
            self.autoUpdateNotice = nil
            if userInitiated, let remoteError = result.remoteError {
                self.errorMessage = remoteError
            }

            let didChange = result.downloaded || result.lines.contains { $0.hasPrefix("Updating instance ") }
            if didChange {
                let version = self.snapshot.source?.shortVersion ?? "latest"
                self.showToast("Instances updated to Roblox \(version)")
                return
            }

            if userInitiated && result.remoteError == nil {
                if let latest = self.latestKnownVersion {
                    self.showToast("Already up to date · Roblox \(latest)")
                } else {
                    self.showToast("Already up to date")
                }
            }
        }
    }

    private nonisolated static func executeUpdate(
        service: NekoRobloxService,
        checkRemote: Bool,
        progress: @escaping ProgressHandler
    ) async -> UpdateRunResult {
        await Task.detached(priority: .utility) {
            var lines: [String] = []
            var latest: String?
            var remoteError: String?
            var syncError: String?
            var downloaded = false

            if checkRemote {
                do {
                    let report = try service.refreshRemoteSource(progress: progress)
                    latest = report.latestVersion
                    downloaded = report.downloaded
                    lines.append(contentsOf: report.lines)
                } catch {
                    remoteError = "\(error)"
                }
            }

            do {
                lines.append(contentsOf: try service.syncStaleInstances(progress: progress))
            } catch {
                syncError = "\(error)"
            }

            let snapshot = (try? service.refresh()) ?? service.snapshot()
            return UpdateRunResult(
                snapshot: snapshot,
                lines: lines,
                remoteError: remoteError,
                syncError: syncError,
                latestVersion: latest,
                downloaded: downloaded
            )
        }.value
    }

    // MARK: - App updates (GitHub Releases)

    /// Checks the app's own GitHub release feed. Manual checks always run; automatic
    /// checks only run while the Auto-update switch is on. Never installs silently.
    func checkAppUpdate(manual: Bool = true) {
        if !manual && !autoUpdateEnabled { return }
        guard !isCheckingAppUpdate, !installingAppUpdate else { return }

        isCheckingAppUpdate = true
        Task { @MainActor [weak self] in
            let result = await Self.fetchAppRelease()
            guard let self else { return }
            self.isCheckingAppUpdate = false
            self.appUpdateCheckedAt = Date()

            if let release = result.release {
                if AppUpdateChecker.isNewer(release.version, than: self.currentAppVersion) {
                    self.appUpdatePhase = .available(release)
                    if manual {
                        self.showToast("App update available · v\(release.version)")
                    }
                } else {
                    self.appUpdatePhase = .upToDate(version: release.version)
                    if manual {
                        self.showToast("App up to date · v\(self.currentAppVersion)")
                    }
                }
            } else {
                let message = result.error ?? "Could not check GitHub releases."
                self.appUpdatePhase = .failed(message: message)
                if manual {
                    self.errorMessage = message
                }
            }
        }
    }

    /// Opens the GitHub release page for the available update (or the latest releases page).
    func openAppReleasePage() {
        let url = availableAppRelease?.releaseURL ?? AppUpdateChecker.releasesPageURL
        NSWorkspace.shared.open(url)
    }

    /// Downloads, verifies, replaces, and relaunches the app when an update is available.
    /// Falls back to opening the GitHub release page when self-install is not possible.
    func installAppUpdate() {
        guard case .available(let release) = appUpdatePhase else { return }
        guard canInstallAppUpdate, release.downloadURL != nil, release.signatureURL != nil else {
            openAppReleasePage()
            return
        }
        guard !installingAppUpdate else { return }
        guard !isBusy else {
            showToast("Another operation is in progress")
            return
        }

        installingAppUpdate = true
        appUpdateProgress = "Downloading v\(release.version)…"
        errorMessage = nil
        let targetApp = Bundle.main.bundleURL.standardizedFileURL
        let progress: ProgressHandler = { [weak self] line in
            Task { @MainActor in
                self?.appUpdateProgress = line
            }
        }

        Task { @MainActor [weak self] in
            let error = await Self.executeAppUpdate(release: release, targetApp: targetApp, progress: progress)
            guard let self else { return }
            if let error {
                self.installingAppUpdate = false
                self.appUpdateProgress = ""
                self.errorMessage = error
                return
            }
            self.appUpdateProgress = "Relaunching v\(release.version)…"
            self.showToast("App updated · relaunching")
            Self.scheduleRelaunch(of: targetApp)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                NSApp.terminate(nil)
            }
        }
    }

    private nonisolated static func fetchAppRelease() async -> (release: AppRelease?, error: String?) {
        await Task.detached(priority: .utility) {
            do {
                return (try AppUpdateChecker.fetchLatestRelease(), nil)
            } catch {
                return (nil, "\(error)")
            }
        }.value
    }

    private nonisolated static func executeAppUpdate(
        release: AppRelease,
        targetApp: URL,
        progress: @escaping ProgressHandler
    ) async -> String? {
        await Task.detached(priority: .userInitiated) {
            do {
                try AppUpdateChecker.downloadAndInstallUpdate(
                    release: release,
                    targetApp: targetApp,
                    progress: progress
                )
                return nil
            } catch {
                return "\(error)"
            }
        }.value
    }

    /// Waits for this process to exit, then launches the freshly installed app.
    private nonisolated static func scheduleRelaunch(of appURL: URL) {
        let pid = ProcessInfo.processInfo.processIdentifier
        let script = "while /bin/kill -0 \(pid) 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open -n \"$1\""
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, "neko-relaunch", appURL.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }

    // MARK: - Toast

    func showToast(_ message: String) {
        toastTask?.cancel()
        toastMessage = message
        toastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            guard !Task.isCancelled else { return }
            self?.toastMessage = nil
        }
    }

    // MARK: - Async operation plumbing

    private func ensureService() -> NekoRobloxService? {
        if let service { return service }
        do {
            let created = try NekoRobloxService(config: config)
            service = created
            return created
        } catch {
            errorMessage = "\(error)"
            return nil
        }
    }

    private func perform(
        title: String,
        row: Int? = nil,
        operation: String? = nil,
        work: @escaping @Sendable (NekoRobloxService, @escaping ProgressHandler) throws -> [String],
        successToast: String? = nil,
        completion: (@MainActor @Sendable (Bool) -> Void)? = nil
    ) {
        guard !isBusy else { return }
        guard let service = ensureService() else {
            completion?(false)
            return
        }

        isBusy = true
        activeRow = row
        activeOperation = operation
        errorMessage = nil

        let progress: ProgressHandler = { _ in }

        Task { @MainActor [weak self] in
            let result = await Self.execute(service: service, work: work, progress: progress)
            guard let self else { return }

            self.snapshot = result.snapshot
            self.isBusy = false
            self.activeRow = nil
            self.activeOperation = nil

            if let error = result.error {
                self.errorMessage = error
                completion?(false)
            } else {
                if let successToast {
                    self.showToast(successToast)
                }
                completion?(true)
            }
        }
    }

    /// Runs blocking shell work and file copies on a background thread.
    private nonisolated static func execute(
        service: NekoRobloxService,
        work: @escaping @Sendable (NekoRobloxService, @escaping ProgressHandler) throws -> [String],
        progress: @escaping ProgressHandler
    ) async -> (snapshot: AppSnapshot, lines: [String], error: String?) {
        await Task.detached(priority: .userInitiated) {
            do {
                let lines = try work(service, progress)
                return (service.snapshot(), lines, nil)
            } catch {
                return (service.snapshot(), [], "\(error)")
            }
        }.value
    }

    private static func placeholderSnapshot(config: Config, message: String?) -> AppSnapshot {
        AppSnapshot(
            sourcePath: config.sourceApp.path,
            source: nil,
            sourceError: message,
            instancesDirectory: config.instancesDirectory.path,
            dataDirectory: config.dataDirectory.path,
            rows: []
        )
    }
}
