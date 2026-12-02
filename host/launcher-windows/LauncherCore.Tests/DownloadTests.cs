// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// H3's checks against a local server, the Mac tests' DownloadTests.swift:
// a file cut short is resumed from where it stopped, a server that ignores
// the range starts it again, a pause keeps what arrived, a file whose sum
// is wrong is refused and leaves nothing behind, and a release's files are
// held to its SHA256SUMS. And one the Mac's does not have: the range goes
// with the request when the server sends it on to another address, as
// GitHub sends a release's file on to its storage.

using Xunit;

namespace Kosmos.Launcher.Tests;

public sealed class DownloadTests : IDisposable
{
    readonly TestServer server = new();
    readonly string dir = Directory.CreateTempSubdirectory("kl-dl-").FullName;
    readonly byte[] body;
    readonly HttpClient http = Http.Make();

    public DownloadTests()
    {
        body = new byte[3 << 20];
        for (var i = 0; i < body.Length; i++) body[i] = (byte)(i * 31 + (i >> 9));
        server.Files["kernel.bin"] = body;
    }

    public void Dispose()
    {
        server.Dispose();
        http.Dispose();
        try { Directory.Delete(dir, true); } catch { }
    }

    Download Make(string? sha = null) =>
        new(server.Url("kernel.bin"), Path.Combine(dir, "kernel.bin"), body.Length, sha ?? FileSum.Sha256(body), http);

    [Fact]
    public async Task WholeFile()
    {
        var d = Make();
        await d.RunAsync();
        Assert.Equal(body, File.ReadAllBytes(d.Destination));
        Assert.False(File.Exists(d.PartPath));
        Assert.Equal([new TestServer.Seen("kernel.bin", null)], server.Requests);
    }

    [Fact]
    public async Task CutShortIsResumed()
    {
        var d = Make();
        var half = body.Length / 2;
        File.WriteAllBytes(d.PartPath, body[..half]);
        await d.RunAsync();
        Assert.Equal(body, File.ReadAllBytes(d.Destination));
        Assert.Equal([new TestServer.Seen("kernel.bin", $"bytes={half}-")], server.Requests);
    }

    [Fact]
    public async Task TheRangeFollowsARedirect()
    {
        server.Redirects["releases/download/kernel.bin"] = "storage/kernel.bin";
        server.Files["storage/kernel.bin"] = body;
        var d = new Download(server.Url("releases/download/kernel.bin"), Path.Combine(dir, "kernel.bin"),
                             body.Length, FileSum.Sha256(body), http);
        var third = body.Length / 3;
        File.WriteAllBytes(d.PartPath, body[..third]);
        await d.RunAsync();
        Assert.Equal(body, File.ReadAllBytes(d.Destination));
        Assert.Equal([new TestServer.Seen("storage/kernel.bin", $"bytes={third}-")], server.Requests);
    }

    [Fact]
    public async Task ServerIgnoringTheRangeStartsAgain()
    {
        server.HonourRanges = false;
        var d = Make();
        File.WriteAllBytes(d.PartPath, Enumerable.Repeat((byte)0xEE, 1000).ToArray());
        await d.RunAsync();
        Assert.Equal(body, File.ReadAllBytes(d.Destination));
    }

    [Fact]
    public async Task CompletePartIsOnlyChecked()
    {
        var d = Make();
        File.WriteAllBytes(d.PartPath, body);
        await d.RunAsync();
        Assert.Equal(body, File.ReadAllBytes(d.Destination));
        Assert.Empty(server.Requests);
    }

    [Fact]
    public async Task ChangedFileIsRefused()
    {
        var changed = body.ToArray();
        changed[12345] ^= 0xFF;
        server.Files["kernel.bin"] = changed;
        var d = Make();
        var e = await Assert.ThrowsAsync<DownloadException>(() => d.RunAsync());
        Assert.Equal(DownloadFailure.WrongSum, e.Failure);
        Assert.Equal("kernel.bin", e.FileName);
        Assert.False(File.Exists(d.Destination));
        Assert.False(File.Exists(d.PartPath));
    }

    [Fact]
    public async Task AlreadyHereIsNotFetched()
    {
        var d = Make();
        File.WriteAllBytes(d.Destination, body);
        await d.RunAsync();
        Assert.Empty(server.Requests);
    }

    [Fact]
    public async Task ServerErrorIsSaid()
    {
        var d = new Download(server.Url("nothing.bin"), Path.Combine(dir, "n.bin"), 10, new string('0', 64), http);
        var e = await Assert.ThrowsAsync<DownloadException>(() => d.RunAsync());
        Assert.Equal(DownloadFailure.Server, e.Failure);
        Assert.Equal(404, e.Code);
    }

