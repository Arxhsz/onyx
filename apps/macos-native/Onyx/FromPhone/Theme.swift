// Copied from the iPhone app by sync_ios.py. Change it there, not here.
// Colors used by the app and by its Live Activity.
import SwiftUI

extension Color {
    init(hex: UInt32) {
        self.init(red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
    }
    static let panel = Color(hex: 0x0D0D0D), raised = Color(hex: 0x1C1C1E), line = Color(hex: 0x2A2A2C), warn = Color(hex: 0xFF5C4D)
}

/// Black stays; the accent changes. Red is kept for Full PC access.
enum Theme: String, CaseIterable, Identifiable {
    case mono, blue, green, purple, amber, pink
    var id: String { rawValue }
    var accent: Color {
        switch self {
        case .mono: Color(hex: 0xF4F4F4)
        case .blue: Color(hex: 0x3B9DFF)
        case .green: Color(hex: 0x35D07F)
        case .purple: Color(hex: 0xA78BFA)
        case .amber: Color(hex: 0xF5B83D)
        case .pink: Color(hex: 0xF783C6)
        }
    }
    var bubble: Color {
        switch self {
        case .mono: .raised
        case .blue: Color(hex: 0x0F2A47)
        case .green: Color(hex: 0x0F3322)
        case .purple: Color(hex: 0x261B47)
        case .amber: Color(hex: 0x3A2A0A)
        case .pink: Color(hex: 0x3F1730)
        }
    }
}

/// Lines stay readable on a wide window: the middle holds them, however wide it is.
extension View { func column(_ most: CGFloat = 780) -> some View { frame(maxWidth: most).frame(maxWidth: .infinity) } }

extension EnvironmentValues { @Entry var theme = Theme.mono }
