// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// H3: one file downloaded, resumable, and held to its published sum.
//
// The bytes go into `<name>.part`. A `.part` already there is resumed with
// an HTTP range; a server that answers the whole file instead starts it
// again. When the last byte is in, the file's SHA-256 is compared with the
// sum the release was published with, and only a file that matches is
// renamed to its own name. One that does not is thrown away.

import CryptoKit
import Foundation

public struct DownloadProgress: Sendable, Equatable {
    public var received: Int64
    public var total: Int64?
    public var bytesPerSecond: Double

    public init(received: Int64, total: Int64?, bytesPerSecond: Double) {
        self.received = received; self.total = total; self.bytesPerSecond = bytesPerSecond
    }

    public var fraction: Double? {
        guard let t = total, t > 0 else { return nil }
        return min(1, Double(received) / Double(t))
    }

    public var secondsLeft: Double? {
        guard let t = total, bytesPerSecond > 1 else { return nil }
        return Double(t - received) / bytesPerSecond
    }
}

public enum DownloadError: Error, LocalizedError, Equatable {
    case paused
    case cancelled
    case server(Int)
    case wrongSize(expected: Int64, got: Int64)
    case wrongSum(name: String)
    case noSum(name: String)

    public var errorDescription: String? {
        switch self {
        case .paused: return "Paused."
        case .cancelled: return "Cancelled."
        case .server(let c): return "The server answered \(c)."
        case let .wrongSize(e, g): return "The file is \(g) bytes and should be \(e)."
        case .wrongSum(let n): return "\(n) does not match the sum it was published with, so it was thrown away."
        case .noSum(let n): return "The release publishes no sum for \(n), so it cannot be checked."
        }
    }
}

public enum FileSum {
    /// The SHA-256 of a file, read a few megabytes at a time.
    public static func sha256(of url: URL) throws -> String {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var hasher = SHA256()
        while let chunk = try h.read(upToCount: 4 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

public final class Download: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    public let url: URL
    public let destination: URL
    public let expectedSize: Int64?
    public let sha256: String
    public var progress: (@Sendable (DownloadProgress) -> Void)?

    private let lock = NSLock()
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var handle: FileHandle?
    private var continuation: CheckedContinuation<Void, Error>?
    private var received: Int64 = 0
    private var total: Int64?
    private var stopReason: DownloadError?
    private var failure: Error?
    private var startOffset: Int64 = 0
    private var started = Date()
    private var lastReport = Date.distantPast

    public var partURL: URL { destination.appendingPathExtension("part") }

    public init(url: URL, destination: URL, expectedSize: Int64?, sha256: String) {
        self.url = url
        self.destination = destination
        self.expectedSize = expectedSize
        self.sha256 = sha256.lowercased()
    }

    /// Downloads, checks, and leaves the file at `destination`. A file
    /// already there with the right sum is not downloaded again.
    public func run() async throws {
        lock.withLock { stopReason = nil; failure = nil }
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path),
           (try? FileSum.sha256(of: destination)) == sha256 {
            report(final: true, received: expectedSize ?? 0)
            return
        }
        try fm.createDirectory(at: destination.deletingLastPathComponent(),
                               withIntermediateDirectories: true)

        var offset = (try? fm.attributesOfItem(atPath: partURL.path)[.size] as? Int64) ?? 0
        if let e = expectedSize, offset > e { try? fm.removeItem(at: partURL); offset = 0 }
        if !fm.fileExists(atPath: partURL.path) { fm.createFile(atPath: partURL.path, contents: nil) }

        if expectedSize == nil || offset < expectedSize! {
            try await transfer(from: offset)
        }
        try finish()
    }

    /// Stops and keeps what has arrived, for `run` to resume.
    public func pause() { stop(.paused) }

    /// Stops and throws away what has arrived.
    public func cancel() {
        stop(.cancelled)
        try? FileManager.default.removeItem(at: partURL)
    }

    private func stop(_ why: DownloadError) {
        lock.lock()
        stopReason = why
        let t = task
        lock.unlock()
        t?.cancel()
    }

    private func transfer(from offset: Int64) async throws {
        var req = URLRequest(url: url)
        req.setValue("KosmosLauncher/\(Launcher.version)", forHTTPHeaderField: "User-Agent")
        if offset > 0 { req.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range") }
        req.timeoutInterval = 60

        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let s = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: queue)

        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            lock.lock()
            if let why = stopReason {
                lock.unlock()
                c.resume(throwing: why)
                return
            }
            continuation = c
            startOffset = offset
            received = offset
            started = Date()
            session = s
            task = s.dataTask(with: req)
            let t = task
            lock.unlock()
            t?.resume()
        }
    }

