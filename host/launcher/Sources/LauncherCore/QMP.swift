// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// QEMU's machine protocol on a Unix socket: a line of JSON each way. The
// launcher uses three of its commands - `screendump` for the picture in the
// machine list, `system_powerdown` for Stop, and `quit` when Kosmos has not
// powered off in time.
//
// A socket's path must stay under 104 bytes on a Mac, so it lives in a
// short folder in /tmp rather than beside the machine.

import Foundation

public enum QMPError: Error, LocalizedError, Equatable {
    case cannotConnect(String)
    case closed
    case refused(String)

    public var errorDescription: String? {
        switch self {
        case .cannotConnect(let why): return "QEMU's control socket did not answer: \(why)"
        case .closed: return "QEMU closed its control socket."
        case .refused(let why): return "QEMU refused: \(why)"
        }
    }
}

public final class QMPClient: @unchecked Sendable {
    private var fd: Int32 = -1
    private var buffer = Data()
    private let lock = NSLock()

    public init() {}
    deinit { close() }

    public static func socketPath(tag: String) -> String {
        let dir = "/tmp/kosmos-launcher-\(getuid())"
        mkdir(dir, 0o700)
        return "\(dir)/\(tag).qmp"
    }

    /// Connects, reads QEMU's greeting and leaves capability negotiation.
    /// QEMU makes the socket a moment after it starts, so this waits up to
    /// `timeout` for it to appear.
    public func connect(path: String, timeout: TimeInterval = 10) throws {
        let deadline = Date().addingTimeInterval(timeout)
        var lastError = "no socket"
        while Date() < deadline {
            let s = socket(AF_UNIX, SOCK_STREAM, 0)
            guard s >= 0 else { throw QMPError.cannotConnect(String(cString: strerror(errno))) }
            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            let bytes = Array(path.utf8)
            guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else {
                Darwin.close(s)
                throw QMPError.cannotConnect("the path is too long")
            }
            withUnsafeMutableBytes(of: &addr.sun_path) { raw in
                raw.copyBytes(from: bytes)
                raw[bytes.count] = 0
            }
            let r = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            if r == 0 {
                var one: Int32 = 1
                setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
                var tv = timeval(tv_sec: 20, tv_usec: 0)
                setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
                fd = s
                _ = try readMessage()                       // {"QMP": {...}}
                _ = try execute("qmp_capabilities")
                return
            }
            lastError = String(cString: strerror(errno))
            Darwin.close(s)
            usleep(100_000)
        }
        throw QMPError.cannotConnect(lastError)
    }

    public func close() {
        lock.lock(); defer { lock.unlock() }
        if fd >= 0 { Darwin.close(fd); fd = -1 }
    }

    public var isConnected: Bool { lock.lock(); defer { lock.unlock() }; return fd >= 0 }

    /// Sends a command and returns its `return`, skipping the events QEMU
    /// sends in between.
    @discardableResult
    public func execute(_ command: String, _ arguments: [String: Any]? = nil) throws -> Any? {
        lock.lock(); defer { lock.unlock() }
        var message: [String: Any] = ["execute": command]
        if let arguments { message["arguments"] = arguments }
        var data = try JSONSerialization.data(withJSONObject: message)
        data.append(0x0a)
        try data.withUnsafeBytes { raw in
            var off = 0
            while off < raw.count {
                let n = Darwin.write(fd, raw.baseAddress! + off, raw.count - off)
                if n <= 0 { throw QMPError.closed }
                off += n
            }
        }
        while true {
            let m = try readMessageLocked()
            if let r = m["return"] { return r }
            if let e = m["error"] as? [String: Any] {
                throw QMPError.refused(e["desc"] as? String ?? "\(e)")
            }
            // An event: {"event": ...}. Not ours to answer.
        }
    }

    private func readMessage() throws -> [String: Any] {
        lock.lock(); defer { lock.unlock() }
        return try readMessageLocked()
    }

    private func readMessageLocked() throws -> [String: Any] {
        while true {
            if let nl = buffer.firstIndex(of: 0x0a) {
                let line = buffer[buffer.startIndex..<nl]
                buffer.removeSubrange(buffer.startIndex...nl)
                if line.isEmpty { continue }
                if let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] { return obj }
                continue
            }
            var chunk = [UInt8](repeating: 0, count: 4096)
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n <= 0 { throw QMPError.closed }
            buffer.append(contentsOf: chunk[0..<n])
        }
    }
}
