import Foundation

/// Finds what was typed in a text (DESIGN.md §47). One matcher for everything: it counts inside the stored emails,
/// and marks the matches on screen, so what is counted is what is marked.
///
/// Upper and lower case, accents, curly quotes and long dashes don't matter, and any run of spaces or line ends is one
/// space. It reads UTF-8 bytes, so the index can be searched without making strings of it.
public struct TextFinder: Sendable, Equatable, Hashable {
    /// What was typed, folded: lower case, no accents, one space between words. More than one for a search of all mail.
    private let needles: [[UInt32]]
    /// Bytes a match can begin with.
    private let starts: [Bool]
    /// Only at the beginning of a word, as the search index finds (`inv` finds invoice, `voice` doesn't).
    public let wordStart: Bool

    /// The text as one piece, anywhere: the find on a page. nil when there is nothing to look for.
    public init?(_ typed: String, wordStart: Bool = false) {
        self.init(any: [typed], wordStart: wordStart)
    }

    /// The words of a search of all mail, for marking them: each word where one begins with it, which is what the
    /// index finds. Gmail's operators (`from:`, `has:`) aren't words of the email.
    public init?(search query: String) {
        self.init(any: SearchQuery.parse(query).marked, wordStart: true)
    }

    init?(any typed: [String], wordStart: Bool) {
        needles = typed.map(Self.folded).filter { !$0.isEmpty }.sorted { $0.count > $1.count }
        guard !needles.isEmpty else { return nil }
        self.wordStart = wordStart
        let first = Set(needles.map { $0[0] })
        // A letter's own two cases, and every byte that begins a longer character (it may fold to it).
        starts = (0..<256).map { b in b < 0x80 ? first.contains(Self.fold(UInt32(b))) : b >= 0xC2 }
    }

    private static func folded(_ typed: String) -> [UInt32] {
        var n: [UInt32] = []
        for u in typed.unicodeScalars {
            let f = fold(u.value)
            if f == 0 { continue }
            if f == 0x20 && (n.last ?? 0x20) == 0x20 { continue }
            n.append(f)
        }
        while n.last == 0x20 { n.removeLast() }
        return n
    }

    /// What it looks for, folded, the longest first: a web page is looked through by a script of the app.
    public var folded: [String] { needles.map { n in String(String.UnicodeScalarView(n.compactMap(Unicode.Scalar.init))) } }

    // MARK: finding

    /// The byte ranges of every match, in order, without overlaps.
    public func ranges(in bytes: UnsafeBufferPointer<UInt8>) -> [Range<Int>] {
        var out: [Range<Int>] = []
        scan(bytes) { out.append($0); return true }
        return out
    }

    public func first(in bytes: UnsafeBufferPointer<UInt8>) -> Range<Int>? {
        var out: Range<Int>?
        scan(bytes) { out = $0; return false }
        return out
    }

    public func count(in bytes: UnsafeBufferPointer<UInt8>) -> Int {
        var n = 0
        scan(bytes) { _ in n += 1; return true }
        return n
    }

    public func ranges(in text: String) -> [Range<String.Index>] {
        guard !text.isEmpty else { return [] }
        var t = text
        let found = t.withUTF8 { ranges(in: $0) }
        guard !found.isEmpty else { return [] }
        let u = text.utf8
        var out: [Range<String.Index>] = []
        out.reserveCapacity(found.count)
        // On from the last one: a long text with many matches isn't walked from its beginning each time.
        var at = u.startIndex, offset = 0
        for r in found {
            let lower = u.index(at, offsetBy: r.lowerBound - offset)
            let upper = u.index(lower, offsetBy: r.count)
            out.append(lower..<upper)
            at = upper
            offset = r.upperBound
        }
        return out
    }

    public func count(in text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        var t = text
        return t.withUTF8 { count(in: $0) }
    }

    public func matches(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        var t = text
        return t.withUTF8 { matches($0) }
    }

    public func matches(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        var found = false
        scan(bytes) { _ in found = true; return false }
        return found
    }

    /// Calls `each` with every match until it returns false.
    private func scan(_ b: UnsafeBufferPointer<UInt8>, _ each: (Range<Int>) -> Bool) {
        let n = b.count
        guard n > 0 else { return }
        starts.withUnsafeBufferPointer { starts in
            var i = 0
            next: while i < n {
                guard starts[Int(b[i])] else { i += 1; continue }
                // The longest one first, so a word isn't marked half when another typed word begins the same.
                for needle in needles {
                    if let end = needle.withUnsafeBufferPointer({ match(b, i, $0) }), !wordStart || Self.beginsWord(b, i) {
                        if !each(i..<end) { return }
                        i = end
                        continue next
                    }
                }
                i += b[i] < 0x80 ? 1 : Self.length(b[i])
            }
        }
    }

