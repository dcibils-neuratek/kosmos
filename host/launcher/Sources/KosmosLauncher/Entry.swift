// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// Where the launcher starts. With no arguments it is the window; with one
// of the words below it does that one thing in the terminal, through the
// same LauncherCore the window uses, and exits:
//
//   "Kosmos Launcher" --self-test         QEMU found, this Mac, a command line
//   "Kosmos Launcher" --check             the newest release
//   "Kosmos Launcher" --list              the machines
//   "Kosmos Launcher" --new NAME          download the newest release, make a machine
//   "Kosmos Launcher" --command NAME      the machine's QEMU command line
//   "Kosmos Launcher" --update NAME       the newest kernel into it, /Home kept
//   "Kosmos Launcher" --go-back NAME      back to the kernel before the update
//   "Kosmos Launcher" --snapshot FOLDER   the window and its sheets as PNGs
//   "Kosmos Launcher" --start NAME [SECONDS]
//                                         start it, take its picture after
//                                         SECONDS (90), Stop, and report

import AppKit
import Foundation
import LauncherCore

@main
enum Entry {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.first == "--snapshot", args.count > 1 {
            MainActor.assumeIsolated { Snapshot.run(into: URL(fileURLWithPath: args[1], isDirectory: true)) }
            exit(0)
        }
        if let first = args.first, first.hasPrefix("--") {
            exit(CLI.run(args))
        }
        KosmosLauncherApp.main()
    }
}

