import MossMailCore
import SwiftUI

/// Send review, the agent's send request, delete draft, the drafts list (⌘O) and versions (⌘Y). The keys work as in
/// the Terminal look (the model handles them); every one of them is also a button here.
struct MailComposeOverlays: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ZStack {
            if model.confirm != nil || model.deleteDraft != nil {
                MS.scrim.ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture(perform: dismissSheet)
                    .transition(.opacity)
            }
            if let c = model.confirm {
                Group {
                    if c.full { MailAgentReview(confirm: c) } else { MailSendReview(confirm: c) }
                }
                .transition(.scale(scale: 0.96).combined(with: .opacity))
            }
            if let d = model.deleteDraft {
                MailDeleteDraft(draft: d).transition(.scale(scale: 0.96).combined(with: .opacity))
            }
            if let c = model.compose { MailDraftAccounts(compose: c) }
            if let p = model.draftPicker {
                MailPopover(anchor: .drafts, width: 400, dismiss: { model.handleDraftPicker(p, chars: "", isEscape: true, isReturn: false) }) {
                    MailDraftsPanel(picker: p)
                }
            }
            if let v = model.versionsView {
                MailPopover(anchor: v.readOnly ? nil : .versions, width: 420, dismiss: {
                    var s = v
                    s.confirmRollback = nil
                    model.handleVersions(s, chars: "", isEscape: true, isReturn: false)
                }) {
                    MailVersionsPanel(state: v)
                }
            }
        }
        .animation(MS.spring, value: model.confirm?.record.draftId)
        .animation(MS.spring, value: model.confirm?.full)
        .animation(MS.spring, value: model.deleteDraft?.draftId)
        .animation(MS.spring, value: model.draftPicker != nil)
        .animation(MS.spring, value: model.versionsView != nil)
    }

    /// A click on the dimmed window: what esc does.
    private func dismissSheet() {
        if model.deleteDraft != nil { model.deleteDraft = nil; return }
        guard let c = model.confirm else { return }
        if c.full { model.declineSendRequest(edit: false) } else { model.cancelSend() }
    }
}

// MARK: Ready to send?

/// The question for a send started in the app: from which account, to whom, the signature, the follow-up and the email.
/// It grows with a long email, as far as the window has room; the email scrolls then.
struct MailSendReview: View {
    let confirm: AppModel.SendConfirm
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController
    @State private var attachments: [(name: String, bytes: Int64)] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.hub.several { MailSendBand(confirm: confirm, margin: 26) }
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 9) {
                    Text("Ready to send?").font(MS.title).foregroundStyle(MS.ink)
                    MailKindTag(mode: confirm.record.mode)
                }
                .padding(.bottom, 15)
                MailEnvelope(confirm: confirm, attachments: attachments)
                    .padding(.bottom, 16)
                MailSentPage(confirm: confirm, find: model.sendFind, maxHeight: .infinity, scrolls: true, asText: true)
                HStack(spacing: 8) {
                    SendKeyHint(tick: model.sendHint) {
                        Text("⌘Enter sends").font(MS.font(12.5, .semibold)).foregroundStyle(MS.accent)
                    } resting: {
                        HStack(spacing: 7) {
                            Image(systemName: "arrow.uturn.backward").font(MS.font(11, .semibold))
                            Text("It waits 10 seconds, so you can still undo.")
                        }
                        .font(MS.small).foregroundStyle(MS.muted)
                    }
                    Spacer(minLength: 12)
                    MButton("Cancel", small: false, help: "Back to the draft (esc)") { model.cancelSend() }
                    MButton(model.hub.several ? "Send from \(model.accountTitle)" : "Send", icon: "paperplane.fill", kind: .primary, small: false,
                            help: "Send (⌘↩) · 10 seconds to undo (u)", logName: "Send") { model.confirmSend() }
                }
                .padding(.top, 16)
            }
            .padding(.horizontal, 26).padding(.top, 20).padding(.bottom, 22)
            .overlay(alignment: .topTrailing) { SendFindPanel(find: model.sendFind).padding(8) }
        }
        .frame(maxWidth: 640)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .msFloating(radius: 16)
        .modifier(MailSendAccounts(confirm: confirm, top: 58, trailing: 26))
        .frame(maxHeight: 820)
        .padding(MailAgentReview.margin)
        .onAppear { attachments = MailEnvelope.sizes(confirm.record, store: mail.drafts) }
    }
}

/// Change Account's list over the question, and a click beside it that closes it.
private struct MailSendAccounts: ViewModifier {
    let confirm: AppModel.SendConfirm
    let top: CGFloat, trailing: CGFloat
    @EnvironmentObject private var model: AppModel

    func body(content: Content) -> some View {
        content.overlay(alignment: .topTrailing) {
            if let row = confirm.picking {
                ZStack(alignment: .topTrailing) {
                    Color.clear.contentShape(Rectangle()).onTapGesture(perform: model.pickSendAccount)
                    MailAccountList(row: row) { model.hub.send(from: $0, insteadOf: model) }.frame(width: 450).msFloating(radius: 14).padding(.top, top).padding(.trailing, trailing)
                }
                .transition(.opacity)
            }
        }
        .animation(MS.quick, value: confirm.picking != nil)
    }
}

/// After a plain `↩` in the question before sending: what sends, for a moment, in place of what stands there.
struct SendKeyHint<Words: View, Resting: View>: View {
    let tick: Int
    @ViewBuilder let words: () -> Words
    @ViewBuilder let resting: () -> Resting
    @State private var shown = false

