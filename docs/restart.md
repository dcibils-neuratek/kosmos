# Restarting what dies

The daily driver's item 6 (`review.md` §6; `roadmap.md`, *Servers and
drivers restarted, from the prompt or from a system application*, agreed
with Diego on 2 October 2026). `design.md` §10 calls this level 2, and
says it is *the* architectural property of a microkernel: a server is a
process, so a server that dies can be started again while everything else
keeps running.

## What was already true

- **Every endpoint outlives its server.** `init` makes each server's
  endpoint and hands it over. The kernel keeps an endpoint alive while its
  *maker* lives (`ipc.c`, `owner`). So a server started again on the same
  endpoint is reached by everyone who already held it, and nobody has to
  look it up again.
- **A dying server's callers are answered** (step 1, built for the shell in
  `testing.md` 18.762). A call the server had taken and not answered is
  woken with `IPC_ERR_GONE` (`abandon_calls_taken_by`). Calls still queued
  wait, and the restarted server takes them.
- **What a dead process held is given back**: its interrupt lines
  (`irq_release_owned_by`), its regions and its capabilities. So a driver
  started again can claim its device again.
- **init is told of every death**, with the exit code and, for a fault, what
  Nebula recorded. Until now it said so and did nothing else.

## Step 2: init supervises - built in 0.12.133

Every server and driver init starts is kept: its name, and how to start it
again - its role, the capabilities it was handed and its authority, or the
image it was run from.

- **A clean exit stays ended.** A driver that finds no device exits with 0,
  on every machine without one.
- **Anything else is a death**: a fault, a nonzero code, or a `kill`. A server
  that *comes back* is started again at once, on the same endpoints, and the
  log says so: `init: the program store started again (1 of 3 this minute)`.
- **Three times a minute, and then not.** A server that dies a fourth time
  within sixty seconds is given up on, and the log says so. One that dies as
  it starts would otherwise loop forever.
- **A server comes back only once it has been made to.** Restarting a server
  whose clients cannot survive it is worse than leaving it dead. Two
  examples:
  - a fresh notification server would number from 1 again, and the Deskbar,
    which asks for what came after the last number it saw, would never show
    another banner;
  - a fresh app registry would forget `/Running/wm`.

  So each server is marked as one that comes back (`back = true` in
  `init.lua`) in the step that makes it so, with a check in the gate. A death
  of one not marked yet is said, as it always was, and left.
- **The shell is not supervised yet.** The desktop runs under it, so the
  shell coming back is the window manager coming back, which is last.

## Step 3: `service`, at the prompt - built in 0.12.134

`restart` is taken: it restarts the machine. So the commands are one program
with three words:

```
service                    every server and driver, running or not
service restart <name>
service stop <name>        stays stopped until started
service start <name>
```

It asks `init` on an endpoint of init's own. Only what holds process control
is given that endpoint: the shell, a Telnet session (`telnetd` declares it,
0.12.136), and the system application of step 5. A
server stopped this way is not a death, and is not started again.

**How init hears both.** init waits in `sys.wait` for a child to end, and a
process waiting there answers nothing. Waking on a clock to look at the
endpoint would be the loop that sleeps for nought, which *Nothing waits*
forbids. So Nebula gains one thing: **a child's end pulsed to an endpoint
its parent names** (`SYS_CHILD_PULSE (cap, code)`). That is QNX's death
pulse, on the pulses Nebula already has (`docs/pulses.md`). init receives on
its `service` endpoint; a pulse with its code means "a child ended", and
init collects every child that is ready with `sys.wait(true)`. A request is
answered. One wait, one loop, and nothing polled.

**The door is a declared shape**, as every system door is:
`user/include/serviceproto.h`. A request is an operation - list, stop,
start, restart - and a name; the list's reply is one fixed row a server:
its name, whether it is running, its process, whether it comes back, the
deaths this minute and in all, and since when. The reply is paged when there
are more rows than one message holds - a row a request, by its index.

