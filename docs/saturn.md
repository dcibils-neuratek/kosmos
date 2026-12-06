<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# A Sega Saturn on Kosmos, by way of Genexia

Diego, 6 December 2026: "how far are we from a sega saturn emulator for
kosmos based on the genexia game recomp and emulator platform". This page
answers that question. It was written from Genexia at commit `60ab7ce` ("Get
Tekken 6 past the VS loading screen", 5 November 2026) and from the Kosmos
tree at 0.12.287. Nothing in it has been built, and no decision is recorded
here.

## In short

We are a long way off, and most of the distance is on Genexia's side. **There
is no Saturn in Genexia.** It has no SH-2, no VDP1, no VDP2, no SCU, no SCSP
and no CD block, and neither `~/GenesisKosmos` nor the GitHub repository has
any of them started. Genexia itself has not been ported to Kosmos either. That
port is on the roadmap (*Games: Genexia on Kosmos*), queued after the
browser, and Release 1 comes ahead of both.

That makes two pieces of work, and they do not depend on each other:

1. **Genexia on Kosmos.** This is the smaller piece: roughly three to five
   sessions to have Genesis and SNES games playing as installed
   applications. Kosmos already has nearly everything the port needs.
2. **A Saturn backend in Genexia.** This is the large piece. It is a whole
   console, harder than anything Genexia has done so far apart from the N64,
   and built on the Mac like every other backend. Realistically that is
   fifteen to twenty-five sessions before commercial games play well, and
   much longer before a recompiled Saturn game exists.

Once both are done, joining them costs very little, because a backend is
plain C behind a five-field interface. Speed is the open question. The M700's
i7-6700 just meets the CPU that Mednafen, the most accurate Saturn emulator,
recommends as its minimum. So a Saturn on the M700 is plausible, with no room
to spare, and the only number that settles it is one measured on that
machine.

## What Genexia is

Genexia turns console games into native programs. A tool translates a game's
machine code into C ahead of time, one function per block, clang compiles the
result, and it runs against the console's hardware rewritten in C. An
interpreter that comes from the same instruction descriptions runs any game
that has not been recompiled, and also runs any code the recompiler never
reached.

- **Consoles today:** Genesis / Mega Drive (68000, Z80, YM2612, PSG, VDP),
  SNES (65C816, PPU with Mode 7, SPC700 and S-DSP, DSP-1), Nintendo 64
  (R4300i, the RSP running real microcode, a software RDP), PlayStation
  (R3000A, GPU, GTE, SPU, MDEC, CD drive from a cue sheet, booted by the
  BIOS) and PSP. Recompiled games: Street Fighter II' SCE and UMK3 on the
  Genesis, Super Mario Kart and Donkey Kong Country on the SNES, Super
  Mario 64 on the N64. The PlayStation runs on its interpreter. PSP has a
  recompiler of its own (`tools/recompile_psp.py`).
- **Layout:** `src/core/` is the shared front end (window, filters, menu,
  input, audio, pacing, run-ahead, save states). `src/chips/` holds chips
  that know nothing about any console and are wired up through callbacks.
  `src/backends/<console>/` holds what belongs to one console only.
  `tools/` holds the recompilers, which are Python. `recomps/<console>/<game>/`
  holds generated C, and that is never committed.
- **The interface a console implements** (`src/core/backend.h`): a name, a
  sample rate, a gain, `reset` and `run_frame`. A backend draws into
  `vdp_framebuffer` and tags every piece of state `EMU_STATE`.
- **Language and dependencies:** C11 compiled by clang, about 48,000 lines
  in `src/`, of which 21,000 are the generated 68000 interpreter. There is no
  C++. **SDL2 appears only in `src/core/main.c`** (1,794 lines): the window,
  textures, keys, game controllers, audio, vsync pacing and the CRT passes.
  Apart from that it uses only libc and `math.h`. **Threads:** the N64's
  high-resolution RDP runs six workers on `pthread_create`, and that is the
  only thread anywhere. **GPU:** OpenGL in the N64's `f3d.c` path and in the
  PSP backend, and Metal in the PSP backend. Genesis, SNES and PlayStation
  draw entirely in software.
- **Two things that assume macOS:** save states find their memory through
  Mach-O's `getsectiondata` on a `__DATA,__emustate` section, and packaged
  games load their recompiled code through `dlopen` and `dlsym`.
- **Other host layers already exist:** `src/platforms/os9/` (Mac OS 9 on
  PowerPC, using the Toolbox and the Sound Manager) and `src/platforms/psp/`
  (a packaged SNES game on a real PSP). Each one is a front end replacing
  `main.c` around the same chips and backends. A Kosmos port would be the
  third of these.

**Of what a Saturn needs, Genexia has exactly one chip:** the 68000, in
`src/chips/m68k_*`. The Saturn uses it as its sound processor, and it is
already tested on the Genesis. Its disc handling is the PlayStation's cue
sheet reader, which a Saturn CD block would be modelled on.

## What Kosmos already has for it

Kosmos has almost everything the Genexia port needs, and the SNES is the
precedent. `user/installed/SNES/snes_kosmos.c` stands where LakeSnes's SDL
front end used to be: a ROM passed in as an address, a frame drawn into a
surface, sound into the audio ring (`audioring.h`), buttons, and the log. Lua
owns the loop. A Genexia front end would be that same file with Genexia's
names in it.

| Genexia needs | Kosmos has |
|---|---|
| A window it draws its own pixels into | A surface per window. `snes_blit.c` already scales a 512 by 480 ARGB8888 picture into one |
| Sound out at the console's rate | The audio ring and the AUDIO band (`kosmos: needs audio`), as the SNES, Doom and Quake use it. The Playback Kit as well |
| Keys | The window manager's keys, with presses and releases |
| Game controllers | `padring.h`, `kw_pad` and the 3D Kit's `w:pad(n)`. The xHCI driver reads X-input pads, the 8BitDo SN30 Pro among them (`flight.md` F7, built in 0.12.49). The Lua protocol's pads for the SNES, Doom and Quake were never done, and Genexia would be the place to finish them |
| A clock for frame pacing | The counter (`sys.ticks()`, `counter_hz`) |
| Files: ROMs, disc images, BIOS, saves | `runtime/posix/` (W3: `open`, `read`, `mmap`, `dirent`), so `fopen` on a cue sheet works. ROMs go in `/Home/roms/<console>` as the SNES's do |
| Threads (the N64's RDP workers, and a Saturn's video thread later) | `pthread.c` (W3a), with threads spread across cores and the GAME band |
| zlib (the PlayStation backend includes it) | zlib 1.4, from W5a |
| One image per game | Installed applications (`docs/elf.md` step 5), `make apps`, `/Home/Apps/<Game>` |
| C++ (only if Mednafen were used, below) | `runtime/cxx/`: JetSki and WebKit are C++ |
| OpenGL (only the N64's and the PSP's GPU paths) | **Not yet.** Vulkan through `anv` runs on the M700 (G7). GL by Zink is G4, and all 3D work is parked until after Release 1 |

Nebula has no problem with a recompiled game: it is compiled before it runs,
so it is an ordinary image, and no written memory ever becomes code. An
interpreter has no problem either. A dynamic recompiler (a dynarec, which
YabaSanshiro's SH-2 core is) would need JavaScriptCore's two mappings
(`MEM_MAP_RX`, `docs/jit.md`). Those exist, but nobody outside JSC has used
them yet.

## What is missing, sized

**On the Kosmos side: the Genexia port.** Each of these is small, and none of
them touches the kernel.

| Missing | Size |
|---|---|
| `src/platforms/kosmos/`: a front end in place of `main.c` (surface, ring, keys, pads, counter, the game selector as a Lua window) | about a session. `main.c` mixes the scanline scheduler with SDL, so it has to be split first, in Genexia, on the Mac |
| Save states on ELF: `__start_emustate` / `__stop_emustate` in place of `getsectiondata` | an hour |
| Recompiled games linked into each game's image, in place of `dlopen` (Kosmos links nothing dynamically) | an hour. It already matches how Kosmos ships games |
| The Lua protocol's pads, so a 6-button pad maps onto the Genesis and the Saturn | part of a session |
| The design: feature set, mockup, architecture, diagram (CLAUDE.md, *An app is designed before it is written*) | a session |
| One SNES: Genexia's SNES replaces LakeSnes (roadmap; a second copy is a defect) | part of a session, plus the suite moved over |
| A suite: a ROM-free check, such as Genexia's own `make tests` (VDP, PPU, APU, sound, R4300, RSP, RDP) built for the guest, and one run of a homebrew ROM held to a picture | a session |

**On Genexia's side: the Saturn itself.** The Saturn is famous as one of
the hardest consoles to emulate. Here is each part, with a rough size
measured against what Genexia already contains:

| Part | What it is | Size |
|---|---|---|
| Two SH-2s (Hitachi SH7604, 28.6 MHz) | a master and a slave sharing one bus, each with a 4 KB cache, delay slots, a divider, DMA, a free-running timer. Many games need the two of them run in tight lockstep | an interpreter of about 2,000 lines, with tests. The largest single piece. The cache is where accuracy costs most |
| The 68000 (11.3 MHz) | the sound CPU | **already there**, in `src/chips/m68k_*` |
| SCSP | the sound chip: 32 slots of PCM and FM, with a DSP for effects | about the size of `apu.c` plus `ym2612.c` together, about 1,500 lines |
| SCU and its DSP | the system controller: interrupts, three DMA channels, and a small DSP that 3D games use for geometry | about 1,000 lines |
| VDP1 | sprites and polygons as distorted quads, Gouraud shading, mesh and half-transparency, drawn into two frame buffers | about 1,500 lines. Distorted quads are unlike anything Genexia draws now |
| VDP2 | up to five background planes, two rotating planes, priorities, colour calculation, line and window effects | about 2,000 lines, the largest video chip Genexia would have |
| CD block | an SH-1 with firmware of its own. Emulators run it at a high level, as commands | about 800 lines, plus cue and bin images (the PlayStation's reader is the model) |
| SMPC, BIOS boot, the cartridge port (1 MB and 4 MB RAM carts, which some games require) | | about 500 lines |
| A recompiler for SH-2 code | the game's code arrives from the disc into RAM, and the two CPUs share it. Genexia's N64 overlay check (each block compared with memory before use) is the model | a project of its own, after everything above runs interpreted |

That comes to something like 9,000 to 10,000 lines of new C before the first
game boots. **The BIOS and the discs are the person's own.** The BIOS image
(`sega_101.bin` for Japan, `mpr-17933.bin` for North America and Europe, the
names Mednafen uses) and the cue and bin files go in `/Home/roms/saturn`.
They are never committed and never published, as with the SNES's ROMs.

**Reference code to work from.** Mednafen's Saturn core (`src/ss/`, C++,
GPL) is the most accurate description of the hardware that exists, and the
licence is no obstacle (CLAUDE.md). Yabause, Kronos and YabaSanshiro are
GPL as well. Kronos draws VDP1 and VDP2 with OpenGL 4.3 compute shaders,
which Kosmos does not have and will not have before G4, so it is a reference
and nothing more. The Saturn's own documents (Sega's hardware manuals and the
SH7604 manual) are the datasheets the code is checked against.

## The Saturn on the M700 (speed)

- **What accurate emulation costs.** Mednafen says its Saturn emulation is
  "extremely CPU intensive". Its documented minimum is a quad-core Intel
  Haswell with a base clock of at least 3.3 GHz and turbo of at least
  3.7 GHz. It runs VDP2 drawing on a thread of its own, and it does not
  enable full cache emulation for every game, because of what that costs.
- **The M700.** Its processor is an i7-6700: four Skylake cores and eight
  threads, 3.4 GHz base and 4.0 GHz turbo. That is one generation newer than
  Mednafen's minimum and just above it. An M700 built with the i5-6500T
  (2.5 GHz base) would fall short.
- **What Genexia would cost.** Genexia's interpreters are simpler than
  Mednafen's and less exact about timing, which might buy some headroom. A
  Saturn emulator lives or dies on how it interleaves the two SH-2s, though,
  and Genexia has never had to keep two main CPUs in step. Genexia's speeds
  on the Mac (Super Mario 64 at about 3.7 times full speed, recompiled) are
  measured on Apple M-series cores, which are much faster per clock than a
  2015 Skylake core, so they do not carry over.
- **What Kosmos adds.** The frame goes into a surface and the compositor
  sends it to the screen, as the SNES's does. The SNES costs nothing that
  matters, so neither would the Saturn. The emulator would run in the GAME
  band and its sound thread in the AUDIO band. Its VDP thread lands on
  another core by default. Kosmos takes nothing from the emulator's CPU time
  that Linux would not.
- **QEMU says nothing about this.** Under TCG the SNES reaches about 22
  frames a second, so a Saturn there would be a slideshow. Only the M700
  can measure it, from the first frame the BIOS draws.

**So:** full speed on the M700 is plausible for an interpreted Saturn, with
little margin, and a recompiled game would have room to spare. The newer mini
PC in the roadmap (an M720q or M920q, Coffee Lake, six cores) would add
margin.

## Steps if Diego wants it

The Genexia port leads, because it gives Kosmos four consoles on its own and
gives the Saturn somewhere to run. Each step leaves a test, as everything
here does.

1. **S0 - the design.** A feature set, a mockup (the game selector, the
   options sheet, a game in its window), an architecture page and a diagram
   for Genexia on Kosmos as an application. The Saturn is listed as a
   console to come.
2. **S1 - Genexia gets a platform layer** (in Genexia, on the Mac). Split
   `main.c` into the scheduler and pacing, which every front end shares, and
   the SDL front end. Make save states independent of the section format,
   and make static game linking an option. Genexia's own tests and its Mac
   build must still pass.
3. **S2 - Genexia on Kosmos, Genesis first.** `platforms/kosmos/`, an
   installed image, a ROM from `/Home/roms/genesis`, sound in the band, the
   pad. Test: a homebrew Genesis ROM held to a picture in an x86 suite, and
   Street Fighter II played on the M700.
4. **S3 - SNES, and LakeSnes retired.** Then the PlayStation, with its BIOS
   and a disc from a cue sheet. The N64 and PSP wait for GL (G4) or use their
   software paths.
5. **S4 - the Saturn backend in Genexia, on the Mac,** one chip at a time,
   each with a host test like `test_ppu.c`: the SH-2 interpreter, held to
   instruction vectors; SMPC, SCU and memory, then the BIOS reaching its
   logo; VDP2; VDP1; the CD block and a game's first screen; the SCSP on the
   68000 Genexia already has; the cartridges. This is the fifteen to
   twenty-five sessions.
6. **S5 - the Saturn on Kosmos.** The backend joins the Kosmos front end
   with almost no new code. **Measure on the M700**: frames a second in three
   or four games, a 2D game (a fighting game) and a 3D one among them.
7. **S6 - if S5 falls short, or for its own sake: a recompiled Saturn
   game,** the SH-2 recompiler with the N64's overlay check and the
   interpreter as the fallback. A video thread before that, if the profile
   points at VDP1 and VDP2.

**A shortcut, for comparison:** port Mednafen's Saturn core straight to
Kosmos as an installed application, as LakeSnes was ported. It is C++
behind its own small driver interface, so it could be booting the BIOS in
three to five sessions, and it would answer the M700 question early. The cost
is a second emulator framework next to Genexia, with a second 68000 and a
second front end. That is the duplicate the *kits supply* premise calls a
defect, and the roadmap's "one SNES" rule already said no to it for the SNES.

## Questions for Diego

1. **When?** The roadmap puts Genexia after the browser is fast. Release 1
   (`docs/release1.md`) comes first, and S1 to S5 are not part of it. Does
   the Saturn wait behind all of that?
2. **Which route?** A Saturn backend written in Genexia (S4, the long way,
   one platform), or Mednafen ported first, to learn whether the M700 can do
   it, and replaced later?
3. **Genexia's port first?** Genesis and SNES on Kosmos before any Saturn
   work, as the roadmap orders it, or the Saturn backend started in Genexia
   now, on the Mac, while Kosmos works on Release 1?
4. **Which games?** The first two or three Saturn games you want, so S4 has
   a target, and so S6 has one if recompiling is ever needed.
5. **Disc images:** cue and bin only, as the PlayStation backend reads, or
   CHD as well? CHD needs a decompressor, which would be a kit.
6. **Which machine is the bar?** The M700 (i7-6700, just at Mednafen's
   minimum) or the newer mini PC in the roadmap.
