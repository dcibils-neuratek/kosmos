// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// What the window shows, kept in one place: the machines, which one is
// chosen, which are running, QEMU, the newest release and a download in
// progress. Every action the window offers is a method here, and every one
// of them goes to LauncherCore for the work.

import AppKit
import Foundation
import LauncherCore
import SwiftUI

enum Preferences {
    static let machinesFolderKey = "machinesFolder"
    static let skippedVersionKey = "skippedVersion"
    static let lastCheckKey = "lastReleaseCheck"
}

/// What the download sheet shows.
struct Transfer: Equatable {
    enum Purpose: Equatable { case newMachine(String), update([String]) }
    var purpose: Purpose
    var release: Release
    var files: [String]
    var progress: FetchProgress?
    var checked: Set<String> = []
    var unpacking: Double?
    var paused = false
    var failure: String?
}

@MainActor
final class LauncherModel: ObservableObject {
    @Published var machinesFolder: URL?
    @Published var machines: [Machine] = []
    @Published var selection: Machine.ID?
    @Published var qemu: QEMUSearch = .missing(brew: nil)
    @Published var latest: Release?
    @Published var releaseError: String?
    @Published var transfer: Transfer?
    @Published var showUpdate = false
    @Published var showNewMachine = false
    @Published var showQEMUHelp = false
    @Published var editing: Machine?
    @Published var logText = ""
    @Published var message: String?
    @Published private(set) var runStates: [Machine.ID: MachineRun.State] = [:]
    @Published private(set) var pictureStamp = 0

    let host = HostInfo.current
    private var runs: [Machine.ID: MachineRun] = [:]
    private var fetch: Fetch?
    private var ticker: Timer?

    init() {
        if Places.testRoot != nil {
            machinesFolder = Places.standard().machines
        } else if let saved = UserDefaults.standard.string(forKey: Preferences.machinesFolderKey) {
            machinesFolder = URL(fileURLWithPath: saved, isDirectory: true)
        }
        findQEMU()
        reload()
        ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        Task { await checkForUpdate() }
    }

    var store: Store? { machinesFolder.map { Store(places: .standard(machines: $0)) } }

    var selected: Machine? { machines.first { $0.id == selection } }

    // MARK: First run

    func useMachinesFolder(_ url: URL) {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        UserDefaults.standard.set(url.path, forKey: Preferences.machinesFolderKey)
        machinesFolder = url
        reload()
        if machines.isEmpty { showNewMachine = true }
    }

