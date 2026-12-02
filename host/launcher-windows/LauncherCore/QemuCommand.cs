// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// H1 on Windows: a machine's settings to QEMU's arguments.
//
// The same list, in the same order, as the Mac core's QEMUCommand.swift -
// which is held to `run-kosmos-x86.sh` - and `QemuCommandTests` holds this
// one to what the Mac core writes down for the same settings
// (Fixtures/mac-commands.json). Four things differ, because Windows's QEMU
// has other backends, and nothing else:
//
//   display   gtk in place of cocoa: QEMU for Windows has gtk and sdl, and
//             only gtk takes zoom-to-fit and full-screen, as cocoa does
//   sound     dsound, the one Windows backend QEMU documents
//   speed     `-accel whpx -accel tcg` when Windows Hypervisor Platform is
//             there - QEMU tries them in order, so TCG takes over when WHPX
//             will not start - and `-accel tcg` when it is not, where the
//             Mac says nothing because TCG is QEMU's default
//   control   QMP on 127.0.0.1 over TCP, in place of a Unix socket

using System.Text;

namespace Kosmos.Launcher;

public abstract record QemuConsole
{
    /// `-serial mon:stdio`, exactly as the script: for a terminal.
    public sealed record Stdio : QemuConsole;

    /// The launcher's: the console appended to a log, QMP on a local port.
    public sealed record Launcher(string SerialLog, int QmpPort, string Title) : QemuConsole;
}

public sealed record QemuCommand(string Executable, IReadOnlyList<string> Arguments)
{
    public const string DefaultProgram = "qemu-system-x86_64.exe";

    /// The arguments for these settings, the kernel and the disk.
    public static QemuCommand Make(MachineSettings s, string kernel, string home, HostInfo host,
                                   QemuConsole console, string qemu = DefaultProgram)
    {
        var a = new List<string>
        {
            "-M", "q35", "-m", $"{s.MemoryGB}G", "-smp", $"{s.Processors}",
            "-no-reboot", "-vga", "none",
            "-device", "virtio-tablet-pci", "-device", "virtio-rng-pci",
        };

        if (s.Network)
        {
            var netdev = "user,id=n0";
            if (s.VncPort is { } v) netdev += $",hostfwd=tcp:127.0.0.1:{v}-:5900";
            if (s.SshPort is { } p) netdev += $",hostfwd=tcp:127.0.0.1:{p}-:22";
            a.AddRange(["-netdev", netdev, "-device", "virtio-net-pci,netdev=n0"]);
        }
        else
        {
            // Without this q35 brings a network card of its own.
            a.AddRange(["-nic", "none"]);
        }

        a.AddRange(["-drive", $"file={OptionValue(home)},format=raw,if=none,id=d0",
                    "-device", "nvme,drive=d0,serial=kosmos"]);

        a.AddRange(AcceleratorArguments(s, host));

        if (!s.Window)
        {
            switch (console)
            {
                case QemuConsole.Launcher l:
                    a.AddRange(["-display", "none"]);
                    a.AddRange(SerialToLog(l.SerialLog));
                    a.AddRange(Monitor(l.QmpPort));
                    break;
                default:
                    a.Add("-nographic");
                    break;
            }
        }
        else
        {
            a.AddRange(["-device", s.Display == Display.Ramfb ? "ramfb" : "virtio-gpu-pci"]);
            var display = "gtk";
            if (s.ScaleToFit) display += ",zoom-to-fit=on";
            if (s.FullScreen) display += ",full-screen=on";
            a.AddRange(["-display", display]);
            switch (console)
            {
                case QemuConsole.Launcher l:
                    a.AddRange(SerialToLog(l.SerialLog));
                    a.AddRange(Monitor(l.QmpPort));
                    break;
                default:
                    a.AddRange(["-serial", "mon:stdio"]);
                    break;
            }
        }

        // The script plays no sound without a window, and neither does this.
        if (s.Sound && s.Window)
            a.AddRange(["-device", "ich9-intel-hda", "-device", "hda-output,audiodev=a0",
                        "-audiodev", "dsound,id=a0"]);

        if (s.StartAt == StartAt.Desktop) a.AddRange(["-fw_cfg", "name=opt/kosmos/boot,string=wm"]);
        if (s.Screen is { } size) a.AddRange(["-fw_cfg", $"name=opt/kosmos/fb,string={size}"]);
        if (s.Release) a.AddRange(["-fw_cfg", "name=opt/kosmos/release,string=1"]);

        if (console is QemuConsole.Launcher launcher) a.AddRange(["-name", launcher.Title]);

        a.AddRange(["-kernel", kernel]);
        return new QemuCommand(qemu, a);
    }

    /// WHPX first when the platform is there, and TCG behind it.
    public static string[] AcceleratorArguments(MachineSettings s, HostInfo host) =>
        s.Accelerator == Accelerator.Automatic && host.Hypervisor == HypervisorPlatform.Available
            ? ["-accel", "whpx", "-accel", "tcg"]
            : ["-accel", "tcg"];

    static string[] SerialToLog(string path) =>
        // `append=on` so the command line the launcher wrote at the top of
        // the log stays there.
        ["-chardev", $"file,id=s0,path={OptionValue(path)},append=on", "-serial", "chardev:s0"];

    static string[] Monitor(int port) => ["-qmp", $"tcp:127.0.0.1:{port},server=on,wait=off"];

    /// A path inside a QEMU option: a comma there is written twice.
    public static string OptionValue(string s) => s.Replace(",", ",,");

    /// One line for PowerShell, the terminal Windows opens by default: the
    /// call operator, and every argument that is not plain in single
    /// quotes. PowerShell reads a bare comma as a list, so a comma is never
    /// left plain.
    public string PowerShellLine =>
        "& " + string.Join(' ', new[] { Executable }.Concat(Arguments).Select(PowerShellQuote));

    public static string PowerShellQuote(string s)
    {
        if (s.Length > 0 && s.All(c => char.IsAsciiLetterOrDigit(c) || "-_./=:\\".Contains(c))) return s;
        return "'" + s.Replace("'", "''") + "'";
    }

    /// The arguments as one Windows command line, quoted as the C runtime
    /// that QEMU's own `main` reads them with expects. Used for the log's
    /// first line; starting QEMU goes through ProcessStartInfo.ArgumentList.
    public string WindowsLine
    {
        get
        {
            var b = new StringBuilder();
            foreach (var arg in new[] { Executable }.Concat(Arguments))
            {
                if (b.Length > 0) b.Append(' ');
                b.Append(WindowsQuote(arg));
            }
            return b.ToString();
        }
    }

    public static string WindowsQuote(string s)
    {
        if (s.Length > 0 && !s.Any(c => c is ' ' or '\t' or '"')) return s;
        var b = new StringBuilder("\"");
        var slashes = 0;
        foreach (var c in s)
        {
            if (c == '\\') { slashes++; continue; }
            if (c == '"') { b.Append('\\', slashes * 2 + 1); b.Append('"'); }
            else { b.Append('\\', slashes); b.Append(c); }
            slashes = 0;
        }
        b.Append('\\', slashes * 2);
        b.Append('"');
        return b.ToString();
    }
}
