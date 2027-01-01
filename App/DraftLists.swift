import AppKit
import MossMailCore
import SwiftUI

// Several drafts per topic, the draft list (⌘O) and the version list (⌘Y) (DESIGN.md §39).

/// A section of `4:drafts`: agents' drafts, then yours. Each holds topics (and new emails), newest first.
struct DraftSection: Identifiable, Equatable {
    var agent: Bool
    var groups: [DraftGroup]
    var id: String { agent ? "agent" : "yours" }
    var count: Int { groups.reduce(0) { $0 + $1.drafts.count } }

    /// `drafts` newest first → sections, then one group per topic (or "new emails"), ordered by their newest draft.
    static func build(_ drafts: [DraftRecord]) -> [DraftSection] {
        func groups(_ ds: [DraftRecord]) -> [DraftGroup] {
            var out: [DraftGroup] = []
            for d in ds {
                let key = d.threadId ?? "new"
                if let i = out.firstIndex(where: { $0.id == key }) { out[i].drafts.append(d) } else {
                    out.append(DraftGroup(id: key, threadId: d.threadId, title: d.threadId == nil ? "New emails" : DraftGroup.topic(d.subject), drafts: [d]))
                }
            }
            return out
        }
        return [DraftSection(agent: true, groups: groups(drafts.filter(\.byAgent))),
                DraftSection(agent: false, groups: groups(drafts.filter { !$0.byAgent }))].filter { !$0.groups.isEmpty }
    }
}

struct DraftGroup: Identifiable, Equatable {
    var id: String
    /// Its account, where the drafts of all are listed.
    var account: String?
    var threadId: String?
    var title: String
    var drafts: [DraftRecord]

    /// The topic's name: the subject without `Re:` / `Fwd:`.
    static func topic(_ subject: String) -> String {
        var s = subject.trimmingCharacters(in: .whitespaces)
        while let r = s.range(of: "^(re|fwd?|aw|sv):\\s*", options: [.regularExpression, .caseInsensitive]) { s.removeSubrange(r) }
        return s.isEmpty ? "(no subject)" : s
    }
}

struct DraftPickerState: Equatable {
    var title: String
    var rows: [DraftRecord]
    var row = 0
    /// The draft open in the editor.
    var openId: String
    /// `x` once: the next `x` deletes this one.
    var armed: String?
}

struct VersionsState: Equatable {
    var draftId: String
    var subject: String
    /// Newest first. The first is the draft now (n = 0) when it changed since the newest version.
    var rows: [DraftVersion]
    var row = 0
    /// From an agent's send review: look only (rollback is in the draft view).
    var readOnly: Bool
    /// `↩` on an old version asked: `↩` / `y` again rolls back.
    var confirmRollback: Int?
    var keep: Int
    /// The draft as it is now, to compare each version with.
    var now: DraftVersion
}

extension AppModel {
    // MARK: draft counts and new drafts

    func countSiblings(_ c: ComposeModel) {
        let others = (mail.drafts?.siblings(of: c.record) ?? []).filter { $0.draftId != c.record.draftId }
        c.siblings = others.count
        c.agentSiblings = others.filter(\.byAgent).count
    }

    /// ⌘N: a new draft of the same sort (a reply on the same topic, a forward, a new email). The one open now
    /// stays in the list.
    func newDraftHere() {
        guard let c = compose, let me = mail.account?.email else { return }
        let r: DraftRecord
        if let t = c.record.threadId, let m = c.quoted ?? latestMessage(t) {
            r = c.record.kind == .forward ? ReplyBuilder.forward(m, me: me)
                : ReplyBuilder.reply(to: m, all: c.record.replyMode == "reply-all", me: me)
        } else {
            r = DraftRecord(kind: .new, from: me, createdBy: "user")
        }
        let kept = !c.untouchedFresh
        startDraft(r)
        // modeLabel already says "new email": "another new email draft", never "new new email draft".
        mail.notice = kept ? "another \(r.modeLabel) draft · the one before is kept · ⌘O lists them" : "empty \(r.modeLabel) draft"
    }

    /// An agent saved or changed drafts (`mossmail`): the lists, and the open draft if it was the one changed.
    func draftsChangedOutside() {
        reloadDrafts()
        if let c = compose {
            if let note = c.syncFromDisk() { mail.notice = note }
            countSiblings(c)
        }
    }

    // MARK: ⌘O the draft list

