import MossMailCore
import SwiftUI

// Writing mail in the Mail look (DESIGN.md §41): the draft beside the list, the Drafts tab, the send review, the
// 10 s hold, the drafts list (⌘O) and versions (⌘Y). Every key of the Terminal look still works; these are the same
// model functions behind buttons, menus and clicks.

/// The open draft in the right pane: the message it answers above (collapsed), then the draft card.
struct MailComposePane: View {
    @ObservedObject var compose: ComposeModel
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController
    @StateObject private var editor = MailEditorHandle()
    @FocusState private var focus: ComposeModel.Field?
    @State private var showCc = false
    @State private var quotedOpen = false
    @State private var showWriting = false
    private var writingShown: Bool { showWriting && compose.record.threadId != nil }
    @State private var signatures = SignatureSettings()
    @State private var sizes: [String: Int64] = [:]
    /// Narrow card (the writing pane is open, or a small window): the header drops words and keeps icons.
    @State private var narrow = false
    @State private var overFrom = false

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                topBar
                VStack(alignment: .leading, spacing: 12) {
                    context
                    card
                }
                .frame(maxWidth: 920, alignment: .leading)
                .padding(.horizontal, 28)
                .padding(.bottom, 22)
                .frame(maxWidth: .infinity)
            }
            if showWriting, let t = compose.record.threadId {
                MailWritingPane(threadId: t, sessions: mail.sessions) { model.leavingPane { withAnimation(MS.spring) { showWriting = false } } }
                    .frame(width: 360)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .background(MS.bg)
        .onChange(of: compose.field) { _, f in
            if f == .cc { showCc = true }
            // nil comes with the keyboard already moved (to the body on ↩, to Vim, or nowhere on esc). Telling SwiftUI
            // then makes it resign the field it still thinks is focused, which took the keyboard from the body again.
            if f == nil, !((NSApp.keyWindow?.firstResponder as? NSTextView)?.isFieldEditor ?? false) { return }
            focus = f
        }
        .onChange(of: focus) { _, f in if f != nil { compose.field = f } }
        .onChange(of: compose.record.attachments) { _, _ in loadSizes() }
        .onReceive(MailComposePreview.shared.$writing) { if $0 { showWriting = true } }
        .onChange(of: writingShown) { _, open in model.look.noteSidePane("draft:\(compose.record.draftId)", width: open ? 361 : nil) }
        .onDisappear { model.look.noteSidePane("draft:\(compose.record.draftId)", width: nil) }
        .onAppear {
            showCc = !compose.cc.isEmpty
            signatures = model.signatureStore?.loadSignatures() ?? SignatureSettings()
            loadSizes()
            if let f = compose.startField { compose.field = f }
        }
    }

    // MARK: above the card

    private var returnLabel: String {
        guard case .draft(_, let n, let thread) = model.screen else { return "Back" }
        if thread != nil { return "Thread" }
        return MailTabs.titles.indices.contains(n - 1) ? MailTabs.titles[n - 1] : "Back"
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            MButton(returnLabel, icon: "chevron.left", help: "Back (esc) · the draft is kept and saved as a version") {
                model.leavingPane { Task { await model.closeDraft() } }
            }
            Spacer(minLength: 12)
        }
        .padding(.horizontal, 28).padding(.top, 14).padding(.bottom, 10)
        .frame(maxWidth: 976)
        .frame(maxWidth: .infinity)
    }

    /// The topic's name, and for a reply or forward the message it answers, one line until clicked.
    private var context: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(MS.font(22, .bold)).kerning(-0.3)
                .foregroundStyle(MS.ink).lineLimit(2)
            if let q = compose.quoted { quotedCard(q) }
        }
    }

    private var title: String {
        if let q = compose.quoted { return DraftGroup.topic(q.subject) }
        let s = compose.subject.trimmingCharacters(in: .whitespaces)
        if compose.record.kind == .new { return s.isEmpty ? "New email" : s }
        return DraftGroup.topic(s)
    }

    private func quotedCard(_ q: StoredMessage) -> some View {
        let name = q.from?.name ?? q.from?.email ?? "Unknown"
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(MS.spring) { quotedOpen.toggle() }
            } label: {
                HStack(alignment: .top, spacing: 12) {
                    Avatar(name: name, email: q.from?.email ?? "", size: 30)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(name).font(MS.font(13, .semibold)).foregroundStyle(MS.ink).lineLimit(1)
                            Text(compose.record.kind == .forward ? "· the message you forward" : "· the message you answer")
                                .font(MS.small).foregroundStyle(MS.muted).lineLimit(1).layoutPriority(-1)
                        }
                        if quotedOpen {
                            Text("to " + q.to.map(\.display).joined(separator: ", ")).font(MS.small).foregroundStyle(MS.muted).lineLimit(1)
                        } else {
                            Text(q.snippet).font(MS.body).foregroundStyle(MS.ink3).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 8)
                    HStack(spacing: 6) {
                        if !q.attachments.isEmpty { Image(systemName: "paperclip").font(MS.font(11)).foregroundStyle(MS.muted) }
                        Text(Format.full(q.date)).font(MS.small).foregroundStyle(MS.muted).lineLimit(1).fixedSize()
                        Image(systemName: "chevron.down").font(MS.font(10, .semibold)).foregroundStyle(MS.faint)
                            .rotationEffect(.degrees(quotedOpen ? 180 : 0))
                    }
                    .padding(.top, 2)
                }
                .padding(.horizontal, 12).padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(quotedOpen ? "Hide the message" : "Show the whole message")
            if quotedOpen {
                ScrollView {
                    Text((q.textBody ?? q.snippet).trimmingCharacters(in: .whitespacesAndNewlines))
                        .font(MS.body).foregroundStyle(MS.ink2).lineSpacing(4)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, 54).padding(.trailing, 16).padding(.bottom, 12)
                }
                .frame(maxHeight: 220)
                .transition(.opacity)
            }
        }
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(MS.card))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(MS.line, lineWidth: 1))
    }

    // MARK: the card

    private var card: some View {
        let vim = compose.vim != nil
        return VStack(spacing: 0) {
            cardHeader.disabled(vim).opacity(vim ? 0.45 : 1)
                .onGeometryChange(for: Bool.self) { $0.size.width < 780 } action: { narrow = $0 }
            banner
            Group {
                if compose.record.kind == .new || model.hub.several { fromRow }
                MailRecipientRow(label: "To", field: .to, text: $compose.to, compose: compose, focus: $focus) {
                    HStack(spacing: 2) {
                        if !showCc {
                            MButton("Cc", kind: .ghost, help: "Add Cc") { withAnimation(MS.spring) { showCc = true }; compose.field = .cc }
                        }
                        if !compose.showBcc {
                            MButton("Bcc", kind: .ghost, help: "Show the Bcc field (⌘⇧B)") {
                                withAnimation(MS.spring) { compose.showBcc = true }
                                compose.field = .bcc
                            }
                        }
                    }
                }
                if showCc {
                    MailRecipientRow(label: "Cc", field: .cc, text: $compose.cc, compose: compose, focus: $focus) { EmptyView() }
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
                if compose.showBcc {
                    MailRecipientRow(label: "Bcc", field: .bcc, text: $compose.bcc, compose: compose, focus: $focus) {
                        MButton("", icon: "xmark", kind: .ghost, help: "Hide the Bcc field (⌘⇧B)") {
                            withAnimation(MS.spring) { compose.showBcc = false }
                        }
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
                subjectRow
                toolbar
            }
            .disabled(vim).opacity(vim ? 0.45 : 1)
            editorArea
            if !compose.record.attachments.isEmpty { attachments.disabled(vim) }
            if let e = compose.error ?? compose.vimMissing {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                    Text(e.capitalizedFirst).lineLimit(2)
                    Spacer()
                }
                .font(MS.small).foregroundStyle(compose.error != nil ? MS.danger : MS.warn)
                .padding(.horizontal, 16).padding(.bottom, 8)
            }
            footer.disabled(vim).opacity(vim ? 0.45 : 1)
        }
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(MS.bg))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(vim ? MS.ok.opacity(0.6) : MS.line2, lineWidth: 1))
        .shadow(color: Color(nsColor: .dynamic(0x000000, 0x000000, alpha: 0.07, darkAlpha: 0)), radius: 15, y: 8)
        .animation(MS.spring, value: showCc)
        .animation(MS.spring, value: compose.showBcc)
        .animation(MS.spring, value: vim)
        .animation(MS.spring, value: compose.record.attachments)
    }

    private var headline: String {
        let people = EmailAddress.parseList(compose.to.replacingOccurrences(of: ";", with: ","))
        let first = people.first.map { $0.name ?? $0.email }
        let more = people.count - 1
        switch compose.record.mode {
        case "reply": return first.map { "Reply to \($0)" } ?? "Reply"
        case "reply-all":
            guard let first else { return "Reply all" }
            let others = more + EmailAddress.parseList(compose.cc).count
            return others > 0 ? "Reply all to \(first) and \(others) other\(others == 1 ? "" : "s")" : "Reply all to \(first)"
        case "forward": return first.map { "Forward to \($0)" } ?? "Forward"
        default: return first.map { "New email to \($0)" + (more > 0 ? " +\(more)" : "") } ?? "New email"
        }
    }

    private var cardHeader: some View {
        HStack(spacing: 8) {
            MailKindTag(mode: compose.record.mode).fixedSize()
            Text(headline).font(MS.font(13, .semibold)).foregroundStyle(MS.ink).lineLimit(1).layoutPriority(1)
            if compose.siblings > 0 { siblingsLink }
            MailDraftTags(draft: compose.record).fixedSize()
            Spacer(minLength: 8)
            if compose.record.kind == .reply {
                MSSegmented(options: [(false, "Reply"), (true, "Reply all")], selection: Binding(
                    get: { compose.record.mode == "reply-all" },
                    set: { all in if all != (compose.record.mode == "reply-all") { model.toggleReplyAll() } }))
                    .help("Reply ⇄ reply all · adds or removes the others (⌘⇧R)")
                    .fixedSize()
            }
            Group {
                if narrow {
                    IconButton(icon: "doc.on.doc", help: "All drafts on this topic (⌘O)") { model.openDraftPicker() }
                        .background(MailAnchorReader(key: .drafts))
                    IconButton(icon: "clock.arrow.circlepath", help: "Versions (⌘Y)") {
                        model.openVersions(draftId: compose.record.draftId, readOnly: false)
                    }
                    .background(MailAnchorReader(key: .versions))
                } else {
                    MButton("Drafts", icon: "doc.on.doc", kind: .ghost, help: "All drafts on this topic (⌘O)") { model.openDraftPicker() }
                        .background(MailAnchorReader(key: .drafts))
                    MButton("History", icon: "clock.arrow.circlepath", kind: .ghost, help: "Versions (⌘Y)") {
                        model.openVersions(draftId: compose.record.draftId, readOnly: false)
                    }
                    .background(MailAnchorReader(key: .versions))
                }
            }
            .fixedSize()
        }
        .padding(.leading, 14).padding(.trailing, 10).frame(height: 48)
        .overlay(alignment: .bottom) { Rectangle().fill(MS.line).frame(height: 1) }
    }

    /// "· 2 more drafts on this topic", or "+2" when the card is narrow: opens the drafts list.
    private var siblingsLink: some View {
        let n = compose.siblings
        let where_ = compose.record.threadId == nil ? "of new emails" : "on this topic"
        let agents = compose.agentSiblings > 0 ? " · \(compose.agentSiblings) by an agent" : ""
        return Button { model.openDraftPicker() } label: {
            if narrow {
                Text("+\(n)").font(MS.font(11, .semibold)).foregroundStyle(MS.ink3)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(MS.hover))
            } else {
                Text("· \(n) more draft\(n == 1 ? "" : "s") \(where_)\(agents)")
                    .font(MS.small).foregroundStyle(MS.muted).lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        // The words give way first when the header is tight (they end in "…"); the full text is in the tooltip.
        .fixedSize(horizontal: narrow, vertical: false)
        .layoutPriority(-1)
        .help("\(n) more draft\(n == 1 ? "" : "s") \(where_)\(agents) · all drafts on this topic (⌘O)")
    }

    /// A send that was cut off, or an agent asking to send: said once, above the fields.
    @ViewBuilder private var banner: some View {
        switch compose.record.status {
        case .sendInterrupted:
            MailBanner(icon: "exclamationmark.octagon.fill", fg: MS.danger, bg: MS.dangerBg,
                       text: "This send was interrupted, so nothing went out. Send it again when it's ready.")
        case .sendRequested:
            MailBanner(icon: "sparkles", fg: MS.ai, bg: MS.aiBg,
                       text: "\((compose.record.sendRequestedBy ?? "An agent").capitalizedFirst) asked to send this email. Nothing goes out until you send it.") {
                MButton("Review", help: "Review the agent's request") {
                    model.requestSend(draftId: compose.record.draftId, requestedBy: compose.record.sendRequestedBy ?? "agent")
                }
            }
        default:
            EmptyView()
        }
    }

    private var fromRow: some View {
        let open = compose.picking != nil
        return MailFieldRow(label: "From", focused: open) {
            if model.hub.senders.count > 1, compose.canChangeAccount {
                Button { model.pickDraftAccount() } label: {
                    HStack(spacing: 8) {
                        MailFromAccount()
                        Image(systemName: "chevron.down").font(MS.font(9, .bold)).foregroundStyle(MS.ink3)
                    }
                    .padding(.leading, 5).padding(.trailing, 9).frame(height: 28)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(open ? MS.bg : MS.hover.opacity(overFrom ? 1 : 0)))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(open || overFrom ? MS.selLine : MS.line2, lineWidth: 1))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).padding(.leading, -5)
                .onHover { overFrom = $0 }
                .help("Send it from another account (a, outside the text)")
                .background(MailAnchorReader(key: .from))
                Spacer(minLength: 8)
                HStack(spacing: 7) { Kbd("a"); Text("changes it").font(MS.small).foregroundStyle(MS.muted) }.fixedSize()
            } else if model.hub.several {
                MailFromAccount()
                Spacer(minLength: 0)
            } else {
                Text(mail.account.map { a in a.displayName.map { "\($0) <\(a.email)>" } ?? a.email } ?? compose.record.from)
                    .font(MS.body).foregroundStyle(MS.ink3).lineLimit(1)
                Spacer(minLength: 0)
            }
        }
        .background(open ? MS.selBg : .clear)
        .animation(MS.quick, value: open)
    }

    private var subjectRow: some View {
        MailFieldRow(label: "Subject", focused: focus == .subject) {
            TextField("", text: $compose.subject, prompt: Text("Subject").foregroundStyle(MS.faint))
                .textFieldStyle(.plain)
                .font(MS.font(13.5, .semibold)).foregroundStyle(MS.ink)
                .focused($focus, equals: .subject)
                .onChange(of: compose.subject) { _, _ in compose.headersChanged() }
                .onSubmit { compose.focusEditor() }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 2) {
            IconButton(icon: "list.bullet", help: "Bulleted list") { editor.togglePrefix("- ") }
            IconButton(icon: "text.quote", help: "Quote") { editor.togglePrefix("> ") }
            IconButton(icon: "chevron.left.forwardslash.chevron.right", help: "Code block (⌘⇧C)") { compose.insertCode?() }
            toolbarDivider
            IconButton(icon: "paperclip", help: "Attach a file (⌘⇧A)") { compose.attach() }
            if AppSettings.vimEditingOn {
                toolbarDivider
                MButton("Vim", icon: "terminal", kind: .ghost, help: "Edit the text in Vim (⌘E)") { compose.openVim() }
            }
            Spacer(minLength: 8)
            Button { model.openVersions(draftId: compose.record.draftId, readOnly: false) } label: {
                MailSavedLabel(compose: compose)
            }
            .buttonStyle(.plain)
            .help("Saved as you type · leaving the draft or ⌘S keeps a version · click for versions (⌘Y)")
        }
        .padding(.horizontal, 8).frame(height: 40)
        .overlay(alignment: .bottom) { Rectangle().fill(MS.line).frame(height: 1) }
    }

    private var toolbarDivider: some View {
        Rectangle().fill(MS.line2).frame(width: 1, height: 16).padding(.horizontal, 5)
    }

    @ViewBuilder private var editorArea: some View {
        if let vim = compose.vim {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    MTag(text: "Vim", fg: MS.ok, bg: MS.okBg)
                    Text("Editing the text in Neovim · the rest of the draft waits")
                    Spacer()
                }
                .font(MS.small).foregroundStyle(MS.muted)
                .padding(.horizontal, 14).frame(height: 36)
                VimEditorView(session: vim, focusOnAppear: true)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(nsColor: NSColor(rgb: 0x0A0B09))))
                    .padding(.horizontal, 10).padding(.bottom, 10)
            }
            // Small minimums: in a short window the text scrolls and the Send row stays on screen.
            .frame(minHeight: 110, maxHeight: .infinity)
            .transition(.opacity)
        } else {
            MailBodyEditor(compose: compose, handle: editor,
                           focusOnAppear: compose.startsInText,
                           onFocus: { [weak model] in model?.draftTextFocused = $0 })
                .overlay(alignment: .topLeading) {
                    if compose.body.isEmpty {
                        Text(compose.record.kind == .new ? "Write your email…" : "Write your reply…")
                            .font(MS.font(14)).foregroundStyle(MS.faint)
                            .padding(.leading, MailBodyEditor.inset.width + 5).padding(.top, MailBodyEditor.inset.height)
                            .allowsHitTesting(false)
                    }
                }
                .frame(minHeight: 44, maxHeight: .infinity)
        }
    }

    private var attachments: some View {
        MailFlowLayout(spacing: 8, lineSpacing: 8) {
            ForEach(compose.record.attachments, id: \.self) { rel in
                MailDraftFileChip(name: (rel as NSString).lastPathComponent, bytes: sizes[rel]) {
                    compose.removeAttachment(rel)
                }
                .transition(.scale(scale: 0.9).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 16).padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            MButton("Send", icon: "paperplane.fill", kind: .primary, small: false, help: "Send (⌘↩) · asks first, then 10 seconds to undo") {
                model.requestSend()
            }
            if compose.record.threadId != nil {
                MButton("Help me write", icon: "sparkles", kind: .soft, small: false,
                        help: "Ask the topic's agent to help with this draft · its edits show up here (⌘J moves the keyboard to it)") {
                    helpMeWrite()
                }
            }
            Spacer(minLength: 8)
            signatureMenu
            IconButton(icon: "trash", help: "Delete the draft (⌘⌫)") { model.deleteDraft = compose.record }
        }
        .padding(.horizontal, 14).frame(height: 56)
        .background(MS.card)
        .overlay(alignment: .top) { Rectangle().fill(MS.line).frame(height: 1) }
    }

    /// The topic's own agent session beside the draft; with none yet, the summary agent starts it (as ⇧S does).
    private func helpMeWrite() {
        guard let t = compose.record.threadId else { return }
        if mail.sessions.session(for: t) == nil, !showWriting {
            model.summarize(model.summaries.owner(of: t))
        }
        withAnimation(MS.spring) { showWriting.toggle() }
    }

    private var currentSignature: Signature? { signatures.current(in: compose.body) }

    private var signatureMenu: some View {
        Menu {
            ForEach(signatures.signatures) { s in
                Button { setSignature(s) } label: {
                    if currentSignature?.id == s.id { Label(s.name, systemImage: "checkmark") } else { Text(s.name) }
                }
            }
            Button { setSignature(nil) } label: {
                if currentSignature == nil { Label("No signature", systemImage: "checkmark") } else { Text("No signature") }
            }
            Divider()
            Button("Edit signatures…") { model.openSettings(); model.settingsTab = .signatures; model.loadSignatures() }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "signature")
                Text(signatures.signatures.isEmpty ? "No signatures" : "Signature: \(currentSignature?.name ?? "none")")
            }
            .font(MS.small).foregroundStyle(MS.muted)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .fixedSize()
        .help("The signature at the end of the email")
    }

    private func setSignature(_ s: Signature?) {
        guard !signatures.signatures.isEmpty else { return }
        compose.body = signatures.swap(in: compose.body, to: s)
        compose.bodyChanged()
        mail.notice = s.map { "signature · \($0.name)" } ?? "no signature"
    }

    private func loadSizes() {
        var out: [String: Int64] = [:]
        for rel in compose.record.attachments {
            let path = compose.store.dir(compose.record.draftId) + "/" + rel
            if let n = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int64 { out[rel] = n }
        }
        sizes = out
    }
}

