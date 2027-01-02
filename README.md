# NekoRobloxInstances

A small, lightweight macOS app + CLI for running multiple Roblox instances, created and maintained by **Uppercasehaha**.

[![GitHub](https://img.shields.io/badge/GitHub-uppercasehaha%2FNekoRobloxInstances-181717?style=flat-square&logo=github&logoColor=white)](https://github.com/uppercasehaha/NekoRobloxInstances)

![NekoRobloxInstances](docs/app.png)

## Download

Get the latest build from [Releases](https://github.com/uppercasehaha/NekoRobloxInstances/releases/latest):

- **[NekoRobloxInstances-macos-arm64.zip](https://github.com/uppercasehaha/NekoRobloxInstances/releases/latest/download/NekoRobloxInstances-macos-arm64.zip)** — app bundle for Apple Silicon (macOS 13+).
- **[NekoRobloxInstances-macos-arm64.zip.sig](https://github.com/uppercasehaha/NekoRobloxInstances/releases/latest/download/NekoRobloxInstances-macos-arm64.zip.sig)** — detached Ed25519 signature for the app archive.
- **[neko-roblox-instances-macos-arm64](https://github.com/uppercasehaha/NekoRobloxInstances/releases/latest/download/neko-roblox-instances-macos-arm64)** — matching CLI binary.
- **[SHA256SUMS.txt](https://github.com/uppercasehaha/NekoRobloxInstances/releases/latest/download/SHA256SUMS.txt)** and **[SHA256SUMS.txt.sig](https://github.com/uppercasehaha/NekoRobloxInstances/releases/latest/download/SHA256SUMS.txt.sig)** — checksums and their Ed25519 signature.

Verify the download before running it:

```bash
shasum -a 256 -c SHA256SUMS.txt
swift scripts/verify-release.swift NekoRobloxInstances-macos-arm64.zip NekoRobloxInstances-macos-arm64.zip.sig
swift scripts/verify-release.swift SHA256SUMS.txt SHA256SUMS.txt.sig
```

The updater pins the Ed25519 public key; see [SECURITY.md](SECURITY.md) for its fingerprint and the full security model.

```bash
# App
unzip NekoRobloxInstances-macos-arm64.zip -d ~/Applications
open ~/Applications/NekoRobloxInstances.app

# CLI (optional)
chmod +x neko-roblox-instances-macos-arm64
mkdir -p ~/.local/bin
mv neko-roblox-instances-macos-arm64 ~/.local/bin/neko-roblox-instances
```

The app is ad-hoc signed (not notarized by Apple). If macOS blocks the first launch, right-click the app and choose **Open**, or run `xattr -dr com.apple.quarantine ~/Applications/NekoRobloxInstances.app`.

- **`neko-roblox-instances-app`** — native SwiftUI app (macOS 13+) with a pure-black OLED theme, drag-to-reorder instance rows, a hidden scrollbar, subtle lightweight animations, a custom cat app icon, and separate manual vs. automatic update controls.
- **`neko-roblox-instances`** — command-line tool sharing the same engine.
- **`NekoRobloxInstancesCore`** — shared library holding all state, metadata, ordering, and shell logic.
- **`neko-roblox-instances-selftest`** — dependency-free self-test runner (no XCTest/Xcode required).

Roblox updates often, and copies of the app do not update with it. NekoRobloxInstances keeps `/Applications/Roblox.app` untouched and generates separate instances from it. With Auto-update on (the default), the app checks Roblox's official release server, downloads and verifies the official build into `~/.neko-roblox-instances/source` whenever the installed app is behind, and automatically rebuilds stale copies from the newest source. Copies that are currently running are updated after they close, and a stale copy is always rebuilt before launch.

## Features

- **Pure-black OLED theme** — true `#000000` background with neutral near-black cards, rows, buttons, and inputs and no outlines anywhere; only the status pills (**READY**/**STALE**/**MISSING**, **RUNNING**) and the **Stop all** button use deep colored fill boxes with darker bold text. Also: seamless black titlebar, high-contrast white accent buttons, a hidden scrollbar (scroll with the trackpad or mouse wheel when content overflows), and a compact GitHub shortcut tucked into the bottom-right corner. The window opens sized to fit the controls. Drag the header (title/logo area) to move the window.
- **Drag to reorder** — grab the handle (`≡`) on any instance row and drop it on another row to move it there. The new order is saved to `instances-meta.json` as sequential display orders; instance numbers and bundle IDs never change.
- **No manual Display order field** — the Add/Edit sheet only edits name, account label, and notes. New rows always append to the bottom of the current order (next position), and Edit keeps the row's current position.
- **Signed app updates from GitHub** — a dedicated **App update** card shows the installed version, checks `uppercasehaha/NekoRobloxInstances` Releases for the latest release, and reports whether the app is up to date. When a newer version exists, **Install update** downloads the macOS zip and its detached Ed25519 signature, verifies the archive against the public key pinned in the app **before extracting it**, then verifies the bundle identifier, version, and `codesign --verify --strict`, replaces the app in place, and relaunches. A missing or invalid signature fails closed and leaves the installed app untouched. If the app is running from a read-only or temporary location, it offers to open the GitHub release instead.
- **Auto-update switch** — a dedicated opt-in switch in the source card (on by default). When on, it runs at launch and every 30 minutes: it queries Roblox's official client-version endpoint (honoring the user's Roblox channel preference, falling back to production), downloads the official signed app archive when a newer release exists, verifies its Roblox signature, and stores it under `~/.neko-roblox-instances/source`. It also checks GitHub for a newer NekoRobloxInstances release (notifying only — the app never installs itself silently). A local watcher checks every ~8 seconds for stale Roblox copies and rebuilds them automatically; running copies show a **RUNNING** badge and are updated after they exit. When off, nothing is checked, downloaded, or rebuilt automatically; the choice is remembered locally. A Roblox copy is also rebuilt before launch whenever it is stale or missing.
- **Manual update checks** — **Check Roblox updates** checks the official server, downloads a newer official build if needed, and rebuilds stale copies; **Check app update** checks GitHub Releases. Both work even when Auto-update is off.
- **Stop all** — a red **Stop all** button in the Instances header force-quits every running Roblox instance, including official instance 1 and all generated copies. It sends `SIGTERM`, waits briefly, then sends `SIGKILL` to anything still alive, while leaving unrelated processes, app bundles, `state.json`, metadata, and the keychain untouched.
- **Footer link** — a compact GitHub icon button at the bottom-right opens the project repository.
- **Minimal animations** — short ease-out transitions for row reordering, drop targets, busy states, hover feedback, and toasts. No heavy effects or extra frameworks.
- **Lightweight by design** — one `ps` process sample per refresh (instead of one `pgrep` per instance), no third-party dependencies, a release build optimized with `-Osize` and stripped symbols, and a compact icon/app bundle.
- **No repeated keychain password prompts** — generated copies are ad-hoc signed, so they cannot satisfy the login-keychain item's Roblox-only access list without macOS asking for your Mac keychain password. NekoRobloxInstances keeps a private keychain (`~/Library/Keychains/NekoRobloxInstances.keychain-db`, mode `0600`) first in your keychain search list, configured with no auto-lock timeout and no lock-on-sleep so Roblox does not get a password dialog after five minutes or after the Mac sleeps. The keychain password is **not stored on disk**: a fresh random password is generated in memory only when creating the keychain and is sent to `security` over stdin (never argv/environment). An existing unlocked keychain is reused without its password; a locked keychain (for example after reboot) is replaced with a fresh one because it only ever holds an empty placeholder. Legacy empty-password/permissive installs and the old `.NekoRobloxInstances.keychain-db.password` sidecar are migrated/removed automatically. The placeholder matches Roblox's exact generic-password query (`https://www.roblox.com/:SharedROBLOSECURITYForStudio` as both account and service). Its ACL is restricted with `-T` to only the official `/Applications/Roblox.app` and existing generated `Roblox-<n>.app` bundles — never `-A` (allow all apps) — and is refreshed after a copy is re-signed. The placeholder is restored immediately before every launch (including official instance 1), shortly after launch, and periodically while the app is open, because Roblox removes it after reading it. Roblox (official and copies) therefore finds the private placeholder first instead of falling through to the login keychain; the original login-keychain item and `/Applications/Roblox.app` are never modified. The app itself only checks item metadata and replaces the empty placeholder; it never reads the item's secret value and never stores a Roblox password or session cookie.
- **Safe by default** — `/Applications/Roblox.app` is never modified. Generated copies live under `~/.neko-roblox-instances/instances`, and `state.json` stays compatible with the CLI.

## Storage layout

Instance data lives locally under `~/.neko-roblox-instances`:

| Path | Purpose |
| --- | --- |
| `~/.neko-roblox-instances/state.json` | CLI-compatible `State` — `SourceIdentity`, `InstanceRecord`, `State` with keys `instances`, `number`, `bundleIdentifier`, `source`, `shortVersion`, `buildVersion`. The UI never adds fields to it. |
| `~/.neko-roblox-instances/instances-meta.json` | UI-only metadata: `number`, `name`, `account`, `notes`, `order`. Kept in a separate file so the CLI schema is untouched. |
| `~/.neko-roblox-instances/instances/Roblox-<n>.app` | Generated copies for instances 2 and above. |
| `~/.neko-roblox-instances/source/Roblox.app` | Verified official Roblox download, present only while the installed `/Applications/Roblox.app` is older than Roblox's latest release. It is reused for rebuilds and removed automatically once the installed app catches up. |
| `~/Library/Keychains/NekoRobloxInstances.keychain-db` | Private keychain created automatically before instances are built or launched. Holds a placeholder matching Roblox's exact account and service (`https://www.roblox.com/:SharedROBLOSECURITYForStudio`), with its ACL restricted to the official Roblox app and existing generated copies (not `-A`). No password is stored on disk; a fresh random password exists only in memory during creation/unlock and is sent over stdin, and a locked keychain is recreated. Re-planted before every launch, shortly after launch, and periodically while the app runs; refreshed after a copy is rebuilt. It does not store the app's own secrets. |
| User keychain search list | `NekoRobloxInstances.keychain-db` is placed first while keeping every existing entry in order. |

Writes use `Data.write(options: .atomic)`. Nothing is stored in iCloud or `localStorage`. The only app preference in `UserDefaults` is the local `autoUpdateEnabled` boolean backing the Auto-update switch (macOS also saves the window frame there). App-update checks go directly to GitHub's public latest-release API and do not store a token; downloaded updates are staged in the system temporary directory and removed after installation. On launch (and on Refresh), the app reads both files, creates missing metadata for discovered rows/bundles, and writes any changes back atomically.

`state.json` example:

```json
{
  "instances" : {
    "2" : {
      "bundleIdentifier" : "com.roblox.RobloxPlayer.instance2",
      "number" : 2,
      "source" : {
        "buildVersion" : "7511608",
        "shortVersion" : "0.751.0.7511608"
      }
    }
  }
}
```

## Build and run

Requirements: macOS 13+ and the Swift 6 toolchain (Command Line Tools are enough; Xcode is not required).

```bash
swift run neko-roblox-instances-app
```

With full Xcode, open `Package.swift` and select the `neko-roblox-instances-app` scheme. For a bundled `.app`, use `scripts/build-app.sh` (Xcode's SwiftPM scheme produces a bare executable, not an app bundle):

```bash
./scripts/build-app.sh          # release build (optimized for size, stripped)
./scripts/build-app.sh debug    # debug build
open dist/NekoRobloxInstances.app
```

The script builds `.build/release/neko-roblox-instances-app`, strips local/debug symbols, wraps it in `dist/NekoRobloxInstances.app` with an `Info.plist` (`CFBundleIdentifier` = `com.uppercasehaha.NekoRobloxInstances`, `CFBundleIconFile` = `AppIcon`, minimum macOS 13.0, copyright `Uppercasehaha`), copies `Resources/AppIcon.icns`, and ad-hoc signs the bundle. If the icon file is missing, the script regenerates it with `swift scripts/make-icon.swift` (a minimal white cat on a pure-black squircle).

Install to your user Applications folder without admin rights:

```bash
rm -rf ~/Applications/NekoRobloxInstances.app
ditto dist/NekoRobloxInstances.app ~/Applications/NekoRobloxInstances.app
open ~/Applications/NekoRobloxInstances.app
```

The app is **not sandboxed** and has no App Sandbox entitlement. It must spawn `/usr/bin/curl`, `/usr/bin/ditto`, `/usr/bin/plutil`, `/usr/bin/codesign`, `/usr/bin/open`, `/usr/bin/security`, and `/bin/ps`, and read/write `~/.neko-roblox-instances`, `/Applications/Roblox.app`, and the user's home directory. Sandboxing would block those operations. No special TCC permission prompts (camera, microphone, automation, full disk access) are required for the features shown.

To completely undo the keychain helper after removing generated instances, delete `~/Library/Keychains/NekoRobloxInstances.keychain-db` (and any leftover `~/Library/Keychains/.NekoRobloxInstances.keychain-db.password` from an older build), then remove the keychain from the search list (for example, set the search list back to `~/Library/Keychains/login.keychain-db` with `security list-keychains -d user -s`). The original Roblox item in the login keychain is left intact the whole time.

`/Applications/Roblox.app` is never modified by this tool. When the installed app is outdated, copies are built from the verified download in `~/.neko-roblox-instances/source` instead; the official app still updates itself normally the next time you launch instance 1. Generated Roblox copies are ad-hoc signed (`codesign --force --deep --sign -`) after their `CFBundleIdentifier` is changed, because editing `Info.plist` invalidates Roblox's signature. They are modified local copies and are no longer signed by Roblox. Roblox or macOS updates can break this approach.

## CLI (`neko-roblox-instances`)

All commands call `NekoRobloxInstancesCore` and share the same `~/.neko-roblox-instances` data:

```bash
swift build -c release --product neko-roblox-instances
.build/release/neko-roblox-instances --help

# Create generated instances 2...4 from the installed Roblox app
.build/release/neko-roblox-instances setup 4

# Launch official Roblox and generated copies
.build/release/neko-roblox-instances launch 1
.build/release/neko-roblox-instances launch 2
.build/release/neko-roblox-instances launch 3
.build/release/neko-roblox-instances launch 4

# Inspect the result
.build/release/neko-roblox-instances status
```

Typical status output:

```text
Roblox 0.751.0.7511608 (7511608) at /Applications/Roblox.app
Instances: /Users/user/.neko-roblox-instances/instances
Instance 2: ready [com.roblox.RobloxPlayer.instance2] built from 0.751.0.7511608 (7511608)
```

Check Roblox's official server for a newer release and rebuild stale copies (downloads the official build into `~/.neko-roblox-instances/source` when the installed app is older):

```bash
.build/release/neko-roblox-instances update
```

Force-quit every running Roblox instance (official instance 1 and all generated copies):

```bash
.build/release/neko-roblox-instances stop-all
```

Rebuild or clean generated copies:

```bash
.build/release/neko-roblox-instances rebuild 2
.build/release/neko-roblox-instances clean
```

`clean` does not touch `/Applications/Roblox.app` and keeps `instances-meta.json`. To install the CLI on your `PATH` without admin rights:

```bash
mkdir -p ~/.local/bin
cp .build/release/neko-roblox-instances ~/.local/bin/neko-roblox-instances
```

Instance 1 is always the official `/Applications/Roblox.app`. Generated copies begin at 2. Before launching an instance (or reporting status), the stored version and the copy's actual `Info.plist` version are compared with the effective source version: the newer of the installed Roblox app and the verified official download cached under `~/.neko-roblox-instances/source`. Missing copies or mismatched versions show as `missing` / `stale` in the UI and are rebuilt automatically on launch or by the background sync (skipping copies that are currently running).

## Security

See [SECURITY.md](SECURITY.md) for the complete threat model: the network endpoints used, the keychain helper and its limits, the pinned Ed25519 update-signing public key fingerprint, release verification steps, and the Roblox update signature checks. The app has no telemetry, no third-party dependencies, no launch agents or login items, and never reads or uploads Roblox passwords or session cookies. The release-signing private key is kept outside this repository.

## Tests

```bash
swift run neko-roblox-instances-selftest
```

The self-test suite covers config, state compatibility, metadata add/update/ordering (including drag-reorder and append-at-bottom behavior), cloning, launch/rebuild, auto-update/source caching, clean, validation, stop all (including SIGTERM escalation to SIGKILL and unrelated-process safety), GitHub app-release parsing/version comparison, Ed25519 update-signature verification and fail-closed install behavior (including tampered archives), and the private keychain restricted-ACL/in-memory-password/legacy-migration/search-list logic in isolated temporary keychains (it never touches the login keychain or the real search list). The live official Roblox download test is opt-in:

```bash
NEKO_ROBLOX_LIVE_UPDATE_TEST=1 swift run neko-roblox-instances-selftest
```

## Project layout

```text
neko-roblox-instances/
├── Package.swift                         SwiftPM manifest (macOS 13+)
├── SECURITY.md                           Threat model, endpoints, keychain/update limits
├── docs/
│   └── app.png                           App screenshot
├── Resources/
│   └── AppIcon.icns                      Generated cat icon
├── scripts/
│   ├── build-app.sh                      Builds + strips + ad-hoc signs dist/NekoRobloxInstances.app
│   ├── make-icon.swift                   Regenerates Resources/AppIcon.icns
│   ├── sign-release.swift                Maintainer-only Ed25519 release signing helper
│   └── verify-release.swift              Verifies release assets against the pinned public key
├── Sources/
│   ├── NekoRobloxInstancesCore/          Shared engine (no UI)
│   │   ├── AppUpdate.swift               GitHub release check + verified app self-install/relaunch staging
│   │   ├── Config.swift                  ~/.neko-roblox-instances paths, source app, private keychain path
│   │   ├── KeychainBridge.swift          Private keychain placeholder + search-list management
│   │   ├── Models.swift                  State, metadata, snapshot types
│   │   ├── NekoRobloxService.swift       setup / launch / rebuild / prepareAll / update / stopAll / status / clean + metadata/order operations
│   │   └── Shell.swift                   Process helper
│   ├── NekoRobloxInstancesCLI/
│   │   └── main.swift                    CLI commands over NekoRobloxInstancesCore
│   └── NekoRobloxInstancesApp/
│       ├── NekoRobloxInstancesApp.swift  @main App, window scene, AppDelegate, OLED titlebar
│       ├── AppViewModel.swift            Observable state, operations, auto-update switch, app updates
│       ├── ContentView.swift             Header, source card, app update card, draggable instance list, Stop all, footer
│       ├── InstanceRowView.swift         Row layout, status badges, drag handle + preview
│       ├── InstanceEditorSheet.swift     Add/Edit sheet (name, account, notes, delete)
│       ├── Components.swift              Button/badge styles, window chrome
│       └── Theme.swift                   Pure-black OLED palette
└── Tests/
    └── NekoRobloxInstancesSelfTest/
        └── main.swift                    Dependency-free self-tests
```

## License

MIT License — Copyright (c) 2026 Uppercasehaha. See [LICENSE](LICENSE).
