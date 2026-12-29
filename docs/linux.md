# Linux on Kosmos

Linux in a Kosmos window: Alpine, in a sandbox, with its screen, keyboard
and pointer in a window of its own - **a real browser there - Epiphany, WebKit -
for the web Kosmos's own browser does not try to host**, and any other Linux application beside
it. Diego, 14 October 2026: "the linux guest idea is great as well to run
chromium in alpine linux and see it on the kosmos screen. that also serves
as a way to run native linux apps on kosmos. Linux-on-Kosmos feature" - and
the same evening, "can we prioritize linux on kosmos so we can run a web
browser ?".

Designed before it is built (`CLAUDE.md`, *How to work here*): this file
is its feature set and its architecture, `docs/linux.html` its window,
`docs/linux-architecture.png` its diagram, drawn from
`docs/linux-architecture.html`. **None of it is built until Diego has
agreed all four.** He answered its three questions on 14 October
(*Decided by Diego*, at the end).

**What it stands on is already running.** Sandboxes (`docs/sandboxes.md`)
boot Alpine on the M700 under VT-x in about a second (X1-X3, 0.11.201-
0.11.203): its network out through Kosmos's stack, ports carried in,
folders of `/Home` shared, a console. What a sandbox does not have is a
screen, a keyboard, a pointer and a disk of its own. Those four are what
this adds.

## What it does

- **Opens Linux in a window** - Linux in the Deskbar and the launcher pad,
  as an application. The first time, it sets Linux up: Alpine and Epiphany
  installed onto Linux's disk, with progress said as it goes; after that,
  it starts in a few seconds where it was left.
- **The browser**: Epiphany, filling the window, as `cage` runs one
  application - or a whole Linux desktop, Xfce, with Epiphany in it and a
  terminal beside (decided: `cage` first, the application a setting).
- **Typed into and pointed at** like any window: the keyboard, the pointer,
  the wheel, a click; Super keys and Kosmos's own shortcuts stay Kosmos's.
- **Resized**, and Linux's screen follows the window's size; Full screen
  from the View menu.
- **Files both ways**: `/Home/Downloads` shared into Linux, read and write,
  so what Epiphany downloads is in Kosmos's Downloads; more folders from
  its settings, each read only or read and write, as a sandbox's are.
- **Copy and paste text** between Linux and Kosmos.
- **On the network as Kosmos is**: outgoing through Kosmos's stack, with
  nothing of its own on the wire.
- **More Linux applications**: `apk add` in its terminal (Xfce), each one
  then in Linux's own menu.
- **Stopped and started** from its menu or from Sandboxes, where it is a
  card like any sandbox; its disk keeps everything between starts.

Not in the first version: **sound**; **3D** in the guest (the screen is a
2D framebuffer, so Epiphany draws in software - fine for the web, not for
games); **more than one processor** for Linux (one core first - step L6);
USB devices; pictures on the clipboard.

## What it is made of

The premise (`CLAUDE.md`, *kits, servers and drivers supply*): **the
devices are the sandbox monitor's**, so every sandbox can have a screen,
input and a disk - Linux-on-Kosmos is the first to use them, not the only
one. The Linux application is the window: it shows the screen the monitor
paints and hands it the window's keys and pointer.

