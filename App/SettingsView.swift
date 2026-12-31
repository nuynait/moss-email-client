import MossMailCore
import SwiftUI

/// Settings (DESIGN.md §19). Phase 1: General works; the other tabs say what they will hold.
struct SettingsView: View {
    @ObservedObject private var login = LoginItem.shared
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var folder: DataFolderMonitor
    @EnvironmentObject private var mail: MailController
    @FocusState private var labelFocus: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                Text("SETTINGS").font(Theme.mono(15, .semibold)).tracking(1.5).foregroundStyle(Theme.amber)
                Text("changes save as you make them · kept in your library")
                    .font(Theme.mono(13)).foregroundStyle(Theme.dimmer)
            }
            .padding(.bottom, 16)
            HStack(alignment: .top, spacing: 28) {
                tabList
                panel
            }
            Spacer()
        }
        .padding(.horizontal, 20).padding(.top, 18)
    }

    private var tabList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(AppModel.SettingsTab.allCases, id: \.self) { tab in
                if tab == .account {
                    // The signed-in account's own settings (one group per account once there are several).
                    Rectangle().fill(Theme.border).frame(height: 1)
                    Text("ACCOUNT · \(mail.account?.email ?? "not signed in")")
                        .font(Theme.mono(11.5, .semibold)).tracking(1).foregroundStyle(Theme.faint).lineLimit(1)
                        .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 4)
                }
                let on = tab == model.settingsTab
                HStack(spacing: 6) {
                    Text(on ? "›" : " ").foregroundStyle(Theme.amber)
                    Text(tab.title).font(Theme.mono(13.5, on ? .semibold : .regular))
                        .foregroundStyle(on ? Theme.bright : Theme.dim)
                    Spacer()
                }
                .padding(.horizontal, 12).frame(height: 34)
                .background(on ? Theme.panelRaised : .clear)
                .contentShape(Rectangle())
                .onTapGesture { model.settingsTab = tab }
            }
            Rectangle().fill(Theme.border).frame(height: 1)
            HStack(spacing: 8) { KeyCap("⌘["); KeyCap("⌘]"); Text("switch tab").foregroundStyle(Theme.faint) }
                .font(Theme.mono(12)).padding(12)
        }
        .frame(width: 240)
        .background(Theme.panel)
        .overlay(Rectangle().stroke(Theme.border, lineWidth: 1))
    }

    @ViewBuilder private var panel: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                SectionHeader(model.settingsTab.title).foregroundStyle(Theme.amber)
                Spacer()
            }
            .padding(.horizontal, 18).frame(height: 36)
            Rectangle().fill(Theme.border).frame(height: 1)
            switch model.settingsTab {
            case .general: general
            case .account: account
            case .mailFilters: FiltersPane(filters: mail.filters).padding(18)
            case .sessions: sessionsPanel
            case .notifications: notificationsPanel
            case .integrations: IntegrationsPanel()
            case .diagnostics: DiagnosticsPanel()
            case .signatures: SignaturesPanel()
            case .editor: editorPanel
            }
        }
        .background(Theme.background)
        .overlay(Rectangle().stroke(Theme.border, lineWidth: 1))
    }

    // MARK: General

    private var general: some View {
        VStack(alignment: .leading, spacing: 0) {
            row(.dataFolder, "Library") {
                PathBox(AppModel.tildePath(folder.path))
                dataFolderStatus
                HStack(spacing: 12) {
                    KeyCap("o"); Text("open another").foregroundStyle(Theme.text)
                    KeyCap("n"); Text("new library").foregroundStyle(Theme.text)
                    KeyCap("b"); Text("back up").foregroundStyle(Theme.text)
                }
                Text("one folder with your mail, drafts, follow-ups, sessions, settings and sign-in · MOSS Mail restarts to open another one")
                    .foregroundStyle(Theme.dimmer)
            }
            row(.look, "Look") {
                HStack(spacing: 12) {
                    PathBox("Terminal")
                    KeyCap("↩"); Text("switch to the Mail look").foregroundStyle(Theme.text)
                }
                Text("Mail: buttons, menus and the mouse, light or dark · Terminal: text and keys, always dark · the keys are the same in both")
                    .foregroundStyle(Theme.dimmer)
            }
            row(.replyWindow, "Reply window") {
                HStack(spacing: 12) {
                    PathBox(model.settings.replyWindow.label)
                    KeyCap("space"); Text("next business day · 24 h · 48 h").foregroundStyle(Theme.dimmer)
                }
                Text("a tracked thread turns overdue this long after your last email · change it per email when sending")
                    .foregroundStyle(Theme.dimmer)
            }
            row(.fetchInterval, "Fetch interval") {
                Text("\(model.settings.fetchForegroundSeconds) s while the window is in front · \(model.settings.fetchBackgroundSeconds) s otherwise · paused on sleep")
                    .foregroundStyle(Theme.text)
                Text("one Gmail history call per fetch · warn when no successful fetch for 3 min")
                    .foregroundStyle(Theme.dimmer)
            }
            row(.menuBar, "Menu bar") {
                HStack(spacing: 10) { KeyCap("⌥⌘M"); Text("opens the window from anywhere").foregroundStyle(Theme.text) }
                Text("closing the window keeps the app running in the menu bar").foregroundStyle(Theme.dimmer)
            }
            row(.openAtLogin, "Open at login") {
                HStack(spacing: 10) { KeyCap("l"); Text(login.on ? "[x] on" : "[ ] off").foregroundStyle(login.on ? Theme.green : Theme.dim) }
                Text(login.error ?? "MOSS Mail waits in the menu bar, so new mail is there when you need it")
                    .foregroundStyle(login.error == nil ? Theme.dimmer : Theme.red)
                    .onAppear { login.refresh() }
            }
            row(.updates, "Updates", last: true) { UpdateLines() }
            if let error = model.lastError {
                Text(error).foregroundStyle(Theme.red).padding(18)
            }
        }
        .font(Theme.mono(13))
    }

    /// The version, what the updater does, and its keys.
    private struct UpdateLines: View {
        @ObservedObject private var updates = Updates.shared

        var body: some View {
            HStack(spacing: 10) {
                Text(Updates.current).foregroundStyle(Theme.bright)
                if updates.available {
                    if let action = updates.action { KeyCap("u"); Text(action.lowercased()).foregroundStyle(updates.readyVersion == nil ? Theme.text : Theme.amber) }
                    KeyCap("a"); Text(updates.automatic ? "[x] automatic" : "[ ] automatic").foregroundStyle(updates.automatic ? Theme.green : Theme.dim)
                }
            }
            Text(updates.available ? updates.line.lowercasedFirst : "built on this Mac, so it doesn't update itself")
                .foregroundStyle(color).onAppear { updates.start() }
        }

        private var color: Color {
            switch updates.phase {
            case .failed: return Theme.red
            case .current: return Theme.green
            default: return updates.readyVersion == nil ? Theme.dimmer : Theme.amber
            }
        }
    }

    @ViewBuilder private var dataFolderStatus: some View {
        switch folder.state {
        case .ready(let info):
            let free = info.freeBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "?"
            status(true, "ready · marker ok · \(free) free")
        case .unavailable(_, let problem):
            status(false, problem.summary)
            if problem.canInitialize {
                HStack(spacing: 10) {
                    KeyCap("i")
                    Text("Initialize").foregroundStyle(Theme.amber)
                    Text("creates the folder if needed, then writes the marker and layout · only into an empty folder")
                        .foregroundStyle(Theme.dimmer)
                }
            } else {
                Text("Initialize is only offered for a missing or empty folder").foregroundStyle(Theme.faint)
            }
        }
    }

    private func status(_ ok: Bool, _ text: String) -> some View {
        HStack(spacing: 8) {
            Text(ok ? "✓" : "✗").foregroundStyle(ok ? Theme.green : Theme.red)
            Text(text).foregroundStyle(Theme.dim)
        }
    }

    private func row<C: View>(_ which: AppModel.GeneralRow, _ title: String, last: Bool = false,
                              @ViewBuilder _ content: () -> C) -> some View {
        let on = model.generalRow == which
        return VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                Text(on ? "›" : " ").foregroundStyle(Theme.amber).frame(width: 28, alignment: .leading)
                Text(title).font(Theme.mono(13.5, on ? .semibold : .regular))
                    .foregroundStyle(on ? Theme.bright : Theme.text)
                    .frame(width: 200, alignment: .leading)
                VStack(alignment: .leading, spacing: 7) { content() }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 18).padding(.vertical, 16)
            .background(on ? Theme.panelRaised.opacity(0.55) : .clear)
            .contentShape(Rectangle())
            .onTapGesture { model.generalRow = which }
            if !last { Rectangle().fill(Theme.rowBorder).frame(height: 1) }
        }
    }

    // MARK: account

    private func trackingLabels(_ a: AccountRecord) -> some View {
        let titles = ["tracking label", "done label", "cancelled label"]
        let ids = [a.mossLabelId, a.doneLabelId, a.cancelledLabelId]
        let notes = ["open tracked threads (L) · listed in 2:tracked", "Done (t, or e then done) swaps the tracking label for this",
                     "Cancelled swaps the tracking label for this"]
        let names = model.labelNames
        let current = model.currentLabelNames
        return VStack(alignment: .leading, spacing: 0) {
            Text("TRACKING LABELS").font(Theme.mono(12, .semibold)).tracking(1.2).foregroundStyle(Theme.faint).padding(.bottom, 8)
            ForEach(0..<3, id: \.self) { i in
                let selected = model.labelRow == i
                let changed = names[i] != current[i]
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Text(selected ? "›" : " ").foregroundStyle(Theme.amber).frame(width: 20, alignment: .leading)
                    Text(titles[i]).foregroundStyle(selected ? Theme.bright : Theme.faint).frame(width: 150, alignment: .leading)
                    if selected && model.labelEditing {
                        TextField("", text: Binding(get: { model.labelDraft.indices.contains(i) ? model.labelDraft[i] : names[i] },
                                                    set: { if model.labelDraft.indices.contains(i) { model.labelDraft[i] = $0 } }))
                            .textFieldStyle(.plain).font(Theme.mono(13.5)).foregroundStyle(Theme.bright)
                            .frame(width: 260).focused($labelFocus)
                            .onAppear { DispatchQueue.main.async { labelFocus = true } }
                    } else {
                        Text(names[i]).foregroundStyle(changed ? Theme.amber : Theme.text).frame(width: 260, alignment: .leading)
                    }
                    Text(changed ? "was \(current[i])" : (ids[i] == nil ? "not created yet" : ids[i]!))
                        .foregroundStyle(Theme.dimmer).frame(width: 170, alignment: .leading)
                    Text(notes[i]).foregroundStyle(Theme.dimmer)
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 7)
                .background(selected ? Theme.panelRaised.opacity(0.55) : .clear)
                .contentShape(Rectangle())
                .onTapGesture { model.labelRow = i }
            }
            HStack(spacing: 10) {
                if let busy = model.labelBusy {
                    Text(busy).foregroundStyle(Theme.amber)
                } else if model.labelsChanged {
                    if let p = model.labelProblem {
                        Text(p).foregroundStyle(Theme.red)
                    } else {
                        KeyCap("a"); Text("apply as is").foregroundStyle(Theme.amber)
                        Text("use labels with these names · threads under the old ones stop counting as tracked").foregroundStyle(Theme.dimmer)
                    }
                } else {
                    KeyCap("j"); KeyCap("k"); Text("pick").foregroundStyle(Theme.dimmer)
                    KeyCap("↩"); Text("rename").foregroundStyle(Theme.dimmer)
                }
            }
            .padding(.top, 10)
            if model.labelBusy == nil, model.labelsChanged, model.labelProblem == nil {
                HStack(spacing: 10) {
                    KeyCap("m"); Text("migrate").foregroundStyle(Theme.amber)
                    Text("move every email from the old labels to the new ones in Gmail (a rename when the new name is free)")
                        .foregroundStyle(Theme.dimmer)
                }
                .padding(.top, 6)
                HStack(spacing: 10) {
                    KeyCap("esc"); Text("discard the changes").foregroundStyle(Theme.dimmer)
                }
                .padding(.top, 6)
            }
        }
        .padding(.vertical, 6)
    }

    /// Settings → Account → Track sent emails (`⇧L`).
    private func trackSentRow(_ a: AccountRecord) -> some View {
        let on = a.trackSent == true
        return VStack(alignment: .leading, spacing: 8) {
            Text("SENT EMAILS").font(Theme.mono(12, .semibold)).tracking(1.2).foregroundStyle(Theme.faint)
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(" ").frame(width: 20, alignment: .leading)
                Text("track sent emails").foregroundStyle(Theme.faint).frame(width: 150, alignment: .leading)
                MossTag(on: on, small: true).frame(width: 128, alignment: .leading)
                Text(on ? "on" : "off").font(Theme.mono(13.5, .semibold)).foregroundStyle(on ? Theme.amber : Theme.dim)
                    .frame(width: 60, alignment: .leading)
                KeyCap("⇧L"); Text(" toggle").foregroundStyle(Theme.amber).padding(.trailing, 16)
                Text(on ? "every send starts tracked (⇧L turns it off on the confirm) · mail sent from Gmail web or the phone is tracked too"
                        : "sends start untracked (⇧L tracks it on the confirm) · a reply in a tracked thread keeps it")
                    .foregroundStyle(Theme.dimmer).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 6)
    }

    private var account: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let a = mail.account {
                HStack(spacing: 10) {
                    Text("signed in").foregroundStyle(Theme.faint).frame(width: 140, alignment: .leading)
                    Text(a.email).foregroundStyle(Theme.bright)
                    if mail.devReadOnly { Text("read-only dev token").foregroundStyle(Theme.amber) }
                }
                trackingLabels(a)
                trackSentRow(a)
                HStack(spacing: 10) {
                    Text("stored threads").foregroundStyle(Theme.faint).frame(width: 140, alignment: .leading)
                    Text("\(mail.counts[.all] ?? 0)").foregroundStyle(Theme.text)
                }
                HStack(spacing: 10) {
                    Text("Gmail budget").foregroundStyle(Theme.faint).frame(width: 140, alignment: .leading)
                    Text("\(Int(mail.budget.available)) of \(Int(mail.budget.capacity)) units · \(mail.budget.inFlight) in flight")
                        .foregroundStyle(Theme.text)
                }
                googleClient(a)
                AgentAccessPanel(access: model.agentAccess, showSetupKeys: false)
                    .padding(14).overlay(Rectangle().stroke(Theme.border, lineWidth: 1))
                HStack(spacing: 10) {
                    KeyCap("g")
                    Text(model.agentAccess.signedIn ? "agent access" : "set up agent access").foregroundStyle(Theme.amber)
                    Text(model.agentAccess.signedIn ? "sign-in, test, setup" : "client + read-only sign-in, in MOSS Mail's project").foregroundStyle(Theme.dimmer)
                    if model.agentAccess.signedIn { KeyCap("t"); Text("test").foregroundStyle(Theme.amber) }
                }
                HStack(spacing: 10) {
                    KeyCap("x")
                    Text("sign out").foregroundStyle(Theme.amber)
                    Text("asks whether the mail on this Mac stays").foregroundStyle(Theme.dimmer)
                }
                .padding(.top, 8)
            } else {
                Text("not signed in").foregroundStyle(Theme.dim)
                HStack(spacing: 10) { KeyCap("↩"); Text("sign in with Google").foregroundStyle(Theme.amber) }
            }
        }
        .font(Theme.mono(13.5)).padding(18)
    }

    /// The OAuth client the account signed in with, and what this Mac's agents asked Google today.
    @ViewBuilder private func googleClient(_ a: AccountRecord) -> some View {
        let path = a.googleClient.resolvedPath
        let own = path == a.googleClient.path
        HStack(spacing: 10) {
            Text("Google client").foregroundStyle(Theme.faint).frame(width: 140, alignment: .leading)
            Text(path == nil ? "no client file" : own ? "clients/\((a.googleClient.path as NSString).lastPathComponent)" : "built into MOSS Mail")
                .foregroundStyle(Theme.text)
            Text((a.googleClient == .workspace ? "Google Workspace" : "personal Gmail") + " · desktop app client").foregroundStyle(Theme.dimmer)
            if own {
                KeyCap("f"); Text("show in Finder").foregroundStyle(Theme.amber)
            }
        }
        if model.agentAccess.signedIn { AgentRequestsLine(access: model.agentAccess) }
    }

    /// Its own view: the count changes while agents read, and only this line is drawn again.
    private struct AgentRequestsLine: View {
        @ObservedObject var access: AgentAccess
        var body: some View {
            HStack(spacing: 10) {
                Text("agents today").foregroundStyle(Theme.faint).frame(width: 140, alignment: .leading)
                Text(AgentUsageMeter.line(access.usage)).foregroundStyle(access.usage.limitReached ? Theme.red : Theme.text)
                Text("Google allows 5,000 a day · resets \(Format.clock(AgentUsage.nextReset()))").foregroundStyle(Theme.dimmer)
            }
        }
    }

    // MARK: sessions

    private var sessionsPanel: some View {
        let choice = SummarySettings.choice
        let threadSessions = model.mail.sessions.sessions.filter { $0.kind == .thread }
        return VStack(alignment: .leading, spacing: 0) {
            sessionRow(.newSessions, "New sessions") {
                HStack(spacing: 12) {
                    PathBox(SummarySettings.label(AgentCatalog.defaultChoice(for: AgentCatalog.lastAgent)))
                    KeyCap("↩"); Text("change").foregroundStyle(Theme.dimmer)
                }
                Text("the agent, model and effort the picker starts on · every new session still asks")
                    .foregroundStyle(Theme.dimmer)
            }
            sessionRow(.summaryAgent, "Summary agent") {
                HStack(spacing: 12) {
                    PathBox(SummarySettings.label(choice))
                    KeyCap("↩"); Text("change").foregroundStyle(Theme.dimmer)
                }
                Text("starts a thread's session when it needs a summary and has none · a thread's own session is always reused")
                    .foregroundStyle(Theme.dimmer)
            }
            sessionRow(.topicSummaries, "Topic summaries") {
                HStack(spacing: 12) {
                    Text(SummarySettings.auto ? "on" : "off").font(Theme.mono(14, .semibold))
                        .foregroundStyle(SummarySettings.auto ? Theme.green : Theme.dim)
                    KeyCap("space"); Text("toggle").foregroundStyle(Theme.dimmer)
                }
                Text("automatic: a tracked topic that gets a new response is summarized · ⇧S on the list summarizes any topic")
                    .foregroundStyle(Theme.dimmer)
            }
            sessionRow(.messageSummaries, "Message summaries") {
                HStack(spacing: 12) {
                    Text(SummarySettings.autoMessages ? "on" : "off").font(Theme.mono(14, .semibold))
                        .foregroundStyle(SummarySettings.autoMessages ? Theme.green : Theme.dim)
                    KeyCap("space"); Text("toggle").foregroundStyle(Theme.dimmer)
                }
                Text("automatic: each new email from others in a tracked topic gets its own summary, queued in the topic's session · ⇧S in a thread summarizes the selected message")
                    .foregroundStyle(Theme.dimmer)
            }
            sessionRow(.threadSessions, "Thread sessions") {
                let running = threadSessions.filter(model.mail.sessions.isLive).count
                let writing = model.summaries.writingCount
                HStack(spacing: 12) {
                    Text(threadSessions.isEmpty ? "none yet" : "\(threadSessions.count) · \(running) running")
                        .foregroundStyle(Theme.text)
                    if running > 0 && !model.stopAllArmed {
                        KeyCap("x"); Text("stop all running").foregroundStyle(Theme.dimmer)
                    }
                }
                if model.stopAllArmed {
                    HStack(spacing: 10) {
                        Text("Stop all \(running) running thread session\(running == 1 ? "" : "s")?")
                            .font(Theme.mono(13, .semibold)).foregroundStyle(Theme.orange)
                        KeyCap("y"); Text("stop").foregroundStyle(Theme.text)
                        Text("· any other key keeps them").foregroundStyle(Theme.dimmer)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Color(hex: 0x2E1A0D))
                    .overlay(Rectangle().stroke(Theme.orange.opacity(0.6), lineWidth: 1))
                    Text(writing > 0 ? "\(writing) summar\(writing == 1 ? "y is" : "ies are") being written and will fail · history stays · the next summary starts a session again"
                         : "history stays · a thread's next summary starts its session again, in the same conversation")
                        .foregroundStyle(writing > 0 ? Theme.redSoft : Theme.dimmer)
                } else {
                    Text("in a thread: ⌘J opens its session · ⇧X twice deletes it with its history · one job per session at a time, at most 3 at once")
                        .foregroundStyle(Theme.dimmer)
                }
            }
        }
        .font(Theme.mono(13))
    }

    private func sessionRow<C: View>(_ i: AppModel.SessionsRow, _ title: String, @ViewBuilder _ content: () -> C) -> some View {
        let on = model.sessionsRow == i
        return VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                Text(on ? "›" : " ").foregroundStyle(Theme.amber).frame(width: 28, alignment: .leading)
                Text(title).font(Theme.mono(13.5, on ? .semibold : .regular))
                    .foregroundStyle(on ? Theme.bright : Theme.text)
                    .frame(width: 200, alignment: .leading)
                VStack(alignment: .leading, spacing: 7) { content() }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 18).padding(.vertical, 16)
            .background(on ? Theme.panelRaised.opacity(0.55) : .clear)
            .contentShape(Rectangle())
            .onTapGesture { model.sessionsRow = i }
            Rectangle().fill(Theme.rowBorder).frame(height: 1)
        }
    }

    // MARK: editor

    private var editorPanel: some View {
        let s = AppSettings.load()
        return VStack(alignment: .leading, spacing: 0) {
            editorRow(.lineWidth, "Line width", value: "\(s.wrapWidth) characters", keys: [("-", "narrower"), ("+", "wider")],
                      "where the guide in the plain editor and Vim's hard wrap are · 50 to 120 · on screen only, the email keeps one line per paragraph")
            editorRow(.keepVersions, "Keep versions", value: "\(s.keepVersions) per draft", keys: [("-", "fewer"), ("+", "more")],
                      "each time you leave a draft or press ⌘S, and each agent edit, is one version (v1, v2, …) · past this many the oldest goes · sending or deleting a draft removes all its versions")
            editorRow(.vim, "Vim editing", value: s.vimEditing ? "on" : "off", keys: [("space", "toggle")],
                      "⌘E in a draft opens its text in Vim, the app's own copy · your own Vim or Neovim and its settings are not touched")
            if s.vimEditing {
                editorRow(.wrapOnOpen, "Vim: wrap on open", value: s.wrapOnOpen ? "on" : "off", keys: [("space", "toggle")],
                          "the text opens hard-wrapped at column \(s.wrapWidth); each break it adds ends in a space")
                editorRow(.joinOnSave, "Vim: join on save", value: s.joinOnSave ? "on" : "off", keys: [("space", "toggle")],
                          "the breaks marked with a trailing space are joined back on :w / :wq, so the draft is soft-wrapped again · lines you ended with ↩ stay")
            }
        }
        .font(Theme.mono(13))
    }

    private func editorRow(_ i: AppModel.EditorRow, _ title: String, value: String, keys: [(String, String)], _ detail: String) -> some View {
        let selected = model.editorRow == i
        return VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                Text(selected ? "›" : " ").foregroundStyle(Theme.amber).frame(width: 28, alignment: .leading)
                Text(title).font(Theme.mono(13.5, selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Theme.bright : Theme.text)
                    .frame(width: 240, alignment: .leading)
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 12) {
                        Text(value).font(Theme.mono(14, .semibold)).foregroundStyle(value == "off" ? Theme.dim : Theme.green)
                        ForEach(keys, id: \.0) { k in
                            KeyCap(k.0); Text(k.1).foregroundStyle(Theme.dimmer)
                        }
                    }
                    Text(detail).foregroundStyle(Theme.dimmer)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 18).padding(.vertical, 14)
            .background(selected ? Theme.panelRaised.opacity(0.55) : .clear)
            .contentShape(Rectangle())
            .onTapGesture { model.editorRow = i }
            Rectangle().fill(Theme.rowBorder).frame(height: 1)
        }
    }

    // MARK: notifications

    private var notificationsPanel: some View {
        let s = AppSettings.load()
        return VStack(alignment: .leading, spacing: 0) {
            notificationRow(0, "Tracked thread replies", on: s.notifyTrackedReplies,
                            "a new email from someone else in a tracked thread, whatever its status (finished threads aside)")
            notificationRow(1, "  └ wait for its summary", on: s.notifyTrackedAfterSummary, dimmed: !s.notifyTrackedReplies || !SummarySettings.autoMessages,
                            SummarySettings.autoMessages
                                ? "the notification waits until the message summary is written and shows it · a failed summary notifies at once · never more than 20 min late"
                                : "message summaries are off (Settings → Sessions) · notifications go out at once")
            notificationRow(2, "Replies in any thread", on: s.notifyThreadReplies,
                            "a new email in a thread that already has messages, tracked or not")
            notificationRow(3, "Every new email", on: s.notifyAllMail,
                            "any email that arrives in the inbox, new threads included")
            Text("Each email notifies once, under the narrowest option that is on: tracked reply, then reply, then new email. More than three at once: one notification with the count. A click opens the thread.")
                .font(Theme.mono(12.5)).foregroundStyle(Theme.dimmer)
                .padding(.horizontal, 18).padding(.vertical, 14)
        }
        .font(Theme.mono(13))
    }

    private func notificationRow(_ i: Int, _ title: String, on: Bool, dimmed: Bool = false, _ detail: String) -> some View {
        let selected = model.notificationsRow == i
        return VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                Text(selected ? "›" : " ").foregroundStyle(Theme.amber).frame(width: 28, alignment: .leading)
                Text(title).font(Theme.mono(13.5, selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Theme.bright : Theme.text)
                    .frame(width: 240, alignment: .leading)
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 12) {
                        Text(on ? "on" : "off").font(Theme.mono(14, .semibold))
                            .foregroundStyle(on && !dimmed ? Theme.green : Theme.dim)
                        KeyCap("space"); Text("toggle").foregroundStyle(Theme.dimmer)
                    }
                    Text(detail).foregroundStyle(Theme.dimmer)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 18).padding(.vertical, 14)
            .background(selected ? Theme.panelRaised.opacity(0.55) : .clear)
            .opacity(dimmed ? 0.6 : 1)
            .contentShape(Rectangle())
            .onTapGesture { model.notificationsRow = i }
            Rectangle().fill(Theme.rowBorder).frame(height: 1)
        }
    }
}

struct PathBox: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(Theme.mono(14, .medium)).foregroundStyle(Theme.bright)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .overlay(Rectangle().stroke(Theme.separator, lineWidth: 1))
    }
}