    var body: some View {
        ZStack(alignment: .leading) {
            resting().opacity(shown ? 0 : 1)
            words().fixedSize().opacity(shown ? 1 : 0).accessibilityHidden(!shown)
        }
            .task(id: tick) {
                guard tick > 0 else { return }
                withAnimation(.easeOut(duration: 0.12)) { shown = true }
                do { try await Task.sleep(for: .seconds(2.5)) } catch { return }
                withAnimation(.easeOut(duration: 0.3)) { shown = false }
            }
    }
}

extension SendKeyHint where Resting == EmptyView {
    init(tick: Int, @ViewBuilder words: @escaping () -> Words) { self.init(tick: tick, words: words) { EmptyView() } }
}

// MARK: an agent asks to send

/// `mossmail send`: the whole email to read before anything goes out. ⌘↩ sends, e edits, esc declines (the agent
/// is told); h text / as sent, s signature, y versions, ⇧L the tracking label, j k ⌃D ⌃U scroll.
///
/// The sheet grows with the window up to `maxWidth` × `maxHeight` and always keeps `margin` clear around it, so a
/// large window shows more of the email and a small one never cuts the sheet off. The email's text takes the room
/// that is left: as tall as the email, never taller than the space it has.
struct MailAgentReview: View {
    let confirm: AppModel.SendConfirm
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController

    static let maxWidth: CGFloat = 880
    static let maxHeight: CGFloat = 1000
    static let margin: CGFloat = 32

    var body: some View {
        let who = (confirm.requestedBy ?? "agent").capitalizedFirst
        VStack(alignment: .leading, spacing: 0) {
            if model.hub.several { MailSendBand(confirm: confirm) }
            // The header band (AI pink): who asks, the kind of email, where it comes from.
            HStack(alignment: .center, spacing: 13) {
                Avatar(name: who, size: 36)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("\(who) asks to send this email").font(MS.title).foregroundStyle(MS.ink)
                        MailKindTag(mode: confirm.record.mode)
                        Spacer(minLength: 8)
                        Text("rev \(confirm.record.rev)").font(MS.small).foregroundStyle(MS.faint)
                            .help("The draft's revision: each save adds one (y lists the versions)")
                    }
                    Text(origin).font(MS.body).foregroundStyle(MS.ink3).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 28).padding(.top, 20).padding(.bottom, 17)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MS.aiBg)
            body(who: who)
                .padding(.horizontal, 28).padding(.top, 20).padding(.bottom, 22)
                .overlay(alignment: .topTrailing) { SendFindPanel(find: model.sendFind).padding(8) }
        }
        .frame(maxWidth: Self.maxWidth)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .msFloating(radius: 16)
        .modifier(MailSendAccounts(confirm: confirm, top: 58, trailing: 28))
        // After the background: the frame may be larger than the sheet (it centers it); the sheet stays its size.
        .frame(maxHeight: Self.maxHeight)
        .padding(Self.margin)
    }

    private func body(who: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            MailEnvelope(confirm: confirm, attachments: confirm.attachments, agent: true)
                .padding(.horizontal, 2)
                .padding(.bottom, 18)
            HStack(spacing: 10) {
                MSSegmented(options: [(false, "Text"), (true, "As sent")], selection: Binding(
                    get: { model.reviewAsSent }, set: { model.reviewAsSent = $0 }))
                    .help("Show as sent / show the text (h)")
                    .fixedSize()
                Text(stats).font(MS.small).foregroundStyle(MS.muted).lineLimit(1)
                Spacer()
                MButton("Versions", icon: "clock.arrow.circlepath", kind: .ghost, help: "Versions, look only (y)") {
                    model.openVersions(draftId: confirm.record.draftId, readOnly: true)
                }
            }
            .padding(.bottom, 10)
            MailSentPage(confirm: confirm, find: model.sendFind, maxHeight: .infinity, scrolls: true, asText: !model.reviewAsSent)
            HStack(spacing: 7) {
                Image(systemName: "arrow.uturn.backward").font(MS.font(11, .semibold))
                Text("Waits 10 seconds after Send, so you can still undo.")
            }
            .font(MS.small).foregroundStyle(MS.muted)
            .padding(.top, 14).padding(.bottom, 18)
            HStack(spacing: 8) {
                SendKeyHint(tick: model.sendHint) { Text("⌘Enter sends").font(MS.font(12.5, .semibold)).foregroundStyle(MS.accent) }
                Spacer(minLength: 16)
                MButton("Don't Send", small: false, help: "Don't send · \(who) is told (esc)") { model.declineSendRequest(edit: false) }
                MButton("Edit First", icon: "pencil", small: false, help: "Open it in the draft to change it · not sent (e)") {
                    model.declineSendRequest(edit: true)
                }
                MButton(model.hub.several ? "Send from \(model.accountTitle)" : "Send", icon: "paperplane.fill", kind: .primary, small: false,
                        help: "Send (⌘↩) · 10 seconds to undo (u)", logName: "Send") { model.confirmSend() }
            }
        }
    }

    private var origin: String {
        var parts: [String] = []
        if let t = confirm.threadSubject { parts.append("From the “\(DraftGroup.topic(t))” session") }
        let when = MailWhen.short(confirm.record.updatedAt).lowercased()
        parts.append((parts.isEmpty ? "Draft" : "draft") + " written " + (when == "now" ? "just now" : when))
        return parts.joined(separator: " · ")
    }

    private var stats: String {
        let s = MarkdownLite.summary(confirm.body)
        let words = confirm.body.split(whereSeparator: \.isWhitespace).count
        return "\(s.paragraphs) paragraph\(s.paragraphs == 1 ? "" : "s") · \(words) words" + (s.codeBlocks > 0 ? " · code sent formatted" : "")
    }
}

