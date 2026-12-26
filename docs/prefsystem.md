<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# Preferences' System page

Diego, 2 December 2026: "i want to rework the system panel in preferences",
"right now is too basic", "I want to show the entire system specs, devices,
etc", "look at the reference image from mac os". The reference is macOS's
System Settings > General > About: a picture of the machine, its name, then
rounded cards of facts, a card for the OS, one for the displays and one for
storage, each with a button to the page that changes it, and System
Report... at the bottom.

This is the feature set and the architecture. `prefsystem.html` is the page
as it would look, on the ThinkPad T14 and on the Mac Pro 2013, and
`prefsystem-architecture.png` is what it stands on. Built in 0.12.201 (`testing.md` 18.1105).

## What the page shows today

Five rows, in `user/lib/settings.lua:491-505`: Processors In use, and under
About the Kosmos version, the machine's name, the memory as "N MB, N free",
and an Open button for Licences, which starts About. `facts()` in
`user/bin/apps/preferences.lua:1559` reads them once when the window opens,
from `sys.build()`, `hardware.name(sys.info())` and `/Devices/memory`, the
same doors `neofetch` uses.

## What a person sees and can do

- **The machine at the top**: a picture of what kind of computer it is - a
  laptop, a desktop, a small desktop, a tower - its model in large type
  ("ThinkPad T14 Gen 2i"), and under it the maker and the firmware's own
  code for it ("Lenovo · 20W1S1Y500").
