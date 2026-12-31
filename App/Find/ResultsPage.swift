import MossMailCore
import SwiftUI

// The Search tab in the Mail look (DESIGN.md §47): the results of a search of all mail, in one account or in all of them.
// The words are typed in the panel (FindPanel.swift).

func resultCount(_ n: Int) -> String { n == 1 ? "1 result" : "\(n) results" }

/// "Search 7 ×" in the title bar.
struct SearchTabLabel: View {
    @ObservedObject var results: MailResults
    let on: Bool

    var body: some View {
        Text("Search")
        if let s = results.current {
            Text("\(s.count)").foregroundStyle(MS.muted).fontWeight(.regular).contentTransition(.numericText())
            Button { results.close() } label: {
                Image(systemName: "xmark").font(MS.font(8.5, .bold)).foregroundStyle(on ? MS.ink3 : MS.muted)
                    .frame(width: 16, height: 18).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Close the search (X on its page)").accessibilityLabel("Close the search").padding(.trailing, -4)
        }
    }
}

struct ResultsPage: View {
    @EnvironmentObject private var hub: AccountHub
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var list: ListFind
    @ObservedObject var results: MailResults
    @Namespace private var ns

    private static let width: CGFloat = 1064

    var body: some View {
        VStack(spacing: 0) {
            if let s = results.current {
                header(s)
                rows(s)
            } else { empty }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(MS.listBg)
        .overlay(alignment: .bottom) {
            if !results.marked.isEmpty { selectionBar.padding(.bottom, 18).transition(.move(edge: .bottom).combined(with: .opacity)) }
        }
        .animation(MS.spring, value: results.marked.isEmpty)
        .animation(MS.quick, value: results.current?.only)
    }

    // MARK: header

    private func header(_ s: MailResults.Search) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("“\(s.query)”").font(MS.font(22, .bold)).lineLimit(1)
                    Text(summary(s)).foregroundStyle(MS.muted).lineLimit(1).contentTransition(.numericText()).layoutPriority(1)
                    if s.running { MSSpinner(size: 11) }
                }
                HStack(spacing: 8) {
                    MButton("Older", icon: "chevron.left", help: "The search before this one ([)") { model.goSearch(1) }
                        .disabled(results.position >= results.history.count - 1 || results.trial != nil)
                    if results.position > 0, results.trial == nil {
                        MButton("Newer", icon: "chevron.right", help: "The search after this one (])") { model.goSearch(-1) }
                    }
                    if !results.history.isEmpty { history }
                }
            }
            // The panel has the room on the right.
            .frame(maxWidth: 540, alignment: .leading)
            bar(s)
        }
        .padding(.horizontal, 32).padding(.top, 26).padding(.bottom, 8)
        .frame(maxWidth: Self.width, alignment: .leading).frame(maxWidth: .infinity)
    }

    private func summary(_ s: MailResults.Search) -> String {
        resultCount(s.count) + (s.place == .gmail ? " in all of Gmail" + (s.running ? " so far" : "") : " on this Mac")
    }

    private var history: some View {
        Menu {
            ForEach(Array(results.history.enumerated()), id: \.element.id) { i, h in
                Button("\(i == results.position ? "✓ " : "")\(h.query) — \(resultCount(h.count))\(h.place == .gmail ? " in Gmail" : "")") { model.goSearch(to: i) }
            }
        } label: {
            HStack(spacing: 6) { Image(systemName: "clock.arrow.circlepath").font(MS.font(11.5, .medium)); Text("History") }
                .font(MS.font(12, .medium)).foregroundStyle(MS.ink)
                .padding(.horizontal, 10).frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(MS.bg))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(MS.line2, lineWidth: 1))
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().tint(MS.ink)
        .help("The last 10 searches ([ and ])")
    }

    /// Accounts, or what Gmail found where; and Stop.
    @ViewBuilder private func bar(_ s: MailResults.Search) -> some View {
        let filters = s.place == .gmail && s.order.contains { results.model($0)?.mail.filters.set.gmailQuery != nil }
        if s.several || s.place == .gmail {
            HStack(spacing: 10) {
                if s.several { accounts(s) } else {
                    MSSegmented(options: MailResults.Scope.allCases.map { ($0, title($0, s)) },
                                selection: Binding(get: { s.scope }, set: { results.show(scope: $0) }))
                        .help("Gmail's results: all, the ones already on this Mac, or the ones only in Gmail (v)")
                }
                if s.running {
                    MButton("Stop", icon: "xmark", help: "Stop; what was found stays (.)") { results.stop() }
                } else if s.stopped {
                    Text("Stopped · what was found stays").font(MS.small).foregroundStyle(MS.danger)
                    MButton("Search Again", icon: "arrow.clockwise") { results.search(s.query, in: s.place) }
                }
                Spacer(minLength: 0)
                if filters, let f = s.order.lazy.compactMap({ results.model($0)?.mail.filters }).first(where: { $0.set.gmailQuery != nil }) {
                    MailSearchFilteredToggle(filters: f, results: results)
                }
            }
        }
    }

    private func title(_ scope: MailResults.Scope, _ s: MailResults.Search) -> String {
        let all = s.order.first.flatMap { s.parts[$0]?.results } ?? []
        switch scope {
        case .everywhere: return "All"
        case .mac: return "Already on this Mac · \(all.count(where: \.wasOnMac))"
        case .gmail: return "Only in Gmail · \(all.count { !$0.wasOnMac })"
        }
    }

    private func accounts(_ s: MailResults.Search) -> some View {
        HStack(spacing: 2) {
            choice(nil, on: s.only == nil) { Text("All accounts"); Text("\(s.count)").foregroundStyle(MS.muted) }
            ForEach(s.order, id: \.self) { a in
                if let m = hub.model(a), let p = s.parts[a] {
                    choice(a, on: s.only == a) {
                        AccountTile(letter: m.accountLetter, color: hub.color(of: m), size: 16)
                        Text(m.accountTitle)
                        Text(p.running && p.results.isEmpty || p.signedOut ? "–" : "\(p.results.count)").foregroundStyle(MS.muted)
                    }
                }
            }
        }
        .lineLimit(1).padding(3)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(MS.subtle))
        .help("One account's results only (v)")
    }

    private func choice(_ account: String?, on: Bool, @ViewBuilder _ label: () -> some View) -> some View {
        HStack(spacing: 6, content: label)
            .font(MS.font(13, on ? .semibold : .medium)).foregroundStyle(on ? MS.ink : MS.ink3)
            .padding(.horizontal, 10).frame(height: 26)
            .background {
                if on {
                    RoundedRectangle(cornerRadius: 7, style: .continuous).fill(MS.tabOn).shadow(color: .black.opacity(0.1), radius: 1, y: 1)
                        .matchedGeometryEffect(id: "only", in: ns)
                }
            }
            .contentShape(Rectangle()).onTapGesture { withAnimation(MS.spring) { results.show(only: account) } }
    }

    // MARK: rows

    private func rows(_ s: MailResults.Search) -> some View {
        let sections = results.sections
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(sections) { part in
                        if s.several { strip(part, s) } else if let t = part.title { MSectionLabel(text: t, count: part.shown.count) }
                        ForEach(part.shown) { r in row(r, part, s) }
                        if s.several { note(part, s) }
                    }
                    if !s.several { ResultsEnding(results: results, search: s, none: sections.allSatisfy(\.shown.isEmpty)) }
                }
                .padding(.horizontal, 22).padding(.top, 4).padding(.bottom, 80)
                .frame(maxWidth: Self.width).frame(maxWidth: .infinity)
            }
            .onChange(of: results.selected) { _, k in if let k { withAnimation(MS.quick) { proxy.scrollTo(k) } } }
            .onChange(of: model.scrollCommand) { _, cmd in
                guard let k = results.selected else { return }
                withAnimation(MS.quick) { proxy.scrollTo(k, anchor: cmd.place == .top ? .top : (cmd.place == .bottom ? .bottom : .center)) }
            }
        }
    }

    private func strip(_ part: MailResults.Section, _ s: MailResults.Search) -> some View {
        let color = hub.color(of: part.model)
        return HStack(spacing: 9) {
            AccountTile(letter: part.model.accountLetter, color: color)
            Text(part.model.accountTitle).font(MS.font(13, .bold)).foregroundStyle(color.text)
            Text(part.model.mail.account?.email ?? "").foregroundStyle(MS.ink2).truncationMode(.middle)
            Spacer(minLength: 8)
            if part.part.signedOut {
                Text("Google ended the sign-in").fontWeight(.medium).foregroundStyle(MS.danger)
                MButton(part.model.mail.signingInAgain ? "Waiting for Google…" : "Sign In Again") { part.model.mail.signInAgain() }
            } else if part.part.running {
                MSSpinner(size: 11)
                Text("Asking Gmail…").foregroundStyle(MS.ink2)
                if !part.part.results.isEmpty { Text("\(part.part.results.count) so far").fontWeight(.semibold) }
            } else { Text("\(part.part.results.count)").fontWeight(.semibold) }
        }
        .font(MS.body).lineLimit(1)
        .padding(.leading, 7).padding(.trailing, 12).frame(height: 34)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(color.soft))
        .padding(.top, 8).padding(.bottom, 2)
        .accessibilityAddTraits(.isHeader)
    }

    private func row(_ r: MailResults.Result, _ part: MailResults.Section, _ s: MailResults.Search) -> some View {
        let k = MailResults.Key(account: part.account, id: r.id), m = part.model, here = r.state == .onThisMac || r.state == .downloaded
        // A search inside the results marks its own words; otherwise the words of the search are marked.
        let found = list.row(k.text, current: results.selected == k) ?? s.finder.map { RowFind(finder: $0) }
        return ResultRowView(result: r, find: found, selected: results.selected == k, marked: results.marked.contains(k),
                             showsCheck: !results.marked.isEmpty, status: here ? m.tracking.state(r.id) : nil,
                             tracked: m.mail.isTracked(labels: r.labels), place: m.place(of: r, in: s.place),
                             toggle: { results.mark(k) }, act: { results.act(k) })
            .id(k)
            .onTapGesture { results.select(k) }
            .simultaneousGesture(TapGesture(count: 2).onEnded { results.act(k) })
            .contextMenu {
                if here { Button("Open") { results.act(k) } }
                if r.state == .notDownloaded || r.state.isFailure { Button("Download") { results.download([k]) } }
                Button(results.marked.contains(k) ? "Unselect" : "Select") { results.mark(k) }
            }
    }

    @ViewBuilder private func note(_ part: MailResults.Section, _ s: MailResults.Search) -> some View {
        let k = MailResults.Key(account: part.account, id: "")
        if part.hidden > 0 {
            MButton("Show \(part.hidden) more in \(part.model.accountTitle)", icon: "chevron.down", kind: .link) { results.unfold(part.account) }
                .padding(.leading, 48).padding(.vertical, 5).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(results.selected == k ? MS.selBg : .clear))
                .id(k)
        }
        if let e = part.part.error { MailErrorLine(text: "Gmail search failed: \(e)").padding(.horizontal, 12).padding(.vertical, 6) }
        if part.part.signedOut, part.part.results.isEmpty {
            HStack(spacing: 8) {
                Text("Gmail can't be asked for this account until you sign in again."
                     + (part.part.kept.isEmpty ? " Nothing on this Mac matches." : " The \(resultCount(part.part.kept.count)) on this Mac \(part.part.kept.count == 1 ? "is" : "are") still there."))
                if !part.part.kept.isEmpty { MButton("Show Them", kind: .link) { results.showKept(part.account) } }
            }
            .foregroundStyle(MS.ink2).padding(.horizontal, 12).padding(.vertical, 8)
        } else if part.part.results.isEmpty, !part.part.running, part.part.error == nil {
            Text(s.place == .gmail ? "Nothing in this account's Gmail matches." : "Nothing on this Mac matches.")
                .foregroundStyle(MS.muted).padding(.horizontal, 12).padding(.vertical, 8)
        }
    }

    private var selectionBar: some View {
        HStack(spacing: 10) {
            Text("\(results.marked.count) selected").font(MS.font(13, .semibold)).contentTransition(.numericText())
            MButton("Download", icon: "arrow.down.to.line", kind: .primary, help: "Download the selected threads (D)") { results.download(Array(results.marked)) }
            MButton("Clear", kind: .ghost, help: "Clear the selection (esc)") { results.clearMarks() }
        }
        .padding(.horizontal, 14).padding(.vertical, 8).msFloating(radius: 14)
    }

    // MARK: no search yet

    private var empty: some View {
        VStack(spacing: 16) {
            Spacer()
            if results.searchesSeveral {
                HStack(spacing: -6) {
                    ForEach(hub.models.prefix(5), id: \.id) { m in
                        AccountTile(letter: m.accountLetter, color: hub.color(of: m), size: 44)
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(MS.listBg, lineWidth: 2))
                    }
                }
            } else {
                Image(systemName: "magnifyingglass").font(MS.font(24, .medium)).foregroundStyle(MS.accent)
                    .frame(width: 60, height: 60)
                    .background(RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(LinearGradient(colors: [MS.selBg, MS.aiBg], startPoint: .topLeading, endPoint: .bottomTrailing)))
            }
            Text(results.searchesSeveral ? "Search all your accounts" : "Search all your mail").font(MS.font(22, .bold))
            VStack(alignment: .leading, spacing: 10) {
                line("laptopcomputer", "↩", "This Mac", "results while you type")
                line("globe", "⇧↩", "All of Gmail", "for what isn't on this Mac")
            }
            .padding(.top, 2)
            HStack(spacing: 14) {
                tip("from:sam", "a sender")
                tip("has:attachment", "with files")
                tip("before:2026/06/01", "by date")
            }
            .padding(.top, 6)
            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private func line(_ icon: String, _ key: String, _ title: String, _ text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(MS.font(12, .medium)).foregroundStyle(MS.accent).frame(width: 18)
            Kbd(key).frame(width: 38, alignment: .leading)
            Text(title).font(MS.font(13, .semibold)).foregroundStyle(MS.ink).frame(width: 84, alignment: .leading)
            Text(text).foregroundStyle(MS.muted)
        }
    }

    private func tip(_ example: String, _ text: String) -> some View {
        HStack(spacing: 5) {
            Text(example).font(MS.mono(11.5)).foregroundStyle(MS.ink3)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(MS.subtle))
            Text(text).font(MS.small).foregroundStyle(MS.muted)
        }
    }
}