    private func finish() throws {
        let fm = FileManager.default
        let size = (try fm.attributesOfItem(atPath: partURL.path)[.size] as? Int64) ?? 0
        if let e = expectedSize, size != e {
            throw DownloadError.wrongSize(expected: e, got: size)
        }
        let got = try FileSum.sha256(of: partURL)
        guard got == sha256 else {
            try? fm.removeItem(at: partURL)
            throw DownloadError.wrongSum(name: destination.lastPathComponent)
        }
        try? fm.removeItem(at: destination)
        try fm.moveItem(at: partURL, to: destination)
        report(final: true, received: size)
    }

    private func report(final: Bool, received r: Int64) {
        let now = Date()
        lock.lock()
        let elapsed = now.timeIntervalSince(started)
        let rate = elapsed > 0.2 ? Double(r - startOffset) / elapsed : 0
        let due = final || now.timeIntervalSince(lastReport) > 0.1
        if due { lastReport = now }
        let t = total ?? expectedSize
        let cb = progress
        lock.unlock()
        if due { cb?(DownloadProgress(received: r, total: t, bytesPerSecond: rate)) }
    }

    // MARK: URLSessionDataDelegate

    public func urlSession(_ session: URLSession, task: URLSessionTask,
                           willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest,
                           completionHandler: @escaping (URLRequest?) -> Void) {
        // GitHub sends a release asset on from its own address to a
        // storage one; the range has to go with it.
        var r = request
        if let range = task.originalRequest?.value(forHTTPHeaderField: "Range") {
            r.setValue(range, forHTTPHeaderField: "Range")
        }
        completionHandler(r)
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                           didReceive response: URLResponse,
                           completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let http = response as? HTTPURLResponse
        let code = http?.statusCode ?? 0
        lock.lock()
        defer { lock.unlock() }
        do {
            switch code {
            case 206:
                handle = try FileHandle(forWritingTo: partURL)
                try handle?.seek(toOffset: UInt64(startOffset))
                try handle?.truncate(atOffset: UInt64(startOffset))
                if let len = http?.expectedContentLength, len >= 0 { total = startOffset + len }
            case 200:
                // The whole file, whatever was asked for: start again.
                handle = try FileHandle(forWritingTo: partURL)
                try handle?.truncate(atOffset: 0)
                startOffset = 0
                received = 0
                if let len = http?.expectedContentLength, len >= 0 { total = len }
            case 416:
                // Nothing after the offset: what is there is the whole file,
                // and the sum decides whether it is the right one.
                completionHandler(.cancel)
                stopReason = nil
                failure = nil
                handle = nil
                return
            default:
                failure = DownloadError.server(code)
                completionHandler(.cancel)
                return
            }
        } catch {
            failure = error
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        do { try handle?.write(contentsOf: data) } catch { failure = error }
        received += Int64(data.count)
        let r = received
        lock.unlock()
        report(final: false, received: r)
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        try? handle?.close()
        handle = nil
        let c = continuation
        continuation = nil
        let result: Error? = stopReason ?? failure ?? {
            if let e = error as? URLError, e.code == .cancelled { return nil }   // the 416 case
            return error
        }()
        failure = nil
        self.session = nil
        self.task = nil
        lock.unlock()
        session.finishTasksAndInvalidate()
        if let result { c?.resume(throwing: result) } else { c?.resume() }
    }
}
