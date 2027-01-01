#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""System Monitor (`docs/sysmonitor.md`, `docs/sysmonitor-redesign.md`): the
window, the Overview, and the Processor, Memory, Graphics, Disks, Network,
Heat and power and Programs pages, in two boots that run side by side, and
a third with twenty-four cores.

`wm deskbar:--bar top,sysmon:--tell,spin:600` - the Deskbar as a bar at
the top, which is where its meters are, System Monitor saying what it
shows, and a process for its End to end.

- **The inventory check** (*How it is tested*): System Monitor prints the
  label and value of every row of `docs/sysmonitor.md`'s inventory on every
  page it can show, a row number each, and this holds them to the document
  itself - read here, not copied - for rows 1 to 86, 96 to 99 and 102:
  each on its own page (1-18 and 96-99 the CPU page, 19-41 Programs but
  for the kernel's limits, 21-24, on Memory,
  42-60 the GPU, 61-74 Disks, 75-86 Network, 102 Heat and power), each
  whose "Goes to" names Memory or Heat and power on that page too (S6),
  and each whose "Goes to" names the Overview on the Overview as well -
  where this machine has the part: under QEMU there is no GPU tile, so the
  GPU's rows are not asked of the Overview there. **A row missing
  from its page fails the suite.** It is the "lose nothing"
  contract made into a check that is never deleted; each later step widens
  `ROWS`.
- **QEMU's absences**: no GPU tile and no GPU row in the sidebar, in the
  driver's words; the GPU page's "No supported GPU" with the driver's
  "no GPU this driver knows" (row 59) and its power and temperature not
  measured; no battery; and "not measured on this machine" for every heat
  and speed row, on the CPU page, the Overview and Heat and power, for
  each core's temperature, and for TjMax, PL1, its window and PL2, which
  Heat and power draws for the first time (S6) - never a nought that
  looks like a reading.
- **Memory and who ran** (S6): the address spaces' pool said as so many of
  its most, a lane read for every core with its ticks, and game mode
  "off" once the CPU page has asked the window manager.
- **The cost of a sample** said, by the counter and the collector, in the
  shape the M700 is to be read in (`--tell`; the numbers here are TCG's
  and are not held to anything).
- **Pages opened by a click**: the Overview's Processor, Memory and Disks
  rows and the sidebar's, each page's first line read. A row pressed and
  slid off before the release opens nothing. Heat and power has no row,
  since QEMU measures neither.
- **One size**: no page changes the window's size.
- **A core's histogram**: each bar the busiest of its samples, worked out
  again here from the samples the window told.
- **The sentence** at the top of the Overview, held to the limits it is
  judged by and to the numbers told beside it.
- **Monitor's checks, moved here with its window** from `run_sysapps.py`:
  each pace held to the counter, the processor's name and features, speed
  and heat of each core shown and hidden with the page growing and the
  window staying, and Super+Control+Right moving the window.
- **Processes' checks, moved here with its table** from `run_sysapps.py`
  (S4): the page opened from the sidebar, each heading that sorts by
  something new pressed - and one twice - and the order held to what this
  works out from the rows the page printed; a heading pressed and slid off
  sorting nothing; a row with no file after every row with one; Nebula's
  row at ring 0.
- **Process Viewer's own, moved here when S9 retired it** with
  `run_sysapps.py`: every row's privilege, System Monitor's file and the
  console's none, the threads, how each draws and its memory as a size,
  Nebula's own memory, the name column dragged wider and kept, the
  headings' menu by a right click - and, before the window opens, `clocks`
  saying QEMU's processor keeps no heat or power and the processor's speed
  asked for on the boot line heard.
- **End on `spin`**: its row chosen, End pressed, and the process gone
  from the list after it.
- **The strip**: the process chosen has its minute at once, from before it
  was chosen - its share and memory over more than the moment of the
  click.
- **The Programs page** (R8): with all eleven columns shown none ends past
  the table's right edge; a row pressed opens where it is and moves those
  under it down, the window as it was; End is in the row that opened; an
  arrow key opens the next row.
- **Memory** (R5): the programs using it most in order, and its two rows
  that open making the page taller, the window as it was. **Heat and
  power** (R5) has no figure, histogram or row under QEMU.
- **The Deskbar's meters open the Overview** (inventory row 103).

**The second half, `--io`** (S5), boots with a FAT stick and a network
card, a program named `reader` reading the stick's file and one named
`pull` asking this Mac for a megabyte at a time, and opens System Monitor
on its GPU page by GPU Monitor's old name (`wm gpumon:--tell`, which S9
makes System Monitor on that page) - Disk Monitor's and Network
Monitor's checks, moved here from `run_diskmon.py` and `run_netmon.py`:

- the GPU page opened from outside, saying there is no GPU in the
  driver's words (GPU Monitor's, from `run_gpumon.py`);
- the inventory's rows 42-86 on their pages again, with the stick and the
  card there;
- the stick's row in the Disks page's list pressed and it chosen, a
  rate of reading on it, `reader` the busiest program by its name, and
  its minute mirrored - `io_in` blue above the centre line, none below;
- the sidebar's Network opening its page, a rate in from `pull`'s
  megabytes, `pull`'s connection the busiest by its name, its minute
  mirrored the same way;
- the drives' rates adding up to the figures at the top (R6), and every
  connection's program in the list with its connections counted;
- the rows of the Disks and Network pages that open, opened and closed;
- "Bits a Second" from the dots, heard;
- the Programs page's four columns as it first opens, and its search: the
  name typed leaves the programs with it in their names and no other;
- **the strip** gaining what S5 adds: `reader` chosen on the Processes
  page has the stick among its drives, and `pull` its connection to this
  Mac.

**Every check has a control**, run in the same boot over what the guest
said with one thing broken - a row's line taken out, a heat row given a
nought, a GPU tile put in, half the samples a pace should have, two rows
of a sorted list swapped, the line saying the ended process went taken
out, a strip with no minute, Nebula at ring 3 - and each must fail. `--controls` runs them alone, on the host, over lines written
here.

Usage: run_sysmon.py IMAGE
       run_sysmon.py IMAGE --io
       run_sysmon.py IMAGE --cores   (twenty-four of them: no word cut)
       run_sysmon.py --controls
"""

import os
import re
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

DOC = os.environ.get("KOSMOS_SYSMON_DOC") or os.path.join(ROOT, "docs", "sysmonitor.md")

# The rows of the inventory this step's pages answer for, each on the page
# that is its home. S8 adds 87-93.
ROWS = list(range(1, 87)) + list(range(96, 100)) + [102]
HOMES = ((range(1, 19), "cpu"), (range(21, 25), "memory"), (range(19, 42), "processes"), (range(42, 61), "gpu"),
         (range(61, 75), "disks"), (range(75, 87), "network"), (range(96, 100), "cpu"),
         (range(102, 103), "heat"))

# A page a row's "Goes to" names besides its home, which tells it too
# (S6): "Processes band; Memory; Overview" is row 21 on Memory as well.
ALSO = (("Memory", "memory"), ("Heat and power", "heat"))


def also(goes):
    """The pages besides the home and the Overview that `goes` names."""
    places = [g.strip() for g in goes.split(";")]

    return [page for word, page in ALSO if any(p.startswith(word) for p in places)]

# The part a row's Overview tile is - asked of the Overview only where the
# machine has that part (*Nothing that is absent gets a tile*). Row 85 is
# the Overview's header, which every machine has.
PARTS = ((range(42, 61), "gpu"), (range(61, 75), "disks"), (range(75, 85), "network"),
         (range(86, 87), "network"))


def part(n):
    for rows, name in PARTS:
        if n in rows:
            return name

    return None


def home(n):
    """The page row `n` is told on, besides the Overview."""
    for rows, page in HOMES:
        if n in rows:
            return page

    return None

UNMEASURED = "not measured on this machine"

# What QEMU's processor does not give, by row: the speed now, the
# package's heat and power, why it is held, each core's speed.
QEMU_UNMEASURED = (6, 7, 8, 9, 12)

TOLD = re.compile(r"sysmon: row (\d+) (\w+): (.*?) = (.*)")


def inventory():
    """The document's rows: number -> where it goes, as written there."""
    rows = {}

    with open(DOC, encoding="utf-8") as f:
        for line in f:
            m = re.match(r"^\| (\d+) \| (.*) \| (.*) \| (.*) \|\s*$", line)

            if m:
                rows[int(m.group(1))] = m.group(4)

    return rows


def told(text):
    """What the window said, the latest of each: (row, page) -> value."""
    out = {}

    for m in TOLD.finditer(text):
        out[(int(m.group(1)), m.group(2))] = m.group(4).strip()

    return out


def missing(said, doc, rows=ROWS, parts=None):
    """Each row of `rows` not told on the page the document sends it to.
    `parts` is the set of parts this machine has - the sidebar's rows - and
    None is every part."""
    out = []

    for n in rows:
        goes = doc.get(n)

        if goes is None:
            out.append("row %d is not in docs/sysmonitor.md's inventory" % n)
            continue

        if not said.get((n, home(n))):
            out.append("row %d is not on the %s page" % (n, home(n)))

        for page in also(goes):
            if page != home(n) and not said.get((n, page)):
                out.append("row %d goes to %s (%s) and is not there" % (n, page, goes))

        present = parts is None or part(n) is None or part(n) in parts

        if "Overview" in goes and present and not said.get((n, "overview")):
            out.append("row %d goes to the Overview (%s) and is not there" % (n, goes))

    return out


def unmeasured_wrong(said, temperatures):
    """The QEMU rows that say anything but that they are not measured."""
    out = []

    for n in QEMU_UNMEASURED:
        for page in ("cpu", "overview", "heat"):
            v = said.get((n, page))

            if v is not None and v != UNMEASURED:
                out.append("row %d on %s says %r" % (n, page, v))

    if temperatures != UNMEASURED:
        out.append("each core's temperature says %r" % temperatures)

    return out


def heat_absent_wrong(said, limits):
    """Heat and power under QEMU (S6): the GPU's power, TjMax, PL1, its
    window and PL2 each not measured, and no battery."""
    out = []

    if said.get((54, "heat")) != UNMEASURED:
        out.append("Heat and power's GPU power under QEMU says %r" % said.get((54, "heat")))

    m = re.fullmatch(r"TjMax (.+); PL1 (.+); its window (.+); PL2 (.+)", limits or "")

    if not m:
        out.append("the limits were not said: %r" % limits)
    else:
        for name, v in zip(("TjMax", "PL1", "its window", "PL2"), m.groups()):
            if v != UNMEASURED:
                out.append("%s under QEMU says %r" % (name, v))

    if not (said.get((102, "heat")) or "").startswith("none"):
        out.append("Heat and power has a battery under QEMU: %r" % said.get((102, "heat")))

    return out


def spaces_wrong(line):
    """The address spaces' pool, drawn for the first time: so many of its most."""
    m = re.fullmatch(r"(\d+) of (\d+)", line or "")

    if not m or int(m.group(1)) < 1 or int(m.group(2)) < int(m.group(1)):
        return ["the Memory page did not say the address spaces' pool: %r" % line]

    return []


def who_wrong(said):
    """Who ran (rows 96-97): a lane read for every core, its ticks, and
    switches counted."""
    out = []
    m = re.fullmatch(r"(\d+) lanes, (\d+) read, (\d+) ticks each", said.get((96, "cpu")) or "")

    if not m or int(m.group(1)) < 1 or m.group(1) != m.group(2) or int(m.group(3)) < 1:
        out.append("not every core's lane was read: %r" % said.get((96, "cpu")))

    if not re.fullmatch(r"\d+", said.get((97, "cpu")) or "") or int(said[(97, "cpu")]) < 1:
        out.append("no switches a second counted: %r" % said.get((97, "cpu")))

    return out


def game_wrong(said):
    """Game mode (row 99), asked of the window manager while the CPU page
    showed: off, since nothing here asked for it."""
    v = said.get((99, "cpu"))

    return [] if v == "off" else ["game mode was not heard from the window manager: %r" % v]


# The first line each page says when it is shown (S6's two).
FIRST = {
    "memory": r"\d+ of \d+ MB used · Nebula .+",
    "disks": r".+, /.+",
}


def first_wrong(page, got):
    if got is not None and re.fullmatch(FIRST[page], got):
        return []

    return ["the %s page was not shown: %r" % (page, got)]


NO_GPU = "No supported GPU"


def gpu_absent_wrong(said, side, gpu_temperature):
    """The GPU page under QEMU: the card's and the page's sentences (row 59),
    its power and temperature not measured, and no GPU row in the sidebar."""
    out = []
    v = said.get((59, "gpu")) or ""

    if NO_GPU not in v or "no GPU this driver knows" not in v:
        out.append("the GPU page did not say there is no GPU in GPU Monitor's words: %r" % v)

    if said.get((54, "gpu")) != UNMEASURED:
        out.append("the GPU page's power under QEMU says %r" % said.get((54, "gpu")))

    if gpu_temperature != UNMEASURED:
        out.append("the GPU page's temperature under QEMU says %r" % gpu_temperature)

    if "gpu" in side:
        out.append("a GPU row in the sidebar under QEMU")

    return out


