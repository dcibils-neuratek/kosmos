<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# Benchmark

Diego, 7 December 2026: "Create a 3d benchmark app like 3d mark that test
and stresses the computer, GPU, cpu, memory", and "I want yo have that so I
can benchmark several different computers in various things".

This is the design: the feature set, the architecture, and the decisions.
The window is `docs/benchmark.html` and the picture of what it stands on
`docs/benchmark-architecture.png`. **The mockup was agreed on 7 December
2026** (Diego: "benchmark mockup is perfect"); the ten decisions below are
still his. Nothing here is built.

The machines it is for are the ones Kosmos runs on today: QEMU's q35 and
`virt`, the ThinkPad T14, the ThinkCentre M700, the Mac Pro 2013, and the
Raspberry Pi 5 when it arrives. The point is to put them side by side.

**It replaces System Benchmark.** There is one already, `sysbench.lua` on
`bench.lua`, and `release1.md` section 4 says what is wrong with it: its
processor tests run on one core of a machine that has spread work over
every core since 0.10.22, it has no GPU and no memory test worth the name,
and its reference is a QEMU run from 0.6.11. A second benchmark beside it
would be two engines that disagree. So Benchmark takes `bench.lua`'s tests
in as its System group, `score` becomes its console face, and System
Benchmark goes.

---

## What a person can do

1. **Run the whole machine** with one press: every test in order, about ten
   minutes at the Standard preset, ending in one score and a score for each
   part.
2. **Choose the tests**, each a tick box with how long it takes:
   - **Graphics** - 3D scenes drawn by the GPU through Vulkan, at a chosen
     resolution, scored by frames a second.
   - **GPU compute** - work on the GPU with no picture: arithmetic, memory
     bandwidth and a matrix product.
   - **Processor, one core** and **Processor, every core** - the same
     workloads run on one thread and then on a thread per core, so the
     scaling is a number too.
   - **Memory** - bandwidth (read, write, copy) on one core and on all, and
     latency at every size from the first cache to main memory, drawn as a
     curve.
   - **Storage** - Disk Benchmark's sequential and random rows on `/Home`,
     off by default.
   - **System** - what Kosmos itself costs: a message round trip, a context
     switch, the Lua runtime, 2D drawing. `bench.lua`'s groups, kept.
3. **Choose a preset**: Quick (about two minutes, for a first look),
   Standard (the one to compare), and Custom, where the resolution, the
   scenes' detail, the seconds a test gets and the number of runs are set.
4. **Watch a test run.** A 3D scene fills the window with its numbers over
   it: frames a second, a graph of frame times, GPU and processor time a
   frame, triangles and draw calls, the temperature and the clock. The other
   tests show a progress bar and their numbers as they arrive. Escape stops.
5. **Read the result**: the overall score large, each part's score, and
   under each its real numbers - average frames a second and the slowest
   1%, operations a second, GB/s, nanoseconds - so a score can always be
   taken apart again. The machine, the build and the settings are on the
   same page.
6. **Run a stress test**: a scene looped for 10, 20 or 60 minutes, alone or
   with every core and the memory loaded beside it. Each loop's frame rate,
   the temperatures, the clocks, the power and any throttling are drawn over
   time. The result is a stability figure, the slowest loop against the
   fastest, and a pass at 97%. Every loop also checks its own answers, so a
   machine that runs hot enough to compute wrong says so.
7. **Keep every run.** Each finished run is a file in `/Home/benchmarks`,
   named by the machine and the time, holding the scores, the raw numbers,
   the machine, the build and the settings. Disk Benchmark's runs already go
   there.
8. **Compare machines.** The Compare page puts chosen runs side by side, a
   column a machine and a row a test, with bars against whichever run is
   the baseline. Runs from another computer arrive as files: from a stick in
   `/Drives`, a share under `/Network`, Transfer, or Mail. Tracker opens a
   results file in Benchmark, and Add Results… opens the Open panel.
