import AppKit
import MossMailCore
import SwiftUI

// One message of the open thread in the Mail look (DESIGN.md §41): a card per message, oldest first. A closed card
// shows who wrote, the first line and the agent's one-line summary; the open card (one at a time) shows the body,
// with Reply · Reply all · Forward under the time at the far right. Bodies are drawn from the same parsed HTML as the
// Terminal look (RichCache), in the Mail look's own type and colours.

/// How the open message's body is shown: the short view, the whole message (`v`) or the web page (`h`).
enum MailBodyMode: Hashable { case simple, whole, web }

struct MailMessageCard: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var vm: ThreadViewModel
    @ObservedObject var find: ThreadFind
    let index: Int
    let message: StoredMessage
    let me: String
    let ai: MessageAI
    /// The mail controller, not observed: attachments and pictures load through it.
    let mail: MailController

    @State private var hovering = false

    private var isOpen: Bool { vm.open == index }
    private var selected: Bool { vm.selected == index }
    private var isMe: Bool { !me.isEmpty && message.from?.email.lowercased() == me.lowercased() }
    private var name: String { isMe ? "You" : (message.from?.display ?? "Unknown sender") }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if isOpen {
                openHeader
                MailMessageBody(vm: vm, find: find, index: index, message: message, ai: ai, mail: mail)
                    .padding(.leading, 54).padding(.trailing, 18).padding(.bottom, 16)
                    .transition(.opacity)
            } else {
                closedRow
            }
        }
        .background { if isOpen { OpenMessageProbe(driver: vm.scroller) } }
        // The shadow is the card's shape only, so the text over it is not shadowed (and scrolls cheaply).
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(isOpen ? MS.bg : (hovering ? MS.hover : MS.bg))
            .shadow(color: isOpen ? MS.shadow.opacity(0.35) : .clear, radius: isOpen ? 10 : 0, y: isOpen ? 4 : 0))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(selected && !isOpen ? MS.selLine : (isOpen ? MS.line2 : MS.line), lineWidth: 1))
        .onHover { hovering = $0 }
        .animation(MS.quick, value: hovering)
    }

    // MARK: closed

    private var closedRow: some View {
        HStack(alignment: .top, spacing: 12) {
            Avatar(name: isMe ? (message.from?.name ?? NSFullUserName()) : name, email: message.from?.email ?? "", size: 30)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if message.isUnread { Circle().fill(MS.btn).frame(width: 7, height: 7) }
                    MarkedText(name, find.marks(.sender, message.id)).font(MS.font(13, message.isUnread ? .bold : .semibold)).foregroundStyle(MS.ink).lineLimit(1)
                }
                Text(line(message.snippet.isEmpty ? "(no text)" : message.snippet))
                    .font(MS.body).foregroundStyle(MS.ink3).lineLimit(1)
                aiLine
            }
            Spacer(minLength: 8)
            HStack(spacing: 7) {
                let n = find.hidden(message.id, line: message.snippet)
                if n > 0 { MatchPill(count: n) }
                if !message.attachments.isEmpty { Image(systemName: "paperclip").font(MS.font(11)).foregroundStyle(MS.muted) }
                Text(Format.full(message.date)).font(MS.small).foregroundStyle(MS.muted).lineLimit(1).fixedSize()
            }
            .padding(.top, 1)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .contentShape(Rectangle())
        .onTapGesture { openThis() }
        .help("Open this message (o)")
        .contextMenu { menu }
    }

    /// A closed message's line with the matches it shows.
    private func line(_ s: String) -> AttributedString { find.found?.finder.marked(s) ?? AttributedString(s) }

    /// Under a closed message: its summary's headline in pink, or where its summary is.
    @ViewBuilder private var aiLine: some View {
        if let s = ai.summary {
            (Text(Image(systemName: "sparkle")).font(MS.font(10, .semibold)) + Text(line(" " + s.headline)))
                .font(MS.small).foregroundStyle(MS.ai).lineLimit(1)
        } else if ai.writing {
            MSWritingLine(text: "Summarizing this message…").font(MS.small)
        } else if ai.queued {
            MSWritingLine(text: "", queued: true).font(MS.small)
        } else if let why = ai.failure {
            Text("Summary failed · \(why)").font(MS.small).foregroundStyle(MS.danger).lineLimit(1)
        }
    }

    // MARK: open

    private var openHeader: some View {
        HStack(alignment: .top, spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                Avatar(name: isMe ? (message.from?.name ?? NSFullUserName()) : name, email: message.from?.email ?? "", size: 30)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        MarkedText(name, find.marks(.sender, message.id)).font(MS.font(13, .semibold)).foregroundStyle(MS.ink).lineLimit(1)
                        if let email = message.from?.email, !isMe {
                            Text(email).font(MS.small).foregroundStyle(MS.faint).lineLimit(1).mailSelectable()
                        }
                    }
                    Text(recipients).font(MS.small).foregroundStyle(MS.muted).lineLimit(2).mailSelectable()
                }
            }
            .padding(.leading, 12).padding(.top, 10).padding(.bottom, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { withAnimation(MS.spring) { vm.collapse() } }
            .help("Close this message (o)")
            VStack(alignment: .trailing, spacing: 4) {
                HStack(spacing: 7) {
                    if !message.attachments.isEmpty { Image(systemName: "paperclip").font(MS.font(11)).foregroundStyle(MS.muted) }
                    Text(Format.full(message.date)).font(MS.small).foregroundStyle(MS.muted).lineLimit(1).fixedSize()
                        .help(message.date.formatted(date: .complete, time: .shortened))
                }
                .frame(height: 18)
                HStack(spacing: 0) {
                    MButton("Reply", icon: "arrowshape.turn.up.left", kind: .ghost, help: "Reply (r)") { answer(all: false) }
                    MButton("Reply All", icon: "arrowshape.turn.up.left.2", kind: .ghost, help: "Reply all (⇧R)") { answer(all: true) }
                    MButton("Forward", icon: "arrowshape.turn.up.right", kind: .ghost, help: "Forward (⇧F)") { answer(all: false, forward: true) }
                }
                .padding(.trailing, -6)
            }
            .padding(.top, 10).padding(.trailing, 14)
        }
        // On the header only: right-clicking the body keeps the text's own menu (Copy, Look Up…).
        .contextMenu { menu }
    }

    /// "to you · cc Lee Park, Nina Shah": names only past three recipients.
    private var recipients: String {
        let all = message.to + message.cc
        let short = all.count > 3
        func show(_ a: EmailAddress) -> String {
            if !me.isEmpty && a.email.lowercased() == me.lowercased() { return "you" }
            return short ? a.display : (a.name.map { "\($0) <\(a.email)>" } ?? a.email)
        }
        var parts = ["to " + (message.to.isEmpty ? "undisclosed recipients" : message.to.map(show).joined(separator: ", "))]
        if !message.cc.isEmpty { parts.append("cc " + message.cc.map(show).joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }

    // MARK: actions

    private func openThis() {
        withAnimation(MS.spring) {
            vm.selected = index
            vm.openSelected()
        }
    }

    private func answer(all: Bool, forward: Bool = false) {
        vm.selected = index
        model.answer(message, all: all, forward: forward)
    }

    @ViewBuilder private var menu: some View {
        Button(isOpen ? "Close Message" : "Open Message") { if isOpen { withAnimation(MS.spring) { vm.collapse() } } else { openThis() } }
        Divider()
        Button("Reply") { answer(all: false) }
        Button("Reply All") { answer(all: true) }
        Button("Forward") { answer(all: false, forward: true) }
        Divider()
        Button("Summarize This Message") { vm.selected = index; model.summarizeMessage(vm) }
        Button("Make a Gmail Filter for This Sender…") { vm.selected = index; model.filterSender() }
        if let email = message.from?.email {
            Divider()
            Button("Copy Sender Address") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(email, forType: .string)
            }
        }
    }
}

