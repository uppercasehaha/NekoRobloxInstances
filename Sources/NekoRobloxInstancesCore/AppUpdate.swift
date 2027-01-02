import CryptoKit
import Foundation

/// Public NekoRobloxInstances link shown as a compact icon in the footer.
public enum AppLinks {
    public static let github = URL(string: "https://github.com/uppercasehaha/NekoRobloxInstances")!
}

/// Latest NekoRobloxInstances release published on GitHub.
public struct AppRelease: Equatable, Sendable {
    /// Numeric version without the leading `v` (for example `1.1.0`).
    public let version: String
    public let tagName: String
    public let title: String?
    public let notes: String?
    public let releaseURL: URL?
    public let downloadURL: URL?
    public let signatureURL: URL?

    public init(
        version: String,
        tagName: String,
        title: String? = nil,
        notes: String? = nil,
        releaseURL: URL? = nil,
        downloadURL: URL? = nil,
        signatureURL: URL? = nil
    ) {
        self.version = version
        self.tagName = tagName
        self.title = title
        self.notes = notes
        self.releaseURL = releaseURL
        self.downloadURL = downloadURL
        self.signatureURL = signatureURL
    }
}

/// Checks the app's own GitHub Releases and installs the matching macOS build.
/// Uses the same lightweight `curl` + `ditto` + `codesign` tooling as Roblox updates.
public enum AppUpdateChecker {
    public static let repository = "uppercasehaha/NekoRobloxInstances"
    public static let bundleIdentifier = "com.uppercasehaha.NekoRobloxInstances"
    public static let assetName = "NekoRobloxInstances-macos-arm64.zip"
    public static let signatureAssetName = assetName + ".sig"
    /// Pinned Ed25519 public key for release archive signatures. The matching
    /// private key is kept outside this repository by the maintainer. A
    /// compromised GitHub repository or release page cannot produce an update
    /// that passes verification without this key.
    public static let releaseSigningPublicKeyBase64 = "kAgrLfzKyOPKi94XBd1AEjvo/0B1hk/BwltuvZvB22U="
    public static let latestReleaseEndpoint = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
    public static let releasesPageURL = URL(string: "https://github.com/\(repository)/releases/latest")!

    private static let releasePathPrefix = "/uppercasehaha/NekoRobloxInstances/releases/"

    /// Version of the running app bundle (`CFBundleShortVersionString`), or `dev` when run unbundled.
    public static func currentVersion(bundle: Bundle = .main) -> String {
        guard let raw = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else {
            return "dev"
        }
        let normalized = normalizedVersion(raw)
        return normalized.isEmpty ? "dev" : normalized
    }

    /// Strips a leading `v` and any pre-release/build suffix (`-beta`, `+build`).
    public static func normalizedVersion(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.first == "v" || value.first == "V" {
            value.removeFirst()
        }
        if let cut = value.firstIndex(where: { $0 == "-" || $0 == "+" }) {
            value = String(value[..<cut])
        }
        return value
    }

