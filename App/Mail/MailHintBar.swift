import AppKit
import MossMailCore
import SwiftUI

// The Mail look's key hint bar (DESIGN.md §42): a bar along the bottom of the window with the keys for what is in
// front of the person, most useful first. It shows only hints (status stays in the title bar), and it is always on.
// The Settings window and the in-window Settings screen have none. The lists follow the draft reviewed on
// 2026-12-24; every key in them is in KeySheetData (the ? page).

// MARK: what the bar shows

struct MailHint: Hashable {
    /// One key cap each ("j", "k"; "⌘↩"; "1–4").
    var keys: [String]
    var label: String
    /// Never dropped when the window is narrow: the way out (esc) and moments.
    var pin = false
    /// A moment (undo, retry, stop): accent colour, placed first.
    var accent = false

    /// `keys` is the caps separated by spaces: "j k", "⌃D ⌃U", "1–4 d c".
    init(_ keys: String, _ label: String, pin: Bool = false, accent: Bool = false) {
        self.keys = keys.split(separator: " ").map(String.init)
        self.label = label
        self.pin = pin || accent
        self.accent = accent
    }

    static func esc(_ label: String) -> MailHint { MailHint("esc", label, pin: true) }
    static func moment(_ keys: String, _ label: String) -> MailHint { MailHint(keys, label, accent: true) }
}

struct MailHintSet: Equatable {
    /// The fixed hints at the right end: ⌘K Commands and ? Shortcuts, ⌘K alone (where `?` types), or none.
    enum Right { case both, cmd, none }

    var chip: String?
    var note: String?
    var hints: [MailHint]
    var right: Right = .both

    static let rightHints: [Right: [MailHint]] = [
        .both: [MailHint("⌘K", "Commands"), MailHint("?", "Shortcuts")],
        .cmd: [MailHint("⌘K", "Commands")],
        .none: [],
    ]

    var allKeys: Set<String> { Set((hints + (Self.rightHints[right] ?? [])).flatMap(\.keys)) }
}

/// The open thread's own state that changes the list.
struct MailHintThreadFlags: Equatable {
    var full = false
    var attachment = false
    var pane = false
}

@MainActor
enum MailHints {
    private typealias H = MailHint

    /// The hints for what is on screen now; nil: no bar (Settings).
    static func make(_ m: AppModel, state: MailHintState, thread t: MailHintThreadFlags? = nil, searchRunning: Bool = false) -> MailHintSet? {
        let mail = m.mail
        let inText = state.focus == .text
        if case .settings = m.screen { return nil }

        // Panels over the window, top-most first (as MailOverlayLayer and MailComposeOverlays stack them).
        if m.look.look == nil {
            var set = lookPicker
            if mail.accountState != .ready { set.hints += [H("c", "Library"), H("h", "Guide")] }
            return set
        }
        if let a = m.agentAccess.approval { return approval(choices: a.approval.choices.map(\.id)) }
        if m.question != nil { return MailHintSet(note: "Any other key: no", hints: [H("y", "Yes")], right: .none) }
        if m.imagePreview != nil { return imagePreview }
        if m.showHelp { return MailHintSet(note: "Press any key to see what it does", hints: [H("/", "Search"), .esc("Close")], right: .none) }
        if m.paletteOpen { return MailHintSet(note: "Type to filter", hints: [H("↑ ↓", "Move"), H("↩", "Run"), .esc("Close")], right: .none) }
        if m.agentPicker != nil { return agentPicker }
        if let p = m.statusPicker { return p.archiving ? archiveAsk : statusPicker }
        if let p = m.deferPicker {
            return p.typing ? MailHintSet(hints: [H("↩", "Defer"), .esc("Stop typing")], right: .cmd) : deferPicker
        }
        if let c = m.confirm { return send(c, m) }
        if m.deleteDraft != nil { return MailHintSet(hints: [H("↩", "Delete"), .esc("Keep it")]) }
        if let v = m.versionsView { return versions(v) }
        if m.draftPicker != nil { return draftList }
        if m.compose?.picking != nil { return accounts(m) }
        if m.vimEditing { return vim }
        if state.focus == .pane { return agentPane }

        // Setup and paused.
        if m.isPaused { return MailHintSet(hints: [H("↩", "Check again"), H("o", "Open another library"), H("⌘,", "Settings")]) }
        switch mail.accountState {
        case .signedOut, .failed: return later(m, signIn(mail.clientSetup, apiOff: mail.gmailAPIOff))
        case .filtersStep where m.nameStep, .ready where m.nameStep: return later(m, MailHintSet(hints: [H("↩", "Continue"), H("h", "Guide")]))
        case .signingIn: return MailHintSet(hints: [H("r", "Open the page again"), H("y", "Copy the link"), H("h", "Guide"), .esc("Cancel")])
        case .storageFailed: return MailHintSet(hints: [H("↩", "Try again"), H("⌘Q", "Quit")])
        case .filtersStep where m.toolsStep && !m.agentStep:
            return MailHintSet(hints: [H("↩", m.tools.done ? "Continue" : "Install"), H("s", "Skip"), H("h", "Guide")])
        case .filtersStep where !m.agentStep:
            return later(m, MailHintSet(hints: [H("↩", "Start the first download"), H("j k", "Move"), H("␣", "Skip download"), H("a", "All on · off"), H("o", "Gmail's filters"), H("h", "Guide")]))
        case .unknown: return MailHintSet(hints: [])
        default: break
        }
        if m.agentStep { return agentAccess(m.agentAccess) }
        if mail.firstDownload { return MailHintSet(hints: [H("↩", "Open the inbox"), H("l", "Open at login"), H("h", "Guide"), .esc("Close")]) }

        // Moments: shown first, over whatever list is under them.
        var moments: [MailHint] = []
        let isDraft: Bool = { if case .draft = m.screen { return true }; return false }()
        let isThread: Bool = { if case .thread = m.screen { return true }; return false }()
        let isTab: Bool = { if case .tab = m.screen { return true }; return false }()
        // The preview's pretend send (`-mlSending`) is shown as the toast shows it.
        if let hold = MailComposePreview.shared.hold ?? m.send.hold ?? m.hub.models.first(where: { $0.send.canUndo })?.send.hold,
           !hold.leaving, !isDraft {
            moments.append(.moment("u", "Undo send · \(max(1, Int(hold.remaining.rounded(.up)))) s"))
        }
        if let u = state.undo, isTab || isThread { moments.append(.moment("u", u.label)) }
        let stalled = isTab || isThread ? m.banners.first : nil
        if let stalled { moments += [.moment("⌘R", stalled.mail.signInEnded ? "Sign in again" : "Retry now"), .moment("esc", "Hide the banner")] }
        if searchRunning { moments.append(.moment(".", "Stop")) }

        // Two-key shortcuts and holding ⌘.
        if m.goPending { return MailHintSet(chip: "g …", hints: goKeys) }
        if m.zPending { return MailHintSet(chip: "z …", hints: zKeys) }
        if state.commandHeld, isTab || isThread {
            return MailHintSet(chip: "⌘", hints: isThread ? commandThread : commandList, right: .none)
        }

        var set = screenSet(m, thread: t, inText: inText)
        if stalled != nil { set.hints.removeAll { $0.keys == ["esc"] } }
        set.hints = moments + set.hints
        if inText, set.right == .both { set.right = .cmd }
        return set
    }

