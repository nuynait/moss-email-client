import MossMailCore
import SwiftUI

// Linking in the Mail look (DESIGN.md §31, §47): the card with the topics that become one, the list with check boxes, and
// what stands beside it.

/// The list in link mode. A click checks or unchecks a topic.
struct MailLinkList: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController
    /// Redraws when the selection moves (mail.selectedId lives there, not in the mail's own changes).
    @EnvironmentObject private var selection: ListSelection
    @EnvironmentObject private var found: ListFind
    @ObservedObject var results: MailResults

    var body: some View {
        if let link = model.link {
            let items = model.linkItems(), inMail = model.linkInMail
            VStack(spacing: 0) {
                MailLinkCard(link: link).padding(.horizontal, 12).padding(.bottom, 4)
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(sections(items)) { s in
                                MSectionLabel(text: s.title, count: s.items.count)
                                ForEach(s.items) { row($0, link) }
                            }
                            if inMail { mailEnding(none: items.isEmpty) } else { ending(items) }
                        }
                        .padding(.horizontal, 10).padding(.bottom, 16)
                        .animation(MS.quick, value: link.checked)
                    }
                    .onAppear { if let id = mail.selectedId { proxy.scrollTo(id, anchor: items.first?.id == id ? .bottom : nil) } }
                    .onChange(of: mail.selectedId) { _, id in
                        if let id { withAnimation(MS.quick) { proxy.scrollTo(id) } }
                    }
                    .onChange(of: model.scrollCommand) { _, cmd in
                        guard let id = mail.selectedId else { return }
                        withAnimation(MS.quick) { proxy.scrollTo(id, anchor: cmd.place == .top ? .top : (cmd.place == .bottom ? .bottom : .center)) }
                    }
                }
                // The page and the results each begin where they are, not at the other's place.
                .id(inMail)
            }
            .transition(.opacity)
        }
    }

    // MARK: rows

    private struct Section: Identifiable {
        let id: LinkItem.Role
        let title: String
        var items: [LinkItem]
    }

    private func sections(_ items: [LinkItem]) -> [Section] {
        var out: [Section] = []
        for i in items {
            if out.last?.id == i.role { out[out.count - 1].items.append(i) } else { out.append(Section(id: i.role, title: title(i.role), items: [i])) }
        }
        return out
    }

    private func title(_ role: LinkItem.Role) -> String {
        switch role {
        case .child: return "In this topic"
        case .elsewhere: return "From other pages"
        case .other: return MailTabs.titles[model.currentTab - 1]
        case .found: return results.current?.place == .gmail ? "Already on this Mac" : "Found in all mail"
        case .foundInGmail: return "Only in Gmail"
        }
    }

    private func row(_ item: LinkItem, _ link: LinkMode) -> some View {
        let id = item.id, checked = link.checked.contains(id), tracked = mail.isTracked(item.row), atCursor = id == mail.selectedId
        let inResults = item.role == .found || item.role == .foundInGmail
        return MailRow(row: item.row, selected: checked, keyCursor: atCursor, me: mail.account?.email ?? "", tracked: tracked,
                       status: tracked ? model.tracking.state(id) : nil, summary: inResults ? nil : model.summaries.summary(id),
                       groupCount: model.groups.group(id)?.threadIds.count, showsCheck: true, marked: checked,
                       find: inResults ? results.current?.finder.map { RowFind(finder: $0) } : found.row(id, current: atCursor),
                       far: item.far, place: item.place) {
            toggle(id)
        }
        .id(id)
        .onTapGesture { toggle(id) }
        .help(checked ? "Uncheck (l)" : (item.far == nil ? "Check: it becomes part of the topic (l)" : "Check: it downloads and becomes part of the topic (l)"))
        .contextMenu {
            Button(checked ? "Uncheck" : "Check") { toggle(id) }
            if item.far == nil { Button("Look Inside") { mail.selectedId = id; model.lookInside(id) } }
        }
    }

    private func toggle(_ id: String) {
        mail.selectedId = id
        model.find.blur()
        model.toggleLink(id)
    }

    // MARK: under the rows

    @ViewBuilder private func ending(_ items: [LinkItem]) -> some View {
        if !items.contains(where: { $0.role == .other }) {
            Text("No other topics here.").foregroundStyle(MS.muted).padding(.horizontal, 12).padding(.top, 14)
        }
        MButton("Not here? Search all mail", icon: "envelope", kind: .link, help: "Find topics in all your mail (⌘F, then tab)") { model.findInMail() }
            .padding(.leading, 4).padding(.top, 8)
    }

    @ViewBuilder private func mailEnding(none: Bool) -> some View {
        if let s = results.current { ResultsEnding(results: results, search: s, none: none, indent: 4) } else {
            VStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(MS.font(20, .semibold)).foregroundStyle(MS.muted)
                Text("Find topics in all your mail").font(MS.font(15, .semibold))
                Text("What you checked stays checked.").foregroundStyle(MS.muted)
            }
            .frame(maxWidth: .infinity).padding(.top, 60)
        }
    }
}