/// The review's facts: To, Cc, Bcc, Subject, Attached, Signature and Follow up, each change by the line it changes.
struct MailEnvelope: View {
    let confirm: AppModel.SendConfirm
    let attachments: [(name: String, bytes: Int64)]
    var agent = false
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController

    var body: some View {
        let r = confirm.record
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 13) {
            row("To") { people(r.toAddresses) }
            if !r.cc.isEmpty { row("Cc") { people(r.ccAddresses) } }
            if !r.bcc.isEmpty { row("Bcc") { people(r.bccAddresses) } }
            row("Subject") {
                Text(r.subject.isEmpty ? "(no subject)" : r.subject).font(MS.font(13, .semibold)).foregroundStyle(MS.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !attachments.isEmpty {
                row("Attached") {
                    let total = attachments.reduce(0) { $0 + $1.bytes }
                    Text(attachments.map(\.name).joined(separator: " · ") + " (\(ByteCountFormatter.string(fromByteCount: total, countStyle: .file)))")
                        .font(MS.body).foregroundStyle(MS.ink2).fixedSize(horizontal: false, vertical: true)
                }
            }
            row("Signature") { signature }
            row("Follow up") { followUp }
        }
    }

    private func row<C: View>(_ label: String, @ViewBuilder _ content: () -> C) -> some View {
        GridRow {
            Text(label).font(MS.body).foregroundStyle(MS.muted).frame(width: 80, alignment: .leading)
            content().frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func people(_ list: [EmailAddress]) -> some View {
        MailFlowLayout(spacing: 7, lineSpacing: 7) {
            ForEach(Array(list.enumerated()), id: \.offset) { _, a in
                HStack(spacing: 6) {
                    Avatar(name: a.name ?? a.email, email: a.email, size: 20)
                    Text(a.name ?? a.email).font(MS.font(12.5)).foregroundStyle(MS.ink).lineLimit(1).truncationMode(.middle)
                }
                .padding(.leading, 3).padding(.trailing, 10).frame(height: 26)
                .background(Capsule().fill(MS.subtle))
                .fixedSize(horizontal: false, vertical: true)
                .help(a.headerValue)
            }
        }
    }

    @ViewBuilder private var signature: some View {
        let sigs = model.signatureStore?.loadSignatures() ?? SignatureSettings()
        let current = sigs.current(in: confirm.body)
        HStack(spacing: 8) {
            Text(sigs.signatures.isEmpty ? "None · no signatures yet" : (current?.name ?? "None")).font(MS.body).foregroundStyle(MS.ink2)
            if !sigs.signatures.isEmpty {
                Menu {
                    ForEach(sigs.signatures) { s in
                        Button { model.mailSetConfirmSignature(s) } label: {
                            if current?.id == s.id { Label(s.name, systemImage: "checkmark") } else { Text(s.name) }
                        }
                    }
                    Button { model.mailSetConfirmSignature(nil) } label: {
                        if current == nil { Label("No signature", systemImage: "checkmark") } else { Text("No signature") }
                    }
                } label: {
                    Text("Change").font(MS.body).foregroundStyle(MS.accent)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(agent ? "Change the signature (s swaps to the next)" : "Change the signature")
            }
        }
    }

    private var firstName: String {
        confirm.record.toAddresses.first.map { $0.name ?? $0.email } ?? "they"
    }

    @ViewBuilder private var followUp: some View {
        let at = TrackingRules.followUpTime(after: Date(), window: AppSettings.load().replyWindow)
        let date = MailWhen.followUp(at)
        let (text, action): (Text, String) = {
            switch (confirm.track, confirm.tracked) {
            case (true, false):
                return (Text("If \(firstName) hasn't replied by ") + Text(date).fontWeight(.semibold), "Don't track")
            case (true, true):
                if let f = confirm.finished { return (Text("Already tracked · the topic stays \(f.lowercased())"), "Stop tracking") }
                return (Text("If \(firstName) hasn't replied by ") + Text(date).fontWeight(.semibold)
                    + Text(" · already tracked").foregroundStyle(MS.muted), "Stop tracking")
            case (false, true):
                return (Text("Tracking stops · the topic leaves Tracked"), "Keep tracking")
            case (false, false):
                return (Text("Not tracked · no follow-up"), "Track")
            }
        }()
        let icon = Image(systemName: confirm.track ? "bookmark.fill" : "bookmark.slash")
            .font(MS.font(11)).foregroundStyle(confirm.track ? MS.accent : MS.faint)
        let line = text.font(MS.body).foregroundStyle(confirm.track ? MS.ink2 : MS.muted)
        let button = Button(action: model.toggleSendTracking) {
            Text(action).font(MS.body).foregroundStyle(MS.accent)
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help("Attach or detach the \(mail.account?.mossLabelName ?? "tracked") label · tracked topics come back when nobody replies (⇧L)")
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                icon
                line.lineLimit(1).fixedSize()
                button.padding(.leading, 4)
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                icon
                VStack(alignment: .leading, spacing: 5) {
                    line.fixedSize(horizontal: false, vertical: true)
                    button
                }
            }
        }
    }

    /// Names and sizes of a draft's attachments (the short confirm has no sizes of its own).
    static func sizes(_ r: DraftRecord, store: DraftStore?) -> [(name: String, bytes: Int64)] {
        guard let store else { return [] }
        return r.attachments.map { rel in
            let n = (try? FileManager.default.attributesOfItem(atPath: store.dir(r.draftId) + "/" + rel))?[.size] as? Int64
            return ((rel as NSString).lastPathComponent, n ?? 0)
        }
    }
}

/// The body the way the recipients' mail app draws it (a white page), or the text as written.
struct MailSentPage: View {
    let confirm: AppModel.SendConfirm
    @ObservedObject var find: SendFind
    var maxHeight: CGFloat = 170
    var scrolls = false
    var asText = false
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController
    /// The scrolling body's text height (the frame follows it).
    @State private var contentHeight: CGFloat?

    private static let ink = Color(nsColor: NSColor(rgb: 0x202020))
    private static let page = Color.white

    var body: some View {
        let marks = find.marks(asSent: !asText)
        let content = VStack(alignment: .leading, spacing: 11) {
            if asText { textBody(marks) } else { pageBody(marks) }
            if let q = confirm.quoted {
                HStack(spacing: 8) {
                    Rectangle().fill(asText ? MS.line3 : Color(nsColor: NSColor(rgb: 0xC8CCD2))).frame(width: 3)
                    Text(quotedLine(q)).font(MS.small).foregroundStyle(asText ? MS.muted : Color(nsColor: NSColor(rgb: 0x6A7078)))
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        Group {
            if scrolls {
                // As tall as the email, up to maxHeight and the room the sheet has; never under 100.
                let h = contentHeight ?? 300
                ScrollView {
                    content.background(ScrollFinder(driver: model.reviewScroller))
                        .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded() } action: { contentHeight = $0 }
                }
                .frame(minHeight: min(h, 100), maxHeight: min(maxHeight, h))
            } else {
                content
                    .frame(maxHeight: maxHeight, alignment: .top)
                    .clipped()
                    .overlay(alignment: .bottom) {
                        LinearGradient(colors: [Self.page.opacity(0), Self.page], startPoint: .top, endPoint: .bottom)
                            .frame(height: 28).allowsHitTesting(false)
                    }
            }
        }
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(asText ? MS.card : Self.page))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(MS.line, lineWidth: 1))
        .animation(MS.quick, value: asText)
    }

    @ViewBuilder private func pageBody(_ marks: [FindMarks]?) -> some View {
        ForEach(Array(MarkdownLite.blocks(confirm.body).enumerated()), id: \.offset) { i, block in
            let mark = marks[part: i]
            switch block {
            case .paragraph(let lines):
                MarkedText(lines.joined(separator: "\n"), mark).font(.system(size: 13.5)).foregroundStyle(Self.ink).lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            case .list(let items):
                VStack(alignment: .leading, spacing: 3) {
                    let each = mark?.split(items.count) { [items[$0]] }
                    ForEach(Array(items.enumerated()), id: \.offset) { k, item in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("•")
                            MarkedText(item, each[part: k]).fixedSize(horizontal: false, vertical: true)
                        }
                        .font(.system(size: 13.5)).foregroundStyle(Self.ink)
                    }
                }
            case .quote(let lines):
                HStack(alignment: .top, spacing: 10) {
                    Rectangle().fill(Color(nsColor: NSColor(rgb: 0xC8CCD2))).frame(width: 3)
                    MarkedText(lines.joined(separator: "\n"), mark).font(.system(size: 13.5)).foregroundStyle(Color(nsColor: NSColor(rgb: 0x57606A)))
                        .fixedSize(horizontal: false, vertical: true)
                }
            case .code(_, let lines):
                MarkedText(lines.joined(separator: "\n"), mark).font(.system(size: 12, design: .monospaced)).foregroundStyle(Self.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: NSColor(rgb: 0xF6F8FA))))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: NSColor(rgb: 0xD0D7DE)), lineWidth: 1))
            }
        }
    }

    /// The text as written: prose in the app's font, fenced code in its own box.
    @ViewBuilder private func textBody(_ marks: [FindMarks]?) -> some View {
        ForEach(Array(MailTextParts.split(confirm.body.trimmingCharacters(in: .whitespacesAndNewlines)).enumerated()), id: \.offset) { i, part in
            switch part {
            case .prose(let t):
                MarkedText(t, marks[part: i]).font(MS.font(13.5)).foregroundStyle(MS.ink).lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            case .code(let t):
                MarkedText(t.isEmpty ? " " : t, marks[part: i]).font(MS.mono(12)).foregroundStyle(MS.ink2)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(MS.code))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(MS.line, lineWidth: 1))
            }
        }
    }

    private func quotedLine(_ q: StoredMessage) -> String {
        let mine = q.from?.email.lowercased() == mail.account?.email.lowercased()
        let whose = mine ? "your email" : "\(q.from?.name ?? q.from?.email ?? "their")'s email"
        let what = "\(whose) of \(Format.full(q.date))"
        return confirm.record.kind == .forward ? "Forwarded below it: \(what)" : "Quoted below your text when sent: \(what)"
    }
}

