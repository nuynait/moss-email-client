import AppKit
import MossMailCore
import SwiftUI

/// The text view of an HTML email with its formatting kept (DESIGN.md §33): bold, italic, underline and links
/// inline; headings larger, coloured text in the accent colour, button links as `[ … ]`; icons in their lines;
/// lists with their markers; data tables as grids; rules; cards as panels; images where they stood when `m` is
/// on. Lines and paragraphs between tables, images and cards are one selectable text.
struct RichBody: View {
    @Environment(\.findMarks) private var marks
    let blocks: [RichBlock]
    let images: [MessageParser.InlineImage]
    let message: StoredMessage
    let threadId: String
    let showImages: Bool
    let allowRemote: Bool
    /// Inside a centred card: lines centred.
    var centered = false
    /// How wide the text runs (points): a line longer than this wraps.
    var wrapWidth: CGFloat = 900

    private enum Piece {
        /// Text with U+FFFC where an icon goes; the icons' indexes in order.
        case flow(FlowText, [Int])
        case table([[[RichRun]]], Bool)
        case rule
        case images([Int])
        /// Pictures left out while images are hidden (`m`): placeholders where they stood.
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
                    RichFlow(flow: text, marks: marks, icons: icons, images: images, message: message, threadId: threadId,
                             showImages: showImages, allowRemote: allowRemote)
                        .multilineTextAlignment(centered ? .center : .leading)
                case .hidden(let ids):
                    HiddenImagesRow(images: ids.map { images[$0] })
                case .card(let card):
                    RichCardView(card: card, images: images, message: message, threadId: threadId,
                                 showImages: showImages, allowRemote: allowRemote)
                        .environment(\.findMarks, marks)
                case .table(let rows, let header):
                    RichTable(rows: rows, header: header, marks: marks)
                case .rule:
                    Rectangle().fill(Theme.separator).frame(height: 1).frame(maxWidth: 520)
                case .code(let lines):
                    CodeBox(language: nil, text: lines.joined(separator: "\n"), size: 13, marks: marks)
                case .images(let ids):
                    HStack(alignment: .top, spacing: 8) {
                        ForEach(ids, id: \.self) { i in
                            InlineImageView(image: images[i], message: message, threadId: threadId, allowRemote: allowRemote)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: centered ? .infinity : 900, alignment: centered ? .center : .leading)
    }

    /// Text, list and blank blocks run together into one text; the rest stand alone.
    private var pieces: [Piece] {
        var out: [Piece] = []
        var flow = FlowText()
        var icons: [Int] = []
        var lines = 0
        func endFlow() {
            // No blank lines at the edges of a piece.
            flow.trim()
            if !flow.isEmpty { out.append(.flow(flow, icons)) }
            flow = FlowText()
            icons = []
            lines = 0
        }
        func newline() { if lines > 0 { flow.add(AttributedString("\n"), find: false) }; lines += 1 }
        // Two lines with no blank between, either long enough to wrap, read as one block: a blank goes between.
        let columns = Self.columns(wrapWidth)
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
                var m = AttributedString(String(repeating: "    ", count: level) + "  " + marker + " ")
                m.foregroundColor = Theme.dim
                flow.add(m, find: false)
                flow.add(Self.attributed(runs), find: true)
                icons += runs.compactMap(\.image)
            case .blank:
                lastLength = nil
                // One blank line at most, also across images left out.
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
                    // Icons are left out; pictures leave a placeholder.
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

    /// How many characters of the body font fit in `width` points.
    static func columns(_ width: CGFloat) -> Int {
        let font = NSFont(name: "IBMPlexMono", size: 14) ?? .monospacedSystemFont(ofSize: 14, weight: .regular)
        let advance = ("0" as NSString).size(withAttributes: [.font: font]).width
        return max(20, Int(width / max(1, advance)))
    }

    /// Runs with their styles; addresses and links written as plain text become links too. An icon run is U+FFFC
    /// with a space either side; a button's runs are wrapped in `[ … ]`.
    static func attributed(_ runs: [RichRun], size: CGFloat = 14) -> AttributedString {
        var out = AttributedString()
        func bracket(_ t: String) -> AttributedString {
            var b = AttributedString(t)
            b.foregroundColor = Theme.dim
            return b
        }
        for (k, r) in runs.enumerated() {
            if r.image != nil {
                if let last = out.characters.last, last != " ", last != "\n" { out += AttributedString(" ") }
                out += AttributedString("\u{FFFC}")
                if k + 1 < runs.count, !runs[k + 1].text.hasPrefix(" ") { out += AttributedString(" ") }
                continue
            }
            let startsButton = r.button && (k == 0 || !runs[k - 1].button)
            let endsButton = r.button && (k + 1 == runs.count || !runs[k + 1].button)
            if startsButton { out += bracket("[ ") }
            var a = AttributedString(r.button ? r.text.trimmingCharacters(in: .whitespaces) : r.text)
            let heavy = r.bold || r.large || r.button
            var font = Theme.mono(r.large ? size + 3 : size, heavy ? .semibold : .regular)
            if r.italic { font = font.italic() }
            if heavy || r.italic {
                a.font = font
                let points = r.large ? size + 3 : size
                let native = NSFont(name: heavy ? "IBMPlexMono-SmBld" : "IBMPlexMono", size: points)
                    ?? .monospacedSystemFont(ofSize: points, weight: heavy ? .semibold : .regular)
                a.appKit.font = r.italic ? NSFontManager.shared.convert(native, toHaveTrait: .italicFontMask) : native
            }
            if heavy { a.foregroundColor = Theme.bright }
            if r.accent { a.foregroundColor = Theme.amber }
            if r.underline { a.underlineStyle = .single }
            if let link = r.link, let url = URL(string: link), ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
                a.link = url
                a.foregroundColor = Theme.blue
                if !r.button { a.underlineStyle = .single }
            }
            out += a
            if endsButton { out += bracket(" ]") }
        }
        let text = String(out.characters)
        for link in MessageLinks.find(in: text, html: nil) {
            guard let r = Range(NSRange(location: link.location, length: link.length), in: text),
                  let lower = AttributedString.Index(r.lowerBound, within: out),
                  let upper = AttributedString.Index(r.upperBound, within: out),
                  out[lower..<upper].runs.allSatisfy({ $0.link == nil }) else { continue }
            out[lower..<upper].link = link.url
            out[lower..<upper].foregroundColor = Theme.blue
            out[lower..<upper].underlineStyle = .single
        }
        return out
    }
}

/// A data table from the email, drawn as a grid with hairlines; the header row is raised.
struct RichTable: View {
    let rows: [[[RichRun]]]
    let header: Bool
    var marks: FindMarks?