    static func screenSet(_ m: AppModel, thread t: MailHintThreadFlags?, inText: Bool) -> MailHintSet {
        let mail = m.mail
        if let f = find(m, inText: inText) { return f }
        switch m.screen {
        case .draft:
            if m.draftTextFocused {
                var hints = [H("⌘↩", "Send"), H("⌘⇧A", "Attach"), H("⌘Y", "Versions"), H("⌘O", "Drafts"),
                             H("⌘⇧B", "Bcc"), H("⌘⇧C", "Code block"), H("⌘S", "Save a version"), H("⌘N", "New draft"),
                             .esc("Leave the text")]
                if AppSettings.vimEditingOn { hints.insert(H("⌘E", "Vim"), at: 2) }
                if m.compose?.record.kind == .reply {
                    hints.insert(H("⌘⇧R", m.compose?.record.mode == "reply-all" ? "Reply" : "Reply all"), at: AppSettings.vimEditingOn ? 4 : 3)
                }
                return MailHintSet(hints: hints, right: .cmd)
            }
            let change = m.compose?.canChangeAccount == true && m.hub.senders.count > 1 ? [H("a", "Change account")] : []
            return MailHintSet(hints: [H("i", "Back to the text"), H("⌘↩", "Send")] + change + [H("⌘F /", "Search"), H("⌘⇧A", "Attach"), H("⌘Y", "Versions"),
                                       H("⌘O", "Drafts"), H("⌘⌫", "Delete"), .esc("Close · kept")])
        case .thread:
            let t = t ?? MailHintThreadFlags()
            if t.full {
                return MailHintSet(chip: "Whole message", hints: [H("j k", "Scroll"), H("⌃D ⌃U", "Half a page"), H("v", "Short view"),
                                                                  H("h", "Web page"), H("m", "Pictures"), H("i", "Load images"), .esc("Leave")])
            }
            if t.attachment {
                return MailHintSet(hints: [H("↩", "Open"), H("s", "Save to Downloads"), H("a", "Next attachment"), H("j k", "Messages"),
                                           H("r", "Reply"), H("e", "Archive"), .esc(m.threadBack)])
            }
            if t.pane {
                return MailHintSet(hints: [H("⌘J", "Type to the agent"), H("j k", "Messages"), H("r", "Reply"), H("⇧R", "Reply all"),
                                           H("e", "Archive"), H("o", "Open · close"), H("t", "Status"), .esc("Close the pane")])
            }
            if let l = m.link, let id = m.threadVM?.threadId {
                return MailHintSet(chip: "Linking", hints: [H("l", l.checked.contains(id) ? "Uncheck" : "Check"), H("j k", "Messages"), H("o", "Open · close"),
                                                            H("v", "Whole message"), H("⌘F /", "Search"), .esc("Back to linking")])
            }
            return MailHintSet(hints: [H("j k", "Messages"), H("r", "Reply"), H("⇧R", "Reply all"), H("⇧F", "Forward"), H("e", "Archive"),
                                       H("⌘J", "Agent"), H("o", "Open · close"), H("t", "Status"), H("d", "Defer"), H("L", "Track"),
                                       H("v", "Whole message"), H("⇧S", "Summarize"), .esc(m.threadBack)])
        case .tab(7):
            if inText { return MailHintSet(hints: [H("↩", "Send to the agent"), .esc("Leave the field")], right: .cmd) }
            return MailHintSet(hints: [H("j k", "Move"), H("↩", "Open its thread"), H("t", "Type in the terminal"),
                                       H("i", "Message the agent"), H("d", "Open its draft"), H("c", "New session"), H("s", "Stop"),
                                       H("x", "Delete")])
        case .tab(8):
            guard let found = m.results.current else {
                return MailHintSet(hints: [H("⌘F /", "Search"), H("1–9", "Tabs"), .esc("Back")])
            }
            var hints = [H("j k", "Move"), H("↩", "Open")]
            if found.place == .gmail { hints[1] = H("↩", "Open or download") }
            hints.append(H("x", "Select"))
            if !m.results.marked.isEmpty { hints.append(H("D", "Download")) }
            if found.several { hints.append(H("v", "One account")) } else if found.place == .gmail { hints.append(H("v", "Here · only in Gmail")) }
            if found.place == .mac { hints.append(H("⇧↩", "Search Gmail")) }
            if found.place == .gmail, mail.filters.set.gmailQuery != nil {
                hints.append(H("f", m.results.showsFiltered ? "Hide filtered-out mail" : "Show filtered-out mail"))
            }
            if m.results.history.count > 1 { hints.append(H("[ ]", "Older · newer search")) }
            return MailHintSet(hints: hints + [H("⌘F /", "Change the words"), .esc(m.results.marked.isEmpty ? "Back" : "Clear"),
                                               H("X", "Close the search")])
        case .tab(4):
            return MailHintSet(hints: [H("j k", "Move"), H("↩", "Open"), H("⌘↩", "Send"), H("⌘⌫", "Delete"), H("c", "New email")])
        case .tab(let n):
            if let l = m.link, m.groupView == nil {
                var hints = [H("j k", "Move"), H("l", "Check")]
                if l.waiting { hints.append(H("esc", m.linkInMail ? "Back to the list" : "Cancel")); return MailHintSet(chip: "Linking after the download", hints: hints) }
                hints += [H("↩", m.linkHint), H("o", "Look inside")]
                if m.linkInMail {
                    if m.linkResults.current?.place == .mac { hints.append(H("⇧↩", "Search Gmail")) }
                    return MailHintSet(chip: "Linking", hints: hints + [H("⌘F /", "Change the words"), .esc("Back to the list")])
                }
                return MailHintSet(chip: "Linking", hints: hints + [H("⌘F /", "Search"), H("1–9", "Other tabs"), .esc("Cancel")])
            }
            if m.groupView != nil {
                if let l = m.link {
                    return MailHintSet(chip: "Linking", hints: [H("j k", "Move"), H("↩", "Open"), H("l", l.checked.contains(m.groupView?.gid ?? "") ? "Uncheck" : "Check"),
                                                                .esc("Back to linking")])
                }
                return MailHintSet(hints: [H("j k", "Move"), H("↩", "Open"), H("e", "Archive"), H("L", "Track"), H("t", "Status"),
                                           H("d", "Defer"), H("l", "Edit links"), H("⇧S", "Rewrite title"), .esc("Back")])
            }
            if m.markedCount > 0, AppModel.mailbox(forTab: n) != nil {
                return MailHintSet(chip: "\(m.markedCount) selected",
                                   hints: [H("e", "Archive all"), H("⇧S", "Summarize each"), H("l", "Link into one topic"),
                                           H("x", "Select · unselect"), H("j k", "Move"), .esc("Clear")])
            }
            if m.hub.shown.allSatisfy(\.mail.rows.isEmpty) {
                return MailHintSet(hints: [H("c", "New email"), H("/", "Search"), H("⌘R", "Fetch now"), H("1–9", "Tabs")])
            }
            var hints: [MailHint]
            if n == 9 {
                hints = [H("j k", "Move"), H("↩", "Open"), H("v", m.finishedKind == .done ? "Show cancelled" : "Show done"), H("r", "Reply"),
                         H("c", "New email"), H("x", "Select"), H("/", "Search"), H("L", "Track"), H("t", "Status")]
            } else {
                hints = [H("j k", "Move"), H("↩", "Open"), H("e", "Archive"), H("r", "Reply"), H("c", "New email"), H("x", "Select"),
                         H("/", "Search"), H("L", "Track"), H("t", "Status"), H("d", "Defer"), H("⇧S", "Summarize")]
            }
            if m.hub.inAll { hints.append(H("⌘1–\(min(9, m.hub.models.count))", "One account")) }
            else if m.hub.several {
                hints += (m.hub.all.isPossible ? [H("⌘0", "All accounts")] : [])
                    + [H("⌘1–\(min(9, m.hub.models.count))", "Account"), H("⌘⇧F", "Search all accounts")]
            }
            if n == 6, m.hasFilteredMail {
                if let id = mail.selectedId, mail.filteredRow(id) != nil {
                    hints = [H("j k", "Move"), H("↩", "Download"), H("L", "Download and track"), H("E", "Gmail filter for the sender")]
                }
                hints.insert(H("f", m.showsFilteredMail ? "Hide filtered-out mail" : "Show filtered-out mail"), at: 2)
            }
            return MailHintSet(hints: hints)
        case .settings:
            return MailHintSet(hints: [])
        }
    }

