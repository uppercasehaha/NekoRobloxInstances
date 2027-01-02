import CryptoKit
import Foundation
import NekoRobloxInstancesCore

// Dependency-free self-test runner (works with Command Line Tools only; no XCTest needed).
// Usage: swift run neko-roblox-instances-selftest

var passed = 0
var failed = 0

func expect(_ condition: Bool, _ message: String, line: Int = #line) {
    if condition {
        passed += 1
    } else {
        failed += 1
        print("  ✗ FAIL [line \(line)]: \(message)")
    }
}

func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: Int = #line) {
    expect(actual == expected, "\(message) — expected \(expected), got \(actual)", line: line)
}

func expectThrows(_ label: String, message: String? = nil, line: Int = #line, _ body: () throws -> Void) {
    do {
        try body()
        expect(false, "\(label): expected an error but call succeeded", line: line)
    } catch {
        if let message {
            expectEqual("\(error)", message, label, line: line)
        } else {
            expect(true, label, line: line)
        }
    }
}

func makeTempDirectory(_ label: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("neko-roblox-instances-selftest-\(label)-\(UUID().uuidString)", isDirectory: true)
        .resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func makeTestConfig(sourceApp: URL, dataDirectory: URL) -> Config {
    let keychain = dataDirectory.deletingLastPathComponent()
        .appendingPathComponent("NekoRobloxInstances-test-\(UUID().uuidString).keychain-db")
    return Config(
        sourceApp: sourceApp,
        dataDirectory: dataDirectory,
        keychainURL: keychain,
        updatesKeychainSearchList: false
    )
}

func jsonObject(at url: URL) throws -> [String: Any] {
    let data = try Data(contentsOf: url)
    guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        throw AppError.message("Not a JSON object: \(url.path)")
    }
    return object
}

func makeFakeSource(in root: URL, shortVersion: String = "1.2.3", build: String = "123") throws -> URL {
    let app = root.appendingPathComponent("FakeRoblox.app", isDirectory: true)
    let contents = app.appendingPathComponent("Contents", isDirectory: true)
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    let plist: [String: Any] = [
        "CFBundleIdentifier": "com.roblox.RobloxPlayer",
        "CFBundleShortVersionString": shortVersion,
        "CFBundleVersion": build
    ]
    let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    try data.write(to: contents.appendingPathComponent("Info.plist"))
    return app
}

final class TestLineCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    func append(_ line: String) {
        lock.lock()
        storage.append(line)
        lock.unlock()
    }

    var lines: [String] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

func propertyList(at url: URL) throws -> [String: Any] {
    let data = try Data(contentsOf: url)
    guard let object = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
        throw AppError.message("Not a plist dictionary: \(url.path)")
    }
    return object
}

func cloneVersion(_ app: URL) throws -> String {
    let plist = try propertyList(at: app.appendingPathComponent("Contents/Info.plist"))
    let short = plist["CFBundleShortVersionString"] as? String ?? ""
    let build = plist["CFBundleVersion"] as? String ?? ""
    return SourceIdentity(shortVersion: short, buildVersion: build).display
}

/// Creates a tiny signable app bundle used as a fake Roblox source/clone in tests.
@discardableResult
func writeFakeRobloxApp(
    at app: URL,
    shortVersion: String,
    build: String,
    bundleIdentifier: String = "com.roblox.RobloxPlayer"
) throws -> URL {
    let fm = FileManager.default
    if fm.fileExists(atPath: app.path) {
        try fm.removeItem(at: app)
    }
    let macos = app.appendingPathComponent("Contents/MacOS", isDirectory: true)
    try fm.createDirectory(at: macos, withIntermediateDirectories: true)
    let executable = macos.appendingPathComponent("Fake")
    try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
    let plist: [String: Any] = [
        "CFBundleIdentifier": bundleIdentifier,
        "CFBundleExecutable": "Fake",
        "CFBundlePackageType": "APPL",
        "CFBundleShortVersionString": shortVersion,
        "CFBundleVersion": build
    ]
    let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    try data.write(to: app.appendingPathComponent("Contents/Info.plist"))
    return app
}

// MARK: - 1. CLI state schema compatibility

func testSchema() throws {
    print("• state.json schema compatibility")
    let state = State(instances: [
        "2": InstanceRecord(
            number: 2,
            bundleIdentifier: "com.roblox.RobloxPlayer.instance2",
            source: SourceIdentity(shortVersion: "0.751.0.7511608", buildVersion: "7511608")
        )
    ])

    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let data = try encoder.encode(state)
    let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    expectEqual(Set(root.keys), ["instances"], "top-level keys")
    let instances = root["instances"] as? [String: Any] ?? [:]
    let record = instances["2"] as? [String: Any] ?? [:]
    expectEqual(Set(record.keys), ["bundleIdentifier", "number", "source"], "record keys")
    expectEqual(record["number"] as? Int, 2, "record number")
    expectEqual(record["bundleIdentifier"] as? String, "com.roblox.RobloxPlayer.instance2", "bundle identifier")
    let source = record["source"] as? [String: Any] ?? [:]
    expectEqual(Set(source.keys), ["buildVersion", "shortVersion"], "source keys")
    expectEqual(source["shortVersion"] as? String, "0.751.0.7511608", "shortVersion")
    expectEqual(source["buildVersion"] as? String, "7511608", "buildVersion")
    expectEqual(try JSONDecoder().decode(State.self, from: data), state, "round-trip equality")
    expectEqual(state.instances["2"]?.source.display, "0.751.0.7511608 (7511608)", "source display")
}

// MARK: - 2. Stale / missing status, metadata isolation, clean behaviour

func testStaleMissingMetadataAndClean() throws {
    print("• stale/missing detection, metadata isolation, clean behaviour")
    let root = try makeTempDirectory("stale")
    defer { try? FileManager.default.removeItem(at: root) }

    let source = try makeFakeSource(in: root)
    let dataDir = root.appendingPathComponent("data", isDirectory: true)
    let instancesDir = dataDir.appendingPathComponent("instances", isDirectory: true)
    try FileManager.default.createDirectory(
        at: instancesDir.appendingPathComponent("Roblox-2.app", isDirectory: true),
        withIntermediateDirectories: true
    )
    try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)

    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

    // Instance 2 exists but was built from an older Roblox version; instance 3 is recorded but missing.
    let oldState = State(instances: [
        "2": InstanceRecord(
            number: 2,
            bundleIdentifier: "com.roblox.RobloxPlayer.instance2",
            source: SourceIdentity(shortVersion: "0.9.0", buildVersion: "90")
        ),
        "3": InstanceRecord(
            number: 3,
            bundleIdentifier: "com.roblox.RobloxPlayer.instance3",
            source: SourceIdentity(shortVersion: "1.2.3", buildVersion: "123")
        )
    ])
    try encoder.encode(oldState).write(to: dataDir.appendingPathComponent("state.json"))

    let meta = InstancesMeta(instances: [
        "2": InstanceMetadata(number: 2, name: "Alt", account: "alt@example.com", notes: "second", order: 5),
        "3": InstanceMetadata(number: 3, name: "Third", account: "", notes: "", order: 3)
    ])
    try encoder.encode(meta).write(to: dataDir.appendingPathComponent("instances-meta.json"))

    let config = makeTestConfig(sourceApp: source, dataDirectory: dataDir)
    let service = try NekoRobloxService(config: config)

    let snapshot = try service.refresh()
    expectEqual(snapshot.source?.display, "1.2.3 (123)", "source version")
    expectEqual(snapshot.rows.map(\.number), [1, 3, 2], "rows sorted by display order then number")

    let row1 = snapshot.rows.first { $0.number == 1 }
    let row2 = snapshot.rows.first { $0.number == 2 }
    let row3 = snapshot.rows.first { $0.number == 3 }
    expectEqual(row1?.status, .ready, "instance 1 ready")
    expectEqual(row1?.name, "Roblox", "instance 1 default name")
    expectEqual(row1?.bundleIdentifier, "com.roblox.RobloxPlayer", "instance 1 bundle ID")
    expectEqual(row2?.status, .stale, "instance 2 stale")
    expectEqual(row2?.name, "Alt", "instance 2 metadata name")
    expectEqual(row2?.account, "alt@example.com", "instance 2 account label")
    expectEqual(row2?.bundleIdentifier, "com.roblox.RobloxPlayer.instance2", "instance 2 bundle ID")
    expectEqual(row3?.status, .missing, "instance 3 missing")
    expectEqual(row3?.name, "Third", "instance 3 metadata name")

    let statusText = try service.statusText()
    expect(statusText.contains("Instance 2: stale  com.roblox.RobloxPlayer.instance2"), "CLI status reports stale")
    expect(statusText.contains("Instance 3: missing  com.roblox.RobloxPlayer.instance3"), "CLI status reports missing")
    expect(!statusText.contains("Instance 1:"), "CLI status omits official instance")

    // Clean without resetting metadata keeps names/labels.
    try service.clean(resetMetadata: false)
    expect(!FileManager.default.fileExists(atPath: instancesDir.path), "instances directory removed")
    let stateAfterClean = try jsonObject(at: config.stateFile)
    let stateInstances = stateAfterClean["instances"] as? [String: Any] ?? [:]
    expect(stateInstances.isEmpty, "state.json instances cleared")
    expectEqual(Set(stateAfterClean.keys), ["instances"], "state.json still only has instances key")

    let afterClean = service.snapshot()
    expectEqual(afterClean.rows.map(\.number), [1, 3, 2], "metadata rows kept after clean")
    expectEqual(afterClean.rows.first { $0.number == 2 }?.name, "Alt", "name kept after clean")
    expectEqual(afterClean.rows.first { $0.number == 3 }?.status, .missing, "generated rows missing after clean")

    // Clean with resetMetadata removes generated rows but keeps official row 1.
    try service.clean(resetMetadata: true)
    let afterReset = service.snapshot()
    expectEqual(afterReset.rows.map(\.number), [1], "only official row after metadata reset")
    expectEqual(afterReset.rows.first?.name, "Roblox", "official row default name after reset")
    let metaAfterReset = try jsonObject(at: config.metaFile)
    let metaInstances = metaAfterReset["instances"] as? [String: Any] ?? [:]
    expectEqual(Set(metaInstances.keys), ["1"], "instances-meta.json reset to instance 1")
}

