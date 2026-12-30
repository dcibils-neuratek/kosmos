# System Monitor, redesigned

Diego, 29 December 2026: "can we make the system monitor app more refined and
better designed? now i feel it has lots of data all scattered around and
different sized for a lot of things. the cores of the processor look too
cramped. lets redesign it with a sense of clarity and simpleness with the
option to see more details in some areas as needed".

Drawn in `sysmonitor-redesign.html`, for Diego to agree. Nothing is built.
`sysmonitor.md` stays the record of what the application measures, and its
numbered rows are the numbers used here. **Every reading in the drawing is
invented**, for a Core i7-6700 with 32 GB. Its 1 and 4 core settings stand for
a virtual machine with no sensors and no graphics driver, and 24 for a Ryzen 9
5900X.

---

## What a person can do

The window opens on a sentence: "Everything is fine", "Working hard, and
fine", or what is wrong and which program is behind it, with a button that
goes to that program. Under it is one row for each part of the computer, then
the five programs using the processor most, or using memory most when memory
is the trouble.

Everything today's window shows, and where it goes. "Opens" means it is behind
a row with a down arrow.

| Today (rows of `sysmonitor.md`) | In the new design |
|---|---|
| Busy, speed, temperature, power (6, 7, 8, 10, 16) | Processor, the four figures |
| The model (2) | Processor's header |
| Cores, rated speed, features (3, 4, 5) | Processor, *About this processor*, opens |
| Each core busy, and over the last minute (10, 12, 14) | Processor, *Cores*, always there |
| Speed and temperature for each core, on a taller graph (13) | *Cores*, *Show speed and heat*, opens |
| Programs' and the kernel's share of a core (11) | the pointer over a core's graph |
| One graph past 32 cores, and one for each on asking (15) | the page's graph; *Cores* |
| Why it is held (9) | the Overview's sentence while it happens; Heat and power, *Limits* |
| Who ran, switches, the longest wait for a key, game mode (96 to 99) | Processor, *What ran on each core*, opens, with Open Scheduler… |
| Memory used, free, its minute, who holds most (21, 34, 101) | Memory: figures, graph, *Using it most* |
| Threads, processes, endpoints, address spaces (22 to 24) | Memory, *Kernel limits*, opens |
| Nebula's memory (36) | a row of its own in Memory and Programs |
| Cache hits, the GPU's buffers in memory (48, 71) | Memory, *Disk cache and graphics*, opens |
| Programs and their columns (19, 25 to 36) | Programs: name, kind, processor, memory. The rest when a row is opened, or as columns from ⋮ or a right click on the headings |
| Sorting, columns kept, the choice following its program (37 to 39) | the same |
| End and what it did (20, 40) | in the opened row, and ⋮. What it did is said in the header, as today |
| Refresh (41) | ⋮ |
| The selected process's strip: its minute, drives, connections, buffers | the opened row |
| The GPU's busy, clock, power, memory now (43, 45, 52, 54, 55) | Graphics, the four figures |
| Render and blitter (44, 51) | *What it is doing*: Drawing, Copying |
| Its clock, power and memory over the minute (46, 48) | *Speed, power and memory*, opens |
| The display, flips, underruns, rendering mode (49, 56, 57) | *The screen*, opens |
| Asleep, device id, range, Vulkan (42, 47, 53, 58) | *About this graphics chip*, opens |
| Who holds its memory (50) | *Using its memory most* |
| The drives, reading and writing now (61, 63, 64, 66) | Disks, *Drives*. The figures and the graph add them all up |
| A drive's minute, peak, latency, cache, totals (67 to 72) | that drive's row, opens |
| Programs using it, last file (73) | *Using them most*; *Last file each program used*, opens |
| In and out now, the minute (77, 78) | Network: figures and graph |
| The card, address, totals, packets, dropped, peak (75, 76, 79 to 83) | the adapter's row, opens |
| Connections (84) | *Using it most*, added up by program; *Every connection*, opens |
| Up for (85) | the Overview, under the sentence |
| Limits, and each core's temperature | Heat and power: *Cores*; *Limits*, opens |
| The power graphs | Heat and power, *Power over the last minute*, opens |
| The battery (102) | a figure on Heat and power, where there is one |
| The pace, bytes or bits, the words over the graph (17, 18, 74, 86) | ⋮; "1 minute ago" and "Now" under the graph |
| A graph's column under the pointer | the same, on every graph |
| "Slow to answer", "No data" (65) | in place of the value, as today |
| `sysmon disks /Home`, `procs`, `gpumon`, `diskmon`, `netmon`, the bars' click | the same pages, the drive's row opened |
| `--tell` (60) | the same rows, whether or not they are open |

