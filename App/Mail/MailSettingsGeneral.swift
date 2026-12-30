import AppKit
import MossMailCore
import SwiftUI

// Settings → General and Accounts in the Mail look. The controls call what the Terminal look's keys call
// (SettingsView, AppModel.handleSettings).

func revealInFinder(_ path: String) {
    let full = (path as NSString).expandingTildeInPath
    NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: full)
}

// MARK: General

struct MSGeneralPane: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var login = LoginItem.shared
    @ObservedObject private var logs = LogExport.shared
    @EnvironmentObject private var folder: DataFolderMonitor
    @EnvironmentObject private var mail: MailController
    @EnvironmentObject private var look: LookPrefs

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            SGroup("Look") {
                SBlock {
                    HStack(spacing: 12) {
                        LookCard(look: .mail, on: look.current == .mail) { look.look = .mail }
                        LookCard(look: .terminal, on: look.current == .terminal) { look.look = .terminal }
                    }
                }
                SRow("Appearance", sub: "Automatic follows the Mac's own setting") {
                    MSSegmented(options: [(AppAppearance.light, "Light"), (.dark, "Dark"), (.automatic, "Automatic")],
                                selection: $look.appearance)
                }
                SRow("Fade the side without the keys",
                     sub: "With the list beside the thread: while you use the keyboard, the side your keys don't go to fades a little. A click brings it back") {
                    MSSwitch(isOn: $look.dimInactiveSide, label: "Fade the side without the keys")
                }
            }
            SGroup("Library", note: "One folder with your mail, drafts, follow-ups, agent sessions, settings and sign-in. MOSS Mail pauses while it is away and carries on when it is back.") {
                SBlock {
                    VStack(alignment: .leading, spacing: 9) {
                        HStack(spacing: 8) {
                            MSPathBox(path: AppModel.tildePath(folder.path))
                            MButton("Show in Finder") { model.showLibrary() }
                                .disabled(!folder.state.isReady)
                        }
                        dataFolderStatus
                        HStack(spacing: 8) {
                            MButton("Open Library…", icon: "folder", help: "Another library, or a backup. MOSS Mail restarts with it (o)", key: "o") { model.openLibrary() }
                            MButton("New Library…", icon: "folder.badge.plus", help: "An empty one with its own sign-in and settings (n)", key: "n") { model.newLibrary() }
                            MButton("Back Up Library…", icon: "externaldrive.badge.timemachine", help: "A checked copy of everything in it (b)", key: "b") { model.backUpLibrary() }
                                .disabled(!folder.state.isReady)
                        }
                        .padding(.top, 3)
                    }
                }
            }
            SGroup("This Mac") {
                SRow("Open at login", sub: login.error ?? "MOSS Mail waits in the menu bar, so new mail is there when you need it",
                     subColor: login.error == nil ? MS.muted : MS.danger) {
                    MSSwitch(login.on, label: "Open at login (l)") { login.set($0) }
                }
                .onAppear { login.refresh() }
            }
            SGroup("Tracking") {
                SRow("Follow up when there's no reply after",
                     sub: "A tracked thread turns overdue this long after your last email. You can change it for each email when you send it.") {
                    MSPopUp(options: replyOptions, selection: replyKey, width: 190) { key in
                        model.update { $0.replyWindow = key < 0 ? .nextBusinessDay : .hours(key) }
                    }
                }
                if let a = mail.account {
                    let on = a.trackSent == true
                    SRow("Track every email I send",
                         sub: on ? "Sends start with the \(a.mossLabelName) label · mail you send from Gmail on the web or your phone is tracked too"
                                 : "Sends start without the \(a.mossLabelName) label · a reply in a tracked thread keeps it") {
                        MSSwitch(on, label: "Track every email I send") { _ in model.toggleTrackSent() }
                    }
                }
            }
            SGroup("App") {
                SRow("Check for new mail",
                     sub: "One Gmail history call each time · paused while the Mac sleeps · a warning after 3 minutes without an update") {
                    Text("Every \(model.settings.fetchForegroundSeconds) s in front · \(model.settings.fetchBackgroundSeconds) s behind")
                        .font(MS.small).foregroundStyle(MS.ink3).fixedSize()
                }
                SRow("Menu bar", sub: "Closing the window keeps MOSS Mail running in the menu bar") {
                    HStack(spacing: 6) {
                        Kbd("⌥⌘M")
                        Text("opens the window from anywhere").font(MS.small).foregroundStyle(MS.muted).fixedSize()
                    }
                }
            }
            MSUpdateRows()
            SGroup("Help") {
                SRow("Guide", sub: "Setting up, tracking, agents, mail filters, and what to do when something doesn't work") {
                    MButton("Licenses", kind: .ghost, help: "The open source projects MOSS Mail is made with") { GuideWindow.openLicenses(model) }
                    MButton("Open the Guide", icon: "book") { GuideWindow.open(model) }
                }
                SRow("Logs", sub: logsSub, subColor: logsFailed ? MS.danger : MS.muted) {
                    MButton(logs.phase == .working ? "Exporting…" : "Export Logs…", icon: "square.and.arrow.up", help: "Save a zip with the logs of the last 7 days (e)", key: "e") {
                        LogExport.shared.ask(model)
                    }
                    .disabled(logs.phase == .working)
                }
            }
            if let error = model.lastError { SStatus(.bad, error) }
        }
    }

    private var logsFailed: Bool { if case .failed = logs.phase { return true }; return false }
    private var logsSub: String {
        switch logs.phase {
        case .idle, .working: return "A zip for whoever looks into a problem: the last 7 days, the app's settings and crash reports. No mail, no addresses"
        case .done(let name): return "Saved as \(name)"
        case .failed(let why): return why.capitalizedFirst
        }
    }

    private var replyKey: Int {
        switch model.settings.replyWindow {
        case .nextBusinessDay: return -1
        case .hours(let h): return h
        }
    }

    private var replyOptions: [(Int, String)] {
        var options = [(-1, "Next business day"), (24, "24 hours"), (48, "48 hours")]
        if !options.contains(where: { $0.0 == replyKey }) { options.append((replyKey, "\(replyKey) hours")) }
        return options
    }

    @ViewBuilder private var dataFolderStatus: some View {
        switch folder.state {
        case .ready(let info):
            let free = info.freeBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
            let threads = mail.counts[.all].map { " · \($0.formatted()) threads stored" } ?? ""
            SStatus(.ok, "Ready" + (free.map { " · \($0) free" } ?? "") + threads)
        case .unavailable(_, let problem):
            SStatus(.bad, problem.summary.capitalizedFirst)
            if problem.canInitialize {
                HStack(spacing: 10) {
                    MButton("Initialize", kind: .primary) { model.initializeDataFolder() }
                    Text("Creates the folder if needed, then writes the marker and layout · only into an empty folder")
                        .font(MS.small).foregroundStyle(MS.muted).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("Initialize is only offered for a missing or empty folder").font(MS.small).foregroundStyle(MS.faint)
            }
        }
    }
}

