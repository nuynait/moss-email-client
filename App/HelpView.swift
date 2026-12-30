import SwiftUI

/// The `?` help page (DESIGN.md §40): every key of the app, grouped by screen, the screen it was opened from
/// first. Any key pressed is looked up (a card names what it does, its rows light up); `/` filters by text.
struct HelpOverlay: View {
    @ObservedObject var help: HelpState

    var body: some View {
        GeometryReader { geo in
            let width = min(geo.size.width - 72, 1260)
            let height = max(geo.size.height - 64, 300)
            ZStack {
                Color.black.opacity(0.55).ignoresSafeArea()
                VStack(spacing: 0) {
                    HelpHeader(help: help)
                    Rectangle().fill(Theme.border).frame(height: 1)
                    HelpCard(help: help)
                    HelpSheet(help: help, width: width)
                }
                .frame(width: width, height: height)
                .background(Color(hex: 0x10110C))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.amber.opacity(0.55), lineWidth: 1))
                .shadow(color: .black.opacity(0.5), radius: 24, y: 8)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }
}

// MARK: header

private struct HelpHeader: View {
    @ObservedObject var help: HelpState

    var body: some View {
        HStack(spacing: 14) {
            Text("KEYS").font(Theme.mono(14, .semibold)).tracking(1.6).foregroundStyle(Theme.amber)
            SearchBox(help: help)
            Spacer(minLength: 8)
            if let here = KeySheet.sections.first(where: { $0.id == help.context }) {
                HStack(spacing: 6) {
                    Text("from").foregroundStyle(Theme.faint)
                    Text(here.title.uppercased()).foregroundStyle(Theme.amberLight)
                }
                .font(Theme.mono(11.5, .semibold))
            }
            KeyHint("esc", label: help.searching ? "back to keys" : "close")
        }
        .padding(.horizontal, 18).frame(height: 50)
    }
}

private struct SearchBox: View {
    @ObservedObject var help: HelpState

    var body: some View {
        HStack(spacing: 8) {
            Text("/").font(Theme.mono(13, .semibold)).foregroundStyle(help.searching ? Theme.amber : Theme.faint)
            if help.searching {
                HStack(spacing: 1) {
                    Text(help.query).foregroundStyle(Theme.bright)
                    TimelineView(.periodic(from: .now, by: 0.53)) { t in
                        Rectangle().fill(Theme.amber).frame(width: 7, height: 15)
                            .opacity(Int(t.date.timeIntervalSinceReferenceDate / 0.53) % 2 == 0 ? 1 : 0.15)
                    }
                    if help.query.isEmpty {
                        Text("type to filter").foregroundStyle(Theme.faint).padding(.leading, 6)
                    }
                }
                .font(Theme.mono(13))
                Spacer(minLength: 0)
                if !help.query.isEmpty {
                    let n = HelpFilter.count(help.query)
                    Text(n == 0 ? "nothing" : "\(n) found")
                        .font(Theme.mono(11.5)).foregroundStyle(n == 0 ? Theme.redSoft : Theme.dim)
                        .contentTransition(.numericText())
                }
            } else {
                Text("search the text").font(Theme.mono(12.5)).foregroundStyle(Theme.faint)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 10)
        .frame(width: help.searching ? 420 : 230, height: 30)
        .background(RoundedRectangle(cornerRadius: 4).fill(help.searching ? Color(hex: 0x1A1910) : Color(hex: 0x15160F)))
        .overlay(RoundedRectangle(cornerRadius: 4)
            .stroke(help.searching ? Theme.amber.opacity(0.7) : Theme.border, lineWidth: 1))
        .animation(.spring(response: 0.3, dampingFraction: 0.82), value: help.searching)
        .animation(.easeOut(duration: 0.15), value: help.query)
    }
}

// MARK: the lookup card

/// What the pressed key does: every meaning, the screen you came from first; the start of a sequence lists
/// how it goes on; a key the app doesn't use says so.
private struct HelpCard: View {
    @ObservedObject var help: HelpState

