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
| VPN (`wgd`) | its tunnel, which the stack already takes down with it; the VPN that was on is left with the stack (`NET_OP_TUN_WANTED`) and brought up again, held throughout | 0.12.135 |
| discovery (`mdnsd`) | its port, which the stack lets go once its binder has ended; what it published, kept in a page init holds (`struct mdns_kept`) and announced again | 0.12.138 |
| Intel driver, network stack | the stack attaches again; open connections said lost | |
| audio | streams opened again by the Synth Kit | |
| notifications | its numbering, kept in a page init holds (`struct notify_kept`), so the Deskbar shows the next banner; the history before, lost and said | 0.12.139 |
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

## Step 5: a system application

Every server and driver, running or not, since when, how often restarted,
its lines in the log, and Restart, Stop and Start. Drawn first
(`docs/services.html`) and agreed before it is built.
