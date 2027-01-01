import MossMailCore
import SwiftUI

/// 4:drafts in the Mail look: agents' drafts first, then yours, each grouped by topic; then what this app sent in the
/// last 7 days. A click opens the draft full width (Back returns here); the row menu sends or deletes it.
struct MailDraftsTab: View {
    @EnvironmentObject private var all: AllAccounts
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController
    @EnvironmentObject private var found: ListFind

    var body: some View {
        let drafts = model.listedDrafts.map(\.draft), cursor = model.draftCursor
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header(drafts)
                    if drafts.isEmpty { empty }
                    ForEach(model.listedDraftSections) { section in
                        MSectionLabel(text: section.agent ? "Agent drafts" : "Your drafts", count: section.count)
                            .padding(.top, 4)
                        ForEach(section.groups) { group in
                            topicCard(group, cursor: cursor)
                        }
                    }
                    sent
                    footnote
                }
                .frame(maxWidth: 1100, alignment: .leading)
                .padding(.horizontal, 32).padding(.top, 22).padding(.bottom, 40)
                .frame(maxWidth: .infinity)
            }
            .onChange(of: cursor) { _, id in if let id { withAnimation(MS.quick) { proxy.scrollTo(id) } } }
        }
        .background(MS.listBg)
        .onAppear { model.hub.shown.forEach { $0.reloadDrafts() } }
    }

    private func header(_ drafts: [DraftRecord]) -> some View {
        let agents = drafts.filter(\.byAgent).count
        return HStack(spacing: 10) {
            Text("Drafts").font(MS.font(22, .bold)).foregroundStyle(MS.ink)
            Text(drafts.isEmpty ? "nothing waiting" : "\(drafts.count) draft\(drafts.count == 1 ? "" : "s")" + (agents > 0 ? " · \(agents) by agent\(agents == 1 ? "" : "s")" : ""))
                .font(MS.body).foregroundStyle(MS.muted)
            Spacer()
            MButton("New email", icon: "square.and.pencil", kind: .primary, small: false, help: "New email (c)") { model.composeNew() }
        }
        .padding(.bottom, 8)
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Image(systemName: "tray").font(MS.font(30, .light)).foregroundStyle(MS.faint)
            Text("No drafts").font(MS.font(15, .semibold)).foregroundStyle(MS.ink2)
            Text("Reply on a topic, or start a new email. Drafts an agent writes show up here too.")
                .font(MS.body).foregroundStyle(MS.muted)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 44)
        .msCard(padding: 0, fill: MS.bg)
        .padding(.top, 8)
    }

    /// A topic (◆) or the new emails (✎), with its drafts.
    private func topicCard(_ g: DraftGroup, cursor: String?) -> some View {
        let model = g.account.flatMap(model.hub.model) ?? model
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(g.threadId == nil ? "✎" : "◆").font(MS.font(11, .semibold))
                Text(g.title).font(MS.font(13, .semibold)).lineLimit(1)
                if g.drafts.count > 1 {
                    Text("· \(g.drafts.count) drafts").font(MS.small).foregroundStyle(MS.muted)
                }
                if g.account != nil { Spacer(minLength: 10); AccountTag(model).fixedSize() }
            }
            .foregroundStyle(g.threadId == nil ? MS.ink : MS.accent)
            .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 4)
            ForEach(g.drafts) { d in
                let id = g.account == nil ? d.draftId : model.rowKey(d.draftId)
                MailDraftRow(draft: d, firstLine: model.firstLine(of: d), selected: id == cursor, showSubject: g.threadId == nil,
                             find: found.row(id, current: id == cursor))
                    .environmentObject(model)
                    .id(id)
                    .onTapGesture { model.onDraft(d) { model.openDraft(d.draftId) } }
            }
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(MS.bg))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(MS.line, lineWidth: 1))
        .padding(.bottom, 10)
    }

    @ViewBuilder private var sent: some View {
        let list = model.listedSent
        MSectionLabel(text: "Sent from this app · last 7 days").padding(.top, 10)
        VStack(spacing: 0) {
            if list.isEmpty {
                Text("Nothing sent from this app in the last 7 days.").font(MS.body).foregroundStyle(MS.muted)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }
            ForEach(Array(list.enumerated()), id: \.element.record.id) { i, r in
                MailSentRow(record: r.record, account: model.hub.inAll ? AccountTag(r.model) : nil)
                if i < list.count - 1 { Rectangle().fill(MS.line).frame(height: 1).padding(.leading, 38) }
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(MS.bg))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(MS.line, lineWidth: 1))
    }

    private var footnote: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Drafts are files in \(AppModel.tildePath(mail.dataFolder.path))/accounts/<account>/drafts. Agent sessions write them with mossmail draft.")
            Text("Only this app sends (⌘↩, then 10 seconds to undo). Sending removes the draft and tells every session.")
        }
        .font(MS.small).foregroundStyle(MS.faint)
        .padding(.horizontal, 12).padding(.top, 16)
    }
}

/// One draft: what sort, to whom, its first line, who made it, when.
struct MailDraftRow: View {
    let draft: DraftRecord
    let firstLine: String
    let selected: Bool
    var showSubject = false
    var find: RowFind?
    @EnvironmentObject private var model: AppModel
    @State private var hovering = false