extension ComposeModel {
    /// The × on an attachment chip: that one file comes off the draft.
    func removeAttachment(_ rel: String) {
        guard let i = record.attachments.firstIndex(of: rel) else { return }
        var r = record
        r.attachments.remove(at: i)
        try? FileManager.default.removeItem(atPath: store.dir(r.draftId) + "/" + rel)
        if let saved = try? store.save(r, body: nil, by: "user") { record = saved }
    }
}

// MARK: pieces of the card

/// One header row: a grey label, then the field.
struct MailFieldRow<Content: View>: View {
    let label: String
    var focused = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Text(label).font(MS.body).foregroundStyle(focused ? MS.accent : MS.muted).frame(width: 56, alignment: .leading)
            content()
        }
        .padding(.horizontal, 14).frame(minHeight: 40)
        .overlay(alignment: .bottom) { Rectangle().fill(MS.line).frame(height: 1) }
        .animation(MS.quick, value: focused)
    }
}

/// To, Cc or Bcc as name chips, then a field to add more. Typing a comma (or ↩) makes a chip; ⌫ in the empty
/// field takes the last one off. What is typed but not yet a chip is in the draft too, so ⌘↩ sends to it.
struct MailRecipientRow<Trailing: View>: View {
    let label: String
    let field: ComposeModel.Field
    @Binding var text: String
    @ObservedObject var compose: ComposeModel
    var focus: FocusState<ComposeModel.Field?>.Binding
    @ViewBuilder let trailing: () -> Trailing