/// Under the last result of one account: Gmail for what isn't here, or how Gmail's answer goes.
struct ResultsEnding: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var results: MailResults
    let search: MailResults.Search
    let none: Bool
    var indent: CGFloat = 48

    var body: some View {
        let s = search, part = s.order.first.flatMap { s.parts[$0] }
        if let e = part?.error { MailErrorLine(text: "Gmail search failed: \(e)").padding(.horizontal, 12).padding(.top, 10) }
        if part?.signedOut == true, part?.results.isEmpty == true, let a = s.order.first, let m = results.model(a) {
            VStack(spacing: 10) {
                Text("Google ended the sign-in").font(MS.font(15, .semibold))
                Text("Gmail can't be asked until you sign in again.").foregroundStyle(MS.muted)
                HStack(spacing: 8) {
                    MButton(m.mail.signingInAgain ? "Waiting for Google…" : "Sign In Again", kind: .primary) { m.mail.signInAgain() }
                    if let n = part?.kept.count, n > 0 { MButton("Show \(resultCount(n)) on This Mac") { results.showKept(a) } }
                }
            }
            .frame(maxWidth: .infinity).padding(.top, 60)
        } else if s.running {
            HStack(spacing: 10) {
                MSSpinner(size: 12)
                Text("Asking Gmail… results appear as they're found.")
            }
            .foregroundStyle(MS.muted).padding(.horizontal, 14).padding(.vertical, 14)
        } else if none, part?.error == nil {
            VStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(MS.font(20, .semibold)).foregroundStyle(MS.muted)
                Text(s.scope != .everywhere && s.count > 0 ? "Nothing here · try All" : (s.place == .gmail ? "Nothing in Gmail matches “\(s.query)”" : "Nothing on this Mac matches “\(s.query)”"))
                    .font(MS.font(15, .semibold)).lineLimit(2).multilineTextAlignment(.center)
                if s.place == .gmail { Text("Gmail matches whole words. Try fewer words, or from:name.").foregroundStyle(MS.muted) } else {
                    Text("It may be in Gmail but not on this Mac yet.").foregroundStyle(MS.muted)
                    MButton("Search All of Gmail", icon: "globe", kind: .primary, help: "Ask Gmail for these words (⇧↩)", key: "⇧↩") { model.enterGmail(s.query) }
                }
            }
            .frame(maxWidth: .infinity).padding(.top, 60)
        } else if s.place == .mac, !none {
            MButton("Not here? Search all of Gmail", icon: "globe", kind: .link, help: "Ask Gmail for these words (⇧↩)", key: "⇧↩") { model.enterGmail(s.query) }
                .padding(.leading, indent).padding(.top, 10)
        }
    }
}

