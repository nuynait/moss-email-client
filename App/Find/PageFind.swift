import AppKit
import MossMailCore
import SwiftUI

/// `⌘F` and `/` (DESIGN.md §47): one small panel over the page. "This page" marks the words where they are and hides
/// nothing; "All mail" searches the mail on this Mac, or Gmail, and shows the Search tab behind the panel. Tab switches,
/// the words stay.
@MainActor
final class PageFind: ObservableObject {
    enum Mode { case page, mail }

    /// Where it was opened. An email opened from a list or from results keeps the search; `esc` goes back there with it.
    enum Home { case list, topic, results, thread, draft }

    @Published private(set) var isOpen = false
    @Published private(set) var mode = Mode.page
    @Published private(set) var home = Home.list
    /// The words, the same in both modes.
    @Published var text = ""
    /// `↩` was pressed for these words: `n` and `N` go through the matches.
    @Published var entered = false
    /// The cursor is in the box.
    @Published fileprivate(set) var focused = false
    /// The draft's text had the cursor when the box took it; `esc` gives it back.
    var wasWriting = false
    /// The words the results on screen are for.
    var typedWords: String?
    /// The linked topic a search went into.
    var topic: String?

    let list = ListFind()

    /// Where the person was before "All mail"; Tab and `esc` go back there.
    struct Back {
        weak var model: AppModel?
        let screen: AppModel.Screen
        let thread: ThreadViewModel?
        let compose: ComposeModel?
        let topic: GroupViewState?
        let home: Home
    }
    var back: Back?
    /// The panel over the results, while one of them is open.
    struct Behind { let isOpen: Bool, home: Home, back: Back? }
    var behind: Behind?

    /// What "This page" looks for. After a result was opened: the words of that search, as the index finds them.
    var finder: TextFinder? {
        guard isOpen, mode == .page else { return nil }
        return words ?? TextFinder(text)
    }
    private var words: TextFinder?

    // MARK: open and closed

    func open(_ mode: Mode, home: Home, text: String = "") {
        words = nil
        entered = false
        self.mode = mode
        self.home = home
        self.text = text
        if !isOpen { isOpen = true }
        focus()
    }

    func close() {
        if isOpen { blur(); isOpen = false }
        back = nil
        behind = nil
        words = nil
        entered = false
        wasWriting = false
        if !text.isEmpty { text = "" }
    }

    /// The panel is out of the way; where the person was before stays known.
    func hide() {
        blur()
        isOpen = false
    }

    /// The panel goes with an opened result: its words are marked in the email.
    func follow(_ query: String, finder: TextFinder?) {
        blur()
        behind = Behind(isOpen: isOpen, home: home, back: back)
        back = nil
        text = query
        words = finder
        mode = .page
        home = .results
        entered = true
        isOpen = finder != nil
    }

    /// Back on the results.
    func comeBack(_ query: String) {
        guard let b = behind else { return }
        blur()
        behind = nil
        back = b.back
        home = b.home
        words = nil
        entered = false
        text = query
        mode = .mail
        isOpen = b.isOpen
    }

    func set(_ mode: Mode, home: Home? = nil) {
        words = nil
        entered = false
        self.mode = mode
        if let home { self.home = home }
    }

    /// The person changed the words.
    fileprivate func typed(_ s: String) {
        guard s != text else { return }
        words = nil
        entered = false
        text = s
    }

    // MARK: the cursor

    fileprivate weak var field: FindTextField?
    fileprivate var wantsFocus = false

    /// The cursor goes into the box with the words selected, so typing replaces them.
    func focus() {
        guard let f = field, let w = f.window else { wantsFocus = true; return }
        if w.firstResponder !== f.currentEditor() || f.currentEditor() == nil { w.makeFirstResponder(f) }
        f.currentEditor()?.selectAll(nil)
    }

    func blur() {
        wantsFocus = false
        guard let f = field, f.currentEditor() != nil else { return }
        f.window?.makeFirstResponder(nil)
    }

    /// An input method (Chinese, Japanese) is in the middle of a word: every key is its own.
    var composing: Bool { (field?.currentEditor() as? NSTextView)?.hasMarkedText() ?? false }
    var hasCursor: Bool { field?.currentEditor() != nil }
}

