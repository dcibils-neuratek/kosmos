// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// The launcher's own version, and the three-number versions Kosmos's
// releases are tagged with (`v0.12.185`). The same as the Mac core's
// Version.swift.

using System.Text.Json;
using System.Text.Json.Serialization;

namespace Kosmos.Launcher;

public static class Launcher
{
    /// The launcher's version. The publishing script reads it from here,
    /// so the zip's name and the About window can never disagree.
    public const string Version = "0.1.0";
    public const string Name = "Kosmos Launcher";
    /// The repository the releases come from.
    public const string Repository = "dcibils-neuratek/kosmos";
    public static string UserAgent => $"KosmosLauncher/{Version} (Windows)";
}

/// `major.minor.revision`, compared as numbers: 0.10.0 is newer than 0.9.9.
[JsonConverter(typeof(KosmosVersionJson))]
public sealed class KosmosVersion : IComparable<KosmosVersion>, IEquatable<KosmosVersion>
{
    public IReadOnlyList<int> Parts { get; }

    KosmosVersion(List<int> parts) { Parts = parts; }

    public static KosmosVersion? Parse(string? text)
    {
        if (text is null) return null;
        var t = text.Trim();
        if (t.StartsWith('v') || t.StartsWith('V')) t = t[1..];
        var pieces = t.Split('.');
        if (pieces.Length == 0 || pieces.Length > 4) return null;
        var parts = new List<int>();
        foreach (var p in pieces)
        {
            if (p.Length == 0 || !p.All(char.IsAsciiDigit) || !int.TryParse(p, out var n)) return null;
            parts.Add(n);
        }
        return new KosmosVersion(parts);
    }

    public static KosmosVersion Of(string text) =>
        Parse(text) ?? throw new FormatException($"not a version: {text}");

    public override string ToString() => string.Join('.', Parts);

    /// 1.2 and 1.2.0 are the same version.
    List<int> Significant
    {
        get
        {
            var p = Parts.ToList();
            while (p.Count > 1 && p[^1] == 0) p.RemoveAt(p.Count - 1);
            return p;
        }
    }

    public int CompareTo(KosmosVersion? other)
    {
        if (other is null) return 1;
        var n = Math.Max(Parts.Count, other.Parts.Count);
        for (var i = 0; i < n; i++)
        {
            var x = i < Parts.Count ? Parts[i] : 0;
            var y = i < other.Parts.Count ? other.Parts[i] : 0;
            if (x != y) return x.CompareTo(y);
        }
        return 0;
    }

    public bool Equals(KosmosVersion? other) => other is not null && Significant.SequenceEqual(other.Significant);
    public override bool Equals(object? obj) => Equals(obj as KosmosVersion);
    public override int GetHashCode() => Significant.Aggregate(17, (h, x) => h * 31 + x);

    public static bool operator <(KosmosVersion a, KosmosVersion b) => a.CompareTo(b) < 0;
    public static bool operator >(KosmosVersion a, KosmosVersion b) => a.CompareTo(b) > 0;
    public static bool operator <=(KosmosVersion a, KosmosVersion b) => a.CompareTo(b) <= 0;
    public static bool operator >=(KosmosVersion a, KosmosVersion b) => a.CompareTo(b) >= 0;
    public static bool operator ==(KosmosVersion? a, KosmosVersion? b) => a is null ? b is null : a.Equals(b);
    public static bool operator !=(KosmosVersion? a, KosmosVersion? b) => !(a == b);
}

sealed class KosmosVersionJson : JsonConverter<KosmosVersion>
{
    public override KosmosVersion Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options) =>
        KosmosVersion.Parse(reader.GetString()) ?? throw new JsonException($"not a version: {reader.GetString()}");

    public override void Write(Utf8JsonWriter writer, KosmosVersion value, JsonSerializerOptions options) =>
        writer.WriteStringValue(value.ToString());
}