    @State private var chips: [String] = []
    @State private var pending = ""
    @State private var written: String?

    var body: some View {
        MailFieldRow(label: label, focused: focus.wrappedValue == field) {
            HStack(alignment: .center, spacing: 6) {
                MailFlowLayout(spacing: 6, lineSpacing: 6) {
                    ForEach(Array(chips.enumerated()), id: \.offset) { i, chip in
                        MailRecipientChip(value: chip) { remove(i) } edit: { edit(i) }
                    }
                    TextField("", text: $pending, prompt: Text(chips.isEmpty && field == .to ? "Name or email" : "Add…")
                        .foregroundStyle(MS.faint))
                        .textFieldStyle(.plain)
                        .font(MS.body).foregroundStyle(MS.ink)
                        .frame(minWidth: 120)
                        .focused(focus, equals: field)
                        .onSubmit(submit)
                        .onKeyPress(.delete) {
                            guard pending.isEmpty, !chips.isEmpty else { return .ignored }
                            remove(chips.count - 1)
                            return .handled
                        }
                }
                .padding(.vertical, 7)
                trailing()
            }
        }
        .onAppear(perform: sync)
        .onChange(of: text) { _, _ in sync() }
        .onChange(of: pending) { _, p in typed(p) }
        .onChange(of: focus.wrappedValue) { old, new in
            if old == field, new != field { commit() }
        }
    }

