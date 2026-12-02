// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// The colours, light or dark as Windows is set (Settings, Personalisation,
// Colours, "Choose your app mode"), from docs/hostlauncher.html's Windows
// look. They are read once at start; a change of mode shows the next time
// the launcher opens. The title bar follows through DWM's dark-mode
// attribute, which Windows 10 20H1 and Windows 11 take.

using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Media;
using Microsoft.Win32;

namespace Kosmos.Launcher.Windows;

public static class Theme
{
    public static bool Dark { get; private set; }

    static readonly Dictionary<string, (string Light, string Dark)> Colours = new()
    {
        ["Body"] = ("#F3F3F3", "#202020"),
        ["Side"] = ("#EEEEEE", "#1B1B1B"),
        ["Card"] = ("#FFFFFF", "#2B2B2B"),
        ["Line"] = ("#E0E0E0", "#3A3A3A"),
        ["Ink"] = ("#1D1F24", "#F0F0F0"),
        ["Dim"] = ("#74787F", "#A3A7AE"),
        ["Hover"] = ("#E9E9E9", "#2A2A2A"),
        ["Sel"] = ("#E5EEFA", "#2D3A4F"),
        ["Accent"] = ("#005FB8", "#60CDFF"),
        ["AccentInk"] = ("#FFFFFF", "#000000"),
        ["Live"] = ("#2F8A55", "#6CCB8F"),
        ["Idle"] = ("#C3C6CC", "#5A5E66"),
        ["Warn"] = ("#A4570E", "#F0B46A"),
        ["WarnGround"] = ("#FDF3E6", "#3A2D1C"),
        ["WarnLine"] = ("#F0D2AA", "#6B5030"),
        ["Notice"] = ("#E8F0FD", "#1F2A3D"),
        ["NoticeLine"] = ("#B9CDF3", "#34507A"),
        ["Bad"] = ("#C42B1C", "#FF99A4"),
        ["LogGround"] = ("#16181D", "#111317"),
        ["LogInk"] = ("#D7DAE0", "#D7DAE0"),
    };

    public static void Apply(Application app)
    {
        Dark = AppsAreDark();
        foreach (var (key, (light, dark)) in Colours)
        {
            var b = new SolidColorBrush((Color)ColorConverter.ConvertFromString(Dark ? dark : light));
            b.Freeze();
            app.Resources[key] = b;
        }
    }

    public static Brush Brush(string key) => (Brush)Application.Current.Resources[key];

    static bool AppsAreDark()
    {
        try
        {
            using var k = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize");
            return k?.GetValue("AppsUseLightTheme") is int v && v == 0;
        }
        catch { return false; }
    }

    [DllImport("dwmapi.dll")]
    static extern int DwmSetWindowAttribute(IntPtr hwnd, int attribute, ref int value, int size);

    const int UseImmersiveDarkMode = 20;

    /// A window's title bar in the same mode as its content.
    public static void Follow(Window w)
    {
        w.SourceInitialized += (_, _) =>
        {
            if (!Dark) return;
            var on = 1;
            try { DwmSetWindowAttribute(new WindowInteropHelper(w).Handle, UseImmersiveDarkMode, ref on, sizeof(int)); }
            catch { }
        };
    }
}
