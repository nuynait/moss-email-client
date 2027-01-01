import Combine
import MossMailCore
import SwiftUI

// Mail filters (DESIGN.md §43.5): the parts both looks share, then the Terminal look's pane, step and list marks.

// MARK: shared

/// A thin light running along the top of the list while Gmail is asked for the filtered-out mail on screen.
struct FilteredGlow: View {
    /// One for each account of the list.
    let filtered: [FilteredMail]
    let colors: [Color]
    @State private var loading = Set<ObjectIdentifier>()

    var body: some View {
        ZStack {
            if !loading.isEmpty { Glow(colors: colors).transition(.opacity) }
        }
        .frame(height: 2)
        .animation(.easeInOut(duration: 0.25), value: loading.isEmpty)
        .allowsHitTesting(false)
        .onReceive(Publishers.MergeMany(filtered.map { f in f.$loading.map { (ObjectIdentifier(f), $0) } })) { id, on in
            if loading.contains(id) != on { if on { loading.insert(id) } else { loading.remove(id) } }
        }
    }

    /// Core Animation moves it, off the main thread: the list stays as quick as without it.
    private struct Glow: NSViewRepresentable {
        let colors: [Color]

        func makeNSView(context: Context) -> GlowView { GlowView(colors.map { NSColor($0) }) }
        func updateNSView(_ view: GlowView, context: Context) {}

        final class GlowView: NSView {
            private let light = CAGradientLayer()
            private let colors: [NSColor]

            init(_ colors: [NSColor]) {
                self.colors = colors
                super.init(frame: .zero)
                wantsLayer = true
                layer?.masksToBounds = true
                light.startPoint = CGPoint(x: 0, y: 0.5)
                light.endPoint = CGPoint(x: 1, y: 0.5)
                layer?.addSublayer(light)
            }
            required init?(coder: NSCoder) { nil }

            override func layout() {
                super.layout()
                guard bounds.width > 0, light.frame.width != bounds.width * 0.4 else { return }
                effectiveAppearance.performAsCurrentDrawingAppearance { light.colors = colors.map(\.cgColor) }
                let w = bounds.width * 0.4
                light.frame = CGRect(x: -w, y: 0, width: w, height: bounds.height)
                let run = CABasicAnimation(keyPath: "position.x")
                run.fromValue = -w / 2
                run.toValue = bounds.width + w / 2
                run.duration = 1.25
                run.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                run.repeatCount = .infinity
                light.add(run, forKey: "run")
            }
        }
    }
}

extension View {
    /// Tells the live rows which dates are on screen, and keeps the list where it is when they come in further up.
    func liveRows(_ filtered: [FilteredMail], rows: [ListRow], proxy: ScrollViewProxy) -> some View {
        modifier(LiveRows(filtered: filtered, rows: rows, proxy: proxy))
    }
}

private struct LiveRows: ViewModifier {
    /// One for each account of the list; the list redraws with them.
    let filtered: [FilteredMail]
    let rows: [ListRow]
    let proxy: ScrollViewProxy
    /// Not `@State` values: a scroll must not redraw the list.
    @State private var seen = Seen()

    final class Seen { var ids: [String] = [] }

    func body(content: Content) -> some View {
        content
            .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.4) { ids in
                seen.ids = ids
                if on { report() }
            }
            .onChange(of: on) { _, on in if on { report() } }
            .onChange(of: filtered.reduce(0) { $0 + $1.arrivals }) { _, _ in
                // Further down the list: the first mail on screen stays the first one.
                guard let one = filtered.first(where: \.on), !one.atTop, let first = seen.ids.first else { return }
                proxy.scrollTo(first, anchor: .top)
            }
    }

    private var on: Bool { filtered.contains(where: \.on) }

    private func report() { let (a, b) = dates; for f in filtered where f.on { f.showing(newest: a, oldest: b) } }

    private var dates: (newest: Date?, oldest: Date?) {
        let shown = Set(seen.ids)
        guard let first = rows.firstIndex(where: { shown.contains($0.id) }), let last = rows.lastIndex(where: { shown.contains($0.id) }) else {
            // Nothing known yet: the first screenful.
            return (nil, rows.count > 15 ? rows[14].row.lastDate : nil)
        }
        return (first == 0 ? nil : rows[first].row.lastDate, last >= rows.count - 1 ? nil : rows[last].row.lastDate)
    }
}

