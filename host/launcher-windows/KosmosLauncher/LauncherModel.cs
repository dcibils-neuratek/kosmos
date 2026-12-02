// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// What the window shows, kept in one place: the machines, which one is
// chosen, which are running, QEMU, the newest release and a download in
// progress. Every action the window offers is a method here, and every one
// of them goes to LauncherCore for the work - the Mac's Model.swift, for
// WPF. Changed is raised on the window's thread whenever any of it moved.

using System.Diagnostics;
using System.IO;
using System.Windows;
using System.Windows.Threading;

namespace Kosmos.Launcher.Windows;

/// What the download window shows.
public sealed class Transfer
{
    public required Release Release { get; init; }
    public required List<string> Files { get; init; }
    /// The new machine's name, or null for an update.
    public string? NewMachine { get; init; }
    public List<string> UpdateIds { get; init; } = [];
    public FetchProgress? Progress { get; set; }
    public HashSet<string> Checked { get; init; } = [];
    public double? Unpacking { get; set; }
    public bool Paused { get; set; }
    public string? Failure { get; set; }
}

public sealed class LauncherModel
{
    public HostInfo Host { get; } = HostInfo.Current;
    public Preferences Prefs { get; } = Preferences.Load();
    public string? MachinesFolder { get; private set; }
    public List<Machine> Machines { get; private set; } = [];
    public string? Selection { get; set; }
    public QemuSearch Qemu { get; private set; } = new QemuSearch.Missing();
    public Release? Latest { get; private set; }
    public string? ReleaseError { get; private set; }
    public Transfer? Transfer { get; private set; }
    public int PictureStamp { get; private set; }

    /// Raised on the window's thread after anything above changed.
    public event Action? Changed;
    /// A sentence for the person, shown in a message box.
    public event Action<string>? Message;
    /// A download has begun and wants its window.
    public event Action? TransferStarted;

    readonly Dictionary<string, MachineRun> runs = [];
    readonly Dispatcher ui = Dispatcher.CurrentDispatcher;
    Fetch? fetch;

    public LauncherModel()
    {
        if (Places.TestRoot is not null) MachinesFolder = Places.Standard().Machines;
        else if (Prefs.MachinesFolder is { Length: > 0 } saved) MachinesFolder = saved;
        FindQemu();
        Reload();
        var ticker = new DispatcherTimer(TimeSpan.FromSeconds(1), DispatcherPriority.Background, (_, _) => Tick(), ui);
        ticker.Start();
        _ = CheckForUpdateAsync();
    }

    public Store? Store => MachinesFolder is null ? null : new Store(Places.Standard(MachinesFolder));

    public Machine? Selected => Machines.FirstOrDefault(m => m.Id == Selection);

    void Raise() => ui.BeginInvoke(() => Changed?.Invoke());
    void Say(string text) => ui.BeginInvoke(() => Message?.Invoke(text));

    // First run

    public void UseMachinesFolder(string folder)
    {
        Directory.CreateDirectory(folder);
        Prefs.MachinesFolder = folder;
        SavePrefs();
        MachinesFolder = folder;
        Reload();
    }

    void SavePrefs()
    {
        try { Prefs.Save(); } catch (Exception e) { Say($"The launcher's settings were not saved: {e.Message}"); }
    }

    // QEMU

    public void FindQemu()
    {
        Qemu = new QemuLocator().Search();
        Raise();
    }

    public string? QemuPath => Qemu is QemuSearch.Found f ? f.Install.Path : null;

    // Machines

    public void Reload()
    {
        Machines = Store?.Machines() ?? [];
        if (Selection is null || Machines.All(m => m.Id != Selection)) Selection = Machines.FirstOrDefault()?.Id;
        Raise();
    }

    public MachineRun? RunOf(Machine m) => runs.GetValueOrDefault(m.Id);

    public bool IsRunning(Machine m) => runs.TryGetValue(m.Id, out var r) && r.IsRunning;

    public RunState? StateOf(Machine m) => runs.TryGetValue(m.Id, out var r) ? r.State : null;

    public bool CanStart(Machine m) => QemuPath is not null && !IsRunning(m) && File.Exists(m.Kernel);

    /// True when Start went ahead; false when the settings need a look.
    public bool Start(Machine m)
    {
        if (QemuPath is not { } qemu || Store is not { } store) return false;
        if (m.Record.Settings.Problems().Count > 0) return false;
        m.Record.LastStarted = DateTimeOffset.Now;
        try { store.Save(m); } catch { }
        var run = new MachineRun(m, qemu, Host, store.Places);
        var id = m.Id;
        run.StateChanged += s => ui.BeginInvoke(() => RunChanged(id, run, s));
        run.ScreenTaken += () => ui.BeginInvoke(() => { PictureStamp++; Changed?.Invoke(); });
        runs[id] = run;
        try
        {
            run.Start();
        }
        catch (Exception e)
        {
            runs.Remove(id);
            Say($"QEMU did not start: {e.Message}");
        }
        Reload();
        return true;
    }

