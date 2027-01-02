import MossMailCore
import SwiftUI

/// The window: tab bar, the current screen, and the bottom bar (style C).
struct ShellView: View {
    /// In All Accounts: what the accounts that aren't under the cursor have to say.
    @EnvironmentObject private var all: AllAccounts
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var folder: DataFolderMonitor
    @EnvironmentObject private var mail: MailController

    var body: some View {
        VStack(spacing: 0) {
            TopBar()
                // Vim on a draft: nothing else takes clicks until it closes.
                .allowsHitTesting(!model.vimEditing).opacity(model.vimEditing ? 0.4 : 1)
                // A bar under it reaches up into the title bar area with its background.
                .zIndex(1)
            SendingBars()
            if folder.state.isReady { ForEach(model.banners) { StalledBanner(model: $0, mail: $0.mail) } }
            TerminalUpdateNote(update: model.hub.update)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let q = model.question { QuestionBar(question: q) }
            if let notice = model.shownNotice { NoticeLine(text: notice) }
            BottomBar()
        }
        .background(Theme.background)
        .foregroundStyle(Theme.text)
        .font(Theme.mono(14))
        .accessibilityHidden(model.imagePreview != nil)
        .allowsHitTesting(model.imagePreview == nil)
        .overlay { FindPanelLayer() }
        .overlay { if let c = model.confirm { SendConfirmOverlay(confirm: c) } }
        .overlay { if let d = model.deleteDraft { DeleteDraftOverlay(subject: d.subject) } }
        .overlay { if let p = model.draftPicker { DraftPickerOverlay(picker: p) } }
        .overlay { if let v = model.versionsView { VersionsOverlay(state: v) } }
        .overlay {
            if let preview = model.imagePreview {
                InlineImagePreviewOverlay(preview: preview) { model.imagePreview = nil }
            }
        }
        .overlay {
            if model.showHelp {
                HelpOverlay(help: model.help).transition(.opacity.combined(with: .scale(scale: 0.985)))
            }
        }
        .animation(.easeOut(duration: 0.16), value: model.showHelp)
        .overlay { if model.paletteOpen { TerminalPaletteOverlay(palette: MailPalette.shared) } }
        .overlay { if let p = model.statusPicker { StatusPickerOverlay(picker: p) } }
        .overlay { if let p = model.deferPicker { DeferPickerOverlay(picker: p) } }
        .overlay { if let p = model.agentPicker { AgentPickerOverlay(picker: p) } }
        .overlay { TerminalAccountMenuLayer() }
        .overlay { if let ask = model.signOutAsk { SignOutOverlay(ask: ask) } }
        .overlay { RemovedMailLayer() }
        .onChange(of: folder.state.isReady) { _, ready in if !ready { model.imagePreview = nil } }
        .overlay { if let a = model.agentAccess.approval { ApprovalOverlay(request: a, waiting: model.agentAccess.waitingCount) } }
        .overlay { TerminalAskingLayer() }
        .ignoresSafeArea()
    }

    @ViewBuilder private var content: some View {
        if case .settings = model.screen {
            SettingsView()
        } else if !folder.state.isReady {
            DataMissingView()
        } else {
            switch mail.accountState {
            case .unknown:
                CenteredPanel { HStack(spacing: 8) { Spinner(); Text("opening your library…").foregroundStyle(Theme.dim) } }
            case .signedOut, .failed: LoginView(setup: mail.clientSetup, sessions: mail.sessions)
            case .storageFailed(let why, let inaccessible): StorageFailedView(why: why, inaccessible: inaccessible, path: folder.path)
            case .signingIn: SignInView()
            case .filtersStep where model.nameStep, .ready where model.nameStep: if let f = model.nameForm { TerminalNameStep(form: f) }
            case .filtersStep where model.agentStep, .ready where model.agentStep:
                AgentAccessStepView(access: model.agentAccess, sessions: mail.sessions)
            case .filtersStep where model.toolsStep: AgentToolsStepView(tools: model.tools)
            case .filtersStep: FiltersStepView(filters: mail.filters)
            case .ready: mailContent
            }
        }
    }

