# Security Policy

NekoRobloxInstances is a local macOS utility that creates extra Roblox app copies and launches them. It has no server backend, no analytics, no telemetry, no accounts, and no third-party dependencies. This document explains what data the app stores, whether it can access Roblox authentication tokens, how its keychain helper works, which servers it contacts, and how to report vulnerabilities.

## Supported versions

| Version | Supported |
| --- | --- |
| 1.0.x | Yes |

## 1. Data the app stores

Everything the app creates is stored locally on the Mac. Nothing is uploaded to a server or synchronized through iCloud.

### App data under `~/.neko-roblox-instances`

| Path | Contents |
| --- | --- |
| `~/.neko-roblox-instances/state.json` | CLI-compatible instance records: instance number, bundle identifier, and the Roblox source version/build used to build each copy. Does not contain credentials. |
| `~/.neko-roblox-instances/instances-meta.json` | User-entered display data: instance name, account label, notes, and row order. The account label is a local label only; it is not a password, cookie, or token. |
| `~/.neko-roblox-instances/instances/Roblox-<n>.app` | Generated local copies of the Roblox app with a changed bundle identifier and an ad-hoc signature. |
| `~/.neko-roblox-instances/source/Roblox.app` | A verified official Roblox download, present only while the installed `/Applications/Roblox.app` is older than Roblox's latest release. |

### Keychain data

| Path | Contents |
| --- | --- |
| `~/Library/Keychains/NekoRobloxInstances.keychain-db` | A private keychain (mode `0600`) containing only an empty placeholder item matching Roblox's Studio shared-item query. No keychain password is stored on disk; see section 3. |
| User keychain search list | The private keychain is placed first while preserving the user's existing keychain entries. |

### Preferences and temporary files

- The only `UserDefaults` preference owned by the app is `autoUpdateEnabled`; macOS also saves the window frame there.
- App updates may be staged briefly in the system temporary directory and are removed after installation.
- The app installs no launch agents, launch daemons, login items, or background services.
- The app does not request camera, microphone, contacts, or full disk access.
- The app has no telemetry, analytics, crash-reporting SDK, or advertising SDK.

## 2. Roblox authentication tokens

**NekoRobloxInstances does not access Roblox authentication tokens.**

- It never reads, logs, stores, or transmits Roblox account passwords, `.ROBLOSECURITY` cookies, session tokens, or other Roblox authentication material.
- It does not make authenticated requests to Roblox on the user's behalf. Roblox itself handles login and all authenticated game/Studio traffic.
- The private keychain exists only to redirect Roblox's lookup of a shared Studio key to an empty placeholder. The app never asks `security` for the placeholder's secret value (`-w`) and never reads any credential stored by Roblox.
- The original Roblox item in the login keychain is never modified. `/Applications/Roblox.app` is never modified.
- Generated copies (`~/.neko-roblox-instances/instances/Roblox-<n>.app`) are local copies with a changed bundle identifier and an ad-hoc signature. They are not signed by Roblox Corporation and are not official Roblox builds.

## 3. How the keychain mechanism works

Roblox keeps a shared Studio credential item in the login keychain. Generated copies are ad-hoc signed and cannot satisfy the original item's Roblox-only access control list (ACL) without macOS asking for the login-keychain password. To avoid that prompt, NekoRobloxInstances creates a separate private keychain.

### Private keychain and password handling

- Path: `~/Library/Keychains/NekoRobloxInstances.keychain-db`, mode `0600`.
- **No keychain password is stored on disk.** A fresh random password is generated in memory only when creating the keychain, sent to `security create-keychain` and `security unlock-keychain` over an anonymous stdin pipe, and then discarded. It is never placed in process arguments or the environment.
- An existing unlocked keychain is reused without knowing its password. A locked keychain (for example after a logout or reboot) is deleted and recreated with a new in-memory password. This is safe because the keychain only ever holds the empty placeholder.
- Older builds' `.NekoRobloxInstances.keychain-db.password` sidecar is removed automatically. Older empty-password or permissive keychain installations are migrated or recreated.
- The private keychain is configured with no auto-lock timeout and no lock-on-sleep. It is prepared/unlocked at app startup, before every launch, and periodically while the app runs. Without this, macOS's default 5-minute timeout and sleep lock caused Roblox to show a keychain password dialog for a password the user never chose.

