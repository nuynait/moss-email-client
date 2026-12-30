import Foundation

/// The draft body format (DESIGN.md §11): paragraphs separated by blank lines, fenced code blocks, inline code,
/// bare URLs, `- ` bullet lists and `>` quotes. Nothing else is interpreted.
public enum MarkdownLite {
    public enum Block: Equatable {
        /// Lines of one paragraph. A line break inside a paragraph is kept (a signature, an address).
        case paragraph([String])
        case code(language: String?, lines: [String])
        case list([String])
        case quote([String])
    }

    /// One line that says what a draft is about: its first line, with a short greeting ("Hi Dave,") joined to the
    /// line after it.
    public static func gist(_ text: String) -> String {
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("```") }
        guard let first = lines.first else { return "" }
        if first.count <= 24, first.hasSuffix(",") || first.hasSuffix("!"), lines.count > 1 { return first + " " + lines[1] }
        return first
    }

    public static func blocks(_ text: String) -> [Block] {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var blocks: [Block] = []
        var i = 0
        var paragraph: [String] = []
        var list: [String] = []
        var quote: [String] = []

        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph)); paragraph = [] }
            if !list.isEmpty { blocks.append(.list(list)); list = [] }
            if !quote.isEmpty { blocks.append(.quote(quote)); quote = [] }
        }

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                flush()
                let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var code: [String] = []
                i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    code.append(lines[i])
                    i += 1
                }
                blocks.append(.code(language: lang.isEmpty ? nil : lang, lines: code))
                i += 1
                continue
            }
            if trimmed.isEmpty {
                flush()
            } else if let item = listItem(line) {
                if !paragraph.isEmpty || !quote.isEmpty { flush() }
                list.append(item)
            } else if trimmed.hasPrefix(">") {
                if !paragraph.isEmpty || !list.isEmpty { flush() }
                var q = String(trimmed.dropFirst())
                if q.hasPrefix(" ") { q.removeFirst() }
                quote.append(q)
            } else if !list.isEmpty, line.hasPrefix("  ") {
                // A list item's continuation line.
                list[list.count - 1] += " " + trimmed
            } else {
                if !list.isEmpty || !quote.isEmpty { flush() }
                paragraph.append(line.trimmingTrailingWhitespace)
            }
            i += 1
        }
        flush()
        return blocks
    }

    /// `- item`, `* item` or `+ item` → `item`.
    static func listItem(_ line: String) -> String? {
        let t = line.drop { $0 == " " }
        guard let first = t.first, "-*+".contains(first), t.dropFirst().first == " " else { return nil }
        return String(t.dropFirst(2)).trimmingCharacters(in: .whitespaces)
    }

    public struct Summary: Equatable {
        public var paragraphs: Int
        public var codeBlocks: Int
        public var firstCode: [String]?
        /// The paragraph before the first code block (for the Send confirm preview).
        public var beforeCode: String?
    }

    public static func summary(_ text: String) -> Summary {
        let b = blocks(text)
        var s = Summary(paragraphs: 0, codeBlocks: 0, firstCode: nil, beforeCode: nil)
        var last: String?
        for block in b {
            switch block {
            case .paragraph(let lines):
                s.paragraphs += 1
                last = lines.joined(separator: " ")
            case .code(_, let lines):
                s.codeBlocks += 1
                if s.firstCode == nil { s.firstCode = lines; s.beforeCode = last }
            case .list, .quote:
                s.paragraphs += 1
            }
        }
        return s
    }

    // MARK: HTML (Gmail-safe: inline styles only)

    static let mono = "SFMono-Regular,Menlo,Consolas,'Liberation Mono',monospace"
    static let preStyle = "margin:12px 0;padding:12px 14px;background:#f6f8fa;border:1px solid #d0d7de;border-radius:6px;"
        + "overflow-x:auto;font-family:\(mono);font-size:13px;line-height:1.45;color:#1f2328;white-space:pre"
    static let codeStyle = "padding:1px 5px;background:#eff1f3;border-radius:4px;font-family:\(mono);font-size:90%"

    public static func html(_ text: String) -> String {
        var out = ""
        for block in blocks(text) {
            switch block {
            case .paragraph(let lines):
                out += "<p style=\"margin:0 0 12px\">" + lines.map(inline).joined(separator: "<br>") + "</p>\n"
            case .code(_, let lines):
                out += "<pre style=\"\(preStyle)\"><code>" + lines.map(escape).joined(separator: "\n") + "</code></pre>\n"
            case .list(let items):
                out += "<ul style=\"margin:0 0 12px;padding-left:22px\">"
                    + items.map { "<li>" + inline($0) + "</li>" }.joined() + "</ul>\n"
            case .quote(let lines):
                out += "<blockquote style=\"margin:0 0 12px;padding-left:12px;border-left:3px solid #d0d7de;color:#57606a\">"
                    + lines.map(inline).joined(separator: "<br>") + "</blockquote>\n"
            }
        }
        return "<div dir=\"ltr\">\n" + out + "</div>"
    }

    /// The text/plain part: as written (paragraphs are single lines already), fences kept.
    public static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n").map(\.trimmingTrailingWhitespace).joined(separator: "\n")
            .trimmingCharacters(in: .newlines)
    }

    /// Inline code spans, bare URLs, everything else escaped. An unmatched backtick stays literal.
    static func inline(_ s: String) -> String {
        let parts = s.components(separatedBy: "`")
        var out = ""
        for (i, part) in parts.enumerated() {
            if i % 2 == 1 {
                out += i < parts.count - 1 ? "<code style=\"\(codeStyle)\">" + escape(part) + "</code>" : "`" + linkify(part)
            } else {
                out += linkify(part)
            }
        }
        return out
    }

    static func linkify(_ s: String) -> String {
        let pattern = #"https?://[^\s<>"]+[^\s<>".,;:!?)\]]"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return escape(s) }
        var out = ""
        var last = s.startIndex
        for m in regex.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
            guard let r = Range(m.range, in: s) else { continue }
            out += escape(String(s[last..<r.lowerBound]))
            let url = escape(String(s[r]))
            out += "<a href=\"\(url)\">\(url)</a>"
            last = r.upperBound
        }
        return out + escape(String(s[last...]))
    }

    public static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}

