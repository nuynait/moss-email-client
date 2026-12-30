import Foundation

/// The app's requests to Gmail, for its log (DESIGN.md §43.9). A line for each one that changes something, that a
/// person waits for, that fails, or that is slow. The rest (a look for new mail every few seconds, the first
/// download) is only counted; the app writes the sums once an hour. What was asked for in a search is never noted.
public final class RequestLog: @unchecked Sendable {
    public struct Totals: Sendable, Equatable {
        public var requests = 0, failed = 0, bytes = 0, units = 0
        public var seconds = 0.0, slowest = 0.0
    }

    static let slow: TimeInterval = 5

    private let lock = NSLock()
    private var totals = Totals()

    /// The sums since the last call.
    public func take() -> Totals {
        lock.lock()
        defer { lock.unlock(); totals = Totals() }
        return totals
    }

    struct Call {
        var method: String
        /// `threads/<id>/modify`: without the question part.
        var path: String
        var units: Int
        var byPerson: Bool
        var asked = Date()
        /// When the budget let it out.
        var sent = Date()

        init(_ request: URLRequest, units: Int, byPerson: Bool) {
            method = request.httpMethod ?? "GET"
            let full = request.url?.path ?? ""
            path = full.components(separatedBy: "/users/me/").last ?? full
            // An attachment's id is a very long value.
            if let r = path.range(of: "/attachments/") { path = String(path[..<r.upperBound]) + "…" }
            self.units = units
            self.byPerson = byPerson
        }
    }

    /// `error` nil: it worked. `status` 0: no answer came.
    func note(_ c: Call, status: Int, bytes: Int, error: String?) {
        let now = Date(), took = now.timeIntervalSince(c.sent), waited = c.sent.timeIntervalSince(c.asked)
        lock.lock()
        totals.requests += 1
        totals.units += c.units
        totals.bytes += bytes
        totals.seconds += took
        totals.slowest = max(totals.slowest, took)
        if error != nil { totals.failed += 1 }
        lock.unlock()

        let what = "\(c.method) \(c.path)"
        if let error {
            // Without a network every look for new mail fails; the fetch says so once.
            guard c.byPerson || status != 0 else { return }
            AppLog.warn("gmail", "\(what) · \(status == 0 ? "no answer" : "\(status)") · \(error)")
        } else if c.byPerson || c.method != "GET" || took >= Self.slow {
            let held = waited >= 0.5 ? " after waiting \(AppLog.took(since: now.addingTimeInterval(-waited))) for its turn" : ""
            AppLog.info("gmail", "\(what) · \(status) · \(AppLog.took(since: c.sent)) · \(AppLog.size(bytes))\(held)")
        }
    }
}
