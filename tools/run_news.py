#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""News's background half, `newsd`, against feeds served from this Mac
(`docs/news.md`, N2; the suite `x86-news`).

`tools/newspeer.py` serves four invented publications in the four formats
- The Harbour Light (RSS 2.0), Meridian Post (Atom), Circuit Weekly (JSON
Feed), Science Letters (RSS 1.0) - and six slow feeds, a second and a half
each, reached from the guest at 10.0.2.2. The machine boots to its prompt
with the network and a `/Home/News/Following.opml` already naming nine
channels, The Harbour Light at an address that answers 301. `newsd &` is
started as News will start it, and a script at the prompt
(`/Home/newscheck.lua`) asks `/Running/newsd` what a window would ask:

  1. **The first look**: all nine looked at, **eight at a time** - the peer
     sees eight requests at once and never nine - each feed in its format
     read into its stories file, the 301 followed and the stored address
     moved, in `Following.opml` too.
  2. **The second look asks only for what changed**: every feed asked again
     with the `If-None-Match` its server sent, and every one answered 304
     with no body.
  3. **A new item**: the peer adds one to Meridian Post, a look, and it is
     in Meridian Post's stories file, the others untouched.
  4. **A failure moves the next look out**: Circuit Weekly answers 500; its
     failures count one, its next look is twice the half hour, and its
     stories are kept.
  5. **Following and unfollowing** through `/Running/newsd`: Science
     Letters followed, looked at at once and in `Following.opml`; a slow
     feed unfollowed, gone from the list and its files removed.
  6. **Told, not looked for**: a watch with an endpoint, an item added to
     The Harbour Light, a look - and the script is pulsed.

Its control is `--ignore-etag`: the peer sends the whole feed every time,
and check 2 fails on the bodies it counts.

