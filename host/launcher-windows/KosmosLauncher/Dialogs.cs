// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// The launcher's other windows: a new machine, a machine's settings, a new
// version, a download in progress, how to install QEMU, renaming, and
// About - the Mac's Sheets.swift as Windows dialogs, in the order and
// words of docs/hostlauncher.html.

using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;

namespace Kosmos.Launcher.Windows;

static class Dialogs
{
    static readonly Thickness Pad = new(24, 20, 24, 20);

    // A new machine

    public static void NewMachine(Window owner, LauncherModel model)
    {
        var name = new TextBox { Text = model.Machines.Count == 0 ? "Everyday" : "Machine" };
        var about = Ui.Text("", "Dim");
        var tryAgain = Ui.Button("Try again", () => _ = model.CheckForUpdateAsync());
        tryAgain.HorizontalAlignment = HorizontalAlignment.Left;
        Button make = null!;
        void Fill()
        {
            if (model.Latest is { } r)
            {
                about.Text = $"It gets Kosmos {r.Version}: a download of {Ui.Size(r.NewMachineBytes)}, unless it is already here, "
                             + "checked against the sums the release was published with. Its disk is made from the release's "
                             + "/Home, with nothing of anybody's own on it.";
                tryAgain.Visibility = Visibility.Collapsed;
            }
            else
            {
                about.Text = model.ReleaseError ?? "Asking GitHub for the newest release…";
                tryAgain.Visibility = Visibility.Visible;
            }
            make.IsEnabled = model.Latest is not null;
        }
        Window w = null!;
        make = Ui.Button("Make machine", () =>
        {
            var n = name.Text.Trim();
            w.Close();
            model.NewMachine(n.Length == 0 ? "Machine" : n);
        }, primary: true);
        make.IsDefault = true;
        var cancel = Ui.Button("Cancel", () => w.Close());
        cancel.IsCancel = true;
        var content = Ui.Down(10, Ui.Text("New machine", size: 18, bold: true), Ui.FormRow("Name", name, labelWidth: 70),
                              about, tryAgain);
        content.Margin = Pad;
        w = Ui.Dialog(owner, "New machine", 480, content, Ui.Buttons(cancel, make));
        Fill();
        model.Changed += Fill;
        w.Closed += (_, _) => model.Changed -= Fill;
        name.SelectAll();
        name.Focus();
        w.ShowDialog();
    }

    // A machine's settings

