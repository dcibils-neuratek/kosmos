// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// A machine running: QEMU as a child process, its serial console appended
// to a log file per run (the command line that started it at the top), and
// QMP on a local port for the screen's picture and for Stop.
//
// The picture is taken every 15 seconds while the machine runs and once
// more at Stop, before Kosmos is asked to power off, so the machine list
// shows the screen as it last was.
//
// Stop is QMP `system_powerdown`, which Kosmos takes as the power button.
// If it has not gone after StopTimeout, QEMU is told to quit, and after
// that it is ended.
//
// Two things differ from the Mac's Runner.swift. What the launcher has to
// say while QEMU runs - QEMU's own messages included - is held and written
// to the log after QEMU has gone, and shown in the pane meanwhile (Say
// says why).
// And WHPX's fallback is mostly QEMU's own (`-accel whpx -accel tcg`); a
// QEMU that took WHPX and then stopped at once with a WHPX message is
// started again under emulation, once, as the Mac does for HVF.

using System.Diagnostics;
using System.Globalization;
using System.Text;
using System.Text.Json.Nodes;

namespace Kosmos.Launcher;

public enum RunState { Starting, Running, Stopping, Stopped }

public sealed class MachineRun
{
    public Machine Machine { get; }
    public HostInfo Host { get; }
    public string Qemu { get; }
    public string LogPath { get; }
    public QemuCommand Command { get; private set; }
    public RunState State { get; private set; } = RunState.Starting;
    public int ExitCode { get; private set; }
    public DateTimeOffset? StartedAt { get; private set; }
    /// Said in the log and the window when WHPX failed and the machine was
    /// started again under emulation.
    public bool FellBackToEmulation { get; private set; }
    /// QEMU said WHPX is working.
    public bool UsingWhpx { get; private set; }

    public event Action<RunState>? StateChanged;
    public event Action? ScreenTaken;

    public TimeSpan StopTimeout { get; set; } = TimeSpan.FromSeconds(20);
    public TimeSpan ScreenEvery { get; set; } = TimeSpan.FromSeconds(15);

    /// What QEMU prints once WHPX has started (target/i386/whpx).
    public const string WhpxWorking = "Windows Hypervisor Platform accelerator is operational";

    readonly int qmpPort;
    readonly QmpClient qmp = new();
    readonly object gate = new();
    readonly object control = new();
    readonly StringBuilder held = new();
    Process? process;
    Timer? timer;
    string outputTail = "";
    MachineSettings settingsUsed;

    public MachineRun(Machine machine, string qemu, HostInfo host, Places places)
    {
        Machine = machine;
        Qemu = qemu;
        Host = host;
        var stamp = DateTime.Now.ToString("yyyy-MM-dd-HHmmss", CultureInfo.InvariantCulture);
        LogPath = Path.Combine(places.Logs, machine.Id, $"{stamp}.log");
        qmpPort = QmpClient.FreePort();
        settingsUsed = machine.Record.Settings.Copy();
        Command = CommandFor(machine, settingsUsed, host, qemu, LogPath, qmpPort);
    }

    public static QemuCommand CommandFor(Machine m, MachineSettings s, HostInfo host, string qemu,
                                         string log, int qmpPort) =>
        QemuCommand.Make(s, m.Kernel, m.Home, host,
                         new QemuConsole.Launcher(log, qmpPort, $"Kosmos - {s.Name}"), qemu);

    public bool IsRunning { get { lock (gate) return State != RunState.Stopped; } }

    /// What the launcher said while QEMU held the log, for the pane.
    public string Held { get { lock (gate) return held.ToString(); } }

    public void Start()
    {
        Directory.CreateDirectory(Path.GetDirectoryName(LogPath)!);
        if (!File.Exists(LogPath))
            File.WriteAllText(LogPath,
                $"# {Launcher.Name} {Launcher.Version}, {DateTimeOffset.Now:yyyy-MM-dd HH:mm:ss zzz}\n# {Command.WindowsLine}\n\n");

        var info = new ProcessStartInfo(Command.Executable)
        {
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardInput = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            WorkingDirectory = Machine.Folder,
        };
        foreach (var a in Command.Arguments) info.ArgumentList.Add(a);
        var p = new Process { StartInfo = info, EnableRaisingEvents = true };
        p.OutputDataReceived += (_, e) => QemuSaid(e.Data);
        p.ErrorDataReceived += (_, e) => QemuSaid(e.Data);
        var began = DateTimeOffset.Now;
        p.Exited += (_, _) => Exited(p, DateTimeOffset.Now - began);
        lock (gate) { process = p; StartedAt = began; }
        p.Start();
        p.BeginOutputReadLine();
        p.BeginErrorReadLine();
        Set(RunState.Starting);

        Task.Run(() =>
        {
            try
            {
                // Given up when this QEMU has gone - one that WHPX stopped
                // is followed by another on the same port, which answers
                // one connection only, and that one is its own run's.
                lock (control) qmp.Connect(qmpPort, TimeSpan.FromSeconds(15), () => HasEnded(p));
                if (HasEnded(p)) return;
                Set(RunState.Running);
                timer = new Timer(_ => TakePicture(), null, ScreenEvery, ScreenEvery);
            }
            catch (Exception e)
            {
                if (!HasEnded(p)) Say($"launcher: {e.Message}");
            }
        });
    }

    static bool HasEnded(Process p)
    {
        try { return p.HasExited; } catch { return true; }
    }