    /// The panel of `⌘F` is open.
    static func find(_ m: AppModel, inText: Bool) -> MailHintSet? {
        let f = m.find
        guard f.isOpen else { return nil }
        if f.mode == .mail {
            guard f.focused else { return nil }
            var hints = [H("↩", "Search this Mac"), H("⇧↩", "Search Gmail")]
            if m.linkInMail { hints.append(H("tab", "Back to \(m.findPlaceName(true)), this page")) }
            else if m.findSwitches { hints.append(H("tab", f.back.map { "Back to \(backName($0)), this page" } ?? "Search in these results")) }
            return MailHintSet(chip: m.linkInMail ? "Linking" : nil, hints: hints + [.esc("Back")], right: .cmd)
        }
        if f.focused { return MailHintSet(hints: [H("↩", "Go to the match"), H("tab", "Search all mail"), .esc("Close the search")], right: .cmd) }
        guard f.entered, !(m.draftTextFocused || inText) else { return nil }
        var hints = [H("n", "Next match"), H("N", "Previous")]
        switch m.screen {
        case .thread: hints += [H("j k", "Messages"), m.link != nil ? H("l", "Check") : H("r", "Reply"), H("⌘F /", "Change the words"), .esc(f.home == .thread ? "Close the search" : m.threadBack)]
        case .draft: hints += [H("i", "Write at the match"), H("⌘F /", "Change the words"), .esc(m.findIsInside ? "Back to the list" : "Close the search")]
        default:
            if m.link != nil {
                return MailHintSet(chip: "Linking", hints: hints + [H("l", "Check"), H("↩", m.linkHint), H("⌘F /", "Change the words"), .esc("Close the search")])
            }
            hints += [H("j k", "Move"), H("↩", "Open"), H("e", "Archive"), H("⌘F /", "Change the words"), .esc(m.findIsInside ? "Back to the list" : "Close the search")]
        }
        return MailHintSet(hints: hints)
    }