**Taken out of the window**, each on purpose:

- **The drawn chip, card, memory stick and port** (1, 62). Four pictures at
  three sizes that say nothing the page's name doesn't. This Machine keeps
  them.
- **Video and Video enhance** (44). The driver measures neither, so they only
  ever show a dash.
- **The graph of flips** (49). Its numbers stay in *The screen*.
- **The package's temperature on the Graphics page.** It is the processor's,
  and it is on two other pages.
- **The numbers in the sidebar.** The Overview shows the same six. Question 2.
- **The drives in the sidebar.** They are rows on the Disks page.

**New**: the sentence, all drives added together, search in Programs, and a
program's graphs opening in its own row.

The 1 minute, 10 minutes and 1 hour switch and the User and Kernel legend,
which Diego took out on 6 December, stay out. So does the LLM.

---

## What is wrong today

From the code at 0.12.515, and the pictures there are: `website/images/apps/sysmon.jpg`,
which is older than December's changes, and the newest dated screenshot,
where the window is mostly covered. No picture of today's whole window was
found, so the sizes below are worked out from the code and not measured on a
screen.

**The whole window**

- **It changes size with every page.** A page brings its own width: 880 for
  the Overview, CPU, Memory, Heat and Network, 1080 for the GPU, 1240 for
  Disks, 1332 for Processes. The place a person clicked moves.
- **It does not fit a 768 screen.** No page scrolls, so the window is as tall
  as its page: about 790 for CPU with eight cores and about 880 for the GPU.
- **Eight graph heights**: 24, 40, 56, 72, 84, 96, 120, and 20 in the drive
  list.
- **Eleven colours for readings.** Green and red are a processor's normal
  work, so the calm state of a good computer is drawn in the colours of a
  fault. The graphs' ground is one near-black (`0xff16181d`) in every look,
  which puts black boxes on a white window.
- **The sidebar's rows are indented for icons they do not have.**

**Page by page**

- **Overview.** Up to seven cards of different heights, packed into whichever
  column is shorter, so where a card lands depends on the machine. Nothing
  says whether anything is wrong. With eight cores each gets a graph 70 wide,
  narrower than "Core 1 · 23%", so its words are cut. This is the cramping.
- **CPU.** Six kinds of thing in one page: a chip card, up to eight graphs,
  two package graphs, coloured lanes, a legend and three small tiles. A core's
  graph is 148 wide, too narrow for "3.41 GHz · 62 °C · 100%", so some cores
  can show a shorter version than others.
- **Memory.** Kernel objects, which almost nobody needs, come before the
  programs that hold the memory.
- **Processes.** Eleven columns, four bars above and a strip below. The strip
  is far from the row it describes, and its numbers for drives and
  connections are cut to a third of the width.
- **GPU.** Six graphs, and a second column 240 wide that repeats busy, clock,
  asleep, power, memory and temperature.
- **Disks.** Two lists side by side, the drives already being in the sidebar.
  The chosen drive's rate is shown three times.
- **Network.** The calmest page, and close to the new shape.
- **Heat and power.** Ten readings in a grid, half of them repeating the
  graphs above, with names like "Sustained limit (PL1)".

---

## The rules

1. **Every page has the same four parts, in this order**: figures over one
   graph; what the part is made of; the programs using it most; more, closed.
   A page leaves out a part it has nothing for. The Overview replaces the
   figures with the sentence, and Programs is one list.