extension AppModel {
    /// `f` works here: All Mail or a Gmail search, with a filter that has skip download on.
    var canShowFiltered: Bool {
        guard mail.accountState == .ready, hasFilteredMail, case .tab(let n) = screen else { return false }
        return n == 8 ? results.current?.place == .gmail : n == 6 && link == nil && groupView == nil
    }
    var filteredShown: Bool { currentTab == 8 ? results.showsFiltered : showsFilteredMail }

    /// Bare keys in the Mail look's Settings window, for the panes that have them.
    func settingsWindowKey(_ chars: String, isReturn: Bool) -> Bool {
        let tab = settingsTab.title
        guard settingsWindowAction(chars, isReturn: isReturn) else { return false }
        AppLog.info("key", "settings \(tab) · \(isReturn ? "↩" : chars == " " ? "space" : chars)")
        return true
    }

    private func settingsWindowAction(_ chars: String, isReturn: Bool) -> Bool {
        if signOutAsk != nil { handleSignOut(chars: chars, isEscape: false, isReturn: isReturn); return true }
        if hub.removedAsk != nil { hub.handleRemovedAsk(isEscape: false, isReturn: isReturn); return true }
        if settingsTab.pane == .accounts {
            if let n = Int(chars), SettingsTab.accountParts.indices.contains(n - 1) { settingsTab = SettingsTab.accountParts[n - 1]; return true }
            if settingsTab != .mailFilters, chars != "x" || accountId == nil {
                return accountsKey(chars, row: hub.models.firstIndex { $0 === self } ?? 0) { [hub] i in
                    if hub.models.indices.contains(i) { MailSettingsWindow.follow(hub.models[i]) }
                }
            }
        }
        switch settingsTab {
        case .mailFilters: return mail.filters.handleKey(chars, isReturn: isReturn)
        case .diagnostics: return diagnosticsKey(chars)
        case .accounts, .account, .notifications, .signatures, .agentAccess:
            if chars == "x" { askSignOut(); return true }
            return false
        case .general where chars == "l": LoginItem.shared.toggle(); return true
        case .general where chars == "u": Updates.shared.press(); return true
        case .general where chars == "a": toggleAutomaticUpdates(); return true
        case .general where chars == "o": openLibrary(); return true
        case .general where chars == "n": newLibrary(); return true
        case .general where chars == "b": backUpLibrary(); return true
        default: return false
        }
    }
}

// MARK: Terminal look

/// `f` in the list's header: whether the filtered-out mail shows.
struct FilteredHint: View {
    @EnvironmentObject private var all: AllAccounts
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController

    var body: some View {
        if model.hasFilteredMail {
            HStack(spacing: 6) {
                Text("│").foregroundStyle(Theme.separator)
                KeyHint("f", label: model.showsFilteredMail ? "hide filtered-out mail" : "show filtered-out mail")
                if model.showsFilteredMail, let p = model.hub.shown.lazy.compactMap(\.mail.filtered.problem).first { Text(p).font(Theme.mono(13)).foregroundStyle(Theme.redSoft).lineLimit(1) }
            }
        }
    }
}

struct SearchFilteredHint: View {
    @ObservedObject var filters: MailFilterCenter
    @ObservedObject var results: MailResults

    var body: some View {
        if filters.set.gmailQuery != nil, results.current?.place == .gmail {
            KeyHint("f", label: results.showsFiltered ? "hide filtered-out" : "show filtered-out").fixedSize()
            Text("│").foregroundStyle(Theme.separator)
        }
    }
}

/// The STATUS column of a row that is only in Gmail.
struct FilteredTag: View {
    @EnvironmentObject private var mail: MailController
    let id: String
    let selected: Bool

    var body: some View { Live(filtered: mail.filtered, id: id, selected: selected) }

    private struct Live: View {
        @ObservedObject var filtered: FilteredMail
        let id: String
        let selected: Bool

