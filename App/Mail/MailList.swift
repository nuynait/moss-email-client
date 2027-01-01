import AppKit
import MossMailCore
import SwiftUI

/// The topic list (tabs 1, 2, 3, 5, 6, 9) in the Mail look: a card per topic, grouped by status on 2:tracked
/// (when asked), 3:waiting and 9:finished, check boxes for batch actions, and a menu on every row.
struct MailListPane: View {
    /// Redraws when the selection moves (mail.selectedId lives there, not in the mail's own changes).
    @EnvironmentObject private var selection: ListSelection
    @EnvironmentObject private var all: AllAccounts
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController
    @EnvironmentObject private var look: LookPrefs
    @EnvironmentObject private var found: ListFind
    /// The list has the whole window (topic list hidden, nothing open).
    var wide = false

    var body: some View {
        // Worked out once per drawing: the list folds topics and filters on every read.
        let visible = model.listed
        VStack(spacing: 0) {
            header(visible)
            if model.link != nil {
                MailLinkList(results: model.linkResults)
            } else if visible.isEmpty {
                MailListEmpty()
            } else {
                rows(visible)
                    .overlay(alignment: .top) { FilteredGlow(filtered: model.hub.shown.map(\.mail.filtered), colors: [MS.btn.opacity(0), MS.btn, MS.ai, MS.ai.opacity(0)]) }
            }
        }
        .background(MS.listBg)
        .overlay(alignment: .bottom) {
            if model.markedCount > 0 && model.link == nil {
                MailSelectionBar().padding(.bottom, 14).transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(MS.spring, value: model.markedCount == 0)
    }

    private var tab: Int { model.currentTab }
    private var selecting: Bool { look.selecting || model.markedCount > 0 }

    // MARK: header

    private func header(_ visible: [ListRow]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(title).font(MS.title).lineLimit(1)
                Text(subtitle(visible)).foregroundStyle(MS.muted).lineLimit(1).contentTransition(.numericText())
                Spacer(minLength: 4)
                // A topic has emails of one account only: whose are listed here.
                if model.link != nil, model.hub.inAll { AccountTag(model).fixedSize() }
                if showsControls && tab == 6 { MailFilteredToggle() }
                if showsControls {
                    IconButton(icon: "checklist", help: selecting ? "Hide the check boxes (esc)" : "Select topics for an action on many (x)",
                               on: selecting) {
                        withAnimation(MS.spring) {
                            look.selecting = !selecting
                            if !look.selecting { model.clearMarks() }
                        }
                    }
                }
                if model.link == nil { MButton("New Email", icon: "square.and.pencil", kind: .primary, help: "New email (c)") { model.composeNew() } }
            }
            if showsControls && (tab == 2 || tab == 9) {
                HStack(spacing: 8) {
                    if tab == 2 {
                        MSSegmented(options: [(false, "By time"), (true, "By status")], selection: $look.trackedByStatus)
                    } else if tab == 9 {
                        MSSegmented(options: [(TrackStatus.done, "Done"), (TrackStatus.cancelled, "Cancelled")],
                                    selection: Binding(get: { model.finishedKind }, set: { k in
                                        if k != model.finishedKind { model.switchFinished() }
                                    }))
                    }
                    Spacer()
                }
            }
            if let m = model.hub.shown.first(where: { $0.mail.progress.phase == .priority || $0.mail.progress.phase == .backfill }) {
                MailSyncLine(progress: m.mail.progress, account: model.hub.inAll ? m.accountTitle : nil)
            }
        }
        .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 8)
        .frame(maxWidth: wide ? 980 : .infinity)
        .frame(maxWidth: .infinity)
    }

    private var showsControls: Bool { model.link == nil }

    private var title: String {
        if model.link != nil { return "Link topics" }
        return MailTabs.titles[tab - 1]
    }

    private func subtitle(_ visible: [ListRow]) -> String {
        if model.link != nil { return "" }
        let live = model.showsFilteredMail ? visible.count { $0.row.origin == .filtered } : 0, n = visible.count - live
        var s = "\(n) topic\(n == 1 ? "" : "s")"
        if live > 0, wide { s += " · \(live) only in Gmail" }
        let waiting = model.hub.shown.reduce(0) { $0 + $1.mail.pendingIds.count }
        if waiting > 0 { s += " · \(waiting) waiting for Gmail" }
        return s
    }

    // MARK: rows

    /// Groups of rows: by status on 3:waiting, on 2:tracked when asked; one plain group otherwise.
    private func groups(_ rows: [ListRow]) -> [(title: String?, rows: [ListRow])] {
        let byStatus = tab == 3 || (tab == 2 && look.trackedByStatus)
        guard byStatus else { return [(nil, rows)] }
        var buckets: [TrackStatus: [ListRow]] = [:]
        var rest: [ListRow] = []
        for r in rows {
            if let s = r.model.tracking.state(r.row.id)?.status { buckets[s, default: []].append(r) } else { rest.append(r) }
        }
        var out: [(String?, [ListRow])] = MailStatus.order.compactMap { s in
            buckets[s].map { (tab == 3 && s == .followUp ? "Needs a follow-up" : MailStatus.label(s), $0) }
        }
        if !rest.isEmpty { out.append(("Tracked", rest)) }
        return out
    }

    private func rows(_ visible: [ListRow]) -> some View {
        let selecting = selecting, open = openId, cursor = model.cursorId
        return ScrollViewReader { proxy in
            ScrollView {
                // One flat list of headers and rows, each with its own id: a row that moves to another section
                // (2:tracked by status, 3:waiting) is the same view and updates, rather than a stale copy kept by
                // the lazy stack under a section number.
                LazyVStack(spacing: 2) {
                    ForEach(items(visible)) { item in
                        switch item {
                        case .header(let title, let count):
                            MSectionLabel(text: title, count: count)
                        case .row(let row):
                            rowView(row, selecting: selecting, open: open, cursor: cursor)
                                .transition(.asymmetric(insertion: .opacity, removal: .move(edge: .leading).combined(with: .opacity)))
                        }
                    }
                }
                .padding(.horizontal, 10).padding(.bottom, model.markedCount == 0 ? 16 : 80)
                .frame(maxWidth: wide ? 980 : .infinity)
                .frame(maxWidth: .infinity)
                .scrollTargetLayout()
                .animation(MS.spring, value: visible.map(\.id))
            }
            .liveRows(model.hub.shown.map(\.mail.filtered), rows: visible, proxy: proxy)
            .onChange(of: cursor) { _, id in
                if let id { withAnimation(MS.quick) { proxy.scrollTo(id) } }
            }
            .onChange(of: model.scrollCommand) { _, cmd in
                guard let id = model.cursorId else { return }
                let anchor: UnitPoint = cmd.place == .top ? .top : (cmd.place == .bottom ? .bottom : .center)
                withAnimation(MS.quick) { proxy.scrollTo(id, anchor: anchor) }
            }
        }
    }

    private enum ListItem: Identifiable {
        case header(String, Int)
        case row(ListRow)
        var id: String {
            switch self {
            case .header(let title, _): return "§" + title
            case .row(let row): return row.id
            }
        }
    }

    private func items(_ visible: [ListRow]) -> [ListItem] {
        var out: [ListItem] = []
        var seen = Set<String>()
        for g in groups(visible) {
            if let t = g.title { out.append(.header(t, g.rows.count)) }
            for r in g.rows where seen.insert(r.id).inserted { out.append(.row(r)) }
        }
        return out
    }

    private func rowView(_ r: ListRow, selecting: Bool, open openId: String?, cursor: String?) -> some View {
        // The row's own account, which in All Accounts can be another one than that of the row under the cursor.
        let model = r.model, mail = r.model.mail, row = r.row
        let tracked = mail.isTracked(row)
        let open = openId == r.id
        return MailRow(row: row,
                       selected: open || (openId == nil && r.id == cursor),
                       keyCursor: openId != nil && r.id == cursor && !open,
                       me: mail.account?.email ?? "",
                       tracked: tracked,
                       pending: mail.pendingIds.contains(row.id),
                       status: tracked ? model.tracking.state(row.id) : nil,
                       summary: model.summaries.summary(row.id),
                       phase: model.summaries.phase(row.id),
                       session: SessionBadge(mail.sessions, thread: row.id, writing: model.summaries.isBusy(row.id)),
                       groupCount: model.groups.group(row.id)?.threadIds.count,
                       showsCheck: selecting,
                       marked: mail.marked.contains(row.id),
                       restored: mail.justRestored == row.id,
                       wide: wide,
                       find: found.row(r.id, current: r.id == cursor),
                       account: model.hub.inAll ? AccountTag(model) : nil) { model.toggleMark(r) }
            .opacity(mail.leaving.contains(row.id) || mail.returning.contains(row.id) ? 0 : 1)
            .offset(x: mail.leaving.contains(row.id) || mail.returning.contains(row.id) ? -60 : 0)
            .onTapGesture {
                mail.selectedId = row.id
                // Only in Gmail: a click shows what it is, the Download button (or ↩) brings it here.
                if row.origin != .filtered { model.openThread(row.id) }
            }
            .contextMenu {
                Group { if row.origin == .filtered { MailFilteredRowMenu(id: row.id) } else { MailRowMenu(id: row.id) } }
                    .environmentObject(model).environmentObject(mail)
            }
    }

    /// The thread open beside the list, if any.
    private var openId: String? {
        switch model.screen {
        case .thread(let id, _): return model.hub.inAll ? model.rowKey(id) : id
        default: return model.groupView.map { model.hub.inAll ? model.rowKey($0.gid) : $0.gid }
        }
    }
}

