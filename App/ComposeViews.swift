import MossMailCore
import SwiftUI

/// The draft view (DESIGN.md §6.4, screen Draft).
struct ComposeView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController
    @ObservedObject var compose: ComposeModel
    @FocusState private var focus: ComposeModel.Field?

    var body: some View {
        VStack(spacing: 0) {
            Group {
                header
                fields
            }
            // Vim has the draft until :wq / :q!: the fields wait, dimmed.
            .disabled(compose.vim != nil).opacity(compose.vim != nil ? 0.4 : 1)
            Rectangle().fill(compose.vim != nil ? Theme.green.opacity(0.6) : Theme.border).frame(height: 1)
            editor
            hintLine
        }
        .onChange(of: compose.field) { _, f in focus = f }
        .onChange(of: focus) { _, f in if f != nil { compose.field = f } }
        .onAppear { if let f = compose.startField { compose.field = f } }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text("DRAFT").font(Theme.mono(15, .semibold)).foregroundStyle(Theme.amber).kerning(1)
            ModeTag(draft: compose.record)
            Text(compose.subject.isEmpty ? "(no subject)" : compose.subject)
                .font(Theme.mono(13.5)).foregroundStyle(Theme.dim).lineLimit(1)
            DraftTags(draft: compose.record)
            switch compose.record.status {
            case .sendInterrupted:
                StateTag(text: "SEND INTERRUPTED · NOT SENT", fg: Theme.red, bg: Theme.redBanner, border: nil)
            case .sendRequested:
                StateTag(text: "SEND REQUESTED · \(compose.record.sendRequestedBy ?? "agent")", fg: Color(hex: 0x4FD1A1), bg: Color(hex: 0x10291F), border: nil)
            default:
                EmptyView()
            }
            Spacer(minLength: 12)
            siblingsChip
            versionChip
            Text(compose.saving ? "saving…" : (compose.dirtyBody || compose.dirtyHeaders ? "typing…" : "saved"))
                .font(Theme.mono(12.5)).foregroundStyle(compose.dirtyBody || compose.dirtyHeaders ? Theme.dimmer : Theme.green)
                .frame(width: 64, alignment: .trailing)
        }
        .padding(.horizontal, 20).frame(height: 52)
    }

    /// `3 more drafts on this topic · 1 by an agent  ⌘O`
    @ViewBuilder private var siblingsChip: some View {
        if compose.siblings > 0 {
            HStack(spacing: 6) {
                Text("\(compose.siblings) more draft\(compose.siblings == 1 ? "" : "s")")
                    .foregroundStyle(Theme.text)
                Text(compose.record.threadId == nil ? "of new emails" : "on this topic").foregroundStyle(Theme.dimmer)
                if compose.agentSiblings > 0 {
                    Text("· \(compose.agentSiblings) by an agent").foregroundStyle(Theme.aiText)
                }
                Text("⌘O").font(Theme.mono(11.5, .semibold)).foregroundStyle(Theme.keycap)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: 3).fill(Theme.panelRaised))
            }
            .font(Theme.mono(12.5))
            .padding(.horizontal, 9).padding(.vertical, 4)
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Theme.amber.opacity(0.45), lineWidth: 1))
        }
    }

    /// `v7 · editing` (changed since v7), `v7` (as settled), `no versions yet`.
    private var versionChip: some View {
        HStack(spacing: 5) {
            if let v = compose.latestVersion {
                Text("v\(v)").font(Theme.mono(12.5, .semibold)).foregroundStyle(Theme.blue)
                if compose.dirtyBody || compose.dirtyHeaders || compose.editedSinceVersion {
                    Text("· editing v\(v + 1)").foregroundStyle(Theme.dimmer)
                }
            } else {
                Text("v1 · editing").foregroundStyle(Theme.dimmer)
            }
            Text("⌘Y").font(Theme.mono(11.5, .semibold)).foregroundStyle(Theme.keycap)
                .padding(.horizontal, 5).padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 3).fill(Theme.panelRaised))
        }
        .font(Theme.mono(12.5))
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 2) {
            if model.hub.several { fromRow } else { fixedRow("FROM", mail.account?.email ?? compose.record.from) }
            if let row = compose.picking {
                TerminalAccountList(row: row) { model.sendDraft(from: $0) }.overlay(Rectangle().stroke(Theme.border, lineWidth: 1)).padding(.vertical, 4)
            }
            fieldRow("TO", .to, $compose.to, "name@example.com, …")
            fieldRow("CC", .cc, $compose.cc, "")
                .overlay(alignment: .trailing) {
                    // A reply: one key turns it into a reply all (everyone on the message) and back.
                    if compose.record.kind == .reply {
                        KeyHint("⌘⇧R", label: compose.record.mode == "reply-all" ? "back to reply" : "reply all · add everyone")
                            .padding(.trailing, 10).opacity(focus == .cc ? 1 : 0.55)
                    }
                }
            if compose.showBcc { fieldRow("BCC", .bcc, $compose.bcc, "") }
            fieldRow("SUBJECT", .subject, $compose.subject, "")
            if let q = compose.quoted {
                HStack(spacing: 0) {
                    Text(compose.record.kind == .forward ? "FORWARDING" : "REPLYING").foregroundStyle(Theme.faint)
                        .frame(width: 98, alignment: .leading)
                    Text("\(q.from?.display ?? "?") · \(Format.full(q.date))").foregroundStyle(Theme.text)
                    Text(" · “\(q.snippet)”").foregroundStyle(Theme.dimmer).lineLimit(1)
                    Spacer()
                }
                .font(Theme.mono(13)).padding(.horizontal, 8).padding(.vertical, 6)
                .background(Theme.panel)
                .padding(.top, 6)
            }
            if !compose.record.attachments.isEmpty {
                HStack(spacing: 10) {
                    Text("ATTACHED").foregroundStyle(Theme.faint).frame(width: 98, alignment: .leading)
                    ForEach(compose.record.attachments, id: \.self) { a in
                        Text("📎 " + (a as NSString).lastPathComponent).foregroundStyle(Theme.text)
                    }
                    KeyHint("⌘⇧⌫", label: "remove the last one")
                    Spacer()
                }
                .font(Theme.mono(13)).padding(.horizontal, 8).padding(.top, 4)
            }
            if let e = compose.error {
                Text(e).font(Theme.mono(13)).foregroundStyle(Theme.red).padding(.horizontal, 8)
            }
        }
        .padding(.horizontal, 12).padding(.bottom, 10)
    }

    private var fromRow: some View {
        HStack(spacing: 0) {
            Text("FROM").font(Theme.mono(11.5)).foregroundStyle(compose.picking != nil ? Theme.amber : Theme.faint).frame(width: 98, alignment: .leading)
            Text(model.accountTitle).font(Theme.mono(13.5, .semibold)).foregroundStyle(model.hub.color(of: model).terminal)
            Text(" · \(mail.account?.email ?? compose.record.from)").font(Theme.mono(13.5)).foregroundStyle(Theme.text)
            Spacer()
            if compose.canChangeAccount, model.hub.senders.count > 1 { KeyHint("a", label: "change account").padding(.trailing, 2) }
        }
        .lineLimit(1).padding(.horizontal, 8).frame(height: 24)
        .contentShape(Rectangle())
        .onTapGesture { if compose.canChangeAccount { model.pickDraftAccount() } }
    }

    private func fixedRow(_ label: String, _ value: String) -> some View {
        HStack(spacing: 0) {
            Text(label).font(Theme.mono(11.5)).foregroundStyle(Theme.faint).frame(width: 98, alignment: .leading)
            Text(value).font(Theme.mono(13.5)).foregroundStyle(Theme.text)
            Spacer()
        }
        .padding(.horizontal, 8).frame(height: 24)
    }

    private func fieldRow(_ label: String, _ f: ComposeModel.Field, _ text: Binding<String>, _ prompt: String) -> some View {
        HStack(spacing: 0) {
            Text(label).font(Theme.mono(11.5)).foregroundStyle(focus == f ? Theme.amber : Theme.faint).frame(width: 98, alignment: .leading)
            TextField("", text: text, prompt: Text(prompt).foregroundStyle(Theme.faint))
                .textFieldStyle(.plain).font(Theme.mono(13.5)).foregroundStyle(Theme.bright)
                .focused($focus, equals: f)
                .onChange(of: text.wrappedValue) { _, _ in compose.headersChanged() }
                .onSubmit { compose.focusEditor() }
        }
        .padding(.horizontal, 8).frame(height: 24)
        .background(focus == f ? Theme.panelRaised.opacity(0.6) : .clear)
    }

    @ViewBuilder private var editor: some View {
        if let vim = compose.vim {
            VStack(spacing: 0) {
                // Vim's own strip: what has the keys, and the two ways out.
                HStack(spacing: 12) {
                    Text("VIM").font(Theme.mono(12, .semibold)).kerning(1.2).foregroundStyle(Theme.background)
                        .padding(.horizontal, 8).padding(.vertical, 2).background(Theme.green)
                    Text("editing the body in Neovim · everything else waits").font(Theme.mono(12.5)).foregroundStyle(Theme.dim)
                    Spacer()
                    KeyHint(":wq", label: "save and return")
                    KeyHint(":q!", label: "discard and return")
                }
                .padding(.horizontal, 16).frame(height: 30)
                .background(Theme.green.opacity(0.07))
                VimEditorView(session: vim, focusOnAppear: true)
                    .padding(.leading, 6)
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                if let why = compose.vimMissing { Text(why).font(Theme.mono(12.5)).foregroundStyle(Theme.amber).padding(.leading, 14) }
                BodyTextEditor(compose: compose, columns: compose.settings.wrapWidth,
                               focusOnAppear: compose.startsInText,
                               onFocus: { [weak model] in model?.draftTextFocused = $0 })
                    .overlay(alignment: .topLeading) {
                        WrapGuideLine()
                            .stroke(Theme.faint.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                            .frame(width: 1)
                            .frame(maxHeight: .infinity)
                            .offset(x: BodyTextEditor.inset.width + BodyTextEditor.textWidth(compose.settings.wrapWidth) + 4)
                            .allowsHitTesting(false)
                    }
            }
            .padding(.top, 8)
        }
    }

    private var hintLine: some View {
        HStack(spacing: 6) {
            if compose.vim != nil {
                Text("wrapped at column \(compose.settings.wrapWidth) while in Vim · joined back on save · code lines are left as written")
            } else {
                Text("lines wrap at the guide (column \(compose.settings.wrapWidth)) · blank line between paragraphs · saved as you type ·")
                KeyHint("⌘⇧C", label: "code block")
                if AppSettings.vimEditingOn { KeyHint("⌘E", label: "edit in vim") }
            }
            Spacer()
        }
        .font(Theme.mono(12.5)).foregroundStyle(Theme.faint)
        .padding(.horizontal, 10).frame(height: 24)
        .background(Theme.panel)
    }
}

