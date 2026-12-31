import AppKit
import MossMailCore
import SwiftUI

/// The draft's text in the Mail look: the Mac's own font in the Mail palette, lines wrapped at the card's width.
/// It behaves as the Terminal look's editor does (BodyTextEditor): fenced code blocks drawn as a tinted box, ⌘⇧C
/// inserts one (around the selected lines, or empty at the cursor), ↩ after an opening fence adds the closing one,
/// Tab goes to the To field (inside code it indents), ⇧Tab to the Subject. The text is sent as written.
struct MailBodyEditor: NSViewRepresentable {
    @ObservedObject var compose: ComposeModel
    let handle: MailEditorHandle
    var focusOnAppear = false
    var onFocus: ((Bool) -> Void)?

    static let font = NSFont.systemFont(ofSize: 14)
    static let codeFont = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
    static let inset = NSSize(width: 18, height: 12)
    static let ink = NSColor.dynamic(0x202020, 0xEEEEEE)
    static let codeInk = NSColor.dynamic(0x3A3A3A, 0xD0D0D0)
    static let fenceInk = NSColor.dynamic(0xA0A0A0, 0x6E6E6E)
    static let codeFill = NSColor.dynamic(0xF6F6F6, 0x141414)
    static let codeStroke = NSColor.dynamic(0xE8E8E8, 0x2A2A2A)
    static let caret = NSColor.dynamic(0x3E63DD, 0x9EB1FF)
    static let selection = NSColor.dynamic(0xD5E0FF, 0x26346A)

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        // TextKit 1: code blocks are text blocks (a box behind whole lines), which TextKit 2 doesn't draw.
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 600, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layout.addTextContainer(container)
        let text = MailBodyTextView(frame: .zero, textContainer: container)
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
        scroll.scrollerStyle = .overlay
        text.delegate = context.coordinator
        text.isRichText = false
        text.importsGraphics = false
        text.allowsUndo = true
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.isAutomaticSpellingCorrectionEnabled = false
        text.isContinuousSpellCheckingEnabled = true
        if #available(macOS 15.0, *) { text.writingToolsBehavior = .none }
        text.inlinePredictionType = .no
        text.font = Self.font
        text.textColor = Self.ink
        text.insertionPointColor = Self.caret
        text.selectedTextAttributes = [.backgroundColor: Self.selection]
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
        handle.text = text
        handle.coordinator = context.coordinator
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
        // Vim's :w / :wq, a rollback, a signature change or an agent's edit put new text in the body.
        if text.string != compose.body {
            let keep = text.selectedRange()
            text.string = compose.body
            let length = (compose.body as NSString).length
            text.setSelectedRange(NSRange(location: min(keep.location, length), length: 0))
            context.coordinator.restyle(force: true)
            compose.find.changed()
        }
    }

    final class MailBodyTextView: NSTextView {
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
        let parent: MailBodyEditor
        weak var text: NSTextView?
        /// Which lines were code (fences included) when the styles were last applied.
        private var styledCode: [Bool] = []
        init(_ parent: MailBodyEditor) { self.parent = parent }

        static let prose: NSParagraphStyle = {
            let p = NSMutableParagraphStyle()
            p.lineSpacing = 4
            return p
        }()
        static var proseAttributes: [NSAttributedString.Key: Any] {
            [.font: MailBodyEditor.font, .foregroundColor: MailBodyEditor.ink, .paragraphStyle: prose]
        }

        func textDidChange(_ notification: Notification) {
            guard let text else { return }
            restyle(force: false)
            parent.compose.find.changed()
            parent.compose.body = text.string
            parent.compose.bodyChanged()
        }

        /// Code lines get the code font and colour and one box per block; the rest is prose. Everything is restyled
        /// only when the set of code lines changes; otherwise just the line being typed in.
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
                let ns = text.string as NSString
                let line = ns.lineRange(for: NSRange(location: min(caret, ns.length), length: 0))
                let index = ns.substring(to: line.location).components(separatedBy: "\n").count - 1
                if lines.indices.contains(index), line.length > 0 {
                    if code[index] {
                        let neighbour = index > 0 && code[index - 1] ? range(index - 1)
                            : (index + 1 < lines.count && code[index + 1] ? range(index + 1) : nil)
                        let block = neighbour.flatMap {
                            (storage.attribute(.paragraphStyle, at: $0.location, effectiveRange: nil) as? NSParagraphStyle)?.textBlocks.first
                        } ?? Self.box()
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
            storage.setAttributes([.font: MailBodyEditor.codeFont,
                                   .foregroundColor: fence ? MailBodyEditor.fenceInk : MailBodyEditor.codeInk,
                                   .paragraphStyle: p], range: r)
        }

        static func box() -> NSTextBlock {
            let b = NSTextBlock()
            b.setContentWidth(100, type: .percentageValueType)
            b.backgroundColor = MailBodyEditor.codeFill
            b.setBorderColor(MailBodyEditor.codeStroke)
            b.setWidth(1, type: .absoluteValueType, for: .border)
            b.setWidth(12, type: .absoluteValueType, for: .padding, edge: .minX)
            b.setWidth(12, type: .absoluteValueType, for: .padding, edge: .maxX)
            b.setWidth(4, type: .absoluteValueType, for: .padding, edge: .minY)
            b.setWidth(4, type: .absoluteValueType, for: .padding, edge: .maxY)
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
                let at = NSRange(location: line.location, length: (content as NSString).length)
                text.insertText("```\n\n```", replacementRange: at)
                text.setSelectedRange(NSRange(location: line.location + 4, length: 0))
            } else {
                let end = line.location + (content as NSString).length
                text.insertText("\n```\n\n```", replacementRange: NSRange(location: end, length: 0))
                text.setSelectedRange(NSRange(location: end + 5, length: 0))
            }
            restyle(force: true)
        }

        /// The toolbar's list and quote buttons: `prefix` at the start of each selected line, or taken off when every
        /// line already has it. The body stays plain text (`- ` and `> ` are what the recipients' mail app formats).
        func togglePrefix(_ prefix: String) {
            guard let text else { return }
            text.window?.makeFirstResponder(text)
            let ns = text.string as NSString
            let lines = ns.lineRange(for: text.selectedRange())
            var block = ns.substring(with: lines)
            let newline = block.hasSuffix("\n")
            if newline { block.removeLast() }
            var rows = block.components(separatedBy: "\n")
            let filled = rows.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            let remove = !filled.isEmpty && filled.allSatisfy { $0.hasPrefix(prefix) }
            rows = rows.map { row in
                if remove { return row.hasPrefix(prefix) ? String(row.dropFirst(prefix.count)) : row }
                return row.trimmingCharacters(in: .whitespaces).isEmpty && rows.count > 1 ? row : prefix + row
            }
            let replaced = rows.joined(separator: "\n") + (newline ? "\n" : "")
            text.insertText(replaced, replacementRange: lines)
            let end = lines.location + (replaced as NSString).length - (newline ? 1 : 0)
            text.setSelectedRange(NSRange(location: end, length: 0))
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
                guard sel.length == 0, lines.indices.contains(index) else { return false }
                let current = lines[index]
                let atEnd = sel.location == line.location + (current as NSString).length
                // A list line: ↩ starts the next item; ↩ on an empty item ends the list.
                if atEnd, !inCode, let bullet = ["- ", "* ", "> "].first(where: { current.hasPrefix($0) }) {
                    if current == bullet {
                        textView.insertText("", replacementRange: NSRange(location: line.location, length: (current as NSString).length))
                        return true
                    }
                    textView.insertText("\n" + bullet, replacementRange: sel)
                    return true
                }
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

/// Lets the toolbar reach the text view (list, quote, code block at the cursor).
@MainActor
final class MailEditorHandle: ObservableObject {
    weak var text: NSTextView?
    weak var coordinator: MailBodyEditor.Coordinator?

    func togglePrefix(_ prefix: String) { coordinator?.togglePrefix(prefix) }
    func insertCode() { coordinator?.insertCode() }
}