extension String {
    var trimmingTrailingWhitespace: String {
        var s = self
        while let last = s.last, last == " " || last == "\t" { s.removeLast() }
        return s
    }
}

/// Hard wrap for the Vim editor (DESIGN.md §12): drafts open wrapped at the wrap width and are joined back on save.
///
/// A wrap break is marked by one trailing space on the line before it (as format=flowed does, and as Vim's `gq`
/// leaves it with `formatoptions+=w`). On save only marked breaks are joined; a line the user ended with ↩
/// ("Thanks," / "Robin") has no trailing space and stays its own line. Code blocks are never wrapped or joined.
public enum DraftWrap {
    public static func wrap(_ text: String, width: Int) -> String {
        let lines = text.components(separatedBy: "\n")
        let code = codeLines(lines)
        var out: [String] = []
        for (i, line) in lines.enumerated() {
            if code[i] || line.trimmingCharacters(in: .whitespaces).isEmpty {
                out.append(line)
                continue
            }
            // Only the wrap's own breaks may end in a space (a stray one would join this line to the next on save).
            let line = line.trimmingTrailingWhitespace
            if columns(line) <= width { out.append(line); continue }
            out += wrapLine(line, width: width)
        }
        return out.joined(separator: "\n")
    }

    public static func join(_ text: String, width: Int) -> String {
        let lines = text.components(separatedBy: "\n")
        let code = codeLines(lines)
        var out: [String] = []
        var joinable = false
        var pending: String?
        for (i, line) in lines.enumerated() {
            let blank = line.trimmingCharacters(in: .whitespaces).isEmpty
            if code[i] || blank {
                out.append(line)
                joinable = false
                pending = nil
                continue
            }
            // A trailing space marks a wrap break: the next line continues this one.
            let soft = line.hasSuffix(" ") || line.hasSuffix("\t")
            if joinable, let prev = pending, let rest = continuation(line, after: prev) {
                out[out.count - 1] = prev + " " + rest
            } else {
                out.append(line.trimmingTrailingWhitespace)
            }
            pending = soft ? out[out.count - 1] : nil
            joinable = true
        }
        return out.joined(separator: "\n")
    }

