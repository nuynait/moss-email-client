import AppKit
import MossMailCore
import SwiftUI

// The open thread in the Mail look (DESIGN.md §41): the actions on top (they stay while the messages scroll), the
// subject, a card with the status, the agent's summary and the agent session, then the messages as cards, oldest
// first, one open at a time. Long threads fold their middle messages into one "N earlier messages" row. Every key of
// the thread (AppModel.handleThread) has a button or a menu item here, with the key in its tooltip.

/// The thread's frame: the actions on top, the messages under them, the agent session beside them. It stays when a
/// move shows another thread and only its messages are made new (`MailThreadMessages`, `.id` per thread): updating
/// the action row costs little, making it again cost a tenth of a move (DESIGN.md §23.8).
struct MailThreadPane: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController
    @ObservedObject var vm: ThreadViewModel
    @State private var draft: DraftRecord?
    @State private var pointerInside = false

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                // It stays on top while the messages scroll (they scroll under nothing: the row is outside them).
                Group { if model.link != nil { MailLinkActions(id: vm.threadId) } else { MailThreadActions(vm: vm, draft: draft) } }
                    .padding(.horizontal, 32).frame(maxWidth: 980).frame(maxWidth: .infinity)
                MailThreadMessages(vm: vm, draft: draft).id(vm.threadId)
                    // Text is selectable while the thread has the keys or the pointer is over it (§23.8).
                    .environment(\.mailSelectable, model.threadVM === vm || pointerInside)
            }
            .onHover { pointerInside = $0 }
            #if DEBUG
            .onReceive(UIScript.pointer) { pointerInside = $0 }
            #endif
            if vm.showPane, let s = mail.sessions.session(for: vm.threadId) {
                Rectangle().fill(MS.line).frame(width: 1)
                MailThreadSessionPane(session: s, sessions: mail.sessions, close: { model.leavingPane { vm.showPane = false } }, delete: {
                    vm.showPane = false
                    mail.sessions.delete(s)
                    mail.notice = "agent session deleted · its history is gone · the summary stays"
                })
                .frame(width: 480)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(MS.spring, value: vm.showPane)
        .onAppear { loadDraft(); notePane() }
        .onChange(of: vm.threadId) { old, _ in
            model.look.noteSidePane("thread:\(old)", width: nil)
            loadDraft()
            notePane()
        }
        .onChange(of: paneShown) { _, _ in notePane() }
        .onDisappear { model.look.noteSidePane("thread:\(vm.threadId)", width: nil) }
        // Its draft coming, going (sent, deleted), changing or being sent.
        .onChange(of: model.draftList.filter { $0.threadId == vm.threadId }.map { "\($0.draftId)|\($0.rev)|\($0.status)" }) { _, _ in
            loadDraft()
        }
    }

    private var paneShown: Bool { vm.showPane && mail.sessions.session(for: vm.threadId) != nil }

    private func notePane() { model.look.noteSidePane("thread:\(vm.threadId)", width: paneShown ? 481 : nil) }

    /// The thread's newest draft, from the list the app keeps current (`reloadDrafts`), not from disk: this runs
    /// for every thread shown beside the list, and reading every draft file each time cost a disk scan per move.
    private func loadDraft() {
        draft = model.draftList.filter { $0.threadId == vm.threadId }.max { $0.recency < $1.recency }
    }
}

