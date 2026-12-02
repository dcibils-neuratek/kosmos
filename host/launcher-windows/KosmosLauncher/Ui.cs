// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// The few pieces every window here is made of, written in code rather than
// XAML so the compiler checks all of it: text, buttons, a card of rows,
// a form row, the machine's picture, and a dialog window.

using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace Kosmos.Launcher.Windows;

static class Ui
{
    public static TextBlock Text(string text, string brush = "Ink", double size = 13, bool bold = false,
                                 Thickness? margin = null) =>
        new()
        {
            Text = text,
            FontSize = size,
            FontWeight = bold ? FontWeights.SemiBold : FontWeights.Normal,
            Foreground = Theme.Brush(brush),
            Margin = margin ?? new Thickness(0),
            TextWrapping = TextWrapping.Wrap,
        };

    public static Button Button(string label, Action click, bool primary = false)
    {
        var b = new Button { Content = label };
        if (primary) b.Style = (Style)Application.Current.Resources["Primary"];
        b.Click += (_, _) => click();
        return b;
    }

    public static Button Link(string label, Action click)
    {
        var b = new Button { Content = label, Style = (Style)Application.Current.Resources["Link"] };
        b.Click += (_, _) => click();
        return b;
    }

    public static StackPanel Across(params UIElement[] items)
    {
        var p = new StackPanel { Orientation = Orientation.Horizontal };
        foreach (var i in items) p.Children.Add(i);
        return p;
    }

    public static StackPanel Down(double gap, params UIElement[] items)
    {
        var p = new StackPanel();
        foreach (var i in items)
        {
            if (i is FrameworkElement f && p.Children.Count > 0 && f.Margin == default) f.Margin = new Thickness(0, gap, 0, 0);
            p.Children.Add(i);
        }
        return p;
    }

    /// Buttons at the right, with a gap between them.
    public static StackPanel Buttons(params Button[] buttons)
    {
        var p = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
        foreach (var b in buttons)
        {
            if (p.Children.Count > 0) b.Margin = new Thickness(8, 0, 0, 0);
            p.Children.Add(b);
        }
        return p;
    }

    public static Border Card(UIElement child, double padding = 14) => new()
    {
        Background = Theme.Brush("Card"),
        BorderBrush = Theme.Brush("Line"),
        BorderThickness = new Thickness(1),
        CornerRadius = new CornerRadius(8),
        Padding = new Thickness(padding, 4, padding, 4),
        Child = child,
    };

    /// A coloured bar with a line of text and buttons on the right.
    public static Border Notice(string ground, string line, UIElement content) => new()
    {
        Background = Theme.Brush(ground),
        BorderBrush = Theme.Brush(line),
        BorderThickness = new Thickness(1),
        CornerRadius = new CornerRadius(8),
        Padding = new Thickness(12, 8, 12, 8),
        Child = content,
    };

    /// A label and its value, a line under it unless it is the last.
    public static Border InfoRow(string label, TextBlock value, bool last = false, double labelWidth = 150)
    {
        var g = new Grid();
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(labelWidth) });
        g.ColumnDefinitions.Add(new ColumnDefinition());
        g.Children.Add(Text(label, "Dim"));
        Grid.SetColumn(value, 1);
        g.Children.Add(value);
        return new Border
        {
            BorderBrush = Theme.Brush("Line"),
            BorderThickness = new Thickness(0, 0, 0, last ? 0 : 1),
            Padding = new Thickness(0, 8, 0, 8),
            Child = g,
        };
    }

    /// A settings row: the label on the left, the control beside it.
    public static Grid FormRow(string label, UIElement control, string? note = null, double labelWidth = 170)
    {
        var g = new Grid { Margin = new Thickness(0, 6, 0, 6) };
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(labelWidth) });
        g.ColumnDefinitions.Add(new ColumnDefinition());
        var k = Text(label);
        k.VerticalAlignment = VerticalAlignment.Top;
        k.Margin = new Thickness(0, 4, 12, 0);
        g.Children.Add(k);
        UIElement right = control;
        if (note is not null) right = Down(2, control, Text(note, "Dim", 12));
        Grid.SetColumn(right, 1);
        g.Children.Add(right);
        return g;
    }

    /// The picture QEMU last took of a machine's screen, or the K mark.
    public static FrameworkElement Picture(Machine m, double width, double corner = 6)
    {
        var height = width * 9 / 16;
        var bitmap = LoadPicture(m.Screen, (int)(width * 2));
        if (bitmap is not null)
        {
            return new Border
            {
                Width = width, Height = height, CornerRadius = new CornerRadius(corner),
                BorderBrush = new SolidColorBrush(Color.FromArgb(0x26, 0, 0, 0)), BorderThickness = new Thickness(1),
                Background = new ImageBrush(bitmap) { Stretch = Stretch.UniformToFill },
            };
        }
        return Mark(width, height, corner);
    }

    public static Border Mark(double width, double height, double corner)
    {
        var mark = new Border
        {
            Width = width, Height = height, CornerRadius = new CornerRadius(corner),
            Background = new LinearGradientBrush(Color.FromRgb(0x3D, 0x5B, 0xD6), Color.FromRgb(0x1D, 0x2C, 0x6B), 70),
        };
        mark.Child = new TextBlock
        {
            Text = "K", Foreground = Brushes.White, FontWeight = FontWeights.SemiBold,
            FontSize = Math.Max(9, Math.Min(width, height) * 0.42),
            HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
        };
        return mark;
    }

    /// The file's bytes read first, so QEMU can replace it while it shows.
    static BitmapImage? LoadPicture(string path, int decodeWidth)
    {
        try
        {
            if (!File.Exists(path)) return null;
            var bytes = File.ReadAllBytes(path);
            var b = new BitmapImage();
            b.BeginInit();
            b.CacheOption = BitmapCacheOption.OnLoad;
            b.DecodePixelWidth = decodeWidth;
            b.StreamSource = new MemoryStream(bytes);
            b.EndInit();
            b.Freeze();
            return b;
        }
        catch { return null; }
    }

    public static string Size(long bytes)
    {
        // Windows's own way: KB, MB and GB of 1024.
        string[] units = ["bytes", "KB", "MB", "GB", "TB"];
        double v = bytes;
        var u = 0;
        while (v >= 1024 && u < units.Length - 1) { v /= 1024; u++; }
        return u == 0 ? $"{bytes} bytes" : v >= 100 ? $"{v:0} {units[u]}" : $"{v:0.#} {units[u]}";
    }

    public static Window Dialog(Window owner, string title, double width, UIElement content, UIElement? foot = null)
    {
        var w = new Window
        {
            Title = title,
            Owner = owner,
            Width = width,
            SizeToContent = SizeToContent.Height,
            ResizeMode = ResizeMode.NoResize,
            WindowStartupLocation = WindowStartupLocation.CenterOwner,
            ShowInTaskbar = false,
            Style = (Style)Application.Current.Resources["LauncherWindow"],
        };
        Theme.Follow(w);
        var dock = new DockPanel();
        if (foot is not null)
        {
            var f = new Border
            {
                BorderBrush = Theme.Brush("Line"), BorderThickness = new Thickness(0, 1, 0, 0),
                Padding = new Thickness(20, 12, 20, 12), Child = foot,
            };
            DockPanel.SetDock(f, Dock.Bottom);
            dock.Children.Add(f);
        }
        dock.Children.Add(content);
        w.Content = dock;
        return w;
    }
}
