# Kosmos applications: review and proposal

<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->

Read on 1 December 2026, at 0.12.175, from the tree only. Nothing was built or run, so "works" below means "the code and its suite say so". Where I could not tell, I say what I saw.

## Summary

Kosmos has **72 applications**: 64 served from the image (`user/bin/apps/`, the GPU Fractal a folder) and 8 installed on the disk (`user/installed/`: Doom, Flight, JetSki, Music, Quake, Quake III, Super Nintendo, Video). JSC lives in `user/installed/` too, but it is a console program with no `kosmos: application` line, so it is left out of the count.

Nine of the 64 are parts of Astra or windows other programs open (the Deskbar, which binfs leaves out by name, and eight marked `section none`: Desktop, Launcher, Notifications, Loading, Did Not Start, Shut Down, Get Info, Connect to Server). They never appear in the menu, and that is correct.

The rest sit in five sections: **Applications, System, Development, Demos, Preferences** (`user/lib/deskbarmenu.lua:339`, `SECTION_ORDER`). Demos has a submenu, **GL Demos**.

What the review found:

- **The demos are the oldest part of the menu.** 13 of the 14 demo entries draw in software: the eight GL demos on TinyGL, a software OpenGL 1.1; Cube on `g3d.lua`; Plasma, Solar System, Paint and Falling Blocks on the surface primitives or the Game Kit's software rasteriser. Only GPU Fractal touches a GPU, and it does so through hand-assembled Intel EU kernels (the Compute Kit), so under QEMU it falls back to the processor. **No app in the Demos section uses Vulkan.** The Vulkan users are Flight and Quake III (both installed, both filed under Applications) and Xavier's engine.
- **The GL demos are already in the IDE.** `tools/examples.py` builds all eight into `/Kosmos/Examples` as C projects. The eight menu entries are 16-line wrappers (`user/lib/gldemo.lua`), untouched since 3 October. TinyGL is due to go when G4 lands (`docs/gpu3d.md` decision 5, agreed 17 November): GL then comes from Mesa's Zink over Vulkan, and the same demos run on it unchanged.
- **Several Demos and Development entries are test fixtures or old explanations.** Plasma's and Blocks' comments argue against a drawing-command path that Astra D2e retired in 0.11.112 (9 October). Stuck, Adopt and Window Latency exist so the display harness has something to drive. Hello Window duplicates the IDE's HelloWindow template.
- **The categories mix kinds.** Applications holds 26 entries: an office suite, the browser, mail, games, an emulator, a flight simulator, a 3D tool, a music sequencer and a replicant demo called Clock. Games carry `kosmos: kind game` but have no section of their own. Sound Mixer, Scheduler and Launcher Editor sit in Preferences, though none of them is a setting.
- **A few small things look broken.** Launcher Editor in the menu opens nothing. Flight is missing from game mode. Two applications claim `.md`. Shortcuts has no section. Details are at the end.

Counts, one per app (72): **REMOVE 12, MERGE 6, IMPROVE 15, KEEP 39**. The table at the end of the actions section has the breakdown.

"REMOVE" below means **remove from the menu**. For several of these the file has to stay, because a suite drives it (Plasma and Cube in `tools/run_screenshot.py:3495-3652`, Window Latency and Hello Window in display-1 and display-4). Those become `section none`, which binfs already leaves out of the menu (`user/servers/binfs.c:440`).

---

## How sections work today

- Each application's opening comment says `-- kosmos: section <name>`. A missing line means `applications` (`binfs.c:430`), and `demos/GL Demos` makes a submenu.
- binfs serves the shipped menu as `/Kosmos/Deskbar`, one folder per section (`binfs.c:371`). A person's own layer is `/Home/Deskbar`. `deskbarmenu.lua` merges the two with installed and offered packages, and orders the result by `SECTION_ORDER` ("i want my order", Diego, 3 October). The Deskbar's menu and the launcher pad both read it through `kosmosmenu.lua`, so they cannot drift apart.
- Other places name the sections too, and would need to change with them: `tools/book_gallery.py:27` (the Book already uses its own scheme: Everyday work; Pictures, sound and film; Games; The system; Preferences; Development; Demos), `tools/test_launchgrid.lua:103-112`, `tools/test_deskbarmenu.lua`, and `tools/run_screenshot.py:8501-8554`, which checks the Demos rows by name.

**Current sections and their apps:**