// MARK: - 3. Add / update metadata / ordering / validation

func testAddUpdateAndOrdering() throws {
    print("• add/update metadata, ordering, validation, persistence")
    let root = try makeTempDirectory("meta")
    defer { try? FileManager.default.removeItem(at: root) }

    let source = try makeFakeSource(in: root)
    let dataDir = root.appendingPathComponent("data", isDirectory: true)
    let service = try NekoRobloxService(config: makeTestConfig(sourceApp: source, dataDirectory: dataDir))

    let added = try service.addInstance(name: "  Alt Account  ", account: " alt@example.com ", notes: " note ", order: nil)
    expectEqual(added.number, 2, "next instance number")
    expectEqual(added.name, "Alt Account", "name trimmed")
    expectEqual(added.account, "alt@example.com", "account trimmed")
    expectEqual(added.notes, "note", "notes trimmed")
    expectEqual(added.order, 2, "default order")

    expectThrows("empty name rejected", message: "Name is required.") {
        _ = try service.addInstance(name: "   ", account: "", notes: "", order: nil)
    }

    try service.updateMetadata(number: 1, name: "Main Roblox", account: "main@example.com", notes: "official", order: 9)
    try service.updateMetadata(number: 2, name: "Alt Account", account: "alt@example.com", notes: "updated", order: 1)

    // A fresh service reads everything back from disk.
    let reloaded = try NekoRobloxService(config: makeTestConfig(sourceApp: source, dataDirectory: dataDir))
    let rows = try reloaded.refresh().rows
    expectEqual(rows.map(\.number), [2, 1], "rows sorted by display order")
    expectEqual(rows.first?.name, "Alt Account", "persisted name")
    expectEqual(rows.first?.notes, "updated", "persisted notes")
    expectEqual(rows.last?.name, "Main Roblox", "persisted official name")
    expectEqual(rows.last?.order, 9, "persisted order")

    // Metadata stays isolated from the CLI state schema.
    let stateRoot = try jsonObject(at: reloaded.config.stateFile)
    expectEqual(Set(stateRoot.keys), ["instances"], "state.json keys")
    expect((stateRoot["instances"] as? [String: Any])?.isEmpty == true, "state.json has no UI fields")
    let metaRoot = try jsonObject(at: reloaded.config.metaFile)
    let metaInstances = metaRoot["instances"] as? [String: Any] ?? [:]
    let meta2 = metaInstances["2"] as? [String: Any] ?? [:]
    expectEqual(Set(meta2.keys), ["account", "name", "notes", "number", "order"], "metadata keys")
    expectEqual(meta2["name"] as? String, "Alt Account", "metadata name on disk")
    expectEqual(meta2["order"] as? Int, 1, "metadata order on disk")

    expectThrows("update rejects empty name", message: "Name is required.") {
        try reloaded.updateMetadata(number: 2, name: "", account: "", notes: "", order: 1)
    }
    expectThrows(
        "instance 1 cannot be deleted",
        message: "Instance 1 is the official Roblox installation and cannot be deleted."
    ) {
        _ = try reloaded.deleteInstance(number: 1)
    }
    expectThrows("unknown instance delete rejected") {
        _ = try reloaded.deleteInstance(number: 99)
    }

    // Drag reorder: move row 1 onto row 2, then a new row appends after the reordered list.
    try reloaded.moveInstance(draggedNumber: 1, to: 2)
    let reordered = try reloaded.refresh().rows
    expectEqual(reordered.map(\.number), [1, 2], "drag move reorders rows")
    expectEqual(reordered.map(\.order), [1, 2], "drag move assigns sequential orders")

    let appended = try reloaded.addInstance(name: "Newest", account: "", notes: "")
    expectEqual(appended.number, 3, "added instance number after reorder")
    expectEqual(appended.order, 3, "new row appends after reordered rows")

    try reloaded.moveInstance(draggedNumber: 3, to: 1)
    let movedAgain = try reloaded.refresh().rows
    expectEqual(movedAgain.map(\.number), [3, 1, 2], "second drag move inserts at target row")
    expectEqual(movedAgain.map(\.order), [1, 2, 3], "orders stay sequential after drag move")
    expectEqual(
        movedAgain.first { $0.number == 2 }?.bundleIdentifier,
        "com.roblox.RobloxPlayer.instance2",
        "reorder keeps bundle identifiers"
    )
    let stateAfterReorder = try jsonObject(at: reloaded.config.stateFile)
    expectEqual(Set(stateAfterReorder.keys), ["instances"], "state.json schema unchanged by reorder")
    expectThrows("drag move rejects unknown instance", message: "Instance 99 does not exist.") {
        try reloaded.moveInstance(draggedNumber: 99, to: 1)
    }
    expectEqual(
        Config.default.dataDirectory.lastPathComponent,
        ".neko-roblox-instances",
        "default data directory uses the NekoRobloxInstances name"
    )
}

// MARK: - 4. Real Roblox flow (temp data dir; original Roblox untouched)