/// One thread's messages: the subject, the status card, the messages as cards, the draft. Made new for each thread.
struct MailThreadMessages: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController
    @ObservedObject var vm: ThreadViewModel
    let draft: DraftRecord?
    @StateObject private var tail = ScrollTail()
    /// Long threads show the first message and the last three until this is set (or the cursor goes inside).
    @State private var showAll = UserDefaults.standard.bool(forKey: "mlShowAll")

    var body: some View { messages }

    private static let top = "top"

    /// Messages folded into the "earlier messages" row.
    private var folded: Range<Int>? {
        let n = vm.messages.count
        guard n > 6, !showAll else { return nil }
        return 1..<(n - 3)
    }

    private var messages: some View {
        let me = mail.account?.email ?? ""
        let fold = folded
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 14) {
                        MailThreadHeader(vm: vm, find: vm.find)
                        MailThreadCard(vm: vm, find: vm.find)
                    }
                    .id(Self.top)
                    .padding(.bottom, 16)
                    ForEach(Array(vm.messages.enumerated()), id: \.element.id) { i, m in
                        if let fold, fold.contains(i) {
                            if i == fold.lowerBound { foldRow(fold.count).padding(.bottom, 6) }
                        } else {
                            MailMessageCard(vm: vm, find: vm.find, index: i, message: m, me: me,
                                            ai: MessageAI(model.summaries, thread: vm.threadId, message: m.id), mail: mail)
                                .id(m.id)
                                .padding(.bottom, 6)
                        }
                    }
                    if let draft { draftCard(draft).padding(.top, 4) }
                    ScrollTailSpacer(tail: tail)
                }
                .padding(.horizontal, 32).padding(.bottom, 24)
                .frame(maxWidth: 980)
                .frame(maxWidth: .infinity)
                // Outside the lazy rows, so it is always there: j/k in the whole message and ⌃D/⌃U scroll through it.
                .background(ScrollFinder(driver: vm.scroller))
                .animation(MS.spring, value: vm.open)
                .animation(MS.spring, value: showAll)
            }
            .onReceive(vm.find.$jump.dropFirst()) { j in
                // A message that isn't drawn yet comes first; the match in it then brings itself into view (FindAnchor).
                DispatchQueue.main.async {
                    guard let p = vm.find.place else { return }
                    if let i = vm.messages.firstIndex(where: { $0.id == p.message }), folded?.contains(i) == true { showAll = true }
                    DispatchQueue.main.async { if vm.find.arrived < j { proxy.scrollTo(p.message ?? Self.top, anchor: .top) } }
                }
            }
            .onChange(of: vm.selected) { _, i in
                if vm.find.jumping { return }
                if let fold, fold.contains(i) { withAnimation(MS.spring) { showAll = true } }
                guard vm.messages.indices.contains(i) else { return }
                let id = vm.messages[i].id
                DispatchQueue.main.async { withAnimation(MS.quick) { proxy.scrollTo(id) } }
            }
            .onAppear {
                if let fold, fold.contains(vm.selected) || vm.open.map(fold.contains) == true { showAll = true }
            }
            .vimScroll(tail, proxy: proxy, command: model.scrollCommand) {
                vm.messages.indices.contains(vm.selected) ? vm.messages[vm.selected].id : nil
            }
        }
    }

    /// "4 earlier messages" between the first message and the last three of a long thread.
    private func foldRow(_ n: Int) -> some View {
        Button { withAnimation(MS.spring) { showAll = true } } label: {
            HStack(spacing: 10) {
                Rectangle().fill(MS.line).frame(height: 1)
                HStack(spacing: 6) {
                    Image(systemName: "chevron.up.chevron.down").font(MS.font(10, .bold))
                    Text("\(n) earlier message\(n == 1 ? "" : "s")")
                }
                .font(MS.font(12, .medium)).foregroundStyle(MS.ink3)
                .padding(.horizontal, 12).frame(height: 26)
                .background(Capsule().fill(MS.subtle))
                .overlay(Capsule().strokeBorder(MS.line, lineWidth: 1))
                .fixedSize()
                Rectangle().fill(MS.line).frame(height: 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Show every message of the thread (j / k go through them too)")
        .padding(.vertical, 4)
    }

    /// The topic's draft at the end of the thread: who wrote it, and a button that opens it. During the send's
    /// 10-second hold it says Sending and offers Undo; once sent the draft is gone and so is the card.
    private func draftCard(_ d: DraftRecord) -> some View {
        let sending = d.status == .sending && model.send.hold?.draftId == d.draftId
        return HStack(spacing: 10) {
            MTag(text: sending ? "Sending" : "Draft", fg: MS.accent, bg: MS.bg)
            Text(sending ? "\(d.modeLabel.capitalizedFirst) · going out in a few seconds" : draftLine(d))
                .foregroundStyle(MS.ink2).lineLimit(1)
            Spacer(minLength: 8)
            if sending {
                MButton("Undo", icon: "arrow.uturn.backward", help: "Don't send · back to the draft (u)") { model.send.cancel() }
            } else {
                MButton("Open Draft", icon: "square.and.pencil", help: "Open this topic's draft (⇧D)") { model.openDraft(d.draftId) }
            }
        }
        .font(MS.body)
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(MS.selBg))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(MS.selLine, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
    }

    private func draftLine(_ d: DraftRecord) -> String {
        let who = d.createdBy == "user" ? "you" : d.createdBy.capitalizedFirst
        var parts = [d.modeLabel.capitalizedFirst, "by " + who, "edited " + Format.ago(d.updatedAt)]
        if !d.attachments.isEmpty { parts.append("\(d.attachments.count) attachment\(d.attachments.count == 1 ? "" : "s")") }
        return parts.joined(separator: " · ")
    }
}

// MARK: actions

/// The row of actions over the thread (MailThreadPane keeps it while the messages scroll and threads change).
struct MailThreadActions: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController
    @EnvironmentObject private var look: LookPrefs
    @ObservedObject var vm: ThreadViewModel
    let draft: DraftRecord?

    var body: some View {
        let id = vm.threadId
        let tracked = vm.thread.map { mail.isTracked(labels: $0.labelIds) } ?? false
        let st = tracked ? model.tracking.state(id) : nil
        let session = mail.sessions.session(for: id)
        HStack(spacing: 6) {
            if showsBack {
                MButton(MailTabs.titles[max(0, min(MailTabs.titles.count - 1, vm.returnTab - 1))], icon: "chevron.left",
                        help: vm.returnTab == 8 ? "Back to the results (esc)" : "Back to the list (esc)") { model.closeThread() }
                Rectangle().fill(MS.line2).frame(width: 1, height: 18).padding(.horizontal, 2)
            }
            MButton("Archive", icon: "archivebox", help: tracked && !(st?.status.isFinished ?? true)
                    ? "Archive: asks Done or Cancelled first (e)" : "Archive (e)") {
                model.archiveTracked(id)
                model.closeThread()
            }
            MButton(tracked ? "Untrack" : "Track", icon: tracked ? "bookmark.slash" : "bookmark",
                    help: tracked ? "Stop tracking this topic (L)" : "Track this topic: the app watches for replies (L)") {
                model.toggleTracked(id)
                refreshSoon()
            }
            if let st {
                MTMenuButton(title: "Status", icon: "flag", help: "Change the status (t)") { close in
                    MailThreadStatusMenu(id: id, state: st, close: close) { refreshSoon() }
                }
                .mailAnchor("status")
                if !st.status.isFinished {
                    MTMenuButton(title: "Defer", icon: "clock", help: "Keep waiting for a reply until a date (d)") { close in
                        MailThreadDeferMenu(id: id, close: close)
                    }
                    .mailAnchor("defer")
                }
            }
            MButton("Ask Agent", icon: "sparkles", kind: vm.showPane ? .soft : .normal,
                    help: session == nil ? "Start this topic's agent: it writes the summary first (⌘J)"
                        : (vm.showPane ? "Close the agent session (esc)" : "Open the agent session beside the thread (⌘J)")) {
                if session == nil { model.askAgent(vm) } else { model.leavingPane { vm.showPane.toggle() } }
            }
            MTMenuButton(title: "", icon: "ellipsis", help: "More actions", chevron: false) { close in
                moreMenu(close: close, session: session)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MS.bg)
    }

    private var showsBack: Bool { !look.showList || model.cameFromGlobal(vm.threadId) || AppModel.mailbox(forTab: vm.returnTab) == nil }

    private func refreshSoon() {
        Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            vm.load(from: mail)
        }
    }

    @ViewBuilder private func moreMenu(close: @escaping () -> Void, session: AgentSessionRecord?) -> some View {
        let html = vm.openMessage?.htmlBody != nil
        MTMenuItem(title: "Summarize This Message", icon: "sparkle", key: "⇧S") { close(); model.summarizeMessage(vm) }
        MTMenuItem(title: "Summarize the Topic Again", icon: "arrow.clockwise") { close(); model.summarize(vm.threadId) }
        MTMenuDivider()
        MTMenuItem(title: "Show Whole Message", icon: "text.alignleft", key: "v", checked: vm.full) {
            close()
            if vm.open == nil { vm.openSelected() }
            vm.showHTML = false
            vm.full.toggle()
        }
        MTMenuItem(title: "Show Images", icon: "photo", key: "m", checked: vm.inlineImages) {
            close()
            vm.inlineImages.toggle()
            if vm.inlineImages { vm.showHTML = false }
            mail.notice = vm.inlineImages ? "pictures shown in the text" : "pictures hidden"
        }
        if html {
            MTMenuItem(title: "Web Page View", icon: "safari", key: "h", checked: vm.showHTML) {
                close()
                vm.showHTML.toggle()
                vm.full = false
            }
        }
        if vm.showHTML || vm.inlineImages {
            MTMenuItem(title: "Load Remote Images", icon: "icloud.and.arrow.down", key: "i", checked: vm.remoteImages) {
                close()
                vm.remoteImages = true
            }
        }
        MTMenuDivider()
        if let draft {
            MTMenuItem(title: "Open Draft", icon: "square.and.pencil", key: "⇧D") { close(); model.openDraft(draft.draftId) }
        }
        MTMenuItem(title: "New Email", icon: "square.and.pencil", key: "c") { close(); model.composeNew() }
        MTMenuItem(title: "Mark as Unread", icon: "envelope.badge", key: "⇧U") {
            close()
            mail.setUnread(true, vm.threadId)
            model.closeThread()
        }
        MTMenuItem(title: "Link Related Topics…", icon: "link") {
            close()
            let id = vm.threadId
            model.closeThread()
            model.startLink(id)
        }
        MTMenuItem(title: "Make a Gmail Filter for This Sender…", icon: "line.3.horizontal.decrease.circle", key: "⇧E") { close(); model.filterSender() }
        MTMenuItem(title: "Undo", icon: "arrow.uturn.backward", key: "u") { close(); mail.undo() }
        if let session {
            MTMenuDivider()
            MTMenuItem(title: vm.showPane ? "Close Agent Session" : "Open Agent Session", icon: "sparkles", key: "⌘J") {
                close()
                model.leavingPane { vm.showPane.toggle() }
            }
            MTMenuItem(title: "Delete Agent Session…", icon: "trash", key: "⇧X ⇧X", tint: MS.danger) {
                close()
                vm.showPane = true
                mail.notice = "delete the session with the trash button in its pane (\(session.agent.title))"
            }
        }
    }
}

// MARK: header

/// The subject, the topic it belongs to, and its status, people and labels.
struct MailThreadHeader: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController
    @ObservedObject var vm: ThreadViewModel
    @ObservedObject var find: ThreadFind

    var body: some View {
        let t = vm.thread
        let tracked = t.map { mail.isTracked(labels: $0.labelIds) } ?? false
        VStack(alignment: .leading, spacing: 9) {
            if let g = model.groups.group(of: vm.threadId) {
                Button {
                    model.closeThread()
                    model.openGroup(g.id)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "link").font(MS.font(10, .bold))
                        Text("LINKED TOPIC · \(g.threadIds.count) THREADS").kerning(0.4)
                        if let title = g.title { Text("· " + title).lineLimit(1) }
                        Image(systemName: "chevron.right").font(MS.font(9, .bold))
                    }
                    .font(MS.font(11, .bold)).foregroundStyle(MS.accent)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Open the linked topic: its summary and all its threads")
            }
            MarkedText(t?.subject.isEmpty == false ? t!.subject : "(no subject)", find.marks(.subject))
                .font(MS.headline).kerning(-0.3).foregroundStyle(MS.ink)
                .lineSpacing(2).mailSelectable()
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                if mail.pendingIds.contains(vm.threadId) {
                    Chip(text: "Waiting for Gmail", fg: MS.muted, icon: "arrow.triangle.2.circlepath")
                }
                if tracked, let st = model.tracking.state(vm.threadId) {
                    StatusChip(status: st.status)
                    Chip(text: "Tracked", fg: MS.warn, bg: MS.warnBg)
                } else if tracked {
                    Chip(text: "Tracked", fg: MS.warn, bg: MS.warnBg)
                }
                Text(people).foregroundStyle(MS.muted).lineLimit(1)
                Text("· \(vm.messages.count) message\(vm.messages.count == 1 ? "" : "s")").foregroundStyle(MS.faint).fixedSize()
                if let labels = labelNames, !labels.isEmpty {
                    Text("· " + labels).foregroundStyle(MS.faint).lineLimit(1)
                }
            }
            .font(MS.body)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var people: String {
        let me = mail.account?.email.lowercased() ?? ""
        var names: [String] = []
        var you = false
        for p in vm.thread?.participants ?? [] {
            if p.email.lowercased() == me { you = true; continue }
            if !names.contains(p.display) { names.append(p.display) }
        }
        var shown = Array(names.prefix(4))
        if names.count > 4 { shown.append("\(names.count - 4) more") }
        if you { shown.append("you") }
        return shown.joined(separator: ", ")
    }

    private var labelNames: String? {
        guard let t = vm.thread else { return nil }
        return t.labelIds.compactMap { id -> String? in
            switch id {
            case Gmail.SystemLabel.inbox: return "Inbox"
            case Gmail.SystemLabel.sent: return "Sent"
            case Gmail.SystemLabel.starred: return "Starred"
            case Gmail.SystemLabel.unread: return nil
            case _ where mail.account?.trackingLabelIds.contains(id) == true: return nil
            default: return id.hasPrefix("CATEGORY_") || id.hasPrefix("Label_") ? nil : id.lowercased().capitalizedFirst
            }
        }.joined(separator: " · ")
    }
}