/// One result: who, the subject, the passage with the words, where it is, and what can be done.
struct ResultRowView: View {
    let result: MailResults.Result
    let find: RowFind?
    let selected: Bool
    let marked: Bool
    let showsCheck: Bool
    let status: TrackingState?
    let tracked: Bool
    let place: String
    let toggle: () -> Void
    let act: () -> Void
    @State private var hovering = false

    private var texts: [String] { [result.subject.isEmpty ? "(no subject)" : result.subject, result.from, result.snippet] }

    var body: some View {
        let marks = RowFind.marks(find, texts)
        HStack(alignment: .center, spacing: 12) {
            if showsCheck || marked {
                MSCheckbox(on: marked, action: toggle).transition(.move(edge: .leading).combined(with: .opacity))
            }
            Avatar(name: result.from.isEmpty ? "?" : result.from, email: result.fromEmail, size: 34)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(marks[0])
                        .font(MS.font(13, .semibold))
                        .strikethrough(result.state == .notFound, color: MS.muted)
                        .foregroundStyle(result.state == .notFound ? MS.muted : MS.ink)
                        .lineLimit(1)
                    tag
                    Spacer(minLength: 6)
                    Text(meta).font(MS.small).foregroundStyle(MS.muted).lineLimit(1).fixedSize()
                }
                Group {
                    if result.state == .notFound { Text("Gmail listed this thread but no longer has it.") } else {
                        Text(marks[1]).foregroundColor(MS.ink3) + Text(result.from.isEmpty ? "" : " — ").foregroundColor(MS.ink3) + Text(marks[2])
                    }
                }
                .font(MS.body).foregroundStyle(MS.muted).lineLimit(1)
                if let find, find.inside > 0 { InsidePill(count: find.inside, current: find.current && !find.shows(texts)) }
                if result.state == .downloading { MailProgressBar(fraction: nil).frame(height: 3).frame(maxWidth: 260).padding(.top, 4) }
                if case .failed(let why) = result.state {
                    Text("Download failed: \(why)").font(MS.small).foregroundStyle(MS.danger).lineLimit(2)
                }
            }
            action
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(selected ? MS.selBg : (marked ? MS.subtle : (hovering ? MS.hover : .clear))))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(selected ? MS.selLine : .clear, lineWidth: 1))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(MS.quick, value: hovering)
        .animation(MS.spring, value: result.state)
    }

    private var meta: String {
        let when = result.state == .notFound ? "" : Format.when(result.date)
        return [when, result.messageCount > 1 ? "\(result.messageCount) messages" : "", place].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    @ViewBuilder private var tag: some View {
        if let status { StatusChip(status: status.status) } else if tracked { Chip(text: "Tracked", fg: MS.warn, bg: MS.warnBg) }
        switch result.state {
        case .onThisMac, .notFound: EmptyView()
        case .notDownloaded: if result.filtered { Chip(text: "Filtered out", fg: MS.muted, bg: MS.subtle) }
        case .downloading: Chip(text: "Downloading", fg: MS.accent, bg: MS.selBg)
        case .downloaded: Chip(text: "Downloaded", fg: MS.ok, bg: MS.okBg)
        case .failed: Chip(text: "Failed", fg: MS.danger, bg: MS.dangerBg)
        }
    }

    @ViewBuilder private var action: some View {
        switch result.state {
        case .onThisMac, .downloaded: MButton("Open", help: "Open the email (↩)", action: act)
        case .notDownloaded, .failed: MButton("Download", icon: "arrow.down.to.line", help: "Download the whole thread (↩)", action: act)
        case .downloading: MSSpinner(size: 14).frame(width: 26, height: 26)
        case .notFound: EmptyView()
        }
    }
}