    private enum Kind { case idle, searching, found, unknown }
    private var kind: Kind {
        if help.searching { return .searching }
        if !help.looking { return .idle }
        return help.exact.isEmpty && help.more.isEmpty ? .unknown : .found
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            switch kind {
            case .idle:
                HStack(spacing: 10) {
                    Image(systemName: "keyboard").font(.system(size: 15)).foregroundStyle(Theme.dimmer)
                    Text("Press any key to see what it does").foregroundStyle(Theme.text)
                    Text("·  sequences go key by key (g, then i)  ·  / searches the text")
                        .foregroundStyle(Theme.faint)
                }
                .font(Theme.mono(12.5))
                .transition(.opacity)
            case .searching:
                HStack(spacing: 10) {
                    Text("Filtering by text").foregroundStyle(Theme.text)
                    Text("·  ⌫ deletes  ·  esc back to key lookup").foregroundStyle(Theme.faint)
                }
                .font(Theme.mono(12.5))
                .transition(.opacity)
            case .unknown:
                HStack(spacing: 14) {
                    PressedKeys(strokes: help.pressed, color: Theme.red)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("not supported").font(Theme.mono(14, .semibold)).foregroundStyle(Theme.red)
                        Text("MOSS Mail doesn't use this key anywhere").font(Theme.mono(12)).foregroundStyle(Theme.dimmer)
                    }
                }
                .modifier(Shake(travel: CGFloat(help.tick)))
                .animation(.linear(duration: 0.32), value: help.tick)
                .id(help.tick)
                .transition(.opacity)
            case .found:
                HStack(alignment: .top, spacing: 16) {
                    PressedKeys(strokes: help.pressed, color: Theme.amber)
                    Meanings(help: help)
                }
                .id(help.tick)
                .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 6)), removal: .opacity))
            }
        }
        .frame(maxWidth: .infinity, minHeight: 46, alignment: .topLeading)
        .padding(.horizontal, 18).padding(.vertical, 12)
        .background(kind == .unknown ? Theme.redBackground : (kind == .found ? Color(hex: 0x16140C) : Color.clear))
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
        .animation(.spring(response: 0.28, dampingFraction: 0.85), value: help.tick)
        .animation(.easeOut(duration: 0.18), value: help.searching)
    }
}

/// The keys pressed so far, as big keycaps that pop in.
private struct PressedKeys: View {
    let strokes: [KeyStroke]
    let color: Color
    @State private var shown = false

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(strokes.enumerated()), id: \.offset) { i, s in
                Text(s.text)
                    .font(Theme.mono(17, .semibold))
                    .foregroundStyle(Theme.background)
                    .padding(.horizontal, 10).frame(minWidth: 34, minHeight: 32)
                    .background(RoundedRectangle(cornerRadius: 4).fill(color))
                    .overlay(alignment: .bottom) {
                        RoundedRectangle(cornerRadius: 4).fill(.black.opacity(0.25)).frame(height: 3)
                    }
                    .scaleEffect(shown || i < strokes.count - 1 ? 1 : 0.7)
                    .opacity(shown || i < strokes.count - 1 ? 1 : 0)
            }
        }
        .onAppear { withAnimation(.spring(response: 0.26, dampingFraction: 0.55)) { shown = true } }
    }
}

private struct Meanings: View {
    @ObservedObject var help: HelpState
    private let limit = 6

    var body: some View {
        let lines = help.hits.map { ($0, $0.next != nil) }
        VStack(alignment: .leading, spacing: 5) {
            if !help.exact.isEmpty && !help.more.isEmpty || help.exact.isEmpty {
                Text(help.exact.isEmpty ? "starts a sequence · press the next key" : "also starts a sequence (waits a moment)")
                    .font(Theme.mono(11)).foregroundStyle(Theme.dimmer)
                    .opacity(help.exact.isEmpty ? 1 : 0)
                    .frame(height: help.exact.isEmpty ? nil : 0)
            }
            ForEach(Array(lines.prefix(limit).enumerated()), id: \.element.0.id) { i, item in
                let (hit, isNext) = item
                HStack(spacing: 10) {
                    SectionPill(title: hit.section.title, here: hit.section.id == help.context)
                    if isNext, let n = hit.next {
                        HStack(spacing: 4) {
                            Text("then").foregroundStyle(Theme.faint)
                            KeyCap(n.text)
                        }
                    }
                    Text(hit.entry.label).foregroundStyle(isNext ? Theme.text : Theme.bright).lineLimit(1)
                }
                .font(Theme.mono(12.5))
                .transition(.opacity.combined(with: .offset(x: -8)))
                .animation(.easeOut(duration: 0.2).delay(Double(i) * 0.035), value: help.tick)
            }
            if lines.count > limit {
                Text("+ \(lines.count - limit) more, lit below").font(Theme.mono(11.5)).foregroundStyle(Theme.dimmer)
            }
        }
    }
}

