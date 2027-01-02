import SwiftUI
import AppKit
import NekoRobloxInstancesCore

// MARK: - Window chrome

/// Blends the host window's titlebar into the pure-black background.
struct WindowThemeConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { apply(to: view.window) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { apply(to: nsView.window) }
    }

    private func apply(to window: NSWindow?) {
        guard let window else { return }
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = .black
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.styleMask.insert(.fullSizeContentView)
    }
}

/// Invisible AppKit view that lets the user drag the window from a custom area.
/// Kept separate from `isMovableByWindowBackground` so SwiftUI drag-and-drop
/// handles inside the window are never hijacked by window dragging.
struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }

    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ nsView: DragView, context: Context) {}
}

// MARK: - Button styles

enum ButtonKind {
    case primary
    case secondary
    case quiet
    case danger
}

private struct ButtonChrome<Label: View>: View {
    @Environment(\.isEnabled) private var isEnabled
    @SwiftUI.State private var hovering = false

    let label: Label
    let isPressed: Bool
    let kind: ButtonKind
    let compact: Bool

    private var foreground: Color {
        switch kind {
        case .primary: return Palette.accentText
        case .secondary: return Palette.textPrimary
        case .quiet: return hover() ? Palette.textPrimary : Palette.textMuted
        case .danger: return Palette.stopInk
        }
    }

    private var background: Color {
        switch kind {
        case .primary:
            return Palette.accentFill.opacity(isPressed ? 0.82 : 1)
        case .secondary:
            return hovering ? Palette.hoverSurface : Palette.surface2
        case .quiet:
            return hovering ? Palette.surface2.opacity(0.7) : .clear
        case .danger:
            // Solid colored fill box for Stop all — no outline.
            return hovering ? Palette.stopBoxHover : Palette.stopBox
        }
    }

    private var fontWeight: Font.Weight {
        switch kind {
        case .primary: return .semibold
        case .danger: return .bold
        case .secondary, .quiet: return .medium
        }
    }

    private func hover() -> Bool { hovering }

    var body: some View {
        label
            .font(.system(size: compact ? 12 : 13, weight: fontWeight))
            .foregroundColor(foreground)
            .lineLimit(1)
            .padding(.horizontal, compact ? 10 : 13)
            .padding(.vertical, compact ? 6 : 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(background)
            )
            .opacity(isEnabled ? (isPressed ? 0.72 : 1) : 0.38)
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
            .animation(.easeOut(duration: 0.1), value: isPressed)
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    var compact = false
    func makeBody(configuration: Configuration) -> some View {
        ButtonChrome(label: configuration.label, isPressed: configuration.isPressed, kind: .primary, compact: compact)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    var compact = false
    func makeBody(configuration: Configuration) -> some View {
        ButtonChrome(label: configuration.label, isPressed: configuration.isPressed, kind: .secondary, compact: compact)
    }
}

struct QuietButtonStyle: ButtonStyle {
    var compact = false
    func makeBody(configuration: Configuration) -> some View {
        ButtonChrome(label: configuration.label, isPressed: configuration.isPressed, kind: .quiet, compact: compact)
    }
}

struct DangerButtonStyle: ButtonStyle {
    var compact = false
    func makeBody(configuration: Configuration) -> some View {
        ButtonChrome(label: configuration.label, isPressed: configuration.isPressed, kind: .danger, compact: compact)
    }
}

// MARK: - Small building blocks

struct NumberBadge: View {
    let number: Int

    var body: some View {
        Text("\(number)")
            .font(.system(size: 12, weight: .semibold, design: .rounded))
            .foregroundColor(Palette.textSecondary)
            .frame(width: 32, height: 32)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Palette.surface2)
            )
    }
}

struct StatusBadge: View {
    let state: InstanceRunState
    var workingLabel: String? = nil

    var body: some View {
        let fill = workingLabel != nil ? Palette.runningBox : state.badgeFill
        let ink = workingLabel != nil ? Palette.runningInk : state.badgeInk
        HStack(spacing: 6) {
            if let workingLabel {
                ProgressView()
                    .controlSize(.mini)
                    .tint(ink)
                Text(workingLabel.uppercased())
                    .foregroundColor(ink)
            } else {
                Circle()
                    .fill(ink.opacity(0.75))
                    .frame(width: 6, height: 6)
                Text(state.label.uppercased())
                    .foregroundColor(ink)
            }
        }
        .font(.system(size: 10, weight: .heavy))
        .tracking(0.6)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            Capsule(style: .continuous)
                .fill(fill)
        )
        .fixedSize()
    }
}

struct RunningBadge: View {
    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(Palette.runningInk.opacity(0.75))
                .frame(width: 6, height: 6)
            Text("RUNNING")
                .foregroundColor(Palette.runningInk)
        }
        .font(.system(size: 10, weight: .heavy))
        .tracking(0.6)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            Capsule(style: .continuous)
                .fill(Palette.runningBox)
        )
        .fixedSize()
        .help("This instance is running. Pending updates are applied after it closes.")
    }
}

struct SectionLabel: View {
    let title: String

    var body: some View {
        Text(title.uppercased())
            .font(.system(size: 11, weight: .semibold))
            .tracking(1.0)
            .foregroundColor(Palette.textMuted)
    }
}

/// Dark input field matching the OLED theme.
struct DarkTextField: View {
    let placeholder: String
    @Binding var text: String
    var axis: Axis = .horizontal
    var lineLimit: ClosedRange<Int> = 1...1
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField(placeholder, text: $text, axis: axis)
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .foregroundColor(Palette.textPrimary)
            .lineLimit(lineLimit)
            .focused($isFocused)
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isFocused ? Palette.fieldFocus : Palette.field)
            )
            .animation(.easeOut(duration: 0.12), value: isFocused)
    }
}