    /// Trailing spaces off every line outside code (Vim with join on save off: the wrap marks go, the breaks stay).
    public static func trimMarks(_ text: String) -> String {
        let lines = text.components(separatedBy: "\n")
        let code = codeLines(lines)
        return lines.enumerated().map { code[$0.offset] ? $0.element : $0.element.trimmingTrailingWhitespace }.joined(separator: "\n")
    }

    /// The text of `line` after the prefix a wrapped continuation of `prev` has. Nil: `line` starts something new.
    static func continuation(_ line: String, after prev: String) -> String? {
        let quote = quotePrefix(prev)
        if !quote.isEmpty {
            guard line.hasPrefix(quote) else { return nil }
            let rest = String(line.dropFirst(quote.count))
            if MarkdownLite.listItem(rest) != nil { return nil }
            return rest.trimmingCharacters(in: .whitespaces)
        }
        if line.trimmingCharacters(in: .whitespaces).hasPrefix(">") || MarkdownLite.listItem(line) != nil { return nil }
        let hanging = hangingIndent(of: prev)
        if hanging > 0 {
            let indent = String(repeating: " ", count: hanging)
            guard line.hasPrefix(indent) else { return nil }
            return line.trimmingCharacters(in: .whitespaces)
        }
        return line.trimmingCharacters(in: .whitespaces)
    }

    static func wrapLine(_ line: String, width: Int) -> [String] {
        let quote = quotePrefix(line)
        let body = String(line.dropFirst(quote.count))
        let first: String
        let next: String
        if let item = MarkdownLite.listItem(body) {
            let marker = String(body.prefix(body.count - item.count))
            first = quote + marker
            next = quote + String(repeating: " ", count: marker.count)
            return fill(item, first: first, next: next, width: width)
        }
        let indent = String(body.prefix { $0 == " " })
        first = quote + indent
        next = quote + indent
        return fill(String(body.dropFirst(indent.count)), first: first, next: next, width: width)
    }

    static func fill(_ text: String, first: String, next: String, width: Int) -> [String] {
        var lines: [String] = []
        var current = first
        var empty = true
        for word in text.split(separator: " ", omittingEmptySubsequences: true) {
            let w = String(word)
            if empty {
                current += w
                empty = false
            } else if columns(current) + 1 + columns(w) <= width {
                current += " " + w
            } else {
                // The trailing space marks the break as a wrap (joined again on save).
                lines.append(current + " ")
                current = next + w
            }
        }
        lines.append(current)
        return lines
    }

    /// `> ` or `> > ` at the start of a quote line.
    static func quotePrefix(_ line: String) -> String {
        var prefix = ""
        var rest = Substring(line)
        while rest.hasPrefix(">") {
            prefix += ">"
            rest = rest.dropFirst()
            if rest.hasPrefix(" ") { prefix += " "; rest = rest.dropFirst() }
        }
        return prefix
    }

    /// The hanging indent of a list item's continuation lines (the marker's width), 0 for other lines.
    static func hangingIndent(of line: String) -> Int {
        if let item = MarkdownLite.listItem(line) { return line.count - item.count }
        let lead = line.prefix { $0 == " " }.count
        return lead >= 2 ? lead : 0
    }

    public static func codeLines(_ lines: [String]) -> [Bool] {
        var inside = false
        return lines.map { line in
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") { inside.toggle(); return true }
            return inside
        }
    }

    /// Display columns: CJK and full-width characters count as two.
    public static func columns(_ s: String) -> Int {
        s.unicodeScalars.reduce(0) { $0 + (wide($1) ? 2 : 1) }
    }

    static func wide(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x1100...0x115F, 0x2E80...0x303E, 0x3041...0x33FF, 0x3400...0x4DBF, 0x4E00...0x9FFF,
             0xA960...0xA97F, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFF60,
             0xFFE0...0xFFE6, 0x20000...0x3FFFD:
            return true
        default:
            return false
        }
    }
}
