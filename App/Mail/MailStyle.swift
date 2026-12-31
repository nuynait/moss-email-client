import AppKit
import MossMailCore
import SwiftUI

// The Mail look's palette, type and shared controls (DESIGN.md §41). Neutral grey surfaces, an indigo accent for
// actions and selection, pink for anything an agent wrote. Every colour has a light and a dark value and follows the
// window's appearance, so switching Light / Dark / Automatic redraws nothing by hand.

extension NSColor {
    convenience init(rgb: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255,
                  blue: CGFloat(rgb & 0xFF) / 255, alpha: alpha)
    }

    /// A colour with a light and a dark value, resolved by the appearance it is drawn in.
    static func dynamic(_ light: UInt32, _ dark: UInt32, alpha: CGFloat = 1, darkAlpha: CGFloat? = nil) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(rgb: dark, alpha: darkAlpha ?? alpha) : NSColor(rgb: light, alpha: alpha)
        }
    }
}

enum MS {
    private static func c(_ light: UInt32, _ dark: UInt32) -> Color { Color(nsColor: .dynamic(light, dark)) }

    // Surfaces
    static let bg = c(0xFFFFFF, 0x191919)
    static let listBg = c(0xFCFCFC, 0x111111)
    static let titleBg = c(0xF9F9F9, 0x161616)
    static let card = c(0xF9F9F9, 0x202020)
    static let subtle = c(0xF0F0F0, 0x222222)
    static let hover = c(0xF4F4F4, 0x232323)
    static let popBg = c(0xFFFFFF, 0x242424)
    static let field = c(0xFFFFFF, 0x141414)
    static let code = c(0xF6F6F6, 0x141414)
    static let tabOn = c(0xFFFFFF, 0x3A3A3A)
    static let line = c(0xE8E8E8, 0x2A2A2A)
    static let line2 = c(0xE0E0E0, 0x313131)
    static let line3 = c(0xCECECE, 0x484848)

    // Text
    static let ink = c(0x202020, 0xEEEEEE)
    static let ink2 = c(0x3A3A3A, 0xD0D0D0)
    static let ink3 = c(0x4F4F4F, 0xB4B4B4)
    static let muted = c(0x646464, 0x9A9A9A)
    static let faint = c(0xA0A0A0, 0x6E6E6E)

    // Accent: buttons, links, selection
    static let btn = c(0x3E63DD, 0x3E63DD)
    static let btnHi = c(0x3358D4, 0x4A6FE5)
    static let accent = c(0x3A5BC7, 0x9EB1FF)
    static let selBg = c(0xEDF2FE, 0x182449)
    static let selLine = c(0xC1D0FF, 0x3A4F97)
    /// The side of the split without the keys (the list while a thread is open, the thread while the list has them).
    static let dimmed: Double = 0.6
    /// The "Waiting for a reply" chip: a step darker than the selection, so it shows on a selected row too.
    /// "Waiting for a reply": a quiet solid grey (user 2026-12-23), told apart from Cancelled's outlined grey.
    static let waitBg = c(0xEAEAEA, 0x303030)

    // Agent-written text
    static let ai = c(0xC2298A, 0xFF8DCC)
    static let aiBg = c(0xFEE9F5, 0x37172F)

    // States
    static let ok = c(0x2A7E3B, 0x71D083)
    static let okBg = c(0xE9F6E9, 0x1B2A1E)
    static let dot = c(0x46A758, 0x46A758)
    static let warn = c(0x975800, 0xFFCA16)
    static let warnBg = c(0xFFF7C2, 0x302008)
    static let danger = c(0xCE2C31, 0xFF9592)
    static let dangerBg = c(0xFEEBEC, 0x3B1219)
    static let dangerBtn = c(0xCE2C31, 0x8E2A31)
    static let orange = c(0xA84000, 0xFF9A4D)
    static let orangeBg = c(0xFFEFD6, 0x331E0B)
    /// Found words: pale yellow, and orange for the one the person is at.
    static let mark = c(0xFFF0A3, 0x4A3D00)
    static let markText = c(0x202020, 0xFFE680)
    static let markNow = c(0xFF9F1C, 0xFFA32B)
    static let markNowText = c(0x1A1300, 0x1A1300)

