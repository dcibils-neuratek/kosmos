<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# The login: one password, asked before the desktop

Diego, 29 November 2026: "kosmos needs a password of login of some sort",
"right now the system is exposed", "so we need to design a login screen with
the username and password like macos", "or at least a password only as we
dont have multiyser capability", "right?". Written the same day, before any
of it is built, for him to agree to. The screens are `docs/login.html`, the
diagram `docs/login-architecture.png`, drawn from
`docs/login-architecture.html`. It is `roadmap.md`'s *Two of them pulled to
the front*, first entry, and the second half of `state.md`'s daily-driver
item (10), "Telnet and VNC off in a stable build, then the lock screen".

**Where it stands (0.12.162, 30 November 2026).** L1 to L3 are built:
BLAKE2b and Argon2id in the Crypto Kit, the keyring sealed under a password
behind its `lock` and `login` doors, and `x86-lock-keyring` holding it with
62 checks (`testing.md` 18.1064); and the lock in the window manager,
`user/lib/wm/lock.lua` - the first-password sheet, the boot lock, Super+L,
*Lock Screen* in the menu, idle after ten minutes, and `lock=none` for the
harness - held by `x86-lock` with 17 checks (18.1069); and D16's user name in
0.12.163, on the sheet and at the lock, kept in `/Keyring/people` (18.1070); and D17, the person's picture, chosen from ten on the sheet and shown at the lock, in 0.12.164 (18.1071); D18, signing in at
boot, in 0.12.165 (18.1072); and L4, Preferences' Lock page, in 0.12.166
(18.1073); and L5, Telnet asking for the password, in 0.12.167 (18.1074).

**In short.** Kosmos asks for **a user name and a password** (D16, which
replaced "one password and no user name" on 30 November 2026). The name is
the first person of `docs/multiuser.md`'s people, and the folder their home
will live in, `/Users/<name>`. The
password is asked **at boot, before any window**, and again after
**Super+L** or a few idle minutes. The window manager draws the lock itself
and takes every key while it shows, so no application hears what is typed.
The password is never stored. What is stored is **the keyring's key, sealed
under a key made from the password by a slow hash**. The keyring that
`docs/keyring.md` built opens only when the password is right, and that
check is the only one there is. The keyring's key then no longer sits on
the disk beside its file, which is what K9 asked for. **The same password
guards the network.** `telnetd` asks for it before it gives a shell. `vncd`
serves the screen only on a machine that has a password.

**What it protects, said plainly, because it is easy to overstate.** The
passwords in the keyring become safe from anyone who has the disk without
the password, and the stick or the machine can be lost without losing them.
The screen and keyboard become safe from whoever walks up to a running
machine, and the shell and screen from whoever is on the same network.
**`/Home` is not encrypted.** Someone who can take the disk out, or change
the boot command line, can still read every file in it. Closing that gap is
full-disk encryption, and it is a separate decision (*Not here*).

---

## What exposes the machine today, read from the code

This is the case for doing this, and every line below comes from a file:

- **`telnetd` is a shell for anyone on the local network.**
  `user/bin/programs/telnetd.lua`: "No key and no password: Diego's choice".
  The only guard is `netprogram.lua`'s `neighbours`, which lets in this
  machine's own subnet. On a café's or a hotel's Wi-Fi, that subnet is
  everybody there. The shell has `get` and `put`, so it reads and writes any
  file. It starts from the boot word `opt/kosmos/telnetd`
  (`user/init/init.lua`, around line 6138), which development sticks and
  every network boot carry. It also starts at every boot once the Servers
  window has kept `telnet.at_start`, and `servers.lua` defaults that to
  `true`.
- **`vncd` serves the screen with no password unless one is set.**
  `user/bin/programs/vncd.lua`: "none, or VNC Authentication when the
  Servers window has a password". The window manager starts it at boot when
  `vnc.at_start` is kept (`wm.lua`, around line 8740), and the Servers
  window defaults that to `true` and the password to `""`. A viewer only
  watches unless `control` is on, or unless the boot word
  `opt/kosmos/vnc=control` lends keys and the pointer to every viewer.
- **The screen's password is kept as typed in `/Home/Preferences/servers`**
  (`servers.lua`, `password_field`, through `prefs.lua`). Every program is
  handed `/Home`, so every program can read it. This is the one secret on
  the machine that is not in the keyring.
- **The keyring's key is beside its file.** `user/servers/keyring.c` reads
  `/Keyring/machine-key`. Programs cannot reach it (K3, K7, and `ahci.c`
  refusing reads of a guarded range on `/Devices/disks`), but whoever has
  the disk has both. K8, which would move the key into the firmware, is not
  built: there is no `SYS_BOOT_SECRET` in the tree.
- **Nobody is asked anything at the keyboard.** Whoever sits down has the
  desktop, Passwords with its **Show** button (decision 5 of `keyring.md`),
  and every remembered sign-in.

---

## Feature set

### Setting the password

