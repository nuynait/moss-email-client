import AppKit
import MossMailCore
import SwiftUI

/// Getting a Google OAuth client for the account kind the person picked (DESIGN.md §5, §24): the steps on the Login
/// screen, importing the files somebody gave you, or a Claude Code setup session that ships with the app's skills and stops
/// whenever Google wants the person to sign in. The screen watches for the file and offers sign-in once it is there.
@MainActor
final class GoogleClientSetup: ObservableObject {
    /// The account kind the Login screen is showing; `w` / `p` switch it.
    /// Starts on `-loginKind workspace|personal` when given, else the first kind with a client.
    @Published var kind: GoogleClientKind = UserDefaults.standard.string(forKey: "loginKind").flatMap(GoogleClientKind.init)
        ?? GoogleClientKind.allCases.first { $0.resolvedPath != nil } ?? .workspace {
        didSet { if kind != oldValue { clientError = nil; check() } }
    }
    @Published private(set) var ready: Set<GoogleClientKind> = Set(GoogleClientKind.allCases.filter { $0.resolvedPath != nil })
    @Published private(set) var agentError: String?
    @Published private(set) var clientError: String?
    private var timer: Timer?
    /// The waiting file isn't the one for this account: another one takes its place.
    private var passedOver: [GoogleClientKind: Date] = [:]

    /// The client that is here belongs to somebody else: ask for a new one. Accounts that use it have their own copy.
    var canStartOver: Bool { hasClient && FileManager.default.fileExists(atPath: kind.path) }

    func startOver() {
        guard canStartOver, let made = mtime(kind.path) else { return }
        passedOver[kind] = made
        check()
        watch()
    }

    private func isPassedOver(_ k: GoogleClientKind) -> Bool { passedOver[k].map { mtime(k.path) == $0 } ?? false }

    var hasClient: Bool { ready.contains(kind) }

    /// Where the steps start. Google's "Personal" page (DESIGN.md §24) makes the project, turns on the Workspace APIs and
    /// creates the client in one form; `apis` and `clientType` are Google's own parameters and fill the form in.
    static func consoleURL(_ kind: GoogleClientKind) -> URL {
        switch kind {
        case .workspace: return URL(string: "https://console.cloud.google.com/projectcreate")!
        case .personal: return URL(string: "https://console.cloud.google.com/auth/overview/personal?apis=ws&clientType=desktop")!
        }
    }

    /// The Gmail API's page in the Cloud console, for the project this kind's client belongs to.
    static func gmailAPIURL(_ kind: GoogleClientKind) -> URL {
        var c = URLComponents(string: "https://console.cloud.google.com/apis/library/gmail.googleapis.com")!
        if let id = (try? OAuthClientConfig.load(kind: kind))?.projectId { c.queryItems = [URLQueryItem(name: "project", value: id)] }
        return c.url!
    }

    static func steps(_ kind: GoogleClientKind) -> [(String, String)] {
        switch kind {
        case .workspace:
            return [
                ("Pick a project", "reuse one under your company’s organization, or New project “MOSS Mail” there · no billing, no trial"),
                ("Enable the Gmail API", "APIs & Services → Library → Gmail API → Enable"),
                ("Consent screen", "Google Auth Platform → Get started · app name “MOSS Mail” · Audience: Internal"),
                ("Scopes", "Data access → add gmail.modify and gmail.send"),
                ("Create the client", "Clients → Create client → Desktop app “MOSS Mail Mac” · leave “for an AI-powered agent” off"),
                ("Save the JSON", "Download JSON → \(AppModel.tildePath(kind.path))"),
                ("If sign-in is refused", "a Workspace admin trusts the client id: Admin console → Security → API controls"),
            ]
        case .personal:
            return [
                ("Open Google’s page", "with the Gmail account you want to read here · the form is filled in already"),
                ("Agree and continue", "leave “for an AI-powered agent” off, tick Google’s data policy, press Continue"),
                ("Download the JSON", "Google shows this window only once, so download it before you close it"),
                ("Choose the file here", "it is in your Downloads folder, named client_secret_….json"),
            ]
        }
    }

    /// What `i` asks for: a team's two files, or the one file Google just made.
    static func filesHint(_ kind: GoogleClientKind) -> String {
        kind == .workspace ? "workspace.json and agent.json · copied into your library"
            : "client_secret_….json from your Downloads · copied into your library"
    }