| Section | Apps |
|---|---|
| Applications (26) | Tracker, Terminal, Text Editor, Kosmos Write, PDF Viewer, Reader, Photo Viewer, Mail, Maps, Xavier, Automations, Calculator, Clock, Camera, Groove, Cafesa3D, Linux, Shortcuts (by default) + installed: JetSki, Music, Video Player, Doom, Quake, Quake III, Super Nintendo, Flight |
| System (11) | About Kosmos, About This Machine, System Monitor, Log Viewer, Drives, Packages, Passwords, Servers, Sandboxes, LLM Monitor, The Kosmos Book |
| Development (7) | Kosmos IDE, Widget Gallery, Hello Window, System Benchmark, Window Latency, Stuck Window, Adopt Test |
| Demos (6 + 8) | 3D Cube, Plasma, Solar System, GPU Fractal, Paint, Falling Blocks; **GL Demos**: GL Gears, GL Teapot, GL Spin, GL Bounce, GL Cube, GL Morph 3D, GL Mech, GL Textures |
| Preferences (5) | Preferences, Network, Sound Mixer, Scheduler, Launcher Editor |
| none (9) | Deskbar, Desktop, Launcher (pad), Notifications, Loading, Did Not Start, Shut Down, Get Info, Connect to Server |

## The 3D paths, as they stand

| Path | Where | What it is | Who uses it |
|---|---|---|---|
| **TinyGL** (software GL 1.1) | `user/kits/gl/` (`gl_kosmos.c`, `gl_demos.c`), `runtime/upstream/tinygl/` | Fixed pipeline, rasterised on the CPU, copied into a surface | The 8 GL demos (`user/lib/gldemo.lua`), the IDE's GL examples. To be retired at G4 (`gpu3d.md` 486, 757) |
| **g3d.lua** | `user/lib/g3d.lua` | Matrices in Lua, `surface:triangle` in C | 3D Cube, and the IDE's "Cube in Lua" |
| **Game Kit software** | `user/kits/game/gamesoft.c`, `user/lib/solar/soft.lua` | 2D/sphere rasteriser on a surface | Solar System |
| **3D Kit, CPU** | `user/kits/3d/k3d_raster.c`, `k3d_trace.c` | Solid/Wireframe rasteriser and the path tracer | Cafesa3D's viewport and its CPU render |
| **Compute Kit (Intel EUs)** | `user/kits/compute/`, `user/lib/eukernels.lua`, `k3dgpu.lua`, `kc.lua` | Kernels assembled for the Intel GPU's execution units; Intel only | GPU Fractal; Cafesa3D's GPU render (`cafesa3d.lua:252`) |
| **Vulkan Kit** (current) | `user/kits/vulkan/kvk.c` on Mesa (lavapipe in QEMU, anv on the M700), `VK_KOSMOS_surface` | Instance, device, pipelines, swapchain, compute | 3D Kit on Vulkan (`k3d_vk.c`, served as `k3dvk.elf`/`k3dvk-anv.elf`) for **Flight**; `q3_vk.c` for **Quake III**; the LLM Kit for **Xavier** (0.12.72) |
| EGL Kit | `user/kits/egl/egl_kosmos.c` | Answers "no display" to everything until G4 | WebKit (JetSki) |

So the current 3D path is the Vulkan Kit, and the 3D Kit on Vulkan is its door for Lua (`kvk.h`: "Lua's doors are GL, the 3D Kit and the Game Kit"). Apart from Flight, every 3D app on the desktop still draws on the CPU.

---

## Every application

Columns: **Tests** means a suite in `tools/suite_subjects.py` or `tools/gate.py` drives the app. **Last** is the last commit that was not the 19 November cleanup.

### Applications section