/// One topic: avatar, subject and time, who wrote and the summary (pink ✦) or the snippet, then chips.
struct MailRow: View {
    let row: ThreadRow
    let selected: Bool
    var keyCursor = false
    let me: String
    let tracked: Bool
    var pending = false
    var status: TrackingState?
    var summary: ThreadSummary?
    var phase: SummaryCenter.Phase?
    var session: SessionBadge?
    var groupCount: Int?
    var showsCheck = false
    var marked = false
    var restored = false
    var wide = false
    /// The search on this page: the row's words are marked.
    var find: RowFind?
    /// All Accounts: whose it is.
    var account: AccountTag?
    /// Linking: only in Gmail; and where a result is.
    var far: LinkItem.Far?
    var place: String?
    var checkAction: (() -> Void)?

    /// Not private, so the row's memberwise init can be used from other files (a linked topic's thread list).
    @State var hovering = false

    /// What the row says, as the search reads it: subject, sender, and the summary or the first words.
    private var texts: [String] { [row.subject.isEmpty ? "(no subject)" : row.subject, fromName, writing ? "" : summary?.headline ?? row.snippet] }

    var body: some View {
        let marks = RowFind.marks(find, texts)
        HStack(alignment: .top, spacing: 12) {
            if showsCheck {
                MSCheckbox(on: marked) { checkAction?() }
                .padding(.top, 8)
                .transition(.move(edge: .leading).combined(with: .opacity))
            }
            Avatar(name: avatarName, email: fromEmail, size: 34)
                .opacity(row.origin == .filtered ? 0.55 : 1)
                .overlay(alignment: .bottomTrailing) {
                    if groupCount != nil {
                        Image(systemName: "link").font(MS.font(8, .bold)).foregroundStyle(.white)
                            .frame(width: 15, height: 15).background(Circle().fill(MS.btn))
                            .overlay(Circle().strokeBorder(MS.listBg, lineWidth: 1.5))
                            .offset(x: 3, y: 3)
                    }
                }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    if row.unread {
                        Circle().fill(MS.btn).frame(width: 8, height: 8).transition(.scale.combined(with: .opacity))
                    }
                    Text(marks[0])
                        .font(MS.font(13, row.unread ? .bold : .semibold))
                        .foregroundStyle(groupCount != nil ? MS.accent : MS.ink)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if row.hasAttachment { Image(systemName: "paperclip").font(MS.font(11)).foregroundStyle(MS.muted) }
                    Text(Format.when(row.lastDate)).font(MS.small).foregroundStyle(row.unread ? MS.ink2 : MS.muted).lineLimit(1).fixedSize()
                }
                line2(marks)
                if let find, find.inside > 0 { InsidePill(count: find.inside, current: find.current && !find.shows(texts), what: groupCount == nil ? "the email" : "the emails") }
                HStack(spacing: 8) {
                    chips
                    if let account {
                        Spacer(minLength: 0)
                        account.frame(maxWidth: 130, alignment: .trailing).fixedSize(horizontal: true, vertical: false).layoutPriority(1)
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 11)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(background))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(selected ? (keyCursor ? MS.btn : MS.selLine) : (keyCursor ? MS.line3 : .clear), lineWidth: selected && keyCursor ? 1.5 : 1))
        .overlay(alignment: .leading) {
            if restored {
                RoundedRectangle(cornerRadius: 2).fill(MS.btn).frame(width: 3).padding(.vertical, 10)
                    .transition(.opacity)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(MS.quick, value: hovering)
        .animation(MS.quick, value: selected)
        .animation(MS.spring, value: showsCheck)
        .animation(.easeOut(duration: 0.6), value: restored)
    }

    private var background: Color {
        if selected { return MS.selBg }
        if marked { return MS.subtle }
        if hovering { return MS.hover }
        return .clear
    }

    private var isMe: Bool { !me.isEmpty && row.lastFromEmail.lowercased() == me.lowercased() }
    private var fromName: String { isMe ? "You" : (row.lastFrom.isEmpty ? row.participants : row.lastFrom) }
    /// The avatar's name: the person's name from their own mail, else the Mac's.
    private var avatarName: String {
        isMe ? (row.lastFrom.isEmpty || row.lastFrom.contains("@") ? NSFullUserName() : row.lastFrom) : fromName
    }
    private var fromEmail: String { row.lastFromEmail }

    private var writing: Bool { phase == .writing || phase == .queued }

    @ViewBuilder private func line2(_ marks: [AttributedString]) -> some View {
        if writing {
            MSWritingLine(queued: phase == .queued).font(MS.body)
        } else if let summary {
            let stale = summary.coversDate.map { row.lastDate.timeIntervalSince($0) > 1 } ?? false
            (Text(marks[1]).foregroundColor(MS.ink3) + Text(" — ").foregroundColor(MS.ink3)
                + Text("✦ ").foregroundColor(MS.ai)
                + Text(marks[2]).foregroundColor(MS.ink3)
                + Text(stale ? " · before the latest message" : "").foregroundColor(MS.faint))
                .font(MS.body)
                .lineLimit(1)
        } else if case .failed = phase {
            (Text(fromName + " — ").foregroundColor(MS.ink3) + Text("summary failed · right-click to try again").foregroundColor(MS.danger))
                .font(MS.body).lineLimit(1)
        } else if groupCount != nil, row.snippet.isEmpty {
            Text("An agent writes this topic's title and description")
                .font(MS.body).foregroundStyle(MS.muted).lineLimit(1)
        } else {
            (Text(marks[1]).foregroundColor(MS.ink3) + Text(" — ").foregroundColor(MS.ink3) + Text(marks[2]).foregroundColor(MS.muted))
                .font(MS.body).lineLimit(1)
        }
    }

    /// One line always: in a narrow list (or with check boxes) the detail, then the agent, then the count drop out
    /// rather than wrap.
    private var chips: some View {
        ViewThatFits(in: .horizontal) {
            chipLine(count: true, agent: true, detail: true)
            chipLine(count: true, agent: true, detail: false)
            chipLine(count: true, agent: false, detail: false)
            chipLine(count: false, agent: false, detail: false)
        }
    }

    private func chipLine(count: Bool, agent: Bool, detail: Bool) -> some View {
        HStack(spacing: 7) {
            if let far {
                farLabel(far)
            } else if row.origin == .filtered {
                MailFilteredChip(id: row.id, button: wide && selected)
            } else if pending {
                Chip(text: "Waiting for Gmail", fg: MS.muted, icon: "arrow.triangle.2.circlepath")
            } else if let status {
                StatusChip(status: status.status, label: chipLabel(status))
            } else if tracked {
                Chip(text: "Tracked", fg: MS.warn, bg: MS.warnBg)
            }
            if count, let groupCount {
                Text("\(groupCount) topics").font(MS.small).foregroundStyle(MS.muted).fixedSize()
            } else if count, far == nil {
                Text((status == nil && !tracked ? place.map { $0.prefix(1).uppercased() + $0.dropFirst() + " · " } ?? "" : "")
                     + (row.messageCount == 1 ? "1 message" : "\(row.messageCount) messages")).font(MS.small).foregroundStyle(MS.muted)
                    .fixedSize()
            }
            if agent, let session {
                HStack(spacing: 4) {
                    Circle().fill(session.busy ? MS.ai : (session.state == "ready" ? MS.dot : MS.faint)).frame(width: 6, height: 6)
                    Text(session.agent)
                }
                .font(MS.small).foregroundStyle(MS.muted).fixedSize()
                .help("\(session.agent) session · \(session.state)")
            }
            if detail, wide, let status, !status.status.isFinished {
                Text(StatusStyle.detail(status)).font(MS.small).foregroundStyle(status.status == .followUp ? MS.danger : MS.muted)
                    .fixedSize()
            }
        }
    }

    private func farLabel(_ far: LinkItem.Far) -> some View {
        let (icon, words, color): (String, String, Color) = switch far {
        case .there: ("globe", "Only in Gmail", MS.muted)
        case .coming: ("arrow.down.to.line", "Downloading…", MS.accent)
        case .failed: ("exclamationmark.circle.fill", "Download failed", MS.danger)
        case .gone: ("questionmark.circle", "No longer in Gmail", MS.muted)
        }
        return HStack(spacing: 5) {
            Image(systemName: icon).font(MS.font(11, .medium))
            Text(words).font(MS.font(12, far == .there || far == .gone ? .regular : .semibold))
        }
        .foregroundStyle(color).fixedSize()
        .help({ if case .failed(let why) = far { return why }; return "" }())
    }

    /// The chip's words: overdue follow-ups say how late.
    private func chipLabel(_ st: TrackingState) -> String? {
        guard st.status == .followUp, let at = st.followUpAt, at <= Date() else { return nil }
        return "No reply · \(Format.span(Date().timeIntervalSince(at))) overdue"
    }
}

/// A round-cornered check box.
struct MSCheckbox: View {
    let on: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(on ? MS.btn : MS.bg)
                .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(on ? MS.btn : MS.line3, lineWidth: 1.5))
                .overlay { if on { Image(systemName: "checkmark").font(MS.font(10, .heavy)).foregroundStyle(.white) } }
                .frame(width: 18, height: 18)
                .animation(MS.quick, value: on)
        }
        .buttonStyle(.plain)
        .help(on ? "Unselect (x)" : "Select (x)")
    }
}