**As built.** `user/lib/services.lua` is the door for Lua, with `list`,
`stop`, `start` and `restart`, and `service` is its first user. A program
is handed `/Services` only if the image serves it and it declares `kosmos:
needs services`. A server stopped through it is marked first, so its end
is said as a stop and never counted as a death. A restart collects the old
process before starting the new one on the same endpoints. Each server's
process name (`binfs`) is learnt from the process table, while it is alive
and once more as its end is pulsed, before it is collected.

```
NAME           STATE       PID       UP  DEATHS  WHAT
binfs          running      31      0 s  1 (1)   the program store
notify         running      26      0 s  0       the notification server  (does not come back yet)
```

## Step 4: each server made to come back

One at a time, each with its check in the gate. The table is filled in as
each one lands.

| Server | What a fresh one loses, and what is done about it | Comes back |
|---|---|---|
| program store (`binfs`) | nothing: it serves the image's own files | 0.12.133 |
| library store (`libfs`) | nothing: the same server over the libraries | 0.12.133 |
| VPN (`wgd`) | its tunnel, which the stack already takes down with it; the VPN that was on is kept in a page init holds (`struct vpn_kept`, 0.12.141 - it was kept in the stack, `NET_OP_TUN_WANTED`, from 0.12.135) and brought up again, held throughout | 0.12.135 |
| discovery (`mdnsd`) | its port, which the stack lets go once its binder has ended; what it published, kept in a page init holds (`struct mdns_kept`) and announced again | 0.12.138 |
| Intel driver | nothing above the card: the stack finds it gone at a SEND, or the look it takes once a second, and attaches again with the same ring; connections retransmit | 0.12.140 |
| network stack | every connection and bound port, said lost; the address, asked of DHCP again or given again from a page init holds (`struct net_kept`), and the hold `wgd` asked for; handles numbered above the last stack's; the card taken from the driver; `telnetd`, `vncd` and `httpd` listen again, `mdnsd` binds again and `wgd` connects again | 0.12.141 |
| audio | every stream's ring, opened again by the program's own audio client - a thread that tends every ring it opened, and asks after one whose periods wait half a second untaken - under the number it had, with its fader, from a page init holds (`struct audio_kept`), as are the master, its mute and the output chosen; whatever feeds the ring, Lua or a kit's thread, is told nothing. A watch on the devices is lost | 0.12.142 |
| notifications | its numbering, kept in a page init holds (`struct notify_kept`), so the Deskbar shows the next banner; the history before, lost and said | 0.12.139 |
| Intel Wi-Fi driver (`iwx`) | the network joined, which the station joins again; the station finds the driver gone and gives the fresh one its ring when that one pulses (`WIFI_PULSE_DRIVER`) | 0.12.536 |
| Wi-Fi station (`wifid`) | the network joined, joined again from the keyring if it is a remembered one; a radio turned off, or a network left, stays so, in a page init holds (`struct wifi_kept`) | 0.12.536 |
| `devices`, `appfs`, `drives` | `appfs`: every name in `/Running` | |
| `diskfs` | its journal is replayed; open files said lost | |
| xHCI | keyboard, mouse and the stick under `/Home` found again | |
| `ramfs` | `/Temporary`, lost and said | |
| console, window server | last, if at all | |

**A page that outlives a server** is how `mdnsd` keeps what it was asked
to remember: init makes it, hands it over as a capability, and holds it
while the server comes and goes; the server writes it in a declared shape
and reads it back through the same checks a request gets. It is the shape
the notification server's numbering, which must keep rising across a
restart, is kept the same way (0.12.139).

### The network stack, designed before it is built - and built in 0.12.141

The stack is the one server in step 4 whose clients each hold something
of it: a handle per connection and per bound port, and a region of rings
behind each. A fresh stack has none of them, so the design is about how
each holder finds out, and what it does then.

