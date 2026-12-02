// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// QMP and a running machine, against a made-up QEMU: a short Python
// program that takes the launcher's command line, writes a console to the
// log, answers QMP on the port it was given - its greeting, an event
// before an answer, `screendump`, `system_powerdown` - and can fail as
// WHPX does when it starts. It runs where python3 does (this Mac); on
// Windows these tests say so and pass, and Diego's first try is the check.

using System.Net;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json.Nodes;
using Xunit;
using Xunit.Abstractions;

namespace Kosmos.Launcher.Tests;

public sealed class RunnerTests(ITestOutputHelper output) : IDisposable
{
    readonly string root = Directory.CreateTempSubdirectory("kl-run-").FullName;

    public void Dispose() { try { Directory.Delete(root, true); } catch { } }

    const string FakeQemu = """
        #!/usr/bin/env python3
        import json, os, socket, sys
        args = sys.argv[1:]
        def after(flag):
            return [args[i + 1] for i, a in enumerate(args) if a == flag]
        accels = after("-accel")
        port = int(after("-qmp")[0].split(":")[2].split(",")[0])
        chardev = after("-chardev")[0].replace(",,", "\0")
        log = [p[5:] for p in chardev.split(",") if p.startswith("path=")][0].replace("\0", ",")
        if "whpx" in accels and os.environ.get("FAKE_FAIL_WHPX"):
            print("WHPX: Unexpected VP exit code 4", file=sys.stderr, flush=True)
            sys.exit(1)
        if "whpx" in accels:
            print("Windows Hypervisor Platform accelerator is operational", flush=True)
        s = socket.socket()
        s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        s.bind(("127.0.0.1", port))
        s.listen(1)
        with open(log, "a") as f:
            f.write("kosmos 0.12.185 x86_64\nwm: the desktop drawn with: none - framebuffer\n")
        c, _ = s.accept()
        r = c.makefile("r")
        def send(o):
            c.sendall((json.dumps(o) + "\r\n").encode())
        send({"QMP": {"version": {"qemu": {"major": 11}}, "capabilities": []}})
        for line in r:
            m = json.loads(line)
            cmd = m.get("execute")
            if cmd == "qmp_capabilities":
                send({"return": {}})
            elif cmd == "screendump":
                open(m["arguments"]["filename"], "wb").write(b"\x89PNG fake")
                send({"event": "SOMETHING", "data": {}})
                send({"return": {}})
            elif cmd == "system_powerdown":
                send({"return": {}})
                with open(log, "a") as f:
                    f.write("power: the button, powering off\n")
                sys.exit(0)
            elif cmd == "quit":
                send({"return": {}})
                sys.exit(0)
            else:
                send({"error": {"class": "CommandNotFound", "desc": "The command %s has not been found" % cmd}})
        """;

    string? MakeFake()
    {
        if (OperatingSystem.IsWindows() || !File.Exists("/usr/bin/python3"))
        {
            output.WriteLine("no python3 here: the run is checked on Windows by hand");
            return null;
        }
        var p = Path.Combine(root, "qemu-system-x86_64");
        File.WriteAllText(p, FakeQemu.Replace("\r\n", "\n") + "\n");
        if (!OperatingSystem.IsWindows())
            File.SetUnixFileMode(p, UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);
        return p;
    }

    (Machine, Places) MakeMachine(string folderName)
    {
        var folder = Directory.CreateDirectory(Path.Combine(root, "Machines", folderName)).FullName;
        File.WriteAllText(Path.Combine(folder, "kernel.bin"), "k");
        File.WriteAllText(Path.Combine(folder, "home.img"), "h");
        var places = new Places(Path.Combine(root, "Machines"), Path.Combine(root, "Cache"), Path.Combine(root, "Logs"));
        return (new Machine(folder, new MachineRecord { Settings = new MachineSettings("Every, day") }), places);
    }

    static readonly HostInfo Whpx = new(Architecture.X64, 16UL << 30, 8, HypervisorPlatform.Available);

    static async Task Until(Func<bool> f, string what, int seconds = 20)
    {
        var end = DateTime.UtcNow.AddSeconds(seconds);
        while (!f())
        {
            if (DateTime.UtcNow > end) throw new TimeoutException(what);
            await Task.Delay(50);
        }
    }

