import Foundation

/// The local relay between `mossmail gmail …` and the running app (DESIGN.md §37). A Unix socket in the data folder,
/// readable only by the Mac user; nothing listens on the network. One JSON line in, one JSON line out per connection.
///
/// Request:  {"op": "tools" | "call", "tool": "...", "args": {...}, "by": "claude", "wait": 300}
/// Answer:   {"ok": true, "outcome": "complete", "result": {...}, "isError": false, "usage": {...}}
///           {"ok": false, "outcome": "declined" | "unanswered" | "dailyLimit" | "notSignedIn" | "error", "error": "..."}
public enum Relay {
    public static func socketPath(_ paths: DataPaths) -> String {
        let inData = paths.tmp + "/relay.sock"
        return inData.utf8.count <= 100 ? inData : NSHomeDirectory() + "/.config/mossmail/relay.sock"
    }

    public enum ClientError: Error, CustomStringConvertible {
        case notRunning
        case io(String)
        public var description: String {
            switch self {
            case .notRunning: return "MOSS Mail is not running"
            case .io(let s): return "relay: \(s)"
            }
        }
    }

    /// Sends one request and waits for the answer (`timeout` seconds; the app may be waiting for an approval).
    public static func send(_ request: [String: Any], path: String, timeout: TimeInterval) throws -> [String: Any] {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ClientError.io("socket: \(errno)") }
        defer { close(fd) }
        surviveClosedPeer(fd)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { throw ClientError.io("socket path too long") }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in bytes.enumerated() { raw[i] = b }
            raw[bytes.count] = 0
        }
        let len = socklen_t(MemoryLayout<sockaddr_un>.size)
        let rc = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, len) } }
        guard rc == 0 else {
            if errno == ENOENT || errno == ECONNREFUSED { throw ClientError.notRunning }
            throw ClientError.io("connect: \(errno)")
        }
        var tv = timeval(tv_sec: Int(timeout), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var data = try JSONSerialization.data(withJSONObject: request)
        data.append(0x0A)
        try data.withUnsafeBytes { raw in
            var off = 0
            while off < raw.count {
                let n = write(fd, raw.baseAddress! + off, raw.count - off)
                guard n > 0 else { throw ClientError.io("write: \(errno)") }
                off += n
            }
        }
        guard let line = readLine(fd) else { throw ClientError.io("no answer (timed out after \(Int(timeout)) s)") }
        guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { throw ClientError.io("bad answer") }
        return obj
    }

    /// Writing to an end that is gone then fails with EPIPE. Without this macOS ends the whole process (SIGPIPE): an
    /// agent that cancelled a search while the app was answering would have closed MOSS Mail. Set per socket, not for
    /// the process, because the agents the app starts would inherit that.
    static func surviveClosedPeer(_ fd: Int32) {
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    /// Reads up to the first newline (or the end).
    static func readLine(_ fd: Int32) -> Data? {
        var out = Data()
        var buf = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = read(fd, &buf, buf.count)
            if n <= 0 { return out.isEmpty ? nil : out }
            if let nl = buf[0..<n].firstIndex(of: 0x0A) {
                out.append(contentsOf: buf[0..<nl])
                return out
            }
            out.append(contentsOf: buf[0..<n])
        }
    }
}

/// The app's end of the relay: accepts connections and answers each on its own thread.
public final class RelayServer: @unchecked Sendable {
    public typealias Handler = @Sendable (Data) async -> Data

    public let path: String
    let handler: Handler
    private var fd: Int32 = -1
    private var source: DispatchSourceRead?

    public init(path: String, handler: @escaping Handler) {
        self.path = path
        self.handler = handler
    }

    public func start() throws {
        stop()
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        unlink(path)
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        guard s >= 0 else { throw Relay.ClientError.io("socket: \(errno)") }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in bytes.enumerated() { raw[i] = b }
            raw[bytes.count] = 0
        }
        let len = socklen_t(MemoryLayout<sockaddr_un>.size)
        let rc = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, len) } }
        guard rc == 0 else { close(s); throw Relay.ClientError.io("bind: \(errno)") }
        chmod(path, 0o600)
        guard listen(s, 16) == 0 else { close(s); throw Relay.ClientError.io("listen: \(errno)") }
        fd = s
        let src = DispatchSource.makeReadSource(fileDescriptor: s, queue: DispatchQueue(label: "com.bite.moss.email.relay"))
        src.setEventHandler { [weak self] in self?.acceptOne() }
        src.resume()
        source = src
    }

    public func stop() {
        source?.cancel()
        source = nil
        if fd >= 0 { close(fd); fd = -1; unlink(path) }
    }

    private func acceptOne() {
        let c = accept(fd, nil, nil)
        guard c >= 0 else { return }
        Relay.surviveClosedPeer(c)
        let handler = self.handler
        Thread.detachNewThread {
            defer { close(c) }
            guard let line = Relay.readLine(c) else { return }
            let sem = DispatchSemaphore(value: 0)
            var answer = Data()
            Task.detached {
                answer = await handler(line)
                sem.signal()
            }
            sem.wait()
            answer.append(0x0A)
            answer.withUnsafeBytes { raw in
                var off = 0
                while off < raw.count {
                    let n = write(c, raw.baseAddress! + off, raw.count - off)
                    if n <= 0 { break }
                    off += n
                }
            }
        }
    }
}
