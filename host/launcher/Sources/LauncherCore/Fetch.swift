// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// A release's files into the cache, every one checked.
//
// `SHA256SUMS` comes first, held to the digest GitHub gives for it when
// there is one; then each file, held to its line in `SHA256SUMS` (and to
// GitHub's digest too, when both exist and so must agree). A file whose sum
// is wrong is thrown away and downloaded once more; wrong twice, it is
// refused and nothing on any machine is changed.

import Foundation

public struct FetchProgress: Sendable, Equatable {
    public var file: String
    public var fileIndex: Int
    public var fileCount: Int
    public var current: DownloadProgress
    /// Over every file of this fetch.
    public var receivedAll: Int64
    public var totalAll: Int64

    public init(file: String, fileIndex: Int, fileCount: Int, current: DownloadProgress,
                receivedAll: Int64, totalAll: Int64) {
        self.file = file; self.fileIndex = fileIndex; self.fileCount = fileCount
        self.current = current; self.receivedAll = receivedAll; self.totalAll = totalAll
    }
}

public final class Fetch: @unchecked Sendable {
    public let release: Release
    public let folder: URL
    public var progress: (@Sendable (FetchProgress) -> Void)?

    private let lock = NSLock()
    private var current: Download?
    private var stopped: DownloadError?

    public init(release: Release, cache: URL) {
        self.release = release
        self.folder = cache.appendingPathComponent(release.tag, isDirectory: true)
    }

    public func pause() { halt(.paused) }
    public func cancel() { halt(.cancelled) }

    private func halt(_ why: DownloadError) {
        lock.lock()
        stopped = why
        let d = current
        lock.unlock()
        if why == .cancelled { d?.cancel() } else { d?.pause() }
    }

    /// Downloads `assets` (and SHA256SUMS) and returns where each one is.
    public func run(_ assets: [ReleaseAsset]) async throws -> [String: URL] {
        lock.withLock { stopped = nil }
        guard let sumsAsset = release.sums else { throw DownloadError.noSum(name: "SHA256SUMS") }

        let total = ([sumsAsset] + assets).reduce(Int64(0)) { $0 + $1.size }
        var done: Int64 = 0
        var out: [String: URL] = [:]

        // The sums file itself: GitHub's digest is the only thing to hold
        // it to, and without one it is taken as it comes.
        let sumsURL = folder.appendingPathComponent(sumsAsset.name)
        if let d = Self.hex(sumsAsset.digest) {
            try await one(sumsAsset, sha256: d, index: 0, count: assets.count + 1,
                          before: done, total: total)
        } else {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let (data, _) = try await URLSession.shared.data(from: sumsAsset.url)
            try data.write(to: sumsURL, options: .atomic)
        }
        done += sumsAsset.size
        out[sumsAsset.name] = sumsURL
        let sums = SHA256Sums(try String(contentsOf: sumsURL, encoding: .utf8))

        for (i, asset) in assets.enumerated() {
            guard let want = sums[asset.name] else { throw DownloadError.noSum(name: asset.name) }
            if let d = Self.hex(asset.digest), d != want {
                throw DownloadError.wrongSum(name: asset.name)
            }
            try await one(asset, sha256: want, index: i + 1, count: assets.count + 1,
                          before: done, total: total)
            done += asset.size
            out[asset.name] = folder.appendingPathComponent(asset.name)
        }
        return out
    }

    private func one(_ asset: ReleaseAsset, sha256: String, index: Int, count: Int,
                     before: Int64, total: Int64) async throws {
        for attempt in 0..<2 {
            let d = Download(url: asset.url, destination: folder.appendingPathComponent(asset.name),
                             expectedSize: asset.size, sha256: sha256)
            let cb = progress
            d.progress = { p in
                cb?(FetchProgress(file: asset.name, fileIndex: index, fileCount: count, current: p,
                                  receivedAll: before + p.received, totalAll: total))
            }
            let halted: DownloadError? = lock.withLock {
                if stopped == nil { current = d }
                return stopped
            }
            if let halted { throw halted }
            do {
                try await d.run()
                return
            } catch DownloadError.wrongSum(let name) where attempt == 0 {
                _ = name   // once more, from the start
                continue
            }
        }
    }

    /// `sha256:<hex>` to `<hex>`.
    static func hex(_ digest: String?) -> String? {
        guard let d = digest, d.hasPrefix("sha256:") else { return nil }
        return String(d.dropFirst(7)).lowercased()
    }
}