// MARK: menus and bars

/// Right-click on a topic: everything the keys do on a row.
struct MailRowMenu: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController
    let id: String

    var body: some View {
        let group = ThreadGroup.isGroupId(id)
        let tracked = model.isTracked(id)
        let unread = mail.anyRow(id)?.unread ?? false
        Button("Open") { model.onRow(id) { model.openThread(id) } }
        if !group, let m = model.latestMessage(id) {
            Divider()
            Button("Reply") { model.onRow(id) { model.answer(m, all: false) } }
            Button("Reply All") { model.onRow(id) { model.answer(m, all: true) } }
            Button("Forward") { model.onRow(id) { model.answer(m, all: false, forward: true) } }
        }
        Divider()
        Button("Archive") { model.onRow(id) { model.archiveTracked(id) } }
        Button(tracked ? "Untrack" : "Track") { model.toggleTracked(id) }
        if tracked {
            Button("Change Status…") { model.onRow(id) { model.openStatusPicker(id) } }
            Button("Defer…") { model.onRow(id) { model.openDeferPicker(id) } }
        }
        Divider()
        Button("Summarize") { model.onRow(id) { model.summarize(id) } }
        Button("Link Related Topics…") { model.onRow(id) { model.startLink(id) } }
        Button(mail.marked.contains(id) ? "Unselect" : "Select") {
            if mail.marked.contains(id) { mail.marked.remove(id) } else { mail.marked.insert(id) }
        }
        if !group {
            Divider()
            Button(unread ? "Mark as Read" : "Mark as Unread") { mail.setUnread(!unread, id) }
            Button("Make a Gmail Filter for This Sender…") { model.onRow(id) { model.filterSender() } }
        }
    }
}

