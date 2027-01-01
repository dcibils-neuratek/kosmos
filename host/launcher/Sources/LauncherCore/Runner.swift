// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// A machine running: QEMU as a child process, its serial console appended
// to a log file per run (the command line that started it at the top), a
// QMP socket for the screen's picture and for Stop.
//
// The picture is taken every 15 seconds while the machine runs and once
// more at Stop, before Kosmos is asked to power off, so the machine list
// shows the screen as it last was - also when Kosmos was quit from inside
// or QEMU's window was closed.
//
// Stop is QMP `system_powerdown`, which Kosmos takes as the power button
// (`hal/pc/ec.c`, KEY_POWER; on an ARM machine `virt`'s PL061 carries it,
// `user/drivers/power/powerbutton.c`). If it has not gone after `stopTimeout`
// seconds, QEMU is told to quit, and after that it is ended.

import Foundation

public final class MachineRun: @unchecked Sendable {
    public enum State: Equatable, Sendable {
        case starting, running, stopping
        case stopped(status: Int32)
    }

    public let machine: Machine
    public let host: HostInfo
    public let qemu: String
    public let logURL: URL
    public private(set) var command: QEMUCommand
    public private(set) var state: State = .starting
    public private(set) var startedAt: Date?
    /// Said in the log and the window when HVF was refused and the machine
    /// was started again under emulation.
    public private(set) var fellBackToEmulation = false

    public var onState: (@Sendable (State) -> Void)?
    public var onScreen: (@Sendable () -> Void)?

    public var stopTimeout: TimeInterval = 20
    public var screenEvery: TimeInterval = 15

    private let qmpPath: String
    private let qmp = QMPClient()
    private let control = DispatchQueue(label: "kosmos.launcher.qmp")
    private var process: Process?
    private var timer: DispatchSourceTimer?
    private var stderrTail = ""
    private let lock = NSLock()
    private var settingsUsed: MachineSettings
    /// Hands the machine its Essentials while it runs.
    private var essentials: EssentialsServer?

    public init(machine: Machine, qemu: String, host: HostInfo, places: Places) {
        self.machine = machine
        self.qemu = qemu
        self.host = host
        let stamp = DateFormatter.logStamp.string(from: Date())
        let dir = places.logs.appendingPathComponent(machine.id, isDirectory: true)
        logURL = dir.appendingPathComponent("\(stamp).log")
        qmpPath = QMPClient.socketPath(tag: "\(getpid())-\(abs(machine.id.hashValue) % 100000)")
        settingsUsed = machine.record.settings
        command = Self.command(for: machine, settings: settingsUsed, host: host, qemu: qemu,
                               log: logURL.path, qmp: qmpPath)
    }

    public static func command(for m: Machine, settings: MachineSettings, host: HostInfo,
                               qemu: String, log: String, qmp: String,
                               essentials port: UInt16? = nil) -> QEMUCommand {
        var c = QEMUCommand.make(settings: settings, kernel: m.kernel.path, home: m.home.path, host: host,
                         console: .launcher(serialLog: log, qmpSocket: qmp,
                                            title: "Kosmos - \(settings.name)"),
                         qemu: qemu)
        // QEMU's own network reaches this computer's loopback at 10.0.2.2.
        if let port { c.arguments += ["-fw_cfg", "name=opt/kosmos/essentials,string=10.0.2.2:\(port)"] }
        return c
    }

    public var isRunning: Bool {
        lock.lock(); defer { lock.unlock() }
        switch state { case .starting, .running, .stopping: return true; default: return false }
    }

    public func start() throws {
        let fm = FileManager.default
        if essentials == nil, settingsUsed.network, fm.fileExists(atPath: machine.essentials.path) {
            essentials = try EssentialsServer(folder: machine.essentials)
            command = Self.command(for: machine, settings: settingsUsed, host: host, qemu: qemu,
                                   log: logURL.path, qmp: qmpPath, essentials: essentials?.port)
        }
        try fm.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: logURL.path) {
            let head = "# \(Launcher.name) \(Launcher.version), \(Date())\n# \(command.shellLine)\n\n"
            try head.write(to: logURL, atomically: false, encoding: .utf8)
        }
        unlink(qmpPath)