/// A draft's text in prose and fenced code parts.
enum MailTextParts {
    enum Part {
        case prose(String), code(String)
        var text: String { switch self { case .prose(let t), .code(let t): return t } }
    }

    static func split(_ text: String) -> [Part] {
        var out: [Part] = []
        var prose: [String] = []
        var code: [String]?
        func flushProse() {
            let p = prose.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !p.isEmpty { out.append(.prose(p)) }
            prose = []
        }
        for line in text.components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                if let c = code { out.append(.code(c.joined(separator: "\n"))); code = nil } else { flushProse(); code = [] }
            } else if code != nil {
                code?.append(line)
            } else {
                prose.append(line)
            }
        }
        if let c = code { out.append(.code(c.joined(separator: "\n"))) }
        flushProse()
        return out
    }
}

extension AppModel {
    /// The review's Change menu: the body ends with that signature (or none). Saved and kept as a version, so the
    /// email sent is the one on screen; an open draft takes the new text.
    func mailSetConfirmSignature(_ next: Signature?) {
        guard var c = confirm, let drafts = mail.drafts, let store = signatureStore else { return }
        let sigs = store.loadSignatures()
        let body = sigs.swap(in: c.body, to: next)
        guard body != c.body, let r = drafts.load(c.record.draftId) else { return }
        do {
            c.record = try drafts.save(r, body: body, by: "user")
            _ = try? drafts.settle(r.draftId, keep: AppSettings.load().keepVersions)
            c.body = body
            confirm = c
            if let open = compose, open.record.draftId == r.draftId { open.reloadFromDisk() }
            hub.current.mail.notice = next.map { "signature · \($0.name)" } ?? "no signature"
        } catch {
            mail.failed("drafts", "signature: \(error)")
        }
    }
}

