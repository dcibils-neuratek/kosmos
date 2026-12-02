// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// The window, as docs/hostlauncher.html draws it in the Windows look: the
// machines down the side, the chosen one beside them with its picture, its
// settings, Start and Stop, and its log underneath. The title bar and its
// caption buttons are Windows's own.
//
// The model says Changed every second (for "running for N minutes" and the
// log), so nothing a person can click is rebuilt on every Changed - only
// when what it shows has changed - or a click could land on a button that
// had just been replaced.

using System.ComponentModel;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;

namespace Kosmos.Launcher.Windows;

public sealed class MainWindow : Window
{
    readonly LauncherModel model = new();
    readonly ContentControl body = new();
    readonly Button newMachine;

    // The split view.
    readonly Grid split = new();
    readonly ListBox list = new();
    readonly ContentControl detail = new();
    string listKey = "";
    bool filling;

    // The chosen machine.
    readonly Grid machineView = new() { Margin = new Thickness(22, 18, 22, 14) };
    readonly ContentControl qemuBar = new();
    readonly ContentControl updateBar = new();
    readonly ContentControl picture = new();
    readonly TextBlock nameText = Ui.Text("", size: 17, bold: true);
    readonly TextBlock statusText = Ui.Text("", "Dim");
    readonly Button settingsButton, startButton;
    readonly ContentControl goBack = new();
    readonly TextBlock memoryText = Ui.Text(""), processorsText = Ui.Text(""), screenText = Ui.Text(""),
                       diskText = Ui.Text(""), runsOnText = Ui.Text("");
    readonly TextBox log = new()
    {
        IsReadOnly = true, TextWrapping = TextWrapping.NoWrap, BorderThickness = new Thickness(0),
        Padding = new Thickness(10, 8, 10, 8), FontSize = 11.5,
        VerticalScrollBarVisibility = ScrollBarVisibility.Auto, HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
    };
    readonly ContentControl empty = new();
    string pictureKey = "", qemuKey = "", updateKey = "", goBackKey = "", emptyKey = "", firstRunKey = "";
    readonly ContentControl firstRun = new();

    Window? transferWindow;
    bool closeWhenStopped;

    public MainWindow()
    {
        Title = Launcher.Name;
        Width = 980; Height = 720; MinWidth = 840; MinHeight = 620;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        Style = (Style)Application.Current.Resources["LauncherWindow"];
        Theme.Follow(this);

        newMachine = Ui.Button("+ New machine", () => NewMachine());
        settingsButton = Ui.Button("Settings", () => { if (model.Selected is { } m) EditSettings(m); });
        startButton = Ui.Button("Start", StartOrStop, primary: true);

        var tools = new DockPanel { LastChildFill = false };
        tools.Children.Add(newMachine);
        var right = Ui.Across(Ui.Button("Check for updates", () => _ = CheckNow()), Ui.Button("About", About));
        ((FrameworkElement)right.Children[1]).Margin = new Thickness(8, 0, 0, 0);
        DockPanel.SetDock(right, Dock.Right);
        tools.Children.Add(right);
        var toolbar = new Border
        {
            Padding = new Thickness(14, 8, 14, 8), BorderBrush = Theme.Brush("Line"),
            BorderThickness = new Thickness(0, 0, 0, 1), Child = tools,
        };

        var root = new DockPanel();
        DockPanel.SetDock(toolbar, Dock.Top);
        root.Children.Add(toolbar);
        root.Children.Add(body);
        Content = root;

        BuildSplit();
        BuildMachineView();

        model.Changed += Refresh;
        model.Message += text => MessageBox.Show(this, text, Launcher.Name);
        model.TransferStarted += ShowTransfer;
        Closing += OnClosing;
        Refresh();
    }

    // Layout

