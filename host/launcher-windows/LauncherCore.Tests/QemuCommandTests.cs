// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// H1's check on Windows: the command line held to the Mac launcher's, case
// by case, from what the Mac core wrote down (Fixtures/mac-commands.json,
// made by Scripts/fixtures.sh) - and the Mac core is held to
// run-kosmos-x86.sh by its own tests. Only the four documented Windows
// differences are applied to the Mac's list before comparing: gtk for
// cocoa, dsound for coreaudio, WHPX or TCG where the Mac says HVF or
// nothing, and QMP on TCP for the Unix socket. On a computer with /bin/sh
// the script itself is run as well, against a QEMU that only writes down
// its arguments.

using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text.Json;
using System.Text.Json.Nodes;
using Xunit;
using Xunit.Abstractions;

namespace Kosmos.Launcher.Tests;

public class QemuCommandTests(ITestOutputHelper output)
{
    static readonly HostInfo Plain = new(Architecture.X64, 16UL << 30, 8, HypervisorPlatform.TurnedOff);
    static readonly HostInfo Whpx = new(Architecture.X64, 16UL << 30, 8, HypervisorPlatform.Available);
    const int QmpPort = 4444;

    public static string FixturePath(string name) => Path.Combine(AppContext.BaseDirectory, "Fixtures", name);

    public static IEnumerable<object[]> MacCases()
    {
        var all = JsonNode.Parse(File.ReadAllText(FixturePath("mac-commands.json")))!.AsArray();
        return all.Select(c => new object[] { c!["name"]!.GetValue<string>() });
    }

    static JsonObject Case(string name) =>
        JsonNode.Parse(File.ReadAllText(FixturePath("mac-commands.json")))!.AsArray()
            .Select(c => c!.AsObject()).Single(c => c["name"]!.GetValue<string>() == name);

    /// The Mac's list with the Windows differences, and only those.
    static List<string> Windowsed(List<string> mac, string? qmpSocket)
    {
        var a = mac.ToList();
        var hvf = a.IndexOf("hvf");
        if (hvf > 0)
        {
            Assert.Equal(["-accel", "hvf", "-cpu", "host"], a.GetRange(hvf - 1, 4));
            a.RemoveRange(hvf - 1, 4);
        }
        var afterDisk = a.IndexOf("nvme,drive=d0,serial=kosmos") + 1;
        Assert.True(afterDisk > 0);
        a.InsertRange(afterDisk, hvf > 0 ? ["-accel", "whpx", "-accel", "tcg"] : ["-accel", "tcg"]);
        for (var i = 0; i < a.Count; i++)
        {
            if (a[i].StartsWith("cocoa")) a[i] = "gtk" + a[i]["cocoa".Length..];
            if (a[i] == "coreaudio,id=a0") a[i] = "dsound,id=a0";
            if (qmpSocket is not null && a[i] == $"unix:{qmpSocket},server=on,wait=off")
                a[i] = $"tcp:127.0.0.1:{QmpPort},server=on,wait=off";
        }
        return a;
    }

    [Theory]
    [MemberData(nameof(MacCases))]
    public void TheMacsCommandLine(string name)
    {
        var c = Case(name);
        var settings = c["settings"].Deserialize<MachineSettings>(Store.Json)!;
        var host = c["host"]!.GetValue<string>() == "x86_64" ? Whpx : Plain;
        QemuConsole console = c["console"]!.GetValue<string>() == "launcher"
            ? new QemuConsole.Launcher(c["serialLog"]!.GetValue<string>(), QmpPort, $"Kosmos - {settings.Name}")
            : new QemuConsole.Stdio();
        var mine = QemuCommand.Make(settings, c["kernel"]!.GetValue<string>(), c["home"]!.GetValue<string>(),
                                    host, console).Arguments.ToList();
        var mac = c["arguments"]!.AsArray().Select(x => x!.GetValue<string>()).ToList();
        Assert.Equal(Windowsed(mac, c["qmpSocket"]?.GetValue<string>()), mine);
    }

