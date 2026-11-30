<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# Several people on one machine

Diego, 29 November 2026: "how hard is to make kosmos multiuser so 2 users
can use it with their own home directories?", then "add multiuser to the
roadmap after login". Written the same day, before any of it is built, for
him to agree to. It is `roadmap.md`'s *Several people, each with their own
`/Home`, after the login's L1-L8*. The screens are `docs/multiuser.html`;
the diagram is `docs/multiuser-architecture.png`, drawn from
`docs/multiuser-architecture.html`.

**In short.** Every program already says `/Home` and reaches only what its
namespace was handed. So a person's home is a folder on the disk,
`/Users/<name>`, handed to their programs as `/Home` through a door of the
disk server that reaches that folder and nothing else. Nobody can name
another person's files, because nothing they run was given a way to. No
permission bits, no user ids in the kernel and no global user table are
needed. What the machine owns - Kosmos's own applications on the disk,
WebKit, the fonts, the models, the network's and the servers' settings -
moves out of `/Home` into `/System` on the disk, which every person reads
and only an administrator's session writes. The lock offers the people of
the machine, each with a password that seals a keyring of their own. Init's
shell builds the desktop's namespace for whoever signed in, and ends it
all at log out.

**Built in this order.** First one person at a time: sign in, use the
machine, log out, and the next person signs in. Two people signed in at
once, switched without logging out, is the last step and the largest, since
it needs a window manager each over one screen.

**What it protects, said plainly.** One person's programs cannot read,
write, list or learn the name of another person's files, keyring, mail or
preferences, and logging out leaves nothing running that can. It does not
protect against someone holding the disk: `/Users` is not encrypted, as
`/Home` is not today (`login.md`, *Not here*). Full-disk encryption would
make each home safe on a lost disk, and with a key per person it would also
make one home safe from another's administrator. It is still a separate
decision.

---

## What assumes one person today, read from the code

Every line below comes from a file.

### One `/Home`, handed to everything

- **Init's shell mounts the whole of `/Home`** through `DISKFS_EP`
  (`user/init/init.lua`, `shell_main`, around line 4998: `ns.mount("/Home",
  disk_cap, "/Home", "disk")`), and **the runner hands the same capability
  to every program it starts** (around line 7880: `if req.disk then
  ns.mount("/Home", req.disk, "/Home", "disk")`). The desktop is started
  from that shell by the boot word `opt/kosmos/boot=wm` (around line 6471),
  so the window manager, the Deskbar, Tracker and every window hold the same
  door.
