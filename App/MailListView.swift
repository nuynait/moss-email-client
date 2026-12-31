import MossMailCore
import SwiftUI

/// Column widths of the two-line grid (DESIGN.md §19).
enum ListColumns {
    static let mark: CGFloat = 28
    static let when: CGFloat = 70
    static let from: CGFloat = 214
    static let session: CGFloat = 172
    static let state: CGFloat = 290
}

/// The thread list for tabs 1, 2, 5 and 6, with local search (`/`).
struct MailListView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController
    /// Redraws when the selection moves (mail.selectedId lives there, not in the mail's own changes).
    @EnvironmentObject private var selection: ListSelection
    let title: String
    @StateObject private var tail = ScrollTail()

    var body: some View {
        VStack(spacing: 0) {
            header
            columnHeader
            if model.link != nil {
                LinkList()
            } else if mail.visibleRows.isEmpty {
                emptyState
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(mail.visibleRows) { row in
                                ThreadRowView(row: row, selected: row.id == mail.selectedId,
                                              tracked: mail.isTracked(row), pending: mail.pendingIds.contains(row.id),
                                              me: mail.account?.email ?? "",
                                              status: mail.isTracked(row) ? model.tracking.state(row.id) : nil,
                                              summary: model.summaries.summary(row.id),
                                              phase: model.summaries.phase(row.id),
                                              session: SessionBadge(mail.sessions, thread: row.id,
                                                                    writing: model.summaries.isBusy(row.id)),
                                              groupCount: model.groups.group(row.id)?.threadIds.count,
                                              marked: mail.marked.contains(row.id))
                                    .id(row.id)
                                    .overlay(alignment: .leading) { RestoredMark(on: mail.justRestored == row.id) }
                                    .offset(x: mail.leaving.contains(row.id) || mail.returning.contains(row.id) ? -80 : 0)
                                    .opacity(mail.leaving.contains(row.id) || mail.returning.contains(row.id) ? 0 : 1)
                                    .transition(.asymmetric(insertion: .identity, removal: .move(edge: .leading).combined(with: .opacity)))
                                    .onTapGesture { mail.selectedId = row.id }
                                    .onTapGesture(count: 2) { model.openThread(row.id) }
                            }
                            ScrollTailSpacer(tail: tail)
                        }
                        .scrollTargetLayout()
                    }
                    .onChange(of: mail.selectedId) { _, id in
                        if let id { withAnimation(.linear(duration: 0.08)) { proxy.scrollTo(id) } }
                    }
                    .vimScroll(tail, proxy: proxy, command: model.scrollCommand) { mail.selectedId }
                    .liveRows(mail.filtered, rows: mail.visibleRows, proxy: proxy)
                }
                .overlay(alignment: .top) { FilteredGlow(filtered: mail.filtered, colors: [Theme.amber.opacity(0), Theme.amber, Theme.amberLight, Theme.amber.opacity(0)]) }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Text(title).font(Theme.mono(15, .semibold)).foregroundStyle(Theme.amber)
            if model.currentTab == 9 && model.link == nil {
                FinishedSwitch()
            }
            if let l = model.link {
                LinkBanner(link: l)
                if mail.searchActive { SearchField(search: mail.searchText) }
            } else if mail.searchActive {
                SearchField(search: mail.searchText)
            } else {
                Text(summaryLine).font(Theme.mono(13)).foregroundStyle(Theme.dimmer)
                if mail.progress.phase == .priority || mail.progress.phase == .backfill {
                    SyncProgressLine()
                }
            }
            Spacer()
            HStack(spacing: 6) {
                Text("M").font(Theme.mono(13, .semibold)).foregroundStyle(Theme.amber)
                Text("tracked ·").font(Theme.mono(13)).foregroundStyle(Theme.dim)
                KeyHint("L", label: "toggle")
                if model.currentTab == 6, !mail.searchActive { FilteredHint(filters: mail.filters, filtered: mail.filtered) }
                Text("│").foregroundStyle(Theme.separator)
                KeyHint("/", label: mail.searchActive ? "⇧↩ all of Gmail" : "search")
            }
        }
        .padding(.horizontal, 20)
        .frame(height: 50)
    }

    private var summaryLine: String {
        let rows = mail.visibleRows
        let unread = rows.filter(\.unread).count
        let tracked = rows.filter { mail.isTracked($0) }.count
        let live = mail.filtered.on ? rows.count { $0.origin == .filtered } : 0, stored = rows.count - live
        var parts = ["\(stored) thread\(stored == 1 ? "" : "s")", "\(unread) unread", "\(tracked) tracked"]
        if live > 0 { parts.insert("\(live) only in Gmail", at: 1) }
        if !mail.pendingIds.isEmpty { parts.append("\(mail.pendingIds.count) change\(mail.pendingIds.count == 1 ? "" : "s") waiting for Gmail") }
        if mail.isStalled, let last = mail.lastFetchAt { parts.append("as of \(Format.clock(last))") }
        return parts.joined(separator: " · ")
    }

    private var columnHeader: some View {
        HStack(spacing: 0) {
            Spacer().frame(width: ListColumns.mark)
            col("WHEN", ListColumns.when)
            col("FROM", ListColumns.from)
            Text(mail.searchActive ? "SUBJECT · MATCH" : "SUBJECT · SUMMARY").frame(maxWidth: .infinity, alignment: .leading)
            col("SESSION", ListColumns.session)
            col("STATUS", ListColumns.state)
        }
        .font(Theme.mono(11.5)).foregroundStyle(Theme.faint).kerning(0.6)
        .padding(.horizontal, 20).frame(height: 28)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
    }

    private func col(_ s: String, _ w: CGFloat) -> some View { Text(s).frame(width: w, alignment: .leading) }

    @ViewBuilder private var emptyState: some View {
        VStack(alignment: .leading, spacing: 10) {
            if mail.searchActive {
                Text("no local match for “\(mail.localQuery)”").foregroundStyle(Theme.dim)
                HStack(spacing: 8) { KeyHint("⇧↩", label: "search all of Gmail for it") }
            } else if mail.progress.phase == .priority {
                Text("downloading your inbox and moss threads…").foregroundStyle(Theme.dim)
            } else if mail.accountState == .ready && mail.lastFetchAt == nil {
                HStack(spacing: 8) { Spinner(); Text("first fetch…").foregroundStyle(Theme.dim) }
            } else {
                Text("nothing here").foregroundStyle(Theme.faint)
            }
            Spacer()
        }
        .font(Theme.mono(13.5))
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SearchField: View {
    @EnvironmentObject private var mail: MailController
    @ObservedObject var search: SearchText
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Text("/").foregroundStyle(Theme.amber)
            TextField("", text: $search.text, prompt: Text("search this Mac · from: to: subject: label: has:attachment").foregroundStyle(Theme.faint))
                .textFieldStyle(.plain)
                .font(Theme.mono(14))
                .foregroundStyle(Theme.bright)
                .focused($focused)
                .onChange(of: search.text) { _, _ in mail.runLocalSearchSoon() }
                .onSubmit { focused = false }
            if !focused { KeyHint("/", label: "edit").font(Theme.mono(12)) }
        }
        .padding(.horizontal, 10).frame(width: 520, height: 30)
        .overlay(Rectangle().stroke(focused ? Theme.amber.opacity(0.7) : Theme.border, lineWidth: 1))
        .onAppear {
            if mail.searchFocusOnAppear { focused = true }
            mail.searchFocusOnAppear = false
        }
        .refocus($focused, on: mail.searchFocusTick, blur: mail.searchBlurTick)
    }
}