| Piece | What supplies it | New? |
|---|---|---|
| Linux itself, at the processor's speed | the sandbox monitor `vmm` (`vmm.c`, `vmm_x86.c`), VT-x in Nebula (X1) | no |
| Its devices' transport | virtio-mmio (`vdev.c`), as the folders' and the network's | no |
| **A screen**: the guest draws, the monitor shows | **virtio-gpu, 2D**, in `vmm`: resources in the guest's RAM, transferred into a region the window can see, flushes said as damage | **new, in vmm** |
| **Keyboard and pointer** | **virtio-input**: a keyboard and a tablet (absolute), fed from a ring the window writes | **new, in vmm** |
| **A disk that keeps** | **virtio-blk**, backed by a file in `/Sandboxes` - a drive of its own (decided) - through `diskfs`: read into a region, written with `DISK_OP_WRITE_AT` (N14's, 0.11.237), a piece a request | **new, in vmm** |
| **`/Sandboxes`, a drive for guests' disks** | a partition of its own on the stick, a second `diskfs`, mounted beside `/Home` | **new** |
| The network | virtio-net and the gateway (`vmmnet.c`, S4) | no |
| Folders of `/Home` | virtio-fs (`vmmfs.c`, S3) - its 16 MB write cap lifted with `WRITE_AT` | grows |
| Starting, stopping, a definition | the Sandboxes kit and `sandbox`, `vmmproto.h` | grows: a screen's region and an input ring |
| The window: the screen blitted, keys and pointer sent, menus | **the Linux application** (Lua, a direct window), blits in C (`gfx`) | **new app** |
| First-run setup | a script Linux runs from its initramfs: the disk formatted, Alpine and Epiphany installed with `apk` through the gateway | **new** |
| Linux's kernel and its drivers | Alpine's `linux-virt`: `virtio_gpu`, `virtio_input`, `virtio_blk` are in it | no |

**What is C and what is Lua.** C: every device (the monitor is a server),
the copy of a frame into the region, the blit into the window. Lua: the
window, its menus, its settings, the first-run's progress.

**What travels where** (*control by message, data by shared memory*):
- **The screen is a region**: the monitor copies what the guest flushed
  into it, double-buffered, and tells the window with a **pulse** (P1) whose
  value says which buffer; the damage rectangles sit in the region beside
  it. No frame is ever a message.
- **Input is a ring in the same region**, single-producer single-consumer:
  the window writes each key and pointer event, the monitor reads them when
  the guest asks, and a pulse wakes it. Nothing on the desktop waits on the
  monitor.
- **The disk's blocks** go between `diskfs` and the guest's RAM through a
  region, never a message.

## Its busiest path, and where the time goes

**A frame of Epiphany.** Epiphany draws into its buffer in the guest; the
guest's virtio-gpu driver asks for the changed rectangle to be transferred
and flushed. The monitor copies that rectangle from the guest's RAM into
the screen region (C, a memcpy a row), and pulses the window; the window
blits it into its own surface (C) and commits the damage; the window
manager composes. A full 1280x800 frame is 4 MB copied twice - well inside
what the M700's memory moves sixty times a second. Scrolling a page is a
few hundred kilobytes.

**Where the time is expected to go**: Epiphany's own drawing, in software,
on one core - which is why more cores (L6) comes before anything else once
it works. Measured on the M700, as everything here is.

**The disk**: a guest block write is a `WRITE_AT` of 4 KB pieces, each a
`diskfs` transaction; the first run's install is the heaviest it will see.
Measured too; batching a request's blocks into one piece is the obvious
first step if it is slow.

## How it is tested

QEMU cannot emulate VT-x, so an x86 guest runs only on the M700. **The
devices are shared code**, so each is held by the ARM sandbox suites
(`arm-sandbox-*`, which run in every gate) with Alpine arm64 under QEMU's
EL2: a disk written, rebooted and read back; the guest's framebuffer's
pixels seen in the window's region; a key typed into the guest from the
ring. Then each step is tried on the M700 before the next, as X1-X3 were.

## Steps

1. **L1 - a disk that keeps**: `/Sandboxes` made and mounted, and
   virtio-blk on a file in it; a file written in the guest, the sandbox
   stopped and started, the file there.
   - **L1a, `/Sandboxes`: built** (`testing.md` 18.636) - a second disk
     server on the partition `opt/kosmos/sandboxes` names, the USB driver
     guarding both drives, and `tools/sandboxes_drive.py` - since 0.11.322
     `tools/stick_drive.py --drive sandboxes`, one tool for this drive and
     `/Models` - to give a stick in use the partition with `/Home` left as
     it is (the table moved to the stick's end; run once with `sudo` on the
     unmounted stick).
   - **L1b, virtio-blk: built** (`testing.md` 18.637) - `vmmblk.c` in the
     monitor on a file named in the setup, written in place
     (`DISK_IN_PLACE`), `sandbox disk new` and `--disk`; Alpine writes and
     reads back its disk under QEMU. One C door to the disk protocol,
     `diskask.c`, for it and the four that had copies. **On the M700**: once
     the stick has `/Sandboxes` (`tools/stick_drive.py --drive sandboxes`), `sandbox disk
     new /Sandboxes/linux.img 4096` and a sandbox given it.
   - What L1 leaves for later, measured first: the vCPU waits while its
     disk is read or written (one thread); the region is mapped by the disk
     server each request.
2. **L2 - a screen**: virtio-gpu 2D and the Linux window showing it - the
   guest's console drawn in the window.
   **Built** (`testing.md` 18.638): `vmmgpu.c` in the monitor, the screen
   region (`vmmscreen.h`) made by whoever starts the sandbox, and the Linux
   window drawing it - Alpine's console in a Kosmos window. 512 MB until L4
   gives it 2 GB; the window starts the sandbox and stops it on close until
   L4 makes Linux a sandbox of its own that keeps running.
3. **L3 - keyboard and pointer**: virtio-input from the window - typed into
   the guest's console, a click where it was pointed.
   **Built** (`testing.md` 18.639): `vmminput.c`, a keyboard and a tablet,
   fed from a ring in the screen region's first page that the window writes
   through `sys.ring_push`.
4. **L4 - the browser**: the first-run setup, `cage` and Epiphany (decision 4),
   Downloads shared; Linux in the Deskbar.
   **Epiphany running** (`testing.md` 18.642): set up and opened in a 2 GB
   ARM machine under QEMU, its start page in the Kosmos window. Left: the
   M700, Linux in the Deskbar's own place, and its settings.
   **The path built** (`testing.md` 18.640): the disk made, Alpine set up
   on it through Kosmos's network, Linux booted from it into `cage` - shown
   with `foot`, a terminal, which the gate can afford; Epiphany is the same
   path with its packages, tried with a check of its own and on the M700.
   **How, worked out after L3** (14 October 2026):
   - **Its kernel's modules from its own release.** The sandbox boots
     Alpine's netboot kernel (6.18.52); the repository's `linux-virt` is
     already 6.18.56, whose modules will not load into it. The netboot
     release carries `modloop-virt`, every module for its own kernel, as
     squashfs - so the image gains it, the guest mounts it through a
     read-only share of the image's folder (`squashfs` and `loop` are in
     the initramfs), and `ext4`, `evdev` and the rest come from there.
   - **The first run** (a blank disk): `e2fsprogs` added to the initramfs's
     own userland, the disk made ext4, and Alpine - `alpine-base`, `cage`,
     `seatd`, `epiphany`, `mesa-dri-gallium`, `font-dejavu` - installed onto
     it with `apk --root`, through the sandbox's network; said line by line
     to the window, which shows it as the mockup's setup page.
   - **Every run after**: the disk mounted, the modules bound in, and
     `switch_root` into it - `seatd`, then `cage -- epiphany`, wlroots drawing with pixman on the
     virtio-gpu screen, Epiphany drawing in software (no 3D, as decided).
   - **Tested without the internet**: the packages fetched once on the Mac,
     held to Alpine's index, and served to the guest from the Mac - as the
     network checks already serve a page. The gate proves the path with a
     small Wayland client in `cage`; Epiphany itself, too heavy under TCG,
     has a longer suite of its own outside the gate, and the M700.