2. **One grid of four columns.** Cards are the page's full width, 14 in, and
   everything in them starts on one of the four columns: a figure, a core, a
   value, a bar. Past 8 cores each column is halved, so 24 cores are three
   rows of eight.
3. **Four sizes of type**, all the kit's: `page` 22 for the sentence,
   `display` 28 for the figures, `body` 18 for everything read, `small` 15 for
   what a figure is called. `caption` and `figure` are not used.
4. **Three heights of graph**: 86 at the top of a page, 60 in what opens (54
   for a core), 30 in an Overview row.
5. **Two arrows.** Down opens the row where it is, and the arrow turns up. Right
   goes to another page. Nothing else hides or moves. What was opened is kept.
6. **Colour means something.** The accent is an amount. The two rate colours
   (`io_in`, `io_out`) are the two directions, as everywhere. Amber is
   trouble and is seen only then. The lanes keep their colours, with their
   names under them.
7. **One size of window**, 1000 by 656, which fits between the bar and the dock
   on 1366 by 768. A page never resizes it. A page taller than it scrolls. All
   the pages but Programs fit unopened with eight cores. It goes down to 820
   by 480.
8. **What the machine lacks is absent**: no row, figure or page. A virtual
   machine has no Heat and power.

**The words**: Processor, Graphics, Programs; "A read takes" for latency,
"Answered from memory" for cache hits, "Slows down at" for the throttle point.

**The sentence**, the first that is true:

| When | It says |
|---|---|
| the processor is held for heat | The processor is too hot and has slowed down |
| memory over 90% used | Memory is nearly full |
| the battery under 10% and not charging | The battery is nearly empty |
| a source is slow to answer | The disk is slow to answer (its name) |
| the processor over 70% for ten seconds | Working hard, and fine |
| otherwise | Everything is fine |

The drawing shows the second, fifth and last.

---

## The architecture

System Monitor still counts nothing. The sampling, the differences and the
histories are as `sysmonitor.md` has them. This changes how they are drawn.

| Piece | Supplied by | New? |
|---|---|---|
| Readings and rates | `sysmon/sample.lua` over `meters.lua`, `pulse.lua`, `drivelist.lua`, `gpu.lua` | as they are, with three additions below |
| History | the Series Kit through `ui.history` | a filled-line mode in C, `SERIES_AREA`, and the look's own ground |
| Header, search, ⋮, sidebar with icons and a warning dot | `ui.header`, `ui.field`, `ui.dots`, `ui.sidebar` | as they are |
| Scrolling | `ui.cards` scrolls already; its scrollbar is the kit's | shared by the new page |
| **A row that opens where it is** | `ui.fold` | **new in the kit** |
| **Figures**, one to four over their names | `ui.figures` | **new in the kit** |
| **Levels**: name, value and bar on the grid | `ui.levels` | **new in the kit**, taking over from `proctable.level` |
| The programs' list | `proctable.lua` on `ui.columns` | a row that opens; four columns shown at first |
| Who ran | `ui.lanes` | as it is |
| The sentence | `sysmon/verdict.lua`: readings in, a sentence and a program out | new, the application's, tested on the Mac |

**Would another application want them?** `ui.fold` is wanted by Preferences,
This Machine and the error sheets, whose Details fold. `ui.figures` and
`ui.levels` are wanted by LLM Monitor, Disk Benchmark and Sandboxes.

**Three additions to the sampling**: all drives' rates added together;
connections added up by program; and a program's share in tenths, since
`procshare.lua` rounds to a whole percent and most rows would read 0%.