extension View {
    /// `/` always puts the cursor back in a search field. The app also takes the cursor out with
    /// `makeFirstResponder(nil)` (↩, esc), which SwiftUI doesn't always notice: the field's focus value can still
    /// say "focused", so setting it again changes nothing. When it already says so, it is cleared and set again.
    func refocus(_ focused: FocusState<Bool>.Binding, on tick: Int, blur: Int) -> some View {
        self
            .onChange(of: tick) { _, _ in
                if focused.wrappedValue {
                    focused.wrappedValue = false
                    DispatchQueue.main.async { focused.wrappedValue = true }
                } else {
                    focused.wrappedValue = true
                }
            }
            .onChange(of: blur) { _, _ in focused.wrappedValue = false }
    }
}

struct SyncProgressLine: View {
    @EnvironmentObject private var mail: MailController
    var body: some View {
        let p = mail.progress
        HStack(spacing: 6) {
            Spinner()
            Text(p.phase == .priority ? "first sync · inbox + moss" : "backfill · 90 days")
            if p.total > 0 { Text("\(p.done)/\(p.total)").foregroundStyle(Theme.text) }
        }
        .font(Theme.mono(12.5)).foregroundStyle(Theme.dimmer)
    }
}

/// A thread's agent session in the SESSION column: which agent, and what it is doing.
struct SessionBadge: Equatable {
    var agent: String
    var state: String
    var busy: Bool