    void BuildSplit()
    {
        split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(240) });
        split.ColumnDefinitions.Add(new ColumnDefinition());
        var side = new DockPanel();
        var heading = Ui.Text("Machines", "Dim", 12, bold: true, new Thickness(10, 10, 10, 4));
        DockPanel.SetDock(heading, Dock.Top);
        side.Children.Add(heading);
        list.Margin = new Thickness(8, 0, 8, 8);
        list.SelectionChanged += (_, _) =>
        {
            if (filling) return;
            model.Selection = (list.SelectedItem as ListBoxItem)?.Tag as string;
            Refresh();
        };
        side.Children.Add(list);
        var sideBorder = new Border
        {
            Background = Theme.Brush("Side"), BorderBrush = Theme.Brush("Line"),
            BorderThickness = new Thickness(0, 0, 1, 0), Child = side,
        };
        split.Children.Add(sideBorder);
        Grid.SetColumn(detail, 1);
        split.Children.Add(detail);
    }

    void BuildMachineView()
    {
        var g = machineView;
        for (var i = 0; i < 7; i++)
            g.RowDefinitions.Add(new RowDefinition { Height = i == 5 ? new GridLength(1, GridUnitType.Star) : GridLength.Auto });

        void Put(UIElement e, int row, Thickness margin)
        {
            if (e is FrameworkElement f) f.Margin = margin;
            Grid.SetRow(e, row);
            g.Children.Add(e);
        }

        Put(qemuBar, 0, new Thickness(0));
        Put(updateBar, 1, new Thickness(0));

        var head = new Grid();
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        head.ColumnDefinitions.Add(new ColumnDefinition());
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        head.Children.Add(picture);
        var names = Ui.Down(2, nameText, statusText);
        names.VerticalAlignment = VerticalAlignment.Center;
        names.Margin = new Thickness(14, 0, 14, 0);
        Grid.SetColumn(names, 1);
        head.Children.Add(names);
        var acts = Ui.Buttons(settingsButton, startButton);
        acts.VerticalAlignment = VerticalAlignment.Center;
        Grid.SetColumn(acts, 2);
        head.Children.Add(acts);
        Put(head, 2, new Thickness(0, 0, 0, 12));

        Put(goBack, 3, new Thickness(0));

        var rows = new StackPanel();
        rows.Children.Add(Ui.InfoRow("Memory", memoryText));
        rows.Children.Add(Ui.InfoRow("Processors", processorsText));
        rows.Children.Add(Ui.InfoRow("Screen", screenText));
        rows.Children.Add(Ui.InfoRow("Disk", diskText));
        rows.Children.Add(Ui.InfoRow("Runs on", runsOnText, last: true));
        Put(Ui.Card(rows), 4, new Thickness(0, 0, 0, 12));

        log.FontFamily = (FontFamily)Application.Current.Resources["MonoFont"];
        log.Background = Theme.Brush("LogGround");
        log.Foreground = Theme.Brush("LogInk");
        log.CaretBrush = Theme.Brush("LogInk");
        var logFrame = new Border { CornerRadius = new CornerRadius(8), Background = Theme.Brush("LogGround"), Child = log,
                                    MinHeight = 90, ClipToBounds = true };
        Put(logFrame, 5, new Thickness(0));

        var links = Ui.Across(
            Ui.Text("Log", "Dim"), Ui.Text("  ·  ", "Dim"),
            Ui.Link("Open the log folder", () => { if (model.Selected is { } m) model.OpenLogFolder(m); }),
            Ui.Text("  ·  ", "Dim"),
            Ui.Link("Copy the command line", () => { if (model.Selected is { } m) model.CopyCommandLine(m); }));
        Put(links, 6, new Thickness(0, 8, 0, 0));
    }

    // Refresh

    void Refresh()
    {
        if (closeWhenStopped && !model.AnyRunning) { closeWhenStopped = false; Close(); return; }
        newMachine.Visibility = model.MachinesFolder is null ? Visibility.Collapsed : Visibility.Visible;
        if (model.MachinesFolder is null)
        {
            RefreshFirstRun();
            if (body.Content != firstRun) body.Content = firstRun;
            return;
        }
        if (body.Content != split) body.Content = split;
        RefreshList();
        if (model.Selected is { } m)
        {
            if (detail.Content != machineView) detail.Content = machineView;
            RefreshMachine(m);
        }
        else
        {
            RefreshEmpty();
            if (detail.Content != empty) detail.Content = empty;
        }
    }

    void RefreshList()
    {
        var key = string.Join("|", model.Machines.Select(m =>
            $"{m.Id}/{m.Name}/{m.Record.Version}/{model.IsRunning(m)}")) + $"#{model.PictureStamp}";
        if (key == listKey)
        {
            // The selection the model chose (a new machine, a rename).
            if ((list.SelectedItem as ListBoxItem)?.Tag as string != model.Selection)
            {
                filling = true;
                list.SelectedItem = list.Items.OfType<ListBoxItem>().FirstOrDefault(i => i.Tag as string == model.Selection);
                filling = false;
            }
            return;
        }
        listKey = key;
        filling = true;
        list.Items.Clear();
        foreach (var m in model.Machines)
        {
            var running = model.IsRunning(m);
            var row = new Grid();
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.ColumnDefinitions.Add(new ColumnDefinition());
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.Children.Add(Ui.Picture(m, 48, 4));
            var words = Ui.Down(1, Ui.Text(m.Name, bold: true),
                                Ui.Text($"{m.Record.Version?.ToString() ?? "?"} · {(running ? "running" : "stopped")}", "Dim", 11.5));
            ((TextBlock)words.Children[0]).TextTrimming = TextTrimming.CharacterEllipsis;
            ((TextBlock)words.Children[0]).TextWrapping = TextWrapping.NoWrap;
            words.Margin = new Thickness(9, 0, 6, 0);
            words.VerticalAlignment = VerticalAlignment.Center;
            Grid.SetColumn(words, 1);
            row.Children.Add(words);
            var dot = new Border
            {
                Width = 8, Height = 8, CornerRadius = new CornerRadius(4), VerticalAlignment = VerticalAlignment.Center,
                Background = Theme.Brush(running ? "Live" : "Idle"),
            };
            Grid.SetColumn(dot, 2);
            row.Children.Add(dot);
            var item = new ListBoxItem { Content = row, Tag = m.Id, ContextMenu = MenuFor(m) };
            list.Items.Add(item);
            if (m.Id == model.Selection) list.SelectedItem = item;
        }
        filling = false;
    }

    ContextMenu MenuFor(Machine m)
    {
        var running = model.IsRunning(m);
        var menu = new ContextMenu();
        MenuItem Item(string header, Action a, bool enabled = true)
        {
            var i = new MenuItem { Header = header, IsEnabled = enabled };
            i.Click += (_, _) => a();
            return i;
        }
        menu.Items.Add(Item(running ? "Stop" : "Start", () => { if (running) model.Stop(m); else Start(m); },
                            running || model.CanStart(m)));
        menu.Items.Add(Item("Settings…", () => EditSettings(m)));
        menu.Items.Add(new Separator());
        menu.Items.Add(Item("Rename…", () => Rename(m), !running));
        menu.Items.Add(Item("Duplicate", () => model.Duplicate(m), !running));
        menu.Items.Add(Item("Show in File Explorer", () => model.ShowInExplorer(m)));
        menu.Items.Add(new Separator());
        menu.Items.Add(Item("Move to Recycle Bin…", () => Trash(m), !running));
        return menu;
    }

    void RefreshMachine(Machine m)
    {
        var s = m.Record.Settings;
        var state = model.StateOf(m);
        var run = model.RunOf(m);

        var qk = model.Qemu.ToString();
        if (qk != qemuKey)
        {
            qemuKey = qk;
            qemuBar.Content = model.Qemu is QemuSearch.Found ? null : Ui.Notice("WarnGround", "WarnLine", QemuLine());
            if (qemuBar.Content is FrameworkElement f) f.Margin = new Thickness(0, 0, 0, 12);
        }

        var notice = model.UpdateNotice;
        var uk = notice?.Tag ?? "";
        if (uk != updateKey)
        {
            updateKey = uk;
            if (notice is null) updateBar.Content = null;
            else
            {
                var line = new DockPanel();
                var see = Ui.Button("See what's new", () => ShowUpdate(notice), primary: true);
                DockPanel.SetDock(see, Dock.Right);
                line.Children.Add(see);
                var t = Ui.Text($"Kosmos {notice.Version} is out.  ", bold: true);
                t.VerticalAlignment = VerticalAlignment.Center;
                var size = Ui.Text(Ui.Size(notice.UpdateBytes), "Dim");
                size.VerticalAlignment = VerticalAlignment.Center;
                line.Children.Add(Ui.Across(t, size));
                updateBar.Content = Ui.Notice("Notice", "NoticeLine", line);
                ((FrameworkElement)updateBar.Content).Margin = new Thickness(0, 0, 0, 12);
            }
        }

        var pk = $"{m.Id}#{model.PictureStamp}";
        if (pk != pictureKey) { pictureKey = pk; picture.Content = Ui.Picture(m, 128, 8); }

        nameText.Text = m.Name;
        statusText.Text = Status(m, state, run);
        switch (state)
        {
            case RunState.Starting or RunState.Running:
                startButton.Content = "Stop"; startButton.IsEnabled = true; break;
            case RunState.Stopping:
                startButton.Content = "Force quit"; startButton.IsEnabled = true; break;
            default:
                startButton.Content = "Start"; startButton.IsEnabled = model.CanStart(m); break;
        }

        var gk = m.CanGoBack ? $"{m.Id}/{m.Record.PreviousVersion}/{model.IsRunning(m)}" : "";
        if (gk != goBackKey)
        {
            goBackKey = gk;
            if (!m.CanGoBack || m.Record.PreviousVersion is not { } prev) goBack.Content = null;
            else
            {
                var line = new DockPanel { Margin = new Thickness(0, 0, 0, 12) };
                var b = Ui.Button($"Go back to {prev}", () => model.GoBack(m));
                b.IsEnabled = !model.IsRunning(m);
                DockPanel.SetDock(b, Dock.Right);
                line.Children.Add(b);
                var t = Ui.Text($"Updated from {prev}. The old version is kept until this one has reached the desktop once.");
                t.VerticalAlignment = VerticalAlignment.Center;
                t.Margin = new Thickness(0, 0, 12, 0);
                line.Children.Add(t);
                goBack.Content = line;
            }
        }

        memoryText.Text = $"{s.MemoryGB} GB";
        processorsText.Text = $"{s.Processors}";
        screenText.Text = !s.Window ? "No window: the console only"
            : (s.Screen is { } sz ? $"{sz.Width} × {sz.Height}" : "Kosmos's own size")
              + (s.FullScreen ? ", full screen" : ", in a window");
        var disk = "/Home";
        if (m.DiskBytes is { } size2) disk += $", {Ui.Size(size2)}";
        if (m.DiskBytesUsedHere is { } here) disk += $", {Ui.Size(here)} on this PC";
        diskText.Text = disk;
        runsOnText.Text = RunsOn(s, run);

        var text = model.LogText(m);
        if (text.Length == 0) text = "Nothing yet: the console appears here once the machine starts.";
        if (log.Text != text)
        {
            var atEnd = log.VerticalOffset + log.ViewportHeight >= log.ExtentHeight - 4 || log.Text.Length == 0;
            log.Text = text;
            if (atEnd) log.ScrollToEnd();
        }
    }

    string Status(Machine m, RunState? state, MachineRun? run)
    {
        var v = $"Kosmos {m.Record.Version?.ToString() ?? "?"}";
        switch (state)
        {
            case RunState.Starting: return $"{v} · starting";
            case RunState.Stopping: return $"{v} · stopping";
            case RunState.Running:
                if (run?.StartedAt is { } at)
                {
                    var minutes = (int)(DateTimeOffset.Now - at).TotalMinutes;
                    return $"{v} · running for " + (minutes < 1 ? "less than a minute" : minutes == 1 ? "1 minute" : $"{minutes} minutes");
                }
                return $"{v} · running";
            default: return $"{v} · stopped";
        }
    }

    string RunsOn(MachineSettings s, MachineRun? run)
    {
        var h = model.Host;
        if (h.ForeignProcessor) return "Emulation (this PC's processor is not an x86-64)";
        if (s.Accelerator == Accelerator.Emulation) return "Emulation (chosen in the settings)";
        if (run is { FellBackToEmulation: true }) return "Emulation (WHPX would not start)";
        return h.Hypervisor switch
        {
            HypervisorPlatform.Available => "Hardware acceleration (WHPX)",
            HypervisorPlatform.NotRunning => "Emulation (Windows Hypervisor Platform starts after a restart)",
            _ => "Emulation (Windows Hypervisor Platform is off)",
        };
    }

    UIElement QemuLine()
    {
        var line = new DockPanel();
        var buttons = Ui.Buttons(Ui.Button("How to install it", ShowQemuHelp), Ui.Button("Check again", model.FindQemu));
        DockPanel.SetDock(buttons, Dock.Right);
        line.Children.Add(buttons);
        var t = Ui.Text(model.Qemu is QemuSearch.TooOld o
            ? $"QEMU {o.Install.Version} is too old to start Kosmos."
            : "QEMU is not installed, so Kosmos cannot start.", "Warn");
        t.VerticalAlignment = VerticalAlignment.Center;
        line.Children.Add(t);
        return line;
    }

    void RefreshEmpty()
    {
        var key = $"{model.Latest?.Tag}/{model.ReleaseError}/{model.Qemu}";
        if (key == emptyKey) return;
        emptyKey = key;
        var p = new StackPanel { HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
                                 MaxWidth = 520 };
        var mark = Ui.Mark(56, 56, 13);
        mark.HorizontalAlignment = HorizontalAlignment.Center;
        p.Children.Add(mark);
        var title = Ui.Text("No machines yet", size: 20, bold: true, margin: new Thickness(0, 14, 0, 6));
        title.TextAlignment = TextAlignment.Center;
        p.Children.Add(title);
        var said = model.Latest is { } r
            ? $"Make one from Kosmos {r.Version}, a download of {Ui.Size(r.NewMachineBytes)}."
            : model.ReleaseError ?? "Asking GitHub for the newest release…";
        var t = Ui.Text(said, "Dim");
        t.TextAlignment = TextAlignment.Center;
        p.Children.Add(t);
        var b = Ui.Button("New machine…", () => NewMachine(), primary: true);
        b.HorizontalAlignment = HorizontalAlignment.Center;
        b.Margin = new Thickness(0, 14, 0, 0);
        p.Children.Add(b);
        if (model.Qemu is not QemuSearch.Found)
        {
            var q = QemuStatus.Panel(model);
            q.Margin = new Thickness(0, 24, 0, 0);
            p.Children.Add(q);
        }
        empty.Content = p;
    }

    void RefreshFirstRun()
    {
        var key = model.Qemu.ToString();
        if (key == firstRunKey) return;
        firstRunKey = key;
        var p = new StackPanel { HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
                                 MaxWidth = 560, Margin = new Thickness(40) };
        var mark = Ui.Mark(72, 72, 16);
        mark.HorizontalAlignment = HorizontalAlignment.Center;
        p.Children.Add(mark);
        var title = Ui.Text($"Welcome to {Launcher.Name}", size: 22, bold: true, margin: new Thickness(0, 16, 0, 8));
        title.TextAlignment = TextAlignment.Center;
        p.Children.Add(title);
        var intro = Ui.Text("It downloads Kosmos, keeps it up to date and starts it under QEMU. "
                            + "Each machine is a folder with its own disk, and each disk is over a gigabyte.", "Dim");
        intro.TextAlignment = TextAlignment.Center;
        p.Children.Add(intro);
        var where = Ui.Down(4, Ui.Text("Machines are kept in", "Dim"), new TextBox
        {
            Text = Places.DefaultMachines, IsReadOnly = true, BorderThickness = new Thickness(0), Padding = new Thickness(0),
            Background = Brushes.Transparent, FontFamily = (FontFamily)Application.Current.Resources["MonoFont"],
        });
        var card = Ui.Card(where, 14);
        card.Padding = new Thickness(14, 10, 14, 10);
        card.Margin = new Thickness(0, 18, 0, 12);
        p.Children.Add(card);
        p.Children.Add(QemuStatus.Panel(model));
        var buttons = Ui.Buttons(
            Ui.Button("Choose another folder…", ChooseFolder),
            Ui.Button("Continue", () => UseFolder(Places.DefaultMachines), primary: true));
        buttons.HorizontalAlignment = HorizontalAlignment.Center;
        buttons.Margin = new Thickness(0, 18, 0, 0);
        p.Children.Add(buttons);
        firstRun.Content = new ScrollViewer { Content = p, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
    }

    // Actions

    void UseFolder(string folder)
    {
        try { model.UseMachinesFolder(folder); }
        catch (Exception e) { MessageBox.Show(this, $"That folder cannot be used: {e.Message}", Launcher.Name); return; }
        if (model.Machines.Count == 0) NewMachine();
    }

    void ChooseFolder()
    {
        var d = new Microsoft.Win32.OpenFolderDialog
        {
            Title = "Keep machines here",
            InitialDirectory = Places.DefaultRoot,
        };
        if (d.ShowDialog(this) == true) UseFolder(d.FolderName);
    }

    void StartOrStop()
    {
        if (model.Selected is not { } m) return;
        switch (model.StateOf(m))
        {
            case RunState.Starting or RunState.Running: model.Stop(m); break;
            case RunState.Stopping: model.ForceQuit(m); break;
            default: Start(m); break;
        }
    }

    void Start(Machine m)
    {
        if (!model.Start(m) && m.Record.Settings.Problems().Count > 0) EditSettings(m);
    }

    async Task CheckNow()
    {
        await model.CheckForUpdateAsync();
        if (model.ReleaseError is { } e) MessageBox.Show(this, e, Launcher.Name);
        else if (model.Latest is { } r && model.OutOfDate.Count == 0)
            MessageBox.Show(this, $"Kosmos {r.Version} is the newest, and every machine has it.", Launcher.Name);
        else if (model.Latest is { } n) ShowUpdate(n);
    }

    void NewMachine() => Dialogs.NewMachine(this, model);
    void EditSettings(Machine m) => Dialogs.Settings(this, model, m);
    void ShowUpdate(Release r) => Dialogs.Update(this, model, r);
    void ShowQemuHelp() => Dialogs.QemuHelp(this, model);
    void Rename(Machine m) => Dialogs.Rename(this, model, m);
    void About() => Dialogs.About(this);

    void Trash(Machine m)
    {
        var answer = MessageBox.Show(this,
            $"Move “{m.Name}” to the Recycle Bin?\n\nIts disk and everything on it go with it. You can restore it from the Recycle Bin.",
            Launcher.Name, MessageBoxButton.OKCancel, MessageBoxImage.Question, MessageBoxResult.Cancel);
        if (answer == MessageBoxResult.OK) model.Trash(m);
    }

    void ShowTransfer()
    {
        if (transferWindow is { IsVisible: true }) return;
        transferWindow = Dialogs.Transfer(this, model);
        Dispatcher.BeginInvoke(() => transferWindow?.ShowDialog());
    }

    void OnClosing(object? sender, CancelEventArgs e)
    {
        if (!model.AnyRunning) return;
        var answer = MessageBox.Show(this, "A machine is running. Stop it and close Kosmos Launcher?", Launcher.Name,
                                     MessageBoxButton.OKCancel, MessageBoxImage.Question, MessageBoxResult.Cancel);
        e.Cancel = true;
        if (answer != MessageBoxResult.OK) return;
        closeWhenStopped = true;
        model.StopEverything();
    }
}
