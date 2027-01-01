import AppKit
import MossMailCore
import SwiftUI
import WebKit

/// The open thread (DESIGN.md §6.3): messages oldest first, collapsed to one row; one message open at a time.
@MainActor
final class ThreadViewModel: ObservableObject {
    let threadId: String
    let returnTab: Int
    @Published var thread: StoredThread?
    @Published var messages: [StoredMessage] = []
    @Published var selected = 0
    @Published var open: Int?
    /// `a` focuses the open message's attachments; the index of the chosen one.
    @Published var attachment: Int?
    @Published var showHTML = false { didSet { if showHTML != oldValue { scroller.toOpenMessage() } } }
    /// `v`: the open message in full (quoted and forwarded history, image markers); j/k then scroll.
    @Published var full = false { didSet { if oldValue, !full { scroller.toOpenMessage() } } }
    /// Drives the thread's scroll view for j/k in the full view and ⌃D/⌃U.
    let scroller = ScrollDriver()
    /// The matches of the search on this page.
    private(set) lazy var find = ThreadFind(self)
    @Published var remoteImages = false
    /// `m`: images drawn inside the text view (remembered across threads and launches).
    @Published var inlineImages = UserDefaults.standard.bool(forKey: "inlineImages") {
        didSet { UserDefaults.standard.set(inlineImages, forKey: "inlineImages") }
    }
    /// `⌘J`: the thread's agent session in a pane beside the messages.
    @Published var showPane = false
    /// `⇧X` once arms deleting the session; a second press within 4 s deletes it.
    var deleteArmedAt: Date?
    @Published var busy: String?

    init(threadId: String, returnTab: Int) {
        self.threadId = threadId
        self.returnTab = returnTab
    }

    func load(from mail: MailController) {
        guard let (t, msgs) = mail.thread(threadId) else { return }
        apply(t, msgs)
    }

    /// A thread read elsewhere (the Mail look reads the one beside the list off the main thread).
    func apply(_ t: StoredThread, _ msgs: [StoredMessage]) {
        let keep = messages.count
        thread = t
        messages = msgs
        if keep == 0 || msgs.count != keep {
            selected = max(0, msgs.count - 1)
            open = msgs.isEmpty ? nil : msgs.count - 1
        }
    }

    var openMessage: StoredMessage? { open.flatMap { messages.indices.contains($0) ? messages[$0] : nil } }

    func move(_ d: Int) {
        guard !messages.isEmpty else { return }
        selected = max(0, min(messages.count - 1, selected + d))
        attachment = nil
    }

    func openSelected() {
        open = selected
        attachment = nil
        showHTML = false
        full = false
        remoteImages = false
    }

    func collapse() {
        scroller.toOpenMessage()
        open = nil
        attachment = nil
        showHTML = false
        full = false
    }

    func nextAttachment() {
        guard let m = openMessage, !m.attachments.isEmpty else { return }
        attachment = attachment.map { ($0 + 1) % m.attachments.count } ?? 0
    }

    var chosenAttachment: StoredAttachment? {
        guard let m = openMessage, let a = attachment, m.attachments.indices.contains(a) else { return nil }
        return m.attachments[a]
    }

    /// `↩` on an attachment opens it (downloads once into the data folder); `s` saves a copy to ~/Downloads.
    func useAttachment(_ mail: MailController, save: Bool) {
        guard let m = openMessage, let a = chosenAttachment else { return }
        busy = save ? "saving \(a.filename)…" : "opening \(a.filename)…"
        Task {
            do {
                let path = try await mail.attachmentFile(thread: threadId, message: m, attachment: a)
                if save {
                    let dest = Self.uniqueDownloadPath(a.filename)
                    try FileManager.default.copyItem(atPath: path, toPath: dest)
                    busy = "saved to \(AppModel.tildePath(dest))"
                } else {
                    NSWorkspace.shared.open(URL(fileURLWithPath: path))
                    busy = nil
                }
            } catch {
                busy = "\(error)"
                AppLog.error("attachment", "not opened or saved: \(error)")
            }
        }
    }

    nonisolated static func uniqueDownloadPath(_ name: String) -> String {
        let dir = NSHomeDirectory() + "/Downloads"
        var path = dir + "/" + name
        var n = 2
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        while FileManager.default.fileExists(atPath: path) {
            path = dir + "/" + base + " \(n)" + (ext.isEmpty ? "" : "." + ext)
            n += 1
        }
        return path
    }
}

