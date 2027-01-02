import Foundation

/// Filesystem layout for NekoRobloxInstances by Uppercasehaha.
/// Instance data lives under `~/.neko-roblox-instances`; the UI's Auto-update switch
/// is the only UserDefaults preference. Nothing is stored in iCloud.
public struct Config: Sendable {
    public static let currentDirectoryName = ".neko-roblox-instances"
    public static let keychainFileName = "NekoRobloxInstances.keychain-db"

    public let sourceApp: URL
    public let dataDirectory: URL
    public let keychainURL: URL
    public let updatesKeychainSearchList: Bool

    public static var defaultKeychainURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Keychains/\(keychainFileName)")
    }

    public var instancesDirectory: URL {
        dataDirectory.appendingPathComponent("instances", isDirectory: true)
    }

    public var stateFile: URL {
        dataDirectory.appendingPathComponent("state.json")
    }

    public var metaFile: URL {
        dataDirectory.appendingPathComponent("instances-meta.json")
    }

    /// Directory holding a verified official Roblox download when the installed app
    /// is older than the latest release.
    public var cachedSourceDirectory: URL {
        dataDirectory.appendingPathComponent("source", isDirectory: true)
    }

    public var cachedSourceApp: URL {
        cachedSourceDirectory.appendingPathComponent("Roblox.app", isDirectory: true)
    }

    public static var `default`: Config {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return Config(
            sourceApp: URL(fileURLWithPath: "/Applications/Roblox.app"),
            dataDirectory: home.appendingPathComponent(currentDirectoryName, isDirectory: true)
        )
    }

    public init(
        sourceApp: URL,
        dataDirectory: URL,
        keychainURL: URL? = nil,
        updatesKeychainSearchList: Bool = true
    ) {
        self.sourceApp = sourceApp
        self.dataDirectory = dataDirectory
        self.keychainURL = keychainURL ?? Self.defaultKeychainURL
        self.updatesKeychainSearchList = updatesKeychainSearchList
    }
}