9. **Run it without a screen.** `score` at the prompt, over the serial line
   or Telnet, runs the same tests (all but Graphics), prints each as it
   arrives, and saves the same file. A board with a cable and no display
   gets the same numbers.
10. **Know when a number means little.** A run under an emulator is marked
    *emulated* everywhere it is shown, and a GPU test drawn by `lavapipe`
    is marked *software, on the processor*. Neither is hidden; both are
    said.

What it does not do: upload results anywhere, or rank machines on a
website. Files first (decision 7).

---

## The tests

Every test has a fixed unit, says it, and keeps the raw number next to
its score.

### Graphics

Two scenes, both drawn by the 3D Kit on Vulkan, both needing no network
and no file outside the image:

- **Islands** - an invented archipelago from `k3d_island.c`, Flight's
  islands, flown over on a fixed path: terrain chunks at every level of
  detail, the sky, haze, the sun's shadow map and water. Heavy on vertices
  and on shading. About 600,000 triangles a frame at Standard.
- **Hangar** - a field of models, Flight's aircraft among them, each its
  own draw with its own matrix, turning in place under a moving light.
  Heavy on draw calls and textures: what a busy game scene asks of the
  driver as well as of the GPU.

**Each scene is a fixed amount of work**: the camera follows a path by
simulated time, a step of 1/60 s a frame, so every machine draws the same
frames, and the score is frames over the counter's seconds. The fast
machine finishes sooner; the slow one takes longer and is capped at three
times the scene's length, after which it scores what it reached.

**Drawn off the screen for the score, on the screen to be seen.** The
scored frames go into an image of the chosen size (1920x1080 at Standard)
and are never shown, so the window's size and the copy to the window
(`flight.md`: about 1-2 ms until G9) do not enter the score. Every eighth
frame is also presented, smaller, so the person watching sees the scene.
Decision 5 is whether that is right.

Reported: average frames a second, the slowest 1% of frames, GPU time a
frame from Vulkan's timestamps (`kvk_time_*`), processor time a frame, and
the device - `anv` on HD Graphics 530, or `lavapipe`.

### GPU compute

Through the Vulkan Kit's compute pipelines, the door the LLM Kit already
uses (`kvk.h`, `llm_vk.h`), so it runs wherever Vulkan does:

- **Bandwidth** - the LLM Kit's `readbw.comp`, as it is: GB/s the shader
  reads.
- **Arithmetic** - a shader of fused multiply-adds, in GFLOPS.
- **Matrix** - the LLM Kit's matrix-vector product (`mmv_q4r.comp`) at a
  fixed size, in tokens' worth a second. It is what Xavier waits on.

The Compute Kit's EU programs (`compute_kosmos.c`) are Intel only and are
left out: one door, the one every GPU has (decision 6).

### Processor

**The workloads are Kosmos's own kits doing their real work**, in C, on
inputs carried in the image:

| Workload | Supplied by | Unit |
|---|---|---|
| Compress | the compress kit's `deflate.c`, a 4 MB mixed corpus | MB/s in |
| Decompress | `inflate.c`, the same corpus | MB/s out |
| Encrypt | the Crypto Kit: ChaCha20-Poly1305 and AES-GCM | MB/s |
| Hash | the Crypto Kit: SHA-256 and BLAKE2b | MB/s |
| Pictures | gfx's JPEG decoder on a 12-megapixel photograph | megapixels/s |
| Ray tracing | the 3D Kit's `k3d_trace.c`, Cafesa3D's tracer, a fixed scene | rays/s |
| Lua | `bench.lua`'s processor and runtime loops | operations/s |

This answers "how fast is this machine at what Kosmos does with it", which
is what Diego wants to compare, and it costs no second copy of a
compressor or a cipher: the benchmark calls the kits through their doors.

**One core**: one worker thread runs each workload for its seconds.
**Every core**: a worker per processor the machine reported, each running
the same workload at once. The result is the total, and the scaling -
every core over one core - is shown beside it ("6.1 times on 8 threads").

