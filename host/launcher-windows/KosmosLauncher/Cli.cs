// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// The launcher from a terminal, through the same LauncherCore the window
// uses - for a first try on a new PC, where it says in one go what the
// window would find:
//
//   & '.\Kosmos Launcher.exe' --self-test | Write-Output
//   & '.\Kosmos Launcher.exe' --check | Write-Output     the newest release
//   & '.\Kosmos Launcher.exe' --list | Write-Output      the machines
//   & '.\Kosmos Launcher.exe' --command NAME | Write-Output
//
// It is a window program, so PowerShell waits for it only when its output
// is piped, which is what `| Write-Output` is for. Run from cmd.exe it
// writes into that console instead (AttachConsole). Whatever it printed is
// also kept in %LOCALAPPDATA%\Kosmos Launcher\cli.txt.

using System.IO;
using System.Runtime.InteropServices;
using System.Text;

namespace Kosmos.Launcher.Windows;

static class Cli
{
    [DllImport("kernel32.dll")]
    static extern bool AttachConsole(int pid);

    static readonly StringBuilder said = new();

    static void Say(string s)
    {
        said.AppendLine(s);
        try { System.Console.Out.WriteLine(s); System.Console.Out.Flush(); } catch { }
    }

    public static int Run(string[] args)
    {
        if (System.Console.IsOutputRedirected is false) AttachConsole(-1);
        var code = 0;
        try
        {
            Task.Run(() => Dispatch(args)).GetAwaiter().GetResult();
        }
        catch (Exception e)
        {
            Say($"error: {e.Message}");
            code = 1;
        }
        try
        {
            var root = Places.TestRoot ?? Places.DefaultRoot;
            Directory.CreateDirectory(root);
            File.WriteAllText(Path.Combine(root, "cli.txt"), said.ToString());
        }
        catch { }
        return code;
    }

    static Store Store
    {
        get
        {
            var prefs = Preferences.Load();
            return new Store(Places.Standard(prefs.MachinesFolder is { Length: > 0 } f ? f : null));
        }
    }

    static Machine FindMachine(string name) =>
        Store.Machines().FirstOrDefault(m => m.Name == name || m.Id == name)
        ?? throw StoreException.Missing($"A machine called {name}");

    static async Task Dispatch(string[] args)
    {
        var host = HostInfo.Current;
        switch (args[0])
        {
            case "--version":
                Say($"{Launcher.Name} {Launcher.Version}");
                break;
            case "--self-test":
                Say($"{Launcher.Name} {Launcher.Version}");
                Say($"host: {host.Cpu}, {host.MemoryGB} GB, {host.Cores} cores, Windows Hypervisor Platform: {host.Hypervisor}"
                    + (host.EmulatesRelease ? "; releases run emulated" : "; releases can run under WHPX"));
                var loc = new QemuLocator();
                Say($"looked in: {string.Join("; ", loc.SearchOrder)}");
                Say(new QemuLocator().Search() switch
                {
                    QemuSearch.Found f => $"qemu: {f.Install.Path}, version {f.Install.Version}",
                    QemuSearch.TooOld t => $"qemu: {t.Install.Path}, version {t.Install.Version}, older than {QemuLocator.Minimum}",
                    _ => $"qemu: missing ({QemuLocator.WingetInstall}, or {QemuLocator.InstallersPage})",
                });
                var store = Store;
                Say($"machines: {store.Places.Machines}, {store.Machines().Count} of them");
                var c = QemuCommand.Make(new MachineSettings("Test"), "kosmos-x86_64.bin", "kosmos-home.img", host,
                                         new QemuConsole.Stdio());
                Say($"default command: {c.PowerShellLine}");
                break;
            case "--check":
                var r = await Releases.LatestAsync();
                Say($"newest: {r.Tag}, {r.Title}, published {r.Published?.ToString("u") ?? "?"}");
                foreach (var a in r.Assets) Say($"  {a.Name}  {a.Size}  {a.Digest}");
                Say($"packages published: {(r.HasPackages ? "yes" : "no")}");
                break;
            case "--list":
                foreach (var m in Store.Machines()) Say($"{m.Name}  {m.Record.Version?.ToString() ?? "?"}  {m.Folder}");
                break;
            case "--command":
                if (args.Length < 2) throw StoreException.Missing("A machine's name");
                var machine = FindMachine(args[1]);
                var qemu = new QemuLocator().Search() is QemuSearch.Found q ? q.Install.Path : QemuCommand.DefaultProgram;
                Say(new MachineRun(machine, qemu, host, Store.Places).Command.PowerShellLine);
                break;
            default:
                throw StoreException.Missing($"A command called {args[0]}");
        }
    }
}
