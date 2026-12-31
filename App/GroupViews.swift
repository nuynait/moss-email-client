import MossMailCore
import SwiftUI

/// Link mode's header (DESIGN.md §31): what is being linked and the keys.
struct LinkBanner: View {
    @EnvironmentObject private var model: AppModel
    let link: LinkMode

    var body: some View {
        HStack(spacing: 10) {
            Text("◆ LINK RELATED").font(Theme.mono(12.5, .semibold)).foregroundStyle(Theme.blue)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 3).fill(Color(hex: 0x14222E)))
            Text(model.subject(link.anchor)).font(Theme.mono(13.5, .semibold)).foregroundStyle(Theme.bright)
                .lineLimit(1).frame(maxWidth: 380, alignment: .leading)
            Text("· \(count) checked").font(Theme.mono(13)).foregroundStyle(count > 0 ? Theme.amber : Theme.dimmer)
            KeyHint("l", label: "check")
            KeyHint("o", label: "look")
            KeyHint("↩", label: link.editing == nil ? "link" : "save")
            KeyHint("esc", label: "cancel")
        }
        .font(Theme.mono(12.5))
    }

    private var count: Int {
        let kids = Set(link.editing.flatMap { model.groups.group($0)?.threadIds } ?? [])
        return link.checked.filter { !kids.contains($0) }.count + (link.editing == nil ? 0 : link.checked.filter(kids.contains).count)
    }
}

/// The list in link mode: the topic linking from (greyed, on top), the edited group's threads under it, then the
/// tab's other topics, each with a box.
struct LinkList: View {
    @EnvironmentObject private var model: AppModel
    @StateObject private var tail = ScrollTail()
    @EnvironmentObject private var mail: MailController
    /// Redraws when the selection moves (mail.selectedId lives there, not in the mail's own changes).
    @EnvironmentObject private var selection: ListSelection
    @EnvironmentObject private var found: ListFind

    var body: some View {
        let items = model.linkItems()
        let checked = model.link?.checked ?? []
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(items) { item in
                        let row = item.row
                        let mark: ThreadRowView.LinkMark = item.role == .anchor ? .anchor : (checked.contains(row.id) ? .checked : .unchecked)
                        ThreadRowView(row: row, selected: row.id == mail.selectedId, tracked: model.isTracked(row.id),
                                      pending: false, me: mail.account?.email ?? "",
                                      status: model.isTracked(row.id) ? model.tracking.state(row.id) : nil,
                                      summary: model.summaries.summary(row.id), phase: nil, session: nil,
                                      groupCount: model.groups.group(row.id)?.threadIds.count,
                                      linkMark: mark, child: item.role == .child,
                                      find: found.row(row.id, current: row.id == mail.selectedId))
                            .id(row.id)
                            .onTapGesture { mail.selectedId = row.id }
                        if item.role == .anchor || (item.role == .child && items.firstIndex(where: { $0.id == item.id }).map { $0 + 1 < items.count && items[$0 + 1].role == .other } == true) {
                            if item.role == .child || model.link?.editing == nil {
                                HStack(spacing: 10) {
                                    Text("OTHER TOPICS ON THIS TAB").font(Theme.mono(11.5, .semibold)).foregroundStyle(Theme.faint).kerning(0.6)
                                    Rectangle().fill(Theme.border).frame(height: 1)
                                }
                                .padding(.horizontal, 20).padding(.vertical, 8)
                            }
                        }
                    }
                    ScrollTailSpacer(tail: tail)
                }
            }
            .onChange(of: mail.selectedId) { _, id in
                if let id { withAnimation(.linear(duration: 0.08)) { proxy.scrollTo(id) } }
            }
            .vimScroll(tail, proxy: proxy, command: model.scrollCommand) { mail.selectedId }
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
            Text("· \(count) threads").font(Theme.mono(13)).foregroundStyle(Theme.dimmer)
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
