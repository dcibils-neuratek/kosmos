// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// H2: the newest release, from GitHub's API, without an account. GitHub
// allows 60 such requests an hour from one address; the launcher asks when
// it starts and once a day while it is open.
//
// What a release has today (0.12.185): `kosmos-<v>-x86_64.bin`, the kernel
// and the system; `kosmos-<v>-home.img.gz`, the disk that is `/Home`;
// `run-kosmos-x86.sh`; and `SHA256SUMS`. Nothing here knows those names
// beyond their shapes, the same rule `get-and-run-kosmos.sh` keeps.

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

    public var kernel: ReleaseAsset? {
        asset { $0.hasPrefix("kosmos-") && $0.hasSuffix("-x86_64.bin") }
    }
    public var home: ReleaseAsset? {
        asset { $0.hasPrefix("kosmos-") && $0.hasSuffix("-home.img.gz") }
    }
    public var sums: ReleaseAsset? { asset { $0 == "SHA256SUMS" } }

    /// Packages for an existing /Home (H7). No release publishes them yet,
    /// so this is how the window knows to warn that installed applications
    /// may need reinstalling.
    public var hasPackages: Bool {
        assets.contains { $0.name == "index.txt" || $0.name.hasPrefix("packages") }
    }

    /// What a new machine downloads.
    public var newMachineBytes: Int64 { (kernel?.size ?? 0) + (home?.size ?? 0) + (sums?.size ?? 0) }
    /// What updating a machine downloads: the kernel; /Home is kept.
    public var updateBytes: Int64 { (kernel?.size ?? 0) + (sums?.size ?? 0) }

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
