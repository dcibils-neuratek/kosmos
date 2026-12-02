// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// H9 on Windows: finding QEMU. It is never bundled (decision 3): the
// person's own, where its installers put it or on PATH, and its version
// read from `qemu-system-x86_64.exe --version`.
//
// Where it is looked for, in order:
//
//   %ProgramFiles%\qemu         Stefan Weil's installer, the one qemu.org
//                               links for Windows; winget's
//                               SoftwareFreedomConservancy.QEMU runs that
//                               installer and names this folder as its
//                               DefaultInstallLocation. Neither puts QEMU
//                               on PATH, which is why it comes first.
//   %ProgramFiles(x86)%\qemu    the same installer's 32-bit layout
//   %USERPROFILE%\scoop\shims   Scoop, and its app folder behind it
//   %ProgramData%\chocolatey\bin
//   then every folder on PATH
//
// When it is missing the window shows the installers' page and the winget
// line, with a Check Again button.

using System.Diagnostics;

namespace Kosmos.Launcher;

public sealed record QemuInstall(string Path, KosmosVersion Version);

public abstract record QemuSearch
{
    public sealed record Found(QemuInstall Install) : QemuSearch;
    /// There, and older than the launcher needs.
    public sealed record TooOld(QemuInstall Install) : QemuSearch;
    public sealed record Missing : QemuSearch;
}

public sealed class QemuLocator
{
    /// `screendump`'s PNG format arrived in 7.1; 8.0 is a round number
    /// above it, the same as the Mac's.
    public static readonly KosmosVersion Minimum = KosmosVersion.Of("8.0.0");
    public const string Program = "qemu-system-x86_64.exe";

    /// The page qemu.org's download page links for 64-bit Windows.
    public const string InstallersPage = "https://qemu.weilnetz.de/w64/";
    /// The winget package that installs it from that page.
    public const string WingetInstall = "winget install SoftwareFreedomConservancy.QEMU";
    public const string WingetUpgrade = "winget upgrade SoftwareFreedomConservancy.QEMU";

    public IReadOnlyList<string> Folders { get; }
    public string PathVariable { get; }
    public char PathSeparator { get; }
    public string ProgramName { get; }
    /// Runs `<path> --version` and returns what it printed; replaced in tests.
    public Func<string, string?> VersionOf { get; init; } = RunVersion;

    public QemuLocator(IReadOnlyList<string>? folders = null, string? pathVariable = null,
                       char pathSeparator = ';', string program = Program)
    {
        Folders = folders ?? KnownFolders(Environment.GetEnvironmentVariable);
        PathVariable = pathVariable ?? Environment.GetEnvironmentVariable("PATH") ?? "";
        PathSeparator = pathSeparator;
        ProgramName = program;
    }

    /// The known folders, from these environment variables.
    public static List<string> KnownFolders(Func<string, string?> env)
    {
        var o = new List<string>();
        void Add(string? root, params string[] rest)
        {
            if (!string.IsNullOrEmpty(root)) o.Add(System.IO.Path.Combine([root, .. rest]));
        }
        Add(env("ProgramFiles"), "qemu");
        Add(env("ProgramW6432"), "qemu");
        Add(env("ProgramFiles(x86)"), "qemu");
        Add(env("USERPROFILE"), "scoop", "shims");
        Add(env("USERPROFILE"), "scoop", "apps", "qemu", "current");
        Add(env("SCOOP"), "shims");
        Add(env("ProgramData"), "chocolatey", "bin");
        return o;
    }

    /// Every folder looked in, in order, without repeats (Windows's
    /// folder names are not case-sensitive, and a trailing slash is the
    /// same folder).
    public List<string> SearchOrder
    {
        get
        {
            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            return Folders.Concat(PathVariable.Split(PathSeparator))
                .Select(f => f.Trim().Trim('"'))
                .Where(f => f.Length > 0 && seen.Add(f.TrimEnd('\\', '/')))
                .ToList();
        }
    }

    public List<string> Candidates() =>
        SearchOrder.Select(f => System.IO.Path.Combine(f, ProgramName)).Where(File.Exists).ToList();

    /// The first QEMU new enough, in SearchOrder; if there is none, the
    /// first one too old, so the window can say so.
    public QemuSearch Search()
    {
        QemuInstall? old = null;
        foreach (var path in Candidates())
        {
            string? output;
            try { output = VersionOf(path); } catch { continue; }
            if (ParseVersion(output) is not { } v) continue;
            var install = new QemuInstall(path, v);
            if (v >= Minimum) return new QemuSearch.Found(install);
            old ??= install;
        }
        return old is null ? new QemuSearch.Missing() : new QemuSearch.TooOld(old);
    }

    /// `QEMU emulator version 11.1.0 (v11.1.0-11803-g...)` from Stefan
    /// Weil's builds, or `8.2.2 (Debian 1:8.2.2+ds-0ubuntu1)`.
    public static KosmosVersion? ParseVersion(string? text)
    {
        if (text is null) return null;
        var i = text.IndexOf("version ", StringComparison.Ordinal);
        if (i < 0) return null;
        var rest = text[(i + 8)..];
        var number = new string(rest.TakeWhile(c => char.IsAsciiDigit(c) || c == '.').ToArray());
        return KosmosVersion.Parse(number.TrimEnd('.'));
    }

    static string? RunVersion(string path)
    {
        var info = new ProcessStartInfo(path, "--version")
        {
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            UseShellExecute = false,
            CreateNoWindow = true,
        };
        using var p = Process.Start(info);
        if (p is null) return null;
        var output = p.StandardOutput.ReadToEndAsync();
        _ = p.StandardError.ReadToEndAsync();
        if (!p.WaitForExit(10_000)) { try { p.Kill(true); } catch { } return null; }
        return output.Result;
    }
}