    public static void Settings(Window owner, LauncherModel model, Machine m)
    {
        var s = m.Record.Settings.Copy();
        var host = model.Host;
        var running = model.IsRunning(m);
        Window w = null!;

        // Machine
        var name = new TextBox { Text = s.Name, IsEnabled = !running };
        var memory = new Slider { Minimum = 1, Maximum = Math.Max(Math.Max(1, host.MemoryGB), s.MemoryGB), Value = s.MemoryGB,
                                  IsSnapToTickEnabled = true, TickFrequency = 1, Width = 260 };
        var memoryLabel = Ui.Text("");
        var memoryWarning = Ui.Text("", "Warn", 12);
        var cpus = new Slider { Minimum = 1, Maximum = Math.Max(Math.Max(1, host.Cores), s.Processors), Value = s.Processors,
                                IsSnapToTickEnabled = true, TickFrequency = 1, Width = 260 };
        var cpusLabel = Ui.Text("");
        var startAt = Choice(["The desktop", "The prompt"], s.StartAt == StartAt.Desktop ? 0 : 1);

        // Screen
        var ownSize = new CheckBox { Content = "Kosmos chooses the screen size", IsChecked = s.Screen is null };
        var width = new TextBox { Text = $"{s.Screen?.Width ?? 1920}", Width = 70 };
        var height = new TextBox { Text = $"{s.Screen?.Height ?? 1080}", Width = 70 };
        var common = Choice(["Common sizes", .. ScreenSize.Common.Select(c => $"{c.Width} × {c.Height}")], 0);
        common.Margin = new Thickness(10, 0, 0, 0);
        common.SelectionChanged += (_, _) =>
        {
            if (common.SelectedIndex <= 0) return;
            var c = ScreenSize.Common[common.SelectedIndex - 1];
            width.Text = $"{c.Width}"; height.Text = $"{c.Height}";
            common.SelectedIndex = 0;
        };
        var sizeRow = Ui.Across(width, Ui.Text("  ×  "), height, common);
        var window = new CheckBox { Content = "Open a window", IsChecked = s.Window };
        var scale = new CheckBox { Content = "Scale to fit the window", IsChecked = s.ScaleToFit };
        var full = new CheckBox { Content = "Full screen", IsChecked = s.FullScreen };
        var display = Choice(["ramfb", "virtio-gpu"], s.Display == Display.Ramfb ? 0 : 1);
        var noWindow = Ui.Text("Without a window only the console runs, in the log beside the machine. There is no sound.", "Dim");

        // Devices
        var sound = new CheckBox { Content = "Sound", IsChecked = s.Sound };
        var network = new CheckBox { Content = "Network", IsChecked = s.Network };
        var vncOn = new CheckBox { Content = "VNC, Kosmos's screen, on port", IsChecked = s.VncPort is not null };
        var vncPort = new TextBox { Text = $"{s.VncPort ?? 5901}", Width = 70 };
        var sshOn = new CheckBox { Content = "SSH, Kosmos's command line, on port", IsChecked = s.SshPort is not null };
        var sshPort = new TextBox { Text = $"{s.SshPort ?? 2222}", Width = 70 };

        // Advanced
        var accel = Choice(["Automatic", "Emulation always"], s.Accelerator == Accelerator.Automatic ? 0 : 1);
        var release = new CheckBox { Content = "A release's menus (Sandboxes, Linux and Automations left out)", IsChecked = s.Release };

        var problems = Ui.Text("", "Bad");
        Button save = null!;

        MachineSettings Edited()
        {
            var e = s.Copy();
            e.Name = name.Text.Trim();
            e.MemoryGB = (int)memory.Value;
            e.Processors = (int)cpus.Value;
            e.StartAt = startAt.SelectedIndex == 0 ? StartAt.Desktop : StartAt.Prompt;
            e.Screen = ownSize.IsChecked == true ? null
                : new ScreenSize(int.TryParse(width.Text, out var wd) ? wd : 0, int.TryParse(height.Text, out var ht) ? ht : 0);
            e.Window = window.IsChecked == true;
            e.ScaleToFit = scale.IsChecked == true;
            e.FullScreen = full.IsChecked == true;
            e.Display = display.SelectedIndex == 0 ? Display.Ramfb : Display.VirtioGPU;
            e.Sound = sound.IsChecked == true;
            e.Network = network.IsChecked == true;
            e.VncPort = vncOn.IsChecked == true ? (int.TryParse(vncPort.Text, out var v) ? v : 0) : null;
            e.SshPort = sshOn.IsChecked == true ? (int.TryParse(sshPort.Text, out var p) ? p : 0) : null;
            e.Accelerator = accel.SelectedIndex == 0 ? Accelerator.Automatic : Accelerator.Emulation;
            e.Release = release.IsChecked == true;
            return e;
        }

        void Update()
        {
            var e = Edited();
            memoryLabel.Text = $"{e.MemoryGB} GB of {host.MemoryGB} GB on this computer";
            memoryWarning.Text = e.MemoryWarning(host) ?? "";
            memoryWarning.Visibility = memoryWarning.Text.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
            cpusLabel.Text = $"{e.Processors} of {host.Cores}";
            sizeRow.IsEnabled = ownSize.IsChecked != true;
            scale.IsEnabled = full.IsEnabled = display.IsEnabled = e.Window;
            noWindow.Visibility = e.Window ? Visibility.Collapsed : Visibility.Visible;
            sound.IsEnabled = e.Window;
            vncOn.IsEnabled = sshOn.IsEnabled = e.Network;
            vncPort.IsEnabled = e.Network && vncOn.IsChecked == true;
            sshPort.IsEnabled = e.Network && sshOn.IsChecked == true;
            var list = e.Problems();
            var lines = new List<string>();
            if (running) lines.Add("The machine is running: changes apply the next time it starts.");
            lines.AddRange(list);
            problems.Text = string.Join("\n", lines);
            problems.Foreground = Theme.Brush(list.Count > 0 ? "Bad" : "Dim");
            problems.Visibility = lines.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
            save.IsEnabled = list.Count == 0;
        }

        StackPanel Page(params UIElement[] rows)
        {
            var p = new StackPanel { Margin = new Thickness(24, 14, 24, 10) };
            foreach (var r in rows) p.Children.Add(r);
            return p;
        }

        var tabs = new TabControl();
        tabs.Items.Add(new TabItem
        {
            Header = "Machine",
            Content = Page(
                Ui.FormRow("Name", name),
                Ui.FormRow("Memory", Ui.Down(2, Ui.Across(memory, Pad8(memoryLabel)), memoryWarning)),
                Ui.FormRow("Processors", Ui.Across(cpus, Pad8(cpusLabel))),
                Ui.FormRow("Start at", startAt)),
        });
        tabs.Items.Add(new TabItem
        {
            Header = "Screen",
            Content = Page(
                Ui.FormRow("Screen size", Ui.Down(6, ownSize, sizeRow), "Any size from 640 × 480 to 7680 × 4320"),
                Ui.FormRow("Window", Ui.Down(6, window, scale, full, noWindow)),
                Ui.FormRow("Display", display, "ramfb is what a release uses; virtio-gpu gives Kosmos a pointer of its own.")),
        });
        var diskNow = string.Join(", ", new[]
        {
            m.DiskBytes is { } d ? Ui.Size(d) : null,
            m.DiskBytesUsedHere is { } u ? $"{Ui.Size(u)} on this PC" : null,
        }.Where(x => x is not null));
        tabs.Items.Add(new TabItem
        {
            Header = "Disk",
            Content = Page(Ui.FormRow("Disk", Ui.Text(diskNow.Length > 0 ? diskNow : "?"),
                "Making the disk larger needs Kosmos to grow its filesystem, which it cannot do yet. "
                + "A machine's disk is the size its release made it.")),
        });
        tabs.Items.Add(new TabItem
        {
            Header = "Devices",
            Content = Page(
                Ui.FormRow("Devices", Ui.Across(sound, network)),
                Ui.FormRow("From this computer", Ui.Down(6, Ui.Across(vncOn, vncPort), Ui.Across(sshOn, sshPort)),
                           "On this PC only. Turn the server on in Kosmos's Servers.")),
        });
        tabs.Items.Add(new TabItem
        {
            Header = "Advanced",
            Content = Page(
                Ui.FormRow("Runs on", accel, AcceleratorNote(host)),
                Ui.FormRow("Menus", release)),
        });

        foreach (var c in new Control[] { name, width, height, vncPort, sshPort })
            if (c is TextBox t) t.TextChanged += (_, _) => Update();
        foreach (var c in new[] { ownSize, window, scale, full, sound, network, vncOn, sshOn, release })
        {
            c.Checked += (_, _) => Update();
            c.Unchecked += (_, _) => Update();
        }
        memory.ValueChanged += (_, _) => Update();
        cpus.ValueChanged += (_, _) => Update();
        foreach (var c in new[] { startAt, display, accel }) c.SelectionChanged += (_, _) => Update();

        save = Ui.Button("Save", () => { model.SaveSettings(m, Edited()); w.Close(); }, primary: true);
        save.IsDefault = true;
        var cancel = Ui.Button("Cancel", () => w.Close());
        cancel.IsCancel = true;
        problems.Margin = new Thickness(24, 0, 24, 10);
        var content = new DockPanel();
        DockPanel.SetDock(problems, Dock.Bottom);
        content.Children.Add(problems);
        content.Children.Add(tabs);
        w = Ui.Dialog(owner, $"{m.Name} - Settings", 660, content, Ui.Buttons(cancel, save));
        Update();
        w.ShowDialog();
    }

