import Foundation

/// A run of text with the styles the text view keeps from HTML (DESIGN.md §33).
public struct RichRun: Equatable, Sendable {
    public var text: String
    public var bold = false
    public var italic = false
    public var underline = false
    public var link: String?
    /// Larger than body text in the email (h1–h3, or 18 px and up): a heading.
    public var large = false
    /// Coloured in the email (not grey or black): drawn in the accent colour.
    public var accent = false
    /// A link the email draws as a button (it has a background).
    public var button = false
    /// An icon in the line (index into `RichDocument.images`); `text` is U+FFFC.
    public var image: Int?

    public init(_ text: String, bold: Bool = false, italic: Bool = false, underline: Bool = false, link: String? = nil,
                large: Bool = false, accent: Bool = false, button: Bool = false, image: Int? = nil) {
        self.text = text
        self.bold = bold
        self.italic = italic
        self.underline = underline
        self.link = link
        self.large = large
        self.accent = accent
        self.button = button
        self.image = image
    }

    func sameStyle(_ o: RichRun) -> Bool {
        image == nil && o.image == nil && bold == o.bold && italic == o.italic && underline == o.underline && link == o.link
            && large == o.large && accent == o.accent && button == o.button
    }
}

/// A box the email draws around part of its content (a background colour or a border), kept as a panel.
public struct RichCard: Equatable, Sendable {
    public var blocks: [RichBlock]
    /// It had a background colour (drawn tinted); else only a border (drawn outlined).
    public var tinted: Bool
    public var outlined: Bool
    public var centered: Bool

    public init(blocks: [RichBlock], tinted: Bool, outlined: Bool, centered: Bool) {
        self.blocks = blocks
        self.tinted = tinted
        self.outlined = outlined
        self.centered = centered
    }
}

/// One block of an HTML body as the text view draws it.
public enum RichBlock: Equatable, Sendable {
    /// A line or paragraph (wraps).
    case text([RichRun])
    /// A list item: nesting level (0 = top) and its marker ("•", "1.").
    case bullet(level: Int, marker: String, runs: [RichRun])
    /// A data table (it had borders or header cells); `header` when the first row is headings.
    case table(rows: [[[RichRun]]], header: Bool)
    case rule
    /// Images side by side (indexes into `RichDocument.images`).
    case images([Int])
    /// A panel: a card, notice or footer box in the email, with its own blocks.
    case card(RichCard)
    /// Preformatted text (`<pre>`, a fenced code block sent from MOSS Mail): lines as written, not wrapped.
    case code([String])
    case blank
}

public struct RichDocument: Equatable, Sendable {
    public var blocks: [RichBlock]
    public var images: [MessageParser.InlineImage]
    /// Where quoted history starts (the short view stops there), and how many earlier messages it holds.
    public var quoteStart: Int?
    public var quotedMessages: Int

    /// The blocks the short view shows: everything before the quoted history.
    public var visibleBlocks: [RichBlock] {
        var b = Array(blocks.prefix(quoteStart ?? blocks.count))
        while b.last == .blank { b.removeLast() }
        return b
    }

    /// Every image the blocks show (rows, icons in lines, inside cards), in order.
    public static func imageIndexes(_ blocks: [RichBlock]) -> [Int] {
        blocks.flatMap { b -> [Int] in
            switch b {
            case .images(let ids): return ids
            case .text(let r), .bullet(_, _, let r): return r.compactMap(\.image)
            case .card(let c): return imageIndexes(c.blocks)
            default: return []
            }
        }
    }

    /// The texts the blocks draw, in order: a string per line, list item, table cell and code box. The find counts in
    /// these, and the views mark in what they draw of them (DESIGN.md §47). List markers aren't in it, and a picture in
    /// a line is a space.
    public static func texts(_ blocks: ArraySlice<RichBlock>) -> [String] {
        func t(_ runs: [RichRun]) -> String {
            var s = ""
            for (i, r) in runs.enumerated() {
                if r.image != nil { s += " "; continue }
                s += r.button ? r.text.trimmingCharacters(in: .whitespaces) : r.text
                if r.button, i + 1 == runs.count || !runs[i + 1].button { s += " ›" }
            }
            return s
        }
        return blocks.flatMap { b -> [String] in
            switch b {
            case .text(let r), .bullet(_, _, let r): return [t(r)]
            case .table(let rows, _): return rows.flatMap { $0.map(t) }
            case .card(let c): return texts(c.blocks[...])
            case .code(let lines): return [lines.joined(separator: "\n")]
            case .rule, .images, .blank: return []
            }
        }
    }