Usage: run_news.py IMAGE [--ignore-etag]
"""

import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import newspeer                                             # noqa: E402
import scratch                                              # noqa: E402

SLOW = 6
HALF_HOUR = 1800

FIRST = ["moved/harbour.xml", "feeds/meridian.atom", "feeds/circuit.json"] + \
    ["feeds/slow%d.xml" % n for n in range(1, SLOW + 1)]

CHECK = r'''
local what = tostring(args or ""):match("%S+") or ""
local arg2 = tostring(args or ""):match("%S+%s+(%S+)")
local counter_hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000
local hz = (sys.info() or {}).tick_hz or 250

local function say(...) print("N " .. table.concat({ ... }, " ")) end
local function ask(req, pass)
  local ok, r = pcall(fs.send, "/Running/newsd", req, pass)
  if ok and type(r) == "table" then return r end
  return { ok = false, why = tostring(r) }
end
local function all()
  local out, from, top = {}, 1, nil
  repeat
    local r = ask{ type = "status", from = from }
    top = r
    for _, c in ipairs(r.channels or {}) do out[#out + 1] = c end
    from = r.more
  until not from
  return out, top
end
local function until_(seconds, test)
  local deadline = sys.ticks() + seconds * counter_hz
  while sys.ticks() < deadline do
    local v = test()
    if v then return v end
    sys.sleep(math.max(1, hz // 10))
  end
end
local function looked(n)
  return until_(60, function()
    local _, top = all()
    return top.looks and top.looks >= n and not top.looking and top
  end)
end
local function count(text, s)
  local n, at = 0, 1
  while true do
    local a, b = text:find(s, at, true)
    if not a then return n end
    n, at = n + 1, b + 1
  end
end

if what == "status" then
  looked(tonumber(arg2) or 1)
  local list, top = all()
  say("looks", tostring(top.looks), tostring(top.total))
  for _, c in ipairs(list) do
    local file = fs.read("/Home/News/Stories/" .. c.id)
    say("ch", c.id, tostring(c.failures), tostring(c.stories), tostring(c.next), c.address,
        tostring(c.etag ~= nil), tostring(type(file) == "string" and #file or -1))
  end
  local opml = fs.read("/Home/News/Following.opml")
  opml = type(opml) == "string" and opml or ""
  say("opml", tostring(count(opml, "<outline ")), tostring(count(opml, "/moved/")),
      tostring(count(opml, "/feeds/harbour.xml")), tostring(count(opml, "/feeds/science.rdf")),
      tostring(count(opml, "/feeds/slow6.xml")))
elseif what == "look" then
  local r = ask{ type = "look" }
  say("look", tostring(r.ok), tostring(r.look))
elseif what == "story" then
  -- arg2: a channel's id, then the title looked for in its file.
  local id, title = tostring(args):match("^%S+%s+(%S+)%s+(.+)$")
  local file = fs.read("/Home/News/Stories/" .. tostring(id))
  file = type(file) == "string" and file or ""
  say("story", tostring(count(file, "\t" .. title .. "\t")), tostring(count(file, "\n")))
elseif what == "follow" then
  local r = ask{ type = "follow", address = arg2, title = "Science Letters", section = "Science" }
  say("follow", tostring(r.ok), tostring(r.id))
elseif what == "unfollow" then
  local list = all()
  local id
  for _, c in ipairs(list) do if c.address:find(arg2, 1, true) then id = c.id end end
  local r = ask{ type = "unfollow", id = id }
  say("unfollow", tostring(r.ok), tostring(id),
      tostring(fs.getattr("/Home/News/Stories/" .. tostring(id)) ~= nil),
      tostring(fs.getattr("/Home/News/Channels/" .. tostring(id)) ~= nil))
elseif what == "watch" then
  local ep = sys.endpoint()
  local r = ask({ type = "watch", code = 11 }, ep)
  say("watching", tostring(r.ok))
  -- The suite adds an item now, and asks for a look.
  local l = ask{ type = "look" }
  local got = sys.receive(ep, false, 60 * hz)
  say("pulse", tostring(got and got.pulse), tostring(got and got.code))
elseif what == "article" then
  local r = ask{ type = "article", id = "x" }
  say("article", tostring(r.ok), tostring(r.why))
end
print("CHECK" .. " END")
'''


def opml(port):
    base = "http://10.0.2.2:%d/" % port
    rows = "".join('  <outline type="rss" text="%s" xmlUrl="%s%s" category="%s"/>\n'
                   % (p.split("/")[1], base, p, "Uruguay" if "harbour" in p else "World")
                   for p in FIRST)
    return ('<?xml version="1.0" encoding="UTF-8"?>\n<opml version="2.0">\n<head><title>News'
            '</title></head>\n<body>\n%s</body>\n</opml>\n' % rows)


def boot(image, work, files):
    """A disk holding `files` under /Home, and the machine on the network
    with it, as `run_chat.py` boots one."""
    disk = os.path.join(work, "disk.img")
    put = []

    for name, text in files.items():
        local = os.path.join(work, name.replace("/", "_"))
        with open(local, "w") as f:
            f.write(text)
        put.append(local + ":/Home/" + name)

    subprocess.run([os.path.join(ROOT, "build", "host", "lua"),
                    os.path.join(HERE, "kfs.lua"), "create", disk, "32", *put],
                   check=True, capture_output=True, cwd=ROOT)
    os.environ["KOSMOS_DISK"] = disk

    import run_network                                      # noqa: F401 - after the disk
    import run_screenshot as R

    board = "X86_ARGS" if R.machine(image) == "x86_64" else "QEMU_ARGS"
    saved = getattr(R, board)
    setattr(R, board, saved + ["-netdev", "user,id=net0",
                               "-device", R.device(image, "net") + ",netdev=net0"])

    try:
        guest = R.Guest(image, 180)
    finally:
        setattr(R, board, saved)

    return guest, R


def main():
    image = sys.argv[1] if len(sys.argv) > 1 and not sys.argv[1].startswith("-") \
        else "build/x86_64/kosmos.elf"
    ignore = "--ignore-etag" in sys.argv

    work = scratch.directory("news")
    peer = newspeer.Peer(ignore_etag=ignore, slow=SLOW)
    port = peer.start()
    guest, R = boot(image, work, {"newscheck.lua": CHECK, "News/Following.opml": opml(port)})
    checks, fails = 0, []

    def check(ok, what, detail=""):
        nonlocal checks
        checks += 1
        if not ok:
            fails.append(what + ((": " + str(detail)) if detail else ""))

    def run(words):
        mark = len(guest.seen)
        guest.type("/Home/newscheck.lua " + words)
        guest.wait_for_line("CHECK END", "the check script's " + words, since=mark)
        out = []
        for line in guest.seen[mark:].replace("\r", "").splitlines():
            if line.startswith("N "):
                out.append(line[2:].split(" "))
        return out

    def status(looks):
        rows = run("status %d" % looks)
        chans = {}
        top = opm = None
        for r in rows:
            if r[0] == "ch":
                chans[r[5].split("/")[-1]] = {"id": r[1], "failures": int(r[2]), "stories": int(r[3]),
                                              "next": int(r[4]) if r[4].isdigit() else -1,
                                              "address": r[5], "etag": r[6] == "true",
                                              "file": int(r[7])}
            elif r[0] == "looks":
                top = r
            elif r[0] == "opml":
                opm = [int(x) for x in r[1:]]
        return top, chans, opm

    def look(n):
        mark = len(guest.seen)
        run("look")
        guest.wait_for_line("newsd: look %d done" % n, "look %d" % n, since=mark)

    try:
        guest.wait_for(R.PROMPT, "the prompt")
        guest.wait_for("net: an address from DHCP", "a lease")

        # 1. The first look: nine channels, eight at a time. Every feed slow
        # for it, so that what is asked for at once is what the peer sees at
        # once; only the 301 answers at once, and its second request waits
        # for the round after.
        for feed in peer.feeds.values():
            feed.delay = 1.5
        mark = len(guest.seen)
        peer.mark()
        guest.type("newsd &")
        guest.wait_for_line("newsd: 9 channel(s)", "newsd started on the list", since=mark)
        guest.wait_for_line("newsd: look 1 done", "the first look", since=mark)
        first = peer.since(0)
        for feed in peer.feeds.values():
            feed.delay = 0
        top, chans, opm = status(1)
        feeds = [c for c in first if c["path"].startswith("/feeds/")]
        check(peer.most_at_once == 8, "eight feeds asked for at once, never nine",
              "at most %d at once" % peer.most_at_once)
        check(len(feeds) == 9 and all(c["status"] == 200 and c["bytes"] > 0 for c in feeds),
              "each feed fetched whole once", [(c["path"], c["status"]) for c in feeds])
        check(any(c["path"] == "/moved/harbour.xml" and c["status"] == 301 for c in first),
              "the moved address asked first, and answered 301")
        check(all((c["agent"] or "").startswith("Kosmos/") for c in first),
              "every request says it is Kosmos", set(c["agent"] for c in first))
        h = chans.get("harbour.xml", {})
        check(h.get("address", "").endswith("/feeds/harbour.xml") and opm and opm[1] == 0 and opm[2] == 1,
              "the 301 moved the stored address, in Following.opml too", (h.get("address"), opm))
        want = {"harbour.xml": 3, "meridian.atom": 2, "circuit.json": 2}
        for n in range(1, SLOW + 1):
            want["slow%d.xml" % n] = 1
        got = {k: (v["stories"], v["failures"], v["etag"]) for k, v in chans.items()}
        check(all(got.get(k) == (v, 0, True) for k, v in want.items()),
              "every format read into its stories, no failure, the ETag kept", got)
        check(all(chans[k]["file"] > 0 for k in want if k in chans),
              "every channel's stories file written", {k: v["file"] for k, v in chans.items()})
        check(all(HALF_HOUR - 60 <= v["next"] <= HALF_HOUR for v in chans.values()),
              "every next look half an hour out", {k: v["next"] for k, v in chans.items()})

        # 2. The second look: conditional, and every answer a 304.
        mark = peer.mark()
        look(2)
        second = [c for c in peer.since(mark) if c["path"].startswith("/feeds/")]
        bodies = [c["path"] for c in second if c["status"] == 200 or c["bytes"] > 0]
        check(len(second) == 9 and all(c["inm"] and c["inm"].startswith('"') for c in second),
              "the second look asked each feed with its If-None-Match",
              [(c["path"], c["inm"]) for c in second])
        check(not bodies and all(c["status"] == 304 for c in second),
              "the second look was answered 304 with no body, every one",
              "%d bodies: %s" % (len(bodies), bodies))
        check(not any(c["path"].startswith("/moved/") for c in peer.since(mark)),
              "the moved address not asked again")

        # 3. A new item on Meridian Post.
        peer.feeds["meridian.atom"].add("Un puerto nuevo para Montevideo")
        # 4. And Circuit Weekly down.
        peer.feeds["circuit.json"].fail = True
        look(3)
        top, chans, opm = status(3)
        m = chans.get("meridian.atom", {})
        story = run("story %s Un puerto nuevo para Montevideo" % m.get("id"))
        check(m.get("stories") == 3 and story and story[0][1] == "1" and story[0][2] == "3",
              "the new item is in Meridian Post's stories file, once", (m.get("stories"), story))
        c = chans.get("circuit.json", {})
        check(c.get("failures") == 1 and 2 * HALF_HOUR - 60 <= c.get("next", 0) <= 2 * HALF_HOUR,
              "a failure counted and the next look moved out to an hour", c)
        check(c.get("stories") == 2, "the failed channel's stories kept", c.get("stories"))
        check(chans.get("harbour.xml", {}).get("stories") == 3, "the others untouched")

        # 5. Following and unfollowing.
        mark = len(guest.seen)
        f = run("follow http://10.0.2.2:%d/feeds/science.rdf" % port)
        check(f and f[0][1] == "true", "Science Letters followed", f)
        guest.wait_for_line("newsd: look 4 done", "the look at a channel just followed", since=mark)
        top, chans, opm = status(4)
        s = chans.get("science.rdf", {})
        check(s.get("stories") == 2 and s.get("failures") == 0 and opm and opm[3] == 1,
              "a channel followed is looked at at once and is in Following.opml", (s, opm))
        u = run("unfollow slow6.xml")
        top, chans, opm = status(4)
        check(u and u[0][1:2] == ["true"] and u[0][3:] == ["false", "false"]
              and "slow6.xml" not in chans and opm and opm[4] == 0 and opm[0] == 9,
              "a channel unfollowed is gone from the list, its files removed", (u, opm))

        # 6. Told: a watch, a new item, a look, a pulse.
        peer.feeds["harbour.xml"].add("A pulse for the window")
        w = run("watch")
        check(w and w[0] == ["watching", "true"] and len(w) > 1 and w[1] == ["pulse", "true", "11"],
              "a watching window pulsed when a look brought something new", w)

        a = run("article")
        check(a and a[0][1] == "false", "an article is not fetched before N4", a)
    except Exception as e:                  # noqa: BLE001 - said as a failure
        fails.append("the run stopped: %s; newsd said: %s" % (
            str(e).splitlines()[0][:200],
            " | ".join(l for l in guest.seen.splitlines() if "newsd" in l)[-2000:]))
    finally:
        guest.close()
        peer.stop()

    if fails:
        print("FAIL: %d of %d checks on newsd%s:" % (len(fails), checks,
                                                     " (--ignore-etag)" if ignore else ""))
        for f in fails:
            print("  " + f)
        return 1

    print("PASS: %d checks on newsd against feeds on this Mac (nine channels in four formats, "
          "eight at a time, a 301 moving the address, the second look all 304 with no body, a new "
          "item kept, a failure moving the next look to an hour, follow and unfollow, a pulse)"
          % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())