struct ThreadView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController
    @ObservedObject var vm: ThreadViewModel
    @StateObject private var tail = ScrollTail()

    var body: some View {
        VStack(spacing: 0) {
            if model.link != nil { TerminalLinkInside(id: vm.threadId) }
            ThreadTitle(vm: vm, find: vm.find)
            ThreadBriefing(vm: vm, find: vm.find)
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    columnHeader
                    messageList
                }
                if vm.showPane, let s = mail.sessions.session(for: vm.threadId) {
                    Rectangle().fill(Theme.border).frame(width: 1)
                    ThreadSessionPane(session: s, sessions: mail.sessions)
                        .frame(width: 640)
                        .transition(.move(edge: .trailing))
                }
            }
        }
    }

    private var messageList: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(vm.messages.enumerated()), id: \.element.id) { i, m in
                            MessageRow(find: vm.find, message: m, selected: i == vm.selected, isOpen: vm.open == i, me: mail.account?.email ?? "",
                                       ai: MessageAI(model.summaries, thread: vm.threadId, message: m.id))
                                .id(m.id)
                                .onTapGesture { vm.selected = i; vm.openSelected() }
                            if vm.open == i {
                                OpenMessage(vm: vm, find: vm.find, message: m, me: mail.account?.email ?? "",
                                            ai: MessageAI(model.summaries, thread: vm.threadId, message: m.id))
                                    .background(OpenMessageProbe(driver: vm.scroller))
                            }
                        }
                        ScrollFinder(driver: vm.scroller).frame(height: 0)
                        if let busy = vm.busy {
                            Text(busy).font(Theme.mono(12.5)).foregroundStyle(Theme.dimmer)
                                .padding(.horizontal, 62).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        ScrollTailSpacer(tail: tail)
                    }
                }
                .vimScroll(tail, proxy: proxy, command: model.scrollCommand) {
                    vm.messages.indices.contains(vm.selected) ? vm.messages[vm.selected].id : nil
                }
                .onChange(of: vm.selected) { _, i in
                    if vm.find.jumping { return }
                    if vm.messages.indices.contains(i) { withAnimation(.linear(duration: 0.08)) { proxy.scrollTo(vm.messages[i].id, anchor: .center) } }
                }
                .onAppear {
                    // Keep up to three earlier messages in view above the open one.
                    let i = max(0, vm.messages.count - 4)
                    if vm.messages.indices.contains(i) { proxy.scrollTo(vm.messages[i].id, anchor: .top) }
                }
            }
        }
    }

    private var columnHeader: some View {
        HStack(spacing: 0) {
            Spacer().frame(width: 42)
            Text("FROM").frame(width: 214, alignment: .leading)
            Text("MESSAGE").frame(maxWidth: .infinity, alignment: .leading)
            Text("WHEN").frame(width: 170, alignment: .leading)
        }
        .font(Theme.mono(11.5)).foregroundStyle(Theme.faint).kerning(0.6)
        .padding(.horizontal, 20).frame(height: 30)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
    }
}

/// The subject, the topic's status and its people, over the messages.
private struct ThreadTitle: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController
    @ObservedObject var vm: ThreadViewModel
    @ObservedObject var find: ThreadFind

    var body: some View {
        let t = vm.thread
        let tracked = t.map { mail.isTracked(labels: $0.labelIds) } ?? false
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                KeyHint("esc", label: AppModel.tabNames[vm.returnTab - 1])
                Text("│").foregroundStyle(Theme.separator)
                MarkedText(t?.subject.isEmpty == false ? t!.subject : "(no subject)", find.marks(.subject))
                    .font(Theme.mono(16, .semibold)).foregroundStyle(Theme.bright).lineLimit(1)
                if tracked {
                    if let st = model.tracking.state(vm.threadId) {
                        StatusTagView(status: st.status)
                    } else {
                        StateTag(text: "TRACKED", fg: Theme.amber, bg: Color(hex: 0x2A2112), border: nil)
                    }
                }
                if mail.pendingIds.contains(vm.threadId) {
                    StateTag(text: "WAITING FOR GMAIL", fg: Theme.dim, bg: Theme.panelRaised, border: Theme.separator)
                }
                Spacer()
                Text("M").font(Theme.mono(13, .semibold)).foregroundStyle(tracked ? Theme.amber : Theme.faint)
                Text(tracked ? "tracked ·" : "not tracked ·").font(Theme.mono(13)).foregroundStyle(Theme.dim)
                KeyHint("L", label: "toggle")
            }
            HStack(spacing: 8) {
                TerminalAccountOfPage()
                Text(participants).foregroundStyle(Theme.text)
                Text("·").foregroundStyle(Theme.faint)
                Text("\(vm.messages.count) message\(vm.messages.count == 1 ? "" : "s")").foregroundStyle(Theme.dimmer)
                if let labels = labelNames, !labels.isEmpty {
                    Text("·").foregroundStyle(Theme.faint)
                    Text(labels).foregroundStyle(Theme.dimmer)
                }
            }
            .font(Theme.mono(13)).padding(.leading, 118)
        }
        .padding(.horizontal, 20).padding(.vertical, 14)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
    }

    private var participants: String {
        let me = mail.account?.email ?? ""
        var names: [String] = []
        for p in vm.thread?.participants ?? [] {
            let n = p.email == me ? "you" : p.display
            if !names.contains(n) { names.append(n) }
        }
        if let i = names.firstIndex(of: "you") { names.remove(at: i); names.append("you") }
        return names.prefix(5).joined(separator: ", ") + (names.count > 5 ? " +\(names.count - 5)" : "")
    }

    private var labelNames: String? {
        guard let t = vm.thread else { return nil }
        return t.labelIds.compactMap { id in
            switch id {
            case Gmail.SystemLabel.inbox: return "inbox"
            case Gmail.SystemLabel.sent: return "sent"
            case Gmail.SystemLabel.starred: return "starred"
            case Gmail.SystemLabel.unread: return nil
            case _ where mail.account?.trackingLabelIds.contains(id) == true: return nil
            default: return id.hasPrefix("CATEGORY_") || id.hasPrefix("Label_") ? nil : id.lowercased()
            }
        }.joined(separator: " · ")
    }
}

/// A message's summary and its place in the topic session's queue, read once per row.
struct MessageAI {
    var summary: MessageSummary?
    var phase: SummaryCenter.Phase?
    var ahead = 0

    @MainActor init(_ summaries: SummaryCenter, thread: String, message: String) {
        summary = summaries.messageSummary(thread: thread, message: message)
        phase = summaries.messagePhase(message)
        if phase == .queued { ahead = summaries.ahead(SummaryCenter.messageKey(message)) }
    }