// MARK: body

/// The open message under its header: its summary, how it is shown, the body, quoted history and attachments.
struct MailMessageBody: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var vm: ThreadViewModel
    @ObservedObject var find: ThreadFind
    let index: Int
    let message: StoredMessage
    let ai: MessageAI
    let mail: MailController

    /// The web view is as tall as its page (measured after it loads).
    @State private var htmlHeight: CGFloat = MailHTMLHeights.get(nil)
    @State private var htmlReady = false
    @State private var htmlSlow = false
    @State private var resolvedHTML: (source: Int, html: String)?

    private var mode: MailBodyMode { vm.showHTML && message.htmlBody != nil ? .web : (vm.full ? .whole : .simple) }

    var body: some View {
        let doc = RichCache.doc(message)
        let hidden = hiddenCount(doc)
        let images = doc?.images.count ?? 0
        VStack(alignment: .leading, spacing: 12) {
            MailMessageSummary(ai: ai, marks: find.marks(.summary, message.id))
            controls(doc: doc, hidden: hidden, images: images)
            Group {
                switch mode {
                case .web: web
                case .whole: whole(doc)
                case .simple: simple(doc, hidden: hidden)
                }
            }
            .environment(\.findMarks, find.marks(.body, message.id))
            if !message.attachments.isEmpty { attachments }
            if let busy = vm.busy {
                HStack(spacing: 7) {
                    if busy.hasSuffix("…") { MSSpinner(size: 11) }
                    Text(busy.capitalizedFirst).lineLimit(1)
                }
                .font(MS.small).foregroundStyle(MS.muted)
                .transition(.opacity)
            }
        }
        .animation(MS.quick, value: vm.busy)
    }

    private func hiddenCount(_ doc: RichDocument?) -> Int {
        if let doc, !doc.visibleBlocks.isEmpty { return doc.quoteStart == nil ? 0 : doc.quotedMessages }
        return QuoteSplitter.split(message.plainBody).hiddenMessages
    }

    // MARK: controls

    /// Simple · Whole message · Web page, the images switch and Summarize: shown when there is something to switch.
    /// In a narrow column the buttons go under the switch.
    @ViewBuilder private func controls(doc: RichDocument?, hidden: Int, images: Int) -> some View {
        let html = message.htmlBody != nil
        let canSummarize = ai.summary == nil && ai.phase == nil
        let remote = remoteBlocked(doc)
        // While pictures are hidden the notice over the body has the Show Images button.
        let noticeShown = !vm.inlineImages && hiddenPictures(doc) > 0
        let imagesButton = mode != .web && images > 0 && !noticeShown
        let remoteButton = remote > 0 && !vm.remoteImages && (mode == .web || vm.inlineImages)
        let segmented = html || hidden > 0
        if segmented || imagesButton || remoteButton || canSummarize {
            let buttons = HStack(spacing: 8) {
                if imagesButton {
                    MButton(vm.inlineImages ? "Images Shown" : "Show Images", icon: "photo", kind: vm.inlineImages ? .soft : .normal,
                            help: "Show or hide the pictures in the text (m)") { toggleImages() }
                }
                if remoteButton {
                    MButton(remote == 1 ? "Load Remote Image" : "Load \(remote) Remote Images", icon: "icloud.and.arrow.down",
                            help: "Load pictures from the internet; the sender can tell the email was opened (i)") {
                        vm.remoteImages = true
                    }
                }
                if canSummarize {
                    MButton("Summarize", icon: "sparkle", help: "Summarize this message (⇧S)") {
                        vm.selected = index
                        model.summarizeMessage(vm)
                    }
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    if segmented { modeSwitch(html: html) }
                    Spacer(minLength: 8)
                    buttons
                }
                VStack(alignment: .leading, spacing: 8) {
                    if segmented { modeSwitch(html: html) }
                    buttons
                }
            }
        }
    }

    private func modeSwitch(html: Bool) -> some View {
        let options: [(MailBodyMode, String)] = html
            ? [(.simple, "Simple"), (.whole, "Whole message"), (.web, "Web page")]
            : [(.simple, "Simple"), (.whole, "Whole message")]
        return MSSegmented(options: options, selection: Binding(get: { mode }, set: { setMode($0) }))
            .fixedSize()
            .help("Simple: what was written · Whole message: history and images (v) · Web page: the email as sent (h)")
    }

    private func hiddenPictures(_ doc: RichDocument?) -> Int {
        guard let doc else { return 0 }
        let blocks = mode == .whole ? doc.blocks : doc.visibleBlocks
        return RichDocument.imageIndexes(blocks).filter { $0 < doc.images.count && !doc.images[$0].isIcon }.count
    }

    private func remoteBlocked(_ doc: RichDocument?) -> Int {
        if mode == .web, let html = message.htmlBody { return MessageParser.remoteImageCount(in: html) }
        guard let doc else { return 0 }
        return doc.images.filter { $0.src.lowercased().hasPrefix("http") && InlineImageCache[InlineImageCache.key($0, message: message)] == nil }.count
    }

    private func setMode(_ m: MailBodyMode) {
        if vm.open == nil { vm.openSelected() }
        switch m {
        case .simple: vm.full = false; vm.showHTML = false
        case .whole: vm.showHTML = false; vm.full = true
        case .web: vm.full = false; vm.showHTML = true
        }
    }

    private func toggleImages() {
        vm.inlineImages.toggle()
        if vm.inlineImages { vm.showHTML = false }
        mail.notice = vm.inlineImages ? "pictures shown in the text" : "pictures hidden"
    }

    // MARK: the three views

    @ViewBuilder private func simple(_ doc: RichDocument?, hidden: Int) -> some View {
        if let doc, !doc.visibleBlocks.isEmpty {
            hiddenNotice(doc, doc.visibleBlocks)
            MailRichBody(blocks: doc.visibleBlocks, images: doc.images, message: message, threadId: vm.threadId,
                         showImages: vm.inlineImages, allowRemote: vm.remoteImages, mail: mail)
        } else {
            let parts = QuoteSplitter.split(message.plainBody)
            let text = parts.visible.isEmpty ? message.snippet : parts.visible
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(message.attachments.isEmpty ? "No text in this message." : "No text · only the files below.")
                    .font(MS.font(13)).foregroundStyle(MS.faint)
            } else {
                MailPlainText(text: text, html: message.htmlBody)
            }
        }
        if hidden > 0 {
            Button { setMode(.whole) } label: {
                HStack(spacing: 6) {
                    Image(systemName: "ellipsis").font(MS.font(11, .bold))
                    Text("Show \(hidden) earlier message\(hidden == 1 ? "" : "s") quoted below")
                }
                .font(MS.font(12, .medium)).foregroundStyle(MS.ink3)
                .padding(.horizontal, 10).frame(height: 24)
                .background(Capsule().fill(MS.subtle))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("Show the whole message with its history (v)")
        }
    }

    /// The whole message: what was written, then the quoted history behind a rule in a softer colour.
    @ViewBuilder private func whole(_ doc: RichDocument?) -> some View {
        if let doc, !doc.blocks.isEmpty {
            hiddenNotice(doc, doc.blocks)
            if let q = doc.quoteStart, q > 0, q < doc.blocks.count {
                MailRichBody(blocks: doc.visibleBlocks, images: doc.images, message: message, threadId: vm.threadId,
                             showImages: vm.inlineImages, allowRemote: vm.remoteImages, mail: mail)
                MailQuoted {
                    MailRichBody(blocks: Array(doc.blocks[q...].drop { $0 == .blank }), images: doc.images, message: message,
                                 threadId: vm.threadId, showImages: vm.inlineImages, allowRemote: vm.remoteImages, mail: mail,
                                 quoted: true, wrapWidth: mailTextWidth - 17)
                }
                .environment(\.findMarks, find.quotedMarks(message.id))
            } else {
                MailRichBody(blocks: doc.blocks, images: doc.images, message: message, threadId: vm.threadId,
                             showImages: vm.inlineImages, allowRemote: vm.remoteImages, mail: mail)
                    .environment(\.findMarks, doc.quoteStart == nil ? find.marks(.body, message.id) : find.quotedMarks(message.id))
            }
        } else {
            let full = OpenMessage.fullBody(message)
            let visible = QuoteSplitter.split(message.plainBody).visible
            if !visible.isEmpty, full.hasPrefix(visible), full.count > visible.count {
                MailPlainText(text: visible, html: message.htmlBody)
                MailQuoted {
                    MailPlainText(text: String(full.dropFirst(visible.count)).trimmingCharacters(in: .newlines),
                                  html: message.htmlBody, quoted: true)
                }
                .environment(\.findMarks, find.quotedMarks(message.id))
            } else {
                MailPlainText(text: full, html: message.htmlBody)
            }
        }
    }

    /// The email as sent, in a white page: no scripts, remote content blocked until asked, links open the browser.
    @ViewBuilder private var web: some View {
        if let html = message.htmlBody {
            Group {
                if let r = resolvedHTML, r.source == html.hashValue {
                    HTMLMessageView(id: message.id, html: r.html, remoteImages: vm.remoteImages, height: $htmlHeight, ready: $htmlReady)
                } else {
                    Color.white
                }
            }
            .frame(height: htmlHeight)
            .overlay(alignment: .topLeading) { if !htmlReady { MailHTMLWaiting(slow: htmlSlow) } }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(MS.line, lineWidth: 1))
            .onAppear { htmlHeight = MailHTMLHeights.get(html.hashValue) }
            .onChange(of: htmlHeight) { _, h in MailHTMLHeights.set(html.hashValue, h) }
            .task(id: html.hashValue) { await resolveEmbedded(html) }
            .task(id: html.hashValue) {
                htmlSlow = false
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                htmlSlow = !htmlReady
            }
        }
    }

    /// Embedded (`cid:`) images become data: URLs, as in the Terminal look.
    private func resolveEmbedded(_ html: String) async {
        let ids = MessageParser.contentIds(in: html)
        var sources: [String: String] = [:]
        for id in ids {
            let trim = CharacterSet(charactersIn: "<> ")
            guard let part = message.attachments.first(where: { ($0.contentId ?? "").trimmingCharacters(in: trim) == id })
                    ?? message.attachments.first(where: { $0.filename == id }),
                  let path = try? await mail.attachmentFile(thread: vm.threadId, message: message, attachment: part),
                  let data = FileManager.default.contents(atPath: path) else { continue }
            let type = part.mimeType.lowercased().hasPrefix("image/") ? part.mimeType : "image/png"
            sources[id] = "data:\(type);base64,\(data.base64EncodedString())"
        }
        resolvedHTML = (html.hashValue, MessageParser.replacingContentIds(in: html, with: sources))
    }

    /// Over a body whose pictures are hidden: how many, and a button that shows them.
    @ViewBuilder private func hiddenNotice(_ doc: RichDocument, _ blocks: [RichBlock]) -> some View {
        if !vm.inlineImages {
            let shown = RichDocument.imageIndexes(blocks).filter { $0 < doc.images.count }
            let pictures = shown.filter { !doc.images[$0].isIcon }.count
            if pictures > 0 {
                HStack(spacing: 10) {
                    Image(systemName: "photo.on.rectangle.angled").font(MS.font(13)).foregroundStyle(MS.warn)
                    Text("\(pictures) picture\(pictures == 1 ? " is" : "s are") hidden and may carry part of the message.")
                        .font(MS.small).foregroundStyle(MS.ink3)
                    Spacer(minLength: 8)
                    MButton("Show Images", icon: "photo", kind: .link, help: "Show the pictures (m)") { toggleImages() }
                }
                .padding(.leading, 12).padding(.trailing, 4).padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(MS.warnBg))
            }
        }
    }

    // MARK: attachments

    private var attachments: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 220, maximum: 300), spacing: 10, alignment: .leading)],
                  alignment: .leading, spacing: 10) {
            ForEach(Array(message.attachments.enumerated()), id: \.offset) { i, a in
                MailAttachmentChip(attachment: a, picked: vm.attachment == i,
                                   open: { use(i, save: false) }, save: { use(i, save: true) })
            }
        }
        .padding(.top, 2)
    }

    private func use(_ i: Int, save: Bool) {
        vm.selected = index
        if vm.open != index { vm.openSelected() }
        vm.attachment = i
        vm.useAttachment(mail, save: save)
    }
}

