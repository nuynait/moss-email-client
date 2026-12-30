import Foundation

/// The app's own Gmail budget (DESIGN.md §23.11): a token bucket of 3,000 quota units a minute (half of Google's
/// per-user limit), at most 4 requests in flight, user actions ahead of background work, and one circuit for all
/// traffic when Google refuses (rate limit): wait, then one probe, then resume.
public actor RateBudget {
    public enum Priority: Int, Sendable, Comparable {
        case background = 0
        case user = 1
        public static func < (a: Priority, b: Priority) -> Bool { a.rawValue < b.rawValue }
    }

    /// Quota costs per call (Gmail API quota page, checked 2026-12-10).
    public enum Cost {
        public static let historyList = 2
        public static let labelsList = 1
        public static let labelsCreate = 5
        public static let profile = 1
        public static let threadsList = 10
        public static let messagesList = 5
        public static let messageMetadata = 20
        public static let messageFull = 60
        public static let threadMetadata = 40
        public static let threadFull = 120
        public static let attachment = 20
        public static let threadsModify = 10
        public static let messagesModify = 5
        public static let send = 100
    }

    public struct Snapshot: Sendable, Equatable {
        public var available: Double
        public var inFlight: Int
        public var waiting: Int
        /// Set while the circuit is open: no traffic until this time, then one probe.
        public var pausedUntil: Date?
        public var lastRefusal: String?
        public var capacity: Double = 3000

        public init(available: Double, inFlight: Int, waiting: Int, pausedUntil: Date? = nil, lastRefusal: String? = nil,
                    capacity: Double = 3000) {
            self.available = available
            self.inFlight = inFlight
            self.waiting = waiting
            self.pausedUntil = pausedUntil
            self.lastRefusal = lastRefusal
            self.capacity = capacity
        }
    }

    let unitsPerMinute: Double
    let maxInFlight: Int
    private var available: Double
    private var lastRefill: Date
    private var inFlight = 0
    private var pausedUntil: Date?
    private var probing = false
    private var consecutiveRefusals = 0
    private var lastRefusal: String?
    private var waiters: [(priority: Priority, cost: Int, id: UUID, cont: CheckedContinuation<Void, Never>)] = []
    private var wakeTask: Task<Void, Never>?
    private let now: @Sendable () -> Date

    public init(unitsPerMinute: Double = 3000, maxInFlight: Int = 4, now: @escaping @Sendable () -> Date = { Date() }) {
        self.unitsPerMinute = unitsPerMinute
        self.maxInFlight = maxInFlight
        self.available = unitsPerMinute
        self.now = now
        self.lastRefill = now()
    }

    public var snapshot: Snapshot {
        Snapshot(available: available, inFlight: inFlight, waiting: waiters.count, pausedUntil: pausedUntil,
                 lastRefusal: lastRefusal, capacity: unitsPerMinute)
    }

    /// Waits until the call may go out. Every `acquire` must be followed by exactly one `finish`.
    public func acquire(cost: Int, priority: Priority) async {
        refill()
        if waiters.isEmpty, canStart(cost: cost) {
            start(cost: cost)
            return
        }
        await withCheckedContinuation { cont in
            waiters.append((priority, cost, UUID(), cont))
            waiters.sort { $0.priority > $1.priority }
            scheduleWake()
        }
    }

    public enum Outcome: Sendable {
        case ok
        /// Google refused for rate (429, 403 rateLimitExceeded / userRateLimitExceeded). `retryAfter` from the header.
        case rateLimited(retryAfter: TimeInterval?, reason: String)
        /// Any other failure; does not open the circuit.
        case failed
    }

    public func finish(_ outcome: Outcome) {
        inFlight -= 1
        switch outcome {
        case .ok:
            if probing || pausedUntil != nil {
                pausedUntil = nil
                probing = false
                AppLog.info("gmail", "Google answers again")
            }
            consecutiveRefusals = 0
            lastRefusal = nil
        case .rateLimited(let retryAfter, let reason):
            consecutiveRefusals += 1
            probing = false
            let backoff = min(300, pow(2, Double(consecutiveRefusals))) * Double.random(in: 0.8...1.2)
            pausedUntil = now().addingTimeInterval(max(retryAfter ?? 0, backoff))
            AppLog.warn("gmail", "Google asks to slow down (\(reason)): waiting \(Int(max(retryAfter ?? 0, backoff))) s, \(waiters.count) requests in line")
            lastRefusal = reason
        case .failed:
            if probing { probing = false }
        }
        wakeWaiters()
    }

    /// Clears a pause right away (the user pressed ⌘R): the next call is the probe.
    public func retryNow() {
        if pausedUntil != nil { pausedUntil = now() }
        wakeWaiters()
    }

    // MARK: internals

    private func refill() {
        let t = now()
        let elapsed = t.timeIntervalSince(lastRefill)
        lastRefill = t
        available = min(unitsPerMinute, available + elapsed * unitsPerMinute / 60)
    }

    private func canStart(cost: Int) -> Bool {
        if let until = pausedUntil {
            // After the pause, exactly one probe goes out, and nothing else until it succeeds.
            guard now() >= until, !probing, inFlight == 0 else { return false }
            return Double(cost) <= available || available >= unitsPerMinute
        }
        return inFlight < maxInFlight && (Double(cost) <= available || available >= unitsPerMinute)
    }

    private func start(cost: Int) {
        if pausedUntil != nil { probing = true }
        inFlight += 1
        available -= Double(cost)
    }

    private func wakeWaiters() {
        refill()
        while let first = waiters.first, canStart(cost: first.cost) {
            waiters.removeFirst()
            start(cost: first.cost)
            first.cont.resume()
        }
        scheduleWake()
    }

    /// One timer for the next moment a waiter could start (bucket refill or end of pause).
    private func scheduleWake() {
        wakeTask?.cancel()
        guard let first = waiters.first else { return }
        var delay: TimeInterval
        if let until = pausedUntil, now() < until {
            delay = until.timeIntervalSince(now())
        } else {
            let missing = Double(first.cost) - available
            delay = missing > 0 ? missing * 60 / unitsPerMinute : 0.05
        }
        delay = max(0.02, delay)
        wakeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.wakeWaiters()
        }
    }
}
