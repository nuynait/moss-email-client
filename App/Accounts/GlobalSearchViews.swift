import MossMailCore
import SwiftUI

// The global search (GlobalSearch.swift, DESIGN.md §46) in both looks: its tab, its page, and the way back to it.

private func resultCount(_ n: Int) -> String { n == 1 ? "1 result" : "\(n) results" }

// MARK: Mail look

/// "Global Search 9 ×" in the title bar, where Search is otherwise.
struct MailGlobalTab: View {
    @ObservedObject var search: GlobalSearch
    let on: Bool

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "globe").font(MS.font(11.5, .medium))
            Text("Global Search")
            if let s = search.current { Text("\(s.count)").fontWeight(.regular).foregroundStyle(on ? MS.muted : MS.accent).contentTransition(.numericText()) }
            Button { search.close() } label: {
                Image(systemName: "xmark").font(MS.font(9, .bold)).frame(width: 18, height: 18).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Close the global search (⇧X on its page)").accessibilityLabel("Close Global Search")
        }
        .foregroundStyle(on ? MS.ink : MS.accent)
    }
}

struct MailGlobalPage: View {
    @EnvironmentObject private var hub: AccountHub
    @EnvironmentObject private var model: AppModel
    @ObservedObject var search: GlobalSearch
    @Namespace private var ns

    var body: some View {
        VStack(spacing: 0) {
            if let s = search.current {
                header(s)
                results(s)
            } else { empty }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(MS.listBg)
        .overlay(alignment: .bottom) {
            if !search.marked.isEmpty { selectionBar.padding(.bottom, 18).transition(.move(edge: .bottom).combined(with: .opacity)) }
        }
        .animation(MS.spring, value: search.marked.isEmpty)
        .animation(MS.quick, value: search.only)
    }

    private func header(_ s: GlobalSearch.Search) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            MailGlobalField(search: search, big: false)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("“\(s.query)”").font(MS.font(22, .bold)).lineLimit(1)
                Text(summary(s)).foregroundStyle(MS.muted).lineLimit(1).contentTransition(.numericText())
                Spacer()
                history
                MButton("Close Global Search", icon: "xmark", kind: .link, help: "The search page is this account's own again (⇧X)") { search.close() }
            }
            HStack(spacing: 10) {
                filter(s)
                if s.running {
                    MButton("Stop", icon: "xmark", help: "Stop; what was found stays (.)") { search.stop() }
                } else if s.stopped {
                    Text("Stopped · what was found stays").font(MS.small).foregroundStyle(MS.danger)
                    MButton("Search Again", icon: "arrow.clockwise") { search.run(s.query, in: s.place) }
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 32).padding(.top, 18).padding(.bottom, 8)
        .frame(maxWidth: 1060).frame(maxWidth: .infinity)
    }

    private func summary(_ s: GlobalSearch.Search) -> String {
        if s.place == .gmail { return "\(resultCount(s.count)) in all of Gmail" + (s.running ? " so far" : "") }
        let n = s.parts.values.filter { !$0.results.isEmpty }.count
        return "\(resultCount(s.count)) on this Mac" + (n > 0 ? ", in \(n) account\(n == 1 ? "" : "s")" : "")
    }