    @MainActor init?(_ sessions: AgentSessions, thread id: String, writing: Bool) {
        guard let s = sessions.session(thread: id) else { return nil }
        agent = s.agent == .claude ? "Claude" : s.agent.title
        busy = writing
        // A session at rest is the normal state (§43.3), so only what runs or waits gets a word.
        state = writing ? "summarizing" : (sessions.needsYou.contains(s.id) ? "needs you" : (sessions.isLive(s) ? "running" : ""))
    }
}

/// One row on the column grid: two lines; the selected row opens to its full summary (up to 4 lines).
struct ThreadRowView: View {
    let row: ThreadRow
    let selected: Bool
    let tracked: Bool
    let pending: Bool
    let me: String
    var status: TrackingState?
    var summary: ThreadSummary?
    var phase: SummaryCenter.Phase?
    var session: SessionBadge?
    /// A parent topic (DESIGN.md §31): how many threads it holds.
    var groupCount: Int?
    /// Link mode: the topic linking from, or a box.
    var linkMark: LinkMark?
    /// Link mode: a thread listed under the group being edited.
    var child = false
    /// Marked with `x` for a batch action (DESIGN.md §35).
    var marked = false

    enum LinkMark { case anchor, checked, unchecked }

    /// Longest name the FROM column shows before cutting with `…`, so a gap always stays before the subject.
    static let fromLimit = 22

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            HStack(spacing: 0) {
                Text(selected ? "›" : " ").foregroundStyle(Theme.amber)
                switch linkMark {
                case .anchor: Text("◆").foregroundStyle(Theme.blue)
                case .checked: Text("▣").foregroundStyle(Theme.amber)
                case .unchecked: Text("□").foregroundStyle(Theme.dim)
                case nil: if writing { Spinner() } else { Text(tracked ? "M" : " ").foregroundStyle(Theme.amber) }
                }
            }
            .font(Theme.mono(14, .semibold))
            .frame(width: ListColumns.mark, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                Text(Format.when(row.lastDate)).foregroundStyle(row.unread ? Theme.bright : Theme.text)
                if row.hasAttachment { Text("📎").font(Theme.mono(11)).foregroundStyle(Theme.faint) }
            }
            .frame(width: ListColumns.when, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                Text(Self.cut(fromLabel)).font(Theme.mono(14, row.unread ? .semibold : .regular))
                    .foregroundStyle(row.unread ? Theme.bright : Theme.text).lineLimit(1)
                if let groupCount {
                    Text("◆ \(groupCount) topics").font(Theme.mono(12.5, .semibold)).foregroundStyle(Theme.blue)
                } else {
                    Text(row.messageCount == 1 ? "1 message" : "\(row.messageCount) messages")
                        .font(Theme.mono(12.5)).foregroundStyle(Theme.dimmer)
                }
            }
            .padding(.trailing, 14)
            .frame(width: ListColumns.from, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    if child { Text("└").foregroundStyle(Theme.faint) }
                    if groupCount != nil {
                        // The parent's title is written by its agent: blue, so it never reads as an email subject.
                        Text(row.subject.isEmpty ? "(no subject)" : row.subject)
                            .font(Theme.mono(14, .semibold)).foregroundStyle(Theme.blue).lineLimit(1)
                    } else {
                        Text(row.subject.isEmpty ? "(no subject)" : row.subject)
                            .font(Theme.mono(14, row.unread ? .semibold : .medium))
                            .foregroundStyle(row.unread ? Theme.bright : Theme.text).lineLimit(1)
                    }
                }
                line2
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                if let session {
                    Text("◆ " + session.agent).foregroundStyle(session.busy ? Theme.amber : Theme.dim)
                    Text(session.state).font(Theme.mono(12.5))
                        .foregroundStyle(session.busy ? Theme.amberLight : (session.state == "ready" ? Theme.dimmer : Theme.faint))
                }
            }
            .font(Theme.mono(13))
            .padding(.leading, 14)
            .frame(width: ListColumns.session, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                if row.origin == .filtered {
                    FilteredTag(id: row.id, selected: selected)
                } else if pending {
                    StateTag(text: "WAITING FOR GMAIL", fg: Theme.dim, bg: Theme.panelRaised, border: Theme.separator)
                } else if let status {
                    StatusTagView(status: status.status)
                    TimelineView(.periodic(from: .now, by: 30)) { ctx in
                        Text(StatusStyle.detail(status, now: ctx.date)).font(Theme.mono(12.5))
                            .foregroundStyle(status.status == .followUp ? Theme.redSoft : Theme.dimmer).lineLimit(1)
                    }
                } else if tracked {
                    StateTag(text: "TRACKED", fg: Theme.amber, bg: Color(hex: 0x2A2112), border: nil)
                }
            }
            .frame(width: ListColumns.state, alignment: .leading)
        }
        .font(Theme.mono(14))
        .opacity(linkMark == .anchor ? 0.5 : (row.origin == .filtered && !selected ? 0.72 : 1))
        .padding(.horizontal, 20).padding(.vertical, 13)
        .background(marked ? Color(hex: selected ? 0x332712 : 0x241B0C) : (selected ? Theme.panelRaised.opacity(0.55) : Color.clear))
        .overlay(alignment: .leading) {
            if marked {
                Rectangle().fill(Theme.amber).frame(width: 4)
            } else if groupCount != nil {
                Rectangle().fill(Theme.blue.opacity(0.7)).frame(width: 3)
            }
        }
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.rowBorder).frame(height: 1) }
        .contentShape(Rectangle())
    }

    private var writing: Bool { phase == .writing || phase == .queued }

    static func cut(_ s: String) -> String {
        s.count > fromLimit ? String(s.prefix(fromLimit)).trimmingCharacters(in: .whitespaces) + "…" : s
    }

    private var fromLabel: String {
        if row.lastFromEmail == me { return "you" }
        return row.lastFrom.isEmpty ? row.participants : row.lastFrom
    }

    /// Line 2: the summary being written, the summary, a failed summary, or the snippet.
    @ViewBuilder private var line2: some View {
        if writing {
            WritingLine(queued: phase == .queued).font(Theme.mono(13))
        } else if let summary {
            let stale = summary.coversDate.map { row.lastDate.timeIntervalSince($0) > 1 } ?? false
            (Text("✦ ").foregroundStyle(Theme.amber.opacity(0.85))
                + Text(selected ? summary.full : summary.headline).foregroundStyle(selected ? Theme.text : Theme.dim)
                + Text(stale ? "  · before the latest message" : "").foregroundStyle(Theme.faint))
                .font(Theme.mono(13)).lineSpacing(4)
                .lineLimit(selected ? 4 : 1)
                .fixedSize(horizontal: false, vertical: selected)
        } else if case .failed(let why) = phase {
            (Text("summary failed · \(why) · ").foregroundStyle(Theme.redSoft) + Text("⇧S retry").foregroundStyle(Theme.dim))
                .font(Theme.mono(13)).lineLimit(1)
        } else if groupCount != nil {
            Text("an agent writes this topic's title and description · ⇧S if it hasn't started")
                .font(Theme.mono(13)).foregroundStyle(Theme.faint).lineLimit(1)
        } else {
            let you = row.lastFromEmail == me
            (Text(you ? "you: " : "").foregroundStyle(Theme.faint) + Text(row.snippet).foregroundStyle(Theme.dim))
                .font(Theme.mono(13)).lineLimit(1)
        }
    }
}