1. **No handle names a stranger's connection.** A handle is a slot and that
   slot's generation, and a fresh stack would number generations from 1
   again - so a client's old handle could name somebody else's new
   connection, and a `write` would go to the wrong place. The page pattern
   again: init holds a page for the stack with an epoch, raised by each
   stack as it starts, and generations start above it. An old handle then
   names nothing, and is answered `NET_ERR_NO_HANDLE`.
2. **A client told "no handle" knows the stack went**, and does what losing
   a connection already means to it: the Network Kit says the connection
   was lost, as it does when the far end resets it; a TLS session, an SMB
   share and a page loading in JetSki each already handle that.
3. **What the stack kept for others moves out of it.** `wgd`'s VPN, kept in
   the stack since 0.12.135, goes to a page init holds for `wgd` - the
   stack was a convenient place to keep it only while it never died.
   `mdnsd` and `wgd`, holding a port and the tunnel, are told by "no handle"
   and bind or open them again.
4. **The address comes back by DHCP**, asked for again with the same
   identifier, so a router gives the same lease. **The card is attached
   again** - but a driver whose stack died still holds the old ring, and
   answers a new one `ETH_ERR_TAKEN`. So the driver takes the rule the
   stack took for ports (0.12.138): an attach while the one who attached
   has ended replaces it - asked of the process table only then.
**As built (0.12.141).** Points 1, 3 and 4 as written: `struct net_kept`
holds the epoch, how the address was had (DHCP, or given, with the four
addresses) and the hold, and `struct vpn_kept` holds `wgd`'s VPN. Point 2
landed for the programs that listen: `netprogram.lua`'s `poll` reads the
listener over - a third value `fs.poll` now returns - listens again once
the new stack has an address, and tells `telnetd`, `vncd` and `httpd` to
end their connections. `mdnsd` and `wgd` read "no handle" on their next
push and bind or connect again. Still to do: the Network Kit saying a
connection lost on "no handle" to every other client, and the check in
point 5 with a download and the VPN.

5. **The check**: a download under way when `kill net` is typed is said lost,
   a second one started after it completes, Telnet answers again, and the
   VPN and discovery are back. Controls: the epoch not raised (an old handle
   reaches a new connection), and the VPN's note kept in the stack (it is
   not back).

## Step 6: a watchdog - agreed 29 December 2026; H1 and H2 built in 0.12.532

Diego: "a bad driver hangs the system so Kosmos can supervise it and act upon",
"so would this be a watchdog kind of service?", and "yes" to this split. `init`
hears of a server or driver that crashes and never of one that hangs. MINIX 3's
reincarnation server and QNX's availability manager do both.

It is `init`'s work and no service of its own: `init` holds what each one is
started with, and a second service would need that power and a watcher too.

| | What | When |
|---|---|---|
| H1 | **`init` asks each one whether it is there**, and ends one that stays silent; step 2 then starts it again. The thread that does the work answers, or a stuck driver would say it is well. Each has a time limit of its own, and says "still working" while it waits for its device: a slow disk is not a hung one | Release 1 |
| H2 | **A dead driver's device is switched off**: its access to memory (bus mastering) ends with the process, before its memory is given to anyone else. Nothing found in the tree does this today | Release 1 |
| H3 | **A driver that keeps failing is set aside**: left off, the person told, and Try again offered. If a start never finishes, the next one leaves out the driver it stopped at. Never deleted, since a loose cable looks the same | Release 1 |
| H4 | USB, the graphics chip, the disk server and the console come back (the rest of step 4) | after |
| H5 | Nebula restarts the computer if `init` stops answering | after |
| H6 | The computer's own watchdog restarts it if Nebula stops | after |

**One left off refuses its callers (0.12.536).** A call to an endpoint nobody
serves waits, which is right while a server is being started again and wrong
once it will not be: the network stack asked a Wi-Fi driver that had been
stopped, waited for ever, and the watchdog then ended whoever waited on the
stack. So `init` marks the doors of a server that was stopped, given up on or
that exited (`SYS_SERVER_LEFT`): calls queued there and later ones are answered
"gone" until it is started. A door another running server also serves is left
alone.

