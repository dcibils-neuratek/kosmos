#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Kosmos in another language (docs/languages.md): the Network window.

One machine, opened three times with `/Home/Preferences/language` changed:

- **es**: the pages are in Spanish, and a script still finds every control by
  its English name. A VPN called "Router" keeps its name.
- **xx**, the pretend language: the window prints each text it draws that has
  no translation. There are none but the ones in PLAIN.
- **en**: the words are the ones in the source.

Usage: run_language.py IMAGE
"""

import os
import re
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import scratch                                              # noqa: E402

IMAGE = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
SHOT = os.path.join(ROOT, "build", "x86_64", "kosmos-language-%s.ppm")

DISK = scratch.path("language-disk.img")
subprocess.run([os.path.join(ROOT, "build", "host", "lua"), os.path.join(HERE, "kfs.lua"),
                "create", DISK, "32"], check=True, capture_output=True, cwd=ROOT)
os.environ["KOSMOS_DISK"] = DISK

import run_screenshot as R                                  # noqa: E402
import run_servers as S                                     # noqa: E402
import run_wifi as W                                        # noqa: E402

BODY = W.WPRELUDE + r'''
local net = app("Network")
if not net then print("WF FAIL Network is not open") return end

local function drawn()
  local out = {}
  for _, c in ipairs(net:controls() or {}) do
    if c.kind == "words" then out[#out + 1] = c.address:sub(7) end
  end
  return table.concat(out, " | ")
end

local want = ({ es = "Conexiones", en = "Connections", xx = "[Cónnéctíóns~~~]" })[(args or ""):match("%a+")]

try("the sidebar", until_(20, function() return drawn():find(want, 1, true) end), drawn())
print("LANG shot")
sys.sleep(hz)

for _, name in ipairs{ "Ethernet", "Wi-Fi", "VPN" } do
  try(name .. " by its English name", net:choose("Pages", name))
  if name == "Wi-Fi" then
    until_(15, function() return (net:read("Networks") or ""):find("Kosmos Open", 1, true) end)
  end
  sys.sleep(hz)
  print("LANG shot")
  sys.sleep(hz)
end

print("LANG done")
'''

PROVIDER = ("[Interface]\nPrivateKey = yAnz5TF+lXXJte14tji3zlMNq+hd2rYUIgJBgB3fBmk=\n"
            "Address = 10.7.0.2/32\nDNS = 10.7.0.1\n[Peer]\n"
            "PublicKey = xTIBA5rboUvnH4htodjb6e697QjLERt1NAB4mZqp8Dg=\n"
            "Endpoint = 10.9.0.1:51820\nAllowedIPs = 0.0.0.0/0\n")

# What stays as it is in every language: names, numbers and addresses.
PLAIN = re.compile(r"^(Router|Kosmos( \w+)*|WPA\d|Intel .*|[\d.,:/ %-]+|[\d.]+ · \d+ Mbps|10\.9\.0\.1.*"
                   r"|\d+ Mbps|[0-9a-f:]{17}.*|-)$")


def main():
    telnet, web = scratch.port(), scratch.port()
    saved = R.X86_ARGS
    R.X86_ARGS = saved + [
        "-netdev", "user,id=net0,hostfwd=tcp::%d-:23,hostfwd=tcp::%d-:8080" % (telnet, web),
        "-device", "e1000e,netdev=net0",
        "-device", "virtio-rng-pci",
        "-fw_cfg", "name=opt/kosmos/telnetd,string=23",
        "-fw_cfg", "name=opt/kosmos/boot,string=wm Astra.desktop",
        "-fw_cfg", "name=opt/kosmos/wifi,string=simulated",
    ]

    try:
        guest = R.Guest(IMAGE, 170)
    finally:
        R.X86_ARGS = saved

    failed, checks = [], 0

    def check(ok, complaint):
        nonlocal checks
        checks += 1
        if not ok:
            failed.append(complaint)

    try:
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)
        session.put(PROVIDER.encode(), "/Home/r.conf")
        session.put(b'local conf = use("/Kosmos/Libraries/wgconf.lua").read(fs.read("/Home/r.conf"))\n'
                    b'conf.private = nil\n'
                    b'print("KEPT", use("/Kosmos/Libraries/vpn.lua").save("Router", conf))\n', "/Temporary/keep.lua")
        out = session.run("/Temporary/keep.lua").decode(errors="replace")
        check("KEPT\ttrue" in out, "the VPN called Router was not kept: " + out[-300:])
        session.put(BODY.encode(), "/Home/language-step.lua")

        for language in ("es", "xx", "en"):
            mark = len(guest.seen)
            session.run("kill network")
            session.put(('use("/Kosmos/Libraries/prefs.lua").write("language", { language = "%s" })\n'
                         'fs.send("/Running/wm", { type = "launch", program = "/Kosmos/Apps/network.lua" })\n'
                         'fs.send("/Running/wm", { type = "launch", program = "/Home/language-step.lua", args = "%s" })\n'
                         % (language, language)).encode(), "/Temporary/open.lua")
            session.run("/Temporary/open.lua")

            shots = 0
            end = time.monotonic() + 80
            while time.monotonic() < end:
                guest._read_available()
                if guest.seen.count("LANG shot", mark) > shots:
                    shots += 1
                    with open(SHOT % ("%s-%d" % (language, shots)), "wb") as f:
                        f.write(guest.screendump())
                if "LANG done" in guest.seen[mark:]:
                    break
                time.sleep(0.1)

            said = guest.seen[mark:]
            check("LANG done" in said, "the %s steps did not finish" % language)
            if language == "xx":
                bare = sorted({w for w in re.findall(r"^words: no translation for (.*?)\r?$", said, re.M)
                               if not PLAIN.match(w)})
                check(not bare, "drawn with no translation:\n    " + "\n    ".join(bare))
                check(re.search(r"^words: own Router\r?$", said, re.M), "the VPN's own name was translated")

        check("Lua error" not in guest.seen and "stack traceback" not in guest.seen, "a program failed")
    except Exception as e:                                  # noqa: BLE001 - said below
        failed.append(str(e)[:600])
    finally:
        guest._read_available()
        guest.close()

    failed += [l.strip() for l in guest.seen.splitlines() if l.startswith("WF FAIL")]

    if failed:
        for f in failed:
            print("language: FAIL: " + f)
        print("\n".join(l for l in guest.seen.splitlines() if re.match(r"(LANG|WF|words:|DREW|.*error)", l))[-6000:])
        print("FAIL: Kosmos in another language")
        return 1

    print("PASS: %d checks on Network in Spanish, in the pretend language and back in English" % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())
