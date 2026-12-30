import Foundation

/// Regular expressions compiled once per pattern. NSString's `.regularExpression` option compiles the pattern on
/// every call, and the HTML parsers call it for every tag and text run (thousands of times for one email).
enum CachedRegex {
    nonisolated(unsafe) private static var cache: [String: NSRegularExpression] = [:]
    private static let lock = NSLock()

    static func get(_ pattern: String, caseInsensitive: Bool = false) -> NSRegularExpression? {
        let key = (caseInsensitive ? "i:" : "s:") + pattern
        lock.lock()
        defer { lock.unlock() }
        if let re = cache[key] { return re }
        guard let re = try? NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : []) else { return nil }
        cache[key] = re
        return re
    }
}

extension String {
    /// The first match of `pattern`, like `range(of:options: .regularExpression)`.
    func regexRange(_ pattern: String, caseInsensitive: Bool = false) -> Range<String.Index>? {
        guard let re = CachedRegex.get(pattern, caseInsensitive: caseInsensitive),
              let m = re.firstMatch(in: self, range: NSRange(startIndex..., in: self)) else { return nil }
        return Range(m.range, in: self)
    }

    /// Every match of `pattern` replaced, like `replacingOccurrences(of:with:options: .regularExpression)`.
    func regexReplacing(_ pattern: String, with template: String) -> String {
        guard let re = CachedRegex.get(pattern) else { return self }
        return re.stringByReplacingMatches(in: self, range: NSRange(startIndex..., in: self), withTemplate: template)
    }
}
