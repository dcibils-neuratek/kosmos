#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Motion (`docs/astra.md` 4.4, A5), driven and read back over Telnet.

A5a, the minimise outline:

  1. **Tracker, put away** as the Deskbar's button asks, and an outline runs from where the
     window was to its button in the bar - a rectangle the bar sent
     (`places`), inside the bar's window, and not the bottom-middle the
     window manager falls back to - and finishes, having drawn frames.
  2. **Raising it** runs the outline back, from the button to the window.
  3. **Reduce motion**, told to the window manager as Appearance tells it,
     makes the next minimise a cut: the window goes, and no outline runs.

A5b, a window opening:

  4. **Calculator opens** from 96% and see-through, in frames, and a key
     pressed the moment it starts reaches it while it is still opening -
     the window has the keys from the first frame, and only its picture
     catches up.
  5. Under Reduce motion, a window opens as a cut.

A5c, a window closing:

  6. **Calculator closed** fades and shrinks out from its last picture, in
     frames, after it has left the window list; under Reduce motion the
     second one closes as a cut.

A5d, menus and panels:

  7. **The Kosmos menu** fades in; **quick settings** (Super A) and **the
     switcher** (Super Tab) fade in and rise, each in frames.
  8. **A notification's banner** slides in from the right, in frames.