**Every workload checks its answer.** Each run ends with a hash of its
output against the one the build computed on the Mac. A wrong hash is an
error, written into the result, and it is what the stress test is watching
for.

### Memory

New C, in the Benchmark Kit, because no kit measures memory and Lua cannot
(a loop over bytes):

- **Bandwidth** - read, write and copy over a 256 MB buffer, written with
  GCC's vector types so NEON and SSE2 come from one source (CLAUDE.md, the
  vector unit), on one core and on every core. GB/s.
- **Latency** - a pointer chase in a random order over buffers from 4 KB to
  512 MB, a step at each power of two. Nanoseconds a load at each size: the
  curve shows the first cache, the second, the last and main memory, and
  the result keeps the four plateaus.

### Storage

`diskbench.lua` as it is, on `/Home`: sequential and random, read and
write. Off by default, since it writes a file and wears a stick
(decision 8).

### System

`bench.lua`'s Kernel, Runtime and Graphics groups, unchanged in what they
measure: a system call, a context switch, a round trip to a server, the
collector, 2D blending, text, discs. They are the numbers that say how
Kosmos itself feels on the machine, and they move when Nebula does.

---

## Scores

**A test's score is its number against the reference machine's, times
1000.** The reference is one run of the M700 at the version Benchmark is
built in, with the scores written into the engine as `bench.lua`'s
`REFERENCE` is now. A machine twice as fast as the M700 at a test scores
2000 there.

**A part's score is the geometric mean of its tests, and the overall score
the geometric mean of the parts that ran.** Geometric, for the reason
`bench.lua` already gives: these are ratios, and the arithmetic mean of
"twice as fast here, half as fast there" claims a machine is better when it
is exactly even.

**A run that left a part out has no overall score**; it shows the parts
it has. A total over different tests is not comparable.

---

## How the numbers stay honest

- **One clock for measuring.** Every time is the counter's (`sys.ticks()`
  over `counter_hz` from `/Devices/cpu`, CNTPCT or the TSC), or the GPU's
  own timestamps for GPU time. Scheduler ticks appear nowhere in a result.
  A number written into the file is in seconds, nanoseconds or a rate,
  with its unit in its name, so nothing crosses the boundary naked.