    static UIElement Pad8(TextBlock t)
    {
        t.Margin = new Thickness(10, 0, 0, 0);
        t.VerticalAlignment = VerticalAlignment.Center;
        return t;
    }

    static ComboBox Choice(string[] items, int selected)
    {
        var c = new ComboBox { MinWidth = 160, HorizontalAlignment = HorizontalAlignment.Left };
        foreach (var i in items) c.Items.Add(i);
        c.SelectedIndex = selected;
        return c;
    }

    /// What Automatic means on this PC, in a sentence or two.
    static string AcceleratorNote(HostInfo host)
    {
        if (host.ForeignProcessor)
            return "This PC's processor is not an x86-64, so QEMU emulates one: slower than the machine, and fast enough to use.";
        return host.Hypervisor switch
        {
            HypervisorPlatform.Available =>
                "Automatic uses Windows Hypervisor Platform (WHPX), and QEMU emulates instead when WHPX will not start. "
                + "Kosmos has not been tried under WHPX yet.",
            HypervisorPlatform.NotRunning =>
                "Windows Hypervisor Platform is turned on and starts after a restart; until then Kosmos runs emulated.",
            _ => "Windows Hypervisor Platform is off, so Kosmos runs emulated: slower, and fast enough to use. To turn it on: "
                 + Whpx.HowToTurnOn,
        };
    }