    var body: some View {
        let texts = [showSubject ? draft.subject : "", to, firstLine.isEmpty ? "Empty draft" : firstLine]
        let marks = RowFind.marks(find, texts)
        HStack(spacing: 14) {
            MailKindTag(mode: draft.mode, long: true)
                .frame(width: 96, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(marks[1]).font(MS.font(13, .semibold)).foregroundStyle(MS.ink).lineLimit(1)
                    if showSubject, !draft.subject.isEmpty {
                        (Text("· ") + Text(marks[0])).font(MS.body).foregroundStyle(MS.ink2).lineLimit(1)
                    }
                }
                Text(marks[2])
                    .font(MS.body).foregroundStyle(firstLine.isEmpty ? MS.faint : MS.ink3).lineLimit(1)
                if let find, find.inside > 0 { InsidePill(count: find.inside, current: find.current && !find.shows(texts), what: "the draft") }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            MailDraftTags(draft: draft)
            if !draft.attachments.isEmpty {
                Image(systemName: "paperclip").font(MS.font(11)).foregroundStyle(MS.muted)
                    .help("\(draft.attachments.count) attachment\(draft.attachments.count == 1 ? "" : "s")")
            }
            ZStack(alignment: .trailing) {
                Text(MailWhen.short(draft.recency)).font(MS.small).foregroundStyle(MS.muted).lineLimit(1)
                    .opacity(hovering ? 0 : 1)
                menu.opacity(hovering ? 1 : 0)
            }
            .frame(width: 90, alignment: .trailing)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(selected ? MS.selBg : (hovering ? MS.hover : .clear)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(selected ? MS.selLine : .clear, lineWidth: 1))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(MS.quick, value: hovering)
        .animation(MS.quick, value: selected)
        .contextMenu { menuItems }
        .help("Open the draft (↩)")
    }

    private var to: String {
        let people = draft.toAddresses + draft.ccAddresses
        guard !people.isEmpty else { return "No recipients yet" }
        let names = people.prefix(2).map { $0.name ?? $0.email }
        return "to " + names.joined(separator: ", ") + (people.count > 2 ? " +\(people.count - 2)" : "")
    }

    @ViewBuilder private var menuItems: some View {
        Button("Open") { model.onDraft(draft) { model.openDraft(draft.draftId) } }
        Button("Send…") { model.onDraft(draft) { model.requestSend(draftId: draft.draftId) } }
            .disabled(draft.recipientCount == 0)
        Divider()
        Button("Delete…", role: .destructive) { model.onDraft(draft) { model.deleteDraft = draft } }
    }

    private var menu: some View {
        Menu { menuItems } label: {
            Image(systemName: "ellipsis").font(MS.font(13, .semibold)).foregroundStyle(MS.ink3)
                .frame(width: 26, height: 22)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(MS.subtle))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Open, send (⌘↩) or delete (⌘⌫)")
    }
}

/// A sent email: subject, to whom and who wrote it, when.
struct MailSentRow: View {
    let record: SentRecord
    var account: AccountTag?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark").font(MS.font(11, .bold)).foregroundStyle(MS.ok)
                .frame(width: 22, height: 22).background(Circle().fill(MS.okBg))
            (Text(record.subject.isEmpty ? "(no subject)" : record.subject).font(MS.font(13, .semibold)).foregroundColor(MS.ink)
             + Text("  ·  " + detail).font(MS.body).foregroundColor(MS.muted))
                .lineLimit(1)
            Spacer(minLength: 8)
            if record.tracked == true {
                Image(systemName: "bookmark.fill").font(MS.font(10)).foregroundStyle(MS.accent).help("Tracked after sending")
            }
            if let account { account.fixedSize() }
            Text(MailWhen.short(record.sentAt)).font(MS.small).foregroundStyle(MS.muted).lineLimit(1)
                .frame(minWidth: account == nil ? nil : 76, alignment: .trailing)
        }
        .padding(.horizontal, 10).padding(.vertical, 9)
        .help(record.firstLine)
    }

    private var detail: String {
        let to = record.to.flatMap { EmailAddress.parseList($0) }
        let who = to.first.map { $0.name ?? $0.email } ?? "nobody"
        let more = to.count > 1 ? " +\(to.count - 1)" : ""
        let author: String
        if record.createdBy == "user" {
            author = "written by you"
        } else {
            author = "drafted by \(record.createdBy.capitalizedFirst)" + (record.lastEditedBy == "user" ? ", edited by you" : "")
        }
        return "to \(who)\(more) · \(author)"
    }
}

/// "now", "2 min ago", "3 h ago", "Yesterday", "Fri 3:02 PM", "Dec 18": the Mail look's short times.
enum MailWhen {
    private static let weekday: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEE j:mm")
        return f
    }()
    private static let day: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("MMM d")
        return f
    }()
    private static let time: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("j:mm")
        return f
    }()

    static func short(_ date: Date, now: Date = Date()) -> String {
        let s = now.timeIntervalSince(date)
        if s < 60 { return "now" }
        if s < 3600 { return "\(Int(s / 60)) min ago" }
        let cal = Calendar.current
        if cal.isDate(date, inSameDayAs: now) { return s < 6 * 3600 ? "\(Int(s / 3600)) h ago" : "Today \(time.string(from: date))" }
        if let y = cal.date(byAdding: .day, value: -1, to: now), cal.isDate(date, inSameDayAs: y) { return "Yesterday" }
        if s < 6 * 86400 { return weekday.string(from: date) }
        return day.string(from: date)
    }

    static func clock(_ date: Date) -> String { time.string(from: date) }

    private static let followUpFormat: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEE d MMM j:mm")
        return f
    }()

    /// "Wed 23 Dec, 2:45 PM": when a tracked email comes back if nobody replies.
    static func followUp(_ date: Date) -> String { followUpFormat.string(from: date) }
}
