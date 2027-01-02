import SwiftUI
import NekoRobloxInstancesCore

struct InstanceRowView: View {
    let row: InstanceRow
    let isBusy: Bool
    let isWorking: Bool
    let activeOperation: String?
    let isDropTarget: Bool
    let onEdit: () -> Void
    let onRebuild: () -> Void
    let onLaunch: () -> Void

    @SwiftUI.State private var hoveringHandle = false

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            dragHandle

            NumberBadge(number: row.number)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(row.name)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(Palette.textPrimary)
                        .lineLimit(1)
                    if row.isOfficial {
                        Text("OFFICIAL")
                            .font(.system(size: 9, weight: .bold))
                            .tracking(0.6)
                            .foregroundColor(Palette.textMuted)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Palette.surface2))
                    }
                }

                Text(row.account.isEmpty ? "No account label" : row.account)
                    .font(.system(size: 12))
                    .foregroundColor(row.account.isEmpty ? Palette.textFaint : Palette.textMuted)
                    .lineLimit(1)

                Text(row.bundleIdentifier)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(Palette.textFaint)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)

                if !row.notes.isEmpty {
                    Text(row.notes)
                        .font(.system(size: 11))
                        .foregroundColor(Palette.textMuted)
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 8)

            if row.isRunning && !isWorking {
                RunningBadge()
            }

            StatusBadge(
                state: row.status,
                workingLabel: isWorking ? (activeOperation ?? "Working") : nil
            )

            HStack(spacing: 6) {
                Button("Edit", action: onEdit)
                    .buttonStyle(SecondaryButtonStyle(compact: true))
                    .disabled(isBusy)

                Button("Rebuild", action: onRebuild)
                    .buttonStyle(SecondaryButtonStyle(compact: true))
                    .disabled(isBusy || row.isOfficial)
                    .help(row.isOfficial
                          ? "Instance 1 is the official Roblox app; there is no copy to rebuild."
                          : "Remove and rebuild this copy from the newest Roblox source.")

                Button("Launch", action: onLaunch)
                    .buttonStyle(PrimaryButtonStyle(compact: true))
                    .disabled(isBusy)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 14)
        .background(isDropTarget ? Palette.surface2.opacity(0.85) : Color.clear)
        .overlay(alignment: .leading) {
            if isDropTarget {
                Rectangle()
                    .fill(Palette.accentFill)
                    .frame(width: 2)
            }
        }
        .opacity(isBusy && !isWorking ? 0.55 : 1)
        .contentShape(Rectangle())
        .animation(.easeOut(duration: 0.16), value: isDropTarget)
        .animation(.easeOut(duration: 0.16), value: isBusy)
        .animation(.easeOut(duration: 0.18), value: isWorking)
        .animation(.easeOut(duration: 0.22), value: row.status)
    }

    private var dragHandle: some View {
        Image(systemName: "line.3.horizontal")
            .font(.system(size: 11, weight: .semibold))
            .foregroundColor(hoveringHandle ? Palette.textSecondary : Palette.textFaint)
            .frame(width: 16, height: 34)
            .contentShape(Rectangle())
            .onHover { hoveringHandle = $0 }
            .animation(.easeOut(duration: 0.12), value: hoveringHandle)
            .draggable(String(row.number)) {
                HStack(spacing: 8) {
                    Text("\(row.number)")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundColor(Palette.textMuted)
                    Text(row.name)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Palette.textPrimary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Palette.surface2)
                )
            }
            .help("Drag to reorder")
            .accessibilityLabel("Reorder \(row.name)")
    }
}