/// "Send this email?" (screen SendConfirm). A send you started in the app: a short confirm. An agent's request
/// (`mossmail send`): the whole email to read first (`SendReview`). `⌘↩` starts the 10 s hold either way.
struct SendConfirmOverlay: View {
    let confirm: AppModel.SendConfirm
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ZStack {
            Color.black.opacity(0.6).ignoresSafeArea()
            if confirm.full { SendReview(confirm: confirm, find: model.sendFind).padding(36) } else { SendQuestion(confirm: confirm, find: model.sendFind).padding(36) }
        }
    }
}

/// For a send started in the app: from which account, to whom, and the text.
private struct SendQuestion: View {
    let confirm: AppModel.SendConfirm
    @ObservedObject var find: SendFind
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let r = confirm.record
        let s = MarkdownLite.summary(confirm.body)
        let to = r.toAddresses + r.ccAddresses + r.bccAddresses
        let names = to.prefix(2).map { $0.name ?? $0.email }.joined(separator: ", ") + (to.count > 2 ? " +\(to.count - 2)" : "")
        var facts = ["\(s.paragraphs) paragraph\(s.paragraphs == 1 ? "" : "s")"]
        if s.codeBlocks > 0 { facts.append("\(s.codeBlocks) code block\(s.codeBlocks == 1 ? "" : "s")") }
        if !r.attachments.isEmpty { facts.append("\(r.attachments.count) attachment\(r.attachments.count == 1 ? "" : "s")") }
        return VStack(alignment: .leading, spacing: 0) {
            if model.hub.several { TerminalSendBand(confirm: confirm) }
            question(r, names: names, facts: facts)
                .overlay(alignment: .topTrailing) { SendFindPanel(find: find).padding(10) }
        }
        .frame(maxWidth: 780)
        .background(Color(hex: 0x11120D))
        .overlay(Rectangle().stroke(Theme.amber, lineWidth: 1))
    }

    private func question(_ r: DraftRecord, names: String, facts: [String]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Text("SEND?").font(Theme.mono(15, .semibold)).foregroundStyle(Theme.amber).kerning(1)
                Text(r.modeLabel).font(Theme.mono(13)).foregroundStyle(Theme.dimmer)
                Spacer()
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(r.subject.isEmpty ? "(no subject)" : r.subject).font(Theme.mono(14, .medium)).foregroundStyle(Theme.bright).lineLimit(1)
                HStack(spacing: 8) {
                    Text("to").foregroundStyle(Theme.faint)
                    Text(names).foregroundStyle(Theme.text).lineLimit(1)
                }
                .font(Theme.mono(13))
                Text(facts.joined(separator: " · ")).font(Theme.mono(12.5)).foregroundStyle(Theme.dimmer)
            }
            MossLabelBand(confirm: confirm, compact: true)
            // As tall as the email; it scrolls when the window is too short for it.
            ViewThatFits(in: .vertical) {
                text
                ScrollView { text }
            }
            .background(Color(hex: 0x0C0D0A))
            .overlay(Rectangle().stroke(Theme.border, lineWidth: 1))
            HStack(spacing: 12) {
                HStack(spacing: 8) { KeyCap("⌘↩"); Text(model.hub.several ? "send from \(model.accountTitle)" : "send").font(Theme.mono(14, .semibold)).lineLimit(1) }.layoutPriority(1)
                    .foregroundStyle(Theme.background).padding(.horizontal, 14).padding(.vertical, 6).background(Theme.amber)
                HStack(spacing: 8) { KeyCap("esc"); Text("back").font(Theme.mono(14)) }
                    .foregroundStyle(Theme.text).padding(.horizontal, 12).padding(.vertical, 5)
                    .overlay(Rectangle().stroke(Theme.border, lineWidth: 1))
                Spacer()
                SendKeyHint(tick: model.sendHint) { Text("⌘↩ sends").font(Theme.mono(12.5, .semibold)).foregroundStyle(Theme.amber) }
                Text("10 s hold ·").font(Theme.mono(12.5)).foregroundStyle(Theme.dimmer)
                KeyHint("u", label: "undo")
            }
        }
        .padding(22)
    }

    private var text: some View {
        DraftText(text: confirm.body.trimmingCharacters(in: .whitespacesAndNewlines), marks: find.marks(asSent: false))
            .padding(.horizontal, 18).padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ScrollFinder(driver: model.reviewScroller))
    }
}