    static let scrim = Color(nsColor: .dynamic(0x141414, 0x000000, alpha: 0.28, darkAlpha: 0.55))
    static let shadow = Color(nsColor: .dynamic(0x000000, 0x000000, alpha: 0.16, darkAlpha: 0.6))

    /// Avatar pairs (background, letters): blue, green, orange, violet, pink.
    static let avatars: [(Color, Color)] = [
        (c(0xE6F4FE, 0x0D2847), c(0x0B65B5, 0x70B8FF)),
        (c(0xE9F6E9, 0x1B2A1E), c(0x246B34, 0x71D083)),
        (c(0xFFEFD6, 0x331E0B), c(0xA84000, 0xFF9A4D)),
        (c(0xF4F0FE, 0x291F43), c(0x5A46AD, 0xBAA7FF)),
        (c(0xFEE9F5, 0x37172F), c(0xA8207A, 0xFF8DCC)),
    ]

    // Type: the Mac's own font.
    static func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight) }
    static let body = font(13)
    static let small = font(12)
    static let tiny = font(11, .semibold)
    static let title = font(17, .bold)
    static let headline = font(24, .bold)
    static func mono(_ size: CGFloat = 12) -> Font { .system(size: size, design: .monospaced) }

    /// The one curve the Mail look moves with: quick, no bounce.
    static let spring = Animation.spring(response: 0.32, dampingFraction: 0.86)
    static let quick = Animation.easeOut(duration: 0.14)
}

// MARK: buttons

enum MSButtonKind { case normal, primary, danger, ghost, link, soft }

/// Buttons in the Mail look: a light bordered button, an indigo primary, a red danger, and borderless ones.
struct MSButtonStyle: ButtonStyle {
    var kind: MSButtonKind = .normal
    var small = false
    var pill = false

    func makeBody(configuration: Configuration) -> some View {
        MSButtonBody(configuration: configuration, kind: kind, small: small, pill: pill)
    }
}

private struct MSButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let kind: MSButtonKind
    let small: Bool
    let pill: Bool
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: pill ? 999 : (small ? 7 : 9), style: .continuous)
        configuration.label
            .font(MS.font(small ? 12 : 13, .medium))
            .lineLimit(1)
            .foregroundStyle(fg)
            .padding(.horizontal, small ? 9 : 13)
            .frame(height: small ? 26 : 30)
            .background(shape.fill(bg))
            .overlay(shape.strokeBorder(border, lineWidth: 1))
            .shadow(color: kind == .primary ? Color(nsColor: NSColor(rgb: 0x3E63DD, alpha: 0.3)) : .clear, radius: 1.5, y: 1)
            .contentShape(shape)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(enabled ? 1 : 0.45)
            .animation(MS.quick, value: configuration.isPressed)
            .animation(MS.quick, value: hovering)
            .onHover { hovering = $0 }
    }

    private var fg: Color {
        switch kind {
        case .primary, .danger: return .white
        case .link, .soft: return MS.accent
        case .ghost: return MS.ink2
        case .normal: return MS.ink2
        }
    }

    private var bg: Color {
        let pressed = configuration.isPressed
        switch kind {
        case .primary: return pressed || hovering ? MS.btnHi : MS.btn
        case .danger: return MS.dangerBtn.opacity(pressed ? 0.85 : 1)
        case .soft: return hovering ? MS.selLine.opacity(0.6) : MS.selBg
        case .ghost, .link: return hovering ? MS.hover : .clear
        case .normal: return pressed ? MS.subtle : (hovering ? MS.hover : MS.bg)
        }
    }

    private var border: Color {
        switch kind {
        case .normal: return MS.line2
        case .primary: return MS.btn
        case .danger: return MS.dangerBtn
        default: return .clear
        }
    }
}

/// A button with an SF Symbol and a label. `help` is the tooltip; put the key in it ("Archive (e)").
struct MButton: View {
    let title: String
    var icon: String?
    var kind: MSButtonKind = .normal
    var small = true
    var help: String?
    /// The key that does the same, shown faintly after the title ("↩", "⇧↩").
    var key: String?
    /// What the log calls it, for a title that isn't the app's own words.
    var logName: String?
    let action: () -> Void