### Placeholder item and ACL

- The private keychain is placed first in the user's keychain search list so Roblox finds its placeholder first.
- The placeholder matches Roblox's exact generic-password attributes: both account and service are `https://www.roblox.com/:SharedROBLOSECURITYForStudio`.
- The placeholder ACL is **not** `-A` (allow all applications). It uses `-T` entries only for the official `/Applications/Roblox.app` and existing generated `Roblox-<n>.app` bundles. Other applications are not granted decrypt/export access through the keychain API.
- The ACL is refreshed when a copy is rebuilt, because ad-hoc code signing changes the copy's cdhash.
- The placeholder starts with an empty value. Roblox removes it after reading it, so the helper restores it immediately before every launch, shortly after launch, and periodically while the app is open. NekoRobloxInstances only checks item metadata and replaces the empty placeholder.
- The original item in the login keychain is never modified, and `/Applications/Roblox.app` is never modified.

### Keychain limitations

- **Same-user malware is still inside the security boundary.** Mode `0600` blocks other macOS users, not malicious processes running under your own account. While the app is running, the keychain is unlocked in your user session, and same-user code can tamper with user-owned files or inspect user processes/memory. This build removes the reusable on-disk password sidecar and passes the ephemeral password over stdin rather than argv, but macOS cannot make an unsigned/ad-hoc app's local data unreadable to same-user code without additional user prompts or a Developer ID/Keychain entitlement. The private keychain only ever contains an empty placeholder, never a Roblox password or session cookie.
- The private keychain should only hold the empty placeholder. Do not store unrelated secrets in it. If a keychain is locked, the next helper run deletes and recreates it, discarding any other items.
- After a full logout or reboot, the private keychain starts locked with a random password that was never saved. Open NekoRobloxInstances (or launch any instance through it) first; it replaces the locked keychain with a fresh one and restores the placeholder. If you launch Roblox directly first, macOS may show a password dialog for the private keychain that cannot be answered: dismiss it, then open NekoRobloxInstances. It is not your macOS login password.
- **Process arguments:** the password is never passed in `security` arguments or the environment. It is sent only through an anonymous stdin pipe to the short-lived `security` child process. This removes the argv exposure present in older builds; it does not protect against same-user malware that can inspect process memory or tamper with the app.
- If you want to remove the helper completely, delete the private keychain and any leftover sidecar from an older build, then restore your keychain search list:

```bash
rm -f ~/Library/Keychains/NekoRobloxInstances.keychain-db \
      ~/Library/Keychains/.NekoRobloxInstances.keychain-db.password
security list-keychains -d user -s ~/Library/Keychains/login.keychain-db
```

## 4. Network endpoints

The complete list of network destinations used by the app runtime and release scripts is:

| Endpoint | Used by | Purpose |
| --- | --- | --- |
| `clientsettingscdn.roblox.com` | App / CLI | Read Roblox's official MacPlayer client version |
| `setup.rbxcdn.com` | App / CLI | Download the official Roblox macOS update when the installed app is older |
| `api.github.com` | App / CLI | Read public latest GitHub release metadata (unauthenticated) |
| `github.com` | App / CLI / scripts | Release page, release asset downloads, and repository links. Asset downloads may follow GitHub redirects to GitHub-managed CDN hosts. |
| `uploads.github.com` | Maintainer publish script only | Upload release assets when publishing a release |

- There is no upload of local data, credentials, instance metadata, or Roblox cookies to any endpoint.
- The app stores no GitHub token and makes unauthenticated GitHub API requests. Maintainer publishing credentials are never part of the app or repository.
- No other servers, analytics endpoints, or telemetry services are contacted.

## 5. Reporting a security vulnerability

Report suspected vulnerabilities privately through GitHub Security Advisories:

