// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// H1: a machine's settings to QEMU's arguments.
//
// This is `run-kosmos-x86.sh` written as a function, in the same order and
// with the same devices, and `QEMUCommandTests` runs the script itself
// against a QEMU that only writes its arguments down, to hold the two
// together. What the launcher adds - the serial console into a log file, a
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

    /// The arguments for these settings, the kernel and the disk.
    public static func make(settings s: MachineSettings, kernel: String, home: String,
                            host: HostInfo, console: Console,
                            qemu: String = "qemu-system-x86_64") -> QEMUCommand {
        var a: [String] = ["-M", "q35", "-m", "\(s.memoryGB)G", "-smp", "\(s.processors)",
                           "-no-reboot", "-vga", "none",
                           "-device", "virtio-tablet-pci", "-device", "virtio-rng-pci"]

        if s.network {
            var netdev = "user,id=n0"
            if let p = s.vncPort { netdev += ",hostfwd=tcp:127.0.0.1:\(p)-:5900" }
            if let p = s.sshPort { netdev += ",hostfwd=tcp:127.0.0.1:\(p)-:22" }
            a += ["-netdev", netdev, "-device", "virtio-net-pci,netdev=n0"]
        } else {
            // Without this q35 brings a network card of its own.
            a += ["-nic", "none"]
        }

        a += ["-drive", "file=\(optionValue(home)),format=raw,if=none,id=d0",
              "-device", "nvme,drive=d0,serial=kosmos"]

        // The accelerator. Nothing at all is QEMU's default, TCG, which is
        // what the script gets; HVF only for an x86-64 guest on an Intel Mac.
        if s.accelerator == .automatic && host.cpu == .x86_64 {
            a += ["-accel", "hvf", "-cpu", "host"]
        }

        if !s.window {
            switch console {
            case .stdio:
                a += ["-nographic"]
            case let .launcher(log, qmp, _):
                a += ["-display", "none"]
                a += serialToLog(log) + monitor(qmp)
            }
        } else {
            a += ["-device", s.display == .ramfb ? "ramfb" : "virtio-gpu-pci"]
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

        // The script plays no sound without a window, and neither does this.
        if s.sound && s.window {
            a += ["-device", "ich9-intel-hda", "-device", "hda-output,audiodev=a0",
                  "-audiodev", "coreaudio,id=a0"]
        }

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

        a += ["-kernel", kernel]
        return QEMUCommand(executable: qemu, arguments: a)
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