    func chooseMachinesFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Keep Machines Here"
        panel.message = "Each machine has a disk of over a gigabyte."
        if panel.runModal() == .OK, let url = panel.url { useMachinesFolder(url) }
    }

    // MARK: QEMU

    func findQEMU() { qemu = QEMULocator().search() }

    var qemuPath: String? {
        if case .found(let q) = qemu { return q.path }
        return nil
    }

    // MARK: Machines

    func reload() {
        machines = store?.machines() ?? []
        if selection == nil || !machines.contains(where: { $0.id == selection }) {
            selection = machines.first?.id
        }
        refreshLog()
    }

    func state(of m: Machine) -> MachineRun.State? { runStates[m.id] }

    func isRunning(_ m: Machine) -> Bool {
        switch runStates[m.id] { case .starting?, .running?, .stopping?: return true; default: return false }
    }

    func run(of m: Machine) -> MachineRun? { runs[m.id] }

    func start(_ m: Machine) {
        guard let qemuPath, let store else { return }
        if !m.record.settings.problems(on: host).isEmpty { editing = m; return }
        var m = m
        m.record.lastStarted = Date()
        try? store.save(m)
        let run = MachineRun(machine: m, qemu: qemuPath, host: host, places: store.places)
        let id = m.id
        run.onState = { [weak self] s in Task { @MainActor in self?.changed(id, s) } }
        run.onScreen = { [weak self] in Task { @MainActor in self?.pictureStamp += 1 } }
        runs[id] = run
        do {
            try run.start()
        } catch {
            runs[id] = nil
            message = "QEMU did not start: \(error.localizedDescription)"
        }
        reload()
    }

    func stop(_ m: Machine) { runs[m.id]?.stop() }
    func forceQuit(_ m: Machine) { runs[m.id]?.forceQuit() }

    private func changed(_ id: Machine.ID, _ s: MachineRun.State) {
        runStates[id] = s
        if case .stopped(let status) = s, let run = runs[id] {
            if run.fellBackToEmulation {
                message = "QEMU refused hardware acceleration here, so \(run.machine.name) ran under emulation."
            } else if status != 0 && run.startedAt.map({ Date().timeIntervalSince($0) < 10 }) == true {
                message = "QEMU stopped as it started (status \(status)). The log says why."
            }
            // A new kernel that reached the desktop is kept, and the one
            // before it can go.
            if let store, let m = machines.first(where: { $0.id == id }) {
                _ = try? store.afterRun(m, log: MachineRun.tail(of: run.logURL, lines: 4000))
            }
            pictureStamp += 1
            reload()
        }
    }


    func saveSettings(_ m: Machine, _ s: MachineSettings) {
        guard let store else { return }
        var m = m
        do {
            if s.name != m.name && !isRunning(m) {
                m = try store.rename(m, to: s.name)
            }
            m.record.settings = s
            try store.save(m)
            selection = m.id
        } catch {
            message = "The settings were not saved: \(error.localizedDescription)"
        }
        reload()
    }

    func duplicate(_ m: Machine) {
        guard let store else { return }
        do { selection = try store.duplicate(m, as: "\(m.name) copy").id } catch {
            message = "It was not copied: \(error.localizedDescription)"
        }
        reload()
    }

    func trash(_ m: Machine) {
        guard let store, !isRunning(m) else { return }
        do { try store.trash(m) } catch { message = "It was not moved to the Trash: \(error.localizedDescription)" }
        reload()
    }

    func goBack(_ m: Machine) {
        guard let store else { return }
        do { _ = try store.goBack(m) } catch { message = error.localizedDescription }
        reload()
    }

    func copyCommandLine(_ m: Machine) {
        guard let store else { return }
        let line: String
        if let run = runs[m.id] {
            line = run.command.shellLine
        } else {
            let run = MachineRun(machine: m, qemu: qemuPath ?? QEMULocator.program, host: host, places: store.places)
            line = run.command.shellLine
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(line, forType: .string)
        message = "The command line is on the clipboard."
    }

    func openLogFolder(_ m: Machine) {
        guard let store else { return }
        let dir = store.places.logs.appendingPathComponent(m.id, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }

    func showInFinder(_ m: Machine) { NSWorkspace.shared.activateFileViewerSelecting([m.folder]) }

    // MARK: The log

    private func tick() {
        refreshLog()
        if let last = UserDefaults.standard.object(forKey: Preferences.lastCheckKey) as? Date,
           Date().timeIntervalSince(last) > 86_400 {
            Task { await checkForUpdate() }
        }
        objectWillChange.send()   // "running for N minutes"
    }

    func latestLog(for m: Machine) -> URL? {
        if let run = runs[m.id] { return run.logURL }
        guard let store else { return nil }
        let dir = store.places.logs.appendingPathComponent(m.id, isDirectory: true)
        let logs = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return logs.filter { $0.pathExtension == "log" }
            .max { $0.lastPathComponent < $1.lastPathComponent }
    }

    func refreshLog() {
        guard let m = selected, let url = latestLog(for: m) else {
            if !logText.isEmpty { logText = "" }
            return
        }
        let t = MachineRun.tail(of: url, lines: 200)
        if t != logText { logText = t }
    }

    // MARK: Releases

    func checkForUpdate() async {
        UserDefaults.standard.set(Date(), forKey: Preferences.lastCheckKey)
        do {
            latest = try await Releases.latest()
            releaseError = nil
        } catch {
            releaseError = error.localizedDescription
        }
    }

    var skippedVersion: String? { UserDefaults.standard.string(forKey: Preferences.skippedVersionKey) }

    /// Machines older than the newest release.
    var outOfDate: [Machine] {
        guard let r = latest else { return [] }
        return machines.filter { ($0.record.version ?? KosmosVersion("0")!) < r.version }
    }

    /// The notice: a newer release than some machine has, and not skipped.
    var updateNotice: Release? {
        guard let r = latest, !outOfDate.isEmpty, skippedVersion != r.version.description else { return nil }
        return r
    }

    func skip(_ r: Release) {
        UserDefaults.standard.set(r.version.description, forKey: Preferences.skippedVersionKey)
        showUpdate = false
        objectWillChange.send()
    }

    // MARK: Downloads

    func newMachine(named name: String) {
        guard let r = latest, let k = r.kernel, let h = r.home else {
            message = releaseError ?? "The newest release is not known yet."
            return
        }
        begin(Transfer(purpose: .newMachine(name), release: r, files: [k.name, h.name]), assets: [k, h])
    }

    func update(_ r: Release) {
        guard let k = r.kernel else { message = "The release has no kernel."; return }
        showUpdate = false
        let ids = outOfDate.filter { !isRunning($0) }.map(\.id)
        begin(Transfer(purpose: .update(ids), release: r, files: [k.name]), assets: [k])
    }

    private func begin(_ t: Transfer, assets: [ReleaseAsset]) {
        guard let store else { return }
        transfer = t
        let f = Fetch(release: t.release, cache: store.places.cache)
        fetch = f
        f.progress = { [weak self] p in
            Task { @MainActor in
                guard let self, self.transfer != nil else { return }
                self.transfer?.progress = p
                // Index 0 is SHA256SUMS; a file is checked once the next
                // one has begun.
                let files = self.transfer?.files ?? []
                for (i, name) in files.enumerated() where i + 1 < p.fileIndex {
                    self.transfer?.checked.insert(name)
                }
            }
        }
        Task {
            do {
                let files = try await f.run(assets)
                transfer?.checked.formUnion(files.keys)
                try await finish(t, files: files, store: store)
                transfer = nil
            } catch DownloadError.paused {
                transfer?.paused = true
            } catch DownloadError.cancelled {
                transfer = nil
            } catch {
                transfer?.failure = error.localizedDescription
            }
            reload()
        }
    }

    private func finish(_ t: Transfer, files: [String: URL], store: Store) async throws {
        let r = t.release
        switch t.purpose {
        case .newMachine(let name):
            guard let k = r.kernel.flatMap({ files[$0.name] }), let h = r.home.flatMap({ files[$0.name] }) else { return }
            var s = MachineSettings(name: name)
            s.processors = min(s.processors, host.cores)
            transfer?.unpacking = 0
            let m = try await Task.detached { [weak self] in
                try store.create(settings: s, version: r.version, kernel: k, homeGz: h) { f in
                    Task { @MainActor in self?.transfer?.unpacking = f }
                }
            }.value
            selection = m.id
        case .update(let ids):
            guard let k = r.kernel.flatMap({ files[$0.name] }) else { return }
            for m in machines where ids.contains(m.id) && !isRunning(m) {
                _ = try store.update(m, kernel: k, version: r.version)
            }
            message = "Updated to \(r.version). Your files on /Home are as they were."
        }
    }

    func pauseOrResume() {
        guard let t = transfer else { return }
        if t.paused {
            transfer?.paused = false
            transfer?.failure = nil
            let assets = t.files.compactMap { n in t.release.assets.first { $0.name == n } }
            begin(Transfer(purpose: t.purpose, release: t.release, files: t.files,
                           checked: t.checked), assets: assets)
        } else {
            fetch?.pause()
        }
    }

    func cancelTransfer() {
        if transfer?.paused == true || transfer?.failure != nil { transfer = nil } else { fetch?.cancel() }
    }

    func stopEverything() {
        for run in runs.values where run.isRunning { run.stop() }
    }
}