    public void Stop(Machine m) => RunOf(m)?.Stop();
    public void ForceQuit(Machine m) => RunOf(m)?.ForceQuit();

    void RunChanged(string id, MachineRun run, RunState s)
    {
        if (s == RunState.Stopped)
        {
            if (run.FellBackToEmulation)
                Message?.Invoke($"WHPX would not start here, so {run.Machine.Name} ran under emulation. The log says why.");
            else if (run.ExitCode != 0 && run.StartedAt is { } at && DateTimeOffset.Now - at < TimeSpan.FromSeconds(10))
                Message?.Invoke($"QEMU stopped as it started (status {run.ExitCode}). The log says why.");
            // A new kernel that reached the desktop is kept, and the one
            // before it can go.
            if (Store is { } store && Machines.FirstOrDefault(m => m.Id == id) is { } m)
            {
                try { store.AfterRun(m, MachineRun.Tail(run.LogPath, 4000)); } catch { }
            }
            PictureStamp++;
            Reload();
        }
        Changed?.Invoke();
    }

    public void SaveSettings(Machine m, MachineSettings s)
    {
        if (Store is not { } store) return;
        try
        {
            if (s.Name != m.Name && !IsRunning(m)) m = store.Rename(m, s.Name);
            m.Record.Settings = s;
            store.Save(m);
            Selection = m.Id;
        }
        catch (Exception e)
        {
            Say($"The settings were not saved: {e.Message}");
        }
        Reload();
    }

    public void Duplicate(Machine m)
    {
        if (Store is not { } store) return;
        try { Selection = store.Duplicate(m, $"{m.Name} copy").Id; }
        catch (Exception e) { Say($"It was not copied: {e.Message}"); }
        Reload();
    }

    public void Trash(Machine m)
    {
        if (Store is not { } store || IsRunning(m)) return;
        try { store.Trash(m); }
        catch (Exception e) { Say($"It was not moved to the Recycle Bin: {e.Message}"); }
        Reload();
    }

    public void GoBack(Machine m)
    {
        if (Store is not { } store) return;
        try { store.GoBack(m); } catch (Exception e) { Say(e.Message); }
        Reload();
    }

    public QemuCommand CommandFor(Machine m)
    {
        if (RunOf(m) is { } r) return r.Command;
        var places = Store?.Places ?? Places.Standard();
        return new MachineRun(m, QemuPath ?? QemuCommand.DefaultProgram, Host, places).Command;
    }

    public void CopyCommandLine(Machine m)
    {
        try
        {
            Clipboard.SetText(CommandFor(m).PowerShellLine);
            Say("The command line is on the clipboard, for PowerShell.");
        }
        catch (Exception e)
        {
            Say($"The clipboard was busy: {e.Message}");
        }
    }

    public string LogFolder(Machine m) => Path.Combine((Store?.Places ?? Places.Standard()).Logs, m.Id);

    public void OpenLogFolder(Machine m)
    {
        var dir = LogFolder(m);
        Directory.CreateDirectory(dir);
        Open("explorer.exe", $"\"{dir}\"");
    }

    public void ShowInExplorer(Machine m) => Open("explorer.exe", $"/select,\"{m.Folder}\"");

    public static void OpenWeb(string url) => Open(url, null, shell: true);

    static void Open(string what, string? args, bool shell = false)
    {
        try
        {
            Process.Start(new ProcessStartInfo(what) { Arguments = args ?? "", UseShellExecute = shell })?.Dispose();
        }
        catch { }
    }

    // The log

    void Tick()
    {
        if (Prefs.LastReleaseCheck is { } last && DateTimeOffset.Now - last > TimeSpan.FromDays(1))
            _ = CheckForUpdateAsync();
        Changed?.Invoke();   // "running for N minutes", the log
    }

    public string? LatestLog(Machine m)
    {
        if (RunOf(m) is { } r) return r.LogPath;
        var dir = LogFolder(m);
        if (!Directory.Exists(dir)) return null;
        return Directory.GetFiles(dir, "*.log").OrderBy(Path.GetFileName, StringComparer.Ordinal).LastOrDefault();
    }

    public string LogText(Machine m)
    {
        if (LatestLog(m) is not { } path) return "";
        var text = MachineRun.Tail(path, 200);
        if (RunOf(m) is { } r && r.Held is { Length: > 0 } held) text += (text.EndsWith('\n') ? "" : "\n") + held;
        return text;
    }

    // Releases

