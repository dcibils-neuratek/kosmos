# A firewall for Kosmos

Designed 26 December 2026. The five questions at the end are answered, all as
recommended, and the windows are agreed as drawn. F1 (0.12.437), F2
(0.12.438) and F3 (0.12.439) are built. Diego,
the same day: "We need to design and add a firewall service and preferences
app to Kosmos to protect it from outside attacks and control over input and
output network connections".

The windows are `firewall.html`, the diagram `firewall-architecture.png`,
drawn from `firewall-architecture.html`.

## In short

Other computers reach only the services a person turned on, and only from
the local network unless the person says otherwise. On a network marked
Public, nobody reaches anything. Each program's own connections are listed,
and any program can be blocked.

## What a person can do

**Overview**
- See whether the computer is protected, and turn the firewall on or off.
- Mark the network it is on as Home or Public. A new network starts as
  Public, and a notification says so.
- See how many connections were refused and how many programs were stopped.
- Disconnect everything with one switch.

**Incoming**
- Choose who reaches each service in Servers: nobody, chosen computers, the
  local network, or anyone.
- See any other program that waits for connections, and choose the same.
- Answer ping or not. On a Public network it never answers.
- Block an address for 15 minutes after 10 wrong passwords in a minute, and
  keep a list of addresses that are always blocked.

**Programs**
- See each program that has used the network, where it connects now, and set
  it to Allowed, Local network or Blocked.
- Choose what happens the first time a program connects: allow, ask, or
  block.

**Activity**
- See what was stopped in the last seven days, and allow or block from there.

**At the prompt**: `fw`, `fw block <address>`, `fw public`, `fw off`.

## What the stack did before F1

Read in `user/servers/net.c` before this was written:

- A port nobody listens on answers nothing. IPv6 does not exist here, and
  fragments and packets with IP options are dropped.
- **Any program that has the network may listen on any port**, and everyone
  who can reach the machine can reach it.
- **A second program can take a port from the first.** `NET_OP_LISTEN` on a
  port already listened on clears the first listener and hands the port to
  whoever asked. F1 refuses it unless the asker runs the same file.
- A flood of half-open connections can hold up to a sixteenth of the
  machine's memory. F1 limits them, in total and per address.
- Ping is always answered.
- A DNS answer was taken from any machine that guessed the question's number.
  Found while F1 was built.

## What it is made of

| Piece | Supplied by | |
|---|---|---|
| The decision about a packet or a connection | `user/servers/fwrules.c`, in the stack's process: a table and one function, with no I/O | new |
| Where it is asked | `net.c`: a SYN for a listener, a datagram for a bound port, a ping; `CONNECT`, `UDP_BIND`, `LISTEN`, `RESOLVE`, and each datagram a program sends | grown |
| Rules kept, questions asked, activity written | `firewalld`, a C server | new |
| The rules' file | `/Home/Preferences/firewall` | new |
| Which program is asking | `SYS_SENDER`'s `from`, the file it runs, which the program cannot change | as it is |
| A network's identity | the Wi-Fi network's name with its router's hardware address; for a cable, the router's hardware address | grown |
| Wrong passwords | the keyring and `smbd` tell `firewalld` | grown |
| The window | `ui.sidebar`, `ui.cards`, `ui.sheet` | as it is |

**Control by message, data by region.** The rules go to the stack as one
table in a region, replaced whole. What was stopped comes back in another,
once a second. The same address stopped again raises a count, so a flood
cannot fill the log.

**Who may change the rules.** The stack takes rules through a door of its
own, as it takes the VPN's. Only `firewalld` holds it, and only the Firewall
window and the `fw` program are handed `firewalld`'s
(`kosmos: needs firewall`). A program with the network cannot open a port
for itself.

**The busiest path costs nothing more.** Packets of an open connection match
their connection first, as now, and are never checked against the rules.
Changing a rule closes the open connections it forbids.

**A rule never waits.** The stack does not hold a packet while a person
decides. With Ask me, the program's `CONNECT` stays unanswered, as one
waiting for a slow server does, and everybody else is served.

**When something is missing.** Until rules arrive, nothing comes in and
programs go out. If `firewalld` stops, the stack keeps its rules and init
starts it again. A stack started again is closed until it has them. If the
file cannot be read, nothing comes in and the window says why.

**Always let through:** the machine to itself, DHCP and ARP. The VPN's
tunnel is a network of its own, and its kill switch works as it does now.

## What it does not do

- It does not protect a service from a fault in that service. A computer
  that may reach File Sharing can still attack File Sharing.
- It does not read what programs send, so it finds no viruses.
- A rule names a program by its file. A program able to change files in
  `/Home` could replace an allowed program kept there; `confine.md` is the
  answer to that.
- Linux and Android in their sandboxes each count as one program.
- An address can be forged on a local network, so Chosen computers is a help
  and not a password.

## Steps

- **F1. Closed from outside - built, 0.12.437.** `fwrules.c` with its Mac
  test, the local network rule, half-open limits, one owner per port. A guest
  test scans the machine from a second one. The door moved to F2, where
  `firewalld` is the first to use it.
- **F2. `firewalld` - built, 0.12.438.** The stack's door for rules, and the
  `fw` program: rules kept, Home and Public, activity, wrong passwords.
- **F3. The window - built, 0.12.439**: Overview, Incoming and Activity,
  opened from Preferences, Network, Servers and the notice about a new
  network.
