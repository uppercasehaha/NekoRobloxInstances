import Foundation
import Security

/// Keeps generated, ad-hoc-signed Roblox copies from triggering macOS keychain
/// password prompts when they read or update Roblox's shared Studio credential.
///
/// The stock item lives in the login keychain and is locked to Roblox Corporation's
/// Developer ID (application ACL + `teamid:2CFABCH843` partition list), so a
/// re-signed copy can never satisfy either gate without prompting. Instead of
/// touching the user's login keychain or `/Applications/Roblox.app`, this creates
/// a private keychain with a placeholder item and places that keychain first in
/// the user's keychain search list.
///
/// Security hardening:
/// - No keychain password is stored on disk. The private keychain's password is a
///   fresh random value generated only in memory while the keychain is created,
///   and is passed to `security` over stdin, never argv or environment. An
///   existing unlocked keychain is reused without its password; a locked keychain
///   (for example after a reboot) is discarded and recreated with a new password.
/// - The placeholder ACL is **not** `-A` (allow any application). Only the official
///   `/Applications/Roblox.app` and existing generated `Roblox-<n>.app` bundles are
///   listed as trusted applications (`-T`), so other apps cannot read a value Roblox
///   may write there without macOS authorization.
/// - NekoRobloxInstances itself never reads the item's secret value; it only checks
///   metadata and replaces the empty placeholder when Roblox deletes it or when a
///   copy is rebuilt. The original login-keychain item is never modified.
public enum KeychainBridge {
    /// The only keychain item Roblox Player reads/writes for Studio session sharing.
    /// Roblox stores it as a generic password whose account *and* service are both
    /// this exact URL string. Both attributes must match or the query falls through
    /// to the login keychain and triggers a macOS password prompt.
    public static let sharedAccount = "https://www.roblox.com/:SharedROBLOSECURITYForStudio"
    public static let sharedService = sharedAccount

    public struct Prepared: Sendable, Equatable {
        public let keychainPath: String
        public let createdKeychain: Bool
        public let createdItem: Bool
        public let updatedSearchList: Bool
        public let searchList: [String]
    }

    /// Sidecar password file created by older builds. Current builds keep no
    /// keychain password on disk and remove this file during prepare/replant.
    public static func legacyPasswordFileURL(for keychainURL: URL) -> URL {
        keychainURL.deletingLastPathComponent()
            .appendingPathComponent(".\(keychainURL.lastPathComponent).password")
    }

    /// Existing Roblox bundles that are allowed to read the placeholder through
    /// the macOS keychain API: the official app plus generated copies.
    public static func trustedAppPaths(sourceApp: URL, instancesDirectory: URL) -> [String] {
        let fm = FileManager.default
        var candidates = [sourceApp.path]
        if let entries = try? fm.contentsOfDirectory(
            at: instancesDirectory,
            includingPropertiesForKeys: nil,
            options: []
        ) {
            for url in entries
                where url.pathExtension == "app" && url.lastPathComponent.hasPrefix("Roblox-")
            {
                candidates.append(url.path)
            }
        }
        return normalizedExistingPaths(candidates)
    }

    private static func normalizedExistingPaths(_ paths: [String]) -> [String] {
        let fm = FileManager.default
        var seen = Set<String>()
        var result: [String] = []
        for path in paths {
            let canonical = canonicalPath(path)
            guard fm.fileExists(atPath: canonical), !seen.contains(canonical) else { continue }
            seen.insert(canonical)
            result.append(canonical)
        }
        return result
    }

    /// Creates the private keychain and placeholder item if needed, unlocks the
    /// keychain, and (when enabled) puts it first in the user's search list.
    @discardableResult
    public static func prepare(
        keychainURL: URL = Config.defaultKeychainURL,
        updateSearchList: Bool = true,
        trustedAppPaths: [String] = KeychainBridge.trustedAppPaths(
            sourceApp: Config.default.sourceApp,
            instancesDirectory: Config.default.instancesDirectory
        )
    ) throws -> Prepared {
        let fm = FileManager.default
        let directory = keychainURL.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw AppError.message("Could not prepare the shared keychain: \(error.localizedDescription)")
        }

