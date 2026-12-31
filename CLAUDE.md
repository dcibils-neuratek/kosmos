# Kosmos

Microkernel OS with a Lua userland. AArch64.

**Three names, and they are not interchangeable.** *Kosmos* is the operating
system: the servers, the namespace, the desktop, the applications, the
userland. *Nebula* is the microkernel it runs on - threads, address spaces,
IPC, capabilities, and nothing else. *Astra* is the desktop - the window
manager and its compositor, the desktop itself, the Deskbar, the dock and
the launcher pad, notifications' banners, the looks, and the UI kit every
application is drawn with; the applications that run on it, Tracker and the
IDE among them, are Kosmos's and not Astra. Diego, 7 October 2026: "the OS
is called Kosmos, the kernel is called Nebula, lets call our entire desktop
Astra". Almost everything in these documents that says "the kernel" means
Nebula, "the desktop" means Astra, and "the system" means Kosmos.

**Versions are `major.minor.revision`, in the `VERSION` file.** A revision
per push, a minor when something substantial lands, and a major when we
decide something was big enough to be one. `make bump`, `make bump-minor`, `make bump-major`.
**The commit that carries a bump starts its subject with the version** -
`0.10.107: The Deskbar's colour, chosen in Appearance` - so `git log
--oneline` says which revision is which. Diego, 22 September: "the git
commits are not having the version number for some reason as they had in
the past". They had it while a bump was a commit of its own; from 0.10.92
the bump went into the change it belonged to and the number left the log
without anybody deciding it should.
**A build handed to Diego for the ThinkPad takes a revision of its own** as
well, and carries a label in its file's name - `-development` until he agrees
it is stable, `-stable` after (*How to work here*).

A personal learning project. There are no users, no compatibility to maintain, no deadline. **Correctness and simplicity always win over delivery speed.**

---

## What this is aiming at

**A blazing fast, responsive graphical operating system.** Not a shell that
grew a window manager - that is where it started and it is no longer what it
is. The bet is BeOS's, updated: a desktop that feels instant on hardware that
exists now, with QNX's answers where BeOS did not have them.

Four things, and they are the order of preference when two of them disagree:

- **Secure.** Capabilities, no global names, no ambient authority. What you
  were not handed, you cannot reach. First since 29 December 2026 (Diego:
  "position kosmos as a secure-first OS"); it was third.
- **Fast.** A microkernel with fast servers, and a UI with no slow paths in
  it. Where something is slow, measure it and move the byte loops to C; where
  it is fast enough, leave it in Lua.
- **Responsive.** Bounded, not merely quick on average. Input reaches the
  thing that draws without waiting behind whatever else is running.
- **Scalable.** It has to still be true when the machine is busy, which is
  what `make stress` is for.

**And what it is for is media.** Diego, 19 September 2026: "I plan kosmos
to be a multimedia monster so we need to have low latency audio, 3d
rendering, nice and friendly kits and else". BeOS called itself the Media
OS, and this is the same bet: sound that answers a key before the ear can
tell, pictures and 3D that keep their frame, and kits pleasant enough that
an audio editor or a planet simulation is a weekend rather than a port. The
four above are how; this is what they are for. `roadmap.md` 4f, 4h and 4i
are where it is being built.

**Kits, servers and drivers supply; applications orchestrate - a premise.**
Diego, 4 October 2026: "Kosmos os works as a micro services operating
systems where kits, services, drivers and servers work to supply with
functionality to apps", "Apps then orchestrate all this into useful
productive apps", "So when we are designing apps that have things like music
pdf video compression 3d etc we need to think whether these kits and things
are reusable among other apps as much as possible to avoid duplicating code
that does the same thing" - and "This is a premise", "For kosmos as we
advance the os development".

So **an application is the thinnest layer there is**: what a person does,
put together from what the system supplies. Anything an application needs
that is not about that one application - reading or writing a format,
decoding, compressing, drawing a page, playing a sound, a 3D scene - is
supplied by a kit, a server or a driver, and the application uses it. Before
an application's design is agreed, the question is asked of every piece of
it: **does another application want this?** If it does or could, it is a kit
from the start, with one door to it, and the application is its first user.
And before code is written, the question is asked the other way: **does
something already supply this?** A second copy of anything - a format's
reader, a region helper, a widget - is a defect to remove, not a convenience.

**Formats are the system's, and no application ships a reader for one that
others could open.** Diego, 27 December 2026: "every program does not need to
ship translators for every format", "All is handled by kosmos translators and
kits for every program and app to use", "If a program or app has a specific
format it can be shipped with it". So a format is read by a translator over a
kit, found through one library that every program asks, and adding one gives
it to all of them. A format that belongs to one application is shipped in that
application's own folder.

This was written the day it was broken: Kosmos Write's PDF writer copied
`zip.lua`'s region helpers rather than sharing them, and PDF reading and
writing ended up in three libraries over three kits with no one door
(`roadmap.md`, *One kit, one door*).

**The target is a Raspberry Pi 5**, and it is chosen to be hard: a fast UI on
it is a real result rather than a QEMU number.

**We know an OS can be built here. The remaining question is whether it can
be a fast one.** That is what to optimise for now - not more features, and
not another subsystem, but the speed and the feel of the ones that exist.

**The machines it runs on today: QEMU's `virt` (AArch64) and `q35` (x86-64), and three PCs** - a ThinkPad T14, a ThinkCentre M700 and a Mac Pro 2013, booted from a stick or, the M700, over the network (`docs/boot.md`, `docs/thinkpad.md`). The suites run on x86-64 only for now (*How to work here*). The Pi 5 is not here yet: do not write Pi code, but do respect the `arch/` vs `hal/` separation. This said "QEMU `virt` aarch64, and nothing else" and "real hardware is on the wishlist" long after the T14 had booted.

**Kosmos is 64-bit, and only 64-bit.** AArch64 everywhere: `HCR_EL2.RW` is set so EL1 runs AArch64 rather than AArch32, the virtual address space is 39 bits through three levels of long-descriptor tables, and processes use addresses from 256 GB, above the 4 GB line and above any RAM (`arch/aarch64/mmu.h`; on x86-64 they start at 1 GB, which its code model needs). It said "above the 4 GB line" for months while ARM's started at 2 GB, and past a gigabyte of RAM the kernel's map ran into them (`testing.md` 18.641). There is no 32-bit path and there is not going to be one.

**That is a constraint on *word size*, not on architecture.** There are two `arch/`s: AArch64 and **x86-64**, which is a second instruction set, a different interrupt controller, a different boot protocol and a different memory model - and none of that disturbs the 64-bit assumptions, which is exactly why the line is drawn here and not around ARM. A board like the Pi 5 is a new `hal/`; a machine like an x86-64 PC is a new `arch/`; a 32-bit machine is neither, because it is out of scope. `hal.md` records the Pi 1 argument and why it was answered no.

