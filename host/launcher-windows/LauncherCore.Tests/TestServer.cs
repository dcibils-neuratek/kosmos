// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// A small HTTP server on 127.0.0.1 for the download tests, the Mac tests'
// TestServer.swift in C#: GET only, with ranges, and able to ignore them,
// send a file on from another address as GitHub does, or send slowly
// enough to be paused.

using System.Net;
using System.Net.Sockets;
using System.Text;

namespace Kosmos.Launcher.Tests;

public sealed class TestServer : IDisposable
{
    public sealed record Seen(string Path, string? Range);

    readonly TcpListener listener;
    readonly object gate = new();
    readonly List<Seen> seen = [];
    readonly CancellationTokenSource stop = new();

    public Dictionary<string, byte[]> Files { get; } = [];
    /// path -> the path it is sent on to, with a 302.
    public Dictionary<string, string> Redirects { get; } = [];
    public volatile bool HonourRanges = true;
    public volatile bool Slow;
    public int Port { get; }

    public TestServer()
    {
        listener = new TcpListener(IPAddress.Loopback, 0);
        listener.Start();
        Port = ((IPEndPoint)listener.LocalEndpoint).Port;
        _ = Task.Run(Loop);
    }

    public Uri Url(string path) => new($"http://127.0.0.1:{Port}/{path}");

    public List<Seen> Requests { get { lock (gate) return seen.ToList(); } }

    public void Dispose()
    {
        stop.Cancel();
        listener.Stop();
    }

    async Task Loop()
    {
        while (!stop.IsCancellationRequested)
        {
            TcpClient c;
            try { c = await listener.AcceptTcpClientAsync(stop.Token); } catch { return; }
            _ = Task.Run(() => Serve(c));
        }
    }

    async Task Serve(TcpClient c)
    {
        using var _ = c;
        try
        {
            var s = c.GetStream();
            var reader = new StreamReader(s, Encoding.ASCII);
            var first = await reader.ReadLineAsync();
            if (first is null) return;
            string? range = null;
            string? line;
            while (!string.IsNullOrEmpty(line = await reader.ReadLineAsync()))
                if (line.StartsWith("Range:", StringComparison.OrdinalIgnoreCase)) range = line[6..].Trim();
            var path = first.Split(' ')[1].TrimStart('/');

            if (Redirects.TryGetValue(path, out var to))
            {
                await Write(s, $"HTTP/1.1 302 Found\r\nLocation: {Url(to)}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
                return;
            }
            lock (gate) seen.Add(new Seen(path, range));
            if (!Files.TryGetValue(path, out var body))
            {
                await Write(s, "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
                return;
            }
            var from = 0;
            var status = "200 OK";
            var extra = "";
            if (range is not null && HonourRanges && range.StartsWith("bytes=") && range.EndsWith('-'))
            {
                from = int.Parse(range[6..^1]);
                if (from >= body.Length)
                {
                    await Write(s, $"HTTP/1.1 416 Range Not Satisfiable\r\nContent-Range: bytes */{body.Length}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
                    return;
                }
                status = "206 Partial Content";
                extra = $"Content-Range: bytes {from}-{body.Length - 1}/{body.Length}\r\n";
            }
            await Write(s, $"HTTP/1.1 {status}\r\nContent-Length: {body.Length - from}\r\n{extra}Content-Type: application/octet-stream\r\nConnection: close\r\n\r\n");
            for (var at = from; at < body.Length;)
            {
                var n = Math.Min(Slow ? 16 << 10 : 1 << 20, body.Length - at);
                await s.WriteAsync(body.AsMemory(at, n));
                at += n;
                if (Slow) await Task.Delay(20);
            }
        }
        catch (IOException) { }
        catch (SocketException) { }
    }

    static Task Write(Stream s, string head) => s.WriteAsync(Encoding.ASCII.GetBytes(head)).AsTask();
}