    private static func backName(_ b: PageFind.Back) -> String {
        switch b.screen {
        case .thread: return "the thread"
        case .draft: return "your draft"
        case .tab(let n): return b.topic != nil ? "the topic" : MailTabs.titles[n - 1]
        case .settings: return "the page"
        }
    }

    // MARK: lists

    private static let lookPicker = MailHintSet(hints: [H("m", "Mail look"), H("t", "Terminal look"), H("l", "Light"), H("d", "Dark"),
                                                        H("a", "Automatic"), H("↩", "Continue")])
    private static let imagePreview = MailHintSet(hints: [H("+ -", "Zoom"), H("0", "Real size · fit"), H("[ ]", "Rotate"),
                                                          H("← →", "Pan"), H("s", "Save"), .esc("Close")])
    private static let agentPicker = MailHintSet(hints: [H("j k", "Move"), H("h l", "Column"), H("1", "Claude Code"), H("2", "Codex"),
                                                         H("3", "Antigravity"), H("↩", "Start"), .esc("Cancel")])
    private static let archiveAsk = MailHintSet(hints: [H("d", "Done"), H("c", "Cancelled"), .esc("Don't archive")])
    private static let statusPicker = MailHintSet(hints: [H("j k", "Move"), H("↩", "Set"), H("1–4 d c", "Pick"), H("a", "Auto"), .esc("Cancel")])
    private static let deferPicker = MailHintSet(hints: [H("1", "Tomorrow"), H("2", "In 2 days"), H("3", "Next Monday"), H("4", "In a week"),
                                                         H("c", "Type a date"), H("↩", "Defer"), .esc("Cancel")])
    /// The question before sending.
    static func send(_ c: AppModel.SendConfirm, _ m: AppModel) -> MailHintSet {
        if c.picking != nil { return accounts(m) }
        let f = m.sendFind.box, change = c.canChangeAccount && m.hub.senders.count > 1 ? [H("a", "Change account")] : []
        if f.isOpen {
            if f.focused { return MailHintSet(hints: [H("↩", "Go to the match"), .esc("Close the search"), H("⌘↩", "Send")], right: .cmd) }
            if f.entered {
                return MailHintSet(hints: [H("n", "Next match"), H("N", "Previous"), H("⌘F /", "Change the words"), .esc("Close the search"), H("⌘↩", "Send")])
            }
        }
        let track = H("⇧L", c.track ? "Don't track" : "Track")
        guard c.full else {
            return MailHintSet(hints: [H("⌘↩", "Send")] + change + [H("⌘F /", "Search in the email"), .esc("Cancel"), H("j k", "Scroll"), track])
        }
        return MailHintSet(hints: [H("⌘↩", "Send"), H("e", "Edit in the draft"), .esc("Don't send")] + change
                           + [H("⌘F /", "Search in the email"), H("j k", "Scroll"), H("⌃D ⌃U", "Half a page"), H("h", m.reviewAsSent ? "Show the text" : "Show as sent"),
                              H("s", "Swap signature"), H("y", "Versions"), track])
    }

    /// The accounts a new email can go out from.
    static func accounts(_ m: AppModel) -> MailHintSet {
        let n = min(9, m.hub.senders.count)
        return MailHintSet(hints: [H("j k", "Move"), H("↩", "Use this account"), H(n > 2 ? "1 … \(n)" : "1 2", "Pick"), .esc("Close the list")])
    }

    private static let draftList = MailHintSet(hints: [H("j k", "Move"), H("↩", "Load"), H("c", "New draft"), H("xx", "Delete"),
                                                       .esc("Back to the draft")])
    private static let vim = MailHintSet(chip: "Vim", note: "Every key goes to Vim",
                                         hints: [H(":w", "Save"), H(":wq", "Save and return"), H(":q!", "Discard and return")], right: .none)
    private static let agentPane = MailHintSet(chip: "Agent has the keys", note: "Every key goes to the agent",
                                               hints: [H("⌘J", "Back to the app", pin: true)], right: .cmd)