// MARK: info card

/// Status, the agent's summary of the thread and its agent session, in one card under the subject.
struct MailThreadCard: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController
    @ObservedObject var vm: ThreadViewModel
    @ObservedObject var find: ThreadFind

    private let labelWidth: CGFloat = 80

    var body: some View {
        let id = vm.threadId
        let tracked = vm.thread.map { mail.isTracked(labels: $0.labelIds) } ?? false
        VStack(alignment: .leading, spacing: 12) {
            row("Status") {
                if tracked, let st = model.tracking.state(id) {
                    TimelineView(.periodic(from: .now, by: 60)) { ctx in
                        Text(StatusStyle.detail(st, now: ctx.date).capitalizedFirst)
                            .foregroundStyle(st.status == .followUp ? MS.danger : MS.ink2)
                    }
                    if st.setByHand { Text("· set by you").foregroundStyle(MS.faint) }
                } else if tracked {
                    Text("Tracked · working out the status…").foregroundStyle(MS.muted)
                } else {
                    Text("Not tracked").foregroundStyle(MS.muted)
                    MButton("Track", icon: "bookmark", kind: .link, help: "Track this topic: the app watches for replies (L)") {
                        model.toggleTracked(id)
                        Task {
                            try? await Task.sleep(nanoseconds: 300_000_000)
                            vm.load(from: mail)
                        }
                    }
                    .padding(.vertical, -5)
                }
            }
            summary(id)
            agent(id)
        }
        .font(MS.body)
        .padding(.vertical, 14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(MS.card))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(MS.line, lineWidth: 1))
    }

    @ViewBuilder private func summary(_ id: String) -> some View {
        let phase = model.summaries.phase(id)
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            MailAILabel(text: "Summary").frame(width: labelWidth, alignment: .leading)
            VStack(alignment: .leading, spacing: 4) {
                if phase == .writing || phase == .queued {
                    MSWritingLine(queued: phase == .queued).font(MS.body)
                } else if let s = model.summaries.summary(id) {
                    let stale = s.coversMessageId != vm.messages.last?.id
                    HStack(spacing: 8) {
                        Text(byline(s)).foregroundStyle(MS.muted).lineLimit(1)
                        if stale { Text("· before the latest message").foregroundStyle(MS.warn).lineLimit(1) }
                        refresh(id, title: "Refresh")
                    }
                    .font(MS.small)
                    MarkedText(s.full, find.marks(.topic)).foregroundStyle(MS.ink2).lineSpacing(4).mailSelectable()
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(.opacity)
                } else if case .failed(let why) = phase {
                    HStack(spacing: 8) {
                        Text("Failed · \(why)").foregroundStyle(MS.danger).lineLimit(2)
                        refresh(id, title: "Try Again")
                    }
                } else {
                    HStack(spacing: 8) {
                        Text("No summary yet").foregroundStyle(MS.muted)
                        MButton("Summarize", icon: "sparkle", kind: .soft, help: "An agent summarizes the topic (⇧S on the list)") {
                            model.summarize(id)
                        }
                        .padding(.vertical, -5)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 18)
        .animation(MS.spring, value: phase == .writing || phase == .queued)
    }

    private func refresh(_ id: String, title: String) -> some View {
        Button { model.summarize(id) } label: {
            HStack(spacing: 3) {
                Image(systemName: "arrow.clockwise").font(MS.font(10, .semibold))
                Text(title)
            }
            .font(MS.small).foregroundStyle(MS.accent)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help("Write the summary again with the topic's session (⇧S on the list)")
    }

    private func byline(_ s: ThreadSummary) -> String {
        let a = s.agent.flatMap(AgentSessionRecord.Agent.init)
        let modelName = a.flatMap { a in AgentCatalog.models(for: a).first { $0.id == s.model }?.label } ?? s.model
        return (["by " + (a?.title ?? "an agent"), modelName].compactMap { $0 } + [Format.full(s.createdAt)]).joined(separator: " · ")
    }

    @ViewBuilder private func agent(_ id: String) -> some View {
        row("Agent") {
            if let s = mail.sessions.session(for: id) {
                let live = mail.sessions.isLive(s)
                Text(SummarySettings.label(AgentChoice(agent: s.agent, model: s.model ?? "", effort: s.effort)))
                    .foregroundStyle(MS.ink2).lineLimit(1)
                Text("·").foregroundStyle(MS.faint)
                let waits = mail.sessions.needsYou.contains(s.id)
                let resuming = mail.sessions.opening[s.id] != nil
                Text(waits ? "needs you" : (resuming ? "resuming" : (live ? "running" : "conversation kept")))
                    .foregroundStyle(waits ? MS.orange : (live ? MS.ok : MS.muted)).lineLimit(1)
                    .help(live ? "The agent is running" : "Open goes on with the conversation")
                MButton(vm.showPane ? "Close" : "Open", icon: vm.showPane ? "sidebar.right" : "rectangle.righthalf.inset.filled",
                        kind: .link, help: vm.showPane ? "Close the agent session (esc)" : "Open the agent session beside the thread (⌘J)") {
                    model.leavingPane { vm.showPane.toggle() }
                }
                .padding(.vertical, -5)
            } else {
                Text("None yet · Ask Agent starts one").foregroundStyle(MS.muted)
            }
        }
    }

    private func row<C: View>(_ label: String, @ViewBuilder _ content: () -> C) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(label).font(MS.font(12, .medium)).foregroundStyle(MS.muted).frame(width: labelWidth, alignment: .leading)
            HStack(spacing: 6) { content() }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18)
    }
}

