// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// Hands a machine the apps that came with its version of Kosmos.
//
// A small HTTP server on this computer's loopback, reached by the machine at
// 10.0.2.2 and by nothing outside this computer. It serves the files of one
// folder by their plain names, with ranges so a download can go on where it
// stopped. Kosmos checks the list's signature and every file's sum
// (docs/packages.md P7), so this trusts nobody and says nothing of its own.

import Foundation

public final class EssentialsServer: @unchecked Sendable {
    public let port: UInt16
    private let folder: URL
    private let listener: Int32

    public init(folder: URL) throws {
        self.folder = folder
        let s = socket(AF_INET, SOCK_STREAM, 0)
        guard s >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        _ = fcntl(s, F_SETFD, FD_CLOEXEC)

        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(s, $0, length) == 0 && listen(s, 8) == 0 && getsockname(s, $0, &length) == 0
            }
        }
        guard ok else {
            let why = errno
            Darwin.close(s)
            throw POSIXError(.init(rawValue: why) ?? .EIO)
        }
        listener = s
        port = UInt16(bigEndian: addr.sin_port)
        Thread { [weak self, s] in
            while true {
                let c = accept(s, nil, nil)
                if c < 0 { return }
                guard let self else { Darwin.close(c); return }
                Thread { self.serve(c) }.start()
            }
        }.start()
    }

    public func close() {
        shutdown(listener, SHUT_RDWR)
        Darwin.close(listener)
    }

    private func serve(_ c: Int32) {
        defer { Darwin.close(c) }
        var one: Int32 = 1
        setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var wait = timeval(tv_sec: 30, tv_usec: 0)
        setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(c, SOL_SOCKET, SO_SNDTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))

        var request = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while request.range(of: Data("\r\n\r\n".utf8)) == nil {
            let n = read(c, &buffer, buffer.count)
            if n <= 0 || request.count > 32_768 { return }
            request.append(contentsOf: buffer[0..<n])
        }

        let lines = String(decoding: request, as: UTF8.self).components(separatedBy: "\r\n")
        let words = lines[0].split(separator: " ")
        guard words.count >= 2, words[0] == "GET", let file = open(String(words[1].dropFirst())) else {
            head(c, "404 Not Found", 0)
            return
        }
        defer { try? file.close() }

        let size = (try? file.seekToEnd()) ?? 0
        var start: UInt64 = 0
        if let range = lines.first(where: { $0.lowercased().hasPrefix("range:") }),
           let from = range.components(separatedBy: "bytes=").last?.components(separatedBy: "-").first
               .flatMap({ UInt64($0) }) {
            guard from < size else { head(c, "416 Range Not Satisfiable", 0); return }
            start = from
        }
        head(c, start > 0 ? "206 Partial Content" : "200 OK", size - start,
             start > 0 ? "Content-Range: bytes \(start)-\(size - 1)/\(size)\r\n" : "")
        try? file.seek(toOffset: start)
        while let part = try? file.read(upToCount: 1 << 18), !part.isEmpty {
            if !send(c, part) { return }
        }
    }

    /// A file of the folder by its plain name, and nothing outside it.
    private func open(_ name: String) -> FileHandle? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        guard names.contains(name) else { return nil }
        return try? FileHandle(forReadingFrom: folder.appendingPathComponent(name))
    }

    private func head(_ c: Int32, _ status: String, _ length: UInt64, _ more: String = "") {
        _ = send(c, Data("HTTP/1.1 \(status)\r\nContent-Length: \(length)\r\n\(more)Connection: close\r\n\r\n".utf8))
    }

    private func send(_ c: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { bytes in
            var off = 0
            while off < bytes.count {
                let n = write(c, bytes.baseAddress! + off, bytes.count - off)
                if n <= 0 { return false }
                off += n
            }
            return true
        }
    }
}
