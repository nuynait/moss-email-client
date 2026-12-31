import MossMailCore
import SwiftUI

/// `8:search` (DESIGN.md §23.1, screen Search).
struct SearchResultsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController
    @ObservedObject var search: GmailSearchController
    @ObservedObject private var prefs = MailSearchPrefs.shared
    @StateObject private var tail = ScrollTail()

    var body: some View {
        VStack(spacing: 0) {
            header
            columns
            if let s = search.current {
                if s.stopped == .byUser {
                    HStack(spacing: 10) {
                        Text("■ STOPPED BY YOU").font(Theme.mono(12.5, .semibold)).foregroundStyle(Theme.red)
                        Text(s.results.isEmpty ? "the search was interrupted before anything was found"
                             : "the search was interrupted · the \(s.results.count) result\(s.results.count == 1 ? "" : "s") found before that stay below")
                            .foregroundStyle(Theme.text)
                        Spacer()
                        KeyHint("/", label: "edit"); KeyHint("⇧↩", label: "search Gmail again")
                    }
                    .font(Theme.mono(12.5))
                    .padding(.horizontal, 20).padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.redBackground)
                    .overlay(alignment: .top) { Rectangle().fill(Theme.red).frame(height: 2) }
                    .overlay(alignment: .bottom) { Rectangle().fill(Color(hex: 0x6B2620)).frame(height: 1) }
                }
                if let e = s.error {
                    Text(e).foregroundStyle(Theme.red).font(Theme.mono(13)).padding(20).frame(maxWidth: .infinity, alignment: .leading)
                }
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(model.mailSearchOrder) { r in
                                ResultRow(result: r, selected: r.id == search.selectedId, marked: search.marked.contains(r.id),
                                          tracked: mail.isTracked(labels: r.labels))
                                    .id(r.id)
                                    .onTapGesture { search.selectedId = r.id }
                            }
                            ScrollTailSpacer(tail: tail)
                        }
                    }
                    .onChange(of: search.selectedId) { _, id in
                        if let id { withAnimation(.linear(duration: 0.08)) { proxy.scrollTo(id) } }
                    }
                    .vimScroll(tail, proxy: proxy, command: model.scrollCommand) { search.selectedId }
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Text("no searches yet").foregroundStyle(Theme.dim)
                    HStack(spacing: 8) {
                        KeyHint("/", label: "search this Mac, then")
                        KeyHint("⇧↩", label: "to search all of Gmail by keyword")
                    }
                    Spacer()
                }
                .font(Theme.mono(13.5)).padding(20).frame(maxWidth: .infinity, alignment: .leading)
            }
            legend
        }
    }

    private var header: some View {
        let s = search.current
        return HStack(spacing: 14) {
            Text("SEARCH").font(Theme.mono(15, .semibold)).foregroundStyle(Theme.amber)
            if let s {
                GmailSearchField(search: search)
                Text("Gmail · keyword").font(Theme.mono(12.5)).foregroundStyle(Theme.blue)
                    .padding(.horizontal, 8).padding(.vertical, 2).overlay(Rectangle().stroke(Color(hex: 0x2F4A66), lineWidth: 1))
                if s.stopped == .byUser, let f = s.finishedAt {
                    Text("stopped \(Format.clock(f)) · \(s.results.count) results").font(Theme.mono(13)).foregroundStyle(Theme.redSoft)
                } else if s.stopped == .newSearch {
                    Text("stopped by a newer search · \(s.results.count) results").font(Theme.mono(13)).foregroundStyle(Theme.dimmer)
                } else if let f = s.finishedAt {
                    Text("finished \(Format.clock(f)) · \(s.results.count) results").font(Theme.mono(13)).foregroundStyle(Theme.dimmer)
                } else {
                    Spinner()
                    Text("searching Gmail… \(s.results.count)").font(Theme.mono(13)).foregroundStyle(Theme.dimmer)
                    KeyHint(".", label: "stop").font(Theme.mono(12.5))
                }
            }
            Spacer()
            if s != nil { KeyHint("v", label: prefs.scope.title.lowercased()).fixedSize() }
            SearchFilteredHint(filters: mail.filters, search: search)
            if !search.history.isEmpty {
                KeyHint("[", label: "older")
                Text("\(search.position + 1) of \(search.history.count)").font(Theme.mono(13, .semibold)).foregroundStyle(Theme.text)
                KeyHint("]", label: "newer")
            }
        }
        .lineLimit(1)
        .padding(.horizontal, 20).frame(height: 50)
    }

    private var columns: some View {
        HStack(spacing: 0) {
            Spacer().frame(width: ListColumns.mark)
            Text("WHEN").frame(width: ListColumns.when, alignment: .leading)
            Text("FROM").frame(width: ListColumns.from, alignment: .leading)
            Text("SUBJECT · SNIPPET").frame(maxWidth: .infinity, alignment: .leading)
            Text("WHERE").frame(width: ListColumns.session, alignment: .leading)
            Text("STATE").frame(width: ListColumns.state, alignment: .leading)
        }
        .font(Theme.mono(11.5)).foregroundStyle(Theme.faint).kerning(0.6)
        .padding(.horizontal, 20).frame(height: 28)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
    }

    private var legend: some View {
        HStack(spacing: 8) {
            Text("ON THIS MAC").foregroundStyle(Theme.green)
            Text("opens at once ·").foregroundStyle(Theme.dimmer)
            Text("NOT DOWNLOADED").foregroundStyle(Theme.text)
            KeyHint("↩", label: "downloads the whole thread, then")
            KeyHint("↩", label: "opens it ·")
            KeyHint("x", label: "+")
            KeyHint("D", label: "downloads every selected thread · downloaded threads stay out of the inbox")
            Spacer()
        }
        .font(Theme.mono(12)).padding(.horizontal, 20).frame(height: 32)
        .overlay(alignment: .top) { Rectangle().fill(Theme.border).frame(height: 1) }
    }
}