- **A card of what it is made of**, one line each:
  - **Processor**: its name and how many processors Kosmos is using, with
    the speed it is rated at ("Intel Core i5-1145G7", "8 processors · 2.60
    GHz"). "6 of 8" where a boot word held some back.
  - **Memory**: installed, and how much is in use.
  - **Graphics**: the GPU by its model, and what draws the desktop - its
    driver, or the firmware's screen where Kosmos has no driver for it.
  - **Battery**, only where there is one: its charge, charging or not, and a
    Power... button to the Power page.
  - **Up for**: how long since it booted, in words.
- **Kosmos**: the version, Nebula on which architecture, the build's commit
  and date, and Astra; About Kosmos... and Licences... beside it.
- **Displays**: each screen with its size in pixels and what drives it, and
  Display Settings..., which turns this window to the Displays page.
- **Storage**: Home with its free space as a bar and in words ("1.61 GB free
  of 2 GB"), then every other drive with its size, and "No driver yet" on a
  disk Kosmos cannot read. Drives... opens the Drives window.
- **Network**: every network adapter the bus has, Wi-Fi, Ethernet and
  Bluetooth, each with its state - its address where it has one, On or Off
  for Bluetooth, "No driver yet" where there is none - and Network
  Settings..., which turns to the Network page.
- **Devices**: how many devices the machine has, how many Kosmos drives and
  how many it does not, as one line and a bar of the two. This Machine...
  opens the full report, every device as a card, as System Report... does
  on a Mac.
- **It paints at once.** Everything Nebula already knows is there when the
  page opens; what a driver has to say fills its row a moment later, and a
  row never stands empty while it waits.
- **It stays true while it is open**: memory in use, the battery and the
  uptime every two seconds, the free space and the network when they change.
  When another page is showing, it asks nothing.

What it does not do: set anything. The page is facts, and every button on it
goes to the place where that thing is set or seen in full.

## How it relates to This Machine

**The page is the summary and This Machine is the report**, the way About
and System Report are on a Mac. They read the same list from the same
library, `devices.lua`, so a GPU, a network card or a disk is called the
same thing in both, with the same "No driver yet". The page shows one line
for each kind of thing a person asks about first; This Machine shows every
device on the bus and the USB ports, by kind or by connection, with
filters. The page's last card counts what This Machine lists and opens it.

Nothing on the page is read a second way. That rules out two shortcuts the
page would otherwise take: naming the GPU from its PCI numbers itself, and
splitting the model's name out of the firmware's words itself.

## What it is made of

The page is rows in `settings.lua`, drawn by `preferences.lua`, like every
other page. Most of it is rows of the kinds that exist; three kinds are new
because nothing on another page draws them.

| Piece | Supplied by | New or as it is |
|---|---|---|
| The rows, their groups, the cards | `settings.lua` items in category `system`, drawn by `preferences.lua` | as it is |
| Fact rows (Processor, Memory, Up for...) | `kind = "fact"` | as it is; the facts read from the doors below |
| **Buttons with their own words** (This Machine..., Drives...) | `kind = "open"`, which draws "Open" today; gains `button = "This Machine..."` | small change |
| **A button that turns to another page** (Display Settings..., Power..., Network Settings...) | `kind = "open"` with `page = "displays"`: `preferences.lua` already selects a category from its argument (`wm preferences:sound`), so it is the same call from a row | small change |
| **The machine at the top** | `kind = "machine"`: the picture, the model and the maker line | **new kind** |
| **A row with a bar** (Home's free space, the devices driven) | `kind = "room"`: a value and a bar under it. `preferences.lua` notes that a `level` row has no control yet; this is that control | **new kind** |
| The model's name and the maker line | **`hardware.model(info)`**, new in `hardware.lua`: the rule now inside This Machine's header (`machine.lua:607-625`), where a Lenovo writes its machine type in the product and its name in the version. Moved, and This Machine calls it too | **moved**, so there is one copy |
| What kind of machine it is, for the picture | **SMBIOS type 3's chassis byte**, one more field in `hal/pc/smbios_decode.c`, `struct hal_machine` and `sys.info()` (`machine_chassis`). Without it, a battery says laptop and anything else is drawn as a desktop | **new**, question 2 |
| The pictures | `ui.device_picture`, which draws This Machine's cards; gains a laptop, a desktop, a small desktop and a tower. The screen on its stand in `machine.lua:591` moves there too | **new pictures in the kit** |
| Processor, Memory, Graphics, the network adapters, the drives, the battery, the counts | **`devices.lua`**: `devices.read()`, the list This Machine draws. The page takes the first device of each group, its `name` and its `detail` | as it is, plus the split below |
| **The list in two halves** | `devices.read("kernel")`: only what Nebula and `/Devices` answer - `sys.info()`, `sys.bus()`, `/Devices/cpu`, `/Devices/memory`, `/Devices/battery`. `devices.read()` with nothing asks the drivers as well, as today | **small change** |
| The processor's name | `pulse.split_name`, as CPU Monitor, About and `neofetch` use it. `devices.lua` has its own trimming of the brand string (`devices.lua:173`), which goes | **one copy removed** |
| The Kosmos card | `sys.build()`: version, kernel, build, platform | as it is |
| Up for | `sys.ticks()` over `/Devices/cpu`'s `counter_hz`, said by **`clock.span(seconds)`**, new in `clock.lua`: "2 hours, 14 minutes", moved out of `neofetch.lua:168-192`, which calls it after | **moved** |
| Displays | `/Devices/screen` and `sys.info().screen_source`, as the Displays page reads them. The monitor's own name arrives with `display.lua` (`displaymodes.md` D4), and the row shows it then; nothing here reads EDID | as it is |
| Storage and free space | `drivelist.drives()`: every drive, its volumes, their `free`; Home is the volume `drivelist.is_home` says | as it is |
| Wi-Fi and Bluetooth state | `wifi.state()`, `bluetooth.state()`, as the Network and Bluetooth windows ask | as it is |
| Network address | `fs.net_info("/Network")` and `ipv4.lua`, as `facts()` does today | as it is |
| This Machine... | `fs.send("/Running/wm", { type = "launch", program = "machine" })`, as the Licences row starts About | as it is |

**No new server, no new protocol, no new library.** One new function in
`hardware.lua`, one in `clock.lua` and one argument to `devices.read` - two
of the three are code that exists in an application and moves to where the
next application can use it. The one change below Lua is the chassis byte,
and it is only if Diego wants the picture to be right on a desktop.

**C or Lua**: all of it Lua - a page of rows read on open and every two
seconds, with no loop over bytes in it. The chassis byte is C, in the HAL's
SMBIOS decoder, where the other three names are read.

**Region or message**: messages. Every answer is a one-shot reply somebody
asked for: a `getattr`, a `sys.info()`, a list of drives. Nothing on the page
recurs because the hardware says so.

## The busiest path

**Opening the page, or turning to it.** CLAUDE.md: a window draws what it has
already heard and asks on its own clock. So the page is built in two passes.

1. **The first paint**, before the page is drawn: `devices.read("kernel")`,
   `sys.build()`, `/Devices/screen`, `sys.ticks()`. These are system calls
   into Nebula and reads from `/Devices`, which answers from what it holds
   and never waits on hardware. That gives the machine at the top, the
   processor, memory, the battery, uptime, the Kosmos card, the display,
   every device on the PCI bus and whether a driver claimed it, and so the
   device counts. Graphics shows the bus's name for the card ("Intel display
   controller"), the network rows the bus's names for the adapters.
2. **On the page's next tick**: `devices.read()` with the drivers - the GPU's
   model, the USB devices, the drives and their free space, the network's
   address - then `wifi.state()` and `bluetooth.state()`. Each row that gets
   a better answer is drawn again; the rest are left alone. Every driver
   answers from what it already knows (CLAUDE.md, *Nothing waits on
   hardware*), so this costs a few replies, and if one of them proves slow
   when measured, the tick asks one source at a time instead.

Where the time goes on the first paint is drawing the rows, as on every
other page; the reads are a handful of system calls. Nothing is asked while
another page is showing, and nothing at all once the window closes.

## Steps

1. **S1 - the doors**: `hardware.model`, `clock.span`, `devices.read("kernel")`,
   and `devices.lua` on `pulse.split_name`. This Machine and `neofetch` moved
   onto them, with a host test holding `hardware.model` to the T14's, the
   M700's and the Mac Pro's firmware strings, and the suites of This Machine
   and `neofetch` unchanged.
2. **S2 - the page**: the rows in `settings.lua`, the `machine` and `room`
   kinds, the buttons' own words and the page buttons, the two passes; its
   suite under QEMU reads every row and presses This Machine... and Display
   Settings....
3. **S3 - the pictures**: the laptop, the desktops and the tower in
   `ui.device_picture`; and the chassis byte, if question 2 is yes.

Only x86-64 runs the tests for now (`CLAUDE.md`).

## Questions for Diego

**Agreed on 2 December** - "the new preferences system page is perfect!" -
with every answer below as recommended, the choices the mockup shows.

1. **A name for the machine.** macOS's first row is the computer's name.
   Kosmos has one only inside the file sharing server (`hostname = "KOSMOS"`
   in `servers.lua`). *Recommendation*: one name for the machine, kept in
   `/Home/Preferences/machine`, shown first on this page and set there, and
   used by SMB and mDNS. As a step after S3; the mockup shows the row.
   **Built 26 December** (0.12.448, `machinename.lua`, `testing.md`
   18.1348): 1 to 15 letters, digits and hyphens, in capitals. The Servers
   window's *Name on the network* is the same name. File sharing uses a new
   name from its next start.
2. **The picture from the firmware.** SMBIOS type 3 says whether a machine is
   a laptop, a desktop, a mini or a tower; Nebula reads only type 1 today.
   *Recommendation*: yes - one byte in the HAL's decoder, held by its host
   test. Without it, the Mac Pro and the M700 are both drawn as the same
   desktop.
3. **Names for Apple's codes.** Apple's firmware calls the Mac Pro
   "MacPro6,1", which says nothing to a person. *Recommendation*: a small
   table in `hardware.lua` for the machines Kosmos has booted on ("MacPro6,1"
   is "Mac Pro (Late 2013)"), and the firmware's words for everything else.
   A Lenovo names itself well and needs none. No year line, since no
   firmware here writes one.
4. **The serial number.** macOS shows it, and SMBIOS has it. *Recommendation*:
   leave it out. The page goes into the dated screenshots and the website,
   and nothing here needs it.
5. **Free space for Home only.** *Recommendation*: a bar for Home, which is
   where a person's files are, and the other drives as a line each with their
   size. Disk Monitor's page in System Monitor has the rest.
6. **The processor's speed.** *Recommendation*: the rated speed only, as
   written in the processor's name. The speed it runs at now is CPU Monitor's
   job, and a number that moves every two seconds pulls the eye on a page
   that is otherwise still.
7. **About Kosmos.** Its left column shows the processor and memory as well.
   *Recommendation*: leave About as it is: the version, what Kosmos is and
   the licences. The page links to it, and it reads the same doors.
