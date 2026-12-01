# Built, and the wishlist

**How this file is kept, Diego's instruction of 16 September: "every task
done should be marked as done in our roadmap", and "a roadmap should always
be visible to us".**

So every item carries its state in its first words - **DONE**, **IN
PROGRESS**, **BLOCKED** (and on whom), or **NEXT** - rather than leaving a
reader to infer it from a paragraph. An item that finishes is marked the day
it finishes, in the same session, beside the version that carried it. The
point is that a glance answers "where are we" without reading the prose, and
that nothing sits quietly finished-but-unmarked, which is how a roadmap
stops being trusted.


**There are no milestones any more.** There were thirteen of them, numbered,
each with a definition of done, and the rule was that one did not start
until the previous one met its criterion. That was the right shape for a
kernel that did not boot yet. It stopped being the right shape somewhere
around the point where the order was last revised by hand, and the numbers
went on being quoted long after they had stopped describing anything: the
README said "M6, graphics" while the machine had a journalled filesystem, a
TCP/IP stack and a web browser in it.

A number that no longer means anything is worse than no number, because it
is read as though it does. So this is two lists: what exists, and what is
wanted. Nothing here is scheduled, and the order things get built in is
decided by what is interesting and what unblocks the most.

---

## What is built

**The kernel — Nebula.** Threads, address spaces, IPC and capabilities, and
nothing else. No allocator anywhere in it. 39-bit virtual addresses through
three levels of long-descriptor tables, exceptions and a vector table,
a timer, the GIC. Strict priority bands with immediate preemption, and lazy
FP save — a thread that never touches a floating-point register never pays
for one, which is every kernel thread by construction.

**Lua at EL0.** One `lua_State` per process, upstream Lua unmodified, a
freestanding libc under it, and a serialiser for messages.

**Namespaces**, per process, with no global names. What you were not handed,
you cannot name — a program without `/dev` does not get permission denied,
the path does not exist for it.

**Servers**, each a process behind its own address space: the program store,
the library store, the application registry, devices, a RAM filesystem, the
console, audio, the network, and the disk filesystem.

**A filesystem of its own**, with a journal — checked against power loss by
killing the machine at an exact instant rather than hoping. Attributes on
files, and live queries over them.

**Graphics.** A framebuffer, surfaces with C pixel loops, outline fonts
rasterised on demand from TrueType, UTF-8 throughout, and a compositor.
Windows are drawing commands by default and a shared double-buffered
surface when an application asks — which is what lets one draw a page at
twenty-eight pixels and a paragraph at sixteen.

**A desktop.** A window manager with menus, resizing, scrollbars and
stacking; a widget kit; themes; the Deskbar; Tracker; a terminal; and
replicants — a view published by one process and adopted by another.

**A clipboard**, held by the window manager because it is the one process
every application already talks to. Drag to select, `Control-C` to copy,
`Control-V` to paste. These were behind the `Control-W` prefix until Super
arrived and gave the window manager a modifier of its own; Control-C used to
end the desktop, which meant copying closed it.

**Networking.** virtio-net, ARP, IP, ICMP, UDP and TCP with shared rings, an
HTTP server, a telnet client. It reaches the real internet through QEMU's
NAT.

**A resolver**, so an address can be a name. A query, a reply, names written
with a length in front of each label, and the compression pointers a real
server answers with. `host example.com` at a prompt, and the browser's
address bar. UDP exists only as far as this needs it — no sockets, because
nothing else has asked for any.

**Audio.** virtio-snd and Intel HDA - heard through the ThinkPad's own
speaker since 0.10.70 - a mixer, WAV and MP3. An MP3's length and bitrate come
from its Xing header when the encoder wrote one, and what plays is the
decoder's output sample for sample: Basket Case, recorded out of QEMU, matched
the Mac's decode in 99.996% of its frames and was one step off in the rest
(`testing.md` §18.77).

**Applications.** A PDF reader, a paint program, a text editor, a photo
viewer, a calculator, a music player, a file manager, a process list, a
system monitor — forty-one of them.

**Software 3D**, through TinyGL, and Doom.

**A Super Nintendo**, from LakeSnes, with its ROMs on the drive and its sound
paced by the device.

**A web browser.** hubbub, libdom and libcss running at EL0: HTML parsed
into a DOM, the CSS cascade run with a user-agent stylesheet, text laid out
into boxes that survive the paint, and links you can click.

**Tooling.** `make test`, `make screenshot`, `make bench`, `make stress`,
`make browser`, `make release`, and one command that downloads the newest
image and runs it.

---

## The wishlist

Not in order, and nothing here is promised. Roughly by how much each one
unblocks.

### Being built now

**Mail and the office applications, less basic - AGREED on 17 November
2026, Write first.** Diego: "i want to work on the email and office
productivity tools as they are too basic now", worked as a lane beside
JetSki's (CLAUDE.md, *A lane beside the session*). Designed in
`docs/office.md`, `mail.md` (*The next Mail*, N1-N5), `write.md` (*The
next Write*, R1-R5), `sheets.md` and `present.md`, drawn in `mail.html`,
`write.html` and `office-architecture.png`; Diego, the same day: "yes to
all, start with write". So every recommendation in those documents'
questions is decided as recommended, and the order is:
- **O1** - the moves out of Write (`textedit`, `inspector`, `pagedesk`,
  `pk.toolbar`, `chart.lua`), Write's suites unchanged as the proof.
  **Built in 0.11.463** (`testing.md` 18.863). Its second half - the
  chart's plan out of `pageset.lua` and `docxwrite.lua` into `chart.lua`,
  `pk.toolbar` into `pixelkit.lua` - and `pageset` setting only the pages
  a key changed (1.5 ms a key in 100 pages, nearly all of it there) come
  with R1.
- **Write R1** with **O2** (find and replace), **O3** (the Spelling Kit,
  our own over Hunspell's dictionaries expanded at build time; US English
  and one Spanish) and **O4** (kept copies every 30 s, previews,
  templates as documents in a folder): word count, the editing keys,
  recent documents.
  **Built in 0.11.465** (`testing.md` 18.865): O2's find and replace, R1's
  word count, keys by word, double and triple presses and recent
  documents, and O4's kept copies and their recovery. Still to do of
  them: O3 (spelling), previews, templates, dragging a selection, a copy
  kept on switching away, plain Control-I (the board sends it as Tab;
  CSI u in `hal/`), and the pages set only where a key changed them.
- Write R2 (styles, links, headers and footers), R3 (DOCX, text and
  Markdown opened, with O7's XML Kit; ODT later), R4 (outline, contents,
  footnotes, sections).
- Mail N1-N5 after `mailweb.md` W5 has the window: conversations on by
  default, rules in `maild`, the server's Junk folder, Undo Send 10 s, a
  Settings window of Mail's own; its styled composer on Write's
  `textedit` with `richhtml` (O5), contacts as files in `/Home/People`
  (O6).
- Sheets and Present after, on the same kits.


**The dock suite reads the dock's place from a log line that does not
always come** (found 18 November 2026, `testing.md` 18.907): `x86-dock`
samples the pill and the Kosmos button where `wm: the dock at` last put
the dock, and a dock pinned and unpinned again ended 852 wide on the
screen while the last line said 798. Either the window manager says every
move and resize of a strip, or the suite asks the Deskbar (`cells`) for
where it is. Until then a phase that changes the pins runs where the next
phase says the place afresh.

**Cafesa3D's plane, saved and opened again, differs by the same 165,592
pixels every time it fails** (found 19 November 2026, `testing.md` 18.931,
and before it 18.921 and 18.925). It has failed only under the gate's load
after a change to the libc's headers, and it passes alone. A difference
that is exactly the same three times is not noise: something on the save
or open path loses a race in one particular way. The suite should first
say what differs (where, and whether the whole model, the camera or the
materials), and then the race should be fixed rather than waited out.

**Core and apps, each suite run for what it stands on, worked out rather
than written - AGREED on 23 November 2026, next after U10c.** Diego: "The
Tests for all kosmos is becoming too big with all the new apps and
services", "I expect we can have a suite of os-core tests that test the
servers drivers kits kernel and else", "And one for apps and other higher
level parts", and "yes, add it to the roadmap and build it after U10c".
The selection below exists, but 184 of 236 suites declare nothing and so
stand on the whole tree: a change to `audio.c` ran all 119 x86 ones,
about 9.5 minutes, where ten were about sound. The order:
- **T1, dependencies derived**: for C, the `.d` files the build already
  writes (`-MMD`) say which sources and headers each image is made of;
  for Lua, an application's `use(...)` lines, followed through. A suite
  stands on what its images and programs are made of. The kernel, `arch/`,
  `hal/`, init, the runtime and the shared kit pieces (`ui.lua`, the window
  manager, `gfx`, the console) still run everything; an application's file
  that no suite tests runs the smoke tier alone, and the gate says that
  nothing tests it.
- **T2, core and app**: each suite tagged as one or the other - kernel,
  `arch/`, `hal/`, servers, drivers, kits, runtime, init, the window
  manager and the UI kit are core.
- **T3, a smoke tier**: one boot, about two minutes, run on every change -
  the desktop up, a window drawn, sound, disk and the network answering -
  the net under a dependency missed.
- **T4, `make test` says why** each suite ran, the file that reached it.
- `make prepush` stays every suite (decided 23 November). A suite past
  five minutes is split, as `x86-usb-2` was into `x86-usb-3`.
**T1-T4 built in 0.12.90** (`testing.md` 18.1011): `audio.c` runs 33
suites rather than 119, `mixer.lua` 6, a bump 5, the documents none; the
smoke tier is five existing suites for now. **Left from it**: a smoke suite
of its own, one boot, if the five prove slow or thin; the ported
libraries' suites still stand on all of `user/include` through `RUNTIME`,
so a protocol header runs them - their headers derived as the rest are; and
a suite for each of the 68 application files nothing tests.

**A gate that runs what a change reaches - AGREED and BUILT on 14 November
2026.** Diego, after a 20-minute gate for W5f: "why do we run the entire
gate and rebuild all every time? cant we just be smart on what needs to be
rebuilt and just run the gates that are specific? we cant spend these
hoours running tests all the time for every compile". Three parts, all
built (`testing.md` 18.801):
- *A kit named by its image*: `formattest.elf` names its kit
  (`kosmos_project_name`, as a C Kit project does) rather than a row in
  `sys_user.c`, a file every image is built from. The other test kits
  (`sqltest`, `xmltest`, `ssltest`, `curltest`, `skiatest`,
  `webcoretest` and the rest) still have rows, and move the next time
  `sys_user.c` changes for another reason.
- *A W5 library configured again only when its own options change*: the
  stamp is the library's options and the function that builds it, not the
  whole of `w5_build.py` (74 s to 2 s).
- *Suites chosen by what changed*: every suite runs only when what it
  stands on changed since its last pass - documents nothing, a test kit
  its own suites, anything else everything. `make test ALL=1` and `make
  prepush` run them all.
- *Still to do*: applications claiming their own paths (a change to the
  browser running the browser's suites and the display harness, not the
  kernel's) - which needs each display phase to say which applications it
  opens before it is safe.

**The Mac Pro 2013, a third machine** - Diego, 10 November 2026: "i also
want to build a stick so i can boot into the mac pro 2013 which i have here
with me". A development stick from `main`, the layout both the T14 and the
M700 boot (`make MEGA=1 x86-usb-image`, `/Home` in a partition of its own),
booted under OVMF first and started on the Mac with Option held at the
chime. Nothing has run on it yet, so the first boot is the experiment
`docs/boot.md`'s table records, photograph first (`log loader`). What
differs from the two PCs, read before it boots: a Xeon E5 v2 (Ivy Bridge)
with AVX and no AVX2 - nothing is built for AVX2 except the LLM's loops,
chosen by CPUID; USB 3 from a Fresco Logic FL1100 rather than Intel's
controller, which the stick's `/Home` and the keyboard both go through;
two AMD FirePro cards, so the screen is the firmware's GOP and nothing
more; Broadcom BCM57762 Ethernet, which has no driver, so no netboot and
no Telnet there yet; no serial port at all (`hal.md`'s old reason for
ruling it out, which the loader's log and the screen console now answer).

**The Mac Pro's AMD GPUs, driven** - Diego, 20 November 2026: "i want you
to work on gettiing our amd gpu for mac pro driven by a driver as we did
with the intel gpu". `docs/amdgpu.md`. Steps 1 (find and identify), 2 (the
display read back, a flip on demand) and 3a (the DMA engines' first work)
built in 0.12.29, unverified until the Mac Pro boots; then A1 interrupts,
A2 a GART, A3 the compositor on the DMA engine, A4 the graphics ring and
its microcode, A5 compute and the second card for Xavier, A6 Vulkan by
radv.
**And full 3D and Vulkan on them, AGREED the same evening** (Diego: "For
the AMD gpu driver we need full 3d and vulkan hardware support"): the
Intel road of `gpu3d.md` taken on AMD - interrupts and fences, the VM per
program (the MC's contexts 1 to 15), the graphics ring with its microcode,
PM4 submission, then Mesa's `radv` over a Kosmos winsys of its own beside
`anv_kosmos`, ACO as its compiler, so the 3D Kit, Flight and Zink's GL run
on the FirePros. Planned in `amdgpu.md`, *3D and Vulkan*, before it is
built. **The Mac Pro's Ethernet (`tg3`) goes with it**, because every step
proved on the card is otherwise a stick written and booted; with the
network it is Telnet and the remote loop, as the M700's GPU had.

**Broadcom Ethernet, for the Mac Pro and the iMac** - Diego, 14 November
2026: "We should do the ethernet driver then for the Mac Pro and iMac",
**after the browser**. The Mac Pro 2013's BCM57762 and the iMac 2019's
Broadcom gigabit controller (believed a BCM57766, of the same 57765 family -
read off the machine when it first boots) are both what Linux drives with
`tg3`, so one driver serves both, as `e1000.c` serves the M700 and the
ThinkPad. It gives both Macs the network: Telnet, the remote loop, the
browser on the wire. `docs/drivers.md` *Broadcom Ethernet* has the plan:
`user/drivers/net/tg3.c` at EL0 with its rings and registers held in a
`tg3_decode.c` the host tests, as `e1000_decode.c` is, written from Linux's
`tg3.c` and Broadcom's programmer's reference. QEMU has no model of the
chip, so the decode is proved on the Mac and the driver on the Mac Pro, with
a photograph of the screen as the log. Whether the 57766 needs the patch
firmware Linux loads for it (`tigon/tg357766.bin`) is read before it is
written.

**About this machine, again** - Diego, 10 October 2026: the "About this
machine" app "is very raw", "we need a way to show all devices connected to
this machine, with as much info as possible for every device in a visual and
technical way", and the question, with macOS's About as the picture: "does
it makes sense to throw the app and just create a new 'About this machine'
in preferences like macos? with a 'system info' button that shows all the
raw info ... with the possibility to save all that text into a
system-info.txt file to send for inspection or debugging?" To be designed
as an app is (feature set, mockup, architecture, diagram) and agreed before
code; the answer to his question goes with the design.

**Designed and agreed on 18 October 2026** ("lets redesign the about this
machine app to show all hardware components detected, driven and not
driven", then "Great it looks good now! Do it"): `docs/machine.md`,
`machine.html`, `machine-architecture.png` - every device as a card drawn
as what it is, By kind and By connection, a pill for driven or not. Steps
M1 the USB driver's list (done in 0.11.276, `lsusb`), M2 `devices.lua`, M3
the window, M4 the Deskbar's devices indicator (5q).

**The Compute Kit, GPU Fractal, and Cafesa3D on the GPU** - Diego, 18
October 2026: "build the compute kit so lua can run its own kernels and
also i want a lua example program that visually shows the use of gpu
compute", "I WANT CAFESA3e to use gpu compute for its rendering engine if
possible beyond the cpu raytracing option", and "cafesa 3d should show the
increased rendering speed from cpu to gpu right?". Designed first:
`docs/compute.md`, `compute.html`, `compute-architecture.png` - a Lua
assembler (`eu.lua`), the kit (`/Kosmos/Kits/compute`), two driver verbs
with every kernel checked before it runs, GPU Fractal (the Mandelbrot set,
GPU against the processor, the times side by side), then Cafesa3D's
renderer on the GPU beside its processor's with both times shown. Steps C1
to C6 there. **Diego's decisions, the same day**: kernels as assembly,
assembled on Kosmos by `eu.lua` (D1 A), and every kernel checked before it
runs (D2 A). **C1 done** (0.11.288, 18.687): `eu.lua`. **C2 built**
(18.688): the driver's kernel, run and forget verbs, the check, `gpu
kernel`; its run on the M700 waits for the machine. **C3 built**
(18.689): `/Kosmos/Kits/compute`, buffers, pictures, runs, tickets and the
GPU's own time. **C4 built** (18.690): GPU Fractal, `wm fractal`. The
M700 runs `gpu kernel` and GPU Fractal next; then C5, Cafesa3D's design.
**C6 drawn and agreed** (`compute-lesson.html`, Diego: "go ahead with the
recommended choices for the lesson"): lesson 15, "A program for the GPU",
the last of Part four - a moving pattern from a kernel with no loop, four
diagrams of the two paradigms and a table. **Written** (18.691): the
page, the diagrams and the `15-GPU` project, its picture taken on the M700
(18.697). **On the M700** (18.697): `gpu kernel` held, 13 µs; GPU Fractal
five times the processor, 588 of 480,000 pixels apart; the pattern 1.29 ms
a frame. **To do**: the lesson's pattern shows the one picture while the
GPU writes the next, a faint tear - two pictures in turn. **C5 designed** (18 October): `cafesa3d-gpu.md`,
`cafesa3d-gpu.html`, `cafesa3d-gpu-architecture.png` - the tracer in a kernel
language of Kosmos's own compiled on Kosmos, an emulator of the execution
units for the tests, the scene packed by the 3D Kit, Preview first; steps R1
to R7. **Agreed** the same evening - the four recommended ("go ahead with the recommended choices for C5"). Building from R1.
**R1 to R5 built** (18.692-18.696). **R6 built** (18.699): Cafesa3D's
Renderer choice, Processor or GPU, for the Rendered view and F12; the
Render window's two times and its comparison of the pictures; the choice in
the scene's file. **On the M700** (18.700): black at first, because of
three faults the emulator could not show - single program flow, a `break`
aimed past its `while`, a GT at 100 MHz - all fixed. Then the picture is
held to the processor's (230,398 of 230,400 within 2 levels), and **the
processor is 10.8 times as fast**: a trace is 131 ms a pass, about 120,000
instructions per SIMD8 thread. **R6b, the GPU's tracer made fast**:
- kc writes 41% fewer instructions (18.701-18.702), and the paint is run
  a few times a second.
- On the M700 that changed nothing (18.704). The cost is many threads
  reading one line through the data port, served one at a time.
- **Done** (18.705): the scene read through the sampler, as kc's
  `table`s, and several passes a run. The still life on the M700 is
  **0.91 s on the GPU against 1.11 s on the processor**, the picture
  held. The GPU works 9.6 ms a pass and the wall still shows 16.5, so
  what is left is the wait between runs.
- **R7, Final and textures** (Diego, 19 October: "Go with r7"). The
  textures are the six procedural patterns (checker, brick, shingles,
  noise, wood, marble) and their bump; there are no image textures.
  - **R7a, Final on the GPU.** The GPU gets random numbers of its own;
    kc gets the arc functions the glossy lobe needs; then every lobe the
    processor's Final has - glass by Fresnel, rough metal, the clear coat,
    the matte bounce, the lamps sampled, the indirect clamp, Russian
    roulette. Held to the processor in the emulator statistically (blocks
    of pixels alike), and the Render window's Final comparison says
    "within the noise".
  - **R7b, textures.** The pattern's parameters in the GPU's scene;
    `k3d_pattern` and the noise in kc; the bump. Textured Preview is held
    to the processor pixel for pixel.
  - **Done**: R7a in 0.11.307 (18.706) and R7b (18.707). The still life
    in Final: GPU 2.02 s, processor 2.05 s, held within the noise. The
    House, textured: held in both, but the processor is 1.6 times as fast
    in Preview and 4 in Final.
  - **R8, the wavefront** (Diego, 19 October: "go with the wavefront
    shadow ray batching to explore the best way to use the gpu in
    rendering"). Its steps are in `cafesa3d-gpu.md`:
    - W1, the baseline: lanes busy 51% in Preview, 37% in Final (18.708);
    - W2, the driver's run lists;
    - W3, path and shadow kernels a bounce;
    - W4, held to the processor;
    - W5, measured on the M700, then compaction or sorting if lanes are
      still idle.
    - **The wavefront beside the others**, not instead (Diego, 19 October:
      "are we adding this renderer to cafesa beside the raytracing one
      right?", "so we can choose any render engine"): the Renderer row is
      Processor, GPU and GPU wavefront, saved with the scene, and the
      Render window shows the time of each that has drawn the same render,
      held to the processor's picture. The wavefront is Final's; in
      Preview it draws with the GPU's one kernel, and says so.
    - **Done, and decided** (18.709-18.710): the lists of runs work and
      stay. The wavefront held its picture but was slower in every scene:
      the still life 5.5 s against the one kernel's 2.0, the House 8.8 s
      against the processor's 2.2. Diego, 19 October, on the results: "i
      think there is no real use for the gpu in rendering in cafesa
      right?" - then "go with your suggestion": the GPU stays a choice
      beside the processor, the processor the default, and the wavefront
      is taken out. On this machine the HD 530 has no hardware for ray
      tracing and the processor is strong; the GPU's place is work that
      is the same at every pixel.
  - **Found along the way**: the gate ran 10:16 on 19 October, past its
    ten minutes, with `x86-cafesa3d-2` at 335 s; that suite is to be split
    or shortened before the gate grows again.
**Found along the way**:
- F12 with the Render window open left it behind Cafesa3D's own. **Done**
  (18.703): F12 asks the window manager to `raise` it, which it already
  could.
- The GPU's job counts only the rays from the eye, so its "rays a second"
  reads low beside the processor's.
**And the lesson, C6** (Diego, the same
day): what a compute kernel is and how it differs from a processor's
program, the two taught as complementary - "they are completely
complementary so its good to teach that".

**Memory slots in This Machine** - Diego, 18 October 2026: "can we tell in
the this machine app if the memory slots are all occupied ? because it can
let the user know if there is room for more memory". The firmware's SMBIOS
tables say it: type 16, the memory array, how many slots and the most it
takes; type 17, a record per slot, empty ones with a size of 0, filled ones
with the module's size, type and speed. The kernel already reads SMBIOS
for the machine's name; this is two more record types through the same
door, and the memory card says "2 of 4 slots used · 8 GB of 64 GB ·
DDR4-2133". The SMBus controller (00:1f.4, no driver today) reaches each
module's own SPD chip for its maker and exact timings - a later step, if
SMBIOS's words are not enough.

**Magnet: windows snapped to halves, quarters and the whole screen** -
Diego, 10 October 2026, after Magnet for the Mac (magnet.crowdcafe.com):
"dragging a window to the right of the screen will show that it can be
docked and occupy that half of the screen", "dragging a window to the top of
the monitor will allow you to maximise it", "is called 'magnet' and i like
that as a feature and a preferences pane to configure it", "it can be turned
on and off, etc", and "should be used with shortcuts from the keyboard as
well", "dock a window to the right can be used with a key combination like
super+right arrow". So: a window dragged to an edge or corner shows where it
would land - a half, a quarter, a third, the whole room - and is put there
when let go; Super with the arrows (and more) does the same from the
keyboard; a Magnet page in Preferences turns it on and off and sets what the
edges and keys do. The window manager's, since placing windows is. Mockup
first, as always, before any code.
**The mockup, `docs/magnet.html`, agreed as drawn, 10 October** ("All mockups
are perfect"): halves from the left and right edges, the whole room from the
top, quarters from the corners; Super with the arrows for halves, the whole
room and back, Super+Alt with the arrows for quarters, thirds by number; a gap
of 6 points; the Magnet page in Preferences.
**By dragging, built 0.11.196** (`testing.md` 18.590, `ui.md` 16.31): a
window dragged by its header or by Super to the left or right edge shows a
lit outline of that half and takes it when let go; the top edge, the whole
room; a corner - a square of 48 points either side of the screen's corner -
a quarter; a gap of 6 round each; dragged away again, its size back, held
where it was held. Kept in `/Home/Preferences/magnet`, changed live by
`handlers.magnet`. **The keys, built 0.11.202** (`testing.md` 18.596,
`ui.md` 16.31): Super with the arrows, Super+Alt with the arrows for
quarters, Super+Shift+↑ and ↓ for the top and bottom halves, Super+Alt with
1 to 5 for thirds - Super with a number is the browser's tabs - and Super+C
the middle; the encoding first, as Diego agreed on 13 October ("Yes on the
super + arrow proposal"): xterm's, Super and Alt in an arrow's modifier
number (`ESC [ 1 ; 9 C`) and a character with Super as
`ESC [ 27 ; 9 ; code ~`, on both boards. **The Magnet page, built 0.11.197**
(`testing.md` 18.591): on, by dragging, the outline, back to size and the
gap, each told to the window manager as it changes; its Keys group came
with the keys.

**SATA (AHCI), and `/Home` on the M700's own drive** - Diego, 12 October
2026, after his preferences came back from a stick and he asked "when do we
plan to have nvme access so we can have local storage?", then "the m700 has
a nvme and has windows installed on it", and on what was found, "yes add it
to the roadmap and queue after magnet". What the M700's bus shows (`sys.bus`,
that evening): an Intel SATA controller in AHCI mode at 00:17.0 (8086:a102,
class 01.06.01) with nothing driving it, no NVMe controller, and no PCIe
root port for one to sit behind - so its Windows drive is SATA, M.2 or 2.5
inch, which Windows shows as a disk either way (to confirm from its model).
`hal/pc/nvme.c` is no help there. So: **an AHCI driver**, a process as
xHCI's is - one port's command list and received-FIS area in memory, read
and write by block, handed to the system as `/Devices/blocks` already serves
a stick - and `diskfs` on it unchanged; then **`/Home` in a partition of its
own on that drive**, made in space Diego frees by shrinking Windows in Disk
Management. Never a format of what is there: a disk is formatted only when
its first block is all zeros, and Windows' partition table is not. Tested
under QEMU first (`-device ahci` with a drive holding a GPT and a Windows-like
partition, untouched after), then on the M700. The real answer to
preferences that need a stick to survive; Kosmos Cloud stays an idea for
sharing them between machines.
**A1, the driver finds and reads, built 0.11.198** (`testing.md` 18.592,
`drivers.md`): `HAL_DEV_AHCI` from the ABAR, `user/drivers/storage/ahci.c`
started by init at every boot - the controller in AHCI mode, its disks
brought up, IDENTIFY, and the first sectors read for a GPT, all said and
nothing written. **Next**: A2, serving the blocks - on the controller's
interrupt, through `blockproto.h` on endpoints of its own, which diskfs and
drives learn to ask beside xHCI's; A3, `/Home` in a partition of its own on
that disk, by its GUID as a stick's is (`opt/kosmos/home`), on space Diego
frees in Windows - never formatting what is there; then the M700.
**Asked again on 15 November 2026**, when JetSki's speed was found to be
the stick (66.8 s of a 75 s load writing): "cant we just use part of the
nvme drive for local storage instead of the usb drive?" - the M700's drive
is SATA, so this is A2 and A3, next after grouped commits in diskfs. Then
"do the sata driver first, i want local storage". **A2 built, 0.11.438**
(`testing.md` 18.835, `drivers.md`): `/Devices/disks`, read only, the
disk in the Drives window. **Next: A3**, `/Home` on it. That needs:
- a write endpoint for the disk server alone;
- `diskfs` finding its partition by GUID on either block server;
- a partition Diego makes in space he frees in Windows.

**Decided, 15 November 2026: Windows makes the partition.** Asked how,
Diego chose the first of three:
1. Windows makes it: in Disk Management, in space freed by shrinking
   Windows, with "Do not format this volume". Windows edits its own
   partition table, and Kosmos never writes it.
2. Kosmos writes the new GPT entry itself.
3. Kosmos takes the whole drive.

Kosmos finds the partition by its unique GUID on the boot line, as a
stick's `/Home` is found (`opt/kosmos/home`). It formats the partition
only when a person types `mkfs` naming it, since a partition Windows
made holds whatever bytes were there before, not the zeros that let a
blank disk format itself.
**A3 built, 0.11.438** (`testing.md` 18.836, `drivers.md`): the SATA
driver has a write endpoint, given only to the three disk servers, and it
writes nothing outside a range one of them has guarded. diskfs looks for
its partition on the sticks and then the SATA disks. A partition named by
its GUID is taken whatever its type, so Windows' *basic data* type is
fine. On a SATA disk it is never formatted until `mkfs --yes`, even when
its first block is zeros. **Next**: the M700. Diego shrinks Windows,
makes the partition, and its GUID goes on the boot line.

**A VNC client: the Mac's screen in a Kosmos window** - Diego, 12 October
2026: "is there any way we can create a quick vnc client for kosmos so i can
access my mac over vnc from kosmos?", then "yes add the vnc client to the
queue after sata". The other side of what `vncd` already speaks: a window
showing a VNC server's screen, with this machine's keys and pointer sent
back. First, signing in with the VNC password macOS Screen Sharing offers
("VNC viewers may control screen with password") - RFB's VNC authentication,
which wants DES in the Crypto Kit, held to its vectors; Apple's sign-in with
the Mac's account (Diffie-Hellman, then AES) later. The picture by changed
rectangles in ZRLE (zlib, which the compression kit has) as well as raw -
the Mac's 3440x1440 is 20 MB a frame raw - decoded in C straight into the
window's surface, never through Lua. **One RFB kit for both sides**: the
pixel formats, encodings and messages that `vncd` holds today move into a
kit the client uses too, rather than a second copy of the protocol. Designed
before it is built - feature set, mockup, architecture, diagram. **Designed
on 13 October, for Diego to agree**: *Remote Screen* - Diego, 14 October:
"I don't love the name, let's call it Remote Screen" (it was *Screens*) -
`docs/screens.md` (what it does, what it is made of, its busiest path, the
steps), `docs/screens.html`, `docs/screens-architecture.png`. DES is in the
Crypto Kit already (`crypto.des`, `vncd`'s sign-in); what is new is
`rfb.lua` from `vncd`'s own code, `conn:read_into`, `zstream:inflate`,
`surface:zrle_decode` and `surface:unpack`, and a `keyring-screens` door.
**Agreed 14 October** - Diego, shown the mockup, diagram and document again:
"This is good".

**Maps: a satellite view, and directions** - Diego, 10 October 2026: "Maps
need a switch to satellite view", "As most maps", "And directions". A
switch between the drawn map and photographs from above - imagery tiles,
raster, from a source that allows it, cached as the vector tiles are, with
the names drawn over - and directions from one place to another: a route
on the roads (the network's data, or a routing service), drawn on the map
with its turns listed beside it. Each designed before it is built, as Maps
was (`docs/maps.md`); directions was already in Maps' ideas, after M6e.

**AirPlay: the screen to a television** - Diego, 10 October 2026: "Is it
possible to add AirPlay screen sharing to kosmos so it can stream the screen
to an AirPlay compatible receiver? Like a lg tv?" A question; nothing
decided. What is known: `mdnsd` already sees AirPlay receivers on Diego's
network (`_airplay._tcp`, N11c). **Sound** to an AirPlay 2 receiver is
documented by others' open work (pyatv, shairport-sync's reverse): the
pairing - SRP and Ed25519, a PIN shown on the television - and an
encrypted RTP stream, all of which the Crypto Kit's primitives cover.
**Mirroring the screen** is the hard part: Apple's sender side of screen
mirroring runs through FairPlay, which is not public, and no open sender
mirrors to a television's AirPlay 2 receiver that I know of - so it may not
be reachable at all. **The screen to an LG television another way** is: its
DLNA/UPnP player plays a live H.264 stream over HTTP, and the Record Kit
already encodes H.264 - a "cast the screen" that finds the television by
UPnP's discovery (datagrams, N11a) and serves it the desktop as a stream.
To be looked into and written up before anything is built.

**Astra in Mac OS 9.2's manner - an idea, being felt out** - Diego, 5 November
2026: "i want to see how kosmos would look with a mac os 9.2 user
interface", "i love UIs of that era but with modern capabilities like multi
processing, memory protection etc", "lets build kosmos UI replicating macos
9.2 as much as possible", and "i dont want to code it yet, but mock up the
UI in html usable and playable to get a feel before coding it". **Drawn the
same day: `docs/pewter.html`**, playable - the menu bar with a Kosmos menu
and an Application menu, pinstriped windows with close, zoom and collapse
boxes, a spatial Tracker with list views and triangles, the Control Strip,
Balloon Help, Appearance's accent and desktop, and the start-up with every
server marching along the bottom - and in it what Mac OS 9 never had:
Fragile crashing or hanging alone, four processors in About This Kosmos,
nothing stopping while a menu is down, a copy that does not hold the desk,
Get Info with no memory partition. "Pewter" is a working name, not a
decision. **Decided the same day: a desktop of its own, with the menu
bar** - "a desktop of its own, with the menu bar" - not a look beside the
others: Appearance chooses it or the Deskbar desktop, and one window
manager draws both, placing each application's menus in its window or in
the bar (`ui.md` 16.32). **Tracker spatial there, and the Control Strip beside the indicators**,
the same day: "Spatial Tracker yes, Control Strip beside the indicators"
(`ui.md` 16.32). **Reimagined beside it, the same evening** - "draw the
reimagined mockup with the 1999 / 2026 switch": the mockup's own switch in
the menu bar flips one desktop between 9.2 as it was and 2026 - Platinum
drawn for today's screens, dark Platinum, search in the Kosmos menu, the
indicators and modes in the menu bar, Quick Look, windows snapped to half
the screen, a live Downloads folder, Network Places for the Chooser - with
spring-loaded folders, pop-up windows, zoom rectangles and a Servers panel
for Extensions Manager in both. **All of 2026 stays, and the name is
Pewter** - Diego, 5 November: "Keep all the 2026 changes, and keep the
name Pewter", and "lets keep evolving the 2026 design with more and useful
features for a new os". Drawn that day, for him to keep or drop:
notifications (banners, the day's list under the clock, held by Focus and
Rest), F3 for every window at once, Help's search over every menu item,
Undo in Tracker, labels, a screenshot key, and the microphone asked for
with an indicator while it is used. He does not want it coded yet.

**Pewter to be built, as a second desktop chosen at start** - Diego, 7
November 2026: "this is really good", "lets add this new desktop ui as an
option for kosmos. so now we have the astra desktop and i want to have
this new added called Pewter", "upon launching i can select one of the two
desktops to work in", and "in the future i would also like to add a 3rd
one to try new ideas for desktop UI". So a desktop becomes a thing Kosmos
has several of, chosen before it starts, and the third is planned for
from the first. Proposed the same day, for him to agree: one window
manager for all of them, and a desktop as a file naming its shell
programs, its chrome and where menus go - not a second `wm.lua`. Then
"every boot, real apps in pewter chrome, go ahead": the chooser at every
boot with the last one chosen, and Kosmos's own applications in Pewter's
title bar with their menus at the top. Designed the same day:
`docs/pewter.md` (features, architecture, steps P1-P6),
`docs/pewter-architecture.png` and the chooser, `docs/desktops.html`. P1,
desktops as files and the chooser, is first. **And a loader after the
choice** - Diego, the same day: "can we add a loader that shows what
component and app is being loaded when selecting the desktop": the
chooser stays over the screen and lists the desktop's pieces and the
Startup page's applications as each starts, with its state and time; one
that fails or is slow does not hold the desktop. Part of P1.

**P1 built, 8 November 2026.** `/Kosmos/Desktops` holds `Astra.desktop`
and `Pewter.desktop` (which starts Astra's shell until P2-P6 give it its
own); `desktops.lua` reads them over `theme.lines`; a bare `wm` - every
boot - starts `chooser.lua`, full screen; the window manager's
`handlers.desktop` starts the chosen shell and then the Startup page's
items, which moved there from the Deskbar with `maild` and `autod`; the
loader is the chooser kept over the screen and posted a `loading` row as
each piece starts and arrives; **Switch Desktop...** in the Deskbar's menu
closes every window and shows the chooser again; the choice is kept in
the `desktop` setting. Held by `x86-desktops` (`tools/run_desktops.py`).

**The chooser at boot taken away; the desktop chosen in Preferences -
agreed 8 November 2026, to build.** Diego, the same evening: "from now on
lets default to astra desktop always and have a switched on the
preferences panel to switch to another desktop", "so we remove the
selector upon boot, just a preferences option now to change desktops". So
a bare `wm` starts the desktop the `desktop` setting names - Astra when it
names none - with no chooser over the screen; Preferences gets a Desktop
choice listing `/Kosmos/Desktops`, and choosing one switches to it as
**Switch Desktop...** does now, and keeps it for the next boot. The loader's
rows - what starts, and how long it took - stay, shown while the chosen
desktop comes up. `x86-desktops` changes with it: no chooser at boot, and
the switch made from Preferences. Asked again the same night, while Xavier
was being built: "make sure we remove the desktop selector upon booting, i
want it to be a setting in preferences from now on so it always boots the
selected desktop until changed". **Switch Desktop...** stays in the menus
and still shows the cards; what is chosen there is kept the same way, so
it is the desktop the next boot starts. **Built in 0.11.330** (`testing.md`
18.724).

**P2 built, 8 November 2026.** A desktop file says its `chrome`, and
Pewter's is `platinum`: every window's header draws Platinum's bar, close
alone at its left and zoom and collapse at its right, still drawn and
pressed by the window manager (`SC_PLATINUM`); collapse to the title bar
is `handlers.shade`, from its box or a double click on the bar. Held by
`x86-platinum` (`tools/run_platinum.py`). Two things left for later: the
kit told when its window leaves the front, so the stripes go from a
window behind as Platinum's did; and close at the window's own left in a
window whose title bar is its right-hand pane.

**P3 built, 8 November 2026.** A desktop file says where its menus go,
and Pewter's are on the `screen`: every window hands its titles to the
window manager (`handlers.menus`) - its menu bar's, or, with none, the
buttons that open a menu, the dots by the application's name - and draws
none of them itself; `menubar.lua`, Pewter's shell in the Deskbar's place,
draws the front application's titles between the Kosmos menu and the
indicators, the clock and the Application menu, hears the front from the
`windows` reply's `front`, and a press on a title is `menu_open`, posted on
to the window as the `menubar` event, which opens its own menu under the
title. The bar is pressed without taking the front (`keeps_front`). The
indicators moved out of the Deskbar into `indicators.lua` and the Kosmos
menu into `kosmosmenu.lua`, for both bars. Held by `x86-menus`
(`tools/run_menus.py`).

**P4 built, 8 November 2026.** Pewter's desktop is Tracker's with a word,
`desktop:pewter`: the Drive at the top right and the Trash at the bottom
right (`iconlayout.place`'s `from = "right"` and `corner`), their places
kept apart from Astra's (`pewter_x`, `pewter_y`). A folder opened from it
is spatial - `tracker <path> spatial`, one window a folder, found by the
window's `doc`, with no sidebar, opening where it was left, at its size
and in its view, kept on the folder as `spatial_*` attributes. Held by
`x86-spatial` (`tools/run_spatial.py`). **P5, the Control Strip, is
next.**

**What P4 left** (when a person wants it): a window's keeping writes to
its folder's attributes, which tells the folder above that it changed, so
the desktop lists itself again on every move; a folder deeper than 127
bytes is not found by `doc` and can open twice; and **Astra's desktop
starts under the Deskbar** - its first row, the Trash, is under the bar
(seen by `x86-spatial`, which opens the Drive under Astra instead).
**And the Drive's window does not keep its place**: it is `/`, the
namespace's root, which no filesystem serves, so `fs.setattr("/")` is "no
such path" (seen in P4's screenshot, 8 November). Its rect wants a home
of its own - a Preferences file of spatial windows by path, for any
folder that refuses attributes - or the Drive opens `/Home`. Also seen
there: a spatial window still shows Back and Forward, which have nowhere
to go, and Tracker hands the menu bar no menus of its own.

**A title pressed straight to its window, if the M700 says so** (P3, to
measure). Under QEMU a press on a title in Pewter's bar reaches its menu
drawn in about 30 ms, against 11 for a title in the window under Astra:
the bar's `menu_open` waits for the window manager's current pass to end
- it is answering the press and then composing - and only then is posted
on, where Astra's window draws its menu while the window manager composes.
QEMU's composing is many times the M700's, so the extra hop is measured
there before anything changes. If it shows, the bar tells the window
manager where its titles are once a front, and the window manager posts
a press on one straight to the window in the pass that read it - the
strip's way (`strips.press`) - so Pewter's path is Astra's.

**smbd's visitor told before it is known** (seen in P3's gate, 8
November): the Servers window listed a visitor as "10.0.2.2 as  in
nothing" - its account and share not yet set when the page asked - and
`x86-smbd` waited 120 s for the row with them; alone it passed. The page
should list a connection once it has signed in, or say its name when it
arrives.

**Menus at the top, what P3 left** (to do with P6 or when a person wants
it): the dots stay in a window's header under Pewter as well as the bar,
which is twice; a title in the bar is not lit while its menu is open (the
menu is the application's, and the bar is not told when it closes); the
Kosmos menu has no search yet (P6's menus searched); and a kit window
with a `ui.menubar` view keeps it in the window - no application has one.

**Pewter and Starlight removed, 29 November 2026.** Diego: "ive decided i want to remove the pewter and starlight desktops and just leave astra. but before you delete them i like a lot the color scheme of starlight and i want to add it to the themes of astra."
Done the same day. Astra is the one desktop, and Starlight is a look of
Astra's in Appearance (`user/themes/Starlight.theme`). Removed with the two
desktops: `menubar.lua`, `chooser.lua`, `Pewter.desktop`,
`Starlight.desktop`, Platinum's boxes and collapse (`SC_PLATINUM`,
`handlers.shade`), menus handed to the window manager, spatial folders,
the plate, unfurl, star and cut corner, Switch Desktop and Preferences'
Desktop row. The loading screen at boot is `loading.lua`. So P5 and P6
above, and what P3 left, will not be built. The suites `x86-platinum`,
`x86-starlight` and `x86-spatial` went; `x86-desktops` and `x86-menus`
keep their Astra halves, and `x86-deskdrive` holds Astra's desktop folder.
Left over: the look token `tab_idle` has no reader now that Starlight's
plate is gone.

**Xavier, an assistant on this machine - AGREED on 8 November 2026: E1,
our own LLM Kit, a server, phi-2 converted ("E1, server yes, convert
phi-2, go ahead"); X1 built - the LLM Kit's core in C, held to llama.cpp
on the Mac (`xavier.md`, *X1, as built*); X2, vectors, under way; X3
built under QEMU - `/Running/llm` serving the model, `llm.lua`, and
`xavier` at the prompt, held by `x86-llm` (`xavier.md`, *X3, as built*);
its speed on the M700 next.** And
the same day **every acceleration there is, chosen when it runs** (Diego:
"Make sure we make the most performant llm inference using all available
acceleration", "for the hardware you are running on every time"): AVX2
with `xsave` (X2b), every core, the M700's EUs - and **the Mac Pro 2013
Diego boots Kosmos on next, with two AMD FirePro cards** ("we have amd
gpus", "dual"): a GCN 1.0 driver and Compute Kit backend of our own, the
model's layers split across both cards or one card the model and one the
desktop, designed in a document of its own first (`xavier.md`, *All the
acceleration there is*). **And the order to make it fast, AGREED on
8 November 2026** (Diego, asked "What can we do to make llm work super
fast?", then "Yes" to the order proposed): measure on the M700; then
threads, AVX2 and the question read in batches as one push, to bring phi-2
near the memory's ceiling, about 15 tokens a second there; weights laid out
for the vector unit when a model is loaded; then a smaller Qwen and a draft
model checked in batches; the GPUs last, the Mac Pro's cards the largest
(`xavier.md`, *Making it fast*). **And settings for where the model
runs, with the GPU brought forward, AGREED on 8 November 2026** (Diego:
"Can we use gpu for the llm inference if available? We can have
configuration in Xavier app to enable gpu and cpu features and else", then
"Yes, draw the settings first"): a Settings window in Xavier, the LLM
server's and so for every asker - cores (Auto or a number), vector loops
(Auto, AVX2, SSE2, plain; the same answer to the bit), the GPU for reading
questions and for writing answers, and Compare, which asks the loaded model
one question in each setting and shows which is fastest. Drawn first in
`xavier.html` (*Settings*); then built, with the cores setting checking
what the M700 showed - eight workers on four cores wrote 3.5 tokens a
second; then the HD 530 reading questions through the Compute Kit, then
writing answers there if Compare says it pays. **And a model chosen for
each conversation, ASKED on 8 November 2026** (Diego: "xavier needs a way
for me to select the llm model to use in every conversation"): the model a
conversation was begun with is in its file already (`conversations.lua`'s
`model`); Xavier lets it be chosen for a new one and changed in one that
exists, and loads it when the conversation is opened, since the server holds
one model at a time. Drawn in `xavier.html` (*A model for each
conversation*). **Built in 0.11.328** (`xavier.md`, *A model for each
conversation*; `testing.md` 18.722). **Asking from anywhere built in
0.11.329** (Super+X; `xavier.md`, *Asking from anywhere*; 18.723). **The LLM Monitor built in 0.11.331** (`wm llmmon`; `xavier.md`, *The LLM
Monitor*; 18.725): the server counts tokens and who asked, by the kernel's
name for the process. **Still to do from it: a queue** - an ASK that answers
at once with "queued" and begins when its turn comes, so a second asker is
not refused as busy and the Monitor shows it waiting, as drawn. **Models built in 0.11.332** (`models` at the prompt; `xavier.md`, *Models*; 18.726): a search and a repository's files from Hugging Face's API, a file of any size downloaded in C through a region - resumed with a Range, held to its SHA-256 - by a new `download` in the Network Kit that Packages and the browser can use. **The Models page in Xavier's window built in 0.11.342** (Diego, 9 November: "build the Models page in Xavier's window"; `xavier.md`, *Models*; 18.735): a search and a download each `models --report` in a process of its own, Pause, Go on, Load, Remove; seen on the M700 against the real Hugging Face, and **a model of an architecture the kit has no forward pass for listed with the reason rather than Get** (Diego: "yes fix the architecture check"). **Still to do from it: Unload, which needs a server operation, if it is wanted; `tools/hfmodel.py`; and Xavier's window opening low enough that its foot is under the Deskbar on the M700.** **And Qwen2.5 0.5B, a second architecture - AGREED on 9 November** (Diego, asking whether Xavier could write 20 or 30 tokens a second on the M700, then: "can you download qwen2.5 0.5b and test it?"). phi-2's ceiling there is the memory's: 1.6 GB read a token, about 12-15 tokens a second at best; Qwen2.5 0.5B at Q4_0 is 0.43 GB a token. Its file, `Qwen/Qwen2.5-0.5B-Instruct-GGUF`'s `qwen2.5-0.5b-instruct-q4_0.gguf` (428.7 MB, SHA-256 as listed), is Q4_0, Q8_0 and F32 only - kinds the kit reads - but `qwen2` is a forward pass of its own: RMS norm, separate Q, K and V with biases, grouped attention (14 heads over 2 of K and V), RoPE over the whole head at a base of a million, SwiGLU, attention then feed-forward one after the other, and an output matrix of its own; its tokenizer is GPT-2's BPE with Qwen's own pre-split and 151,936 tokens, and it is asked in ChatML, stopping at `<|im_end|>`. Then `llm.RUNS` gains `qwen2`, and Xavier and the Models page offer it. **Built in 0.11.343** (18.736): the kit's Qwen2 held to llama.cpp, 105 of 105 checks - "The capital of France is Paris." - with ChatML in `llm.lua` and `qwen2` in `llm.RUNS`; 26 tokens a second on the Mac's one scalar thread. **Measured on the M700 on 9 November** (18.740): **18.3 tokens a second** against phi-2's 4.65, the file brought over SMB from the Mac (Diego: "why dont you download the model here and copy over smb to the m700"). **To do from it: sampling** - a temperature and a penalty on repeats, as llama.cpp's defaults have - since choosing the likeliest token every time sends a 0.5B model round a loop, which Qwen's long answer did. **And its answers are poor, by the model and by the preamble - seen 9 November** (Diego, on the M700: "esta respondiendo cualquier cosa", "its very weird the responses i am getting on xavier"): asked "explicame la teoria del big bang" fresh, llama.cpp b12205 and the kit both answer the 0.5B's nonsense ("una teoría de la nacimiento de la Tierra") - the kit is right and the model is too small; and in a conversation every earlier nonsense answer is in the context and copied ("bui"). Qwen2.5 1.5B Instruct Q4_0 (1,066,227,232 bytes, SHA-256 dcd819ff…bfdb, in `build/models/`) answers it properly in llama.cpp - **but only with another preamble**: told "You are Xavier, the assistant in Kosmos" it declines anything not about computers. **AGREED on 9 November** (Diego: "yes do 1-4"): **(1) the kit to read a model whose output matrix is its input one (`tie_word_embeddings`; the 1.5B is refused, "its embedding or output tensors are missing"); (2) the preamble to say Xavier is a helpful assistant that answers anything, in the language asked; (3) sampling, above; (4) the 1.5B measured on the M700** - about 1.07 GB read a token, so near 7 tokens a second against the 0.5B's 18. **(1)-(3) built in 0.11.348** (18.742): Q6_K held to llama.cpp, 105 of 105 on the 1.5B; the preamble; words drawn from a seed in the request, held byte for byte by `x86-xavier`. **(4) measured in 0.11.348** (18.742): 5.6 tokens a second, the Big Bang properly explained; **and 13.1 in 0.11.349** (18.743) with the output product's Q6_K in AVX2, on four cores with the GPU off - 7.2 with the GPU sharing, which now holds this model back. **And a question read again in 180 s** (the same screen): Xavier changed from Q4_0 to Q8_0 mid-conversation and read all 2765 tokens again - about 15 a second; reading a question is to be measured and made faster. Bringing it there from Hugging Face found two things (18.737): a signed CDN address longer than the HTTP client's 1024-byte request, **fixed in 0.11.344**; and **TCP's receive window, 16 KB at most since 18.523, which holds a download from a far server to about 160 KB/s** against this Mac's 4.9 MB/s from the same CDN - **to do: keep out-of-order segments in `net.c`, then offer the ring's free space, then window scaling past 64 KB**, the full gate and the SMB stress of 18.523 as its test. **Next, after Qwen is measured on the M700** (Diego, 9 November, asked whether to do it next: "Yes"). **Begun on 9 November, step A** (18.739): what arrives out of order kept in the ring itself (`tcp_reasm.h`), every piece acknowledged at once, a FIN ahead of a gap remembered, and the window the whole 64 KB ring - `x86-tcpin` and `x86-tcpfar`. **Step B left**: window scaling (RFC 7323) and a ring larger than 64 KB, which is what a megabyte a second and more from 100 ms away needs - 64 KB a round trip is 640 KB/s there. **Step B AGREED on 9 November** (Diego: "do step B too, window scaling"). **And every cap that costs speed, AGREED on 9 November** (Diego: "All that is capped for speed we need to fix and improve"), found by reading the protocol headers: (1) TCP's window, above; (2) **`/drives` reads a file 1 KB a message** (`DRIVES_DATA_MAX`) - a film from a USB stick is a round trip per kilobyte - where `/Home` reads into a region (`DISK_OP_READ`); to take a region as `diskproto.h` does; **and worse than that, found reading it on 9 November**: `answer_read` walks the file from its first cluster on every request and `walk_next` *reads* each sector it skips, one USB transfer each - so the 1 KB at byte N costs N bytes read again, and a file read through costs the square of its size. The fix, in this order: the walk to `at` by the FAT alone (a FAT sector held between steps), a run of adjacent clusters read in one transfer of up to 1 MB, and `DRIVES_REGION` - the caller's region with the request, as `/Home`'s `read_into` - measured on `usb_drives`' stick with a file of some megabytes, before and after; **built in 0.11.354** (18.749): 256 KB took 11.8 s, and 4 MB now takes 38 ms, or 11 ms into a region; **and the image's heap at a fixed 40 MB was run into a third time on the way** (18.748) - moved to 42, and **to do: the heap placed after wherever the image ends**, so a growing image has no line to run into; (3) **`/Temporary` (`ramfs`) the same**, `RAM_DATA_MAX` 1 KB a message; **built in 0.11.355** (18.750): `RAM_REGION` - 4 MB written in 7 ms (was 335), read in 17 (was 609), into a region in 3 (was 362); (4) the Ethernet ring's 32 slots (`ETH_RING_SLOTS`), to be measured at a gigabit on the M700 before anything is changed. Each measured before and after, and the list grown as more are found. **And a download that stops hearing waits for ever** (seen 9 November): three `models get` on the M700 each held a connection to the CDN open with nothing arriving - 108, 137 and 5 MB in - and never ended; the Network Kit's `download` to give up after a time with no byte, said as such, so `get` again goes on from the `.part`. **Built in 0.11.356** (18.751): 30 s of nothing, `models get --quiet` to choose. **X7 designed on 9 November** (`xavier.md`, *X7, the GPU: the design*; G1-G5): **G1 built in 0.11.333, G2 and G3 in 0.11.334** - the products offered to the GPU, the same logits to the bit through the emulator, Xavier's switches and `llm set gpu`; **G4 done in 0.11.335** - phi-2's answer word for word on the M700's GPU, 4.51 tokens a second against the processor's 4.65 on four cores (18.729); **G5 begun in 0.11.336**: each product shared between the GPU and the processor at once (5.46 tokens a second writing; the M700's memory is the limit), four inputs a pass for a question (19% sooner) (18.730); **left: byte operands in `kc` for the GPU's arithmetic, and the pool's workers waiting without spinning**. **Diego chose more GPU work on 9 November** ("1"): **byte operands in `kc` done in 0.11.337** - the kernel 44% fewer instructions, a question of 88 tokens 12.3 s against 14.2, the GPU 85% of its rows (18.731); left in a question, the processor's part (attention, norms, GELU, 7 of 12 s). **And the Inside page understood by a person - ASKED on 9 November** (Diego: "while the llm monitor is nice with the grid animation, i dont really understand whats happening from a user standpoint", "where are the neural networks and how can i see whats going on inside the llm to output the words?"): the grid shows numbers without the story - a cell is a head's strongest look, and almost every head looks at the prompt's newline, so it is bright everywhere and says nothing. **Drawn in `docs/llmstory.html` and AGREED on 9 November** (Diego: "go with b for the mockup"): a third tab, Story, beside Overview and Inside; the guess at each layer computed for a word that is clicked, after the fact, from each layer's 896 numbers kept for the last 64 words, so watching never slows an answer. **Designed on 9 November** (`xavier.md`, *The Story page: the design*): S1 the passage's three looks a layer with the first token apart; S2 the streams kept while watched and `llm_lens`, every layer through the output matrix as one product; S3 `LLM_OP_LENS` at the server, its answer in the Inside region; S4 the page. **Built in 0.11.350-0.11.353** (18.744-18.747): the Story tab, a word's tower and where the answer arrived; left from the mockup, the arcs and Step/Play. Proposed first: the answer's one token followed through the model as a story - the words as tokens, the 32 layers as a tower each with its "looks back" (attention, arcs to the words read) and "recalls" (the feed-forward), and above it the guesses; and **the answer forming layer by layer** ("logit lens"): what the model would say if it stopped at each layer, so "Paris" is seen to arrive. **And the LLM Monitor's visualizer, AGREED on 9 November** - Diego: "I want to add a llm visualizer to the llm monitor", "I want to see the llm at work, like the layers of the neural network and its activated layers and some other visual cues", "so I can understand how llm operate when taking questions and answering": the question and answer as tokens, each of the 32 layers' attention and feed-forward at work for the token being made, where its heads look, the candidates for the next token and their odds, and where each product ran. Drawn first (`docs/llmviz.html`) with its design in `xavier.md`, agreed on 9 November ("Yes go ahead"), and **built in 0.11.338**: the record of a token's passage is the LLM Kit's, made only while a window watches, and read from a region; the Inside page and `llm inside` (18.732). Seen on the M700 with phi-2 in 0.11.339; the attention sink kept in the grid, as the model does it (Diego, "2"). **Attention across the cores in 0.11.340** (Diego, 9 November: "why is the llm os slow now? i am getting 1 token per second" - a conversation of 463 tokens; 18.733), with the forward pass's stages timed; **to measure on the M700**. **And a command line too long for a message ended telnetd** (18.734): refused now, and `xavier --file` for a long question. **Still a limit**: a program's arguments travel in its starting message, so a line is bounded by `MSG_BYTES` - to be handed in a region if a program ever needs more. And **a flaky test to make say why**: `arm-sandbox`'s "ipc: a receive with a deadline gives up" was late under the gate's load a second time (18.593, 18.726); it passes alone, and it does not say which of its three conditions failed. **It does, and has since 18.342 - the gate threw the line away**: fixed in 0.11.358 (18.753), a failed suite's log kept under `build/gate/failed/` and its `not ok` lines printed with their reasons; to be read the next time it fails. **And a second**: `x86-bluetooth`'s "bt did not list them nearest first" listed two of the three simulated devices under the 0.11.334 gate's load, and passed 24 of 24 alone - the listing read before the third was heard, or a lease that ended early; to be made to wait for the thing. **Fixed in 0.11.358** (18.753): `bt` says the count before the rows, and the check stopped reading at the count; it reads to the prompt now. **And a third**: `arm-sandboxwin`'s port forward - "Kosmos would not answer on port 8082, for the guest's 80" - under the 0.11.342 gate's load, 18 of 18 alone (18.735). **And a fourth**: `x86-smbd` - "the guest never the visitor on the page within 120s" - under the 0.11.353 gate's load, 38 of 38 alone; its log already carries the guest's whole output after the failure - the next time, read past smbd's lines to the page's own `servers:` lines before anything else. **Read and fixed in 0.12.82** (18.1001): the page listed a visitor caught before it opened its share as "in nothing", and never made its cards again, because the visitor's share was not part of what it compared. **And the order to finish Xavier's window, AGREED on 8
November 2026** (Diego asked "how far are we to complete xavier UI in all
its forms", then "Agreed, go ahead with your suggested order"): Settings;
a model for each conversation; asking from anywhere; the LLM Monitor;
Models; the GPU (X7); then voice (X8, X9), a project of its own. And **light coding, as Claude Code does it** ("It's also key that we can
do some light coding with Xavier like Claude code"): code read, edits
shown as diffs and accepted file by file, programs run and their output
read back, only in the project it is handed, on Qwen2.5-Coder - whose
architecture, `qwen2`, the kit runs since 0.11.343 (`xavier.md`, X11). And **Xavier uses the computer** ("kosmos needs to expose all available
methods to use the computer to Xavier"): every way a person uses Kosmos,
through one door the system supplies - the system's own files, programs
and protocols, applications' controls by name (Automations' *Publishing
every control*, which this makes the more urgent), and the screen with a
pointer and keys last - described in one catalogue the model reads, inside
Xavier's namespace, every change shown and confirmed (`xavier.md`,
*Using the computer*, X10). Seeing the screen is **Qwen's vision models** ("Go with qwen
vision"): Qwen2.5-VL-3B or a Qwen2-VL model tuned for interfaces, on the
Qwen2 forward pass X11 brings, with an image encoder in front. Then, the same day: **models from Hugging Face
with a tool** ("we need a way to load models from huggingface easily",
"with a tool") - `models search/get/load/rm` on Kosmos, held to Hugging
Face's SHA-256, and `tools/hfmodel.py` converting a safetensors model on
the Mac - and **the engine's metrics to be seen** ("models loaded, usage,
tokens per second, etc"): the server's `stats`, `llm` at the prompt, and
a monitor window. Both are step X8b in `xavier.md`. Diego: "i want to add an llm powered assistant called
Xavier", "a chat and audio interface to chat with Xavier to general
questions and answers and in the following versions, do stuff in the OS
like write an email, open settings, open files and else", with phi-2
first, "small enought to run on CPU but my plan is to be able to run a lot
of it on the available GPU" - and "we can use other llm engine if needed",
"not just llama.cpp". `docs/xavier.md` is the feature set, the
architecture and the steps X1 to X10. The recommendation is an LLM Kit of
our own in C, held to llama.cpp by a host test, and a server holding the
model. The GPU part is ours with any engine, since Kosmos has no CUDA,
Vulkan or OpenCL. It needs threads (`threads.md` 4-8), AVX2 through
`xsave`, and a microphone, none of which exist yet. Five decisions are
Diego's, at the end of the document. The mockup and the diagram follow
them.

**Xavier on Vulkan, X12 - AGREED on 22 November 2026, every recommendation
taken ("ok with your recommendations on xaavier")** (Diego: "do Xavier with gpu support so llm
will be much faster. Not sure if you can port llama cpp vulkan support or
you can design and build your own"). Recommended: our own backend in the
LLM Kit (`llm_vk.c`), with llama.cpp's MIT compute shaders compiled to
SPIR-V on the Mac, a whole token as one command buffer, compute added to
the Vulkan Kit, and the server linked a second time with `anv`
(`llm-anv.elf`, installed) and with lavapipe for the gate. The gain is
mostly time to the first word (an estimated 3-5x); writing is capped by
the M700's memory, at about 25 tokens a second against 13.1 today. Steps
V1-V7. `xavier.md`, *X12*; diagram `xavier-vulkan-architecture.png`.
V1 built (0.12.68, compute in the Vulkan Kit); V2 and V3 built (llama.cpp's
shaders compiled, every step held on lavapipe, `testing.md` 18.988); V4's
half on the Mac built (a token as one command buffer, Qwen 0.5B's and
phi-2's answers the processor's, 18.989); V4's half in Kosmos built
(`llm-vk.elf` and `llm-anv.elf` in `/Home/System/LLM`, chosen by init,
the tiny model's answers on lavapipe the processor's, `x86-llm-vk`,
18.990); V5 built (the question read as one batch on `mul_mm`, 2.6
times sooner on lavapipe, Settings' GPU switch choosing Vulkan or the
processor, Compare's GPU row and the first word, 18.991); V6 built (on
the M700: shapes measured there, a stopped GPU's answer taken over by the
processor, 18.992 - not yet faster: 0.5B writes 13.95 tok/s against the
processor's 21.92, 1.5B 6.90 against 12.54); V7, faster, next: the logits
are 41% of 0.5B's token, gate, up and down 54% of 1.5B's.

**V7 and two decisions - AGREED 22 November 2026** (Diego: "A A, go
ahead with V7"). (1) The 32-token hold compares with an unrounded
processor pass kept in the test, and Qwen 1.5B joins that check. (2) On
an Intel GPU the processor is the default until V7 makes it faster. (3)
V7 begins by measuring what bounds the HD 530 - its clock under load, the
units a context is given, how its buffers are cached, memory's bandwidth -
before another shader is changed. **Built so far** (0.12.74, `testing.md`
18.993-18.994): (1) and (2); the L3 given back to every Vulkan program
(anv's MOCS index 2 had been left uncached); and every context restored
at every run, where 0.12.10 trusted the engine to hold it across the GT's
sleep. 0.5B now writes 21.84 tok/s on the GPU against the processor's 22.0
and reads 1.16 times sooner; 1.5B 10.33 against 12.77. Still to do: 1.5B,
where gate, up and down are the work. **Measured for 1.5B** (0.12.75, 18.995): the GPU reads
memory at 14.6 GB/s at most; llama.cpp's products at 9-11. Q4_0 laid out
again with a shader of the kit's own reaches 13.0, built and held to the
references and **not yet used**. Next: every Q4_0 tensor laid out at load,
the reordered product for a token and for a question (eight inputs a
dispatch), then the logits' Q6_K the same way. Paused 22 November for the
three designs below (Diego: "ok then i want to work on the other stuff").

*Found in V7, and open:*
- **A hang reset leaves the GPU 3-5% slower** until a restart (0.5B 21.02
  against 21.84, 1.5B 9.77 against 10.34): some register the reset
  clears is not written again. The MOCS table is.
- **The private PAT is never programmed** outside the video engine's
  test (`0x40e0`/`0x40e4` read `03030303`) while the PPGTT entries use
  i915's indices. Program it as i915's `gen8_setup_private_ppat` does,
  and measure.
- **`hw_give` sends no null `PIPE_CONTROL` before a VF invalidate**,
  which i915 does on Gen9. Seen only in reading.

**A family of creative applications - ASKED 22 November 2026** (Diego: "i
want a new app for photo editing similar to adobe photoshop and in the same
line as the video eeditor, as it will be part of a family of apps for photo
and video editing like adobe family of prodycts. After this we will do
another app that is similar to adobe illustrator which is a vector oriented
design and editing tool"). Three applications, one family - one look, one
file language between them, and every piece two of them need a kit with one
door: **(1) Kosmos Cut**, the video editor, agreed (below); **(2) a photo
editor**, Photoshop's ground with Lightroom's development - layers, masks,
selections, brushes, adjustments, filters, RAW, large images in tiles -
**Kosmos Paint**, designed 22 November in `docs/photoedit.md`,
`photoedit.html` and `photoedit-architecture.png` - **AGREED on 22 November,
every recommendation taken** (Diego: "Agreed with your recomendations"):
Kosmos Studio the family, one application with Simple and Full views, one
`media.elf`, `.paint` a folder, PSD read at P12, 8- and 16-bit from P1,
blending in the document's encoding, skcms, LibRaw, CPU first and Vulkan at
P15, built after Cut's V1 to V7, the demo Paint retired at P3, and a pen
tablet's driver as an item of its own; steps P0 to P15 after Cut's V1 to V7 - sharing Cut's
grading, scopes, effects, undo and export through the Graphics Kit and
three Lua pieces, with a Canvas, Picture, Brush and Selection Kit new; **A pen tablet's driver - AGREED 22 November with Paint's decision 13**: a USB HID digitiser (a Wacom) in `user/drivers/usb/`, its pressure and tilt to the Brush Kit, which takes them from the start (a mouse gives 1.0); not before a tablet is here to test on. **(3) a vector editor**, Illustrator's ground - paths and
the pen, shapes, strokes and fills, type on a path, artboards, SVG and PDF -
designed after the photo editor, on the same kits (the Graphics Kit's
`path` rasteriser, the PDF Kit). Each designed and agreed before code.

**A video editor, "fully equipped" - AGREED 22 November 2026, every
recommendation taken** (Diego, 22 November: "agreed with your recommendations on the video editor") (Diego: "i want to build a fully equiped video
editing app like adobe premiere or imovie", "so research on what those are
and their funciontality and lets work on a spec and a mockup for it").
`docs/videoedit.md` (Premiere, iMovie, Final Cut Pro, Resolve, Kdenlive and
Shotcut compared; a Simple tier on iMovie's ground and a Full one on
Premiere's, one application and one project; a timeline library, an Edit
Kit that renders a moment for the viewer and the export alike, the Media
Kit given a frame at a time, thumbnails, peaks and an encoder door, colour
in the Graphics Kit; steps V0-V15; ten decisions), `docs/videoedit.html`
and `docs/videoedit-architecture.png`. Working name Kosmos Cut. After the
three designs agreed the same day, unless Diego puts it sooner.

**Qwen2.5-3B in Xavier - AGREED 22 November 2026** (Diego, asking first
for Thinking Machines' Inkling-2-Mini - "can we try addig this new model to
xavier" - then, told it does not fit: "ok lets add Qwen2.5-3B"). Inkling-2-Mini
is 26.4B parameters, a mixture of 128 experts with its middle layers looped
three times, released 20 November: about 14-16 GB at four bits against the
M700's 8 GB, a third forward pass and a 200k tokenizer, and no llama.cpp in
the tree to hold it to; left unless a 32 GB machine and that work are wanted.
Qwen2.5-3B Instruct is the kit's own `qwen2` (36 layers, 2048 wide, 16 heads
over 2 of K and V, tied embeddings): `Qwen/Qwen2.5-3B-Instruct-GGUF`'s
`qwen2.5-3b-instruct-q4_0.gguf`, 1,997,879,712 bytes, SHA-256 670d82d0...816a,
held to llama.cpp on the Mac as the 1.5B is, offered by Xavier and the Models
page, and measured on the M700 - about 2 GB read a token, so near 5-6 tokens
a second on its processor.

**After Xavier on Vulkan - AGREED 22 November 2026** (Diego: "once the
llm with vulkan support is ready", "I want to do usb audio so i can test my
edifier usb speakers which they work with audio over usb", "also i wanto
to build a resolution selector for the screen as i wan tot be able to
switch resolutions and refresh rates available for the monitor"), in that
order: (1) **USB audio**, the Edifier speakers its test on real hardware
(*USB audio, and choosing the sound devices in Mixer*, below); (2) **a
resolution and refresh-rate selector**, from the modes the monitor reports
(*Resolution and refresh rate from what the monitor reports*, below). Each
is drawn and its design agreed before its code.

**System Monitor, every monitor in one place - AGREED 22 November 2026**
(Diego: "one of the things i want to consolidate y a system monitor app
that has gpu monitor, disk monitor, network monitor, cpu monitor, memory,
processes and all that we have been building in different apps", "i want
to have 1 place to see all the system complnents usage in a way i can see
all at once, or specigic components with specific graphs the wey i can
see the gpu now with each part and its clock, devuce name, power in
watts, etc", "i dont want to loose any of the metrics we have now, but i
do want to have a single place tthat consolidates all monitors and then i
can expan on each one with specific metrics and history of consumption,
usage, temperature, etc"): one application with an overview of every
component at once and a page for each - CPU, memory, processes, GPU,
disks, network, and whatever else a monitor shows today - with its
device's name, its clocks, power, temperature and history. **No metric
of today's monitors is lost**: the design opens with an inventory of
each one's, and none of those applications goes before its every row has
a place here. Feature set, mockup, architecture and diagram, agreed
before code. After USB audio and the resolution selector, unless Diego
puts it sooner. **Designed and AGREED on 22 November, every recommendation taken**:
`docs/sysmonitor.md` (the inventory - 103 rows over nine windows and bars,
every one placed - the feature set, architecture, steps S1-S11, seven
decisions), `docs/sysmonitor.html` and `docs/sysmonitor-architecture.png`.
**S1 built** (0.12.97, `testing.md` 18.1018), by a lane: the Series Kit in
C (`user/kits/series/`, `seriesring.h`), `ui.history` its door, and the
five monitors drawing through it unchanged - held pixel for pixel to the
old Lua by `test_series`. **S2 built** (0.12.98, 18.1019), by a lane:
`meters.lua`, every monitor's differences in one library, seven copies
gone. What S2 left - the prompt's `htop`, `monitor`, `gpustat` and `llm`
on their own arithmetic - is done (0.12.104, 18.1025); no suite runs `htop`. **S3 built** (0.12.99,
18.1020), by a lane: `sysmon.lua` is System Monitor - the sidebar, the
Overview's tiles and the CPU page, the Deskbar's meters opening it, and
`x86-sysmon` holding rows 1-18 of the inventory. Pages not built yet open
their old windows until S4-S8. **To measure on the M700**: the cost of a
second, which `--tell` prints. **S4 built** (0.12.102, 18.1023), by a lane: the
Processes page - Process Viewer's table, band and End - with Process Viewer
and the page drawing one table through `proctable.lua`, the selected
process's strip, and rows 19-41 in `x86-sysmon`. **S5 built** (0.12.103,
18.1024), by a lane: the GPU, Disks and Network pages, the three old
windows thin shells over them until S9, the GPU's watts as a graph, the
strip's drives, connections and buffers, rows 42-86 and `x86-sysmon-io`.
Next: S6, Memory and Heat and power.

**Found on the M700 with 0.12.105, 23 November 2026** (Diego: "the audio
settinghs screen has some overlapping", "clicking the memory tab in the
system monitor does nothing", "clicking llm opens a new window every time",
"system monitor is not resizeing its contents when i resiuze the window"):
(a) the Mixer's Sample, Rate and Channels tiles were 54 pixels for three
lines, and at the M700's faces the third ran over "Mixed at" - the tiles
are as tall as their lines now (0.12.106); (b) Memory stands for Processes
until S6 and nothing says so - S6's Memory page is the fix; (c) LLM
launched LLM Monitor again on every click - `launch` takes `front = true`
now, which raises the window the program has (0.12.106); (d) System
Monitor's pages lay out from the width they were made with, and its header
and body follow nothing - every page to lay out from the window's width,
after S6 is folded, since S6 changes the same pages. (b) and (d) done in
0.12.107: Memory opens its own page, and a size dragged by the grip is
kept and every page laid out at it.

**The LLM out of System Monitor, 24 November 2026** (Diego: "remove the
llm monitor entry from the system monitor", "as it doesent make sense",
"system monitor is for hardware components"). The sidebar's LLM row and
the Overview's LLM tile go, with the sampling behind them; LLM Monitor is
kept whole and S8 is dropped (`sysmonitor.md`, decision 4).

**S7 built** (0.12.112, `testing.md` 18.1030; Diego, 25 November: "ok go
ahead with s7"): 1 minute, 10 minutes and 1 hour in the header for every
page, from the Series Kit's two coarser steps - a list told its clock
(`ui.history.timed`) keeps them from the window's first sample - each
column its mean as the bar and its busiest second as a tick, a stacked
graph's tick the stack's busiest (`SERIES_STEP_STACKED`), the pointer over
a column saying its time and numbers (`ui.history.at`, `words`). **Left
from S7**: the Processes strip keeps
only the minute (its lists are made from a process's own ring); a pace
change begins the long views again with the minute, where the coarser
steps' columns would not have to; and an hour fills in an hour, until the
recorder (S10, decision 2).

**S9 built** (0.12.113, `testing.md` 18.1031; Diego, 27 November: "ok go
ahead with s9"): Process Viewer, GPU Monitor, Disk Monitor and Network
Monitor removed, their rows proven on System Monitor's pages first (rows
19-86 in `x86-sysmon`). Their names open the page (decision 3): `procs`,
`gpumon`, `diskmon` and `netmon` - at the prompt, in `open`, in a launcher
or a startup list a person kept, by name or by the old file - are System
Monitor on Processes, the GPU, Disks and Network, from one table in
`ns.program` that the prompt and the window manager both ask. Their suites
went with them, with what was theirs alone moved first: Process Viewer's
checks (each row's file, threads, privilege and drawing, Nebula's memory,
a column dragged and kept, the headings' menu, `clocks`, the speed asked
for at boot) into `x86-sysmon`, and `x86-gpumon` kept as `x86-gpu` for the
GPU's programs, contexts and rendering modes. `arm-sysapps` is
`arm-sysmon`. The Deskbar's startup list no longer opens Processes, and
the dated screenshot shows System Monitor in the four windows' place.
Next, if chosen: S10, the recorder.

**Music's spectrum, agreed 24 November 2026** (Diego: "the level meter in
music is really bad", "i want something much better", "like a eq
viasualizar"; from `music-visualizer.html`: "bars, 31 bands, and yes to the
big view"). The twenty lamps become 31 third-octave bars with held peaks
and a thin left and right level, and a click opens them across the window.
`player.md` P10a: the bands computed in the audio server per stream and
written into the stream ring's header, `ui.spectrum` in the UI kit reading
them and moving and drawing the bars - Groove, Video, the Mixer and a
desklet after Music. Diagram: `player-architecture.png`. **Built 24
November 2026** (`testing.md` 18.1029); the Spectrum Kit in C the plan
named became Lua in `ui.spectrum`, since nothing measured asks for C.

**The dated screenshot has not been taken since 0.12.39 - found 24
November 2026.** `make shot` (`tools/run_gallery.py`) fails every time it
runs, four of four on 24 November: the window manager starts twenty-odd of
the twenty-six applications and then the guest says nothing more - no
window drawn, `tile` never started, not even the shell - which is the
whole machine stopped rather than one program. The same boot and the same
`wm` line driven from a copy of the script got through twice, `tile`
arranging all twenty-six. Pushes since 0.12.39 went without a picture.
To find: what the machine is doing when it stops - the QEMU monitor's
`info registers` on each processor, and Nebula's own state over the
serial - and whether `opt/kosmos/smp=1` makes it go away.

**Found in V6, to do, 22 November 2026.** (a) Settings turns the GPU on
for both wherever Vulkan opens, and on the M700 that writes at 0.55-0.64
of the processor's speed: decided, (2) above. (b) The
LLM server makes its pipelines before it serves, so on the M700
`/Running/llm` is not there until 6.3 s of the boot, after the desktop:
make them off the serving path. (c) The GPU's name reads "Intel(R)/1.4",
cut at its first space.

**`/Models` only where its partition is - noticed 22 November 2026, to
do.** With `opt/kosmos/models=GUID` on the command line and that drive not
in the machine, init still hands the LLM server `/Models`'s endpoint
(`MODELS_WORD and MODELS_EP`), so the server looks only there and never
in `/Home/Models`: on the M700, whose models drive was out, no model
could be loaded until the word was taken off the line. To do: the
endpoint given only where the partition was found, and the server's
`/Home/Models` otherwise.

**`/Models`, a drive for language models - AGREED 8 November 2026.**
`/Home` on the M700's stick is 2 GB (`STICK_HOME_MB`, 8 October), phi-2
alone is 1.5 GB of it, and 88 GB of the 128 GB Kingston are in no
partition. Diego chose a partition of its own (option 2 of three: a larger
`/Home` written anew, `/Models`, or `/Home` grown in place): models leave
`/Home` as guests' disks did for `/Sandboxes`, by the same path - a third
disk server on the partition `opt/kosmos/models` names by its GUID,
formatted with `/Models` at its root and mounted there, its blocks guarded
by the USB driver with the others; the LLM server handed that drive where
the machine has it and `/Home/Models` where it does not (a machine with one
disk, every QEMU suite); and `tools/sandboxes_drive.py` made the one tool
that adds a drive to a stick in use, for either - `tools/stick_drive.py
--drive sandboxes|models` since 0.11.322. On the M700: the stick on
the Mac once, with `sudo` (Diego's), then phi-2 moved over.

**Every server starts with the machine by default - AGREED and built 8
November 2026.** Diego: "why wont the servers restart after reboot?", then
"lets turn start with the machine on by default", for all four - Web,
Command line, Screen and File sharing (`servers.lua`'s defaults; README's
decision log). Settings already written keep what they say.

**The Servers window hides why a switch did nothing - found 8 November
2026.** Every page writes its refusals into one `said`, shown under the
title, so File sharing's switch turned itself back off under "/Home/www is
not a folder here", left there by the Web page; Diego, on the M700: "smb
cant be activated on kosmos for some reason" - it wanted an account name.
A refusal belongs to the page and the switch it came from, said beside
that switch, and cleared when the page changes.

**The Servers window reworked - ASKED 1 December 2026, drawn, AGREED as
drawn the same day** (Diego: "go with all as drawn, build it"). Diego, finding SSH and Telnet both under *Command line*:
"we need a separate panel in servers for SSH and for Telenet", "Every
server should have its configuration panel in the servers config app",
"also it should say what protocol it uses", and "the keys for the ssh
server should be easy to generate and confiture from the ssh server
panel". Drawn in `docs/servers-rework.html`: a page a server - Web, SSH,
Telnet, Screen sharing, File sharing - each with its protocol marked; and
on SSH's page this machine's key with *Make a new key*, the keys let in with
*Remove*, *Add a key* from a paste or a `.pub` file, and *Make a key for
another machine* (`ssh_make` and `ssh_rekey` at the keyring, new); the Lock
page's SSH card moved here. Five questions on the page are his. **Built in
0.12.178** (`docs/ssh.md` S9). Left: **a page of cards that scrolls** -
`ui.cards` lays out its rows and does not scroll, so the window was made
900 tall for SSH's page; a page with more keys than that holds wants the
wheel and a scrollbar in the kit, as Preferences has its own.

**Every application reviewed and re-sorted - AGREED 1 December 2026.**
Diego: "we need to resort and review all current apps in kosmos", "some
are obsolete like the opengl demos are old demos that dont use vulkan",
then, of `docs/apps-review.md`'s suggestions: "go with all the review
suggestions". After the Servers rework, in this order (the review's
actions, with the files it names):

- **R1. Nine sections**: Media, Graphics & 3D, Work, Internet, Games,
  Demos, Development, System, Preferences - `SECTION_ORDER`, every
  header's `kosmos: section`, the Book's gallery and the tests that list
  them; folders a person made under the old names left as they are.
  **Built in 0.12.179**: every header refiled, `SECTION_ORDER` the nine,
  and the suites that read the menu moved; an application naming no
  section is still filed under Applications, which sorts after the nine.
  The Book's applications chapter is re-sectioned once, after R5, so it
  describes the menu as it ends up.
- **R2. The eight TinyGL demos out of the menu** (`gl*.lua`,
  `gldemo.lua`); the IDE's examples keep them, and one *GL Demos* entry
  returns on Zink after G4. **Built in 0.12.180**: the eight wrappers and
  `gldemo.lua` deleted; Solar System takes GL Gears' place in the push
  screenshot.
- **R3. The header bugs**: Launcher Editor out of the menu (it opens
  nothing without a launcher), Flight `kind game` for game mode,
  Shortcuts a section, one application for `.md`. **Built in 0.12.181**:
  Shortcuts' section came with R1; held by `test_filetypes.lua` (Flight a
  game, Text Editor alone for `.md`) and `x86-queries`.
- **R4. The fixtures out of the menu** - Plasma, Hello Window, Window
  Latency, Stuck Window, `section none` - and a suite for Stuck Window. **Built in
  0.12.182**: the four are `section none`; Stuck Window had its suite all
  along, `x86-display-4`'s window-manager phase (`wm hello-win,stuck`, the
  hung window dragged), which the review missed.
- **R5. The merges**: Reader into Text Editor; Clock and Adopt into one
  Replicants example; 3D Cube into the IDE's examples; Linux into
  Sandboxes; LLM Monitor a page of System Monitor.
- **R6. GPU Fractal on Vulkan compute**, the processor's half kept to
  compare - a GPU demo on every machine.
- **R7. Cafesa3D's viewport on the 3D Kit's Vulkan renderer**, then its
  tracer on Vulkan compute.
- **R8. Solar System on the GPU.**
- **R9. A Vulkan showcase in Demos** - the KOSMOS letters of 8 October -
  designed first, as every application is.
- **R10. Icons** for the seventeen on the generic one, and **the comments
  that describe the old drawing path** corrected.

**Kosmos's own icon set - ASKED 1 December 2026, the sheet drawn the same day** (`docs/iconsheet.html`: twelve icons, A Enamel, B Line, C Tile, beside today's Haiku ones). **Style A, Enamel, chosen the same day** (Diego: "lets go with A, enamel"): flat colour inside a dark outline, front on, one yellow or white accent. Then, Diego: "i would expect some extra detail as they are very basic" - so each icon is two drawings: a detailed one on a 48-unit grid for 32 px and up (three tones of its colour, a shadow, the parts that make it read: papers in the folder, a letter in the envelope, vents and lights on the servers), and the simple one for 16 and 24, both on the sheet beside Haiku's - and Diego, of those: "enamel is much better now!". **Applied the same day** (Diego: "apply all the new icons and remove the haiku set"): 71 icons, every application, file kind, place and Astra window, drawn in `tools/icons.py`, which writes their SVGs to `assets/icons/drawn/`, renders the PNGs at 16, 32 and 64, signs each as Kosmos's, and writes `docs/icons.html`; every `kosmos: icon` header and `files.lua`'s table renamed to them, the dock's rocket drawn anew, and the 51 Haiku icons and their licence removed (`testing.md` 18.1087). Still his: a colour for each application or one accent, and any drawing to change. Diego also asked, the same day, about the icons as SVG with an SVG renderer in Kosmos, because SVG scales; the answer (libsvgtiny and `gfx`'s rasteriser are here, SVG as a `gfx` picture format and a cache of each size are not) waits on his word.

**Twenty solid colours for the desktop - ASKED and built 1 December 2026** (Diego: "add solid color selection to the background to kosmos. lets add 20 solid colors to choose from like mac os"): `settings.COLOURS`, twenty from black and the greys round the wheel to two pale ones, each `colour:RRGGBB` as the wallpaper's value; the Wallpaper row's cards after the pictures, and the window manager drawing the desk in the colour; `x86-wallpapers` holds a colour to the screen. **And two faults he saw the same day**: the launcher pad 600 pixels tall while its column needs about 680 for All, Recently used and nine sections, so System was under the power row - the panel now as tall as its sections need (`launchgrid.height`, `test_launchgrid`); and JetSki's icon right in the menu and on the desktop and the generic one in the dock - the dock asked the filesystem for a program's icon, which only the image's programs answer, and now reads a disk program's header as the menu does.

**The website refreshed and made better - ASKED 1 December 2026** (Diego: "now we need to update our website screenshots with the new screens, colors, icons, etc", "lets review our kosmos website and make it super cool"): its scenes and every application's picture taken again (`tools/site_shots.py`, `make book-shots`) with Kosmos's own icons, the nine sections and the desktop's launchers; then the site reviewed and redesigned with Diego, page by page. **Published to GitHub Pages when done** (Diego, the same day: "once done push the website to github pages", https://dcibils-neuratek.github.io/kosmos/). **The landing page, as he set it out** ("the website needs to feel human and technical", "dont get into technicallities in this landing page, here is to give a brief overview"): what Kosmos is, why it exists, what it can do, how to run it, how it was built - the measurements and the internals on the pages behind it. **And a film of Kosmos in action** ("can we do a video of kosmos in action using the major apps, browsing the web, rendering 3d, audio player, system monitor, 3d games or demos"): a scripted tour on a running Kosmos, its frames captured and made into a film on the host, said honestly where and on what it was recorded.
Diego: "i know we are using haiku icon set but is there a chance we design
our own icon set for kosmos?", then "yes draw the icon sheet after the
servers rework". In this order: a sheet of about a dozen icons - Tracker,
Terminal, Music, Mail, JetSki, Servers, Preferences, a folder, a document,
a drive and more - in two or three candidate styles on one page in
`docs/`, for Diego to choose and change; then the chosen style's rules (a
palette, where the light comes from, the outline, the sizes 16 to 64, and
how an application's icon differs from a document's and a place's); then
the set, its source vector in the tree and rendered by the build, the
seventeen on the generic icon first (the review's R10).

**One door to the Trash - found 8 November 2026, half done.** Xavier's
Delete failed on a home Tracker had never opened, because putting a file
in the Trash was written four times - Info, the Deskbar, the launcher
editor and Tracker, each `files.free_name` then `files.move` - and only
the Deskbar's made the folder first. `files.to_trash(path)` is that door
now, and conversations use it; the four copies are to move onto it, each
proved by its own suite.

**A disk door shut is an endpoint nobody answers - found 8 November 2026,
fixed the same day.** `diskfs` opens a further door (`/Keyring`, `/Home/Cache/Maps`,
`/Home/Models`) only with a token from the entropy source, and on a
machine with none - QEMU without `virtio-rng` - it says "no entropy for a
door; it is shut" and leaves the endpoint with nobody receiving on it. The
server holding that door's other end then waits on its first request for
good, which is what the LLM server did at start (`xavier.md`, *X3, as
built*). A shut door should answer, refusing - its thread receiving and
replying DISK_ERR_NO_DISK with why - so the keyring, the map's tiles and
the LLM server each hear no rather than nothing. `design.md` §2's rule:
nothing waits on a server that will not answer.

**Fixed:** a shut door's thread is started all the same and answers every
request with DISK_ERR_NO_DISK and the sentence "this door to the disk is
shut: there was no entropy for its word", which the LLM server hands on as
its reason. `x86-llm` boots a second time without `virtio-rng` and holds
both lines to it; its control, the old door, fails it.

**A third desktop in the Solaris desktop's manner - an idea, being felt
out** - Diego, 7 November 2026: "a desktop that i always loved is the old
solaris desktop from SUN", "can we do a mockup of a 3rd desktop that
replicates the solaris experience?". Drawn the same day as
`docs/corona.html`, playable, after CDE as Solaris shipped it: the Front
Panel with its subpanels, four workspaces with a backdrop each and names
that can be changed, Motif windows with the window menu, minimised windows
as icons, the Workspace Menu, the Style Manager's palettes, and Kosmos
showing through - a Performance Meter with every processor, a Terminal
whose `ps` says each program has its own address space. **Then "keep
Corona, CDE, and give it a 2026 pass too"**, the same day: the name is
Corona, it is CDE rather than OpenWindows, and a 1999 / 2026 switch at the
Front Panel's right end flips it, as Pewter's does. 2026 keeps every part
and adds: the four workspace buttons drawn as miniatures of their
windows, a window dropped on one sent there, F3 for every workspace at
once, Alt and a number or an arrow sliding between them; windows that
move themselves and snap to halves; Find, Today (the day's appointments
and notifications, banners above the panel), Status (network, volume,
brightness, battery, holding notifications) and a live Processors meter
in the panel; a palette for one workspace, and Night. It is the third
desktop file `docs/pewter.md` plans for; nothing of it is coded.

**Maps, finished, and dragging made smooth** - Diego, 10 October 2026:
"the maps app needs to be finished, also its slow to drag the map around, it
might need some optimizations on drawing and else"; its log says what each
tile took to load, "but the real issue is dragging around feels sluggish".
Measured first - where a dragged frame goes - and made smooth; then what is
left of Maps (M6d's cache ceiling and source name, borders by admin level,
the tiles server's HTTPS suite). **The drag done** (18.524, fifteen times
faster), **borders by level done** (18.552); the cache's ceiling wants a
design of its own, since Maps reads cached tiles itself and the server never
sees which it read last.

**Shortcuts, an app** - Diego, 10 October 2026: "a better shortcut app to
show all available shortcuts in a nice way", "right now is very raw", "a
real app that can be launched from the dock, called Shortcuts, which shows
all available commands in kosmos os", "can be also extended as a help,
cheatsheet window in the future", "make it look nice". Mockup first, then
its card, for today.
**The mockup, `docs/shortcuts.html`, agreed as drawn, 10 October** ("All
mockups are perfect"): the dark window; menu items get a shortcut field and
each application declares its keys, as part of this; Print as a cheat sheet
now. **Designed, 10 October**: `docs/shortcuts.md` and
`docs/shortcuts-architecture.png`, steps K1-K4. **System-wide keys only**
(Diego, the same evening: "The shortcuts app it's just an index of all
system wide key combinations", "Why would i add an entry in every app for
shortcuts?") - the first design's per-application declarations are gone.
**And made and changed there**, kept as a user setting (Diego: "we could
define and create new ones on that app or remap existing ones", "Like
Super+t opens a new terminal", "And changes should persist", "So it's a
user setting"): Add a shortcut and Change drawn into `shortcuts.html` and
agreed ("Mockup looks great") - Super chords only, `/Home/Preferences/
shortcuts` holding only what was made or changed, the window manager
building its table from its defaults and that setting. **K4 built 12
October** (`testing.md` 18.551): Print as a cheat sheet, a Write document
as a PDF in Documents, opened; `docs/cheatsheet.html`, the desktop's icon,
kept until Diego says it goes. **Shortcuts K1-K4 done.**

**Applications' own keys, on Control** - Diego, 10 October 2026:
"Shortcuts are global keys mapping", "Then every app has its own local app
key shortcuts", "We can use ctrl as the super key for local key mappings?",
"Ctrl+n in mail app for new mail?". Super is global, Shortcuts', answered
by the window manager; Control is local, each application's: N new, O
open, S save, F find. Not Control W (the desktop's prefix) nor C, X, V and
A (text editing's); the Terminal's own keys are Control Shift, since Control
is the program's inside it. Mail's Control N for a new message first, then
one application at a time. **The browser's keys moved with it**: the old
browser's tabs were on Super - Super W closed one, Super D kept the page,
Super Shift ] went to the next - and it went in 0.11.461. JetSki's are
Control's (Control-T a new tab, Control-L, Control-O, Control-D a
favorite, Control-S, Control-Shift-J the downloads), with Super-1 to 9 for a tab still on
Super, and a tab closed only by its close while Control-W is the desktop's
prefix (`jetski.lua`'s header) - which the daily-driver order's keys item
(Control-W given back) changes. Not listed in Shortcuts (`docs/shortcuts.md`,
*Global and local*).

**Quick Look in Tracker: the space bar previews a file** - Diego, 10
October 2026, on the M700: "when im on tracker viewing files, pressing
spacebar on a file should open a preview like macos", "like an image, i
need to be able to spacebar to quick the contents", "lets do it with
images now", "but then we will add pdf, mp3, mp4, etc files to be able to
quick preview those without opening the full viewer", "a quick modal
window that opens and closes with space bar". Images first; then
PDF, sound and film, each through the kit that already reads it (the
image translators, the PDF Kit, the Media Kit), so a preview is the kit's
picture in a panel rather than a second reader. Drawn before it is built.
**Drawn and agreed, 11 October** (`docs/quicklook.html`; Diego: "Mockup is
perfect", "That's why we did the kits - we can reuse all of them for
this"): a panel over Tracker, Space or Escape closing it, the arrows moving
through the folder with Tracker's selection following, Return opening;
songs and films playing as they are shown. In `preview.lua`, a library the
Open window and Mail's attachments will use next. Steps: **Q1** pictures,
and anything else as its icon and its facts - **built 11 October**
(`testing.md` 18.543); **Q2** PDF - **built 11 October** (18.545; text only, as the PDF Kit draws); **Q3** songs - **built 11 October** (18.546); **Q4** films - **built 11 October** (18.547). **Quick Look is done.**

**The processor's speed: measured, then asked for** - Diego, 11 October
2026, with Cafesa3D rendering the same scene on both machines: "Why is the
m700 faster if it's an older i7 than the thinkpad which is a newer i5" -
21.7 million rays a second on the M700's i7-6700 against 16.8 on the T14's
i5-1145G7. Nothing in Kosmos sets a processor's speed - no `IA32_PERF_CTL`,
no HWP - so each runs where its firmware left it, most likely its base
clock: 3.4 GHz against 2.6, a ratio of 1.31 beside the 1.29 measured.
"Yes do it after quick look". Two steps: **first measure** - the running
clock of each core from `APERF`/`MPERF`, shown in Monitor's rows, so the
cause is a number rather than an inference; **then ask** - HWP on the
T14's Tiger Lake (`IA32_PM_ENABLE`, `IA32_HWP_REQUEST`) and P-states with
turbo on the M700's Skylake (`IA32_PERF_CTL`), in the board's code, with the
render on both machines as the measurement before and after. Registers
checked against Intel's SDM when written, not from memory.
**Step 1 built 11 October** (`testing.md` 18.548): each core reads its own
APERF and MPERF on its tick, `sys.cpuload()` carries them, `pulse.speeds`
turns two readings into MHz and `clocks` prints them; on the M700 and the
T14 next.
**Step 2, the speed changing as needed** - Diego, the same evening: "what
about the need to change clock on cpus as needed". So not a fixed speed but
the processor's own: **HWP** (Intel Speed Shift, `IA32_PM_ENABLE` 0x770,
`IA32_HWP_REQUEST` 0x774), which both machines have - Skylake brought it, so
the M700's i7-6700 as well as the T14's Tiger Lake. Enabled on each core at
boot with the whole range, lowest to highest turbo, and the core picks its
own speed by its load within a millisecond; what Kosmos sets is the leaning,
the energy-performance preference, which becomes a Power setting in
Preferences - Performance, Balanced (the default), Battery - and later
something a game mode or the sound band can ask for while it runs. A
processor without HWP falls back to `IA32_PERF_CTL`, where choosing a speed
by load is a decision a server makes and the kernel only writes; neither
machine here needs it, so it waits for one that does. **Built 12 October
behind the command line** (`testing.md` 18.556): `opt/kosmos/speed=
performance|balanced|battery` turns HWP on, each core on its own tick;
without it the speed is the firmware's, for the before-and-after. The Power
setting in Preferences next - a privileged call to change it running.

**Monitor, refreshed** - Diego, 11 October 2026: "cpu monitor app needs a
refresh", "Put the cpu name and model in the app not in the title as it
can't be shown entirely", "each core bar is unnecessary", "Just leave the
graphs with its history, cpu speed, kernel and user colors and core
number", "Show the cpu name and model in a nice way", "Bars are a 'show
cores bars' option", "Mockup first". The processor in a card of its own,
its name split by `pulse.lua` for About and neofetch too; a graph a core
with its number, speed and share; each core's bar behind "Show each core's
bar" in the dots' menu, off by default. Drawn as `docs/monitor.html`;
**agreed the same evening**: "mockup is perfect". And his question, "what
if the processor has 16 cores?" - answered in the drawing, after 6h: the
window never taller than the screen; four across at 84 tall up to 8 cores,
at 60 from 9 to 16 (fits 1280x720), eight across in a window twice as wide
from 17 to 32, and past 32 one graph for the machine with a graph a core
one choice away; the bars, when shown above 8, in two columns. **Built 11
October** (`testing.md` 18.549); each core's speed shows where the processor
says it (18.548), which the M700 and the T14 will, and QEMU does not. The speed comes from the measurement above, so the
two land together.

**A sandbox's clock** - found building X2, 13 October 2026: a guest reads
its date from the monitor - a fixed 1 January 2026 on a PC's RTC, nothing
on ARM - so a sandbox's `date`, and anything that checks a certificate,
is wrong. **The PC's done, 0.11.205** (`testing.md` 18.599): the setup
carries `/Devices/clock`'s time and the RTC answers it. **Left: ARM**, a
PL031 in the device tree answering the same.

**Monitor: the processor's features** - Diego, 13 October 2026: "can we add
the CPU features to the CPU monitor app below the processors count and
speed", "like VT-X, SSE, etc that shows all the features and capabilities
of the cpu". In the processor's card, under its count and speed: what it
can do, read from CPUID on a PC and the ID registers on ARM - which the
kernel already reads raw for `sysinfo` (`CPU_RAW_*`) - grouped (vector:
SSE to AVX-512, NEON, SVE; virtualization: VT-x and what its firmware
decided, EL2; security: AES, SHA, RDRAND, SMEP, SMAP; and the rest), each
named as a person knows it. Decoding the words is a small kit, since About
and neofetch want the same list. A change to an agreed window, so drawn in
`docs/monitor.html` first and agreed before it is built. **Drawn 13
October** (`docs/monitor.html`, *The processor's features*), and made
smaller at his word - "too big", "It's just one row of features", "It's a
almost subtitle kind of thing": one quiet line under the count and the
clock, `VT-x on · SSE4.2 · AVX2 · FMA · AES-NI · RDRAND`, the
virtualization in green when on. Nothing new in the kernel - every name is
in `sysinfo.cpu_raw` and `sysinfo.virt` already - and the names in
`pulse.lua` beside the processor's name. **And the card condensed** with
it ("25% less tall and more condensed"): the maker beside the model, a
smaller die and type, less padding - 83 points from 116 in the drawing.
**Agreed ("Perfect") and built 0.11.206** (`testing.md` 18.600).

**Mail: always show a sender's pictures** - Diego, 10 October 2026: "mail
app needs a way to set 'always show images from this sender' somehere
because i cant click load images for every email". A choice beside Load
images, kept per sender with Mail's settings. **Built 12 October**
(`testing.md` 18.553): Always from This Sender beside Load Pictures. Taking
a sender back off the list is for Mail's settings when it has a page.

**The network at full speed, then files to and from the Mac by SMB** -
Diego, 10 October 2026: "why is the network slow?", "We need to make our
network fast", "Can we do a file transfer like ftp or scp to increase file
sending and receiving instead of using telnet for that?" - and yes to the
order: the network first, aiming at 50 MB/s or more on the M700 where it
sends about 6 today (the sender woken once a tick, no window scaling,
out-of-order segments dropped, a 16 KB advertised window - each measured on
the M700 as it is changed); then **`smbd`** (`docs/sharing.md`, "the server
side"), pulled forward: chosen folders of `/Home` shared, the M700 announced
by mDNS, Finder and `smbclient` on the Mac reaching it, signed in with the
one account the Servers window sets. Telnet's `get` and `put` stop being how
files travel; and a Telnet session stuck sending must not lock out the next
one (it did, 10 October). An SSH server, to replace Telnet, is an idea.

**`x86-mdns` flakes** (found 11 October 2026): failed in three of four full
gates that day and once alone, then passed alone on the same image. When it
fails, Tracker has said nothing about its Network group within the desktop
boot's wait (`tools/run_mdns.py`, the last check). Find whether Tracker is
late or its group is never told, and fix that - not the wait.

**Three suites that fail under the gate's load and pass alone** (found the
night of 17-18 November 2026, across six full gates of the Liquid Glass
work, `testing.md` 18.878-18.884): `x86-film` three times - a stretch of
its AAC more than two steps from FFmpeg's reference, the first at 0.985 s;
`x86-profile` twice - 635 and 755 samples in about 4.2 s where about 1050
were due, the sampler starved rather than wrong; and `x86-ahci` twice - "no
command at the probe was ended by its interrupt", both waits nought, as if
the probe's command was answered before it was waited on. Each passed alone
straight after every time. Find what each is racing - not a longer wait.

**And `x86-xavier`, twice in 0.11.487's two prepush runs** (18 November,
under load, 37 of 37 alone straight after). The first run failed "Use the
fastest did not keep the fastest writer": Compare measured base at 110.7
tokens a second written and plain lower, and the server kept plain. The
second failed "the new conversation's answer is not the kit's" in
tiny-phi2.Q8_0, the same for its first sixteen tokens and different after.
**Not the loops**: `llm_answer --loops` (a flag added for this, in
0.11.488) gives plain and base the same bytes on the Mac's NEON and on
x86-64 through Rosetta, for both models, as the kit promises. So two things
to find: what Use the fastest compares when it chooses, which is not what
Compare printed; and what, timing-dependent, changes an answer after the
first sixteen tokens - a Compare still running when the conversation
begins, sharing the server's state, is the first suspect.

**Tracker's list view, made right** - Diego, on the M700, 10 October 2026:
"The tracker list view needs some work", "for big files the name overlaps
the size", "the columns are not resizable", "it needs more columns like
created at, modified at (Date time) fields". A name cut with an ellipsis at
its column's edge, never under the next; columns resized by dragging their
headings' edges, and kept per folder or for all; Created and Modified with
date and time for every folder (a share's Modified exists already, from the
server). Drawn first, beside `docs/tracker2.html`. **Drawn 12 October** in
`docs/tracker-list.html`, for Diego to agree: Name, Size, Kind, Modified,
Created; an edge dragged with a guide and the width, a double-click fits;
the headings' right-click shows and hides columns and chooses where widths
are kept - the same for every folder (recommended) or a folder its own, as
an attribute on it. The columns written once in the kit, Tracker first,
Processes and Mail after. Created kept as an attribute `diskfs` writes when
a file is made, so the disk's format does not change. **Agreed** - Diego, 12 October 2026:
"Tracker mockup is perfect". Built after Disk Monitor's first step.
**Built, 0.11.192** (`testing.md` 18.587, `ui.md` 16.29): `ui.columns` in
the kit and Tracker's list on it - names cut at their own edge, edges
dragged with a guide and fitted by a double-click, the headings' menu, the
widths in Tracker's settings or on a folder that keeps its own, Modified
for every folder on the disk, and Created where it is kept, else Modified
in grey. Tracker opens 1060 wide, which holds the five columns as drawn.
**Left**:
- ~~Created on `/Home`~~ - **done, 0.11.199**: Diego, 13 October, "Do the
  created_at, modified_at change to the file system". kfs version 2 keeps
  when a node was made in the inode's unused link-count word, at no cost; a
  version 1 disk is upgraded by its superblock alone (`diskfs.md`, *Version
  2*). Files from before show their Modified, in grey.
- **The pointer's shape over an edge** - a two-way arrow needs the window
  manager to take a shape from an application, which it cannot yet.
- ~~Processes and Mail onto `ui.columns`~~ - **Processes moved, 0.11.194**
  (`ui.md` 16.29), the kit gaining a column that fills and Processes'
  heading rule for every list. **Mail is not a list of columns** - each
  message is a three-line card with no headings - so it stays as it is.
- Added and Location, the drawing's extra columns - nothing records when a
  file arrived in a folder, and a search's results have no list of their
  own yet.

**Wallpapers: a folder, any picture, and seen before chosen** - Diego, 10
October 2026, asking where Preferences finds its list (`settings.wallpapers`:
the pictures at the top of `/Home` and the image's photographs, nothing in a
folder - so the ones he copied into Downloads were never offered): "yes to
/home/wallpapers and yes to choose a picture", "yes to small preview of the
picture is great as now is impossible to tell which is which. we can do like
a carrousel of cards of thumbnails of the images in /home/wallpapers and the
ones added by the user". So `/Home/Wallpapers`, in Tracker's places beside
Photos; Choose a picture... through the Open window; and the Wallpaper row
a carousel of thumbnail cards - the folder's, the image's photographs, and
any chosen from elsewhere. Drawn first. **Drawn 12 October** in
`docs/wallpapers.html`, for Diego to agree: the Appearance page's Wallpaper
card - None, the folder's newest first, the carried photographs, Choose a
picture... as the last card and a button that is always there - one click
setting it at once; the Open window filtered to pictures, and a picture
chosen from elsewhere copied into `/Home/Wallpapers` so the folder is the
whole list. Thumbnails made once at the size drawn; the row a kit piece,
`ui.carousel`. **Drawn and agreed** -
`docs/wallpapers.html`; Diego, 12 October 2026: "Wallpapers mockup is
perfect". Built after Tracker's list view. **Built, 0.11.195**
(`testing.md` 18.589, `ui.md` 16.30): `/Home/Wallpapers` made at boot and in
Tracker's places beside Photos; `settings.wallpapers` reading it, newest
first; Preferences' Wallpaper row a `ui.carousel` of thumbnails - None, the
folder's, the twelve carried, Choose a picture... - with the button at the
row's right; Choose a picture... the Open window, pictures only, from
Photos, its button "Use as wallpaper", and the picture copied into the
folder. **Two departures from the drawing, both for the desktop's sake**:
the thumbnails are made in Preferences, not by the window manager - a kit
window draws itself (D2), and a decode in the window manager stops it
composing - and the libc now gives a wholly free arena of a megabyte or more
back to the kernel, without which a process that decoded a large picture
kept its size for good. Nothing of the drawing is left: a picture dropped
on the Wallpapers place in Tracker is Tracker's ordinary copy, and is in the
row the next time Preferences opens.

**The bar at the bottom by default, and Processor Cores gone** - Diego, 12
October 2026: "by default the bottom bar should be in the bottom setting,
not top and floating", and "also remove the processor cores app which is
useless now". The Deskbar starts as a dock at the bottom the whole width
unless Appearance says otherwise; Processor Cores (`cores.lua`) is removed,
with what only it used - `pulse.lua`'s panel and the kit's `ui.leds` -
Monitor showing every core better since its refresh.

**The processor's temperature and power limit, read** - Diego, 12 October
2026, after the M700's turbo lasted a burst and settled at base under a
render ("it might be the cooling at work"): "yes read the temperature and
power limit". Each core's temperature, the package's and its limit (TjMax),
whether it is held now by heat or by its power limit, the firmware's power
limits (PL1, its window, PL2), and the power drawn, from the energy counter
- in `clocks` and Monitor. Read only where the processor says the registers
are there: the thermal ones by CPUID, the power ones on Intel models known
to have them.
**Built in 0.11.166** (`testing.md` 18.559); seen on QEMU as "nothing
known", and to be measured on the M700 under a render.

**The meters in the UI kit, and one pair of colours** - Diego, 12 October
2026: "why are we changing the colr shemes for reading and writing in network
and disk? we should stick to a single color schemem for all reading/writing
in all monitoring apps", and "can we make those cpu, disk, network meters part
of the uikit so another app can make use of it?". So `ui.history` (a minute,
a column a sample) and `ui.meter_card` (a device's picture, name, facts and
its two rates) are kit pieces, and the theme carries `io_in` and `io_out` -
blue for coming in or read, orange for going out or written - for every
monitor and any application that shows a rate. Monitor's green and red stay:
they say whose time it was, not which way bytes went. Network Monitor's step
N2.

**Disk Monitor, an app** - Diego, 12 October 2026: "we will need to do
another app called Disk Monitor to moniutor input ouptput like we do for
network to show all devices and its input output bandwtudh, procesees using
io, etc". Every drive - the disk `/Home` is on, a stick, a share - with what
it is reading and writing now and over the last minute, totals, and which
programs are doing it. Network Monitor's sibling: the same graph
(`ui.history`), the same way of naming a caller (`SYS_SENDER`), and the disk
server's counters, which partly exist (`DISK_OP_DEVICE`: reads, writes,
bytes, the time they took, the cache's hits). Designed before it is built.
**Drawn and agreed the same day** (`docs/diskmonitor.html`; Diego: "mockup for
disk is perfect", and each drive drawn as what it is - an SSD, a USB stick,
a share, memory - not the network's port). Built after Network Monitor. **Its feature set,
architecture and diagram written** after Network Monitor was built
(`docs/diskmonitor.md`, `docs/diskmonitor-architecture.png`): one door for
every drive - `.device` and `.programs` under its path - answered by
`diskfs` and `smbfs` as now and by the drive server and `ramfs` new; steps
D1 (every drive counts), D2 (which programs, `diskstat`), D3 (the window).

**A Git client for Kosmos** - Diego, 12 October 2026: "lets add git to the
roadmap. we need a git client for kosmos." To clone, pull, commit and push a
repository from Kosmos itself - the IDE's projects and Kosmos's own source
among them - over HTTPS, which the TLS Kit already speaks. Not queued; when
its turn comes, a design first: what a person can do (at the prompt, and in
the IDE), and what it is made of - the object store, packfiles and their
deltas (zlib, which the compression kit has), the smart HTTP protocol, and
which of it is C (hashing and inflating packs are loops over bytes) and
which Lua. Whether to port libgit2 or write Kosmos's own is the first
question it answers.

**A Notes app** - Diego, 12 October 2026: "add to the roadmap: Notes app",
with a picture of macOS Notes beside it: notes in a list on the left,
pinned ones first, then grouped by when they were last changed (Today,
Previous 7 Days, Previous 30 Days, by month), each with its title, its time
and the start of its text; the note being written on the right, with its
date above it; a search field; and a menu for the note - pin, lock, find in
the note, move to a folder, delete - with checklists, tables and attachments
in its toolbar. Not queued. When its turn comes it is designed first (a
feature set, a mockup, an architecture and its diagram, `CLAUDE.md`), and
the first question that design asks is what already supplies it: the text
editing is the UI kit's editor, a note's rich text may be Kosmos Write's
document kit (`docs/write.md`), and a locked note's encryption is the Crypto
Kit's - the Passwords app's vault is the nearest thing that exists.

**Kosmos packages (was "Kosmos App Store")** - Diego, 12 October 2026, asking that the M700 fetch
Doom, Quake, the SNES and the developer files from the Mac when it needs
them rather than have them pushed after every netboot: "perhaps add a
program in kosmos that requests those from the mac as needed?", "like a app
store kind of thing?", "Kosmos App Store?". The first brick now: the Mac
serves each build's installed applications and developer files over HTTP
beside the netboot, and a program, `install`, fetches one by name and puts
it in place (`install apps`, `install developer`) - on demand ("i need them
on demand"). **Packages**, each installable thing one - "where we show all
available packages", "and we can install them on demand": the server keeps
an index of them, `install` alone lists it, `install doom` installs one.
**Not "App Store"** - Diego, the same day: "i think app store is very
apple, so we need a new name like 'Install Packages'? or something like that
where we can see all installed packages, remove them, install new ones,
update packages to new versions", "and packages might have dependencies?",
"like an APT package system?" - and, asked what a package is, "a zip file
containing an app with a manifest on what the app is? its files and where
are they located?". So: **a package carries its manifest** (what it is,
the build and protocol stamp it is for, its files and where they go, what it
needs, what it depends on), generated from an application's own header
rather than typed again; the server's index is built from the manifests;
and the system is APT's shape - install with dependencies, remove exactly
what was installed, update everything newer. Proposed names, for Diego:
the application **Packages**, the program **`pkg`** (`install` kept as its
short form). **Drawn and agreed** (`docs/packages.html`; Diego, 12
October: "Mockup is perfect") - the application Packages and the program
`pkg`, as drawn; its feature set, architecture and diagram before its code,
next after Disk Monitor (Diego: "Finish disk monitor and then packages"). The window over that: what there is, what is
installed and at which build, Install and Update. A design first - feature
set, mockup, architecture, diagram - when its turn comes.
**And installed applications updated at boot - AGREED on 22 November 2026**
(Diego: "yes, make it update apps automatically at boot", after Quake III
would not start on the M700: its copy was 0.12.66's, built for other
protocols, and nobody had run `install` after the netboot). `docs/packages.md`
P5: a boot that names a package server runs `pkg update --at-boot` in the
background. It waits for the server, then replaces every installed package
whose files differ from the ones offered, and says so in a notification.
**Built in 0.12.81** (`testing.md` 18.1000).
**And an application that does not start says why, in a window - AGREED on
22 November 2026** (Diego, after Flight would not open on the M700 either:
"and also it does not say why", "we should show a window with the error
message for me to understand why is not working"). Today the Deskbar's
button reads "did not start" for a moment, and the reason - "quake3 was
built for another Kosmos ... build it again" - goes only to the log. Instead,
a small window in Astra's look: the application's icon and name, what went
wrong in a person's words, the system's own words beneath for a report, and
what to do about it as a button where there is one. For an application made
for other protocols the button is **Update**, which runs `pkg install` for
it and opens it when that finishes. Drawn first (`docs/launchfail.html`). **Built in 0.12.116** (`testing.md` 18.1033).
**And which protocols an installed application must match - ASKED on 22
November** (Diego: "but what if the protocols that quake 3 arena uses,
change in version but not in functionality? why we need to rebuild the
quake 3 binary?"). Today the stamp is one hash over the text of every
protocol header, so a comment, or a header the application never uses,
refuses it. The options are in `docs/packages.md`, *The stamp*. **Held on
22 November** (Diego: "not sure, lets discuss this later and hold any
changes for now"): nothing about the stamp changes until it is discussed.
**Install on request - AGREED on 27 November 2026** (Diego, asked whether
JetSki should be in the system image and then deciding against it: "lets
not bundle jetski into system image", "but what we need to do is have our
package manager in kosmos be able to install apps easily upon requesting
them", "so i might have the jetski icon but its not really installed (we
might need to add a marker to it like a small arrow that needs to be
downloaded) so upon clicking it will download from the packages server the
first time and so the experience becomes seamless"). So an application the
package server offers and this machine does not have is shown where an
installed one is: the Deskbar menu, the launcher pad, the dock and Tracker's
`/Kosmos/Apps`, with its own icon and a small download arrow on it. A click
installs it, with what it depends on (JetSki brings WebKit), and the
icon shows the download as it goes. When the install finishes, the
application opens: one click, as for anything installed. A copy made for
other protocols takes the same path, which is `launchfail.html`'s Update
without the window. The window comes only when it cannot work: there is no
server, the download failed, or the copy does not match. Drawn first
(`docs/onrequest.html`), designed in `docs/packages.md` as P6. **And the
boot's update made to keep asking** - on 27 November `systemapps` asked the
Mac once, 5 s into the boot, found nothing listening, and gave up for the
whole boot, which is why the M700 kept JetSki 0.12.105 and refused it:
it waits for the server as it waits for an address, and `make netboot`
starts the package server with the boot server. **Built in 0.12.114**
(Diego: "yes build it as drawn"; `testing.md` 18.1032): all of it but the
failure window, which waits for `launchfail.html` to be built - a failure
is said on the Deskbar's button meanwhile. **Seen working on the M700 in
0.12.115**: JetSki, removed, clicked in the Kosmos menu, brought with
WebKit and opened. **And in 0.12.116** (`testing.md` 18.1033): the
failure window, `launchfail.html`, built for every start a person asked
for - this one's failures among them - and the race between an install
`systemapps` is making and one a click asks for, of the same package,
closed: one waits for the other.

**`x86-film-load` runs dry on a busy host** (seen 27 and 28 November 2026,
`testing.md` 18.1033 and 18.1036's gates). "the kit's input ran dry 1
times" in four seconds under the four display-band spinners, while the
whole gate runs beside it, and once alone on a host still settling from it
(load average 8.9); it passes alone on a quiet host. A suite that fails on
its host's load is a suite to fix, not to rerun: find whether it measures
the kit or the Mac - its worst pass was 9.9 ms against a 23.2 ms device -
and make it wait for the thing rather than for the host.
**`x86-player` the same way** (0.12.120's and 0.12.121's gates, 28
November): "the tone breaks 0.9345 s in", a break in the album as heard,
under the whole gate both times and passing alone both times. Two sound
suites failing only under the gate's load is one question - whether the
guest's sound, or the host's QEMU, is starved - and it is asked once, for
both. **And `x86-usb-3`** in 0.12.122's gate (18.1039): "QEMU handed the
speaker's TDs back late 6 times, the longest 109 ms". It failed again on
the gate's own retry and passed alone. Its message already says it is the
host, which makes it the third suite asking the same question.

**A VPN - AGREED on 28 November 2026** (Diego: "How hard is to implement a
VPN client for kosmos?", then "Write the VPN design", and "Go head with
your recommendations"). `docs/vpn.md` (feature set, architecture, steps V1-V6, seven
decisions, each with a recommendation), `docs/vpn.html` (Network's VPN
page, adding one, the Deskbar's key, the blocked state, `vpn` at the
prompt) and `docs/vpn-architecture.png`. WireGuard only: `wgd`, a process
the stack treats as a second interface `tun0`, the protocol a kit of its
own with no I/O, BLAKE2s and HChaCha20 added to the Crypto Kit, the
private key behind a keyring door `vpn`. The large step is V3, the stack
learning two interfaces and a route table. Every recommendation agreed,
decision 8 among them: a provider's server list later, Mullvad first. Built
in order. **V1 built, 0.12.120** (`testing.md` 18.1037): the ChaCha20-
Poly1305 AEAD, HChaCha20, XChaCha20-Poly1305, BLAKE2s, HMAC-BLAKE2s and
HKDF-BLAKE2s in the Crypto Kit, held to Wycheproof and `hashlib`. **V2
built, 0.12.121** (18.1038): the WireGuard Kit, held to wireguard-go both
ways, and ChaCha20 on the vector unit. **V3 built, 0.12.122** (18.1039):
`tun0` beside the card, a route table in front of `next_hop`, the server's
own address through the card always, the source address, the MSS and DNS
following the route, and the kill switch. It also fixed a SYN-ACK that was
never resent once its timer ran out. **V4 built, 0.12.123** (18.1040):
`wgd`, `/Network/VPN`, the keyring's `vpn` door, `vpn` at the prompt, and
`x86-vpn` against wireguard-go - a page, a name and a megabyte through the
tunnel at 9.4 MB/s under TCG, nothing around it on the wire. What V3 owed
is paid: `NET_OP_TUN` behind a door only `wgd` is handed, and a life line
that takes a tunnel down with its opener. **V5 built, 0.12.124**
(18.1041): Network's VPN page, *Add from file* and *New*, the key in the
Deskbar, the dock and the menu bar, `vpn` at the prompt, and `wgconf.lua`;
`x86-vpnwin` drives the window by each control's name. **V6 built,
0.12.125** (18.1042): the stack held without a tunnel (`NET_OP_TUN_HOLD`),
the life line made to work and tested, the VPN that was on on again at
boot, and the network changing under it carried by WireGuard's roaming.
Still owed:
- the rate on the M700, at a gigabit - a netboot, Diego's to start;
- ~~`vpn` at the prompt's own suite~~ - 0.12.126 (18.1043);
- `wgd` restarted when it dies (*Servers and drivers restarted*): **done
  in 0.12.135** - init starts it again and it brings back the VPN that was
  on, held throughout (`docs/restart.md`, step 4).

**JetSki's private mode - ASKED on 27 November 2026** (Diego: "after this
we need jetski to have a private mode for safe and anonymouse browsing").
A private window keeps nothing once it closes - no history, cookies, cache,
site data, form entries or downloads list - and is marked as private. To be
designed first, as every change to an application's windows is: what
"anonymous" covers beyond keeping nothing (third-party cookies already
refused, `docs/adblock.md`; trackers blocked; a fingerprint kept plain), and
how WebKit's ephemeral website data store is reached from JetSki's
processes. **Designed the same day, and agreed - every recommendation** (Diego: "agreed with all your recommendations, build P1"): `docs/private.md`
(feature set, architecture, steps P1-P5 and six decisions, each with a
recommendation), `docs/private.html` (the window), and
`docs/private-architecture.png`. A private window is a JetSki process of its
own on a non-persistent WebKit data store, its network process not handed
`/Home`; tracking protection at its strongest, with `adblock.md` B3 built
for it; Tor in a sandbox only if chosen (P5).
**P1 built, 0.12.117** (`testing.md` 18.1034): a private window keeps
nothing - `x86-private` finds none of a private page's cookie, storage,
history or tabs on `/Home`'s disk - and its network process is handed no
`/Home`. **P2 built, 0.12.118** (18.1035): *New private window* in
JetSki's menu, Control-Shift-N, *Open link in a private window*, a private
start page saying what is and is not kept, a *JetSki Private* launcher,
and the mask on its Deskbar button - a window's `badge`, which `wm` hands
the Deskbar. **P3 built, 0.12.119** (18.1036): third parties' cookies
refused in every window (`adblock.md` B3), a site allowed them from the
shield, a private window allowing no site past blocking or cookies, and
`Sec-GPC` and `DNT` from a private window (WebKit patch 0047). **Next,
P4**: a plainer fingerprint.

**Applications keep their state when closed, as on a phone** - Diego, 12
October 2026: "what if all apps in kosmos have a state like apps do on
mobile that upon closing that state is saved to disk and then when opening
again is restored?" - and, the same day, "saving application state is not
urgent, so we can leave that for the roadmap". The kit already knows each
window's size and place and every control's value (the same tree
Automations publishes by name), so it could keep those for every
application without its author writing anything, and an application add
what is its own - an open document, a place in a list. Not queued; a design
first when its turn comes.

**Automations, an app** - Diego, 12 October 2026: "It's a new app that
allows us to automate certain tasks in Kosmos, like open an app, send an
email, check a website, copy a file. So let's design an app called
Automations, which is intended for a user like me to automate certain tasks
in the OS. I'm basing my premise that every app is scriptable, meaning we
can press a button, we can click an item, we can do whatever we want right
now with the UI kit, right? From a script." **The premise is half true
today**: every `ui.window` publishes itself at `/Running/<name>` - title,
place and size, read and written like files (`docs/beos.md`, "a scripting
architecture") - and only the Deskbar and Music publish more; a control
cannot be pressed, nor a menu item chosen nor a row clicked, from a script.
So the first piece is the kit's: **every control published by name**, as
BeOS's hooks were, so that any application is scriptable without its author
writing anything; then the system's own verbs (open, send mail, fetch, copy,
notify) beside them; then the app that strings them together, on a trigger.
Designed before it is built: feature set, mockup, architecture, diagram.
**Drawn the same day**, for Diego to agree: `docs/automations.md`,
`docs/automations.html`, `docs/automations-architecture.png` - steps A1
(every control published by name, the kit's) to A5 (consent).
**Agreed, with scripts** - Diego, the same day: "The design is right for
automations. What I would add is a way to script those automations via Lua
scripts as well", "like we do with Cafesa 3D", "a script that automates
things and a script that you can use to open programs, click buttons, open
menus". So an automation is cards or a Lua script handed `auto` - the same
verbs - and nothing else, run as a process of its own; cards can be copied
as a script; and `automate.lua` is how any program drives an application
by its controls' names. Step A6.
**A1 built, 0.11.218** (`testing.md` 18.613): every window answers
`/Running/<name>/controls` - its kinds, each kind's labels, and each
control read, written and pressed by name, with the handler a click calls.
`x86-controls` presses 7 × 6 = on Calculator and reads 42, and chooses the
Text Editor's Find and replace from its dots' menu. Left for later in A1's
own terms: addresses by a card's heading, and the consent that A5 adds.
**A2 built, 0.11.220** (`testing.md` 18.615): `automate.lua`, the verbs,
and `automate` at the prompt runs one; `mailout.lua` the Outbox's one door,
Mail's composer its first user. **Found on the way and wanted next - A1b,
windows that draw themselves name their controls**: Mail, Groove, Paint,
Cafesa3D and Maps draw their buttons as pixels, so they publish nothing and
`mail:press("Send")` cannot work yet. Each says what it drew, as
Calculator's keys do (`control`, `label`, `press`), Mail first.
**A1b, Mail, built 0.11.221** (`testing.md` 18.616): a window that draws
itself says what its controls are - `win:publish_controls(fn)`, entries as
`controls()` lists them - and Mail is the first: its header's buttons by
what they do (`button/Reply`, `button/New Message`, `button/Get Mail`),
disabled as a click would find them, the dots' menu as `menu/more/...`, and
`field/Search`. The click and the published press run one function each.
**The composer by name, 0.11.222** (`testing.md` 18.617): To, Cc, Bcc,
Subject, Message and Send - a mail written and sent from a script through
the window, as the design's example has it. **Left in A1b**: Mail's message
list and mailboxes as lists; then Groove, Paint, Cafesa3D and Maps.
**A3 built, 0.11.223** (`testing.md` 18.618): automations as files in
`/Home/Automations`, `autod` running them on a time, every so many
minutes, Kosmos starting, a file appearing, a drive arriving or by hand,
with their history. **Left for A3b**: a mail arriving as a trigger -
`maild` telling `autod` - and `.automation` a file type Tracker knows,
which A4's window brings.
**A4 built, 0.11.224** (`testing.md` 18.619): the Automations window as
drawn, its controls published so `automate` drives it as it drives Mail.
**The `.automation` file type, 0.11.225** (18.620): Tracker opens one with
Automations, which runs it.
**Mail as a trigger, 0.11.226** (`testing.md` 18.621): `maild` writes what
arrived to `/Temporary/maild/arrived` (`mailarrived.lua`, the one door) and
`autod` reads it on its five-second look. Diego, 14 October 2026, choosing
a file over a call: "Your recommendations are ok", and then, asked why not
publish and subscribe: "Go ahead with files And then we will design
pulses".

**Pulses - one-way messages in Nebula, to be designed** (Diego, 14 October
2026). Nebula's IPC is call and reply only, so a publisher that calls
waits on its subscriber, and a subscriber that holds a call cannot answer
anything else. QNX's answer is the pulse: a small fixed message queued on
an endpoint without the sender waiting, received by the same receive as a
request. It is what a real publish and subscribe needs - `maild` telling
`autod`, `autod` told of a folder's change instead of looking, the Deskbar
and Monitor told instead of asking on a clock - and it is a kernel
addition: a bounded queue an endpoint, a syscall, no heap. **Designed in
`docs/pulses.md`; QNX's shape chosen** (Diego: "Qnx sounds better"); then
`mailarrived.lua` is the one file the mail trigger changes. **And Tracker
live** - Diego: "Will this allow then tracker so see filesystem changes in
real time?" - yes, P4: a folder's server pulses through the window
manager, and Tracker, Open/Save and the desktop show a new file at once.

**Network Monitor, an app** - Diego, 12 October 2026: "i realizsed we need
network monitor app as well to see network input and output". What goes in
and out, now and over the last minute, as Monitor shows the processors: the
rates in and out, a graph of each, totals since the machine started,
packets and what was dropped, and which programs' connections the traffic
is. Nothing counts it today - the network server reports addresses and no
bytes - so the server counts, per connection and in total, and answers a
new request in a declared shape. Designed before it is built: its feature
set, mockup, architecture and diagram. **Drawn and agreed the same day**
(`docs/netmonitor.html`; Diego: "mockup is perfect! go ahead and build it").
**Built in 0.11.167 to 0.11.169** (`testing.md` 18.560 to 18.562): the
server's counts and `netstat`, the meters in the kit, and the window
(`wm netmon`). Left, each a step of its own:
- **the link's speed** on the card ("1 Gb/s, full duplex" in the drawing):
  neither the stack nor the driver protocol (`ethproto.h`) carries it; a
  field in the driver's reply, read from the card's status register;
- **what the card dropped**, beside what the stack did: a counter in the
  same reply;
- **a short connection's bytes**: one opened and closed between two
  readings is never listed, so a program fetching a page a connection at a
  time reads below the machine's total - the server could keep a closed
  connection's counts for one reading more;
- **a name for an address** where the machine knows one (mDNS, DNS answers
  it has seen), as the drawing has `studio.local:445`.

**Nebula's own memory in Processes** - Diego, 10 October 2026: "why does
the kernel does not show any memory consumption in processes?". Its row is
made up by Processes, and Nebula reports only the machine's total and free
pages; what it holds for itself - its image, page tables, stacks, the pools
of threads and endpoints - is counted by nobody. The kernel counts the pages
it takes for itself and says so beside total and free; the row shows it.
**Built 12 October** (`testing.md` 18.555): about 62 MB under QEMU, most of
it the image.

**An ended background program collected** - Diego, 10 October 2026: "there
is a ready.lua process in the process viewer app that says 'gone'". A
process that ends keeps its slot until its parent collects its exit code;
`ready`'s parent is the boot shell, which is waiting for the desktop and
collects nothing until a command is typed - so a program started in the
background at boot is "gone" for as long as the desktop runs. The shell
collects its background children while a foreground one runs.
**Reproduced 12 October** (a boot with `opt/kosmos/ready`: `ready`, the
shell's child, "gone" 15 s after the desktop): the shell is not in its
`sys.wait()` at all - a foreground program's runner answers the shell's
`sys.call` only when the program ends, and the desktop never ends, so the
shell spends the session inside that call. **Two ways to fix it, Diego's to
choose**, because the first changes how a program's error reaches the
console: (1) the runner answers at once for every program, as it does for a
background one, and the shell waits for its child by id with `sys.wait()`,
collecting any other child that ends meanwhile - a program's error then
printed by its runner, as a background program's is; (2) a background
program spawned with init as its parent (a spawn flag), which collects its
children already - a small kernel change, the shell's foreground path
untouched. Recommended: (1), one way a program is waited for.

**The Scheduler: its policy changeable again, a game mode, and a window
that explains** - Diego, 11 October 2026: "I cant change the scheduler
policy any more", "i want to add a new policy that is 'game mode' that
prioritizes single threaded apps like games. You need to investigate what is
the best scheduler for this", "the app is very raw. it should be redesigned
to better explain what it does, how changing the scheduler affects
performance and responsiveness, and else in a visual way", "mockup first".
- **The policy refused since 0.10.22**: `sched_switch_to` says no once more
  than one processor schedules, and every machine has run four or more
  since spreading became the default; the window only said "could not".
  Diego: "perhaps changing policy needs a restart of the machine?", "i
  dont care if it changes it on real time", "it just might need a reboot" -
  so the policy is chosen in the window, kept as a setting and applied when
  Kosmos starts, with Restart now beside it. Game mode, being Balanced with
  a band and a core given to one application, turns on and off at once.
- **G4 built 14 October (0.11.217)**: a core of its own while the game is
  in front - the least busy but zero, kept from new threads, everybody
  else's asked off it; Nebula moves a thread for the first time, only as it
  blocks (`testing.md` 18.612). Next: G5, 1000 Hz while a game plays,
  measured on the M700.
- **G3 built 14 October (0.11.216)**: game mode for one application - its
  `kosmos: kind` a game or an emulator, Super+G for the one in front, or
  chosen on the Scheduler's card - its normal threads in the game band
  while it is in front, under a second's budget, and a notification as it
  starts and ends (`testing.md` 18.611). Next: G4, a core of its own.
- **G2 built 14 October (0.11.215)**: the window as drawn - the modes as
  cards, who ran on each core over two seconds, the bands as a ladder, a
  turn and what it trades, switches a second and the keys' longest wait
  (`testing.md` 18.610). Next: G3, game mode.
- **G1 built 13 October (0.11.214)**: the policy changes on every core,
  live - each core changes over by itself at its next tick - and is kept
  by name and put back by the window manager at every start
  (`scheduling.lua`, `testing.md` 18.609).
- **Drawn and agreed, 11 October** ("Perfect"): `docs/scheduler.html`, with
  the investigation's recommendations taken - game mode for the
  application in front that is marked a game or chosen in the window; its
  normal threads moved off its core once when game mode starts; 1000 Hz
  while a game plays, measured first. Steps G1-G5 (`docs/scheduler.md`).
- **Per application** (Diego, 11 October: "Let's do per app game mode
  yes"): a game says so in its header (`kosmos: game`); **Super+G** gives
  game mode to the application in front, game or not, and takes it away; a
  notification says when it starts and ends; and the Scheduler asks which
  application - "an audio production app ... I want a full core for me and
  better responsiveness".
- **Game mode**: researched and written for Diego to decide, beside the
  window's mockup (`docs/scheduler.md`, `docs/scheduler.html`).
- **A core left idle by placement** - Diego, 12 October 2026, Monitor
  beside a Cafesa3D render on the M700: "why core 3 is not being used".
  The 3D kit starts a worker per processor, eight, in one loop, and each is
  placed where the fewest threads want to run at the instant it is made;
  something running on core 3 at that instant put two workers on another
  core, and a thread never moves - so one core did two workers' share and
  core 3 none for the whole render (`testing.md` 18.563). The general
  answer is the one `place_new_thread` names, moving a thread, which is
  this work's to weigh; a narrower one is a kit placing a set of workers
  one a core on purpose. **Diego chose both** - the narrow one now,
  migration with the Scheduler: the 3D Kit's workers ask for a core each
  since 0.11.171 (`THREAD_START_ON`, `testing.md` 18.564). Why a thread
  does not move today is `docs/smp.md`'s: a fixed home lets IPC release its
  lock before the switch, and keeps lazily saved FP registers on their core.
- **`x86-mdns` fails in every gate since 0.11.168** (`testing.md` 18.564),
  at about 143 s where it takes 30 alone: "Tracker's Network group did not
  list Studio". 0.11.168 moved Monitor's meters into `ui.lua`, which
  Tracker draws with; whether that is the cause or the gate's load is the
  first question.
- **`smp: a new thread avoids a loaded core` is intermittent** (`testing.md`
  18.564): it needs every other core free of ready threads at the instant
  it places one, and fails about one run in five alone; the question wants
  asking in a way that does not depend on that instant.

**Bugs found on the M700, 10 October 2026, to fix first:**
- **Print Screen's pictures shown black** - "printi screen saves a black
  image, not the actual screenshot. that worked in the past". The files are
  right - one fetched from the M700 is the whole desktop - so it is the
  viewer, Photo or the notification that opens it, that draws them black.
- **A window being resized shows its old picture stretched** for a moment
  before it draws at the new size - "it looks that the app streches to the
  new dimensions and then redraws in the new size which looks weird".

**The app switcher, Alt+Tab** - Diego, 10 October 2026: "lets add alt+tab
app switching like macos and windows to the queue for today", with macOS's
switcher as the picture of it, and "first mockup before coding". Then:
"we can do super+tab to show the app switcher and alt+tab cicle windows as
today". So **Super+Tab**, held, brings up a translucent rounded panel in the
middle of the screen with one large icon for each running application, in
the order they were last used, the current one highlighted and its name
under it; Tab moves forward, Shift+Tab back, and letting go of Super brings
that application's windows to the front. **Alt+Tab** steps through the open
windows with nothing shown, which is what Super+Tab does today. Drawn as `docs/switcher.html` and agreed before any
code; the window manager owns it, since the keys are the system's.
**Agreed as drawn, 10 October** ("All mockups are perfect"): applications in
the order last used; Q quits the lit one while it shows; the down arrow's row
of windows built with it. **Built the same day** (0.11.128, `testing.md` 18.523):
`user/lib/wm/switcher.lua`, held by `x86-switcher`.

**Diego's order, 4 October 2026**: "Then do notifications system", "Then
finish storage in C", "Then kosmos write" - so **Notifications** (below),
then storage, then **Kosmos Write** from its drawing, whose four questions
are his before its code. **Storage in C was already finished** - the disk
server on 29 September and `diskfs` step 4 on 1 October (`docs/diskfs.md`,
`testing.md` 18.337) - and was offered to him as still to do from a line in
`state.md` that had not been brought up to date. What is left of *storage at
full speed* is speed itself, below: the M700's stick reads 32 MB/s on a USB
3 port (`make m700`, 3 October). Asked of him which he meant.

**Nothing waits on hardware, and nothing on the desktop waits on a
server.** Diego, 2 October 2026, after 0.10.203 on the M700 sat with its
Deskbar blank for 23 seconds, its menu deaf and a processor at a hundred
per cent - the card's driver waiting for an I219 that never sent, the
network stack waiting on the driver, and the Deskbar and `neofetch`
waiting on the stack: "all that needs to be programmed async so it does
not wait or hang waiting for network or anything" (`testing.md` 18.345).

1. **BUILT the same day** (18.345): the Intel card's driver never waits for
   its card - confirmations collected afterwards, a full ring refusing the
   frame, a frame kept a second said in the log with the transmitter's
   registers; the window manager's sleep rounded up, so a window polling
   every tick no longer spins it; the Deskbar asking its indicators on its
   own second and drawing only what it heard.
2. **The xHCI driver's bulk transfers, the same way.** The USB Ethernet
   adapter's frames wait in `bulk` for the transfer to finish, inside the
   one process that serves the keyboard, the mouse and `/Home` - an
   adapter that stops answering stops all of them. Submitted, and collected
   from the event ring when the controller says, as the keyboard's and the
   mouse's interrupt transfers already are. The stick's blocks after,
   since `/Home` waits for those by its nature; what must not wait is
   everything else the process serves.
3. **A call with a deadline**: `SYS_CALL` with a timeout, BeOS's
   `SendMessage` with a reply timeout, so a window can ask any server and be
   sure of an answer or a refusal in bounded time - and a server that never
   answers cannot hold whoever asked. The Deskbar's indicators then use it,
   and a window that waits is a window that chose to.
4. **An audit**: every server and driver for a wait on hardware or on
   another process inside a request; every window for a call in its draw
   or its click.
   **Found already, 3 October**: the browser on the M700 (0.10.207) stopped
   collecting its events - "Browser - Kosmos is not collecting its events;
   dropped a mouse move ... 100" - while it waited for wikipedia.org, whose
   name's answer could not arrive (the I219 was still working from the
   firmware's ring, 18.353). A load is meant to be walked away from
   (18.332); one step of it still blocks.
5. **The M700's I219 itself**: the next stick's log says what the
   transmitter is doing (TCTL, TDH against TDT, TXDCTL, CTRL, CTRL_EXT,
   STATUS), and the PCH datasheet and Linux's `e1000e` say what an I219
   needs that an 82574L does not. Until it sends, the M700 has no DHCP
   address and `telnetd` none to listen on.
   **Read on 2 October** (0.10.204: TCTL enabled, TDH 0 against TDT 1 -
   the card never read a descriptor) **and BUILT the same night**
   (`testing.md` 18.346): the I219 brought up as Linux's `e1000e` brings
   one up - first with no reset, then with its MAC reset if a frame to
   itself does not go out - and the log says which. Diego: "lets fix the
   network now on the m700".
   **DONE on 3 October, 0.10.213** (`testing.md` 18.347 to 18.353): it
   sent from 0.10.206, received from 0.10.207 - late, or not at all - and
   the cause was the firmware's receive ring, still in the card: taken
   without a reset, the I219 went on working from what it had fetched of
   it. Its MAC is now reset first, as `e1000e` always resets it, and the
   M700 took its address by DHCP, answered the Mac in half a millisecond,
   reached 8.8.8.8 in 15 and loaded Wikipedia in the browser ("wikipedia
   runs on the browser!", Diego).

**The M700 booted over the network from the Mac.** Diego, 2 October
2026, after three sticks for the I219: "is there any way we can simulate
the e1000 driver in qemu so i dont have to build sticks all the time?",
then "can you network boot the m700?" and "lets try network boot". QEMU
has no I219, so the fault cannot be simulated; what ends the sticks is
the M700's firmware, which drives the I219 itself and boots from the
network. So:

1. **The loader fetches its files over the network** when the firmware
   started it from there - the kernel image, its sums and the command
   line, by TFTP through the firmware's own network stack - and reads
   them from the stick as before when it started from a stick.
2. **`make netboot`** puts them where a boot server serves them, the
   command line naming the `/Home` of the stick in the M700, which stays
   plugged in and is written once.
3. **A boot server on the Mac**: `dnsmasq` in proxy mode - it answers only
   machines asking to boot, and hands out no addresses - started by Diego
   with `sudo`, since its ports are privileged.
4. **Held under QEMU**: OVMF boots the loader from QEMU's own TFTP the
   same way, in the gate.
5. Diego turns on UEFI network boot in the M700's setup, once.

   **1 to 4 BUILT the same night** (`testing.md` 18.348): the loader
   fetches by TFTP through the firmware's PXE, `make netboot` and
   `tools/netboot-serve.sh`, and `x86-netboot` in the gate - OVMF needed a
   virtio-rng device for its network stack to start. **The M700 booted
   0.10.206 this way the same night**: "it booted over network!" (Diego).
6. **Two faults its first boot found** (Diego: "i hadnt plug in the stick,
   and then i pluged in the stick after the network boot but it didnt mount
   as needd because the diagnose commmand will send a nil message"):
   - **A `/Home` stick plugged in after boot is never `/Home`.** The shell
     decides once, at boot: the disk server waits a bounded time for the
     named stick, and when it has not come `/Home` is moved into memory for
     the rest of the boot - so a stick plugged in later is never adopted.
     A stick the command line names should become `/Home` whenever it
     arrives.
     **Diego chose B on 3 October** of three ways put to him - A, wait for
     the stick with no `/Home` until then; B, memory until it comes, then
     the stick; C, say it and ask for a restart: "go with option B in the
     stick question". The desktop starts complete with `/Home` in memory;
     when the named stick arrives, the disk server switches `/Home` to it
     for every program, with no restart, and what was saved in memory
     before is dropped and said so in the log. After the M700's suite.
   - **`diagnose` says `nil`** where it should say why it could not save:
     `fs.write_from` returns nothing and no error when the server's answer
     carries no byte count, which the in-memory `/Home` does not give.

**Build, boot and test the M700 in a loop, from the Mac.** Diego, 2 October
2026, the M700 network-booting: "Once the network is established in the
m700 we will ve able to net boot the m700 with new builds automatically and
connect to it and issue commands over Telnet and also remote restart so we
can have a dynamic circle of build reboot test automatically". Most of it
exists - network boot (above), `telnetd` and `tools/kosmos_telnet.py` with
`run`, `get`, `put` and `push`, and restarting (`SYS_POWER`, the window
manager's `power`) - and what is missing is the joining:

1. **The M700 on the network in Kosmos** - the I219 sending (18.347) and
   receiving (18.349). **DONE on 3 October** (18.353): its MAC reset before
   it is used.
2. **Network first in the M700's boot order**, set once by Diego in its
   setup: with the Mac serving, every restart takes the newest build; with
   nothing served, the firmware falls through to the stick. **Done by
   Diego on 2 October.**
3. **`restart` at the prompt**, and `kosmos_telnet.py ADDRESS restart`,
   which restarts the machine and waits for it to come back - the
   connection closing, then `telnetd` answering again - and says which
   build answered.
   **`restart` BUILT on 3 October** (`testing.md` 18.352), with restart
   itself made to work on a PC - the FADT's reset register first, then
   0xCF9, the 8042 and a triple fault (Diego: "Right now only shutdown is
   done") - and `telnetd` waiting for its address instead of leaving.
   **The Mac's half BUILT the same day** (18.353): `kosmos_telnet.py
   192.168.1.40 restart` - "Kosmos 0.10.212 -> Kosmos 0.10.213, answering
   again after 59 s", the first turn of the loop, and 0.10.214 the second
   in 61.
4. **One command on the Mac** - build, `make netboot`, restart the M700,
   wait, check the version it runs, run the commands asked for (`log`,
   `diagnose`, `frames`, a suite), bring the output and the files back,
   and say plainly what failed: the machine not coming back in its time
   is a result too.
5. **What it cannot do**, said rather than discovered: a build that hangs
   the machine, or breaks its network, cannot be restarted from here - a
   hand on the power button, or a watchdog later.
6. **The screen, looked at and used from the Mac.** Diego, 3 October: "via
   telnet i want you to be able to test and grab screenshots of the screen
   so you can code, build, deploy on m700 via netbook, launch, use the
   apps, grab how they look and work, fix and repeat". **BUILT the same
   day** (18.353): `open <app>` over Telnet launches; `kosmos_vnc.py
   ADDRESS do "click X Y; type ...; key ctrl+s; shot out.png"` uses and
   looks; and the keys and the pointer are lent by `opt/kosmos/vnc=control`
   on the boot command line, which `make netboot` serves - Diego's choice
   over the Servers window's switch, whose setting a `/Home` in memory
   forgets at every restart. A click from the Mac opened the Kosmos menu
   on the M700.
7. **A viewer on the Mac for Diego**: "Can we do a small and fast vnc
   client in python for macOS using all the code we have already?", "So I
   can use it to connect to my m700 remotely". **BUILT the same day**:
   `tools/kosmos_view.py` - `kosmos_vnc.py`'s viewer in a Tk window, finding
   the machine, starting its screen and reconnecting after a restart
   (Python with Tk chosen over LÖVE, whose download fails Gatekeeper, and a
   Swift application).
8. **Next**: the screen's server started at boot on a network boot, so
   nothing has to ask for it; and **the M700 sends slowly** - a whole
   1720x1440 frame, 9.9 MB, takes 7.2 s, 1.4 MB a second over a gigabit
   card. The TCP send path, measured from both ends, before the 7c
   compressed encoding is reached for. **Found and built 10 October**
   (0.11.122, `testing.md` 18.517): the stack sent one segment and waited
   for its acknowledgement; now a window of segments with slow start and
   fast retransmit, held by `x86-tcploss`. Next: the M700's number, then
   the ring's size (16 KB each way caps what is in flight).

**A VNC viewer in Kosmos**, to use other machines from this one. Diego, 3
October 2026: "Then we can do a vnc client for kosmos as well so we can
control remote machines from kosmos using vnc". An application, so drawn
first as an HTML mockup in `docs/` and agreed before any code; RFB's client
half in C - a loop over pixels - beside `vncd`'s, and the window in Lua.

**A dock at the bottom, and a look in Googlebook's language - beside the
BeOS-style bar, not instead of it.** Diego, 3 October 2026, with
photographs of Google's Googlebook: "I want to have a design option to place
the deskbar on the top and on the bottom center like the googlebook with a
mich more modern design", "I dont want to replace the current BeOS inspired
one, but i would like to have an appearance setting to place the taskbar on
the bottom center and replicate as mich as possible the design language of
googlebook", and "first lets mockup in html how it would like and we can
decide from there". **Drawn the same day: `docs/dock.html`** - the bar at
the top or a floating dock at the bottom centre, the launcher above it with
its search and every application, quick settings under a strip at the top
right, a window and its panels rounded in night blue, desktop icons in round
tiles, three desklets - with five questions his to answer before anything is
built: one setting or two, a floating dock or the whole width, the strip or
the dock for the time, the look's name (not another company's product's),
and the desklets now or later - **not now**, Diego the same evening: "i
dont care for widgets for now".

**Agreed the same evening** - "everything else is just perfect!", "lets do
it!" - with his answers: **two settings**, the bar's place and the look;
**the dock floating by default, the whole width an option**; **the time and
the indicators in a strip at the top**; **the look called Night**. Built in
this order, each step its own test:

1. **Night**, a look beside Plex, Classic, Endeavour and Studio: the night
   surfaces, the pale blue accent and its dark ink, Plex's faces. **Done**
   (9ffe962): and a look's own corner and shadow, 18 and 24 for Night.
2. **The bar's place** in Appearance - Top (as now) or Bottom, centred -
   and **the dock's width**, floating or the whole width: the window
   manager's work area keeps the strip at the top and the dock's height at
   the bottom, and a maximised window sits between them.
3. **The Deskbar as a dock**: the Kosmos button, the pinned launchers and
   the running windows, centred and floating, a running one marked under its
   icon; and **the strip** across the top, the time and date on the left and
   the indicators on the right, transparent over the wallpaper. **Steps 2
   and 3 done** (`testing.md` 18.356): Appearance's *The bar* and *The
   dock*, told to the Deskbar through `/Running/Deskbar/bar` and `dock`;
   the window manager's bottom strip, centred and blended, in front of
   every window without the focus; `user/lib/dock.lua`'s cells, an
   application once; and `run_dock.py` (`x86-dock`), 14 checks. **Left
   for later in them**: a pin added or taken away from the dock itself
   (`/Home/Preferences/dock` is read, nothing writes it yet), a name shown
   over a cell under the pointer, and a window maximised before the dock
   arrived fitted to the room that is left (`recount_strips` fits the
   desktop and nothing else).
4. **The launcher as a grid** above the Kosmos button: its search first,
   then every application in round tiles (`launchpad`, drawn so when the
   bar is a dock). **Done** (`testing.md` 18.360): a popup window placed
   from the Deskbar's anchor, closed by a press outside it; the menu with
   Restart and Shut Down on the button's right press until step 5.
   **Wanted, 7 October** (Diego, on the M700, with a picture of KDE's
   launcher): **a power row at the launcher's foot** - "the new menu
   launcher needs a shutdown menu (possibly aligned to the bottom) and that
   shutdown opens a shutdown/restart" - Restart and Shut Down along the
   bottom (Sleep only once there is a suspend to ask for, and there is
   not), each asking `wm`'s `power` as the Deskbar's menu does, behind a
   confirming window. And **a Recently used section** in the sidebar -
   "we will be adding all the recently opened apps as a shortcut": the
   last applications started, newest first, which `docs/launcher.html`
   already recommended as "Recent". Nothing keeps that list today -
   `wm` knows what is running, not what ran - so whatever starts a
   program (the launcher, the Deskbar, Tracker, `open`) records it once,
   through one door, in `/Home/Preferences/recent`. Drawn into
   `launcher.html` and agreed before it is built.
   **Built** (0.11.57, `testing.md` 18.450), with a scrollbar beside the
   grid. **WANTED next, 8 October - the search as Spotlight** (Diego:
   "could we do the search bar a global search like spotlight in mac that
   not only searches apps but searches files?"). Typing finds files by
   name as well as applications - grouped, Applications first, then
   Files and Folders, each with its place - and Return opens one the way
   Tracker would. A walk of `/Home` per keystroke is too slow on a stick,
   so it wants an index kept by a server as files change (`diskfs` knows
   every create, rename and delete), asked through one door any program
   can use - Tracker's own Search and the Open window would want it too.
   Names first; the words inside documents later. Drawn into
   `launcher.html` first.
5. **Quick settings** under the strip's indicators: volume, brightness where
   there is a backlight, the network, the servers, the screenshot, `/Home`,
   restart and shut down.
6. **Night's windows**: rounded, the icon and the name at the title bar's
   left and the three at its right; and the desktop's icons on the right in
   round tiles.

**The wallpaper fills the screen, or is centred - Appearance's choice.**
Diego, 3 October 2026, at the M700, whose 1720 by 1440 no shipped
wallpaper is the size of: "the wallpaper needs to be either stretched or
expanded to fill the screen", then "can we put a setting in the appearance
menu either center or fill". **Done the same evening** (`testing.md`
18.358): *Wallpaper size* - Fill the screen, the default, or Centred.
Fill keeps the picture's shape and cuts its edges away rather than
stretching it; the window manager resamples it once, smoothed, in C, when
the picture or the choice changes, and a picture already the screen's size
is used as it is.

**Kosmos Write - a word processor after Apple's Pages.** Diego, 3 October
2026, with two screenshots of Pages: "add to the roadmap a Word editing app
called Kosmos Write. Its an Apple pages inspired word writing and editing
app. See the screenshots and try to replicate the most important features."
What the screenshots show, and so what it is to have:

- **pages, laid out as they print**: a paper size (A4, US Letter) and its
  orientation, margins on four sides, a header and a footer with their
  distance from the edge, page numbers, facing pages, hyphenation and
  ligatures - Pages' *Document* side;
- **text formatted by style**: paragraph styles (Title, Heading, Body,
  Caption) chosen from one list, and a character's face, weight, size,
  bold, italic, underline, strike-through and colour; alignment four ways,
  indents, line spacing, bullets and numbered lists, a drop cap - Pages'
  *Format* side, in its Style, Layout and More tabs;
- **things placed in the text**: a picture with its caption, a table, a
  text box, a shape, a chart, a comment - the toolbar's Insert, Table,
  Chart, Text, Shape, Media and Comment;
- **a window like Pages'**: the pages on a grey desk, the toolbar across
  the top (View, Zoom, Add Page; the things to insert; Format and Document
  on the right), the side panel that Format and Document switch, page
  thumbnails to the left from View;
- **its own file, and PDF and DOCX out** (Diego, the same evening: "Kosmos
  Write should be able to export as DOCX as well as PDF. The native format
  should be .write"): a document saved as a `.write` file, Kosmos's own;
  exported to PDF - the PDF Kit writing for the first time, where it has
  only read - and to DOCX, Word's, which is a zip of XML parts (the
  Compression Kit already makes zips) so that a document goes to somebody
  without Kosmos.

Built on what exists: the browser's text layout and the TrueType faces for
setting text, the PDF Kit, `ui.lua`'s widgets for the panels. An
application, so drawn first as an HTML mockup (`docs/write.html`) and
agreed before any code. Its own pieces in C where they loop over glyphs
and lines - line breaking, hyphenation, a page's layout - and Lua for
what a person does.

**Agreed on 4 October**, the drawing's four answers as recommended - Diego:
"Yes, yes, yes, yes and pdf export is key": **A4** for a new document, Letter
one choice away in the Document panel; **the core first** - text and its
styles, pictures with captions, tables, the Document panel, the three files
- and shapes, charts and comments after; **a `.write` file is a zip** of the
document and its pictures, as Pages' own is; **DOCX exported first**,
opened later. **PDF export is the part that matters most**: the PDF Kit
writing, which it has never done, held to the pages as they are drawn.
Built after the stick's speed on the M700 (Diego's "1. Yes", the same day).

**And built to be shared.** Diego, the same message: "We will reuse most of
this technology for our Kosmos Present presentation software like apple
keynote and Kosmos Sheets which is a apple numbers and excel inspirated
app". So what Write needs that is not about words on a page is a kit from
the start rather than inside the application: the document's model and its
zip file, the PDF writer, pages laid out and drawn, styles, pictures and
tables placed on a page, the inspector's panels. Write is its first user,
and the two below its next.

**Built in these steps** (4 October), each its own revision and test, the
kits under `user/lib/` for Present and Sheets to stand on:

- **W1 - the document and its file.** *Done, 4 October* (`testing.md`
  18.377): `richtext.lua`, `writedoc.lua`, `docfile.lua`, and `zip.lua`
  writing from named entries and reading one back. A document as data - its paper,
  margins, header and footer, its styles (Title, Subtitle, Heading 1 and 2,
  Body, Caption, Quote), and its paragraphs, each a style and runs of text
  with their own face, weight, size, bold, italic, underline, strike and
  colour on top. A `.write` file is a zip (the Compression Kit) holding the
  document as text (`tabletext`) and its pictures as files. Held on the Mac:
  a document out and back the same.
- **W2 - pages as they print.** *Done, 4 October* (`testing.md` 18.378):
  `pageset.lua`, `faces.lua`, and `gfx.faces` / `gfx.face` measuring with
  the fonts' own advance widths. Paragraphs set into lines and lines onto
  pages - A4 or Letter, upright or on its side, the margins, a header and
  footer, page numbers - by the faces' own measures. Arithmetic, held on the
  Mac with a measure handed in; in C where a measurement says the loop over
  glyphs is the cost.
- **W3 - PDF out, the part that matters most.** *Done, 4 October*
  (`testing.md` 18.379): `pdfwrite.lua`, Type 0 fonts in Identity-H with
  ToUnicode, read back by Kosmos's reader, by the Mac and by macOS. The PDF Kit writing for the
  first time: the pages as W2 laid them, the faces embedded, each line where
  it was set. **Held by reading it back** with Kosmos's own PDF reader - the
  text and where each line is - and opened in the PDF viewer.
- **W3b - subsetting**: *Done, 4 October* (`testing.md` 18.380): the three
  pages went from 664 KB to 56 KB. A face embedded with only the glyphs a document
  shows. Whole, a face is about 93 KB deflated, and the three-page test
  document's seven faces are 652 KB of its 664. The glyph numbers stay the
  font's (Identity-H already says them), so a subset keeps `glyf` and `loca`
  for the glyphs used and empties the rest - a loop over a font's bytes, in
  C.
- **W4a - the pages shown**: *Done, 4 October* (`testing.md` 18.382): the
  window with the document's pages as they print, zoom, scrolling and
  Export PDF; the page on the screen held line by line to the PDF as macOS
  draws it. Then W4b typing, W4c the Format panel, W4d the Document panel
  and the page thumbnails.
- **W4b - typing**: *Done, 4 October* (`testing.md` 18.384), before the
  premise's review because Diego asked to test it: the caret, typing,
  Return, Backspace and Delete, selection by Shift and by dragging, copy,
  cut and paste, undo and redo, Control-S. Next in it: a word at a time
  with Control and the arrows, the document's name in the title bar.
- **W4c - the window as drawn, and the Format panel**: *Done, 4 October*
  (`testing.md` 18.385). Diego, the same night: "Contienue with the rest of
  the app", "Let me know when the entire mockup is built" - so the rest of
  the drawing comes before the premise's review: W4d the Document panel,
  View's thumbnails and Add Page; W4e lists and drop caps, hyphenation,
  ligatures and facing pages; W6 the Export list's DOCX; W5 Media's
  pictures and captions, and tables; W7 text boxes, shapes, charts and
  comments.
- **W4d - the Document panel, View and Add Page**: *Done, 4 October*
  (`testing.md` 18.386).
- **W4e - lists, drop caps, hyphenation, ligatures, facing pages**: *Done,
  4 October* (`testing.md` 18.387, 18.388).
- **W6 - DOCX out**: *Done, 4 October* (`testing.md` 18.389), before W5 -
  the drawing's Export list was nearer done than Media and Table.
- **W5a - pictures and captions**: *Done, 4 October* (`testing.md` 18.390).
  **Found on the way**: the Open panel's list does not have the keyboard as
  it opens, so Return does not open its first entry - every application's,
  since the panel is shared. **Fixed on 5 October** (`testing.md` 18.401):
  the keys start on the list when opening and on the name when saving, and
  Return in the name saves.
- **W5b - tables, and Insert's list**: *Done, 4 October* (`testing.md`
  18.391). Next in it: columns of their own widths, dragged at a rule;
  cells joined; tabbed text pasted into cells. Next, W7.
- **W7 - text boxes, shapes, charts and comments**, the toolbar's last
  four, each a thing in the text as a picture and a table are - set in its
  paragraph's place, not floating over the page - so the setting, the
  caret, the PDF and the DOCX each meet one more kind of paragraph rather
  than a second layout:
  - **W7a, a text box**: a table of one cell drawn as a box, narrower than
    the column and placed as its paragraph aligns, with a fill and a
    border; Return in it a line break, as Shift-Return becomes everywhere. *Done, 4 October*
    (`testing.md` 18.392).
  - **W7b, a shape**: a rectangle, a rounded one, an oval, a triangle, a
    star or an arrow, filled, drawn by the same `art` a table's rules are -
    on the screen as triangles, in the PDF as paths, in Word as its own
    preset shapes. *Done, 4 October* (`testing.md` 18.393).
    **Found on the way**: Kosmos's own PDF reader draws no paths, so a
    table's rules and a shape Write exports show in Preview and not in PDF
    View - the PDF Kit's to add, with `re`, `m`, `l`, `c`, `h`, `f` and
    `S`, which is all Write writes.
  - **W7c, a chart**: a table whose data is drawn as columns, bars, lines
    or a pie, its first row the series and its first column the
    categories; Edit Data shows the table above the chart to type into,
    with every table key. Word gets a chart of its own with the numbers in
    it. *Done, 4 October* (`testing.md` 18.394).
  - **W7d, a comment**: a field on the text it is about, its words in a
    list the document keeps; the text tinted on the screen, the words in
    the Format panel to type into, a note in the PDF and Word's own
    comments in the DOCX. *Done, 4 October* (`testing.md` 18.395).
    **With it, the whole of `docs/write.html` is built.** Next in Write,
    each its own step when its time comes: comments' words beside the page
    rather than in the panel; columns of their own widths; a picture
    cropped; text boxes and shapes that float over the page with the text
    wrapping round them; opening a DOCX; kerning.
- **W4 - the window**, from `docs/write.html`: the pages on a dark desk,
  the toolbar, Format and Document switching the panel, View for the
  thumbnails, zoom; typing and choosing styles, on the document page the
  kit already has (`ui.md` 16.26).
- **W5 - a picture with its caption, and a table.**
- **W6 - DOCX out**: Word's XML parts in a zip.

**A late stick waits inside a request.** `diskfs`'s `stick_found` sleeps up to
20 seconds inside a request for the stick that holds `/Home` - against *nothing
waits on hardware* - and is the likeliest reason `df` never answers on the
M700 (found by the review before 0.11). It answers what it has and mounts the
stick when it arrives.

**The browser waits where nothing may.** Found by the review before 0.11:
`paint_band` fetches a band's pictures synchronously, so a scroll, a resize or
a zoom can stop the window until the network answers; the history search
reads every day's file on every keystroke; the Home page and user-agent fields
write their setting on every keystroke; Settings lists the authorities and
counts the cache on every resize; and a page's form fields do not reach the
desktop's clipboard. Each to draw what it has and fetch, read and write on its
own clock.

**Windows that ask a server while they draw, and draw for nothing.** Found
by the review before 0.11, beside the browser's (above), each against *nothing
on the desktop waits on a server* or an idle desktop being idle:
Preferences reads a dozen facts - the network stack's among them, the call
behind the M700's 23-second Deskbar - on every sidebar click, wheel tick and
Find keystroke; Servers does the same on a click; Music decodes covers inside
its list's paint and before a click's highlight, and its `status` is written
and never drawn; `clock.now`/`clock.at` read the settings file inside paints
(Info, every tick while counting; Notifications, every row); Paint commits its
palette 250 times a second when idle, System Benchmark the whole window every
pass once scored, and Cafesa3D the whole window for each batch of render
tiles; the Deskbar, Drives and Preferences repaint whole every second through
a `tick` that changed nothing; Tracker's desktop asks `/Drives` before its
first frame; the IDE's Find walks four trees on the first key and again after
an empty field. And the smaller copies to fold in with step 3: `ui.fitted`
re-written by hand eight times (most cutting inside a UTF-8 character), the
Deskbar's three-layer menu again in the launcher pad without its check,
Startup Apps and Date & Time as whole applications Preferences now is,
thousands separators, `m:ss`, dotted quads and pixel word-wrap written three
or four times each, Cafesa3D's Euler matrices copied out of `scenefile`, and
a dozen unused locals.

**`IRQ_LINES_MAX` is a fixed 16.** The interrupt claims a process may hold
are a table that does not grow - against *the pools grow*. Diego's call
whether claims are a pool.

**Tracker's paste has no suite.** Fixed in the review before 0.11 - a cut is
`files.move`, and a copy is named as `files.free_name` names - with nothing
that pastes; the display harness's Tracker phases want a copy, a cut and a
paste into the same folder.

**`df` never answers on the M700.** Found 4 October, on 0.10.257 by
network boot: `kosmos_telnet.py 192.168.1.40 run "df"` had printed nothing
after ten minutes while `ls /Home/Apps` answered at once beside it. To find
which filesystem it waits on - the stick's `/Home`, `/Drives` - and make it
ask without waiting, as *nothing on the desktop waits on a server* says.

**NetSurf's `quirks.css` has no licence beside it.** The build warns that
`runtime/upstream/netsurf/netsurf/resources/quirks.css`, committed with the
browser's test page, records no licence where it sits; NetSurf's own
licence goes beside it, and its line in `LICENSE`.

**The gate's margin, from the display harness's sleeps.** The gate runs in
9:44 at eight suites at once (`testing.md` 18.396), sixteen seconds inside
Diego's ten. The display harness's 426 fixed sleeps are about 680 seconds of
the gate's 4,290; each that stands in for something the harness can wait
for - a log line, a window drawn, a prompt - becomes that wait, phase by
phase, the heaviest first: places, no title bar, clipboard, icon sizes,
cores, Deskbar focus, camera. Never fewer checks.

**In memory, no size compiled in.** `/Temporary` - and `/Home` on a machine
with no disk, which it holds - is 128 entries of 16 KB each, compiled into
`ramfs.c`: a PDF of five faces did not fit (`testing.md` 18.382), and the
refusal said "/Temporary is full" for a file in `/Home`. `CLAUDE.md`'s rule
is that a pool grows rather than caps; so entries and values grow, out of
pages the server maps, to a ceiling from the machine's memory, and the
refusal names the path it was given. **DONE on 5 October** (`testing.md`
18.400, `design.md` 8.3f): entries, values and parked watches from the
server's heap, given back when deleted, against a ceiling of half the
machine; "no room for /Home/x in memory". The store is `ramstore.c` now,
held on the host. What is left: a write still crosses a kilobyte a message,
and a region the server takes, as the disk's does, waits for a measurement
that asks for it.

**One kit, one door - the premise applied to what exists.** Diego, 4
October 2026: kits, servers and drivers supply and applications orchestrate,
and what more than one application wants is a reusable kit - "This is a
premise" (`CLAUDE.md`). Two things built today break it and are the first to
fix, then a review of the rest:

- **PDF behind one door**: *done, 4 October* (`testing.md` 18.383).
  `/Kosmos/Libraries/pdf.lua` is the door - `open` (a path or a source),
  `file`, `render`, `write` - with the scanner (`/Kosmos/Kits/pdf`), the
  glyphs and the deflating as its engines; four copies of a file source
  went. Present, Sheets, Text Editor's Print to PDF and the browser's Save
  as PDF are its next users. Serving a kit's Lua half at `/Kosmos/Kits/pdf`
  itself - which `use`'s own comment anticipates - is a namespace decision
  for later, not needed for one door.
- **Regions shared**: *done* (18.383), `regions.lua`, used by `zip.lua` and
  `pdfwrite.lua`. **Still making their own**, the review's first list: the
  PDF reader (`pdfpage.lua`), video and camera (`video.lua`, `camera.lua`),
  MIDI (`midi.lua`), Groove's engine, the UI kit's shared surface, and
  `screenshot`, `vncd` and `stress` - each the same four lines, each to be
  read for whether `regions` serves it as it is.
- **Then a review of every application** for code that another one has too
  or could want - formats read and written, media decoded, pictures loaded,
  lists and panels drawn - each found either moved into a kit or recorded
  here as the next to move. Done before Kosmos Write's W4 goes further.
- **The review before 0.11 found them** (4 October; six reviewers over the
  kernel, the servers and drivers, the kits, the libraries, the programs and
  the applications, each finding checked by a search of the whole tree).
  What it found that is a second copy - this step's work list, Diego's step
  3, after 0.11. **The first half DONE on 5 October** (`testing.md` 18.402):
  regions, the kits' C and the browser's, below - with a leak it found on
  the way, every mapped region kept until its process ended. **The second
  half DONE the same day** (`testing.md` 18.403): the Lua helpers, below,
  with Startup Apps and Date & Time gone for being Preferences' pages, and
  the byte-order helpers in the rest of the C. Left, with their reasons:
  `solar/app.lua`'s number formatter (a portable module loaded with
  `require`, which cannot reach Kosmos's libraries) and `docview`'s
  character steppers (tested helpers that tolerate a position inside a
  character, which Lua's `utf8.offset` raises at). **Wanted**: a launcher
  that opens an application with an argument - Preferences at its Startup
  or Date & Time page from the Deskbar's menu - which needs `binfs` to keep
  one, as a `.page` file keeps the browser's:
  - **Regions by hand** beside `regions.lua`: `pdfpage.lua` (three places),
    `video.lua` (two), `camera.lua` (two), `midi.lua`, `ui.lua`'s
    `direct_region`, `groove/engine.lua`'s export, `files.copy`; and in the
    programs `wm.lua`, `pdfbench.lua`, `screenshot.lua`, `vncd.lua`, and
    string-to-file in `log`, `diagnose`, `acpi`, `telnetd`. `wm.lua`'s and
    `pdfbench`'s read loops would also overwrite on a second pass, since
    `read_into` writes at the region's start. Doom, Quake and the Super
    Nintendo each carry the same 256 KB-window loader: one
    `regions.read_whole`.
  - **A folder and its parents**, six times: `browserprefs`, `history`,
    `favorites` (identical), `httpcache`, `zip`, `launcheredit` - one
    `files` function, and `prefs.folder` for the browser's.
  - **The surface's layout** copied into four kits (`gl_kosmos.c`, `png.c`,
    `jpeg.c`, `docfont.c`) and `kosmos_surface_pixels` declared in seven
    files, against `gfx_draw.h`'s own rule; `gl.blit` and `docfont:draw`
    skip the freed-parent check. One constructor and one door in
    `gfx_draw.h`.
  - **The glyph blend**: `docfont.c` lays coverage a pixel at a time with
    different rounding where `gfx_cover_row` does it in vector lanes, held
    by `test_rows`; `k3d_raster.c` has a third.
  - **Two inflaters** in the Compression Kit: `puff` (inflate, PNG) and
    `tinfl` (gzip). One.
  - **base64** in the 3D Kit's C and again as a Lua byte loop in `telnetd`:
    one, in a general kit.
  - **Byte-order and page-mapping helpers** in four to five kits each, and
    three GPT readers (`diskfs.c`, `drives_decode.c`, `storage_decode.c`).
  - **Two Markdown readers** (`markdown.lua` for Reader, `mdstyle` and
    `docview` for Text Editor); two size formatters (`drivelist`, `files`);
    the calendar split between `clock` and `httpcache`; Groove saving
    projects as Lua to `load` rather than `tabletext`; UTF-8 stepping in
    `json`, `tags`, `ui`, `notify`, `longmenu`, `favorites`, `browser`;
    `ui.draw_scrollbar`/`ui.scrollbar`, one function under two names;
    `pagedraw`'s `argb` again in `writer`; the decode-and-feed loop in
    `media.lua` and `video.lua`.
  - **The network programs' scaffolding**: `dotted()` in six files,
    `neighbour()` byte-identical in `telnetd` and `vncd`, `address()` in two,
    and the status-and-`/Running` loop in `httpd`, `telnetd` and `vncd`;
    `files.abs`, `files.join` and `files.remove` re-derived in `telnetd`,
    `ls`, `cat` and `rm`; `meter()` in `monitor` and `htop`; the screen-watch
    handshake by hand in `screenshot` and `vncd`; the dated-name stamp in
    three; `/Devices/cpu` read three times in `wm.lua`.
  - **The browser's**: its scrollbar (the kit's, by `ui.paint_view` now), a
    second URL resolver that does not collapse `..` (redirects follow it),
    the markup escaper `docxwrite` has too, header lookups `httpcache`
    already does, the authorities list `http.lua` trusts differently, and
    `resolve_url`/`sheet_from` copied between `web_kosmos.c` and
    `web_style.c` - and `web_paint.c`, `web_style.c` and `web_select.c` as a
    second engine beside NetSurf's, which this roadmap already says retires.
- **And one decision, Diego's**: the Crypto Kit's SHA-256, HMAC, ChaCha20,
  Poly1305 and X25519 are a second copy of BearSSL's, which every image links
  whole, and nothing in the running system calls them - TLS seeds BearSSL
  from the kernel's entropy itself. One door: the Crypto Kit as the door
  onto BearSSL, keeping DES and the generator - or the reverse.

**Kosmos Present - slides after Apple's Keynote.** Diego, 4 October 2026:
"our Kosmos Present presentation software like apple keynote". Slides on
Write's pages and its kits - the text and its styles, pictures, tables,
shapes, the inspector, PDF out - with what a presentation adds: a slide's
layouts and master, the navigator of slides down the side, presenting full
screen with the next slide and notes for the person speaking, and
transitions. Drawn first as an HTML mockup and agreed, as every
application is; after Write. **DESIGNED on 5 October, for Diego to agree**,
the first application under the four-document rule (`CLAUDE.md`): the
feature set and the architecture in `docs/present.md`, the mockup in
`docs/present.html`, the diagram in `docs/present-architecture.png`. Its
step P0 moves Write's caret, Format panel, page desk, tools row and Office
package into kits (`textedit`, `inspector`, `pagedesk`, `pk.toolbar`,
`ooxml`, `chart`) before any of Present is written; nine decisions are his.

**Kosmos Sheets - a spreadsheet after Apple's Numbers and Excel.** Diego, 4
October 2026: "Kosmos Sheets which is a apple numbers and excel inspirated
app". Numbers' tables on a free canvas and Excel's grid and formulas:
cells, formulas and their functions, references across tables and sheets,
formats for numbers and dates, sorting and filters, charts from a table's
cells, and PDF and XLSX out. Reusing Write's tables, charts, inspector and
file kits. Its formula engine in C - a loop over cells - and Lua for what a
person does. Drawn first and agreed; after Write. **DESIGNED on 5 October,
for Diego to agree**: `docs/sheets.md`, `docs/sheets.html`,
`docs/sheets-architecture.png`. The Cells Kit in C holds every cell, parses,
recalculates and paints the grid; the XML Kit is the browser's expat for
every image; `chart.lua` is one door for charts with Write and Present;
eight decisions are his, the arithmetic first.

**Notifications.** Diego, 3 October 2026, with a picture of a macOS banner:
"one of the things we might need is a notifications system in kosmos",
"apps want to say stuff like a new email arrived, cafesa render finalized,
new device connected or disconnected in usb", "a system notification
system that apps can publish to and the user have notifications in the
upper corner like mac os does, with history", "A timer, a reminder, a
system error, a download completed", "all optional with a do not disturb
setting that allows me to silence all notifications if needed, just like
the iphone does", "Notifications are defined per app and the user should
be able to not allow notifications from certain apps in the preferences
panel Notifications", "on by default". The shape proposed the same
evening:

- **a server, in C**, which applications ask - `notifyproto.h`, a declared
  shape: post (title, body, picture), list, clear. The sender is known by
  the message itself, so no application posts as another. It keeps the
  history and applies the person's rules - Do Not Disturb, and each
  application allowed or not, on by default;
- **banners at the top right**, under the strip, that go by themselves, a
  press on one opening what posted it;
- **the history**, grouped by application and clearable, opened from the
  strip;
- **Preferences' Notifications**: Do Not Disturb, and every application
  that has posted with a switch of its own;
- **the first to post**: Cafesa3D's render done, a USB device arriving or
  leaving, a download done, a program that died, and Clock's timers and
  reminders, which Clock does not have yet.

Drawn first as `docs/notifications.html`, for Diego to adjust. **Agreed the
same evening** - "mockup for notifications is perfect!" - with the
drawing's four answers: the history opened from the clock in the strip;
two kinds, a banner that goes after five seconds and an alert (a program
that stopped, a reminder, a timer) that stays until closed; no sound for
now; Do Not Disturb a switch, its hours later.

**Built in four steps**, each its own revision and test (4 October):

1. **The server, and who sent it.** `notifyd` in C, at `/Notifications`,
   speaking `notifyproto.h`: post, since (what came after a number), list,
   dismiss, clear. **Who sent a notification is the kernel's to say, not
   the message's**: until now a server learned nothing about its caller,
   and a process could call itself anything with `sys.name`. So the kernel
   says which process sent the message a server has just received
   (`SYS_SENDER`), and **the file a process runs is said once** - by the
   runner, before the program's first line - and refused after, so
   nothing a program does can make it another's. What is left open, and
   said: a parent that builds its child a false namespace could run its
   own code under another file's name; the kernel does not know files.
   `user/lib/notify.lua`, and `notify` at the prompt to post and list.
   **BUILT on 4 October** (`testing.md` 18.367).
2. **Banners and the history**, in the Deskbar, which owns the strip and
   the clock: it asks the server on its own clock what came since, shows
   a banner window at the top right that takes a press and never the
   focus, and opens the history from the clock.
   **BUILT on 4 October** (`testing.md` 18.368) - as a program of its own,
   `notifications`, rather than more of the Deskbar, which keeps the clock
   that opens the history and a dot beside the date. And the window
   manager's guess at a window's process gone for the kernel's answer,
   which found the desktop's own windows mislabelled under the guess.
3. **Preferences' Notifications**: Do Not Disturb, how long a banner
   stays, how many the history keeps, and a switch for each application
   that has said something. The rules are applied by what shows them -
   the server keeps everything it is told, as a ledger, and has no
   namespace to read a setting from.
   **BUILT on 4 October** (`testing.md` 18.369).
4. **The first to post**: Cafesa3D's render done, a download done, a stick
   arriving or leaving, a program that stopped, and Clock's timers.
   **BUILT on 4 October** (`testing.md` 18.370), four of them: Cafesa3D's
   render, an application stopped on an error, one the window manager
   ended, and any USB device connected or disconnected (from the driver,
   which is what sees one come and go). **Still to come with what they
   belong to**: a download finished, when the browser has downloads; and
   Clock's timers and reminders, when Clock has them. And a banner's action
   buttons - "Show", "Open folder" - from the drawing, when a sender has
   more than one thing to offer.

**A key held down repeats - on a USB keyboard too.** Diego, 3 October
2026, on the M700: "maintaining pressed backspace does not keep deleting
letters, i need to press and release to delete letter by letter". A USB
keyboard reports which keys are down and never repeats one; repeating is
the computer's - and PS/2's keyboards (the ThinkPad's) and QEMU's do it
themselves, which is why it had never been seen. The USB keyboard's
driver repeats a held key: after half a second, about thirty a second
until it is let go, every key but the modifiers. The delay and the rate
in Preferences' Keyboard later. **A bug, so next after the grid's build.**
**Done** (`testing.md` 18.363), in `hal/keys.c` rather than the driver.

**The launcher grid's categories.** Diego, 3 October 2026, with a picture of
macOS's Applications: "the app launcher needs a category filter so we can
show apps from apps, system, preferences, demos, etc in subcategories",
"right now we have 53 apps all at once which makes find one fairly hard".
A row of pills under the search - All, then the menu's five folders - each
showing that folder's applications, its own folders inside it folded in
(the GL demos under Demos); the search working within the one chosen; Tab
and Shift+Tab stepping through them. Its arithmetic in `launchgrid.lua`,
held on the host, as the rest of the grid's. **Done** (`testing.md` 18.362),
Tab forwards; Shift+Tab not yet.

**The Super+Space launcher in the new look.** Diego, 3 October 2026, with a
screenshot of macOS's Spotlight: "the super+space app to launch apps should
adopt the new look of the new ui", "something like the screenshot
attached". With the bar at the top, `launchpad` is a plain window with a
field and a list; it becomes a dark rounded panel - the magnifier and what
was typed, large, across the top; under a line, the results as rows, each
an application's picture and name, the chosen one on a lighter rounded
band - and keeps its keys (type, arrows, Return, Escape). With the bar a
dock, Super+Space opens the grid (18.360). Next after the grid's build.

**Applications by their real names.** Diego, 3 October 2026: "the apps in
the menus are lowercase and not really the real names" - "Procs should be
Process Viewer, startup should be Startup Apps, machine should be About this
Machine, sysmon is System Monitor, network is Network and so on", "it needs
real app names not just the file name", "ide is Kosmos IDE". The menu, the
launcher grid and the dock name an application by its file. Each declares
its name - `-- kosmos: name Process Viewer`, beside its icon - and `binfs`
hands it over as the shipped launcher's **title**, a field of its own in
`binproto.h`'s reply; the namespace passes it on, `deskbarmenu` keeps it,
and the menu, the grid and the dock's names show it. The file's name stays
the key, since a person's own menu layer (a hidden item, a launcher moved)
refers to it. Installed applications say it the same way. The names
proposed to Diego the same evening, for him to correct. **Done the same
night** (`testing.md` 18.361), with the five folders below.

**And a Development folder** (Diego, the same evening: "that should be in
a menu folder called Development where demos and IDE and documentation
should live"): the Kosmos IDE, the Demos - moved into it, the GL demos a
folder inside - and the documentation, as launchers that open the cheat
sheet and the tutorials in the browser. A section path two folders deep
(`development/Demos/GL Demos`), which the menu's `section` does not take
yet: one folder under a section is all it reads.

**The menu in five folders**: Applications, System, Development, Demos,
Preferences (Diego, 3 October: "i see there is some redundancy or
missplacement of items", "now lets sort all our apps into these 5 folders
accordingly"). Each application's `section` says which; a sort proposed to
him the same evening, with the names above, for him to correct. **Done**
(18.361). **The documentation in Development is not yet**: what ships is a
cheat sheet and Cafesa3D's tutorial, pages the browser opens, and the
menu's launchers are made only from applications. **Diego chose** (3
October): "launchers that go straight to each page", in a Documentation
folder under Development. **And his order** - "i want my order":
Applications, System, Development, Demos, Preferences, in the menu and in
the grid's pills, a person's own folders after them A to Z. That turns
round the choice `deskbarmenu.lua` records, that a folder's name rather
than a list decides the order; the record is corrected where it is made.

**About This Machine as a panel of Preferences**, as macOS keeps About in
System Settings (Diego, 3 October, with a screenshot of it: "we can turn
the about this machine into a panel into the preferences app to simplify
apps like macos does"): the machine's picture and name, its processor,
memory and screens, the system's version, the disks - and This Machine's
full report behind a button, rather than an application of its own.
**And redesigned to show every piece of hardware** (agreed 18 October
2026; Diego: "lets redesign the about this machine app to show all
hardware components detected, driven and not driven in a visual and nice
way so i can see all the hardware my computer has, usb drives and devices,
disks, network, cpu, gpu, memory, audio, etc", "mockup first"): every
device the machine has - the processor, the GPU, memory, disks, sticks and
other USB devices, network, audio, input, power - each drawn as what it
is, with whether Kosmos drives it and with what, and what it is doing;
designed first (feature set, mockup, architecture, diagram).

**The mouse's speed and the double click's** in Preferences' Mouse panel
(Diego, 3 October: "i need a mouse pointer speed setting in the mouse
preferences pane as well as a double click speed setting"). The speed is
the window manager's - it moves the pointer by what a relative device
reports, so a multiplier there, with acceleration a question for later;
the double click's span is the kit's, read by every window from
`/Home/Preferences`, so a list and a desktop icon agree on what two
clicks are.

**A window of the system's shortcuts on a key** (Diego, 3 October:
"pressing º should show a modal window of the shortcuts of the kosmos os").
`shortcuts` exists and asks the window manager for the list; this binds it
to a key and shows it modal. º alone is also a character Spanish types
(1º, nº), so which key - º alone, or Super and º - is his to say. **Super
and º**, Diego chose; bound to the key's place (left of 1, where a US
keyboard has the grave accent) rather than to the character, so it is the
same key whatever the layout.

**Restart and Shut Down wear a picture** in the Kosmos menu, Haiku's
generic application - the three cubes Doom, Quake and the Super Nintendo
wear (Diego, 3 October: "shutdown and restart need icons in the launch
menu", "like the ones used for demos like snes", "a 3 cube").

**Every application in the current look's chrome.** Diego, 3 October 2026,
on the M700: "a lot of old apps still have the old window chrome, like
falling blocks and more", "we need to review all apps and make sure they
use the updated theming engine and style". The likely cause, to be
confirmed by looking: an application that draws its own pixels has the
look's title bar only when it asks for a header, and the GL demos and
Hello Window open their windows without the kit's `ui.window` at all - so
they keep the window manager's own tab. The review: every application
opened under QEMU in Night and in Plex, pictured, the ones in the old
chrome listed, each moved onto the kit's header, and the pictures kept as
the check that none goes back. **Kosmos Write DONE on 5 October** - Diego:
"why is kosmos write using the old window chrome style instead of the new no
border one?" - the second window that draws its own pixels to offer a
header, after Groove (`ui.md` 16.25, `testing.md` 18.399); the review of the
rest is still to do.

**FOUND on 5 October - the M700 restarted over Telnet comes up with no
screen.** Twice in a row (0.11.6, 0.11.7) `kosmos_telnet.py restart` brought
the machine back on the network with the kernel saying "display: none
attached": the loader was handed no framebuffer, and the window manager,
given no screen, ended. Nothing on the display path changed since 0.10.257,
which showed a desktop. Likeliest: a warm restart leaves the firmware not
setting the display up again, where a power-on does - to be confirmed by a
power-on of the same build, and then the restart made a full reset (the
ACPI reset register, or a cold reset through port 0xCF9) if that is it.

**FOUND on 5 October - the gate at 10:10, ten seconds over its budget.**
Sharing added six suites in a day (`arm-share` to `x86-share-3`) and the
gate went from 9:49 to 10:10 at 96 suites. Under Diego's rule (`CLAUDE.md`,
*The tests take five to ten minutes*) this is the thing to fix before more
is added: the share suites' Samba peers start once per suite and could be
shared, and `x86-share-3`, at a minute alone, is paced by the x86 board's
slow emulated network - which is its own roadmap item. **FIXED on 6
October** (`testing.md` 18.410): measured at 10:20 before, **9:55 after**, 94
suites, N5's checks included and no check dropped - N2 and N4 one machine
on ten peers started once, N3 and N5 one, the stopped peer's bound passing
while the matrix reads, the reads sized to what they prove with the
measured sizes kept as `--measure`, and x86-64's virtio card made to
interrupt (150 times the throughput); the share suites 313 s of the
gate's slots to 118.

**Kosmos Write's window resizable, as the browser's is.** Diego, 5 October
2026: "kosmos write works fine", "I need to be able to resizse the window
like we do with the browsser". A window that draws its own pixels resizes
since 6zz e; Write never asked to. It asks now, takes the new size, keeps
its scroll inside the new desk and draws at once (`testing.md` 18.404).

**AGREED on 5 October - TinyCC, the one C compiler inside Kosmos, and the
IDE building C programs with it.** **DESIGNED on 6 October, for Diego to agree**:
`docs/tinycc.md` (feature set, architecture, five questions),
`docs/tinycc.html` (New Project, Build, Run, `cc`) and
`docs/tinycc-architecture.png`. **Tried first**: TinyCC links Kosmos's
GCC-built runtime and its own C into an image the loader accepts and runs -
14 checks on AArch64 and x86-64, with a fifteen-line layout patch. **Diego's answers, the same evening**: the runtime in the
image, compressed; C apps print first, a Window Kit in C after; the four
templates; builds in a `build` folder beside the sources; the command is
`tcc` (`docs/tinycc.md`, *Diego's decisions*). **C1 done** (0.11.26): TinyCC in the tree, building Kosmos images on the Mac (18.425). **C2 done** (0.11.27): the developer files, in `/Home/Developer` - the image had no room (18.426). **C3 done** (0.11.28): C compiled and linked inside Kosmos, by the C Kit, run (18.427). **C4 done** (0.11.29): `tcc` at the prompt (18.428). **C5 done** (0.11.30): the IDE's Build (F6) and Run, building first when the C changed (18.429). **C6 done** (0.11.31): New Project and the four templates (18.430). **TinyCC C1-C6 built.** Next: the Window Kit in C (decision 2), then Maps, Mail, Calendar designs.

**AGREED on 7 October - the Window Kit in C** (`docs/windowkit.md`). Diego:
"Yes to all" - a C app opens a window, draws into its surface and answers
events with five calls and no Lua of its own; the frame path to the window
manager a declared shape, `wmproto.h`, rather than tables. **W1**: the kit
over tables, `kosmos_window.h`, `/Kosmos/Kits/window`, and the Plasma
template. **W2**: `open`, `commit` and `poll` as structs, the window
manager answering both, measured. **W3**: Lua's direct windows onto the
same door, if W2's numbers say so. **W1 done** (0.11.35, 18.432): the kit
over tables, Plasma in New Project's C kind. **W2 done** (0.11.36, 18.433):
commit and poll as `wmproto.h`'s structs on `/Running/wm`, told apart by the
tag - 1,216 bytes of Lua garbage a frame to 0. **Found**: the developer
files carry `kosmos.h` and not the kernel's `syscall.h` it includes, so a
C app cannot include `kosmos.h` at all - the pack to carry it, or `kosmos.h`
to stand alone; TinyCC's assembler is also to be tried on its `svc`.
**FIXED** (0.11.37, 18.434): the pack carries `syscall.h`, the C Kit
defines `KOSMOS_USER_BASE`, and under TinyCC - whose AArch64 assembler has
no `svc` - the six stubs are calls into the runtime.

**FOUND on 6 October, in the C3 gate - two things that passed alone after.**
(1) `x86-headless`: "/Kosmos/Programs lists 75 and user/bin/programs has
76" - a listing that stops one short, silently, under the gate's load; the
Deskbar builds its menu from it. `binfs`'s `BIN_OP_LIST` paging or the
namespace's walk of it; to be found by making it happen, not by reading.
(2) `x86-kernel`'s placement test, now saying which way it failed: "placed
on the loaded core, 3, with its fillers blocked there" - the placement
itself, not the wait (6q's neighbour); and its message lacked a newline,
which ran into the TAP line and made the harness count 196 of 197 - fixed.
(3) **After a write refused for a full disk, a read came back wrong** (found
writing C6's test, 6 October): the IDE's build of Mandelbrot on a 96 MB
test disk was refused "the disk is full" writing its 20 MB image; the
build after it, in the same boot, had TinyCC call `/Home/Developer/libgcc.a`
- unchanged, and read without fault a minute before - "unrecognized file
type". Either the disk server's state after a refused write, or the
reader's region after a failed fill. To be reproduced on its own - fill a
disk, refuse a write, read back a file and compare it - before anything is
changed; a read answering wrong bytes is the worst thing a disk can do.
**FIXED on 7 October (18.431) - it was not the disk**: reproduced, the file
read back whole every time; a region kept mapped by capability number after
the C Kit dropped the capability, so the next build's region was the old
image. `kosmos_cap_drop` forgets the mapping itself now. Diego: "I want just one C compiler",
"What's the best option for kosmos?", then "Yes do that", "Tinycc and ide
integration so I can build c programs". Chosen over GCC (about 50 MB at the
least - `cc1` alone is 37 MB, bigger than all of Kosmos - and a separate
assembler and linker started as Unix processes), Clang (larger still) and
cproc with QBE (better code, but an assembler and linker of their own to
port): TinyCC compiles, assembles and links in one program of about 300 KB,
for both ARM64 and x86-64, in milliseconds. Its code is two or three times
slower than GCC's and has no vector types, so the kits that want every
cycle stay built on the Mac with GCC, which keeps building Kosmos itself.
**Order**: **next after the keyring and Passwords** - Diego, 6 October,
"put tinycc next after passwords" - ahead of Maps, Mail and Calendar;
designed first with the four documents (`CLAUDE.md`).
**What it is for, in Diego's words** (6 October): "i want to be able to do
a very simple all in IDE that uses LUA and C and compile it in and run it".
So a project in the IDE is a folder of Lua and C; **Build** compiles the C
with TinyCC and links it with Kosmos's runtime into the project's own
image, `myapp.elf`, its errors shown at their lines; **Run** starts the Lua
inside that image and the Lua reaches the C by `use("myapp.elf")` - the
mechanism Doom already stands on (`-- kosmos: image doom.elf`, `docs/elf.md`
step 5), so no process writes code and runs it, as decided, and nothing in
the kernel is new. **New project asks what kind of app it is** (Diego, the same
day): a **C app** - a server, a driver, 3D, fast calculation; a **Lua
app** - a simple desktop app, run as it is with no build; or a **Lua and
C app** - Lua for the window and the orchestrating, C for the work that
is CPU-bound or touches hardware. The New Project window offers **at least one template of each kind** -
a small example that builds and runs as it is, so a person starts from
something working rather than an empty file (Diego, the same day): a C
app that computes and prints or draws, a Lua app with a window and a
button, and a Lua and C app whose Lua window calls a C function for its
heavy part. Each template is held by a test that builds and runs it.
A C app that opens a window needs a door to windows from C, which today
only Lua has (`ui.lua` over the window manager's protocol); whether that
door is a small C window kit or the C app's own Lua shim is a question
for the design. The
design's questions: the runtime TinyCC links with, carried in the image as
an archive; how long a link of it takes; and C's headers - `kosmos.h`, the
Lua API - shipped beside it. **Decided by Diego the same day**: "Tinycc
writes a program file and kosmos starts separately". No process writes code
and then runs it - the kernel keeps never allowing it - so a build is an
ELF on the disk, started as a program of its own, as `doom.elf` is. What it
means for the design: a C program links against what Kosmos's C needs (the
libc, the system calls, the Lua runtime only if it embeds Lua), which the
image must carry for TinyCC to link with; and a C kit used from a Lua
application - `use("myapp.c")` - is a program image the application
starts, not code loaded into it, so that door is the design's to work
out. What
follows is the assessment of 4 October.

**ASKED, for the future - C compiled inside Kosmos, for the IDE's hybrid
applications.** Diego, 4 October 2026: "how hard is to compile a c program
within kosmos? I want to see if we can extend our kosmos ide to build hybrid
apps (Lua + C) apps like the OpenGL demos and else". Assessed the same day,
not scheduled. **The running half exists**: an installed application is
already Lua and C - `-- kosmos: image doom.elf`, its engine `use("doom.elf")`
(`docs/elf.md` step 5); what is missing is a compiler that runs here, all C
being compiled on the Mac. **The route is TinyCC** - small, fast, x86-64 and
ARM64 back ends, and able to compile into memory: (1) tcc as a Kosmos
program, compiling to an object, on the libc that resolves files through
the namespace; (2) **a kernel decision, Diego's**: memory a process writes
code into and then runs, writable and then executable and never both, which
Kosmos has never allowed; (3) a C kit compiled on the machine - `myapp.c`
beside `myapp.lua`, `use("myapp.c")`; (4) the IDE's Build and its errors at
their lines. **The cost**: tcc's code two or three times slower than GCC's,
and no GCC vector types, so the kits that want every cycle - GL, video -
stay GCC's in the image, and an application's own C is still far faster
than its Lua.

**WANTED, not scheduled - a CD and DVD player.** Diego, 5 October 2026:
"Add to the roadmap a cd and DVD player". Assessed, not designed; under the
premise (`CLAUDE.md`) almost all of it is supply, and the player is the
thin end:
- **The drive.** The ThinkPad has none, so the likely drive is a USB one:
  mass storage over Bulk-Only, the transport `/Home` on a stick already uses
  (`docs/usb.md` step 5), with SCSI's MMC commands on top. The storage
  driver takes a peripheral of type 00h, a disk, today; a drive says 05h,
  holds 2048-byte blocks, and wants READ TOC for a disc's tracks, READ CD
  for audio - 2352-byte sectors with no filesystem at all - and an answer
  for a tray with nothing in it.
- **The filesystems, read only, in `/Drives`**: ISO 9660 with Joliet for a
  data CD, UDF for a DVD, beside FAT32 and exFAT (6a-6f) and in the same
  decoder, so Tracker opens a disc as it opens a stick.
- **A CD's sound** is already 44.1 kHz, 16-bit stereo: sectors read into a
  region and fed to the audio stream's ring, never a message per period.
- **A DVD's film** is MPEG-2 video with AC-3 or MPEG audio, in VOB files.
  FFmpeg has both decoders and the demuxer that reads a VOB, so the Video
  app's FFmpeg kit (4e) grows by two. Most bought DVDs are encrypted with
  CSS, which libdvdcss reads (GPL, which is fine here). A DVD's menus are a
  small virtual machine in its IFO files, libdvdnav's work - after the film
  plays, not before.
- **Which application** is Diego's to choose: Music playing a CD's tracks
  and Video a DVD's film, since both players exist and a disc is a source,
  or a player of its own built on the same kits. Either way it is designed
  before it is written - feature set, mockup, architecture and diagram
  (`CLAUDE.md`, `design.md` 9.7).
- **Tested in QEMU first** (simulate, don't wait): `usb-bot` with a
  `scsi-cd` behind it serves an ISO as a data disc, so the drive, the
  filesystems and a DVD's film can all be built and held by a suite here.
  QEMU cannot hold an audio track, so CD audio is held by a host test on
  sectors captured from a real disc, and heard on a real drive.

**WANTED, not scheduled - Maps, a native application after Apple's.**
Diego, 6 October 2026, with a picture of Apple Maps: "add a maps app to the
roadmap taking inspiration from the apple maps one", "there are many
openmap services available to grab the data from like openstreetmap and
else", "The app should be lightweight and cant use the browser engine, i
want a native app that draws directly so its speedy and clean". Assessed,
not designed:
- **The window**, after Apple's: the map filling it, a sidebar of places -
  search, Pinned, Saved, Recently viewed, Recents - zoom, a compass, the
  scale bar, the map's own labels for streets, parks, water and places,
  and a dark look and a light one. A direct window that draws its own
  pixels, as Write and the browser do, and nothing of the browser's engine.
- **The data, OpenStreetMap's, as vector tiles** rather than pictures: each
  tile the shapes and names of a piece of the world (Mapbox Vector Tile,
  protobuf), drawn here at any zoom and angle, sharp on any screen, and a
  fraction of a picture's bytes. From a public source whose terms allow an
  application's use - OpenFreeMap or Protomaps' tiles, or a single
  PMTiles file of a region kept on the disk for use with no network at
  all - and OpenStreetMap's attribution always on the map. Raster tiles
  from openstreetmap.org itself are not an option for an application: its
  tile policy refuses heavy use. Search from Nominatim or Photon within
  their terms; routes, later, from OSRM or Valhalla.
- **What it needs from the system, as kits** (the premise: does another
  application want this? does something already supply it?): a **Map
  Kit** in C - a tile's protobuf decoded, its polygons filled, its lines
  stroked anti-aliased at their widths, labels placed along lines and
  kept from colliding - on the gfx kit's surfaces, never a pixel in Lua;
  tiles fetched over HTTPS through the TLS Kit and kept in a cache under
  `/Home`; and gfx's anti-aliased paths and text on a curve, which the
  3D Kit, Write's shapes and Cafesa3D could share. Lua for the window:
  what a person does - pan, zoom, search, pin.
- **The busiest path**: a drag, the map redrawn every frame - the visible
  tiles already decoded into the shapes the Map Kit draws, kept, so a
  frame is drawing and never decoding or fetching, as nothing on the
  desktop waits on the network.
- **Designed before it is written**, the four documents (`CLAUDE.md`): its
  feature set, the mockup, the architecture and the diagram - with no
  real person's places in the mockup.
- **Drawn on 8 October, `docs/maps.html`, and agreed**: "mockup is
  great", "but i do want a close/open sidebar button always visible", then
  "go ahead and build it". So: a sidebar button in the header, always
  there, opening and closing the sidebar; the rest as drawn. **Designed
  the same night**: `docs/maps.md` (the feature set and the architecture)
  and `docs/maps-architecture.png` - a Map Kit in C reading PMTiles and
  OpenStreetMap vector tiles and drawing them through new anti-aliased
  paths in gfx, a made-up region (Port Alder, on Null Island) carried in
  the image, and Lua for the window. Steps **M1** gfx paths, **M2** PMTiles
  and MVT, **M3** drawing and the region, **M4** the window, **M5** labels,
  search and places, **M6** the network.
  **M1-M5 BUILT the same night** (0.11.61-0.11.64, `testing.md` 18.454-
  18.458): Maps opens Port Alder, drags, zooms, names the map, searches
  it, opens a place's card, and keeps Pinned, Saved and Recently viewed.
  Found on the way and fixed: the browser's SVG rasteriser was the second
  copy about to be written - it moved into gfx - and it drew every edge
  that crossed a picture's side a little off, which showed as a step in
  every street where two tiles met. **Next, M6, AGREED 8 October**
  (`maps.md`, Diego's four answers): tiles from OpenFreeMap over HTTPS by a
  shared `tiles` server in C so the window never waits, cached in
  `/Home/Cache/Maps` to 256 MB; and search from the network in M6 too.
  **M6a-M6d BUILT** (0.11.66-0.11.70): TLS, the network and HTTP from C,
  the disk server's door to the cache, the `tiles` server, and Maps drawing
  the world beneath its region. **Left from M6d**: the cache's 256 MB
  ceiling, least recently used first; the source's name found without the
  server waiting on it; a suite over HTTPS for `tiles`, which needs a way to hand it the suites' certificate authority (`testing.md` 18.465). **Found on the M700, 8 October**: with one VNC viewer connected, `vncd` loses the window manager's copy of the screen about once a second ("the screen is no longer watched (another asked)" then "is watched", over and over), so each second the whole 1720x1440 screen is copied whole rather than what changed - perhaps why a VNC frame there takes seconds; `wmproto.watched` answering nil is the place to start. Also: country and province borders drawn alike, the style needing a rule on `admin_level`. And `make netboot` without `STICK=` names the newest stick image's `/Home` GUID (0.11.38), not the M700's stick's (0.10.205), so `/Home` came up in memory, silently - `make netboot` could say whose GUID it named and warn when it is not the stick last used (`testing.md` 18.466). **M6e BUILT** (0.11.73): places in the world found by name through Nominatim.
  Directions after. **Wanted with it**: text
  drawn turned, for street names along any street (gfx).

**AGREED on 6 October - the keyring, and Passwords.** Network sharing's
N8 grew into it: Diego, "key kept on the machine itself in a keyring",
"we can do a keyring or password manager app that holds all keys and
passwords that kosmos uses", with macOS's Passwords as the reference; the
mockup "is perfect". Designed in `docs/keyring.md`, `keyring.html`,
`keyring-architecture.png`, and **his answers** written there: the
application is **Passwords**; the keyring decides by **door** - a
capability handed to smbfs, another to Passwords - never by a caller's
name; **the key stays on the disk** (no firmware); **the password itself is
kept**, sealed with AES-256-CCM, so **Show** can reveal it - "i need to know
the password at some point"; a remembered share is open to every program
for now; "Connect when Kosmos starts" on with Remember; **a lock with a
password, later** (K9). Steps K1-K7, then K9. **K1 done** (0.11.18): one AES-CCM door in the Crypto Kit, held to Wycheproof's 552 vectors (`testing.md` 18.416). **K2 done** (0.11.19): `keyproto.h` and the sealed file, held on the Mac (18.417). **K3 done** (0.11.20): the programs' door to the disk reaches `/Home` alone, a second door reaches `/Keyring` (18.418). **K4 done** (0.11.21): the keyring server, `smb` and `manage` doors, the `keyring` program (18.420). **K5 done** (0.11.22): smbfs remembers - Remember ticked in Connect to Server, a remembered server signed into with nothing typed, connected at start (18.421). **K6 done** (0.11.23): Passwords, as drawn, with Show (18.423). **K7 done** (0.11.24): `/Home`'s partition kept from `/Devices/blocks` (18.424). **K1-K7 done: the keyring is built**; K8 dropped, K9 (the lock) later.

**FOUND on 6 October, designing the keyring - two holes in what exists.**
(1) `notifyproto.h`'s promise that a program cannot post as another rests
on `SYS_SENDER`'s `from`, which a program can forge by serving its own
`/Kosmos/Apps` to a child it starts - found by reading, to be tried by the
keyring's K4 test. (2) Every program is handed `/Devices/blocks`, which reads
raw sectors of any stick, the boot stick's `/Home` partition included -
the keyring's K7 refuses it.

**WANTED, after Maps - Kosmos Mail, a native mail client.** Diego, 6
October 2026, with a picture of Apple's Mail: "after that, i want a native
mail client", "We can reuse a lot of what we did for kosmos write for the
reading and writing email component", "the client should be able to
connect to imap, pop3 and google accounts (google first) as its my
personal email", "Kosmos Email should publish notifications upon
receiving emails". Assessed, not designed:
- **The window, after Apple's Mail**: mailboxes down the side (Inbox,
  Sent, Drafts, Archive, Trash, each account's folders), the message list
  with sender, subject, date and a first line, unread marks and flags, and
  the message beside it; reply, reply all, forward, archive, delete, move,
  flag, search. A native window, as Write is.
- **Google first**, and it decides the sign-in. Gmail speaks IMAP and SMTP,
  and refuses an account's own password from an application: it takes an
  **app password** (sixteen characters made in the Google account, which
  needs two-step verification) or **OAuth 2** with XOAUTH2. An app
  password is the first step - kept in the keyring, typed once. OAuth, the
  way Google prefers, needs a client registered with Google and a sign-in
  page opened for the person, which Google will not let an embedded
  browser show; it is a later step with its own design. Then IMAP and
  POP3 accounts of any provider, and SMTP to send.
- **What it stands on, as kits and servers**: IMAP with IDLE (the server
  says when mail arrives, nothing polls), POP3 and SMTP in C over the
  network stack and the TLS Kit (IMAPS 993, SMTP 465/587 with STARTTLS);
  MIME read in C - multipart, base64 (the Compression Kit's), quoted-
  printable, headers' encoded words, character sets - a **Mail Kit** any
  application that sends or reads a message could use; messages kept
  under `/Home` for reading with no network; passwords in the **keyring**
  (step N8's, designed now); **notifications** posted through
  `/Notifications` when mail arrives, as Diego asks, with the Do Not
  Disturb and per-application settings it already has.
- **Writing a message is Write's**: `richtext.lua`'s paragraphs, runs and
  styles, the caret and typing (`textedit.lua`, moved out of Write for
  Present and Sheets), pictures as attachments - sent as HTML with a
  plain-text part.
- **Reading one is the honest question.** Plain text and simple HTML are
  Write's to set; most mail is HTML made for a browser, with tables,
  styles and remote pictures. The choices: the browser's NetSurf engine as
  a kit for a message's HTML - reused rather than a third engine, with
  scripts off and remote pictures not fetched until asked, which is what
  a mail client owes its reader's privacy - or Write's setting with the
  HTML simplified to what it draws. **Decided by Diego the same day**: "i
  agree that kosmos email should use the browser native html rendering as
  most emails is html", "If the email is NOT html we can show regular text
  using the kosmos write engine". So a message's HTML is drawn by the
  browser's engine as a kit - scripts never run, remote pictures fetched
  only when asked - and a plain-text one is set by Write's engine, wrapped
  to the window, its links pressable and its quoted lines shown as
  quotes; a message with both is shown as HTML, with the text a switch
  away.
- **Designed before it is written**, the four documents, with made-up
  messages in the mockup - never a real mailbox.

**AGREED, 7 October - one window chrome: the header is the title bar,
everywhere.** Diego, on the M700, of Tracker's Connect to Server window - a
title bar of its own above it, a thick frame, its fields and buttons in an
older style: "why is the connect to server looking like it has different
button styles", "and the old window chrome?", "we need to get rid of the old
window chrome as we are staying with the new one only", "that does away
with the extra titlebar". So **every window's header is its title bar** -
the three lights in it, dragged by it, double-clicked to maximise - and the
old chrome, a title bar the window manager draws above a window, goes: from
the window manager, from the looks that chose it, and from every window
that still opens without a header, each given one. Its controls in the
same kit style as every other window's. First the list of windows still on
the old chrome, then the change, the gate's pictures held to it.

**AGREED, 7 October - a project's C used by its file, and suggested.**
Diego, reading the Mandelbrot template's `use("mandelbrot.elf")`: "why are
we using use command from lua to use a .elf file", then "what if we just say
use "fractal.c" as another source file, although we are linking the
binary", "that way we can have the sense that is all one big project with
sources in different languages and it all just works", and "calling a
function from lua into C would open the syntax helper to help write code
easier" - "yes, put both on the roadmap".
- **`use("fractal.c")`**: each C file of a project that Lua calls declares
  its kit under its own name (`KOSMOS_KIT(fractal)` in `fractal.c`), and
  `use("<file>.c")` is that file's table in the image the project was built
  into - still nothing loaded at run time. Several C files, several tables.
  F6 says in Problems when a `.c` declares no kit or one under another name.
  The templates, the examples, the tutorial's part three, and Doom's and
  Quake's `use("doom.elf")` move to it; `.elf` names are kept working
  until they have.
- **Suggestions for a project's C, from Lua**: the IDE reads each project
  `.c`'s `KOSMOS_KIT` block for the names Lua sees, and the comment above
  each function for how Lua calls it (`/* fractal.fill(surface,
  iterations) */`), so `fractal.` offers `fill(surface, iterations)` with its
  comment as help, as `ui.` and `gfx.` do (`cdoc.lua`); and a Lua call to a
  name the C does not register is a Problem. The suggestion box drawn and
  agreed first.

**AGREED, 7 October - a C app is its image; no Lua file needed.** Diego:
"so any app is at least 1 lua file and 1 image file?", then "my only gripe
is that c only app require a lua file to run", and "yes put it on the
roadmap"; and earlier "double clicking an .elf file should run it?" - "it
does not do that now". The Lua file a C app has today is there for its
header - what it is, its name and icon, what it needs, what it opens - which
the Deskbar, Tracker and the grants read. So the header moves into the C:
- `KOSMOS_APP("kosmos: program", "kosmos: name Primes", "kosmos: needs
  network")` in a `.c`, the same words a Lua header has, which the build puts
  in a section of its own in the `.elf`; read from there (where
  `elfimage.c` already reads an image before it runs) by everything that
  reads a Lua file's header today, by one parser.
- **An image that says it is a program runs as one**: typed by name,
  double-clicked in Tracker, listed in the Deskbar, straight into its C's
  `main` - one `.c`, one `.elf`, no Lua.
- **Grants as for anything else from where it lies**: an image in `/Home` is
  given what a Lua program in `/Home` is - the network if it asks, not the
  keyring.
- **Double-clicking a Lua-and-C project's `.elf`**, which holds no program of
  its own, runs the Lua file that names it (`-- kosmos: image`), or says
  "a built image; open its project to run it" when none does.
- New Project's C app becomes one file; Primes and Plasma lose their Lua
  starters.

**AGREED, 7 October - the IDE's panes resized by dragging.** Diego: "one
problem i see with the kosmos ide is that the views are not resizable like
the project sidebar and the bottom bar with output, problems, console,
search views", "i need to be able to resize them to see more of whats
there". The edge between the sidebar and the editor dragged across, and the
edge above the Output, Problems, Console and Search panel dragged up and
down - the pointer showing it can be taken there, each pane kept to a
sensible least, a double click putting it back, and the sizes remembered
with the project's other settings (`prefs.lua`). Through the kit's
`ui.splitter`, which exists and nothing uses yet, so every window with
panes can have it the same way - Tracker's sidebar, Preferences', Mail's
three panes.

**DONE, 7 October (0.11.53, `testing.md` 18.446) - the launcher's sections
as a sidebar, browsed by hovering** (`docs/launcher.html`; Diego: "yes to all, go ahead" - the
menu's pause, opening on All, a Recent row as its own step after, the panel
820 wide). Diego: "right now is
hard to find apps in the new app launcher because there are many", "the
categories are good but they are small and hard to click", "i want to
convert the categories into menus (like a sidebar of items) where i can
browse with the mouse without needing to click down and hovering the
categories will show the apps in the category as its now", "its crucial
that i can navigate all the menus without clicking down as we do now with
the old menu", "lets mockup before changing it". Drawn: All, then the
Deskbar menu's sections as rows 46 high down a 236-wide column, each its
icon, name and count; resting on one shows its applications in the grid
beside it, with a menu's pause so heading across to the grid does not
switch rows; a click only to start something; search still across every
application; the keyboard's Up and Down through the rows; the panel 820
wide. Four questions asked on the page.

**AGREED, 7 October - a window made active by resting the pointer on it.**
Diego: "theres one feature i love from old unix systems", "once you hover
an app with the mouse for 1 second (configurable in preferences) the window
becomes active (as if you clicked it)". X11's focus following the mouse,
with its auto-raise: the pointer resting on a window that is not the active
one for the delay - 1 second by default - makes it active and brings it to
the front, exactly as a click on it would, without the click reaching the
window. In the window manager (it knows where the pointer is and which
window is under it, and already raises and focuses on a press), not in
each application. **Preferences**: on or off, and the delay, from a
quarter of a second to three. Not while a button is held (a drag passing
over windows), not for the Deskbar, the dock, menus, popups or the
backdrop, and moving the pointer before the delay ends starts it again.

**AGREED, 7 October - Photo Viewer zooms.** Diego: "image viewer needs a
zoom function, right now it shrinks the size to the size of the window",
"I want to have options like the piece attached" - a menu of four, as
macOS's Preview has them: **Actual Size** (Ctrl 0), **Zoom to Fit** (Ctrl 9,
what it does today), **Zoom In** (Ctrl +) and **Zoom Out** (Ctrl -), the one
in force ticked. In the header's menu with their keys. Zooming steps through
fixed sizes (25% to 800%) and keeps the point under the pointer where it is
when it comes from the wheel (Ctrl and the wheel); a picture larger than the
window is moved by dragging it and by the wheel, with its scale shown in the
header. The scaling is the gfx Kit's (`surface:stretch`, the scaler Photo Viewer uses today), so a zoom is
one C call a frame and never a loop in Lua.

**To mend - the desktop-icon read in `arm-display-4`** (found 7 October,
three full gates running): the name before the last in the first column
read at row 220 where the finished layout has it at 241 - a picture caught
while the desktop draws the larger icons in stages, which the check's own
"still for a second and a half" did not outlast under the gate's load. Each
time 79 of 79 alone. To wait for the desktop's word that it finished laying
out, rather than for the screen to hold still.

**Paint is in Demos until then** (0.11.512, `cleanup.md` decision 1): it
opens, saves and undoes nothing, so it is the brush path's demonstration
rather than an application.

**WANTED, 7 October - Paint, redesigned as a serious image editor.** Diego:
"paint needs a massive redesign with more features and more professional
tools". Designed first, its four documents (`CLAUDE.md`, *And an app is
designed before it is written*), with these asked of Diego before the
feature set is fixed: which application it is after; whether it is pixels
alone or pixels and shapes; layers; and what it opens and saves. The
premise holds - brushes, selections, filters and the file formats are kits
another application (Photo Viewer, Write's pictures, Cafesa3D's textures)
could use, in C where they are loops over pixels.
**Decided the same day**: after **Pixelmator Pro**; **pixels, with shape
tools** - rectangles, ellipses, lines and text as editable shape layers until
flattened; **layers with blend modes** (opacity, shown or hidden, the order,
multiply, screen, overlay and the rest); opening and saving **PNG, JPEG,
WebP, GIF and BMP** - and **PSD planned for later**, as the format that keeps
the layers ("plan for psd in the future because we want to store layers as
well in a format"), so the document model is Photoshop's shape from the
start: layers, their modes and opacities, groups, masks to come.

**WANTED, 7 October - Format Code in the IDE.** Diego: "the kosmos ide
needs a format code button that makes the entire code beautiful and human
readable with correct indentation, spaces, etc". A **Format** tool among the
IDE's tools (and a key), for the file in front: Lua and C each set out in
the system's own style - indentation by structure, one space around
operators and after commas, blank lines between functions kept to one,
trailing spaces gone - as one undoable step, the caret kept on its code.
**A formatter is a kit**, since Text Editor, Cafesa3D's Script panel and a
pre-save check could all want it: `luafmt.lua` over `lualex.lua`, and C's
over `clex.lua`, the lexers the IDE already colours with, so a comment or a
string is never rearranged. Drawn and agreed before it is built.

**AGREED on 7 October - Kosmos Mail, built as an IDE project and shipped
as one.** Diego: "for the mail app, lets build it in kosmos ide!", "so the
app itself is an kosmos app example!", "so we code the app in lua and
whatever C needed, and we put it as an example of a serious system shipped
app that the user can even make a copy and modify on his own". So Mail's
source is a project of the IDE's shape - its Lua, any C of its own built by
TinyCC, `-- kosmos: image build/mail.elf` - shipped in `/Kosmos/Apps` to be
used and in `/Kosmos/Examples` to be opened, copied, changed and built. The
premise holds: IMAP, SMTP, MIME and the rest are the **Mail Kit**, the
system's, which another application can use; what is in the project is
what is Mail's alone. Designed first, its four documents, after the IDE's
examples.

**WANTED, after Kosmos Mail - Calendar, after Apple's.** Diego, 6 October
2026, with five pictures of macOS's Calendar: "then i want to build a
calendar app inspired in the mac os calendar app which is simple and very
intuitive". Assessed, not designed:
- **The window, after Apple's**: Day, Week, Month and Year, chosen at the
  top, with Today and the arrows; the calendars down the side, each with
  its colour and a box to show or hide it (one's own, Birthdays,
  Holidays); a small month at the foot of the side to jump with; today
  marked in red. An event made by a click on a day or a drag down the
  hours, and edited in a panel at the side - its name, place, start and
  end or all day, repeats, alerts, notes; a holiday shows what it is and
  how it repeats. Native, drawing its own pixels, as Write does.
- **What it stands on, as kits** (the premise): the days' arithmetic is
  `clock.lua`'s, already the one door to the calendar (`clock.days`,
  weekdays, months), with the week's first day a setting; **iCalendar**,
  read and written - events, repeating rules (RRULE: every second Monday
  of October), exceptions, time zones - a **Calendar Kit** in Lua, which
  Mail wants too, for an invitation in a message; events kept as `.ics`
  files under `/Home/Calendar`, a person's to copy; holidays as a
  calendar subscribed to by its `.ics` address, over HTTPS through the TLS
  Kit, kept and refreshed on its own clock.
- **Alerts when the window is closed**: an event's alert must come whether
  or not Calendar is open, so something that is always running holds the
  next one's time and posts it through `/Notifications` when it comes -
  a small part of the notifications server or a server of its own, which
  the design decides; Reminders, later, would use the same.
- **Then**: Google Calendar beside Mail's Google account, through CalDAV;
  invitations sent and answered by Mail.
- **Designed before it is written**, the four documents, with made-up
  events in the mockup.

**WANTED, not scheduled - sharing files over the network, both ways.**
Diego, 5 October 2026: "Add to the roadmap the need for a network file
sharing server and client", "Perhaps SMB? Samba in Linux for example".
Assessed, not designed:
- **SMB, version 2 and 3, and only those.** It is what the Mac's Finder,
  Windows and every NAS speak without anything installed, so a share on any
  of them opens here and a folder here opens there. SMB 1 is left out: it
  is the old, insecure dialect every current system has turned off.
- **The client first**: a share mounted into the namespace - under
  `/Network`, or beside the sticks in `/Drives` - so Tracker, the Open
  window and every program reach it as they reach a disk. A server in C,
  speaking a declared shape as `diskfs` does, over the network stack's TCP
  to port 445. The candidate to vendor is **libsmb2** (Ronnie Sahlberg, C,
  SMB2/3 with signing and encryption, small, made to be ported), rather
  than writing the protocol from its specification.
- **The server second**: folders of `/Home` offered to the Mac and others.
  **Samba itself does not fit**: it is hundreds of thousands of lines built
  on POSIX - processes, `fork`, sockets, a Unix file system - which Kosmos
  does not have and will not (`design.md` 17). A small SMB2/3 server of
  Kosmos's own, a few dialects and the commands Finder and Windows use,
  is the honest size of it.
- **What it needs from the rest**: sign-in, NTLMv2 at least, and SMB 3's
  signing and encryption (AES-CMAC, AES-CCM/GCM) in the Crypto Kit, in C;
  file data through regions, never through Lua strings (*control by
  message, data by shared memory*); and nothing on the desktop waiting on
  a slow share - the server holds a caller's reply and goes on answering
  (*nothing waits on hardware*).
- **Under QEMU first** (simulate, don't wait): the Mac's own File Sharing
  and its `smbd` as the far end, through QEMU's network.
- **The windows** - a share in Tracker's sidebar, "Connect to Server",
  what is shared and to whom in Preferences or Servers - designed before
  they are written: feature set, mockup, architecture and diagram
  (`CLAUDE.md`). **The mockup DRAWN on 5 October, for Diego to change**:
  `docs/sharing.html` - Tracker with a share open, Connect to Server, a
  server seen and not signed into, a share gone away, and File sharing in
  the Servers window - with six questions that are his. **The look AGREED
  the same day** - Diego: "it great how it looks". Next before any code:
  the feature set, the architecture and the diagram, and his six answers.
  **Answered and DESIGNED the same day** - Diego: "yes to all", "lets
  start building": `docs/sharing.md`, `docs/sharing-architecture.png`. Shares
  at `/Network/<server>/<share>` (the stack keeps `/Network`'s operations, a
  second capability answers its files), read-only first, guests off, a
  keyring for remembered passwords, Servers for sharing; libsmb2 vendored,
  pinned by commit; tested against a Homebrew Samba run as the user on
  port 4450. Steps N0-N9, then read-write, discovery and the server side.
  **N0 DONE on 5 October** (`testing.md` 18.405): the peer and libsmb2,
  every dialect, on the Mac. **N1 DONE the same day** (18.406): MD4, AES-CMAC
  and the SP 800-108 KDF on BearSSL. **N2 DONE the same day** (18.407):
  `smbfs` and the SMB Kit, `share connect` at the prompt, signed and sealed
  against Samba. **N3 DONE the same day** (18.408): a share is a folder at
  `/Network/<server>/<share>` - `ls`, `cat`, `cp`, Tracker - read only, a
  silent server answered for from memory as last heard. **N4 DONE the
  same day** (18.409): every dialect from 2.0.2 to 3.1.1 signed and 3.0 to
  3.1.1 sealed, each held to what a relay saw on the wire; one byte changed
  on the way - HMAC, CMAC and CCM - refused in words with nothing handed
  over; and libsmb2's `smb2-signing.c` replaced through the build by the
  kit's CMAC, keyed once (34.6 to 14.3 ms a signed megabyte on an ARM
  core, 4.6 to 0.8 with AES-NI). **N5 DONE on 6 October** (18.411): gone
  away and back - a server silent for ten seconds with something asked, or
  whose connection closed, is away; a read in flight ends in words, a
  folder is answered from memory marked as last heard; tried again at 2,
  4, 8 seconds up to a minute and signed into again by itself from the NT
  hash kept - a new session and tree; `share retry` is Try now, `share
  status` says when the next try is, `share disconnect` forgets one away.
  **N6 DONE on 6 October** (18.412): the windows, to the mockup - Tracker's
  Network group (servers live, amber or locked, their shares, Connect...,
  All of the network), the trail `Network > server > share` with the
  globe and "over the network", the status line naming the server, the
  dialect, signed or sealed, the account and bytes arriving, the Modified
  column for a share, a remembered server's page with Sign in and Forget,
  and the amber gone-away band with Try now and Disconnect, all asked on
  Tracker's own clock; Connect to Server, its password's field a bullet a
  character (`ui.field`'s `secret`), the server answering before the
  password, a share chosen from the server's list (`SHARE_OP_SHARES`) and
  several shares on one session; the Open window's Network group; File
  sharing in the Servers window, drawn and disabled until N12. **N7 DONE on
  6 October** (`testing.md` 18.413): the M700 against Diego's Mac's own File
  Sharing - SMB 3.0.2 signed, his home folder and Public Folder listed in
  Tracker, File Sharing switched off and on and the share back by itself
  with no password asked. **Next: N8, the keyring** - designed as its own
  piece, `docs/keyring.md`, and sharing's N8 its step K5.
  **FIXED on 6 October, found by N7 on the M700** (`testing.md` 18.415):
  Diego's Mac at 192.168.1.38 was called "192" - smbfs named a server by
  NTLM's TargetName, a domain's field, which macOS's server filled with a
  piece of its address. It takes the computer's own name from the same
  challenge now (NetBIOS, or the DNS name's first label), and the whole
  address when none is given. **Wanted**: whatever name macOS sends there,
  read off the M700's log, so the decoder's macOS case is a capture rather
  than a challenge built by the specification.
  **Wanted, found by N4**: ARMv8's AES instructions in the Crypto Kit -
  CMAC and CCM are then most of what a signed or sealed megabyte costs on
  ARM (`sharing.md`, *What the Crypto Kit gains*); and libsmb2 offers only
  CCM, so 3.1.1's GCM and GMAC wait for upstream or a step of their own.
  **Found by N3**: x86-64's network
  receives about 0.14 MB/s under QEMU, ten times slower than ARM's (2 MB by
  `fetch`: 13.2 s against 1.2) - **FIXED on 6 October** (`testing.md`
  18.410): the card was on MSI-X with no queue given a vector, so it never
  interrupted and the stack read frames on its tenth-of-a-second deadline;
  the same 2 MB now in 93 ms; and a `LIST` carrying each name's facts is worth building for
  `/Home`, `/Drives` and shares (`sharing.md` question 6). **Found**:
  a password typed at the prompt is shown as it is typed - the console has
  no unechoed read. **Left at N6** (`sharing.md`, *N6, as built*): three
  servers implement the console's protocol, and Connect to Server is now
  the door where a password is not shown.
  **Found by it, and wanted for its 1 GB copy**: `/Home` taking a write in
  pieces (a copy stops at 1 MB today), and the network stack's 16 KB
  receive ring sized by measurement, with TCP window scaling (about
  30 MB/s is its ceiling now).

**A settings kit, for any application to keep its settings.** Diego, 4
October 2026: "There should be a settings kit that allows an app to store
and read settings". Each application read and wrote `/Home/Preferences/
<name>` by hand - its defaults, the read-modify-write that keeps another's
keys, the folder made if missing - a dozen times over. One kit for it,
`use("/Kosmos/Libraries/prefs.lua")`: `prefs.open(name, defaults)` gives a
table whose fields read the setting or its default, and `:set(key, value)`
or `:set{...}` writes at once, as text (`tabletext`), keeping every key it
did not touch; a default is stored as nothing, so it follows the
application; the name is one word and nothing with a `/`, so an application
reaches its own file under Preferences and nobody else's. Then every
application that keeps a setting moved onto it - Terminal, Text Editor,
Music, the IDE, Log View, Browser, Tracker, Clock, the dock, Notifications -
and Preferences' own `settings.get` and `settings.set` through it. Diego,
the same minute: "So apps use that kit instead of inventing their own way" -
**held, not hoped**: a host check fails the build when any application,
program or library names `/Home/Preferences` itself, the kit being the one
file allowed to. **Done the same day** (`testing.md` 18.374).

**An installed application built for older protocols says so.** Diego, 4
October 2026, on the M700: "launching doom raises an error and does not
work". Doom's image was the 0.10.205 stick's, and an installed application
carries its own runtime (`docs/elf.md` step 5), so it spoke the program
store's protocol as it was before 0.10.221 gave a launcher its name and the
chunks another size - and read `ui.lua` misaligned: "ui.lua:1: unexpected
symbol". Doom, Quake and the Super Nintendo built again and put in the
M700's `/Home/Apps` over Telnet the same hour; Doom at 62 frames a second.
**What is wanted**: a stamp of the protocol headers (`user/include/*proto.h`)
compiled into the system and into every application image, compared when
one is started, and a mismatch refused with a sentence - "Doom was built for
an older Kosmos; build it again: make install-apps" - rather than an error
from deep inside the kit. `CLAUDE.md` has said this happens; nothing yet
says it when it does. **Done the same day** (`testing.md` 18.375): the protocol
stamp, in every image, compared by the started program's own runtime; and
Diego's "Revisit all apps and adapt them to the new protocol" - every
application audited against the week's changes.

**Every setting a text file a person can read and edit.** Diego, 4 October
2026: "Are we making sure all the preferences and settings are stored in
text based config files under preferences", then "Nothing is stored in
binary format for settings and preferences". **They were**: `fs.write` of
a table to `/Home` stored the system's serialisation - `\0KTV`, then a type
byte and a four-byte length before each value (the M700's `appearance`,
read back the same day) - so every file in `/Home/Preferences` was binary.
So a table written to a file in `/Home` is stored as **text in Lua's table
form**, keys sorted and indented, a comment allowed; read back by a parser
that takes **values only** - strings, numbers, booleans, nested tables -
and never runs anything, so a settings file cannot carry code, and one
broken by hand is refused with where, rather than taking down what reads
it. A binary file already there is still read, and is text the next time
it is written. **Done the same day** (`testing.md` 18.373, `design.md`
8.3e).

**The dock's transparency, a slider in Appearance.** Diego, 4 October 2026:
"the new dock needs a transparency setting in appearance so i can make it
50% transparent", "a slider from 100% to 0% for the dock bar", "the icons
within the dock are not altered by that setting", and "the default
transparency for the dock bar is 25% (100% being transparent, 0% being
opaque)". So the dock's pill - its fill and its edge - drawn at that much
of its colour, and the icons, the names, the running marks and the Kosmos
button at their own. A slider row in Preferences' Appearance, beside *The
bar* and *The dock*, kept in `/Home/Preferences/appearance` and told to the
Deskbar as it moves, as those two are. **Done the same day** (`testing.md`
18.372).

**The dock's own applications, arranged by hand.** Diego, 3 October 2026:
"we need a way to move apps around the dock to reorder them as the user
wants. also how do i add or remove apps from the dock?" - which until now
was only by editing `/Home/Preferences/dock`'s `pins` by hand. As macOS's
dock does it:

- **reordered by dragging** an icon along the dock, the others making room,
  dropped where it is let go;
- **taken out** by dragging it up off the dock, or *Remove from Dock* on
  its right press;
- **kept** - an application running after the separator - by *Keep in
  Dock* on its right press, or dragged left past the separator; and from the
  launcher grid, *Add to Dock* on a tile's right press;
- **a right press on an icon**: Open, or Show when it runs; Keep in Dock or
  Remove from Dock; Quit;

each change written to `/Home/Preferences/dock` at once. After the names
over the icons, below. **Done** (`testing.md` 18.366), with
`setprop /Running/Deskbar/pin NAME` at a prompt as well, and a pinned icon
dropped after the separator let go - kept only while it runs.

**Names over the dock's icons, and the dock's numbers in a file.** Diego,
3 October: "hovering over the icons in the dock app icons should tell the
name of the app" - in the agreed drawing as a switch - and, the same night,
"the hover tooltip of the name of the app in the dock is still missing",
with macOS's: a dark pill, the name in white, centred over the icon and a
small arrow down to it. A *tip* window for it - shown and nothing else: no
press, no focus, blended so the arrow's corners are the screen - and the
dock told where the pointer is while it is over it, focus or not. The name
is the application's own (`kosmos: name`), not its window's title.
**The names done** (`testing.md` 18.364); the dock's numbers in a file not
yet. It needs the window
manager to tell the dock where the pointer is without a button (it tells
only the focused window, and the dock never has the focus), and a name
drawn above the dock, outside its own window. And: "Is these settings in a
settings text file so i can change these variables like size, margin, etc
to custom values in the future?" - not yet; the dock's height, icon,
cell, padding, corner and gap are constants in `user/lib/dock.lua` and the
window manager. They go in `/Home/Preferences/dock`, beside its pins, with
today's values as defaults, the gap told to the window manager by the
Deskbar rather than kept by both.

**A window minimised or restored shows where it went.** Diego, 3 October
2026: "can we add a simple anomation to when windows minimize and restore
from the task bar? a simple border only anomation that tells the user where
the window went! right now when minimizing iut just dissapears! it needs to
be fast like 0.5 sec at most for the whole animation but a border only
shrinking annimation that ends up in the taskbar button, and then when
cliccking the minimzed app in the task bar it maximises from there to the
actiual window app position". A rectangle's outline only, drawn by the
window manager over everything, from the window's frame to its Deskbar
button when it is minimised and from the button back to the frame when it
is restored - half a second at most, eased, a few frames on the window
manager's own clock and nothing else waiting on it. A shared piece, so the
whole gate. Queued after the M700's suite, the late `/Home` stick (B) and
the screenshot key.

**Redirection at the prompt: `>` and `>>` now, `|` later.** Diego, 3
October 2026: "why cant we add shell redirection?", "like linux" - and,
of three ways put to him, "> and >> now, | later". The shell's help said
there are none because composing programs "would need a stream between two
processes, and what this system has between processes is messages and
shared memory"; that argues against Linux's mechanism - descriptors, `fork`,
a kernel pipe - and not against the feature. So, Kosmos's way:

1. **`cmd > file` and `cmd >> file`**: the shell hands the program a
   console that writes into the file - the console ABI a Terminal already
   implements (`user/kits/console`) - so nothing global, no descriptors,
   no `fork`. The file is the shell's to name, in its own namespace.
2. **Which lines are commands**: today a line with Lua punctuation is Lua,
   and `>` is Lua punctuation. The rule becomes "a line that starts with a
   program's name is a command" - which also ends the trap the help warns
   of, `grep [ f` having to be typed `/grep [ f`.
3. **Later, `|`**: a single-producer, single-consumer ring in shared
   memory between the two programs' consoles - how this system already
   moves a stream (sound, frames).

Queued after the M700's suite, the late `/Home` stick (B) and the
screenshot key.

**A shell with bash's power and Lua's language.** Diego, 3 October 2026:
"our terminal program needs a more powerful bash like shell. is it a good
idea to replicate bash as much as possible?" - answered: not bash itself,
whose language would be a second and worse one beside the Lua the prompt
already speaks, and whose behaviour stands on `fork`, descriptors, signals
and an inherited environment that Kosmos does not have on purpose; but its
interactive power, all of which fits - "yes lets do that direction for our
shell". In this order, beside redirection above:

1. **The prompt says where you are**, as bash's does (Diego, the same
   message: "the prompt needs to tell which directory the user is standing
   like bash does") - `kosmos:/Home/Photos> `, the working directory the
   shell already keeps. `kosmos_telnet.py` and the suites that wait for
   `kosmos> ` learn the new shape in the same change.
2. **Line editing** with readline's keys - Ctrl+A, E, K, U, W, a word left
   and right - and **history kept in `/Home`** across sessions, searched
   with **Ctrl+R**; today the Terminal keeps 32 lines until it closes.
3. **Tab completion**: programs, paths, applications and Lua names.
4. **Globs**, `*` and `?`, expanded by the shell from the namespace.
5. **`;`, `&&`, `||`** on exit codes, and **`$?`**.
6. **Background jobs**: `cmd &`, `jobs`, `fg` - the shell holds the
   processes it started, so no signals are needed.
7. **`!!` and `!$`**, and a file of commands run like a program, as a Lua
   file already is.

Queued after redirection's first step.

**A suite on the M700, for performance and real hardware.** Diego, 3
October 2026, asking whether the gate could run on the M700: "We could run
the test from the Mac into the m700 via telnet?", "And grab results from vnc
and telnet?", then "We could do a subset of tests on the m700 mostly for
performance tests and real Hardware". The gate stays on QEMU - injected
faults, emulated devices, `-icount`'s exact clock and eight boots at once
are what make it the same every time - and a second suite, run from the Mac
through the loop (*Build, boot and test the M700*), does what QEMU cannot:

1. **The harness given a second kind of machine.** What a suite does to a
   QEMU guest it does to the M700: the log read over Telnet (`log`) for the
   lines it waits for, commands and applications by Telnet (`run`,
   `open`), keys, clicks and pictures by VNC (`kosmos_vnc.py`), boot
   options written into the served command line before a `restart`, and
   files put on it by Telnet (`put`).
2. **Real hardware**: the I219 - an address by DHCP, every frame counted
   taken, a ping and a name; the USB stick, keyboard and mouse; restart;
   the sound codec; the display's mode; each application opened and its
   picture taken.
3. **Real performance**: `gfxbench`, `diskbench`, `frames` and `latency`
   on the M700's own cores, the numbers QEMU's are not, kept per build so a
   change is seen.
4. **The in-image suite on real silicon** - the kernel's tests and the Lua
   suite on eight cores and real timers - once the test image can go on
   into the normal system and leave its TAP in the log, rather than report
   by switching QEMU off.
5. **One command, `make m700`**, inside Diego's five to ten minutes: as few
   restarts as the checks allow. Run when a change touches hardware, and
   before a build is called stable.

   **1, 2, 3 and 5 BUILT on 3 October** (`testing.md` 18.354): `make
   m700`, 126 checks in 4:37, shown on the M700's screen as it runs; 4, the in-image suite, is next. **What its first runs found**:
   - **a stick given a second** for a write it may take longer over - fixed
     in 0.10.215, thirty seconds as Linux gives a disk;
   - **Groove draws sheared on the M700**: at 1712x1080, its maximised size
     there, its clip rows come out as diagonal bands - a row length that is
     not the surface's. Under QEMU, smaller, it draws true. To fix first of
     these, reproduced under QEMU at the M700's screen size;
   - **`neofetch` takes eleven seconds** on the M700, and every Telnet
     connection pays it as its banner;
   - **the stick reads at 32 MB/s** on a USB 3 port, where the drive is
     rated well above it;
   - **This Machine is wrong on the M700**: "Keyboard virtio-input,
     polled", where the keyboard is a USB one, and "Disk none attached;
     /Home is in memory", with `/Home` on the stick - seen in the suite's
     pictures (`apps-3.png`), which is what they are for;
   - and its numbers move fifteen per cent run to run on one build - a
     history before any of them is read as a change.

**Servers and drivers restarted, from the prompt or from a system
application.** Diego, 2 October 2026, asking whether one can be restarted
"instead of restarting the computer": "based on the fact we have a
microkernel arch we can have all these serveres, drivers, etc be restarted
from the command line with a tool or from a system app". `design.md` §10's
level 2, named there as *the* architectural property and never built.
`init` already makes every server's endpoint and the kernel keeps an
endpoint alive while its maker lives (`ipc.c`, `owner`), so a server
started again on the same endpoint is reached by everyone who held it.

1. **The kernel answers what a dying server had taken.** A caller whose
   message the server had already received waits on `awaiting_reply` with
   the server's thread as its `peer`; the endpoint outlives the server, so
   nothing ever answers it. Every such caller is answered `IPC_ERR_GONE`
   when that thread ends - a crash today leaves its callers hung for ever.
2. **`init` supervises**: it keeps how each server and driver was started -
   role, capabilities, authority - and one that ends is started again on the
   same endpoints, said in the log, and given up on after a few failures in
   a short time so one that dies at start does not loop. A server stopped on
   purpose stays stopped.
3. **`restart`, `stop` and `start` at the prompt**, asked of `init` on an
   endpoint of its own, held by what is given the authority - the shell, and
   the application below.
4. **Each server made to come back, one at a time, with a check in the gate
   each**: the Intel driver and the network stack first (the stack attaches
   again to a driver that came back; open connections said lost); audio
   (streams opened again by the Synth Kit); `devices`, `binfs`, `libfs`,
   `appfs`, `drives`; `diskfs` (its journal); the xHCI driver (keyboard,
   mouse and the stick under `/Home` found again); `ramfs` (`/Temporary`
   lost, and said); the console and the window manager last, if at all.
5. **A system application**, drawn first (`docs/services.html`): every
   server and driver, running or not, since when, how often restarted, its
   lines in the log, and Restart, Stop and Start.

   **Step 1 was built for the shell** (`testing.md` 18.762: a call the
   dying process had taken is answered `IPC_ERR_GONE`). **Step 2 built in
   0.12.133** (18.1050; `docs/restart.md`): `init` keeps how it started
   each server and driver and starts one marked as coming back again, three
   times a minute; the program store and the library store are the first
   two marked. **Step 3 built in 0.12.134** (18.1051): `service`, `service
   restart`, `stop` and `start` at the prompt - not `restart`, which
   restarts the machine - asked of init on `/Services`, with a child's end
   told to init as a pulse (`SYS_CHILD_PULSE`). Step 4, each server made
   to come back: **`wgd` in 0.12.135** (18.1052) - the VPN that was on left
   with the stack and brought up again by a `wgd` started after a death,
   held throughout; **`mdnsd` in 0.12.138** (18.1055) - its port let go
   by the stack once its binder has ended, and what it published kept in a
   page init holds and announced again. `service` reached over Telnet in
   0.12.136. **Notifications in 0.12.139** (18.1056): their numbering
   kept in a page init holds, so the Deskbar shows the next banner. **The
   Intel driver in 0.12.140** (18.1057): the stack finds it gone and
   attaches again, connections untouched; to be tried on the M700 with
   Diego in front of it. **The stack itself in 0.12.141** (18.1058):
   handles numbered above the last stack's, the address and the hold kept
   in a page init holds, the card taken from the driver, the VPN's note
   moved to `wgd`'s own page, and `telnetd`, `vncd` and `httpd` listening
   again. Left from it: the Network Kit saying a connection lost on "no
   handle" to every other client, and a check with a download and the VPN
   under `kill net`. **Audio in 0.12.142** (18.1059): every program's
   audio client tends its rings and opens one again under its number with
   a server started again, its fader kept in a page init holds; left from
   it, a watch on the devices, lost with the server. Next, `devices`,
   `appfs` and `drives`.

**AGREED on 29 November 2026 - the shell, reworked for real work.** Diego:
"i feel our terminal shell is really basic", "launch a rework of our
bash-inspired shell so it can actually be used for real work. take the best
from bash, c shell, z shell and make it great!". The shell is
`shell_main` inside `init.lua`, about 1,570 lines. The rework is a library
of its own, `user/lib/shell/`: quoting, variables and expansion, `&&` and
`||`, pipes and redirection as far as Kosmos's processes carry them (no
POSIX personality, `design.md` §17), globbing with `**`, aliases, csh's
history (`!!`, `!$`) and Ctrl-R, Tab completion, a prompt with escapes,
`cd -` and `pushd`, scripting, an rc file. It is held by a host test,
`tools/test_shell.lua`. A lane writes `docs/shell.md` and the library
(started 29 November); the main session wires it into `shell_main`.
The library landed with 641 host checks; Diego agreed its eight decisions
the same day (`docs/shell.md`, *Decided*): raw keys in the console behind a
boot word, pipes in sequence then side by side, `CON_ERR_END`, five
programs reading their input plus `sort` and `uniq`, history on the disk,
`cd` to `/Home`, bash's integer division, and `case` and here-documents
next. Order: the hook-up (S1 build, S2 runner and capture, S3 programs'
input, S4 raw keys, S5 `shell_main`), then S6 integer division, `case` and
here-documents, then S7 pipes side by side, then the Terminal on the
library and `book/shell.md`. **S1-S3 and S5 built in 0.12.144** (`testing.md`
18.1061): the prompt is the library, pipes and redirects run, seven
programs read their input, `help shell` rewritten, `x86-shell` in the
gate. **S6's integer division built** with it (`arith.lua`). **Next: S4**,
the console's raw keys, then `case` and here-documents.

**AGREED on 29 November 2026 - the Kosmos Book, in HTML, read in
JetSki.** Diego: "remember you need to write the manual in html so i can
open it in jetski", "in fact we need to wrtite the kosmos book (like we
discussed about the Be Book) as an html-based book that explains the
entire operating system, how it works, its services, architecture,
devices, kits, apps and design considerations", "how to write apps in
Lua", "how to use the shell and examples", "how to do automations", "how
to monitor system components like CPU", "etc etc etc". So `book/` is the
Kosmos Book in HTML, in the Be Book's shape rather than the narrative
`OUTLINE.md` planned for a PDF: **Using Kosmos** (the desktop, files, the
applications, the shell, automations, monitoring, the network,
security), **Programming Kosmos** (applications and programs in Lua, the
UI kit, a page for every kit, the servers' protocols, drivers, C in an
application), **How Kosmos works** (the architecture, Nebula, the
namespace and capabilities, the servers, devices and the HAL, Astra,
storage, the network, media, the boot), **Design** (the principles, the
decisions, the lineage), and appendices (glossary, keys). One stylesheet;
the IDE and Cafesa3D tutorials linked, not copied. Carried in the image as
`/Kosmos/Documentation/book/` with a launcher, *The Kosmos Book*, that
opens it in JetSki, **and an icon on the desktop that is always there**
(Diego: "the Kosmos Book shortcut should be always in the destkop to
launch it easily with the browser"), as the cheat sheet's is. **Every example is run**: an example is marked in the
page with what it prints, and a suite types it at the prompt and compares;
a host check fails a broken link, a page the contents do not reach, or a
kit with no page. The shell's how-to below is its chapter, in HTML.

**Agreed the same day, and written:** the book is **light, always** ("its
a book"); **every kit, and every piece that deserves one, has a worked
example** ("i dont see an example in the gfx kit page"); the text **follows
the window's width**; it is **written as a person writes**, with no "X,
not Y" ("that is a very claude way of writing and i dont write like
that"); and it opens with a **Prologue**, *The road here*, in Diego's
voice - how he found out what an operating system was, the terminal to the
GUI, kernels and microkernels, SGI and 3D (the *Jurassic Park* scene
where it began), the ones that got away with BeOS first among them, the
systems of today, why he built his own, and the ideas underneath, which
is where the Foreword went (Diego: "perhaps we need to put the foreword
into the prologue?" - "yes do it"). Eight pages in `book/prologue/`, in
the BeOS Bible's shape, with his remaining questions kept in the pages as
comments. Its cover is `docs/bookcover.html`, in **two
versions**, Day and Night, titled **The Kosmos Operating System** with
*The Kosmos Book* beneath ("might sound like is a book of cosmos"), and no
monospace on it. **The image carries it since 0.12.155** (29 November):
`BOOK_FILES` in the Makefile, kept in its folders by `assets2c.py
--root`, shown by binfs as `/Kosmos/Documentation/book/` beside the IDE's
and Cafesa3D's tutorials its pages link to, its faces from `/Kosmos/Fonts`;
`book` opens it in JetSki (`book using/files` a page), from the menu as
*The Kosmos Book* and from a launcher Tracker puts back on the desktop
like Drive. Still to build: the suite that types every example, and the
cover as the book's opening page.

**The default desktop, 29 November 2026** (Diego: "the default desktop is
astra, with the new starlight theme and bottom centred bar and floating
dock"): Starlight is `themes.order[1]`, the look a machine that chose
nothing wears, and the dock floats by default (`settings.lua`,
`deskbar.lua`). The picture tools - `book_shots.py`, `site_shots.py`,
`run_gallery.py` - had shown the suites' desktop, the bar at the top from
the harness's `opt/kosmos/bar=top` and the look set to Night ("all
screenshtots are taken using the wrong desktop layout"); they now start
Astra whole and wear the default look unless `--look` says otherwise.

**AGREED on 29 November 2026 - a how-to for the shell.** Diego: "also
when done please write a document on how-to use the kosmos shell with
examples". When the rework above lands: `book/using/shell.html` (in HTML, in
the Kosmos Book, above - not `book/shell.md`), a person's guide
rather than the design - getting around, quoting, variables, pipes and
redirections, globbing, history, completion, scripts and functions, the
prompt - each with examples that were run at the prompt, not imagined.

**AGREED on 29 November 2026 to design - recording, a media clock and a
media graph.** Diego, asked where BeOS's audio is ahead: "Yes, design it:
recording, media clock, node graph". Designed first, as an application is:
`docs/mediagraph.md`, its pages and its diagram, for him to agree before
any of it is built.

**AGREED on 29 November 2026 - built in eight steps, G1 to G8**
(`docs/mediagraph.md`, *Steps*). Diego: "Agreed on all six, go with your
proposals". So: effects run in the audio server only, from a new DSP Kit,
and a program's own effect waits for G8 and a program that wants one (D1);
the graph is a Routing page in Mixer (D2); Recorder is an application of
its own (D3); WAV first, FLAC when the Media Kit's encoders are built (D4);
the loopback first, then a USB microphone, then HD Audio's input, with the
T14's own microphone read from the machine before it is promised (D5); and
a microphone is asked for by name, asked of the person the first time,
and shown in the Deskbar (D6). G1, the clock page, first: everything else
is stamped on it - **built in 0.12.143** (`testing.md` 18.1060). Next G2,
the DSP Kit. After step 4 of *Servers and drivers restarted*, between
its servers.

**`run_jetski.py`'s menu read on half a line** (`testing.md` 18.1074).
`menued` waits for "jetski: the menu at" and then reads the whole line with
its rows; once, the prefix had arrived and the rest had not, and the regex
found nothing (`'NoneType' object has no attribute 'group'`). The wait
should be for the line's end - the regex itself - as `K.wait_line` does.

**x86-film-load runs dry once in about half its runs** (`testing.md`
18.1056): the film's sound under four display-band spinners, the Playback
Kit's input empty for one period. Measured on 0.12.136's sources as well, so
it predates step 4's servers; to be found, with the kit's pass and the audio
server's turn beside it.

Order: after the I219's stick (*Nothing waits on hardware* step 5, its
reset done as Linux's `e1000e` does it), then 1 to 3 with the network pair of step 4, then the
drawing for Diego.

**Remote: the Mac runs commands on the M700 over the network, by Telnet.** Diego, 29
September, after a day of sticks carried back and forth for a log and a
profile: "why dont we build a python app that can run on this mac that
connects through the network to the m700 and just run commands on it", "the
server is on the kosmos side, the app lives here on the client side". His
answers to its three questions, the same day:

1. **An address from the router: DHCP**, in the network stack, with
   `/Home/Preferences/network` still able to set one by hand. The M700 came
   up as QEMU's `10.0.2.15` on a `192.168.0.x` network. QEMU's own DHCP
   server tests it.
2. **`telnetd`, a Telnet server on Kosmos** - Diego, the same evening:
   "Can we just implement a Telnet server and client?" - rather than a
   protocol of our own. A standard protocol needs no client of ours: `nc`
   on the Mac, or Homebrew's `telnet`, and a small script for what is run
   from here. The shell is run as a Terminal runs one - `telnetd` is its
   console, over TCP - and files come back through `httpd`, which already
   exists and speaks binary, where Telnet is text. Kosmos's own `telnet`
   is the client on the other side. Tested under QEMU through the
   `hostfwd` `run_network.py` already uses for `httpd`.
3. **No key**: "no key, local network only" - anything on the M700's own
   network may run commands while a development stick is booted, nothing
   beyond it can, and `telnetd` refuses a connection from outside its
   subnet. Telnet has no login and no encryption, which is the same choice.
   Chosen knowing the cost, for a machine on a home network. **Started by
   itself on development sticks only**, never on a stable one.
4. Then the round trip as one command on the Mac - profile, fetch, report -
   and `diagnose` the same way.

   **Steps 1 to 4 BUILT on 29 September** (`testing.md` 18.288): DHCP in the
   stack, `telnetd`, `tools/kosmos_telnet.py` with `find`, `run` and `get`,
   `make remote-profile`, and development sticks starting it. Waiting on
   the M700: its first lease from a real router, and the first command
   from here.
5. **Lua apps written on the Mac and pushed to the M700** - Diego, the same
   evening: "We could also even write Lua apps in the Mac and push them to
   the m700". `put` in `telnetd`, `get`'s mirror, base64 in; an `open`
   program asking the window manager to start an application, as Tracker
   and the Deskbar ask it (`/Running/wm`, which every process can reach);
   and `kosmos_telnet.py push`, a file or an application's folder into
   `/Home/Apps`, then opened. Pushed again on each save, later, if it earns
   it. Nothing in `/Kosmos` changes this way: that is the image, and still
   a stick. **BUILT the same evening** (`testing.md` 18.289): `put`, `open`
   and `push`, held on the M700's own boot under QEMU.
6. **A Servers application** - Diego, the same evening: "We might want a
   servers app that hold all servers like web, telnet, vnc, etc like the
   preferences app but with servers configuration so we can config and
   activate/deactivate network servers". **Drawn as `docs/servers.html`**,
   and Diego's word on it the same evening: "The mockup looks great". Its
   four open choices built as drawn unless he says otherwise - the screen's
   password optional, a viewer only looking by default, three servers, the
   Web Server application folded in. The drawing: a page a server - Web, Command line, Screen - each
   with its switch, its settings, who is connected and its log, and an
   overview; the Web Server application folded into it; a mark on the
   Deskbar while the screen is watched. Each server a program of its own
   that writes its state to `/Temporary/<name>`, as `httpd` does, and the
   window a manager of them, as the Web Server window is. **BUILT the same
   night** (`testing.md` 18.290): the window, `telnetd`'s sessions and log
   and a Disconnect through its name in `/Running`, the settings in
   `/Home/Preferences/servers` and the shell starting what they mark at
   boot; the Web Server window folded in and removed. The Deskbar's mark
   waits for the screen server, which is what it marks.
7. **Then a VNC server**, for the desktop itself - Diego, the same evening:
   "We can do a vnc server after Telnetd so we can remote access the desktop
   with a simple vnc client". RFB (RFC 6143) is a standard the Mac already
   speaks (Screen Sharing, `vnc://`), so again no client of ours. Frames
   over TCP are a stream the network carries, the one kind of recurring
   data that has to leave the machine.

   **How, settled on 29 September while Diego was away** - "Keep building"
   - and so his to change when he is back:

   - **The screen is asked of the window manager**, which owns every
     pixel, and never read from the framebuffer. `vncd` hands it a region
     the screen's size (`watch`); after each pass the window manager copies
     into it what it composed - the damaged rectangles and nothing else -
     and answers `watched` with the rectangles since it was last asked.
     Control by message, data by shared memory. Nothing is copied while
     nobody watches, and a region not asked about for five seconds is let
     go. Today this grants nothing new - init hands every program the
     screen, and its own comment calls that wrong - and when that grant
     narrows, `watch` is one of the things it gates.
   - **RFB 3.3**, which every client speaks and in which the server
     chooses the security: none, or VNC Authentication when the Servers
     window sets a password (the drawing's "optional"). The Mac's own
     client hangs against 3.7 and later with no password - it skips
     ClientInit and waits for ServerInit - and a server that says 3.6 or
     less is the answer libvncserver records.
   - **Keys and the pointer through the window manager as well**, not the
     kernel. A viewer's pointer is absolute, which is what the window
     manager speaks and what `SYS_POINTER_MOVE` is not (relative, and
     refused under QEMU's tablet); and the right to push keys into the
     kernel is `SPAWN_DEVICES`, a driver's, far more than a program facing
     the network should hold. A viewer only looks unless the Servers window
     says it may control - the drawing's default.
   - **In steps.** 7a, the screen, looked at: `watch` in the window
     manager, `surface:pack` in the gfx kit - a rectangle into a viewer's
     pixel format, which is a loop over pixels and so C - `vncd`, the Raw
     encoding, and the Screen page's switch and password. **7a BUILT on
     29 September** (`testing.md` 18.291), with the Crypto Kit for its
     password and `tools/kosmos_vnc.py` from the Mac. 7b, keys and the
     pointer - **with one question to settle first, and it is about
     authority**: every process can reach `/Running/wm`, and the window
     manager checks nothing a request carries, so a `remote input` request
     there would let any program type into every window. Proposed: input
     is **a capability the window manager hands out**, not a request on its
     public name - an endpoint of its own, given at launch only to a
     program whose header says `kosmos: needs desktop input` and only when
     the Servers window has said a viewer may control; everything arriving
     on it is a viewer's pointer (absolute, which the window manager
     speaks) or a key (an X keysym, turned into the key event and the
     character a keyboard gives). The Deskbar's mark (7d) says whenever
     that endpoint is held. **Diego, 30 September: "yes agreee"** -
     **BUILT the same day** (`testing.md` 18.292): `/Running/wm/remote`,
     lent to a program of the image that declares `needs desktop`, with
     `watch` moved onto it; a viewer's pointer and keys; the Servers
     window's switch; and `vncd` started by the window manager when kept.
     7c and 7d stay. 7c, a compressed encoding - zlib, through the miniz the
     compress kit already carries - when the M700 says Raw is too slow on
     its network. **7c DONE on 7 October** (`testing.md` 18.442), when
     Diego, reaching the M700 from outside the house, found raw "really
     slow" and chose it ahead of Mail: ZRLE, tiles in C (`gfx/zrle.c`) on
     one zlib stream a viewer (`compress.zstream`), a whole frame 0.7% of
     raw. 7d, the Deskbar's mark while the screen is watched. **Widened and
     agreed on 7 October** - Diego: "perhaps we can show a status icon
     beside the network and sound status icon for VNC when is active and
     Telnet when is active and connected": a status icon for each beside
     the network's and the sound's (`docs/statusicons.html`'s row) - a
     screen for VNC and a terminal for Telnet - there while the server
     runs, dim with nobody connected and lit while somebody is; hovering
     lists who, and whether they may use the keyboard and the pointer; a
     click opens Servers at that server, where Disconnect is. From what
     `vncd` and `telnetd` already publish (`netprogram`'s status), read on
     the Deskbar's own clock and never in its paint. With the notifications
     of 7 October (`netprogram.tell_connected`), so a connection is both
     said once and shown for as long as it lasts. **Asked again on 8
     October**, placed: "when vnc is sharing the screen on kosmos, can we
     add a screen sharing status symbol near the notifications bell? so we
     can tell is actively sharing the screen with a vnc client" - the
     screen's icon beside the bell, lit while a viewer is watching. **Built 0.11.78.** And, 8 October evening: "the
     status icons in the top need some tooltip like we do on the bottom dock to
     display some kind of status", "on the sharing screen it might say 'VNCd is
     sharing this screen' and stuff like that for the rest of the status icons"
     - a tooltip on every status icon at the top, saying its state in words.

**Asked on 8 October, afternoon**, while the icons were being built:
"maps needs to follow the users theme preferences", "now its just black
theme" - Maps' map to follow the chosen look, light or dark; and "at some
point we changed the rounded borders radius and i want to rever to how it
was before, smaller radius", "to all themes the same" - the window corner
back to its radius before 0.11.59's 18, one radius for every look. And
"i want to change the selector on focus follows mouse. use these options:
0ms, 100ms, 250ms, 500ms, 1 sec, 1.5 seconds, 2 seconds" - the delay's
choices in Appearance > Windows exactly those seven. And "why the app about
this machine and the cpu monitor app does not show the real name of the
cpu like Intel Core i7 Quad Core 3.5ghz or AMD etc" - the processor's name:
x86's brand string from CPUID 0x80000002-4, read once by the kernel and
passed through `/Devices/cpu`; on ARM a name looked up from MIDR; shown by
About This Machine, the CPU monitor and `neofetch`, the raw ID kept as a
detail. **BUILT** 0.11.81-0.11.82. **Found sending the games after it**: the
M700's 512 MB `/Home` refused a new 23 MB `doom.elf` with "the file is too
fragmented for 12 extents", with 261 MB free - a day of rewriting the same
large files had left the free space in pieces. Removing the old copy first
let the new one in. kfs's twelve extents a file is a limit to look at
(more extents, an indirect extent block, or the allocator preferring one
run); `make install-apps` and the M700's send could also remove before
writing. **AGREED the same afternoon - no limit**: "i dont want a
limit", and the M700's stick "Grow it in place". `docs/diskfs.md`, *No
limit*: G1 extents without a ceiling, G2 kfs grows, G3 the partition grows
on the stick, G4 new sticks start whole. **Then "cant we just format the stick ... and
just have the entire stick"**: G2 and G3 dropped; the stick is written again
with `/Home` the whole of it.

**Storage at full speed, performance first.** Diego, 14 September: "I expect
our usb drives and nvme to perform like any other os like Linux", and "it's
bad to have a nicely designed and modular system if it's slow and unusable".
USB step 6 waited for it, since the drive server would otherwise be built on
the block path this replaces - **and does not any more**: on 15 September,
with the stick's blocks from 17 to 303 IOPS on the ThinkPad, Diego put the
next measurement, `/home`'s path through the disk server and kfs, for later -
"we will measure /home later". In this order, each measured before and after:

1. **DONE - Disk Benchmark**, drawn first (`docs/diskbench.html`): an engine in
   `/lib/diskbench.lua`, a `diskbench` program, then the window once Diego
   has changed the drawing. A drive is read through its blocks and never
   written; a filesystem through a test file, removed afterwards.
2. **DONE - a baseline, and where the time goes**, under QEMU for the shape and on
   the ThinkPad for the numbers: the Kingston's blocks, `/home` on it, and the
   NVMe once something outside the kernel can reach it. **Where the time goes
   is built** (`/home/.device`, `testing.md` §18.64): under QEMU the device
   calls are 49 to 66% of a run on the kernel's disk and 70 to 86% on a
   stick's `/home`, because kfs makes one per 4 KB. **On the ThinkPad**
   (`9af841c`, 14 September) `/home` read 16.3 MB/s and wrote 4.6 MB/s, 39
   IOPS, with the device 92 to 100% of each run; the stick's blocks straight
   through the driver, 2.1 MB/s and 17 IOPS - 58 ms a request, close to the
   driver's 50 ms watch.
3. **IN PROGRESS - the largest measured cost first.** **Batching is built** (`testing.md`
   §18.65): the kernel's disk call moves up to 124 KB, kfs reads a file's
   neighbouring blocks in as few calls as that allows, and the journal writes
   in runs - under QEMU, sequential reads 3.9 and 6.2 times as fast, writes 1.7
   and 2.4. **The USB driver's request path came next**, because on the
   ThinkPad the device was almost all of a run - and its first cost was not
   the device: the driver's wait watched only the disk server's endpoint, so
   a read on `/dev/blocks` waited out a 50 ms deadline, 17 IOPS on the
   ThinkPad and under QEMU alike. **Built** (`testing.md` §18.71): the wait
   watches both endpoints, and under QEMU the stick's blocks read 759 MB/s
   and 9765 IOPS where `/home` on the same stick reads 219 MB/s and 928 - so
   the `/home` path, the disk server and kfs, is the next cost to measure on
   the ThinkPad. Under
   QEMU a write is 81 to 91% kfs, but a profile on the Mac puts kfs's own work
   at 1.3 ms for the 768 KB file, and QEMU makes CPU work large and its disk
   small (`testing.md` §18.65). On a real stick, the journal writing every data
   block twice may be the larger cost. The candidates reading found:
   `kfs`'s bytes through Lua strings; every block a write changes journaled,
   data included, so written twice; and no write bigger than the journal -
   254 blocks with the file's metadata, so under a megabyte, which Disk
   Benchmark's first run found (**those two gone** on 24 September,
   0.10.162: a file's bytes go once, outside the journal, `design.md`
   8.3b); USB reads
   of 124 KB, copied on their way; the kernel's NVMe driver, polled, one
   command at a time, 4 KB a call. What they point at: the byte path in C -
   which Diego allowed, "if you need to take the filesystem from lua to c do
   it" - a block protocol that queues on a shared ring, NVMe as a userland
   driver, and chained USB transfers.
   **The byte path in C is built** (29 September, `design.md` 8.3b2,
   `testing.md` 18.270): a file's bytes go between the disk and the
   caller's region without a Lua string - sequential reads on the ARM
   board's disk 375 to 780 MB/s, writes 277 to 367. A stick's `/Home` under
   QEMU did not move, 212 and 141, because the time saved came back as time
   waiting on QEMU's USB. **And the next cost is metadata**: a 4 KB read
   of a file in `/Home` makes six disk calls and one carries its bytes - the
   path is walked twice while an index exists (`kfs.spelled`, then
   `kfs.find`), each walk reading the inode block and the directory again.
   **Built the same day** (`design.md` 8.3d, `testing.md` 18.271): the disk
   server keeps its small reads, write-through, around its disk calls -
   random 4 KB reads 1787 to 3215 IOPS on the ARM board, 795 to 2324 on a
   stick; sequential reads 973 MB/s. A read is one disk call once its path
   is known, and 89% of a random read is now the disk server's Lua: the
   path walked twice, each directory's entries unpacked into tables each
   time.
   **Where a random read's time is, measured by difference** (29 September,
   `testing.md` 18.273), per request under QEMU on the ARM board: a request
   that touches no disk 137 us, a `getattr` 254, a 4 KB `read_into` 297 to
   329. So about 45% is the round trip itself - the namespace, the IPC and
   the table marshalled on both sides - 38% the two walks of the path in
   Lua, and the rest the region and the data. **What that points at is
   `diskfs` itself**: a declared struct for its requests, as `/Devices/audio`
   has (`CLAUDE.md`, *a server receives exactly what it expects*), and the
   walk in C - the move `CLAUDE.md` says waits for Disk Benchmark to show
   the time is there, which it now does. Its host testing goes with it, as
   `fat_decode.c` compiles on the Mac. **Done**: the disk server in C on
   `kfs.c`, speaking `diskproto.h`, on 29 September, and the Lua server,
   `kfs.lua` and the drive server's second reading of the format gone on 1
   October (`docs/diskfs.md` steps 3 and 4, `testing.md` 18.337).
   **What is left is the device side**: the
   M700's stick reads 32 MB/s on a USB 3 port (`make m700`, 3 October) -
   the USB driver's bulk transfers one at a time and waited on, which is
   also *Nothing waits on hardware*'s step 2 - and the NVMe driver, the
   kernel's, polled and 4 KB a call.
   **Taken on 4 October** (Diego: "1. Yes"; `testing.md` 18.371): the
   controller held its interrupts a millisecond apart, three to a command -
   now 40 microseconds, as Linux: 31.9 to 60.6 MB/s and 332 to 1,346 random
   reads a second, on the M700. And a read of up to 1 MB, a chain of TRBs:
   64.5. **One wait a command was tried and taken back the same day**: the
   whole command queued at once - its wrapper on the OUT ring, its data and
   status on the IN ring, both doorbells rung - fails under QEMU, whose stick
   is asked for data before it has taken the wrapper and stalls, where a
   real controller retries. Two waits rather than three - the wrapper
   waited for, then data and status as one - would keep the order, for a
   part of the 0.75 ms a command that is left; measured first, when it is
   wanted. Then the NVMe driver.

   **And a fault the same log showed**: the M700's mouse, after 2,998
   seconds, "the mouse's report failed: USB Transaction Error (4); not read
   again until it is plugged in again" - one error, and the driver gives a
   mouse up. A transaction error on an interrupt endpoint is to be
   recovered - the endpoint reset and the report asked for again, as Linux's
   `usbhid` does - and only a device that keeps failing given up. **Done the
   same day** (`testing.md` 18.376): five in a row before a device is
   given up.
4. **OPEN - for Diego, when a measurement asks**: a device writing straight
   into a client's pages with no IOMMU to fence it.

**SMP - the mechanism is finished on both boards, and new threads spread
by default.** `docs/smp.md` is the map. **All seven steps are done**: per-CPU
state, the locks, four processors each with their own vector table,
interrupt controller, timer, idle thread and runqueue, and an IPI worth a
measured 25x on a cross-core wake. A plain boot places new threads on all
of them; `thread_create_on(cpu, ...)` puts one anywhere deliberately.

**Work spreads.** Six compute-bound processes on four processors: 100% on
every core, where before the fix three of them went idle within a second
while all six were alive. The cause was preemption rather than placement -
`thread_tick` returned before `policy->tick` on every core but zero, and
`thread_wake` decided preemption about the waking core instead of the
target. `docs/smp.md` has both, and what was ruled out first.

**Placement is on by default since 0.10.22.** The last thing that held it
off was the display harness's editor phase under `SMPWORK=4`, where the
program typed into `edit` did not come back: `ipc_call` could lose a reply to
a receiver on another core. With that fixed and x86 given its TLB shootdown,
the ThinkPad ran its desktop across all eight processors, and a plain boot
now does what `SMPWORK` used to. Next for placement is seeing work rather
than runnable threads - a demo waiting for its next frame counts as idle.

Then a panic protocol - a core that panics has to *stop* the others rather
than queue behind them, and today it stops neither them nor itself. Step
seven needed no IPI on AArch64 - `as_switch` uses `tlbi vmalle1is`, which the
hardware broadcasts - and needed one on x86-64, which has it now.

### Known, and not ours to fix

**QEMU's CoreAudio backend plays at about twice speed on this Mac.** Diego,
16 September: Music "sounds like a chipmunk" under `make qemu` and is correct
on the ThinkPad. Measured at 2.09x under `-audiodev coreaudio` and exactly
1.00x under the WAV writer and under `none` at either rate, so it is not a
rate conversion and there is nothing in Kosmos to change (`testing.md`
§18.86). QEMU 11.1.1, the same install whose `hvf` acceleration does not boot
a Kosmos kernel at all. `make NOAUDIO=1 qemu` sidesteps it.

**What it cost us was a test, and that is built**: the media suite now boots a
second guest against a device that keeps its own time. Worth revisiting if a
later QEMU fixes the backend, or if sound is ever wrong on hardware in a way
this now-real-time check would catch.

### Next, in this order

**Reordered on 28 September, by Diego**: "go on with the proposed plan for
the roadmap", and after it "prioritize the gpu encoder/decoder capabilities
which will then lead to us having accelerated 2d graphics in kosmos which as
of now we dont have". So, one at a time:

1. **6zg** - USB MIDI and the Launchkey, which finishes Groove (6zh).
2. **4i** - low-latency audio: Groove and everything media lean on it.
   Steps a, b and c done 28 September: the way to the ear measured per
   note, the Synth Kit keeping as few periods ahead as the machine holds,
   and sound in a band above every program, held to a budget.
3. **Storage at full speed** - the filesystem's byte path in C (above).
4. **4h** - the GPU: video encode and decode in hardware first, and from
   the driver that takes, accelerated 2D - which Kosmos does not have.
   **On the M700 the 2D comes first since 1 October** (4h, "The M700's
   order"): the desktop, then video, then 3D through Vulkan or OpenGL.
   **Where to start, Diego on 29 September**: "Gpu do the qemu virtio-gpu
   which you can try in the Mac mini without the m700 hardware. After that
   do the m700 gpu codec and driver." So virtio-gpu under QEMU first, then
   the M700's Intel GPU: its video codec and its driver.

**29 September, Diego**: "Ok do 4i, 3 and 4 now. We will work on launch key
tomorrow" - 4i's remaining steps, storage at full speed, then 4h in the
order above; 6zg d, the Launchkey, the next day.

**And later the same day, his answers to what was his to decide**:
1. **Push** - yes (0.10.190).
2. **The M700's GPU** (`docs/m700-gpu.md`) - "Go ahead": measure software
   decode at 1080p on the M700 first; a driver of Kosmos's own from Intel's
   manuals rather than a port of Linux's; a stick for each step; and
   `SYS_DEV_MAP`'s bound raised for this device, with no IOMMU for now. And
   his question, "will that also allow us to do hardware accelerated
   desktop?": the driver's foundation - waking the GPU, its GTT, submission
   and completion - is what every engine runs on, so the **blitter engine**
   gives copies and fills in hardware, and the **display engine's plane
   register** gives page flips without a copy; blending and windows as
   textures need the **render engine's** shaders, which is a Mesa-sized
   project of its own (and the one virgl would try first under QEMU).
3. **virgl** - "Yes try to do this": a QEMU built with virglrenderer on this
   Mac, kept in `build/` beside the installed one (4h d).
4. **A development stick for the M700** - yes: `groove --report 30` for
   4i e, and the Video app's numbers for a 1080p H.264 film (the study's
   first step), on one stick.
5. **`diskfs` to a declared protocol and C** - yes, now: storage's next step
   (item 3's last paragraph), in steps lived with one at a time, as every
   other server moved.

**And the indicator, agreed the same day**: "When launching an app we do need
some indicator of the app loading", "If not the user might think it didn't
actually launch and might try again, triggering a double launch", "macOS for
instance will show the app icon in the docker bouncing while loading". Drawn
first as `docs/launching.html`, with three ways to say it for Diego to
choose - **A, the picture breathes**, Diego: "I like to try the app
breathing launcher indicator": the Deskbar shows the program's button at the moment of the click,
starting, until its first window takes its place; the window manager lists
programs still starting beside its windows and refuses a second start of
one; a failure is said on the button, and a program with no window loses it
after twenty seconds or when it ends. **Built the same day** (`testing.md`
18.277, 18.278).

**`diskfs` to C: the plan is `docs/diskfs.md`** - four steps, each lived with:
the format in C held on the Mac by the same 87 checks, the host tool on it,
the disk server in C speaking `diskproto.h`, then the Lua removed. **Step 1
done 29 September** (`testing.md` 18.279): `user/servers/kfs.c`, the 87
checks passing against it, and the same disk as the Lua's block for block
over 293 operations; two holes in `kfs.lua`'s `rename` found and fixed.
**Step 2 done the same day** (18.280): the host's disk tool on the C, and
one host Lua carrying it. **Step 3a too** (18.282): `/Home` served by
`diskfs.c`, speaking `diskproto.h`, queries scanning what they are asked
about. **3b measured** (18.283): a third off every read and `getattr`, random
reads twice as fast, and queries answered from one scan; 3c not needed.
Next step 4, the Lua removed.

**Quake on the M700, the same day** (`testing.md` 18.281): it died on start
of a stale object - the Makefile never read an installed application's `.d`
files, nor the x86 kernel's - and under that, an engine's `exit` landed in a
function that had returned. Both fixed, with `arm-nogame`, `x86-nogame` and
`rebuilds` in the gate. **Left to do**: `installed.pairs` strips every
application's image into one shared `build/installed/<arch>/` on each call,
and `arm-launch` and `arm-media` call it at the same time in the gate - a
staging directory of the caller's own.

**And a gap in the gate, noticed the same day**: `arm-cafesa3d` hung once for
720 s in a `prepush` and left nothing to read - the suite prints at its end,
and the gate killed it before then - and passed alone and in the next gate.
A suite the gate stops should leave what its guest had said.

**And one noticed on the way, not yet done**: three drivers wait for their
device a fixed number of loops rather than a time - `hal/virtio/blk.c`,
`snd.c` and `gpu.c`, 100 million each - and give up with a failure while
the device may still be working on the request. How long that is under
QEMU on a busy Mac is anybody's guess. It is the one explanation found for
`arm-script` failing once in a gate with Cafesa3D's save answered "a pointer
this process may not use" - `SYS_ERR_FAULT`, which a block request that
timed out returns - and passing alone and in the next gate; a hypothesis,
kept with that run's log, not a finding. The fix is a class, not an
instance: a deadline in the counter's time, and a line in the log when one
expires, so the next time it happens it says so.

**And a fix he found the same day**: Doom and Quake "will get the desktop
stuck for a second and then run", and "Every os currently does that" -
start an application in the background and show it when it is ready.
**Done** (`testing.md` 18.275): the window manager reads an installed image
a window a pass and answers when the program has started. What is left is
the kernel's copy of the image into the process - a few milliseconds on
the M700 - which sharing an image's code (`elf.md`) would remove.

The order before this one follows, and what it put first - USB - is built.

**Reordered on 2026-09-11, and USB went to the front.**

The evening that did it is in `docs/thinkpad.md` §6a: the machine would not
boot with a 64 MB disk, and the disk is 64 MB of *memory* because **Kosmos
cannot read the stick it booted from**. GRUB has to shovel the whole
filesystem in as a module before the kernel starts, and on that laptop the
image arrives with eleven contiguous pages already corrupted. The workaround
was to make the disk smaller.

So the next thing is not a subsystem this system lacks in the abstract. It
is the one that makes the machine Diego owns behave like a computer:

0. **IN PROGRESS - USB.** xHCI, then enumeration, then a mouse, then bulk transfers, then
   mass storage, then another machine's drive - FAT32 and exFAT, read-only
   first - then Ethernet. Each step ends in something visible, and two
   of them are worth the whole milestone on their own:

   - **mass storage deletes the loader-disk problem.** No module, no
     relocator, no ceiling on what can be carried.
   - **Ethernet puts the network stack on real hardware for the first
     time.** ARP, IP, TCP, DNS, `host` and the browser are written and have
     only ever run against virtio-net under emulation. The T14 has no RJ45
     and its WiFi is an AX201 - a CNVi part, with the MAC inside the chipset
     and no public documentation - so a USB-C Ethernet adapter is the
     shortest path to metal, and those chips need no firmware and no crypto.

   **Another machine's drive is Diego's step**, 14 September: his flash
   drives hold files he wants in Kosmos, and they are FAT32, or exFAT when
   they are big. Kosmos's own reader, a server in C, read-only first; writing
   to them comes later and deliberately (`README.md`).

   **Where the stack lives is settled**: in userland, as servers, not in
   `hal/`. `docs/drivers.md` is the record. The three kernel primitives a
   driver outside the kernel needs have landed, and the first such driver -
   QEMU's power button - proved them, so xHCI is a driver rather than kernel
   work.

   **Step one is built (0.10.48): the controllers are up.** Every xHCI
   controller is found on PCI by its class, taken from the firmware, halted,
   reset, and its ports read, by a driver in a process. `docs/usb.md` is
   the account and grows with each step.

   **Step two is built (0.10.54): devices are named.** Each controller is
   given its rings and interrupter and started, each device a slot, an
   address, and its descriptors read, by interrupt - MSI-X, which the PC
   board gained for it. On the ThinkPad it named three devices of five, so
   since 0.10.55 a failure says why and gets a second attempt, and the
   driver stays, naming devices as they are plugged in and pulled out.

   **Step three is built (0.10.61): a USB mouse moves the pointer.** Diego's
   call, on 13 September - "yes / lets make the mouse work" - because his USB
   mouse did nothing on the ThinkPad's desktop. The board adds it into the
   position the TrackPoint moves, and the driver waits on every controller at
   once (`usb.md` §5). **On the ThinkPad it moved, in jumps**: read by its
   Report descriptor since `a543f20`, and with ERDP written high half first
   its reports came on a deadline rather than by interrupt - fixed that
   night, and smooth on the machine the next morning: 13736 reports, none
   found by looking.

   **Step four is built (14 September): bytes each way on a stick's bulk
   endpoints.** Diego's word once a plug stopped holding the mouse. A stick's
   configuration is read for SCSI over Bulk-Only, both bulk endpoints are
   configured, and one command goes through them - INQUIRY, a wrapper out, 36
   bytes in and a status in - with what the stick says it is on its line
   (`usb.md` §6). Next: mass storage, then another machine's drive.

   **Step five, mass storage, approved on 14 September** - "usb step 5 sounds
   good. go for it." - in six parts, each ending in something visible: **5a**
   the stick's size and its first blocks read; **5b** Reset Recovery, for a
   stick that stalls; **5c** the kernel's interrupt wait also taking an
   endpoint; **5d** a block protocol, a declared shape in `blockproto.h`,
   served by the driver; **5e** kfs on the boot stick's Kosmos partition, as
   `/home`, read and written; **5f** the new stick layout - that partition
   beside the boot one - and the loader naming it, offered as an experiment
   beside a stick that has booted. The five calls under it are in
   `README.md`.

   **5a is built (14 September): a stick's size, and its first blocks.**
   TEST UNIT READY with REQUEST SENSE, READ CAPACITY (10), and READ (10) of
   block 1 and the last block, each checked for a GPT header, through
   `storage_decode.c` (`usb.md` §7). On the ThinkPad the boot stick itself
   will answer.

   **5b is built (14 September): a stick recovered.** Reset Recovery after a
   command goes wrong - the class reset, then each bulk endpoint's halt
   cleared on the controller and the stick - and the command sent again
   once; REQUEST SENSE after any command the stick fails. The usb check boots
   with `opt/kosmos/stickfault=signature` to make QEMU's stick stall
   (`usb.md` §7).

   **5c is built (14 September): one wait for interrupts and callers.**
   `SYS_IRQ_WAIT_ANY` takes an endpoint and answers `IRQ_WAIT_CALLER`, a line
   with an interrupt first, with no wake lost between the endpoint's lock
   and the lines' (`usb.md` §7).

   **5d is built (14 September): the block protocol, served by the driver.**
   `blockproto.h`, `/dev/blocks` read only for every program, and `sticks`,
   which prints a stick's partitions through it; one read moves at most 124
   KB, because one Normal TRB carries at most 131,071 bytes (`usb.md` §7).

   **5e is built (14 September): `/home` on a stick's Kosmos partition, read
   and written.** With `opt/kosmos/home=usb` the disk server keeps kfs on the
   first Kosmos partition a stick holds - found through `/dev/blocks`, written
   through an endpoint only it is given, and waited for once, because the
   shell decides where `/home` is from one read - with SYNCHRONIZE CACHE (10)
   after each write to the journal's header; and a unit is made a name, after
   reading found that a stick plugged in later would have taken `/home`'s
   requests (`usb.md` §7).

   **5f is built (14 September): a stick whose `/home` is a partition of its
   own.** `make MEGA=1 x86-usb-image USB_HOME=partition` puts the kfs disk in
   a Kosmos partition beside the ESP and its GUID on the stick's command line,
   which the loader passes on unchanged; the disk server takes the partition
   by that GUID; the kernel keeps its whole command line; and `run_uefi.py`
   boots the stick through OVMF to `/home` on it (`usb.md` §7). **It booted on
   the ThinkPad the same day** - `/home` on the Kingston's own partition, a
   file written and read back - with the desktop about 20 seconds late, not
   yet explained.

   **Built as 0.10.64-development** (`986a627`, handed to Diego to try on
   the ThinkPad), asked for by Diego on 14 September: the disk server's search for the stick, counted and reported by
   `diskinfo` in the log's own seconds, to find those 20 seconds; a stick that
   does not do SYNCHRONIZE CACHE - the Kingston answers ILLEGAL REQUEST,
   20h/00h, to every one, twice a commit - told once and not asked again;
   `log save`, the whole log to a file on `/home`; `diagnose`, asked for the
   same night - "a log file of things you need so I can send it to you for a
   full diagnosis ... instead of photos of logs" - which puts the build, the
   machine, its devices, the disk, the sticks, the processes and the whole log
   in one file on `/home`; and `make stick-log`, which reads that file off the
   stick on the Mac and never writes it, so a diagnosis reaches this Mac as
   text rather than as photographs of a screen.

   **Asked for by Diego on 15 September, after reading 0.10.65-development's
   diagnosis**:

   - **The stick starts the desktop by itself.** "i do type wm at the prompt,
     i think the desktop should start automatically yes upon booting". The
     shell already starts what `opt/kosmos/boot` names, so the stick's
     command line says `boot=wm`; the prompt is still there when the window
     manager ends. **Built**: `USB_BOOT ?= wm` in the Makefile puts
     `opt/kosmos/boot=wm` on the stick's command line, and under OVMF the
     desktop came up with nothing typed; `USB_BOOT=` makes a stick that
     stops at the prompt.
   - **The loader says when it ran**, in seconds of the counter it shares
     with the kernel: when it started and when it handed over. The kernel's
     first line came 16.6 s after the counter's zero, and Diego picks the
     stick with F12 and it "boots instantly" - so that time is the
     firmware's or the loader's, and one line tells them apart.
   - **The Processes window has no idle row.** "lets remove the idle process
     from the processes app as its confusing as it looks like there is a
     process consuming most of the cpu all the time". The row was the
     window's own, made from the kernel's idle ticks - 99% at the top of the
     list on an idle ThinkPad. The shares stay a share of every tick, so an
     idle machine reads near nothing, the kernel's row stays, and Monitor
     still draws what is idle. **Built** (`testing.md` §18.74): the shares come from
     `/lib/procshare.lua`, tested on the Mac.
   - **Music opens the song Tracker gives it.** Opened from Tracker on the
     ThinkPad, Music said "(nothing to play in /home)" beside a Tracker
     window listing the MP3 in `/home` - being found. **Music now says why
     its list is empty** (`testing.md` §18.72), in the window and as a
     `music:` line in the log `diagnose` keeps. The cause on the ThinkPad is
     not found: under OVMF the same stick image, with a sound device, after
     `diskbench` and `diagnose`, and Music launched as Tracker launches it,
     listed the song every time.

   **Step 6, drives**, designed in `docs/drives.html` and
   decided with Diego on 14 September: Tracker's sidebar as Places, System
   and Drives with each filesystem's type, `/drives/<label>`, one Open and
   Save window for every app, a Drives app that shows before it changes
   anything, and other machines' FAT16, FAT32 and exFAT read, read only, with
   names found without regard to case - NTFS left out for now. **Built in six
   pieces, in Diego's order**: 6a, the FAT reader tested on the Mac, is built
   (`usb.md` §8) - **6a DONE**; **6b DONE** (16 September), the drive server
   and `/drives`, with FAT16 and FAT32 volumes named, listed and read: ten
   checks on a stick carrying two volumes, and a control watched failing
   (`testing.md` §18.87). It was marked done once before it was: the first
   green run used a fixture with one volume and a substring check, which a
   stride bug in the listing reply also passed;
   **6c DONE** (18 September), Tracker's sidebar and trail - the
   three groups are built and drawing: `Places` holding Home and Desktop as
   `drives.html` draws them, `System` folded away, and `Drives` fetching
   `fs.volumes()` lazily when it is opened, never on the way to a first
   frame (`mount_roots` records what probing mounts at startup once cost:
   18.4 seconds, with the desktop looking hung). `ui.tree` gained `heading`,
   `quiet` and `note` for it, and a fix so a node that *starts* open fetches
   its children at all.

   **The pane is 210 pixels, Diego's call on 16 September**, out of four
   options. At 150 only a short name and type fitted together, so
   `KOSMOS HOME kfs` and `PHOTOS 2024 FAT32` suppressed the filesystem while
   `BACKUP FAT16` drew it - a feature that works under QEMU, where there are
   no drives, and vanishes on the ThinkPad, where there are. Photographed on
   x86 with the mtools fixture attached: `PHOTOS FAT32` and `BACKUP FAT16`,
   dim and to the right. The file list loses 60 pixels and both display
   harnesses are unchanged at 118 and 116. **DONE on 16 September, the clickable trail**: every
   segment of the path is a target that navigates to it, the last one
   excepted because that is where you already are. A segment's target runs
   to the start of the next, so the ` > ` between two names belongs to the
   name before it - measured, after a click three pixels inside a separator
   did nothing and looked exactly like a broken handler.
   **DONE on 16 September, a second click opens a sidebar row** (Diego:
   "I want double click to open the folders like home and desktop and else,
   not only clicking on the little arrow on the left"). The interval is one
   second, read from `/dev/cpu`'s `counter_hz` rather than assumed: half a
   second is right on a desk and wrong under TCG, where the counter runs
   against host time while the guest lags, and two presses 0.12 s apart
   measured 46 187 937 ticks - 0.74 s of counter time (`testing.md` §18.86).
   **DONE on 18 September: shortcut places** - drag a drive or a
   folder onto the sidebar and name it, `drives.html`'s MyPhotos; click it
   to go there; right-click to take it out, into the Trash. Photographed on
   x86 with two sticks - MyPhotos "on PHOTOS" by its serial, Holidays dimmed
   and "unplugged" - and checked on both boards by the display harness's
   `places` phase, 3 checks with three controls, beside 17 host checks of the
   rule (`testing.md` 18.89 and 18.90, `ui.md` 16.8e). **They key on
   the volume's own identity, read off the disk: FAT's volume serial number,
   or the GPT partition's unique GUID.** This said "unit and partition", and
   that cannot work: `xhci.c` hands a unit out with `units_named++`, "the
   next never given out", so the same stick replugged into the same port
   comes back with a new number - the very case a shortcut exists to survive.
   A serial or a partition GUID travels with the volume across a replug, a
   port and a machine, which is what Finder's Favorites and Windows' Quick
   Access key on. `/drives` gains a field to carry it.

   **DONE on 16 September, the check that verifies a stick before it is
   handed over.** `run_uefi.py` failed 0.10.75 with "the picture is still the
   firmware's" - and failed `0.10.70-stable`, the build Diego uses, in exactly
   the same way. Its three colour checks name the *kernel's boot screen*,
   while every stick handed over carries `USB_BOOT=wm` and has replaced that
   screen with the desktop before the capture. It now reads the stick's own
   command line out of the ESP and judges a desktop stick on whether a desktop
   is drawn: **PASS, 29 checks**, with a negative control that calls the
   branch a rubber stamp when it is broken on purpose (`testing.md` 18.88). **The fullness bars are not
   6c's** - read again on 16 September, every bar in `drives.html` sits
   inside a `drive-tile`, which is the Drives app, and the sidebar rows there
   carry a name and a type and nothing else. They move to 6e; **6d DONE** (18 September), the Open and Save window - **DONE, the window itself** (`b1e408a`): the same sidebar as Tracker from `/lib/sidebar.lua`, the trail, Name, Size and Kind, one click selecting and a second opening, and a filter, in every application that opens or saves (`ui.md` 16.8f). **DONE on 18 September: the Super Nintendo's File menu** - Open ROM... and Quit (`testing.md` 18.101). Its window draws its own pixels, and no such window could carry a kit menu (`window:paint` returns at once for one). **Diego chose A**: the compositor draws a menu bar above a direct window's pixels, so Doom and Quake can have one the same way (README's decision log). Open ROM from a stick already works by path, `wm snes:/drives/...`;
   **6e DONE on 19 September - the Drives app**, as `drives.html` drew it:
   the drives, the chosen one's partitions as a bar not to scale, its
   partitions as rows opening in Tracker, and Format... and New
   partition... drawn and greyed (`testing.md` 18.108). A stick's partition
   table and the partitions no filesystem claims are the drive server's to
   report next; the machine's own disk is listed, its partitions not read
   yet. **6f DONE on 28 November (daily driver 8, piece 1) - exFAT read**:
   `user/servers/exfat_decode.c` from Microsoft's specification, its
   volume read into FAT's `struct fat_volume` so the table and a cluster's
   place are `fat_decode.c`'s, and the drive server walking exFAT's entry
   sets, its NoFatChain files and directories, sizes past four gigabytes,
   zeros past ValidDataLength, the label from the root directory and the
   free space from the allocation bitmap, exactly (`testing.md` 18.1046).
   Names are compared without regard to ASCII case, as FAT's are; the
   up-case table is not read.

   **6b's shape, read out of the code on 16 September, for Diego to agree
   before it is built.** `drives.html` says `/drives` is "one folder every
   program has from the moment it starts", and that drives appear and
   disappear inside it while programs run. That settles the design question:
   **one server owns the whole `/drives` prefix**, rather than a mount per
   volume. A mount is an entry in a process's *own* namespace, made when that
   process is built - so a volume appearing later would mean editing the
   namespace of every running program, which nothing can do. A server behind
   one prefix needs none of that: the matcher already routes
   `/drives/PHOTOS 2024/Italy` to it with the rest of the path intact, exactly
   as `/home` is routed today.

   What it stands on is built: `fat_decode.c` reads FAT16 and FAT32 with no
   hardware in it, and the disk server already walks every USB unit - stepping
   over the gaps pulled sticks leave - and reads each one's partition table.
   6b adds the server, not the reading.

   **Both naming questions are answered, by Diego on 16 September.** A volume
   with *no* label is **`Untitled`**, which is Finder's answer and the one a
   person already recognises. Two volumes carrying the *same* label are
   **numbered in arrival order** - `PHOTOS`, then `PHOTOS 2` - and the same
   rule settles the first question's own collision, so two unlabelled sticks
   are `Untitled` and `Untitled 2`.

   **What that costs, recorded because it will be felt**: a name depends on
   plug order, so pulling the first `PHOTOS` and replugging it can make it
   `PHOTOS 2`. A path is therefore not stable across a replug, and anything
   wanting a stable handle needs the unit and partition instead. Accepted
   deliberately: the common case is one drive with a label, and reading well
   there beats being stable in a case that is rare.

   **6b is built, as far as naming volumes goes** (16 September, `usb.md`
   §8). `user/servers/drives.c` owns the whole `/drives` prefix, started by
   init as `ROLE_DRIVES` with the USB driver's *read* endpoint and never the
   write one - so read-only is what the process can do rather than what its
   code agrees to. `drives_decode.c` is the pure half and is tested on the
   Mac: 51 checks over both partition tables, a protective MBR that must not
   be offered as a volume, kfs's superblock read from an image `mkfs` really
   wrote, FAT32's FSInfo hint, and the naming Diego settled - three controls
   watched failing. A booted machine confirms `/drives` is mounted, lists
   empty with no stick attached, and answers "no such path" for a volume that
   is not there.

   **The FAT walk is written** (16 September): a chain iterator that handles
   FAT16's fixed root area and FAT32's cluster chain, path resolution by
   component, and `list`, `read` and `getattr` on top of them. The shared
   region is one buffer, so following the table happens *before* the caller
   reads the next directory sector and anything that must survive is copied
   out first; a chain is bounded by the volume's own cluster count, so a
   cluster pointing at itself answers `DRIVES_ERR_DAMAGED` rather than
   spinning the server.

   **Where it is tested is `run_x86.py`, and that was worth finding out.**
   The aarch64 harness has no USB at all - every `usb-storage` in the tree is
   on the x86 board - so a drive can only be seen there. `tools/fatstick.py`
   makes the fixture with mtools: FAT32 labelled `PHOTOS`, one sector a
   cluster, holding a short name, a long name of 3000 bytes (a chain of six),
   and `Italy/roma.txt` one directory down. Our own `fatls` and mtools' `mdir`
   read it identically, which is what makes it a fixture rather than a thing
   the reader agrees with itself about.

   **Still owed**: the phase has not yet run green, no negative control has
   been watched failing, and free space is still checked only against a
   volume this project made. kfs volumes are listed and never opened, because
   kfs's reader is Lua and this server is C.

   **The early display this paragraph asked for already existed.** It said,
   for a day, that a machine with no serial port shows nothing until stage
   six. The panel had shown the boot log from stage two since 0.10.12 -
   `hal_fb_early` answers with the framebuffer the firmware set up, before
   there is a page allocator (`thinkpad.md` §4) - and it was found when the
   work was started, before any was written. **And on the ThinkPad it had
   not**: that firmware puts the framebuffer at `0x4000000000`, and
   `hal_fb_early` refused anything above the 4 GB the boot page tables map,
   so the machine was dark until stage six on every boot. 0.10.62 adds the
   screen to the boot page tables (`boot.md` §5). What is still dark: a hang
   after the loader's last line and before the kernel's first, and a fault
   before the trap table.

   **Before step four: the ThinkPad's boot, understood.** Diego, 13
   September: "lets first understand why the image is not booting, then we
   can bring grub back". 0.10.61 stopped after the loader's last line with a
   64 MB disk and with a 32 MB one, and everything QEMU can reproduce of that
   machine boots the same image (`boot.md` §3). In hand: `mkusb.sh` reads
   every stick back through `tools/stickcheck.py`, and the kernel draws on
   that machine's screen from stage two. **And since 14 September a check on
   the machine** that the loader read the build's bytes: the build writes the
   kernel's and the disk's page sums onto the stick, and the loader holds its
   read to them and refuses on the screen with the first page that differs
   (`boot.md` §3). What it says on the ThinkPad is the next measurement.
   **And the stick is the lead now**: on 14 September the one the ThinkPad
   booted from dropped off its bus twice in one boot, after two tries that
   went back to the firmware's menu with nothing drawn - so the next sticks
   are branded ones (Diego).
   **GRUB comes back after that**, Diego's decision: it was never the cause, and it
   brings boot arguments and a screen mode per machine.

**Agreed on 2026-09-10**, after the ThinkPad ran spread across eight
processors, and still what follows USB:

0b. **The compiled-in limits go, before a 4K display is plugged in.**
   **The goal is Diego's decision**, 12 September: every memory failure on
   the ThinkPad was a constant sized for a 512 MB QEMU guest, and a 4K screen
   is four times what the last constant was sized for. **The steps below,
   their order, and this item's place ahead of Lite XL are proposed and not
   yet agreed:**

   - the compositor's mapping allowance derived from its framebuffer - in
     progress, because it is also the ThinkPad's Terminal and JPEG bug;
   - user address space reused, since a 4 GB window that is never reused
     holds about 120 full 4K surfaces in a session;
   - the x86 RAM ceiling of about 768 MB lifted, with a higher-half kernel;
   - **DONE on 19 September** - the kernel's pools grow as they are needed,
     to a ceiling derived from RAM (`kernel/pool.c`, `testing.md`
     18.113-18.117): threads, processes, address spaces, endpoints and
     regions, with a region's size and a capability table growing too;
   - **DONE the same night** - the flat per-process cap is gone and the
     reserve took its place: a program may map what the machine has except
     the last thirty-second, which the kernel keeps for a thread's stacks, a
     pool's slab, page tables and starting the process that ends a runaway.
     **Reclaiming from the largest offender** is not built and may never need
     to be: the reserve is what the desktop cannot lose.

   Driving an *external* monitor is a separate job: it very likely needs a
   display driver for the laptop's Intel GPU, which is to be confirmed before
   it is planned.

1. **DONE, and REMOVED on 26 September - Lite XL, until it is an editor.** It
   became one: it opened, edited and saved, in its own faces. Then Diego: "i
   want to remove lxedit as we are going to crate our own LUA development
   editor and ide" - so the port, its tests and `docs/litexl.md` left the
   tree (`testing.md` 18.204), and the editor of Kosmos's own is 6n. The
   whole account is in git, in the commits before its removal.
2. **DONE - Quake, running.** From Chocolate Quake rather than quakegeneric, which
   builds only for 32-bit machines; the shareware attract loop plays and the
   menus answer (`runtime/upstream/quake/README.kosmos.md`). What is left:
   sound through `/dev/audio`, looking around without dragging - a relative
   pointer mode in the window manager - music, and saving. `LICENSE` and
   `FULL=1` still disagree about Doom; Quake, outside `FULL=1`, adds nothing
   to that.
3. **DONE on 18 September - the tests in five to ten minutes: 4:37.** Diego, 18 September,
   after a gate of forty: "i dont want 40 minutes tests any more, 5 to 10
   minutes max from now on so make sure the tests are built accordingly".
   Asked once before, on 11 September ("can we make it 5?"), and paused.
   The same checks in less time, never fewer (`CLAUDE.md`). What was
   measured then: no `-j` anywhere; one flags stamp shared by every build
   variant, so each variant the gate builds recompiles everything, kernel
   included; every suite run one after another, `run_x86` alone booting
   about eleven times; and about 98 s of plain sleeps in each display
   harness run. In order: a timed run, so the order of work is a number's;
   `-j` and a stamp per variant; a runner that starts the independent QEMU
   suites together, with a log per suite, and the display harness - which
   checks timing - alone at the end; then waits for the thing in place of
   fixed sleeps. **What it took** (`testing.md` 18.97): `make test` is
   `tools/gate.py`, which builds every image first and runs every suite side
   by side, six at once (seven since 30 September, 18.292), longest first;
   `run_x86.py` runs as four groups of
   its parts and the display harness as four parts per board. 18:28 with
   the harness whole, then 4:37 - the same checks, counted. The sleeps were
   not needed for it and are still there, as is the room they leave.
4. **IN PROGRESS since 18 September - the ThinkPad's brightness and volume
   keys**, moved ahead of the battery that morning because the screen is a
   problem today and the battery is not - **and that afternoon ahead of USB
   6e as well**, Diego's choice: "yes lets do brightness and volume keys".
   USB resumes at 6e after it, with the Super Nintendo's File menu waiting
   on how a window that draws its own pixels gets a menu. Diego, 14 September: "how can i make the brightness buttons
   on the thinkpad actually work?"; and on 18 September: "its too dim now and
   i cant control it", "also the volume keys on the keyboard, as its the way
   to control the volume".

   **Nothing in Kosmos sets a brightness, so it stays wherever the firmware
   left it**, and the keyboard driver drops any extended key it has no entry
   for (`extended_code` in `hal/pc/i8042.c`), so the brightness and volume
   keys vanish there if they arrive at all. On a ThinkPad some of them are
   expected to come from the embedded controller as ACPI events rather than
   as keys - expected, and not yet seen on this one. In this order, the
   cheapest and most urgent first:

   1. **DONE on 18 September - a log line for every key the driver drops**,
      once per key, with its byte: `i8042: a key this driver has no entry
      for, e0 30`. QEMU measured the standard bytes - mute e0 20, volume down
      e0 2e, volume up e0 30 - and the display harness's `unknown keys` phase
      checks it on x86 with two controls (`testing.md` 18.92). What the
      ThinkPad sends is one `diagnose` and one `make stick-log` away.
   2. **DONE on 18 September - the volume keys**, in QEMU on both boards:
      the i8042 maps e0 20, e0 2e and e0 30, the window manager takes them
      before any window, and up and down move the master by a sixteenth. This
      said they would need no new audio work, and mute did: the server had
      `muted` per stream and none for the whole machine, and zeroing the level
      would have made it mean two things. So `master_muted` is a field of its
      own, and muted is measured silent in what the machine played
      (`testing.md` 18.93). **And on the ThinkPad, 18 September**, from stick
      0.10.80: "sound keys work!" - its keyboard sends the same bytes.
   3. **DONE on 18 September, on the ThinkPad - the DSDT, read by Kosmos itself**, for where brightness is set
      - an embedded controller register, or the graphics device's backlight -
      with its offsets from the documentation rather than from memory. Shared
      with the battery below. No Linux boot to fetch it: `hal/pc/acpi.c`
      already walks the table list for `APIC` and `MCFG`, and learns `FACP`
      too, following the FADT to the DSDT, and keeps the SSDTs; the kernel
      maps them once the MMU is on and `SYS_FIRMWARE` hands their bytes up.
      `acpi` lists them and `acpi save` writes one file a table to
      `/home/acpi`; `make stick-log FILE=/home/acpi/` brings the folder to
      the Mac, where `iasl -e SSDT*.aml -d DSDT.aml` decompiles it. Tested
      under QEMU with a table of the test's own, handed over by `-acpitable`
      and wanted back byte for byte, beside QEMU's DSDT whole
      (`testing.md` 18.95); and QEMU's DSDT, saved by Kosmos, decompiles in
      `iasl` to 3203 lines. **And from the ThinkPad the same evening**, stick
      0.10.80: a DSDT of 218 508 bytes and 13 SSDTs, all whole. **What they
      say** (`thinkpad.md` 8b): F5 and F6 are not keys - the embedded
      controller raises queries 0x14 and 0x15 - and the backlight is the
      Intel graphics device's PWM, which the firmware expects a graphics
      driver to set. So steps 4 and 5 are that register, with offsets from
      Intel's Tiger Lake PRM, and the EC's query protocol, which the battery
      shares. **It goes on stick
      0.10.80 with the volume bar** (built, 29 checks under OVMF), so one session at the ThinkPad answers
      what F5 and F6 send and how the T14 sets its backlight - and the next
      one tries the brightness keys and the Display bar. Diego, 18
      September: "when can i try the brightness bar?", "in the thinkpad".
   4. **DONE on 18 September, on the ThinkPad - a comfortable brightness set at boot**, which fixes
      "too dim" before any key works: the Intel display engine's backlight
      duty cycle, written once. **The offsets are not in any public Intel
      manual** - Tiger Lake's and Ice Lake's register volumes document only
      the utility pin's backlight, which a laptop panel does not use - so
      they come from Linux's i915 (two controllers, control, period and
      on-time at C8250h/C8254h/C8258h and C8350h on), and the base from
      Intel's own (`GTTMMADR`, BAR0 of 0/2/0). **4a, reading only**: a
      driver at EL0, `user/drivers/display/backlight.c`, reads both controllers and
      says what they hold - a controller on, with its on-time inside its
      period, confirms the offsets on the ThinkPad before anything is
      written. **4a is built** (`c0df73d`, `testing.md` 18.96) and on stick
      0.10.81, and the ThinkPad read controller 0 on at a third (period
      19393, on-time 6464). **4b** writes that controller's on-time to 80%
      and reads it back (`29753d3`); on stick 0.10.83 Diego: "it worked! the
      brightness worked!".
   5. **DONE on 19 September, on the ThinkPad - the brightness keys**
      (stick 0.10.88: "brightness keys work!"): 5a, **reading only, on stick
      0.10.84** - `hal/pc/ec.c` watches the embedded controller and GPE0 and
      says whether SCI_EN is set, so F5 and F6 on the ThinkPad show whether
      the firmware or the system hears them (`testing.md` 18.99). **Stick
      0.10.85 saw nothing**: SCI_EN clear, so the firmware's SMM took every
      event. **5b, built on 19 September, waits on the ThinkPad**: with
      Diego's yes, the machine is switched to ACPI mode at boot, the power
      button becomes a key that shuts down, queries 14h and 15h become
      brightness keys, the backlight driver serves `/dev/backlight`, the
      window manager steps it and shows the Display bar, and powering off
      writes the DSDT's `\_S5` so it turns the T14 off rather than halting
      (`thinkpad.md` 8c, `testing.md` 18.102). And **the level shown on the screen when a key
      changes it** - Diego, 18 September: "make sure we have a way to show
      brightness bar level in the screen to know where we are on the
      brightness level", and "like a volume bar as well". A bar that
      appears over the desktop for a moment
      when a brightness or volume key is pressed, saying which and how far
      along it is, the way every laptop's does. **Drawn first and approved as
      drawn on 18 September** (`docs/levels.html`, "all is good"): after
      macOS's Display panel, top right under the bar, and **smooth rather
      than notched** ("i like the bar with smooth instead of notches") - a
      key still moves it a step, and the ThinkPad's own levels sit behind it.
      **The Sound half is DONE on 18 September**, and seen on the ThinkPad the
      same day from stick 0.10.80 - "the bar showed up and faded". In QEMU: the window manager
      draws it at the moment of the key, at the level the audio server
      answers, and `run_media.py` holds it to that level, to every press
      being heard, and to its being gone after (`ui.md` 16.8g, `testing.md`
      18.94). The Display half and the brightness keys wait for step 3.
4b. **DONE on 19 September - the Super Nintendo's size and a pause**
   (`testing.md` 18.103). Diego, 19 September: "I realized the snes emulator i cant seem to
   switch to 2x scale" - it could only be started that way, with `--scale 2`
   - then "Do the 2x option in snes emulator app menu and it will restart the
   app", "It's better than nothing", and "Also emulator needs a pause / play
   mode so I can pause a game and restart it later on". So:
   - **View**: Double Size (1024 x 960) at 1x, Normal Size (512 x 480) at 2x.
     It starts a fresh Super Nintendo on the same ROM at the other size and
     closes this one - Diego's choice over resizing a window that draws its
     own pixels in place, which the window manager refuses today and which
     would have kept the game running. The game starts again from its
     beginning.
   - **Game**: Pause and Resume, one item that says which, and the P key. A
     paused game runs no frames and shows "Paused" over its picture.
   - **Proposed, not agreed - save states.** LakeSnes can save and restore a
     whole console (`snes_saveState`, `snes_loadState`), so a game could be
     saved to `/home` and continued after quitting, and Double Size could
     keep the player's place instead of starting over.
4c. **IN PROGRESS - game controllers over USB. The Xbox 360 part is DONE on
   19 September, on the ThinkPad** (stick 0.10.88, Diego's SN30 Pro: "snes
   controller works!"); Xbox One and Series next.
   Diego: "How hard would It be to use a usb game pad controller in kosmos
   with snes emulator and other apps?", then "let's add Xbox 360 and Xbox one
   controllers support which are the most common", and "I do have a 8bit
   controller usb which is a snes controller" - the 8BitDo SN30 Pro USB,
   whose modes are "Switch mode, X-input" (8BitDo's page), so on Kosmos it
   is an Xbox 360 controller. Its place in the order is Diego's to say.
   1. **Xbox 360, wired** - Microsoft's own protocol rather than HID, class
      FFh: a fixed 20-byte report. The SN30 Pro USB speaks it. The wireless
      receiver wraps the same report and comes after.
   2. **Xbox One and Series, over USB** - the same class with a different
      protocol, and a start-up packet before the pad sends anything.
   3. **How presses reach a program**: the USB driver turns a report into
      presses and releases and hands them to the kernel as key events - a
      sibling of the call the USB mouse moves with - so they go to the
      focused window like any key. The sticks are D-pad presses past a
      threshold. Analog values, rumble and more than one player are later,
      and would want a state block shared per pad instead.
   4. **The Super Nintendo, Doom and Quake** map the pad's buttons.
   5. **Tested** on the host with reports from the protocols' own layouts,
      in QEMU for the path from the driver to a window, and **with the
      real SN30 Pro under QEMU on the Mac** through `usb-host`
      (`tools/usbhost.sh`), before the ThinkPad. **This said macOS has no
      Xbox 360 driver of its own, and it has one**:
      `com.apple.gamecontroller.driver.XboxGamepad` holds the pad's gamepad
      interface, so QEMU takes it only when run as root - as anyone else the
      pad refuses SET_CONFIGURATION, which is what the first try found.
4d. **DONE on 19 September, booted on the ThinkPad in stick 0.10.88 - a `/home` of 512 MB
   or more on the stick, with Diego's own files in it.** Diego: "from now on
   we need to make the drive image at least 512mb as we are adding more
   content to it", "and i will be adding more images, videos, etc to test in
   kosmos". The stick's `/home` has been a partition of its own since 0.10.62
   (`USB_HOME=partition`), read by the USB driver rather than carried by the
   loader, so the 32 MB cap - which came from the loader carrying the disk
   into memory - no longer has a reason on that layout. **But no bigger one
   has booted on the ThinkPad**, and the table in `boot.md` decides. So: kfs
   at 512 MB checked under QEMU first, then a stick of its own, 0.10.88, whose
   first boot on the ThinkPad is the proof - with 0.10.87 to fall back to.
   Diego's images and videos come from a folder on the Mac that the image
   build copies into `/home`, and never from the repository.
4e. **ASKED FOR on 19 September - a video player that plays MP4.** Diego:
   "add a video player with mp4 support for todays roadmap using the current
   mp4 video in the home folder for testing". The clip, `magicword-clip.mp4`,
   is **H.264 Main profile** (level 3.0, with B-frames), 640x360, 24 s, and
   **AAC-LC** stereo at 44.1 kHz - so the small Baseline-only decoders
   (h264bsd, OpenH264's) cannot play it, nor most phone video. Three pieces:
   - **The container**, ours: an MP4 reader - `moov`, the sample tables,
     `avcC` and `esds` - host-tested on the clip. **Started today.**
   - **The decoders: FFmpeg's `libavcodec`, H.264 and AAC only**, agreed
     by Diego on 19 September ("Yes"). Ported as Doom, Quake and LakeSnes
     were, vendored byte for byte with its notice - LGPL-2.1+, so in the
     FULL image (a GPLv2 work already) and out of the MIT one, and named in
     `LICENSE`. The source is a download, asked for before it is fetched.
   - **The app**, drawn first as every app is: `docs/video.html`, and
     **approved on 19 September** - Diego: "Video app looks great". So: the
     controls under the picture rather than over it, the three sizes the
     View menu draws (Actual, Double, Fit to the Screen), the keys and the
     game pad as drawn.
   Several days, not one.

   **The app is built** (20 September), and it is what the drawing shows:
   the picture at its own size with the controls under it, the window
   manager's menu bar above, File/View/Play, the three View sizes and
   **Full Screen** - which Diego asked for and which went into the window
   manager, because `maximise` cannot resize a window that draws its own
   pixels and every such application wants the same thing. What is left of
   4e is the decoders, and the sound: the kit reads a film's audio track
   and says what it is, and the volume items are in the Play menu greyed
   until it can play it.

   **AGREED on 20 September - a film we can already play, first.** Diego:
   "Perhaps we can download a mp4 video with the codecs you already have to
   see them working?" So before libavcodec: an MP4 carrying **Motion JPEG
   video and MP3 audio**, which are `gfx.jpeg` (stb_image) and `/kits/mp3`
   (minimp3), both in the tree for other reasons. It proves the whole path -
   index, frame by offset, decode, blit, the clock, audio out - with nothing
   new to port, and leaves exactly one thing unproven, which is the decoder
   that replaces them.

   `mp4.lua` read the film **unchanged**: 300 video frames in an `mp4v`
   entry at 640x360, 384 audio frames in an `mp4a` entry whose `esds` object
   type is `0x6b`, MPEG-1 Layer III. The first video sample begins `ff d8`
   and the first audio sample `ff fb`, which is to say a JPEG and an MP3
   frame, handed to decoders that already exist.

   The clip is made here rather than found: no MJPEG MP4 was worth trusting
   off the web, and there is no `ffmpeg` on this Mac, so **a minimal host
   ffmpeg is built from the source already downloaded for the port** (9.0.2,
   matched against its git tag) - `build/ffmpeg-host`, decoders and muxers
   only, 5.4 MB, host only and in `build/`, never vendored and never in the
   image. It is also the tool for every test asset after this one.

   **AGREED on 20 September - the player is a kit, and the app is one of its
   callers.** Diego: "Let's say I build an app that plays video. Can I use
   the videokit you are working on to include those capabilities in my app?"
   Yes, and that decides the shape rather than following from it: the
   playing lives in a library reached through the namespace - `video.open`,
   a frame for a moment, audio fed out - and `user/bin/apps/video.lua` is a thin
   caller of it, as Music is a caller of `media.lua`. **Which decoder is
   behind it is not a fact its user should have to know** (`CLAUDE.md`, on
   kits): MJPEG today, H.264 when libavcodec lands, and not one call site
   changes. That is BeOS's Media Kit argument and the reason `use("/kits/x")`
   and `use("/lib/x.lua")` read the same at the call site.

   **H.264 PLAYS - 24 September.** Diego: "yes do the h264 decoder next".
   FFmpeg 9.0.2's decoder, checked against FFmpeg's release signature, is
   in `runtime/upstream/ffmpeg/` - **95 objects, taken by the linker** from
   the kit's entry points by `tools/ffmpeg_vendor.py`, which also writes the
   configuration for this system and the object list the Makefile compiles
   (`runtime/upstream/ffmpeg/README.kosmos.md`). The H.264 Kit
   (`user/kits/ffmpeg/`, `use("/kits/h264")`) is a decoder object - samples
   in by address in decoding order, pictures out in showing order straight
   onto a surface - and `/lib/video.lua` plays `avc1` through it with no call
   site changed. Diego's clip plays in Video under QEMU at its full 29.9
   frames a second, none dropped, 5.0 ms to decode a frame.
   **Held three ways**: eighteen H.264 conformance streams on the Mac,
   every one of 1,682 pictures against FFmpeg's own checksum
   (`testing.md` 18.181); the camera's recording decoded in the guest on
   both boards, every frame the one asked for and the pattern's bars their
   colours (18.182); and the conversion to pixels, four matrices, NEON and
   SSE2 against the scalar path (18.180).
   **What is left of 4e: the sound** - AAC, from the same FFmpeg, with the
   same script and one more decoder named in it - **and speed**: FFmpeg's
   NEON assembly for AArch64, threads when `docs/threads.md` allows them,
   and 6k.

   **THE SOUND PLAYS - 25 September.** Diego: "Go ahead with audio", then,
   away from the computer, "So go ahead and continue building". FFmpeg's
   AAC decoder joined the same vendored closure (123 objects), as the AAC
   Kit (`use("/kits/aac")`); a film with MP3 sound plays through
   `/kits/mp3`. **The film keeps the time and it is the sound's**: `play`,
   `pause`, `seek`, `position`, `tick` and `volume` on the film, the Video
   app and `play.lua` moved onto them, and the app's volume items work. On
   the way the app's pause was found showing the frame of the last seek
   rather than the one on screen, and every song and film was found never
   to play its last sample (`sys.pcm`'s `last`, 18.185). **Held**: twelve AAC
   conformance streams on the Mac against FFmpeg's PCM, and four made
   stereo against the ITU mix (18.184); in the guest on both boards, a
   film's sound heard within one step of FFmpeg's reference, its clock the
   sound's, paused and sought (18.185). Diego's two clips play with sound
   under QEMU: H.264 and AAC at 29.9 frames a second with 2 of 727 dropped,
   Motion JPEG and MP3 with 20 of 300.
   **What is left of 4e is speed**: 6l, 6k, and threads when
   `docs/threads.md` allows them.
4f. **AGREED on 19 September - the Game Kit: our own, for games and
   everything else that draws its own window.** It began as "vendor in
   love2d ... as we will be doing some apps that require love2d lua framework
   for graphics, audio and else", and became, the same afternoon, "can we do
   our own 2d and 3d library inspired In love 2d but kosmos optimized",
   "Like a GameKit", "That implements all required libraries in kosmos for
   ui, 2d, 3d, controllers, audio, etc.", and "Take the best ideas from
   love2d and use them wisely. I am not sure we will port many games or apps
   but build new ones on our platform like a audio editing and composing
   app, 3d planets simulations and other cool projects I have in mind".

   **Why not LÖVE itself**: it is the opposite of Lite XL on the three
   points that made that port work (`litexl.md`) - Lua 5.1 or LuaJIT against
   the 5.4 everything here runs, a large C++ core against small C, and
   OpenGL against a pixel buffer - and it needs threads in a process, which
   Kosmos does not have. Months of porting SDL, a GL and a C++ runtime before
   one rectangle, and then drawing slower than a surface already does.

   **What it is**: `use("/kits/game")`, BeOS's name - its Game Kit was
   `BWindowScreen` and `BDirectWindow` - for an application that owns its
   window's pixels and runs on a frame: a game, a planet simulation, an
   audio editor and composer. **Not a compatibility layer**: LÖVE's best
   ideas, taken on purpose, and nothing kept because LÖVE has it:
   - a program is a few callbacks - `load`, `update(dt)`, `draw`, and one
     per kind of input - and the kit owns the loop;
   - drawing is immediate: shapes, images, text, a transform stack, and
     offscreen canvases to draw into and then draw;
   - sprite batches, so a thousand sprites are one call into C;
   - sound as sources, a short one held whole and a long one streamed;
   - the game pad as a first-class input, the keys the USB driver already
     makes (`usb.md` 9);
   - and UI inside the window - a button, a slider, a list - for the tools
     an editor or a simulation needs.

   **What makes it Kosmos's**: it draws into the window's shared surface as
   Doom and the Super Nintendo do, and says which rectangles changed; every
   loop over pixels or samples is C; **a frame allocates nothing**, which
   `frames` can check, because a collector pause in a frame is the thing
   this system has learned to fear most; sound goes into the audio server's
   ring, never a message; and the loop runs on the window's frame, not on
   a clock of its own.

   **Rendering: software now, the GPU later, and the programs never know.**
   Diego: "we will implement real gpu 2d and 3d rendering in the roadmap so
   plan for that as well in GameKit", "It uses software rendering until we
   develop the hardware drivers". So drawing goes through one renderer
   interface with two halves: today the surface's C primitives for 2D and
   TinyGL (`/kits/gl`, `/lib/g3d.lua`) for 3D, and later the GPU (item 4h).
   A program written for the software half runs unchanged on the other.

   **First**, as an app is drawn before it is written, the kit is written
   before it is built: `docs/gamekit.md` - the API, one small program in it,
   and what each call costs - for Diego to change. Then the 2D half with a
   first game to prove it, then sound, then 3D.

   **STARTED on 21 September, and not in the order above.** The 2D half
   exists, and it arrived because the solar system needed it rather than
   because the document was written - which is a departure from *an app is
   drawn before it is written* and is recorded rather than quietly made.
   What justifies it: this is not an app and not an API anybody has to live
   with yet. It is a port of a rasterizer that already existed, function
   for function, so there was no design to show Diego - the shape was
   decided by `solar/soft.lua` years before Kosmos saw it. `gamekit.md` is
   still owed, and is now better informed for having one real user.

   - `user/kits/game/game.c` - `game.clear` and `game.line` against a surface
     *or* a Lua array, for a program that already has a framebuffer of its
     own. Written first, and **it was the wrong answer**: see below.
   - `user/kits/game/gamesoft.c` - `game.soft`, the whole rasterizer, owning a
     surface. Clear, blend, point, rect, frame, line, lineFast, circle,
     text, and lit textured spheres, ray-traced rings and the sun.

   **The measurement that decided the shape**, and it is the part worth
   keeping: C writing into a *Lua table* is **0.56x** - slower than the
   interpreter - because a store from C is the whole table API with its
   boxing and its barrier, about 85 ns a pixel. C writing into a **surface
   is 18.7x**. So the framebuffer had to stop being a table, and the moment
   it does, every function that indexes it has to move too. That is why the
   kit's first piece is nine hundred lines rather than two primitives.

   Measured under QEMU TCG at 960x540, Earth close-up, the whole scene:
   **6 to 8 times faster at every graphics level** - level 2 from 118 ms to
   14.4 ms, level 10 from 529 ms to 63 ms. TCG numbers are a ratio rather
   than a speed, and the ratio is the claim.

   **Held to the picture rather than to the speed**: `solar --compare` runs
   every primitive through both rasterizers and compares all 368,640 pixels
   with no tolerance, and `tools/run_game.py` is that in the gate
   (`testing.md` 18.128).
4g. **DONE on 19 September - the Super Nintendo keeps your game** (`testing.md`
   18.110). Diego:
   "Yes" to continuing a game after quitting. Two kinds of keeping, and the
   port has neither today:
   - **The cartridge's own save** - the battery-backed RAM a game like Zelda
     writes its save slots to. LakeSnes has `snes_saveBattery` and
     `snes_loadBattery`; written beside the ROM in `/home` when the game is
     quit and read when it starts, so a game saved in the game is there
     tomorrow.
   - **A save state** - the whole machine at one instant, anywhere in the
     game. `snes_saveState` and `snes_loadState`; one slot per ROM, saved on
     quit and offered on the next start, and carried across Double Size's
     restart so switching scale no longer loses your place.
4h. **WANTED since 19 September; SCHEDULED on 28 September, fourth in the
   order above - real GPU rendering, 2D and 3D, and video in hardware.**
   Diego, 28 September: "prioritize the gpu encoder/decoder capabilities
   which will then lead to us having accelerated 2d graphics in kosmos which
   as of now we dont have" - the video engine first, and the 2D that the
   same driver makes possible after it. Where it starts - the M700 study
   below, or virtio-gpu under QEMU as the plan of 12 September had it - is
   the first thing to put to him when its turn comes.
   **The plan as it stood:** Diego: "we will implement real gpu 2d and 3d rendering in the
   roadmap". The order is in the plan of 12 September: **virtio-gpu under
   QEMU first** - a protocol of forty pages rather than Intel's manuals, and
   what grows `hal_fb_flush` - **then virgl**, where the guest's 3D commands
   run on the Mac's own GPU and the compositor draws each window as a
   texture instead of copying it, which is the real win: not a faster blit
   but no blit. A native driver for the ThinkPad's Intel GPU after that, for
   its own sake. The Game Kit (4f) is the first program-facing user, and its
   renderer interface is where the switch happens.
   **The M700's order, changed on 1 October** - Diego, after the fix of
   the day and the rest of the plan: "after that lets do gpu 2d
   acceleration for the m700 so we can have a faster desktop experience,
   video decoding and encoding and 3d acceleration in the future via
   vulkan driver or opengl". So on the M700 the **desktop comes first**:
   the driver's foundation (waking the GPU, its GTT, submitting and
   completing), then the **blitter engine** for copies and fills and the
   **display engine's planes** for flips without a copy - the compositor
   faster where it spends its time. **Then the video engine**, decode and
   encode (the study, `docs/m700-gpu.md`). **3D later**, through a Vulkan
   or OpenGL driver of the render engine. This replaces the codec-first
   order of 28 September for that machine; virtio-gpu and virgl under QEMU
   stay where they were. **The plan is `docs/m700-2d.md`** (2 October), for
   Diego to decide: Gen9's blitter copies and fills but does not blend, so
   the first wins are the display engine's - a cursor plane, then page
   flips, which remove the 19.8 MB copy a frame at 3440x1440 - then the
   blitter for opaque work, then the render engine; a stick to measure the
   desktop first. **Started, 17 October** (Diego: "start work on the m700
   2d"): the plan as written - the display engine first (cursor, then
   flips), the desktop measured first with `frames`, `SYS_DEV_MAP`'s bound
   raised for the GPU and no IOMMU for now, each step a build on the M700
   by netboot rather than a stick. **And 3D is the goal, not only 2D** (Diego, the
   same day: "Is not only 2d is also 3d to be able to play 3d games in the
   future and have a 3d compositor for the desktop for effects like
   translucent and glass and animations"). One road: the display engine
   (cursor, flips); the foundation (forcewake, GTT, submission), proven on
   the blitter and then the render engine; **a 3D compositor** on the render
   engine - windows as textures, blending, blur for glass, animation - from
   a handful of fixed shaders compiled once on the Mac with Mesa's Intel
   compiler and shipped as binaries; and **3D for applications**, Vulkan or
   OpenGL, by Mesa's `anv` or `iris` inside each process over a Kosmos GPU
   server with a declared protocol - months, the largest piece.
   **Step 1 measured** (`testing.md` 18.657): a window dragged on the M700 at
   1720x1440 - composing 98.6% of the desktop's busy time, 7.5 ms a pass and
   18 ms at worst, 4.5 Mpx drawn a frame for 2.2 Mpx of damage (the copy to
   the screen), 3.4 ns a pixel: the processor at its limit, the time all
   pixels - what flips and then the render engine take away.
   **Step 2 done** (`testing.md` 18.658): `intelgpu` finds the GPU (8086:1912)
   and reads the display back, writing nothing - pipe A on at 3440x1440,
   plane 1 XRGB8888 linear from GTT page 0 (memory `0xBC000000`), the cursor
   plane off. **Step 3a done** (18.659): the cursor plane shows a test
   picture on the M700 - read back, no underrun, and put back. **Step 3b done**
   (18.660, 0.11.262): the window manager's pointer on the cursor plane
   through `/Devices/gpu` (Diego: "Mouse works perfect"). **Step 4, page
   flips, planned for 3D** (Diego, 17 October: "Remember we want to do 3d
   composition in the future as welll as 3d acceleration", "For games and
   apps", "So plan for it"; `m700-2d.md`, *Step 4, planned for 3D*): GPU
   buffers the driver owns and maps in the GTT - the screen's two now, a
   window's, a texture's and a game's swap chain later - a flip latched at
   vertical blank and answered at once, and flip-done asked for. 4a times
   the window server's copy apart, 4b flips, 4c a full-screen program flips
   its own buffers. **4b's flips done** (18.662, 0.11.264; Diego: "m700
   desktop works perfect"); the pacing next - composing at most once a
   refresh. **Agreed the same evening, to build:** (Diego: "we need to
   vreate a gpu monitor app now to see memory pressure, gpu usage, etc",
   with Windows' GPU page as the picture) **a GPU monitor**, designed first
   as every app is - its graphs what the machine can say now (the GPU's
   clock and RC6 residency, power from RAPL, GPU memory by buffer and by
   holder, the display's refresh, flips and frames) and each engine's
   busyness once Kosmos submits work to it; **a label beside the version**
   on the desktop saying whether the desktop is drawn with the GPU's help
   and how ("i need to know if kosmos is using gpu acceleration on the
   desktop in some way, like a label somewhere in the desktop, perhaps
   beside the kernel version"); and, asked ("will this enavble is to change
   resolutions once booted?"), **a resolution chosen after boot** - first
   by the pipe's scaler over a smaller desktop, a few registers on top of
   the flips, and a true mode change (timings, clocks, the DisplayPort
   link) after the blitter. **GPU Monitor built** (0.11.266-267,
   18.664-665). **Step 5 done** (18.666): the blitter's legacy ring on
   the M700, the first command Kosmos has given a GPU - 3 us from doorbell
   to memory; next, step 6, its copies and fills for the compositor, and
   the Blitter's busy time in GPU Monitor. **Rendering modes, chosen in
   Preferences and tried live** (agreed 18 October 2026; Diego: "We need
   options", "Let's setup a preferences panel for the gpu where the user
   can select the desktop rendering settings and try it", "Because we are
   trying many things and some work better than others", "I feel that
   there were several steps that worked good without using a lot of
   memory in the gpu", "perhaps we can create like 4 o 5 rendering
   settings form the basic frame buffer we were using before any gpu work
   that worked great all the way up to gpu composing"): each step measured
   on the M700 a mode of its own - the framebuffer, the cursor plane, page
   flips, the blitter's copy, the blitter composing, and GPU composing when
   step 7 is built - on Preferences' Displays page, with what each costs in
   GPU memory and what it measures, switched without a restart and kept
   only when confirmed. Designed first (`docs/rendering.md`,
   `docs/rendering.html`, `docs/rendering-architecture.png`). **R1 done**
   (0.11.272, 18.670): the modes switchable live, `rendering` at the
   prompt. **GPU Monitor shows the mode in use** (Diego: "also the gpu
   monitor needs to show the current rendering mode selected") - with R2.
   **Resolution and refresh rate from what the monitor reports** (Diego,
   18 October: "my monitor is a 144hz monitr, will the screen preferecens
   panel allow me to change resolution and refresh rate per the reported
   by the monitor?"): the monitor's EDID read over DDC (I2C on the GMBUS)
   or DisplayPort's AUX channel - its modes, 144 Hz among them - listed on
   the Displays page, and a mode set: the pipe's timings, the clock (DPLL)
   and, for DisplayPort, the link trained again - the full mode change
   this entry already promised after the blitter, now with the EDID first
   so the list is the monitor's own. Today the firmware chooses (60 Hz,
   and 3440x1440 or 1720x1440 by boot). **Next after USB audio** (Diego,
   22 November: "i wan tot be able to switch resolutions and refresh rates
   available for the monitor"). **Designed and AGREED on 22 November, every
   recommendation taken**: `docs/displaymodes.md` (feature set, architecture, steps D1-D9,
   seven decisions), `docs/displaymodes.html` and
   `docs/displaymodes-architecture.png`. 3440x1440 at 144 Hz is probably
   past the HD 530's DisplayPort 1.2 and display clock; D1 reads what the
   M700 really has. **D1 and D2's decoders built in 0.12.98** (18.1019), by
   a lane: a transcoder's timings, link and clocks from the registers, for
   `gpu look`, and the Display Kit's EDID reader - held to values built from
   i915's and DRM's encodings; `gpu look` on the M700 says what is lit.
   **Cafesa3D's ray tracer on the
   GPU's 24 execution units** (Diego, the same day: "can we make cafesa3d
   use the gpu rendering for faster raytracing using the 24 Execution
   Units?"): GPU compute - the render engine's GPGPU pipeline, a context,
   kernels compiled once on the Mac with Mesa's Intel compiler, buffers in
   the GTT - the same foundation as step 7's compositor, and a kit of its
   own (a compute kit, so the next program that wants the EUs - video
   effects, the planet simulation - uses the same door); the tracer's
   per-ray loop rewritten as a kernel, its output checked against the
   processor's. After step 7's foundation. **The GPU's interrupt** (from
   18 October): the blitter's fence and a flip taken said by MSI rather
   than looked for a scheduler tick later - what Blitter copy needs to be
   as smooth as Page flips, which Diego found "by far the smoothest", and
   what every GPU mode after it will want. **And `neofetch` says the GPU** (Diego, the
   same evening: "also neofetch needs to add the gpu info as ell"): a GPU
   row - the model, and what the desktop is drawn with, the label's words
   - from `/Devices/gpu`, as About's Machine line could be.
   **And video in hardware, on the wishlist since 27 September** - Diego:
   "Can't we use the gpu for hardware encoding and decoding video?", and yes
   to keeping it here. The ThinkPad's and the M700's Intel graphics encode
   and decode H.264 in their media engine (Quick Sync), and reaching it is
   the native Intel driver above - firmware, the GPU's memory, command
   buffers to the video engines - and then the encode pipeline itself: in
   Linux, i915 and Intel's media driver, hundreds of thousands of lines
   together. It waits for that driver to exist for its own reasons. QEMU
   has no such engine, so every step of it would be tried on the machines;
   and the Raspberry Pi 5 has no H.264 in hardware at all - only an HEVC
   decoder - so on the target, H.264 stays software either way.
   **The steps, from 29 September**, virtio-gpu first as Diego asked -
   and **this Mac's QEMU has no virgl**: 11.1.1 offers `virtio-gpu-device`
   and `virtio-gpu-pci` and no `-gl` variant, being built without
   virglrenderer. So what can be built and tried here is virtio-gpu's 2D
   protocol, which is the foundation virgl rides on either way:
   - **a - BUILT on 29 September** (`testing.md` 18.274) - the kernel's framebuffer as a virtio-gpu resource backed by
     guest pages, on both boards, chosen when the machine has the device and
     ramfb otherwise; `hal_fb_flush(x, y, w, h)` - the entry `CLAUDE.md`
     says virtio-gpu would earn the HAL - transfers and flushes a rectangle;
     the console and the compositor flush what they drew. `make GPU=virtio
     qemu`. Tests: the picture under virtio-gpu on both boards, and the
     control that without the flush the screen keeps the old picture.
   - **b - BUILT on 1 October** (`testing.md` 18.338) - the hardware
     cursor: the pointer moved on the cursor queue without composing a
     frame - `hal_cursor_set`/`_move`/`_hide`, `SYS_SCREEN_CURSOR`,
     `gfx.cursor`, and the window manager handing its arrow over when the
     display takes it.
   - **c** - the screen's size from the device (`GET_DISPLAY_INFO`), and a
     resize while running - the protocol `hal.md` put off until there were
     two implementations to design it against.
   - **d** - virgl, 3D on the Mac's GPU and windows as textures: needs a
     QEMU built with virglrenderer, which is a change to this Mac's
     toolchain and Diego's to decide. **Tried on 2 October and paused, for
     Diego**: QEMU 11.1.1 configures with virglrenderer 1.3.0 and SDL, and
     then refuses OpenGL - it takes it only through libepoxy built with
     EGL, and Homebrew's is not. Two ways on: libepoxy built with EGL
     against Homebrew's Mesa, an hour or two, whose EGL on macOS renders on
     the CPU (llvmpipe) - the guest sees the same protocol and nothing runs
     on the Mac's GPU, which was the point of the step; or ANGLE, GL on
     Metal as UTM does it, a Chromium-sized build. Recommended: leave it
     for the M700's own driver, which Diego put next (2D first), since that
     machine has no virgl and needs its own driver either way. `ninja` and
     `pkgconf` were installed for the build.
   - **e** - the M700's Intel GPU: its video codec and its driver. **The
     study is written** (`docs/m700-gpu.md`, 29 September): H.264 decode in
     hardware needs no firmware; Linux's pair - i915 and media-driver - does
     not port, and a driver of Kosmos's own from Intel's manuals, with
     Fuchsia's GPU driver and Mesa's decode as references, does; and the
     first step is a number - software decode at 1080p on the M700 - which
     decides between software, FFmpeg's SIMD and threads, and the driver.
     Four things in it are Diego's to decide.
   **A study of the effort on the M700, asked on 27 September** - Diego:
   "study the effort to integrate gpu decoding and encoding capabilities on
   m700 using intel hd graphics driver *might take it from linux*". The
   M700 is Skylake, and its graphics - HD 510 or HD 530, by which processor
   it has, which `neofetch` on it will say - has a media engine that
   decodes and encodes H.264. The study says, with numbers, what a port from
   Linux would be: which parts of i915 are needed to reach the video
   engine alone (no display, no 3D), how much of Intel's media driver sits
   above them, what Kosmos's driver model gives it and lacks - a GPU's
   memory, its firmware, interrupts from a process - and what is gained
   against the software decoder on that machine, measured. A document for
   Diego to decide from, not a start on the driver.
4i. **WANTED since 19 September, not scheduled - low-latency audio.** Diego:
   "I plan kosmos to be a multimedia monster so we need to have low latency
   audio". An audio editor and composer (4f) is the program that asks it: a
   key played on a keyboard has to sound before the ear notices the gap,
   which is a few milliseconds, not a frame. **Measured first, because
   nobody has**: the period is 5.8 ms (256 frames at 44.1 kHz) and the ring
   several of them deep, but the time from a key to its sound - through the
   window manager, the program, the ring, the server's mix and the
   controller's own buffer - is not a number anybody has. On the ThinkPad,
   because QEMU's audio passes through the Mac's and says nothing about the
   machine. Then the shortest period the controller and the scheduler
   hold without a gap, and a priority band for the thread that mixes.
   **STARTED on 28 September, second in Diego's order**, with Groove and a
   MIDI keyboard as the instrument (6zg). In steps:
   - **a** - **DONE on 28 September** (`testing.md` 18.261) - the way to
     the ear, per note, in its parts: a note carries the counter when its
     key went down - the MIDI driver's, or the window manager's on a
     `rawkey` - and the Synth Kit stamps when it was posted and taken and
     what was queued ahead of it, the ring's frames and the device's.
     Groove shows KEY TO EAR in its bar. Under QEMU: 35.7 ms, of which 12.2
     to Groove's pass (emulation), 0.3 to the kit, 11.6 in the ring and
     11.6 in the device - the ring shallow only because the emulated kit
     barely keeps up. **On metal the kit keeps it full**: eight periods,
     46 ms, before anything the device holds. That is the number to take
     down, and it is structure rather than speed.
   - **b** - the kit renders just ahead rather than filling the ring: the
     fewest periods that hold without a gap, as PulseMusic kept two with a
     keyboard attached. **DONE on 28 September** (`testing.md` 18.262):
     it starts with the ring's eight and keeps one fewer each second every
     wake had two to spare; a dry ring keeps one more and sets a floor - so
     each machine settles on the depth it holds, from the safe side. (It
     first kept two and climbed, which ran dry three times at every start.)
     Under QEMU it settles at four or five; before, a note waited behind
     all eight, 46 ms, on every machine. The device's four periods, 23 ms,
     are the audio server's, and step e's.
   - **c** - the thread that renders and the one that mixes, woken on
     time: a band above the window's, and woken by the server taking a
     period rather than by a tick. Which threads may be in that band is a
     decision to put to Diego with the measurement beside it.
     **DONE on 28 September** (`testing.md` 18.263). Found first: a
     process's second thread started at NORMAL, so Groove's sound thread
     was *below* its own window and every program. Diego chose "Audio band
     only" - a band of its own with a budget, over threads taking their
     creator's band - and "audio should be prioritized", "and not be jerky
     under heavy load". So: SCHED_PRIO_AUDIO between DISPLAY and INPUT; a
     thread asks for it (`SCHED_SET_AUDIO_BAND`) if its process was spawned
     with `SPAWN_AUDIO_BAND`, which is what `needs audio` now means - the
     device stays `SPAWN_AUDIO`, the audio server's alone; a thread there
     that runs longer than a ring takes to play without sleeping drops back
     until it sleeps. The audio server and the Synth Kit ask. Under six
     display-band spinners the sound thread was never away more than 14 ms,
     inside the device's 23; out of the band, 428 ms. Checked on a quiet
     machine (`arm-synth-load`): inside the whole gate this Mac's own load
     held the emulated machine off for 38 ms. **Found**: the device's count
     of periods that found it empty is not an instrument under QEMU - an
     idle machine counts a hundred - so the check is each party's absence
     against what the device holds. Being *woken by the server taking a
     period* rather than by a tick is left: at a 4 ms tick and five periods
     kept it has not been what fails.
   - **d** - a MIDI event reaches the kit without waiting for the window's
     pass - the window is told, or the kit reads the page itself and
     places the note at its own sample. **Designed on 29 September, after
     "go on with the gate fix and then 4i d"**: the kit reads a page of its
     own. Groove opens a second `/Devices/midi` stream and hands the Synth
     Kit its page (`synth.listen`); the kit's thread, in the audio band,
     takes new events every pass - a tick at most - and starts notes
     itself, from a small map the window hands it when it changes (which
     track the keys play, which is the drum track, and which port is the
     Launchkey's surface, whose session pads are not notes). The kit does
     what is on the clock - notes, sustain, bend - and remembers where
     each key's note went, so its release finds it after the selection has
     moved; the window keeps its own stream for what a person sees, the
     Launchkey's lights and recording, and stops starting the sound
     itself. Placing a note at its own sample within the period is left
     for after.
     **DONE on 29 September** (`testing.md` 18.267): the pad from the
     virtual keyboard reaches the kit in 5.6 ms under QEMU, where through
     the window it took 12 to 113. `midi play` waits for a number of pages
     now, since Groove opens two, and the kit starts from its page's own
     place, so nothing sent while Groove starts is lost. **Seen on the
     way**: a note in Groove's first seconds waits behind the whole ring,
     because the kit starts with all eight periods and comes down a period
     a second.
   - **e** - the device's own depth and the shortest period the controller
     holds, on the ThinkPad's HD Audio; and the whole number there.
     **Tried on 29 September and taken back the same day** (`testing.md`
     18.269, 18.276): the audio server kept the device by the kit's rule,
     `depth.h`, and a film under QEMU had a gap in it two runs in three,
     however steady the evidence it asked for - finding a floor by playing
     costs a gap, and the device's is everybody's. The device stays at what
     its driver holds and counts how often it ran dry. **The 0.10.190 stick
     still adapts it**, so `groove --report 30` on the M700 says what the
     device held there and whether it ran dry - the evidence to try again
     with, if it is ever tried again. The shortest *period* the controller holds is
     the next question, and a bigger change: the period is the board's,
     256 frames, in every ring. The kit's window is a quarter second now,
     so a note early in Groove waits behind less, and the audio server is
     born in its band.
4i-f. **BUILT on 29 September (`testing.md` 18.272) - the machine's own
   lateness as the witness to a stall.** `arm-synth-load` excuses an absence the kit and the audio
   server shared only while it is under twice the device's time (`testing.md`
   18.269): the Mac holding the emulated machine off stops both at once, and
   a band that failed for both would hold both off for a turn of the
   spinners. The ceiling is a guess about how long the Mac can stall, and a
   gate found 50 ms (18.271). The machine knows: its timer's ticks come late
   by exactly the stall, and a starved thread leaves them on time. So the
   timer keeps how long its ticks were held off past an interval, a count
   that only rises, per processor (`hal_ticks_missed` counts resyncs, not
   time), `sysinfo` carries it, Groove's report says how much of its window
   the machine was held off, and a shared absence is excused only as far as
   the machine was. On hardware the same number is an SMI or firmware
   stealing the processor, which is worth seeing there for its own sake.
   Built in the kernel rather than the HAL: `thread_tick` compares each
   tick with the last by the counter, on both boards alike - x86's tick is
   a periodic timer with no deadline to have missed.
4i-b. **WANTED since 19 September - where the fortnight went: IPC costs 70%
   more and a context switch 44% more than on 5 September** (`testing.md`
   18.118). Measured at three commits, so it is attributed rather than
   suspected: the growth is everything between 5 and 19 September, which is
   the SMP programme - per-core runqueues with a lock each, a lock on every
   pool and every endpoint, the preemption path, the IPI. Some of that is
   the price of four processors being correct and some may be a lock held
   longer than it needs to be; nobody knows which, and the way to find out
   is to bisect those two numbers over the fortnight's commits. **And to run
   `make bench` where it would be seen**: it is in neither `make test` nor
   `make prepush`, which is why two weeks passed.
   **Taken apart on 2 October** (`testing.md` 18.343) - not by bisecting but
   by counting: `make bench-profile` counts every instruction a benchmark
   runs, by kernel function. A round trip was 1090 instructions against 603
   on 5 September; the seven locks stay, and what had grown around each was
   removed: **68.1 -> 59.4 ticks a round trip (-12.8%), 13.4 -> 12.8 a
   switch**. Still open: a switch is 205 instructions against 193 at the
   baseline's commit, the difference being the per-core time Monitor shows
   and the preemption fix (18.340), both on purpose.

4j. **AGREED on 19 September - threads in a process.** Diego: "Why don't we
   add threading? To the kernel!", "Every modern os has multi threading as
   well as multi processing", "Threading will give us a lot of room for
   speed and super responsive ui and os". Refused until now in `design.md`
   4.5 on an argument written for one core; a process is homed on one of
   four (eight on the ThinkPad), so one program can use one core, and the
   media work above - decoding, mixing, rasterising, simulating - is what
   wants more. **The kernel part** is threads that share a process's address
   space and capabilities, each homed on its own core, with a way to wait
   and wake that costs nothing when nobody waits; `struct process` holds one
   thread today and about forty places in the kernel say so. **The rest**:
   per-thread storage for `errno` and the allocator's lock in the libc, C
   threads for kits, and Lua threads each with a state of their own and
   channels between them. **Written first as `docs/threads.md`**, in steps
   each checkable on its own as SMP's were: a second thread on the same
   core; on another core; exit and kill across cores with memory being
   unmapped under them; the libc; the kit; Lua. Every step a test.
   **`docs/threads.md` is written** (19 September): the inventory of what
   assumes one thread, the design, ten steps, and four decisions Diego's.
   **Its step 0, DONE the same evening (`testing.md` 18.111), was two bugs
   found on the way, wrong today**: a shared
   region's reference count is a plain `++` and `--` reached from several
   cores (`memobj.c`), and a spawn that fails early leaks its process slot
   (`process.c`).

   **Where threads go, Diego's question the same evening** - "I want to
   follow the beos idea which is as really great", "Can we have threads
   where makes sense? In c? What about Lua apps?":
   - **In C, wherever there is a heavy loop**: a kit's decoder, mixer or
     rasteriser, Music decoding ahead, the window manager composing on one
     core while another answers input. The caller does not change - the
     same `use("/kits/...")`, finishing sooner.
   - **In Lua, a thread is an interpreter of its own**, running its own file
     on its own core, and threads talk through channels - a value sent, a
     value received - never shared tables, so the races a lock exists for
     cannot be written in Lua. **Each has its own collector**, so a worker's
     pause never reaches the thread that draws.
   - **BeOS's idea, kept; its mechanism, not.** What BeOS promised was that
     a window never waits on work, and it bought that with two threads per
     window in C++ with locks - which is also why it was hard to program.
     Here the window's thread draws and answers input and nothing else,
     work goes to workers, and a worker's answer arrives in the window's
     event loop as an event, like a click. Coroutines stay for waiting on
     many things at once.
4k. **AGREED on 25 September - MathLab: equations, graphs, and the vector
   units shown working.** Diego, asked while the H.264 work was being
   finished, for after it is pushed: "I want to do a simple Lua app that
   showcases avx sims usage like matrix multiplication and else", "I want
   to show a 2d and 3d graphihg app that shows theae capacity", "Like
   graphical ahowcase of complex mathematical funciones starting with
   f=x*x which is the basic parable", "A mathcad oriented app that we can
   do math equations and graphics using all the available simd features" -
   and "The app is called MathLab".
   - **Drawn first** (`docs/mathlab.html`), as every app is: a worksheet of
     equations, starting with `f(x) = x*x`; 2D plots and 3D surfaces of
     them; and the showcase - the same work timed as plain C and as vector
     code, side by side.
   - **A maths kit in C underneath**, reached as `use("/kits/...")`:
     evaluating a function over thousands of points at once, matrix
     multiplication, the transforms a 3D view needs - NEON on AArch64,
     SSE and AVX on x86-64, each held bit for bit or within a stated
     tolerance to its scalar version, as `yuv.c` is (18.180).
   - **AVX needs the kernel first**: x86-64's context switch saves the FPU
     with `fxsave`, which keeps the 128-bit registers and not the upper
     halves of AVX's 256-bit ones, so a program using AVX today would have
     them overwritten whenever another process ran. `xsave`/`xrstor`, and
     AVX state enabled in CR4 and XCR0, is `arch/x86_64/` work and comes
     before any AVX code (6l says the same for FFmpeg).
   **Drawn** the same afternoon, `docs/mathlab.html`, and changed with Diego
   as he looked at it. **Decided**:
   - **A notebook** - "I want to be able to input functions by hand to plot
     them", "Like a notebook": one column of cells, each a line typed by
     hand, set as mathematics, with what came of it underneath - a function
     of x drawn at once, of x and y as a surface, `plot` for several.
   - **3D graphs turn by dragging, and by a play button** - "Mouse drag is
     good", "Leave out rotating with the keys" (the arrow keys were drawn
     and taken out), "A play button that rotates the 3d grapgh is cool".
   - **The 3D look is MATLAB's `surf`**, from his picture.
   - **A learning tool, with lessons of physics** - "I want this ti be a
     learning tool", "Like how to launch a Rocket", "And the physics
     behind", "And plot the functions and rocket trajectory", "So we can
     have learning lessons", "Of physics", "And a graphical representation
     of the functions and laws". A lesson is a notebook with text between
     its cells, each law typed, set and drawn as a graph, sliders for the
     numbers that matter, the simulation, and questions to try. Drawn:
     a library of eight lessons, and lesson 6, launching a rocket, working -
     thrust, a mass that burns away, the rocket equation with the rocket
     marked on its graph, and the flight with altitude, speed and mass
     plotted against time, all following the sliders.
   - **Everything proposed, and the eight lessons** (25 September) - "MathLab
     I like all your suggestions and sessions": simulations for the lessons
     (a pendulum, a drum skin, the Mandelbrot set), sliders, calculus,
     matrices, more graphs, data, units, sound, and more physics.
   - **For people who know some calculus** - "The target is people that
     know some calculus but want to understand how things work so it needs
     to explain as much as possible". A lesson derives its laws, every step
     a cell and said in words: lesson 6 now derives the rocket equation from
     momentum alone, then counts what gravity and the air take from it
     (574 and 482 m/s of 4,281, the flight's own sums).
   - **The simulations are 3D scenes** (25 September) - "The rocket
     simulator and else should be in 3d if possible so I can rotate and see
     the animation from other angles". A simulation is drawn in the same
     view as a 3D graph and turned the same way, by dragging and by the play
     button, while it runs: the rocket climbs over a patch of ground with
     its path drawn behind it, the pendulum swings in space, the drum skin
     is a surface. What is flat stays a graph - altitude against time is a
     2D plot - and the scene and its graphs are held to one clock, so a
     pause stops both.
   Proposed order, in the drawing: the notebook and its graphs; sliders;
   lesson 6 whole; the maths kit's vector paths and the Benchmark; then the
   other lessons, and the other kinds of cell as they need them.
   **ON HOLD since 25 September** - "Hold on the math lab app for now", the
   same afternoon as the 3D scenes. Drawn and decided as above, nothing
   built; the 3D scenes are decided and not yet drawn.
4l. **IN PROGRESS since 25 September, ahead of MathLab - Cafesa3D, a 3D
   modelling tool after Blender that renders by ray tracing.** Diego: "I want to prioritize
   other app first", "A simple 3d modeling and animation tool like
   blender3d", "A tool I can design a 3d scene with primitives and objects
   like meshes, 3d spheres, cubes, etc", "Search for blender and how it
   approaches modeling", "I wan to be able to design and render 3d scenes
   with 3d rendering algorithms like ray tracing", and "Hold animation for
   now as that is a second version of the app".
   - **Version one is a scene and a render**: primitives and meshes -
     spheres, cubes and the rest - placed, turned and sized in a 3D view,
     given materials, lit, seen through a camera, and rendered by ray
     tracing.
   - **Version two is animation**, and is not started until one is lived
     with.
   - **Blender is studied first** - how it lays out its windows, separates
     an object from its mesh, adds primitives, moves things and renders -
     and **the app is drawn before it is written**, as every app is: a
     mockup in `docs/`, changed with Diego until he agrees.
   - The pixel loops are C, as always: the ray tracer is a kit, and the
     vector units (6l) are what it is for.
   **Drawn** the same day, `docs/cafesa3d.html` (published for his phone,
   https://claude.ai/artifact/UdBLmz1CY3XU5TjZUFmmPx), from Blender's manual
   and the KitBash3D guide: Blender's layout - the 3D view, the Outliner over
   Properties with five tabs, tools down the side, a foot of live keys -
   opening on a still life; the Add menu at the 3D cursor, a primitive's
   numbers kept live in its Data tab; Solid, Wireframe and Rendered; and
   `F12`'s window. Its Rendered view and Render window are a real path
   tracer over analytic shapes, in JavaScript, with Whitted's ray tracing as
   the Preview.
   **APPROVED as drawn, and named** - Diego: "3d tool is perfect", "Let's
   call it Cafesa3D", "Let's build it". So the view turns with a drag on
   empty space, it opens on the still life, and it is built in this order,
   each step used and tested before the next:
   1. **DONE** - the window, the Solid view and selection
      (`/bin/cafesa3d.lua`, the 3D Kit; `testing.md` 18.188).
   2. **DONE** - adding things and moving them: the Add menu with every
      shape Blender makes of faces, X, Delete, Shift D, undo; G, R and S
      with axis holds and typed amounts, the pointer tracked without a
      button (`ui.md` 16.24); the Move, Rotate and Scale handles; and
      Properties' numbers typed and scrubbed (18.190 to 18.193).
   3. **DONE on 25 September** - the ray tracer and the Rendered view,
      moved ahead of the rest by Diego: "Let's prioritize the ray tracer
      renderer so we can see how it looks", "Also multi core usage", and
      "The rendered should use simd and vector multiplication where
      necessary for speed". In the 3D Kit rather than a `/kits/ray`
      (`design.md`, the 3D Kit): path tracing and Whitted's, four-wide
      hierarchies and packets of four triangles in NEON and SSE, a worker a
      core at the LOW band, and the Rendered view starting again whenever
      the eye or the scene moves (`testing.md` 18.195).
   4. Materials, lights, the camera and `F12`. **`F12` and its Render
      window DONE with step 3**, as the drawing has it, and materials,
      lamps and the sky reach the tracer; the Material tab's numbers
      editable is what is left.
      **DONE on 26 September** (`testing.md` 18.198; this said NEXT until
      the roadmap was read back on the 27th) - asked for a tutorial and
      told the Material tab could not colour anything yet: "Make materials
      editable first". So: the presets, the base colour and every number
      in the Material tab editable, a texture section in it in the same
      chips (the kit's patterns, a second colour, scale and bump), and the
      World tab's sky; each an undo step, and the Rendered view starting
      again on each.
   - **A tutorial, launched from Cafesa3D's menu** - Diego, 26 September:
     "Let's write a tutorial in html on how to use the cafesa3d app", "A
     tutorial on how to use the UI and how to make a car (the car you
     built)", "A tutorial for new users to familiarize with the interface
     and concepts", "Objects, lighting, textures, modeling, etc", "Then
     render options and processes", "That tutorial will be able to be
     launched from cafesa3d menu", "It should launch the browser with the
     html content". An HTML page in `docs/`, carried in the image, opened
     in Kosmos's own browser from the dots menu; every step in it one the
     app can do, which is why materials come first. **Then the roadmap
     here resumes** ("After the tutorial we will continue with your
     roadmap on cafesa3d").
     **With screen captures** - Diego, the same day: "Make sure we add
     screen captures to the HTML tutorials to make it easy to follow".
     Kosmos's browser drew no pictures, so it gains them: `<img>` laid out
     as a box of its own by `web_paint.c`, the picture decoded by `gfx.png`
     or `gfx.jpeg` and stretched into it by `browser.lua`. And the browser
     reads a page the image carries where it lies, as an `asset:` address,
     rather than Cafesa3D copying the pages into /home first - where a
     screenshot is more than one file of the RAM filesystem holds (16 KB).
     The pictures are taken by a tool that drives Cafesa3D in QEMU, so they
     are taken again when the application changes rather than going stale.
     **Two things the tutorial found, for their turn**: the Outliner shows
     seven names and does not scroll, so a scene of twenty-five parts has
     names nobody can click - **scrolling with the wheel in 6n's 6d** (the car chapters set the stage first to stay
     inside it); and in Kosmos's browser the space between two words of a
     link is not part of the link - `web_page_link_at` tests each word's
     box, and a click that lands between them does nothing.
   - **AGREED - scripting, in Lua** - Diego, 26 September: "What if we add
     scripting capabilities to cafesa with our one Lua programming
     language", "This means we could design scenes with code in a
     scripting editor", "We would need to think about the bindings and else
     but it would make perfect sense as it's already made in Lua". Blender's
     answer to the same wish is Python and `bpy`; here the language is
     already the application's. The shape proposed, for Diego to agree or
     change before anything is drawn:
     - **A Script panel** - an editor beside the view, and Run. A mockup
       first, as for any window.
     - **A script is handed the scene and nothing else**: a Lua environment
       of its own with `scene.add{ kind = "box", size = ..., loc = ... }`,
       materials, textures, lamps, the sky and the camera - the calls the
       Properties tabs already make - and no `fs`, no `sys`, no `use`. What
       it was not handed it cannot reach, as everywhere else in Kosmos.
     - **One Run is one undo step**, errors come back with their line, and
       a loop that never ends is stopped by an instruction count rather
       than taking the application with it.
     - **Scripts are saved with the scene** (step 5), and the three samples
       - written today by `tools/cafesa3d_samples.py`, in Python on the Mac
       - become scripts Cafesa3D runs itself. **Not for now**, Diego on 27
       September: "We don't need the house car and plane as scripts for
       now" - the samples stay glTF files, and 6n's 6e is the tutorial.
     Diego, the same afternoon: "Scripting proposal suits perfectly". It
     comes after saving, since a script wants to be saved with its scene.
     **Drawn the same day** (`docs/cafesa3d-scripting.html`), and **its five
     choices answered that night**, each as the page drew it: the panel
     **beside the view**; a Run **replaces** what the last one made, so
     changing a number and running again turns a knob; **one script a
     scene**; it runs **on Ctrl Enter only**, never by itself while typing;
     and **Shift F4** opens it. And a sixth: **the editor in the panel is
     the IDE's** (6n) - one component for text, the cursor, selection,
     undo and colouring Lua, used by both - so the IDE is drawn first and
     scripting is built on what it makes.
   5. **DONE on 26 September - saving and opening glTF** (`testing.md`
      18.199). Diego, 26 September: "We need a way
      to save scenes in cafesa", "If not the app is useless". The format is
      the one the samples are already in - glTF 2.0, with Cafesa3D's own
      numbers in `extras` - so the reader is the one path back in and
      another program still reads the file. Save, Save As and Open in the
      dots menu and on Ctrl S, Ctrl Shift S and Ctrl O, through the Open and
      Save panel; the header marks a scene with unsaved changes.
   5b. **DONE on 26 September, with saving - full screen** (18.199).
      Diego, the same message: "the
      cafesa app needs a full screen mode as I will be using it in my ultra
      widescreen monitor tonight at 3440x1440 resolution for increased
      viewport space". F11 and the dots: the whole of Cafesa3D laid out
      across the screen, the 3D view taking what the panels do not and the
      Outliner as tall as the room allows. A window that draws its own
      pixels cannot be resized, so a second window is opened at the screen's
      size and the first closed - in the same process, so the scene stays.
      The view keeps its vertical angle, so a wide screen shows more to
      the sides rather than zooming in.
   5c. **AGREED - importers and exporters, as translators.** Diego, 26
      September: "Can we do a blender or other 3d format importer", "I like
      that we have collaboration with other formats maintaining our native
      one as now", "We could import and export in other formats and we can
      have these as plugins so we can add these in the future". glTF stays
      the native format; other formats come in and go out through
      translators - BeOS's Translation Kit, one file each in a folder
      Cafesa3D lists, each declaring the extensions it reads or writes and
      turning bytes into the scene description `scenefile.lua` already uses
      (and back). A translator is Lua; its byte loop, where it has one, is
      a C function in the 3D Kit, as base64 already is. The formats, by how
      much of what can be downloaded they open, in order:
      - **glTF binary, `.glb`** - what Sketchfab, Poly Haven and most
        modern libraries hand out; the same content as `.gltf` in one binary
        container, so the reader is a few lines around the one we have.
      - **Wavefront OBJ with its MTL** - the oldest common format and still
        everywhere (TurboSquid, CGTrader, Free3D, NASA); text, meshes and
        simple materials.
      - **STL** - 3D printing's format, and the largest free libraries of
        all (Thingiverse, Printables); triangles only, no colour.
      - **FBX** - Autodesk's, and what game asset stores and Mixamo give;
        closed, so read through `ufbx` (MIT, one C file), vendored.
      - Export first to OBJ and STL, which every other program reads.
      - **Not `.blend`**: Blender's own file is its memory written out and
        changes with every version; Blender exports glTF faithfully, and
        that is the way in.
      **First part DONE on 26 September** (`testing.md` 18.200): glTF as
      other programs write it - nested nodes, several parts a mesh,
      unlisted triangles, interleaved points, a buffer beside the file - and
      `.glb`, opened or imported; OBJ with its MTL, and STL, imported and
      exported through `/lib/translators/`, their loops over bytes in the
      3D Kit (`k3d_formats.c`). **Import...** adds to the scene, **Export**
      writes it. **FBX DONE on 26 September** (18.203): through `ufbx`,
      vendored, read only - Blender's, Maya's and 3ds Max's own files held
      to the OBJ each program exported; lamps and cameras in an FBX are
      counted and said, not read yet. **Next here**: pictures on materials
      (image textures), which is what most downloaded models wear and none
      of this reads yet - an FBX's embedded ones included.
   5d. **AGREED on 26 September, as `docs/renderfarm.md` has it - rendering on several machines.** Diego, 26 September:
      "What if we have a cluster of kosmos machines with cafesa installed
      and we could use these machines as a rendering node", "a main node and
      slave nodes that act as rendering nodes so we can use not only the
      cores in the current machine but remote nodes of other machines",
      "This might need a good architecture behind the ray tracer rendering
      plugin so it can leverage multiple nodes as well as multiple cores".
      What the tracer already gives this, and why it fits:
      - **A render is already cut into independent work**: tiles and
        passes, handed to workers by a counter. A node is a worker that is
        further away.
      - **Every sample's randomness comes from its tile, pass and pixel**,
        so a pass is the same wherever it is traced - the tutorial's two
        runs rendered bit for bit the same picture. So the main node can
        hand each node whole passes and add the results, and the picture is
        the one a single machine would have made.
      - **The scene travels as the file saving writes** (step 5), which is
        why this comes after it, and a node reads it with the reader that
        trusts nothing in a file - a node must not trust its main node's
        bytes more than any other file's.
      - **Behind the same interface Cafesa3D uses now**: `k3.render`
        answers a job with passes, rays and paint; a farm answers a job of
        the same shape, so the application does not change when the
        machines do.
      - **A node need not be Kosmos**: the tracer is portable C that
        already builds on the Mac for its tests, so a Mac or a Linux box can
        be a node beside the Kosmos ones.
      What it needs and has not got: a render node as a program with a
      network capability, a declared protocol for scene, passes and results
      (control by message, the passes' pixels as the bulk), finding nodes
      (named by hand first), and a node that drops out mid-render handing
      its passes back to the others. Drawn and agreed before any of it is
      built. **Written up on 26 September: `docs/renderfarm.md`** - split by
      passes rather than tiles, a `rendernode` program with the kit and the
      network and nothing else, a declared protocol, a farm's key, and five
      steps, the first tested with two QEMU machines on a socket network. **Agreed as
      written** by Diego that night, to be built after scripting and the IDE.
   5e. **DONE on 26 September - the Render tab's settings, and Save as PNG**
      (`testing.md` 18.201): Final or Preview, samples, the view's
      samples, bounces and the size - four chips up to 3440 by 1440, or
      typed - saved with the scene; F12 at that size, shown shrunk when the
      screen is smaller, and Save as PNG into /home/Renders through
      `gfx.encode_png` (stb_image_write, vendored). **Still wanted here**: a
      denoiser, and the Rendered view at a fraction of the size, for a wide
      screen under emulation.
   5f. **DONE on 26 September - Stop, and F to frame the selection**, both
      asked for by Diego while trying it on the Mac. "The render screen
      needs a stop button if i want to cancel de render scene before it
      finishes": the button that says Render again once a render is done
      says Stop while it runs, in the same place, and Esc does the same;
      the picture so far stays, and Save as PNG saves it. "When i select an
      object in the viewport and I press F it zooms into the object like
      blender does and positions the object centered in the screen": F
      brings the selection's middle to the view's middle and near enough to
      fill it, from the side the view already faced, sized by its triangles
      where they are in the world; with nothing selected it is Home. The
      wheel now comes as close as 25 cm, so it does not jump back from a
      small thing F framed. And, the same evening: **Cafesa3D opens
      maximised** ("3d tools are mostly used maximized"), at the rectangle
      the window manager's `workarea` gives, opened with `maximised`; **the Add menu opens under its
      button after the window has been dragged** (a direct window now hears
      `moved`); and the Add menu's Import... works, where it said "Import
      OBJ..." and did nothing (18.202).
   5g. **WANTED - a panic an application can be told about.** Found on 26
      September (18.202): `panic` inside a process that does not own the
      console writes nowhere - the kernel refuses the write - so every
      application's panic is `ended, code 70` and nothing else. It should
      reach the console the way `print` does, or the log.
   5h. **WANTED on 27 September - Duplicate, and every key in one place.**
      Diego, with a photograph of Cafesa3D and Blender's keyboard sheet:
      "We need a shortcut and menu option to duplicate objects like
      blender", and "Also I want a button that pops up all key commands and
      shortcuts". So **Shift D**, as Blender's - a copy of the selection,
      named as Blender names one (`Cube.001`), taken up to be moved at once
      until a click puts it down or Escape leaves it where the original is -
      and **Duplicate** in a menu beside Delete; one undo step. And a button
      in the header that opens **every key Cafesa3D has**, grouped as
      Blender's sheet groups them - the view, selecting, the objects, the
      files, the panels - read from the same table the keys are handled
      from, so the sheet cannot fall behind them. The window is drawn first.
      **Found on reading the keys: Shift D was already there**, the copy
      following the pointer as Blender's does - in no menu and not in the
      foot, so nobody could know. **Drawn the same day** in
      `docs/cafesa3d.html`: Duplicate beside Add in the header, and a Keys
      button (and `?`) opening every key in six groups; asked whether
      Duplicate belongs in the header or a menu for the selection. **Diego:
      "both"** - in the header beside Add, and in a menu beside Delete.
      **DONE the same day** (`testing.md` 18.226): Duplicate beside Add and
      in the selection's menu, a right click in the view; Keys beside
      Render and on `?`, the sheet drawn from the table the keys are now
      handled from.
   6. The vector units in the kit, measured.
   Then Edit mode, and animation last.
   - **Sample scenes: a house, a car, a plane** - Diego, 25 September:
     "When done let's create a couple of sample scenes with 3d designs", "A
     house", "A car", "A plane". Made of the kit's primitives, turned and
     sized: a roof is a three-sided cylinder on its side, wheels are
     cylinders turned a quarter, a fuselage a cylinder with a cone for a
     nose, wings and a tail flattened boxes. They are files Cafesa3D opens,
     so **the reading half of step 5 comes forward to just after step 2**,
     and the three are the first scenes it opens; step 3's renderer gives
     them their look.
     **First cut DONE on 25 September** (glTF read by `/lib/json.lua` and
     `/lib/scenefile.lua`, the scenes written by
     `tools/cafesa3d_samples.py`, opened from the dots' menu; 18, 25 and 32
     objects). Diego, on seeing it: "I was expecting a much more polished
     scenes and complex to showcase the modeler capabilities", "With more
     detail and textures", "Show me how the ray tracer rendered scenes look
     when they are ready", "For these scenes". So, in this order: **the
     ray tracer** (step 3, and step 4's materials with it); **textures** -
     3D procedural ones first, as Blender's Brick, Checker, Noise and Wave
     nodes are, worked out from the point on the surface so nothing needs
     unwrapping and the Solid view and the ray tracer share them; **a mesh
     kind** in the kit, arbitrary triangles, which glTF carries anyway, so
     the samples can have shaped parts - a fuselage turned on a lathe, a
     body lofted from sections, bevelled edges, tori for tyres; then **the
     three rebuilt with far more detail**, rendered, and shown to him.
     **All four DONE on 26 September** (`testing.md` 18.197): the ray
     tracer (step 3 above); **textures** in the 3D Kit - checker, brick,
     roof tiles, noise, wood and marble, in the object's own metres, laid
     by which way a surface faces, each with a height the tracer bends the
     surface by - **in the tracer only so far**, the Solid view showing the
     base colour; **a mesh kind**, its normals Blender's auto smooth, read
     from glTF's accessors - any program's whose buffer is in the file,
     which brings the reading half of step 5 the rest of the way; and the
     three **rebuilt**: 202, 76 and 106 objects, lathed, lofted and
     bevelled, every surface textured.
   - **Every acceleration the machine has** - Diego, the same evening:
     "Make sure we used all available acceleration modes from simd and avx
     and in the future gpu acceleration when available". So the 3D Kit's
     loops - the rasteriser's pixels, a ray against boxes and triangles -
     are written with a scalar version that is the reference and vector
     versions held to it, as `yuv.c` is (18.180): **NEON** on AArch64,
     **SSE** on x86-64 now, and **AVX and AVX2** once the kernel saves
     their registers (6l's first step: `xsave`, CR4.OSXSAVE and XCR0 -
     before that an AVX register would be overwritten by any other
     process). **That step is done** (0.11.325, `testing.md` 18.720): the
     LLM Kit was first through it. **Every core, from the start** - Diego: "We can't use all
     cores for ray tracing now?", "We currently support multi core and
     multi threading", "So I expect cafesa3d uses all available cores".
     He is right, and the first answer here was read from `threads.md`
     rather than the kernel: C threads exist (`kosmos_thread_start`,
     `threads.md` step 3) and every new thread is placed on the least busy
     core (`place_new_thread`). So the 3D Kit, which is C, renders with a
     worker thread a core inside Cafesa3D's own process. What the
     unfinished steps mean for it: `malloc` is not under a lock yet (step
     7), so the workers allocate nothing and the main thread makes every
     buffer before they start; there is no futex (step 5), so they share
     out tiles through an atomic counter. The Solid view's rasteriser is
     measured for the same in step 6. Lua threads (step 8) are not needed:
     the loops are the kit's.
     **The GPU when Kosmos has one** (4h): the kit's interface is a scene
     and "draw it", never how, so a GPU renderer can stand behind the same
     calls - the application does not change when the hardware does.
     Step 6 is where each is measured; none is taken on faith.
5. **NEXT - Kosmos looking like its mockups.** Diego, 18 September: "i love
   the tabs in the windows like BEOS instead of the full windoe tab like we
   have today", "can we have a appearance setting to switch between full tab
   like windows or linux or beos", and "i would like to polish the entire
   Kosmos UI in several ways. The screenshots you design look great but the
   UI then lacks polish in certain areas, like color schemes, ui layouts,
   spacing in widgets, fonts", "the fonts used in the screenhot look great".
   Three parts:

   1. **DONE on 19 September - the title's shape, a setting in
      Appearance** (`testing.md` 18.107): BeOS's tab, as wide as
      the title, or a bar across the whole window as Windows and Linux draw
      it. The code already calls it a tab (`TAB_H` in `wm.lua`) and draws it
      full width. The tab by default, being the one Diego prefers.
   2. **DONE on 19-20 September - IBM Plex as the default faces**, with the
      style guide (`docs/styleguide.html`): Diego, "Style guide looks
      great", which takes the page as drawn - **`beos` as the default
      theme** instead of starting dark, and Plex in its roles. Plex Sans and
      Plex Mono were already in `assets/fonts/` with their licences and
      unused, every default face being `spleen`, the 8x16 bitmap; the four
      roles are Plex now, with a fifth, `heading`, that the guide names and
      the kit had no role for. What it cost was real and was paid: the
      display harness finds rows by the 16-pixel face they were written
      for, so it pins its own look, and a check on the default runs before
      that pin.

      **Plex Sans Condensed was downloaded and vendored** with its licence,
      and the first desktop the change drew was wrong - for reasons that
      were not the fonts (`testing.md` 18.123, `ui.md` 16.16). The window
      manager had never loaded its own faces, applying only what
      `/home/.appearance` named, so applications laid themselves out in Plex
      while the process that draws their text still held the bitmap; and
      `gc:text` clipped every string by counting cells, exact for a bitmap
      font and a lie for any other. Both bugs were older than this item and
      both were hidden by the default being the bitmap - as were the two
      checks that should have caught them, neither of which could fail as
      written. All four fixed on 20 September.
   3. **The polish, drawn first and APPROVED on 19 September**: the style
      guide (`docs/styleguide.html`) - colours, the spacing scale, the type
      sizes, and every widget beside what it looks like today - is accepted
      as drawn, and is applied one application at a time, each photographed
      against its drawing.

      **And the widgets that still count cells**, found reviewing the fix
      above and left for this part rather than pulled forward: `ui.lua`'s
      text field places its caret at `4 + (caret - from) * GW`, highlights a
      selection `#shown * GW` wide and scrolls by `(w - 8) // GW`, where
      `GW` is `gfx.font.w` as it was when the file loaded. That is the same
      mistake as the clipping, in the one widget where being a few pixels
      out is felt on every keystroke, and the same answer applies: measure
      the prefix. The terminal already asks, through `cell()`.
5b. **AGREED on 20 September - Appearance, redrawn.** Diego, looking at it
   with IBM Plex in force: "i realised we need to revisit this appearance
   app as it needs a better design, spacing, and ordering of widgets since
   we added a lot and is too packed and small", "let's work on the design of
   this app as a part of the entire UI redesign we are working on with the
   new style layout we worked". It is seven groups stacked in one 380-pixel
   column - Palette, Desktop, Fonts (three lists side by side), a button,
   Wallpaper, Window titles, and a status line - with lists three rows deep.
   **Drawn first**, as every app is (`docs/appearance.html`), shown to him
   and changed until he agrees; the code follows the page.

   **Drawn and agreed the same afternoon.** Four questions, and his answers:
   "1 two columns, 2 miniature desktop, 3 yes, 4 nothing".

   - **Two columns**, 668 x 530 rather than 380 x 580 - wider and *shorter*,
     with lists six rows deep. Palette, desktop colour and wallpaper down
     the left; type and the window's shape down the right.
   - **A miniature desktop for the preview**, which is the expensive answer
     and the right one: a little window drawn in the palette and the faces
     being chosen, with a title bar, a heading, two buttons, a list, a
     paragraph and a terminal line - **every role at once**, and what a
     palette and a face look like *together*, neither of which a line of
     sample text can show. BeOS's panel did this.
   - **Headings become a fifth role** (`heading`, Plex Sans Bold 18): it
     arrived with the style guide and applications have been using it while
     the panel pretended it did not exist.
   - **Each role reports what it is set to** on its own row, so the panel
     answers the question you came with before you touch anything; and
     *Palette default* moves beside the palette it resets and says what it
     does.
   - Nothing else added: a light/dark switch, the pointer's size and the
     double-click speed were considered and left out, because none of them
     exist to be set yet.

5s. **AGREED on 21 September - a theme called Plex, which looks exactly
   like the mockups. Colours and faces DONE on 22 September** (`testing.md`
   18.135, `ui.md` 16.9), **and the spacing inside a widget** - list rows,
   buttons and fields (18.136). **Left: the spacing between widgets**, which
   every application sets with its own numbers - 12 and 10 in Appearance,
   14 in Music and Shortcuts, 4 in the Deskbar - so one theme-wide gap moves
   some of them under every theme. **AGREED on 22 September**: Diego, "yes
   to theme spacing" - and **superseded the same day by 5x**: after using
   it, "we should have a fixed widget layout and just use fonts that adhere
   to the widget and windows layout". Spacing is the kit's and fixed, not a
   theme's. Diego, on `docs/indicators.html`: "i love the font
   used in the mockups", "can we create a theme for kosmos that has this
   exact fonts selection, sizes and all and add it to the available
   themes?", "the theme is called Plex", and "i want the theme to look
   exactly as the mockup, same fonts same sizes same spacing, same colors".

   **What that asks of the theme format, which today is a palette and
   nothing else** (`themes.lua`, `theme.read`): fonts and spacing are not
   part of a theme. The five roles are set one by one in Appearance and
   kept in `/home/.appearance`, and the spacing - padding, row heights, the
   bar's height, the gaps between things - is numbers in the kit. So Plex
   is three pieces of work, in order:

   - **colours**: a fifth shipped theme, `plex`, from the mockups' own
     values - the desktop `#3d63b8`, the bar `#e7e7e3`, panels `#f4f4f1`,
     rules `#cfcfc9`, ink `#1e1e1e`, dim `#6c6c66`, accent `#2a55c9`, good
     `#2f8a3e`;
   - **fonts**: a theme names a face and a size for each role -
     `font.ui = ibmplexsans 13` - and Plex's are Plex Sans, Plex Sans
     Condensed SemiBold and Plex Mono at the mockups' sizes. Diego: "then
     we either need to add font selection to the theme?", and then "like a
     theme is a complete color scheme + font selection?" - **yes: a theme
     is complete**, colours, fonts and spacing, every one written in its
     file. Proposed first was a theme that could leave the fonts out and
     so leave them alone; that is a completion rule the reader has to
     know, which is what *explicit over hidden* rules out. So Photon, BeOS,
     Platinum and IRIX get the faces and spacing they use today written
     into them and look exactly as they do; choosing any theme sets all of
     it; and a role changed afterwards in Appearance is kept as the
     person's own on top of the theme, and shown as such;
   - **spacing**: the kit's paddings and row heights become tokens a theme
     can set, with today's numbers as their defaults.

   **The mockup is a web page and Kosmos is not**, so which element of it
   is which role is a decision, not a reading: the page's 16 px running
   text against a 14 px widget, a 42 px page title against a window's
   title bar. That mapping is written down and agreed with Diego before
   anything is coded: **`docs/plex.html`, 21 September** - every colour,
   face, size and spacing value with the mockup it comes from, the ones no
   mockup draws marked as proposals, and four choices for Diego where the
   mockups disagree or the kit would need new drawing. **His answers, 22
   September**: widgets in Plex Sans 14; reading text in Plex Sans 16;
   headings in Plex Sans SemiBold, a file added from the same family; and
   no rounded corners and no shadow for now.

5zb. **DONE on 22 September - a released stick in one command**
   (`tools/getstick.sh`, `testing.md` 18.146). Diego, on his MacBook Pro,
   after writing 0.10.115 from GitHub by hand: "can we make 1 single script
   that does all this commands at once? just passing by argument the version
   number to download and write to the stick?" `bash getstick.sh 0.10.115`
   downloads, checks against the release's `SHA256SUMS`, unpacks, and hands
   over to the release's `mkusb.sh`; with no version it lists the releases
   that have a stick. **Every stick release carries `SHA256SUMS` from now
   on**, and an empty `/home`.

5za. **DONE - icons at 16, 32 or 64, chosen where they are shown**
   (`testing.md` 18.148, `ui.md` 16.19). Diego: "with the new icon sizes we
   should also be able to select icon size on desktop, tracker icon view
   and else", and then, of the sizes: "16,32,64 are the correct ones" - the
   three Haiku exports that the image carries since 0.10.112 (5v), so at
   100 per cent every icon is drawn pixel for pixel, with nothing averaged.
   **Sizes are points**, like every other size once there is a scale (5z):
   a 32 at 150 per cent is 48 pixels, averaged down from the 64 by the
   window manager, which upgrades an icon's source itself.

   Built: `/lib/iconsize.lua`, the three sizes and the choice, kept per
   place in `/home/.tracker` under a key for each - `desktop_icon_px` and
   `window_icon_px` - and read when the place opens. Tracker's cell is the
   sum it always was and now says so - `max(84, px + 52)` by
   `px + 8 + 2 * GH`, the 84 by 72 it was at 32 - so the grid follows the
   pictures. **Two places, and they turned out to be two**: the desktop,
   where the only way to a menu is a right press on the background, and a
   Tracker window's View menu, which offers the sizes only in icon view
   because a list has no icons in it.

   The width was the *label's* first, which is 84 at every size, and Diego
   said what that looked like at 64: "yes widen the cell at 64". It is the
   icon with the same 26 pixels either side that the old 84 gave a 32, and
   never below 84, so only Large widens and a name that was cut to
   `cheats~.html` fits whole.

   And two things that came out of it. A menu item can be **marked** -
   a diamond in a column of its own, `mark` in `ui.lua` - so a menu of
   choices says which one you are looking at; the View menu marks its
   layout, its sort column and its icon size. And a menu bar's `items` may
   be a **function**, worked out when the menu opens rather than when the
   window was made, which is what lets a mark say what is true now.

   **A bug it found**: `fit_backdrop` moves the desktop below the strip and
   told it with a `resize` and no `moved`, so the desktop's idea of where
   it was on the screen stayed 0. Nothing had ever needed it, because the
   only thing that does is a menu and the desktop had none - the first one
   opened 32 pixels above the pointer, over the Deskbar.

   **Left**: nothing else draws a grid of icons today. The Open/Save panel
   is a list and has none; a place that grows one takes a key of its own
   and the same two lines.

5z. **APPROVED on 22 September - a size for everything, not for the
   fonts: a scale. The first two stages DONE, 0.10.115** (`testing.md`
   18.145, `ui.md` 16.18). Drawn in `docs/looks.html` and approved - "the
   proposed size slider is great as it is", "with the %" - and then Diego:
   "start on the size slider". Built: the window manager at a scale, read
   at startup and applied at its edge with each window - opening, drawing
   commands, commits, events, its own chrome and faces, own-pixel windows
   stretched - and changed with windows open from Appearance's Size row,
   which rebuilds every window at its new size. **Left, the third stage**:
   a way for an application to learn the screen's size in points *before*
   it opens a window - Lite XL sizes its buffers from `/dev/screen` first,
   so at 150 its bottom is cut; the window manager's own drawings that are
   not windows - the pointer, the level bar, a drag's label, the launcher
   pad; the small offsets inside the title bar's boxes; and a menu strip's
   padding over an own-pixel window. Diego, on the
   ThinkPad with 0.10.111: "fonts are too small on a 1920x1080 14 inch
   panel like the t14", "Make them 2 point bigger all of them and the
   window tab title 4 points bigger" - and then, before any of that was
   built: "What we can do is add a setting like Windows does that allows
   you to use the UI at a certain magnification factor", "currently it's at
   1x and you can basically put it in a 1.2x, 1.5x, even 2x", "like a
   magnification for the UI instead of choosing independent font sizes",
   "a factor multiplier of all the things in the UI", and, with a picture of
   iOS's Larger Text: "Something like that slider of iOS" - a stepped
   slider, a small A at one end and a large A at the other, with detents.

   **So the fonts were not made bigger.** A face that grows alone is what
   broke windows before 5x; a scale grows the layout and the faces
   together, so 5x holds at every step, and a larger face on the ThinkPad is
   the scale's job.

   **Proposed, in the drawing** - the Size row in Appearance, a slider of
   seven steps: 100, 110, 120, 135, 150, 175 and 200 per cent, which
   includes the three Diego named. Kept in `/home/.appearance` with the
   look and the wallpaper. At 150 the ThinkPad's 1920 by 1080 is 1280 by
   720 to a window, and a window larger than the screen it is given has to
   be fitted to it.

   **How it would be built** - applications keep their numbers: sizes and
   positions stay in the units they give today, and the scale is applied
   where pixels are made. The window manager already draws every kit
   window from its commands (`gc` in `ui.lua`), so it multiplies them as
   it draws; each face is loaded at its size times the step, so text is
   drawn at that size rather than magnified; icons are averaged down from
   Haiku's 64s (`stretch`'s `smooth`, 5v); a window that draws its own
   pixels - a game, a film, the cube - is told the step and chooses for
   itself; the pointer is divided back on the way in; and the window
   manager's own chrome, the tab and the border, scales with the rest.

   **The drag, found on the ThinkPad and fixed** (0.10.116): Diego at 110
   per cent, "if you grab a window by the titlebar ... you will see the
   mouse is off by a margin", "even worse with more scale". The window
   manager's own drag called the handler an application's `move` goes
   through, with the screen's pixels - and that handler multiplies what it
   is given, so the window went 1.1 or 1.5 times as far as the pointer and
   slid out from under it. `move_window` places a window in pixels;
   `handlers.move` converts points and calls it, as `resize_window` and
   `handlers.resize` already did.

   Every step is a test at 100 and at 150 per cent. **The steps are
   agreed as drawn**, the percentage beside the slider included; the
   design goes into `ui.md` before code.

5y. **DONE on 22 September - very few options: four looks, and nothing
   else to tune.** Diego, straight after 5x: "Too many config
   options make the system vulnerable to changes and complicated", "We
   should stick to very few options in colors and fonts", "To maintain
   clarity and efficiency" - and, correcting a proposal that kept the old
   themes and trimmed around them: "This is different from what we were
   looking for. Let's just make 3 or 4 good design options in colors and
   fonts and stick to those."

   So a **look** is a whole: colours, faces, the Deskbar's colour and the
   desktop's, designed together, on the one fixed layout of 5x. Somebody
   picks a look, not its parts. Four, drawn before anything was built
   (`docs/looks.html`) and **approved on 22 September** - "Those 4 looks are
   great": **Plex**, as built, and the default; **Plex Night**, the same in
   the dark; **Classic**, BeOS's grey and yellow in Plex type; **Studio**, a
   near-black look for the media applications with one warm accent. Built
   in three steps: **the looks as the themes - done, 0.10.109** (`testing.md`
   18.139); **the fixed layout - done, 0.10.110** (5x); and **the Appearance
   panel down to a look, a wallpaper and the Deskbar's height - done,
   0.10.111** (18.141), built from the drawing in `docs/looks.html` after
   Diego's "the panel is right, build it". The
   per-role faces and sizes, the colour swatches, the title's shape and the
   other themes left the Appearance panel, and the Deskbar's height left it
   in 0.10.112 (5v): what stays beside the look is the wallpaper.

   **And a scrollbar's thumb in the look's tab colour - done, 0.10.113**
   (`testing.md` 18.143). Diego, 22 September, with a picture of Mac OS 9's
   Appearance control panel: "i want the scrollbar handle to be colored
   after the tab bar color as an accent color like how macos 9 had it". The
   thumb is filled with `tab` and carries Platinum's grip, four raised
   ridges across its middle; the trough and the arrows stay grey. Every
   list, tree and text view gets it from the kit, and the browser draws the
   same thumb into its own pixels. **Taken back on 24 September (5zr)**:
   "We should go back to scrollbars and handle with the same color" - the
   thumb is the controls' grey again, with the grip in the look's edge
   colours, and greying it in a window that is not in front no longer
   arises.

   **And three more the same afternoon - done, 0.10.114** (`testing.md`
   18.144), all Diego's on 22 September:
   - **A title bar across the whole window**, not a BeOS tab: "i want to
     switch back the tabs from be os style to full width". Not a setting:
     the shape saved by the old panel (`tabs` in `/home/.appearance`) is
     read by nothing, which also retires the leftover found while the
     thumb was written up - a machine whose file said `beos` would have
     kept the tab under a new default alone.
   - **The Deskbar in the look's tab colour**: "the deskbar tab color
     should be yellow or at least the same color of the acccent color of
     the theme". `bar` and `bar_text` are gone from the theme format, so
     the tab and the Deskbar are one colour that no look can let drift
     apart (and a scrollbar's thumb with them until 5zr). Plex's Deskbar is its yellow now, not the
     stone the mockups drew; Classic's is yellow where R5's was grey.
   - **A maximise box greyed, not removed**, on a window that cannot be
     maximised: "when a window cant be maximixed we shouldnt remove the
     button we should just gray it out and disable it". Flat, its glyph in
     `text_dim`, and a press on it does nothing - before, with no box
     there, the same press took the window by its title.

5x. **DONE on 22 September (0.10.110, `testing.md` 18.140) - one fixed
   layout, and faces that fit it.**
   Diego, after using Plex at 16 on the ThinkPad: "I realized the changing
   of spacing on fonts alter the window widget placing and brakes it. We
   should have a fixed widget layout and just use fonts that adhere to the
   widget and windows layout", and then "And that layout is fixed".

   **This reverses the direction of 5s's spacing half, 0.10.106's padding
   and the Appearance panel's relayout (0.10.106):** there, a row was as
   tall as its face plus a theme's padding, so a larger face moved every
   widget below it - and an application that places its widgets at fixed
   positions broke. Now the geometry is the kit's and it does not move:

   - **Fixed sizes, in pixels, the same in every theme**: a list or menu
     row, a button, a field, a window's tab, and since 5v the Deskbar.
     Chosen so that 16-pixel IBM Plex fits, which is the size the ThinkPad
     wants.
   - **A face fits its box or is not allowed at that size.** Each role
     has a largest size its box can hold; Appearance offers only sizes that
     fit, and the kit clamps anything larger - a theme or a saved setting
     that asks for more gets the largest that fits, and the log says so.
   - **Text longer than its box is cut there**, never spilling onto the
     widget beside it.
   - **Themes change colours and faces, not geometry**: `row_pad`,
     `button_pad` and `field_pad` leave the theme format, and the Appearance
     panel lays itself out once, like any other window.
   - **The Deskbar is 32 and part of the layout** (5v). It was Diego's
     choice among three heights for an afternoon, until he fixed it.

5w. **WANTED on 22 September - the Deskbar collects its events while a menu
   is open.** On the ThinkPad with 0.10.106, after a run of Deskbar menus:
   `wm: Deskbar is not collecting its events; dropped a mouse move`. The
   window manager bounds a window's queue and drops when it is full, which
   is right; what is not right is the Deskbar stopping its polls while one
   of its menus is up, if that is what happened - a menu is a window of its
   own, and the bar should go on answering underneath it.

5v. **DONE on 22 September - the Deskbar is 32 pixels, fixed** (0.10.112,
   `testing.md` 18.142). Diego, on the ThinkPad: "Taskbar size should not
   be changeable let's make it fixed at 32". It is `theme.metrics.deskbar`,
   beside the rows, buttons and tabs of 5x, and nothing chooses it: the
   Appearance panel, the theme format, the window manager and
   `/home/.appearance` carry no height, and one a `/home` saved before is
   ignored. A 32-pixel icon in a 32-pixel bar touches both edges, so its
   icons are 24 - Haiku's 64-pixel exports averaged down (`stretch` grew a
   `smooth` mode for it), with the 16s and 64s vendored beside the 32s
   (Diego: "We can download haiku icons in 16 and 64 as well"). The tab
   height `theme.metrics` gave, 20, had been wrong since the tab grew to 26
   for the ThinkPad; it is 26, and the window manager reads it from there.

   **What it was, for an afternoon** (0.10.108, 18.138): Diego asked "i
   want to be able to change the deskbar height for instance, where do i do
   that? is there a file?" - it was `local H = 36` in `/bin/deskbar.lua` -
   and then "both": a theme named `bar_h`, and Appearance offered 36, 44
   and 52, kept in `/home/.appearance`.

5u. **WITHDRAWN on 22 September - the Deskbar's colour, chosen by the
   person** (`testing.md` 18.137, then 18.141). Built as 0.10.107, and an
   hour later the looks (5y) decided colours as a whole: the bar's colour is
   its look's, and the choice is gone from Appearance and the window
   manager.
   Diego, on seeing Plex's stone bar where BeOS's was yellow: "is that a
   setting?", "a color in the theme?", and then "keep the deskbar user
   selectable color". Each theme names its bar (`bar`, `bar_text`, since
   0.10.105) and that is where it starts; Appearance offers the bar's colour
   the way it offers the desktop's, and the choice is kept in
   `/home/.appearance` over whatever the theme says, and survives a restart.
   The words on the bar follow the colour chosen, dark on a light bar and
   light on a dark one, so no choice leaves them unreadable.

5t. **WANTED on 22 September - why the boot stick stops answering.** On
   the ThinkPad with 0.10.105, two READ (10)s to the stick Kosmos booted
   from got no answer within a second, 21 seconds after boot, and the
   stick was reset; the recovery then left the bulk OUT pipe in a state Set
   TR Dequeue Pointer refused (fixed, `testing.md` 18.136), and later that
   session `/home/.appearance` could not be written. Why a stick that reads
   fine stops answering for a second is not known, and it is the kind of
   fault that loses a setting quietly. The next stick logs the endpoint's
   state if recovery fails again, and Appearance logs why a save failed.

5r. **WANTED on 21 September - a deadlock report that names the holder.**
   `arm-display-2` panicked once at boot with `spinlock: endpoint held by
   1, wanted by 2` and did not again in a rerun or thirty boots under the
   same load (`testing.md` 18.134). The report says who waited and not
   what the holder was doing, so a real deadlock and a paused host thread
   read the same. The waiting core could ask the holder for its PC and
   stack - an IPI on both boards - before it panics, and the bound could
   be measured on the counter rather than in spins, since ten million is
   ten milliseconds on one board and a second and a half on the other.
   **Again on 24 September**, in the 0.10.162 gate: `arm-display-4` at boot,
   `spinlock: endpoint held by 3, wanted by 2`; the image, kept, passed
   three boots alone. Two in three days, the same lock, both at boot under
   the gate's load and neither again alone.

5q. **AGREED on 21 September - a USB indicator in the bar.** Diego: "i
   also want a usb top bar indicator that upon clicking shows all things
   connected and detected on the usb ports". An icon in the Deskbar, beside
   the network's (5p), and a click that lists every device on every port:
   what it said it is - vendor and product, its name, its speed - and **what
   Kosmos does with it**: the mouse it reads, the stick it mounted as
   `/home`, the pad whose buttons are keys, the Ethernet adapter it named
   (5m), or the class of one nothing here reads.

   The driver already knows all of it and says it only to the console:
   `use_device` decides each device's kind, and since 5m-a a device that is
   none of them is named by its class rather than passed over. What is
   missing is a way to ask: the xHCI driver is a process, so the list comes
   from it through a small declared-struct query (`CLAUDE.md`, *a server
   receives exactly what it expects*), read by a desklet the way the
   battery is read - not by parsing the console. Plugging and unplugging
   changes it, which the driver already sees (`usb_hotplug`). **Drawn**,
   with 5p's since the two sit side by side, as `docs/indicators.html` on
   21 September - the ThinkPad's own devices as the driver named them, and
   four choices for Diego at the end. **His answers**: the devices inside
   the machine - the camera, the fingerprint reader, Bluetooth - are
   listed with the rest; and the icon counts every device, with the panel
   saying which Kosmos drives and which it does not - "no drivers
   available for example" - so the count and the list agree.
   **Built in 0.11.280** (`testing.md` 18.679), with This Machine
   (`docs/machine.md` M4): the plug and the count in the bar, and a click
   opens This Machine on the USB devices alone, each with what drives it or
   "Detected, no driver" and its class.

5p. **AGREED on 21 September - a network indicator in the bar.** Diego:
   "we need a topbar network indicator icon and status", "so we know the
   adapter is connected and the network is on". An icon in the Deskbar,
   beside the battery and the volume, whose states are the driver's own
   steps rather than a guess:

   - **no adapter** - nothing plugged in that the driver can drive, and
     the icon **greyed out** rather than gone (Diego's choice, below);
   - **an adapter, no link** - 5m-a names it today, and its MAC is known;
   - **a link**, and its speed - from the adapter's `NETWORK_CONNECTION`
     and `CONNECTION_SPEED_CHANGE` notifications, 5m-b;
   - **on the network** - an address, which needs the frames in `net.c`,
     5m-d, and an address to be given one.

   **There is an icon already, and it says nothing.** `deskbar.lua` draws
   `Prefs_Network.png` whenever the network stack answers
   `fs.net_info("/net")` - on QEMU always, on the ThinkPad never, since no
   card there is driven - and it has one state, present. So this is that
   icon given the four above, drawn differently for each, and a click
   that says them in words: the adapter's name, its MAC, the link's speed,
   the address. It is built with 5m-b, because before that the only true
   states are the first two. **Drawn** as `docs/indicators.html`, and
   Diego's choices the same evening: no adapter is a greyed-out icon, not
   a missing one; the link's speed is in the panel only, not in the bar. The Wi-Fi card would be a fifth kind of
   adapter behind the same icon, when there is a driver for one.

5o. **WANTED on 21 September - a render resolution for the solar system.**
   Diego, after 18.131: "the solar simulator works great in fullscreen but
   i do need a way to set the render resolution as it looks very
   pixelated in fullscreen". It draws at 960x540 and `stretch`es that to
   the screen, so on the ThinkPad every pixel is four. The rasterizer is C
   now and ran at 100 fps at maximum detail, so there is room to draw at
   the screen's own size; what is wanted is a choice - a scale beside the
   graphics level, carried across the relaunch that full screen does -
   rather than a fixed number swapped for a bigger one.

5n. **DONE on 21 September - a wallpaper that comes back** (`testing.md`
   18.133). Diego: "the appearance app does not rememver the wallpapers
   and other things upon restarting". The fonts were remembered; only the
   wallpaper was lost, because his plain-colour PNGs are palette images
   and the decoder refused them - and the window manager threw the reason
   away, so nothing said so. `png.c` reads colour type 3 with `tRNS`, and
   `wm` names the wallpaper it restored or why it could not.

5zj. **Mockup done 23 September, and the two things it wanted that the
   machine could not do are now built.** Diego, on seeing it: "the mockup is
   amazing!... i like the window chrome as well which is minimal but very
   practical. i like we play with shades of colors and shadows."

   **A window has a rounded corner and casts a shadow.** Both were
   impossible for one reason - the compositor blitted windows opaquely, so
   nothing showed through a corner and nothing could be drawn outside one -
   and both are one change: `round_cover` in the gfx kit, `blit_round` with
   a flag that inverts it, and `shadow`. The manager saves a window's four
   corner squares before it paints and puts them back afterwards, which
   rounds everything the window drew without any drawing call knowing.
   `theme.metrics.corner` and `.shadow` are points like every other metric,
   so a look may ask for square and hard-edged. `testing.md` 18.158.

   **The applications followed on 23 September** (0.10.145). Processes,
   Terminal, Editor, Photo and Log View each had a menu bar or a row of
   buttons; each now has the one header the page draws - what the window is
   doing on the left, and on the right the one or two things anybody does to
   it plus a `...` for the rest.

   - **Processes**: `21 processes . 28 threads (7 in the kernel) . 20 spaces
     . up 0:42`, then `End` and `...`. Its `View` menu had two items and
     both were `on_choose = function() end` - written with the menu bar and
     never connected. They sort now, and carry a mark saying which is on.
   - **Terminal** and **Log View**: the working directory, and *following .
     127 lines* or *held, 40 back*. Log View never said which of those it
     was in; the note inside the console says only that there is something
     new, and that is a different fact.
   - **Editor**: four buttons became the file's name, `Save` and a `...`
     holding Open, Save as and Run. The name is a control and opens another
     file, and the title bar carries it too.
   - **Photo**: a `File` menu of two items became a `...` of two items.

   **Music was left as it is, and deliberately.** `docs/music.html` is a
   design Diego approved on 14 September as the pilot of a *second* look -
   dark, flat, an orange accent - and the window is built to it. Changing it
   to this language would be answering a question he has already answered
   the other way. Which of the two the system ends up wearing is 5zk's
   descendant and his call, not a tidy-up.

   **`ui.menubar` now has no users**, and neither does the window manager's
   `strips` - the band it paints above a window that draws its own pixels.
   The kit's widget is dead code; `strips` still has one, the display
   harness's direct-window phase, which is a wm feature with a test rather
   than an application's. Removing either is its own piece of work and is
   not folded into a look (5zn).

5zp. **AGREED on 24 September - the screen at the mockups' sizes, the
   Appearance panel folded into Preferences, the eleven converted, then a
   stick.** Diego, on seeing the mockups beside the machine: "I prefer the
   mockups size", "So make the screen match the mockup sizes then", "Not
   the other way around", "The mockups look great in size and quality", "I
   want the screen to match it" - and, of 5zo: "Do both 2 and 3 then the
   stick. Make sure it's pixel perfect as the html mockups".

   **The finding that decides the numbers**: the machine's font sizes and a
   browser's do not mean the same thing. `stbtt_ScaleForPixelHeight(px)`
   fits the face's whole ascent-to-descent into `px`; CSS `font-size` fits
   the *em*. For IBM Plex that ratio is 1300/1000, so the machine's "Plex
   Sans 16" is a 12.3 px em in the browser's terms - and the mockups draw
   window text at 13.5, controls at 12.5, notes at 12, group labels at 12.5
   semibold and titles at 14 semibold. So the screen's text was *smaller*
   than the drawing, by about a tenth on the words a person reads most.

   Matched through the ratio: **text 18** (13.85; the mockup's 13.5), **ui
   16** unchanged (12.31; the mockup's 12.5 for controls and lists),
   **heading 16 semibold** (the mockup's 12.5/600 group labels), **title 18
   semibold** (14/600), and `ui.label` drawing in `text` rather than `ui` -
   because the mockups' window text and their controls are two sizes, and
   the kit had been drawing both in one.

   **What that costs on the ThinkPad**: its 14-inch panel is why the faces
   went to 16 on 22 September. Larger words everywhere help it too; where
   they are still small, the scale (125%) is the answer rather than a
   bigger base, because the mockups are in points and the scale is what
   turns points into a particular screen's pixels.

   Then: Preferences to `docs/preferences.html` in full (the theme as
   swatches, a wallpaper that can be chosen, the sliders it draws) with the
   Appearance panel retired; the eleven of 5zo drawn at the same scale in
   one page and built to it; and a stick for the M700.

   **0.10.148 - the sizes, Preferences at 1:1, Appearance folded in**
   (`testing.md` 18.162). Plex flat with the drawings' surfaces; the kit's
   switch, dropdown and a new sidebar measured off the drawing; line icons
   rendered from its vectors and tinted by a look; a `label` role in Plex
   Sans Medium.

   **What the drawing has that the machine does not do yet**, left out
   rather than drawn as rows that do nothing - the half-built feeling Diego
   named: *Text size* ("what a new window starts at"), *Show the Trash*, and
   the *Deskbar* group (its launchers, whether the clock and the processor
   meter show). Each needs the Deskbar or Tracker to read a setting and hear
   when it changes. And the sidebar's search and menu icons, and the page's
   close box: a window here has a title tab with its own.

   **Diego, 24 September: "The spacing of elements in the ui is key to a
   nice design. I see some labels in apps that have no margin or spacing
   and too close to other elements. Make sure all widgets are spaced and
   have the correct margin as the mockups."** The answer is structural: an
   application stops placing labels at pixels it picked. The header, the
   page's padding and the cards of rows become kit widgets that carry the
   drawing's spacing, every window is built from them, and a harness check
   measures every window's widgets for overlaps and margins so it cannot
   drift back.

   **`docs/apps.html`** is the drawing for every window with a header, at
   real scale: the eleven, and the five converted on 23 September against
   `desktop.html` - a thumbnail - whose headers move to the same 46 pixels.

5zq. **AGREED on 24 September - the title bar's buttons as coloured
   circles.** Diego, with a picture of the three traffic lights beside him:
   "Can we change our window title bar buttons to this style of the photo?
   Rounded and colored" - red, amber and green circles, each with a ring a
   shade darker, and a glyph on each (a cross, a bar, two corners) when the
   pointer is over them.

   **Where they stay is his earlier answer**: on the right, close
   outermost, "like windows does" (0.10.141). So the colour follows the
   job rather than the position in the picture - minimise amber, maximise
   green, close red. The picture's order, close first, is a one-line swap
   if he wants it. A maximise that cannot be used is grey, which is
   `ui.md` 16.8b's rule for a control that does not apply.

   **And the looks follow the buttons.** Diego, the same morning: "Now that
   we have the new colored window buttons we should have some new color
   themes as well that make those buttons look great on window bars
   because yellow window bars will make the yellow window button look
   lost", and "we might need the endeavor theme to be the default now as
   its colors match the current style better".

   - **Endeavour is the default (0.10.149).** It is `themes.order[1]`, and
     the window manager now wears the first look rather than naming Plex -
     one fact in one place, held to Preferences' row by
     `test_settings.lua`.
   - **WANTED: new looks designed around the coloured buttons**, drawn in a
     page as `docs/looks.html` drew the first four, before any are built.
     The constraint the buttons set is plain: a tab that is not red, amber
     or green, and light or dark enough that all three read on it - which
     Plex's, Plex Night's and Classic's yellows are not.

5zr. **AGREED on 24 September - a frame on every side, rounded all the way
   round, and the thumb back in the scrollbar's grey.** Two photographs of
   0.10.149 in progress, both zoomed into a corner.

   - **The frame.** Log View's console ran to the window's edge with a
     2-pixel line beside it, and at the bottom corner the arc cut through
     the page while the line ran square past it. Diego: "We need to add
     some extra chrome to the other borders of the apps as now it looks
     weird and make better rounded borders". So `BORDER` is 4 (it was 2;
     6 for an afternoon, until "the chrome arround the window is too
     thick, we should take a couple of pixels out"),
     in the title bar's colour down both sides and along the bottom, and
     the page is rounded *inside* it at its two bottom corners
     (`OUT.round_inside`), so the frame is one width all the way round the
     curve. The harness knows the frame as `FRAME`.
   - **And a corner shows what is behind it.** Diego, the same afternoon,
     of Photo: "There seems to be an issue with rounded corners in that
     app" - its own dark page outside its bottom-right curve. The
     compositor cut each window's whole rectangle out of what it painted
     behind, so under a rounded corner nothing was painted, and the corner
     was put back from stale pixels - Photo's own, from before `tile` moved
     it. The corner squares are handed back to be painted (`OUT.uncover`),
     and the display harness's `corners` phase moves a window onto itself
     and looks.
   - **The thumb.** The gallery's list, a pale blue thumb in a grey trough
     beside a blue selection: "the scroll bars look bad now with the
     colors", "We should go back to scrollbars and handle with the same
     color". The thumb had worn the tab's colour since 22 September (5y),
     at his asking; it is the controls' face again with a grip in the
     look's edge colours, in the kit and in the browser, and in a flat
     look a thin grey pill with no arrows (`docs/apps.html`'s list). The
     widgets phase now holds the opposite of what it held: no tab colour
     in the bar's strip at all.

6zm. **FOUND on 27 September, on the M700 - the IDE made larger changed its
   font.** Diego: "making the font larger in the ide changes the font
   instead of making it larger as it does in the terminal app, as it
   should". The editor measured in the face `ui.sized` gave it - a number,
   in the IDE's own process - and drew with it too, so the number crossed
   to the compositor, which has its own faces at those numbers and drew in
   whichever sat there. Terminal draws with "mono" and a size, which is
   what `ui.lua`'s own rule says must cross. **DONE the same night**
   (`testing.md` 18.239): `gc:text` turns any number `ui.sized` gave out
   back into its role and size before it becomes an op, so the rule is
   kept by the kit rather than by every caller.

6zl. **WANTED on 27 September - the Deskbar's indicators drawn with the
   line icons, drawn first.** Diego, with the Mac's menu bar beside him:
   "now that we have status icons from our new icon library, can we mockup
   on how it would look with these status icons instead of the icons we
   have now for network, volume, wifi, etc?". A page: the Deskbar's right
   end as it is, and the same indicators - network, Wi-Fi, volume, battery,
   the processor meter, the clock - in the line icons the image carries
   (`assets/icons/line`), in the Deskbar's own look, for Diego to compare
   before anything changes. **DRAWN** as `docs/statusicons.html`, and
   **AGREED the same evening - "1 yes, 2 yes, 3 yes, 4 yes, 5 yes"**:
   1. Lucide's line glyphs at 19 pixels, in the bar's text colour;
   2. the battery keeps its percentage, and the bolt replaces "charging";
   3. network: the Ethernet port for a wired card, Wi-Fi's arcs once there
      is Wi-Fi, and the crossed arcs when there is no network - where the
      picture used to be left out;
   4. muted sound, the speaker crossed, which could not be shown before;
   5. the Kosmos button keeps its colour picture - the system's mark.
   The glyphs are the vendored Lucide SVGs, added to what
   `tools/lineicons.py` renders. **DONE the same night** (`testing.md`
   18.238) - and the check for 3 found that the Deskbar had never looked
   for a card, only for a network stack, so every PC drew the network
   picture whether it had a card or not.

6zk. **FOUND on 27 September - the shadow a window casts is thin beside
   the drawings'.** Diego: "the drop shadow in the mockups look amazing, but
   the real drop shadow looks much worse". The drawings cast two: a large
   soft one - 40 pixels of blur, 18 below, at 28 per cent - and a tight one
   - 6 of blur, 2 below, at 20 - each fading as a blur does, quickly near
   the window and then a long tail. `shadow.c` casts one, 14 pixels, fading
   in a straight line, a third of that below. **To do**: the drawings'
   two, as the sum of two blurred-rectangle falloffs - a blurred
   rectangle's edge is a one-dimensional curve, made once per call into
   the table `shadow.c` already keeps - and both layers' sizes and
   strengths in the look (`theme.metrics`), so a look can be flatter.
   **What it costs, measured before it lands**: a shadow reaching about 60
   pixels darkens four times the band of one reaching 14 on every frame of
   a drag, which is what made the shadow slow on 24 September; `frames`
   and `tools/test_shadow.c` say whether it is affordable.

6zj. **WANTED on 27 September - windows that open straight onto their
   content: the header is the title bar.** Diego, with the right-click
   mockup beside him: "i love the fact that the mockups dont have an actual
   window chrome above the app contents, it just opens directly with the
   content and the dragging occurs directly from the app itself", "that is
   how macos currently does it as well. how hard is to do it? it looks much
   cleaner". Four parts: (1) the window manager draws a window with no
   title bar - its corners, shadow and resizing edges only - and takes one
   new request, "begin moving me", after which it follows the pointer as it
   does for a title bar; (2) the kit's header (`ui.header`) draws the three
   window buttons and turns a press on its empty band into that request, a
   double click into maximise; (3) it is a property of the look - the Plex
   looks content-first, the BeOS look keeping its tab, which is what BeOS
   is - and a window without a header (Terminal, a game, the Cube) keeps a
   title bar in every look; (4) the display harness learns to move and close
   such a window. **Drawn first**, since it changes every window: where the
   three buttons go - at the left as on the Mac, or at the right where
   Kosmos has them - on Tracker, Preferences and the IDE. **Order**: after
   6za's step (a). **DRAWN on 27 September** as `docs/nochrome.html`, the
   buttons at the right as Diego asked ("buttons on the right to see how
   they would look"), with five questions under it. Diego: "I love the new
   look without title bar so that the header is the title bar". **Three
   steps**, each a stick: one window end to end (the window manager's
   tabless window and "begin moving me", the kit's header drawing the
   three and handing it a press on its empty band), Tracker first; every
   application with a header, grey buttons behind, a double click to
   maximise, the look's switch; and the display harness, which grabs,
   drags and closes windows by their tabs in dozens of places.
   **And a window moved from anywhere in it: Super + Ctrl + a press and a
   drag** - Diego, the same evening: "Can we make a shortcut ... while
   pressing a key combination and that activates full window drag? Like
   super+ctrl+click and drag". The window manager sees the keys held and
   the press before any application, so it keeps that press and moves the
   window whatever is under the pointer - every window, a game's included.
   Independent of the rest, and small; the care is that the Super held for
   it must not open the Kosmos menu when it is let go. (Closing from the
   keyboard is there already: Super + Q, and Super + H to minimise.)
   **DONE the same night** (`testing.md` 18.241). Diego answered the five
   questions "Let's go" and "It's good": all five as drawn, and this
   before the rest of 6zj.
   **Step 1 DONE on 28 September** (`testing.md` 18.242): Tracker, end to
   end. A look says `title_bars = no` (Plex and Plex Night); a window says
   its header can be the title bar (`ui.window{ header = true }`) and marks
   which (`ui.header{ title_bar = true }`); the window manager then draws
   no tab or border, keeps the corners and the shadow, and draws the three
   itself at the place the header leaves - grey behind, the front shadow
   deeper - so the kit never paints them and focus shows at once. A press
   on a band that `moves_window` - the header's, Tracker's sidebar head -
   is handed back to the window manager as a drag (`move_begin`), and a
   double click maximises (`maximise`). **Step 2 DONE the same night**
   (`testing.md` 18.243): every window with a kit header - Cores, Drives,
   the Editor, the widget gallery, the launcher editor, Mixer, the IDE,
   Photo, Log View, Reader, Network, Processes, Scheduler, Monitor, the
   Terminal, the Web server and Video's window with no film - and
   Preferences, whose page header became the kit's so it could hold the
   three, and whose sidebar head moves it as Tracker's does. Windows with
   no header of the kit's keep their bar: the Calculator, the Clock,
   About, Music, and every window that draws its own pixels. **Step 3**
   is the harness phases that press tabs, which run in the dark look and
   are untouched until one opens a window in Plex - so it is a question of
   whether the harness should run in Plex, since it is the look Diego uses.

6zz. **ASKED on 30 September - the browser, tested and benchmarked on a page
   of our own, and wearing the new look.** Diego, with the browser open in
   `make qemu`: "make sure your gate tessts now include browser tests so we
   make sure the browser can navigate to urls and browse dociuments", "put a
   sample doc in /www so you can try", "lets put a html there that tests the
   html capabilities", "images, labels, titles, tables,etc", "that will be
   our page benchmark tool for the browser" - and "the brower has the old
   window chrome and old ui". Agreed, in this order, after `fetch` speaks
   HTTPS:
   a. **BUILT 30 September (`testing.md` 18.295). The page**:
      `assets/www/`, a page of every kind of thing a document has - titles,
      headings, text and its styles, lists, a table, images, labels and a
      form, quotes, code, CSS - each part saying what it should look like,
      so a person reads it as a checklist. `make www` puts it in `/Home/www`
      on the QEMU disk, and the harness serves it. **The benchmark**: the
      browser already times a page - fetch, parse, layout, paint - and this
      is the page those numbers are for. What it shows the renderer cannot
      do yet: the body's background (the box model, below), and the form's
      fields.
   b. **BUILT 30 September (`testing.md` 18.295). The browser in the gate**
      (`arm-browser`, `x86-browser`), on that page: an address typed into
      the bar after Control-L, `http://` and all, a link followed, Back, the
      images drawn. It found Control-L appending rather than replacing, and
      on x86 a page asked for before the machine had its address refused -
      which the network stack now holds until the lease, for every program
      rather than for the browser.
   c. **BUILT 30 September (`testing.md` 18.296). HTTPS in the browser**,
      through the TLS Kit, held by the same suite: Secure for a certificate
      that checks out, Refused on a page saying why with **Go back** and
      **Open anyway** for that window only, and Not secure while it is
      open. The request is `user/lib/http.lua`'s, shared with `fetch`; a
      person's own authorities go in `/Home/Preferences/Authorities` (Diego,
      30 September: "personal cerrtificate location is ok"). It found the network stack never
      giving a connection's slot back - sixteen a boot, then "too many at
      once" - which is fixed.
   d. **The new chrome** - the kit's header, the title bar the look
      decides - drawn as `docs/browser.html` first, for Diego to look at
      before any code (5zn has it among the windows still to move). And
      what he added the same afternoon: "it needs favorites, history, some
      settings, tabs", and "we sghould find a way to be resizable as needed
      asa browser usually are rezued all the time" - **drawn, and agreed**
      ("great! it looks amazing"): a bad certificate refused with an **Open
      anyway** for that tab; favorites as files in `/Home/Favorites`; tabs;
      the page's costs always in the status line; searching from the field,
      DuckDuckGo by default and Google in Settings. **And fast** - "the
      browser needs to be fast!! we might need to do it mostly in C wiuth
      just LUA as the orqhestrator?": the parser, styles, layout and
      painting are C already; the test page and the profiler decide what
      else moves, measured on the M700 and not on QEMU.

      **In steps, from 1 October** - each built, tested and gated before
      the next, on the window that resizes (e): **d1** the header in the
      kit's widgets - back, forward, reload or stop, the address field
      saying how the page came before anything else, the sidebar and the
      menu - and the status line as the page benchmark, the link under the
      pointer on its left and the page's costs on its right, opening the
      breakdown when clicked; **d2** tabs as the title bar, each with its
      own history, a new one opening on favorites and what was open lately,
      and their keys; **d3** favorites as files in `/Home/Favorites` - the
      star, the bar, the sidebar; **d4** history in
      `/Home/Preferences/browser`, by day, searched as typed, thirty days;
      **d5** Settings - the home page, the search engine, text size, how
      long history is kept, the authorities, emptying the cache; **d6**
      searching from the address field, DuckDuckGo unless Settings says
      Google.

      **d1 BUILT 1 October** (`testing.md` 18.320): the header in the
      kit's widgets - back, forward, reload, the field saying how the page
      came before its address, the sidebar (waiting for d3 and d4) and the
      menu (Home, Reload, Empty the cache) - painted by `ui.paint_view`
      and pressed through the kit; the status line the page benchmark, the
      link under the pointer on its left and the costs on its right, a
      click opening the breakdown; and the line along the header's rule
      while a page arrives. Reload is not yet Stop while loading - a load
      is one call that does not let go until it is done, so there is
      nothing to stop yet.

      **d2 BUILT 1 October** (`testing.md` 18.321): tabs as the title bar,
      in the kit's views painted into the window's pixels - each a page
      with its own back and forward, what it shows kept in its table when
      another is shown and its band painted again on return (laid out
      again only if the window changed size meanwhile); a favicon until
      there are favicons, the host's letter on a colour the host chooses;
      a new tab beside the shown one, on a page of what was open lately
      with the address field waiting; and in a look with no title bars the
      window manager's three at the strip's right end and its empty band
      moving the window. **The keys**: Super T and W, Super Shift ] and [
      for the next and the one before, Super 1 to 9, and Super L, R, [ and
      ] as the drawing has them - which needed the kit's decoder to stop
      dropping a Super key the window manager hands on (`keys.SUPER`).
      **One departure from the drawing**: Super Tab is the window
      manager's, round the windows, so the tabs go round on Super Shift ]
      and [, as Safari's and Chrome's do on a Mac. Lately is this window's
      until history is on the disk (d4), and favorites join the new tab's
      page with d3. Not yet: a tab dragged to another place, a middle click
      closing one, and a spinner while a page arrives (a load does not let
      go until it is done). Past about thirty tabs in a 900-wide window
      they are favicons and then cut off at the right; nothing limits how
      many.

      **d3 BUILT 1 October** (`testing.md` 18.322): favorites as files in
      `/Home/Favorites`, NetPositive's way - an empty file named by the
      page's title whose attributes are `type = "favorite"`, `address` and
      `order` (`user/lib/favorites.lua`), so Tracker shows, renames, moves
      and deletes them, draws them as web pages, and opens one in the
      browser (`-- kosmos: opens favorite`). In the order they were
      starred, as Places are in the order they were pinned; one put there
      by hand comes first. The star in the field, gold on a favorite, or
      Super D; the bar under the header while there are any, a folder a
      menu and what does not fit behind the dots; the sidebar, by its
      button or Super Y, the favorites as a tree beside the page - and its
      History half what this window opened lately, until d4 puts history on
      the disk; and a new tab's page with the favorites as tiles. Read
      again every three seconds, since nothing tells a window that Tracker
      changed a folder. **And a fix it needed**: Tracker opened a file
      without its attributes, so a file's type decided its Kind column and
      Open with and never what opening it did. **Dragged on the bar, and
      onto it from the field's star: BUILT 1 October** (`testing.md`
      18.334). Not yet: a folder made from the browser; the favorites
      searched.

      **d4 BUILT 1 October** (`testing.md` 18.323): history on the disk,
      in `/Home/Preferences/browser` as agreed - a folder there, the
      browser's own, with a file a day in `history/` named by its date
      (`user/lib/history.lua`). Every other settings file is one table at
      `/Home/Preferences/<application>`; thirty days of history in one
      table would be written whole on every page shown, so a day is a file,
      a list of pages newest first, each once - and letting a day go is
      deleting it. Settings (d5) goes beside it, `browser/settings`. Every
      page shown in any tab is recorded but a new tab's and a refused one;
      the sidebar's History half lists it by day - Today, Yesterday, the
      date - and searches titles and addresses as they are typed; a new
      tab's Lately is the newest pages of it, each once; thirty days are
      kept, the older let go as the window opens.

      **d5 BUILT 1 October** (`testing.md` 18.324): Settings, a page of the
      browser's own in a tab - `about:settings`, by the menu or Super , -
      in Preferences' cards (`ui.cards`), two columns as drawn: the home
      page, when the browser opens (the home page, or the tabs it had,
      kept as they change and only the shown one loaded), the favorites
      bar, text size (libcss's default size, for pages opened after),
      loading images, the costs in the status line, which engine searches
      (for d6), how long history is kept and clearing it, the authorities -
      Mozilla's, named in a page of their own, and those added in
      `/Home/Preferences/Authorities`, opened in Tracker - and the cache,
      emptied. Written to `/Home/Preferences/browser/settings` as each is
      changed (`user/lib/browserprefs.lua`). **Found on the way**: the
      browser's menus opened in the window's coordinates where `open_menu`
      takes the screen's, so the menu and the breakdown opened displaced by
      the window's place since d1 - nothing had pressed one. **Not yet**:
      Downloads, until there are downloads; a certificate added from
      Settings rather than dropped in the folder by Tracker.

      **Zoom, like Chrome's** - Diego, 1 October, with Chrome's menu
      beside it: "we need a way to zoom the page likke chrome does to
      increase or decrease sizes of all fonts, etc", "just put 4 options":
      **100% normal, 125% larger, 150% even larger, 200% largest**. All of
      the page - text, pictures, boxes, margins - not only the text a page
      leaves to the browser, which is what d5's Text size does; so Zoom
      takes Text size's place in Settings, as the size pages open at, and
      the menu has it too, with Super = and Super - stepping through the
      four and Super 0 back to 100%.

      **Meta refresh** - Diego, 1 October: "duckduckgo.com is not loading
      at all". DuckDuckGo's front page is a script; for a browser that runs
      none, its `<noscript>` hides the body and says `<meta
      http-equiv="refresh" content="0; url=https://html.duckduckgo.com/html">`
      - its own page without scripts - and this browser never followed a
      refresh, so it showed the hidden body: nothing. A refresh is followed
      as a redirect is, after the seconds it gives.

      **What the browser says it is, chosen in Settings** - Diego, 1
      October: "we need a way to change the user agent in the settings as
      we might need to tweak it as we go", "different sites might behave
      differently by user agent received", "we have a very basic browser so
      we need to announce that to the server", "dont send complex sites,
      send simple ones", "so we might use a user agent that mimics that of
      simple browsers like smart tvs, game consoles, etc which are basic
      most fo the time. then as we grow our browser we can keep changing
      the user agent". A row in Settings: a few that ask for simple pages -
      measured against real sites before one is offered, not guessed - this
      browser's own true one, and words of one's own; and the default the
      one that brings the simplest pages that are still whole.

      **The kit's field counted cells** - Diego, 1 October: "the cursor is
      off by some characters". Every `ui.field` in every application put
      its caret, its room, its selection and a click by the bitmap font's
      8-pixel cell while drawing in the look's proportional face; fixed with
      d5, measured in the face it draws in.

      **A field's text selected as the editor's is - AGREED on 9 November**
      (Diego: "why i cant select text with the mouse in text areas and text
      fields in kosmos?", then "Yes"): `ui.field` had select-all only, by a
      decision written in `ui.lua`. Now dragging selects a range, a double
      click a word, Shift with the arrows, Home and End extends, Control
      with them a word at a time; typing, Backspace, Delete, cut and paste
      act on the range. The field lends its line to `textbuf`, the editor's
      own, rather than keeping a second copy of the caret's rules - and the
      editor gains the double click too.

      **Zoom, meta refresh and the user agent BUILT 1 October**
      (`testing.md` 18.325). Zoom is how many of the screen's pixels a CSS
      pixel is (`device_dpi`), so every length a page gives grows with it,
      and the words, measured and drawn on the font ladder, which gained 80
      and 96 pixels; a page zoomed while open is laid out again as tall as
      one opened at that zoom, its text measured afresh. In the menu, in
      Settings in Text size's place, and Super =, Super - and Super 0. A
      refresh is followed at once as a redirect is, five in a row at most,
      or after its seconds while the page is still shown - DuckDuckGo's
      front page arrives. And Settings says what the browser tells sites
      it is: a plain browser, as Lynx, by default, the engine as it is, a
      3DS, or words of its own - measured first: Lynx is the one sites
      send simpler pages, a TV's was refused by Google, and Google sends
      results to none of them now that it wants scripts.

      **d6 BUILT 1 October** (`testing.md` 18.326), and with it the new
      design's six steps: what is typed in the address field goes where
      it looks like it should (`browserprefs.destination`) - a scheme this
      browser speaks, a path, `localhost`, four numbers, a host with a dot
      and a name of letters, a port and a path allowed - and anything else
      is searched for at the engine Settings chose: DuckDuckGo's page
      without scripts, `html.duckduckgo.com/html/?q=`, which answers this
      browser whatever it says it is, or Google's, which answers none
      without scripts now. The field says "Search, or type an address".
      **And a bug the check found**: the field took the page's address
      when a frame next found it focused, and keys typed while a page
      arrived came after Control-L as one batch - written over, or put on
      the end of the old address. It takes the address the moment it is
      given the keys now.

      **A follow-up, noticed building d2 to d5, DONE 1 October**
      (`testing.md` 18.328): the page a tab shows was twenty-five locals of
      `browser.lua` that `stow` and `unstow` copied in and out, near Lua's
      two hundred a chunk; they are fields of the tab now, `current.here`
      and the rest, so showing a tab is making it `current` - 164 slots
      from 194.
   e. **Windows that draw their own pixels, resizable** - the browser's,
      Cafesa3D's, Camera's, Video's: the window manager refuses today
      ("its surface is shared and has a size"). On letting go of the grip
      it tells the program its new size, the program makes a surface that
      size and hands it over, and the window manager shows the new one. The
      kit's widgets already paint into such a surface (`ui.paint_view`, as
      Cafesa3D's do), so the browser keeps its own page and wears the new
      components.

      **And it comes first.** Diego, 30 September, again: "make sure our
      browser new design is resizable". So the new chrome (d) is built on
      a window that already resizes, rather than resizing being fitted to
      it afterwards: e lands, then d. NetSurf's layout (j) makes the
      browser's half small - a new width is `layout_document` again at
      that width, which is what a reflow is - and the chrome's widgets
      are laid out by the kit, so they follow without code of their own.

      **BUILT 1 October** (`testing.md` 18.319). A window that draws its
      own pixels and says `resizable` gets a grip; the window manager
      resizes the frame, shows the old picture stretched into it, and tells
      the application its new size; the kit makes a region of two surfaces
      that size and hands it over (`surface`, a new message), and the
      window manager keeps it aside until the first frame in it is
      committed, then lets the old one go - never a blank window between.
      The kit now keeps its region's capability, and lets it go when the
      window closes: before, a direct window's region was the process's
      until the process ended. The browser opts in: its geometry follows
      the new size, the toolbar lays out along it, and the page is laid out
      again at the new width. **Still to come**: Cafesa3D, Camera and Video
      opting in - each lays out for its size already, as Cafesa3D's full
      screen does by opening a second window - and the grip's outline
      drawn as `docs/browser.html` draws it.
   f. **First, the kernel's share window** (`testing.md` 18.297): a
      region's pages are held by capabilities and not by mappings, so a
      program that drops its last capability keeps a mapping onto pages the
      kernel will hand to somebody else - a hole in what a capability
      means, found when the stack was doing it by mistake. And the window's
      addresses come back only when the newest mapping is returned, so a
      server that lets rings go out of order runs out of window however
      little memory it uses - about 116,000 connections a boot. **One fix
      for both**: the kernel keeps a record of each process's share
      mappings - where, how big, which region - in a pool that grows as the
      others do. A mapping then holds its region, unmapping lets it go and
      leaves a hole the next mapping can use, and an exit gives back every
      one of them.

      **BUILT 30 September** (`00d8d3e`, `testing.md` 18.298).

      **Then no fixed limits in the network stack** - **BUILT the same day**
      (`testing.md` 18.300): its tables grow, handles are 64 bits, and `poll`
      takes a set in a region the caller sends. Diego, 30 September, told
      the sixteen: "why is 16 tcp connections a limit?", "we shouldnt have
      limits". The connection table is an array sized when `net.c` is
      compiled, and `NET_OP_POLL` names connections as bits of one word;
      the pings in flight (8), names asked at once (4) and programs polling
      at once (4) are the same shape. So: each table grows by a slab when
      it is full and never shrinks, as the kernel's pools have since 19
      September, with the ceiling derived from the machine's memory - a
      connection costs its 36 KB ring - and `poll` takes a list of handles
      rather than a mask. **And then the class** - not yet built - since the rule
      reached the kernel's pools and not the servers' tables: `ramfs`'s
      128 files of at most 16 KB and 16 watchers - `/Temporary` - the audio
      server's 8 streams, and the USB driver's 8 devices, 2 cameras and 8
      opens - and the Compression Kit's `inflate`, which refuses to inflate
      past 1 MB because "a process has a 2 MB heap by design", a heap the
      browser has long since outgrown (found 30 September, writing
      `gunzip`, which takes its ceiling from the caller). What stays is what is a fact rather than a budget: HID's six
      keys a report, xHCI's 255 ports, a card's own ring, a cache that
      evicts (ARP's).
   g. **The HTTP Kit, in C: Lua orchestrating, C doing the hard work.**
      Diego, 30 September: "are we doing all in c in this? as this needs to
      be fast", "lua just orchestrating", "c doing the hard work", "crypto,
      compression, ssl, byte loops, encoding, image porocessing, etc". The
      arithmetic is C already - BearSSL, the parser, layout, painting,
      PNG and JPEG - but the *bytes* cross Lua between the stages: a Lua
      string per ring read, another out of the TLS Kit, a table of pieces
      joined and the body copied out by a pattern, four or five copies of
      every page and all of them garbage. So a kit that reads the
      connection's ring itself, feeds BearSSL from it in the same C, keeps
      the reply in one buffer, parses the head there - status, redirects,
      `Content-Length`, chunked - inflates `gzip` through the Compression
      Kit, and hands the body to the parser and the decoders without it
      ever becoming a Lua string. `http.lua` stays as the face, deciding
      what to fetch and what a redirect or a refusal means. Measured on the
      test page's own status line, before and after. **The profile came
      first, on 30 September, and moved the order** (`testing.md` 18.301):
      the Dam article from 8.2 s to 2.0 by a `time()` that no longer asks
      the kernel for everything, libdom's unheard events not made, and the
      NetSurf libraries built with `NDEBUG` - none of which was the byte
      path. Diego, the same afternoon: "make the browser fast please, a
      slow browser is unusable" - so the browser's speed is ahead of the
      rest of f's class. **Then gnu.org, from 10 s to 3** (`testing.md`
      18.302): pictures fetched side by side (`http.get_many`), names
      remembered, a connect answered at once, and every record read after
      a TLS close - it had been shown cut short. **Then TLS sessions taken
      back** (`testing.md` 18.303): 2.6 s, the key exchange skipped for a
      host already met, and never for one opened anyway. **Then the paper**
      (j, BUILT, `testing.md` 18.304), and **connections kept per host**
      (`testing.md` 18.305): HTTP/1.1, a reply ending where its head says -
      `Content-Length` or its last chunk - and the connection kept half a
      minute for the next request to the same place; gnu.org from 2.7-3.9 s
      to 0.9-1.5 live. The Dam article did not move - 2.1 s, of which the
      fetch is 1.0 for its 1.4 MB, parse 0.3 and layout 0.66 - so **gzip**
      (`testing.md` 18.306): asked for, and inflated in C by the
      Compression Kit's `gunzip` with miniz's `tinfl`; the article 1.3-1.4 s,
      its fetch 340 ms. **Layout is now the largest part** of a big page -
      687 ms of it, in C already - and the profile says what it is: the CSS
      cascade and what it asks of the tree, about 36% of the browser's time,
      and the allocator, 23%. **The allocator** (`testing.md` 18.307): a bit
      for each bin, so `malloc` stops walking empty ones - 16% after,
      `alloc_table` -17.8%. **The cascade** (`testing.md` 18.309):
      `web_select.c` answered libcss by making strings - a name lowered and
      interned for every question, an attribute split into an array that
      leaked - and now answers from what the tree holds, as NetSurf's own
      handler does; libdom patched to split classes on any white space. The
      Dam article 1.6 s from this Mac, from 2.1. Next: libcss itself, the
      parser, and the rest of the byte path. **Then what libcss and the
      parser stand on** (1 October, `testing.md` 18.329): the layout timed
      as the cascade and the tree apart from placing them, a profile with
      no function of the cascade above 2%, and `memcmp`, `memcpy` and
      `memset` 9% of the browser in loops over single bytes - a word at a
      time now, in every process: the Dam article's layout 12% fewer
      instructions, the cascade 14%, parse 5%. The kernel's clearing of a
      process's new pages (`grow`, 3-4%) is left: on real cores it is bound
      by memory bandwidth, and what `DC ZVA` would win is TCG's. Next, l.
      **What real pages
      showed on 30 September**, the first ones Diego asked for: DuckDuckGo's
      front page, 225 KB, took **50 seconds** to arrive - about 4.5 KB a
      second, and not the handshake, since Wikipedia's first answer came
      in 257 ms with one - so the bulk transfer is the first thing to
      measure: TLS under TCG, the Lua byte path, or a window that does not
      reopen once the ring is drained. And gnu.org's "paint 8089 ms" is its
      eleven pictures fetched one after another, each over a TLS connection
      of its own, and counted as painting: one connection kept per host,
      pictures fetched side by side, and their time given a number of its
      own. DuckDuckGo's front page itself is a JavaScript application that
      draws nothing without it, and its HTML search answers a client it
      does not recognise with 202 - both for the search work in d.
   h. **SIMD in the browser's pixels** - Diego, the same afternoon: "make
      sure we use vector simd on the browser when useful", "to make it
      faster". `web_paint.c`'s fills and text, the pictures' scaling, and the
      blit a scroll is: profiled first, so the vector unit goes where the
      time is, in GCC's vector types as `gfx.c` and `pack.c` are written,
      each held to its scalar self by a host test.

      **Asked again on 30 September** - "where are you using simd
      instructions for quick vector operation" - and answered from the
      objects rather than from memory, counting NEON instructions in each:
      in lanes are the windows' blend (`gfx.c`), `pack.c`, `yuv.c`, PNG's
      unfiltering, Cafesa3D's tracer and, on x86, BearSSL's ChaCha20. **Not
      in lanes, and where the browser spends its time**: text
      (`gfx_draw_text`), fills, and pictures scaled and laid over the page
      (`stretch_into`) - NetSurf draws through all three - and outside the
      browser stb_image's JPEG on ARM (its NEON path is a switch nobody
      set), AES on both processors, and inflate, which is serial by nature.
      **The first browser loop in lanes is SVG's** (j5, `web_raster.c`),
      and it taught two things worth keeping for the rest: the lanes were
      no faster until the running sum went four at a time too, since each
      pixel's waited on the one before; and then no faster until three
      divides became one reciprocal, a lane's divide costing what a scalar
      one does. 2.7x natively and 1.8x through Rosetta once both were done.
      And clang turns a scalar reference into lanes by itself, so a host
      test that times the two builds with its vectorisers off.

      **Measured, and the first two BUILT 1 October** (`testing.md`
      18.316). A band's paint by kind, under QEMU: on the test page fills
      4.1 ms of 7.4 and text 1.5; on Wikipedia's front page fills 4.1, text
      3.4 and pictures 4.6 of 16.9 - and NetSurf walking its boxes most of
      the rest. And the status line's "paint" was mostly not painting: it
      held the band's pictures fetched, decoded and laid out around, and on
      Wikipedia that was nearly all of it - it is two numbers now. **Fills
      and glyphs are four pixels at a time** (`rows.c`), every fill in
      `gfx.c` and every glyph through them: the test page's paint 7.4 ms to
      3.4, Wikipedia's 16.9 to 12.7, natively 3.6x and 3.0x.

      **And the class it found**: the lanes were first three times
      *slower* under QEMU, because `-ffreestanding` lets GCC assume nothing
      of `memcpy`, and every sixteen bytes a lane loaded or stored was a
      call into the libc - in the compositor's blend and VNC's packing as
      well, on ARM and x86, since they were written. `__builtin_memcpy` is
      the instruction; the gate's `lanes` suite holds the objects to it.

      **Pictures BUILT the same day** (`testing.md` 18.317), and the
      measurement chose something better than lanes: Wikipedia's 4.6 ms was
      three pictures *scaled*, again on every paint - its logo is 100 pixels
      shown at 50. Each is scaled to its box once when it comes, and again
      only when its box changes, from the picture as decoded; painting draws
      it at its own size, which is the compositor's row blend, four pixels
      at a time. Wikipedia's band 12.6 ms to 8.5.

      **And there h stops, by the same measurement.** A band's whole paint
      is now 3 to 9 ms under QEMU - about a millisecond on real cores - and
      the scroll's copy, `blit` a row through `memcpy`, is 2.7 ms a frame
      under QEMU against a 16 ms frame. Vector copies in `string.c`, which
      the kernel shares and may not, would have to meet the alignment ARM
      asks of a framebuffer, for a gain no one would see. Recorded rather
      than built: **the libc's `memmove` is a byte at a time** and its
      `memcpy` eight, and the day a profile names them, `KOSMOS_USER` is
      where userland's would differ from the kernel's. A page's time is now
      fetching it and its pictures - which is k.
   i. **BUILT 30 September (`testing.md` 18.299). A progress bar while a
      page loads, in the status panel** - Diego,
      30 September, watching Wikipedia's Dam article sit on "waiting for
      en.wikipedia.org ..." for minutes: "the browser needs a progress bar
      for loading pages", "somehwre in the status panel". A bar that fills
      as the bytes arrive, against the `Content-Length` the server gave,
      with the host, the kilobytes and the percentage beside it; without a
      length, the kilobytes so far. `docs/browser.html` drew it as a line
      under the header and the percentage in the status text; the status
      panel is where he wants it. **Next after the kernel's step of f**,
      being small and wanted now; it moves into the HTTP Kit with g.
   j. **Pages of 1 to 10 MB, loaded and drawn.** Diego, 30 September, with
      Wikipedia's Dam article next to Chrome's rendering of it: "this is a
      good test for the browser as it is a big page with lots of content
      but its what a browser needs to be capable of rendering", "1 to 10mb
      pages are normal", "we should be able to handle that". The article is
      1.4 MB of HTML with 70 pictures and its styles in separate files; it
      took over fifteen minutes to arrive, and the parser refused it. Four
      things stood in the way, each its own step: **the transfer** - BUILT
      30 September (`testing.md` 18.299): the stack said its window again
      once a ring was emptied, and the article came in 0.6 s from the Mac
      and two from Wikipedia, where it had taken five minutes and more;
      **the parser** - it says why it refuses and starts again when a page
      names its encoding part way (BUILT, the same day), and is still fed
      the whole page as one Lua string, where it should be fed as the bytes
      arrive, from the HTTP Kit's buffer - it is now the slow step, 5.5 s of
      the article's nine under TCG; **the paper** - BUILT 30 September
      (`testing.md` 18.304): a page was painted once into a surface as tall
      as itself, capped at 16 MB of pixels, about eight screens, so a long
      page was cut off; it is now laid out whole and painted a band of three
      screens at a time where it is read, 4 ms a band, its pictures fetched
      when their band is first painted and kept decoded at their box's size -
      the Dam article drawn to its last line, and a page of 48,000 pixels to
      its last picture in the gate. Pictures below the first band still stall
      the scroll that reaches them while they come; fetching them while the
      page is read goes with the parser fed as bytes arrive, both needing the
      network in the event loop; and **the standing test** - the Dam article as
      served, kept beside the test page in `assets/www/` (BUILT: shown whole
      in a minute, in the gate), and a page of about 10 MB, both measured by
      the status line's costs. And **the right
      format**, which the article in Chrome shows and ours cannot yet:
      external stylesheets fetched, and a layout engine with the box model,
      floats, tables and flex. **AGREED on 30 September: NetSurf's own
      layout, vendored** - Diego, shown the article as it is (twelve screens
      of menus and languages before it, pictures stacked, no infobox), chose
      it over growing `web_paint.c`: "Vendor NetSurf's layout". Its parser,
      DOM and CSS are ours already, and its layout is built on exactly
      those. NetSurf 3.11 (`build/downloads/netsurf-3.11-src.tar.gz`, 4.3
      MB, SHA-256 c28a626a...201cb2, no checksum published; released with
      the libcss 0.9.2 and libdom 0.4.2 in the tree). Its layout proper -
      box tree, layout, tables, flex, drawing the boxes - is about 16,500
      lines, standing on its `html_content`, its CSS selection and hints,
      and a few of its utilities; what Kosmos provides is the two tables a
      NetSurf platform provides, **measuring text** and **plotting**, on
      `gfx`, and the stand-ins for what the layout touches and a browser
      without scripts or form editing does not need yet (scrollbars, text
      areas, selection). GPLv2, so the image carrying the browser is a
      GPLv2 work as a whole - bookkeeping, in `LICENSE`, as Doom's is. In
      steps, each with its test:
      - j1. **BUILT 30 September (`testing.md` 18.310). Vendored and
        building**: the files byte for byte in
        `runtime/upstream/netsurf/netsurf/`, what they stand on, and the
        stand-ins in `web_netsurf.c` - compiled into the web kit, nothing
        drawn by it yet; its URL parser running, through `web.join`.
      - j2. **BUILT 30 September (`testing.md` 18.311). Text and plotting
        on `gfx`**: widths, splitting a line, drawing text, rectangles,
        lines, polygons, discs and clips; pictures with j4.
      - j3. **BUILT the same evening (18.311). A document through it**: the
        parsed page into a box tree, laid out at the window's width, drawn
        into a band - the test page better than `web_paint.c` draws it
        (its box's border and ground, its table's borders, its form). The
        browser changes over with j4, when pictures come through it too,
        and `web_paint.c`'s layout is retired then.
      - j4. **BUILT 30 September (`testing.md` 18.312). External
        stylesheets and pictures, and the browser changed over**:
        `<link rel="stylesheet">` fetched side by side and given to the
        cascade in order; pictures as the objects the layout sizes, fetched
        a band at a time. The Dam article live in 1.6 s, laid out as
        Wikipedia lays it out. `@import` fetched since 1 October (j5).
      - j5. **The Dam article as Chrome draws it**: the article at the top,
        the infobox to the right, pictures beside the text - held by the
        gate, and its time on the status line. What it still lacks, in the
        order agreed on 30 September ("go ahead with SVG"): **SVG**, through
        NetSurf's own libsvgtiny (MIT), and a rasteriser of ours for the
        shapes it gives - Wikipedia's logo and icons, and most sites' -
        then a serif face (IBM Plex Serif) - **BUILT 1 October**
        (`testing.md` 18.335) - and other scripts' glyphs, then `@import` -
        **BUILT 1 October** (`testing.md` 18.336) - and `web_paint.c`
        retired.

        **Other scripts' glyphs, AGREED on 1 October** - Diego, of the three
        ways put to him (`state.md`): "go with the fonts on disk, loaded when
        needed". **BUILT the same night** (`testing.md` 18.341): Japanese,
        Korean and Chinese (IBM Plex Sans JP, KR, SC and TC, a regular
        weight each, 22 MB together against an image of 35) in
        `/Home/Fonts`, fetched by `tools/fetch_fonts.py` and held to their
        sums, put there by `make install-apps` and a stick's `/Home`; a
        process reads one the first time it has a character only that face
        draws, the Han in the page's language. The glyph table grows past
        its old 128.
        **Next for fonts, wanted: the font server of `gfx.md` 19.13** - one
        process parsing the faces and handing out atlases a (face, size) as
        shared regions, so a face is one copy on the machine rather than one
        per process that drew from it, and `stb_truetype` reads a font file
        in one address space rather than in every one. Due the day a person
        can install a font of their own; until then the only faces on the
        disk are the four the build puts there.
        Georgian, Armenian and Thai are a tenth of a megabyte each and can
        sit beside them. Arabic, Hebrew and Devanagari need shaping and
        right-to-left as well as glyphs - a step of their own, after.

        **SVG BUILT 30 September** (`testing.md` 18.313): expat 2.8.5 and
        libsvgtiny 0.1.8 vendored, unmodified, both MIT; the shapes drawn by
        `web_raster.c`, edges accumulated as font-rs does and laid over the
        page four pixels at a time, an SVG drawn at its box's size and drawn
        again when its box changes; pictures laid over the page by their
        alpha. Wikipedia's main page: six pictures of six, the wordmark
        whole. It took three things of the libc's `sscanf` - `%[`, `%n`,
        and numbers measured by their grammar - and `floorf`. Not drawn yet:
        gradients as more than their first colour's fill, text inside an
        SVG, `evenodd`, joins at a stroke's corners.
      - j6. **Forms that work** - Diego, 1 October, with Google drawn but
        deaf: "google renders nicely but text entry does not work". The
        fields are j1's stand-ins, drawn and inert: NetSurf's own form and
        text-area code (`form.c`, `forms.c`, `desktop/textarea.c`), the
        keyboard and the pointer handed to the field that has focus, and a
        form sent - GET as an address with its query, POST through
        `http.lua` with a body. Proposed next after SVG, before the cache
        (k) and the redesign (d). Wikipedia shows the stand-ins' other
        cost: its menus open from checkboxes CSS hides, and here each is an
        empty square on the page.

        **BUILT 1 October** (`testing.md` 18.314): `forms.c`, `form.c`,
        `box_textarea.c` and `desktop/textarea.c` vendored; a click puts the
        caret in a field, keys type into it - letters beyond ASCII put
        together from their bytes, Tab to the next field, Escape out, cut
        and paste within the browser - a checkbox ticks, a radio button is
        chosen, and Return or a submit button sends the form: GET as an
        address with its query, POST through `http.lua` with its body,
        multipart put together for an `enctype` that asks. A keystroke
        repaints the field and nothing else. Wikipedia's search, live:
        "Dam", Return, its results. Google takes the query and answers
        that it needs JavaScript, which it has asked of every browser
        since January 2025.

        **Still to come**, in this order: a `<select>`'s menu (NetSurf
        draws its own, `form_open_select_menu`, and wants a scrollbar) -
        **BUILT 1 October** (`testing.md` 18.333), the kit's menu, a long
        list grouped into submenus that fit (`longmenu.lua`);
        controls CSS hides drawn as squares - Wikipedia's menu checkboxes;
        the desktop's clipboard rather than the browser's own; a caret that
        blinks; dragging to select a field's text; and a file chooser for
        `<input type="file">`, which sends an empty file until then.
      - j7. **A page's charset as its server says it**: Google's Spanish
        page came as ISO-8859-1, said in its `Content-Type`, and the parser
        was handed the bytes without that - "B?squeda", "Im?genes". The
        header's charset given to the parser, which then has what a
        browser has.

        **BUILT 1 October** (`testing.md` 18.315): `web.parse(bytes,
        charset)` holds the parser to the header's charset over the page's
        `<meta>` - Google's `<meta>` says UTF-8 of ISO-8859-1 bytes - and
        a name it does not know falls back to the page's own; the charset a
        page was read in is kept, and its forms are sent in it, as Google's
        `ie=ISO-8859-1` expects. Google live: "Imágenes", "Búsqueda
        avanzada". Stylesheets keep their own rules (`@charset`, the
        page's), which libcss reads; not looked at yet.
   k. **A cache**, as every browser has - Diego, 30 September: "we should
      add a browser cache feature as well", "as all browser rely on this for
      performance reasons". What the page costs today makes the case: gnu.org
      fetched each of its eleven pictures anew, every Reload fetches
      everything again, and Back reads the page from the network once more.
      So the HTTP Kit keeps what it fetched - in memory for the session, and
      on disk to outlive it, in a folder of `/Home` to be agreed - and holds
      each to what the server said about it: `Cache-Control` and `Expires`
      for how long it may be used as it is, and `ETag` or `Last-Modified` to
      ask with `If-None-Match` or `If-Modified-Since` once it may not, where a
      `304 Not Modified` is a few hundred bytes instead of the whole again.
      Bounded by size, oldest first, and clearable from Settings. In C, with
      g, since it is the HTTP Kit's to keep.

      **Decided by Diego, 1 October**: on disk in **`/Home/Cache/Browser`**
      - a new place, `/Home/Cache`, for what can always be fetched again,
      never mixed with a person's files or settings and emptied whole
      (`layout.md`) - and **built now, in `http.lua`**, rather than after
      g: the rules - how long a reply may be used, asking again with its
      validators, a 304 for a few hundred bytes - work today, and the
      store moves into C when the byte path does.

      **BUILT 1 October** (`testing.md` 18.318): `user/lib/httpcache.lua`,
      through which `http.get` answers when it is given one - pages and
      pictures both, `get_many` included. Fresh is answered with no request;
      stale is asked about with its validators; a 304 is the kept reply,
      fresh again as long as the 304 says. Reload asks about everything.
      The status line says "from the cache", or "from the cache, checked".
      Wikipedia's Dam article the second time: fetch 547 ms to 138, its
      pictures 462 to 114; Google's pictures 164 to 11. **Still to come**:
      emptying it from Settings, with the redesign's Settings page (d); and
      on a machine with no disk, `/Home` is `ramfs`, whose files are 16 KB
      at most - a page does not fit, which is that server's fixed limit,
      already on the no-limits list.
   l. **The page read as it arrives** - the last of the speed Diego ordered
      on 1 October ("continue now with 2, 3 and 4 items of the plan"):
      "pictures and the parser fed while the page arrives". Today a page is
      fetched whole, then parsed, then laid out, inside one `http.get` that
      holds the window: nothing answers while it comes but the progress
      line, and the parse - 250 ms of the Dam article under TCG - starts
      only when the last byte is in. In steps:
      - l1. **BUILT 1 October (`testing.md` 18.330). The parser fed as the
        bytes come.** `http.get` hands the body
        on as it arrives - its chunks undone, and inflated as a stream when
        it came gzipped, which the Compression Kit learns - and
        `web.parser` gives each piece to hubbub, starting once more from the
        bytes it kept when a `<meta>` names another encoding, as `web.parse`
        does now. The parse goes on under the fetch rather than after it,
        inside the same `http.get` - it needs nothing of l2 or l3. The Dam
        article's 285-306 ms of parsing now inside its fetch, and 0.1 ms
        left after the last byte.
      - l2. **BUILT 1 October (`testing.md` 18.331). The rest of the
        pictures while the page is read.** After the
        first band is shown, the page's other pictures are fetched by a
        coroutine the window steps on each pass, as `get_many` steps its
        eight (`http.get` already waits through `opts.pause`), so a scroll
        that reaches them finds them instead of stopping for them.
      - l3. **BUILT 1 October (`testing.md` 18.332). A load the window
        lives through.** The page itself fetched the
        same way: keys, the pointer and the strip answer while it comes;
        Escape stops it, and so does a new address, Back, or showing
        another tab - a load is the tab's it was asked for, and its
        history is as it was if it is stopped.
      **In that order** because the window stepping a load is where the
      hazards are - a scroll or a zoom painting while a load is suspended
      half way through a page - and they are smallest with pictures, after
      the page is shown, and largest with the page itself; and l3's
      `http.lua` counts its quiet in time rather than in waits, since a
      wait is a pass of the window there and not a tenth of a second.
   **The order since 30 September**: f's kernel step, i, then f, g and h,
   with j's parser and paper beside g (the paper BUILT), then e and d - the
   browser fast before it is redrawn. **Then NetSurf's layout (j1-j5)**,
   agreed the same evening, before e and d.
   **Found on the way, not yet understood**: `make bench` has
   `context_switch` +8.1% and `ipc_roundtrip` +7.8% against the baseline of
   19 September - present at `688f3f9`, before the share window's records,
   so from something in the eleven days between. To be bisected, and the
   baseline raised only once the cause is known.

6zy. **FOUND on 30 September - Kosmos cannot reach itself.** Diego, with the
   web server switched on in `make qemu` and the browser inside it at
   `http://10.0.2.15`: "i cant access the localhost in the browser althought
   the server is on". Two things. The browser's bar looked up `http:` as a
   machine's name - it wanted the address without the scheme - and takes
   `http://` off now. And **the network stack has no loopback**: nothing in
   `net.c` delivers a packet addressed to this machine, or to 127.0.0.1, to
   its own receive path, so a connection to its own address goes out through
   the card, and QEMU - like a switch - does not send it back. Loopback is
   the fix: a frame for ourselves turned round before the driver, and
   `localhost` a name the resolver answers without asking anybody. After
   HTTPS, which is halfway through when this was found. Meanwhile the Mac
   reaches the server: `make HTTP=8080 qemu`, `http://localhost:8080`.

6zx. **FOUND on 30 September, looking at the 0.10.199 stick by VNC - a
   server started through the desktop sits on the Deskbar as a program
   that is starting.** `open vncd`, and the Servers window's switches for
   `httpd`, `telnetd` and `vncd`, go through the window manager's `launch`,
   and the Deskbar breathes a button for whatever was launched until its
   window opens - which a server's never does, so it breathes until the
   starting timeout gives up on it. A launch that says it has no window,
   or the Deskbar asking the program's header whether it is an
   application, would leave it off.

**FOUND on 12 October - two suites that fail under the gate's load and pass
alone**, each once, in the gate that proved the wallpaper fallback (0.11.180):
`x86-netmon`, whose `pull` connection read a rate of 0 in the sample the
suite chose - it picks the sample with the most bytes, and under load the
connection's whole transfer can fall between two samples; and `x86-disk`,
"the query returned a file that does not match it". Both passed alone at
once. Each wants the reason found rather than a retry: netmon's check
should choose by the connection's own rate, as `x86-diskmon` learned to -
**done 13 October**, after a second failure the same shape (the card's best
sample and pull's connection's best sample are each kept, since they are
claims about different things); the query's wants its guest log kept when
it fails. **Two more the same
evening** (0.11.183's gate, 8:37 with Alpine booting in `arm-sandbox-linux`
beside everything): `x86-shortcuts` waiting 120 s for telnetd to listen and
`x86-smbd` for its visitor's page - the network coming up late under load,
both passing alone at once (82 s, 89 s).

**FOUND on 13 October - a cliff in the system image's size.** `x86-dock`'s
Photo drew nothing of a 1720x1440 capture - deterministically, alone too -
once Sandboxes S3 put 530 KB more static data into the userland image every
process is made from (35.3 MB of code and data, 4.0 MB of `.bss`, against a
heap that begins 40 MB in), and drew it again the moment that data moved to
the monitor's own heap. So something between an image's end and what a
process can have is a fixed number, and the image is near it: find it -
what Photo's decode was refused, and why the margin is not the 2.5 MB the
arithmetic says - before the next thing grows the image and finds it
again. Meanwhile: **a server's large buffers are allocated when it starts,
not static**, since a static one is in every process.

6zw. **FOUND on 29 September - `x86-film` goes silent for a moment under
   the gate's load**, twice in one day: samples of zero where FFmpeg's
   reference has sound, 1,226 of 266,240 the second time, and three passes
   of three alone each time. A gap, not a wrong sample - the film's sound
   thread away longer than the ring holds, the shape `x86-sound` had until
   it was given a quiet machine (18.127). Either it too runs `alone`, which
   is about 25 s on a gate at its edge, or the player's sound thread is not
   yet in the audio band on x86 and should be - to find out first.
   **A third time on 30 September**: 1,098 samples of zero at 1.02 s, in the
   gate that took the Dam article's profile fixes - and three passes of
   three alone again, with nothing on the film's path calling `time()`,
   the one thing that commit changed under it. The flake, not the change;
   still to be found. **A fourth, the same evening**: 1,196 samples at
   2.29 s, in the gate that brought gzip, and three of three alone after -
   and the gate before it lost `x86-sound` the same way, a tone stretched a
   tenth. Four in two days is a gate that is red one run in two for a
   reason nobody has looked at, which costs a rerun every time; **to be
   looked at next after the browser's layout**, before it is taken for
   normal. **A fifth**, in the gate for 6zz j1: 417 samples at 0.046 s, three
   of three alone after. Not reproduced by loading this Mac's cores (10 and
   30 busy loops, `x86-film` passed twice each), so host CPU alone is not
   it; the next idea is `-icount`, which ties QEMU's audio timer to the
   guest's instructions.
   **Found on 10 November, reading it** (with the flaky suites, 18.753):
   there is no sound thread to put in the band. A film's sound and a
   song's are fed by `media.feed` from the program's own loop -
   `voice:fill` in `video.lua`, `from_file` in `media.lua` - in Lua, each
   period decoded into a string appended to the last, and handed over on
   the loop's next pass. The film's ring is 32 periods, 186 ms; a loop kept
   away longer than that by the gate's load leaves the device nothing, and
   the zeros are what 6zw has seen six times. The same happens to a film on
   a busy desktop. Only Groove plays from a C thread in the audio band (the
   Synth Kit's). **Proposed, Diego's to decide**: a playback thread of the
   Synth Kit's kind, in C and in the band, given the file's compressed
   frames (where and how long, from the demuxer the Lua already has),
   decoding with the AAC and MP3 Kits and writing straight into the ring -
   one door that Music and Video both use, the window only asking where it
   is; and the `.decoded ..` strings gone from the period path.
   **AGREED on 10 November** (Diego: "yes, build the C playback thread
   for music and video"). Designed first, in `docs/playback.md` with its
   diagram, then built: the thread and its ring, Music on it, Video on it,
   `x86-film` and `x86-sound` held under the gate's load. **Step 1 built
   in 0.11.359** (18.754), **step 2 in 0.11.360** (18.755), **step 3 in
   0.11.361** (18.756): a film's sound on the kit's thread, held under four
   spinners by `x86-film-load`; **steps 4 and 5 in 0.11.362** (18.757): a
   song on it, Music in the audio band, `media.feed` gone. **Done**, the
   whole gate run on it. Left from it: the M700, to measure a frame's
   decode and a period's conversion on the thread there.
   **And found on the way, not of sound** (18.755): `arm-media` fails 3 of
   46, all a cover picture inside an MP3 not reaching the screen ("the
   cover's first quarter covers 0 of the 1024 pixels") - the same three on
   0.11.359 with step 2 set aside, so older than it; ARM's suites have been
   out of the gate since 8 October. To find when it began and why, when
   ARM is tested again.

   **And one not of sound**, in the gate for SVG (6zz j5): `x86-cafesa3d`
   scrubbing Rotation Z turned it 16 degrees where 20 were asked - four of
   the drag's five 8-pixel moves, the last lost against the release - in
   its slowest run yet, 410 s against 352, with this Mac's own indexing
   busy; all 122 checks alone after, on the same image. The harness waits
   0.15 s between a move and the release; the window manager may take a
   release before the move queued ahead of it is applied, which is worth a
   look of its own: input that arrives in order should be acted on in it.
   **Found and fixed on 3 October** (`testing.md` 18.357), after it failed
   the dock's gate and a run beside one other suite: a move is posted only
   while a button is held, so a drag's last stretch that came in the same
   pass as its release was told as the release's place alone. The window
   manager now tells it as a move first; the display harness's `drag
   order` holds it, and its control fails every time.

**A key lost in Quick Look under load - FOUND on 19 November 2026**
(`testing.md` 18.913). In the gate at twelve suites at once, `x86-quicklook`
sent Up four times from the film and Tracker moved three - film, song, PDF,
text - so Escape and Return were checked on the text file rather than the
picture; alone it passes, 14 of 14. Four keys sent and three acted on is a
key dropped somewhere between the window manager and Tracker while a view
is being made, which a person pressing quickly would meet as well. To find
where before it is called a test's timing.

**sysinfo past 32 processors - FOUND on 19 November 2026**, with `NR_CPUS`
taken out (`cleanup.md` decision 7, `testing.md` 18.913). Nebula now makes
room for every processor a machine has, up to `CPU_MAX` (256), but
`struct sysinfo` carries `CPUS_MAX` = 32 loads, so a machine past 32 is
described for its first 32 in the Processes window and `neofetch`. Nothing
here has more - the Mac Pro has 24 threads - so it waits for one that does;
growing it is a header both sides compile against, and every installed
application rebuilt.

**The kernel's benchmarks against their baseline - FOUND on 19 November
2026** (`testing.md` 18.913). Built on its own, 0.11.512 reads
`context_switch` +14.7%, `ipc_roundtrip` +20.1%, `alloc_table` +14.7% and
`serialize` +4.6% over `bench/baselines.json`, all before `NR_CPUS` went.
`-icount` is exact, so the commits since the baseline was recorded are to
be built in the scratchpad and bisected, and each move attributed to what
it bought - or recorded as a new baseline, with the reason, if it bought
something worth it.

**Five ARM-only suites with no x86 twin - FOUND on 19 November 2026**
(`cleanup.md` finding 133, `testing.md` 18.918). Since the x86-only rule of
8 October a default `make test` runs none of them. Eleven of the sixteen
pass on x86-64 as they stand and have twins now; these five need work
before they do. `arm-media`, `arm-synth` and `arm-synth-load` give the
board a sound device the x86 harness does not (synthtest says "this machine
has no sound device"; `x86-sound` and `x86-film` show how the PC's is
given); `arm-shell` checks that `acpi` says a board has no tables, which a
PC has; and `arm-interchange` finds the guest's `df` and the Mac's
`kfs.lua df` a block apart on x86's image, 7901 free against 7902, which is
to be understood rather than allowed. Until then they are uncovered.

**Five measurements the review could not take here - FOUND on 19 November
2026** (`cleanup.md` batch 7, `testing.md` 18.919). Each is a change worth
making only if its number says so, and the number needs what this Mac
under QEMU does not have:

- **AArch64's broadcast TLB flush per address-space switch** (finding
  170): `tlbi vmalle1is` wipes every core's TLB on each switch, two per
  IPC round trip. TCG keeps no TLB worth the name, so `ipc_roundtrip` with
  four busy cores, broadcast against `vmalle1` + `dsb nsh`, is a Pi 5
  measurement. ASIDs are the larger fix.
- **The VMCS cleared after every guest run** (173): VMPTRLD, VMLAUNCH and
  VMCLEAR each time, never VMRESUME. Exits a second for a Linux guest's
  timer and MMIO, against a path that remembers its core and resumes -
  on the M700, the one machine here with VT-x.
- **`pmm_lock`'s hold time** (165) under a JetSki page load on four cores,
  pages being given on touch from faults, before per-CPU free lists.
- **A kit window's table per drawing op** (88) and **the Deskbar's
  gradient a fill per row** (87): what an animating kit window allocates a
  paint and its worst collection. `frames` says it for the window manager
  and nothing says it for an application; the instrument comes first.

6zv. **ASKED on 29 September - does lazy FP saving still earn its place?**
   Diego, asking for SIMD "when possible in all you code": "Why do we need
   lazy fp saving?" What it buys (`CLAUDE.md`, Build): a switch does not
   copy the vector registers - 512 bytes and two control registers on
   AArch64 - but disarms them, and the first FP instruction after it traps
   and swaps; `context_switch` 29.9% and `ipc_roundtrip` 16.2% faster, for
   a kernel that never touches those registers. **Two reasons to measure
   it again**: the win shrinks as SIMD spreads - every Lua program uses FP
   already, its numbers being doubles, and the vectorised kits add more -
   and **on Intel it is LazyFP, CVE-2018-3665**: a process can read the
   previous owner's FP and SIMD registers speculatively before the trap,
   which is why Linux went eager on x86 in 2018. The M700 is Intel, and
   crypto is in C now. **To do before deciding**: eager save on both
   boards, `context_switch` and `ipc_roundtrip` against today, and how many
   switches on a busy desktop meet a thread that uses FP. Proposed: eager
   on x86 whatever the numbers, for the leak; ARM by what they say. The
   kernel's own `-mgeneral-regs-only` is a separate choice either way.
   Diego's to decide. **Diego, 30 September: "Not sure why we neee
   this"** - answered: it is a speed trick, not a need, and the proposal
   is to measure eager save with `make bench` and go eager if the cost is
   small, which is simpler and closes the leak. Waits its turn.

6zu. **FOUND on 29 September, reading the window manager for the VNC
   server - a window's shared surface is wrapped at the size the
   application says, and never held to the region's.** `handlers.open`
   (`wm.lua`) maps the capability it was handed and wraps two surfaces of
   `gfx.bytes(w, h)` each over it, without asking `sys.memory_size` how
   many pages the region has. An application that hands over a region
   smaller than it claims - by a mistake, or on purpose - has the desktop
   read past its mapping on the next compose, and the fault is the window
   manager's, which takes every window with it. The same check `watch`
   makes (remote step 7a): the region's pages against what will be
   wrapped, refused when short. A server receives what it expects.
   **`watch` has it since 29 September; `open` still does not.**

6zt. **ASKED on 28 September - one image at any screen size.** Diego,
   running the release at 3840x2160: "why is that images need to be built
   for specific resolutions? cant that just be a parameter and kosmos
   adapts to the resolution?" It can. On the ARM machine the kernel tells
   QEMU's `ramfb` the screen's size, and the size is compiled in
   (`FB_WIDTH`, `FB_HEIGHT` in `hal/fwcfg/ramfb.c`, `make FB=`), so each
   size was an image of its own; everything above the kernel already takes
   the size it is told. So: `opt/kosmos/fb=WxH` through fw_cfg, as the MIDI
   keyboard's option is, read before the screen is set up and bounded by
   what `ramfb` and memory allow, with the built size as the default; one
   release image, and `run-kosmos.sh -r` passing the option rather than
   choosing a file. **And the script's own bug**: its "Available:" list
   runs `"$0" -r list`, which is "command not found" when it was started as
   `sh run-kosmos-2.sh`. Next after 4i step c.
   **DONE on 28 September** (`testing.md` 18.264): `ramfb` takes
   `opt/kosmos/fb=WxH`, 640x480 to 7680x4320, from the page allocator when
   the machine starts, and the image's built size when there is none or it
   cannot - the boot log says which; both boards, since x86's QEMU machine
   uses `ramfb` too. `run-kosmos.sh -r` passes it, gives a screen past
   2560x1600 a gigabyte unless `-m` says, and no longer runs itself as
   `"$0"`. Groove came up at 3840x2160 in 512 MB. A release needs one image
   and its full sibling rather than one a size, which is the next release's
   to change.

6zs. **ASKED on 28 September - Editor becomes Text Editor: documents in
   plain text or Markdown.** Diego: "i realized the edit app is now
   worthless as the ide replaced it with a real Lua editor", "So let's
   convert edit into a Text Editor app that allows the user to write simple
   documents in either plain text or markdown", "let's mockup the new
   version of edit called Text Editor to be a general text editor app".
   Editor (`editor.lua`) edits and runs Lua, which the IDE (6n) does
   properly; Reader shows Markdown in one face, its parser dropping
   `**bold**` because "this font has one weight", which stopped being true
   when the Plex family arrived. **Drawn first**, as every app is:
   `docs/texteditor.html`, with what is Diego's to decide at its end.
   **AGREED the same day, as drawn** - "Great, let's do it": Text Editor
   replaces Editor as `texteditor.lua`, a launcher naming `editor` still
   finding it; Markdown styled as it is written with its marks faint and
   hanging in the margin; a column about seventy characters wide and no
   line numbers; one window per document; a new document Markdown, saved
   in `/Home/Documents`, its format following its name; it opens `txt md
   conf log`, `.lua` going to the IDE and Run with it; Reader stays for the
   guides; and **plain text first, then Markdown**, each landing on its
   own. **Step 1, plain text**: a document view of the kit's own - a
   proportional face, lines that wrap, a caret between characters -
   since `ui.editor` is monospace by construction; the window, its menu,
   find and replace, text size and the mono face. **Step 2, Markdown**:
   that view learning faces per span and lines of their own heights.
   **Step 1 DONE on 28 September** (`testing.md` 18.251): `texteditor.lua`
   on `docview.lua`, `ui.segments`; `.md` Text Editor's first by
   `filetypes.PREFERRED`, `.lua` the IDE's. **Step 2 DONE the same day**
   (18.252): `mdstyle.lua`, the page drawing it, boxes that tick, lists
   that go on, Control-B, E and K, Format in the right click - and the
   faces' pool growing, since Markdown's six would have filled the window
   manager's eight. **Known, for later**: a window
   closed with changes loses them - the desktop gives a closing window a
   second and no way to ask - as Editor did.

6zr. **FOUND on 28 September - `context_switch` is 4.1% slower and
   `ipc_roundtrip` 2.2% than their baselines** (`make bench`, under
   `-icount`, so exact): 12.316 to 12.816 and 63.523 to 64.899. Not from
   6zq - `75079bb`, the commit before it, reads the same to the third
   decimal - but from somewhere in the 253 commits since the baselines were
   set at `c835d4c` (19 September), 26 of which touch `kernel/`, `arch/` or
   `hal/`. **Next**: bisect those 26 with builds in the scratchpad, as
   `bench-not-in-the-gate` says, and either take the cost back or raise the
   baselines saying what bought it. The baseline is not raised until then.

6zq. **FOUND on 28 September, on QEMU - Processes said the kernel was using
   89% of the machine while Cafesa3D rendered.** Diego, with Monitor beside
   it at 99% user on all four cores: "it seems the processes is saying
   kernel os consiming almost 90% of the cpu but the realitiy is that
   cafesa rendering is consiuming most of it". The kernel charged a process
   with its *first* thread's ticks alone (`process_table`, `p->ticks =
   p->thread->ticks`), which predates threads in a process; Cafesa3D
   renders on four workers while its first thread waits, and Processes
   calls whatever no process was charged with the kernel's. And a recycled
   thread slot kept the previous thread's count, which nothing noticed
   because nothing summed one. **DONE the same day** (`testing.md`
   18.250): a process is charged with every thread - the first, its
   workers, and those already collected (`collected_ticks`) - and a new
   thread starts at zero.

6zp. **FOUND on 28 September - the gate is at the edge of its ten
   minutes.** Five gates that night ran 9:40, 9:42, 9:06, 9:09 and 9:59;
   the last rebuilt the images for a C change (102 s where a Lua change
   takes about 50) and added the `deskbar layers` phase. The gate is bound
   by throughput, not by one suite: about 2,900 seconds of suites six at a
   time, after the images - Cafesa3D on x86 is the longest at 341 s and
   ends well before the rest. The display harness is 1,100 of those seconds
   across both boards. **What to look at, in order**: the fixed sleeps that
   stand in for a condition - `compositor budget` waits 25 s for its
   windows and a decode, and its control (the flat budget) has to be run
   again with whatever replaces it, or the check stops biting; the image
   build, which compiles each variant's userland C separately; and whether
   seven at once is faster or only more contended on this Mac's four
   performance cores - **faster, measured on 30 September**: 601 s six at
   once and 520 s seven, the suites' own seconds unchanged (`testing.md`
   18.292). Never by dropping checks (`CLAUDE.md`).
   **28 September, 10:06 and back**: tonight's app images had added two
   userlands built for them alone (lean ARM and lean x86) to every gate, so
   a library change compiled six userlands and the images took 100 s. The
   gate links them against the test userland it builds anyway now; 9:30,
   images 62 s. The compositor budget's 25 s sleep is still there - it
   waits for Photo's decode, which nothing reports yet. **Gone on 29
   September**, when the Servers suites took the gate to 10:04: the window
   manager says a large decode (`wm: decoded test-screen.jpg, 1920x1080, in
   N ms`), the check waits for that, the Terminal and Log, and the phase
   alone is 17 s from power-on. Its control, the flat 48 MB budget, still
   fails it (`testing.md` 18.290).
   **28 September, later: 10:06, then 10:08 with nothing changed** - Groove
   added about eight seconds of suites, and a gate with nothing to rebuild
   still spent 96 s on its images, compiling both ARM kernels, 127 objects.
   The cause was the kernel's flags stamp: `$(BUILD)/flags` does not vary
   with `ARCH`, so every `make ARCH=x86_64` wrote x86 flags into the ARM
   kernels' stamps at parse time, and the next gate recompiled them. One
   stamp a processor now (`flags-$(ARCH)`, `fb-$(ARCH).flags`): the images
   step with nothing to rebuild is 9 s. **Found beside it, not done**: the
   x86 kernel's objects (`$(X86_BUILD)/%.c.o`) depend on no stamp at all,
   so a change to `X86_FLAGS` alone rebuilds none of them.
   **And the list of windows in pages** (`testing.md` 18.256): the dated
   picture's seventeen windows no longer fitted the `windows` reply, which
   was dropped, and `tile` and the Deskbar hung waiting for it - found when
   Groove joined the picture. Six to a page now, and a reply that cannot go
   is answered with an error instead.
   **Still at the edge after a Lua change**: 10:04 on 28 September with
   52 suites, the images step 95 s for 21 compiles - the generated files
   that carry every library, compiled again for each variant. With nothing
   to rebuild the gate is 8:49. That step is the next thing to cut here.
   **Cut the same evening** (`testing.md` 18.259): it was not the
   libraries. The userland image, 30 MB, went into the kernel as a C array
   - `bin2c.py` wrote 200 MB of C in 7 s and the compiler read it back in
   30, for each of the three kernels. Now `bin2c.py --incbin` writes one
   line of assembly that pulls the bytes in, and the canary's sums come
   from `tools/imagesums.c`, which is the kernel's own `image_sum.h` on
   the host: the full ARM image after a Lua change from 40.2 s to 1.6, and
   the images step from about 95 s to 19.
   **Found beside it, not done**: with the image's whole sum wrong and every
   page's right - a state only a broken build makes - the ARM kernel does
   not say CHANGED; it panics with a data abort in the canary's search of
   its own image for where the bytes came from, which reads a page that is
   not mapped. On real corruption a page differs and the ThinkPad (x86)
   printed its list; the ARM path of that search has never run.
   **Found again on 21 November 2026, not done**: a whole gate took 13:48
   (`testing.md` 18.985), and Flight's four suites are its tail -
   `x86-flight-747` 483 s, `x86-flight-land` 376 s, `x86-flight` 353 s -
   with `x86-cafesa3d-2` at 391 s. They want splitting in halves as the
   browser's were, before the next shared change.

   **Measured on 22 November 2026: splitting is not enough.** The whole
   gate of 0.12.66 took 18:57, of which 399 s was the images. That was a
   one-off: Quake3e and ioquake3 compiled from nothing in the test build.
   Measured again on the same change, the image steps take 9 s, 8 s and
   27 s. The suites' own times add up to **8,381 s on ten processors**:
   about 14 minutes even if they were packed perfectly. Splitting the four
   slowest (402, 386, 352 and 341 s) shortens the tail, but cannot bring a
   whole gate under ten minutes. So the budget holds only for the gates
   that run what changed. A whole gate needs less work per check: fewer
   boots shared across more checks, less TCG time per suite, or a machine
   that runs the guests natively (`make fast` under HVF is still broken on
   this Mac). Which of those to take is Diego's.

6zo. **ASKED on 27 September - LuaJIT, studied.** Diego: "I want to study
   the possibility of using luajit in kosmos to improve performance for Lua
   code". It was rejected in August for Lua 5.4 (`design.md` §5, README),
   and the reasons are the study's questions rather than its answer:
   LuaJIT is Lua 5.1 - no integer subtype, no `//`, `<<` or `&`, no
   `string.pack`, all of which Kosmos's Lua uses, every protocol included -
   and its compiler writes machine code into memory as it runs, which the
   kernel and the ELF loader refuse (no page writable and executable at
   once). **The study, a document for Diego to decide from**: how much of
   the tree uses what LuaJIT lacks, counted; `luabench` and the display
   harness's Lua-heavy paths under LuaJIT's interpreter and its compiler on
   this Mac, against 5.4, measured; what the kernel would have to allow and
   what that costs its rule; and what is left in Lua that a profile says is
   slow, since the byte loops are C already. After 6zn.
   **STUDIED on 28 September** - `docs/luajit.md`, for Diego to decide.
   LuaJIT's compiler ran four of Kosmos's libraries 1.2 to 4.3 times
   faster on this Mac, and its interpreter alone 1.1 to 1.5; 96 of the
   194 Lua files use what Lua 5.1 lacks, above all 64-bit integers, which
   the protocols, a file's date and the counter depend on; and the
   compiler needs executable memory Kosmos is built not to hand out. The
   page recommends keeping 5.4 and moving a measured loop to C, as before.
   **Asked again and DISCARDED for now on 17 November 2026**, after the
   JIT premise changed (`luajit.md`, *Reconsidered*): Diego, "lets discard
   the luajit for now". Lua 5.4 stays.

6zn. **ASKED on 27 September - `wm.lua` in several files.** Diego:
   "Perhaps we need to partition WM.lua in smaller files as it keeps
   growing". Over seven thousand lines, and its main chunk reached Lua's
   two hundred locals the same night (6zj's chord went into `OUT`). Split
   by job, and nothing else: keys and shortcuts, the pointer - presses,
   drags, resizing - windows (placing, focus, raising), tabs and
   decoration, menus and strips, composing, and the requests applications
   send; sharing their state through one table as `OUT` already does. No
   behaviour changes, which the whole gate is what shows. **Before the
   rest of 6zj**, which rewrites the tab and pointer parts - easier once
   they are files of their own.
   **In progress, a part at a time** under `user/lib/wm/`, used by whole
   path: the frame profile (`profile.lua`, its state `P`'s fields, which
   the loop and `frames` set and read) and the level bar (`osd.lua`, a
   function handed the screen's width, `add_damage`, and `reserved_top` as
   a function - the Deskbar changes it, and a copy would go stale). Found
   on the way, and not by the split: `run_frames.py`'s dragging scenario
   gets no report, and did not at the commit before this night's work
   either - it is not in the gate, which is how it went unseen. For its
   turn.
   **DONE for now, on 28 September**, eight parts: `profile`, `osd`,
   `strips`, `drawwindow`, `pointer`, `compose`, `keys`, with the window's
   measurements, the pointer's state (`PT`) and the loop's `running` in
   shared tables so no part holds a copy of something that changes.
   `wm.lua` is 5604 lines from 7413, and 144 names at its top level from
   Lua's limit of 200. **What is left in it**, each a part when it is
   worth one: the protocol's requests (1300 lines; five pieces of state -
   `next_handle`, `pending_pid`, `pending_program`, `reserved_top` and the
   trace switches - move into shared tables first), the look (520),
   ending applications (400), the head's settings and scale, the windows
   list and the loop. Found on the way: the renaming tool took the text
   before a name from a comment above when there was one, so a comment
   ending in a full stop made a bare name look like a field; fixed, and
   every name moved before it checked for a bare use left - none.

6zi. **WANTED on 27 September - a Mouse page in Preferences.** Diego:
   "preferences app need a mouse setting panel (pointer speed, mouse click
   speed)". **Pointer speed**: the board adds every relative device into one
   position (`hal/pc/pointer.c`) and the window manager moves the arrow by
   it, so the speed is a factor the window manager applies - and on a
   tablet, which says where it is rather than how far it went, it does not
   apply at all, which the page has to say rather than offer a slider that
   does nothing. **Click speed**: what counts as a double click is a second
   by the counter today (`ui.md` 16.8c), a number in the kit, so it becomes
   a setting every window reads. Both kept in `/Home/Preferences` (6s d).
   **Drawn first**, as a page beside the others in `docs/preferences.html`.
   **Agreed on 9 October, on the Kosmos Board, "Build it as drawn"; built the
   same day** (`testing.md` 18.500): the Mouse page, the speed kept in
   `/Home/Preferences/mouse` and applied by the window manager at the
   desktop's start, no slider on a tablet, the double click told to every
   window, and a folder to try it. The slow end is 1 s rather than the 0.9
   drawn, and the default until moved, because of QEMU (`ui.md` 16.8c).

6zh. **WANTED on 27 September - "Grooves", Diego's LÖVE audio production
   app, brought to Kosmos.** Diego: "i have a lua love2d audio production
   app that i want to convert into kosmos music production app called
   'Grooves'. It needs love2d library so we need to think if we just
   convert the app to use our current kits for audio, drawing, etc. It
   does support USB MIDI for ableton keyboard mini as of now". **The
   question to answer first, with the source in front of us**: a LÖVE
   layer - `love.graphics`, `love.audio`, `love.timer` written over the
   Graphics, Audio and Game Kits, inside Grooves' own process, which
   `CLAUDE.md` allows ("compatibility inside a process yes") - against
   rewriting its drawing and sound onto the kits directly. The layer is
   quicker to a running Grooves and keeps it running under LÖVE on the Mac;
   the rewrite is what makes it a Kosmos application rather than a guest
   in one, and is what 4i's low-latency audio is for. Which, depends on how
   much of LÖVE it uses - a count, not a guess. **Needs** 6zg for its
   keyboard, and 4i for sound that answers a key. Drawn first, as every
   app is. The source is Diego's to hand over when it starts.
   **AGREED on 28 September - converted, not carried: an application
   called Groove.** Diego: "i want to add a music creation tool which i
   developed in Love2d with Lua", "I need you yo analuzse the code and port
   it to Kosmos as it currently uses some Love2d Libraries which we dont
   have, so we need to adapt the code to fit Kosmos APIs and Kits", "i dont
   want to vendor it in, just convert it to Kosmos and it will come bundled
   to KOsmos as an app called Groove for music creation". So the question
   above is answered: **the rewrite**, onto the kits - no LÖVE layer, and
   nothing of it under `runtime/upstream/`; Groove is Kosmos's own, shipped
   in the image. The source is `~/Downloads/PulseMusic/pulse` (16 Lua
   files, about 3,100 lines), analysed first for every LÖVE call it makes
   and what stands for each here.
   **Analysed the same day, and four answers from Diego** ("All in C, on
   its own thread", "PulseMusic's look, faithfully", MIDI "After Groove
   plays", "Groove next"). What the analysis found: LÖVE is touched only
   in its platform file - drawing (14 `love.graphics` calls, the knobs'
   arcs among them), a queueable 44.1 kHz stereo S16 source, the timer,
   keys, mouse, the save folder - and PortMidi over LuaJIT's FFI; the song
   model, sequencer and widgets are plain Lua. **The sound is made a sample
   at a time in Lua** - oscillators, a state-variable filter, seven drum
   models, a ping-pong delay, a Freeverb - 23% of a core under Lua 5.4 on
   the Mac, and a loop over samples on a deadline, which is C here. So:
   - **The Synth Kit** (`user/kits/synth/`, C): PulseMusic's voices, drums,
     effects, mixer *and* sequencer, on a thread of its own writing into
     the audio ring - sound never waits on drawing (4i). Lua holds the song
     and the window and hands the kit each edit; the kit says where it is.
     **Checked against the original**: PulseMusic's own Lua engine,
     running on the Mac, is the reference its C is held to, block by block.
   - **Groove** (`user/bin/apps/groove.lua`, `user/lib/groove/`), PulseMusic's window as it looks
     - dark panels, the orange accent, eight track columns, ringed knobs -
     drawn by itself in a direct window, which wants an arc in the Graphics
     Kit. The LÖVE app is the drawing, so no HTML mockup comes first.
   - **Then 6zg**, USB MIDI, and the Launchkey's DAW mode with its LEDs.
   Not carried as it was: PortMidi, the FFI, `require` and the save folder
   become the kit, `/Devices/midi` (6zg), `use` and `/Home/Documents`, and
   two labels that read `C3.0` under Lua 5.4 are fixed on the way.
   **Step 1 DONE on 28 September - the Synth Kit** (`testing.md` 18.254):
   `user/kits/synth/`, PulseMusic's engine in C on a thread of its own,
   rendering into the audio ring. Rendered against PulseMusic's own engine
   on the Mac for a minute of each demo, automation included: within six
   billionths.
   **Step 2 DONE on 28 September - Groove's window** (`testing.md` 18.255):
   `user/bin/apps/groove.lua` and `user/lib/groove/` - PulseMusic's
   `app.lua`, `ui.lua`, `presets.lua` and `demos.lua`, function for
   function, and an `engine.lua` that keeps the song and hands it to the
   kit. Maximised, as a workstation wants, and **its top bar is its title
   bar** - Diego, asked: "GROOVE bar is the title bar" - in the looks that
   take title bars off (Plex, Plex Night): the window manager draws the
   three at the bar's right end and a press on its empty band moves the
   window, which is 6zj's header extended to a window that draws its own
   pixels; in Endeavour and Classic it wears a tab like every window. The
   Graphics Kit gained `arc` and `line` for the
   knobs; the kit gained `release`, `export` (a WAV rendered by an engine of
   its own into a region, written with `write_from`), the scene heard, each
   clip's start, numbered commands and its render time for the DSP load.
   **A song crosses whole on every edit**, at most once a frame, and a hand
   on an automated knob travels with it (`synth.song(song, held)`) - a hold
   kept only in the song it was sent to would be lost to the next.
   Projects save to `/Home/Documents/Groove/Project.groove` in PulseMusic's
   format, so one of his saved under LÖVE reads here; exports go to
   `/Home/Music`. MIDI since 6zg step c. **Not yet**: a key released in
   another window leaves its note held, because a window is not told when
   it loses the keyboard.
   **Asked on 28 September, on the M700 with 0.10.188**: "I am testing
   groove on the m700 and the app feels laggy", "Like the ui is running at
   a lower frames per second", "The entire os feels snappy but this app".
   Groove was maximised - 3440x1440 there - and PulseMusic's UI is
   immediate-mode: every frame the whole window is drawn again in Lua and
   handed over. Measured under QEMU with `--report`: 72 ms a frame drawing
   at 1920x1080 and 150 at 3432x1406, 0.4 ms handing it over - the time is
   the pixels drawn, and it grows with the window. Agreed, in his words:
   - **"It should open at 1920x1080 by default"** - centred, or the whole
     work area where the screen is no bigger; **"Or have the launcher
     parameter to open at a certain resolution"** - `--size WxH` and
     `--size full`; **"Also a 3 dot menu option to go full screen"** - the
     three dots at the bar's right end, Full screen and a 1920x1080 window,
     which start Groove again at that size with the song carried over, as
     Video does for its sizes. `--report` says frames a second and each
     frame's drawing and hand-over.
   - **"Or just redraw what's dirty?"** - yes: Groove's drawing recorded as
     it is made, compared with what was last drawn into the same buffer,
     and drawn again only where something changed, clipped to those places
     by a view the Graphics Kit gives of a rectangle of a surface - so
     PulseMusic's own drawing code is untouched, and a playing song redraws
     its playheads, meters and counter rather than the window. And "Can we
     use simd vector operations to speed it up?" - for the pixel loops,
     which is 4h's road (the blitter vectorised); drawing fewer pixels
     comes first because it is the larger factor.
   **DONE on 28 September** (`testing.md` 18.266): all four. Groove draws
   only what changed - under QEMU 67 frames a second instead of 11.8, and
   0.4% of the window's pixels a frame while a song plays - held to what a
   whole redraw draws, pixel for pixel, while it plays and while a person
   hovers, clicks and uses the menu. **Found on the way**: `/Temporary`
   keeps 16 KB a file in a fixed pool, too little for a song, so the song
   is carried through Groove's own folder; and Groove's Save failed on a
   new disk, because `/Home/Documents` did not exist and making a folder
   does not make the one it is in. The 16 KB ceiling is one of the limits
   sized for a 512 MB QEMU guest that the "no hard limits" decision is
   about, and waits its turn there.

6zg. **WANTED on 27 September - a USB MIDI keyboard.** Diego: "usb midi
   keyboard support", and Grooves plays from one (6zh). A USB MIDI device
   is USB's Audio class, MIDIStreaming subclass: bulk endpoints carrying
   four-byte event packets - note on, note off, a controller - which is
   the class driver's whole job, on the xHCI stack that already drives a
   mouse, a camera and sticks (`docs/usb.md`). What it hands on is a
   stream of events with the counter's time on each, so a program hears
   *when* a key went down and not only that it did; a shape in a header,
   as `/Devices/audio`'s is. Tested under QEMU as the camera was, with the
   real keyboard passed through from the Mac (`usb-host`).
   **STARTED on 28 September, first in Diego's order** ("go on with the
   proposed plan for the roadmap"). In steps, each gated before the next:
   - **a** - **DONE on 28 September** (`testing.md` 18.257) - reading USB
     MIDI, as pure C held on the Mac: the class
     descriptors - which interface, its jacks and their names, which cable
     each endpoint carries - and the four-byte event packets, both ways.
     Fixtures: Novation's Launchpad MK2 as a Linux `lsusb` printed it
     (`1235:0069`, one port each way, no external jacks), and the
     Launchkey Mini MK3's two ports each way (`1235:0102`) composed from
     the specification until its own bytes are read.
   - **b** - `/Devices/midi`, served by the USB driver as `/Devices/camera`
     is: a declared shape (`midiproto.h`), events in a ring in the program's
     region with the counter's time on each, sending back to the device -
     and a virtual keyboard under `opt/kosmos/midi`, as the camera has its
     pattern, so both boards and the gate have one without USB. `midi.lua`.
     **DONE on 28 September** (`testing.md` 18.258): and the `midi` program;
     the kernel's watch slots from four to eight for the driver's fifth
     endpoint; and raw requests naming their protocol, which the test's
     last check needed - a program without `needs midi` was answered by the
     devices server behind the path.
   - **c** - Groove plays from it: PulseMusic's keys, pads, bend, sustain and
     knobs, and the Launchkey's DAW mode with its pads lit (`launchkey.lua`,
     converted), held by the gate through the virtual keyboard.
     **DONE on 28 September** (`testing.md` 18.260, `usb.md` §12c):
     `groove/midiport.lua` is PulseMusic's MIDI interface over
     `/Devices/midi`; Groove looks every tick while a keyboard is open;
     LIST says how many programs listen to a device, and `midi play` waits
     for one and plays a note into it, which is the gate's hand on the
     keys. **Found on the way**: a program on the disk cannot declare
     `needs` - only the image's server reads a header's, and the disk's
     getattr has none - so a program written in the IDE in `/Home` is
     never given MIDI, audio or the camera, whatever it says. The test's
     helper was to be one, and became `midi play` instead. It is the
     tutorial's (6n, 6e) and per-launcher permissions' ground: which of a
     person's files may ask for what is the question they answer.
   - **d** - the real Launchkey: on the ThinkPad, or passed through on the
     Mac as root (`tools/usbhost.sh`); Diego's hands.

6zf. **WANTED on 27 September - a PlayStation emulator.** Diego:
   "playstation emulator psx". As the Super Nintendo was: an emulator in C,
   vendored whole, a window that draws its own pixels and the Game Kit's
   pads. The candidates are PCSX-ReARMed (C, fast on ARM, the Pi's usual
   choice) and Beetle PSX (Mednafen's, exact and slower); chosen on how
   well it runs here, not on its terms. It needs a PlayStation BIOS, which
   is Diego's to put in `/Home` beside his games and is never in the tree
   or a release, as his ROMs are not.

6ze. **WANTED on 27 September - a Discord client.** Diego: "discord client
   (might use discordia lua library)". Discord is a WebSocket gateway for
   what happens and HTTPS for what is asked, both over TLS, with JSON on
   both. Discordia is Lua, which is the attraction, and it is written on
   luvit - libuv's event loop and its coroutine style - so it would need
   that shape underneath or its gateway rewritten on the Network Kit. What
   Kosmos needs either way and has not got: TLS a program can use, and
   WebSocket framing. A window, drawn first.

**Also asked on 27 September, for items already here**:
- **The Kosmos IDE tutorial** - "still pending": 6n's step 6e, the lessons
  from a button to 3D, drawn and agreed before it is written.
  **And a lesson building a GPU compute app in Lua** - Diego, 18 October
  2026: "lets add a devlppment example to the ide tutorials to build a gpu
  compute app in lua". Written on the compute kit (`m700-2d.md` 7b, the
  door Cafesa3D's ray tracer also wants): a program hands the execution
  units a kernel and a buffer, runs it over a grid, and reads the answer
  back - the lesson that kit's first user, after 7c's blending, and drawn
  with the other lessons before it is written. Today a program can only ask
  the driver's own fill (`gpu.compute_test`, `gpu compute` at the prompt).
- **A screen recording application** - "screen recording app that stores
  videos as mp4": 6x, an application of its own rather than only a key,
  saving into `/Home/Captures`.
- **What GPU video would cost on the M700** - "study the effort to
  integrate gpu decoding and encoding capabilities on m700 using intel hd
  graphics driver *might take it from linux*": a study, in 4h, before any
  of it is decided.

6zd. **AGREED on 27 September - the Deskbar's menu in two layers:
   `/Kosmos/Deskbar` shipped, `/Home/Deskbar` the person's.** Diego: "the
   deskbar launchers are on /home while they really are delivered with
   kosmos", "shouldnt be those in /kosmos/deskbar?", "and the user be able
   to add their own? so basically merging both?". **What there was**: the
   Deskbar *seeds* `/Home/Deskbar` - a launcher copied in for every
   application the first time it is seen, from its `kosmos: section` and
   icon, and a `.seeded` record so one a person deleted stays deleted. So
   the system's menu lived in the person's folder: stale when the system
   changed (every launcher said `/bin/clock.lua` after 6s c2, and
   `ns.program` learned the old spelling for them), carried to another
   machine with a home, and indistinguishable from what the person made.
   **Agreed**, Haiku's shape (a system menu folder and a person's, merged):
   1. `/Kosmos/Deskbar` is the shipped menu, **made from each
      application's header** - its section and icon - so there are no
      launcher files to keep in step, and it cannot go stale;
   2. `/Home/Deskbar` holds only what the person made - a launcher, a
      folder, Doom with their own arguments;
   3. the Deskbar shows both merged: a section in each is one submenu;
   4. changing a shipped item writes the person's version into
      `/Home/Deskbar` under the same section and name, and theirs wins;
   5. removing one leaves a visible note there - "Quake: hidden" - which
      Tracker shows as what it is; deleting the note brings it back;
   6. seeding and `.seeded` go.
   **And the homes that exist**, Diego's answer: "Send to the trash all
   seeded" - every launcher the seed made, from `.seeded`'s record, goes to
   the Trash once, so the menu is not everything twice; one he had changed
   can be dragged back out. It is the "two layers" idea for `/Kosmos` (6s)
   tried on one small folder first; Themes and the startup list can follow
   if it feels right. **Order**: after 6za's step (a).
   **DONE on 28 September** (`testing.md` 18.244, `ui.md` 16.13): all six,
   as agreed. `/Kosmos/Deskbar` is a view of the applications' store
   (`binfs.c`, `menu_path`), read-only, a launcher an application; the
   Deskbar merges it with `/Home/Deskbar` (`deskbarmenu.merge`); the
   launcher editor saves a shipped item as the person's and hides one with
   a `kind = "hidden"` note, which Tracker calls "Hidden from the Deskbar's
   menu"; and a home with `.seeded` sends the seed's launchers to the Trash
   once - a folder of nothing else whole - and the record after them. The
   one thing the record cannot tell: a person's own launcher starting an
   application the seed also gave goes to the Trash too, as Diego's words
   said, and can be dragged back.
   **The migration removed in 0.11.512** (`cleanup.md`, decision 3): every
   `/Home` in use - the ThinkPad's stick, the M700's disk - had started a
   Deskbar since 28 September, so `retire_seed` and
   `deskbarmenu.seed_leftovers` had nothing left to move. A `.seeded` found
   now is left alone.

6zc. **FOUND on 27 September, on the M700 with 0.10.175 - a menu's
   separator is as tall as an item.** Diego, with a photograph of Tracker's
   `...` menu: "the spacing on this menu is off. it shouldnt occupy all
   this vertical space". `ui.lua` lays a menu out as equal rows - `y = 2 +
   (i - 1) * m.row` in the drawing, the hit test, the height and a
   submenu's placement - and a separator is an item, so each of the five
   in that menu was a 32-pixel band of nothing. **To do**: a separator a
   third of a row, and those four places asking one function where an
   item starts; the display harness, which clicks items by their row,
   told where the separators are. **DONE the same evening** (`testing.md`
   18.236).

6zb. **FOUND on 27 September, on the M700 with 0.10.175 - opening
   `/Running` in Tracker hangs Tracker.** Diego: "trying to open the folder
   'running' will hang tracker.. what is the use of that folder from a user
   perspective?". Listing it is the registry's answer, and fine; Tracker
   then asks what each name is, and the namespace mounts `/Running/<name>`
   on that program's own endpoint and asks *it* - and every window
   registers its title there (`ui.lua`), so `/Running/Tracker` is Tracker,
   waiting for an answer from itself. Any program that did not answer would
   hang the asker the same way. **To do**: a name directly under a registry
   is answered by the registry - what it is, from the list - and never by
   the program it names; only a path *below* the name reaches the program.
   What `/Running` is for, as Diego asked: how one program finds another -
   `/Running/wm` is the window manager - and a person's view of what is
   running is Processes. **DONE the same evening** (`testing.md` 18.236),
   both halves - and a process's own name is answered in the process, so a
   window looking at itself cannot wait for itself. **And Tracker is for
   files**, Diego's answer to his own question: "tracker is for files",
   "not processes". `/Running`, `/Devices` and `/Network` are left out of
   Tracker's root, its System and the Open and Save window; the Terminal
   has them. **Still open**: a program busy elsewhere makes whoever asks it
   wait until its loop comes round, since a call has no deadline - a kernel
   change, for when it is felt.

6za. **WANTED on 27 September - a folder pinned to the sidebar, and a right
   click that offers what applies.** Diego, on the M700 with 0.10.174: "I
   should be able to pin home folders to the side panel below desktop as
   favorites for easy access", and "A context menu on right click should
   appear on the folder and give me options - pin to sidebar - compress -
   info (a new ui that displays basic info of the folder like size and
   amount of files, date modified, etc)". **What there is**: Places already
   holds a person's shortcuts, one file each in `/Home/Places`, drawn after
   Home and Desktop in the sidebar and in Tracker's pane - made by dragging a
   drive or a folder there (`/Kosmos/Libraries/places.lua`); a right click
   in Tracker does one thing where it does anything - the launcher editor on
   a launcher, the icon sizes on the empty space, a place taken out of the
   sidebar at once - and on a folder says "roms is not a launcher", the
   whole of Open, Edit, Rename, Cut, Copy, Paste, Select, Delete, Empty
   Trash and Refresh being in the `...` menu, the same whatever is
   selected. (This said the right click opened that menu; it was the `...`
   menu Diego had open, and the code says otherwise.) **So**: the menu offers what applies to what
   was clicked - a folder, a file, a launcher, the Trash, the empty space of
   a window - with, on a folder, **Pin to sidebar** (a place, below Desktop,
   and Unpin on one already there), **Compress** (6v) and **Info**; on a
   file, **Open with** (6z) as well. **Info is a new window**: the name, the
   kind, where it is, its size - a folder's counted through everything in
   it, with how many files and folders - when it was made and last changed,
   and what opens it. **Drawn first**, in one page with 6z's File types and
   6v's Compress and Extract, since they are the same menu - **DRAWN on 27
   September as `docs/rightclick.html`**, with seven questions for Diego
   under it, and nothing built until he has answered them.

   **AGREED the same evening - "1.yes, 2, yes, 3. yes, 4. yes, 5. ok, 6.
   yes, 7 ok"**, every one as the page recommends:
   1. a zip opens by extracting - beside it, into a folder named after it,
      which then opens; browsing inside a zip is later, if wanted;
   2. several things compress into `Archive.zip`, a taken name numbered as
      New folder numbers one;
   3. the work is a program of its own, `zip` and `unzip`, which Tracker
      starts and watches, with its progress and Stop in the window's foot;
   4. DEFLATE from miniz, vendored into the compress kit beside its
      inflater;
   5. the disk server is given the clock and stamps real dates, a step of
      its own before Info's Modified - no Created line;
   6. pins after Documents, Photos, Movies, Captures and Music (6w), in
      the order pinned - after Desktop until 6w makes those;
   7. an application declares what it opens in its header, `-- kosmos:
      opens mp4`; the default for a type is one setting, in Preferences'
      File types and in Info; Open with picks for that once only.

   **The order it is built in**, each step with its suite and control
   before the next: (a) the right click by what was pressed on, with Pin
   and Unpin, and Info without Modified - Tracker alone, Lua; (b) the disk
   server's clock, and Modified in Info; (c) 6z - the header, `binfs`
   reporting it, `filetypes` from the applications, Open with, File types
   in Preferences, Info's Opens with; (d) 6v - miniz, `zip` and `unzip`,
   Compress and Extract.
   **(a) DONE on 27 September** (`testing.md` 18.237): the right click by
   what it was pressed on, in the window and in the sidebar
   (`filemenu.lua`); Pin to sidebar and Unpin, pins in the order pinned;
   and Info, a window of its own (`info.lua`, counting with `tally.lua`)
   drawn to the page's measurements - Diego: "make sure we make them pixel
   perfect on kosmos". A menu item has a dim word on its right now (`hint`
   in `ui.lua`), which "Open ... Video" and "Delete ... to the Trash" are.
   **(b) DONE on 27 September** (`testing.md` 18.240): the disk server is
   handed the devices endpoint and stamps a write with the clock's date
   (`kfs.stamp`, `kfs.DATED`), and Info says Modified in local time.
   Written before, a file says no date rather than a wrong one. The devices
   protocol's client moved out of the namespace so the two share one copy
   of `devproto.h`'s layouts. **And Tracker could have its Modified column
   now** - it had none because there was no date to put in it; not asked
   for, so not built.
   **(c) DONE on 28 September** (`testing.md` 18.245) - 6z below.
   **(d) DONE on 28 September** (`testing.md` 18.246) - 6v below. **All four
   steps are done.**

6z. **WANTED on 27 September - what opens what, and a Preferences page for
   it.** Diego, on the M700 with 0.10.174, a film in his home refused -
   "magicword-clip.mp4: nothing claims a .mp4 file": "file associations with
   programs is nowhere to be found", "MP4 should be opened with video player
   for example", and "A preference panel should be added for this to be
   configurable as well for all file types and what programs handle those
   files". **What there is**: a short table in `/Kosmos/Libraries/filetypes.lua`
   - `lua`, `txt`, `md`, `png`, `pdf`, `html`, `mp3`, `wav` and launchers -
   written by hand, with nothing for `mp4`, `jpg`, a WAD or a ROM though
   Video, Photo, Doom and the Super Nintendo open them. **Proposed**: an
   application says what it opens in its own header, as it says its icon -
   `-- kosmos: opens mp4 mov` - the manifest being the header (6t); `binfs`
   reports it as it reports `needs`; `filetypes` gathers the answer from
   `/Kosmos/Apps`, and `/Home/Apps` once applications are installed there;
   and a person's choice for a type, where two applications open it, is kept
   in `/Home/Preferences`. **A Preferences page, "File types"**: every type
   something opens, the application that opens it, and the others that
   could. **Drawn first** (`CLAUDE.md`: an app is drawn before it is
   written) - the page, and Tracker's right-click "Open with" beside it
   (**drawn**, `docs/rightclick.html`, 6za; **agreed**, 6za's 7, built
   as its step c). The
   first step while it is drawn: `mp4` to Video and `jpg` to Photo in the
   table, so a film and a photograph open today - **DONE** (18.235).
   **DONE on 28 September** (`testing.md` 18.245), as 6za's step (c): each
   application says `-- kosmos: opens ...` - Play, a program, too - and
   `binfs` reports it; `filetypes` gathers the answer from `/Kosmos/Apps`
   and `/Kosmos/Programs` and the hand-written table is gone (it sent a
   `.wav` to Play, which plays films); the default for a type is the one in
   `/Kosmos/Apps` first, then the first by name, and a person's choice,
   kept in `/Home/Preferences/filetypes` only where it differs, wins while
   the program still opens the type. **Open with** in Tracker's right
   click is for that once; **Info's Opens with** and **Preferences' File
   types** set the one choice - a page with the drawing's groups, a type's
   two spellings sharing a row, a Find field, scrolling with the wheel.
   **What each declares is what it is the natural opener of**: the Editor
   opens `.txt`, `.lua` and `.conf`, and not `.md` or `.html` - with both,
   the first-by-name rule would have made it the default for a note and a
   page, which the Reader and the Browser open now. Edit is still there for
   any text. `/Home/Apps` joins the stores when applications live there.

6y. **FOUND on 27 September, on the M700 with 0.10.173 - a USB drive's
   folders would not open, and `/Home`'s partition read "Untitled".** Diego,
   with photographs: "I can't browse kosmos in tracker" - the stick's
   `KOSMOS` volume showed `EFI` and `boot` as grey files of 0 B - and the
   Drives window listed the 512 MB kfs partition as "Untitled", "not
   opened". **DONE the same evening** (`testing.md` 18.231). The first was
   the namespace: every protocol answers `getattr` with its attributes in
   `attrs`, and the drive protocol answered beside it, so `fs.getattr` gave
   nothing for anything on a USB drive and Tracker, which asks it of every
   entry, drew each as a file of 0 B - since `/Drives` arrived, and no test
   asked, because listing and reading were what they checked. The second:
   the drive server lists every partition and does not read kfs, and the
   one that is `/Home` is known by the GUID the machine was started with
   (`opt/kosmos/home`) - so the Drives window and Tracker's sidebar call it
   Home and open `/Home`.

6x. **WANTED, for later, on 27 September - recording the screen, as an
   application of its own** (Diego, the same evening: "screen recording app
   that stores videos as mp4"). Diego:
   "in the future I want screen recording capabilities in kosmos that will
   store mp4 video files in captures". A recording of what is on the screen,
   saved as an MP4 in `/Home/Captures` beside the camera's (6w). **What
   exists**: the Record Kit already writes H.264 in an MP4 from the camera's
   ring (6d 8f), timed by the counter as each frame is taken; what is new is
   where the frames come from - the window manager, which owns every pixel
   and already composes each frame into one surface - and their size, 1920
   by 1080 being nearly seven times the camera's 640 by 480 for an encoder
   that is software. **To decide when it comes**: how it is started and
   stopped (a key, as the screenshot shortcut will have, and something in
   the Deskbar that says it is recording), whether the whole screen or one
   window, and sound. Not before the renames and 6w. **The plan for the
   cost, agreed** ("Yes", 27 September, after asking whether the GPU could
   encode - not on these machines without a driver that does not exist,
   and not at all on a Pi 5; 4h): **encode only what changed.** The window
   manager already knows, every frame, which rectangles of the screen it
   drew; everything else is a block the encoder can mark as the same as
   before, which costs almost nothing - so a desktop with a moving pointer
   and one busy window records for the price of that window. SIMD in the
   encoder's inner loops (6l) and a smaller size or rate when the whole
   screen is not needed come after. **Chosen on 1 December 2026, and
   designed the same day** (Diego, offered four ways to film Kosmos on the
   M700 for the website: "Build the screen recorder"): `docs/screenrecord.md`
   (the feature set, the architecture, steps R1-R6), `docs/screenrecord.html`
   and `docs/screenrecord-architecture.png` - the window manager's `watch`
   lent to several at once, `record-screen` with no window below the
   desktop it films, the Record Kit taking BGRA, Super Shift 5 and a dot in
   the Deskbar. For Diego to agree before any of it is built.

6w. **WANTED on 27 September - Tracker's places for what a person keeps.**
   Diego: "tracker needs places like photos, documents, movies, captures,
   music", and "Captures is basically webcam video captures". So Places,
   after Home and Desktop: **Documents, Photos, Movies, Captures, Music** -
   each a folder in `/Home`, made the first time it is missing as Tracker
   makes `Desktop`, each with its own icon. And the applications agree with
   them: Camera saves its recordings in `Captures` (today `/home/videos`),
   Music opens `Music` first, Video `Movies`, the photo viewer `Photos`,
   and Cafesa3D's scenes and renders go in `Documents` (today `/home/Scenes`
   and `/home/Renders`). After `/Home` is spelled so (6s b), so they are made
   once under their own names; and `docs/drives.html`'s sidebar shows them
   first, as the drawing Places follows.
   **DONE on 28 September** (`testing.md` 18.247): `places.STANDARD` names
   the five once; any Tracker makes one it finds missing; the sidebar is
   Home, Desktop, the five, what was pinned, and the Trash last, as
   `docs/rightclick.html` orders it, with Lucide's `film` and `video` for
   Movies and Captures. The Camera records into Captures, Music and Video
   start in Music and Movies when they are there, and Cafesa3D keeps scenes
   and renders in Documents. The Open and Save window's sidebar is not
   changed yet.

6v. **WANTED on 27 September - Compress and Extract in Tracker, and zip in
   a kit.** Diego: "add a way to right click a file in tracker, open context
   menu, click 'compress' and it will Zip the file", "Same thing win
   uncompressing zip files", and "We need to have a zip compression kit
   added". So: **Compress** in the menu a right click opens on a file - or
   on several, or a folder - making a `.zip` beside it; **Extract** on a
   `.zip`, its contents into a folder beside it named after it; and the
   byte work in a kit, reached as `use("/kits/zip")` - or grown into the
   compress kit, whose name already says it - since DEFLATE, CRC-32 and a
   zip's headers are loops over bytes (`CLAUDE.md`'s question: yes).
   **What exists**: the compress kit *inflates* only - `inflate`,
   `inflate_into`, `inflated_size`, for PNG and PDF - so reading a zip is a
   container parser and a CRC away, and writing one needs a compressor this
   system does not have. **To decide first**: DEFLATE written here, or
   vendored - miniz is one file with a compressor, the inflater and zip
   reading and writing, and licences are no reason either way; the kit's
   name and its calls; what Tracker shows while a large file is being
   compressed, and where a name that is already taken goes. **Drawn before
   it is built**, as the menu and that progress are windows: the context
   menu with Compress and Extract, and the file that appears - **drawn**,
   `docs/rightclick.html` (6za), which proposes miniz, a program of its own
   for the work, and `Archive.zip` for several - **agreed on 27
   September** (6za's 1 to 4), and built as its step d.
   **DONE on 28 September** (`testing.md` 18.246). miniz 3.0.2 vendored as
   released (`runtime/upstream/miniz/`), built with only its deflater; the
   compress kit gains `deflate_into`, `crc32` and `copy_into`, over regions,
   and `inflate_into` a raw mode. The zip's structure is `zip.lua`'s:
   written whole and read whole, through regions where the filesystem has
   them and through strings where it does not; a file that does not shrink
   is stored; a name reaching outside the folder is refused before anything
   is written. `zip` and `unzip` are programs; Tracker starts them with a job
   file and watches the state beside it in its foot - words, a bar, Stop -
   and opening a zip extracts it into a new folder named after it and opens
   that, a single folder at the top of the archive being the one made.
   **Not yet**: the zip drawn shaded while it is being written (the drawing
   has it; the archive is written in one go at the end, so there is nothing
   to draw until then); ZIP64, for a file over 4 GB or more than 65,535
   things; and a file larger than memory, since both ends are whole.

6s. **ASKED on 27 September, for Diego to decide - applications in `/apps`.**
   Diego, reading `/lib/clock.lua` in the IDE: "I don't understand why
   clock.lua is in /lib as it is a bundled kosmos app", "Shouldn't they be on
   /apps ?". Two things in that. **A name clash**: `/lib/clock.lua` is the
   local-time library (the Deskbar's clock, Date & Time, Preferences, Camera
   use it) and has nothing to do with the Clock application; `/lib/blocks.lua`
   is block devices, not the Blocks game - worth renaming either way,
   `localtime.lua` and `blockdev.lua` say what they are. **And the split
   itself**: `/bin` serves 55 applications and 64 programs flat, while the
   tree already keeps them apart (`user/bin/apps/`, `user/bin/programs/`);
   Haiku keeps applications in `apps` and the command line in `bin`. What it
   touches: every `/bin/<app>.lua` - the Deskbar's menu and the launchers in
   `/home/Deskbar`, the startup list, `wm <name>`, Tracker, the tests and the
   documents - and a stick's `/home` needs its launchers rewritten once.
   Proposed, drawn first if agreed.

   **Diego widened it the same evening, BEING DISCUSSED - "let's think
   before doing anything"**: "All user things live on /home" - `/home/apps`
   for his apps, `/home/development`, `/home/preferences` - so that "Home
   should be portable to a drive and I could take my home dir anywhere to
   another kosmos machine and boot it with my personal stuff and
   preferences"; and the system under one root, `/kosmos` -
   `/kosmos/libraries`, `/kosmos/kits`, `/kosmos/kernel`,
   `/kosmos/programs`, `/kosmos/logs`. "But the user can change them so
   they don't need to be read only", "a user could create a new window
   manager and have that instead of our system one". It is `layout.md` §2's
   hard line between what the system ships and what a person makes, with
   his own applications inside `/home` and the system named for what it is.
   What was put to him, and not yet answered:
   - **you and this machine**: theme, fonts, keyboard, Deskbar, startup in
     `/home/preferences`; a screen's scale, the network card, the power
     button, the sound card in `/kosmos/settings`, so a home carried from
     the ThinkPad does not bring its 14-inch scale to the M700; and a home
     found at boot by what it is, on any drive, rather than by a GUID;
   - **`/kosmos` as two layers**: the system as shipped, from the image,
     checksummed and never written; and the person's changes on top,
     shadowing a file without losing it - a listing is what was changed,
     deleting a file undoes it, and a boot choice "the system as shipped"
     starts without the layer when a changed window manager does not come
     up. Haiku's non-packaged folders over its read-only packages;
   - **writable is not writable by everything**: an application is handed
     `/kosmos` read-only, the IDE the writable one - what a launcher
     grants, the per-launcher permissions not yet built;
   - **what stays fixed**: the C - kernel, servers, drivers, kits - has no
     compiler on the machine, so it is read there and replaced by an
     image; everything in Lua can change; what runs before the disk is
     found always comes from the image;
   - **the names**: `use("/lib/...")` in a few hundred places, once; and
     `/kosmos/apps`, `/kosmos/servers`, `/kosmos/drivers` and the assets,
     which the list did not have. Before 6e, so the tutorial teaches the
     final names.
   Asked: whether his changes to the system travel with his home (leaned
   to: the layer inside `/home`) or stay with the machine; `/kosmos/apps`;
   how "the system as shipped" is chosen at boot; and a drawing first.

   **Diego again**: "things like doom, quake, snes, etc should all be
   'home' things, nothing of that should be a kosmos bundled app as they
   are vendored in"; "/home is all that the user has", "/kosmos is all the
   system ships", "the /home folder contains installed apps, games,
   documents, photos, etc", "so it should travel with the user"; and "i am
   not sure about the paradigm of changing the wm.lua for instance and the
   system loading the user one instead of the system bundled. it might
   create confussino on which one is being loaded?" - "help me decide by
   reasoning pros and cons". Put to him: **the games are C** compiled into
   the image, and Kosmos cannot load a program from a file (the ELF loader
   is on the wishlist), so a Lua application can live in `/home` today and
   one with C in it only once there is a loader - until then they stay in
   a MEGA image or wait. And three ways to change the system: **a copy
   that hides the shipped one** (no extra step; two files answer to one
   name and a stale copy hides an update - his worry); **editing `/kosmos`
   itself** (one file a name; the shipped one lost, updates clash, no
   "as shipped"); and **choosing** - `/kosmos` exactly what shipped and
   read only, a copy in `/home` with its own path, named in one place ("the
   desktop is `/home/system/wm.lua`"), what runs always the file named and
   shown in Processes' file column, "as shipped" one entry removed, and init
   taking it out itself when a replacement fails. **Recommended: choosing.**
   Asked: that; the games until the loader; and a drawing of the two trees.

   **Diego's answers, the same evening**: "no decision made yet on this,
   lets skip for now being able to change the shiped system"; "i want to go
   ahead and make the elf loader so we can start shipping a really usable
   system with games on /home"; and yes to the drawing. So: **AGREED** -
   `/home` is everything a person has and travels, `/kosmos` everything the
   system ships; **AGREED - the ELF loader** (below, 6t), so an application
   with C in it is installed into `/home` rather than compiled into the
   image, and Doom, Quake and the Super Nintendo leave the image for
   `/home`; **the two trees drawn first**, before anything moves - and the
   drawing is not a mockup to throw away: "the tree drawn of the
   directoryes serve as part of the documentation for kosmos", so it is a
   page in `docs/` kept true as the layout changes; and changing the
   shipped system **set aside**, undecided.

   **Drawn as `docs/layout.html`, and answered**: "browser and video are
   system shipped, not user apps"; a game's files in **`/Home/Games`**, apart
   from the game - **replaced the same night**: everything of a game is in
   its own folder (6t); "proposed names ok but should start with Uppercase (Kits,
   Libraries, Home, Deskbar)"; and "/home and /kosmos could live in
   different drives in the future ... for now assume the /home is in the
   boot drive as /kosmos". He added "Our fs is not case sensitive so it wont
   affect anything" - **it is**: `kfs` compares a name exactly
   (`e.name == name`) and so does the namespace's prefix match, and only
   the FAT and exFAT reader ignores case. Asked: case-insensitive and
   case-preserving, as a Mac is, or every path typed as it is named; and
   `/Dev`, `/Drives`, `/App` and `/Temporary` for what is outside both.
   **Diego: "yes case insensitive, it doesnet make sense to have case
   sensitiveness in this day and age"** - so every name is found whatever
   its case and keeps the case it was given, in `kfs`, the namespace and
   every server that holds names. The four outside both, not yet answered.
   **Case-insensitive names DONE the same night** (`testing.md` 18.228,
   `design.md` 8.3c): the namespace, `kfs`, the disk's index, `ramfs`,
   `binfs`, `/app`, the devices, the drives and `use`'s cache fold a name
   to find it and keep it as given; `mv`, `files.move` and Tracker's rename
   let a name be respelled.
   **And his focus, the same night**: "i do want to focus on having an
   elegant and easy way to understand where things go and are placed in as
   sytem, as i believes systems should be self explanatory in their
   structure of files and directorues". So the layout page opens with
   **the root, whole** - seven names, each a plain word: `/Kosmos`,
   `/Home`, and proposed for the rest `/Devices` (`/dev`), `/Drives`,
   `/Network` (`/net`), `/Running` (`/app`, which beside two `Apps`
   folders reads as applications) and `/Temporary` (`/ramfs`); `/system`
   and `/user`, which the disk is made with and almost nothing reads, go.
   **Diego: "yes, those five names are good, go ahead"** - AGREED. The
   renames, each a step with the whole gate behind it, so a fault points at
   one name: **(a)** the five beside the trees, `/dev` to `/Devices`,
   `/drives` to `/Drives`, `/net` to `/Network`, `/app` to `/Running`,
   `/ramfs` to `/Temporary` - **DONE the same evening** (`testing.md`
   18.229), and `sys.pack` no longer bounded by a message; **(b)** `/home` to `/Home` - only its case, so
   every `/home/...` already written, and the partition on a stick, go on
   working; **DONE the same evening** (18.230), **(c)** the `/Kosmos` tree - (c1) `/lib` to `/Kosmos/Libraries`,
   `/kits` to `/Kosmos/Kits` - **DONE** (18.232) - (c2) `/bin` split into `/Kosmos/Apps` and
   `/Kosmos/Programs` - **DONE** (18.233), `/system/themes` to `/Kosmos/Themes` (Diego: "Themes
   in /Kosmos/Themes, yes"), `/system` and `/user` gone - **DONE** (18.234), a look somebody adds in `/Home/Themes` - in `/Home/Preferences/Themes` since 13 October, below; `/Kosmos/Themes`, the looks as files, **DONE** (18.235); **(d)** the dotfiles at
   the top of `/home` into `/Home/Preferences`; **(e)** `layout.md`, the
   layout in words, rewritten to the agreed root - it still describes the
   plan before it, with `/tmp` and `/system/libraries`. **(e) DONE on 28
   September**: the seven names, `/Kosmos`'s six folders and `/Home`'s as
   `layout.html` draws them, what a Terminal and an installed game are
   handed, what is real and what waits on the loader, and the order left.
   **(d) DONE on 28 September** (`testing.md` 18.248): eleven preferences -
   the look, the clock, the keyboard, the power button, what starts at
   login, the Terminal's, Tracker's, Log View's, Music's, the network's and
   the IDE's - live in `/Home/Preferences/<name>`, and the shell makes the
   folder and moves any it finds at the top of `/Home` there once, as it
   starts. The filesystem's own dotfiles (`.super`), the IDE's working
   copies and a benchmark's results are not preferences and stay.

6u. **AGREED on 27 September - one scrollbar, everywhere.** Diego, seeing
   the IDE's thin one: "Why scrollbars here look flat and in other apps look
   different?", and then "Let's just have 1 scrollbars style go all the os".
   Three things made them differ: the look (a pill in Plex and Endeavour, a
   trough with a raised thumb and arrows in Classic and Studio), the height
   (in those two a bar under 60 pixels drops its arrows), and the browser,
   which draws its own. So one scrollbar in every look, at every height and
   in every application, the browser's through the kit. Asked: the pill or
   the trough with arrows. **Diego: "pill"** - the flat one, in every look.
   **DONE the same day** (`testing.md` 18.225): the kit draws the pill and
   nothing else, the browser the same, and the arrows went with the trough.

6t. **AGREED on 27 September - the ELF loader: a program loaded from a
   file.** Diego: "i want to go ahead and make the elf loader so we can
   start shipping a really usable system with games on /home". Every
   process is the one image today, entered at a role (`layout.md` §4), so a
   program with C in it has to be compiled in: that is why Doom, Quake and
   the Super Nintendo are in the MEGA image and why nobody else's
   application could be installed at all. A loader lets a program be a file
   - an ELF of its own, statically linked against the runtime, read from
   `/home` and spawned as a process - and it arrives with the question
   `per-launcher-permissions` is waiting on: what a program may reach, when
   the build no longer vouched for it. Written as a document before it is
   built, as `threads.md` was, in steps each with its suite; the layout it
   installs into is 6s's drawing. **Written as `docs/elf.md`** the same
   day: an installed program is an image of its own beside its Lua, named
   by `-- kosmos: image`, an ELF read and checked in userland, copied by the
   kernel. **Step 1 DONE** (`testing.md` 18.221): `SYS_SPAWN_IMAGE`, a
   process from an image in a region, the kernel's own copy of it. **Step 3
   DONE** (18.222), ahead of 2, which waited for Diego's word on ELF - given
   the same evening, "ELF copied yes", with `-- kosmos: image`: a
   program's image is the system's objects and its kit, a link and not a
   build - the kits leaving the system are weak in `sys_user.c`. **Step 2
   DONE** (18.223): the reader, `user/init/elfimage.c`, refusing twenty-three
   ways and reading the system's own ELF into exactly `objcopy`'s bytes on
   both boards - once the ELF said which segment is code, which it did not.
   **Step 4 DONE** (18.224): a program naming `-- kosmos: image` runs in
   that image, from the prompt and from anything that launches it.
   **What an application is, AGREED the same night** (`elf.md`, "Decided";
   README): one folder holding everything of it - its Lua, its ELF, what
   it plays, its settings and saves; there is no `/Home/Games`, which
   replaces the answer above that a game's files live apart from it; its C
   is not a kit, so there is no `/kits/doom`; and it leaves nothing
   anywhere else - "i want to be able to delete an app and all that the app
   brought,its gone". **Answered, "1 yes, 2 yes, 3 yes"**: its Lua reaches
   its own C as `use("doom.elf")` and its own Lua files as `use("menu.lua")`;
   the manifest is the program's `-- kosmos:` header and the program is the
   file named after its folder; the applications Kosmos ships keep their
   settings in `/Home/Preferences`. **Not enforced, for now**: handing an
   installed application only its own folder, a capability the disk's
   server would hold, was proposed and set aside - "we need to use the
   systme first before enforcing things that limit the usage". Later, when
   using it says so. **Step 5 DONE for Doom on 28 September** (18.249):
   Doom left the system's image for `/Home/Apps/Doom` - `doom.lua`, its own
   `doom.elf` linked by `make apps` against the lean userland, and the WAD
   beside them; `use("doom.elf")`; found by name at the prompt and by `wm`;
   listed in the Deskbar and in File types from the folder, with nothing
   registered; the stick's `/Home` built with it; and `DOOM` gone as a
   build variable. **Next in this line**: Quake and the Super Nintendo the
   same way, and an application's image without the system's files in it -
   Doom's is 17.8 MB stripped, most of it binfs's content that it never
   serves.

6r. **FOUND and DONE on 27 September - every application in the Deskbar had
   the same icon** (`testing.md` 18.217). Diego, with a picture of the Deskbar: "there is a bug on the
   deskbar", "all the app icons look the same, not the real app icon as it
   should be". Each application declares its icon (`-- kosmos: icon`, since
   0.10.28), and the Deskbar showed the generic one for Music, Tracker,
   Calculator, Preferences, Terminal and the rest. **The cause**: the window
   manager knew a window's program only when it had launched it, remembered
   for the next window to open, so a window started any other way had
   none, and the Deskbar's four launches at login overwrote each other.
   Each window says the file it runs now.

6q. **FOUND on 27 September - the Deskbar's focus check fails now and then.**
   **Two of the three DONE the same day** (`testing.md` 18.219): the
   minimised window read from the frame the press drew, and Large icons
   from a picture still being drawn - both now wait for what they check.
   The Control-W Tab reading below is the one still open.
   `arm-display-3` stopped a gate on "after Control-W Tab moved the focus to
   clock, the Deskbar's buttons ... show the focus where it was", and passed
   when run alone - as it has at least twice before (26 September, and the
   gate after the Lucide icons). The check exists to catch the Deskbar
   painting from a window list asked for before the move, so a failure that
   comes and goes is either that fault still happening now and then or the
   check reading a frame a moment early. Which one, found by measuring - the
   Deskbar's own log of the list it drew from, beside the focus line - and
   then fixed where it is, so the gate stops depending on a rerun.
   **And a second, the same night**: `arm-display-4`'s "Large icons was
   chosen from the desktop's menu and the first column did not get taller"
   - waiting 20 s with the gate's 46 suites running beside it, and passing
   alone, 79 checks. The same question: the desktop slow to answer a menu
   under load, or the check deciding before it could.
   **Answered and DONE the same night** (`testing.md` 18.230): the check.
   It pressed the menu's row a fixed second after the right press that
   opens the menu, and under the gate Tracker took longer to open it, so the
   press landed on the bare desktop and chose nothing - twice in three gates
   after the renames. It waits for the menu to be on the screen now. The
   Control-W Tab reading is the one still open.
   **And once more, differently**: the column had grown and a name was read
   mid-drawing, because "still" was two identical pictures a third of a
   second apart; it is the same picture for a second and a half now.
   **Again on 6 October**, the first gate at nine suites at once
   (`testing.md` 18.419): "Large icons ... did not get taller - its last row
   of ink is still about 417", 52 s into the suite and 82 s into the gate,
   passing alone twice after. **The failed run's log was lost** - the reruns
   wrote over `build/gate/arm-display-4.log` - so which of the two it was,
   the menu not opened or the desktop slow to redraw, is not known. Next
   time: copy the suite's log and its serial log before anything runs again
   (`keep-the-failing-binary`), then read whether the menu was on the
   screen when the row was pressed.

6p. **DONE on 26 September - Monitor updates every half second, second or
   two.** Diego, with a photograph of the window: "monitor needs an option
   to update every 0.5 sec, 1 sec and 2 sec", "you can add the 3 dot menu
   option and add those options". So a `...` in Monitor's header, after the
   legend, with the three and a mark on the one in use; the rows and the
   history both move at it - a column a sample - and the heading over the
   history says the span that makes, the last thirty seconds, minute or two
   minutes, with the caption under it saying the pace. A second a sample to
   start with, every time: a choice about one window is that window's, as a
   Terminal's text size is (`settings.lua`). **And a fault found on the way**:
   the window kit ticks once a second since the clock's comment was
   corrected, and Monitor still counted two ticks to a column - so its "last
   minute" was two, under a caption saying a column a second.

6o. **DONE on 26 September - one set of line icons for every button bar: Lucide.**
   Diego, looking at the IDE's drawing: "we should look for a set of icons
   that match that of the mockup in the save, open, copy, etc button bar",
   "in gray with transparent background that can be used in many apps in
   kosmos". The way they are carried already exists: `tools/lineicons.py`
   renders SVGs at the four sizes the desktop's scale asks for and keeps only
   their coverage, which `gc:line_icon` paints grey or in the accent in any
   look. What is missing is a set - Kosmos has 26 icons, drawn by hand from
   the mockups. Three open ones, Lucide (ISC), Tabler (MIT) and Phosphor's
   light weight (MIT), are laid side by side in the IDE's bar in
   `docs/icon-sets.html`, Lucide proposed; the chosen one is vendored at a
   pinned commit, its licence beside it, and replaces the 26 so no window
   mixes two hands. Before the IDE's button bar is built (6n step 2).
   **Diego: "Lucide it is."** Built the same night (`testing.md` 18.205):
   Lucide 1.48.0's 1,854 SVGs vendored unmodified in `assets/icons/lucide/`
   with its licence; `tools/lineicons.py` renders the 39 Kosmos uses - the 26
   under their old names, so no caller changed, and New, Open, Save, Save
   all, Undo, Redo, Run, Stop, Debug, Copy, Paste, Cut and Settings for
   button bars - at 15, 19, 23 and 30 pixels. An icon more is a line in its
   list. **Still drawn by hand**: the mockups that set the old ones -
   `apps.html`, `preferences.html`, `tracker2.html` - which show them until
   each window is next drawn.

6n. **AGREED on 26 September - a Lua editor and IDE of Kosmos's own.** Diego:
   "i want to remove lxedit as we are going to crate our own LUA development
   editor and ide". Lite XL, the ported editor, left the tree the same day
   (1 above, `testing.md` 18.204). The IDE is the place Lua for Kosmos is
   written: programs, apps and libraries, with what the system already
   knows about them - `/lib`, the kits, `use` and `sys` - at hand, and
   running what is being written. **Drawn before it is written**, as every
   app is (`docs/`), and **built as a component first**: Cafesa3D's script
   panel (4l, AGREED) wants the same editor inside a window of its own, so
   the editing - text, the cursor, selection, undo, colouring Lua - is one
   piece both use rather than two with two sets of bugs. **Agreed by Diego
   the same night**, component and all; the IDE's drawing comes before
   Cafesa3D's scripting is built.
   **What he asked of it, the same night**, with a screenshot of ZeroBrane
   Studio: "i love the script editor in cafesa so we should base our Lua IDE
   (Kosmos IDE) in the same idea. I like a plain IDE with a tree source tree
   view, a nice editor with suggestions and auto completion. a simple button
   bar with main things like run, stop, and more like ZeroBrane Studio", "it
   should be able to launch lua scripts from there", "syntax coloring and
   check is expected with LUA Lint or something else", "first lets mockup the
   editor as we do with all the apps". So: **Kosmos IDE** - a source tree, an
   editor that suggests and completes, a button bar with Run and Stop at its
   centre, Lua coloured and checked as it is written, and any script run
   from it. **Drawn first**: `docs/kosmos-ide.html`.
   **Diego, the same night: "the mockup is perfect!!!"**, and the page's six
   questions answered: **luacheck**, taught Kosmos's names, checks it; a
   run's output goes to the **Output panel**; the window is **an ordinary
   one - resized, minimised, maximised as needed**, not opened maximised,
   which settles that it is built from the kit's widgets, since only a kit
   window can be resized; it **follows the look chosen in Preferences**; it
   opens on **the last project opened**; and **debugging is a later step of
   its own**.
   **The steps, each used and tested before the next**:
   0. **DONE on 26 September - the keys the editor needs, which a kit
      window has never had** (found reading for step 1; `testing.md`
      18.207). The board turns a key that
      is not a character into an escape sequence and every reader of the
      stream - the kit's decoder, the console's line editor, `edit.lua` -
      takes a sequence to be three bytes, so `ESC [ 5 ~` (Page Up, Page
      Down and Delete are four) loses its `5` and types its `~`. Shift and
      Control are consumed at the board, so Shift with an arrow is an arrow
      and Control with anything but a letter says nothing: no selecting
      from the keyboard, no Ctrl+/, Ctrl+Space or Ctrl+Enter. And `rawkey`
      cannot stand in, because the window manager posts a pass's characters
      before its transitions, so a Shift pressed in the same pass as the
      arrow arrives after it. So: **the modifier travels inside the key's
      own sequence**, as Super's already does - xterm's `ESC [ 1 ; m A` for
      a modified arrow, Home, End, the page keys and Delete, `ESC [ Z` for
      Shift+Tab, F1 to F12, and `ESC [ c ; m u` for Control with a key that
      is not a letter - and **every reader takes a whole sequence**,
      parameters and all, keeping what it knows and dropping the rest
      rather than typing it. The kit hands a widget one number per key:
      the key's own code, with Shift, Alt and Control added as named
      multiples, read back with `ui.keyparts`.
   1. **DONE on 27 September - the editor component** - the kit's
      `ui.editor` grown: selection, undo, Lua coloured by a tokenizer, line
      numbers, the current line and marked lines. Tested on the Mac, where
      the kit's Lua runs (`testing.md` 18.208): `/lib/textbuf.lua` holds the
      text and its undo, `/lib/lualex.lua` colours it, and `ui.editor` is
      the view, plain or `code = "lua"`.
   2. **DONE on 27 September - the window** - the tree (`ui.tree`), the
      file tabs, the editor, the panel below and the button bar; opening,
      saving, the last project (`testing.md` 18.209). `wm ide`, `wm
      ide:<folder>` or `wm ide:<file>`; `/home/.ide` remembers the project,
      its files and the one in front. Kosmos's `/bin`, `/lib` and kits are
      in the tree, read only. Run, Stop and Check are drawn and disabled
      until steps 3 and 4; Ctrl+W twice closes a tab, the window manager
      keeping the first.
   3. **DONE on 27 September - Run and Stop** - the file as its own
      process, whose `print` the Output panel receives as a Terminal does,
      by serving the console's protocol; its end and its exit code said
      (`testing.md` 18.210). Run as it is on the screen, from `/ramfs/.ide`,
      the scratch path turned back into the file's in what it says; an
      error's line marked and a click away. Stop found `SYS_WAIT` losing a
      killed child's end; fixed in the kernel.
   4. **DONE on 27 September - checking** - Lua's own parser as you type,
      then luacheck, vendored, given the names a Kosmos program has
      (`tools/luaglobals.py`'s list) (`testing.md` 18.211). luacheck 1.2.0
      is in `runtime/upstream/luacheck/`, unmodified, carried as
      `/lib/luacheck/` and run by `/lib/lint.lua` in an environment of its
      own; `io` and the rest read "a Kosmos program has no io; files are
      fs". The parser a moment after typing stops, luacheck on open, save
      and F7; Problems lists them, with a count on its tab. The host's
      parse-only `tools/luacheck.c` is `tools/luaparse.c`. **Left for
      step 5**: the drawing's third kind, a name a library does not have -
      `ui.slidr` - which is asked of the library the way suggestions are.
   5. **DONE on 27 September - suggestions** - names read from the
      libraries `use` returned, with the comment above each as its
      documentation (`testing.md` 18.212). `/lib/libdoc.lua` reads a
      library's source, never runs it: after `ui.` the names `ui.lua`
      defines, after `win:` a window's methods, `sys`, `fs` and `gfx` from
      the running tables, a kit's names from its table; Ctrl+Space for a
      plain word. And the drawing's third check, left from step 4: a name a
      library has not got, `ui.slidr`, an error "ui has no slidr - did you
      mean slider?", asked of the library.
   6. **Cafesa3D's Script panel**, on the same component (4l) - which is
      most of 4l's scripting, in parts, each gated: **6a DONE on 27
      September** - the window manager's drawing commands in `/lib/paint.lua`,
      and `ui.paint_view`, so a window that owns its pixels can draw a kit
      widget - the IDE's editor - into them; **6b DONE on 27 September** - the
      panel, Shift F4, beside the view, the keys and the pointer to the
      editor, and Run in an environment of Lua's own with a budget of
      instructions (`sys.budget`) that stops a loop without end in about
      five seconds under emulation (`testing.md` 18.214); **6c DONE on 27
      September** - the scene: `scene.box{...}` and the other seven shapes,
      `scene.light`, `scene.camera`, `scene.world` and `scene.find`, by the
      Properties tabs' names and held to their bounds, a wrong name or
      value refused on its line with nothing made; nothing changes until
      the script has finished, then all of it as one undo step, replacing
      what the last Run made and never what was made by hand; the sample is
      the drawing's staircase (`testing.md` 18.215); **6d DONE on 27
      September** (`testing.md` 18.216) - scripts saved with
      the scene - and with them which script made each object, so a Run
      after opening the file still replaces the right ones; **Open
      .lua...** and **Save .lua...** in the panel's title strip, for a
      script on its own; and the Outliner grouping a script's objects
      under its name, as drawn - **and scrolling**, found while 6c was
      gated: the Outliner stops at Properties and has no wheel, so of the
      staircase's twenty-six objects the last dozen could not be reached
      from it at all. And a fault 6d's suite found in the window manager:
      a key's release went to whichever window had the focus by then, so
      after Ctrl O's panel closed, Cafesa3D still held Ctrl and Z was Ctrl Z
      - a release goes where its press went now; **6e the tutorial's lessons** (item 7), which is what
      6e became on 27 September. Diego: "We don't need the house car and
      plane as scripts for now", "6e does need the tutorial lessons for the
      ide" - so the samples stay the glTF files `tools/cafesa3d_samples.py`
      writes, and step 6 ends with the IDE's first project.
   7. **WANTED on 27 September, from using 0.10.172 - three things the
      IDE is missing.** Diego, with a photograph of the IDE on `ui.lua`:
      "the ide is missing a scrollbar to see where we are on the file";
      "we need a way to increase font size like we have in the terminal
      app"; and "it also needs a ide wide search field to find files easily
      by name or part of name". So: the editor's scrollbar - where the view
      is in the file, and dragged to go there; the text larger and smaller
      as Terminal's is, remembered as Terminal's is; and a field that finds
      a file anywhere in the project by any part of its name, and opens it.
      And "the ide looks great!". **The scrollbar and the text size DONE
      the same day** (`testing.md` 18.220): the kit's own scrollbar in
      every `ui.editor`, and Larger, Smaller and Actual size in the IDE's
      dots and on Ctrl = and Ctrl -. **Find a file drawn** in
      `docs/kosmos-ide.html` - a field where Tracker keeps its Search, Ctrl
      P, the matches under it with where each lives and what it is - and
      built once Diego has seen it. **Diego: "yes"**, as drawn. **DONE the
      same day** (`testing.md` 18.227): every file the tree reaches - the
      project, `/bin`, `/lib` - whose name has what is typed, whatever its
      case; the names beginning with it first and the shorter before the
      longer; where each lives and whether it is an application, a program,
      a library or yours; Enter opens, Up and Down choose, Escape closes.
      **And two faults from the same evening, DONE the same day**
      (`testing.md` 18.218): "I can't run things like bench.lua from the ide
      as it says ramfs is full" - every Run went through a copy in `/ramfs`,
      whose files hold 16 KB, so an unchanged file runs from where it is now
      and a changed one's copy goes to `/home/.ide-run`; and "I can't run
      simple apps like clock.lua in the m700" - the file was `/lib/clock.lua`,
      the local-time library, which builds a table and ends, so a library
      says so before it runs.
   Later: debugging.

6m. **DONE on 26 September - Processes shows each process's threads.** Diego,
   with a photograph of the window: "processes need a threads column to
   tell how many threads a process is running". The header already says
   "30 threads (7 in the kernel)" for the machine; a column says it for each
   row, beside priority and core - so a program with workers (Cafesa3D
   rendering on four) is visible as one. The kernel's `proc_info` is where
   the count comes from; drawn in `docs/apps.html` first, as the window was.
   **And two more columns, the same night**: "a column that shows what is
   the process executable file with its path if available", "so i can tell
   if doom is running where is running from", "like the whole path and file
   name"; and "what privilege is running in", "like EL0, EL1", "that helps
   identify kernel and user ring privileges". So: **file** - the whole path
   of the Lua file a process runs, `/bin/doom.lua`, said by the process as
   it names itself and kept by the kernel as a label it does not read, as
   it keeps the name; a process built into the image has no file and says
   so - and **privilege**, the processor's level: EL0 for every process and
   EL1 for the kernel on AArch64, ring 3 and ring 0 on x86-64, from what
   `/dev/cpu` says the kernel runs at. And the header's "in the kernel"
   count, which took one thread a process for granted, from the real ones.
   **And sorted by any of them**: "i want to be able to sort by any of the
   columns", "right now is just by busiest and id" - the two orders the
   `...` menu held. A heading is the control: pressed, the list sorts by
   its column, the way the column starts - a cost the most first, a word
   from the top - and pressed again it turns round, with an arrow beside
   the heading in use. A row with nothing in the column goes last either
   way, and ties go by id so equal rows keep still.

6l. **ASKED on 25 September - SIMD wherever it pays.** Diego: "are you
   using simd and vector instructions where possible?" Not yet where it
   matters most: Kosmos's own pixel loops are NEON and SSE2 (`yuv.c`,
   18.180), but FFmpeg is built with `--disable-asm`, so H.264's motion
   compensation, transforms, deblocking and prediction and AAC's filterbanks
   and SBR run as C, vectorised only as far as GCC manages alone at `-O3`.
   FFmpeg ships hand-written NEON for exactly those. **AArch64 first**: its
   `.S` files assemble with this toolchain, `tools/ffmpeg_vendor.py`
   configures with `--enable-neon` and takes them into the closure, and
   `test_h264` and `test_aac` say whether a single sample moved - measured
   in the Video app's overlay before and after. **x86-64 next**, Diego
   asking the same day "Generic c for x86 why? Avx is not possible?" - it
   is, in three steps: `nasm`, the assembler FFmpeg's x86 SIMD is written
   for, into the toolchain, and FFmpeg's SSE2 to SSE4 paths, which the
   kernel's `fxsave` already preserves; then **the kernel saving AVX
   state** - `xsave`/`xrstor` on the lazy FP path, CR4.OSXSAVE and XCR0 -
   without which a program's 256-bit registers are overwritten whenever
   another process runs (**done in 0.11.325**, for the LLM Kit: the switch
   is XSAVE with AVX in XCR0 where the processor has it, `testing.md`
   18.720); then AVX and AVX2.
   **Left from that step: a guest's AVX.** `arch/x86_64/vcpu.c` still keeps
   a guest's and the VMM thread's FP with `fxsave64`, which keeps no upper
   halves, and does not handle a guest's `xsetbv`. A Sandboxes guest using
   AVX would leave its upper halves in the VMM thread's registers. XSAVE
   there, and XCR0 switched at entry and exit, when a guest asks for AVX. MathLab (4k) needs the second
   step too. An aligned allocator was the first thing either needed:
   `posix_memalign` and `aligned_alloc` in `malloc.c` (18.186).
   **And a failed VM entry told apart** (the review, `docs/cleanup.md`
   175): bit 31 of the exit reason, `EXIT_FAILED_ENTRY` in `vcpu.c`, is
   defined and never tested, so a guest whose entry the processor refused
   reaches the monitor as an ordinary trap with the same basic reason. Its
   own exit kind, and the monitor saying the guest could not be started.

6k. **FOUND on 24 September - a film reads each sample with a round trip
   of its own.** The Video app's overlay on Diego's clip under QEMU: 5.3 ms
   to read a frame and 5.0 ms to decode it. `video.lua` asks the disk
   server for one sample at a time, a few kilobytes, through `fs.read_into`;
   reading ahead a second of film into a ring would make most frames cost
   no round trip at all. QEMU's numbers, so the ThinkPad decides whether it
   matters - but it is the larger half of a frame here.

6j. **DONE on 13 October (0.11.210)** - a process's image, heap and stack
   are given a page at a time on first touch, and `_start` no longer
   zeroes `.bss`: the M700's desktop 682 -> 524 MB with a 256 MB sandbox
   running, a C server 5816 -> 16 KB (`testing.md` 18.604). **FOUND on 24
   September - every process pays for FFmpeg's empty tables.** The userland image's writable half went from 0.80 to 1.57 MB
   with the H.264 Kit, and to **2.79 MB with AAC** (25 September): `.bss`
   is inside the image here, and a process's writable half is a copy of it
   (`process_create`), so every process on the desktop - about twenty-five
   - carries 2 MB of zeros, tables the two decoders fill on first use, 693
   KB of them one table (`film_grain_db`, `h274.c`) that is filled only for
   a film with film grain. **About 50 MB**, nearly all of it in processes
   that will never play a film. **The fix is the kernel's, not FFmpeg's**:
   `.bss` as zero pages on demand, which would make every port's tables -
   Doom's too - free until touched. Not built; **now the largest memory
   cost in the image**, and worth doing before the next port.

6i. **DONE on 24 September (0.10.160) - the drivers' band.** Diego: "Do 6i yes". The USB
   driver runs at NORMAL and the desktop at DISPLAY, so a busy desktop holds
   it off its core: on the camera's first runs that overflowed QEMU's 32 ms
   of camera and dropped Transfer Events. On the ThinkPad the same driver is
   the USB mouse, which `sched.h` puts at INPUT. The proposal is the display
   band for a process holding device authority, as the audio server has;
   `process.c` says why a band above that is not safe yet. **Built**:
   `process_grant_devices` sets it, so `xhci`, `e1000`, `powerbutton` and
   `backlight` run at DISPLAY; the camera check reads the USB driver's band
   at the prompt (18.176).

6h. **AGREED on 24 September - Monitor with 8, 10 or 16 cores.** "6h yes as
   well". **Drawn** the same evening in `docs/apps.html` - Monitor at 8, 16
   and 32 cores - for Diego to change before it is built. And Diego the
   same evening: "Cores start at 1, not 0" - done in 0.10.160 in Monitor,
   Cores and Processes, and in the drawings (`ui.md` 16.23). Diego: "what
   happens when i have 8 or 10 cores? does the app shows one graph per core
   up to 10? smaller graphs?" It does: two across up to four cores, four
   across above, a row a core in the list - 777 tall at 8, 987 at 10 and
   1393 at 16, so the ThinkPad's 8 do not fit 1280x720 and 16 fit nothing.
   The proposal, to be drawn in `docs/apps.html` first: the list in two
   columns above four cores, the window never taller than the screen, and
   past about sixteen a choice of one graph a core or one for all.

6g. **DONE on 24 September (0.10.161) - Processes says what a process is.** Diego:
   "isnt the e1000 a driver, not a server? i see it as a server in the
   process viewer". `procs.lua` takes a kind from a program in `/bin` of the
   same name and calls everything else a server, under a comment saying
   every driver is in the kernel - untrue since the power button's. So
   `xhci`, `e1000` and `backlight` read "server", and the drives *server*
   reads "app", after the Drives app. The kind should come from what init
   started, not from a name. **Built**: the kernel reports a process's
   parent and its device authority (`proc_info.parent`, `owns` 16), and
   `/lib/prockind.lua` reads a driver from the one and a server from init
   being the other; the rest from `/bin` (18.177).

6f. **DONE on 24 September (0.10.159) - Tracker's icon view names like the Finder's.**
   Diego: "the name of files is being broken into 2 lines where it could it
   in 1 line", "make the space for the file name wider like macos does".
   `Deskbar` wraps as `Deskb` / `ar` in a column no wider than its tile. A
   name gets a column wider than its icon, breaks only between words, and a
   long one is shortened in the middle, as the Finder's two lines are.
   **Built**: a name is measured in the face's pixels, not counted in its
   widest glyph, which gave "Deskbar" five characters' room for sixty pixels;
   it breaks after a space, `-` or `_`, or before the extension; a second line
   too long is shortened in the middle with its end kept ("Recordi...M.mov");
   and the cell is the icon with 40 either side and never under 112 - 112 at
   Small and Medium, 144 at Large (18.175). The Finder's "Screen Recording"
   on one line is a smaller face than this system's 18.

6e. **DONE on 24 September (0.10.154) - the three title bar buttons in
   macOS's order.** Diego: "the windows bar close, maximize and minimize
   buttons are incorect oder", "from left to right: green - maximixze,
   yellow - minimize, red - close". `OUT.SLOT` in `wm.lua` is the order, and
   the drawing and the press both read it.

6d. **AGREED on 24 September - a camera, and an app that shows it live.**
   Diego: "now work on a simple camera capture app", "I have a logitech
   camera connected to the mac mini", "i want to have a simple app that
   shows the live feed of the camera". The camera is an HD Pro Webcam C920
   (046d:08e5, USB 2.0 high speed, USB Video Class, YUY2 and MJPEG).
   - **Kosmos drives it over USB itself**, Diego's choice between that and
     frames sent from the Mac over the network: isochronous IN transfers
     in the xHCI driver, a USB Video Class driver beside the mouse, the
     stick and the Ethernet adapter, frames in a region the app maps
     (control by message, data by shared memory), and the app. The same
     driver is what the ThinkPad's built-in camera and the C920 on the
     M700 need.
   - **Under QEMU on the Mac, QEMU runs as root for it.** macOS keeps the
     camera for its own driver and only root may take it away: a libusb
     program here was refused both interfaces (`LIBUSB_ERROR_ACCESS`), and
     QEMU's passthrough is refused the same way. So the live test is
     started with `sudo`, by Diego; everything that can be held without
     the camera is held on the Mac and in the gate.
   - **Drawn first**, as every app is: `docs/camera.html`.
   - **And a Record button**, Diego the same afternoon: "for the camera
     app, expect a record option as well to save the video stream into a
     mp4 file". Into `/home/videos`, as an MP4 the video player opens.
   - **Decided by Diego the same evening**, on the drawing: mirrored by
     default *with a choice* in the window's menu ("yes but put an option
     to mirror or not"); the size as a dropdown of what the camera offers;
     the recording **H.264** ("as all modern video players are h264") -
     lieff's `minih264e`, beside the `minimp3` already vendored, with his
     `minimp4` to write the file; and the rest of the drawing as it is
     ("yes is perfect").
   - The steps, in `usb.md` §11 as they land: **8a built** - the camera's
     descriptors read and its formats known (on the Mac, from the C920's
     own bytes, `testing.md` 18.169); **8b-8e built** on 24 September -
     the stream, `/dev/camera`, and the Camera app on a test pattern on
     both boards (18.170), the real C920 waiting for `sudo sh
     tools/camera.sh`;
     8b isochronous IN in the xHCI driver; 8c the stream negotiated and
     frames put together; 8d `/dev/camera` and its region; 8e the app; 8f recording.
   - **8f built on 24 September** (0.10.163): Record and Stop, and R, into
     `/home/videos` as H.264 in an MP4 - the Record Kit, `minih264e` and
     `minimp4` vendored, the conversion vectorised (`usb.md` §11 8f,
     `testing.md` 18.179). The video player opens it once it decodes H.264
     (4e); its reader already reads it.
   - **8e live on 24 September** (0.10.158): the C920 through `tools/camera.sh`
     as root, on QEMU's x86 machine - 640 x 480 at 30 frames a second for
     minutes on end, and every other size Diego chose. It took three fixes
     it found (`usb.md` §11): the lease counted on looking rather than on
     frames taken; a TD whose Transfer Event QEMU dropped put back rather
     than lost; and QEMU's xHCI scheduled by Frame ID.
   - **8f needs kfs to take a file over a megabyte.** Every block a write
     changed went through the 1 MB journal; decided the same evening, by
     Diego - journal only metadata (`design.md` 8.3b). **Built** the same
     night, 0.10.162: a file's bytes written once, outside the journal, and
     the disk server's megabyte gone (18.178). Then the encoder:
     `minih264e` and `minimp4`, downloaded and pinned (b0baea7 and
     5a212a1, CC0), and a YUY2-to-I420 loop written vectorised.

6c. **WANTED on 24 September - Preferences on a 1280x720 screen.** Seen
   while checking the `v0.10.153` release image at that size: the window is
   680 tall and runs off the bottom of a 720 screen under the Deskbar, and
   the Wallpaper row's note is clipped to "or a picture in /hom" beside its
   dropdown. A window should fit the screen it opens on, and a note should
   wrap or shorten rather than lose its last letters.

5zz. **DONE on 24 September (0.10.152, 0.10.153) - three sizes, from using it in QEMU.**
   - **The Deskbar square.** "i want to remove the rounded borders in the
     top bar in the deskbar, just remove the rounded borders as i dont see
     it a good idea anymore". Both roundings go: the strip's top two
     corners, cut in black to follow a Mac display's curve, and the four
     pixels off each task button and the Kosmos end. The windows carry the
     curve now, and the bar is the edge of the screen. Done in 0.10.152.
   - **A window's corner two pixels tighter.** "the rounded borders of apps
     the can be have a smaller radius, perhaps a couple of px less":
     `theme.metrics.corner` 12 to 10, and the drawings' `.win` with it.
     Done in 0.10.152.
   - **The ui face up a size.** "i thing we still need to push the regular
     font up a point or two as toy see items in menus look small compared
     to the height of the selection". The rows grew to 32 in 0.10.149 and
     the face stayed at 16, so a menu's highlight was twice its letters.
     `ui` and `heading` are 18 in every look, the size of `text`. Done in
     0.10.153 - and looking at a menu at the new size found its corners
     dark: the compositor had never rounded a menu, and the kit had just
     stopped filling a flat control's square. Menus are rounded as windows
     are now, with their line on the same arc.

5zy. **DONE on 24 September (0.10.152) - Tracker's search as a field that is
   always there.** Diego, with Finder beside it: "lets add search textbox as
   the screenshot to make search widely and easy in files". A rounded field
   at the header's right with the magnifier inside it and "Search" in it
   until something is typed - Tracker's queries unchanged, `kind:note` and
   all - where 0.10.150 had a magnifier that turned the sidebar's head into
   a field. The field is the kit's (`ui.field` with an icon), so any window
   can have one.

5zx. **DONE on 24 September (0.10.154) - Monitor with history, kernel time and
   user time.** Diego, with macOS's CPU History beside Monitor: "the
   monitor app needds some historical graph data like we have on mac os",
   "its good to have the current usage but historical graph data is also
   required and also havint the kernel and user space times is great in red
   and green".
   - **The kernel counts the two apart.** `sys.cpuload` says idle and busy
     per core; busy becomes kernel and user, charged on each tick by what
     the tick interrupted - EL1 or EL0 here, ring 0 or 3 on the PC - which
     the trap already knows. Held by a guest test: a spinning process's
     core is mostly user, and one looping on a system call is mostly kernel.
   - **Monitor draws a panel a core**, a column a sample, the user part
     green and the kernel part red under it, as macOS draws it, with the
     numbers now above - drawn in `docs/apps.html` on 24 September: a
     row a core with its two parts in the bar, and under the card a minute
     of history a core, a column a second, on a dark panel. Built the same
     day, when Diego said he was "still seeing the old cpu monitoring app
     without the history".
   - **What was built differs from the plan above in one place, and it was
     measured.** The tick cannot tell kernel time from user time here: the
     kernel runs with interrupts masked, so a tick due inside a system call
     is taken on the way back to EL0 and looks like user code - 200,000
     `yield`s read as all user. So the kernel measures the split with the
     counter at each crossing between a thread's code and itself
     (`thread_time_enter`, `thread_time_return`, `time_cross`), and
     `sys.cpuload` carries `user_counter` and `kernel_counter` beside the
     ticks. `testing.md` 18.168.

5zw. **AGREED on 24 September - the pixel loops, measured and vectorised
   where it pays.** Diego, after the shadow went 27 times faster: "wouldnt
   it be good to go through our code that does things repeatedly in lua or
   c that can be recoded in a SIMD way ... there are some loops in our
   window manager, etc that do a lot of multiply and math operations that
   caan be parallelized into SIMD instructions?"

   Yes, and in the shadow's order: **measure, then move the loop into a
   file of its own, hold it on the host to what it replaces, and time
   both.** The candidates are the graphics kit's per-pixel loops - `blend`
   (source-over, every icon and every translucent thing), `stretch` with
   `smooth` (Photo, and every window at a scale other than 100),
   `text` (a glyph's coverage over what is behind it), `tint` (every line
   icon), `fill_round`/`frame_round` and `blit_round` (every control and
   every window's corners). `blit` and `fill` are row copies and fills the
   compiler already turns into wide stores. The window manager's Lua
   decides what is drawn and where; it computes no pixel, so what it costs
   is `frames`' question (a pass's time by stage), asked first.
   `testing.md` gets a row per loop with its speed before and after.
   - **Diego asked again on 24 September, of the camera**: "are you using
     simd or vector arithmetic when possible on new code?" It was not: the
     YUY2 conversion every camera frame goes through compiled to no vector
     instruction at all. **Done in 0.10.156**: NEON, 16 pixels a pass, and
     SSE2, 8, bit for bit with the scalar loop - 0.373 to 0.093 ms a
     640x480 frame on the Mac, 4.0x (`testing.md` 18.171). The payload copy
     beside it was measured and left: 0.022 ms a frame, faster than the
     Mac's own `memcpy`, because a payload lands word-aligned.
   - **The rule from here**: a loop over every pixel of every frame, or
     every sample of every period, is written with its vector path from
     the start, the scalar one kept as its specification and its host test
     built for both architectures (Rosetta runs the x86-64 one on the Mac).

5zv. **DONE on 24 September (0.10.152) - the scroll wheel.** Diego: "add scrollwheel
   mouse suppor to tracker and apps so i can scroll a list of files in
   tracker without going to the scrollbars all the time". Nothing in the
   system reads a wheel today, from the drivers up. So, in order:
   - **The drivers**: virtio-input's `REL_WHEEL` under QEMU, the PS/2
     IntelliMouse fourth byte and a USB mouse's wheel byte on the PC - each
     adding to one count the board reports beside the position.
   - **The kernel's pointer record** carries the count, as it carries the
     buttons.
   - **The window manager** turns it into a `wheel` event for the window
     under the pointer - the pointer, not the focus, as every desktop does.
   - **The kit**: a list, a tree, a text view and an editor scroll by three
     rows a notch; Tracker's rows and icons, Log View, Processes and the
     browser the same.
   - **A check**: the display harness sends a wheel notch through QEMU's
     input and watches a list move.

5zu. **DONE on 24 September (0.10.151) - shadows fast enough to drag
   with** (`testing.md` 18.165: 27 times faster whole, and a drag's small
   rectangles no longer pay for the whole shadow). Diego:
   "the drop shadow makes the entire UI unsable because of the slowness when
   dragging windows and else, can we make drop shadows faster with a C
   function and SIMD usage?" The shadow is C already (`gfx.c`'s `shadow`),
   so the question is what it does per pixel and how often; measured first,
   then the falloff computed once per size rather than per pixel per frame,
   and the blend over runs of one alpha - which is where SIMD pays.

5zt. **DONE on 24 September (0.10.150) - Tracker's body as
   `docs/tracker2.html` draws it, not only its header** (`testing.md`
   18.164). Diego, with a photograph of 0.10.149's
   Tracker: "The fonts look small here", "Make sure they are pixel perfect
   it's the mockups". Measured at one pixel to one, the file names are the
   drawing's size - 12.5 there, 16 here, the same em - and what is not the
   drawing is everything round them: its sidebar is "Files" over a list of
   places at 13.5 with an icon each (Home, Recent, Trash; Documents, Music,
   Pictures; the drives), the header spans the file pane only, and the list
   and icons sit on the page with no box round them. Tracker still draws
   the old tree - Places, System, Drives - at 12.5 in a framed well, and
   the list in another.

   So: the sidebar is `ui.sidebar`'s, as Preferences' is, with the
   drawing's side header (search, "Files", menu); the places are the
   drawing's, and a place made by a drop joins them; the file pane loses
   its frame; the icon view is the drawing's grid. The display harness's
   places phase drops on a row and clicks a place by position, so Tracker
   says where they are, as it already says where View is.

5zs. **AGREED on 24 September - every window with controls wears the
   header.** Diego: "All window bars should look like the new style", and
   "Isn't that a window manager thing? Or is a per-app styling?" Both, and
   the split is the answer: the title bar - the name, the three coloured
   buttons, and since 5zr the frame - is the window manager's and every
   window has it the same; the 46-pixel header under it is `ui.header`,
   one kit widget, which each application has to be moved onto.

   **Wearing it on 24 September (0.10.149)**: Cores, Drives, Editor, the
   widget gallery, the launcher editor, Log View, Mixer, Network, Photo,
   Processes, Reader, Scheduler, Terminal, Tracker, Video, Web Server - and
   Preferences, which draws the same header from its own drawing.

   **Still to move**: Monitor, Music, This Machine, About, Date & Time,
   Startup, Shortcuts, the PDF viewer, Sysbench, Launchpad, Paint and the
   browser - each drawn into `docs/apps.html` first where it has no
   drawing. **Not to move**: the games, the GL demos and the Calculator,
   which are canvases whose drawings have no header, and the Deskbar and
   the desktop, which are not windows a person reads.

5zo. **WANTED on 23 September - the half that is still the old look.**
   Diego, on the M700 running 0.10.146: *"I have the feeling we have a half
   baked UI now with old parts and new parts"*. He is right, and it is
   worth being exact about the count rather than agreeing vaguely.

   **Six applications have the header** (`ui.md` 16.20): Tracker,
   Preferences, Processes, Terminal, Editor, Photo, Log View.

   **Eleven have buttons where they were put, and no header**: Calculator,
   Cores, Drives, the widget gallery, the launcher editor, Mixer, Network,
   Reader, Scheduler, Video, Web Server. Each is one to three buttons, and
   each is a small conversion of the kind 0.10.145 did five of.

   **The rest have no chrome at all** and mostly want none - the demos, the
   clock, a full-window canvas like Paint or the solar system. Those are
   *finished*, not unconverted, and saying so is half of answering the
   feeling.

   **And two windows now do the same job**, which is the sharpest instance
   of it: **Appearance** sets the look, the wallpaper and the scale, and so
   does Preferences' first page. One of them should go, and the answer is
   almost certainly that Appearance folds into Preferences - it was the
   place looks lived before there was a place for everything.

   The order that makes the feeling go away fastest is probably: fold
   Appearance in, then the eleven, cheapest first.

5zn. **WANTED on 23 September - take `ui.menubar` out.** Nothing in the
   system opens a menu bar any more (5zj). The kit's `ui.menubar` has no
   callers at all, and the window manager's `strips` has one: the display
   harness's direct-window phase.

   The work is to decide whether a window that draws its own pixels should
   be able to ask for a band the manager paints - which is what `strips` is
   for and what a game or a video player would want a menu in - and then to
   delete whichever half the answer says is not needed, with the harness
   phase going with it or staying.

   **Not done with the look, on purpose.** Deleting a widget while five
   applications are changing shape is two changes in one commit, and the
   second one is the kind that is only noticed when something that used to
   work does not.

5zl. **WANTED on 23 September - what running it in QEMU asked for.** Diego,
   after `make qemu`:

   - **"i can already tell the drop shadows are super expensive so put them
     in an optional appearance menu option"** - and the same for the rounded
     corners. Both are settings now, through the `theme` request the window
     manager already takes, and **the shadow is off until asked for**. He is
     right about the cost and where it comes from is worth writing down: a
     shadow is a band of about `2 * spread * (w + h)` pixels and every one
     is a distance and an alpha blend, redrawn whenever anything under it
     changes - some thirty-eight thousand a frame for an 800x520 window
     against a blit that is a memcpy. Under TCG that is felt at once and on
     the ThinkPad it is not, which is exactly why it is a setting and not a
     number somebody picked.
   - **"the rounded corners need anti aliasing as well"** - they have it
     since 0.10.140 and a ten-times zoom of the build he ran shows the ramp.
     What is true is that a radius of eight with a one-pixel band still
     reads hard at 1:1. The answer is a larger radius, which is now his to
     set rather than mine to guess.
   - **"i would like the close, minimize and maximize buttons to be placed
     in the right side of the bar like windows does"** - done. This was
     BeOS's split, close alone at the left, and the argument for it was
     real: close is the irreversible one and a window's width between it and
     the two harmless ones means a slip hides a window instead of ending it.
     What outweighs it is thirty years of hands aiming at the right, and
     `ui.md` 16.8b is the rule this follows rather than breaks - copy a
     decision about *behaviour*, decide one about *shape* fresh.
   - **"the endeavor theme uses flat shading and our theme uses bevels in
     the deskbar and else, lets use flat shading like the mockups"** - done.
     `flat = yes` is a token a look may carry, and it is the only one that
     is not a colour. `gc:raised` and `gc:sunken` draw one hairline where
     they drew two edges, the window manager's tab controls do the same, and
     `theme.chrome` returns one colour twice so the title bar's gradient
     becomes a fill.

     **It is a look's property rather than a setting**, because it is not a
     preference about bevels - it is what makes Endeavour itself. The four
     before it are dimensional on purpose: a bevel is how a 1995 desktop
     said "this is a control", and copying that decision is what Classic is
     for.

     Three display phases had to be told, and all three were the buttons
     moving rather than the shading: a greyed maximise glyph sampled 20 in
     from the right edge is 42 in now, and a minimise click two slots from
     the edge is three.

   - **"the window tab font is really small if you compare it with the
     mockups"** (0.10.146) - and it was, by two sizes and a narrower face.
     `font.title` was Plex Sans **Condensed at 14** in all five looks while
     everything else was Plex Sans at 16, so the Deskbar drew a window's
     name noticeably larger than the window's own tab did.

     **Both reasons for the old value had expired.** It was 14 because
     widgets were 14 when it was written, and they went to 16 on the
     ThinkPad on 22 September - "fonts look smaller than on qemu" - without
     it following; and it was *condensed* because a tab used to be only as
     wide as its title, so a long name had to be squeezed. Since 0.10.141
     `tabs.width` is the window's full width, so the condensed face was
     buying nothing at all. `docs/desktop.html` draws the title in the
     body's own family at a shade *larger* than a button's label.

     Now `ibmplexsans 16`, in the five looks and in the kit's defaults, so
     a title, a Deskbar button and a window's own controls are one size.
     `test_theme.lua` and two places in the display harness held the old
     pair and were moved with it - which is what made this a five-line
     change rather than a one-line one, and is the point of holding faces
     in a test at all.

     **The follow-up it leaves** (`testing.md` 18.160): every one of those
     checks compares a role to a *number*, so a table with the wrong number
     in it passes. What would have caught the original drift - widgets
     moving to 16 while the title stayed at 14 - is a check comparing the
     roles to each other: **no chrome role is smaller than `ui`**. Small,
     and worth writing the next time a face moves.

5zm. **A spawn refused after the desktop has been up a while.** Diego, 23
   September, with a desktop five minutes old and several windows: `wm
   preferences` answered `wm: no process`, which is `init.lua`'s message for
   `sys.spawn` returning nothing. The same command on a fresh boot of the
   same image starts it.

   Twenty-two of 512 processes were in use, so it is not the pool. **The
   suspicion is contiguous memory**: a process wants its image, its heap and
   its stack as runs, and `pmm_alloc_contiguous` needs a run rather than
   pages. A desktop that has opened and closed windows for five minutes is
   exactly how a bitmap gets holes in it.

   If that is what it is, it is not about Preferences and every application
   would stop starting at the same moment - which is the thing to check
   first, and the reason this is its own item rather than a note on 5zh.

5zj-a. **The original entry - the whole desktop in the new language.**
   Diego, on seeing Tracker rebuilt: "the new design tracker is amazing! how
   would the entire kosmos desktop look with that design language and style?
   can you mockup the desktop, at least 5 of the most used apps like
   processes, editor, preferences, scheduler, paint. photo viewer, music
   player, terminal".

   A mockup of the desktop and the applications together, in one page, so
   the language can be judged as a *system* rather than a window at a time -
   which is the thing a screenshot of one application cannot show and the
   reason this is worth drawing before any of it is built.

   What it has to settle is not colour, which 5zk does, but **shape**: what
   a window with a list in it looks like, what one with a canvas looks like,
   what one with a single field looks like, and where each puts the two or
   three controls it needs. Tracker and Preferences each answered that for
   themselves; a page with eight windows on it is where they have to agree.

5zk. **DONE on 23 September - a look called Endeavour.** Diego: "can we
   make a new theme called endeavor and has the same colors and asthetics as
   the screenshots i uploaded from linux".

   A fifth look beside Plex, Plex Night, Classic and Studio (`roadmap.md`
   5y), taking the palette from the GNOME screenshots he sent: a white view
   on a very light ground, a hairline rather than a border, one blue accent
   carrying both the selection and the focus, near-black text with a grey
   second level, and a title bar that is part of the window rather than a
   coloured tab above it.

   **A look is a palette and it is allowed to be** - `theme.tokens` is
   twenty-odd names and `themes.lua` is where the four live, so this is a
   table rather than a project. What it is *not* allowed to do is change
   behaviour: a flatter surface is a shading decision and `beos.md` has
   always said those are ours to make fresh, while replicants, the Deskbar
   and the right button reaching the application are how the desktop works
   (5zi).

   **The one thing to watch is the tab.** Since 0.10.112 one token carries
   the focused title bar, the Deskbar and a scrollbar's thumb, so a look
   whose title bar is nearly white makes all three nearly white - and a
   Deskbar that cannot be told from the desktop is a Deskbar nobody can
   find. Whether that token splits is the decision this look forces.

5zg. **WANTED on 23 September - Tracker, simpler.** Diego, with a screenshot
   of GNOME's Files beside it: "lets redesign the tracker. right now is too
   complicated. i want to simplify it like the one in the image."

   What the screenshot has that Tracker does not: one toolbar instead of a
   menu bar and a toolbar, a sidebar of *places* with no tree and no
   disclosure triangles, a path shown as a single breadcrumb button rather
   than a trail of segments, and a grid of large folder icons with the name
   under each and nothing else - no columns, no attributes, no sort header
   until you ask for one. Search is an icon, not a field. The window has no
   tab and no border.

   **Not a skin.** Half of that is removal rather than restyling, and
   removal is the part to get right: Tracker's queries, its attribute
   columns and its several view modes are real features that exist because
   they were wanted, and a redesign that deletes them to look like a
   photograph is a worse program that photographs well. The thing to find is
   which of them earn their place in the *default* view and which can be one
   press away.

   **DONE on 23 September**, mockup agreed and built. Diego, seeing it run:
   "the new design tracker is amazing!" The columns stay, on his call.

   **Mockup: `docs/tracker2.html`.**
   Two views - icons and list - and the second half of the page is what was
   *not* removed, because that is the part worth agreeing before any code.

   **Nothing is deleted; six things move one press away.** A menu bar of
   three menus, a toolbar with a permanent search field, a trail of every
   path segment and a status line become a header bar: back, forward, one
   breadcrumb button that opens the whole trail, a new-folder icon, a view
   toggle and a `...` menu. Search is the magnifier in the sidebar's header
   and turns that header into the field. The status line appears only when
   something is selected.

   **The queries stay exactly as they are.** `kind:note` is Tracker's own
   idea and the thing it has that a file manager usually does not - it is a
   feature rather than chrome, and simplifying a window is not a reason to
   lose one. What changes is that the field is a press away.

   **The one open question is the columns.** The list view has Name, Size
   and Kind and the screenshot that started this has no list view at all.
   The mockup keeps it, and keeps the header that sorts, because a file
   manager with no way to see a size is one you leave to answer a question -
   but it is sixty lines and they are the sixty this is otherwise about
   removing. Diego's call.

5zh. **WANTED on 23 September - Preferences: one place to configure Kosmos.**
   Diego, with GNOME's Settings beside it: "i want to create a preferences
   app like the one attached where we will put all the settings of the
   kosmos system in one place divided by category or part. very simple. one
   place to configure all kosmos."

   Today the settings are scattered by accident rather than by design:
   Appearance owns the look and the wallpaper, the Deskbar owns its own
   height and its launchers, Tracker owns icon sizes and sort order,
   Terminal and Log View own their text size, the volume keys own the
   mixer, and several things - the scale, `smp=N`, `video=WxH`, `irq=pic` -
   are boot options with no window at all.

   **A list of categories on the left, one page of rows on the right**, as
   the screenshot has it: Displays, Sound, Power, Appearance, Apps,
   Network, Keyboard. Each row is a control with its own label and a short
   line under it saying what it does.

   **The open question was where the settings live**, and the survey
   answered it on 23 September: **neither a server nor a second format.**
   Every settings file in Kosmos is already the same thing - a Lua table
   written with `fs.write` and read back with `fs.read`, through the
   system's own serialiser. There is no second format to copy because there
   is only one, and there is nothing for a server to own that a file does
   not already own.

   What is missing is a **schema**: which file, which key, what kind of
   thing it is, and one line saying what it does. Preferences renders from
   that list and every app goes on reading its own file exactly as it does
   now. That list is the work, and it is where the care goes.

   **And the finding the survey turned up**: `opt/kosmos/smp`, `video=WxH`
   and `irq=pic` can only be set by rebuilding a stick or editing a line on
   one. A machine you can only configure by rebuilding it is the thing this
   app exists to end, so they are in it, marked as needing a restart.

   **The rule for what is not here**: a setting that belongs to one window
   stays in that window. A Terminal's text size is a property of *that*
   Terminal and lives in its View menu; Preferences sets what a new one
   starts at. If changing it should change one window, it is not here.

   **Mockup drawn and agreed on 23 September: `docs/preferences.html`.**
   Diego's four answers: the desktop's icons and the Deskbar fold into
   Appearance, leaving **nine** categories, "because they are what the
   machine looks like"; the accent stays Kosmos blue - "Perfect with kosmos
   blue and I love the look, we might replicate it all over the system";
   Startup is a list of toggles; About lives inside System.

   **"We might replicate it all over the system" is the important one**, and
   it turns 5zi from a wish into a direction: this window is the first thing
   drawn in the quieter surface, so what it settles - the grouped rows in a
   rounded card, the sidebar with no tree, one accent, a header of a title
   and two icons - is what the rest would follow. Worth building it as
   widgets in the kit rather than as drawing inside one application.

   **DONE on 23 September.** `user/lib/settings.lua` is the list,
   `user/bin/apps/preferences.lua` the window, and `ui.switch` and
   `ui.dropdown` are new in the kit rather than drawing inside one
   application - because of Diego's "we might replicate it all over the
   system". The dropdown opens the window's own menu, which needed the root
   view to point back at its window: `win:add` places children under `root`
   and the chain stopped there, so nothing could reach the window from
   inside until a widget wanted to draw outside itself.

   Checked in two places and for two different reasons: the list on this Mac
   (`tools/test_settings.lua`, 106) because it is arithmetic over a table,
   and the window in the display harness (`preferences`) because the one
   thing a list cannot tell you is whether the page follows the sidebar.
   `testing.md` 18.157.

   **Not in it yet**: the Deskbar's launchers, the clock and the processor
   meter, which the mockup shows and which have no settings file to read -
   they are the Deskbar's own folder. Sound's volume, the backlight and the
   network's address are rows without controls for the same reason: they
   live behind a server rather than in a file, and each needs a message
   rather than a key. Shown rather than hidden, which is the rule the boot
   options set - and each of those rows says **"Not yet"** on its right
   since 0.10.147, because a row with a label and a blank beside it is a
   row that looks broken rather than one that is unfinished, and a person
   cannot tell those apart by looking.

   **0.10.147 - it wrote files and changed nothing, which is what it felt
   like.** Diego, on the ThinkCentre M700: *"I have the feeling we have a
   half baked UI now with old parts and new parts like the preferences pane
   that is usable but does nothing to the system"*. He was right, and there
   were four separate faults under that one sentence:

   - **`control_for`'s dropdown never applied anything.** The switch called
     `live` and the dropdown did not, so *every choice in the window* - the
     look above all - stored a value and returned.
   - **And the look could not have been applied by that code anyway.**
     `live` sent one *field* in a `theme` request, which is right for
     `corner` and `shadow` and wrong for a palette: a look is a resolved
     colour table and a set of faces, which is what `appearance.lua` builds
     before it sends. An apply is a function per setting now, keyed by the
     setting's own `key`, so there is no second list to keep in step - the
     look, the scale and the wallpaper apply through the same requests the
     Appearance panel uses, and a setting with no entry is one that
     genuinely waits for a restart.
   - **The window manager said nothing when a palette landed**, so the log
     could not tell a look that was chosen from one that was never sent.
     `handlers.theme` prints the window and desktop colours now.
   - **The sidebar could not be reached from the keyboard at all.**
     `win:add(page)` came before `win:add(side)`, and `root:focusables()`
     walks the tree in the order things were added - so the first control
     to receive a key was the Theme dropdown and the *navigation* of the
     window was last. Worse, arrowing the sidebar moved a highlight and
     changed nothing: `ui.list` fires `on_select` on Enter. It has an
     opt-in `arrows_choose` now, which the sidebar sets, because a list
     that *is* navigation should change the page as you look down it.

   **The display harness believed the opposite and had for weeks.** Its
   Preferences phase says in its own words that "the sidebar is the first
   focusable thing in the window, so Down moves it" - and neither half was
   true. The phase passed anyway, which is the part worth keeping: a check
   whose premise is false can still be green, and the only reason this one
   was ever looked at was Diego saying the window felt dead. `testing.md`
   18.161.

5zi. **WANTED on 23 September - a simpler look, and what it costs.** Diego:
   "i want to adopt an aesthetic similar to the screenshots attached, which
   is simpler and more designed towards simplicity."

   The screenshots are GNOME's Adwaita: flat light surfaces, one blue
   accent, rounded corners on windows and on grouped rows, generous
   whitespace, almost no borders, and chrome that disappears - a header bar
   holding a title and two or three icons, and nothing else.

   **This sits against the BeOS lineage, and that is worth saying out loud
   rather than discovering halfway through.** `beos.md` and `ui.md` §16.8b
   record the position this system took: copy a decision about *behaviour*,
   decide a decision about *shading* fresh. So a flatter, quieter surface is
   entirely allowed - it is a shading decision, and Diego's to make. What
   would be a different kind of change is anything that follows from it
   about behaviour: replicants, the Deskbar as a tab strip, a title bar you
   can drag a window by anywhere along, the right button reaching the
   application. Those are BeOS decisions about how the desktop *works* and
   they are not what a screenshot is asking for.

   So: the four looks (`roadmap.md` 5y) are where this lands - a fifth look,
   or a rework of Plex - and `theme.lua`'s tokens are already the right
   shape for it, since 0.10.112 put the tab colour and the accent on one
   token. What needs deciding is how far the *metrics* go: Adwaita's
   whitespace is much larger than this system's, and a layout that is fixed
   (5x) has to grow rather than be worked around.

5ze. **DONE on 23 September - drivers in a directory of their own, by device
   type.** Diego, looking at the tree: "i see the servers living in the same
   tree as drivers... shouldnt drivers have their on directory sorted by
   device type? drivers/net/e1000.c... right now is all in 1 single directory
   with servers and drivers which might be confusing as this grows".

   He is right, and `user/servers/` had reached 28 files holding two kinds of
   thing. **The rule for which is which is his, and it is one line**: *a
   driver drives hardware.* Asked whether `drives.c` was one, since it is
   about USB sticks: "drives.c is a server then, not a driver, a driver
   drives hardware". So `/drives` serves a namespace out of FAT that
   something else read off the wire, and it stays; `e1000`, `xhci`,
   `backlight` and `powerbutton` each own a piece of silicon, and they move.

   **Why they were together, and why that was not wrong.** `drivers.md` §3
   argues a driver here is not special: an ordinary EL0 process with an
   endpoint, on the same three primitives as anything else, and
   `glossary.md`'s test - *a kit is code you run, a server is someone you
   ask* - is one a driver passes. The flat directory was that argument made
   visible, and the argument still holds. What it missed is that a category
   being true does not make it a good directory: the tree is read by people
   looking for something, and "everything at EL0 with an endpoint" is not
   what anybody is looking for.

       user/drivers/net/e1000.c, e1000_decode.c/h
       user/drivers/usb/xhci.c, usb_decode.c/h, pad_decode.c/h,
                                storage_decode.c/h
       user/drivers/display/backlight.c, backlight_decode.c/h
       user/drivers/power/powerbutton.c

   Two of those hold one driver each, which is the point rather than an
   accident: a GPU driver has a place to go, and so does a battery.

   `say.c` moves to `user/lib/`, because it is neither. It is how a process
   that was not given the console reports anyway - four drivers use it and so
   does `drives`, which is exactly the shape of a library.

5zf. **WANTED on 23 September - an app on the disk, with its parts.** Diego,
   after `user/kits/doom/` moved into `user/bin/apps/doom/`: "we shouldnt be
   compiling all these app specific code in the kernel build but it should
   live as part of the disk drive as apps that contain all the assets to run.
   correct?"

   **Correct as a direction, and `layout.md`'s table has said so for
   months** - "programs and applications: inside the kernel image, served
   from `/bin`; to change it: write them to the disk at build time". The
   image is where everything lives because there was no disk when it was
   written. There is one now.

   **But the two halves of an app cost very different things, and the
   difference is the whole of this item.**

   - **Lua and assets can go to disk now.** `/bin` is served by `binfs` out
     of a blob the build makes; making it serve a directory on `/home` or a
     second partition instead is a filesystem read and a namespace mount.
     Nothing new has to exist. This is what `layout.md` has been describing.
   - **C cannot.** `doom_kosmos.c` is compiled into `init.elf`, and this
     system has **no dynamic linking** - `design.md` §10 records hot reload
     being withdrawn partly for that reason. There is no loader that can
     take code off a disk and put it in a running process, and the principle
     against precompiled Lua bytecode says exactly why one would need care:
     a loader that verifies nothing is arbitrary execution.

   **So the real question underneath is: what is an app, as a thing the
   machine runs?** Today it is Lua, interpreted by a process that was spawned
   with a role number, out of one ELF that contains every role and every
   engine. An app with its own C has to become one of:

   1. **Its own ELF, spawned as a process.** The kernel already spawns
      processes; what does not exist is reading a second binary off a disk
      and starting it. That is an ELF loader at EL0 and a `spawn` that takes
      bytes rather than a role - a well-shaped piece of work, and the one
      that makes Kosmos a system you can *install a program on* rather than
      rebuild.
   2. **Dynamic linking**, which is more machinery for less: relocations, a
      symbol table, and a verifier, to end up where (1) already is.

   (1) is the answer, and it is large enough to be its own milestone rather
   than a line here. It also arrives with a question this project has not had
   to answer yet - what an app is *permitted*, when it is no longer something
   the build vouched for - and `per-launcher-permissions` is waiting on the
   same ground.

   **Nothing blocks on it.** The image is 24 MB and a stick is 704; Doom in
   the image costs nothing anybody is short of. What it buys is not space, it
   is the difference between a system that is rebuilt and a system that is
   used.

   Until then the directory layout is the part that was free, and it is done:
   an app that has parts owns a directory holding them
   (`user/bin/apps/doom/`), so when the bundle becomes real the bundle is
   already what is on disk.

5zd. **WANTED on 22 September - the ThinkCentre M700, and what it needs.**
   Diego: "i have some fantastic news.. i bought a lenovo thinkcentre m700
   mini pc and kosmos boots!! it works!". A 10J0/S1CK00, a 6th-generation
   Core i7 with HD Graphics 530, and **Kosmos came up on it first time** -
   the second real machine, and the first that is not the ThinkPad.

   What it needs, in the order it was found:

   - **5zd-a. DONE on 22 September - the largest mode the firmware has**
     (`boot.md` 3b, `testing.md` 18.153). Diego: "lets go with as much as possible as currently the
     monitor supports 3440x1440 and it already worked under linux in the
     same lenovo m700". It comes up at 800x600, which is the firmware's mode
     when nothing asks for another. The loader picks a mode through UEFI's
     Graphics Output Protocol, so this is asking GOP for the modes it has
     and choosing the largest rather than taking what it hands over
     (`boot.md`). HD 530's own driver is a far larger thing and is not what
     this is - the firmware already drove 3440x1440 for Linux on this
     machine, so the mode is there to be asked for.

     Built: every mode asked for through GOP's `QueryMode` and the largest
     taken, before the loader's first line since `SetMode` clears the screen;
     and `video=WxH` in `\boot\kosmos.cmdline` to name one instead, which is
     the escape hatch a machine with no keyboard needs when the largest mode
     is one its monitor will not show - that file is on the stick's FAT
     partition, so the way out is a text editor and a USB port.

     **What a larger screen cost already**: under OVMF the loader now picks
     2048x2048 where it took 1280x800, and two checks that had always passed
     began to fail on a machine drawing exactly what it had always drawn -
     the wordmark and the loader's refusal were held to a *fraction* of the
     screen, and a drawing of a fixed size is a smaller fraction of a larger
     one. Counted now. **That is the first of it**: 3440x1440 is 19.8 MB of
     framebuffer against 800x600's 1.9, and the compositor's budget and every
     "the screen is 1920x1080" assumption meet a wider one for the first time
     (4k-and-no-hard-limits).
   - **5zd-f. DONE on 23 September - an Intel Ethernet driver, and three
     faults in the interrupt path underneath it.**
     `user/drivers/net/e1000.c`, a driver at EL0 like every other, with its
     register decoding in `e1000_decode.c` so the link, the MAC and a
     frame's error bits are checked on this Mac. Under QEMU's 82540EM it
     finds the card, brings the link up at a gigabit, hands `net.c` a ring
     of 32 frames each way and answers a ping in **0.7 ms**. The M700's own
     I219 is the same legacy descriptor path; QEMU has no model of it, so
     what the gate checks is the driver rather than the exact silicon.

     **The driver was the easy half.** It worked on the first boot and
     answered every ping - at 103 ms, which is its own deadline of 25 ticks
     and not the card's interrupt. Three faults sat between the card and the
     driver, and none of them was in the driver:

     - `hal/pc/pci.c` computed a PCI link's I/O APIC input as `16 +
       ((device + pin - 1) mod 4)`, reasoned from the PCI Express routing
       recommendation. q35 routes them to **20 to 23**, measured by walking
       an 82540EM across four slots with all eight links claimed at once:
       slots 2, 3, 4 and 5 asserted 22, 23, 20 and 21.
     - `pci.c` minted MSI numbers from 20, with a comment saying the links
       were inputs 16 to 19. They are 20 to 23, so the two spaces overlapped
       - and `apic_unmask` reads anything at or above the first MSI number
       as an MSI and returns, leaving those four inputs masked for ever. The
       range is now asked of `apic.c`, which answers from the I/O APIC's own
       count of inputs rather than from a constant kept in step by hand.
     - `apic_mask` composed the entry's low word as `VECTOR_OF(irq) |
       ENTRY_MASKED`, which drops the trigger mode and the polarity. On an
       ISA line that is invisible - edge and active high are what those bits
       already are. On a PCI line it turned a level-triggered active-low
       entry into an edge-triggered active-high one on every delivery, so
       every device on a PCI line had exactly one interrupt in it. Masking
       is now one bit set in what is there.

     **Two of those three were q35's and not the architecture's, and
     shipping them broke the M700.** The link base and the MSI numbering
     are both chipset facts; measuring one on QEMU and applying it to a PCH
     is the mistake, and `interrupt_of`'s own comment had called itself a
     convention rather than a promise. Worse, deriving the MSI base from the
     I/O APIC's input count put `pci.c` one line ahead of the call that
     initialises the controller, so the *first* device probed lost its MSI -
     on Diego's machine the xHCI holding the mouse, the keyboard and
     `/home`. Three minutes to a desktop, unusable once there, every suite
     green. Both are reverted to the numbers every machine that has booted
     this system used; what is kept is `apic_mask`, which is machine
     independent, and MSI allocation moved into `apic.c` so the ordering
     cannot recur. `testing.md` 18.155 has the account and the instrument.

     **All three were invisible.** The system worked throughout: frames
     moved, pings came back, nothing logged a complaint. What they cost was
     150x on the round trip, and the only reason they were found is that
     somebody looked at the number. The permanent test is
     `run_x86.py`'s `ethernet` part, and it checks the *time* rather than
     the answer, because a test that asked whether the ping came back
     passed at 103 ms twice while all three faults were live.

     **Confirmed on the machine it was written for, 23 September.** Diego,
     after the 0.10.129 stick: "ethernet did come up on 10.127 in m700!" So
     the I219 at `00:1f.6` takes an MSI, brings its link up and carries
     frames on real silicon, not only against QEMU's 82574L - which is the
     half a gate cannot check.

     **What is left**: the first ping of a run is still lost. The stack has
     no queue for a packet whose address is not resolved yet, so the packet
     that triggers the ARP request is the packet that is dropped - which is
     the stack's, not the driver's, and true of the USB adapter too. A
     second `ping` answers 4 of 4. Worth fixing and small; it goes below.

     The original entry, for the record: `diagnose` on 23 September said
     `Network not driven: Intel 8086:15b8 at
     00:1f.6`. That is an I219-V behind a real RJ-45 - the same controller
     `thinkpad.md` §9 names for the T14 variants that have a socket, so one
     driver would serve both machines and every other Skylake-era PC.

     **It is a better answer for that machine than the dongle**: no USB port
     spent, nothing to lose, and a gigabit link rather than a hub's share of
     one. The dongle already works there (5m-d landed the whole path), so
     this is not blocking - it is the difference between a machine that can
     be put on a network and a machine that is on one.

     **What it is**: PCIe, memory-mapped registers, descriptor rings in
     ordinary memory - the e1000e family, whose datasheets Intel publishes
     for the I21x series, and whose drivers exist in Linux, the BSDs and
     everything else. The first network card here that is not virtio, and
     the first PCIe device with rings of its own. `net.c` needs nothing: it
     takes frames from a ring already (`ethring.h`), and where those frames
     come from is the driver's business.
   - **5zd-h. A packet sent before its address is known is dropped.**
     `ping 10.0.2.2` on a fresh boot loses `seq=1` and answers the rest; a
     second `ping` answers all four. The stack sends the ARP request and
     drops the packet that provoked it, so the first packet to any host is
     always lost - on the Intel card, on the USB adapter, and on virtio.
     Every other stack holds one packet per unresolved address until the
     reply arrives, or until a short timer gives up, and that is all this
     needs. Found while measuring 5zd-f, and left out of it because it is
     `net.c`'s and not a driver's.
   - **5zd-g. Two things the machine says about itself that are not true.**
     Found in the same diagnosis, both small and both worth fixing because a
     report that is wrong is worse than one that is missing:
     - `/dev/keyboard` says `transport = virtio-input, polled` on a machine
       whose keyboard is USB and whose PS/2 controller has nothing on it.
       The comment in `devices.c` explains the string as what was true on
       both *emulated* boards, which is exactly the assumption real hardware
       broke. `sysinfo` carries `has_keyboard` and not how one was found, so
       the answer is either to carry it or to stop naming a transport this
       node cannot know.
     - `has_keyboard = 1` and `keyboard: i8042, scancode set 1, on IRQ 1` on
       a machine with no PS/2 port at all. The i8042 answers for a chip that
       is there with nothing attached to it, which is a different fact from
       "this machine has a keyboard" and reads as the same one.
   - **5zd-e. A wide screen in the gate.** Everything here is drawn at
     1920x1080 and the M700 is 3440x1440 - four times the pixels the display
     harness has ever seen, and where a framebuffer that did not fit its
     window was found by looking at a photograph (`testing.md` 18.154).
     `FB=3440x1440` and the `desktop`, `widgets` and `clicks` phases pass by
     hand; making that the gate's needed a second kernel build while the
     size was compiled in for ramfb - since 6zt it is `opt/kosmos/fb`, a
     boot option on the gate's own image.
   - **5zd-d. The 768-megabyte ceiling, on a machine with eight gigabytes.**
     Diego: "the m700 has 8 gigs of ram installed", and `diagnose` says
     `ram_size = 804257792`. **This is not a fault**: `hal_ram_capped` in
     `hal/pc/memory.c` says exactly why, and the ThinkPad has sixteen
     gigabytes and the same 768. The kernel identity-maps what it can
     describe, and lifting it is `mmu.h`'s high-half split rather than a
     number to change. Kosmos is six megabytes and holds a desktop in five
     hundred, so a machine on 766 of its 8192 is a machine running - but it
     is now two machines wasting most of their memory, and that is what
     turns a known ceiling into work worth doing.

     **The plan, agreed 23 September, and it is not the full high-half
     split.** What `mmu.h` promises in four places is the kernel moved out
     of every process's address space - `-mcmodel=kernel`, a new linker
     script, the trampoline, the loader's handoff, and every early address
     in `start.S`. That removes the ceiling *and* the reason for the
     division, and it is a large change to the one part of the system a
     mistake in makes unbootable.

     The ceiling alone needs less, and the less is worth taking first: **a
     direct map of all physical memory in the kernel's upper half**, at PML4
     slot 256, with the kernel's own text and data left identity mapped
     where they are. The small code model constrains how a *symbol* is
     addressed, not what a pointer may hold, so the kernel's code does not
     move and nothing is relinked; what changes is that a physical address
     stops being a pointer.

     Three steps, each one testable on its own:

     1. **DONE on 23 September - the window.** `PHYS_WINDOW_BASE` at
        `0xFFFF800000000000`, PML4 slot 256, all of RAM mapped there in 2 MB
        blocks, never executable, with `phys_to_virt` / `virt_to_phys` beside
        it in `mmu.h`. `as_create` copies every PML4 entry, so the slot is in
        every address space without anything being added to say so.

        The cap stays, so the window is a second name for memory the identity
        map already reaches - which is what makes it checkable before
        anything depends on it. `tests/tests.c` writes through one name and
        reads through the other, both directions, and checks the window spans
        the whole range rather than its first block. **Control watched**: the
        window shifted by one block fails the first by name. The second's
        round-up does *not* bite under QEMU, because the range there already
        ends block-aligned - that is written into the test rather than left
        to read as proven.
     2. **DONE on 23 September - the conversions.** `pmm_alloc_page` and
        `pmm_alloc_contiguous` hand out *window* pointers now, and every
        place that took one and stored it as a physical address says
        `virt_to_phys`, while every place that took a physical address and
        dereferenced it says `phys_to_virt`. The page-table walks in
        `arch/x86_64/mmu.c`, CR3, `memobj_phys`, the framebuffer handed to
        ramfb, the mappings in `process.c` and `syscall.c`, and the page
        tables freed in `as_destroy`.

        **AArch64 gets the same two names as the identity**, in
        `arch/aarch64/mmu.h`, so the shared kernel compiles once and says
        which of the two it means on both boards. They cost nothing there
        and the 177-check guest suite is unchanged, which is the evidence
        that the conversions are conversions and not behaviour.

        **`start.S` maps the window too**, at PML4 slot 256 pointing at the
        PDPT the identity map already uses. The allocator hands out pages
        *before* `mmu_init` builds anything - they are what it hands them
        out for - so a window that only existed after `mmu_init` would be
        missing during exactly the work that needs it. One store closes it.

        **The kernel has two regions with a known physical address, and
        `virt_to_phys` is total over both.** A page from the allocator is a
        window pointer; anything the linker placed - the userland blob, a
        static buffer, the boot stack - is identity mapped and already is its
        own physical address. The first version handled only the window, and
        it was wrong twice within an hour: the blob mapped a process's text
        at an address with reserved bits set, so every EL0 check failed in a
        process that never ran; and `fwcfg_dma` hands a device the address of
        a *stack local*, where a kernel stack is allocator pages and a boot
        stack is a linker symbol - so the boot option was read into nowhere
        and six x86 suites failed at once.

        A caller often cannot tell which kind it is holding, and both answers
        are right for their own input, so one comparison inside the function
        removes the whole class. That is the decision, and `mmu.h` records
        it.

        **Then an audit of everything that hands a pointer to hardware**,
        because that is where the mistake lands: virtio's descriptor rings on
        both boards, NVMe's queues and PRPs, HDA's CORB, RIRB and buffer
        descriptor list, virtio-input's event buffers, virtio-net's and
        virtio-blk's descriptors, virtio-snd's periods, fw_cfg and ramfb.
        Twenty-odd sites, all of them `virt_to_phys` now. On AArch64 every
        one compiles to nothing.

        Four checks changed rather than being made to pass: they compared a
        pointer against a physical address and were the same number until
        now. The framebuffer's is better for it - it holds `fb.phys`, which
        is the number that actually leaves the kernel, instead of the
        pointer the kernel reads through.
     3. **DONE on 23 September - the ceiling.** The board stops clipping
        every range at `DEVICE_WINDOW_BASE` and adopts **the range the kernel
        was loaded into, whole**; `mmu_init` stops panicking on a board that
        reports more than the identity map holds, and instead maps the
        identity region up to `DEVICE_WINDOW_BASE` and the window over all of
        it.

        **767 MB to 2046 MB**, measured: QEMU with 2 GB, 4 GB and 16 GB all
        adopt the whole range below the PCI hole where every one of them used
        to adopt 767. The permanent check is `run_x86.py`'s `memory` part,
        which boots 2 GB and 4 GB and holds the megabytes and the page count
        to describing the same memory - a bitmap sized from one and indexed
        by the other is the failure this change could produce and nothing
        else would see. **Control watched**: the clip put back reports 767
        and fails by name.

        **What replaces the clip is the requirement `pmm_place` actually
        has**, stated instead of approximated: the bitmap goes after the
        kernel image, so the range must be the one the image is in. Picking
        "the largest" would pick the block above four gigabytes on any real
        PC, and `pmm_init` would say `the kernel image does not fit in RAM`
        and be right.

        The boot line that says what the machine is not using was corrected
        rather than deleted: it named the identity map, which is no longer
        what limits this.
     4. **DONE on 23 September - the other side of the PCI hole.** One
        bitmap spans every usable range with the gaps between them marked
        taken, so the piece of memory the kernel is not in is managed like
        any other. `hal_ram_ranges` is the new board call - every usable
        range, none below a megabyte - beside `hal_ram_range`, which still
        answers with the one holding the kernel, because that is where the
        bitmap has to go.

        **8190 MB of 8192 on an eight-gigabyte machine**, and 16382 of 16384
        on Diego's ThinkPad's size. Measured at 512 MB, 2, 4, 8 and 16 GB.
        Nothing in the address space changed; the whole of step four is
        `pmm_init` and the board's scan.

        The span costs 288 KB of bitmap for nine gigabytes of address space
        and the holes cost the bits nobody frees, which is why this shape was
        chosen over a descriptor per range and a search across them.

        **Two things it got wrong first, both caught, both worth keeping.**
        `pmm_total_pages` returned the bitmap's span, so a four-gigabyte
        machine announced 6143 MB and an eight-gigabyte one 10239 - a number
        wrong in the flattering direction, with everything else working.
        `managed` is separate from `total` now, and the guest suite holds the
        allocator's count to the board's. And `keep_disk_out_of_ram` trimmed
        only the range the kernel is in, so `pmm` was handing out the pages
        the loader's disk sits on; the memdisk check said so in exactly those
        words before anybody looked.

     `as_create` copies the kernel's PML4 entries into every new space and
     will have to copy slot 256 as well - one line, and the one place where
     forgetting it is silent until a driver's buffer is touched.

     **AArch64 is not in this.** The same shape is there - `USER_VA_BASE` at
     2 GB, RAM identity mapped below it - and the board this project runs on
     has 512 MB, so nothing is waiting on it. It gets the same three steps
     when a machine asks for them.
   - **5zd-b. A USB keyboard.** Diego: "usb mouse works, but usb keyboard is
     yet to be added", and "we need to add support for usb keyboard!". The
     mini PC has no PS/2 port, so `hal/pc/i8042.c` finds nothing and the
     machine has a pointer and no keys. A boot keyboard is the same shape
     as the boot mouse the driver already reads - an interrupt IN endpoint
     and a fixed report (HID 1.11 B.1) - so this is `usb.md` step 9 beside
     the pad rather than anything new.
   - **5zd-c. A keyboard on the screen, driven with the mouse.** Diego, on
     the same afternoon: "we coould do a very simple virtual keyboard app
     that would help in these cases". It is the answer to a machine that has
     a pointer and no keys, and it goes on being useful afterwards - a
     keyboard nothing recognises, a keyboard unplugged, and a touch screen
     when there is one.

     **It needs no new authority**, which is the reason to build it this
     way: `SYS_KEY_PUSH` is device authority and an application has none, so
     the keys go to the *window manager* as a message and out to the focused
     window exactly as a real key does. What that does not reach is the
     console at the bare prompt, which is right - a window is what an
     application may type into.

     **Drawn before it is written**, as every application here is
     (`CLAUDE.md`): `docs/keyboard.html` first, and the code after Diego has
     looked at it.

5m. **AGREED on 21 September - a USB Ethernet driver, and the remote
   debugging it unlocks.** Diego: "what if we build a way to connect this
   and the remote machine via a simple protocol over the network so that
   the thinkpad does things and you can read the log and anything you need
   to try or run on the thinkpad from here... a remote debugging
   mechanism. is it possible?" - and then, the same evening, "I got the
   usb Ethernet dongle".

   **It is possible, and the expensive half is already done.** The ThinkPad
   has no network Kosmos can drive: its only card is `8086:a0f0`, an Intel
   AX201 over CNVi, which is firmware upload and a vendor host interface.
   But the dongle enumerated on the machine with nothing written for it:

       xhci: 00:0d.0 port 4: 0bda:8153, USB 3.0, class 0, "USB 10/100/1000 LAN"

   `0bda:8153` is a Realtek RTL8153. Bulk IN and bulk OUT - the same shape
   as the mass-storage stick that already works there (`usb.md` 6, 7).

   **Step 0, and it decides everything, and it needs no stick.** The device
   says `class 0`, which means "read the interface descriptors". The
   question is whether it offers **CDC-ECM or NCM** - published USB class
   specifications - or only Realtek's vendor interface, which is documented
   in public only by Linux's `r8152.c`.

   That distinction is not a preference, it is the licence. Kosmos is MIT.
   Working from a GPL driver's *expression* would make this file GPL;
   working from a published class specification would not. If the dongle
   speaks ECM or NCM, the driver is a standards-based one we may write
   freely, and is simpler besides.

   **And it is answered here rather than on the ThinkPad**: QEMU's
   `usb-host` passes a real device through to the guest, which is how the
   8BitDo pad was tested. Plug the dongle into the Mac, pass it to QEMU,
   and let Kosmos's own driver print its configuration descriptors.
   `simulate-dont-wait`.

   **Step 0 answered on 21 September: it speaks CDC-ECM.** Plugged into
   the Mac, the dongle offers two configurations, and macOS runs it in the
   second with Apple's generic class driver - `AppleUserECM`, which knows
   nothing about Realtek:

       0bda:8153 "USB 10/100/1000 LAN", bcdDevice 0x3100, 5 Gb/s
       bNumConfigurations 2, current configuration 2
         interface 0  class 2/6/0  CDC ECM control, one interrupt endpoint
         interface 1  class 10     CDC data, alternate 1: two bulk endpoints
       MAC 00:e0:4c:68:02:86 (Realtek's OUI), MTU 1500

   Configuration 1 is the vendor interface `r8152.c` drives, and Kosmos
   will not touch it. **So the driver is a CDC-ECM driver, written from
   the USB-IF's class specification, and it is not an RTL8153 driver at
   all** - it will run any ECM device, which is most USB Ethernet that is
   not an ASIX.

   **And it can be tested in the gate with no hardware**: QEMU's
   `usb-net` emulates a CDC Ethernet device, so the driver's permanent
   test is a QEMU machine with one plugged in, and the dongle is for the
   ThinkPad and the last check. Which configuration value `usb-net` gives
   its ECM interface is for 5m-a's descriptor dump to say, not for this
   paragraph to guess.

   **Then, in order:**
   - **5m-a. DONE on 21 September - the descriptors** (`usb.md` 10,
     `testing.md` 18.134). The driver reads every configuration a device
     has, names an ECM adapter with its MAC and its endpoints, and says the
     class of anything it cannot read. Under QEMU's `usb-net`, and on the
     dongle itself through `usb-host` with no root needed: MAC
     `00:e0:4c:68:02:86`, configuration 2, frames on interface 1 setting 1.
     Moving frames on the dongle from the Mac will need root, as the pad
     did; the gate uses `usb-net`. **And on the ThinkPad itself, the same
     day** (0.10.105): port 3 of `00:0d.0`, the same two lines.
   - **5m-b. DONE on 22 September - the link brought up**, no frames yet
     (`usb.md` 7b, `testing.md` 18.149). The configuration chosen, the Data
     interface's alternate setting selected - ECM's Data interface has a
     zero-bandwidth alternate 0, and leaving it there is the classic reason
     a correct-looking driver never receives anything - the packet filter
     asked for, and the link's notifications listened for the way a mouse's
     reports are: one read outstanding, the next queued when it comes back,
     so nothing polls and no plug waits.

     **The setting is read back with GET_INTERFACE**, because it is the one
     request in the sequence whose failure is invisible until a frame is
     expected. The line prints what the device says, so a driver that never
     sent SET_INTERFACE prints a 0.

     **QEMU's `usb-net` sends no notification while nothing moves** - forty
     seconds of an idle adapter produced none - and sends NETWORK_CONNECTION
     once frames do, which 5m-c's probe is what showed. Its speed never
     arrives, so CONNECTION_SPEED_CHANGE is read by `usb_decode_notify` under
     `test_usbdecode` on the host and will be seen first on the ThinkPad.
   - **5m-c. DONE on 22 September - frames, both ways** (`usb.md` 7c,
     `testing.md` 18.150). ARP is the right first traffic: small,
     unsolicited, and something on the other end answers without being asked
     twice. `opt/kosmos/ethprobe=<mine>,<theirs>` sends **two** requests and
     writes down the frames that come back.

     **Two, because the second is the zero-length packet's test.** The first
     is 60 bytes, Ethernet's shortest; the second is padded to a multiple of
     the bulk OUT endpoint's packet, which is exactly the length ECM 1.2
     3.3.1 wants a zero-length packet after. Without the rule the adapter is
     still waiting for the rest of a frame that has already ended and one
     answer comes back instead of two - watched as a control.

     **The probe stays, as a diagnostic.** From 5m-d the stack sends the real
     traffic; what this answers afterwards is whether the *adapter* is moving
     frames, separately from whether the stack above it is. Off unless the
     option is there.
   - **5m-d. DONE on 22 September - the frames reach `net.c`, and the
     machine is on the network** (`usb.md` 7d, `testing.md` 18.151). The
     stack called `kosmos_net_send`/`recv`, which are *syscalls* into the
     kernel's virtio driver; the kernel must not learn what USB is, so the
     stack takes frames from the **driver process** through a region -
     control by message, data by shared memory, single-producer
     single-consumer rings with indices, as `CLAUDE.md` says and as the
     audio server's ring already does. `ethring.h` and `ethproto.h`.

     **`ping 10.0.2.2` through a USB Ethernet adapter, in 0.6 ms**, on a
     machine with no card the kernel can see.

     **Four faults it found, and none was the ring**: the driver's idle pass
     drained only mouse reports, so frames were read only while something
     else was waiting; the stack drained the wire *after* blocking on its
     next message, which cost every round trip a tenth of a second on the
     kernel's own card too; `process_wake_net` stopped at the first holder
     of the grant, which is init; and a machine with no card was given no
     address at all, so `ping` said "this machine has no address yet" with
     frames moving underneath it.

     **And three things the kernel owed a driver in userland**: a wake it
     can reach (`SYS_NET_WAKE`), a wait that watches three endpoints rather
     than two, and a wait on endpoints with no interrupt lines - which is
     what that driver has on a machine with no USB controller in it.
   - **5m-e. The debug server**, once there is a network: a small program
     that takes a request and answers with output. Deliberately small, and
     the same declared-struct discipline `audioproto.h` uses.

   **A caution to write down before it is built**: a server that runs
   commands on demand is a remote shell. On a wired link between two
   machines on one desk that is fine; it must be off unless asked for, and
   it must not be in a build that leaves the house.

   - **5m-f. WANTED on 22 September - WiFi.** Diego bought a USB adapter
     and plugged it into the ThinkPad: "Also I bought a WiFi adapter i
     plugged it in and see the log". Kosmos read it exactly and said what
     it could not do. It arrives as a 2 MB virtual disk, `0bda:a192`
     "Realtek USB Disk autorun" - the driver CD a "Driver Free" adapter
     carries for Windows - and nine seconds later unplugs itself and comes
     back as `0bda:f192`, "802.11n WLAN Adapter", class ff/ff/ff: "nothing
     here reads it". That is Realtek's RTL8192FU, and the dongle's
     300 Mbps is its two chains.

     **What it would take, and it is two pieces.** The *driver* is a USB
     device with no public datasheet, and Linux's `rtl8xxxu` is the best
     description it has - which is what it is for here (`CLAUDE.md`: a
     licence is never a reason not to use something). Above it there is no
     802.11 at all: scanning, association, the WPA2 four-way handshake,
     CCMP over AES and rate control, which is ours to write whatever the
     adapter is, and is the larger half.

     **Two ways in, and the choice is technical.** This dongle, with
     `rtl8xxxu`'s 8192F support as the reference; or **the ThinkPad's own
     Intel card**, `8086:a0f0` at `00:14.3`, which `neofetch` already
     reports as "not driven" and which OpenBSD's `iwx(4)` and `net80211`
     describe in ISC code that is closer in shape to what this system
     wants. The internal card also saves a USB port and works with the lid
     shut; the dongle is the one that can be moved to another machine.

     **Order**: after 5m-b and 5m-c, which put frames through the stack on
     metal over a wire first - WiFi is that plus everything above.

5k. **DONE on 21 September - a shared mapping gives its addresses back**
   (`testing.md` 18.132). Diego, on the ThinkPad: "the video player ran
   once with the mp4 mjpeg video but not a second time", "it looks
   something remained in memory", "that was broken after watching the
   video the first time".

   **It was the kernel, and not any of the four things it looked like.**
   `p->next_share` handed out addresses in a process's shared window by a
   pointer that only ever climbed. `SYS_SHARE_UNMAP` gave the *pages* back
   and kept the *addresses* spent for ever, so a server that maps and
   unmaps in a loop marched up its window until nothing more fit - and
   then could map nothing at all, for the rest of its life, however little
   memory the machine was using.

   The filesystem server maps the caller's whole buffer on every
   `read_into`, and the video kit's buffer is 4 MB, so one ten-second film
   spends over a gigabyte of a 4 GB window. Three films and the fourth had
   nowhere to go.

   Fixed LIFO - the mark comes down when the range returned is the one
   most recently handed out - which is a deliberate half-measure argued at
   the code: a free list needs somewhere to keep holes and this kernel has
   no allocator, a bitmap would be 128 KB a process, and every server here
   has exactly the shape LIFO serves.

   Found with it, and fixed: **`wm` never released a direct window's
   shared region** on close. Found and *not* yet fixed: `film:close()`
   never closes the audio stream where `player:close()` does, and the
   audio server never reclaims a stream whose client died - eight exist,
   and `appfs`'s `forget_the_dead()` is the pattern it wants (5l).

5l. **WANTED on 21 September - the audio server reclaims a dead client's
   stream.** There are eight; only an explicit `AUDIO_OP_CLOSE` frees one;
   nothing notices a client that died. `appfs` solved exactly this for the
   `/app` registry and its comment says the shape - "a full table has had
   its dead slots back before it says it is full". And `film:close()`
   should close the stream it opened, which today only `player:close()`
   does.

5g. **DONE on 21 September - a click is an event, not a state** (`testing.md`
   18.130). Diego,
   after 0.10.99 on the ThinkPad: "i found some quircks like the mouse
   buttons be unrespiosnive under certaun scenarios", on the desktop and
   the Deskbar.

   **The code already names this bug.** `user/servers/console.c` says it
   in the comment above `fill_pointer`: "A key is an event and a position
   is a state. Keys queue, so reading them a pass late loses nothing -
   they are all still there. The pointer does not queue." A press and its
   release can fall entirely between two samples, and then `on_click`
   never fires.

   It was half fixed: the sample moved to *after* the wait, which removed
   one wake of staleness. **The race is structurally still there**, and
   the same comment names the conditions - "a window whose repaint takes a
   dozen messages: the release then arrives while the manager is draining
   those". That is a busy desktop, which is what Diego was using.

   **The fix is to make a button transition an event.** `pc_pointer_move`
   already notices the change - `if ((buttons & BUTTONS) != held[from])` -
   and throws the edge away after setting a `moved` flag. A small ring of
   transitions there, drained by `SYS_POINTER` beside the position, makes
   a click as reliable as a keystroke, which is what it should always have
   been. The position stays a state, because a position genuinely is one.

   Nothing in QEMU reproduces it reliably, because the desktop there is
   never busy enough for long enough - which is exactly why it took real
   hardware to find.

5h. **DONE on 21 September - the solar system full screen, and its
   pointer** (`testing.md` 18.131). Diego, seeing it at 100 fps on the ThinkPad: "we just need a
   way to maximize the window and able to drag, rotate and else with the
   mouse".

   **Full screen is missing and is the easy half**: the Video app already
   relaunches itself with `--size full`, `wm` has the `fullscreen` window
   property, and `solar.lua` takes a size on its command line. The same
   shape, with the graphics level left where it was.

   **The pointer is already wired**, which is the interesting part.
   `solar.lua` forwards `pointerDown`, `pointerMove` and `pointerUp`, and
   the core orbits on a drag and zooms on the wheel. So if dragging did
   nothing on the machine, it is 5g rather than a missing feature - and
   that is the thing to settle before writing any code here, because
   building a second pointer path over a dropped-event bug would hide it.

5i. **The write that did not reach the stick** (`boot.md`). `diagnose` was
   run on the ThinkPad on 21 September and `/home/diagnose.txt` was not on
   the stick afterwards, read back on the Mac - while the rest of `/home`
   was intact. Two explanations and they are very different: the write
   failed on the machine and said so, or **it succeeded and was lost**,
   which would mean nothing saved on the ThinkPad survives a power-off.

   The second is plausible rather than idle: Kosmos's USB driver has its
   `SYNCHRONIZE CACHE` refused by these devices - `ILLEGAL REQUEST
   (20h/00h)`, recorded at 0.10.65 - and the 0.10.63 check that "a file
   saved to `/home` read back" read it back *in the same session*, which a
   write cache satisfies perfectly.

   **Settled by re-running `diagnose` and reading what it prints**, before
   any code is written. If it reports bytes written, this is a data-loss
   bug and goes to the top of the list.

5j. **DONE on 24 September - the video player decodes H.264 as well as
   Motion JPEG** (4e). It was not a bug and was mistaken for one on 21
   September: `magicword-clip.mp4` is H.264 and the app refused it
   correctly, until the H.264 Kit landed.

5f. **The sound suite measures the Mac, not the machine** (`testing.md`
   18.127). It failed twice inside `make test` on 20 September and passed
   alone both times: the check is a wall-clock write latency, and the gate
   runs thirty QEMUs beside it. Either it gets a machine of its own in
   `gate.py`, as `default look` does, or it measures the guest's own
   lateness - the driver's underrun counter already knows it - rather than
   the host's scheduler. Not to be fixed by widening the threshold.

5e. **AGREED on 20 September - a pass over the seam between Lua and C.**
   Diego, after the frame-as-a-Lua-string was found: "this is the types of
   things we need to revisit and make sure we are making good use of our
   lua and c worlds where it makes sense based on speed, resources and
   performance". Not "should this be C" - the language split already
   answers that - but **where a value crosses between them for no reason**,
   which does not look slow in a profile and shows up as collector
   pressure, which is what breaks a frame deadline. Found so far and fixed:
   the video kit's frames (`testing.md` 18.126). To look at, in this order:

   - **`media.lua`'s audio path**, which reads each MP3 frame into a Lua
     string 172 times a second through `sys.region_read` - the audio
     *server* was fixed and its client may not have been. Not measured yet,
     so not yet a claim.
   - **`con.wait`'s neighbours**: the console's own marshalling was moved
     into C and took the collector out of the frame path; whatever else
     talks to a server sixty times a second deserves the same look.
   - **The kits that take or return bytes** - `gfx.png`, the PDF kit,
     `kfs` - measured before anything is moved, as `CLAUDE.md` insists.

5c. **AGREED on 20 September - every pixel position measured, not counted.**
   The same class as `gc:text`'s clipping (`testing.md` 18.123), found again
   in the Processes window Diego photographed: `mem124 of 512 MB`, a label
   and its value on top of each other, from
   `self.w - #right * gfx.font.w` - a count of the *widest* glyph in the
   widget face, which is not the width of a string. Fixed on 20 September
   wherever it appeared: `procs.lua`'s meters (the one photographed, and its
   neighbour in the same file had already been fixed alone, which is how the
   class survived), `about.lua`'s two-colour banner, `clock-replicant.lua`'s
   centring, and `pulse.lua`'s chip, reading and right edge. **What is left
   is the capacity sums** - `calc.lua`, `about.lua`'s column count,
   `deskbar.lua`, and the `GW` caches in `edit.lua`, `reader.lua` and
   `tracker.lua`, which are a cell width for a face that may not have one;
   the editors want `gfx.measure("0", "mono")` rather than the widget face's
   widest glyph - and `ui.button`'s default height (`GH + 10`) and
   `ui.field`'s scrolling, which count the same cached cell.

   **`ui.list` was done on 20 September** (`testing.md` 18.125), because
   Diego photographed it: a list spaced its rows by the height the kit
   cached when it loaded, which is before an application has been told the
   desktop's faces, so 23-pixel text sat in 16-pixel rows. `row_h()` asks
   instead, and is exactly `gfx.height()` so that nothing measured against
   the pinned bitmap moves.

5d. **AGREED on 20 September - a thread count for every process.** Diego:
   "now that we have the threads, we can show each process how many threads
   it has in the table". `sys.processes()` has no such field, so it is a
   column in four layers: the kernel's per-process info, the syscall that
   copies it, `sys_user.c`'s row, and the Processes window. It is the first
   thing `threads.md`'s work makes visible to a person, which is a good
   reason to have it.

6. **DONE on 19 September, on the ThinkPad - a battery indicator on
   the top bar**, stick 0.10.88: "battery works!" (`thinkpad.md` 8d, `testing.md` 18.104). Diego that morning:
   "The battery indicator is a must", "As I now don't know what battery is
   left". As planned: for the ThinkPad: read from the
   embedded controller with the register map the T14's own DSDT describes,
   rather than through an AML interpreter, and cached rather than read on
   every `SYS_SYSINFO`. It starts with getting the DSDT off the machine,
   which the keys above will already have done.
6b. **APPROVED on 19 September - a device playground** (`docs/playground.html`).
   Diego, having seen the drawing: "Playground also I like it. I don't need
   to put the Lua code in the app but perhaps a link to the tutorial code
   that uses that device" - so **the code is not in the window**: each page
   links to the tutorial lesson that reaches that device (item 7), which
   means an example exists once, in a file that can be opened, changed and
   run, rather than twice with one copy going stale. **It therefore follows
   the tutorial** rather than leading it: the pages whose lessons exist can
   link, and the rest wait. Battery, game pad and sound first, and it is
   called **Device playground** - Diego's own words for it, on 19 September
   and the first time he asked for it.
   Diego: "At some point we will create small showcase apps that access
   devices like the battery, gamepads, sound, network", "Right now we have
   this amazing architecture of the os but is difficult to showcase its
   simplicity of accessing hardware via the servers, devices and kits", and
   "It would be a system devices showcase app which you will be able to
   interact with hardware, query it, see it in action (like moving a
   controller pad or stick and seeing it moving on the screen), or playing a
   sound and moving the balance or volume meter and seeing how it changes
   the sound, and all other devices. Is like a device playground app to
   interact with recognized hardware". One window, a page per device the
   machine has - the battery, a game pad with its sticks drawn where they
   are, sound with a tone and its volume and balance, the network, the
   screen, the processors - each showing the few lines of Lua that reach it,
   so the page is the demonstration and the code is the lesson. **Drawn
   first**, as every app is, and a natural companion to the tutorial below.
7. **PLANNED AND AGREED on 7 October - the IDE tutorial, fourteen lessons
   in four parts** (`docs/ide-tutorial.html`): a Lua app (a button, a unit
   converter, notes, what's running, a kitchen timer), pixels (Sketch,
   falling blocks), with C (Mandelbrot timed both ways, a window from C),
   and the system's kits (a player, fetching a page, zipping a folder, a
   camera window, 3D) - each ending on the bundled app that does it for
   real. Diego, 7 October: "Lets focus on the tutorials for ide now that the
   ide has been updated with C", then "Go ahead" to the four questions as
   recommended: the lessons as drawn; opened from the IDE's **Help ▸
   Tutorial**, pages in the browser, each lesson's project copied into
   `/Home/development/`; the bundled apps opened read-only with **Save a
   copy**; and built a part at a time, each shown before the next, part one
   with the Help menu and a suite for the lessons. **Part one DONE**
   (0.11.44-0.11.48): Help's Tutorial and Lesson's Project, the five
   lessons' pages in `docs/ide-tutorial/` and their projects in
   `/Kosmos/Tutorial`, every picture taken by following the pages in QEMU
   (`tools/ide_tutorial_shots.py`, `make ide-tutorial-shots`), the pages
   held to the IDE's words and their pictures' sizes (`tools/test_tutorial.lua`),
   and each finished project run by the IDE suite with a control. Shown to
   Diego before part two. **And first, the IDE's
   gaps against its drawing**, which the lessons' pictures would show:
   **C coloured and suggested as it is typed** (Diego: "Make sure c has
   coloring and syntax highlighting and editor suggestions as you type") -
   **DONE** (0.11.39, `testing.md` 18.435); find in a file and in the
   project, find and replace, go to line; the Console tab. Then Kosmos Mail.
   **And the IDE rearranged, ASKED on 7 October** (`docs/ide-layout.html`,
   drawn for Diego to agree): "the kosmos ide needs a new project menu
   option, right now the toolbar is messy with build, run, etc buttons that
   occupy a lot of space ... we should put buttons as the style of kosmos
   write toolbar which are small and easy to read", and "the sidebar shows a
   lot of kosmos apps and kosmos programs in the project view where it
   should be empty ... another tab in the sidebar called system files".
   Drawn: Write's small tools (New ▾ with New Project, Open, Save, Undo,
   Redo, Find, Build, Run, Stop, Check, Console, Sidebar); a ⋯ More menu in
   the header rather than a menu bar, as 5zj took menu bars out; a find bar
   under the tools; the sidebar's Project tab the project alone, Kosmos's
   own files in a System tab; Console and Search tabs below. The kit's tool
   button is `pixelkit.lua`'s `pk.tool` drawn for kit windows - one look,
   one door.
   **AGREED the same day** - Diego: "yes to all, go ahead": the tools as
   drawn, the More menu rather than a menu bar, the System tab, and Find as
   a bar under the tools with This file and Project in it.
   **WANTED the same day - examples in the IDE.** Diego: "What if we add the
   gl demos to the examples as well of the ide", "Not the tutorial but an
   example folder with code that can be used to learn", "And we can compile
   them with the ide", "Also cube3d to show how it can be done in Lua vS C
   code". An Examples folder beside the templates - the GL demos (`glgears`,
   `glteapot` and the rest) and cube3d as a project in Lua and the same in
   Lua and C - each opened, built and run in the IDE, held by a suite.
   After the IDE's layout.
   **AGREED the same day**, Diego's answers ("1. perfect 2. yes to all 3.
   yes"): `/Kosmos/Examples` beside the Templates, in the sidebar's System
   tab and a section of New Project that copies one into `/Home/Projects`;
   all eight GL demos as C projects - TinyGL's own files unchanged, the
   window and loop their `ui.h` asks for supplied by the GL Kit as a C door
   over the Window Kit; and Cube twice, in Lua (cube3d) and in C with its
   own transform, depth order and triangle fill, each showing its time a
   frame. **DONE** (0.11.41, `testing.md` 18.437).
   **WANTED, 8 October - KOSMOS in 3D letters, an example.** Diego: "i
   want to build an example app for kosmos ide that draws KOSMOS in 3d
   letters moving around like a 3d showcase". A sixth kind of example
   beside the GL demos and the two Cubes: the word extruded from the
   system font's outlines into solid letters, lit, turning and
   travelling across the window. It opens a window, so it is drawn and
   designed first (feature set, mockup, architecture, diagram); the
   question for its architecture is what supplies the letters - the 3D
   Kit's meshes and TinyGL already exist, and a glyph's outline made
   into a mesh is a thing Cafesa3D's text would want too, so likely a
   kit door rather than the example's own code.
   **Its look, the same evening** (Diego, with a picture of HELLO drawn
   in pencil as block letters standing on the page: "i like we draw kosmos
   like the image and a light goes around and the shadow changes from side
   to side"): KOSMOS in square block capitals, lying on a pale ground seen
   from above at a slant, the tops hatched in fine lines, the sides solid,
   and a light circling the word so each letter's sides and its shadow on
   the ground swing round with it - and the letters themselves turning
   too ("we can rotate letters... as well").
   **And a logo, 8 October** (Diego: "we can also invent a logo in 3d
   that rotates and else", "We need a logo for kosmos"). Kosmos has none:
   the Deskbar's button wears Haiku's icon. A mark designed first as a
   page of concepts in `docs/` for Diego to choose from - flat, as the
   dock, the About window and the boot screen would show it - and then
   built in 3D for the example, turning beside the letters.
   **Drawn the same evening** (`docs/logo.html`, six concepts) **and
   chosen: 2, Core** - Diego: "i love the number 2 design -- the
   microkernel drawn and the concept". A small bright core, Nebula, with
   three servers close around it and more in an outer ring. Next: refined
   (one colour or its three, its 16-point form), then on the dock's Kosmos
   button, the About window, the boot screen and the launcher's foot, and
   in 3D in the example, the three spheres orbiting the core.
   **Core set aside, and Split chosen, 29 November 2026.** Diego, seeing
   Core on the login's lock: "i dont lik e that planetary thing logo". A
   second round of six marks with no orbits (`docs/logos.html`), and
   "i like logo number 5": **Split** - a blue stem and coral arms, leaning
   forward, BeOS's two colours in the letter itself. It goes on the lock
   first (`docs/login.md`), then the dock's Kosmos button, About and the
   boot screen, from one drawing in the image; the 3D example's mark is
   Split too.
   **The KOSMOS logo, from the book cover's K, 29 November 2026.** Diego,
   of `docs/bookcover.html`: "using that cover style we need to create a
   KOSMOS logo with that K letter and we should use it on the new login
   screen". The cover's K with a KOSMOS wordmark in its type, drawn in
   `docs/kosmos-logo.html` with its files in `assets/brand/`; the lock
   (`docs/login.md`) shows it first, then the places Split was to go.
   The September plan follows, as it was:
   **AGREED again on 26 September, NOT STARTED - a tutorial: building Lua apps for Kosmos, in ten lessons.** Asked for by
   Diego on 14 September - "a simple tutorial on extending kosmos with lua
   which was always the idea", which is `design.md` §9.1: there is no
   distinction between writing an app and modifying the system. Ten lessons,
   from a window with a button to a music player and a paint program, and
   fifteen apps, each a showcase of one part of Kosmos. They live in
   `/home/development`, to be read, changed and run by their file: a folder a
   lesson - `/home/development/01-hello-button/` - holding its apps and a
   `lesson.md` that Reader shows. Their sources are in the tree under
   `user/development/`, and the disk image puts them in `/home`.

   | lesson | apps | what it shows of Kosmos |
   | ------ | ---- | ----------------------- |
   | 1. A window and a button | `hello-button` | an application declared in its header and run by its file; `ui.window`, `ui.label`, `ui.button`; drawing as commands the window manager keeps, and a control that paints at the click |
   | 2. Controls and layout | `converter` | fields, checkboxes, lists and a menu bar; follow-mode layout; theme colours by name; keyboard focus |
   | 3. Files and the namespace | `notes` | `fs.read`, `fs.write`, `fs.list` and `ui.editor`; what this process can reach, from `fs.mounts`, and why that is all there is |
   | 4. Attributes and queries | `people` | contacts as files with attributes, as BeOS's People kept them: `fs.setattr`, `fs.getattr` and `fs.query`, and Tracker showing the same records |
   | 5. Servers and devices | `taskview`, `deskclock` | a server is someone you ask: the process list and `-- kosmos: needs processes`, `/dev/cpu`, a stick's blocks through `/dev/blocks`; and a replicant that lives in the Deskbar |
   | 6. Your own pixels | `sketch` | a direct window's shared surface, drawn with the surface's C primitives from the mouse; double buffering; why a pixel never sits in a Lua table, and which clock paces a frame |
   | 7. Images, and an editor | `lightbox`, `paint` | pictures decoded by kits, thumbnails, drag and drop from Tracker, file types; then tools, a colour picker, undo and saving |
   | 8. Sound | `piano`, `player` | `/dev/audio`'s shared ring - control by message, data by shared memory - with notes synthesised in time; then MP3 through its kit, a playlist from a query, position and seeking |
   | 9. The network | `fetcher`, `guestbook` | `fs.resolve`, `fs.connect`, `fs.listen` and `fs.accept`, from a window that never waits on a socket; a web server with a window of its visitors |
   | 10. 3D | `orrery`, `flyover` | TinyGL from Lua through `/kits/gl` - matrices, lights, display lists - and `/lib/g3d.lua`, whose maths is Lua and whose triangles are C; measuring before moving anything |

   **Each app is finished the way the rest of the system is**: the licence
   line, English, and a check in the display harness that opens it and sees
   the one thing its lesson is about - the label that changed, the file that
   was saved, the note that played.

   **Diego again, 26 September**, seeing the lessons in the Kosmos IDE's
   drawing (`docs/kosmos-ide.html`, 6n): "i love the development tutorial
   being shown there from 1 to 10 lessons. i want that as well in that order
   so we can teach the user to build apps using all available things from
   kosmos, from a simple hello button to a 3d app." So the ten lessons are
   the IDE's first project: opened in its tree, read in it, run from it, in
   the order above. The PNG writer it needed exists now (`gfx.encode_png`,
   `testing.md` 18.201).

   **And wider, 27 September, as 6n's step 6e.** Diego: "Make sure the
   tutorial includes calling kits, drivers, servers, and other useful things
   we already do, 3d kit, video, audio, compression, etc", "Even our current
   apps could be part of the tutorial, like the webcam capture, music
   player, falling blocks, processes", "The idea is that a developer could
   change the bundled os apps as wanted using our ide editor in the future",
   and "This tutorial is as well a showcase of capabilities for the os from
   a developer perspective". So the lessons are two things at once:
   - **Building an app**, in the order agreed - a button first, 3D last -
     with every part of Kosmos a developer can reach given its lesson or a
     place in one: the kits (`/kits/3d`, `/kits/gl`, `/kits/ffmpeg` and
     `/kits/mp3` for video and sound, `/kits/compress`, `/kits/pdf`,
     `/kits/network`, `/kits/record`), the servers asked through the
     namespace (`/dev/audio`, `/dev/cpu`, the processes, `/dev/blocks`),
     and the drivers, which are processes too and are read rather than
     written - the USB mouse and the power button.
   - **The bundled apps as lessons**: Camera's capture, Music, Blocks and
     Processes, opened in the IDE from `/bin`, read as worked examples of
     what their lesson teaches, changed and run - the first step to a
     developer changing any app the system ships, in the system's own
     editor.
   The lesson list above was drawn for the first of those alone; the plan
   with the second in it is drawn and agreed before any lesson is written,
   as the first one was.

   **What it needs first, or will find out:** a PNG writer for `paint` to save
   with, which the screenshot shortcut wants as well; that an application run
   by its file from `/home` opens its window as one in `/bin` does, which
   lesson 1 checks before anything is written on top of it; how
   `/home/development` is filled on a stick, after USB step 5f, and on a
   machine whose `/home` is memory; and that the ThinkPad has neither sound
   nor a network yet, so lessons 8 and 9 are checked under QEMU.

**A non-blocking send.** Half a browser frame is the application blocked on
a `commit` whose handler swaps an index and records a rectangle. `SYS_CALL`,
`SYS_RECEIVE` and `SYS_REPLY` are the whole IPC surface and every message to
a server blocks for its reply by construction, so triple buffering cannot
fix it. This is a change to the IPC model — a syscall, a fixed-size queue in
the endpoint struct, a decision about what a full queue does, and
backpressure.

**x86-64, under QEMU — *done, and it runs the desktop*.** A second
architecture: a different instruction set, a different interrupt controller,
a different boot protocol, a different memory model. The 64-bit line was
drawn where it was precisely so this would not be a refactor, and it was
not: all thirteen `kernel/*.c` compile for it with no `#ifdef`, and the
whole userland — fifty thousand lines of servers, libraries, applications
and Lua — needed about a hundred and ten lines of assembly and one `#if`.

`hal/pc/` is finished too. The four virtio drivers moved into a shared
`hal/virtio/` rather than being rewritten, with each board bringing its own
transport under them: fixed offsets from a device-tree window on one, a walk
of the PCI capability list on the other. Same sequence, every register
somewhere else. The measure is that the display harness passes the same
sixty-five checks on both boards in the same time, and `make test` runs
four harnesses on the x86 image.

**What it cost was device plumbing and two prose bugs**, and `docs/hal.md`
has all of them. The one worth repeating here is that none was about x86:
the worst — a scan that reset the keyboard on its way past — was latent on
ARM too, and survived only because QEMU happens to lay virtio-mmio windows
out in the reverse of the order the devices are given.

**SMP, and real parallelism - done on both boards**, with placement on by
default since 0.10.22; *Being built now* has where it stands. This entry said
x86-64's per-CPU state was not written yet, which stopped being true when
`swapgs`, the GS base and a TSS per core arrived.

**PowerPC, on a G5 or a G4 iMac.** Wanted, and it changes two things this
project has written down as settled.

*It is big-endian*, and would be the first. The audit in `docs/hal.md` was
done before there was any reason to need it and it holds: every
`string.pack` in the on-disk format carries an explicit `<`, a tree-wide
search for native-endian packs finds none, and the network stack builds
big-endian by construction with byte shifts rather than by relying on the
host. What would have to move is `runtime/include/endian.h`, which today
says little-endian because both targets are — it becomes per-architecture,
which is one file and the reason it exists.

*The G4 is 32-bit*, and `CLAUDE.md` says Kosmos is 64-bit and only 64-bit —
"a 32-bit machine is neither, because it is out of scope". That is a
principle in the way, and the rule for those is to say which one, say what
it costs, and decide deliberately rather than drift. The G5 (PPC970) is
64-bit and needs none of that conversation. A G4 does: `runtime/include/`
has two files that assert 64-bit outright — `inttypes.h`, whose `PRIu64` is
`"lu"` because both targets are LP64, and `math.h`, which `#error`s on the
`FLT_EVAL_METHOD` a 32-bit x87 machine reports. Neither is hard; both are
places the decision would have to be made on purpose.

**Real hardware.** `docs/targets.md` is the model and the two worked
examples — a Raspberry Pi 5 and an Alienware x14, which between them make
the case that drivers group by *what the device is* rather than by
architecture or by board: the x14 and QEMU's q35 share an instruction set
and almost no device, while the x14 and the Pi 5 share the entire USB stack
and no instruction set at all.

**Real hardware**, a Raspberry Pi 5. Chosen because it is hard: a desktop
that feels fast on it is a result rather than an emulator number. Every
performance question in this project is currently answered "measure it on
the Pi", and the Pi is not here yet.

**AGREED on 7 October - the versions of what is running, shown.** Diego:
"We need to make sure kernels image versions and disk image version are
shown in the os somewhere". The kernel and the system's image are one file
and already say their version - About, `neofetch`, the desktop's footer.
**What says nothing is `/Home`**: the stick's disk holds the installed
applications and the developer files, each tied to the build that made
them by its protocol stamp, and no file records which build that was - so
a netboot moved to a newer build than the stick's is found only when Doom
or `tcc` refuses "built for another Kosmos". So: `homeimage.py` (and
`make install-apps`) write the build that made the disk - version, build,
protocol stamp, date - into `/Home`; About and `neofetch` show the system's
version and the disk's beside it, and say plainly when they differ and
what that means; the boot's log says it too. After the M700's test of
0.11.38, on the next stick.

**AGREED on 7 October - the desktop is called Astra.** Diego: "the OS is
called Kosmos, the kernel is called Nebula, lets call our entire desktop
Astra". In `CLAUDE.md`, the glossary and the decision log the same day; on
the screen - About's and `neofetch`'s rows beside Kosmos and Nebula - with
the next revision. Should the window manager split (a display server in C
under a shell in Lua, asked the same day), both halves are Astra's.

**MEASURED on 7 October - Astra's split: a display server in C under a
window manager in Lua** (`testing.md` 18.438). Diego: "does it makes sense to
think about a migration of the window manager from lua to c? ... lua is
great for fast development of apps but not necessary efficient for system
components", then "lets measure the display server split and make a
choice". On the M700, under load and typing: 98.9% of passes under 1 ms,
none over 4 ms; the slowest passes collections of 1.6-3.1 ms about one and
a half times a second; composing (C) 80% of the busy time; key to screen
3.8 ms on average, 6.3 at worst. Not urgent on this machine; the slowest
passes are still the collector's, as the layer rule says they would be, and
the Pi 5, the target, is several times slower. **The choice made, on Diego's
ask: the split, in steps, designed first** - S0 composing's Lua garbage
(2.1 KB a pass, more than half of all of it) made smaller, which halves the
collections whatever comes next; S1 the design, `docs/astra-display.md` and
its diagram, for Diego to agree: what the display server in C owns (the
screen, surfaces, damage, composing, input routing, the frame path) and
what the window manager in Lua keeps (placement, focus policy, decorations,
menus, the Deskbar, the looks); then the steps it names, the desktop working
after each. The system drawn whole the same day: `docs/how-kosmos-works.html`.
**D0 DONE** (0.11.43, `testing.md` 18.439): composing makes 0.06 KB a pass,
the whole 0.9 on the M700 (was 3.5); the worst collection under 1.3 ms, the
worst pass no longer one; key to screen 2.5 ms on average. **D1 written**:
`docs/astra-display.md` and its diagram, four questions for Diego - the
split, who draws an ordinary window (every window itself is recommended),
the name, when.
**The order, Diego, 7 October**: "lets do tutorial and mail, then do the
astra window manager split. i need a mail client to work so its necessary",
and the split's reason in his words: "the split is an optimization and a
tidy and elegant split so we dont mix lua and c in places where should be
c and places where it should be lua". So: IDE tutorial part one, then Kosmos
Mail (designed first, built as an IDE project), then the split - D2 onwards,
with D1's remaining questions (who draws an ordinary window, the name) put
to him when its turn comes. **D1 DECIDED, 9 October**, on the Kosmos Board:
every window draws itself - "Every window draws itself (recommended)" - and
the server is **the window server** - "window server" - `windowserver` at
`/Running/windowserver` (`docs/astra-display.md`, *Decided*). D2 is next
after Mail.
**The order again, Diego, 8 October**: "do chrome step 3 first, then mail,
then the split" - the window manager's old chrome taken out first, which
is the split's own direction (every window drawing itself), then Kosmos
Mail, then D2 onwards. **Chrome step 3 BUILT** (0.11.85). **Mail designed and
AGREED the same evening** (`docs/mail.md`, `mail.html`,
`mail-architecture.png`): "as recommended, go ahead and build it" - M0 the
keyring's door for mail first. **M0 done** (`testing.md` 18.480). **M1
done**: the Mail Kit's reading, in C, `use("/Kosmos/Kits/mail")` (18.481).
**M2 done**: `imap.lua` and `smtp.lua` against `tools/mailpeer.py`, the
connection half shared with `http.lua` as `netstream.lua` (18.482). Next:
M3, `maild`. **M3 done**: `maild`, the Inbox kept as files with
their facts as attributes, IDLE, a notification for each arrival, and the
server's changes caught up (18.483). Started by hand or by `maild &` for
now: **starting it with the desktop goes with M4**, the window, where a
desktop suite can hold it. Next: M4.

**AGREED, 8 October - accounts added in Mail, IMAP first, POP3 later.**
Diego: "when ready lets configure my gmail account as the first account.
we need a way to add accounts and configure pop3 settings to add the
account", with Google's POP settings - and asked how Gmail should connect,
"IMAP first, POP3 later". So M4 gains **Add Account** (drawn in
`docs/mail.html`): Google with an app password and its servers shown
(imap.gmail.com 993, smtp.gmail.com 587), or any IMAP server by its
addresses; the password typed by Diego into the window and kept by the
keyring; `maild` signs in before the account is kept. **POP3 is its own
step after M9** - `pop3.lua`, POP3 in `mailpeer.py`, and a path in `maild`
that downloads without folders or flags (pop.gmail.com 995). Diego's own
Gmail goes in on the M700 once M4 is there, typed by him.
**M4 done** (18.484): the window, Add Account, `maild` started at login.
**M5 done** (18.489): HTML messages by the browser's engine, pictures
inside shown, the network's on Load Pictures.
**Agreed on 9 October, from the M700** (on the Kosmos Board): Mail's
**settings, a window of its own** - "in fact we dont have a mail settings
yet" - holding the accounts and **loading pictures automatically**, always
or for a sender ("can we set an option to load images automatically on
emails? like a setting in mail settings"), off by default because loading
tells the sender the message was read; **a wider scroll bar in the reading
pane**, easy to grab as macOS's ("almost impossible to grab"); and HTML
entities (`&zwnj;`) undone in an HTML message's preview. **Done the same
day** (0.11.93, 18.491): a newsletter wider than the pane fitted to it.
**Agreed on 9 October, for all of Kosmos - a click is a press and a release**
(Diego: "mouse click is working in mouse down not in a real click which is
mouse down+mouse up", "that is in all kosmos"): a button, a toolbar icon, a
row or a link shows pressed on the press and acts on a release over the same
control, moving off cancelling, as macOS, Windows and BeOS have it; menus
open on the press and choose on the release, drags begin on the press, a
click in text places the caret on the press. In the UI kit once, and in
`pixelkit` as one shared press-and-release that the windows drawing
themselves move onto. **And Mail's status bar** along the bottom, as the
browser's, saying what Mail and `maild` are doing ("mail app needs a status
bar at the bottom like the browser has"). **Built 12 October**
(`testing.md` 18.554).
**M6 done** (18.490): the composer, a library any application can open -
To, Cc and Bcc completed from the mail kept, Reply, Reply All, Forward,
drafts kept here and on the server, sent by `maild` from an Outbox, a copy
in Sent; `mail.build` in the Mail Kit.
**M7 done** (18.493): attachments opened, saved into Downloads, attached by
the paperclip or a drop from Tracker, carried by Forward; **Downloads a place**
(Diego, 9 October: "Create a downloads folder", "as we have a browser now").
**M8 done** (18.496): several accounts, All Inboxes and Flagged over them,
a search in a message's words and in all mail, the composer's From. Next:
POP3.
**POP3 done** (`docs/mail.md`, *POP3*): `pop3.lua`, POP3 in
`mailpeer.py`, a POP3 account in `maild` - its Inbox fetched and kept here,
a Sent of its own, a look every two minutes, a deletion here taken there -
and Add Account's third choice.
**Found on the M700, 9 October**: Add Account's Cancel removed an account
already kept when its address was added again (fixed, 0.11.104, 18.499).
**Still to do**: Sign In writes the password into the keyring before the
server has taken it, so a wrong one typed for an account already kept
replaces the right one; the old one should stay until the new one signs in.
**Diego's Gmail is in**, on the
M700 (0.11.87-0.11.88). Seen there and not yet done: some subjects begin
with "?" where, probably, an emoji has no glyph in the UI's face - to be
looked at with the message's own bytes before anything is changed.

**Noted, 9 October - a screen that arrives after boot.** The M700 restarted
overnight with its monitor off came up with no desktop: the firmware gave
no framebuffer ("[6/12] display ... none attached"), and the window manager
ended, "not given the screen". Kosmos asks the firmware for a screen once,
at boot; a display turned on later is never seen. A screen that comes and
goes needs Kosmos's own display driver on that machine (`docs/m700-2d.md`),
not the firmware's - nothing to do before then but restart with the monitor
on.

**The live list, 9 October.** Diego: "Let's keep a live list of items we
can see and maintain as our roadmap", "So you have the full list i can
check". Every item of this file - 494 of them on the day, done ones too -
is kept as a page he can open, filter, and change:
https://claude.ai/artifact/DzcP4dHurAvXE4xXfU5DAp (private to Diego). A
status he changes or an item he adds there is read back and written into
this file; this file stays the record, with the reasoning.

**AGREED, 10 October - the PDF reader made again.** Diego: "we need to
revisit our pdf reader which hasnt been updated since the first kosmos
builds", "it needs a menu, zoom, better navigation, window resizing, etc".
`pdfview.lua` is 370 lines from the first builds: no menu, no zoom, a page
at a time, a window that does not resize. **Designed first, as any app**
(`CLAUDE.md`): its feature set, a mockup in `docs/pdfview.html`, and its
architecture and diagram - what the PDF Kit, `pdfpage.lua`, the kit's
menus and the Open window already supply - shown to Diego before code. **Designed
on 13 October, for Diego to agree**: `docs/pdfview.md`, `docs/pdfview.html`,
`docs/pdfview-architecture.png` - and what is new is the PDF Kit's: a page's
text (`pdf.text`, through `ToUnicode`), the outline (`pdf.outline`), and
pictures drawn in a page, which every other user of the kit gains.
**Agreed 14 October** - Diego: "This is good".
To start with: a menu bar (File, View, Go), zoom (in, out, fit width, fit
page, actual size), scrolling through the document rather than a page at a
time, page thumbnails in a sidebar, go to page, the window resizable with
the pages laid out again, search in the text, and remembering where each
document was left.
**Step 1 built in 0.11.231** (`testing.md` 18.626): the kit's three -
`pdf.text`, `pdf.outline`, JPEG pictures in `pdf.render`. **Step 2 built in
0.11.232** (18.627): the window - menus, header, the whole document
scrolled, zoom, resize, the cache. **Step 3 built in 0.11.233** (18.628): the
sidebar, pages and contents. **Step 4 built in 0.11.234** (18.629): Find,
Copy, Go to page, Back, and `pdf.boxes`. **Step 5 built in 0.11.235**
(18.630): where each document was left and recent documents, through
`recentdocs.lua`. **Done**; next in the queue, Remote Screen.

**AGREED, 14 October - Kosmos on the Mac's network, writable, next** (before
Remote Screen). Diego, after the PDF reader: "i want to copy pdf from my mac
to kosmos but i dont see kosmos on the mac network", "why cant we write to
kosmos over smb yet?", "do N13 and N14 next" - and "also i dont have a way
in tracker to browse my network devices". So, from `docs/sharing.md`:
**N13**, the M700 announced (`_smb._tcp`, `_device-info._tcp`) and in
Finder's Locations; **N14**, `smbd` read-write - create, write at offsets
from a region, delete, rename, folders, size and dates, the Mac's `._`
and `.DS_Store` answered, writing only to folders marked so; and
**Tracker's Network made browsable**: the machines on the network listed
as places, opened to their shares, without typing an address first.
**N14's way, decided the same day**: the filesystem writes a file in
pieces at offsets (`DISK_OP_WRITE_AT`, `docs/diskfs.md`), rather than `smbd`
holding a copy in memory - Diego: "go with B". **N13 built in 0.11.236.**
**N14 built in 0.11.237.** **Tracker's Network view AGREED the same day**
(`docs/network.html`; Diego: "Mockup is great", "Every machine", "Cards",
"All"): All of the network shows every computer offering file sharing or
screen sharing as a card - its name, what kind of machine, what it offers,
signed in or not - beside the servers connected by address; double-click
opens its shares or its sign-in card; the sidebar keeps every computer
seen.
**Built in 0.11.238** (`testing.md` 18.633).

**Moved up, 14 October - Linux-on-Kosmos next**, ahead of Remote Screen and
Music. Diego: "can we prioritize linux on kosmos so we can run a web
browser ?". **Designed the same evening, for Diego to agree**:
`docs/linux.md`, `docs/linux.html`, `docs/linux-architecture.png` - three
virtio devices in the sandbox monitor (a 2D screen, a keyboard and tablet,
a disk on a file through `WRITE_AT`) and a Linux window; steps
L1-L6. **Agreed by Diego the same evening**: Chromium alone in `cage` for
now, what `cage` runs a setting ("i might want other apps as well"); guests'
disks on a drive of their own, `/Sandboxes`, a partition of its own rather
than files in `/Home` (his idea: "and not just 1 big drive", "that pollutes
the home?"), 32 GB; 2 GB of memory, one core until L6. **L1a built**
(`testing.md` 18.636): `/Sandboxes`, a second disk server on its own
partition, guarded as `/Home` is, and `tools/sandboxes_drive.py` (now
`tools/stick_drive.py --drive sandboxes`) to add it
to the M700's stick without touching `/Home` (Diego runs it once, with
`sudo`, when the stick is at the Mac). **L1b built** (`testing.md`
18.637): virtio-blk in the monitor, written in place, `sandbox disk new`
and `--disk`, and `diskask.c` - one C door to the disk protocol where four
servers had a copy each. **L2 built** (`testing.md` 18.638): virtio-gpu 2D
in the monitor, a screen region the window draws, and the Linux window -
Alpine's console in it. **L3 built** (18.639): keyboard and pointer by
virtio-input, from a ring the window writes. **L4 next**: Chromium - Alpine
installed onto Linux's disk, `cage`, Linux in the Deskbar, Downloads
shared, 2 GB - **Epiphany rather than Chromium** (Diego, 14 October: "chrome
is too big", "Your call"; `docs/linux.md`, decision 4). **The path built** (`testing.md`
18.640): disk made, Alpine set up on it from a repository, booted into
`cage` - proved with `foot`. **Left of L4**: Epiphany's own run (a longer
check outside the gate, then the M700), Linux in the Deskbar, Downloads
shared. Noticed: Alpine's `/init` asks `grep -q kosmos.<word>` for the
other words too (`screen`, `disk`, `net`, `share`), which a longer word
with the same start would match - to be read exactly, as `kosmos.root` is;
and a 26-pixel strip under `foot` in `cage`, to look at with L5's sizes -
still there after L5's resize, the same 26 pixels at 832x630, so it is not
the size but something constant (the window, or `cage`'s layout). **Downloads shared**: Kosmos's
`/Home/Downloads` is Linux's `~/Downloads`, read and write, carried into its
root at `switch_root`. **Keys in its applications**
(`testing.md` 18.649): cage fell over at the first key with no `/dev/shm`
for its keymap - mounted now, and Epiphany loads a page typed into it on
the M700. Noticed there: a line of example.com in a script with no font
in the image drawn as boxes - a font with wider coverage (Noto) among the
default packages, to look at.

**Agreed, 15 October - Linux's desktop apps, measured before anything
is made faster** (Diego: "lets make the measurements and understand if
its a real thing we might be using graphic apps or just text apps on
linux", and "having a usable linux experience in kosmos its a great plan
B" - since a browser is too hard to port: WebKit is millions of lines of
C++ on `fork`, sockets and signals, `docs/browser-engine.md`). Linux on
Kosmos is already right for services, Python and models; whether it is
right for graphical applications is what these say:

- **L6a, measured**: in the Linux window, the time from a key handed to
  Linux to its next frame, frames a second and the longest gap while a
  page scrolls, shown in its header; a script from the Mac running a
  fixed sequence on the M700 - pages loaded, scrolled, typed into - and
  writing the numbers down, with where the M700's processors spend the
  time while it runs.
- **L6b, more than one processor for Linux** - it has one (`vmm_x86.c`,
  `noapic nolapic`) and WebKit is three processes and JavaScript on it -
  if L6a says that is the bound.
- **L6c, no copies of a frame** - the window handing the compositor
  Linux's region rather than copying it - if L6a says the copies show.
- **The measure that decides it** (Diego, the same day: "one important
  measure is if epiphany in Linux on Kosmos (LoK) can play a youtube video
  at full fps and resolution"): a fixed YouTube video in Epiphany, the
  window at 1920x1080, its frames a second, the processors' shares and
  YouTube's own dropped frames. Wants GStreamer's decoders on Linux's
  disk, and **sound** - Linux has no sound device on Kosmos; virtio-sound
  into Kosmos's audio server is its own step.
- **Measured** (`testing.md` 18.654): keys 14 ms to the screen; pages
  fine; scrolling held by the test's own pace. **YouTube plays at 13-14
  frames a second with Linux's one core at 99% and seven idle** - so L6b,
  more than one processor, is what video wants. **Fixed** (`testing.md`
  18.655, 18.656): keys dropped when typed quickly - the window's ring to
  Linux now holds what does not fit; a file rewritten shorter in a shared
  folder keeping its old tail. **Open**: cage falling over once more
  while typing, waited for under `gdb` on the M700; letters drawn with
  dots above them in Epiphany's address bar (a font, to look at). **Diego
  uses it before L6b** (15 October: "let me use it myself for a bit
  before adding more processors").
- After them, agreed the same day ("go ahead with the plan"): kfs's
  unwritten extents, so a Linux disk is made at once, and the audit of
  every fixed number below.

**Noticed, 15 October - a program draws over the desktop.** `monitor`,
run at a prompt reached by telnet while the desktop ran on the M700, drew
its status bar across the bottom of the screen, under the Deskbar and over
the wallpaper: it is handed the screen (`kosmos: needs screen`) and writes
the kernel console's two reserved rows, with no compositor between. VNC
does not see it - it reads the desktop's picture, not the screen - and
the desktop never paints over it, so its last line stayed after it ended.
**Done the same day** (`testing.md` 18.648): while the window server
composes, a program that is not an application is not handed the screen.
Left: every program still has it otherwise, and an application has it for
its size alone - `needs screen` granted only on its declaration, once a
program that yields at NORMAL is not starved (`init.lua`, beside the grant). A window from a process
not handed the screen seemed to keep a picture after it closed; it did
not - `x86-scene` read its count at the wrong moment (`testing.md`
18.652). **Noticed there**: the gate's guests see this Mac's services by
mDNS through QEMU's user network - Tracker's sidebar gains and loses a
row for the Mac mid-suite. To decide whether a suite's network should be
sealed from the host's multicast.

**Noticed, 15 October - the kernel's scheduler checks fail under the
gate's load.** Three different ones, a gate each, and each passing alone
at once: "a processor held off is counted" (ARM), "a new thread avoids a
loaded core" and "game mode, given by a parent" (x86). They measure time
on a machine the Mac shares with ninety other suites; to be made to hold
on a loaded host - waited for rather than timed, as the rest of the gate
was made to (`testing.md`, the gate in five to ten minutes). **Two done** (`testing.md`
18.651): game mode waits for the thing; placement judged against what the
cores held. "A processor held off" left as it is - it measures five times
and is the host stopping QEMU, which it exists to count.

**Proposed, 14 October - every fixed number audited** (Diego: "why do we
have limits in the first place", "for things like memories, processes,
threads, etc?"). Two kinds: ceilings derived from the machine's memory,
which are the point - no program makes the kernel spend all of it - and
numbers that fell out of how something was built, which are defects: the
region index's gigabyte (`testing.md` 18.645), ARM's processes at 2 GB
(18.641). Proposed: Nebula and the servers read for every compiled-in
number - a sandbox's four folders and four ports among the known - each
removed, or derived from the machine, or kept with its reason written
beside it. For Diego to agree.

**Found, 14 October - three ARM suites broken while ARM was paused**
(since 8 October): `arm-queries` (the themes' folder listing), `arm-media`
(an MP3's cover drawn at its size) and `arm-synth` (Groove's bar). They
fail the same way with processes at the old address, so they are not the
move to 256 GB (`testing.md` 18.641). To mend when Diego resumes ARM. Later, when measured: the disk off the vCPU's thread, and the
disk server keeping a client's region mapped between requests.

**Found, 10 October - a question to an application waits for its tick.**
The launcher waited 840 ms of every press for the Deskbar to say where the
dock is (`testing.md` 18.512): a kit window answers `/Running/<name>` only
between its waits for events, and a window's wait is its tick - a second
for the Deskbar's clock. The launcher asks the window manager now; what is
left is every other question to an application - Preferences' writes to the
Deskbar as a slider moves among them - which want the window woken by the
question, not by its clock. To be designed: the window manager's held poll
answered early when the window's own door has a question waiting, or the
two waits made one.

**Dropped, 9 October, on the live list**: Mail built as an IDE project, and
Mail M9, shipped as an IDE example. Diego marked both dropped; Mail ends at
M8, then POP3.

**AGREED, 9 October - the Kosmos Board.** Diego: "Can we convert that into a
kanban style simple web app I can work in and add new features and
prioritize items?", "You need to be able to read it, modify it, mark done",
"The app needs to be accessible over internet", "design an api to access
it", and "start using it for our main roadmap and decisions kanban style
management system". Drawn first (https://claude.ai/artifact/DWT7DQk8hqQv6vJnrXDpiW:
the board, a phone, the decisions, the API); on **Cloudflare** - a Worker and
a D1 database, free - with its code in `tools/board/` (both Diego's choices).
Steps: B1 the API and its database, tested on this Mac; B2 the page, once the
drawing is agreed; B3 Diego's Cloudflare account and `wrangler login`, his;
B4 the database made, the live list imported, deployed - asked before each
deploy; B5 this file kept in step from it. **B1 done** (`test_board.py` 26).
Asked the same day: "can we have a way to know what claude is working on in
the kanban dashboard?" - so the board has a strip saying Claude's card, step
and what it waits on, the card marked, and today's work beneath; `/api/now`,
set by Claude at each step (`test_board.py` 32).
Then: "Let's add a way to know what's coming next after the current card
being worked by Claude and that can be deprioritized", "We need a queue to
lay out the work plan beyond the kanban cards", "The kanban basically
nurtures the queue" - so **Claude's queue**: cards and tasks in order, fed
from the board, reordered and emptied by Diego, taken from the top by
Claude; a queued card is Next (`test_board.py` 43).
Then, asked where things are discussed before they become features: here,
in the session, and - "Yes do that", "I love the idea of a discussions
page where we can brainstorm ideas in an orderly way and structure that
then the become features" - **Discussions** on the board (open, shaping,
ready, became cards, parked; the idea, what it is for, a summary Claude
keeps, options with gains and costs, open questions, the conversation,
Make it a card) and **talk on any card** from any device, Claude answering
there; `/api/waiting` says who owes a reply (`test_board.py` 55).
The mockup agreed the same day - "i like how it is right now the mockup",
"the real chatting happens in claude code directly as it is now" - with
two more: cards dragged between columns and within one as on Trello, Next
being Claude's queue so a drop there queues the card where it landed
("i need to be able to drag and drop cards", "like trello"); and files on
cards and discussions - screenshots for reference, and Claude's of its
progress and finished work (`test_board.py` 73).
**B2 done** - the page, `public/index.html`, as drawn: Discussions, Board,
Queue, Decisions and API; cards dragged with a mouse or, on a phone, after
a third of a second's rest, onto a column or its tab; files attached,
pasted or dropped, pictures shown as thumbnails; refreshed from
`/api/changes` every fifteen seconds. `test_page.mjs` drives it in
headless Chrome from `test_board.py` (84). **B3 and B4 done** the same
day: Diego's Cloudflare login, the database made, the live list imported
(494 cards, the queue, ten decisions), Claude's key, and - Diego's yes -
deployed - its address kept on the Mac, `~/.config/kosmos-board/url`, and not in this public
repository (Diego's choice). B5 from now on.
The same afternoon, asked "how do i know in kosmosboard if claude code is
waiting for me": **Needs you**, one amber button in the header counting
what Claude stopped for, the open questions, and the cards and discussions
where Claude asked, listed together; and - "it needs a horizontal
scrollbar" - the board fitted to the window, each column scrolling its own
cards under a sideways bar always shown (`test_board.py` 87).

### The optimisation phase - after the applications

**AGREED on 7 October - applications first, then a phase of optimising.**
Diego: "I want to keep building apps that makes the os useful and
productive before entering an optimization phase", and dynamic linking
held for it: "Let's hold this now and add it to the roadmap as an
optimization phase for kosmos". What waits here waits on purpose, until
the applications make the system useful, and is not pulled forward.

- **Dynamic linking: a C module loaded into a running process**, as Lua's
  manual has it (`luaopen_x`, PiL chapter 26) - asked 7 October after the
  three kinds of project were built. Today every TinyCC project is an image
  of its own carrying the whole runtime, about 20 MB to add a few KB of C,
  linked in about 220 ms under QEMU; and the developer files carry the
  21 MB `runtime.o` for it. Checked the same day: TinyCC writes shared
  objects for both processors (`-shared`, `R_AARCH64_JUMP_SLOT`,
  `R_X86_64_JUMP_SLOT`), and the kernel already copies an image into pages
  a process cannot write (`SYS_SPAWN_IMAGE`). **The steps**, as estimated:
  D1 a system call that copies a prepared region into the caller's own
  pages at an address it chose, code read-and-execute and data read-write;
  D2 the runtime's symbols published, a table made by linking twice as
  Linux's `kallsyms` is; D3 the loader in C, which relocates while the
  bytes are still an ordinary region and then has D1 seal them - held on
  the Mac to TinyCC's real output for both processors, since a wrong
  relocation runs at the wrong address and says nothing; D4 `use("x.so")`
  calling `luaopen_x`; D5 the IDE and `tcc` building `.so`; D6 the
  documents. **What is Diego's first**: the principle "no process writes
  code and runs it" would become "code is executable only through the
  kernel's copy, never from pages a process can write" - which still
  forbids a JIT. Designed first (`docs/dynlink.md`) when the phase comes.
  Also asked: whether `KOSMOS_KIT` should take a manual-style
  `luaopen_<name>` as well, and whether the Window Kit's calls should take
  the `lua_State` explicitly.

### The browser

- **FOUND on 5 October - a page from the network can link to a file on
  this machine.** Found by the review of second copies (step 3 after 0.11):
  the browser's `resolve` now refuses a scheme other than the page's own,
  http, https and `asset:`, and a redirect, a refresh, a picture and a link
  on a page `web_paint.c` laid out all go through it - but a link on a page
  NetSurf lays out goes through `from_ns` alone, so a remote page can lead
  to a `file:` address. Routing those through `resolve` would refuse the new
  tab's own links to local files, which are pages Kosmos made; so the rule
  wanted is by where the page came from - a page from the network may not
  open one from this machine - and it is checked where the link is
  followed, for both engines at once.
- **The browser, end to end, is the work now** (Diego, 14 November 2026:
  "Let's finish the browser now end to end which is the most importante
  part of the os now for a daily driver usage"). `docs/w7.md` is the order,
  as `webkit.md` had it and Diego confirmed the same day:
  **W7a** WebKit2's three processes on endpoints and regions,
  **W7b** pages from the network through WebKit's own `NetworkDataTaskCurl`
  (cookies, HTTPS, the cache), **W7c** the window (`jetski.elf`, painting,
  input, the address field), and **W7d** a day's browsing (tabs, history,
  bookmarks, downloads, find, zoom, the session restored, HTTP/2). Then
  W8's live sites with content blockers, and video M2-M5 as their
  prerequisites land. A browser in one process was the alternative. It was
  refused because WebKit's in-process curl loader has been removed
  upstream, so it would have meant a second loader, thrown away later.
  **W7a built in 0.11.411** (`testing.md` 18.806): WebKit2's UI, web and
  network processes on Nebula - the connection as two rings, pulses and
  calls; the launcher on `SYS_SPAWN` handing each role only what it may
  reach; a page painted in a web process and shown by the UI process pixel
  for pixel as GTK's; a web process ended and the page loaded again in a
  new one (`x86-webkit2`). **Left from W7a**: WebKit's own `ConnectionTests`,
  `ArgumentCoderTests` and `EventTests` in the guest, with a ring advanced a
  message early as their control (`w7.md`); nothing reaps an ended web or
  network process yet; and WebKit's user agent quirks for the sites that
  need them, with W7d.
  **W7b begun, 14 November** (0.11.412): pages and what they name over
  HTTP, through the network process - a pipe in the POSIX layer for
  curl's wake-up, the stack nudged for a poll on pipes and sockets, and
  WebKit's `RedBlackTree::remove` made to reset what it removes (patch
  0023); `x86-sites` holds WOFF2 and AVIF reference pages loaded by URL.
  **HTTPS, 14 November** (0.11.413): Mozilla's roots built in and
  authorities added in `/Home/Settings/JetSki/Certificates/`, `x86-sites`
  over TLS with a refusal; `example.com` from the internet. **Next, in
  Diego's order** ("window then jit", 14 November): W7c, the window; then
  the JIT; cookies, the disk cache and the live sites on the M700 after.
  **Fonts as files, 14 November** (0.11.414): `/Kosmos/Fonts`, where WebKit
  looks, so Wikipedia's page from the internet paints with its words.
  **W7c begun**: `jetski.elf` and `/Home/Apps/JetSki/jetski.lua`, a page
  in a window below the address field (`x86-jetski`). **Owed by its first
  slice**: the window runs WebKit's loop a few milliseconds a pass, so it
  waits a slice at most for the desktop and spends those milliseconds when
  idle - one wait on both the window manager and WebKit's processes is the
  fix (*Nothing waits*); and the chrome is a second copy of the NetSurf
  Browser's header, to become one door when W7d's tabs arrive.
  **W7c's input** (0.11.416): the pointer, the wheel and keys, into WebKit
  through patch 0024 and `WKPageKosmos`, and a Kosmos `WebPage` whose keys
  edit (PlayStation's typed nothing); `x86-jetski` clicks a link, turns
  the wheel and types into a field. **Fixed, transformed and
  translucent elements painted** (0.11.417, patch 0025: no compositing on
  Kosmos). **Owed**: Google search - the page loads and its script runs,
  and Google answers with its robot check, whose reCAPTCHA box is drawn
  empty. **Cookies** - *done, 0.11.418*: none was kept at all, because
  WebKit names a cookie file for a data store only on Cocoa and the curl
  network process fell back to `cookie.jar.db` in no folder; JetSki's
  data store keeps them in `/Home/Settings/JetSki/cookies.db`, and
  `x86-jetski` holds a server's cookie and a script's to the next request
  and the file on the disk. **Google still answered with its robot
  check with cookies kept** - it is not the user agent (Safari's own got
  the same page) and not this network (a desktop browser here gets
  results): Google's script runs a check of the browser, and three things
  JetSki said of itself are what a headless robot says - `navigator.platform`
  empty, the window's outer size nought, and a canvas that read back as
  `data:,`. *Done, 0.11.418* (`testing.md` 18.813): patch 0026 names the
  platform "Kosmos x86_64", JetSki tells WebKit its window's frame, and
  Skia's encoders are built (`USE_SKIA_ENCODERS`, with libwebp's mux); held
  by `x86-jetski`. **Google's search answers with its results.** What a page still finds missing beside a desktop browser:
  WebAssembly (with the JIT), WebGL and Web Audio (`AudioContext`) - each
  its own step, and each a mark a robot check may read. **Diego, 14
  November: "I want youtube working next", "And Google"** - so Google's
  search and then YouTube (`docs/media.md` M2-M5) come before the JIT.
  Still owed by W7c: the pointer's shape over a link; the right
  button's menu; and the keys' up and down being one press - Kosmos's
  keyboard says a key, not when it was let go.
  **Split `x86-cafesa3d-2`** (found 14 November, `testing.md` 18.807): 232 s
  alone, and hung past 720 s in the 0.11.412 gate saying nothing - into
  halves that run side by side, each printing its steps as it passes, so
  slow and hung can be told apart.
  **And `x86-film`'s clock** (0.11.415, `testing.md` 18.810): "a 3.00 s
  film took 2.87 s" under the full gate, passing alone - a tolerance that
  holds on a loaded machine, or the film's own clock measured rather than
  the wall's.
  **JetSki as optimised as it can be** (Diego, 14 November 2026: "make
  sure our jetski code is as optimized as possible"). Agreed as a part of
  the browser, not an afterthought: each item measured on the M700 and the
  ThinkPad, never under TCG, before and after, and kept only if it pays.
  Today's build leaves all of it on the table:
  - **A frame's copies, then the GPU - AGREED 17 November 2026** (Diego:
    "copies first, then GPU", after `testing.md` 18.852 found no layers to
    composite and scrolling 1.6% busy on the M700; `webkit.md` *Fast*).
    **1a** a scrolled frame timed stage by stage (web process paint and
    send, UI incorporate and scroll, `WKPagePaintKosmos`, commit), a
    `webkit:` line; **1b** the copies out - the update's region reused
    rather than made per update, the backing store scrolled in place, only
    damage drawn into the window and committed; **1c** the page drawn into
    the window by the GPU (`GPU_OP_BLIT`/`GPU_OP_DRAW`), the processor where
    there is none. Each measured on the M700 before and after. **1a built in
    0.11.454** (`testing.md` 18.853-18.854): `webkit: frames` lines with
    the trace on, patch 0038 inside WebKit. Found: of a scrolled frame's
    13.9 ms, about 2.5 are work and 11 waiting - JetSki runs WebKit only in
    a slice after each poll of the window manager. No suite holds the
    lines yet; one is owed if they stay. **Then the waiting, first - AGREED 17
    November** (Diego, "Fix the waiting first", over 1b and 1c): JetSki
    woken as soon as either the window manager or WebKit has news, rather
    than polling and running WebKit in slices; then 1b and 1c as agreed. **Built
    in 0.11.455** (`testing.md` 18.855): a connection's news pulses the
    window manager, which answers JetSki's poll - wheel to picture 14.1 ms
    to 9.4 on the M700, idle still idle. Found on the way and fixed: WTF's
    `MonotonicTime` was the wall clock on Kosmos (patch 0040). Still owed:
    a suite that holds the wake (a control that leaves the code out and
    sees the slice late), and `poll_wait_ticks` lengthened once WebKit's
    own timers also wake the window. And `x86-automate` failed once under the
    whole gate's load (0.11.455's prepush: telnetd not listening within
    120 s) and passed alone in 75 s - a load flake beside `x86-ahci`'s.
    **1b built in 0.11.456** (`testing.md` 18.856): the backing store
    drawn and scrolled without a copy (patch 0041), the update's region
    used again (0043), only the page's changes drawn into the window and
    committed, each of its two buffers owing what it has not drawn, and a
    wheel turn no longer drawing a frame of its own. Wheel to picture on
    the M700: a plain page 5.7 ms to 2.5, Wikipedia 7.5 to 5.0-5.7; a
    still Wikipedia 0.08 Mpx a frame rather than the window's 0.96. Held
    by `x86-jetski`'s `changes` step, controls `wholly` and `owing-one`.
    **1c changed - AGREED 17 November** (Diego chose "No copy at all"
    over the GPU copy as written and over skipping 1c): after 1b the copy
    of the page into the window is about 0.7 ms a frame, and the blitter
    reads an application's buffers slowly (`m700-2d.md` 6b). So the page
    is not copied at all: WebKit's backing store is handed to the window
    manager as a second surface inside JetSki's window, at its place below
    the strip, and composed straight to the screen - by the render engine
    in GPU composing, by the processor everywhere else, QEMU included. No
    application gets the GPU driver, and it is the shape WebKit's layers
    can use later. A shared piece (the window manager), so the whole gate.
    **Two page buffers**, the same day (Diego: "Two page buffers", once
    composing from WebKit's one store was shown to tear a scroll). **Built
    in 0.11.457** (`testing.md` 18.857): the window manager's inset (a
    second region of two buffers at a rectangle of a window's picture,
    the buffer shown named), WebKit's store as two buffers in it (patch
    0044), and JetSki showing the page through it whenever nothing of its
    own covers it. On the M700 the page is drawn into the window 0 times
    (1b: 0.7 ms a scrolled frame), wheel to picture 2.7 ms on a plain
    page; a still Wikipedia's 598 pictures in 24 s all reach the screen
    without JetSki. Held by `x86-jetski`'s `changes` step, controls
    `no-inset` and `forgetting`. Still to see: whether the blitter takes
    the inset's pieces (its check passed, 0 pixels different).
    **Wikipedia's whole-view repaint was not layers** (0.11.459,
    `testing.md` 18.859): WebKit laid out every sticky box on every
    scroll, and the grids they sit in repainted their items whole. Patch
    0045 places them instead: rendering 1.2 ms to 0.5, wheel to picture
    5.3 to 4.7-4.9. What is left of a scroll there is painting the view. **And
    the half-second freezes** (0.11.460, `testing.md` 18.860): drawing a
    page with no picture yet made WebKit wait up to 500 ms for one; patch
    0046 draws nothing instead and keeps a visible page's picture - on
    the M700 four paints of 126 ms (worst 501) became 0.6 (worst 0.8). Its
    prepush lost four suites to load, each passing alone in 88 s:
    `x86-ahci` (as before), `x86-profile` (730 samples where 1050 were
    due), `arm-sandbox` (cut short at 219 of 220) and `x86-script`
    (Cafesa3D's typed script arrived with a syntax error) - with the disk
    at 97%, 6.3 GB free.
  - **JavaScriptCore's JITs - required** (Diego, 14 November: "JavaScript
    need JIT for sure"). **Step 1 built in 0.11.449** (`docs/jit.md`,
    `testing.md` 18.846): Baseline and DFG together - on 64 bits the
    Baseline JIT uses DFG's types, so (1) and (2) below became one step -
    on the separated heap, held to test262 and `x86-jsc` with a control.
    **Measured on the M700** (18.847): script 3.4 times faster, the 23
    sites no faster - so the five-second sites are not waiting on
    JavaScript. **Next: each load measured by stage** (network, parsing,
    style and layout, painting, the hops between processes) before FTL or
    WebAssembly, which speed up the stage that is not the slow one. Built on
    Nebula's W^X as it stands: the code pool mapped twice, written through
    one mapping and run from the `MEM_MAP_RX` one - JavaScriptCore's
    `ENABLE_SEPARATED_WX_HEAP`, iOS's shape, with its Mach remap ported to
    `SYS_MEM_MAP`. Steps: (1) the separated heap on Kosmos, and the Baseline
    JIT with LLInt in assembly, held to test262 as `make test262` holds
    the interpreter, and to `x86-webkit2` and `x86-sites`; (2) DFG;
    (3) FTL; (4) WebAssembly, BBQ then OMG, with bounds checked in code
    since Kosmos has no signals; VM traps by polling for the same reason.
    Each step measured on the M700 against the interpreter. **After W7c's
    window** - Diego, 14 November: "window then jit" - so the browser is in
    use first and the JIT speeds up something already used. If the two mappings cannot work, one region writable and
    executable is the fallback, and that is Diego's decision then.
  - **Every request pays the disk** (16 November, `testing.md` 18.848 and
    18.849): the disk cache's lookup and store cost each request about
    50 ms on the M700. **Chosen first** (Diego, 16 November: "SATA by
    interrupt" over the lock and HTTP/2; the emptied cookies left empty).
    **Built, 0.11.451**, in two parts, the second found by the first:
    - *SATA by interrupt*: `ahci` arms every port's completions and
      errors and waits on the controller's line, with a look once a tick
      for an interrupt that never comes; the suite counts the waits each
      ended. It bought 43 ms to 36.
    - *A large folder kept*: what was left was the disk itself, 86% busy
      during a page - `diskfs`'s cache kept only reads of four blocks, and
      WebKit's cache folder of 3,606 records is forty, so it was read from
      the disk at every path through it: 450 MB each time a network
      process started. `kfs` now marks a directory's read as one to keep
      and the cache keeps it whatever its size, in 4 MB found by a hash.
      A 10 KB request 43 + 30 ms to 4 + 2, eight at once 523 ms to 28.
    Left, each its own item when its time comes: requests held while a
    command runs and NCQ (*SATA* below); a folder's listing sorts the
    whole folder for every page of it; `ls` on that folder still takes 26
    s; something reads 2 MB from `/Home` every eleven seconds while the
    machine is idle; and our `link` refuses and `st_nlink` is always 1,
    so WebKit's blobs - one body shared by several records - are never
    used and each record holds its own copy.
  - **The screen suites look for blue in a fixed box** (16 November,
    18.849): `run_screenshot.py`'s boot check wants the stage lines' blue
    in the top-left 200 by 400 pixels, and three new lines from `ahci` at
    boot scrolled them out - every `x86-display-*` suite and
    `x86-virtio-gpu` failed on it. The driver says one line now; the
    check should find the stage lines wherever the log has put them.
  - **A lock that outlives its holder** (16 November, 18.848): SQLite is
    built with `unix-dotfile` locking, whose lock is a folder; a process
    killed holding it leaves it for ever, and WebKit's cookie store then
    deletes `cookies.db` as corrupt and keeps no cookie. What a lock
    needs here is to end with its process - a lock `diskfs` holds for a
    caller, released when the caller's endpoint ends, as an endpoint
    ends with its process (0.10.30) - and then SQLite's own `unix` VFS
    over it. For Diego to choose, since it is a new thing `diskfs` does.
  - **WebKit's own allocator.** bmalloc/libpas is off and the libc's
    `malloc` stands under every allocation; libpas wants wide address
    reservations, which `vmm` can be taught to give.
  - **The link**: `--gc-sections` (already noted above), then ThinLTO
    across WebKit, Skia and the W5 libraries, and identical code folding -
    smaller images, a quicker spawn of every web process.
  - **The vector units**: WebKit and Skia built for the processors these
    machines have (x86-64-v3 with AVX2 where present, with Skia's own
    runtime choice kept), and the pixel paths checked for SIMD, as
    `gfx.c` is.
  - **One copy of the code in memory**: every web and network process maps
    the same image; its text shared between them rather than loaded per
    process, if it is not already.
  - **A profile before guessing**: `make remote-profile` on the M700, pointed at a
    web process loading a real site, so the next item is chosen by where
    the time is.
  **Found on the way, for W7c's *Fast* work** (14 November): the WebKit
  images are large - `webkit2test.elf` maps 159.6 MB, 154.5 of it code and
  read-only data, against 44 MB for the whole system's image - and WebKit
  is compiled with `-ffunction-sections -fdata-sections` while the link
  has no `--gc-sections`, so every function compiled is linked whether
  anything calls it or not. Every web and network process maps that image
  as it starts, which a page waits for. Measure the saving, then take it;
  then whatever else the map says.
- **JetSki - WebKit, ported natively - AGREED on 11 November 2026.** Named
  JetSki by Diego the same day: "because us super fast!". Diego: "I need a
  new web browser that is current and usable like safari or chrome", "We need
  to port either one to kosmos and have a proper browser"; asked Chromium or
  WebKit, **WebKit** after its PlayStation port (curl, Skia on the processor,
  JavaScriptCore with no JIT, WebKit2's processes on endpoints and regions),
  and **design then build**. This replaces item 2 below (a light browser of
  our own); Epiphany in Linux on Kosmos is the browser until it lands.
  Designed first, as every app is: `docs/webkit.md` (feature set,
  architecture, steps), `docs/webkit.html`, `docs/webkit-architecture.png`.
  The steps, each with its tests: **W1 the C++ runtime** (libc++ and
  libc++abi, exceptions with `.eh_frame` kept, static constructors,
  `thread_local`); **W2 the kernel's three** (a futex, memory reserved then
  committed and protected, a thread suspended to read its registers);
  **W3 the POSIX layer in the process** (pthreads, `mmap`, files and
  directories through the namespace, BSD sockets over the Network Kit,
  time, `getenv`); **W4 JavaScriptCore**'s `jsc` with no JIT, then
  test262's share; **W5 the libraries** (ICU, HarfBuzz, FreeType,
  libpng/jpeg/webp, curl on the TLS Kit, Skia); **W6 WebCore draws a page**
  headless into a region; **W7 WebKit2** - its UI, web and network processes
  on endpoints and regions - and **the window**; **W8 the sites**: Gmail,
  Docs, Claude, Gemini, YouTube by MSE on the FFmpeg kit. The image ceiling
  goes with W1 (JetSki is an installed `jetski.elf`, as Doom is).
  **The design agreed on 11 November** (Diego: "yes go ahead, tabs in the
  band, openssl", and "make sure is blazing fast, optimized and renders on the
  gpu when needed for extra speed"): tabs in the window's band; **OpenSSL as
  the system's one TLS**, the TLS Kit moved onto it after W5; and speed by
  design - LTO, the libraries' own SIMD chosen by CPUID, tiles painted on
  every core, nothing copied that can be shared, and **the GPU where it
  pays**: layers composed and pictures scaled by Compute Kit kernels, video
  in hardware when the M700's video engine is driven, Skia's GPU backend
  once a Vulkan or GL driver exists (`docs/webkit.md`, *Fast*). **Built so
  far**: W1a, an image's gigabyte (0.11.364); W1b, constructors, unwinding
  tables and thread variables (0.11.365); W1c, libc++, libc++abi and
  libunwind vendored and built for Kosmos, `make cxx-runtimes` (0.11.366).
  W1d, C++ run in the gate, `cxxtest.elf` (0.11.367) - and with it a hang
  in Nebula fixed: a caller whose call was taken by a process that ended
  waited for ever (`testing.md` 18.762). **W2 next**, Nebula's three, each
  Diego's to agree in detail: *designed 11 November in `docs/w2.md`* - a
  futex, memory reserved / protected / released (never W and X at once),
  and a thread suspended and its registers read; eight syscalls, about
  670 lines. **Agreed 11 November** ("yes to all"), with the stack window
  capped at 64 GB and the JIT's W^X by two mappings. **W2a, the futex,
  built** (0.11.369, `testing.md` 18.764), malloc's lock on it - and an
  older race in a process's end found and fixed on the way. **W2b, reserve,
  protect and release, built** (0.11.370, 18.765), thread indices given
  back as they are collected; `SYS_MEM_MAP`'s RX flag built (0.11.371,
  18.766), one region writable at one address and executable at another;
  **W2c, a thread suspended, its registers read and resumed, built**
  (0.11.372, 18.767) - **W2 is done**; W3, the POSIX layer inside the
  process, next - **its line agreed 11 November** (Diego: "Amend the
  principle"): the POSIX names inside a process for ported code, in
  `runtime/posix/`, and `fork`, `exec`, signals, a global tree and
  descriptors crossing processes still never (`design.md` §17.3).
  **Designed in `docs/w3.md`**: W3a pthreads, W3b `mmap` on W2, W3c time
  and the environment, W3d descriptors and files on **a Storage Kit in C**
  (agreed 11 November; the Lua namespace's disk and ram encoding to move
  onto it after), W3e sockets and `poll` on `netclient.c`; tested by
  `posixtest.elf` in the gate. **W3a, pthreads, built** (18.768): threads,
  mutexes, conditions, rwlocks, once, keys and `getattr_np` in
  `runtime/posix/`, ten checks on both boards; **W3b, memory, built**
  (18.769): `mmap`, `munmap`, `mprotect`, `madvise` on W2, and
  `RESERVE_DISCARD` for `MADV_DONTNEED`; a W3a race found and fixed
  there (a detached thread's record written after it was freed). **W3c,
  time and the process's facts, built** (18.770): `nanosleep`, `getpid` on
  a new `SYS_SELF`, `sysconf`, `uname`, `getrandom`; `getenv` stays NULL.
  **W3d1, the Storage Kit, built** (18.771): files by path from C and
  from any thread, over `/Home`, `/Temporary` and `/Kosmos`, the mount
  table handed over once by the runner; `ramproto`'s `RAM_KEEP` and
  `RAM_CUT`. **W3d2, descriptors, built** (18.772): `open`, `read`,
  `write`, `lseek`, `stat`, `dup`, `fcntl`, `opendir` and the rest in
  `runtime/posix/fd.c`. **W3d3, `stdio`, built** (18.773): streams over
  descriptors, 4 KB buffered, replacing the runtime's all together where
  the layer is linked. **W3d4, one door, built** (18.774): the
  namespace's copies of the disk's and memory store's wire layouts gone,
  `sys.disk_call` and `sys.ram_call` asking through `diskask` and a new
  `ramask`. **W3e, sockets and `poll`, built** (18.775): sockets as
  descriptors on `netclient.c`, now safe for threads, `poll` over sockets
  and files, `getaddrinfo` on the stack's resolver; `SOCK_DGRAM`, IPv6
  and `select` wait for a port that asks. **W3 is built.**
  **W4, JavaScriptCore, next** (`docs/w4.md`): ICU 79.1 first, which WTF
  and JavaScriptCore include from their first file; then WTF and
  bmalloc, JavaScriptCore with the LLInt and no JIT, `jsc` running a
  script in an image of its own, and test262 counted. **Their source
  fetched, not committed** (Diego, 11 November): release tarballs in
  `build/downloads/` held to their published SHA-256, WebKitGTK 2.54.2's
  for the JSC-only port. **W4a, C++'s threads, built** (18.776).
  **W4b, ICU, built** (18.777): ICU 79.1's `common` and `i18n` compiled
  by `tools/icu_build.py`, its data carried in the image, and answering
  on Kosmos exactly as on this Mac - Swedish's `ä` after `z`, Thai broken
  by its dictionary, French's narrow space.
  **W4c, WTF and bmalloc, built** (18.778):
  - WebKitGTK 2.54.2's WTF and bmalloc for both processors, by
    `tools/webkit_build.py`, from five patches applied to a copy of the
    release.
  - A thread is suspended by Nebula and its registers read, with no
    signal anywhere.
  - libc++ has `std::filesystem`, on POSIX `at` calls and `sendfile`.
  - `wtftest.elf`'s sentence passes on x86-64 and AArch64, and each of
    its three controls bites.

  **W4d, JavaScriptCore, built** (18.779):
  - JavaScriptCore with its interpreter for both processors, from six
    more patches.
  - `jsc.elf` is installed in `/Home/Apps/JSC` beside `jsc.lua` and
    drives the engine through its public C API.
  - A script with closures, classes, generators, a Proxy, a regular
    expression, Intl, a BigInt, the collector and `async` prints on Kosmos
    what Node prints on this Mac, and each of its three controls bites.

  **W4e, test262, built** (18.780; outside the gate, Diego's choice on 12
  November): `make test262`, 22,408 of 23,015 language tests passing in
  two minutes in eight guests, held to `bench/test262.json`. `$262` is in
  `jsc_kosmos.cpp`. On the way, `mprotect` of no bytes succeeds as on
  Linux.

  **W5**: the libraries, planned in `docs/w5.md` (W5a pictures,
  W5b the Text Kit's engines, W5c SQLite, libxml2 and libpsl, W5d OpenSSL
  and curl, W5e Skia), fetched as W4 is, with zlib 1.4 under them (Diego, 12 November).

  **W5a, the pictures, built** (18.781): zlib 1.4, libpng 1.6.59,
  libjpeg-turbo 3.2.1 and libwebp 1.6.0, each with its vector code, built
  by `tools/w5_build.py`. 216 test pictures from the four releases say 439
  lines in the guest, every one what they say on this Mac (`x86-pictures`).
  TurboJPEG is left out, so there is no second PNG reader or deflate inside
  libjpeg-turbo.

  **W5b, the text, built** (18.783): FreeType 2.15.0 on W5a's libpng and
  zlib, and HarfBuzz 15.1.0 on FreeType. HarfBuzz's own shaping suite,
  7,761 cases, every one the glyphs it expects, in the guest as on this
  Mac, through a C driver doing what `hb-shape` does (`texttest.c`), and
  FreeType rendering all 545 of the suite's fonts (`x86-text`). libm gained
  `hypotf`, `roundf` and `scalbnf` from musl.

  **W5c, SQLite built** (18.784): SQLite 3.54.1 with the dotfile lock as
  its default, since the servers keep no locks, and its temporary files in
  `/Temporary`. Its own `fuzzcheck` - 46,391 tests over eight databases,
  none failing - and `speedtest1 --verify`, its hash this Mac's, in the
  guest; two connections' lock; rows read back after a reboot (`x86-sql`).
  On the way the POSIX layer's `stdout` spills when the console refuses it,
  an unlinked open file lasts until its last close, and `realloc` moves a
  large block with room to grow.

  **W5c, libxml2 and libpsl built** (18.785): libxml2 2.15.4 by its own
  CMake and libpsl 0.23.3 with its list built in. libxml2's own `runtest`
  - 60 sections, 3,886 tests, no errors or leaks - and libpsl's five tests,
  324,516, every count this Mac's, in the guest (`x86-xml`). The POSIX
  layer gained `glob` and `fnmatch` (held to this Mac's, `test_glob`), a
  `setenv` that refuses, and an `fscanf` that says when the file ended; a
  ported program's `main` is run one way for every kit
  (`posix_program.h`).

  **W5d, OpenSSL built** (18.786): OpenSSL 4.1.0 by its own `Configure`
  with Kosmos's targets, its assembly kept. Its own `evp_test` over every
  vector file (13,399 vectors), `bntest` and `sslapitest` (6,875
  results), every line this Mac's, in the guest under `-cpu max`
  (`x86-ssl-evp`, `x86-ssl-slow`, `x86-ssl`). The POSIX layer gained
  `select`, `gethostbyname`, `getservbyname` and, on ARM, `getauxval`;
  `signal.h` joins `sys/ioctl.h` as a header that refuses.

  **W5d, curl built** (18.787): curl 8.23.0 by its own CMake on OpenSSL,
  zlib and libpsl; its own program in the guest fetching over HTTPS from
  this Mac - plain, gzip'd, chunked, redirected, cookies held to libpsl,
  three certificates refused, 8 MB - every command this Mac's (`x86-curl`).
  Its CMake trials are linked against a stand-in for the image, so what it
  is told exists does.

  **The gate's budget** (18.789; Diego, 13 November, "1"): a ported
  library's suite runs only when what it stands on changed - the runtime,
  the toolchain, its build script, kit and runner - fingerprinted from git
  against its last pass; `LIBS=1` and `make prepush` run them all. Done.

  **W5e, Skia built** (18.790): Skia as WebKitGTK 2.54.2 carries it
  (milestone 154), by WebKit's own CMake beside WTF, its fonts from a
  folder through W5b's FreeType, built as Unix, its five stream users
  patched for a libc++ without localization (`0012-skia-on-kosmos.patch`).
  Eight scenes - paths, strokes and dashes, every gradient, text, libpng's
  and libjpeg-turbo's pictures through Skia's codecs with each sampling,
  blends, layers, clips, blurs, a recording, linear sRGB - every pixel as
  the same file draws them on this Mac, built for x86-64 and run under
  Rosetta (`x86-skia`). On the way: thirteen more of musl's maths,
  `fenv.h`'s flags, counting semaphores, `malloc_usable_size`, the C
  locale's `newlocale`, and a file mapped privately by reading it. **W5 is
  done.**

  **Follow-ups from W5e** (18.790):
  - *Skia's encoders* (PNG, JPEG, WebP out), which want libwebp's `mux`
    library built beside the rest of W5a.
  - *libc++ with localization*, so `<sstream>` exists and Skia's five
    patched files are as they ship - and whatever else a stream is in.
  - *Skia for AArch64*, and `arm-skia`, when ARM's tests resume.
  - *A file shared* (`MAP_SHARED`): the servers handing out a file's
    pages. Nothing has asked for it yet.

  **W6 - WebCore draws a page**, planned in `docs/w6.md` and decided by
  Diego, 13 November: the tarball plus what it lacks (curl, PlayStation's
  options, LayoutTests) from WebKit's git at the tag's commit; held to
  WebKit's own LayoutTests as text, the recorded sites' pictures beside
  Safari's as a report. Disk measured: it fits. Steps:
  - *W6a*: *Done, 0.11.396* (`testing.md` 18.791): the overlay fetched
    and held to its commit (89 files); `PORT=Kosmos`; WTF,
    JavaScriptCore and Skia built by it, their suites unchanged, and
    `x86-wtf` saying `port=kosmos`.
  - *W6b*: *Done, 0.11.398* (`testing.md` 18.793): WebCore as WebKit's
    Kosmos port, linked into `webcoretest.elf`; fourteen of CSS 2.1's
    LayoutTests laid out, every render tree as WebKit expects
    (`x86-webcore`). HarfBuzz's ICU library first (0.11.397). **WebCore gets GL ES from an
    EGL with no display** (Diego, 13 November, `w6.md`): the Khronos
    headers WebKit carries and a small Kosmos library that says there is
    no display, so WebKit paints on the processor; a GPU API later gives
    the same door a real implementation.
  - *W6c*: painting into a region through Skia; the LayoutTests subset.
    *Painting done, 0.11.399* (`testing.md` 18.794): each page painted
    into a Kosmos surface and held pixel for pixel to GTK's expected
    picture, all fourteen identical. *Text done, 0.11.400* (18.795):
    25 more LayoutTests with text in Ahem, every tree as expected; font
    families matched without case (patch 0020), and the harness runs
    tests as WebKitTestRunner does (no hinting, mock scroll bars,
    WebCore's decoder).
  - *Generic font families on Kosmos*: *Done, 0.11.401* (18.796):
    serif, sans-serif and monospace (and the default font) are IBM
    Plex's three.
  - *Fonts as files for the browser*: `/Kosmos/Fonts/`, WebCore's folder,
    does not exist - the desktop's fonts are in its image. At W7.
  - *W6d*: scripts and timers to quiescence, a loader for the recorded
    sites; their render trees and times kept. *Scripts and a page's files
    done, 0.11.402* (`testing.md` 18.797): scripts run, files come from
    `/Home` through the harness's `FileLoader`, a page is laid out after
    its load event; 37 more LayoutTests, 76 of 76 trees. It found
    `inet_pton` answering -1 for IPv6, which WebCore read as yes:
    `runtime/posix/inet.c` now reads and writes IPv6's text, held to the
    Mac's by `test_inet`. *The recorded sites* wait for Diego: which
    sites, how they are recorded, and where a recording lives - not in
    the public repository.
  - *A real site's page, painted*: *Done, 0.11.403* (18.798), Wikipedia's
    BeOS article, saved with its files. Diego asked on 13 November for a
    screenshot of the browser rendering a real site (Wikipedia, or
    youtube.com). Before W7 the nearest true thing is a site's page saved
    on the Mac with its style sheets and pictures, laid out and painted by
    `webcoretest` on Kosmos. YouTube's page is built by its scripts from
    the network, so it waits for W7's loader.
  - *The recorded sites*: *Done, 0.11.404* (18.799). Diego, 14 November:
    The Verge, YouTube, apple.com and cnn.com; recorded however I judged;
    kept in `~/Kosmos/sites`. `tools/record_site.py` keeps the document a
    desktop Chrome left after its scripts ran, every file local, Chrome's
    own picture beside it and a `record.json` of every file's address and
    SHA-256; `tools/run_site.py` paints it (both removed in 0.11.512,
    `cleanup.md` decision 4: JetSki loads pages itself). All four, and a YouTube search,
    lay out whole; what is missing is decoders.
  - **YouTube first, and every decoder the web needs - AGREED on 14
    November 2026.** Diego: "YouTube is my most used website so it must
    work perfect", "Watching videos in youtube as is a top Priority", "So
    we need to have all decoders needed available", and "JavaScript is key
    for any modern browser" (JavaScriptCore runs a page's scripts since
    0.11.402; a recorded page leaves them out only because there is no
    network for them yet, and YouTube is nothing but scripts, so W7's
    loader is where they run for real). So YouTube is the site W7 and W8
    are measured against, and the decoders come before W7 is done:
    - *The libraries*: *Done, 0.11.405* (W5f, `docs/w5.md`, 18.800):
      Brotli 1.2.1, woff2 1.0.2, dav1d 1.5.4 with its assembly, libavif
      1.4.2 on it; `x86-formats` holds them to this Mac. *Done, 0.11.407*:
      WebKit with `USE_WOFF2` and `USE_AVIF` on them (18.802). Also wanted: libyuv for libavif's
      colour conversion, and dav1d's own `checkasm` in the guest, which
      holds every assembly routine to its C (with AV1 video).
    - *Pictures*: **AVIF** (libavif on dav1d) - *done, 0.11.407*:
      YouTube's thumbnails paint. JPEG XL after.
    - *Fonts*: **WOFF2** (Google's woff2 on brotli) - *done, 0.11.407*:
      YouTube's Roboto and The Verge's faces paint as themselves.
      Brotli is also HTTP's `br`, which W7's loader needs: curl decodes
      it since 0.11.408 (18.803).
    - *`<video src>`* (M2) - *done, 0.11.419* (`testing.md` 18.814):
      `MediaPlayerPrivateKosmos` on the Media Kit and `gfx_i420`; picture
      only until M4.
    - *Media Source Extensions* (M3) - *done, 0.11.420* (`testing.md`
      18.815): `MediaSourcePrivateKosmos` and `SourceBufferPrivateKosmos`
      on WebCore's base classes, appends demuxed by the Media Kit's
      `media_open_appended`. *A key typed while the page's script keeps
      its thread busy is lost* - the first letter of "kos" did not arrive
      while a test page spun for 4.5 s (`testing.md` 18.816); W7c's.
      **YouTube plays, picture only - 0.11.421** (`testing.md` 18.816;
      Diego, 14 November: "I want youtube working next"). Owed: `isTypeSupported` answers yes to a TV's parameters
      (`width=99999`, `eotf=catavision`); `abort()` mid-segment,
      `changeType()`, a quality switch's new initialization segment.
    - *A film's sound* (M4) - *done, 0.11.422* (`testing.md` 18.817):
      decoded by the Media Kit on the sound buffer's decode thread,
      played by the Playback Kit (its new C door, `playback.h`) into a
      stream from `audioclient.h`; the clock is the sound's; mute and
      volume at the stream's fader. Owed: picture and sound in one buffer
      (one decoder a buffer, so not heard); `<video src>`'s sound; a
      pause plays out the stream's ring, about a fifth of a second; a
      rate or channel change part way; the web process's sound thread in
      the audio band. **On the M700, 14 November: "youtube plays with sound
      on the m700" (Diego).** **Next: M6.**
    - *What Diego found on the M700, 14 November 2026*, with 0.11.422:
      "the first version of the browser works really good", and "i found
      various issues": **the window cannot be resized** (it was opened
      without a grip, and `jetski_resize` had no caller); **no tabs**; **no
      settings**. **The order, his the same evening**: these fixes, then
      the JIT, then M6 - so the browser is finished for daily use before
      Video moves ("after the browser is done"). Tabs and settings are
      drawn first (`docs/jetski.html`) and agreed before code.
      **More, the same evening**: "the brower needs some indicator of
      loading progress", "right now i click some links and nothing
      happens" - a click on a link has to show at once that something
      began; today the 2-pixel bar under the toolbar appears only once
      WebKit reports progress, which after a click waits for the policy
      decision and often a new web process. And in the Process Viewer:
      "show the memory consumption in MB instead of KB ... when memory is
      above 1024kb", and "a gpu column ... so we can also measure how much
      gpu is being used by the process (if any)" - which needs the GPU
      driver to count its work per client, the piece to design first.
      **Built in 0.11.424**: the indicator from the click (`testing.md` 18.819)
      and memory as a size (18.820); the GPU column is still to design.
      **Tabs built in 0.11.425** (18.821), as drawn; Control-W stays the
      desktop's prefix, so a tab closes by its close. Settings and About
      next, then the memory pieces, the JIT, M6.
    - *Settings, agreed, and About, drawn* (14 November 2026): Settings
      as `docs/webkit.html` draws it - Diego: "mokcup is perfect". And
      "jetski needs an about screen showing all the libraries it uses like
      webkit and else", in his words "jetski is a native Kosmos internet
      browser built for speed and compliant to modern web standards" -
      drawn in `docs/webkit.html`, its list read from the same entries as
      `LICENSE` and held by a test to what the image links; drawing it
      found Brotli, WOFF2, dav1d and libavif missing from `LICENSE`.
      Diego agreed About too: "about mockup is good too".
      **Steps, 16 November**, each with its test in `x86-jetski`:
      **S1** the page - a tab that is JetSki's own, not a WebKit view,
      at `about:settings`, by the menu button or Control+comma, the old
      browser's cards (`browser.lua`, d5) ported, kept in
      `browserprefs.lua`'s file; with what WebKit can do from the first
      day: the home page, when JetSki opens, zoom, loading images and
      JavaScript (new kit calls over `WKPreferences` and the page's zoom),
      and the search engine. **S1 built in 0.11.444** (`testing.md`
      18.840); to do from it: the status line on Settings' tab still says
      the last page's "loaded ...". **S2** history, which JetSki does not keep
      yet: recorded, kept for its days, cleared. **S3** cookies and site
      data: how long kept, and *Manage…* - every site's, cleared one or
      all (`adblock.html`, *Manage cookies*). **S4** the Privacy and Ad
      Blocking group, which is B5. Downloads' row comes with Downloads,
      and the favorites bar with favorites.
      **And two asked on 16 November, to be drawn in `docs/webkit.html`
      before either is built.** (1) Diego: "we need to show how many ads
      are blocked, and cookies, and else somewhere in jetski" - the shield
      (`adblock.md` B4) with this page's counts, and **totals across all
      browsing** beside them and in Settings' Privacy group: adverts and
      trackers kept out, cookies refused, bytes not downloaded, since
      JetSki was first used, kept in `/Home/Settings/Filters`. **Built in 0.11.448**
      as totals by month (Diego: "Let's do totals by month"), with the
      per-site switch (`testing.md` 18.844); Settings' Privacy group shows
      them with B5, and bytes not downloaded cannot be known. (2) "its
      lacking a ssl certificate and safe page indicator like we did with
      the old browser": the old browser's words in the address field -
      Secure, Not encrypted, Not secure, This machine, and JetSki for its
      own pages - a panel with the certificate (to whom, by whom, until
      when), and a page for one refused with *Open anyway* for that tab
      (`browser.lua`, `how_came`, the refused page). First: what WebKit's
      network process does with a bad certificate on Kosmos today. Test:
      a self-signed server refused; control, checking off, and it loads. **Drawn in
      `docs/padlock.html`**; Diego, 16 November: "Yes, open anyway",
      "secure as with a green lock", and "Let's do totals by month" -
      this month's, every month kept. **The order, Diego the same day**
      ("let's continue on your suggested order"): JetSki's disk cache
      (`statvfs`, below), the padlock and the shield, the JIT, HTTP/2,
      the GPU. **The padlock built in 0.11.447**
      (`testing.md` 18.843, `x86-padlock`): the field's words, the green
      padlock, its panel, a refused page with Open anyway, keyed by
      `host:port` and forgotten on another server's page; it found WebKit
      writing every certificate's names as "true" (patch 0036). Left of
      it: *Show the whole certificate* (the chain), and the panel's
      *Connection* line, which needs curl's TLS version carried to the UI
      process.
      **And JetSki's three known costs, AGREED on 16 November** (Diego:
      "also lets add http/2, jit and gpu"): (1) **HTTP/2** - nghttp2
      built and curl's HTTP/2 on, so a page's requests share one
      connection a host at once rather than six one at a time; (2)
      **JavaScriptCore's JIT**, Baseline then DFG, with W^X through the
      region's second mapping (`kosmos_mem_map_rx`), held to test262 as
      the interpreter is; (3) **the GPU** - WebKit compositing its layers
      and painting on the GPU, on the M700's (`docs/m700-2d.md`). Each
      measured on the 23 sites before and after, against the five
      seconds, and scrolling a heavy page measured too. In that order,
      after the padlock and the shield. **HTTP/2 built in 0.11.452**
      (`w5.md`, `testing.md` 18.850): nghttp2 1.71.0 under curl, held by
      `x86-curl`'s four-at-once check; WebKit needed nothing. Left of it:
      nghttp2's own tests, which `w7.md` promised and which are not run
      yet - curl's suite holds it from outside.
      **And what one connection needed, built with it**: HTTP/2 puts a
      host's requests on one connection, and a POSIX socket's ring was
      the stack's 64 KB - 5.9 MB/s from 11 ms away, so the New York
      Times' five videos shared it and the page took 48 s. A POSIX
      socket asks for 2 MB now; the frame ring between a driver and the
      stack is 256 slots, from 32; and the stack sends **selective
      acknowledgements** (RFC 2018), so the frames a burst still loses
      cost a segment each rather than a window. One connection on the
      M700: **39 to 53 MB/s**, the New York Times 5.0 s, 22 of 23 sites
      within five seconds (`testing.md` 18.850). Left of it:
      - **The stack drains slower than a gigabit arrives**: 1,586 frames
        lost for want of a slot in six downloads even at 256. SACK makes
        them cheap; a stack that keeps up would make them none - where
        its time goes per frame is to be measured first.
      - **The sending half of SACK** - reading the far end's blocks when
        Kosmos is the one sending - is not built; nothing here uploads
        enough for it to matter yet.
    - **A new thread's stack, gone before its first push** (16 November
      2026, found by the 23 sites on 0.11.452). Reddit's page process
      died in `trampoline + 0` - `rsp` 0x2437ffff8, thread 55, the write
      of 0x2437ffff0 not present and its PTE 0: the top of slot 55,
      which `process_thread_create` maps before the thread is woken. So
      something unmapped it in between, or mapped it elsewhere. Read
      once, and nothing found: a slot is taken only when no thread of
      the process holds its index, collection needs `ended`, and ending
      unmaps first. **DONE in 0.11.453** (`testing.md` 18.851): it was
      below the threads - two cores mapping into the same fresh two
      megabytes of one space each made a page table, and the second
      published its own over the first's. Made to happen in the guest
      suite (680 of 1,024 pages lost), and fixed with a lock in every
      address space, as the kernel's own map has had since 18.422.
    - *`vncd` not started after a netboot* (17 November 2026, 0.11.453 on
      the M700, `testing.md` 18.852): `opt/kosmos/vnc=control` was given and
      port 5900 was shut; `open vncd` started it. The window manager starts
      it - to find why it did not, from the boot's log.
    - *Every telnet connection waits about 11 s for `neofetch`* before its
      first command (18.852) - every `kosmos_telnet.py` call pays it.
    - *`x86-ahci` under a full gate* (17 November 2026, 0.11.453's
      prepush): "no command at the probe was ended by its interrupt" -
      waits 0 by it and 0 by a tick, so every command had finished before
      anything waited. It passed alone in 2 s. The check needs a command
      that is made to wait (one large enough, or issued and waited for at
      once), not the luck of a busy host.
    - *Seeing what goes wrong* (15 November 2026). The Verge, opened on
      the M700, killed its page's process and JetSki showed nothing - the
      fault was in the system's log, read over telnet. Diego: "why dont we
      show useful debugging info in the browser when something bad
      happens?", "its a development build", "it should help us work in
      bugs and edge cases easily", "right now we are blind on whats going
      in" - and "we should have a developer mode that shows errors,
      network requests, javascript console, errors, debug info, etc".
      **AGREED**, three pieces in this order: (1) **the cause** - a
      thread's stack was said to be a megabyte and only 256 KB of it was
      mapped, so JavaScriptCore's recursion limit was past the stack's end
      (`testing.md` 18.823); (2) **a page that stopped says why**, in the
      tab - the mockup's *A tab whose page stopped*, with, in a
      development build, the fault, its addresses, the function it was in,
      the thread and its stack, and the page's address, so a crash is read
      where it happens; (3) **a developer mode** - WebKit's own Web
      Inspector (console, network requests, errors, elements, sources),
      whose front end is itself a web page JetSki can show, drawn in
      `docs/webkit.html` before it is built. **Docked beside the page, as
      Chrome's DevTools** - Diego sent a picture of them on reddit.com, the
      tools taking the right half of the window: the console's failed
      loads, errors and warnings, each with its source, and Elements,
      Sources, Network, Performance, Memory and Application as tabs; Web
      Inspector's own panels are the same set under WebKit's names. Diego:
      "just copy the safari one if possible", "that is a good one" - so it
      is Safari's Web Inspector itself, WebKit's `WebInspectorUI` from the
      release already built, shown as Safari shows it, not a drawing of it.
      **(3) drawn 15 November** in `docs/webkit.html`, *Developer mode*:
      Console, Network and Elements docked right, Control-Alt-I, Inspect
      Element, a toolbar button, and Settings' *Show developer features*
      (on in a development build). **Agreed as drawn**, 15 November
      (Diego: "Build it as drawn").
      **(1) done in 0.11.427** (`testing.md` 18.823); **(2) done in 0.11.427
      but for the function's name** (18.825) - the tab shows the fault in
      words, the addresses, the thread and the page, and Copy details; the
      name waits on a Debug Kit that reads an image's symbols, as a piece
      of its own, since Tracker's crash reports and the Process Viewer
      want it too.
      Its note: `docs/debug.md`. **Built in 0.11.428** (`testing.md`
      18.826): *What happened* names the function.
      **(3) built in 0.11.430** (`testing.md` 18.828): Web Inspector
      docked by Control-Alt-I, the toolbar's button or the right-click,
      WebKit's own front end installed in `/Home/Apps/JetSki/Inspector`.
      Left of what was drawn: **Inspect Element**, which waits for
      WebKit's context menus (the port builds with `ENABLE_CONTEXT_MENUS`
      off), and Settings' **Show developer features**, which waits for
      JetSki's Settings, so the features are on in every build for now.
      Found on the way, to do: **a process that runs out of memory says
      so**. Nebula refusing to fill a reserved page is reported as a page
      fault, and the stopped page says "page fault in
      parseMemberExpression" when the cause was no memory left.
    - *Zombie web processes* (15 November 2026; Diego: "yes fix the
      zombie processes too"): JetSki never collected the web and network
      processes it started, so each one that ended kept its slot in the
      process table until JetSki quit - and WebKit starts one per site.
      **AGREED**: Nebula's wait answer (`struct wait_result`) carries how
      the child died beside its code, and JetSki collects its children as
      they end, keeping the last few records for the page that stopped.
      **Done in 0.11.427** (`testing.md` 18.824, 18.825).
    - *HTML files from the disk* (15 November 2026; Diego: "also jetski
      needs to allow opening html files from disk"). **AGREED**, after the
      crash work: Control-O and the system's Open window, an `.html` file
      opened from Tracker by its file type, an `.html` file dropped on
      JetSki's window opened in it (Diego: "and also accepting dropping html
      files on it and open it"), and `file://` addresses in the field. A web process has no `/Home` by design, so the file reaches
      the page through WebKit's own door for it (`WKPageLoadFile` and its
      resource folder) and whichever process may read it - to be settled
      when it is built.
      **Built in 0.11.429** (`testing.md` 18.827): the network process
      reads it, and WebKit patch 0030 lets the page show the files beside
      it; Control-O, a drop, a typed path and Tracker's file type.
    - *The old browser removed* (15 November 2026; Diego: "also we should
      delete our old browser code and app as now jetski is much better
      overall"). **AGREED.** What stands on it, read on 15 November: Mail
      renders HTML mail with its engine (`/Kosmos/Kits/web`); Cafesa3D, the
      IDE and Mail open a link by launching `browser.lua`; the dock pins
      it; `x86-browser-1`/`-2` and the file-type, launch-grid and keyring
      checks name it; NetSurf's tree, its GPLv2 layout engine and
      `browserprefs.lua`. **Two decisions of Diego's before it goes**: what
      draws Mail's HTML (WebKit in Mail, or plain text until then), and
      whether JetSki joins the system's image - it is a package in
      `/Home/Apps` today, so a machine without it installed would have no
      browser at all. Links then open through one door to JetSki.
      **Decided the same day** (Diego: "jetski in the system image, and
      webkit for mail"): JetSki moves into the system's image, and WebKit
      becomes a kit with one door - JetSki its first user and Mail's HTML
      its second - so the old engine has nothing left standing on it.
      **Measured and changed the same day**: JetSki is 170 MB stripped (62 MB
      gzipped) against a 43 MB image held whole in RAM. Diego chose **a
      system application on disk** over linking it in ("System app on
      disk"), and where ("/Home/System, seen as /Kosmos"): its folder is
      `/Home/System/Apps/JetSki`, seen by every program, read only, as
      `/Kosmos/Apps/JetSki`; a stick's build writes it with its
      `package.txt`, and a netboot's `systemapps`, at login, brings it from
      the Mac's package server when the copy there is missing, for other
      protocols or of another build. Read from the disk when it starts - no
      boot or memory cost. **Built in 0.11.431.**
      **Asked again on 27 November 2026, and kept on the disk.** That
      morning JetSki would not start on the M700: its WebKit was 0.12.105's
      under a 0.12.111 system, left by two hand-overs, and `systemapps` had
      found no package server at five seconds into the boot and not asked
      again. Diego asked for it in the system image; measured, that is a
      192 MB boot partition, a netboot of a 260 MB kernel, a spawn from the
      image's own bytes and the suites' guests to move first. Diego: "lets
      not bundle jetski into system image" - an application installed on
      request instead (*Install on request*, under Packages).
    - *WebKit as a kit for Mail* (15 November 2026). **AGREED: one WebKit
      image** - Diego chose it over a page server of its own and over text
      until later. JetSki's image becomes Kosmos's WebKit image,
      `/Kosmos/WebKit/webkit.elf`, a `system` package, named by a program's
      `-- kosmos: image webkit`; JetSki and Mail both run inside it, through
      one door, `/Kosmos/Kits/webkit`, made of views. A message's view runs
      no scripts, answers `cid:` itself and holds every network load until
      Load Pictures; a link opens in JetSki. Designed in `docs/mailweb.md`
      (feature set and architecture), `docs/mailweb.html` (the window) and
      `docs/mailweb-architecture.png`. Steps: W1 the WebKit image, W2 views
      (JetSki's tabs become views), W3 a page from a string without scripts
      and with `cid:`, W4 remote loads held (content extensions turned on),
      W5 Mail's pane on it, W6 NetSurf out of Mail. **Diego's two, the same
      day**: the image lives in `/Kosmos/WebKit` ("/Kosmos/WebKit"), and a
      link opens in a new tab of the open JetSki, or a new JetSki when none
      is ("Tab of open JetSki").
      **W1 built in 0.11.435** (`testing.md` 18.831). **W2 built in
      0.11.436** (18.833): `/Kosmos/Kits/webkit`, views with `scripts` and
      `follow`; JetSki's tabs are views.
    - *Blocking: adverts and trackers kept out of JetSki* (Diego, 16
      November 2026: "We need a way to have adblocking plugin for browsing
      to avoid loading and saving in unnecessary data", "I want to be able
      to avoid tracking cookies and else", "Can you see how Adblock works
      and replicate it and create our own Adblock extension for jetski?").
      It was in JetSki's feature set from 11 November (`webkit.md`, *Ads
      and trackers blocked*) and never on this list. **AGREED, 16 November
      2026**, as *Privacy and Ad Blocking*: `docs/adblock.md` (how Adblock does it, the feature set,
      the architecture), `docs/adblock.html` (the shield, its pop-over,
      Settings' *Blocking*, `filters` at the prompt) and
      `docs/adblock-architecture.png`. WebKit's own content blocker,
      Safari's, turned on (`ENABLE_CONTENT_EXTENSIONS`); EasyList,
      EasyPrivacy and EasyList Cookie converted into its rules by a new
      Lua library, `filters.lua`, which runs on the host as well, so the
      image blocks from its first boot; third-party cookies refused, as
      Settings agreed on 14 November and the code never did. Steps: B1 the
      engine on (Mail's W4 too), B2 the converter, B3 third-party cookies,
      B4 the shield, B5 Settings, B6 lists kept current, B7 element hiding
      emulation and snippets if missed, B8 Mail. Why: The Verge leaves 235
      cookies on the M700, 206 of them from 97 other sites
      (`testing.md` 18.837). **Diego's four, the same day**: the name
      *Privacy and Ad Blocking*; the three lists on by default ("yes");
      Acceptable Ads offered and off ("default is we dont show any
      banners"); the trackers' cookies cleared by themselves the first time,
      and cookies allowed one site at a time ("clear them and have a way to
      opt out for cookies on a site-basis") - a Kosmos patch to
      `CookieJarDB`'s accept policy, in B3. **B1 built in 0.11.442** (`testing.md`
      18.838): the content blocker on, lists from `/Kosmos/Filters` and
      `/Home/Settings/Filters` applied to every view, what they kept out
      counted. **B2 built in 0.11.443** (`testing.md` 18.839): the three
      lists converted at build time, gzipped into FULL images, compiled
      once and found by their hash after; an IPC bug that crossed two
      regions in one message fixed. The compile on the M700 is to be
      timed. **The preferences panel, asked for the same day** (Diego: "Make
      sure add a preferences panel for privacy and ad blocking in jet ski
      so the user can change settings, manage cookies, etc"): B5 grown to
      JetSki Settings' *Privacy and Ad Blocking* group and a *Manage
      cookies* page - every site's cookies listed, opened, removed, kept -
      drawn in `docs/adblock.html` (`adblock.md` feature 12).
    - *The top 20: JetSki's benchmark* (Diego, 16 November 2026, with a
      list of the twenty most visited sites in the United States: "Once
      done I want to do a test that opens each website of this list which
      are the top 20 websites and see how they behave", "This list is our
      benchmark for our Browser"). google.com, youtube.com, facebook.com,
      amazon.com, reddit.com, yahoo.com, bing.com, chatgpt.com,
      instagram.com, x.com, cloud.microsoft, wikipedia.org, linkedin.com,
      espn.com, walmart.com, tiktok.com, ebay.com, instructure.com,
      nytimes.com, temu.com. A tool, `tools/top20.py`, outside the gate
      because the sites are live: each opened in a fresh JetSki, on the
      M700 by default (its times are real) or in QEMU, and for each the
      load's time, how it ended (loaded, failed, the page's process
      stopped, or still loading after 90 s), what Privacy and Ad Blocking
      kept out, a picture, and the cookies it left; this Mac's Chrome
      loads the same twenty for a picture and a time beside each. The
      results are kept by version in `bench/top20/`, and a page shows a
      run beside the one before. First run before blocking, as the
      baseline, then after each blocking step. **Five seconds is the
      standard** (Diego, 16 November: "every website that we load can't
      take more than 5 seconds. That's a standard. If it takes more than 5
      seconds, the browser is not behaving as expected"): a site not
      loaded within 5 s fails the run, named, and is a fault of JetSki's
      to find, never a slow site to note. 0.11.444 broke it on 14 of 20 -
      every launch read its compiled blocking lists back through the
      Storage Kit a kilobyte a message (`testing.md` 18.841); fixed, and
      The New York Times (27.5 s), eBay (11.4 s) and Reddit (11.3 s) are
      next whatever that fix leaves. **The list changed the same day**
      (Diego: "a lot of the wbsites require login to show all the real
      content", "we will need to find other websites like
      news.google.com", one kept only if it "shows a lot of content
      without login"): Facebook, Instagram, LinkedIn, Microsoft 365,
      Instructure Canvas, ChatGPT and X replaced by news.google.com,
      cnn.com, bbc.com, theguardian.com, weather.com, imdb.com and
      apple.com, and infobae.com, elobservador.com.uy and elpais.com.uy
      added - 23 sites, every one held to the five seconds.
    - *JetSki's speed* (Diego, 15 November 2026: "i find the jetski
      browser really slow to use and load pages", "we need to work on
      speed"; on the M700 a page stuck at 90%). What is known to cost,
      from the code, none of it yet measured against a page's load:
      (1) **no disk cache** - every visit fetches everything (below);
      (2) **no HTTP/2** - nghttp2 is not built (`docs/w5.md`), so a page's
      hundred requests share six HTTP/1.1 connections a host, each a
      round trip at a time; (3) **a 64 KB receive window** a connection
      (below); (4) **JavaScript without its JIT** - JavaScriptCore runs in
      its interpreter, several times slower on script-heavy sites (the
      JIT is on this list); (5) painting in software, no compositing.
      **First a measure**: a page's load timed on the M700 with each
      request's start, wait and end from WebKit (Web Inspector's Network
      panel already has them), so the order of the fixes is the
      measurement's and not this list's. A page that never finishes is a
      request that never ends, and the same timeline names it.
      **Measured, the same day, on the M700** (the trace and the page's
      own Navigation, Resource and Paint Timing in `log jetski`, a
      `profile`, QEMU's packets): The Verge's first paint came at 33 s
      and its load at 80 s; its own CSS waited 20-26 s for a first byte on
      connections already open; and through 45 s of it the machine was
      **98.7% idle**. Not the list above. Ruled out by measuring: name
      lookups (about ten, under a second in all), curl's thread (it never
      slept 200 ms with a transfer in hand), the wire (in QEMU's capture a
      response arrives within milliseconds; the waits are all this side's,
      before it sends its next request). **What the time was: the disk.**
      The network process's main thread keeps cookies, IndexedDB,
      LocalStorage and the alt-svc cache in SQLite on `/Home`, which on
      the M700 is a USB stick; one load of The Verge made 116 journals,
      238 syncs and 314 lock files for cookies alone (counted in QEMU),
      and on the M700 those operations took 112 s together - a write's
      median 28 ms, a `stat` of `/Home` 99 ms, and every kind of
      operation stopping at times for 2.5-2.9 s at once, which looks like
      the disk server held behind something of its own. Every request
      waits behind that thread. **And the disk server's own counters
      (`/Home/.device`) across one load of The Verge: 66.8 s of 75 spent
      writing - 15,338 writes to the stick, 89 MB, 4.4 ms each - for a
      page that downloads 2.5 MB.** Every file write is a transaction of
      its own, committed at once, its data journalled: the blocks into the
      journal, the commit, the blocks where they belong, the header
      cleared - a 4 KB page of SQLite's is four or more writes and about
      eight blocks, and SQLite writes thousands. To do, in order: (a) the
      disk's writing - grouped commits (a write answered from memory, a
      transaction committed on `fsync` or after a short while, as ext4's
      five seconds; the journal keeps each group whole), and a `stat` or
      read answered while the stick writes - Diego's decision before it is
      built; (b) why `cookies.db` itself was
      deleted nine times in that load on the M700 and never in QEMU -
      WebKit's `CookieJarDB` deletes it when it cannot open it or thinks
      it corrupt, which throws every cookie away and is the likeliest
      reason Google's sign-in says cookies are disabled (below); (c) then
      the list above, measured again.
    - *Grouped commits left SQLite twice as slow as without them* - done
      (15 November 2026, `testing.md` 18.836). Grouping fragmented
      `speed.db` to 1317 extents where it had 26, and speedtest1 took
      258 s where it took 49. `kfs_step` now gives back the blocks the
      group made and an earlier step freed, which brings it to 809
      extents and 96 s. The rest is not found yet: committing on 32 freed
      committed blocks changed nothing, and the host's SQLite-shaped
      test does not fragment. **Found** (18.836): copy-on-write against
      SQLite's rewrites of 1 KB pages in 4 KB blocks. Alone, a block
      bounces out and straight back home; in a group its home is held
      until the commit. **Diego chose (a), 15 November 2026, and it is
      built** (`DISK_OVER`, `kfs_overwrite`): speedtest1 in 34 s and
      `speed.db` in 35 extents (18.836). The choice was between:
      (a) ported code's writes inside a file's size go **in place**, over
      the blocks it has, outside the group - the path the Linux sandbox's
      disk images already take (`DISK_IN_PLACE`). A crash can tear what a
      write was laying down, which SQLite's own journal is there for; its
      journal is kept by `fsync`, which commits the group, before it
      overwrites the database;
      (b) keep every write copy-on-write, and live with the factor of two.
      Reads of a file in many extents should not cost ten times more
      either, which is worth its own look at `physical_of`.
    - *`x86-llmmon` can read the keyring's first-boot line as part of an
      answer* (15 November 2026, a gate at a load of 18): "keyring: a key
      made for this machine" printed on the console while the question
      ran, and the check compares the whole output. The suite should
      wait for the keyring's line, or compare only what the program
      printed. It passed alone the same evening.
    - *JetSki writes 229 MB to load The Verge once* (15 November 2026, the
      M700 with `/Home` on its SATA drive, `testing.md` 18.836): 51,231
      device writes and 30.7 s of a 55 s load, for a `/Home` that grew
      362 KB. **Found and fixed, 0.11.441** (`testing.md` 18.837): the
      POSIX layer counts each file's writes when `/Home/Settings/POSIX/io`
      exists, and 261 of a load's transactions were WebKit's cookie
      database, one a cookie, each with its journal made, synced and
      deleted. WebKit patch 0032 commits them once a second: The Verge in
      13 s where it took 32, 23 MB written where 129 were.
    - *A kfs commit costs about 250 KB of writes* (15 November 2026,
      `testing.md` 18.837): 261 cookie commits wrote 129 MB, for a
      database of 90 KB and a journal of a few KB. What a group's commit
      writes besides the file's own blocks - the bitmap, the inode
      table's blocks, the journal's copy of each - is to be counted and
      made smaller; every program that syncs pays it.
    - *WebKit's `AlternativeServices` writes a file and renames it per
      host per load* (the same load): ten small files a load, each
      written, synced and renamed over the last. Small now; worth one
      look once the commit's own cost is down.
    - *Our TCP sends every data segment twice* (seen 15 November 2026 in
      QEMU's capture of a live page: the same sequence numbers 0.4 ms
      apart, every segment the guest sends; ACKs are single). Twice the
      bytes out, and a peer's duplicate ACKs. To be found in the stack's
      send path, with a check in `x86-tcploss` or a suite of its own.
    - *`systemapps` took an image for the one it had* (15 November 2026):
      a package's `build` is `git describe`, the same for every rebuild of
      a tree with changes not committed, so a machine kept the old WebKit.
      Packages now carry `sums`, one digest of their files, and
      `systemapps` and `packages.current` compare it; the M700 has the
      fix from its next netboot.
    - *JetSki downloads at 110 Mbps where the Mac gets 730* (Diego, 15
      November 2026, fast.com on both, the same switch). The likeliest
      bound, from reading, not yet measured: a connection's receive ring
      is 64 KB unless it asks for more (`ring_bytes_for`, `SO_RCVBUF`), and
      curl never asks, so each of WebKit's connections carries at most
      64 KB a round trip - about 50 Mbps at 10 ms to a CDN; fast.com's few
      connections together make about 110. The stack itself has done 52
      MB/s (416 Mbps) across the room (18.533). To measure first: one
      download with the ring at 64 KB and at 4 MB.
    - *Google's sign-in says "Cookies are disabled"* (Diego, 15 November
      2026, signing in to Gmail in JetSki: accounts.google.com/v3/signin/
      rejected). Google search's cookies work (0.11.418), so this is a
      cookie the sign-in sets and does not get back - a `__Host-` or
      `Secure` one, `SameSite=None`, one set on a redirect, or
      `navigator.cookieEnabled`. To be found on the M700 with the network
      process's log of what it was given and what it sent.
      **Ruled out the same afternoon**, in QEMU against a server on the
      Mac: `navigator.cookieEnabled` is true; cookies set by script, by a
      page and on a 302 - session, lasting, `SameSite=None`, `Lax`,
      `HttpOnly` - all come back, on navigations, `fetch`, a POST and
      `XMLHttpRequest`; Google's own sign-in page leaves `__Host-GAPS`,
      `OTZ` and `NID` in `cookies.db`. (httpbin.org and postman-echo.com
      lose theirs, rightly: both are in the public suffix list's private
      section.) What is left is Google's next step, which needs an address
      typed - to be watched on the M700 with Diego.
    - *`x86-film` fails under a full gate's load* (found 15 November
      2026, 0.11.435 and 0.11.436): alone it passes every time; in the
      gate it failed twice running - once a 3.00 s film clocked at
      2.84 s, once 1506 samples where channels after the first came out
      as 0 against FFmpeg's reference. Either the test reads before the
      sound is all there, or the sound path really drops under load,
      which is what "not jerky under heavy load" forbids. To be found
      before the next push.
      **The old browser goes in two halves** (Diego, 15 November 2026:
      "remember we need to delete the old browser based on netsurf when
      possible as we now will use only jetski"). Its application -
      `browser.lua`, `browserprefs.lua`, its dock pin, its file types and
      its suites - right after W2: Cafesa3D's, the IDE's and Mail's links
      open JetSki instead, through one door (a tab of the open JetSki, or
      a new one). Its engine - NetSurf's tree and `/Kosmos/Kits/web` -
      with W6, the day Mail stops drawing HTML with it.
      **Asked again on 17 November** ("also we need to remove the old
      browser and just leave jetski"): the application's half is overdue -
      W2 landed in 0.11.436 - and is done next, before JetSki's features.
      **Done in 0.11.461** (`testing.md` 18.861): `browser.lua`, its suites
      and `httpcache.lua` gone; one door to JetSki, `weblink.lua`; the cheat
      sheet and tutorials as files in `/Kosmos/Documentation`; JetSki opens
      favorites and takes the dock's pin. The engine, now `user/kits/web/`,
      waits for W6.
    - *A day of browsing, finished before more speed* (Diego, 17 November
      2026: "the browser lacks a save page, open file, downloads, etc",
      "lets finish the features and then we keep optimizing"). Downloads,
      find, zoom, print to PDF through the PDF Kit, bookmarks and history
      were agreed on 11 November (`webkit.md`, *What it does*); this adds
      **Save page as** (the system's Save window, as a web page complete
      in one MHTML file or as its HTML), **Page source** in a tab, **the
      right button** built from what WebKit says is under the pointer (a
      link, a picture, selected words, the page), and **the menu** holding
      them all with their keys. Open a file was built in 0.11.429. Drawn
      in `docs/webkit.html` - *The menu*, *The right button*, *Find on the
      page*, *Save page as*, *Print, as a PDF* - for Diego to look at. The
      order proposed: downloads (drawn and agreed), the right button, find,
      save, the menu, bookmarks and history, print, the source.
      **AGREED the same day**, all three as recommended: the drawings as
      they are ("Yes, build them"); Save page as saves the complete page in
      one MHTML file by default, the HTML only the other choice; and the
      order above, downloads first.
      **Downloads built in 0.11.462** (`testing.md` 18.862): into
      `/Home/Downloads`, the list from a button and Control-J, Cancel,
      Open, Show, Retry, a notification. Still to do of them: Pause (the
      curl port cannot resume), *Download the linked file* (a WebKit
      patch, with the right button), and the folder in Settings.
      **The right button built in 0.11.464** (`testing.md` 18.864): a
      link's, a picture's and a selection's items from WebKit's hit test,
      and the hovered link in the status line. Still to do: *Download the
      linked file* and *Save image as* (the same patch), *Copy image*.
      **Find on the page built in 0.11.466** (`testing.md` 18.866):
      Control-F opens Write's find bar (`findbar.lua`) under JetSki's
      head, WebKit tints every match and says "2 of 5" as the words are
      typed, Return and Shift-Return step, Esc clears; Match case. Whole
      words and Within wait for WebKit options the C API does not carry.
      Downloads moved to Control-Shift-J, since Control-J is Return's byte.
      **Save page as built in 0.11.500** (`testing.md` 18.899): Control-S,
      the system's Save window at `/Home/Downloads` with an As row - a web
      page complete in one MHTML file, WebKit's, or the HTML only - and the
      file opens again as a page.
      **The menu built in 0.11.502** (`testing.md` 18.901): the three dots
      hold everything under the drawing's headings, each row with its key;
      Print, Page source, History and Add to favorites greyed until built.
      Zoom's keys came with it (Control-plus, minus, nought).
      **Favorites and history built in 0.11.503** (`testing.md` 18.902):
      the star and Control-D make the page a favorite in `/Home/Favorites`
      or let it go; every page shown goes into today's history in
      `/Home/Settings/JetSki/History`, a download never, a title kept once.
      Still to do of them: the suggestions under the address (below), and
      History's own list behind Control-Y, to be drawn first.
      **JetSki at Lua's 200 locals** (18 November 2026): the star's step
      reached the limit on one chunk's locals, and the favorites, the menu
      and a constant were folded into tables to stay under it. **Split in
      0.11.504** (`testing.md` 18.904): the stopped page, Settings, the
      downloads, find and the menu are files beside `jetski.lua` in
      `/Kosmos/Apps/JetSki`, each a function handed `J`; the main chunk
      went from 201 registers to 175. The padlock and the shield are the
      next to move when room is wanted again.
      **posixtest starved, cause unknown** (`testing.md` 18.903): three
      runs in a quarter of an hour died of a page fault in `malloc` on a
      machine out of memory and fifteen times slower than usual, then
      the same binaries passed; the image and log are kept in
      `build/gate/kept-posixtest/`. If it comes back: what holds the
      memory - `sysinfo`'s pools and `pmm`'s free count said at the fault. **Came back in 0.11.504's prepush** (18.905): the fault's report now
      says which refusal it was and the free pages and reserve then.
      **One suggestions list in the kit**: JetSki's address field is to
      offer a search, history and favorites as letters are typed
      (`webkit.html`, *Typing in the address field*). Mail's compose
      (`mailcompose.lua`, `draw_suggestions`) and the IDE (`ide.lua`, step
      5) each draw a list of their own already; the address field's is
      written as one kit piece, and the other two move onto it after.
      **Built in 0.12.131** (`testing.md` 18.1048): `ui.suggestions` in the kit,
      and JetSki's `suggest.lua` filling it - the search or the address,
      five pages of History, three favorites; Up, Down, Return, Escape and
      a press. Mail's and the IDE's lists are still to move onto it.
      **Session restore built in 0.12.132** (`testing.md` 18.1049): each tab's
      back and forward kept as WebKit's bytes beside its address and given
      back when JetSki opens on the tabs it had; Alt-Left and Alt-Right.
      Left of (3): Print (Diego's choice of writer) and History's list
      (his look at the drawing).
    - *The start page* (Diego, 17 November 2026: "jetski needs a new empty
      page with my favorites and or with out top 20 sites added as
      favorites so we can clik and open them", with Safari's start page
      beside it). A new tab and an empty home show the favorites - the
      files in `/Home/Favorites`, `favorites.lua`'s, which Tracker already
      shows - as tiles with the site's icon or its letter, and the top 20
      sites (`tools/top20.py`) when there are none yet. Drawn in
      `docs/webkit.html`, *The start page*, and designed in `webkit.md`.
      **AGREED the same day** (Diego: "yes to the start page, all 23, go
      ahead"): every recommendation as written - JetSki draws it in Lua as
      Settings is; all 23 sites written once as real favorites when
      `/Home/Favorites` does not exist, "Add the top sites" when it is
      empty; letter tiles first and site icons (`siteicons.lua`, WebKit's
      icon loading client) the second step; Control-T, +, a new window and
      the home page at `about:start`; Frequently visited after history,
      the privacy summary after that; "Add to favorites" on Control-D.
    - *Shift-Return as a key of its own* (found 17 November 2026, by find
      on the page): the board sends Return as byte 10 with or without
      Shift, as it sends Control-J, so no application can tell Shift-Return
      from Return - find's "the one before" in JetSki and Write, a line
      break in a chat's field - nor Control-J from either. To do in
      `hal/keys.c`, as Control-Return already is: Shift-Return as
      `ESC [ 13 ; 2 u`, the kit's fields taking it as Return where they
      have no use for Shift. A shared piece, so with the whole gate.
      JetSki's downloads moved to Control-Shift-J meanwhile (18.866).
      **Built in 0.11.489** (18.888): `hal/keys.c` sends Shift-Return -
      Shift alone - as `ESC [ 13 ; 2 u`; `ui.lua`'s dispatch hands it on as
      Return when neither the focused view nor the window took it; the
      console's line editor ends the line on any `ESC [ 13 ; ... u`, so
      Shift- and Control-Return at the prompt are Return; and WebKit's kit
      already sent it as Enter with Shift held. Find's "the one before" in
      Write, JetSki and the IDE, each written ahead for it, now arrives.
    - *Loading in the status line* (Diego, 15 November 2026: "we need a
      progress bar in the bottom status section of jetski so the user knows
      when the webpage finished loading"). The status line along the
      bottom carries a bar and WebKit's figure at its right while a page
      loads, from a sliver the moment a link is followed, and says when it
      has finished: the bar full and green, "Done in 1.4 s", for two
      seconds. Stopped or failed says so at once. Drawn in
      `docs/webkit.html`, *Loading, in the status line*; for Diego to look
      at before it is built. Today there is a 3-pixel bar along the
      header's rule and "Loading 42%" as text, and nothing when it ends.
    - *An icon of its own* (14 November 2026; Diego: "can you create a
      specific icon for jetski app following the same style as the other
      ones?"): JetSki wore NetSurf's surfing monkey. Drawn in Haiku's
      manner - a heavy outline, light from the upper left, three-quarter
      view, a shadow under it - as a jet ski riding over the globe, its
      wake curving behind: a vector in `assets/icons/drawn/`, rendered at
      16, 32 and 64 by `tools/appicons.py` into the folders the Haiku
      icons are in, each PNG signed as Kosmos's own so the build does not
      credit Haiku with it. For Diego to look at before it goes in.
    - *Why one page has several web processes* (Diego asked, 14 November
      2026, on the M700 with one tab: five `web` processes, 607, 446, 167,
      19 and 0 MB): WebKit gives each site a process and keeps the ones a
      tab left - two in the back-forward cache, and up to four a GB (32
      here) in the web process cache for five minutes each - plus one
      prewarmed. Diego: "dont turn off cache", "i just want to
      understand". **What is ours**: a cached process is meant to go early
      under memory pressure, which WebKit hears from Linux and Kosmos never
      says, so here they leave only on the timer - to be given a source.
      **Diego's answer, the same evening**: "i want the browser to be super
      fast, so i dont care about the memory if its released accordingly
      and returned to the OS when not needed anymore. i dont want memory
      leaks". So the caches stay as WebKit sizes them, and three pieces
      follow the loading indicator and the Process Viewer's columns:
      (1) **`malloc` gives back free pages, not only free arenas** - a freed
      run spanning whole pages is discarded and comes back zeroed on first
      touch (`runtime/libc/malloc.c`; every process, so the whole gate);
      (2) **a memory-pressure source** WebKit's `MemoryPressureHandler`
      hears, from the kernel's free pages, so cached processes and caches
      go early when the machine runs short; (3) **a leak test**: a run of
      sites opened and left, the cache's lifetime waited out, and every
      `web` process gone and the free pages back where they began.
      **(1) built in 0.12.127** (`testing.md` 18.1044): 10912 of 11520
      freed pages back where none came back before. **Found beside it**:
      `x86-film-load` fails alone, one period of the kit's input dry
      under load, with the allocator from before as well as after - to
      be found, as its own piece.
      **(2) and (3) built in 0.12.128** (`testing.md` 18.1045): the UI
      process watches Nebula's free pages and, at 90% of the machine,
      tells every process as Linux's port does (patch 0048,
      `MemoryPressureMonitorKosmos.cpp`); `x86-jetski-memory` closes
      JetSki three times, every WebKit process gone each time and 0.3 and
      0.5 MB kept after the first, and makes the machine short, the UI,
      web and network processes each answering. JetSki closes a tab with
      **Super-W** - Control-W is the desktop's first window key. **Next,
      found by it**: the first round keeps init's image of `webkit.elf`,
      178 MB, which nothing lets go when the machine is short - whether
      init's kept images should hear the same pressure is a question for
      Diego before it is built.
    - *The order after M4, Diego, 14 November 2026*: "now that we have
      all these decoders, can we do the video player with support for all
      these new formats?" - so **M6 comes after M4 - and after the browser's
      fixes and the JIT, by his order of the same evening - before M5's
      refinements**: Video on the Media Kit, every container and codec it
      reads (WebM, MKV, MP4, MOV; AV1, VP9, VP8, H.264, HEVC; Opus,
      Vorbis, AAC, FLAC, MP3), its sound through the Playback Kit's C door
      (`playback.h`, M4's). **Its first real film is Diego's own**: "in
      downloads/big_buck_bunny (1).mp4 there is this file which i want to
      have played in kosmos after the browser is done" - H.264 Baseline
      512x288 and AAC-LC stereo, 596 s, 85 MB, played from `/Home` (his
      file, never in the repository). And **an M700 build of the browser
      comes once YouTube has sound** (Diego, the same day: after sound
      works, not before).
    - *The design for video*: `docs/media.md` - **AGREED 14 November
      2026**: a Kosmos player in WebCore on a new Media Kit (FFmpeg built
      whole with its assembly, dav1d), the Playback Kit for sound, AV1
      first. Steps: M1 the Media Kit, M2 `<video src>`, M3 MSE, M4 Opus and
      the clock, M5 YouTube live (after W7's loader), M6 Video on the Media
      Kit and `mp4.lua` gone.
      **M1 begun** (`testing.md` 18.804): FFmpeg 9.0.2 built whole with
      its assembly by `w5_build.py`, and the kit (`user/kits/media/`) held
      by `x86-mediakit` to this Mac and to `ffmpeg -f framemd5`. Left in
      M1:
      - *The vendored closure goes with M6, not before* (`tools/ffmpeg_vendor.py`,
        `runtime/upstream/ffmpeg/`, `user/kits/ffmpeg/`). Its one user is
        `user/lib/video.lua`, in the system's image. The whole FFmpeg is
        built with threads, so it stands on the POSIX layer, which goes
        into an image of its own and never into the system's
        (`CLAUDE.md`, *Compatibility inside a process*). So the closure
        leaves when Video moves to the Media Kit in an image of its own
        (M6). No image holds both until then: application images are
        built with `FULL=0`, which has no closure, and JetSki's is one.
      - *Decoding speed measured* on real cores - 1080p AV1, VP9 and
        H.264, one thread and four - on this Mac under Rosetta, then on
        the M700; QEMU's numbers are not speeds.
      - *The Lua door* (`/Kosmos/Kits/media`) arrives with its first Lua
        user, Video (M6); JetSki's player is C++ and uses `media.h`.
      - *A name to watch*: `/Kosmos/Libraries/media.lua` is Music's
        engine, a different thing; when Video moves to the kit (M6), that
        library is renamed after what it is.
    - *Video and sound*: **AV1** (dav1d - the same decoder as AVIF, one
      door), **VP9**, **H.264** (FFmpeg, there since 4e), **Opus** and
      **AAC**; played by **Media Source Extensions**, which is how YouTube
      feeds a player. How WebKit's media player stands on the FFmpeg kit
      and the Playback Kit is a design for Diego before it is built
      (`docs/playback.md`).
    Each decoder is a kit with one door: the desktop's pictures, Music and
    the video player take the same ones.

  **Follow-ups from W6b** (`docs/w6.md` W6b):
  - *A read-only region in Nebula*: WebKit's shared memory asks for one
    and Nebula maps every region writable. Needed before W7, when a
    region crosses to another process.
  - *A font for every character*: Skia's folder manager finds no font
    for a character the chosen one lacks (`onMatchFamilyStyleCharacter`
    answers nothing), so WebCore has no fallback per character.
  - *Kosmos's trusted roots for curl* (`CurlSSLHandleKosmos.cpp`), with
    curl's follow-up above.
  - *The screen's real size*, from the window manager, instead of
    PlayStation's 1920 by 1080 - at W7, when there is a window to ask.
  - *WebCore on AArch64*: built for x86-64 only, and `webcoretest.elf`
    is in x86-64's `app-images` only, while ARM's suites wait. When ARM
    resumes, WebKit's AArch64 build takes WebCore and the image returns.
  - *The clipboard*: the pasteboard as the window manager's clipboard,
    copy and paste in a page (W7).
  - *x86-64 objects in ARM's `build/test/`*: the gate's images failed on
    an x86-64 `hal/fwcfg/fbpixels.c.o` there (13 November, 18.795), with
    other x86-64 objects beside it. Find which target writes them.
    Again at 0.11.402's gate (18.797): `user/hello-x86_64.S.o`,
    `faulty-` and `pointer-` and `runtime/libc/setjmp-x86_64.S.o`, dated
    17:42 that day, failing `rebuilds`. They are `SRCS`'s test blobs for
    `ARCH=x86_64`: with `TEST=1`, `BUILD` is `build/test` whatever the
    architecture. Dry runs of the gate's own x86 builds and of
    `webcoretest.elf` write nothing there, so it is a command run by hand;
    `BUILD` per architecture would make it impossible.
  - *One PNG reader for the tools*: `tools/pngread.py` (W6c) reads a PNG's
    pixels; `tools/lineicons.py` and `tools/run_cafesa3d.py` decode their
    own and should use it.
  - *`tools/ffmpeg_vendor.py` does not run again cleanly*: run on 13
    November it set `isatty`, `clock_gettime`, `gmtime_r`,
    `localtime_r` and `arc4random_buf` on, which `runtime/include/`
    has declared since JetSki's W1c and W3, and its own compile of
    FFmpeg's closure then failed (`O_RDWR`, `fdopen`). Its rule for a
    system function wants deciding again - FFmpeg is not built against
    the POSIX layer - and `config.h` was left as it was, but for
    `HAVE_LDEXPF`.

  **A process's last words are lost** (18.797): `panic` writes with
  `kosmos_write`, which `sys_write` refuses to anything but the console's
  owner, so a process that ends in `abort` - a ported library's failed
  assertion, libc++'s `bad_optional_access` - ends with code 70 and
  nothing said. The message should reach the log: the reason given to
  `SYS_EXIT` and printed with the kernel's own `process N ended` line, or
  written through the console server before the end. And libunwind found
  no frames in `webcoretest.elf` (its `__eh_frame_hdr_start` is there);
  with it working, a panic could say where it came from.

  **A gate with every library suite in it runs over ten minutes**
  (18.793): 11:09 at 0.11.396 and 12:26 at 0.11.398, both runs where the
  runtime changed and nothing was skipped. The slowest -
  `x86-cafesa3d-2` 325 s, `host-llm` 283 s, `x86-sql` 279 s - split or
  shortened, so the whole fits the budget Diego set on 18 September.

  **`x86-xavier` diverges under a full gate** (18.791): twice, 0.11.383
  and 0.11.396, the guest's answer leaving the kit's own partway through
  while every suite ran; alone it passes. At 0.11.398 four more did the
  same - `x86-profile`, `x86-llmmon` (a driver's boot line printed into
  the answer it compares), `x86-midi` and `arm-sandbox` - and passed
  alone (18.793). Find what is not deterministic
  under load - the engine's threads, or the test's timing - and fix it.

  **Follow-ups from W5d's curl** (18.787):
  - *HTTP/2*: nghttp2, built and held to its own tests, and curl on it.
    WebKit asks for it.
  - *The threaded resolver*, which needs a socketpair or a pipe in the
    POSIX layer: without it a name is looked up inside the call, a wait
    the desktop must not have (*Nothing waits on hardware*).
  - *Mozilla's roots as a file*, `/Kosmos/Settings/ssl/cert.pem`, with the
    TLS Kit's move onto OpenSSL: curl and OpenSSL's default.
  - *Every W5 library's trials linked as curl's are*: the others still
    compile theirs as static libraries, where `check_function_exists`
    answers yes to anything. Nothing has gone wrong from it yet that a
    build did not catch; a port that believes it has `pipe` would.

  **Follow-ups from W5d's OpenSSL** (18.786):
  - *The ARM suites* (`arm-ssl-*`) are written and not yet run: ARM is out
    of the gate until Diego resumes it. Their first run is what holds
    `getauxval` and the crypto extensions' assembly.
  - *The gate at 16:46 on 0.11.391*, well over its ten minutes; three more
    suites now. What took the time is to be read from the next gate's
    list before anything else lands.

  **Follow-ups from W5c's libxml2 and libpsl** (18.785):
  - *The gate at 10:41* (18.785), over its ten minutes: `x86-sql` takes
    129 s alone and 235 s under the gate's load, behind `x86-cafesa3d-2`
    and `host-llm`. Splitting `x86-sql` in two - `fuzzcheck` in one boot,
    the rest in the other - would take it under the others.
  - *The scanner's 4 KB*: a descriptor's `fscanf` sees what the buffer
    holds, and a conversion that would cross past it is cut there
    (`runtime/posix/stdio.c`). Nothing has met it; a port that scans long
    fields would.
  - *kfs's inodes are one per 64 KB*, fixed when the disk is made. A
    `/Home` of many small files - a source tree, a mail folder - runs out
    of inodes with most of its space free. A count that grows, or one
    chosen when the disk is made, is the question.

  **Follow-ups from W5c's SQLite** (18.784):
  - *The map window is four gigabytes, and its addresses are never
    reused.* `realloc` no longer walks through it a page at a time, but a
    process that maps and unmaps for long enough still reaches the end -
    and a browser maps and unmaps surfaces, pictures and caches for days.
    Reusing an address needs a record of free ranges in Nebula, which is
    what "no allocator" has been read as forbidding; a fixed pool of
    ranges, or a window as large as the 39-bit space allows, are the two
    shapes. **For Diego**, before W6.
  - *Ported code's `stdout`, live.* What a program at the prompt prints
    from C waits in the spill ring until its call returns, and a ring of
    64 KB drops the oldest. The console reached from C, as Lua's `print`
    reaches it, would make it live.
  - *The dotfile lock left by a dead writer*: a process that ends while
    it writes leaves `<database>.lock`, and the next writer is busy until
    it is removed. Locks kept by `diskfs` would end with their process.
  - *`kosmos_spill_drain` declared three times*, in Doom's, Quake's and
    the Super Nintendo's C, from before `kosmos.h` declared it.
  - *`x86-llmmon`'s answer and a system line*: under the gate's load the
    network driver's boot line landed inside a line of the answer, with
    no newline before it (18.784). The check could compare the answer once
    the boot's own lines have stopped, or the console could keep a line
    from one writer whole.

  **Follow-ups from W5a's gate** (18.781):
  - *The futex test's deadline under load*: `arm-sandbox`'s test 72 holds
    a futex wait's timeout to between 0.8 and 3 times a sleep of the same
    ticks (`futex_role`, code 6). With 116 suites sharing this Mac it fell
    outside once, and alone it passes 219 of 219. The bound is about the
    clock, and load is not the clock's fault: measure the two back to back
    several times and compare the closest, or widen it with the reason.
  - *A failure's reason glued to its line*: the test printed "(the role
    said 6)" with no newline before its `not ok 72`, so the runner did not
    count that line and said "218 arrived" instead of naming the test.
    `kputs("\n   (...)")` is followed by the result on the same line in
    every such message in `tests/tests.c`; one newline after them, or a
    runner that finds `not ok` anywhere in a line.
  After W5, as their own steps: the Compress Kit from `miniz` onto zlib,
  and `gfx`'s pictures from `stb_image` onto libpng, libjpeg-turbo and
  libwebp. And the Text Kit, decided on 11 November (`webkit.md`): FreeType
  and HarfBuzz behind one door for every application that draws text, with
  `gfx`'s own text moved onto it and its callers held to the same tests
  before and after - W5b has the engines built and proved.

  **Follow-ups from W4e**:
  - *A module loader in the driver*: 287 failures and the 817 module tests
    not run wait on one. JavaScriptCore's loader is reached through its
    private API, or WebCore brings its own at W6; either way, the count
    moves then.
  - *`$262.agent`*: threads with VMs of their own, for the one language
    test and for `built-ins/Atomics` when the built-ins are counted.
  - *test262's built-ins*: `test/built-ins` and `test/intl402` are not
    counted yet, and are larger than the language tests.

  - *The gate is at 10:53* on 0.11.385, past its ten minutes: the slowest
    is `x86-cafesa3d-2` at 277 s, then `x86-dock` and `x86-servers`.
    Splitting the slowest or waiting for the thing in it, before the next
    suite lands. **W5a landed one anyway** (`x86-pictures`, 11 s), and the
    gate on 0.11.386 was 11:45 with `x86-cafesa3d-2` at 279 s,
    `arm-sandbox-linuxsetup` 249 s and `host-llm` 229 s. **Back to 9:27
    on 0.11.387** (18.782): keys held 30 ms instead of QEMU's 100, and the
    second wait after each key in four runners gone; four races the slower
    keys had hidden, fixed. Left for the next minutes: clicks' fixed
    waits (1.1 s each in Mail), and `host-llm`'s phi-2 Q4_0 at 81 s
    against Q8_0's 46 - the kit's Q4_0 dot product on NEON, worth a look
    for Xavier's own sake too.

  **Follow-ups from W4d**:
  - *A dying program's last words*, again: finding W4d's abort took a
    temporary kernel and a temporary stack walk (18.779), and W4e's three
    causes were each found only by what the tests around them did (18.780). Worth doing
    before the next port needs it a third time.
  - *FFmpeg's config has drifted from `runtime/include/`*:
    `tools/ffmpeg_vendor.py`'s rule would also turn on `HAVE_CLOCK_GETTIME`,
    `HAVE_ISATTY`, `HAVE_GMTIME_R`, `HAVE_LOCALTIME_R` and
    `HAVE_ARC4RANDOM_BUF`, which W3 declared. Only the maths was applied
    in W4d, and the rest wants a check that each is defined in the system's
    image before it is turned on. The configure output the script corrects
    is gone from `build/ffmpeg/cfg/`, so the correction was run over the
    committed `config.h`.
  - *`x86-storage` reads a listing a driver can interrupt*: in the gate
    for 0.11.384, e1000's five-second report split a PCI line in two.
    The suite should read the listing from somewhere a driver's line
    cannot land.
  - *An abort that says where*: libunwind is in every C++ image, so
    `abort` could print the stack it was called from. It needs the
    unwinder linked strongly, because a weak reference does not pull it
    out of a static archive.

  **Follow-ups from W4c**, each a refusal that is honest today and a
  feature later:
  - *A thread's own CPU time*: Nebula counts every thread's ticks and hands
    none to the thread, so `CLOCK_THREAD_CPUTIME_ID`,
    `CLOCK_PROCESS_CPUTIME_ID` and `getrusage` say nothing yet. That is
    what JavaScriptCore's watchdog will want.
  - *How much room a file system has*: a Storage Kit request, behind
    `statvfs`. **It costs JetSki its disk cache** (Diego, 15 November
    2026: "is jetski working with a cache already? it feels is loading
    all the content all the time with no cache"): WebKit sizes its
    network cache from `FileSystem::volumeFreeSpace`, which is
    `std::filesystem::space`, which is `statvfs` - and when that fails
    the cache is given 0 bytes (`NetworkCache.cpp`, `computeCapacity`),
    so `/Home/Settings/JetSki/Cache/NetworkCache` keeps nothing and every
    visit fetches everything again. The answer is already in `diskfs`:
    `DISK_OP_SUPER` reports `free_blocks` and `block_size`. **Built,
    0.11.446** (`testing.md` 18.842): `DISK_OP_ROOM`, which any door may
    ask (`DISK_OP_SUPER` is the first door's alone), `storage_room`, and
    `statvfs` / `fstatvfs` from it. Giving the cache room woke a WebKit function
    with no branch for Kosmos: `NetworkCache::fileTimes` ran off its end,
    clang left it no return, and the network process died on its first
    cached load - patch 0035. **Still to do, the class of it**:
    `-Werror=return-type` in WebKit's build (`runtime/cxx/kosmos.cmake`)
    at the next full WebKit rebuild, so every other function that runs
    off its end on Kosmos is named rather than found by a crash.
  - *`x86-machine`'s two choices unanswered under load* (23 November,
    0.12.87's gate, `testing.md` 18.1009): By connection and No driver
    clicked where the window said they are, and neither said its line in
    15 s; alone both do. Keep the serial log of the next one
    (`build/gate/serial/`) and see whether the clicks arrived.
  - *Sound under the gate's load* (0.12.85, 18.1005): JetSki's tone at 403
    Hz, a gap in `x86-film-load` - which runs alone and had not failed - and
    the USB speaker's beep in two; each passes alone, and the speaker's
    passed beside twelve spinners on the Mac. Radio's "0 frames heard"
    was a bug and is fixed (18.1009); these three are not understood.
  - *`x86-script`'s budget check under load* (16 November, 0.11.448's
    prepush): "a loop without end was not stopped by its budget" and the
    reopened scene's Run, in a gate where the suite took 268 s; alone it
    passes in 71 s. A budget measured on the counter in a guest whose
    host is busy - the check should hold to what the budget is, not to
    how fast TCG ran that minute. Look at `tools/run_script*.py`.
    The second prepush the same afternoon failed `x86-smbd` instead -
    "the guest never [showed] the visitor on the page within 120s", 189 s
    in the gate, 90 s alone, as at 0.11.362 and 0.11.373. **The class**:
    the gate ran 774 s and 684 s, over the ten-minute budget, and the
    suites that wait a fixed time are the ones that give way. The gate is
    what to fix - back under ten minutes - and then the fixed waits.
    0.11.449's gate (738 s) failed `x86-llmmon` once: the answer read
    from a file had `keyring: a key made for this machine` in front of it
    - the first use of the keyring in that boot saying so on the same
    output - and passed alone. The suite should hold the answer's own
    lines, or the keyring say it once at boot, not to whoever asks first.
  - *Setting a file's times*: `utimensat`.
  - *`chdir`*: it needs the Storage Kit's working directory to be
    changeable under threads.
  - *An environment for ported code*: TMPDIR, HOME. Patch 0004 names
    `/Temporary` because there is none, and libc++'s
    `temp_directory_path` still looks for `/tmp`.
  - *libpas on W2's reservations* in place of the system's malloc under
    bmalloc, when a measurement says the allocator is where the time
    goes.
  - *A process's own row without the whole table*:
    `posix_footprint_np` reads every process's row to find its own. And
    `SYS_PROCTABLE` answers any process at all, which wants looking at
    against *what you were not handed, you cannot reach*.
  **A follow-up from W4b**: *`arm-sandbox` miscounted once*. In the gate
  for 0.11.382 every one of its 219 lines is in the log, the console
  test's coloured block among them, and the harness counted 218; alone it
  passed 219 of 219. A line the guest's own drawing broke on the serial,
  most likely - worth finding which, as a count that can be wrong cannot
  be trusted to be right.
  **A follow-up from W3d4**: *a suite the gate stops leaves its folder*.
  On 11 November twelve `kosmos-*` folders under the Mac's temporary
  directory held 3 GB - each the disk of a run the gate stopped for
  hanging, or a control that hung. The gate should remove a stopped
  suite's folder, as a suite that ends removes its own.
  **Two follow-ups from W3c**: *the x86 test guest has one processor*
  (`X86_ARGS` has no `-smp`, ARM's has four), so no x86 suite runs two
  at once - for Diego, since four costs time in every x86 suite; and
  *two doors to randomness*, the libc's `arc4random_buf` and the Crypto
  Kit's `crypto.random` with a generator of its own - one of them should
  stand on the other.
  Later: a released reservation's addresses reused.
  **Two follow-ups from W1d**: a program's own `panic:` and `stderr`
  reach nothing (only the console's owner may write), so a program that
  dies says only its code - give a dying program's last words a way out.
  and ARM's GCC emulated C's `_Thread_local` (`--disable-tls`) - *done,
  11 November*: Diego chose Homebrew's GCC 16.2 for AArch64, `arm-loader`
  18 of 18 (`testing.md` 18.763).
  **Follow-up found on the way** (`testing.md` 18.761): `x86-xavier`'s
  drawn answer left the kit's at the 77th token in a loaded gate and held
  alone - find what in the model's path depends on load (the processor
  count Auto picks, and so the order a product is summed in, is the first
  suspect) rather than retry it.
  **JavaScript from the first page** (Diego: "we need to have javascript as
  well because websites wont work withour" - JavaScriptCore, W4; no JIT
  means interpreted, not absent) and **tested on complex real sites**
  ("make sure you use complex sites like news siutes, youtube, google,
  etc"): recorded copies of a news site, Google, YouTube, Wikipedia in the
  gate, the live sites on the M700 outside it (`docs/webkit.md`).
  **Dependable, with ads blocked** (Diego: "we need to have a dependable
  browser experience", "it should be able to have adblock capabilities or
  plugins"): WebKit's content blockers fed EasyList-form lists, on by
  default, in W8; tabs isolated, the session restored after any stop; and
  **extensions** (WebExtensions) a step after W8, WebKit's implementation
  read first since it is written for Apple's platforms - **and Safari's own
  reused** (Diego: "perhaps we can reuse the safari plugins"): its
  content-blocker lists load as they are, and a Safari Web Extension's
  scripts and pages run on WebKit's `WebExtension` code once it is ported.
- **The web, decided: apps for real work, a light browser, and Linux for
  the rest** (Diego, 14 October 2026, after reading `docs/browser-engine.md`:
  "i think that browsers have become larg OSes themselves", "apps for real
  tasks (writing, listening music, presentations, email, drawing) and stop
  reliying on websites for these and have a light weight browser that is
  powerful enoigh to browse modern websites but not to run gmail and that
  types of huge apps that require 30 million lines of code", and "the linux
  guest idea is great as well to run chromium in alpine linux and see it on
  the kosmos screen. that also serves as a way to run native linux apps on
  kosmos. Linux-on-Kosmos feature"). So:
  1. **Native applications for the work** - Write, Mail, Present, Music,
     Paint - built from kits, as the premise says; not web apps.
  2. **Replaced on 11 November by WebKit, above.** *Was:* a light browser of Kosmos's own, able to read the modern web -
     JavaScript, modern CSS layout, current TLS - but not built to host
     Gmail- or Docs-sized applications. Which engine that is (NetSurf grown
     with QuickJS and layout, or Ladybird, or WebKit's smaller paths) is a
     question for its turn, against this new bar rather than the five sites.
  3. **Linux-on-Kosmos**: Alpine in a sandbox, its screen and input in a
     Kosmos window (Sandboxes V5 and after) - Chromium there for the giant
     web apps, and any native Linux application beside it. Alpine's own
     desktops (Xfce, or `cage` with one application) run there. Designed
     before it is built; **its turn: after Pulses, the PDF reader, Music
     and Remote Screen** - Diego: "i want those apps before we jump into
     sandboxes again".
  The study below stays as the record of why.
- **A real browser engine - studied first, then ported** (Diego, 14 October
  2026: "I want to start using kosmos as a daily os so we need actual apps
  to do work and else", "The major problem now ia the browser which is very
  basic and can't open any major websites", "So we need to improve it
  either porting a better engine like Mozilla or else or chromium or
  something"). NetSurf has no JavaScript and partial modern layout, so the
  sites a day needs do not open. **First a study for Diego to decide**,
  `docs/browser-engine.md`: Chromium, Gecko, WebKit (WPE), Servo and
  Ladybird, each with what it needs of Kosmos (C++ and its library in a
  process, threads for programs, POSIX-shaped sockets, files and timers
  inside the process only, FreeType and HarfBuzz, the GPU), what exists,
  what is missing, steps and an honest size, and how it renders the sites
  Diego uses. Then the groundwork the choice needs, and the port. Remote
  Screen, a real browser on the Mac shown in a Kosmos window, is the
  meantime. **The bar is Diego's day** - "I do Gmail, Google Docs, Gemini,
  Claude, YouTube, and a lot of browsing": four of the heaviest web
  applications there are (a document drawn on a canvas, video through
  Media Source Extensions, long-lived streaming single-page apps), so each
  engine is judged by those sites first and by its size second, and
  JavaScript bolted onto NetSurf is ruled out - it would never open them.
  Gmail is also Kosmos Mail's, natively. **Its turn: after the queue as it
  stands** - Diego, 14 October: "The browser comes after our current queue",
  "Not before" - Pulses, the PDF reader, Remote Screen and Music first.
- **JavaScript, later.** Diego, 30 September, told there is none - NetSurf's
  libraries here parse `<script>` into the document and nothing runs it:
  "yes add it for later". After the browser is fast and redrawn (6zz). The
  engine is the smaller half: QuickJS - small, current, C - in a kit, as
  BearSSL is. The larger half is joining it to the page: the DOM's bindings,
  events and timers. Until then documents work and applications do not, and
  the search setting uses DuckDuckGo's page for browsers without it.
- **A box model.** Margins, padding, borders, `width`, floats. Images and
  forms both wait on it.
- **Images.** `stb_image` is already vendored for the PDF reader.
- **Forms**, which need a box that takes keys.
- **TLS**, without which most of the web refuses to speak. **ASKED on 29
  September** - Diego: "can we reuse all these openssl, tls libraries for
  our browser so it can access https?" - while VNC was being built.
  **Agreed on 30 September: "Go for it"**, after VNC's keys and pointer
  (remote 7b). **The steps**, each with its test and its control:

  1. **Randomness.** `hal_entropy`, with two real sources behind it: RDRAND
     on a PC that has it (the M700's Skylake does; CPUID says), and
     virtio-rng under QEMU on both boards, which the harness adds. A
     syscall hands a process at most a few hundred bytes of it, and the
     Crypto Kit keeps a ChaCha20 generator seeded from it - `crypto.random`
     - since the kernel's job is the source, not the stream. Checked for
     what can be checked: the generator against a fixed key's known output,
     and the source against the health tests SP 800-90B names (no run of
     one value, no stuck output), with a control that hands it zeros.
     **BUILT on 30 September** (`testing.md` 18.293).
  2. **BUILT on 30 September, with 3 and 4 for `fetch`** (`testing.md`
     18.294) - the browser's half of 4 is 6zz c. **BearSSL 0.6**, vendored in `runtime/upstream/bearssl` as released -
     the tarball fetched from bearssl.org on 30 September is the one
     nixpkgs records (sha256 `6705bba1...ff14`) - in a `tls` kit: a
     connection from the Network Kit wrapped, BearSSL's engine fed and
     drained through its ring, `read`, `write` and `close` in Lua.
  3. **Whom to trust**: Mozilla's roots as curl publishes them, held to
     their published hash, turned into BearSSL's trust anchors at build
     time by BearSSL's own `brssl ta` built on the Mac - a build step, as
     the fonts are. And the date from the machine's clock, since a
     certificate's validity is a date.
  4. **`fetch` and the browser speak `https://`** through it.
  5. **The test**: a TLS server on the Mac, reached from the guest through
     QEMU's network, with a certificate authority made for the test and
     added to the guest's anchors - a page fetched whole, and refused: the
     wrong host name, an expired certificate, one no anchor signed. What was proposed:
  **BearSSL**, vendored in `runtime/upstream/`, rather than OpenSSL, which
  is half a million lines built on sockets, threads, files and
  `/dev/urandom` - the personality Kosmos patches out of a port. BearSSL
  was written for small machines: no `malloc`, no system calls, bytes fed
  in and taken out by its caller, which is the TCP ring's shape. It checks
  certificates - X.509, RSA, ECDSA, the large half of TLS and the half
  `crypto.c` has none of - and speaks TLS 1.2 and not 1.3, which nearly
  every site still accepts; mbedTLS is the answer if 1.3 is wanted, at
  more size and with `malloc`. What would be Kosmos's own: **a random
  source first** - there is none (found writing VNC's challenge), and TLS
  over bad randomness works and is not secure - RDRAND on the M700, RNDR
  or virtio-rng under QEMU, in the HAL, served as `/Devices/random`;
  Mozilla's root certificates converted to C at build time, as the fonts
  are; and a `tls` kit in C that the browser, `fetch` and a Discord
  client (6ze) all go through.

### Games: Genexia on Kosmos

- **Genexia ported to Kosmos** (Diego, 14 November 2026: "we have the other
  project we built called genexia which recompiles games to native code for
  faster games instead of pure emulation, we can port genexia to kosmos in
  the future", then "yes add genexia on kosmos to the roadmap", and "but first the browser
  needs to work fast", "so i can use kosmos as a daily driver"). **After the browser works fast** - the JIT and
  *JetSki as optimised as it can be*, measured on the M700. Genexia (`~/GenesisKosmos`, a project of Diego's)
  translates a console game's machine code into C ahead of time and
  compiles it, running it on the console's hardware reimplemented in C,
  with an interpreter for games not yet recompiled. It has Genesis, SNES,
  N64, PlayStation and PSP backends today, and Diego wants Saturn and
  Dreamcast games on Kosmos as well.
  - **Why it fits Nebula as it is**: a recompiled game is compiled before
    it runs, so it is an ordinary image, and the rule that written memory
    never becomes code holds - the dynamic recompilers of PPSSPP and Flycast
    would want the JIT's two mappings instead.
  - **The port is its front end**: everything SDL in Genexia is
    `src/core/main.c` - the window, keys, controllers, timing, sound. It is
    swapped for a window that draws its own pixels (or the window kit,
    `kosmos_window.h`), the audio ring or the Playback Kit in the audio
    band, the window manager's keys, and the counter. Game controllers over
    USB are work of their own. The chips and backends are plain C.
  - **Each recompiled game is an installed application**, its own image in
    `/Home/Apps/<Game>`, as `doom.elf` is.
  - **One SNES**: Genexia's SNES backend replaces LakeSnes rather than sit
    beside it (*kits supply*, a second copy is a defect).
  - **Order**: Genesis and SNES first, PlayStation next, then PSP and N64,
    which draw through OpenGL and so wait for the GPU's 3D (4h) or a
    software path. Saturn and Dreamcast are Genexia's to add first.
  - As an application it gets its feature set, mockup, architecture and
    diagram in `docs/` before any code.
  - The machine for it: a second office mini PC of the M700's kind, newer -
    a ThinkCentre M720q or M920q, or an OptiPlex 7060 Micro: an Intel I219
    for the network and UHD 630 graphics, both families Kosmos drives.

### A daily driver - BeOS reimagined for this era

**AGREED on 14 November 2026.** Diego asked what is left for Kosmos to be
a real daily driver like macOS, Linux or Windows, and then: "Yeah let's
keep that check list for daily driver but always with a focus on
performance, media machine and productivity", and "Kosmos is my reimagined
beos for this era". So this is not a race to the big three's feature
lists. It is the list of what stops a person using Kosmos all day, read
through BeOS's bet: **fast**, **a media machine**, and **productive**. Each
item is weighed by those three before it is started, and each one, when
started, is a design of its own (feature set, mockup, architecture,
diagram, as an application's is). It keeps the order *one thing at a
time* - this is the list, not the queue.

**What a day on Kosmos is today** (checked against the tree on 14
November): JetSki for the web, YouTube with sound; Mail, Write, Tracker,
Music, Video, Photo, Paint, the IDE and TinyCC; Packages; SMB sharing;
Xavier; Bluetooth keyboards and mice; storage on AHCI, NVMe
(`hal/pc/nvme.c`, written for the ThinkPad) and USB sticks; Ethernet on
Intel and Broadcom; sound on HDA. A desk machine on a wire can already
spend a day here; a laptop cannot.

**1. Performance - fast, and still fast when busy**
- **JetSki finished**: the JIT, Settings, About, and hours of use without
  growing - the browser is most of a working day, so it leads.
- **Memory returned**: free pages given back, a pressure signal for
  WebKit, a leak test (the three pieces above, under JetSki).
- **The GPU for the desktop and for applications**: composing on the GPU
  (`docs/m700-2d.md`), then a 3D API applications can use (4h) - WebGL,
  video and scrolling all lean on it.
- **Bounded under load**: the `x86-xavier`, `x86-film` and `x86-script`
  divergences under a full gate (`testing.md` 18.822) are what `make
  stress` exists for - a busy machine must still give the same answer.
  On 18 November three prepushes of 0.11.489 each failed one suite, a
  different one each time, and each passed alone: `x86-film` (a stretch
  of sound read as zeros, as at 0.11.479 and 0.11.480), `x86-machine`
  (two presses unanswered in 15 s; 41 s under the gate, 9 s alone) and,
  in the gate before, `x86-desktops`' loader window and `x86-sound`'s
  tone at 410 Hz for 440; then `x86-profile` (753 samples where about
  1059 were due) and `x86-ahci` (no probe command ended by its
  interrupt). Ten cores running 132 suites is the load, and that night
  macOS's `BackgroundShortcutRunner` took two thirds of a core on top
  (load average 12 before the gate). A suite that waits a fixed 15 s
  for a press, or counts samples a busy host cannot deliver, is the
  first to fix.
  **`x86-film`'s gap, found** (18 November): the suite's program runs
  from `/Temporary`, and its sound thread is *not in the audio band* -
  `run_film.py` now prints it, "away at most 15.8 ms, its input dry 0
  times" on a quiet host. Only a file the image serves can declare
  `kosmos: needs audio` (`binfs` reports needs, `ramfs` and `diskfs` do
  not), so the display band can outrank it on a busy one; `--load`
  plays through the Video app, in the band, and failed once in all these
  gates. **For Diego**: should a program in `/Home` or `/Temporary` be
  able to ask for the band - it is bounded by its budget, which is what
  made the band safe - or does the suite play through a program the
  image serves?
  **0.11.492's prepush** failed both: `x86-film` "a 3.00 s film took 2.58
  s by its own clock" with its sound thread away 211.6 ms, and `--load`
  a gap at 0.60 s - so the Video app's path, in the band, is not immune
  either, and the clock running *ahead* when the thread is starved is a
  bug of its own (the position should not pass what was played). The
  image serves no program for a test alone; that would be a Makefile
  list (`KOSMOS_TEST` images only), which the second answer needs.
  **The suite's half answered in 0.11.493** (18.892): it plays through
  `listen`, a program of the image's that declares `needs audio`, so it is
  in the band - 13.3 ms away at most. Who else may ask stays Diego's.
- **The optimisation phase** below, as it stands.

**2. A media machine**
- **Video**: M6, the Video application on the Media Kit, every format,
  Big Buck Bunny first (`docs/media.md`).
  **M6 written and decided, 23 November** (`media.md`, *M6*): `media.elf`
  a system image in `/Home/System/Media`, seen as `/Kosmos/Media`; the
  Media Kit's Lua door; `video.lua` on it; Video and `listen` in it; the
  vendored closure and `mp4.lua` out of the tree, and the old Music
  without M4A until the new Music's P5. **M6a built** (0.12.94,
  `testing.md` 18.1015): `media.elf` in `/Home/System/Media`, seen as
  `/Kosmos/Media`, and the Lua door's demuxing, held to `mediatest`.
  **M6b built** (0.12.95, 18.1016): decoders from the door, pictures onto
  a surface and sound as an address, every stream's frames and times held
  to `mediatest`'s. **M6c built** (0.12.96, 18.1017): `video.lua` on the
  door, Video a system application in `/Home/System/Apps/Video` naming
  `media.elf`, WebM and Matroska opened, `listen` and `play` in the image;
  a system application's `needs audio` granted. **Owed from M6c**:
  Tracker's preview of a film (Q4) runs outside `media.elf` and shows the
  refusal; a preview drawn in `media.elf` and lent to Tracker brings it
  back. **M6d built** (0.12.97, 18.1018): the vendored closure, the
  `h264` kit, `mp4.lua` and the Playback Kit's AAC out - one FFmpeg in the
  tree. **Owed from M6d**: (1) `playback_open`'s `config` and `config_n`,
  unused since, go the next time WebKit is built (its port passes them);
  (2) `arm-media`'s film check needs `media.elf` on its disk, and an
  AArch64 `media.elf` (W5's FFmpeg built for ARM), when the ARM suites
  resume. Next: M6e, Big Buck Bunny.
- **Low-latency audio, in and out**: a microphone, USB audio interfaces,
  and the audio band for a web process (M4's owed pieces).
- **Video calls**: WebRTC in JetSki - the camera that exists, the
  microphone, an echo canceller.
- **Displays**: a second monitor, one plugged in while running, and a
  scale per screen.
- **Music and photos as libraries**: Music after VOX (`docs/music.html`),
  photos by their attributes - BeOS's queries, not a database beside the
  files.

**3. Productivity - a machine you live in**
- **Wi-Fi**: the one missing piece that keeps Kosmos off a laptop; Intel
  first, the AX201 in the ThinkPad and the M700's family.
- **Sleep and wake, and power**: a lid closed and opened to the same
  desktop (ACPI S3/S0ix, every driver saving its device), idle cores in
  deep states, devices powered down - an hour's battery is not a laptop.
- **Search**: the indexer and a search window over names and contents,
  on kfs's attributes and live queries - BeOS had it first.
- **Calendar and contacts**, beside Mail; Sheets and Present after Write.
- **System updates with a way back**: Kosmos itself updated as Packages
  updates applications, and the last working one kept to boot if the new
  one does not.
- **Login, lock screen and encryption at rest**: `/Home` sealed with the
  Crypto Kit, so a lost laptop gives nothing away.
- **Permissions a person grants**: the per-launcher consent step.
- **Crash recovery**: a server or application that dies restarted, with
  a report, the desktop untouched.
- **Backups**: `/Home` kept elsewhere, automatically, and restorable.
- **Typing every language**: dead keys and layouts first (Latin American,
  Diego's keyboards, 18 November 2026: "Latin"), then input methods;
  accessibility - zoom, contrast, a screen reader.
- **Printing**, last; and **Linux in a sandbox** (`docs/linux.md`) as the
  safety net for whatever Kosmos does not have.

**The order agreed on 18 November 2026**, from `review.md` section 6, for
the M700 as a desk machine. First **a whole-tree cleanup and review**,
ending at 0.12.0 (Diego: "I think we can now do a full code cleanup and
review before we continue", "There is for sure old code that we don't use
anymore and we can optimise the entire system"): dead code, stale comments,
work nobody reads, and speed only where a profile says so, read by parallel
helpers area by area and every finding checked before anything is removed.
**Then 3D, G1 to G5** (`gpu3d.md` section 6; Diego, the same day: "Yes do
the 3d api work after the cleanup is done"): Mesa and LLVM built for
Kosmos, `lavapipe` headless, a window and `vkcube`, GL and GL ES by Zink
with TinyGL retired, and WebGL in JetSki - all of it in QEMU. G6 to G9, on
the M700's GPU, came after the daily-driver items below. **Reordered on 19
November 2026, GPU first** (Diego, asked how far the flight simulator was,
chose "GPU first: G3, G6, G7, then simulator"): G3, a window and `vkcube`;
then G6, `intelgpu` for many programs, and G7, `anv` on the M700; then
the flight simulator, designed first. **G4 and G5 straight after Flight**
(Diego, 20 November 2026, asked whether GL ES still made sense with
Vulkan there: "do G4 and G5 after flight") - GL and GL ES by Zink over
Vulkan, then WebGL in JetSki on ANGLE's Vulkan backend, both in QEMU - **then
Quake3e on Vulkan** (Diego, 20 November 2026: "add quake3e to the roadmap
after flight"; `docs/quake3e.md`, Q0 to Q6: the design agreed, key
transitions and pointer capture as kits with Quake 1 their second user, a
dedicated server, the client on `lavapipe`, `anv` on the M700, the QVM
JIT, UDP and multiplayer) -
then G8, G9 and the daily-driver list, in their order. **Reordered on 21 November 2026**, with Flight done (Diego: "Now that the flight sim is done we need to focus to other things", "Quake 3e port so I can play tomorrow", "Then Xavier with gpu support with vulkan (llama.cpp supports vulkan)", "Then we need to work on the daily driver requirements"): **Quake3e first** (`docs/quake3e.md`, Q1 to Q4 for a game he can play on the M700, Q5 and Q6 after; Q1, pointer capture with Quake 1 its first user, built in 0.12.65, `testing.md` 18.985; Q2 and Q3 together - the engine in a Kosmos window on lavapipe, the game's code ioquake3's compiled native since the demo's QVMs are older than the engine - built in 0.12.66, 18.986; Q4's first half on the M700 the same night - 125 fps, the cap, on the HD 530 at 1280x720; **Q7, full screen, asked on 22 November 2026** (Diego: "Add full screen to the roadmap yes") - the window manager has full-screen windows already (the video player's, Cafesa3D's F11), so it is `KW_FULLSCREEN` in the C Window Kit, Quake III its first user and Doom, Quake 1 and Flight its next, and `r_fullscreen 1` honoured (`quake3e.md` Q7); **then Xavier on the GPU through Vulkan**, designed first - the LLM Kit is Kosmos's own, so whether it gains Vulkan compute of its own or takes llama.cpp's Vulkan backend is that design's question; **then the daily-driver list**, in its order, and G4, G5, G8 and G9 placed among it when Diego says. The simulator takes G9's full-screen flip
when that lands. **The simulator flies over real places** (Diego, 19
November 2026: "Can we use real world maps for the flight simulator?", "So
i can choose q city to fly", "And see the actual satellite images"):
designed in `docs/flight.md`, `flight.html` and `flight-architecture.png`,
agreed on 20 November (Diego: "Yes to all", the six recommendations taken) - any city searched by name, its terrain from Mapzen's
elevation tiles and its satellite imagery from Esri, through the `tiles`
server grown to several sources (F1), the Map Kit's elevation (F2), the 3D
Kit on Vulkan and its terrain (F3, F4), `flight.lua` (F5), sound,
weather and shadows (F6) - and buildings, OpenStreetMap's outlines stood up with the photograph's roofs (Diego, 20 November: "for f6 yes do buildings") - **B1-B3 built in 0.12.45** (18.965: heights read, `k3d_extrude.c`, the buildings stood up by the terrain, drawn plain); **B4 built in 0.12.46** (18.966: the roofs wear the imagery at zoom 16, a missing piece the walls' concrete); **shadows S1-S2 built in 0.12.47** (18.967: one sun map in the 3D Kit, the aircraft and buildings casting, H in Flight, 9.5 to 12.6 ms on the M700; the panel checks' failure was the Monitor's graphs read as Flight's window, fixed); **weather and wind W1-W2 built in 0.12.48** (18.968: Clear, Haze or Low cloud - an overcast deck 900 m over the field - and 10 or 25 kt from N, E, S or W, carried in the air and felt on the wheels); later the terrain casting and cascades, and cloud with gaps; and **the tower view in the real tower**, wanted: it stands on the field's reference point, which at Heathrow is among the terminals, 2.2 km from the runway - OpenStreetMap tags the tower (`aeroway=control_tower`) and the vector tiles' `aeroway` layer may carry it - and a game controller's sticks and triggers handed to programs (F7; Diego, 20 November: "I would add gamepad support as well"; **F7a-F7b built in 0.12.49**, 18.969: the pads' page, the frame reply, `w:pad`, Flight's yoke and throttle; F7c on the M700 next); and, asked by Diego on 21 November, **runway lights** as real runways have them (F8c: edges, centre line, thresholds, ends, approach lights, lit from dusk to dawn and under cloud) and **a minimap** of where the aircraft is and where it is heading (F5k: the Map Kit drawing the vector tiles, Maps' style shared in `user/lib/mapstyle.lua`) - **built in 0.12.54** (18.974); and the same day: **ATC switched on and off by the airspace the aircraft is in** (F9; **set aside** by Diego on 21 November: "No atc for now"), **flying itself from one airport to another** (F10: the world re-anchored under a long flight, the autopilot's modes, a route between two airports, the take-off and the landing - Carrasco to Ezeiza) - **F10a built in 0.12.58** (18.978: the terrain centred again under the aircraft every 40 km, the runways the new centre's); **F10b built in 0.12.59** (18.979: the autopilot on Q - heading, height and speed held, the flight model in `model.lua` flown on the host); **F10c built in 0.12.60** (18.980: a route to `fly_to`'s airport - runway into the wind, final fix 10 nm out, cruise for the distance, a 3 degree descent; Carrasco to Ezeiza flown on the host by both aircraft); **F10d-1 built in 0.12.61** (18.981: the take-off, the glide path, the flare and the roll-out, runway to runway on the host; F10d-2, the sheet's Fly to, **built in 0.12.62**, 18.982), **the time 2x, 3x, 4x** (F11, **built in 0.12.55**, 18.975: X), and **aircraft as files of their own** (F12: `Aircraft/<name>.lua` with its mass, engines - propeller or jet - speeds, model and sound; the Cessna first, a 747 next) - **F12a built in 0.12.56** (18.976: the Cessna a file, read as data and checked, an Aircraft row in the sheet); **F12b built in 0.12.57** (18.977: a jet engine that spools and thins with the air, and the 747 as `Aircraft/b747.lua` on Miha Lunar's CC BY 3.0 model); and found and **fixed in 0.12.64**: **Xavier's flake** (18.984: the Mac's reference fused multiply-adds where the guest and an x86 do not, so a long answer parted from it; and the follow-up's `read < 12` was a guess a long draw exceeded); and **Flight's engine heard silent**, found and **fixed in 0.12.63** (18.983: the Synth Kit's thread could apply a start's first note before it had taken the song, and dropped it; `x86-sound`'s `synth_start` starts it 30 times); and **a Keys page on F1** listing every key and the gamepad's (F6h); and **the tyres heard at touchdown, the brakes on Space as well as B and said on the strip, and an idling propeller's drag on the runway** (F8d: Diego, "we need a way to hear the landing sound like wheels squeaking", "a way to stop the plane in the runway", "i am at 0% throttle and the plane is still running on the floor") - which the Super Nintendo, Doom and Quake gain too; Maps gains a satellite view from the same doors. **G6a-G6c built in 0.12.8** (`testing.md` 18.928) and **G6d in
0.12.9** (18.929): the render engine and the blitter on execlists, a hang
watch and an engine reset; **G6e in 0.12.10** (18.930), programs' own
contexts - the protocol, the stand-in under QEMU, images kept across runs
and the engines' default state. **G6 done; G7, `anv` on the M700, next.**
G7 in four steps (`gpu3d.md`): G7a `anv` built with a Kosmos kernel-driver
type and the device described; G7b memory and submission over G6e's
protocol; G7c `vkcube` in a window; G7d dEQP-VK on the M700. **G7a built in 0.12.11**
(`testing.md` 18.931): `anv` lists the M700's GPU, "Intel(R) HD Graphics
530 (SKL GT2)", finds none under QEMU without an error, and `brw` compiles
SPIR-V to Gen9 in a Kosmos process (`x86-anv`). **G7b built in 0.12.12**
(`testing.md` 18.932): a device on the HD 530, `vkCmdFillBuffer` and a
compute dispatch read back right, checked by the M700 suite's *Vulkan on
the GPU*. **G7c built in 0.12.13** (`testing.md` 18.933): the cube drawn by
`anv`, matched to the reference, and presented in a window the M700 suite
finds on the screen. **G7d built in 0.12.14** (`testing.md` 18.934): dEQP-VK on
`anv` on the HD 530, 1,441 of the 3,565 cases passed and none failed;
submit to fence 8 ms in the middle, because the driver polls its fences on
a tick. **G7e built in 0.12.15** (`testing.md` 18.935): the GPU's interrupt.
Submit to fence is 0.22 ms in the middle, against 8 ms. **G7 done; G8, GL
and WebGL on the M700, next** - and the flight simulator after G7, agreed on
20 November. **F1 built in 0.12.19** (`testing.md` 18.938): `tiles` with
several sources, one library (`tiles.lua`) as the door, Maps on it. **F2 built in 0.12.20** (18.940): the Map Kit's
Mercator and elevation, Maps' arithmetic moved onto it; F3, the 3D Kit on
Vulkan, under way: **F3a built in 0.12.21** (18.941), the Vulkan Kit's base
(`kvk.c`) out of `vulkantest.c`; **F3b built in 0.12.22** (18.942), the
renderer on it (`k3d_vk.c`: a sky, meshes with depth, the sun and haze);
**F3c's first half in 0.12.23** (18.943), the renderer in a window through
the swapchain; its second half, the scene on the M700 by `anv`, when the
M700 is booted. **F4a built in 0.12.24** (18.944), the terrain's chunks and
meshes (`k3d_terrain.c`); **F4b built in 0.12.25** (18.945), imagery as
textures and chunks drawn; **F4c built in 0.12.26** (18.946), the door
for Lua in `k3dvk.elf` and a fixed path flown through it; **F4d built in
0.12.27** (18.947), chunks built on a thread of the terrain's own, ancestors
drawn meanwhile, and chunks given back. **F5, playable first** (Diego, 20
November: what was left for it to be playable), F5a to F5d **built in
0.12.28** (18.948): key transitions to a window (`WM_EV_RAWKEY`, the door's
`held` and `pressed`), the flight model, real tiles from `tiles`, and the
Cessna drawn - read by the 3D Kit's GLB reader (`k3d_glb.c`), textured,
its control surfaces and propeller moving. F5e **built in 0.12.31**
(18.951), the strip, laid over the frame by the 3D Kit's overlays; F5f
**built in 0.12.32** (18.952), the cockpit's six instruments; F5g **built
in 0.12.33** (18.953), the graphics panel; **0.12.34** (18.954) Flight
on the M700 - lavapipe on all its cores (Mesa patch 0007) and an image
per GPU (`k3dvk-anv.elf`, chosen by init); **0.12.35** (18.955) the
M700's GPU draws Flight, about 10 ms a frame - the hang was Kosmos's Intel
driver giving none of i915's Skylake registers, the whitelist above all
(`intelgpu_wa.h`); and on lavapipe, still, fewer
far triangles (219 chunks, 2 M triangles, against the design's ~150);
F5h **built in 0.12.36** (18.956), the place box, the credit and the
tower on the city's airfield; F5i **built in 0.12.37** (18.957), the
pause sheet with search, Recent and the runway and final-approach starts;
F5j **built in 0.12.38** (18.958), the island offline, invented in C
(`k3d_island.c`) and handed through `g:invent`; Flight in the dated
screenshot **in 0.12.39** (18.959); then the imagery deeper near the eye
when it is low. **Agreed 20 November 2026, Diego's evening list** (`flight.md`, in
this order): F6a the time of day, dusk among it, **built in 0.12.40**
(18.960); F6b the views named on the screen, **built in 0.12.40**; F6c the propeller drawn so it is seen to turn, and the
engine's sound, **built in 0.12.41** (18.961); F8 real airports - every paved runway from OurAirports,
taking off and landing on it, **F8a built in 0.12.42** (18.962: the data, the
Airports library, the sheet, the runways levelled, B, the 600 fpm rule), F8b
the runway drawn as a strip, **built in 0.12.43** (18.963: the 3D Kit's `w:shape`
and a part's pull towards the eye; the numbers and the island's runway to follow); F9 live air traffic control through a new
Radio Kit, which Music's Radio source wants too - **the radio built in 0.12.44**
(18.964) as `radio.lua` over the download and Playback kits, `radio` at the
prompt, `x86-radio`; **its source waits on Diego**: LiveATC prohibits third-party
use of its streams, so permission, another source, or ATC spoken by Kosmos. **Flakes seen in the 0.12.39 gate** (testing.md 18.959): `x86-jetski`'s
menu check read the menu without "Add to favorites" and "Settings", and
`x86-tcc` had a keyring line inside a program's output. In the 0.12.42 gate `x86-smbd`'s Servers page never showed the visitor within 120 s,
and it passed alone (38 checks); in 0.12.45's second gate `x86-flight`'s cockpit panel check read the row above the panel as 0.12 sky (pitch 21, roll 18) and passed alone at 1.0 (pitch 23, roll 15) - the panel is an overlay and the suite's buildings stand far below that row, so a frame taken mid-switch is the likelier cause (18.965); in 0.12.43's first `x86-flight` the engine rendered at a
peak of 0 and passed straight after (18.963). **Found on the M700, 21 November**: with no
`servers` file in `/Home/Preferences`, the Servers window shows "Screen by VNC, at start" on,
but wm reads only the saved file and does not start vncd - one default, in one place, wanted.
These happened under
the whole gate's load, and both passed alone. Wait for the thing, not
for a time (on a runway at zoom 15 it is 4.5 m a texel, blurred at wheel
height). **Found on the way**: a program installed
in `/Home` was never given what its header declares - the disk does not
read headers as the image's store does - so `needs tiles` reached
nothing; init reads it now, for the declared-only grants. The aircraft (Diego, 20
November 2026): a Cessna 172 from Sketchfab by Viva_1, CC Attribution, as a
`.glb` with 2k textures - credited in `LICENSE` and the About window, as
every vendored asset is. **PNG and JPEG readers with no Lua in them, built
in 0.12.28** (`picture_decode.c`, one decoder each, `gfx.png` and
`gfx.jpeg` on them, a workspace a decode so any thread may); still wanted,
the terrain's builder decoding the tiles' bytes itself, so a turn into new
ground does not decode on the frame's thread. **`x86-dock` split in halves
in 0.12.28** (`x86-dock-1`, `x86-dock-2`, 145 s and 112 s side by side,
against 242 s whole). Found splitting it, wanted: on the whole-width dock a
lens a press opens stays open after the pointer leaves - the wait for "the
icons settled" never ended, and was 120 s of the suite.
Also wanted: `anvtest.c`'s `run()` opens
its own instance and device, a second copy of the same setup with a compute
queue and debug messages; it moves onto `kvk.c` when the base takes a
compute queue, and is proved on the M700, since QEMU has no Intel GPU.
**The gate in ten minutes again** - back to 548 s in 0.12.18 (`testing.md`
18.937: the images' step 137 s to 43, a filter list every make rewrote).
What follows is the room still to win. **A FULL list's objects in the test variant's directory** (`testing.md` 18.822, 18.941, twice): `tcc_kosmos.c.o` and `web_netsurf.c.o` appear in `build/user-x86_64-test/`, linked into nothing, and `rebuilds` rightly fails; find the build that writes them there. (`testing.md` 18.935; Diego's rule, *How to
work here*). 10:24 to 11:16 over the last three gates. It is held by
capacity, 7,102 suite-seconds over twelve slots plus 60 s of images, so
splitting a long suite gains nothing. The suite-seconds have to come down:
the fixed sleeps in the twelve longest suites made waits for the thing they
wait for - `run_dock.py` first, 93 s of sleeps at sixty places - then the
images' 60 s. Measured on 20 November with nothing changed: the image
without filter lists 9 s, the test image 8 s, the x86-64 test applications
19 s, one after another. The first two build into separate directories
but share `build/gen-x86_64` and Mesa's stamp, so running them side by side
is a race, not a saving. Cutting dock's sleeps alone is about 60
suite-seconds, five seconds of gate. The minute is spread across many
suites.
Owed from G7c:
- ~~**Frames a second that measure the GPU.**~~ Done (`testing.md`
  18.936): `window` takes a side, and the GT now runs at its full clock
  for Vulkan. A 1024 square runs at 388 frames a second, and 1200 at 274.
  The screen holds a window to its own height, so 1920 by 1080 needs a
  window that is not square.
- **The copy on presenting.** Each frame is copied twice: by the GPU into
  a linear buffer, and by the processor into the window. At 1024 the
  processor's copy is 0.8 ms against the GPU's 1.05 (18.936), so it is
  now almost half a frame. Rendering straight into the window's buffer,
  or the compositor sampling the GPU's image (G9), removes it.
  The shape found on 20 November, not built. Mesa's WSI already asks a
  backend for the memory its blit lands in (`alloc_shm`, imported as host
  memory). Three pieces would hand it the window's own two buffers:
  `kw_surface` says the region and offset its pixels lie in (the surface
  knows both: `region_plus_one`, `offset`); anv's Kosmos backend binds a
  pointer it is handed when it lies in such a region (`gem_create_userptr`,
  which refuses everything now); and acquire hands the application the
  swapchain image whose buffer the window will show next, `draw_into`.
  Open: the surface starts under the band, not on a page, and anv wants a
  host pointer on one; and the pitch is the window's, which Mesa's linear
  stride must equal.
- **Restarting a machine whose telnetd is wedged.** The Terminal's
  `restart` says "this process does not hold that device", and the
  launcher pad's Restart button did nothing when clicked over VNC. Both
  should restart the machine.
Owed from G7b:
- **Unbinding waits for the whole context to go idle.** The driver
  refuses an unbind while the context is busy, so a program freeing
  memory mid-frame waits for the GPU. A buffer's own last use, from the
  timeline, is the finer answer.
- **Binding scans every binding for overlap.** It is linear in the
  context's bindings; a tree when a program binds thousands.
- **What the GPU reads where nothing is bound.** `anv`'s null bindings
  are accepted and do nothing, as i915's are. i915 points unbound pages
  at a scratch page, and whether `intelgpu` does the same, so a prefetch
  past a buffer's end reads zeros and not a fault, is to be checked.
- **Several queues.** One context a device means one queue; a second
  queue needs a second address space shared by two contexts, which the
  GPU Kit does not offer yet.
Owed from G7a:
- **The device's revision and topology from the driver.** `GPU_OP_STATS`
  says the PCI id and nothing else, so the revision is nought and the
  slices and subslices are Mesa's table's for the id - right for the
  M700's HD 530, and a guess for a part fused differently.
- **`gpu.lua` and the Compute Kit onto the GPU Kit.** The GPU Kit
  (`user/kits/gpu/`) is the one C door to `/Devices/gpu`, `anv` its first
  user; the Lua side still packs the same requests itself.
- **A piece of a buffer object mapped, and one placed** (`gem_mmap`'s
  offset and `VK_EXT_map_memory_placed`): a region is mapped whole, where
  the share window puts it.
Owed from G6d and G6e:
- **The submission's cost**: 11-18 us, where the ring's tail cost 3-4, a
  context loaded each time. A lite restore, or the context-switch
  interrupt rather than a tick, if a frame ever asks for it.
- **Fences pulsed from the engines' interrupt** (`MI_USER_INTERRUPT`)
  rather than the driver's loop: a pulse comes up to a tick, 4 ms, late.
- **A program's contexts let go when it dies**, and its buffers with them.
- **Waits across programs**, for a fence handed on (the window manager's
  present), and **a wait before its signal** - Vulkan allows both, and
  G6e refuses both. **G1's LLVM half built
in 0.12.1** (`testing.md` 18.921): LLVM 23.1.2 for both architectures, its
JIT running inside Kosmos. **Mesa's half built in 0.12.2** (`testing.md`
18.922): Mesa 26.2.5 by its own Meson, NIR building, folding, printing and
serializing a shader inside Kosmos. **G1 done. G2 begun in 0.12.3** (`testing.md` 18.923): a triangle drawn by
Vulkan inside Kosmos; a textured cube with a depth buffer in 0.12.4
(18.924); dEQP-VK next. **It asked for iostreams, and libc++'s locales are
on** (Diego, 19 November: "Turn them on"; 18.925). **And a follow-up it
leaves**: the patches written because there were none - LLVM's
`0003-no-iostreams`, the disassembler's half of Mesa's 0003, WebKit's
WTF 0003 (Int128's printing) and 0004's `char8_t` path - can each go,
taken out one at a time with its suite.
**And four it found, running Khronos's conformance suite** (`testing.md`
18.926), each to be done on its own: (a) **the stacks are compiled in** -
a process's first thread has 256 KB and every other a megabyte
(`kosmos.h`, `USER_MAIN_STACK_PAGES`, `USER_THREAD_SLOT`), where Linux
gives a first thread eight; dEQP-VK keeps a 320 KB array on the stack, and
runs on a thread of its own for it. *No compiled-in limits* says derive
them or grow them, as the pools do - a Nebula change, with the whole gate;
(b) **llvmpipe on a processor without SSE4.1** draws a colour of 1e9 white
where it clamps it to 1 on one with - `dEQP-VK.api.smoke.asm_triangle` on
QEMU's default x86-64 processor; every machine Kosmos runs on has SSE4.1,
so the suite runs on `-cpu max`, and whether this is lavapipe's or ours is
to be found out; (c) **a malloc that cannot say NULL** - the heap's pages
are committed on first touch (`RESERVE_RW`), so a process that outgrows the
machine is not refused by `malloc` but ended by a page the kernel will not
give on touching it. `api.command_buffers` met it on 512 MB and runs on 2 GB;
`api.object_management.max_concurrent` allocates until the driver says out
of memory, which it never can, and is left out of the minute. Committing as
`grow` asks, or `malloc` asking whether there is room, are the two ways in;
(d) **more of dEQP-VK**, a group at a time - `api.info`, `descriptor_pool`,
the rest of `object_management` first - each with its library added to
`runtime/patches/cts/0003`, toward the mustpass list.
**G3 - a window - BUILT in 0.12.7** (`testing.md` 18.927): `VK_KOSMOS_surface`
in Mesa's WSI (`wsi_common_kosmos.c`, patch 0005), a swapchain of FIFO and
IMMEDIATE over a Window Kit window, held in `x86-vulkan` to the offscreen
cube's picture. **Two follow-ups it leaves**: (a) **no copy at present** -
a window whose pixels begin on a page, so a swapchain image can be the
window's own buffer, as `gpu3d.md` §5.5 drew it; today a present copies
the image's rows into the back buffer; (b) **`vkcube`, the demo**, an
application in `/Kosmos/Apps` that turns the cube in a window of any size
and follows its resizing, `VK_SUBOPTIMAL_KHR` answered by a new swapchain.
**And then a flight simulator - ASKED on 19 November 2026, after G7 since
the same day's reorder** (Diego: "after
the 3d api is done and running on gpu, i want to build a simple flight
simulator app that shows the 3d api capabilities"). An application of
Kosmos's own, after G7, when Vulkan runs on the M700's GPU: simple to fly,
and made to show what the 3D API does. Like every app, it starts with its
feature set, mockup, architecture and diagram in `docs/`, agreed before any
code. The question for each piece is which kit supplies it - terrain,
sky, models, the camera, input, sound - so that a second 3D application
finds them already there.
Then, in order: (1) keys - Control-W given back, the desktop's keys on
Super, press and release delivered, layouts and dead keys out of Nebula,
Latin American first; (2) the clipboard redone; (3) JetSki's remaining
basics - find, print, session restore, History's list, suggestions; (4)
search on one door; (5) memory returned and a day's leak test; (6)
restarting what dies; (7) booting from its own disk with two slots; (8) USB
drives - exFAT, writing, NTFS read; (9) other people's files - DOCX, every
Media Kit format, GIF, WebP (built, 0.12.160, `docs/pictures.md`), HEIC (route 1 chosen 30 November, FFmpeg's `hevc` in the Media Kit); (10) Telnet and VNC off in a stable
build, then the lock screen. **(1) keys and (4) search AGREED on 30
November 2026**, every decision as recommended (Diego: "Go ahead with
your recommendations"; `docs/keys.md`, `docs/search.md`) - but for which
caps his key left of 1 prints, asked again - and JetSki's History list
agreed as drawn (`docs/jetskihistory.html`). Write R1, Mail N1 and the web platform after;
the laptop's Wi-Fi, touchpad and sleep a season of their own.
**Three of them next, after the VPN** (Diego, 28 November 2026: "After
vpn let's do 5 and 8 and 3"): **(5)** memory returned and a day's leak
test, **then (8)** USB drives - exFAT, writing, NTFS read - **then (3)**
JetSki's remaining basics - print, session restore, History's list,
suggestions (find on the page is built, `testing.md` 18.866). Each
designed first where it changes a window. **(5) done** (0.12.127-128);
**(8)'s exFAT done** (USB 6f, `testing.md` 18.1046), writing and NTFS next.
**(8)'s writing designed on 28 November, for Diego to agree**
(`docs/drivewrite.md`, `.html`, `-architecture.png`): FAT and exFAT
written by pure writers beside the readers, the drive server handed the
USB write endpoint, Eject in Tracker, the Drives window and the right
click, and three decisions - who may write (A: every program with
`/Drives`), what delete does (A: asks, no Trash), a stick pulled out (A:
said once, opened as it is). **NTFS read built on 28 November**
(`docs/drives.md`, `testing.md` 18.1047): `libntfs-3g` in `ntfs.elf`,
USB sticks read only, BitLocker listed and not opened; **and internal
disks on 29 November** (`docs/drives.md`, *Internal disks*, `testing.md`
18.1062): the M700's SATA Windows volume at `/Drives` beside a stick's,
the firmware's, recovery's and Kosmos's own partitions never read. Read
on the M700 that evening (Diego: "ntfs works!"). **Two follow-ups it
showed**: on the first boot of a new build, init starts the NTFS server
from the `ntfs.elf` on `/Home` at 1.5 s and `systemapps` updates that
package at 4 s, so the old server serves until the next boot - an updated
system package's server should be started again; and `libntfs-3g`'s
messages reach the log without their line ends. The
rest of the list keeps its order after them.

**Two of them pulled to the front, 29 November 2026**, after the shell's
hook-up lands:

- **(10)'s lock, as a login: one password, asked before the desktop**
  (Diego: "kosmos needs a password of login of some sort", "right now the
  system is exposed", "a login screen with the username and password like
  macos", "or at least a password only as we dont have multiyser
  capability"). A password and no user name, because there is one person
  and a name field would be a field with nothing behind it. Asked at boot
  before any window, again on Super-L and after a time idle; the window
  manager draws it and holds every key while it shows, so nothing behind it
  hears what is typed. Kept as a slow hash in the Crypto Kit, never as the
  password, and the same password unseals the keyring (K9), so that the
  keyring's key is no longer beside its file. **And it reaches the
  network**: what "exposed" means most today is `telnetd`, a shell to
  anybody on the network with no password, and `vncd` with none unless one
  is set - so both ask for this password, and a machine with none set
  serves neither. Designed first as an app is - its feature set,
  `docs/login.md`, `docs/login.html`, `docs/login-architecture.png` -
  agreed before code. **Designed the same day** (`docs/login.md`,
  `login.html`, `login-architecture.png`; "login mockup is great!"), with
  Kosmos's mark on the lock. **And face unlock** (Diego: "a way to unlock
  my kosmos computer with my webcam with facial recognition", "like
  windows hello", "and apple faceid"): L8 in `login.md` - the password
  once a start, as both of those require, then a face unlocks the lock; a
  new Vision Kit (finding a face, knowing it) that Photo and Camera can
  use; the face kept as numbers sealed in the keyring; infrared where the
  camera has it, a blink asked where it does not, and the weakness of an
  ordinary webcam said plainly. **AGREED, all fifteen decisions as
  recommended** (Diego, 29 November: "Agreed on both, go with your
  proposals"). Steps L1-L8, in order. **L1 and L2 built** in 0.12.157
  (`testing.md` 18.1064); **L3, the lock and the first-password sheet,
  built** in 0.12.162 (18.1069). **And a user name** (Diego, 30
  November: "it should also ask the user for a user name", "so we already
  prepare for the multi user mode"): `login.md` D16 - a full name and a
  user name on the sheet, `/Keyring/people` in `multiuser.md`'s shape, Name
  and Password at the lock; the user name is the folder `multiuser.md` U2
  moves `/Home` to ("every home directory lives under its username"). **Built
  in 0.12.163** (18.1070). **And a picture** (Diego, 30 November: "the
  user creation needs a avatar selection like macos", "can you create 10
  avatars"): `login.md` D17 - ten pictures drawn by `tools/avatars.py`, a
  row of them on the sheet, the name kept in the person's record, the
  picture shown at the lock. **Built in 0.12.164** (18.1071). **And
  signing in at boot** (Diego, 30 November: "When it's only one user, we
  should also give the ability to auto login", "you can opt in or opt
  out"): `login.md` D18 - *Sign in automatically* on the sheet, off unless
  ticked, the keyring's key kept beside the lock while it is on, one person
  only. **Built in 0.12.165** (18.1072); its switch on the Lock page comes
  with L4. **And the row of people at boot** (Diego, the same message:
  "see a list of the usernames and its picture. So you can click one, like
  Mac OS does"): `multiuser.md`'s *At the lock*, built with U3-U4. **L4,
  Preferences' Lock page, built in 0.12.166** (18.1073): Set, Change and
  Remove through the window manager's own sheets, the switch for signing in
  at boot, *Lock after*, and what a check costs, measured. **L5, Telnet
  asking, built in 0.12.167** (18.1074): `Password:` behind `WILL ECHO`,
  checked on a thread of the Crypto Kit's so the other sessions go on, the
  keyring's per-address waits, and a `telnetd` started by hand refused on a
  machine with no password. Then U1-U2.
- **(2) the clipboard, made universal** (Diego: "cut copy and paste
  shpuld be universal in kosmos", "every app should support it"). Every
  application answers Cut, Copy, Paste and Select All: text where there is
  text, the selection in a list, a picture in a picture, files in Tracker -
  and a window with nothing to give says so rather than being silent. The
  clipboard has no 1900-byte cap and holds types (text, a picture, files),
  in a region rather than a message; the UI kit gives every window the Edit
  items and every text view a selection; the Terminal selects and pastes;
  JetSki's pasteboard is the desktop's; the Linux sandbox and a VNC viewer
  share it; and a suite holds every application in `/Kosmos/Apps` to
  answering. `docs/clipboard.md` first, with the choices that are Diego's. **Designed and AGREED the same day, all nine decisions as recommended**
  (`docs/clipboard.md`, an inventory of 71 applications - 8 answering, 15
  in part, 48 not; "Agreed on both, go with your proposals"). Steps
  C1-C10, after the login's L1-L4.
- **Several people, each with their own `/Home`, after the login's L1-L8**
  (Diego, 29 November 2026: "how hard is to make kosmos multiuser so 2
  users can use it with their own home directories?", then "add multiuser
  to the roadmap after login"). Built on what Kosmos already has: a program
  sees only the `/Home` its namespace was handed, and `diskfs` already
  serves a folder as a root (`/Sandboxes`, `/Models`), so a person's home
  is `/Users/<name>` handed over as `/Home`. Nobody can name another
  person's files, and no Unix permission bits are needed. What it takes:
  the lock picks a person, with a lock file and a keyring each
  (`docs/login.md`, *Not here*); init builds the desktop's namespace per
  person; what belongs to the machine (`/Home/System`, packages, fonts,
  models) moves to a place everyone reads; the servers that hold a
  person's state (keyring, mail, Preferences, Automations, Xavier) run per
  session or know who asked; `telnetd` and `vncd` ask whose account. First
  one person at a time, logging out and in; two logged in at once,
  switched without logging out, is a second and much larger step (a window
  manager each, the screen and sound handed between them). It changes
  `design.md`'s "Multiuser ... out of scope (capabilities solve it
  better)": capabilities are how it is built, so that line moves when this
  is designed. Designed first, `docs/multiuser.md` with a mockup of the
  lock's people, agreed before code. **AGREED on 30 November 2026, D1-D15
  as recommended** (Diego: "Go ahead with your recommendations"): homes in
  `/Users/<name>` and the machine's files in `/System`, administrator and
  standard, a session a group word in Nebula, `/Users/Shared`; built after
  the clipboard, before the installer.
- **Android applications, by Waydroid in a sandbox of its own - AGREED
  on 29 November 2026** (Diego: "Also the android app a support with
  waydroid per your suggestion"; `docs/android.md`, route (a), D1-D7 as
  proposed). A1 binder in the guest (Alpine's `lts` kernel), A2 Android
  booted headless, A3 its screen in a Kosmos window by `cage`, all under
  QEMU first; A4 the M700's number, which decides what follows: A5 more
  processors, A6 sound - both Linux's gain too - A7 ARM applications on
  the PCs, A8 Android as Kosmos sees it (drawn first, as every app is),
  A9 3D by venus, A10 a window per application. Begun the same night: a
  lane on A1-A3's scripts, the main session running them.
- **Telnet stays on by default** (Diego, 29 November 2026: "Telnet
  shouldn't be opened by default when installujy kosmos", then, the same
  evening, "Leave Telnet on"). A stick keeps `USB_TELNETD ?= 23`; the
  login's L4 is what closes it to strangers, by asking the password.
  **And off in a release** (the same evening: "Is good for testiny but
  when we build releases we switch it off because is a security hazard"):
  a development build - a stick handed over, the M700's netboot, the
  suites - keeps it; anything published for another computer to run, the
  QEMU release and a release stick, is built with `RELEASE=1`, which
  empties `USB_TELNETD` and refuses a `telnetd` word in `KOSMOS_ARGS`, so
  no release listens on the network until somebody turns it on in Servers.
- **An installer: Kosmos onto a machine's own disk** (Diego, 29 November
  2026: "we neee to create an installer for kosmos so it can be installed
  on a hard drive"). Today Kosmos runs from a stick or the network, with
  `/Home` on a stick's partition or one made by hand on a SATA disk. The
  installer is an application, started from a stick, that puts Kosmos on
  an internal disk and makes it boot from there: choosing the disk (or free
  space beside another system), the GPT partitions - the EFI system
  partition with Kosmos's loader and image, and `/Home` - the boot entry,
  and the first person's choices (the login's password, the look, the
  network). It is (7), booting from its own disk, and where (7)'s two
  slots - an update written beside the running system, kept if it boots -
  are decided. An application, so designed first: its feature set,
  `docs/installer.md`, `docs/installer.html`,
  `docs/installer-architecture.png`, agreed before code.
  **Designed and agreed the same night** (Diego: "Installer looks great",
  "So insaller goes after the current queue of agreed items"): the four
  documents are written, the decisions D1-D12 taken as recommended there,
  and the steps I1-I13 wait behind what was already agreed - the shell's
  S4 onward, login L1-L8, the clipboard, multi-user - and start then, with
  I1, the Partition Kit.

**The order proposed before**, superseded by the one above: JetSki finished, Wi-Fi, sleep
and wake, M6, updates with a way back, then login and encryption. And the
part no tool replaces: using it as a daily machine for weeks, fixing what
annoys.

### The system

**Bluetooth, for a mouse and a keyboard** - Diego, 17 October 2026: "add
for the roadmap: bluetooth driver to support mouse and keyboard devices".
A host controller driver - on the M700 and the ThinkPad the radio is a
USB device behind xHCI, so the first piece is HCI over USB - then L2CAP,
pairing and its keys kept in the keyring, and HID over Bluetooth: a
Bluetooth mouse moving the one pointer as a USB mouse does
(`hal_pointer_move`) and a keyboard giving characters as any other. Its
feature set and architecture before it is built; a paired device listed
in the devices indicator (5m). **Designed** 20 October (`docs/bluetooth.md`; Diego:
"Can you start building the Bluetooth stack?"): `xhci.c` the transport,
the host stack a driver process of its own, rings between them, `btsim`
for the suites, steps B1 to B7. The M700 has no Bluetooth inside
(`lsusb`); the TP-Link TL-WN725N Diego has is Wi-Fi. **The T14 is the test
machine** (Diego, 20 October): its Intel AX201 carries Bluetooth 5.1 as a
USB device, `8087:0026`, so B3 is Intel's firmware first. For the M700 a
dongle is still to be
bought - a TP-Link UB500 (Realtek RTL8761B) suggested. The keyboard is a
Logitech K380, which is Classic, so Classic HID (B5) comes before Low
Energy (B6); the mouse is still to be named. **Sound to Bluetooth
headphones**, B8 (Diego, 20 October: "I also have AirPods and google
airbuds that use Bluetooth for audio"): A2DP over the Classic stack, an
SBC encoder as a kit, AVRCP for volume, the headphones an output of the
audio server - after B7. **DONE: B1** (0.11.311), **B2** (0.11.312), **B4**
against `btsim` (25 October): `/Devices/bluetooth`, `bluetooth.lua`, `bt`.
**BLOCKED on Diego: B3**, Intel's firmware for the T14's AX201, waits on a
boot of the T14 stick 0.11.313 saying what the chip answers. **NEXT: B5**,
the K380 simulated in `btsim` - connection, Secure Simple Pairing, L2CAP,
HID - so the real keyboard meets a stack that already pairs.
**A Bluetooth app**, agreed 20 October (Diego: "Also we neeed a Bluetooth
app to add and manage devices"): an application of its own in place of
the Preferences page B7 had - turn Bluetooth on and off, see what is
nearby, add a keyboard or a mouse (a passkey shown to type), see what is
paired and connected and its battery, forget one. Designed before it is
written, as every app is: its feature set and architecture in
`docs/bluetooth.md`, its mockup `docs/bluetooth.html`, its diagram
`docs/bluetooth-architecture.png` - **agreed** 20 October ("Mockup is
perfect"), and built at B7 as drawn. It
speaks `/Devices/bluetooth` (`btproto.h`, B4) through
`user/lib/bluetooth.lua`, so the `bt` program and the app are two users of
one door.

**The Sandboxes window, as drawn, and every setting editable** - Diego,
13 October 2026, using it on the M700: "the sandboxes app still is not
pixel perfect per the mockup proposed. is lacking the help section, the
settings for a machine is non editable, it should be all editable, etc".
So: the window held view by view against `docs/sandboxes.html` - the grid,
one sandbox watched and each of its tabs, the sheet - and every difference
listed and closed; a sandbox's Settings tab editable in full (its image,
memory, command, kind, folders, network and ports, whether it starts with
Kosmos), written to its definition and taking effect at its next start;
and the help screen below. **Built 0.11.207** (`testing.md` 18.601): the
drawing's pictures (App_Playground, Device_Harddisk, Folder_generic,
Prefs_Network) on the title, the sidebar, the cards and the chips; image
titles; the machine as "1 of 8 processors", "0.3 of 8 GB given" (3 GB until 0.11.209, 18.603),
"Virtualization: VT-x, EPT"; the watched sandbox's group lit; its header
with Console, Stop, Restart and "..." (Every sandbox, Delete); the Given
panel's rows as drawn; the New sheet as drawn - 128 MB, 512 MB, 1 GB, 2 GB,
folders as chips from the Open window's folder mode with "+ Add a folder",
ports as chips with "+ Port"; and **the Settings tab the same form, filled,
with Save and Save and restart**. Left of the drawing: more than one
processor. **The Memory panel's graph, built 0.11.211** (`testing.md`
18.605) without the guest saying anything: a sandbox's RAM is given on
touch (`MEM_ON_TOUCH`), so the pages behind it are what it uses - "84 of
256 MB" on the card, the panel's graph, and `sandbox list` - and what it
costs the machine. A high-water mark: Linux freeing memory does not give
it back, which virtio-balloon's free page reporting would.

**VNC's pointer lands off where it is pointed** - found on the M700, 13
October 2026, driving the Sandboxes window: on its 1720 by 1440 screen a
click sent at (880, 422) arrived at (844, 467) - 36 to the left, and the
height stretched by about 1.07 and moved 15 down - so a tab was missed for
the panel under it. `vncd`'s scaling of the viewer's position into the
pointer's range, held to a test that clicks each corner of the screen.
**Not reproduced, 13 October, on 0.11.210**: a click sent at (800, 700)
is "wm: button down at 800,700"; one on Files' Desktop row and one on the
Sandboxes window's Stopped row each land on the row, the pointer drawn on
it. `vncd` passes the viewer's position through and `wm` maps it with the
screen's own range, so there is no scaling to be wrong. The likeliest
reading of the first report is a click aimed from a screenshot taken
before the window moved. Closed unless it is seen again.

**The keyboard in a sandbox's console** - Diego, 13 October 2026: "the
console in sandboxes is missing some keystrokes from my keyboard and also
repeating others". Typed by VNC, a long line arrives whole; from the
M700's USB keyboard, "cd lib" arrived as "cd ib" and as "cd liinnnn" - a
key press never seen and a key held past the half second that repeats,
which is the shape of the USB driver collecting the keyboard's reports
late. The driver and a sandbox's vCPU thread are both on processor 0.
Measured before it is fixed.

**Sandboxes' help screen** - Diego, 13 October 2026: "the sandboxes app
needs a help screen that tells the user how it operates and works", after
asking whether sandboxes behave like QEMU: "we need to tell the user that
sandboxes does not behave like qemu that emulates a full pc". A page in
the Sandboxes window - from a Help button in its header - saying what a
sandbox is and is not: **a microVM**, as Firecracker is - the guest's code
runs on the real processor (VT-x, EL2), not emulated - inside a machine
kept deliberately small: no BIOS or UEFI, no PCI, no graphics, USB, disk
controller or sound; a serial console, an interrupt controller and a
timer, and virtio devices for folders and the network. So what runs is an
operating system that boots from a kernel image with virtio drivers -
Linux, Alpine first - and not one that expects a PC (Windows, an installer
ISO), which QEMU or VirtualBox emulate and Sandboxes does not, on purpose:
it is why one starts in about a second. **Only for this machine's
processor** - x86-64 Linux on a PC, ARM64 on an ARM board; translating
another's is QEMU's emulation, not this. **What it is for and why**: a
program from elsewhere kept apart, Linux's software without porting it, a
task thrown away, a service kept running, the processor's speed, little
memory and little to attack (`sandboxes.md`). Then how it works: images,
definitions in `/Home/Sandboxes`, tasks and services, folders read only or
read and write, the network outgoing or by ports, the console, and
`sandbox` at the prompt. Drawn first, beside `docs/sandboxes.html`. **Drawn 13 October** (`docs/sandboxes.html`, *How
sandboxes work: the help*): a page of the window, from a ? beside New
sandbox and a "How sandboxes work" row under the machine - what a sandbox
is, not a whole PC, only for this machine's processor, what it is for, how
it works, and the commands at the prompt. **Agreed ("How sandboxes
work") and built 0.11.208** (`testing.md` 18.602).

**Sandboxes: small operating systems for a task, in virtual machines** -
Diego, 11 October 2026: "i want to explore adding virtualization support to
kosmos", "to launch sandboxes to run small OSes like linux for specific
tasks". Explored in `docs/virtualization.md`, for Diego to decide on: the
hardware's virtualization (VT-x on the M700, EL2 on ARM) as two new kinds of
object in Nebula - a virtual CPU and guest memory, by capability - and a
machine monitor per guest in user space; a sandbox booted in under a second
for one command, given one folder of `/Home` and the network only if asked,
and thrown away. Steps V1-V6; four questions his before anything is built.
Drawn on 11 October as `docs/sandboxes.html`: the Sandboxes application -
cards with each sandbox's state, processors, memory, ports and folders; one
watched, with its graphs, what it was given and its console; New sandbox,
a task or a service; `sandbox` at the Terminal; and each one a `vmm`
process in Processes. Services too (Diego: "can firecracker launch long
lasting processes. like a http server in linux?") - ports forwarded from
Kosmos into the guest. **The mockup agreed, 11 October** ("sandbox mockup is
perfect"), and queued after everything in the queue that night: "lets add
sandbox to tomorrows queue after we finish all thats in the current queue".
The design's questions (`docs/virtualization.md`: ARM in QEMU or x86 on the
M700 first, the first guest, 9p or virtio-fs) and the mockup's three are
asked when it begins.
**Begun 12 October**, with Diego's answers (`docs/virtualization.md`,
*Decided*): ARM in QEMU first, Alpine to a serial prompt the first goal ("the
initial goal for sandboxes is to run a linux distro like alpine"), 9p for
folders, images as packages.
This and the Android card below are the same work.

**Android applications, in a virtual machine** - Diego, 10 October 2026:
"can we create a virtual machine environment to run android apps?" Asked as
a roadmap question; nothing decided. What it would take, honestly:

- **Android is Linux underneath** - its apps run on ART over a Linux kernel
  with Binder, ashmem and SELinux - and Kosmos owes POSIX nothing and will
  not grow a Linux personality (`design.md` 17). So the only fitting shape
  is **a whole Android, Linux kernel and all, as a guest**: Kosmos a
  hypervisor host, the way a Mac runs Android in its emulator.
- **Nebula would gain virtualization**: VT-x/AMD-V on x86-64 (the M700 and
  the ThinkPad have VT-x), EL2 on AArch64 - a guest's own page tables
  (EPT), its exits handled. That is mechanism and belongs in the kernel: a
  virtual CPU as a capability, run by a user process the way a thread is.
- **A machine monitor in user space**, as QEMU or Firecracker are to KVM:
  virtio devices for the guest - block for its disk image, net through the
  stack, input from a window, and a display whose frames land in a region
  the window server composes like any window's. Sound through the audio
  server's rings.
- **An Android image for x86-64** - Android-x86 or AOSP's Cuttlefish built
  for virtio, the one used by the Android emulator - and its apps installed
  inside it; Google's own apps need its licensing.
- **The cost**: a hypervisor and a device model is a project the size of a
  good part of Kosmos so far - months, not a weekend - and its speed is the
  hardware's virtualization, which is near native for a CPU and slower for
  graphics until a GPU is shared (`docs/m700-gpu.md`).
- **The first step, if wanted**: the same thing for a *Linux* guest - a
  minimal VT-x path and a serial console - which proves the hypervisor
  before Android's graphics and input are asked of it. A design document
  first, for Diego to decide on.

- **WANTED on 6 October - a virtual machine: Linux running inside Kosmos.**
  Diego: "Is there a way que could port qemu to kosmos? There is a web
  version callee jslinux that runs Linux virtualization in the browser",
  and then "Put it on the roadmap". **Not QEMU**: its speed is TCG, which
  writes machine code and runs it, and no process here may run code it
  wrote (the rule TinyCC was built around - it writes a file, and Kosmos
  starts it); and it stands on glib, threads, signals, `mmap`, sockets and
  `poll`, a POSIX personality of about two million lines. **TinyEMU
  instead** - Bellard's, the engine under JSLinux: about 20,000 lines of C,
  MIT, an *interpreter* of a RISC-V machine with virtio devices, so it
  needs no rule changed. Its parts map onto what exists: the screen a gfx
  surface, the keyboard and pointer the window's, the disk image in a
  region, the network through the Network Kit. Its x86 mode needs KVM, so
  the guest is RISC-V Linux, not x86 Linux or Windows; a shell, `gcc` and
  small programs should be comfortable on the M700, a heavy desktop not.
  **The shape, by the premise**: an *Emulator Kit* holding TinyEMU's core,
  and a thin *Virtual Machine* app over it - an image chosen, its screen in
  a window, its disk in `/Home`. As a new app it gets its four documents
  first (feature set, mockup, architecture, diagram). **Later, and much
  larger**: guests at full speed would mean Nebula itself a hypervisor (EL2
  on ARM, VT-x on the M700) - a decision about the kernel, Diego's.
- **The games' window: its size and a dots menu** (Diego, 8 October, at
  Quake on the M700: "can we add a window menu to run it at the original
  resolution, 2x size or full screen? also lets use that blank space in the
  app window bar and add the 3 dots menu to add options and settings. same
  thing with the snes emulator"). Doom, Quake and the Super Nintendo draw
  their own pixels, and since one window chrome (0.11.55) their title bar
  is the band the kit draws, empty but for the title. A dots button in it,
  left of the three, opening a menu: Original size, Twice the size, Full
  screen (a check on the one in force), then each game's own options and
  settings - the Super Nintendo's ROM and controls, the engines' sound and
  keys. Scaling in C, nearest-neighbour, through `gfx`; full screen as the
  window manager's. One door for the menu and the sizes, shared by the
  three - a kit piece, not three copies - drawn first as the games' page.
- **NTFS, read only**, so the Windows files on the ThinkPad's NVMe open in
  Kosmos. Asked for by Diego on 14 September while deciding the drives
  design, then left out of USB step 6 to focus on FAT32 and exFAT: "we can
  go back to ntfs anytime later in our roadmap". What is known: Microsoft
  publishes no specification; Linux (ntfs-3g, ntfs3) and Haiku read it
  already, and all of them are GPL, so it is Kosmos's own reader with those
  as references, or their code under the GPL arrangement Doom's builds have;
  and BitLocker, on by default on many Windows 11 laptops, leaves the
  partition unreadable either way. Until then an NTFS filesystem is listed
  with its type, and not opened (`docs/drives.html`). **Asked for again on 8 October**
  ("can we add ntfs read only fs driver to the roadmap?"): wanted, beside
  FAT32 and exFAT behind `/Drives`, read only.
  **Asked a third time on 15 November, with a choice: vendor ntfs-3g**
  ("for the roadmap can we vendor in a ntfs3g driver to read windows
  partitions in kosmos?"), and the M700's SATA disk is what makes it real -
  its Windows partition is beside the `/Home` Windows makes for Kosmos
  (*SATA*, A3). **Agreed as the way**, over a reader of Kosmos's own:
  `libntfs-3g` is a library over a table of device operations
  (`ntfs_device_operations`: open, read, write, seek, sync), and that table
  is exactly the block protocol - so it is vendored untouched under
  `runtime/upstream/ntfs-3g/`, built against `runtime/posix/` as ported
  code, and its device table written once over `blockproto.h`'s READ on
  `/Devices/disks` or `/Devices/blocks`. It runs in a server of its own,
  C, beside FAT's behind `/Drives`, speaking the declared shape every drive
  server speaks. **Read only first**: mounted `NTFS_MNT_RDONLY`, and the
  partition is a disk server's never - the SATA driver's guard holds writes
  to the Kosmos partition, so a Windows partition cannot be written even if
  the reader is wrong. Writing is a decision for later. A partition BitLocker
  holds is listed as such and not opened. Its suite: an image made by
  `mkntfs` on the host (Homebrew's ntfs-3g), files of known sums read back
  through `/Drives`. **Built on 28 November for USB sticks** (`docs/drives.md`,
  `testing.md` 18.1047), with `mkntfs` built from the vendored library
  rather than Homebrew's, which needs macFUSE and a password. **Internal
  SATA disks on 29 November** (`testing.md` 18.1062). **Left**: the
  ThinkPad's NVMe disk, which has no driver yet.
- **SMP.** Moved up to *Being built now* — see there, and `docs/smp.md` for
  the map. **This entry used to claim the kernel was "written SMP-ready: no
  loose mutable globals, a per-CPU pointer, a per-CPU runqueue with one CPU
  in it", and none of the three was ever true** — the same sentence
  `CLAUDE.md` carried from the first commit and corrects. All three are true
  now because somebody wrote them, seven months later, which is the
  difference between an intention and a fact.
- **An ELF loader**, so a program can be loaded rather than compiled in.
- **SSH**, in layers with test vectors at each: the binary packet protocol,
  Curve25519, ChaCha20-Poly1305, userauth, channels. The one place here
  where a bug is *silent* — a wrong nonce keeps working and is not secure —
  so "it connected" is not evidence. **Asked for, 30 November 2026** (Diego: "Can we do ssh client
  and server so we stop using Telnet at some point?"; "Yes" to its design
  first): an SSH Kit in C that `sshd` and an `ssh` client both use; the Mac
  speaking to it with its own `ssh` and `sftp`, and `kosmos_telnet.py`
  retired; sign-in by the machine's password through the keyring's `login`
  door (L5) or a key kept in the keyring; Telnet kept until SSH passes the
  suites, then gone. `docs/ssh.md` - feature set, architecture, eight
  decisions, steps S1-S8 - and `docs/ssh-architecture.png`, written on 30
  November and **agreed the same day**, with three decisions changed:
  the host key outside the password's seal so a machine answers SSH from
  its first second (4); **Telnet stays**, beside SSH, with nothing planned
  to remove it (5); and **`vi` works** - "i want vi to work as well" - so
  the Terminal becomes a terminal, through a new VT Kit, a grid and the
  console's size (6, step S7). **S1, Ed25519, built in 0.12.168**
  (18.1075), on BearSSL's SHA-512 rather than a second one. **S2, the SSH
  Kit's transport, built in 0.12.170** (18.1076), held to the Mac's own
  `ssh` and `sshd` both ways. **S3 and S4, the keyring's `ssh` door and
  `sshd`, built in 0.12.171** (18.1077): a key or the password, a command
  and its exit status, a terminal, `ssh-keys`, `remoteshell.lua` shared
  with telnetd, and the suite `x86-sshd` with the Mac's `ssh`. **S5,
  SFTP, built in 0.12.172** (18.1078): `scp`, `scp -r` and `sftp` from the
  Mac, the file bytes through a region. **S6, built in 0.12.173**
  (18.1079): SSH's row in the Servers window, and *Over the network* on
  Preferences' Lock page - the host key, the keys let in, Remove, paste. **S7, built in 0.12.174** (18.1080): the VT Kit,
  the Terminal's grid, `CON_OP_SIZE` and `CON_OP_GRID`, RAW with a time
  limit and a resize. **S8, `ssh`, built in 0.12.175** (18.1081): the client in the
  Terminal, known hosts, the password only after the key is proved, and
  the suite `x86-ssh`. **Still wanted from S8**: `vi` in a Linux sandbox
  over SSH, and the Mac's sshd by hand.
- **Get Info**, and editing attributes from the desktop. The query engine
  works and nothing writes an attribute, so the search box finds only what
  `attr` put there.
- **A name in the query index.** `name:*.png` cannot be a query today, so
  the search box filters locally instead. BeOS indexed `name` precisely so
  it could be one.
- **File types**, as a preferences application rather than a table compiled
  into the image.

- **App Inspector: an x-ray of one application, by layer.** Diego, 15
  September, after a page took a while to load in the browser: "allows you to
  do an xray of an app and what app is doing internally where is spending time
  in lua land, in c land, in servers, drivers, etc", "so the profiling is
  necessary to understand where the app is wasting time in loops in lua or in
  the filesystem, what servers are being called", "will allow me to see and
  understand where is the cpu time spent by layers, modules, services". This
  is the *app profile* he asked for on 11 September, widened from "C, Lua,
  messages" to the servers and drivers underneath.

  **His condition stands and decides the design**: "not sure if we can do this
  already or we need plumbing on every app. if every app needs plumbing thats
  not really necessary then." So nothing an application has to opt into.

  **What exists already, and it is more than half of the vocabulary.** The
  window manager keeps seven counters and hands them over, which is what
  `frames` divides by a clock - stage by stage, with what each allocates,
  which is how the console's marshalling was found to cost four times the
  worst collector pause. Processes has per-thread CPU accounting and shares
  (`/lib/procshare.lua`). `sys.info` reports the pools and `gc_pause_max`.
  None of that says *which layer inside one process*, and none of it says
  which server a process is waiting on.

  **The shape that needs no plumbing**, to be checked against the code before
  any of it is built: the kernel records, on each timer tick, the interrupted
  user PC of the processes being watched and whether the thread was running,
  in a syscall, or blocked in IPC - which is thread accounting, and stays
  inside what the kernel is allowed to know. Every process runs the same
  userland image, so **one symbol table classifies all of them** - the Lua VM
  and its collector, the C kits, the libc, the syscall path - and the
  symbolisation belongs in userland where the image is. Time blocked in IPC is
  attributed to the endpoint waited on, which is what names the *server*: the
  filesystem, the compositor, the disk. A driver's own time is that driver's
  process, which the same sampling already covers.

  **What is not yet answered**: whether the tick handler can record a PC
  cheaply enough to leave on; where the symbol table comes from at runtime;
  and how a server's time is divided among the clients that asked for it,
  which is the difference between "the filesystem is slow" and "this
  application asks it too often".

  **Drawn before it is built**, like every app since 14 September:
  `docs/appinspector.html` first, changed until Diego agrees, then the code.
  The browser loading a page is the first thing to point it at.

  **Step 1 agreed on 29 September - the engine, pointed at the M700.** Diego,
  after `diskfs` went to C: "lets profile in the m700 the Lua VS C", and "Lua
  is great but it might be best suitable for programs and apps only?" - the
  question of which system Lua, if any, moves to C next, to be answered by
  where the time goes on the real machine rather than by argument. No window
  yet, so no drawing yet:
  - **The kernel samples**, only while a profile runs: each processor, at
    each tick (250 a second), records the process, the address it was
    interrupted at and whether that was a program, the kernel or idle, into a
    ring of its own that the profiler drains. Allowed only to a process
    granted it - `SPAWN_PROFILE`, asked for by `-- kosmos: needs profile` -
    since where every program is, is more than a program should see.
  - **`profile SECONDS`** runs it and saves the samples, with every
    process's name and image, in `/Home/profiles`, and says each process's
    share at the end.
  - **On the Mac, a report** - `make stick-log` brings the file back and
    `tools/profile_report.py` puts every sample in its layer with the build's
    own link map: the Lua VM, its collector, the Lua libraries, a C kit, a
    server, a driver, the libc, a vendored engine, the kernel, idle - per
    process and in all, as a page.
  - Then **step 2**, a process's waiting attributed to the server it waits
    on, and **step 3**, the window, drawn first.

  **Step 1 BUILT, 29 September** (`testing.md` 18.284): `kernel/profile.c`,
  `SYS_PROFILE`, `profile`, `make profile-report`, `arm-profile` and
  `x86-profile`. Two things it found at once, both in the report: a
  syscall's time lands on the instruction after it, because a syscall runs
  with interrupts masked, and the report counts it as the kernel's; and the
  kernel's own interrupt work is not sampled at all, for the same reason.
  Next: `profile 30` on the M700 with the desktop in use, and the answer to
  Diego's question from it.

- **FOUND on 29 September, by the profiler on the M700 (0.10.194) - the
  console server spends half to three quarters of a core in two syscalls.**
  An idle desktop: `console` 71% of one processor, 54% of it on returning
  from `getchar` (`next_byte`), 28% from the key-event syscall
  (`drain_key_events`), 13% from its own `wait`; with Cafesa3D, a film and
  Music going, 48%. Its C is nothing - the time is inside those syscalls. On
  a PC both go through `drain()` in `hal/pc/i8042.c`, and the M700's boot
  found an i8042 ("the chip a laptop still has") while its keyboard is USB.
  **Not yet known, and to be measured before anything is changed**: whether
  that controller - likely the firmware's USB emulation, gone once the xHCI
  driver takes the controller - reads as `0xFF`, "a byte waiting", so every
  drain reads its bound of 32 bytes, 64 port reads, and the pending check the
  kernel runs on every interrupt does the same. The first step is counting
  what `drain()` reads, in `diagnose`.

  **Built the same day** (`testing.md` 18.285): a status of 0xff ends a
  drain after one read, sixty-four such drains in a row retire the
  controller, and the log says what draining cost - once when it retires,
  once after a hundred thousand drains. For the M700 to confirm with the log
  and a second `profile`.

  **0.10.195 on the M700, sixty seconds** (29 September): the console at 30%
  of a processor, down from 53% under a comparable load, and still almost
  all on the way back from the same two syscalls - so the controller was
  most likely *not* retired, and the port does not read 0xff. The reading
  that fits now is a firmware still answering for the controller, each port
  read a trap into System Management Mode - which stalls every processor
  while it runs. The log's `i8042:` line decides; `diagnose` was not run on
  that boot.

  **It said** (`testing.md` 18.287): one read of an empty status a drain,
  6.4 us each - the firmware in System Management Mode - about 2,400 a
  second, which is 1.5% of a processor and not the console's 30%. So the
  next stick times every syscall while a profile runs, and drains on a
  question at most once a tick.
- **FOUND for the third time on 29 September - `PANIC: spinlock: gave up
  waiting` in a loaded gate**, on the endpoint lock, twice in one run
  (`testing.md` 18.134 and 18.287). The bound is ten million spins, about
  ten milliseconds on AArch64 under TCG - less than a Mac running a gate's
  guests may pause one of them - so a holder whose host thread is paused
  trips it as a deadlock would, and the line cannot say which. The fix
  18.134 named: **a bound in counter time** - a second is a deadlock on any
  machine, and not a paused thread - and **the holder asked for its PC**
  when it does fire, so the next one says what it was doing. **DONE the
  same evening** (`testing.md` 18.289): the second, and - since a holder
  with interrupts masked cannot be asked anything - the lock records the
  function that took it, and the panic prints it.
- **FOUND on 29 September, by a sixty-second profile on the M700 - Doom's
  sleep is a spin.** `DG_SleepMs` (`user/installed/Doom/doom_kosmos.c`)
  waits by yielding until the counter passes the deadline, and a yield on
  eight processors with room on them comes straight back: 84% of Doom's
  samples land on the way back from it, about 29% of a processor spent
  waiting. The kernel sleeps in scheduler ticks (4 ms) and Doom asks for 1,
  so the answer is not simply `kosmos_sleep` - it is the Lua loop waiting on
  the frame rather than the engine waiting on the clock, or the one-shot
  timer `architecture.md` §5 is heading for. Quake's and the Super
  Nintendo's waits to be looked at the same way.

  **Fixed the same day, on Diego's "fix the doom sleep too"** (`testing.md`
  18.286): `DG_SleepMs` sleeps a scheduler tick at least; under QEMU Doom
  went from 65% of a processor to 6% at the same frames a second. `make
  doom-check WAD=...` holds it. Quake does not sleep in its engine; the
  Super Nintendo still yields through the last half-frame before one is
  due (`snes.lua`), which is the same shape, smaller.

  **Confirmed on the M700 with 0.10.195**: Doom at 2.1% of a processor,
  from 34% on 0.10.194, its sleep gone from the profile.
- **FOUND on 29 September, writing the profiler's suite - on QEMU's x86-64,
  one processor.** Two spinners in the display band kept `profile`, asleep a
  quarter of a second between drains in the same band, from running for
  about 46 s of ticks (10,376 samples lost), and the one of them that asked
  `/Temporary` something four times a second had 94% of the processor
  against the other's 6%. And eight seconds of the counter ended in about
  one and a half. Neither was chased: the first is a responsiveness
  question - a program that blocks is supposed to be woken and run - and
  wants reproducing on ARM with one core and on the M700 before any theory;
  the second may be QEMU's x86-64 TSC under TCG and nothing of ours.

**WANTED, not scheduled - Kosmos Mobile, on ARM phones.** Diego, 25
October 2026: "add a plan to create a mobile version of kosmos to run on
arm android devices like the google pixel or Samsung Galaxy". Written down
as a plan, to be designed as an application is - feature set, mockup,
architecture, diagram - and agreed before any of it is built.

*What is in its favour.* A phone is AArch64, and Kosmos is AArch64 first:
the kernel, the exception levels, the GICv3, the generic timer and PSCI for
the other cores are what the QEMU board already uses. A phone's bootloader
leaves the screen lit and says where its pixels are (a `simple-framebuffer`
in the device tree), which is `hal_fb_init`'s model exactly. So the first
picture costs a `hal/` and a boot image, not a graphics driver.

*What is against it*, and why it is a large piece of work:
- **Getting in.** The bootloader has to be unlocked: a Pixel bought
  unlocked allows `fastboot flashing unlock` and `fastboot boot` of an
  image of our own, without touching Android on the phone; most Galaxy
  phones sold in the US do not unlock at all, and those that do trip
  Knox for good. **The first target is therefore a Pixel**, an older one
  that Linux's mainline kernel (postmarketOS) already drives, so its
  device tree and drivers are something to read.
- **No serial port.** A phone has no UART a person can reach (some Pixels
  carry one on the USB-C connector's sideband pins with a debug cable).
  The way in is the USB port the other way round: Kosmos as a USB
  *device* - a gadget - that the Mac sees as an Ethernet adapter, and then
  the Telnet console and netboot the M700 already has. A device-side USB
  controller (DWC3) is new work.
- **Addresses from the device tree.** Every board so far has had its
  peripherals at addresses `hal/` knows; a phone's are in the device tree
  its bootloader hands over, and reading it is needed for the Raspberry Pi
  5 as well - the place to start, and useful twice.
- **Touch, and a phone-sized Astra.** A touchscreen on I2C or SPI, a power
  button and volume keys on the PMIC, an on-screen keyboard, gestures, and
  Astra laid out for one hand: a launcher, one application at a time,
  notifications pulled down. Most of this can be built and held in QEMU
  first, with a phone-shaped screen and a multi-touch tablet - **simulate,
  don't wait**.
- **And what a phone is.** Storage (UFS), Wi-Fi and Bluetooth chips with
  firmware of their own, the battery and charging, sleep, and a GPU that
  would be software rendering at first. The cellular modem is out of scope.

*Steps, when it starts*:
- P0, the phone chosen;
- P1, Astra for touch and a phone's screen, in QEMU;
- P2, device-tree-driven `hal/` (the Pi 5 shares it);
- P3, Kosmos booted by `fastboot boot` on the Pixel, the console on its
  screen;
- P4, the USB gadget - Telnet, netboot, the log - so the loop with the
  Mac works on the phone;
- P5, the touchscreen, buttons and battery;
- P6, storage, Wi-Fi.

Not before Bluetooth is finished (Diego, 25 October: "Let's finish
Bluetooth first"), and the order beside the Mac Pro is his.

*Its direction*, Diego, the same day: "We need to do a lot of gestures work
on mobile as it's the primary way of interfacing", "I want to design a
rather disruptive ui", "Not replicate iPhone or android", "I want a way to
have the mobile understand that I have modes like focus, do not disturb,
dumb phone (calls and messaging only), etc", and "We need a way for our
phones to help us have a better life that is not necessarily always
connected and scrolling feeds". So the phone is designed around **modes**
- Essential (calls and messages only), Focus, Rest, Out, Open - with
**gestures** as the way in, and the design begins as a mockup,
`docs/mobile.html`, for him to change until it is right. Its first draft
copied a phone's home grid and shade, and was redrawn the same hour.

### Smaller, and wanted

- **TRIED AND DROPPED on 13 October - a graph as squares, like a meter's
  lights.** Built and shown on the M700, where a Monitor column is two
  pixels wide and the squares read as dots; Diego: "keep the graphs are
  now, i dont like the new proposed look". Solid bars stay.
  Diego, with a picture of a green-over-red LED meter: "i want try a small
  change the graph widget to be little square rather than a full bar",
  "the bars should be the same width as right now but just not a full
  bar". The kit's history graph (`ui.history.draw`) - Monitor's cores,
  Sandboxes' panels, the network's mirrored in and out - draws each column
  as a stack of squares the column's width, a pixel apart, each the colour
  of the series it falls in. Not kept.

- **BUILT on 13 October (0.11.213) - the processor maker's logo in Monitor's chip.**
  Diego, with a picture of BeOS's CPU Monitor, a PowerPC chip with its
  logo and speed on it: "can we try adding the processor brand logo inside
  the chip of our cpu monitor?", "in this case the Intel logo", "can we
  mock it up first?". Drawn in `docs/monitor.html` three ways; Diego: "B
  for the chip" - a chip half as large again with the maker's mark and the
  model on it, and the maker's word beside the model gone. **Built** as
  `ui.processor_chip` in the kit, so About and neofetch can draw the same
  chip (`testing.md` 18.608).

- **DONE on 13 October (0.11.212) - a person's looks, editable, under
  Preferences.** Diego: "all settings and preferences files should be
  editable as per our premise", "add /Home/Themes to the roadmap and build
  it", then "why not /home/preferences/themes?" and "all preferences should
  be under preferences". The looks that ship are in the image, which nobody
  edits; `/Home/Themes` was read only for a name nobody shipped, by the
  window manager alone, and Preferences could not offer it. Now
  `/Home/Preferences/Themes` is part of the one list (`themes.lua`): a
  `.theme` named like one that ships is that look - copy `Night.theme`
  there, change it, and Night is changed; delete it and Night is the
  system's - and any other name is one more look, offered in Preferences
  after the rest. Preferences makes the folder when it opens; its Theme
  row's choices come from the same list rather than a copy of it
  (`testing.md` 18.606).

- **FOUND on 8 October - Scheduler's Policy cannot be changed, and says
  the wrong thing** (Diego, on the M700: "the scheduler app cant change
  the policy scheduler as it raises an error"). Choosing a policy reads
  "could not: this process does not hold that device". The kernel refuses
  on purpose: `sched_switch_to` (`kernel/thread.c`) will not swap the
  policy once more than one processor schedules, since that means draining
  every core's queue at once - and the M700 schedules on eight. What is
  wrong is the window: it offers a choice the machine will refuse, and the
  refusal is `SYS_ERR_DENIED`, whose sentence is about devices. The fix:
  the kernel says why in its own result (a "one processor only" code), and
  Scheduler shows the Policy chooser greyed with "One processor only - this
  machine schedules on 8" when `sysinfo` reports more than one, the quantum
  still changeable. Making policies swappable across cores is a separate
  question, and a kernel one.

- **BUILT on 6 October - names with spaces, end to end** (`testing.md`
  18.414, `design.md` 8.3g). Diego, on the M700: "browsing network shares
  that have filenames that have spaces in will break whatever program you
  want to open it with", and then "file names and directories should be
  able to have spaces", "in kfs as well". An argument with a space is
  quoted - `"/Home/My Pictures/sea photo.png"` - and `files.quote` and
  `files.words` are the one door each way, in every builder and every
  program; a path without one is typed as before. kfs and `/Temporary`
  took any name already and are tested to. **Left**: the window manager's
  startup list names a program by a word, so `wm "/Home/my apps/x.lua"` is
  not a spelling it takes (a path with spaces through Tracker, the Deskbar
  and `open` is); and the Open window's own field trims a name's ends.

- **FOUND on 22 September - Music's two icons have never drawn.**
  `music.lua` asks for `"File_Audio"` and `"Misc_Speaker"` without `.png`,
  and the window manager chooses a decoder by the name's suffix, so both
  commands draw nothing - the empty cover's note and the speaker beside the
  volume. Noticed while `gc:icon` learned to draw at a size (5v); the
  speaker's 14 was a crop of a 32 until then, so it would have been its
  corner even with the name right. The fix is the two names, and a check
  in `run_media.py` that the cover's note is drawn.

- **NOT STARTED - an FTP client.** Diego's, 16 September. The natural next
  program on the TCP stack after `telnet`, and a different shape of problem:
  FTP is two connections rather than one - a control channel that carries
  commands as lines, and a data channel opened per transfer - so it is the
  first thing here that has to *accept* a connection or ask the server to
  open one. `telnet` only ever connects out.

  **What that costs, named before it is started**: passive mode (`PASV`) has
  the client connect out twice, which the stack already does; active mode
  (`PORT`) needs LISTEN, which `state.md` records as absent - "this end
  connects out, which is telnet and SSH. Accepting needs..." - so passive
  first, and active only if a server refuses it. Listing is its own format
  and not a standard one; a transfer wants `/drives` and `/home` to write
  into, which USB step 6 has now made real.

  **`telnet` is already built** (`user/bin/programs/telnet.lua`, 7 September) and is
  deliberately not a terminal: it sends what you type and prints what comes
  back, which is enough for SMTP, HTTP or a daemon's banner. Option
  negotiation - window size, echo, line mode - is a protocol of its own and
  belongs in a program that means to be a terminal. If Diego wants that
  terminal, it is a separate item and a larger one.


- `tools/mkusb.sh`'s closing message still calls the stick's loader unsigned
  GRUB, which it has not been since 13 September.
- **A guest that does not reach Telnet in 120 s under the whole gate.**
  11 October: `x86-shortcuts`, then `x86-servers`, each failed once with
  "the guest never telnetd listening within 120s" and passed alone in a
  minute and a half. The gate runs every suite side by side, and a boot
  under that load is slower than the wait. Measure how long a boot takes
  there, and wait for the thing - the line - with a bound from that, not a
  number that fits a quiet machine.
- **Doom's and Quake's sound** - Diego, 11 October 2026: "doom and quake
  need sound support". Doom's is behind a hook that already exists; both
  play through the Synth Kit's ring as every other sound does, a game being
  one more voice. On the queue after Monitor's refresh. **Sound effects built
  11 October** (`testing.md` 18.550): Doom's through a sound module of its
  own, Quake's through its DMA layer, both into the audio ring from C.
  **Music next**: Doom's is MUS, a score, which wants a synthesiser (OPL
  emulation, or MIDI through the Synth Kit Groove uses); Quake's is CD tracks
  or OGG files, which want a reader.
- **The display harness finds things by an assumed font width.** `kosmos_w`
  in the focus phase is `len("Kosmos") * GLYPH_W`, the bitmap's 8-pixel cell,
  while the Deskbar sizes that button with `gfx.measure("Kosmos")` in whatever
  face is loaded. Any phase that leaves a different face behind moves every
  button, and the failure reads as a colour being wrong rather than a position
  - it cost three runs on 15 September (`testing.md` §18.79). Asking the guest
  where the buttons are, rather than computing it here, is the fix.
- **Jack sensing for the ThinkPad's headphones.** Since 0.10.70 the speaker
  and the headphone jack play together (`testing.md` §18.76), and Diego heard
  Basket Case through the speaker. The jack's pin, 0x21, reports presence
  detect (pin capabilities `0x0001001c`, bit 2): reading it - asked, or told
  by an unsolicited response - is what mutes the speaker when headphones go
  in. The account of how the ThinkPad got sound, from a codec that did not
  answer to an amplifier nobody switched on, is in `thinkpad.md`.
- **USB audio, and choosing the sound devices in Mixer** (Diego, 8
  October: "do we support usb audio? i have a usb speaker that i would like
  to try in kosmos", then "the mixer app that shows volumes should have a
  sound out and in device selector. we need to know which device is
  selected", "we are adding usb audio and else so we need to select which
  audio device is for input and for output", "also what bitrate, hz and
  channels the device has", "16 bit, 24 bit, etc"). Today there is one
  output, the machine's own (HDA or virtio-sound), and USB carries
  streams only inward (the camera's isochronous IN, `usb.md` 8b). What it
  takes: isochronous OUT in `xhci.c`; a USB Audio Class 1 and 2 driver
  (the class nearly every USB speaker and microphone speaks), its
  descriptors read for the formats each offers; the audio server holding
  more than one device and a choice of which plays and which records;
  and **Mixer showing it** - an Output and an Input chooser at the top,
  each device by name with what it is now running at, sample size (16,
  24 or 32 bit), rate (44.1, 48, 96 kHz) and channels, and what else it
  can do. QEMU has a USB speaker (`-device usb-audio`, UAC1), so it is
  built and tested here before Diego's is plugged in. Mixer is drawn
  again first, its chooser and the formats on the page. **Next after
  Xavier on Vulkan** (Diego, 22 November: "I want to do usb audio so i can
  test my edifier usb speakers which they work with audio over usb").
  **Designed and AGREED on 22 November, every recommendation taken**: `docs/usbaudio.md`
  (feature set, architecture, steps U1-U9, three decisions),
  `docs/usbaudio.html` (Mixer with its choosers) and
  `docs/usbaudio-architecture.png`. U1 reads the Edifier speakers'
  descriptors on the M700. **U1-U3 built in 0.12.77-0.12.80, U4 in 0.12.82**
  (`testing.md` 18.1001: which device plays, chosen by name, and a speaker
  pulled out mid-song). **Owed from U4**: a check that makes the x86 kernel's
  expected-fault unwind happen next to the guard page every time - the fix
  (`trap.c`, the unwind on `setjmp`'s stack) was found by one panic under the
  gate and is held by no test.
  **Hi-res, ASKED 22 November** (Diego, after the M60 played: "the edifier
  speaker support hires audio", "can we do that as well", "so we can play
  flac audio file sin full resolution", "in bitrate and all"). The M60's
  setting 1.2 takes 24 bits at 48 or 96 kHz; its ceiling is 96/24. What it
  takes, after U3: a stream opened at its own rate and depth
  (`AUDIO_OP_OPEN` with a format, the Playback Kit's FLAC decoder handing
  24-bit samples on rather than 16); the mix in 32 bits at the output's
  rate; the output's setting and rate following the highest-resolution
  stream playing, the others converted into it (`pcm_convert_to`, widened
  past 16 bits); so a 96/24 FLAC played alone at full volume reaches the
  speaker bit for bit, and one at 192 kHz is converted to 96. Mixer shows
  the format the device runs at and the stream's own. To be written into
  `docs/usbaudio.md` as a step of its own (beside U7) and agreed before
  code. **Written as U10 and AGREED on 22 November** with the player's
  decisions 5 to 7 (sinc resampler, software volume said honestly, other
  sounds shared and said).
  **U10a-U10e built** (0.12.84, 0.12.89, 0.12.91, 0.12.92): the converter
  and the mix past 16 bits, streams in formats of their own, the speaker's
  setting following the best stream, its switch drained, timed and said,
  and each stream said exact or why not (rate, volume, mixed, narrowed).
  **U10f's QEMU half built** (0.12.93, `testing.md` 18.1014): noise found
  bit for bit at the speaker when `exact`, and not when each reason is
  introduced, with QEMU's speaker set to its top (`usbaudio=full`), the
  only level of its own that is unity. Left: 96/24 on the M60.
  **U10g AGREED 23 November** (Diego: "go with C"): Kosmos's master volume
  drives a USB speaker's own volume control where it has one, as macOS
  does, and the mix goes out at unity - exact at any volume; the master
  in the mix where a speaker has none (`usbaudio.md`, U10g). **Built in
  0.12.98** (`testing.md` 18.1019): the range read once, the level set from
  the driver's own loop, QEMU's SET_CUR and its read-back held at 50% and
  the noise bit for bit at the top. Left: the M60's range and a key press,
  over Telnet on the M700; and the Sound and Mixer windows do not yet show
  the speaker's own decibels (an `audio_device_info` change).
  **Hi-res FLAC and AIFF, file to speaker - AGREED 23 November** (Diego,
  showing an album sold as 96 kHz / 24-bit FLAC and AIFF: "will kosmos be
  able to play this hi res tracks?", then "yes add hi-res flac and aiff to
  the roadmap"). What was true that day: the Media Kit decodes FLAC (its
  FFmpeg has the decoder and the demuxer, and `x86-mediakit` holds a FLAC);
  the sound path carries 24 and 32 bits to 192 kHz and the USB speaker
  follows the best stream (U10a-U10f). What was missing, in order, after
  U10g:
  1. **The Media Kit's door hands sound at the decoder's own depth.**
     `dec:sound()` (`media_kosmos.c`, M6b) rounds every sound to 16 bits,
     which was right for a film's track and is wrong here: 24-bit
     samples handed on as 24 (or 32), with the depth said, so a stream
     opened at the file's own rate and depth (`AUDIO_OP_OPEN` with a
     format) receives them untouched. `x86-mediakit` holds a 96/24 FLAC's
     samples bit for bit against FFmpeg on the host.
  2. **AIFF in the Media Kit**: FFmpeg's `aiff` demuxer and its big-endian
     PCM decoders (`pcm_s16be`, `pcm_s24be`, `pcm_s32be`) in
     `tools/w5_build.py`'s list, and an AIFF of 96/24 beside the FLAC in
     `x86-mediakit`.
  3. **The player opens `flac`, `aiff` and `aif`** - Music now, the new
     player (`docs/player.md`) when it replaces it - through the Media Kit
     in media.elf, with tags (FLAC's Vorbis comments and picture, AIFF's
     ID3 chunk) and the format shown as it reaches the speaker:
     *FLAC · 24-bit · 96 kHz*.
  4. **Heard bit for bit on the M60**: a 96/24 FLAC and the same in AIFF,
     alone at any master volume, `exact` and the speaker at setting 1.2,
     96 kHz - U10f's M700 half, with real files.
  These are not a second plan: 1 and 2 are the new Music's P1, 3 its P2 and
  P5, and 4 its P6 (`docs/player.md`), and are built as those steps.
  **1 and 2 built in 0.12.98** as P1 (18.1019): ALAC, AIFF and big-endian
  PCM in the W5 FFmpeg, a sound's own depth and format at the door, every
  file held to `ffmpeg -f md5`.
  **The speaker's suite under the gate's load** (found 23 November,
  `testing.md` 18.1012): `x86-usb-3` fails one gate in two or three. A
  stream stops being taken, or a beep takes 41 s, because the guest is
  starved when the host has every core busy. 0.12.90's audio code fails
  the same way under the same load. To do: make the parts hold, or have
  them say they were starved, as `x86-film` does. **Found in 0.12.98**
  (18.1019), with the driver's new silence line: under load QEMU hands the
  speaker's TDs back late - 16 out, nothing back for 110 ms, then all 16
  at once - so it plays at a seventh of its speed. It is QEMU's, not the
  driver's: every pass drains the whole event ring before it looks, so
  nothing had come back (18.1021; 18.1019 first read it as interrupts
  missed). **Done in 0.12.100** (18.1021): the speaker's parts stop as
  starved after six silences, saying so, and the gate runs a suite that
  said it was starved once more alone.
- **The best audio player, iTunes's ground, hi-res - ASKED 22 November
  2026** (Diego: "design and build a new audio player app inspired in
  itunes and will hires audio support with flac and mp4, m4a, mp3, wav,
  etc", "we want the best audio player"). A library by songs, albums and
  artists with art, playlists and search; FLAC, ALAC and AAC in MP4/M4A,
  MP3, WAV and the rest; and played at the file's own resolution through
  the hi-res path above, the format shown as it reaches the speaker.
  **Designed 22 November** by a lane: `docs/player.md` (tiers, the
  architecture, steps P0-P12, nine decisions), `player.html` (nine
  windows) and `player-architecture.png`. It recommends being Music's next
  version - the October Music design was never built - with a Library kit
  new, and the Media Kit, Playback Kit, `tags.lua` and `pcmconvert.h`
  grown (ALAC and AIFF, any depth, a gapless queue, a sinc resampler). For
  Diego to agree before any code; after U3/U4 and the hi-res step.
  **AGREED on 22 November, every recommendation taken** (Diego: "agreed with your recommendations, go ahead"):
  Music's next version, named Music; after U4 and the hi-res step (U10).
  **The old Music retires when the new one lands** (Diego, 22 November:
  "once the new audio player app si done, pleas retire the current one
  which is old and irrelevant once we have the newone"): `music.lua`, the
  VOX pilot, is removed at P5, with its pieces of `docs/music.md` marked
  answered by `docs/player.md`.
  **P1 to P4 built in 0.12.98** (`testing.md` 18.1019), by four lanes side
  by side: the Media Kit for music (P1), the tag reader (P2), the Playback
  Kit's decoded songs joined gaplessly (P3) and the Library kit (P4).
  Decision 10, the same day: the Playback Kit trims, FFmpeg decodes whole.
  **P5, the window, built in 0.12.99** (18.1020), by a lane: Music in
  `/Kosmos/Apps/Music` on the disk, run in media.elf, the old one gone;
  `x86-player` plays an album of FLACs joined and heard, with the old
  window's checks moved over. **Left from P5**: a folder that exists but
  cannot be listed is passed over in silence (`Library:list_folder`), the
  ThinkPad case the old Music's "could not list" was for; and a missing
  path is said without its reason. Left from P3: the queue's
  feeder as a thread of its own (`playback_queue_*`), more than two
  channels mixed down, and the 24-bit packing in vector types. From P1:
  MP3 comes out as 16 bits, FFmpeg's fixed-point decoder.
- An equaliser in the mixer — the first thing that will want the ring to
  carry something other than what was written to it.
- **Music, as VOX is**, Diego's, 14 September: "the music player is really
  barebones now. can we improve the functionality and style like vox player
  for mac?" Designed in `docs/music.html`: what is playing on top with its
  format, a bar you can drag, one row of controls, a Library found by
  each file's tags read by a reader, playlists, a mini player, and a dark
  look and a light one; WAV and MP3. Decided with Diego the same day
  (`README.md`): tags read from the file rather than written onto it, FLAC
  later - it needs a decoder and a 24-bit path in `sys.pcm` - and the Deskbar
  replicant after the player. Its playing lives in `/lib/media.lua`, one
  engine a video app can share later, at Diego's word. Seeking, which this
  line used to be on its own, is part of it. **Step 1, the engine, is
  built** (`testing.md` §18.66): Music plays through it and its bar seeks.
  **Step 2, the tag reader, is built** (§18.67). Next, the window from
  `docs/music.html`.

  **Asked again on 7 October, with FLAC.** Diego: "how hard is to add a FLAC
  decoder to the music player to listen to lossless audio?", and "the music
  player needs a user interface refresh as we have been changing the ui kit
  a lot for a refreshed look and pixel perfect design per the current
  mockup". So: `docs/music.html` drawn again in today's kit - the looks, the
  header as the title bar, the controls as they are now - and agreed before
  the window is built; and **FLAC** through the decoder FFmpeg already
  brings (the Video Player's, `user/kits/ffmpeg/`), one door in `media.lua`
  rather than a second decoder, its tags and picture read by the tag reader
  (Vorbis comments, `METADATA_BLOCK_PICTURE`), 24-bit files dithered to the
  16 the audio path carries until a 24-bit path is its own step.

  **The icons, decided 15 September**: the vendored Haiku set has none of the
  transport controls - it is applications, files, folders, devices and
  preferences - so Music takes `App_MediaPlayer` for its window and Deskbar
  button, `File_Audio` for a track with no cover and `Misc_Speaker` beside the
  volume, and **draws** shuffle, previous, play, next, repeat, queue and the
  mini player. Diego chose that over vendoring more, which would be a licence
  and a pinned commit to keep in step for shapes that are four lines of Lua
  each (`docs/music.html`).

  **Redesigned in Kosmos's own look, 11 October** - Diego: "lets redesign
  the music app with a more native music app with the ui style of kosmos",
  "it needs to support mp3, wav, flac", "album view as well", "song view as
  now", "a small uv meter", "equializer", "mockup first". The VOX pilot's
  own palette goes; Music becomes a Kosmos window - Tracker's sidebar
  (Songs, Albums, Artists; Places), the header as the title bar, what is
  playing on top as now, with a meter of two rows of lamps, left and right,
  the volume and the equaliser's button. Albums as a grid of covers, one
  opened as its cover, facts and songs. **The equaliser is a kit**, not
  Music's - Video, Groove and the Mixer want one: ten biquad bands in C in
  the sound path, ±12 dB, a preamp and named presets, set by message. The
  meter wants left and right, where the server publishes one peak a stream.
  FLAC as above. `docs/music.html` drawn again and **agreed the same evening**
  ("music mockup is perfect"); `docs/music.md` and its diagram next, before
  code. On the queue after Doom's and Quake's sound. **`docs/music.md` and
  its diagram agreed 14 October** - Diego: "This is good"; steps M1-M6.

  **And drawing them needs a triangle command**, found while building: an
  application that draws through commands has `fill`, `text` and `image` and
  nothing else - `triangle` and `disc` are surface methods, reachable only by
  a window that draws its own pixels, which Music is not. Rectangles cover
  pause, the skip bars and the queue; the play arrow as a staircase of fills
  is visibly stepped at 18 pixels. **Diego chose to add the command** (16
  September) rather than accept that or generate seven pictures: the primitive
  is already in C, and the restyle after Music wants triangles for menus,
  sliders and disclosure arrows. **Built the same day** (`testing.md` §18.83):
  the command, the kit's `gc:triangle`, and a control that draws the bounding
  box instead - which is the mistake worth guarding against, and which a check
  asking only "did the ink appear" would have passed.

  **Step 3, the window, is built** (15 September, `testing.md` §18.84): the
  design drawn, in its own flat palette, with the cover at 78 and at 44, the
  larger title, the drawn transport and the library. Control C24 watched fail.
  **Left for the next pass**: the mini player's fold bound to a control (the
  resize underneath it is built), the light look behind a View menu, and
  shuffle, repeat and queue, which are drawn and inert.

  **Step 3 needed four things the system did not have**, found by reading
  on 14 September, and proposed to Diego before any is built. **He answered on
  15 September - "music first, yes to all"**: Music's window comes before USB
  step 6b, the large title is a size the UI kit carries rather than an
  application drawing its own pixels, and **Music is the pilot of the flat
  look**, after which he decides whether the other applications follow
  (`ui.md` §16.8b). What he said first: "i love the music app design. can we do
  it for real in kosmos?", and "i might redo a lot of the current apps with
  this style and design aesthetic".
  1. **A scaled blit in `gfx`**, in C: a cover is hundreds of pixels and
     drawn at 78 and 44. `photo.lua` already says one belongs there, and that
     a scaler in Lua would be the per-pixel loop `gfx.md` 19.2 forbids.
     **Built, 15 September** (`testing.md` §18.78): `dst:stretch(...)`,
     nearest neighbour, the step in 16.16 fixed point, only the destination
     clipped - control C18 watched fail. **And a second half the same day**
     (§18.82), found while planning the window: an application draws through
     commands, and no command carried a size, so the primitive was there and
     unreachable. The `image` command now carries `dw`/`dh` and the kit has
     `ui.image{ fit = true }`.
  2. **Covers out of an MP3.** `ui.image` names a picture and the window
     manager decodes it, so a cover that is bytes inside a file has no name.
     **The `/ramfs` copy this line proposed cannot work**, found by reading on
     15 September: a ramfs value is capped at 16384 bytes and `read_into` is
     not served by the ram proto at all, while a cover is hundreds of
     kilobytes. **Instead the picture travels as a region** - a request
     carrying the pages and a name, decoded by `gfx.png`/`gfx.jpeg`, which
     already take an address and a length. That is *control by message, data
     by shared memory* rather than a special case, and it keeps working when
     `/home` is not a disk. **Built, 15 September** (`testing.md` §18.80):
     the compositor's `picture` request and `media.cover`, sharing the one
     picture cache and its four-at-a-time eviction - control C20 watched
     fail.
  3. **A window asking for its own size**, for the mini player. **The window
     manager has served this since 2 September** (`handlers.resize`,
     `89bba71`), and refuses only a window that draws its own pixels, which
     Music is not - so what is missing is the application's half: a
     `window:resize` beside `window:move`. Two things found with it: the
     `resize` event leaves the kit's own `w`/`h` stale, and Music's widgets
     sit at fixed coordinates with no follow mode, so folding needs a layout
     that runs again. **Built, 15 September** (`testing.md` §18.81):
     `window:resize`, the size taken from the reply, and the event path now
     keeping those two fields - control C21 watched fail, after a first
     control that crashed instead of demonstrating it.
  4. **A title larger than the three text roles**, which an ordinary window
     draws at the sizes the desktop's font settings give. **Decided: a text
     command that carries a size**, so every application restyled after Music
     gets large text without drawing its own pixels - which is what a window
     with `direct = true` would have meant, and it would have helped Music
     alone. **Built, 15 September** (`testing.md` §18.79): `gc:text(...,
     role, px)`, resolved against a pool of faces on each side, with the
     role's own size as the answer when the pool is full - control C19
     watched fail, after a first version of the check that did not.
- A markdown viewer, for manuals inside the system.
- **Selection in the terminal**, which is where people most want to copy
  from and is the one window the clipboard cannot reach. It draws its
  scrollback itself through `ui.view` rather than through `ui.editor`, so
  it has no anchor and no cursor - and the honest fix is to lift that
  machinery out of the editor rather than to write it twice.
- **A control request a mouse refuses leaves endpoint 0 halted.**
  GET_DESCRIPTOR for its Report descriptor and SET_PROTOCOL are the two a
  mouse can answer with a STALL, and the controller then holds its default
  endpoint halted: the next request fails and the mouse is not read. Bringing
  it back is a Reset Endpoint and a new dequeue pointer, which QEMU's mouse
  answers every request and cannot be made to need. Noticed writing the
  report-protocol path on 13 September (`usb.md` §5).
- **A USB mouse whose report fails is not brought back.** A stall, or a
  transaction error after three tries, halts its endpoint, and the driver
  stops reading it until it is plugged in again. Bringing it back is a Reset
  Endpoint, a CLEAR_FEATURE to the device and a new dequeue pointer - none of
  which QEMU's mouse can be made to need, so none of which a test here could
  reach. Written down in `usb.md` §5 and left for a machine that needs it.
- **A mouse that runs at SuperSpeed is not read.** Its endpoint's largest
  payload an interval comes from a SuperSpeed Endpoint Companion descriptor,
  which the walk does not read; the driver says it met one. The other half of
  this line - a mouse that stays in the report protocol - was the ThinkPad's
  own, and is read by its Report descriptor since 13 September (`usb.md` §5).
- **A stick's LUN 0 only.** Get Max LUN is not asked, because a stick with one
  unit may stall it and a stall on endpoint 0 is not recovered from.
- **A screenshot shortcut**, Diego's, 14 September, and **made concrete on
  22 September**: "like ctrl+alt+1 full screen screenshots", "and save them
  on the desktop as screenshot-date-time.png". So **Control-Alt-1** saves
  the whole screen as a PNG **in `/home/Desktop`**, where it shows up as an
  icon, named `screenshot-2026-09-22-114503.png` - the date and time it was
  taken, with no spaces so the prompt can name it. (The 14 September
  version said a Super binding and `/home/screenshots`; this replaces it.)
  **Into `/Home/Captures` instead, Diego, 3 October 2026**: "what is the
  shortcut in kosmos to grab a screenshot and save it in captures dir?", and
  "go!" to it being built that way - beside the camera's and the recorder's
  files, Tracker's Captures place. Queued after the late `/Home` stick (B).
  **Done on 3 October** (`testing.md` 18.365), when Diego asked again - "so
  i can send you screenshots without taking photos from my mobile": Print
  Screen, Control Alt 1 and Super Shift 3, a `screenshot` program the key
  starts.
  Most of it is
  here already: the window manager composes every frame into its backbuffer,
  `SUPER_BINDINGS` in `wm.lua` is where a shortcut goes and what the Shortcuts
  window lists, and `sysinfo`'s `epoch` is the board's real-time clock, in
  UTC, for Date & Time's offset to turn into the time on the wall. **What is
  not: nothing in Kosmos writes a PNG** - `png.c` and `inflate.c` read one -
  so it wants a writer in C, which can start with deflate's stored blocks and
  compress later. (The writer exists since: `gfx.encode_png`.) And the saving happens outside the key handler, which must
  never wait on anything: a synchronous call from there once deadlocked the
  desktop.
- **A region's pages freed while a process still has it mapped.** Found by
  reading, 14 September, and not yet shown by a test: `SYS_MEM_MAP` takes no
  reference on a region, and `memobj_unref` frees its pages when its last
  capability goes, so a process that drops the last capability to a region
  it has mapped keeps reading and writing pages the allocator may give to
  somebody else. `sys.release` and every C server here unmap first
  (`SYS_SHARE_UNMAP`), so nothing does it today - but a process that did it
  on purpose would, which is a hole in the capability system rather than a
  convention to keep. The kernel should hold a reference for a mapping, or
  unmap on the last drop. Diego asked for it on the roadmap rather than
  fixed at once.
- **kfs answers a Lua error for a root that is not a directory.** Found by a
  control for USB step 5e, 14 September: `walk` in `user/lib/kfs.lua` names
  the component before the one it has reached, and before the root there is
  none, so a filesystem whose root inode is not a directory answers `attempt
  to concatenate a nil value (field '?')` rather than a sentence. It was
  reached by a disk server reading zeros where it expected its partition -
  which 5e's units no longer allow - and a corrupted root is the other way.
  The check belongs in `tools/test_kfs.lua`, beside its other damaged disks.
- **One speed for every relative device.** A mouse and a TrackPoint want
  different speeds, and both want a curve (`hal/pc/pointer.c`).

---

**Wanted - `dev_range_ok` refuses an address the processor cannot reach.**
Found on 18 September by the backlight driver's control, fooled into taking
a network card for graphics: it built a 64-bit address from the card's next
BAR, the kernel mapped it, and the first read faulted on reserved bits in
the entry - `pte 0x800a0000fe0c801f`, bits above the machine's physical
width. A process should be refused that mapping rather than killed by it:
CPUID 80000008h's physical-address width on x86, `ID_AA64MMFR0_EL1.PARange`
on AArch64. The x86 fault report now prints the reserved-bit flag and the
entries it walked, which is what explained it.

**DONE on 18 September - Space Grotesk**, five weights, at Diego's asking:
"add the new font space grotesk" - in `assets/fonts/` with its licence, and
offered by Appearance like every other face (`testing.md` 18.98).

**DONE on 18 September - the desktop's wallpapers**, 24 photographs from
Unsplash in `FULL=1` images, chosen in Appearance by photographer; the
Lenovo ones from the same folder stay out of the public repository and can
go on a stick's `/home` (`testing.md` 18.100).

**DONE on 19 September - `make shot`'s picture without doubles, and more
of the system in it.** The login set opened Tracker, Monitor and Processes
beside the gallery's own, so two of three were in the picture twice;
`run_gallery.py` empties it first now, as `run_screenshot.py` does. And
Diego: "We need to start showing other apps in the screenshots as well" -
Music, Appearance, a Terminal, the Calculator, the gears and This Machine
join Tracker, the widgets, Processes, Monitor and the cube: eleven, none
twice.

**DONE on 19 September - the gate refuses an x86 part that no suite runs.**
`run_x86.py` gained `power_button` and `gate.py` names its parts by hand, so
the new part ran only when asked for by name - found by reading the suites,
not by anything failing. `gate.py` now holds the parts its suites name to
`run_x86.PARTS` before it starts (`testing.md` 18.102). **Still wanted**: the
display harness's phases held to `DISPLAY_PARTS` the same way - its phase
list lives inside `run_screenshot.py`'s `main`, so it needs a list at the
module's top first.

**Wanted - a window that draws its own pixels is never shrunk behind its
back, and its region is measured.** Found on 19 September while giving the
Super Nintendo a Double Size: `handlers.open` clamps every window to the
screen less its decoration, and for a direct window that is a disagreement -
the kit wrapped its two buffers at the size it asked for, the window manager
wraps them at the clamped size, so the second buffer starts in a different
place on each side. At 1920x1080 a 1024 by 960 window fits and nothing shows;
on a 1280x800 screen Double Size would draw garbage. And nothing checks that
the region is as large as two buffers of the size asked for:
`sys.memory_size` exists, and a window manager that maps a small region and
reads a large one takes the desktop down with it. A direct window's size is
its buffers' size - kept, placed so its tab is on the screen, and refused
when the region cannot hold it.

**Wanted - a stick's layout that cannot be built wrong.** On 19 September
0.10.86 was first built with `make MEGA=1 x86-usb-image`, as `CLAUDE.md`
said, and came out without `/home` in a partition - a layout the ThinkPad
has not booted since 0.10.61 - because `USB_HOME=partition` is a flag and
not the default. Caught by the size (243.3 MB against 234.9) and the missing
`opt/kosmos/home=` before it was handed over. `make usb` has the same trap:
it rebuilds the image with the default before writing. The proven layout
should be the default, and `make usb` should write the image that was
checked rather than a new one.

## Known and unexplained

**The console's shell does not answer after the window manager is killed**
(found 10 October 2026, D3b-2 step 3). Booted with `opt/kosmos/boot=wm`,
`kill wm` from Telnet: the window server gives the screen back and the
console clears it, but a line typed at the serial console afterwards -
`echo`, `wm` - is never answered, and the same on 0.11.118, before the
window server took part. So a desktop that crashes leaves a console that
shows but does not listen. Where the line goes is the question: the shell
waits in `ns.read("/Devices/console")`, and the console server's `edit`
reads the serial line.

**The M700 stopped, whole, while `make m700` ended its applications** (3
October, 0.10.216). The suite had opened its second dozen - the seven GL
demos, Groove, `hello-win`, the IDE, Info, the launcher editor - tiled
them, pictured them by VNC, and ended `glcube` by its number at 181.8 s.
Its process ended; then nothing: the window manager never said it closed
Cube's window, the screen held its last frame (Diego's photograph), and the
machine stopped answering on the network ("Host is down"). The first dozen
had ended cleanly a minute before, and 0.10.214 and 0.10.215 ended all
fifty in three runs. **No panic**, which narrows it: a spinlock waits a
bounded time and then panics naming the lock and its holder, and so does a
TLB shootdown nobody answers, and a panic takes the screen back - so the
kernel did not see itself stop. That leaves a processor that stopped taking
its timer (a thread never leaves its home, so whatever is homed there stops
for good - a window manager and a network stack on it would be both
symptoms), or programs waiting on each other in a ring. **Not reproduced
under QEMU** at the M700's 1720x1440: both dozens opened, tiled and ended
on four processors and on eight, with the VNC picture between, the machine
answering after every kill. **The next step is the machine saying which**:
each processor checking on every tick that the others are still ticking,
and panicking - naming the processor, the thread it last ran and its
process - when one has stopped; a thing to agree with Diego, since it is
the kernel watching itself. Then `make m700` run until it stops again.

**A kernel thread's capability table read as null, in one build's layout**
(24 September, 0.10.155). The gate's x86-64 test image panicked on test 58,
"cap: a table holds more than it has room for", three runs of three: a
page fault writing address 0 at `spin_lock` in `captable_count`, called
with the test thread's `self->caps` - so either `current` named a slot
whose table was never set, or something wrote over the pointer. What moved
it: the thread struct grew when `IPC_WATCH_MAX` went from 3 to 4 for
`/dev/camera` - with 3, that layout passed 177 of 177 - but a rebuild of the
same source, 48 bytes larger in its embedded image, passes 177 of 177 five
runs of five, and so did the same build with a print added to the test. So
the size is the trigger and not an evident cause: something in the kernel
depends on where things land. On a single processor it passed too, which
leans towards a race over a plain overwrite. The failing image was rebuilt
over before it could be kept; the next time it appears, keep the binary
(`cp build/x86_64-test/kosmos.elf` somewhere) - it fails every time, which
is the only thing that makes it findable.

**Three to four audio underruns per 2.3 seconds.** Six structural changes
did not move it: the ring, the priority band, an eight-times buffer, the
interrupt, the C rewrite, and measuring during play rather than after. 194
interrupts per 400 periods says the device services about two periods per
raise, which is QEMU's model rather than this one. The next measurement
wants real hardware.

**One kernel check failed once**, 1 of 127, and has not since. The evidence
was destroyed by a `grep` that kept only the summary line. Recorded as
intermittent rather than fixed, because nothing fixed it.

**The display harness's `/bin` walk counted one program, once.** 14
September, AArch64, in USB step 5e's gate: the shell's `fs.list("/bin")`
gave back a table with one name ending in `.lua`, where `/bin` holds 111,
and `make screenshot` run again on the same tree passed all 110 checks.
Neither obvious account fits. A request to `/bin`'s server that failed would
give no table at all - nothing is mounted below `/bin` for `ns.list` to fall
back on - and so a count of nought; and a first page alone holds 28 names
(`BIN_CHUNK`), not one. The harness keeps only what arrived after the line
it typed, so what the machine said before it is gone. Recorded as
intermittent, with its one line of evidence, and nothing fixed.

**And again on 18 September, on x86**, in the display harness run on the
ThinkPad keys' first step: `bin-scanned 1`, the guest's own count, so a list
of one name came back from `/bin` and the harness read it correctly. Not the
change being checked, which was the keyboard driver naming a key it does not
know - this phase runs long before any such key is pressed. The same tree's
`make test` passed, and the harness run again on the unchanged tree passed both boards, 124 and 125. **Since then a failure
in the display harness writes the guest's whole log to
`build/harness-failure-<board>.txt`**, so the next one arrives with
everything the machine said rather than its last two lines.

**The window manager could not find a file written two seconds earlier,
once.** 18 September, x86-64, in 0.10.77's gate: the registry phase writes
`/ramfs/viarun.lua`, waits two seconds, and types `wm /ramfs/viarun.lua`, and
the guest answered

```
process 27 (viarun) ended, code 0
wm: could not start /ramfs/viarun.lua: no such path
```

and nothing else - neither the probe's answer nor the line `viarun.lua`
prints when its own `run` fails. The same code passed this phase on both
boards an hour before, in shortcut places' check; the gate run again on the unchanged tree passed both boards, 121 and 119, and was pushed. Two things do
not fit together: something named for the file ran and ended cleanly, and the
window manager was then told the path did not exist.

**It is the second lookup in the display harness to fail once and pass on
the same tree**, after the `/bin` walk above. Both are a file server
answering as though something that is there were not, both under a guest
busy enough to be a display harness, and neither left more than a line or
two, because the harness keeps only what arrived after the line it typed.
Two of the same shape is a pattern rather than two accidents, and the next
one should be caught with the guest's whole log rather than its tail.
Recorded as intermittent, with its lines, and nothing fixed.

**A tick charged by every interrupt, fixed without a test that catches it.**
Both trap handlers called `thread_tick` on every hardware interrupt, on the
grounds that the timer was the only source - and both said in a comment that
this would stop being true. It did: a keyboard, a sound controller asking
for a period 172 times a second, a network card. Each charged a tick nobody
had spent, which shortens quanta, inflates the busy and idle counts every
processor meter reads, and sends core zero through a full scan of the thread
table for sleepers whose deadlines have not moved.

`hal_irq_handle` answers whether the tick fired now, and all four call sites
across the two architectures are gated on it.

**What is missing is a check that would have caught it**, and the first
attempt did not: `idle + busy <= hal_ticks()` passed with the bug
deliberately reinstated, because the guest suite's machine raises almost no
device interrupts and there was nothing for the invariant to notice. It was
removed rather than kept - a check that cannot fail is worse than none.

The test wants two things this system does not have yet: a **scheduler tick
count exposed to userland** beside `idle_ticks` and `busy_ticks`, and a
moment when the machine is under **device load**. Both exist separately -
`run_x86.py` already boots `audiolag`, which drives 400 HDA interrupts
through the machine - so the check is one `sysinfo` field away from being
real.

**Three framebuffer checks failed once on x86-64, and the run ended in a
page fault.** September 2026, in a `make prepush` on 0.10.13. Recorded in
full, because the entry above it is a lesson about not doing that:

```
ok 116 - boot: every stage was announced
not ok 117 - fb: the display comes up
not ok 118 - console: a write carries its colour, and UTF-8
not ok 119 - fb: the pitch is not width * 4
ok 120 - fb: page aligned and inside RAM
ok 121 - fb: every row is writable
*** page fault  cr2 0x00000000994fe000  not present, write, kernel
```

**The shape says more than the failures do.** 117 through 119 use the
framebuffer descriptor and failed; 120 and 121 use it and passed; then 122
wrote through a pointer to 0x994fe000, which is 2.5 GB and nothing this
machine maps. A descriptor that is bad for three tests, good for two, and
garbage for the sixth is not a driver that is wrong - it is state that
differs between calls.

**What was ruled out.** The same binary passed five times afterwards: three
plain runs, and two with `hal_fb_init` called three hundred extra times per
run comparing every field against the first answer. It is idempotent, and
it is not the obvious candidate - `ramfb_init` writing its configuration
through `fw_cfg` on every call.

**What is still open** is whether the descriptor or the *screen* is what
moved. Tests 117 to 119 include the console's colour check, which counts
pixels rather than reading a struct, so a display that was scrolled or
half-drawn at that moment would fail exactly those three and leave 120 and
121 - which check alignment and writability - passing. That would make the
page fault the only real fault and the other three its symptom.

Seen once in six runs of the same image; not reproduced since.

**Two scheduler checks fail now and then**, on AArch64, and each failure had
three green runs of the same build beside it: `sched: the policy is pluggable`,
twice, and `sched: the higher priority runs first`, twice - the second time in
0.10.60's first `make prepush` on 13 September 2026. `state.md` has the two
suspicions - the harness's load, and the two threads homed on different cores
so that the lower runs before the higher is awake - and neither is measured.
The next step is many runs with each thread's core printed. **The first of
them is fixed, 1 October** (`testing.md` 18.340): a preemption flag left
standing by a yield, which the earlier record had measured and left; the
second is not shown to share it. **On x86 too,
on 28 September**: `the higher priority runs first` failed once in the
whole gate on the 6s (d) change, which does not reach the kernel, and the
same binary (kept) passed 187 of 187 three times out of three alone - the
harness's load, again, on the other architecture.

---

**A film's sound lost one AAC frame, once** (27 September, `testing.md`
18.233). `x86-film` heard 1024 samples of silence 1.15 s into the test
film where FFmpeg's reference has sound - one frame, the first of the four
channels written and the other three zero - under the whole gate, and not
again alone or in the four suites rerun side by side. A frame decoded to
nothing, or its samples not yet in the ring when the check read them: which
one is the question, and the ring's own counters beside the check's read
would say.

## What to do when you get stuck

Every piece of this has a point where something does not work and you do not know why. It is normal and it is half the learning.

The order that works:

1. Instrument over UART until you find the last line that executed
2. Check memory barriers and cache maintenance
3. Verify the MMIO address against the datasheet, not against what you remember
4. Compare with QEMU if the bug is on hardware, or the other way around
5. Reduce to the smallest thing that reproduces the problem

And if something stretches past what is tolerable, **the way out is to cut
scope, not to abandon**. A desktop without SMP is still a desktop, and it
was one for a year.

**A 3D view of the system, as it is built and as it runs - ASKED on 8
November 2026, to be designed.** Diego: "i want to create a 3d operating
system visualizer that shows the microkernel, services, drivers and else
in a way that can be seen, rotated, expanded, zoomed into, zoome out",
"Perhaps like a planetary thing where the microkernel is at the center
and drivers, apps, services, etc are shown outside the core and then apps
are shown on the outer side of the system", and "i like to see how the os
is built and running in a graphical way". So: Nebula at the centre;
drivers, servers and kits in the rings around it; applications on the
outermost; each a body that can be turned, zoomed and opened to show what
is inside it, and drawn from the running system rather than a fixed
picture - the processes, their threads and what each holds a capability
to. An application, so it is designed first: its feature set, an HTML
mockup, an architecture document and diagram (CLAUDE.md, *How to work
here*), before any code. Its likely parts are what exists: the 3D Kit and
Cafesa3D's scene, Solar's orbits, and `sysinfo`, `/Running` and the LLM
Monitor's numbers for what is alive.

**The dock's icons magnified under the pointer - ASKED on 8 November
2026, to be drawn.** Diego: "IS ANYWAY. we can o the magnification
animation of icons on the bottom bar when moving the mouse over the
icons?", and "a setting in preferences that allow to magnify between off
and large (a slider) icons upon hoverig them". So: when the bar is the
dock at the foot of the screen, the icon under the pointer grows and its
neighbours less with distance, following the pointer as it moves along,
and settles back when it leaves; Preferences' Appearance page gets a
Magnification slider from Off to Large beside the dock's other rows. Kept
to what the dock already draws - the Deskbar's own icons, at the sizes
the icon exports have, so a large icon is drawn at its size rather than
stretched - and held to the frame: the growth is a few icons redrawn per
pass, not the whole bar. Drawn in `docs/dock.html` before it is built.
**Made a priority and built on 17 November 2026, in 0.11.467** (Diego:
"can we make the magnification on the dock bar a priority ? its on the
roadmap but i want to see it working"; built rather than drawn first, the
dock being drawn and agreed already). `dock.magnify` grows the cell under
the pointer and its neighbours along half a cosine, two and a half cells
either way, and keeps the point under the pointer where it was; a *lens*,
a tip window over the dock and the room above it, draws the grown row
while the dock draws its ground, so presses still go to the dock and are
matched against what the lens shows. It grows and settles over a tenth of
a second. Appearance's *The dock's magnification*, 0 to 100% - off to
twice the size - half unless said (`testing.md` 18.867). Still to do:
the pictures past 64 pixels are the 64 export stretched, as no larger one
exists.

**Every open recommendation taken - DECIDED on 17 November 2026.** Diego:
"Yes to all recommendations", twice, the second for the lists still open.
So, as each document recommends: the general review's ten
(`review.md`), 3D on the GPU's (`gpu3d.md` - Vulkan underneath, GL and GL
ES by Zink, Mesa with a Kosmos kernel-mode backend at its seam), the
IDE's nine (`ide.md`), the first Astra review's ten (`astra.md`), Blender's
(`blender.md` - Cafesa3D grows now, Blender is not ported), and LuaJIT not
now (`luajit.md`). Each document carries the line; the work each opens
joins the queue behind what is under way - the dock's magnification, then
Starlight, then Liquid Glass.

**Starlight, a look with an identity of its own - AGREED on 17 November
2026.** Diego, on the Astra review (`docs/astra.md`, *Identity*): "i like
the nicer astra, but it looks like macos exactly the same. no real
personality", "we need to have some identity like beos had or sgi irix
had"; then, of the three directions drawn in `docs/astra.html`, "yes to
starlight but dont replace the current astra one, just add starlight to
the desktop styles in preferences", and of the diamonds, "those should be
rounded buttons", "like today", "the rhombus shaped buttons are just too
geometric". So Starlight is one more of Appearance's looks, not the
default, and the current Astra and the other eleven are unchanged.
Choosing it brings, together: night indigo with an amber accent (and a
light partner later); the front window's title on an amber plate at the
header's left, its right edge cut at 45 degrees, drawn by the window
manager; two opposite corners cut at 45 on what floats - the dock, menus,
banners; nebula glass with a grain and an amber line along its top; a
window unrolling from its plate as it opens; the four-point star as the
Kosmos mark and the dock's running mark. **The three window buttons stay
round, as today**, in Starlight's colours. Steps: S1 the look's colours
and the plate (**built in 0.11.468**, `testing.md` 18.868); S2 the cut corners (a `gfx` shape; **built in 0.11.469** for menus and the dock, `testing.md` 18.869); S3 the glass's grain and its horizon (**built in 0.11.492**, `testing.md` 18.891: the dock, menus and banners nebula glass, the windows not);
S4 the unroll (**opening built in 0.11.471**, `testing.md` 18.871; **the roll back up on closing built in 0.11.497**, 18.896; **the focus sweep in 0.11.498**, 18.897 - **S4 built**); S5 the star (**built in 0.11.470**, `testing.md` 18.870).

**Liquid Glass, a look of its own - ASKED on 17 November 2026; drawn and AGREED the same day** (`docs/liquidglass.html`, `astra.md` *Liquid Glass*; Diego: "Love the Liquid Glass!" - the nine decisions taken as recommended, LG1-LG7 in that order, after Starlight's first steps). **LG1, the two looks and the glass keys, built in 0.11.472** (`testing.md` 18.872). **LG2, the blur and the wallpaper's glass, built in 0.11.473** (`testing.md` 18.873) - which is also wallpaper glass's (G1) first half. **LG3, the lens's table, built in 0.11.474** (`testing.md` 18.874); its rim pass comes with LG4. **LG4 begun in 0.11.475**: the dock frosted (`testing.md` 18.875); the banners in 0.11.476 (18.876); menus in 0.11.477 (18.877); windows' grounds in 0.11.478 (18.878); the rim on windows and menus in 0.11.479 (18.879); sidebars and feet as glass, one `panel` for ten copies, in 0.11.487 (18.886) - **LG4 built**; left as refinements, a rim on the dock and banners - **built in 0.11.490** (18.889), each saying its glass's shape and the scene making a lens for its radius; a stack of banners stays flat - and a glass window's ground while it is stretched in a resize, **built in 0.11.491** (18.890); quick settings when they exist. **LG5 begun in 0.11.480**: the star, the glints, the warm rim on the window in front and the amber-and-indigo split (18.880); the beads in 0.11.481 (18.881); the amber glass plate in 0.11.482 (18.882); the star specular in 0.11.483 (18.883) - every cue drawn; a focus change composes only the parts of the window going back in 0.11.484 (18.884); the gallery's second picture, in Liquid Glass, in 0.11.485 (18.885) - **LG5 built**. **LG6 built in 0.11.488** (18.887): live glass for the dock, its lens, tips, banners and menus, behind Appearance's *Glass shows what is behind*, off by default; and the dock's lens made glass, which it never was. Owed from it: its cost measured on the M700 (`frames`, a film under the dock, on and off, under 1 ms a pass more), and the quarter-size blur if it is over. LG7 next. **The star and the plate left the looks in 0.11.496** (`astra.md`, *A desktop's style, a look's colours*; Diego, 18 November: "the theme is colors and transparency"): Liquid Glass chosen in Astra wears Astra's style, and Starlight's desktop file says its own cut, star and plate. `flat`, `title_bars` and `shadow` followed in 0.11.506 (Diego: "yes move all three to the desktop"; the corner was every look's already) - a desktop file says all six (`testing.md` 18.906). Owed from it: the amber *glass* plate's pixel check, which `x86-glass` made on Astra until the plate left the look - it belongs now on Starlight's desktop wearing a glass look. That check is owed no longer: Starlight's desktop and its plate were removed on 29 November 2026.
Named by Diego: "Let's call it Liquid Glass". Diego: "Can we try another desktop style called glass inspired by this repo
https://github.com/zakisheriff/Liquid-Glass", "It's the current asta but
full glass". One more of Appearance's looks beside Starlight: today's Astra
- its layout, round buttons, dock and strip - with every surface made of
glass, the liquid kind that bends what is behind it at the rim rather than
only blurring it (the repo is MIT, Zaki Sheriff's: a refraction map
through a curved bevel, frosted and clear). Drawn and costed in
`docs/astra.md` and the mockup before it is built: wallpaper glass is
cheap, refraction at a rim's band can be a map made once per size, and a
live blur of other windows behind every surface is the expensive part on
the CPU compositor.

**Xavier in the middle of the top bar, as a drawer - ASKED on 8 November
2026, to be drawn.** Diego: "can we draw a simple icon in the middle of
the top bar that acts like a drawer where xavier anywhere lives?", "i like
the idea of having like that area of the screen to be a launcher of
xavier", and "xavier can open as a drawer and dosplay its xavier anywhere
UI for the user to type in a question and get a response right away". So:
a small mark at the centre of the bar across the top - Astra's Deskbar
when it is at the top, Pewter's menu bar - and a press on it slides
Xavier's box (Super+X's, 0.11.329) down from under it, the field already
focused; the answer is written in it as it comes, and a second press, a
press elsewhere or Escape folds it back up. The same box and conversations
as Super+X - one door to Xavier from anywhere, two ways in. What is open
for the drawing: where it sits when the bar is the dock at the foot (the
dock has no middle to spare), and whether the mark says when an answer
is being written. Drawn in `docs/xavier.html` before it is built.

**Preferences' wheel stops partway down a long page** - found 8 November
2026, by the desktops suite: on Appearance the wheel scrolled seven
notches and no further, while the scrollbar's thumb dragged went to the
end; the page's last row, Desktop, could not be reached with the wheel.
Most likely a control that takes the wheel for itself - the wallpapers'
gallery - coming under the pointer as the page moves. To fix: a control
that cannot scroll gives the wheel back to the page.


**The most used applications on the desktop - ASKED and BUILT 1 December 2026** (Diego: "can we add to the desltop the most used apps so they are available right away", naming Terminal, the browser, the Trash and System Monitor). Tracker puts a launcher for Terminal, JetSki and System Monitor on the desktop beside Drive, the Kosmos Book and the Trash, each put back when missing as Drive is, and JetSki's only where it is installed (0.12.184).

**The desktop stalls with twenty windows started at once - FOUND 1 December 2026, to investigate next** (`testing.md` 18.1089). `make shot` has failed since 0.12.38; Diego chose to release 0.12.185 first and investigate after. First what each blocked thread waits on, then whether the display band every program is promoted to is the cause.