enum CLI {
    static func run(_ args: [String]) -> Int32 {
        var code: Int32 = 0
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            do { try await dispatch(args) } catch {
                FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
                code = 1
            }
            done.signal()
        }
        done.wait()
        return code
    }

    static var store: Store {
        let saved = UserDefaults.standard.string(forKey: Preferences.machinesFolderKey)
        return Store(places: .standard(machines: saved.map { URL(fileURLWithPath: $0) } ?? Places.defaultMachines))
    }

    static func machine(_ name: String) throws -> Machine {
        guard let m = store.machines().first(where: { $0.name == name || $0.id == name }) else {
            throw StoreError.missing("A machine called \(name)")
        }
        return m
    }

    static func qemu() throws -> QEMUInstall {
        switch QEMULocator().search() {
        case .found(let q): return q
        case .tooOld(let q): throw StoreError.missing("A QEMU newer than \(q.version) (\(q.path))")
        case .missing: throw StoreError.missing("qemu-system-x86_64 (\(QEMULocator.brewInstall))")
        }
    }

    static func say(_ s: String) { print(s); fflush(stdout) }

    static func dispatch(_ args: [String]) async throws {
        let host = HostInfo.current
        switch args[0] {
        case "--version":
            say("\(Launcher.name) \(Launcher.version)")
        case "--self-test":
            say("\(Launcher.name) \(Launcher.version)")
            say("host: \(host.cpu.rawValue), \(host.memoryGB) GB, \(host.cores) cores"
                + (host.emulatesRelease ? ", releases run emulated" : ""))
            switch QEMULocator().search() {
            case .found(let q): say("qemu: \(q.path), version \(q.version)")
            case .tooOld(let q): say("qemu: \(q.path), version \(q.version), older than \(QEMULocator.minimum)")
            case .missing(let brew): say("qemu: missing; brew is \(brew ?? "missing too")")
            }
            say("machines: \(store.places.machines.path), \(store.machines().count) of them")
            let c = QEMUCommand.make(settings: MachineSettings(name: "Test"),
                                     kernel: "kosmos-x86_64.bin", home: "kosmos-home.img",
                                     host: host, console: .stdio)
            say("default command: \(c.shellLine)")
        case "--check":
            let r = try await Releases.latest()
            say("newest: \(r.tag), \(r.title), published \(r.published.map { "\($0)" } ?? "?")")
            for a in r.assets { say("  \(a.name)  \(a.size)  \(a.digest ?? "")") }
            say("packages published: \(r.hasPackages ? "yes" : "no")")
        case "--list":
            for m in store.machines() {
                say("\(m.name)  \(m.record.version.map { "\($0)" } ?? "?")  \(m.folder.path)")
            }
        case "--command":
            guard args.count > 1 else { throw StoreError.missing("A machine's name") }
            let m = try machine(args[1])
            let run = MachineRun(machine: m, qemu: try qemu().path, host: host, places: store.places)
            say(run.command.shellLine)
        case "--new":
            guard args.count > 1 else { throw StoreError.missing("A machine's name") }
            let r = try await Releases.latest()
            guard let k = r.kernel, let h = r.home else { throw StoreError.missing("The release's kernel or disk") }
            let f = Fetch(release: r, cache: store.places.cache)
            let last = Locked(-1)
            f.progress = { p in
                let pct = Int((Double(p.receivedAll) / Double(max(1, p.totalAll))) * 100)
                if last.swap(pct) != pct && pct % 5 == 0 {
                    say("  \(p.file): \(pct)% of all, \(Int(p.current.bytesPerSecond / 1_000_000)) MB/s")
                }
            }
            let files = try await f.run([k, h])
            say("checked against \(r.tag)'s SHA256SUMS")
            let m = try store.create(settings: MachineSettings(name: args[1]), version: r.version,
                                     kernel: files[k.name]!, homeGz: files[h.name]!)
            say("made \(m.name) at \(m.folder.path); disk \(m.diskBytes ?? 0) bytes, \(m.diskBytesUsedHere ?? 0) used here")
        case "--update":
            guard args.count > 1 else { throw StoreError.missing("A machine's name") }
            let m = try machine(args[1])
            let r = try await Releases.latest()
            guard let k = r.kernel else { throw StoreError.missing("The release's kernel") }
            guard (m.record.version ?? KosmosVersion("0")!) < r.version else {
                say("\(m.name) already has \(r.version)"); return
            }
            let files = try await Fetch(release: r, cache: store.places.cache).run([k])
            let u = try store.update(m, kernel: files[k.name]!, version: r.version)
            say("\(u.name): \(u.record.previousVersion.map { "\($0)" } ?? "?") -> \(r.version), /Home kept; "
                + (r.hasPackages ? "packages published" : "no packages published: installed applications may need reinstalling"))
        case "--go-back":
            guard args.count > 1 else { throw StoreError.missing("A machine's name") }
            let m = try store.goBack(try machine(args[1]))
            say("\(m.name) is back on \(m.record.version.map { "\($0)" } ?? "?")")
        case "--start":
            guard args.count > 1 else { throw StoreError.missing("A machine's name") }
            let m = try machine(args[1])
            let seconds = args.count > 2 ? Double(args[2]) ?? 90 : 90
            let run = MachineRun(machine: m, qemu: try qemu().path, host: host, places: store.places)
            run.onState = { s in say("state: \(s)") }
            say(run.command.shellLine)
            try run.start()
            try await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
            say("picture: \(run.pictureNow() ? m.screen.path : "not taken")")
            let began = Date()
            run.stop()
            while run.isRunning { try await Task.sleep(nanoseconds: 200_000_000) }
            say("stopped after \(String(format: "%.1f", Date().timeIntervalSince(began))) s")
            say("log: \(run.logURL.path)")
            let after = try store.afterRun(try machine(args[1]), log: MachineRun.tail(of: run.logURL, lines: 4000))
            say("desktop reached: \(MachineRun.reachedDesktop(MachineRun.tail(of: run.logURL, lines: 4000)))"
                + "; can go back: \(after.canGoBack)")
            say(MachineRun.tail(of: run.logURL, lines: 25))
        default:
            throw StoreError.missing("A command called \(args[0])")
        }
    }
}

/// A value several threads touch.
final class Locked<T>: @unchecked Sendable {
    private var value: T
    private let lock = NSLock()
    init(_ v: T) { value = v }
    func swap(_ v: T) -> T { lock.lock(); defer { lock.unlock() }; let old = value; value = v; return old }
    var get: T { lock.lock(); defer { lock.unlock() }; return value }
}