    /// Plain text of the blocks, one line per block (search, tests, and the quote cut).
    public static func line(_ b: RichBlock) -> String {
        func t(_ runs: [RichRun]) -> String { runs.filter { $0.image == nil }.map(\.text).joined() }
        switch b {
        case .text(let r): return t(r)
        case .bullet(_, let m, let r): return m + " " + t(r)
        case .table(let rows, _): return rows.map { $0.map(t).joined(separator: " | ") }.joined(separator: " / ")
        case .rule: return "────────"
        case .images, .blank: return ""
        case .card(let c): return c.blocks.map(line).filter { !$0.isEmpty }.joined(separator: " ")
        case .code(let lines): return lines.joined(separator: " ")
        }
    }
}

/// Turns an email's HTML into blocks: paragraphs and lines with bold, italic, underline and links; bullet and
/// numbered lists; data tables (layout tables, like most signatures, are read as lines); rules; images. Small
/// icons next to text stay in the line; headings, coloured text and button links are marked; boxes with a
/// background or a border become cards. Scripts, styles and 1×1 tracking pixels are dropped.
public enum RichText {
    public static func parse(_ html: String) -> RichDocument {
        var p = Parser()
        p.run(html)
        var doc = RichDocument(blocks: p.finish(), images: p.images, quoteStart: nil, quotedMessages: 0)
        let cut = QuoteCut.find(doc.blocks.map(RichDocument.line))
        let marker = p.quoteMarker
        switch (marker, cut.line) {
        case let (m?, l?): doc.quoteStart = min(m, l)
        case let (m?, nil): doc.quoteStart = m
        case let (nil, l?): doc.quoteStart = l
        default: break
        }
        if let q = doc.quoteStart {
            let after = doc.blocks[q...].map(RichDocument.line)
            doc.quotedMessages = max(1, QuoteCut.headers(Array(after)))
        }
        return doc
    }

    private static let regexLock = NSLock()
    nonisolated(unsafe) private static var regexes: [String: NSRegularExpression] = [:]

    private static func attributeRegex(_ name: String) -> NSRegularExpression? {
        regexLock.lock(); defer { regexLock.unlock() }
        if let re = regexes[name] { return re }
        let pattern = "(?i)\\b\(name)\\s*=\\s*(\"([^\"]*)\"|'([^']*)'|([^\\s>\"']+))"
        let re = try? NSRegularExpression(pattern: pattern)
        regexes[name] = re
        return re
    }