    init(_ title: String, icon: String? = nil, kind: MSButtonKind = .normal, small: Bool = true, help: String? = nil,
         key: String? = nil, logName: String? = nil, action: @escaping () -> Void) {
        self.logName = logName
        self.title = title
        self.icon = icon
        self.kind = kind
        self.small = small
        self.help = help
        self.key = key
        self.action = action
    }

    var body: some View {
        Button { ActivityLog.click(logName ?? (title.isEmpty ? help ?? "button" : title)); action() } label: {
            HStack(spacing: 6) {
                if let icon { Image(systemName: icon).font(MS.font(small ? 11.5 : 12.5, .medium)) }
                if !title.isEmpty { Text(title) }
                if let key { Text(key).font(MS.font(small ? 10.5 : 11.5, .medium)).opacity(0.65) }
            }
        }
        .buttonStyle(MSButtonStyle(kind: kind, small: small))
        .fixedSize()
        .help(help ?? title)
    }
}

/// A square button with only an icon.
struct IconButton: View {
    let icon: String
    let help: String
    var size: CGFloat = 28
    var on = false
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button { ActivityLog.click(help); action() } label: {
            Image(systemName: icon)
                .font(MS.font(13, .medium))
                .foregroundStyle(on ? MS.accent : MS.ink3)
                .frame(width: size, height: size)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(on ? MS.selBg : (hovering ? MS.hover : .clear)))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(on ? MS.selLine : .clear, lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .onHover { hovering = $0 }
        .animation(MS.quick, value: hovering)
    }
}

// MARK: chips and tags

/// A rounded status chip: "Needs a reply", "Waiting for a reply" …
struct Chip: View {
    let text: String
    let fg: Color
    var bg: Color?
    var icon: String?
    /// Text from mail (a subject): ends in "…" when the row is too narrow, the whole text on hover. Off: the chip
    /// keeps its size (short fixed labels).
    var shrinks = false

    var body: some View {
        HStack(spacing: 4) {
            if let icon { Image(systemName: icon).font(MS.font(9.5, .bold)) }
            Text(text).truncationMode(.tail)
        }
        .font(MS.font(11, .semibold))
        .foregroundStyle(fg)
        .lineLimit(1)
        .fixedSize(horizontal: !shrinks, vertical: true)
        .padding(.horizontal, 8).padding(.vertical, 2)
        .background(Capsule().fill(bg ?? .clear))
        .overlay { if bg == nil { Capsule().strokeBorder(MS.line3, lineWidth: 1) } }
        .help(shrinks ? text : "")
    }
}

/// Words and colours for a tracking status in the Mail look.
enum MailStatus {
    static func label(_ s: TrackStatus) -> String {
        switch s {
        case .waiting: return "Waiting for a reply"
        case .followUp: return "No reply · follow up"
        case .newResponse: return "New response"
        case .replyOwed: return "Needs a reply"
        case .done: return "Done"
        case .cancelled: return "Cancelled"
        }
    }

    static func colors(_ s: TrackStatus) -> (fg: Color, bg: Color?) {
        switch s {
        case .waiting: return (MS.ink3, MS.waitBg)
        case .followUp: return (MS.danger, MS.dangerBg)
        case .newResponse: return (MS.orange, MS.orangeBg)
        case .replyOwed: return (MS.warn, MS.warnBg)
        case .done: return (MS.ok, MS.okBg)
        case .cancelled: return (MS.muted, nil)
        }
    }

    static func icon(_ s: TrackStatus) -> String {
        switch s {
        case .waiting: return "hourglass"
        case .followUp: return "exclamationmark.circle"
        case .newResponse: return "envelope.badge"
        case .replyOwed: return "arrowshape.turn.up.left"
        case .done: return "checkmark.circle"
        case .cancelled: return "xmark.circle"
        }
    }

    /// The order the Tracked tab's status groups come in: what needs you first.
    static let order: [TrackStatus] = [.newResponse, .replyOwed, .followUp, .waiting, .done, .cancelled]
}

struct StatusChip: View {
    let status: TrackStatus
    var label: String?

    var body: some View {
        let c = MailStatus.colors(status)
        Chip(text: label ?? MailStatus.label(status), fg: c.fg, bg: c.bg)
    }
}

/// A small upper-case tag ("REPLY", "AGENT · CLAUDE").
struct MTag: View {
    let text: String
    var fg: Color = MS.muted
    var bg: Color = MS.subtle

