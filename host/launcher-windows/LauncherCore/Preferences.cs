// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// The launcher's own settings - where machines are kept, a version the
// person chose to skip, when GitHub was last asked - in
// %APPDATA%\Kosmos Launcher\launcher.json, the place Windows keeps a
// program's settings (the Mac keeps them in its user defaults). Under
// KOSMOS_LAUNCHER_ROOT they live in that folder instead.

using System.Text.Json;

namespace Kosmos.Launcher;

public sealed class Preferences
{
    public string? MachinesFolder { get; set; }
    public string? SkippedVersion { get; set; }
    public DateTimeOffset? LastReleaseCheck { get; set; }

    public static string DefaultPath =>
        Places.TestRoot is { } root
            ? Path.Combine(root, "launcher.json")
            : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), Launcher.Name,
                           "launcher.json");

    public static Preferences Load(string? path = null)
    {
        try
        {
            return JsonSerializer.Deserialize<Preferences>(File.ReadAllText(path ?? DefaultPath), Store.Json)
                   ?? new Preferences();
        }
        catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException)
        {
            return new Preferences();
        }
    }

    public void Save(string? path = null)
    {
        var p = path ?? DefaultPath;
        Directory.CreateDirectory(Path.GetDirectoryName(p)!);
        var tmp = p + ".new";
        File.WriteAllText(tmp, JsonSerializer.Serialize(this, Store.Json));
        File.Move(tmp, p, overwrite: true);
    }
}