- **F4. Programs**: rules for what goes out, and the page.
- **F5. Ask me**, and Block on a connection in System Monitor.

## What F1 decides

- **Local** is an address the cable's or the radio's own mask covers, other
  than this machine's own and the network's first and last. An office of
  several networks counts as one network and the internet until F2 lets a
  person say otherwise.
- **The tunnel is not local.** Nobody on the VPN reaches this machine until
  F2 can mark the VPN's network as Home.
- **An answer is let in** for three minutes after a program's last datagram to
  that address and port. The stack remembers 4096 of them, and forgets the
  one used longest ago first.
- **DNS** is believed only from the server that was asked.
- **32 connections from one address** may be unfinished. Half the table may be
  in all, and after that a new one takes the oldest one's place.
- **File Sharing's "This network only"**, turned off, lets in nobody more
  until F2, since the stack answers the local network alone. F2 makes that
  switch a rule here.
- **A machine that is turned away hears nothing**, the same as from a port
  nobody listens on.

## How F2 is made

Settled on 26 December 2026, from reading what the pieces do.

- **The stack decides whether the network is Home.** The rules carry the list
  of Home networks, each a Wi-Fi name and its router's hardware address, and
  the stack compares the network it is on. A new network is Public from its
  first packet, with no moment in which the last one's rules still hold. Until
  the router's hardware address is known the network counts as Public.
- **A rule names a program**, by the file it runs, or by its name for a server
  in C such as `smbd`. The stack knows it for every listener and every bound
  port. A program that takes Screen's port while Screen is off gets its own
  rule and none of Screen's.
- **What was stopped is a table and not a ring**: one row for an address and a
  reason, with how often, how many ports and when. The stack writes it in a
  region and `firewalld` reads it. A flood raises counts, and rows nobody
  added to lately make room.
- **The keyring reports wrong passwords**, for Telnet and SSH, and `smbd`
  reports its own. Each sends `firewalld` a pulse with the address, so
  neither waits for it. **Screen's go through the stack**: `vncd` checks its
  own password, and `conn:wrong_password()` tells the stack so about that
  connection. `firewalld` counts it when it next asks, within a second.
  `vncd` holds no door to the rules, and can complain only about whoever is at
  the other end of a connection it accepted.
- **The settings are lines a person can read**, in
  `/Home/Preferences/firewall`, where every other setting is: `home cable`
  and the router's address, `public wifi`, `program local` and the file,
  `block` and the address. Networks marked Public are kept too, so a network
  is new once.
- **The first network after an update** is Home when there is no such file and
  a service was already on, in Servers or by the boot's words. A new
  installation has neither, and starts as Public.
- **File Sharing's "This network only"** and the checks in `telnetd`, `vncd`
  and `smbd` give way to the rules, so there is one place that decides.
- **Who was stopped is kept beside the settings**, in
  `firewall.activity`, for seven days and at most 2000 rows. The same address
  stopped for the same reason within an hour is one row. It is written once a
  minute, so the last minute is lost if the power goes.
- **An address blocked for wrong passwords** is let in after 15 minutes, or
  when `firewalld` starts again.
- **Turning the firewall off lets in everybody a router passes on**, the far
  machine as well as the neighbour, which is what off means.
- **Another router's address on the same cable is another network**, and
  Public. Somebody on the local network who pretends to be the router can
  close this machine that way. To open it they would need to know the hardware
  address of a router marked Home.

## The window beside its drawing

Built as `firewall.html` draws it, but for these:

- **Programs**, the "Programs stopped" row and Activity's All, Incoming and
  Programs wait for F4, which is what fills them.
- **The services have the names Servers gives them**: File sharing, Screen
  sharing, SSH, Telnet and Web.
- **Computers are addresses.** The drawing gives them names, and nothing here
  knows the name of a computer on the network yet.
- **A program that waits for others and is no service of Servers** is listed
  under *Programs that asked to be reached*, this computer's own name on the
  network (`mdnsd`) among them.
- **Change... in Servers opens a second window** when one is open already, as
  every place opened from another window does.

What it needed of the kit is in `ui.cards`: a picture or a time before a row's
name, a value beside a control, a banner, a note and buttons under a group,
and scrolling, which Servers uses now in place of its own. `ui.radio` is new.

## To check while building

- Which file JetSki's network process gives, and Mail's WebKit's: both must
  count as their application.
- An update from a version without a firewall marks the network in use as
  Home, so a machine reached by Telnet or VNC stays reachable.

## Decided by Diego, 26 December 2026

"Firewall answers: yes to all", "Show me the mockup and design first", then "Firewall Mockup is perfect".

1. **A window of its own**, opened from Preferences, Network and Servers.
   It has four pages.
2. **A service answers the local network** when it is turned on, and the
   internet only when a person says so.
3. **A new network starts as Public.**
4. **Programs may connect without asking**, with Ask me as a choice.
   A question for every program teaches people to press Allow.
   (Changed on 29 December, `security.md`: a signed application connects to
   what it declared, and one from anywhere else asks once.)
5. **F1 to F3 in Release 1, F4 and F5 after it.** (F4 and F5 moved into
   Release 1 on 29 December: `security.md`, X8.) Protection
   from outside matters most to somebody who installs Kosmos, and it is the
   smaller half.