    void QemuSaid(string? line)
    {
        if (string.IsNullOrEmpty(line)) return;
        lock (gate)
        {
            var t = outputTail + line + "\n";
            outputTail = t.Length > 4000 ? t[^4000..] : t;
            if (line.Contains(WhpxWorking, StringComparison.OrdinalIgnoreCase)) UsingWhpx = true;
        }
        Say($"qemu: {line}");
    }

    /// QEMU's screen into screen.png.
    public bool TakePicture()
    {
        lock (control)
        {
            if (!qmp.IsConnected) return false;
            var part = Path.Combine(Machine.Folder, "screen.part.png");
            try
            {
                qmp.Execute("screendump", new JsonObject { ["filename"] = part, ["format"] = "png" });
                if (!File.Exists(part)) return false;
                File.Move(part, Machine.Screen, overwrite: true);
                ScreenTaken?.Invoke();
                return true;
            }
            catch
            {
                return false;
            }
        }
    }

    public void Stop()
    {
        Set(RunState.Stopping);
        Task.Run(() =>
        {
            timer?.Dispose();
            TakePicture();
            try
            {
                lock (control) qmp.Execute("system_powerdown");
                Say("launcher: asked Kosmos to power off");
            }
            catch (Exception e)
            {
                Say($"launcher: power off not sent: {e.Message}");
            }
            if (WaitForExit(StopTimeout)) return;
            Say($"launcher: Kosmos did not power off in {(int)StopTimeout.TotalSeconds} s; quitting QEMU");
            ForceQuitNow();
        });
    }

    /// Without asking Kosmos: QEMU's `quit`, then the process ended.
    public void ForceQuit()
    {
        Set(RunState.Stopping);
        Task.Run(ForceQuitNow);
    }

    void ForceQuitNow()
    {
        timer?.Dispose();
        try { lock (control) qmp.Execute("quit"); } catch { }
        if (WaitForExit(TimeSpan.FromSeconds(3))) return;
        Process? p;
        lock (gate) p = process;
        try { p?.Kill(entireProcessTree: true); } catch { }
    }

    bool WaitForExit(TimeSpan t)
    {
        Process? p;
        lock (gate) p = process;
        try { return p is null || p.WaitForExit(t); } catch { return true; }
    }

    void Exited(Process p, TimeSpan after)
    {
        // The output's last lines arrive after Exited; WaitForExit() with no
        // limit waits for them.
        try { p.WaitForExit(); } catch { }
        timer?.Dispose();
        qmp.Dispose();
        var status = 0;
        try { status = p.ExitCode; } catch { }
        string tail;
        bool wasStopping;
        lock (gate) { tail = outputTail; wasStopping = State == RunState.Stopping; }

        if (status != 0 && after < TimeSpan.FromSeconds(15) && !wasStopping && !FellBackToEmulation
            && Command.Arguments.Contains("whpx") && tail.Contains("whpx", StringComparison.OrdinalIgnoreCase))
        {
            FellBackToEmulation = true;
            settingsUsed.Accelerator = Accelerator.Emulation;
            FlushHeld();
            Command = CommandFor(Machine, settingsUsed, Host, Qemu, LogPath, qmpPort);
            Say($"launcher: QEMU stopped as WHPX started; starting again under emulation\n# {Command.WindowsLine}");
            try { Start(); return; }
            catch (Exception e) { Say($"launcher: {e.Message}"); }
        }
        lock (gate) ExitCode = status;
        Say($"launcher: QEMU ended, status {status}");
        FlushHeld();
        Set(RunState.Stopped);
    }

    void Set(RunState s)
    {
        lock (gate) State = s;
        StateChanged?.Invoke(s);
    }

    /// A line into the log once QEMU has ended, and held until then. Two
    /// writers at the end of one file would need O_APPEND, which .NET's
    /// FileMode.Append is not - it seeks to the end and then writes, so a
    /// line QEMU wrote in between would be overwritten - and QEMU for
    /// Windows does not share the file for writing anyway.
    void Say(string text)
    {
        var line = text.EndsWith('\n') ? text : text + "\n";
        lock (gate)
        {
            var qemuWriting = process is { } p && !HasEnded(p);
            if (!qemuWriting && held.Length == 0 && TryAppend(line)) return;
            held.Append(line);
        }
    }

    void FlushHeld()
    {
        lock (gate)
        {
            if (held.Length > 0 && TryAppend(held.ToString())) held.Clear();
        }
    }

    bool TryAppend(string text)
    {
        try
        {
            using var f = new FileStream(LogPath, FileMode.Append, FileAccess.Write, FileShare.ReadWrite | FileShare.Delete);
            f.Write(Encoding.UTF8.GetBytes(text));
            return true;
        }
        catch (IOException) { return false; }
        catch (UnauthorizedAccessException) { return false; }
    }

    /// Whether a run's console says the desktop came up: the window
    /// manager prints this once it has drawn it (0.12.185:
    /// `wm: the desktop drawn with: none - framebuffer`).
    public static bool ReachedDesktop(string log) => log.Contains("wm: the desktop drawn");

    /// The last `lines` lines of a log, for the window. Read with every
    /// sharing allowed, since QEMU is writing it.
    public static string Tail(string path, int lines = 200)
    {
        try
        {
            using var f = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            var from = Math.Max(0, f.Length - 64_000);
            f.Position = from;
            var bytes = new byte[f.Length - from];
            f.ReadExactly(bytes);
            var text = Encoding.UTF8.GetString(bytes).Replace("\r\n", "\n");
            var all = text.Split('\n');
            return string.Join('\n', all.Skip(Math.Max(0, all.Length - lines)));
        }
        catch (IOException) { return ""; }
        catch (UnauthorizedAccessException) { return ""; }
    }
}