    public async Task CheckForUpdateAsync()
    {
        Prefs.LastReleaseCheck = DateTimeOffset.Now;
        SavePrefs();
        try
        {
            Latest = await Releases.LatestAsync();
            ReleaseError = null;
        }
        catch (Exception e)
        {
            ReleaseError = e is ReleaseException ? e.Message : $"GitHub could not be reached: {e.Message}";
        }
        Raise();
    }

    /// Machines older than the newest release.
    public List<Machine> OutOfDate =>
        Latest is { } r ? Machines.Where(m => (m.Record.Version ?? KosmosVersion.Of("0")) < r.Version).ToList() : [];

    /// The notice: a newer release than some machine has, and not skipped.
    public Release? UpdateNotice =>
        Latest is { } r && OutOfDate.Count > 0 && Prefs.SkippedVersion != r.Version.ToString() ? r : null;

    public void Skip(Release r)
    {
        Prefs.SkippedVersion = r.Version.ToString();
        SavePrefs();
        Raise();
    }

    // Downloads

    public void NewMachine(string name)
    {
        if (Latest is not { Kernel: { } k, Home: { } h } r)
        {
            Say(ReleaseError ?? "The newest release is not known yet.");
            return;
        }
        Begin(new Transfer { Release = r, Files = [k.Name, h.Name], NewMachine = name }, [k, h]);
    }

    public void Update(Release r)
    {
        if (r.Kernel is not { } k) { Say("The release has no kernel."); return; }
        var ids = OutOfDate.Where(m => !IsRunning(m)).Select(m => m.Id).ToList();
        Begin(new Transfer { Release = r, Files = [k.Name], UpdateIds = ids }, [k]);
    }

    void Begin(Transfer t, List<ReleaseAsset> assets)
    {
        if (Store is not { } store) return;
        Transfer = t;
        var f = new Fetch(t.Release, store.Places.Cache);
        fetch = f;
        f.Progress = p => ui.BeginInvoke(() =>
        {
            if (Transfer != t) return;
            t.Progress = p;
            // Index 0 is SHA256SUMS; a file is checked once the next one
            // has begun.
            for (var i = 0; i < t.Files.Count; i++)
                if (i + 1 < p.FileIndex) t.Checked.Add(t.Files[i]);
            Changed?.Invoke();
        });
        TransferStarted?.Invoke();
        Raise();
        _ = RunTransfer(t, f, assets, store);
    }

    async Task RunTransfer(Transfer t, Fetch f, List<ReleaseAsset> assets, Store store)
    {
        try
        {
            var files = await f.RunAsync(assets);
            t.Checked.UnionWith(files.Keys);
            await Finish(t, files, store);
            Transfer = null;
        }
        catch (DownloadException e) when (e.Failure == DownloadFailure.Paused)
        {
            t.Paused = true;
        }
        catch (DownloadException e) when (e.Failure == DownloadFailure.Cancelled)
        {
            Transfer = null;
        }
        catch (Exception e)
        {
            t.Failure = e.Message;
        }
        Reload();
    }

    async Task Finish(Transfer t, Dictionary<string, string> files, Store store)
    {
        var r = t.Release;
        if (t.NewMachine is { } name)
        {
            if (r.Kernel is not { } k || r.Home is not { } h) return;
            var s = new MachineSettings(name);
            s.Processors = Math.Min(s.Processors, Host.Cores);
            t.Unpacking = 0;
            Raise();
            var m = await Task.Run(() => store.Create(s, r.Version, files[k.Name], files[h.Name],
                                                      p => ui.BeginInvoke(() => { t.Unpacking = p; Changed?.Invoke(); })));
            Selection = m.Id;
        }
        else
        {
            if (r.Kernel is not { } k) return;
            foreach (var m in Machines.Where(m => t.UpdateIds.Contains(m.Id) && !IsRunning(m)).ToList())
                store.Update(m, files[k.Name], r.Version);
            Say($"Updated to {r.Version}. Your files on /Home are as they were.");
        }
    }

    public void PauseOrResume()
    {
        if (Transfer is not { } t) return;
        if (t.Paused || t.Failure is not null)
        {
            var assets = t.Files.Select(n => t.Release.Assets.First(a => a.Name == n)).ToList();
            Begin(new Transfer
            {
                Release = t.Release, Files = t.Files, NewMachine = t.NewMachine, UpdateIds = t.UpdateIds,
                Checked = t.Checked,
            }, assets);
        }
        else
        {
            fetch?.Pause();
        }
    }

    public void CancelTransfer()
    {
        if (Transfer is { } t && (t.Paused || t.Failure is not null))
        {
            Transfer = null;
            Raise();
        }
        else
        {
            fetch?.Cancel();
        }
    }

    public void StopEverything()
    {
        foreach (var r in runs.Values.Where(r => r.IsRunning)) r.Stop();
    }

    public bool AnyRunning => runs.Values.Any(r => r.IsRunning);
}