    // A new version

    public static void Update(Window owner, LauncherModel model, Release release)
    {
        Window w = null!;
        var outOf = model.OutOfDate;
        var names = outOf.Select(m => $"\u201C{m.Name}\u201D").ToList();
        var who = names.Count switch
        {
            0 => "",
            1 => names[0],
            _ => string.Join(", ", names.Take(names.Count - 1)) + " and " + names[^1],
        };
        var oldest = outOf.Select(m => m.Record.Version).Where(v => v is not null).Min()?.ToString() ?? "?";
        var p = new StackPanel { Margin = Pad };
        p.Children.Add(Ui.Text($"Kosmos {release.Version}", size: 18, bold: true));
        var said = new List<string>();
        if (release.Published is { } d) said.Add($"Published {d.LocalDateTime:d MMMM yyyy}.");
        if (who.Length > 0) said.Add($"You have {oldest} on {who}.");
        p.Children.Add(Ui.Text(string.Join(" ", said), "Dim", margin: new Thickness(0, 4, 0, 10)));

        var items = release.NoteItems;
        if (items.Count > 0 || release.Notes.Length > 0)
        {
            var notes = new StackPanel();
            if (items.Count > 0)
            {
                notes.Children.Add(Ui.Text($"New since {oldest}", bold: true, margin: new Thickness(0, 0, 0, 4)));
                foreach (var i in items) notes.Children.Add(Ui.Text("•  " + i.Replace("`", "").Replace("**", ""), margin: new Thickness(0, 2, 0, 0)));
            }
            else
            {
                notes.Children.Add(Ui.Text(release.Notes));
            }
            var card = Ui.Card(new ScrollViewer { Content = notes, MaxHeight = 180, VerticalScrollBarVisibility = ScrollBarVisibility.Auto });
            card.Padding = new Thickness(14, 10, 14, 10);
            p.Children.Add(card);
        }
        p.Children.Add(Ui.Text(release.HasPackages
            ? "Your files on /Home stay as they are. JetSki, Music, Video and Flight are brought up to date the next time each machine starts."
            : "Your files on /Home stay as they are. The applications installed on /Home - JetSki, Music, Video and Flight - "
              + "were built for the old version and may need reinstalling in Kosmos's Packages once it starts, because this "
              + "release does not publish them for the launcher.", margin: new Thickness(0, 12, 0, 0)));
        p.Children.Add(Ui.Text($"Download: {Ui.Size(release.UpdateBytes)}. The old version is kept until the new one has reached the desktop once.",
                               "Dim", margin: new Thickness(0, 8, 0, 0)));
        if (outOf.Any(model.IsRunning))
            p.Children.Add(Ui.Text("A machine that is running now is updated after it stops: choose Download and update again then.",
                                   "Warn", margin: new Thickness(0, 8, 0, 0)));

        var later = Ui.Button("Later", () => w.Close());
        later.IsCancel = true;
        var skip = Ui.Button("Skip this version", () => { model.Skip(release); w.Close(); });
        var go = Ui.Button("Download and update", () => { w.Close(); model.Update(release); }, primary: true);
        go.IsDefault = true;
        go.IsEnabled = outOf.Count > 0 && !outOf.All(model.IsRunning);
        w = Ui.Dialog(owner, "A new version of Kosmos", 560, p, Ui.Buttons(later, skip, go));
        w.ShowDialog();
    }