| App | File | What it does | Stands on | Last | Tests | Overlap | Verdict |
|---|---|---|---|---|---|---|---|
| Tracker | `apps/tracker.lua` | File manager, desktop icons, places, network shares | files, places, sidebar, preview, netshares, mdns | 29 Nov | many (x86-tracker, -folders, -quicklook...) | Desktop is Tracker in backdrop mode | KEEP |
| Terminal | `apps/terminal.lua` | Shell in a window, VT, SSH since S7 | console, vt, shell | 1 Dec | x86-shell, -vt, -ssh, ... | - | KEEP |
| Text Editor | `apps/texteditor.lua` | Plain text and Markdown, styled as typed | docview, mdstyle, textsize | 14 Oct | x86-editor, -controls | Reader also opens `.md` | KEEP (gains Reader) |
| Kosmos Write | `apps/writer.lua` | Word processor, .write/.docx/PDF | pagedesk, pagedraw, richtext, pdf, docxwrite, zip | 21 Nov | x86-writeapp | - | IMPROVE: W4-W7 controls drawn greyed (`writer.lua:37`) |
| PDF Viewer | `apps/pdfview.lua` | PDFs as a column of pages, zoom, sidebar | PDF Kit, pixelkit | 14 Oct | x86-pdfview, -writeapp | - | KEEP |
| Reader | `apps/reader.lua` | Markdown viewer with a built-in sample page | markdown | 6 Oct | none | Text Editor opens and styles `.md`; the Book opens in JetSki | MERGE into Text Editor (a read view). Its sample page says "The font has one size" (`reader.lua:183`), which TrueType made untrue |
| Photo Viewer | `apps/photo.lua` | One picture, fitted; PNG/JPEG/GIF/WebP | ui.image (compositor decodes) | 30 Nov | x86-quicklook | Tracker's preview | KEEP |
| Mail | `apps/mail.lua` | IMAP/POP/SMTP mail, HTML messages | mail kit, markup (NetSurf stack), webpictures | 17 Nov | x86-mail 1-7 | - | IMPROVE: finish `docs/mailweb.md` (HTML on the shared WebKit image; W1, W2 and half of W4 built) |
| Maps | `apps/maps.lua` | Slippy map from the tiles server | Map Kit, tiles, mapstyle | 21 Nov | x86-maps | Flight's minimap uses the same kit | KEEP |
| Xavier | `apps/assistant.lua` | LLM assistant, conversations, Vulkan engine | LLM Kit (Vulkan since 0.12.72), conversations | 22 Nov | x86-xavier, -modelspage | LLM Monitor shows its engine | KEEP; icon is App_Generic |
| Automations | `apps/automations.lua` | Triggers and steps, every app scriptable | automate, automations | 14 Oct | x86-automations | - | IMPROVE: A5 (consent) and A6 (scripts) to be |
| Calculator | `apps/calc.lua` | Calculator | ui | 14 Oct | many (used as a test window) | - | KEEP |
| Clock | `apps/clock.lua` | A replicant demo: "a replicant lives here", published to /Temporary for Adopt | ui.replicant, clock-replicant.lua | 3 Oct | display-4, ide, dock | The Deskbar has the clock | MERGE with Adopt into one Development example. As a menu item under Applications it reads as a clock app, which it is not. Its comment says the machine has no pointer (`clock.lua:13-14`) |
| Camera | `apps/camera.lua` | USB camera live picture, recording | camera, pixelkit | 9 Oct | x86-record, display-4 | - | KEEP |
| Groove | `apps/groove.lua` | Diego's PulseMusic: 8-track sequencer, synth, WAV out | Synth Kit, midi, audio | 9 Oct | x86-midi, arm-synth | - | KEEP |
| Cafesa3D | `apps/cafesa3d.lua` | Blender-like modeller and ray tracer | 3D Kit (CPU raster for the view), k3dgpu (Intel EU tracer), Game Kit, scenefile | 17 Nov | x86-cafesa3d-1/2, -script | - | IMPROVE: the viewport is `k3d_raster.c` on the CPU (`cafesa3d.lua:102`, `1386`). Moving Solid/Wireframe onto the 3D Kit's Vulkan renderer (`k3d_vk.c`, which Flight proves) and the GPU tracer onto Vulkan compute would make it run on any GPU Mesa drives. The header still says "Step one of six ... ray tracer step three" and "Rendered, Render and Add wait for their steps" (`cafesa3d.lua:14-17`, `815`), but the push screenshot opens it `--rendered` |
| Linux | `apps/linux.lua` | Alpine in a sandbox, its screen in a window | sandboxes, pixelkit | 15 Oct | arm-sandbox-linuxwin | Sandboxes manages the same sandbox; JetSki covers the browser it was for | MERGE into Sandboxes: a sandbox's "Screen" opens this window. Today `sandboxes.lua` never opens it |
| Shortcuts | `apps/shortcuts.lua` | Every system-wide key, searchable, printable | keys, pageset, pdf | 12 Oct | x86-shortcuts | Preferences > Keyboard opens it (`settings.lua:454`) | IMPROVE: has no `section` line, so binfs files it under Applications. Move to Preferences |
| JetSki | `installed/JetSki/` | The WebKit browser | WebKit image, browserprefs, history | 30 Nov | x86-jetski, -memory, -session, -settings | Book opens in it | KEEP |
| Music | `installed/Music/music.lua` | The new music player (P5) in media.elf | Media Kit, Playback Kit, library, playqueue | 24 Nov | x86-player | Old Music retired in 0.12.99 | KEEP |
| Video Player | `installed/Video/video.lua` | Films through the Media Kit | Media Kit, playback | 23 Nov | x86-film, -film-load | `play` program (`programs/play.lua`) is the same window without chrome, kept as "the media kit's measure" | KEEP |
| Doom | `installed/Doom/` | Doom, shareware | own C, regions, audio; software | 21 Nov | x86-launch, -loader, -nogame | - | KEEP; icon App_Generic |
| Quake | `installed/Quake/` | Quake 1, software | own C, audio | 21 Nov | x86-loader, -nogame | QuakeSpasm (GL) planned at G8 | KEEP |
| Quake III Arena | `installed/Quake3/` | Quake3e on Vulkan | Vulkan Kit (`q3_vk.c`), lavapipe/anv | 22 Nov | x86-quake3 | - | KEEP; a showcase of the current GPU path |
| Super Nintendo | `installed/SNES/` | LakeSnes emulator | own C, panel, audio | 21 Nov | x86-loader | - | KEEP |
| Flight | `installed/Flight/` | Flight simulator over a real city | 3D Kit on Vulkan (`k3dvk.elf`, `-anv.elf`), Map Kit, tiles, synth | 23 Nov | x86-flight, -island, -747, -land, -flightpath | - | IMPROVE: no `kosmos: kind game` (`flight.lua:5-11`), so game mode (`user/lib/wm/gamemode.lua:103`) leaves it out; Doom, Quake and Quake III have that line. Icon App_Generic |

