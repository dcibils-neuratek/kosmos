// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// H9: finding QEMU. It is never bundled (decision 3): the person's own,
// where Homebrew puts it or on PATH, and its version read from
// `qemu-system-x86_64 --version`. When it is missing the window shows how
// to install it, with Homebrew's own line when brew is missing too.
//
// An AArch64 machine needs `qemu-system-aarch64`. Homebrew's `qemu` puts
// both programs in one folder, so the one found first is where the other
// is looked for, and only then everywhere else.

import Foundation

public struct QEMUInstall: Equatable, Sendable {
    public var path: String
    public var version: KosmosVersion

    public init(path: String, version: KosmosVersion) {
        self.path = path; self.version = version
    }

    /// Where this install's program for an architecture would be: beside
    /// the one that was found.
    public func executable(for arch: Architecture) -> String {
        ((path as NSString).deletingLastPathComponent as NSString)
            .appendingPathComponent(QEMULocator.program(for: arch))
    }
}

public enum QEMUError: Error, LocalizedError, Equatable {
    /// QEMU is there, without the program this machine's architecture needs.
    case noProgram(Architecture, beside: String)

    public var errorDescription: String? {
        switch self {
        case let .noProgram(arch, beside):
            return "\(QEMULocator.program(for: arch)) is not installed beside \(beside), and an "
                + "\(arch.displayName) machine needs it. Homebrew's QEMU has both: \(QEMULocator.brewInstall)."
        }
    }
}

public enum QEMUSearch: Equatable, Sendable {
    case found(QEMUInstall)
    /// There, and older than the launcher needs.
    case tooOld(QEMUInstall)
    /// Not there; `brew` is where brew is, or nil when it is missing too.
    case missing(brew: String?)
}

public struct QEMULocator: Sendable {
    /// `screendump`'s PNG format arrived in 7.1, and `-chardev file`'s
    /// append long before; 8.0 is a round number above both.
    public static let minimum = KosmosVersion("8.0.0")!
    public static let program = "qemu-system-x86_64"

    public static func program(for arch: Architecture) -> String {
        arch == .x86_64 ? "qemu-system-x86_64" : "qemu-system-aarch64"
    }

    /// Homebrew's prefix on Apple silicon, then on an Intel Mac, then
    /// MacPorts'.
    public static let knownFolders = ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin"]

    public static let brewInstall = "brew install qemu"
    public static let homebrewInstall =
        "/bin/bash -c \"$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)\""

    public var folders: [String]
    public var pathVariable: String

    public init(folders: [String] = QEMULocator.knownFolders,
                pathVariable: String = ProcessInfo.processInfo.environment["PATH"] ?? "") {
        self.folders = folders
        self.pathVariable = pathVariable
    }

    /// Every folder looked in, in order, without repeats. An application
    /// started from the Finder gets a short PATH, which is why the known
    /// folders come first.
    public var searchOrder: [String] {
        var seen = Set<String>()
        return (folders + pathVariable.split(separator: ":").map(String.init))
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    public func candidates(named name: String) -> [String] {
        searchOrder.map { ($0 as NSString).appendingPathComponent(name) }
            .filter {
                var dir: ObjCBool = false
                return FileManager.default.fileExists(atPath: $0, isDirectory: &dir) && !dir.boolValue
                    && FileManager.default.isExecutableFile(atPath: $0)
            }
    }

    public func search() -> QEMUSearch {
        for path in candidates(named: Self.program) {
            guard let out = try? Self.run(path, ["--version"]),
                  let version = Self.parseVersion(out) else { continue }
            let install = QEMUInstall(path: path, version: version)
            return version < Self.minimum ? .tooOld(install) : .found(install)
        }
        return .missing(brew: candidates(named: "brew").first)
    }

    /// The program that runs a machine of this architecture, given the
    /// install `search` found: beside it first, then wherever QEMU is
    /// looked for. Its version is not read again: the two come together.
    public func executable(for arch: Architecture, install: QEMUInstall) throws -> String {
        let beside = install.executable(for: arch)
        if FileManager.default.isExecutableFile(atPath: beside) { return beside }
        if let elsewhere = candidates(named: Self.program(for: arch)).first { return elsewhere }
        throw QEMUError.noProgram(arch,
                                  beside: (install.path as NSString).deletingLastPathComponent)
    }

    /// `QEMU emulator version 11.1.1` (Homebrew), or with a suffix such as
    /// `8.2.2 (Debian 1:8.2.2+ds-0ubuntu1)`.
    public static func parseVersion(_ text: String) -> KosmosVersion? {
        guard let r = text.range(of: "version ") else { return nil }
        let rest = text[r.upperBound...]
        let number = rest.prefix { $0.isNumber || $0 == "." }
        return KosmosVersion(String(number))
    }

    static func run(_ path: String, _ args: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = Pipe()
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}
