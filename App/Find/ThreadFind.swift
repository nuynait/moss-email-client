import AppKit
import MossMailCore
import SwiftUI

/// The matches of an open email (DESIGN.md §47), top to bottom: the subject, the topic's summary, then every message's
/// sender, summary and text. Quoted text counts only where it says something the thread doesn't have elsewhere.
@MainActor
final class ThreadFind: ObservableObject, FindJumps {
    enum Part: Hashable, Sendable { case subject, topic, sender, summary, body }

    /// One match: the `nth` of its part. In a body the ones in the quoted text come after those in what was written.
    struct Place: Hashable, Sendable {
        let part: Part
        var message: String?
        let nth: Int
    }

    struct Found: Equatable {
        let finder: TextFinder
        var places: [Place] = []
        /// Matches in what was written, by message; the ones after them are in its quoted text.
        var written: [String: Int] = [:]
        /// Matches of a message beyond its sender: its summary and its text.
        var inside: [String: Int] = [:]
        /// Everything was read; until then a missing match means nothing.
        var ready = false
    }

    /// What the thread shows.
    struct Page: Sendable {
        struct Email: Sendable { let message: StoredMessage, sender: String, summary: String }
        let subject: String, topic: String
        let emails: [Email]
    }

    @Published private(set) var found: Found?
    /// The match the person is at.
    @Published private(set) var current: Int?
    /// Goes up with every jump; the view with the current match scrolls to itself once for each.
    @Published private(set) var jump = 0
    private(set) var arrived = 0
    var jumping: Bool { arrived < jump }
    var place: Place? { current.flatMap { c in found.flatMap { $0.places.indices.contains(c) ? $0.places[c] : nil } } }

    private unowned let vm: ThreadViewModel
    private var task: Task<Void, Never>?
    private var texts: [String: ThreadMatches.Parts] = [:]
    private var last: (finder: TextFinder, page: Page, matches: [ThreadMatches.Found])?
    /// Messages shown as a web page: the page counts its own matches.
    private var pages: [String: Int] = [:]
    /// Go to a match as soon as they are known: the first of all, or the first from where the person is.
    private enum Going { case top, here }
    private var going: Going?

    init(_ vm: ThreadViewModel) { self.vm = vm }

    // MARK: looking

    func clear() {
        task?.cancel()
        task = nil
        last = nil
        going = nil
        if found != nil { found = nil }
        if current != nil { current = nil }
    }

    /// `go`: the first match is gone to, as when the email was opened from a list with a search. `keep`: the match the
    /// person is at stays; beside a list there is none.
    func look(for finder: TextFinder, in page: Page, go: Bool = false, keep: Bool = true) {
        task?.cancel()
        if found?.finder != finder {
            // Marked at once; the count of the last words stays for the moment the new one takes.
            found = Found(finder: finder, places: found?.places ?? [], written: found?.written ?? [:], inside: found?.inside ?? [:])
            if current != nil { current = nil }
        }
        if !keep, current != nil { current = nil }
        if go, current == nil { going = .top }
        let known = texts
        task = Task.detached(priority: .userInitiated) { [weak self] in
            var texts = known, docs: [(String, RichDocument)] = []
            // The newest message first: it is the one on screen.
            for e in page.emails.reversed() where texts[e.message.id] == nil {
                if Task.isCancelled { return }
                let (t, doc) = Self.read(e.message)
                texts[e.message.id] = t
                if let doc { docs.append((e.message.id, doc)) }
            }
            let matches = ThreadMatches.find(finder, in: page.emails.map { texts[$0.message.id] ?? ThreadMatches.Parts(visible: []) })
            if Task.isCancelled { return }
            let (read, parsed) = (texts, docs)
            await MainActor.run { [weak self] in
                guard let self else { return }
                for (id, d) in parsed { RichCache.put(id, d) }
                self.texts = read
                guard !Task.isCancelled, self.found?.finder == finder else { return }
                self.last = (finder, page, matches)
                self.build()
                let going = self.going
                self.going = nil
                if let going, self.current == nil { self.go(going == .top ? 0 : self.first) }
            }
        }
    }

