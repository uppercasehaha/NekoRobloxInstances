import SwiftUI
import AppKit
import NekoRobloxInstancesCore

struct ContentView: View {
    @EnvironmentObject private var model: AppViewModel
    @SwiftUI.State private var editorTarget: EditorTarget?
    @SwiftUI.State private var showCleanOptions = false
    @SwiftUI.State private var dropTargetNumber: Int?

    var body: some View {
        ZStack(alignment: .bottom) {
            Palette.background.ignoresSafeArea()

            VStack(spacing: 0) {
                GeometryReader { viewport in
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: 0) {
                            VStack(alignment: .leading, spacing: 22) {
                                header
                                sourceCard
                                appUpdateCard
                                instancesSection
                            }
                            Spacer(minLength: 22)
                            footerHint
                        }
                        .padding(.horizontal, 28)
                        .padding(.top, 26)
                        .padding(.bottom, 26)
                        .frame(maxWidth: .infinity, minHeight: viewport.size.height, alignment: .top)
                    }
                    .scrollIndicators(.never)
                }
            }

            if let toast = model.toastMessage {
                ToastView(message: toast)
                    .padding(.bottom, 28)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(minWidth: 860, idealWidth: 940, minHeight: 620, idealHeight: 820)
        .background(Palette.background)
        .background(WindowThemeConfigurator())
        .preferredColorScheme(.dark)
        .animation(.easeOut(duration: 0.2), value: model.toastMessage)
        .sheet(item: $editorTarget) { target in
            InstanceEditorSheet(target: target, onClose: { editorTarget = nil })
                .environmentObject(model)
        }
        .confirmationDialog(
            "Clean generated instances?",
            isPresented: $showCleanOptions,
            titleVisibility: .visible
        ) {
            Button("Remove Copies (Keep Names & Labels)", role: .destructive) {
                model.clean(resetMetadata: false)
            }
            Button("Remove Copies + Reset Names & Labels", role: .destructive) {
                model.clean(resetMetadata: true)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This deletes the generated copies in ~/.neko-roblox-instances/instances and clears state.json. Official /Applications/Roblox.app is never touched. Metadata is only reset if you choose the second option.")
        }
        .alert("NekoRobloxInstances", isPresented: errorBinding) {
            Button("OK", role: .cancel) { model.dismissError() }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .onAppear {
            model.startAutoUpdates()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if !model.isBusy {
                model.refresh(announce: false)
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 42, height: 42)
                .accessibilityHidden(true)
                .allowsHitTesting(false)

            VStack(alignment: .leading, spacing: 3) {
                Text("NekoRobloxInstances")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundColor(Palette.textPrimary)
                Text("Multi-instance launcher")
                    .font(.system(size: 12))
                    .foregroundColor(Palette.textMuted)
            }
            .allowsHitTesting(false)

            Spacer()

            Button("Clean") {
                showCleanOptions = true
            }
            .buttonStyle(SecondaryButtonStyle())
            .disabled(model.isBusy)
            .help("Remove all generated copies; the official Roblox app is never touched.")

            Button {
                openAddSheet()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .bold))
                    Text("Add")
                }
            }
            .buttonStyle(PrimaryButtonStyle())
            .keyboardShortcut("n", modifiers: .command)
            .disabled(model.isBusy)
            .help("Add a new managed instance slot (⌘N)")
        }
        .background(WindowDragArea())
    }

    // MARK: - Source card

    private var sourceCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                Circle()
                    .fill(model.snapshot.source == nil ? Palette.red : Palette.green)
                    .frame(width: 8, height: 8)

                if let source = model.snapshot.source {
                    Text("Roblox \(source.display)")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(Palette.textPrimary)
                        .lineLimit(1)
                    Text(model.snapshot.usingCachedSource ? "downloaded official update" : "installed source")
                        .font(.system(size: 11))
                        .foregroundColor(model.snapshot.usingCachedSource ? Palette.amber : Palette.textFaint)
                } else {
                    Text("Roblox source unavailable")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(Palette.red)
                }

                Spacer()

                Text("\(model.snapshot.rows.count) instance\(model.snapshot.rows.count == 1 ? "" : "s") · \(model.readyCount) ready")
                    .font(.system(size: 11))
                    .foregroundColor(Palette.textMuted)
                    .lineLimit(1)
            }

            if model.snapshot.source == nil, let error = model.snapshot.sourceError {
                Text(error)
                    .font(.system(size: 11))
                    .foregroundColor(Palette.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }

            if model.snapshot.usingCachedSource,
               let installed = model.snapshot.installedSource,
               let effective = model.snapshot.source {
                Text("Installed app is \(installed.display) — copies use the downloaded official Roblox \(effective.display).")
                    .font(.system(size: 11))
                    .foregroundColor(Palette.amber)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 4) {
                pathRow(label: "Source", value: abbreviatedPath(model.snapshot.effectiveSourcePath))
            }

            // Dedicated opt-in switch: users decide whether automatic updates run at all.
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Auto-update")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Palette.textPrimary)
                    Text(model.autoUpdateEnabled
                         ? "On · checks Roblox's official server + GitHub app releases every 30 min, rebuilds stale copies automatically"
                         : "Off · no automatic checks, downloads, or rebuilds — you stay in control")
                        .font(.system(size: 11))
                        .foregroundColor(Palette.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Toggle("Auto-update", isOn: autoUpdateBinding)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .tint(Palette.green)
                    .help("Turn automatic Roblox update checks/rebuilds and GitHub app update checks on or off. Manual controls always stay available.")
            }

            HStack(alignment: .center, spacing: 8) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(Palette.textFaint)
                Text(updateStatusSummary)
                    .font(.system(size: 11))
                    .foregroundColor(model.updateCheckError != nil ? Palette.amber : Palette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Check Roblox updates") {
                    model.updateNow()
                }
                .buttonStyle(QuietButtonStyle(compact: true))
                .disabled(model.isBusy)
                .help("Manually check Roblox's official servers for the latest release, download it if the installed app is behind, and rebuild stale copies. Works even when Auto-update is off.")
            }

            if let notice = model.autoUpdateNotice {
                Text(notice)
                    .font(.system(size: 11))
                    .foregroundColor(Palette.amber)
            }
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 13)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Palette.surface)
        )
    }

    // MARK: - App update card

    private var appUpdateCard: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text("App update")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Palette.textPrimary)
                    Text("v\(model.currentAppVersion)")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundColor(Palette.textMuted)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule(style: .continuous).fill(Palette.surface2))
                }
                Text(model.appUpdateSummary)
                    .font(.system(size: 11))
                    .foregroundColor(
                        model.installingAppUpdate
                            ? Palette.blue
                            : (model.appUpdateNeedsAttention ? Palette.amber : Palette.textMuted)
                    )
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 12)

            appUpdateControls
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Palette.surface)
        )
        .animation(.easeOut(duration: 0.18), value: model.appUpdatePhase)
        .animation(.easeOut(duration: 0.18), value: model.isCheckingAppUpdate)
        .animation(.easeOut(duration: 0.18), value: model.installingAppUpdate)
    }

    @ViewBuilder
    private var appUpdateControls: some View {
        if model.installingAppUpdate {
            HStack(spacing: 7) {
                ProgressView()
                    .controlSize(.mini)
                    .tint(Palette.blue)
                Text("Updating app…")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(Palette.textPrimary)
                    .lineLimit(1)
            }
        } else if let release = model.availableAppRelease {
            Button("Release") {
                model.openAppReleasePage()
            }
            .buttonStyle(QuietButtonStyle(compact: true))
            .help("Open the GitHub release page for v\(release.version)")

            Button(model.canInstallAppUpdate && release.downloadURL != nil ? "Install update" : "Open GitHub") {
                model.installAppUpdate()
            }
            .buttonStyle(PrimaryButtonStyle(compact: true))
            .disabled(model.isBusy)
            .help(release.downloadURL == nil
                  ? "Open GitHub to download the latest release."
                  : "Download v\(release.version), verify it, replace this app, and relaunch.")
        } else {
            Button(model.isCheckingAppUpdate ? "Checking…" : "Check app update") {
                model.checkAppUpdate()
            }
            .buttonStyle(QuietButtonStyle(compact: true))
            .disabled(model.isBusy || model.isCheckingAppUpdate)
            .help("Check GitHub for the latest NekoRobloxInstances release. Works even when Auto-update is off.")
        }
    }

    private func pathRow(label: String, value: String) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.5)
                .foregroundColor(Palette.textFaint)
                .frame(width: 64, alignment: .leading)
            Text(value)
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(Palette.textMuted)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
    }

    // MARK: - Instances section

    private var instancesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                SectionLabel(title: "Instances")
                Spacer()

                Button("Refresh") {
                    model.refresh()
                }
                .buttonStyle(QuietButtonStyle(compact: true))
                .disabled(model.isBusy)
                .help("Re-read state.json, instances-meta.json, and the installed Roblox version from disk.")

                Button("Prepare all") {
                    model.prepareAll()
                }
                .buttonStyle(QuietButtonStyle(compact: true))
                .disabled(model.isBusy || model.generatedRows.isEmpty)
                .help(model.generatedRows.isEmpty
                      ? "Add an instance first; instance 1 is the official Roblox app and needs no copy."
                      : "Rebuild every generated instance from the installed Roblox app.")

                Button("Stop all") {
                    model.stopAll()
                }
                .buttonStyle(DangerButtonStyle(compact: true))
                .disabled(model.isBusy)
                .help("Force quit every running Roblox instance, including the official Roblox app.")
            }

            if model.snapshot.rows.isEmpty {
                emptyCard
            } else {
                listCard
            }
        }
    }

    private var listCard: some View {
        let rows = model.snapshot.rows
        return VStack(spacing: 0) {
            ForEach(rows, id: \.number) { row in
                InstanceRowView(
                    row: row,
                    isBusy: model.isBusy,
                    isWorking: model.isWorking(on: row.number),
                    activeOperation: model.activeOperation,
                    isDropTarget: dropTargetNumber == row.number,
                    onEdit: { editorTarget = .edit(row) },
                    onRebuild: { model.rebuild(number: row.number) },
                    onLaunch: { model.launch(number: row.number) }
                )
                .dropDestination(for: String.self) { items, _ in
                    guard let first = items.first, let from = Int(first), from != row.number else {
                        dropTargetNumber = nil
                        return false
                    }
                    dropTargetNumber = nil
                    model.moveInstance(draggedNumber: from, to: row.number)
                    return true
                } isTargeted: { targeted in
                    if targeted {
                        dropTargetNumber = row.number
                    } else if dropTargetNumber == row.number {
                        dropTargetNumber = nil
                    }
                }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Palette.surface)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .animation(.easeOut(duration: 0.18), value: model.snapshot.rows.map(\.number))
        .animation(.easeOut(duration: 0.18), value: model.snapshot.rows.map(\.status))
    }

    private var emptyCard: some View {
        VStack(spacing: 8) {
            Image(systemName: "square.stack.3d.up.slash")
                .font(.system(size: 24, weight: .regular))
                .foregroundColor(Palette.textFaint)
            Text("No instances loaded")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(Palette.textSecondary)
            Text("Check the error above, then press Refresh to re-read ~/.neko-roblox-instances.")
                .font(.system(size: 12))
                .foregroundColor(Palette.textMuted)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 34)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Palette.surface)
        )
    }

    private var footerHint: some View {
        HStack(alignment: .center, spacing: 8) {
            Spacer(minLength: 0)
            HStack(spacing: 2) {
                BrandIconLink(
                    url: AppLinks.github,
                    image: BrandIcon.github,
                    fallbackSystemName: "chevron.left.forwardslash.chevron.right",
                    label: "GitHub · uppercasehaha/NekoRobloxInstances"
                )
            }
        }
    }

    // MARK: - Helpers

    /// Replaces the user's home directory prefix with `~` so paths shown in the
    /// interface (and screenshots) never expose the account's real name.
    private func abbreviatedPath(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    private var autoUpdateBinding: Binding<Bool> {
        Binding(
            get: { model.autoUpdateEnabled },
            set: { model.setAutoUpdateEnabled($0) }
        )
    }

    private var updateStatusSummary: String {
        var parts: [String] = []
        if let latest = model.latestKnownVersion {
            parts.append("latest Roblox \(latest)")
        }
        if let checked = model.lastUpdateCheck {
            parts.append("checked \(checked.formatted(date: .omitted, time: .shortened))")
        }
        if model.updateCheckError != nil {
            parts.append(model.autoUpdateEnabled ? "official server unreachable, will retry" : "last check failed")
        }
        if parts.isEmpty {
            return model.autoUpdateEnabled
                ? "Not checked yet"
                : "No automatic checks — use Check for updates anytime"
        }
        return parts.joined(separator: " · ")
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { model.errorMessage != nil && editorTarget == nil },
            set: { presented in
                if !presented { model.dismissError() }
            }
        )
    }

    private func openAddSheet() {
        let rows = model.snapshot.rows
        let nextNumber = (rows.map(\.number).max() ?? 1) + 1
        editorTarget = .add(nextNumber: nextNumber)
    }
}