    // Downloading

    public static Window Transfer(Window owner, LauncherModel model)
    {
        var p = new StackPanel { Margin = Pad };
        var title = Ui.Text("", size: 16, bold: true, margin: new Thickness(0, 0, 0, 8));
        var files = new StackPanel();
        var unpack = new StackPanel { Margin = new Thickness(0, 10, 0, 0) };
        var unpackBar = new ProgressBar { Maximum = 1, Margin = new Thickness(0, 6, 0, 0) };
        unpack.Children.Add(Ui.Text("Making the disk"));
        unpack.Children.Add(unpackBar);
        var failure = Ui.Text("", "Bad", margin: new Thickness(0, 10, 0, 0));
        var warn = new Border
        {
            Background = Theme.Brush("WarnGround"), CornerRadius = new CornerRadius(8), Padding = new Thickness(12, 8, 12, 8),
            Margin = new Thickness(0, 12, 0, 0),
            Child = Ui.Text("If a file's checksum is wrong it is thrown away and downloaded again, and nothing on your machines is changed.", "Warn"),
        };
        p.Children.Add(title);
        p.Children.Add(files);
        p.Children.Add(unpack);
        p.Children.Add(failure);
        p.Children.Add(warn);

        Window w = null!;
        var pause = Ui.Button("Pause", model.PauseOrResume);
        var cancel = Ui.Button("Cancel", model.CancelTransfer);
        string shape = "";

        void Fill()
        {
            if (model.Transfer is not { } t) { w.Close(); return; }
            title.Text = $"Downloading Kosmos {t.Release.Version}";
            var key = string.Join("|", t.Files);
            if (key != shape)
            {
                shape = key;
                files.Children.Clear();
                foreach (var _ in t.Files) files.Children.Add(new StackPanel());
                files.Children.Add(FileRow("Checksums", "SHA256SUMS, published with the release", null, null));
            }
            for (var i = 0; i < t.Files.Count; i++)
            {
                var name = t.Files[i];
                var label = name.EndsWith(".bin") ? "The system" : name.EndsWith(".img.gz") ? "/Home" : name;
                var size = t.Release.Assets.FirstOrDefault(a => a.Name == name)?.Size ?? 0;
                var current = t.Progress?.File == name ? t.Progress.Current : null;
                var row = (StackPanel)files.Children[i];
                row.Children.Clear();
                if (t.Checked.Contains(name))
                    row.Children.Add(FileRow(label, $"{name} · {Ui.Size(size)}", "checked", null));
                else if (current is { Fraction: { } f })
                    row.Children.Add(FileRow(label, Detail(name, current, t.Paused), $"{(int)(f * 100)}%", f));
                else
                    row.Children.Add(FileRow(label, $"{name} · {Ui.Size(size)}", "waiting", null));
            }
            unpack.Visibility = t.Unpacking is null ? Visibility.Collapsed : Visibility.Visible;
            unpackBar.Value = t.Unpacking ?? 0;
            failure.Text = t.Failure ?? "";
            failure.Visibility = t.Failure is null ? Visibility.Collapsed : Visibility.Visible;
            var stopped = t.Paused || t.Failure is not null;
            pause.Content = stopped ? "Resume" : "Pause";
            pause.Visibility = t.Unpacking is null ? Visibility.Visible : Visibility.Collapsed;
            cancel.Content = stopped ? "Close" : "Cancel";
            cancel.IsEnabled = t.Unpacking is null;
        }

        w = Ui.Dialog(owner, "Downloading Kosmos", 540, p, Ui.Buttons(pause, cancel));
        // The window's own close button cancels, as Cancel does; Fill closes
        // it once the model has no transfer, and that close goes through.
        w.Closing += (_, e) =>
        {
            if (model.Transfer is not null) { e.Cancel = true; model.CancelTransfer(); }
        };
        model.Changed += Fill;
        w.Closed += (_, _) => model.Changed -= Fill;
        Fill();
        return w;
    }