/// An attachment: its kind, name and size. A click opens it; the arrow (or the menu) saves it to Downloads.
struct MailAttachmentChip: View {
    let attachment: StoredAttachment
    let picked: Bool
    let open: () -> Void
    let save: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(MS.font(19)).foregroundStyle(MS.accent).frame(width: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(attachment.filename).font(MS.font(12.5, .semibold)).foregroundStyle(MS.ink).lineLimit(1).truncationMode(.middle)
                Text(detail).font(MS.font(11.5)).foregroundStyle(MS.muted).lineLimit(1)
            }
            Spacer(minLength: 4)
            IconButton(icon: "arrow.down.circle", help: "Save to Downloads (s)", size: 26, action: save)
        }
        .padding(.leading, 11).padding(.trailing, 6).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(picked ? MS.selBg : (hovering ? MS.hover : MS.bg)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(picked ? MS.selLine : MS.line2, lineWidth: 1))
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .onHover { hovering = $0 }
        .animation(MS.quick, value: hovering)
        .help("Open \(attachment.filename) (a picks it, ↩ opens)")
        .contextMenu {
            Button("Open", action: open)
            Button("Save to Downloads", action: save)
        }
    }

    private var detail: String {
        let size = ByteCountFormatter.string(fromByteCount: Int64(attachment.size), countStyle: .file)
        let ext = (attachment.filename as NSString).pathExtension.uppercased()
        return ext.isEmpty ? size : "\(size) · \(ext)"
    }

    private var icon: String {
        let t = attachment.mimeType.lowercased()
        let ext = (attachment.filename as NSString).pathExtension.lowercased()
        if t.hasPrefix("image/") { return "photo" }
        if t.hasPrefix("video/") { return "film" }
        if t.hasPrefix("audio/") { return "waveform" }
        if t.contains("pdf") || ext == "pdf" { return "doc.richtext" }
        if ["zip", "gz", "tgz", "7z", "rar", "tar"].contains(ext) { return "archivebox" }
        if ["csv", "xls", "xlsx", "numbers"].contains(ext) { return "tablecells" }
        if ["log", "txt", "json", "xml"].contains(ext) || t.hasPrefix("text/") { return "doc.plaintext" }
        return "doc"
    }
}