5. **L5 - the window's size followed, and copy and paste.** Copy and paste
   built in 0.12.471, text only, by Linux's own keys and menus: a
   virtio-console in the monitor (`vmmclip.c`) and a script in the guest
   (`clipboard.md`, *Off the machine*).
6. **L6 - more processors**: the guest given several cores (an APIC and
   IOAPIC in the monitor, a vCPU a thread). **The monitor's half is built**:
   one to eight, ARM in 0.12.357 and x86-64 in 0.12.372 (`android.md` A5).
   The Sandboxes window chooses. Linux's own window asks for one unless
   started with `--processors N`: its browser opened slower on more
   (`testing.md` 18.1420).

## Decided by Diego, 14 October 2026

1. **One browser alone, in `cage`, for now** - "cage for now but i might want
   other apps as well". So `cage` runs one application and the browser is
   the first - Epiphany since decision 4, Chromium before it; what it runs is a setting rather than a constant, so another Linux
   application - or, later, a desktop such as Xfce - is a choice in Linux's
   settings and not a redesign. Nothing in the devices or the window
   depends on which.
2. **Guests' disks on a drive of their own, `/Sandboxes`** - Diego's own
   idea: "what if instead /home we crate a new /Sandboxes drive with virtual
   machibes disks?", "and not just 1 big drive", "that pollutes the home?".
   A partition of its own in the stick's free space (the Kingston is 128
   GB, of which `/Home` uses 2), formatted kfs, served by a second `diskfs`
   and mounted at `/Sandboxes`, each sandbox's disk a file in it -
   `/Sandboxes/linux.img`. `/Home` is untouched and cannot be filled by a
   guest; the drive shows in Tracker as one of its own, and could move to
   the M700's internal drive later with nothing above it changing. 32 GB.
3. **2 GB of memory**, of the M700's 8; one core until L6.
4. **Epiphany, not Chromium** - Diego, after L3: "Perhaps chrome is too big
   for this and we can try other lighter Linux browsers", then "Your call".
   Measured from Alpine 3.24's index, installed beyond the session's 256 MB
   (aarch64): Chromium 463 MB, Firefox 336, **Epiphany 322** (WebKitGTK),
   the bare WebKit shells vimb and badwolf 271; NetSurf 50, Dillo 9 and
   Links 2 run no JavaScript, which is what Kosmos's own browser already
   lacks and the reason this exists. The cost that matters is memory and
   processor - the screen has no 3D, so the engine draws in software - and
   that is where WebKit is lightest; Epiphany is it with a browser a person
   expects (tabs, an address bar, bookmarks, downloads) for 50 MB over the
   shells. It is Safari's engine, which runs Gmail-sized sites. What `cage`
   runs stays a setting, so Firefox or Chromium can be added for a site that
   wants one.

## Windows programs, by Wine