    var queued: Bool { phase == .queued }
    var writing: Bool { phase == .writing }
    var failure: String? { if case .failed(let why) = phase { return why }; return nil }

    static func byline(_ s: MessageSummary) -> String {
        let agent = s.agent.flatMap(AgentSessionRecord.Agent.init)
        let model = agent.flatMap { a in AgentCatalog.models(for: a).first { $0.id == s.model }?.label } ?? s.model
        return ([agent?.title ?? "an agent", model].compactMap { $0 } + [s.automatic ? "automatic" : "asked",
                Format.ago(s.createdAt)]).joined(separator: " · ")
    }
}

/// The marker column's summary sign: ⧗ queued, a pulsing ✦ while written, ! when it failed.
struct SummarySign: View {
    let ai: MessageAI

    var body: some View {
        if ai.queued {
            Text("⧗").font(Theme.mono(12.5)).foregroundStyle(Theme.ai.opacity(0.85)).help("queued for a summary")
        } else if ai.writing {
            TimelineView(.periodic(from: .now, by: 0.1)) { ctx in
                let t = ctx.date.timeIntervalSinceReferenceDate
                Text("✦").font(Theme.mono(12.5)).foregroundStyle(Theme.ai.opacity(0.45 + 0.55 * abs(sin(t * 2.6))))
            }
        } else if ai.failure != nil {
            Text("!").font(Theme.mono(12.5, .semibold)).foregroundStyle(Theme.redSoft)
        }
    }
}

struct MessageRow: View {
    @ObservedObject var find: ThreadFind
    let message: StoredMessage
    let selected: Bool
    let isOpen: Bool
    let me: String
    var ai: MessageAI

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            mainLine
            if !isOpen { aiLine }
        }
        .background(selected ? Theme.panelRaised.opacity(0.55) : (isOpen ? Theme.panel : Color.clear))
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.rowBorder).frame(height: 1) }
        .contentShape(Rectangle())
    }

    /// Under the row: the summary's headline (the whole summary on the selected row), or where its summary is.
    @ViewBuilder private var aiLine: some View {
        let inset: CGFloat = 20 + 42 + 214
        if let s = ai.summary {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                AIChip()
                if selected {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(line(s.full)).font(Theme.mono(13.5)).foregroundStyle(Theme.aiText).lineSpacing(4)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(MessageAI.byline(s)).font(Theme.mono(11.5)).foregroundStyle(Theme.ai.opacity(0.6))
                    }
                    .frame(maxWidth: 900, alignment: .leading)
                } else {
                    Text(line(s.headline)).font(Theme.mono(13)).foregroundStyle(Theme.aiText.opacity(0.85)).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, inset).padding(.trailing, 20).padding(.top, -6).padding(.bottom, 11)
        } else if ai.queued || ai.writing || ai.failure != nil {
            HStack(spacing: 8) {
                if ai.writing {
                    Text("the topic's agent is summarizing this message").foregroundStyle(Theme.ai.opacity(0.85))
                    AIBar()
                } else if ai.queued {
                    Text(ai.ahead == 0 ? "queued for a summary · next in the topic's session"
                         : "queued for a summary · \(ai.ahead) ahead in the topic's session").foregroundStyle(Theme.ai.opacity(0.7))
                } else if let why = ai.failure {
                    Text("summary failed · \(why)").foregroundStyle(Theme.redSoft)
                    KeyHint("⇧S", label: "retry")
                }
                Spacer(minLength: 0)
            }
            .font(Theme.mono(12.5))
            .padding(.leading, inset).padding(.trailing, 20).padding(.top, -6).padding(.bottom, 10)
        }
    }

    /// A line with the matches it shows.
    private func line(_ s: String) -> AttributedString { find.found?.finder.marked(s) ?? AttributedString(s) }

    private var mainLine: some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(selected ? "›" : " ").font(Theme.mono(14, .semibold)).foregroundStyle(Theme.amber)
                SummarySign(ai: ai)
            }
            .frame(width: 42, alignment: .leading)
            MarkedText(message.from?.email == me ? "you" : (message.from?.display ?? "?"), find.marks(.sender, message.id))
                .font(Theme.mono(14, selected || message.isUnread ? .semibold : .regular))
                .foregroundStyle(selected || message.isUnread ? Theme.bright : Theme.text)
                .frame(width: 214, alignment: .leading).lineLimit(1)
            HStack(spacing: 12) {
                Text(isOpen ? AttributedString(message.snippet) : line(message.snippet))
                    .font(Theme.mono(14, selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Theme.bright : Theme.text)
                    .lineLimit(1)
                let n = isOpen ? 0 : find.hidden(message.id, line: message.snippet)
                if n > 0 { TerminalMatches(count: n) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(message.attachments.isEmpty ? "" : "📎").frame(width: 30)
            Text(Format.full(message.date)).font(Theme.mono(13)).foregroundStyle(Theme.dimmer).frame(width: 170, alignment: .leading)
        }
        .padding(.horizontal, 20).frame(height: 41)
    }
}

/// The small "AI" tag in front of agent-written text.
struct AIChip: View {
    var body: some View {
        Text("✦ AI").font(Theme.mono(10.5, .semibold)).kerning(0.5).foregroundStyle(Theme.ai)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(Theme.aiBackground)
            .overlay(RoundedRectangle(cornerRadius: 2).stroke(Theme.aiBorder, lineWidth: 1))
    }
}

