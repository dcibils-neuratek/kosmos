#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""JetSki gives its memory back (`roadmap.md`, *A daily driver* 5, pieces
2 and 3).

**When it closes.** A probe started with the desktop
(`jetski_memory_probe.lua`) opens JetSki, as the Deskbar does, on a page
that holds memory - a script's arrays and a canvas - and the suite closes
it with Super-W, the last tab being the window, three times. After each,
the probe reads the machine: no WebKit process may be running (the UI
process, the web process and the network process all ended with the
window), none that ended may still hold pages, and the pages free after
the second and third rounds must be within a few megabytes of those after
the first - the first warms what is kept for the machine's life, and what
a round loses after it is what a browser left open all day loses every
time.

**When the machine is short** (piece 2, `MemoryPressureMonitorKosmos.cpp`).
JetSki is opened once more, and the probe takes memory until nine tenths
of the machine is in use, and holds it: the UI process must say it saw the
pressure, and the UI process, the web process and the network process must
each say they answered it - WebKit's own release of its caches, run in each
- before the probe lets the memory go. (The prompt cannot be the probe:
once the desktop is up, what is typed on the serial line is its keyboard.)

Controls: `KOSMOS_JETSKI_MEMORY_BREAK=lingering` keeps JetSki's process
running after its window closes, and the rounds must fail.
And a `webkit.elf` built without the monitor
(`WebProcessPoolKosmos.cpp`'s `platformInitialize` not starting it) must
fail the second half: the machine is just as short, and nobody says so.

Usage: run_jetski_memory.py IMAGE [APPS]
"""

import http.server
import os
import re
import socketserver
import subprocess
import sys
import threading
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import jetski_files                                         # noqa: E402
import scratch                                              # noqa: E402

IMAGE = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
APPS = sys.argv[2] if len(sys.argv) > 2 else os.path.join(ROOT, "build", "user-x86_64", "apps")
WORK = scratch.directory("jetski-memory")
HOME_DISK = os.path.join(WORK, "home.img")
LUA = os.path.join(ROOT, "build", "host", "lua")
BROKEN = os.environ.get("KOSMOS_JETSKI_MEMORY_BREAK")

ROUNDS = 3

# `lingering`: JetSki's process left running once its window has closed,
# as a process that never reaches its end would be - which the rounds must
# see.
CONTROLS = {
    "lingering": [("win:run()\nsave_kept()\n", "win:run()\nsave_kept()\nsys.sleep(600000)\n")],
}
LOST_MB = 6                 # what a round after the first may keep
PRESSED = 0.92

# A page that holds memory: 16 MB of a script's arrays, and a canvas of
# 1600 by 1000 painted once - a web process's heap and its pictures.
PAGE = b"""<!doctype html>
<html><head><title>A page that holds memory</title></head>
<body><h1>Holding</h1><canvas id="c" width="1600" height="1000"></canvas>
<script>
window.held = [];
for (let i = 0; i < 16; i++) {
  const a = new Uint8Array(1 << 20);
  for (let j = 0; j < a.length; j += 4096) a[j] = i + 1;
  window.held.push(a);
}
const g = document.getElementById("c").getContext("2d");
g.fillStyle = "#3a6ea5"; g.fillRect(0, 0, 1600, 1000);
document.title = "Held";
</script></body></html>
"""

PROBE = os.path.join(HERE, "jetski_memory_probe.lua")


class Page(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Content-Length", str(len(PAGE)))
        self.end_headers()
        self.wfile.write(PAGE)

    def log_message(self, *args):
        pass


class Server(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True


def machine(guest, tag, since):
    """What the probe said of the machine at `tag`: free pages, total pages,
    and WebKit's processes, by name."""
    line = guest.wait_for_line("MACHINE " + tag + " ", "the machine read at " + tag, since=since)
    got = re.match(r"\s*(\d+)\s+(\d+)\s+(\d+)\s*(\S*)\s+ended-holding\s+(\d+)", line)
    if not got:
        raise RuntimeError("the probe said %s %s" % (tag, line.strip()))
    if int(got.group(5)):
        raise RuntimeError("at %s, WebKit's ended processes still hold %s pages" % (tag, got.group(5)))
    return int(got.group(1)), int(got.group(2)), int(got.group(3)), got.group(4)


def close(guest, since):
    """JetSki's page loaded since `since`, then Super-W on its one tab -
    the window closed."""
    guest.wait_for("jetski: title Held", "the page loaded and its script run", since=since)
    time.sleep(1)
    # The window given the keyboard first, as a person's click on its page
    # gives it: the probe opened it while the desktop was still starting
    # what it starts, and the focus may be anywhere.
    where = re.findall(r"wm: window JetSki at (\d+),(\d+) (\d+)x(\d+)", guest.seen[since:])
    if where:
        import run_screenshot as R                          # noqa: E402
        x, y, w, h = (int(v) for v in where[-1])
        sw, sh, _ = R.parse_ppm(guest.screendump())
        guest.mouse_to(*R._to_tablet(x + w // 2, y + h // 2, sw, sh))
        time.sleep(0.3)
        guest.mouse_button(True)
        time.sleep(0.15)
        guest.mouse_button(False)
        time.sleep(0.5)
    guest.sendkey("meta_l-w")


def main():
    built = os.path.join(APPS, "webkit.elf")
    if not os.path.exists(built):
        print("FAIL: no %s - `make ARCH=x86_64 apps` builds it" % built)
        return 1

    image = os.path.join(WORK, "webkit.elf")
    subprocess.run([("x86_64-elf-" if "x86_64" in IMAGE else "aarch64-elf-") + "objcopy",
                    "--strip-debug", built, image], check=True)
    texts = jetski_files.read()
    jetski_files.tried(CONTROLS)
    for old, new in CONTROLS.get(BROKEN, []):
        jetski_files.change(texts, old, new, "the control " + BROKEN)
    files = jetski_files.install(texts, WORK)
    files.append((image, "/Home/System/WebKit/webkit.elf"))
    server = Server(("0.0.0.0", 0), Page)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    address = "http://10.0.2.2:%d/" % server.server_address[1]

    # The probe, its two words, and the desktop starting it.
    words = os.path.join(WORK, "words")
    with open(words, "w") as f:
        f.write("%s\n%s\n" % (address, PRESSED))
    startup = os.path.join(WORK, "startup")
    with open(startup, "w") as f:
        f.write('-- kosmos: table\n{ items = { "/Home/jetski_memory_probe.lua" } }\n')
    files += [(PROBE, "/Home/jetski_memory_probe.lua"), (words, "/Home/jetski_memory.txt"),
              (startup, "/Home/Preferences/startup")]
    megabytes = sum(os.path.getsize(src) for src, _ in files) // (1 << 20)
    subprocess.run([LUA, os.path.join(HERE, "kfs.lua"), "create", HOME_DISK, str(megabytes + 32)]
                   + ["%s:%s" % f for f in files], check=True, capture_output=True, cwd=ROOT)
    os.environ["KOSMOS_DISK"] = HOME_DISK

    import run_screenshot as R                              # noqa: E402 - after the disk
    board = "X86_ARGS" if R.machine(IMAGE) == "x86_64" else "QEMU_ARGS"
    # A gigabyte, as `run_jetski.py` has: a browser's three processes and the
    # desktop beside them.
    setattr(R, board, [("1G" if a == "512M" else a) for a in getattr(R, board)]
            + ["-netdev", "user,id=net0", "-device", R.device(IMAGE, "net") + ",netdev=net0",
               "-fw_cfg", "name=opt/kosmos/boot,string=wm Astra.desktop"])

    guest = R.Guest(IMAGE, 240)
    fails, after, said, before = [], [], "", None
    try:
        guest.wait_for("net: an address from DHCP", "a lease")
        before = machine(guest, "before", 0)
        for r in range(ROUNDS):
            mark = len(guest.seen)
            close(guest, mark)
            free, total, left, names = machine(guest, "round%d" % (r + 1), mark)
            after.append(free)
            if left:
                fails.append("round %d: WebKit's processes left after the window closed: %s"
                             % (r + 1, names))

        # The machine short, the share asked of it in use for ten seconds.
        mark = len(guest.seen)
        guest.wait_for("MACHINE letgo", "the probe letting go", since=mark)
        time.sleep(2)
        guest._read_available()
        said = guest.seen[mark:]
        close(guest, mark)
        machine(guest, "after", mark)
    except Exception as e:                      # noqa: BLE001 - said below
        fails.append("the machine did not get there: %s: %s"
                     % (type(e).__name__, str(e).splitlines()[0]))
    finally:
        guest.close()
        server.shutdown()

    seen = guest.seen
    # What the machine said, kept as `run_jetski.py` keeps its own.
    os.makedirs(os.path.join(ROOT, "build", "jetski"), exist_ok=True)
    with open(os.path.join(ROOT, "build", "jetski", "memory.txt"), "w") as f:
        f.write(seen)
    page_mb = 4096 / (1 << 20)
    if len(after) == ROUNDS:
        for r in range(1, ROUNDS):
            lost = (after[0] - after[r]) * page_mb
            if lost > LOST_MB:
                fails.append("round %d kept %.1f MB the first did not (more than %d): free pages %s"
                             % (r + 1, lost, LOST_MB, after))

    pressure = re.findall(r"webkit: memory pressure[^\r\n]*", said)
    answered = re.findall(r"webkit: process (\d+) answered memory pressure[^\r\n]*", said)
    if not pressure:
        fails.append("the UI process never saw the machine short: %s"
                     % (re.findall(r"(MACHINE taken[^\r\n]*)", said) or "nothing taken"))
    if len(set(answered)) < 3:
        fails.append("only %d processes answered the pressure, not the UI, web and network "
                     "processes: %s" % (len(set(answered)),
                                        re.findall(r"webkit: process [^\r\n]*", said)))

    if " died: " in seen:
        fails.append("something died: %s" % re.findall(r"[^\r\n]* died: [^\r\n]*", seen)[:2])

    if fails:
        print("FAIL: JetSki's memory:\n  " + "\n  ".join(fails))
        tail = [l for l in seen.splitlines() if "webkit:" in l or "jetski:" in l or l.startswith("MACHINE")]
        print("  the machine said: " + " | ".join(t.strip() for t in tail[-14:]))
        return 1

    lost = [round((after[0] - a) * page_mb, 1) for a in after[1:]]
    given = re.findall(r"answered memory pressure[^:]*: (\d+) KB given back", said)
    print("PASS: JetSki's memory - opened on a page holding 16 MB and a canvas and closed "
          "with Super-W %d times, every WebKit process gone each time and each round after "
          "the first keeping %s MB (free after: %s pages, %s before any); and with %d%% of the "
          "machine taken, the UI process seeing it (%s) and %d processes answering, %s KB "
          "given back"
          % (ROUNDS, lost, after, before[0] if before else "?", int(PRESSED * 100), pressure[0].split(", ", 1)[-1],
             len(set(answered)), "+".join(given)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