/// An agent asked to send (`mossmail send`): every header and the whole body, scrolled with ⌃D ⌃U (j k, g G). The
/// body shows as the plain text the agent wrote; `h` switches to the page the recipients' mail app draws; `s` swaps
/// the signature at the end for the next of the account's signatures (then none).
/// `⌘↩` sends, `e` opens the draft to change it, `esc` declines (the agent is told).
struct SendReview: View {
    let confirm: AppModel.SendConfirm
    @ObservedObject var find: SendFind
    @EnvironmentObject private var mail: MailController
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let r = confirm.record
        let s = MarkdownLite.summary(confirm.body)
        VStack(alignment: .leading, spacing: 0) {
            if model.hub.several { TerminalSendBand(confirm: confirm) }
            // Who asks.
            HStack(spacing: 12) {
                Text("SEND REQUEST").font(Theme.mono(16, .semibold)).foregroundStyle(Theme.amber).kerning(1.2)
                StateTag(text: "FROM \((confirm.requestedBy ?? "agent").uppercased())", fg: Color(hex: 0x4FD1A1), bg: Color(hex: 0x10291F), border: nil)
                Text("\(r.modeLabel) · rev \(r.rev) · \(Format.ago(r.updatedAt))").font(Theme.mono(13)).foregroundStyle(Theme.dimmer)
                Spacer()
                Text("nothing is sent until you press ⌘↩").font(Theme.mono(12.5)).foregroundStyle(Theme.dimmer)
            }
            .padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 14)
            .overlay(alignment: .trailing) { SendFindPanel(find: find).padding(.trailing, 14) }
            .zIndex(1)
            Rectangle().fill(Theme.border).frame(height: 1)
            // The envelope.
            VStack(alignment: .leading, spacing: 7) {
                if !model.hub.several { header("FROM", mail.account.map { a in a.displayName.map { "\($0) <\(a.email)>" } ?? a.email } ?? r.from) }
                header("TO", r.toAddresses.map(full).joined(separator: ", "), strong: true)
                if !r.cc.isEmpty { header("CC", r.ccAddresses.map(full).joined(separator: ", ")) }
                if !r.bcc.isEmpty { header("BCC", r.bccAddresses.map(full).joined(separator: ", ")) }
                header("SUBJECT", r.subject.isEmpty ? "(no subject)" : r.subject, strong: true)
                if let t = confirm.threadSubject { header("IN THREAD", t) }
                header("SIGNATURE", signatureName, key: ("s", "swap"))
                if !confirm.attachments.isEmpty {
                    header("ATTACHED", confirm.attachments.map { "📎 \($0.name) (\(ByteCountFormatter.string(fromByteCount: $0.bytes, countStyle: .file)))" }
                        .joined(separator: "   "))
                }
            }
            .padding(.horizontal, 24).padding(.vertical, 14)
            MossLabelBand(confirm: confirm, compact: false)
                .padding(.horizontal, 24).padding(.bottom, 14)
            bodyBar(s).padding(.horizontal, 24)
            // The body: the text as written, or (h) as sent. The panel is as tall as the email; it scrolls only when
            // the email is taller than the window.
            ViewThatFits(in: .vertical) {
                bodyContent(r)
                ScrollView { bodyContent(r) }
            }
            .background(model.reviewAsSent ? Color(hex: 0xFBFBF8) : Color(hex: 0x0C0D0A))
            .overlay(Rectangle().stroke(Theme.border, lineWidth: 1))
            .padding(.horizontal, 24)
            // Reading keys only; each key that changes the email sits by what it changes.
            HStack(spacing: 8) {
                KeyCap("⌃D"); KeyCap("⌃U"); Text("scroll").foregroundStyle(Theme.dimmer).padding(.trailing, 8)
                KeyCap("j"); KeyCap("k"); Text("line").foregroundStyle(Theme.dimmer).padding(.trailing, 8)
                KeyCap("g"); KeyCap("G"); Text("top · end").foregroundStyle(Theme.dimmer)
                Spacer()
            }
            .font(Theme.mono(12.5))
            .padding(.horizontal, 24).padding(.vertical, 10)
            Rectangle().fill(Theme.border).frame(height: 1)
            buttons
        }
        .frame(maxWidth: 980)
        .background(Color(hex: 0x11120D))
        .overlay(Rectangle().stroke(Theme.amber, lineWidth: 1))
    }

    @ViewBuilder private func bodyContent(_ r: DraftRecord) -> some View {
        if model.reviewAsSent { asSent(r) } else { asText(r) }
    }

    /// The text as the agent wrote it, in the app's own colours.
    private func asText(_ r: DraftRecord) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            DraftText(text: confirm.body.trimmingCharacters(in: .whitespacesAndNewlines), marks: find.marks(asSent: false))
            if let q = confirm.quoted {
                HStack(spacing: 8) {
                    Rectangle().fill(Theme.border).frame(width: 2)
                    Text(quotedLine(r, q))
                        .font(Theme.mono(12.5)).foregroundStyle(Theme.dimmer)
                }
                .frame(height: 18).padding(.top, 6)
            }
            Text("— end of email —").font(Theme.mono(12)).foregroundStyle(Theme.faint)
                .frame(maxWidth: .infinity).padding(.top, 10)
        }
        .padding(.horizontal, 28).padding(.vertical, 22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ScrollFinder(driver: model.reviewScroller))
    }

    /// The page the recipients' mail app draws (light, the Markdown-lite blocks formatted).
    private func asSent(_ r: DraftRecord) -> some View {
                let marks = find.marks(asSent: true)
                return VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(MarkdownLite.blocks(confirm.body).enumerated()), id: \.offset) { i, block in
                        blockView(block, marks[part: i])
                    }
                    if let q = confirm.quoted {
                        HStack(spacing: 8) {
                            Rectangle().fill(Color(hex: 0xC8CCD2)).frame(width: 3)
                            Text(quotedLine(r, q))
                                .font(.system(size: 12.5)).foregroundStyle(Color(hex: 0x6A7078))
                        }
                        .frame(height: 18).padding(.top, 6)
                    }
                    Text("— end of email —").font(.system(size: 12)).foregroundStyle(Color(hex: 0x9AA0A8))
                        .frame(maxWidth: .infinity).padding(.top, 10)
                }
                .padding(.horizontal, 30).padding(.vertical, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(ScrollFinder(driver: model.reviewScroller))
    }

    private var buttons: some View {
            HStack(spacing: 12) {
                HStack(spacing: 8) { KeyCap("⌘↩"); Text(model.hub.several ? "send from \(model.accountTitle)" : "send").font(Theme.mono(14, .semibold)).lineLimit(1) }.layoutPriority(1)
                    .foregroundStyle(Theme.background).padding(.horizontal, 16).padding(.vertical, 7).background(Theme.amber)
                HStack(spacing: 8) { KeyCap("e"); Text("edit the draft").font(Theme.mono(14)) }
                    .foregroundStyle(Theme.text).padding(.horizontal, 12).padding(.vertical, 6)
                    .overlay(Rectangle().stroke(Theme.border, lineWidth: 1))
                HStack(spacing: 8) { KeyCap("esc"); Text("don't send").font(Theme.mono(14)) }
                    .foregroundStyle(Theme.text).padding(.horizontal, 12).padding(.vertical, 6)
                    .overlay(Rectangle().stroke(Theme.border, lineWidth: 1))
                Spacer()
                SendKeyHint(tick: model.sendHint) { Text("⌘↩ sends").font(Theme.mono(13, .semibold)).foregroundStyle(Theme.amber) }
                Text("10 s hold ·").font(Theme.mono(13)).foregroundStyle(Theme.dimmer).lineLimit(1)
                KeyHint("u", label: "undo")
            }
            .padding(.horizontal, 24).padding(.vertical, 16)
    }

    /// Under the body: which earlier email goes out with it, quoted below the text (a reply) or forwarded.
    private func quotedLine(_ r: DraftRecord, _ q: StoredMessage) -> String {
        let mine = q.from?.email.lowercased() == mail.account?.email.lowercased()
        let whose = mine ? "your email" : "\(q.from?.name ?? q.from?.email ?? "their")'s email"
        let what = "\(whose) of \(Format.full(q.date))"
        return r.kind == .forward ? "+ forwarded below it: \(what)" : "+ quoted below your text when sent: \(what), the one you are answering"
    }

    private func full(_ a: EmailAddress) -> String { a.name.map { "\($0) <\(a.email)>" } ?? a.email }

    /// Which of the account's signatures the body ends with.
    private var signatureName: String {
        guard let sigs = model.signatureStore?.loadSignatures(), !sigs.signatures.isEmpty else { return "none · no signatures set" }
        return sigs.current(in: confirm.body)?.name ?? "none"
    }

    /// One envelope line; `key`: the key that changes it, at the right edge (as on the moss label band).
    private func header(_ label: String, _ value: String, strong: Bool = false, key: (String, String)? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(label).font(Theme.mono(11.5)).foregroundStyle(Theme.faint).frame(width: 100, alignment: .leading)
            Text(value).font(Theme.mono(13.5, strong ? .medium : .regular)).foregroundStyle(strong ? Theme.bright : Theme.text)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            if let key {
                Spacer(minLength: 12)
                HStack(spacing: 7) { KeyCap(key.0); Text(key.1).font(Theme.mono(12.5)).foregroundStyle(Theme.text) }
                    .padding(.trailing, 14)
            }
        }
    }

    /// Above the body: which way it is shown (`h` switches), and its size.
    private func bodyBar(_ s: MarkdownLite.Summary) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 0) {
                ForEach([false, true], id: \.self) { asSent in
                    let on = model.reviewAsSent == asSent
                    Text(asSent ? "AS SENT" : "TEXT").font(Theme.mono(11.5, .semibold)).kerning(1)
                        .foregroundStyle(on ? Theme.background : Theme.dimmer)
                        .padding(.horizontal, 10).padding(.vertical, 3)
                        .background(on ? Theme.keycap : Color.clear)
                }
            }
            .overlay(Rectangle().stroke(Theme.border, lineWidth: 1))
            KeyCap("h"); Text("switch").font(Theme.mono(12.5)).foregroundStyle(Theme.dimmer)
            Spacer()
            Text("\(s.paragraphs) paragraph\(s.paragraphs == 1 ? "" : "s") · \(confirm.body.split(whereSeparator: \.isWhitespace).count) words"
                 + (s.codeBlocks > 0 ? " · code sent formatted" : ""))
                .font(Theme.mono(12.5)).foregroundStyle(Theme.dimmer).lineLimit(1)
        }
        .padding(.bottom, 8)
    }

    /// The body the way a mail app shows it (the light page Gmail draws), one block at a time.
    @ViewBuilder private func blockView(_ block: MarkdownLite.Block, _ mark: FindMarks?) -> some View {
        let ink = Color(hex: 0x1F2328)
        switch block {
        case .paragraph(let lines):
            MarkedText(lines.joined(separator: "\n"), mark).font(.system(size: 14.5)).foregroundStyle(ink).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        case .list(let items):
            let each = mark?.split(items.count) { [items[$0]] }
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(items.enumerated()), id: \.offset) { k, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•").foregroundStyle(ink)
                        MarkedText(item, each[part: k]).foregroundStyle(ink).fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.system(size: 14.5))
                }
            }
        case .quote(let lines):
            HStack(alignment: .top, spacing: 10) {
                Rectangle().fill(Color(hex: 0xC8CCD2)).frame(width: 3)
                MarkedText(lines.joined(separator: "\n"), mark).font(.system(size: 14)).foregroundStyle(Color(hex: 0x57606A))
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .code(_, let lines):
            MarkedText(lines.joined(separator: "\n"), mark).font(.system(size: 12.5, design: .monospaced)).foregroundStyle(ink)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12).padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(hex: 0xF6F8FA))
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color(hex: 0xD0D7DE), lineWidth: 1))
        }
    }
}