    [Fact]
    public async Task PauseKeepsWhatArrived()
    {
        server.Slow = true;
        var d = Make();
        long got = 0;
        d.Progress = p => Interlocked.Exchange(ref got, p.Received);
        var task = d.RunAsync();
        while (Interlocked.Read(ref got) < 64 << 10) await Task.Delay(10);
        d.Pause();
        var e = await Assert.ThrowsAsync<DownloadException>(() => task);
        Assert.Equal(DownloadFailure.Paused, e.Failure);
        var kept = new FileInfo(d.PartPath).Length;
        Assert.InRange(kept, 1, body.Length - 1);

        server.Slow = false;
        await d.RunAsync();
        Assert.Equal(body, File.ReadAllBytes(d.Destination));
        Assert.Equal($"bytes={kept}-", server.Requests[^1].Range);
    }

    [Fact]
    public async Task CancelThrowsAwayWhatArrived()
    {
        server.Slow = true;
        var d = Make();
        long got = 0;
        d.Progress = p => Interlocked.Exchange(ref got, p.Received);
        var task = d.RunAsync();
        while (Interlocked.Read(ref got) < 32 << 10) await Task.Delay(10);
        d.Cancel();
        var e = await Assert.ThrowsAsync<DownloadException>(() => task);
        Assert.Equal(DownloadFailure.Cancelled, e.Failure);
        Assert.False(File.Exists(d.PartPath));
    }

    [Fact]
    public async Task FetchChecksAgainstTheReleasesSums()
    {
        var sums = $"{FileSum.Sha256(body)}  kosmos-9.9.9-x86_64.bin\n";
        var sumsBytes = System.Text.Encoding.UTF8.GetBytes(sums);
        server.Files["SHA256SUMS"] = sumsBytes;
        server.Files["kosmos-9.9.9-x86_64.bin"] = body;
        var r = new Release("v9.9.9", KosmosVersion.Of("9.9.9"), "", "", null,
        [
            new ReleaseAsset("SHA256SUMS", sumsBytes.Length, server.Url("SHA256SUMS"), "sha256:" + FileSum.Sha256(sumsBytes)),
            new ReleaseAsset("kosmos-9.9.9-x86_64.bin", body.Length, server.Url("kosmos-9.9.9-x86_64.bin"), null),
        ]);
        var seen = new List<FetchProgress>();
        var f = new Fetch(r, dir, http) { Progress = p => { lock (seen) seen.Add(p); } };
        var files = await f.RunAsync([r.Kernel!]);
        var kernel = files["kosmos-9.9.9-x86_64.bin"];
        Assert.Equal(body, File.ReadAllBytes(kernel));
        Assert.Equal(Path.Combine(dir, "v9.9.9", "kosmos-9.9.9-x86_64.bin"), kernel);
        lock (seen) Assert.Contains(seen, p => p.File == "kosmos-9.9.9-x86_64.bin" && p.ReceivedAll == p.TotalAll);

        // Wrong on the server: thrown away, fetched once more, then refused.
        File.Delete(kernel);
        var changed = body.ToArray();
        changed[0] ^= 1;
        server.Files["kosmos-9.9.9-x86_64.bin"] = changed;
        var before = server.Requests.Count(q => q.Path.EndsWith(".bin"));
        var e = await Assert.ThrowsAsync<DownloadException>(() => new Fetch(r, dir, http).RunAsync([r.Kernel!]));
        Assert.Equal(DownloadFailure.WrongSum, e.Failure);
        Assert.Equal(2, server.Requests.Count(q => q.Path.EndsWith(".bin")) - before);
        Assert.False(File.Exists(kernel));
    }

    [Fact]
    public async Task FetchRefusesAFileWithNoSum()
    {
        server.Files["SHA256SUMS"] = "\n"u8.ToArray();
        var r = new Release("v1.0.0", KosmosVersion.Of("1.0.0"), "", "", null,
        [
            new ReleaseAsset("SHA256SUMS", 1, server.Url("SHA256SUMS"), null),
            new ReleaseAsset("kosmos-1.0.0-x86_64.bin", body.Length, server.Url("kernel.bin"), null),
        ]);
        var e = await Assert.ThrowsAsync<DownloadException>(() => new Fetch(r, dir, http).RunAsync([r.Kernel!]));
        Assert.Equal(DownloadFailure.NoSum, e.Failure);
        Assert.Equal("kosmos-1.0.0-x86_64.bin", e.FileName);
    }

    [Fact]
    public async Task FetchRefusesDigestAndSumsThatDisagree()
    {
        var sums = $"{FileSum.Sha256(body)}  kosmos-2.0.0-x86_64.bin\n";
        server.Files["SHA256SUMS"] = System.Text.Encoding.UTF8.GetBytes(sums);
        var r = new Release("v2.0.0", KosmosVersion.Of("2.0.0"), "", "", null,
        [
            new ReleaseAsset("SHA256SUMS", sums.Length, server.Url("SHA256SUMS"), null),
            new ReleaseAsset("kosmos-2.0.0-x86_64.bin", body.Length, server.Url("kernel.bin"), "sha256:" + new string('b', 64)),
        ]);
        var e = await Assert.ThrowsAsync<DownloadException>(() => new Fetch(r, dir, http).RunAsync([r.Kernel!]));
        Assert.Equal(DownloadFailure.WrongSum, e.Failure);
        Assert.DoesNotContain(server.Requests, q => q.Path == "kernel.bin");
    }
}