    private var history: some View {
        Menu {
            ForEach(Array(search.history.enumerated()), id: \.element.id) { i, h in
                Button("\(i == search.position ? "✓ " : "")\(h.query) — \(resultCount(h.count))\(h.place == .gmail ? " in Gmail" : "")") { search.go(to: i) }
            }
        } label: {
            HStack(spacing: 5) { Image(systemName: "clock.arrow.circlepath"); Text("History") }.font(MS.font(13, .medium)).foregroundStyle(MS.ink2)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().tint(MS.ink2).help("The last 10 global searches ([ and ])")
    }

    /// All accounts, or one of them.
    private func filter(_ s: GlobalSearch.Search) -> some View {
        HStack(spacing: 2) {
            choice(nil, on: search.only == nil) { Text("All accounts"); Text("\(s.count)").foregroundStyle(MS.muted) }
            ForEach(s.order, id: \.self) { a in
                if let m = hub.model(a), let p = s.parts[a] {
                    choice(a, on: search.only == a) {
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
            .contentShape(Rectangle()).onTapGesture { withAnimation(MS.spring) { search.show(only: account) } }
    }

    private func results(_ s: GlobalSearch.Search) -> some View {
        let words = MailSearchHighlight.words(s.query), checks = !search.marked.isEmpty
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(search.sections) { part in
                        strip(part)
                        ForEach(part.shown) { r in row(r, part, words: words, checks: checks, place: s.place) }
                        note(part, s)
                    }
                }
                .padding(.horizontal, 32).padding(.top, 4).padding(.bottom, 80)
                .frame(maxWidth: 1060).frame(maxWidth: .infinity)
            }
            .onChange(of: search.selected) { _, k in if let k { withAnimation(MS.quick) { proxy.scrollTo(k) } } }
        }
    }

    private func strip(_ part: GlobalSearch.Section) -> some View {
        let color = hub.color(of: part.model)
        return HStack(spacing: 9) {
            AccountTile(letter: part.model.accountLetter, color: color)
            Text(part.model.accountTitle).font(MS.font(13, .bold)).foregroundStyle(color.text)
            Text(part.model.mail.account?.email ?? "").foregroundStyle(MS.ink2).truncationMode(.middle)
            if part.model === model { Text("· on screen now").foregroundStyle(MS.ink3) }
            Spacer(minLength: 8)
            if part.part.signedOut {
                Text("Google ended the sign-in").foregroundStyle(MS.danger)
                MButton(part.model.mail.signingInAgain ? "Waiting for Google…" : "Sign In Again") { part.model.mail.signInAgain() }
            } else if part.part.running {
                MSSpinner(size: 11)
                Text(search.current?.place == .gmail ? "Asking Gmail…" : "Searching…").foregroundStyle(MS.ink2)
                if !part.part.results.isEmpty { Text("\(part.part.results.count) so far").fontWeight(.semibold) }
            } else { Text("\(part.part.results.count)").fontWeight(.semibold) }
        }
        .font(MS.body).lineLimit(1)
        .padding(.leading, 7).padding(.trailing, 12).frame(height: 34)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(color.soft))
        .padding(.top, 8).padding(.bottom, 2)
        .accessibilityAddTraits(.isHeader)
    }

    private func row(_ r: GlobalSearch.Result, _ part: GlobalSearch.Section, words: [String], checks: Bool, place: GlobalSearch.Place) -> some View {
        let k = GlobalSearch.Key(account: part.account, id: r.id)
        return MailSearchRow(result: r, words: words, selected: search.selected == k, marked: search.marked.contains(k), showsCheck: checks,
                             tracked: part.model.mail.isTracked(labels: r.labels), place: place == .gmail ? r.mailPlace : nil,
                             toggle: { search.toggleMark(k) }, act: { search.act(k) })
            .id(k)
            .onTapGesture { search.select(k) }
            .simultaneousGesture(TapGesture(count: 2).onEnded { search.act(k) })
    }

    @ViewBuilder private func note(_ part: GlobalSearch.Section, _ s: GlobalSearch.Search) -> some View {
        let k = GlobalSearch.Key(account: part.account, id: "")
        if part.hidden > 0 {
            MButton("Show \(part.hidden) more in \(part.model.accountTitle)", icon: "chevron.down", kind: .link) { search.unfold(part.account) }
                .padding(.leading, 48).padding(.vertical, 5).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(search.selected == k ? MS.selBg : .clear))
                .id(k)
        }
        if let e = part.part.error { MailErrorLine(text: "Gmail search failed: \(e)").padding(.horizontal, 12).padding(.vertical, 6) }
        if part.part.signedOut, part.part.results.isEmpty {
            HStack(spacing: 8) {
                Text("Gmail can't be asked for this account until you sign in again."
                     + (part.part.kept.isEmpty ? " Nothing on this Mac matches." : " The \(resultCount(part.part.kept.count)) on this Mac \(part.part.kept.count == 1 ? "is" : "are") still there."))
                if !part.part.kept.isEmpty { MButton("Show Them", icon: "chevron.down", kind: .link) { search.showKept(part.account) } }
            }
            .foregroundStyle(MS.ink2).padding(.horizontal, 12).padding(.vertical, 8)
        } else if part.part.results.isEmpty, !part.part.running, part.part.error == nil {
            Text(s.place == .gmail ? "Nothing in this account's Gmail matches." : "Nothing on this Mac matches. ⇧↩ asks Gmail.")
                .foregroundStyle(MS.muted).padding(.horizontal, 12).padding(.vertical, 8)
        }
    }