/// "5 matches inside the email" under a row's text; orange when it is the match the person is at.
struct InsidePill: View {
    let count: Int
    var current = false
    var what = "the email"

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass").font(MS.font(9.5, .bold))
            Text(count == 1 ? "1 match inside \(what)" : "\(count) matches inside \(what)").contentTransition(.numericText())
        }
        .font(MS.font(11.5, .semibold)).lineLimit(1).fixedSize()
        .foregroundStyle(current ? MS.markNowText : MS.markText)
        .padding(.horizontal, 7).padding(.vertical, 2)
        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(current ? MS.markNow : MS.mark))
        .padding(.top, 1)
    }
}

/// "3 matches" beside a closed message of the thread.
struct MatchPill: View {
    let count: Int

    var body: some View {
        Text(count == 1 ? "1 match" : "\(count) matches")
            .font(MS.font(11.5, .semibold)).monospacedDigit().lineLimit(1).fixedSize().foregroundStyle(MS.markText)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(MS.mark))
    }
}

extension AppModel {
    /// Where a result is: its tab on this Mac, or whether it is here at all.
    func place(of r: MailResults.Result, in search: MailResults.Place) -> String {
        switch r.state {
        case .notFound: return ""
        case .notDownloaded, .downloading, .failed: return "only in Gmail"
        case .downloaded where search == .gmail, .onThisMac where search == .gmail: return "on this Mac"
        default:
            return place(r.id, labels: r.labels)
        }
    }

    func place(_ id: String, labels: [String]) -> String {
        labels.contains(Gmail.SystemLabel.inbox) ? "inbox" : (tracking.isFinished(id) ? "finished" : "all mail")
    }

    /// Older or newer; the words in the panel follow.
    func goSearch(_ by: Int) { goSearch(to: results.position + by) }

    func goSearch(to i: Int) {
        results.go(to: i)
        if find.isOpen, find.mode == .mail { find.text = results.current?.query ?? "" }
    }

    func enterGmail(_ words: String) {
        find.blur()
        panelResults.search(words, in: .gmail)
    }
}