    /// The draft changed outside this row (⌘⇧R, a rollback, an agent's edit): its recipients become the chips.
    private func sync() {
        guard text != written else { return }
        chips = ComposeModel.split(text)
        let raw = text.trimmingCharacters(in: .whitespaces)
        if chips.isEmpty, !raw.isEmpty { chips = [raw] }
        pending = ""
        written = text
    }

    private func write() {
        var all = chips
        let p = pending.trimmingCharacters(in: .whitespaces)
        if !p.isEmpty { all.append(p) }
        let s = all.joined(separator: ", ")
        written = s
        if text != s {
            text = s
            compose.headersChanged()
        }
    }

    private func typed(_ p: String) {
        if p.contains(",") || p.contains(";") {
            let parts = p.replacingOccurrences(of: ";", with: ",").components(separatedBy: ",")
            for part in parts.dropLast() { add(part) }
            pending = parts.last?.trimmingCharacters(in: .whitespaces) ?? ""
        }
        write()
    }

    private func add(_ raw: String) {
        let t = raw.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }
        let parsed = ComposeModel.split(t)
        withAnimation(MS.quick) { chips.append(contentsOf: parsed.isEmpty ? [t] : parsed) }
    }

    private func commit() {
        guard !pending.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        add(pending)
        pending = ""
        write()
    }

    private func submit() {
        if pending.trimmingCharacters(in: .whitespaces).isEmpty { compose.focusEditor() } else { commit() }
    }

    private func remove(_ i: Int) {
        guard chips.indices.contains(i) else { return }
        _ = withAnimation(MS.quick) { chips.remove(at: i) }
        write()
    }

    /// A double click: the chip goes back into the field to be changed.
    private func edit(_ i: Int) {
        guard chips.indices.contains(i) else { return }
        let value = chips.remove(at: i)
        commit()
        pending = value
        write()
        compose.field = field
    }
}

