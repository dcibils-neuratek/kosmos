// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// A machine's settings, as `machine.json` keeps them - the same fields,
// names and defaults as the Mac launcher's Settings.swift, so the same
// JSON reads on both. The defaults are `run-kosmos-x86.sh`'s with no
// options. Every field may be missing on the way in, so a machine.json
// written by an older launcher still opens.

using System.Text.Json.Serialization;

namespace Kosmos.Launcher;

public sealed record ScreenSize(int Width, int Height)
{
    /// `1920x1080`, the form `opt/kosmos/fb` takes.
    public static ScreenSize? Parse(string text)
    {
        var p = text.ToLowerInvariant().Split('x');
        return p.Length == 2 && int.TryParse(p[0], out var w) && int.TryParse(p[1], out var h)
            ? new ScreenSize(w, h) : null;
    }

    public override string ToString() => $"{Width}x{Height}";

    /// What `hal/fwcfg/fbpixels.c` takes.
    public static readonly ScreenSize Smallest = new(640, 480);
    public static readonly ScreenSize Largest = new(7680, 4320);

    [JsonIgnore]
    public bool IsAllowed => Width >= Smallest.Width && Height >= Smallest.Height
                             && Width <= Largest.Width && Height <= Largest.Height;

    public static readonly ScreenSize[] Common =
    [
        new(1280, 800), new(1440, 900), new(1920, 1080), new(2560, 1440), new(3840, 2160),
    ];
}

public enum Display
{
    /// What the release uses.
    Ramfb,
    /// A hardware pointer; not checked from a release.
    VirtioGPU,
}

public enum StartAt
{
    /// opt/kosmos/boot=wm
    Desktop,
    /// Nothing: the prompt.
    Prompt,
}

public enum Accelerator
{
    /// WHPX when Windows Hypervisor Platform is on, emulation otherwise.
    Automatic,
    /// TCG always.
    Emulation,
}

public sealed class MachineSettings
{
    public string Name { get; set; } = "";
    public int MemoryGB { get; set; } = 4;
    public int Processors { get; set; } = 4;
    /// null leaves the size to Kosmos, as the script does without `-r`.
    public ScreenSize? Screen { get; set; }
    public bool ScaleToFit { get; set; }
    public bool FullScreen { get; set; }
    /// false is `-serial` in the script: no window, the console only.
    public bool Window { get; set; } = true;
    public Display Display { get; set; } = Display.Ramfb;
    public bool Sound { get; set; } = true;
    public bool Network { get; set; } = true;
    /// Host port forwarded to Kosmos's VNC server (5900), or null.
    public int? VncPort { get; set; }
    /// Host port forwarded to Kosmos's SSH server (22), or null.
    public int? SshPort { get; set; }
    public StartAt StartAt { get; set; } = StartAt.Desktop;
    public Accelerator Accelerator { get; set; } = Accelerator.Automatic;
    /// `opt/kosmos/release=1`: Sandboxes, Linux and Automations left out.
    public bool Release { get; set; } = true;

    public MachineSettings() { }
    public MachineSettings(string name) { Name = name; }

    public MachineSettings Copy() => (MachineSettings)MemberwiseClone();

    /// What is wrong with these settings, in words for the window; empty
    /// when they can be started.
    public List<string> Problems()
    {
        var o = new List<string>();
        if (string.IsNullOrWhiteSpace(Name)) o.Add("The machine needs a name.");
        if (MemoryGB < 1) o.Add("Kosmos needs at least 1 GB of memory.");
        if (Processors < 1) o.Add("Kosmos needs at least one processor.");
        if (Screen is { IsAllowed: false }) o.Add("The screen can be from 640 x 480 to 7680 x 4320.");
        foreach (var (what, p) in new[] { ("VNC", VncPort), ("SSH", SshPort) })
            if (p is { } port && (port < 1024 || port > 65535))
                o.Add($"The {what} port has to be between 1024 and 65535.");
        if (VncPort is { } a && SshPort is { } b && a == b) o.Add("VNC and SSH need different ports.");
        return o;
    }

    /// Said beside the memory, not refused: QEMU will try.
    public string? MemoryWarning(HostInfo host) =>
        MemoryGB > host.MemoryGB ? $"This computer has {host.MemoryGB} GB; more than that will make it swap." : null;
}