    [Fact]
    public async Task StartPictureStop()
    {
        if (MakeFake() is not { } qemu) return;
        var (m, places) = MakeMachine("Every, day");
        var run = new MachineRun(m, qemu, Whpx, places);
        var states = new List<RunState>();
        run.StateChanged += s => { lock (states) states.Add(s); };
        run.Start();
        await Until(() => run.State == RunState.Running, "running");
        Assert.True(run.TakePicture());
        Assert.Equal("\x89PNG fake", File.ReadAllText(m.Screen, Encoding.Latin1));
        await Until(() => run.UsingWhpx, "WHPX said");
        run.Stop();
        await Until(() => !run.IsRunning, "stopped");
        Assert.Equal(0, run.ExitCode);
        Assert.False(run.FellBackToEmulation);
        lock (states) Assert.Equal([RunState.Starting, RunState.Running, RunState.Stopping, RunState.Stopped], states);

        var log = File.ReadAllText(run.LogPath);
        output.WriteLine(log);
        Assert.StartsWith($"# {Launcher.Name} {Launcher.Version}", log);
        Assert.Contains("-accel whpx -accel tcg", log);
        Assert.Contains("wm: the desktop drawn", log);
        Assert.Contains("launcher: asked Kosmos to power off", log);
        Assert.Contains("power: the button, powering off", log);
        Assert.Contains("qemu: " + MachineRun.WhpxWorking, log);
        Assert.Contains("launcher: QEMU ended, status 0", log);
        Assert.True(MachineRun.ReachedDesktop(log));
        Assert.Equal(Path.Combine(places.Logs, "Every, day"), Path.GetDirectoryName(run.LogPath));
    }

    [Fact]
    public async Task WhpxFailingStartsAgainUnderEmulation()
    {
        if (MakeFake() is not { } qemu) return;
        Environment.SetEnvironmentVariable("FAKE_FAIL_WHPX", "1");
        try
        {
            var (m, places) = MakeMachine("Fails");
            var run = new MachineRun(m, qemu, Whpx, places);
            run.Start();
            await Until(() => run.FellBackToEmulation && run.State == RunState.Running, "fell back and ran");
            Assert.DoesNotContain("whpx", run.Command.Arguments);
            Assert.Equal(["-accel", "tcg"], run.Command.Arguments.SkipWhile(a => a != "-accel").Take(2));
            run.ForceQuit();
            await Until(() => !run.IsRunning, "stopped");
            var log = File.ReadAllText(run.LogPath);
            output.WriteLine(log);
            Assert.Contains("qemu: WHPX: Unexpected VP exit code 4", log);
            Assert.Contains("starting again under emulation", log);
        }
        finally
        {
            Environment.SetEnvironmentVariable("FAKE_FAIL_WHPX", null);
        }
    }
}

public class QmpTests
{
    [Fact]
    public async Task ARefusalIsSaid()
    {
        var l = new TcpListener(IPAddress.Loopback, 0);
        l.Start();
        var port = ((IPEndPoint)l.LocalEndpoint).Port;
        var server = Task.Run(() =>
        {
            using var c = l.AcceptTcpClient();
            var s = c.GetStream();
            var r = new StreamReader(s);
            void Send(string j) => s.Write(Encoding.UTF8.GetBytes(j + "\r\n"));
            Send("""{"QMP": {"version": {}, "capabilities": []}}""");
            r.ReadLine(); Send("""{"return": {}}""");
            r.ReadLine(); Send("""{"timestamp": {}, "event": "RESET"}"""); Send("""{"return": {"running": true}}""");
            r.ReadLine(); Send("""{"error": {"class": "GenericError", "desc": "no such thing"}}""");
        });
        using var q = new QmpClient();
        q.Connect(port, TimeSpan.FromSeconds(5));
        Assert.True(q.IsConnected);
        var status = q.Execute("query-status");
        Assert.True(status?["running"]?.GetValue<bool>());
        var e = Assert.Throws<QmpException>(() => q.Execute("nothing", new JsonObject { ["a"] = 1 }));
        Assert.Contains("no such thing", e.Message);
        await server;
        l.Stop();
    }

    [Fact]
    public void NothingListeningIsSaid()
    {
        var port = QmpClient.FreePort();
        using var q = new QmpClient();
        Assert.Throws<QmpException>(() => q.Connect(port, TimeSpan.FromMilliseconds(300)));
    }
}