        var body: some View {
            switch filtered.downloads[id] {
            case .running:
                HStack(spacing: 6) { Spinner(); Text("downloading…") }.font(Theme.mono(12.5)).foregroundStyle(Theme.amberLight)
            case .failed(let why):
                StateTag(text: "NOT DOWNLOADED", fg: Theme.redSoft, bg: Theme.panelRaised, border: Theme.separator)
                Text(why).font(Theme.mono(12.5)).foregroundStyle(Theme.redSoft).lineLimit(1)
            case nil:
                StateTag(text: "NOT DOWNLOADED", fg: Theme.dim, bg: Theme.panelRaised, border: Theme.separator)
                if selected { KeyHint("↩", label: "download it").font(Theme.mono(12.5)) }
            }
        }
    }
}

/// Settings → Mail filters.
struct FiltersPane: View {
    @EnvironmentObject private var mail: MailController
    @ObservedObject var filters: MailFilterCenter

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Your Gmail filters that skip the inbox. With skip download on, a filter's mail isn't downloaded to this Mac. Nothing changes in Gmail: the mail is still there, and your filters keep working.")
                .font(Theme.mono(13)).foregroundStyle(Theme.dim).lineSpacing(3)
            if mail.account == nil {
                Text("sign in first · filters belong to an account").font(Theme.mono(13)).foregroundStyle(Theme.dimmer)
            } else {
                HStack(spacing: 10) {
                    KeyCap("a")
                    Text(filters.set.on ? "[x]" : "[ ]").foregroundStyle(filters.set.on ? Theme.amber : Theme.faint)
                    Text("skip download for the filters below").foregroundStyle(Theme.bright)
                    if !filters.set.on { Text("· off: all new mail downloads").foregroundStyle(Theme.dimmer) }
                }
                .font(Theme.mono(13.5))
                FiltersTable(filters: filters, showsCursor: true)
                CleanUpLine(filters: filters)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Always downloaded: tracked threads, mail in the inbox, and threads where any message matches no filter.")
                    Text("Switched off: new mail downloads from then on, older mail isn't fetched.")
                    Text("f in 6:all and 8:search shows mail that wasn't downloaded.")
                    HStack(spacing: 8) { Text(filters.readLine); KeyHint("r", label: "read again"); KeyHint("o", label: "open Gmail's filters") }.padding(.top, 4)
                }
                .font(Theme.mono(12.5)).foregroundStyle(Theme.dimmer)
            }
        }
        .onAppear { filters.refresh() }
    }
}

struct FiltersTable: View {
    @ObservedObject var filters: MailFilterCenter
    let showsCursor: Bool

    var body: some View {
        let set = filters.set
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text("").frame(width: 24)
                Text("GMAIL FILTER THAT SKIPS THE INBOX").frame(maxWidth: .infinity, alignment: .leading)
                Text("LABEL").frame(width: 170, alignment: .leading)
                Text("SKIP DOWNLOAD").frame(width: 170, alignment: .leading)
            }
            .font(Theme.mono(11.5)).foregroundStyle(Theme.faint).padding(.vertical, 7)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
            if set.filters.isEmpty {
                Text(filters.reading ? "reading your Gmail filters…" : "no Gmail filter skips the inbox · everything from the last 90 days downloads")
                    .font(Theme.mono(13)).foregroundStyle(Theme.dimmer).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(Array(set.filters.enumerated()), id: \.element.id) { i, f in
                let ticked = set.isTicked(f), skips = set.on && ticked, here = showsCursor && filters.row == i
                HStack(spacing: 0) {
                    Text(here ? "›" : " ").foregroundStyle(Theme.amber).frame(width: 24, alignment: .leading)
                    Text(f.title).foregroundStyle(Theme.bright).lineLimit(1).truncationMode(.middle)
                        .padding(.trailing, 12).frame(maxWidth: .infinity, alignment: .leading)
                    Text(f.labelNames.joined(separator: ", ")).foregroundStyle(Theme.dim).lineLimit(1).frame(width: 170, alignment: .leading)
                    HStack(spacing: 10) {
                        Text(ticked ? "[x]" : "[ ]").foregroundStyle(skips ? Theme.amber : Theme.faint)
                        Text(skips ? "not downloaded" : "downloads").foregroundStyle(skips ? Theme.dim : Theme.green)
                    }
                    .frame(width: 170, alignment: .leading)
                }
                .font(Theme.mono(13.5)).padding(.vertical, 8)
                .background(here ? Theme.panelRaised.opacity(0.55) : .clear)
                .overlay(alignment: .bottom) { Rectangle().fill(Theme.rowBorder).frame(height: 1) }
                .contentShape(Rectangle())
                .onTapGesture { filters.row = i; if set.on { filters.tick(f.id, !ticked) } }
            }
        }
    }
}

