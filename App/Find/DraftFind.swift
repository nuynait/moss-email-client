import AppKit
import MossMailCore

/// The matches in a draft's text (DESIGN.md §47). They are marked in the text view itself, over its styles, so the draft
/// can be written in while they show; every key typed marks them again.
@MainActor
final class DraftFind: ObservableObject {
    @Published private(set) var count = 0
    /// The match the person is at.
    @Published private(set) var current: Int?
    private(set) weak var text: NSTextView?
    private var finder: TextFinder?
    private var ranges: [NSRange] = []
    private var length = 0
    /// Go to the first match as soon as the text is on screen: the draft was opened from a list with a search.
    private var going = false
    /// A match was gone to since the text last had the cursor.
    private var went = false

    /// The draft's text view, new with every time its page comes up.
    func attach(_ t: NSTextView) {
        text = t
        ranges = []
        if finder != nil { mark() }
    }

    // MARK: looking

    func look(for f: TextFinder, go: Bool = false) {
        guard f != finder else { return }
        if current != nil { current = nil }
        going = go && finder == nil
        finder = f
        mark()
        goWhenThere()
    }

    func clear() {
        guard finder != nil else { return }
        finder = nil
        going = false
        went = false
        if current != nil { current = nil }
        mark()
    }

    /// The text was changed, by typing or from outside. The person stays at the match they were at.
    func changed() {
        guard finder != nil, let text else { return }
        let moved = (text.string as NSString).length - length
        var at = current.map { ranges[$0].location }
        if let a = at, a + moved >= text.selectedRange().location { at = a + moved }
        mark(near: at)
    }

    private func mark(near at: Int? = nil) {
        guard let text, let layout = text.layoutManager else { return }
        var s = text.string
        s.makeContiguousUTF8()
        length = s.utf16.count
        let whole = NSRange(location: 0, length: length)
        if !ranges.isEmpty || finder != nil {
            layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: whole)
            layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: whole)
        }
        ranges = finder?.ranges(in: s).map { NSRange($0, in: s) } ?? []
        let now = at.flatMap { a in ranges.indices.min { abs(ranges[$0].location - a) < abs(ranges[$1].location - a) } }
        for i in ranges.indices { paint(i, now: i == now) }
        if count != ranges.count { count = ranges.count }
        if current != now { current = now }
    }

    private func paint(_ i: Int, now: Bool) {
        guard ranges.indices.contains(i), let layout = text?.layoutManager else { return }
        let c = FindColors.now
        layout.addTemporaryAttributes([.backgroundColor: NSColor(now ? c.current : c.mark), .foregroundColor: NSColor(now ? c.currentText : c.text)],
                                      forCharacterRange: ranges[i])
    }

    // MARK: going

    /// `↩`: to the first match from the cursor on. false: there is none.
    func start() -> Bool {
        guard !ranges.isEmpty else { return false }
        if current == nil { go(first) }
        return true
    }

    func step(_ by: Int) {
        let n = ranges.count
        guard n > 0 else { return }
        go(current.map { ($0 + by + n) % n } ?? (by > 0 ? first : n - 1))
    }

    private var first: Int {
        let at = text?.selectedRange().location ?? 0
        return ranges.firstIndex { NSMaxRange($0) >= at } ?? 0
    }

    /// The text view is made before it is on the page; the editor calls this again once it is.
    func goWhenThere() {
        guard going, text?.window != nil else { return }
        going = false
        if current == nil, !ranges.isEmpty { go(0) }
    }

    private func go(_ i: Int) {
        guard ranges.indices.contains(i), let text, let layout = text.layoutManager, let container = text.textContainer else { return }
        if let old = current, old != i { paint(old, now: false) }
        paint(i, now: true)
        if current != i { current = i }
        went = true
        let glyphs = layout.glyphRange(forCharacterRange: ranges[i], actualCharacterRange: nil)
        let rect = layout.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: text.textContainerOrigin.x, dy: text.textContainerOrigin.y)
        FindAnchor.bring(rect, of: text, gliding: true)
    }

    // MARK: writing

    /// `i`: the text gets the cursor at the match, or where it was when no match was gone to since.
    func placeCursor() {
        guard went, let c = current, ranges.indices.contains(c) else { return }
        text?.setSelectedRange(NSRange(location: ranges[c].location, length: 0))
    }

    /// The text has the cursor.
    func wentIn() { went = false }
}