    private static func versions(_ v: VersionsState) -> MailHintSet {
        if v.confirmRollback != nil { return MailHintSet(note: "Any other key: no", hints: [H("y", "Roll back")], right: .none) }
        if v.readOnly { return MailHintSet(hints: [H("j k", "Older · newer"), .esc("Close")]) }
        return MailHintSet(hints: [H("j k", "Older · newer"), H("↩", "Roll back"), .esc("Close")])
    }

    private static func approval(choices: [String]) -> MailHintSet {
        var hints: [MailHint] = []
        if choices.contains("ALLOW_ONCE") { hints.append(H("↩", "Allow once")) }
        if choices.contains("ALLOW_TOOL_ALWAYS") { hints.append(H("a", "Always allow this tool")) }
        if choices.count > 2 { hints.append(H("1–\(min(choices.count, 9))", "Pick a choice")) }
        hints.append(.esc("Don't allow"))
        return MailHintSet(hints: hints)
    }

    /// The setup of a further account can wait.
    private static func later(_ m: AppModel, _ set: MailHintSet) -> MailHintSet {
        guard m.isAdding, let back = m.hub.before(m), let n = m.hub.models.firstIndex(where: { $0 === back }) else { return set }
        var set = set
        set.hints += (n < 9 ? [H("⌘\(n + 1)", back.accountTitle)] : []) + [.esc("Finish later")]
        return set
    }

    /// Without Chrome, `a` opens its download page.
    private static var setupAgent: MailHint { H("a", ChromeCheck.shared.installed ? "Setup agent" : "Get Chrome") }

    private static func signIn(_ setup: GoogleClientSetup, apiOff: Bool) -> MailHintSet {
        if setup.hasClient {
            return MailHintSet(hints: [H("↩", "Sign in with Google")] + (apiOff ? [H("o", "Turn on the Gmail API")] : [])
                               + [H("w", "Workspace"), H("p", "Personal Gmail"), H("h", "Guide")])
        }
        let shared = setup.kind == .workspace
        return MailHintSet(hints: [H("w", "Workspace"), H("p", "Personal Gmail"), H("i", shared ? "Import the client files" : "Import the client file"),
                                   H("o", shared ? "Cloud Console" : "Google’s page"),
                                   setupAgent, H("h", "Guide")])
    }

    private static func agentAccess(_ a: AgentAccess) -> MailHintSet {
        if a.signingIn { return MailHintSet(hints: [.esc("Cancel the sign-in")]) }
        if a.signedIn { return MailHintSet(hints: [H("↩", "Continue"), H("t", "Test again"), H("s", "Done"), H("h", "Guide")]) }
        if a.hasClient {
            return MailHintSet(hints: [H("↩", "Sign in for agents"), H("t", "Test"), H("s", "Skip"), H("h", "Guide"), .esc("Leave this step")])
        }
        return MailHintSet(hints: [H("i", "Import the client"), H("o", a.clientKind == .workspace ? "Cloud Console" : "Google’s page"), setupAgent, H("s", "Skip"), H("h", "Guide"),
                                   .esc("Leave this step")])
    }

    private static let goKeys = [H("i", "Inbox"), H("m", "Tracked"), H("w", "Waiting"), H("d", "Drafts"), H("t", "Sent"), H("a", "All"),
                                 H("s", "Sessions"), H("/", "Search"), H("f", "Finished"), H("g", "First row")]
    private static let zKeys = [H("z", "Row to the middle"), H("t", "Row to the top"), H("b", "Row to the bottom")]
    private static let commandList = [H("⌘K", "Commands"), H("⌘R", "Fetch now"), H("⌃⌘S", "Topic list"), H("⌘,", "Settings"),
                                      H("⌥⌘M", "Open from anywhere")]
    private static let commandThread = [H("⌘J", "Agent"), H("⌘K", "Commands"), H("⌘R", "Fetch now"), H("⌃⌘S", "Topic list"),
                                        H("⌘,", "Settings")]
}

// MARK: state the bar keeps

/// What the bar needs that the model doesn't publish: where the keyboard is, the undo moment, ⌘ held, the key just
/// pressed. Fed by the app's key and mouse monitors (MossMailApp); idle unless the bar is on screen.
@MainActor
final class MailHintState: ObservableObject {
    static let shared = MailHintState()

    enum Focus: Equatable { case none, text, pane }
    struct Undo: Equatable {
        var label: String
        /// The key count when it was made: the next key ends it.
        var serial: Int
    }

    @Published private(set) var focus: Focus = .none
    @Published private(set) var undo: Undo?
    @Published private(set) var commandHeld = false
    /// The bar's row on screen, for a pressed key's cap.
    weak var row: MailHintBarView?

    private var active = false
    private var serial = 0
    private var flagsMonitor: Any?
    private var resignObserver: NSObjectProtocol?
    private var holdWork: DispatchWorkItem?
    /// The modifiers held as of the last modifier change.
    private var lastFlags: NSEvent.ModifierFlags = []
    private var focusWork: DispatchWorkItem?