Usage: run_motion.py IMAGE
"""

import os
import re
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import scratch                                              # noqa: E402

WORK = scratch.directory("motion")
_DISK = os.path.join(WORK, "disk.img")
subprocess.run([os.path.join(os.path.dirname(HERE), "build", "host", "lua"),
                os.path.join(HERE, "kfs.lua"), "create", _DISK, "16"],
               check=True, capture_output=True, cwd=os.path.dirname(HERE))
os.environ["KOSMOS_DISK"] = _DISK

import run_screenshot as R                                  # noqa: E402
import run_servers as S                                     # noqa: E402

# Tracker, which the boot opens, put away or raised again by its handle from
# the window manager's list - every page of it, six windows a page - with
# the requests the Deskbar's button sends. A window that goes while the pages
# are read moves the rest up, so a title not found is looked for again.
def ask(what, title="Tracker"):
    return ('local found\n'
            'for _ = 1, 5 do\n'
            '  local from, list = 1, {}\n'
            '  while from do\n'
            '    local r = fs.send("/Running/wm", { type = "windows", from = from }) or {}\n'
            '    for _, w in ipairs(r.windows or {}) do list[#list + 1] = w end\n'
            '    from = r.more\n'
            '  end\n'
            '  for _, w in ipairs(list) do\n'
            '    if w.title == "%s" then\n'
            '      found = true\n'
            '      local a, why = fs.send("/Running/wm", { type = "%s", window = w.handle })\n'
            '      print("%s " .. tostring(a and a.ok) .. " " .. tostring(a and a.error or why))\n'
            '    end\n'
            '  end\n'
            '  if found then break end\n'
            'end\n') % (title, what, what.upper())

LAUNCH = ('print("LAUNCH " .. tostring(fs.send("/Running/wm", '
          '{ type = "launch", program = "/Kosmos/Apps/calc.lua" }).ok))\n')

NOTIFY = ('local notify = use("/Kosmos/Libraries/notify.lua")\n'
          'print("NOTIFY " .. tostring(notify.post{ title = "Motion", body = "A banner" }))\n')

REDUCE = ('print("REDUCE " .. tostring(fs.send("/Running/wm", '
          '{ type = "theme", reduce_motion = true }).ok))\n')

SHADOW = ('print("SHADOW " .. tostring(fs.send("/Running/wm", '
          '{ type = "theme", shadow = true }).ok))\n')

RECT = r"(-?\d+),(-?\d+) (\d+)x(\d+)"


def shadow_beside(before, after):
    """How many rows have a run of at least 12 pixels a little darker than
    before, just left of the first pixel that changed altogether."""
    width, height, old = R.pixel_reader(before)
    _, _, new = R.pixel_reader(after)
    rows = 0

    for y in range(40, height - 120, 2):
        run = 0
        for x in range(width):
            was, now = old(x, y), new(x, y)
            if was == now:
                run = 0
            elif all(0 <= a - b <= 60 for a, b in zip(was, now)):
                run += 1
            else:
                break
            if run >= 12:
                rows += 1
                break
    return rows


def differing(before, after, box):
    """How many pixels of `box` are not as they were."""
    x0, y0, w, h = box
    _, _, old = R.pixel_reader(before)
    _, _, new = R.pixel_reader(after)
    return sum(old(x, y) != new(x, y) for y in range(y0, y0 + h) for x in range(x0, x0 + w))


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
    telnet, web = scratch.port(), scratch.port()
    guest = S.boot(image, telnet, web)
    checks, fails, said = 0, [], {}

    def check(ok, complaint):
        nonlocal checks

        if ok:
            checks += 1
        else:
            fails.append(complaint)

    def line(pattern, mark, seconds=20):
        end = time.time() + seconds
        while time.time() < end:
            guest._read_available()
            text = guest.seen[mark:]
            m = re.search(pattern, text[:text.rfind("\n") + 1])
            if m:
                return m
            time.sleep(0.2)
        return None

    def keys(down, *names):
        guest._qmp("input-send-event", {"events": [
            {"type": "key", "data": {"down": down, "key": {"type": "qcode", "data": n}}}
            for n in names]})
        time.sleep(0.25)

    def faded(what, mark):
        m = line(r"wm: motion fade %s done, (\d+) frames in (\d+) ms" % re.escape(what), mark, 10)
        said["fade " + what] = m.group(0).strip() if m else None
        check(m is not None and int(m.group(1)) >= 2,
              f"{what} did not fade in, in frames: {said['fade ' + what]}")

    def rect(m, at=0):
        return tuple(int(v) for v in m.groups()[at:at + 4])

    def inside(r, box):
        return (r[0] >= box[0] and r[1] >= box[1]
                and r[0] + r[2] <= box[0] + box[2] and r[1] + r[3] <= box[1] + box[3])

    try:
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        bar = line(r"wm: window Deskbar at " + RECT, 0, 10)
        session = S.connect(telnet)

        for name, text in (("raise", ask("raise")), ("minimise", ask("minimise")),
                           ("reduce", REDUCE), ("shadow", SHADOW), ("launch", LAUNCH),
                           ("close", ask("close", "Calculator")), ("notify", NOTIFY)):
            session.put(text.encode(), "/Temporary/%s.lua" % name)

        width, height, _ = R.parse_ppm(guest.screendump())
        fallback = (width // 2 - 24, height - 48, 48, 48)

        # Tracker's window, which is not the desktop: the desktop is called
        # Tracker too, and covers the screen below the bar.
        line(r"wm: window Tracker at " + RECT, 0, 30)
        time.sleep(3)
        guest._read_available()
        opened = None
        for m in re.finditer(r"wm: window Tracker at " + RECT, guest.seen):
            if int(m.group(3)) < width:
                opened = m
        check(opened is not None, "the boot opened no Tracker window")

        # ---- 1: minimised, and the outline into the bar ----
        mark = len(guest.seen)
        said["minimised"] = session.run("/Temporary/minimise.lua").decode(errors="replace").strip()
        gone = line(r"wm: minimised Tracker", mark, 10)
        run = line(r"wm: motion minimise from " + RECT + " to " + RECT + r"\r?\n", mark, 10)
        done = line(r"wm: motion minimise done, (\d+) frames in (\d+) ms", mark, 10)
        said["minimise"] = run.group(0).strip() if run else None
        said["minimise done"] = done.group(0).strip() if done else None

        check(gone is not None, f"Tracker was not minimised: {said['minimised']}")
        check(run is not None, "no outline ran on minimise")

        if run and opened:
            check(rect(run) == rect(opened),
                  f"the outline started at {rect(run)}, the window was at {rect(opened)}")
        if run and bar:
            to = rect(run, 4)
            check(to != fallback,
                  f"the outline went to the fallback {fallback}: the bar never said "
                  f"where Tracker's button is")
            check(inside(to, rect(bar)),
                  f"the outline's end {to} is not inside the bar {rect(bar)}")
        check(done is not None and int(done.group(1)) >= 2,
              f"the outline did not run frames: {said['minimise done']}")

        # ---- 2: raised, and the outline back ----
        mark = len(guest.seen)
        said["raise"] = session.run("/Temporary/raise.lua").decode(errors="replace").strip()
        back = line(r"wm: motion restore from " + RECT + " to " + RECT + r"\r?\n", mark, 10)
        said["restore"] = back.group(0).strip() if back else None

        check(back is not None, f"no outline ran on restore: {said['raise']}")
        if back and run and opened:
            check(rect(back) == rect(run, 4) and rect(back, 4) == rect(opened),
                  f"the restore ran {said['restore']}, the minimise {said['minimise']}")
        line(r"wm: motion restore done", mark, 10)
        time.sleep(1)

        # ---- 4: a window opening, and a key to it at once ----
        # The key has 150 ms to land in, and a busy Mac can send it late, which
        # says nothing of Kosmos: then the window is closed and opened again.
        for attempt in range(4):
            mark = len(guest.seen)
            session.run("/Temporary/launch.lua")
            end = time.time() + 30
            started = None
            while time.time() < end and not started:
                guest._read_available()
                started = re.search(r"wm: motion open Calculator\r?\n", guest.seen[mark:])
            if started:
                guest._qmp("input-send-event", {"events": [
                    {"type": "key", "data": {"down": True, "key": {"type": "qcode", "data": "5"}}}]})
                guest._qmp("input-send-event", {"events": [
                    {"type": "key", "data": {"down": False, "key": {"type": "qcode", "data": "5"}}}]})
            opened_done = line(r"wm: motion open Calculator done, (\d+) frames in (\d+) ms, "
                               r"(\d+) keys", mark, 10)

            if started is None or opened_done is None or int(opened_done.group(3)) >= 1:
                break

            time.sleep(1)
            mark = len(guest.seen)
            session.run("/Temporary/close.lua")
            line(r"wm: motion close Calculator done", mark, 10)
            time.sleep(1)

        said["open"] = opened_done.group(0).strip() if opened_done else None

        check(started is not None, "Calculator opened with no motion")
        check(opened_done is not None and int(opened_done.group(1)) >= 2,
              f"the opening drew no frames: {said['open']}")
        check(opened_done is not None and int(opened_done.group(3)) >= 1,
              f"a key pressed as it opened did not reach it while it opened: {said['open']}")
        time.sleep(1)

        # ---- 6: and closing it ----
        mark = len(guest.seen)
        said["close"] = session.run("/Temporary/close.lua").decode(errors="replace").strip()
        closing = line(r"wm: motion close Calculator\r?\n", mark, 10)
        closed = line(r"wm: closed Calculator", mark, 10)
        close_done = line(r"wm: motion close Calculator done, (\d+) frames in (\d+) ms", mark, 10)
        said["close done"] = close_done.group(0).strip() if close_done else None
        check(closed is not None, f"Calculator did not close: {said['close']}")
        check(closing is not None, "Calculator closed with no motion")
        check(close_done is not None and int(close_done.group(1)) >= 2,
              f"the closing drew no frames: {said['close done']}")
        time.sleep(1)

        # ---- 7: a menu, quick settings and the switcher ----
        mark = len(guest.seen)
        guest.mouse_to(*R._to_tablet(12, 12, width, height))
        time.sleep(0.3)
        guest.mouse_button(True)
        time.sleep(0.2)
        guest.mouse_button(False)
        faded("menu", mark)
        keys(True, "esc")
        keys(False, "esc")
        time.sleep(1)

        said["shadows on"] = session.run("/Temporary/shadow.lua").decode(errors="replace").strip()
        time.sleep(1)
        plain = guest.screendump()
        mark = len(guest.seen)
        keys(True, "meta_l")
        keys(True, "a")
        keys(False, "a")
        keys(False, "meta_l")
        faded("Quick Settings", mark)

        # Its shadow is there when the fade ends, with nothing else drawn.
        shaded = shadow_beside(plain, guest.screendump())
        said["shadow"] = f"{shaded} rows"
        check(shaded >= 100, f"Quick Settings' shadow was not drawn beside it: {shaded} rows")
        keys(True, "esc")
        keys(False, "esc")
        time.sleep(1.5)

        # The window in front closed, the one behind has the focus again and
        # looks as it did: its lights, and its shadow beside the header.
        session.run("/Temporary/raise.lua")
        time.sleep(1)
        x, y, w, _ = rect(opened)
        header = (x - 16, y, w + 32, 46)
        plain = guest.screendump()

        session.run("/Temporary/launch.lua")
        line(r"wm: motion open Calculator done", mark, 10)
        time.sleep(0.5)
        gone = len(guest.seen)
        session.run("/Temporary/close.lua")
        line(r"wm: motion close Calculator done", gone, 10)
        time.sleep(1)
        left = differing(plain, guest.screendump(), header)
        said["after Calculator"] = f"{left} pixels differ"
        check(left <= 20, f"closing the window in front left {left} pixels of the one behind as they were")

        mark = len(guest.seen)
        keys(True, "meta_l")
        keys(True, "tab")
        keys(False, "tab")
        faded("switcher", mark)
        keys(False, "meta_l")
        time.sleep(1)

        # ---- 8: a banner ----
        mark = len(guest.seen)
        said["notify"] = session.run("/Temporary/notify.lua").decode(errors="replace").strip()
        faded("banner", mark)
        time.sleep(1)

        # ---- 3: Reduce motion makes it a cut ----
        mark = len(guest.seen)
        said["reduce"] = session.run("/Temporary/reduce.lua").decode(errors="replace").strip()
        check(line(r"wm: reduce motion true", mark, 10) is not None,
              f"the window manager did not take Reduce motion: {said['reduce']}")

        mark = len(guest.seen)
        session.run("/Temporary/minimise.lua")
        cut = line(r"wm: minimised Tracker", mark, 10)
        time.sleep(1.5)
        guest._read_available()
        check(cut is not None, "Tracker was not minimised under Reduce motion")
        check("wm: motion minimise" not in guest.seen[mark:],
              "an outline ran under Reduce motion")

        # ---- 5: and a window opens as a cut ----
        mark = len(guest.seen)
        session.run("/Temporary/launch.lua")
        cut_open = line(r"wm: window Calculator at ", mark, 30)
        time.sleep(1.5)
        guest._read_available()
        check(cut_open is not None, "Calculator did not open under Reduce motion")
        check("wm: motion open" not in guest.seen[mark:],
              "a window opened with motion under Reduce motion")

        mark = len(guest.seen)
        session.run("/Temporary/close.lua")
        cut_close = line(r"wm: closed Calculator", mark, 10)
        time.sleep(1.5)
        guest._read_available()
        check(cut_close is not None, "Calculator did not close under Reduce motion")
        check("wm: motion close" not in guest.seen[mark:],
              "a window closed with motion under Reduce motion")
    finally:
        guest._read_available()
        with open("build/x86_64/motion-guest.log", "w") as f:
            f.write(guest.seen)
        guest.close()

    for k, v in said.items():
        print(f"  {k}: {v}")

    if fails:
        print(f"FAIL: {len(fails)} of {checks + len(fails)} checks on motion:")
        for f in fails:
            print("  - " + f)
        sys.exit(1)

    print(f"PASS: {checks} checks on motion (A5)")


if __name__ == "__main__":
    main()