    /// Where a match that begins at `i` ends.
    private func match(_ b: UnsafeBufferPointer<UInt8>, _ i: Int, _ needle: UnsafeBufferPointer<UInt32>) -> Int? {
        var at = i, k = 0
        while k < needle.count {
            guard at < b.count else { return nil }
            if needle[k] == 0x20 {
                // One typed space is any run of spaces and line ends.
                var seen = false
                while at < b.count {
                    let (s, l) = Self.scalar(b, at)
                    guard Self.fold(s) == 0x20 else { break }
                    seen = true
                    at += l
                }
                guard seen else { return nil }
                k += 1
                continue
            }
            let (s, l) = Self.scalar(b, at)
            let f = Self.fold(s)
            // An accent written on its own, or a character that isn't drawn (a soft hyphen, a zero width space).
            if f == 0, k > 0 { at += l; continue }
            guard f == needle[k] else { return nil }
            at += l
            k += 1
        }
        // An accent after the last letter belongs to it.
        while at < b.count, b[at] >= 0xC2 {
            let (s, l) = Self.scalar(b, at)
            guard Self.isAccent(s) else { break }
            at += l
        }
        return at
    }

    private static func beginsWord(_ b: UnsafeBufferPointer<UInt8>, _ i: Int) -> Bool {
        guard i > 0 else { return true }
        var p = i - 1
        while p > 0, b[p] & 0xC0 == 0x80 { p -= 1 }
        let (s, _) = scalar(b, p)
        if s < 0x80 { return !(isLetter(UInt8(s)) || (s >= 0x30 && s <= 0x39)) }
        guard let u = Unicode.Scalar(s) else { return true }
        // Chinese and Japanese have no spaces: every character may begin a word.
        if isIdeograph(s) { return true }
        return !(u.properties.isAlphabetic || u.properties.numericType != nil)
    }

    // MARK: characters

    private static func isLetter(_ b: UInt8) -> Bool { (b | 0x20) >= 0x61 && (b | 0x20) <= 0x7A }
    private static func isIdeograph(_ s: UInt32) -> Bool { (s >= 0x3040 && s <= 0x30FF) || (s >= 0x3400 && s <= 0x9FFF) || (s >= 0x20000 && s <= 0x3FFFF) }
    private static func isAccent(_ s: UInt32) -> Bool { s >= 0x0300 && s <= 0x036F }

    @inline(__always) private static func length(_ lead: UInt8) -> Int { lead < 0x80 ? 1 : (lead < 0xE0 ? 2 : (lead < 0xF0 ? 3 : 4)) }

    /// The character at `i` and its length in bytes. A cut or broken character reads as one that matches nothing.
    @inline(__always) private static func scalar(_ b: UnsafeBufferPointer<UInt8>, _ i: Int) -> (UInt32, Int) {
        let c = b[i]
        if c < 0x80 { return (UInt32(c), 1) }
        let l = length(c)
        guard c >= 0xC2, i + l <= b.count else { return (0xFFFD, 1) }
        var v = UInt32(c) & (l == 2 ? 0x1F : (l == 3 ? 0x0F : 0x07))
        for k in 1..<l {
            guard b[i + k] & 0xC0 == 0x80 else { return (0xFFFD, 1) }
            v = v << 6 | UInt32(b[i + k] & 0x3F)
        }
        return (v, l)
    }

    /// How a character is compared. 0: it doesn't count (an accent on its own, a character that isn't drawn).
    @inline(__always) static func fold(_ s: UInt32) -> UInt32 {
        if s < 0x80 {
            if s >= 0x41 && s <= 0x5A { return s | 0x20 }
            return s == 0x09 || s == 0x0A || s == 0x0B || s == 0x0C || s == 0x0D ? 0x20 : s
        }
        return foldWide(s)
    }

    private static func foldWide(_ s: UInt32) -> UInt32 {
        switch s {
        // U+FFFC is where a picture stands in a line: the words around it are found with and without the picture.
        case 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFFFC: return 0x20
        case 0xAD, 0x034F, 0x200B...0x200F, 0x2060, 0xFE00...0xFE0F, 0xFEFF: return 0
        case 0x0300...0x036F: return 0
        case 0x2018, 0x2019, 0x201A, 0x201B, 0x2032, 0x02BC: return 0x27
        case 0x201C, 0x201D, 0x201E, 0x201F, 0x2033: return 0x22
        case 0x2010...0x2015, 0x2212: return 0x2D
        case 0xFF01...0xFF5E: return fold(s - 0xFEE0)
        case 0x3400...0xD7FF: return s
        default: break
        }
        if s < 0x3000 { return s < UInt32(table.count) ? table[Int(s)] : computed(s) }
        return computed(s)
    }

    /// Latin, Greek and Cyrillic letters with their case and accents taken off, worked out once.
    private static let table: [UInt32] = (0..<0x0530).map { computed(UInt32($0)) }

    private static func computed(_ s: UInt32) -> UInt32 {
        guard let u = Unicode.Scalar(s) else { return s }
        let plain = String(Character(u)).folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        return plain.unicodeScalars.first.map(\.value) ?? s
    }
}