private struct CleanUpLine: View {
    @ObservedObject var filters: MailFilterCenter

    var body: some View {
        HStack(spacing: 10) {
            if let job = filters.job {
                Text(MailFilterCenter.words(job)).foregroundStyle(color(job.phase)).lineLimit(1)
                switch job.phase {
                case .looking, .removing:
                    let n = Int((job.fraction * 24).rounded())
                    Text(String(repeating: "█", count: n) + String(repeating: "░", count: 24 - n)).foregroundStyle(Theme.amber)
                    Text("\(Int(job.fraction * 100)) %").foregroundStyle(Theme.dim)
                    KeyHint(".", label: "stop")
                case .ask:
                    Text("they stay in Gmail").foregroundStyle(Theme.dim)
                    KeyHint("y", label: "remove"); Text("any other key: keep").foregroundStyle(Theme.dimmer)
                default: EmptyView()
                }
            } else {
                KeyHint("c", label: "clean up this one"); KeyHint("⇧C", label: "clean up all")
                Text("· removes the mail they already brought to this Mac · it stays in Gmail").foregroundStyle(Theme.dimmer)
            }
            Spacer(minLength: 0)
        }
        .font(Theme.mono(13)).frame(height: 24)
    }

    private func color(_ p: MailFilterCenter.CleanUp.Phase) -> Color {
        switch p {
        case .ask: return Theme.orange
        case .failed: return Theme.red
        case .done: return Theme.green
        default: return Theme.text
        }
    }
}

/// Shown once after sign-in, before the first download.
struct FiltersStepView: View {
    @EnvironmentObject private var mail: MailController
    @EnvironmentObject private var model: AppModel
    @ObservedObject var filters: MailFilterCenter
    @ObservedObject private var login = LoginItem.shared

    var body: some View {
        CenteredPanel(width: 860) {
            Text("MAIL FILTERS").font(Theme.mono(15, .semibold)).foregroundStyle(Theme.amber).kerning(1)
            Text("Signed in as \(mail.account?.email ?? "?"). Skip the download of mail that skips your inbox?")
                .font(Theme.mono(16, .medium)).foregroundStyle(Theme.bright)
            Text("These are your Gmail filters that skip the inbox. With skip download on, a filter's mail isn't downloaded to this Mac. Nothing changes in Gmail: the mail is still there, your filters keep working, and f in 6:all shows it here.")
                .font(Theme.mono(13)).foregroundStyle(Theme.dim).lineSpacing(4)
            FiltersTable(filters: filters, showsCursor: true)
            if !model.isAdding { HStack(spacing: 10) {
                KeyCap("l")
                Text(login.on ? "[x]" : "[ ]").foregroundStyle(login.on ? Theme.amber : Theme.dim)
                Text("Open MOSS Mail at login").foregroundStyle(Theme.bright)
                Text(login.error ?? "it waits in the menu bar, so new mail is there when you need it")
                    .foregroundStyle(login.error == nil ? Theme.dimmer : Theme.red)
            }
            .font(Theme.mono(13)).padding(.top, 4) }
            HStack(spacing: 10) {
                Text("↩  Start the first download").font(Theme.mono(14, .semibold)).foregroundStyle(Theme.background)
                    .padding(.horizontal, 16).padding(.vertical, 8).background(Theme.amber)
                KeyHint("space", label: "skip download"); KeyHint("a", label: "all"); KeyHint("o", label: "Gmail's filters"); KeyHint("r", label: "read again")
                KeyHint("h", label: "guide")
            }
            TerminalFinishLater()
            Text("You can change both any time in Settings.").font(Theme.mono(12.5)).foregroundStyle(Theme.faint)
        }
    }
}