/// "✦ Summary" in pink: the label of agent-written text in a card.
struct MailAILabel: View {
    let text: String
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "sparkle").font(MS.font(10.5, .semibold))
            Text(text)
        }
        .font(MS.font(12, .semibold)).foregroundStyle(MS.ai)
        .lineLimit(1).fixedSize()
    }
}

// MARK: status and defer menus

/// The status menu: Automatic, the four open statuses, then Done and Cancelled; a click sets it.
struct MailThreadStatusMenu: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController
    let id: String
    let state: TrackingState
    let close: () -> Void
    let changed: () -> Void

    var body: some View {
        let manual = state.setByHand || state.status == .replyOwed
        MTMenuHeader(text: "Status")
        MTMenuItem(title: "Automatic", icon: "wand.and.stars", sub: "Now: " + MailStatus.label(state.auto), checked: !manual) { set(nil) }
        MTMenuDivider()
        ForEach(TrackStatus.active, id: \.self) { s in
            MTMenuRow(checked: manual && state.status == s, key: key(s), action: { set(s) }) { StatusChip(status: s) }
        }
        MTMenuDivider()
        MTMenuHeader(text: "Finish")
        ForEach(TrackStatus.finished, id: \.self) { s in
            MTMenuRow(checked: state.status == s, key: key(s), action: { set(s) }) { StatusChip(status: s) }
        }
        MTMenuDivider()
        MTMenuItem(title: "Untrack", icon: "bookmark.slash", key: "L") {
            close()
            model.toggleTracked(id)
            changed()
        }
    }

    private func key(_ s: TrackStatus) -> String {
        switch s {
        case .done: return "t d"
        case .cancelled: return "t c"
        default: return "t \((TrackStatus.active.firstIndex(of: s) ?? 0) + 1)"
        }
    }

    private func set(_ status: TrackStatus?) {
        close()
        model.tracking.setStatus(id, status)
        if let s = status, s.isFinished {
            mail.notice = "\(s.title.lowercased()) · it leaves Tracked and stays in Finished"
        } else {
            mail.notice = status.map { "status set by hand: \(MailStatus.label($0).lowercased())" } ?? "the status follows the rules again"
        }
        changed()
    }
}