/// The bar that floats over the list while rows are selected.
struct MailSelectionBar: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController
    @EnvironmentObject private var look: LookPrefs

    /// Words on the buttons when the list is wide enough, icons alone (named in their tooltips) beside a thread.
    var body: some View {
        ViewThatFits(in: .horizontal) {
            bar(words: true)
            bar(words: false)
        }
        .padding(.horizontal, 10)
    }

    private func bar(words: Bool) -> some View {
        HStack(spacing: 6) {
            Text(words ? "\(model.markedCount) selected" : "\(model.markedCount)").font(MS.font(13, .semibold)).padding(.horizontal, 6)
                .contentTransition(.numericText())
                .help("\(model.markedCount) selected")
            MButton(words ? "Summarize" : "", icon: "sparkle", help: "Summarize each selected topic (⇧S)") { model.summarizeMarked() }
            MButton(words ? "Link" : "", icon: "link", help: "Link the selected topics into one topic (l)") { model.linkMarked() }
            MButton(words ? "Archive" : "", icon: "archivebox", help: "Archive the selected topics (e)") { model.archiveMarked() }
            MButton(words ? "Mark Read" : "", icon: "envelope.open", help: "Mark the selected topics read (⇧I)") { model.markRead() }
            Rectangle().fill(MS.line2).frame(width: 1, height: 18)
            IconButton(icon: "xmark", help: "Clear the selection (esc)") {
                withAnimation(MS.spring) { model.clearMarks(); look.selecting = false }
            }
        }
        .padding(6)
        .msFloating(radius: 12)
    }
}

