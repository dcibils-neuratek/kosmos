#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Xavier's Services: keys, addresses and the monthly limit (`docs/xavierclient.md`, L3).

Xavier's own window is driven by its controls' names. The services are stood in for by
`run_askmodel.py`'s server, which refuses any key but the right one; the machine is told
where it is when it starts, so no program on it can send a key elsewhere.

A wrong key is refused and not kept. The right one is kept, listed in Passwords under
Model services, and there after Xavier is opened again. A program outside the image is
handed no keys. The key is nowhere on the disk in the clear, and not in the log.

The money is asked of the library: a price by a model's name, the month's total, and
the limit. The keys here are made up.

Usage: run_modelservices.py IMAGE      SHOT=DIR keeps pictures of the sheet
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

import run_askmodel as A                                   # noqa: E402
import run_servers as S                                     # noqa: E402
import scratch                                              # noqa: E402

RIGHT, WRONG = "made-up-right-key-for-tests-4f2a", "made-up-wrong-key-for-tests-0000"
ELSEWHERE = "made-up-key-for-the-other-address-77bb"

PRICED = A.LISTS["openrouter"] + [
    {"id": "anthropic/claude-test-5.6", "name": "Claude Test 5.6", "pricing": {"prompt": "0.000003", "completion": "0.000015"}}]


class Checked(A.Service):
    def do_GET(self):
        key = self.headers.get("x-api-key") or (self.headers.get("Authorization") or "").replace("Bearer ", "")
        if self.path.startswith("/openrouter/models"):
            return self.told(200, {"data": PRICED})
        if key not in (RIGHT, ELSEWHERE):
            return self.told(401, {"error": {"message": "invalid key"}})
        return super().do_GET()


DRIVE = '''
local auto = use("/Kosmos/Libraries/automate.lua")
local app = assert(auto.app("Xavier"))
local function must(ok, why) if not ok then print("NO", why) end return ok end
for step in assert(fs.read("/Temporary/steps")):gmatch("[^;]+") do
  local verb, label, value = step:match("^(%w+)|([^|]*)|?(.*)$")
  if verb == "press" then must(app:press(label))
  elseif verb == "type" then must(app:type(label, value))
  elseif verb == "menu" then must(app:menu(label, value))
  elseif verb == "key" then must(app:key(label))
  elseif verb == "choose" then must(app:choose(label, value))
  elseif verb == "wait" then sys.sleep(tonumber(label)) end
end
for _, c in ipairs(app:controls()) do print("CONTROL", c.address, c.kind == "switch" and app:read(c.address) or "") end
'''

MONEY = '''
local services = use("/Kosmos/Libraries/modelservices.lua")
print("KEY", fs.has_model_keys(), fs.model_key("anthropic"))
print("PRICE", services.price("claude-test-5-6-20261021"))
local q = { service = "anthropic", model = "claude-test-5-6" }
print("COST", services.count(q, { read = 1000000, written = 200000 }))
print("GIVEN", services.count({ service = "openrouter", model = "x" }, { usd = 1.5 }))
print("UNKNOWN", services.count({ service = "openai", model = "nobody-knows" }, { read = 5, written = 5 }))
print("SPENT", ("%.2f"):format(services.spent()), services.may_ask("anthropic"), services.may_ask("here"))
print("MORE", services.count(q, { read = 1000000, written = 0 }))
print("OVER", services.may_ask("anthropic"), services.may_ask("here"))
services.ask({ service = "anthropic", model = "good", turns = {} }, function(e) print("ASKED", e.kind, e.limit) end)
services.go_past()
print("PAST", services.may_ask("anthropic"))
'''