// MARK: delete

struct MailDeleteDraft: View {
    let draft: DraftRecord
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "trash").font(MS.font(15, .semibold)).foregroundStyle(MS.danger)
                    .frame(width: 36, height: 36).background(Circle().fill(MS.dangerBg))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Delete this draft?").font(MS.title).foregroundStyle(MS.ink)
                    Text(draft.subject.isEmpty ? "(no subject)" : draft.subject).font(MS.body).foregroundStyle(MS.ink3).lineLimit(1)
                }
            }
            .padding(.bottom, 12)
            Text("The draft and its versions are removed from your library. Agent sessions are told it was deleted.")
                .font(MS.body).foregroundStyle(MS.muted).fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 18)
            HStack(spacing: 8) {
                Spacer()
                MButton("Keep it", small: false, help: "Keep the draft (esc)") { model.deleteDraft = nil }
                MButton("Delete", icon: "trash", kind: .danger, small: false, help: "Delete the draft (↩)") { model.confirmDelete() }
            }
        }
        .padding(22)
        .frame(width: 440)
        .msFloating(radius: 16)
    }
}

/// The accounts under a new email's From line.
private struct MailDraftAccounts: View {
    @ObservedObject var compose: ComposeModel
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ZStack {
            if let row = compose.picking {
                MailPopover(anchor: .from, width: 450, leading: true, dismiss: { model.closeDraftAccounts(compose) }) {
                    MailAccountList(row: row) { model.sendDraft(from: $0) }
                }
            }
        }
        .animation(MS.quick, value: compose.picking != nil)
    }
}

// MARK: popovers (⌘O, ⌘Y, From)

/// A floating panel under the button that opened it (or under the top right of the window); a click outside closes.
struct MailPopover<Content: View>: View {
    let anchor: MailComposeAnchors.Key?
    let width: CGFloat
    /// It begins where the button begins, instead of ending where it ends.
    var leading = false
    let dismiss: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        GeometryReader { g in
            let origin = g.frame(in: .global).origin
            let a = anchor.flatMap { MailComposeAnchors.frames[$0] }
            let x = a.map { min(max(12, (leading ? $0.minX : $0.maxX - width) - origin.x), g.size.width - width - 12) } ?? (g.size.width - width) / 2
            let y = a.map { $0.maxY - origin.y + 6 } ?? 90
            ZStack(alignment: .topLeading) {
                Color.black.opacity(0.001)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: dismiss)
                content()
                    .frame(width: width)
                    .frame(maxHeight: max(200, g.size.height - y - 24), alignment: .top)
                    .fixedSize(horizontal: false, vertical: true)
                    .msFloating(radius: 12)
                    .offset(x: x, y: y)
            }
        }
        .transition(.scale(scale: 0.97, anchor: .top).combined(with: .opacity))
    }
}

/// ⌘O: the topic's drafts (or the new emails), newest first. A click picks, Open (or a double click) loads it; the
/// open one is kept. 🗑 twice deletes.
struct MailDraftsPanel: View {
    let picker: DraftPickerState
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(picker.title == "new emails" ? "NEW EMAILS" : "DRAFTS ON THIS TOPIC")
                    .font(MS.font(11, .semibold)).foregroundStyle(MS.muted)
                Spacer()
                Text("\(picker.rows.count)").font(MS.font(11, .semibold)).foregroundStyle(MS.faint)
            }
            .padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 4)
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(Array(picker.rows.enumerated()), id: \.element.id) { i, d in
                        MailPickerRow(draft: d, firstLine: model.firstLine(of: d), selected: i == picker.row,
                                      open: d.draftId == picker.openId, armed: picker.armed == d.draftId,
                                      pick: { model.draftPicker?.row = i; model.draftPicker?.armed = nil },
                                      load: { load(i) },
                                      delete: { delete(i) })
                    }
                }
            }
            .frame(maxHeight: 320)
            .fixedSize(horizontal: false, vertical: true)
            Rectangle().fill(MS.line).frame(height: 1).padding(.vertical, 4)
            HStack(spacing: 8) {
                MButton("New draft", icon: "plus", kind: .ghost, help: "A new draft of the same sort; the open one is kept (⌘N or n)") {
                    model.handleDraftPicker(picker, chars: "c", isEscape: false, isReturn: false)
                }
                Spacer()
                MButton("Open", kind: .primary, help: "Load the picked draft (↩) · the open one is kept") { load(picker.row) }
                    .disabled(!picker.rows.indices.contains(picker.row))
            }
            .padding(.horizontal, 4).padding(.bottom, 2)
        }
        .padding(6)
    }

    private func load(_ i: Int) {
        var p = picker
        p.row = i
        p.armed = nil
        model.handleDraftPicker(p, chars: "", isEscape: false, isReturn: true)
    }

    /// First click arms the row (it turns red), the second deletes it; the open draft is deleted in the draft (⌘⌫).
    private func delete(_ i: Int) {
        var p = picker
        p.row = i
        if p.armed != p.rows[i].draftId { p.armed = nil }
        model.handleDraftPicker(p, chars: "x", isEscape: false, isReturn: false)
    }
}