/// A recipient: avatar and name; the address in the tooltip; × on hover. Not an email address: red.
struct MailRecipientChip: View {
    let value: String
    let remove: () -> Void
    let edit: () -> Void
    @State private var hovering = false

    var body: some View {
        let a = EmailAddress.parseList(value).first
        let valid = a?.email.contains("@") == true
        let name = a.map { $0.name ?? $0.email } ?? value
        HStack(spacing: 6) {
            if valid {
                Avatar(name: name, email: a?.email ?? "", size: 20)
            } else {
                Image(systemName: "exclamationmark.circle.fill").font(MS.font(13)).foregroundStyle(MS.danger).frame(width: 20, height: 20)
            }
            Text(name).font(MS.font(12.5)).foregroundStyle(valid ? MS.ink : MS.danger).lineLimit(1).truncationMode(.middle)
            Button(action: remove) {
                Image(systemName: "xmark").font(MS.font(8.5, .bold)).foregroundStyle(MS.muted)
                    .frame(width: 14, height: 14)
                    .background(Circle().fill(hovering ? MS.line2 : .clear))
            }
            .buttonStyle(.plain)
            .opacity(hovering ? 1 : 0)
            .frame(width: hovering ? 14 : 2)
            .help("Remove")
        }
        .padding(.leading, 3).padding(.trailing, 7).frame(height: 26)
        .background(Capsule().fill(valid ? (hovering ? MS.line : MS.subtle) : MS.dangerBg))
        // Its own width, at most the row's (MailFlowLayout caps it): a very long address ends in "…" in the middle.
        .fixedSize(horizontal: false, vertical: true)
        .contentShape(Capsule())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2, perform: edit)
        .animation(MS.quick, value: hovering)
        .help(valid ? (a?.headerValue ?? value) + " · double-click to change" : "Not an email address · double-click to change")
    }
}

