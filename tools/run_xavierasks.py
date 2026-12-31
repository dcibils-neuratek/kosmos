#!/usr/bin/env python3
# Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""A model at a service asked from Xavier's window (docs/xavierclient.md, L4).

    python3 tools/run_xavierasks.py build/x86_64/kosmos.elf

The window is driven by its controls' names, against run_askmodel.py's server.
SHOT=DIR keeps a picture of each state.
"""

import http.server
import os
import re
import subprocess
import sys
import threading
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import run_askmodel as A          # noqa: E402
import run_modelservices as M     # noqa: E402
import run_servers as S           # noqa: E402
import scratch                    # noqa: E402

GOOD = "Acme: Good 5"
ANSWER = """## The winter tides
They are in **table 4, page 9**. High water swings between 0.7 and 3.5 metres, about every 12.4 hours.

- Highest: 3.5 m, on 14 January
- Lowest: 0.7 m, on 2 February

This follows the table closely enough for a chart:

```lua
local function tide(hours)
  return 2.1 + 1.4 * math.sin(hours * math.pi / 6.2)
end
```"""
SEED = ("kosmos conversation 1\ntitle \ncreated 1794150000\nupdated 1794150300\nmodel tiny.gguf\n"
        "held 0 0\nforgotten 0\nturn 15 %d 3 1 1 1 tiny.gguf\nWhere is Porto?\n%s\n" % (len(ANSWER), ANSWER))


def main():
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), M.Checked)
    server.daemon_threads = True
    server.handle_error = lambda *_: None
    threading.Thread(target=server.serve_forever, daemon=True).start()
    telnet = scratch.port()
    where = scratch.directory("xavierasks")
    disk, seed = os.path.join(where, "disk.img"), os.path.join(where, "seed")
    with open(seed, "w") as f:
        f.write(SEED)
    subprocess.run([os.path.join(ROOT, "build", "host", "lua"), os.path.join(HERE, "kfs.lua"), "create", disk, "32",
                    seed + ":/Home/Xavier/old.conversation"], check=True, capture_output=True, cwd=ROOT)
    guest = S.boot(sys.argv[1], telnet, scratch.port(), extra=[
        "-drive", "file=%s,format=raw,if=none,id=disk" % disk, "-device", "virtio-blk-pci,drive=disk",
        "-fw_cfg", "name=opt/kosmos/modelservices,string=http://10.0.2.2:%d" % server.server_port])
    fails, passed = [], 0

    def check(ok, what):
        nonlocal passed
        if ok:
            passed += 1
        else:
            fails.append(what)
            print("  FAIL  " + what, flush=True)

    def said(words, count=1, seconds=20):
        until = time.time() + seconds
        while guest.seen.count(words) < count and time.time() < until:
            time.sleep(0.1)
        return guest.seen.count(words) >= count

    def picture(name):
        time.sleep(0.5)
        if os.environ.get("SHOT"):
            with open(os.path.join(os.environ["SHOT"], name + ".ppm"), "wb") as f:
                f.write(guest.screendump())

    try:
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)
        session.put(M.DRIVE.encode(), "/Temporary/drive.lua")

        def drive(steps):
            session.put(steps.encode(), "/Temporary/steps")
            return session.run("/Temporary/drive.lua").decode("utf-8", "replace")

        session.run("open assistant")
        guest.wait_for("xavier: places ", "Xavier's window")
        picture("laid-out")
        check("button/Copy Code" in drive("wait|0"), "the code has no Copy")
        drive("menu|more|Services\u2026")
        check(said("xavier: services shown"), "Services did not open")
        drive("press|OpenRouter Add Key\u2026;type|Key|%s;press|Add Key" % M.RIGHT)
        check(said("xavier: services shown", 2), "the key was not taken")
        drive("press|Done")

        # The list, and a model of a service chosen from it.
        drive("press|Model")
        check(said("xavier: models listed, 2"), "the models were not listed")
        out = drive("type|Search models|zzz")
        check(GOOD not in out.split("list/Models")[-1][:60], "a search for nothing found " + out[-300:])
        out = drive("type|Search models|acme")
        check(GOOD in out, "the list has " + out[-600:])
        picture("models")
        drive("choose|Models|" + GOOD)
        check(said("xavier: openrouter:good chosen for this conversation"), "the model was not chosen")

        # The conversation held here asks before it leaves.
        drive("type|Question|And Lisbon?;press|Ask")
        check(said("xavier: asks before the conversation leaves"), "a conversation left without asking")
        check("openrouter" not in A.sent, "something was sent before the answer")
        picture("leaves")
        drive("press|Send")
        check(said("xavier: openrouter:good answered, 16 bytes, cost 0.00042"), "it was not answered")
        turns = A.sent.get("openrouter", {}).get("body", {}).get("messages", [])
        check([t["content"] for t in turns[1:]] == ["Where is Porto?", ANSWER, "And Lisbon?"], "it was sent %r" % turns)
        check("on a" not in turns[0]["content"].split("Today")[0], "it was told the computer's name: %r" % turns[0])
        picture("answer")

        # Once agreed, it does not ask again.
        drive("type|Question|Thanks;press|Ask")
        check(said("xavier: openrouter:good answered, ", 2), "the second question was not answered")
        check(guest.seen.count("asks before the conversation leaves") == 1, "it asked twice")
        kept = session.run("cat /Home/Xavier/old.conversation").decode("utf-8", "replace")
        check("kosmos conversation 2" in kept and "openrouter:good 0.000420" in kept and "tiny.gguf -" in kept,
              "the file is " + kept[:600])

        # The limit reached, and put aside. The question is not lost.
        drive("press|This month")
        check(said("xavier: services shown", 3), "the month's total did not open Services")
        drive("press|Monthly limit Change\u2026;type|Dollars a month|0.0005;press|Save")
        check(said("xavier: services shown", 4), "the limit was not saved")
        out = drive("press|Done;type|Question|More?;press|Ask")
        check(said("xavier: not answered, You reached this month"), "a question past the limit was asked")
        out = drive("wait|0")
        check("words/More?" in out, "the question was lost: " + out[-900:])
        picture("limit")
        drive("press|Go On")
        check(said("xavier: openrouter:good answered, ", 3), "the limit could not be passed")

        # Copied, pinned, renamed, and found by a word in an answer.
        out = drive("press|Copy Answer;menu|more|Pin;menu|more|Rename\u2026;type|Name|Two cities;press|Rename")
        kept = session.run("cat /Home/Xavier/old.conversation").decode("utf-8", "replace")
        check("pinned 1" in kept and "title Two cities" in kept, "after Pin and Rename the file is " + kept[:300])
        out = drive("type|Search conversations|syst")
        check("words/Pinned" in out and "words/Two cities" in out, "a word in an answer found " + out[-900:])
        out = drive("type|Search conversations|zebra")
        check("words/Nothing found." in out, "a word nowhere found " + out[-900:])
        drive("type|Search conversations|")

        # Exported through the Save panel, as Markdown.
        # The press is answered when the panel closes, so it has a connection of its own.
        session.put("menu|more|Export\u2026".encode(), "/Temporary/steps")
        second = S.connect(telnet)
        pressing = threading.Thread(target=second.run, args=("/Temporary/drive.lua",), daemon=True)
        pressing.start()
        check(said("wm: window Save at"), "Export did not open the Save panel")
        time.sleep(1)
        guest.sendkey("ret")
        check(said("xavier: exported /Home/Documents/Two cities.md"), "it was not exported")
        pressing.join(10)
        told = session.run('cat "/Home/Documents/Two cities.md"').decode("utf-8", "replace")
        check("**Acme: Good 5**" in told and "## The winter tides" in told, "the exported file is " + told[:400])

        # A new conversation begins with the model used last.
        out = drive("press|New conversation")
        check(said("xavier: opened a new conversation, 0 turns, openrouter:good"), "a new one began with another model")
        picture("new")
        # The box over everything asks the same service, and keeps what it cost.
        guest.sendkey("meta_l-x")
        check(said("xavier box: open at "), "the box did not open")
        time.sleep(1)
        for key in ["h", "e", "l", "l", "o", "ret"]:
            guest.sendkey(key)
            time.sleep(0.05)
        check(said("xavier box: openrouter:good answered, 16 bytes"), "the box was not answered")
        check(said("xavier box: kept /Home/Xavier/"), "the box did not keep its conversation")
        picture("box")
        guest.sendkey("esc")
        check(M.RIGHT not in guest.seen, "the key is in the log")
    finally:
        if fails:
            print("\n".join(l for l in guest.seen.splitlines() if re.match("xavier|ui: Xavier|.*assistant", l))[-3000:])
        guest.close()
        server.shutdown()

    if fails:
        print("FAIL: %d of %d checks on asking a service from Xavier" % (len(fails), len(fails) + passed))
        return 1

    print("PASS: %d checks on asking a service from Xavier (chosen from the list and from the box, asked before a conversation leaves, "
          "the cost kept, the limit reached and passed)" % passed)
    return 0


if __name__ == "__main__":
    sys.exit(main())