def tiles_wrong(tiles, gpu_why, battery):
    """What the Overview has that QEMU has not, or lacks that every machine has."""
    out = []
    names = [t.strip() for t in (tiles or "").split(",")]

    for want in ("cpu", "memory", "busiest"):
        if want not in names:
            out.append("no %s row: %r" % (want, tiles))

    for absent in ("gpu", "heat"):
        if absent in names:
            out.append("a %s row under QEMU: %r" % (absent, tiles))

    if gpu_why != "no GPU this driver knows":
        out.append("the GPU's absence not said in the driver's words: %r" % gpu_why)

    if battery != "none":
        out.append("a battery under QEMU: %r" % battery)

    return out


# ---- Processes' headings, moved here from `run_sysapps.py` (S4) ----

# What each column sorts by, from a printed row, and which way it starts:
# the same table as `SORT_BY` and `DOWN_FIRST` in `proctable.lua`
# for the columns this presses.
KEY = {
    "id":        lambda r: r["id"],
    "name":      lambda r: r["name"].lower(),
    "file":      lambda r: r["file"],
    "threads":   lambda r: r["threads"],
    "privilege": lambda r: r["level"],
}
DOWN_FIRST = {"threads", "privilege"}

# Each heading that sorts by something new, and one of them twice.
SORTS = (("id", False), ("id", True), ("name", False), ("file", False),
         ("threads", True), ("privilege", True))


def parse(line):
    """The rows a `... rows:` or `... sorted by ...:` line printed, in its
    order: `id:name:threads:privilege:file`, `; ` between two."""
    rows = []

    for item in (line or "").split("; "):
        parts = item.strip().split(":", 4)

        if len(parts) != 5:
            continue

        ident, name, threads, priv, path = parts
        rows.append({
            "id": int(ident), "name": name,
            "threads": None if threads == "-" else int(threads),
            "priv": priv,
            "level": 1 if priv in ("EL1", "EL2", "ring 0") else 0,
            "file": None if path == "-" else path,
        })

    return rows


def expected(rows, key, down):
    """`rows` as the table's `in_order` sorts them."""
    get = KEY[key]
    have = [r for r in rows if get(r) is not None]
    none = [r for r in rows if get(r) is None]

    have.sort(key=lambda r: r["id"])
    have.sort(key=get, reverse=down)       # stable: ties stay by id
    none.sort(key=lambda r: r["id"])
    return have + none


def order_wrong(got, key, down):
    """What is wrong with `got` as the order sorting by `key` gives."""
    want = expected(got, key, down)

    if [r["id"] for r in got] == [r["id"] for r in want]:
        return []

    return ["sorted by %s, %s, the order is %s where it should be %s"
            % (key, "descending" if down else "ascending",
               [r["id"] for r in got], [r["id"] for r in want])]


def swapped(rows, key):
    """`rows` with the first two that differ in `key` swapped - a sorted
    list made wrong, for a control - or None when all agree."""
    get = KEY[key]

    for i in range(len(rows) - 1):
        if get(rows[i]) != get(rows[i + 1]):
            out = list(rows)
            out[i], out[i + 1] = out[i + 1], out[i]
            return out

    return None


def sort_checks(heads, press, slide, said, now, check, prefix):
    """Every heading in `SORTS` pressed, a table's order held to `expected`,
    and a heading slid off before the release sorting nothing. `prefix` is
    what the table's lines begin with ("sysmon: processes ").
    Returns `(key, down, rows)` for each order it read, for the controls."""
    seen = []

    if "name" in heads:
        mark = now()
        slide("name")
        check(said(prefix + "sorted by ", mark, 1) is None,
              "a heading pressed and slid off before the release sorted the rows")

    for key, down in SORTS:
        if key not in heads:
            check(False, "the table did not say where its %s heading is" % key)
            continue

        mark = now()
        press(key)
        way = "descending" if down else "ascending"
        line = said("%ssorted by %s, %s: " % (prefix, key, way), mark)

        if line is None:
            check(False, "pressing %s did not sort by it %s: %r"
                  % (key, way, said(prefix + "sorted by ", mark, 2)))
            continue

        got = parse(line)
        seen.append((key, down, got))
        problems = order_wrong(got, key, down)
        check(not problems, "; ".join(problems))

        # And where the rows with nothing in the column went.
        if key == "file":
            gone = [r["file"] is None for r in got]
            check(gone == sorted(gone),
                  "sorted by file, a row with no file came before one with a file")

    return seen


def strip_wrong(line, ident, name):
    """The strip said on choosing a process: that process, with more of its
    minute than the moment it was chosen in."""
    m = re.match(r"(\d+) (\S+): share (\d+) columns, now \d+%; memory (\d+) columns", line or "")

    if not m:
        return ["the strip was not said on choosing %s: %r" % (name, line)]

    if int(m.group(1)) != ident or m.group(2) != name:
        return ["the strip follows %s %s, not the %d %s chosen" % (m.group(1), m.group(2), ident, name)]

    if int(m.group(3)) < 3 or int(m.group(4)) < 3:
        return ["the strip had %s and %s columns of %s's minute as it was chosen - not the minute "
                "before" % (m.group(3), m.group(4), name)]

    return []


# ---- Disk Monitor's, Network Monitor's and the strip's (S5, `--io`) ----

DISK_LINE = re.compile(r"sysmon: disks (\S+) read (\d+) B/s, wrote (\d+) B/s; busiest (\S+) (\d+) (\d+)")
NET_LINE = re.compile(r"sysmon: network in (\d+) B/s, out (\d+) B/s; (\d+) open; busiest (\S+) (\d+) (\d+)")


def disk_best(text, key, who):
    """The Disks page's lines for drive `key` whose busiest program is
    `who`, the one where `who` read the most - by its own rate, since the
    first reading after a drive is chosen has nothing of it to subtract
    from - as `(drive's rate, who's rate)`, or None."""
    best = None

    for m in DISK_LINE.finditer(text):
        if m.group(1) == key and m.group(4) == who:
            got = (int(m.group(2)), int(m.group(5)))
            if best is None or got[1] > best[1]:
                best = got

    return best


def disk_wrong(best, key, who, least=2000):
    if best is None:
        return ["the Disks page never saw %s read by %s" % (key, who)]

    out = []

    if best[0] <= least:
        out.append("the Disks page's rate of reading %s stayed at %d B/s" % (key, best[0]))
    if best[1] <= least:
        out.append("%s's row did not carry the rate: %d B/s" % (who, best[1]))

    return out


def net_best(text, who):
    """The Network page's lines whose busiest connection is `who`'s: the
    best rate in, and the best of `who`'s own - each at its best, since a
    sample with the most bytes can fall where the connection is between two
    requests (`run_netmon.py`, 12 and 13 October)."""
    best_in, best_conn = None, None

    for m in NET_LINE.finditer(text):
        if m.group(4) != who:
            continue

        if best_in is None or int(m.group(1)) > best_in:
            best_in = int(m.group(1))
        if best_conn is None or int(m.group(5)) > best_conn:
            best_conn = int(m.group(5))

    return best_in, best_conn


def net_wrong(best, who, least_in=200000, least_conn=100000):
    best_in, best_conn = best
    out = []

    if best_in is None or best_in <= least_in:
        out.append("the Network page never saw a rate in from %s's megabytes: %r" % (who, best_in))
    if best_conn is None or best_conn <= least_conn:
        out.append("%s's connection did not carry the rate: %r" % (who, best_conn))

    return out


def graph_wrong(above, below, what):
    """A mirrored minute of reading or in: `io_in` blue above its centre
    line (`above`, where it was found, or None) and none below."""
    out = []

    if above is None:
        out.append("no io_in blue above %s's centre line" % what)
    if below is not None:
        out.append("io_in blue below %s's centre line, where writing and out belong: %r" % (what, below))

    return out


STRIP_HELD = re.compile(r"; drives (.*?); connections (.*?); buffers (.*)$")


def strip_io_wrong(line, name, drive=None, remote=None):
    """The strip as it was said on choosing `name`: `drive` among its drives,
    or a connection to `remote` among its connections."""
    m = STRIP_HELD.search(line or "")

    if not m:
        return ["the strip did not say %s's drives, connections and buffers: %r" % (name, line)]

    out = []

    if drive is not None and drive not in m.group(1).split(" "):
        out.append("the strip did not have %s among %s's drives: %r" % (drive, name, m.group(1)))

    if remote is not None:
        n = re.match(r"(\d+), ", m.group(2))

        if not n or int(n.group(1)) < 1 or remote not in m.group(2):
            out.append("the strip did not have %s's connection to %s: %r" % (name, remote, m.group(2)))

    return out


def gpu_opened_wrong(first):
    """The GPU page opened from outside, as GPU Monitor opened: no GPU, in
    the driver's words."""
    if first == "no GPU: no GPU this driver knows":
        return []

    return ["the GPU page did not say it has no GPU to watch: %r" % first]


def bits_wrong(text):
    if "sysmon: rates in bits a second" in text:
        return []

    return ["choosing Rates in bits a second was not heard"]


def io_controls(text, disk, net, graphs, strips, first):
    """The `--io` half's checks, each over what was said with one thing
    broken: `disk` the `(text, key, who)` the drive's rate was held to,
    `net` the `(text, who)`, `graphs` each `(above, below, what)` found,
    `strips` each `(line, name, drive, remote)`, `first` the GPU page's
    first line. Returns the checks that did not bite."""
    bitten = []

    if disk is not None:
        t, key, who = disk
        if not disk_wrong(disk_best(t, key, who), key, who, least=10 ** 12):
            bitten.append("a drive's rate below what reader reads was not caught")
        if not disk_wrong(disk_best(t, key, "someone-else"), key, "someone-else"):
            bitten.append("another program the busiest on the stick was not caught")

    if net is not None:
        t, who = net
        if not net_wrong(net_best(t, who), who, least_in=10 ** 12, least_conn=10 ** 12):
            bitten.append("a rate in below pull's megabytes was not caught")
        if not net_wrong(net_best(t, "someone-else"), "someone-else"):
            bitten.append("another connection the busiest was not caught")

    for above, below, what in graphs:
        if not graph_wrong(below, above, what):
            bitten.append("%s's minute turned upside down was not caught" % what)

    for line, name, drive, remote in strips:
        if drive and not strip_io_wrong((line or "").replace(drive, "/Drives/ELSEWHERE"), name, drive=drive):
            bitten.append("a strip without %s among %s's drives was not caught" % (drive, name))
        if remote and not strip_io_wrong(re.sub(r"connections [^;]*;", "connections none;", line or ""),
                                         name, remote=remote):
            bitten.append("a strip without %s's connection was not caught" % name)

    if not bits_wrong(text.replace("sysmon: rates in bits a second", "")):
        bitten.append("bits a second not heard was not caught")

    if not gpu_opened_wrong((first or "") + " but here"):
        bitten.append("the GPU page saying something else was not caught")

    return bitten


def ended_wrong(text, ident, name):
    """End said, and the process gone from the list after it."""
    out = []

    if "sysmon: processes: ended %s" % name not in text:
        out.append("End did not say it ended %s" % name)

    if "sysmon: process %d gone" % ident not in text:
        out.append("%s (%d) was still in the list after End" % (name, ident))

    return out


def nebula_wrong(said_rows, x86):
    """Nebula's row at the kernel's privilege (row 36)."""
    v = said_rows.get((36, "processes")) or ""
    want = "ring 0" if x86 else "EL1"

    return [] if v.endswith(want) else ["Nebula's row is not at %s: %r" % (want, v)]


COST = re.compile(r"asking ([\d.]+) ms, differences ([\d.]+) ms, painting ([\d.]+) ms; "
                  r"(\d+) messages, (\d+) calls; allocated (.+?) sampling, (.+?) painting")


def cost_wrong(line):
    m = COST.search(line or "")

    if not m:
        return ["the cost of a sample was not said: %r" % line]

    if int(m.group(5)) < 3 or int(m.group(4)) < 2:
        return ["a sample asked fewer than the processors, the machine and its processes: %r"
                % line]

    return []


def pace_wrong(samples, seconds, pace, telling=0):
    """The kit ticks at the pace or a little after it, never before, and the
    first sample comes at once: so no more than one over, and a pass slower
    than the pace under TCG costs a little. Half the pace's count would be
    the old fault, two ticks to a column. `telling` is what `--tell` took of
    the seconds: it may make a tick late and need not."""
    want = (seconds - telling) / pace

    if want * 0.75 - 1 <= samples <= seconds / pace + 2:
        return []

    return ["every %s s, System Monitor took %d samples in %.1f s - %.1f is the pace's"
            % (pace, samples, seconds, want)]