struct StateTag: View {
    let text: String
    let fg: Color
    let bg: Color
    let border: Color?
    var body: some View {
        Text(text)
            .font(Theme.mono(11.5, .semibold)).kerning(0.5)
            .foregroundStyle(fg)
            .padding(.horizontal, 8).padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 4).fill(bg))
            .overlay { if let border { RoundedRectangle(cornerRadius: 4).stroke(border, lineWidth: 1) } }
    }
}

struct Spinner: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.12)) { ctx in
            let frames = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"]
            let i = Int(ctx.date.timeIntervalSinceReferenceDate / 0.12) % frames.count
            Text(frames[i]).foregroundStyle(Theme.amber)
        }
    }
}

/// The red NOT FETCHING banner under the tab bar (DESIGN.md §23.11, screen FetchStalled).
struct StalledBanner: View {
    @EnvironmentObject private var mail: MailController

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            VStack(alignment: .leading, spacing: 6) { if mail.signInEnded { ended } else {
                HStack(spacing: 10) {
                    Text("⚠ NOT FETCHING").font(Theme.mono(14, .semibold)).foregroundStyle(Theme.red)
                    if let last = mail.lastFetchAt {
                        Text("last successful fetch \(Format.ago(last, now: ctx.date)) (\(Format.clock(last))) · new mail may be missing")
                            .foregroundStyle(Theme.text)
                    }
                    Spacer()
                    KeyHint("⌘R", label: "retry now")
                    KeyHint("esc", label: "hide banner")
                }
                HStack(spacing: 10) {
                    Text("CAUSE").font(Theme.mono(11.5)).foregroundStyle(Theme.redSoft).frame(width: 90, alignment: .leading)
                    Text(mail.stallCause).foregroundStyle(Theme.red)
                }
                HStack(spacing: 10) {
                    Text("STILL WORKS").font(Theme.mono(11.5)).foregroundStyle(Theme.redSoft).frame(width: 90, alignment: .leading)
                    Text("mail on this Mac · archive and labels apply here and go to Gmail when fetching resumes")
                        .foregroundStyle(Theme.dim)
                }
            } }
            .font(Theme.mono(13))
            .padding(.horizontal, 20).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.redBackground)
            .overlay(alignment: .bottom) { Rectangle().fill(Color(hex: 0x6B2620)).frame(height: 1) }
        }
    }

    @ViewBuilder private var ended: some View {
        HStack(spacing: 10) {
            Text("⚠ GOOGLE ENDED THE SIGN-IN").font(Theme.mono(14, .semibold)).foregroundStyle(Theme.red)
            Text(mail.account?.email ?? "").foregroundStyle(Theme.text).lineLimit(1)
            Spacer()
            KeyHint("⌘R", label: mail.signingInAgain ? "waiting for Google…" : "sign in again")
            KeyHint("esc", label: "hide banner")
        }
        Text("mail on this Mac stays readable · new mail waits at Google").foregroundStyle(Theme.dim)
    }
}

/// The highlight on a row `u` just brought back: an amber tint and an edge bar that fade out (DESIGN.md §23.3).
private struct RestoredMark: View {
    let on: Bool

    var body: some View {
        HStack(spacing: 0) {
            Rectangle().fill(Theme.amber).frame(width: 3)
            Rectangle().fill(Theme.amber.opacity(0.14))
        }
        .opacity(on ? 1 : 0)
        .allowsHitTesting(false)
    }
}
