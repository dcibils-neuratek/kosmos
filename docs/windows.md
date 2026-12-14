# Windows

Windows programs in a Kosmos window, run by Wine in a Linux sandbox of
their own. Agreed on 12 December 2026 (`roadmap.md`, *Windows programs by
Wine in the Linux sandbox*); its four questions answered by Diego on 13
December, all as recommended (`linux.md`, *Windows programs, by Wine*): a
window and a disk of its own, one Wine desktop in it, called *Windows*, and
a package as Android is.

Designed before it is built (`CLAUDE.md`, *How to work here*): this file is
its feature set and its architecture, `docs/windows.html` its window, and
`docs/windows-architecture.png` its diagram, drawn from
`docs/windows-architecture.html`. None of it is built until Diego has
agreed all four.

## Part 1 - What a person can do

- **Open Windows** from the Deskbar or the launcher pad. The first time,
  it sets itself up - a disk in `/Sandboxes`, Alpine and Wine installed
  onto it, Windows' `C:` drive made - with a bar for each step. After that
  it starts where it was left.
- **Run a Windows program**: double-click an `.exe` or `.msi` in Tracker,
  choose Run Program… in the window, or drop the file on the window. A
  sheet names the program and its size first, and says when it was built
  for a processor this machine cannot run.
- **Install a program**: an installer runs in the window like any program
  and installs into `C:`, which is kept on Windows' disk.
- **Open an installed program again**: Programs… lists what is installed,
  each with its icon from Windows, and each has a launcher in the Deskbar's
  menu and the launcher pad under Windows, as Android's applications have.
- **Files**: Downloads is drive `D:` in Windows, read and write; more
  folders can be given in Windows Settings, each read only or read and
  write.
- **Work in it** like any window: typed into, pointed at, the wheel,
  resized with Windows' desktop following the window; Super and Kosmos's
  shortcuts stay Kosmos's.
- **Stop it** from ⋮, or from Sandboxes, where it is a card beside Linux
  and Android.

**Not in the first version**: Direct3D, which needs DXVK on Vulkan and so
waits for venus (`android.md` A9) - programs that draw in 2D work; sound
(A6); a Kosmos window per Windows program (A10's work for Android, shared
when it is built); ARM machines, where Wine needs a translator.

## Part 2 - What it is made of

The premise (`CLAUDE.md`, *kits, servers and drivers supply*): Windows is
the third window on the same sandbox, so almost everything is already
supplied, and the one piece Android and Windows both need - asking the
guest to do something and reading its answer - moves out of `android.lua`
into a library of its own.

### 2.1 The pieces

| Piece | What supplies it | New? |
|---|---|---|
| The sandbox: Alpine on its own disk, processors (A5d), memory, the network | `vmm`, `sandboxes.lua`, `sandboxsetup.lua` | no |
| Wine and its desktop | Alpine's `wine` package; `wine explorer /desktop=Kosmos,WxH` in `cage` | a package |
| The screen, keys and pointer | `sandboxscreen.lua` | no |
| Asking the guest: a request a file, its answer beside it; a file handed to an open window | **`guestcontrol.lua`**, moved out of `android.lua` | **moved** |
| Run, list programs, icons, launchers | **`wine.lua`**, the one door to Windows programs for any Kosmos program, on `guestcontrol` | **new** |
| What a `.exe` says about itself: its name, version, icon and processor | **`pe.lua`**, a reader of Windows' executable format, as `apk.lua` reads an APK | **new** |
| The agent in the guest: runs, lists, removes and reports; every program it starts joins the Kosmos desktop | `windows.sh`, beside Android's `android.sh` | **new** |
| Downloads as `D:` | virtio-fs (`vmmfs.c`), and a `dosdevices` link in the Wine prefix | a link |
| Tracker opening `.exe` and `.msi` | `filetypes.lua` | two types |
| The window: header, Run Program…, Programs…, settings | **`windows.lua`**, an application | **new** |
| Being installed | `tools/packages.py`, as Android is | an entry |

### 2.2 What is C and what is Lua

All Lua. Nothing on Windows' path is new C: the pixels are
`sandboxscreen`'s blit and the monitor's copy, both C already. `pe.lua`
reads a few hundred bytes of a header once per file a person opens.