    func start() {
        guard !active else { return }
        active = true
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] e in
            self?.flagsChanged(e)
            return e
        }
        resignObserver = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil,
                                                                queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.endHold() }
        }
        refreshFocusSoon()
    }

    func stop() {
        guard active else { return }
        active = false
        if let flagsMonitor { NSEvent.removeMonitor(flagsMonitor) }
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        flagsMonitor = nil
        resignObserver = nil
        endHold()
        undo = nil
    }

    /// Before the app handles a key in the main window.
    func willHandle(_ e: NSEvent) {
        guard active else { return }
        serial += 1
        endHold()
    }

    /// After it: an undo moment from an earlier key ends, the key's cap presses down, the keyboard may have moved.
    func didHandle(_ e: NSEvent) {
        guard active else { return }
        if let u = undo, u.serial != serial { undo = nil }
        row?.flash(Self.caps(for: e))
        refreshFocusSoon()
    }

    /// A click in the main window: it ends an undo moment (the click that archived comes after its mouse down) and
    /// may move the keyboard.
    func noteMouse(_ e: NSEvent) {
        guard active else { return }
        if e.type == .leftMouseDown, undo != nil { undo = nil }
        if e.type == .leftMouseUp { refreshFocusSoon() }
    }

    /// An archive or untrack that `u` can take back.
    func noteUndoable(archived count: Int?) {
        guard active else { return }
        let label = count.map { $0 > 1 ? "Bring them back" : "Undo archive" } ?? "Undo untrack"
        undo = Undo(label: label, serial: serial)
    }

    func clearUndo() { if undo != nil { undo = nil } }

    /// Where the keyboard is, read again a moment after the last key or click (a field takes the keys on SwiftUI's
    /// next update). One read per pause: a held key doesn't read it on every repeat.
    func refreshFocusSoon() {
        guard active else { return }
        focusWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.refreshFocus() }
        focusWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: work)
    }

    private func refreshFocus() {
        guard active, let w = NSApp.windows.first(where: { $0.identifier?.rawValue == "main" }) else { return }
        let r = w.firstResponder
        let f: Focus = r is AgentTerminalView ? .pane : ((r as? NSTextView)?.isEditable == true ? .text : .none)
        if f != focus { focus = f }
    }

    /// ⌘ alone held for half a second lists the ⌘ keys; any other key or modifier, or letting go, brings the hints
    /// back.
    private func flagsChanged(_ e: NSEvent) {
        guard (e.window ?? NSApp.keyWindow)?.identifier?.rawValue == "main" else { return }
        let f = e.modifierFlags.intersection([.command, .option, .control, .shift])
        endHold()
        lastFlags = f
        guard f == .command else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.lastFlags == .command else { return }
            self.commandHeld = true
        }
        holdWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    private func endHold() {
        holdWork?.cancel()
        holdWork = nil
        if commandHeld { commandHeld = false }
    }

    /// The caps an event can match, as the bar writes them: "e", "⇧S" and "S", "⌘R", "⌘⇧A", "↩", "esc".
    static func caps(for e: NSEvent) -> [String] {
        let f = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let named: String? = switch e.keyCode {
        case 36, 76: "↩"
        case 53: "esc"
        case 48: "⇥"
        case 51: "⌫"
        case 123: "←"
        case 124: "→"
        case 125: "↓"
        case 126: "↑"
        default: nil
        }
        var mods = ""
        if f.contains(.control) { mods += "⌃" }
        if f.contains(.option) { mods += "⌥" }
        if f.contains(.command) { mods += "⌘" }
        let base: String
        if let named { base = named } else {
            guard let c = e.charactersIgnoringModifiers, !c.isEmpty else { return [] }
            base = c.count == 1 && c.first!.isLetter && (!mods.isEmpty || f.contains(.shift)) ? c.uppercased() : c
        }
        guard f.contains(.shift) else { return [mods + base] }
        return [mods + "⇧" + base, mods + base]
    }
}

// MARK: views

/// The bar. It reads the model; the open thread's flags and a running search come from small readers, so a j/k in
/// the thread or the results reads them again, and the row below changes only when its hints do.
struct MailHintBar: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var hub: AccountHub
    @ObservedObject private var state = MailHintState.shared
    @ObservedObject private var flow = MailSetupFlow.shared
    @ObservedObject private var preview = MailComposePreview.shared

    private var inSetup: Bool {
        switch model.mail.accountState {
        case .signedOut, .failed: true
        default: model.agentStep
        }
    }

    var body: some View {
        Group {
            if let m = hub.asking {
                MailHintSendReader(model: m, find: m.sendFind.box)
            } else if model.confirm != nil {
                MailHintSendReader(model: model, find: model.sendFind.box)
            } else if inSetup {
                MailHintSetupReader(setup: model.mail.clientSetup)
            } else if case .draft = model.screen, let c = model.compose {
                MailHintDraftReader(compose: c, find: model.find)
            } else if case .thread = model.screen, let vm = model.threadVM {
                MailHintThreadReader(vm: vm, find: model.find)
            } else if case .tab(8) = model.screen {
                MailHintSearchReader(find: model.find, results: model.results)
            } else if case .tab(6) = model.screen, model.showsFilteredMail {
                MailHintFilteredReader(selection: model.mail.selection)
            } else if model.link != nil {
                MailHintLinkReader(find: model.find, results: model.linkResults)
            } else {
                MailHintFindReader(find: model.find)
            }
        }
        .onAppear { state.start() }
        .onDisappear { state.stop() }
        .onChange(of: model.screen) { _, _ in state.refreshFocusSoon() }
        .onChange(of: model.draftTextFocused) { _, _ in state.refreshFocusSoon() }
    }
}

/// The setup's steps: the kind of account, its client file and Chrome change them.
private struct MailHintSetupReader: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var state = MailHintState.shared
    @ObservedObject private var chrome = ChromeCheck.shared
    @ObservedObject var setup: GoogleClientSetup

    var body: some View { MailHintRow(set: MailHints.make(model, state: state)) }
}

private struct MailHintThreadReader: View {
    @EnvironmentObject private var all: AllAccounts
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var state = MailHintState.shared
    @ObservedObject var vm: ThreadViewModel
    @ObservedObject var find: PageFind

