// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// A release's files into the cache, every one checked.
//
// `SHA256SUMS` comes first, held to the digest GitHub gives for it when
// there is one; then each file, held to its line in `SHA256SUMS` (and to
// GitHub's digest too, when both exist and so must agree). A file whose sum
// is wrong is thrown away and downloaded once more; wrong twice, it is
// refused and nothing on any machine is changed.

namespace Kosmos.Launcher;

public sealed record FetchProgress(string File, int FileIndex, int FileCount, DownloadProgress Current,
                                   long ReceivedAll, long TotalAll);

public sealed class Fetch
{
    public Release Release { get; }
    public string Folder { get; }
    public Action<FetchProgress>? Progress { get; set; }

    readonly HttpClient http;
    readonly object gate = new();
    Download? current;
    DownloadFailure? stopped;

    public Fetch(Release release, string cache, HttpClient? client = null)
    {
        Release = release;
        Folder = Path.Combine(cache, release.Tag);
        http = client ?? Http.Shared;
    }

    public void Pause() => Halt(DownloadFailure.Paused);
    public void Cancel() => Halt(DownloadFailure.Cancelled);

    void Halt(DownloadFailure why)
    {
        Download? d;
        lock (gate) { stopped = why; d = current; }
        if (why == DownloadFailure.Cancelled) d?.Cancel(); else d?.Pause();
    }

    /// Downloads these assets (and SHA256SUMS) and returns where each one is.
    public async Task<Dictionary<string, string>> RunAsync(IReadOnlyList<ReleaseAsset> assets,
                                                           CancellationToken cancel = default)
    {
        lock (gate) stopped = null;
        var sumsAsset = Release.Sums ?? throw DownloadException.NoSum("SHA256SUMS");
        var total = assets.Prepend(sumsAsset).Sum(a => a.Size);
        long done = 0;
        var o = new Dictionary<string, string>();

        // The sums file itself: GitHub's digest is the only thing to hold
        // it to, and without one it is taken as it comes.
        var sumsPath = Path.Combine(Folder, sumsAsset.Name);
        if (Hex(sumsAsset.Digest) is { } d)
        {
            await One(sumsAsset, d, 0, assets.Count + 1, done, total, cancel);
        }
        else
        {
            Directory.CreateDirectory(Folder);
            var bytes = await http.GetByteArrayAsync(sumsAsset.Url, cancel);
            await File.WriteAllBytesAsync(sumsPath, bytes, cancel);
        }
        done += sumsAsset.Size;
        o[sumsAsset.Name] = sumsPath;
        var sums = new Sha256Sums(await File.ReadAllTextAsync(sumsPath, cancel));

        for (var i = 0; i < assets.Count; i++)
        {
            var asset = assets[i];
            var want = sums[asset.Name] ?? throw DownloadException.NoSum(asset.Name);
            if (Hex(asset.Digest) is { } g && g != want) throw DownloadException.WrongSum(asset.Name);
            await One(asset, want, i + 1, assets.Count + 1, done, total, cancel);
            done += asset.Size;
            o[asset.Name] = Path.Combine(Folder, asset.Name);
        }
        return o;
    }

    async Task One(ReleaseAsset asset, string sha256, int index, int count, long before, long total,
                   CancellationToken cancel)
    {
        for (var attempt = 0; ; attempt++)
        {
            var d = new Download(asset.Url, Path.Combine(Folder, asset.Name), asset.Size, sha256, http);
            var cb = Progress;
            d.Progress = p => cb?.Invoke(new FetchProgress(asset.Name, index, count, p, before + p.Received, total));
            lock (gate)
            {
                if (stopped is { } why)
                    throw why == DownloadFailure.Cancelled ? DownloadException.Cancelled() : DownloadException.Paused();
                current = d;
            }
            try
            {
                await d.RunAsync(cancel);
                return;
            }
            catch (DownloadException e) when (e.Failure == DownloadFailure.WrongSum && attempt == 0)
            {
                // Once more, from the start.
            }
            finally
            {
                lock (gate) current = null;
            }
        }
    }

    /// `sha256:<hex>` to `<hex>`.
    public static string? Hex(string? digest) =>
        digest is not null && digest.StartsWith("sha256:") ? digest[7..].ToLowerInvariant() : null;
}