    /// The texts of a message as both looks draw them: what was written, and the quoted history behind it.
    nonisolated private static func read(_ m: StoredMessage) -> (ThreadMatches.Parts, RichDocument?) {
        let doc = m.htmlBody.map(RichText.parse)
        if let doc, !doc.blocks.isEmpty {
            let written = doc.visibleBlocks
            let quoted = doc.quoteStart.map { Array(doc.blocks[$0...]) } ?? []
            if !written.isEmpty { return (.init(visible: RichDocument.texts(written[...]), quoted: RichDocument.texts(quoted[...])), doc) }
            return (.init(visible: [shortText(m)], quoted: RichDocument.texts(doc.blocks[...])), doc)
        }
        let short = shortText(m), full = OpenMessage.fullBody(m)
        return (.init(visible: [short], quoted: full.hasPrefix(short) && full.count > short.count ? [String(full.dropFirst(short.count))] : []), doc)
    }

    /// What the short view shows of a message without formatting.
    nonisolated static func shortText(_ m: StoredMessage) -> String {
        let v = QuoteSplitter.split(m.plainBody).visible
        return v.isEmpty ? m.snippet : v
    }

    /// A message shown as a web page found this many matches in it. nil: it is text again.
    func web(_ id: String, _ count: Int?) {
        guard pages[id] != count else { return }
        let switched = (pages[id] == nil) != (count == nil)
        pages[id] = count
        guard last != nil else { return }
        build()
        // The other view is drawn from its top: the match the person is at comes into view again.
        if switched, let f = found, let c = current, f.places.indices.contains(c), f.places[c].part == .body, f.places[c].message == id { jump += 1 }
    }

    private func build() {
        guard let (finder, page, matches) = last else { return }
        var f = Found(finder: finder, ready: true)
        func add(_ part: Part, _ message: String?, _ n: Int) { for k in 0..<n { f.places.append(Place(part: part, message: message, nth: k)) } }
        add(.subject, nil, finder.count(in: page.subject))
        add(.topic, nil, finder.count(in: page.topic))
        for (e, m) in zip(page.emails, matches) {
            let id = e.message.id, summary = finder.count(in: e.summary)
            add(.sender, id, finder.count(in: e.sender))
            add(.summary, id, summary)
            f.written[id] = m.visible
            if let n = pages[id] {
                add(.body, id, n)
                if n + summary > 0 { f.inside[id] = n + summary }
                continue
            }
            add(.body, id, m.visible)
            for k in m.quoted { f.places.append(Place(part: .body, message: id, nth: m.visible + k)) }
            if m.visible + m.quoted.count + summary > 0 { f.inside[id] = m.visible + m.quoted.count + summary }
        }
        // The person stays at the same match; when it is gone, at the first one of its message.
        let at = current.flatMap { c in found.flatMap { $0.places.indices.contains(c) ? $0.places[c] : nil } }
        let now = at.flatMap { p in f.places.firstIndex(of: p) ?? f.places.firstIndex { $0.message == p.message && $0.part == p.part } }
        if found != f { found = f }
        if current != now { current = now }
    }

    // MARK: going

    /// Where a search begins: at the top, or where the person has scrolled to.
    private var first: Int {
        guard let f = found, let open = vm.openMessage?.id, let clip = vm.scroller.scrollView?.contentView, clip.bounds.minY > 120 else { return 0 }
        return f.places.firstIndex { $0.message == open } ?? 0
    }

    /// `↩`: to the first match, now or as soon as it is known. `none`: there isn't any.
    func start(none: @escaping () -> Void) {
        guard let f = found, f.ready else { going = .here; return }
        guard !f.places.isEmpty else { none(); return }
        if current == nil { go(first) }
    }

    func step(_ by: Int) {
        guard let n = found?.places.count, n > 0 else { return }
        go(current.map { ($0 + by + n) % n } ?? (by > 0 ? first : n - 1))
    }