/// An attached file: icon, name, size; × on hover takes it off.
struct MailDraftFileChip: View {
    let name: String
    let bytes: Int64?
    var remove: (() -> Void)?
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: MailFileIcon.symbol(name)).font(MS.font(13)).foregroundStyle(MS.accent)
            Text(name).font(MS.small).foregroundStyle(MS.ink).lineLimit(1).truncationMode(.middle)
            if let bytes { Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)).font(MS.small).foregroundStyle(MS.muted) }
            if let remove {
                Button(action: remove) {
                    Image(systemName: "xmark").font(MS.font(9, .bold)).foregroundStyle(MS.muted).frame(width: 14, height: 14)
                }
                .buttonStyle(.plain)
                .opacity(hovering ? 1 : 0)
                .frame(width: hovering ? 14 : 0)
                .clipped()
                .help("Remove the attachment (⌘⇧⌫ removes the last one)")
            }
        }
        .padding(.horizontal, 10).frame(height: 30)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(hovering ? MS.hover : MS.bg))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(MS.line2, lineWidth: 1))
        .fixedSize(horizontal: false, vertical: true)
        .help(name)
        .onHover { hovering = $0 }
        .animation(MS.quick, value: hovering)
    }
}

enum MailFileIcon {
    static func symbol(_ name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "png", "jpg", "jpeg", "gif", "heic", "webp", "tiff": return "photo"
        case "pdf": return "doc.richtext"
        case "zip", "gz", "tar", "7z": return "doc.zipper"
        case "log", "txt", "md", "csv", "json": return "doc.text"
        default: return "doc"
        }
    }
}