/// The SENDING bar under the tabs during the 10 s hold, then the sent stamp (screens SendCountdown, Sent).
struct SendingBars: View {
    @EnvironmentObject private var hub: AccountHub
    // An email goes out from its account, whichever is on screen.
    var body: some View { ForEach(hub.models) { m in SendingBar(send: m.send, account: hub.several ? m.accountTitle : nil) } }
}

struct SendingBar: View {
    @ObservedObject var send: SendController
    let account: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let h = send.hold {
            ZStack(alignment: .bottomLeading) {
                HStack(spacing: 14) {
                    Text(account.map { "SENDING FROM \($0.uppercased())" } ?? "SENDING").font(Theme.mono(12, .semibold)).foregroundStyle(Theme.background)
                        .padding(.horizontal, 8).padding(.vertical, 1).background(Theme.amber)
                    Text("‘\(h.subject)’").font(Theme.mono(13.5, .medium)).foregroundStyle(Theme.bright).lineLimit(1)
                    if h.track == true { MossTag(on: true, small: true) }
                    Text(h.recipients).font(Theme.mono(13)).foregroundStyle(Theme.dimmer).lineLimit(1)
                    Spacer()
                    if h.leaving {
                        Spinner()
                        Text("on its way").font(Theme.mono(13)).foregroundStyle(Theme.dimmer)
                    } else {
                        Text("\(Int(h.remaining.rounded(.up)))").font(Theme.mono(20, .semibold)).foregroundStyle(Theme.amber)
                        Text("s").font(Theme.mono(13)).foregroundStyle(Theme.dimmer)
                        Text("│").foregroundStyle(Theme.separator)
                        KeyHint("u", label: "undo → back to the draft")
                        KeyHint("⌘⇧↩", label: "send now")
                    }
                }
                .padding(.horizontal, 20).frame(height: 44)
                GeometryReader { g in
                    Rectangle().fill(Theme.amber)
                        .frame(width: g.size.width * h.remaining / SendController.holdSeconds, height: 3)
                        .animation(.linear(duration: 0.1), value: h.remaining)
                }
                .frame(height: 3)
            }
            .background(Color(hex: 0x15130C))
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
            .transition(.opacity)
        } else if let stamp = send.stamp {
            SentStamp(stamp: stamp, reduceMotion: reduceMotion)
        }
    }
}

/// "SENT ✓ 15:04" types on over a green sweep (§23.10); reduce motion: a plain fade.
struct SentStamp: View {
    let stamp: SendController.Stamp
    let reduceMotion: Bool
    static let glow = Color(hex: 0x7CFF9A)

