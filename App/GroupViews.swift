import MossMailCore
import SwiftUI

/// The card in the Terminal look: the topics that become one, first the one `l` was pressed on (DESIGN.md §31, §47).
struct TerminalLinkCard: View {
    @EnvironmentObject private var model: AppModel
    let link: LinkMode

    private static let line: CGFloat = 24

    var body: some View {
        let ids = (link.editing == nil ? [link.anchor] : []) + link.checked
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Text("◆ " + title).font(Theme.mono(12.5, .semibold)).foregroundStyle(Theme.blue)
                if link.editing == nil, link.checked.isEmpty { Text("check the topics about the same matter with l").foregroundStyle(Theme.dimmer) }
                if link.waiting { Spinner(); Text("links after the download").foregroundStyle(Theme.amber) }
                else if link.editing != nil || !link.checked.isEmpty { KeyHint("↩", label: model.linkHint.lowercased()).fixedSize().onTapGesture { model.finishLink() } }
                Spacer(minLength: 0)
            }
            if ids.count > 6 {
                ScrollViewReader { proxy in
                    ScrollView { members(ids) }.frame(height: Self.line * 5.6)
                        .onAppear { proxy.scrollTo(ids.last, anchor: .bottom) }
                        .onChange(of: ids) { old, now in if now.count > old.count { proxy.scrollTo(now.last, anchor: .bottom) } }
                }
            } else { members(ids) }
        }
        .font(Theme.mono(13)).lineLimit(1)
        .padding(.horizontal, 20).padding(.vertical, 10)
        .background(Color(hex: 0x0F1922))
        .overlay(alignment: .leading) { Rectangle().fill(Theme.blue.opacity(0.7)).frame(width: 3) }
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
    }

    private var title: String {
        if link.editing != nil { return model.linkTakesApart ? "THE TOPIC IS TAKEN APART" : "THESE STAY ONE TOPIC" }
        return link.checked.isEmpty ? "LINK RELATED TOPICS" : "THESE BECOME ONE TOPIC"
    }

    private func members(_ ids: [String]) -> some View {
        VStack(spacing: 0) { ForEach(ids, id: \.self) { member($0).id($0) } }
    }

    private func member(_ id: String) -> some View {
        let row = model.linkRow(id), topics = model.groups.group(id)?.threadIds.count, start = link.editing == nil && id == link.anchor
        return HStack(spacing: 10) {
            Text(start ? "◆" : "▣").foregroundStyle(start ? Theme.blue : Theme.amber)
            Text(row?.subject ?? "(no subject)").foregroundStyle(topics == nil ? Theme.bright : Theme.blue)
            Text(topics.map { "\($0) topics" } ?? row.map { $0.lastFrom.isEmpty ? $0.participants : $0.lastFrom } ?? "").foregroundStyle(Theme.dimmer)
            switch model.far(id) {
            case .coming: Spinner(); Text("downloading").foregroundStyle(Theme.amber)
            case .failed(let why): Text("not downloaded · \(why)").foregroundStyle(Theme.redSoft)
            default: EmptyView()
            }
            // On the left: the panel stands over the right end.
            if start { Text("· started here").foregroundStyle(Theme.dimmer) } else {
                Text("×").foregroundStyle(Theme.dim).padding(.horizontal, 6).contentShape(Rectangle()).onTapGesture { model.toggleLink(id) }.help("take it out (l on its row)")
            }
            Spacer(minLength: 0)
        }
        .frame(height: Self.line)
    }
}

/// The list in link mode: the edited group's threads, what was checked on other pages, then the tab's topics, or what a
/// search of all mail found; each with a box.
struct LinkList: View {
    @EnvironmentObject private var model: AppModel
    @StateObject private var tail = ScrollTail()
    @EnvironmentObject private var mail: MailController
    /// Redraws when the selection moves (mail.selectedId lives there, not in the mail's own changes).
    @EnvironmentObject private var selection: ListSelection
    @EnvironmentObject private var found: ListFind
    @ObservedObject var results: MailResults