/// A look to pick, with a small drawing of it.
private struct LookCard: View {
    let look: AppLook
    let on: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                drawing
                    .frame(height: 70)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                HStack(spacing: 6) {
                    Text(look.title).font(MS.font(13, .semibold)).foregroundStyle(MS.ink)
                    if on { Image(systemName: "checkmark.circle.fill").font(MS.font(12, .semibold)).foregroundStyle(MS.btn) }
                }
                .padding(.top, 8)
                Text(look == .mail ? "Buttons and menus; shortcuts optional" : "Dense, keyboard-first, monospaced")
                    .font(MS.small).foregroundStyle(MS.muted).padding(.top, 1)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(on ? MS.selBg : (hovering ? MS.hover : MS.bg)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(on ? MS.btn : MS.line2, lineWidth: on ? 1.5 : 1))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(MS.quick, value: hovering)
        .animation(MS.spring, value: on)
        .help(look == .mail ? "Use the Mail look" : "Use the Terminal look (Settings then open inside the main window)")
    }

    @ViewBuilder private var drawing: some View {
        if look == .mail {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(0..<3, id: \.self) { i in
                        HStack(spacing: 4) {
                            Circle().fill(MS.avatars[i + 1].0).frame(width: 9, height: 9)
                            VStack(alignment: .leading, spacing: 2.5) {
                                Capsule().fill(i == 0 ? MS.btn : MS.line3).frame(width: 34, height: 3.5)
                                Capsule().fill(MS.line2).frame(width: 24, height: 3)
                            }
                        }
                    }
                }
                .padding(6)
                .frame(maxHeight: .infinity, alignment: .top)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(MS.bg))
                VStack(alignment: .leading, spacing: 5) {
                    Capsule().fill(MS.ink3.opacity(0.7)).frame(width: 70, height: 5)
                    Capsule().fill(MS.aiBg).frame(height: 9).overlay(alignment: .leading) {
                        Capsule().fill(MS.ai.opacity(0.7)).frame(width: 40, height: 3).padding(.leading, 5)
                    }
                    Capsule().fill(MS.line3).frame(width: 90, height: 3.5)
                    Capsule().fill(MS.line3).frame(width: 66, height: 3.5)
                }
                .padding(6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(MS.bg))
            }
            .padding(6)
            .background(MS.subtle)
        } else {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 4) {
                    Capsule().fill(Color(hex: 0xD6A648)).frame(width: 30, height: 4)
                    Capsule().fill(Color(hex: 0x6B6A5E)).frame(width: 50, height: 4)
                }
                ForEach([0.62, 0.85, 0.7, 0.9], id: \.self) { w in
                    HStack(spacing: 4) {
                        Capsule().fill(Color(hex: w == 0.85 ? 0xD6A648 : 0x8A8C7A)).frame(width: 6, height: 4)
                        GeometryReader { g in
                            Capsule().fill(Color(hex: w == 0.85 ? 0xE8E3C8 : 0x5E6052)).frame(width: g.size.width * w, height: 4)
                        }
                        .frame(height: 4)
                    }
                }
            }
            .padding(9)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(hex: 0x0D0E0B))
        }
    }
}

