// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// H3: one file downloaded, resumable, and held to its published sum.
//
// The bytes go into `<name>.part`. A `.part` already there is resumed with
// an HTTP range; a server that answers the whole file instead starts it
// again. When the last byte is in, the file's SHA-256 is compared with the
// sum the release was published with, and only a file that matches is
// renamed to its own name. One that does not is thrown away.

using System.Diagnostics;
using System.Net;
using System.Net.Http.Headers;
using System.Security.Cryptography;

namespace Kosmos.Launcher;

public sealed record DownloadProgress(long Received, long? Total, double BytesPerSecond)
{
    public double? Fraction => Total is > 0 ? Math.Min(1, (double)Received / Total.Value) : null;

    public double? SecondsLeft => Total is { } t && BytesPerSecond > 1 ? (t - Received) / BytesPerSecond : null;
}

public enum DownloadFailure { Paused, Cancelled, Server, WrongSize, WrongSum, NoSum, Stalled }

public sealed class DownloadException : Exception
{
    public DownloadFailure Failure { get; }
    public string? FileName { get; }
    public int Code { get; }

    DownloadException(DownloadFailure f, string message, string? name = null, int code = 0) : base(message)
    {
        Failure = f; FileName = name; Code = code;
    }

    public static DownloadException Paused() => new(DownloadFailure.Paused, "Paused.");
    public static DownloadException Cancelled() => new(DownloadFailure.Cancelled, "Cancelled.");
    public static DownloadException Server(int code) => new(DownloadFailure.Server, $"The server answered {code}.", code: code);
    public static DownloadException Stalled() =>
        new(DownloadFailure.Stalled, "Nothing arrived for a minute. Resume tries again from where it stopped.");
    public static DownloadException WrongSize(long expected, long got) =>
        new(DownloadFailure.WrongSize, $"The file is {got} bytes and should be {expected}.");
    public static DownloadException WrongSum(string name) =>
        new(DownloadFailure.WrongSum, $"{name} does not match the sum it was published with, so it was thrown away.", name);
    public static DownloadException NoSum(string name) =>
        new(DownloadFailure.NoSum, $"The release publishes no sum for {name}, so it cannot be checked.", name);
}

public static class FileSum
{
    /// The SHA-256 of a file, read a few megabytes at a time.
    public static string Sha256(string path)
    {
        using var f = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read, 4 << 20);
        return Convert.ToHexString(SHA256.HashData(f)).ToLowerInvariant();
    }

    public static string Sha256(byte[] data) => Convert.ToHexString(SHA256.HashData(data)).ToLowerInvariant();
}

public sealed class Download
{
    public Uri Url { get; }
    public string Destination { get; }
    public long? ExpectedSize { get; }
    public string Sha256 { get; }
    public Action<DownloadProgress>? Progress { get; set; }
    public string PartPath => Destination + ".part";

    readonly HttpClient http;
    readonly object gate = new();
    CancellationTokenSource? running;
    DownloadFailure? stopReason;
    bool busy;

    /// How long without a byte before a transfer is given up as stalled.
    public TimeSpan StallAfter { get; init; } = TimeSpan.FromSeconds(60);

    public Download(Uri url, string destination, long? expectedSize, string sha256, HttpClient? client = null)
    {
        Url = url;
        Destination = destination;
        ExpectedSize = expectedSize;
        Sha256 = sha256.ToLowerInvariant();
        http = client ?? Http.Shared;
    }

    /// Downloads, checks, and leaves the file at Destination. A file
    /// already there with the right sum is not downloaded again.
    public async Task RunAsync(CancellationToken outer = default)
    {
        lock (gate) { stopReason = null; busy = true; }
        try
        {
            await Task.Run(() => RunInner(outer), CancellationToken.None);
        }
        finally
        {
            DownloadFailure? why;
            lock (gate) { busy = false; why = stopReason; }
            if (why == DownloadFailure.Cancelled) TryDelete(PartPath);
        }
    }