**H1 as built.** `SYS_SERVER_ASKED` answers nought while a server waits for a
message, else how many times it was asked since the server last collected one.
Only the holder of the right to serve may ask. `init` asks every three seconds
after each server it can start again, and one silent for five looks is ended;
counting looks rather than seconds keeps a paused computer from being taken for
a silent server. Nothing is asked of the server itself, so no protocol changed.
It ends one a look, the longest silent first, since a server waiting for a hung
driver is silent too and answers again once the driver is ended. Three restarts
in five minutes are allowed, and the fourth leaves it off.

Every server that comes back today is looked after, eleven of them: the program and library
stores, the network stack, the Intel Ethernet driver, sound, notifications, the VPN, Bluetooth, the firewall, the names
of the local network and Kosmos's updating. The graphics driver is not one of them, though this said so until 0.12.535;
nor are the Wi-Fi driver and its station, which matter most on a laptop and come next. None waits fifteen
seconds for its device, so there is one limit and no "still working". A driver
that does wait that long needs the word before it joins them.

A server that programs above it keep from running is left alone. When somebody
is silent, `init` looks at the processes twice, 20 ms apart. A server ready to
run both times that got no time is held up, and while one is, only a silent
server that did get time counts: a driver that spins, which is what holds the
others up. A driver that sleeps for ever while programs hold every processor is
found once they finish.

**H2 as built.** Nebula remembers which device's registers a process mapped, and
when the process ends it turns that device's bus mastering off before freeing any
of its memory (`hal_device_let_go`). A driver turns it on again itself, after it
has reset the device (`kosmos_dev_reach`): turned on earlier, the device would go
on writing where the driver before had told it to. Ethernet (Intel, Realtek),
Wi-Fi, SATA and USB. The graphics chips are left out, since the picture on the
screen is read from memory by the same right.

Not covered: the drivers inside Nebula (NVMe, PS/2, virtio, the serial line, the
first sound driver), and a device that writes over memory while its driver lives,
which needs the IOMMU (`security.md` X13).

**The checks**: a driver made to hang on purpose is back within its limit while a
download and the desktop go on; one that is slow and says so is left alone; one that
hangs four times is set aside and said; a device whose driver was killed writes nothing.

**H3's first half, built in 0.12.535**: `setaside` runs with the desktop and holds `/Services`. Every five seconds it
asks init one short question, how many were left off (`left_off` in `serviceproto.h`), and asks for the list only when
that number moved. It posts "The Ethernet adapter stopped working" with Try Again, which starts the driver again. One
that fails again is told again, in place of the first message. A driver that is not made to come back yet (Wi-Fi's,
USB's) and dies is told of too, without the button. init posts nothing itself, so it never waits for an application.

**An unfinished start, the second half, built in 0.12.540.** A driver is a process, so one that hangs does not stop the
others or the desktop. What is left is hardware that freezes the whole computer. The next start has to know, after the
power was cut, and the stick is not reachable until the USB driver runs, so the driver at fault cannot be written down
as it starts. So the loader notes in `\boot\choice` that a start began, and `updated` clears it once the desktop has been
up for ten seconds. A start that finds the note leaves out every driver the desktop can do without: Wi-Fi, sound,
Bluetooth, the graphics chip's and the brightness. Diego agreed to all of them on 30 December.

If that careful start does not finish either, leaving them out is no help, and the ones after are whole again until one
finishes. The same rule keeps a stick whose note can be written but never cleared from being careful at every start.
A stick that takes no notes is never careful, and neither is a computer started from the network.

Calls to a driver left out are refused, as to one that was left off. `setaside` posts one message that names what is
missing. Its button starts the first ("Try Wi-Fi"), the message then offers the next, and Try All starts the rest.
A message a part was tried first: five of them, where the screen shows three.

## Step 5: a system application

Every server and driver, running or not, since when, how often restarted,
its lines in the log, and Restart, Stop and Start. Drawn first
(`docs/services.html`) and agreed before it is built.