/// A small moving bar while an agent writes.
struct AIBar: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.09)) { ctx in
            let cells = 8
            let t = Int(ctx.date.timeIntervalSinceReferenceDate / 0.09)
            let span = cells + 3
            let head = t % (span * 2) < span ? t % span : span - 1 - t % span
            HStack(spacing: 2) {
                ForEach(0..<cells, id: \.self) { i in
                    let d = abs(i - (head - 1))
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Theme.ai.opacity(d == 0 ? 0.95 : d == 1 ? 0.5 : d == 2 ? 0.25 : 0.1))
                        .frame(width: 5, height: 5)
                }
            }
        }
    }
}

/// On top of an open message: its summary in a violet block, or where the summary is.
struct MessageSummaryBlock: View {
    let ai: MessageAI
    var marks: FindMarks?

    var body: some View {
        if ai.summary != nil || ai.queued || ai.writing || ai.failure != nil {
            HStack(spacing: 0) {
                Rectangle().fill(Theme.ai).frame(width: 3)
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 10) {
                        Text("✦ AI SUMMARY").font(Theme.mono(11.5, .semibold)).kerning(0.8).foregroundStyle(Theme.ai)
                        if let s = ai.summary {
                            Text(MessageAI.byline(s)).font(Theme.mono(11.5)).foregroundStyle(Theme.ai.opacity(0.6))
                        }
                        Spacer(minLength: 0)
                    }
                    if let s = ai.summary {
                        MarkedText(s.full, marks).font(Theme.mono(13.5)).foregroundStyle(Theme.aiText).lineSpacing(4)
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    } else if ai.writing {
                        HStack(spacing: 8) {
                            Text("the topic's agent is reading this message").foregroundStyle(Theme.aiText.opacity(0.85))
                            AIBar()
                        }
                        .font(Theme.mono(13))
                    } else if ai.queued {
                        Text(ai.ahead == 0 ? "queued · next in the topic's session" : "queued · \(ai.ahead) ahead in the topic's session")
                            .font(Theme.mono(13)).foregroundStyle(Theme.aiText.opacity(0.7))
                    } else if let why = ai.failure {
                        HStack(spacing: 8) {
                            Text("failed · \(why)").foregroundStyle(Theme.redSoft)
                            KeyHint("⇧S", label: "retry")
                        }
                        .font(Theme.mono(13))
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 11)
            }
            .background(Theme.aiBackground)
            .overlay(Rectangle().stroke(Theme.aiBorder.opacity(0.7), lineWidth: 1))
            .frame(maxWidth: 900, alignment: .leading)
        }
    }
}

struct OpenMessage: View {
    @EnvironmentObject private var mail: MailController
    @ObservedObject var vm: ThreadViewModel
    @ObservedObject var find: ThreadFind
    let message: StoredMessage
    let me: String
    let ai: MessageAI
    /// The HTML view is as tall as its content (measured after it loads), so it reads inline with the thread.
    @State private var htmlHeight: CGFloat = 240
    @State private var htmlReady = false
    @State private var htmlSlow = false
    /// The HTML with its embedded (`cid:`) images swapped for their bytes, for the HTML it was made from.
    @State private var resolvedHTML: (source: Int, html: String)?

    /// Under a body with inline images: how to hide them, and remote ones still blocked.
    @ViewBuilder private func imageHint(_ images: [MessageParser.InlineImage]) -> some View {
        // Remote images not fetched yet (ones fetched earlier stay cached for the session and show anyway).
        let remote = images.filter { $0.src.lowercased().hasPrefix("http") && InlineImageCache[InlineImageCache.key($0, message: message)] == nil }.count
        HStack(spacing: 8) {
            Text("▣ \(images.count) image\(images.count == 1 ? "" : "s") inline").foregroundStyle(Theme.faint)
            KeyHint("m", label: "hide images")
            if remote > 0 && !vm.remoteImages {
                Text("· \(remote) remote, blocked ·").foregroundStyle(Theme.faint)
                KeyHint("i", label: "load remote")
            }
        }
        .font(Theme.mono(12.5))
    }

    /// Embedded images (`src="cid:…"`, Outlook signatures and pasted screenshots) come with the message as
    /// attachments: their bytes go into the page as data: URLs, since the web view can't open `cid:`. Ids the
    /// message doesn't carry (quoted from older emails) stay as they are.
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

    /// The amber notice over a body whose pictures are hidden (none when images show, or only icons are hidden).
    @ViewBuilder private func hiddenNotice(_ doc: RichDocument, _ blocks: [RichBlock]) -> some View {
        if !vm.inlineImages {
            let shown = RichDocument.imageIndexes(blocks).filter { $0 < doc.images.count }
            let pictures = shown.filter { !doc.images[$0].isIcon }.count
            if pictures > 0 { HiddenImagesNotice(pictures: pictures, icons: shown.count - pictures) }
        }
    }