def grip_wrong(before, got, tiles_before, tiles_after, cpu):
    """The window dragged 160 right and 60 down by its grip: `before` the
    Overview's relayout line, `got` the one the grip gave, the tiles said
    either side of it, and `cpu` the CPU page's line shown after. The window
    takes the size, its page is that less the sidebar, the tiles reach
    across it, and the next page keeps the width (Diego, 23 November)."""
    size = re.match(r"(\d+)x(\d+), the page (\d+) wide", before or "")

    if size is None:
        return ["the Overview shown did not say its size: %r" % before]

    w0, h0, p0 = (int(v) for v in size.groups())
    after = re.match(r"\d+x\d+, (\d+)x(\d+), the page (\d+) wide", got or "")

    if after is None or int(after.group(1)) < w0 + 120 or int(after.group(2)) < h0 + 40 \
            or int(after.group(3)) != int(after.group(1)) - (w0 - p0):
        return ["System Monitor dragged 160 right and 60 down by its grip from %dx%d (its page %d) "
                "did not lay its page out at the new size: %r" % (w0, h0, p0, got)]

    def reach(line):
        return max((int(t.group(1)) + int(t.group(3))
                    for t in re.finditer(r"\S+ at (\d+),(\d+) (\d+)x(\d+)", line or "")), default=0)

    grew = reach(tiles_after) - reach(tiles_before)

    if grew < 120:
        return ["the Overview's tiles did not reach across the window grown by its grip: "
                "%d further, %r then %r" % (grew, tiles_before, tiles_after)]

    kept = re.match(r"(\d+)x\d+, the page (\d+) wide", cpu or "")

    if kept is None or int(kept.group(1)) != int(after.group(1)):
        return ["the CPU page after the grip did not keep the width a person chose, %s: %r"
                % (after.group(1), cpu)]

    return []


# The grip's lines as the window says them, for the controls on the host.
GRIP = ("1000x656, the page 800 wide and 601 tall",
        "1160x716, 1160x716, the page 960 wide and 601 tall",
        "cpu at 226,128 748x48; memory at 226,176 748x48",
        "cpu at 226,128 908x48; memory at 226,176 908x48",
        "1160x716, the page 960 wide and 798 tall")


def grip_controls(before, got, tiles_before, tiles_after, cpu):
    """`grip_wrong`, each of its four halves broken: each must fail."""
    bitten = []
    still = got.replace("the page %s wide" % got.rsplit("the page ", 1)[-1].split()[0], "the page 800 wide")

    for what, args in (("the page left at its own width", (before, still, tiles_before, tiles_after, cpu)),
                       ("no resize said", (before, None, tiles_before, tiles_after, cpu)),
                       ("the tiles left where they were", (before, got, tiles_before, tiles_before, cpu)),
                       ("the next page back at its own width",
                        (before, got, tiles_before, tiles_after, before))):
        if not grip_wrong(*args):
            bitten.append("the grip's check passed with " + what)

    return bitten


# ---- S7: the history's window, and the pointer over a column ----
#
# The pointer over the newest column of the processor's graph says how long
# ago it was and how busy.
HOVER_ONE = re.compile(r"^\d+ s ago \u00b7 \d+% busy$")

def history_wrong(one, switch_said):
    wrong = []

    if not HOVER_ONE.match(one or ""):
        wrong.append("the minute's column under the pointer said %r, not how long ago "
                     "and how busy" % one)

    if switch_said:
        wrong.append("the window still says where a history switch is: the 1 min / 10 min / "
                     "1 hour choice was taken out")

    return wrong


# ---- One size, a core's histogram, the sentence, and words not cut ----

SIZE = re.compile(r"sysmon: (?!resized)[^\n]*?, (\d+x\d+), the page \d+ wide and \d+ tall")


def sizes_wrong(text):
    """Every page shown, and every part opened, in the one window size."""
    sizes = SIZE.findall(text)

    if len(sizes) < 3:
        return ["the window said its size %d times" % len(sizes)]

    return ["a page changed the window's size: %r" % sorted(set(sizes))] if len(set(sizes)) > 1 else []


