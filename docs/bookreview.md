<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# The Kosmos Book: a reader's review

I read the contents page, the whole Prologue, the Design part and the appendices myself. I split the other four parts across five parallel readers, then checked the most important contradictions against the source. Nothing was edited.

## 1. Big picture

**What works, so it survives a rewrite:**
- **The Prologue's voice.** It is personal, specific and funny in the right places: the taxi ride for the Voodoo 2, "nearly ready for longer than Linux has existed". Its summary tables ("What each one got right", "Why I picked a microkernel", "What survived") are excellent.
- **The best pages:**
  - the `cat /Home/notes.txt` walk-through in `system/architecture.html`;
  - the shell page's "Why a pipe runs one stage after another";
  - the "Changed" passages in `design/principles.html`;
  - the measurements in `design/lua-and-c.html`;
  - the stories in `testing.html`, such as the check that could not fail and the benchmark that was 1000x slow and still green.
- **Honesty about what is not built.** The keyring's limits and the "Not built yet" lists build trust.
- **The kit pages.** They follow one clear pattern (what it is for, reaching it, an example, the reference, how it is built), and their "How it is built" sections are some of the strongest writing in the book.

**Where this reader gets lost:**
- **Nothing says how to get Kosmos running.** *Using Kosmos* opens at the desktop as if the reader is already in front of it. `make qemu` and the USB stick appear only in passing, in desktop.html, network.html and boot.html. A programmer who wants to try it needs a page early in Using: run it under QEMU, put it on a PC, what the first boot shows, and how to get from the prompt to the desktop.
- **Kosmos is not shown until well into the book.** The contents page has a logo and text, and the Prologue's seven pages (about 100 KB of history) come before any picture of the system. Put a screenshot and a one-picture map of the layers on the contents page. Also tell the impatient reader that the Prologue can be read later.
- **Concepts arrive before they are explained.** Using relies on capability, mount, namespace, server, region, pulse and replicant, and only *How Kosmos works* (part four) explains them. Two possible fixes:
  - A short "Kosmos at a glance" page between the Prologue and Using: three names, kernel, servers, kits, the namespace, capabilities. It could be a slimmed `system/architecture.html`.
  - Link every term to the glossary the first time it is used.
- **"One home for each subject" is broken by the most-told stories.** OUTLINE.md calls this the place to cut. Each of these is retold with its numbers on several pages:
  - The audio server's garbage (340 KB/s, 5.8 ms): principles, lua-and-c, `kits/audio`, servers, media.
  - The `con.wait` garbage (4.2 KB to 0.6 KB, 5.75 to 1.40 ms): lua-and-c, astra, `kits/console`, `programming/c`, numbers.
  - The 45%/38% disk read: architecture, storage, decisions, lua-and-c, numbers.
  - Pulses in full: nebula and servers, plus lineage and glossary.
  - The SPSC ring discipline: principles, servers, media (almost word for word), glossary.
  - The I219 Ethernet card that blanked the Deskbar for 23 s: principles, numbers, drivers, servers.
  - The two-clocks bug: principles and `system/network.html`.
  - The window protocol: first-app, drawing, ui-kit.

  The numbers appendix is a legitimate second home as a table, but elsewhere keep one sentence and a link.
- **The project's bookkeeping leaks into the book everywhere.**
  - About 52 links to `docs/*.md`, which a reader inside the image cannot follow.
  - Step codes: G1, G5, D2–D5, M1/M6/M7, A5/A6, N10.
  - Version numbers used as dates: 0.12.133, 0.11.227–230, 0.11.83, 0.11.326, and "In the Night look, Kosmos 0.12.152" after every section of applications.html.
  - `testing.md` section numbers such as "18.263" in numbers.html.
  - `tools/run_*.py`, `make install-apps`, `FULL=0`, and "the Mac", which is never introduced.

  Use months instead of versions and book links instead of docs. Define "the development host" once, in kits/index or testing, and use that phrase instead of "the Mac".
- **The structure of the parts.** "Writing a server" sits in Programming's contents but lives in `system/servers.html#writing`, which makes servers the longest page in its part. Move that section to Programming. The kits index sitting in the middle of Programming is fine.
- **The Prologue and the author page overlap.** Both tell the GW-BASIC story with the dad, list the collection shelf item by item, explain the Scheduler, the names' origin, and macOS and Arch. Inside the Prologue, the Voodoo 2 and Quake moment is told on both the first page and the 3D page. Trim the author page to the biography and a pointer.

## 2. Per page

### Front matter and Prologue

**`index.html`**
- The front text is good.
- "the first one was Doom at 35 frames a second": consider adding what the goal is now, since the four goals are only in the Prologue.