struct MailPickerRow: View {
    let draft: DraftRecord
    let firstLine: String
    let selected: Bool
    let open: Bool
    let armed: Bool
    let pick: () -> Void
    let load: () -> Void
    let delete: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            MailKindTag(mode: draft.mode).padding(.top, 1).frame(width: 92, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(who).font(MS.font(13, .semibold)).foregroundStyle(armed ? MS.danger : MS.ink).lineLimit(1)
                Text(armed ? "Click the bin again to delete it and its versions" : (firstLine.isEmpty ? "Empty draft" : firstLine))
                    .font(MS.small).foregroundStyle(armed ? MS.danger : MS.muted).lineLimit(1)
            }
            Spacer(minLength: 4)
            ZStack(alignment: .topTrailing) {
                Text(open ? "now" : MailWhen.short(draft.recency)).font(MS.small).foregroundStyle(MS.muted)
                    .opacity(hovering && !open ? 0 : 1)
                if !open {
                    Button(action: delete) {
                        Image(systemName: "trash").font(MS.font(11.5)).foregroundStyle(armed ? MS.danger : MS.ink3)
                            .frame(width: 22, height: 20)
                    }
                    .buttonStyle(.plain)
                    .opacity(hovering || armed ? 1 : 0)
                    .help("Delete this draft (x twice)")
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(armed ? MS.dangerBg : (selected ? MS.selBg : (hovering ? MS.hover : .clear))))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2, perform: load)
        .onTapGesture(perform: pick)
        .animation(MS.quick, value: hovering)
        .animation(MS.quick, value: armed)
        .help(open ? "The draft open now" : "Double-click to load it (the open one is kept)")
    }

    private var who: String {
        let author = draft.createdBy == "user" ? "You" : draft.createdBy.capitalizedFirst
        var s = author
        if open { s += " · open now" } else if draft.youEdited { s += " · you edited" } else if draft.agentEdited { s += " · \(draft.lastEditedBy) edited" }
        return s
    }
}