- The layers and how a command crosses them: `docs/architecture.md`
- Every module from Nebula to the applications, as one picture: `docs/stack.png`, drawn from `docs/stack.html`
- What lives where, in the tree and at runtime: `docs/layout.md`
- Where things live, drawn - `/Kosmos` and `/Home`, agreed 27 September and kept as documentation: `docs/layout.html`
- Design and the reasoning behind every decision: `docs/design.md`
- **Release 1, the focus since 1 December 2026** - Wi-Fi and Bluetooth in it, all 3D work parked, the plan and Diego's questions: `docs/release1.md`
- Current state and next step: `docs/state.md` — **read it before proposing anything**
- What is built and what is wanted: `docs/roadmap.md`
- Targets and HAL: `docs/hal.md`
- Where a driver lives, and where its code comes from: `docs/drivers.md`
- How USB works, from the host controller up, written as it is built: `docs/usb.md`
- How drives, places and the Open/Save window should look - drawn first, and built in September (`roadmap.md` 6c-6e): `docs/drives.html`
- How Disk Benchmark should look, before it is built: `docs/diskbench.html`
- Music in the system's own look - its feature set and architecture, the window, the diagram - agreed, to be built (the page after VOX it replaces was built on 15 September): `docs/music.md`, `docs/music.html`, `docs/music-architecture.png`
- Preview - any file shown, in Quick Look's panel and in a window; translators that read formats for every program, from Kosmos, a package or an application - the mockup agreed 27 December 2026, V1 to V5 for Release 1, V1 to V5 built; its panel inside Tracker built: `docs/preview.md`, `docs/preview.html`, `docs/trackerpreview.html`, `docs/preview-architecture.png`
- What Tracker's right click offers - Pin to sidebar, Compress, Info, Open with, File types - drawn first, and built on 27 and 28 September: `docs/rightclick.html`
- The Servers app - Web, Command line by Telnet, Screen by VNC - as drawn and then built (the screen looked at; keys and the pointer next): `docs/servers.html`
- The Screen Recorder - the whole screen into an MP4 in `/Home/Captures`, chosen 1 December 2026 to film Kosmos on the M700 for the website; its feature set and architecture, the window, the diagram - designed, for Diego to agree, not built: `docs/screenrecord.md`, `docs/screenrecord.html`, `docs/screenrecord-architecture.png`
- Remote Screen, a VNC client - another computer's screen in a Kosmos window - agreed, to be built: `docs/screens.md`, `docs/screens.html`, `docs/screens-architecture.png`
- Mail reworked - of the kit's views, conversations, choosing several, WebKit reading, OAuth 2 - agreed 2 December 2026, after Remote Terminal and Transfer: `docs/mailrework.md`, `docs/mailrework.html`, `docs/mailrework-architecture.png`
- Remote Terminal - an SSH client in a window, saved hosts and a tab per session - agreed 2 December 2026, not built: `docs/sshclient.md`, `docs/sshclient.html`, `docs/sshclient-architecture.png`
- Transfer - files to and from other computers by SFTP, FTPS and FTP, a server as a place under `/Network` - agreed 2 December 2026, T1 to T8 after Wi-Fi and Bluetooth: `docs/transfer.md`, `docs/transfer.html`, `docs/transfer-architecture.png`
- Chat - an IRC client, and the Kosmos network on Ergo on a rented machine - agreed 2 December 2026, C1 to C5 in Release 1, the home server after: `docs/irc.md`, `docs/irc.html`, `docs/irc-architecture.png`
- Kosmos Launcher - Kosmos downloaded, updated and started on a Mac or a PC, QEMU found and never bundled - designed 2 December 2026, five answers given, the rest Diego's: `docs/hostlauncher.md`, `docs/hostlauncher.html`, `docs/hostlauncher-architecture.png`
- Welcome - Kosmos introduced in five pages, and What's new after every update from a changes library of hand-written lines - its feature set and architecture, the window, the diagram - agreed 4 December 2026, every question as recommended, W1 to W5 after Mail's D5b: `docs/welcome.md`, `docs/welcome.html`, `docs/welcome-architecture.png`
- Quick settings - the sound, the brightness, Wi-Fi, Bluetooth, Do Not Disturb, the VPN, the servers, a screenshot and the power buttons in a popup under the strip (`astra.md` A6) - its feature set and architecture, the panel, the diagram - designed 5 December 2026 for Diego to agree, not built: `docs/quicksettings.md`, `docs/quicksettings.html`, `docs/quicksettings-architecture.png`
- Each program in its own folders - its own folder, its declared ones and what a person hands it, by badged capabilities and narrowings in `diskfs`, the Open panel in a process of its own - designed 14 December 2026, for Release 1: C1 to C3, C5b and C6 built, C4 in part: `docs/confine.md`, drawn in `docs/confine.html`
- Windows that never wait - a worker per window, `window:ask`, and the gate failing a window that waits - agreed 2 December 2026, N0 built: `docs/nowait.md`
- Restarting what dies - init starting a server again, `service`, and each server made to come back - step 2 built, the rest to be: `docs/restart.md`
- Pulses, one-way messages in Nebula, and Tracker live - agreed, P1 to P4 built in 0.11.227-0.11.230: `docs/pulses.md`
- Linux on Kosmos - Alpine in a sandbox, its screen and input in a Kosmos window, a browser there (Epiphany, not Chromium: decision 4) - L1 to L3 built, and L4's path, Epiphany in `cage`: `docs/linux.md`, `docs/linux.html`, `docs/linux-architecture.png`
- How Cafesa3D renders across several machines, before it is built: `docs/renderfarm.md`
- Video in hardware on the M700 - what it takes, for Diego to decide: `docs/m700-gpu.md`
- The desktop on the M700's GPU, 2D first - the plan, for Diego to decide: `docs/m700-2d.md`
- `diskfs` in C and speaking a declared shape, written before it was built - steps 1 to 4 built, from 29 September: `docs/diskfs.md`
- Maps - its feature set and architecture, the window, the diagram - M1 to M6 built, from 8 October: `docs/maps.md`, `docs/maps.html`, `docs/maps-architecture.png`
- Astra in Mac OS 9.2's manner - "Pewter", a desktop of its own with a menu bar, and desktops as files chosen at every boot - P1 to P4 built on 8 November; Pewter and Starlight removed on 29 November 2026, Starlight's colours kept as a look of Astra's: `docs/pewter.md`, `docs/pewter.html`, `docs/desktops.html`, `docs/pewter-architecture.png`
- A third desktop in the Solaris desktop's manner - Corona, CDE with a 1999 / 2026 switch, a playable mockup, not coded: `docs/corona.html`
- Shortcuts - an index of every system-wide key, grouped and searchable - K1 to K4 built: `docs/shortcuts.md`, `docs/shortcuts.html`, `docs/shortcuts-architecture.png`
- Keys - layouts and dead keys out of Nebula, the desktop's keys on Super, press and release delivered, Latin American first - agreed 30 November, every decision as recommended but which caps Diego's key left of 1 prints; not built: `docs/keys.md`, `docs/keys.html`, `docs/keys-architecture.png`
- Search on one door - an index of names, attributes and words, the Search window and the launcher pad - agreed 30 November; Q8, the pad finding places inside applications, built 24 December, the rest not: `docs/search.md`, `docs/search.html`, `docs/search-architecture.png`
- Kosmos on a phone - which phones, how it would start on one, the effort in stages, and a working prototype on October's design - analysed 24 December 2026 for Diego to decide, not built: `docs/mobile.md`, `docs/mobile-astra.html`, `docs/mobile-phone.html` (the one to use on a phone, bundled by `tools/mobilebundle.py`), `docs/mobile-architecture.png`
- Several people on one machine - each with their own `/Home`, built from capabilities - agreed 30 November, not built: `docs/multiuser.md`, `docs/multiuser.html`, `docs/multiuser-architecture.png`
- Automations - tasks run on a trigger, and every application scriptable by its controls' names - A1 to A6 built: `docs/automations.md`, `docs/automations.html`, `docs/automations-architecture.png`
- Packages - every package from a server, installed, updated and removed with dependencies, APT's shape - P1 to P3 built, the window among them; P4, powers asked for, to be: `docs/packages.md`, `docs/packages.html`, `docs/packages-architecture.png`
- Bluetooth - keyboards and mice, the host stack, and the Bluetooth app - its feature set and architecture, the window, the diagram - B1, B2 and B4 built, B3 waiting on the T14, the rest to be: `docs/bluetooth.md`, `docs/bluetooth.html`, `docs/bluetooth-architecture.png`
- Mail's HTML on WebKit - one WebKit image JetSki and Mail share, the WebKit Kit as one door, held pictures - agreed, W1 and W2 built, and W4's first half: `docs/mailweb.md`, `docs/mailweb.html`, `docs/mailweb-architecture.png`
- Kosmos updating itself - the system as a signed package, two places on the stick, back to the last one that worked - designed 30 December 2026, for Release 1, not built: `docs/selfupdate.md`
- The disk encrypted - `/Home` under AES-256-XTS, one password at the start, a recovery key, a disk in use changed over - designed 30 December 2026 and parked the next day, only the cipher built: `docs/encryption.md`, `docs/encryption.html`, `docs/encryption-architecture.png`
- The installer - Kosmos onto a machine's own disk, beside Windows or alone; its feature set and architecture, the window, the diagram - designed and agreed 29 November, I1 to I13 after the agreed queue: `docs/installer.md`, `docs/installer.html`, `docs/installer-architecture.png`
- Drives - what `/Drives` reads with, and NTFS by `libntfs-3g` in a server of its own - NTFS read built 28 November: `docs/drives.md`
- Writing to a stick - FAT and exFAT written, Eject, deleting there - designed 28 November for Diego to agree, not built: `docs/drivewrite.md`, `docs/drivewrite.html`, `docs/drivewrite-architecture.png`
- Kosmos Write as drawn: `docs/write.html`; its kits - the document, its file, pages, PDF - written before they were built, and built by 5 October: `docs/write.md`
- What a target is, and what a new machine costs: `docs/targets.md`
- **The Kosmos Human Interface Guidelines** - every window's header, menus, controls and words in one place, Tracker's one row the model, every command behind the three dots, the kit and the window manager drawing every standard piece - agreed 4 December 2026, and every mockup and application follows it: `docs/hig.md`, `docs/hig.html`
- Kosmos in other languages - a text file of sentences per application, the English sentence as the key, the kit translating labels by itself - agreed 31 December 2026, T1 and T2 for Release 1, built: `docs/languages.md`
- The UI in plain words - every window's labels, buttons and menus reviewed, eight rules, agreed 1 December 2026 and being built: `docs/uireview.md`
- UI kit and window manager: `docs/ui.md`
- The path pixels take: `docs/gfx.md`
- How a frame is composed, without the GPU and with it - who does each stage, and what it cost on the M700: `docs/composing.png`, drawn from `docs/composing.html`
- Measurement and regressions: `docs/testing.md`
- BeOS lineage: `docs/beos.md`
- Toolchain and build: `docs/setup.md`
- The first real machine, a ThinkPad T14: `docs/thinkpad.md`
- How a PC boots, and why the loader is Kosmos's own: `docs/boot.md`
- Threads in a process, written before they were built - steps 0 to 3 built, the rest in parts: `docs/threads.md`
- LuaJIT, measured against Lua 5.4 for Diego to decide: `docs/luajit.md`
- Android applications on Kosmos - Waydroid in the Linux sandbox, what it needs and what blocks it - agreed 29 November (route (a), Waydroid in a sandbox of its own), A1-A3 begun: `docs/android.md`
- The Android application - Android's screen in a window, Install APK, Applications, a launcher per Android application, on a sandbox screen kit shared with Linux - its feature set and architecture, the window, the diagram - agreed 11 December 2026, AA1-AA5 as recommended, not built: `docs/androidapp.md`, `docs/androidapp.html`, `docs/androidapp-architecture.png`
- Virtual machines and sandboxes - small operating systems for a task - explored for Diego to decide: `docs/virtualization.md`, drawn in `docs/sandboxes.html`; the Sandboxes application's feature set and architecture: `docs/sandboxes.md`, `docs/sandboxes-architecture.png`
- The Scheduler redesigned and a game mode, investigated for Diego to decide: `docs/scheduler.md`, drawn in `docs/scheduler.html`
- Xavier - an assistant answering in a window and aloud, on an LLM engine run here - agreed, X1 and X3 to X6 built, X2 under way: `docs/xavier.md`, drawn in `docs/xavier.html`, its architecture `docs/xavier-architecture.png`
- Xavier redesigned - one window for models on this computer and from Anthropic, OpenAI, OpenRouter or any address, keys in the keyring, cost shown, tools that ask first - the mockup agreed 27 December 2026, L1 to L4 for Release 1, built: `docs/xavierclient.md`, `docs/xavierclient.html`, `docs/xavierclient-architecture.png`
- Kosmos Cloud - one account for files, settings, passwords and photos on every computer and phone, encrypted before they leave, on a server anyone can run - its feature set and architecture, the windows, the diagram - designed and agreed 27 December 2026, after Release 1: `docs/cloud.md`, `docs/cloud.html`, `docs/cloud-architecture.png`
- The Playback Kit - a song's and a film's sound on a thread of its own, in the audio band - agreed and built: `docs/playback.md`, `docs/playback-architecture.png`
- Video and sound in JetSki - YouTube's player, MSE, a Media Kit of demuxers and decoders - agreed, M1 begun and M2 to M4 built: `docs/media.md`
- JetSki's POSIX layer inside the process, and the Storage Kit its files go through - agreed and built: `docs/w3.md`
- JavaScriptCore's JIT - the code pool mapped twice, written through one mapping and run from the other - step 1 (Baseline and DFG) built: `docs/jit.md`
- JavaScriptCore on Kosmos, JetSki's W4 - its source fetched, not committed - built, test262 counted (`make test262`): `docs/w4.md`
- JetSki W7 - a browser to use every day: WebKit2's processes, pages from the network, the window, then tabs and the rest - the order, being built: `docs/w7.md`
- The libraries WebCore stands on, JetSki's W5 - agreed, fetched, zlib as the one deflate; W5a to W5e built: `docs/w5.md`
- The Debug Kit - a function's name from an address, for a page that stopped and any crash - built: `docs/debug.md`
- Blocking in JetSki - adverts and trackers kept out on WebKit's own content blocker, the filter lists converted by a Lua library, third-party cookies refused - agreed on 16 November, B1 to B6 built: `docs/adblock.md`, `docs/adblock.html`, `docs/adblock-architecture.png`
- JetSki's private mode - a window that keeps nothing, and gives little away; its own process on a data store in memory, its network process not handed `/Home` - designed and agreed 27 November, P1 to P3 built: `docs/private.md`, `docs/private.html`, `docs/private-architecture.png`
- A firewall - who may reach this machine, and which programs may connect: `fwrules` in the network stack, `firewalld`, and the Firewall window - designed and agreed 26 December 2026, F1 to F3 built, what goes out (F4, F5) after Release 1: `docs/firewall.md`, `docs/firewall.html`, `docs/firewall-architecture.png`
- A VPN - WireGuard in `wgd`, a process the network stack routes through as a second interface; its feature set, the windows, the diagram - designed and agreed 28 November, V1 to V6 built: `docs/vpn.md`, `docs/vpn.html`, `docs/vpn-architecture.png`
- The review before 0.12.0 - eight batches, 205 findings, and Diego's seven decisions - done, 0.11.508 to 0.12.0: `docs/cleanup.md`, `docs/cleanup-findings.md`
- Network settings - Ethernet and the VPN turned off and on, DHCP or a typed address, the router and DNS per adapter, the link's speed - drawn and built 6 December 2026, Wi-Fi per network to be: `docs/netsettings.html`
- Every network adapter in one place, which is used first and which is in use - the mockup agreed 30 December 2026, for Release 1, to be built: `docs/netadapters.html`
- The Open and Save panel reworked - a sheet over the window, Tracker's file view shared, a preview, search, Recents and tags - the mockup agreed 6 December 2026, O1 to O10 to be built: `docs/openpanel.md`, `docs/openpanel.html`, `docs/openpanel-architecture.png`
- System Monitor redesigned - one sentence and one row a part, every page the same four parts, histograms of the last minute, details that open - agreed 29 December 2026, for Release 1: `docs/sysmonitor-redesign.md`, `docs/sysmonitor-redesign.html`
- Security - what holds, what is missing, and the attacks and hardening agreed for Release 1; what each program may reach, seen and changed in App Access: `docs/security.md`, `docs/security-architecture.png`, `docs/appaccess.html`
- Network Monitor - feature set, architecture, window, diagram - built (N1-N3), its window retired into System Monitor's Network page on 27 November (S9): `docs/netmonitor.md`, `docs/netmonitor.html`, `docs/netmonitor-architecture.png`
- Disk Monitor - built (D1-D3), its window retired into System Monitor's Disks page on 27 November (S9): `docs/diskmonitor.md`, `docs/diskmonitor.html`, `docs/diskmonitor-architecture.png`
- GPU Monitor - built (G2 the window, `testing.md` 18.665), its window retired into System Monitor's GPU page on 27 November (S9): `docs/gpumonitor.md`, `docs/gpumonitor.html`, `docs/gpumonitor-architecture.png`
- This Machine, redesigned - every device as a card - built (M1-M4): `docs/machine.md`, `docs/machine.html`, `docs/machine-architecture.png`
- Rendering modes - how the desktop is drawn, chosen in Preferences - R1 and R2 built, R3 with GPU composing: `docs/rendering.md`, `docs/rendering.html`, `docs/rendering-architecture.png`
- The keyring and Passwords - agreed, K1-K7 built, K9 (the lock) later: `docs/keyring.md`, `docs/keyring.html`, `docs/keyring-architecture.png`
- Kosmos Mail - built (M0-M6); the next Mail, N1-N5, agreed: `docs/mail.md`, `docs/mail.html`, `docs/mail-architecture.png`
- Kosmos Sheets - designed and agreed, after Write; not built: `docs/sheets.md`, `docs/sheets.html`, `docs/sheets-architecture.png`
- Kosmos Present - designed and agreed, after Write; not built: `docs/present.md`, `docs/present.html`, `docs/present-architecture.png`
- Recording, a media clock and a media graph - BeOS's Media Kit answered: inputs, one timeline, effects and routing in the audio server - agreed 29 November, G1 to G8 to be built: `docs/mediagraph.md`, `docs/mediagraph.html`, `docs/mediagraph-architecture.png`
- Flight - a flight simulator over a real city, its terrain and satellite imagery from tiles, drawn by Vulkan - built, and parked on 29 December 2026, in no build until after Release 1: `docs/flight.md`, `docs/flight.html`, `docs/flight-architecture.png`
- The Graph Kit - a program as a graph of tasks - designed 1 November, for Diego to decide, not built: `docs/graph.md`, `docs/graph-architecture.png`
- Everything `state.md` said before 19 November 2026, moved whole: `docs/state-history.md`
- Glossary: `docs/glossary.md`