/// "Saved · v7", "Saving…", "Editing · v7 → v8": the draft's state, next to its versions.
struct MailSavedLabel: View {
    @ObservedObject var compose: ComposeModel

    var body: some View {
        let typing = compose.dirtyBody || compose.dirtyHeaders
        HStack(spacing: 5) {
            if compose.saving {
                MSSpinner(size: 10)
                Text("Saving…")
            } else if typing {
                Circle().fill(MS.faint).frame(width: 5, height: 5)
                Text("Editing")
            } else {
                Image(systemName: "checkmark").font(MS.font(9.5, .bold)).foregroundStyle(MS.ok)
                Text("Saved")
            }
            if let v = compose.latestVersion {
                Text("· v\(v)" + (typing || compose.editedSinceVersion ? " → v\(v + 1)" : ""))
            }
        }
        .font(MS.small).foregroundStyle(MS.muted)
        .padding(.horizontal, 8).frame(height: 26)
        .contentShape(Rectangle())
    }
}

/// A line across the card: an interrupted send, an agent's request.
struct MailBanner<Accessory: View>: View {
    let icon: String
    let fg: Color
    let bg: Color
    let text: String
    let accessory: () -> Accessory

    init(icon: String, fg: Color, bg: Color, text: String, @ViewBuilder accessory: @escaping () -> Accessory = { EmptyView() }) {
        self.icon = icon
        self.fg = fg
        self.bg = bg
        self.text = text
        self.accessory = accessory
    }

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: icon).font(MS.font(13, .semibold)).foregroundStyle(fg)
            Text(text).font(MS.body).foregroundStyle(MS.ink2).lineLimit(2)
            Spacer(minLength: 8)
            accessory()
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(bg)
        .overlay(alignment: .bottom) { Rectangle().fill(MS.line).frame(height: 1) }
    }
}

/// REPLY / REPLY ALL / FORWARD / NEW in its own colour.
struct MailKindTag: View {
    let mode: String
    var long = false

    var body: some View {
        let pair = Self.pair(mode)
        MTag(text: long ? Self.label(mode) : Self.short(mode), fg: MS.avatars[pair].1, bg: MS.avatars[pair].0)
    }

    static func pair(_ mode: String) -> Int {
        switch mode {
        case "reply": return 0
        case "reply-all": return 3
        case "forward": return 1
        default: return 2
        }
    }

    static func short(_ mode: String) -> String {
        switch mode {
        case "reply": return "↩ Reply"
        case "reply-all": return "↩↩ Reply all"
        case "forward": return "→ Forward"
        default: return "✎ New"
        }
    }

    /// The Drafts tab's words: REPLY, REPLY ALL, FORWARD, NEW EMAIL.
    static func label(_ mode: String) -> String {
        switch mode {
        case "reply": return "Reply"
        case "reply-all": return "Reply all"
        case "forward": return "Forward"
        default: return "New email"
        }
    }
}

/// AGENT · CLAUDE, YOU EDITED, CLAUDE EDITED, SEND REQUESTED, SENDING, SEND INTERRUPTED.
struct MailDraftTags: View {
    let draft: DraftRecord
    var status = true