/// ⌘Y: the draft's versions, newest on top. Restore rolls back (asks first; what you have now stays a version),
/// Compare shows what changed between the picked version and the draft now.
struct MailVersionsPanel: View {
    let state: VersionsState
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var preview = MailComposePreview.shared
    @State private var compare = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("VERSIONS").font(MS.font(11, .semibold)).foregroundStyle(MS.muted)
                if state.readOnly { MTag(text: "Look only", fg: MS.accent, bg: MS.selBg) }
                Spacer()
                Text("the newest \(state.keep) are kept").font(MS.font(11)).foregroundStyle(MS.faint)
            }
            .padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 4)
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(Array(state.rows.enumerated()), id: \.element.n) { i, v in
                        row(v, index: i)
                    }
                    if state.rows.isEmpty {
                        Text("No versions yet. One is kept each time you leave the draft or press ⌘S.")
                            .font(MS.small).foregroundStyle(MS.muted).padding(10)
                    }
                }
            }
            .frame(maxHeight: 260)
            .fixedSize(horizontal: false, vertical: true)
            if compare || preview.compare, let v = selected, v.n != 0 { diff(v).transition(.opacity) }
            Rectangle().fill(MS.line).frame(height: 1).padding(.vertical, 4)
            footer
        }
        .padding(6)
        .animation(MS.spring, value: compare)
        .animation(MS.spring, value: state.confirmRollback)
    }

    private var selected: DraftVersion? { state.rows.indices.contains(state.row) ? state.rows[state.row] : nil }

    private func isSameAsNow(_ v: DraftVersion) -> Bool { v.n == 0 || v.matches(state.now.asRecord(state.draftId), body: state.now.body) }

    private func row(_ v: DraftVersion, index: Int) -> some View {
        let picked = index == state.row
        let isNow = v.n == 0
        let older = state.rows.indices.contains(index + 1) ? state.rows[index + 1] : nil
        return HStack(alignment: .top, spacing: 8) {
            Text(isNow ? "Now" : "v\(v.n)").font(MS.font(13, .semibold))
                .foregroundStyle(isNow ? MS.accent : (v.kind == .rollback ? MS.accent : MS.ink))
                .frame(width: 44, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(author(v, now: isNow)).font(MS.font(13, .medium)).foregroundStyle(v.by == "user" ? MS.ink : MS.ai).lineLimit(1)
                Text(change(v, older: older)).font(MS.small).foregroundStyle(MS.muted).lineLimit(1)
            }
            Spacer(minLength: 4)
            Text(isNow ? "now" : MailWhen.short(v.at)).font(MS.small).foregroundStyle(MS.muted)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(state.confirmRollback == v.n ? MS.warnBg : (picked ? MS.selBg : .clear)))
        .contentShape(Rectangle())
        .onTapGesture { model.versionsView?.row = index; model.versionsView?.confirmRollback = nil }
        .help(isNow ? "The draft as it is now" : "Version \(v.n) · \(v.words) words")
    }

    private func author(_ v: DraftVersion, now: Bool) -> String {
        let who = v.by == "user" ? "You" : v.by.capitalizedFirst
        if now { return who + (v.by == "user" ? ", typing" : ", just now") }
        return v.kind == .rollback ? "\(who) · rolled back" : who
    }

    /// What this version changed from the one before it: words added or taken out, or the rollback.
    private func change(_ v: DraftVersion, older: DraftVersion?) -> String {
        if v.kind == .rollback { return "back to v\(v.rollbackOf ?? 0)" }
        guard let older else { return v.n == 0 ? "\(v.words) words" : "first version · \(v.words) words" }
        let d = v.words - older.words
        var parts: [String] = []
        if d != 0 { parts.append(d > 0 ? "+\(d) words" : "−\(-d) words") }
        if v.subject != older.subject { parts.append("new subject") }
        if v.to != older.to || v.cc != older.cc { parts.append("recipients changed") }
        if v.attachments != older.attachments { parts.append("attachments changed") }
        if parts.isEmpty {
            let ch = v.lineChanges(from: older)
            parts.append(ch.added + ch.removed > 0 ? "reworded \(max(ch.added, ch.removed)) line\(max(ch.added, ch.removed) == 1 ? "" : "s")" : "same text")
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private var footer: some View {
        if let n = state.confirmRollback {
            VStack(alignment: .leading, spacing: 8) {
                Text("Roll back to v\(n)? The draft takes its text; what you have now is kept as a version.")
                    .font(MS.small).foregroundStyle(MS.ink2).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Spacer()
                    MButton("Cancel", help: "Keep the draft as it is (esc)") {
                        model.handleVersions(state, chars: "", isEscape: false, isReturn: false)
                    }
                    MButton("Roll back", icon: "arrow.uturn.backward", kind: .primary, help: "Roll back (↩ or y)") {
                        model.handleVersions(state, chars: "y", isEscape: false, isReturn: false)
                    }
                }
            }
            .padding(.horizontal, 6).padding(.bottom, 4)
        } else {
            HStack(spacing: 8) {
                if state.readOnly {
                    Text("To roll back, edit the draft first (e)").font(MS.small).foregroundStyle(MS.muted)
                }
                Spacer()
                if let v = selected {
                    MButton(compare || preview.compare ? "Hide changes" : "Compare", small: true, help: "What changed between this version and now") {
                        compare.toggle()
                        preview.compare = false
                    }
                    .disabled(isSameAsNow(v))
                    if !state.readOnly {
                        MButton(v.n == 0 ? "Restore" : "Restore v\(v.n)", kind: .primary,
                                help: "Roll back to this version (↩) · asks first") {
                            model.handleVersions(state, chars: "", isEscape: false, isReturn: true)
                        }
                        .disabled(isSameAsNow(v))
                    }
                }
            }
            .padding(.horizontal, 4).padding(.bottom, 2)
        }
    }

    /// The picked version against the draft now: lines only in the version (red), only now (green).
    private func diff(_ v: DraftVersion) -> some View {
        let lines = MailLineDiff.lines(from: v.body, to: state.now.body)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("v\(v.n) → now").font(MS.font(11, .semibold)).foregroundStyle(MS.muted)
                Spacer()
                let ch = state.now.lineChanges(from: v)
                Text("+\(ch.added) −\(ch.removed) lines").font(MS.font(11)).foregroundStyle(MS.faint)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, l in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(l.mark).font(MS.mono(11)).foregroundStyle(l.color).frame(width: 10)
                            Text(l.text.isEmpty ? " " : l.text).font(MS.font(12)).foregroundStyle(l.kind == .same ? MS.muted : MS.ink)
                                .strikethrough(l.kind == .removed, color: MS.danger.opacity(0.6))
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8).padding(.vertical, 1)
                        .background(l.background)
                    }
                }
                .padding(.vertical, 4)
            }
            .frame(maxHeight: 200)
            .fixedSize(horizontal: false, vertical: true)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(MS.card))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .padding(.horizontal, 6)
        }
        .padding(.top, 4)
    }
}

/// A line-by-line comparison of two texts, in reading order.
enum MailLineDiff {
    enum Kind { case same, added, removed }
    struct Line {
        var kind: Kind
        var text: String
        var mark: String { kind == .added ? "+" : (kind == .removed ? "−" : "") }
        var color: Color { kind == .added ? MS.ok : (kind == .removed ? MS.danger : MS.faint) }
        var background: Color { kind == .added ? MS.okBg : (kind == .removed ? MS.dangerBg : .clear) }
    }

    static func lines(from old: String, to new: String) -> [Line] {
        let a = old.components(separatedBy: "\n"), b = new.components(separatedBy: "\n")
        let diff = b.difference(from: a)
        var removed = Set<Int>(), inserted = Set<Int>()
        for c in diff {
            switch c {
            case .remove(let o, _, _): removed.insert(o)
            case .insert(let o, _, _): inserted.insert(o)
            }
        }
        var out: [Line] = []
        var i = 0, j = 0
        while i < a.count || j < b.count {
            if i < a.count, removed.contains(i) { out.append(Line(kind: .removed, text: a[i])); i += 1 } else if j < b.count, inserted.contains(j) {
                out.append(Line(kind: .added, text: b[j])); j += 1
            } else {
                if j < b.count { out.append(Line(kind: .same, text: b[j])) }
                i += 1; j += 1
            }
        }
        return out
    }
}

// MARK: sending

/// The 10 s hold as a floating bar (Undo, Send now, a bar that runs down), then "Sent". A send that was interrupted
/// is told by the notice toast and marked on the draft.
struct MailSendToasts: View {
    @EnvironmentObject private var hub: AccountHub