/// "Downloading your mail · 120 / 340" under the list title during the first sync and backfill.
struct MailSyncLine: View {
    let progress: SyncProgress
    /// In All Accounts: whose mail it is.
    var account: String?

    private var label: String {
        let what = progress.phase == .priority ? "the inbox and tracked topics" : "the last 90 days"
        return account.map { "\($0): downloading \(what)" } ?? "Downloading \(what)"
    }

    var body: some View {
        let p = progress
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(label).lineLimit(1)
                Spacer()
                if p.total > 0 { Text("\(p.done) of \(p.total)").monospacedDigit() }
            }
            .font(MS.small).foregroundStyle(MS.muted)
            ProgressView(value: p.total > 0 ? Double(p.done) / Double(max(p.total, 1)) : 0)
                .progressViewStyle(.linear).controlSize(.mini).tint(MS.btn)
        }
    }
}

/// An empty list: all caught up, no search match, or the first download.
struct MailListEmpty: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController

    var body: some View {
        VStack(spacing: 12) {
            Spacer()
            if model.hub.shown.contains(where: { $0.mail.progress.phase == .priority || ($0.mail.accountState == .ready && $0.mail.lastFetchAt == nil) }) {
                ProgressView().controlSize(.regular)
                Text("Downloading your mail…").font(MS.font(15, .semibold))
            } else {
                emptyIcon("checkmark", tint: MS.accent)
                Text(caughtUpTitle).font(MS.font(15, .semibold))
                Text(caughtUpText).font(MS.body).foregroundStyle(MS.muted).multilineTextAlignment(.center).frame(maxWidth: 260)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .padding(24)
    }

    private func emptyIcon(_ name: String, tint: Color) -> some View {
        Image(systemName: name).font(MS.font(22, .semibold)).foregroundStyle(tint)
            .frame(width: 56, height: 56)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(MS.selBg))
    }

    private var caughtUpTitle: String {
        switch model.currentTab {
        case 1: return "You're all caught up"
        case 2: return "Nothing tracked"
        case 3: return "Nobody owes you a reply"
        case 9: return model.finishedKind == .done ? "Nothing done yet" : "Nothing cancelled"
        default: return "Nothing here"
        }
    }

    private var caughtUpText: String {
        switch model.currentTab {
        case 1: return "Nothing in the inbox. New mail shows up here."
        case 2: return "Track a topic to have the app watch for replies and remind you to follow up."
        case 3: return "Topics where you wait for someone show up here, with their follow-up times."
        default: return ""
        }
    }
}

