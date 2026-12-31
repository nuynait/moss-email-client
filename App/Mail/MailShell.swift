import AppKit
import MossMailCore
import SwiftUI

/// The window's root: the Terminal look (ShellView, unchanged) or the Mail look.
struct RootView: View {
    @EnvironmentObject private var look: LookPrefs

    var body: some View {
        if look.current == .terminal {
            ShellView()
        } else {
            MailShell()
        }
    }
}

/// The Mail look's window (DESIGN.md §41): tabs in the title bar, the topic list beside the open thread, and
/// buttons for everything. All keys still go through `AppModel.handle`.
struct MailShell: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var folder: DataFolderMonitor
    @EnvironmentObject private var mail: MailController
    @EnvironmentObject private var look: LookPrefs

    var body: some View {
        // The key hint bar (DESIGN.md §42) runs along the bottom, under the panels and their dimming, so it stays
        // readable while one is open and shows that panel's keys. Settings has none.
        VStack(spacing: 0) {
            window
            if !isSettings {
                // Drawn over a fixed strip: the bar's changes (a pressed cap, new hints) lay out only the bar, and
                // the window's (a thread drawn on j) never lay out the bar.
                Color.clear.frame(height: 30).overlay { MailHintBar() }
            }
        }
        .background(MS.bg)
        .coordinateSpace(name: "mailWindow")
        .overlayPreferenceValue(SwitcherPlace.self, alignment: .topLeading) { MailAccountMenuLayer(x: $0) }
        .ignoresSafeArea()
    }

    private var isSettings: Bool { if case .settings = model.screen { return true }; return false }

    private var window: some View {
        VStack(spacing: 0) {
            MailTitleBar()
                .allowsHitTesting(!model.vimEditing).opacity(model.vimEditing ? 0.5 : 1)
                .zIndex(2)
            if folder.state.isReady && mail.accountState == .ready && mail.showsBanner {
                MailStalledBanner().transition(.move(edge: .top).combined(with: .opacity))
            }
            MailUpdateNote(update: model.hub.update)
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .animation(MS.spring, value: mail.showsBanner)
        .background(MS.bg)
        .foregroundStyle(MS.ink)
        .font(MS.body)
        .tint(MS.btn)
        .overlay(alignment: .bottom) { MailToasts() }
        .overlay { MailComposeOverlays() }
        .overlay { MailFirstDownloadOverlay() }
        .overlay { MailOverlayLayer() }
        .overlay { MailAskingLayer() }
        .overlay { if look.look == nil { MailLookPicker() } }
        .accessibilityHidden(model.imagePreview != nil)
        .onChange(of: folder.state.isReady) { _, ready in if !ready { model.imagePreview = nil } }
    }

    @ViewBuilder private var content: some View {
        if case .settings = model.screen {
            MailSettingsInline()
        } else if !folder.state.isReady || mail.accountState != .ready || model.agentStep {
            MailSetupContent()
        } else {
            MailWorkspace(peek: model.peek)
        }
    }
}

// MARK: title bar

/// Height of the title bar; the traffic lights are centred in it (the window has an empty unified toolbar).
let mailTitleBarHeight: CGFloat = 52

struct MailTitleBar: View {
    @EnvironmentObject private var hub: AccountHub
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var folder: DataFolderMonitor
    @EnvironmentObject private var mail: MailController
    @EnvironmentObject private var look: LookPrefs
    @Namespace private var tabNS

    var body: some View {
        HStack(spacing: 10) {
            Color.clear.frame(width: look.trafficLightsEnd > 0 ? look.trafficLightsEnd + 6 : 6, height: 1)
            MailAccountSwitcher()
            if ready {
                IconButton(icon: "sidebar.left", help: look.showList ? "Hide the topic list (⌃⌘S)" : "Show the topic list beside the thread (⌃⌘S)",
                           on: look.showList) {
                    withAnimation(MS.spring) { look.showList.toggle() }
                }
            }
            tabs
            Spacer(minLength: 8)
            if ready && model.currentTab != 8 { MailSearchBox(search: mail.searchText).frame(minWidth: 120, idealWidth: 240, maxWidth: 260) }
            UpdatePill()
            // While another account is set up, the one that was open goes on and says so.
            if model.setupUnfinished, let back = model.hub.before(model) {
                MailFetchStatus(account: back.accountTitle).accountEnvironment(back, model.hub).layoutPriority(-1)
            } else {
                MailFetchStatus().layoutPriority(-1)
            }
            MailMoreMenu()
        }
        .padding(.trailing, 12)
        .frame(height: mailTitleBarHeight)
        .background { ZStack { MS.titleBg; WindowDragArea() } }
        .overlay(alignment: .bottom) { Rectangle().fill(MS.line).frame(height: 1) }
    }