private struct SectionPill: View {
    let title: String
    let here: Bool

    var body: some View {
        Text(here ? "HERE · " + title.uppercased() : title.uppercased())
            .font(Theme.mono(10.5, .semibold)).tracking(0.5)
            .foregroundStyle(here ? Theme.background : Theme.dim)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 3).fill(here ? Theme.amber : Color.clear))
            .overlay(RoundedRectangle(cornerRadius: 3).stroke(here ? Color.clear : Theme.separator, lineWidth: 1))
            .frame(minWidth: 120, alignment: .leading)
    }
}

/// Side-to-side shake for a key the app doesn't use.
private struct Shake: GeometryEffect {
    var travel: CGFloat
    var animatableData: CGFloat {
        get { travel }
        set { travel = newValue }
    }
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 6 * sin(travel * .pi * 6), y: 0))
    }
}

// MARK: the sheet

enum HelpFilter {
    /// Entries whose words or keys contain the text (all of a section whose title does).
    static func entries(_ s: KeySection, _ q: String) -> [KeyEntry] {
        let q = q.lowercased()
        if q.isEmpty || s.title.lowercased().contains(q) { return s.entries }
        return s.entries.filter { $0.label.lowercased().contains(q) || $0.shown.joined(separator: " ").lowercased().contains(q) }
    }

    static func count(_ q: String) -> Int { KeySheet.sections.reduce(0) { $0 + entries($1, q).count } }
}

private struct HelpSheet: View {
    @ObservedObject var help: HelpState
    let width: CGFloat

    var body: some View {
        let q = help.searching ? help.query : ""
        let sections = KeySheet.ordered(context: help.context)
            .map { ($0, HelpFilter.entries($0, q)) }
            .filter { !$0.1.isEmpty || (q.isEmpty && $0.0.id == help.context) }
        let columns = max(1, min(3, Int((width - 36) / 400)))
        let lit = help.litIds
        ScrollViewReader { proxy in
            ScrollView {
                if sections.isEmpty {
                    Text("nothing matches “\(q)”").font(Theme.mono(13)).foregroundStyle(Theme.dimmer)
                        .frame(maxWidth: .infinity).padding(.top, 60)
                } else {
                    HStack(alignment: .top, spacing: 26) {
                        ForEach(Self.split(sections, into: columns).indices, id: \.self) { c in
                            let column = Self.split(sections, into: columns)[c]
                            VStack(alignment: .leading, spacing: 22) {
                                ForEach(column, id: \.0.id) { section, entries in
                                    SectionBlock(section: section, entries: entries, here: section.id == help.context,
                                                 lit: lit, looking: help.looking, query: q)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                        }
                    }
                    .padding(.horizontal, 18).padding(.vertical, 16)
                }
            }
            .onChange(of: help.tick) {
                guard let first = help.hits.first?.entry.id else { return }
                withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(first, anchor: .center) }
            }
            .animation(.easeOut(duration: 0.18), value: q)
        }
    }

    /// Sections into columns, each to the shortest column so far, keeping their order (the first stays first).
    static func split(_ sections: [(KeySection, [KeyEntry])], into n: Int) -> [[(KeySection, [KeyEntry])]] {
        var cols = Array(repeating: [(KeySection, [KeyEntry])](), count: n)
        var heights = Array(repeating: 0, count: n)
        for s in sections {
            let i = heights.indices.min { heights[$0] < heights[$1] } ?? 0
            cols[i].append(s)
            heights[i] += 3 + s.1.reduce(0) { $0 + ($1.label.count > 44 ? 2 : 1) }
        }
        return cols.filter { !$0.isEmpty }
    }
}

private struct SectionBlock: View {
    let section: KeySection
    let entries: [KeyEntry]
    let here: Bool
    let lit: Set<String>
    let looking: Bool
    let query: String