    /// The full view's text: the HTML part as text with everything kept (it carries forwarded and quoted history
    /// and the images), else the whole text part.
    nonisolated static func fullBody(_ message: StoredMessage) -> String {
        if let html = message.htmlBody { return MessageParser.fullText(fromHTML: html) }
        return QuoteSplitter.squeeze((message.textBody ?? message.snippet).components(separatedBy: "\n")[...])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            MessageSummaryBlock(ai: ai, marks: find.marks(.summary, message.id))
            VStack(alignment: .leading, spacing: 4) {
                headerLine("from", [message.from].compactMap { $0 }.map(addr).joined() + " · " + Format.full(message.date))
                headerLine("to", recipients)
            }
            if vm.showHTML, let html = message.htmlBody {
                let remote = MessageParser.remoteImageCount(in: html)
                HStack(spacing: 10) {
                    Text("HTML").font(Theme.mono(11.5, .semibold)).foregroundStyle(Theme.amber)
                    if remote == 0 {
                        Text("no remote images ·").foregroundStyle(Theme.dimmer)
                    } else if vm.remoteImages {
                        Text("\(remote) remote image\(remote == 1 ? "" : "s") loaded ·").foregroundStyle(Theme.dimmer)
                    } else {
                        Text("\(remote) remote image\(remote == 1 ? "" : "s") blocked ·").foregroundStyle(Theme.dimmer)
                        KeyHint("i", label: "load")
                    }
                    KeyHint("h", label: "plain text")
                }
                .font(Theme.mono(12.5))
                Group {
                    if let r = resolvedHTML, r.source == html.hashValue {
                        HTMLMessageView(id: message.id, html: r.html, remoteImages: vm.remoteImages, height: $htmlHeight, ready: $htmlReady)
                    } else {
                        Color.white
                    }
                }
                    .environment(\.findMarks, find.marks(.body, message.id))
                    .frame(height: htmlHeight)
                    .overlay(alignment: .topLeading) { if !htmlReady { HTMLWaiting(slow: htmlSlow) } }
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .task(id: html.hashValue) { await resolveEmbedded(html) }
                    .task(id: html.hashValue) {
                        htmlSlow = false
                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                        htmlSlow = !htmlReady
                    }
            } else if vm.full {
                HStack(spacing: 10) {
                    Text("FULL MESSAGE").font(Theme.mono(11.5, .semibold)).foregroundStyle(Theme.amber)
                    Text("history and images included ·").foregroundStyle(Theme.dimmer)
                    KeyHint("j", "k", label: "scroll")
                    KeyHint("⌃D", "⌃U", label: "half page")
                    KeyHint("v", label: "short view")
                }
                .font(Theme.mono(12.5))
                if let doc = RichCache.doc(message), !doc.blocks.isEmpty {
                    hiddenNotice(doc, doc.blocks)
                    RichBody(blocks: doc.blocks, images: doc.images, message: message, threadId: vm.threadId,
                             showImages: vm.inlineImages, allowRemote: vm.remoteImages)
                        .environment(\.findMarks, doc.visibleBlocks.isEmpty ? find.quotedMarks(message.id) : find.marks(.body, message.id))
                        .wrapGuide()
                    if !doc.images.isEmpty { imageHint(doc.images) }
                } else {
                    MarkedText(LinkedBody.attributed(OpenMessage.fullBody(message), html: message.htmlBody), find.marks(.body, message.id))
                        .font(Theme.mono(14)).foregroundStyle(Theme.text).lineSpacing(5)
                        .textSelection(.enabled)
                        .wrapGuide()
                }
            } else {
                let doc = RichCache.doc(message)
                let images = doc?.images.count ?? 0
                let hidden: Int
                if let doc, !doc.visibleBlocks.isEmpty {
                    // The HTML part with its formatting; quoted history hidden.
                    let _ = hidden = doc.quoteStart == nil ? 0 : doc.quotedMessages
                    hiddenNotice(doc, doc.visibleBlocks)
                    RichBody(blocks: doc.visibleBlocks, images: doc.images, message: message, threadId: vm.threadId,
                             showImages: vm.inlineImages, allowRemote: vm.remoteImages)
                        .environment(\.findMarks, find.marks(.body, message.id))
                        .wrapGuide()
                    if vm.inlineImages && images > 0 { imageHint(doc.images) }
                } else {
                    let parts = QuoteSplitter.split(message.plainBody)
                    let _ = hidden = parts.hiddenMessages
                    MarkedText(LinkedBody.attributed(parts.visible, html: message.htmlBody), find.marks(.body, message.id))
                        .font(Theme.mono(14)).foregroundStyle(Theme.text).lineSpacing(5)
                        .textSelection(.enabled)
                        .wrapGuide()
                }
                let omitted = [hidden > 0 ? "\(hidden) earlier message\(hidden == 1 ? "" : "s") quoted" : nil,
                               images > 0 && !vm.inlineImages ? "\(images) image\(images == 1 ? "" : "s")" : nil].compactMap { $0 }
                HStack(spacing: 8) {
                    if !omitted.isEmpty {
                        Text("··· " + omitted.joined(separator: " · ") + " not shown").foregroundStyle(Theme.faint)
                        if images > 0 && !vm.inlineImages { KeyHint("m", label: "show images") }
                        if hidden > 0 { KeyHint("v", label: "show all") }
                    }
                    if message.htmlBody != nil { KeyHint("h", label: "show the HTML version") }
                    if ai.summary == nil && ai.phase == nil { KeyHint("⇧S", label: "summarize this message") }
                }
                .font(Theme.mono(12.5))
            }
            if !message.attachments.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 10) {
                        Text("ATTACHMENTS").font(Theme.mono(11.5)).foregroundStyle(Theme.faint)
                        KeyHint("a", label: "next")
                        KeyHint("↩", label: "open")
                        KeyHint("s", label: "save to Downloads")
                    }
                    ForEach(Array(message.attachments.enumerated()), id: \.offset) { i, a in
                        HStack(spacing: 8) {
                            Text(vm.attachment == i ? "›" : " ").foregroundStyle(Theme.amber)
                            Text("📎 \(a.filename)").foregroundStyle(vm.attachment == i ? Theme.bright : Theme.text)
                            Text(ByteCountFormatter.string(fromByteCount: Int64(a.size), countStyle: .file)).foregroundStyle(Theme.faint)
                        }
                        .font(Theme.mono(13))
                    }
                }
            }
        }
        .padding(.leading, 62).padding(.trailing, 20).padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.panel)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.rowBorder).frame(height: 1) }
    }

    /// Names only past three recipients, so a long Cc list stays on two lines.
    private var recipients: String {
        let all = message.to + message.cc
        let short = all.count > 3
        let names = { (list: [EmailAddress]) in list.map { short ? ($0.email == me ? "you" : $0.display) : addr($0) }.joined(separator: ", ") }
        var parts = [names(message.to)]
        if !message.cc.isEmpty { parts.append("cc " + names(message.cc)) }
        return parts.joined(separator: " · ")
    }

    private func addr(_ a: EmailAddress) -> String {
        a.email == me ? "you" : (a.name.map { "\($0) <\(a.email)>" } ?? a.email)
    }

    private func headerLine(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 0) {
            Text(label).foregroundStyle(Theme.faint).frame(width: 56, alignment: .leading)
            Text(value).foregroundStyle(Theme.dim).textSelection(.enabled).lineLimit(2).truncationMode(.tail)
        }
        .font(Theme.mono(13))
    }
}

