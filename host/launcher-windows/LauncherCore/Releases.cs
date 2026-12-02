// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// H2: the newest release, from GitHub's API, without an account. GitHub
// allows 60 such requests an hour from one address; the launcher asks when
// it starts and once a day while it is open.
//
// `/releases/latest` is the newest release that is not a draft, not a
// prerelease and not published as "not latest" - which is how the
// launcher's own releases (`launcher-v0.1.0`) are published, so the answer
// is always a Kosmos release (`v0.12.185`).
//
// What a release has today: `kosmos-<v>-x86_64.bin`, the kernel and the
// system; `kosmos-<v>-home.img.gz`, the disk that is `/Home`;
// `run-kosmos-x86.sh`; and `SHA256SUMS`. Nothing here knows those names
// beyond their shapes.

using System.Globalization;
using System.Net;
using System.Net.Http.Headers;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace Kosmos.Launcher;

public sealed record ReleaseAsset(string Name, long Size, Uri Url, string? Digest);

public sealed record Release(string Tag, KosmosVersion Version, string Title, string Notes,
                             DateTimeOffset? Published, IReadOnlyList<ReleaseAsset> Assets)
{
    public ReleaseAsset? Asset(Func<string, bool> match) => Assets.FirstOrDefault(a => match(a.Name));

    public ReleaseAsset? Kernel => Asset(n => n.StartsWith("kosmos-") && n.EndsWith("-x86_64.bin"));
    public ReleaseAsset? Home => Asset(n => n.StartsWith("kosmos-") && n.EndsWith("-home.img.gz"));
    public ReleaseAsset? Sums => Asset(n => n == "SHA256SUMS");

    /// Packages for an existing /Home (H7). No release publishes them yet,
    /// so this is how the window knows to warn that installed applications
    /// may need reinstalling.
    public bool HasPackages => Assets.Any(a => a.Name == "index.txt" || a.Name.StartsWith("packages"));

    /// What a new machine downloads.
    public long NewMachineBytes => (Kernel?.Size ?? 0) + (Home?.Size ?? 0) + (Sums?.Size ?? 0);
    /// What updating a machine downloads: the kernel; /Home is kept.
    public long UpdateBytes => (Kernel?.Size ?? 0) + (Sums?.Size ?? 0);

    /// The notes' lines that are list items, for the "New since" list.
    public List<string> NoteItems =>
        Notes.Split('\n').Select(l => l.Trim())
            .Where(t => t.StartsWith("- ") || t.StartsWith("* "))
            .Select(t => t[2..]).ToList();
}

public sealed class ReleaseException(string message) : Exception(message)
{
    public static ReleaseException NotAnswered(int code) => new(code == 403
        ? "GitHub refused to answer (too many requests from here). It will try again later."
        : $"GitHub answered {code}.");

    public static ReleaseException Unreadable(string why) => new($"GitHub's answer could not be read: {why}");
}

public static class Releases
{
    public static Uri LatestUrl(string repository = Launcher.Repository) =>
        new($"https://api.github.com/repos/{repository}/releases/latest");

    sealed class AssetJson
    {
        [JsonPropertyName("name")] public string? Name { get; set; }
        [JsonPropertyName("size")] public long Size { get; set; }
        [JsonPropertyName("browser_download_url")] public string? Url { get; set; }
        [JsonPropertyName("digest")] public string? Digest { get; set; }
    }

    sealed class AnswerJson
    {
        [JsonPropertyName("tag_name")] public string? Tag { get; set; }
        [JsonPropertyName("name")] public string? Name { get; set; }
        [JsonPropertyName("body")] public string? Body { get; set; }
        [JsonPropertyName("published_at")] public string? Published { get; set; }
        [JsonPropertyName("assets")] public List<AssetJson>? Assets { get; set; }
    }

    /// The API's answer to a Release.
    public static Release Parse(string json)
    {
        AnswerJson? a;
        try { a = JsonSerializer.Deserialize<AnswerJson>(json); }
        catch (JsonException e) { throw ReleaseException.Unreadable(e.Message); }
        if (a?.Tag is null || a.Assets is null) throw ReleaseException.Unreadable("it has no tag or no files");
        var v = KosmosVersion.Parse(a.Tag) ?? throw ReleaseException.Unreadable($"the tag {a.Tag} is not a version");
        DateTimeOffset? date = DateTimeOffset.TryParse(a.Published, CultureInfo.InvariantCulture,
                                                       DateTimeStyles.AssumeUniversal, out var d) ? d : null;
        var assets = new List<ReleaseAsset>();
        foreach (var x in a.Assets)
        {
            if (x.Name is null || !Uri.TryCreate(x.Url, UriKind.Absolute, out var u))
                throw ReleaseException.Unreadable("a file has no name or address");
            assets.Add(new ReleaseAsset(x.Name, x.Size, u, x.Digest));
        }
        return new Release(a.Tag, v, a.Name ?? a.Tag, a.Body ?? "", date, assets);
    }

    public static async Task<Release> LatestAsync(HttpClient? client = null, Uri? url = null,
                                                  CancellationToken cancel = default)
    {
        var http = client ?? Http.Shared;
        using var req = new HttpRequestMessage(HttpMethod.Get, url ?? LatestUrl());
        req.Headers.Accept.Add(new MediaTypeWithQualityHeaderValue("application/vnd.github+json"));
        using var limit = CancellationTokenSource.CreateLinkedTokenSource(cancel);
        limit.CancelAfter(TimeSpan.FromSeconds(30));
        using var response = await http.SendAsync(req, limit.Token);
        if (response.StatusCode != HttpStatusCode.OK) throw ReleaseException.NotAnswered((int)response.StatusCode);
        return Parse(await response.Content.ReadAsStringAsync(limit.Token));
    }
}

/// `SHA256SUMS`: `<64 hex>  <name>` a line, as `shasum -a 256` writes it.
public sealed class Sha256Sums
{
    public IReadOnlyDictionary<string, string> ByName { get; }

    public Sha256Sums(string text)
    {
        var o = new Dictionary<string, string>();
        foreach (var raw in text.Split('\n'))
        {
            var line = raw.TrimEnd('\r');
            var cut = line.IndexOfAny([' ', '\t']);
            if (cut <= 0) continue;
            var sum = line[..cut].ToLowerInvariant();
            var name = line[(cut + 1)..].Trim();
            if (name.StartsWith('*')) name = name[1..];   // binary mode
            if (sum.Length != 64 || !sum.All(char.IsAsciiHexDigit) || name.Length == 0) continue;
            o[name] = sum;
        }
        ByName = o;
    }

    public string? this[string name] => ByName.TryGetValue(name, out var s) ? s : null;
}

/// One HttpClient for the launcher, with its name on every request.
public static class Http
{
    public static readonly HttpClient Shared = Make();

    public static HttpClient Make()
    {
        var c = new HttpClient(new SocketsHttpHandler
        {
            AllowAutoRedirect = true,
            AutomaticDecompression = DecompressionMethods.None,
            PooledConnectionLifetime = TimeSpan.FromMinutes(5),
        })
        {
            Timeout = Timeout.InfiniteTimeSpan,
        };
        c.DefaultRequestHeaders.UserAgent.ParseAdd(Launcher.UserAgent);
        return c;
    }
}