    func openDraftPicker() {
        guard let c = compose, let drafts = mail.drafts else { return }
        Task {
            await c.save()
            let rows = drafts.siblings(of: c.record)
            let title = c.record.threadId == nil ? "new emails" : DraftGroup.topic(c.record.subject)
            draftPicker = DraftPickerState(title: title, rows: rows, row: rows.firstIndex { $0.draftId == c.record.draftId } ?? 0,
                                           openId: c.record.draftId)
            NSApp.keyWindow?.makeFirstResponder(nil)
        }
    }

    func handleDraftPicker(_ p: DraftPickerState, chars: String, isEscape: Bool, isReturn: Bool) {
        var p = p
        if chars != "x" { p.armed = nil }
        if isEscape { draftPicker = nil; compose?.focusEditor(); return }
        switch chars {
        case "j": p.row = min(p.rows.count - 1, p.row + 1)
        case "k": p.row = max(0, p.row - 1)
        case "g": p.row = 0
        case "G": p.row = max(0, p.rows.count - 1)
        case "c": draftPicker = nil; newDraftHere(); return
        case "x":
            guard p.rows.indices.contains(p.row) else { break }
            let d = p.rows[p.row]
            if d.draftId == p.openId { mail.notice = "this is the open draft · ⌘⌫ in the draft deletes it"; break }
            if p.armed == d.draftId {
                try? mail.drafts?.delete(d.draftId, by: "user")
                p.rows.remove(at: p.row)
                p.row = min(p.row, max(0, p.rows.count - 1))
                p.armed = nil
                mail.notice = "draft deleted"
                reloadDrafts()
                if let c = compose { countSiblings(c) }
            } else {
                p.armed = d.draftId
                mail.notice = "x again to delete this draft (and its versions)"
            }
        default:
            if isReturn, p.rows.indices.contains(p.row) {
                let d = p.rows[p.row]
                draftPicker = nil
                if d.draftId == p.openId { compose?.focusEditor(); return }
                openDraft(d.draftId)
                mail.notice = "loaded the \(d.modeLabel) draft from \(Format.ago(d.recency)) · the one you had is kept in the list"
                return
            }
        }
        draftPicker = p
    }

    // MARK: ⌘Y versions

    func openVersions(draftId: String, readOnly: Bool) {
        guard let drafts = mail.drafts else { return }
        Task {
            if let c = compose, c.record.draftId == draftId { await c.save() }
            guard let r = drafts.load(draftId) else { return }
            let body = drafts.body(draftId)
            let versions = drafts.versions(draftId)
            let now = DraftVersion(n: 0, kind: .edit, rollbackOf: nil, by: r.lastEditedBy, at: r.updatedAt, record: r, body: body)
            let changed = versions.first.map { !$0.matches(r, body: body) } ?? true
            versionsView = VersionsState(draftId: draftId, subject: r.subject, rows: (changed ? [now] : []) + versions,
                                         readOnly: readOnly, keep: AppSettings.load().keepVersions, now: now)
            NSApp.keyWindow?.makeFirstResponder(nil)
        }
    }

    func handleVersions(_ v: VersionsState, chars: String, isEscape: Bool, isReturn: Bool) {
        var v = v
        if let n = v.confirmRollback {
            v.confirmRollback = nil
            if isReturn || chars == "y" { rollback(v, to: n); return }
            versionsView = v
            return
        }
        if isEscape {
            versionsView = nil
            if confirm == nil { compose?.focusEditor() }
            return
        }
        switch chars {
        case "j": v.row = min(v.rows.count - 1, v.row + 1)
        case "k": v.row = max(0, v.row - 1)
        case "g": v.row = 0
        case "G": v.row = max(0, v.rows.count - 1)
        default:
            guard isReturn, v.rows.indices.contains(v.row) else { break }
            let picked = v.rows[v.row]
            if picked.n == 0 || picked.matches(v.now.asRecord(v.draftId), body: v.now.body) {
                mail.notice = "this is the draft as it is now"
            } else if v.readOnly {
                mail.notice = "to roll back: e edits the draft, then ⌘Y"
            } else {
                v.confirmRollback = picked.n
            }
        }
        versionsView = v
    }

    private func rollback(_ v: VersionsState, to n: Int) {
        guard let drafts = mail.drafts else { return }
        Task {
            if let c = compose, c.record.draftId == v.draftId { await c.save() }
            do {
                let (_, made) = try drafts.rollback(v.draftId, to: n, by: "user", keep: v.keep)
                compose?.reloadFromDisk()
                versionsView = nil
                compose?.focusEditor()
                mail.notice = "rolled back to v\(n) · kept as v\(made.n) · what you had before is v\(made.n - 1) · edit on"
                reloadDrafts()
            } catch {
                versionsView = nil
                mail.failed("drafts", "not rolled back: \(error)")
            }
        }
    }
}