// MARK: Accounts

struct MSAccountsPane: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            if let a = mail.account {
                header(a)
                labels(a)
                MSAgentAccessGroup(access: model.agentAccess)
                clientGroup(a)
                SGroup("On this Mac") {
                    SRow("Stored threads", sub: "Mail from the last 90 days, without the mail of filters with Skip download on") {
                        Text((mail.counts[.all] ?? 0).formatted()).font(MS.body).foregroundStyle(MS.ink2).monospacedDigit()
                    }
                    SRow("Gmail budget", sub: "Gmail's limit on calls; the app waits when it runs low") {
                        Text("\(Int(mail.budget.available).formatted()) of \(Int(mail.budget.capacity).formatted()) units · \(mail.budget.inFlight) in flight")
                            .font(MS.small).foregroundStyle(MS.ink3).monospacedDigit().fixedSize()
                    }
                }
            } else {
                SGroup {
                    SRow("Not signed in", sub: "Sign in with Google to fetch mail. The account's settings show up here after.") {
                        MButton("Sign In with Google…", kind: .primary) {
                            MailSettingsWindow.close()
                            model.showMainWindow()
                            mail.beginSignIn()
                        }
                    }
                }
            }
        }
    }

    private func header(_ a: AccountRecord) -> some View {
        let name = a.displayName.flatMap { $0.isEmpty ? nil : $0 } ?? NSFullUserName()
        return HStack(spacing: 14) {
            Avatar(name: name.isEmpty ? a.email : name, email: a.email, size: 48)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(name.isEmpty ? a.email : name).font(MS.font(16, .bold)).foregroundStyle(MS.ink)
                    if mail.devReadOnly { MTag(text: "Read-only", fg: MS.warn, bg: MS.warnBg) }
                }
                Text("\(a.email) · \(a.googleClient == .workspace ? "Google Workspace" : "Gmail") · signed in \(Self.day(a.createdAt))")
                    .font(MS.body).foregroundStyle(MS.muted).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            MButton("Sign Out…", help: "Asks whether to keep the mail on this Mac (x)") { model.askSignOut() }
        }
        .msCard(padding: 14, radius: 14)
    }

    static func day(_ date: Date) -> String {
        let sameYear = Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year)
        return date.formatted(sameYear ? .dateTime.month(.abbreviated).day() : .dateTime.month(.abbreviated).day().year())
    }

    // MARK: tracking labels

    private func labels(_ a: AccountRecord) -> some View {
        let titles = ["Open topics", "Done", "Cancelled"]
        let notes = ["Tracked threads that are still open · listed in the Tracked tab",
                     "Done swaps the tracking label for this one",
                     "Cancelled swaps the tracking label for this one"]
        let names = model.labelNames
        let current = model.currentLabelNames
        let ids = [a.mossLabelId, a.doneLabelId, a.cancelledLabelId]
        return SGroup("Tracking labels in Gmail",
                      note: "Rename them here; the app then asks whether to move the threads under the old names.") {
            ForEach(0..<3, id: \.self) { i in
                let changed = names[i] != current[i]
                SRow(titles[i],
                     sub: changed ? "Was “\(current[i])”" : (ids[i] == nil ? notes[i] + " · created the first time it's used" : notes[i]),
                     subColor: changed ? MS.warn : MS.muted) {
                    MSField(placeholder: current[i], text: labelBinding(i), mono: true)
                        .frame(width: 210)
                        .disabled(model.labelBusy != nil)
                }
            }
            if model.labelsChanged || model.labelBusy != nil {
                SBlock { labelBar }
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(MS.spring, value: model.labelsChanged)
        .animation(MS.spring, value: model.labelBusy)
    }

    private func labelBinding(_ i: Int) -> Binding<String> {
        Binding(get: { model.labelNames[i] }, set: { value in
            var draft = model.labelDraft.isEmpty ? model.currentLabelNames : model.labelDraft
            guard draft.indices.contains(i) else { return }
            draft[i] = value
            model.labelDraft = draft == model.currentLabelNames ? [] : draft
        })
    }

    @ViewBuilder private var labelBar: some View {
        if let busy = model.labelBusy {
            SCallout {
                MSSpinner()
                Text(busy.capitalizedFirst + "…").font(MS.body).foregroundStyle(MS.ink2)
            }
        } else if let problem = model.labelProblem {
            SCallout(tint: MS.danger, fill: MS.dangerBg, icon: "exclamationmark.triangle.fill") {
                Text(problem.capitalizedFirst).font(MS.body).foregroundStyle(MS.danger)
                Spacer(minLength: 8)
                MButton("Discard Changes", kind: .ghost) { model.labelDraft = [] }
            }
        } else {
            SCallout(icon: "tag") {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Move the threads to the new names?").font(MS.font(13, .semibold)).foregroundStyle(MS.ink)
                    Text("Move: every email goes from the old labels to the new ones in Gmail (a rename when the new name is free). Use as is: threads under the old names stop counting as tracked.")
                        .font(MS.small).foregroundStyle(MS.muted).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 6) {
                    MButton("Move Threads", kind: .primary) { model.applyLabels(migrate: true) }
                    HStack(spacing: 6) {
                        MButton("Discard", kind: .ghost) { model.labelDraft = [] }
                        MButton("Use As Is") { model.applyLabels(migrate: false) }
                    }
                }
            }
        }
    }

    // MARK: Google client

    private func clientGroup(_ a: AccountRecord) -> some View {
        let kind = a.googleClient
        let path = kind.resolvedPath
        let own = path == kind.path
        let added = path.flatMap { (try? FileManager.default.attributesOfItem(atPath: $0))?[.modificationDate] as? Date }
        return SGroup("Google client", note: "The OAuth client this account signed in with. A new client means signing in again.") {
            SRow(path == nil ? "No client file" : (own ? (kind.path as NSString).lastPathComponent : "Built into MOSS Mail"),
                 sub: [kind == .workspace ? "Google Workspace" : "Personal Gmail", "Desktop app client",
                       own ? added.map { "added \(Self.day($0))" } : nil].compactMap { $0 }.joined(separator: " · ")) {
                if own, let path { MButton("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) } }
            }
        }
    }
}

/// Settings → Accounts → agents reading Gmail through Google's Gmail MCP (DESIGN.md §37).
struct MSAgentAccessGroup: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var access: AgentAccess

    var body: some View {
        SGroup("Agents reading Gmail",
               note: "Agents on this Mac (Claude Code, Codex, Antigravity) read Gmail through MOSS Mail: they run mossmail, the app asks Google, and Google's approval questions show up in the app. Free up to 5,000 requests a day.") {
            SRow("Google's Gmail access for agents",
                 sub: access.signedIn ? "Read-only · \(access.scope?.replacingOccurrences(of: "https://www.googleapis.com/auth/", with: "") ?? "signed in")"
                    : (access.hasClient ? "The agent client is in place · sign in once, read-only" : "Needs its own Google client, marked for AI agents")) {
                HStack(spacing: 8) {
                    status
                    if !access.signedIn {
                        if access.hasClient, !access.signingIn {
                            MButton("Sign In…", kind: .primary) { access.beginSignIn() }
                        } else if access.signingIn {
                            MButton("Cancel") { access.cancelSignIn() }
                        } else {
                            MButton("Set Up…", kind: .primary) { openStep() }
                        }
                    } else {
                        MButton("Manage…") { openStep() }
                    }
                }
            }
            if access.signedIn {
                SRow("Test the connection",
                     sub: access.testing ? "Asking Google…" : (access.testResult ?? "Checks that agents can reach Gmail through the app"),
                     subColor: access.testOK ? MS.ok : (access.testResult == nil || access.testing ? MS.muted : MS.danger)) {
                    MButton("Test") { access.test() }.disabled(access.testing)
                }
                SRow("Today's requests", sub: "A search counts 10, reading a thread 1. Google's limit is for everyone who shares your Google client") {
                    SUsageMeter(usage: access.usage)
                }
            }
            if let e = access.error {
                SBlock { SStatus(.bad, e) }
            }
        }
    }

    @ViewBuilder private var status: some View {
        if access.signedIn {
            Chip(text: "Connected", fg: MS.ok, bg: MS.okBg, icon: "checkmark")
        } else if access.signingIn {
            Chip(text: "Waiting for Google…", fg: MS.warn, bg: MS.warnBg)
        } else if access.hasClient {
            Chip(text: "Not signed in", fg: MS.warn, bg: MS.warnBg)
        } else {
            Chip(text: "Not set up", fg: MS.muted)
        }
    }

    /// The agent-access step in the main window: client, sign-in, test, the setup agent (Terminal look: `g`).
    private func openStep() {
        MailSettingsWindow.close()
        access.reload()
        model.agentStep = true
        model.showMainWindow()
    }
}