/// Defer: the four preset dates, or a typed one in the defer picker.
struct MailThreadDeferMenu: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController
    let id: String
    let close: () -> Void
    private let presets = DeferDates.presets()

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Keep waiting until…").font(MS.font(13, .semibold)).foregroundStyle(MS.ink)
            Text("The topic goes back to Waiting for a reply and asks again then.")
                .font(MS.small).foregroundStyle(MS.muted).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 8).padding(.top, 4).padding(.bottom, 6)
        .frame(width: 270, alignment: .leading)
        ForEach(Array(presets.enumerated()), id: \.offset) { i, p in
            MTMenuItem(title: p.label, key: "d \(i + 1)", value: Format.full(p.date)) {
                close()
                model.tracking.deferThread(id, until: p.date)
                mail.notice = "deferred · waiting for a reply until \(Format.full(p.date))"
            }
        }
        MTMenuDivider()
        MTMenuItem(title: "Pick a Date…", icon: "calendar", key: "d c") {
            close()
            model.openDeferPicker(id)
            if let p = model.deferPicker {
                p.row = p.presets.count
                p.typing = true
            }
        }
    }
}

// MARK: menu parts

/// A button in the Mail look that opens a small menu under it, drawn in the Mail look.
struct MTMenuButton<Content: View>: View {
    let title: String
    var icon: String?
    let help: String
    var chevron = true
    var kind: MSButtonKind = .normal
    @ViewBuilder let content: (_ close: @escaping () -> Void) -> Content
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 6) {
                if let icon { Image(systemName: icon).font(MS.font(11.5, .medium)) }
                if !title.isEmpty { Text(title) }
                if chevron { Image(systemName: "chevron.down").font(MS.font(8.5, .bold)).opacity(0.6) }
            }
        }
        .buttonStyle(MSButtonStyle(kind: open ? .soft : kind, small: true))
        .fixedSize()
        .help(help)
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 1) { content { open = false } }
                .padding(6)
                .frame(minWidth: 230, alignment: .leading)
        }
    }
}

