// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// The machines on disk, the Mac tests' StoreTests.swift: made from a kernel
// and a gzipped disk, duplicated, renamed, and updated with /Home kept and
// the old kernel there to go back to. And what is Windows's own: folder
// names Windows refuses, the Recycle Bin, and a machine.json the Mac wrote.

using System.IO.Compression;
using System.Text;
using Xunit;

namespace Kosmos.Launcher.Tests;

public sealed class StoreTests : IDisposable
{
    readonly string root = Directory.CreateTempSubdirectory("kl-store-").FullName;
    readonly List<string> recycled = [];
    readonly Store store;

    public StoreTests()
    {
        store = new Store(new Places(Path.Combine(root, "Machines"), Path.Combine(root, "Cache"), Path.Combine(root, "Logs")))
        {
            Recycle = f =>
            {
                var bin = Directory.CreateDirectory(Path.Combine(root, "Recycle Bin")).FullName;
                var to = Path.Combine(bin, Path.GetFileName(f));
                Directory.Move(f, to);
                recycled.Add(to);
            },
        };
    }

    public void Dispose() { try { Directory.Delete(root, true); } catch { } }

    /// A disk of 64 MB, mostly zeros, gzipped, and a kernel.
    (string Kernel, string Home, byte[] Raw) MakeRelease(string version)
    {
        var raw = new byte[64 << 20];
        "KOSMO"u8.CopyTo(raw);
        "abc"u8.CopyTo(raw.AsSpan(40 << 20));
        var gz = Path.Combine(root, $"home-{version}.img.gz");
        using (var f = File.Create(gz))
        using (var z = new GZipStream(f, CompressionLevel.Fastest))
            z.Write(raw);
        var kernel = Path.Combine(root, $"kernel-{version}.bin");
        File.WriteAllText(kernel, $"kernel {version}");
        return (kernel, gz, raw);
    }

    [Fact]
    public void MakeAMachine()
    {
        var r = MakeRelease("0.12.185");
        var progressSeen = false;
        var m = store.Create(new MachineSettings("Everyday"), KosmosVersion.Of("0.12.185"), r.Kernel, r.Home,
                             _ => progressSeen = true);
        Assert.True(progressSeen);
        Assert.Equal(r.Raw, File.ReadAllBytes(m.Home));
        Assert.Equal(64L << 20, m.DiskBytes);
        Assert.Equal(64L << 20, Unpack.GzipSize(r.Home));
        Assert.Equal(["Everyday"], store.Machines().Select(x => x.Name));
        Assert.False(Directory.Exists(m.Folder + ".making"));
        if (OperatingSystem.IsWindows())
            Assert.True(m.DiskBytesUsedHere < 8 << 20, $"{m.DiskBytesUsedHere} bytes used: not sparse");
    }

    [Fact]
    public void ABrokenImageLeavesNothing()
    {
        var r = MakeRelease("1.0.0");
        var bad = Path.Combine(root, "bad.img.gz");
        var bytes = File.ReadAllBytes(r.Home);
        File.WriteAllBytes(bad, bytes[..(bytes.Length / 2)].Concat(new byte[100]).ToArray());
        Assert.ThrowsAny<Exception>(() => store.Create(new MachineSettings("Bad"), null, r.Kernel, bad));
        Assert.Empty(store.Machines());
        Assert.Empty(Directory.GetDirectories(store.Places.Machines));
    }

    [Fact]
    public void NamesDuplicatesAndFolderNames()
    {
        var r = MakeRelease("1.0.0");
        var a = store.Create(new MachineSettings("A/B: test"), null, r.Kernel, r.Home);
        Assert.Equal("A-B- test", a.Id);
        var b = store.Duplicate(a, "A/B: test");
        Assert.Equal("A-B- test 2", b.Id);
        Assert.Equal(r.Raw, File.ReadAllBytes(b.Home));
        var c = store.Rename(b, "Clean test");
        Assert.Equal("Clean test", c.Name);
        Assert.Equal("Clean test", c.Id);
        Assert.Equal(["A/B: test", "Clean test"], store.Machines().Select(x => x.Name).Order());

        Assert.Equal("con-", Path.GetFileName(store.FreshFolder("con")));
        Assert.Equal("Machine", Path.GetFileName(store.FreshFolder("  ")));
        Assert.Equal("a-b-c-d", Path.GetFileName(store.FreshFolder("a\\b*c?d")));
    }

    [Fact]
    public void UpdateKeepsHomeAndCanGoBack()
    {
        var old = MakeRelease("0.12.185");
        var @new = MakeRelease("0.12.205");
        var m = store.Create(new MachineSettings("Everyday"), KosmosVersion.Of("0.12.185"), old.Kernel, old.Home);
        // Something of the person's own on /Home.
        using (var h = new FileStream(m.Home, FileMode.Open, FileAccess.Write))
        {
            h.Position = 1 << 20;
            h.Write("mine"u8);
        }
        var homeBefore = File.ReadAllBytes(m.Home);

        m = store.Update(m, @new.Kernel, KosmosVersion.Of("0.12.205"));
        Assert.Equal("kernel 0.12.205", File.ReadAllText(m.Kernel));
        Assert.Equal("kernel 0.12.185", File.ReadAllText(m.PreviousKernel));
        Assert.Equal(KosmosVersion.Of("0.12.205"), m.Record.Version);
        Assert.Equal(KosmosVersion.Of("0.12.185"), m.Record.PreviousVersion);
        Assert.True(m.CanGoBack);
        Assert.Equal(homeBefore, File.ReadAllBytes(m.Home));

        var back = store.GoBack(m);
        Assert.Equal("kernel 0.12.185", File.ReadAllText(back.Kernel));
        Assert.Equal(KosmosVersion.Of("0.12.185"), back.Record.Version);
        Assert.False(back.CanGoBack);
        Assert.Equal(homeBefore, File.ReadAllBytes(back.Home));
        Assert.Throws<StoreException>(() => store.GoBack(back));

        var again = store.Update(back, @new.Kernel, KosmosVersion.Of("0.12.205"));
        var kept = store.KeepUpdate(again);
        Assert.False(kept.CanGoBack);
        Assert.False(File.Exists(kept.PreviousKernel));
        Assert.Equal(KosmosVersion.Of("0.12.205"), store.Load(kept.Folder).Record.Version);
    }

