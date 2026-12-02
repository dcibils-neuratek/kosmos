// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// The machines on disk. One folder each, under %LOCALAPPDATA%\Kosmos
// Launcher\Machines or the folder chosen on the first run:
//
//   machine.json      its settings and the version of Kosmos it has, in
//                     the same JSON as the Mac launcher's
//   kernel.bin        the kernel and the system
//   kernel.previous   the one before an update, until the new one has
//                     reached the desktop once
//   home.img          the disk that is /Home
//   screen.png        its screen, as QEMU last showed it
//
// Deleting a machine puts its folder in the Recycle Bin; the launcher
// never deletes one for good.

using System.Globalization;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Runtime.InteropServices;

namespace Kosmos.Launcher;

public sealed record Places(string Machines, string Cache, string Logs)
{
    /// %LOCALAPPDATA%\Kosmos Launcher, where Windows keeps a program's
    /// large files that stay on this computer.
    public static string DefaultRoot =>
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), Launcher.Name);

    public static string DefaultMachines => Path.Combine(DefaultRoot, "Machines");

    /// `KOSMOS_LAUNCHER_ROOT=<folder>` keeps machines, downloads, logs and
    /// the launcher's own settings under one folder: for trying the
    /// launcher out without touching the person's own machines.
    public static string? TestRoot => Environment.GetEnvironmentVariable("KOSMOS_LAUNCHER_ROOT") is { Length: > 0 } r
        ? r : null;

    public static Places Standard(string? machines = null)
    {
        if (TestRoot is { } root)
            return new Places(Path.Combine(root, "Machines"), Path.Combine(root, "Cache"), Path.Combine(root, "Logs"));
        return new Places(machines ?? DefaultMachines, Path.Combine(DefaultRoot, "Cache"),
                          Path.Combine(DefaultRoot, "Logs"));
    }
}

public sealed class MachineRecord
{
    public MachineSettings Settings { get; set; } = new();
    public KosmosVersion? Version { get; set; }
    /// The version kernel.previous holds, while there is one.
    public KosmosVersion? PreviousVersion { get; set; }
    [JsonConverter(typeof(Iso8601))]
    public DateTimeOffset? LastStarted { get; set; }
    /// The size the disk was made at; it cannot grow yet (diskfs G2).
    public long? DiskBytes { get; set; }
}

public sealed record Machine(string Folder, MachineRecord Record)
{
    public string Id => Path.GetFileName(Folder.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar));
    public string Name => Record.Settings.Name;
    public string Kernel => Path.Combine(Folder, "kernel.bin");
    public string PreviousKernel => Path.Combine(Folder, "kernel.previous");
    public string Home => Path.Combine(Folder, "home.img");
    public string Screen => Path.Combine(Folder, "screen.png");
    public string RecordPath => Path.Combine(Folder, "machine.json");

    public bool CanGoBack => Record.PreviousVersion is not null && File.Exists(PreviousKernel);

    /// The bytes the disk takes on this computer, less than its size when
    /// the image is sparse. Windows only.
    public long? DiskBytesUsedHere => Unpack.AllocatedBytes(Home);

    public long? DiskBytes => Record.DiskBytes ?? (File.Exists(Home) ? new FileInfo(Home).Length : null);
}

public sealed class StoreException(string message) : Exception(message)
{
    public static StoreException Missing(string what) => new($"{what} is missing.");
    public static StoreException NothingToGoBackTo() => new("There is no earlier version to go back to.");
}

public sealed class Store
{
    public Places Places { get; }
    /// Puts a folder in the Recycle Bin. Replaced in tests, where there is
    /// none.
    public Action<string> Recycle { get; init; } = RecycleFolder;

    public Store(Places places) { Places = places; }

    public static readonly JsonSerializerOptions Json = new()
    {
        WriteIndented = true,
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
        Converters = { new JsonStringEnumConverter(JsonNamingPolicy.CamelCase) },
    };

    public List<Machine> Machines()
    {
        if (!Directory.Exists(Places.Machines)) return [];
        var o = new List<Machine>();
        foreach (var d in Directory.GetDirectories(Places.Machines))
        {
            if (d.EndsWith(".making", StringComparison.OrdinalIgnoreCase)) continue;
            try { o.Add(Load(d)); } catch { }
        }
        return o.OrderBy(m => m.Name, StringComparer.CurrentCultureIgnoreCase).ToList();
    }

