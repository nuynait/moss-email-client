import AppKit
import SwiftUI

// The `?` help sheet in the Mail look (DESIGN.md §40, §41): every key of the app, the screen it was opened from
// first (HERE). Any key pressed is looked up and its rows light up; `/` or a click in the field searches the words.
// HelpState keeps the logic, so both looks behave the same.

struct MailHelpSheet: View {
    @ObservedObject var help: HelpState
    let close: () -> Void

    var body: some View {
        GeometryReader { geo in
            let width = max(520, min(geo.size.width - 64, 1120))
            let height = max(360, min(geo.size.height - 64, 820))
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text("Keyboard shortcuts").font(MS.font(18, .bold)).foregroundStyle(MS.ink)
                    Text("Everything also works with the mouse. Shortcuts are just faster.")
                        .font(MS.body).foregroundStyle(MS.muted).lineLimit(1)
                    Spacer(minLength: 8)
                    IconButton(icon: "xmark", help: help.searching ? "Back to key lookup (esc)" : "Close (esc)") {
                        if help.searching, let e = MailKeys.event("⎋") { _ = help.handle(e) } else { close() }
                    }
                }
                HStack(spacing: 12) {
                    MailHelpSearchField(help: help)
                    MailHelpLookup(help: help)
                    Spacer(minLength: 0)
                }
                .padding(.top, 14).padding(.bottom, 16)
                Rectangle().fill(MS.line).frame(height: 1).padding(.horizontal, -28)
                MailHelpGrid(help: help, width: width - 56)
                    .padding(.horizontal, -28)
            }
            .padding(EdgeInsets(top: 20, leading: 28, bottom: 0, trailing: 28))
            .frame(width: width, height: height, alignment: .top)
            .background(MS.popBg)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .msFloating(radius: 16)
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }
}

/// The search field. Keys go to HelpState (the sheet takes every key), so this only draws what was typed.
private struct MailHelpSearchField: View {
    @ObservedObject var help: HelpState

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").font(MS.font(12.5, .medium)).foregroundStyle(MS.muted)
            if help.searching {
                HStack(spacing: 1) {
                    Text(help.query).foregroundStyle(MS.ink)
                    RoundedRectangle(cornerRadius: 1).fill(MS.btn).frame(width: 1.5, height: 16)
                    if help.query.isEmpty { Text("Type to search").foregroundStyle(MS.faint).padding(.leading, 4) }
                }
                .lineLimit(1)
                Spacer(minLength: 4)
                if !help.query.isEmpty {
                    let n = HelpFilter.count(help.query)
                    Text(n == 0 ? "Nothing found" : "\(n) found").font(MS.small)
                        .foregroundStyle(n == 0 ? MS.danger : MS.muted)
                        .contentTransition(.numericText())
                }
            } else {
                Text("Search shortcuts, or press any key to see what it does").foregroundStyle(MS.faint).lineLimit(1)
                Spacer(minLength: 4)
                Kbd("/")
            }
        }
        .font(MS.body)
        .padding(.horizontal, 10).frame(width: 470, height: 32)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(MS.field))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(help.searching ? MS.btn : MS.line2, lineWidth: 1))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(MS.selBg, lineWidth: help.searching ? 3 : 0).padding(-3))
        .contentShape(Rectangle())
        .onTapGesture { if !help.searching, let e = MailKeys.event("/") { _ = help.handle(e) } }
        .animation(MS.quick, value: help.searching)
        .animation(MS.quick, value: help.query)
    }
}

/// What the pressed key does, beside the field: "Pressed r: Reply — Thread, Mail lists".
private struct MailHelpLookup: View {
    @ObservedObject var help: HelpState

    var body: some View {
        Group {
            if help.searching {
                Text("⌫ deletes · esc goes back to key lookup").foregroundStyle(MS.faint)
            } else if !help.looking {
                Text("Sequences go key by key: g, then i").foregroundStyle(MS.faint)
            } else if help.exact.isEmpty && help.more.isEmpty {
                HStack(spacing: 6) {
                    Text("Pressed").foregroundStyle(MS.muted)
                    keys
                    Text("isn't used anywhere in MOSS Mail").foregroundStyle(MS.danger)
                }
            } else if let first = help.exact.first {
                HStack(spacing: 6) {
                    Text("Pressed").foregroundStyle(MS.muted)
                    keys
                    Text(first.entry.label.capitalizedFirst).font(MS.font(12.5, .semibold)).foregroundStyle(MS.ink).lineLimit(1)
                    Text("— " + places).foregroundStyle(MS.muted).lineLimit(1).fixedSize()
                }
            } else {
                HStack(spacing: 6) {
                    Text("Pressed").foregroundStyle(MS.muted)
                    keys
                    Text("starts a sequence — press the next key").foregroundStyle(MS.ink2)
                }
            }
        }
        .font(MS.font(12.5))
        .id(help.tick)
        .transition(.opacity.combined(with: .offset(x: -4)))
        .animation(MS.quick, value: help.tick)
    }

    private var keys: some View {
        HStack(spacing: 3) { ForEach(Array(help.pressed.enumerated()), id: \.offset) { _, s in MailHelpKey(text: s.text, lit: true) } }
    }