    private func go(_ i: Int) {
        guard let f = found, f.places.indices.contains(i) else { return }
        // At once: a message that springs open would move under the scrolling.
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) {
            jump += 1
            current = i
            open(f.places[i], f)
        }
    }

    private func open(_ p: Place, _ f: Found) {
        guard let id = p.message, let i = vm.messages.firstIndex(where: { $0.id == id }) else { return }
        if vm.selected != i { vm.selected = i }
        guard p.part != .sender else { return }
        if vm.open != i { vm.openSelected() }
        guard p.part == .body, pages[id] == nil else { return }
        if p.nth >= f.written[id] ?? 0, !vm.full { vm.showHTML = false; vm.full = true }
    }

    func arrive(_ j: Int) { arrived = max(arrived, j) }

    // MARK: marks

    /// The marks of one part. nil: no search.
    func marks(_ part: Part, _ message: String? = nil) -> FindMarks? {
        guard let f = found else { return nil }
        let p = current.flatMap { f.places.indices.contains($0) ? f.places[$0] : nil }
        return FindMarks(finder: f.finder, current: p.flatMap { $0.part == part && $0.message == message ? $0.nth : nil }, jump: jump, find: self)
    }

    /// The marks of a message's quoted text.
    func quotedMarks(_ message: String) -> FindMarks? { marks(.body, message)?.after(found?.written[message] ?? 0) }

    /// "3 matches" beside a closed message, for what its line doesn't show.
    func hidden(_ message: String, line: String) -> Int {
        guard let f = found, let n = f.inside[message], n > f.finder.count(in: line) else { return 0 }
        return n
    }
}

/// Where marks come from. It is told when the match that was gone to is on screen.
@MainActor protocol FindJumps: AnyObject { func arrive(_ jump: Int) }

/// How one text is marked: every match pale, the one the person is at in the strong colour, which is scrolled to.
struct FindMarks: Equatable {
    let finder: TextFinder
    /// The number of the current match in this text. nil: it is somewhere else.
    var current: Int?
    var jump = 0
    weak var find: (any FindJumps)?
    /// On a white page, whatever the look.
    var onPaper = false

    static func == (a: FindMarks, b: FindMarks) -> Bool {
        a.current == b.current && a.jump == b.jump && a.finder == b.finder && a.find === b.find && a.onPaper == b.onPaper
    }

    /// The marks of the text that comes after `n` matches.
    func after(_ n: Int) -> FindMarks {
        var m = self
        m.current = current.flatMap { $0 >= n ? $0 - n : nil }
        return m
    }

    /// The marks of each part of a text that is drawn in `parts` parts.
    func split(_ parts: Int, _ texts: (Int) -> [String]) -> [FindMarks] {
        guard current != nil else { return Array(repeating: self, count: parts) }
        var n = 0
        return (0..<parts).map { i in
            var m = after(n)
            guard m.current != nil else { return m }
            let count = texts(i).reduce(0) { $0 + finder.count(in: $1) }
            if let c = m.current, c >= count { m.current = nil }
            n += count
            return m
        }
    }
}

private struct FindMarksKey: EnvironmentKey { static let defaultValue: FindMarks? = nil }

extension EnvironmentValues {
    /// The search in the text drawn here.
    var findMarks: FindMarks? {
        get { self[FindMarksKey.self] }
        set { self[FindMarksKey.self] = newValue }
    }
}

// MARK: a marked text

/// A text of several lines and where each begins and ends (UTF-8). The find looks in the lines, not in list markers.
struct FlowText: Equatable {
    var text = AttributedString()
    var lines: [Range<Int>] = []
    private var at = 0

    init() {}
    /// One text, looked through as a whole.
    init(_ t: AttributedString) { text = t }

    /// `find`: a line's text. false: a marker or the space between lines.
    mutating func add(_ t: AttributedString, find: Bool) {
        let n = String(t.characters).utf8.count
        if find, n > 0 { lines.append(at..<(at + n)) }
        at += n
        text += t
    }

    /// No blank lines at the end.
    mutating func trim() {
        while text.characters.last == "\n" { text.characters.removeLast() }
    }

    var isEmpty: Bool { text.characters.isEmpty }