    public Machine Load(string folder)
    {
        var r = JsonSerializer.Deserialize<MachineRecord>(File.ReadAllText(Path.Combine(folder, "machine.json")), Json)
                ?? throw StoreException.Missing("machine.json");
        r.Settings ??= new MachineSettings();
        return new Machine(folder, r);
    }

    public void Save(Machine m)
    {
        var tmp = m.RecordPath + ".new";
        File.WriteAllText(tmp, JsonSerializer.Serialize(m.Record, Json));
        File.Move(tmp, m.RecordPath, overwrite: true);
    }

    static readonly HashSet<string> Reserved = new(StringComparer.OrdinalIgnoreCase)
    {
        "CON", "PRN", "AUX", "NUL",
        "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
        "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9",
    };

    /// A folder name from a machine's name: letters, digits, spaces and
    /// dashes, and a number after it when the name is taken. Windows's
    /// reserved device names are given a dash.
    public string FreshFolder(string name)
    {
        var chars = name.Select(c => char.IsLetterOrDigit(c) || c is ' ' or '-' or '_' ? c : '-').ToArray();
        var b = new string(chars).Trim();
        if (b.Length == 0) b = "Machine";
        if (b.Length > 60) b = b[..60].TrimEnd();
        if (Reserved.Contains(b)) b += "-";
        var candidate = Path.Combine(Places.Machines, b);
        for (var n = 2; Directory.Exists(candidate) || File.Exists(candidate); n++)
            candidate = Path.Combine(Places.Machines, $"{b} {n}");
        return candidate;
    }

    /// A machine from a release's kernel and gzipped home image.
    public Machine Create(MachineSettings settings, KosmosVersion? version, string kernel, string homeGz,
                          Action<double>? progress = null)
    {
        Directory.CreateDirectory(Places.Machines);
        var folder = FreshFolder(settings.Name);
        var building = folder + ".making";
        if (Directory.Exists(building)) Directory.Delete(building, true);
        Directory.CreateDirectory(building);
        try
        {
            File.Copy(kernel, Path.Combine(building, "kernel.bin"));
            var home = Path.Combine(building, "home.img");
            Unpack.Gunzip(homeGz, home, progress);
            var record = new MachineRecord
            {
                Settings = settings, Version = version, DiskBytes = new FileInfo(home).Length,
            };
            File.WriteAllText(Path.Combine(building, "machine.json"), JsonSerializer.Serialize(record, Json));
            // Renamed whole at the end, so a machine half made never shows.
            Directory.Move(building, folder);
        }
        catch
        {
            try { Directory.Delete(building, true); } catch { }
            throw;
        }
        return Load(folder);
    }

    /// A copy, disk and all.
    public Machine Duplicate(Machine m, string name)
    {
        var folder = FreshFolder(name);
        CopyFolder(m.Folder, folder);
        var screen = Path.Combine(folder, "screen.png");
        if (File.Exists(screen)) File.Delete(screen);
        var copy = Load(folder);
        copy.Record.Settings.Name = name;
        copy.Record.LastStarted = null;
        Save(copy);
        return copy;
    }

    static void CopyFolder(string from, string to)
    {
        Directory.CreateDirectory(to);
        foreach (var f in Directory.GetFiles(from))
        {
            var target = Path.Combine(to, Path.GetFileName(f));
            if (Path.GetFileName(f).Equals("home.img", StringComparison.OrdinalIgnoreCase))
                CopySparse(f, target);
            else
                File.Copy(f, target);
        }
    }

    /// The disk copied as it was unpacked: runs of zeros skipped, so the
    /// copy stays sparse where the original was.
    static void CopySparse(string from, string to)
    {
        using var input = new FileStream(from, FileMode.Open, FileAccess.Read, FileShare.Read, 1 << 20);
        using var output = new FileStream(to, FileMode.CreateNew, FileAccess.ReadWrite, FileShare.None, 1 << 20);
        Unpack.MarkSparse(output.SafeFileHandle);
        var buffer = new byte[1 << 20];
        long at = 0;
        int n;
        while ((n = input.ReadAtLeast(buffer, buffer.Length, throwOnEndOfStream: false)) > 0)
        {
            if (buffer.AsSpan(0, n).IndexOfAnyExcept((byte)0) >= 0)
            {
                output.Position = at;
                output.Write(buffer, 0, n);
            }
            at += n;
        }
        output.SetLength(at);
    }

