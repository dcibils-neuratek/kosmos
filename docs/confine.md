# Each program in its own folders

Designed 14 December 2026. **Parked the same day** (Diego: "this is good
but lets park this feature for now. i want to focus on release 1
roadmap"). C1 to C3 are built since, and C4 in part: each step below says.

Diego, the same day, on the sandboxes: "Meaning we can make our os very
safe for running sandboxed apps", "Today cybersecurity is a big problem so
sandboxing apps means whatever happens inside the sandbox it won't affect
the host". Then: "yes, write up the design".

**Taken up again on 29 December 2026**, for Release 1 (Diego: "yes"), when
Kosmos was decided to be security first (`security.md`, X6).

## In short

Kosmos says a program reaches only what it was handed. For files that is
not true today. The program runner mounts all of `/Home` for every program
it starts, so any application can read, change or delete every file a
person has. This design changes that:

- Each program is handed **its own folder**, the folders it **declares**
  by name (Music its music, Photo Viewer the photos), and the files a
  person **gives it**: chosen in the Open panel or dropped on its window.
- Tracker, the Terminal and a few other system applications are still
  handed all of `/Home`, because looking after files is their job.
- The mechanism is a capability that reaches part of the disk: a
  **narrowed door**. Nebula learns one thing, a word carried by a
  capability (a *badge*), and `diskfs` learns to answer each request only
  inside the folders that word stands for.
- The Open and Save panel moves into a process of its own. It is the one
  piece that has to see everything so the program asking does not.

What a person sees does not change: the same windows, the same paths, the
same Open panel. What changes is what a program that misbehaves can do. It
can lose its own folder and the files it was given, and nothing else.

## What exists

**The runner mounts `/Home` for everyone.** `run_main` in
`user/init/init.lua` builds a program's namespace from what the shell
handed it, and `req.disk` is the whole of `/Home`:

```lua
if req.disk then
  ns.mount("/Home", req.disk, "/Home", "disk")
  ns.mount_system_apps(req.disk)
end
```

Nothing a program declares changes that. `spawn_grants` hands out the
camera, MIDI, the keyring and the rest by declaration, but the disk is
always there. The News lane found it on 6 December: `newsd` could see all
of `/Home`, and `roadmap.md` asks for it narrowed before News ships.

**`diskfs` already has narrowed doors, three of them, fixed.** A *door* is
a second endpoint into the same server, served by a thread that stamps a
secret word on what it forwards, so the main thread knows the request came
through that door and answers it only inside the door's folder
(`user/servers/diskfs.c`, `struct door`):

```c
static struct door doors[] = {
    { "Keyring", -1, 0, false, 0 },
    { "Home/Cache/Maps", -1, 0, false, 0 },
    { "Home/Models", -1, 0, false, 0 },
};
```

That is the keyring's own folder, the map tiles' cache and the language
models. Each one is compiled in and costs a thread. The idea is right, and
this design makes it general: any folder, as many as are asked for,
without a thread each.

**A capability can already be narrowed.** A memory capability carries
`readonly` (`kernel/ipc.h`, `SYS_MEM_READONLY`, W7a): a region passed on
read-only stays read-only in whoever it is passed to. A badge is the same
kind of idea for an endpoint.

**Other things every program was handed**, until C7: `/Sandboxes`,
`/Models`, the GPU's and USB's drivers, `/Devices/disks` (the SATA disks'
raw blocks), `/Devices/wifi`, and the screen. `/Devices/blocks` reads raw
sectors of any stick except `/Home`'s own partition (`roadmap.md`, K7).
Raw blocks get round every folder rule there is, so step C7 narrows them
too.

## What a program is handed

| What | Who gets it | How |
|---|---|---|
| Its own folder, `/Home/Library/<name>`, read and write | Every application and program | Made by init the first time it starts |
| Its preferences, `/Home/Preferences/<name>` | Every one | `prefs.lua` already keeps one file per name |
| Folders it declares, `-- kosmos: folders Music Photos` | Whoever declares them | Read from the header, like `needs` |
| A file or folder chosen in the Open or Save panel | The program that asked | The panel's process hands over a narrowed door |
| Files dropped on its window | The window they were dropped on | Tracker, which holds them, hands over a narrowed door with the drop |
| All of `/Home`, `-- kosmos: folders all` | Tracker, Terminal, the IDE, Packages, Transfer and the desktop | Granted only to a system application, as the keyring is (`keyring_grant`) |
| All of `/Home`, the shell's | A console program started from a prompt | Unchanged: a person typing `cp` names the files with their own hands |

A program sees the same paths it would see today, only fewer of them.
Music handed `/Home/Music` reads `/Home/Music/Album/01.flac` as it does now.
`ls /Home` in a confined program lists only the folders it was given, so
a program never meets a path that exists for others and fails for it.

**A declared folder is a request, never a grant by itself.** For an
application in the image or in `/Kosmos/Apps`, the build is the one who
put the declaration there, so it is honoured. For one installed from a
package or copied into `/Home`, the declaration is honoured for its own
data folders (its name under `/Home/Library`) and nothing wider until the
consent step (`per-launcher permissions`, roadmap) asks the person.

## How it works

### C1. A badge on an endpoint capability (Nebula) - built, 0.12.544

A capability to an endpoint may carry a 64-bit word, the badge. The
kernel puts it in every message sent through that capability, in a field
of its own that a sender cannot write. A receiver reads who it is
answering from it.

- `SYS_CAP_BADGE (cap, word) -> new cap`: a copy of an endpoint capability
  with a badge. Allowed only to a process with the right to serve the
  endpoint, so a client can neither choose a badge nor change its own.
- Passing a badged capability passes the badge, as passing a read-only
  region keeps it read-only.
- `struct message` gains a `badge` field the kernel fills on delivery.
  Every image is rebuilt, which `protostamp` already enforces.

Three things the drawing had missed, found as C1 and C2 were built:

- **Only the server may set a badge** (0.12.545). C1 let any holder of an
  unbadged capability choose one. Every program holds `/Home` unbadged until
  C4, and badge 1 is the keyring's, so a program could have read `/Keyring`.
  C2's test found it before C2 gave the badges a meaning in any build.

- **A pulse carries no badge**, since pulses of one code are merged, so none
  is sent through a badged capability. Without that a confined program could
  tell `diskfs` that another process had ended.
- **A badge is read with its endpoint or not at all.** Two threads of one
  program can drop a capability and put another in its slot while the kernel
  reads it, and a badge missed then would be full access. A badged capability
  names its endpoint in a field of its own, and its slot counts its changes.

This is seL4's badged endpoint, and a small change to `ipc.c` and the
capability table. The kernel learns nothing about files: a badge is a number a
server chose, delivered faithfully. It belongs in Nebula because it is a
property of a capability, and only the kernel can make one that cannot be
forged.

### C2. Narrowings in `diskfs` - built, 0.12.545

`diskfs` keeps a table of **narrowings**. Each one is a short list of
paths, each read-only or read and write. A request arriving with badge `n`
is answered only inside narrowing `n`. Badge 0, the unbadged capability,
is all of `/Home` as today.

- `DISK_OP_NARROW` takes a list of paths and returns a badged capability
  for them. Every path must be inside what the asker's own badge reaches,
  so a program can hand on less than it has, never more. A program holding
  `/Home/Music` may hand a child `/Home/Music/Album`, and asking for
  `/Home/Documents` is refused.
- Every operation is checked against the narrowing. That covers every
  path a request names: a rename's destination, a listing, a getattr on a
  parent, a query, a watch, a lock. `diskfs` keeps no open files, so each
  read and write names its path again and is checked again. An operation the
  check does not know is refused. Paths are taken apart
  into components before the check, so `..` and doubled slashes cannot
  climb out. kfs has no links to follow.
- The three fixed doors become three narrowings made at boot, and their
  threads go.
- A narrowing belongs to the process that asked for it, or to the one that
  process names with `DISK_OP_NARROW_FOR`, sent once through the new
  capability: init makes a door before the program it is for exists. When
  that process has ended, `diskfs` uses the entry again for another, with
  its generation bumped so an old badge cannot reach the new list. It asks
  Nebula who has ended, as its locks do, so init sends no pulse.
- A program that reaches only part of the disk may have 256 at a time, so it
  cannot fill the server's memory. One that holds all of `/Home` has no limit.
- The code is `user/servers/narrowing.c`, apart from the server and tested on
  the Mac (`tools/test_narrowing.c`).

The check is a prefix comparison on a path already split into
components, a few hundred nanoseconds against a round trip of tens of
microseconds. It is in C, in the server that already walks the path.

### C3. The namespace kit - built, 0.12.546

- A narrowed door is mounted at its own paths: `ns.mount_narrowed(cap,
  paths)` puts each path where it belongs under `/Home`.
- The folders above a mounted path are made up by the kit, so `ls /Home`
  in Music shows `Library`, `Music` and `Preferences` and nothing else.
- `fs.narrow(paths)` lets a program hand on part of what it has: to a
  child it starts, or to another program in a message.

### C4. What init hands out - the first programs, 0.12.546

A program says what it uses in its opening comment, and is given that:

    -- kosmos: folders Chat, Cache/Maps read, Preferences/servers read

Paths are below `/Home`, separated by commas, and `read` after one gives it to
read only. `none` declares nothing more than every program gets: its own
`/Home/Library/<name>` and `/Home/Preferences/<name>`, six shared settings to
read (the appearance, the clock, the keyboard, the file types, the themes and
the certificate authorities), its own file, and the file it was started with.

**A window without the line gets `none`, since 0.12.568.** All of `/Home` goes
to a program that says `folders all`, and only when the image carries it: on
the disk those words give nothing (`IMAGES.declared`). Twelve windows say it:
Tracker, Terminal, the IDE, Packages, Transfer, System Monitor, Get Info,
Notifications, the launcher pad, the Deskbar, the desktop and the Open panel.
`x86-confine` asks the running system for every line.

A package that reads files of one it depends on names that folder, as in
`folders Apps/Toylib read`. `depends` gives no access by itself.

A console program without the line gets what its starter has. At a prompt that
is what the person has, so a script from the internet run there reaches all of
`/Home`. What it may use of the devices is asked (D7, 0.12.574).

What each needs was recorded: with the boot word `opt/kosmos/touched=1` the
disk server says every program's folders, once each, and `tools/touched.py`
gathers them over a run of the suites. `tools/touched.py --check` names what a
program used outside its line.

**Still open: what a held program can ask others to do for it.** Until C5b, a
held program is not a boundary for one that has been broken into.

The rest of this section is the design as drawn.

`spawn_grants` decides the disk the way it decides the camera:

1. Make `/Home/Library/<name>` if it is not there.
2. Narrow the shell's capability to that folder, the preferences file and
   the declared folders.
3. Hand all of `/Home` only to `folders all` from a system application.
4. A console program started from a prompt keeps what the shell has.

Every application's header is read and given its `folders` line, as part
of this step. The ones that live in one folder today keep it as declared:
Mail `/Home/Mail`, Chat `/Home/Chat`, Music `/Home/Music`, Photo Viewer
`/Home/Photos`, the Screen Recorder `/Home/Captures`, the SNES `/Home/roms`,
Windows `/Home/Downloads` and its shared folders.

### C5. Drops carry a door - built 0.12.555

A drag from Tracker carries paths today, and the window that takes it
reads them through its own `/Home`. With confinement it cannot. So the
source of the drag, which holds the files, narrows a door to exactly the
dropped paths, read and write, and the drop carries that capability. The
window manager passes it on with the `drop` event, and the window mounts
it. The paths in the event stay the same, so `windows.lua`'s `copy_in`
and Mail's attach work unchanged.

**As built**, the source narrows nothing, because the panel's program already
hands files over (C6). The window manager notes which files a person dropped
on a window or pasted into it, and what their source reaches
(`panels.offer`). `wmproto` then asks for them before the program hears of
the drop or the paste (`panel.given`), and `filepanel.lua` gives a capability
to those files. No application changes a line.

- A source held to its folders passes on only what it reaches, and only as it
  reaches it. For a copy this is looked up when the copy is made, since the
  source may have ended before the paste.
- The files go over in groups, because one capability takes about a thousand
  bytes of paths.
- A program that is not held asks for nothing.

### C5b. What a held program may ask of others - built 0.12.548

A held program reaches its folders alone, and could still ask a program that
reaches everything. Three did as they were asked:

| Asked | How a held program used it |
|---|---|
| The window manager, to start a program | `cp /Home/Private/x /Home/Chat/x`, or itself with a private file named |
| A notification's button, which starts a program with a line of arguments | The same, once a person pressed it |
| Another application's controls (`automate.lua`) | Pressed Tracker's buttons, or typed in a Terminal |

The rule: **what a held program asks for is done with what it holds.**

1. **`diskfs` says what a process was given.** `DISK_OP_HELD` with a process's
   id answers its paths, to a caller that reaches all of `/Home`. It knows
   them from `DISK_OP_NARROW_FOR` (`ns.held`).
2. **A child of a held program is held under its own process**, also when it
   declares nothing: it is given its starter's list, narrowed again.
3. **The window manager starts a program with what its asker holds**
   (`IMAGES.home`, `D.asker` in `wm.lua`).
   - A file of `/Home` named in the arguments has to be one the asker reaches.
     Otherwise the start is refused and names the file. A path with `..`, or
     one inside another word, is refused as well.
   - A program with a `folders` line starts with its own folders.
   - A console program without one starts with the asker's, so `cp` copies
     inside them. So does a Terminal that is told what to run.
   - Another window without a line keeps `/Home`: the person drives it.
4. **A notification's button acts for the program that posted it**, by the
   folders its line gives it.
5. **Pressing another application's controls asks the person**, once for each
   application, as for a program from outside `/Kosmos` (`wm/consent.lua`).
   The design had a permission in the header for this. The question existed
   already, and the person decides rather than the program's author.

What is given up: a held program cannot show a file in Tracker that it does
not reach.

Still open: a window without a `folders` line reads its own arguments, and one
that acts on them without a person would act with all of `/Home`. That ends
when every program has a line (C4). `show = true`, which hands words to a
window already open, is not checked: the applications that listen take the
name of a page.

`x86-confine` tries each of these from a held program and from one that
declares nothing, the notification's button pressed with the mouse.

### C6. The Open and Save panel in a process of its own

The panel is drawn inside the application's own process today
(`panel.lua`), reading `/Home` itself. A confined program cannot list
`/Home`, and must not be able to, or the panel would be the hole in the
wall.

So the panel becomes a server, `panels`, started by init and handed all
of `/Home`. A program asks it to open; it draws the sheet as a window
attached to the asker's window, the person chooses, and it replies with a
narrowed door to what was chosen. A Save hands a door to the new file's
name, and to its folder only if the panel's "folder" mode was asked for.
This is what the security literature calls a *powerbox*. macOS's sandbox
does the same with its Open panel.

The panel's look and every agreed step in `docs/openpanel.md` stay as
they are. It is drawn by a different process, from the same `fileview`
and `sidebar` code.

**Recents need remembering.** A program that was given a file yesterday
expects it in its Recents today. `panels` keeps, per program, the files
it handed out, and hands them again when the program starts. A Privacy
page in Preferences can list and remove them later.

**How it is built, from the code as it is on 31 December 2026.** The panel
is one function, `open(spec, mode)` in `user/lib/panel.lua`, and every caller
goes through `panel.open`, `panel.save` or `panel.folder`. So the callers
keep their line and the library becomes the asking half:

1. **The drawing half becomes a program of the image**, started by the window
   manager for the process that asks, and handed all of `/Home`. It knows
   who asks from the kernel (`sys.sender`), never from the message.
2. **The answer is a path and a capability**, narrowed to that path
   (`ns.narrow`) and made the asker's (`ns.narrow_for`). The library mounts
   it and then calls `on_choose`, so the application opens the path as today.
3. **`filter` and `opens_folder` are functions, and cannot cross.** They
   become a list of name endings in the request. Each caller's is read and
   changed; one that is more than a list of endings is written down here.
4. **`start` is a wish.** The panel opens there without telling the asker
   whether the folder exists.
5. **The asker's window waits as it does now** (`chooser:run()`), and a
   panel whose asker has ended closes itself.
6. **An application that keeps writing beside its file** - the Text Editor's
   copy before a save, the IDE's project folder - has to be found first, by
   `tools/touched.py`: a door to one file does not reach its folder.

Order: the request and the program with one caller (the Text Editor), its
suite, then the rest, then `folders` lines for the applications this lets be
held. Recents last.

**Built (0.12.552 to 0.12.554).** `panel.lua` asks, `filepanel.lua`
draws with `panelview.lua`, and `wm/panels.lua` stands between them: it starts
the panel, takes the answer from that process alone and passes on the
capability that came with it. Every application asks this way, and lists the
`endings` it opens where it had a function.

- A program that is not held gets the path and uses it as before. One that
  already reaches the path gets no second capability.
- **Only a person presses the panel.** A held program, or one from outside
  `/Kosmos`, is refused its buttons (`wm/consent.lua`), or it would choose its
  own file. An automation is still asked about, as with any application.
- An application waits while its panel is up. Its close button, Super+Q and
  the switcher's Q bring the panel to the front: the window manager would
  otherwise end it for not answering, and unsaved work with it.
- The disk server lists what a process holds in pages, because a program
  that had opened some twenty-five files no longer fitted in one reply.

Still to do: a program the held one starts from its own prompt does not reach
the files the panel gave, since `ns.narrow` takes paths from one capability.

**Open Recent asks again.** `panel.keep(path)` remembers a file the program
reaches at that moment, whether it came from the panel or from Tracker, and
`panel.again(path)` gives it back another day. `filepanel.lua` does both
without a window. It keeps a list for each program in `/Answers/files`,
64 files at most, which no held program reaches, and it checks with the disk
server what the program holds before it remembers anything. Nothing is handed
over when a program starts, so an old file is out of its reach until it asks.

- The list counts for the program's exact files (D7, 0.12.574). A program whose
  files changed starts with an empty one.
- A file deleted and made again under the same name is given back too.
- App Access shows the list, and Take Back takes a file from it (0.12.575).

**Write is held since 0.12.556.** It reaches its kept copies, its templates
and the person's spelling words, and nothing else until a person chooses a
file. It used to save a new document as `/Home/Untitled.write` and export a
PDF or a Word file beside the document without asking. It asks now, and fills
in the name. A Word file it opens gets no path of its own until Save asks for
one.

**A program that steps through a folder says `neighbours`** (0.12.557,
Preview the first). With the file it is started with, or that a person
chooses, it gets that file's folder to read, and what is below it. A file in
`/Home` itself brings no folder, nor does one in `System`, `Library` or
`Preferences`. A held program that starts such an application passes on a
folder only when it reaches that folder.

The limit of it: a person steps from the file they opened to another one, and
opens that one in the Text Editor. The Text Editor gets it to read only, as
Preview has it, and the person has to save under another name.

**Photo Viewer is held since 0.12.558**, to `Photos`, the Trash and the
folder of the picture a person opens, which it only reads. It turns, deletes,
copies and replaces pictures beside the one it shows, so it asks the first
time: "Let Photo Viewer change Downloads?" (`panel.change`). `filepanel.lua`
shows the question, with the same window an automation's question has
(`question.lua`), and only a person can answer it. The answer lasts until the
program ends. Only a program whose line says `neighbours` may ask, and never
for `/Home` itself: there it asks where a copy goes, and writes its spare file
in its own library.

**Xavier is held since 0.12.559**, to its conversations, the models, the
Trash and the three settings files of its services. `models`, which it starts
to search and download, is held to the models folder.

**Eight more are held since 0.12.560**: Passwords (no folder of its own),
Network, Backlog, Quick Settings, Automations, Welcome, Servers and Sandboxes.
Three of them hand names of folders to a program that reaches all of `/Home`:
Servers to `smbd`, Sandboxes to `sandbox`, Automations to `autod`. A fault in
one of those three could still name any folder. Nothing on the disk reaches the
lists they keep, since 0.12.574: only Kosmos's own programs may use those names.

**Mail is held since 0.12.561**, with its settings window: the mail, the
contacts, the Trash, its settings and the filter lists. WebKit makes the
folders above its rules one by one, and `/Home/Settings` did not exist for a
held program, so it kept no rules. The Storage Kit now answers that a folder
above one the program was given is a folder.

**Cafesa3D and Groove are held since 0.12.562.** Cafesa3D reads the folder of
the scene opened, for its textures, and asks with `panel.change` before it
writes a material's file beside an export. Groove has its project's folder
and `Music`. Preview and Cafesa3D also read `Translators`, where a person
puts a format's reader; Preview had lost it in 0.12.557.

**Nine more are held since 0.12.563**: Preferences (`Preferences`,
`Wallpapers`), Music, Video Player, Paint, Solar System, Doom, Quake, Quake III
and Super Nintendo, whose saves go to its library when it may not write beside
the ROM.

**JetSki is held since 0.12.564**, to `Downloads`, `Favorites`, its settings and
the filters', and the folder of a page opened from the disk. Its web processes
get nothing of `/Home`, as before. Its network process had all of it; it gets a
capability of its own for each of a few folders (`networkFolders` in
`ProcessLauncherKosmos.cpp`: JetSki's settings, the filters, the site icons and
Downloads, with POSIX's settings and the authorities to read) and one for each
page a person opens from the disk. One opened while it runs arrives on an
endpoint, and the load waits until the network process has it. A private
window's still gets nothing. A path typed in the address field that JetSki may
not read brings up the Open window in that folder.

**Linux, Android, Windows, Drives, the window that says a program did not
start, and `filters` are held since 0.12.566.** The first three reach their
image, their disk, their control folder and Downloads. Windows also reaches the
folders a person gives it in Windows Settings.

**A sandbox's monitor is held too.** `fs.vm_start` handed it all of `/Home`
when it had one folder to share, and refused a held program, which has no whole
`/Home` to hand on. It now makes one capability for the folders and one for the
disk (`ns.narrow`), and each ends with the monitor. A guest that breaks out
into its monitor finds its shared folders and its own disk.

The folders a program shares may have come to it one by one: its line's, and
one from the Open panel. `DISK_OP_NARROW` takes a path when the capability
asked through reaches it, or when another program gave the asking process a
narrowing that does. What the process narrowed by itself does not count, so a
narrowing still makes nothing wider than itself.

**Sixty-four console programs and Launcher Editor are held since 0.12.567.**
Most declare `none`: they read the hardware, a server or the network. `acpi`,
`llm`, `profile`, `report`, `score` and `tiles` name the folder they keep
things in. What is left without a line is meant to reach what the person who
types it reaches: the file commands (`cat`, `cp`, `ls`, `rm` and their kind),
the remote shells, `pkg` and the other programs that install, and the ones
that start other programs.

A held program may read `/Home/.super`: the disk's size and free space, with no
name in it. `.device` and `.programs` stay refused; System Monitor reads both,
so it is not held yet. Init makes a program's own library folder and only the
parents of the other paths, since a path may be a file.

A program that put the ending on a name after the Save panel answered wrote
a path it was not given. The panel puts it on now: `endings`, or the ending
of the `as` chosen.

A window's worker copies the program's mounts when it starts. `window:ask`
now tells it of the files given since, with the next job.

The Storage Kit, which C code opens files through, had the same fault: it took
a table of 32 mounts at the start, each path under 64 characters. A held
program's files go to it one by one now (`storage_give`), any number of them
and as long as a path may be.

The Text Editor and the PDF Viewer have their lines now. What the Text Editor
gives up: a link to a file beside the document opens the panel in that folder
instead of the file. Show in Tracker still works, because a held program may
have Tracker show the folder of a file it reaches (`IMAGES.shows`).

### C7. The rest of what every program is handed - built 0.12.569

Eight doors went to every program. Each goes now to a program that asks for it
in its `needs` line:

| Word | Door | Who may have it |
|---|---|---|
| `blocks` | `/Devices/blocks` and `/Devices/disks`: a stick or a disk, read underneath its files | A program of Kosmos's own |
| `usb` | `/Devices/usb` | A program of Kosmos's own |
| `gpu` | `/Devices/gpu` | Any that asks |
| `wifi` | `/Devices/wifi` | Any that asks |
| `discovery` | `/Discovery` | Any that asks |
| `sandboxes` | `/Sandboxes` | Any that asks |
| `models` | `/Models` | Any that asks |
| `doors` | All of these, the camera, MIDI, Bluetooth and the map's tiles | A program of Kosmos's own that starts others: the window manager, Terminal, the IDE, `telnetd`, `sshd`, `autod` and `autoscript` |

The block drivers already refused a read of the partition `/Home` is on. What
any program could read was every other partition and stick.

A console program of Kosmos's own with no `folders` line, such as `cp`, has
`/Sandboxes` and `/Models` as it has `/Home`: whatever its starter has.

`tools/check_needs.py` fails a program whose libraries use one of these doors
when its line does not ask for it.

A program on the disk that asks gets what the third column says once a person
allows it (D7, 0.12.574). One thing stays open: every program still has the
screen, for the reason written where it is granted.

### C8. A suite that tries to get out

`x86-confine`: a program declared with one folder tries to reach every
other way. It reads `/Home/Documents`, renames its own file to
`/Home/Documents/x`, opens `../../Documents`, asks for a narrowing wider
than its own, puts a badge on its badged capability, sends its door to a
child and checks the child cannot widen it, keeps a file open after its
narrowing is dropped, and reads `/Devices/disks`. Every one must be
refused. A second part checks that a drop and an Open panel choice do
reach the file, and that Tracker and a Terminal still see everything.

## What breaks

- **Every application that reads a folder it never declared.** The
  audit in C4 finds them. A missed one fails loudly, "no such file", in
  its suite or at first use, which is the safe way round.
- **The Open panel in tests.** Suites that click through the in-process
  panel will drive a separate window. `apptest` gains a way to answer it.
- **Installed applications** (Doom, Quake, JetSki and the rest) are linked
  with their own copy of the runtime, so `make apps` rebuilds them once,
  as for any protocol change.
- **JetSki's downloads and uploads** go through the panel and the
  Downloads folder, which it declares.
- **Scripts in Automations** (`docs/automations.md`) that touch files run
  as their task and need the folders they name.

## Decisions for Diego

1. **Badges in Nebula, or a list in `diskfs`?** The other way needs no
   kernel change: init tells `diskfs` "process 91 may see these folders",
   and `diskfs` checks `SYS_SENDER`. It is simpler, and it is authority by
   identity: a program could not hand part of what it has to a child or
   to another program, and the keyring's rule is "by door, never by a
   caller's name". **Recommended: badges.**
2. **Where a program's own folder lives.** **Recommended:
   `/Home/Library/<name>`**, one folder for every application's data, as
   macOS has it. The folders that exist (`/Home/Mail`, `/Home/Chat`) stay
   where they are, as declared folders.
3. **Who gets all of `/Home`.** **Recommended: Tracker, Terminal, the
   IDE, Packages, Transfer, and the desktop itself** (the Deskbar, the
   desktop's icons), all system applications. Transfer is there because it
   sends and fetches files anywhere a person points it.
4. **Console programs from a prompt keep the shell's `/Home`.**
   **Recommended: yes.** Whoever types a command names the files.
5. **The Open and Save panel in a process of its own.** It changes how
   `docs/openpanel.md` is built, never how it looks. **Recommended: yes**;
   without it a confined program has no way to open a file it was not
   born with.
6. **Recents remembered across restarts by the panel's process.**
   **Recommended: yes**, with a Privacy page to see and remove them later.
7. **When.** **Recommended: C1 to C4 and C8 right after the agreed queue
   and before News ships**, then C5 to C7. C1 to C4 alone already close
   the hole for every program that declares its folders.

## Steps

| Step | What | Where |
|---|---|---|
| C1 | Badged endpoint capabilities, a guest test that a badge cannot be forged, changed or removed | `kernel/ipc.c`, `kernel/syscall.h`, `tests/` |
| C2 | Narrowings and `DISK_OP_NARROW` in `diskfs`; the three doors become narrowings | `user/servers/diskfs.c`, `diskproto.h` |
| C3 | Mounting a narrowed door, made-up parents, `fs.narrow` | the namespace kit, `files.lua` |
| C4 | init hands out folders; every header audited | `user/init/init.lua`, every app |
| C5 | Drops carry a door | `tracker.lua`, `fileview.lua`, `wm.lua` |
| C6 | The Open and Save panel in its own process and remembered Recents (built) | `user/lib/panel.lua`, `user/bin/apps/filepanel.lua`, `user/lib/wm/panels.lua` |
| C7 | Raw blocks, `/Sandboxes`, `/Models`, USB and the GPU only by declaration | `user/init/init.lua` |
| C8 | `x86-confine` | `tools/run_confine.py` |

## What this does not cover

- **The consent step.** A person deciding what an installed program gets
  (`per-launcher permissions`, roadmap) sits on top of this. Without
  narrowed doors there is nothing smaller to grant.
- **The network.** It is already by declaration (`needs network`); per
  host rules are a later idea.
- **A review of Nebula's and `vmm`'s attack surface.** A bug in either
  lets everything out whatever this design does. That review is its own
  piece of work.
