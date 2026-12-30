import Foundation

/// Clickable links in a message shown as plain text. Two sources:
/// - addresses written in the text (`https://…`, `www.…`, email addresses), found with NSDataDetector;
/// - links whose label is plain words in the text ("Register your account"): the text part of many emails drops
///   the address, so it comes from the HTML part's `<a href>` with the same label.
/// Only http, https and mailto links are kept.
public enum MessageLinks {
    public struct Link: Equatable, Sendable {
        /// UTF-16 offset and length in the text.
        public let location: Int
        public let length: Int
        public let url: URL

        public init(location: Int, length: Int, url: URL) {
            self.location = location
            self.length = length
            self.url = url
        }
    }

    static let allowedSchemes: Set<String> = ["http", "https", "mailto"]

    /// Made once (making one costs milliseconds); matching with it is thread-safe.
    nonisolated(unsafe) private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    public static func find(in text: String, html: String? = nil) -> [Link] {
        let ns = text as NSString
        var links: [Link] = []
        if let detector = Self.detector {
            for m in detector.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                guard let url = m.url, let scheme = url.scheme?.lowercased(), allowedSchemes.contains(scheme) else { continue }
                links.append(Link(location: m.range.location, length: m.range.length, url: url))
            }
        }
        if let html {
            for (label, url) in anchors(in: html) {
                var search = NSRange(location: 0, length: ns.length)
                while true {
                    let r = ns.range(of: label, options: [], range: search)
                    guard r.location != NSNotFound else { break }
                    let overlaps = links.contains { NSIntersectionRange(NSRange(location: $0.location, length: $0.length), r).length > 0 }
                    if !overlaps { links.append(Link(location: r.location, length: r.length, url: url)) }
                    let next = r.location + r.length
                    search = NSRange(location: next, length: ns.length - next)
                }
            }
        }
        return links.sorted { $0.location < $1.location }
    }

    nonisolated(unsafe) private static let anchorRegex = try? NSRegularExpression(
        pattern: "<a\\s[^>]*?href\\s*=\\s*[\"']([^\"']+)[\"'][^>]*>(.*?)</a>",
        options: [.caseInsensitive, .dotMatchesLineSeparators])

    /// `<a href>` links in HTML whose label is words, not an address (those the detector finds in the text).
    static func anchors(in html: String) -> [(String, URL)] {
        guard let re = anchorRegex else { return [] }
        let ns = html as NSString
        var out: [(String, URL)] = []
        for m in re.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let href = MessageParser.decodeEntities(ns.substring(with: m.range(at: 1))).trimmingCharacters(in: .whitespaces)
            var label = ns.substring(with: m.range(at: 2))
            label = label.regexReplacing("<[^>]+>", with: "")
            label = MessageParser.decodeEntities(label)
                .regexReplacing("\\s+", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard label.count >= 3, !label.contains("://"), !label.lowercased().hasPrefix("www."),
                  let url = URL(string: href), let scheme = url.scheme?.lowercased(), allowedSchemes.contains(scheme),
                  !out.contains(where: { $0.0 == label }) else { continue }
            out.append((label, url))
        }
        return out
    }
}