/// On top of an open message: the agent's summary of it, in pink, or where that summary is.
struct MailMessageSummary: View {
    let ai: MessageAI
    var marks: FindMarks?

    var body: some View {
        if ai.summary != nil || ai.queued || ai.writing || ai.failure != nil {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    MailAILabel(text: "Summary")
                    if let s = ai.summary {
                        Text("by " + MessageAI.byline(s)).font(MS.small).foregroundStyle(MS.ai.opacity(0.75)).lineLimit(1)
                    }
                }
                if let s = ai.summary {
                    MarkedText(s.full, marks).font(MS.font(13)).foregroundStyle(MS.ink2).lineSpacing(3)
                        .mailSelectable().fixedSize(horizontal: false, vertical: true)
                } else if ai.writing {
                    MSWritingLine(text: "The topic's agent is reading this message…").font(MS.font(13))
                } else if ai.queued {
                    Text(ai.ahead == 0 ? "Queued · next in the topic's session" : "Queued · \(ai.ahead) ahead in the topic's session")
                        .font(MS.font(13)).foregroundStyle(MS.ai.opacity(0.8))
                } else if let why = ai.failure {
                    Text("Failed · \(why) · right-click the message to try again").font(MS.font(13)).foregroundStyle(MS.danger)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .frame(maxWidth: 720, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(MS.aiBg.opacity(0.7)))
            .transition(.opacity)
        }
    }
}