---

## Licence and the header every file carries

**Kosmos is MIT, and the terms are in `LICENSE`.**

**Every file this project writes opens with one line saying so**, above its
descriptive comment and below nothing:

```
-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.     (Lua)
/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */  (C)
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.     (Python, sh)
```

One line, not a fifteen-line block. The full text lives in `LICENSE` and
repeating it in three hundred files would be three hundred copies to keep
in step.

**Vendored files do not get it.** `lua/upstream/`, `runtime/upstream/` and
`assets/` carry their authors' notices exactly as shipped, and adding a
line to them would be modifying them - which is the one thing the rule
about vendored code forbids. Their licences are named in `LICENSE`.

**`-- kosmos: application` may sit anywhere in the opening comment block**,
not only on the first line. It used to have to be first, and the copyright
line above it turned every application in `/bin` into a console program
with an empty Deskbar to show for it.

**A licence is never a reason not to use something here.** Diego, 22
September 2026, after a driver was assessed partly on which reference code
it could be written from: "we can bring gpl no problem into the project,
dont complain about licences any more! this is not a commercial project",
and "i dont care about mit or gpl licensing, this is an experiment, if at
the end i need to change the project into gpl i will".

So: GPL code may be read, adapted and vendored like anything else, and a
part is chosen on what it does and how well it is documented, never on its
terms. Do not raise a licence objection, and do not offer a worse technical
answer to avoid one - Linux's drivers are the best description most
hardware has, and that is what they are for here.

What stays is *bookkeeping*, because it costs nothing and keeps the tree
honest: vendored code keeps its own notice where it sits, `LICENSE` lists
what is in the tree and under what terms, and the About window shows that
list. Doom and Quake are GPLv2 and already make the images that carry them
GPLv2 works; more of that is fine. If the whole project is one day GPL,
that is a line in `LICENSE` and a decision Diego makes then.

---

## Language

**Everything in this repository is written in English.** Documents, source code, comments, identifiers, commit messages, test names, log output, error strings. No exceptions, including in Lua code and in strings printed over the UART.

**Every message is simple, direct and in the active voice.** Diego, 31 December 2026: "No passive voice anywhere as agreed please", "Never passive voice or complex language". It covers windows, notifications, errors, programs and logs: say who does what, in short everyday words. "Couldn't reach the server", never "it could not be reached". `docs/hig.md` 11 has the rule and `tools/test_voice.py` fails a passive message.

**Code is brief and comments are plain.** Diego, 7 December 2026: "code written must follow brevity, human readable and indentation good practices", and comments "concise, short, to the point, and nothing fancy and artistic". A comment says what the code does and what it returns, in full sentences with normal word order, usually one to three lines. No history, dates, quotes or arguments in the source: those belong in `docs/`. No clauses chained with colons and dashes. For example, `futex_timed_out` in `kernel/futex.c`:

```c
/*
 * Removes a timed-out or killed waiter from its bucket and sets
 * SYS_TIMED_OUT. Returns false if a waker already took it, or if the
 * thread is not waiting on a futex.
 */
```

**All new code follows this** (Diego, the same day: "I want clean and human readable code", "no unnecessary code or comments"). No dead code, no duplicated logic, no comment that repeats what the code already says.

Most of the tree was written before this rule. Comments are brought to it as files are touched.

---

## Build

```
make qemu        # the AArch64 system, built and run under QEMU virt, in a window
make fast        # the same, on this Mac's own cores (hvf); 4-14x
make serial      # the same, serial only, no window
make FB=1280x800 qemu    # the same, at that display size
make FULL=0 qemu         # the lean image: no FFmpeg, no C Kit, no wallpapers, no filter lists
make MEGA=1 qemu         # the same as FULL now; kept for the stick's command
make x86         # the x86-64 system, built and run under QEMU q35
make x86-build   # the same, built only
make MEGA=1 x86-usb-image    # a stick for a PC, /Home from ~/Kosmos/home (How to work here)
make netboot     # what a boot server hands the M700
make apps        # installed applications' images: Doom, Quake, SNES, JSC; JetSki with ARCH=x86_64
make install-apps        # the AArch64 ones into the QEMU disk's /Home/Apps
make test        # the suites what changed reaches, side by side; 0 or 1
make test ALL=1  # every suite, whatever changed, as make prepush does
make test ONLY=x86-jetski,host     # only these suites
make prepush     # every suite, a MEGA link and make shot - before every push
make screenshot  # boot, screendump, and check the picture QEMU scans out
make bench       # the benchmarks, under -icount
make debug       # QEMU with a gdbserver on :1234
make clean
```

**`make qemu` is the whole system, at 1920x1080**: the network, every
demo, FFmpeg's decoders, the wallpapers - and `make x86` is the same
`FULL=1` system for x86-64. The thing to do with an operating system you are building is use it, and a
build that leaves half of it out tells you about half of it. `FULL=0` gives
the lean image; `make test` and `make bench` build their own and are
unaffected, because a suite's value is being quick enough to run without
thinking about it.

**The browser is not in the image, and not on AArch64 at all.** This said
"the browser" was in `make qemu`, and that stopped being true when the old
browser's application went in 0.11.461: JetSki is WebKit, an image of its
own, built for x86-64 only while AArch64's suites wait, and installed on the
disk as `/Home/System/Apps/JetSki`, seen as `/Kosmos/Apps/JetSki`, with
`webkit.elf` in `/Home/System/WebKit` (`tools/installed.py`). Mail draws a
message's HTML in that same image, `-- kosmos: image webkit optional`, and
shows its text with an Install WebKit button where the image is not on the
disk (`docs/mailweb.md`). NetSurf, which Mail drew HTML with until 6
December 2026, is gone from the tree, and with it the `WEB` switch: a
`FULL=1` image differs from `FULL=0` by the C Kit, the wallpapers, the
filter lists and the book, and builds in `build/user-<arch>-full`.

Doom, Quake and the Super Nintendo are not in it either: each is an
application installed in `/Home/Apps` with an image of its own - `doom.elf`,
`quake.elf`, `snes.elf` - which `make apps` links, a stick carries and `make
install-apps` puts on the QEMU disk (`docs/elf.md` step 5). Nothing here is
linked dynamically, so `doom.elf` and `quake.elf` are the GPL works, and
what the system's image carries is in `LICENSE`, which the About window
shows.

Toolchain: `aarch64-elf-gcc` and `x86_64-elf-gcc` (Homebrew, GCC 16.2), clang for C++, `qemu-system-aarch64` and `qemu-system-x86_64`.

Mandatory flags, not to be changed without discussion:

```
-std=c11 -ffreestanding -nostdlib -nostartfiles
-Wall -Wextra -Werror -fno-common -fno-strict-aliasing
-mgeneral-regs-only
```

`-mgeneral-regs-only` is there because **the kernel may not touch an FP or SIMD register at all**, and the flag turns that from a promise into a compile error. If something in the kernel needs a float, it is badly designed.

That rule is what makes lazy FP save possible. The registers are not saved by the context switch: the switch disarms them (`CPACR_EL1.FPEN`) and the first floating-point instruction after it traps, at which point `arch/aarch64/fp.c` writes the previous owner's registers into its context and reads the new owner's back. A thread that never touches FP - which is every kernel thread, precisely because of this flag - never faults and never pays. `context_switch` is 29.9% faster for it and `ipc_roundtrip` 16.2%, against one extra comparison on every exception.

The two exceptions at EL1 are `setjmp` and `longjmp`, which save and restore `d8`-`d15` because AAPCS64 makes them callee-saved. They trap and are served like anything else, which is why the trap is armed for both privilege levels rather than EL0 alone.

---

## Principles

**This is a learning project, and these are principles rather than laws.**
They are the positions this system has taken and the reasons it took them,
and they are load-bearing: most of what makes Kosmos interesting follows
from them, and the temptation to break one is usually the moment before
learning why it was there.

So the bar for departing from one is not "never". It is: say which principle
is in the way, say what it is costing, and decide it deliberately. What is
not allowed is drift — quietly working around a principle, or violating one
without noticing.

And a principle that turns out to be wrong gets *changed*, here, with the
reasoning recorded. That has already happened more than once. What must not
happen is a principle that is still written down and no longer true.

Practically, for me: do not answer a proposal by citing one of these as
though it settled the matter. Say what the principle is protecting and
whether that applies here. If it does not, say so.