    @ViewBuilder private var mailContent: some View {
        switch model.screen {
        case .thread:
            if let vm = model.threadVM { ThreadView(vm: vm) }
        case .draft:
            if let c = model.compose { ComposeView(compose: c).id(c.record.draftId) }
        case .tab(let n) where model.groupView != nil && AppModel.mailbox(forTab: n) != nil:
            if let g = model.groupView { GroupView(state: g) }
        case .tab(let n):
            switch n {
            case 1: MailListView(title: "INBOX")
            case 2: MailListView(title: "TRACKED")
            case 3: MailListView(title: "WAITING")
            case 9: MailListView(title: "FINISHED")
            case 5: MailListView(title: "SENT")
            case 6: MailListView(title: "ALL MAIL")
            case 4: DraftsView()
            case 8: TerminalResultsPage(results: model.results)
            default: TerminalSessionsView(sessions: mail.sessions, summaries: model.summaries)
            }
        case .settings: EmptyView()
        }
    }
}

struct NoticeLine: View {
    @EnvironmentObject private var model: AppModel
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            Text("›").foregroundStyle(Theme.amber)
            Text(text).foregroundStyle(Theme.text)
            Spacer()
        }
        .font(Theme.mono(12.5))
        .padding(.horizontal, 20).frame(height: 24)
        .background(Theme.panel)
        .task(id: text) {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            model.clearNotice(text)
        }
    }
}

/// "update 1.0.1 ready" in the top bar; a click restarts into it (`u` in Settings → General).
private struct UpdateReady: View {
    @ObservedObject private var updates = Updates.shared

    var body: some View {
        if let v = updates.readyVersion {
            Text("update \(v) ready").font(Theme.mono(13, .semibold)).foregroundStyle(Theme.amber).lineLimit(1).fixedSize()
                .onTapGesture { updates.press() }
                .help("click to restart into it")
            Text("│").font(Theme.mono(13)).foregroundStyle(Theme.separator)
        }
    }
}

struct TopBar: View {
    @EnvironmentObject private var hub: AccountHub
    @EnvironmentObject private var all: AllAccounts
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var folder: DataFolderMonitor
    @EnvironmentObject private var mail: MailController

    var body: some View {
        HStack(spacing: 4) {
            TerminalAccountSwitcher()
            HStack(spacing: 4) {
                ForEach(Array(AppModel.tabNames.enumerated()), id: \.offset) { i, name in
                    let selected = model.currentTab == i + 1 && !isSettings && !model.onSetupPage
                    let count = tabCount(i + 1)
                    Group {
                        if i == 7 { TerminalSearchTabLabel(results: model.results, on: selected) }
                        else { Text("\(i + 1):\(name)" + (count.map { " \($0)" } ?? "")) }
                    }
                        .font(Theme.mono(13, selected ? .semibold : .regular))
                        .foregroundStyle(selected ? Theme.background : Theme.dim)
                        .padding(.horizontal, 10).padding(.vertical, 3)
                        .background(selected ? Theme.amber : .clear)
                        .lineLimit(1).fixedSize()
                        .onTapGesture { if !model.isPaused, mail.accountState == .ready, !model.onSetupPage { model.goTab(i + 1) } }
                }
            }
            .opacity(model.isPaused || mail.accountState != .ready || model.onSetupPage ? 0.35 : 1)
            Spacer(minLength: 12)
            UpdateReady()
            status.font(Theme.mono(13)).lineLimit(1).layoutPriority(-1)
        }
        .padding(.leading, 78).padding(.trailing, 10)
        .frame(height: 32)
        .background(Theme.bar)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
    }

    private var isSettings: Bool { if case .settings = model.screen { return true }; return false }

    private func tabCount(_ n: Int) -> Int? {
        guard mail.accountState == .ready else { return nil }
        let c = model.tabCount(n)
        switch n {
        case 1, 2: return c
        case 3, 4: return c == 0 ? nil : c
        default: return nil
        }
    }

    /// As much as there is room for: a part that doesn't fit is left out, not cut to a few letters.
    private var status: some View {
        FittingRow(spacing: 6) {
            if case .ready = mail.accountState {
                HStack(spacing: 6) {
                    Text(hub.inAll ? "\(all.models.count) accounts" : mail.account?.email ?? "").foregroundStyle(Theme.dim)
                    Text("│").foregroundStyle(Theme.separator)
                }
                .leavesFirst(3)
            }
            HStack(spacing: 6) { state; Text("│").foregroundStyle(Theme.separator) }.leavesFirst(1)
            Text(AppModel.tildePath(folder.path)).foregroundStyle(Theme.dim).leavesFirst(2)
            Text(folder.state.isReady ? "ok" : "missing")
                .font(Theme.mono(13, .semibold))
                .foregroundStyle(folder.state.isReady ? Theme.green : Theme.red)
        }
    }