    private var ready: Bool { folder.state.isReady && mail.accountState == .ready && !model.agentStep }

    private var isSettings: Bool { if case .settings = model.screen { return true }; return false }

    private var tabs: some View {
        HStack(spacing: 2) {
            ForEach(Array(MailTabs.titles.enumerated()), id: \.offset) { i, name in
                let n = i + 1
                let on = model.currentTab == n && !isSettings && ready
                HStack(spacing: 5) {
                    if n == 8, hub.globalOpen { MailGlobalTab(search: hub.global, on: on) } else {
                        Text(name)
                        if let c = count(n) {
                            Text("\(c)").foregroundStyle(MS.muted).fontWeight(.regular).contentTransition(.numericText())
                        }
                    }
                }
                .font(MS.font(13, on ? .semibold : .medium))
                .foregroundStyle(on ? MS.ink : MS.ink3)
                .lineLimit(1).fixedSize()
                .padding(.horizontal, 10).frame(height: 26)
                .background {
                    if on {
                        RoundedRectangle(cornerRadius: 7, style: .continuous).fill(MS.tabOn)
                            .shadow(color: .black.opacity(0.1), radius: 1, y: 1)
                            .matchedGeometryEffect(id: "tab", in: tabNS)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { if ready { withAnimation(MS.spring) { model.goTab(n) } } }
                .help(n == 8 && hub.globalOpen ? "Global search (8 or ⌘⇧F)" : "\(name) (\(n))")
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(MS.subtle))
        .opacity(ready ? 1 : 0.45)
        .animation(MS.spring, value: model.currentTab)
    }

    private func count(_ n: Int) -> Int? {
        guard ready else { return nil }
        switch n {
        case 1: return mail.inboxTopics == 0 ? nil : mail.inboxTopics
        case 2: return model.tracking.openCount == 0 ? nil : model.tracking.openCount
        case 3: return model.tracking.followUpCount == 0 ? nil : model.tracking.followUpCount
        case 4: return model.draftList.isEmpty ? nil : model.draftList.count
        case 7:
            let live = mail.sessions.sessions.filter(mail.sessions.isLive).count
            return live == 0 ? nil : live
        default: return nil
        }
    }
}

enum MailTabs {
    static let titles = ["Inbox", "Tracked", "Waiting", "Drafts", "Sent", "All mail", "Sessions", "Search", "Finished"]
}

/// The search box in the title bar: types into the current list's local search (`/`); ⇧↩ searches all of Gmail.
struct MailSearchBox: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController
    @ObservedObject var search: SearchText
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").font(MS.font(12, .medium)).foregroundStyle(MS.muted)
            TextField("", text: $search.text, prompt: Text(model.hub.several ? "Search \(model.accountTitle)" : "Search mail").foregroundStyle(MS.muted))
                .textFieldStyle(.plain)
                .font(MS.body)
                .focused($focused)
                .onChange(of: search.text) { _, q in
                    // Typing starts the search (a click alone changes nothing): on the current list, or on the last
                    // list when another tab is showing.
                    if !mail.searchActive, !q.isEmpty { begin() }
                    if mail.searchActive { mail.runLocalSearchSoon() }
                }
            if mail.searchActive {
                Button {
                    mail.endLocalSearch()
                    focused = false
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(MS.faint)
                }
                .buttonStyle(.plain).help("Clear the search (esc)")
            } else if !focused {
                Kbd("/").opacity(0.8)
            }
        }
        .padding(.horizontal, 10).frame(height: 30)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(MS.field))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(focused ? MS.btn : MS.line2, lineWidth: 1))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(MS.selBg, lineWidth: focused ? 3 : 0).padding(-3))
        .animation(MS.quick, value: focused)
        .overlay(alignment: .topTrailing) {
            if focused && !search.text.isEmpty {
                MailSearchSuggestions(query: search.text) { focused = false }
                    .msFloating(radius: 12)
                    .offset(y: 38)
                    .transition(.opacity.combined(with: .offset(y: -4)))
            }
        }
        .animation(MS.quick, value: focused && !search.text.isEmpty)
        .onChange(of: mail.searchActive) { _, active in
            if active && mail.searchFocusOnAppear { focused = true; mail.searchFocusOnAppear = false }
            if !active { focused = false }
        }
        .onAppear {
            if mail.searchActive && mail.searchFocusOnAppear { focused = true; mail.searchFocusOnAppear = false }
        }
        // When the screen changes, the view that had the keys goes away and SwiftUI hands focus to the first field,
        // this box; the keys belong to the new screen unless a search is running.
        .onChange(of: model.screen) { _, _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                if focused, !mail.searchActive, mail.localQuery.isEmpty { focused = false }
            }
        }
        .refocus($focused, on: mail.searchFocusTick, blur: mail.searchBlurTick)
    }

    private func begin() {
        if AppModel.mailbox(forTab: model.currentTab) == nil || model.groupView != nil || model.link != nil {
            let q = mail.localQuery
            model.goTab(AppModel.mailbox(forTab: model.lastListTab) != nil ? model.lastListTab : 1)
            mail.localQuery = q
        }
        if case .thread = model.screen { model.closeThread() }
        mail.searchActive = true
    }
}