    [Fact]
    public void AfterARunThatReachedTheDesktop()
    {
        var old = MakeRelease("0.12.180");
        var @new = MakeRelease("0.12.185");
        var m = store.Create(new MachineSettings("U"), KosmosVersion.Of("0.12.180"), old.Kernel, old.Home);
        m = store.Update(m, @new.Kernel, KosmosVersion.Of("0.12.185"));
        // A run that stopped before the desktop keeps the way back.
        m = store.AfterRun(m, "starting wm\nwm: the window server answers\n");
        Assert.True(m.CanGoBack);
        m = store.AfterRun(m, "wm: the desktop drawn with: none - framebuffer\n");
        Assert.False(m.CanGoBack);
        Assert.Equal(KosmosVersion.Of("0.12.185"), m.Record.Version);
    }

    [Fact]
    public void RecycleBinIsNotForGood()
    {
        var r = MakeRelease("1.0.0");
        var m = store.Create(new MachineSettings("Gone"), null, r.Kernel, r.Home);
        store.Trash(m);
        Assert.Empty(store.Machines());
        Assert.True(File.Exists(Path.Combine(Assert.Single(recycled), "home.img")));
    }

    [Fact]
    public void AMachineTheMacWrote()
    {
        // As JSONEncoder.launcher writes it: sorted keys, ISO 8601 dates
        // without fractions, nothing for a missing value.
        var folder = Directory.CreateDirectory(Path.Combine(store.Places.Machines, "Everyday")).FullName;
        File.WriteAllText(Path.Combine(folder, "machine.json"), """
            {
              "diskBytes" : 2361393152,
              "lastStarted" : "2026-12-02T15:43:00Z",
              "previousVersion" : "0.12.180",
              "settings" : {
                "accelerator" : "automatic",
                "display" : "virtioGPU",
                "fullScreen" : false,
                "memoryGB" : 6,
                "name" : "Everyday",
                "network" : true,
                "processors" : 4,
                "release" : true,
                "scaleToFit" : true,
                "screen" : { "height" : 1080, "width" : 1920 },
                "sound" : true,
                "sshPort" : 2222,
                "startAt" : "prompt",
                "window" : true
              },
              "version" : "0.12.185"
            }
            """, Encoding.UTF8);
        var m = Assert.Single(store.Machines());
        Assert.Equal(KosmosVersion.Of("0.12.185"), m.Record.Version);
        Assert.Equal(KosmosVersion.Of("0.12.180"), m.Record.PreviousVersion);
        Assert.Equal(new DateTimeOffset(2026, 12, 2, 15, 43, 0, TimeSpan.Zero), m.Record.LastStarted);
        Assert.Equal(new ScreenSize(1920, 1080), m.Record.Settings.Screen);
        Assert.Equal(Display.VirtioGPU, m.Record.Settings.Display);
        Assert.Equal(StartAt.Prompt, m.Record.Settings.StartAt);
        Assert.Equal(2222, m.Record.Settings.SshPort);
        Assert.Null(m.Record.Settings.VncPort);

        store.Save(m);
        var written = File.ReadAllText(m.RecordPath);
        Assert.Contains("\"lastStarted\": \"2026-12-02T15:43:00Z\"", written);
        Assert.Contains("\"display\": \"virtioGPU\"", written);
        Assert.DoesNotContain("vncPort", written);
    }
}

public class RunLogTests
{
    [Fact]
    public void DesktopReachedFromTheConsole()
    {
        // Lines from 0.12.185's console, started by the launcher.
        Assert.True(MachineRun.ReachedDesktop(
            "starting wm\nwm: the window server composes, 1920x1080\nwm: the desktop drawn with: none - framebuffer\n"));
        Assert.False(MachineRun.ReachedDesktop("starting wm\nwm: the window server answers\n"));
    }

    [Fact]
    public void Tail()
    {
        var u = Path.Combine(Path.GetTempPath(), $"kl-tail-{Guid.NewGuid()}.log");
        try
        {
            File.WriteAllText(u, string.Join("\r\n", Enumerable.Range(1, 500).Select(i => $"line {i}")));
            Assert.Equal("line 498\nline 499\nline 500", MachineRun.Tail(u, 3));
            // While another writer holds it, as QEMU does.
            using var holder = new FileStream(u, FileMode.Append, FileAccess.Write, FileShare.Read);
            Assert.Equal("line 500", MachineRun.Tail(u, 1));
        }
        finally { File.Delete(u); }
        Assert.Equal("", MachineRun.Tail(u));
    }
}
