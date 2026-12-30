import AppKit
import Combine
import MossMailCore
import SwiftUI

// The guide (DESIGN.md §43.6): `Guide/guide.md`, the same file GitHub shows, drawn in its own window. The Help menu
// opens it, and every setup page opens it at its own part (`h`).

// MARK: the document

struct GuideDoc {
    struct Chapter: Identifiable {
        let id: String
        let title: String
        var blocks: [Block] = []
        var parts: [(id: String, title: String)] {
            blocks.compactMap { if case .heading(let id, let t) = $0.kind { return (id, t) } else { return nil } }
        }
    }

    struct Block: Identifiable {
        enum Kind {
            case heading(id: String, String)
            case text(AttributedString)
            case note(AttributedString)
            case list([(mark: String, text: AttributedString)])
            case table([[AttributedString]])
            case picture(NSImage, String)
            /// A license text, as it is.
            case plain(String)
        }
        let id: Int
        let kind: Kind
    }

    var chapters: [Chapter] = []

    @MainActor static var shared = file("guide.md")

    static func file(_ name: String, before: String = "") -> GuideDoc {
        guard let dir = Bundle.main.resourceURL?.appendingPathComponent("Guide"),
              let text = try? String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8) else { return GuideDoc() }
        return GuideDoc(markdown: before + text, folder: dir)
    }

    init() {}

    /// The part of Markdown the guide uses: headings, paragraphs, lists, tables, notes (`>`) and pictures.
    init(markdown: String, folder: URL) {
        var count = 0
        func add(_ kind: Block.Kind) {
            guard !chapters.isEmpty else { return }
            count += 1
            chapters[chapters.count - 1].blocks.append(Block(id: count, kind: kind))
        }
        let lines = markdown.components(separatedBy: "\n")
        var i = 0
        while i < lines.count {
            let line = lines[i].trimmingCharacters(in: .whitespaces)
            i += 1
            if line.isEmpty { continue }
            if line.hasPrefix("### ") {
                let t = String(line.dropFirst(4))
                add(.heading(id: Self.slug(t), t))
            } else if line.hasPrefix("## ") {
                let t = String(line.dropFirst(3))
                chapters.append(Chapter(id: Self.slug(t), title: t))
            } else if line.hasPrefix("# ") {
                continue
            } else if line.hasPrefix("!["), let alt = line.firstIndex(of: "]"), let open = line.range(of: "]("), line.hasSuffix(")") {
                let path = String(line[open.upperBound..<line.index(before: line.endIndex)])
                if let image = NSImage(contentsOf: folder.appendingPathComponent(path)) {
                    add(.picture(image, String(line[line.index(line.startIndex, offsetBy: 2)..<alt])))
                }
            } else if line.hasPrefix("> ") {
                add(.note(Self.inline(String(line.dropFirst(2)))))
            } else if line.hasPrefix("|") {
                var rows = [line]
                while i < lines.count, lines[i].hasPrefix("|") { rows.append(lines[i]); i += 1 }
                add(.table(rows.enumerated().filter { $0.offset != 1 }.map { _, r in
                    r.trimmingCharacters(in: CharacterSet(charactersIn: "| ")).components(separatedBy: " | ").map(Self.inline)
                }))
            } else if let first = Self.listItem(line) {
                var items = [first]
                while i < lines.count, let next = Self.listItem(lines[i].trimmingCharacters(in: .whitespaces)) { items.append(next); i += 1 }
                add(.list(items.map { ($0.0, Self.inline($0.1)) }))
            } else {
                add(.text(Self.inline(line)))
            }
        }
    }

    private static func listItem(_ line: String) -> (String, String)? {
        if line.hasPrefix("- ") { return ("•", String(line.dropFirst(2))) }
        if let dot = line.range(of: ". "), let n = Int(line[..<dot.lowerBound]) { return ("\(n)", String(line[dot.upperBound...])) }
        return nil
    }

    /// `Set up` → `set-up`, as GitHub names its headings.
    static func slug(_ title: String) -> String {
        String(title.lowercased().map { $0 == " " ? "-" : $0 }.filter { $0.isLetter || $0.isNumber || $0 == "-" })
    }

    /// Bold, italic, links; `code` in a monospaced font (keys and commands).
    private static func inline(_ s: String) -> AttributedString {
        var a = (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
        for run in a.runs where run.inlinePresentationIntent?.contains(.code) == true {
            a[run.range].font = MS.mono(12)
            a[run.range].backgroundColor = MS.code
        }
        return a
    }

    /// The chapter and part an id names (a chapter's own id, or a part's).
    func find(_ id: String) -> (chapter: Int, part: String?)? {
        if let c = chapters.firstIndex(where: { $0.id == id }) { return (c, nil) }
        if let c = chapters.firstIndex(where: { $0.parts.contains { $0.id == id } }) { return (c, id) }
        return nil
    }
}

// MARK: the window

@MainActor
final class GuideWindow: NSObject, NSWindowDelegate, ObservableObject {
    /// The guide, and the licenses, which use the same window.
    private static var open: [String: GuideWindow] = [:]
    let title: String
    let doc: GuideDoc

