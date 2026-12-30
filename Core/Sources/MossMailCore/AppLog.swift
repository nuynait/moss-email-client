import Foundation

/// The app's own log (DESIGN.md §43.9), for finding out what went wrong on somebody's Mac: one file a day in
/// `<data folder>/logs`, kept for a week. It never holds mail text, subjects, addresses or tokens: callers pass none,
/// and `clean` takes out what an error message brings along. While the data folder is away the lines wait in memory
/// and are written when it is back.
public final class AppLog: @unchecked Sendable {
    public static let shared = AppLog()

    public enum Level: String, Sendable { case info, warn = "WARN", error = "ERROR" }

    public static let keptDays = 7
    static let heldLimit = 500
    /// The same line again within this time only counts up: a Mac without network fails every fetch the same way.
    static let repeatWindow: TimeInterval = 600

    private let queue = DispatchQueue(label: "com.bite.moss.email.log", qos: .utility)
    private var folder: DataFolder?
    private var held: [(at: Date, line: String)] = []
    private var dropped = 0
    private var last: (key: String, at: Date, count: Int)?
    private var cleanedDay = ""
    private let now: @Sendable () -> Date

    public init(now: @escaping @Sendable () -> Date = { Date() }) { self.now = now }

    /// The data folder, each time it becomes usable; what waited is written.
    public func use(_ folder: DataFolder) {
        queue.async {
            self.folder = folder
            self.flush()
        }
    }

    public func write(_ level: Level = .info, _ area: String, _ message: String) {
        let at = now()
        queue.async {
            let text = Self.clean(message)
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

    private func endRepeat(_ at: Date) {
        guard let l = last, l.count > 0 else { return }
        add(at, .info, "log", "the line before came \(l.count) more time\(l.count == 1 ? "" : "s")")
    }

    private func add(_ at: Date, _ level: Level, _ area: String, _ text: String) {
        held.append((at, "\(Self.stamp(at)) \(level.rawValue.padding(toLength: 5, withPad: " ", startingAt: 0)) \(area) · \(text)\n"))
        if held.count > Self.heldLimit { held.removeFirst(); dropped += 1 }
    }

    private func flush() {
        guard !held.isEmpty, let folder, folder.check().isReady else { return }
        let dir = Self.directory(folder)
        guard (try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)) != nil else { return }
        if dropped > 0 {
            held.insert((held[0].at, "\(Self.stamp(held[0].at)) WARN  log · \(dropped) older lines were dropped while the data folder was away\n"), at: 0)
            dropped = 0
        }
        while let first = held.first {
            let day = Self.day(first.at)
            let part = held.prefix { Self.day($0.at) == day }
            guard Self.append(Data(part.map(\.line).joined().utf8), to: dir + "/\(day).log") else { return }
            held.removeFirst(part.count)
        }
        let today = Self.day(now())
        if today != cleanedDay {
            cleanedDay = today
            Self.removeOld(in: dir, now: now())
        }
    }

    // MARK: files

    public static func directory(_ folder: DataFolder) -> String { folder.path + "/logs" }

    /// The log files there are, oldest first.
    public static func files(_ folder: DataFolder) -> [String] {
        let dir = directory(folder)
        return ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter(isLog).sorted().map { dir + "/" + $0 }
    }

    private static func isLog(_ name: String) -> Bool {
        name.range(of: #"^\d{4}-\d{2}-\d{2}\.log$"#, options: .regularExpression) != nil
    }

    static func removeOld(in dir: String, now: Date) {
        let oldest = day(Calendar.current.date(byAdding: .day, value: 1 - keptDays, to: now) ?? now)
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

    private static func parts(_ at: Date) -> DateComponents {
        Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: at)
    }

    static func day(_ at: Date) -> String {
        let c = parts(at)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    static func stamp(_ at: Date) -> String {
        let c = parts(at)
        return day(at) + String(format: " %02d:%02d:%02d", c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
    }

    // MARK: what never goes into a log

    private static let rules: [(NSRegularExpression, String)] = [
        // Google's tokens and secrets, bearer headers, and any long unbroken run of key-like text.
        (#"ya29\.[\w\-.]+|\b1//[\w\-]+|GOCSPX-[\w\-]+|(?i:bearer)\s+\S+"#, "<secret>"),
        (#"(?i)\b(access_token|refresh_token|client_secret|id_token|password)("?\s*[=:]\s*"?)[^\s"&,}]+"#, "$1$2<secret>"),
        // The question part of a web address can carry a search or an address.
        (#"(https?://[^\s?"']+)\?[^\s"')]+"#, "$1?…"),
        (#"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#, "<address>"),
        (#"\b(?=[\w\-]*\d)(?=[\w\-]*[A-Za-z])[\w\-]{48,}\b"#, "<long value>"),
    ].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }

    /// One line, without addresses, secrets or the person's Mac user name.
    public static func clean(_ text: String, home: String = NSHomeDirectory(), oneLine: Bool = true) -> String {
        var s = text.replacingOccurrences(of: home.replacingOccurrences(of: "/", with: "\\/"), with: "~").replacingOccurrences(of: home, with: "~")
        for (r, with) in rules {
            s = r.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: with)
        }
        guard oneLine else { return s }
        s = s.split(whereSeparator: \.isNewline).joined(separator: " ⏎ ")
        return s.count > 600 ? String(s.prefix(600)) + "…" : s
    }
}