### System section

| App | File | What it does | Stands on | Last | Tests | Overlap | Verdict |
|---|---|---|---|---|---|---|---|
| About Kosmos | `apps/about.lua` | BeOS-style about box and licences | hardware, licences | 8 Oct | x86-servers, -glass, -storage | About This Machine | KEEP |
| About This Machine | `apps/machine.lua` | Every device as a card | devices, hardware | 18 Oct | x86-machine, -storage | - | KEEP |
| System Monitor | `apps/sysmon.lua` | Overview + CPU, Processes, Memory, Heat, GPU, Disks, Network pages | sysmon/* | 27 Nov | x86-sysmon, -sysmon-io | Took in Network/Disk/GPU Monitor and Processes (S9) | KEEP |
| LLM Monitor | `apps/llmmon.lua` | What the LLM server does, tokens/s, who asked | llm, meters | 23 Nov | x86-llmmon | Same shape as the four monitors S9 folded in | MERGE into System Monitor as an "LLM" page (Diego's call; `xavier.md` designed it as a window of its own) |
| Log Viewer | `apps/logview.lua` | The system log | textsize | 4 Oct | display-2 | Did Not Start opens it | KEEP |
| Drives | `apps/drives.lua` | Every drive, partitions, contents | drivelist | 9 Oct | display-4 | - | IMPROVE: Format and New partition are drawn greyed (`drives.lua:12`, `283`). `docs/drivewrite.md` (Eject, FAT/exFAT write) is designed and not built |
| Packages | `apps/packages.lua` | Install/update/remove with dependencies | packages, http | 12 Oct | x86-packages | - | IMPROVE: P4 (powers asked for) to be; one commit since it was written |
| Passwords | `apps/passwords.lua` | The keyring | keyring | 28 Nov | x86-passwords | - | KEEP; icon App_Generic |
| Servers | `apps/servers.lua` | Web, Telnet, SSH, VNC, SMB sharing | netprogram, panel | 1 Dec | x86-servers, -smbd | Replaced the Web Server window | IMPROVE: `docs/servers-rework.html` is in progress (uncommitted) |
| Sandboxes | `apps/sandboxes.lua` | Small operating systems, Linux first | sandboxes | 18 Nov | arm-sandboxwin | Linux window | KEEP (gains Linux) |
| The Kosmos Book | `apps/book.lua` | Opens the book in JetSki | wm, JetSki | 29 Nov | none | - | KEEP. It opens nothing without JetSki on the disk, and says so |

### Development section

| App | File | What it does | Stands on | Last | Tests | Overlap | Verdict |
|---|---|---|---|---|---|---|---|
| Kosmos IDE | `apps/ide.lua` | Lua and C editor, TinyCC builds, templates, examples | tccbuild, lint, cdoc, console | 17 Nov | x86-editor, -ide, -tcc | - | KEEP |
| Widget Gallery | `apps/gallery.lua` | Every control in the kit | ui | 3 Oct | display-1/2/4 | - | KEEP. Comment says "It draws by sending commands; the pixels stay in the window manager" (`gallery.lua:16`), which 0.11.112 made untrue |
| Hello Window | `apps/hello-win.lua` | Smallest window with its own pixels | regions, wmproto | 9 Oct | display-4 | IDE template `templates/HelloWindow` | REMOVE from menu (keep as fixture) |
| System Benchmark | `apps/sysbench.lua` | CPU, memory, runtime, kernel, 2D, filesystem scores | bench.lua | 3 Oct | none | `score` program, same engine | IMPROVE: no GPU, no SMP, no disk throughput or network. Comment says "the same single core" (`sysbench.lua:35`); the machine has been SMP by default since 0.10.22. Move to System |
| Window Latency | `apps/wmlatency.lua` | WM idle round trip, 200 polls | wmproto | 3 Oct | display-1 | - | REMOVE from menu (fixture) |
| Stuck Window | `apps/stuck.lua` | Hangs on purpose to prove windows survive | regions | 9 Oct | **none found**; `run_m700.py:54` skips it | - | REMOVE from menu (fixture). Also worth a suite: it exists to prove the hung-window guarantee, and nothing drives it |
| Adopt Test | `apps/adopt.lua` | Adopts the clock replicant from /Temporary | ui | 3 Oct | display harness (`run_screenshot.py:3201`) | Clock | MERGE with Clock (one replicant example), out of the menu |

### Demos section

| App | File | What it does | Stands on | Last | Tests | Overlap | Verdict |
|---|---|---|---|---|---|---|---|
| GL Gears | `apps/glgears.lua` | TinyGL's gears | TinyGL (software) via gldemo.lua | 3 Oct | push screenshot only (`run_gallery.py:174`); the IDE copy in x86-tcc | `/Kosmos/Examples/GLGears` | REMOVE (16-line wrapper; lives on as an IDE example; returns on Zink at G4) |
| GL Teapot | `apps/glteapot.lua` | Utah teapot | TinyGL | 3 Oct | IDE copy in x86-tcc | Examples/GLTeapot | REMOVE |
| GL Spin | `apps/glspin.lua` | Two spinning shapes | TinyGL | 3 Oct | as above | Examples | REMOVE |
| GL Bounce | `apps/glbounce.lua` | Bouncing ball | TinyGL | 3 Oct | as above | Examples | REMOVE |
| GL Cube | `apps/glcube.lua` | Textured cube | TinyGL | 3 Oct | as above | Examples | REMOVE |
| GL Morph 3D | `apps/glmorph3d.lua` | Morphing solids | TinyGL | 3 Oct | as above | Examples | REMOVE |
| GL Mech | `apps/glmech.lua` | Walking mech | TinyGL | 3 Oct | as above | Examples | REMOVE |
| GL Textures | `apps/gltexobj.lua` | Texture objects | TinyGL | 3 Oct | as above | Examples | REMOVE |
| 3D Cube | `apps/cube3d.lua` | Rotating cube, maths in Lua | g3d.lua, `surface:triangle` | 7 Oct | display-1, x86-scene | `/Kosmos/Examples/CubeLua` is **built from this file** (`Makefile` EXAMPLE_INPUTS, `tools/examples.py`) | MERGE into the IDE examples: move the file to `user/examples/CubeLua/` and point `examples.py` and `run_screenshot.py:3598` there |
| Plasma | `apps/plasma.lua` | Direct-surface bands, 30 fps | surface fill/span | 3 Oct | display-1 (`run_screenshot.py:3495-3567`) | IDE template `templates/Plasma` (C); its premise ("Every other window sends the compositor a list of things to draw", `plasma.lua:10`) ended at Astra D2 | REMOVE from menu (keep as fixture) |
| Solar System | `apps/solar.lua` + `lib/solar/` | Planet simulator, full screen | Game Kit software rasteriser (`gamesoft.c`) | 5 Oct | x86-game (pixel-exact) | - | IMPROVE: a strong demo drawn on the CPU. Moving its spheres onto the 3D Kit on Vulkan, or giving the Game Kit's 3D half its GPU backend as `roadmap.md` (Game Kit, "the GPU later") planned, would make it the Demos' Vulkan showcase |
| GPU Fractal | `apps/fractal/` | Mandelbrot on GPU EUs vs CPU, side by side | Compute Kit (Intel EU kernels), fractal.c | 18 Oct | x86-fractal | - | IMPROVE: Intel only; on QEMU "the GPU half says so and the processor draws" (`fractal.lua:22`). A Vulkan compute version through `kvk.h` (compute pipelines exist, used by the LLM Kit) would run on lavapipe in QEMU, on anv on the M700, and on the Mac Pro's AMD when V-steps land |
| Paint | `apps/paint.lua` | Brush on a canvas | surface discs | 9 Oct | none | Kosmos Paint (`photoedit.md`) retires it at P3 | KEEP until P3 (decided 22 Nov); move to Graphics |
| Falling Blocks | `apps/blocks.lua` | Tetris | ui | 3 Oct | none | - | KEEP as a game; move to Games. Its header argues for drawing commands (`blocks.lua:13-20`), which no longer exist |

### Preferences section

| App | File | What it does | Stands on | Last | Tests | Overlap | Verdict |
|---|---|---|---|---|---|---|---|
| Preferences | `apps/preferences.lua` | Every setting, from `settings.lua` | settings, themes, rendering | 1 Dec | many | Appearance folded in | KEEP |
| Network | `apps/network.lua` | Ethernet and VPN pages | wgconf, ipv4 | 28 Nov | x86-vpnwin | Preferences > Network shows facts and opens this (`settings.lua:443`) | KEEP |
| Sound Mixer | `apps/mixer.lua` | A fader per stream, meters | audio | 23 Nov | x86-usb-3 | Preferences > Sound has Output only | KEEP; move to Media |
| Scheduler | `apps/scheduler.lua` | How processors are shared, game mode | scheduling, meters | 29 Nov | x86-scheduler, -sysmon | SysMon CPU page shows game state | KEEP; move to System |
| Launcher Editor | `apps/launcheredit.lua` | Edits a launcher file's program/args/icon | files | 9 Nov | display-3 | Opened by right click on a menu item or desktop icon | IMPROVE: **opened from the menu with no path it prints usage and exits** (`launcheredit.lua:13-17`), so the Preferences entry opens nothing. Make it `section none` |

### Parts of Astra and helper windows (`section none`, not in the menu)

| App | File | What it does | Last | Tests | Verdict |
|---|---|---|---|---|---|
| Deskbar | `apps/deskbar.lua` | The bar, dock, menu | 29 Nov | many | KEEP |
| Desktop | `apps/desktop.lua` | Starts Tracker as the backdrop | 29 Nov | dock, glass, desktops | KEEP |
| Launcher (pad) | `apps/launchpad.lua` | The launcher pad, sections as a sidebar | 27 Nov | dock, glass | KEEP |
| Notifications | `apps/notifications.lua` | Banners and history | 18 Nov | x86-notify | KEEP |
| Loading | `apps/loading.lua` | The boot loader screen | 29 Nov | x86-desktops | KEEP |
| Did Not Start | `apps/launchfail.lua` | Why an app failed to start | 27 Nov | x86-onrequest | KEEP |
| Shut Down | `apps/power.lua` | Restart/Shut Down confirmation | 7 Oct | none found by name (run_dock touches the power path) | KEEP |
| Get Info | `apps/info.lua` | Info on files and folders | 6 Oct | display-1 | KEEP |
| Connect to Server | `apps/connect.lua` | SMB share sign-in | 10 Oct | x86-share-3, -mdns | KEEP |

---

## A new category scheme

**Seven since 2 December 2026** (0.12.204). Diego: "put the 4 preferences apps (bluetooth, network, pref and shortcuts) into the systems category and remove the preferences category. so all system related things are under 1 category", and "media & graphics should be 1 category as well". Rows 1 and 2 below are one section, **Media & Graphics**, and row 9 is part of System, Bluetooth with it. The table keeps the nine as they were agreed on 1 December.

The aim is BeOS's: the menu should say what the machine is for, and this one is for media. The scheme below has nine sections, each small enough to scan, and puts media and graphics at the top where a person would look first. It keeps the mechanism as it is (folders under `/Kosmos/Deskbar` from each header's `section`). Only the names, `SECTION_ORDER` and the headers change.

| # | Section | Apps | Why |
|---|---|---|---|
| 1 | **Media** | Music, Video Player, Groove, Camera, Sound Mixer (+ later: Kosmos Cut, recording/media graph, Remote Screen's audio) | The point of the system ("a multimedia monster"). The Mixer is a tool used while sound plays, so it belongs beside the players |
| 2 | **Graphics & 3D** | Cafesa3D, Photo Viewer, Paint (until Kosmos Paint P3; then Kosmos Studio) | Pictures and 3D, the other half of the media bet. Photo goes with pictures instead of documents |
| 3 | **Work** | Tracker, Kosmos Write, Text Editor (with Reader's view), PDF Viewer, Calculator, Xavier, Automations (+ later: Sheets, Present) | Documents and the everyday tools |
| 4 | **Internet** | JetSki, Mail, Maps | What needs the network. Remote Screen, when built, goes here |
| 5 | **Games** | Quake III Arena, Flight, Doom, Quake, Super Nintendo, Falling Blocks | They already say `kind game` / `kind emulator`; the Book already has a Games section. A section could even be filled from `kind`, so an installed game files itself |
| 6 | **Demos** | GPU Fractal (on Vulkan compute), Solar System (on the GPU when moved), a Vulkan showcase (new; see actions), GL Demos as one entry after G4 (on Zink) | Only demos that show something current: the GPU, Vulkan, the media kits. Each one should demonstrate a kit a person could build on |
| 7 | **Development** | Kosmos IDE, Terminal, Widget Gallery, Replicants (Clock + Adopt as one example), the Book's developer pages | For people writing for Kosmos. The IDE's Examples and Templates hold the teaching programs, so the menu stays short |
| 8 | **System** | System Monitor (+ LLM page), About This Machine, About Kosmos, Drives, Packages, Servers, Sandboxes (+ Linux), Passwords, Log Viewer, Scheduler, System Benchmark, The Kosmos Book | Looking after the machine |
| 9 | **Preferences** | Preferences, Network, Shortcuts | Only settings. Launcher Editor leaves the menu, since it needs a launcher to edit |

Not in the menu (`section none`): the Astra parts above, plus the test fixtures Plasma, Hello Window, Window Latency and Stuck Window, which the suites need.

**Terminal** could sit in Work as well. It is in Development here because Work is aimed at someone who never types a command, and the dock pins it for everyone else anyway.

**Demos, case by case:**

- Worth showing now: **GPU Fractal** (the only GPU demo; better on Vulkan), **Solar System** (looks good full screen; CPU today), and outside Demos, **Quake III** and **Flight**, which are the real Vulkan showcases.
- Old: the **eight GL demos** (TinyGL, software GL 1.1, 2 MB heap, 360x330 windows), **Plasma** and **3D Cube** (they explain 2D/3D divisions that have since changed or that the IDE examples now teach), **Paint** (decided to go at Kosmos Paint P3).
- Missing: there is **no Vulkan demo in the menu**. `vkcube` runs only inside `vulkantest.elf` (`user/kits/vulkantest/cube.vert`). The "KOSMOS in 3D letters" showcase Diego asked for on 8 October (`roadmap.md`, IDE examples) would fit well, drawn by the 3D Kit on Vulkan through `k3dvk.elf`, the door Flight uses.

---

## Actions, in order of value

1. **Agree the sections, then apply them in one revision.** `SECTION_ORDER` (`deskbarmenu.lua:339`), every header's `kosmos: section`, `book_gallery.py:27`, `test_launchgrid.lua`, `test_deskbarmenu.lua`, `run_screenshot.py:8501-8554`. A person's own `/Home/Deskbar` may hold folders under the old names (e.g. `/Home/Deskbar/Demos/doom` in `launcheredit.lua:10`). `merge_sections` will show those as extra folders after the shipped ones, so decide whether to migrate them or let them be.
2. **Take the eight GL demos out of the menu.** Delete `gl*.lua` and `user/lib/gldemo.lua`. The GL Kit and `/Kosmos/Examples` keep the demos for the IDE. Update `run_gallery.py:174` (glgears in the push screenshot), `book_shots.py:86` and `book_gallery.py:51`. After G4, add one "GL Demos" entry that runs them on Zink.
3. **Fix the three header bugs.** Launcher Editor to `section none` (it opens nothing from the menu), Flight gets `kosmos: kind game`, Shortcuts gets a section.
4. **GPU Fractal on Vulkan compute** through `kvk.h`, keeping the CPU half for comparison. It becomes a GPU demo that runs on every machine, QEMU included, and the second user of the Vulkan Kit's compute side after the LLM Kit.
5. **Cafesa3D's viewport on the 3D Kit's Vulkan renderer** (`k3d_vk.c`, already lit, shadowed and hazed for Flight), then its tracer on Vulkan compute in place of Intel-only EU kernels. It is the system's main 3D application and it still rasterises on the CPU. Correct its header while there.
6. **A Vulkan showcase in Demos**: the KOSMOS 3D letters example (wanted 8 October) or a model viewer on `k3dvk.elf`. Design it first (feature set, mockup, architecture, diagram), as every app is.
7. **Move test fixtures out of the menu** (`section none`): Plasma, Hello Window, Window Latency, Stuck Window. Merge Clock and Adopt into one Replicants example. Move `cube3d.lua` into `user/examples/CubeLua/` (with `examples.py` and the display-1 test pointed at it). Give Stuck Window a suite; it is the proof that a hung app keeps its window, and nothing runs it.
8. **Merge Reader into Text Editor** (a read view for `.md`), so one app opens Markdown. Merge **Linux** into **Sandboxes** (a sandbox's Screen button opens it). Consider **LLM Monitor** as a System Monitor page, the way S9 folded four monitors in.
9. **Icons.** 17 apps wear `App_Generic`: Xavier, Linux, LLM Monitor, Packages, Passwords, Sandboxes, Notifications, Window Latency, Did Not Start, Shut Down, Hello Window, Falling Blocks, Doom, Quake, Quake III, Super Nintendo, Flight. `tools/appicons.py` (uncommitted) is the tool for drawing them in Haiku's style.
10. **A comments pass on the apps that explain the old drawing path**: `gallery.lua:16`, `blocks.lua:13-20`, `plasma.lua:10` (if kept), `clock.lua:13-14`, `sysbench.lua:35`, `reader.lua:183`, `cafesa3d.lua:14-17,815`. Then the larger improvements already on the roadmap: Drives' write side (`drivewrite.md`), Mail's HTML on WebKit (`mailweb.md`), Packages P4, Automations A5-A6, Servers' rework, and Solar System on the GPU.

## Counts

| Verdict | Count | Apps |
|---|---|---|
| REMOVE (from the menu) | 12 | 8 GL demos (deleted), Plasma, Hello Window, Window Latency, Stuck Window (these four kept as `section none` fixtures) |
| MERGE | 6 | Reader -> Text Editor; Clock and Adopt -> one Replicants example; 3D Cube -> IDE examples; Linux -> Sandboxes; LLM Monitor -> System Monitor (Diego's call) |
| IMPROVE | 15 | Cafesa3D, GPU Fractal, Solar System, Flight, Shortcuts, Launcher Editor, Drives, Mail, Packages, Automations, Servers, System Benchmark, Kosmos Write, Widget Gallery, Falling Blocks |
| KEEP | 39 | the rest, 9 of them Astra's parts; Paint, Sound Mixer and Scheduler only change section, and Paint goes at Kosmos Paint P3 |

The icon set (action 9) cuts across all four groups and is not counted.

## What looks broken

- **Launcher Editor in Preferences opens nothing.** It needs a path and exits with "usage: launcheredit <path to a launcher>" (`launcheredit.lua:13-17`).
- **Flight is not a game to game mode.** `gamemode.lua:103` keys on `kind == "game"`, and Flight's header has no `kind` (`flight.lua:5-11`).
- **Clock, in Applications, is a replicant demo.** Its window says "a replicant lives here / and is offered in /Temporary" (`clock.lua:49-50`).
- **Two applications claim `.md`**: Reader (`reader.lua:6`) and Text Editor (`texteditor.lua:6`). Which one Tracker opens comes down to the file-type order.
- **Shortcuts has no `section` line**, so it lands in Applications by binfs's default (`binfs.c:430`), even though Preferences > Keyboard is where it is opened from.
- **Stuck Window has no suite.** It is the app that proves a hung program keeps its window, and no suite in `gate.py` or `suite_subjects.py` opens it.
- **GPU Fractal draws on the CPU everywhere but the M700**, by design (`fractal.lua:22`). On QEMU the Demos section has no GPU demo at all.
- **Comments that describe a system that changed** (listed in action 10). The worst ones are Cafesa3D's header, which describes a step-one app, and Plasma's and Blocks', which argue about a drawing-command path that Astra D2e removed.
- **Removing Plasma or Cube from the image would break display-1** (`run_screenshot.py:3495-3652`), and removing `cube3d.lua` would break the IDE's CubeLua example (`Makefile` EXAMPLE_INPUTS). The verdicts above keep both files for that reason.
