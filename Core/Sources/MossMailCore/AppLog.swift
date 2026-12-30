import Foundation

/// The app's own log (DESIGN.md §43.9), for finding out what went wrong on somebody's Mac: one file a day in
/// `<data folder>/logs`, kept for a week. It says what the app did, when, how long it took and what failed. It never
/// holds mail text, subjects, names, addresses, search words, file names or tokens: callers pass none (ids, counts and
/// times instead), and `clean` takes out what an error message brings along. While the data folder is away the lines
/// wait in memory and are written when it is back.
public final class AppLog: @unchecked Sendable {
    public static let shared = AppLog()

    public enum Level: String, Sendable { case info, warn = "WARN", error = "ERROR" }

    public static let keptDays = 7
    static let heldLimit = 2000
    /// A day's file stops growing here (warnings and errors go on to twice this), so a week always fits into a zip
    /// that GitHub takes.
    static let dayLimit = 10_000_000
    /// The same line again within this time only counts up: a Mac without network fails every fetch the same way.
    static let repeatWindow: TimeInterval = 600

    private let queue = DispatchQueue(label: "com.bite.moss.email.log", qos: .utility)
    private var folder: DataFolder?
    /// Stays when the folder goes away: error messages go on naming it.
    private var libraryPath: String?
    private var held: [(at: Date, line: String)] = []
    private var dropped = 0
    private var last: (key: String, at: Date, count: Int)?
    private var cleanedDay = ""
    private var today: (day: String, bytes: Int, full: Bool) = ("", 0, false)
    private let now: @Sendable () -> Date

    public init(now: @escaping @Sendable () -> Date = { Date() }) { self.now = now }

    /// The data folder, each time it becomes usable; what waited is written.
    public func use(_ folder: DataFolder) {
        queue.async {
            self.folder = folder
            self.libraryPath = folder.path
            self.flush()
        }
    }

    /// The data folder went away: lines wait until `use`.
    public func hold() { queue.async { self.folder = nil } }

    public static func info(_ area: String, _ message: String) { shared.write(.info, area, message) }
    public static func warn(_ area: String, _ message: String) { shared.write(.warn, area, message) }
    public static func error(_ area: String, _ message: String) { shared.write(.error, area, message) }

    public func write(_ level: Level = .info, _ area: String, _ message: String) {
        let at = now()
        queue.async {
            let text = Self.clean(message, library: self.libraryPath)
            let key = "\(level.rawValue) \(area) \(text)"
            if let l = self.last, l.key == key, at.timeIntervalSince(l.at) < Self.repeatWindow {
                self.last?.count += 1
                return
            }
            self.endRepeat(at)
            self.last = (key, at, 0)
            self.add(at, level, area, text)
            self.flush()
        }
    }

    /// Everything given so far is on disk (or waits for the folder) when this returns: at quit and before an export.
    public func finish() {
        queue.sync {
            endRepeat(now())
            last = nil
            flush()
        }
    }

    /// What still waits for the data folder (nothing while it is there), for an export without one.
    public func waiting() -> String { queue.sync { held.map(\.line).joined() } }

    private func endRepeat(_ at: Date) {
        guard let l = last, l.count > 0 else { return }
        add(at, .info, "log", "the line before came \(l.count) more time\(l.count == 1 ? "" : "s")")
    }

    private func add(_ at: Date, _ level: Level, _ area: String, _ text: String) {
        held.append((at, "\(Self.stamp(at)) \(level.rawValue.padding(toLength: 5, withPad: " ", startingAt: 0)) \(area) · \(text)\n"))
        if held.count > Self.heldLimit { held.removeFirst(); dropped += 1 }
    }

