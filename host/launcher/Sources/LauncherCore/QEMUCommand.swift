// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// H1: a machine's settings to QEMU's arguments.
//
// This is `run-kosmos-x86.sh` written as a function, in the same order and
// with the same devices, and `QEMUCommandTests` runs the script itself
// against a QEMU that only writes its arguments down, to hold the two
// together. An AArch64 machine is `run-kosmos-arm.sh` the same way: QEMU's
// `virt` board, its devices on virtio-mmio, and HVF on Apple silicon. What the launcher adds - the serial console into a log file, a
// QMP socket for Stop and for the screen's picture, a window title, port
// forwards - comes from `Console.launcher` and never changes the rest.

import Foundation

public struct QEMUCommand: Equatable, Sendable {
    public enum Console: Equatable, Sendable {
        /// `-serial mon:stdio`, exactly as the script: for the terminal.
        case stdio
        /// The launcher's: the console appended to a log, QMP on a socket.
        case launcher(serialLog: String, qmpSocket: String, title: String)
    }

    public var executable: String
    public var arguments: [String]

    /// The arguments for these settings, the kernel and the disk. `qemu` is
    /// the program to run, `qemu-system-x86_64` or `qemu-system-aarch64` by
    /// the machine's architecture when it is not given.
    public static func make(settings s: MachineSettings, kernel: String, home: String,
                            host: HostInfo, console: Console,
                            qemu: String? = nil) -> QEMUCommand {
        let program = qemu ?? QEMULocator.program(for: s.architecture)
        switch s.architecture {
        case .x86_64: return x86(s, kernel: kernel, home: home, host: host, console: console, qemu: program)
        case .aarch64: return arm(s, kernel: kernel, home: home, host: host, console: console, qemu: program)
        }
    }

    private static func x86(_ s: MachineSettings, kernel: String, home: String,
                            host: HostInfo, console: Console, qemu: String) -> QEMUCommand {
        var a: [String] = ["-M", "q35", "-m", "\(s.memoryGB)G", "-smp", "\(s.processors)",
                           "-no-reboot", "-vga", "none",
                           "-device", "virtio-tablet-pci", "-device", "virtio-rng-pci"]

        if s.network {
            a += ["-netdev", netdev(s), "-device", "virtio-net-pci,netdev=n0"]
        } else {
            // Without this q35 brings a network card of its own.
            a += ["-nic", "none"]
        }

        a += ["-drive", "file=\(optionValue(home)),format=raw,if=none,id=d0",
              "-device", "nvme,drive=d0,serial=kosmos"]

        // The accelerator. Nothing at all is QEMU's default, TCG, which is
        // what the script gets; HVF only for an x86-64 guest on an Intel Mac.
        if s.accelerator == .automatic && !host.emulates(.x86_64) {
            a += ["-accel", "hvf", "-cpu", "host"]
        }

        a += screenAndConsole(s, console: console, display: s.display == .ramfb ? "ramfb" : "virtio-gpu-pci")

        // The script plays no sound without a window, and neither does this.
        if s.sound && s.window {
            a += ["-device", "ich9-intel-hda", "-device", "hda-output,audiodev=a0",
                  "-audiodev", "coreaudio,id=a0"]
        }

        a += words(s, console: console)
        a += ["-kernel", kernel]
        return QEMUCommand(executable: qemu, arguments: a)
    }