    /// Checks for the file every 2 s while the Login screen shows the setup; stops itself once the file is there.
    func watch() {
        check()
        guard timer == nil, !hasClient else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.check() }
        }
        timer?.tolerance = 0.5
    }

    func stopWatching() {
        timer?.invalidate()
        timer = nil
    }

    func check() {
        adoptDownloadedClient()
        var now = Set<GoogleClientKind>()
        for k in GoogleClientKind.allCases {
            guard let path = k.resolvedPath, !(path == k.path && isPassedOver(k)) else { continue }
            do {
                _ = try OAuthClientConfig.load(path: path)
                guard OAuthClientConfig.isDesktopClient(path: path) else {
                    if k == kind { clientError = "\(AppModel.tildePath(path)) is not a Desktop app client · create a Desktop app client instead" }
                    continue
                }
                now.insert(k)
                if path == k.path { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path) }
            } catch {
                if k == kind { clientError = "\(AppModel.tildePath(path)) is not a Google client JSON: \(error)" }
            }
        }
        if now.contains(kind) { clientError = nil }
        if now != ready { ready = now }
        if hasClient { stopWatching() }
    }

    /// The setup browser saves Google's client JSON in the data folder's tmp/downloads. The newest Desktop client there
    /// becomes this kind's client file (when it has none yet); the agent never has to touch the file.
    private func adoptDownloadedClient() {
        let fm = FileManager.default
        let dir = DataPaths.current.downloads
        guard !fm.fileExists(atPath: kind.path) || isPassedOver(kind),
              let names = try? fm.contentsOfDirectory(atPath: dir) else { return }
        let files = names.filter { $0.hasSuffix(".json") }.map { dir + "/" + $0 }
            .sorted { (mtime($0) ?? .distantPast) > (mtime($1) ?? .distantPast) }
        guard let newest = files.first(where: { OAuthClientConfig.isDesktopClient(path: $0) }) else { return }
        do {
            try DataPaths.makePrivate(DataPaths.current.clients)
            if fm.fileExists(atPath: kind.path) { try fm.removeItem(atPath: kind.path) }
            try fm.moveItem(atPath: newest, toPath: kind.path)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: kind.path)
        } catch {
            clientError = "could not save the downloaded client: \(error)"
        }
    }

    private func mtime(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }

    /// `i`: the client file for this account kind, alone or together with the agents' (`agent` in its name).
    func importClient() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.json]
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        panel.prompt = "Import"
        panel.message = kind == .workspace ? "Choose workspace.json, and agent.json if you have it"
            : "Choose the client_secret_….json you downloaded from Google"
        guard panel.runModal() == .OK else { return }
        do { try importFiles(panel.urls.map(\.path)) } catch { clientError = "not imported: \(error)" }
    }

    /// One file is this account kind's client. Of two, the one with "agent" in its name is the agents'.
    func importFiles(_ paths: [String]) throws {
        func name(_ p: String) -> String { ((p as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased() }
        var app: String?, agent: String?
        if paths.count == 1 {
            app = paths[0]
            guard !name(paths[0]).contains("agent") else { throw SetupError("\(name(paths[0])).json is the client for agents · choose the app's own client, or both files") }
        } else {
            guard paths.count == 2, let a = paths.first(where: { name($0).contains("agent") }), let o = paths.first(where: { $0 != a }), !name(o).contains("agent") else {
                throw SetupError("choose \(kind.rawValue).json and agent.json, or one file at a time")
            }
            (app, agent) = (o, a)
        }
        for p in [app, agent].compactMap({ $0 }) {
            _ = try OAuthClientConfig.load(path: p)
            guard OAuthClientConfig.isDesktopClient(path: p) else { throw SetupError("\(name(p)).json is not a Desktop app client") }
        }
        if let app { if let k = GoogleClientKind(rawValue: name(app)) { kind = k } }
        try Self.makeConfigFolders()
        for (from, to) in [(app, kind.path), (agent, DataPaths.current.agentClient)] {
            guard let from else { continue }
            if FileManager.default.fileExists(atPath: to) { try FileManager.default.removeItem(atPath: to) }
            try FileManager.default.copyItem(atPath: from, toPath: to)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: to)
        }
        check()
    }

    func openConsole() { NSWorkspace.shared.open(Self.consoleURL(kind)) }

    func openGmailAPI() { NSWorkspace.shared.open(Self.gmailAPIURL(kind)) }

    func copyPath() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(kind.path, forType: .string)
    }

    private static func makeConfigFolders() throws {
        try DataPaths.makePrivate(DataPaths.current.clients)
    }

    /// `a`: the setup agent, an app-managed session (DESIGN.md §25) shown in the Login screen's agent pane. Its
    /// working folder gets the app's skills (the setup skill and agent-browser). Nothing secret is in the prompt.
    func startAgent(sessions: AgentSessions, choice: AgentChoice) {
        do {
            try Self.makeConfigFolders()
            try sessions.start(kind: .googleSetup, choice: choice, title: "Google client setup · \(kind.rawValue)",
                               prompt: Self.prompt(kind))
            agentError = nil
            watch()
        } catch {
            agentError = "\(error)"
        }
    }

    struct SetupError: Error, CustomStringConvertible {
        let description: String
        init(_ d: String) { description = d }
    }

    static func prompt(_ kind: GoogleClientKind) -> String {
        """
        Use the mossmail-google-setup skill (skills/mossmail-google-setup/SKILL.md) to set up MOSS Mail's Google \
        client for a **\(kind.rawValue)** account (\(kind.title), like \(kind.example)). Drive the browser with \
        `./agent-browser` (skills/agent-browser/SKILL.md). Save the client JSON as \
        \(kind.path). Stop and ask me whenever Google wants me to sign in, verify or accept terms. Start by telling me \
        in two lines what you are going to do.
        """
    }
}