/// A menu line: icon (or a check), words, and the key at the right.
struct MTMenuItem: View {
    let title: String
    var icon: String?
    var sub: String?
    var key: String?
    var value: String?
    var checked = false
    var tint: Color = MS.ink
    let action: () -> Void

    init(title: String, icon: String? = nil, sub: String? = nil, key: String? = nil, value: String? = nil,
         checked: Bool = false, tint: Color = MS.ink, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.sub = sub
        self.key = key
        self.value = value
        self.checked = checked
        self.tint = tint
        self.action = action
    }

    var body: some View {
        MTMenuRow(checked: checked, key: key, icon: icon, action: action) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 8) {
                    Text(title).foregroundStyle(tint)
                    if let value { Spacer(minLength: 12); Text(value).foregroundStyle(MS.muted) }
                }
                if let sub { Text(sub).font(MS.small).foregroundStyle(MS.muted) }
            }
        }
    }
}

/// A menu line with any label: hover highlight, a check when chosen, the key at the right.
struct MTMenuRow<Label: View>: View {
    var checked = false
    var key: String?
    var icon: String?
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Group {
                    if checked { Image(systemName: "checkmark").foregroundStyle(MS.accent) }
                    else if let icon { Image(systemName: icon).foregroundStyle(MS.ink3) }
                    else { Color.clear.frame(height: 12) }
                }
                .font(MS.font(12, .semibold)).frame(width: 16)
                label()
                Spacer(minLength: 14)
                if let key { Text(key).font(MS.font(11.5)).foregroundStyle(MS.faint).fixedSize() }
            }
            .font(MS.body)
            .padding(.horizontal, 8).padding(.vertical, 5)
            .frame(minHeight: 26)
            .fixedSize(horizontal: false, vertical: true)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hovering ? MS.selBg : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