    /// `run-kosmos-arm.sh`, in its order. The accelerator comes right after
    /// the board there, and here too, so the test can hold the two lists
    /// together; QEMU does not mind where it is.
    private static func arm(_ s: MachineSettings, kernel: String, home: String,
                            host: HostInfo, console: Console, qemu: String) -> QEMUCommand {
        // HVF gives a guest the Mac's own processor and a GICv3 and nothing
        // else, so it needs `-cpu host`; emulated, the Cortex-A72 is what
        // `make qemu` has always run (testing.md 18.1114).
        let hvf = s.accelerator == .automatic && !host.emulates(.aarch64)
        var a: [String] = ["-M", "virt,gic-version=3"]
        a += hvf ? ["-accel", "hvf", "-cpu", "host"] : ["-cpu", "cortex-a72"]
        a += ["-m", "\(s.memoryGB)G", "-smp", "\(s.processors)", "-no-reboot",
              // Without this QEMU's virtio-mmio devices speak the legacy
              // interface, which Kosmos's drivers do not.
              "-global", "virtio-mmio.force-legacy=false",
              "-device", "virtio-keyboard-device", "-device", "virtio-tablet-device",
              "-device", "virtio-rng-device"]

        if s.network {
            a += ["-netdev", netdev(s), "-device", "virtio-net-device,netdev=n0"]
        } else {
            // virt has a PCIe bus, and QEMU's default network card would go on it.
            a += ["-nic", "none"]
        }

        a += ["-drive", "file=\(optionValue(home)),format=raw,if=none,id=d0",
              "-device", "virtio-blk-device,drive=d0"]

        a += screenAndConsole(s, console: console, display: s.display == .ramfb ? "ramfb" : "virtio-gpu-device")

        // One stream, for output. QEMU's default of two opens an input as
        // well, and macOS refuses that to a program without permission to
        // use the microphone.
        if s.sound && s.window {
            a += ["-audiodev", "coreaudio,id=a0", "-device", "virtio-sound-device,audiodev=a0,streams=1"]
        }

        a += words(s, console: console)
        a += ["-kernel", kernel]
        return QEMUCommand(executable: qemu, arguments: a)
    }

    private static func netdev(_ s: MachineSettings) -> String {
        var netdev = "user,id=n0"
        if let p = s.vncPort { netdev += ",hostfwd=tcp:127.0.0.1:\(p)-:5900" }
        if let p = s.sshPort { netdev += ",hostfwd=tcp:127.0.0.1:\(p)-:22" }
        return netdev
    }

    /// The window, or none, and where the serial console goes: the same on
    /// both boards but for the display device's name.
    private static func screenAndConsole(_ s: MachineSettings, console: Console, display device: String) -> [String] {
        var a: [String] = []
        if !s.window {
            switch console {
            case .stdio:
                a += ["-nographic"]
            case let .launcher(log, qmp, _):
                a += ["-display", "none"]
                a += serialToLog(log) + monitor(qmp)
            }
        } else {
            a += ["-device", device]
            var display = "cocoa"
            if s.scaleToFit { display += ",zoom-to-fit=on" }
            if s.fullScreen { display += ",full-screen=on" }
            a += ["-display", display]
            switch console {
            case .stdio:
                a += ["-serial", "mon:stdio"]
            case let .launcher(log, qmp, _):
                a += serialToLog(log) + monitor(qmp)
            }
        }
        return a
    }

    /// What Kosmos is told through fw_cfg, and the window's title.
    private static func words(_ s: MachineSettings, console: Console) -> [String] {
        var a: [String] = []
        if s.startAt == .desktop {
            a += ["-fw_cfg", "name=opt/kosmos/boot,string=wm"]
        }
        if let size = s.screen {
            a += ["-fw_cfg", "name=opt/kosmos/fb,string=\(size)"]
        }
        if s.release {
            a += ["-fw_cfg", "name=opt/kosmos/release,string=1"]
        }

        if case let .launcher(_, _, title) = console {
            a += ["-name", title]
        }
        return a
    }

    private static func serialToLog(_ path: String) -> [String] {
        // `append=on` so the command line the launcher wrote at the top of
        // the log stays there.
        ["-chardev", "file,id=s0,path=\(optionValue(path)),append=on", "-serial", "chardev:s0"]
    }

    private static func monitor(_ socket: String) -> [String] {
        ["-qmp", "unix:\(optionValue(socket)),server=on,wait=off"]
    }

    /// A path inside a QEMU option: a comma there is written twice.
    static func optionValue(_ s: String) -> String {
        s.replacingOccurrences(of: ",", with: ",,")
    }

    /// One line for a terminal, every argument quoted where it needs it.
    public var shellLine: String {
        ([executable] + arguments).map(Self.shellQuote).joined(separator: " ")
    }

    public static func shellQuote(_ s: String) -> String {
        let safe = CharacterSet(charactersIn:
            "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_./=:,@+%")
        if !s.isEmpty && s.unicodeScalars.allSatisfy({ safe.contains($0) }) { return s }
        return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
