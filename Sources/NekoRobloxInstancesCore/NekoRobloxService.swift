import Darwin
import Foundation

public typealias ProgressHandler = @Sendable (String) -> Void

/// Shared engine used by both the `neko-roblox-instances` CLI and the SwiftUI app.
///
/// All persistent state lives inside `config.dataDirectory` (`~/.neko-roblox-instances` by default):
/// - `state.json`: CLI-compatible `State` (`SourceIdentity`, `InstanceRecord`, `State`).
/// - `instances-meta.json`: UI-only metadata, isolated from the CLI schema.
/// - `instances/Roblox-<n>.app`: generated copies for instances 2+.
/// - `source/Roblox.app`: verified official Roblox download, present only while the
///   installed `/Applications/Roblox.app` is older than Roblox's latest release.
public final class NekoRobloxService {
    public let config: Config
    private let fm = FileManager.default
    private let lock = NSRecursiveLock()
    private var state: State
    private var meta: InstancesMeta

    private static let officialBundleIdentifier = "com.roblox.RobloxPlayer"
    private static let versionEndpointBase = "https://clientsettingscdn.roblox.com/v2/client-version/MacPlayer"
    private static let robloxTeamIdentifier = "2CFABCH843"
    private static let robloxAuthority = "Developer ID Application: Roblox Corporation (2CFABCH843)"

    private struct EffectiveSource {
        let url: URL
        let identity: SourceIdentity
        let usingCached: Bool
    }

    public init(config: Config = .default) throws {
        self.config = config
        self.state = State()
        self.meta = InstancesMeta()
        try loadState()
        try loadMeta()
        if !fm.fileExists(atPath: config.stateFile.path) {
            try saveState()
        }
        if reconcileMeta() {
            try saveMeta()
        }
    }

    // MARK: - Snapshot / refresh

    /// Re-reads both local JSON files from disk and returns a fresh snapshot.
    @discardableResult
    public func refresh() throws -> AppSnapshot {
        lock.lock(); defer { lock.unlock() }
        try loadState()
        try loadMeta()
        if !fm.fileExists(atPath: config.stateFile.path) {
            try saveState()
        }
        pruneStaleCacheLocked()
        if reconcileMeta() {
            try saveMeta()
        }
        return snapshotLocked()
    }

    /// Current state of the source app and every known instance row.
    public func snapshot() -> AppSnapshot {
        lock.lock(); defer { lock.unlock() }
        return snapshotLocked()
    }

    private func snapshotLocked() -> AppSnapshot {
        let installedInfo: (identity: SourceIdentity, bundleIdentifier: String)?
        let sourceError: String?
        do {
            installedInfo = try readPlistInfo(at: config.sourceApp)
            sourceError = nil
        } catch {
            installedInfo = nil
            sourceError = "\(error)"
        }

        let installedIdentity = installedInfo?.identity
        let effective = effectiveSourceLocked(installed: installedIdentity)
        let currentSource = effective?.identity
        let officialBundleID = installedInfo?.bundleIdentifier ?? Self.officialBundleIdentifier

        let numbers = knownNumbersLocked()
        let commands = runningCommandsLocked()
        let running = runningInstanceNumbersLocked(numbers: numbers, commands: commands)
        let rows: [InstanceRow] = numbers.map { number in
            let stored = meta.instances[String(number)]
            let record = state.instances[String(number)]
            let target = instanceURL(number)
            let exists = fm.fileExists(atPath: target.path)

            let status: InstanceRunState
            if number == 1 {
                status = fm.fileExists(atPath: config.sourceApp.path) ? .ready : .missing
            } else if !exists {
                status = .missing
            } else if let currentSource, isCloneCurrentLocked(number: number, target: target, effective: currentSource) {
                status = .ready
            } else {
                status = .stale
            }

            return InstanceRow(
                number: number,
                name: stored?.name ?? defaultName(number),
                account: stored?.account ?? "",
                notes: stored?.notes ?? "",
                order: stored?.order ?? number,
                bundleIdentifier: number == 1 ? officialBundleID : bundleIdentifier(number),
                status: status,
                appPath: number == 1 ? config.sourceApp.path : target.path,
                recordedSource: record?.source,
                isRunning: running.contains(number)
            )
        }
        .sorted { ($0.order, $0.number) < ($1.order, $1.number) }

        return AppSnapshot(
            sourcePath: config.sourceApp.path,
            effectiveSourcePath: effective?.url.path ?? config.sourceApp.path,
            source: currentSource,
            installedSource: installedIdentity,
            usingCachedSource: effective?.usingCached ?? false,
            sourceError: sourceError,
            instancesDirectory: config.instancesDirectory.path,
            dataDirectory: config.dataDirectory.path,
            rows: rows
        )
    }

    // MARK: - Core operations (mirroring main.swift)

    /// Creates generated instances `2...count` from the installed Roblox app.
    @discardableResult
    public func setup(count: Int, progress: ProgressHandler? = nil) throws -> [String] {
        lock.lock(); defer { lock.unlock() }
        guard count >= 2 else {
            throw AppError.message("Instance count must be at least 2.")
        }

        let effective = try requiredEffectiveSourceLocked()
        var lines: [String] = []
        func emit(_ line: String) {
            lines.append(line)
            progress?(line)
        }

        emit("Roblox \(effective.identity.display)")
        emit("Preparing \(count - 1) extra instance(s)")
        try prepareSharedKeychainLocked(emit: emit)

        for number in 2...count {
            try rebuildLocked(
                number: number,
                source: effective.identity,
                sourceApp: effective.url,
                emit: emit
            )
        }

        try saveState()
        if reconcileMeta() {
            try saveMeta()
        }
        emit("Ready")
        return lines
    }