    @ViewBuilder private var state: some View {
        switch mail.accountState {
        case .ready:
            if mail.devReadOnly, UserDefaults.standard.integer(forKey: "uiShotScale") == 0 { Text("read-only dev").foregroundStyle(Theme.amber) }
            if folder.state.isReady { FetchStatus() } else { Text("sync stopped").foregroundStyle(Theme.redSoft) }
            AgentUsageMeter(access: model.agentAccess)
        case .signingIn:
            Text("signing in…").foregroundStyle(Theme.amber)
        case .filtersStep:
            Text(mail.account?.email ?? "").foregroundStyle(Theme.dim)
            Text("│").foregroundStyle(Theme.separator)
            Text("first sync waits for ↩").foregroundStyle(Theme.amber)
        case .storageFailed(_, let inaccessible):
            Text(inaccessible ? "library not accessible" : "index failed").foregroundStyle(Theme.redSoft)
            Text("│").foregroundStyle(Theme.separator)
            Text("sync stopped").foregroundStyle(Theme.redSoft)
        default:
            Text("not signed in").foregroundStyle(Theme.faint)
            if !folder.state.isReady {
                Text("│").foregroundStyle(Theme.separator)
                Text("sync stopped").foregroundStyle(Theme.redSoft)
            }
        }
    }
}

/// Parts in a row, each in full: where there isn't room for all, the ones that `leavesFirst` ranks highest are left out.
struct FittingRow: Layout {
    let spacing: CGFloat

    struct Rank: LayoutValueKey { static let defaultValue = 0 }

    private func fit(_ subviews: Subviews, _ width: CGFloat) -> (sizes: [CGSize], shown: [Bool], width: CGFloat) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        var shown = Array(repeating: true, count: sizes.count)
        func total() -> CGFloat {
            let on = sizes.indices.filter { shown[$0] }
            return on.reduce(0) { $0 + sizes[$1].width } + spacing * CGFloat(max(0, on.count - 1))
        }
        var used = total()
        for i in subviews.indices.sorted(by: { subviews[$0][Rank.self] > subviews[$1][Rank.self] }) where used > width {
            shown[i] = false
            used = total()
        }
        return (sizes, shown, used)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        let f = fit(subviews, proposal.width ?? .infinity)
        return CGSize(width: f.width, height: f.sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        let f = fit(subviews, bounds.width + 0.5)
        var x = bounds.minX
        for (i, v) in subviews.enumerated() {
            // Left out: outside the window.
            v.place(at: CGPoint(x: f.shown[i] ? x : bounds.maxX + 4000, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(f.sizes[i]))
            if f.shown[i] { x += f.sizes[i].width + spacing }
        }
    }
}

extension View {
    /// How early this part of a `FittingRow` goes when there isn't room: the highest first.
    func leavesFirst(_ rank: Int) -> some View { layoutValue(key: FittingRow.Rank.self, value: rank) }
}

/// "fetched 6 s ago · next 0:14", live while the window is open (DESIGN.md §23.11).
struct FetchStatus: View {
    @EnvironmentObject private var all: AllAccounts
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var own: MailController

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            // In All Accounts: the one that needs a look, by its name.
            let (one, named) = model.fetchFocus(now: ctx.date), mail = one.mail
            HStack(spacing: 6) {
                if named { TerminalAccountName(one) }
                if mail.signInEnded {
                    Text("signed out by Google").foregroundStyle(Theme.red)
                } else if mail.isStalled, let since = mail.stalledSince {
                    Text("not fetching \(max(1, Int(ctx.date.timeIntervalSince(since) / 60)))m").foregroundStyle(Theme.red)
                    if let last = mail.lastFetchAt { Text("· last ok \(Format.clock(last))").foregroundStyle(Theme.dim) }
                } else if let until = mail.budget.pausedUntil, until > ctx.date {
                    Text("Gmail rate limited · retry in \(Format.countdown(until.timeIntervalSince(ctx.date)))").foregroundStyle(Theme.red)
                } else if mail.fetching {
                    Text("fetching…").foregroundStyle(Theme.amber)
                } else if let e = mail.progress.lastError {
                    Text("last fetch failed").foregroundStyle(Theme.red).help(e)
                    if let next = mail.nextFetchAt {
                        Text("· retry").foregroundStyle(Theme.dim)
                        Text(Format.countdown(max(0, next.timeIntervalSince(ctx.date)))).foregroundStyle(Theme.bright)
                    }
                } else if let last = mail.lastFetchAt {
                    Text("fetched \(Format.ago(last, now: ctx.date))").foregroundStyle(Theme.dim)
                    if let next = mail.nextFetchAt {
                        Text("· next").foregroundStyle(Theme.dim)
                        Text(Format.countdown(max(0, next.timeIntervalSince(ctx.date)))).foregroundStyle(Theme.bright)
                    }
                } else {
                    Text("first fetch…").foregroundStyle(Theme.amber)
                }
            }
        }
    }
}

