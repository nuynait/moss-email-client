import AppKit
import SwiftUI

// The `?` help page's key list and its lookup (DESIGN.md §40). The data is in KeySheetData.swift.

/// One key press: a base key and its modifiers. `text` is only how it is written; equality is the key and
/// the modifiers.
struct KeyStroke: Hashable {
    var key: String
    var cmd = false, opt = false, ctrl = false, shift = false
    var text = ""

    static func == (a: KeyStroke, b: KeyStroke) -> Bool {
        a.key == b.key && a.cmd == b.cmd && a.opt == b.opt && a.ctrl == b.ctrl && a.shift == b.shift
    }
    func hash(into h: inout Hasher) { h.combine(key); h.combine(cmd); h.combine(opt); h.combine(ctrl); h.combine(shift) }

    /// Named keys in a spec: one character each, so a spec splits into strokes without ambiguity.
    static let named: [Character: (key: String, text: String)] = [
        "⎋": ("esc", "esc"), "⇥": ("tab", "tab"), "␣": ("space", "space"), "↩": ("return", "↩"),
        "⌫": ("delete", "⌫"), "⌦": ("fdelete", "⌦"), "←": ("left", "←"), "→": ("right", "→"),
        "↑": ("up", "↑"), "↓": ("down", "↓"),
    ]

    /// The keys of one spec token: modifiers (⌃ ⌥ ⇧ ⌘) then exactly one base key, repeated for a sequence.
    /// An upper-case letter alone is ⇧ and that letter (`G` = `⇧g`); after ⌘ ⌃ or ⌥ it is just the letter (`⌘S`),
    /// so ⇧ there is written (`⌘⇧R`).
    static func sequence(_ token: String) -> [KeyStroke] {
        var out: [KeyStroke] = []
        var s = KeyStroke(key: "")
        var mods = ""
        for c in token {
            switch c {
            case "⌘": s.cmd = true; mods.append(c)
            case "⌥": s.opt = true; mods.append(c)
            case "⌃": s.ctrl = true; mods.append(c)
            case "⇧": s.shift = true; mods.append(c)
            default:
                if let n = named[c] {
                    s.key = n.key
                    s.text = mods + n.text
                } else if c.isLetter, c.isUppercase, !s.cmd, !s.ctrl, !s.opt {
                    s.key = c.lowercased()
                    s.shift = true
                    s.text = mods + String(c)
                } else {
                    s.key = c.isLetter ? c.lowercased() : String(c)
                    s.text = mods + String(c)
                }
                out.append(s)
                s = KeyStroke(key: "")
                mods = ""
            }
        }
        return out
    }

    /// The stroke of a key-down event, or nil for a bare modifier.
    init?(event e: NSEvent) {
        let f = e.modifierFlags
        cmd = f.contains(.command); opt = f.contains(.option); ctrl = f.contains(.control)
        let named: [UInt16: (String, String)] = [
            53: ("esc", "esc"), 48: ("tab", "tab"), 49: ("space", "space"), 36: ("return", "↩"), 76: ("return", "↩"),
            51: ("delete", "⌫"), 117: ("fdelete", "⌦"), 123: ("left", "←"), 124: ("right", "→"),
            125: ("down", "↓"), 126: ("up", "↑"),
        ]
        var base: String
        if let n = named[e.keyCode] {
            key = n.0; base = n.1
            shift = f.contains(.shift)
        } else {
            guard let c = (e.charactersIgnoringModifiers ?? "").first else { return nil }
            if c.isLetter {
                key = c.lowercased()
                shift = f.contains(.shift) || c.isUppercase
                base = c.uppercased()
            } else {
                // A symbol already carries its ⇧ (`?`, `+`, `{`), so ⇧ is not a modifier of its own here.
                key = String(c); base = String(c)
                shift = false
            }
        }
        var t = ""
        if ctrl { t += "⌃" }
        if opt { t += "⌥" }
        if shift { t += "⇧" }
        if cmd { t += "⌘" }
        // A plain letter reads as typed (g); ⇧ and a letter as ⇧G.
        text = t + (key.count == 1 && key.first!.isLetter && !shift && !cmd && !opt && !ctrl ? key : base)
    }

    init(key: String, cmd: Bool = false, opt: Bool = false, ctrl: Bool = false, shift: Bool = false, text: String = "") {
        self.key = key; self.cmd = cmd; self.opt = opt; self.ctrl = ctrl; self.shift = shift; self.text = text
    }
}

extension KeyStroke {
    /// A key-down event for this stroke (test hooks only).
    var testEvent: NSEvent? {
        let codes: [String: (UInt16, String)] = [
            "esc": (53, "\u{1b}"), "tab": (48, "\t"), "space": (49, " "), "return": (36, "\r"), "delete": (51, "\u{7f}"),
            "left": (123, "\u{F702}"), "right": (124, "\u{F703}"), "down": (125, "\u{F701}"), "up": (126, "\u{F700}"),
        ]
        var flags: NSEvent.ModifierFlags = []
        if cmd { flags.insert(.command) }
        if opt { flags.insert(.option) }
        if ctrl { flags.insert(.control) }
        if shift { flags.insert(.shift) }
        let (code, chars) = codes[key] ?? (0, shift ? key.uppercased() : key)
        return NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                                context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false,
                                keyCode: code)
    }
}

/// One line of the sheet. `keys`: alternatives split by spaces, each a key or a sequence (`gg`, `gi`, `⇧X⇧X`);
/// named keys are ⎋ esc, ⇥ tab, ␣ space, ↩ ⌫ ⌦ ← → ↑ ↓. `shown` replaces the drawn keys when the alternatives
/// read better short (`1 … 9`).
struct KeyEntry: Identifiable {
    var id = ""
    let keys: [[KeyStroke]]
    let label: String
    let shown: [String]