    [Fact]
    public void EveryCaseIsThere()
    {
        Assert.Equal(16, MacCases().Count());
    }

    [Fact]
    public void SettingsWrittenHereReadTheSameAsTheMacs()
    {
        // Every key the Mac's machine.json has, with the same values, and no
        // others; ports and a screen are left out when there are none, as
        // the Mac leaves them out.
        foreach (var c in JsonNode.Parse(File.ReadAllText(FixturePath("mac-commands.json")))!.AsArray())
        {
            var mac = c!["settings"]!.AsObject();
            var s = mac.Deserialize<MachineSettings>(Store.Json)!;
            var back = JsonNode.Parse(JsonSerializer.Serialize(s, Store.Json))!.AsObject();
            Assert.Equal(mac.Select(kv => kv.Key).Order(), back.Select(kv => kv.Key).Order());
            foreach (var (k, v) in mac) Assert.True(JsonNode.DeepEquals(v, back[k]), $"{k}: {v} and {back[k]}");
        }
    }

    [Fact]
    public void AnOldMachineJsonStillOpens()
    {
        var s = JsonSerializer.Deserialize<MachineSettings>("""{"name":"Old","memoryGB":2}""", Store.Json)!;
        Assert.Equal(2, s.MemoryGB);
        Assert.Equal(4, s.Processors);
        Assert.True(s.Sound);
        Assert.Equal(Display.Ramfb, s.Display);
    }

    [Fact]
    public void Accelerators()
    {
        var s = new MachineSettings("A");
        Assert.Equal(["-accel", "whpx", "-accel", "tcg"], QemuCommand.AcceleratorArguments(s, Whpx));
        Assert.Equal(["-accel", "tcg"], QemuCommand.AcceleratorArguments(s, Plain));
        Assert.Equal(["-accel", "tcg"],
                     QemuCommand.AcceleratorArguments(s, Whpx with { Hypervisor = HypervisorPlatform.NotRunning }));
        s.Accelerator = Accelerator.Emulation;
        Assert.Equal(["-accel", "tcg"], QemuCommand.AcceleratorArguments(s, Whpx));
    }

    [Fact]
    public void PathsWithSpacesStayOneArgument()
    {
        var a = QemuCommand.Make(new MachineSettings("S"), @"C:\Users\A B\kernel.bin", @"C:\Users\A B\home.img",
                                 Plain, new QemuConsole.Stdio()).Arguments;
        Assert.Equal(@"C:\Users\A B\kernel.bin", a[^1]);
        Assert.Contains(@"file=C:\Users\A B\home.img,format=raw,if=none,id=d0", a);
    }