    /// Returns true when `candidate` is a newer dotted numeric version than `current`.
    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        guard let lhs = numericComponents(normalizedVersion(candidate)),
              let rhs = numericComponents(normalizedVersion(current)) else {
            return false
        }
        for index in 0..<max(lhs.count, rhs.count) {
            let left = index < lhs.count ? lhs[index] : 0
            let right = index < rhs.count ? rhs[index] : 0
            if left != right { return left > right }
        }
        return false
    }

    /// Parses GitHub's `GET /repos/{owner}/{repo}/releases/latest` response.
    public static func parseRelease(data: Data) throws -> AppRelease {
        struct Asset: Decodable {
            let name: String
            let browser_download_url: String
        }
        struct Payload: Decodable {
            let tag_name: String
            let name: String?
            let html_url: String?
            let body: String?
            let draft: Bool?
            let prerelease: Bool?
            let assets: [Asset]?
        }

        let payload: Payload
        do {
            payload = try JSONDecoder().decode(Payload.self, from: data)
        } catch {
            throw AppError.message("Unexpected response from GitHub releases.")
        }
        if payload.draft == true || payload.prerelease == true {
            throw AppError.message("GitHub returned a draft or pre-release instead of the latest stable release.")
        }

        let tag = payload.tag_name.trimmingCharacters(in: .whitespacesAndNewlines)
        let version = normalizedVersion(tag)
        guard !tag.isEmpty, numericComponents(version) != nil else {
            throw AppError.message("GitHub release has an invalid version tag.")
        }

        let releaseURL = sanitized(payload.html_url, pathPrefix: releasePathPrefix)
            ?? URL(string: "https://github.com/\(repository)/releases/tag/\(tag.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? tag)")

        let asset = payload.assets?.first { $0.name == assetName }
        let downloadURL = asset.flatMap {
            sanitized($0.browser_download_url, pathPrefix: releasePathPrefix + "download/")
        }
        let signatureAsset = payload.assets?.first { $0.name == signatureAssetName }
        let signatureURL = signatureAsset.flatMap {
            sanitized($0.browser_download_url, pathPrefix: releasePathPrefix + "download/")
        }

        let title = payload.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let notes = payload.body?.trimmingCharacters(in: .whitespacesAndNewlines)

        return AppRelease(
            version: version,
            tagName: tag,
            title: (title?.isEmpty == false) ? title : nil,
            notes: (notes?.isEmpty == false) ? notes : nil,
            releaseURL: releaseURL,
            downloadURL: downloadURL,
            signatureURL: signatureURL
        )
    }

    /// Queries GitHub's public latest-release endpoint (unauthenticated, no token stored).
    public static func fetchLatestRelease() throws -> AppRelease {
        let output: String
        do {
            output = try Shell.run(
                "/usr/bin/curl",
                [
                    "--fail", "--silent", "--show-error", "--location",
                    "--connect-timeout", "10", "--max-time", "20",
                    "-H", "Accept: application/vnd.github+json",
                    "-H", "User-Agent: NekoRobloxInstances",
                    latestReleaseEndpoint.absoluteString
                ],
                quiet: true
            )
        } catch {
            throw AppError.message("GitHub is unreachable: \(error)")
        }
        return try parseRelease(data: Data(output.utf8))
    }

    /// Downloads the release zip and detached Ed25519 signature, verifies the
    /// pinned signature before extracting anything, then verifies bundle
    /// identity/version/codesign and replaces `targetApp` in place.
    public static func downloadAndInstallUpdate(
        release: AppRelease,
        targetApp: URL,
        progress: ProgressHandler? = nil,
        verificationPublicKeyBase64: String = releaseSigningPublicKeyBase64
    ) throws {
        guard let downloadURL = release.downloadURL else {
            throw AppError.message("Release \(release.version) has no macOS app download. Open the GitHub release page instead.")
        }
        guard let signatureURL = release.signatureURL else {
            throw AppError.message("Release \(release.version) has no update signature. Open the GitHub release page instead.")
        }

        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .appendingPathComponent("neko-roblox-instances-update-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let zipURL = root.appendingPathComponent("NekoRobloxInstances.zip")
        let signatureFileURL = root.appendingPathComponent("NekoRobloxInstances.zip.sig")
        progress?("Downloading v\(release.version)…")
        for (url, destination) in [(downloadURL, zipURL), (signatureURL, signatureFileURL)] {
            do {
                try Shell.run(
                    "/usr/bin/curl",
                    [
                        "--fail", "--location", "--silent", "--show-error",
                        "--retry", "2", "--retry-delay", "1",
                        "--connect-timeout", "15", "--max-time", "300",
                        "--output", destination.path,
                        url.absoluteString
                    ],
                    quiet: true
                )
            } catch {
                throw AppError.message("Could not download update \(release.version): \(error)")
            }
        }

        progress?("Verifying v\(release.version)…")
        let archiveData: Data
        let signatureText: String
        do {
            archiveData = try Data(contentsOf: zipURL)
            signatureText = try String(contentsOf: signatureFileURL, encoding: .utf8)
        } catch {
            throw AppError.message("Could not read update \(release.version): \(error)")
        }
        guard verifyDetachedSignature(
            message: archiveData,
            signatureBase64: signatureText,
            publicKeyBase64: verificationPublicKeyBase64
        ) else {
            throw AppError.message("Update signature verification failed. The download was not installed.")
        }

        let unzipDir = root.appendingPathComponent("Unzipped", isDirectory: true)
        try fm.createDirectory(at: unzipDir, withIntermediateDirectories: true)
        do {
            try Shell.run("/usr/bin/ditto", ["-x", "-k", zipURL.path, unzipDir.path], quiet: true)
        } catch {
            throw AppError.message("Could not extract update \(release.version): \(error)")
        }

        let staged = unzipDir.appendingPathComponent("NekoRobloxInstances.app", isDirectory: true)
        guard fm.fileExists(atPath: staged.path) else {
            throw AppError.message("Downloaded update did not contain NekoRobloxInstances.app.")
        }

        let info = try bundleInfo(at: staged)
        guard info.identifier == bundleIdentifier else {
            throw AppError.message("Downloaded update has an unexpected bundle identifier.")
        }
        guard normalizedVersion(info.version) == release.version else {
            throw AppError.message(
                "Downloaded update version mismatch: expected \(release.version), got \(info.version)."
            )
        }
        try verifySignature(at: staged)

        try installPreparedUpdate(stagedApp: staged, targetApp: targetApp, progress: progress)
    }

    /// Verifies a detached Ed25519 signature over raw archive bytes. The release
    /// signature file is base64 text; the pinned public key is base64 raw Ed25519.
    public static func verifyDetachedSignature(
        message: Data,
        signatureBase64: String,
        publicKeyBase64: String = releaseSigningPublicKeyBase64
    ) -> Bool {
        let cleanedSignature = signatureBase64.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let signature = Data(base64Encoded: cleanedSignature),
              signature.count == 64,
              let publicKeyData = Data(base64Encoded: publicKeyBase64),
              publicKeyData.count == 32,
              let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKeyData) else {
            return false
        }
        return publicKey.isValidSignature(signature, for: message)
    }

    /// Replaces `targetApp` with an already extracted, cryptographically verified
    /// update bundle. Restores the original bundle if copying or codesign verification fails.
    private static func installPreparedUpdate(
        stagedApp: URL,
        targetApp: URL,
        progress: ProgressHandler? = nil
    ) throws {
        let fm = FileManager.default
        let target = targetApp.standardizedFileURL.resolvingSymlinksInPath()
        let staged = stagedApp.standardizedFileURL

        guard target.pathExtension == "app", fm.fileExists(atPath: target.path) else {
            throw AppError.message("Current app bundle was not found at \(target.path).")
        }
        let targetInfo = try bundleInfo(at: target)
        guard targetInfo.identifier == bundleIdentifier else {
            throw AppError.message("Refusing to replace an app that is not NekoRobloxInstances.")
        }
        let stagedInfo = try bundleInfo(at: staged)
        guard stagedInfo.identifier == bundleIdentifier else {
            throw AppError.message("Downloaded update has an unexpected bundle identifier.")
        }
        try verifySignature(at: staged)

        let parent = target.deletingLastPathComponent()
        guard fm.isWritableFile(atPath: parent.path) else {
            throw AppError.message(
                "No permission to update \(parent.path). Move the app to ~/Applications or download the release from GitHub."
            )
        }

        let backup = parent.appendingPathComponent(
            ".\(target.lastPathComponent).backup-\(UUID().uuidString)",
            isDirectory: true
        )
        try fm.moveItem(at: target, to: backup)
        do {
            progress?("Installing v\(normalizedVersion(stagedInfo.version))…")
            try Shell.run("/usr/bin/ditto", [staged.path, target.path], quiet: true)
            try verifySignature(at: target)
        } catch {
            try? fm.removeItem(at: target)
            try? fm.moveItem(at: backup, to: target)
            throw AppError.message("Could not install update: \(error)")
        }
        try? fm.removeItem(at: backup)
    }

    // MARK: - Helpers

    private static func numericComponents(_ version: String) -> [Int]? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard !part.isEmpty,
                  part.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let value = Int(part) else {
                return nil
            }
            numbers.append(value)
        }
        return numbers
    }

    private static func sanitized(_ raw: String?, pathPrefix: String) -> URL? {
        guard let raw,
              let components = URLComponents(string: raw),
              components.scheme == "https",
              components.host?.lowercased() == "github.com",
              components.path.hasPrefix(pathPrefix) else {
            return nil
        }
        return components.url
    }

    private static func bundleInfo(at app: URL) throws -> (identifier: String, version: String) {
        let plist = app.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist) else {
            throw AppError.message("App bundle is missing Contents/Info.plist.")
        }
        guard let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dictionary = object as? [String: Any] else {
            throw AppError.message("App bundle has an invalid Info.plist.")
        }
        return (
            dictionary["CFBundleIdentifier"] as? String ?? "",
            dictionary["CFBundleShortVersionString"] as? String ?? ""
        )
    }

    private static func verifySignature(at app: URL) throws {
        do {
            try Shell.run("/usr/bin/codesign", ["--verify", "--strict", app.path], quiet: true)
        } catch {
            throw AppError.message("Update failed signature verification: \(error)")
        }
    }
}