    var body: some View {
        Text(text.uppercased())
            .font(MS.font(10, .bold)).kerning(0.3)
            .foregroundStyle(fg)
            .lineLimit(1).fixedSize()
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(bg))
    }
}

/// Whether the open thread's text can be selected now (DESIGN.md §23.8): while the thread has the keys or the
/// pointer is over it. Selectable text costs more to draw, and the thread beside the list is drawn again on every
/// j/k move; a person who wants to select points at the text first. On everywhere else.
private struct MailSelectableKey: EnvironmentKey { static let defaultValue = true }

extension EnvironmentValues {
    var mailSelectable: Bool {
        get { self[MailSelectableKey.self] }
        set { self[MailSelectableKey.self] = newValue }
    }
}

/// `.textSelection(.enabled)` when `mailSelectable` says the text can be selected now.
struct MailSelectableText: ViewModifier {
    @Environment(\.mailSelectable) private var on

    @ViewBuilder func body(content: Content) -> some View {
        if on { content.textSelection(.enabled) } else { content }
    }
}

extension View {
    func mailSelectable() -> some View { modifier(MailSelectableText()) }
}

/// A key cap for tooltips, menus and the help sheet.
struct Kbd: View {
    let key: String
    init(_ key: String) { self.key = key }

    var body: some View {
        Text(key)
            .font(MS.font(11, .semibold))
            .foregroundStyle(MS.ink3)
            .lineLimit(1).fixedSize()
            .padding(.horizontal, 6).frame(minWidth: 20, minHeight: 19)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(MS.bg))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(MS.line2, lineWidth: 1))
            .overlay(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 5, style: .continuous).fill(MS.line2).frame(height: 1).padding(.horizontal, 2)
            }
    }
}

/// "NEEDS A REPLY · 3" above a group of rows.
struct MSectionLabel: View {
    let text: String
    var count: Int?

    var body: some View {
        HStack(spacing: 4) {
            Text(text.uppercased())
            if let count { Text("· \(count)") }
        }
        .font(MS.font(11, .semibold)).kerning(0.4)
        .foregroundStyle(MS.muted)
        .padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: avatar

/// Initials in a soft colour picked from the address, so a person keeps one colour everywhere.
struct Avatar: View {
    let name: String
    var email: String = ""
    var size: CGFloat = 34

    var body: some View {
        let pair = MS.avatars[Self.slot(email.isEmpty ? name : email)]
        Text(Self.initials(name))
            .font(MS.font(max(10, size * 0.34), .semibold))
            .foregroundStyle(pair.1)
            .frame(width: size, height: size)
            .background(Circle().fill(pair.0))
    }

    static func slot(_ key: String) -> Int {
        var h: UInt32 = 5381
        for b in key.lowercased().utf8 { h = (h &* 33) &+ UInt32(b) }
        return Int(h % 5)
    }

    static func initials(_ name: String) -> String {
        let cleaned = name.replacingOccurrences(of: "\"", with: "").trimmingCharacters(in: .whitespaces)
        let base = cleaned.contains("@") ? String(cleaned.prefix { $0 != "@" }) : cleaned
        let words = base.split { $0 == " " || $0 == "." || $0 == "_" || $0 == "-" }.filter { $0.first?.isLetter == true }
        let letters = words.prefix(2).compactMap(\.first).map { String($0).uppercased() }
        return letters.isEmpty ? "?" : letters.joined()
    }
}

// MARK: cards and surfaces

extension View {
    /// A soft card: light grey fill, hairline border, rounded 14.
    func msCard(padding: CGFloat = 16, radius: CGFloat = 14, fill: Color = MS.card) -> some View {
        self.padding(padding)
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(fill))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(MS.line, lineWidth: 1))
    }

    /// A floating panel: popover background, shadow and a hairline.
    /// A row's scroll id with room above it for a pinned action bar: a row scrolled to the top (a message opened
    /// by a click, j / k, zt) shows below the bar instead of under it.
    func idBelowPinnedBar<ID: Hashable>(_ id: ID) -> some View {
        padding(.top, 50).id(id).padding(.top, -50)
    }