/// The HTML version of a message, as tall as its content: no JavaScript, remote content blocked until `i`, links
/// open in the browser. The thread's own scrolling (trackpad, ⌃D/⌃U) moves through it. The web view comes from
/// `HTMLWeb`, started before `h`.
struct HTMLMessageView: NSViewRepresentable {
    @Environment(\.findMarks) private var marks
    let id: String
    let html: String
    let remoteImages: Bool
    @Binding var height: CGFloat
    /// False from a load until the page has finished (the frame shows "rendering" meanwhile).
    @Binding var ready: Bool

    final class Coordinator: NSObject, WKNavigationDelegate {
        var loadedKey = ""
        var height: Binding<CGFloat>
        var ready: Binding<Bool>
        let id: String
        private var marks: FindMarks?
        private weak var find: ThreadFind?
        private var drawn = false, asked = 0
        /// The match lies below what the view shows until it has its full height.
        private var short = false
        init(id: String, height: Binding<CGFloat>, ready: Binding<Bool>) { self.id = id; self.height = height; self.ready = ready }

        /// The matches of the search on the page, marked and counted.
        func mark(_ m: FindMarks?, in view: WKWebView, again: Bool = false) {
            guard again || m != marks else { return }
            marks = m
            if let f = m?.find as? ThreadFind { find = f }
            guard drawn else { return }
            asked += 1
            let n = asked
            WebFind.mark(view, m) { [weak self, weak view] r in
                guard let self, let view, self.asked == n else { return }
                self.find?.web(self.id, m == nil ? nil : r.count)
                guard let m, let find = m.find as? ThreadFind, find.arrived < m.jump, let box = r.current else { return }
                self.short = box.maxY > view.bounds.height && view.bounds.height < 39_999
                if self.short { return }
                FindAnchor.bring(box, of: view, gliding: true)
                find.arrive(m.jump)
            }
        }

        func taller(_ view: WKWebView) {
            guard short else { return }
            short = false
            mark(marks, in: view, again: true)
        }

        func gone() {
            let (find, id) = (find, id)
            DispatchQueue.main.async { find?.web(id, nil) }
        }

        /// The page's own scripts are off; the app measures in its own script world. Measured again while late
        /// images and fonts settle.
        func measure(_ view: WKWebView) {
            for delay in [0.0, 0.4, 1.2, 3.0] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak view] in
                    guard let view, view.navigationDelegate === self else { return }
                    view.callAsyncJavaScript("return Math.max(document.body.scrollHeight, document.documentElement.scrollHeight)",
                                             arguments: [:], in: nil, in: .defaultClient) { result in
                        guard let self, case .success(let value) = result, let h = (value as? NSNumber)?.doubleValue else { return }
                        let height = min(40_000, max(120, CGFloat(h)))
                        if abs(height - self.height.wrappedValue) > 1 { self.height.wrappedValue = height }
                    }
                }
            }
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            AppLog.error("html", "macOS's web page process ended while it drew an email")
        }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            ready.wrappedValue = true
            drawn = true
            mark(marks, in: webView, again: true)
            measure(webView)
        }
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            if action.navigationType == .linkActivated, let url = action.request.url {
                NSWorkspace.shared.open(url)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(id: id, height: $height, ready: $ready) }

    func makeNSView(context: Context) -> HTMLWeb.View {
        let view = HTMLWeb.take()
        view.navigationDelegate = context.coordinator
        let coordinator = context.coordinator
        view.onResize = { [weak view] in if let view { coordinator.measure(view) } }
        view.onTaller = { [weak view] in if let view { coordinator.taller(view) } }
        return view
    }

    static func dismantleNSView(_ view: HTMLWeb.View, coordinator: Coordinator) {
        coordinator.gone()
        HTMLWeb.giveBack(view)
    }

    func updateNSView(_ view: HTMLWeb.View, context: Context) {
        context.coordinator.mark(marks, in: view)
        let key = "\(html.hashValue)-\(remoteImages)"
        guard context.coordinator.loadedKey != key else { return }
        context.coordinator.loadedKey = key
        let ready = $ready
        DispatchQueue.main.async { ready.wrappedValue = false }
        let page = HTMLWeb.page(html)
        let remote = remoteImages
        HTMLWeb.whenRulesReady {
            guard context.coordinator.loadedKey == key else { return }
            if !remote && !HTMLWeb.canBlock {
                view.loadHTMLString(HTMLWeb.page("<p>The HTML view is off: its remote-content blocker didn't load. Press h for the text view.</p>"), baseURL: nil)
                return
            }
            HTMLWeb.blockRemote(view, !remote)
            view.loadHTMLString(page, baseURL: nil)
        }
    }
}