    var body: some View {
        HStack(spacing: 5) {
            if draft.byAgent { MTag(text: "Agent · \(draft.createdBy)", fg: MS.ai, bg: MS.aiBg) }
            if draft.youEdited { MTag(text: "You edited", fg: MS.accent, bg: MS.selBg) }
            if draft.agentEdited { MTag(text: "\(draft.lastEditedBy) edited", fg: MS.ai, bg: MS.aiBg) }
            if status {
                switch draft.status {
                case .sendRequested: MTag(text: "Send requested", fg: MS.warn, bg: MS.warnBg)
                case .sending: MTag(text: "Sending", fg: MS.accent, bg: MS.selBg)
                case .sendInterrupted: MTag(text: "Send interrupted", fg: MS.danger, bg: MS.dangerBg)
                case .draft: EmptyView()
                }
            }
        }
    }
}

/// Chips that wrap onto more lines when the row is full; the last item (the text field) takes the rest of its line.
struct MailFlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    private func rows(_ subviews: Subviews, width: CGFloat) -> [[(index: Int, size: CGSize)]] {
        var rows: [[(index: Int, size: CGSize)]] = [[]]
        var x: CGFloat = 0
        for (i, s) in subviews.enumerated() {
            var size = s.sizeThatFits(.unspecified)
            size.width = min(size.width, width)
            if x > 0, x + size.width > width { rows.append([]); x = 0 }
            rows[rows.count - 1].append((i, size))
            x += size.width + spacing
        }
        return rows
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 10_000
        let rs = rows(subviews, width: width)
        let height = rs.reduce(0) { $0 + ($1.map(\.size.height).max() ?? 0) } + lineSpacing * CGFloat(max(0, rs.count - 1))
        let widest = rs.map { r in r.reduce(0) { $0 + $1.size.width } + spacing * CGFloat(max(0, r.count - 1)) }.max() ?? 0
        return CGSize(width: proposal.width ?? widest, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(subviews, width: bounds.width) {
            let line = row.map(\.size.height).max() ?? 0
            var x = bounds.minX
            for item in row {
                let last = item.index == subviews.count - 1
                let w = last ? max(item.size.width, bounds.maxX - x) : item.size.width
                subviews[item.index].place(at: CGPoint(x: x, y: y + (line - item.size.height) / 2),
                                           proposal: ProposedViewSize(width: w, height: item.size.height))
                x += w + spacing
            }
            y += line + lineSpacing
        }
    }
}

/// The topic's agent session beside the draft ("Help me write").
struct MailWritingPane: View {
    let threadId: String
    @ObservedObject var sessions: AgentSessions
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles").font(MS.font(13, .semibold)).foregroundStyle(MS.ai)
                Text("Writing help").font(MS.font(13, .semibold)).foregroundStyle(MS.ink)
                if let s = sessions.session(for: threadId) {
                    Text(sessions.opening[s.id] != nil ? "resuming" : (sessions.isLive(s) ? "running" : "not running")).font(MS.small)
                        .foregroundStyle(sessions.isLive(s) ? MS.ok : MS.muted)
                }
                Spacer()
                IconButton(icon: "xmark", help: "Close") { close() }
            }
            .padding(.horizontal, 14).frame(height: 48)
            .overlay(alignment: .bottom) { Rectangle().fill(MS.line).frame(height: 1) }
            if let s = sessions.session(for: threadId) {
                AgentPane(session: s, sessions: sessions, style: .mail).id(s.id)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .padding(10)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    MSWritingLine(text: "Starting the topic's agent…")
                    Text("Pick the agent if asked. Once it runs, tell it what to change: its edits land in the draft, and the text before stays a version (⌘Y).")
                        .font(MS.small).foregroundStyle(MS.muted).fixedSize(horizontal: false, vertical: true)
                }
                .padding(16)
                Spacer()
            }
            Text("Ask for a change in plain words. ⌘J moves the keyboard between the agent and the app.")
                .font(MS.small).foregroundStyle(MS.faint)
                .padding(.horizontal, 14).padding(.bottom, 12)
                .fixedSize(horizontal: false, vertical: true)
        }
        .background(MS.card)
        .overlay(alignment: .leading) { Rectangle().fill(MS.line).frame(width: 1) }
        .onReceive(Timer.publish(every: 2, tolerance: 0.5, on: .main, in: .common).autoconnect()) { _ in sessions.refreshLiveSoon() }
    }
}

// MARK: where the popovers point

/// The Drafts and History buttons' places in the window, so the ⌘O and ⌘Y panels open under them. Plain storage
/// (not published): the panels read it when they open.
@MainActor
enum MailComposeAnchors {
    enum Key { case drafts, versions, from }
    static var frames: [Key: CGRect] = [:]
}

struct MailAnchorReader: View {
    let key: MailComposeAnchors.Key

    var body: some View {
        GeometryReader { g in
            Color.clear
                .onAppear { MailComposeAnchors.frames[key] = g.frame(in: .global) }
                .onChange(of: g.frame(in: .global)) { _, f in MailComposeAnchors.frames[key] = f }
        }
    }
}