    var body: some View {
        let anyLit = entries.contains { lit.contains($0.id) }
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(section.title.uppercased()).font(Theme.mono(11.5, .semibold)).tracking(1.1)
                    .foregroundStyle(here ? Theme.amber : Theme.dim)
                if here {
                    Text("HERE").font(Theme.mono(10, .semibold)).tracking(0.6).foregroundStyle(Theme.background)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(RoundedRectangle(cornerRadius: 2).fill(Theme.amber))
                }
            }
            .padding(.bottom, section.note == nil ? 5 : 1)
            if let note = section.note {
                Text(note).font(Theme.mono(11)).foregroundStyle(Theme.faint).padding(.bottom, 5)
            }
            ForEach(entries) { e in
                KeyRow(entry: e, lit: lit.contains(e.id), dim: looking && !lit.contains(e.id), query: query)
                    .id(e.id)
            }
        }
        .opacity(looking && !anyLit ? 0.8 : 1)
    }
}

private struct KeyRow: View {
    let entry: KeyEntry
    let lit: Bool
    let dim: Bool
    let query: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            FlowKeys(keys: entry.shown, lit: lit, query: query)
                .frame(width: 84, alignment: .leading)
            Text(highlighted(entry.label))
                .font(Theme.mono(12))
                .foregroundStyle(lit ? Theme.bright : Theme.text)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 3).padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 3).fill(lit ? Theme.amber.opacity(0.13) : Color.clear))
        .overlay(alignment: .leading) {
            Rectangle().fill(Theme.amber).frame(width: 2).opacity(lit ? 1 : 0)
        }
        .opacity(dim ? 0.55 : 1)
        .animation(.easeOut(duration: 0.18), value: lit)
        .animation(.easeOut(duration: 0.18), value: dim)
    }

    private func highlighted(_ s: String) -> AttributedString {
        var a = AttributedString(s)
        guard !query.isEmpty else { return a }
        var from = a.startIndex
        while let r = a[from...].range(of: query, options: .caseInsensitive) {
            a[r].foregroundColor = Theme.background
            a[r].backgroundColor = Theme.amber
            from = r.upperBound
        }
        return a
    }
}

/// The entry's keycaps, wrapped onto two lines when they don't fit the key column.
private struct FlowKeys: View {
    let keys: [String]
    let lit: Bool
    let query: String

    var body: some View {
        let matched = !query.isEmpty && keys.joined(separator: " ").lowercased().contains(query.lowercased())
        let lines = Self.lines(keys)
        VStack(alignment: .leading, spacing: 3) {
            ForEach(lines.indices, id: \.self) { l in
                HStack(spacing: 4) {
                    ForEach(lines[l], id: \.self) { k in
                        Text(k)
                            .font(Theme.mono(11.5, .semibold))
                            .foregroundStyle(Theme.background)
                            .padding(.horizontal, 5).padding(.vertical, 0.5)
                            .background(RoundedRectangle(cornerRadius: 2)
                                .fill(lit || matched ? Theme.amber : Theme.keycap))
                    }
                }
            }
        }
    }

    /// Keycaps per line by length (about 11 characters fit).
    static func lines(_ keys: [String]) -> [[String]] {
        var out: [[String]] = [[]]
        var used = 0
        for k in keys {
            let w = k.count + 2
            if used + w > 12, !(out.last?.isEmpty ?? true) { out.append([]); used = 0 }
            out[out.count - 1].append(k)
            used += w
        }
        return out
    }
}

/// The bottom bar's hints while the help page is open.
struct HelpHints: View {
    @ObservedObject var help: HelpState

    var body: some View {
        if help.searching {
            KeyHint("type", label: "filter"); KeyHint("⌫", label: "delete"); KeyHint("esc", label: "back to keys")
        } else {
            KeyHint("any key", label: "what it does"); KeyHint("/", label: "search the text"); KeyHint("esc", label: "close")
        }
    }
}