Agreed on 12 December 2026 (`roadmap.md`, *Windows programs by Wine in
the Linux sandbox*), and scheduled on 13 December ahead of venus. This is
the design note the roadmap asks for before any code: what runs where,
and how a `.exe` opens from Tracker. Its questions are at the end, for
Diego.

### What it does

- **A Windows program opens in a Kosmos window.** Double-click a `.exe`
  or `.msi` in Tracker, or choose Open With > Windows. The first time,
  Wine is installed into the sandbox, with progress shown as Linux's
  setup does.
- **Installers work.** An installer run this way installs into the
  sandbox's own `C:` drive, kept on its disk between starts, and the
  program it installed opens again from the window's Programs list.
- **Files both ways.** `/Home/Downloads` is a drive inside Windows, and
  more folders can be given in its settings, each read only or read and
  write, as Linux's are - so a program opens and saves files where Tracker
  sees them, and reaches nothing it was not given.
- **Typed into and pointed at** like any window, resized with the window,
  and on the network through Kosmos's stack, as the Linux window is.
- **Stopped and started** from its menu or from Sandboxes, where it is a
  card like Linux and Android.

Not in the first version: **Direct3D**, which needs DXVK on Vulkan and so
waits for venus (A9) - programs that draw in 2D, by GDI or DirectDraw,
work; **sound**, which waits for A6; **ARM**, where Wine needs a
translator (box64 or FEX), a step of its own; **each Windows program in a
Kosmos window of its own** (below, question 2).

### What it is made of

Everything but a small window is already in Kosmos. Every
piece below is in use by Linux or Android today.

| Piece | What supplies it | New? |
|---|---|---|
| The sandbox: Alpine on a disk of its own, processors, memory, the network | the monitor `vmm`, `sandboxsetup` (Linux's and Android's) | no |
| Wine itself | Alpine's `wine` package, installed onto the disk by the first run | a package name |
| One window showing Wine's screen, keys and the pointer into it | `sandboxscreen` (Linux's and Android's) | no |
| Downloads as a drive | virtio-fs (`vmmfs.c`), a folder shared; a `dosdevices` link in the Wine prefix | a link |
| A `.exe` handed in | the shared folder: the window passes its path, the guest runs `wine` on it | small |
| Tracker opening `.exe` and `.msi` | `filetypes.lua`, as `.apk` opens in Android | two lines |
| The window: its header, Programs, Stop | **a new application, `windows.lua`**, Lua, on the two kits above | **new, small** |

**What is C and what is Lua.** C: nothing new. Lua: the window and the
file types.

**What runs where.** Inside the guest: Linux, `cage`, and in it Wine's own
desktop (`wine explorer /desktop=Kosmos,WxH`), which holds every Windows
window the programs open, with Windows' taskbar along its bottom. Each
program is a Linux process under Wine; its x86 code runs on the M700's
processor as it is, under VT-x. Outside, in Kosmos: the window drawing the
sandbox's screen, as Linux's does.

### Its busiest path

A Windows program drawing: GDI into Wine's X11 or Wayland surface,
`cage` composing it with pixman, virtio-gpu's flush into the screen
region, the window's blit - the same path as Epiphany in the Linux window,
with less to draw. Starting a program is Wine's own start, a second or two
once the prefix exists; the first run makes the prefix, about half a
minute.

### How it is tested

The ARM sandbox suites cannot hold it as they hold Linux's devices,
since Wine on ARM needs a translator. So the gate holds the window and the
file type, and the M700 holds the rest by netboot - a small Windows
program opened, a click and typing, its output read back from Downloads, and
the time to open measured.

### Questions for Diego

1. **A window of its own, or the Linux window?** Recommended: its own,
   *Windows*, with its own disk (`windows.img`) and `C:` drive, so a
   Windows installer never touches the Linux you browse with, and both can
   run at once. The other way is the Linux window running Wine instead of
   Epiphany, which is less to build and one sandbox's memory, but one
   thing at a time.
2. **One desktop for every program, or a Kosmos window per program?**
   Recommended for now: one, Wine's desktop in one Kosmos window, which
   `cage` can show today. A Kosmos window per Windows program needs each
   guest window sent out on its own - A10's work for Android, shared when
   it is built.
3. **What it is called.** Recommended: *Windows*, in the Deskbar beside
   Linux and Android, with the window's header saying which program runs.
4. **A package, like Android.** Recommended: yes, *Windows* installed
   from Packages, so Kosmos stays small for whoever does not want it, and
   Wine itself is fetched into the sandbox on its first run.

**Answered by Diego on 13 December 2026, all four as recommended**: its
own window and disk; one Wine desktop in it; called *Windows*; a package,
as Android is. The application's feature set and architecture are now
`docs/windows.md`, its window `docs/windows.html` and its diagram
`docs/windows-architecture.png`, to be agreed before any code.