/// Over the web page until it has drawn; after 2 s it says WebKit is slow and how to read the message now.
struct MailHTMLWaiting: View {
    let slow: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) { MSSpinner(); Text("Drawing the web page…").foregroundStyle(MS.muted) }
            if slow { Text("macOS WebKit is slow to answer. Simple shows the message now.").foregroundStyle(MS.faint) }
        }
        .font(MS.small)
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(MS.bg)
    }
}

/// Web page heights by page, so a message opened again (or redrawn by the list) starts at its own height.
@MainActor
enum MailHTMLHeights {
    private static var heights: [Int: CGFloat] = [:]
    static func get(_ key: Int?) -> CGFloat { key.flatMap { heights[$0] } ?? 240 }
    static func set(_ key: Int, _ h: CGFloat) {
        if heights.count > 200 { heights.removeAll() }
        heights[key] = h
    }
}

// MARK: text

/// The text column's width: lines past this wrap (easier to read than the whole pane).
let mailTextWidth: CGFloat = 720

/// Quoted history: a rule at the left, the text in a softer colour.
struct MailQuoted<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .padding(.leading, 14)
            .overlay(alignment: .leading) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous).fill(MS.line3).frame(width: 3)
            }
            .padding(.top, 4)
    }
}

/// A text part with its links clickable.
struct MailPlainText: View {
    @Environment(\.findMarks) private var marks
    let text: String
    let html: String?
    var quoted = false

    var body: some View {
        MarkedText(MailRichBody.linked(text, html: html), marks)
            .font(MS.font(14)).foregroundStyle(quoted ? MS.muted : MS.ink2).lineSpacing(5).tint(MS.accent)
            .mailSelectable()
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: mailTextWidth, alignment: .leading)
    }
}

/// The HTML part drawn as text (RichDocument): paragraphs, lists, tables, cards, code and pictures, in the Mail
/// look's type. Same pieces as the Terminal look's RichBody.
struct MailRichBody: View {
    @Environment(\.findMarks) private var marks
    let blocks: [RichBlock]
    let images: [MessageParser.InlineImage]
    let message: StoredMessage
    let threadId: String
    let showImages: Bool
    let allowRemote: Bool
    let mail: MailController
    var centered = false
    /// Quoted history: drawn in a softer colour.
    var quoted = false
    var wrapWidth: CGFloat = mailTextWidth

    private enum Piece {
        case flow(FlowText, [Int])
        case table([[[RichRun]]], Bool)
        case rule
        case images([Int])
        case hidden([Int])
        case card(RichCard)
        case code([String])

        /// What the find counts in it.
        var texts: [String] {
            switch self {
            case .flow(let f, _): return f.strings
            case .table(let rows, let header): return RichDocument.texts([.table(rows: rows, header: header)])
            case .card(let c): return RichDocument.texts(c.blocks[...])
            case .code(let lines): return [lines.joined(separator: "\n")]
            case .rule, .images, .hidden: return []
            }
        }
    }