def main():
    image = sys.argv[1]
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Checked)
    server.daemon_threads = True
    server.handle_error = lambda *_: None
    threading.Thread(target=server.serve_forever, daemon=True).start()
    here = "http://10.0.2.2:%d" % server.server_port
    telnet = scratch.port()
    disk = os.path.join(scratch.directory("modelservices"), "disk.img")
    subprocess.run([os.path.join(ROOT, "build", "host", "lua"), os.path.join(HERE, "kfs.lua"), "create", disk, "32"],
                   check=True, capture_output=True, cwd=ROOT)
    guest = S.boot(image, telnet, scratch.port(), extra=["-drive", "file=%s,format=raw,if=none,id=disk" % disk,
                                                         "-device", "virtio-blk-pci,drive=disk",
                                                         "-fw_cfg", "name=opt/kosmos/modelservices,string=" + here])
    fails, passed = [], 0

    def check(ok, what):
        nonlocal passed
        if ok:
            passed += 1
        else:
            fails.append(what)
            print("  FAIL  " + what, flush=True)

    def shown(count):
        """The sheet drawn for the `count`th time."""
        until = time.time() + 20
        while guest.seen.count("xavier: services shown") < count and time.time() < until:
            time.sleep(0.2)
        return guest.seen.count("xavier: services shown") >= count

    def picture(name):
        if os.environ.get("SHOT"):
            with open(os.path.join(os.environ["SHOT"], name + ".ppm"), "wb") as f:
                f.write(guest.screendump())

    try:
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)
        session.put(DRIVE.encode(), "/Temporary/drive.lua")
        session.put(MONEY.encode(), "/Temporary/money.lua")

        def drive(steps):
            session.put(steps.encode(), "/Temporary/steps")
            return session.run("/Temporary/drive.lua").decode("utf-8", "replace")

        session.run("open assistant")
        guest.wait_for("xavier: places ", "Xavier's window")

        out = drive("menu|more|Services\u2026")
        if not shown(1):
            raise SystemExit("FAIL: Services did not open: " + out[-400:])
        out = drive("wait|0")
        check("Anthropic Add Key" in out and "OpenRouter Add Key" in out and "Another Address Add" in out
              and "This Computer Get a Model" in out, "with nothing added the sheet has " + out[-900:])
        picture("services-empty")

        # A key refused, then the right one.
        out = drive("press|Anthropic Add Key\u2026;type|Key|%s;press|Add Key" % WRONG)
        until = time.time() + 15
        while "xavier: services: the service refused the key" not in guest.seen and time.time() < until:
            time.sleep(0.2)
        check("xavier: services: the service refused the key" in guest.seen, "a wrong key was not refused: " + out[-500:])
        picture("services-refused")
        check(WRONG not in out, "the key can be read by a script")
        drive("type|Key|%s;press|Add Key" % RIGHT)
        if not shown(2):
            raise SystemExit("FAIL: the right key was not taken: " + guest.seen[-600:])
        out = drive("wait|0")
        check("Anthropic Change" in out and "OpenAI Add Key" in out, "after a key the sheet has " + out[-900:])

        # OpenRouter's key and its switch.
        drive("press|OpenRouter Add Key\u2026;type|Key|%s;press|Add Key" % RIGHT)
        check(shown(3), "OpenRouter's key was not taken")
        out = drive("wait|0")
        check(re.search(r"switch/Only services that don.t keep your words\t(on|true)", out), "OpenRouter's switch is " + out[-900:])

        # Another address, and an address that is not one.
        drive("press|Another Address Add\u2026;type|Address|192.168.1.20;press|Add")
        until = time.time() + 15
        while "An address starts with http" not in guest.seen and time.time() < until:
            time.sleep(0.2)
        check("An address starts with http" in guest.seen, "a bad address was taken")
        drive("type|Address|%s/other/;type|Key|%s;press|Add" % (here, ELSEWHERE))
        check(shown(4), "the other address was not taken")

        # The limit, and Escape, which goes back and then away.
        drive("press|Monthly limit Change\u2026;type|Dollars a month|8;press|Save")
        check(shown(5), "the limit was not saved")
        picture("services-full")
        settings = session.run("cat /Home/Preferences/modelservices").decode("utf-8", "replace")
        check("limit = 8" in settings and here + "/other" in settings and RIGHT not in settings, "the settings are " + settings[:400])
        drive("press|Monthly limit Change\u2026;key|escape")
        check(shown(6), "Escape on the limit did not go back to Services")
        out = drive("key|escape")
        check("Anthropic Change" not in out, "Escape did not put Services away")

        # Opened again, and in Passwords.
        drive("menu|more|Services\u2026")
        check(shown(7), "Services did not open again")
        check("Anthropic Change" in drive("wait|0"), "the key was not kept")
        session.run("open passwords")
        guest.wait_for("wm: Passwords drawn", "Passwords' window")
        kept = session.run("automate controls Passwords").decode("utf-8", "replace")
        check("Model services  3" in kept, "Passwords shows " + kept[-900:])

        # Removed.
        drive("press|OpenRouter Change\u2026;press|Remove Key")
        check(shown(8), "a key was not removed")
        check("OpenRouter Add Key" in drive("wait|0"), "a removed key is still there")

        # The money, from a program that is handed no keys.
        out = session.run("/Temporary/money.lua").decode("utf-8", "replace")
        for want, what in ((r"KEY\tfalse\tnil", "a program outside the image was handed the keys"),
                           (r"PRICE\t3\.0\t15\.0", "the price was not found by the model's name"),
                           (r"COST\t6\.0\ttrue", "a cost from the price list is wrong"),
                           (r"GIVEN\t1\.5\tfalse", "a cost the service gave is wrong"),
                           (r"UNKNOWN\tnil", "a model with no price was given one"),
                           (r"SPENT\t7\.50\ttrue\ttrue", "the month's total is wrong"),
                           (r"OVER\tfalse\ttrue", "the limit did not stop a service, or stopped this computer"),
                           (r"ASKED\tfailed\ttrue", "a question past the limit was asked"),
                           (r"PAST\ttrue", "the limit could not be put aside")):
            check(re.search(want, out), what + ": " + out[-600:])

        check(not any(k in guest.seen for k in (RIGHT, WRONG, ELSEWHERE)), "a key is in the log")
    finally:
        if fails:
            print("\n".join(l for l in guest.seen.splitlines() if re.match("xavier|ui: Xavier|keyring", l))[-3000:])
        guest.close()
        server.shutdown()

    with open(disk, "rb") as f:
        whole = f.read()
    check(RIGHT.encode() not in whole and ELSEWHERE.encode() not in whole, "a key is on the disk in the clear")

    if fails:
        print("FAIL: %d of %d checks on Xavier's services" % (len(fails), len(fails) + passed))
        return 1

    print("PASS: %d checks on Xavier's services (a key refused, kept, listed, removed and sealed; another address; "
          "prices, the month's total and its limit)" % passed)
    return 0


if __name__ == "__main__":
    sys.exit(main())