    var body: some View {
        // A cell after a cell, as they are counted.
        let starts = rows.reduce(into: [0]) { $0.append($0.last! + $1.count) }
        let cells = rows.flatMap { $0 }
        let found = marks?.split(cells.count) { RichDocument.texts([.text(cells[$0])]) }
        Grid(alignment: .topLeading, horizontalSpacing: 1, verticalSpacing: 1) {
            ForEach(Array(rows.enumerated()), id: \.offset) { r, row in
                GridRow {
                    ForEach(Array(row.enumerated()), id: \.offset) { c, cell in
                        let head = header && r == 0
                        MarkedText(RichBody.attributed(cell, size: 13.5), found?[starts[r] + c])
                            .font(Theme.mono(13.5, head ? .semibold : .regular))
                            .foregroundStyle(head ? Theme.bright : Theme.text)
                            .textSelection(.enabled)
                            .frame(maxWidth: 380, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .background(head ? Theme.panelRaised : Theme.background)
                    }
                }
            }
        }
        .padding(1)
        .background(Theme.separator)
        .fixedSize(horizontal: true, vertical: false)
    }
}

/// Parsed bodies by message, so redraws don't parse again.
@MainActor
enum RichCache {
    private static var docs: [String: RichDocument] = [:]

    static func doc(_ m: StoredMessage) -> RichDocument? {
        guard let html = m.htmlBody else { return nil }
        if let d = docs[m.id] { return d }
        let d = RichText.parse(html)
        if docs.count > 300 { docs.removeAll() }
        docs[m.id] = d
        return d
    }

    /// A message parsed off the main thread ahead of drawing (the thread beside the list, AppModel.updatePeek).
    static func put(_ id: String, _ d: RichDocument) {
        if docs.count > 300 { docs.removeAll() }
        docs[id] = d
    }
}

/// One flowing text with its icons drawn in the lines (on a light chip, since email icons are made for a white
/// page). Icons load like inline images: parts of the message at once, remote ones after `i`.
struct RichFlow: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController
    let flow: FlowText
    let marks: FindMarks?
    let icons: [Int]
    let images: [MessageParser.InlineImage]
    let message: StoredMessage
    let threadId: String
    let showImages: Bool
    let allowRemote: Bool
    @State private var loadedIcons: [String: LoadedInlineImage] = [:]

    @Environment(\.multilineTextAlignment) private var alignment