**`prologue/terminal-to-gui.html`**
- The "A desktop called Corona" box describes a mockup that is not agreed. OUTLINE.md names Corona as something to leave out, so cut it.

**`prologue/kernels.html`**
- "since 0.12.133 a growing number of them come back": use a month.

**`prologue/ones-that-got-away.html`**
- The link text "BeOS, QNX and the rest lists exactly what I took" does not match the page's title, *Where the ideas came from*. Use one name for it.

**`prologue/why-my-own.html`**
- It says "ARM and x86-64" where every other page says AArch64. Pick one.
- Otherwise strong. The list of ideas taken from each system is the spine of the book.

**`appendix/author.html`**
- The repetition described above.

### Using Kosmos

**`using/desktop.html`**
- The "three desktops for a while, Astra, Pewter and Starlight, and a chooser" history belongs in decisions.html, where it already is. On this page, say only "Starlight is one of Astra's looks".
- `/Kosmos/Desktops/Astra.desktop`: a plural folder holding one file suggests a choice. Explain it or drop it.
- The `SUPER_BINDINGS`/`EDIT_BINDINGS` paragraph is programmer detail. Move it to Programming.
- The page shows the Spanish key glyph "Super º" without the explanation that keys.html gives.

**`using/files.html`**
- Capabilities are explained here and again in security.html ("no such path / never permission denied"). Give them one home.
- "Today almost every program is handed all of the layout" undercuts the claim just before it. Say plainly what is true today.

**`using/applications.html`**
- `desktop-gallery.jpg` is also the lead image of desktop.html.
- It says "The desktop describes them" about Get Info, Connect to Server and Did Not Start, but desktop.html does not describe them.
- Flight is presented as a finished app while it is still under way. Mark it.
- The Terminal row should say it runs the older shell, as shell.html does.
- "The build copies that data … (tools/installed.py)": tell the reader where to put a WAD instead.

**`using/shell.html`** (28 KB)
- Split it into a tutorial and a reference.
- Cut the paragraph about the line editor that is not hooked up, and "646 checks run on the Mac".
- It lists the shell's builtins as "devices, cpu, mem, ps, clear, def, help and commands", while monitoring.html says "four commands". Reconcile them.

**`using/automations.html`**
- It contradicts itself. It says "Open Automations from the Deskbar's menu", then under *Not built yet* says "no Automations entry in the Deskbar".
- Drop `tools/run_automate.py` and `run_autod.py`.
- Check that `kosmos-os.org` is a real domain, or use example.com.

**`using/network.html`**
- Every example is QEMU's 10.0.2.x. "10.0.2.3 when nothing is saved" presents a QEMU fact as a system default. Add one real-LAN example.
- `tools/netspeed_peer.py on the Mac` and "the test suites' own networks" are workflow leaks.

**`using/security.html`**
- It repeats the server table and the VPN setup from network.html.
- Per-launcher permissions are described as "proposed and set aside". Either mark them as planned or cut them.
- "development stick … a build marked stable" is workflow. Describe these as boot options.

### Programming Kosmos

**Left-over notes to the author.** Six pages print notes meant for the author:
- first-app, ui-kit and drawing: "The pictures this page wants: …"
- programs, namespace and libraries: "No pictures are needed on this page"

These are published text today.

**`programming/programs.html`** (confirmed against the source)
- It says "`use` is missing, because the prompt's own process is init".
- `programming/c.html` has a tested `pre.try` that runs `print(use("/Kosmos/Kits/crypto").sha256("abc"))` at the prompt, and `init.lua` gives the shell a `shell_use`. programs.html is stale.
- `sys.sleep(125) -- … half a second` hard-codes 250 Hz, against the book's own two-clocks rule.

**`programming/lua.html`**
- "Every application on Kosmos is written in Lua" conflicts with the C app template described in c.html (Primes, Plasma).

**`programming/first-app.html`**
- The page opens `tally.lua`, then installs with `cp …/hello.lua …/tally.lua`. Use one file name.

**`programming/namespace.html`**
- The `/Running` example is one unreadable line of Lua. Show it as a short file.

**`programming/ui-kit.html`**
- There is no worked example, which OUTLINE.md requires. A 30-line settings window would do.
- `tick_every` "in counter units" needs a line showing how to compute it.

**`programming/drawing.html`**
- Under "The GPU, and three dimensions" it describes the Display Kit and omits the Vulkan and GPU kits.
- The Bounce example commits with no damage every frame, right after the page calls that wasteful. Fix the example or say why it is fine here.

**`programming/libraries.html`**
- `kc.lua`'s "kernel language for the GPU" collides with "kernel" meaning Nebula everywhere else. Gloss it once.