/// Hints in a row, each in full: where the window is too narrow, the ones before the last are left out from the right
/// (the last is `esc` or the search). `?` has them all.
struct HintRow: Layout {
    let spacing: CGFloat

    /// How many from the start are shown before the last one, and the width of it all.
    private func fit(_ sizes: [CGSize], _ width: CGFloat) -> (count: Int, width: CGFloat) {
        guard let last = sizes.last else { return (0, 0) }
        let all = sizes.reduce(0) { $0 + $1.width } + spacing * CGFloat(sizes.count - 1)
        if all <= width { return (sizes.count - 1, all) }
        var used = last.width, n = 0
        for s in sizes.dropLast() {
            guard used + spacing + s.width <= width else { break }
            used += spacing + s.width
            n += 1
        }
        return (n, min(used, width))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        return CGSize(width: fit(sizes, proposal.width ?? .infinity).width, height: sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let n = fit(sizes, bounds.width + 0.5).count
        var x = bounds.minX
        for (i, v) in subviews.enumerated() {
            let shown = i < n || i == subviews.count - 1
            // Left out: beside the row's clipped edge.
            v.place(at: CGPoint(x: shown ? x : bounds.maxX + 4000, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(sizes[i]))
            if shown { x += sizes[i].width + spacing }
        }
    }
}

/// The keys of an agent's request or of Google's question, of the account on screen or of another one.
struct AskingHints: View {
    @ObservedObject var model: AppModel

    var body: some View {
        if let a = model.agentAccess.approval {
            if a.approval.choices.contains(where: { $0.id == "ALLOW_ONCE" }) { KeyHint("↩", label: "allow once") }
            if a.approval.choices.contains(where: { $0.id == "ALLOW_TOOL_ALWAYS" }) { KeyHint("a", label: "always allow this tool") }
            KeyHint("esc", label: "don't allow")
        } else if model.confirm != nil {
            TerminalSendHints(find: model.sendFind.box)
        }
    }
}

struct BottomBar: View {
    @EnvironmentObject private var all: AllAccounts
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var hub: AccountHub
    @EnvironmentObject private var mail: MailController

    var body: some View {
        HStack(spacing: 14) {
            let mode = (hub.asking ?? model).mode
            ModeBadge(mode: mode.0, color: mode.1)
            HintRow(spacing: 14) { hints }.clipped()
            Spacer(minLength: 0)
            Text("sessions").font(Theme.mono(12.5)).foregroundStyle(Theme.dimmer)
            let live = model.tabCount(7)
            let writing = hub.shown.reduce(0) { $0 + $1.summaries.jobs.values.count { $0.phase == .writing } }
            Text(live > 0 ? "● \(live)" : "○ 0").font(Theme.mono(12.5)).foregroundStyle(live > 0 ? Theme.green : Theme.faint)
            if writing > 0 {
                HStack(spacing: 4) { Spinner(); Text("\(writing) summariz\(writing == 1 ? "ing" : "ing")") }
                    .font(Theme.mono(12.5)).foregroundStyle(Theme.amberLight)
            }
            Text("│").foregroundStyle(Theme.separator)
            KeyHint("⌘K", label: "commands")
            KeyHint("?", label: "help")
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(Theme.bar)
        .overlay(alignment: .top) { Rectangle().fill(Theme.border).frame(height: 1) }
    }

    @ViewBuilder private var hints: some View {
        if let m = hub.asking { AskingHints(model: m) } else { own }
    }

    @ViewBuilder private var own: some View {
        if model.agentAccess.approval != nil {
            AskingHints(model: model)
        } else if model.showHelp {
            HelpHints(help: model.help)
        } else if model.paletteOpen {
            KeyHint("↑", "↓", label: "move"); KeyHint("↩", label: "run"); KeyHint("esc", label: "close")
        } else if model.agentStep && (mail.accountState == .ready || mail.accountState == .filtersStep) && !isSettings {
            let access = model.agentAccess
            if access.signingIn { KeyHint("esc", label: "cancel sign-in") }
            else if access.signedIn { KeyHint("↩", label: "continue"); KeyHint("t", label: "test again") }
            else if access.hasClient { KeyHint("↩", label: "sign in for agents") }
            else { SetupAgentHint(); KeyHint("i", label: "import client"); KeyHint("o", label: access.clientKind == .workspace ? "Cloud Console" : "Google’s page") }
            KeyHint("s", label: access.signedIn ? "done" : "skip")
        } else if model.versionsView != nil || model.draftPicker != nil {
            Text("drafts · versions").font(Theme.mono(12.5)).foregroundStyle(Theme.dimmer)
        } else if model.confirm != nil {
            AskingHints(model: model)
        } else if model.deleteDraft != nil {
            KeyHint("↩", label: "delete"); KeyHint("esc", label: "keep it")
        } else if case .settings = model.screen {
            KeyHint("⌘[", "⌘]", label: "tab")
            switch model.settingsTab {
            case .mailFilters:
                KeyHint("j", "k", label: "filter"); KeyHint("space", label: "skip download"); KeyHint("a", label: "all on/off")
                KeyHint("c", label: "clean up"); KeyHint("⇧C", label: "clean up all"); KeyHint("o", label: "Gmail's filters")
            case .diagnostics:
                KeyHint("e", label: "export"); KeyHint("r", label: "report a problem"); KeyHint("o", label: "show the logs")
            case .account:
                if mail.account != nil { KeyHint("n", "d", label: "name · description"); KeyHint("c", label: "color"); KeyHint("x", label: "remove account") } else { KeyHint("↩", label: "sign in") }
            case .accounts:
                KeyHint("↩", label: "go to it"); KeyHint("a", label: "add"); KeyHint("x", label: "remove")
            case .agentAccess:
                KeyHint("g", label: "set up"); if model.agentAccess.signedIn { KeyHint("t", label: "test") }
            case .signatures:
                if model.signatureEditing == .name {
                    KeyHint("↩", label: "to the text"); KeyHint("esc", label: "done")
                } else if model.signatureEditing == .text {
                    KeyHint("esc", label: "done · saved")
                } else {
                    KeyHint("j", "k", label: "row"); KeyHint("space", label: model.signaturesRow < 2 ? "on/off" : "make default")
                    KeyHint("↩", label: model.signaturesRow < 2 ? "on/off" : "edit text"); KeyHint("r", label: "rename")
                    KeyHint("a", label: "add"); KeyHint("x", label: "remove")
                }
            default:
                KeyHint("j", "k", label: "field"); KeyHint("↩", label: "change"); KeyHint("space", label: "toggle")
            }
            KeyHint("esc", label: "close")
        } else if model.isPaused {
            KeyHint("↩", label: "check again")
            KeyHint("o", label: "open another library")
            KeyHint("⌘,", label: "settings")
            KeyHint("⌘Q", label: "quit")
        } else {
            switch mail.accountState {
            case .signedOut, .failed:
                LoginHints(setup: mail.clientSetup, sessions: mail.sessions)
            case .storageFailed: KeyHint("↩", label: "try again"); KeyHint("⌘Q", label: "quit")
            case .signingIn: KeyHint("r", label: "reopen browser"); KeyHint("y", label: "copy link"); KeyHint("esc", label: "cancel")
            case .filtersStep where model.nameStep, .ready where model.nameStep: KeyHint("↩", label: "continue"); KeyHint("tab", label: "next field"); KeyHint("h", label: "guide")
            case .filtersStep where model.toolsStep: KeyHint("↩", label: model.tools.done ? "continue" : "install"); KeyHint("s", label: "skip"); KeyHint("h", label: "guide")
            case .filtersStep: KeyHint("↩", label: "start the first download"); KeyHint("j", "k", label: "filter"); KeyHint("space", label: "skip download"); KeyHint("o", label: "Gmail's filters")
            case .unknown: EmptyView()
            case .ready: readyHints
            }
        }
    }

    private var isDraft: Bool { if case .draft = model.screen { return true }; return false }
    private var isSettings: Bool { if case .settings = model.screen { return true }; return false }

    @ViewBuilder private var readyHints: some View {
        if let m = model.banners.first {
            KeyHint("⌘R", label: m.mail.signInEnded ? "sign in again" : "retry now"); KeyHint("esc", label: "hide banner")
        }
        if model.send.canUndo, !isDraft {
            KeyHint("u", label: "undo send → draft"); KeyHint("⌘⇧↩", label: "send now")
        }
        TerminalFindHints(find: model.find) { pageHints }
    }

    @ViewBuilder private var pageHints: some View {
        switch model.screen {
        case .draft where model.compose?.picking != nil:
            TerminalHints(set: MailHints.accounts(model))
        case .draft where model.vimEditing:
            KeyHint(":w", label: "save"); KeyHint(":wq", label: "save and return"); KeyHint(":q!", label: "discard and return")
            Text("· the rest of the window waits until you leave Vim").font(Theme.mono(12.5)).foregroundStyle(Theme.dimmer)
        case .draft:
            KeyHint("⌘↩", label: "send"); KeyHint("⌘O", label: "drafts"); KeyHint("⌘N", label: "new draft")
            KeyHint("⌘Y", label: "versions"); KeyHint("⌘S", label: "settle version")
            if AppSettings.vimEditingOn { KeyHint("⌘E", label: "vim") }
            KeyHint("⌘⇧C", label: "code block"); KeyHint("⌘⇧A", label: "attach")
            if model.compose?.record.kind == .reply { KeyHint("⌘⇧R", label: model.compose?.record.mode == "reply-all" ? "reply" : "reply all") }
            if model.draftTextFocused {
                KeyHint("esc", label: "leave the text")
            } else {
                KeyHint("i", label: "back to the text"); KeyHint("⌘⌫", label: "delete"); KeyHint("esc", label: "close · kept")
            }
        case .tab(4):
            KeyHint("j", "k", label: "move"); KeyHint("↩", label: "open draft"); KeyHint("⌘↩", label: "send")
            KeyHint("⌘⌫", label: "delete draft"); KeyHint("c", label: "compose")
        case .thread:
            KeyHint("r", label: "reply"); KeyHint("⇧R", label: "all"); KeyHint("⇧F", label: "forward"); KeyHint("c", label: "new email")
            KeyHint("j", "k", label: "message"); KeyHint("o", label: "open · close"); KeyHint("m", label: "images")
            KeyHint("e", label: "archive"); KeyHint("L", label: "track"); KeyHint("t", label: "status")
            KeyHint("d", label: "defer"); KeyHint("⇧S", label: "summarize message"); KeyHint("esc", label: "back")
        case .tab(8):
            TerminalResultsHints(results: model.results)
        case .tab(let n) where AppModel.mailbox(forTab: n) != nil && model.groupView != nil:
            KeyHint("j", "k", label: "thread"); KeyHint("o", label: "open"); KeyHint("L", label: "track")
            KeyHint("t", label: "status"); KeyHint("d", label: "defer")
            KeyHint("⇧S", label: "topic summary"); KeyHint("l", label: "edit links"); KeyHint("esc", label: "back")
        case .tab(let n) where AppModel.mailbox(forTab: n) != nil && model.link != nil:
            TerminalLinkHints(find: model.find, results: model.linkResults)
        case .tab(let n) where AppModel.mailbox(forTab: n) != nil:
            if model.markedCount > 0 {
                Text("\(model.markedCount) SELECTED").font(Theme.mono(11.5, .semibold)).foregroundStyle(Color(hex: 0x1A1408))
                    .padding(.horizontal, 6).padding(.vertical, 2).background(Theme.amber)
                KeyHint("x", label: "select · unselect"); KeyHint("⇧S", label: "summarize all"); KeyHint("l", label: "link all")
                KeyHint("e", label: "archive all"); KeyHint("u", label: "undo"); KeyHint("j", "k", label: "move")
                Text("· other keys: the row under ›").foregroundStyle(Theme.faint)
                KeyHint("esc", label: "clear")
            } else if n == 6, let id = mail.selectedId, mail.filteredRow(id) != nil {
                KeyHint("j", "k", label: "move"); KeyHint("gg", "G", label: "top · bottom"); KeyHint("↩", label: "download")
                KeyHint("L", label: "download and track"); KeyHint("E", label: "Gmail filter for the sender")
                KeyHint("f", label: "hide filtered-out mail"); KeyHint("c", label: "compose"); KeyHint("/", label: "search")
            } else {
                KeyHint("j", "k", label: "move"); KeyHint("gg", "G", label: "top · bottom"); KeyHint("o", label: "open"); KeyHint("e", label: "archive")
                KeyHint("u", label: "undo"); KeyHint("c", label: "compose"); KeyHint("r", label: "reply")
                KeyHint("L", label: "track"); KeyHint("t", label: "status"); KeyHint("d", label: "defer"); KeyHint("x", label: "select")
                KeyHint("⇧S", label: "summarize"); KeyHint("l", label: "link related"); KeyHint("/", label: "search")
                if n == 9 { KeyHint("v", label: "done · cancelled") }
                if hub.all.isPossible { KeyHint("⌘0", label: "all accounts"); KeyHint("⌘1", "⌘\(min(9, hub.models.count))", label: "one account") }
            }
        case .tab(7):
            KeyHint("j", "k", label: "session"); KeyHint("↩", label: "thread"); KeyHint("t", label: "terminal"); KeyHint("i", label: "tell the agent")
            KeyHint("c", label: "new"); KeyHint("s", label: "stop"); KeyHint("x", label: "delete"); KeyHint("⇧X", label: "stop all")
        default:
            KeyHint("1", "9", label: "tabs")
        }
    }
}

/// The keys of the search while its panel is open, else the page's.
private struct TerminalFindHints<Page: View>: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var find: PageFind
    @ViewBuilder let page: () -> Page

    var body: some View {
        if let set = MailHints.find(model, inText: false) {
            TerminalHints(set: set)
        } else { page() }
    }
}

/// The search page's keys: the same ones as in the Mail look, so only what does something now.
private struct TerminalResultsHints: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var results: MailResults

    var body: some View {
        if results.current?.running == true { KeyHint(".", label: "stop") }
        TerminalHints(set: MailHints.screenSet(model, thread: nil, inText: false))
    }
}

private struct TerminalLinkHints: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var find: PageFind
    @ObservedObject var results: MailResults