    var body: some View {
        let m = marks?.mark(flow), text = m?.text ?? flow.text
        Group {
            if showImages && !icons.isEmpty {
                // Text(Image(...)) inside SwiftUI Text cannot receive its own clicks. TextKit links can,
                // while preserving selection, text wrapping and the neighbouring email links.
                InlineIconText(text: attributedIcons(text), open: { i in
                    if let asset = asset(at: i) { model.imagePreview = InlineImagePreview(asset) }
                })
            } else {
                Text(found: withoutIcons(text))
                    .font(Theme.mono(14)).foregroundStyle(Theme.text).lineSpacing(5)
                    .textSelection(.enabled)
            }
        }
        .findAnchor(m?.hasCurrent == true ? marks : nil)
        .fixedSize(horizontal: false, vertical: true)
        .task(id: "\(message.id)|\(allowRemote)|\(showImages)|\(icons)") { await loadIcons() }
    }

    private func withoutIcons(_ text: AttributedString) -> AttributedString {
        guard !icons.isEmpty else { return text }
        var result = text
        while let slot = result.range(of: "\u{FFFC}") { result.removeSubrange(slot) }
        return result
    }

    private func asset(at i: Int) -> LoadedInlineImage? {
        guard images.indices.contains(i) else { return nil }
        let key = InlineImageCache.key(images[i], message: message)
        return loadedIcons[key] ?? InlineImageCache[key]
    }

    private func attributedIcons(_ text: AttributedString) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 5
        paragraph.alignment = alignment == .center ? .center : .natural
        let baseFont = NSFont(name: "IBMPlexMono", size: 14) ?? .monospacedSystemFont(ofSize: 14, weight: .regular)
        let result = NSMutableAttributedString()
        for run in text.runs {
            let value = String(text[run.range].characters)
            var attributes: [NSAttributedString.Key: Any] = [.font: run.appKit.font ?? baseFont,
                .foregroundColor: NSColor(run.swiftUI.foregroundColor ?? Theme.text), .paragraphStyle: paragraph]
            if let url = run.link { attributes[.link] = url }
            if let mark = run.swiftUI.backgroundColor { attributes[.backgroundColor] = NSColor(mark) }
            if run.swiftUI.underlineStyle != nil { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
            result.append(NSAttributedString(string: value, attributes: attributes))
        }
        let original = result.string as NSString
        var offset = 0
        for i in icons {
            let range = original.range(of: "\u{FFFC}", range: NSRange(location: offset, length: original.length - offset))
            guard range.location != NSNotFound else { break }
            offset = NSMaxRange(range)
            if let asset = asset(at: i) {
                let attachment = IconChip.make(asset.picture, image: images[i], key: InlineImageCache.key(images[i], message: message))
                result.addAttributes([.attachment: attachment, .link: URL(string: "mossmail-inline:/\(i)")!], range: range)
            } else {
                result.replaceCharacters(in: range, with: "▢")
            }
        }
        return result
    }

    private func loadIcons() async {
        guard showImages else { return }
        var loaded: [String: LoadedInlineImage] = [:]
        for i in icons where i < images.count {
            if let asset = await InlineImageView.fetch(images[i], message: message, threadId: threadId, allowRemote: allowRemote, mail: mail) {
                loaded[InlineImageCache.key(images[i], message: message)] = asset
            }
        }
        if !Task.isCancelled { loadedIcons = loaded }
    }
}

/// A selectable, self-sizing text view for lines containing clickable image attachments.
private struct InlineIconText: NSViewRepresentable {
    let text: NSAttributedString
    let open: (Int) -> Void

    final class View: NSTextView {
        // NSTextView normally selects or drags an attachment on mouse-down. Follow its preview link on one click.
        override func mouseDown(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            if let layout = layoutManager, let container = textContainer, let storage = textStorage {
                let location = CGPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
                let glyph = layout.glyphIndex(for: location, in: container)
                if glyph < layout.numberOfGlyphs,
                   layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).contains(location) {
                    let index = layout.characterIndexForGlyph(at: glyph)
                    if let link = storage.attribute(.link, at: index, effectiveRange: nil) as? URL, link.scheme == "mossmail-inline" {
                        clicked(onLink: link, at: index)
                        return
                    }
                }
            }
            super.mouseDown(with: event)
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var open: (Int) -> Void
        init(open: @escaping (Int) -> Void) { self.open = open }
        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            guard let url = link as? URL, url.scheme == "mossmail-inline", let i = Int(url.lastPathComponent) else { return false }
            open(i)
            return true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(open: open) }

    func makeNSView(context: Context) -> NSTextView {
        let view = View(usingTextLayoutManager: false)
        view.isHorizontallyResizable = false
        view.isVerticallyResizable = false
        view.textContainer?.widthTracksTextView = true
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.linkTextAttributes = [:]
        view.delegate = context.coordinator
        return view
    }