    /// Launches instance 1 (official app) or a generated instance, rebuilding it first if needed.
    @discardableResult
    public func launch(number: Int, progress: ProgressHandler? = nil) throws -> [String] {
        lock.lock(); defer { lock.unlock() }
        guard number >= 1 else {
            throw AppError.message("Instance number must be 1 or greater.")
        }

        var lines: [String] = []
        func emit(_ line: String) {
            lines.append(line)
            progress?(line)
        }

        // Instance 1 is just normal Roblox; no copy is created for it.
        if number == 1 {
            guard fm.fileExists(atPath: config.sourceApp.path) else {
                throw AppError.message("Roblox was not found at \(config.sourceApp.path).")
            }
            try prepareSharedKeychainLocked(emit: emit)
            emit("Launching official Roblox")
            try open(config.sourceApp)
            schedulePlaceholderReplant()
            return lines
        }

        let effective = try requiredEffectiveSourceLocked()
        let target = instanceURL(number)

        // Roblox updates often and copies do not update with it, so rebuild if stale or missing.
        if needsRebuild(number: number, currentSource: effective.identity, target: target) {
            if fm.fileExists(atPath: target.path) {
                if isRunningLocked(number: number, commands: runningCommandsLocked()) {
                    emit("Instance \(number) is running; it will update after it closes")
                } else {
                    emit("Roblox changed since instance \(number) was created")
                    try rebuildLocked(
                        number: number,
                        source: effective.identity,
                        sourceApp: effective.url,
                        emit: emit
                    )
                    try saveState()
                    if reconcileMeta() {
                        try saveMeta()
                    }
                }
            } else {
                emit("Instance \(number) does not exist")
                try rebuildLocked(
                    number: number,
                    source: effective.identity,
                    sourceApp: effective.url,
                    emit: emit
                )
                try saveState()
                if reconcileMeta() {
                    try saveMeta()
                }
            }
        }

        try prepareSharedKeychainLocked(emit: emit)
        emit("Launching instance \(number)")
        try open(target)
        schedulePlaceholderReplant()
        return lines
    }

    /// Force-quits every running Roblox process for instance 1 and all generated
    /// copies. Sends SIGTERM first, then SIGKILL to anything still alive after a
    /// short grace period. App bundles, state files, metadata, and the keychain
    /// are left untouched.
    @discardableResult
    public func stopAll(progress: ProgressHandler? = nil) throws -> [String] {
        lock.lock(); defer { lock.unlock() }
        var lines: [String] = []
        func emit(_ line: String) {
            lines.append(line)
            progress?(line)
        }

        let pids = runningRobloxPIDsLocked()
        guard !pids.isEmpty else {
            emit("No running Roblox instances")
            return lines
        }

        emit("Stopping \(pids.count) Roblox process\(pids.count == 1 ? "" : "es")")
        for pid in pids {
            _ = Darwin.kill(pid, SIGTERM)
        }
        waitForProcessExit(pids, timeout: 1.5)

        var remaining = alivePIDs(pids)
        if !remaining.isEmpty {
            emit("Force-quitting \(remaining.count) remaining Roblox process\(remaining.count == 1 ? "" : "es")")
            for pid in remaining {
                _ = Darwin.kill(pid, SIGKILL)
            }
            waitForProcessExit(remaining, timeout: 1.0)
            remaining = alivePIDs(pids)
        }

        if !remaining.isEmpty {
            throw AppError.message(
                "Could not stop \(remaining.count) Roblox process\(remaining.count == 1 ? "" : "es")."
            )
        }

        emit("Stopped all running Roblox instances")
        return lines
    }

    /// Force-rebuilds one generated instance (2+).
    @discardableResult
    public func rebuild(number: Int, progress: ProgressHandler? = nil) throws -> [String] {
        lock.lock(); defer { lock.unlock() }
        guard number >= 2 else {
            throw AppError.message("Only generated instances (2+) can be rebuilt.")
        }

        let effective = try requiredEffectiveSourceLocked()
        var lines: [String] = []
        func emit(_ line: String) {
            lines.append(line)
            progress?(line)
        }

        try prepareSharedKeychainLocked(emit: emit)
        try rebuildLocked(
            number: number,
            source: effective.identity,
            sourceApp: effective.url,
            emit: emit
        )
        try saveState()
        if reconcileMeta() {
            try saveMeta()
        }
        return lines
    }

    /// Rebuilds every configured generated row (used by the UI's "Prepare all").
    @discardableResult
    public func prepareAll(progress: ProgressHandler? = nil) throws -> [String] {
        lock.lock(); defer { lock.unlock() }
        let effective = try requiredEffectiveSourceLocked()

        let numbers = knownNumbersLocked().filter { $0 >= 2 }.sorted()
        guard !numbers.isEmpty else {
            throw AppError.message("No generated instances are configured. Add an instance first.")
        }

        var lines: [String] = []
        func emit(_ line: String) {
            lines.append(line)
            progress?(line)
        }

        emit("Roblox \(effective.identity.display)")
        emit("Preparing \(numbers.count) generated instance(s)")
        try prepareSharedKeychainLocked(emit: emit)

        for number in numbers {
            try rebuildLocked(
                number: number,
                source: effective.identity,
                sourceApp: effective.url,
                emit: emit
            )
        }

        try saveState()
        try saveMeta()
        emit("Ready")
        return lines
    }