    var body: some View {
        if results.current?.running == true, model.linkInMail { KeyHint(".", label: "stop") }
        TerminalHints(set: MailHints.screenSet(model, thread: nil, inText: false))
    }
}

/// The question before sending: the Mail look's hints.
private struct TerminalSendHints: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var find: PageFind

    var body: some View { if let c = model.confirm { TerminalHints(set: MailHints.send(c, model)) } }
}

/// Hints of the Mail look's bar, in lower case.
private struct TerminalHints: View {
    let set: MailHintSet

    var body: some View {
        ForEach(set.hints, id: \.self) { h in KeyHint(keys: h.keys, label: h.label.prefix(1).lowercased() + h.label.dropFirst()) }
    }
}

/// `a` on the setup's steps: without Chrome it opens the download page.
struct SetupAgentHint: View {
    @ObservedObject private var chrome = ChromeCheck.shared

    var body: some View { KeyHint("a", label: chrome.installed ? "setup agent" : "get Chrome") }
}

/// Login screen hints; follows the setup model so they change with `w` / `p` and when a client file appears.
struct LoginHints: View {
    @ObservedObject var setup: GoogleClientSetup
    @ObservedObject var sessions: AgentSessions

    var body: some View {
        HStack(spacing: 16) {
            KeyHint("w", label: "workspace"); KeyHint("p", label: "personal Gmail")
            if setup.hasClient {
                KeyHint("↩", label: "sign in with Google")
            } else {
                if sessions.session(kind: .googleSetup).map(sessions.isLive) == true { KeyHint("a", label: "focus agent") } else { SetupAgentHint() }
                KeyHint("i", label: "import client"); KeyHint("o", label: setup.kind == .workspace ? "Cloud Console" : "Google’s page")
                KeyHint("y", label: "copy path")
            }
            KeyHint("⌘,", label: "settings")
        }
    }
}
