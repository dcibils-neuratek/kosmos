// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// A small HTTP server on 127.0.0.1 for the download tests: GET only, with
// ranges, and able to ignore them, serve other bytes than it was asked for,
// or send slowly enough to be paused.

import Foundation

final class TestServer: @unchecked Sendable {
    struct Seen: Equatable { var path: String; var range: String? }

    var files: [String: Data] = [:]
    var honourRanges = true
    var slow = false
    private(set) var seen: [Seen] = []
    private(set) var port: UInt16 = 0
    private var listener: Int32 = -1
    private let lock = NSLock()

    init() throws {
        listener = socket(AF_INET, SOCK_STREAM, 0)
        var one: Int32 = 1
        setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        _ = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        listen(listener, 8)
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(listener, $0, &len) }
        }
        port = UInt16(bigEndian: addr.sin_port)
        let t = Thread { [weak self] in self?.loop() }
        t.start()
    }

    func url(_ path: String) -> URL { URL(string: "http://127.0.0.1:\(port)/\(path)")! }

    var requests: [Seen] { lock.withLock { seen } }

    func close() { Darwin.close(listener) }

    private func loop() {
        while true {
            let c = accept(listener, nil, nil)
            if c < 0 { return }
            var one: Int32 = 1
            setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            Thread { [weak self] in self?.serve(c) }.start()
        }
    }

    private func serve(_ c: Int32) {
        defer { Darwin.close(c) }
        var request = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while request.range(of: Data("\r\n\r\n".utf8)) == nil {
            let n = read(c, &buf, buf.count)
            if n <= 0 { return }
            request.append(contentsOf: buf[0..<n])
        }
        let lines = String(decoding: request, as: UTF8.self).components(separatedBy: "\r\n")
        let path = String(lines[0].split(separator: " ")[1].dropFirst())
        let range = lines.first { $0.lowercased().hasPrefix("range:") }
            .map { $0.dropFirst(6).trimmingCharacters(in: .whitespaces) }
        lock.withLock { seen.append(Seen(path: path, range: range)) }

        guard let body = lock.withLock({ files[path] }) else {
            send(c, "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", Data())
            return
        }
        var start = 0
        var status = "200 OK"
        var extra = ""
        if honourRanges, let r = range, r.hasPrefix("bytes="), let from = Int(r.dropFirst(6).dropLast()) {
            if from >= body.count {
                send(c, "HTTP/1.1 416 Range Not Satisfiable\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", Data())
                return
            }
            start = from
            status = "206 Partial Content"
            extra = "Content-Range: bytes \(from)-\(body.count - 1)/\(body.count)\r\n"
        }
        let part = body.subdata(in: start..<body.count)
        send(c, "HTTP/1.1 \(status)\r\nContent-Length: \(part.count)\r\n\(extra)Connection: close\r\n\r\n", part)
    }

    private func send(_ c: Int32, _ head: String, _ body: Data) {
        _ = Array(head.utf8).withUnsafeBytes { write(c, $0.baseAddress, $0.count) }
        let step = slow ? 4096 : 1 << 20
        var off = 0
        while off < body.count {
            let n = min(step, body.count - off)
            let w = body.subdata(in: off..<(off + n)).withUnsafeBytes { write(c, $0.baseAddress, n) }
            if w <= 0 { return }
            off += n
            if slow { usleep(5_000) }
        }
    }
}
