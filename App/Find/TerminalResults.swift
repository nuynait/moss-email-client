import MossMailCore
import SwiftUI

/// 8:search in the Terminal look (DESIGN.md §47): the results, on the grid of the lists. The words are typed in the panel.
struct TerminalResultsPage: View {
    @EnvironmentObject private var hub: AccountHub
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController
    @EnvironmentObject private var list: ListFind
    @ObservedObject var results: MailResults
    @StateObject private var tail = ScrollTail()

    var body: some View {
        VStack(spacing: 0) {
            header
            if let s = results.current {
                bar(s)
                columns
                if s.stopped {
                    Text("■ STOPPED BY YOU · the results found before that stay below").font(Theme.mono(12.5, .semibold)).foregroundStyle(Theme.red)
                        .padding(.horizontal, 20).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading).background(Theme.redBackground)
                }
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(results.sections) { part in
                                if s.several { strip(part, s) }
                                ForEach(part.shown) { r in row(r, part, s) }
                                note(part, s)
                            }
                            ScrollTailSpacer(tail: tail)
                        }
                    }
                    .onChange(of: results.selected) { _, k in if let k { withAnimation(.linear(duration: 0.08)) { proxy.scrollTo(k) } } }
                    .vimScroll(tail, proxy: proxy, command: model.scrollCommand) { results.selected }
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Text(results.searchesSeveral ? "search every account at once" : "search all your mail").foregroundStyle(Theme.bright)
                    HStack(spacing: 8) { KeyHint("↩", label: "the mail on this Mac, found while you type ·"); KeyHint("⇧↩", label: "all of Gmail, for what isn't here") }
                    Text("from:sam · has:attachment · before:2026/06/01 work in both").foregroundStyle(Theme.dim)
                    Spacer()
                }
                .font(Theme.mono(13.5)).padding(20).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Text("SEARCH").font(Theme.mono(15, .semibold)).foregroundStyle(Theme.amber)
            if let s = results.current {
                Text("“\(s.query)”").font(Theme.mono(14, .semibold)).foregroundStyle(Theme.bright)
                Text(resultCount(s.count) + (s.place == .gmail ? " in all of Gmail" + (s.running ? " so far" : "") : " on this Mac"))
                    .font(Theme.mono(13)).foregroundStyle(Theme.dimmer)
                if s.running { Spinner(); KeyHint(".", label: "stop").font(Theme.mono(12.5)) }
            }
            Spacer()
        }
        .lineLimit(1).padding(.horizontal, 20).frame(height: 50)
    }

    private func bar(_ s: MailResults.Search) -> some View {
        HStack(spacing: 14) {
            if s.several {
                KeyHint("v", label: "")
                Text("all \(s.count)").foregroundStyle(s.only == nil ? Theme.background : Theme.dim)
                    .padding(.horizontal, 6).background(s.only == nil ? Theme.amber : .clear).onTapGesture { results.show(only: nil) }
                ForEach(s.order, id: \.self) { a in
                    if let m = hub.model(a), let p = s.parts[a] {
                        Text("\(m.accountTitle) \(p.running && p.results.isEmpty || p.signedOut ? "–" : "\(p.results.count)")")
                            .foregroundStyle(s.only == a ? Theme.background : hub.color(of: m).terminal)
                            .padding(.horizontal, 6).background(s.only == a ? hub.color(of: m).terminal : .clear)
                            .onTapGesture { results.show(only: a) }
                    }
                }
            } else if s.place == .gmail { KeyHint("v", label: s.scope.title.lowercased()) }
            SearchFilteredHint(filters: mail.filters, results: results)
            if s.place == .mac { KeyHint("⇧↩", label: "all of Gmail") }
            if results.history.count > 1 {
                KeyHint("[", label: "older")
                Text("\(results.position + 1) of \(results.history.count)").foregroundStyle(Theme.text)
                KeyHint("]", label: "newer")
            }
            KeyHint("X", label: "close the search")
            Spacer(minLength: 0)
        }
        .font(Theme.mono(13)).lineLimit(1).padding(.horizontal, 20).frame(height: 28)
    }

    private var columns: some View {
        HStack(spacing: 0) {
            Spacer().frame(width: ListColumns.mark)
            Text("WHEN").frame(width: ListColumns.when, alignment: .leading)
            Text("FROM").frame(width: ListColumns.from, alignment: .leading)
            Text("SUBJECT · MATCH").frame(maxWidth: .infinity, alignment: .leading)
            Text("WHERE").frame(width: ListColumns.session, alignment: .leading)
            Text("STATE").frame(width: ListColumns.state, alignment: .leading)
        }
        .font(Theme.mono(11.5)).foregroundStyle(Theme.faint).kerning(0.6)
        // Under the panel, which ends here.
        .padding(.top, 8).padding(.horizontal, 20).frame(height: 36)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
    }

    private func strip(_ part: MailResults.Section, _ s: MailResults.Search) -> some View {
        HStack(spacing: 10) {
            Text(part.model.accountTitle.uppercased()).font(Theme.mono(13, .semibold)).foregroundStyle(hub.color(of: part.model).terminal)
            Text(part.model.mail.account?.email ?? "").foregroundStyle(Theme.dim)
            Spacer()
            if part.part.signedOut {
                Text("Google ended the sign-in").foregroundStyle(Theme.red)
                Text("sign in again").foregroundStyle(Theme.amber).onTapGesture { part.model.mail.signInAgain() }
            } else if part.part.running { Spinner(); Text("asking Gmail…").foregroundStyle(Theme.dimmer) }
            else { Text("\(part.part.results.count)").foregroundStyle(Theme.text) }
        }
        .font(Theme.mono(13)).lineLimit(1).padding(.horizontal, 20).frame(height: 32)
        .background(Theme.panelRaised).overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
    }

    private func row(_ r: MailResults.Result, _ part: MailResults.Section, _ s: MailResults.Search) -> some View {
        let k = MailResults.Key(account: part.account, id: r.id)
        let found = list.row(k.text, current: results.selected == k) ?? s.finder.map { RowFind(finder: $0) }
        return TerminalResultRow(result: r, find: found, selected: results.selected == k, marked: results.marked.contains(k),
                                 tracked: part.model.mail.isTracked(labels: r.labels), place: part.model.place(of: r, in: s.place))
            .id(k).onTapGesture { results.select(k) }
            .simultaneousGesture(TapGesture(count: 2).onEnded { results.act(k) })
    }

    @ViewBuilder private func note(_ part: MailResults.Section, _ s: MailResults.Search) -> some View {
        let k = MailResults.Key(account: part.account, id: "")
        Group {
            if part.hidden > 0 {
                HStack(spacing: 8) {
                    Text(results.selected == k ? "›" : " ").foregroundStyle(Theme.amber)
                    KeyHint("↩", label: "show \(part.hidden) more in \(part.model.accountTitle)")
                }
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()).onTapGesture { results.unfold(part.account) }.id(k)
            }
            if let e = part.part.error { Text("Gmail search failed: \(e)").foregroundStyle(Theme.red) }
            if part.part.signedOut, part.part.results.isEmpty {
                HStack(spacing: 10) {
                    Text("Gmail can't be asked for this account until you sign in again · \(resultCount(part.part.kept.count)) on this Mac").foregroundStyle(Theme.dim)
                    if !part.part.kept.isEmpty { Text("show them").foregroundStyle(Theme.amber).onTapGesture { results.showKept(part.account) } }
                }
            } else if part.part.results.isEmpty, !part.part.running, part.part.error == nil {
                HStack(spacing: 8) {
                    Text(s.place == .gmail ? "nothing in Gmail matches" : "nothing on this Mac matches").foregroundStyle(Theme.dimmer)
                    if s.place == .mac, !s.several { KeyHint("⇧↩", label: "search all of Gmail for it") }
                }
            }
        }
        .font(Theme.mono(13)).padding(.horizontal, 20).padding(.vertical, 9).frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct TerminalResultRow: View {
    let result: MailResults.Result
    let find: RowFind?
    let selected: Bool
    let marked: Bool
    let tracked: Bool
    let place: String

    var body: some View {
        let texts = [result.subject, result.from.isEmpty ? "—" : result.from, result.snippet]
        let marks = RowFind.marks(find, texts)
        HStack(alignment: .top, spacing: 0) {
            HStack(spacing: 0) {
                Text(marked ? "●" : (selected ? "›" : " ")).foregroundStyle(Theme.amber)
                Text(tracked ? "M" : " ").foregroundStyle(Theme.amber)
            }
            .font(Theme.mono(14, .semibold)).frame(width: ListColumns.mark, alignment: .leading)
            Text(Format.when(result.date)).frame(width: ListColumns.when, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                Text(marks[1]).font(Theme.mono(14, .semibold)).foregroundStyle(Theme.bright).lineLimit(1)
                Text(result.messageCount > 0 ? "\(result.messageCount) message\(result.messageCount == 1 ? "" : "s")" : "—").font(Theme.mono(12.5)).foregroundStyle(Theme.dimmer)
            }
            .padding(.trailing, 14).frame(width: ListColumns.from, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                Text(marks[0]).font(Theme.mono(14, .medium)).lineLimit(1)
                    .strikethrough(result.state == .notFound)
                    .foregroundStyle(result.state == .notFound ? Theme.faint : Theme.bright)
                Text(marks[2]).font(Theme.mono(13)).foregroundStyle(Theme.dim).lineLimit(1)
                if let find, find.inside > 0 { TerminalInside(count: find.inside, current: find.current && !find.shows(texts)) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(result.state == .notFound ? "?" : place).foregroundStyle(Theme.dim).padding(.leading, 14).frame(width: ListColumns.session, alignment: .leading)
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
        case .notDownloaded: StateTag(text: result.filtered ? "FILTERED OUT" : "NOT DOWNLOADED", fg: Theme.blue, bg: Color(hex: 0x151C26), border: nil)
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

/// "5 matches inside the email" under a row's text.
struct TerminalInside: View {
    let count: Int
    var current = false
    var what = "the email"

    var body: some View {
        Text(count == 1 ? "1 match inside \(what)" : "\(count) matches inside \(what)").font(Theme.mono(12.5)).foregroundStyle(current ? FindColors.terminal.currentText : FindColors.terminal.text)
            .padding(.horizontal, 5).background(current ? FindColors.terminal.current : FindColors.terminal.mark)
    }
}

/// "3 matches" on a closed message of the thread.
struct TerminalMatches: View {
    let count: Int

    var body: some View {
        Text(count == 1 ? "1 match" : "\(count) matches").font(Theme.mono(12.5)).foregroundStyle(FindColors.terminal.text)
            .padding(.horizontal, 5).background(FindColors.terminal.mark).lineLimit(1).fixedSize()
    }
}

/// "8:search 7 ×" in the top bar.
struct TerminalSearchTabLabel: View {
    @ObservedObject var results: MailResults
    let on: Bool

    var body: some View {
        HStack(spacing: 6) {
            Text("8:search" + (results.current.map { " \($0.count)" } ?? ""))
            if results.current != nil {
                Text("×").foregroundStyle(on ? Theme.background : Theme.faint).contentShape(Rectangle()).onTapGesture { results.close() }.help("close the search (X)")
            }
        }
    }
}