struct MTMenuHeader: View {
    let text: String
    var body: some View {
        Text(text.uppercased()).font(MS.font(10.5, .semibold)).kerning(0.4).foregroundStyle(MS.muted)
            .padding(.horizontal, 8).padding(.top, 4).padding(.bottom, 2)
    }
}

struct MTMenuDivider: View {
    var body: some View { Rectangle().fill(MS.line).frame(height: 1).padding(.vertical, 4).padding(.horizontal, 6) }
}

// MARK: agent session pane

/// The thread's agent session beside the messages (⌘J): the agent's terminal under a Mail look header.
struct MailThreadSessionPane: View {
    let session: AgentSessionRecord
    @ObservedObject var sessions: AgentSessions
    let close: () -> Void
    let delete: () -> Void
    @State private var deleteArmed = false

    var body: some View {
        let live = sessions.isLive(session)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles").font(MS.font(13, .semibold)).foregroundStyle(MS.accent)
                Text("Agent session").font(MS.font(13, .semibold)).foregroundStyle(MS.ink)
                Text(SummarySettings.label(AgentChoice(agent: session.agent, model: session.model ?? "", effort: session.effort)))
                    .font(MS.small).foregroundStyle(MS.muted).lineLimit(1)
                if sessions.opening[session.id] != nil { Chip(text: "Resuming", fg: MS.accent, bg: MS.selBg) } else {
                    Chip(text: live ? "Ready" : (sessions.hasPane(session) ? "Ended" : "Stopped"),
                         fg: live ? MS.ok : MS.muted, bg: live ? MS.okBg : nil)
                }
                Spacer(minLength: 4)
                IconButton(icon: "keyboard", help: "Type into the session, and back to the app (⌘J)") {
                    _ = AgentFocus.toggle(in: NSApp.keyWindow)
                }
                if deleteArmed {
                    MButton("Delete?", icon: "trash", kind: .danger, help: "Delete the session and its history (⇧X ⇧X)") { delete() }
                        .transition(.scale(scale: 0.9).combined(with: .opacity))
                } else {
                    IconButton(icon: "trash", help: "Delete the session and its history (⇧X ⇧X)") { arm() }
                }
                IconButton(icon: "xmark", help: "Close the pane (esc)", action: close)
            }
            .padding(.horizontal, 12).frame(height: 46)
            .animation(MS.quick, value: deleteArmed)
            Rectangle().fill(MS.line).frame(height: 1)
            AgentPane(session: session, sessions: sessions, style: .mail).id(session.id)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .padding(8)
        }
        .background(MS.card)
        .onReceive(Timer.publish(every: 2, tolerance: 0.5, on: .main, in: .common).autoconnect()) { _ in
            sessions.refreshLiveSoon()
        }
    }

    private func arm() {
        deleteArmed = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { deleteArmed = false }
    }
}

