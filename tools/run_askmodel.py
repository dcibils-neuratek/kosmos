#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""An answer read as it arrives, from any model (`docs/xavierclient.md`, L1 and L2).

A server on this machine sends events the way a model service does, in pieces
cut anywhere: `http.lua`'s `on_part` and `sse.lua` have to give each event as it
comes, whole. It also refuses, stops half way, goes quiet, and never ends, so a
refusal's words, a cut answer, a wait and a stop are each checked. Then
`askmodel.lua` asks a model on the disk, waited for and in a worker, and is stopped.

Last, the services: Anthropic, OpenAI, OpenRouter and another address, each stood in
for here by a stream in the shape its documents give, in the same awkward pieces.
What was sent is checked - the key's header, the turns - and what came back: the
words, the thinking, the tokens and cost, the end, a refusal, and a failure half way.
No service is called.

Usage: run_askmodel.py IMAGE
"""

import http.server
import json
import os
import re
import subprocess
import sys
import threading
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import run_servers as S                                     # noqa: E402
import scratch                                              # noqa: E402

MODEL = "tiny-phi2.Q4_0.gguf"
EVENTS = ['{"n":%d,"text":"caf\u00e9 %d"}' % (n, n) for n in range(12)]
STREAM = (": waiting\r\n\r\n" + "".join("event: part\r\ndata: %s\r\n\r\n" % e for e in EVENTS)
          + "data: [DONE]\n\n").encode()
SAID = "that key is not one this service knows"

# What each request to the server ended as, and what a service was sent.
ended = {}
sent = {}

KEY = "test-key-for-this-suite"
TURNS = [("you", "what is a kernel"), ("model", "the middle"), ("you", "of what")]


def events(*all_of_them, named=True):
    """Events as a service writes them, their type as their name too."""
    return "".join(("event: %s\n" % e["type"] if named else "") + "data: %s\n\n" % json.dumps(e, ensure_ascii=False)
                   for e in all_of_them)


def chunk(more=None, **delta):
    e = {"id": "gen-1", "object": "chat.completion.chunk", "choices": [{"index": 0, "delta": delta, "finish_reason": None}]}
    if more:
        e["choices"][0]["finish_reason"] = more
    return e


def anthropic(*rest, stop="end_turn"):
    return events({"type": "message_start", "message": {"id": "msg_1", "role": "assistant", "content": [],
                                                        "usage": {"input_tokens": 25, "output_tokens": 1}}},
                  {"type": "content_block_start", "index": 0, "content_block": {"type": "thinking", "thinking": ""}},
                  {"type": "ping"},
                  {"type": "content_block_delta", "index": 0, "delta": {"type": "thinking_delta", "thinking": "A system."}},
                  {"type": "content_block_delta", "index": 0, "delta": {"type": "signature_delta", "signature": "EqQB"}},
                  {"type": "content_block_stop", "index": 0},
                  {"type": "content_block_start", "index": 1, "content_block": {"type": "text", "text": ""}},
                  {"type": "content_block_delta", "index": 1, "delta": {"type": "text_delta", "text": "Of the "}},
                  {"type": "content_block_delta", "index": 1, "delta": {"type": "text_delta", "text": "syst\u00e8me."}},
                  *(rest or ({"type": "content_block_stop", "index": 1},
                             {"type": "message_delta", "delta": {"stop_reason": stop, "stop_sequence": None},
                              "usage": {"output_tokens": 15}},
                             {"type": "message_stop"})))


def openai(last):
    return events({"type": "response.created", "response": {"id": "resp_1", "status": "in_progress"}},
                  {"type": "response.output_text.delta", "item_id": "msg_1", "delta": "Of the "},
                  {"type": "response.output_text.delta", "item_id": "msg_1", "delta": "syst\u00e8me."},
                  {"type": "response.output_text.done", "item_id": "msg_1", "text": "Of the syst\u00e8me."}, last)


def completions(*last, done=True):
    return (": OPENROUTER PROCESSING\n\n" + events(chunk(role="assistant", content=""), chunk(reasoning="A system."),
            chunk(content="Of the "), chunk(content="syst\u00e8me."), *last, named=False) + ("data: [DONE]\n\n" if done else ""))


USAGE = {"prompt_tokens": 25, "completion_tokens": 15, "total_tokens": 40}
SPEND = {"id": "gen-1", "choices": [], "usage": dict(USAGE, cost=0.00042)}
# By the model asked for: what the service answers, or a status and why.
ANSWERS = {
    "anthropic": {"good": anthropic(), "long": anthropic(stop="max_tokens"),
                  "fails": anthropic({"type": "error", "error": {"type": "overloaded_error", "message": "Overloaded"}})},
    "openai": {"good": openai({"type": "response.completed", "response": {"id": "resp_1", "status": "completed",
                               "usage": {"input_tokens": 25, "output_tokens": 15}}}),
               "long": openai({"type": "response.incomplete", "response": {"id": "resp_1", "status": "incomplete",
                               "incomplete_details": {"reason": "max_output_tokens"}}}),
               "fails": openai({"type": "response.failed", "response": {"id": "resp_1", "status": "failed",
                                "error": {"code": "server_error", "message": "Overloaded"}}})},
    "openrouter": {"good": completions(chunk(more="stop"), SPEND), "long": completions(chunk(more="length")),
                   "fails": completions({"error": {"code": 502, "message": "Overloaded"},
                                         "choices": [{"index": 0, "delta": {"content": ""}, "finish_reason": "error"}]}, done=False)},
    "other": {"good": completions(chunk(more="stop"), done=False), "long": completions(chunk(more="length")),
              "fails": completions({"error": {"message": "Overloaded"}}, done=False)},
}
LISTS = {
    "anthropic": [{"type": "model", "id": "good", "display_name": "Good 5"}],
    "openai": [{"id": "good", "object": "model", "created": 1, "owned_by": "openai"}],
    "openrouter": [{"id": "good", "name": "Acme: Good 5", "context_length": 200000,
                    "pricing": {"prompt": "0.000003", "completion": "0.000015"}}],
    "other": [{"id": "good", "object": "model"}],
}
LISTED = {"anthropic": "Good 5", "openai": "good", "openrouter": "Acme: Good 5", "other": "good"}
PATHS = {"anthropic": "/v1/messages", "openai": "/v1/responses", "openrouter": "/chat/completions", "other": "/chat/completions"}


class Service(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *_):
        pass

    def head(self, status, *more):
        self.send_response(status)
        for name, value in more:
            self.send_header(name, value)
        self.end_headers()

    def piece(self, data):
        self.wfile.write(b"%x\r\n%s\r\n" % (len(data), data))
        self.wfile.flush()

    def pieces(self, data):
        at, step = 0, 0
        while at < len(data):
            size = (1, 7, 2, 90, 3)[step % 5]
            self.piece(data[at:at + size])
            at, step = at + size, step + 1
        self.wfile.write(b"0\r\n\r\n")

    def told(self, status, value):
        text = json.dumps(value).encode()
        self.head(status, ("Content-Length", str(len(text))), ("Content-Type", "application/json"))
        self.wfile.write(text)

    def do_GET(self):
        name = self.path.split("/")[1]
        sent[name + " list"] = dict(self.headers)
        self.told(200, {"object": "list", "data": LISTS[name]})

    def service(self, name, body):
        asked = json.loads(body)
        sent[name] = {"path": self.path, "headers": {k.lower(): v for k, v in self.headers.items()}, "body": asked}
        if asked["model"] == "refused":
            return self.told(401, {"error": {"type": "authentication_error", "message": SAID}})
        self.head(200, ("Transfer-Encoding", "chunked"), ("Content-Type", "text/event-stream"))
        self.pieces(ANSWERS[name][asked["model"]].encode())

    def do_POST(self):
        body = self.rfile.read(int(self.headers["Content-Length"]))
        chunked = ("Transfer-Encoding", "chunked")
        if self.path.split("/")[1] in ANSWERS:
            return self.service(self.path.split("/")[1], body)
        try:
            if self.path == "/refuse":
                text = ('{"error":{"message":"%s"}}' % SAID).encode()
                self.head(401, ("Content-Length", str(len(text))))
                self.wfile.write(text)
            elif self.path == "/plain":           # to the close, in one go
                self.head(200, ("Connection", "close"))
                self.wfile.write(STREAM)
                self.close_connection = True
            elif self.path == "/forever":
                self.head(200, chunked)
                while True:
                    self.piece(b"data: more\n\n")
                    time.sleep(0.05)
            else:                                 # /pieces, /quiet, /cut
                self.head(200, chunked)
                at, step = 0, 0
                while at < len(STREAM):
                    size = (1, 7, 2, 40, 3)[step % 5]
                    self.piece(STREAM[at:at + size])
                    at, step = at + size, step + 1
                    time.sleep(0.03)
                    if self.path == "/quiet" and step == 10:
                        time.sleep(5)
                    if self.path == "/cut" and at > len(STREAM) // 2:
                        self.close_connection = True
                        return
                self.wfile.write(b"0\r\n\r\n")
            ended[self.path] = body
        except OSError:
            ended[self.path] = "let go"


STREAM_LUA = '''
local http = use("/Kosmos/Libraries/http.lua")
local sse = use("/Kosmos/Libraries/sse.lua")
local hz = (fs.read("/Devices/cpu") or {}).counter_hz
local address, quiet, most = args:match("^(%S+)%s*(%S*)%s*(%S*)")
most = tonumber(most)
local n, first, parts, t0 = 0, nil, 0, sys.ticks()
local s = sse.new(function(data, name)
  n = n + 1
  first = first or (sys.ticks() - t0) * 1000 // hz
  if n <= 2 or data == "[DONE]" then print("EVENT", name, data) end
end)
local reply, why, how = http.post(address, "{}", {
  type = "application/json", quiet = tonumber(quiet),
  on_part = function(text) parts = parts + 1; s:feed(text) end,
  stopped = function() return most and n >= most end })
local ms = (sys.ticks() - t0) * 1000 // hz
print(("RESULT events %d first %s parts %d all %d short %s stopped %s"):format(n, tostring(first), parts, ms,
      tostring(how.short ~= nil), tostring(how.stopped)))
print("REPLY", reply and select(3, http.parse(reply)), why)
'''

ASK_LUA = '''
local askmodel = use("/Kosmos/Libraries/askmodel.lua")
local how = args
for _, m in ipairs(askmodel.list{ service = "here" }) do print("MODEL", m.id, m.name) end
local q = { service = how == "nowhere" and "nowhere" or "here", model = how == "missing" and "none.gguf" or "%s",
            tokens = (how == "stop" or how == "quit") and 200 or 24, seed = 7, turns = {} }
if how == "long" then
  for i = 1, 6 do
    q.turns[#q.turns + 1] = { who = "you", text = ("go "):rep(40) }
    q.turns[#q.turns + 1] = { who = "model", text = "on" }
  end
end
q.turns[#q.turns + 1] = { who = "you", text = "what is a kernel" }
local words, texts = {}, 0
local function say(e)
  if e.kind == "text" then
    words[#words + 1], texts = e.text, texts + 1
  else
    print("SAID", e.kind, tostring(e.why or e.written or e.turns))
  end
end
if how == "worker" or how == "stop" or how == "quit" then
  local a = assert(askmodel.start(q))
  while not a.over do
    local e = a:take()
    if e then say(e) else sys.sleep(2) end
    if how == "quit" and texts >= 3 then print("SAID", "gone") sys.exit(0) end
    if how == "stop" and texts >= 3 then a:stop() print("SAID", "let go") end
  end
else
  askmodel.ask(q, say)
end
print("TEXTS", texts, #table.concat(words))
''' % MODEL


SERVICE_LUA = '''
local askmodel = use("/Kosmos/Libraries/askmodel.lua")
local service, address = args:match("^(%%S+) (%%S+)")
local q = { service = service, address = address, key = "%s", before = "Be brief.", tokens = 300, turns = {%s} }
local list, why = askmodel.list(q)
for _, m in ipairs(list or {}) do print("MODEL", m.id, m.name, tostring(m.reading), tostring(m.writing), tostring(m.holds)) end
if not list then print("NOLIST", why) end
for _, model in ipairs{ "good", "long", "fails", "refused" } do
  local text, thought, cost, last = "", "", "none", nil
  q.model = model
  askmodel.ask(q, function(e)
    if e.kind == "text" then text = text .. e.text
    elseif e.kind == "thinking" then thought = thought .. e.text
    elseif e.kind == "cost" then cost = ("%%s in %%s out %%s"):format(e.read, e.written, tostring(e.usd))
    else last = (last and last .. "+" or "") .. e.kind .. " " .. e.why end
  end)
  print("ASKED", model, "[" .. text .. "]", "[" .. thought .. "]", cost, last)
end
''' % (KEY, ", ".join('{ who = "%s", text = "%s" }' % t for t in TURNS))


def main():
    image = sys.argv[1]
    model = os.path.join(ROOT, "build", "models", MODEL)
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Service)
    server.daemon_threads = True
    server.handle_error = lambda *_: None        # a reset is what a stop looks like here
    threading.Thread(target=server.serve_forever, daemon=True).start()
    here = "http://10.0.2.2:%d" % server.server_port
    telnet = scratch.port()
    work = scratch.directory("askmodel")
    disk = os.path.join(work, "disk.img")
    subprocess.run([os.path.join(ROOT, "build", "host", "lua"), os.path.join(HERE, "kfs.lua"), "create", disk, "32",
                    model + ":/Home/Models/" + MODEL], check=True, capture_output=True, cwd=ROOT)
    guest = S.boot(image, telnet, scratch.port(), extra=["-drive", "file=%s,format=raw,if=none,id=disk" % disk,
                                                         "-device", "virtio-blk-pci,drive=disk"])
    fails, passed = [], 0

    def check(ok, what):
        nonlocal passed
        if ok:
            passed += 1
        else:
            fails.append(what)
            print("  FAIL  " + what, flush=True)

    try:
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)
        session.put(STREAM_LUA.encode(), "/Temporary/stream.lua")
        session.put(ASK_LUA.encode(), "/Temporary/ask.lua")

        def stream(path, more=""):
            out = session.run("/Temporary/stream.lua %s%s %s" % (here, path, more)).decode("utf-8", "replace")
            m = re.search(r"RESULT events (\d+) first (\S+) parts (\d+) all (\d+) short (\S+) stopped (\S+)", out)
            return out, m and m.groups()

        for path in ("/pieces", "/plain"):
            out, r = stream(path)
            check(r and r[0] == "13", "%s gave %s events of 13: %s" % (path, r and r[0], out[-400:]))
            check("part\t" + EVENTS[1] in out and "message\t[DONE]" in out, "%s's events are not as sent: %s" % (path, out[-400:]))
            if path == "/pieces" and r:
                check(int(r[1]) < int(r[3]) / 3 and int(r[2]) > 13,
                      "the first event came at %s ms of %s, in %s parts" % (r[1], r[3], r[2]))
                check(r[4] == "false", "a whole answer is said to be cut short")

        out, r = stream("/quiet", "2")
        check(r and r[4] == "true" and int(r[3]) < 4500, "two quiet seconds allowed, and it waited: %s" % (r,))
        out, r = stream("/quiet", "9")
        check(r and r[0] == "13", "nine quiet seconds allowed, and it gave up: %s" % (r,))
        out, r = stream("/cut")
        check(r and r[4] == "true" and 3 <= int(r[0]) < 13, "an answer cut half way is not said to be: %s" % (r,))
        out, r = stream("/refuse")
        check(r and r[2] == "0" and SAID in out, "a refusal's words did not come back: %s" % out[-300:])
        out, r = stream("/forever", "2 5")
        check(r and r[5] == "true" and int(r[0]) < 9, "a stream was not stopped: %s" % (r,))
        end = time.time() + 5
        while "/forever" not in ended and time.time() < end:
            time.sleep(0.1)
        check(ended.get("/forever") == "let go", "the server was not let go of")

        # The services.
        session.put(SERVICE_LUA.encode(), "/Temporary/service.lua")
        for name in ANSWERS:
            out = session.run("/Temporary/service.lua %s %s/%s" % (name, here, name)).decode("utf-8", "replace")
            thought = "" if name == "openai" else "A system."
            cost = {"openrouter": "25 in 15 out 0.00042", "other": "none"}.get(name, "25 in 15 out nil")
            good = "ASKED\tgood\t[Of the syst\u00e8me.]\t[%s]\t%s\tdone end" % (thought, cost)
            check("MODEL\tgood\t%s\t" % LISTED[name] in out, "%s: the models are not listed: %s" % (name, out[:300]))
            check(good in out, "%s: a good answer is %s" % (name, re.findall("ASKED\tgood.*", out) or out[-400:]))
            check(re.search(r"ASKED\tlong\t\[Of the .*\tdone length", out), "%s: the limit is %s" % (name, re.findall("ASKED\tlong.*", out)))
            check(re.search(r"ASKED\tfails\t\[Of the .*\tfailed Overloaded", out), "%s: a failure half way is %s" % (name, re.findall("ASKED\tfails.*", out)))
            check(re.search(r"ASKED\trefused\t\[\]\t\[\]\tnone\tfailed the service refused the key: " + SAID, out),
                  "%s: a refused key is %s" % (name, re.findall("ASKED\trefused.*", out)))
            got = sent.get(name) or {"path": "", "headers": {}, "body": {}}
            body = got["body"]
            key = got["headers"].get("x-api-key") if name == "anthropic" else got["headers"].get("authorization")
            check(key == (KEY if name == "anthropic" else "Bearer " + KEY), "%s: the key went as %r" % (name, key))
            check(got["path"] == "/%s%s" % (name, PATHS[name]) and body.get("stream") is True, "%s was asked at %s" % (name, got["path"]))
            turns = [(m["role"], m["content"]) for m in body.get("messages") or body.get("input") or []]
            want = [("user" if who == "you" else "assistant", text) for who, text in TURNS]
            before = body.get("system") or body.get("instructions")
            if name in ("openrouter", "other"):
                want, before = [("system", "Be brief.")] + want, "Be brief."
            check(turns == want and before == "Be brief.", "%s was sent %s" % (name, turns))
        check("\t3.0\t15.0\t200000" in session.run("/Temporary/service.lua openrouter %s/openrouter" % here).decode("utf-8", "replace"),
              "OpenRouter's prices are not dollars a million")
        check(sent["openrouter"]["body"].get("provider") == {"data_collection": "deny", "zdr": True},
              "OpenRouter was not asked for companies that keep nothing")
        check(sent["openai"]["body"].get("store") is False, "OpenAI was not asked to keep nothing")
        check(KEY not in guest.seen, "the key is in the log")

        # This computer's models.
        def ask(how):
            return session.run("/Temporary/ask.lua " + how).decode("utf-8", "replace")

        for how in ("here", "worker"):
            out = ask(how)
            check("MODEL\t%s\t%s" % (MODEL, MODEL[:-5]) in out, "the model is not listed: %s" % out[-300:])
            m = re.search(r"TEXTS\t(\d+)\t(\d+)", out)
            print("%s: the answer came in %s parts" % (how, m and m.group(1)))
            check(m and int(m.group(1)) >= 5, "%s: the answer did not come in parts: %s" % (how, out[-300:]))
            check(re.search(r"SAID\tcost\t\d+", out) and len(re.findall(r"SAID\t(?:done|failed)", out)) == 1,
                  "%s: no cost, or not one end: %s" % (how, out[-300:]))
        check("SAID\tshortened\t" in ask("long"), "a conversation too long was not shortened")
        out = ask("missing")
        check("SAID\tfailed\tthere is no such model" in out, "a model not there says %s" % out[-300:])
        check("SAID\tfailed\tKosmos has no way to ask nowhere" in ask("nowhere"), "a service not there is not said")
        t0 = time.time()
        out = ask("stop")
        check("let go" in out and "SAID\tdone" not in out, "an answer was not stopped: %s" % out[-300:])
        out = ask("here")
        check("SAID\tdone" in out, "after a stop the next question was not answered: %s" % out[-300:])
        # A program that ends in the middle of its answer leaves the server free.
        out = ask("quit")
        check("SAID\tgone" in out, "a program did not end in its answer: %s" % out[-300:])
        out = ask("here")
        check("SAID\tdone" in out, "after its asker ended, the server would not take a question: %s" % out[-300:])
    finally:
        if fails:
            print("\n".join(l for l in guest.seen.splitlines() if re.search(r"llm|error|\.lua:", l))[-2500:])
        guest.close()

    if fails:
        print("FAIL: %d of %d checks on an answer as it arrives" % (len(fails), passed + len(fails)))
        return 1

    print("PASS: %d checks on an answer as it arrives (a stream in pieces, to the close, quiet, cut, refused and "
          "stopped; Anthropic, OpenAI, OpenRouter and another address stood in for; a model on this computer, waited for, in a worker, shortened and stopped)" % passed)
    return 0


if __name__ == "__main__":
    sys.exit(main())
