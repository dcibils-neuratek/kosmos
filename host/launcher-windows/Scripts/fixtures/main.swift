// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// What the Mac launcher's core hands QEMU, for a list of settings, written
// down as JSON for the Windows core's tests to be held to. Compiled with
// the Mac core's own sources by `Scripts/fixtures.sh`; nothing here is
// part of either launcher.
//
// Each case is a machine's settings (as the Mac's machine.json writes
// them), the host it is for, the console, and the arguments. The Windows
// tests read the settings with their own JSON reader, make their own
// arguments, and compare them with these after the documented Windows
// differences only: gtk for cocoa, dsound for coreaudio, WHPX or TCG for
// HVF, and QMP on TCP for the Unix socket.

import Foundation

struct Case: Encodable {
    var name: String
    var settings: MachineSettings
    var host: String
    var console: String
    var kernel: String
    var home: String
    var serialLog: String?
    var qmpSocket: String?
    var arguments: [String]
}

let appleSilicon = HostInfo(cpu: .arm64, memoryBytes: 16 << 30, cores: 10)
let intel = HostInfo(cpu: .x86_64, memoryBytes: 16 << 30, cores: 8)

// Windows-shaped paths, with a space and a comma, are only strings to the
// Mac core: what it does to them (commas doubled) is what Windows must do.
let kernel = #"C:\Users\Diego\AppData\Local\Kosmos Launcher\Machines\Every, day\kernel.bin"#
let home = #"C:\Users\Diego\AppData\Local\Kosmos Launcher\Machines\Every, day\home.img"#
let log = #"C:\Users\Diego\AppData\Local\Kosmos Launcher\Logs\Every, day\2026-12-02-154300.log"#
let qmp = "/tmp/kosmos-launcher-501/k.qmp"

var cases: [Case] = []

func add(_ name: String, host: HostInfo = appleSilicon, launcher: Bool = false,
         _ change: (inout MachineSettings) -> Void = { _ in }) {
    var s = MachineSettings(name: "Everyday")
    change(&s)
    let console: QEMUCommand.Console = launcher
        ? .launcher(serialLog: log, qmpSocket: qmp, title: "Kosmos - \(s.name)")
        : .stdio
    let c = QEMUCommand.make(settings: s, kernel: kernel, home: home, host: host, console: console)
    cases.append(Case(name: name, settings: s, host: host.cpu.rawValue,
                      console: launcher ? "launcher" : "stdio",
                      kernel: kernel, home: home,
                      serialLog: launcher ? log : nil, qmpSocket: launcher ? qmp : nil,
                      arguments: c.arguments))
}

add("defaults")
add("defaults, launcher", launcher: true)
add("defaults, accelerated host", host: intel)
add("defaults, accelerated host, launcher", host: intel, launcher: true)
add("emulation chosen on an accelerated host", host: intel) { $0.accelerator = .emulation }
add("screen size") { $0.screen = ScreenSize(width: 2560, height: 1440) }
add("memory and processors") { $0.memoryGB = 8; $0.processors = 2 }
add("no sound") { $0.sound = false }
add("prompt") { $0.startAt = .prompt }
add("no window") { $0.window = false; $0.startAt = .prompt }
add("no window, launcher", launcher: true) { $0.window = false }
add("no network") { $0.network = false }
add("forwards") { $0.vncPort = 5901; $0.sshPort = 2222 }
add("virtio-gpu, scaled, full screen", launcher: true) {
    $0.display = .virtioGPU; $0.scaleToFit = true; $0.fullScreen = true
}
add("not a release") { $0.release = false }
add("everything at once", host: intel, launcher: true) {
    $0.memoryGB = 6; $0.processors = 8; $0.screen = ScreenSize(width: 1280, height: 800)
    $0.sound = false; $0.startAt = .prompt; $0.vncPort = 5901; $0.scaleToFit = true
    $0.name = "All of it"
}

let e = JSONEncoder()
e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
let data = try e.encode(cases)
try data.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
print("\(cases.count) cases into \(CommandLine.arguments[1])")