    /// Each line goes to the file at once, so the last ones before a crash are there. The folder is checked only when
    /// its `logs` isn't there: a disk that was unplugged has none.
    private func flush() {
        guard !held.isEmpty, let folder else { return }
        let dir = Self.directory(folder)
        if dropped > 0 {
            held.insert((held[0].at, "\(Self.stamp(held[0].at)) WARN  log · \(dropped) older lines were dropped while the data folder was away\n"), at: 0)
            dropped = 0
        }
        while let first = held.first {
            let day = Self.day(first.at)
            let part = held.prefix { Self.day($0.at) == day }
            let path = dir + "/\(day).log"
            let text = fitting(part.map(\.line), day: day, path: path)
            if !text.isEmpty, !Self.append(Data(text.utf8), to: path) {
                guard folder.check().isReady,
                      (try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)) != nil,
                      Self.append(Data(text.utf8), to: path) else { return }
            }
            today.bytes += text.utf8.count
            held.removeFirst(part.count)
        }
        let day = Self.day(now())
        if day != cleanedDay {
            cleanedDay = day
            Self.removeOld(in: dir, now: now())
        }
    }

    /// The lines that still go into this day's file.
    private func fitting(_ lines: [String], day: String, path: String) -> String {
        if today.day != day {
            let size = ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int) ?? 0
            today = (day, size, size >= Self.dayLimit)
        }
        guard today.bytes >= Self.dayLimit else { return lines.joined() }
        var kept = today.bytes < 2 * Self.dayLimit ? lines.filter { $0.contains(" ERROR ") || $0.contains(" WARN  ") } : []
        if !today.full {
            today.full = true
            kept.append("\(Self.stamp(now())) WARN  log · today's file is full: only warnings and errors from here\n")
        }
        return kept.joined()
    }

    // MARK: files

    public static func directory(_ folder: DataFolder) -> String { folder.path + "/logs" }

    /// The log files of the last week, oldest first.
    public static func files(_ folder: DataFolder, now: Date = Date()) -> [String] {
        let dir = directory(folder), oldest = oldestDay(now)
        return ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter { isLog($0) && $0.prefix(10) >= oldest }
            .sorted().map { dir + "/" + $0 }
    }

    private static func oldestDay(_ now: Date) -> String {
        day(Calendar.current.date(byAdding: .day, value: 1 - keptDays, to: now) ?? now)
    }

    private static func isLog(_ name: String) -> Bool {
        name.range(of: #"^\d{4}-\d{2}-\d{2}\.log$"#, options: .regularExpression) != nil
    }

    static func removeOld(in dir: String, now: Date) {
        let oldest = oldestDay(now)
        for name in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where isLog(name) && name.prefix(10) < oldest {
            try? FileManager.default.removeItem(atPath: dir + "/" + name)
        }
    }

    private static func append(_ data: Data, to path: String) -> Bool {
        let fd = open(path, O_WRONLY | O_APPEND | O_CREAT, 0o600)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        return data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) } == data.count
    }

    static func day(_ at: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: at)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// The Mac's own time to the millisecond, with its distance from UTC: people name the time they saw on the clock.
    public static func stamp(_ at: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second, .nanosecond], from: at)
        let off = TimeZone.current.secondsFromGMT(for: at) / 60
        return String(format: "%04d-%02d-%02d %02d:%02d:%02d.%03d%@%02d:%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0,
                      c.minute ?? 0, c.second ?? 0, (c.nanosecond ?? 0) / 1_000_000, off < 0 ? "-" : "+", abs(off) / 60, abs(off) % 60)
    }

    /// "812 ms", or "2.4 s" from a second on.
    public static func took(since start: Date) -> String {
        let s = Date().timeIntervalSince(start)
        return s < 1 ? "\(Int(s * 1000)) ms" : String(format: "%.1f s", s)
    }

    /// "48 KB".
    public static func size(_ bytes: Int) -> String {
        bytes < 1000 ? "\(bytes) B" : bytes < 1_000_000 ? "\(bytes / 1000) KB" : String(format: "%.1f MB", Double(bytes) / 1e6)
    }

    // MARK: what never goes into a log

    private static let rules: [(NSRegularExpression, String)] = [
        // Google's tokens and secrets, bearer headers, client ids, and any long unbroken run of key-like text.
        (#"ya29\.[\w\-.]+|\b1//[\w\-]+|GOCSPX-[\w\-]+|(?i:bearer)\s+\S+"#, "<secret>"),
        (#"(?i)\b(access_token|refresh_token|client_secret|id_token|password)("?\s*[=:]\s*"?)[^\s"&,}]+"#, "$1$2<secret>"),
        (#"[\w\-]+\.apps\.googleusercontent\.com"#, "<client>"),
        // The question part of a web address can carry a search or an address.
        (#"(https?://[^\s?"']+)\?[^\s"')]+"#, "$1?…"),
        (#"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#, "<address>"),
        (#"\b(?=[\w\-]*\d)(?=[\w\-]*[A-Za-z])[\w\-]{48,}\b"#, "<long value>"),
        // Anybody's home folder: the Mac user name.
        (#"\\?/Users\\?/(?!Shared\b)[^/\\\s"'”,)]+"#, "~"),
        // The person's own files, by what they are called: outside the app's own folders, an attachment, and the name
        // macOS puts in curly quotes. The kind of file stays.
        (#"(~\\?/(?:Downloads|Desktop|Documents|Pictures|Movies|Music|Library\\?/(?:Mobile Documents|CloudStorage)))\\?/[^,"”}\n]*"#, "$1/…"),
        (#"(\\?/attachments\\?/)[^,"”}\n]*"#, "$1…"),
        (#"(\\?/Volumes\\?/)[^/\\,"”}\n]+"#, "$1<disk>"),
        (#"“[^”\n]*?(\.\w{1,8})?”"#, "“…$1”"),
    ].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }

    /// One line, without addresses, secrets, the person's Mac user name or their files' names.
    public static func clean(_ text: String, home: String = NSHomeDirectory(), library: String? = nil, oneLine: Bool = true) -> String {
        var s = text
        // The same places as JSON writes them, too.
        for (place, short) in [(library ?? "", "<library>"), (home, "~")] where place.count > 1 {
            s = s.replacingOccurrences(of: place.replacingOccurrences(of: "/", with: "\\/"), with: short).replacingOccurrences(of: place, with: short)
        }
        for (r, with) in rules {
            s = r.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: with)
        }
        guard oneLine else { return s }
        s = s.split(whereSeparator: \.isNewline).joined(separator: " ⏎ ")
        return s.count > 600 ? String(s.prefix(600)) + "…" : s
    }
}
