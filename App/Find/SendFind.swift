import Combine
import MossMailCore
import SwiftUI

// The search in the question before sending (DESIGN.md §47): only the email about to go out, so a box without "All mail".

@MainActor
final class SendFind: ObservableObject, FindJumps {
    let box = PageFind()
    @Published private(set) var count = 0
    @Published private(set) var current: Int?
    @Published private var jump = 0
    @Published private var finder: TextFinder?
    /// The email's parts as the question shows them, each with its texts.
    private var parts: [[String]] = []
    private var email: (id: String, body: String, asSent: Bool)?
    private var bag = Set<AnyCancellable>()

    init() { box.$text.sink { [weak self] in self?.look($0) }.store(in: &bag) }

    /// The question on screen, or none.
    func show(_ c: AppModel.SendConfirm?, asSent: Bool) {
        if c == nil || c?.record.draftId != email?.id { close() }
        email = c.map { ($0.record.draftId, $0.body, asSent) }
        if box.isOpen { read(); count(keep: true) }
    }

    func open() {
        guard email != nil else { return }
        if box.isOpen { box.focus(); return }
        read()
        box.open(.page, home: .draft)
    }

    func close() {
        guard box.isOpen else { return }
        box.close()
        finder = nil
        count(keep: false)
    }

    /// `↩`: out of the box, to the first match; without one the cursor stays.
    func start() {
        guard finder != nil else { close(); return }
        guard count > 0 else { return }
        box.blur()
        box.entered = true
        if current == nil { step(1) }
    }

    func step(_ by: Int) {
        guard count > 0 else { return }
        jump += 1
        current = current.map { ($0 + by + count) % count } ?? (by > 0 ? 0 : count - 1)
    }

    func arrive(_ jump: Int) {}

    private func look(_ words: String) {
        let f = TextFinder(words)
        guard f != finder else { return }
        finder = f
        count(keep: false)
    }

    private func read() {
        guard let e = email else { return }
        parts = e.asSent ? MarkdownLite.blocks(e.body).map(\.findTexts)
            : MailTextParts.split(e.body.trimmingCharacters(in: .whitespacesAndNewlines)).map { [$0.text] }
    }

    private func count(keep: Bool) {
        let n = finder.map { f in parts.reduce(0) { $1.reduce($0) { $0 + f.count(in: $1) } } } ?? 0
        if n != count { count = n }
        let now = keep ? current.flatMap { n > 0 ? min($0, n - 1) : nil } : nil
        if now != current { current = now }
    }

    var sum: FindSum { FindSum(count: count, current: current.map { $0 + 1 }, ready: true) }

    /// The marks of each part, in the order they are shown. nil: no search.
    func marks(asSent: Bool) -> [FindMarks]? {
        guard let finder, !parts.isEmpty else { return nil }
        return FindMarks(finder: finder, current: current, jump: jump, find: self, onPaper: asSent).split(parts.count) { self.parts[$0] }
    }
}

extension [FindMarks]? {
    /// A part's marks; the texts can be a moment ahead of them.
    subscript(part i: Int) -> FindMarks? { self.flatMap { $0.indices.contains(i) ? $0[i] : nil } }
}

extension MarkdownLite.Block {
    /// Its texts, each drawn as one.
    var findTexts: [String] {
        switch self {
        case .paragraph(let l), .quote(let l), .code(_, let l): return [l.joined(separator: "\n")]
        case .list(let items): return items
        }
    }
}

extension AppModel {
    /// Keys while the question before sending is open. nil: the question's own keys.
    func sendFindKey(chars: String, keyCode: UInt16, flags: NSEvent.ModifierFlags, isReturn: Bool) -> Bool? {
        let f = sendFind, isEscape = keyCode == 53
        guard f.box.isOpen else {
            guard chars == "/", flags.isEmpty else { return nil }
            f.open()
            return true
        }
        if f.box.hasCursor {
            // The input method's own ↩ and esc.
            if f.box.composing { return false }
            if isEscape { f.close(); return true }
            if isReturn, flags.subtracting(.shift).isEmpty { f.start(); return true }
            return keyCode == 48
        }
        if isEscape { f.close(); return true }
        if chars == "/", flags.isEmpty { f.box.focus(); return true }
        if f.box.entered, chars == "n" || chars == "N", flags.subtracting(.shift).isEmpty { f.step(chars == "n" ? 1 : -1); return true }
        return nil
    }
}

// MARK: the box, in both looks

struct SendFindPanel: View {
    @EnvironmentObject private var look: LookPrefs
    let find: SendFind

    var body: some View { Shown(find: find, box: find.box, mail: look.isMail) }

    private struct Shown: View {
        @ObservedObject var find: SendFind
        @ObservedObject var box: PageFind
        let mail: Bool

        var body: some View {
            ZStack {
                if box.isOpen {
                    if mail { mailPanel.transition(.opacity.combined(with: .offset(y: -6))) } else { terminalPanel }
                }
            }
            .animation(mail ? MS.quick : nil, value: box.isOpen)
        }

        private var mailPanel: some View {
            HStack(spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").font(MS.font(12.5, .medium)).foregroundStyle(MS.muted)
                    FindField(find: box, prompt: "Find in this email", font: .systemFont(ofSize: 14, weight: .medium), color: NSColor(MS.ink),
                              faint: NSColor(MS.muted), cursor: NSColor(MS.btn))
                        .frame(height: 20)
                    FindCount(sum: find.sum, find: box, name: "this email", step: find.step, elsewhere: false)
                }
                .padding(.leading, 11).padding(.trailing, 6).frame(height: 34)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(MS.field))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(box.focused ? MS.btn : MS.line2, lineWidth: 1))
                .overlay(RoundedRectangle(cornerRadius: 11.5, style: .continuous).strokeBorder(MS.selBg, lineWidth: box.focused ? 3 : 0).padding(-3))
                .animation(MS.quick, value: box.focused)
                .contentShape(Rectangle())
                .onTapGesture { box.focus() }
                Button { find.close() } label: {
                    Image(systemName: "xmark").font(MS.font(11, .semibold)).foregroundStyle(MS.ink3).frame(width: 26, height: 26).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Close the search (esc)").accessibilityLabel("Close the search")
            }
            .padding(8)
            .frame(width: 384)
            .msFloating(radius: 13)
            .font(MS.body).foregroundStyle(MS.ink)
        }

        private var terminalPanel: some View {
            HStack(spacing: 8) {
                Text("/").foregroundStyle(Theme.amber)
                FindField(find: box, prompt: "find in this email", font: NSFont(name: "IBMPlexMono", size: 14) ?? .monospacedSystemFont(ofSize: 14, weight: .regular),
                          color: NSColor(Theme.bright), faint: NSColor(Theme.faint), cursor: NSColor(Theme.amber))
                    .frame(height: 20)
                TerminalFindCount(sum: find.sum, find: box, name: "this email", step: find.step, elsewhere: false)
                Text("×").foregroundStyle(Theme.dim).padding(.horizontal, 4).contentShape(Rectangle()).onTapGesture { find.close() }
            }
            .font(Theme.mono(12.5)).lineLimit(1)
            .padding(.horizontal, 10).frame(width: 440, height: 34)
            .background(Theme.panelRaised)
            .overlay(Rectangle().stroke(box.focused ? Theme.amber.opacity(0.7) : Theme.border, lineWidth: 1))
            .contentShape(Rectangle()).onTapGesture { box.focus() }
            .shadow(color: .black.opacity(0.5), radius: 14, y: 5)
        }
    }
}
