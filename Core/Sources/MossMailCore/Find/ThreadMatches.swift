import Foundation

/// How many times a text is in the emails of one thread (DESIGN.md §47).
///
/// A reply carries the emails before it, so the same sentence can stand in a thread ten times. It counts once, where it
/// was written: a match in quoted text counts only when its line isn't in an email of the thread (a forwarded
/// conversation, a mail that was deleted), and then once. The header lines over a quote never count.
public enum ThreadMatches {
    /// One email's text as it is shown: every string is drawn on its own, and no match runs from one into the next.
    public struct Parts: Sendable, Equatable {
        public var visible: [String]
        public var quoted: [String]
        public init(visible: [String], quoted: [String] = []) {
            self.visible = visible
            self.quoted = quoted
        }
    }

    public struct Found: Sendable, Equatable {
        /// Matches in what was written.
        public var visible = 0
        /// Which of the matches in the quoted text count: their places among all of them, from 0.
        public var quoted: [Int] = []
        public var count: Int { visible + quoted.count }
        public init(visible: Int = 0, quoted: [Int] = []) {
            self.visible = visible
            self.quoted = quoted
        }
    }

    typealias Bytes = UnsafeBufferPointer<UInt8>

    public static func find(_ finder: TextFinder, in messages: [Parts]) -> [Found] {
        var out = messages.map { m in Found(visible: m.visible.reduce(0) { $0 + finder.count(in: $1) }) }
        guard messages.contains(where: { $0.quoted.contains(where: finder.matches) }) else { return out }
        var seen = Seen()
        for m in messages { for t in m.visible { with(t) { seen.write($0) } } }
        for (i, m) in messages.enumerated() {
            var place = 0
            for t in m.quoted { with(t) { quoted(finder, $0, &seen, &place) { out[i].quoted.append($0) } } }
        }
        return out
    }

    /// Matches inside the stored bodies of one thread. A body is split at its quoted history first.
    static func count(_ finder: TextFinder, bodies: [[UInt8]]) -> Int {
        let cuts = bodies.map { b in b.withUnsafeBufferPointer { QuoteSplitter.cut(in: $0) ?? $0.count } }
        var n = 0, anyQuoted = false
        for (b, cut) in zip(bodies, cuts) {
            b.withUnsafeBufferPointer {
                n += finder.count(in: Bytes(rebasing: $0[..<cut]))
                if !anyQuoted, cut < $0.count { anyQuoted = finder.matches(Bytes(rebasing: $0[cut...])) }
            }
        }
        guard anyQuoted else { return n }
        var seen = Seen()
        for (b, cut) in zip(bodies, cuts) { b.withUnsafeBufferPointer { seen.write(Bytes(rebasing: $0[..<cut])) } }
        for (b, cut) in zip(bodies, cuts) where cut < b.count {
            var place = 0
            b.withUnsafeBufferPointer { quoted(finder, Bytes(rebasing: $0[cut...]), &seen, &place) { _ in n += 1 } }
        }
        return n
    }

    private static func with<T>(_ s: String, _ body: (Bytes) -> T) -> T {
        var s = s
        return s.withUTF8(body)
    }

    /// Calls `each` with the place of every match in a quoted text that counts.
    private static func quoted(_ finder: TextFinder, _ b: Bytes, _ seen: inout Seen, _ place: inout Int, _ each: (Int) -> Void) {
        var lineEnd = -1, counts = false
        for r in finder.ranges(in: b) {
            if r.lowerBound >= lineEnd {
                var from = r.lowerBound
                while from > 0, b[from - 1] != 0x0A { from -= 1 }
                var to = r.upperBound
                while to < b.count, b[to] != 0x0A { to += 1 }
                var next = to + 1
                while next < b.count, b[next] != 0x0A { next += 1 }
                counts = seen.add(Bytes(rebasing: b[from..<to]), next: to < b.count ? Bytes(rebasing: b[(to + 1)..<max(to + 1, next)]) : Bytes(rebasing: b[0..<0]))
                lineEnd = to
            }
            if counts { each(place) }
            place += 1
        }
    }

    /// The lines that count already: those written in the thread, then each quoted line counted once.
    private struct Seen {
        private var lines = Set<Int>()
        private var written: [UInt8] = []

        /// Without spaces and quote marks: a line may be wrapped elsewhere than where it was written.
        @inline(__always) private static func keeps(_ c: UInt8) -> Bool { c > 0x20 && c != 0x3E && c != 0xC2 && c != 0xA0 }

        private static func hash(_ s: ArraySlice<UInt8>) -> Int {
            var h = Hasher()
            s.withUnsafeBytes { h.combine(bytes: $0) }
            return h.finalize()
        }

        mutating func write(_ b: Bytes) {
            written.reserveCapacity(written.count + b.count)
            var from = written.count
            for c in b {
                if c == 0x0A {
                    if from < written.count { lines.insert(Self.hash(written[from...])) }
                    from = written.count
                } else if Self.keeps(c) { written.append(c) }
            }
            if from < written.count { lines.insert(Self.hash(written[from...])) }
        }

        /// False when the line is there already, or is a header over a quote.
        mutating func add(_ b: Bytes, next: Bytes) -> Bool {
            var s = 0, e = b.count
            while s < e, b[s] == 0x3E || b[s] <= 0x20 { s += 1 }
            while e > s, b[e - 1] <= 0x20 { e -= 1 }
            func begins(_ w: StaticString) -> Bool {
                e - s >= w.utf8CodeUnitCount && memcmp(b.baseAddress! + s, w.utf8Start, w.utf8CodeUnitCount) == 0
            }
            if Self.endsHeader(b) { return false }
            if begins("On "), Self.endsHeader(next) { return false }
            if begins("From:") || begins("Sent:") || begins("Date:") || begins("To:") || begins("Cc:") || begins("Subject:")
                || begins("-----Original") { return false }
            let line = b.filter(Self.keeps)
            guard lines.insert(Self.hash(line[...])).inserted else { return false }
            return !written.withUnsafeBufferPointer { w in
                line.withUnsafeBufferPointer { memmem(w.baseAddress!, w.count, $0.baseAddress!, $0.count) != nil }
            }
        }

        /// "… wrote:"
        private static func endsHeader(_ b: Bytes) -> Bool {
            var e = b.count
            while e > 0, b[e - 1] <= 0x20 { e -= 1 }
            let w: StaticString = "wrote:"
            return e >= w.utf8CodeUnitCount && memcmp(b.baseAddress! + e - w.utf8CodeUnitCount, w.utf8Start, w.utf8CodeUnitCount) == 0
        }
    }
}