    static Grid FileRow(string label, string detail, string? state, double? fraction)
    {
        var g = new Grid { Margin = new Thickness(0, 8, 0, 8) };
        g.ColumnDefinitions.Add(new ColumnDefinition());
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        g.RowDefinitions.Add(new RowDefinition());
        g.RowDefinitions.Add(new RowDefinition());
        g.RowDefinitions.Add(new RowDefinition());
        g.Children.Add(Ui.Text(label, bold: true));
        if (state is not null)
        {
            var s = Ui.Text(state, state == "checked" ? "Live" : state == "waiting" ? "Dim" : "Ink", bold: state == "checked");
            Grid.SetColumn(s, 1);
            g.Children.Add(s);
        }
        if (fraction is { } f)
        {
            var bar = new ProgressBar { Maximum = 1, Value = f, Margin = new Thickness(0, 6, 0, 2) };
            Grid.SetRow(bar, 1);
            Grid.SetColumnSpan(bar, 2);
            g.Children.Add(bar);
        }
        var d = Ui.Text(detail, "Dim", 12);
        Grid.SetRow(d, 2);
        Grid.SetColumnSpan(d, 2);
        g.Children.Add(d);
        return g;
    }

    static string Detail(string name, DownloadProgress c, bool paused)
    {
        var parts = new List<string> { name, $"{Ui.Size(c.Received)} of {Ui.Size(c.Total ?? 0)}" };
        if (paused) parts.Add("paused");
        else
        {
            if (c.BytesPerSecond > 0) parts.Add($"{Ui.Size((long)c.BytesPerSecond)}/s");
            if (c.SecondsLeft is { } left)
                parts.Add(left < 2 ? "a moment left" : left < 60 ? $"about {(int)left} seconds left" : $"about {(int)(left / 60) + 1} minutes left");
        }
        return string.Join(" · ", parts);
    }

    // QEMU

    public static void QemuHelp(Window owner, LauncherModel model)
    {
        Window w = null!;
        var holder = new ContentControl { Margin = Pad, Content = QemuStatus.Panel(model) };
        var key = model.Qemu.ToString();
        void Fill()
        {
            if (model.Qemu is QemuSearch.Found) { w.Close(); return; }
            if (model.Qemu.ToString() == key) return;
            key = model.Qemu.ToString();
            holder.Content = QemuStatus.Panel(model);
        }
        var done = Ui.Button("Done", () => w.Close(), primary: true);
        done.IsDefault = true;
        done.IsCancel = true;
        w = Ui.Dialog(owner, "Installing QEMU", 600, holder, Ui.Buttons(done));
        model.Changed += Fill;
        w.Closed += (_, _) => model.Changed -= Fill;
        w.ShowDialog();
    }

    // Renaming

    public static void Rename(Window owner, LauncherModel model, Machine m)
    {
        Window w = null!;
        var name = new TextBox { Text = m.Name };
        var ok = Ui.Button("Rename", () =>
        {
            var n = name.Text.Trim();
            if (n.Length == 0) return;
            var s = m.Record.Settings.Copy();
            s.Name = n;
            w.Close();
            model.SaveSettings(m, s);
        }, primary: true);
        ok.IsDefault = true;
        var cancel = Ui.Button("Cancel", () => w.Close());
        cancel.IsCancel = true;
        var content = Ui.Down(10, Ui.Text("Rename the machine", size: 16, bold: true), name);
        content.Margin = Pad;
        w = Ui.Dialog(owner, "Rename", 420, content, Ui.Buttons(cancel, ok));
        name.SelectAll();
        name.Focus();
        w.ShowDialog();
    }

