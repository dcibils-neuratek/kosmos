// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// The launcher's own version, and the three-number versions Kosmos's
// releases are tagged with (`v0.12.185`).

import Foundation

public enum Launcher {
    /// The launcher's version. The bundling script reads it from here, so
    /// the zip's name and the About window can never disagree.
    public static let version = "0.2.0"
    public static let name = "Kosmos Launcher"
    /// The repository the releases come from (`git remote -v`).
    public static let repository = "dcibils-neuratek/kosmos"
}

/// `major.minor.revision`, compared as numbers: 0.10.0 is newer than 0.9.9.
public struct KosmosVersion: Comparable, Hashable, Codable, CustomStringConvertible, Sendable {
    public let parts: [Int]

    public init?(_ text: String) {
        var t = text.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("v") || t.hasPrefix("V") { t.removeFirst() }
        let pieces = t.split(separator: ".", omittingEmptySubsequences: false)
        guard !pieces.isEmpty, pieces.count <= 4 else { return nil }
        var out: [Int] = []
        for p in pieces {
            guard let n = Int(p), n >= 0 else { return nil }
            out.append(n)
        }
        parts = out
    }

    public var description: String { parts.map(String.init).joined(separator: ".") }

    /// 1.2 and 1.2.0 are the same version.
    private var significant: [Int] {
        var p = parts
        while p.count > 1, p.last == 0 { p.removeLast() }
        return p
    }

    public static func == (a: KosmosVersion, b: KosmosVersion) -> Bool { a.significant == b.significant }
    public func hash(into h: inout Hasher) { h.combine(significant) }

    public static func < (a: KosmosVersion, b: KosmosVersion) -> Bool {
        let n = max(a.parts.count, b.parts.count)
        for i in 0..<n {
            let x = i < a.parts.count ? a.parts[i] : 0
            let y = i < b.parts.count ? b.parts[i] : 0
            if x != y { return x < y }
        }
        return false
    }

    public init(from decoder: Decoder) throws {
        let s = try decoder.singleValueContainer().decode(String.self)
        guard let v = KosmosVersion(s) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "not a version: \(s)"))
        }
        self = v
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(description)
    }
}