    func msFloating(radius: CGFloat = 14) -> some View {
        // The shadow is the panel's own: on the whole view, every field and button in it would cast one too.
        self.background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(MS.popBg)
            .shadow(color: MS.shadow, radius: 28, y: 14)
            .shadow(color: MS.shadow.opacity(0.4), radius: 4, y: 2))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(MS.line2, lineWidth: 1))
    }
}

/// A dimmed backdrop with a centred panel: sheets and dialogs. A click outside calls `dismiss`.
struct MSSheet<Content: View>: View {
    var width: CGFloat = 520
    var alignTop = false
    var dismiss: (() -> Void)?
    @ViewBuilder let content: () -> Content

    var body: some View {
        ZStack(alignment: alignTop ? .top : .center) {
            MS.scrim.ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { dismiss?() }
            content()
                .frame(width: width)
                .msFloating(radius: 16)
                .padding(.top, alignTop ? 90 : 0)
                .transition(.scale(scale: 0.97).combined(with: .opacity))
        }
        .transition(.opacity)
    }
}

/// A segmented control in the tab-bar style: grey track, white raised selection that slides.
struct MSSegmented<T: Hashable>: View {
    let options: [(T, String)]
    @Binding var selection: T
    var small = true
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.0) { value, label in
                let on = value == selection
                Text(label)
                    .font(MS.font(small ? 12 : 13, on ? .semibold : .medium))
                    .foregroundStyle(on ? MS.ink : MS.ink3)
                    .padding(.horizontal, small ? 10 : 12).frame(height: small ? 22 : 26)
                    .background {
                        if on {
                            RoundedRectangle(cornerRadius: 7, style: .continuous).fill(MS.tabOn)
                                .shadow(color: .black.opacity(0.1), radius: 1, y: 1)
                                .matchedGeometryEffect(id: "seg", in: ns)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { withAnimation(MS.spring) { selection = value } }
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(MS.subtle))
    }
}

/// A one-line text field in the Mail look.
struct MSField: View {
    let placeholder: String
    @Binding var text: String
    var icon: String?
    var mono = false

    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 7) {
            if let icon { Image(systemName: icon).font(MS.font(12)).foregroundStyle(MS.muted) }
            TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(MS.faint))
                .textFieldStyle(.plain)
                .font(mono ? MS.mono(12) : MS.body)
                .focused($focused)
        }
        .padding(.horizontal, 10).frame(height: 30)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(MS.field))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(focused ? MS.btn : MS.line2, lineWidth: 1))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(MS.selBg, lineWidth: focused ? 3 : 0).padding(-3))
        .animation(MS.quick, value: focused)
    }
}

// MARK: agent text

/// While an agent writes a summary: pink text and a soft light that runs along a short track. It moves only while a
/// summary is being written.
struct MSWritingLine: View {
    var text = "Writing a summary…"
    var queued = false
    @State private var phase: CGFloat = -1

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "sparkle").font(MS.font(11, .semibold))
            Text(queued ? "Waiting for a free agent…" : text).lineLimit(1)
            GeometryReader { geo in
                Capsule().fill(MS.aiBg)
                    .overlay(alignment: .leading) {
                        Capsule()
                            .fill(LinearGradient(colors: [MS.ai.opacity(0), MS.ai, MS.ai.opacity(0)], startPoint: .leading, endPoint: .trailing))
                            .frame(width: geo.size.width * 0.45)
                            .offset(x: queued ? 0 : phase * geo.size.width)
                            .opacity(queued ? 0.25 : 1)
                    }
                    .clipShape(Capsule())
            }
            .frame(maxWidth: 110).frame(height: 3)
        }
        .foregroundStyle(MS.ai)
        .onAppear {
            guard !queued else { return }
            withAnimation(.easeInOut(duration: 1.3).repeatForever(autoreverses: true)) { phase = 0.55 }
        }
    }
}

// MARK: window chrome

/// An empty area that moves the window when dragged and zooms it on a double click (the custom title bar).
struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize"
                if action == "Minimize" { window?.performMiniaturize(nil) } else if action != "None" { window?.performZoom(nil) }
                return
            }
            window?.performDrag(with: event)
        }
    }
}

/// A small spinning progress ring for "updating…".
struct MSSpinner: View {
    var size: CGFloat = 12
    var body: some View {
        ProgressView().controlSize(.small).scaleEffect(size / 16).frame(width: size, height: size)
    }
}