/// The Login screen's setup panel for the chosen account kind, shown while its client file is missing.
struct GoogleClientSetupPanel: View {
    @ObservedObject var setup: GoogleClientSetup
    @ObservedObject private var chrome = ChromeCheck.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text("FIRST: A GOOGLE CLIENT FOR \(setup.kind == .workspace ? "YOUR ORGANIZATION" : "YOUR GMAIL")")
                    .font(Theme.mono(12, .semibold)).foregroundStyle(Theme.amber)
                Text(setup.kind == .workspace ? "one per organization · free, no billing account" : "one per person · free, no billing account")
                    .font(Theme.mono(12.5)).foregroundStyle(Theme.dimmer)
            }
            Text(setup.kind == .workspace
                 ? "MOSS Mail talks to Gmail with your own Google client. Ask the person who gave you MOSS Mail for the two client files, then import them here. Choose both at once."
                 : "MOSS Mail talks to Gmail with your own Google client. Google makes one with a short form, and it works only for the account that made it.")
                .font(Theme.mono(13)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            if setup.kind == .personal { stepRows }
            HStack(spacing: 10) {
                Text(setup.kind == .workspace ? "i  Import the client files" : "i  Import the client file").font(Theme.mono(13.5, .semibold)).foregroundStyle(Theme.background)
                    .padding(.horizontal, 12).padding(.vertical, 6).background(Theme.amber)
                Text(GoogleClientSetup.filesHint(setup.kind))
                    .font(Theme.mono(12.5)).foregroundStyle(Theme.dimmer).fixedSize(horizontal: false, vertical: true)
            }
            Text(setup.kind == .workspace ? "NO FILES? MAKE YOUR OWN, ABOUT 5 MINUTES" : "RATHER NOT DO IT BY HAND?").font(Theme.mono(11.5)).foregroundStyle(Theme.faint).padding(.top, 4)
            HStack(spacing: 10) {
                KeyHint("a", label: chrome.installed ? "let an agent set it up" : "get Google Chrome")
                Text(chrome.installed ? "in its own Chrome window · it stops whenever Google needs you"
                     : "an agent can do it, but it needs Chrome, which isn't on this Mac")
                    .font(Theme.mono(12.5)).foregroundStyle(Theme.dimmer).fixedSize(horizontal: false, vertical: true)
            }
            agentLine
            if setup.kind == .workspace {
                Text("OR BY HAND").font(Theme.mono(11.5)).foregroundStyle(Theme.faint).padding(.top, 4)
                stepRows
            }
            HStack(spacing: 16) {
                KeyHint("o", label: setup.kind == .workspace ? "open Cloud Console" : "open Google’s page")
                KeyHint("y", label: "copy the file path")
                KeyHint("h", label: "guide")
            }
            .padding(.top, 4)
            if let e = setup.clientError { Text(e).font(Theme.mono(13)).foregroundStyle(Theme.red) }
            HStack(spacing: 8) {
                Spinner()
                Text("waiting for \(AppModel.tildePath(setup.kind.path)) · sign-in is offered as soon as it is there")
                    .font(Theme.mono(12.5)).foregroundStyle(Theme.faint)
            }
        }
        .padding(16)
        .overlay(Rectangle().stroke(Theme.border, lineWidth: 1))
        .onAppear { setup.watch() }
        .onDisappear { setup.stopWatching() }
    }

    private var stepRows: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(GoogleClientSetup.steps(setup.kind).enumerated()), id: \.offset) { i, step in
                HStack(alignment: .top, spacing: 0) {
                    Text("\(i + 1)").foregroundStyle(Theme.amber).frame(width: 24, alignment: .leading)
                    Text(step.0).foregroundStyle(Theme.bright).frame(width: 190, alignment: .leading)
                    Text(step.1).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .font(Theme.mono(13))
    }

    @ViewBuilder private var agentLine: some View {
        if let e = setup.agentError {
            Text("the setup agent did not start: \(e)").font(Theme.mono(13)).foregroundStyle(Theme.red)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// `w` / `p`: which kind of account to add, with whether its client is ready.
struct AccountKindPicker: View {
    @ObservedObject var setup: GoogleClientSetup

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("WHICH ACCOUNT?").font(Theme.mono(11.5)).foregroundStyle(Theme.faint)
            ForEach(GoogleClientKind.allCases, id: \.self) { k in
                let on = setup.kind == k
                HStack(spacing: 12) {
                    KeyCap(k == .workspace ? "w" : "p")
                    Text(k.title).foregroundStyle(on ? Theme.bright : Theme.dim).frame(width: 220, alignment: .leading)
                    Text(k.example).foregroundStyle(Theme.dimmer).frame(width: 150, alignment: .leading)
                    Text(setup.ready.contains(k) ? "✓ client ready" : "needs a client")
                        .foregroundStyle(setup.ready.contains(k) ? Theme.green : Theme.faint)
                        .lineLimit(1).fixedSize()
                    Spacer()
                }
                .font(Theme.mono(13.5))
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(on ? Theme.amber.opacity(0.12) : Color.clear)
                .overlay(alignment: .leading) { if on { Rectangle().fill(Theme.amber).frame(width: 2) } }
            }
        }
    }
}
