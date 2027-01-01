// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// H2: the newest release, from GitHub's API, without an account. GitHub
// allows 60 such requests an hour from one address; the launcher asks when
// it starts and once a day while it is open.
//
// What a release has (0.12.185 on): `kosmos-<v>-x86_64.bin`, the kernel
// and the system; `kosmos-<v>-home.img.gz`, the disk that is `/Home`;
// `run-kosmos-x86.sh`; and `SHA256SUMS`. From the release after 0.12.208 it
// may carry AArch64 as well: `kosmos-<v>-aarch64.elf` and
// `kosmos-<v>-home-aarch64.img.gz`. Nothing here knows those names beyond
// their shapes, the same rule `get-and-run-kosmos.sh` keeps. The x86-64
// home's shape, `-home.img.gz`, does not match the AArch64 one's,
// `-home-aarch64.img.gz`, and a test holds that.

import Foundation

public struct ReleaseAsset: Equatable, Sendable {
    public var name: String
    public var size: Int64
    public var url: URL
    /// GitHub's own `sha256:...`, when it gives one.
    public var digest: String?

    public init(name: String, size: Int64, url: URL, digest: String?) {
        self.name = name; self.size = size; self.url = url; self.digest = digest
    }
}

public struct Release: Equatable, Sendable {
    public var tag: String
    public var version: KosmosVersion
    public var title: String
    public var notes: String
    public var published: Date?
    public var assets: [ReleaseAsset]

    public init(tag: String, version: KosmosVersion, title: String, notes: String,
                published: Date?, assets: [ReleaseAsset]) {
        self.tag = tag; self.version = version; self.title = title
        self.notes = notes; self.published = published; self.assets = assets
    }

    public func asset(where match: (String) -> Bool) -> ReleaseAsset? {
        assets.first { match($0.name) }
    }

    /// The kernel and the system for a machine of this architecture.
    public func kernel(for arch: Architecture) -> ReleaseAsset? {
        let end = arch == .x86_64 ? "-x86_64.bin" : "-aarch64.elf"
        return asset { $0.hasPrefix("kosmos-") && $0.hasSuffix(end) }
    }
    /// The gzipped /Home a new machine of this architecture starts from.
    public func home(for arch: Architecture) -> ReleaseAsset? {
        let end = arch == .x86_64 ? "-home.img.gz" : "-home-aarch64.img.gz"
        return asset { $0.hasPrefix("kosmos-") && $0.hasSuffix(end) }
    }
    /// The apps that travel with this version, for a machine that has a disk
    /// already (docs/packages.md P8). Releases before 0.12.571 have none.
    public func essentials(for arch: Architecture) -> ReleaseAsset? {
        asset { $0.hasPrefix("kosmos-") && $0.hasSuffix("-essentials-\(arch.rawValue).zip") }
    }
    public var sums: ReleaseAsset? { asset { $0 == "SHA256SUMS" } }

    /// True when a new machine of this architecture can be made from it.
    public func has(_ arch: Architecture) -> Bool { kernel(for: arch) != nil && home(for: arch) != nil }

    /// The files that update machines of these architectures: each one's
    /// kernel and Essentials, x86-64 first, and none for an architecture it
    /// does not carry.
    public func updateFiles(for archs: [Architecture]) -> [ReleaseAsset] {
        Architecture.allCases.filter(archs.contains).flatMap { arch in
            kernel(for: arch).map { [$0] + [essentials(for: arch)].compactMap { $0 } } ?? []
        }
    }

    /// The architectures it carries, x86-64 first.
    public var architectures: [Architecture] { Architecture.allCases.filter(has) }

    /// What a new machine gets unless the person chooses: this computer's
    /// own architecture when the release carries it, since that one runs at
    /// full speed, and x86-64 otherwise, which every release has.
    public func newMachineArchitecture(on host: HostInfo) -> Architecture {
        has(host.native) ? host.native : .x86_64
    }