**https://github.com/uppercasehaha/NekoRobloxInstances/security/advisories/new**

For non-sensitive hardening suggestions, the public GitHub issue tracker is fine:

**https://github.com/uppercasehaha/NekoRobloxInstances/issues**

Please include:

- The affected version (`1.0.0`, build `1` unless you built from source) and macOS version.
- A clear description of the issue and the impact you believe it has.
- Minimal reproduction steps or a proof of concept, if available.
- Any relevant logs with secrets removed.

**Do not include real Roblox session cookies, account passwords, keychain dumps, or other credentials in reports or screenshots.** Redact them before posting.

This is a personal open-source project; reports are handled on a best-effort basis. Please allow time for a fix before publicly disclosing a vulnerability.

## Additional security details

### App update verification

The in-app updater does not trust GitHub alone:

1. It reads the latest stable release from `api.github.com` and only accepts `https://github.com/uppercasehaha/NekoRobloxInstances/...` asset URLs.
2. It downloads `NekoRobloxInstances-macos-arm64.zip` and the detached `NekoRobloxInstances-macos-arm64.zip.sig` asset.
3. It verifies the raw archive bytes against the Ed25519 signature with a public key pinned in `AppUpdate.swift` **before extracting anything**.
4. After extraction it also checks the bundle identifier, version, and `codesign --verify --strict`.
5. A missing signature, malformed signature, wrong key, tampered archive, wrong bundle identifier, or version mismatch aborts installation and leaves the current app untouched.

Pinned Ed25519 public key (base64, raw 32-byte key):

```text
kAgrLfzKyOPKi94XBd1AEjvo/0B1hk/BwltuvZvB22U=
```

Raw public key (hex):

```text
90082b2dfccac8e3ca8bde1705dd40123be8ff4075864fc1c25b6ebd9bc1db65
```

SHA-256 fingerprint of the raw public key:

```text
78f61345b39911f62932186f13473af9040ac7291132c08fb2563dc5327b1733
```

The matching private key is kept outside this repository and is never included in source, releases, build scripts, or app bundles. The updater uses the same public key in every build.

#### Verify downloaded release files yourself

After downloading `NekoRobloxInstances-macos-arm64.zip`, `NekoRobloxInstances-macos-arm64.zip.sig`, `SHA256SUMS.txt`, and `SHA256SUMS.txt.sig`:

```bash
shasum -a 256 -c SHA256SUMS.txt
swift scripts/verify-release.swift NekoRobloxInstances-macos-arm64.zip NekoRobloxInstances-macos-arm64.zip.sig
swift scripts/verify-release.swift SHA256SUMS.txt SHA256SUMS.txt.sig
```

You can also inspect the pinned key in `Sources/NekoRobloxInstancesCore/AppUpdate.swift` and compare it with the key above.

### Update limitations

- **The app bundle is ad-hoc signed and not notarized by Apple.** This is a real, unresolved limitation of the published build: Apple notarization requires a paid Apple Developer Program membership, a Developer ID Application certificate, hardened runtime signing, and notary credentials (`notarytool`). None of those credentials exist in this build environment, so this cannot be fixed in source alone. The app's own `codesign` check proves bundle integrity, not developer identity; the trust anchor for updates is the pinned Ed25519 release key. On first download/launch macOS Gatekeeper may still require right-click **Open**.
- If the maintainer's release-signing private key or machine is compromised, an attacker could sign a malicious update. The private key is kept offline in a mode-`0600` file outside the repository; verify its fingerprint if you have higher-assurance needs.
- Release-update checks only install when a newer version exists. This build is version `1.0.0` (build `1`).

### Roblox update verification

Roblox's official updater flow:

- Queries `clientsettingscdn.roblox.com` for the latest MacPlayer version.
- Downloads the official archive from `setup.rbxcdn.com`.
- Verifies the downloaded app with `codesign --verify --deep --strict` and requires the `Developer ID Application: Roblox Corporation (2CFABCH843)` authority and team identifier before caching it.
- Never replaces `/Applications/Roblox.app`; Roblox's own updater handles the official app.