    func updateNSView(_ view: NSTextView, context: Context) {
        context.coordinator.open = open
        if view.attributedString() != text { view.textStorage?.setAttributedString(text) }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: NSTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite else { return nil }
        let bounds = text.boundingRect(with: CGSize(width: max(1, width), height: .greatestFiniteMagnitude),
                                       options: [.usesLineFragmentOrigin, .usesFontLeading])
        return CGSize(width: width, height: ceil(bounds.height))
    }
}

/// An icon drawn at its display size on a light rounded chip, cached by thread and source.
@MainActor
enum IconChip {
    private static var chips: [String: NSTextAttachment] = [:]

    static func make(_ img: NSImage, image: MessageParser.InlineImage, key: String) -> NSTextAttachment {
        let size = InlineImageView.displaySize(img, for: image)
        let cacheKey = key + "|\(size.width)x\(size.height)"
        if let cached = chips[cacheKey] { return cached }
        let pad: CGFloat = 2
        let chip = NSImage(size: NSSize(width: size.width + pad * 2, height: size.height + pad * 2), flipped: false) { rect in
            NSColor(srgbRed: 0xF4 / 255, green: 0xF1 / 255, blue: 0xEA / 255, alpha: 1).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3).fill()
            img.draw(in: NSRect(x: pad, y: pad, width: size.width, height: size.height))
            return true
        }
        if chips.count > 400 { chips.removeAll() }
        let attachment = NSTextAttachment()
        chip.accessibilityDescription = image.name
        attachment.image = chip
        attachment.bounds = CGRect(x: 0, y: -(chip.size.height - 10) / 2, width: chip.size.width, height: chip.size.height)
        chips[cacheKey] = attachment
        return attachment
    }
}

/// A card from the email (a box with a background or a border) as a panel: tinted when the email coloured it,
/// outlined when it only drew a border; its lines centred when the email centred them.
struct RichCardView: View {
    let card: RichCard
    let images: [MessageParser.InlineImage]
    let message: StoredMessage
    let threadId: String
    let showImages: Bool
    let allowRemote: Bool

    var body: some View {
        AnyView(RichBody(blocks: card.blocks, images: images, message: message, threadId: threadId,
                         showImages: showImages, allowRemote: allowRemote, centered: card.centered, wrapWidth: 640 - 32))
            .padding(.horizontal, 16).padding(.vertical, 12)
            .frame(maxWidth: 640, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6).fill(card.tinted ? Theme.amber.opacity(0.07) : Color.clear))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(card.tinted ? Theme.amber.opacity(0.18) : Theme.separator, lineWidth: 1))
    }
}

/// Where pictures stood while images are hidden: a dashed amber chip per picture with its name and size.
struct HiddenImagesRow: View {
    let images: [MessageParser.InlineImage]

    var body: some View {
        HStack(spacing: 8) {
            ForEach(Array(images.enumerated()), id: \.offset) { _, image in
                HStack(spacing: 6) {
                    Text("▣").foregroundStyle(Theme.amber)
                    Text(image.name).foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.middle)
                    if let w = image.width, let h = image.height { Text("\(w)×\(h)").foregroundStyle(Theme.faint) }
                    Text("hidden").foregroundStyle(Theme.faint)
                }
                .font(Theme.mono(12))
                .padding(.horizontal, 8).padding(.vertical, 4)
                .frame(maxWidth: 360, alignment: .leading)
                .overlay(RoundedRectangle(cornerRadius: 3)
                    .stroke(Theme.amber.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
            }
        }
    }
}

/// Over a message whose pictures are hidden (`m` off): how many, that they may carry part of the message, and
/// the key that shows them. Icons alone (logos, social links) don't raise it.
struct HiddenImagesNotice: View {
    let pictures: Int
    let icons: Int

    var body: some View {
        HStack(spacing: 10) {
            Text("▣ \(pictures) IMAGE\(pictures == 1 ? "" : "S") HIDDEN").font(Theme.mono(12, .semibold)).foregroundStyle(Theme.amber)
            Text("pictures in this email aren't shown and may carry part of the message"
                 + (icons > 0 ? " · \(icons) icon\(icons == 1 ? "" : "s") too" : "") + " ·")
                .foregroundStyle(Theme.dim)
            KeyHint("m", label: "show images")
        }
        .font(Theme.mono(12.5))
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(Theme.amber.opacity(0.08))
        .overlay(alignment: .leading) { Rectangle().fill(Theme.amber).frame(width: 3) }
        .clipShape(RoundedRectangle(cornerRadius: 3))
    }
}