    var body: some View {
        // An email goes out from its account, whichever is on screen.
        VStack(spacing: 0) {
            ForEach(hub.models) { m in MailSendToast(model: m, send: m.send, preview: MailComposePreview.shared) }
        }
    }
}

struct MailSendToast: View {
    let model: AppModel
    @ObservedObject var send: SendController
    @ObservedObject var preview: MailComposePreview
    @EnvironmentObject private var hub: AccountHub
    @State private var last: SendController.Hold?
    @State private var people = ""

    private var isOnScreen: Bool { model === hub.current }
    private var hold: SendController.Hold? { (isOnScreen ? preview.hold : nil) ?? send.hold }
    private var stamp: SendController.Stamp? { (isOnScreen ? preview.stamp : nil) ?? send.stamp }

    var body: some View {
        ZStack {
            if let h = hold {
                holding(h).transition(.move(edge: .bottom).combined(with: .opacity))
            } else if let s = stamp {
                sent(s).transition(.scale(scale: 0.96).combined(with: .opacity))
            }
        }
        .animation(MS.spring, value: hold?.draftId)
        .animation(MS.spring, value: stamp?.at)
        .onChange(of: hold?.draftId) { _, id in
            guard let h = hold, id != nil else { return }
            last = h
            people = names(h)
        }
        .onAppear {
            if let h = hold { last = h; people = names(h) }
        }
    }

    private func holding(_ h: SendController.Hold) -> some View {
        let left = Int(h.remaining.rounded(.up))
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "paperplane.fill").font(MS.font(15)).foregroundStyle(MS.accent)
                    .frame(width: 32, height: 32).background(Circle().fill(MS.selBg))
                VStack(alignment: .leading, spacing: 2) {
                    Text(hub.several ? "Sending from \(model.accountTitle)" : "Sending “\(h.subject)”").font(MS.font(13, .semibold)).foregroundStyle(MS.ink).lineLimit(1)
                    HStack(spacing: 0) {
                        Text(hub.several ? h.subject : (people.isEmpty ? h.recipients : people)).truncationMode(.tail)
                        Text(" · \(h.leaving ? "on its way" : "in \(left) second\(left == 1 ? "" : "s")")").fixedSize()
                    }
                        .font(MS.small).foregroundStyle(MS.muted).lineLimit(1)
                        .contentTransition(.numericText(countsDown: true))
                        .animation(MS.quick, value: left)
                }
                Spacer(minLength: 8)
                if h.track == true {
                    Image(systemName: "bookmark.fill").font(MS.font(11)).foregroundStyle(MS.accent).help("Tracked after sending")
                }
                if !h.leaving {
                    MButton("Undo", icon: "arrow.uturn.backward", help: "Undo · back to the draft (u)") {
                        if preview.hold != nil { preview.hold = nil } else { send.cancel() }
                    }
                    MButton("Send now", kind: .ghost, help: "Send without waiting (⌘⇧↩)") {
                        if preview.hold != nil { preview.hold = nil; preview.stamp = .init(subject: h.subject, at: Date()) } else { send.sendNow() }
                    }
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Rectangle().fill(MS.line)
                    Rectangle().fill(MS.btn)
                        .frame(width: g.size.width * max(0, min(1, h.remaining / SendController.holdSeconds)))
                        .animation(.linear(duration: 0.1), value: h.remaining)
                }
            }
            .frame(height: 3)
        }
        .frame(width: hub.several ? 600 : 540)
        .msFloating(radius: 14)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func sent(_ s: SendController.Stamp) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark").font(MS.font(14, .bold)).foregroundStyle(MS.ok)
                .frame(width: 32, height: 32).background(Circle().fill(MS.okBg))
            VStack(alignment: .leading, spacing: 2) {
                Text(hub.several ? "Sent from \(model.accountTitle)" : "Sent").font(MS.font(13, .semibold)).foregroundStyle(MS.ink)
                Text(sentDetail(s)).font(MS.small).foregroundStyle(MS.muted).lineLimit(1)
            }
            Spacer(minLength: 8)
            MButton("View", kind: .link, help: "Open Sent (5)") { hub.bring(model) { model.goTab(5) } }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .frame(width: 400)
        .msFloating(radius: 14)
    }

    private func sentDetail(_ s: SendController.Stamp) -> String {
        var d = s.subject + " · \(MailWhen.clock(s.at))"
        if last?.track == true {
            let at = TrackingRules.followUpTime(after: s.at, window: AppSettings.load().replyWindow)
            d += " · follow up \(at.formatted(.dateTime.weekday(.abbreviated).hour().minute()))"
        }
        return d
    }

    /// "to Sam Ortiz and 2 others", read once per hold from the draft.
    private func names(_ h: SendController.Hold) -> String {
        guard let r = model.mail.drafts?.load(h.draftId) else { return "" }
        let all = r.toAddresses + r.ccAddresses + r.bccAddresses
        guard let first = all.first else { return "" }
        let n = all.count - 1
        return "to \(first.name ?? first.email)" + (n > 0 ? " and \(n) other\(n == 1 ? "" : "s")" : "")
    }
}

/// Preview-only state (`-previewOnly`): a send hold or a sent stamp drawn without sending anything, and panels
/// opened in a given state for screenshots.
@MainActor
final class MailComposePreview: ObservableObject {
    static let shared = MailComposePreview()
    @Published var hold: SendController.Hold?
    @Published var stamp: SendController.Stamp?
    @Published var compare = false
    @Published var writing = false
}