    [Fact]
    public void WindowsQuoting()
    {
        Assert.Equal("plain", QemuCommand.WindowsQuote("plain"));
        Assert.Equal("\"C:\\Program Files\\qemu\\q.exe\"", QemuCommand.WindowsQuote(@"C:\Program Files\qemu\q.exe"));
        Assert.Equal("\"a \\\"b\\\"\"", QemuCommand.WindowsQuote("a \"b\""));
        Assert.Equal("\"C:\\a b\\\\\"", QemuCommand.WindowsQuote(@"C:\a b\"));
        Assert.Equal("\"\"", QemuCommand.WindowsQuote(""));
    }

    [Fact]
    public void PowerShellLine()
    {
        Assert.Equal("-M", QemuCommand.PowerShellQuote("-M"));
        Assert.Equal("'user,id=n0'", QemuCommand.PowerShellQuote("user,id=n0"));
        Assert.Equal("'it''s'", QemuCommand.PowerShellQuote("it's"));
        var c = QemuCommand.Make(new MachineSettings("P"), @"C:\k.bin", @"C:\h.img", Plain, new QemuConsole.Stdio(),
                                 @"C:\Program Files\qemu\qemu-system-x86_64.exe");
        Assert.StartsWith(@"& 'C:\Program Files\qemu\qemu-system-x86_64.exe' -M q35 -m 4G", c.PowerShellLine);
        Assert.EndsWith(@"-kernel C:\k.bin", c.PowerShellLine);
    }

    [Fact]
    public void SettingsProblems()
    {
        var s = new MachineSettings(" ") { Screen = new ScreenSize(100, 100), VncPort = 80 };
        Assert.Equal(3, s.Problems().Count);
        s = new MachineSettings("Fine");
        Assert.Empty(s.Problems());
        s.VncPort = 5901; s.SshPort = 5901;
        Assert.Single(s.Problems());
        s = new MachineSettings("Fine") { MemoryGB = 32 };
        Assert.NotNull(s.MemoryWarning(Plain));
    }

    // run-kosmos-x86.sh itself, where there is a shell to run it.

    [Fact]
    public void TheScriptAgreesWhereItCanRun()
    {
        var script = Path.GetFullPath(Path.Combine(RepoRoot(), "run-kosmos-x86.sh"));
        if (OperatingSystem.IsWindows() || !File.Exists("/bin/sh") || !File.Exists(script))
        {
            output.WriteLine("no /bin/sh or no script here: held to the Mac's fixture only");
            return;
        }
        var dir = Directory.CreateTempSubdirectory("kl-script-").FullName;
        try
        {
            var bin = Directory.CreateDirectory(Path.Combine(dir, "bin")).FullName;
            File.WriteAllBytes(Path.Combine(dir, "kosmos-0.12.185-x86_64.bin"), []);
            File.WriteAllBytes(Path.Combine(dir, "kosmos-0.12.185-home.img"), []);
            var fake = Path.Combine(bin, "qemu-system-x86_64");
            File.WriteAllText(fake, "#!/bin/sh\nprintf '%s\\0' \"$@\" > \"$ARGS_OUT\"\n");
            File.SetUnixFileMode(fake, UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);
            File.Copy(script, Path.Combine(dir, "run-kosmos-x86.sh"));

            foreach (var (options, change) in new (string[], Action<MachineSettings>)[]
            {
                ([], _ => { }),
                (["-r", "2560x1440"], s => s.Screen = new ScreenSize(2560, 1440)),
                (["-m", "8G"], s => s.MemoryGB = 8),
                (["-nosound"], s => s.Sound = false),
                (["-shell"], s => s.StartAt = StartAt.Prompt),
                (["-serial"], s => { s.Window = false; s.StartAt = StartAt.Prompt; }),
            })
            {
                var argsOut = Path.Combine(dir, "args");
                var p = new ProcessStartInfo("/bin/sh") { WorkingDirectory = dir, RedirectStandardOutput = true };
                p.ArgumentList.Add("./run-kosmos-x86.sh");
                foreach (var o in options) p.ArgumentList.Add(o);
                p.Environment["PATH"] = bin + ":/usr/bin:/bin";
                p.Environment["ARGS_OUT"] = argsOut;
                using (var proc = Process.Start(p)!)
                {
                    proc.StandardOutput.ReadToEnd();
                    proc.WaitForExit();
                    Assert.Equal(0, proc.ExitCode);
                }
                var script_ = File.ReadAllText(argsOut).Split('\0').SkipLast(1).ToList();
                var s = new MachineSettings("Everyday");
                change(s);
                var mine = QemuCommand.Make(s, "./kosmos-0.12.185-x86_64.bin", "./kosmos-0.12.185-home.img", Plain,
                                            new QemuConsole.Stdio()).Arguments.ToList();
                Assert.Equal(Windowsed(script_, null), mine);
            }
        }
        finally
        {
            Directory.Delete(dir, true);
        }
    }

    public static string RepoRoot()
    {
        var d = new DirectoryInfo(AppContext.BaseDirectory);
        while (d is not null && !File.Exists(Path.Combine(d.FullName, "VERSION"))) d = d.Parent;
        return d?.FullName ?? AppContext.BaseDirectory;
    }
}