extension DraftVersion {
    /// The version's fields as a record (to compare with another version).
    func asRecord(_ id: String) -> DraftRecord {
        var r = DraftRecord(draftId: id, kind: .new, from: "", to: to, cc: cc, bcc: bcc, subject: subject, attachments: attachments, createdBy: by)
        r.lastEditedBy = by
        return r
    }

    /// Lines added and removed going from `other` to this version.
    func lineChanges(from other: DraftVersion) -> (added: Int, removed: Int) {
        let diff = body.components(separatedBy: "\n").difference(from: other.body.components(separatedBy: "\n"))
        var a = 0, r = 0
        for c in diff { if case .insert = c { a += 1 } else { r += 1 } }
        return (a, r)
    }
}

// MARK: tags

/// `AGENT claude`, `YOU EDITED`, `CLAUDE EDITED`: who made a draft and who changed it last.
struct DraftTags: View {
    let draft: DraftRecord
    var compact = false

    var body: some View {
        HStack(spacing: 5) {
            if draft.byAgent {
                StateTag(text: compact ? "AGENT" : "AGENT · \(draft.createdBy.uppercased())", fg: Theme.aiText, bg: Theme.aiBackground, border: Theme.aiBorder)
            }
            if draft.youEdited {
                StateTag(text: "YOU EDITED", fg: Theme.amber, bg: .clear, border: Theme.amber.opacity(0.7))
            }
            if draft.agentEdited {
                StateTag(text: "\(draft.lastEditedBy.uppercased()) EDITED", fg: Theme.aiText, bg: .clear, border: Theme.aiBorder)
            }
        }
    }
}

/// `REPLY`, `REPLY ALL`, `FORWARD`, `NEW`: each its own colour, so the sort reads at a glance.
struct ModeTag: View {
    let draft: DraftRecord
    var body: some View {
        let (text, color): (String, Color) = {
            switch draft.mode {
            case "reply": return ("↩ REPLY", Theme.text)
            case "reply-all": return ("↩↩ REPLY ALL", Theme.amberLight)
            case "forward": return ("→ FORWARD", Theme.blue)
            default: return ("✎ NEW", Theme.green)
            }
        }()
        Text(text)
            .font(Theme.mono(11, .semibold)).kerning(0.6).foregroundStyle(color)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .overlay(RoundedRectangle(cornerRadius: 3).stroke(color.opacity(0.45), lineWidth: 1))
    }
}

// MARK: draft text with code blocks

/// A draft body in the app's colours: prose as written, fenced code in its own box (not wrapped, scrolls
/// sideways). Used by the send review's TEXT view and the draft and version previews.
struct DraftText: View {
    let text: String
    var size: CGFloat = 13.5
    /// The search's marks of each part.
    var marks: [FindMarks]?

    private enum Part { case prose(String), code(String?, String) }

    private var parts: [Part] {
        var out: [Part] = []
        var prose: [String] = []
        var code: [String]?
        var lang: String?
        for line in text.components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") {
                if let c = code {
                    out.append(.code(lang, c.joined(separator: "\n")))
                    code = nil
                } else {
                    let p = prose.joined(separator: "\n").trimmingCharacters(in: .newlines)
                    if !p.isEmpty { out.append(.prose(p)) }
                    prose = []
                    let l = String(t.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                    lang = l.isEmpty ? nil : l
                    code = []
                }
            } else if code != nil {
                code?.append(line)
            } else {
                prose.append(line)
            }
        }
        if let c = code { out.append(.code(lang, c.joined(separator: "\n"))) }
        let p = prose.joined(separator: "\n").trimmingCharacters(in: .newlines)
        if !p.isEmpty { out.append(.prose(p)) }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(parts.enumerated()), id: \.offset) { i, part in
                switch part {
                case .prose(let t):
                    MarkedText(t, marks[part: i]).font(Theme.mono(size)).foregroundStyle(Theme.text).lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                case .code(let lang, let t):
                    CodeBox(language: lang, text: t, size: size - 1, marks: marks[part: i])
                }
            }
        }
    }
}

/// A code block: tinted box, its own colour, lines as written.
struct CodeBox: View {
    let language: String?
    let text: String
    var size: CGFloat = 12.5
    var marks: FindMarks?