    var body: some View {
        let pieces = pieces
        let found = marks?.split(pieces.count) { pieces[$0].texts }
        VStack(alignment: centered ? .center : .leading, spacing: 10) {
            ForEach(Array(pieces.enumerated()), id: \.offset) { i, piece in
                let marks = found?[i]
                switch piece {
                case .flow(let text, let icons):
                    MailRichFlow(flow: text, marks: marks, icons: icons, images: images, message: message, threadId: threadId,
                                 showImages: showImages, allowRemote: allowRemote, mail: mail, quoted: quoted)
                        .multilineTextAlignment(centered ? .center : .leading)
                case .hidden(let ids):
                    MailHiddenImages(images: ids.map { images[$0] })
                case .card(let card):
                    AnyView(MailRichBody(blocks: card.blocks, images: images, message: message, threadId: threadId,
                                         showImages: showImages, allowRemote: allowRemote, mail: mail,
                                         centered: card.centered, quoted: quoted, wrapWidth: 640 - 32).environment(\.findMarks, marks))
                        .padding(.horizontal, 16).padding(.vertical, 12)
                        .frame(maxWidth: 640, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(card.tinted ? MS.card : Color.clear))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(MS.line, lineWidth: 1))
                case .table(let rows, let header):
                    MailRichTable(rows: rows, header: header, marks: marks)
                case .rule:
                    Rectangle().fill(MS.line).frame(height: 1).frame(maxWidth: 520)
                case .code(let lines):
                    MailCodeBox(text: lines.joined(separator: "\n"), marks: marks)
                case .images(let ids):
                    HStack(alignment: .top, spacing: 8) {
                        ForEach(ids, id: \.self) { i in
                            MailInlineImage(image: images[i], message: message, threadId: threadId, allowRemote: allowRemote, mail: mail)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: centered ? .infinity : wrapWidth, alignment: centered ? .center : .leading)
    }

    /// What the pieces are made from: the same inputs make the same pieces.
    private struct PiecesKey: Equatable {
        let showImages: Bool
        let centered: Bool
        let wrapWidth: CGFloat
        let icons: [Bool]
        let blocks: [RichBlock]
    }

    /// The last pieces made. A body is drawn again on every change in the window (each list move, each tick),
    /// and making them styles every run and looks for links in its text; the colours in them follow light and
    /// dark by themselves.
    @MainActor private static var piecesCache: [(key: PiecesKey, pieces: [Piece])] = []

    private var pieces: [Piece] {
        let key = PiecesKey(showImages: showImages, centered: centered, wrapWidth: wrapWidth,
                            icons: showImages ? [] : images.map(\.isIcon), blocks: blocks)
        if let hit = Self.piecesCache.last(where: { $0.key == key }) { return hit.pieces }
        let made = makePieces()
        Self.piecesCache.append((key, made))
        if Self.piecesCache.count > 32 { Self.piecesCache.removeFirst() }
        return made
    }

    /// Text, list and blank blocks run together into one text; the rest stand alone (as RichBody does).
    private func makePieces() -> [Piece] {
        var out: [Piece] = []
        var flow = FlowText()
        var icons: [Int] = []
        var lines = 0
        func endFlow() {
            flow.trim()
            if !flow.isEmpty { out.append(.flow(flow, icons)) }
            flow = FlowText()
            icons = []
            lines = 0
        }
        func newline() { if lines > 0 { flow.add(AttributedString("\n"), find: false) }; lines += 1 }
        // Two long lines with no blank between read as one block: a blank goes between.
        let columns = max(20, Int(wrapWidth / 7.2))
        var lastLength: Int?
        for b in blocks {
            switch b {
            case .text(let runs):
                let length = runs.filter { $0.image == nil }.reduce(0) { $0 + $1.text.count }
                if let last = lastLength, last > columns || length > columns, !centered { newline() }
                newline()
                flow.add(Self.attributed(runs), find: true)
                lastLength = length
                icons += runs.compactMap(\.image)
            case .bullet(let level, let marker, let runs):
                newline()
                lastLength = nil
                var m = AttributedString(String(repeating: "      ", count: level) + "  " + marker + "  ")
                m.foregroundColor = MS.muted
                flow.add(m, find: false)
                flow.add(Self.attributed(runs), find: true)
                icons += runs.compactMap(\.image)
            case .blank:
                lastLength = nil
                if lines > 0, !flow.isEmpty, flow.text.characters.last != "\n" { newline() }
            case .table(let rows, let header):
                lastLength = nil
                endFlow(); out.append(.table(rows, header))
            case .rule:
                lastLength = nil
                endFlow(); out.append(.rule)
            case .images(let ids):
                lastLength = nil
                guard showImages else {
                    let pictures = ids.filter { !images[$0].isIcon }
                    if !pictures.isEmpty { endFlow(); out.append(.hidden(pictures)) }
                    continue
                }
                endFlow(); out.append(.images(ids))
            case .card(let card):
                lastLength = nil
                endFlow(); out.append(.card(card))
            case .code(let lines):
                lastLength = nil
                endFlow(); out.append(.code(lines))
            }
        }
        endFlow()
        return out
    }

    /// Runs with their styles in the system font; addresses and links written as plain text become links too. An
    /// icon run is U+FFFC with a space either side; a button's words are drawn as a bold link.
    static func attributed(_ runs: [RichRun], size: CGFloat = 14) -> AttributedString {
        var out = AttributedString()
        for (k, r) in runs.enumerated() {
            if r.image != nil {
                if let last = out.characters.last, last != " ", last != "\n" { out += AttributedString(" ") }
                out += AttributedString("\u{FFFC}")
                if k + 1 < runs.count, !runs[k + 1].text.hasPrefix(" ") { out += AttributedString(" ") }
                continue
            }
            var a = AttributedString(r.button ? r.text.trimmingCharacters(in: .whitespaces) : r.text)
            let heavy = r.bold || r.large || r.button
            if heavy || r.italic || r.large {
                var font = Font.system(size: r.large ? size + 3 : size, weight: heavy ? .semibold : .regular)
                if r.italic { font = font.italic() }
                a.font = font
            }
            if heavy { a.foregroundColor = MS.ink }
            if r.accent { a.foregroundColor = MS.accent }
            if r.underline { a.underlineStyle = .single }
            if let link = r.link, let url = URL(string: link), ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
                a.link = url
                a.foregroundColor = MS.accent
                if !r.button { a.underlineStyle = .single }
            }
            if r.button, k + 1 == runs.count || !runs[k + 1].button { a += AttributedString(" ›") }
            out += a
        }
        return linkify(out, html: nil)
    }

    /// Plain text with its addresses and links clickable.
    static func linked(_ text: String, html: String?) -> AttributedString {
        // A plain-text body is drawn again on every change in the window: the last few are kept. (The same
        // message's strings share their storage, so comparing them is quick.)
        if let hit = linkedCache.last(where: { $0.text == text && $0.html == html }) { return hit.out }
        let out = linkify(AttributedString(text), html: html)
        linkedCache.append((text, html, out))
        if linkedCache.count > 16 { linkedCache.removeFirst() }
        return out
    }
    @MainActor private static var linkedCache: [(text: String, html: String?, out: AttributedString)] = []

    private static func linkify(_ input: AttributedString, html: String?) -> AttributedString {
        var out = input
        let text = String(out.characters)
        for link in MessageLinks.find(in: text, html: html) {
            guard let r = Range(NSRange(location: link.location, length: link.length), in: text),
                  let lower = AttributedString.Index(r.lowerBound, within: out),
                  let upper = AttributedString.Index(r.upperBound, within: out),
                  out[lower..<upper].runs.allSatisfy({ $0.link == nil }) else { continue }
            out[lower..<upper].link = link.url
            out[lower..<upper].foregroundColor = MS.accent
            out[lower..<upper].underlineStyle = .single
        }
        return out
    }
}

/// One flowing text; with pictures shown, its icons (logos, social links) are drawn in the line on a light chip.
struct MailRichFlow: View {
    let flow: FlowText
    let marks: FindMarks?
    let icons: [Int]
    let images: [MessageParser.InlineImage]
    let message: StoredMessage
    let threadId: String
    let showImages: Bool
    let allowRemote: Bool
    let mail: MailController
    var quoted = false
    @State private var loaded: [Int: NSImage] = [:]

    var body: some View {
        let m = marks?.mark(flow)
        draw(m?.text ?? flow.text)
            .findAnchor(m?.hasCurrent == true ? marks : nil)
            .font(MS.font(14)).foregroundStyle(quoted ? MS.muted : MS.ink2).lineSpacing(5).tint(MS.accent)
            .mailSelectable()
            .fixedSize(horizontal: false, vertical: true)
            .task(id: "\(message.id)|\(allowRemote)|\(showImages)|\(icons)") { await loadIcons() }
    }

    private func draw(_ text: AttributedString) -> Text {
        guard !icons.isEmpty else { return Text(found: text) }
        let parts = String(text.characters).components(separatedBy: "\u{FFFC}")
        guard showImages, parts.count == icons.count + 1 else { return Text(found: stripped(text)) }
        // Split the attributed text at the icon slots, keeping each part's styles.
        var result = Text("")
        var start = text.startIndex
        for (k, part) in parts.enumerated() {
            let end = text.characters.index(start, offsetBy: part.count)
            result = result + Text(found: AttributedString(text[start..<end]))
            if k < icons.count {
                if let chip = loaded[icons[k]] {
                    result = result + Text(Image(nsImage: chip)).baselineOffset(-4)
                }
                start = text.characters.index(after: end)
            }
        }
        return result
    }

    private func stripped(_ text: AttributedString) -> AttributedString {
        var result = text
        while let slot = result.range(of: "\u{FFFC}") { result.removeSubrange(slot) }
        return result
    }

    private func loadIcons() async {
        guard showImages, !icons.isEmpty else { return }
        var out: [Int: NSImage] = [:]
        for i in icons where i < images.count {
            if let asset = await InlineImageView.fetch(images[i], message: message, threadId: threadId, allowRemote: allowRemote, mail: mail),
               let chip = IconChip.make(asset.picture, image: images[i], key: InlineImageCache.key(images[i], message: message)).image {
                out[i] = chip
            }
        }
        if !Task.isCancelled { loaded = out }
    }
}

/// A picture from the email at its own size (never wider than the text). A click opens the preview.
struct MailInlineImage: View {
    @EnvironmentObject private var model: AppModel
    let image: MessageParser.InlineImage
    let message: StoredMessage
    let threadId: String
    let allowRemote: Bool
    let mail: MailController
    @State private var failed = false
    @State private var loaded: (key: String, asset: LoadedInlineImage)?

    private var key: String { InlineImageCache.key(image, message: message) }
    private var isRemote: Bool { image.src.lowercased().hasPrefix("http") }

    var body: some View {
        Group {
            if let asset = loaded?.key == key ? loaded?.asset : InlineImageCache[key] {
                let size = InlineImageView.displaySize(asset.picture, for: image)
                Button { model.imagePreview = InlineImagePreview(asset) } label: {
                    // Its own size at most (and never wider than the text); narrower when the column is.
                    Image(nsImage: asset.picture).resizable().interpolation(.high)
                        .aspectRatio(size.height > 0 ? size.width / size.height : 1, contentMode: .fit)
                        .frame(maxWidth: min(size.width, mailTextWidth))
                        .clipShape(RoundedRectangle(cornerRadius: size.width <= 48 ? 3 : 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .help("Click to enlarge " + image.name)
                .transition(.opacity)
            } else {
                placeholder
            }
        }
        .task(id: "\(key)|\(allowRemote)") { await load() }
    }

    private var placeholder: some View {
        HStack(spacing: 6) {
            if isRemote && !allowRemote {
                Image(systemName: "icloud").foregroundStyle(MS.muted)
                Text(image.name).foregroundStyle(MS.ink3)
                Text("remote · not loaded").foregroundStyle(MS.faint)
            } else if failed {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(MS.danger)
                Text(image.name).foregroundStyle(MS.ink3)
                Text("could not load").foregroundStyle(MS.danger)
            } else {
                MSSpinner(size: 10)
                Text(image.name).foregroundStyle(MS.muted)
            }
        }
        .font(MS.small).lineLimit(1)
        .padding(.horizontal, 9).padding(.vertical, 5)
        .frame(maxWidth: 360, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(MS.line2, style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
    }

    private func load() async {
        failed = false
        if isRemote && !allowRemote { return }
        let requested = key
        let asset = await InlineImageView.fetch(image, message: message, threadId: threadId, allowRemote: allowRemote, mail: mail)
        guard !Task.isCancelled else { return }
        if let asset { withAnimation(MS.quick) { loaded = (requested, asset) } } else { failed = true }
    }
}

/// Where pictures stood while they are hidden: a dashed chip per picture with its name and size.
struct MailHiddenImages: View {
    let images: [MessageParser.InlineImage]

    var body: some View {
        MailFlowLayout(spacing: 8, lineSpacing: 8) {
            ForEach(Array(images.enumerated()), id: \.offset) { _, image in
                HStack(spacing: 6) {
                    Image(systemName: "photo").foregroundStyle(MS.muted)
                    Text(image.name).foregroundStyle(MS.ink3).lineLimit(1).truncationMode(.middle)
                    if let w = image.width, let h = image.height { Text("\(w)×\(h)").foregroundStyle(MS.faint) }
                }
                .font(MS.small)
                .padding(.horizontal, 9).padding(.vertical, 5)
                .frame(maxWidth: 320, alignment: .leading)
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(MS.line3, style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
            }
        }
    }
}

/// A data table from the email: a grid with hairlines, the header row shaded.
struct MailRichTable: View {
    let rows: [[[RichRun]]]
    let header: Bool
    var marks: FindMarks?

    /// A wide table scrolls sideways inside the text column, as code does, instead of widening the message card.
    var body: some View {
        ScrollView(.horizontal, showsIndicators: true) { grid }
            .frame(maxWidth: mailTextWidth, alignment: .leading)
    }

    private var grid: some View {
        // A cell after a cell, as they are counted.
        let starts = rows.reduce(into: [0]) { $0.append($0.last! + $1.count) }
        let cells = rows.flatMap { $0 }
        let found = marks?.split(cells.count) { RichDocument.texts([.text(cells[$0])]) }
        return Grid(alignment: .topLeading, horizontalSpacing: 1, verticalSpacing: 1) {
            ForEach(Array(rows.enumerated()), id: \.offset) { r, row in
                GridRow {
                    ForEach(Array(row.enumerated()), id: \.offset) { c, cell in
                        let head = header && r == 0
                        MarkedText(MailRichBody.attributed(cell, size: 13), found?[starts[r] + c])
                            .font(MS.font(13, head ? .semibold : .regular))
                            .foregroundStyle(head ? MS.ink : MS.ink2)
                            .tint(MS.accent)
                            .mailSelectable()
                            .modifier(MailCellWidth(limit: 340))
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .background(head ? MS.subtle : MS.bg)
                    }
                }
            }
        }
        .padding(1)
        .background(MS.line2)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .fixedSize(horizontal: true, vertical: false)
    }
}

/// A table cell's text: its own width up to `limit`, and the height of its lines at that width. (A width cap alone
/// measured the text on one line, so a cell that wrapped spilled over the row below.)
struct MailCellWidth: ViewModifier {
    let limit: CGFloat
    func body(content: Content) -> some View { CappedWidth(limit: limit) { content } }

    private struct CappedWidth: Layout {
        let limit: CGFloat
        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            guard let s = subviews.first else { return .zero }
            let w = min(s.sizeThatFits(.unspecified).width, limit)
            return CGSize(width: w, height: s.sizeThatFits(ProposedViewSize(width: w, height: nil)).height)
        }
        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil))
        }
    }
}

/// Preformatted text: lines as written, scrolling sideways when long.
struct MailCodeBox: View {
    let text: String
    var marks: FindMarks?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            MarkedText(text.isEmpty ? " " : text, marks).font(MS.mono(12.5)).foregroundStyle(MS.ink2).lineSpacing(3)
                .fixedSize().mailSelectable()
                .padding(.horizontal, 12).padding(.vertical, 10)
        }
        .frame(maxWidth: mailTextWidth, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(MS.code))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(MS.line, lineWidth: 1))
    }
}