    public Machine Rename(Machine m, string name)
    {
        var folder = FreshFolder(name);
        Directory.Move(m.Folder, folder);
        var renamed = m with { Folder = folder };
        renamed.Record.Settings.Name = name;
        Save(renamed);
        return renamed;
    }

    /// To the Recycle Bin, never deleted for good.
    public void Trash(Machine m) => Recycle(m.Folder);

    static void RecycleFolder(string folder)
    {
        if (!OperatingSystem.IsWindows())
            throw new PlatformNotSupportedException("There is no Recycle Bin here.");
        // The shell's own delete, with undo allowed: what Explorer does with
        // Delete. The path list ends in two nulls.
        var op = new ShFileOp
        {
            Func = FO_DELETE,
            From = Path.GetFullPath(folder).TrimEnd('\\') + "\0\0",
            Flags = FOF_ALLOWUNDO | FOF_NOCONFIRMATION | FOF_SILENT | FOF_NOERRORUI,
        };
        var r = SHFileOperationW(ref op);
        if (r != 0 || op.AnyAborted)
            throw new IOException($"Windows could not move {folder} to the Recycle Bin (error {r}).");
    }

    const uint FO_DELETE = 3;
    const ushort FOF_SILENT = 0x4, FOF_NOCONFIRMATION = 0x10, FOF_ALLOWUNDO = 0x40, FOF_NOERRORUI = 0x400;

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct ShFileOp
    {
        public IntPtr Window;
        public uint Func;
        [MarshalAs(UnmanagedType.LPWStr)] public string From;
        [MarshalAs(UnmanagedType.LPWStr)] public string? To;
        public ushort Flags;
        [MarshalAs(UnmanagedType.Bool)] public bool AnyAborted;
        public IntPtr NameMappings;
        [MarshalAs(UnmanagedType.LPWStr)] public string? ProgressTitle;
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    static extern int SHFileOperationW(ref ShFileOp op);

    /// H6: a new kernel in, the old one kept as kernel.previous, /Home not
    /// touched.
    public Machine Update(Machine m, string newKernel, KosmosVersion version)
    {
        if (!File.Exists(newKernel)) throw StoreException.Missing("The new kernel");
        if (File.Exists(m.PreviousKernel)) File.Delete(m.PreviousKernel);
        if (File.Exists(m.Kernel))
        {
            File.Move(m.Kernel, m.PreviousKernel);
            m.Record.PreviousVersion = m.Record.Version;
        }
        File.Copy(newKernel, m.Kernel);
        m.Record.Version = version;
        Save(m);
        return m;
    }

    /// Back to the kernel before the update.
    public Machine GoBack(Machine m)
    {
        if (!m.CanGoBack) throw StoreException.NothingToGoBackTo();
        if (File.Exists(m.Kernel)) File.Delete(m.Kernel);
        File.Move(m.PreviousKernel, m.Kernel);
        m.Record.Version = m.Record.PreviousVersion;
        m.Record.PreviousVersion = null;
        Save(m);
        return m;
    }

    /// After a run: a new kernel whose console says it reached the desktop
    /// is kept, and the one before it goes.
    public Machine AfterRun(Machine m, string log) =>
        m.CanGoBack && MachineRun.ReachedDesktop(log) ? KeepUpdate(m) : m;

    /// After the new kernel reached the desktop: the old one can go.
    public Machine KeepUpdate(Machine m)
    {
        if (File.Exists(m.PreviousKernel)) File.Delete(m.PreviousKernel);
        m.Record.PreviousVersion = null;
        Save(m);
        return m;
    }
}

/// `2026-12-02T15:43:00Z`, the form the Mac's JSONEncoder writes.
sealed class Iso8601 : JsonConverter<DateTimeOffset?>
{
    public override DateTimeOffset? Read(ref Utf8JsonReader reader, Type t, JsonSerializerOptions o) =>
        reader.TokenType == JsonTokenType.Null ? null
        : DateTimeOffset.Parse(reader.GetString()!, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal);

    public override void Write(Utf8JsonWriter writer, DateTimeOffset? value, JsonSerializerOptions o)
    {
        if (value is { } v) writer.WriteStringValue(v.UtcDateTime.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", CultureInfo.InvariantCulture));
        else writer.WriteNullValue();
    }
}