    static let fill = Color(hex: 0x101814)
    static let stroke = Color(hex: 0x24382F)
    static let ink = Color(hex: 0xA8E0C4)

    var body: some View {
        ZStack(alignment: .topTrailing) {
            ScrollView(.horizontal, showsIndicators: false) {
                MarkedText(text.isEmpty ? " " : text, marks).font(Theme.mono(size)).foregroundStyle(Self.ink).lineSpacing(3)
                    .fixedSize().textSelection(.enabled)
                    .padding(.horizontal, 12).padding(.vertical, 9)
            }
            Text(language ?? "code").font(Theme.mono(10.5, .semibold)).kerning(0.8).foregroundStyle(Color(hex: 0x5E8574))
                .padding(.horizontal, 8).padding(.top, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 5).fill(Self.fill))
        .overlay(RoundedRectangle(cornerRadius: 5).stroke(Self.stroke, lineWidth: 1))
    }
}

// MARK: overlays

private struct OverlayFrame<Content: View>: View {
    let accent: Color
    @ViewBuilder let content: Content

    var body: some View {
        ZStack {
            Color.black.opacity(0.62).ignoresSafeArea()
            content
                .frame(width: 1080, height: 600)
                .background(Color(hex: 0x0E0F0B))
                .overlay(Rectangle().stroke(accent.opacity(0.8), lineWidth: 1))
                .shadow(color: .black.opacity(0.5), radius: 24)
        }
    }
}

/// ⌘O: the topic's drafts (or the new emails), newest first, with a preview of the one under the cursor.
struct DraftPickerOverlay: View {
    @EnvironmentObject private var mail: MailController
    let picker: DraftPickerState

    var body: some View {
        OverlayFrame(accent: Theme.amber) {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Text("DRAFTS").font(Theme.mono(14, .semibold)).kerning(1.2).foregroundStyle(Theme.amber)
                    Text(picker.title).font(Theme.mono(13.5)).foregroundStyle(Theme.bright).lineLimit(1)
                    Text("· \(picker.rows.count) draft\(picker.rows.count == 1 ? "" : "s") · newest first")
                        .font(Theme.mono(12.5)).foregroundStyle(Theme.dimmer)
                    Spacer()
                }
                .padding(.horizontal, 18).frame(height: 44)
                .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
                HStack(spacing: 0) {
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(spacing: 0) {
                                ForEach(Array(picker.rows.enumerated()), id: \.element.id) { i, d in
                                    row(d, selected: i == picker.row).id(i)
                                }
                            }
                        }
                        .onChange(of: picker.row) { _, i in proxy.scrollTo(i) }
                    }
                    .frame(width: 430)
                    Rectangle().fill(Theme.border).frame(width: 1)
                    preview
                }
                footer
            }
        }
    }

    private func row(_ d: DraftRecord, selected: Bool) -> some View {
        let open = d.draftId == picker.openId
        let armed = picker.armed == d.draftId
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(selected ? "›" : " ").font(Theme.mono(14, .semibold)).foregroundStyle(Theme.amber).frame(width: 10)
                ModeTag(draft: d)
                DraftTags(draft: d, compact: true)
                if open { StateTag(text: "OPEN", fg: Theme.background, bg: Theme.amber, border: nil) }
                Spacer()
                Text(Format.ago(d.recency)).font(Theme.mono(12)).foregroundStyle(Theme.dimmer)
            }
            Text(firstLine(d)).font(Theme.mono(13)).foregroundStyle(selected ? Theme.bright : Theme.dim).lineLimit(1)
                .padding(.leading, 16)
            Text("to " + (d.toAddresses.map(\.display).joined(separator: ", ").nonEmpty ?? "nobody yet"))
                .font(Theme.mono(12)).foregroundStyle(Theme.faint).lineLimit(1).padding(.leading, 16)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(armed ? Theme.redBanner.opacity(0.7) : (selected ? Theme.panelRaised.opacity(0.7) : .clear))
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.rowBorder).frame(height: 1) }
    }

    private func firstLine(_ d: DraftRecord) -> String {
        MarkdownLite.gist(mail.drafts?.body(d.draftId) ?? "").nonEmpty ?? "(empty)"
    }

    @ViewBuilder private var preview: some View {
        if picker.rows.indices.contains(picker.row) {
            let d = picker.rows[picker.row]
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    field("TO", d.to.joined(separator: ", "))
                    if !d.cc.isEmpty { field("CC", d.cc.joined(separator: ", ")) }
                    field("SUBJECT", d.subject)
                    field("EDITED", "\(Format.ago(d.updatedAt)) by \(d.lastEditedBy == "user" ? "you" : d.lastEditedBy)"
                          + (mail.drafts?.latestVersion(d.draftId).map { " · v\($0.n)" } ?? ""))
                    Rectangle().fill(Theme.border).frame(height: 1).padding(.vertical, 8)
                    DraftText(text: mail.drafts?.body(d.draftId) ?? "", size: 13)
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            Text("no drafts").font(Theme.mono(13)).foregroundStyle(Theme.dimmer).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func field(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(label).font(Theme.mono(11)).foregroundStyle(Theme.faint).frame(width: 74, alignment: .leading)
            Text(value.isEmpty ? "—" : value).font(Theme.mono(12.5)).foregroundStyle(Theme.text).lineLimit(2)
        }
    }

    private var footer: some View {
        HStack(spacing: 14) {
            KeyHint("j", "k", label: "move")
            KeyHint("↩", label: "load it (the open one is kept)")
            KeyHint("c", label: "new draft")
            KeyHint("x x", label: "delete")
            KeyHint("esc", label: "back to the draft")
            Spacer()
        }
        .padding(.horizontal, 18).frame(height: 36)
        .background(Theme.panel)
        .overlay(alignment: .top) { Rectangle().fill(Theme.border).frame(height: 1) }
    }
}