/// Over the HTML frame until the page has drawn; after 2 s it says WebKit is slow and how to read the message now.
struct HTMLWaiting: View {
    let slow: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) { Spinner(); Text("rendering HTML").foregroundStyle(Theme.dim) }
            if slow {
                HStack(spacing: 8) {
                    Text("macOS WebKit is slow to answer ·").foregroundStyle(Theme.faint)
                    KeyHint("h", label: "formatted text")
                }
            }
        }
        .font(Theme.mono(12.5))
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.background)
    }
}

/// The plain-text body with its links clickable (MessageLinks): underlined, blue; a click opens the browser.
enum LinkedBody {
    static func attributed(_ text: String, html: String?) -> AttributedString {
        var out = AttributedString(text)
        for link in MessageLinks.find(in: text, html: html) {
            guard let r = Range(NSRange(location: link.location, length: link.length), in: text),
                  let lower = AttributedString.Index(r.lowerBound, within: out),
                  let upper = AttributedString.Index(r.upperBound, within: out) else { continue }
            out[lower..<upper].link = link.url
            out[lower..<upper].foregroundColor = Theme.blue
            out[lower..<upper].underlineStyle = .single
        }
        return out
    }
}

/// Scrolls a SwiftUI ScrollView from the keyboard (j/k in the full view, ⌃D/⌃U) through its AppKit scroll view.
@MainActor
final class ScrollDriver {
    weak var scrollView: NSScrollView?
    /// Behind the open message (`OpenMessageProbe`).
    weak var openMessage: NSView?

    /// Before the open message gets shorter (web page to text, whole to short, closed): from below its top, back to its
    /// top. The lazy rows draw nothing at a place that is gone.
    func toOpenMessage() {
        guard let sv = scrollView, let doc = sv.documentView, let v = openMessage, v.window != nil else { return }
        let top = v.convert(v.bounds, to: doc).minY - 8
        guard sv.contentView.bounds.minY > top else { return }
        sv.contentView.setBoundsOrigin(NSPoint(x: 0, y: max(0, top)))
        sv.reflectScrolledClipView(sv.contentView)
    }

    /// Positive scrolls down.
    func scroll(by points: CGFloat) {
        guard let sv = scrollView, let doc = sv.documentView else { return }
        let clip = sv.contentView
        let maxY = max(0, doc.frame.height - clip.bounds.height)
        var origin = clip.bounds.origin
        let delta = doc.isFlipped ? points : -points
        origin.y = min(max(0, origin.y + delta), maxY)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            clip.animator().setBoundsOrigin(origin)
        }
        sv.reflectScrolledClipView(clip)
    }

    func halfPage(down: Bool) {
        let h = scrollView?.contentView.bounds.height ?? 400
        scroll(by: (down ? 1 : -1) * h / 2)
    }
}

/// Placed inside a ScrollView's content; hands the enclosing NSScrollView to a ScrollDriver.
struct ScrollFinder: NSViewRepresentable {
    let driver: ScrollDriver

    final class Probe: NSView {
        var onWindow: ((NSScrollView?) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindow?(enclosingScrollView)
        }
    }

    func makeNSView(context: Context) -> Probe {
        let v = Probe()
        v.onWindow = { [weak driver] sv in if let sv { driver?.scrollView = sv } }
        return v
    }

    func updateNSView(_ nsView: Probe, context: Context) {
        if let sv = nsView.enclosingScrollView { driver.scrollView = sv }
    }
}

/// Behind the open message: tells the ScrollDriver where it is.
struct OpenMessageProbe: NSViewRepresentable {
    let driver: ScrollDriver

    /// Only on its way in: while one message closes and the next opens, both are there for a moment.
    final class Probe: NSView {
        weak var driver: ScrollDriver?
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if window != nil { driver?.openMessage = self } }
    }

    func makeNSView(context: Context) -> Probe { let v = Probe(); v.driver = driver; return v }
    func updateNSView(_ v: Probe, context: Context) {}
}

