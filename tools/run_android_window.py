#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Android's screen in a Kosmos window: Android's A3 (`docs/android.md`).

The machine of A2 (`run_android_boot.py`, `tools/android_suite.py`), with
`cage` running `waydroid show-full-ui` - Android's whole screen as one
Wayland window, drawn by SwiftShader, through `cage` and virtio-gpu into the
screen region the Linux window shows. Held to:

  * **booted**, as A2 is;
  * **the launcher's pixels in the window**: QEMU's own screen, read where
    the window says its picture is, drawn in many colours - Android's home
    screen, not cage's black or Linux's console;
  * **a click opens an application**, after Back from Settings: the
    launcher's icons and where each is, as Android itself reports them
    (uiautomator, through the guest's watcher); one of them clicked with
    QEMU's tablet - through Kosmos's pointer, the window started with
    `--pointer touch`, virtio-input as a touchscreen, `cage` and Waydroid -
    and the activity in front changing from the launcher to another
    package's;
  * **the picture following it**: the window's picture changed after;
  * **the Install sheet**: the APK handed over read before Android is up -
    Notes, version 1.7.0, able to run here - and Install pressed;
  * **an APK installed while Android runs**: `--install`, the drop's door,
    copies one into Downloads once Android is up, the guest's watcher
    finds it on a later pass, and the window says it was installed;
  * **the agent answers** (`docs/androidapp.md` 2.4): a request left in
    the control folder before boot, `open com.android.settings`, answered
    `ok`; Android's applications listed there with their icons, and listed
    again with Notes added after the APK is installed;
  * **the header's tools**: Escape is Back from Settings; Home clicked
    brings the launcher back in front, and Recent Applications clicked
    changes Android's screen;
  * **The setup sheet**, Set Up pressed, and F-Droid installed once.
  * **An APK handed over** by a second copy of the window, through the
    control folder: asked about after the first, and cancelled.
  * **A launcher per application**: Notes's written once installed, the
    launcher list opening it by name, and taken out when Notes is removed.
  * **Screenshot** and **Android Settings...**: a PNG in Captures, and
    4 GB and Start with Kosmos chosen and kept.
  * **Applications...**: from the dots, every application listed, Notes
    with Remove, and Remove taking it out of Android;
  * **the wheel scrolls**: Settings, opened by name before the click, moved
    by three notches of QEMU's wheel - the window's short drag of a finger
    on a touchscreen - and still five seconds later, so it did not fling.

**Long, and outside the gate**, like A2, and longer: Android draws its
launcher in software after it boots, and uiautomator and dumpsys each take
a while on one emulated core - expect an hour or more under TCG.

The screens are kept in `build/gate/arm-android-window*.ppm`, with what it
said and Waydroid's accounts as `arm-android-window.*`.

Usage: run_android_window.py <image>
"""

import os
import re
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import android_suite as A                                     # noqa: E402
import run_screenshot as R                                    # noqa: E402

APP = "dbus-run-session waydroid show-full-ui"
SCREEN = "800x600"
# An icon clicked is one of these where the launcher has one, so a run is
# like the last; any labelled icon when it has none of them.
# An APK handed to the window to install, as a drop on it would be.
APK = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
                   "build", "downloads", "apk", "org.fossify.notes_13.apk")
PREFERRED = ("Settings", "Files", "Clock", "Calculator", "Gallery", "Contacts", "Calendar")


def main():
    image = sys.argv[1]
    disk, repo = A.prepare("android-window", tell=True, open_package="com.android.settings",
                           place=[APK], requests=["open com.android.settings"],
                           handed=["/Home/" + os.path.basename(APK)])
    httpd = A.serve(repo)
    guest = A.machine(image, disk)
    failed, checks = [], 0

    def check(ok, complaint):
        nonlocal checks
        checks += 1
        if not ok:
            failed.append(complaint)

    def colours(px, py, pw, ph):
        width, height, pixel = R.pixel_reader(guest.screendump())
        return {pixel(x, y) for y in range(py, py + ph, 8) for x in range(px, px + pw, 8)}

    # Each row of the picture, sampled every eighth pixel across.
    def strips(px, py, pw, ph):
        width, height, pixel = R.pixel_reader(guest.screendump())
        return [tuple(pixel(x, y) for x in range(px, px + pw, 8)) for y in range(py, py + ph)]

    # With KOSMOS_SHOTS set, the screen is saved there each time Android
    # says a different application is in front.
    shots = os.environ.get("KOSMOS_SHOTS")
    shot = {"seen": 0, "n": 0}

    def shoot():
        if not shots:
            return
        new = fronts(shot["seen"])
        shot["seen"] = len(guest.seen)
        if new:
            time.sleep(20)
            shot["n"] += 1
            name = "%02d-%s.ppm" % (shot["n"], new[-1].split("/")[0])
            open(os.path.join(shots, name), "wb").write(guest.screendump())
            print("saved %s" % name, flush=True)

    def fronts(since):
        return re.findall(r"kosmos-android: front (\S+)", guest.seen[since:].replace("\r", ""))

    try:
        at = A.open_android(guest, httpd.server_address[1], APP, SCREEN,
                            more="--install /Home/" + os.path.basename(APK))

        # The Install sheet for the APK handed over, read before Android is
        # up, and Install pressed.
        asked = A.until(guest, r"android: install sheet (\S+) (\S*) runs (\w+); Install at (\d+),(\d+)",
                        at, 300)
        check(asked is not None and asked.groups()[:3] == ("org.fossify.notes", "1.7.0", "yes"),
              "the Install sheet did not read Notes's APK: %r"
              % (asked.group(0) if asked else re.findall(r"android: [^\n]*", guest.seen[at:])[-5:]))

        if asked:
            time.sleep(3)
            sheet = guest.screendump()

            with open(os.path.join(A.logs(), "arm-android-window-install.ppm"), "wb") as f:
                f.write(sheet)

            sw, sh, _ = R.pixel_reader(sheet)
            # Before the press: the next sheet is said as Install is pressed.
            mark = len(guest.seen)
            guest.mouse_to(*R._to_tablet(int(asked.group(4)), int(asked.group(5)), sw, sh))
            time.sleep(0.5)
            guest.mouse_button(True)
            time.sleep(0.1)
            guest.mouse_button(False)

            # The same APK handed over as a second window would hand it,
            # asked about next, and Cancel pressed.
            again = A.until(guest, r"android: install sheet org\.fossify\.notes \S* runs \w+; "
                            r"Install at \d+,\d+; Cancel at (\d+),(\d+)", mark, 60)
            check(again is not None, "an APK handed over was not asked about: %r"
                  % re.findall(r"android: [^\n]*", guest.seen[mark:])[-5:])

            if again:
                time.sleep(2)
                guest.mouse_to(*R._to_tablet(int(again.group(1)), int(again.group(2)), sw, sh))
                time.sleep(0.5)
                guest.mouse_button(True)
                time.sleep(0.1)
                guest.mouse_button(False)
        A.set_up(guest, at, check, APP)
        took = A.booted(guest, at, check, 7200)
        shown = A.until(guest, r"android: picture at (\d+),(\d+), (\d+)x(\d+)", at, 60)
        check(shown is not None, "the window never said where its picture is: %r" % guest.seen[-800:])

        if took is not None and shown:
            px, py, pw, ph = (int(v) for v in shown.groups())

            # The launcher, drawn: many colours where cage's black was.
            many, deadline = 0, time.monotonic() + 1800

            while time.monotonic() < deadline:
                many = len(colours(px, py, pw, ph))

                if many >= 40:
                    break

                time.sleep(20)

            check(many >= 40, "Android's launcher was not drawn in the window: %d colours" % many)

            with open(os.path.join(A.logs(), "arm-android-window-launcher.ppm"), "wb") as f:
                f.write(guest.screendump())

            size = A.until(guest, r"kosmos-android: display Physical size: (\d+)x(\d+)", at, 900)
            check(size is not None, "Android did not say its display's size: %r" % guest.seen[-800:])

            # The icons, as Android sees them, and the launcher in front.
            listed = A.until(guest, r"kosmos-android: (no icons[^\n]*|uiautomator said[^\n]*|front \S+)",
                             at, 1800)
            icons = re.findall(r"kosmos-android: icon \[(\d+),(\d+)\]\[(\d+),(\d+)\] ([^\n]+)",
                               guest.seen[at:].replace("\r", ""))
            check(icons, "Android reported no icons on its launcher: %r"
                  % (listed.group(0) if listed else guest.seen[-800:]))

            # The wheel over Settings, which the session opens first: three
            # notches toward the person scroll it, and once the finger lifts
            # it stays where it stopped - a short drag held still, not a
            # fling. The status bar is left out, since its clock can change.
            settings = A.until(guest, r"kosmos-android: front com\.android\.settings", at, 600)
            check(settings is not None, "Settings did not open by name: %r" % fronts(at)[-3:])

            if settings:
                time.sleep(30)
                width, height, _ = R.pixel_reader(guest.screendump())
                gy, gh = py + ph // 10, ph - ph // 10
                top = strips(px, gy, pw, gh)

                with open(os.path.join(A.logs(), "arm-android-window-settings.ppm"), "wb") as f:
                    f.write(guest.screendump())

                guest.mouse_to(*R._to_tablet(px + pw // 2, py + ph // 2, width, height))
                time.sleep(0.5)

                for _ in range(3):
                    guest.mouse_button(True, "wheel-down")
                    time.sleep(0.05)
                    guest.mouse_button(False, "wheel-down")
                    time.sleep(0.1)

                # Still: two pictures five seconds apart the same.
                scrolled, still = strips(px, gy, pw, gh), False
                end = time.monotonic() + 90

                while time.monotonic() < end and not still:
                    time.sleep(5)
                    now = strips(px, gy, pw, gh)
                    still, scrolled = now == scrolled, now

                check(still, "Settings did not come to rest after the wheel")

                # How far it moved: the shift that lines most of the first
                # picture's rows up with the last's. A row of one colour
                # lines up anywhere, so only rows with something drawn count.
                drawn = [r for r in range(gh) if len(set(top[r])) > 1]

                def matching(d):
                    return sum(1 for r in drawn if r >= d and top[r] == scrolled[r - d])

                shift = max(range(gh // 2 + 32), key=matching)
                check(32 <= shift <= gh // 2,
                      "three notches of the wheel moved Settings %d pixels, not 32 to %d: "
                      "not scrolled, or flung" % (shift, gh // 2))
                print("android-window: three notches scrolled Settings %d pixels" % shift, flush=True)

                with open(os.path.join(A.logs(), "arm-android-window-wheel.ppm"), "wb") as f:
                    f.write(guest.screendump())

                # Back to the launcher for the click.
                mark = len(guest.seen)
                guest.sendkey("esc")
                A.until(guest, r"kosmos-android: front (?!com\.android\.settings)\S+", mark, 120)

            fronted = re.findall(r"kosmos-android: front (\S+)", guest.seen[at:].replace("\r", ""))
            launcher = next((f for f in reversed(fronted) if "launcher" in f), None)
            check(launcher is not None, "Android never said its launcher is in front: %r" % fronted[-3:])

            if icons and size and launcher:
                aw, ah = int(size.group(1)), int(size.group(2))
                home = launcher.split("/")[0]
                pick = next((i for i in icons if i[4].strip() in PREFERRED), icons[0])
                l, t, r, b = (int(v) for v in pick[:4])
                x, y = px + (l + r) // 2 * pw // aw, py + (t + b) // 2 * ph // ah
                width, height, _ = R.pixel_reader(guest.screendump())
                before = colours(px, py, pw, ph)
                opened = None

                # A press and a release a tenth apart - a tap, not a hold -
                # and once more after Back if nothing opened.
                for attempt in range(2):
                    mark = len(guest.seen)
                    guest.mouse_to(*R._to_tablet(x, y, width, height))
                    time.sleep(0.5)
                    guest.mouse_button(True)
                    time.sleep(0.1)
                    guest.mouse_button(False)
                    end = time.monotonic() + 600

                    while time.monotonic() < end and opened is None:
                        time.sleep(5)
                        guest._read_available()
                        shoot()
                        opened = next((f for f in fronts(mark) if f.split("/")[0] != home), None)

                    if opened:
                        break

                    guest.sendkey("esc")
                    time.sleep(30)

                check(opened is not None,
                      "clicking %r at %d,%d did not open an application - in front: %r"
                      % (pick[4], x, y, fronts(at)[-3:]))

                if opened:
                    time.sleep(30)
                    after = colours(px, py, pw, ph)
                    check(len(before ^ after) >= 10,
                          "the window's picture did not change when %s opened" % opened)

                    # The header's Home, then Recent Applications: the
                    # launcher in front again, then its picture changed.
                    tools = A.until(guest, r"android: tools back (\d+),(\d+) home (\d+),(\d+) "
                                    r"recent (\d+),(\d+) dots (\d+),(\d+)", at, 5)
                    check(tools is not None, "the window never said where its tools are")

                    if tools:
                        hx, hy, rx, ry, dx, dy = (int(v) for v in tools.groups()[2:])

                        def click(cx, cy):
                            guest.mouse_to(*R._to_tablet(cx, cy, width, height))
                            time.sleep(0.5)
                            guest.mouse_button(True)
                            time.sleep(0.1)
                            guest.mouse_button(False)

                        mark = len(guest.seen)
                        click(hx, hy)
                        went = A.until(guest, r"kosmos-android: front " + re.escape(home), mark, 120)
                        check(went is not None, "Home in the header did not bring the launcher "
                              "back: %r" % fronts(mark)[-3:])
                        time.sleep(20)
                        homed = strips(px, py + ph // 10, pw, ph - ph // 10)
                        click(rx, ry)
                        end, moved = time.monotonic() + 90, False

                        while time.monotonic() < end and not moved:
                            time.sleep(5)
                            moved = strips(px, py + ph // 10, pw, ph - ph // 10) != homed

                        check(moved, "Recent Applications in the header did not change "
                              "Android's screen")

                        with open(os.path.join(A.logs(), "arm-android-window-recent.ppm"), "wb") as f:
                            f.write(guest.screendump())

                        # A launcher for Notes, written once it was
                        # installed, and the launcher pad showing it.
                        wrote = A.until(guest, r"android: launcher wrote org\.fossify\.notes", at, 120)
                        check(wrote is not None, "no launcher was written for Notes: %r"
                              % re.findall(r"android: launcher [^\r\n]*", guest.seen[at:]))

                        # Opened from the launcher list (the bare desktop
                        # has no dock for the grid): "notes" typed and
                        # Return, which starts Notes's launcher, and Notes
                        # in front of Android's screen.
                        if wrote:
                            import run_lock as K
                            time.sleep(12)
                            mark = len(guest.seen)
                            K.chord(guest, "meta_l", "spc")
                            check(A.until(guest, r"wm: launched launchpad", mark, 60) is not None,
                                  "Super Space did not open the launcher list")
                            time.sleep(4)
                            K.typed(guest, "notes")
                            time.sleep(4)

                            with open(os.path.join(A.logs(), "arm-android-window-pad.ppm"), "wb") as f:
                                f.write(guest.screendump())

                            guest.sendkey("ret")
                            opened = A.until(guest, r"kosmos-android: agent: open org\.fossify\.notes - (.*)",
                                             mark, 120)
                            check(opened is not None and opened.group(1).strip() == "ok",
                                  "Notes's launcher did not open Notes: %r"
                                  % (opened.group(0) if opened else
                                     re.findall(r"(?:wm|android): [^\r\n]*", guest.seen[mark:])[-8:]))
                            check(A.until(guest, r"kosmos-android: front org\.fossify\.notes", mark, 60)
                                  is not None, "Notes did not come to the front: %r" % fronts(mark))
                            time.sleep(3)

                            with open(os.path.join(A.logs(), "arm-android-window-opened.ppm"), "wb") as f:
                                f.write(guest.screendump())

                            click(hx, hy)
                            time.sleep(5)

                        # Applications..., from the dots: Notes in its list
                        # with Remove, and removed by it.
                        click(hx, hy)
                        time.sleep(10)
                        mark = len(guest.seen)
                        click(dx, dy)
                        item = A.until(guest, r"menu item Applications\.\.\. at (\d+),(\d+)", mark, 30)
                        check(item is not None, "the dots did not offer Applications...")

                        if item:
                            mark = len(guest.seen)
                            click(int(item.group(1)), int(item.group(2)))
                            listed = A.until(guest, r"android: sheet (\d+) applications; Done at "
                                             r"(\d+),(\d+)", mark, 30)
                            notes = r"android: row org\.fossify\.notes (\w+) at (\d+),(\d+)"
                            row = re.search(notes, guest.seen[mark:])

                            # Turned toward the person until Notes's row shows.
                            for _ in range(20):
                                if row or not listed:
                                    break
                                guest.mouse_to(*R._to_tablet(int(listed.group(2)), py + ph // 2,
                                                             width, height))
                                guest.mouse_button(True, "wheel-down")
                                guest.mouse_button(False, "wheel-down")
                                row = A.until(guest, notes, mark, 3)
                            check(listed is not None and int(listed.group(1)) >= 5,
                                  "the Applications sheet did not list Android's applications: %r"
                                  % guest.seen[-600:])
                            check(row is not None and row.group(1) == "Remove",
                                  "Notes was not in the sheet with Remove: %r"
                                  % (row.group(0) if row else re.findall(r"android: row [^\n]*",
                                                                         guest.seen[mark:])))
                            time.sleep(5)

                            with open(os.path.join(A.logs(), "arm-android-window-apps.ppm"), "wb") as f:
                                f.write(guest.screendump())

                            if row:
                                mark = len(guest.seen)
                                click(int(row.group(2)), int(row.group(3)))
                                gone = A.until(guest, r"kosmos-android: agent: remove "
                                               r"org\.fossify\.notes - (.*)", mark, 180)
                                check(gone is not None and gone.group(1).strip() == "ok",
                                      "Remove did not take Notes out: %r"
                                      % (gone.group(0) if gone else guest.seen[-600:]))
                                check(A.until(guest, r"android: removed org\.fossify\.notes", mark, 30)
                                      is not None, "the sheet did not take Notes's row away")
                                check(A.until(guest, r"android: launcher removed org\.fossify\.notes", mark, 60)
                                      is not None, "Notes's launcher stayed after it was removed")

                            if listed:
                                click(int(listed.group(2)), int(listed.group(3)))

                        # Screenshot, from the dots: a PNG in Captures.
                        time.sleep(3)
                        mark = len(guest.seen)
                        click(dx, dy)
                        item = A.until(guest, r"menu item Screenshot at (\d+),(\d+)", mark, 30)
                        check(item is not None, "the dots did not offer Screenshot")

                        if item:
                            mark = len(guest.seen)
                            click(int(item.group(1)), int(item.group(2)))
                            shot = A.until(guest, r"android: screenshot (/Home/Captures/android-\S+\.png)",
                                           mark, 30)
                            check(shot is not None, "Screenshot saved nothing: %r" % guest.seen[-600:])

                        # Android Settings..., from the dots' foot: 4 GB
                        # chosen and Start with Kosmos turned on, both kept.
                        time.sleep(3)
                        mark = len(guest.seen)
                        click(dx, dy)
                        item = A.until(guest, r"menu item Android Settings\.\.\. at (\d+),(\d+)", mark, 30)
                        check(item is not None, "the dots did not offer Android Settings...")

                        if item:
                            mark = len(guest.seen)
                            click(int(item.group(1)), int(item.group(2)))
                            told = (r"android: settings memory (\d+) startup (\w+) disk ([^;]*); "
                                    r"4 GB at (\d+),(\d+); switch at (\d+),(\d+); Done at (\d+),(\d+)")
                            first = A.until(guest, told, mark, 30)
                            check(first is not None and first.group(1) == "3072" and first.group(2) == "off",
                                  "Android Settings did not open on 3 GB, off: %r"
                                  % (first.group(0) if first else guest.seen[-600:]))

                            if first:
                                check("used" in first.group(3),
                                      "Android Settings did not show the disk's use: %r" % first.group(3))
                                mark = len(guest.seen)
                                click(int(first.group(4)), int(first.group(5)))
                                click(int(first.group(6)), int(first.group(7)))
                                after = A.until(guest, r"android: settings memory 4096 startup on", mark, 30)
                                check(after is not None, "4 GB and Start with Kosmos were not taken: %r"
                                      % re.findall(r"android: settings [^;]*", guest.seen[mark:]))
                                time.sleep(3)

                                with open(os.path.join(A.logs(), "arm-android-window-settings.ppm"), "wb") as f:
                                    f.write(guest.screendump())

                                click(int(first.group(8)), int(first.group(9)))

            with open(os.path.join(A.logs(), "arm-android-window.ppm"), "wb") as f:
                f.write(guest.screendump())

        # The APK, copied into Downloads once Android was up, found by the
        # guest's watcher while it ran, installed, and said by the window.
        if took is not None:
            name = os.path.basename(APK)
            got = A.until(guest, r"android: (installed|not installed) " + re.escape(name), at, 600)
            check(got is not None and got.group(1) == "installed",
                  "the APK handed to the window was not installed: %r"
                  % (got.group(0) if got else re.findall(r"kosmos-android: [^\n]*" + re.escape(name)
                                                         + r"[^\n]*", guest.seen[at:])))
            check(re.search(r"android: installing " + re.escape(name), guest.seen[at:]) is not None,
                  "the window never copied the APK into Downloads")

        # F-Droid, carried in the package, installed the first time.
        if took is not None:
            check(A.until(guest, r"android: installed fdroid\.apk", at, 300) is not None,
                  "F-Droid was not installed the first time Android was up: %r"
                  % re.findall(r"android: [^\r\n]*fdroid[^\r\n]*", guest.seen[at:]))

        # The agent: the request answered, and the applications listed
        # before and after the APK.
        if took is not None:
            said = A.until(guest, r"kosmos-android: agent: open com\.android\.settings - (.*)", at, 120)
            check(said is not None and said.group(1).strip() == "ok",
                  "the agent did not open Settings: %r" % (said.group(0) if said else guest.seen[-800:]))
            lists = re.findall(r"kosmos-android: apps: (\d+), (\d+) with an icon; added ([^\r\n]*)",
                               guest.seen[at:])
            check(any(int(n) >= 5 and int(n) == int(icons) for n, icons, _ in lists),
                  "the agent did not list Android's applications with icons: %r" % lists)
            check(any("org.fossify.notes" in added.split() for _, _, added in lists),
                  "Notes was not added to the list once installed: %r" % lists)

        check("android: serial: kosmos-session: ended" not in guest.seen[at:],
              "the session ended while Android was running: %r" % guest.seen[-1500:])
    finally:
        transcript = guest.seen
        guest.close()
        httpd.shutdown()

    A.keep(transcript, disk, "arm-android-window")

    if failed:
        print("FAIL: %d of %d checks on Android's screen in a Kosmos window:" % (len(failed), checks))
        for f in failed:
            print("  " + f)
        lines = [l for l in transcript.replace("\r", "").split("\n") if "kosmos-android:" in l]
        print("--- what Android's session said ---\n" + "\n".join(lines[-40:]))
        print("--- the guest said ---\n" + transcript[-4000:])
        return 1

    print("PASS: %d checks on Android's screen in a Kosmos window (LineageOS 20 by Waydroid in "
          "cage, drawn by SwiftShader into the Linux window; an icon clicked through Kosmos's "
          "pointer and virtio-input, and its application in front; the wheel over Settings "
          "scrolling it without a fling)" % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())