    /// CLI-compatible status report.
    public func statusText() throws -> String {
        lock.lock(); defer { lock.unlock() }
        let effective = try requiredEffectiveSourceLocked()
        let current = effective.identity

        var out: [String] = []
        out.append("Source: \(config.sourceApp.path)")
        out.append("Version: \(current.display)")
        if effective.usingCached, let installed = try? readPlistInfo(at: config.sourceApp).identity {
            out.append("Installed app: \(installed.display) (copies use downloaded official update)")
        }
        out.append("Instances: \(config.instancesDirectory.path)")
        out.append("")

        if state.instances.isEmpty {
            out.append("No generated instances.")
            return out.joined(separator: "\n")
        }

        let records = state.instances.values.sorted { $0.number < $1.number }
        for record in records {
            let target = instanceURL(record.number)
            let exists = fm.fileExists(atPath: target.path)
            let stale = !exists || !isCloneCurrentLocked(
                number: record.number,
                target: target,
                effective: current
            )

            let status: String
            if !exists {
                status = "missing"
            } else if stale {
                status = "stale"
            } else {
                status = "ready"
            }

            out.append("Instance \(record.number): \(status)  \(record.bundleIdentifier)")
        }
        return out.joined(separator: "\n")
    }

    /// Removes all generated copies and clears `state.json`.
    /// UI metadata is kept unless `resetMetadata` is explicitly `true`.
    @discardableResult
    public func clean(resetMetadata: Bool = false, progress: ProgressHandler? = nil) throws -> [String] {
        lock.lock(); defer { lock.unlock() }
        var lines: [String] = []
        func emit(_ line: String) {
            lines.append(line)
            progress?(line)
        }

        if fm.fileExists(atPath: config.instancesDirectory.path) {
            try fm.removeItem(at: config.instancesDirectory)
        }
        try? KeychainBridge.refreshPlaceholder(
            keychainURL: config.keychainURL,
            trustedAppPaths: trustedKeychainAppPathsLocked(),
            updateSearchList: config.updatesKeychainSearchList
        )

        state.instances.removeAll()
        try saveState()

        if resetMetadata {
            meta = InstancesMeta()
            _ = reconcileMeta()
            try saveMeta()
            emit("Reset instance metadata")
        }

        emit("Removed generated instances")
        return lines
    }

    // MARK: - Official Roblox updates

    /// Roblox client-version endpoint, honoring the user's Roblox channel when set.
    public static func versionEndpoint(channel: String?) -> URL {
        let trimmed = channel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty || trimmed.lowercased() == "production" {
            return URL(string: versionEndpointBase)!
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: allowed) ?? trimmed
        return URL(string: "\(versionEndpointBase)/channel/\(encoded)")!
    }