/// Under the thread header (DESIGN.md §26): the status of a tracked thread, the agent's summary (or the one being
/// written), and the thread's agent session. Labels line up with the participants line above.
struct ThreadBriefing: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController
    @ObservedObject var vm: ThreadViewModel
    @ObservedObject var find: ThreadFind

    private let labelWidth: CGFloat = 98

    var body: some View {
        let id = vm.threadId
        let tracked = vm.thread.map { mail.isTracked(labels: $0.labelIds) } ?? false
        VStack(alignment: .leading, spacing: 10) {
            if let g = model.groups.group(of: id) {
                line("◆ TOPIC") {
                    Text(g.title ?? "a topic of \(g.threadIds.count) threads").font(Theme.mono(13, .semibold)).foregroundStyle(Theme.blue)
                    Text("· \(g.threadIds.count) threads · its summary and session are the topic's").foregroundStyle(Theme.faint)
                    Spacer()
                }
            }
            line("STATUS") {
                if tracked, let st = model.tracking.state(id) {
                    StatusTagView(status: st.status)
                    TimelineView(.periodic(from: .now, by: 30)) { ctx in
                        Text(StatusStyle.detail(st, now: ctx.date))
                            .foregroundStyle(st.status == .followUp ? Theme.redSoft : Theme.dim)
                    }
                    Spacer()
                    KeyHint("t", label: st.setByHand || st.replyOwedSince != nil ? "status · a auto" : "status")
                    KeyHint("d", label: "defer")
                } else {
                    Text("not tracked").foregroundStyle(Theme.dimmer)
                    Text("· L tracks it and gives it a status").foregroundStyle(Theme.faint)
                    Spacer()
                }
            }
            summary(id)
            if let s = mail.sessions.session(for: id) { session(s) }
        }
        .font(Theme.mono(13))
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(Theme.panel)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
    }

    @ViewBuilder private func summary(_ id: String) -> some View {
        let phase = model.summaries.phase(id)
        let refusal = model.summaries.refusal(id, newestId: vm.messages.last?.id)
        if phase == .writing || phase == .queued {
            line("✦ SUMMARY") {
                WritingLine(queued: phase == .queued, compact: false)
                Spacer()
            }
        } else if let s = model.summaries.summary(id) {
            let stale = s.coversMessageId != vm.messages.last?.id
            VStack(alignment: .leading, spacing: 6) {
                line("✦ SUMMARY") {
                    Text(byline(s)).foregroundStyle(Theme.dimmer)
                    if stale { Text("· before the latest message").foregroundStyle(Theme.amberLight.opacity(0.8)) }
                    Spacer()
                    if refusal == nil { Text("again: ⇧S on the list").foregroundStyle(Theme.faint) }
                }
                MarkedText(s.full, find.marks(.topic))
                    .foregroundStyle(Theme.text).lineSpacing(5).textSelection(.enabled)
                    .frame(maxWidth: 980, alignment: .leading)
                    .padding(.leading, labelWidth)
            }
        } else if case .failed(let why) = phase {
            line("✦ SUMMARY") {
                Text("failed · \(why)").foregroundStyle(Theme.redSoft)
                Spacer()
                Text("retry: ⇧S on the list").foregroundStyle(Theme.faint)
            }
        } else {
            line("✦ SUMMARY") {
                Text("none yet").foregroundStyle(Theme.dimmer)
                Spacer()
                Text("⇧S on the list writes it · ⇧S here summarizes one message").foregroundStyle(Theme.faint)
            }
        }
    }

    private func byline(_ s: ThreadSummary) -> String {
        let agent = s.agent.flatMap(AgentSessionRecord.Agent.init).map(\.title)
        let modelName = s.agent.flatMap(AgentSessionRecord.Agent.init).flatMap { a in
            AgentCatalog.models(for: a).first { $0.id == s.model }?.label
        } ?? s.model
        return (["by " + (agent ?? "an agent"), modelName].compactMap { $0 } + [Format.full(s.createdAt)]).joined(separator: " · ")
    }

    private func sessions(_ s: AgentSessionRecord) -> String { mail.sessions.status(s) }

    private func session(_ s: AgentSessionRecord) -> some View {
        let live = mail.sessions.isLive(s)
        return line("SESSION") {
            Text("◆").foregroundStyle(Theme.amber)
            Text(SummarySettings.label(AgentChoice(agent: s.agent, model: s.model ?? "", effort: s.effort))).foregroundStyle(Theme.text)
            Text(live ? sessions(s) : "○ conversation kept · ⌘J goes on with it")
                .foregroundStyle(live ? Theme.green : Theme.faint)
            Spacer()
            KeyHint("⌘J", label: vm.showPane ? "keyboard in / out" : "open the pane")
            if vm.showPane { KeyHint("esc", label: "close pane") }
            KeyHint("⇧X", label: "delete")
        }
    }

    private func line<C: View>(_ label: String, @ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 10) {
            Text(label).font(Theme.mono(11.5, .semibold)).kerning(0.6)
                .foregroundStyle(label.hasPrefix("✦") ? Theme.amber : Theme.faint)
                .frame(width: labelWidth - 10, alignment: .leading)
            content()
        }
    }
}

/// The thread's agent session beside the messages (`⌘J`), like the setup agent's pane on the Login screen.
struct ThreadSessionPane: View {
    let session: AgentSessionRecord
    @ObservedObject var sessions: AgentSessions

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("AGENT SESSION").font(Theme.mono(12, .semibold)).foregroundStyle(Theme.amber)
                Text(sessions.status(session)).font(Theme.mono(12.5))
                    .foregroundStyle(sessions.isLive(session) ? Theme.green : Theme.faint)
                Spacer()
                KeyHint("⌘J", label: "keyboard").fixedSize()
            }
            .padding(.horizontal, 14).frame(height: 36)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
            AgentPane(session: session, sessions: sessions).id(session.id).padding(8)
        }
        .background(Theme.background)
        .onReceive(Timer.publish(every: 2, tolerance: 0.5, on: .main, in: .common).autoconnect()) { _ in
            sessions.refreshLiveSoon()
        }
    }
}

extension View {
    /// The text column (at most 900 points, the window's width when narrower) with a dashed line just past its
    /// right edge: where lines wrap.
    func wrapGuide() -> some View {
        frame(minWidth: 0, maxWidth: 900, alignment: .leading)
            .overlay(alignment: .topTrailing) {
                WrapGuideLine()
                    .stroke(Theme.faint.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    .frame(width: 1)
                    .frame(maxHeight: .infinity)
                    .offset(x: 14)
                    .allowsHitTesting(false)
            }
    }
}

/// A vertical line down the middle of its frame.
struct WrapGuideLine: Shape {
    func path(in rect: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: rect.midX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        }
    }
}