    var body: some View {
        let items = model.linkItems(), checked = model.link?.checked ?? [], inMail = model.linkInMail
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                        VStack(spacing: 0) {
                            if i == 0 || items[i - 1].role != item.role { heading(item.role, items.count { $0.role == item.role }) }
                            row(item, checked: checked.contains(item.id), inMail: inMail)
                        }
                        .id(item.id)
                    }
                    ending(items, inMail)
                    ScrollTailSpacer(tail: tail)
                }
            }
            .onAppear { if let id = mail.selectedId, id != items.first?.id { proxy.scrollTo(id) } }
            .onChange(of: mail.selectedId) { _, id in
                if let id { withAnimation(.linear(duration: 0.08)) { proxy.scrollTo(id) } }
            }
            .vimScroll(tail, proxy: proxy, command: model.scrollCommand) { mail.selectedId }
        }
        .id(inMail)
    }

    private func row(_ item: LinkItem, checked: Bool, inMail: Bool) -> some View {
        let row = item.row, atCursor = row.id == mail.selectedId, tracked = mail.isTracked(row)
        return ThreadRowView(row: row, selected: atCursor, tracked: tracked, pending: false, me: mail.account?.email ?? "",
                             status: tracked ? model.tracking.state(row.id) : nil,
                             summary: inMail ? nil : model.summaries.summary(row.id), phase: nil, session: nil,
                             groupCount: model.groups.group(row.id)?.threadIds.count,
                             linkMark: checked ? .checked : .unchecked, child: item.role == .child,
                             find: inMail ? results.current?.finder.map { RowFind(finder: $0) } : found.row(row.id, current: atCursor),
                             far: item.far, place: item.place)
            .onTapGesture { mail.selectedId = row.id }
    }

    private func heading(_ role: LinkItem.Role, _ count: Int) -> some View {
        let title: String = switch role {
        case .child: "IN THIS TOPIC"
        case .elsewhere: "FROM OTHER PAGES"
        case .other: AppModel.tabNames[model.currentTab - 1].uppercased()
        case .found: results.current?.place == .gmail ? "ALREADY ON THIS MAC" : "FOUND IN ALL MAIL"
        case .foundInGmail: "ONLY IN GMAIL"
        }
        return HStack(spacing: 10) {
            Text("\(title) · \(count)").font(Theme.mono(11.5, .semibold)).foregroundStyle(Theme.faint).kerning(0.6)
            Rectangle().fill(Theme.border).frame(height: 1)
        }
        .padding(.horizontal, 20).padding(.vertical, 8)
    }

    @ViewBuilder private func ending(_ items: [LinkItem], _ inMail: Bool) -> some View {
        Group {
            if !inMail {
                HStack(spacing: 10) {
                    if !items.contains(where: { $0.role == .other }) { Text("no other topics here").foregroundStyle(Theme.dimmer) }
                    KeyHint("⌘F", "tab", label: "not here? search all mail").onTapGesture { model.findInMail() }
                }
            } else if let s = results.current {
                let part = s.order.first.flatMap { s.parts[$0] }
                if let e = part?.error { Text("Gmail search failed: \(e)").foregroundStyle(Theme.red) }
                else if part?.signedOut == true { Text("Gmail can't be asked until you sign in again").foregroundStyle(Theme.red) }
                else if s.running { HStack(spacing: 10) { Spinner(); Text("asking Gmail…").foregroundStyle(Theme.dimmer); KeyHint(".", label: "stop") } }
                else {
                    HStack(spacing: 10) {
                        if items.isEmpty { Text(s.place == .gmail ? "nothing in Gmail matches" : "nothing on this Mac matches").foregroundStyle(Theme.dimmer) }
                        if s.place == .mac { KeyHint("⇧↩", label: "search all of Gmail").onTapGesture { model.enterGmail(s.query) } }
                    }
                }
            } else { Text("find topics in all your mail · what you checked stays checked").foregroundStyle(Theme.dimmer) }
        }
        .font(Theme.mono(13)).padding(.horizontal, 20).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Over a topic that is looked into while linking.
struct TerminalLinkInside: View {
    @EnvironmentObject private var model: AppModel
    let id: String

    var body: some View {
        if let link = model.link {
            HStack(spacing: 12) {
                Text("◆ LINKING").font(Theme.mono(12.5, .semibold)).foregroundStyle(Theme.blue)
                Text(link.checked.contains(id) ? "▣ checked" : "□ not checked").foregroundStyle(link.checked.contains(id) ? Theme.amber : Theme.dim)
                KeyHint("l", label: link.checked.contains(id) ? "uncheck, and back" : "check, and back").onTapGesture { model.toggleLinkInside(id) }
                KeyHint("esc", label: "back to linking")
                Spacer(minLength: 0)
            }
            .font(Theme.mono(13)).padding(.horizontal, 20).frame(height: 32).background(Color(hex: 0x0F1922))
        }
    }
}

/// `o` on a parent topic: the parent's title, description, status and session on top, its threads below with
/// their own statuses, most recent activity first.
struct GroupView: View {
    @EnvironmentObject private var model: AppModel
    @StateObject private var tail = ScrollTail()
    @EnvironmentObject private var mail: MailController
    @EnvironmentObject private var found: ListFind
    let state: GroupViewState

    var body: some View {
        let gid = state.gid
        let kids = model.groups.children(gid)
        let sel = max(0, min(kids.count - 1, state.row))
        VStack(spacing: 0) {
            if model.link != nil { TerminalLinkInside(id: gid) }
            header(gid, count: kids.count)
            briefing(gid)
            columns
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(kids.enumerated()), id: \.element.id) { i, row in
                            ThreadRowView(row: row, selected: i == sel, tracked: mail.isTracked(row),
                                          pending: mail.pendingIds.contains(row.id), me: mail.account?.email ?? "",
                                          status: mail.isTracked(row) ? model.tracking.state(row.id) : nil,
                                          summary: model.summaries.summary(row.id), phase: nil, session: nil,
                                          find: found.row(row.id, current: i == sel))
                                .id(row.id)
                                .onTapGesture { model.groupView?.row = i }
                                .onTapGesture(count: 2) { model.openThread(row.id) }
                        }
                        ScrollTailSpacer(tail: tail)
                    }
                }
                .onChange(of: state.row) { _, _ in
                    if kids.indices.contains(sel) { withAnimation(.linear(duration: 0.08)) { proxy.scrollTo(kids[sel].id) } }
                }
                .vimScroll(tail, proxy: proxy, command: model.scrollCommand) { kids.indices.contains(sel) ? kids[sel].id : nil }
            }
        }
    }

    private func header(_ gid: String, count: Int) -> some View {
        let g = model.groups.group(gid)
        return HStack(spacing: 14) {
            Text("◆ TOPIC").font(Theme.mono(15, .semibold)).foregroundStyle(Theme.blue)
            Text(g?.title ?? model.subject(gid)).font(Theme.mono(15, .semibold)).foregroundStyle(Theme.bright).lineLimit(1)
            Text("· \(count) threads").font(Theme.mono(13)).foregroundStyle(Theme.dimmer).fixedSize()
            if model.hub.inAll { TerminalAccountName(model).font(Theme.mono(13, .semibold)).fixedSize() }
            if let st = model.tracking.state(gid) { StatusTagView(status: st.status) }
            Spacer()
            KeyHint("l", label: "edit links")
            KeyHint("esc", label: "back")
        }
        .padding(.horizontal, 20).frame(height: 50)
    }

    private func briefing(_ gid: String) -> some View {
        let g = model.groups.group(gid)
        let phase = model.summaries.phase(gid)
        let badge = SessionBadge(mail.sessions, thread: gid, writing: model.summaries.isBusy(gid))
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                Text("✦ ABOUT").font(Theme.mono(11.5, .semibold)).foregroundStyle(Theme.amber).frame(width: 90, alignment: .leading)
                if phase == .writing || phase == .queued {
                    WritingLine(queued: phase == .queued)
                } else if let full = g?.full {
                    Text(full).foregroundStyle(Theme.text).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                } else if case .failed(let why) = phase {
                    Text("failed · \(why) · ⇧S retry").foregroundStyle(Theme.redSoft)
                } else {
                    Text("no description yet · ⇧S").foregroundStyle(Theme.dimmer)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 12) {
                Text("STATUS").font(Theme.mono(11.5, .semibold)).foregroundStyle(Theme.faint).frame(width: 90, alignment: .leading)
                if let st = model.tracking.state(gid) {
                    Text(StatusStyle.detail(st)).foregroundStyle(Theme.dim)
                    Text("· from its tracked threads · t d p change every one").foregroundStyle(Theme.faint)
                } else {
                    Text("no tracked thread · L on one below tracks it").foregroundStyle(Theme.dimmer)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 12) {
                Text("SESSION").font(Theme.mono(11.5, .semibold)).foregroundStyle(Theme.faint).frame(width: 90, alignment: .leading)
                if let badge {
                    Text("◆ \(badge.agent) · \(badge.state)").foregroundStyle(Theme.dim)
                    Text("· shared by every thread of this topic").foregroundStyle(Theme.faint)
                } else {
                    Text("none").foregroundStyle(Theme.dimmer)
                }
                Spacer(minLength: 0)
            }
        }
        .font(Theme.mono(13))
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(Color(hex: 0x10171E))
        .overlay(alignment: .leading) { Rectangle().fill(Theme.blue.opacity(0.7)).frame(width: 3) }
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
    }

    private var columns: some View {
        HStack(spacing: 0) {
            Spacer().frame(width: ListColumns.mark)
            Text("WHEN").frame(width: ListColumns.when, alignment: .leading)
            Text("FROM").frame(width: ListColumns.from, alignment: .leading)
            Text("SUBJECT · SUMMARY").frame(maxWidth: .infinity, alignment: .leading)
            Text("").frame(width: ListColumns.session, alignment: .leading)
            Text("STATUS").frame(width: ListColumns.state, alignment: .leading)
        }
        .font(Theme.mono(11.5)).foregroundStyle(Theme.faint).kerning(0.6)
        .padding(.horizontal, 20).frame(height: 28)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
    }
}