/// Under the search box while typing: where else to look.
struct MailSearchSuggestions: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController
    let query: String
    let done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            let n = mail.visibleRows.count
            // This Mac first (the usual search, ↩); all of Gmail for what isn't here (⇧↩).
            if n == 0 {
                Text("No match on this Mac").font(MS.small).foregroundStyle(MS.muted)
                    .padding(.horizontal, 10).padding(.vertical, 6)
            } else {
                row(icon: "laptopcomputer", title: "\(n) on this Mac · in the list", key: "↩") {
                    mail.flushLocalSearch()
                    done()
                }
            }
            row(icon: "globe", title: (n == 0 ? "Search all of Gmail for “" : "Not here? All of Gmail for “") + query + "”", key: "⇧↩") {
                done()
                model.runGmailSearch()
            }
        }
        .padding(6)
        .frame(width: 320, alignment: .leading)
    }

    private func row(icon: String, title: String, key: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon).foregroundStyle(MS.accent).frame(width: 16)
                Text(title).lineLimit(1).foregroundStyle(MS.ink)
                Spacer()
                Kbd(key)
            }
            .padding(.horizontal, 10).frame(height: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(MSRowButtonStyle())
    }
}

/// A full-width row button that lights up on hover (menus, suggestions, pickers).
struct MSRowButtonStyle: ButtonStyle {
    var selected = false

    func makeBody(configuration: Configuration) -> some View {
        RowBody(configuration: configuration, selected: selected)
    }

    private struct RowBody: View {
        let configuration: ButtonStyle.Configuration
        let selected: Bool
        @State private var hovering = false

        var body: some View {
            configuration.label
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? MS.selBg : (hovering || configuration.isPressed ? MS.hover : .clear)))
                .onHover { hovering = $0 }
        }
    }
}