// MARK: the right side with nothing open

/// The selected topic at a glance, before it is opened; or an empty state.
struct MailPreviewPane: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController
    /// Redraws when the selection moves (mail.selectedId lives there, not in the mail's own changes).
    @EnvironmentObject private var selection: ListSelection

    var body: some View {
        Group {
            if let row = mail.selectedRow {
                preview(row).id(row.id).transition(.opacity)
            } else if model.currentTab == 3 {
                MailComingUp()
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "envelope.open").font(MS.font(30, .light)).foregroundStyle(MS.faint)
                    Text("Select a topic to read it").font(MS.font(14, .medium)).foregroundStyle(MS.muted)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(MS.quick, value: mail.selectedId)
    }

    private func preview(_ row: ThreadRow) -> some View {
        let tracked = mail.isTracked(row)
        let st = tracked ? model.tracking.state(row.id) : nil
        let summary = model.summaries.summary(row.id)
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 6) {
                    MButton("Open", icon: "arrow.up.right.square", kind: .primary, help: "Open the topic (↩)") { model.openThread(row.id) }
                    if !ThreadGroup.isGroupId(row.id), let m = model.latestMessage(row.id) {
                        MButton("Reply", icon: "arrowshape.turn.up.left", help: "Reply (r)") { model.answer(m, all: false) }
                        MButton("Reply All", icon: "arrowshape.turn.up.left.2", help: "Reply all (⇧R)") { model.answer(m, all: true) }
                    }
                    MButton("Archive", icon: "archivebox", help: "Archive (e)") { model.archiveTracked(row.id) }
                    Spacer()
                }
                Text(row.subject.isEmpty ? "(no subject)" : row.subject).font(MS.headline).lineLimit(3)
                HStack(spacing: 8) {
                    if let st { StatusChip(status: st.status) } else if tracked { Chip(text: "Tracked", fg: MS.warn, bg: MS.warnBg) }
                    Text(row.participants).foregroundStyle(MS.muted).lineLimit(1)
                }
                VStack(alignment: .leading, spacing: 10) {
                    if let st {
                        HStack(alignment: .firstTextBaseline, spacing: 14) {
                            Text("Status").font(MS.small).foregroundStyle(MS.muted).frame(width: 80, alignment: .leading)
                            Text(StatusStyle.detail(st).capitalizedFirst).foregroundStyle(MS.ink2)
                        }
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 14) {
                        Label("Summary", systemImage: "sparkle").font(MS.font(12, .semibold)).foregroundStyle(MS.ai)
                            .labelStyle(.titleAndIcon).frame(width: 80, alignment: .leading)
                        if let summary {
                            Text(summary.full).foregroundStyle(MS.ink2).lineSpacing(3).textSelection(.enabled)
                        } else {
                            HStack(spacing: 8) {
                                Text("No summary yet").foregroundStyle(MS.muted)
                                MButton("Summarize", icon: "sparkle", kind: .soft, help: "Summarize (⇧S)") { model.summarize(row.id) }
                            }
                        }
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 14) {
                        Text("Latest").font(MS.small).foregroundStyle(MS.muted).frame(width: 80, alignment: .leading)
                        Text(row.snippet).foregroundStyle(MS.ink3).lineLimit(4)
                    }
                }
                .msCard()
            }
            .padding(.horizontal, 32).padding(.vertical, 18)
            .frame(maxWidth: 900, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }
}