/// The panel's text field. AppKit's own, so the cursor is where the keys say it is at every moment.
struct FindField: NSViewRepresentable {
    @ObservedObject var find: PageFind
    let prompt: String
    let font: NSFont
    let color: NSColor
    let faint: NSColor
    let cursor: NSColor

    func makeNSView(context: Context) -> FindTextField {
        let f = FindTextField()
        f.isBordered = false
        f.drawsBackground = false
        f.focusRingType = .none
        f.usesSingleLineMode = true
        f.cell?.isScrollable = true
        f.cell?.wraps = false
        f.lineBreakMode = .byClipping
        f.isAutomaticTextCompletionEnabled = false
        f.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        f.setContentHuggingPriority(.defaultLow, for: .horizontal)
        f.delegate = context.coordinator
        f.setAccessibilityLabel("Find")
        update(f)
        return f
    }

    func updateNSView(_ f: FindTextField, context: Context) { update(f) }

    private func update(_ f: FindTextField) {
        f.find = find
        // SwiftUI may make one more of these and drop it: the one in the window counts.
        if f.window != nil || find.field == nil { find.field = f }
        f.font = font
        f.textColor = color
        f.cursor = cursor
        if f.placeholderAttributedString?.string != prompt {
            f.placeholderAttributedString = NSAttributedString(string: prompt, attributes: [.font: font, .foregroundColor: faint])
        }
        if f.stringValue != find.text, !find.composing { f.stringValue = find.text }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        func controlTextDidChange(_ n: Notification) {
            guard let f = n.object as? FindTextField, let find = f.find, !find.composing else { return }
            find.typed(f.stringValue)
        }
    }
}

final class FindTextField: NSTextField {
    weak var find: PageFind?
    var cursor = NSColor.controlAccentColor

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, let find else { return }
        find.field = self
        guard find.wantsFocus else { return }
        // After this layout: the window has the field then.
        DispatchQueue.main.async { [weak self] in
            guard let self, let find = self.find, find.wantsFocus else { return }
            find.wantsFocus = false
            find.focus()
        }
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok {
            (currentEditor() as? NSTextView)?.insertionPointColor = cursor
            say(true)
        }
        return ok
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        say(false)
    }

    /// Not while SwiftUI is drawing.
    private func say(_ on: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let find = self.find else { return }
            let now = on && self.currentEditor() != nil
            if find.focused != now { find.focused = now }
        }
    }
}

// MARK: lists

/// The matches in a list of topics, drafts or results: which rows have the words, and how often they are inside the
/// emails. The rows on screen are marked at once; the emails are counted off the main thread, and a newer key stops an
/// older count.
@MainActor
final class ListFind: ObservableObject {
    struct Row: Sendable {
        var id: String
        /// What the row shows.
        let texts: [String]
        /// The one of them that begins the newest email, so a match in it isn't said twice.
        var opening: String?
        /// Its threads, in the account with this number.
        var threads: [String] = []
        var account = 0
        /// A draft's whole text.
        var body: String?
    }

    struct Place: @unchecked Sendable {
        let index: MailIndex
        let account: String
    }

    struct Found: Equatable {
        var finder: TextFinder
        /// The rows with a match, in the list's order.
        var order: [String] = []
        /// Matches inside the emails of a row, beyond what the row shows.
        var inside: [String: Int] = [:]
        /// The emails were read too.
        var ready = false
    }

    @Published private(set) var found: Found?
    private var positions: [String: Int] = [:]
    private var task: Task<Void, Never>?
    private var waiting: (() -> Void)?
    /// Nothing is being counted: what was found is of the rows on screen.
    private var settled = false

    /// Runs once the emails are counted, a moment after the last key; at once when they are.
    func whenReady(_ go: @escaping () -> Void) { if settled { go() } else { waiting = go } }

    func clear() {
        task?.cancel()
        task = nil
        waiting = nil
        settled = false
        if found != nil { found = nil }
        positions = [:]
    }