    var body: some View {
        TimelineView(.animation) { ctx in
            let t = ctx.date.timeIntervalSince(stamp.at)
            let text = "SENT ✓ \(Format.clock(stamp.at)) · ‘\(stamp.subject)’"
            let typed = reduceMotion ? text.count : Int(max(0, min(1, (t - 0.72) / 0.38)) * Double(text.count))
            let sweep = reduceMotion ? 1 : max(0, min(1, (t - 0.18) / 0.54))
            let fade = t < 2.0 ? 1.0 : max(0, 1 - (t - 2.0) / 0.4)
            let height: CGFloat = reduceMotion ? 44 : (t < 0.18 ? 44 - 42 * t / 0.18 : (t < 0.72 ? 2 : 44))
            ZStack(alignment: .leading) {
                GeometryReader { g in
                    Rectangle().fill(Self.glow.opacity(0.10)).frame(width: g.size.width * sweep)
                    Rectangle().fill(Self.glow).frame(width: 2).offset(x: g.size.width * sweep)
                        .opacity(sweep < 1 ? 1 : 0)
                }
                Text(String(text.prefix(typed))).font(Theme.mono(14, .semibold)).foregroundStyle(Self.glow)
                    .padding(.horizontal, 20)
            }
            .frame(height: height)
            .background(Color(hex: 0x0C140D))
            .overlay(alignment: .bottom) { Rectangle().fill(Self.glow.opacity(0.6)).frame(height: 1) }
            .opacity(fade)
        }
        .frame(height: 44, alignment: .top)
    }
}

/// `4:drafts` (screen Drafts): open drafts, and what this app sent in the last 7 days.
struct DraftsView: View {
    @EnvironmentObject private var all: AllAccounts
    @EnvironmentObject private var found: ListFind
    @EnvironmentObject private var model: AppModel
    @StateObject private var tail = ScrollTail()
    @EnvironmentObject private var mail: MailController

    var body: some View {
        let drafts = model.listedDrafts, cursor = model.draftCursor
        let sent = model.listedSent
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Text("DRAFTS").font(Theme.mono(15, .semibold)).foregroundStyle(Theme.amber)
                Text("\(drafts.count) draft\(drafts.count == 1 ? "" : "s") · shared with agent sessions through mossmail")
                    .font(Theme.mono(13)).foregroundStyle(Theme.dimmer)
                Spacer()
            }
            .padding(.horizontal, 20).frame(height: 50)
            columns(["EDITED", "TO", "DRAFT", "MADE BY", "STATE"])
            ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    if drafts.isEmpty {
                        Text("no drafts · c new email · r reply on a topic").font(Theme.mono(13)).foregroundStyle(Theme.dimmer)
                            .padding(20).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ForEach(model.listedDraftSections) { section in
                        sectionHeader(section)
                        ForEach(section.groups) { group in
                            groupHeader(group, agent: section.agent)
                            ForEach(group.drafts) { d in
                                let model = group.account.flatMap(model.hub.model) ?? model
                                let id = group.account == nil ? d.draftId : model.rowKey(d.draftId)
                                DraftRow(draft: d, firstLine: model.firstLine(of: d), selected: id == cursor, inNewGroup: group.threadId == nil,
                                         find: found.row(id, current: id == cursor))
                                    .id(id)
                                    .onTapGesture { model.onDraft(d) {} }
                            }
                        }
                    }
                    HStack(spacing: 10) {
                        Text("SENT FROM THIS APP · LAST 7 DAYS").font(Theme.mono(12, .semibold)).foregroundStyle(Theme.text).kerning(0.8)
                        Rectangle().fill(Theme.border).frame(height: 1)
                    }
                    .padding(.horizontal, 20).padding(.top, 30).padding(.bottom, 10)
                    columns(["SENT", "TO", "SUBJECT · WHAT YOU SENT", "DRAFTED BY", "AGENTS"])
                    if sent.isEmpty {
                        Text("nothing sent from this app yet").font(Theme.mono(13)).foregroundStyle(Theme.dimmer)
                            .padding(20).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ForEach(sent, id: \.record.id) { SentRow(record: $0.record, account: model.hub.inAll ? TerminalAccountName($0.model) : nil) }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("drafts are files in \(AppModel.tildePath(mail.dataFolder.path))/accounts/<account>/drafts · agent sessions (MOSS or any other) write them with mossmail draft")
                        Text("only this app sends (⌘↩); sending removes the draft and logs draft.sent so every session knows")
                    }
                    .font(Theme.mono(12.5)).foregroundStyle(Theme.faint)
                    .padding(20).frame(maxWidth: .infinity, alignment: .leading)
                    ScrollTailSpacer(tail: tail)
                }
            }
            .onChange(of: cursor) { _, id in
                if let id { withAnimation(.linear(duration: 0.08)) { proxy.scrollTo(id) } }
            }
            .vimScroll(tail, proxy: proxy, command: model.scrollCommand) { model.draftCursor }
            }
        }
        .onAppear { model.hub.shown.forEach { $0.reloadDrafts() } }
    }

    /// `AGENT DRAFTS · 2` / `YOUR DRAFTS · 4`.
    private func sectionHeader(_ s: DraftSection) -> some View {
        HStack(spacing: 10) {
            Text(s.agent ? "AGENT DRAFTS" : "YOUR DRAFTS").font(Theme.mono(12, .semibold)).kerning(1)
                .foregroundStyle(s.agent ? Theme.aiText : Theme.amber)
            Text("\(s.count)").font(Theme.mono(12)).foregroundStyle(Theme.dimmer)
            if s.agent {
                Text("made by agent sessions · r on the topic won't open them · ⌘O in a draft lists them")
                    .font(Theme.mono(12)).foregroundStyle(Theme.faint).lineLimit(1)
            }
            Rectangle().fill(s.agent ? Theme.aiBorder : Theme.border).frame(height: 1)
        }
        .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 4)
    }

    /// A topic (◆ subject) or the new emails (✎), with its draft count.
    private func groupHeader(_ g: DraftGroup, agent: Bool) -> some View {
        HStack(spacing: 8) {
            Text(g.threadId == nil ? "✎" : "◆").font(Theme.mono(12)).foregroundStyle(agent ? Theme.ai : Theme.amber)
            Text(g.title).font(Theme.mono(13, .semibold)).foregroundStyle(Theme.bright).lineLimit(1)
            Text("· \(g.drafts.count) draft\(g.drafts.count == 1 ? "" : "s")").font(Theme.mono(12)).foregroundStyle(Theme.dimmer).fixedSize()
            if let m = g.account.flatMap(model.hub.model) { TerminalAccountName(m).font(Theme.mono(12, .semibold)).fixedSize() }
            Spacer()
        }
        .padding(.leading, 20 + ListColumns.mark).padding(.trailing, 20).padding(.top, 10).padding(.bottom, 2)
    }

    private func columns(_ names: [String]) -> some View {
        HStack(spacing: 0) {
            Spacer().frame(width: ListColumns.mark)
            Text(names[0]).frame(width: ListColumns.when, alignment: .leading)
            Text(names[1]).frame(width: ListColumns.from, alignment: .leading)
            Text(names[2]).frame(maxWidth: .infinity, alignment: .leading)
            Text(names[3]).frame(width: ListColumns.session, alignment: .leading)
            Text(names[4]).frame(width: ListColumns.state, alignment: .leading)
        }
        .font(Theme.mono(11.5)).foregroundStyle(Theme.faint).kerning(0.6)
        .padding(.horizontal, 20).frame(height: 28)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
    }
}

struct DraftRow: View {
    let draft: DraftRecord
    let firstLine: String
    let selected: Bool
    /// Under "new emails" the subject is shown (a topic's header already names it).
    var inNewGroup = false
    var find: RowFind?

