// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// QEMU's machine protocol, a line of JSON each way, on a TCP port of
// 127.0.0.1 - QEMU's documented `-qmp tcp:localhost:4444,server=on,wait=off`
// form. The Mac uses a Unix socket; on Windows TCP is the form every QEMU
// build takes. The launcher uses three commands: `screendump` for the
// picture in the machine list, `system_powerdown` for Stop, and `quit`
// when Kosmos has not powered off in time.
//
// The port is one Windows has just handed out and taken back, so another
// program could take it in between; QEMU then fails to start and says so
// in the log, and the next Start picks another.

using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Kosmos.Launcher;

public sealed class QmpException(string message) : Exception(message)
{
    public static QmpException CannotConnect(string why) => new($"QEMU's control port did not answer: {why}");
    public static QmpException Closed() => new("QEMU closed its control port.");
    public static QmpException Refused(string why) => new($"QEMU refused: {why}");
}

public sealed class QmpClient : IDisposable
{
    TcpClient? client;
    StreamReader? reader;
    NetworkStream? stream;
    readonly object gate = new();

    /// A port on 127.0.0.1 nothing is listening on, this moment.
    public static int FreePort()
    {
        var l = new TcpListener(IPAddress.Loopback, 0);
        l.Start();
        var port = ((IPEndPoint)l.LocalEndpoint).Port;
        l.Stop();
        return port;
    }

    public bool IsConnected { get { lock (gate) return client is { Connected: true }; } }

    /// Connects, reads QEMU's greeting and leaves capability negotiation.
    /// QEMU opens the port a moment after it starts, so this tries until
    /// `timeout`, or until `giveUp` says the QEMU it was for has gone.
    public void Connect(int port, TimeSpan timeout, Func<bool>? giveUp = null)
    {
        var deadline = DateTime.UtcNow + timeout;
        var last = "nothing listening";
        while (DateTime.UtcNow < deadline)
        {
            if (giveUp?.Invoke() == true) throw QmpException.CannotConnect("QEMU has ended");
            var c = new TcpClient();
            try
            {
                c.Connect(IPAddress.Loopback, port);
                c.ReceiveTimeout = 20_000;
                c.SendTimeout = 20_000;
                lock (gate)
                {
                    client = c;
                    stream = c.GetStream();
                    reader = new StreamReader(stream, new UTF8Encoding(false));
                }
                ReadMessage();                     // {"QMP": {...}}
                Execute("qmp_capabilities");
                return;
            }
            catch (SocketException e)
            {
                last = e.Message;
                c.Dispose();
                Thread.Sleep(100);
            }
        }
        throw QmpException.CannotConnect(last);
    }

    public void Dispose()
    {
        lock (gate)
        {
            reader?.Dispose();
            client?.Dispose();
            client = null; reader = null; stream = null;
        }
    }

    /// Sends a command and returns its `return`, skipping the events QEMU
    /// sends in between.
    public JsonNode? Execute(string command, JsonObject? arguments = null)
    {
        lock (gate)
        {
            if (stream is null) throw QmpException.Closed();
            var message = new JsonObject { ["execute"] = command };
            if (arguments is not null) message["arguments"] = arguments;
            var bytes = Encoding.UTF8.GetBytes(message.ToJsonString() + "\n");
            try { stream.Write(bytes); } catch (IOException) { throw QmpException.Closed(); }
            while (true)
            {
                var m = ReadLocked();
                if (m.ContainsKey("return")) return m["return"];
                if (m["error"] is JsonObject e) throw QmpException.Refused(e["desc"]?.GetValue<string>() ?? e.ToJsonString());
                // An event: {"event": ...}. Not ours to answer.
            }
        }
    }

    JsonObject ReadMessage() { lock (gate) return ReadLocked(); }

    JsonObject ReadLocked()
    {
        while (true)
        {
            string? line;
            try { line = reader?.ReadLine(); } catch (IOException) { throw QmpException.Closed(); }
            if (line is null) throw QmpException.Closed();
            if (line.Length == 0) continue;
            try { if (JsonNode.Parse(line) is JsonObject o) return o; } catch (JsonException) { }
        }
    }
}