/// "● Updated just now" at the right of the title bar.
struct MailFetchStatus: View {
    /// Another account's than the one on screen.
    var account: String?
    @EnvironmentObject private var mail: MailController
    @EnvironmentObject private var folder: DataFolderMonitor

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { ctx in
            let (text, color, detail) = state(now: ctx.date)
            HStack(spacing: 6) {
                if mail.fetching { MSSpinner(size: 10) } else { Circle().fill(color).frame(width: 7, height: 7) }
                ViewThatFits(in: .horizontal) {
                    Text(account.map { "\($0): " + text.prefix(1).lowercased() + text.dropFirst() } ?? text).lineLimit(1).fixedSize()
                    EmptyView()
                }
            }
            .font(MS.small).foregroundStyle(MS.muted)
            .help(detail)
            .onTapGesture { mail.retryNow() }
        }
    }

    private func state(now: Date) -> (String, Color, String) {
        guard folder.state.isReady else { return ("Paused", MS.danger, "Your library isn't available, so nothing is fetched") }
        switch mail.accountState {
        case .ready: break
        case .signingIn: return ("Signing in…", MS.warn, "Waiting for Google")
        case .filtersStep: return ("Signed in", MS.ok, "The first download starts after this step")
        default: return ("Not signed in", MS.faint, "Sign in to fetch mail")
        }
        if mail.signInEnded { return ("Signed out by Google", MS.danger, "Google ended the sign-in · click to sign in again (⌘R)") }
        if mail.isStalled, let since = mail.stalledSince {
            return ("Not updated for \(Format.span(now.timeIntervalSince(since)))", MS.danger, mail.stallCause)
        }
        if let until = mail.budget.pausedUntil, until > now {
            return ("Gmail busy · retry in \(Format.countdown(until.timeIntervalSince(now)))", MS.warn, "Gmail asked the app to slow down")
        }
        if mail.fetching { return ("Updating…", MS.dot, "Fetching new mail") }
        if mail.progress.lastError != nil { return ("Last update failed", MS.danger, mail.progress.lastError ?? "") }
        guard let last = mail.lastFetchAt else { return ("Updating…", MS.dot, "First fetch") }
        let ago = now.timeIntervalSince(last)
        let text = ago < 60 ? "Updated just now" : "Updated \(Format.span(ago)) ago"
        return (text, MS.dot, "Last fetch \(Format.clock(last)) · click to fetch now (⌘R)")
    }
}

/// The ⋯ menu at the right of the title bar.
struct MailMoreMenu: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController
    @EnvironmentObject private var look: LookPrefs

    var body: some View {
        Menu {
            Button("New Email") { model.composeNew() }
            Button("Fetch Now") { mail.retryNow(); mail.notice = "Fetching now" }
            Divider()
            Button("Commands…") { model.openPalette() }
            Button("Keyboard Shortcuts") { model.openHelp() }
            Divider()
            Picker("Appearance", selection: $look.appearance) {
                ForEach(AppAppearance.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Button(look.showList ? "Hide Topic List" : "Show Topic List") { withAnimation(MS.spring) { look.showList.toggle() } }
            Button("Switch to the Terminal Look") { model.switchLook(to: .terminal) }
            Divider()
            Button("Settings…") { model.openSettings() }
        } label: {
            Image(systemName: "ellipsis").font(MS.font(13, .semibold)).foregroundStyle(MS.ink3)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        // A Mac menu drops its label's own background, so the box is drawn around the menu.
        .frame(width: 30, height: 28)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(MS.bg))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(MS.line2, lineWidth: 1).allowsHitTesting(false))
        .help("Menu: settings, keyboard shortcuts, look")
    }
}

// MARK: banners and toasts

/// "Mail hasn't updated" under the title bar (DESIGN.md §23.11).
struct MailStalledBanner: View {
    @EnvironmentObject private var mail: MailController

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(MS.warn)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title(now: ctx.date)).font(MS.font(13, .semibold)).foregroundStyle(MS.ink)
                    Text(mail.signInEnded ? "Mail on this Mac stays readable. New mail waits at Google until you sign in again."
                         : "\(mail.stallCause) · Mail on this Mac still works; changes go to Gmail when it's back.")
                        .font(MS.small).foregroundStyle(MS.ink3).lineLimit(1)
                }
                Spacer()
                if mail.signInEnded {
                    MButton(mail.signingInAgain ? "Waiting for Google…" : "Sign In Again", icon: "arrow.up.right", kind: .primary,
                            help: "Opens Google in your browser (⌘R)") { mail.signInAgain() }
                } else {
                    MButton("Try Now", icon: "arrow.clockwise", help: "Fetch now (⌘R)") { mail.retryNow() }
                }
                MButton("Hide", kind: .ghost, help: "Hide this banner (esc)") { withAnimation(MS.spring) { mail.bannerHidden = true } }
            }
            .padding(.horizontal, 16).padding(.vertical, 9)
            .background(MS.warnBg)
            .overlay(alignment: .bottom) { Rectangle().fill(MS.line).frame(height: 1) }
        }
    }

    private func title(now: Date) -> String {
        if mail.signInEnded { return "Google ended the sign-in" + (mail.account.map { " of \($0.email)" } ?? "") }
        guard let last = mail.lastFetchAt else { return "Mail hasn't updated yet" }
        return "Mail hasn't updated since \(Format.clock(last)) (\(Format.ago(last, now: now)))"
    }
}