**`programming/c.html` and `programming/drivers.html`**
- "on this Mac", Rosetta, "fails the gate".
- drivers.html: "A licence is never a reason to pick a worse one" is internal policy. Drop it.
- drivers.html: "i8042 keyboard and TrackPoint" ties the text to one machine. Say "a PS/2 keyboard and pointing stick".

**`programming/testing.html`** (the page most about the author's workflow)
- "Five to ten minutes, never more. The rule was set in September 2026, after a full run had taken forty minutes."
- "For now the gate runs x86-64's suites and the Mac's" undercuts "targets two architectures".
- "never more" is contradicted by `make prepush` running 870 s, as numbers.html itself says.
- Recast all of this as method.
- The `latency` example output is mostly "…" and looks broken.

### How Kosmos works

**`system/architecture.html`**
- "Seven processes take part:" is followed by a list of six.
- "init's role 12" uses roles before boot.html explains them.

**`system/boot.html`**
- "tools/run_uefi.py … in every gate", "the first thing photographed is `log loader`" and the boot-table procedure are workflow. Cut them or reword them.
- The Raspberry Pi 5 appears in the table with no "not yet".

**`system/nebula.html`**
- It shows `uint64_t cap_plus_one; uint64_t length;`. servers.html and the headers have `uint32_t`.
- It says "four kinds of help" for a driver; devices.html says "three things". Pick one framing.
- Pulses get full treatment here and in servers.html. Keep one.

**`system/scheduler.html` and `system/media.html`**
- The audio buffers are given as 23 ms, 46 ms ("eight periods") and 52 ms ("13 ticks") with no explanation of ring versus device. Explain once how they relate.
- "not an airbag that fires in time" is in quotation marks with no speaker.

**`system/devices.html`**
- "The NVMe driver … has never been tried on a machine", while architecture.html and storage.html list NVMe as a working source of `/Home`.
- "the plan is to adapt OpenBSD's iwx driver": check that this is agreed, or cut it.

**`system/astra.html`**
- It gives both "42 ns a pixel" and "3.4 ns a pixel" without saying where each was measured.
- It retells the `con.wait` story.
- "Two things are designed and not built yet": check that both are agreed.
- "fell from 25 ticks to 14": give milliseconds.
- "Since 9 October" has no year.

**`system/network.html` and `system/web.html`**
- Both say the TLS Kit is moving to OpenSSL. Say it once, as planned.

**`system/sandboxes.html`**
- It says Epiphany was chosen over Chromium but gives no reason.

**`system/servers.html`**
- "with a check in the gate".
- A "Since 0.12.133" column of version numbers.

### Kits

**Across the kit pages**
- The same 15-line window loop is repeated on 3d, game, gfx, gl, map, media, pdf, series, web and webkit, with different poll timeouts and no explanation. Explain it once and link to it.
- Prompt examples follow two patterns: long one-liners in some pages, `fs.write` to `/Temporary/x.lua` in others. Explain why once.

**Individual pages**
- **`kits/pdf.html`:** the reference says `pdf.open → document | nil, why`, but the example says it raises, and `pdf.lua` raises. It also says "Compression Kit" where other pages say "Compress Kit", and names the module `pdfkit` in one place and `pdf` in another.
- **`kits/vulkan.html`:** the example can't be run. The page itself says the C Kit cannot build a Vulkan image.
- **`kits/web.html` and `kits/pdf.html`:** both save their example as `/Home/page.lua`, so running one overwrites the other.
- **`kits/display.html`:** it is mostly about D3–D5, which are not built.
- **`kits/display.html` and `kits/llm.html`:** both say "There is no `pre.try` on this page", which is the book's own CSS class.
- **`kits/webkit.html`:** `store_forgets` is a control for the test suites.
- **`kits/window.html`:** the `step` field exposes a milestone counter.
- **`kits/synth.html`:** the DSP Kit is not built; check that it is agreed. The audio-band paragraph is copied from playback.html.
- **`kits/compute.html`:** 30 lines of Gen9 assembly with no walk-through.
- **`kits/map.html`:** `tile:count()` has no description.
- **`kits/gl.html`:** it narrates a stale comment in the source. Fix the comment instead.

### Design and appendices

**`design/lua-and-c.html`**
- It says "the shell, Astra's shell, Tracker". "Astra's shell", the window manager (also in the glossary and lineage), collides with "the shell", the prompt. Rename one of them.
- A byte-at-a-time checksum "cost about thirty", while numbers.html says "a loop over bytes about 30%". Say which one is meant, times or percent.
- `docs/luajit.md` is linked.

**`design/lineage.html`**
- "The clock (G1) is built" is a step code.
- "measure it on the machines Kosmos runs on" is fine.

**`design/decisions.html`**
- It is clean and honest, and "the author chose" is used correctly.

**`appendix/glossary.html`**
- "pulse … See docs/pulses.md" should link to servers.html.
- "the gate" is workflow vocabulary.
- The "Try it" output is all placeholders ("… kit(s)").

**`appendix/keys.html`**
- "docs/shortcuts.md says … That is the design" and a universal clipboard that is "designed and not built" are design-versus-built leakage.
- "Magnet's keys" is unexplained.
- "The whole room" is an odd phrase for a full-screen window.

**`appendix/numbers.html`**
- The `make test` and `make prepush` rows, "Inside a whole gate…", and the 18.xxx section numbers are workflow.
- Measurements are dated by version.
- Otherwise it is very useful.

### AI-sounding closers and "X, not Y" constructions to rewrite

| Page | Phrase |
|---|---|
| `kits/crypto.html` | "the one failure that looks exactly like success" |
| `kits/console.html` | "What language it is written in comes after" |
| `kits/game.html` | "nobody could trust the fast path" |
| `design/lua-and-c.html` | "2% of nothing is nothing"; "A name in a document is a claim" |
| `design/principles.html` | "Code has tests. Prose has nobody checking it."; "Fitting is no reason…" |
| `design/lineage.html` | "the shading was designed again"; "Trusting that it will not happen is not enough" |
| `using/files.html` | "It is not a disk"; "not inside the file, and not in a second file" |
| `kits/storage.html` | "because the servers differ" |
| `kits/vulkan.html` | "avoiding a second copy is what a kit is for" |
| principles and devices | "says nothing about architecture" (also a repeat) |

## 3. Pictures and diagrams

**Wanted most**
- A screenshot and a layer map on the contents page.
- Screenshots of the first boot, for the new running page.
- A labelled diagram of the Deskbar and the dock.
- Three figures for Programming, which has none at all:
  - a window's two shared pictures and the commit/swap between app and window server;
  - a namespace as a mount table pointing at endpoints;
  - a driver's find, map, claim, wait, ack loop across the kernel and HAL line.
- A timeline of the Prologue's systems, 1961 to 2026. It would hold seven pages together.
- WebKit's processes with the ring and the pulse (web.html).
- Init's start order and roles (boot.html).
- The media clock (media.html).
- The journal's write order (storage.html).
- A System Monitor screenshot (monitoring.html).
- The network path (network.html).

**Figures that confuse**
- The namespace mount diagram has about 30 rows. Split it into "the system" and "the rest".
- `composing.png` is dated by version and is busy.
- applications.html has 47 screenshots, each followed by the same "In the Night look, Kosmos 0.12.152" line.

## 4. The ten changes that would improve the book most

1. **Remove the six "pictures this page wants" notes** and draw the three Programming figures they ask for.
2. **Add a "Running Kosmos" page** at the start of Using: QEMU, a PC stick, the first boot, reaching the desktop.
3. **Fix the contradictions:**
   - `use` at the prompt;
   - the IPC struct's field widths;
   - three versus four kinds of help for a driver;
   - NVMe working versus never tried;
   - seven versus six processes;
   - `pdf.open`'s return value;
   - the audio buffer sizes;
   - 42 versus 3.4 ns a pixel;
   - "about thirty" versus 30%;
   - the shell's builtins;
   - the Automations Deskbar entry;
   - Lua-only applications;
   - Flight's status.
4. **Strip the tree bookkeeping**: docs links, step codes, versions as dates, 18.xxx section numbers, tools scripts, "the Mac". Use months and book links, and define "the development host" once.
5. **Enforce one home for each subject**: the audio server's garbage, `con.wait`, the disk round trip, pulses, rings, the I219 story, the clocks and the window protocol.
6. **Orient the reader before Using**: a "Kosmos at a glance" page with a picture, and glossary links on first use of capability, namespace, server, region, pulse and replicant.
7. **Cut the unagreed material**: Corona, the iwx WiFi driver, the DSP Kit, the series recorder, display D3–D5, per-launcher permissions, the universal clipboard. Check Astra's "designed" items against the roadmap.
8. **Recast testing.html and the numbers appendix as method** instead of workflow (budgets, x86-only for now, gates, prepush). Finish removing "gate" from the glossary, boot and servers.
9. **Make the kit pages consistent**: explain the window loop once, use one prompt-example pattern, keep a fixed section order, fix the pdf, vulkan and `page.lua` examples, and add the missing ui-kit example.
10. **Run a prose pass through the humanizer** over the closers listed in section 2. Rename "Astra's shell" so it stops colliding with the prompt's shell. Trim the repetition between the author page and the Prologue.