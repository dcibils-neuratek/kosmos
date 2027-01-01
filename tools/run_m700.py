#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""The M700's suite: real hardware and real performance, run from the Mac.

`roadmap.md`, a suite on the M700 - Diego, 3 October 2026: "We could do a
subset of tests on the m700 mostly for performance tests and real
Hardware", and "i want yo see the make m700 gate run from you via telnet so
i can see all apps working and the tests on the scren of the m700".

  make m700                          build, serve, restart the M700, run this
  python3 tools/run_m700.py          this, on the M700 as it is running now
  python3 tools/run_m700.py --restart [ADDRESS]

**The gate stays on QEMU**, where faults can be injected and the clock is
exact. This is what QEMU cannot say: whether the machine's own network card,
USB devices, sound and screen work, and how fast it really is.

**Everything is done where Diego can watch it.** A Terminal opens on the
M700 and each test's output is shown in it as the test finishes - the test
itself runs over Telnet, which is what brings its exact output back here,
since Kosmos has no redirection to keep a copy - and then every application
opens, a dozen at a time, tiled, pictured by VNC and closed.

**Pass or fail is the hardware's**: the I219 reset and sending, every frame
it counted taken, an address by DHCP, the router and the internet and a
name; the keyboard, the mouse and the stick on USB, and nothing the USB
driver had to give up on; `/Home` on the stick; the screen's mode; sound
with no underrun; a stick that takes a written megabyte; each application
launched with a window and nothing dying. **The numbers are kept**, each
run's beside the one before, in `build/m700/`, and a change is said - they
are not pass or fail, because a number has no right value until there is a
history to read it against.
"""

import json
import os
import re
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import kosmos_telnet as T                                       # noqa: E402
import kosmos_vnc as V                                          # noqa: E402

ADDRESS = "192.168.1.40"
OUT = os.path.join(ROOT, "build", "m700")

# Every application in the image, but the ones that are the desktop itself,
# that are open already, that hang on purpose (`stuck`), or that need
# something left for them (`adopt`); and the three installed in /Home/Apps.
SKIP = {"deskbar", "desktop", "stuck", "logview", "loading"}
ARGS = {"jetski": "https://en.wikipedia.org/wiki/BeOS"}
INSTALLED = ["/Home/Apps/Doom/doom.lua", "/Home/Apps/Quake/quake.lua",
             "/Home/Apps/SNES/snes.lua"]
BATCH = 12



def guest_line(command):
    """A sandbox's command as Telnet must be given it: what follows ` -- `
    is the guest's own shell line, so it is one word in double quotes, as
    `files.words` reads it."""
    head, sep, rest = command.partition(" -- ")

    if not sep:
        return command

    return head + ' -- "' + rest.replace("\\", "\\\\").replace('"', '\\"') + '"'


class Machine:
    """The M700, reached three ways: Telnet for commands and the log, VNC
    for the screen, and the boot server for what it starts with."""

    def __init__(self, host):
        self.host = host
        self.session = None
        self.viewer = None
        self.shown = 0
        self.terminal = None            # where to click to give it the keys

    def connect(self):
        self.session = T.Session(self.host, timeout=240.0)

    def run(self, command):
        return self.session.run(command).decode(errors="replace")

    def put(self, text, path):
        return self.session.put(text.encode(), path)

    def screen(self):
        if self.viewer is None:
            self.run("open vncd")
            deadline = time.monotonic() + 30

            while True:
                try:
                    self.viewer = V.Viewer("%s:5900" % self.host, timeout=30)
                    break
                except (OSError, V.RFBError):
                    if time.monotonic() > deadline:
                        raise
                    time.sleep(1)

        return self.viewer

    def steps(self, text):
        for s in text.split(";"):
            if s.strip():
                V.step(self.screen(), s)

    def windows(self):
        """The newest place the log gives each window, by its title."""
        where = {}

        for m in re.finditer(r"wm: window (.+?) at (\d+),(\d+) (\d+)x(\d+)",
                             self.run("log wm: window")):
            where[m.group(1)] = tuple(int(m.group(i)) for i in range(2, 6))

        return where

    def show(self, title, text):
        """A test's output, on the M700's screen: put in /Temporary and
        `cat` typed into the Terminal, which is given the keys first."""
        if self.terminal is None:
            return

        self.shown += 1
        path = "/Temporary/m700/%02d-%s.txt" % (self.shown, re.sub(r"\W+", "-", title))
        self.put(text, path)
        x, y = self.terminal
        shown = self.run("log cat").count("(cat) ended")
        self.steps("click %d %d; type cat %s\\n" % (x, y, path))

        # Keys still on their way go to whatever window opens next, and
        # Return is Record in Screenshot's.
        for _ in range(10):
            if self.run("log cat").count("(cat) ended") != shown:
                break

            time.sleep(0.3)


def number(pattern, text, cast=float):
    m = re.search(pattern, text, re.M)
    return cast(m.group(1)) if m else None


class Suite:
    def __init__(self, machine, folder):
        self.m = machine
        self.folder = folder
        self.checks = 0
        self.fails = []
        self.numbers = {}
        self.outputs = {}

    def check(self, ok, complaint):
        self.checks += 1

        if not ok:
            self.fails.append(complaint)
            print("  FAIL: " + complaint)

        return ok

    def note(self, key, value):
        if value is not None:
            self.numbers[key] = value

    def test(self, title, command):
        """A command run over Telnet, kept, shown on the M700, returned."""
        started = time.monotonic()
        command = guest_line(command)
        out = self.m.run(command)
        took = time.monotonic() - started
        self.outputs[title] = out

        with open(os.path.join(self.folder, re.sub(r"\W+", "-", title) + ".txt"), "w") as f:
            f.write(out)

        print("  %-28s %5.1f s" % (title, took))
        self.m.show(title, "--- %s (%s), %.1f s\n%s" % (title, command, took, out))
        return out, took

    # ---- real hardware ----

    def sandboxes(self):
        """**A sandbox on VT-x** (`docs/sandboxes.md` X1-X3), which only a PC
        can try: the kernel's own guest, then Alpine x86-64 - a task's exit
        code, a folder, the network out, and a port carried in and answered
        from this Mac. Alpine is installed as a package first."""
        out = self.m.run("log vm:")
        self.check("vm: VT-x, locked on by the firmware" in out,
                   "the kernel did not find VT-x on: " + out.strip()[-120:])
        self.m.run("install alpine")
        self.m.run("mkdir /Home/Temporary")
        self.m.run("mkdir /Home/Temporary/m700")
        out, _ = self.test("a sandbox's task", "sandbox run alpine -- echo $((6*7)); uname -m; exit 3")
        self.check("\n42\n" in "\n" + out and "x86_64" in out and "exited 3" in out,
                   "Alpine x86-64 did not run a task and say its exit code: " + out.strip()[-200:])
        self.check("Power off not available" not in out, "Linux's halt line reached the console")
        boot = number(r"up in (\d+\.\d+) s", out)

        if boot is not None:
            self.note("sandbox boot s", boot)

        self.m.put('printf "HTTP/1.0 200 OK\\r\\n\\r\\nfrom a sandbox\\n"\n',
                   "/Home/Temporary/m700/serve.sh")
        out, _ = self.test("a sandbox's folder", "sandbox run alpine --share /Home/Temporary/m700:/srv:ro -- "
                                                 "cat /srv/serve.sh")
        self.check("from a sandbox" in out, "a folder shared read only was not read: " + out.strip()[-200:])
        out, _ = self.test("a sandbox's network", "sandbox run alpine --network -- "
                                                  "wget -qO- http://example.com | head -c 40")
        self.check("<!doctype html>" in out.lower() and "exited 0" in out,
                   "a sandbox did not fetch a page through Kosmos: " + out.strip()[-200:])

        got = {}

        def fetch():
            import urllib.request

            for _ in range(10):
                time.sleep(2)

                try:
                    got["page"] = urllib.request.urlopen("http://%s:8081/" % self.m.host, timeout=3).read()
                    return
                except OSError:
                    continue

        import threading

        reader = threading.Thread(target=fetch)
        reader.start()
        self.test("a sandbox's port", "sandbox run alpine --port 8081:80 --share /Home/Temporary/m700:/srv:ro -- "
                                      "timeout 20 nc -l -p 80 -e sh /srv/serve.sh")
        reader.join()
        self.check(got.get("page", b"").strip() == b"from a sandbox",
                   "a page served in a sandbox did not reach the Mac through port 8081: %r"
                   % got.get("page"))


    def sandboxes_together(self, count=6, programs=400):
        """**More sandboxes than processors, all taking page faults**: each
        starts a program again and again, so guests take turns on a core in
        the middle of one. A fault's address from another guest (CR2, which
        the processor leaves to Nebula) ends a program with a fault."""
        import threading

        command = guest_line("sandbox run alpine -- i=0; while [ $i -lt %d ]; do /bin/busybox ls / > /dev/null "
                             "|| echo broken $?; i=$((i+1)); done; echo done $i" % programs)
        said = [""] * count

        def one(i):
            said[i] = T.Session(self.m.host, timeout=240.0).run(command).decode(errors="replace")

        threads = [threading.Thread(target=one, args=(i,)) for i in range(count)]
        for t in threads:
            t.start()
        for t in threads:
            t.join()

        self.outputs["sandboxes together"] = "\n".join(said)

        for i, out in enumerate(said):
            self.check("done %d" % programs in out and "broken" not in out
                       and "segfault" not in out,
                       "sandbox %d of %d running together went wrong: %s" % (i + 1, count, out.strip()[-300:]))


    def network(self):
        # Said half a minute after the start.
        for _ in range(20):
            e1000 = self.m.run("log e1000:")
            if "at 30 s the card counted" in e1000:
                break
            time.sleep(2)

        self.outputs["log e1000"] = e1000
        self.check("its MAC reset as e1000e does it" in e1000,
                   "the I219 was not reset before it was used")
        self.check(re.search(r"a frame to itself went out in \d+ us - it sends", e1000)
                   is not None, "the I219's frame to itself did not go out")
        counted = re.search(r"at 30 s the card counted (\d+) good.*?\n.*?missed (\d+), "
                            r"no buffer (\d+), CRC (\d+); taken (\d+)", e1000, re.S)

        if self.check(counted is not None, "the I219's counts at 30 s were not said"):
            good, missed, _, _, taken = (int(counted.group(i)) for i in range(1, 6))
            # The packages come in during these seconds, at the wire's speed.
            self.check(missed <= good // 1000, "the I219 missed %d frames of %d in its first 30 s"
                       % (missed, good))
            self.check(taken >= good - 2 - good // 1000, "the I219 counted %d good frames and %d "
                       "reached the stack" % (good, taken))

        dhcp = self.m.run("log DHCP:")
        address = re.search(r"an address from DHCP: (\d+\.\d+\.\d+\.\d+)", dhcp)
        router = re.search(r"router (\d+\.\d+\.\d+\.\d+)", dhcp)
        self.check(address is not None, "no address from DHCP in the log")
        gateway = router.group(1) if router else "192.168.1.1"

        out, _ = self.test("ping the router", "ping " + gateway)
        self.check("0% lost" in out, "the router did not answer every ping: "
                   + out.strip().splitlines()[-2:][0] if out.strip() else "nothing")
        self.note("ping router ms", number(r"min/avg/max = [\d.]+/([\d.]+)/", out))
        out, _ = self.test("ping the internet", "ping 8.8.8.8")
        received = number(r"(\d+) received", out, int)
        self.check(received is not None and received >= 3,
                   "8.8.8.8 answered %s of 4 pings" % received)
        self.note("ping internet ms", number(r"min/avg/max = [\d.]+/([\d.]+)/", out))
        out, _ = self.test("a name looked up", "host en.wikipedia.org")
        self.check(re.search(r" is \d+\.\d+\.\d+\.\d+", out) is not None,
                   "en.wikipedia.org was not looked up: " + out.strip()[:120])

    def usb_and_disk(self):
        xhci = self.m.run("log xhci:")
        self.outputs["log xhci"] = xhci
        self.check(", a keyboard," in xhci or ": a keyboard" in xhci,
                   "no USB keyboard was named")
        self.check(": a mouse," in xhci, "no USB mouse was named")
        # A stick, when one is plugged in - a note, not a check: `/Home` has
        # been on the SATA disk since 15 November, and the stick that held it
        # came out (`testing.md` 18.935).
        self.note("usb stick", "named" if ": a stick:" in xhci else "none plugged in")

        out, took = self.test("the machine", "neofetch")
        self.note("neofetch s", round(took, 1))
        self.check(re.search(r"^Disk\s+kfs", out, re.M) is not None,
                   "/Home is not the stick: " + (re.search(r"^Disk.*$", out, re.M) or
                                                 re.search("$", "")).group(0))
        mode = re.search(r"^Display\s+(\d+) x (\d+)", out, re.M)

        if self.check(mode is not None, "the screen's mode was not said"):
            self.check(int(mode.group(1)) >= 1280,
                       "the screen came up at %s x %s" % mode.groups())
            self.numbers["screen"] = "%sx%s" % mode.groups()

        out, _ = self.test("the disk, through /Home", "diskbench /Home 2 1")
        write = re.search(r"^sequential 1 MB x1\s+([\d.]+) MB/s\s+(.+?)\s*$", out, re.M)

        if self.check(write is not None, "diskbench /Home said no sequential row"):
            self.note("/Home read MB/s", float(write.group(1)))
            wrote = re.match(r"([\d.]+) MB/s", write.group(2))
            self.check(wrote is not None, "the stick refused a written megabyte: "
                       + write.group(2))
            self.note("/Home write MB/s", float(wrote.group(1)) if wrote else None)

        self.note("/Home random IOPS", number(r"^random 4 KB x1\s+[\d.]+ MB/s\s+(\d+) IOPS",
                                              out, int))
        out, _ = self.test("the stick's own blocks", "diskbench usb 0 2 1")
        self.note("stick read MB/s", number(r"^sequential 1 MB x1\s+([\d.]+) MB/s", out))

        given_up = [l for l in self.m.run("log xhci:").splitlines()
                    if "failed" in l or "no answer" in l]
        self.check(not given_up, "the USB driver gave up on a transfer:\n    "
                   + "\n    ".join(given_up[-4:]))

    def sound(self):
        hda = self.m.run("log sound:")
        self.check("Intel HDA" in hda, "no sound device was said")
        out, _ = self.test("sound, 400 periods", "audiolag")
        underruns = number(r"UNDERRUNS (\d+)", out, int)
        self.check(underruns == 0, "sound underran %s times" % underruns)
        self.note("sound worst latency us", number(r"worst latency \d+ frames, (\d+) us",
                                                   out, int))

    def vulkan(self):
        """**Vulkan on the GPU** (`docs/gpu3d.md` G7b): Intel's driver, `anv`,
        makes a device on the HD 530, fills half a 64 KB buffer with
        `vkCmdFillBuffer` and the other half by a compute shader, and the
        processor reads every word back - right, and the other half left
        alone. The image is put from this Mac, since nothing installs it."""
        image = os.path.join(ROOT, "build", "user-x86_64", "apps", "anvtest.elf")

        if not self.check(os.path.exists(image), "no anvtest.elf - `make ARCH=x86_64 apps`"):
            return

        stripped = os.path.join(self.folder, "anvtest.elf")
        os.system("x86_64-elf-objcopy --strip-debug '%s' '%s'" % (image, stripped))
        self.m.run("mkdir /Home/Temporary")
        self.m.run("mkdir /Home/Temporary/anv")

        with open(stripped, "rb") as f:
            self.m.session.put(f.read(), "/Home/Temporary/anv/anvtest.elf")

        self.m.put("-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.\n"
                   "-- kosmos: image anvtest.elf\n"
                   'print("anvtest run: " .. use("anvtest.elf").run())\n',
                   "/Home/Temporary/anv/anvrun.lua")
        os.remove(stripped)
        out, _ = self.test("Vulkan on the GPU", "/Home/Temporary/anv/anvrun.lua")
        m = re.search(r"fill=(\d+)/(\d+),(\d+)/(\d+) (\d+)us .*dispatch=(\d+)/(\d+),(\d+)/(\d+) (\d+)us", out)

        if not self.check(m is not None and "mesa=" not in out,
                          "anv did not fill and dispatch cleanly: " + out.strip()[-240:]):
            return

        g = [int(x) for x in m.groups()]
        self.check(g[0] == g[1] and g[2] == g[3], "a fill read back %d/%d, the rest %d/%d"
                   % tuple(g[0:4]))
        self.check(g[5] == g[6] and g[7] == g[8], "a dispatch read back %d/%d, the rest %d/%d"
                   % tuple(g[5:9]))
        self.note("vulkan device us", number(r"device=(\d+)us", out, int))
        self.note("vulkan fill us", g[4])
        self.note("vulkan dispatch us", g[9])
        lat = re.search(r"latency=(\d+)/(\d+)/(\d+)us", out)

        if self.check(lat is not None, "no submit-to-fence latency was said: " + out.strip()[-200:]):
            self.note("vulkan submit to fence us", int(lat.group(2)))
            self.note("vulkan submit to fence worst us", int(lat.group(3)))
            # Heard from the GPU's interrupt (G7e), not on the next tick: the
            # middle was 8 ms when the driver polled (`testing.md` 18.934),
            # and 0.22 ms with the interrupt (18.935).
            self.check(int(lat.group(2)) < 2000, "submit to fence is %s us in the middle - "
                       "is intelgpu hearing the GPU's interrupt?" % lat.group(2))

        self.vulkan_cube()
        self.vulkan_cts()

    def vulkan_cts(self):
        """**Khronos's conformance suite on the GPU** (`docs/gpu3d.md` G7d):
        dEQP-VK linked against `anv` (`vkcts-anv.elf`), over the cases
        `x86-vulkan-cts` runs on lavapipe - `run_vkcts.CASES`, and its
        program - put as `vkcts.elf`, whose name chooses its kit. Held as
        there: the run came to its end, executed cases, and none failed or
        lost the device. The log is read back and a failing case named."""
        import run_vkcts as C

        image = os.path.join(ROOT, "build", "user-x86_64", "apps", "vkcts-anv.elf")

        if not self.check(os.path.exists(image), "no vkcts-anv.elf - `make ARCH=x86_64 apps`"):
            return

        stripped = os.path.join(self.folder, "vkcts.elf")
        os.system("x86_64-elf-strip -o '%s' '%s'" % (stripped, image))
        self.m.run("mkdir /Home/Temporary/cts")

        with open(stripped, "rb") as f:
            self.m.session.put(f.read(), "/Home/Temporary/cts/vkcts.elf")

        os.remove(stripped)
        self.m.put(C.PROGRAM.replace("/Home/apps/vkcts", "/Home/Temporary/cts"),
                   "/Home/Temporary/cts/vkcts.lua")
        out, _ = self.test("dEQP-VK on the GPU", "/Home/Temporary/cts/vkcts.lua")
        m = C.SAID.search(out)

        if not self.check(m is not None, "dEQP-VK did not finish: " + out.strip()[-240:]):
            return

        executed, passed, failed, unsupported, warnings, waived, lost = map(int, m.groups()[:7])
        named = []

        if failed or lost:
            qpa = self.m.session.get("/Home/Temporary/cts/vkcts.qpa").decode(errors="replace")
            named = C.failures(qpa)[:12]

        self.check(m.group(8) == "true", "dEQP-VK's run did not come to its end")
        self.check(executed > 0, "dEQP-VK executed no case")
        self.check(failed == 0 and lost == 0, "dEQP-VK: %d failed and %d lost the device: %s"
                   % (failed, lost, ", ".join(named) or "the log names none"))
        self.note("vulkan cts passed", passed)
        self.note("vulkan cts not supported", unsupported)
        self.note("vulkan cts ms", int(m.group(9)))

    def vulkan_cube(self):
        """**The cube, drawn by the GPU and in a window** (G7c): `vulkantest`'s
        cube on `anv` - its picture held to `run_vulkan.py`'s reference, made
        from the geometry and not from any renderer - and then 300 frames of
        it presented through `VK_KOSMOS_surface`, and the window found on
        the screen by VNC while it is held open."""
        import threading
        import run_vulkan as RV

        args = ", ".join(repr(v) for v in [RV.YAW, RV.PITCH, RV.DISTANCE, RV.FOCAL]
                         + list(RV.COLOURS[0]) + list(RV.COLOURS[1]))
        self.m.put("-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.\n"
                   "-- kosmos: application\n"
                   "-- kosmos: image anvtest.elf\n"
                   "local kit = use(\"anvtest.elf\")\n"
                   "print(\"anvtest cube: \" .. kit.cube(%s))\n"
                   "print(\"anvtest window: \" .. kit.window(%s, 300, %r))\n"
                   "kit.hold(15)\n" % (args, args, RV.STEP),
                   "/Home/Temporary/anv/anvcube.lua")
        said = {}

        def run():
            session = T.Session(self.m.host, timeout=120.0)
            said["out"] = session.run("/Home/Temporary/anv/anvcube.lua").decode(errors="replace")

        runner = threading.Thread(target=run)
        started = time.monotonic()
        runner.start()
        found = None
        viewer = self.m.screen()

        while found is None and time.monotonic() < started + 12 and runner.is_alive():
            time.sleep(1.5)
            viewer.request(False)
            viewer.update()
            frame, width = bytes(viewer.frame), viewer.width
            at = lambda x, y: tuple(frame[(y * width + x) * 3:(y * width + x) * 3 + 3])
            found = RV.find_cube(width, viewer.height, at)

        runner.join()
        out = said.get("out", "")
        self.outputs["the cube on the GPU"] = out
        print("  %-28s %5.1f s" % ("the cube on the GPU", time.monotonic() - started))
        m = re.search(r"anvtest cube: vulkan device=\S+ picture=([#ab.?/]+)", out)
        wrong = (RV.compare(m.group(1).split("/"), RV.cube_expected(), RV.CUBE) if m
                 else "no picture: " + out.strip()[-200:])
        self.check(wrong is None, "the GPU's cube is not the reference's: %s" % wrong)
        w = re.search(r"anvtest window: .*frames=(\d+) ms=(\d+)", out)

        if self.check(w is not None, "the window did not present: " + out.strip()[-200:]):
            self.note("vulkan window frames a second", round(int(w.group(1)) * 1000.0
                                                             / max(1, int(w.group(2))), 1))

        self.check(found is not None, "the cube's window was not found on the screen")

    # ---- real performance ----

    def performance(self):
        out, _ = self.test("pixels", "gfxbench")

        for name, key in (("fill, whole surface", "fill Mpx/s"),
                          ("blit, whole surface", "blit Mpx/s"),
                          ("gfx.disc in C, x1000", "disc in C Mpx/s")):
            self.note(key, number(re.escape(name) + r"\s+\d+ px in\s+\d+ us\s+(\d+) Mpx/s",
                                  out, int))

        out, _ = self.test("the processor taken away", "jitter 2")
        self.note("jitter worst us", number(r"worst gap (\d+) us", out, int))
        self.check(number(r"over 10 ms: (\d+)", out, int) == 0,
                   "something took the processor for more than 10 ms")
        out, _ = self.test("a yield and a round trip", "latency")
        self.note("IPC round trip us", round(1000 * (number(r"an IPC round trip\s+[\d.]+ "
                                                            r"ticks\s+([\d.]+) ms", out) or 0), 1)
                  or None)
        self.check("PASS:" in out, "latency did not pass: " + out.strip()[-200:])

    def busy(self):
        """How long a program waits while others keep every processor busy."""
        out, _ = self.test("a busy machine", "busytest 8")

        for name, key in (("disk 1 MB", "busy disk 1 MB"), ("round trip", "busy round trip"),
                          ("woken late", "busy woken late")):
            line = re.escape(name) + r"\s+mean\s+"
            self.note(key + " mean ms", number(line + r"([\d.]+)", out))
            self.note(key + " worst ms", number(line + r".*worst\s+([\d.]+)", out))

        self.note("busy work done", number(r"work done\s+(\d+)", out, int))
        worst = self.numbers.get("busy disk 1 MB worst ms")
        self.check(worst is not None and worst < 1000,
                   "a megabyte took %s ms from the disk with the machine busy" % worst)

    def frames(self):
        out, _ = self.test("the window manager, busy", "frames 5")
        self.note("frame mean us", number(r"busy\s+[\d.]+ ms total\s+([\d.]+) us mean", out))
        self.note("frame worst ms", number(r"us mean\s+([\d.]+) ms WORST", out))
        self.note("compose ns a pixel", number(r"([\d.]+) ns a pixel", out))

        # A frame is 16 ms. What was running, and the log, when one took 50.
        if (self.numbers.get("frame worst ms") or 0) > 50:
            self.test("a slow frame, and what runs", "profile 3")

            with open(os.path.join(self.folder, "a-slow-frame-log.txt"), "w") as f:
                f.write(self.m.run("log all"))

    # ---- every application ----

    def applications(self):
        names = sorted(n[:-4] for n in os.listdir(os.path.join(ROOT, "user", "bin", "apps"))
                       if n.endswith(".lua") and n[:-4] not in SKIP)
        everything = names + INSTALLED
        batches = [everything[i:i + BATCH] for i in range(0, len(everything), BATCH)]
        died_before = len(self.died())

        for k, batch in enumerate(batches, 1):
            pids = []

            for app in batch:
                said = self.m.run("open %s %s" % (app, ARGS.get(app, ""))).strip()
                started = "started" in said
                self.check(started, "%s did not open: %s" % (app, said[-160:]))

            # Launched by name the log says `launched tracker`, by path
            # `launched /Home/Apps/Doom/doom.lua`; and each opens its window
            # when it reaches `ui.window`, so the arranging waits for all.
            launched = {}
            deadline = time.monotonic() + 30

            while time.monotonic() < deadline:
                # One word: `log` keeps the last forty matches, and "wm:"
                # matched every line the window manager says.
                log = self.m.run("log launched")

                for app in batch:
                    for m in re.finditer(r"wm: launched %s -> (true|false) ?(\d*)"
                                         % re.escape(app), log):
                        launched[app] = m

                if len(launched) == len(batch):
                    break

                time.sleep(1)

            for app in batch:
                m = launched.get(app)

                if self.check(m is not None and m.group(1) == "true",
                              "%s was not launched" % app) and m.group(2):
                    pids.append(m.group(2))

            time.sleep(3)
            self.m.run("tile")
            time.sleep(2)

            if k == 1:
                self.frames()
                self.busy()

            picture = os.path.join(self.folder, "apps-%d.png" % k)
            started = time.monotonic()
            self.m.steps("shot " + picture)
            self.note("whole frame by VNC s", round(time.monotonic() - started, 1))
            print("  applications %d of %d: %s" % (k, len(batches), ", ".join(
                os.path.basename(a).replace(".lua", "") for a in batch)))

            for pid in pids:
                self.m.run("kill " + pid)

            time.sleep(1)

        died = self.died()
        self.check(len(died) <= died_before, "an application died:\n    "
                   + "\n    ".join(died[-4:]))

    def died(self):
        """A process's death as the system says it, and not this suite's own
        `log` command echoed into the log."""
        return [l for l in self.m.run("log died:").splitlines()
                if " died: " in l and "telnetd:" not in l]


def history(numbers, version):
    """This run's numbers beside the last run's, and kept."""
    path = os.path.join(OUT, "history.jsonl")
    before = None

    if os.path.exists(path):
        with open(path) as f:
            lines = [l for l in f if l.strip()]

        if lines:
            before = json.loads(lines[-1])

    with open(path, "a") as f:
        f.write(json.dumps({"version": version, "at": time.strftime("%Y-%m-%d %H:%M"),
                            "numbers": numbers}) + "\n")

    rows = []

    for key, value in numbers.items():
        old = before["numbers"].get(key) if before else None
        change = ""

        if isinstance(value, (int, float)) and isinstance(old, (int, float)) and old:
            pct = 100.0 * (value - old) / old
            change = "  (%s: %s, %+.0f%%)" % (before["version"], old, pct)

        rows.append("  %-24s %s%s" % (key, value, change))

    return rows


def main(argv):
    restart = "--restart" in argv
    hosts = [a for a in argv if not a.startswith("--")]
    host = hosts[0] if hosts else ADDRESS
    version = open(os.path.join(ROOT, "VERSION")).read().strip()
    folder = os.path.join(OUT, "%s-%s" % (version, time.strftime("%Y%m%d-%H%M%S")))
    os.makedirs(folder, exist_ok=True)
    began = time.monotonic()
    restart_s = None

    if restart:
        print("m700: restarting %s into what is served" % host)
        started = time.monotonic()

        if T.restart(host, 300.0) != 0:
            print("FAIL: the M700 did not come back")
            return 1

        restart_s = round(time.monotonic() - started, 1)

    m = Machine(host)
    m.connect()
    s = Suite(m, folder)
    banner = m.run("neofetch")
    running = re.search(r"Kosmos (\d+\.\d+\.\d+)", banner)

    if restart:
        s.check(running is not None and running.group(1) == version,
                "the M700 runs %s, not %s" % (running and running.group(1), version))

    s.note("restart s", restart_s)

    # The counts the I219 says at 30 s, and the desktop settled.
    uptime = lambda: number(r"^Uptime\s+(\d+) seconds?", m.run("neofetch"), int)
    up = uptime()

    while up is not None and up < 35:
        time.sleep(35 - up)
        up = uptime()

    # A Terminal for Diego to watch, given the keys.
    m.run("open terminal")
    time.sleep(2)
    where = m.windows().get("Terminal")

    if where:
        x, y, w, h = where
        m.terminal = (x + w // 2, y + h // 2)

    m.run("mkdir /Temporary/m700")
    m.show("the M700 suite", "the M700 suite: Kosmos %s on %s, from the Mac\n" % (version, host))

    print("m700: real hardware")
    s.network()
    s.usb_and_disk()
    s.sound()
    s.sandboxes()
    s.sandboxes_together()
    s.vulkan()
    print("m700: real performance")
    s.performance()
    print("m700: every application")
    s.applications()

    rows = history(s.numbers, version)
    took = time.monotonic() - began

    with open(os.path.join(folder, "results.json"), "w") as f:
        json.dump({"version": version, "checks": s.checks, "fails": s.fails,
                   "numbers": s.numbers, "seconds": round(took)}, f, indent=2)

    summary = ("%s: %d of %d checks on the M700 in %d:%02d\n" %
               ("FAIL" if s.fails else "PASS", s.checks - len(s.fails), s.checks,
                took // 60, took % 60)
               + "".join("  FAIL: %s\n" % f for f in s.fails)
               + "\n".join(rows) + "\n")
    m.run("open terminal")
    time.sleep(2)
    where = m.windows().get("Terminal")

    if where:
        x, y, w, h = where
        m.terminal = (x + w // 2, y + h // 2)

    m.show("the summary", summary)
    print()
    print(summary)
    print("m700: pictures and outputs in %s" % os.path.relpath(folder, ROOT))
    return 1 if s.fails else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