    /// Parses the JSON returned by Roblox's client-version endpoint.
    public static func parseRelease(data: Data) throws -> RobloxRelease {
        struct Payload: Decodable {
            let version: String
            let clientVersionUpload: String
        }
        let payload: Payload
        do {
            payload = try JSONDecoder().decode(Payload.self, from: data)
        } catch {
            throw AppError.message("Unexpected response from Roblox version server.")
        }
        let version = payload.version.trimmingCharacters(in: .whitespacesAndNewlines)
        let upload = payload.clientVersionUpload.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        guard !version.isEmpty,
              upload.hasPrefix("version-"),
              upload.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
            throw AppError.message("Unexpected response from Roblox version server.")
        }
        return RobloxRelease(version: version, clientVersionUpload: upload)
    }

    /// Checks Roblox's official version server and, when the installed app is older,
    /// downloads + verifies the official release into `~/.neko-roblox-instances/source`.
    /// The installed `/Applications/Roblox.app` is never modified.
    @discardableResult
    public func refreshRemoteSource(progress: ProgressHandler? = nil) throws -> SourceUpdateReport {
        lock.lock(); defer { lock.unlock() }
        var lines: [String] = []
        func emit(_ line: String) {
            lines.append(line)
            progress?(line)
        }

        let installed = try readPlistInfo(at: config.sourceApp).identity
        let release = try fetchLatestReleaseLocked()
        let remoteIdentity = SourceIdentity(
            shortVersion: release.version,
            buildVersion: Self.buildVersion(fromVersion: release.version)
        )

        var downloaded = false
        if remoteIdentity.isNewer(than: installed) {
            let cached = cachedSourceIdentityLocked()
            if let cached, !remoteIdentity.isNewer(than: cached) {
                // Already downloaded this release (or a newer one).
            } else {
                emit("Downloading Roblox \(release.version) from Roblox's official servers")
                try downloadAndInstallCachedSourceLocked(release: release, progress: emit)
                emit("Downloaded and verified Roblox \(release.version)")
                downloaded = true
            }
        } else {
            pruneStaleCacheLocked()
        }

        return SourceUpdateReport(
            latestVersion: release.version,
            downloaded: downloaded,
            lines: lines
        )
    }

    /// Rebuilds every existing generated copy that does not match the newest available source.
    /// Copies that are currently running are skipped and picked up after they close.
    @discardableResult
    public func syncStaleInstances(progress: ProgressHandler? = nil) throws -> [String] {
        lock.lock(); defer { lock.unlock() }
        pruneStaleCacheLocked()
        let effective = try requiredEffectiveSourceLocked()
        let numbers = knownNumbersLocked().filter { $0 >= 2 }.sorted()
        let running = runningInstanceNumbersLocked(numbers: numbers, commands: runningCommandsLocked())

        var lines: [String] = []
        func emit(_ line: String) {
            lines.append(line)
            progress?(line)
        }
        var rebuiltAny = false
        var keychainPrepared = false

        for number in numbers {
            let target = instanceURL(number)
            guard fm.fileExists(atPath: target.path) else { continue }
            guard needsRebuild(number: number, currentSource: effective.identity, target: target) else { continue }
            guard !running.contains(number) else { continue }

            if !keychainPrepared {
                try prepareSharedKeychainLocked(emit: emit)
                keychainPrepared = true
            }
            emit("Updating instance \(number) to Roblox \(effective.identity.display)")
            try rebuildLocked(
                number: number,
                source: effective.identity,
                sourceApp: effective.url,
                emit: emit
            )
            try saveState()
            rebuiltAny = true
        }

        if rebuiltAny {
            if reconcileMeta() {
                try saveMeta()
            }
            emit("Instances up to date: Roblox \(effective.identity.display)")
        }
        return lines
    }

    /// Full update: check Roblox's official server, download if needed, then sync stale copies.
    /// When the official server cannot be reached, local copies are still synced from the
    /// installed app before the network error is rethrown.
    @discardableResult
    public func updateAll(progress: ProgressHandler? = nil) throws -> SourceUpdateReport {
        lock.lock(); defer { lock.unlock() }

        var remoteLines: [String] = []
        var latestVersion: String?
        var downloaded = false
        var remoteError: Error?

        do {
            let remote = try refreshRemoteSource(progress: progress)
            remoteLines = remote.lines
            latestVersion = remote.latestVersion
            downloaded = remote.downloaded
        } catch {
            remoteError = error
            progress?("Could not reach Roblox's official version server; syncing from the installed app")
        }

        let syncLines = try syncStaleInstances(progress: progress)
        if let remoteError {
            throw remoteError
        }
        return SourceUpdateReport(
            latestVersion: latestVersion,
            downloaded: downloaded,
            lines: remoteLines + syncLines
        )
    }

    // MARK: - UI metadata operations (instances-meta.json only)

    /// Adds a new managed instance slot (metadata only; bundle is created on rebuild/launch/prepare).
    @discardableResult
    public func addInstance(name: String, account: String, notes: String, order: Int? = nil) throws -> InstanceMetadata {
        lock.lock(); defer { lock.unlock() }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw AppError.message("Name is required.")
        }

        let number = (knownNumbersLocked().max() ?? 1) + 1
        // New rows append after every existing row (including after drag-reordering).
        let nextOrder = (meta.instances.values.map(\.order).max() ?? 0) + 1
        let entry = InstanceMetadata(
            number: number,
            name: trimmedName,
            account: account.trimmingCharacters(in: .whitespacesAndNewlines),
            notes: notes.trimmingCharacters(in: .whitespacesAndNewlines),
            order: order ?? nextOrder
        )
        meta.instances[String(number)] = entry
        try saveMeta()
        return entry
    }

    /// Moves an instance row to another row's position by reassigning sequential display
    /// orders in `instances-meta.json`. Instance numbers and bundle IDs never change.
    public func moveInstance(draggedNumber: Int, to targetNumber: Int) throws {
        lock.lock(); defer { lock.unlock() }
        guard draggedNumber >= 1, targetNumber >= 1 else {
            throw AppError.message("Instance number must be 1 or greater.")
        }
        guard draggedNumber != targetNumber else { return }

        var ordered = knownNumbersLocked().sorted { lhs, rhs in
            let leftOrder = meta.instances[String(lhs)]?.order ?? lhs
            let rightOrder = meta.instances[String(rhs)]?.order ?? rhs
            return (leftOrder, lhs) < (rightOrder, rhs)
        }
        guard let from = ordered.firstIndex(of: draggedNumber) else {
            throw AppError.message("Instance \(draggedNumber) does not exist.")
        }
        guard let to = ordered.firstIndex(of: targetNumber) else {
            throw AppError.message("Instance \(targetNumber) does not exist.")
        }

        let moved = ordered.remove(at: from)
        ordered.insert(moved, at: to)
        for (index, number) in ordered.enumerated() {
            let key = String(number)
            let existing = meta.instances[key] ?? InstanceMetadata(
                number: number,
                name: defaultName(number),
                order: index + 1
            )
            meta.instances[key] = InstanceMetadata(
                number: existing.number,
                name: existing.name,
                account: existing.account,
                notes: existing.notes,
                order: index + 1
            )
        }
        try saveMeta()
    }

    /// Updates name / account label / notes / display order for an existing row.
    public func updateMetadata(number: Int, name: String, account: String, notes: String, order: Int) throws {
        lock.lock(); defer { lock.unlock() }
        guard number >= 1 else {
            throw AppError.message("Instance number must be 1 or greater.")
        }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw AppError.message("Name is required.")
        }

        let entry = InstanceMetadata(
            number: number,
            name: trimmedName,
            account: account.trimmingCharacters(in: .whitespacesAndNewlines),
            notes: notes.trimmingCharacters(in: .whitespacesAndNewlines),
            order: order
        )
        meta.instances[String(number)] = entry
        try saveMeta()
    }

    /// Deletes a generated instance (2+): its bundle, its state record, and its metadata.
    @discardableResult
    public func deleteInstance(number: Int, progress: ProgressHandler? = nil) throws -> [String] {
        lock.lock(); defer { lock.unlock() }
        guard number >= 2 else {
            throw AppError.message("Instance 1 is the official Roblox installation and cannot be deleted.")
        }
        guard knownNumbersLocked().contains(number) else {
            throw AppError.message("Instance \(number) does not exist.")
        }

        var lines: [String] = []
        func emit(_ line: String) {
            lines.append(line)
            progress?(line)
        }

        let target = instanceURL(number)
        if fm.fileExists(atPath: target.path) {
            emit("Removing instance \(number)")
            try fm.removeItem(at: target)
        }
        try? KeychainBridge.refreshPlaceholder(
            keychainURL: config.keychainURL,
            trustedAppPaths: trustedKeychainAppPathsLocked(),
            updateSearchList: config.updatesKeychainSearchList
        )

        state.instances.removeValue(forKey: String(number))
        meta.instances.removeValue(forKey: String(number))
        try saveState()
        try saveMeta()
        emit("Deleted instance \(number)")
        return lines
    }

    // MARK: - Private helpers

    /// Roblox deletes the shared placeholder item while starting up, after it
    /// reads the value. Restore it shortly after launch so another Roblox copy
    /// launched right after this one still finds the placeholder first and never
    /// falls through to the login keychain (which would show a password prompt).
    private func schedulePlaceholderReplant() {
        let keychainURL = config.keychainURL
        let sourceApp = config.sourceApp
        let instancesDirectory = config.instancesDirectory
        let updateSearchList = config.updatesKeychainSearchList
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.4) {
            for attempt in 0..<10 {
                KeychainBridge.replantIfPresent(
                    keychainURL: keychainURL,
                    trustedAppPaths: KeychainBridge.trustedAppPaths(
                        sourceApp: sourceApp,
                        instancesDirectory: instancesDirectory
                    ),
                    updateSearchList: updateSearchList
                )
                if attempt < 9 {
                    Thread.sleep(forTimeInterval: 0.7)
                }
            }
        }
    }

    /// Makes sure Roblox's shared Studio credential is served from our private
    /// keychain placeholder rather than prompting for the login keychain password.
    private func trustedKeychainAppPathsLocked() -> [String] {
        KeychainBridge.trustedAppPaths(
            sourceApp: config.sourceApp,
            instancesDirectory: config.instancesDirectory
        )
    }

    private func prepareSharedKeychainLocked(emit: (String) -> Void) throws {
        let result = try KeychainBridge.prepare(
            keychainURL: config.keychainURL,
            updateSearchList: config.updatesKeychainSearchList,
            trustedAppPaths: trustedKeychainAppPathsLocked()
        )
        if result.createdKeychain || result.createdItem || result.updatedSearchList {
            emit("Prepared shared keychain for instances")
        }
    }

    private func rebuildLocked(
        number: Int,
        source: SourceIdentity,
        sourceApp: URL,
        emit: (String) -> Void
    ) throws {
        guard number >= 2 else {
            throw AppError.message("Generated instance numbers start at 2.")
        }

        try ensureDirectories()

        let target = instanceURL(number)
        let bundleID = bundleIdentifier(number)

        if fm.fileExists(atPath: target.path) {
            emit("Removing old instance \(number)")
            try fm.removeItem(at: target)
        }

        // ditto copies the entire app bundle, preserving metadata and signatures before re-signing.
        emit("Copying instance \(number)")
        try Shell.run(
            "/usr/bin/ditto",
            [sourceApp.path, target.path],
            quiet: true
        )

        let plist = target.appendingPathComponent("Contents/Info.plist")
        guard fm.fileExists(atPath: plist.path) else {
            throw AppError.message("Copied app is missing Contents/Info.plist.")
        }

        // macOS treats the copy as a separate app because of the unique bundle identifier.
        emit("Setting bundle ID: \(bundleID)")
        try Shell.run(
            "/usr/bin/plutil",
            ["-replace", "CFBundleIdentifier", "-string", bundleID, plist.path],
            quiet: true
        )

        // Changing Info.plist invalidates Roblox's signature, so ad-hoc sign the local copy.
        emit("Re-signing instance \(number)")
        try Shell.run(
            "/usr/bin/codesign",
            ["--force", "--deep", "--sign", "-", target.path],
            quiet: true
        )

        // The ad-hoc re-sign changed this copy's cdhash. Refresh the placeholder
        // ACL now so the new copy is trusted and stale hashes are dropped.
        try KeychainBridge.refreshPlaceholder(
            keychainURL: config.keychainURL,
            trustedAppPaths: trustedKeychainAppPathsLocked(),
            updateSearchList: config.updatesKeychainSearchList
        )

        state.instances[String(number)] = InstanceRecord(
            number: number,
            bundleIdentifier: bundleID,
            source: source
        )
    }

    private func needsRebuild(number: Int, currentSource: SourceIdentity, target: URL) -> Bool {
        guard fm.fileExists(atPath: target.path) else {
            return true
        }
        guard let record = state.instances[String(number)], record.source == currentSource else {
            return true
        }
        guard let info = try? readPlistInfo(at: target), info.identity == currentSource else {
            return true
        }
        return false
    }

    private func isCloneCurrentLocked(number: Int, target: URL, effective: SourceIdentity) -> Bool {
        guard let record = state.instances[String(number)], record.source == effective else {
            return false
        }
        guard let info = try? readPlistInfo(at: target), info.identity == effective else {
            return false
        }
        return true
    }

    private func effectiveSourceLocked(installed: SourceIdentity?) -> EffectiveSource? {
        guard let installed else { return nil }
        if let cached = cachedSourceIdentityLocked(), cached.isNewer(than: installed) {
            return EffectiveSource(url: config.cachedSourceApp, identity: cached, usingCached: true)
        }
        return EffectiveSource(url: config.sourceApp, identity: installed, usingCached: false)
    }

    private func requiredEffectiveSourceLocked() throws -> EffectiveSource {
        guard fm.fileExists(atPath: config.sourceApp.path) else {
            throw AppError.message("Roblox was not found at \(config.sourceApp.path).")
        }
        let installed = try readPlistInfo(at: config.sourceApp).identity
        guard let effective = effectiveSourceLocked(installed: installed) else {
            throw AppError.message("Roblox was not found at \(config.sourceApp.path).")
        }
        return effective
    }

    private func cachedSourceIdentityLocked() -> SourceIdentity? {
        guard fm.fileExists(atPath: config.cachedSourceApp.path) else { return nil }
        guard let info = try? readPlistInfo(at: config.cachedSourceApp) else { return nil }
        guard info.bundleIdentifier == Self.officialBundleIdentifier else { return nil }
        return info.identity
    }

    private static let stagingLifetime: TimeInterval = 60 * 60

    /// Removes the downloaded-source cache once the installed app has caught up
    /// (or when the cache is invalid), plus stale leftover staging folders.
    private func pruneStaleCacheLocked() {
        let sourceDir = config.cachedSourceDirectory
        guard fm.fileExists(atPath: sourceDir.path) else { return }
        removeStagingDirectoriesLocked()
        guard let installed = try? readPlistInfo(at: config.sourceApp).identity else { return }
        if let cached = cachedSourceIdentityLocked(), cached.isNewer(than: installed) {
            return
        }
        // Never disturb a download another process is currently staging.
        if hasRecentStagingLocked() {
            try? fm.removeItem(at: config.cachedSourceApp)
            return
        }
        try? fm.removeItem(at: sourceDir)
    }

    private func stagingDirectoriesLocked() -> [(url: URL, modified: Date)] {
        guard let entries = try? fm.contentsOfDirectory(
            at: config.cachedSourceDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: []
        ) else {
            return []
        }
        return entries.compactMap { entry in
            guard entry.lastPathComponent.hasPrefix(".staging-") else { return nil }
            let modified = (try? entry.resourceValues(forKeys: [.contentModificationDateKey])
                .contentModificationDate) ?? .distantPast
            return (entry, modified)
        }
    }

    private func removeStagingDirectoriesLocked() {
        let cutoff = Date().addingTimeInterval(-Self.stagingLifetime)
        for entry in stagingDirectoriesLocked() where entry.modified < cutoff {
            try? fm.removeItem(at: entry.url)
        }
    }

    private func hasRecentStagingLocked() -> Bool {
        let cutoff = Date().addingTimeInterval(-Self.stagingLifetime)
        return stagingDirectoriesLocked().contains { $0.modified >= cutoff }
    }

    private static func buildVersion(fromVersion version: String) -> String {
        guard let last = version.split(separator: ".").last, Int(last) != nil else { return "" }
        return String(last)
    }

    private func channelPreferenceLocked() -> String? {
        let plistURL = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences/com.roblox.RobloxPlayerChannel.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dictionary = object as? [String: Any] else {
            return nil
        }
        let raw = (dictionary["www.roblox.com"] as? String)
            ?? dictionary.values.compactMap { $0 as? String }.first
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty || trimmed.lowercased() == "production" {
            return nil
        }
        return trimmed
    }

    private func fetchLatestReleaseLocked() throws -> RobloxRelease {
        let channel = channelPreferenceLocked()
        var endpoints = [Self.versionEndpoint(channel: channel)]
        if channel != nil {
            endpoints.append(Self.versionEndpoint(channel: nil))
        }

        var lastError: Error?
        for endpoint in endpoints {
            do {
                let output = try Shell.run(
                    "/usr/bin/curl",
                    [
                        "--fail", "--silent", "--show-error", "--location",
                        "--connect-timeout", "10", "--max-time", "25",
                        endpoint.absoluteString
                    ],
                    quiet: true
                )
                return try Self.parseRelease(data: Data(output.utf8))
            } catch {
                lastError = error
            }
        }
        let detail = lastError.map { "\($0)" } ?? "unknown error"
        throw AppError.message("Could not check official Roblox versions: \(detail)")
    }

    private func downloadAndInstallCachedSourceLocked(
        release: RobloxRelease,
        progress: (String) -> Void
    ) throws {
        guard let downloadURL = release.downloadURL else {
            throw AppError.message("Invalid Roblox download URL.")
        }

        let sourceDir = config.cachedSourceDirectory
        try fm.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        removeStagingDirectoriesLocked()

        let staging = sourceDir.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        let zipURL = staging.appendingPathComponent("RobloxPlayer.zip")
        do {
            try Shell.run(
                "/usr/bin/curl",
                [
                    "--fail", "--location", "--silent", "--show-error",
                    "--retry", "2", "--retry-delay", "2",
                    "--connect-timeout", "15", "--max-time", "900",
                    "--output", zipURL.path,
                    downloadURL.absoluteString
                ],
                quiet: true
            )
        } catch {
            throw AppError.message("Could not download Roblox \(release.version): \(error)")
        }

        progress("Verifying downloaded Roblox \(release.version)")
        let unzipDir = staging.appendingPathComponent("Unzipped", isDirectory: true)
        try fm.createDirectory(at: unzipDir, withIntermediateDirectories: true)
        do {
            try Shell.run("/usr/bin/ditto", ["-x", "-k", zipURL.path, unzipDir.path], quiet: true)
        } catch {
            throw AppError.message("Could not extract Roblox \(release.version): \(error)")
        }

        let downloadedApp = unzipDir.appendingPathComponent("RobloxPlayer.app", isDirectory: true)
        guard fm.fileExists(atPath: downloadedApp.path) else {
            throw AppError.message("Downloaded Roblox archive did not contain RobloxPlayer.app.")
        }

        let info: (identity: SourceIdentity, bundleIdentifier: String)
        do {
            info = try readPlistInfo(at: downloadedApp)
        } catch {
            throw AppError.message("Downloaded Roblox app is invalid: \(error)")
        }
        guard info.bundleIdentifier == Self.officialBundleIdentifier else {
            throw AppError.message("Downloaded Roblox app has an unexpected bundle identifier.")
        }
        guard info.identity.shortVersion == release.version else {
            throw AppError.message(
                "Downloaded Roblox version mismatch: expected \(release.version), got \(info.identity.shortVersion)."
            )
        }

        do {
            try Shell.run(
                "/usr/bin/codesign",
                ["--verify", "--deep", "--strict", downloadedApp.path],
                quiet: true
            )
            let details = try Shell.run(
                "/usr/bin/codesign",
                ["-dv", "--verbose=2", downloadedApp.path],
                quiet: true,
                mergeStderr: true
            )
            guard details.contains("Authority=\(Self.robloxAuthority)"),
                  details.contains("TeamIdentifier=\(Self.robloxTeamIdentifier)") else {
                throw AppError.message("Downloaded Roblox app is not signed by Roblox Corporation.")
            }
        } catch {
            throw AppError.message("Downloaded Roblox update failed signature verification: \(error)")
        }

        let cached = config.cachedSourceApp
        if fm.fileExists(atPath: cached.path) {
            try fm.removeItem(at: cached)
        }
        try fm.moveItem(at: downloadedApp, to: cached)
    }

    /// All running process command lines, sampled once per snapshot (one `ps` call
    /// instead of one `pgrep` per instance) to keep the background watcher light.
    private func runningCommandsLocked() -> [String] {
        guard let output = try? Shell.run("/bin/ps", ["-axo", "command="], quiet: true) else {
            return []
        }
        return output.split(whereSeparator: \.isNewline).map(String.init)
    }

    /// PIDs of every running process launched from the official Roblox bundle or
    /// any generated copy. Matches `Contents/` so helper processes inside each
    /// bundle are included, and also catches any `Roblox-*.app` left under the
    /// instances directory. The current process is always excluded.
    private func runningRobloxPIDsLocked() -> [pid_t] {
        guard let output = try? Shell.run("/bin/ps", ["-axo", "pid=,command="], quiet: true) else {
            return []
        }

        var prefixes: [String] = []
        let apps = knownNumbersLocked().map { number -> URL in
            number == 1 ? config.sourceApp : instanceURL(number)
        }
        for app in apps {
            for base in [app.path, URL(fileURLWithPath: app.path).resolvingSymlinksInPath().path] {
                let prefix = base + "/Contents/"
                if !prefixes.contains(prefix) {
                    prefixes.append(prefix)
                }
            }
        }
        let instancesPrefix = config.instancesDirectory.path + "/Roblox-"
        let resolvedInstancesPrefix = URL(fileURLWithPath: config.instancesDirectory.path)
            .resolvingSymlinksInPath().path + "/Roblox-"
        let currentPID = getpid()

        var pids = Set<pid_t>()
        for line in output.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard let separator = trimmed.firstIndex(where: { $0 == " " || $0 == "\t" }) else { continue }
            let pidText = trimmed[..<separator]
            let command = trimmed[separator...].trimmingCharacters(in: .whitespaces)
            guard let pid = pid_t(pidText), pid > 0, pid != currentPID else { continue }
            let matchesApp = prefixes.contains { command.contains($0) }
            let matchesInstanceDirectory = command.contains(instancesPrefix)
                || command.contains(resolvedInstancesPrefix)
            if matchesApp || matchesInstanceDirectory {
                pids.insert(pid)
            }
        }
        return pids.sorted()
    }

    /// A process is considered alive unless it is gone or already a zombie.
    /// Zombie children may remain visible to `kill(pid, 0)` until reaped.
    private func isProcessAlive(_ pid: pid_t) -> Bool {
        if Darwin.kill(pid, 0) != 0 {
            return errno == EPERM
        }
        guard let state = try? Shell.run(
            "/bin/ps",
            ["-p", String(pid), "-o", "stat="],
            quiet: true
        ) else {
            return false
        }
        return !state.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("Z")
    }

    private func alivePIDs(_ pids: [pid_t]) -> [pid_t] {
        pids.filter(isProcessAlive)
    }

    private func waitForProcessExit(_ pids: [pid_t], timeout: TimeInterval) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if alivePIDs(pids).isEmpty { return }
            Thread.sleep(forTimeInterval: 0.05)
        }
    }

    private func runningInstanceNumbersLocked(numbers: [Int], commands: [String]) -> Set<Int> {
        var running = Set<Int>()
        for number in numbers where isRunningLocked(number: number, commands: commands) {
            running.insert(number)
        }
        return running
    }

    private func isRunningLocked(number: Int, commands: [String]) -> Bool {
        let appPath = number == 1 ? config.sourceApp.path : instanceURL(number).path
        guard fm.fileExists(atPath: appPath) else { return false }

        let resolved = URL(fileURLWithPath: appPath).resolvingSymlinksInPath().path
        var prefixes = [appPath + "/Contents/MacOS/"]
        let resolvedPrefix = resolved + "/Contents/MacOS/"
        if resolvedPrefix != prefixes[0] {
            prefixes.append(resolvedPrefix)
        }

        return commands.contains { command in
            prefixes.contains { command.contains($0) }
        }
    }

    private func readPlistInfo(at app: URL) throws -> (identity: SourceIdentity, bundleIdentifier: String) {
        let plist = app.appendingPathComponent("Contents/Info.plist")

        let plistData: Data
        do {
            plistData = try Data(contentsOf: plist)
        } catch {
            throw AppError.message("Could not read \(plist.path): \(error.localizedDescription)")
        }

        let plistObject: Any
        do {
            plistObject = try PropertyListSerialization.propertyList(
                from: plistData,
                options: [],
                format: nil
            )
        } catch {
            throw AppError.message("Could not parse \(plist.path): \(error.localizedDescription)")
        }

        guard let dictionary = plistObject as? [String: Any] else {
            throw AppError.message("Unexpected plist format at \(plist.path).")
        }

        let shortVersion = dictionary["CFBundleShortVersionString"] as? String ?? "unknown"
        let buildVersion = dictionary["CFBundleVersion"] as? String ?? ""
        let bundleID = dictionary["CFBundleIdentifier"] as? String ?? Self.officialBundleIdentifier

        return (
            SourceIdentity(shortVersion: shortVersion, buildVersion: buildVersion),
            bundleID
        )
    }

    private func open(_ app: URL) throws {
        try Shell.run("/usr/bin/open", [app.path], quiet: true)
    }

    private func ensureDirectories() throws {
        try fm.createDirectory(
            at: config.instancesDirectory,
            withIntermediateDirectories: true
        )
    }

    private func instanceURL(_ number: Int) -> URL {
        config.instancesDirectory
            .appendingPathComponent("Roblox-\(number).app", isDirectory: true)
    }

    private func bundleIdentifier(_ number: Int) -> String {
        "com.roblox.RobloxPlayer.instance\(number)"
    }

    private func defaultName(_ number: Int) -> String {
        number == 1 ? "Roblox" : "Instance \(number)"
    }

    private func loadState() throws {
        guard fm.fileExists(atPath: config.stateFile.path) else {
            state = State()
            return
        }

        do {
            let data = try Data(contentsOf: config.stateFile)
            state = try JSONDecoder().decode(State.self, from: data)
        } catch {
            throw AppError.message("Could not read state file: \(error.localizedDescription)")
        }
    }

    private func saveState() throws {
        try fm.createDirectory(
            at: config.dataDirectory,
            withIntermediateDirectories: true
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(state)
        try data.write(to: config.stateFile, options: .atomic)
    }

    private func loadMeta() throws {
        guard fm.fileExists(atPath: config.metaFile.path) else {
            meta = InstancesMeta()
            return
        }

        do {
            let data = try Data(contentsOf: config.metaFile)
            meta = try JSONDecoder().decode(InstancesMeta.self, from: data)
        } catch {
            throw AppError.message("Could not read metadata file: \(error.localizedDescription)")
        }
    }

    private func saveMeta() throws {
        try fm.createDirectory(
            at: config.dataDirectory,
            withIntermediateDirectories: true
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(meta)
        try data.write(to: config.metaFile, options: .atomic)
    }

    /// Discovers generated bundle directories named `Roblox-<n>.app` (n >= 2).
    private func discoveredNumbersLocked() -> Set<Int> {
        guard let urls = try? fm.contentsOfDirectory(
            at: config.instancesDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var numbers = Set<Int>()
        for url in urls {
            let name = url.lastPathComponent
            guard name.hasPrefix("Roblox-"), name.hasSuffix(".app") else { continue }
            let middle = name.dropFirst("Roblox-".count).dropLast(".app".count)
            guard let number = Int(middle), number >= 2 else { continue }
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir {
                numbers.insert(number)
            }
        }
        return numbers
    }

    private func knownNumbersLocked() -> [Int] {
        var numbers: Set<Int> = [1]
        for key in state.instances.keys {
            if let n = Int(key), n >= 1 { numbers.insert(n) }
        }
        for key in meta.instances.keys {
            if let n = Int(key), n >= 1 { numbers.insert(n) }
        }
        numbers.formUnion(discoveredNumbersLocked())
        return numbers.sorted()
    }

    /// Ensures every known instance has metadata and drops invalid entries.
    /// Returns true when `meta` changed and needs to be persisted.
    private func reconcileMeta() -> Bool {
        let before = meta
        var updated = meta
        updated.instances = updated.instances.filter { entry in
            guard let n = Int(entry.key), n >= 1 else { return false }
            return entry.value.number == n
        }
        for number in knownNumbersLocked() {
            let key = String(number)
            if updated.instances[key] == nil {
                updated.instances[key] = InstanceMetadata(
                    number: number,
                    name: defaultName(number),
                    order: number
                )
            }
        }
        meta = updated
        return meta != before
    }
}