    /// The lines' texts, as they are counted.
    var strings: [String] {
        let s = String(text.characters), all = s.utf8
        guard !lines.isEmpty else { return [s] }
        return lines.map { r in
            String(s[all.index(all.startIndex, offsetBy: r.lowerBound)..<all.index(all.startIndex, offsetBy: min(r.upperBound, all.count))])
        }
    }
}

/// The current match in a text, for its place on screen.
private enum FindHit: AttributedStringKey {
    typealias Value = Bool
    static let name = "mossmail.find"
}
private struct FindHitMark: TextAttribute {}

extension FindMarks {
    /// The text with its matches marked. The last ones are kept: a body is drawn again with every change in the window.
    @MainActor func mark(_ flow: FlowText) -> Marked {
        let colors = onPaper ? FindColors.paper : FindColors.now, look = onPaper ? 2 : AccountHub.shared.look.isMail ? 1 : 0
        if let k = Self.kept.last(where: { $0.finder == finder && $0.current == current && $0.look == look && $0.flow == flow }) { return k.out }
        var out = flow.text
        var s = String(flow.text.characters), n = 0
        let whole = 0..<s.utf8.count
        let found = s.withUTF8 { b in
            (flow.lines.isEmpty ? [whole] : flow.lines).flatMap { line -> [Range<Int>] in
                let line = line.clamped(to: whole)
                return finder.ranges(in: UnsafeBufferPointer(rebasing: b[line])).map { ($0.lowerBound + line.lowerBound)..<($0.upperBound + line.lowerBound) }
            }
        }
        var at = s.utf8.startIndex, offset = 0, here = false
        for r in found {
            let lower = s.utf8.index(at, offsetBy: r.lowerBound - offset), upper = s.utf8.index(lower, offsetBy: r.count)
            (at, offset) = (upper, r.upperBound)
            defer { n += 1 }
            guard let from = AttributedString.Index(lower, within: out), let to = AttributedString.Index(upper, within: out) else { continue }
            let now = n == current
            out[from..<to].backgroundColor = now ? colors.current : colors.mark
            out[from..<to].foregroundColor = now ? colors.currentText : colors.text
            if now { out[from..<to][FindHit.self] = true; here = true }
        }
        let marked = Marked(text: out, hasCurrent: here)
        Self.kept.append((finder, current, look, flow, marked))
        if Self.kept.count > 64 { Self.kept.removeFirst() }
        return marked
    }
    struct Marked { let text: AttributedString, hasCurrent: Bool }
    @MainActor private static var kept: [(finder: TextFinder, current: Int?, look: Int, flow: FlowText, out: Marked)] = []
}

extension Text {
    /// A marked text whose current match knows its place.
    init(found a: AttributedString) {
        guard let r = a.runs.first(where: { $0[FindHit.self] == true })?.range else { self.init(a); return }
        // A match over bold and plain text is several runs: up to the last of them.
        var end = r.upperBound
        for run in a[end...].runs { if run[FindHit.self] == true { end = run.range.upperBound } else { break } }
        self = Text(AttributedString(a[..<r.lowerBound])) + Text(AttributedString(a[r.lowerBound..<end])).customAttribute(FindHitMark())
            + Text(AttributedString(a[end...]))
    }
}

/// A text with the search's matches marked. Without a search it is a plain text.
struct MarkedText: View {
    let flow: FlowText
    let marks: FindMarks?

    init(_ flow: FlowText, _ marks: FindMarks?) { self.flow = flow; self.marks = marks }
    init(_ text: String, _ marks: FindMarks?) { self.init(FlowText(AttributedString(text)), marks) }
    init(_ text: AttributedString, _ marks: FindMarks?) { self.init(FlowText(text), marks) }

    var body: some View {
        if let marks {
            let m = marks.mark(flow)
            Text(found: m.text).findAnchor(m.hasCurrent ? marks : nil)
        } else { Text(flow.text) }
    }
}

extension View {
    /// Scrolls to the current match when it is in this text.
    @ViewBuilder func findAnchor(_ marks: FindMarks?) -> some View {
        if let marks {
            overlayPreferenceValue(Text.LayoutKey.self) { layouts in
                GeometryReader { geo in
                    let r = Self.hit(layouts, geo) ?? CGRect(origin: .zero, size: geo.size)
                    FindAnchor(marks: marks).frame(width: max(1, r.width), height: max(1, r.height)).offset(x: r.minX, y: r.minY)
                }
                .allowsHitTesting(false)
            }
        } else { self }
    }