/// Toasts at the bottom of the window: the send hold, notices.
struct MailToasts: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController

    var body: some View {
        VStack(spacing: 8) {
            MailSendToasts()
            if let text = mail.notice {
                MailNoticeToast(text: text)
                    .id(text)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.bottom, 18 + lift)
        .animation(MS.spring, value: mail.notice)
        .animation(MS.spring, value: lift)
    }

    /// Toasts sit above the bar at the bottom of the screen, not on it: a draft's Send row, the list's selection
    /// bar, the session's message field.
    private var lift: CGFloat {
        switch model.screen {
        case .draft: return 70
        case .tab(7): return 46
        default: return mail.marked.isEmpty || model.link != nil ? 0 : 52
        }
    }
}

struct MailNoticeToast: View {
    @EnvironmentObject private var hub: AccountHub
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            if model.foundFrom != nil, text.hasPrefix("You are in") { AccountTile(letter: model.accountLetter, color: hub.color(of: model)) }
            else { Image(systemName: "info.circle.fill").foregroundStyle(MS.accent) }
            Text(Self.sentence(text)).foregroundStyle(MS.ink).lineLimit(2)
        }
        .font(MS.body)
        .padding(.horizontal, 14).padding(.vertical, 9)
        .frame(maxWidth: 560)
        .msFloating(radius: 12)
        .onTapGesture { mail.notice = nil }
        .task(id: text) {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if mail.notice == text { mail.notice = nil }
        }
    }

    /// Notices were written for the Terminal look in lower case; the Mail look starts them with a capital.
    static func sentence(_ s: String) -> String {
        guard let first = s.first, first.isLowercase else { return s }
        return first.uppercased() + s.dropFirst()
    }
}

// MARK: the workspace