    private var selectionBar: some View {
        HStack(spacing: 10) {
            Text("\(search.marked.count) selected").font(MS.font(13, .semibold))
            MButton("Download", icon: "arrow.down.circle", kind: .primary, help: "Download the selected threads (D)") { search.download(Array(search.marked)) }
            MButton("Clear", kind: .ghost) { search.marked = [] }
        }
        .padding(.horizontal, 14).padding(.vertical, 8).msFloating(radius: 14)
    }

    private var empty: some View {
        VStack(spacing: 16) {
            Spacer()
            HStack(spacing: -6) {
                ForEach(hub.models.prefix(5), id: \.id) { m in
                    AccountTile(letter: m.accountLetter, color: hub.color(of: m), size: 44)
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(MS.listBg, lineWidth: 2))
                }
            }
            Text("Search all your accounts").font(MS.font(22, .bold))
            Text("The results say which account they are from, and open there.").foregroundStyle(MS.muted)
            MailGlobalField(search: search, big: true).frame(width: 560).padding(.top, 6)
            Text("It stays in the title bar of every account until you close it.").font(MS.small).foregroundStyle(MS.faint)
            MButton("Close Global Search", icon: "xmark", kind: .link, help: "⇧X") { search.close() }
            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

/// The words: `↩` this Mac, `⇧↩` all of Gmail, in every account. The place on screen is the filled one.
struct MailGlobalField: View {
    @ObservedObject var search: GlobalSearch
    let big: Bool
    @FocusState private var focused: Bool

    var body: some View {
        let gmail = search.current?.place == .gmail
        let none = search.draft.trimmingCharacters(in: .whitespaces).isEmpty
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(MS.font(big ? 15 : 13, .medium)).foregroundStyle(MS.muted)
            TextField("", text: $search.draft, prompt: Text("Search every account").foregroundStyle(MS.faint))
                .textFieldStyle(.plain).font(MS.font(big ? 15 : 14, .medium)).focused($focused)
            if !focused && !big { Kbd("/").opacity(0.8) }
            MButton("This Mac", icon: "laptopcomputer", kind: gmail ? .normal : .primary, help: "Search the mail on this Mac (↩)", key: "↩") {
                search.run(search.draft, in: .mac); focused = false
            }
            .disabled(none)
            MButton("All of Gmail", icon: "globe", kind: gmail ? .primary : .normal, help: "Ask Gmail, for every account (⇧↩)", key: "⇧↩") {
                search.run(search.draft, in: .gmail); focused = false
            }
            .disabled(none)
        }
        .padding(.leading, 12).padding(.trailing, 5).frame(height: big ? 44 : 38)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(MS.field))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(focused ? MS.btn : MS.line2, lineWidth: 1))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(MS.selBg, lineWidth: focused ? 3 : 0).padding(-3))
        .animation(MS.quick, value: focused)
        .refocus($focused, on: search.focusTick, blur: search.blurTick)
    }
}

// MARK: Terminal look