struct ResultRow: View {
    let result: GmailSearchController.Result
    let selected: Bool
    let marked: Bool
    let tracked: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            HStack(spacing: 0) {
                Text(marked ? "●" : (selected ? "›" : " ")).foregroundStyle(Theme.amber)
                Text(tracked ? "M" : " ").foregroundStyle(Theme.amber)
            }
            .font(Theme.mono(14, .semibold)).frame(width: ListColumns.mark, alignment: .leading)
            Text(Format.when(result.date)).frame(width: ListColumns.when, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                Text(result.from.isEmpty ? "—" : result.from).font(Theme.mono(14, .semibold)).foregroundStyle(Theme.bright).lineLimit(1)
                Text(result.messageCount > 0 ? "\(result.messageCount) message\(result.messageCount == 1 ? "" : "s")" : "—").font(Theme.mono(12.5)).foregroundStyle(Theme.dimmer)
            }
            .frame(width: ListColumns.from, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                Text(result.subject).font(Theme.mono(14, .medium)).lineLimit(1)
                    .strikethrough(result.state == .notFound)
                    .foregroundStyle(result.state == .notFound ? Theme.faint : Theme.bright)
                Text(result.snippet).font(Theme.mono(13)).foregroundStyle(Theme.dim).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(result.state == .notFound ? "?" : result.whereLabel).foregroundStyle(Theme.dim).frame(width: ListColumns.session, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) { stateTag; stateLine }
                .frame(width: ListColumns.state, alignment: .leading)
        }
        .font(Theme.mono(14))
        .padding(.horizontal, 20).padding(.vertical, 13)
        .background(selected ? Theme.panelRaised.opacity(0.55) : .clear)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.rowBorder).frame(height: 1) }
        .contentShape(Rectangle())
    }

    @ViewBuilder private var stateTag: some View {
        switch result.state {
        case .onThisMac: StateTag(text: "ON THIS MAC", fg: Color(hex: 0x4FD1A1), bg: Color(hex: 0x10291F), border: nil)
        case .downloaded: StateTag(text: "DOWNLOADED · JUST NOW", fg: Color(hex: 0x4FD1A1), bg: Color(hex: 0x10291F), border: nil)
        case .downloading: StateTag(text: "DOWNLOADING", fg: Theme.amber, bg: Color(hex: 0x2A2112), border: nil)
        case .notDownloaded: StateTag(text: "NOT DOWNLOADED", fg: Theme.blue, bg: Color(hex: 0x151C26), border: nil)
        case .notFound: StateTag(text: "⚠ NOT FOUND IN GMAIL", fg: Theme.red, bg: Theme.redBanner, border: Color(hex: 0x6B2620))
        case .failed: StateTag(text: "DOWNLOAD FAILED", fg: Theme.red, bg: Theme.redBanner, border: nil)
        }
    }

    @ViewBuilder private var stateLine: some View {
        Group {
            switch result.state {
            case .onThisMac, .downloaded: KeyHint("↩", label: "open")
            case .downloading: HStack(spacing: 6) { Spinner(); Text("downloading the whole thread") }
            case .notDownloaded: KeyHint("↩", label: "download")
            case .notFound: Text("Gmail does not know this thread").foregroundStyle(Theme.redSoft)
            case .failed(let why): Text(why).foregroundStyle(Theme.redSoft).lineLimit(1)
            }
        }
        .font(Theme.mono(12.5)).foregroundStyle(Theme.dimmer)
    }
}

/// The query in the `8:search` header: `/` focuses it; `↩` searches this Mac for it, `⇧↩` all of Gmail
/// (either stops the search still running); `esc` puts the last query back.
struct GmailSearchField: View {
    @ObservedObject var search: GmailSearchController
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Text("/").foregroundStyle(Theme.amber)
            TextField("", text: $search.draft, prompt: Text("keywords").foregroundStyle(Theme.faint))
                .textFieldStyle(.plain)
                .font(Theme.mono(14))
                .foregroundStyle(Theme.bright)
                .focused($focused)
            if focused {
                KeyHint("↩", label: "this Mac").font(Theme.mono(12)).fixedSize()
                KeyHint("⇧↩", label: "Gmail").font(Theme.mono(12)).fixedSize()
            } else {
                KeyHint("/", label: "edit").font(Theme.mono(12)).fixedSize()
            }
        }
        .padding(.horizontal, 10).frame(minWidth: 240, maxWidth: 460).frame(height: 30)
        .overlay(Rectangle().stroke(focused ? Theme.amber.opacity(0.7) : Theme.border, lineWidth: 1))
        .onAppear { if search.draft.isEmpty { search.draft = search.current?.query ?? "" } }
        .refocus($focused, on: search.focusTick, blur: search.blurTick)
        .onChange(of: search.position) { _, _ in if !focused { search.draft = search.current?.query ?? "" } }
    }
}
