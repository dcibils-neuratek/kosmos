# Android on Kosmos

The Android application, Android on Kosmos: Android's screen in a Kosmos window, and Android's
applications installed, opened and removed from Kosmos as if they were its
own. It is step A8 of `docs/android.md` ("Android as Kosmos sees it"),
drawn before it is built. Diego, 11 December 2026, asking where its mockup
was: "yes, draw the Android app".

What it stands on was agreed on 29 November (`android.md`, D1-D7): Waydroid
in a Linux sandbox and a disk of its own, SwiftShader, F-Droid first and
Google Play offered at setup, one Android screen in one window, and a Kosmos
launcher per Android application. Drawn in `docs/androidapp.html`; what it
stands on in `docs/androidapp-architecture.png`, from
`docs/androidapp-architecture.html`. **Agreed on 11 December 2026, AA1
to AA5 as recommended** (Diego: "all as recommended"). **Being built**: the sandbox screen kit
(2.3) in 0.12.361; the Android package with a small application, the
wheel and a dropped APK in 0.12.359-0.12.360 (`android.md`, *The Android
package*).

---

## Part 1. What a person can do

1. **Set Android up once.** The first time it opens, a sheet asks two
   things and has one button: where its applications come from (F-Droid,
   or Google Play as well), and how much room it gets (16 GB, 32 GB or
   64 GB on `/Sandboxes`, the drive Linux's disk is on). Set Up makes the disk, installs Alpine and
   Waydroid, and starts Android, each step with its own bar.
2. **Use Android in a window.** Android's own screen fills the window
   under the header, at the window's size: its home screen, its
   applications, its notifications. The pointer works as a finger, the
   keyboard types, and the wheel scrolls.
3. **Go back, home, or to recent applications** from three buttons in the
   header, the three Android puts at the bottom of a phone. Escape is Back
   as well.
4. **Open an Android application from Kosmos.** Every installed Android
   application has a launcher in the Deskbar's menu under Android and in
   the launcher pad, with its own icon and name.
   Opening one starts Android if it is stopped and brings that application
   to the front of the window.
5. **Install an APK.** Double-click an `.apk` in Tracker, choose Install
   APK… in ⋮, or drop the file on the window. A sheet shows the
   application's icon, name, version and size before Install. F-Droid,
   and Google Play if chosen, install the usual way inside Android.
6. **See and remove what is installed.** Applications… in ⋮ lists every
   Android application with its icon, version and size. Remove takes it
   out of Android and its launcher out of the menu. Removing from inside
   Android does the same.
7. **Share files.** Kosmos's Downloads is Android's Download folder, both
   ways: a picture saved in Android is in `/Home/Downloads`, and a file put
   there is in Android's Files.
8. **Stop it, and choose how it runs.** Stop Android in ⋮ ends it and
   gives its memory back. Android Settings… has its memory (3 GB), whether
   it starts with Kosmos, and the disk's size and room left.
9. **Take a screenshot** of Android's screen into `/Home/Captures`, from ⋮.

What it does not do, not yet: a Kosmos window for each Android application
(A10); copy and paste between Kosmos and Android (L5, Linux's, which
Android gets through the same door); sound (A6); applications that check
Play Integrity, which refuse every Android that is not a certified phone
(`android.md`, *Everything else Android needs*).

---

## Part 2. The architecture

### 2.1 Its shape

A **canvas window** (`hig.md` 2.1): Android draws everything below the
header, and the header is the window's only chrome. The subject is
"Android on Kosmos", and the sub-line says its state: Starting, Running, Stopped,
or what setup is doing. The tools are one group of three, Back, Home and
Recent Applications, then Install APK…, then ⋮ (`hig.md` 3.3).

⋮ holds, in groups (`hig.md` 4.2):

- **Android on Kosmos**: Applications…, Install APK…, Screenshot, Stop Android (Start
  Android when it is stopped).
- **Files**: Show Downloads.
- **Go**: Back, Home, Recent Applications, with Escape for Back.
- The foot: Android Settings… on the right.

**Built in 0.12.364**: the canvas window, its header's Back, Home and
Recent Applications (KEY_BACK, KEY_HOMEPAGE and KEY_APPSELECT through the
input ring; the guest's keyboard declares keys to 580 for the last), Install
APK and ⋮ with Android on Kosmos, Go and Files, Escape as Back, and Control
O, H and R. Android's own navigation bar is hidden (`qemu.hw.mainkeys=1`).
The sub-line is Starting while Linux and Android come up, Running with a
green dot once Android says what is in front, and Stopped with a grey one.
**Applications..., built in 0.12.365**: the sheet over the window, each
application's icon, name, package, version and size, Open for Android's
own and Remove for the rest, read from what the agent records beside each
icon (`pm list packages -3`, `dumpsys package`, `du`). Remove runs `pm
uninstall` as Android's shell user: as root, Android 13 finds no calling
package and throws. **The Install sheet, built in 0.12.366**: a drop, Install APK... and
`--install` all ask first. `lib/apk.lua` reads the manifest's binary XML
and the resource table for the label and the icon, `zip.read_some` takes
both from one read of the archive, and `android.peek` is the door. An APK
with native code only for a processor this machine lacks has Install
dimmed. **Screenshot and Android Settings..., built in 0.12.367**:
Screenshot (Control Shift S) writes Android's screen as
`/Home/Captures/android-<time>.png` with `gfx.encode_png`, and says so in a
banner that opens it. Android Settings..., ⋮'s foot, keeps the memory in
`prefs.open("android")`, used from the next start, and Start with Kosmos
in the startup list, through `startup.set`, which Preferences' Startup page
reads too. The disk's room comes from the agent, which writes `df` of
Waydroid's folder to `room.txt` in the control folder every ten seconds,
and `android.room()` reads it. **A launcher per application, built in
0.12.368**: `android.launchers(program)` keeps `/Home/Deskbar/Android` to
one launcher per application, each starting Android on Kosmos with
`--open PACKAGE`, titled with the application's name and drawn with its
own icon, which the library scales to 64 by 64 into the control folder's
`icons/`. The window calls it every ten seconds while Android runs, and it
does nothing while the list is the one it last saw. `gc:icon` in the kit
draws a name that is a path as that picture at any size, so the menu, the
launcher pad and the dock show Android's icons with no change of their
own. A launcher opened while the window is open asks it to bring the
application forward; opened without it, the window starts Android and
opens the application once it is up. **The `.apk` type, built in
0.12.368 as well**: Android on Kosmos says `opens apk`, the file types kit
names it Android application with Packages' icon and Android's MIME type,
so Tracker's double-click and Open with hand the window the APK's path and
it asks with the Install sheet. A second copy opened while the window is
open hands the path over through the control folder's `handed/`
(`android.hand_over`, read by `android.handed` once a second) and goes.
**The setup sheet, built in 0.12.369**: the first time, before any disk
exists, the window asks where applications come from and how much room
Android gets (16, 32 or 64 GB, with the drive's free space from its
superblock, `android.free()`), and makes nothing until Set Up; Cancel or
Escape closes it. `life:resize` sets the disk's size, and `--disk MB`
replaces the choice for a suite. F-Droid 2.0.3's APK, pinned by its size
and SHA-256 from F-Droid's index, is fetched by `android_image.py` and
carried in the package as `fdroid.apk`; the window installs it the first
time Android is up and remembers it did, so F-Droid removed stays removed.
**Google Play is offered and dimmed**: it needs LineageOS's GApps images, a
second download of about a gigabyte that the package does not carry yet;
the sheet takes it once a `gapps` folder is beside the images. That
package is a step of its own, for Diego to decide. The Linux window
carries nothing of Android's any more.

### 2.2 Every piece, and what supplies it

| Piece | Supplied by | New? |
|---|---|---|
| The header, ⋮, the sheets, the Applications list | the UI kit: `ui.header`, `win:open_app_menu`, sheets, rows (`hig.md` 1.1) | no |
| Android's screen in the window, at the window's size | **the sandbox screen kit**, `lib/sandboxscreen.lua`: the screen region wrapped as a surface, blitted when its frame count moves, the size following the window | **new, moved out of `linux.lua`** |
| Keys, the pointer and the wheel to Android | the same kit: the input ring in the region's first page, events held while the ring is full | **moved out of `linux.lua`** |
| The sandbox: its memory, disk, folders, network, start and stop | the sandboxes library (`lib/sandboxes.lua`) and the monitor, `vmm` | no |
| Setup's disk, Alpine on it, and its bars | `sandbox disk new` and the Linux setup stages, which `linux.lua` runs today | **moved into the sandbox screen kit's setup half, or a `sandboxsetup.lua` beside it** |
| Android itself | Waydroid in the guest, the `arm64_only` images (`android_image.py`), `android.sh` | no: A2 |
| Install, remove, list, open an application | **the Android library**, `lib/android.lua`: `install(path)`, `remove(package)`, `apps()`, `open(package)` | **new, a kit from the start** |
| The requests reaching Waydroid | a folder of the sandbox's own, `/Sandboxes/Android/control`, shared read-write; the guest's agent, a loop in `android.sh`, runs `waydroid app install` and the rest and writes the answer beside the request | **new: the agent's loop** |
| An application's name and icon | Waydroid writes a `.desktop` file and a PNG per application; the agent copies both into `/Sandboxes/Android/apps/` | **new** |
| A launcher per application | a launcher file per application in `/Home/Deskbar/Android/`, written by the Android library, which the Deskbar's menu and the launcher pad already merge with `/Kosmos/Deskbar` (`deskbarmenu.lua`) | **new: launchers written, not served** |
| `.apk` in Tracker: its icon, Open with Android | the file types kit (`filetypes.lua`): a new type, `application/vnd.android.package-archive` | one entry |
| An APK's name, version and icon before it is installed | **the APK reader**, in `lib/android.lua`: an APK is a ZIP, and its manifest is Android's binary XML; `zip.lua` reads the archive | **new, in the Android library** |
| Downloads, both ways | the sandbox's share of `/Home/Downloads`, as Linux's | no |
| Screenshot | the screen region's pixels written as a PNG by the Picture Kit's encoder (`user/kits/picture/encode.c`), as the Screenshot application writes them | no |
| Its settings | the settings kit, `prefs.open("android")`: memory, startup | two settings |

### 2.3 One screen kit for Linux and Android

`linux.lua` draws the guest's screen, follows the window's size and carries
keys and the pointer into the guest, in about 250 lines that know nothing
about Linux. The Android window needs exactly those lines. Copying them
would be the second copy the premise forbids (CLAUDE.md, *Kits, servers
and drivers supply*), so the first piece of work is moving them into
`lib/sandboxscreen.lua`, with `linux.lua` its first user and its suites
unchanged. **Built in 0.12.361**: 355 lines - the frames drawn at most 60
times a second, the size following the window, the input ring with what it
cannot hold kept in order, keys, the pointer as a mouse or a finger, the
wheel as a held drag, and the meter `--tell` prints. `linux.lua` went from
905 lines to 615, and its suites pass unchanged. Remote Screen, a VNC client (`docs/screens.md`), draws another
machine's screen in a window and carries keys and the pointer to it; it
is a third user if its frames arrive in a region too.

The setup stages - the disk made in a process of its own, Alpine
installed, the bars - are the same story. Android's setup runs Linux's
first and then its own steps, so they move as well. **Built in 0.12.363** as `lib/sandboxsetup.lua`: a guest's life -
its stages, the three steps with their bars, starting it for the console,
the setup or a run from its disk, the serial line read twice a second, and
the setup that ended started again from its disk. Drawing stays with each
window. `linux.lua` is 379 lines now.

### 2.4 The Android library

`lib/android.lua` is one door to Android for every Kosmos program:

- `android.apps()` - the installed applications: package, name, version,
  size and icon path.
- `android.install(path)` and `android.remove(package)` - each a request
  in the control folder; the answer arrives when Waydroid has finished.
- `android.open(package)` - starts the sandbox if needed, then
  `waydroid app launch`, and brings the Android window to the front.
- `android.peek(path)` (built 0.12.366) - an APK's name, version, size and icon, read
  without installing it.

**Built in 0.12.362, without `peek`**: `apps()` gives the package, name
and icon (version and size wait for the APK reader), and nothing in it
waits. `install`, `remove` and `open` return a request's name at once,
and `android.answer(n)` is asked on the caller's own clock: nil until the
agent has written `n.ans`, then `ok`, or `failed` and why. A request is
written as `n.tmp` and renamed to `n.req`, so the agent never reads half
of one. `open` asks Android's own launcher intent through `monkey`, the
way the guest's watcher already opened Settings; it does not start the
sandbox, which the window does.

The control folder is `/Sandboxes/Android` where the machine has a drive
for sandboxes and `/Home/Sandboxes/Android` where it has not, beside
Android's disk, shared with the guest read and write as `/kosmos/control`
(`linux --control`). It is the fourth share the guest mounts, after
Alpine's image, Android's images and Downloads, and the last one there is
room for. The agent (`android_agent` in `tools/alpine.py`) looks once a
second. The list of applications comes from the desktop file Waydroid's
session writes for each one, `waydroid.PACKAGE.desktop`, with its name and
its icon's path, read on every pass of the guest's watcher and said only
when it changed. `waydroid app list` was the first try and listed nothing:
it asks the session over a bus only the window's `waydroid show-full-ui`
knows the address of.

Who else wants it: Tracker (Open with Android, an APK's icon and Get
Info), Packages (Android applications beside Kosmos's own, if Diego
wants them listed there), Automations (open an Android application as a
step), and the launchers themselves. Lua is right for it: requests and
answers are a few hundred bytes, written when a person does something.

### 2.5 What travels where

- **Android's screen** is a region the monitor writes and the window
  reads, as Linux's is (`vmmscreen.h`). A frame is never a message.
- **Keys and the pointer** go through the ring in that region's first
  page.
- **Requests** (install, remove, open, list) are small files in the
  control folder, and their answers files beside them. They happen when
  a person asks, so a file each is fine; nothing there recurs on a clock.
- **Icons and names** are files in `/Sandboxes/Android/apps/`, written by
  the agent when an application is installed or removed.
- **The state** (starting, running, stopped) is what the sandboxes
  library already reports, read on the window's own clock.

### 2.6 C and Lua

All Lua above the monitor: the window, the two kits and the library. The
pixels are the kit's blit and SwiftShader's, already C. The APK's binary
XML is a few kilobytes read once per sheet, so it is Lua too; if Tracker's
icons for a folder of APKs ever make it slow, that loop moves to C.

### 2.7 The busiest path

Android drawing while a person scrolls: SwiftShader draws in the guest,
virtio-gpu hands the frame to the monitor, the monitor lays it into the
region, and the window blits it when the frame count moves. That is
Linux's path exactly, measured in `linux.md` L6a; what makes Android
slower is SwiftShader on one processor, which A4 measures and A5 and A9
answer. Nothing the application adds is on it.

The second busiest is opening an application from the menu: one request
file, the agent's next turn (it looks every 200 ms), `waydroid app
launch`, and Android's own start, which is most of the wait.

---

## Part 3. Decided

All five as recommended, 11 December 2026.

1. **AA1 - the name.** **Android on Kosmos**, in the menu, the window's
   header and its own menu (Diego, 12 December 2026: "The app should be
   called Android on Kosmos"; it was Android, as proposed, on the 11th).
   The section of Android's own applications in the menu and the launcher
   pad keeps the name Android, since it lists Android's applications
   rather than this one.
2. **AA2 - where Android applications appear.** Proposed: **a section of
   their own in the Deskbar's menu and the launcher pad, named Android**,
   with each application's own icon. The alternative mixes them into
   Kosmos's sections, which Android does not describe.
3. **AA3 - the navigation buttons.** Proposed: **Back, Home and Recent
   Applications in the header** and Android's own bar hidden, so the
   picture is all application. The alternative keeps Android's bar at the
   bottom of the picture and the header empty.
4. **AA4 - Packages.** Proposed: **not listed there**; Android has
   Applications… and F-Droid. Listing them in Packages is a later choice.
5. **AA5 - the room it gets.** Proposed: **16 GB by default**, 32 and 64
   offered. A disk in `/Sandboxes` is written whole when it is made, so
   the size is taken at once.