func testRealRobloxFlow() throws {
    print("• real Roblox setup/rebuild/prepareAll/delete/clean (temp data dir)")
    let realRoblox = URL(fileURLWithPath: "/Applications/Roblox.app")
    guard FileManager.default.fileExists(atPath: realRoblox.path) else {
        print("  ⚠︎ SKIPPED: /Applications/Roblox.app is not installed")
        return
    }

    let root = try makeTempDirectory("real")
    defer { try? FileManager.default.removeItem(at: root) }
    let dataDir = root.appendingPathComponent("data", isDirectory: true)
    let config = makeTestConfig(sourceApp: realRoblox, dataDirectory: dataDir)
    let service = try NekoRobloxService(config: config)

    expectThrows("setup(1) rejected", message: "Instance count must be at least 2.") {
        try service.setup(count: 1)
    }
    expectThrows("rebuild(1) rejected", message: "Only generated instances (2+) can be rebuilt.") {
        try service.rebuild(number: 1)
    }
    expectThrows("launch(0) rejected", message: "Instance number must be 1 or greater.") {
        try service.launch(number: 0)
    }
    expect(!FileManager.default.fileExists(atPath: config.instancesDirectory.path), "failed validation left disk untouched")

    try service.setup(count: 2)
    let target = config.instancesDirectory.appendingPathComponent("Roblox-2.app")
    expect(FileManager.default.fileExists(atPath: target.path), "instance 2 bundle created")

    let plistData = try Data(contentsOf: target.appendingPathComponent("Contents/Info.plist"))
    let plist = try PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any] ?? [:]
    expectEqual(plist["CFBundleIdentifier"] as? String, "com.roblox.RobloxPlayer.instance2", "bundle ID patched")
    expectEqual(plist["CFBundleShortVersionString"] as? String, service.snapshot().source?.shortVersion, "source version preserved")

    let signature = try Shell.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", target.path])
    expect(signature.isEmpty, "ad-hoc signature verifies")

    let stateRoot = try jsonObject(at: config.stateFile)
    expectEqual(Set(stateRoot.keys), ["instances"], "state.json schema keys")
    let stateInstances = stateRoot["instances"] as? [String: Any] ?? [:]
    expectEqual(Set(stateInstances.keys), ["2"], "state records instance 2")
    let record2 = stateInstances["2"] as? [String: Any] ?? [:]
    expectEqual(Set(record2.keys), ["bundleIdentifier", "number", "source"], "state record keys")

    var snapshot = service.snapshot()
    expectEqual(snapshot.rows.map(\.number), [1, 2], "snapshot rows")
    expectEqual(snapshot.rows.map(\.status), [.ready, .ready], "rows ready")
    expectEqual(snapshot.rows.last?.bundleIdentifier, "com.roblox.RobloxPlayer.instance2", "row bundle ID")

    try service.rebuild(number: 2)
    snapshot = service.snapshot()
    expectEqual(snapshot.rows.first { $0.number == 2 }?.status, .ready, "rebuilt instance ready")
    expectNoThrow("rebuilt signature verifies") {
        _ = try Shell.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", target.path])
    }

    let added = try service.addInstance(name: "Third", account: "third", notes: "", order: 3)
    expectEqual(added.number, 3, "added instance 3 metadata")
    expectEqual(service.snapshot().rows.first { $0.number == 3 }?.status, .missing, "added row starts missing")

    try service.prepareAll()
    snapshot = service.snapshot()
    expectEqual(snapshot.rows.map(\.number), [1, 2, 3], "prepareAll creates configured rows")
    expectEqual(snapshot.rows.map(\.status), [.ready, .ready, .ready], "all rows ready after prepareAll")
    expect(FileManager.default.fileExists(atPath: config.instancesDirectory.appendingPathComponent("Roblox-3.app").path), "instance 3 bundle created")

    try service.deleteInstance(number: 3)
    snapshot = service.snapshot()
    expectEqual(snapshot.rows.map(\.number), [1, 2], "delete removes row 3")
    expect(!FileManager.default.fileExists(atPath: config.instancesDirectory.appendingPathComponent("Roblox-3.app").path), "delete removes bundle 3")
    let stateAfterDelete = try jsonObject(at: config.stateFile)["instances"] as? [String: Any] ?? [:]
    expectEqual(Set(stateAfterDelete.keys), ["2"], "delete updates state.json")

    try service.clean(resetMetadata: false)
    expect(!FileManager.default.fileExists(atPath: config.instancesDirectory.path), "clean removes instances directory")
    let stateAfterClean = try jsonObject(at: config.stateFile)["instances"] as? [String: Any] ?? [:]
    expect(stateAfterClean.isEmpty, "clean clears state.json")
    let metaAfterClean = try jsonObject(at: config.metaFile)["instances"] as? [String: Any] ?? [:]
    expectEqual(Set(metaAfterClean.keys), ["1", "2"], "clean keeps instances-meta.json")
}

func expectNoThrow(_ label: String, _ body: () throws -> Void) {
    do {
        try body()
        expect(true, label)
    } catch {
        expect(false, "\(label): unexpected error \(error)")
    }
}

// MARK: - 5. Version comparison, release parsing, endpoints