/// "8:global 9" in the top bar, where search is otherwise.
struct TerminalGlobalTab: View {
    @ObservedObject var search: GlobalSearch
    let on: Bool

    var body: some View {
        Text("8:global" + (search.current.map { " \($0.count)" } ?? "")).foregroundStyle(on ? Theme.background : Theme.blue)
    }
}

struct TerminalGlobalPage: View {
    @EnvironmentObject private var hub: AccountHub
    @EnvironmentObject private var model: AppModel
    @ObservedObject var search: GlobalSearch
    @StateObject private var tail = ScrollTail()

    var body: some View {
        VStack(spacing: 0) {
            header
            if let s = search.current {
                filter(s)
                if s.stopped {
                    Text("■ STOPPED BY YOU · the results found before that stay below").font(Theme.mono(12.5, .semibold)).foregroundStyle(Theme.red)
                        .padding(.horizontal, 20).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading).background(Theme.redBackground)
                }
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(search.sections) { part in
                                strip(part)
                                ForEach(part.shown) { r in row(r, part) }
                                note(part, s)
                            }
                            ScrollTailSpacer(tail: tail)
                        }
                    }
                    .onChange(of: search.selected) { _, k in if let k { withAnimation(.linear(duration: 0.08)) { proxy.scrollTo(k) } } }
                    .vimScroll(tail, proxy: proxy, command: model.scrollCommand) { search.selected }
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Text("search every account at once").foregroundStyle(Theme.bright)
                    HStack(spacing: 8) { KeyHint("↩", label: "the mail on this Mac ·"); KeyHint("⇧↩", label: "all of Gmail, for each account") }
                    Text("it stays here as 8:global in every account until X closes it").foregroundStyle(Theme.dim)
                    Spacer()
                }
                .font(Theme.mono(13.5)).padding(20).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Text("GLOBAL SEARCH").font(Theme.mono(15, .semibold)).foregroundStyle(Theme.amber)
            TerminalGlobalField(search: search)
            if let s = search.current {
                Text(s.place == .gmail ? "all of Gmail" : "this Mac").font(Theme.mono(12.5)).foregroundStyle(Theme.blue)
                    .padding(.horizontal, 8).padding(.vertical, 2).overlay(Rectangle().stroke(Color(hex: 0x2F4A66), lineWidth: 1))
                if s.running { Spinner(); KeyHint(".", label: "stop").font(Theme.mono(12.5)) }
                Text(resultCount(s.count) + (s.running ? " so far" : "")).font(Theme.mono(13)).foregroundStyle(Theme.dimmer)
            }
            Spacer()
            if search.history.count > 1 {
                KeyHint("[", label: "older")
                Text("\(search.position + 1) of \(search.history.count)").font(Theme.mono(13, .semibold)).foregroundStyle(Theme.text)
                KeyHint("]", label: "newer")
            }
            KeyHint("X", label: "close global search").fixedSize()
        }
        .lineLimit(1).padding(.horizontal, 20).frame(height: 50)
    }

    private func filter(_ s: GlobalSearch.Search) -> some View {
        HStack(spacing: 14) {
            KeyHint("v", label: "")
            Text("all \(s.count)").foregroundStyle(search.only == nil ? Theme.background : Theme.dim)
                .padding(.horizontal, 6).background(search.only == nil ? Theme.amber : .clear).onTapGesture { search.show(only: nil) }
            ForEach(s.order, id: \.self) { a in
                if let m = hub.model(a), let p = s.parts[a] {
                    Text("\(m.accountTitle) \(p.running && p.results.isEmpty || p.signedOut ? "–" : "\(p.results.count)")")
                        .foregroundStyle(search.only == a ? Theme.background : hub.color(of: m).terminal)
                        .padding(.horizontal, 6).background(search.only == a ? hub.color(of: m).terminal : .clear)
                        .onTapGesture { search.show(only: a) }
                }
            }
            Spacer(minLength: 0)
        }
        .font(Theme.mono(13)).lineLimit(1).padding(.horizontal, 20).frame(height: 28)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
    }

    private func strip(_ part: GlobalSearch.Section) -> some View {
        HStack(spacing: 10) {
            Text(part.model.accountTitle.uppercased()).font(Theme.mono(13, .semibold)).foregroundStyle(hub.color(of: part.model).terminal)
            Text(part.model.mail.account?.email ?? "").foregroundStyle(Theme.dim)
            if part.model === model { Text("· on screen now").foregroundStyle(Theme.dimmer) }
            Spacer()
            if part.part.signedOut {
                Text("Google ended the sign-in").foregroundStyle(Theme.red)
                Text("sign in again").foregroundStyle(Theme.amber).onTapGesture { part.model.mail.signInAgain() }
            } else if part.part.running { Spinner(); Text(search.current?.place == .gmail ? "asking Gmail…" : "searching…").foregroundStyle(Theme.dimmer) }
            else { Text("\(part.part.results.count)").foregroundStyle(Theme.text) }
        }
        .font(Theme.mono(13)).lineLimit(1).padding(.horizontal, 20).frame(height: 32)
        .background(Theme.panelRaised).overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
    }

    private func row(_ r: GlobalSearch.Result, _ part: GlobalSearch.Section) -> some View {
        let k = GlobalSearch.Key(account: part.account, id: r.id)
        return ResultRow(result: r, selected: search.selected == k, marked: search.marked.contains(k), tracked: part.model.mail.isTracked(labels: r.labels))
            .id(k).onTapGesture { search.select(k) }
    }

    @ViewBuilder private func note(_ part: GlobalSearch.Section, _ s: GlobalSearch.Search) -> some View {
        let k = GlobalSearch.Key(account: part.account, id: "")
        Group {
            if part.hidden > 0 {
                HStack(spacing: 8) {
                    Text(search.selected == k ? "›" : " ").foregroundStyle(Theme.amber)
                    KeyHint("↩", label: "show \(part.hidden) more in \(part.model.accountTitle)")
                }
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()).onTapGesture { search.unfold(part.account) }.id(k)
            }
            if let e = part.part.error { Text("Gmail search failed: \(e)").foregroundStyle(Theme.red) }
            if part.part.signedOut, part.part.results.isEmpty {
                HStack(spacing: 10) {
                    Text("Gmail can't be asked for this account until you sign in again · \(resultCount(part.part.kept.count)) on this Mac").foregroundStyle(Theme.dim)
                    if !part.part.kept.isEmpty { Text("show them").foregroundStyle(Theme.amber).onTapGesture { search.showKept(part.account) } }
                }
            } else if part.part.results.isEmpty, !part.part.running, part.part.error == nil {
                Text(s.place == .gmail ? "nothing in this account's Gmail matches" : "nothing on this Mac matches").foregroundStyle(Theme.dimmer)
            }
        }
        .font(Theme.mono(13)).padding(.horizontal, 20).padding(.vertical, 9).frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct TerminalGlobalField: View {
    @ObservedObject var search: GlobalSearch
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Text("/").foregroundStyle(Theme.amber)
            TextField("", text: $search.draft, prompt: Text("keywords").foregroundStyle(Theme.faint))
                .textFieldStyle(.plain).font(Theme.mono(14)).foregroundStyle(Theme.bright).focused($focused)
            if focused {
                KeyHint("↩", label: "this Mac").font(Theme.mono(12)).fixedSize()
                KeyHint("⇧↩", label: "Gmail").font(Theme.mono(12)).fixedSize()
            } else { KeyHint("/", label: "edit").font(Theme.mono(12)).fixedSize() }
        }
        .padding(.horizontal, 10).frame(minWidth: 240, maxWidth: 460).frame(height: 30)
        .overlay(Rectangle().stroke(focused ? Theme.amber.opacity(0.7) : Theme.border, lineWidth: 1))
        .refocus($focused, on: search.focusTick, blur: search.blurTick)
    }
}