**No heap for kernel objects.** The kernel allocates *pages* - `pmm` hands
them out for processes, shared regions, page tables and the framebuffer - but
its own objects, the threads, processes, endpoints and interrupt claims, live
in pools and never in a `kmalloc`. What that buys, and it is the whole of the
principle: taking a slot is bounded time and cannot fragment; running out is
a clean refusal at the syscall rather than a failure halfway through an
operation with locks held; and no process can make the kernel consume
unbounded memory of its own.

**This used to read "no dynamic allocator in the kernel ... no `malloc` or
equivalent", and that was never quite true.** `design.md` listed a physical
page allocator among the kernel's responsibilities five lines after saying
there was none. Diego asked the question that exposed it, and the correction
is recorded rather than quietly made.

**The sizes of the pools are not part of the principle.** They were compiled
in because the first machine was a 512 MB QEMU guest, and every one of them is
a number that a 16 GB laptop, or a 4K screen, outgrows - and several have bitten:
spawning failed at twenty-six processes, Quake met a 32 MB cap on a region, the
Super Nintendo a 48 MB cap on what a process maps, and a PDF viewer ran out of
capabilities at sixteen.

**So the pools grow, as Linux's and Haiku's do, and are never freed.** Diego,
19 September 2026: "Let's make sure we don't have caps on thread count, process
count or else like we had in the past", and "We should be able to grow as needed
on processes and threads just like beos or Linux". This said they were to be
carved once at boot and never grown, and that was one way to keep the
properties above, not the only one. A pool grows by a slab of slots - pages
from `pmm` - when it is full, and never gives a slab back, so every property
holds: claiming a slot is a scan or one slab, which is bounded; nothing is freed,
so nothing fragments; running out is still a refusal at the syscall; and the
ceiling a pool grows to is derived from the machine's memory, which is the one
thing that keeps a process from making the kernel consume without bound. That
is Linux's shape too: `threads-max` is computed from RAM at boot. **No limit
is per process**: one program may have as many threads as the machine can hold.
`docs/threads.md` has the steps.

**The kernel does not know what a file is.** Threads, address spaces, IPC, capabilities. Nothing else. No networking, no graphics, no filesystem, and no Lua inside it.

**The kernel stays small, and 10k lines of code is the smoke alarm — not the rule.** The rules are the two above it: the kernel knows about threads, address spaces, IPC and capabilities and nothing else, and it has no allocator. Those are what must hold. The line count is a symptom worth watching, and `make size` reports it (code only; this codebase is more than half comments on purpose, and a budget that counted them would ask for worse code in order to satisfy itself).

If the number goes up because something crept in that does not belong, the answer is to take that thing out — and it would have been wrong at any size. If it goes up because what legitimately belongs there needed more code, that is not a problem to solve. **Do not move a thing out of the kernel to satisfy a number.** Move it out because it does not belong.

**Compatibility inside a process yes, at system level never.** A libc that lives in the app's address space and whose I/O functions resolve against that process's namespace is fine and necessary. What is forbidden is a POSIX personality: `fork`, `exec`, signals, a path tree reachable without a namespace, descriptors that cross from one process to another, `ioctl`, or authority a process has without being handed it. If a port asks for one of those, patch the port. Detail: `errno` is per-process, never global. See `docs/design.md` §17.

