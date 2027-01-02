import SwiftUI
import NekoRobloxInstancesCore

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        let red = Double((hex >> 16) & 0xFF) / 255
        let green = Double((hex >> 8) & 0xFF) / 255
        let blue = Double(hex & 0xFF) / 255
        self.init(.sRGB, red: red, green: green, blue: blue, opacity: opacity)
    }
}

/// Pure-black OLED palette: true #000000 background with neutral near-black
/// boxes, no outlines anywhere, and colored fill only on status/action pills.
enum Palette {
    static let background = Color(hex: 0x000000)
    static let surface = Color(hex: 0x0B0B0B)
    static let surface2 = Color(hex: 0x161616)
    static let hoverSurface = Color(hex: 0x212121)
    static let sheet = Color(hex: 0x090909)
    static let field = Color(hex: 0x101010)
    static let fieldFocus = Color(hex: 0x1D1D1D)
    static let textPrimary = Color(hex: 0xF5F5F5)
    static let textSecondary = Color(hex: 0xC9C9C9)
    static let textMuted = Color(hex: 0x949494)
    static let textFaint = Color(hex: 0x6B6B6B)
    static let accentFill = Color(hex: 0xF2F2F2)
    static let accentText = Color(hex: 0x0A0A0A)
    static let green = Color(hex: 0x8BD5A9)
    static let amber = Color(hex: 0xE6B566)
    static let red = Color(hex: 0xF08A8A)
    static let blue = Color(hex: 0x8FB8F5)

    // Deep, saturated fills with darker same-hue ink for the colored boxes.
    static let readyBox = Color(hex: 0x72C593)
    static let readyInk = Color(hex: 0x063B24)
    static let runningBox = Color(hex: 0x78A8F4)
    static let runningInk = Color(hex: 0x0B2B63)
    static let stopBox = Color(hex: 0xEF7B7B)
    static let stopBoxHover = Color(hex: 0xE36A6A)
    static let stopInk = Color(hex: 0x4A0A12)
    static let staleBox = Color(hex: 0xE3A552)
    static let staleInk = Color(hex: 0x4D2B00)
}

extension InstanceRunState {
    var label: String {
        switch self {
        case .ready: return "ready"
        case .stale: return "stale"
        case .missing: return "missing"
        }
    }

    var tint: Color {
        switch self {
        case .ready: return Palette.green
        case .stale: return Palette.amber
        case .missing: return Palette.red
        }
    }

    var badgeFill: Color {
        switch self {
        case .ready: return Palette.readyBox
        case .stale: return Palette.staleBox
        case .missing: return Palette.stopBox
        }
    }

    var badgeInk: Color {
        switch self {
        case .ready: return Palette.readyInk
        case .stale: return Palette.staleInk
        case .missing: return Palette.stopInk
        }
    }
}