        let createdKeychain = try ensureUsableKeychain(at: keychainURL)
        removeLegacyPasswordFile(for: keychainURL)

        // Roblox may populate this item with a session cookie later; keep the
        // keychain readable only by its owner.
        try securePermissions(at: keychainURL, label: "shared keychain")
        try disableAutoLock(keychainURL: keychainURL)
        let createdItem = try ensurePlaceholderItem(
            at: keychainURL,
            trustedAppPaths: trustedAppPaths
        )

        var updatedSearchList = false
        var finalList: [String] = []
        if updateSearchList {
            let existing = try currentSearchList()
            let canonical = canonicalPath(keychainURL.path)
            finalList = mergedSearchList(existing: existing, prepending: canonical)
            if finalList != existing {
                do {
                    try Shell.run(
                        "/usr/bin/security",
                        ["list-keychains", "-d", "user", "-s"] + finalList,
                        quiet: true
                    )
                    updatedSearchList = true
                } catch {
                    throw AppError.message("Could not update the keychain search list: \(error)")
                }
            }
        } else {
            finalList = [canonicalPath(keychainURL.path)]
        }

        return Prepared(
            keychainPath: canonicalPath(keychainURL.path),
            createdKeychain: createdKeychain,
            createdItem: createdItem,
            updatedSearchList: updatedSearchList,
            searchList: finalList
        )
    }

    /// Silently ensures the private keychain is usable if it already exists.
    /// Recreates a locked keychain with a fresh in-memory password.
    public static func unlockIfPresent(
        keychainURL: URL = Config.defaultKeychainURL,
        updateSearchList: Bool = false
    ) {
        guard FileManager.default.fileExists(atPath: keychainURL.path) else { return }
        do {
            let recreated = try ensureUsableKeychain(at: keychainURL)
            if recreated && updateSearchList {
                _ = try updateSearchListToInclude(keychainURL)
            }
            try? disableAutoLock(keychainURL: keychainURL)
            try? securePermissions(at: keychainURL, label: "shared keychain")
            removeLegacyPasswordFile(for: keychainURL)
        } catch {
            // Best-effort repair must never interrupt the app or show a prompt.
        }
    }

    /// Silently unlocks the private keychain and restores the placeholder item if
    /// Roblox deleted it after reading it, or migrates an older permissive item to
    /// the restricted ACL. Call this before every Roblox launch and periodically
    /// while the app is open so the next launch cannot fall through to the login
    /// keychain.
    public static func replantIfPresent(
        keychainURL: URL = Config.defaultKeychainURL,
        trustedAppPaths: [String] = KeychainBridge.trustedAppPaths(
            sourceApp: Config.default.sourceApp,
            instancesDirectory: Config.default.instancesDirectory
        ),
        updateSearchList: Bool = false
    ) {
        guard FileManager.default.fileExists(atPath: keychainURL.path) else { return }
        do {
            let recreated = try ensureUsableKeychain(at: keychainURL)
            if recreated && updateSearchList {
                _ = try? updateSearchListToInclude(keychainURL)
            }
            try? disableAutoLock(keychainURL: keychainURL)
            try? securePermissions(at: keychainURL, label: "shared keychain")
            removeLegacyPasswordFile(for: keychainURL)
            _ = try ensurePlaceholderItem(at: keychainURL, trustedAppPaths: trustedAppPaths)
        } catch {
            // Periodic repair must never interrupt the app or show a prompt.
        }
    }

    /// Replaces the placeholder with a fresh empty item whose ACL trusts exactly
    /// the current Roblox bundles. Called after a copy is built or re-signed,
    /// because ad-hoc code signing changes the copy's cdhash.
    public static func refreshPlaceholder(
        keychainURL: URL = Config.defaultKeychainURL,
        trustedAppPaths: [String] = KeychainBridge.trustedAppPaths(
            sourceApp: Config.default.sourceApp,
            instancesDirectory: Config.default.instancesDirectory
        ),
        updateSearchList: Bool = false
    ) throws {
        guard FileManager.default.fileExists(atPath: keychainURL.path) else { return }
        let recreated = try ensureUsableKeychain(at: keychainURL)
        if recreated && updateSearchList {
            _ = try updateSearchListToInclude(keychainURL)
        }
        try? disableAutoLock(keychainURL: keychainURL)
        try? securePermissions(at: keychainURL, label: "shared keychain")
        removeLegacyPasswordFile(for: keychainURL)
        _ = try ensurePlaceholderItem(
            at: keychainURL,
            trustedAppPaths: trustedAppPaths,
            forceRefresh: true
        )
    }

    /// Adds our keychain at the front of the user search list when needed.
    private static func updateSearchListToInclude(_ keychainURL: URL) throws -> Bool {
        let existing = try currentSearchList()
        let canonical = canonicalPath(keychainURL.path)
        let finalList = mergedSearchList(existing: existing, prepending: canonical)
        guard finalList != existing else { return false }
        do {
            try Shell.run(
                "/usr/bin/security",
                ["list-keychains", "-d", "user", "-s"] + finalList,
                quiet: true
            )
        } catch {
            throw AppError.message("Could not update the keychain search list: \(error)")
        }
        return true
    }

    /// Reads the current user keychain search list in display order.
    public static func currentSearchList() throws -> [String] {
        do {
            let output = try Shell.run(
                "/usr/bin/security",
                ["list-keychains", "-d", "user"],
                quiet: true
            )
            return parseSearchList(output)
        } catch {
            throw AppError.message("Could not read the keychain search list: \(error)")
        }
    }

    /// Parses `security list-keychains` output (one quoted path per line).
    public static func parseSearchList(_ output: String) -> [String] {
        output.split(whereSeparator: \.isNewline).compactMap { rawLine in
            var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.count >= 2, line.hasPrefix("\""), line.hasSuffix("\"") {
                line.removeFirst()
                line.removeLast()
            }
            return line.isEmpty ? nil : line
        }
    }

    /// Returns `existing` with our keychain first, preserving all other entries
    /// and dropping duplicate references to our own keychain.
    public static func mergedSearchList(existing: [String], prepending keychainPath: String) -> [String] {
        let target = canonicalPath(keychainPath)
        var result = [target]
        for path in existing where canonicalPath(path) != target {
            result.append(path)
        }
        return result
    }

    /// Resolves symlinks when possible so comparison matches `security`'s output.
    public static func canonicalPath(_ path: String) -> String {
        if let resolved = realpath(path, nil) {
            defer { free(resolved) }
            return String(cString: resolved)
        }
        if path.hasPrefix("/var/") && !path.hasPrefix("/private/var/") {
            return "/private" + path
        }
        return URL(fileURLWithPath: path).standardizedFileURL.path
    }

    /// Reports whether the placeholder item's ACL is restricted to `trustedAppPaths`
    /// and does not grant decrypt/export rights to all applications.
    public static func isPlaceholderACLRestricted(
        keychainURL: URL,
        trustedAppPaths: [String]
    ) throws -> Bool {
        let allowed = normalizedExistingPaths(trustedAppPaths)
        guard !allowed.isEmpty else { return false }
        let dump = try dumpKeychain(keychainURL)
        return isACLSecure(dump: dump, trustedAppPaths: allowed)
    }

    // MARK: - Password and lifecycle handling

    /// Returns true when a new keychain had to be created. An existing unlocked
    /// keychain is reused without needing its password. A locked keychain is
    /// discarded and recreated with a fresh random password that exists only in
    /// memory while the keychain is created and unlocked.
    private static func ensureUsableKeychain(at keychainURL: URL) throws -> Bool {
        let fm = FileManager.default
        let existed = fm.fileExists(atPath: keychainURL.path)
        if existed && isKeychainUnlocked(keychainURL) {
            return false
        }
        if existed {
            do {
                try Shell.run(
                    "/usr/bin/security",
                    ["delete-keychain", keychainURL.path],
                    quiet: true
                )
            } catch {
                if fm.fileExists(atPath: keychainURL.path) {
                    throw AppError.message("Could not replace the locked shared keychain: \(error)")
                }
            }
        }

        let password = generatePassword()
        do {
            // Pass the password over stdin. Never put it in process arguments or
            // the environment, where same-user process inspection could read it.
            try Shell.run(
                "/usr/bin/security",
                ["create-keychain", keychainURL.path],
                input: "\(password)\n\(password)\n",
                quiet: true
            )
            try Shell.run(
                "/usr/bin/security",
                ["unlock-keychain", keychainURL.path],
                input: "\(password)\n",
                quiet: true
            )
        } catch {
            throw AppError.message("Could not create the shared keychain: \(error)")
        }
        return true
    }

    private static func isKeychainUnlocked(_ keychainURL: URL) -> Bool {
        var keychain: SecKeychain?
        guard SecKeychainOpen(keychainURL.path, &keychain) == errSecSuccess,
              let keychain else {
            return false
        }
        var status: SecKeychainStatus = 0
        guard SecKeychainGetStatus(keychain, &status) == errSecSuccess else {
            return false
        }
        return (status & kSecUnlockStateStatus) != 0
    }

    private static func generatePassword() -> String {
        var generator = SystemRandomNumberGenerator()
        var bytes: [UInt8] = []
        bytes.reserveCapacity(32)
        for _ in 0..<32 {
            bytes.append(UInt8.random(in: 0...255, using: &generator))
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func removeLegacyPasswordFile(for keychainURL: URL) {
        let url = legacyPasswordFileURL(for: keychainURL)
        if FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private static func securePermissions(at url: URL, label: String) throws {
        do {
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: url.path
            )
        } catch {
            throw AppError.message("Could not secure the \(label): \(error)")
        }
    }

    /// Custom keychains are created with a 5-minute timeout and lock-on-sleep by
    /// default. If the helper app is closed or the Mac sleeps, Roblox would then
    /// hit a locked keychain and show a password dialog the user cannot answer.
    /// Disabling both keeps the empty placeholder silently accessible after the
    /// helper unlocks it.
    private static func disableAutoLock(keychainURL: URL) throws {
        do {
            try Shell.run(
                "/usr/bin/security",
                ["set-keychain-settings", keychainURL.path],
                quiet: true
            )
        } catch {
            throw AppError.message("Could not keep the shared keychain unlocked: \(error)")
        }
    }

    // MARK: - Placeholder item

    private static func itemExists(at keychainURL: URL) -> Bool {
        (try? Shell.run(
            "/usr/bin/security",
            [
                "find-generic-password",
                "-a", sharedAccount,
                "-s", sharedService,
                keychainURL.path
            ],
            quiet: true
        )) != nil
    }

    private static func dumpKeychain(_ keychainURL: URL) throws -> String {
        do {
            return try Shell.run(
                "/usr/bin/security",
                ["dump-keychain", "-a", keychainURL.path],
                quiet: true
            )
        } catch {
            throw AppError.message("Could not inspect the shared keychain ACL: \(error)")
        }
    }

    private static func deletePlaceholderItems(at keychainURL: URL) throws {
        for _ in 0..<8 {
            guard itemExists(at: keychainURL) else { return }
            do {
                _ = try Shell.run(
                    "/usr/bin/security",
                    [
                        "delete-generic-password",
                        "-a", sharedAccount,
                        "-s", sharedService,
                        keychainURL.path
                    ],
                    quiet: true
                )
            } catch {
                throw AppError.message("Could not replace the keychain placeholder: \(error)")
            }
        }
        if itemExists(at: keychainURL) {
            throw AppError.message("Could not replace the keychain placeholder.")
        }
    }

    private static func ensurePlaceholderItem(
        at keychainURL: URL,
        trustedAppPaths: [String],
        forceRefresh: Bool = false
    ) throws -> Bool {
        let allowed = normalizedExistingPaths(trustedAppPaths)
        guard !allowed.isEmpty else {
            throw AppError.message(
                "Could not secure the keychain placeholder: no existing Roblox app bundles were found."
            )
        }

        let exists = itemExists(at: keychainURL)
        var needsAdd = !exists || forceRefresh
        if exists && !forceRefresh {
            let dump = try dumpKeychain(keychainURL)
            if isACLSecure(dump: dump, trustedAppPaths: allowed) {
                return false
            }
            needsAdd = true
        }

        if exists && needsAdd {
            try deletePlaceholderItems(at: keychainURL)
        }

        if needsAdd {
            var arguments = [
                "add-generic-password",
                "-a", sharedAccount,
                "-s", sharedService,
                "-l", sharedAccount,
                "-w", ""
            ]
            // Never use -A: only the official Roblox app and generated copies
            // are trusted to read/decrypt this item through the keychain API.
            for path in allowed {
                arguments.append(contentsOf: ["-T", path])
            }
            arguments.append(keychainURL.path)

            do {
                try Shell.run("/usr/bin/security", arguments, quiet: true)
            } catch {
                throw AppError.message("Could not create the keychain placeholder: \(error)")
            }
        }

        // Confirm the item is discoverable through the same query Roblox uses
        // and that its ACL really is restricted to the expected bundles.
        guard itemExists(at: keychainURL) else {
            throw AppError.message("Could not verify the keychain placeholder.")
        }
        let dump = try dumpKeychain(keychainURL)
        guard isACLSecure(dump: dump, trustedAppPaths: allowed) else {
            throw AppError.message("The keychain placeholder ACL is not restricted to Roblox apps.")
        }
        return needsAdd
    }

    /// Parses `security dump-keychain -a` output and checks that the decrypt
    /// authorization for our placeholder only trusts the supplied Roblox bundles.
    static func isACLSecure(dump: String, trustedAppPaths: [String]) -> Bool {
        let blocks = splitKeychainItems(dump)
        guard let block = blocks.first(where: { block in
            block.contains("\"acct\"<blob>=\"\(sharedAccount)\"")
                && block.contains("\"svce\"<blob>=\"\(sharedService)\"")
        }) else {
            return false
        }

        let entryChunks = block.components(separatedBy: "\n    entry ")
        var sawDecryptEntry = false
        var trustedPaths = Set<String>()
        for chunk in entryChunks.dropFirst() {
            let lines = chunk.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            guard let authLine = lines.first(where: { $0.contains("authorizations") }),
                  authLine.contains("decrypt") else {
                continue
            }
            sawDecryptEntry = true
            guard let appsIndex = lines.firstIndex(where: {
                $0.trimmingCharacters(in: .whitespaces).hasPrefix("applications")
            }) else {
                return false
            }
            let appsLine = lines[appsIndex].trimmingCharacters(in: .whitespaces)
            if appsLine.contains("<null>") {
                return false
            }
            for line in lines.dropFirst(appsIndex + 1) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if let path = applicationPath(fromDumpLine: trimmed) {
                    trustedPaths.insert(path)
                }
            }
        }
        guard sawDecryptEntry else { return false }
        return trustedPaths == Set(trustedAppPaths)
    }

    private static func splitKeychainItems(_ dump: String) -> [String] {
        var blocks: [String] = []
        var current: [String] = []
        for line in dump.split(separator: "\n", omittingEmptySubsequences: false) {
            let text = String(line)
            if text.hasPrefix("keychain:") {
                if !current.isEmpty {
                    blocks.append(current.joined(separator: "\n"))
                    current = []
                }
            }
            current.append(text)
        }
        if !current.isEmpty {
            blocks.append(current.joined(separator: "\n"))
        }
        return blocks
    }

    private static func applicationPath(fromDumpLine line: String) -> String? {
        guard let colon = line.firstIndex(of: ":"),
              line[..<colon].allSatisfy(\.isNumber) else {
            return nil
        }
        let afterColon = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        // Security prints either "(OK)" or a diagnostics status in parentheses;
        // the path is still the only application listed in the ACL entry.
        guard afterColon.hasSuffix(")"),
              let suffixStart = afterColon.range(of: " (", options: .backwards) else {
            return nil
        }
        return String(afterColon[..<suffixStart.lowerBound])
    }
}
