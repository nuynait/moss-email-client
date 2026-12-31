import SwiftUI

/// Style C (Terminal) palette and type, taken from the approved designs (DESIGN.md §19).
enum Theme {
    static let background = Color(hex: 0x0A0B09)
    static let bar = Color(hex: 0x15160F)
    static let panel = Color(hex: 0x0F100C)
    static let panelRaised = Color(hex: 0x1F2015)
    static let border = Color(hex: 0x2B2C24)
    static let rowBorder = Color(hex: 0x1A1B15)
    static let separator = Color(hex: 0x3A3B33)

    static let text = Color(hex: 0xD8D4C4)
    static let bright = Color(hex: 0xF2EEDC)
    static let dim = Color(hex: 0xA9A592)
    static let dimmer = Color(hex: 0x8F8B78)
    static let faint = Color(hex: 0x6F6C5D)
    static let keycap = Color(hex: 0xC9C4AE)

    static let amber = Color(hex: 0xFFB547)
    static let amberLight = Color(hex: 0xFFD08A)
    static let green = Color(hex: 0x9BD36A)
    static let red = Color(hex: 0xFF7A6E)
    static let redSoft = Color(hex: 0xE0887E)
    static let redBanner = Color(hex: 0x3A1512)
    static let redBackground = Color(hex: 0x120C0A)
    static let blue = Color(hex: 0x9CC7EE)
    /// Tracking status colours shared with the menu bar icon (DESIGN.md §26): new response, needs a reply.
    static let yellow = Color(hex: 0xF5D547)
    static let orange = Color(hex: 0xFF9548)
    /// Agent-written text (message summaries, DESIGN.md §34): violet, so it never reads as the email itself.
    static let ai = Color(hex: 0xB4A0F8)
    static let aiText = Color(hex: 0xDCD3FB)
    static let aiBackground = Color(hex: 0x14112A)
    static let aiBorder = Color(hex: 0x3F3473)

    enum Weight { case regular, medium, semibold, italic }

    /// IBM Plex Mono, bundled (Resources/Fonts, ATSApplicationFontsPath).
    static func mono(_ size: CGFloat, _ weight: Weight = .regular) -> Font {
        switch weight {
        case .regular: return .custom("IBMPlexMono", size: size)
        case .medium: return .custom("IBMPlexMono-Medm", size: size)
        case .semibold: return .custom("IBMPlexMono-SmBld", size: size)
        case .italic: return .custom("IBMPlexMono-Italic", size: size)
        }
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

/// A key shown as a light keycap, as on every board (`.k`).
struct KeyCap: View {
    let key: String
    init(_ key: String) { self.key = key }

    var body: some View {
        Text(key)
            .font(Theme.mono(12, .semibold))
            .foregroundStyle(Theme.background)
            .padding(.horizontal, 5)
            .background(Theme.keycap)
    }
}

/// A key with its label, as in the bottom bar.
struct KeyHint: View {
    let keys: [String]
    let label: String
    init(_ keys: String..., label: String) { self.keys = keys; self.label = label }
    init(keys: [String], label: String) { self.keys = keys; self.label = label }

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 3) { ForEach(keys, id: \.self) { KeyCap($0) } }
            Text(label).font(Theme.mono(12.5)).foregroundStyle(Theme.dim)
        }
    }
}

/// The mode badge at the left of the bottom bar (INBOX, PAUSED, SETTINGS, HELP …).
struct ModeBadge: View {
    let mode: String
    var color: Color = Theme.amber

    var body: some View {
        Text(mode)
            .font(Theme.mono(12, .semibold))
            .foregroundStyle(Theme.background)
            .padding(.horizontal, 8)
            .padding(.vertical, 1)
            .background(color)
    }
}

/// Small uppercase section header (`.sh` on the boards).
struct SectionHeader: View {
    let title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title.uppercased())
            .font(Theme.mono(11.5, .semibold))
            .tracking(1.1)
            .foregroundStyle(Theme.dimmer)
    }
}