// MARK: preview

#if DEBUG
extension MailPreviewHooks {
    /// Screenshot arguments for this area (with -previewOnly):
    /// -mlThread first|long|attach|html|topic|<id> opens a thread; -mlMessage <n> opens message n (negative: from the
    /// end); -mlFull YES the whole message; -mlHTML YES the web page; -mlPane YES the agent session;
    /// -mlShowAll YES unfolds a long thread; -mlScroll <n> scrolls n half pages; -mlThread row:<n> the n-th thread; -mlTopic first opens the first linked topic; -mlLink first starts link
    /// mode on the first topic (-mlLinkCheck <n> checks the next n).
    static func thread(_ model: AppModel) {
        let d = UserDefaults.standard
        let mail = model.mail
        if let pick = d.string(forKey: "mlThread") {
            let rows = mail.visibleRows.filter { !ThreadGroup.isGroupId($0.id) }
            var id: String?
            switch pick {
            case "first": id = rows.first?.id
            case "long": id = rows.max { $0.messageCount < $1.messageCount }?.id
            case "attach":
                // The thread whose message with files (not only pictures in the text) is shortest; that message opens.
                var best: (id: String, length: Int)?
                for r in rows.prefix(80) where r.hasAttachment {
                    for m in mail.thread(r.id)?.1 ?? [] where m.attachments.contains(where: { $0.contentId == nil }) {
                        let n = m.snippet.count + (m.textBody?.count ?? m.htmlBody?.count ?? 0)
                        if n < best?.length ?? .max { best = (r.id, n) }
                    }
                }
                id = best?.id
            case "html": id = rows.prefix(40).first { r in mail.thread(r.id)?.1.last?.htmlBody != nil }?.id
            case "topic": id = model.groups.groups.values.sorted { $0.updatedAt > $1.updatedAt }.first?.threadIds.first
            default:
                // row:<n> is the n-th thread of the list.
                if pick.hasPrefix("row:"), let n = Int(pick.dropFirst(4)), rows.indices.contains(n) { id = rows[n].id } else { id = pick }
            }
            if let id {
                mail.selectedId = id
                model.openThread(id)
            }
            if let vm = model.threadVM {
                if pick == "attach", let i = vm.messages.indices.filter({ vm.messages[$0].attachments.contains { $0.contentId == nil } })
                    .min(by: { (vm.messages[$0].textBody?.count ?? vm.messages[$0].htmlBody?.count ?? 0)
                              < (vm.messages[$1].textBody?.count ?? vm.messages[$1].htmlBody?.count ?? 0) }) {
                    vm.selected = i
                    vm.openSelected()
                }
                if let n = Int(d.string(forKey: "mlMessage") ?? "") {
                    vm.selected = max(0, min(vm.messages.count - 1, n < 0 ? vm.messages.count + n : n))
                    vm.openSelected()
                }
                if d.bool(forKey: "mlFull") { vm.full = true }
                if d.bool(forKey: "mlHTML") { vm.showHTML = true }
                if d.bool(forKey: "mlPane") { vm.showPane = true }
                // -mlScroll <n>: n half pages down once the thread has drawn.
                let pages = d.integer(forKey: "mlScroll")
                if pages > 0 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { for _ in 0..<pages { vm.scroller.halfPage(down: true) } }
                }
            }
        }
        if d.string(forKey: "mlTopic") == "first",
           let g = mail.visibleRows.first(where: { ThreadGroup.isGroupId($0.id) })?.id ?? model.groups.groups.keys.sorted().first {
            mail.selectedId = g
            model.openGroup(g)
        }
        if d.string(forKey: "mlLink") == "first", let first = mail.visibleRows.first(where: { !ThreadGroup.isGroupId($0.id) }) {
            mail.selectedId = first.id
            model.startLink(first.id)
            let n = d.integer(forKey: "mlLinkCheck")
            if n > 0 {
                let others = model.linkItems().filter { $0.role == .other }.prefix(n).map(\.id)
                for id in others { model.link?.set(id, true) }
            }
        }
    }
}
#endif