def histogram_wrong(line, may_rest=False):
    """The first core's bars against the samples told beside them: a bar is
    the busiest of its samples, and begins at a multiple of how many it
    holds, counted from the first sample ever taken. A core with nothing to
    show fails, except where it `may_rest`."""
    m = re.fullmatch(r"(\d+) to a bar of (\d+); samples ([\d ]+); bars ([\d ]+)", line or "")

    if not m:
        return ["the first core's histogram was not told: %r" % line]

    per, taken = int(m.group(1)), int(m.group(2))
    samples = [int(v) for v in m.group(3).split()]
    bars = [int(v) for v in m.group(4).split()]
    first = taken - len(samples)
    want = []

    for bar in range(len(bars)):
        start = ((taken - 1) // per - (len(bars) - 1 - bar)) * per
        held = [samples[i - first] for i in range(max(start, first), min(start + per, taken))]
        want.append(max(held, default=0))

    if bars != want or not (any(samples) or may_rest):
        return ["the first core's bars are %r where its samples make %r" % (bars, want)]

    return []


def sentence_wrong(line):
    """The Overview's sentence, held to the numbers told beside it
    (`sysmon/verdict.lua`'s limits)."""
    m = re.fullmatch(r"(.+) \| (.+) \| hard for (\d+) s, memory (\d+) of (\d+) MB, slow (.+)", line or "")

    if not m:
        return ["the Overview's sentence was not told: %r" % line]

    hard, used, total = (int(v) for v in m.group(3, 4, 5))
    want = "Everything is fine"

    if used * 100 > total * 90:
        want = "Memory is nearly full"
    elif m.group(6) != "none":
        want = "The disk is slow to answer"
    elif hard >= 10:
        want = "Working hard, and fine"

    return [] if m.group(1) == want else ["the sentence should be %r: %r" % (want, line)]


def cut_wrong(line):
    return [] if line == "none" else ["words cut in the cores' cells: %r" % line]


# ---- The pages of R5, R6 and R8 ----

def heat_shows_wrong(line):
    """What Heat and power has under QEMU, which measures nothing of it."""
    return [] if line == "nothing; 0 histograms; nothing" else ["Heat and power shows %r under QEMU" % line]


def most_wrong(line):
    """The programs using memory most: five, the largest first."""
    sizes = [int(v) for v in re.findall(r" (\d+)(?:, |$)", line or "")]

    if len(sizes) == 5 and min(sizes) > 0 and sizes == sorted(sizes, reverse=True):
        return []

    return ["the programs using memory most are not five in order: %r" % line]


def together_wrong(lines):
    """Each line of the Disks page: its drives' rates add up to the figures,
    a byte a drive aside for the rounding."""
    seen = 0

    for line in lines:
        m = re.search(r"; together (\d+)/(\d+) of (.+)", line)

        if not m:
            return ["the Disks page did not say its drives' rates: %r" % line]

        each = [tuple(int(v) for v in d.split("/")) for d in m.group(3).split()]
        seen += 1

        for way in (0, 1):
            total = int(m.group(1 + way))

            if abs(total - sum(d[way] for d in each)) > len(each):
                return ["the drives do not add up to %d: %r" % (total, line)]

    return [] if seen else ["the Disks page said no rates"]


def by_program_wrong(lines, who):
    """Each line of the Network page: every program once, its connections
    counted, no more of them than are open, and `who` there with one."""
    found = False

    for line in lines:
        m = re.search(r"; (\d+) open; .*; by program (.+)", line)

        if not m:
            return ["the Network page did not say its programs: %r" % line]

        each = re.findall(r"(\S+):(\d+):(\d+)", m.group(2))
        count = sum(int(n) for _, n, _ in each)

        if any(int(n) < 1 for _, n, _ in each) or count > int(m.group(1)):
            return ["the programs' connections are %d where %s are open: %r" % (count, m.group(1), line)]

        found = found or any(name == who for name, _, _ in each)

    return [] if found else ["%s is not among the programs using the network" % who]


FOUR = ["name", "kind", "processor", "memory"]
ALL_COLUMNS = ["name", "kind", "id", "file", "threads", "core", "priority", "privilege", "draws",
               "processor", "memory"]


def columns_wrong(line, want):
    """The columns `want`, in that order, each ending inside the table."""
    edges = [(k, int(v)) for k, v in re.findall(r"(\w+)@(\d+)", line or "")]
    right = re.search(r"the table's right at (\d+)", line or "")

    if right is None or [k for k, _ in edges] != want:
        return ["the columns are not %s: %r" % (", ".join(want), line)]

    # An edge is told 4 short of its column's end.
    past = [k for k, v in edges if v + 4 > int(right.group(1))]

    return ["past the table's right edge: %s, %r" % (", ".join(past), line)] if past else []


def places(line):
    """The Programs page's rows in view: `(x, {id: y})`."""
    m = re.match(r"x (\d+); ?(.*)", line or "")

    if not m:
        return 0, {}

    return int(m.group(1)), {int(i): int(y) for i, y in re.findall(r"(\d+)@(\d+)", m.group(2))}


def opened_wrong(before, after, ident):
    """A row opened in place: `ident`'s where it was, those above it where
    they were, and those below it further down or out of view."""
    was, now = places(before)[1], places(after)[1]

    if ident not in was or now.get(ident) != was[ident]:
        return ["the row opened did not stay at %r: %r" % (was.get(ident), now.get(ident))]

    below = [i for i, y in was.items() if y > was[ident]]
    left = [i for i in below if i in now and now[i] < was[i] + 100]

    if not below:
        return ["the row opened had none under it to move"]

    return ["rows under the one opened did not move down: %r" % left] if left else []


def searched_wrong(line, words):
    """The search's line: some of the programs, each with `words` in its name."""
    m = re.match(r"(\d+) of (\d+): (.*)", line or "")

    if not m or not 0 < int(m.group(1)) < int(m.group(2)):
        return ["searching %r did not leave some of the programs: %r" % (words, line)]

    names = [item.split(":", 1)[-1] for item in m.group(3).split()]
    others = [n for n in names if words not in n.lower()]

    return ["searching %r left %r" % (words, others)] if others or not names else []


def folds_wrong(what, sizes):
    """A row pressed twice: `sizes` the two `(shown or hidden, window, page's
    height)`. The page is taller with it open, the window the same."""
    if len(sizes) != 2 or None in sizes or {way for way, _, _ in sizes} != {"shown", "hidden"}:
        return ["%s did not open and close: %r" % (what, sizes)]

    height = {way: tall for way, _, tall in sizes}

    if height["shown"] <= height["hidden"]:
        return ["%s opened did not make the page taller: %r" % (what, sizes)]

    return [] if sizes[0][1] == sizes[1][1] else ["%s changed the window's size: %r" % (what, sizes)]


def press_folds(key, seen, said, press):
    """The row `key` pressed twice where the page last said it is; what the
    window said of each, for `folds_wrong`."""
    sizes = []

    for _ in range(2):
        got = None

        # The list above it grows and shrinks, so a press can miss a row that
        # has just moved: it is looked for again.
        for _ in range(3):
            time.sleep(1.5)
            at = (re.findall(r"%s@(\d+),(\d+)" % re.escape(key), seen()) or [None])[-1]

            if at is None:
                return sizes

            mark = len(seen())
            press(int(at[0]), int(at[1]))
            got = re.match(r"(shown|hidden), (\d+x\d+), the page \d+ wide and (\d+) tall",
                           said("sysmon: %s " % key, mark, 5) or "")
            if got:
                break

        sizes.append((got.group(1), got.group(2), int(got.group(3))) if got else None)

    return sizes


# Those pages' lines as the window says them, for the controls on the host.
MOST = "Nebula 65536, windowserver 48200, wm 20400, deskbar 9000, sysmon 8800"
DRIVES = ("sysmon: disks /Home read 100 B/s, wrote 5 B/s; busiest - 0 0; together 5101/5 of 100/5 5000/0",)
NETTED = ("sysmon: network in 9000 B/s, out 90 B/s; 3 open; busiest pull 8000 80; by program pull:2:8900 telnetd:1:0",)
EDGES = "name@421 kind@606 processor@791 memory@937, the table's right at 941"
OPENED = ("x 256; 31@117 9@149 7@181 1@213", "x 256; 31@117 9@149 7@460 1@492", 9)
SEARCHED = ("1 of 41: 40:reader", "reader")
FOLDED = [("shown", "1000x656", 641), ("hidden", "1000x656", 586)]


def page_controls(most=MOST, drives=DRIVES, netted=(NETTED, "pull"), edges=(EDGES, FOUR), opened=OPENED,
                  searched=SEARCHED, folded=FOLDED):
    """The checks above, each over what was said with one thing broken."""
    bitten = []

    def bites(what, wrong):
        if not wrong:
            bitten.append(what + " was not caught")

    bites("a temperature's histogram under QEMU", heat_shows_wrong("nothing; 4 histograms; nothing"))
    bites("a processor's power under QEMU", heat_shows_wrong("Processor power; 0 histograms; Limits"))

    if most:
        first, rest = most.split(", ", 1)
        bites("the programs using memory most out of order", most_wrong(rest + ", " + first))
        bites("a program missing from the five", most_wrong(rest))

    if drives:
        bites("a drive left out of the figures",
              together_wrong([re.sub(r"together (\d+)", lambda m: "together %d" % (int(m.group(1)) + 5000), line)
                              for line in drives]))

    if netted:
        lines, who = netted
        bites("a program with no connection counted",
              by_program_wrong([re.sub(r":\d+:(\d+)", r":0:\1", line) for line in lines], who))
        bites("more connections by program than are open",
              by_program_wrong([re.sub(r"; \d+ open", "; 0 open", line) for line in lines], who))
        bites("the program pulling left out", by_program_wrong(lines, "someone-else"))

    if edges:
        line, want = edges
        bites("a column past the table's right edge",
              columns_wrong(re.sub(r"right at \d+", "right at 700", line), want))
        bites("a column missing", columns_wrong(re.sub(r" memory@\d+", "", line), want))

    if opened:
        before, after, ident = opened
        bites("a row that opened nothing", opened_wrong(before, before, ident))
        bites("a row that moved as it opened",
              opened_wrong(before, re.sub(r"\b%d@\d+" % ident, "%d@9" % ident, after), ident))

    if searched:
        line, words = searched
        bites("a search that left another program", searched_wrong(line + " 99:something", words))
        bites("a search that left every program", searched_wrong(re.sub(r"^\d+ of", "9999 of", line), words))

    if folded and len(folded) == 2 and None not in folded:
        (a, w, tall), other = folded
        bites("a row that opened nothing under it", folds_wrong("it", [(a, w, other[2]), other]))
        bites("a row that widened the window", folds_wrong("it", [(a, "1240x656", tall), other]))
        bites("a row that never closed", folds_wrong("it", [folded[0], folded[0]]))

    return bitten


# Those lines as the window says them, for the controls on the host.
LAID = ("sysmon: page cpu, 1000x656, the page 800 wide and 798 tall\n"
        "sysmon: cores shown, 1000x656, the page 800 wide and 851 tall\n"
        "sysmon: page memory, 1000x656, the page 800 wide and 724 tall\n"
        "sysmon: resized to 1160x716, 1160x716, the page 960 wide and 724 tall\n")
BARS = "2 to a bar of 7; samples 5 40 12 9 30 31 8; bars 0 40 12 31 8"
SENTENCE = "Everything is fine | Up 4 min | hard for 0 s, memory 300 of 2048 MB, slow none"


def redesign_controls(laid, bars, sentence):
    """The four checks above, each over what was said with one thing broken."""
    bitten = []

    if not sizes_wrong(laid + "sysmon: page disks, 1240x656, the page 1040 wide and 650 tall\n"):
        bitten.append("a page that widened the window was not caught")

    head, told_bars = (bars or "").rsplit("; bars ", 1)
    moved = told_bars.split()

    if not histogram_wrong("%s; bars %s" % (head, " ".join(moved[1:] + ["101"]))):
        bitten.append("a histogram a bar out was not caught")

    if not sentence_wrong(re.sub(r"memory \d+ of", "memory 99999999 of", sentence)
                          .replace("Memory is nearly full", "Everything is fine")):
        bitten.append("a full memory that is fine was not caught")

    if not cut_wrong("Core 17"):
        bitten.append("a core's name cut was not caught")

    return bitten


def controls(text, said, doc, temperatures, tiles, gpu_why, battery, cost, pace_seen,
             sorted_seen=(), ended=None, strip=None, side=None, gpu_temperature=None, parts=None,
             limits=None, spaces=None, firsts=(), late=None):
    """Each check, over what was said with one thing broken: each must fail.
    Returns the checks that did not. `sorted_seen` is what `sort_checks`
    read, `ended` the `(text, id, name)` End was held to, `strip` the
    `(line, id, name)` the strip was; `side`, `gpu_temperature` and `parts`
    what the GPU's absence and the parts were held to (S5)."""
    bitten = []
    side = side or {}

    # A row of each S6 page taken off it, the CPU page's who ran, and the
    # Overview's switches a second.
    for row, page in ((22, "memory"), (71, "memory"), (54, "heat"), (102, "heat"), (7, "heat"),
                      (96, "cpu"), (99, "cpu"), (97, "overview")):
        if not missing({k: v for k, v in said.items() if k != (row, page)}, doc, parts=parts):
            bitten.append("the inventory did not miss row %d taken off the %s page" % (row, page))

    # Heat and power's absences under QEMU, each broken.
    if limits is not None:
        if not heat_absent_wrong(said, limits.replace("TjMax " + UNMEASURED, "TjMax 100 °C", 1)):
            bitten.append("a TjMax of 100 °C under QEMU was not caught")
        if not heat_absent_wrong(said, limits.replace("PL2 " + UNMEASURED, "PL2 0 W", 1)):
            bitten.append("a PL2 of nought under QEMU was not caught")
        broken = dict(said)
        broken[(54, "heat")] = "0.00 W"
        if not heat_absent_wrong(broken, limits):
            bitten.append("Heat and power's GPU power of nought under QEMU was not caught")
        broken = dict(said)
        broken[(102, "heat")] = "50%, charging"
        if not heat_absent_wrong(broken, limits):
            bitten.append("a battery on Heat and power under QEMU was not caught")

    if spaces is not None and not spaces_wrong(None):
        bitten.append("the address spaces' pool not said was not caught")
    if spaces is not None and not spaces_wrong("0 of 0"):
        bitten.append("an empty address spaces' pool was not caught")

    broken = dict(said)
    broken[(96, "cpu")] = re.sub(r", (\d+) read,", ", 0 read,", said.get((96, "cpu")) or "")
    if not who_wrong(broken):
        bitten.append("lanes not read were not caught")
    broken = dict(said)
    broken[(97, "cpu")] = "not counted yet"
    if not who_wrong(broken):
        bitten.append("switches not counted were not caught")

    if late is not None:
        broken = dict(late)
        broken[(99, "cpu")] = "asked while this page shows"
        if not game_wrong(broken):
            bitten.append("game mode never heard was not caught")

    for page, got in firsts:
        other = "4 cores · 23% busy"
        if not first_wrong(page, other):
            bitten.append("the CPU page shown for %s was not caught" % page)

    # A row of each S5 page taken off it.
    for row, page in ((50, "gpu"), (59, "gpu"), (66, "disks"), (73, "disks"), (80, "network"),
                      (84, "network")):
        if not missing({k: v for k, v in said.items() if k != (row, page)}, doc, parts=parts):
            bitten.append("the inventory did not miss row %d taken off the %s page" % (row, page))

    # A drive's rates taken off the Overview, which has the drives' tile.
    if not missing({k: v for k, v in said.items() if k != (64, "overview")}, doc, parts={"disks"}):
        bitten.append("the inventory did not miss row 64 taken off the Overview")

    # The GPU's card off the Overview of a machine that has a GPU.
    if not missing({k: v for k, v in said.items() if k != (42, "overview")}, doc, parts={"gpu"}):
        bitten.append("the inventory did not miss the GPU's card off a GPU machine's Overview")

    # Row 85, the Overview's header, which every machine has.
    if not missing({k: v for k, v in said.items() if k != (85, "overview")}, doc, parts=set()):
        bitten.append("the inventory did not miss row 85 taken off the Overview's header")

    # The GPU's absence, each part of it broken.
    if gpu_temperature is not None:
        broken = dict(said)
        broken[(59, "gpu")] = (said.get((59, "gpu")) or "").replace(NO_GPU, "")
        if not gpu_absent_wrong(broken, side, gpu_temperature):
            bitten.append("the GPU page without QEMU's sentence was not caught")

        broken = dict(said)
        broken[(54, "gpu")] = "0.00 W"
        if not gpu_absent_wrong(broken, side, gpu_temperature):
            bitten.append("a GPU power of nought under QEMU was not caught")

        if not gpu_absent_wrong(said, side, "0 °C, the package's"):
            bitten.append("a GPU temperature of nought under QEMU was not caught")

        if not gpu_absent_wrong(said, dict(side, gpu=(0, 0)), gpu_temperature):
            bitten.append("a GPU row in the sidebar under QEMU was not caught")

    # A row's line taken out of the CPU page.
    if not missing({k: v for k, v in said.items() if k != (7, "cpu")}, doc):
        bitten.append("the inventory did not miss row 7 taken off the CPU page")

    # The Overview's small graphs taken off the Overview.
    if not missing({k: v for k, v in said.items() if k != (13, "overview")}, doc):
        bitten.append("the inventory did not miss row 13 taken off the Overview")

    # A row of the Processes page's taken off it.
    if not missing({k: v for k, v in said.items() if k != (26, "processes")}, doc):
        bitten.append("the inventory did not miss row 26 taken off the Processes page")

    # A row the document has that no page tells: LLM Monitor's, never here.
    if not missing(said, doc, rows=[87]):
        bitten.append("the inventory passed row 87, which no page tells")

    # Nebula at a process's privilege.
    broken = dict(said)
    broken[(36, "processes")] = (said.get((36, "processes")) or "").replace("ring 0", "ring 3") \
        .replace("EL1", "EL0")
    if not nebula_wrong(broken, True) or not nebula_wrong(broken, False):
        bitten.append("Nebula's row at a process's privilege was not caught")

    # Two rows of a sorted list swapped.
    for key, down, rows in sorted_seen:
        wrong = swapped(rows, key)

        if wrong is not None and not order_wrong(wrong, key, down):
            bitten.append("sorted by %s, two rows swapped were not caught" % key)

    # End's process said gone taken out.
    if ended is not None:
        text_, ident, name = ended

        if not ended_wrong(text_.replace("sysmon: process %d gone" % ident, ""), ident, name):
            bitten.append("%s still in the list after End was not caught" % name)

    # A strip with nothing of the minute before the choice.
    if strip is not None:
        line, ident, name = strip
        nothing = re.sub(r"(share|memory) \d+ columns", r"\1 1 columns", line or "")

        if not strip_wrong(nothing, ident, name):
            bitten.append("a strip with no minute before the choice was not caught")

        if not strip_wrong(line, ident + 1, name):
            bitten.append("a strip following another process was not caught")

    # A nought where a reading should be absent.
    broken = dict(said)
    broken[(7, "cpu")] = "0 °C"
    if not unmeasured_wrong(broken, temperatures):
        bitten.append("a temperature of nought under QEMU was not caught")

    if not unmeasured_wrong(said, "1:0 °C"):
        bitten.append("a core's temperature of nought under QEMU was not caught")

    if not tiles_wrong((tiles or "") + ", gpu", gpu_why, battery):
        bitten.append("a GPU tile under QEMU was not caught")

    if not tiles_wrong(tiles, gpu_why, "50% charging"):
        bitten.append("a battery under QEMU was not caught")

    if not cost_wrong((cost or "").replace("messages", "requests")):
        bitten.append("a cost line not in its shape was not caught")

    for samples, seconds, pace, telling in pace_seen:
        if not pace_wrong(samples // 2, seconds, pace, telling):
            bitten.append("half the samples of a %s s pace were not caught" % pace)

    return bitten


def selftest():
    """The controls alone, on the host, over lines in the shape the window
    prints - the document's own rows, told as the CPU and Overview pages
    tell them."""
    doc = inventory()
    lines = []

    for n in ROWS:
        value = UNMEASURED if n in QEMU_UNMEASURED else "something"
        if n == 36:
            value = "holds 63 MB, 36 threads, ring 0"
        if n == 54:
            value = UNMEASURED
        if n == 59:
            value = "%s; no GPU this driver knows." % NO_GPU
        if n == 96:
            value = "4 lanes, 4 read, 512 ticks each"
        if n == 97:
            value = "3412"
        if n == 99:
            value = "off"
        if n == 102:
            value = "none on this machine"
        lines.append("sysmon: row %d %s: a row = %s" % (n, home(n), value))

        for page in also(doc.get(n, "")):
            if page != home(n):
                lines.append("sysmon: row %d %s: a row = %s" % (n, page, value))

        if "Overview" in doc.get(n, ""):
            lines.append("sysmon: row %d overview: a row = %s" % (n, value))

    text = "\n".join(lines) + "\n"
    said = told(text)
    tiles = "cpu, memory, disks, network, busiest"
    cost = ("sysmon: cost of a sample: asking 1.20 ms, differences 0.10 ms, painting 3.40 ms; "
            "5 messages, 3 calls; allocated 6.1 KB sampling, 9.0 KB painting")
    # A sorted list in the page's shape, an End seen through, a strip.
    rows = parse("0:nebula:36:ring 0:-; 1:init:1:ring 3:-; 7:wm:2:ring 3:/Kosmos/Programs/wm.lua; "
                 "9:sysmon:1:ring 3:/Kosmos/Apps/sysmon.lua; 31:spin:1:ring 3:/Kosmos/Programs/spin.lua")
    by_threads = expected(rows, "threads", True)
    ended_text = ("sysmon: processes: ended spin\nsysmon: process 31 gone\n")
    strip = "31 spin: share 14 columns, now 25%; memory 14 columns, now 160 KB"
    limits = "TjMax {0}; PL1 {0}; its window {0}; PL2 {0}".format(UNMEASURED)
    firsts = [("memory", "2000 of 8000 MB used · Nebula 64 MB"),
              ("disks", "Kosmos disk, /Home")]
    failed = (missing(said, doc) + unmeasured_wrong(said, UNMEASURED)
              + heat_absent_wrong(said, limits) + spaces_wrong("31 of 1024") + who_wrong(said)
              + game_wrong(said) + sum((first_wrong(p, g) for p, g in firsts), [])
              + tiles_wrong(tiles, "no GPU this driver knows", "none") + cost_wrong(cost)
              + pace_wrong(10, 10.2, 1) + nebula_wrong(said, True)
              + order_wrong(by_threads, "threads", True)
              + ended_wrong(ended_text, 31, "spin") + strip_wrong(strip, 31, "spin")
              + gpu_absent_wrong(said, {}, UNMEASURED))
    bitten = controls(text, said, doc, UNMEASURED, tiles, "no GPU this driver knows", "none",
                      cost, [(10, 10.2, 1, 0), (20, 10.1, 0.5, 0)],
                      [("threads", True, by_threads), ("id", False, expected(rows, "id", False))],
                      (ended_text, 31, "spin"), (strip, 31, "spin"),
                      side={}, gpu_temperature=UNMEASURED, parts={"disks", "network"},
                      limits=limits, spaces="31 of 1024", firsts=firsts, late=said)

    # The `--io` half's, over lines in the pages' shapes.
    io_text = ("sysmon: disks /Drives/PHOTOS read 0 B/s, wrote 0 B/s; busiest - 0 0\n"
               "sysmon: disks /Drives/PHOTOS read 412000 B/s, wrote 0 B/s; busiest reader 409600 0; together 412000/0 of 0/0 412000/0\n"
               "sysmon: network in 1200 B/s, out 300 B/s; 2 open; busiest pull 1100 200\n"
               "sysmon: network in 1048576 B/s, out 9000 B/s; 2 open; busiest pull 1040000 8800\n"
               "sysmon: rates in bits a second\n")
    reader = ("sysmon: strip 40 reader: share 12 columns, now 3%; memory 12 columns, now 200 KB; "
              "drives /Drives/PHOTOS 400 KB/0 B; connections none; buffers no GPU here")
    pull = ("sysmon: strip 41 pull: share 12 columns, now 9%; memory 12 columns, now 300 KB; "
            "drives none; connections 1, 1.0 MB in, 9 KB out (10.0.2.2:8123); buffers no GPU here")
    first_io = "no GPU: no GPU this driver knows"
    graphs = [((100, 40), None, "the Disks page"), ((100, 40), None, "the Network page")]
    strips = [(reader, "reader", "/Drives/PHOTOS", None), (pull, "pull", None, "10.0.2.2")]
    failed += (disk_wrong(disk_best(io_text, "/Drives/PHOTOS", "reader"), "/Drives/PHOTOS", "reader")
               + net_wrong(net_best(io_text, "pull"), "pull") + bits_wrong(io_text)
               + gpu_opened_wrong(first_io))
    for above, below, what in graphs:
        failed += graph_wrong(above, below, what)
    for line, name, drive, remote in strips:
        failed += strip_io_wrong(line, name, drive=drive, remote=remote)
    bitten += io_controls(io_text, (io_text, "/Drives/PHOTOS", "reader"), (io_text, "pull"),
                          graphs, strips, first_io)
    failed += grip_wrong(*GRIP)
    bitten += grip_controls(*GRIP)

    # The minute's column in the window's shape passes; a column said as a
    # span, nothing said, or a history switch still said are each seen.
    one = "12 s ago \u00b7 21% busy"
    failed += history_wrong(one, False)
    for bad in (("14:02:31 \u00b7 kernel 4%, user 18%", False),
                (None, False),
                (one, True)):
        if not history_wrong(*bad):
            bitten.append("history_wrong passed %r" % (bad,))

    failed += sizes_wrong(LAID) + histogram_wrong(BARS) + sentence_wrong(SENTENCE) + cut_wrong("none")
    bitten += redesign_controls(LAID, BARS, SENTENCE)

    failed += (heat_shows_wrong("nothing; 0 histograms; nothing") + most_wrong(MOST) + together_wrong(DRIVES)
               + by_program_wrong(NETTED, "pull") + columns_wrong(EDGES, FOUR) + opened_wrong(*OPENED)
               + searched_wrong(*SEARCHED) + folds_wrong("a row", FOLDED))
    bitten += page_controls()

    for f in failed:
        print("  the good lines failed: " + f)
    for b in bitten:
        print("  a control did not bite: " + b)

    if failed or bitten:
        print("FAIL: the checks themselves")
        return 1

    print("PASS: every check passes the good lines and fails its control "
          "(rows %d-%d of %d in the document, and the --io half's)" % (ROWS[0], ROWS[-1], len(doc)))
    return 0


def main():
    if sys.argv[1:] == ["--controls"]:
        return selftest()

    if sys.argv[2:] == ["--io"]:
        return main_io(sys.argv[1])

    if sys.argv[2:] == ["--cores"]:
        return main_cores(sys.argv[1])

    import run_screenshot as R                               # noqa: E402

    image = sys.argv[1]
    x86 = "x86_64" in image
    doc = inventory()
    # **The processor choosing its own speed**, asked for on the command
    # line (`roadmap.md`, "The processor's speed", step 2) - Process
    # Viewer's suite's, moved here in S9: the kernel says it heard, and
    # QEMU's processor, which has no such control, comes up as it always did.
    R.extra_args(image, ["-smp", "4", "-fw_cfg", "name=opt/kosmos/speed,string=battery"])
    # A PC in QEMU has a network card of its own; the ARM board is given one.
    if not x86:
        R.extra_args(image, ["-netdev", "user,id=net0", "-device",
                             R.device(image, "net") + ",netdev=net0"])
    guest = R.Guest(image, 120)
    failed = []
    checks = 0
    pace_seen = []
    sorted_seen, ended, strip = [], None, None
    edges_seen, row_opened, folded = None, None, None

    def check(ok, complaint):
        nonlocal checks
        checks += 1
        if not ok:
            failed.append(complaint)

    def said(text, since, seconds=30):
        """The rest of the line `text` begins, said after `since`."""
        deadline = time.monotonic() + seconds

        while time.monotonic() < deadline:
            at = guest.seen.find(text, since)

            if at >= 0 and "\n" in guest.seen[at + len(text):]:
                return guest.seen[at + len(text):].split("\n", 1)[0].strip()

            time.sleep(0.1)

        return None

    try:
        guest.wait_for("kosmos> ", "reached a prompt")

        # **The processor's heat and power** (`roadmap.md`): QEMU's is not an
        # Intel the kernel knows to keep them, so `clocks` says so rather
        # than showing a temperature nobody read - and the prompt comes back.
        heard = len(guest.seen)
        guest.type("clocks")
        check(said("does not report its heat or power", heard, 30) is not None,
              "clocks did not say QEMU's processor keeps no heat or power")
        deadline = time.monotonic() + 30
        while guest.seen.find("kosmos> ", heard) < 0 and time.monotonic() < deadline:
            time.sleep(0.1)
        check("the processor chooses its own speed, leaning 192 of 255" in guest.seen,
              "opt/kosmos/speed=battery was not heard at boot as a leaning of 192")

        # No startup windows: the desktop's own System Monitor opens after
        # this one and over it, and takes the clicks meant for it (as
        # `run_machine` and `run_windows` keep theirs quiet).
        guest.type('fs.write("/Home/Preferences/startup", { items = {} })')
        # Every column of the Programs page shown.
        guest.type('fs.write("/Home/Preferences/programs", { columns = "%s" })'
                   % " ".join("%s 80" % c for c in ALL_COLUMNS))
        start = len(guest.seen)
        guest.type("wm deskbar:--bar top,sysmon:--tell,spin:600")

        opened = said("sysmon: window at ", start, 90)
        m = re.match(r"(\d+),(\d+); more at (\d+),(\d+)", opened or "")

        if m is None:
            print("FAIL: System Monitor never said where its window is.\n--- the guest said ---\n"
                  + guest.seen[start:][-1500:])
            return 1

        ox, oy, dx, dy = (int(v) for v in m.groups())
        width, height, _ = R.pixel_reader(guest.screendump())

        def click(x, y, slide=None):
            guest.mouse_to(*R._to_tablet(x, y, width, height))
            time.sleep(0.4)
            guest.mouse_button(True)
            time.sleep(0.3)
            if slide:
                guest.mouse_to(*R._to_tablet(x + slide[0], y + slide[1], width, height))
                time.sleep(0.3)
            guest.mouse_button(False)
            time.sleep(0.5)

        # ---- The Overview, as it opens ----
        first = said("sysmon: page overview shown: tiles ", start, 10)
        gpu_why = said("sysmon: no GPU tile: ", start, 5)
        check(first is not None, "System Monitor did not open on its Overview")

        # The inventory, once the window has three samples to tell.
        check(said("sysmon: row 86 network: ", start, 60) is not None,
              "System Monitor did not tell its inventory with --tell")
        time.sleep(1)
        text = guest.seen[start:]
        rows = told(text)
        temperatures = said("sysmon: core temperatures ", start, 5)
        gpu_temp = said("sysmon: gpu temperature ", start, 5)
        cost = said("sysmon: cost of a sample: ", start, 5)
        battery = rows.get((102, "overview"))

        def holds(complaints, what):
            check(not complaints, what + ": " + "; ".join(complaints))

        # The parts this machine has, by the sidebar's rows: a row of the
        # Overview is asked only where its part is.
        side = dict((s.group(1), (int(s.group(2)), int(s.group(3))))
                    for s in re.finditer(r"sysmon: sidebar (\S+) at (\d+),(\d+)", guest.seen[start:]))
        have = {k for k in ("gpu", "disks", "network") if k in side}

        holds(missing(rows, doc, parts=have), "the inventory, rows %d-%d" % (ROWS[0], ROWS[-1]))
        holds(unmeasured_wrong(rows, temperatures), "under QEMU")
        holds(gpu_absent_wrong(rows, side, gpu_temp), "the GPU page under QEMU")
        holds(tiles_wrong(first, gpu_why, battery), "the Overview's tiles")
        holds(cost_wrong(cost), "the cost of a sample")

        # Heat and power's limits, the Memory page's spaces, who ran (S6).
        limits = said("sysmon: heat limits ", start, 5)
        spaces = said("sysmon: memory spaces ", start, 5)
        holds(heat_absent_wrong(rows, limits), "Heat and power under QEMU")
        holds(spaces_wrong(spaces), "the Memory page's pools")
        shows = said("sysmon: heat shows ", start, 5)
        holds(heat_shows_wrong(shows), "Heat and power under QEMU")
        most = said("sysmon: memory most ", start, 5)
        holds(most_wrong(most), "the Memory page's programs")
        holds(who_wrong(rows), "who ran")

        # The Overview's sentence, and the first core's bars.
        sentence = said("sysmon: sentence ", start, 5)
        holds(sentence_wrong(sentence), "the sentence")
        cut = said("sysmon: cut core words ", start, 5)
        holds(cut_wrong(cut), "the cores' cells")

        # ---- Pages by a click ----
        tiles = dict((t.group(1), tuple(int(v) for v in t.groups()[1:]))
                     for t in re.finditer(r"(\w+) at (\d+),(\d+) (\d+)x(\d+)",
                                          said("sysmon: tiles ", start, 5) or ""))
        check("cpu" in tiles and "overview" in side and "cpu" in side,
              "System Monitor did not say where its tiles and its sidebar's rows are: %r, %r"
              % (tiles, side))

        if "cpu" in tiles:
            x, y, w, h = tiles["cpu"]

            # The control: pressed on the tile and let go below the window.
            mark = len(guest.seen)
            click(ox + x + w // 2, oy + y + 20, slide=(0, 2000 - (oy + y)))
            time.sleep(1)
            check("sysmon: page cpu shown" not in guest.seen[mark:],
                  "the CPU tile pressed and slid off before the release opened its page")

            mark = len(guest.seen)
            click(ox + x + w // 2, oy + y + 20)
            got = said("sysmon: page cpu shown: ", mark, 10)
            check(got is not None and re.fullmatch(r"\d+ cores? · \d+% busy", got),
                  "a click on the CPU tile did not show the CPU page: %r" % got)

        # The Memory and Disks pages, each by its row on the Overview and by
        # its row in the sidebar.
        firsts = []
        check("heat" not in side, "a Heat and power row in the sidebar under QEMU, which measures neither")

        for page in ("memory", "disks"):
            if page in tiles and "overview" in side:
                mark = len(guest.seen)
                click(ox + side["overview"][0], oy + side["overview"][1])
                said("sysmon: page overview shown: ", mark, 10)
                x, y, w, h = tiles[page]
                mark = len(guest.seen)
                click(ox + x + w // 2, oy + y + 20)
                got = said("sysmon: page %s shown: " % page, mark, 10)
                firsts.append((page, got))
                holds(first_wrong(page, got), "the %s tile" % page)
            else:
                check(False, "the Overview has no %s tile, or the sidebar no Overview" % page)

            # The rows as last said: a row that arrives after the first
            # paint moves every row under it down.
            side.update((s_.group(1), (int(s_.group(2)), int(s_.group(3))))
                        for s_ in re.finditer(r"sysmon: sidebar (\S+) at (\d+),(\d+)", guest.seen[start:]))

            if page in side:
                # Away first: a row of the page already shown shows nothing.
                if "overview" in side:
                    mark = len(guest.seen)
                    click(ox + side["overview"][0], oy + side["overview"][1])
                    said("sysmon: page overview shown: ", mark, 10)
                mark = len(guest.seen)
                click(ox + side[page][0], oy + side[page][1])
                got = said("sysmon: page %s shown: " % page, mark, 10)
                firsts.append((page, got))
                holds(first_wrong(page, got), "the sidebar's %s" % page)
            else:
                check(False, "the sidebar has no %s row" % page)

            # Each row that opens, opened and closed.
            for key in {"memory": ("mem_other", "mem_kernel"), "disks": ("disk_files",)}[page]:
                folded = press_folds(key, lambda: guest.seen, said, lambda x, y: click(ox + x, oy + y))
                holds(folds_wrong(key, folded), "the %s page" % page)

        for page, want in (("overview", r"tiles cpu, .*busiest"),
                           ("cpu", r"\d+ cores? · \d+% busy")):
            if page not in side:
                continue

            side.update((s_.group(1), (int(s_.group(2)), int(s_.group(3))))
                        for s_ in re.finditer(r"sysmon: sidebar (\S+) at (\d+),(\d+)", guest.seen[start:]))
            mark = len(guest.seen)
            click(ox + side[page][0], oy + side[page][1])
            got = said("sysmon: page %s shown: " % page, mark, 10)
            check(got is not None and re.fullmatch(want, got),
                  "the sidebar's %s did not show its page: %r" % (page, got))

        # ---- Monitor's checks, on the CPU page ----
        def menu(pace):
            """The dots pressed: where the menu is, and how many samples in
            how long, held to `pace` seconds a sample."""
            mark_ = len(guest.seen)
            click(ox + dx, oy + dy)
            got = said("ui: System Monitor's menu item Shortcuts at ", mark_)
            n = re.search(r"sysmon: (\d+) samples in ([\d.]+) s, ([\d.]+) s of it telling",
                          guest.seen[mark_:])

            if got is None or not n:
                check(False, "the dots did not open System Monitor's menu: %r" % got)
                return None

            samples, seconds, telling = int(n.group(1)), float(n.group(2)), float(n.group(3))
            pace_seen.append((samples, seconds, pace, telling))
            wrong = pace_wrong(samples, seconds, pace, telling)
            check(not wrong, "; ".join(wrong))
            return dict((i.group(1), (int(i.group(2)), int(i.group(3)))) for i in re.finditer(
                r"ui: System Monitor's menu item (.+?) at (\d+),(\d+)", guest.seen[mark_:]))

        # A second a sample, as it opens; then each pace chosen, and the
        # menu again after long enough to count it.
        time.sleep(6)
        at = menu(1)

        for item, pace, words, wait in (
                ("Every 0.5 Seconds", 0.5, "update every 0.5 s, last 30 seconds", 6),
                ("Every 2 Seconds", 2, "update every 2 s, last 2 minutes", 12),
                ("Every Second", 1, "update every 1 s, last minute", 8)):
            if not at or item not in at:
                check(False, "the menu has no %s: %r" % (item, sorted(at or {})))
                break

            mark = len(guest.seen)
            click(*at[item])
            got = said("sysmon: update every ", mark)
            check(got is not None and "update every " + got == words,
                  "choosing %s did not say %r: %r" % (item, words, got))
            time.sleep(wait)
            at = menu(pace)

        # The processor said once and whole, its chip's word the maker's, and
        # its features without what QEMU has not.
        named = said("sysmon: processor ", start, 5)
        check(named is not None and named.count("|") == 2 and "core" in named,
              "System Monitor did not name its processor in a card: %r" % named)

        chip = said("sysmon: chip ", start, 5)
        parts = [p.strip() for p in named.split("|")] if named else []
        maker = parts[0] if parts else ""
        model = parts[1] if len(parts) > 1 else ""
        want_word = (maker.split() or model.split() or [""])[0]
        check(chip is not None and chip.startswith("%s |" % want_word),
              "the chip has not %r on its lid: %r" % (want_word, chip))

        feats = said("sysmon: features", start, 5)
        check(feats is not None and "VT-x on" not in feats,
              "System Monitor did not say its processor's features, or claimed what QEMU has not: %r"
              % feats)

        # Speed and heat of each core, hidden as it opens: its graphs taller
        # and the page with them, the window as it was.
        sizes, windows = [], []

        for want in ("cores shown", "cores hidden"):
            item = "Speed and Heat of Each Core"

            if not at or item not in at:
                check(False, "the menu has no %s: %r" % (item, sorted(at or {})))
                break

            mark = len(guest.seen)
            click(*at[item])
            got = said("sysmon: " + want + ", ", mark)
            size = re.match(r"(\d+x\d+), the page \d+ wide and (\d+) tall", got or "")
            check(size is not None, "choosing speed and heat did not say %r: %r" % (want, got))
            sizes.append(int(size.group(2)) if size else 0)
            windows.append(size.group(1) if size else None)
            time.sleep(1)
            at = menu(1) if want == "cores shown" else None

        check(len(sizes) == 2 and sizes[0] > sizes[1] > 0,
              "speed and heat did not make the page taller and hidden shorter: %r" % sizes)
        check(len(windows) == 2 and windows[0] == windows[1] and windows[0] is not None,
              "speed and heat changed the window's size: %r" % windows)

        guest.sendkey("esc")
        time.sleep(0.5)

        # ---- Processes (S4): its headings, End on spin, the strip ----
        def press_at(x, y, slide=None):
            click(ox + x, oy + y, slide)

        if "processes" in side:
            mark = len(guest.seen)
            press_at(*side["processes"])
            got = said("sysmon: page processes shown: ", mark, 10)
            check(got is not None and re.fullmatch(
                r"\d+ processes · \d+ threads \(\d+ in the kernel\) · \d+ spaces? · up \d+:\d\d", got),
                "the sidebar's Processes did not show its page with the machine's line: %r" % got)

            heads = dict((h.group(1), (int(h.group(2)), int(h.group(3))))
                         for h in re.finditer(r"(\w+) (\d+),(\d+)",
                                              said("sysmon: processes headings ", mark, 10) or ""))
            listed = parse(said("sysmon: processes rows: ", mark, 5))
            _, seen_rows = places(said("sysmon: processes places ", mark, 5))
            check(len(listed) > 5 and len(seen_rows) > 5,
                  "the Programs page did not say its rows and where they are: %d rows, %r"
                  % (len(listed), seen_rows))
            edges_seen = said("sysmon: processes edges ", mark, 5)
            holds(columns_wrong(edges_seen, ALL_COLUMNS), "every column shown")

            # ---- Process Viewer's own checks, moved here with it (S9) ----
            # The file each runs, its threads, its privilege, and how it
            # draws: System Monitor runs its file and draws with the kit, the
            # console - built into the image - runs none, the window server
            # composes the screen, a server with no window draws nothing.
            by_name = dict((r["name"], r) for r in listed)
            me, console = by_name.get("sysmon"), by_name.get("console")
            check(me is not None and me["file"] == "/Kosmos/Apps/sysmon.lua"
                  and me["threads"] is not None and me["threads"] >= 1,
                  "System Monitor's row does not say it runs /Kosmos/Apps/sysmon.lua: %r" % me)
            check(console is not None and console["file"] is None,
                  "the console, built into the image, says it runs a file: %r" % console)
            kernel = by_name.get("nebula")
            check(kernel is not None and kernel["threads"] is not None and kernel["threads"] >= 1,
                  "the kernel's row has no threads of its own: %r" % kernel)
            user_word = "ring 3" if x86 else "EL0"
            wrong = [r for r in listed if r["name"] != "nebula" and r["priv"] != user_word]
            check(not wrong, "a process not at %s: %r" % (user_word, wrong[:3]))

            # Nebula's own memory: more than its image, less than the machine.
            held = said("sysmon: processes nebula holds ", start, 10)
            n = re.match(r"(\d+) KB of (\d+) KB", held or "")
            check(n is not None and 1024 < int(n.group(1)) < int(n.group(2)),
                  "the Processes page's Nebula row did not hold the kernel's own memory: %r" % held)

            sorted_seen = sort_checks(
                heads,
                press=lambda key: press_at(*heads[key]),
                slide=lambda key: press_at(heads[key][0], heads[key][1], slide=(0, 200)),
                said=said, now=lambda: len(guest.seen), check=check, prefix="sysmon: processes ")

            # End on spin: sorted by id the newest first, so spin is near
            # the top. Its row pressed opens where it is, with End in it.
            line = None
            for _ in range(2 if "id" in heads else 0):
                mark = len(guest.seen)
                press_at(*heads["id"])
                line = said("sysmon: processes sorted by id, ", mark)
            by_id = parse((line or "").split(": ", 1)[-1])
            spin = [r["id"] for r in by_id if r["name"] == "spin"]
            time.sleep(2)
            before = (re.findall(r"sysmon: processes places (.*)", guest.seen) or [""])[-1]
            px, rows_at = places(before)
            check(spin and spin[0] in rows_at and (line or "").startswith("descending"),
                  "spin was not in view sorted by id, the newest first: %r, %r" % (line, before))

            if spin and spin[0] in rows_at:
                ident = spin[0]
                mark = len(guest.seen)
                press_at(px, rows_at[ident])
                picked = said("sysmon: processes selected %d spin" % ident, mark, 10)
                # The strip as the choice said it, not as a --tell before it.
                at = guest.seen.find("sysmon: processes selected %d spin" % ident, mark)
                strip = (said("sysmon: strip ", at, 5) if at >= 0 else None, ident, "spin")
                check(picked is not None, "spin's row was not chosen: %r" % guest.seen[mark:][-400:])
                holds(strip_wrong(*strip), "the strip")
                check(said("sysmon: program opened, ", mark, 10) is not None, "spin's row did not open")

                end_at = re.match(r"(\d+),(\d+)", said("sysmon: end at ", mark, 10) or "")
                time.sleep(1.5)
                after = (re.findall(r"sysmon: processes places (.*)", guest.seen) or [""])[-1]
                row_opened = (before, after, ident)
                holds(opened_wrong(*row_opened), "spin's row")
                check(end_at is not None, "the row that opened did not say where its End is")

                if end_at is not None:
                    mark = len(guest.seen)
                    press_at(int(end_at.group(1)), int(end_at.group(2)))
                    said("sysmon: process %d gone" % ident, mark, 15)
                    ended = (guest.seen[mark:], ident, "spin")
                    holds(ended_wrong(*ended), "End")

                # An arrow opens a row, spin's being gone.
                mark = len(guest.seen)
                guest.sendkey("down")
                check(said("sysmon: processes selected ", mark, 10) is not None,
                      "the down arrow opened no program's row")

            # How each draws, from the latest rows said - the sorting's, by
            # now: the windows are asked only while this page shows, so the
            # rows said as it first draws do not know them yet.
            last = guest.seen.rfind("sysmon: processes drawn: ")
            line = guest.seen[last:].split("\n", 1)[0][len("sysmon: processes drawn: "):] if last >= 0 else ""
            drawn = {}
            for item in line.split("; "):
                parts = item.strip().split(":")
                if len(parts) >= 3:
                    drawn[parts[0]] = (parts[1], parts[2], parts[3] if len(parts) > 3 else "")
            sizes = [v[2] for v in drawn.values() if v[2] != "-"]
            check(sizes and all(re.fullmatch(r"\d+(\.\d)? (B|KB|MB|GB)", s) for s in sizes)
                  and drawn.get("wm", ("", "", ""))[2].endswith(" MB"),
                  "memory is not written as a size, the window manager's in MB: wm %r, %r"
                  % (drawn.get("wm"), sizes[:6]))
            check(drawn.get("nebula", ("", ""))[0] == "kernel",
                  "the kernel's row is not Nebula, of kind kernel: %r" % (drawn.get("nebula"),))
            check(drawn.get("windowserver", ("", ""))[1] == "screen"
                  and drawn.get("sysmon", ("", ""))[1] == "kit"
                  and drawn.get("binfs", ("", "x"))[1] == "-",
                  "draws does not say screen, kit and nothing: windowserver %r, sysmon %r, binfs %r"
                  % (drawn.get("windowserver"), drawn.get("sysmon"), drawn.get("binfs")))

            # The kit's columns: kind's edge dragged 40 wider and kept, and
            # the headings' menu by a right click - last, since a wider column
            # moves every heading to its right.
            edges = dict((k, int(v)) for k, v in re.findall(
                r"(\w+)@(\d+)", (re.findall(r"sysmon: processes edges (.*)", guest.seen) or [""])[-1]))
            if "kind" in edges and "kind" in heads:
                hy = heads["kind"][1]
                at = len(guest.seen)
                guest.mouse_to(*R._to_tablet(ox + edges["kind"], oy + hy, width, height))
                time.sleep(0.3)
                guest.mouse_button(True)
                time.sleep(0.2)
                for step in range(1, 5):
                    guest.mouse_to(*R._to_tablet(ox + edges["kind"] + 10 * step, oy + hy, width, height))
                    time.sleep(0.1)
                guest.mouse_button(False)
                dragged = said("sysmon: processes column kind now ", at, 5)
                kept = said("sysmon: processes columns ", at, 5)
                w = re.match(r"(\d+)", dragged or "")
                check(w is not None and kept is not None and ("kind %s" % w.group(1)) in kept,
                      "the kind column dragged wider was not kept: %r, %r" % (dragged, kept))

                at = len(guest.seen)
                guest.mouse_to(*R._to_tablet(ox + heads["kind"][0], oy + hy, width, height))
                time.sleep(0.3)
                guest.mouse_button(True, "right")
                time.sleep(0.1)
                guest.mouse_button(False, "right")
                check(said("sysmon: processes the headings' menu", at, 5) is not None,
                      "a right click on the Processes page's headings did not open their menu")
                guest.sendkey("esc")
                time.sleep(0.5)
            else:
                check(False, "the Processes page did not say where its headings' edges are: %r"
                      % (edges,))

            time.sleep(2)
            rows_now = told(guest.seen[start:])
            holds(nebula_wrong(rows_now, x86), "Nebula's row")

        # Every page so far in one size, and the bars of a full minute.
        holds(sizes_wrong(guest.seen[start:]), "one window size")
        bars = (re.findall(r"sysmon: first core (.*?)\r?\n", guest.seen[start:]) or [None])[-1]
        holds(histogram_wrong(bars, may_rest=not x86), "a core's histogram")

        for b_ in redesign_controls(LAID, bars or BARS, sentence or SENTENCE):
            check(False, "control: " + b_)

        # Super+Control and an arrow moves the window in front, as the
        # keyboard sends it: `ESC [ 1 ; 13 C` (`keys.md`, K5).
        placed = said("wm: window System Monitor at ", start, 5)
        r = re.match(r"(\d+),(\d+)", placed or "")
        mark = len(guest.seen)
        guest.proc.stdin.write(b"\x1b[1;13C")
        guest.proc.stdin.flush()
        got = said("wm: moved ", mark, 10)
        moved = re.match(r"System Monitor to (\d+),(\d+)", got or "")
        check(moved is not None and r is not None
              and (int(moved.group(1)), int(moved.group(2))) == (int(r.group(1)) + 16, int(r.group(2))),
              "Super+Control+Right did not move System Monitor 16 to the right of %r: %r"
              % (placed, got))

        # ---- The grip: the Overview laid out at the size a person drags ----
        # Each page was laid out once at its own width, so a window grown by
        # its grip showed the same page in a corner of it (Diego on the
        # M700, 23 November). The bottom right corner dragged 160 right and
        # 60 down, then the CPU page shown (`grip_wrong`).
        grip = None

        if moved is not None and "overview" in side and "cpu" in side:
            wx, wy = int(moved.group(1)), int(moved.group(2))
            # The CPU page first: the Overview's row, if it were showing
            # already, would show nothing and say no size.
            mark = len(guest.seen)
            click(wx + side["cpu"][0], wy + side["cpu"][1])
            said("sysmon: page cpu shown: ", mark, 10)
            mark = len(guest.seen)
            click(wx + side["overview"][0], wy + side["overview"][1])
            before = said("sysmon: sidebar overview, ", mark, 10)
            time.sleep(1)
            tiles_before = (re.findall(r"sysmon: tiles (.*)", guest.seen[start:]) or [None])[-1]
            size = re.match(r"(\d+)x(\d+), ", before or "")
            got = cpu = tiles_after = None

            if size:
                gx, gy = wx + int(size.group(1)) - 6, wy + int(size.group(2)) - 6
                mark = len(guest.seen)
                guest.mouse_to(*R._to_tablet(gx, gy, width, height))
                time.sleep(0.3)
                guest.mouse_button(True)
                time.sleep(0.3)
                for i in range(1, 11):
                    guest.mouse_to(*R._to_tablet(gx + 16 * i, gy + 6 * i, width, height))
                    time.sleep(0.06)
                time.sleep(0.4)
                guest.mouse_button(False)
                got = said("sysmon: resized to ", mark, 10)
                time.sleep(1)
                tiles_after = (re.findall(r"sysmon: tiles (.*)", guest.seen[mark:]) or [None])[-1]
                mark = len(guest.seen)
                click(wx + side["cpu"][0], wy + side["cpu"][1])
                cpu = said("sysmon: sidebar cpu, ", mark, 10)

            grip = (before, got, tiles_before, tiles_after, cpu)
            holds(grip_wrong(*grip), "the grip")
        else:
            check(False, "System Monitor's grip was not tried: moved %r, the sidebar %r"
                  % (moved and moved.group(0), sorted(side)))

        # ---- The pointer over a column, and no history switch ----
        # Diego, 6 December 2026: "get rid of the 1 min, 10 min, 1 hour
        # switched on system monitor app", "remove the user and kernel
        # titles on the window bar". The newest column of the processor's
        # graph is hovered and says how long ago and how busy; the window says
        # no history switch is anywhere, and the header holds no User/Kernel.
        one = None
        box = (re.findall(r"sysmon: cpu graph at (\d+),(\d+), (\d+)x(\d+)", guest.seen[start:]) or [None])[-1]

        if moved is not None and box:
            wx, wy = int(moved.group(1)), int(moved.group(2))
            gx, gy, gw, gh = (int(v) for v in box)
            guest.mouse_to(*R._to_tablet(wx + gx + gw // 2, wy + gy - 30, width, height))
            time.sleep(0.4)
            mark_ = len(guest.seen)
            guest.mouse_to(*R._to_tablet(wx + gx + gw - 6, wy + gy + gh // 2, width, height))
            one = said("sysmon: hover ", mark_, 10)

        holds(history_wrong(one, "sysmon: history" in guest.seen[start:]),
              "the minute's column, and no history switch")

        # ---- No LLM: System Monitor is the machine's parts ----
        # Diego, 24 November 2026: "remove the llm monitor entry from the
        # system monitor", "system monitor is for hardware components". The
        # LLM server runs here, and the window looked for it every tenth
        # sample: so a dozen samples after it serves, a row or a tile for it
        # would be up. Its control is what this replaced - the row was there,
        # and LLM twice clicked it, until 0.12.109.
        serving = said("llm: serving /Running/llm", 0, 30)
        time.sleep(14)
        guest._read_available()
        rows = re.findall(r"sysmon: sidebar (\S+) at ", guest.seen[start:])
        tiles = (re.findall(r"sysmon: tiles (.*)", guest.seen[start:]) or [""])[-1]
        check(serving is not None and "llm" not in rows and "llm" not in tiles.split(", "),
              "System Monitor showed the LLM, or its server never ran to show: served %r, "
              "the rows %r, the tiles %r" % (serving, sorted(set(rows)), tiles))

        # ---- The Deskbar's meters open the Overview (row 103) ----
        meters = re.findall(r"deskbar: the meters at (\d+)", guest.seen[start:])
        bar = said("wm: window Deskbar at ", start, 5)
        b = re.match(r"(\d+),(\d+) (\d+)x(\d+)", bar or "")
        check(meters and b, "the Deskbar did not say where its meters are: %r, %r" % (meters, bar))

        if meters and b:
            bx, by, _, bh = (int(v) for v in b.groups())
            mark = len(guest.seen)
            click(bx + int(meters[-1]) + 13, by + bh // 2)
            asked = said("deskbar: System Monitor asked for, the Overview", mark, 10)
            opened = said("sysmon: page overview shown: tiles ", mark, 60)
            check(asked is not None and opened is not None,
                  "a click on the Deskbar's meters did not open System Monitor's Overview: %r, %r"
                  % (asked, opened))

        # Game mode, heard from the window manager while the CPU page
        # showed (row 99): the latest the window told.
        late = told(guest.seen[start:])
        holds(game_wrong(late), "game mode")

        # The controls, over what this boot said.
        for b_ in controls(text, told(guest.seen[start:]), doc, temperatures, first, gpu_why, battery,
                           cost, pace_seen, sorted_seen, ended, strip,
                           side=side, gpu_temperature=gpu_temp, parts=have,
                           limits=limits, spaces=spaces, firsts=firsts, late=late):
            check(False, "control: " + b_)

        for b_ in page_controls(most, (), None, (edges_seen or EDGES, ALL_COLUMNS if edges_seen else FOUR),
                                row_opened, None, folded):
            check(False, "control: " + b_)

        if grip and all(grip):
            for b_ in grip_controls(*grip):
                check(False, "control: " + b_)

        time.sleep(1)
        check("sysmon.lua:" not in guest.seen[start:] and "System Monitor stopped" not in guest.seen[start:],
              "System Monitor said an error: %r" % guest.seen[start:][-800:])
    finally:
        guest.close()

    if failed:
        print("FAIL: %d of %d checks on System Monitor:" % (len(failed), checks))
        for f in failed:
            print("  " + f)
        return 1

    print("PASS: %d checks on System Monitor (rows %d-%d of the inventory on their pages, "
          "QEMU's absences said - TjMax, PL1 and PL2 among them - the spaces' pool, every "
          "core's lane and game mode heard, a sample's cost said, the Overview's Processor, Memory "
          "and Disks and the sidebar opening their pages in one window size, the sentence, a "
          "core's bars against its samples, three paces kept by the clock, the processor's "
          "name, speed and heat of each core "
          "shown and hidden, Programs' headings sorting, no column past its table, a row "
          "opening where it is, Memory's rows opening, End ending spin and its strip "
          "holding its minute, Super+Control+Right moving it, and the Deskbar's meters opening the "
          "Overview; every check's control bit)" % (checks, ROWS[0], ROWS[-1]))
    return 0


def main_io(image):
    """The second half (S5): a stick being read and a network card being
    pulled through, with System Monitor opened on its GPU page by GPU
    Monitor's name (S9)."""
    import http.server
    import threading

    import run_screenshot as R                               # noqa: E402
    import fatstick                                          # noqa: E402
    import scratch                                           # noqa: E402

    doc = inventory()
    stick_ok = fatstick.available()
    extra = ["-netdev", "user,id=net0", "-device", R.device(image, "net") + ",netdev=net0"]

    if stick_ok:
        stick = scratch.path("sysmon-stick.img")
        fatstick.build(stick)
        extra += ["-device", "qemu-xhci,id=usb0",
                  "-drive", "file=%s,format=raw,if=none,id=stick" % stick,
                  "-device", "usb-storage,bus=usb0.0,drive=stick"]

    body = b"n" * (1 << 20)

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            self.send_response(200)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *a):
            pass

    httpd = http.server.ThreadingHTTPServer(("0.0.0.0", 0), Handler)
    port = httpd.server_address[1]
    threading.Thread(target=httpd.serve_forever, daemon=True).start()

    R.extra_args(image, extra)
    guest = R.Guest(image, 120)
    failed, checks = [], 0
    disk, net, graphs, strips, first = None, None, [], [], None
    edges_seen, searched, folded, drives, netted = None, None, None, (), None
    KEY = "/Drives/PHOTOS"

    def check(ok, complaint):
        nonlocal checks
        checks += 1
        if not ok:
            failed.append(complaint)

    def holds(complaints, what):
        check(not complaints, what + ": " + "; ".join(complaints))

    def said(text, since, seconds=30):
        deadline = time.monotonic() + seconds

        while time.monotonic() < deadline:
            at = guest.seen.find(text, since)

            if at >= 0 and "\n" in guest.seen[at + len(text):]:
                return guest.seen[at + len(text):].split("\n", 1)[0].strip()

            time.sleep(0.1)
            guest._read_available()

        return None

    try:
        guest.wait_for("kosmos> ", "reached a prompt")

        if stick_ok:
            deadline = time.monotonic() + 60
            while "watching for devices" not in guest.seen and time.monotonic() < deadline:
                time.sleep(0.3)
                guest._read_available()

            # Half a megabyte at a time, so that the minute has a height.
            reader = ('sys.name("reader") local r = sys.memory(128) for i = 1, 40000 do '
                      'fs.read_into("/Drives/PHOTOS/film.bin", r, i % 8 * 524288, 524288) sys.sleep(50) end')
            guest.type('fs.write("/Temporary/reader.lua", [==[%s]==])' % reader)
            time.sleep(1)
            guest.type("/Temporary/reader.lua &")
            time.sleep(1)

        pull = ('sys.name("pull") local http = use("/Kosmos/Libraries/http.lua") '
                'for _ = 1, 3000 do http.get("http://10.0.2.2:%d/mb") end' % port)
        guest.type('fs.write("/Temporary/pull.lua", [==[%s]==])' % pull)
        time.sleep(1)
        guest.type("/Temporary/pull.lua &")
        time.sleep(1)

        # No startup windows: the desktop's own System Monitor opens after
        # this one and over it, and takes the clicks meant for it (as
        # `run_machine` and `run_windows` keep theirs quiet).
        guest.type('fs.write("/Home/Preferences/startup", { items = {} })')
        start = len(guest.seen)
        # By GPU Monitor's name (S9, decision 3): a retired window's name is
        # System Monitor on that window's page - so the GPU page shown first
        # below is this name's doing, and `sysmon:--tell` would show the
        # Overview.
        guest.type("wm gpumon:--tell")

        opened = said("sysmon: window at ", start, 90)
        m = re.match(r"(\d+),(\d+); more at (\d+),(\d+)", opened or "")

        if m is None:
            print("FAIL: System Monitor never said where its window is.\n--- the guest said ---\n"
                  + guest.seen[start:][-1500:])
            return 1

        ox, oy, dx, dy = (int(v) for v in m.groups())
        width, height, _ = R.pixel_reader(guest.screendump())

        def click(x, y):
            guest.mouse_to(*R._to_tablet(ox + x, oy + y, width, height))
            time.sleep(0.4)
            guest.mouse_button(True)
            time.sleep(0.2)
            guest.mouse_button(False)
            time.sleep(0.5)

        def blue(at, x0, y0, x1, y1):
            """Where `io_in` is in a box, its line or what is under it: the
            line is blended with the look's ground, so by its hue."""
            for y in range(y0, y1):
                for x in range(x0, x1):
                    r, _, b = at(x, y)
                    if b - r >= 90:
                        return x, y

            return None

        def minute(page, mark, what):
            """The page's minute, looked at: `io_in` above its middle line
            and none below."""
            box = re.match(r"(\d+),(\d+), (\d+)x(\d+)", said("sysmon: %s graph at " % page, mark, 5) or "")

            if not box:
                check(False, "the %s page did not say where its minute is" % page)
                return

            gx, gy, gw, gh = (int(v) for v in box.groups())
            shot = guest.screendump()
            _, _, at = R.pixel_reader(shot)
            os.makedirs(os.path.join("build", "gate"), exist_ok=True)
            with open(os.path.join("build", "gate", "x86-sysmon-%s.ppm" % page), "wb") as f:
                f.write(shot)

            x0, y0 = ox + gx, oy + gy
            centre = y0 + gh // 2
            above = blue(at, x0 + gw // 2, y0, x0 + gw - 1, centre - 2)
            below = blue(at, x0 + 1, centre + 3, x0 + gw - 1, y0 + gh)
            graphs.append((above, below, what))
            holds(graph_wrong(above, below, what), "the minute")

        # ---- The GPU page, opened from outside ----
        first = said("sysmon: page gpu shown: ", start, 10)
        holds(gpu_opened_wrong(first), "the GPU page")

        # ---- The inventory, with the stick and the card there ----
        check(said("sysmon: row 86 network: ", start, 60) is not None,
              "System Monitor did not tell its inventory with --tell")
        time.sleep(1)
        rows = told(guest.seen[start:])
        side = dict((s_.group(1), (int(s_.group(2)), int(s_.group(3))))
                    for s_ in re.finditer(r"sysmon: sidebar (\S+) at (\d+),(\d+)", guest.seen[start:]))
        have = {k for k in ("gpu", "disks", "network") if k in side}
        holds(missing(rows, doc, rows=range(42, 87), parts=have), "the inventory, rows 42-86")
        holds(gpu_absent_wrong(rows, side, said("sysmon: gpu temperature ", start, 5)),
              "the GPU page under QEMU")

        # ---- The stick's row: the Disks page, reader the busiest ----
        if stick_ok:
            mark = len(guest.seen)
            check("disks" in side, "the sidebar has no Disks row: %r" % sorted(side))
            click(*side.get("disks", (0, 0)))
            shown = said("sysmon: page disks shown: ", mark, 15)
            place = re.match(r"(\d+),(\d+)", said("sysmon: drive %s at " % KEY, mark, 30) or "")
            check(shown is not None and place is not None,
                  "the Disks page did not list the stick: %r, %r" % (shown, place))

            folded = press_folds("disk_files", lambda: guest.seen, said, click)
            holds(folds_wrong("the last files", folded), "the Disks page")

            if place:
                at_ = len(guest.seen)
                click(int(place.group(1)), int(place.group(2)))
                chose = said("sysmon: disks %s read " % KEY, at_, 10)
                check(chose is not None, "the stick's row pressed did not choose it")

                deadline = time.monotonic() + 60
                while time.monotonic() < deadline:
                    best = disk_best(guest.seen[mark:], KEY, "reader")
                    if best and best[0] > 2000 and best[1] > 2000:
                        break
                    time.sleep(0.5)

                disk = (guest.seen[mark:], KEY, "reader")
                holds(disk_wrong(disk_best(*disk), KEY, "reader"), "the Disks page")
                minute("disks", mark, "the Disks page")
                drives = re.findall(r"sysmon: disks \S+ read [^\r\n]*", guest.seen[mark:])
                holds(together_wrong(drives), "the Disks page")
        else:
            print("  SKIP: the stick's checks - mtools is not installed")

        # ---- The sidebar's Network: pull's megabytes ----
        check("network" in side, "the sidebar has no Network row: %r" % sorted(side))

        if "network" in side:
            mark = len(guest.seen)
            click(*side["network"])
            check(said("sysmon: page network shown: ", mark, 15) is not None,
                  "the sidebar's Network did not show its page")

            deadline = time.monotonic() + 90
            while time.monotonic() < deadline:
                best_in, best_conn = net_best(guest.seen[mark:], "pull")
                if best_in and best_in > 200000 and best_conn and best_conn > 100000:
                    break
                time.sleep(0.5)

            net = (guest.seen[mark:], "pull")
            holds(net_wrong(net_best(*net), "pull"), "the Network page")
            minute("network", mark, "the Network page")
            netted = (re.findall(r"sysmon: network in [^\r\n]*", guest.seen[mark:]), "pull")
            holds(by_program_wrong(*netted), "the Network page")

            for key in ("net_wired", "net_conns"):
                folded = press_folds(key, lambda: guest.seen, said, click)
                holds(folds_wrong(key, folded), "the Network page")

        # ---- Rates in bits a second, from the dots ----
        mark = len(guest.seen)
        click(dx, dy)
        item = re.match(r"(\d+),(\d+)",
                        said("ui: System Monitor's menu item Bits a Second at ", mark, 10) or "")
        check(item is not None, "the dots did not open System Monitor's menu")

        if item:
            # The menu says where it is on the screen, and `click` is the window's.
            click(int(item.group(1)) - ox, int(item.group(2)) - oy)
            said("sysmon: rates in ", mark, 10)
            holds(bits_wrong(guest.seen[mark:]), "the dots")

        # ---- The strip, with what S5 adds ----
        if "processes" in side:
            mark = len(guest.seen)
            click(*side["processes"])
            check(said("sysmon: page processes shown: ", mark, 10) is not None,
                  "the sidebar's Processes did not show its page")
            edges_seen = said("sysmon: processes edges ", mark, 10)
            holds(columns_wrong(edges_seen, FOUR), "the columns as the page first opens")
            field = re.match(r"(\d+),(\d+)", said("sysmon: search at ", mark, 10) or "")

            def choose(name):
                """`name` typed in the search and its row opened; the strip
                lines said for it from then on, for twenty seconds."""
                nonlocal searched
                click(int(field.group(1)), int(field.group(2)))
                at_ = len(guest.seen)

                for key in name:
                    guest.sendkey(key)

                line = said('sysmon: processes search "%s", ' % name, at_, 20)
                searched = (line, name)
                holds(searched_wrong(line, name), "the search")
                ident = next((int(i) for i, n in re.findall(r"(\d+):(\S+)", line or "") if n == name), None)
                time.sleep(2)
                px, rows_at = places((re.findall(r"sysmon: processes places (.*)", guest.seen) or [""])[-1])

                if ident not in rows_at:
                    check(False, "%s was not in view once searched for: %r, %r" % (name, line, rows_at))
                    return None, []

                at_ = len(guest.seen)
                click(px, rows_at[ident])
                check(said("sysmon: processes selected %d %s" % (ident, name), at_, 10) is not None,
                      "%s's row was not chosen" % name)
                time.sleep(20)
                lines = re.findall(r"sysmon: strip (%d %s: .*)" % (ident, re.escape(name)), guest.seen[at_:])

                click(int(field.group(1)), int(field.group(2)))
                for _ in name:
                    guest.sendkey("backspace")
                said('sysmon: processes search "", ', at_, 10)
                return ident, lines

            if field:
                for name, drive, remote in ((("reader", KEY, None),) if stick_ok else ()) + \
                                           (("pull", None, "10.0.2.2"),):
                    ident, lines = choose(name)

                    if ident is None:
                        continue

                    good = [l_ for l_ in lines if not strip_io_wrong(l_, name, drive, remote)]
                    line = good[0] if good else (lines[-1] if lines else None)
                    strips.append((line, name, drive, remote))
                    holds(strip_io_wrong(line, name, drive, remote), "the strip")
            else:
                check(False, "the Programs page did not say where its search is")

        # The controls, over what this boot said.
        for b_ in io_controls(guest.seen[start:], disk, net, graphs, strips, first) + \
                page_controls(None, drives, netted, (edges_seen or EDGES, FOUR), None, searched, folded):
            check(False, "control: " + b_)

        check("sysmon.lua:" not in guest.seen[start:] and "System Monitor stopped" not in guest.seen[start:],
              "System Monitor said an error: %r" % guest.seen[start:][-800:])
    finally:
        transcript = guest.seen
        guest.close()
        httpd.shutdown()

    if failed:
        print("FAIL: %d of %d checks on System Monitor's GPU, Disks and Network pages:" % (len(failed), checks))
        for f in failed:
            print("  " + f)
        print("--- the guest said ---\n" + "\n".join(
            l_ for l_ in transcript.splitlines()
            if "wm: button" not in l_ and "sysmon: network in 0 B/s" not in l_)[-4000:])
        return 1

    print("PASS: %d checks on System Monitor's GPU, Disks and Network pages (the GPU page "
          "opened from outside with no GPU in the driver's words; rows 42-86 on their pages; "
          "the stick chosen on the Disks page with reader the busiest and its minute mirrored; "
          "Network with pull's megabytes and its connection the busiest, mirrored too; bits "
          "a second from the dots; the drives adding up, the programs using the network with "
          "their connections, the search; the strip with reader's drive and pull's connection; every "
          "check's control bit)" % checks)
    return 0


def main_cores(image):
    """Twenty-four cores: eight across, every one read and none of its words
    cut, closed and with speed and heat shown."""
    import run_screenshot as R                               # noqa: E402

    R.extra_args(image, ["-smp", "24"])
    guest = R.Guest(image, 180)
    failed = []

    def said(text, since, seconds=120):
        deadline = time.monotonic() + seconds

        while time.monotonic() < deadline:
            at = guest.seen.find(text, since)

            if at >= 0 and "\n" in guest.seen[at + len(text):]:
                return guest.seen[at + len(text):].split("\n", 1)[0].strip()

            time.sleep(0.2)
            guest._read_available()

        return None

    try:
        guest.wait_for("kosmos> ", "reached a prompt")
        guest.type('fs.write("/Home/Preferences/startup", { items = {} })')

        for cores in ("false", "true"):
            guest.type('fs.write("/Home/Preferences/sysmon", { cores = %s })' % cores)
            start = len(guest.seen)
            guest.type("wm sysmon:--tell cpu")
            shown = said("sysmon: page cpu shown: ", start)
            lanes = said("sysmon: row 96 cpu: ", start)
            cut = said("sysmon: cut core words ", start)

            if not (shown or "").startswith("24 cores"):
                failed.append("the Processor page did not show twenty-four cores: %r" % shown)
            if "24 lanes, 24 read" not in (lanes or ""):
                failed.append("not every core was read: %r" % lanes)

            failed += cut_wrong(cut)
            R.stop_desktop(guest)

        if not cut_wrong("17"):
            failed.append("control: a core's number cut was not caught")
    finally:
        guest.close()

    for f in failed:
        print("FAIL: " + f)

    if not failed:
        print("PASS: twenty-four cores on the Processor page, every one read and no word cut")

    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