**Two things the drawing shows that the system does not supply yet**: traffic
for each adapter, since the network stack keeps one count for the machine
(W9c's second half in `roadmap.md`), and a drive's model. Until they exist, the
adapter in use shows the machine's traffic, and a drive shows its name and
place.

**Messages and regions.** Nothing changes: each reading is a small answer to a
question asked on the window's clock, and the lists of connections come in a
region the window owns. The histories are the window's own memory. The Disks
page asks every drive for its programs, which the Processes page does today.
It is asked only while that page shows.

**The busiest path** is Programs, once a second: about sixty rows, of which
about eighteen are on screen. Only those are drawn. The Overview draws six
graphs and five rows, where today it draws fourteen graphs with eight
cores and two drives. The Processor page draws nine graphs, one call into C
each. The time goes, by expectation, on text and on the round trips to the
servers. `--tell` prints the cost of a sample already, so it is measured on
the M700 before and after.

---

## The steps

Each is small, has its own check, and leaves the window working.

1. **R1, the kit's three pieces**: `ui.figures`, `ui.levels`, `ui.fold`, and
   the Series Kit's filled line. Host tests, and a picture of each.
2. **R2, the window**: one size, a page that scrolls, the sidebar's icons and
   new names. `x86-sysmon` gains a check that no page resizes the window.
3. **R3, Processor**, in the four parts, with 1, 4, 8 and 24 cores checked for
   cut words.
4. **R4, the Overview and its sentence**, with `verdict.lua` tested on the Mac
   for each line of its table.
5. **R5, Memory, and Heat and power.** BUILT (0.12.519)
6. **R6, Disks and Network**, with their totals. BUILT (0.12.519)
7. **R7, Graphics.** Looked at on the M700, since QEMU has no such GPU. BUILT (0.12.524)
8. **R8, Programs**: the row that opens, search, the four columns. BUILT (0.12.519)
9. **R9, what is no longer used goes**: the tiles, the package graphs, the
   GPU's side column. Every row of the inventory still told. The cost of a
   sample compared with today's, and each page put beside this drawing.
   BUILT (0.12.524)

---

## Questions for Diego

1. **The names**: Processor, Graphics and Programs in place of CPU, GPU and
   Processes? **Recommended: yes**, with the old words still finding the pages
   from the launcher pad.
2. **The sidebar's numbers**: gone, with an amber dot when a part needs
   attention? **Recommended: yes.** They are the second copy of the Overview,
   and they change every second beside whatever is being read.
3. **Cores as bars, with graphs one click away?** **Answered on 29 December: no.**
   Diego: "the cores need a histogram instead of a instant bar as i want to
   tell which core has been being used for the past seconds". Each core shows
   its last minute as columns from the start, 30 of two seconds (20 of three
   past eight cores), each as high as the busiest second in it. Its speed and
   temperature open.
4. **One colour for every amount**, in place of green, red, purple, blue and
   orange? **Recommended: yes.** The kernel's share of a core is then in the
   pointer's words.
5. **The sentence's limits**: memory at 90%, the battery at 10%, the processor
   at 70% for ten seconds and never called a fault? **Recommended: these**,
   changed after a week of use if they cry wolf.
6. **The drawn chip and cards leave this window**, and stay in This Machine?
   **Recommended: yes.**
7. **When**: inside Release 1? **Recommended: yes, R1 to R4 first.** They hold
   what was asked for, the cores and the Overview, and the other pages keep
   working as they are until their step.

## Added after it was agreed (29 December 2026)

- **Graphics lists the programs that keep the chip busy**, a game or Cafesa3D
  first, each with its last minute and its share now. Diego: "we need to see
  the processes that are no using memory the most but keeping the gpu usage
  high like games". Who holds its memory moves into *Using its memory*, which
  opens. Drawing and Copying show their last minute as well.
- **Heat and power shows each core's temperature over the last minute**, from
  30 to 100 °C, in place of a bar ("an instant bar as its useless").
- **No instant bar is left for anything that changes from second to second.**
  A bar stays for a level: how full memory is, a program's share in a list.

**What the driver has to say for it.** `intelgpu` counts each engine's busy
time and keeps one total for each. It knows the process behind each piece of
work (`holder_of_request`), so it adds the same time to that process's count too, and
a new request answers the counts, a page at a time: process, engine,
microseconds. `sysmon/sample.lua` takes the difference each second. A program
that ended keeps its row until the next sample. Under QEMU there is no such
GPU, so the count is tested on the stand-in engine and looked at on the M700.
This is part of step R7.