    var body: some View {
        let flags = MailHintThreadFlags(full: vm.full, attachment: vm.attachment != nil,
                                        pane: vm.showPane && model.mail.sessions.session(for: vm.threadId) != nil)
        MailHintRow(set: MailHints.make(model, state: state, thread: flags))
    }
}

private struct MailHintSearchReader: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var state = MailHintState.shared
    @ObservedObject var find: PageFind
    @ObservedObject var results: MailResults

    var body: some View {
        MailHintRow(set: MailHints.make(model, state: state, searchRunning: results.current?.running == true))
    }
}

private struct MailHintLinkReader: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var state = MailHintState.shared
    @ObservedObject var find: PageFind
    @ObservedObject var results: MailResults

    var body: some View {
        MailHintRow(set: MailHints.make(model, state: state, searchRunning: model.linkInMail && results.current?.running == true))
    }
}

/// The hints of a list, a topic or a draft; a search on the page changes them.
private struct MailHintFindReader: View {
    /// Marks and banners of the other accounts in All Accounts.
    @EnvironmentObject private var all: AllAccounts
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var state = MailHintState.shared
    @ObservedObject var find: PageFind

    var body: some View { MailHintRow(set: MailHints.make(model, state: state)) }
}

private struct MailHintSendReader: View {
    @ObservedObject private var state = MailHintState.shared
    @ObservedObject var model: AppModel
    @ObservedObject var find: PageFind

    var body: some View { MailHintRow(set: MailHints.make(model, state: state)) }
}

private struct MailHintDraftReader: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var state = MailHintState.shared
    @ObservedObject var compose: ComposeModel
    @ObservedObject var find: PageFind

    var body: some View { MailHintRow(set: MailHints.make(model, state: state)) }
}

/// All Mail with the filtered-out mail showing: the row under the cursor decides the hints, so a move reads them again.
private struct MailHintFilteredReader: View {
    @EnvironmentObject private var all: AllAccounts
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var state = MailHintState.shared
    @ObservedObject var selection: ListSelection

    var body: some View { MailHintRow(set: MailHints.make(model, state: state)) }
}

/// The row, drawn by AppKit (MailHintBarView).
private struct MailHintRow: NSViewRepresentable {
    let set: MailHintSet?

    func makeNSView(context: Context) -> MailHintBarView {
        let v = MailHintBarView()
        MailHintState.shared.row = v
        return v
    }

    func updateNSView(_ v: MailHintBarView, context: Context) {
        v.hintSet = set
        MailHintState.shared.row = v
    }
}

/// One bar's hints, fitted to the width: later hints drop first when it is narrow; pinned ones (the way out, moments)
/// always stay; ⌘K and ? sit at the right end. Drawn by AppKit, not SwiftUI: a SwiftUI row was drawn again with every
/// update of the window around it, though nothing in it changed (each j in a list drew its caps again, about 8% more
/// main-thread work per move). This view draws when its hints, its width or the appearance change, and a pressed key
/// redraws only its own cap.
final class MailHintBarView: NSView {
    var hintSet: MailHintSet? {
        didSet {
            guard hintSet != oldValue else { return }
            pressed = nil
            build()
        }
    }

    private enum Role { case normal, pinned, trailing }
    private enum Kind { case chip(String), note(String), hint(MailHint), divider }
    private struct Piece {
        var kind: Kind
        var role: Role
        var width: CGFloat
        var x: CGFloat = 0
        var shown = false
    }

    private static let height: CGFloat = 30
    private static let inset: CGFloat = 14
    private static let spacing: CGFloat = 16
    private static let capFont = NSFont.systemFont(ofSize: 11, weight: .semibold)
    private static let labelFont = NSFont.systemFont(ofSize: 12, weight: .medium)
    private static let accentFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
    private static let noteFont = NSFont.systemFont(ofSize: 12)