- **The root a mount names is the client's business.** `ns.mount(prefix,
  cap, root)` rewrites a path in the caller's own process (around line 794:
  `rest = m.root .. rest`). A program holding `DISKFS_EP` can send any path
  under the volume's `/Home` whatever it was mounted as.
- **`/Home/System` is reachable through `/Home`.** `ns.mount_system_apps`
  (around line 720) mounts `/Home/System/Apps/JetSki`, `/Home/System/WebKit`
  and `/Home/System/Media` as `/Kosmos/...` with `readonly = true`, and the
  comment beside it says the folder "is still reachable through `/Home`, as
  all of `/Home` is to every program today". The read-only flag is checked
  in the namespace kit, in the caller's own process.
- **The disk server's main door reaches all of `/Home`.** `diskfs.c` serves
  one folder of the volume, `HOME_ROOT = "Home"`, and three further doors
  with narrower roots (`doors[]`, around line 221): `Keyring` for the
  keyring, `Home/Cache/Maps` for the tiles server and `Home/Models` for the
  LLM server. **The list is fixed when the server is compiled**, each door
  is an endpoint init made at boot and a thread forwarding to the main one
  with a word stamped in the message's tag (`door_main`, around line 2110).
  A door's path is checked by `disk_door_allows` (`diskdoor.c`). It does
  not rewrite paths, and it has no read-only form.
- **The disk's blocks do not leak around it.** `/Devices/disks` and
  `/Devices/blocks` are handed to every program (`SPAWN_ALWAYS`, around line
  4733, and the runner's caps), but `ahci.c` and `xhci.c` refuse reads of a
  range a disk server guarded (`BLOCK_OP_GUARD`, `ahci.c` around line 610),
  so a partition served as `/Home` cannot be read underneath the server.
  This holds unchanged for `/Users`.

### Machine settings kept inside a person's `/Home`

Init reads these at boot, before anybody would have signed in:

| File | Read by | What it is |
|---|---|---|
| `/Home/Preferences/network` | init's network role, around line 7273 | the card's fixed address or DHCP |
| `/Home/Preferences/VPN` | the shell, around line 6219 | the VPN that comes up at boot |
| `/Home/Preferences/servers` | the shell, around line 6253 | Telnet, the web server, the screen at start |
| `/Home/Sandboxes/*/sandbox.txt` | the shell, around line 6233 | sandboxes that start with Kosmos |
| `/Home/System/LLM`, `/Home/System/NTFS` | init, around lines 7347 and 7393 | images of the LLM and NTFS servers |
| `/Home/Fonts` | the runner, around line 7961 | faces the image does not carry |
| `/Home/Packages`, `/Home/System/offered.txt` | `packages.lua` | what is installed, and what the server offers |

`tools/installed.py` writes `/Home/Apps`, `/Home/System/Apps`,
`/Home/System/WebKit`, `/Home/System/LLM` and `/Home/Fonts` into a stick's
or a QEMU disk's home. **98 files in `tools/` name a `/Home` path.** They
keep working only if a person's programs still say `/Home`.

### Servers holding one person's state

| Server | What it holds | Today |
|---|---|---|
| the keyring, `keyring.c` | every saved password | one file, `/Keyring/keyring`, one key, `/Keyring/machine-key` (`KEY_PATH`, around line 56); five doors fixed at compile time (`doors[]`, around line 95) |
| the notification server, `notify.c` | what applications said | one ledger for the machine |
| the SMB client, `smbfs.c` | shares signed into, some at start, with the keyring's passwords | one set for the machine, seen at `/Network` |
| the file sharing server, `smbd.c` | `/Home` folders shared, one visitor account (`KEY_KIND_SHARING`) | holds `DISKFS_EP`, so all of `/Home` |
| the VPN, `wgd.c` | the interface's private key, through the keyring's `vpn` door | one for the machine |
| the app registry, `appfs.c` | `/Running`, the names programs registered | one for the machine: the window manager starts `maild` only `if not fs.getattr("/Running/maild")` (`wm.lua`, around line 4804) |
| the ramfs | `/Temporary` | one for the machine; every program has all of it |
| `maild`, `autod` | `/Home/Mail`, `/Home/Automations` | programs started by the window manager at login (`wm.lua`, around lines 4799 and 4810), so they follow the session already |
| the window manager | the clipboard (`wm.lua`, around line 6022), the look, the shortcuts, the dock | one process, so one session |

### The network's doors

- **`telnetd`** runs every line typed in a connection as a program from its
  own namespace (`launch`, `telnetd.lua` around line 303), starting in
  `cwd = "/Home"` (around line 458). It is started by init's shell from the
  boot word `opt/kosmos/telnetd` (around line 6201), so its namespace is the
  shell's, all of `/Home`. `login.md` L5 makes it ask `Password:`, and
  nothing else, since there is one person.
- **`vncd`** is started by the window manager when `vnc.at_start` is kept
  (`wm.lua`, around line 8054) and copies what that window manager
  composed. `login.md` notes that VNC's type 30 sends a user name, which L7
  ignores.

### Processes and their ends

- **A child outlives its parent.** `process_kill` ends a child and nothing
  else (`kernel/process.h`, around line 860), and the children of a process
  that ended become init's to collect (`process.c`, around line 1568).
  Ending the window manager leaves every window it started running. Process
  ids are not reused (`next_id++`), but a chain of `parent_id`s breaks at a
  parent that has been reaped, so the processes of a desktop cannot be
  found exactly from the table.
- **`SPAWN_PROCCTL` is authority over every process** (`kernel/syscall.c`,
  around line 1785). The shell holds it and passes it to the desktop, and
  the desktop to the task manager.

### Two copies of one piece

`diskfs.c` and `keyring.c` each carry their own `door_main`: a thread that
receives on a further endpoint, stamps a word in the tag, and forwards to
the first. Both are fixed lists. This design needs doors made while the
machine runs, in both servers, so the piece becomes one, in a kit, before
either grows (*Does something already supply this?*).

---

## Feature set

### At the lock

- **The people of this machine**, each a picture and a name, in a row
  under the time. Choosing one shows their password field. Escape goes back
  to the row. With **one person** on the machine the lock is `login.md`'s,
  with no row and no name.
- **A person with no password** signs in by choosing their picture, as
  `login.md` D1 allows for the one person today. The row says so under
  their name ("no password").
- **Restart and Shut Down**, as on the lock today. With somebody else still
  signed in (U8), they say so first.
- **Super+L locks** as `login.md` has it. The lock then shows the person
  who locked it with their field ready, and **Switch Person** under it
  (U8; before U8 this is *Log Out...*).

### Logging out

- **Log Out *name*...** in the Kosmos menu, and **Super+Shift+Q**, as on
  a Mac. Today Super+Shift+Q answers as Super+Q, since a letter with Shift
  falls back to the letter when nobody owns the chord (`keys.lua`,
  `build_super_keys`); Log Out takes the chord. A sheet asks once, with a
  ten-second count, as shutting down does.
- **Every window is told first**, through the window manager's
  `handlers.power`, which shutting down already uses. A window with unsaved
  work answers with its own question, and the log out waits for it (D11).
- **Everything the person started ends**: every window, `maild`, `autod`,
  Xavier's conversation, a Terminal's job, a program started from Tracker.
  Their keyring is sealed, their door to the disk is shut, and what they
  left in `/Temporary` and `/Notifications` goes. Music stops.
- **What the machine runs goes on**: a sandbox that starts with Kosmos, the
  VPN, `telnetd`, the file sharing server, a download the Packages window
  had handed to the machine (none does yet).
- **Then the lock, with the row of people.**

### People, in Preferences

A new page, **People**, beside *Lock* (`login.md` L4):

- **The list**: each person's picture, full name, short name, and kind,
  with *You* beside the one signed in.
- **Add Person...** (an administrator only): full name, short name (made
  from the full name, editable until it is saved), the kind, a picture from
  the ones Kosmos carries or from `/Home/Photos`, and a password typed twice
  in the window manager's sheet, as `login.md` keeps every password out of
  Preferences. *No password* is allowed and said plainly.
- **Change a picture or a full name**: each person their own; an
  administrator anybody's.
- **Make Administrator / Make Standard**: an administrator, for anyone but
  the last administrator.
- **Remove Person...**: an administrator, never themselves and never while
  that person is signed in. It asks what to do with their files (D8).
- **Change Password...** stays on the Lock page, and is each person's own.
  An administrator can **Reset Password...** for a standard person, which
  starts their keyring empty and says so in `login.md`'s words for a
  forgotten password.

### What each person has

- **Their `/Home`**, laid out as `layout.md` §2 has it: Desktop, Documents,
  Photos, Music, Apps, Preferences and the rest. A new person's is made from
  `/Kosmos`'s template on their first sign-in.
- **Their keyring**, sealed under their own password: shares, mail
  accounts, VPN keys, Passwords' entries.
- **Their look, keyboard, shortcuts, dock, Startup items, mail and
  automations.** Every `/Home/Preferences` file stays where it is, because
  it is already in their home.
- **The applications they installed**, in their `/Home/Apps`, each one
  folder with its saves, as `layout.html` agreed on 27 September.
- **`/Home/Shared`**, one folder every person reads and writes (D9).

### What every person shares

- Everything `/Kosmos` shows, the disk's parts included: JetSki, WebKit,
  Video, Music, the fonts added, the models.
- **The machine's settings**, at `/Kosmos/Settings` (the name
  `layout.html` already gave "this machine's settings"): the network, the
  VPN, the servers, the date and time zone, the display's mode, the
  sandboxes. Every person reads them. An administrator's session changes
  them (D6).
- The sandboxes, the network and the printers there will be.

### Over the network

- **`telnetd`**, on a machine with more than one person, asks `login:` and
  then `Password:`, and the shell it gives runs in that person's namespace,
  starting in their `/Home`. With one person it asks only `Password:`, as
  `login.md` L5 does (D13).
- **`vncd`** shows the screen as it is. While the lock shows, a viewer sees
  the row of people and can sign in like the keyboard. With VNC's type 30
  (`login.md` L7) the name the viewer sends chooses the person.

### Two people at once (U8)

- **Switch Person** at the lock leaves the first person's windows running
  and shows the row. The second person signs in to a desktop of their own.
- **Coming back** is a password, and everything is where it was.
- **The screen, the keyboard, the pointer and the sound belong to the
  session in front.** A session behind keeps running and sees no key. Its
  sound is muted (D12).
- **The Deskbar's menu shows who else is signed in.** Restart and Shut Down
  name them before going on.

---

## The architecture

### At a glance

```
                          the lock: a window manager with no /Home
                                       |  UNLOCK(person, secret)
                                       v
     telnetd ---- CHECK(person) --> keyring (C): one keyring per person,
                                       |   /Keyring/<name>/; the people list
                                       |   SIGNED_IN pulse, through `session`
                                       v
                 init's shell (Lua): sessions - asks for the person's doors,
                 builds their namespace, starts their window manager in a
                 group of its own, and at log out ends the group
                         |                                   |
            DOOR(Users/<name>, seen as Home)    DOOR(System, read only)
                         v                                   v
                   diskfs (C): doors made while it runs, on the Door Kit
                         |
     volume:   /Users/<name>/   /System/   /Keyring/<name>/   (/Home moved)
```

### The volume's layout

On the partition `diskfs` serves today as `/Home`:

```
/Users/<short name>/   a person's /Home - Desktop, Documents, Apps,
                       Preferences, Mail, Automations, Settings/JetSki ...
/Users/Shared/         seen by every person as /Home/Shared (D9)
/System/               the machine's
  Apps/                Kosmos's own on the disk: JetSki, Video, Music
  WebKit/  Media/  LLM/  NTFS/
  Fonts/               faces the image does not carry
  Models/              language models, where there is no /Models drive
  Cache/Maps/          tiles, fetched again if lost
  Packages/            the manifests of what is installed here
  Settings/            the machine's settings (below)
  Sandboxes/           the sandboxes' definitions
/Keyring/              the keyring's, through its own door (K3), as today
  people               the people of this machine (below)
  <short name>/        keyring, lock, lock.tries - login.md's files, one set each
```

**The move, once, at the first boot of U2.** Each step is a rename, which
kfs journals and which costs the same for a 2 GB home as for an empty one:
`/Home` becomes `/Users/<first>`, and then its `System`, `Packages`, `Fonts`,
`Models`, `Cache`, `Sandboxes` and the machine's preference files move to
`/System`. Each step looks before it moves (the source there, the
destination not), so a power cut between two leaves a disk the next boot
finishes. `/System/.moved` is written last. The first person's short name
is `opt/kosmos/person` from the boot line when it has one, and otherwise
`owner`, which People can rename later. A disk whose `/Home` is in memory
(`home_in_memory`) has one person, in memory, as today.

**Programs still say `/Home`.** That is why the folder is renamed on the
disk and not in any program: the 98 tools that put and get `/Home` paths,
every application's `/Home/Preferences`, Doom's `/Home/Apps/Doom`, all
reach the same files after the move.

### Every piece, and what supplies it

| Piece | Supplied by | New, changed or there |
|---|---|---|
| A door made while a server runs, and shut | **the Door Kit**, `user/kits/door/`: the forwarding thread `diskfs.c` and `keyring.c` each carry today, as one copy | new kit, from two copies |
| A person's home, seen as `/Home` | `diskfs`: `DISK_OP_DOOR` on its main door, a root seen as another name, read-only or not | changed |
| The machine's folder, read only | the same op, `System` seen as `System`, read only | changed |
| The move to `/Users` and `/System` | init's shell, at the first boot of U2 | new, once |
| The people | the keyring: `/Keyring/people`, and a keyring, a lock file and a count of wrong tries per person | changed (after `login.md` L2) |
| Checking a person's password | the keyring's `lock` and `login` doors, with a person's name added | changed |
| Who signed in | the keyring's new `session` door, held by init's shell alone | new |
| A session | init's shell, `user/init/session.lua`: the person's doors, their namespace, their window manager, the group, the log out | new |
| A session's processes, found exactly | **Nebula: a group word on a process**, inherited at spawn, set by a holder of `SPAWN_PROCCTL` | new, small (D5) |
| The lock with people | the window manager's `lock.lua` (`login.md` L3), with a row | changed |
| The lock before anybody signs in | the same `wm.lua`, started by the shell with no `/Home` | changed |
| Log Out | the window manager, `handlers.power`'s path; the Kosmos menu | changed |
| The People page | Preferences | new page |
| The machine's settings | `/System/Settings`, seen as `/Kosmos/Settings`; `prefs.lua` gains `prefs.machine(name)` | changed |
| Telnet per person | `telnetd.lua`, a person's prompt run by the shell in their namespace | changed |
| Two window managers over one screen | the window server: a describer per session, one in front | changed (U8) |
| `/Running`, `/Temporary`, `/Notifications` per session | `appfs`, the ramfs and `notify` given doors per session, on the Door Kit | changed (U8) |

**Does another application want this?** The Door Kit, yes: the disk server
and the keyring use it at once, and the drive server, the ramfs and the
notification server need the same thing for two sessions at once. *A
folder handed to one program and nothing else* is also what `layout.md` §3
draws for an installed application (Doom handed `/Home/Apps/Doom` alone),
which Diego set aside in `elf.md`; when that narrowing comes, it is one more
`DISK_OP_DOOR`. **Does something already supply it?** Most of it: the
namespace, the runner handing on only what it holds, the doors' path check
(`diskdoor.c` and its host test), the keyring's sealed file and the lock's
slow hash, the window server that outlives a window manager, and
`handlers.power` telling every window before the machine stops.

### Doors made while the machine runs

**`DISK_OP_DOOR`**, on `diskfs`'s main door only, in `diskproto.h`:

```
op          DISK_OP_DOOR
path        "/Users/ana"       the folder it reaches
u.door.seen "/Home"            the name a program uses for it
u.door.read_only  1 or 0
reply       a capability: the door's endpoint
```

- **The door rewrites.** A program says `/Home/Documents/a.txt`, the door
  hands `diskfs` `/Users/ana/Documents/a.txt`, and an answer that names a
  path (a list, a rename) is turned back. A program cannot learn the folder
  its home is in, or another person's short name from it (D2).
- **A read-only door** refuses every op that writes, in `disk_door_allows`,
  beside the `.` and `..` check it already makes. `/System` is handed this
  way to every session but an administrator's.
- **`DISK_OP_DOOR_SHUT`** destroys the door's endpoint. Every capability to
  it, in whatever process still holds one, then reaches nothing. Log out
  shuts the person's doors before it ends their processes, so nothing in
  the gap between can write.
- **The Door Kit** is the thread and its table, written once: a door is an
  endpoint, a word from the entropy source, a root, a seen name, a read-only
  bit and a thread. Doors are kept in a table that grows, as the kernel's
  pools do, and a shut one's slot is used again. `diskfs.c` and `keyring.c`
  move onto it in U1 with their fixed doors unchanged.

**A door is a thread.** Nebula has no wait on two endpoints, and no word on
a capability to tell holders apart, so each door receives on its own. With
people counted in ones and twos, that is two threads a session. A word on a
capability (seL4 calls it a badge) would let one thread serve every door,
and it is noted in *Not here*.

### Init's shell holds the machine, and a session holds a person

**Init's shell keeps the main door** and everything it holds today, and it
stops handing it to the desktop. What it starts before anybody signs in -
`telnetd`, the web server, the VPN's boot, the sandboxes that start with
Kosmos, `ready`, `systemapps` - are the machine's, with `/System` writable
and no `/Home` at all. Each of those reads `/Kosmos/Settings` where it read
`/Home/Preferences` before.

**A session** is new code in the shell, `user/init/session.lua`, with four
operations:

1. **`start(person)`**: asks `diskfs` for the person's home door and for a
   `/System` door (writable when the person is an administrator, read only
   otherwise), and for `/Users/Shared` seen as `/Home/Shared`. Asks the
   keyring for the person's doors (`manage`, `mail`, `smb`, `vpn`), which
   reach their keyring alone. Starts `wm.lua` with those in place of
   `DISKFS_EP` and the machine's keyring doors, in a new group (below).
   Everything the window manager starts is handed what it holds, by the
   runner as today, so the whole desktop is that person's without one more
   line in any application.
2. **`end(person)`**: tells the window manager to log out and waits for
   its answer (D11); then shuts the person's doors, ends every process in
   the group, asks the keyring to seal the person's keyring, and empties
   their part of `/Temporary` and `/Notifications`.
3. **`greeter()`**: starts `wm.lua` with no `/Home`, the machine's look
   from `/Kosmos/Settings/appearance`, and the `lock` door. Its only screen
   is the lock.
4. **`list()`**: who is signed in, for Restart, Shut Down and the Deskbar.

**The runner learns one thing.** `mount_system_apps(req.disk)` uses the
home's door for `/Home/System` today. It takes the `/System` door instead
(`req.system`), and mounts `/System/Apps/<name>` as `/Kosmos/Apps/<name>`,
`/System/WebKit` as `/Kosmos/WebKit`, `/System/Media` as `/Kosmos/Media`,
`/System/Settings` as `/Kosmos/Settings` and `/System/Fonts` as
`/Kosmos/Fonts/Installed`, where the face loader looks for what the image
does not carry.

### Who says a person signed in: the keyring, to the shell

The greeter is a window manager, and a window manager must not be able to
make the shell start somebody's session by saying so. So the word comes
from the keyring, the one process that checked the password:

1. The greeter posts `UNLOCK(person, secret)` on the `lock` door, as
   `login.md` has it, with the person's short name added.
2. The keyring runs Argon2id on its worker thread, opens that person's
   keyring with the key the password unseals, and **pulses the shell on a
   new door, `session`**, which init hands the shell alone.
3. The shell asks the `session` door who signed in and gets the short name.
   It ends the greeter, then `start(person)`.
4. The person's window manager starts with the lock's picture already on
   the screen (the window server outlives a window manager, `init.lua`
   around line 7132), and fades it as `login.md` does.

**A connection** (`telnetd`, and `vncd` from L7) asks `CHECK(person,
secret, address)` on `login`, as `login.md` has it. A yes comes with a
**ticket**, 16 random bytes good for one use and ten seconds. `telnetd`
hands the ticket and the connection's console endpoint to the shell's new
`sessions` door (to `telnetd` and `vncd` alone, by `login_grant`'s rule).
The shell redeems the ticket with the keyring, learns the person, and runs
that connection's prompt in the person's namespace. **`telnetd` never holds
a person's door**: it is the console, and the shell decides what is behind
it. A Telnet session is a group of its own and ends when the connection
does.

### The people, and the keyring per person

`/Keyring/people`, rewritten whole under the journal as the keyring is, a
declared shape in `user/include/peopleproto.h`:

```
"KOSPEOP1"    8 bytes   magic
version       4         1
count         4
per person:
  short       32        lower-case letters, digits and '-', the folder's name
  full        64        UTF-8, what the lock and People show
  picture     32        one of a dozen pictures the image carries (new, in
                        assets/), or "own": a picture People handed the
                        keyring, kept as /Keyring/<short>/picture.png so the
                        lock can show it before any home is open
  kind        4         1 administrator, 2 standard
  flags       4         no password; signed in at boot (D10)
  made_at     8         seconds, the epoch clock
```

- **It lives in `/Keyring`** because a person's kind is authority: written
  in `/System`, an administrator's session could edit it with a text
  editor. Only the keyring writes it, through `lock`'s `ADD`, `REMOVE`,
  `KIND`, `NAME` and `PICTURE`, each refused unless the session asking is
  an administrator's (the keyring knows which session's door a request came
  through).
- **The lock reads it** through `lock`'s `STATE`, which now lists the
  people with their pictures and whether each has a password. Nothing else
  is shown before a sign-in.
- **A person's keyring is `login.md`'s files, in a folder**:
  `/Keyring/<short>/keyring`, `lock`, `lock.tries`, and `machine-key` for a
  person with no password. The keyring holds **one open keyring per person
  signed in**, each under its own key, and the doors it makes for a session
  reach that one alone. `manage` for Ana's Passwords window sees Ana's
  entries and no one else's.
- **The counts of wrong tries are per person**, and the network's per
  address as `login.md` D10 has them. Guessing Ana's password slows down
  guesses at Ana's, and nobody else's.
- **Reset Password** for a standard person, by an administrator, writes a
  new lock file and an empty keyring, keeps the old as
  `keyring.unopened-<date>` as `login.md` does for a forgotten password, and
  needs the administrator's own password in the sheet.

### Which servers run per session, and which know who asked

| Server | One person at a time (U1-U7) | Two at once (U8) |
|---|---|---|
| `diskfs` | a door per session | the same |
| the keyring | one process; a keyring opened per person, doors per session | the same |
| the window manager | one, the session's; the greeter between | one per session |
| the window server | one; it outlives each window manager | one, with a describer per session and one in front |
| `maild`, `autod`, Xavier's window | started by the window manager at login, as today | per session, as today |
| the clipboard | in the window manager, so per session | the same |
| `smbfs` | shares signed in by the session; all of them signed out at log out | knows which session signed in each, a door per session |
| `smbd` | the machine's; a share names a folder of a person's, made by that person or an administrator | the same |
| `wgd` | the machine's; its key in the keyring of whoever set it up | the same |
| `notify` | emptied at log out | a door per session |
| `appfs` (`/Running`) | names end with their processes, so the next session starts clean | a door per session: Ana's `/Running/maild` is not Ben's |
| the ramfs (`/Temporary`) | a folder per session, emptied at log out | a door per session |
| audio, the network stack, the drivers | the machine's | the same; audio plays the session in front (D12) |

**The rule behind the table**: a server that holds a person's secrets or
files knows who asked by which door the request came through, and the door
was made for that session. A server that holds the machine's things is one
for the machine. **No server is told a user id**, and no message carries
one that a server believes.

### A session's processes: a group in Nebula

**Every process carries a group word**, inherited at spawn. A holder of
`SPAWN_PROCCTL` can start a child in a new group (`SPAWN_GROUP`, the word
from the kernel), and `SYS_GROUP_END(word)` ends every process in it. A
process cannot leave its group. This is the kernel knowing about
*processes*, which is its business; it does not know there are people.

- **Log out is exact.** A window started by Tracker after Tracker ended is
  still in the group. Walking `parent_id`s from the table would miss it
  once a parent between them has been reaped.
- **`SPAWN_PROCCTL` becomes the group's** (U8): System Monitor's *End* in
  Ana's session ends Ana's processes and refuses Ben's. In U1-U7 there is
  one session and the change is not needed yet.

### The look before anybody signs in

The lock with people is drawn before anybody's `/Home` is open, so it wears
the machine's look, `/Kosmos/Settings/appearance`, which the first
administrator's choice at install (`installer.md`, *The first person's
choices*) writes. Once a person has chosen their picture, the lock behind
Super+L wears that person's look, as `login.md` has it.

### What crosses in a region, and what in a message

**Everything here is a message**: a door asked for, a door shut, an UNLOCK,
a pulse, a ticket, a log out. Nothing recurs on a clock. A person's files
travel as they do today, through `diskfs`'s regions. Pictures on the lock
are files the window manager reads into its own surfaces.

### What is C and what is Lua

- **C**: the Door Kit; `diskfs`'s door op, its rewriting and read-only
  doors; the keyring's people file, its per-person keyrings, `session` door
  and tickets; the group word in Nebula. Each is a boundary another
  process's correctness depends on.
- **Lua**: init's sessions, the move, the runner's `system` mount, the lock's
  row, Log Out, the People page and `telnetd`'s `login:`. These decide what
  to do and are on no deadline.

### The busiest path: signing in

1. **The row** is drawn from `STATE`, one message, when the lock shows.
2. **Return** on Ana's field: `UNLOCK(ana, secret)`, answered "taken".
3. **Argon2id**, about a quarter of a second (`login.md`, *The
   parameters*). **This is where the time goes, by design.**
4. **The pulse** to the shell; the shell asks who, and asks `diskfs` for
   three doors and the keyring for four. Each is a message and a thread
   started: microseconds.
5. **The window manager starts** with the person's namespace, and the
   Deskbar, the dock, Tracker's desktop and the Startup items after it. This
   is what a boot does today after `opt/kosmos/boot=wm`, and it is the part
   to measure in U4: the time from the pulse to the first frame of the
   desktop, on the M700 and under QEMU, written here when it is known.
6. **Log out** is the reverse: windows told, doors shut, the group ended,
   the keyring sealed, the greeter started. Its cost is the slowest window
   to answer `handlers.power`.

---

## Steps

Each step leaves the machine working, and a test that is never deleted.
Every step through U7 keeps one person at a time. The harness's disks have
one person and no password, so with `opt/kosmos/lock=none` every existing
suite boots straight to that person's desktop, as it does today.

- **U1. The Door Kit, and doors made while `diskfs` runs.**
  `user/kits/door/`, with `diskfs.c` and `keyring.c` moved onto it and
  their fixed doors unchanged. `DISK_OP_DOOR` and `DISK_OP_DOOR_SHUT`, the
  rewriting, read-only doors. `tools/test_diskdoor.c` grows the rewriting
  and the read-only cases, `..` through a rewritten root among them. A guest
  suite `x86-doors`: a door made, a file written through it, the file found
  at the folder's real path through the main door, a read-only door
  refusing a write, a shut door refusing everything to a process that still
  holds it.
- **U2. The machine's files out of `/Home`.** The move to `/Users/<first>`
  and `/System`, resumable. The runner's `system` door and
  `/Kosmos/Settings`. `prefs.machine` and the files that become the
  machine's (D6). `installed.py`, `homeimage.py` and `packages.lua` writing
  the new layout, and the installer's I-steps writing it on a new disk. The
  shell's own programs reading `/Kosmos/Settings`. A suite `x86-move`: a
  disk of the old layout boots and comes up moved; a disk with half the
  renames done (written by `kfs.lua` on the Mac) is finished; a program
  writing into `/Kosmos/Apps/JetSki` is refused by `diskfs` itself, even
  when the program skips the namespace kit and sends the request by hand; and `make test`'s other suites pass with the move done.
- **U3. People, and a keyring per person.** After `login.md` L2.
  `peopleproto.h`, `/Keyring/people`, `/Keyring/<short>/`, `lock`'s `STATE`
  listing people and `ADD`, `REMOVE`, `KIND`, `NAME`, `PICTURE`, `RESET`;
  one open keyring per person and doors per session. `x86-lock-keyring`
  grows two people: Ana's password opens Ana's keyring and not Ben's; Ben's
  `manage` door lists Ben's entries alone; wrong tries at Ana's do not slow
  Ben's.
- **U4. Sessions: sign in, log out.** The group word in Nebula, with a guest
  test in `tests/` (a grandchild whose parent has ended still ends with the
  group). `session.lua`, the greeter, the keyring's `session` door, the
  lock's row, Log Out and its sheet. A display suite `x86-logout`: Ana signs
  in and writes `/Home/a.txt`, logs out; nothing of hers is in the process
  table; Ben signs in, and `/Home/a.txt` is *no such path*; a capability
  Ana's process held, kept by a test program that refused to end, reaches
  nothing; `/Temporary` holds nothing of Ana's. The time from the pulse to
  the first frame, measured and written in *The busiest path*.
- **U5. People in Preferences.** The page, Add Person with the window
  manager's password sheet, pictures, kinds, Remove with D8's choice, Reset.
  The installer's first-person page names the person (`installer.md` I-steps,
  its D1). A display suite through the harness.
- **U6. Telnet and the screen per person.** `telnetd`'s `login:`, the
  ticket, the shell's `sessions` door, a connection's prompt in the person's
  namespace and its group. `run_telnetd.py` signs in as two people and each
  `ls /Home` shows their own. `kosmos_telnet.py` takes a person from
  `KOSMOS_PERSON`. VNC's type 30 user name, once `login.md` L7 is built.
- **U7. The person's servers follow the session.** `smbfs` signs out a
  session's shares at log out; `smbd`'s shares named by person; Mail,
  automations and Xavier checked to leave nothing running and nothing
  readable after log out. A suite signs in as Ana with a share and a mail
  account, logs out, signs in as Ben, and finds neither.
- **U8. Two people at once.** A window manager per session over one window
  server, one in front; keys, pointer and sound to the session in front;
  Switch Person; `appfs`, the ramfs and `notify` given doors per session;
  `SPAWN_PROCCTL` scoped to a group; Restart and Shut Down naming who else
  is signed in. A display suite: Ana plays a sound and leaves a window
  animating, Ben signs in, Ben's screendump has none of Ana's windows, a key
  typed reaches Ben's window and not Ana's, Ana's animation has gone on, and
  Ana comes back to it.

---

## Decisions for Diego

Each with a recommendation first.

- **D1. The volume's layout.** **Recommended: `/Users/<short name>` and
  `/System` at the volume's root**, beside `/Keyring`, with the old `/Home`
  renamed once. What is on the disk then says what it is. Or: `/Home/Users/<name>`
  inside the old folder, with no move, at the cost of `/Home` on the disk
  meaning one thing and `/Home` in a program another.
- **D2. Where a home's folder is turned into `/Home`.** **Recommended: in
  the door, in `diskfs`.** One place knows where a person lives, a program
  never learns the folder's name, and the runner and every program stay as
  they are. Or: in the namespace kit, as `ns.mount`'s `root` does today,
  which is one line in the runner and leaves the real path in every
  program's hands.
- **D3. Applications a person installs.** **Recommended: in that person's
  `/Home/Apps`, with their saves**, as `layout.html` agreed: deleting the
  folder removes it all. Kosmos's own packages (JetSki, WebKit, Media, the
  LLM and NTFS servers) are the machine's, in `/System`. Or: every package
  the machine's, installed once for everyone by an administrator, with the
  saves moved to each person's home - one copy of Quake on the disk, and a
  change to how every installed application keeps its saves.
- **D4. Kinds of person.** **Recommended: two, administrator and
  standard.** An administrator's session gets `/System` writable: it
  installs Kosmos's packages, changes the machine's settings (network,
  servers, VPN, time zone, display), manages People and resets a standard
  person's password. A standard person changes their own home and nothing of
  the machine's. The first person is an administrator, and there is always
  at least one. Or: everybody equal, every session writing `/System`.
- **D5. A session's processes.** **Recommended: a group word in Nebula**,
  inherited at spawn, ended as one, a few dozen lines in `process.c` and a
  syscall. Or: init works the session out from `parent_id`s, which misses a
  process whose parent has been reaped.
- **D6. Which settings are the machine's.** **Recommended**: the machine's,
  in `/Kosmos/Settings`: network, VPN, servers (Telnet, the web server, the
  screen, sharing), date and time zone, the display's mode and rendering,
  power (the power button, sleep when there is one), the sandboxes, the look
  of the lock before anybody signs in. **A person's, in `/Home/Preferences`
  as today**: the look, the keyboard and its shortcuts, the mouse, the dock,
  Magnet, the Startup items, notifications, every application's own. Or:
  everything a person's, so each person brings their own network settings
  to the machine.
- **D7. Can an administrator read another person's files?** **Recommended:
  no.** No session is handed another person's door, and People has no
  *Open their home*. What an administrator can do is remove a person and
  take their files (D8). The page says plainly that anyone with the disk can
  read every home, until there is disk encryption. Or: an administrator's
  Tracker can open `/Users`, as macOS's root can.
- **D8. Removing a person.** **Recommended: ask, with *Keep the files* the
  default.** Kept, the folder becomes `/Users/<short> (removed <date>)`,
  reached by nobody; an administrator can later *Give the files to...*
  someone, which moves the folder into that person's home. Deleted, the
  folder goes to nothing at once. Either way the keyring goes, since it
  cannot be opened without the password. Or: always deleted.
- **D9. A folder everybody shares.** **Recommended: `/Users/Shared`, seen
  by every person as `/Home/Shared`**, read and written by all, a place in
  Tracker's sidebar. Or: nothing shared on the machine, files passed on a
  stick or by SMB.
- **D10. Signing in at boot without a password.** **Recommended: only on a
  machine with one person who has no password**, which is today's machine
  and the harness's. With two people the row is always shown, so nobody
  arrives in someone else's desktop. Or: a person may be marked *signed in
  at boot*, whatever the others.
- **D11. Log out with unsaved work.** **Recommended: as shutting down
  does.** Every window is told through `handlers.power`; one with unsaved
  changes asks, and the log out waits for its answer or for Cancel. Or: a
  log out that ends everything after the count, unsaved or not.
- **D12. Sound from a session behind (U8).** **Recommended: muted** while
  another person is in front, and back when its person returns. Or: kept
  playing, which lets music play on for someone away and lets their
  notification sounds reach someone else's desk.
- **D13. Telnet's question.** **Recommended: `login:` only on a machine
  with more than one person**; with one, `Password:` alone, as `login.md`
  L5. Or: always `login:`, which every suite's client would then answer.
- **D14. A guest.** **Recommended: later, after U8.** With doors it is
  cheap: a session whose `/Home` is a ramfs folder, emptied at log out,
  with no keyring. Or: in U4, beside the first people.
- **D15. `design.md`'s "Multiuser and Unix-style permissions (capabilities
  solve it better)".** **Recommended: changed to say that Unix permission
  bits and a global user table stay out, and that several people are built
  from capabilities, as `multiuser.md` has it**, the day this is agreed,
  with the README's decision log. Or: kept until U4 lands.

---

## Not here, and why

- **Unix permissions, owners on files, user ids in Nebula.** A file has no
  owner because nobody reaches a file they were not handed a door to. A
  kernel that knew users would be a kernel that knows something besides
  threads, address spaces, IPC and capabilities.
- **`sudo`, or a program run as another person.** A session holds what its
  person was given. Asking for more, once, is `packages.md`'s P4, *powers
  asked for*, and it would ask through the same `lock` door.
- **Disk quotas.** One person can fill the volume for everyone. `/Sandboxes`
  and `/Models` already live on drives of their own for that reason, and a
  quota per door is a later question for `diskfs`.
- **Encrypting each home.** It is what would keep one home from someone
  holding the disk, or from an administrator who boots another system. It
  needs `login.md`'s full-disk encryption first, with a key per person
  sealed under their password, and kfs encrypting a folder's blocks with
  its own key. A separate decision, and larger than this one.
- **Network accounts** (a directory server, signing in with an account kept
  on another machine). Kosmos has no use for one yet.
- **A word on a capability** (seL4's badge), which would let one thread
  serve every door. Doors are threads, two a session, and that is not yet a
  cost worth a kernel change.
- **Several screens with a person each.** One window server drives what
  screens there are, and U8 puts one session in front of all of them.
- **Narrowing an installed application to its own folder.** The same door
  op does it, and `elf.md` keeps it set aside until using the system says
  it is time.