    // About

    public static void About(Window owner)
    {
        Window w = null!;
        var mark = Ui.Mark(56, 56, 13);
        mark.HorizontalAlignment = HorizontalAlignment.Left;
        var content = Ui.Down(8,
            mark,
            Ui.Text(Launcher.Name, size: 18, bold: true),
            Ui.Text($"Version {Launcher.Version}", "Dim"),
            Ui.Text("Downloads Kosmos, tells you when there is a new version, and starts it under QEMU."),
            Ui.Text("Kosmos and this launcher are MIT. QEMU is GPLv2 and is not part of this application: "
                    + "it is the copy installed on this PC.", "Dim", 12),
            Ui.Text("Kosmos. Copyright (c) 2026 Diego Cibils.", "Dim", 12));
        content.Margin = Pad;
        var ok = Ui.Button("OK", () => w.Close(), primary: true);
        ok.IsDefault = true;
        ok.IsCancel = true;
        w = Ui.Dialog(owner, $"About {Launcher.Name}", 420, content, Ui.Buttons(ok));
        w.ShowDialog();
    }
}

/// Whether QEMU is here, and how to get it when it is not: the winget line
/// to copy, the installers' page, and Check again.
static class QemuStatus
{
    public static FrameworkElement Panel(LauncherModel model)
    {
        switch (model.Qemu)
        {
            case QemuSearch.Found f:
                return Ui.Text($"QEMU {f.Install.Version} is installed ({f.Install.Path}).", "Dim");
            case QemuSearch.TooOld o:
                return Needed(model, $"QEMU {o.Install.Version} is too old",
                              $"Kosmos Launcher needs QEMU {QemuLocator.Minimum} or newer. In Terminal:",
                              QemuLocator.WingetUpgrade);
            default:
                return Needed(model, "QEMU is not installed",
                              "Kosmos runs in QEMU, which is not part of this application. Install it with winget, in Terminal:",
                              QemuLocator.WingetInstall);
        }
    }

    static FrameworkElement Needed(LauncherModel model, string title, string detail, string line)
    {
        var p = new StackPanel();
        p.Children.Add(Ui.Text(title, bold: true, size: 14));
        p.Children.Add(Ui.Text(detail, margin: new Thickness(0, 6, 0, 8)));
        var row = new DockPanel();
        var copy = Ui.Button("Copy", () => { try { Clipboard.SetText(line); } catch { } });
        DockPanel.SetDock(copy, Dock.Right);
        row.Children.Add(copy);
        row.Children.Add(new TextBox
        {
            Text = line, IsReadOnly = true, FontFamily = (FontFamily)Application.Current.Resources["MonoFont"],
            Margin = new Thickness(0, 0, 8, 0),
        });
        p.Children.Add(row);
        p.Children.Add(Ui.Text("Or download the newest qemu-w64-setup file from the QEMU for Windows page and run it:",
                               margin: new Thickness(0, 10, 0, 4)));
        p.Children.Add(Ui.Link(QemuLocator.InstallersPage, () => LauncherModel.OpenWeb(QemuLocator.InstallersPage)));
        p.Children.Add(Ui.Text("Either way it goes into C:\\Program Files\\qemu, where the launcher looks first.", "Dim", 12,
                               margin: new Thickness(0, 8, 0, 0)));
        var again = Ui.Button("Check again", model.FindQemu);
        again.HorizontalAlignment = HorizontalAlignment.Right;
        again.Margin = new Thickness(0, 10, 0, 0);
        p.Children.Add(again);
        return Ui.Card(new Border { Padding = new Thickness(0, 10, 0, 10), Child = p });
    }
}