    /// Where the key works: the screen it was opened from first, then the others.
    private var places: String {
        var seen: [String] = []
        for h in help.exact where !seen.contains(h.section.title) { seen.append(h.section.title) }
        guard let first = seen.first else { return "" }
        return seen.count > 1 ? first + " and \(seen.count - 1) more" : first
    }
}

/// Every section in up to three columns, the screen help was opened from first.
private struct MailHelpGrid: View {
    @ObservedObject var help: HelpState
    let width: CGFloat

    var body: some View {
        let q = help.searching ? help.query : ""
        let sections = KeySheet.ordered(context: help.context)
            .map { ($0, HelpFilter.entries($0, q)) }
            .filter { !$0.1.isEmpty || (q.isEmpty && $0.0.id == help.context) }
        let columns = Self.split(sections, into: max(1, min(3, Int((width + 28) / 330))))
        let lit = help.litIds
        ScrollViewReader { proxy in
            ScrollView {
                if sections.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").font(MS.font(22)).foregroundStyle(MS.faint)
                        Text("No shortcut matches “\(q)”").font(MS.body).foregroundStyle(MS.muted)
                    }
                    .frame(maxWidth: .infinity).padding(.top, 70)
                } else {
                    HStack(alignment: .top, spacing: 28) {
                        ForEach(columns.indices, id: \.self) { c in
                            VStack(alignment: .leading, spacing: 20) {
                                ForEach(columns[c], id: \.0.id) { section, entries in
                                    MailHelpSection(section: section, entries: entries, here: section.id == help.context,
                                                    lit: lit, looking: help.looking, query: q)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                        }
                    }
                    .padding(.horizontal, 28).padding(.top, 18).padding(.bottom, 24)
                }
            }
            .onChange(of: help.tick) {
                guard let first = help.hits.first?.entry.id else { return }
                withAnimation(MS.spring) { proxy.scrollTo(first, anchor: .center) }
            }
        }
    }

    /// Sections into columns, each to the shortest so far, keeping their order (the first stays first).
    static func split(_ sections: [(KeySection, [KeyEntry])], into n: Int) -> [[(KeySection, [KeyEntry])]] {
        var cols = Array(repeating: [(KeySection, [KeyEntry])](), count: n)
        var heights = Array(repeating: 0, count: n)
        for s in sections {
            let i = heights.indices.min { heights[$0] < heights[$1] } ?? 0
            cols[i].append(s)
            heights[i] += 3 + (s.0.note == nil ? 0 : 1) + s.1.reduce(0) { $0 + ($1.label.count > 40 ? 2 : 1) }
        }
        return cols.filter { !$0.isEmpty }
    }
}

private struct MailHelpSection: View {
    let section: KeySection
    let entries: [KeyEntry]
    let here: Bool
    let lit: Set<String>
    let looking: Bool
    let query: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(section.title).font(MS.font(13, .bold)).foregroundStyle(MS.ink)
                if here {
                    Text("HERE").font(MS.font(10.5, .bold)).foregroundStyle(MS.accent)
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(MS.selBg))
                }
            }
            .padding(.bottom, section.note == nil ? 6 : 2)
            if let note = section.note {
                Text(note.capitalizedFirst).font(MS.font(11.5)).foregroundStyle(MS.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 6)
            }
            ForEach(entries) { e in
                MailHelpRow(entry: e, lit: lit.contains(e.id), dim: looking && !lit.contains(e.id), query: query)
                    .id(e.id)
            }
        }
    }
}

private struct MailHelpRow: View {
    let entry: KeyEntry
    let lit: Bool
    let dim: Bool
    let query: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(highlighted(entry.label.capitalizedFirst))
                .font(MS.font(12.5))
                .foregroundStyle(lit ? MS.ink : MS.ink2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            HStack(spacing: 3) {
                ForEach(Array(entry.shown.prefix(3).enumerated()), id: \.offset) { _, k in MailHelpKey(text: k, lit: lit) }
            }
            .fixedSize()
        }
        .padding(.vertical, 4).padding(.horizontal, 8)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(lit ? MS.selBg : Color.clear))
        .padding(.horizontal, -8)
        .opacity(dim ? 0.55 : 1)
        .animation(MS.quick, value: lit)
        .animation(MS.quick, value: dim)
    }

    private func highlighted(_ s: String) -> AttributedString {
        var a = AttributedString(s)
        guard !query.isEmpty else { return a }
        var from = a.startIndex
        while let r = a[from...].range(of: query, options: .caseInsensitive) {
            a[r].backgroundColor = MS.mark
            from = r.upperBound
        }
        return a
    }
}

/// A key cap on the sheet; lit when its row matches the pressed key.
struct MailHelpKey: View {
    let text: String
    var lit = false

    var body: some View {
        Text(text)
            .font(MS.font(11, .semibold))
            .foregroundStyle(lit ? MS.accent : MS.ink3)
            .lineLimit(1).fixedSize()
            .padding(.horizontal, 6).frame(minWidth: 20, minHeight: 19)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(lit ? MS.bg : MS.bg))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(lit ? MS.selLine : MS.line2, lineWidth: 1))
            .overlay(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 5, style: .continuous).fill(lit ? MS.selLine : MS.line2).frame(height: 1).padding(.horizontal, 2)
            }
    }
}