    var body: some View {
        let texts = [inNewGroup ? (draft.subject.isEmpty ? "(no subject)" : draft.subject) : "", draft.toAddresses.first?.display ?? "—", firstLine.isEmpty ? "(empty)" : firstLine]
        let marks = RowFind.marks(find, texts)
        HStack(alignment: .top, spacing: 0) {
            Text(selected ? "›" : " ").font(Theme.mono(14, .semibold)).foregroundStyle(Theme.amber).frame(width: ListColumns.mark, alignment: .leading)
            VStack(alignment: .leading, spacing: 5) {
                Text(Format.when(draft.recency)).foregroundStyle(Theme.text)
                Text(Format.ago(draft.recency)).font(Theme.mono(12.5)).foregroundStyle(Theme.dimmer)
            }
            .frame(width: ListColumns.when, alignment: .leading)
            VStack(alignment: .leading, spacing: 5) {
                Text(marks[1]).font(Theme.mono(13.5, .semibold)).foregroundStyle(Theme.bright).lineLimit(1)
                Text(recipients).font(Theme.mono(12.5)).foregroundStyle(Theme.dimmer).lineLimit(1)
            }
            .padding(.trailing, 12)
            .frame(width: ListColumns.from, alignment: .leading)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    ModeTag(draft: draft)
                    if inNewGroup {
                        Text(marks[0]).font(Theme.mono(13.5, .semibold))
                            .foregroundStyle(Theme.bright).lineLimit(1)
                    }
                }
                Text(marks[2]).font(Theme.mono(13)).foregroundStyle(Theme.dim).lineLimit(1)
                if let find, find.inside > 0 { TerminalInside(count: find.inside, current: find.current && !find.shows(texts), what: "the draft") }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 5) {
                if draft.byAgent || draft.agentEdited { DraftTags(draft: draft, compact: true) } else { Text("you").foregroundStyle(Theme.text) }
                Text((draft.byAgent ? draft.createdBy + " · " : "") + "rev \(draft.rev)").font(Theme.mono(12.5)).foregroundStyle(Theme.dimmer)
            }
            .frame(width: ListColumns.session, alignment: .leading)
            VStack(alignment: .leading, spacing: 5) {
                switch draft.status {
                case .sendInterrupted: StateTag(text: "SEND INTERRUPTED", fg: Theme.red, bg: Theme.redBanner, border: nil)
                case .sendRequested: StateTag(text: "SEND REQUESTED", fg: Color(hex: 0x4FD1A1), bg: Color(hex: 0x10291F), border: nil)
                case .sending: StateTag(text: "SENDING", fg: Theme.amber, bg: Color(hex: 0x2A2112), border: nil)
                case .draft: StateTag(text: "DRAFT", fg: Theme.dim, bg: Theme.panelRaised, border: nil)
                }
                Text("not sent").font(Theme.mono(12.5)).foregroundStyle(Theme.dimmer)
            }
            .frame(width: ListColumns.state, alignment: .leading)
        }
        .font(Theme.mono(14))
        .padding(.horizontal, 20).padding(.vertical, 10)
        .background(selected ? Theme.panelRaised.opacity(0.55) : .clear)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.rowBorder).frame(height: 1) }
        .contentShape(Rectangle())
    }

    private var recipients: String {
        let n = draft.recipientCount
        if n == 0 { return "no recipients" }
        return n == 1 ? (draft.toAddresses.first?.email ?? "") : "+\(n - 1) more"
    }
}

struct SentRow: View {
    let record: SentRecord
    var account: TerminalAccountName?

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Spacer().frame(width: ListColumns.mark)
            Text(Format.when(record.sentAt)).frame(width: ListColumns.when, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                let to = record.to.flatMap { EmailAddress.parseList($0) }
                Text(to.first?.display ?? "—").foregroundStyle(Theme.bright).lineLimit(1)
                if let account { account.font(Theme.mono(12.5, .semibold)) }
                Text(to.first?.email ?? "").font(Theme.mono(12.5)).foregroundStyle(Theme.dimmer).lineLimit(1)
            }
            .frame(width: ListColumns.from, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                Text(record.subject).foregroundStyle(Theme.bright).lineLimit(1)
                (Text("you: ").foregroundStyle(Theme.faint) + Text(record.firstLine).foregroundStyle(Theme.dim)).font(Theme.mono(13)).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                Text(record.createdBy == "user" ? "you" : record.createdBy).foregroundStyle(record.createdBy == "moss" ? Theme.amber : Theme.text)
                Text("rev \(record.rev)" + (record.lastEditedBy != record.createdBy && record.lastEditedBy == "user" ? " · you edited" : ""))
                    .font(Theme.mono(12.5)).foregroundStyle(Theme.dimmer)
            }
            .frame(width: ListColumns.session, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                Text("✓ sent \(Format.ago(record.sentAt))").foregroundStyle(Theme.green)
                Text("agents notified · draft.sent").font(Theme.mono(12.5)).foregroundStyle(Theme.dimmer)
            }
            .frame(width: ListColumns.state, alignment: .leading)
        }
        .font(Theme.mono(14))
        .padding(.horizontal, 20).padding(.vertical, 13)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.rowBorder).frame(height: 1) }
    }
}

/// "Delete this draft?" (⌘⌫).
struct DeleteDraftOverlay: View {
    let subject: String

    var body: some View {
        ZStack {
            Color.black.opacity(0.6).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 16) {
                Text("DELETE THIS DRAFT?").font(Theme.mono(15, .semibold)).foregroundStyle(Theme.red).kerning(1)
                Text(subject.isEmpty ? "(no subject)" : subject).font(Theme.mono(14)).foregroundStyle(Theme.bright)
                Text("The draft folder is removed from your library; agents reading mossmail see draft.deleted.")
                    .font(Theme.mono(13)).foregroundStyle(Theme.dim)
                HStack(spacing: 14) {
                    KeyHint("↩", label: "delete")
                    KeyHint("esc", label: "keep it")
                }
            }
            .padding(24).frame(width: 560)
            .background(Color(hex: 0x11120D))
            .overlay(Rectangle().stroke(Theme.red, lineWidth: 1))
        }
    }
}

/// Tracked as a tag: filled amber "◆ TRACKED" when on, a hollow dashed "◇ NOT TRACKED" when off.
struct MossTag: View {
    let on: Bool
    var small = false

    var body: some View {
        Text(on ? "◆ TRACKED" : "◇ NOT TRACKED")
            .font(Theme.mono(small ? 11.5 : 13, .semibold)).kerning(1.2)
            .foregroundStyle(on ? Theme.background : Theme.faint)
            .padding(.horizontal, small ? 7 : 10).padding(.vertical, small ? 1 : 4)
            .background(on ? Theme.amber : Color.clear)
            .overlay {
                if !on { Rectangle().stroke(Theme.faint, style: StrokeStyle(lineWidth: 1, dash: [3, 3])) }
            }
    }
}

/// On both send confirms: whether this email carries the tracking label (`⇧L` switches it). On: an amber band, the
/// thread is tracked after sending. Off: a dashed, grey band that says the email won't be followed up, or (a thread
/// that was tracked) that tracking stops.
struct MossLabelBand: View {
    let confirm: AppModel.SendConfirm
    /// The short confirm: one line under the headline.
    let compact: Bool
    @EnvironmentObject private var mail: MailController