func testVersionComparisonAndReleaseParsing() throws {
    print("• version comparison, official release parsing, endpoints")
    let old = SourceIdentity(shortVersion: "0.751.0.7511608", buildVersion: "7511608")
    let new = SourceIdentity(shortVersion: "0.752.0.7520123", buildVersion: "7520123")
    let newerBuild = SourceIdentity(shortVersion: "0.751.0.7511609", buildVersion: "7511609")

    expect(new.isNewer(than: old), "newer short version detected")
    expect(!old.isNewer(than: new), "older short version is not newer")
    expect(newerBuild.isNewer(than: old), "newer build number detected")
    expect(!old.isNewer(than: newerBuild), "older build number is not newer")
    expect(!old.isNewer(than: old), "same version is not newer")
    expect(
        SourceIdentity(shortVersion: "0.752", buildVersion: "").isNewer(than: SourceIdentity(shortVersion: "0.751.9", buildVersion: "")),
        "missing version components compare as zero"
    )

    let json = Data(#"{"version":"0.752.0.7520123","clientVersionUpload":"version-abc123","bootstrapperVersion":"","forceInstall":false}"#.utf8)
    let release = try NekoRobloxService.parseRelease(data: json)
    expectEqual(release.version, "0.752.0.7520123", "parsed release version")
    expectEqual(release.clientVersionUpload, "version-abc123", "parsed upload guid")
    expectEqual(
        release.downloadURL?.absoluteString,
        "https://setup.rbxcdn.com/mac/version-abc123-RobloxPlayer.zip",
        "official download URL"
    )
    expectThrows("bad release json rejected") {
        _ = try NekoRobloxService.parseRelease(data: Data("not json".utf8))
    }
    expectThrows("unsafe upload guid rejected") {
        _ = try NekoRobloxService.parseRelease(
            data: Data(#"{"version":"1.0","clientVersionUpload":"version-../evil"}"#.utf8)
        )
    }
    expectThrows("non-version upload rejected") {
        _ = try NekoRobloxService.parseRelease(
            data: Data(#"{"version":"1.0","clientVersionUpload":"other"}"#.utf8)
        )
    }
    expectEqual(
        NekoRobloxService.versionEndpoint(channel: nil).absoluteString,
        "https://clientsettingscdn.roblox.com/v2/client-version/MacPlayer",
        "production endpoint"
    )
    expectEqual(
        NekoRobloxService.versionEndpoint(channel: "production").absoluteString,
        "https://clientsettingscdn.roblox.com/v2/client-version/MacPlayer",
        "explicit production endpoint"
    )
    expectEqual(
        NekoRobloxService.versionEndpoint(channel: "zmems-test").absoluteString,
        "https://clientsettingscdn.roblox.com/v2/client-version/MacPlayer/channel/zmems-test",
        "channel endpoint"
    )
}

// MARK: - 6. App self-update: GitHub release parsing, version compare, install

func testAppUpdateParsingAndInstall() throws {
    print("• app update: GitHub release parsing, version comparison, self-install")
    expectEqual(AppUpdateChecker.normalizedVersion("v1.1.0"), "1.1.0", "leading v stripped")
    expectEqual(AppUpdateChecker.normalizedVersion(" v1.2.0-beta+build "), "1.2.0", "suffix and whitespace stripped")
    expect(AppUpdateChecker.isNewer("1.1.0", than: "1.0.0"), "newer minor version detected")
    expect(AppUpdateChecker.isNewer("1.10.0", than: "1.9.9"), "numeric components compared")
    expect(AppUpdateChecker.isNewer("v2.0", than: "1.9.9"), "shorter candidate version compares as zero-padded")
    expect(!AppUpdateChecker.isNewer("1.0.1", than: "1.0.1"), "same version is not newer")
    expect(!AppUpdateChecker.isNewer("1.0.0", than: "1.1.0"), "older version is not newer")
    expect(!AppUpdateChecker.isNewer("1.1.0", than: "dev"), "unbundled dev version never reports an update")
    expectEqual(AppUpdateChecker.bundleIdentifier, "com.uppercasehaha.NekoRobloxInstances", "app bundle identifier")
    expectEqual(AppUpdateChecker.assetName, "NekoRobloxInstances-macos-arm64.zip", "release asset name")
    expectEqual(
        AppLinks.github.absoluteString,
        "https://github.com/uppercasehaha/NekoRobloxInstances",
        "footer GitHub link"
    )
    expectEqual(
        AppUpdateChecker.latestReleaseEndpoint.absoluteString,
        "https://api.github.com/repos/uppercasehaha/NekoRobloxInstances/releases/latest",
        "GitHub latest release endpoint"
    )

    let json = Data(#"""
    {
      "tag_name": "v1.2.0",
      "name": "NekoRobloxInstances v1.2.0",
      "html_url": "https://github.com/uppercasehaha/NekoRobloxInstances/releases/tag/v1.2.0",
      "body": "Release notes",
      "draft": false,
      "prerelease": false,
      "assets": [
        {"name": "Other.zip", "browser_download_url": "https://github.com/uppercasehaha/NekoRobloxInstances/releases/download/v1.2.0/Other.zip"},
        {"name": "NekoRobloxInstances-macos-arm64.zip", "browser_download_url": "https://github.com/uppercasehaha/NekoRobloxInstances/releases/download/v1.2.0/NekoRobloxInstances-macos-arm64.zip"},
        {"name": "NekoRobloxInstances-macos-arm64.zip.sig", "browser_download_url": "https://github.com/uppercasehaha/NekoRobloxInstances/releases/download/v1.2.0/NekoRobloxInstances-macos-arm64.zip.sig"}
      ]
    }
    """#.utf8)
    let release = try AppUpdateChecker.parseRelease(data: json)
    expectEqual(release.version, "1.2.0", "parsed release version")
    expectEqual(release.tagName, "v1.2.0", "parsed release tag")
    expectEqual(release.title, "NekoRobloxInstances v1.2.0", "parsed release title")
    expectEqual(release.notes, "Release notes", "parsed release notes")
    expectEqual(
        release.releaseURL?.absoluteString,
        "https://github.com/uppercasehaha/NekoRobloxInstances/releases/tag/v1.2.0",
        "parsed release page URL"
    )
    expectEqual(
        release.downloadURL?.absoluteString,
        "https://github.com/uppercasehaha/NekoRobloxInstances/releases/download/v1.2.0/NekoRobloxInstances-macos-arm64.zip",
        "parsed release asset URL"
    )
    expectEqual(
        release.signatureURL?.absoluteString,
        "https://github.com/uppercasehaha/NekoRobloxInstances/releases/download/v1.2.0/NekoRobloxInstances-macos-arm64.zip.sig",
        "parsed release signature asset URL"
    )

    expectThrows("bad GitHub release json rejected") {
        _ = try AppUpdateChecker.parseRelease(data: Data("not json".utf8))
    }
    expectThrows(
        "invalid GitHub release tag rejected",
        message: "GitHub release has an invalid version tag."
    ) {
        _ = try AppUpdateChecker.parseRelease(data: Data(#"{"tag_name":"latest"}"#.utf8))
    }
    expectThrows(
        "prerelease response rejected",
        message: "GitHub returned a draft or pre-release instead of the latest stable release."
    ) {
        _ = try AppUpdateChecker.parseRelease(data: Data(#"{"tag_name":"v1.2.0","prerelease":true}"#.utf8))
    }

    let untrusted = try AppUpdateChecker.parseRelease(data: Data(#"""
    {
      "tag_name": "v1.2.0",
      "html_url": "https://evil.example/uppercasehaha/NekoRobloxInstances/releases/tag/v1.2.0",
      "assets": [
        {"name": "NekoRobloxInstances-macos-arm64.zip", "browser_download_url": "https://evil.example/NekoRobloxInstances-macos-arm64.zip"}
      ]
    }
    """#.utf8))
    expectEqual(
        untrusted.releaseURL?.absoluteString,
        "https://github.com/uppercasehaha/NekoRobloxInstances/releases/tag/v1.2.0",
        "untrusted release URL falls back to the GitHub tag page"
    )
    expect(untrusted.downloadURL == nil, "untrusted download URL rejected")
    expect(untrusted.signatureURL == nil, "untrusted signature URL rejected")
    let noAsset = try AppUpdateChecker.parseRelease(data: Data(#"{"tag_name":"v1.2.0","assets":[]}"#.utf8))
    expect(noAsset.downloadURL == nil, "missing release asset rejected")
    let noSignature = try AppUpdateChecker.parseRelease(data: Data(#"""
    {
      "tag_name": "v1.2.0",
      "assets": [
        {"name": "NekoRobloxInstances-macos-arm64.zip", "browser_download_url": "https://github.com/uppercasehaha/NekoRobloxInstances/releases/download/v1.2.0/NekoRobloxInstances-macos-arm64.zip"}
      ]
    }
    """#.utf8))
    expect(noSignature.downloadURL != nil, "download URL parsed without signature")
    expect(noSignature.signatureURL == nil, "release without signature asset has no signature URL")

    // Signed update archive: Ed25519 verification gates extraction/installation.
    let signingKey = Curve25519.Signing.PrivateKey()
    let publicKeyBase64 = signingKey.publicKey.rawRepresentation.base64EncodedString()
    let sample = Data("signed update archive bytes".utf8)
    let sampleSig = try signingKey.signature(for: sample).base64EncodedString()
    expect(
        AppUpdateChecker.verifyDetachedSignature(
            message: sample,
            signatureBase64: sampleSig,
            publicKeyBase64: publicKeyBase64
        ),
        "valid Ed25519 archive signature verifies"
    )
    expect(
        !AppUpdateChecker.verifyDetachedSignature(
            message: Data("tampered".utf8),
            signatureBase64: sampleSig,
            publicKeyBase64: publicKeyBase64
        ),
        "tampered archive fails Ed25519 verification"
    )
    expect(
        !AppUpdateChecker.verifyDetachedSignature(
            message: sample,
            signatureBase64: sampleSig,
            publicKeyBase64: Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        ),
        "signature from another key is rejected"
    )
    expect(
        !AppUpdateChecker.verifyDetachedSignature(
            message: sample,
            signatureBase64: "not-base64",
            publicKeyBase64: publicKeyBase64
        ),
        "malformed signature is rejected"
    )
    expect(
        AppUpdateChecker.releaseSigningPublicKeyBase64 == "kAgrLfzKyOPKi94XBd1AEjvo/0B1hk/BwltuvZvB22U=",
        "pinned release signing public key is stable"
    )

    func makeSignedRelease(
        app: URL,
        named name: String,
        in root: URL
    ) throws -> (zip: URL, signature: URL, release: AppRelease) {
        let zip = root.appendingPathComponent("\(name).zip")
        try Shell.run(
            "/usr/bin/ditto",
            ["-c", "-k", "--norsrc", "--keepParent", app.path, zip.path],
            quiet: true
        )
        let archive = try Data(contentsOf: zip)
        let signature = try signingKey.signature(for: archive)
        let signatureURL = root.appendingPathComponent("\(name).zip.sig")
        try Data((signature.base64EncodedString() + "\n").utf8).write(to: signatureURL)
        let release = AppRelease(
            version: name,
            tagName: "v\(name)",
            downloadURL: zip,
            signatureURL: signatureURL
        )
        return (zip, signatureURL, release)
    }

    let root = try makeTempDirectory("app-update")
    defer { try? FileManager.default.removeItem(at: root) }
    let target = root.appendingPathComponent("Installed/NekoRobloxInstances.app", isDirectory: true)
    let staged = root.appendingPathComponent("Staged/NekoRobloxInstances.app", isDirectory: true)
    try writeFakeRobloxApp(
        at: target,
        shortVersion: "1.0.0",
        build: "1",
        bundleIdentifier: AppUpdateChecker.bundleIdentifier
    )
    try writeFakeRobloxApp(
        at: staged,
        shortVersion: "1.1.0",
        build: "2",
        bundleIdentifier: AppUpdateChecker.bundleIdentifier
    )
    try Shell.run("/usr/bin/codesign", ["--force", "--sign", "-", target.path], quiet: true)
    try Shell.run("/usr/bin/codesign", ["--force", "--sign", "-", staged.path], quiet: true)

    let signed = try makeSignedRelease(app: staged, named: "1.1.0", in: root)
    let installLines = TestLineCollector()
    try AppUpdateChecker.downloadAndInstallUpdate(
        release: signed.release,
        targetApp: target,
        progress: { installLines.append($0) },
        verificationPublicKeyBase64: publicKeyBase64
    )
    expect(
        installLines.lines.contains { $0.hasPrefix("Installing v1.1.0") },
        "install progress reports new version"
    )
    let installedPlist = try propertyList(at: target.appendingPathComponent("Contents/Info.plist"))
    expectEqual(installedPlist["CFBundleShortVersionString"] as? String, "1.1.0", "target version replaced")
    expectEqual(installedPlist["CFBundleVersion"] as? String, "2", "target build replaced")
    expectEqual(
        installedPlist["CFBundleIdentifier"] as? String,
        AppUpdateChecker.bundleIdentifier,
        "target bundle identifier preserved"
    )
    expectNoThrow("replaced app signature verifies") {
        _ = try Shell.run("/usr/bin/codesign", ["--verify", "--strict", target.path])
    }
    let leftovers = try FileManager.default
        .contentsOfDirectory(atPath: target.deletingLastPathComponent().path)
        .filter { $0.contains(".backup-") }
    expect(leftovers.isEmpty, "temporary backup removed after install")

    // Unsigned, tampered, wrong-target and wrong-bundle updates must fail closed.
    let unsignedRelease = AppRelease(
        version: "1.2.0",
        tagName: "v1.2.0",
        downloadURL: signed.zip,
        signatureURL: nil
    )
    expectThrows(
        "release without signature is rejected",
        message: "Release 1.2.0 has no update signature. Open the GitHub release page instead."
    ) {
        try AppUpdateChecker.downloadAndInstallUpdate(
            release: unsignedRelease,
            targetApp: target,
            verificationPublicKeyBase64: publicKeyBase64
        )
    }

    let tamperedZip = root.appendingPathComponent("tampered.zip")
    var tamperedData = try Data(contentsOf: signed.zip)
    tamperedData.append(0x00)
    try tamperedData.write(to: tamperedZip)
    let tamperedRelease = AppRelease(
        version: "1.1.0",
        tagName: "v1.1.0",
        downloadURL: tamperedZip,
        signatureURL: signed.signature
    )
    expectThrows(
        "tampered archive is rejected before extraction",
        message: "Update signature verification failed. The download was not installed."
    ) {
        try AppUpdateChecker.downloadAndInstallUpdate(
            release: tamperedRelease,
            targetApp: target,
            verificationPublicKeyBase64: publicKeyBase64
        )
    }
    expectEqual(
        try propertyList(at: target.appendingPathComponent("Contents/Info.plist"))["CFBundleShortVersionString"] as? String,
        "1.1.0",
        "rejected tampered update leaves target untouched"
    )

    let wrongTarget = root.appendingPathComponent("Other/NekoRobloxInstances.app", isDirectory: true)
    try writeFakeRobloxApp(
        at: wrongTarget,
        shortVersion: "1.0.0",
        build: "1",
        bundleIdentifier: "com.example.other"
    )
    try Shell.run("/usr/bin/codesign", ["--force", "--sign", "-", wrongTarget.path], quiet: true)
    expectThrows(
        "refuses to replace a different app",
        message: "Refusing to replace an app that is not NekoRobloxInstances."
    ) {
        try AppUpdateChecker.downloadAndInstallUpdate(
            release: signed.release,
            targetApp: wrongTarget,
            verificationPublicKeyBase64: publicKeyBase64
        )
    }

    let wrongStaged = root.appendingPathComponent("Wrong/NekoRobloxInstances.app", isDirectory: true)
    try writeFakeRobloxApp(
        at: wrongStaged,
        shortVersion: "1.2.0",
        build: "3",
        bundleIdentifier: "com.example.other"
    )
    try Shell.run("/usr/bin/codesign", ["--force", "--sign", "-", wrongStaged.path], quiet: true)
    let wrongStagedSigned = try makeSignedRelease(app: wrongStaged, named: "1.2.0", in: root)
    expectThrows(
        "rejects staged app with unexpected bundle identifier",
        message: "Downloaded update has an unexpected bundle identifier."
    ) {
        try AppUpdateChecker.downloadAndInstallUpdate(
            release: wrongStagedSigned.release,
            targetApp: target,
            verificationPublicKeyBase64: publicKeyBase64
        )
    }
    expectEqual(
        try propertyList(at: target.appendingPathComponent("Contents/Info.plist"))["CFBundleShortVersionString"] as? String,
        "1.1.0",
        "failed replacement leaves target untouched"
    )

    let noDownload = AppRelease(version: "9.9.9", tagName: "v9.9.9")
    expectThrows(
        "release without asset requires opening GitHub",
        message: "Release 9.9.9 has no macOS app download. Open the GitHub release page instead."
    ) {
        try AppUpdateChecker.downloadAndInstallUpdate(release: noDownload, targetApp: target)
    }
}

// MARK: - 7. Downloaded source cache, stale auto-sync, running skip

func testCachedSourceAndAutoSync() throws {
    print("• downloaded-source cache selection, stale auto-sync, running skip")
    let root = try makeTempDirectory("cache")
    defer { try? FileManager.default.removeItem(at: root) }

    let source = root.appendingPathComponent("Installed.app", isDirectory: true)
    try writeFakeRobloxApp(at: source, shortVersion: "1.2.3", build: "123")
    let dataDir = root.appendingPathComponent("data", isDirectory: true)
    let config = makeTestConfig(sourceApp: source, dataDirectory: dataDir)
    let service = try NekoRobloxService(config: config)

    try service.setup(count: 2)
    let clone = config.instancesDirectory.appendingPathComponent("Roblox-2.app", isDirectory: true)
    var snapshot = service.snapshot()
    expectEqual(snapshot.source?.display, "1.2.3 (123)", "installed source used initially")
    expectEqual(snapshot.effectiveSourcePath, source.path, "effective source is installed app initially")
    expectEqual(snapshot.installedSource?.shortVersion, "1.2.3", "installed source exposed")
    expect(!snapshot.usingCachedSource, "not using downloaded source initially")
    expectEqual(snapshot.rows.first { $0.number == 2 }?.status, .ready, "clone ready initially")
    expectEqual(snapshot.rows.first { $0.number == 2 }?.isRunning, false, "idle clone not running")
    expectEqual(try cloneVersion(clone), "1.2.3 (123)", "clone version initially")

    // A newer official download appears in the cache; the installed app is untouched.
    let cached = config.cachedSourceApp
    try writeFakeRobloxApp(at: cached, shortVersion: "2.0.0", build: "200")
    snapshot = try service.refresh()
    expect(snapshot.usingCachedSource, "newer downloaded source selected")
    expectEqual(snapshot.source?.display, "2.0.0 (200)", "effective source is downloaded release")
    expectEqual(snapshot.installedSource?.display, "1.2.3 (123)", "installed source still 1.2.3")
    expectEqual(snapshot.effectiveSourcePath, cached.path, "effective source path is cache")
    expectEqual(snapshot.rows.first { $0.number == 2 }?.status, .stale, "clone stale against newer downloaded source")
    expect(try service.statusText().contains("Version: 2.0.0 (200)"), "CLI status reports effective version")

    // Metadata-only rows stay missing during auto-sync; stale existing copies are rebuilt.
    _ = try service.addInstance(name: "Third", account: "", notes: "", order: 3)
    let syncLines = try service.syncStaleInstances()
    expect(syncLines.contains { $0.hasPrefix("Updating instance 2") }, "auto-sync rebuilds stale existing clone")
    expect(
        !FileManager.default.fileExists(atPath: config.instancesDirectory.appendingPathComponent("Roblox-3.app").path),
        "auto-sync does not create missing copies"
    )
    snapshot = service.snapshot()
    expectEqual(snapshot.rows.first { $0.number == 2 }?.status, .ready, "clone ready after auto-sync")
    expectEqual(snapshot.rows.first { $0.number == 3 }?.status, .missing, "missing row stays missing")
    expectEqual(try cloneVersion(clone), "2.0.0 (200)", "clone rebuilt from downloaded 2.0.0")
    let clonePlist = try propertyList(at: clone.appendingPathComponent("Contents/Info.plist"))
    expectEqual(clonePlist["CFBundleIdentifier"] as? String, "com.roblox.RobloxPlayer.instance2", "clone bundle ID preserved")
    let stateAfterSync = try jsonObject(at: config.stateFile)["instances"] as? [String: Any] ?? [:]
    let record2 = stateAfterSync["2"] as? [String: Any] ?? [:]
    let recordSource = record2["source"] as? [String: Any] ?? [:]
    expectEqual(recordSource["shortVersion"] as? String, "2.0.0", "state records downloaded source version")
    expectEqual(Set(stateAfterSync.keys), ["2"], "state schema stays CLI-compatible")
    expectEqual(try service.statusText().contains("Installed app: 1.2.3 (123)"), true, "CLI status notes older installed app")

    // Running stale copy: detected, skipped by auto-sync, updated after it exits.
    try writeFakeRobloxApp(at: cached, shortVersion: "2.1.0", build: "210")
    snapshot = try service.refresh()
    expectEqual(snapshot.rows.first { $0.number == 2 }?.status, .stale, "clone stale against 2.1.0")
    // Replace the clone's executable with a long-running script that mimics a running game.
    let sleepExecutable = clone.appendingPathComponent("Contents/MacOS/Fake")
    let script = """
    #!/bin/sh
    trap 'kill "$child" 2>/dev/null' TERM INT EXIT
    /bin/sleep 30 &
    child=$!
    wait "$child"
    """
    try Data(script.utf8).write(to: sleepExecutable)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sleepExecutable.path)
    let process = Process()
    process.executableURL = sleepExecutable
    try process.run()
    defer { if process.isRunning { process.terminate() } }
    Thread.sleep(forTimeInterval: 0.3)
    snapshot = try service.refresh()
    expectEqual(snapshot.rows.first { $0.number == 2 }?.isRunning, true, "running clone detected")
    let skippedLines = try service.syncStaleInstances()
    expect(skippedLines.isEmpty, "auto-sync skips running stale clone")
    expectEqual(service.snapshot().rows.first { $0.number == 2 }?.status, .stale, "running clone stays stale until exit")
    process.terminate()
    process.waitUntilExit()
    let afterExitLines = try service.syncStaleInstances()
    expect(afterExitLines.contains { $0.hasPrefix("Updating instance 2") }, "auto-sync updates clone after exit")
    snapshot = service.snapshot()
    expectEqual(snapshot.rows.first { $0.number == 2 }?.status, .ready, "clone ready after exit sync")
    expectEqual(snapshot.rows.first { $0.number == 2 }?.isRunning, false, "clone no longer running")
    expectEqual(try cloneVersion(clone), "2.1.0 (210)", "clone rebuilt to 2.1.0")

    // Once the installed app catches up, the downloaded cache is pruned.
    try writeFakeRobloxApp(at: source, shortVersion: "3.0.0", build: "300")
    snapshot = try service.refresh()
    expect(!snapshot.usingCachedSource, "installed app newer than cache")
    expectEqual(snapshot.source?.display, "3.0.0 (300)", "installed source selected again")
    expect(!FileManager.default.fileExists(atPath: config.cachedSourceDirectory.path), "stale downloaded cache removed")
    expectEqual(snapshot.rows.first { $0.number == 2 }?.status, .stale, "clone stale against installed 3.0.0")
    let finalLines = try service.syncStaleInstances()
    expect(finalLines.contains { $0.hasPrefix("Updating instance 2") }, "sync rebuilds from installed app")
    expectEqual(try cloneVersion(clone), "3.0.0 (300)", "clone rebuilt to installed 3.0.0")
    expectEqual(service.snapshot().rows.first { $0.number == 2 }?.status, .ready, "clone ready at 3.0.0")
}

// MARK: - 8. Optional live download of Roblox's official release (network, ~166 MB)

func testLiveOfficialDownloadIfRequested() throws {
    guard ProcessInfo.processInfo.environment["NEKO_ROBLOX_LIVE_UPDATE_TEST"] == "1" else {
        print("• live official download test skipped (set NEKO_ROBLOX_LIVE_UPDATE_TEST=1 to run)")
        return
    }
    print("• live official Roblox download + signature verification (temp data dir)")
    let root = try makeTempDirectory("live-update")
    defer { try? FileManager.default.removeItem(at: root) }

    let oldSource = root.appendingPathComponent("OldRoblox.app", isDirectory: true)
    try writeFakeRobloxApp(at: oldSource, shortVersion: "0.0.1", build: "1")
    let dataDir = root.appendingPathComponent("data", isDirectory: true)
    let config = makeTestConfig(sourceApp: oldSource, dataDirectory: dataDir)
    let service = try NekoRobloxService(config: config)

    let report = try service.refreshRemoteSource(progress: { line in print("    \(line)") })
    expect(report.downloaded, "official release downloaded into cache")
    expect(report.latestVersion != nil, "latest release version reported")
    let cached = config.cachedSourceApp
    expect(FileManager.default.fileExists(atPath: cached.path), "cached Roblox.app installed")
    let cachedInfo = try propertyList(at: cached.appendingPathComponent("Contents/Info.plist"))
    expectEqual(cachedInfo["CFBundleIdentifier"] as? String, "com.roblox.RobloxPlayer", "cached app is official Roblox")
    expectEqual(cachedInfo["CFBundleShortVersionString"] as? String, report.latestVersion, "cached version matches latest")
    expectNoThrow("cached official app signature verifies") {
        _ = try Shell.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", cached.path])
    }
    let snapshot = try service.refresh()
    expect(snapshot.usingCachedSource, "service uses downloaded source over outdated installed app")
    expectEqual(snapshot.source?.shortVersion, report.latestVersion, "snapshot effective source is latest release")
    expectEqual(snapshot.installedSource?.shortVersion, "0.0.1", "fake installed app stays untouched")
}

// MARK: - 9. Keychain bridge (isolated temp keychain; never touches the login keychain/search list)

func testKeychainBridgeIsolated() throws {
    print("• keychain bridge restricted ACL, in-memory password, legacy migration, parsing")
    let root = try makeTempDirectory("keychain")
    defer { try? FileManager.default.removeItem(at: root) }

    let source = root.appendingPathComponent("Roblox.app", isDirectory: true)
    try writeFakeRobloxApp(at: source, shortVersion: "1.0.0", build: "1")
    try Shell.run("/usr/bin/codesign", ["--force", "--deep", "--sign", "-", source.path], quiet: true)
    let instances = root.appendingPathComponent("instances", isDirectory: true)
    let copy2 = instances.appendingPathComponent("Roblox-2.app", isDirectory: true)
    try writeFakeRobloxApp(
        at: copy2,
        shortVersion: "1.0.0",
        build: "1",
        bundleIdentifier: "com.roblox.RobloxPlayer.instance2"
    )
    try Shell.run("/usr/bin/codesign", ["--force", "--deep", "--sign", "-", copy2.path], quiet: true)

    let trusted = KeychainBridge.trustedAppPaths(sourceApp: source, instancesDirectory: instances)
    expectEqual(trusted.count, 2, "trusted list includes official app and existing generated copy")
    expect(trusted.contains(KeychainBridge.canonicalPath(source.path)), "official app trusted")
    expect(trusted.contains(KeychainBridge.canonicalPath(copy2.path)), "generated copy trusted")

    let piped = try Shell.run("/bin/cat", [], input: "piped-secret\n", quiet: true)
    expectEqual(piped, "piped-secret", "Shell feeds secrets through stdin rather than argv")

    let keychainURL = root.appendingPathComponent("NekoRobloxInstances.keychain-db")
    let legacyPasswordURL = KeychainBridge.legacyPasswordFileURL(for: keychainURL)
    let first = try KeychainBridge.prepare(
        keychainURL: keychainURL,
        updateSearchList: false,
        trustedAppPaths: trusted
    )
    expect(first.createdKeychain, "first keychain preparation creates the private keychain")
    expect(first.createdItem, "first keychain preparation adds the shared placeholder")
    expect(!first.updatedSearchList, "test preparation leaves the real search list alone")
    expect(FileManager.default.fileExists(atPath: keychainURL.path), "private keychain exists on disk")
    let permissions = try FileManager.default.attributesOfItem(atPath: keychainURL.path)[.posixPermissions] as? Int
    expectEqual(permissions, 0o600, "private keychain is readable only by its owner")
    expectEqual(first.keychainPath, KeychainBridge.canonicalPath(keychainURL.path), "canonical keychain path reported")

    expect(
        !FileManager.default.fileExists(atPath: legacyPasswordURL.path),
        "no keychain password sidecar is stored on disk"
    )

    expect(
        try KeychainBridge.isPlaceholderACLRestricted(keychainURL: keychainURL, trustedAppPaths: trusted),
        "placeholder ACL is restricted to official and generated Roblox apps (no -A)"
    )
    let settings = try Shell.run(
        "/usr/bin/security",
        ["show-keychain-info", keychainURL.path],
        quiet: true,
        mergeStderr: true
    )
    expect(settings.contains("no-timeout"), "private keychain stays unlocked after inactivity")
    expect(!settings.contains("lock-on-sleep"), "private keychain does not lock when the Mac sleeps")
    // Simulate a sidecar left by an older build; the new build removes it.
    try Data("old-random-password\n".utf8).write(to: legacyPasswordURL, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: legacyPasswordURL.path)
    let second = try KeychainBridge.prepare(
        keychainURL: keychainURL,
        updateSearchList: false,
        trustedAppPaths: trusted
    )
    expect(!second.createdKeychain, "existing private keychain is reused")
    expect(!second.createdItem, "existing placeholder item is reused when ACL is current")
    expect(
        !FileManager.default.fileExists(atPath: legacyPasswordURL.path),
        "legacy keychain password sidecar is removed"
    )

    // A reboot/lock leaves the keychain locked; without a saved password the
    // helper replaces it with a fresh random-password keychain and re-plants.
    try Shell.run("/usr/bin/security", ["lock-keychain", keychainURL.path], quiet: true)
    var emptyPasswordUnlocked = false
    do {
        try Shell.run(
            "/usr/bin/security",
            ["unlock-keychain", keychainURL.path],
            input: "\n",
            quiet: true
        )
        emptyPasswordUnlocked = true
    } catch {
        emptyPasswordUnlocked = false
    }
    expect(!emptyPasswordUnlocked, "private keychain password is non-empty random material")
    KeychainBridge.replantIfPresent(keychainURL: keychainURL, trustedAppPaths: trusted)
    expect(
        try KeychainBridge.isPlaceholderACLRestricted(keychainURL: keychainURL, trustedAppPaths: trusted),
        "locked keychain is safely recreated with the restricted placeholder"
    )
    let recreatedSettings = try Shell.run(
        "/usr/bin/security",
        ["show-keychain-info", keychainURL.path],
        quiet: true,
        mergeStderr: true
    )
    expect(recreatedSettings.contains("no-timeout"), "recreated keychain has no auto-lock timeout")
    expect(!recreatedSettings.contains("lock-on-sleep"), "recreated keychain does not lock on sleep")

    expectEqual(
        KeychainBridge.sharedService,
        KeychainBridge.sharedAccount,
        "placeholder service matches Roblox's URL-shaped service attribute"
    )
    let found = try Shell.run(
        "/usr/bin/security",
        [
            "find-generic-password",
            "-a", KeychainBridge.sharedAccount,
            "-s", KeychainBridge.sharedService,
            keychainURL.path
        ],
        quiet: true
    )
    expect(found.contains(KeychainBridge.sharedAccount), "placeholder item is found by Roblox's account and service")
    let dump = try Shell.run("/usr/bin/security", ["dump-keychain", "-a", keychainURL.path], quiet: true)
    expect(
        dump.contains("\"svce\"<blob>=\"\(KeychainBridge.sharedService)\""),
        "placeholder uses Roblox's URL-shaped service attribute"
    )
    expect(
        dump.contains("0x00000007 <blob>=\"\(KeychainBridge.sharedAccount)\""),
        "placeholder label matches Roblox's item label"
    )
    expect(
        dump.contains("\"acct\"<blob>=\"\(KeychainBridge.sharedAccount)\""),
        "placeholder uses Roblox's shared Studio account"
    )
    expect(
        dump.contains(KeychainBridge.canonicalPath(source.path)),
        "official Roblox bundle is listed in the ACL"
    )
    expect(
        dump.contains(KeychainBridge.canonicalPath(copy2.path)),
        "generated copy is listed in the ACL"
    )

    // Adding another generated copy refreshes the ACL to include it.
    let copy3 = instances.appendingPathComponent("Roblox-3.app", isDirectory: true)
    try writeFakeRobloxApp(
        at: copy3,
        shortVersion: "1.0.0",
        build: "1",
        bundleIdentifier: "com.roblox.RobloxPlayer.instance3"
    )
    try Shell.run("/usr/bin/codesign", ["--force", "--deep", "--sign", "-", copy3.path], quiet: true)
    let trustedThree = KeychainBridge.trustedAppPaths(sourceApp: source, instancesDirectory: instances)
    expectEqual(trustedThree.count, 3, "trusted list picks up newly created copy")
    KeychainBridge.replantIfPresent(keychainURL: keychainURL, trustedAppPaths: trustedThree)
    expect(
        try KeychainBridge.isPlaceholderACLRestricted(keychainURL: keychainURL, trustedAppPaths: trustedThree),
        "replant updates the ACL when a new copy appears"
    )

    // Re-signing a copy changes its cdhash; refreshPlaceholder updates the ACL.
    try writeFakeRobloxApp(
        at: copy2,
        shortVersion: "1.0.0",
        build: "2",
        bundleIdentifier: "com.roblox.RobloxPlayer.instance2"
    )
    try Shell.run("/usr/bin/codesign", ["--force", "--deep", "--sign", "-", copy2.path], quiet: true)
    try KeychainBridge.refreshPlaceholder(keychainURL: keychainURL, trustedAppPaths: trustedThree)
    expect(
        try KeychainBridge.isPlaceholderACLRestricted(keychainURL: keychainURL, trustedAppPaths: trustedThree),
        "refresh after copy rebuild keeps the ACL restricted and current"
    )

    _ = try Shell.run(
        "/usr/bin/security",
        [
            "delete-generic-password",
            "-a", KeychainBridge.sharedAccount,
            "-s", KeychainBridge.sharedService,
            keychainURL.path
        ],
        quiet: true
    )
    var deleted = false
    do {
        _ = try Shell.run(
            "/usr/bin/security",
            [
                "find-generic-password",
                "-a", KeychainBridge.sharedAccount,
                "-s", KeychainBridge.sharedService,
                keychainURL.path
            ],
            quiet: true
        )
    } catch {
        deleted = true
    }
    expect(deleted, "deleting the placeholder simulates Roblox cleaning it up during launch")
    KeychainBridge.replantIfPresent(keychainURL: keychainURL, trustedAppPaths: trustedThree)
    let restored = try Shell.run(
        "/usr/bin/security",
        [
            "find-generic-password",
            "-a", KeychainBridge.sharedAccount,
            "-s", KeychainBridge.sharedService,
            keychainURL.path
        ],
        quiet: true
    )
    expect(
        restored.contains(KeychainBridge.sharedService),
        "replant restores the placeholder after Roblox deletes it"
    )
    expect(
        try KeychainBridge.isPlaceholderACLRestricted(keychainURL: keychainURL, trustedAppPaths: trustedThree),
        "replanted placeholder keeps the restricted ACL"
    )
    KeychainBridge.unlockIfPresent(keychainURL: keychainURL)

    let parsed = KeychainBridge.parseSearchList("""
        "/Users/example/Library/Keychains/login.keychain-db"

            "/private/var/folders/x/other.keychain-db"
    """)
    expectEqual(
        parsed,
        ["/Users/example/Library/Keychains/login.keychain-db", "/private/var/folders/x/other.keychain-db"],
        "search list parser trims whitespace and quotes"
    )

    let neko = "/Users/example/Library/Keychains/NekoRobloxInstances.keychain-db"
    let login = "/Users/example/Library/Keychains/login.keychain-db"
    let other = "/Users/example/Library/Keychains/other.keychain-db"
    expectEqual(
        KeychainBridge.mergedSearchList(existing: [login, other, neko], prepending: neko),
        [neko, login, other],
        "our keychain is prepended once and existing order is preserved"
    )
    expectEqual(
        KeychainBridge.mergedSearchList(existing: [neko, login], prepending: neko),
        [neko, login],
        "already-first search list is stable"
    )
    expectEqual(
        Config.default.keychainURL.lastPathComponent,
        "NekoRobloxInstances.keychain-db",
        "default private keychain name is stable"
    )
    expect(Config.default.updatesKeychainSearchList, "production config manages the keychain search list")

    // Legacy empty-password keychain with an -A item migrates in place.
    let legacyRoot = try makeTempDirectory("keychain-legacy")
    defer { try? FileManager.default.removeItem(at: legacyRoot) }
    let legacySource = legacyRoot.appendingPathComponent("Roblox.app", isDirectory: true)
    try writeFakeRobloxApp(at: legacySource, shortVersion: "1.0.0", build: "1")
    try Shell.run("/usr/bin/codesign", ["--force", "--deep", "--sign", "-", legacySource.path], quiet: true)
    let legacyKC = legacyRoot.appendingPathComponent("Legacy.keychain-db")
    try Shell.run("/usr/bin/security", ["create-keychain", legacyKC.path], input: "\n\n", quiet: true)
    try Shell.run("/usr/bin/security", ["unlock-keychain", legacyKC.path], input: "\n", quiet: true)
    try Shell.run(
        "/usr/bin/security",
        [
            "add-generic-password",
            "-a", KeychainBridge.sharedAccount,
            "-s", KeychainBridge.sharedService,
            "-l", KeychainBridge.sharedAccount,
            "-w", "",
            "-A",
            legacyKC.path
        ],
        quiet: true
    )
    let legacyTrusted = KeychainBridge.trustedAppPaths(
        sourceApp: legacySource,
        instancesDirectory: legacyRoot.appendingPathComponent("instances", isDirectory: true)
    )
    expect(
        !(try KeychainBridge.isPlaceholderACLRestricted(keychainURL: legacyKC, trustedAppPaths: legacyTrusted)),
        "legacy -A placeholder is detected as permissive"
    )
    let legacySidecar = KeychainBridge.legacyPasswordFileURL(for: legacyKC)
    try Data("legacy-sidecar-password\n".utf8).write(to: legacySidecar, options: .atomic)
    KeychainBridge.replantIfPresent(keychainURL: legacyKC, trustedAppPaths: legacyTrusted)
    expect(
        !FileManager.default.fileExists(atPath: legacySidecar.path),
        "migrated keychain removes the legacy password sidecar"
    )
    expect(
        try KeychainBridge.isPlaceholderACLRestricted(keychainURL: legacyKC, trustedAppPaths: legacyTrusted),
        "legacy keychain placeholder is migrated to a restricted ACL"
    )
    let legacySettings = try Shell.run(
        "/usr/bin/security",
        ["show-keychain-info", legacyKC.path],
        quiet: true,
        mergeStderr: true
    )
    expect(legacySettings.contains("no-timeout"), "migrated keychain disables the auto-lock timeout")
    expect(!legacySettings.contains("lock-on-sleep"), "migrated keychain stays unlocked during sleep")
    // Locking the migrated keychain makes the new helper replace it with a fresh
    // random-password keychain instead of keeping any recoverable password.
    try Shell.run("/usr/bin/security", ["lock-keychain", legacyKC.path], quiet: true)
    KeychainBridge.replantIfPresent(keychainURL: legacyKC, trustedAppPaths: legacyTrusted)
    expect(
        try KeychainBridge.isPlaceholderACLRestricted(keychainURL: legacyKC, trustedAppPaths: legacyTrusted),
        "locked legacy keychain is recreated with a restricted placeholder"
    )
    try Shell.run("/usr/bin/security", ["lock-keychain", legacyKC.path], quiet: true)
    var emptyPasswordStillWorks = false
    do {
        try Shell.run(
            "/usr/bin/security",
            ["unlock-keychain", legacyKC.path],
            input: "\n",
            quiet: true
        )
        emptyPasswordStillWorks = true
    } catch {
        emptyPasswordStillWorks = false
    }
    expect(!emptyPasswordStillWorks, "legacy empty keychain password no longer unlocks it")
    expect(
        !FileManager.default.fileExists(atPath: legacySidecar.path),
        "recreated keychain still stores no password sidecar"
    )
}

// MARK: - 10. Stop all (isolated temp fake Roblox apps)

func testStopAll() throws {
    print("• stop all force-quits official and generated instances, leaves unrelated processes")
    let root = try makeTempDirectory("stop-all")
    defer { try? FileManager.default.removeItem(at: root) }

    let source = root.appendingPathComponent("Installed.app", isDirectory: true)
    try writeFakeRobloxApp(at: source, shortVersion: "1.2.3", build: "123")
    let dataDir = root.appendingPathComponent("data", isDirectory: true)
    let config = makeTestConfig(sourceApp: source, dataDirectory: dataDir)
    let service = try NekoRobloxService(config: config)
    try service.setup(count: 3)
    let clone = config.instancesDirectory.appendingPathComponent("Roblox-2.app", isDirectory: true)
    let resistantClone = config.instancesDirectory.appendingPathComponent("Roblox-3.app", isDirectory: true)

    let script = """
    #!/bin/sh
    trap 'kill "$child" 2>/dev/null' TERM INT EXIT
    /bin/sleep 30 &
    child=$!
    wait "$child"
    """
    let resistantScript = """
    #!/bin/sh
    trap '' TERM INT
    : > "$1"
    while :; do
        /bin/sleep 1
    done
    """
    let resistantReady = root.appendingPathComponent("resistant-ready")
    let sourceExecutable = source.appendingPathComponent("Contents/MacOS/Fake")
    let cloneExecutable = clone.appendingPathComponent("Contents/MacOS/Fake")
    for executable in [sourceExecutable, cloneExecutable] {
        try Data(script.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
    }
    let resistantExecutable = resistantClone.appendingPathComponent("Contents/MacOS/Fake")
    try Data(resistantScript.utf8).write(to: resistantExecutable)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: resistantExecutable.path)

    let official = Process()
    official.executableURL = sourceExecutable
    let generated = Process()
    generated.executableURL = cloneExecutable
    let resistant = Process()
    resistant.executableURL = resistantExecutable
    resistant.arguments = [resistantReady.path]
    let unrelated = Process()
    unrelated.executableURL = URL(fileURLWithPath: "/bin/sleep")
    unrelated.arguments = ["30"]

    defer {
        for process in [official, generated] where process.isRunning {
            process.terminate()
        }
        for process in [official, generated] where process.isRunning {
            process.waitUntilExit()
        }
        if resistant.isRunning {
            _ = try? Shell.run("/bin/kill", ["-9", String(resistant.processIdentifier)], quiet: true)
            resistant.waitUntilExit()
        }
        if unrelated.isRunning {
            unrelated.terminate()
            unrelated.waitUntilExit()
        }
    }

    try official.run()
    try generated.run()
    try resistant.run()
    try unrelated.run()
    let readyDeadline = Date().addingTimeInterval(2)
    while !FileManager.default.fileExists(atPath: resistantReady.path), Date() < readyDeadline {
        Thread.sleep(forTimeInterval: 0.02)
    }
    expect(FileManager.default.fileExists(atPath: resistantReady.path), "TERM-resistant helper installed its signal handler")
    Thread.sleep(forTimeInterval: 0.1)

    var snapshot = try service.refresh()
    expectEqual(snapshot.rows.first { $0.number == 1 }?.isRunning, true, "official instance detected as running before stop all")
    expectEqual(snapshot.rows.first { $0.number == 2 }?.isRunning, true, "generated instance detected as running before stop all")
    expectEqual(snapshot.rows.first { $0.number == 3 }?.isRunning, true, "TERM-resistant instance detected as running before stop all")

    let lines = try service.stopAll()
    expect(lines.contains { $0.hasPrefix("Stopping ") }, "stop all reports stopping processes")
    expect(lines.contains { $0.hasPrefix("Force-quitting ") }, "stop all escalates after the grace period")
    expect(lines.contains("Stopped all running Roblox instances"), "stop all confirms success")
    official.waitUntilExit()
    generated.waitUntilExit()
    resistant.waitUntilExit()
    expect(!official.isRunning, "official Roblox process was stopped")
    expect(!generated.isRunning, "generated Roblox process was stopped")
    expect(!resistant.isRunning, "TERM-resistant Roblox process was force-killed")
    expect(unrelated.isRunning, "unrelated processes are left running")

    snapshot = try service.refresh()
    expectEqual(snapshot.rows.first { $0.number == 1 }?.isRunning, false, "official instance no longer running")
    expectEqual(snapshot.rows.first { $0.number == 2 }?.isRunning, false, "generated instance no longer running")
    expectEqual(snapshot.rows.first { $0.number == 3 }?.isRunning, false, "force-killed instance no longer running")

    let idleLines = try service.stopAll()
    expectEqual(idleLines, ["No running Roblox instances"], "stop all is a no-op when nothing is running")
}

// MARK: - Runner

do {
    try testSchema()
    try testStaleMissingMetadataAndClean()
    try testAddUpdateAndOrdering()
    try testRealRobloxFlow()
    try testVersionComparisonAndReleaseParsing()
    try testAppUpdateParsingAndInstall()
    try testCachedSourceAndAutoSync()
    try testKeychainBridgeIsolated()
    try testStopAll()
    try testLiveOfficialDownloadIfRequested()
} catch {
    print("✗ Unexpected failure: \(error)")
    exit(1)
}

print("")
if failed == 0 {
    print("✓ All self-tests passed (\(passed) assertions)")
    exit(0)
} else {
    print("✗ \(failed) assertion(s) failed, \(passed) passed")
    exit(1)
}
