# Packages

Everything Kosmos can install, from a package server, and the window and the
program that install, update and remove it. Diego, 12 October 2026, after
Doom, Quake, the SNES and the developer files had been pushed to the M700
after every netboot: "perhaps add a program in kosmos that requests those
from the mac as needed?", "where we show all available packages", "and we
can install them on demand", "from the server (which is the mac now)", then
"i think app store is very apple, so we need a new name", "where we can see
all installed packages, remove them, install new ones, update packages to
new versions", "and packages might have dependencies?", "like an APT package
system?" - and, of what a package is, "a zip file containing an app with a
manifest on what the app is? its files and where are they located?".

The window is drawn in `docs/packages.html` and agreed ("Mockup is
perfect"); this is the feature set and the architecture, and
`packages-architecture.png` the picture of what it stands on. Its first
brick is built: `install` and the Mac's server (0.11.175, `testing.md`
18.570).

## What a person can do

- **See every package** the server offers: what it is, its size, its
  version, and whether it is installed here, from which version - by
  everything, installed, with updates, not installed, and by kind (games,
  emulators, developer files, data).
- **See a package's details**: what it is and who made it, what is
  installed and what is offered, its files and where they go, the powers it
  needs - sound, the screen, the network - what it depends on and what
  installed packages need it.
- **Install one**, and with it whatever it depends on that is not installed,
  after one confirmation that lists everything and the total size, and the
  powers it will be able to use.
- **Update one**, or **all** - every installed package with a newer version
  on the server, as `apt upgrade` does.
- **Remove one** - exactly the files it installed, never what a person made
  beside them - told first when another installed package needs it, and
  offered to remove both.
- **Do all of it at the prompt** with `pkg` - `pkg`, `pkg install`,
  `pkg remove`, `pkg update` - which the window and the program share.
- **Never be left with half a package**: a download that was cut short, or
  a file whose sum is wrong, is refused before anything installed is
  touched; and a package made for another build of Kosmos - other protocols
  - is refused with a sentence, rather than installed to fail at its start.

## What a package is

**A zip of its folder with a manifest inside**, `package.txt`, a line a
fact, so another machine can read and check it:

```
name        quake
title       Quake
kind        game
about       id Software's Quake, the shareware episode
version     0.11.176
protocols   7f3c9a1e0b2d4c58      # sys.protostamp of the build it is for
into        /Home/Apps/Quake
needs       audio display input
depends
file        quake.lua        13102  9b1e...   # size and SHA-256
file        quake.elf     11422864  51c0...
file        id1/pak0.pak  18689235  e3a7...
```

