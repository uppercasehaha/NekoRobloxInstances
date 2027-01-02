import Foundation

public enum AppError: Error, CustomStringConvertible, LocalizedError, Sendable {
    case message(String)

    public var description: String {
        switch self {
        case .message(let text): return text
        }
    }

    public var errorDescription: String? { description }
}

/// Identifies the installed Roblox build an instance was generated from.
/// JSON schema used by the NekoRobloxInstances CLI (`shortVersion`, `buildVersion`).
public struct SourceIdentity: Codable, Equatable, Sendable {
    public let shortVersion: String
    public let buildVersion: String

    public init(shortVersion: String, buildVersion: String) {
        self.shortVersion = shortVersion
        self.buildVersion = buildVersion
    }

    public var display: String {
        if buildVersion.isEmpty || buildVersion == shortVersion {
            return shortVersion
        }
        return "\(shortVersion) (\(buildVersion))"
    }

    /// Returns true when this version is newer than `other`.
    /// Compares dotted numeric components first, then numeric build numbers.
    public func isNewer(than other: SourceIdentity) -> Bool {
        let lhs = Self.numericComponents(shortVersion)
        let rhs = Self.numericComponents(other.shortVersion)
        let count = max(lhs.count, rhs.count)
        for index in 0..<count {
            let left = index < lhs.count ? lhs[index] : 0
            let right = index < rhs.count ? rhs[index] : 0
            if left != right { return left > right }
        }
        if let left = Int(buildVersion), let right = Int(other.buildVersion), left != right {
            return left > right
        }
        return false
    }

    private static func numericComponents(_ value: String) -> [Int] {
        value.split(separator: ".").map { Int($0) ?? 0 }
    }
}

/// Official Roblox release information returned by the Roblox client-version API.
public struct RobloxRelease: Equatable, Sendable {
    public let version: String
    public let clientVersionUpload: String

    public init(version: String, clientVersionUpload: String) {
        self.version = version
        self.clientVersionUpload = clientVersionUpload
    }

    /// Official macOS player archive hosted on Roblox's setup CDN.
    public var downloadURL: URL? {
        URL(string: "https://setup.rbxcdn.com/mac/\(clientVersionUpload)-RobloxPlayer.zip")
    }
}

/// Result of checking Roblox's official version server / downloading an update.
public struct SourceUpdateReport: Equatable, Sendable {
    public let latestVersion: String?
    public let downloaded: Bool
    public let lines: [String]

    public init(latestVersion: String?, downloaded: Bool, lines: [String]) {
        self.latestVersion = latestVersion
        self.downloaded = downloaded
        self.lines = lines
    }
}

/// One generated instance recorded in `state.json`.
/// JSON schema used by the NekoRobloxInstances CLI (`number`, `bundleIdentifier`, `source`).
public struct InstanceRecord: Codable, Equatable, Sendable {
    public let number: Int
    public let bundleIdentifier: String
    public let source: SourceIdentity

    public init(number: Int, bundleIdentifier: String, source: SourceIdentity) {
        self.number = number
        self.bundleIdentifier = bundleIdentifier
        self.source = source
    }
}

/// Root object of `~/.neko-roblox-instances/state.json`. Kept byte-schema compatible with the CLI.
public struct State: Codable, Equatable, Sendable {
    public var instances: [String: InstanceRecord] = [:]

    public init(instances: [String: InstanceRecord] = [:]) {
        self.instances = instances
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        instances = try container.decodeIfPresent([String: InstanceRecord].self, forKey: .instances) ?? [:]
    }
}

/// UI-only metadata stored separately in `instances-meta.json` so the CLI schema is untouched.
public struct InstanceMetadata: Codable, Equatable, Sendable {
    public var number: Int
    public var name: String
    public var account: String
    public var notes: String
    public var order: Int

    public init(number: Int, name: String, account: String = "", notes: String = "", order: Int? = nil) {
        self.number = number
        self.name = name
        self.account = account
        self.notes = notes
        self.order = order ?? number
    }
}

/// Root object of `~/.neko-roblox-instances/instances-meta.json`.
public struct InstancesMeta: Codable, Equatable, Sendable {
    public var instances: [String: InstanceMetadata] = [:]

    public init(instances: [String: InstanceMetadata] = [:]) {
        self.instances = instances
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        instances = try container.decodeIfPresent([String: InstanceMetadata].self, forKey: .instances) ?? [:]
    }
}

public enum InstanceRunState: String, Sendable, Equatable {
    case ready
    case stale
    case missing
}

/// One row shown in the UI: state + metadata + live disk status.
public struct InstanceRow: Identifiable, Equatable, Sendable {
    public var id: Int { number }
    public let number: Int
    public var name: String
    public var account: String
    public var notes: String
    public var order: Int
    public let bundleIdentifier: String
    public let status: InstanceRunState
    public let appPath: String
    public let recordedSource: SourceIdentity?
    public let isRunning: Bool

    public var isOfficial: Bool { number == 1 }

    public init(
        number: Int,
        name: String,
        account: String,
        notes: String,
        order: Int,
        bundleIdentifier: String,
        status: InstanceRunState,
        appPath: String,
        recordedSource: SourceIdentity?,
        isRunning: Bool = false
    ) {
        self.number = number
        self.name = name
        self.account = account
        self.notes = notes
        self.order = order
        self.bundleIdentifier = bundleIdentifier
        self.status = status
        self.appPath = appPath
        self.recordedSource = recordedSource
        self.isRunning = isRunning
    }
}

/// Snapshot of the installed Roblox app and the generated rows.
public struct AppSnapshot: Equatable, Sendable {
    /// Installed official app path (`/Applications/Roblox.app` by default).
    public let sourcePath: String
    /// App bundle that generated copies are built from: the installed app, or the
    /// verified official download cached under `~/.neko-roblox-instances/source` when it is newer.
    public let effectiveSourcePath: String
    /// Version used for generated copies (newest of installed and downloaded source).
    public let source: SourceIdentity?
    /// Version of the installed official app, if readable.
    public let installedSource: SourceIdentity?
    /// True when generated copies are built from a downloaded official update.
    public let usingCachedSource: Bool
    public let sourceError: String?
    public let instancesDirectory: String
    public let dataDirectory: String
    public let rows: [InstanceRow]

    public init(
        sourcePath: String,
        effectiveSourcePath: String? = nil,
        source: SourceIdentity?,
        installedSource: SourceIdentity? = nil,
        usingCachedSource: Bool = false,
        sourceError: String?,
        instancesDirectory: String,
        dataDirectory: String,
        rows: [InstanceRow]
    ) {
        self.sourcePath = sourcePath
        self.effectiveSourcePath = effectiveSourcePath ?? sourcePath
        self.source = source
        self.installedSource = installedSource
        self.usingCachedSource = usingCachedSource
        self.sourceError = sourceError
        self.instancesDirectory = instancesDirectory
        self.dataDirectory = dataDirectory
        self.rows = rows
    }
}
