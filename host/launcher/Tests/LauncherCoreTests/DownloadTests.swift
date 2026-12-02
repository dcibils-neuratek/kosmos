// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// H3's checks against a local server: a file cut short is resumed from
// where it stopped, a server that ignores the range starts it again, a
// pause keeps what arrived, and a file whose sum is wrong is refused and
// leaves nothing behind.

import CryptoKit
import LauncherCore
import XCTest

final class DownloadTests: XCTestCase {
    var server: TestServer!
    var dir: URL!
    let body: Data = {
        var d = Data(count: 3 << 20)
        for i in 0..<d.count { d[i] = UInt8(truncatingIfNeeded: i &* 31 &+ (i >> 9)) }
        return d
    }()

    func sum(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }

    override func setUpWithError() throws {
        server = try TestServer()
        server.files["kernel.bin"] = body
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("kl-dl-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        server.close()
        try? FileManager.default.removeItem(at: dir)
    }

    func download(_ sha: String? = nil) -> Download {
        Download(url: server.url("kernel.bin"), destination: dir.appendingPathComponent("kernel.bin"),
                 expectedSize: Int64(body.count), sha256: sha ?? sum(body))
    }

    func testWholeFile() async throws {
        let d = download()
        try await d.run()
        XCTAssertEqual(try Data(contentsOf: d.destination), body)
        XCTAssertFalse(FileManager.default.fileExists(atPath: d.partURL.path))
        XCTAssertEqual(server.requests, [.init(path: "kernel.bin", range: nil)])
    }

    func testCutShortIsResumed() async throws {
        let d = download()
        let half = body.count / 2
        try body.prefix(half).write(to: d.partURL)
        try await d.run()
        XCTAssertEqual(try Data(contentsOf: d.destination), body)
        XCTAssertEqual(server.requests, [.init(path: "kernel.bin", range: "bytes=\(half)-")])
    }

    func testServerIgnoringTheRangeStartsAgain() async throws {
        server.honourRanges = false
        let d = download()
        try Data(repeating: 0xEE, count: 1000).write(to: d.partURL)
        try await d.run()
        XCTAssertEqual(try Data(contentsOf: d.destination), body)
    }

    func testCompletePartIsOnlyChecked() async throws {
        let d = download()
        try body.write(to: d.partURL)
        try await d.run()
        XCTAssertEqual(try Data(contentsOf: d.destination), body)
        XCTAssertTrue(server.requests.isEmpty, "\(server.requests)")
    }

    func testChangedFileIsRefused() async throws {
        var changed = body
        changed[12345] ^= 0xFF
        server.files["kernel.bin"] = changed
        let d = download()
        do {
            try await d.run()
            XCTFail("a changed file was taken")
        } catch {
            XCTAssertEqual(error as? DownloadError, .wrongSum(name: "kernel.bin"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: d.destination.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: d.partURL.path))
    }

    func testAlreadyHereIsNotFetched() async throws {
        let d = download()
        try body.write(to: d.destination)
        try await d.run()
        XCTAssertTrue(server.requests.isEmpty)
    }

    func testPauseKeepsWhatArrived() async throws {
        server.slow = true
        let d = download()
        let got = Locked(Int64(0))
        d.progress = { p in got.set(p.received) }
        let task = Task { try await d.run() }
        while got.value < 64 << 10 { try await Task.sleep(nanoseconds: 10_000_000) }
        d.pause()
        do { try await task.value; XCTFail("not paused") } catch {
            XCTAssertEqual(error as? DownloadError, .paused)
        }
        let kept = (try FileManager.default.attributesOfItem(atPath: d.partURL.path)[.size] as? Int64) ?? 0
        XCTAssertGreaterThan(kept, 0)
        XCTAssertLessThan(kept, Int64(body.count))

        server.slow = false
        try await d.run()
        XCTAssertEqual(try Data(contentsOf: d.destination), body)
        XCTAssertEqual(server.requests.last?.range, "bytes=\(kept)-")
    }

    func testFetchChecksAgainstTheReleasesSums() async throws {
        let sums = "\(sum(body))  kosmos-9.9.9-x86_64.bin\n"
        server.files["SHA256SUMS"] = Data(sums.utf8)
        server.files["kosmos-9.9.9-x86_64.bin"] = body
        let r = Release(tag: "v9.9.9", version: KosmosVersion("9.9.9")!, title: "", notes: "", published: nil,
                        assets: [
                            ReleaseAsset(name: "SHA256SUMS", size: Int64(sums.utf8.count),
                                         url: server.url("SHA256SUMS"),
                                         digest: "sha256:" + sum(Data(sums.utf8))),
                            ReleaseAsset(name: "kosmos-9.9.9-x86_64.bin", size: Int64(body.count),
                                         url: server.url("kosmos-9.9.9-x86_64.bin"), digest: nil),
                        ])
        let f = Fetch(release: r, cache: dir)
        let files = try await f.run([r.kernel(for: .x86_64)!])
        XCTAssertEqual(try Data(contentsOf: files["kosmos-9.9.9-x86_64.bin"]!), body)

        // Wrong on the server: thrown away, fetched once more, then refused.
        try FileManager.default.removeItem(at: files["kosmos-9.9.9-x86_64.bin"]!)
        var changed = body
        changed[0] ^= 1
        server.files["kosmos-9.9.9-x86_64.bin"] = changed
        let before = server.requests.filter { $0.path.hasSuffix(".bin") }.count
        do { _ = try await Fetch(release: r, cache: dir).run([r.kernel(for: .x86_64)!]); XCTFail("taken") } catch {
            XCTAssertEqual(error as? DownloadError, .wrongSum(name: "kosmos-9.9.9-x86_64.bin"))
        }
        XCTAssertEqual(server.requests.filter { $0.path.hasSuffix(".bin") }.count - before, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: files["kosmos-9.9.9-x86_64.bin"]!.path))
    }

    func testFetchRefusesAFileWithNoSum() async throws {
        server.files["SHA256SUMS"] = Data("\n".utf8)
        let r = Release(tag: "v1.0.0", version: KosmosVersion("1.0.0")!, title: "", notes: "", published: nil,
                        assets: [
                            ReleaseAsset(name: "SHA256SUMS", size: 1, url: server.url("SHA256SUMS"), digest: nil),
                            ReleaseAsset(name: "kosmos-1.0.0-x86_64.bin", size: Int64(body.count),
                                         url: server.url("kernel.bin"), digest: nil),
                        ])
        do { _ = try await Fetch(release: r, cache: dir).run([r.kernel(for: .x86_64)!]); XCTFail("taken") } catch {
            XCTAssertEqual(error as? DownloadError, .noSum(name: "kosmos-1.0.0-x86_64.bin"))
        }
    }
}

final class Locked<T>: @unchecked Sendable {
    private var v: T
    private let lock = NSLock()
    init(_ v: T) { self.v = v }
    var value: T { lock.withLock { v } }
    func set(_ n: T) { lock.withLock { v = n } }
}