    @Published var chapter = 0
    /// The part to scroll to, and a tick so that the same part scrolls again.
    @Published private(set) var part: String?
    @Published private(set) var tick = 0
    /// How far a key scrolls, in screenfuls.
    let scroll = PassthroughSubject<CGFloat, Never>()

    let window: GuideNSWindow
    private var bag = Set<AnyCancellable>()

    /// Opens the guide, at a chapter or part when named ("agent-tools").
    static func open(_ model: AppModel, _ id: String? = nil) {
        show(model, title: "Guide", doc: .shared, id)
    }

    /// The changes of every version, newest first; the release takes an update's notes from the same file.
    static func openWhatsNew(_ model: AppModel) {
        // A version that waits comes first, with the notes from its feed.
        let next = Updates.shared.notes.map { "## \($0.version)\n\n> Not installed yet.\n\n\($0.text)\n\n" } ?? ""
        show(model, title: "What's New", doc: .file("whats-new.md", before: next))
    }

    static func openLicenses(_ model: AppModel) {
        show(model, title: "Licenses", doc: .licenses())
    }

    private static func show(_ model: AppModel, title: String, doc: GuideDoc, _ id: String? = nil) {
        let g = open[title] ?? GuideWindow(model, title: title, doc: doc)
        open[title] = g
        if let id, let at = g.doc.find(id) { g.go(at.chapter, at.part) }
        if model.mail.previewOnly { g.window.orderBack(nil); return }
        if g.window.isMiniaturized { g.window.deminiaturize(nil) }
        g.window.makeKeyAndOrderFront(nil)
    }

    private init(_ model: AppModel, title: String, doc: GuideDoc) {
        self.title = title
        self.doc = doc
        window = GuideNSWindow(contentRect: NSRect(x: 0, y: 0, width: 940, height: 720),
                               styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        super.init()
        window.identifier = NSUserInterfaceItemIdentifier("guide")
        window.title = "MOSS Mail \(title)"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.backgroundColor = .dynamic(0xFFFFFF, 0x191919)
        window.minSize = NSSize(width: 720, height: 440)
        window.delegate = self
        window.key = { [weak self] e in self?.key(e) ?? false }
        window.contentView = NSHostingView(rootView: GuideView(guide: self, doc: doc))
        if model.mail.previewOnly {
            window.alphaValue = 0
            window.ignoresMouseEvents = true
        } else {
            window.center()
            window.setFrameAutosaveName("MossMail\(title)")
        }
        apply(model.look)
        model.look.objectWillChange.sink { [weak self, weak model] _ in
            DispatchQueue.main.async { if let model { self?.apply(model.look) } }
        }.store(in: &bag)
    }

    private func apply(_ look: LookPrefs) {
        window.appearance = look.look == .terminal ? NSAppearance(named: .darkAqua) : look.appearance.nsAppearance
    }

    func go(_ chapter: Int, _ part: String? = nil) {
        guard doc.chapters.indices.contains(chapter) else { return }
        self.chapter = chapter
        self.part = part
        tick += 1
    }

    private func key(_ e: NSEvent) -> Bool {
        switch e.keyCode {
        case 53: window.performClose(nil); return true
        case 125: scroll.send(0.15); return true
        case 126: scroll.send(-0.15); return true
        case 123: go(chapter - 1); return true
        case 124: go(chapter + 1); return true
        case 49: scroll.send(e.modifierFlags.contains(.shift) ? -0.85 : 0.85); return true
        default: break
        }
        switch e.characters {
        case "j": scroll.send(0.15)
        case "k": scroll.send(-0.15)
        case "]": go(chapter + 1)
        case "[": go(chapter - 1)
        default:
            guard let c = e.characters, let n = Int(c), n >= 1 else { return false }
            go(n - 1)
        }
        return true
    }

    func windowWillClose(_ notification: Notification) {
        window.contentView = nil
        Self.open[title] = nil
    }
}

final class GuideNSWindow: NSWindow {
    var key: ((NSEvent) -> Bool)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.modifierFlags.intersection([.command, .option, .control]).isEmpty, key?(event) == true { return }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command, event.charactersIgnoringModifiers == "w" {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

// MARK: the view

private struct GuideView: View {
    @ObservedObject var guide: GuideWindow
    let doc: GuideDoc

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(MS.line).frame(width: 1)
            if doc.chapters.indices.contains(guide.chapter) {
                GuideChapterView(guide: guide, chapter: doc.chapters[guide.chapter]).id(guide.chapter).transition(.opacity)
            } else {
                Text("The guide is missing from this copy of the app.").foregroundStyle(MS.muted).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .font(MS.body).foregroundStyle(MS.ink).background(MS.bg)
        .ignoresSafeArea()
        .animation(MS.quick, value: guide.chapter)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 9) {
                Image(systemName: guide.title == "Guide" ? "book" : (guide.title == "Licenses" ? "text.page" : "sparkles")).font(MS.font(14, .semibold)).foregroundStyle(MS.accent)
                Text(guide.title).font(MS.font(15, .bold))
            }
            .padding(.horizontal, 10).padding(.top, 50).padding(.bottom, 10)
            ForEach(Array(doc.chapters.enumerated()), id: \.element.id) { i, c in
                GuideSideRow(title: c.title, number: i + 1, on: i == guide.chapter) { guide.go(i) }
                if i == guide.chapter, !c.parts.isEmpty {
                    ForEach(c.parts, id: \.id) { p in
                        GuideSideRow(title: p.title, number: nil, on: false) { guide.go(i, p.id) }
                    }
                }
            }
            Spacer()
            HStack(spacing: 6) { Kbd("j"); Kbd("k"); Text("scroll"); Kbd("["); Kbd("]"); Text("chapter") }.fixedSize()
                .font(MS.small).foregroundStyle(MS.muted).padding(.horizontal, 10).padding(.bottom, 14)
        }
        .padding(.horizontal, 10)
        .frame(width: 216)
        .background(MS.listBg)
    }
}

private struct GuideSideRow: View {
    let title: String
    let number: Int?
    let on: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title).font(number == nil ? MS.small : MS.font(13, on ? .semibold : .medium))
                    .foregroundStyle(on ? MS.accent : (number == nil ? MS.muted : MS.ink2)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.leading, number == nil ? 24 : 10).padding(.trailing, 8)
            .frame(height: number == nil ? 23 : 29)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(on ? MS.selBg : (hovering ? MS.hover : .clear)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(number.map { "\(title) (\($0))" } ?? title)
    }
}