**The POSIX *names* are allowed inside a process, for ported code** (Diego, 11 November 2026, for JetSki's W3: "Amend the principle"). This list used to read `fork`, `exec`, `signal`, `pipe`, `socket`, `select`, `ioctl`, `unistd.h`, global file descriptors - forbidding the names along with the four assumptions behind them. A process-private `socket()` on the Network Kit, a descriptor table private to one process whose `open` resolves against its own namespace, `read`, `write`, `poll`, pthreads and `mmap` bring none of the four (`design.md` §17.1): no global tree, no ambient authority, no `fork`, no signals. What stays forbidden is exactly those four, and anything that lets a descriptor or a path reach past the process. **The guard against POSIX becoming the easy path** - Haiku's fate, §17.1 - is where it lives: `runtime/posix/`, linked by ported code, and never included by Kosmos's own kits, servers and applications, which speak the Kosmos protocol.

**Control by message, data by shared memory.** A message says *what to do*;
a region holds *what to do it to*. **A stream of data never travels as a
message payload** - not audio periods, not video frames, not packets, not
disk blocks.

The test is the rate: **if it recurs because the hardware says so - a frame,
a period, a packet, a block - the bytes live in a region and the message
carries only where and how much.** One-shot payloads are fine and always
were: a `getattr` reply, a keystroke, a line of text. Those happen because
somebody asked, not because a clock came round.

This was learned the expensive way and the evidence is in the tree twice
over. The window manager takes a *shared surface* from an application and
the message says "buffer 2 is live" - which is why `cube3d` holds 60 frames
a second. The audio server took a 1024-byte period *as a message payload*
172 times a second, which meant a Lua string allocated on each side of every
one: 340 KB a second of garbage manufactured inside a 5.8 ms deadline, with
`gc_pause_max` at 1.25 ms. It played, and it jittered, and no amount of
scheduling fixed it because the collector was in the audio path by
construction.

It happened because `MSG_BYTES` is 2048 and a period is 1024. **It fit.**
Fitting is not a reason - it is the trap, and the rule exists so that the
next subsystem does not walk into it.

This is the same law BeOS and QNX both arrived at. BeOS's media server is a
matchmaker: once two nodes are connected the buffers live in a shared
`BBufferGroup` and what passes between them is a buffer id and a timestamp,
with the server out of the loop entirely. QNX's `io-audio` puts samples in
shared memory and sends only control. Neither of them is a system that could
afford to be sentimental about it.

What the rule costs, and it is real: a region is harder to reason about than
a message. Messages are copied and therefore safe; a region is two processes
looking at the same bytes. So the discipline that comes with it is
**single-producer, single-consumer rings with indices** - one side only
writes, one side only reads, nobody takes a lock, and the indices are the
only thing both touch. Anything that wants more than that wants a message.

**Two clocks, and which one a number is belongs in its name.** The counter
(`sys.ticks()`, CNTPCT_EL0 / the TSC) is for *measuring* - how long
something took. Scheduler ticks, at `TICK_HZ`, are for *waiting* - every
timeout in the system. They differ by a quarter of a million on one board,
by ninety-six thousand on the same board run natively, and by four million
on the other, so **there is no ratio to keep in your head**.

Inside a function this is safe, and the reason is visible: every correct
piece of counter arithmetic here reads `counter_hz` from `/Devices/cpu` three
lines above the sum. **A number mailed to another process arrives naked**,
and that is where it has gone wrong twice - the window manager's `wait` in
0.9.1, `NET_OP_RESOLVE`'s `ticks` in 0.9.6, the second one *after* the
first was fixed and in a field that predated the fix. Both were silent: too
large is no timeout at all and looks perfect, too small looks like the
network is broken.

So a field that crosses a boundary is `wait_ticks`, never `ticks`, and the
conversion lives in exactly one function per side of it - `thread_deadline_in`
in the kernel, `in_counter` in the network stack. `architecture.md` §5 has
the whole account, including where this is going: one clock, a one-shot
timer, and nanoseconds at the boundary, at which point the rule stops
needing to exist.

**And the cheaper half of the lesson: an operation with one caller is
untested.** Both bugs survived because the single caller and the single
reader agreed on something wrong, so nothing could contradict either. `host`
is thirty lines and found one of them the afternoon it was written.

**MMIO only through `mmio_read32` / `mmio_write32`.** They carry the barriers inside. No loose `volatile`.

**No precompiled Lua bytecode.** Source only. The bytecode loader verifies nothing and gives arbitrary execution.

**A server receives exactly what it expects, not whatever somebody put in a
table.** It is a system component: the thing on the other side of that
message has to stay correct when the caller is wrong, out of date, or
hostile, and it does not get to assume otherwise.

So a boundary is an agreement rather than a conversation. Inside a program a
Lua table is exactly right - adding a field costs nothing and nobody has to
be told. Crossing into the system, what crosses is a *declared shape*: fixed
fields, fixed sizes, in a header both sides compile against.
`user/include/audioproto.h` is the first of them.

**This is the same argument as capabilities, one layer up.** A capability
means you cannot *name* what you were not handed. A struct means you cannot
*say* what the protocol has no field for. Both replace a server checking
what arrived with a shape that could not have arrived wrong, which is the
difference between a system that validates and one that is correct by
construction.

A table lets a caller send any shape at all - an extra key, a wrong type, a
nested table, a megabyte of string - and every one of those is something the
server must think about. A 48-byte struct means most of them cannot be
expressed, so the wire refuses them and the server never has to.

What it costs is real and is not hidden: adding a field means editing a
header and rebuilding both sides, and an error is a number with the sentence
composed by whoever shows it to a person. **Every system server speaks this
way now**: `/Devices/audio` first, and `/Home` last, on 29 September
(`diskproto.h`, `docs/diskfs.md` step 3), each moved and lived with before
the next was started. What still takes tables is an application's own name
in `/Running`, which is a program rather than a server.

**And an installed application carries its own copy of the runtime**, the
namespace included (`docs/elf.md` step 5), so it speaks the protocols of the
build that linked it: when one changes, `doom.elf` and the rest have to be
built again. The stick and the gate do; a QEMU disk filled by `make
install-apps` needs that run again - on 29 September a stale `doom.elf`
spoke tables to a `/Home` that had stopped taking them.

**Capabilities by index, never global IDs.** A syscall takes an index into the process's table. If a design needs to name something globally, the design is wrong.

**Responsiveness is a design goal, not a later optimisation.** Kosmos is a
reimagining of BeOS for machines that exist now - the same bet that a
desktop should feel instant - with what has been learned since, and it is
free to take good ideas from anywhere because it owes compatibility to
nothing. It is not POSIX and never will be, so it inherits none of POSIX's
scheduling vocabulary and none of its constraints.

The scheduler is where that shows first. **Strict priority bands with
immediate preemption**, borrowed from QNX, which is a microkernel of the
same shape and a real-time system - and real-time does not mean fast, it
means *bounded*: the highest-priority ready thread starts within a known
worst case, every time. Two of its ideas are worth having here and cost
almost nothing:

- A thread that becomes ready and outranks the running one takes the CPU at
  the next exception, not when a quantum expires. Waking used to only
  enqueue, so an input event could sit behind a compute-bound thread for a
  hundred milliseconds.
- The quantum is a variable that can be changed and measured, not a constant
  compiled in and never questioned.

Not borrowed: 256 priority levels, where seven say everything this system has
to say (IDLE, LOW, NORMAL, GAME, DISPLAY, AUDIO, INPUT, in `kernel/sched.h`), and hard guarantees, which would mean bounding every kernel
operation. Kosmos wants a desktop that feels alive, not an airbag that fires
in time.

**Nothing waits on hardware, and nothing on the desktop waits on a server**
(2 October 2026; Diego: "all that needs to be programmed async so it does
not wait or hang waiting for network or anything"). A call blocks until it
is answered, so a server that waits stops everyone behind it. On the M700
the Intel card's driver waited for an I219 that never sent, the network
stack waited on the driver, and the Deskbar - asking the stack on every
repaint - drew nothing for 23 seconds (`testing.md` 18.345). So: a driver
hands its hardware work and collects the result when the hardware says,
never inside a request; a server that must wait holds the caller's reply
and goes on answering others; a window draws what it has already heard and
asks on its own clock, never in a repaint or a click; and no loop sleeps
for nought while it waits for a time. `design.md` §2 has the rule and
`roadmap.md` what is left of it.

**Sound is above every program** (28 September 2026; Diego: "audio should be
prioritized", "and not be jerky under heavy load"). The sixth band is
AUDIO, between the compositor's and the input reader's. A thread enters it
by asking, only if its process was granted it - `kosmos: needs audio` - and
a thread there that runs longer than a full ring takes to play without
sleeping drops back until it next sleeps. That budget is what makes a band
above the desktop safe: the audio server had been kept below it because a
thread that high is harmless only while it blocks, and nothing enforced
that it did. Under spinners holding every core in the display band,
Groove's sound thread was never away longer than 14 ms, inside the 23 ms
the device holds; out of the band it was away 428 ms (`testing.md`
18.263) - and only that, because a turn's end handed a higher band's core
to a lower one, which is fixed: strict priority now holds when a quantum
runs out too, and a sound thread is born in its band (18.268).

**The kernel is SMP-aware, and the machine boots four processors.** Each one
installs its own exception vector, wakes its own GIC redistributor, arms its
own generic timer, claims its own `struct percpu` through `TPIDR_EL1`, adopts
its own idle thread and runs its own runqueue. On x86-64 the same happens
through `INIT` and `STARTUP` IPIs, a real-mode trampoline under 1 MB, the
`GS` base with `swapgs`, a local APIC timer per core, and a TLB shootdown the
hardware does not broadcast for it. `docs/smp.md` is the map of what exists
and what is left.

**New threads spread across every processor that arrived, by default.**
Each is homed on the least busy core when it is created, and moves only
when asked (`thread_move`, below).
`opt/kosmos/smp=N` narrows that - `make SMPWORK=1 qemu`, or the word in a
stick's `\boot\kosmos.cmdline` (`make usb KOSMOS_ARGS=...`) - and `=1` homes
everything on core zero again, for
when something breaks; it cannot widen past what arrived.
`thread_create_on(cpu, ...)` still crosses a core deliberately, and the
guest suite pins itself to core zero and crosses only that way.

**Work spreads.** Six compute-bound processes on four processors read 100%
on every core. Getting there took two fixes and neither was placement, which
measured correct all along: `thread_tick` returned before `policy->tick` on
every core but zero, so only core zero preempted on a quantum; and
`thread_wake` compared against the *waking* core's `current` and set the
*waking* core's `preempt_pending`, so a cross-core wake never preempted the
target. `docs/smp.md` has both, and the three plausible explanations that
were ruled out by experiment before them.

**It was off by default for months, and what held it there was a series of
faults rather than an opinion**: unlocked drivers, then the preemption path,
then under `SMPWORK=4` a display harness whose editor phase never came back
- `ipc_call` woke a receiver before joining the reply queue, so a receiver
on another core could answer first and have its reply refused - and on x86
no TLB shootdown. With those fixed the ThinkPad ran its desktop spread
across all eight of its processors with a smooth pointer, and placement
became the default in 0.10.22.

**This paragraph said the opposite for two years, and the correction is
worth keeping.** It claimed the code was "written SMP-ready: no loose mutable
globals, `TPIDR_EL1` as the pointer to a per-CPU struct, a per-CPU runqueue
even with one CPU", and none of the three was ever true. `TPIDR_EL1` had
never appeared in `arch/` or `kernel/`; there was no per-CPU struct; the
runqueue was `head[]` and `tail[]` at file scope; and there was not a lock or
an atomic anywhere.

**It was an intention written in the present tense**, in the commit that set
up the repository, before there was a kernel to describe - and nothing ever
went back to it. The rule below about a principle that stops being true fires
when something *changes*; this never changed, so nothing tripped. Code has
`make test`. Prose has nobody, and this file is read as fact.

Half of it is true now because somebody wrote it, seven months later, as a
piece of work with a document and a suite behind it - which is the difference
between an intention and a fact.

**Two rules the kernel now runs under, and both are load-bearing:**

- **Every lock masks interrupts.** There is no second flavour. The
  structures worth locking are reached from both a syscall and an interrupt
  handler, so a lock held with interrupts on is a self-deadlock waiting for
  a tick. A critical section is therefore short, always.
- **A thread has a home, and moves only when asked, as it blocks.** One
  runqueue per processor, a thread assigned to one when it is created. That
  is what lets IPC release its lock before the context switch rather than
  handing it to the next thread. It said "does not migrate" until 14
  October 2026, when game mode's core of its own needed one move (Diego:
  yes to "allow Nebula to move a sleeping thread to another home"): a move
  is asked for (`thread_move`) and taken up only by the thread itself as it
  blocks, on its own core, its FP registers handed back first; and a thread
  is `on_cpu` until the next thread on its old core has arrived, which the
  waker of a moved thread waits for - the waker, never a switch, or two
  switches can wait for each other (`testing.md` 18.612). Balancing or work
  stealing would still have to revisit all of it.

**No hardware addresses outside `hal/`.** Not one.

**Upstream Lua is not modified.** It lives in `lua/upstream/` exactly as shipped. What a freestanding build needs is `lua/kosmos/kosmos_lua.h`, forced in front of every Lua translation unit with `-include`: every hook it sets is guarded upstream by `#if !defined`, so arriving first is enough. This said changes "go in `lua/patches/` and are applied during the build"; there is no such directory and nothing has ever needed one.

**Vendored data is not modified either, and carries its licence.** `assets/fonts/` holds the BDF the font's author ships, byte for byte, next to that font's licence text; `tools/bdf2c.py` converts it during the build. The rule is the same one `lua/upstream/` follows: what is in the tree should be what the author released, and everything done to it should be a build step somebody can read. Anything vendored records its licence beside it, and the generated file repeats the notice.

---

## app or program

- **program**: console-based. Prints, reads lines, run by name at the prompt,
  or by its file (`./hello.lua`).
- **app**: graphical. Opens a window, driven with the pointer, listed in the
  Deskbar, and marked `-- kosmos: application` in its opening comment.

Graphical is the intended way to use this system. "Let us build an app"
means a window, every time.

---

## Language split

**C is what runs on behalf of another process. Lua is what runs for a
person.**

- **C:** the kernel, `arch/`, `hal/`, drivers, **servers**, kits. Plus the
  Lua interpreter, the `lua_State` allocator, the syscall bindings, the
  minimal libc and the table serialiser.
- **Lua:** applications, programs, and the libraries they use.

The line is a *layer*, and that is the point of it. It used to be a
judgement - "any server on the frame or the packet path" - and a judgement
has to be made again at every new subsystem by somebody who remembers to
make it.

**Nobody remembered, and the audio server is what it cost.** It sits on the
period path, which is the frame path with a different clock, and the rule
named two paths so a third went unnoticed. Written in Lua, it then produced
in one day: a spin, because `return true` was wrong in a way nothing could
catch; two Lua strings allocated per period inside a 5.8 ms deadline, which
is what the shared-ring refactor exists to undo; no way to print a
diagnostic, because a server is spawned with one capability; and no way to
read the counter frequency, because it has no namespace to read `/dev/cpu`
from. Every one of those is a consequence of being a Lua process rather than
of anything the audio server was trying to do.

**A rule that requires you to recognise a third case will miss the fourth.**
So the layer decides, and the reason travels with it: if something else's
correctness or timing depends on you, you do not get a garbage collector.

**The namespace is not one of them, and calling it a server was an error
this file made for a long time.** `glossary.md` is exact - *a kit is code you
run; a server is someone you ask* - and `new_namespace` is run, in the
caller's own process, five separate times. It has no endpoint and no thread.
Nobody asks it anything. It is a **kit**, it is Lua, and it is already on the
right side of the line; moving it to C would be moving it to the wrong one.

Worth recording rather than quietly corrected, because the mislabel did
work: it appeared in this file as "the policy servers - the namespace, init
and supervision, the `/app` registry", and an argument for converting four
thousand lines was built on top of it before anybody looked at what
`new_namespace` actually is. A name in a document is a claim, and this one
went unchecked for months.

**What the move does cost, because it is not free.** The servers that hold
policy rather than a deadline - `binfs`, `appfs`, `devices` - are paths,
names and tables, and that is precisely where C buys the least and risks the
most. A Lua server cannot have a buffer overflow; the blast radius
is identical either way, since both are EL0 processes behind an address
space, but one of those bugs is a stack trace and the other is an evening.
That argument was right when it was written and it has not stopped being
right. What changed is that it was being used to justify a *judgement* about
which servers, and the judgement is what failed.

Two things make the move survivable that did not hold before: messages are
fixed-size and the serialiser is already C, so string handling here has a
bounded shape rather than an open one; and hot reload has since been removed
outright, so the old objection to a C server is gone.

**They have all moved, one at a time, and the order was the point.** Audio
first, because it is on a deadline and it is what proved the point; then the
small ones - `devices`, `appfs` - where the protocol convention got its
second try while it was still cheap to find it wrong; then `binfs` and
`libfs`; then `console`, which needed a kit because a terminal implements the
same ABI; then `ramfs`, which cost hot reload.

**Living with each before starting the next is what found the bugs**, and
every one of them was a thing no amount of reading would have shown: a reply
that dropped the pointer's range, a share that did not carry its protocol,
five servers that had quietly stopped naming themselves, and a `/ramfs` that
had always stored Lua values rather than bytes.

**`diskfs` was the last, and it was on the byte path.** It is C since 29
September (`user/servers/diskfs.c`, `docs/diskfs.md` step 3); what follows is
why it was last and what moving it had to keep. Its core was
`kfs.lua`, which runs on the host *and* the guest, and that is what lets
`make test` check the filesystem format and the journal's power-loss window
without booting a machine - at an exact instant a SIGKILL aimed at a running
QEMU hits only by luck. This paragraph used to say leave it alone for that.
**Diego changed it on 14 September 2026**: "it's bad to have a nicely
designed and modular system if it's slow and unusable", and "if you need to
take the filesystem from lua to c do it". Every block `kfs` reads is a Lua
string, and a write over a megabyte is refused, so a file's bytes are exactly
the loop over bytes this section says belongs in C. **It moves when Disk
Benchmark says that is where the time is**, and the host testing goes with
it rather than being given up: a C core compiles on the Mac as
`fat_decode.c` does. **It said so on 29 September** - about 45% of a random
read the round trip, 38% the path walked twice in Lua (`testing.md` 18.273) -
and the move is `docs/diskfs.md`: the format is in `user/servers/kfs.c`,
held by the same 87 checks and to `kfs.lua` block for block, and the server
follows it.

**The argument for C is jitter, not speed.** Structure-shaped code in Lua
costs about 2%, measured, which is nothing. What decides a server is
`gc_pause_max`: about 1.25 ms, arriving when the collector chooses. A frame
is 16 ms. No amount of optimising the Lua removes that, and responsiveness is
a promise about the worst case rather than the average.

**Hot reload is gone, and "gone" is the word.** It was real - M5 proved it,
with a server's code replaced while a client was mid-conversation with it -
and it was first demoted below speed, on the grounds that a C server cannot
be reloaded because there is no dynamic linking.

Then the disagreement stopped happening, because the servers ran out. Seven
moved to C and `ramfs` was the last one that could be reloaded. It was
converted in September 2026 knowing the price: `ROLE_RELOAD` deleted, and
`help("demos")`'s watchable reload with it.

**Do not describe this as a tiebreaker any more.** `fs.reload` does not
exist, and nothing in the running system can have its code replaced.
`design.md` §10 is the record. `serve`, the Lua loop that kept a server's
state and behaviour apart, went with the last Lua server. What survives is
level 2, where a supervisor restarts a server that *died*, which never
depended on the language anything was written in.

**What keeps a policy server in Lua, then, is the shape of its bug.** A Lua
server cannot have a buffer overflow. The blast radius is identical either
way - both are EL0 processes behind an address space, and neither can touch
another - but one of those bugs is a stack trace and the other is an evening.
So C is for a server whose hot loop is *small and bounded*: a scanner, a
blitter, a packet path. Four thousand lines of policy rewritten in C would be
string handling and table lookups, which is where overflows live and where C
buys nothing.

**The window manager was the open case. It has been measured, and the answer
is no.** Its pixel work is already C; its Lua half is layout, focus, damage
and event routing. `frames`, on two windows going from idle to animating:

```
composing            84.7%      already C, 42 ns a pixel
application requests 10.2%
answering polls       3.5%
keys / pointer / reaping ~1.3%
```

**About a ninth of a busy pass**, against seven eighths in pixels that are
already C. Rewriting it would be four figures of lines for a fraction of a
ninth, and the profile is what says so rather than anyone's opinion.

**The same profile found the thing that was actually worth fixing**, and it
was not the language. `frames` also reports what each stage *allocates*, and
the desktop was making 4.2 KB of garbage a pass - 254 KB a second - of which
3.63 KB was `wait_input`, the call it makes every pass whether or not
anything happened. Composing allocated 0.02 KB.

It was the marshalling. A console request is 1036 bytes and a reply about
1400, and going through `sys.call_raw` meant a Lua string for each plus five
tables, sixty times a second - so moving the console to a declared struct had
taken the collector out of the *server* and put it into every client on the
frame path. `con.wait` now does the whole exchange in C into a reused table:
**0.6 KB a pass, one collection instead of four, and the worst collecting
pass down from 5.75 ms to 1.40 ms against a 16 ms frame.**

The lesson generalises and is why this is written down: **when a Lua process
is on a deadline, ask what it allocates before asking what language it is.**
The language question was worth about a ninth; the allocation question was
worth four times the worst-case pause.

`docs/glossary.md` defines what a server, a kit, a library, a program, an app
and a tool each are, and the distinction that does the most work: **a kit is
code you run, a server is someone you ask.**

**Do not push things down to C "because it is faster" without a profile that justifies it.** Without a number you cannot tell whether you bought anything, and structure-shaped Lua costs about 2% - 2% of nothing is nothing.

**The question that decides is: is it a loop over bytes, or does it sit where a collector pause would be felt?** If neither, C buys about 2% and the answer is no.

Reload used to be the other half of this, and is not any more - there is nothing left to reload. What replaced it as the cost of C is the shape of the bug: a Lua module cannot have a buffer overflow, and 2% is not worth an evening with a debugger. That argument still says yes to a scanner, a blitter and a Huffman decoder, and no to four thousand lines of paths and table lookups.

The legitimate exception is pixel loops: never in Lua. Lua decides what gets drawn and where, the loop happens inside a surface, in C.

**And in C, a loop over pixels, samples or bytes is written for the vector unit where it can be.** Diego, 29 September 2026: "Make sure we use simd vector arithmetic when possible in all you code". GCC's own vector types (`uint32_t __attribute__((vector_size(16 or 32)))`), one source the compiler turns into NEON and SSE2, as `gfx.c`'s blend and `pack.c` are written - with the scalar loop kept as the tail and as the reference a host test holds the vector one to, natively and through Rosetta (`tools/test_pack.c`, `tools/test_yuv.c`), and the speed measured on real cores, never under TCG. **The kernel is the exception and stays one**: `-mgeneral-regs-only` is what lazy FP save stands on (roadmap 6zv asks whether that still earns its place).

**Encryption is C, all of it** - Diego, the same night: "shouldnt we write all encryption in c instead of lua?". It lives in the Crypto Kit (`user/kits/crypto/`, `/Kosmos/Kits/crypto`), every primitive held to its specification's vectors by `tools/test_crypto.c`, and a program in Lua is handed the operation and never the arithmetic. A cipher is a loop over bits, and the one kind of code whose mistakes are silent.

**Those C libraries are kits**, and they are reached through the namespace: `use("/Kosmos/Kits/pdf")` gets a table the runtime built, exactly as `use("/Kosmos/Libraries/ui.lua")` gets one a Lua file returned. The caller writes the same line either way, because which language something is written in is not a fact its user should have to know - and a library whose hot loop later moves into C should not change a single call site.

The name is BeOS's and so is the idea (Interface Kit, Storage Kit, Media Kit, Translation Kit). Reaching them through the namespace rather than as globals keeps the rule everything else obeys: **what you were not given, you do not have.** `kits` at the prompt lists them.

Measured, on a page of a real PDF: the scanner in Lua took 538 ms and in C takes 4.7 ms, for identical output. That is the shape of the argument - not that C is faster, but that a scanner is the kind of thing where 110x is available and nothing is given up to take it.

---

## `arch/` vs `hal/`

A distinction that matters and is easy to blur:

- **`arch/`** is "which CPU are you". Page tables, the exception vector, context switch, barriers. It is not abstracted across architectures, it is reimplemented.
- **`hal/`** is "which peripheral do you have". UART, timer, interrupt controller, framebuffer. Common interface, one implementation per board.

The HAL interface, a selection: the entries this section talks about, as `hal/hal.h` declares them. Every entry arrived with the thing that needed it and none of it was written ahead of a caller. This called itself "the HAL interface as it actually stands" while it named 26 of what are now 82 functions; the rest are families - `hal_blk_*` (a disk), `hal_net_*` (frames in and out), `hal_snd_*` (sound), `hal_key_event` and `hal_key_push` (key transitions), a `hal_*_describe` for every device the board reports on, `hal_rtc_seconds`, `hal_power_off` and `hal_restart`, `hal_battery_read`, `hal_firmware_table` and `hal_machine_ident` - and `hal/hal.h` is where to read them:

```c
void          hal_early_init(void);

void          hal_putchar(char c);          /* M0 */
int           hal_getchar(void);            /* M5, non-blocking */
void          hal_ram_range(struct memrange *out);

void          hal_irq_init(void);           /* M1 */
bool          hal_irq_handle(void);         /* called from the IRQ vector */

void          hal_timer_init(unsigned hz);  /* M1 */
unsigned long hal_ticks(void);
unsigned long hal_ticks_missed(void);       /* deadlines that came and went */

bool          hal_fb_init(struct fb *out);  /* M6; false when there is no screen */
void          hal_fb_flush(unsigned x, unsigned y, unsigned w, unsigned h); /* 4h a */
bool          hal_cursor_set(const uint32_t *argb, unsigned hot_x, unsigned hot_y,
                             unsigned x, unsigned y);   /* 4h b; false: no cursor */
void          hal_cursor_move(unsigned x, unsigned y);
void          hal_cursor_hide(void);
bool          hal_keyboard_init(void);      /* M6; false when there is none  */
bool          hal_pointer_init(void);       /* M6; false when there is none  */
bool          hal_pointer_poll(struct pointer_state *out);
bool          hal_pointer_move(int dx, int dy, int wheel, uint32_t buttons); /* a mouse a process drives */

unsigned      hal_cpu_count(void);          /* how many processors exist */
bool          hal_cpu_on(unsigned cpu, uintptr_t entry, unsigned long ctx);

bool          hal_irq_available(unsigned intid);            /* drivers at EL0 */
void          hal_irq_set_masked(unsigned intid, bool masked);
bool          hal_device_find(unsigned kind, unsigned index, struct hal_device *out);

bool          hal_entropy_init(void);                       /* HTTPS step 1 */
size_t        hal_entropy(void *buf, size_t bytes);
```

`hal_irq_available`, `hal_irq_set_masked` and `hal_device_find` arrived together, with the first driver outside the kernel -
`user/drivers/power/powerbutton.c` - and each answers a question only the board
can: which interrupt numbers the machine spends on itself and a process may
therefore never claim, how this controller masks one line, and where a device
of a given kind is. The third is what keeps *no hardware addresses outside
`hal/`* true for userland drivers: init is userland too, so the address has to
come from the board, through the kernel, as a value the driver is handed.

**A keyboard is a source of key transitions, and nothing else.** `hal_key_event` hands out each key going down or up, in evdev's numbering, from every keyboard the board has - PS/2, virtio-input, and a USB keyboard whose driver pushes its keys in with `hal_key_push`. `hal_getchar` is the serial line alone. Which character a key types is a layout's answer, and a layout is the console server's, through the Keymap Kit (`docs/keys.md`).

This said the opposite until 5 December 2026: a keyboard was "another source for `hal_getchar`", turned into characters inside Nebula through one US table, and transitions were added beside it for games. One table in the kernel meant no layouts, no dead keys and no releases a web page could see, and K2 took the characters out (`keys.md`, `testing.md` 18.1181).

The pointer *does* get its own pair, and the difference is the point: a character can come from any of several sources and be the same character, so merging them costs nothing. A position is like that only when it is relative. A tablet says where it is, and two of those would be two opinions to choose between. A TrackPoint and a mouse say how far they moved, and two of those are only more movement: **the board adds every relative device into the one position it reports, and holds each one's buttons** (`hal/pc/pointer.c`). `hal_pointer_move` is that for a device whose driver is a process - the ThinkPad's USB mouse.

This paragraph used to say merging always meant choosing, "a choice that does not exist until there is a board with two pointing devices". The ThinkPad was that board, and it showed the choice exists only between absolute ones.

`hal_pointer_poll` reports in the **device's own units, with the range beside them**, and does not scale to the screen. Same division as `sysinfo` and its raw ID registers: this layer says what the hardware said. Only the window manager knows how big the screen is, so only the window manager can scale.

`hal/hal.h` is the authority. If this list and that file disagree, that file is right and this one is stale — say so.

**Do not expand the HAL speculatively.** The right interface appears once there is a second real target. Writing it now with a single target produces the shape of QEMU with generic names.

`hal_entropy` arrived with HTTPS (30 September 2026), with two sources
behind it from the start: RDRAND on a PC whose processor has it - the M700's
does - and virtio-rng under QEMU on both boards, whose processors have no
such instruction. What it returns is held to a repetition test in
`kernel/entropy.c` before any process sees it, since a broken source still
answers; the Crypto Kit's generator is seeded from it through `SYS_ENTROPY`.

The two `hal_cpu_*` entries arrived with `docs/smp.md` step three, and they
are the board's half of a split worth naming: **the board knows how to
start a processor and not where it should land.** PSCI here, and
`INIT`-`SIPI`-`SIPI` on a PC; where a started core begins executing is an
architecture fact and comes from `cpu_secondary_entry` in `arch/`. Both
halves can say no independently - and on x86-64 both did, until the
trampoline and the local APIC's command register arrived together - which is
why they are separate rather than one function that would have to be half
right.

`hal_fb_init` is deliberately "ask the firmware for a linear framebuffer, and let it choose where the pixels live", because that is the one operation QEMU's ramfb and the Pi's mailbox both perform. virtio-gpu does not fit it — it needs an explicit flush after drawing — and that is precisely why adding virtio-gpu grew the interface a `hal_fb_flush`, on 29 September 2026 (`roadmap.md` 4h a): ramfb and a firmware screen ignore it, virtio-gpu sends the rectangle, and whatever draws on the screen - the console, the compositor, a program handed the screen - says what it drew. It arrived with two implementations in front of it rather than one, as this paragraph said it should. The pointer followed on 1 October (4h b): `hal_cursor_set` hands the display a 64 by 64 picture and `hal_cursor_move` its place, so a move composes no frame - virtio-gpu's cursor queue on both boards, and false from ramfb and a firmware screen, where the compositor draws the arrow as before.

---

## How to work here

**One session, on `main`, and no worktrees.** Decided by Diego on 13 September
2026, the day eleven worktrees had to be folded back into one line: parallel
sessions in `.claude/worktrees/` each took version numbers and edited the same
README rows, `testing.md` sections and `state.md`, so every landing was a
renumbering and a merge - and a session isolated in a worktree cannot run git
on `main`, which left the git to Diego. So Kosmos is worked on by one session
at a time, in the main checkout, committing on `main`. Do not create a
worktree or start work in one, and do not offer anything that would. **A fix
or a follow-up noticed along the way goes into `docs/roadmap.md`**, and is
done on `main` when its time comes.

**A lane beside the session, amended 14 November 2026.** Diego asked for
the Broadcom Ethernet driver to be worked on while the browser is: "Can we
open a new task to work on the ethernet driver as it doesn't touch the
browser code?" - "Yes" to a *lane*, which keeps everything the rule above
protects. A lane is a second worker in the same checkout on `main`, never a
worktree, with a fixed list of files it may touch - for the driver,
`user/drivers/net/tg3*`, its host test under `tools/`, and
`docs/drivers.md`'s Broadcom section. It builds and runs only its own host
test, by hand, never `make` or `make test`; it never bumps, commits, or
edits `Makefile`, `VERSION`, `state.md`, `testing.md`, the roadmap or the
README; and when a piece is ready it says so, and the main session folds it
into its next commit, version and gate - so there is still one line of
history, one gate and one set of numbers. Anything that needs the machine
- a stick for the Mac Pro - is built by the main session between gates.
**And the merging is never Diego's.** The same day: "The reason I said
that before is because I didn't know how to merge code between sesiones
but you should handle that". So whatever shape parallel work takes, folding
it into `main` - files, versions, documents, the gate - is the main
session's job, and nothing about it is handed to him.

**Every feature Diego asks for and we agree to build goes into
`docs/roadmap.md` the day it is agreed**, before any of it is built. Diego, 14
September 2026: "all the things i request will be pushed to the roadmap file",
"make sure you update the roadmap file with all the new features we agree on
developing". A request that lives only in a conversation is lost at the next
summary, which is the same reason a decision goes into the documents.

**A stick for the ThinkPad carries only a layout that has booted there.**
Diego's words, on 13 September 2026: "please don't make me waste time again
with these non booting usb images". That evening a stick with a 64 MB disk,
which had never booted through Kosmos's loader, was handed over as the stick
to write - because a summary said it had booted, while `docs/boot.md` said
nobody knew - and it stopped after the loader's last line. It had passed
every check under OVMF, which is necessary and not sufficient. So:

- **The table in `docs/boot.md` decides**: what it does not show booting on
  the ThinkPad does not go on a stick Diego is asked to write. On 13 September
  that is the 0.10.60 kernel with a disk of 32 MB or less: 0.10.61 stopped
  after the loader's last line with both disks, and a disk's size is not what
  decides it (`docs/boot.md`).
- **The stick is built by `make MEGA=1 x86-usb-image`**, with `/Home` in a
  partition of its own - the default since 19 September, and the layout
  every stick since 0.10.62 has had. That `/Home` is made fresh from
  `~/Kosmos/home` at 2048 MB (`HOME_DIR`, `STICK_HOME_MB`), and never from
  the repository. It was 512 MB from 19 September (Diego: "from now on we
  need to make the drive image at least 512mb"), and 2048 since 0.11.83, on
  8 October: "i dont want a limit", "we can do a 2gb stick now"
  (`docs/diskfs.md`, *No limit*). `USB_HOME=disk` is the old layout, whose
  disk the loader carries and which is still refused over 32 MB. Written to
  a stick with `bash tools/mkusb.sh <image>` - the image that was checked -
  rather than `make usb`, which builds a new one first.
- **`tools/mkusb.sh` reads the stick back after writing it, and a stick that
  does not hold its image is not booted.** Nothing had ever checked that the
  machine is given the bytes the build wrote: `dd` did not read back and the
  loader fingerprints its own read (`docs/boot.md`). Since 14 September the
  loader holds that read to the build's sums as well, and refuses a stick
  that differs, naming the page.
- **The table is read before a stick is handed over** - not a summary, and
  not a memory of the table.
- **One stick, one stable build, and development on top of it.** Diego, on
  14 September 2026: "i am not keen on keeping booting sticks A and B.. its
  complicated to follow. Make it simple and just make iterative builds so we
  keep testing new additions on top of things that we know they work. its
  incremental" - and then "we always need 1 stable build we agree is stable
  to use", "on top of that we develop new features", "we can label builds
  with -stable and -development suffixes". So:
  - `make MEGA=1 x86-usb-image` writes
    `build/x86_64/kosmos-usb-<version>-development.img`, from `main`, booted
    under OVMF before it is handed over. Each build handed over takes its own
    revision first (`make bump`), so no two builds share a name.
  - **A build is stable when Diego says so**, after using it on the machine,
    and not before. Its file is then renamed `-stable` - the bytes he used,
    never rebuilt - and that machine's stable image before it goes to the
    Trash. **There is exactly one a machine** - agreed on 26 September, "one
    per machine", with the ThinkPad's 0.10.88 and the M700's 0.10.169; the
    M700's was 0.10.189 on 29 September ("It works amazing") and 0.10.193 the
    same evening, the first with `/Home` served by C - and a
    stick that misbehaves is written back with its machine's.
  - Each development build is the stable one plus what came since, so a stick
    that stops points at what came since.
- **On a boot that works, the first photograph is `log loader`**, which is
  what fills the table in.

**An app is drawn before it is written.** Diego, 14 September 2026: "from
now on before coding an app let's go the mockup in HTML like you do for the
tracker, so i can see it before is done and make adjustments". `docs/drives.html`
is why: the sidebar's order, a filesystem's type beside its name and the whole
trail were settled by looking at a page in an afternoon, where code would have
settled them by being written first and argued with after. So an application -
a window, as *app or program* above has it - starts as an HTML mockup of its
windows in `docs/`, beside `drives.html`, shown to Diego and changed until he
agrees; the code follows the page. A program at the prompt needs none.

**And an app is designed before it is written, not only drawn.** Diego, 5
October 2026: "Every new app needs feature set, an HTML mockup, an
architecture document and diagram (png) before coding. This is to make sure
the app reuses kits, services and servers the most optimal and the most
performant way". So a new application has four things in `docs/`, shown to
Diego and agreed, before any of its code:

- **its feature set**: what a person can do with it, listed, as the first
  part of `docs/<app>.md`;
- **its mockup**: `docs/<app>.html`, as above;
- **its architecture**: the rest of `docs/<app>.md`. Every piece of the
  application and what supplies it - an existing kit, server or driver by
  name, or a new kit where another application could want it (the premise
  under *What this is aiming at*); which data travels in a region and which
  in a message; what is C and what is Lua; and its busiest path, with where
  the time goes on it;
- **its diagram**: `docs/<app>-architecture.png`, rendered from
  `docs/<app>-architecture.html` as `stack.png` is from `stack.html` - the
  application on top, what it stands on beneath, and what is new marked.

The mockup says what the application looks like; the other three say what
it is made of, and they are where a second copy is caught before it is
written. Kosmos Write's PDF writer copied `zip.lua`'s region helpers because
no document asked what already supplied them.

**And the application is built to its mockup, detail by detail.** Diego, 3
December 2026: "all the new apps need to match the design language and
specs as we agreed on the mokcups, all the detail needs to be implemented.
it is what make apps nice to use and feel". Transfer had shipped as the
drawing's outline - cards where the page has flat sides, no icons on its
buttons or rows, a "?" for every folder - and he found it on the M700. So
before an application is called done, its window as QEMU shows it is put
beside its page as a browser draws it, and every difference is either
built or written down as a decision of his: the icons on the buttons and
the rows, the bars, headings and columns, the colours of a state, the
spacing. What the page needs from the kit goes into the kit.

**The tests take five to ten minutes, never more.** Diego, 18 September
2026, after a gate that ran for forty: "i dont want 40 minutes tests any
more, 5 to 10 minutes max from now on so make sure the tests are built
accordingly", and "i cant spend almost an hour on every test". The same
checks, in less time - parallel builds, suites run side by side, waits for
the thing rather than for a number of seconds - and never fewer checks to
make the number. A new test is written to fit inside the budget, and a
suite that pushes the whole past ten minutes is the thing to fix, before
anything else lands. **The ten minutes are `make test`'s** (Diego, 23
November 2026): `make prepush`'s `ALL=1` runs every library's suite as well,
once before a push, and is allowed past them - 870 s at 0.12.88, against
571 for an ordinary `make test`. `make test` is `tools/gate.py`: the suites side by side,
4:37 on this Mac on 18 September, with each suite's time printed and the
slowest named at the end - so the budget is watched rather than remembered.

**Test what changed, and the whole gate once per batch** (Diego, 23
November 2026: "we need to start working on paralellizing work more often
and also work smarter by not testing all all the time and be smart on what
to test beause it takes ages to test everything"). A revision is committed
on the suites for what it changed - `make test ONLY=...`, the list `tools/gate.py
--plan` gives - and the whole gate runs once over a batch of revisions,
before every push (`make prepush`), and when the kernel, the runtime or the
window manager changed. Lanes work on the next pieces while the main session
builds or tests, so nobody waits on a gate; and a suite that hangs is
stopped at three times what it took last (`tools/gate.py`, `suite_limit`).
The paragraphs below are how the gate got here.

**Test what changed; the whole gate when something shared changed.** Diego,
1 October 2026, asking why Cafesa3D's suite ran for work on the browser:
"the tests should be shorter", "and test whats changed", "and then do a
full gate when a significant pice that affects other apps changed". So a
change to one application is proved by its own suites -
`make test ONLY=x86-jetski,host` - with their
controls. The whole gate runs
when a piece other applications stand on changed - the kit (`ui.lua`,
`keys.lua`), `gfx`, the window manager, a server, a driver, the kernel, the
libc, `files` and `filetypes` - and before every push, which `make prepush`
already does. And a suite is kept short: split in halves that run side by
side (the browser's on 1 October, Cafesa3D's after), waiting for the thing
rather than for a number of seconds.

**A ported library's suite runs when what it stands on changed.** Diego,
13 November 2026, choosing it when the suites alone had reached ten and a
half minutes of ten cores. ICU, WTF, JavaScriptCore and every W5 library
are held to their own tests, and those answer the same until the runtime,
the toolchain, the library or its test changes. So each suite in
`tools/gate.py` names what it stands on (`RUNTIME` and its own), the gate
keeps a fingerprint of that from its last pass, and an unchanged one is
skipped with its name printed.

**And since 14 November every suite runs only when what it stands on
changed** - Diego: "why do we run the entire gate and rebuild all every
time? cant we just be smart on what needs to be rebuilt and just run the
gates that are specific?". So `make test` is no longer "every suite": a
suite that names nothing stands on the whole tree less what is written
about it - `docs/`, `book/`, `README.md` and `CLAUDE.md`, but for the pages
the image carries - and a library's suite on what it names. A change to the
documents runs nothing, a change to a library's test kit runs its suites,
and a change nothing claims runs everything, which is the safe way round
(`tools/gate.py`, `WRITING`). So the whole gate after a shared piece
changed is what `make test` does by itself. `make test ALL=1` (`LIBS=1` is
its older name) runs every suite whatever changed, naming one in `ONLY=`
runs it, and `make prepush` runs `ALL=1` before every push.

**And since 23 November each suite runs for what it exercises, the files
worked out rather than written** - Diego: "a suite of os-core tests that
test the servers drivers kits kernel and else", "And one for apps and other
higher level parts", "we need to move faster". Each suite without a `watch`
names its subjects - an app, a server, a kit, a driver - in
`tools/suite_subjects.py`, with a tier, core or app; `tools/suitedeps.py`
derives their files from the build's `.d` files and the `use()` chains. The
kernel, `arch/`, `hal/`, init, the runtime, the image-building scripts and
the shared kit pieces (`SHARED`) still reach every suite; an application's
file no suite tests, a script, and `VERSION` reach only the smoke tier
(`SMOKE`, about a minute), which runs on any change. `make test` prints why
each suite ran, and `tools/gate.py --plan` says what would run. **A new
suite names its subjects there, and a new application gets a suite** - the
`NOTE` lines name the files nothing tests (`testing.md` 18.1011).

**x86-64 only, for now.** Diego, 8 October 2026: "from now on lets do tests
on x86 only and leave arm for a later period. i will tell you when to resume
arm tests" - and "we need to be clever about what to test and the platforms
we need to test, right now we are working on intel so we might focus on
that". So `make test` runs the x86-64 suites and the host's and leaves every
`arm-` suite out; `make test ARM=1` puts them back, and an `arm-` suite named
in `ONLY=` still runs. The AArch64 build still has to compile. **The one
exception is Sandboxes'** (`docs/virtualization.md`): Diego chose ARM in QEMU
first on 12 October, because QEMU emulates EL2 and not VT-x, so its suites -
`arm-sandbox-*` - run in every gate. When Diego says to resume ARM, this
paragraph goes.

**One thing at a time.** `docs/state.md` is where the work is; `docs/roadmap.md`
is what is built and what is wanted. Do not pull something forward off the
wishlist because it looks cheap - that is the main way a project like this
scatters.

**There are no milestones**, and there were thirteen. They were the right
shape for a kernel that did not boot yet and stopped being it long before
anybody noticed: the README said "M6, graphics" while the machine had a
journalled filesystem, a TCP/IP stack and a web browser in it. A number that
no longer means anything is worse than no number, because it is read as
though it does. Older documents refer to them as *history* - "M5 proved it",
"arrived inside M6" - and that is fine, because those are records of when
something happened.

**Small, verifiable scope.** "The exception vector with its 16-entry table and the sync handler" is good scope. "Implement the microkernel" is not.

**Verify hardware addresses and offsets against the datasheet, not against memory.** If you do not have the datum, say so instead of inventing a plausible offset. This is the area where code that looks right and does not work is indistinguishable from code that does, until it runs.

**Memory barriers: state which one and why.** Do not sprinkle `dsb sy` just in case.

**Before writing new code, read what already exists.** The codebase is small and readable on purpose.

**When something does not work, instrument over UART first.** A well-placed `printf` beats a hypothesis.

**Everything that gets finished leaves a permanent test.** What proved it works becomes a test that is never deleted, and its suites pass before the next thing starts - the whole of `make test` when something shared changed (above). See `docs/testing.md`.

**Pixels never go inside a Lua table.** A surface is a userdata over flat bytes. A Lua array holding 2M pixels makes the GC walk 2M slots per cycle and the system falls apart. See `gfx.md` §19.1.

**Nothing in Lua computes a pixel offset.** The pitch is almost never `width * 4`. All address arithmetic happens inside the C primitives. See `gfx.md` §19.3.

**QEMU numbers are not performance numbers.** They are for detecting regressions (with `-icount`, which is deterministic), not for knowing whether something is fast. The PMU is not faithfully emulated under QEMU. Do not optimize against QEMU.

**`make fast` is the other half of that, and it answers a different
question.** It runs the guest under `hvf` - natively on this Mac's cores,
with QEMU emulating only the devices - so `gfxbench` reads 4x on a fill, 5x
on a blit and **14x on a circle drawn in Lua**, the interpreter being
exactly what TCG is worst at. Those are not Pi 5 numbers either; what they
are is *the desktop moving at something like a real speed*, which is the one
question TCG cannot answer at all. Use it to feel the system, `-icount` to
detect a regression, and neither to claim a figure.

It requires `-cpu host`: HVF cannot pretend to be another core, so speed and
fidelity are two targets rather than one flag. `make bench` stays on TCG,
because `-icount` does not exist without it.

**A binary that leaves this machine has been used for a while first.**
`make test` says the parts work and `make screenshot` says the machine works
*once*. Neither notices a pool that fills on the fiftieth try - and every
resource bug this system has had was that shape: capability slots gone on the
sixteenth read, a region per font per size, a process table full at round
twenty-two. So `make release` runs `make stress`, which uses the machine hard
and then asks `sysinfo` whether it gave everything back.

Committing a working revision needs none of that. **Publishing a binary
does**, because that is the one somebody runs on another computer without
watching it.

**Before a minor or major version, review the code before adding to it.** Not
a skim: read the files that changed since the last one, as they now are
rather than as they were meant to be. The question is what has no reason to
exist any more - code kept from an idea the system has since replaced,
comments that were true when written and are not now, functions nothing
calls, work done every frame for a result nobody reads.

This is a policy because the alternative was tried. Complexity accumulates by
addition: each piece was reasonable when it arrived, and nothing removes it
when the idea behind it changes. One review pass found two live races in
`memobj.c`, eight kilobytes of a superseded text path in `pdfpage.lua`, a
comment explaining a constraint that no longer existed, and an application
whose event loop called a method that was never there - so it had been dying
on its first pass for a day while appearing to work. None of that was found
by writing more code.

**A version number is the moment to do it**, because it is the only moment
that arrives on its own.

**A push carries a picture. `make prepush`** runs every suite (`make test
ALL=1`, the display harness among them), a MEGA link and `make shot`, which
puts a 1920x1080 screenshot of the x86-64 desktop into `docs/screenshots/`,
named by the date, the hour and the commit's short hash
(`2026-11-18-2157-0559d522.png`) - every application that draws something of its own with
nothing on a disk, tiled, and the newest one given room (`OPEN` in
`tools/run_gallery.py`) - and the same desktop again in Liquid Glass,
beside it as `-liquidglass.png` (`testing.md` 18.885), so the series stays
one look and the glass has its own.

**A new application joins the picture when it lands.** Diego, 25 September
2026: "The dated screenshot now needs to have Cafesa3D in it", "So as we
are new apps we improve the screenshots". It had shown the same five
windows for weeks while the system grew around them; Cafesa3D opens on its
Rendered view, and `tile` gives a window that large two cells by two.

It is a make target rather than a habit because it is the step that would be
forgotten: nothing fails without it, and a series of these with gaps in it
is worth much less than one without. A commit message says what changed; a
screenshot says what it became, and this is a system whose whole point is
something you look at.

**At the end of a session, update `docs/state.md`.** Without that, the next session starts from zero.

**When a design decision is taken, propagate it to the documents in the same session.** A decision that lives only in chat history is lost. The order: the row in `docs/decisions.md`, the explanation in the matching section of `docs/design.md` (or `ui.md` / `gfx.md` / `hal.md` depending on the topic), and the scope adjustment in `docs/roadmap.md` if it changes what has to be built. If a decision contradicts something already written, correct the old text instead of adding an exception next to it.

---

## Layout

```
boot/           assembly entry, linker scripts, efi/: the UEFI loader
arch/           aarch64/ and x86_64/
hal/            qemu-virt/, pc/, and what both share: fwcfg/ virtio/
                keys.c (pi5/ when the board is here)
kernel/         mmu, sched, ipc, caps, exceptions
assets/         vendored data: fonts/ (BDF + its licence), icons/, images/,
                wallpapers/, filters/, hyphenation/, ca/, www/
lua/            upstream/ + kosmos/
runtime/        minimal libc, bindings, serializer, upstream/, and what
                ported code links: posix/, cxx/, ports/, patches/
user/           everything at EL0:
  init/           the first process, the roles it becomes, and the
                  environment every process is born with: `sys`, Lua's,
                  panic, and `say`
  servers/        C. A process that owns something and rents it out
  drivers/        C. A process that drives hardware, by device kind:
                  net/ usb/ display/ power/ storage/ bluetooth/
  kits/           C that runs inside your own process, one directory per
                  kit - `kits` at the prompt lists them - and the test kits
                  the library suites run (apptest/, icutest/, ...). An
                  app's own engine C lives with the app, in bin/apps/fractal/
                  and installed/
  lib/            the same position, in Lua
  include/        the protocol headers both sides compile against
  bin/            apps/ and programs/, in Lua, served from the image as
                  /Kosmos/Apps and /Kosmos/Programs. An app opens a
                  window; a program prints
  installed/      applications the build installs on the disk rather than
                  serves from the image, one folder each, its Lua and the
                  C `make apps` links into its own image: Doom/, Quake/,
                  SNES/, JSC/ into /Home/Apps, and JetSki/ into
                  /Home/System/Apps, seen as /Kosmos/Apps (tools/installed.py)
  desktops/ themes/ pages/       the desktops, the looks, and the pages
                  the menu opens, carried in the image as files
  templates/ tutorial/ examples/ what the IDE starts from and teaches with
  tests/          the Lua suite
tests/          guest-side tests, in C
bench/          benchmarks and baselines.json
tools/          host-side test runner, scripts
docs/
book/           the long-form account, written alongside
builds/         released images somebody can download and run
build/          everything generated, and nothing else. Ignored.
```

**Everything this repository generates goes under `build/`, and that is a
rule rather than a habit.** The userland's objects were in
`build-user$(VARIANT)` at the top level, which is *ten* directories -
`build-user-doom-web`, `build-user-x86_64-test` and the rest - sitting
beside `arch/` and `kernel/` in every listing, at 802 MB. `make clean`
named four of them and left six, which is how they accumulated.

The Makefile said a distinct top-level directory was necessary because
`build/user/x.c.o` would also match the kernel's `build/%.c.o` rule. It does
not: an object keeps its source's path under the build root, so a userland
object is `build/user/user/kits/gfx/gfx.c.o`, and the kernel's pattern matches
that only with a stem whose prerequisite does not exist. Make discards such
a rule, so there was never a tie to break - and the kernel's
`-mgeneral-regs-only` means a userland file compiled by the wrong rule
fails loudly rather than quietly.

**There is no top-level `servers/`, `apps/` or `lib/`.** There were, holding
nothing but a `.gitkeep` each, and both this file and `README.md` documented
them as the real layout for months - `servers/ Lua: namespace, fs, console,
appserver`, which by the end was wrong in three ways at once: those servers
are C, they live in `user/servers/` - or in `user/drivers/` where they drive
hardware - and the namespace is a kit rather than a
server. Removed in the review before 0.8.