    async Task RunInner(CancellationToken outer)
    {
        if (File.Exists(Destination) && FileSum.Sha256(Destination) == Sha256)
        {
            Progress?.Invoke(new DownloadProgress(ExpectedSize ?? new FileInfo(Destination).Length, ExpectedSize, 0));
            return;
        }
        Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(Destination))!);

        var offset = File.Exists(PartPath) ? new FileInfo(PartPath).Length : 0;
        if (ExpectedSize is { } e && offset > e) { File.Delete(PartPath); offset = 0; }
        if (!File.Exists(PartPath)) File.Create(PartPath).Dispose();

        if (ExpectedSize is null || offset < ExpectedSize) await Transfer(offset, outer);
        Finish();
    }

    /// Stops and keeps what has arrived, for RunAsync to resume.
    public void Pause() => Stop(DownloadFailure.Paused);

    /// Stops and throws away what has arrived.
    public void Cancel()
    {
        bool wasBusy;
        lock (gate) wasBusy = busy;
        Stop(DownloadFailure.Cancelled);
        if (!wasBusy) TryDelete(PartPath);
    }

    void Stop(DownloadFailure why)
    {
        CancellationTokenSource? c;
        lock (gate) { stopReason = why; c = running; }
        try { c?.Cancel(); } catch (ObjectDisposedException) { }
    }

    async Task Transfer(long offset, CancellationToken outer)
    {
        using var cts = CancellationTokenSource.CreateLinkedTokenSource(outer);
        lock (gate)
        {
            if (stopReason is { } why) throw Stopped(why);
            running = cts;
        }
        var clock = Stopwatch.StartNew();
        var startOffset = offset;
        long received = offset;
        long? total = ExpectedSize;
        var lastReport = TimeSpan.FromSeconds(-1);
        try
        {
            using var req = new HttpRequestMessage(HttpMethod.Get, Url);
            if (offset > 0) req.Headers.Range = new RangeHeaderValue(offset, null);
            using var response = await http.SendAsync(req, HttpCompletionOption.ResponseHeadersRead, cts.Token);
            var code = (int)response.StatusCode;
            FileStream file;
            switch (response.StatusCode)
            {
                case HttpStatusCode.PartialContent:
                    file = new FileStream(PartPath, FileMode.Open, FileAccess.Write, FileShare.Read, 1 << 20);
                    file.SetLength(offset);
                    file.Position = offset;
                    if (response.Content.Headers.ContentLength is { } len) total = offset + len;
                    break;
                case HttpStatusCode.OK:
                    // The whole file, whatever was asked for: start again.
                    file = new FileStream(PartPath, FileMode.Create, FileAccess.Write, FileShare.Read, 1 << 20);
                    startOffset = 0;
                    received = 0;
                    if (response.Content.Headers.ContentLength is { } whole) total = whole;
                    break;
                case HttpStatusCode.RequestedRangeNotSatisfiable:
                    // Nothing after the offset: what is there is the whole
                    // file, and the sum decides whether it is the right one.
                    return;
                default:
                    throw DownloadException.Server(code);
            }
            using (file)
            {
                await using var body = await response.Content.ReadAsStreamAsync(cts.Token);
                var buffer = new byte[256 << 10];
                while (true)
                {
                    using var stall = CancellationTokenSource.CreateLinkedTokenSource(cts.Token);
                    stall.CancelAfter(StallAfter);
                    int n;
                    try { n = await body.ReadAsync(buffer, stall.Token); }
                    catch (OperationCanceledException) when (!cts.IsCancellationRequested)
                    {
                        throw DownloadException.Stalled();
                    }
                    if (n == 0) break;
                    await file.WriteAsync(buffer.AsMemory(0, n), cts.Token);
                    received += n;
                    var now = clock.Elapsed;
                    if (now - lastReport > TimeSpan.FromMilliseconds(100))
                    {
                        lastReport = now;
                        Report(received, total, startOffset, clock.Elapsed);
                    }
                }
            }
        }
        catch (Exception e) when (e is OperationCanceledException or HttpRequestException or IOException)
        {
            DownloadFailure? why;
            lock (gate) why = stopReason;
            if (why is { } w) throw Stopped(w);
            throw;
        }
        finally
        {
            lock (gate) running = null;
        }
    }

    void Report(long received, long? total, long startOffset, TimeSpan elapsed)
    {
        var rate = elapsed.TotalSeconds > 0.2 ? (received - startOffset) / elapsed.TotalSeconds : 0;
        Progress?.Invoke(new DownloadProgress(received, total ?? ExpectedSize, rate));
    }

    void Finish()
    {
        var size = new FileInfo(PartPath).Length;
        if (ExpectedSize is { } e && size != e) throw DownloadException.WrongSize(e, size);
        if (FileSum.Sha256(PartPath) != Sha256)
        {
            TryDelete(PartPath);
            throw DownloadException.WrongSum(Path.GetFileName(Destination));
        }
        File.Move(PartPath, Destination, overwrite: true);
        Progress?.Invoke(new DownloadProgress(size, size, 0));
    }

    static DownloadException Stopped(DownloadFailure why) =>
        why == DownloadFailure.Cancelled ? DownloadException.Cancelled() : DownloadException.Paused();

    static void TryDelete(string path)
    {
        try { File.Delete(path); } catch { }
    }
}