    /// HTML attribute value, quoted or not.
    static func attribute(_ name: String, in tag: String) -> String? {
        guard let re = attributeRegex(name),
              let m = re.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)) else { return nil }
        for g in 2...4 {
            if let r = Range(m.range(at: g), in: tag) { return MessageParser.decodeEntities(String(tag[r])) }
        }
        return nil
    }

    private struct Style {
        var bold = false, italic = false, underline = false
        var link: String?
        var large = false, accent = false, button = false
        /// text-align: center (inherited).
        var center = false
    }

    /// An element that may become a card: where its blocks start and how the email drew it.
    private struct CardMark {
        var start: Int
        var tinted: Bool
        var outlined: Bool
        var centered: Bool
        /// 1–2 px tall: a divider line drawn as a box.
        var thin: Bool
    }

    private struct Open {
        var name: String
        var style: Style
        /// A paragraph that leaves a blank line after it (its margin isn't turned off).
        var gap = false
        /// display: inline-block — no line break before or after.
        var inline = false
        var card: CardMark?
    }

    // MARK: CSS

    /// A CSS property's value from a style attribute (lower-cased, spaces removed).
    static func cssValue(_ prop: String, in css: String) -> String? {
        guard let re = CachedRegex.get("(?:^|;)\(prop):([^;]+)"),
              let m = re.firstMatch(in: css, range: NSRange(css.startIndex..., in: css)),
              let r = Range(m.range(at: 1), in: css) else { return nil }
        return String(css[r])
    }

    /// A CSS colour (hex, rgb()/rgba(), a few names) as 0…1 channels and alpha; nil when not a colour.
    static func color(_ value: String) -> (r: Double, g: Double, b: Double, a: Double)? {
        let v = value.lowercased().replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "!important", with: "")
        if let hexRange = v.regexRange("#[0-9a-f]{3,8}") {
            var hex = String(v[hexRange].dropFirst())
            if hex.count == 3 || hex.count == 4 { hex = hex.map { "\($0)\($0)" }.joined() }
            guard hex.count == 6 || hex.count == 8, let n = UInt64(hex, radix: 16) else { return nil }
            if hex.count == 8 {
                return (Double((n >> 24) & 0xFF) / 255, Double((n >> 16) & 0xFF) / 255, Double((n >> 8) & 0xFF) / 255, Double(n & 0xFF) / 255)
            }
            return (Double((n >> 16) & 0xFF) / 255, Double((n >> 8) & 0xFF) / 255, Double(n & 0xFF) / 255, 1)
        }
        if let fr = v.regexRange("rgba?\\([^)]*\\)") {
            let inner = v[fr].drop { $0 != "(" }.dropFirst().dropLast()
            let parts = inner.split(whereSeparator: { $0 == "," || $0 == "/" }).map { String($0) }
            func num(_ s: String, _ scale: Double) -> Double? {
                s.hasSuffix("%") ? Double(s.dropLast()).map { $0 / 100 } : Double(s).map { $0 / scale }
            }
            guard parts.count >= 3, let r = num(parts[0], 255), let g = num(parts[1], 255), let b = num(parts[2], 255) else { return nil }
            let a = parts.count > 3 ? (num(parts[3], 1) ?? 1) : 1
            return (r, g, b, a)
        }
        if v.regexRange("(^|[^a-z])transparent") != nil { return (0, 0, 0, 0) }
        if v.regexRange("(^|[^a-z])white($|[^a-z])") != nil { return (1, 1, 1, 1) }
        if v.regexRange("(^|[^a-z])black($|[^a-z])") != nil { return (0, 0, 0, 1) }
        return nil
    }

    /// A text colour that stands out: not grey, black or white.
    static func isAccent(_ c: (r: Double, g: Double, b: Double, a: Double)) -> Bool {
        let hi = max(c.r, c.g, c.b), lo = min(c.r, c.g, c.b)
        return c.a >= 0.5 && hi - lo >= 0.25 && hi >= 0.3
    }

    /// A background that marks a box: not white or near-white, not see-through.
    static func isPanel(_ c: (r: Double, g: Double, b: Double, a: Double)) -> Bool {
        let hi = max(c.r, c.g, c.b), lo = min(c.r, c.g, c.b)
        return c.a >= 0.2 && (hi - lo >= 12.0 / 255 || (c.r + c.g + c.b) / 3 < 240.0 / 255)
    }

    /// The background colour from `bgcolor` or the style's background / background-color.
    static func background(_ tok: String, css: String) -> (r: Double, g: Double, b: Double, a: Double)? {
        if let v = cssValue("background-color", in: css) ?? cssValue("background", in: css), let c = color(v) { return c }
        if let v = attribute("bgcolor", in: tok), let c = color(v.hasPrefix("#") || v.count != 6 ? v : "#" + v) { return c }
        return nil
    }

    /// A border all round (`border: 1px solid …`), not only one side and not `none`/`0`.
    static func hasBorder(_ css: String) -> Bool {
        guard let v = cssValue("border", in: css) else { return false }
        if v.hasPrefix("none") || v.hasPrefix("0") && v.regexRange("^0(px)?($|[a-z#]*$|none)") != nil { return false }
        return v.regexRange("(solid|dashed|dotted|double)") != nil && v.regexRange("^(0|0px)(solid|dashed)") == nil
    }

    private struct TableState {
        var data: Bool
        var rows: [[[RichRun]]] = []
        var row: [[RichRun]]?
        var cell: [RichRun]?
        var header = false
        var firstRowAllTh = true
    }

    private struct Parser {
        var blocks: [RichBlock] = []
        var images: [MessageParser.InlineImage] = []
        var line: [RichRun] = []
        var stack: [Open] = []
        /// List nesting: ordered or not, and the next number.
        var lists: [(ordered: Bool, next: Int)] = []
        var pendingBullet: (Int, String)?
        var tables: [TableState] = []
        var pre = 0
        /// Where the outermost `<pre>` began in `blocks` (its blocks become one code block when it closes).
        var preStart: Int?
        var quoteMarker: Int?
        /// The email's CSS turns off paragraph margins (Outlook: `P {margin-bottom:0}`, `p.MsoNormal {margin:0}`).
        var tightParagraphs = false
        /// The same, from a style that only came with the quoted history (an Outlook email quoted under a Gmail
        /// reply): it applies from the quote on, not to the reply above it.
        var tightQuoted = false
        /// A non-breaking space since the last line: an "empty" paragraph that still draws a blank line.
        var sawNbsp = false

        var style: Style { stack.last?.style ?? Style() }
        /// The data table whose cell is open: text goes into that cell (a table nested in it is read as text).
        var cellTable: Int? { tables.lastIndex { $0.data && $0.cell != nil } }
        /// The HTML being read and where the current tag ends: a table looks ahead at its first row.
        var source: NSString = ""
        var pos = 0

        mutating func run(_ html: String) {
            func tight(_ css: String) -> Bool {
                css.regexRange("(?is)(^|[},\\s])p(\\.msonormal)?\\s*(,[^{]*)?\\{[^}]*margin(-bottom)?\\s*:\\s*0") != nil
            }
            let quoteAt = html.regexRange("(?i)class=[\"']?[^\"'>]*gmail_quote|id=[\"']?(divRplyFwdMsg|appendonsend)|<blockquote")?.lowerBound
            tightParagraphs = tight(Self.styleBlocks(quoteAt.map { String(html[..<$0]) } ?? html))
            tightQuoted = quoteAt.map { tight(Self.styleBlocks(String(html[$0...]))) } ?? false
            var s = html.regexReplacing("(?is)<(script|style|head|title)[^>]*>.*?</\\1>", with: "")
            s = s.regexReplacing("(?s)<!--.*?-->", with: "")
            guard let re = CachedRegex.get("<[!/]?[a-zA-Z][^>]*>|[^<]+|<") else { return }
            let ns = s as NSString
            source = ns
            for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
                let tok = ns.substring(with: m.range)
                pos = m.range.location + m.range.length
                if tok.hasPrefix("<") && tok.utf16.count > 1 { tag(tok) } else { text(tok) }
            }
        }

        static func styleBlocks(_ html: String) -> String {
            guard let re = CachedRegex.get("(?is)<style[^>]*>(.*?)</style>") else { return "" }
            let ns = html as NSString
            return re.matches(in: html, range: NSRange(location: 0, length: ns.length))
                .map { ns.substring(with: $0.range(at: 1)) }.joined(separator: "\n")
        }

        mutating func finish() -> [RichBlock] {
            while !tables.isEmpty { closeTable() }
            flush()
            var mark = quoteMarker.map { min($0, blocks.count) }
            // At most one blank in a row, none at either end.
            var out: [RichBlock] = []
            var newMark: Int?
            for (i, b) in blocks.enumerated() {
                if i == mark { newMark = out.count }
                if b == .blank && (out.last == nil || out.last == .blank) { continue }
                out.append(b)
            }
            if mark == blocks.count { newMark = out.count }
            while out.last == .blank { out.removeLast() }
            mark = newMark.map { min($0, out.count) }
            let merged = mergeIcons(out, mark: mark)
            quoteMarker = merged.mark
            // Cards are tidied only when no quote cut points into the list (the frame unwrap would move it).
            if merged.mark == nil || merged.mark! >= merged.blocks.count {
                let tidy = Self.tidyCards(merged.blocks)
                if merged.mark != nil { quoteMarker = tidy.count }
                return tidy
            }
            return merged.blocks
        }

        /// Small images (icons, 48 px or less by their tags) with only blank lines between them share one row.
        func mergeIcons(_ blocks: [RichBlock], mark: Int?) -> (blocks: [RichBlock], mark: Int?) {
            func small(_ ids: [Int]) -> Bool {
                ids.allSatisfy { i in max(images[i].width ?? 999, images[i].height ?? 999) <= 48 }
            }
            var out: [RichBlock] = []
            var newMark: Int?
            var pendingBlanks = 0
            for (i, b) in blocks.enumerated() {
                if i == mark {
                    if pendingBlanks > 0 { out.append(.blank); pendingBlanks = 0 }
                    newMark = out.count
                }
                if b == .blank { pendingBlanks += 1; continue }
                if newMark != out.count || i != mark,
                   case .images(let ids) = b, small(ids),
                   let lastIndex = out.indices.last, case .images(let prev) = out[lastIndex], small(prev) {
                    out[lastIndex] = .images(prev + ids)
                    pendingBlanks = 0
                    continue
                }
                if pendingBlanks > 0 { out.append(.blank) }
                pendingBlanks = 0
                out.append(b)
            }
            if mark == blocks.count { newMark = out.count }
            return (out, newMark)
        }

        // MARK: text

        mutating func text(_ raw: String) {
            var t = MessageParser.decodeEntities(raw)
            if t.contains("\u{00A0}") || raw.regexRange("&(nbsp|#160|#xa0);", caseInsensitive: true) != nil { sawNbsp = true }
            t = t.regexReplacing("[\\u00A0\\u200B\\u200C\\u200D\\u2060\\uFEFF]", with: " ")
            if pre == 0 {
                t = t.regexReplacing("\\s+", with: " ")
            }
            if pre > 0 {
                let parts = t.components(separatedBy: "\n")
                for (i, part) in parts.enumerated() {
                    if i > 0 { lineBreak() }
                    append(part)
                }
                return
            }
            append(t)
        }

        mutating func append(_ t: String) {
            guard !t.isEmpty else { return }
            let st = style
            let run = RichRun(t, bold: st.bold, italic: st.italic, underline: st.underline, link: st.link,
                              large: st.large, accent: st.accent, button: st.button)
            if let ti = cellTable {
                add(run, to: &tables[ti].cell!)
                return
            }
            add(run, to: &line)
        }

        func add(_ run: RichRun, to runs: inout [RichRun]) {
            var run = run
            // A line doesn't start with a space; spaces don't double across runs. Preformatted text keeps them.
            if pre == 0, runs.isEmpty || runs.last?.text.hasSuffix(" ") == true || runs.last?.text.hasSuffix("\n") == true {
                while run.text.hasPrefix(" ") { run.text.removeFirst() }
            }
            guard !run.text.isEmpty else { return }
            if let last = runs.last, last.sameStyle(run) { runs[runs.count - 1].text += run.text } else { runs.append(run) }
        }

        // MARK: lines and blocks

        mutating func lineBreak() {
            if let ti = cellTable {
                tables[ti].cell!.append(RichRun("\n"))
                return
            }
            if trimmed(line).isEmpty && pendingBullet == nil { blocks.append(.blank) } else { flush() }
        }

        func trimmed(_ runs: [RichRun]) -> [RichRun] {
            var r = runs
            while let last = r.last {
                let t = last.text.regexReplacing("\\s+$", with: "")
                if t.isEmpty { r.removeLast(); continue }
                r[r.count - 1].text = t
                break
            }
            return r
        }

        mutating func flush(gap: Bool = false) {
            // Inside a table cell a block ends with a line break in the cell.
            if let ti = cellTable {
                if let last = tables[ti].cell!.last, !last.text.hasSuffix("\n") { tables[ti].cell!.append(RichRun("\n")) }
                return
            }
            let runs = trimmed(line)
            line = []
            if !runs.isEmpty { sawNbsp = false }
            let icons = runs.compactMap(\.image)
            if !icons.isEmpty, pendingBullet == nil,
               runs.allSatisfy({ $0.image != nil || $0.text.trimmingCharacters(in: .whitespaces).isEmpty }) {
                if case .images(let row)? = blocks.last { blocks[blocks.count - 1] = .images(row + icons) } else { blocks.append(.images(icons)) }
            } else if !runs.isEmpty {
                if let (level, marker) = pendingBullet {
                    blocks.append(.bullet(level: level, marker: marker, runs: runs))
                    pendingBullet = nil
                } else {
                    blocks.append(.text(runs))
                }
            }
            if gap { blocks.append(.blank) }
        }

        /// The blocks since a box opened become a card when they hold text. An empty thin box is a divider; a box
        /// of one short link is a button; a box that holds a single card is merged into it. Quoted history inside
        /// keeps the blocks flat, so the short view can cut there.
        mutating func wrapCard(_ m: CardMark) {
            guard m.start <= blocks.count else { return }
            if let q = quoteMarker, q > m.start, q < blocks.count { return }
            let markAtEnd = quoteMarker.map { $0 >= blocks.count } ?? false
            var inner = Array(blocks[m.start...])
            while inner.first == .blank { inner.removeFirst() }
            while inner.last == .blank { inner.removeLast() }
            func textual(_ b: RichBlock) -> Bool {
                switch b {
                case .images, .blank, .rule: return false
                default: return !RichDocument.line(b).trimmingCharacters(in: .whitespaces).isEmpty
                }
            }
            defer { if markAtEnd { quoteMarker = blocks.count } }
            if inner.isEmpty {
                blocks.removeSubrange(m.start...)
                if m.thin && m.tinted && blocks.last != .rule { blocks.append(.rule) }
                return
            }
            guard inner.contains(where: textual) else { return }
            if inner.count == 1, case .text(let runs) = inner[0], let link = runs.first(where: { $0.link != nil })?.link,
               runs.allSatisfy({ $0.link == link || ($0.image == nil && $0.text.trimmingCharacters(in: .whitespaces).isEmpty) }),
               RichDocument.line(inner[0]).count <= 40 {
                blocks.removeSubrange(m.start...)
                blocks.append(.text(runs.map { var r = $0; r.button = true; return r }))
                return
            }
            blocks.removeSubrange(m.start...)
            if inner.count == 1, case .card(var c) = inner[0] {
                c.tinted = c.tinted || m.tinted
                c.outlined = c.outlined || m.outlined
                c.centered = c.centered || m.centered
                blocks.append(.card(c))
            } else {
                blocks.append(.card(RichCard(blocks: inner, tinted: m.tinted, outlined: m.outlined, centered: m.centered)))
            }
        }

        /// A card round all of the content is the email's frame, not a card; cards in cards in cards are flattened.
        static func tidyCards(_ blocks: [RichBlock], depth: Int = 0) -> [RichBlock] {
            let content = blocks.filter { $0 != .blank }
            if depth == 0, content.count == 1, case .card(let c) = content[0] { return tidyCards(c.blocks, depth: 0) }
            var out: [RichBlock] = []
            for b in blocks {
                guard case .card(var c) = b else { out.append(b); continue }
                if depth >= 1 {
                    // Third level: its blocks in place.
                    let inner = tidyCards(c.blocks, depth: depth + 1)
                    if depth >= 2 { out.append(contentsOf: inner); continue }
                    c.blocks = inner
                } else {
                    c.blocks = tidyCards(c.blocks, depth: depth + 1)
                }
                out.append(.card(c))
            }
            return out
        }

        mutating func markQuote() {
            if quoteMarker == nil {
                flush()
                quoteMarker = blocks.count
            }
        }

        // MARK: tags

        mutating func tag(_ tok: String) {
            if tok.hasPrefix("<!") { return }
            let closing = tok.hasPrefix("</")
            guard let nameRange = tok.regexRange("[a-zA-Z][a-zA-Z0-9]*") else { return }
            let name = tok[nameRange].lowercased()
            let selfClosing = tok.hasSuffix("/>")
            if closing { close(name); return }
            open(name, tok, selfClosing: selfClosing)
        }

        mutating func open(_ name: String, _ tok: String, selfClosing: Bool) {
            let css = (RichText.attribute("style", in: tok) ?? "").lowercased().replacingOccurrences(of: " ", with: "")
            let inlineBlock = ["div", "p", "section", "header", "footer"].contains(name) && css.contains("display:inline")
            let cls = (RichText.attribute("class", in: tok) ?? "").lowercased()
            let id = (RichText.attribute("id", in: tok) ?? "").lowercased()
            if cls.contains("gmail_quote") || cls.contains("moz-cite-prefix") || id == "divrplyfwdmsg" || id == "appendonsend"
                || (name == "blockquote" && (RichText.attribute("type", in: tok) ?? "").lowercased() == "cite") {
                markQuote()
            }
            switch name {
            case "br": lineBreak(); return
            case "hr":
                flush()
                if cellTable == nil { blocks.append(.rule) }
                return
            case "img": image(tok); return
            case "meta", "link", "input", "col", "wbr", "area", "base", "source": return
            case "p", "div", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "center", "section", "article", "header", "footer",
                 "address", "main", "nav", "aside":
                if !inlineBlock { flush() }
            case "pre":
                flush()
                if pre == 0, cellTable == nil { preStart = blocks.count }
                pre += 1
            case "ul", "ol":
                flush()
                lists.append((name == "ol", 1))
            case "li":
                flush()
                // An unclosed <li> before this one ends here.
                if let i = stack.lastIndex(where: { $0.name == "li" }), !stack[i...].contains(where: { $0.name == "ul" || $0.name == "ol" }) {
                    stack.removeSubrange(i...)
                }
                let level = max(0, lists.count - 1)
                if let last = lists.last {
                    pendingBullet = (level, last.ordered ? "\(last.next)." : (level == 0 ? "•" : "◦"))
                    lists[lists.count - 1].next += 1
                } else {
                    pendingBullet = (0, "•")
                }
            case "table": openTable(tok)
            case "tr": openRow()
            case "td", "th": openCell(header: name == "th")
            default: break
            }
            guard !selfClosing else { return }
            var st = style
            switch name {
            case "h1", "h2", "h3": st.bold = true; st.large = true
            case "b", "strong", "h4", "h5", "h6", "th": st.bold = true
            case "center": st.center = true
            case "i", "em", "cite": st.italic = true
            case "u", "ins": st.underline = true
            case "a": if let href = RichText.attribute("href", in: tok), !href.isEmpty, !href.lowercased().hasPrefix("javascript:") { st.link = href }
            default: break
            }
            if !css.isEmpty {
                if css.regexRange("font-weight:(bold|bolder|[6-9]00)") != nil { st.bold = true }
                if css.regexRange("font-weight:(normal|[1-4]00)") != nil { st.bold = false }
                if css.contains("font-style:italic") { st.italic = true }
                if css.regexRange("text-decoration[a-z-]*:[^;]*underline") != nil { st.underline = true }
                if let size = RichText.cssValue("font-size", in: css) {
                    if let px = Double(size.replacingOccurrences(of: "px", with: "")), size.hasSuffix("px") { st.large = px >= 18 }
                    else if let pt = Double(size.replacingOccurrences(of: "pt", with: "")), size.hasSuffix("pt") { st.large = pt >= 13.5 }
                    else if size.hasPrefix("x-large") || size.hasPrefix("xx-large") || size.hasPrefix("larger") { st.large = true }
                    else if size.hasSuffix("em") || size.hasSuffix("rem"), let em = Double(size.replacingOccurrences(of: "rem", with: "").replacingOccurrences(of: "em", with: "")) { st.large = em >= 1.25 }
                }
                if let c = RichText.cssValue("color", in: css).flatMap(RichText.color) { st.accent = RichText.isAccent(c) }
                if let align = RichText.cssValue("text-align", in: css) { st.center = align.hasPrefix("center") }
                if name == "a", st.link != nil, let bg = RichText.background(tok, css: css), RichText.isPanel(bg) { st.button = true }
            }
            if let align = RichText.attribute("align", in: tok)?.lowercased(), ["td", "th", "tr", "div", "p", "table"].contains(name), name != "table" {
                st.center = align == "center"
            }
            if name == "font", let size = Int(RichText.attribute("size", in: tok) ?? ""), size >= 5 { st.large = true }
            if name == "font", let c = RichText.attribute("color", in: tok).flatMap(RichText.color) { st.accent = RichText.isAccent(c) }
            // A box with a background or a border may become a card (not inside a data table's cell).
            var card: CardMark?
            if cellTable == nil, !inlineBlock,
               ["div", "td", "th", "table", "section", "article", "header", "footer", "main", "center", "aside", "p"].contains(name) {
                let tinted = RichText.background(tok, css: css).map(RichText.isPanel) ?? false
                let outlined = RichText.hasBorder(css)
                if tinted || outlined {
                    let thin = css.regexRange("(^|;)height:[0-2](px)?(;|$)") != nil
                    card = CardMark(start: blocks.count, tinted: tinted, outlined: outlined, centered: st.center, thin: thin)
                }
            }
            var gap = false
            if name == "p" {
                let inline = (RichText.attribute("style", in: tok) ?? "").lowercased().replacingOccurrences(of: " ", with: "")
                let noMargin = inline.regexRange("margin(-bottom)?:0([^.0-9]|$)") != nil
                gap = !(tightParagraphs || (quoteMarker != nil && tightQuoted) || cls.contains("msonormal") || noMargin)
            }
            if name == "p" || name == "div" { sawNbsp = false }
            stack.append(Open(name: name, style: st, gap: gap, inline: inlineBlock, card: card))
        }

        mutating func close(_ name: String) {
            guard let i = stack.lastIndex(where: { $0.name == name }) else {
                // `</p>` without its `<p>` still ends a paragraph.
                if name == "p" { flush() }
                return
            }
            let opened = stack[i]
            stack.removeSubrange(i...)
            if opened.inline { return }
            defer { if let card = opened.card, cellTable == nil { wrapCard(card) } }
            // An "empty" paragraph or div holding only a non-breaking space draws a blank line.
            if (name == "p" || name == "div"), cellTable == nil, trimmed(line).isEmpty, pendingBullet == nil, sawNbsp {
                sawNbsp = false
                if blocks.last != .blank { blocks.append(.blank) }
                return
            }
            switch name {
            case "p":
                flush(gap: opened.gap)
            case "h1", "h2", "h3", "h4", "h5", "h6":
                flush(gap: true)
            case "div", "blockquote", "center", "section", "article", "header", "footer", "address", "li", "main", "nav", "aside":
                flush()
            case "pre":
                flush()
                pre = max(0, pre - 1)
                if pre == 0, let start = preStart, start <= blocks.count {
                    preStart = nil
                    var lines: [String] = blocks[start...].compactMap {
                        switch $0 {
                        case .text(let runs): return runs.map(\.text).joined()
                        case .blank: return ""
                        default: return nil
                        }
                    }
                    while lines.first?.isEmpty == true { lines.removeFirst() }
                    while lines.last?.isEmpty == true { lines.removeLast() }
                    blocks.removeSubrange(start...)
                    if !lines.isEmpty { blocks.append(.code(lines)) }
                }
            case "ul", "ol":
                flush()
                if !lists.isEmpty { lists.removeLast() }
                if lists.isEmpty { blocks.append(.blank) }
            case "td", "th": closeCell()
            case "tr": closeRow()
            case "table": closeTable()
            default: break
            }
        }

        mutating func image(_ tok: String) {
            guard let name = MessageParser.imageName(tok) else { return }
            images.append(MessageParser.InlineImage(src: RichText.attribute("src", in: tok) ?? "", name: name,
                                                    width: MessageParser.pixels("width", in: tok),
                                                    height: MessageParser.pixels("height", in: tok)))
            let i = images.count - 1
            // An icon (40 px or less by its tag) stays in the line; a line of only icons becomes an image row.
            let img = images[i]
            if img.width != nil || img.height != nil, max(img.width ?? 0, img.height ?? 0) <= 40 {
                let run = RichRun("\u{FFFC}", image: i)
                if let ti = cellTable { tables[ti].cell!.append(run) } else { line.append(run) }
                return
            }
            if cellTable != nil { return }
            flush()
            if case .images(let row)? = blocks.last { blocks[blocks.count - 1] = .images(row + [i]) } else { blocks.append(.images([i])) }
        }

        // MARK: tables

        mutating func openTable(_ tok: String) {
            flush()
            // A data table: its border attribute draws a grid. Inside another data table, read as text. (A table with a
            // CSS border round it is a box, made a card.)
            let border = Int(RichText.attribute("border", in: tok) ?? "0") ?? 0
            let inside = tables.contains { $0.data }
            tables.append(TableState(data: !inside && (border > 0 || cellsDrawGrid())))
        }

        /// Outlook and Word draw a table's grid on its cells (`border="0"` on the table, `border:solid …` on each
        /// cell). A data table too when it has two rows or more and its first row two cells or more, every one with
        /// a border of its own, and no picture or table inside (a row of bordered buttons or pictures stays layout).
        func cellsDrawGrid() -> Bool {
            let rest = source.length - pos
            guard rest > 0 else { return false }
            let ahead = source.substring(with: NSRange(location: pos, length: min(rest, 20_000)))
            guard let end = ahead.range(of: "</tr", options: .caseInsensitive) else { return false }
            let row = String(ahead[..<end.lowerBound])
            let after = ahead[end.upperBound...]
            guard let next = after.range(of: "<tr", options: .caseInsensitive),
                  after.range(of: "</table", options: .caseInsensitive).map({ next.lowerBound < $0.lowerBound }) ?? true else { return false }
            guard row.range(of: "<table", options: .caseInsensitive) == nil, row.range(of: "<img", options: .caseInsensitive) == nil,
                  let re = CachedRegex.get("(?i)<t[dh]\\b[^>]*>") else { return false }
            let ns = row as NSString
            let cells = re.matches(in: row, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
            return cells.count >= 2 && cells.allSatisfy { cell in
                RichText.hasBorder((RichText.attribute("style", in: cell) ?? "").lowercased().replacingOccurrences(of: " ", with: ""))
            }
        }

        mutating func openRow() {
            guard let ti = tables.indices.last else { flush(); return }
            if tables[ti].data {
                if tables[ti].row != nil { closeRow() }
                tables[ti].row = []
            } else {
                flush()
            }
        }

        mutating func openCell(header: Bool) {
            guard let ti = tables.indices.last else { flush(); return }
            if tables[ti].data {
                if tables[ti].cell != nil { closeCell() }
                if tables[ti].row == nil { tables[ti].row = [] }
                tables[ti].cell = []
                if tables[ti].rows.isEmpty && !header { tables[ti].firstRowAllTh = false }
                if header { tables[ti].header = true }
            } else {
                flush()
            }
        }

        mutating func closeCell() {
            guard let ti = tables.indices.last else { flush(); return }
            if tables[ti].data {
                guard let c = tables[ti].cell else { return }
                let cell = trimmed(c)
                tables[ti].row?.append(cell)
                tables[ti].cell = nil
            } else {
                flush()
            }
        }

        mutating func closeRow() {
            guard let ti = tables.indices.last else { flush(); return }
            if tables[ti].data {
                if tables[ti].cell != nil { closeCell() }
                if let r = tables[ti].row, !r.isEmpty { tables[ti].rows.append(r) }
                tables[ti].row = nil
            } else {
                flush()
            }
        }

        mutating func closeTable() {
            guard let t = tables.popLast() else { return }
            guard t.data else { flush(); return }
            var t2 = t
            if t2.cell != nil || t2.row != nil {
                if let c = t2.cell { t2.row = (t2.row ?? []) + [c] }
                if let r = t2.row, !r.isEmpty { t2.rows.append(r) }
            }
            let rows = t2.rows.filter { row in row.contains { !$0.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }
            let columns = rows.map(\.count).max() ?? 0
            let long = rows.contains { $0.contains { $0.map(\.text).joined().count > 300 } }
            if rows.count < 1 || columns < 2 || long {
                // A bordered box around text: just its lines.
                for row in rows { for cell in row { line = cell; flush() } }
                return
            }
            let padded = rows.map { $0 + Array(repeating: [], count: columns - $0.count) }
            blocks.append(.table(rows: padded, header: t2.header && t2.firstRowAllTh))
        }
    }
}

