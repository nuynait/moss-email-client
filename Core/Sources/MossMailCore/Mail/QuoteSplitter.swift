import Foundation

/// Splits a plain-text body into what was written and the quoted history below it.
public enum QuoteSplitter {
    public static func split(_ body: String) -> (visible: String, hiddenMessages: Int) {
        var text = body.contains("\r\n") ? body.replacingOccurrences(of: "\r\n", with: "\n") : body
        guard let cut = text.withUTF8({ cut(in: $0) }) else { return (squeeze(text.components(separatedBy: "\n")[...]), 0) }
        let at = text.utf8.index(text.utf8.startIndex, offsetBy: cut)
        let hidden = text[at...].components(separatedBy: "\n")
        let count = max(1, hidden.filter { line in
            line.hasPrefix("-----Original") || line.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("wrote:")
        }.count)
        return (squeeze((cut == 0 ? "" : String(text[..<text.index(before: at)])).components(separatedBy: "\n")[...]), count)
    }

    /// At most one blank line in a row; no blank lines at either end.
    public static func squeeze(_ lines: ArraySlice<String>) -> String {
        var out: [String] = []
        for line in lines {
            let blank = line.trimmingCharacters(in: .whitespaces).isEmpty
            if blank && (out.last?.isEmpty ?? true) { continue }
            out.append(blank ? "" : line)
        }
        while out.last?.isEmpty == true { out.removeLast() }
        return out.joined(separator: "\n")
    }

    /// Where the quoted history begins (the first byte of its first line): a reply header ("On … wrote:", also over two
    /// lines), Outlook's rule or "Original Message", or a block of `>` lines that runs to the end. Works on the bytes:
    /// the search counts inside thousands of emails with it.
    public static func cut(in b: UnsafeBufferPointer<UInt8>) -> Int? {
        let n = b.count
        /// A line without the spaces around it.
        func trimmed(_ from: Int, _ to: Int) -> (Int, Int) {
            var s = from, e = to
            while s < e {
                if b[s] == 0x20 || b[s] == 0x09 || b[s] == 0x0D { s += 1 } else if b[s] == 0xC2, s + 1 < e, b[s + 1] == 0xA0 { s += 2 } else { break }
            }
            while e > s {
                if b[e - 1] == 0x20 || b[e - 1] == 0x09 || b[e - 1] == 0x0D { e -= 1 }
                else if b[e - 1] == 0xA0, e - 2 >= s, b[e - 2] == 0xC2 { e -= 2 } else { break }
            }
            return (s, e)
        }
        func begins(_ s: Int, _ e: Int, _ with: StaticString) -> Bool {
            e - s >= with.utf8CodeUnitCount && memcmp(b.baseAddress! + s, with.utf8Start, with.utf8CodeUnitCount) == 0
        }
        func ends(_ s: Int, _ e: Int, _ with: StaticString) -> Bool {
            e - s >= with.utf8CodeUnitCount && memcmp(b.baseAddress! + e - with.utf8CodeUnitCount, with.utf8Start, with.utf8CodeUnitCount) == 0
        }
        func lineEnd(_ from: Int) -> Int {
            guard from < n, let p = memchr(b.baseAddress! + from, 0x0A, n - from) else { return n }
            return UnsafeRawPointer(p) - UnsafeRawPointer(b.baseAddress!)
        }
        guard n > 0 else { return nil }
        // The `>` lines at the end, from the bottom up: blank lines among them belong to them.
        var quotes: Int?
        var end = n
        while true {
            var start = end
            while start > 0, b[start - 1] != 0x0A { start -= 1 }
            let (s, e) = trimmed(start, end)
            if s < e {
                guard b[s] == 0x3E else { break }
                quotes = start
            }
            if start == 0 { break }
            end = start - 1
        }
        var at = 0
        while at <= n {
            if at == quotes { return at }
            let stop = lineEnd(at)
            let (s, e) = trimmed(at, stop)
            if s < e {
                switch b[s] {
                case 0x4F: // O
                    if begins(s, e, "On ") {
                        if ends(s, e, "wrote:") { return at }
                        if stop < n {
                            let (s2, e2) = trimmed(stop + 1, lineEnd(stop + 1))
                            if ends(s2, e2, "wrote:") { return at }
                        }
                    }
                case 0x2D: if begins(s, e, "-----Original Message") { return at } // -
                case 0x5F: if begins(s, e, "________________________________") { return at } // _
                default: break
                }
            }
            if stop >= n { break }
            at = stop + 1
        }
        return nil
    }
}