    private var pieces: [Piece] = []
    /// Each shown cap's frame, for a press (the first, if a key is on the bar twice).
    private var capRects: [String: NSRect] = [:]
    private var pressed: String?
    private var pressWork: DispatchWorkItem?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        // AppKit no longer clips a view's drawing to its bounds; a window snapshot (cacheDisplay) passes a dirty rect
        // the size of the window, and the background would cover everything above the bar.
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    override func setFrameSize(_ size: NSSize) {
        let changed = size.width != frame.width
        super.setFrameSize(size)
        if changed { place() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// The key's cap goes down for 150 ms, if it is on the bar.
    func flash(_ candidates: [String]) {
        guard let key = candidates.first(where: { capRects[$0] != nil }), let rect = capRects[key] else { return }
        if let p = pressed, p != key, let r = capRects[p] { redraw(r) }
        pressed = key
        redraw(rect)
        pressWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let p = self.pressed else { return }
            self.pressed = nil
            if let r = self.capRects[p] { self.redraw(r) }
        }
        pressWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    // MARK: measuring and fitting

    private func build() {
        var list: [Piece] = []
        if let set = hintSet {
            if let chip = set.chip {
                list.append(Piece(kind: .chip(chip), role: .pinned, width: ceil(Self.size(chip, Self.capFont).width) + 18))
            }
            if let note = set.note {
                list.append(Piece(kind: .note(note), role: .pinned, width: ceil(Self.size(note, Self.noteFont).width)))
            }
            for h in set.hints { list.append(Piece(kind: .hint(h), role: h.pin ? .pinned : .normal, width: Self.hintWidth(h))) }
            if let right = MailHintSet.rightHints[set.right], !right.isEmpty {
                list.append(Piece(kind: .divider, role: .trailing, width: 1))
                for h in right { list.append(Piece(kind: .hint(h), role: .trailing, width: Self.hintWidth(h))) }
            }
        }
        pieces = list
        place()
        setAccessibilityValue(hintSet?.hints.map { $0.keys.joined(separator: " ") + " " + $0.label }.joined(separator: ", "))
    }

    /// Which pieces fit and where: pinned ones always, the others in order until one doesn't fit; the trailing ones
    /// from the right end.
    private func place() {
        let gap = Self.spacing
        let room = bounds.width - 2 * Self.inset - pieces.filter { $0.role == .trailing }.reduce(0) { $0 + $1.width + gap }
        var used = pieces.filter { $0.role == .pinned }.reduce(0) { $0 + $1.width + gap }
        var full = false
        var x = Self.inset
        for i in pieces.indices where pieces[i].role != .trailing {
            if pieces[i].role == .normal {
                let w = pieces[i].width + gap
                if !full, used + w <= room + gap { used += w } else { full = true; pieces[i].shown = false; continue }
            }
            pieces[i].shown = true
            pieces[i].x = x
            x += pieces[i].width + gap
        }
        var right = bounds.width - Self.inset
        for i in pieces.indices.reversed() where pieces[i].role == .trailing {
            pieces[i].shown = true
            pieces[i].x = right - pieces[i].width
            right -= pieces[i].width + gap
        }
        capRects = [:]
        for p in pieces where p.shown {
            guard case .hint(let h) = p.kind else { continue }
            var cx = p.x
            for k in h.keys {
                let r = Self.capRect(k, x: cx)
                if capRects[k] == nil { capRects[k] = r }
                cx += r.width + 3
            }
        }
        needsDisplay = true
    }

    private static func size(_ s: String, _ font: NSFont) -> NSSize { (s as NSString).size(withAttributes: [.font: font]) }

    private static func capRect(_ key: String, x: CGFloat) -> NSRect {
        NSRect(x: x, y: (height - 19) / 2, width: max(20, ceil(size(key, capFont).width) + 12), height: 19)
    }

    private static func hintWidth(_ h: MailHint) -> CGFloat {
        let caps = h.keys.reduce(0) { $0 + capRect($1, x: 0).width } + 3 * CGFloat(max(0, h.keys.count - 1))
        return caps + 6 + ceil(size(h.label, h.accent ? accentFont : labelFont).width)
    }

    // MARK: drawing

    private func redraw(_ cap: NSRect) { setNeedsDisplay(cap.insetBy(dx: -1, dy: -2)) }

    override func draw(_ dirty: NSRect) {
        NSColor(MS.titleBg).setFill()
        dirty.intersection(bounds).fill()
        NSColor(MS.line).setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
        for p in pieces where p.shown && p.x <= dirty.maxX && p.x + p.width >= dirty.minX {
            switch p.kind {
            case .chip(let s):
                let h = Self.size(s, Self.capFont).height + 4
                let r = NSRect(x: p.x, y: (Self.height - h) / 2, width: p.width, height: h)
                NSColor(MS.selBg).setFill()
                NSBezierPath(roundedRect: r, xRadius: h / 2, yRadius: h / 2).fill()
                Self.draw(s, Self.capFont, NSColor(MS.accent), x: p.x + 9)
            case .note(let s):
                Self.draw(s, Self.noteFont, NSColor(MS.faint), x: p.x)
            case .divider:
                NSColor(MS.line2).setFill()
                NSRect(x: p.x, y: (Self.height - 14) / 2, width: 1, height: 14).fill()
            case .hint(let h):
                var x = p.x
                for k in h.keys {
                    let r = Self.capRect(k, x: x)
                    let down = pressed == k && capRects[k] == r
                    Self.drawCap(k, in: r, lit: h.accent || down, down: down)
                    x += r.width + 3
                }
                Self.draw(h.label, h.accent ? Self.accentFont : Self.labelFont, NSColor(h.accent ? MS.accent : MS.muted), x: x + 3)
            }
        }
    }

    /// As Kbd draws a cap; pressed: lit, a pixel lower, without the bottom edge.
    private static func drawCap(_ key: String, in rest: NSRect, lit: Bool, down: Bool) {
        let r = down ? rest.offsetBy(dx: 0, dy: 1) : rest
        NSColor(lit ? MS.selBg : MS.bg).setFill()
        NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5).fill()
        let edge = NSColor(lit ? MS.selLine : MS.line2)
        edge.setStroke()
        let border = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 4.5, yRadius: 4.5)
        border.lineWidth = 1
        border.stroke()
        if !down {
            edge.setFill()
            NSBezierPath(roundedRect: NSRect(x: r.minX + 2, y: r.maxY - 1, width: r.width - 4, height: 1), xRadius: 0.5, yRadius: 0.5).fill()
        }
        let s = size(key, capFont)
        (key as NSString).draw(at: NSPoint(x: r.midX - s.width / 2, y: r.midY - s.height / 2),
                               withAttributes: [.font: capFont, .foregroundColor: NSColor(lit ? MS.accent : MS.ink3)])
    }

    private static func draw(_ s: String, _ font: NSFont, _ color: NSColor, x: CGFloat) {
        let h = size(s, font).height
        (s as NSString).draw(at: NSPoint(x: x, y: (height - h) / 2), withAttributes: [.font: font, .foregroundColor: color])
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityLabel() -> String? { "Keys" }
}