private struct GuideChapterView: View {
    @ObservedObject var guide: GuideWindow
    let chapter: GuideDoc.Chapter
    @State private var position = ScrollPosition(edge: .top)
    @State private var offset: CGFloat = 0
    @State private var page: CGFloat = 600
    @State private var most: CGFloat = 0

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(chapter.title).font(MS.font(26, .bold)).kerning(-0.3).padding(.bottom, 2)
                    ForEach(chapter.blocks) { block($0) }
                }
                .frame(maxWidth: 640, alignment: .leading)
                .padding(.horizontal, 44).padding(.top, 50).padding(.bottom, 60)
                .frame(maxWidth: .infinity)
                .textSelection(.enabled)
            }
            .scrollPosition($position)
            .onScrollGeometryChange(for: [CGFloat].self) { g in
                [g.contentOffset.y, g.containerSize.height, max(0, g.contentSize.height - g.containerSize.height)]
            } action: { _, v in offset = v[0]; page = v[1]; most = v[2] }
            .onReceive(guide.scroll) { by in
                withAnimation(.easeOut(duration: 0.16)) { position.scrollTo(y: min(most, max(0, offset + by * page))) }
            }
            .onChange(of: guide.tick, initial: true) { _, _ in
                guard let p = guide.part else { return }
                // After the first layout, so the part has its place.
                DispatchQueue.main.async { proxy.scrollTo(p, anchor: UnitPoint(x: 0, y: 0.06)) }
            }
        }
    }

    @ViewBuilder private func block(_ b: GuideDoc.Block) -> some View {
        switch b.kind {
        case .heading(let id, let t):
            Text(t).font(MS.font(18, .bold)).padding(.top, 18).id(id)
        case .text(let a):
            Text(a).lineSpacing(4).foregroundStyle(MS.ink2).fixedSize(horizontal: false, vertical: true)
        case .note(let a):
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "lightbulb").foregroundStyle(MS.accent)
                Text(a).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 14).padding(.vertical, 11).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(MS.selBg.opacity(0.7)))
        case .list(let items):
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, it in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        if it.mark == "•" {
                            Circle().fill(MS.accent.opacity(0.7)).frame(width: 5, height: 5).offset(y: -2.5).frame(width: 18)
                        } else {
                            Text(it.mark).font(MS.font(11, .bold)).foregroundStyle(MS.accent).frame(width: 18, height: 18)
                                .background(Circle().fill(MS.selBg))
                        }
                        Text(it.text).lineSpacing(4).foregroundStyle(MS.ink2).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        case .table(let rows):
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { i, cells in
                    HStack(alignment: .firstTextBaseline, spacing: 14) {
                        ForEach(Array(cells.enumerated()), id: \.offset) { c, cell in
                            Text(cell).font(i == 0 ? MS.font(12, .semibold) : MS.body).foregroundStyle(i == 0 ? MS.muted : MS.ink2)
                                .frame(width: c == 0 ? 110 : nil, alignment: .leading)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .overlay(alignment: .bottom) { if i < rows.count - 1 { Rectangle().fill(MS.line).frame(height: 1) } }
                }
            }
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(MS.card))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(MS.line, lineWidth: 1))
        case .plain(let text):
            Text(text).font(MS.mono(11)).lineSpacing(2).foregroundStyle(MS.ink3).fixedSize(horizontal: false, vertical: true)
        case .picture(let image, let alt):
            Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(MS.line2, lineWidth: 1))
                .shadow(color: MS.shadow.opacity(0.14), radius: 10, y: 4)
                .accessibilityLabel(alt).padding(.vertical, 6)
        }
    }
}