/// A yes/no question in a bar above the key hints.
struct QuestionBar: View {
    let question: Question
    var body: some View {
        HStack(spacing: 12) {
            Text(question.text).font(Theme.mono(13.5, .semibold)).foregroundStyle(Theme.orange)
            Text(question.detail).foregroundStyle(Theme.text)
            Spacer()
            KeyHint("y", label: "yes")
            Text("any other key: no").foregroundStyle(Theme.dimmer)
        }
        .font(Theme.mono(13))
        .padding(.horizontal, 20).padding(.vertical, 10)
        .background(Color(hex: 0x2E1A0D))
        .overlay(alignment: .top) { Rectangle().fill(Theme.orange.opacity(0.7)).frame(height: 1) }
    }
}

/// 9:finished: which finished status is listed; `v` switches.
struct FinishedSwitch: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HStack(spacing: 6) {
            ForEach(TrackStatus.finished, id: \.self) { s in
                let on = model.finishedKind == s
                Text("\(s.tag) \(model.tracking.count(s))")
                    .font(Theme.mono(12.5, .semibold))
                    .foregroundStyle(on ? StatusStyle.colors(s).fg : Theme.faint)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 3).fill(on ? StatusStyle.colors(s).bg : .clear))
                    .overlay(RoundedRectangle(cornerRadius: 3).stroke(on ? StatusStyle.colors(s).fg.opacity(0.5) : Theme.separator, lineWidth: 1))
            }
            KeyHint("v", label: "switch").font(Theme.mono(12.5))
        }
    }
}