        let p = Process()
        p.executableURL = URL(fileURLWithPath: command.executable)
        p.arguments = command.arguments
        p.currentDirectoryURL = machine.folder
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        let errors = Pipe()
        p.standardError = errors
        errors.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            guard !d.isEmpty, let self else { return }
            let text = String(decoding: d, as: UTF8.self)
            self.lock.lock()
            self.stderrTail = String((self.stderrTail + text).suffix(4000))
            self.lock.unlock()
            self.appendToLog(text.split(separator: "\n").map { "qemu: \($0)\n" }.joined())
        }
        let began = Date()
        p.terminationHandler = { [weak self] proc in
            errors.fileHandleForReading.readabilityHandler = nil
            self?.exited(proc.terminationStatus, after: Date().timeIntervalSince(began))
        }
        lock.lock()
        process = p
        startedAt = began
        lock.unlock()
        try p.run()
        set(.starting)

        control.async { [weak self] in
            guard let self else { return }
            do {
                try self.qmp.connect(path: self.qmpPath, timeout: 15)
                self.set(.running)
                self.startPictures()
            } catch {
                self.appendToLog("launcher: \(error.localizedDescription)\n")
            }
        }
    }

    /// QEMU's screen into `screen.png`. Called on the control queue.
    @discardableResult
    public func takePicture() -> Bool {
        guard qmp.isConnected else { return false }
        let part = machine.folder.appendingPathComponent("screen.part.png")
        do {
            try qmp.execute("screendump", ["filename": part.path, "format": "png"])
            let fm = FileManager.default
            guard fm.fileExists(atPath: part.path) else { return false }
            _ = try? fm.replaceItemAt(machine.screen, withItemAt: part)
            if !fm.fileExists(atPath: machine.screen.path) { try? fm.moveItem(at: part, to: machine.screen) }
            onScreen?()
            return true
        } catch {
            return false
        }
    }

    /// The same, from any thread, waiting for it.
    public func pictureNow() -> Bool { control.sync { takePicture() } }

    public func stop() {
        set(.stopping)
        control.async { [weak self] in
            guard let self else { return }
            self.timer?.cancel()
            self.takePicture()
            do {
                try self.qmp.execute("system_powerdown")
                self.appendToLog("launcher: asked Kosmos to power off\n")
            } catch {
                self.appendToLog("launcher: power off not sent: \(error.localizedDescription)\n")
            }
            if self.waitForExit(self.stopTimeout) { return }
            self.appendToLog("launcher: Kosmos did not power off in \(Int(self.stopTimeout)) s; quitting QEMU\n")
            self.forceQuitNow()
        }
    }

    /// Without asking Kosmos: QEMU's `quit`, then the process ended.
    public func forceQuit() {
        set(.stopping)
        control.async { [weak self] in self?.forceQuitNow() }
    }

    private func forceQuitNow() {
        timer?.cancel()
        _ = try? qmp.execute("quit")
        if waitForExit(3) { return }
        lock.lock(); let p = process; lock.unlock()
        p?.terminate()
        if waitForExit(3) { return }
        if let pid = p?.processIdentifier { kill(pid, SIGKILL) }
    }

    private func waitForExit(_ seconds: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            lock.lock(); let running = process?.isRunning ?? false; lock.unlock()
            if !running { return true }
            usleep(100_000)
        }
        return false
    }

    private func startPictures() {
        let t = DispatchSource.makeTimerSource(queue: control)
        t.schedule(deadline: .now() + screenEvery, repeating: screenEvery)
        t.setEventHandler { [weak self] in self?.takePicture() }
        t.resume()
        timer = t
    }

    private func exited(_ status: Int32, after seconds: TimeInterval) {
        control.async { [weak self] in
            guard let self else { return }
            self.timer?.cancel()
            self.qmp.close()
            unlink(self.qmpPath)
            self.lock.lock()
            let tail = self.stderrTail
            let wasStopping = self.state == .stopping
            self.lock.unlock()

            // HVF refused (an Intel Mac whose QEMU or processor cannot):
            // once, under emulation, and said.
            if status != 0, seconds < 15, !wasStopping, !self.fellBackToEmulation,
               self.command.arguments.contains("hvf"),
               tail.lowercased().contains("hvf") || tail.lowercased().contains("accel") {
                self.fellBackToEmulation = true
                self.settingsUsed.accelerator = .emulation
                self.command = Self.command(for: self.machine, settings: self.settingsUsed, host: self.host,
                                            qemu: self.qemu, log: self.logURL.path, qmp: self.qmpPath,
                                            essentials: self.essentials?.port)
                self.appendToLog("launcher: QEMU refused hardware acceleration; starting again under emulation\n# \(self.command.shellLine)\n")
                do { try self.start(); return } catch {
                    self.appendToLog("launcher: \(error.localizedDescription)\n")
                }
            }
            self.essentials?.close()
            self.appendToLog("launcher: QEMU ended, status \(status)\n")
            self.set(.stopped(status: status))
        }
    }

    private func set(_ s: State) {
        lock.lock(); state = s; let cb = onState; lock.unlock()
        cb?(s)
    }

    private func appendToLog(_ text: String) {
        // O_APPEND, as QEMU's own `append=on`: two writers at the end of one
        // file, and neither overwrites the other.
        let fd = open(logURL.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        guard fd >= 0 else { return }
        defer { Darwin.close(fd) }
        let bytes = Array(text.utf8)
        _ = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
    }

    /// Whether a run's console says the desktop came up: the window
    /// manager prints this once it has drawn it (0.12.185:
    /// `wm: the desktop drawn with: none - framebuffer`).
    public static func reachedDesktop(_ log: String) -> Bool {
        log.contains("wm: the desktop drawn")
    }

    /// The last `lines` lines of a log, for the window.
    public static func tail(of url: URL, lines: Int = 200) -> String {
        guard let h = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? h.close() }
        let end = (try? h.seekToEnd()) ?? 0
        let from = end > 64_000 ? end - 64_000 : 0
        try? h.seek(toOffset: from)
        let data = (try? h.readToEnd()) ?? Data()
        let text = String(decoding: data, as: UTF8.self)
        return text.split(separator: "\n", omittingEmptySubsequences: false)
            .suffix(lines).joined(separator: "\n")
    }
}

extension DateFormatter {
    static let logStamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        return f
    }()
}