    private static func hit(_ layouts: Text.LayoutKey.Value, _ geo: GeometryProxy) -> CGRect? {
        for l in layouts {
            for line in l.layout {
                for run in line where run[FindHitMark.self] != nil {
                    let o = geo[l.origin]
                    return run.typographicBounds.rect.offsetBy(dx: o.x, dy: o.y)
                }
            }
        }
        return nil
    }
}

/// Stands where the current match is and brings it into view, once for every jump.
struct FindAnchor: NSViewRepresentable {
    let marks: FindMarks

    final class Spot: NSView {
        weak var find: (any FindJumps)?
        var jump = 0
        private var done = 0
        private var until = Date.distantPast
        private var wanted: CGFloat?

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        #if DEBUG
        /// The step tests ask whether the match can be seen.
        static weak var last: Spot?
        static var `where`: String {
            guard let v = last, v.window != nil, let sv = v.outermost else { return "no spot" }
            let r = v.convert(v.bounds, to: sv)
            return "match at \(Int(r.minY))+\(Int(r.height)) of \(Int(sv.bounds.height))"
        }
        private var outermost: NSScrollView? {
            var sv = enclosingScrollView
            while let up = sv?.superview?.enclosingScrollView { sv = up }
            return sv
        }
        #endif

        /// After this layout, and again while the messages above settle.
        func bring() {
            guard let find, jump > done, window != nil else { return }
            done = jump
            #if DEBUG
            Self.last = self
            #endif
            until = Date().addingTimeInterval(0.5)
            let j = jump
            DispatchQueue.main.async { [weak self] in
                self?.reveal(moving: true)
                find.arrive(j)
            }
            for t in [0.06, 0.15, 0.3, 0.48] {
                DispatchQueue.main.asyncAfter(deadline: .now() + t) { [weak self] in if let self, self.jump == j, self.until > Date() { self.reveal(moving: false) } }
            }
        }

        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); bring() }

        private func reveal(moving: Bool) { if window != nil { FindAnchor.bring(bounds, of: self, gliding: moving) } }
    }

    /// In view already: nothing moves. Otherwise the match goes to a third of the height, with what is around it.
    static func bring(_ rect: CGRect, of view: NSView, gliding: Bool) {
        var next = view.enclosingScrollView
        while let sv = next, let doc = sv.documentView {
            let clip = sv.contentView, r = view.convert(rect, to: doc), seen = clip.bounds
            var to = seen.origin
            if doc.frame.height > seen.height + 1 {
                // The panel lies over the top.
                if r.minY < seen.minY + min(112, seen.height / 4) || r.maxY > seen.maxY - min(60, seen.height / 5) {
                    to.y = min(max(0, r.midY - seen.height * 0.34), doc.frame.height - seen.height)
                }
            }
            if doc.frame.width > seen.width + 1, r.minX < seen.minX + 20 || r.maxX > seen.maxX - 20 {
                to.x = min(max(0, r.midX - seen.width / 2), doc.frame.width - seen.width)
            }
            if abs(to.y - seen.minY) > 1 || abs(to.x - seen.minX) > 1 {
                // Near: it glides, so the eye keeps its place. Far: at once.
                if gliding, abs(to.y - seen.minY) < seen.height * 1.5 {
                    NSAnimationContext.runAnimationGroup { c in
                        c.duration = 0.14
                        c.timingFunction = CAMediaTimingFunction(name: .easeOut)
                        clip.animator().setBoundsOrigin(to)
                    }
                } else { clip.setBoundsOrigin(to) }
                sv.reflectScrolledClipView(clip)
            }
            next = sv.superview?.enclosingScrollView
        }
    }

    func makeNSView(context: Context) -> Spot { let v = Spot(); set(v); return v }
    func updateNSView(_ v: Spot, context: Context) { set(v); v.bring() }

    private func set(_ v: Spot) {
        v.find = marks.find
        v.jump = marks.jump
    }
}