// MARK: the card

/// "These become one topic": the topic `l` was pressed on, then the checked ones. It stays while searching.
struct MailLinkCard: View {
    @EnvironmentObject private var model: AppModel
    let link: LinkMode

    private static let line: CGFloat = 26
    /// More of them scroll, so the list keeps its room.
    private static let most = 5

    var body: some View {
        let ids = (link.editing == nil ? [link.anchor] : []) + link.checked
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "link").font(MS.font(12.5, .semibold)).foregroundStyle(MS.accent)
                Text(title).font(MS.font(13, .semibold)).foregroundStyle(MS.ink)
                Spacer(minLength: 0)
                if ids.count > Self.most { Text("\(ids.count)").font(MS.small).foregroundStyle(MS.muted).contentTransition(.numericText()) }
            }
            if ids.count > Self.most {
                ScrollViewReader { proxy in
                    ScrollView { members(ids) }
                        .frame(height: Self.line * (CGFloat(Self.most) - 0.4))
                        .onAppear { proxy.scrollTo(ids.last, anchor: .bottom) }
                        .onChange(of: ids) { old, now in if now.count > old.count { withAnimation(MS.quick) { proxy.scrollTo(now.last, anchor: .bottom) } } }
                }
            } else { members(ids) }
            if link.editing == nil, link.checked.isEmpty {
                Text("Check the topics about the same matter. They share one status, one summary and one agent session.")
                    .font(MS.small).foregroundStyle(MS.ink3).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) {
                if link.waiting {
                    MSSpinner(size: 11)
                    Text("Downloading first").font(MS.small).foregroundStyle(MS.ink3).fixedSize().help("The topics are linked as soon as the download is done")
                }
                Spacer(minLength: 0)
                MButton("Cancel", help: "Cancel: nothing changes (esc)") { withAnimation(MS.spring) { model.cancelLink() } }
                MButton(model.linkTitle { "Link \($0) Topics" }, icon: model.linkTakesApart ? "scissors" : "link", kind: .primary, help: help) {
                    withAnimation(MS.spring) { model.finishLink() }
                }
                .disabled(link.waiting || (link.editing == nil && link.checked.isEmpty))
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(MS.selBg))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(MS.selLine, lineWidth: 1))
        .animation(MS.quick, value: link)
    }

    private var title: String {
        if link.editing != nil { return model.linkTakesApart ? "The topic is taken apart" : "These stay one topic" }
        return link.checked.isEmpty ? "Link related topics" : "These become one topic"
    }

    private var help: String {
        if link.editing != nil { return model.linkTakesApart ? "Its emails are on their own again (↩)" : "Save the linked topic (↩)" }
        return "Link the checked topics into one (↩)"
    }

    private func members(_ ids: [String]) -> some View {
        VStack(spacing: 0) { ForEach(ids, id: \.self) { member($0).id($0) } }
    }

    private func member(_ id: String) -> some View {
        let row = model.linkRow(id), topics = model.groups.group(id)?.threadIds.count, subject = row?.subject ?? ""
        let title = subject.isEmpty ? "(no subject)" : subject
        return HStack(spacing: 8) {
            if topics != nil {
                Image(systemName: "link").font(MS.font(9, .bold)).foregroundStyle(.white).frame(width: 20, height: 20).background(Circle().fill(MS.btn))
            } else {
                Avatar(name: row.map { $0.lastFrom.isEmpty ? $0.participants : $0.lastFrom } ?? "?", email: row?.lastFromEmail ?? "", size: 20)
            }
            Text(title).foregroundStyle(topics == nil ? MS.ink : MS.accent).lineLimit(1).help(title)
            Spacer(minLength: 6)
            if let topics { Text("\(topics) topics").font(MS.small).foregroundStyle(MS.muted).fixedSize() }
            switch model.far(id) {
            case .coming:
                MSSpinner(size: 10)
                Text("Downloading").font(MS.small).foregroundStyle(MS.accent).fixedSize()
            case .failed(let why): Text("Not downloaded").font(MS.font(12, .medium)).foregroundStyle(MS.danger).fixedSize().help(why)
            default: EmptyView()
            }
            if link.editing == nil, id == link.anchor {
                Text("started here").font(MS.small).foregroundStyle(MS.muted).fixedSize()
            } else {
                Button { ActivityLog.click("Take out"); model.toggleLink(id) } label: {
                    Image(systemName: "xmark").font(MS.font(9.5, .bold)).foregroundStyle(MS.muted).frame(width: 18, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Take it out").accessibilityLabel("Take out \(title)").padding(.trailing, -4)
            }
        }
        .font(MS.body).frame(height: Self.line)
    }
}

// MARK: beside the list

/// The buttons over a topic while linking: it is only looked at here.
struct MailLinkActions: View {
    @EnvironmentObject private var model: AppModel
    let id: String

    var body: some View {
        let checked = model.link?.checked.contains(id) == true
        HStack(spacing: 6) {
            if inside {
                MButton("Back to Linking", icon: "chevron.left", help: "Back to the topics to link (esc)") {
                    if case .thread = model.screen { model.closeThread() } else { model.groupView = nil; model.mail.selectedId = id }
                }
                MButton(checked ? "Uncheck" : "Check", icon: checked ? "checkmark.square.fill" : "square", kind: checked ? .soft : .normal,
                        help: checked ? "Take it out of the topic, and back to linking (l)" : "It becomes part of the topic, and back to linking (l)") { model.toggleLinkInside(id) }
            } else {
                MButton("Look Inside", icon: "magnifyingglass", help: "Read it here; esc comes back to linking (o)") { model.lookInside(id) }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MS.bg)
    }

    private var inside: Bool { if case .thread = model.screen { return true }; return model.groupView != nil }
}

/// Beside a result that is only in Gmail.
struct MailLinkRemotePane: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var results: MailResults
    let id: String

    var body: some View {
        if let item = model.linkItems().first(where: { $0.id == id }) {
            MailRemoteCard(row: item.row, title: item.far == .gone ? "No longer in Gmail" : "Only in Gmail",
                           why: item.far == .gone ? "Gmail listed this email but no longer has it."
                               : "Check it to link it: the whole thread downloads and stays on this Mac. It doesn't go to the inbox and isn't tracked.",
                           running: item.far == .coming, problem: { if case .failed(let why) = item.far { return why }; return nil }(),
                           button: item.far == .gone ? nil : "Check and Download", key: "l") {
                // Checked already, but the download failed: once more.
                if model.link?.checked.contains(id) == true { model.toggleLink(id) }
                model.toggleLink(id)
            }
        }
    }
}
