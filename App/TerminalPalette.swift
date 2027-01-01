import SwiftUI

/// ⌘K in the Terminal look: the same commands, order and keys as the Mail look's list (MailPalette), as text.
struct TerminalPaletteOverlay: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var palette: MailPalette

    private let rowHeight: CGFloat = 26
    private let headHeight: CGFloat = 28

    var body: some View {
        let groups = palette.groups
        let height = groups.reduce(CGFloat(8)) { $0 + headHeight + CGFloat($1.items.count) * rowHeight }
        ZStack(alignment: .top) {
            Color.black.opacity(0.55).onTapGesture { model.paletteOpen = false }
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Text("COMMANDS").font(Theme.mono(13, .semibold)).foregroundStyle(Theme.amber)
                    Text("›").foregroundStyle(Theme.amber)
                    HStack(spacing: 0) {
                        Text(palette.query).foregroundStyle(Theme.bright)
                        Rectangle().fill(Theme.amber).frame(width: 8, height: 17)
                        if palette.query.isEmpty {
                            Text("a command, a tab or a topic").foregroundStyle(Theme.faint).padding(.leading, 8)
                        }
                    }
                    .lineLimit(1)
                    Spacer(minLength: 8)
                }
                .font(Theme.mono(14)).padding(.horizontal, 16).frame(height: 46)
                Rectangle().fill(Theme.border).frame(height: 1)
                if groups.isEmpty {
                    Text("no command matches “\(palette.query)”").font(Theme.mono(13)).foregroundStyle(Theme.dimmer)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(16)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 0) {
                                ForEach(Array(groups.enumerated()), id: \.element.id) { gi, g in
                                    let start = groups[..<gi].reduce(0) { $0 + $1.items.count }
                                    head(g)
                                    ForEach(Array(g.items.enumerated()), id: \.element.id) { i, c in
                                        row(c, on: start + i == palette.selected).id(c.id)
                                    }
                                }
                            }
                            .padding(.bottom, 8)
                        }
                        .frame(height: min(height, 470))
                        .onChange(of: palette.selected) { _, i in
                            let all = palette.flat
                            if all.indices.contains(i) { proxy.scrollTo(all[i].id) }
                        }
                    }
                }
            }
            .frame(width: 780)
            .background(Theme.panel)
            .overlay(Rectangle().stroke(Theme.amber.opacity(0.6), lineWidth: 1))
            .padding(.top, 90)
        }
    }

    private func head(_ g: MailPalette.Group) -> some View {
        HStack(spacing: 8) {
            Text(g.section.title.uppercased())
            if g.section == .actions || g.section == .writing, let c = palette.context { Text("· " + c).lineLimit(1) }
        }
        .font(Theme.mono(11.5, .semibold)).foregroundStyle(Theme.faint)
        .padding(.horizontal, 16).padding(.bottom, 4).frame(height: headHeight, alignment: .bottomLeading)
    }

    private func row(_ c: MailPalette.Command, on: Bool) -> some View {
        HStack(spacing: 0) {
            Text(on ? "›" : " ").foregroundStyle(Theme.amber).frame(width: 18, alignment: .leading)
            Text(c.title).foregroundStyle(on ? Theme.bright : Theme.text).lineLimit(1)
            if let r = c.row { Text("  " + r.lastFrom).foregroundStyle(Theme.dimmer).lineLimit(1) }
            if let a = c.account { Text("  "); TerminalAccountName(a).fixedSize() }
            if c.checked { Text("  ✓").foregroundStyle(Theme.green) }
            Spacer(minLength: 12)
            if let s = c.status { Text(s.title).font(Theme.mono(12)).foregroundStyle(StatusStyle.colors(s).fg).padding(.trailing, 12) }
            if let k = c.key { KeyCap(k) }
        }
        .font(Theme.mono(13.5, on ? .semibold : .regular))
        .padding(.horizontal, 16).frame(height: rowHeight)
        .background(on ? Theme.panelRaised : .clear)
        .contentShape(Rectangle())
        .onTapGesture { palette.run(c) }
    }
}