- **No password is the default** (D1, amended 4 December 2026; Diego: "By
  default there is no user pass", "Unless the user opts in for a user and
  password, login screen security"). A machine with none starts its
  desktop and asks nothing. Until that day the sheet below came at every
  boot until a password was set or *Don't ask again* was ticked.
- **A person opts in from Preferences**, on the page called **Lock**: *Set
  Password...* when there is none, which opens the window manager's sheet
  titled *Choose a password for this machine* - the password twice, an
  optional hint, *Sign in automatically*, **Cancel** and **Continue** - and
  *Change Password...* and *Remove Password...* when there is one.
- **The password itself is typed into a sheet the window manager draws**,
  never into a field of Preferences. Preferences only asks for the sheet to
  be shown. So the only processes that ever see a password typed at this
  keyboard are the window manager and the keyring (*Who draws it*).
- **What makes a good one is said, not enforced.** Below the field: "At
  least eight characters. A sentence is easier to remember than a word."
  There is a minimum of 4 characters, and nothing else is required. A
  person who wants "1234" has chosen it, but the sheet says what that is
  worth.

### The lock

- **At boot, before any window.** If a password exists, the window manager
  starts with the lock showing, before the Deskbar, the dock, the desktop's
  icons, the Startup items or the automations (D7). Behind the lock is the
  wallpaper, blurred, and nothing else. A window drawn blurred would still
  show its shape.
- **What the lock shows**: the time, large, and the date, as macOS's lock
  does. **The KOSMOS logo in the top-left corner** of the lock, 320 points wide (Diego: "it needs to be smaller by 20% at least", "its all too crowded in the middle and centred"): the K
  from the book's cover, a blue stem and coral arms leaning forward, with
  the name beside it in the cover's IBM Plex Sans Condensed
  (`docs/kosmos-logo.html`, the files in `assets/brand/`, the lock's being
  `kosmos-lockup-night.svg`). Diego, 29 November, of `docs/bookcover.html`:
  "using that cover style we need to create a KOSMOS logo with that K
  letter and we should use it on the new login screen". He had asked for
  "a nice Kosmos logo in there as well" earlier that day. The first mark
  drawn, *Core* (`docs/logo.html`), he turned down ("i dont lik e that
  planetary thing logo"), and from a second round he chose *Split*
  (`docs/logos.html`, "i like logo number 5"), which is the K the cover
  and this logo use. The lock is where the logo lands first; the dock's
  Kosmos button, About and the boot screen follow it from the same files,
  one picture in the image rather than a copy each. The name under the
  mark that the first drawing had is gone, since the logo says it. One
  password field. Below it, *Restart* and *Shut Down*. In the
  corner, the battery when there is one and the network's symbol. A
  **count** of notifications that arrived while it was locked, and never
  their text (*What it shows, and what it does not*).
- **Super+L locks**, from anywhere, and so does *Lock Screen* in the Kosmos
  menu. Nothing behind the lock stops. Music keeps playing, a download goes
  on, and a sandbox keeps running. Super+L is free today: `user/lib/wm/keys.lua`
  binds Super with Space, X, /, Shift+3, º, Tab, Q, H, G, C, the arrows and
  Alt+1 to 5, and never L. It is bound as `fixed`, like Super alone and
  Super+Tab, so Shortcuts cannot move it or give it away (D11).
- **After a time idle**, chosen on the Lock page: Never, 1, 5, **10** (the
  default, D6), 30 or 60 minutes without a key or the pointer moving. A
  window playing a film holds the lock off as it would a screen saver, by
  asking the window manager to (`hold_idle`, new). Without that, a film
  watched with no hands on the keyboard locks after ten minutes.
- **On waking and on closing the lid, later.** Kosmos has no suspend yet
  (`roadmap.md`: "Sleep only once there is a suspend to ask for"), and the
  T14's lid is not read. When either arrives, it locks as Super+L does, and
  the Lock page's *Require the password after sleep* row is already there
  for it, greyed until then.
- **Typing**: every key goes to the field and to nothing else. That includes
  Super, the user's own shortcuts, the clipboard prefix Control-W, a key
  from a VNC viewer, and a key an automation would send. Return checks the
  password. Escape empties the field. Volume and brightness keys still work,
  as on a Mac. A capture key (Super+Shift+3, PrtSc) does nothing.
- **A wrong password**: the field shakes, empties, and says *Wrong
  password*. After three wrong tries the hint is shown, if there is one, and
  each further try waits longer: 5 s, 15 s, 30 s, 1 min, then 5 min at most,
  with the wait counted down under the field (D10). **The machine never
  locks its owner out for good, and never erases anything because of wrong
  tries.** A wrong guess costs whoever is guessing time. It costs the owner
  nothing they cannot wait out.
- **A right password**: the lock fades in a quarter of a second, and
  everything is where it was. At boot, the desktop starts from that moment.
- **Restart and Shut Down** are on the lock, as on a Mac. They go through
  the window manager's `handlers.power`, which every window is told about
  first, as it is today. A machine you cannot turn off is the failure this
  desktop avoids, and anyone at the keyboard can hold the power button
  anyway.

### Changing it, and removing it

- **Change Password...** asks for the old password, then the new one twice
  and a new hint. It reseals only the keyring's key, not the keyring
  (*How the keyring opens*), so it takes one slow hash for the old password,
  one for the new, and a write of under 200 bytes.
- **Remove Password...** (D1) asks for the current password, says what
  removing it means ("Anyone at this keyboard will have the desktop, and
  the keyring's key goes back on the disk beside it"), and puts the machine
  back where it is today.

### Forgetting it

**What is lost has to be said plainly. The keyring's contents are lost.**
Every remembered share, mail account, VPN key and sharing account was sealed
under the password, and no one can open them without it, including Kosmos
and including us. That is what the lock is for. `/Home` is not lost. Every
file in it is still there, because `/Home` is not encrypted.

- **There is no "forgot password" button on the lock.** One there would be
  a way past the lock for anyone at the keyboard.
- **The way back needs the boot command line**: `opt/kosmos/lock=forgot`,
  written to a stick's `\boot\kosmos.cmdline` or a network boot's line.
  Whoever can change that can already take the disk out, so this gives away
  nothing that is not already given away (D9). Booted with it, the window
  manager says what will happen, using the same sentence as the paragraph
  above, and asks for a new password. The keyring then starts empty.
- **Nothing is deleted.** The keyring that would not open is kept as
  `/Keyring/keyring.unopened-<date>` with its lock file beside it, as
  `keyring.md` already does for a file that does not open. If the old
  password comes back to mind, `keyring open-aside` (later) opens it with
  that password and merges what was in it.

### Over the network

- **`telnetd`**, on a machine with a password: `Password:` before the first
  prompt. Echo is turned off with Telnet's `WILL ECHO` for that one line,
  and back on after. Three wrong tries close the connection, and the delays
  count per address, separately from the keyboard's (*Wrong tries*).
  `tools/kosmos_telnet.py` gets the password from the Mac's Keychain
  (`security find-generic-password -s kosmos-<host>`) or from
  `KOSMOS_PASSWORD`, and never from a file in the repository.
- **`telnetd` on a machine with no password** (D4): if it was started by the
  boot word `opt/kosmos/telnetd`, it serves as it does today. Whoever wrote
  the boot line chose that, which is the argument `vncd`'s `LENT_BY_BOOT`
  already makes. It says so in its log, and to each connection: "This
  machine has no password: anyone on this network has this shell." Started
  from the Servers window, or from `at_start`, it refuses: "set a password
  in Preferences' Lock page first". **This is what keeps the 35 suites that
  drive a guest through `telnetd` unchanged.** They boot a fresh disk with
  no password, by the boot word.
- **`vncd`** (D5): **it does not serve on a machine with no password.** The
  Screen page says why and has a button to the Lock page. On a machine with
  one, a viewer authenticates before it sees anything. **The protocol
  decides how**, because VNC Authentication cannot use a password that is
  kept only as a slow hash (*VNC, and why it is the awkward one*).
- **A viewer who is in sees the lock when the machine is locked**, because
  `vncd` copies what the window manager composed, and the lock is what it
  composed. A viewer allowed to type can unlock it with the password, the
  same way the keyboard does.

### What it shows, and what it does not

| On the lock | Shown | Why |
|---|---|---|
| The time and date | yes | what a glance at a locked machine is for |
| Battery, network symbol | yes | the Deskbar's indicators, without their menus |
| Notifications | **a count**, "3 notifications" | the text of a mail's subject is exactly what a lock should hide |
| The hint | after 3 wrong tries | macOS's rule; anybody with the disk can read it, and the Lock page says so |
| Now playing | not in the first version | a later row, with controls but no titles if Diego wants it |
| Windows, even blurred | **no** | shapes and colours say what is open |
| The user's name | **no** | there is none (*Not here*) |

---

## The architecture

### At a glance

```
            keyboard, pointer, VNC viewer's keys
                         |
                 window manager (Lua)  --- lock mode: draws the lock,
                         |                 holds every key, the secret
                         |                 kept in a C buffer
                         |  UNLOCK (message), pulse back when done
                         v
     telnetd, vncd --> keyring (C)  --- `lock` door (wm only),
          CHECK          |              `login` door (telnetd, vncd)
                         |  Argon2id on a worker thread, 64 MiB
                         |  `/Keyring/lock`: the file key, sealed
                         v
                 the Crypto Kit: BLAKE2b, Argon2id (new), AES-CCM (there)
                         |
                 diskfs's second door: `/Keyring` only (K3, there)
```

### Every piece, and what supplies it

| Piece | Supplied by | New, changed or there |
|---|---|---|
| The lock screen, the first-password sheet, the change sheet | the window manager, `user/lib/wm/lock.lua`, a mode of `wm.lua` | new |
| Composing it | the window server (`windowserver.c`), a wallpaper blurred by `gfx`'s `blur.c` | there |
| The password while it is typed | `crypto.secret()`, a fixed C buffer that is zeroed, in the Crypto Kit's Lua binding | new, small |
| The slow hash | **Argon2id** (RFC 9106) over **BLAKE2b** (RFC 7693), in the Crypto Kit | new primitives, D2 |
| The check, the delays, sealing the key | the keyring, `user/servers/keyring.c`: a `lock` door and a `login` door | changed (K9) |
| The lock file | `/Keyring/lock`, through diskfs's door to `/Keyring` | new file, the door is there |
| The Lock page | Preferences, `user/bin/apps/preferences.lua` | changed |
| Asking at a connection | `telnetd.lua`, `vncd.lua`, through `login` | changed |
| The screen's password page | `servers.lua`'s Screen page, its field removed | changed |
| Saying a door is given | init's `SPAWN_GRANTED`, `lock_grant` and `login_grant` | changed |
| The harness's client | `tools/kosmos_telnet.py`, the Keychain or `KOSMOS_PASSWORD` | changed |

**Does another application want this?** Yes, and that is why the check
lives in the keyring rather than in the window manager. Passwords' own lock
(K9's "Passwords locked until it is typed"), a future `sudo`-like
confirmation before a program is granted a power (`packages.md` P4, "powers
asked for"), and Mail's and JetSki's "show this saved password" all ask the
same question: *is this the person who owns the machine?* There is one door
for it. **Does something already supply it?** The keyring already has the
sealed file, the doors, the rule that a file which does not open is never
overwritten, and the way it is handed only to image-served programs. The
Crypto Kit has HMAC-SHA256 and AES-CCM. What is missing is the slow hash.

### Who draws it: the window manager, in a mode of its own

**It cannot be an application.** An application gets keys only when the
window manager hands them to it, and a lock that is an application is one
that a second application could cover or that a key could get past. The
window manager owns every key (`user/lib/wm/keys.lua` reads them before any
window). So it is the one process that can promise nothing else hears them,
and the one that decides what the screen shows (the `windowserver` door goes
only to `/Kosmos/Programs/wm.lua`, init's `windowserver_grant`).

**One window manager serves every desktop** (`pewter.md`, *There is one
window manager, not one per desktop*). So the lock works the same under
Astra, Pewter and any desktop that comes after. Its look follows the
current look (`ui.theme`): Astra's light glass, Pewter's grey, and Liquid
Glass's frost, with the same layout in each.

**The mode**, in `user/lib/wm/lock.lua`, a part of `wm.lua` in its own file
as `osd.lua` and `switcher.lua` are:

- **`locked = true`** sets the scene to two pictures, the blurred wallpaper
  and the lock's surface. Windows stay alive and keep drawing into their
  buffers, but are not named in the scene. The window server is handed
  nothing else, so nothing else reaches the screen or a VNC viewer.
- **The key path's first test** is `if locked then lock.key(k) return end`.
  It runs before Super, before `prefixed`, before the user's shortcuts, and
  before a focused window. Keys from `/Running/wm/remote` (a VNC viewer's)
  arrive by the same path and go to the same place.
- **The password is never a Lua string.** Each character goes into a
  `crypto.secret()`: a userdata over 256 fixed bytes, with `:add(char)`,
  `:back()`, `:clear()`, `:length()`, and `:send(door)`, which writes the
  bytes straight into the request and zeroes them. A Lua string cannot be
  zeroed. It sits in the heap until the collector reaches it, and a copy
  would sit in every string made from it. The field draws `length()` dots
  and nothing else.
- **Nothing blocks the key path** (`CLAUDE.md`: nothing on the desktop
  waits on a server). Return posts UNLOCK and the field says *Checking...* at
  once. The keyring answers "taken" immediately, runs the hash on its own
  thread, and **pulses** the window manager when it is done (`docs/pulses.md`,
  as P4's folders tell Tracker). The window manager then asks for the
  verdict, which is answered at once.

### How the keyring opens: the password seals the keyring's key

`keyring.md` already reserved the place for this: the file's header has
`key place 4  0 file, 1 firmware variable (K8), 2 + password (K9)`. This
step builds place 2.

**A new file, `/Keyring/lock`**, rewritten whole under diskfs's journal as
the keyring is, so a power cut leaves the old one or the new one:

```
"KOSLOCK1"     8 bytes   magic
version        4         1
kdf            4         1 Argon2id (D2); 2 PBKDF2-HMAC-SHA256 if D2 says so
memory_kib     4         65536
passes         4         measured when it is set (below), at least 2
lanes          4         1
salt           16        random, new at every set or change
set_at         8         seconds, the epoch clock (`clock_epoch.h`)
hint_bytes     2         0 to 120
hint           n         UTF-8, in the clear
nonce          12        random, new at every write
sealed key     32        the keyring file's key, AES-256-CCM
tag            16        CCM's
```

**Everything before the nonce is the AEAD's associated data**, so a changed
parameter, salt or hint is refused as surely as a wrong password.

- **The key that opens it** is `Argon2id(password, salt, memory_kib, passes,
  lanes)`, 32 bytes. With that key, CCM opens the sealed key.
- **A wrong password and a damaged file give the same answer**: the tag does
  not hold. So the lock file needs no separate hash of the password. **The
  check is the unsealing, and there is only one fact to keep.** A stored
  hash beside the sealed key would be a second answer to the same question,
  which could disagree with it.
- **Setting the first password**: the keyring already holds the file's key
  (from `/Keyring/machine-key`). It seals that key under the new password,
  writes `/Keyring/lock`, rewrites `/Keyring/keyring`'s header with key
  place 2, and only then overwrites `/Keyring/machine-key` with zeros and
  removes it. A power cut at any step leaves something that opens. If both
  `lock` and `machine-key` exist at boot, the keyring opens with the machine
  key, and after the next correct password it finishes the removal.
- **Changing it** reseals the same file key under the new password, with a
  new salt. The keyring itself is not rewritten, and the passes are the
  lock's own, so a change costs what the set measured.
- **Removing it** is the same order the other way: the machine key is
  written, the keyring's header set to place 0, and only then the lock
  deleted. Both files at boot with place 0 are a set cut short before its
  commit, or a removal cut short after it, and either way the machine has
  no password.
- **At boot with a password** the keyring starts **sealed**. Every kind's
  door answers `KEY_ERR_LOCKED` (new) to a GET until it is unsealed, and
  holds the reply rather than refusing when the caller asked to wait. smbfs's
  at-start sign-ins do this, as `keyring.md` K9 says they should ("a held
  reply, never a blocked server").
- **Locking with Super+L does not reseal.** The keyring stays open, so a
  share stays connected and Mail keeps fetching. Super+L locks the screen,
  not the machine's work. The key is forgotten only at shutdown, which
  zeroes it, and on the way to sleep when there is one (D7).

**The parameters.** 64 MiB of memory, one lane, and as many passes as cost
**about a quarter of a second on this machine**, measured once when the
password is set and written in the header. Fixed numbers would cost 2 s on
one machine and 50 ms on another. Measured on the machine itself, every
machine pays the same quarter second, and an attacker pays it for every
guess, on hardware that has to hold 64 MiB per guess. The floor is two
passes. The figures this design expects, to be measured in L1 and written
here: on the M700's Skylake and the T14's Tiger Lake, a vectorised BLAKE2b
should fill 64 MiB three times in roughly 0.15-0.3 s, so 2 to 4 passes.
Under QEMU's TCG the floor applies and a check takes seconds. Only the lock's
own suite pays that (*Steps*).

**The 64 MiB is taken for the check and given back**, as pages from a region
the keyring maps per check and unmaps after. It is not held between checks:
a server that keeps 64 MiB to answer a question asked twice a day is the
kind of thing item (5) of the daily-driver list exists to find.

### The doors

Two new doors, granted as the keyring's are, only to files the image serves
(`init.lua`, `keyring_grant`'s shape):

- **`lock`**, to `/Kosmos/Programs/wm.lua` alone (`lock_grant`, the same
  test as `windowserver_grant`): `STATE` (none, sealed, open; the hint; the
  wait left), `UNLOCK`, `SET` (first time), `CHANGE`, `REMOVE`, `FORGOT`
  (only honoured in a boot whose line says `lock=forgot`), and `MEASURE`
  (what the hash costs here, for the Lock page).
- **`login`**, to `/Kosmos/Programs/telnetd.lua` and
  `/Kosmos/Programs/vncd.lua` (`login_grant`), when they declare `kosmos:
  needs login`: **`CHECK`** (a password and the address it came from) and
  `STATE`. It answers yes, no, or "wait N seconds". **A yes unseals
  nothing**: the network can confirm who someone is, but it cannot open the
  keyring.
- **The declared shape** is `user/include/lockproto.h`: a 400-byte request,
  `{ op, from_ipv4, secret_bytes, fresh_bytes, hint_bytes, reserved,
  secret[128], fresh[128], hint[120] }`, and a 168-byte reply, each with a
  `_Static_assert` on its size as `keyproto.h` has. Two secrets, because
  CHANGE carries the password now and the new one in one request. Both are
  zeroed in the keyring's buffers once they have been hashed.
- **What is answered at once and what is held.** UNLOCK, SET, CHANGE,
  REMOVE, FORGOT and MEASURE are answered "taken" (or why not) at once, the
  hash runs on the keyring's worker thread, and the keyring then pulses the
  endpoint that travelled with the request: code `LOCK_PULSE_DONE`, the
  value the number of checks finished. The caller asks STATE for the
  verdict. CHECK is held instead, and answered when its hash is done, so
  only the connection that asked waits. One hash runs at a time; a request
  that finds one running is answered BUSY.

### Wrong tries

- **Counted in the keyring**, so the window manager restarting does not
  reset them. A count kept by the caller is one the caller can forget.
- **Two counters that never share**: one for the keyboard (`lock`), and one
  per address for the network (`login`), with a cap on the network as a
  whole. The per-address counts are a table of 64 held in memory, the
  least recently tried given up for a new address; the network's own count
  has ten free tries, where an address and the keyboard have three, so a few
  people mistyping at once do not hold each other back. Someone hammering port 23 slows themselves down and never the
  person at the keyboard. Without that separation, anyone on the café's
  network could lock the owner out of their own machine.
- **The schedule** (D10): three tries free, then 5 s, 15 s, 30 s, 1 min, and
  5 min from then on. It resets at the right password. Restarting the
  machine does not reset it: the count and the time of the last try are
  kept in `/Keyring/lock.tries`. **Nothing is ever erased because of wrong
  tries.**

### VNC, and why it is the awkward one

**VNC Authentication** (RFB's type 2, which is all `vncd` speaks) is DES
over a challenge, keyed by **the password itself**, at most eight
characters. To check a response, the server must hold the password in the
clear. That is why the Servers window keeps it in a file today. It cannot
use a password that is kept only as an Argon2id key. So there are three
honest options, and they are D5:

1. **Apple's own type, 30** ("Mac OS X Secure", as macOS Screen Sharing
   offers it): a Diffie-Hellman exchange, then the password sent encrypted
   under the shared secret. The server then has the password in the clear
   for a moment, and can CHECK it like `telnetd` does. The viewer used to
   reach the M700 from a Mac is the Mac's own Screen Sharing (`vncd.lua`'s
   header names it), so this is the type that matters. It needs RFB 3.8's negotiation,
   which `vncd` (3.3, the server choosing) does not have yet. TigerVNC does
   not speak it.
2. **VeNCrypt's Plain inside TLS**, which TigerVNC speaks: it needs a TLS
   *server* and a certificate made on the machine. BearSSL can be a server,
   but this is a larger piece than the rest of this design.
3. **A separate screen password**, eight characters, as today, but **kept
   in the keyring** (`KEY_KIND_VNC`, a `vnc` door that only `vncd` holds)
   instead of in `/Home/Preferences`, and allowed only on a machine that has
   a login password.

*Recommended*: 3 now, so that nothing on this machine is a password in a
readable file, and 1 as a later step (L7), so that the Mac's Screen Sharing
signs in with the login password itself. 2 only if a non-Apple viewer comes
to matter.

### What crosses in a region, and what in a message

**Everything is a message**, one-shot and small: an UNLOCK of 400 bytes when
Return is pressed, a CHECK when a connection arrives, a pulse when the hash
is done. Nothing recurs because a clock came round. The 64 MiB is the
keyring's own working memory and is never shared. The lock's pictures are
the window manager's surfaces handed to the window server, as the level bar
and the menu bars already are.

### What is C and what is Lua

- **C**: BLAKE2b and Argon2id in the Crypto Kit, and `crypto.secret()`'s
  buffer. Every byte of the password lives in C from the key press to the
  hash. Also the keyring's `lock` and `login` doors, the lock file, the
  counters and the measuring. Encryption is C, all of it (`CLAUDE.md`), and
  so is anything a password passes through after the keyboard.
- **Lua**: the lock's drawing and its keys in the window manager, the Lock
  page in Preferences, and the `Password:` exchange in `telnetd` and `vncd`.
  **One place where Lua does hold the password**: `telnetd` reads a line
  from the connection as a Lua string, as it reads every line. It hands the
  line to `login` and drops it, but it cannot zero it. That is acceptable for
  a process that only ever runs on a machine whose owner chose to serve a
  shell. If D4 says the network is worth more care, the line can be read
  into a `crypto.secret()` too.

### The busiest path: typing the password at the lock

1. **A key** reaches the window manager's key path, whose first test sends
   it to `lock.key`. `secret:add` appends one byte in C. The field's dots
   are redrawn into the lock's surface, a rectangle of about 300 by 40, and
   that rectangle is damaged. **No message, no allocation beyond a damage
   rectangle**, and the dot appears in the same pass as the key press.
2. **Return**: `secret:send` writes the request and zeroes the buffer. It is
   one post to `lock`, answered "taken" at once. The field says
   *Checking...*.
3. **The keyring's worker thread** maps 64 MiB and runs Argon2id: **this is
   where the time goes**, by design, about 250 ms. It then runs CCM over 32
   bytes (microseconds), and unmaps.
4. **A pulse** to the window manager, and a call for the verdict, answered
   at once.
5. **Right**: the fade starts on the next pass. At boot, the desktop's
   programs start, and smbfs's held replies are answered. **Wrong**: the
   shake, and the wait shown.

The quarter second is the only cost a person feels, and it is the point of
the hash. Every other step is a pass of the window manager.

### Steps

Each step leaves the machine working, and a test that is never deleted.

- **L1. The slow hash in the Crypto Kit.** BLAKE2b (RFC 7693), its
  compression function written with the kit's vector types (two lanes of
  64-bit words, as the SIMD rule asks), and Argon2id (RFC 9106) on it.
  Held to RFC 7693's and RFC 9106's vectors in `tools/test_crypto.c`, the
  vector loop also held to the scalar one natively and through Rosetta, as
  `test_pack.c` does. Measured on the M700 and the T14 over Telnet, never
  under TCG, and the numbers written in *The parameters*. `crypto.secret()`
  and its host test.
- **L2. The keyring sealed under a password (K9).** `lockproto.h`,
  `/Keyring/lock`, the two doors, the worker thread, the counters, and the
  machine-key removal with its power-cut order. Tested by a guest suite
  `x86-lock-keyring`: set, reboot on the same disk, a held GET answered after
  UNLOCK, a wrong password, change, the file key unchanged, the power-cut
  order (a boot with both files present), and `lock=forgot` setting the
  keyring aside without deleting it.
- **L3. The lock in the window manager.** `lock.lua`, the boot lock, Super+L,
  idle with `hold_idle`, the first-password sheet, `lock=none`. A display
  suite `x86-lock` types at the lock through the harness and checks the
  screendump and the scene: no window named in it while locked, a key not
  delivered to the window that had focus, a capture key refused, and the
  wait after the third wrong try. **Built in 0.12.162** (18.1069): the
  suite sets its password on the sheet, by typing, in a boot without
  `lock=none`.
- **L4. Preferences' Lock page.** Set, Change, Remove, *Lock after*, the
  hint, and the measured cost shown ("checking a password takes 0.26 s on
  this machine"). **Built in 0.12.166** (18.1073). The page asks the
  window manager for a sheet by name (`lock_sheet`: `set`, `change`,
  `remove`, `at_boot_on`, `at_boot_off`, and `measure`, which has none);
  the sheet is drawn over everything as the lock is, holds every key, and
  sends the password to the keyring itself, so Preferences never holds
  one. The page reads `lock_state` - the state, whether there is a person,
  signing in at boot, the Argon2id parameters and the last measured check
  - at each rebuild and every second while it shows, so a sheet that closed
  is seen without a click, and the switch shows what the keyring holds
  rather than what was clicked. *Lock after* is kept in
  `/Home/Preferences/lock` and told to the window manager at once
  (`lock_idle`). Return answers a sheet from any field; Escape is Cancel.
  Three rows of the drawing are not on the page: *Over the network* comes
  with L5, when Telnet asks; *Require the password after sleep* when there
  is sleep. *Show notifications on the lock* is built (0.12.448,
  `testing.md` 18.1348): the lock asks `/Notifications` once a second for what
  came after it locked, and shows the number under the date.
- **L5. `telnetd` asks.** `needs login`, `Password:` with `WILL ECHO`, the
  per-address waits, and the boot word's exception. `kosmos_telnet.py`
  gains the Keychain and `KOSMOS_PASSWORD`. `run_telnetd.py` gains a run
  on a disk that has a password: a wrong one, then a right one. **Built in
  0.12.167** (18.1074). A connection to a machine with a password is
  asked `Password:` behind `WILL ECHO`, and what is typed goes into a
  `crypto.secret()` and to the keyring's `login` door with the address it
  came from, as a number. The check is made on a thread of the Crypto
  Kit's (`secret:send_later`), so the sessions already in go on being
  answered while Argon2id runs: `telnetd` is one loop for every
  connection, and a check that held it would hold them all. A wrong
  password is said and asked again; the third wrong, or a wait the keyring
  names, closes the connection. The waits are the keyring's per address,
  so the network's tries never touch the keyboard's. **The boot word's
  exception**: a `telnetd` started at the prompt or from the Servers
  window on a machine with no password refuses to serve, and says to set
  one on the Lock page; one started by `opt/kosmos/telnetd` - a
  development stick, a network boot, the suites - serves without asking,
  and says so first. `kosmos_telnet.py` answers `Password:` from
  `KOSMOS_PASSWORD` or the Mac's Keychain, item `kosmos-<host>`, and stops
  rather than guess again. *Over the network* on the Lock page is not
  built: its one row, which addresses may try, waits for SSH
  (`docs/ssh.md`).
- **L6. The screen's password into the keyring.** `KEY_KIND_VNC`, a `vnc`
  door, `servers.lua`'s field becoming *Set Screen Password...*. On upgrade,
  a password found in `/Home/Preferences/servers` is moved into the keyring
  and removed from the file. `vncd` refuses to serve on a machine with no
  login password.
- **L7. Screen Sharing with the login password** (later). RFB 3.8 and type
  30 in `vncd`, the Diffie-Hellman over a kit primitive (BearSSL's big
  integers), checked through `login`. Tested against macOS's Screen Sharing
  by hand on the M700, and against a Python client in the suite.

- **L8. Face unlock** (*Face unlock*, below): the Vision Kit, enrolment in
  Preferences' Lock page, the lock trying the camera while it shows.


### L1 and L2 as built, for the main session (folded in, 0.12.157)

L1 and L2 were written by a lane (29 November 2026), which may touch only the
Crypto Kit, `tools/test_crypto.c`, `lockproto.h`, the keyring's three files,
the suite and this document. It never ran `make`. What it wrote, and what it
needs from the main session before any of it is in an image:

**What is in the tree.**

- `user/kits/crypto/blake2b.c`: BLAKE2b, its compression function on two
  64-bit lanes (`u64x2`, GCC's vector types), the scalar one kept as the
  reference, and H' (`blake2b_long`).
- `user/kits/crypto/argon2.c`: Argon2d, Argon2i and Argon2id, version 0x13,
  its G on the lanes and in scalar. The caller hands it the memory
  (`argon2_memory(kib, lanes)` says how much), and it is wiped before the
  hash returns.
- `user/kits/crypto/argon2.h`: their declarations, since `crypto.h` was not
  the lane's to edit.
- `user/kits/crypto/secret.c` and `secret.h`: the buffer behind
  `crypto.secret()`, zeroed through a volatile pointer.
- `crypto_kosmos.c`: `crypto.secret()` - `add`, `back`, `clear`, `length`,
  and `send(door, op, {fresh=, hint=, from=, notify=})`, which builds a
  `lock_request`, zeroes both secrets, and returns the reply as a table.
- `tools/test_crypto.c`: RFC 7693's appendix A and its appendix E self-test,
  seven keyed vectors from Python's `hashlib`, RFC 9106's three vectors (H0
  and the tag, on both paths), G on the lanes against scalar over 400
  random blocks, the login's shape on both paths, and the secret buffer.
  It passes natively and under Rosetta, and a rotation broken in G's lanes
  fails 807 checks.
- `user/include/lockproto.h`, and in `keyfile.c` and `keyfile.h` the lock
  file (`lockfile_*`), the tries file (`locktries_*`), the wait schedule
  (`lock_wait_seconds`), and `keyfile_seal_at` for the key place.
- `user/servers/keyring.c`: the two doors, the worker thread, the counters,
  the boot logic and the power-cut orders.
- `tools/run_lock_keyring.py`: the guest suite, for `x86-lock-keyring`.

**What it measured, and what it did not.** On this Mac, 64 MiB and three
passes, compiled by clang: the lanes take 0.123 s and the scalar G 0.082 s
on arm64, where NEON has no 64-bit multiply; under Rosetta the lanes take
0.084 s and the scalar 0.108 s. So on AArch64 the lanes may be the slower
path, and GCC's code there wants a look before the scalar G is chosen for
it. The M700 and T14 numbers for *The parameters* are not taken.

**Wiring it needs.**

1. **Makefile.** `user/kits/crypto/blake2b.c`, `argon2.c` and `secret.c` in
   the userland's list beside `blake2s.c` (line 883), and in
   `TEST_CRYPTO_SRCS` (line 2087). Whether they want the rule at line
   1509-1510 (the crypto objects built with their own flags) is the main
   session's call: the vector code builds clean with the userland's flags
   on both compilers.
2. **`user/init/main.c`.** The prototype at line 119 gains `long lock_door,
   long login_door`, and the call at line 1993 passes
   `kosmos_cap_check(8) == 0 ? 8 : -1` and the same for 9. The worker thread
   starts only when one of the two exists.
3. **`user/init/init.lua`.** `KEYRING_LOCK_EP` and `KEYRING_LOGIN_EP`, two
   `sys.endpoint()`s beside the others, on the end of the keyring's start
   list (line 7212). Then:
   - `lock_grant`, `windowserver_grant`'s test, for L3's `wm.lua`;
   - `login_grant` for `telnetd.lua`, at L5, and for `wm.lua`, which hands
     the door on through its runners; `vncd.lua`'s at L6;
   - for the suite, `locktest_grant(path)`: `path ==
     "/Kosmos/Programs/locktest.lua" and sys.boot("opt/kosmos/locktest") ==
     "1"`, and both doors handed to `locktest` alone through it, as `padtest`
     is handed `pad_write`: the env's `lock_door` and `login_door`;
   - `KEY_ERRORS[8]`, "the keyring is locked until the password is typed",
     so `mailpass` and `keyring` say it while sealed.
4. **`/Kosmos/Programs/locktest.lua`**, below. It ends every run with
   `locktest-end`, which the suite waits for.
5. **The gate.** `x86-lock-keyring` in `tools/gate.py`, and its subjects -
   the keyring, the Crypto Kit, `locktest` - in `tools/suite_subjects.py`.
   Eight boots, about sixteen hashes of 64 MiB under TCG, which may be a few
   minutes: if it is the slowest suite, split it in halves after step 2.
6. **Optional, and better done than not:** `argon2.h` folded into
   `crypto.h`; `KEY_ERR_LOCKED` and `KEY_WAIT_OPEN` moved from `lockproto.h`
   into `keyproto.h`; the lock file's checks (round trip, a wrong password,
   every byte changed refused, the tries file, the schedule) added to
   `tools/test_keyfile.c` - they passed as a check of the lane's own in the
   scratchpad; and smbfs's at-start GETs asking with `KEY_WAIT_OPEN`, which
   is what lets the suite hold the held GET as well.

**Uncertain, said plainly.** None of the keyring's new code has run in a
guest. The suite was written against the code and not run. The journalled
disk may keep the zeroed machine key's old blocks until they are reused;
zeroing the file before deleting it is what the keyring can do, and the
blocks underneath are diskfs's.

```lua
-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The keyring's `lock` and `login` doors, at the prompt, for the suite
-- `x86-lock-keyring` (`docs/login.md`, L2) and nothing else.
--
--   locktest state                    how the machine stands
--   locktest set <new> [hint...]      a first password
--   locktest unlock <password>
--   locktest change <old> <new> [hint...]
--   locktest remove <password>
--   locktest forgot <new> [hint...]   only in a boot that says lock=forgot
--   locktest measure
--   locktest check <password> <a.b.c.d>   on `login`: held until known
--
-- Handed `lock_door` and `login_door` by init only when the boot line says
-- `opt/kosmos/locktest=1`, and only to this file as the image serves it
-- (`locktest_grant`); on a machine in use it is handed nothing. Every run
-- ends with the line `locktest-end`, which is what the suite waits for.

local crypto = use("/Kosmos/Kits/crypto")
local words = use("/Kosmos/Libraries/files.lua").words(args)
local verb = words[1]

local OP = { state = 1, unlock = 2, set = 3, change = 4, remove = 5,
             forgot = 6, measure = 7, check = 8 }
local STATES = { [0] = "none", "sealed", "open" }
local VERDICTS = { [0] = "none", "checking", "right", "wrong", "failed" }
local PULSE_DONE = 0x4c4f434b
local TICKS = 250                 -- TICK_HZ, kernel/kernel.h

local function secret(text)
  local s = crypto.secret()
  if text and not s:add(text) then
    print("locktest: too long")
  end
  return s
end

local function rest(from)
  local t = {}
  for i = from, #words do t[#t + 1] = words[i] end
  return table.concat(t, " ")
end

local function say(r)
  print(("locktest: state %s, verdict %s, tries %d, wait %d, passes %d, memory %d, checks %d%s%s"):format(
    STATES[r.state] or tostring(r.state), VERDICTS[r.verdict] or tostring(r.verdict),
    r.tries, r.wait, r.passes, r.memory_kib, r.checks,
    r.forgot and ", forgot" or "",
    #r.hint > 0 and (", hint " .. r.hint) or ""))
end

local function ipv4(text)
  local a, b, c, d = (text or ""):match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
  if not a then return 0 end
  return ((tonumber(a) * 256 + tonumber(b)) * 256 + tonumber(c)) * 256 + tonumber(d)
end

local function finish()
  print("locktest-end")
end

if verb == "check" then
  if not login_door then
    print("locktest: this program was not handed the login door")
    return finish()
  end

  local r, why = secret(words[2]):send(login_door, OP.check, { from = ipv4(words[3]) })
  if not r then
    print("locktest: " .. tostring(why))
  elseif r.error == 0 then
    print("locktest: right")
  elseif r.error == 11 then
    print(("locktest: wrong, tries %d, wait %d"):format(r.tries, r.wait))
  else
    print(("locktest: error %d, tries %d, wait %d"):format(r.error, r.tries, r.wait))
  end
  return finish()
end

if not lock_door then
  print("locktest: this program was not handed the lock door")
  return finish()
end

local op = OP[verb or ""]
if op == nil or op == OP.check then
  print("usage: locktest state | set | unlock | change | remove | forgot | measure | check")
  return finish()
end

if op == OP.state then
  local r, why = secret():send(lock_door, OP.state)
  if r then say(r) else print("locktest: " .. tostring(why)) end
  return finish()
end

local ep = sys.endpoint()
local options = { notify = ep }
local s

if op == OP.unlock or op == OP.remove then
  s = secret(words[2])
elseif op == OP.change then
  s = secret(words[2])
  options.fresh, options.hint = secret(words[3]), rest(4)
elseif op == OP.set or op == OP.forgot then
  s = secret()
  options.fresh, options.hint = secret(words[2]), rest(3)
else
  s = secret()
end

local r, why = s:send(lock_door, op, options)
if not r then
  print("locktest: " .. tostring(why))
  return finish()
end

if r.error ~= 0 then
  print(("locktest: error %d, tries %d, wait %d"):format(r.error, r.tries, r.wait))
  return finish()
end

print("locktest: taken")

-- The pulse, within two minutes: Argon2id's 64 MiB under TCG takes seconds.
local news = sys.receive(ep, false, 120 * TICKS)
if type(news) == "table" and news.pulse and news.code == PULSE_DONE then
  print(("locktest: pulsed, %d checks"):format(news.value))
else
  print("locktest: no pulse")
end

r, why = secret():send(lock_door, OP.state)
if r then say(r) else print("locktest: " .. tostring(why)) end
if op == OP.measure and r then
  print(("locktest: a check takes %d ms"):format(r.check_ms))
end
finish()
```

---

## Face unlock

Diego, 29 November 2026: "also i would want to add a way to unlock my
kosmos computer with my webcam with facial recognition", "like windows
hello", "and apple faceid".

**What a person can do.** Enrol their face in Preferences' Lock page -
the password asked first, then a few seconds looking at the camera, turning
a little as the sheet asks. From then on, when the lock shows and the
password has already been typed once since the machine started, the
camera looks for a moment, and a face that is theirs unlocks it: the field
says *Looking for you...* and then the desktop is back, with nothing typed.
The password is always there under it, and three failed looks fall back to
it. Remove the face in the same page.

**What a face cannot do, and why - the same as Windows Hello and Face
ID.**

- **It does not open the machine at boot.** The password is what unseals
  the keyring (*How the keyring opens*); a face is a likeness, not a
  secret, and nothing can be derived from it that a photograph could not
  derive too. So the first unlock after a start is the password, every
  time, as both Windows and macOS require; after that, the face unlocks
  the lock screen, which is a door the window manager holds and not a
  seal.
- **It never opens Telnet or VNC.** A face is checked in front of the
  machine's own camera only.
- **It does not change or remove the password**, and does not unlock after
  a time without the password (48 hours, as Face ID's rule; a decision).

**The honest weakness: an ordinary webcam can be fooled.** Windows Hello
refuses ordinary cameras for exactly this reason and uses an infrared one,
which sees a face's warmth-lit shape and does not see a phone screen held
up to it; Face ID projects 30,000 points and reads depth. A colour webcam
alone sees a photograph as well as a face. So:

- **With an infrared camera** - a UVC device with an IR stream beside its
  colour one, which some ThinkPads carry - the check is made on the IR
  frames, and a picture on a screen shows as nothing. Which of the machines
  here has one is read from the device's descriptors, not assumed: the T14's
  camera is the one to look at.
- **With a colour webcam only**, the lock asks for a blink or a small turn
  of the head (liveness), which keeps out a printed photograph and a still
  picture, and **not** a video of the person or a good mask. The Lock page
  says so in a sentence beside the switch, and the feature is off until a
  person turns it on knowing it (a decision).

**The architecture.**

- **The camera**: the existing UVC path (`user/drivers/usb/uvc_decode.c`,
  the Camera application's stream), frames in a region as every picture
  is. It is opened only while the lock shows and asks, for at most a few
  seconds a try, and its light is on while it is; nothing records.
- **A new Vision Kit**, in C, because another application wants it: a
  face found in a picture (a small detector network), and a face turned
  into 128 or 512 numbers (an embedding network) - so Photo can group
  pictures by who is in them, and Camera can frame a face. The networks
  run on the processor with the kit's vector types, on the GPU through the
  compute kit where it is faster; measured on the M700 and the T14 before
  choosing. The models are files the image carries, chosen by what they
  do and how well they are documented (a decision; YuNet for finding and
  SFace or an ArcFace MobileFaceNet for knowing are the candidates).
- **The face kept as numbers, sealed.** Enrolment keeps a few embeddings -
  never a picture - as a keyring entry (`KEY_KIND_FACE`), so they are
  sealed under the password like everything else and reach nobody without
  a door. The window manager's `lock` door asks the keyring to compare;
  the embeddings never cross to the window manager.
- **Where the time goes**: a frame, the detector, the embedding of the
  face found, one comparison. Aim: under half a second from the lock
  showing to the desktop, on the M700.

**The step, L8**, after L1-L4: the Vision Kit held to the models'
reference outputs on the Mac (`tools/test_vision.c`), enrolment, the try at
the lock, and a suite that feeds the lock a recorded face and a photograph
of it through a simulated camera - the face unlocks, the photograph with no
blink does not.

---

## Not here, and why

- **Users and accounts.** There is one person. Accounts would mean a `/Home`
  per person, a namespace built per person, and every server knowing who
  asked. Kosmos's capabilities could do that well, since what a person was
  not handed they could not reach, but it is a design of its own, and
  nothing in this one gets in its way. The lock file is per machine. If
  there are ever several people, there will be several lock files.
- **A user name field** was here, as "a field with nothing behind it",
  until D16 put it on the lock. `telnetd` asks only `Password:` until
  `multiuser.md` U6 gives it `login:`.
- **Fingerprint and a security key.** No driver for either. A face is
  designed below (*Face unlock*, L8); a fingerprint would follow the same
  shape: it confirms a person but holds no key, which is why macOS still
  asks for the password at boot.
- **Secure Boot.** Without it, anyone who can boot their own program on the
  machine can replace Kosmos with one that records the password. Signing
  the loader and the kernel, and enrolling a key in each machine's firmware,
  is a design of its own, and K8 (`keyring.md`) names the same gap.
- **Full-disk encryption.** This is what would make `/Home` safe from
  someone holding the disk. It would take a key unsealed at boot by this
  password before diskfs mounts anything, so the password is asked by the
  *loader* or by init before any server has a disk. It would also take
  AES-XTS on every block in the disk driver's path, with AES-NI on the PCs
  and `aes_ct64` where there is none, measured by Disk Benchmark, plus a
  layout change on every stick and SATA partition. This design puts the
  password in the one place that would need it (the lock file's key, made
  by the same Argon2id), so full-disk encryption can be built on top of
  this design without replacing it. **It is a separate decision, and a
  large one.**
- **SSH in place of Telnet.** Telnet sends the password and everything after
  it in the clear, so anyone on the network who can watch traffic sees it.
  The Crypto Kit has X25519 and ChaCha20-Poly1305, which are half of a
  modern SSH. Ed25519 host keys and the protocol itself would be the rest.
  This design makes Telnet ask, which keeps out a visitor, and says plainly
  that it does not keep out a listener.
- **`httpd`.** It serves one folder to the network, read only, chosen in the
  Servers window. That is publishing rather than exposure, and it does not
  ask.

---

## Decisions, for Diego - a recommendation first in each

1. **Is a password required?** **Amended 4 December 2026: optional, and
   not offered at boot** - the sheet opens only from the Lock page (*Setting
   the password*). What was recommended and taken first: **optional, but
   offered.** A
   machine with none behaves as today. The first desktop of such a machine
   shows *Choose a password* with **Not now**, at every boot until one is
   set or *Don't ask again* is ticked. The network servers that hand out a
   shell or the screen need one (4, 5). Alternatively: required, with no
   desktop until one is set. That is stricter, but it means every QEMU run
   and every stick starts with a question.
2. **The slow hash.** *Recommended*: **Argon2id** (RFC 9106), 64 MiB, one
   lane, passes measured to about 250 ms, with **BLAKE2b** new in the Crypto
   Kit under it. It is memory-hard, so a graphics card guessing passwords
   gains little, and it is what OWASP recommends first today. It is two new
   primitives of a few hundred lines, held to their RFCs' vectors.
   Alternatively: **PBKDF2-HMAC-SHA256** at about 600,000 iterations, which
   is about forty lines over the kit's HMAC with RFC 7914's vectors. It is
   much cheaper to build, but cheap for an attacker's graphics card too.
3. **Where the check lives.** *Recommended*: **in the keyring**, through
   two new doors. The password's job is to unseal the keyring, so one
   process holds the one fact. Alternatively: a server of its own, `lockd`,
   which would then have to hand the keyring its key: two processes holding
   it instead of one.
4. **`telnetd` without a password.** *Recommended*: it **serves as today
   only when the boot word started it**, and says so to every connection.
   From the Servers window it refuses until a password exists. With a
   password, it always asks. This keeps the 35 suites that use it
   unchanged. Alternatively: it never serves without a password. The
   harness would then set one on every fresh disk, which takes seconds of
   Argon2id under TCG in every suite.
5. **`vncd`.** *Recommended*: it **never serves on a machine with no login
   password**. Until L7, it uses a separate screen password kept in the
   keyring (L6), not in `/Home/Preferences`. From L7, macOS's Screen
   Sharing signs in with the login password through Apple's type 30.
   Alternatively: build type 30 first and drop the screen password
   altogether, which leaves TigerVNC with no way in.
6. **Lock after idle, by default.** *Recommended*: **10 minutes**, with
   Never, 1, 5, 30 and 60 on the Lock page, and a playing film holding it
   off. Alternatively: 5 minutes, macOS's default on battery.
7. **What starts before the password at boot.** *Recommended*: **the
   machine's servers and the sandboxes that start with Kosmos start; the
   person's desktop does not.** The Deskbar, the dock, the Startup items,
   `maild` and the automations start after the password. They would mostly
   wait on the sealed keyring anyway, and a sound or a window from an
   automation behind a lock is wrong. A sandbox's window appears only after
   unlock. Alternatively: everything starts behind the lock, as at Super+L,
   which reaches a working desktop faster after the password.
8. **The test harness and development sticks.** *Recommended*: a boot word,
   **`opt/kosmos/lock=none`**. It never offers the first-password sheet, and
   it **cannot remove a password that exists**: on a machine with one, it is
   ignored and the log says so. The harness's QEMU command lines carry it,
   and its disks are fresh and have no password, so every suite boots as it
   does today. Alternatively: a test image built with the lock compiled
   out. That would be a second build to keep in step, and a stick made from
   the wrong one would have no lock.
9. **A forgotten password.** *Recommended*: **only by the boot line**,
   `opt/kosmos/lock=forgot`. It asks for a new password and starts an empty
   keyring, with the old one kept aside and never deleted. There is no
   button for it on the lock. Alternatively: a recovery key printed when the
   password is set, as macOS's FileVault offers. That is worth having with
   full-disk encryption, and not before it.
10. **Wrong tries.** *Recommended*: **three free, then 5 s, 15 s, 30 s, 1
    min, then 5 min at most**, counted in the keyring, surviving a restart,
    separate for the keyboard and for each network address, and **never an
    erase**. Alternatively: macOS's longer waits, up to an hour.
11. **Super+L.** *Recommended*: **bound and fixed**, like Super alone and
    Super+Tab, so Shortcuts cannot move it or give it away, and also in the
    Kosmos menu as *Lock Screen*. Alternatively: movable like the other
    Super keys.
12. **Remove Password.** *Recommended*: **offered**, behind the current
    password and a sentence saying what it means. The machine is Diego's, and
    a QEMU disk or a machine that never leaves the house may not want one.
    Alternatively: once set, only changed, never removed.
13. **Face unlock with an ordinary webcam.** *Recommended*: **allowed, off
    until turned on, with a blink or a turn asked**, and the Lock page saying
    in a sentence that a video of you could open it; with an infrared camera,
    on the IR frames and no sentence needed. The alternative is infrared
    only, as Windows Hello is - which on today's machines may mean no face
    unlock at all.
14. **How long a face may unlock without the password.** *Recommended*:
    **48 hours**, Face ID's rule, and always the password after a restart.
15. **The face's models.** *Recommended*: **YuNet to find a face and SFace to
    know it** - small, documented, and run in C on the vector unit - the
    choice confirmed by measuring them against an ArcFace MobileFaceNet on
    the M700 before L8 is built.

---

## Decided (29 November 2026)

Diego: "Agreed on both, go with your proposals" - all fifteen decisions above,
as recommended.

## D16. A user name, and the first person of `/Users` (30 November 2026)

**Built in 0.12.163** (`testing.md` 18.1070).

**The name is filled in, 1 December 2026.** Diego: "lets make the username
pre filled as there is only 1 user now". The keyring's `lock_reply` carries
the person's user name beside their picture, and the lock puts it in the
name's field with the password's focused; the name can still be changed.
When `multiuser.md` brings a second person, the lock goes back to asking.

Diego, the morning L3 was built: "it should also ask the user for a user
name", "not only the password", "so we already prepare for the multi user
mode in kosmos", "so every home directory lives under its username for each
user". This replaces the *In short*'s "one password and no user name", and
the *Not here* entry that called a name field one with nothing behind it:
with `multiuser.md` agreed the same day, the name has something behind it.

- **The first-password sheet asks a full name and a user name**, above the
  password. The user name is made from the full name as it is typed -
  lower-case letters, digits and `-`, at most 32 bytes - and can be edited
  until it is saved. It is `multiuser.md`'s *short name*, and the folder
  U2 moves `/Home` to: `/Users/<user name>`. That replaces U2's
  `opt/kosmos/person` or `owner`, which stay only for a disk with nobody in
  `/Keyring/people`.
- **The keyring keeps the person in `/Keyring/people`**, written in
  `multiuser.md`'s declared shape (`user/include/peopleproto.h`, magic
  `KOSPEOP1`), with one person, an administrator. SET carries the names; the
  lock file stays `/Keyring/lock` until U3 moves it into
  `/Keyring/<user name>/`.
- **The lock asks Name and Password.** Either the full name or the user
  name, in any case, as macOS's login window takes either. The name goes to
  the keyring with the password in UNLOCK, and the keyring checks it before
  the hash. **A wrong name is answered exactly as a wrong password**: the
  same verdict, the same wrong try counted, and the hash run anyway, so
  neither the answer nor the time it takes says which was wrong.
- **A machine with a password and nobody in `people`** - set before
  0.12.163 - asks the password alone, as before, until a name is given in
  Preferences' Lock page (L4).
- **Suites**: `x86-lock` types a full name and a user name on the sheet, a
  wrong name with the right password, and the user name in capitals.
  `x86-lock-keyring`'s `locktest set` takes a name.

## D17. A picture for the person (30 November 2026)

**Built in 0.12.164** (`testing.md` 18.1071).

Diego, the same day: "the user creation needs a avatar selection like
macos", "can you create 10 avatars and put them for the user to select?"

- **Ten pictures, drawn by a tool rather than kept as files**:
  `tools/avatars.py` draws a planet with a ring, the Moon, a rocket, a
  comet, a galaxy, the Sun, the Earth, an astronaut, mountains at night and a
  cat, from circles, ellipses and polygons sampled sixteen times a pixel, at
  64 and 160 pixels, into `build/avatars` once a build; the image carries
  them as `avatars/<name>-<size>.png` (`sys.asset`). They are Kosmos's own,
  and say so in a text chunk of each PNG. A person's own photograph is
  `multiuser.md`'s, later: the record keeps a name, and a name can be a
  file's.
- **The sheet offers them in a row**, above the full name, one of them
  chosen at random to start with, as a Mac does. A click chooses one; Tab and
  Shift-Tab reach the row, where Left and Right choose and nothing typed
  goes anywhere.
- **The keyring keeps the picture's name** in the person's `picture`
  field (`peopleproto.h`, which had it from the start). SET carries it,
  `lock_request.picture`; STATE answers it, `lock_reply.picture`, when the
  machine has a person. The keyring takes `a-z` and `-` and nothing else:
  which pictures exist is the desktop's business, and a name it would not
  keep is refused as BAD_NAME.
- **The lock shows it above the Name field**, 96 pixels in a ring, and the
  time and the date move up by its height.
- **Suites**: `x86-lock` goes to the row with Shift-Tab, Left past the first
  and Right nine times to the cat, whatever the sheet chose; the keyring
  answers `cat`, and the locked screen holds the cat's orange.

## D18. Signing in at boot, for one person who asks (30 November 2026)

**Built in 0.12.165** (`testing.md` 18.1072).

Diego, the same day: "When it's only one user, we should also give the
ability to auto login, bypass the login, because when you are on your
household and in a secure place, it doesn't make any sense to keep asking
passwords. But you can opt in or opt out for that feature." This corrects
`multiuser.md` D10, which let only a person *with no password* in at boot.

- **Off unless asked for.** The first-password sheet has *Sign in
  automatically* beside *Don't ask again*, unticked; Tab reaches both and
  Space ticks them. Preferences' Lock page (L4) turns it on and off later,
  asking the password first, in the window manager's sheet; `locktest
  at-boot on|off <password>` does the same at the prompt of a boot whose
  line says `locktest=1`.
- **What it costs, said where it is chosen.** The keyring's key is kept
  on the disk beside the lock - as it is on a machine with no password - so
  the keyring opens at boot with nothing typed, and **anyone holding the
  disk can read the saved passwords**. macOS turns FileVault off for the
  same reason. The password still exists: **Super+L and the idle lock ask
  it**, and so will Telnet and VNC once L5 and L7 are built; changing or
  removing it asks it. Ticking the box shows that sentence on the sheet,
  under the boxes.
- **The keyring.** SET carries `LOCK_FLAG_AT_BOOT`, and a new op,
  `LOCK_OP_AT_BOOT` (9), turns it on or off after the password is checked
  like REMOVE's. The person's `PEOPLE_AT_BOOT` flag (`peopleproto.h`, which
  had it from the start for `multiuser.md` D10) says it is meant, and the
  machine key says it can be done: at boot the keyring opens with the key
  only when both are there. On, the key is written before the flag; off, the
  flag is cleared before the key goes; a power cut between either leaves a
  key with no flag, which the next right password removes, as the cut-short
  set always has. STATE answers `at_boot`.
- **Only one person.** It needs a person in `/Keyring/people`
  (`LOCK_ERR_NO_PERSON` otherwise). With two people (`multiuser.md` U3-U4)
  the lock shows the row of people at every boot, and the flag is ignored
  - nobody arrives in someone else's desktop.
- **Suite `x86-autologin`**, three boots of one disk: ticked on the sheet;
  the next boot opens the desktop with nothing typed, and Super+L still
  asks; turned off with the password; the boot after asks again.

## D19. Signed in at boot unless asked, and no idle lock (1 December 2026)

Diego: "i realized that by default i dont want kosmos to ask for user and
pass, it should auto login with the created user by default", "the user can
opt out and select to login every reboot, lock screen, etc". This turns
D18's default round; everything D18 built stays as it is.

- **The first-password sheet comes with *Sign in automatically* ticked.**
  The person still chooses a name and a password there - the keyring is
  sealed under it, and Super+L, changing the password and the network ask
  it - and from the next boot on the desktop opens with nothing typed.
  Space unticks it, and Preferences' Lock page turns it off later, asking
  the password, as before. The sentence about the disk shows under the box
  from the start, since the box is ticked.
- **Lock when idle for: Never unless chosen.** It was 10 minutes. A person
  who wants the lock screen after a while away picks the minutes on the
  Lock page; Super+L locks whenever asked.
- **What it costs is D18's**, now by default: the keyring's key is kept on
  the disk, so anyone holding the disk can read the saved passwords. That
  is what Diego chose for a machine at home, and the sheet says it.
- **Suite `x86-autologin`** leaves the box as it comes; its control
  unticks it with Space and the second boot locks.