**Written by the build, never by hand.** An application already says what
it is in its header - `-- kosmos: name`, `icon`, `needs`, `image` - and
`tools/packages.py` writes the manifest from that, so the two cannot
disagree. A package's dependencies are one new header word, `-- kosmos:
depends quake`. The developer files, which have no header, have their facts
in `packages.py`.

**Some applications are only a package.** Android carries 1.8 GB of
images, more than a stick's `/Home` has room for, so `tools/installed.py`
leaves it off disks and sticks (`OPTIONAL`) and `packages.py` packages it
with its images (`docs/android.md`, *The Android package*).

**The server's index** is every manifest's facts but its files, a package a
paragraph, as APT's Packages file is - so the list costs one small request,
and a package's files are read from its own manifest once it is chosen.

## What it is made of

**The application is the thinnest layer there is** (`CLAUDE.md`): it shows
and asks; installing is a library's.

| Piece | Supplied by | New or as it is |
|---|---|---|
| The window, the list, the details, the questions | the UI kit | as it is |
| **Reading the index and manifests; installing with dependencies; removing exactly what was installed; updating** | **`packages.lua`**, a library - what `install` does today moved out of the program, so `pkg`, `install` and the window are one copy | **new**, from `install` |
| A package's download | `http.lua` | as it is |
| Unpacking it | `zip.lua` | as it is |
| **Each file's sum**, checked before anything is replaced | the Crypto Kit's SHA-256 | as it is |
| Which build this is | `sys.protostamp`, which already refuses an application built for other protocols | as it is |
| What is installed, and from which version | `/Home/Packages/<name>`: the manifest it was installed from, kept - which is also the list of files Remove takes | **new**: the build string `install` keeps now becomes the manifest |
| **Making packages and manifests** from each application's header, with sums | `tools/packages.py`, on the Mac | **grows** |
| Serving them | `tools/packages_serve.py`; later any machine | as it is |
| Asking before a package that needs powers is installed | the consent step the roadmap wants for launchers, shared with Automations | **new**, later |

**C or Lua.** Lua: a package is installed a few times a day at most, and its
byte work - unzipping, hashing - is C in the kits already.

## The busiest path

**Installing a package**: one request for the index (small), one for the
zip, written to `/Temporary`, unpacked beside the installed folder on the
same disk, every file's sum held to its manifest, then the old folder
renamed away, the new one in, the old one removed. On the M700, Doom - 10 MB
- took 1.2 seconds without the sums; SHA-256 in C at a few hundred megabytes
a second adds a fraction of that.

## Steps

1. **P1 - manifests and sums**: `tools/packages.py` writes `package.txt`
   into each zip from the header, with each file's size and SHA-256, the
   version and the protocol stamp, and builds the index from them;
   `-- kosmos: depends`. `install` refuses a sum that is wrong and a package
   for other protocols.
2. **P2 - `packages.lua` and `pkg`**: the library, with dependencies
   resolved in order, Remove by the kept manifest, Update; `pkg` and
   `install` over it; `x86-install` grown to dependencies, removal and
   refusals.
   **P1 done in 0.11.177, P2 in 0.11.178** (`testing.md` 18.572, 18.573).
3. **P3 - the window**, as drawn: it reads the index in a coroutine on its
   own clock, and runs `pkg --report` in a process of its own for every
   action, following the report - nothing in the window waits on the server.
   **Done in 0.11.179** (`testing.md` 18.574).
   **Redrawn in 0.12.201** (`packages-redesign.md`): sections, a search,
   kinds in a sidebar, progress and failures on the package's own row. The
   report gained `failed NAME WORD` before pkg's own sentence - `unreachable`,
   `damaged`, `other-version`, `space`, `other` or `skipped` - so the window
   knows which row failed and why, and `update` now goes on past a failure,
   skipping what depends on it and naming what was not updated at the end.
4. **P4 - powers asked for**, with Automations' consent step.
5. **P5 - installed applications kept current at boot** (Diego, 22
   November 2026, after Quake III would not start on the M700 because its
   copy was 0.12.66's, made for other protocols: "yes, make it update apps
   automatically at boot"). A boot whose command line names a package server
   (`opt/kosmos/packages`, as every network boot does) already runs
   `systemapps` at login: the window manager starts it, as it does `maild`,
   and it waits for an address and brings Kosmos's own packages - JetSki,
   WebKit - when the copy on the disk is another build's. **P5 is that, for
   every installed package**, not a second program beside it: each package
   `/Home/Packages` says is installed, of any kind, is installed again from
   the server when its files differ from the ones offered. Then it says
   what it brought in a notification. **"Differs" is the files, not the version**: a manifest
   carries `sums`, one hash over every file's SHA-256, and two builds whose
   files are the same are the same package. A new revision that changed
   nothing in Doom does not fetch Doom again. An application built for other
   protocols always differs, because its image carries the stamp. Nothing
   waits for it: the desktop comes up as before, and an application opened
   while it is being replaced runs the old copy or the new, never half of
   one (the swap is by renames, above). Held by `x86-install`: a package
   installed for other protocols, a boot naming the server, and the new one
   in place without anybody typing; the control is a boot that names none.
   **Built in 0.12.81** (`testing.md` 18.1000): the pass in `systemapps`, and
   `x86-install`'s three checks - the same files under a new version left,
   other files brought, a copy for other protocols brought - with their
   control, every package said to be the server's, failing two of them.
6. **P6 - install on request** (Diego, 27 November 2026: "so i might have
   the jetski icon but its not really installed (we might need to add a
   marker to it like a small arrow that needs to be downloaded) so upon
   clicking it will download from the packages server the first time";
   drawn in `docs/onrequest.html`, and "yes build it as drawn"). What it is
   made of, all of it already here except the marker and one copy of the
   index:
   - **The index, kept.** Every time `packages.index` reads the server's
     index, `systemapps` at login and every `pkg` included, it writes it to
     `/Home/System/offered.txt` (`packages.OFFERED`; not in `/Home/Packages`,
     where every file is an installed package's manifest). The menu, the
     launcher pad and the dock read that file, never the server. A server
     that stops answering means a stale list, not a menu that waits
     (*nothing on the desktop waits on a server*).
   - **What is offered.** A manifest carries `section`, from the
     application's header, and nothing for a package nobody opens (WebKit,
     JSC). `packages.offered_apps` is every package in the kept index with
     a section whose program is not here - `Doom/doom.lua` in its folder, or
     `/Kosmos/Apps/JetSki/jetski.lua` for Kosmos's own - with what a click
     brings: its zip and each dependency's not already current
     (`packages.to_bring`). `deskbarmenu.offered` makes them sections, each
     item `install = "offered"` with its size as `hint`, and
     `deskbarmenu.layers` merges them beneath the installed ones, so an
     installed copy of the same name is shown instead.
   - **A copy for another Kosmos.** `packages.stale(program)`: the folder's
     own manifest names protocols that are not this system's.
     `deskbarmenu.installed` marks such an item `install = "stale"`.
   - **The marker.** `gc:install_mark` in the UI kit, from a state handed
     in: a blue arrow down for offered, an amber one up for stale, a ring
     filled to a fraction for one on its way. The menu
     (`window:paint_menu`), the launcher pad and the Deskbar's dock and
     buttons draw the same arrow from one place.
   - **The click.** It is a launch as any other, so `wm`'s `launch` decides:
     a path that is not here, or is stale, and that the kept index offers,
     with a server named, starts `pkg install NAME --announce --report
     /Temporary/onrequest-NAME.txt` in a process of its own and does not
     wait for it. Its button in `starting` carries `installing`, the
     fraction come from the report's `progress GOT OF` lines, which the
     Deskbar draws as a ring and "installing 42%" and the dock as a ring.
     On `done ok` it launches the name as if it had always been there, and
     `--announce` posts a notification. One install a name at a time: a
     second click finds it starting and does nothing new.
   - **When it fails**, `pkg`'s last words are said on that button as a
     launch's failure is, and in the window `launchfail.html` draws (built
     in 0.12.116): "JetSki could not be installed", why, the system's own
     words, and Try again.
   - **One install of a package at a time** (0.12.116). The boot's update
     and a click could bring the same package at once, both downloading
     beside `into` and moving its folders. So `packages.install` holds a
     note, `/Temporary/packages/NAME.busy` - a word of its own, the bytes
     come, and when it last said so - and a second asker waits, showing
     those bytes as its own progress, then finds the package current and
     does nothing. A note untouched for two minutes (`BUSY_QUIET_S`) is an
     installer that died, and is taken over; /Temporary is in memory, so
     no boot finds an old one.
   - **A pin in the dock** names a program, as now. One that is not here
     and is offered draws its arrow, is named by its package's title, and
     its tip says what a click brings; a press launches it, which brings it.
   - **The boot's update asks until the server answers** - every 10 s for
     30 minutes, where it asked once - and `make netboot` makes the
     packages and starts the package server when nothing is listening
     (`tools/packages_up.sh`).

   **Held by `x86-onrequest`** (`tools/run_onrequest.py`): the server offers
   `toy`, which depends on `toylib`; the index is kept, toy alone is offered
   with both zips' size and is marked in the Kosmos menu, and `wm
   nothere,toy` refuses the name nobody offers - the control - and brings
   toylib and toy, then opens toy, which says toylib is there and its report
   said how far it came and `done ok`. The menu's layers are held on the
   host by `tools/test_deskbarmenu.lua`.

Only x86-64 runs the tests for now (`CLAUDE.md`).

7. **P7 - packages for everyone** (`release1.md` R1-9). BUILT in 0.12.484, and
   open since 0.12.565: 14 packages for x86-64 and 12 for AArch64 on GitHub,
   made with each release (Diego, 31 December). Android, Windows and Alpine
   are not among them.
   - **A released disk** is laid from these packages by
     `tools/release_files.py`, each with its manifest in `/Home/Packages`, so
     Packages finds every one installed. 0.12.565's disk was laid without
     them: there an application shows as not installed until it is installed
     once.
   - **The address**: a GitHub release named after the processor and the
     protocols, `packages-x86_64-<stamp>`, so a machine sees only what it can
     run. The boot's own server comes first when it names one.
   - **Signed**: `index.sig` is an Ed25519 signature of `index.txt`, checked
     with the public key in `packages.lua`. The index gives each zip's
     SHA-256, so the signature covers every package. A full address always
     needs it. `address:port` on the local network does not, as before.
   - **Asked only by a person**: the released address is used by the Packages
     window and `pkg`. `systemapps` at login still asks only the boot's
     server, so a machine contacts nobody by itself.
   - **Made** by `tools/packages_release.py`, which takes no file from
     `~/Kosmos/home` and prints the `gh` command for Diego to run.
   - **What it does not notice**: an older index, signed at the time, offered
     again. It could only bring back an older package of the same protocols.
   - **Left**: Diego makes the key (`--new-key`), chooses the packages, and
     puts them up. Then it is tried against GitHub itself.

8. **P8 - bundles, and Essentials shipped with Kosmos** (Diego, 1 January
   2027; `release1.md` R1-34, drawn in `bundles.html`).
   - **Why**: an update from Kosmos Launcher replaces the system and leaves
     the disk, so the apps on it stay old. Since 0.12.568 an older Music
     can't see its songs.
   - **A bundle** is a package of kind `bundle` with no files, whose
     `depends` names what it brings. Removing one of its apps does not break
     it, and Kosmos remembers that a person removed it. Three to start:
     Essentials, Games and Developer.
   - **One image, ready to use** (Diego, the same day: "a ready to use image
     with os and apps"). A PC's stick image holds Kosmos and Essentials in one
     file and needs no internet. Each release publishes one,
     `kosmos-VERSION-usb-x86_64.img.gz`, with no file of a person's on it
     (`tools/release_files.py`). Built 1 January 2027.
   - **A stick that keeps its `/Home`** (`mkusb.sh --keep-home`) gets the
     packed Essentials in `/Home/System/Essentials`, from the zip beside the
     image. `systemapps` installs from that folder when Kosmos starts, with no
     network, and deletes it. A release needs the folder's list signed. A
     `/Home` without room is refused before anything changes. Built the same
     day.
   - **Under Kosmos Launcher** a new machine's disk has Essentials. For an
     update the Launcher fetches `kosmos-VERSION-essentials-ARCH.zip` with the
     system, keeps it beside the system file, and hands it to the machine at
     `opt/kosmos/essentials`. `systemapps` installs from there at login, with
     no internet. Go Back hands out the earlier set.
     - The first plan was a second, read-only disk. ARM's board drives one
       disk, and the login update already did everything else.
   - **A PC that updates itself** fetches Essentials with the system. The
     start-up partition has no room: two places of 80 MB, and Essentials is
     115 MB packed. They go in that same folder, for the restart (P9).
   - **Outside the system file**: it is 50 MB and stays in memory. WebKit
     alone is 276 MB unpacked. A read-only system disk, with Kosmos and its
     apps in one image, is a question for the installer.
   - **When they are missing**, a release offers them in a notification with
     one button. It reads the disk and asks no server first.

9. **P9 - Kosmos and its apps kept up to date** (Diego, 1 January 2027: "once
   run it checks for updates on os and apps", "if there is any it will
   download them all and update", "keep them updated and safe"). A release
   asks the released packages' signed list when it starts and once a day. It
   downloads everything newer, checks it and updates the apps. A new Kosmos
   goes on the stick's other place (`selfupdate.md`), and the person presses
   Restart. The request names nothing about the person. Preferences has a
   switch for it. Under Kosmos Launcher the system file is the Mac's, so the
   Launcher updates Kosmos and Kosmos updates its apps. Built 1 January 2027
   (`testing.md` 18.1485).
   - **Who looks**: `systemapps internet`, started by `systemapps` at login and
     by the window manager once a day. Only a release looks.
   - **What it takes**: a newer version only, and an app this disk has, or one
     of Essentials. An app that is open waits for the next look.
   - **A new Kosmos** goes on the stick first. Its apps wait in
     `/Home/System/Essentials` for the restart, and the ones in use stay.
   - **When nothing answers in half an hour**, or the switch is off, Kosmos
     offers Essentials as before.

## The stamp - held, to discuss

**Held on 22 November 2026** (Diego: "not sure, lets discuss this later and
hold any changes for now"). Nothing below is to be built until then.

**What it is now** (`tools/protostamp.py`). An installed application carries
its own copy of the runtime, so it speaks the message layouts of the build
that linked it. The stamp is one hash over the text of every protocol header
(`user/include/*proto.h`, `*ring.h`) and `kernel/syscall.h`. A program
whose stamp is not the system's is refused before it runs anything. That is
what stopped Doom's crash of 4 October, deep in the UI kit with no reason
given.

**What it costs.** It is far stricter than the danger. A comment changed, a
header added that the application never uses (0.12.80's `usbaudioring.h`),
or a new operation number in a server it does use: each refuses every
installed application, though none of them changes what Quake III sends or
receives.

**The options:**

- **(a) A stamp of the layouts, not the text** *(recommended)*. Computed by
  the compiler from what the bytes are: every struct's size and every
  field's offset, and every operation's number. A comment never changes it.
  A new header, a new struct or a new operation adds to it without
  changing what was there. So the application records the layout of each
  thing, and the system refuses only when something the two of them share
  is laid out differently. Automatic, with no discipline asked of anybody,
  and nearly every refusal so far would not have happened.
- **(b) A version for each protocol, bumped by hand** when a change breaks
  it, and servers that keep answering the old shape for a while: BeOS's and
  Haiku's binary compatibility. Applications survive real changes too, but
  every change asks somebody to decide whether it breaks and to keep the
  old shape working. Worth it when there are applications nobody can
  rebuild, and not before.
- **(c) The runtime from the system, not the application**: linking it at
  load time, so an application carries only its own code. Then nothing
  installed goes stale when the system changes. But Kosmos links
  everything statically by design, and this is the largest change of the
  three.

With P5, a machine that boots from the Mac rebuilds nothing by hand anyway.
(a) is what makes a stick, or an application from somebody else, keep
working across the revisions that change nothing it uses.