    init(_ keys: String, _ label: String, shown: String? = nil) {
        self.keys = keys.split(separator: " ").map { KeyStroke.sequence(String($0)) }
        self.label = label
        // Plain letter sequences read as typed (gg, zt); with modifiers they are spaced (⇧X ⇧X).
        self.shown = shown.map { [$0] } ?? self.keys.map { seq in
            seq.map(\.text).joined(separator: seq.allSatisfy { $0.text.count == 1 } ? "" : " ")
        }
    }
}

/// A screen or overlay and its keys. `id` names where the keys work; `HelpState.context` uses the same ids.
struct KeySection: Identifiable {
    let id: String
    let title: String
    let note: String?
    let entries: [KeyEntry]

    init(_ id: String, _ title: String, note: String? = nil, _ entries: [KeyEntry]) {
        self.id = id
        self.title = title
        self.note = note
        self.entries = entries.enumerated().map { i, e in
            var e = e
            e.id = "\(id)/\(i)"
            return e
        }
    }
}

enum KeySheet {
    /// A key's meaning in one section; `next` is set when `pressed` is only the start of the sequence.
    struct Hit: Identifiable {
        let section: KeySection
        let entry: KeyEntry
        let next: KeyStroke?
        var id: String { entry.id + (next.map { "+" + $0.text } ?? "") }
    }

    /// Every meaning of the keys pressed so far, the `context` section first.
    /// In section order (`ordered`), so a key's meaning here comes before its meanings elsewhere.
    static func lookup(_ pressed: [KeyStroke], context: String) -> (exact: [Hit], more: [Hit], all: [Hit]) {
        var exact: [Hit] = [], more: [Hit] = [], all: [Hit] = []
        for s in ordered(context: context) {
            for e in s.entries {
                if e.keys.contains(pressed) {
                    exact.append(Hit(section: s, entry: e, next: nil))
                    all.append(exact[exact.count - 1])
                } else if let t = e.keys.first(where: { $0.count > pressed.count && Array($0.prefix(pressed.count)) == pressed }) {
                    more.append(Hit(section: s, entry: e, next: t[pressed.count]))
                    all.append(more[more.count - 1])
                }
            }
        }
        return (exact, more, all)
    }

    /// The sections with the one you are on first, then Global.
    /// A Settings tab brings the keys of every tab (`settings`) next; marked rows and the subtopic list bring the
    /// mail list's.
    static func ordered(context: String) -> [KeySection] {
        var first = [context]
        if context.hasPrefix("settings"), context != "settings" { first.append("settings") }
        if ["marked", "topicList", "link"].contains(context) { first.append("list") }
        if context != "global" { first.append("global") }
        let lead = first.compactMap { id in sections.first { $0.id == id } }
        return lead + sections.filter { !first.contains($0.id) }
    }
}

/// The help page's state: text search (`/`) or key lookup (every other key), and what was found.
@MainActor
final class HelpState: ObservableObject {
    /// The section of the screen help was opened from.
    @Published var context = "global"
    @Published var searching = false
    @Published var query = ""
    @Published var pressed: [KeyStroke] = []
    @Published var exact: [KeySheet.Hit] = []
    @Published var more: [KeySheet.Hit] = []
    /// Both, in section order.
    @Published var hits: [KeySheet.Hit] = []
    /// Changes with every key press, so the card animates even when the same key is pressed again.
    @Published var tick = 0
    private var lastAt = Date.distantPast

    func reset(context: String) {
        self.context = context
        searching = false
        query = ""
        pressed = []
        exact = []
        more = []
        hits = []
    }

    /// One key press. Returns true when the page should close.
    func handle(_ event: NSEvent) -> Bool {
        let isEscape = event.keyCode == 53
        // `⌘F` is `/`, here as everywhere.
        let command = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if command == .command, event.charactersIgnoringModifiers?.lowercased() == "f" { search(); return false }
        if searching {
            if isEscape { searching = false; query = ""; return false }
            let f = event.modifierFlags
            if event.keyCode == 51 {
                if f.contains(.command) || f.contains(.option) { query = "" } else if !query.isEmpty { query.removeLast() }
                return false
            }
            if f.contains(.command) || f.contains(.control) { return false }
            if let t = event.characters, let c = t.first, !c.isNewline, c != "\t", !(c.unicodeScalars.first.map { $0.value >= 0xF700 } ?? false) {
                query += t
            }
            return false
        }
        if isEscape { return true }
        if event.isARepeat { return false }
        if event.characters == "/", !event.modifierFlags.contains(.command), !event.modifierFlags.contains(.control) {
            search()
            return false
        }
        guard let s = KeyStroke(event: event) else { return false }
        // A sequence goes on while it can still lead somewhere and the keys come within a moment of each other.
        var next = (Date().timeIntervalSince(lastAt) < 1.4 && !more.isEmpty) ? pressed + [s] : [s]
        var r = KeySheet.lookup(next, context: context)
        if r.exact.isEmpty && r.more.isEmpty && next.count > 1 {
            next = [s]
            r = KeySheet.lookup(next, context: context)
        }
        lastAt = Date()
        pressed = next
        exact = r.exact
        more = r.more
        hits = r.all
        tick += 1
        return false
    }

    private func search() {
        guard !searching else { return }
        searching = true
        pressed = []; exact = []; more = []; hits = []
        tick += 1
    }

    /// Entries lit by the lookup (exact meanings and sequences that go on).
    var litIds: Set<String> { Set((exact + more).map(\.entry.id)) }
    var looking: Bool { !pressed.isEmpty }
}