    /// Packages for an existing /Home (H7). No release publishes them yet,
    /// so this is how the window knows to warn that installed applications
    /// may need reinstalling.
    public var hasPackages: Bool {
        assets.contains { $0.name == "index.txt" || $0.name.hasPrefix("packages") }
    }

    /// What a new machine of this architecture downloads.
    public func newMachineBytes(for arch: Architecture) -> Int64 {
        (kernel(for: arch)?.size ?? 0) + (home(for: arch)?.size ?? 0) + (sums?.size ?? 0)
    }
    /// What updating a machine downloads. /Home is kept.
    public func updateBytes(for arch: Architecture) -> Int64 { updateBytes(for: [arch]) }
    /// Updating machines of several architectures, with one sums file.
    public func updateBytes(for archs: Set<Architecture>) -> Int64 {
        updateFiles(for: Array(archs)).reduce(sums?.size ?? 0) { $0 + $1.size }
    }

    /// The notes' lines that are list items, for the "New since" list.
    public var noteItems: [String] {
        notes.split(whereSeparator: \.isNewline).compactMap { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            for mark in ["- ", "* "] where t.hasPrefix(mark) {
                return String(t.dropFirst(mark.count))
            }
            return nil
        }
    }
}

public enum ReleaseError: Error, LocalizedError, Equatable {
    case notAnswered(Int)
    case unreadable(String)

    public var errorDescription: String? {
        switch self {
        case .notAnswered(let code):
            return code == 403
                ? "GitHub refused to answer (too many requests from here). It will try again later."
                : "GitHub answered \(code)."
        case .unreadable(let why): return "GitHub's answer could not be read: \(why)"
        }
    }
}

public enum Releases {
    public static func latestURL(repository: String = Launcher.repository) -> URL {
        URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
    }

    /// The API's answer to a `Release`.
    public static func parse(_ data: Data) throws -> Release {
        struct Asset: Decodable {
            let name: String
            let size: Int64
            let browser_download_url: URL
            let digest: String?
        }
        struct Answer: Decodable {
            let tag_name: String
            let name: String?
            let body: String?
            let published_at: String?
            let assets: [Asset]
        }
        let a: Answer
        do { a = try JSONDecoder().decode(Answer.self, from: data) } catch {
            throw ReleaseError.unreadable("\(error)")
        }
        guard let v = KosmosVersion(a.tag_name) else {
            throw ReleaseError.unreadable("the tag \(a.tag_name) is not a version")
        }
        let date = a.published_at.flatMap { ISO8601DateFormatter().date(from: $0) }
        return Release(tag: a.tag_name, version: v, title: a.name ?? a.tag_name,
                       notes: a.body ?? "", published: date,
                       assets: a.assets.map {
                           ReleaseAsset(name: $0.name, size: $0.size,
                                        url: $0.browser_download_url, digest: $0.digest)
                       })
    }

    public static func latest(session: URLSession = .shared,
                              url: URL = latestURL()) async throws -> Release {
        var req = URLRequest(url: url)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("KosmosLauncher/\(Launcher.version)", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 30
        let (data, response) = try await session.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw ReleaseError.notAnswered(code) }
        return try parse(data)
    }
}

/// `SHA256SUMS`: `<64 hex>  <name>` a line, as `shasum -a 256` writes it.
public struct SHA256Sums: Equatable, Sendable {
    public var byName: [String: String]

    public init(_ text: String) {
        var out: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(maxSplits: 1, whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count == 2 else { continue }
            let sum = parts[0].lowercased()
            var name = parts[1].trimmingCharacters(in: .whitespaces)
            if name.hasPrefix("*") { name.removeFirst() }   // binary mode
            guard sum.count == 64, sum.allSatisfy(\.isHexDigit) else { continue }
            out[name] = sum
        }
        byName = out
    }

    public subscript(name: String) -> String? { byName[name] }
}