private enum BrandIcon {
    static let github = load("github-template")

    private static func load(_ name: String) -> NSImage? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "png"),
              let image = NSImage(contentsOf: url) else {
            return nil
        }
        image.isTemplate = true
        image.size = NSSize(width: 14, height: 14)
        return image
    }
}

struct BrandIconLink: View {
    let url: URL
    let image: NSImage?
    let fallbackSystemName: String
    let label: String
    @SwiftUI.State private var isHovered = false

    var body: some View {
        Link(destination: url) {
            Group {
                if let image {
                    Image(nsImage: image)
                        .renderingMode(.template)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                } else {
                    Image(systemName: fallbackSystemName)
                        .font(.system(size: 11, weight: .semibold))
                }
            }
            .frame(width: 14, height: 14)
            .foregroundColor(isHovered ? Palette.textPrimary : Palette.textMuted)
            .frame(width: 24, height: 24)
            .background(
                Circle()
                    .fill(isHovered ? Palette.surface2 : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.14), value: isHovered)
        .help(label)
        .accessibilityLabel(label)
    }
}

struct ToastView: View {
    let message: String

    var body: some View {
        Text(message)
            .font(.system(size: 12, weight: .medium))
            .foregroundColor(Palette.accentText)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Palette.accentFill)
            )
            .shadow(color: .black.opacity(0.35), radius: 12, y: 4)
    }
}
