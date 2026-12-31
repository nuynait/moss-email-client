import AppKit
import MossMailCore
import SwiftUI

// A linked topic and link mode in the Mail look (DESIGN.md §31, §41).

/// A linked topic (`o` on a topic of linked threads): its title, the agent's description, its status and shared
/// agent session, then its threads, newest first. A click opens a thread; esc in the thread comes back here.
struct MailTopicPane: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController
    @EnvironmentObject private var look: LookPrefs
    @EnvironmentObject private var found: ListFind
    @StateObject private var tail = ScrollTail()
    let state: GroupViewState

    var body: some View {
        let gid = state.gid
        let kids = model.groups.children(gid)
        let sel = max(0, min(kids.count - 1, state.row))
        let me = mail.account?.email ?? ""
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    Section {
                        VStack(alignment: .leading, spacing: 14) {
                            header(gid, kids: kids)
                            card(gid, kids: kids)
                        }
                        .padding(.bottom, 6)
                        MSectionLabel(text: "Threads", count: kids.count).padding(.horizontal, -12)
                        ForEach(Array(kids.enumerated()), id: \.element.id) { i, row in
                            let tracked = mail.isTracked(row)
                            MailRow(row: row, selected: false, keyCursor: i == sel, me: me, tracked: tracked,
                                    pending: mail.pendingIds.contains(row.id),
                                    status: tracked ? model.tracking.state(row.id) : nil,
                                    summary: model.summaries.summary(row.id), phase: model.summaries.phase(row.id),
                                    find: found.row(row.id, current: i == sel))
                                .idBelowPinnedBar(row.id)
                                .padding(.bottom, 2)
                                .onTapGesture {
                                    model.groupView?.row = i
                                    model.openThread(row.id)
                                }
                                .help("Open this thread (o) · esc comes back to the topic")
                                .contextMenu { MailRowMenu(id: row.id) }
                        }
                        ScrollTailSpacer(tail: tail)
                    } header: {
                        actions(gid, kids: kids)
                    }
                }
                .padding(.horizontal, 32).padding(.bottom, 24)
                .frame(maxWidth: 980)
                .frame(maxWidth: .infinity)
                .animation(MS.spring, value: kids.map(\.id))
            }
            .onChange(of: state.row) { _, _ in
                if kids.indices.contains(sel) { withAnimation(MS.quick) { proxy.scrollTo(kids[sel].id) } }
            }
            .vimScroll(tail, proxy: proxy, command: model.scrollCommand) { kids.indices.contains(sel) ? kids[sel].id : nil }
        }
    }

    // MARK: actions

    private func actions(_ gid: String, kids: [ThreadRow]) -> some View {
        let tracked = kids.filter(mail.isTracked)
        let allTracked = !kids.isEmpty && tracked.count == kids.count
        let open = model.tracking.targets(gid)
        return HStack(spacing: 6) {
            if !look.showList || AppModel.mailbox(forTab: model.currentTab) == nil {
                MButton(MailTabs.titles[max(0, min(MailTabs.titles.count - 1, model.currentTab - 1))], icon: "chevron.left",
                        help: "Back to the list (esc)") { close(gid) }
                Rectangle().fill(MS.line2).frame(width: 1, height: 18).padding(.horizontal, 2)
            }
            MButton("Archive All", icon: "archivebox", help: "Archive every thread of this topic; open tracked ones ask Done or Cancelled (e on the list)") {
                model.archiveTracked(gid)
                close(gid)
            }
            MButton(allTracked ? "Untrack All" : "Track All", icon: allTracked ? "bookmark.slash" : "bookmark",
                    help: allTracked ? "Stop tracking every thread of this topic (L on the list)" : "Track every thread of this topic (L on the list)") {
                if allTracked {
                    model.toggleTracked(gid)
                } else {
                    for k in kids where !mail.isTracked(k) { mail.toggleMoss(k.id) }
                    mail.notice = "tracked · all \(kids.count) threads of this topic"
                }
            }
            if !tracked.isEmpty && !open.isEmpty {
                MTMenuButton(title: "Defer", icon: "clock", help: "Keep waiting for a reply on every open thread until a date (d)") { close in
                    MailThreadDeferMenu(id: gid, close: close)
                }
            }
            MButton("Edit Links", icon: "link", help: "Add or take out threads (l)") {
                model.groupView = nil
                model.startLink(gid)
            }
            MTMenuButton(title: "", icon: "ellipsis", help: "More actions", chevron: false) { close in
                MTMenuItem(title: "Write the Description Again", icon: "sparkle", key: "⇧S") { close(); model.summarize(gid) }
                if let first = kids.first {
                    MTMenuItem(title: "Open the Newest Thread", icon: "arrow.up.right.square", key: "o") {
                        close()
                        model.groupView?.row = 0
                        model.openThread(first.id)
                    }
                }
                MTMenuItem(title: "Mark All as Read", icon: "envelope.open", key: "⇧I") {
                    close()
                    model.markTopicRead(gid)
                }
                MTMenuDivider()
                MTMenuItem(title: "Undo", icon: "arrow.uturn.backward", key: "u") { close(); mail.undo() }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MS.bg)
    }

    private func close(_ gid: String) {
        model.groupView = nil
        mail.selectedId = gid
    }

    // MARK: header

    private func header(_ gid: String, kids: [ThreadRow]) -> some View {
        let g = model.groups.group(gid)
        let messages = kids.reduce(0) { $0 + $1.messageCount }
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 5) {
                Image(systemName: "link").font(MS.font(10, .bold))
                Text("LINKED TOPIC · \(kids.count) THREADS").kerning(0.4)
            }
            .font(MS.font(11, .bold)).foregroundStyle(MS.accent)
            Text(g?.title ?? kids.first?.subject ?? model.subject(gid))
                .font(MS.headline).foregroundStyle(MS.ink).kerning(-0.3)
                .lineSpacing(2).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                if let st = model.tracking.state(gid) { StatusChip(status: st.status) }
                Text(people(kids)).foregroundStyle(MS.muted).lineLimit(1)
                Text("· \(messages) message\(messages == 1 ? "" : "s")").foregroundStyle(MS.faint).fixedSize()
            }
            .font(MS.body)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func people(_ kids: [ThreadRow]) -> String {
        var names: [String] = []
        for k in kids {
            for n in k.participants.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) where !n.isEmpty && !names.contains(n) {
                names.append(n)
            }
        }
        let shown = names.prefix(5).joined(separator: ", ")
        return names.count > 5 ? shown + ", \(names.count - 5) more" : shown
    }

    // MARK: card

    private func card(_ gid: String, kids: [ThreadRow]) -> some View {
        let g = model.groups.group(gid)
        let phase = model.summaries.phase(gid)
        let badge = SessionBadge(mail.sessions, thread: gid, writing: model.summaries.isBusy(gid))
        return VStack(alignment: .leading, spacing: 12) {
            row("Status") {
                if let st = model.tracking.state(gid) {
                    Text(StatusStyle.detail(st).capitalizedFirst).foregroundStyle(st.status == .followUp ? MS.danger : MS.ink2)
                    Text("· from its tracked threads").foregroundStyle(MS.faint)
                } else {
                    Text("No tracked thread").foregroundStyle(MS.muted)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                MailAILabel(text: "About").frame(width: 80, alignment: .leading)
                VStack(alignment: .leading, spacing: 4) {
                    if phase == .writing || phase == .queued {
                        MSWritingLine(text: "Writing the topic's title and description…", queued: phase == .queued).font(MS.body)
                    } else if let g, let full = g.full {
                        HStack(spacing: 8) {
                            Text(byline(g)).foregroundStyle(MS.muted).lineLimit(1)
                            refresh(gid, title: "Refresh")
                        }
                        .font(MS.small)
                        Text(full).foregroundStyle(MS.ink2).lineSpacing(4).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .transition(.opacity)
                    } else if case .failed(let why) = phase {
                        HStack(spacing: 8) {
                            Text("Failed · \(why)").foregroundStyle(MS.danger).lineLimit(2)
                            refresh(gid, title: "Try Again")
                        }
                    } else {
                        HStack(spacing: 8) {
                            Text("No description yet").foregroundStyle(MS.muted)
                            MButton("Write It", icon: "sparkle", kind: .soft, help: "An agent writes the topic's title and description (⇧S)") {
                                model.summarize(gid)
                            }
                            .padding(.vertical, -5)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 18)
            row("Agent") {
                if let badge {
                    Text(badge.agent).foregroundStyle(MS.ink2)
                    Text("·").foregroundStyle(MS.faint)
                    Text(badge.state).foregroundStyle(badge.busy ? MS.ai : (badge.state == "ready" ? MS.ok : MS.muted))
                    Text("· shared by every thread of this topic").foregroundStyle(MS.faint).lineLimit(1)
                } else {
                    Text("None yet · writing the description starts one").foregroundStyle(MS.muted)
                }
            }
        }
        .font(MS.body)
        .padding(.vertical, 14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(MS.card))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(MS.line, lineWidth: 1))
        .animation(MS.spring, value: phase == .writing || phase == .queued)
    }

    private func byline(_ g: ThreadGroup) -> String {
        let a = g.agent.flatMap(AgentSessionRecord.Agent.init)
        let modelName = a.flatMap { a in AgentCatalog.models(for: a).first { $0.id == g.model }?.label } ?? g.model
        return (["by " + (a?.title ?? "an agent"), modelName].compactMap { $0 } + [Format.full(g.summarizedAt ?? g.updatedAt)])
            .joined(separator: " · ")
    }

    private func refresh(_ gid: String, title: String) -> some View {
        Button { model.summarize(gid) } label: {
            HStack(spacing: 3) {
                Image(systemName: "arrow.clockwise").font(MS.font(10, .semibold))
                Text(title)
            }
            .font(MS.small).foregroundStyle(MS.accent)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help("Write the title and description again (⇧S)")
    }

    private func row<C: View>(_ label: String, @ViewBuilder _ content: () -> C) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(label).font(MS.font(12, .medium)).foregroundStyle(MS.muted).frame(width: 80, alignment: .leading)
            HStack(spacing: 6) { content() }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18)
    }
}

// MARK: link mode

/// Link mode (`l`) in the list: a banner with Cancel and Link (or Save), the topic it started from greyed on top,
/// then the topics with check boxes. A click checks or unchecks a topic.
struct MailLinkList: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController
    /// Redraws when the selection moves (mail.selectedId lives there, not in the mail's own changes).
    @EnvironmentObject private var selection: ListSelection
    @EnvironmentObject private var found: ListFind

    var body: some View {
        let items = model.linkItems()
        let link = model.link
        let checked = link?.checked ?? []
        let me = mail.account?.email ?? ""
        let anchors = items.filter { $0.role == .anchor }
        let children = items.filter { $0.role == .child }
        let others = items.filter { $0.role == .other }
        VStack(spacing: 0) {
            banner(link, checked: checked)
                .padding(.horizontal, 12).padding(.bottom, 6)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        MSectionLabel(text: link?.editing != nil ? "The linked topic" : "Linking from")
                        ForEach(anchors) { item in
                            VStack(alignment: .leading, spacing: 0) {
                                MailRow(row: item.row, selected: false, keyCursor: item.id == mail.selectedId, me: me,
                                        tracked: model.isTracked(item.id),
                                        status: model.isTracked(item.id) ? model.tracking.state(item.id) : nil,
                                        summary: model.summaries.summary(item.id),
                                        groupCount: model.groups.group(item.id)?.threadIds.count,
                                        find: found.row(item.id, current: item.id == mail.selectedId))
                                    .opacity(0.7)
                                Text(link?.editing != nil ? "Uncheck a thread below to take it out; check others to add them."
                                     : "Stays on top; it can't link to itself.")
                                    .font(MS.small).foregroundStyle(MS.muted)
                                    .padding(.leading, 58).padding(.bottom, 4)
                            }
                            .id(item.id)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                mail.selectedId = item.id
                                mail.notice = "this is the topic you are linking from · it can't link to itself"
                            }
                        }
                        if !children.isEmpty {
                            MSectionLabel(text: "In this topic", count: children.count)
                            ForEach(children) { item in row(item, checked: checked.contains(item.id), me: me) }
                        }
                        MSectionLabel(text: others.isEmpty ? "No other topics on this tab" : "Other topics on this tab", count: others.isEmpty ? nil : others.count)
                        ForEach(others) { item in row(item, checked: checked.contains(item.id), me: me) }
                        if !others.isEmpty {
                            Text("Search to find topics from other tabs.").font(MS.small).foregroundStyle(MS.faint)
                                .padding(.horizontal, 12).padding(.top, 8)
                        }
                    }
                    .padding(.horizontal, 10).padding(.bottom, 16)
                    .animation(MS.quick, value: checked)
                }
                .onChange(of: mail.selectedId) { _, id in
                    if let id { withAnimation(MS.quick) { proxy.scrollTo(id) } }
                }
            }
        }
        .transition(.opacity)
    }

    private func row(_ item: LinkItem, checked: Bool, me: String) -> some View {
        let id = item.id
        let tracked = model.isTracked(id)
        return MailRow(row: item.row, selected: checked, keyCursor: id == mail.selectedId && !checked, me: me, tracked: tracked,
                       status: tracked ? model.tracking.state(id) : nil, summary: model.summaries.summary(id),
                       groupCount: model.groups.group(id)?.threadIds.count, showsCheck: true, marked: checked,
                       find: found.row(id, current: id == mail.selectedId)) {
            toggle(id)
        }
        .id(id)
        .onTapGesture {
            mail.selectedId = id
            toggle(id)
        }
        .help(checked ? "Uncheck (l)" : "Check: link it to this topic (l)")
        .contextMenu {
            Button(checked ? "Uncheck" : "Check") { toggle(id) }
            Button("Look Inside") { mail.selectedId = id; model.openThread(id) }
        }
    }

    private func toggle(_ id: String) {
        guard model.link != nil else { return }
        if model.link?.checked.contains(id) == true { model.link?.checked.remove(id) } else { model.link?.checked.insert(id) }
    }

    // MARK: banner

    @ViewBuilder private func banner(_ link: LinkMode?, checked: Set<String>) -> some View {
        let editing = link?.editing != nil
        let count = checked.count
        let text = Text(editing ? "Edit the linked topic. " : "Link related topics. ").font(MS.font(13, .semibold)).foregroundColor(MS.ink)
            + Text(editing ? "Checked threads stay in it; one session writes its title again."
                   : "Check the topics about the same matter. They share one status, one summary and one agent session.")
                .font(MS.body).foregroundColor(MS.ink3)
        let buttons = HStack(spacing: 6) {
            MButton("Cancel", help: "Cancel: nothing changes (esc)") {
                withAnimation(MS.spring) {
                    model.link = nil
                    mail.notice = "linking cancelled · nothing changed"
                }
            }
            MButton(editing ? "Save" : (count == 0 ? "Link" : "Link \(count + 1) Topics"), icon: "link", kind: .primary,
                    help: editing ? "Save the linked topic (↩)" : "Link the checked topics into one (↩)") {
                withAnimation(MS.spring) { model.finishLink() }
            }
            .disabled(!editing && count == 0)
        }
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "link").font(MS.font(15, .semibold)).foregroundStyle(MS.accent).padding(.top, 1)
                text.lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            HStack {
                Text(count == 0 ? "Nothing checked yet" : "\(count) checked").font(MS.small).foregroundStyle(MS.muted)
                    .contentTransition(.numericText())
                Spacer()
                buttons
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(MS.selBg))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(MS.selLine, lineWidth: 1))
        .animation(MS.quick, value: count)
    }
}