/// 3:waiting with nothing selected: the follow-ups coming up, soonest first.
struct MailComingUp: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController

    var body: some View {
        let items = model.listed.compactMap { r -> (ListRow, Date, Bool)? in
            guard let st = r.model.tracking.state(r.row.id) else { return nil }
            if let d = st.deferredUntil, !st.setByHand { return (r, d, true) }
            return st.followUpAt.map { (r, $0, false) }
        }.sorted { $0.1 < $1.1 }
        VStack(alignment: .leading, spacing: 10) {
            Label("Coming up", systemImage: "calendar").font(MS.font(14, .semibold)).foregroundStyle(MS.ink)
            if items.isEmpty {
                Text("No follow-ups planned.").foregroundStyle(MS.muted)
            }
            ForEach(items.prefix(8), id: \.0.id) { row, date, deferred in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(Format.full(date)).font(MS.small).foregroundStyle(date < Date() ? MS.danger : MS.muted)
                        .frame(width: 120, alignment: .leading)
                    Text((deferred ? "Deferred · " : "Follow up · ") + row.row.subject).lineLimit(1)
                }
                .contentShape(Rectangle())
                .onTapGesture { row.model.mail.selectedId = row.row.id }
                Divider()
            }
            Text("The reply window is set in Settings → General.").font(MS.small).foregroundStyle(MS.muted)
        }
        .frame(width: 420, alignment: .leading)
        .msCard(padding: 18)
    }
}

extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
    var capitalizedFirst: String {
        guard let f = first else { return self }
        return f.uppercased() + dropFirst()
    }
}
