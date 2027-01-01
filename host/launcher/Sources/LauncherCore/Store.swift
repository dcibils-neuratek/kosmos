// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// The machines on disk. One folder each, under the machines folder the
// person chose on the first run:
//
//   machine.json      its settings and the version of Kosmos it has
//   kernel.bin        the kernel and the system; an ELF for an ARM
//                     machine, under the same name because QEMU's
//                     `-kernel` reads either and one name keeps updates
//                     and Go Back the same for both
//   kernel.previous   the one before an update, until the new one has
//                     reached the desktop once
//   essentials/       the apps that came with this version, which Kosmos
//                     takes onto its disk (Essentials.swift)
//   essentials.previous/   the ones that came with kernel.previous
//   home.img          the disk that is /Home
//   screen.png        its screen, as QEMU last showed it
//
// Deleting a machine puts its folder in the Trash; the launcher never
// deletes one for good.

import Foundation

public struct Places: Sendable, Equatable {
    public var machines: URL
    public var cache: URL
    public var logs: URL

    public init(machines: URL, cache: URL, logs: URL) {
        self.machines = machines
        self.cache = cache
        self.logs = logs
    }

    public static var defaultMachines: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Kosmos Launcher/Machines", isDirectory: true)
    }

    /// `KOSMOS_LAUNCHER_ROOT=<folder>` keeps machines, downloads and logs
    /// under one folder instead of ~/Library: for trying the launcher out
    /// without touching the person's own machines.
    public static var testRoot: URL? {
        ProcessInfo.processInfo.environment["KOSMOS_LAUNCHER_ROOT"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    public static func standard(machines: URL = defaultMachines) -> Places {
        if let root = testRoot {
            return Places(machines: root.appendingPathComponent("Machines", isDirectory: true),
                          cache: root.appendingPathComponent("Cache", isDirectory: true),
                          logs: root.appendingPathComponent("Logs", isDirectory: true))
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        return Places(machines: machines,
                      cache: home.appendingPathComponent("Library/Caches/Kosmos Launcher", isDirectory: true),
                      logs: home.appendingPathComponent("Library/Logs/Kosmos Launcher", isDirectory: true))
    }
}

public struct MachineRecord: Codable, Equatable, Sendable {
    public var settings: MachineSettings
    public var version: KosmosVersion?
    /// The version `kernel.previous` holds, while there is one.
    public var previousVersion: KosmosVersion?
    public var lastStarted: Date?
    /// The size the disk was made at; it cannot grow yet (diskfs G2).
    public var diskBytes: Int64?

    public init(settings: MachineSettings, version: KosmosVersion?) {
        self.settings = settings
        self.version = version
    }
}

public struct Machine: Identifiable, Equatable, Sendable {
    public var folder: URL
    public var record: MachineRecord

    public var id: String { folder.lastPathComponent }
    public var name: String { record.settings.name }
    public var kernel: URL { folder.appendingPathComponent("kernel.bin") }
    public var previousKernel: URL { folder.appendingPathComponent("kernel.previous") }
    public var essentials: URL { folder.appendingPathComponent("essentials", isDirectory: true) }
    public var previousEssentials: URL { folder.appendingPathComponent("essentials.previous", isDirectory: true) }
    public var home: URL { folder.appendingPathComponent("home.img") }
    public var screen: URL { folder.appendingPathComponent("screen.png") }
    public var recordURL: URL { folder.appendingPathComponent("machine.json") }

    public var canGoBack: Bool {
        record.previousVersion != nil && FileManager.default.fileExists(atPath: previousKernel.path)
    }

    /// The bytes the disk takes on this computer, which is less than its
    /// size because the image is sparse.
    public var diskBytesUsedHere: Int64? {
        guard let v = try? home.resourceValues(forKeys: [.totalFileAllocatedSizeKey]) else { return nil }
        return v.totalFileAllocatedSize.map(Int64.init)
    }

    public var diskBytes: Int64? {
        record.diskBytes ?? (try? FileManager.default.attributesOfItem(atPath: home.path)[.size] as? Int64)
    }
}

public enum StoreError: Error, LocalizedError {
    case missing(String)
    case nothingToGoBackTo
    /// The release was not built for this machine's processor.
    case noBuild(Architecture, KosmosVersion)

    public var errorDescription: String? {
        switch self {
        case .missing(let what): return "\(what) is missing."
        case .nothingToGoBackTo: return "There is no earlier version to go back to."
        case let .noBuild(arch, v):
            return "Kosmos \(v) has no \(arch.displayName) build, so there is no update for this machine."
        }
    }
}

public struct Store: Sendable {
    public var places: Places

    public init(places: Places) { self.places = places }

    public func machines() -> [Machine] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: places.machines,
                                                      includingPropertiesForKeys: nil) else { return [] }
        return items.compactMap { try? load($0) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public func load(_ folder: URL) throws -> Machine {
        let data = try Data(contentsOf: folder.appendingPathComponent("machine.json"))
        let r = try JSONDecoder.launcher.decode(MachineRecord.self, from: data)
        return Machine(folder: folder, record: r)
    }

    public func save(_ m: Machine) throws {
        let data = try JSONEncoder.launcher.encode(m.record)
        try data.write(to: m.recordURL, options: .atomic)
    }

    /// A folder name from a machine's name: letters, digits, spaces and
    /// dashes, and a number after it when the name is taken.
    public func freshFolder(for name: String) -> URL {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_"))
        var base = String(name.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" })
            .trimmingCharacters(in: .whitespaces)
        if base.isEmpty { base = "Machine" }
        base = String(base.prefix(60))
        var candidate = places.machines.appendingPathComponent(base, isDirectory: true)
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = places.machines.appendingPathComponent("\(base) \(n)", isDirectory: true)
            n += 1
        }
        return candidate
    }

    /// A machine from a release's kernel and gzipped home image.
    public func create(settings: MachineSettings, version: KosmosVersion?,
                       kernel: URL, homeGz: URL,
                       progress: ((Double) -> Void)? = nil) throws -> Machine {
        let fm = FileManager.default
        try fm.createDirectory(at: places.machines, withIntermediateDirectories: true)
        let folder = freshFolder(for: settings.name)
        let building = folder.appendingPathExtension("making")
        try? fm.removeItem(at: building)
        try fm.createDirectory(at: building, withIntermediateDirectories: true)
        do {
            try fm.copyItem(at: kernel, to: building.appendingPathComponent("kernel.bin"))
            try Unpack.gunzip(homeGz, to: building.appendingPathComponent("home.img"), progress: progress)
            var record = MachineRecord(settings: settings, version: version)
            record.diskBytes = try fm.attributesOfItem(
                atPath: building.appendingPathComponent("home.img").path)[.size] as? Int64
            try JSONEncoder.launcher.encode(record)
                .write(to: building.appendingPathComponent("machine.json"), options: .atomic)
            // Renamed whole at the end, so a machine half made never shows.
            try fm.moveItem(at: building, to: folder)
        } catch {
            try? fm.removeItem(at: building)
            throw error
        }
        return try load(folder)
    }

    /// A copy, disk and all. On APFS the copy is a clone and costs nothing
    /// until either side writes.
    public func duplicate(_ m: Machine, as name: String) throws -> Machine {
        let folder = freshFolder(for: name)
        try FileManager.default.copyItem(at: m.folder, to: folder)
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("screen.png"))
        var copy = try load(folder)
        copy.record.settings.name = name
        copy.record.lastStarted = nil
        try save(copy)
        return copy
    }

    public func rename(_ m: Machine, to name: String) throws -> Machine {
        var m = m
        m.record.settings.name = name
        let folder = freshFolder(for: name)
        try FileManager.default.moveItem(at: m.folder, to: folder)
        m.folder = folder
        try save(m)
        return m
    }

    /// To the Trash, never deleted for good. Returns where it went.
    @discardableResult
    public func trash(_ m: Machine) throws -> URL? {
        var out: NSURL?
        try FileManager.default.trashItem(at: m.folder, resultingItemURL: &out)
        return out as URL?
    }

    /// H6: a new kernel in with its Essentials, the old ones kept as
    /// `.previous`, /Home not touched. The Essentials unpack first, so a
    /// damaged file changes nothing.
    public func update(_ m: Machine, kernel newKernel: URL, essentials zip: URL? = nil,
                       version: KosmosVersion) throws -> Machine {
        let fm = FileManager.default
        guard fm.fileExists(atPath: newKernel.path) else { throw StoreError.missing("The new kernel") }
        var m = m
        let fresh = m.folder.appendingPathComponent("essentials.new", isDirectory: true)
        try? fm.removeItem(at: fresh)
        if let zip { try Unpack.unzip(zip, to: fresh) }

        try? fm.removeItem(at: m.previousEssentials)
        if fm.fileExists(atPath: m.essentials.path) { try fm.moveItem(at: m.essentials, to: m.previousEssentials) }
        if zip != nil { try fm.moveItem(at: fresh, to: m.essentials) }

        try? fm.removeItem(at: m.previousKernel)
        if fm.fileExists(atPath: m.kernel.path) {
            try fm.moveItem(at: m.kernel, to: m.previousKernel)
            m.record.previousVersion = m.record.version
        }
        try fm.copyItem(at: newKernel, to: m.kernel)
        m.record.version = version
        try save(m)
        return m
    }

    /// H6 from a release's downloaded files: the kernel for the machine's
    /// own architecture, never another's. `files` is what `Fetch.run` gave.
    public func update(_ m: Machine, from r: Release, files: [String: URL]) throws -> Machine {
        let arch = m.record.settings.architecture
        guard let k = r.kernel(for: arch) else { throw StoreError.noBuild(arch, r.version) }
        guard let url = files[k.name] else { throw StoreError.missing(k.name) }
        let essentials = r.essentials(for: arch)
        if let e = essentials, files[e.name] == nil { throw StoreError.missing(e.name) }
        return try update(m, kernel: url, essentials: essentials.flatMap { files[$0.name] }, version: r.version)
    }

    /// Back to the kernel before the update, and its Essentials.
    public func goBack(_ m: Machine) throws -> Machine {
        let fm = FileManager.default
        guard m.canGoBack else { throw StoreError.nothingToGoBackTo }
        var m = m
        try? fm.removeItem(at: m.kernel)
        try fm.moveItem(at: m.previousKernel, to: m.kernel)
        try? fm.removeItem(at: m.essentials)
        if fm.fileExists(atPath: m.previousEssentials.path) {
            try fm.moveItem(at: m.previousEssentials, to: m.essentials)
        }
        m.record.version = m.record.previousVersion
        m.record.previousVersion = nil
        try save(m)
        return m
    }

    /// After a run: a new kernel whose console says it reached the desktop
    /// is kept, and the one before it goes. Returns the machine as it is now.
    public func afterRun(_ m: Machine, log: String) throws -> Machine {
        guard m.canGoBack, MachineRun.reachedDesktop(log) else { return m }
        return try keepUpdate(m)
    }

    /// After the new kernel reached the desktop: the old one can go.
    public func keepUpdate(_ m: Machine) throws -> Machine {
        var m = m
        try? FileManager.default.removeItem(at: m.previousKernel)
        try? FileManager.default.removeItem(at: m.previousEssentials)
        m.record.previousVersion = nil
        try save(m)
        return m
    }
}

extension JSONEncoder {
    static var launcher: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }
}

extension JSONDecoder {
    static var launcher: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