### 2.3 What travels where

| What | How |
|---|---|
| Windows' frames | the screen region, a count in its header, as Linux and Android |
| Keys and the pointer | the ring in the region's first page |
| Run, list, icons | small files in `/Sandboxes/Windows/control`, when a person acts |
| The program to run | already in a shared folder, or copied into `control` first |
| Files | Downloads and the folders given, by virtio-fs |

### 2.4 One door each

- `guestcontrol.lua` - `request(folder, line)`, `answer(folder, n)`,
  `hand_over(folder, path)`, `handed(folder)`. `android.lua` keeps its own
  functions and calls these; its suites hold that nothing changed.
- `wine.lua` - `run(path)`, `programs()`, `open(program)`, `peek(path)`,
  `launchers(program)`, `room()`.
- `pe.lua` - `read(path)`: name, version, icon, and whether it is 32- or
  64-bit x86, or ARM.

### 2.5 Its busiest path

A Windows program drawing: GDI into Wine's X11 window, Xwayland and `cage`
composing it with pixman, virtio-gpu's flush, the monitor's copy into the
region, the window's blit. Epiphany's path in the Linux window, with less
to draw. Opening a program is Wine's own start, a second or two once `C:`
exists; making `C:` on the first run takes about half a minute.

## Part 3 - How it is tested

- **On the Mac, in the gate**: `pe.lua` held to real executables' headers
  by a host test; `guestcontrol.lua` by Android's suites, unchanged;
  `windows.lua`'s window, its sheets and the `.exe` type by a suite that
  runs no guest.
- **On the M700, by netboot**: Windows set up from nothing; Wine's own
  `notepad.exe` opened, typed into, saved to `D:`, and the file read back
  in Kosmos; an installer run and its program opened from its launcher;
  the times measured.

## Part 4 - Steps

1. **W1 - one door to a guest.** `guestcontrol.lua` out of `android.lua`;
   Android's suites pass unchanged. **Built in 0.12.373** (`testing.md` 18.1271).
2. **W2 - Windows' sandbox.** `windows.lua` on `sandboxsetup` and
   `sandboxscreen`, Alpine with `wine`, `cage` and Xwayland on
   `windows.img`, Wine's desktop in the window, Downloads as `D:`. Proved by
   Notepad on the M700. **Built in 0.12.374** (`testing.md` 18.1272); the desktop
   following the window's size is in the roadmap.
3. **W3 - a `.exe` opened.** `pe.lua`, the sheet, `.exe` and `.msi` in
   `filetypes.lua`, a file handed to the window already open, the agent
   running it. **Built in 0.12.375** (`testing.md` 18.1273), the sheet as
   `pk.sheet`, shared with Android.
4. **W4 - installed programs.** Programs…, icons from Windows' Start menu,
   a launcher each in `/Home/Deskbar/Windows`. **Built in 0.12.376** (`testing.md` 18.1274),
   on `launcherfolder.lua` and `pk.list`, shared with Android.
5. **W5 - a package, and its settings.** `tools/packages.py`, Windows
   Settings: memory, processors, folders, start with Kosmos. **Built in
   0.12.377** (`testing.md` 18.1275).

   How Settings works, decided while building it (14 December 2026):
   - Memory 1, 2 or 4 GB and processors 1, 2 or 4, as drawn, kept in
     `/Home/Preferences/windows` and used from the next start. `--memory`
     and `--processors` still win for one run.
   - **Add Folder…** opens the Open panel in folder mode. Each folder
     added takes the next letter from `E:`, is read only until its row is
     switched to read and write, and has a Remove button. A folder is a
     share the sandbox mounts at `/kosmos/drives/<letter>`, and the agent
     links Wine's drive letter to it at start, taking away a letter whose
     folder was removed.
   - **Four folders at most.** A sandbox had four shares in all, and
     Windows used every one of them: the Alpine image, its own folder, the
     control folder and Downloads. A sandbox now has eight (`vmmproto.h`
     version 5): on ARM four more interrupt lines; on a PC IOAPIC pins 16
     to 19, which the MP table lists as lines of their own. The guest's
     command line went from 512 bytes to 1024 for their names.
   - Start with Kosmos is the Startup list's, as Android's switch is.

Each step is a revision with its suite, as every other application's are.