    var body: some View {
        let on = confirm.track
        let stopping = !on && confirm.tracked
        HStack(alignment: .center, spacing: 14) {
            MossTag(on: on)
            VStack(alignment: .leading, spacing: 3) {
                Text(headline)
                    .font(Theme.mono(compact ? 13.5 : 14, .semibold)).kerning(0.6)
                    .foregroundStyle(on ? Theme.amberLight : (stopping ? Theme.redSoft : Theme.dim))
                Text(detail).font(Theme.mono(12)).foregroundStyle(on ? Theme.dim : Theme.dimmer)
                    .lineLimit(compact ? 2 : 1).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            HStack(spacing: 7) {
                KeyCap("⇧L")
                Text(on ? "detach" : (stopping ? "keep" : "attach")).font(Theme.mono(12.5))
                    .foregroundStyle(on ? Theme.amber : Theme.text)
            }
        }
        .padding(.leading, 16).padding(.trailing, 14).padding(.vertical, compact ? 11 : 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(on ? Theme.amber.opacity(0.10) : (stopping ? Theme.red.opacity(0.06) : Color.clear))
        .overlay(alignment: .leading) {
            Rectangle().fill(on ? Theme.amber : (stopping ? Theme.redSoft : Color.clear)).frame(width: 3)
        }
        .overlay {
            if on {
                Rectangle().stroke(Theme.amber.opacity(0.5), lineWidth: 1)
            } else {
                Rectangle().stroke(stopping ? Theme.redSoft.opacity(0.5) : Theme.separator,
                                   style: StrokeStyle(lineWidth: 1, dash: stopping ? [] : [5, 4]))
            }
        }
        .animation(.easeOut(duration: 0.18), value: on)
    }

    private var label: String { mail.account?.mossLabelName ?? "tracked" }

    private var headline: String {
        switch (confirm.track, confirm.tracked) {
        case (true, false): return "WILL BE TRACKED"
        case (true, true): return confirm.finished.map { "STAYS TRACKED · \($0.uppercased())" } ?? "STAYS TRACKED"
        case (false, true): return "TRACKING ENDS"
        case (false, false): return "NOT TRACKED"
        }
    }

    private var detail: String {
        switch (confirm.track, confirm.tracked) {
        case (true, false): return "after sending, the thread gets ‘\(label)’ and is followed up in 2:tracked"
        case (true, true):
            return confirm.finished != nil ? "already tracked · the thread stays \(confirm.finished!.lowercased())"
                : "already tracked · the thread stays in 2:tracked"
        case (false, true): return "tracking stops · the thread's label and status go"
        case (false, false): return "not tracked · this email won't be followed up or appear in 2:tracked"
        }
    }
}

/// The plain body editor: the app's mono font, lines soft-wrapped at the wrap width (as the text is sent: one line per
/// paragraph), a dashed guide at that column. Fenced code blocks (```) are drawn as a tinted box in their own colour;
/// ⌘⇧C inserts one (around the selected lines, or empty at the cursor), and ↩ after an opening fence adds the closing
/// one. Tab goes to the header fields (inside code it indents); ⌘E opens the same text in Vim.
struct BodyTextEditor: NSViewRepresentable {
    @ObservedObject var compose: ComposeModel
    let columns: Int
    var focusOnAppear = false
    var onFocus: ((Bool) -> Void)?

    static let font = NSFont(name: "IBMPlexMono", size: 14) ?? .monospacedSystemFont(ofSize: 14, weight: .regular)
    static let inset = NSSize(width: 14, height: 6)
    static let ink = NSColor(red: 0xD8 / 255, green: 0xD4 / 255, blue: 0xC4 / 255, alpha: 1)
    static let codeInk = NSColor(red: 0xA8 / 255, green: 0xE0 / 255, blue: 0xC4 / 255, alpha: 1)
    static let fenceInk = NSColor(red: 0x5E / 255, green: 0x85 / 255, blue: 0x74 / 255, alpha: 1)
    static let codeFill = NSColor(red: 0x10 / 255, green: 0x18 / 255, blue: 0x14 / 255, alpha: 1)
    static let codeStroke = NSColor(red: 0x24 / 255, green: 0x38 / 255, blue: 0x2F / 255, alpha: 1)

    /// Width of the text column: `columns` characters plus the line padding.
    static func textWidth(_ columns: Int) -> CGFloat {
        let advance = ("0" as NSString).size(withAttributes: [.font: font]).width
        return ceil(advance * CGFloat(columns)) + 10
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        // TextKit 1: code blocks are text blocks (a box behind whole lines), which TextKit 2 doesn't draw.
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: Self.textWidth(columns), height: .greatestFiniteMagnitude))
        // Wrap at the column, not at the window's edge.
        container.widthTracksTextView = false
        layout.addTextContainer(container)
        let text = BodyNSTextView(frame: .zero, textContainer: container)
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.minSize = .zero
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        let scroll = NSScrollView()
        scroll.documentView = text
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        text.delegate = context.coordinator
        text.isRichText = false
        text.importsGraphics = false
        text.allowsUndo = true
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.isAutomaticSpellingCorrectionEnabled = false
        text.isContinuousSpellCheckingEnabled = true
        // No floating Writing Tools button or inline completions over the text.
        if #available(macOS 15.0, *) { text.writingToolsBehavior = .none }
        text.inlinePredictionType = .no
        text.font = Self.font
        text.textColor = Self.ink
        text.insertionPointColor = NSColor(red: 1, green: 0xB5 / 255, blue: 0x47 / 255, alpha: 1)
        text.selectedTextAttributes = [.backgroundColor: NSColor(red: 0x3A / 255, green: 0x33 / 255, blue: 0x20 / 255, alpha: 1)]
        text.drawsBackground = false
        text.textContainerInset = Self.inset
        text.defaultParagraphStyle = Coordinator.prose
        text.typingAttributes = Coordinator.proseAttributes
        text.string = compose.body
        text.onFocus = { [weak find = compose.find, onFocus] on in
            if on { find?.wentIn() }
            onFocus?(on)
        }
        context.coordinator.text = text
        context.coordinator.restyle(force: true)
        compose.attach(text)
        compose.focusText = { [weak text] in
            guard let text, let window = text.window else { return }
            window.makeFirstResponder(text)
        }
        compose.insertCode = { [weak coordinator = context.coordinator] in coordinator?.insertCode() }
        text.onPage = { [weak text, weak compose] in
            text?.onPage = nil
            if focusOnAppear { compose?.focusText?() }
            compose?.find.goWhenThere()
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let text = scroll.documentView as? NSTextView else { return }
        // Vim's :w / :wq, a rollback or an agent's edit put new text in the body.
        if text.string != compose.body {
            text.string = compose.body
            text.setSelectedRange(NSRange(location: 0, length: 0))
            context.coordinator.restyle(force: true)
            compose.find.changed()
        }
    }

    final class BodyNSTextView: NSTextView {
        var onFocus: ((Bool) -> Void)?
        override func becomeFirstResponder() -> Bool {
            let ok = super.becomeFirstResponder()
            if ok { onFocus?(true) }
            return ok
        }
        /// On the page, a moment after its layout.
        var onPage: (() -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { DispatchQueue.main.async { [weak self] in self?.onPage?() } }
        }

        override func resignFirstResponder() -> Bool {
            let ok = super.resignFirstResponder()
            if ok { onFocus?(false) }
            return ok
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        let parent: BodyTextEditor
        weak var text: NSTextView?
        /// Which lines were code (fences included) when the styles were last applied.
        private var styledCode: [Bool] = []
        init(_ parent: BodyTextEditor) { self.parent = parent }

        static let prose: NSParagraphStyle = {
            let p = NSMutableParagraphStyle()
            p.lineSpacing = 3
            return p
        }()
        static var proseAttributes: [NSAttributedString.Key: Any] {
            [.font: BodyTextEditor.font, .foregroundColor: BodyTextEditor.ink, .paragraphStyle: prose]
        }

        func textDidChange(_ notification: Notification) {
            guard let text else { return }
            restyle(force: false)
            parent.compose.find.changed()
            parent.compose.body = text.string
            parent.compose.bodyChanged()
        }

        /// Code lines get the code colour and one box per block; the rest is prose. Everything is restyled only when
        /// the set of code lines changes; otherwise just the line being typed in.
        func restyle(force: Bool) {
            guard let text, let storage = text.textStorage else { return }
            let lines = text.string.components(separatedBy: "\n")
            let code = DraftWrap.codeLines(lines)
            var starts: [Int] = []
            var at = 0
            for l in lines { starts.append(at); at += (l as NSString).length + 1 }
            func range(_ i: Int) -> NSRange {
                NSRange(location: starts[i], length: min((lines[i] as NSString).length + 1, storage.length - starts[i]))
            }
            func isFence(_ i: Int) -> Bool { lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") }
            storage.beginEditing()
            if force || code != styledCode {
                storage.setAttributes(Self.proseAttributes, range: NSRange(location: 0, length: storage.length))
                var i = 0
                while i < lines.count {
                    guard code[i] else { i += 1; continue }
                    var j = i
                    while j + 1 < lines.count, code[j + 1], !(isFence(j) && j > i) { j += 1 }
                    let block = Self.box()
                    for k in i...j { style(storage, range(k), block: block, fence: isFence(k)) }
                    i = j + 1
                }
                styledCode = code
            } else if let caret = text.selectedRanges.first?.rangeValue.location {
                // Only the line being typed in: it keeps the style its line has (a box shared with its neighbours).
                let ns = text.string as NSString
                let line = ns.lineRange(for: NSRange(location: min(caret, ns.length), length: 0))
                let index = ns.substring(to: line.location).components(separatedBy: "\n").count - 1
                if lines.indices.contains(index), line.length > 0 {
                    if code[index] {
                        let neighbour = index > 0 && code[index - 1] ? range(index - 1) : (index + 1 < lines.count && code[index + 1] ? range(index + 1) : nil)
                        let block = neighbour.flatMap { (storage.attribute(.paragraphStyle, at: $0.location, effectiveRange: nil) as? NSParagraphStyle)?.textBlocks.first } ?? Self.box()
                        style(storage, line, block: block, fence: isFence(index))
                    } else {
                        storage.setAttributes(Self.proseAttributes, range: line)
                    }
                }
            }
            storage.endEditing()
            // What is typed next takes the style of where the cursor is.
            if let caret = text.selectedRanges.first?.rangeValue.location, storage.length > 0 {
                let ns = text.string as NSString
                let line = ns.lineRange(for: NSRange(location: min(caret, ns.length), length: 0))
                let index = ns.substring(to: line.location).components(separatedBy: "\n").count - 1
                if code.indices.contains(index), code[index], line.location < storage.length {
                    text.typingAttributes = storage.attributes(at: line.location, effectiveRange: nil)
                } else {
                    text.typingAttributes = Self.proseAttributes
                }
            }
        }

        private func style(_ storage: NSTextStorage, _ r: NSRange, block: NSTextBlock, fence: Bool) {
            guard r.length > 0 || r.location < storage.length else { return }
            let p = NSMutableParagraphStyle()
            p.lineSpacing = 3
            p.textBlocks = [block]
            storage.setAttributes([.font: BodyTextEditor.font, .foregroundColor: fence ? BodyTextEditor.fenceInk : BodyTextEditor.codeInk,
                                   .paragraphStyle: p], range: r)
        }

        static func box() -> NSTextBlock {
            let b = NSTextBlock()
            // The box spans the text column (a block without a width is as narrow as one character).
            b.setContentWidth(100, type: .percentageValueType)
            b.backgroundColor = BodyTextEditor.codeFill
            b.setBorderColor(BodyTextEditor.codeStroke)
            b.setWidth(1, type: .absoluteValueType, for: .border)
            b.setWidth(10, type: .absoluteValueType, for: .padding, edge: .minX)
            b.setWidth(10, type: .absoluteValueType, for: .padding, edge: .maxX)
            b.setWidth(3, type: .absoluteValueType, for: .padding, edge: .minY)
            b.setWidth(3, type: .absoluteValueType, for: .padding, edge: .maxY)
            b.setWidth(4, type: .absoluteValueType, for: .margin, edge: .minY)
            b.setWidth(4, type: .absoluteValueType, for: .margin, edge: .maxY)
            return b
        }

        /// ⌘⇧C: fences around the selected lines, or an empty block on its own line with the cursor inside.
        func insertCode() {
            guard let text else { return }
            text.window?.makeFirstResponder(text)
            let ns = text.string as NSString
            let sel = text.selectedRange()
            if sel.length > 0 {
                let lines = ns.lineRange(for: sel)
                var inner = ns.substring(with: lines)
                let newline = inner.hasSuffix("\n")
                if newline { inner.removeLast() }
                text.insertText("```\n" + inner + "\n```" + (newline ? "\n" : ""), replacementRange: lines)
                return
            }
            let line = ns.lineRange(for: NSRange(location: sel.location, length: 0))
            var content = ns.substring(with: line)
            if content.hasSuffix("\n") { content.removeLast() }
            if content.trimmingCharacters(in: .whitespaces).isEmpty {
                // An empty line: the block goes here.
                let at = NSRange(location: line.location, length: (content as NSString).length)
                text.insertText("```\n\n```", replacementRange: at)
                text.setSelectedRange(NSRange(location: line.location + 4, length: 0))
            } else {
                // A line with text: the block starts on the next line.
                let end = line.location + (content as NSString).length
                text.insertText("\n```\n\n```", replacementRange: NSRange(location: end, length: 0))
                text.setSelectedRange(NSRange(location: end + 5, length: 0))
            }
            restyle(force: true)
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            let ns = textView.string as NSString
            let sel = textView.selectedRange()
            let line = ns.lineRange(for: NSRange(location: sel.location, length: 0))
            let lines = textView.string.components(separatedBy: "\n")
            let index = ns.substring(to: line.location).components(separatedBy: "\n").count - 1
            let code = DraftWrap.codeLines(lines)
            let inCode = code.indices.contains(index) && code[index]
            switch selector {
            case #selector(NSResponder.insertTab(_:)):
                if inCode { textView.insertText("    ", replacementRange: sel); return true }
                parent.compose.field = .to
                return true
            case #selector(NSResponder.insertBacktab(_:)):
                parent.compose.field = .subject
                return true
            case #selector(NSResponder.insertNewline(_:)):
                // ↩ at the end of an opening fence: the closing fence comes with it, the cursor goes between.
                guard sel.length == 0, lines.indices.contains(index) else { return false }
                let current = lines[index]
                let atEnd = sel.location == line.location + (current as NSString).length
                let opensBlock = current.trimmingCharacters(in: .whitespaces).hasPrefix("```")
                    && lines[..<index].filter { $0.trimmingCharacters(in: .whitespaces).hasPrefix("```") }.count % 2 == 0
                let closedLater = lines[(index + 1)...].contains { $0.trimmingCharacters(in: .whitespaces).hasPrefix("```") }
                guard atEnd, opensBlock, !closedLater else { return false }
                textView.insertText("\n\n```", replacementRange: sel)
                textView.setSelectedRange(NSRange(location: sel.location + 1, length: 0))
                restyle(force: true)
                return true
            default:
                return false
            }
        }
    }
}