    func look(for finder: TextFinder, in rows: [Row], places: [Place]) {
        task?.cancel()
        settled = false
        // The words are marked at once. The counts of the last words stay for the moment the new ones take, so nothing
        // jumps between two keys.
        if found?.finder != finder { found = Found(finder: finder, order: found?.order ?? [], inside: found?.inside ?? [:], ready: false) }
        task = Task.detached(priority: .userInitiated) { [weak self] in
            var inside: [[String: Int]] = []
            for p in places {
                inside.append((try? p.index.inside(account: p.account, finder: finder) { Task.isCancelled }) ?? [:])
                if Task.isCancelled { return }
            }
            var next = Found(finder: finder, ready: true), positions: [String: Int] = [:]
            for (i, r) in rows.enumerated() {
                positions[r.id] = i
                let deep = (inside.indices.contains(r.account) ? r.threads.reduce(0) { $0 + (inside[r.account][$1] ?? 0) } : 0)
                    + (r.body.map(finder.count) ?? 0)
                if deep > 0, deep > (r.opening.map(finder.count) ?? 0) { next.inside[r.id] = deep }
                if deep > 0 || r.texts.contains(where: finder.matches) { next.order.append(r.id) }
            }
            if Task.isCancelled { return }
            let (done, places) = (next, positions)
            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled, self.found?.finder == finder else { return }
                self.positions = places
                self.settled = true
                if self.found != done { self.found = done }
                self.waiting?()
                self.waiting = nil
            }
        }
    }

    /// The next match after a row, or the one before it; around the end.
    func next(from id: String?, by step: Int) -> String? {
        guard let order = found?.order.filter({ positions[$0] != nil }), !order.isEmpty else { return nil }
        let at = id.flatMap { positions[$0] } ?? (step > 0 ? -1 : Int.max)
        if step > 0 { return order.first { (positions[$0] ?? 0) > at } ?? order.first }
        return order.last { (positions[$0] ?? 0) < at } ?? order.last
    }

    func has(_ id: String?) -> Bool { id.map { found?.order.contains($0) ?? false } ?? false }

    /// What one row draws. nil: no search.
    func row(_ id: String, current: Bool) -> RowFind? {
        found.map { RowFind(finder: $0.finder, inside: $0.inside[id] ?? 0, current: current) }
    }
}

/// The search as one row draws it: its words marked, and a line with the matches inside the email.
struct RowFind: Equatable {
    let finder: TextFinder
    var inside = 0
    /// The row the keys are on.
    var current = false

    /// The row itself has the words.
    func shows(_ texts: [String]) -> Bool { texts.contains(where: finder.matches) }

    /// A row's texts with the words marked. On the row the keys are on, the first of them is the match the person is at.
    @MainActor static func marks(_ find: RowFind?, _ texts: [String]) -> [AttributedString] {
        guard let find else { return texts.map { AttributedString($0) } }
        var current = find.current
        return texts.map { t in
            let has = current && find.finder.matches(t)
            defer { if has { current = false } }
            return find.finder.marked(t, current: has)
        }
    }
}

// MARK: marks

@MainActor
extension TextFinder {
    /// The words marked in a text. `current`: the first of them is the match the person is at.
    func marked(_ text: String, current: Bool = false) -> AttributedString {
        var out = AttributedString(text)
        for (i, r) in ranges(in: text).enumerated() {
            guard let from = AttributedString.Index(r.lowerBound, within: out), let to = AttributedString.Index(r.upperBound, within: out) else { continue }
            let c = FindColors.now
            out[from..<to].backgroundColor = current && i == 0 ? c.current : c.mark
            out[from..<to].foregroundColor = current && i == 0 ? c.currentText : c.text
        }
        return out
    }
}

/// The marks' colours, in the look on screen.
@MainActor
struct FindColors {
    let mark: Color, text: Color, current: Color, currentText: Color

    static let mail = FindColors(mark: MS.mark, text: MS.markText, current: MS.markNow, currentText: MS.markNowText)
    static let terminal = FindColors(mark: Color(hex: 0x4A3D00), text: Color(hex: 0xFFE680), current: Theme.amber, currentText: Theme.background)
    /// On the white page of an email as it is sent.
    static let paper = FindColors(mark: Color(hex: 0xFFF0A3), text: Color(hex: 0x202020), current: Color(hex: 0xFF9F1C), currentText: Color(hex: 0x1A1300))
    static var now: FindColors { AccountHub.shared.look.isMail ? mail : terminal }
}