/// ⌘Y: the draft's versions as a timeline (newest on top), the selected one previewed read-only.
struct VersionsOverlay: View {
    let state: VersionsState

    var body: some View {
        OverlayFrame(accent: Theme.blue) {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Text("VERSIONS").font(Theme.mono(14, .semibold)).kerning(1.2).foregroundStyle(Theme.blue)
                    Text(state.subject.isEmpty ? "(no subject)" : state.subject).font(Theme.mono(13.5)).foregroundStyle(Theme.bright).lineLimit(1)
                    Text("· the newest \(state.keep) are kept · gone when the draft is sent or deleted")
                        .font(Theme.mono(12.5)).foregroundStyle(Theme.dimmer).lineLimit(1)
                    Spacer()
                    if state.readOnly { StateTag(text: "LOOK ONLY", fg: Theme.blue, bg: .clear, border: Theme.blue.opacity(0.6)) }
                }
                .padding(.horizontal, 18).frame(height: 44)
                .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
                HStack(spacing: 0) {
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(spacing: 0) {
                                ForEach(Array(state.rows.enumerated()), id: \.element.n) { i, v in
                                    row(v, index: i).id(i)
                                }
                                if state.rows.isEmpty {
                                    Text("no versions yet · one is kept each time you leave the draft or press ⌘S")
                                        .font(Theme.mono(12.5)).foregroundStyle(Theme.dimmer).padding(16)
                                }
                            }
                        }
                        .onChange(of: state.row) { _, i in proxy.scrollTo(i) }
                    }
                    .frame(width: 400)
                    Rectangle().fill(Theme.border).frame(width: 1)
                    preview
                }
                footer
            }
        }
    }

    private func row(_ v: DraftVersion, index: Int) -> some View {
        let selected = index == state.row
        let first = index == 0
        let last = index == state.rows.count - 1
        let isNow = v.n == 0
        let tint: Color = isNow ? Theme.amber : (v.kind == .rollback ? Theme.blue : (v.by == "user" ? Theme.text : Theme.ai))
        return HStack(alignment: .top, spacing: 10) {
            Text(selected ? "›" : " ").font(Theme.mono(14, .semibold)).foregroundStyle(Theme.blue).frame(width: 8)
            // The timeline: a line through every row, a dot per version.
            ZStack(alignment: .top) {
                Rectangle().fill(Theme.separator).frame(width: 1)
                    .padding(.top, first ? 14 : 0).padding(.bottom, last ? 30 : 0)
                Circle().fill(isNow ? Theme.amber : Theme.background).frame(width: 9, height: 9)
                    .overlay(Circle().stroke(tint, lineWidth: 1.5))
                    .padding(.top, 9)
            }
            .frame(width: 12)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(isNow ? "NOW" : "v\(v.n)").font(Theme.mono(13.5, .semibold)).foregroundStyle(tint)
                    Text(isNow ? "editing · not settled yet" : (v.kind == .rollback ? "↺ rollback to v\(v.rollbackOf ?? 0)" : "edit"))
                        .font(Theme.mono(12.5)).foregroundStyle(v.kind == .rollback ? Theme.blue : Theme.dim)
                    Spacer()
                    Text(Format.ago(v.at)).font(Theme.mono(12)).foregroundStyle(Theme.dimmer)
                }
                HStack(spacing: 8) {
                    Text("by " + (v.by == "user" ? "you" : v.by)).foregroundStyle(v.by == "user" ? Theme.dim : Theme.aiText)
                    Text("· \(v.words) words").foregroundStyle(Theme.faint)
                    if !isNow {
                        let ch = state.now.lineChanges(from: v)
                        if ch.added + ch.removed == 0 && v.matches(state.now.asRecord(state.draftId), body: state.now.body) {
                            Text("· same as now").foregroundStyle(Theme.green)
                        } else if ch.added + ch.removed > 0 {
                            Text("· now +\(ch.added) −\(ch.removed) lines").foregroundStyle(Theme.faint)
                        }
                    }
                }
                .font(Theme.mono(12))
            }
            .padding(.vertical, 8)
        }
        .padding(.horizontal, 12)
        .background(state.confirmRollback == v.n ? Theme.blue.opacity(0.12) : (selected ? Theme.panelRaised.opacity(0.7) : .clear))
    }

    @ViewBuilder private var preview: some View {
        if state.rows.indices.contains(state.row) {
            let v = state.rows[state.row]
            VStack(spacing: 0) {
                if let n = state.confirmRollback {
                    HStack(spacing: 12) {
                        Text("ROLL BACK TO v\(n)?").font(Theme.mono(13, .semibold)).foregroundStyle(Theme.blue)
                        Text("the draft takes v\(n)'s text; what you have now is kept as a version").font(Theme.mono(12.5)).foregroundStyle(Theme.dim)
                        Spacer()
                        KeyHint("↩", label: "roll back"); KeyHint("esc", label: "no")
                    }
                    .padding(.horizontal, 16).frame(height: 40)
                    .background(Theme.blue.opacity(0.1))
                    .overlay(alignment: .bottom) { Rectangle().fill(Theme.blue.opacity(0.5)).frame(height: 1) }
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        field("TO", v.to.joined(separator: ", "), changed: v.to != state.now.to)
                        if !v.cc.isEmpty || !state.now.cc.isEmpty { field("CC", v.cc.joined(separator: ", "), changed: v.cc != state.now.cc) }
                        field("SUBJECT", v.subject, changed: v.subject != state.now.subject)
                        if !v.attachments.isEmpty {
                            field("ATTACHED", v.attachments.map { ($0 as NSString).lastPathComponent }.joined(separator: ", "),
                                  changed: v.attachments != state.now.attachments)
                        }
                        HStack {
                            Text(v.n == 0 ? "THE DRAFT NOW" : "v\(v.n) · READ ONLY").font(Theme.mono(11, .semibold)).kerning(0.8).foregroundStyle(Theme.faint)
                            Rectangle().fill(Theme.border).frame(height: 1)
                        }
                        .padding(.vertical, 8)
                        DraftText(text: v.body, size: 13)
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        } else {
            Spacer().frame(maxWidth: .infinity)
        }
    }

    private func field(_ label: String, _ value: String, changed: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(label).font(Theme.mono(11)).foregroundStyle(Theme.faint).frame(width: 82, alignment: .leading)
            Text(value.isEmpty ? "—" : value).font(Theme.mono(12.5)).foregroundStyle(changed ? Theme.amberLight : Theme.text).lineLimit(2)
            if changed { Text("  differs from now").font(Theme.mono(11)).foregroundStyle(Theme.amber.opacity(0.8)) }
        }
    }

    private var footer: some View {
        HStack(spacing: 14) {
            KeyHint("j", "k", label: "version")
            if state.readOnly {
                Text("look only here · to roll back, e edits the draft, then ⌘Y").font(Theme.mono(12.5)).foregroundStyle(Theme.dimmer)
            } else {
                KeyHint("↩", label: "roll back to it")
            }
            KeyHint("esc", label: "close")
            Spacer()
            Text("leaving the draft or ⌘S settles a version").font(Theme.mono(12)).foregroundStyle(Theme.faint)
        }
        .padding(.horizontal, 18).frame(height: 36)
        .background(Theme.panel)
        .overlay(alignment: .top) { Rectangle().fill(Theme.border).frame(height: 1) }
    }
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