/// Where quoted history starts in a body's lines (shared by the plain and the rich text view).
public enum QuoteCut {
    public static func find(_ lines: [String]) -> (line: Int?, count: Int) {
        func trim(_ s: String) -> String { s.trimmingCharacters(in: .whitespaces) }
        for (i, line) in lines.enumerated() {
            let t = trim(line)
            if t.regexRange("^On .+wrote:$") != nil { return (i, 1) }
            if t.hasPrefix("On "), i + 1 < lines.count, trim(lines[i + 1]).hasSuffix("wrote:") { return (i, 1) }
            if t.hasPrefix("-----Original Message") { return (i, 1) }
            // Outlook's line of underscores, when a "From:" header follows (a signature's rule doesn't count).
            if t.count >= 20, t.allSatisfy({ $0 == "_" }),
               lines[(i + 1)...].lazy.map(trim).filter({ !$0.isEmpty }).prefix(2).contains(where: { $0.hasPrefix("From:") }) {
                return (i, 1)
            }
            // Outlook: "From: …" with "Sent:" or "Date:" on one of the next lines.
            if t.hasPrefix("From:"), lines[(i + 1)..<min(lines.count, i + 5)].contains(where: { trim($0).hasPrefix("Sent:") || trim($0).hasPrefix("Date:") }) {
                return (i, 1)
            }
            if t.hasPrefix(">"), lines[i...].allSatisfy({ trim($0).isEmpty || trim($0).hasPrefix(">") }) { return (i, 1) }
        }
        return (nil, 0)
    }

    /// How many earlier messages quoted lines hold (their reply headers).
    public static func headers(_ lines: [String]) -> Int {
        var n = 0
        for (i, l) in lines.enumerated() {
            let t = l.trimmingCharacters(in: .whitespaces)
            if t.regexRange("wrote:\\s*$") != nil || t.hasPrefix("-----Original") { n += 1; continue }
            if t.hasPrefix("From:"), lines[(i + 1)..<min(lines.count, i + 5)].contains(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("Sent:") || $0.trimmingCharacters(in: .whitespaces).hasPrefix("Date:") }) { n += 1 }
        }
        return n
    }
}
