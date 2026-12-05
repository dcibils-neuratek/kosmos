# Quick settings

The things a person changes several times a day, in one panel under the
strip's indicators: the sound, the brightness, Wi-Fi, Bluetooth, Do Not
Disturb, the VPN, the servers, a screenshot, and locking, restarting and
shutting down. Agreed with the dock on 3 October (`roadmap.md`, the
dock's step 5, drawn in `dock.html`), and as `astra.md` A6 on 17 November
(decision 9: "Yes to all recommendations"). Today the strip's indicators
open whole applications - Mixer, Network - and Restart and Shut Down live
only in the Kosmos menu and the launcher pad.

Drawn in `docs/quicksettings.html`; what it stands on in
`docs/quicksettings-architecture.png`, from
`docs/quicksettings-architecture.html`. **Agreed on 5 December 2026**,
every decision as recommended (Diego: "Yes go ahead with your
recommendations"). **Q1 built in 0.12.263** (`testing.md` 18.1168), **Q2 in
0.12.264** (18.1169), **Q3 in 0.12.265** (18.1170), **Q4 in 0.12.266** (18.1171).

---

## Part 1. What a person can do

1. **Open it** with a press on the strip's indicators - the speaker, the
   network, the battery - or Super A. It opens under them at the right of
   the strip, in the bar at the top and in the dock alike. A second press,
   Escape, or a press anywhere else closes it.
2. **Set the volume** with a slider, and mute with a press on its speaker.
   The strip's speaker follows as the slider moves.
3. **Set the brightness** with a slider, on a machine with a backlight
   the driver knows. Without one the row is not there.
4. **Turn things on and off with a tile**: a tile is a press, its picture
   and name, and one line under the name saying what it is now.
   - **Wi-Fi**: the network joined, or "Not connected", or "Off".
   - **Bluetooth**: "On", "Off", or the device connected, or how many.
   - **Do Not Disturb**: banners hidden or shown - the same setting as
     the notification history's switch.
   - **VPN**: on a machine with a VPN kept, its name, connected or not.
   - **Servers**: how many of Web, Command line and Screen are on.
   - **Screenshot**: takes the whole screen, after the panel has closed,
     into `/Home/Captures` - as Print Screen does.
5. **Go further from a tile**: a tile that has more to it - Wi-Fi,
   Bluetooth, VPN, Servers - has a › at its right end, and a press there
   opens its window: Network on its Wi-Fi page, Bluetooth, the VPN's page
   in Network, Servers. (Network has no Wi-Fi page until `wifi.md` W9
   draws one; until then Wi-Fi's › opens Network as it is.) The tile's middle is the switch; the › is the way
   in.
6. **See the battery** - its percentage, and whether it is charging - at
   the panel's top, beside the version, on a machine with one.
7. **Lock, restart and shut down** from three buttons at the panel's top
   right, the same three as the Kosmos menu's last rows.
8. **Open Preferences** from the gear beside them.
9. **Use the keyboard**: the arrows move between tiles and sliders, Space
   presses, Left and Right move a slider by a step, Return on a tile's ›
   opens its window (HIG 14).

What it does not do, on purpose: join a Wi-Fi network, pair a Bluetooth
device, or set up a VPN. Those need a list, a password, a choice - they
are what Network, Bluetooth and the VPN's page exist for, and the › takes
you there.

---

## Part 2. How it is made

### What it is

**A program of its own, `/Kosmos/Apps/quick.lua`, a popup under the strip**
- the notification history's shape exactly (`notifications.lua`, its
`panel` mode). The Deskbar's press launches it, it draws one window, and it
ends when the window closes.

Why not a part of the Deskbar: every tile is a call to a server - the
audio server, `wifid`, the Bluetooth host, `wgd` - and a Deskbar that asks
one of them inside a press is a Deskbar that stops drawing when that
server is slow (`CLAUDE.md`, *Nothing waits on hardware*; `testing.md`
18.345, the strip that drew nothing for 23 seconds). In a process of its
own, a slow `wifid` holds the panel and nothing else. It is also what the
history already does, so it is one way of opening a panel under the strip,
not two.

**It is Lua.** Nothing on it is a loop over bytes or sits on a deadline:
eight tiles, two sliders, a few calls a second while it is open.

### What supplies each piece

Every piece is something that exists; the panel is the thinnest layer
there is (`CLAUDE.md`, *Kits, servers and drivers supply*).

| Piece | Supplied by | New? |
|---|---|---|
| The window, a popup under the strip | `ui.window{ popup = true }` placed by the window manager, as the history is | - |
| Tiles | **`ui.tile`**, a new kit widget: picture, name, state line, on or off, an optional › | **new, in the kit** |
| Sliders | `ui.slider` with a picture at its left that presses (mute) | the picture is new |
| Volume and mute | `audio.lua`: `audio.set{ master =, master_muted = }`; read from `indicators.lua` | - |
| Brightness | `backlight.lua`: `get`, `set` (`/Devices/backlight`) | - |
| Wi-Fi state | `wifi.lua`: `wifi.state()` | - |
| Wi-Fi on and off | `wifi.lua`, a new `wifi.radio(on)` over **`WIFI_OP_RADIO`** in `wifiproto.h` and `wifid` | **new op** |
| Bluetooth | `bluetooth.lua`: `state`, `power(on)`, `devices` | - |
| Do Not Disturb | `prefs.open("notifications"):set("dnd", on)` - the notifications program reads its rules when something arrives | - |
| VPN | `indicators.lua`'s `vpn_items`, and `vpn.lua` | - |
| Servers | `prefs.read("servers")` for which are on | - |
| Screenshot | `fs.send("/Running/wm", { type = "launch", program = "/Kosmos/Programs/screenshot.lua" })` after the window is gone | - |
| Battery | `indicators.lua` (`heard.battery`) | - |
| Lock, Restart, Shut Down | `fs.send("/Running/wm", { type = "lock" })` and `{ type = "power", action = ... }`, as `kosmosmenu.lua` | - |
| Opening a window from › | `fs.send("/Running/wm", { type = "launch", ... })` with the page as an argument | Network and Servers learn a page argument |

**Two new things, and both are where another program wants them.**
`ui.tile` is the kit's because Preferences' Sound, Network and Bluetooth
pages want the same tile, and because Linux, Sandboxes and Packages each
draw a card with a picture, a name and a state line by hand today.
`WIFI_OP_RADIO` is `wifid`'s because Network's Wi-Fi page wants its switch
too, and a radio left on is the one thing Release 1's Wi-Fi does not yet
let a person stop.

**One copy of each fact.** The panel reads through `indicators.lua`, the
library the strip already reads through, so the volume the slider starts
at is the one the speaker shows. Do Not Disturb is one preference, which
the history's switch and this tile both write. Lock, Restart and Shut Down
are the menu's messages, moved into one function in `kosmosmenu.lua` that
both call (`kosmosmenu.power_items`), not copied.

### What travels how

All of it is messages: a gain, a bit, a state of a few dozen bytes. There
is no stream here, so no region (`CLAUDE.md`, *Control by message*).

### Instant feedback

A tile paints its new state at the press, from what it already knows,
and the call goes after; the state line follows what the server answers
on the panel's own clock (`instant-feedback`; `notifications.lua`'s switch
does this). A slider moves under the pointer and sends at most one `set`
a frame.

### Its busiest path, and where the time goes

**Opening it.** The press, the program's start, its first frame. The
history's open is the measure: the same launch, the same kind of window.
Its first frame asks four servers - the audio server, `/Devices/backlight`,
`wifid`, the Bluetooth host - and each answers at once by its rule; a
server that does not answer leaves its tile saying "…" until it does, and
does not hold the rest. `x86-quick` times press to first frame, and the
budget is the history's.

**Dragging the volume.** One `audio.set` a frame, one small message; the
strip's speaker follows on its next second through `indicators.lua`.

### Where it sits on each desktop

- **The bar at the top**: under the indicators, its right edge on the
  strip's right edge less 8, its top 6 under the strip.
- **The dock**: the same, under the thin strip's indicators (`dock.html`).

Its shape: 380 wide, the float radius (18) as the dock and banners have,
the two-layer shadow, the look's window ground - glass where the look's
glass is on (A4), with the banners and menus. Tiles are cards (radius 10),
two to a row, 64 high; an on tile takes the accent ground and white words,
an off one the quiet ground. Sliders are the kit's, 40 high rows.

---

## Part 3. Steps

1. **Q1, the tile and the panel** - **built in 0.12.263**: `ui.tile`; `quick.lua` with the volume,
   the brightness, Do Not Disturb, the screenshot and the top row; the
   strip's press and Super A. *Test*: `x86-quick` - opens on a press,
   every tile pressed and read back (Do Not Disturb in its preference, the
   volume in the audio server's master), a press outside closes it.
2. **Q2, Wi-Fi and Bluetooth** - **built in 0.12.264**: `WIFI_OP_RADIO` in `wifiproto.h`, `wifid`
   and `wifi.lua`; the two tiles and their ›. *Test*: `x86-wifi` turns the
   simulated radio off and on and reads the state; `x86-quick` the tiles.
3. **Q3, VPN and Servers** - **built in 0.12.265**, and Network and Servers opened on a page.
   *Test*: `x86-quick` with a VPN kept and with one server on.
4. **Q4, the other places drop what moved** - **built in 0.12.266**: the strip's speaker and
   network open quick settings rather than Mixer and Network, on the bar
   and on the dock's strip alike. Mixer stays in the Kosmos menu, under
   Media & Graphics; the sound row has no › in the drawing, so none was
   added. *Test*: `x86-quick` presses the speaker where the Deskbar says
   it drew it, and finds the panel (the design named `x86-display`; the
   quick settings' own suite already boots with a sound card).

---

## A question from Q3

**What Servers' tile does when pressed.** Built: it opens Servers, as its
› does. A switch would have to start the servers a person keeps on, each
with its port and folder, and that knowledge is the Servers window's own
table (`servers.lua`'s `SERVERS`); the panel starting them would be a
second copy of it, or the table moved into a library both use. Off
alone - every running server stopped - would be one call each. For
Diego: keep it opening the window, or move the table to a library and
make the tile a switch.

## Decisions

All five taken as recommended on 5 December 2026: "Yes go ahead with your
recommendations". Super A was free among the window manager's keys
(`wm/keys.lua`) and is bound.

1. **What opens it.** *Agreed: any press on the indicators, and
   Super A*, as the drawing has the status button. The clock keeps
   opening the notification history. The speaker opened Mixer and the
   network Network until Q4; Mixer stays in the Kosmos menu.
2. **The tiles, and their order.** *Agreed: Wi-Fi, Bluetooth, Do Not
   Disturb, VPN, Servers, Screenshot* - two to a row, VPN only on a
   machine with one kept. The drawing had six tiles without names; these
   are its six with Do Not Disturb added and the network tile split into
   Wi-Fi.
3. **Wi-Fi's tile when there is no Wi-Fi.** *Agreed: the tile is the
   network then* - "Wired, 192.168.1.40" - pressing it does nothing, and
   its › opens Network. A machine with neither has no tile.
4. **Restart and Shut Down, asked or not.** *Agreed: not asked*, as
   the Kosmos menu does today; Shut Down from quick settings is a press
   people make on purpose. (The menu and the pad would change together.)
5. **Super A.** *Agreed: yes* (`docs/keys.md` puts the desktop's keys
   on Super), checked against the window manager's Super keys in Q1; if A
   is taken, the next free letter, said here first.
