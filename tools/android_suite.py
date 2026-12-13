#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""What Android's two long suites share (`docs/android.md` A2, A3): a
`/Home` with Android's sandbox image on it, this Mac serving Alpine's
packages, the ARM machine started, and the Linux window opened on Android's
own disk - set up the first time, then booted from it into `cage`.

**The image** is the one the Linux window starts, `Sandboxes/Images/alpine`,
made with Alpine's `lts` kernel built here with `process_vm_readv` (`tools/alpine.py
--kernel kosmos`, `tools/linuxkernel.py`: binder, A1, and ART's null checks, D8).
**Android** is its package as it installs: the Android application and its
images (`tools/android_image.py`) in `/Home/Apps/Android`, which the window
shares with Linux and the session points Waydroid at. The suites open the
Android application, which opens the Linux window.

**The disk** is `/Home/Sandboxes/android.img`, 2 GB - Alpine, Waydroid and
Android's userdata. **The memory** is the application's 3 GB, D2's figure.

Not a suite itself: `run_android_boot.py` and `run_android_window.py` are.
"""

import functools
import http.server
import os
import re
import shutil
import subprocess
import sys
import threading
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import run_screenshot as R                                   # noqa: E402
import scratch                                               # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)

# What the first run installs, as the Android application says it: Linux's
# session, a bus, and Waydroid - which brings LXC, Python, dnsmasq, iptables
# and gbinder with it (`waydroid` in Alpine 3.24's community repository).
with open(os.path.join(ROOT, "user", "installed", "Android", "android.lua")) as _f:
    PACKAGES = re.search(r'local PACKAGES = "([^"]+)"', _f.read()).group(1)
DISK = "/Home/Sandboxes/android.img"
DISK_MB = 2048


def logs():
    os.makedirs(os.path.join(ROOT, "build", "gate"), exist_ok=True)
    return os.path.join(ROOT, "build", "gate")


def prepare(name, tell=False, install=(), open_package=None, arch="aarch64", place=(),
            requests=(), handed=()):
    """The /Home folder and its disk image, and this Mac's copy of Alpine's
    packages, for `arch`. Answers (disk image, repository folder), or exits
    saying why."""
    folder = scratch.path(name + "-home")
    disk = scratch.path(name + "-home.img")
    image = os.path.join(folder, "Sandboxes", "Images", "alpine")

    shutil.rmtree(folder, ignore_errors=True)
    os.makedirs(image)

    with open(os.path.join(image, "package.txt"), "w") as f:
        f.write("name        alpine\ntitle       Alpine Linux\nkind        sandbox\n"
                "about       Alpine Linux 3.24.2, on a kernel built here\n")

    # What the guest's watcher reads to say more than "booted" (alpine.py).
    os.makedirs(os.path.join(folder, "Downloads"))

    if tell:
        open(os.path.join(folder, "Downloads", ".kosmos-android-tell"), "w").close()

    # APKs the session installs once Android has booted, and the package it
    # opens (alpine.py): `install` is a list of files, `open` a package name.
    for apk in install:
        shutil.copy(apk, os.path.join(folder, "Downloads"))

    if open_package:
        with open(os.path.join(folder, "Downloads", ".kosmos-android-open"), "w") as f:
            f.write(open_package)

    # Requests waiting in the control folder for the guest's agent
    # (`docs/androidapp.md` 2.4), a line each, answered once Android is up.
    control = os.path.join(folder, "Sandboxes", "Android")
    os.makedirs(control, exist_ok=True)
    for n, line in enumerate(requests, 1):
        with open(os.path.join(control, "suite%d.req" % n), "w") as f:
            f.write(line + "\n")

    # Paths handed to the window as a second copy of it would hand them
    # (`android.hand_over`), each a file in the control folder's `handed`.
    if handed:
        os.makedirs(os.path.join(control, "handed"))
    for n, path in enumerate(handed, 1):
        with open(os.path.join(control, "handed", "suite%d.apk" % n), "w") as f:
            f.write(path)

    # Files put at the top of /Home, for a suite to hand the window later.
    for path in place:
        shutil.copy(path, folder)

    repo = None

    # The kernel, built once (Docker) and kept in build/linux.
    if not os.path.exists(os.path.join(HERE, "..", "build", "linux", arch, "Image")):
        if subprocess.run([sys.executable, os.path.join(HERE, "linuxkernel.py"),
                           "--arch", arch]).returncode != 0:
            raise SystemExit("FAIL: linuxkernel.py would not build Linux")

    # The Android package as it installs (`docs/android.md`): its
    # application and its images in /Home/Apps/Android.
    app = os.path.join(folder, "Apps", "Android")
    os.makedirs(app)
    shutil.copy(os.path.join(ROOT, "user", "installed", "Android", "android.lua"), app)

    for step in ([sys.executable, os.path.join(HERE, "alpine.py"), "--arch", arch, "--kernel", "kosmos", image],
                 [sys.executable, os.path.join(HERE, "android_image.py"), "--arch", arch, app],
                 [sys.executable, os.path.join(HERE, "alpine_repo.py"), arch]
                 + PACKAGES.split() + ["e2fsprogs"]):
        made = subprocess.run(step, capture_output=True, text=True)

        if made.returncode != 0:
            raise SystemExit("FAIL: %s would not run:\n%s%s"
                             % (os.path.basename(step[1]), made.stdout, made.stderr))

        sys.stderr.write(made.stderr)

        if step[1].endswith("alpine_repo.py"):
            repo = made.stdout.strip()

    # Room for what is in the folder - Android's images are 2.4 GB of it -
    # and the disk the window makes, with some to spare.
    held = sum(os.path.getsize(os.path.join(top, f)) for top, _, files in os.walk(folder) for f in files)
    home_mb = held * 105 // 100 // (1024 * 1024) + DISK_MB + 768
    made = subprocess.run([sys.executable, os.path.join(HERE, "homeimage.py"), folder, disk, str(home_mb)],
                          capture_output=True, text=True)

    if made.returncode != 0:
        raise SystemExit("FAIL: homeimage.py would not run:\n%s%s" % (made.stdout, made.stderr))

    return disk, repo


def serve(folder):
    """A folder served from this Mac, which QEMU gives the guest at 10.0.2.2."""
    httpd = http.server.ThreadingHTTPServer(
        ("0.0.0.0", 0), functools.partial(http.server.SimpleHTTPRequestHandler, directory=folder))
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    return httpd


def machine(image, disk):
    # A region is at most half the machine's memory (`memobj_pages_max`),
    # so Android's 3 GB needs more than 6 GB here.
    R.virtualize("7G")
    R.extra_args(image, ["-drive", "file=%s,format=raw,if=none,id=home" % disk,
                         "-device", R.device(image, "blk") + ",drive=home",
                         "-netdev", "user,id=net0",
                         "-device", R.device(image, "net") + ",netdev=net0"])
    return R.Guest(image, 120)


# What the window says when its sandbox has gone.
GONE = r"android: (Android stopped|Android didn't start|Couldn't create the disk)"


def until(guest, pattern, since, seconds):
    """A pattern in what the machine said since a point, or None in time,
    or at once when Linux has stopped."""
    end = time.monotonic() + seconds

    while time.monotonic() < end:
        said = guest.seen[since:].replace("\r", "")
        found = re.search(pattern, said)

        if found:
            return found

        if re.search(GONE, said):
            return None

        time.sleep(1)
        guest._read_available()

    return None


def open_android(guest, port, app, screen, processors=1, more=""):
    """The network up, then the Linux window opened on Android's disk with
    `app` in `cage`, on `processors`. Answers where in the transcript it
    began."""
    guest.wait_for("kosmos> ", "reached a prompt")
    at = len(guest.seen)
    guest.type('for _ = 1, 100 do local i = fs.net_info("/Network") if i and i.address '
               'and i.address ~= "\\0\\0\\0\\0" then break end sys.sleep(25) end print("NET" .. "-UP")')
    until(guest, r"NET-UP", at, 60)

    at = len(guest.seen)
    # The Android application, its options given first so they win.
    guest.type('wm android:--tell %s --processors %d --disk %d --app "%s" --repo http://10.0.2.2:%d/v3.24 %s'
               % (screen, processors, DISK_MB, app, port, more))
    return at


def press(guest, x, y):
    """A click at a place on the screen."""
    w, h, _ = R.pixel_reader(guest.screendump())
    guest.mouse_to(*R._to_tablet(x, y, w, h))
    time.sleep(0.5)
    guest.mouse_button(True)
    time.sleep(0.1)
    guest.mouse_button(False)


def set_up(guest, at, check, app):
    """The window's first run, said as it goes: the setup sheet's Set Up
    pressed, its disk made, Alpine and Waydroid installed, and Linux booted
    from the disk into `cage`."""
    sheet = until(guest, r"android: setup sheet (\d+) MB fits (\w+); Set Up at (\d+),(\d+)", at, 300)
    check(sheet is not None and sheet.group(1) == str(DISK_MB) and sheet.group(2) == "yes",
          "the setup sheet did not ask, at %d MB: %r" % (DISK_MB, sheet.group(0) if sheet else guest.seen[-800:]))
    if sheet:
        time.sleep(2)
        with open(os.path.join(logs(), "android-setup-sheet.ppm"), "wb") as f:
            f.write(guest.screendump())
        press(guest, int(sheet.group(3)), int(sheet.group(4)))
        check(until(guest, r"android: set up chosen", at, 60) is not None, "Set Up was not taken")
    check(until(guest, r"android: Creating disk, %d of %d MB" % (DISK_MB, DISK_MB), at, 1200)
          is not None, "the window did not make Android's disk: %r" % guest.seen[-800:])
    check(until(guest, r"android: set up", at, 3600) is not None,
          "Alpine and Waydroid were not installed onto Android's disk: %r" % guest.seen[-2000:])
    check(until(guest, r"android: serial: kosmos-session: cage " + re.escape(app), at, 900) is not None,
          "Linux did not start from Android's disk into cage: %r" % guest.seen[-2000:])


def booted(guest, at, check, seconds):
    """Android set up, its container listening, and booted - by its own
    word, `sys.boot_completed`. Answers the seconds it said it took."""
    said = until(guest, r"kosmos-android: (container service listening|failed: [^\n]*)", at, 1800)
    check(said is not None and said.group(1).startswith("container"),
          "Waydroid's container service did not start: %r"
          % (said.group(0) if said else guest.seen[-2000:]))

    if not said or not said.group(1).startswith("container"):
        return None

    said = until(guest, r"kosmos-android: (booted, sys\.boot_completed=1 after (\d+) s|failed: [^\n]*)",
                 at, seconds)
    check(said is not None and said.group(1).startswith("booted"),
          "Android did not boot - sys.boot_completed never 1: %r"
          % (said.group(0) if said else guest.seen[-2000:]))

    if not said or not said.group(2):
        return None

    return int(said.group(2))


def keep(transcript, disk, name):
    """What the run said, and Waydroid's own accounts off the /Home disk -
    read on this Mac once the machine has stopped."""
    with open(os.path.join(logs(), name + ".serial"), "w", errors="replace") as f:
        f.write(transcript)

    for log in (".kosmos-waydroid-init.log", ".kosmos-waydroid.log", ".kosmos-waydroid-lxc.log",
                ".kosmos-cage.log"):
        out = os.path.join(logs(), name + log.replace(".kosmos-", "."))
        if os.path.exists(out):
            os.remove(out)                  # never a stale copy from an earlier run
        subprocess.run([os.path.join(ROOT, "build", "host", "lua"), os.path.join(HERE, "kfs.lua"),
                        "get", disk, "/Home/Downloads/" + log,
                        out],
                       capture_output=True, cwd=ROOT)