/// The list and the open thread side by side, or taking turns when the list is hidden (⌃⌘S).
struct MailWorkspace: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController
    @EnvironmentObject private var look: LookPrefs
    /// The thread beside the list (model.peekVM / peekLoading): its changes redraw this view, not the model's.
    @ObservedObject var peek: PeekState
    /// Redraws when the selection moves (mail.selectedId lives there, not in the mail's own changes).
    @EnvironmentObject private var selection: ListSelection

    var body: some View {
        switch model.screen {
        case .tab(4): MailDraftsTab()
        case .tab(7): MailSessionsTab()
        case .tab(8) where model.hub.globalOpen: MailGlobalPage(search: model.hub.global)
        case .tab(8): MailSearchTab(search: mail.gmailSearch)
        default: GeometryReader { geo in split(width: geo.size.width) }
        }
    }

    /// The thread or draft keeps at least this much room beside an open side pane; below it the list steps aside.
    private static let minDetailWidth: CGFloat = 560

    private var listTab: Bool { AppModel.mailbox(forTab: model.currentTab) != nil }

    /// What the right side shows.
    private enum Detail: Equatable { case thread(String), draft(String), topic(String), remote(String), preview }

    /// The right side's content and whether it has the keys. With the list showing, the selected row's thread (or
    /// linked topic) is shown in full while the list keeps the keys; `o` / a click moves the keys over, esc back.
    private func detail(side: Bool) -> (Detail, focused: Bool) {
        switch model.screen {
        case .thread(let id, _): return (.thread(id), true)
        case .draft(let id, _, _): return (.draft(id), true)
        default:
            if let g = model.groupView { return (.topic(g.gid), true) }
            if side, model.link == nil, let id = mail.selectedId {
                if ThreadGroup.isGroupId(id) { return (.topic(id), false) }
                if mail.filteredRow(id) != nil { return (.remote(id), false) }
                if model.peekVM?.threadId == id { return (.thread(id), false) }
                // While the selected thread is read (a few hundredths of a second) the one shown stays: no flash of
                // the at-a-glance pane, and one rebuild of this side per move instead of two.
                if model.peekLoading == id, let shown = model.peekVM?.threadId { return (.thread(shown), false) }
            }
            return (.preview, false)
        }
    }

    private func split(width: CGFloat) -> some View {
        // A side pane (agent session, Help me write) in a narrow window: the list steps aside until it closes, as
        // with ⌃⌘S, instead of squeezing the thread to a column of single words.
        let crowded = look.sidePaneWidth > 0 && width - listWidth - 2 - look.sidePaneWidth < Self.minDetailWidth
        let side = look.showList && listTab && !crowded
        let (shown, focused) = detail(side: side)
        let open = focused
        // The side without the keys: the list while a thread is open, the thread while the list has the keys. A
        // click in it moves the keys there. It fades a little only while the keyboard is in use (and the General
        // setting is on): with the mouse both sides take clicks.
        let listAside = side && focused
        let detailAside = side && !focused && shown != .preview
        let fade = look.dimInactiveSide && look.keyboardActive
        let dimList = listAside && fade
        // A mail that is only in Gmail is a card with a button, not a thread to read: it stays clear.
        let isCard = if case .remote = shown { true } else { false }
        let dimDetail = detailAside && fade && !isCard
        return HStack(spacing: 0) {
            if side || !open {
                MailListPane(wide: !side)
                    .opacity(dimList ? MS.dimmed : 1)
                    .simultaneousGesture(TapGesture().onEnded { focusList() }, including: listAside ? .all : .subviews)
                    .frame(width: side ? listWidth : nil)
                    .frame(maxWidth: side ? listWidth : .infinity)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
            if side {
                Rectangle().fill(MS.line).frame(width: 1)
            }
            if side || open {
                detailView(shown)
                    .opacity(dimDetail ? MS.dimmed : 1)
                    .simultaneousGesture(TapGesture().onEnded { focusDetail() }, including: detailAside ? .all : .subviews)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(MS.bg)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(MS.quick, value: dimList)
        .animation(MS.quick, value: dimDetail)
        .animation(MS.spring, value: side)
        .animation(MS.spring, value: open)
        .background(MS.bg)
    }

    /// A click in the faded thread or topic moves the keys there, after the click's own button (Reply, Status…)
    /// has run; a button that went somewhere else (a draft) wins.
    private func focusDetail() {
        guard let id = mail.selectedId, mail.filteredRow(id) == nil else { return }
        DispatchQueue.main.async {
            guard case .tab = model.screen, model.groupView == nil, model.link == nil, mail.selectedId == id else { return }
            model.openThread(id)
        }
    }

    /// A click in the faded list (not on a row, which opens that row) gives the keys back to the list.
    private func focusList() {
        let screen = model.screen, opened = model.openCount, group = model.groupView
        DispatchQueue.main.async {
            guard model.openCount == opened, model.screen == screen else { return }
            if case .thread = screen { model.closeThread() }
            else if let g = group, model.groupView == g { model.groupView = nil; mail.selectedId = g.gid }
        }
    }

    private var listWidth: CGFloat { 380 }

    @ViewBuilder private func detailView(_ shown: Detail) -> some View {
        switch shown {
        case .thread(let id):
            // The same view whether the list or the thread has the keys: opening keeps the place. The pane stays from
            // thread to thread (its action row is only updated); its messages are made new for each thread.
            if let vm = model.threadVM?.threadId == id ? model.threadVM : model.peekVM, vm.threadId == id {
                MailThreadPane(vm: vm).transition(.opacity)
            }
        case .draft(let id):
            if let c = model.compose { MailComposePane(compose: c).id(id).transition(.opacity) }
        case .topic(let gid):
            MailTopicPane(state: model.groupView.flatMap { $0.gid == gid ? $0 : nil } ?? GroupViewState(gid: gid))
                .id(gid).transition(.opacity)
        case .remote(let id):
            if let row = mail.filteredRow(id) { MailRemotePane(row: row, filtered: mail.filtered).id(id).transition(.opacity) }
        case .preview:
            MailPreviewPane()
        }
    }
}