- **Warm up, then measure, three times.** Each test runs once unscored,
  then three times; the median is kept and the spread written beside it. A
  spread over 5% is shown in amber on the result ("varied 8% between
  runs").
- **The window stays out of the way.** During a test the window repaints
  twice a second at most, the lesson `sysbench.lua` learned when its own
  repaints halved the score. A 3D scene's numbers are drawn by the 3D Kit's
  overlay into the frame itself.
- **Game mode for the run.** Benchmark asks for game mode while it runs
  (`scheduler.md` G3, G4): the GAME band and a core of its own for the
  frame thread, as a game gets. The result says whether it was on
  (decision 4).
- **What else was running is written down.** The processes and their
  share of the processor during the run, from `sys.cpuload()`; a run with
  more than 5% taken by something else is flagged.
- **Every core really ran.** Nebula places a new thread on the least busy
  core and has no affinity call. During Every core, `sys.sched_lane` is
  read for each core; a core under 95% busy is named in the result
  ("core 6 was 71% busy").
- **Emulated is said.** Under QEMU the result is marked emulated, from
  the hypervisor bit in CPUID (`cpu_raw`) on x86 and the machine's
  identity on `virt`. CLAUDE.md: QEMU numbers are not performance numbers.
  They are kept, compared with other emulated runs, and shown with a grey
  column in Compare. The same holds for `make fast` under hvf, marked
  *emulated, host cores*.
- **The heat is in the file.** The temperature, the clocks and any
  throttling (`HELD_HOT`, `HELD_POWER`) at the start and through the run,
  from System Monitor's own sampler, so a slow run on a hot day explains
  itself.

---

## The results file

One run, one file, `/Home/benchmarks/<machine>-<yyyy-mm-dd-hhmm>.bench`,
plain lines a person can read, in the same family as Disk Benchmark's
`.bench` files, which this shares a library with:

```
benchmark 1
machine ThinkCentre M700 | i7-6700 4C/8T | 8 GB | HD Graphics 530
gpu anv HD Graphics 530 (Vulkan 1.3)
kosmos 0.12.320 a1b2c3d4 x86_64
emulated no
preset standard 1920x1080 runs 3 seconds 8
gamemode on rendering page-flips scheduler balanced
heat_start_c 41 heat_max_c 78 held none
part graphics score 1000
test graphics/islands fps 61.2 low1_fps 48.0 gpu_ms 14.9 cpu_ms 2.1 spread 0.012
test cpu1/compress mb_s 92.4 spread 0.004 hash ok
...
```

A key and its values a line, the unit in each key's name, so a newer
Benchmark reads an older file and shows a missing key as "not measured".
The file also carries attributes (`kind = "benchmark"`,
`machine`, `score`), so Tracker can list a folder of runs by machine and
score without opening them.

**Carrying it to another machine is copying a file.** A stick, a share,
Transfer, Mail. Nothing about a results file refers to the machine it was
made on except its own lines.

---

## What it is made of

**The application is the thinnest layer there is.** It chooses, starts,
shows and compares. Every measurement is a kit's.

| Piece | Supplied by | New or as it is |
|---|---|---|
| The window: sidebar, header, cards, ⋮, Open panel | the UI kit, `ui.lua`, `panel.lua`, the window manager's menus | as it is |
| Graphs: frame times, the latency curve, the stress loops | the UI kit's `ui.history` and `gc:polyline` | as it is |
| **The engine**: the list of tests, presets, running them in order, warm-up and three runs, scores against the reference | **Benchmark library**, `/Kosmos/Libraries/benchmark.lua` - `bench.lua` grown up and renamed | **new**, from `bench.lua` |
| Results files: write, read, list, compare | **Results library**, `/Kosmos/Libraries/benchresults.lua`, which `diskbench.save` moves into | **new**, from `diskbench.lua` |
| The C loops: memory bandwidth and latency, the timed harness that runs a kit's workload for its seconds and counts it, the answer hashes | **Benchmark Kit**, `/Kosmos/Kits/bench`, C, vector types | **new** |
| Compress, decompress | the compress kit, `deflate.c` and `inflate.c` | as it is |
| Encrypt, hash | the Crypto Kit | as it is |
| Pictures | gfx's JPEG decoder | as it is |
| Ray tracing on the processor | the 3D Kit, `k3d_trace.c` | as it is |
| A worker per core | the Thread Kit, `/Kosmos/Kits/thread` | as it is |
| **3D scenes** | **the 3D Kit on Vulkan**, `k3dvk.elf` (lavapipe) and `k3dvk-anv.elf` (the M700): islands, models, shadows, the overlay | gains a **picture off the screen** for Lua, a **camera path**, and **frame times kept in C** |
| The device and its memory | the Vulkan Kit, `kvk.h`; Mesa's `anv` or `lavapipe` | as it is |
| GPU compute | the Vulkan Kit's compute pipelines; the LLM Kit's `readbw.comp` and `mmv_q4r.comp` | as it is, and one FMA shader **new** |
| GPU time | Vulkan timestamps, `kvk_time_*` | as it is |
| Storage | `diskbench.lua` | as it is |
| System tests | `bench.lua`'s Kernel, Runtime and Graphics groups, moved into the engine | as it is |
| Temperatures, clocks, power, throttling, every core's load | System Monitor's sampler, `sysmon/sample.lua`, over `sys.cpuload()`, `sysinfo` and the GPU driver's `GPU_OP_STATS` | as it is |
| The machine's name and parts | `/Devices/cpu`, SMBIOS through `hal_machine_ident`, This Machine's facts | as it is |
| Game mode for the run | Nebula's GAME band and core of its own, asked through the window manager | as it is |
| The console face | `score`, rewritten on the engine | **changed** |

**Does another application want this?** The Results library: Disk
Benchmark's window when it is built, and anything that keeps runs. The
Benchmark Kit's memory tests: System Monitor's Memory page could show the
latency curve, This Machine the bandwidth. The 3D Kit's picture off the
screen and its camera path: Cafesa3D's renders and the screenshots' tool
in `tools/`. So each is a kit or a library from the start, and Benchmark is
its first user.

**Does something already supply this?** Everything else in the table does,
and the benchmark calls it.

### What travels in a region and what in a message

- **A frame** is a Vulkan image in the GPU's memory, and the one in eight
  that is shown is a swapchain image copied into the window's shared
  surface: a region, as Flight's are. Presenting is a message.
- **Frame times** are kept in a ring inside the 3D Kit, in C, in
  Benchmark's own process. Lua reads the summary once a repaint: no table
  a frame, nothing to collect.
- **The memory tests' buffers** are the process's own pages; nothing
  crosses a process.
- **The workers' counts** come back over the Thread Kit's channel, one
  small table a worker a test, and the end is a pulse.
- **The heat, the clocks and the load** are asked once a second by the
  sampler: a system call and one `GPU_OP_STATS`.
- **The result** is a file, written once.

Nothing streams between processes during a test, so no protocol header is
new.

### C or Lua

- **C**: everything that loops - the workloads, the memory tests, the
  harness that times them (so a Lua call per batch does not sit inside the
  measurement), the 3D Kit's recording, the frame-time ring. Memory loops
  with vector types and a scalar tail held to them by a host test.
- **Lua**: the window, the engine's order and arithmetic, the scores, the
  file. Nothing in Lua runs per frame but the camera's step and a few
  numbers, made with no allocation (Flight's lesson).
- **The kernel is untouched.** No new system call: placement, game mode,
  `sched_lane`, `cpuload` and the timestamps exist.

### The busiest path: a Graphics frame

```
benchmark.lua (Lua)    camera step t += 1/60, scene:draw(picture, view)
   |                     no allocation, about 20 µs
   v
3D Kit (C)             record: terrain chunks, models, shadow map, sky
   |                     0.5-2 ms of processor a frame
   v
Vulkan Kit / Mesa      anv -> intelgpu -> the HD 530's render engine
   |                   or lavapipe -> llvmpipe on every core
   v
the picture, off the screen     GPU time from timestamps
   |
   +-- one frame in eight: copy into the window's surface (~1-2 ms)
                             -> window manager composes
```

**On the M700** the time is the GPU's: about 15 ms a frame on Islands at
1920x1080 is the guess to measure, the processor's share a tenth of that.
**On lavapipe** - QEMU, the Mac Pro until `amdgpu` draws, any machine
without a driver - the GPU test runs on the processor's cores, and the
result says so: it is a processor test then, and its score is kept apart
in Compare by the *software* mark.

The window's own repaint is the other cost, and it is held to twice a
second during a test.

---

## For Diego to decide

1. **The name.** *Benchmark* (recommended): plain, beside Disk Benchmark,
   and it replaces System Benchmark in the System section. Alternatives:
   keep *System Benchmark* and rebuild it; *3D Benchmark*, a GPU-only
   application with System Benchmark kept beside it; *Kosmos Mark*. With
   Benchmark, the `benchmark` program that only starts `spin` goes - the
   stress test does its job.
2. **Replace System Benchmark** (recommended): `bench.lua`'s tests move
   into the new engine, `score` stays as the console face, `sysbench.lua`
   is removed. Or keep both.
3. **The reference machine.** The M700 at 1000 (recommended): a real
   machine Diego has, with a GPU Kosmos drives. Or the Pi 5 when it
   arrives, which would mean every score changes once. QEMU is not
   offered, for the reason CLAUDE.md gives.
4. **Game mode during a run**: on (recommended, as a game gets it, and
   written in the result), or off so the number is the desktop's.
5. **Graphics drawn off the screen for the score**, with one frame in
   eight shown (recommended); or every frame on the screen, which adds the
   copy to the window until G9 and ties the score to the window's size.
6. **GPU compute through Vulkan only** (recommended), so the same test runs
   on `anv`, `lavapipe` and later `radv` and `v3dv`; or the Compute Kit's
   EU programs on Intel as well.
7. **Results as files, carried by hand** (recommended for now). Later, a
   results board on the rented machine that carries the Kosmos IRC network
   (`irc.md`), where a run is sent by choice: a separate decision when it comes.
8. **Storage off by default** (recommended), since it writes to `/Home`
   and a stick wears. And Disk Benchmark's window (`diskbench.html`, never
   built) becomes Benchmark's Storage page (recommended).
9. **When it is built.** Release 1 parks 3D work, and its review asks
   System Benchmark to "either measure every core and the disk, or leave
   the menu". Recommended: **B1 to B4 in Release 1** - the engine, the
   kit, processor, memory, storage and system tests, the window and
   Compare - which is that fix and has no 3D in it; **B5 to B7 after
   Release 1** with the rest of the GPU work. Or all of it after.
10. **The preset seconds.** Standard at 8 seconds a test, three runs and a
    warm-up (recommended, about ten minutes with Graphics); Quick at 2
    seconds and one run.

---

## The build plan

Each step ends with a test that stays (CLAUDE.md, *Everything that gets
finished leaves a permanent test*), and each fits the gate's budget.

- **B1 - the Benchmark Kit.** `user/kits/bench/`: memory bandwidth and
  latency in vector types with their scalar references, and the timed
  harness that runs a C workload for given seconds and counts its units.
  Test: `tools/test_benchkit.c` on the host, natively and through Rosetta,
  holding the vector loops to the scalar ones and the latency chase to a
  known permutation.
- **B2 - the engine and the results.** `benchmark.lua` from `bench.lua`,
  the processor workloads through the kits, one core and every core over
  the Thread Kit, answer hashes, scores against a reference;
  `benchresults.lua` with `diskbench.save` moved into it; `score` on the
  engine. Test: `tools/test_benchresults.lua` on the host (write, read an
  older file, compare); a guest suite `x86-benchmark` running Quick with
  one-second tests under QEMU and checking every row has a number or a
  reason, and that a deliberately wrong hash is reported.
- **B3 - the window.** Overview, choosing, running, the result, as the
  mockup draws them; System Benchmark removed. Test: the display harness
  opens it, runs Quick on System alone, and checks the result's card;
  `make shot`'s gallery gains it.
- **B4 - Compare.** The Compare page, Add Results… through the Open panel,
  the `.bench` file type so Tracker opens one in Benchmark. Test: the
  suite puts three made-up files in `/Home/benchmarks` and checks the
  table's cells and the baseline's bars.
- **B5 - GPU compute.** The three compute tests on the Vulkan Kit. Test:
  on lavapipe in the suite, the FMA shader's answer against the
  processor's, and a bandwidth figure above nought.
- **B6 - Graphics.** The 3D Kit's picture off the screen for Lua, the
  camera path, the frame-time ring; Islands, then Hangar; the overlay.
  Test: a frame of each scene at 320x180 on lavapipe held to a reference
  picture, as Flight's suite holds its frames, and the same frame twice
  giving the same pixels.
- **B7 - the stress test.** Loops, the sampler's heat and clocks, the
  stability figure, Whole machine with the processor and memory loaded.
  Test: a two-loop run in the suite, its file read back with two loops and
  a stability figure.
- **B8 - measured.** The M700, the T14 and the Mac Pro run Standard; the
  M700's run becomes the reference; the numbers go into `testing.md` and
  the logbook.
